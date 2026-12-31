#import "cheat.hpp"
#import "obf.hpp"
#import <mach-o/dyld.h>
#import <mach-o/dyld_images.h>
#import <dlfcn.h>
#include <string.h>

// ---------------------------------------------------------------------------
// dclient stealth layer (Standoff 2, iOS 15 .. 27.4).
//
// Passive only: no libc/dyld hooks and no ObjC method swizzles, so every
// Foundation / UIKit / dyld call in the game behaves exactly as in an
// untouched build. The single active step is taking our own dylib out of
// dyld_all_image_infos: Warden fingerprints the number of loaded dylibs, and
// with this entry removed the process looks like it has no extra library at
// all. Warden (or dyld itself, after a later dlopen) can rebuild that list,
// so the frame ticker calls antiban::tick() to take the entry out again.
//
// Everything else is passive: XOR-encoded strings (obf.hpp), stripped local
// symbols, no logs / files / network.
// ---------------------------------------------------------------------------

namespace {

uintptr_t gSelfHeader = 0;

const struct dyld_all_image_infos* allImageInfos() {
    typedef const struct dyld_all_image_infos* (*GetAII)(void);
    static GetAII fn = nullptr;
    static bool tried = false;
    if (!tried) {
        tried = true;
        fn = (GetAII)dlsym(RTLD_DEFAULT, "_dyld_get_all_image_infos");
        if (!fn) fn = (GetAII)dlsym(RTLD_DEFAULT, "__dyld_get_all_image_infos");
    }
    if (fn) return fn();
    // Data symbol: dlsym returns the address of the struct itself.
    const void* sym = dlsym(RTLD_DEFAULT, "_dyld_all_image_infos");
    if (!sym) sym = dlsym(RTLD_DEFAULT, "__dyld_all_image_infos");
    return (const struct dyld_all_image_infos*)sym;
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
    hideOwnImage();
}

void tick() {
    hideOwnImage();
}

} // namespace antiban
