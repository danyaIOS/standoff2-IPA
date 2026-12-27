#pragma once
#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <vector>
#include <mach/mach.h>
#include <mach-o/loader.h>
#include <mach-o/dyld.h>

namespace mem {

// Read game memory without ever writing to it and without dereferencing
// pointers that could be stale. vm_read_overwrite costs one syscall but
// never crashes the host process, which keeps the game stable and makes
// the cheat behaviour less "unusual" for the anti-cheat.
template <typename T>
inline bool read(uintptr_t addr, T& out) {
    if (addr < 0x10000ULL) return false;
    vm_size_t got = 0;
    kern_return_t kr = vm_read_overwrite(mach_task_self(),
        (mach_vm_address_t)addr, sizeof(T), (mach_vm_address_t)&out, &got);
    return kr == KERN_SUCCESS && got == sizeof(T);
}

template <typename T>
inline T readOr(uintptr_t addr, T fallback = T()) {
    T v = fallback;
    read(addr, v);
    return v;
}

struct ImageRange { uintptr_t base = 0; size_t size = 0; };

inline bool textRangeOf(const struct mach_header_64* hdr, ImageRange& out) {
    if (!hdr) return false;
    uintptr_t cur = (uintptr_t)hdr + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < hdr->ncmds; i++) {
        const struct load_command* lc = (const struct load_command*)cur;
        if (!lc) return false;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64* seg =
                (const struct segment_command_64*)lc;
            if (strncmp(seg->segname, "__TEXT", 16) == 0) {
                out.base = (uintptr_t)hdr;
                out.size = (size_t)seg->vmsize;
                return true;
            }
        }
        cur += lc->cmdsize;
    }
    return false;
}

inline uint32_t imageCount() {
    return _dyld_image_count();
}

// __TEXT bounds of any loaded image; index 0 is the main executable.
inline bool textRange(uint32_t index, ImageRange& out) {
    if (index >= _dyld_image_count()) return false;
    return textRangeOf((const struct mach_header_64*)_dyld_get_image_header(index), out);
}

// Bounds of the __TEXT segment of the main executable (the game binary).
inline bool mainImage(ImageRange& out) {
    return textRange(0, out);
}

// Pattern scan, e.g. "48 8B 05 ?? ?? ?? ?? C3". Returns 0 when not found.
inline uintptr_t findPattern(uintptr_t start, size_t size, const char* sig) {
    if (!start || !size || !sig) return 0;
    std::vector<int> pat;
    for (const char* p = sig; *p; ) {
        while (*p == ' ') p++;
        if (!*p) break;
        if (p[0] == '?' && p[1] == '?') { pat.push_back(-1); p += 2; continue; }
        unsigned v = 0;
        int digits = 0;
        while (*p) {
            char c = *p;
            unsigned d;
            if (c >= '0' && c <= '9') d = c - '0';
            else if (c >= 'A' && c <= 'F') d = c - 'A' + 10;
            else if (c >= 'a' && c <= 'f') d = c - 'a' + 10;
            else break;
            v = (v << 4) | d;
            digits++;
            p++;
            if (digits == 2) break;
        }
        if (digits == 0) break;
        pat.push_back((int)v);
    }
    if (pat.size() < 4 || pat.size() > size) return 0;
    const uint8_t* base = (const uint8_t*)start;
    const size_t n = pat.size();
    for (size_t i = 0; i + n <= size; i++) {
        size_t j = 0;
        for (; j < n; j++) {
            if (pat[j] >= 0 && base[i + j] != (uint8_t)pat[j]) break;
        }
        if (j == n) return start + i;
    }
    return 0;
}

} // namespace mem
