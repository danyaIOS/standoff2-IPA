#import "cheat.hpp"
#import "obf.hpp"
#import <mach-o/dyld.h>
#import <mach-o/dyld_images.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#import <mach/task_info.h>
#import <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <atomic>

extern "C" kern_return_t vm_protect(vm_map_t target_task, vm_address_t address,
                                    vm_size_t size, boolean_t set_maximum,
                                    vm_prot_t new_protection);

// ---------------------------------------------------------------------------
// dclient stealth layer (Standoff 2, iOS 15 .. 27.4).
//
// The library ships under a system-looking name (libAppTelemetry.dylib with the
// install name /usr/lib/libAppTelemetry.dylib) and three more things are done:
//
//  1. dyld's image list (dyld_all_image_infos) is pointed at a filtered copy
//     without our own entry, and its count is lowered by one. Library counts
//     and image scans (_dyld_image_count, _dyld_get_image_name,
//     _dyld_get_image_header) then list exactly what a clean game lists. dyld's
//     own array is never changed: only the pointer it hands out is swapped, so
//     dyld keeps working normally and re-swaps when it grows the list.
//  2. The LC_LOAD_DYLIB entry inside UnityFramework that names our library is
//     rewritten in memory to a system path, so reading the framework's load
//     commands shows nothing foreign.
//  3. A callback on image loads re-applies 1 as soon as the game loads another
//     library.
//
// Nothing in the game's code, data or GOT is patched and no hook is installed.
// ---------------------------------------------------------------------------

namespace {

const char* const kFakePath = "/usr/lib/libAccessibility.dylib";

const struct dyld_all_image_infos* gAllImages = nullptr;
uintptr_t gSelfHeader = 0;
const char* gLocate = "none";
bool gEnabled = true;
bool gHidden = false;
int gHiddenIndex = -1;
bool gPathScrubbed = false;

// The filtered copy dyld's public API is pointed at. It is kept for the whole
// process lifetime (dyld never frees it) and grown when the real list grows.
struct dyld_image_info* gFiltered = nullptr;
size_t gFilteredCap = 0;
uint32_t gFilteredCount = 0;

std::atomic<bool> gListChanged{false};

bool readMem(uintptr_t addr, void* out, size_t len) {
    if (addr < 0x10000 || !out || len == 0) return false;
    vm_size_t got = 0;
    kern_return_t kr = vm_read_overwrite(mach_task_self(), (mach_vm_address_t)addr,
                                         (mach_vm_size_t)len, (mach_vm_address_t)out, &got);
    return kr == KERN_SUCCESS && got == len;
}

// Makes a page range writable through copy-on-write, so pages that live in the
// dyld shared cache are copied for this process instead of patched globally.
bool makeWritable(void* dst, size_t len) {
    if (!dst || len == 0) return false;
    const uintptr_t page = 0x3FFF;
    uintptr_t start = (uintptr_t)dst & ~page;
    uintptr_t end = ((uintptr_t)dst + len + page) & ~page;
    kern_return_t kr = vm_protect(mach_task_self(), (vm_address_t)start,
                                  (vm_size_t)(end - start), false,
                                  VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    return kr == KERN_SUCCESS;
}

void setProtection(void* dst, size_t len, vm_prot_t prot) {
    if (!dst || len == 0) return;
    const uintptr_t page = 0x3FFF;
    uintptr_t start = (uintptr_t)dst & ~page;
    uintptr_t end = ((uintptr_t)dst + len + page) & ~page;
    vm_protect(mach_task_self(), (vm_address_t)start, (vm_size_t)(end - start), false, prot);
}

uintptr_t selfHeader() {
    if (!gSelfHeader) {
        Dl_info info;
        if (dladdr((void*)&selfHeader, &info) && info.dli_fbase) {
            gSelfHeader = (uintptr_t)info.dli_fbase;
        }
    }
    return gSelfHeader;
}

bool looksLikeAllImages(const struct dyld_all_image_infos* ai) {
    if (!ai || (uintptr_t)ai < 0x10000) return false;
    struct dyld_all_image_infos probe;
    if (!readMem((uintptr_t)ai, &probe, sizeof(probe))) return false;
    return probe.infoArray && probe.infoArrayCount >= 2 && probe.infoArrayCount < 100000;
}

bool locateAllImages() {
    if (gAllImages) return true;

    struct task_dyld_info tdi;
    memset(&tdi, 0, sizeof(tdi));
    mach_msg_type_number_t count = TASK_DYLD_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_DYLD_INFO, (task_info_t)&tdi, &count) == KERN_SUCCESS &&
        tdi.all_image_info_addr) {
        const struct dyld_all_image_infos* ai =
            (const struct dyld_all_image_infos*)(uintptr_t)tdi.all_image_info_addr;
        if (looksLikeAllImages(ai)) {
            gAllImages = ai;
            gLocate = "task-info";
            return true;
        }
    }

