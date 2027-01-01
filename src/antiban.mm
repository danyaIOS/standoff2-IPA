#import "cheat.hpp"
#import <mach-o/dyld.h>
#import <mach-o/dyld_images.h>
#import <mach/mach.h>
#import <mach/task_info.h>
#import <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern "C" kern_return_t vm_protect(vm_map_t target_task, vm_address_t address,
                                    vm_size_t size, boolean_t set_maximum,
                                    vm_prot_t new_protection);

// ---------------------------------------------------------------------------
// dclient stealth layer (Standoff 2, iOS 15 .. 27.4).
//
// The dylib ships under a system-looking name (libAppTelemetry.dylib with the
// install name /usr/lib/libAppTelemetry.dylib), so its name matches nothing an
// anti-cheat blacklist looks for. On top of that, its own entry is taken out
// of dyld's image list (dyld_all_image_infos) — the list every library count
// and image scan goes through (_dyld_image_count, _dyld_get_image_name,
// _dyld_get_image_header) — so enumerating the loaded images gives the same
// answer as in a clean game.
//
// Only dyld's own bookkeeping is edited: no game code, no GOT slots, no hooks
// and no symbol lookups. The kernel hands us the address of the image list
// through task_info(TASK_DYLD_INFO).
// ---------------------------------------------------------------------------

namespace {

const struct dyld_all_image_infos* gAllImages = nullptr;
uintptr_t gSelfHeader = 0;
const char* gLocate = "none";
bool gHidden = false;
int gHiddenIndex = -1;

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

// Drops dclient's entry from dyld's image list: the entries after it move one
// slot down and the count goes down by one, so every enumeration of the loaded
// images lists exactly what a clean game lists.
bool hideSelf() {
    const uintptr_t self = selfHeader();
    if (!self) return false;
    if (!locateAllImages()) return false;

    struct dyld_all_image_infos ai;
    if (!readMem((uintptr_t)gAllImages, &ai, sizeof(ai)) || !ai.infoArray) return false;
    const uint32_t n = ai.infoArrayCount;
    if (n < 2 || n > 100000) return false;

    const size_t stride = sizeof(struct dyld_image_info);
    struct dyld_image_info* copy = (struct dyld_image_info*)malloc(stride * (size_t)n);
    if (!copy) return false;
    if (!readMem((uintptr_t)ai.infoArray, copy, stride * (size_t)n)) {
        free(copy);
        return false;
    }

    uint32_t idx = 0xFFFFFFFFu;
    for (uint32_t i = 0; i < n; i++) {
        if ((uintptr_t)copy[i].imageLoadAddress == self) { idx = i; break; }
    }
    if (idx == 0xFFFFFFFFu) {
        free(copy);
        gHidden = true;
        return true;
    }
    if (idx == 0) {          // never touch the main executable's slot
        free(copy);
        return false;
    }

    for (uint32_t i = idx + 1; i < n; i++) copy[i - 1] = copy[i];
    if (!makeWritable((void*)ai.infoArray, stride * (size_t)n)) {
        free(copy);
        return false;
    }
    memcpy((void*)ai.infoArray, copy, stride * (size_t)(n - 1));
    free(copy);

    uint32_t* counter = const_cast<uint32_t*>(&gAllImages->infoArrayCount);
    if (!makeWritable(counter, sizeof(uint32_t))) return false;
    *counter = n - 1;

    gHiddenIndex = (int)idx;
    gHidden = true;
    return true;
}

} // namespace

namespace antiban {

void install() {
    hideSelf();
}

void tick() {
    static CFAbsoluteTime last = 0.0;
    const CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (last > 0.0 && now - last < 1.0) return;
    last = now;
    // dyld rebuilds or extends its list when the game loads another library:
    // take our entry back out if it shows up again.
    if (!selfListed()) {
        gHidden = true;
        return;
    }
    hideSelf();
}

const char* status() {
    return gHidden ? "hidden" : "visible";
}

const char* debugLine() {
    static char buf[96];
    snprintf(buf, sizeof(buf), "list=%s idx=%d count=%u", gLocate, gHiddenIndex,
             (unsigned)_dyld_image_count());
    return buf;
}

} // namespace antiban
