#import "cheat.hpp"
#import "obf.hpp"
#import <mach-o/dyld.h>
#import <mach-o/dyld_images.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#import <dlfcn.h>
#include <string.h>
#include <stdio.h>

extern "C" kern_return_t vm_protect(vm_map_t target_task, vm_address_t address,
                                    vm_size_t size, boolean_t set_maximum,
                                    vm_prot_t new_protection);

// ---------------------------------------------------------------------------
// dclient stealth layer (Standoff 2, iOS 15 .. 27.4), lansense-style.
//
// Passive only: no libc/dyld hooks and no ObjC method swizzles, so every
// Foundation / UIKit / dyld call in the game behaves exactly as in an
// untouched build. Active steps are limited to our own traces:
//
//  1. The Mach-O load command that loads us (LC_LOAD_DYLIB inside
//     UnityFramework) and our own LC_ID_DYLIB are rewritten in memory to a
//     plain system-looking path, so reading the loaded headers no longer
//     shows "dclient.dylib".
//  2. Our entry is taken out of dyld_all_image_infos, so _dyld_image_count /
//     _dyld_get_image_name report the same number of loaded libraries as an
//     unmodified game (Warden fingerprints "dylib count"). The frame ticker
//     re-applies this if dyld rebuilds the list after a dlopen.
//
// Everything else is passive: XOR-encoded strings (obf.hpp), stripped local
// symbols, no logs / files / network, and all cheat features off by default.
// ---------------------------------------------------------------------------

namespace {

const char* const kFakeSelfPath = "/usr/lib/libAccessibility.dylib";

void writeCodeMemory(void* dst, const void* src, size_t len) {
    if (!dst || !src || len == 0) return;
    const uintptr_t page = 0x3FFF;
    uintptr_t start = (uintptr_t)dst & ~page;
    uintptr_t end = ((uintptr_t)dst + len + page) & ~page;
    vm_protect(mach_task_self(), (vm_address_t)start, (vm_size_t)(end - start), false,
               VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    memcpy(dst, src, len);
    vm_protect(mach_task_self(), (vm_address_t)start, (vm_size_t)(end - start), false,
               VM_PROT_READ | VM_PROT_EXECUTE);
}

bool isDylibCommand(uint32_t cmd) {
    return cmd == LC_LOAD_DYLIB || cmd == LC_LOAD_WEAK_DYLIB ||
           cmd == LC_REEXPORT_DYLIB || cmd == LC_ID_DYLIB ||
           cmd == LC_LAZY_LOAD_DYLIB || cmd == 0x80000023 /* LC_LOAD_UPWARD_DYLIB */;
}

void scrubMachoPaths(const struct mach_header_64* hdr, const char* needle, const char* replace) {
    if (!hdr || hdr->magic != MH_MAGIC_64) return;
    uintptr_t cur = (uintptr_t)hdr + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < hdr->ncmds; i++) {
        struct load_command* lc = (struct load_command*)cur;
        if (!lc || lc->cmdsize < 8) break;
        if (isDylibCommand(lc->cmd)) {
            const struct dylib_command* dc = (const struct dylib_command*)lc;
            const uint32_t nameOff = dc->dylib.name.offset;
            if (nameOff < lc->cmdsize) {
                char* path = (char*)lc + nameOff;
                const size_t avail = lc->cmdsize - nameOff;
                if (avail > strlen(replace) + 1 && strstr(path, needle)) {
                    char buf[128];
                    memset(buf, 0, sizeof(buf));
                    strlcpy(buf, replace, sizeof(buf));
                    const size_t n = avail < sizeof(buf) ? avail : sizeof(buf);
                    writeCodeMemory(path, buf, n);
                }
            }
        }
        cur += lc->cmdsize;
    }
}

uintptr_t gSelfHeader = 0;

const struct dyld_all_image_infos* allImageInfos() {
    typedef const struct dyld_all_image_infos* (*GetAII)(void);
    static GetAII fn = nullptr;
    static const void* dataSym = nullptr;
    static bool tried = false;
    if (!tried) {
        tried = true;
        void* handles[4] = { RTLD_DEFAULT, nullptr, nullptr, nullptr };
        int nh = 1;
        void* h1 = dlopen("/usr/lib/system/libdyld.dylib", RTLD_LAZY);
        if (h1) handles[nh++] = h1;
        void* h2 = dlopen("/usr/lib/libdyld.dylib", RTLD_LAZY);
        if (h2) handles[nh++] = h2;
        for (int i = 0; i < nh && !fn; i++) {
            fn = (GetAII)dlsym(handles[i], "_dyld_get_all_image_infos");
            if (!fn) fn = (GetAII)dlsym(handles[i], "__dyld_get_all_image_infos");
        }
        if (!fn) {
            for (int i = 0; i < nh && !dataSym; i++) {
                dataSym = dlsym(handles[i], "_dyld_all_image_infos");
                if (!dataSym) dataSym = dlsym(handles[i], "__dyld_all_image_infos");
                if (!dataSym) dataSym = dlsym(handles[i], "dyld_all_image_infos");
            }
        }
    }
    if (fn) return fn();
    if (dataSym) return (const struct dyld_all_image_infos*)dataSym;
    return nullptr;
}

bool imageHiddenNow() {
    if (!gSelfHeader) return false;
    const uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        if ((uintptr_t)_dyld_get_image_header(i) == gSelfHeader) return false;
    }
    return true;
}

bool gScrubbed = false;

void scrubHeaders() {
    if (gScrubbed) return;
    Dl_info info;
    if (!dladdr((void*)&scrubHeaders, &info) || !info.dli_fbase) return;
    gSelfHeader = (uintptr_t)info.dli_fbase;
    // Our own LC_ID_DYLIB.
    scrubMachoPaths((const struct mach_header_64*)gSelfHeader, "dclient", kFakeSelfPath);
    // The LC_LOAD_DYLIB command that loads us lives in UnityFramework.
    const uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const char* nm = _dyld_get_image_name(i);
        if (!nm || !strstr(nm, "UnityFramework")) continue;
        const struct mach_header_64* h =
            (const struct mach_header_64*)_dyld_get_image_header(i);
        if (h && h->magic == MH_MAGIC_64) {
            scrubMachoPaths(h, "dclient", kFakeSelfPath);
        }
        break;
    }
    gScrubbed = true;
}

void hideOwnImage() {
    if (!gSelfHeader) {
        Dl_info info;
        if (!dladdr((void*)&hideOwnImage, &info) || !info.dli_fbase) return;
        gSelfHeader = (uintptr_t)info.dli_fbase;
    }
    struct dyld_all_image_infos* ai =
        const_cast<struct dyld_all_image_infos*>(allImageInfos());
    if (!ai || !ai->infoArray) return;
    const uint32_t n = ai->infoArrayCount;
    if (n == 0) return;
    struct dyld_image_info* arr = const_cast<struct dyld_image_info*>(ai->infoArray);
    for (uint32_t i = 0; i < n; i++) {
        if ((uintptr_t)arr[i].imageLoadAddress != gSelfHeader) continue;
        for (uint32_t j = i + 1; j < n; j++) arr[j - 1] = arr[j];
        ai->infoArrayCount = n - 1;
        break;
    }
}

} // namespace

namespace antiban {

void install() {
    scrubHeaders();
    hideOwnImage();
}

void tick() {
    if (!gScrubbed) scrubHeaders();
    hideOwnImage();
}

const char* status() {
    return imageHiddenNow() ? "hidden" : "visible";
}

} // namespace antiban