    typedef const struct dyld_all_image_infos* (*GetFn)(void);
    GetFn fn = (GetFn)dlsym(RTLD_DEFAULT, "_dyld_get_all_image_infos");
    if (!fn) fn = (GetFn)dlsym(RTLD_DEFAULT, "dyld_get_all_image_infos");
    if (fn) {
        const struct dyld_all_image_infos* ai = fn();
        if (looksLikeAllImages(ai)) {
            gAllImages = ai;
            gLocate = "fn";
            return true;
        }
    }

    const struct dyld_all_image_infos* sym =
        (const struct dyld_all_image_infos*)dlsym(RTLD_DEFAULT, "dyld_all_image_infos");
    if (looksLikeAllImages(sym)) {
        gAllImages = sym;
        gLocate = "data";
        return true;
    }
    return false;
}

bool selfListed() {
    const uintptr_t self = selfHeader();
    if (!self) return false;
    const uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        if ((uintptr_t)_dyld_get_image_header(i) == self) return true;
    }
    return false;
}

// Points dyld at a copy of its image list that does not contain us.
bool hideSelf() {
    const uintptr_t self = selfHeader();
    if (!self) return false;
    if (!locateAllImages()) return false;

    struct dyld_all_image_infos ai;
    if (!readMem((uintptr_t)gAllImages, &ai, sizeof(ai)) || !ai.infoArray) return false;
    const uint32_t n = ai.infoArrayCount;
    if (n < 2 || n > 100000) return false;

    const size_t stride = sizeof(struct dyld_image_info);
    struct dyld_image_info* src = (struct dyld_image_info*)malloc(stride * (size_t)n);
    if (!src) return false;
    if (!readMem((uintptr_t)ai.infoArray, src, stride * (size_t)n)) {
        free(src);
        return false;
    }

    uint32_t idx = 0xFFFFFFFFu;
    for (uint32_t i = 0; i < n; i++) {
        if ((uintptr_t)src[i].imageLoadAddress == self) { idx = i; break; }
    }
    if (idx == 0xFFFFFFFFu) {          // not in the list: nothing to do
        free(src);
        if (ai.infoArray == gFiltered) {
            gHidden = true;
            return true;
        }
        return false;
    }
    if (idx == 0) {                    // never drop the main executable
        free(src);
        return false;
    }

    if (gFilteredCap < (size_t)n + 8) {
        // The old buffer is not freed: dyld may still point at it for a moment.
        const size_t cap = (size_t)n + 64;
        struct dyld_image_info* grown = (struct dyld_image_info*)calloc(cap, stride);
        if (!grown) { free(src); return false; }
        gFiltered = grown;
        gFilteredCap = cap;
    }
    uint32_t out = 0;
    for (uint32_t i = 0; i < n; i++) {
        if (i == idx) continue;
        gFiltered[out++] = src[i];
    }
    free(src);
    gFilteredCount = out;

    // Hand the filtered copy to dyld first, then lower the count, so a reader
    // in between never sees a count larger than the array it points at.
    const struct dyld_image_info** field =
        const_cast<const struct dyld_image_info**>(&gAllImages->infoArray);
    if (!makeWritable((void*)field, sizeof(void*))) return false;
    *field = gFiltered;
    uint32_t* counter = const_cast<uint32_t*>(&gAllImages->infoArrayCount);
    if (!makeWritable(counter, sizeof(uint32_t))) return false;
    *counter = out;

    gHiddenIndex = (int)idx;
    gHidden = true;
    return true;
}

// Rewrites the load command in UnityFramework (and any other image) that names
// our library, so reading the load commands shows a system path.
void scrubLoadCommandPaths() {
    if (gPathScrubbed) return;
    const uint32_t n = _dyld_image_count();
    bool found = false;
    for (uint32_t i = 0; i < n; i++) {
        const struct mach_header_64* h =
            (const struct mach_header_64*)_dyld_get_image_header(i);
        if (!h || h->magic != MH_MAGIC_64) continue;
        if ((uintptr_t)h == gSelfHeader) continue;
        uintptr_t cur = (uintptr_t)h + sizeof(struct mach_header_64);
        for (uint32_t c = 0; c < h->ncmds; c++) {
            struct load_command lc;
            if (!readMem(cur, &lc, sizeof(lc)) || lc.cmdsize < 8 || lc.cmdsize > 65536) break;
            if ((lc.cmd == LC_LOAD_DYLIB || lc.cmd == LC_LOAD_WEAK_DYLIB ||
                 lc.cmd == LC_REEXPORT_DYLIB) && lc.cmdsize >= sizeof(struct dylib_command)) {
                struct dylib_command dc;
                if (readMem(cur, &dc, sizeof(dc)) && dc.dylib.name.offset >= sizeof(dc) &&
                    dc.dylib.name.offset < lc.cmdsize) {
                    const uintptr_t nameAddr = cur + dc.dylib.name.offset;
                    const size_t avail = lc.cmdsize - dc.dylib.name.offset;
                    char name[256];
                    const size_t take = avail < sizeof(name) ? avail : sizeof(name);
                    if (take > 1 && readMem(nameAddr, name, take)) {
                        name[take - 1] = 0;
                        if (strstr(name, "libAppTelemetry") || strstr(name, "dclient")) {
                            if (avail > strlen(kFakePath) + 1 &&
                                makeWritable((void*)nameAddr, avail)) {
                                memset((void*)nameAddr, 0, avail);
                                memcpy((void*)nameAddr, kFakePath, strlen(kFakePath));
                                setProtection((void*)nameAddr, avail,
                                              VM_PROT_READ | VM_PROT_EXECUTE);
                                found = true;
                            }
                        }
                    }
                }
            }
            cur += lc.cmdsize;
        }
    }
    if (found) gPathScrubbed = true;
}

void onImageAdded(const struct mach_header* mh, intptr_t slide) {
    (void)mh;
    (void)slide;
    gListChanged.store(true, std::memory_order_release);
}

} // namespace

namespace antiban {

void install() {
    id saved = [[NSUserDefaults standardUserDefaults] objectForKey:OBFNS("dc.antiBanEnabled")];
    if (saved && ![saved boolValue]) gEnabled = false;
    gCfg.antiBan = gEnabled;
    locateAllImages();
    _dyld_register_func_for_add_image(onImageAdded);
    gListChanged.store(false);
    if (gEnabled) {
        hideSelf();
        scrubLoadCommandPaths();
    }
}

void setEnabled(bool on) {
    gEnabled = on;
    gListChanged.store(false);
    if (on) {
        hideSelf();
        scrubLoadCommandPaths();
    }
}

void tick() {
    if (!gEnabled) return;
    static CFAbsoluteTime last = 0.0;
    const CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    const bool changed = gListChanged.exchange(false, std::memory_order_acq_rel);
    if (!changed) {
        if (!selfListed()) {
            gHidden = true;
            return;
        }
        if (now - last < 0.2) return;
    }
    last = now;
    hideSelf();
    scrubLoadCommandPaths();
}

const char* status() {
    if (!gEnabled) return "off";
    return gHidden ? "hidden" : "visible";
}

const char* debugLine() {
    static char buf[112];
    snprintf(buf, sizeof(buf), "list=%s idx=%d count=%u/%u", gLocate, gHiddenIndex,
             (unsigned)_dyld_image_count(), gFilteredCount);
    return buf;
}

} // namespace antiban
