#import "cheat.hpp"
#import "obf.hpp"
#import <mach-o/dyld.h>
#import <mach-o/dyld_images.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#import <mach/task_info.h>
#import <dlfcn.h>
#include <string.h>
#include <stdio.h>
#include <stdint.h>
#if __has_include(<ptrauth.h>)
#include <ptrauth.h>
#endif

extern "C" kern_return_t vm_protect(vm_map_t target_task, vm_address_t address,
                                    vm_size_t size, boolean_t set_maximum,
                                    vm_prot_t new_protection);

// ---------------------------------------------------------------------------
// dclient stealth layer (Standoff 2, iOS 15 .. 27.4), lansense-style.
//
// No libc/dyld hooks and no ObjC swizzles. Active steps are limited to our own
// traces:
//  1. Rewrite the Mach-O load command that points to dclient.dylib (inside
//     UnityFramework) and our LC_ID_DYLIB in memory to a system-looking path.
//  2. Remove our entry from dyld_all_image_infos so Warden's "dylib count"
//     fingerprint sees the same number of libraries as a clean game.
//     dyld_all_image_infos is located without dlsym: by walking libdyld's
//     export trie, with a memory scan of libdyld's data segments as fallback.
// The frame ticker re-applies both checks.
// ---------------------------------------------------------------------------

namespace {

const char* const kFakeSelfPath = "/usr/lib/libAccessibility.dylib";

uintptr_t gSelfHeader = 0;
bool gScrubbed = false;

struct dyld_all_image_infos* gAllImages = nullptr;
struct dyld_image_info* gInfoArray = nullptr;
uint32_t* gInfoCount = nullptr;
const char* gLocateMethod = "none";

bool readMem(uintptr_t addr, void* out, size_t len) {
    if (addr < 0x10000ULL || !out || len == 0) return false;
    vm_size_t got = 0;
    kern_return_t kr = vm_read_overwrite(mach_task_self(), (mach_vm_address_t)addr,
                                         (mach_vm_size_t)len, (mach_vm_address_t)out, &got);
    return kr == KERN_SUCCESS && got == len;
}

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

void writeCodeMemory(void* dst, const void* src, size_t len) {
    if (!dst || !src || len == 0) return;
    makeWritable(dst, len);
    memcpy(dst, src, len);
    const uintptr_t page = 0x3FFF;
    uintptr_t start = (uintptr_t)dst & ~page;
    uintptr_t end = ((uintptr_t)dst + len + page) & ~page;
    vm_protect(mach_task_self(), (vm_address_t)start, (vm_size_t)(end - start), false,
               VM_PROT_READ | VM_PROT_EXECUTE);
}

bool isDylibCommand(uint32_t cmd) {
    return cmd == LC_LOAD_DYLIB || cmd == LC_LOAD_WEAK_DYLIB ||
           cmd == LC_REEXPORT_DYLIB || cmd == LC_ID_DYLIB ||
           cmd == LC_LAZY_LOAD_DYLIB || cmd == 0x80000023 /* LC_LOAD_UPWARD_DYLIB */;
}

void scrubMachoPaths(const struct mach_header_64* hdr, const char* needle, const char* replace,
                     bool convertLoadCmd) {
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
                    (void)convertLoadCmd;
                }
            }
        }
        cur += lc->cmdsize;
    }
}

// ---- export trie of libdyld -----------------------------------------------

uint64_t readUleb(const uint8_t* p, size_t size, size_t& pos) {
    uint64_t r = 0;
    int bit = 0;
    while (pos < size) {
        uint8_t b = p[pos++];
        r |= (uint64_t)(b & 0x7F) << bit;
        if ((b & 0x80) == 0) break;
        bit += 7;
        if (bit > 63) break;
    }
    return r;
}

bool trieFind(const uint8_t* p, size_t size, size_t node, const char* want,
              uint64_t& addrOut, uint64_t& flagsOut, int depth) {
    if (!p || node >= size || depth > 96) return false;
    size_t pos = node;
    const uint64_t termSize = readUleb(p, size, pos);
    if (termSize != 0) {
        const size_t termStart = pos;
        const uint64_t flags = readUleb(p, size, pos);
        uint64_t addr = 0;
        if (flags & 0x08 /* reexport */) {
            // skip: ordinal + importName
            readUleb(p, size, pos);
            while (pos < size && p[pos]) pos++;
            if (pos < size) pos++;
        } else {
            addr = readUleb(p, size, pos);
        }
        (void)termStart;
        if (strcmp(want, "") == 0) {
            addrOut = addr;
            flagsOut = flags;
            return true;
        }
        pos = termStart + (size_t)termSize;
    }
    if (pos >= size) return false;
    const uint8_t childCount = p[pos++];
    for (uint8_t c = 0; c < childCount; c++) {
        if (pos >= size) return false;
        char edge[256];
        size_t el = 0;
        while (pos < size && p[pos] && el + 1 < sizeof(edge)) edge[el++] = (char)p[pos++];
        edge[el] = 0;
        if (pos < size) pos++; // skip terminator
        const uint64_t child = readUleb(p, size, pos);
        char next[512];
        snprintf(next, sizeof(next), "%s%s", want, edge);
        if (trieFind(p, size, (size_t)child, next, addrOut, flagsOut, depth + 1)) return true;
        // also try matching child prefix directly against full path: handled by recursion with want prefix
    }
    return false;
}

// Trie lookup by full path: walk guided by the symbol name.
bool trieLookup(const uint8_t* p, size_t size, const char* symbol, uint64_t& addrOut, uint64_t& flagsOut) {
    size_t pos = 0;
    size_t node = 0;
    size_t slen = strlen(symbol);
    size_t si = 0;
    for (int guard = 0; guard < 200; guard++) {
        if (node >= size) return false;
        pos = node;
        const uint64_t termSize = readUleb(p, size, pos);
        if (termSize != 0) {
            const size_t termStart = pos;
            if (si == slen) {
                const uint64_t flags = readUleb(p, size, pos);
                if (!(flags & 0x08)) {
                    addrOut = readUleb(p, size, pos);
                } else {
                    addrOut = 0;
                }
                flagsOut = flags;
                return true;
            }
            pos = termStart + (size_t)termSize;
        }
        if (pos >= size) return false;
        const uint8_t childCount = p[pos++];
        bool moved = false;
        for (uint8_t c = 0; c < childCount; c++) {
            if (pos >= size) return false;
            char edge[256];
            size_t el = 0;
            while (pos < size && p[pos] && el + 1 < sizeof(edge)) edge[el++] = (char)p[pos++];
            edge[el] = 0;
            if (pos < size) pos++;
            const uint64_t child = readUleb(p, size, pos);
            const size_t match = strlen(edge);
            if (si + match <= slen && strncmp(symbol + si, edge, match) == 0) {
                si += match;
                node = (size_t)child;
                moved = true;
                break;
            }
        }
        if (!moved) return false;
    }
    return false;
}

// ---- locating dyld_all_image_infos ----------------------------------------

bool looksLikeMachHeader(uintptr_t a) {
    if (a < 0x10000) return false;
    uint32_t m = 0;
    if (!readMem(a, &m, 4)) return false;
    return m == MH_MAGIC_64 || m == MH_MAGIC || m == 0xbebafeca || m == 0xcafebabe;
}

bool acceptAllImages(uintptr_t addr) {
    if (addr < 0x10000) return false;
    struct dyld_all_image_infos tmp;
    if (!readMem(addr, &tmp, sizeof(tmp))) return false;
    if (!tmp.infoArray || tmp.infoArrayCount < 2 || tmp.infoArrayCount > 200000) return false;
    if (tmp.version > 100000) return false;
    struct dyld_image_info e0, e1;
    const uintptr_t arr = (uintptr_t)tmp.infoArray;
    if (!readMem(arr, &e0, sizeof(e0))) return false;
    if (!looksLikeMachHeader((uintptr_t)e0.imageLoadAddress)) return false;
    if (!readMem(arr + sizeof(struct dyld_image_info), &e1, sizeof(e1))) return false;
    if (!looksLikeMachHeader((uintptr_t)e1.imageLoadAddress)) return false;
    gAllImages = (struct dyld_all_image_infos*)addr;
    gInfoArray = const_cast<struct dyld_image_info*>(tmp.infoArray);
    gInfoCount = &gAllImages->infoArrayCount;
    return true;
}

bool addressInImage(const struct mach_header_64* hdr, intptr_t slide, uintptr_t addr) {
    if (!hdr || hdr->magic != MH_MAGIC_64) return false;
    uintptr_t cur = (uintptr_t)hdr + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < hdr->ncmds; i++) {
        const struct load_command* lc = (const struct load_command*)cur;
        if (!lc || lc->cmdsize < 8) break;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64* seg = (const struct segment_command_64*)lc;
            const uintptr_t base = (uintptr_t)(seg->vmaddr + slide);
            if (addr >= base && addr < base + seg->vmsize) return true;
        }
        cur += lc->cmdsize;
    }
    return false;
}

void locateByTrie(uint32_t dyldIdx) {
    const struct mach_header_64* hdr =
        (const struct mach_header_64*)_dyld_get_image_header(dyldIdx);
    if (!hdr || hdr->magic != MH_MAGIC_64) return;
    const intptr_t slide = _dyld_get_image_vmaddr_slide(dyldIdx);

    uint64_t textVmaddr = 0;
    const struct segment_command_64* linkedit = nullptr;
    uint32_t expOff = 0, expSize = 0;
    uintptr_t cur = (uintptr_t)hdr + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < hdr->ncmds; i++) {
        const struct load_command* lc = (const struct load_command*)cur;
        if (!lc || lc->cmdsize < 8) break;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64* seg = (const struct segment_command_64*)lc;
            if (strncmp(seg->segname, "__TEXT", 16) == 0) textVmaddr = seg->vmaddr;
            if (strncmp(seg->segname, "__LINKEDIT", 16) == 0) linkedit = seg;
        } else if (lc->cmd == LC_DYLD_EXPORTS_TRIE) {
            const struct linkedit_data_command* e = (const struct linkedit_data_command*)lc;
            expOff = e->dataoff;
            expSize = e->datasize;
        } else if (lc->cmd == LC_DYLD_INFO_ONLY || lc->cmd == LC_DYLD_INFO) {
            const struct dyld_info_command* d = (const struct dyld_info_command*)lc;
            if (!expSize) { expOff = d->export_off; expSize = d->export_size; }
        }
        cur += lc->cmdsize;
    }
    if (!linkedit || !expSize) return;
    const uintptr_t baseDelta = (uintptr_t)hdr - textVmaddr;
    const uintptr_t linkeditAddr = baseDelta + linkedit->vmaddr;
    const uintptr_t trieAddr = linkeditAddr + (expOff - linkedit->fileoff);
    const uint8_t* trie = (const uint8_t*)trieAddr;

    static const char* kNames[] = {
        "_dyld_all_image_infos", "__dyld_all_image_infos", "dyld_all_image_infos",
    };
    for (const char* name : kNames) {
        uint64_t off = 0, flags = 0;
        if (!trieLookup(trie, expSize, name, off, flags)) continue;
        if (flags & 0x08) continue;
        const uintptr_t addr = (uintptr_t)hdr + off;
        if (acceptAllImages(addr)) { gLocateMethod = "trie-data"; return; }
        uintptr_t ptr = 0;
        if (readMem(addr, &ptr, sizeof(ptr)) && acceptAllImages(ptr)) {
            gLocateMethod = "trie-ptr";
            return;
        }
    }

    static const char* kFnNames[] = {
        "_dyld_get_all_image_infos", "__dyld_get_all_image_infos",
        "dyld_get_all_image_infos", nullptr,
    };
    for (int i = 0; kFnNames[i]; i++) {
        uint64_t off = 0, flags = 0;
        if (!trieLookup(trie, expSize, kFnNames[i], off, flags)) continue;
        if (flags & 0x08) continue;
        const uintptr_t addr = (uintptr_t)hdr + off;
        if (!addressInImage(hdr, slide, addr)) continue;
        typedef const struct dyld_all_image_infos* (*Fn)(void);
        const struct dyld_all_image_infos* a = ((Fn)addr)();
        if (a && acceptAllImages((uintptr_t)a)) {
            gLocateMethod = "trie-fn";
            return;
        }
    }
}

void locateByScan(uint32_t dyldIdx) {
    const struct mach_header_64* hdr =
        (const struct mach_header_64*)_dyld_get_image_header(dyldIdx);
    if (!hdr || hdr->magic != MH_MAGIC_64) return;
    const uint32_t nImgs = _dyld_image_count();
    if (nImgs < 4) return;
    const uintptr_t mainHdr = (uintptr_t)_dyld_get_image_header(0);
    const uintptr_t hdr1 = (uintptr_t)_dyld_get_image_header(1);
    uint64_t textVmaddr = 0;
    uintptr_t cur = (uintptr_t)hdr + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < hdr->ncmds; i++) {
        const struct load_command* lc = (const struct load_command*)cur;
        if (!lc || lc->cmdsize < 8) break;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64* seg = (const struct segment_command_64*)lc;
            if (strncmp(seg->segname, "__TEXT", 16) == 0) textVmaddr = seg->vmaddr;
        }
        cur += lc->cmdsize;
    }
    const uintptr_t baseDelta = (uintptr_t)hdr - textVmaddr;

    // Pass 1: find the infoArray (a pointer to an array starting with mainHdr).
    uintptr_t arrAddr = 0;
    // Pass 2: find the struct holding (version, count, infoArray).
    for (int pass = 0; pass < 2 && !gAllImages; pass++) {
        cur = (uintptr_t)hdr + sizeof(struct mach_header_64);
        for (uint32_t i = 0; i < hdr->ncmds && !gAllImages; i++) {
            const struct load_command* lc = (const struct load_command*)cur;
            if (!lc || lc->cmdsize < 8) break;
            if (lc->cmd == LC_SEGMENT_64) {
                const struct segment_command_64* seg = (const struct segment_command_64*)lc;
                const bool dataSeg = strstr(seg->segname, "DATA") != nullptr ||
                                     strncmp(seg->segname, "__AUTH", 6) == 0;
                if (dataSeg) {
                    const uintptr_t segBase = baseDelta + seg->vmaddr;
                    const size_t segSize = (size_t)seg->vmsize;
                    if (segSize > 0 && segSize < 64 * 1024 * 1024) {
                        for (uintptr_t off = 0; off + 8 <= segSize; off += 8) {
                            uintptr_t v = 0;
                            if (!readMem(segBase + off, &v, sizeof(v))) break;
                            if (pass == 0) {
                                if (v < 0x10000) continue;
                                uintptr_t e0 = 0, e1 = 0;
                                if (!readMem(v, &e0, sizeof(e0))) continue;
                                if (e0 != mainHdr) continue;
                                if (!readMem(v + 24, &e1, sizeof(e1))) continue;
                                if (e1 != hdr1) continue;
                                arrAddr = v;
                                break;
                            } else {
                                if (!arrAddr) return;
                                uint32_t cnt = 0;
                                uintptr_t arr = 0;
                                if (!readMem(segBase + off + 4, &cnt, sizeof(cnt))) break;
                                if (!readMem(segBase + off + 8, &arr, sizeof(arr))) break;
                                if (arr != arrAddr || cnt != nImgs) continue;
                                uint32_t ver = 0;
                                readMem(segBase + off, &ver, sizeof(ver));
                                if (ver < 1 || ver > 100) continue;
                                gAllImages = (struct dyld_all_image_infos*)(segBase + off);
                                gInfoArray = (struct dyld_image_info*)arrAddr;
                                gInfoCount = &gAllImages->infoArrayCount;
                                gLocateMethod = "scan";
                                break;
                            }
                        }
                    }
                }
            }
            cur += lc->cmdsize;
        }
    }
}

bool validateAllImagesStruct(uintptr_t addr, uintptr_t mainHdr, uintptr_t hdr1) {
    struct dyld_all_image_infos tmp;
    if (!readMem(addr, &tmp, sizeof(tmp))) return false;
    if (!tmp.infoArray || tmp.infoArrayCount < 4 || tmp.infoArrayCount > 100000) return false;
    if (tmp.version > 100000) return false;
    struct dyld_image_info e0, e1;
    const uintptr_t arr = (uintptr_t)tmp.infoArray;
    if (!readMem(arr, &e0, sizeof(e0))) return false;
    if ((uintptr_t)e0.imageLoadAddress != mainHdr) return false;
    if (!readMem(arr + sizeof(struct dyld_image_info), &e1, sizeof(e1))) return false;
    if ((uintptr_t)e1.imageLoadAddress != hdr1) return false;
    gAllImages = (struct dyld_all_image_infos*)addr;
    gInfoArray = const_cast<struct dyld_image_info*>(tmp.infoArray);
    gInfoCount = &gAllImages->infoArrayCount;
    return true;
}

void tryDlsymLocate() {
    const uintptr_t mainHdr = (uintptr_t)_dyld_get_image_header(0);
    const uintptr_t hdr1 = (uintptr_t)_dyld_get_image_header(1);
    void* handles[4] = { RTLD_DEFAULT, nullptr, nullptr, nullptr };
    int nh = 1;
    void* h1 = dlopen("/usr/lib/system/libdyld.dylib", RTLD_LAZY);
    if (h1) handles[nh++] = h1;
    void* h2 = dlopen("/usr/lib/libdyld.dylib", RTLD_LAZY);
    if (h2) handles[nh++] = h2;
    for (int i = 0; i < nh && !gAllImages; i++) {
        typedef const struct dyld_all_image_infos* (*Fn)(void);
        const char* fnames[] = { "_dyld_get_all_image_infos", "__dyld_get_all_image_infos",
                                 "dyld_get_all_image_infos" };
        for (const char* n : fnames) {
            Fn fn = (Fn)dlsym(handles[i], n);
            if (!fn) continue;
            const struct dyld_all_image_infos* ai = fn();
            if (ai && acceptAllImages((uintptr_t)ai)) {
                gLocateMethod = "dlsym-fn";
                return;
            }
        }
        const char* dnames[] = { "_dyld_all_image_infos", "__dyld_all_image_infos",
                                 "dyld_all_image_infos" };
        for (const char* n : dnames) {
            const void* p = dlsym(handles[i], n);
            if (!p) continue;
            if (acceptAllImages((uintptr_t)p)) {
                gLocateMethod = "dlsym-data";
                return;
            }
            uintptr_t ptr = 0;
            if (readMem((uintptr_t)p, &ptr, sizeof(ptr)) && acceptAllImages(ptr)) {
                gLocateMethod = "dlsym-ptr";
                return;
            }
        }
    }
}

void locateByAllImagesScan() {
    const uint32_t n = _dyld_image_count();
    if (n < 4) return;
    const uintptr_t mainHdr = (uintptr_t)_dyld_get_image_header(0);
    const uintptr_t hdr1 = (uintptr_t)_dyld_get_image_header(1);
    for (uint32_t i = 0; i < n && !gAllImages; i++) {
        const struct mach_header_64* hdr =
            (const struct mach_header_64*)_dyld_get_image_header(i);
        if (!hdr || hdr->magic != MH_MAGIC_64) continue;
        if ((uintptr_t)hdr == gSelfHeader) continue;
        const intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        uintptr_t cur = (uintptr_t)hdr + sizeof(struct mach_header_64);
        for (uint32_t c = 0; c < hdr->ncmds && !gAllImages; c++) {
            const struct load_command* lc = (const struct load_command*)cur;
            if (!lc || lc->cmdsize < 8) break;
            if (lc->cmd == LC_SEGMENT_64) {
                const struct segment_command_64* seg = (const struct segment_command_64*)lc;
                const bool isData = strstr(seg->segname, "DATA") != nullptr ||
                                    strncmp(seg->segname, "__AUTH", 6) == 0;
                if (isData) {
                    const uintptr_t segBase = (uintptr_t)(seg->vmaddr + slide);
                    const size_t segSize = (size_t)seg->vmsize;
                    if (segSize > 16 && segSize < 32 * 1024 * 1024) {
                        for (size_t off = 0; off + 16 <= segSize; off += 8) {
                            uint32_t ver = 0, cnt = 0;
                            uintptr_t arr = 0;
                            memcpy(&ver, (const void*)(segBase + off), 4);
                            if (ver > 100000) continue;
                            memcpy(&cnt, (const void*)(segBase + off + 4), 4);
                            if (cnt < 2 || cnt > 200000) continue;
                            memcpy(&arr, (const void*)(segBase + off + 8), 8);
                            if (arr < 0x10000) continue;
                            struct dyld_image_info e0, e1;
                            if (!readMem(arr, &e0, sizeof(e0))) continue;
                            if (!looksLikeMachHeader((uintptr_t)e0.imageLoadAddress)) continue;
                            if (!readMem(arr + sizeof(struct dyld_image_info), &e1, sizeof(e1))) continue;
                            if (!looksLikeMachHeader((uintptr_t)e1.imageLoadAddress)) continue;
                            gAllImages = (struct dyld_all_image_infos*)(segBase + off);
                            gInfoArray = (struct dyld_image_info*)arr;
                            gInfoCount = &gAllImages->infoArrayCount;
                            gLocateMethod = "scan-all";
                            break;
                        }
                    }
                }
            }
            cur += lc->cmdsize;
        }
    }
}

bool locateInHeaderSegments(const struct mach_header_64* hdr, intptr_t slide) {
    const uint32_t n = _dyld_image_count();
    if (n < 4) return false;
    const uintptr_t mainHdr = (uintptr_t)_dyld_get_image_header(0);
    const uintptr_t hdr1 = (uintptr_t)_dyld_get_image_header(1);
    uintptr_t cur = (uintptr_t)hdr + sizeof(struct mach_header_64);
    for (uint32_t c = 0; c < hdr->ncmds && !gAllImages; c++) {
        struct load_command lc;
        if (!readMem(cur, &lc, sizeof(lc)) || lc.cmdsize < 8 || lc.cmdsize > 65536) break;
        if (lc.cmd == LC_SEGMENT_64) {
            struct segment_command_64 seg;
            if (readMem(cur, &seg, sizeof(seg))) {
                const bool isData = strstr(seg.segname, "DATA") != nullptr ||
                                    strncmp(seg.segname, "__AUTH", 6) == 0;
                if (isData) {
                    const uintptr_t base = (uintptr_t)(seg.vmaddr + slide);
                    const size_t size = (size_t)seg.vmsize;
                    if (size > 16 && size < 64 * 1024 * 1024) {
                        for (size_t off = 0; off + 16 <= size; off += 8) {
                            uint32_t ver = 0, cnt = 0;
                            uintptr_t arr = 0;
                            memcpy(&ver, (const void*)(base + off), 4);
                            if (ver > 100000) continue;
                            memcpy(&cnt, (const void*)(base + off + 4), 4);
                            if (cnt < 2 || cnt > 200000) continue;
                            memcpy(&arr, (const void*)(base + off + 8), 8);
                            if (arr < 0x10000) continue;
                            struct dyld_image_info e0, e1;
                            if (!readMem(arr, &e0, sizeof(e0))) continue;
                            if (!looksLikeMachHeader((uintptr_t)e0.imageLoadAddress)) continue;
                            if (!readMem(arr + sizeof(struct dyld_image_info), &e1, sizeof(e1))) continue;
                            if (!looksLikeMachHeader((uintptr_t)e1.imageLoadAddress)) continue;
                            gAllImages = (struct dyld_all_image_infos*)(base + off);
                            gInfoArray = (struct dyld_image_info*)arr;
                            gInfoCount = &gAllImages->infoArrayCount;
                            gLocateMethod = "scan-all";
                            return true;
                        }
                    }
                }
            }
        }
        cur += lc.cmdsize;
    }
    return false;
}

// dyld itself is not always listed among the loaded images, so look for the
// Mach-O image that owns the code of _dyld_image_count by scanning pages below
// its address, then search that image's data segments.
void locateNearDyldApi() {
    const uintptr_t fn = (uintptr_t)&_dyld_image_count;
    if (fn < 0x10000) return;
    uintptr_t cand = fn & ~(uintptr_t)0x3FFF;
    for (int step = 0; step < 16384 && !gAllImages; step++, cand -= 0x4000) {
        if (cand < 0x10000) break;
        uint32_t magic = 0;
        if (!readMem(cand, &magic, 4)) continue;
        if (magic != MH_MAGIC_64) continue;
        struct mach_header_64 h;
        if (!readMem(cand, &h, sizeof(h))) continue;
        if (h.ncmds < 2 || h.ncmds > 8192) continue;
        uintptr_t lcur = cand + sizeof(h);
        uint64_t textVm = 0, textSize = 0;
        bool foundText = false;
        for (uint32_t i = 0; i < h.ncmds; i++) {
            struct load_command lc;
            if (!readMem(lcur, &lc, sizeof(lc))) break;
            if (lc.cmdsize < 8 || lc.cmdsize > 65536) break;
            if (lc.cmd == LC_SEGMENT_64) {
                struct segment_command_64 seg;
                if (readMem(lcur, &seg, sizeof(seg))) {
                    if (strncmp(seg.segname, "__TEXT", 16) == 0) {
                        textVm = seg.vmaddr;
                        textSize = seg.vmsize;
                        foundText = true;
                    }
                }
            }
            lcur += lc.cmdsize;
        }
        if (!foundText) continue;
        const uintptr_t baseDelta = cand - (uintptr_t)textVm;
        const uintptr_t textStart = baseDelta + (uintptr_t)textVm;
        if (fn < textStart || fn >= textStart + (uintptr_t)textSize) continue;
        if (locateInHeaderSegments((const struct mach_header_64*)cand, (intptr_t)baseDelta)) {
            gLocateMethod = "near-dyld";
            return;
        }
    }
}

void locateDyldInfo() {
    if (gAllImages) return;
    static CFAbsoluteTime lastTry = 0;
    static int attempts = 0;
    if (attempts >= 3) return;
    const CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (lastTry > 0 && now - lastTry < 2.0) return;
    lastTry = now;
    attempts++;

    // Preferred method: the kernel knows where dyld keeps its image list.
    {
        struct task_dyld_info tdi;
        memset(&tdi, 0, sizeof(tdi));
        mach_msg_type_number_t count = TASK_DYLD_INFO_COUNT;
        kern_return_t kr = task_info(mach_task_self(), TASK_DYLD_INFO,
                                     (task_info_t)&tdi, &count);
        if (kr == KERN_SUCCESS && tdi.all_image_info_addr) {
            const uintptr_t addr = (uintptr_t)tdi.all_image_info_addr;
            struct dyld_all_image_infos tmp;
            if (readMem(addr, &tmp, sizeof(tmp)) && tmp.infoArray &&
                tmp.infoArrayCount >= 2 && tmp.infoArrayCount <= 200000) {
                struct dyld_image_info e0;
                if (readMem((uintptr_t)tmp.infoArray, &e0, sizeof(e0)) &&
                    looksLikeMachHeader((uintptr_t)e0.imageLoadAddress)) {
                    gAllImages = (struct dyld_all_image_infos*)addr;
                    gInfoArray = const_cast<struct dyld_image_info*>(tmp.infoArray);
                    gInfoCount = &gAllImages->infoArrayCount;
                    gLocateMethod = "task-info";
                    return;
                }
            }
        }
    }

    tryDlsymLocate();
    if (gAllImages) return;
    locateByAllImagesScan();
    if (gAllImages) return;
    locateNearDyldApi();
    if (gAllImages) return;
    const uint32_t n = _dyld_image_count();
    uint32_t dyldIdx = 0;
    for (uint32_t i = 1; i < n; i++) {
        const char* nm = _dyld_get_image_name(i);
        if (!nm) continue;
        if (strstr(nm, "libdyld") || strstr(nm, "/dyld")) { dyldIdx = i; break; }
    }
    if (dyldIdx != 0) {
        locateByTrie(dyldIdx);
        if (!gAllImages) locateByScan(dyldIdx);
    }
    if (!gAllImages) {
        gLocateMethod = dyldIdx ? "scanfail" : "nodyld";
    }
}

int gHideIdx = -1;
uint32_t gHideN = 0;
uint32_t gHideAfter = 0;
int gHideW = -1;

void hideOwnImage() {
    if (!gSelfHeader) {
        Dl_info info;
        if (!dladdr((void*)&hideOwnImage, &info) || !info.dli_fbase) return;
        gSelfHeader = (uintptr_t)info.dli_fbase;
    }
    if (!gAllImages) locateDyldInfo();
    if (!gAllImages) return;

    const uint32_t n = _dyld_image_count();
    if (n == 0) return;
    uint32_t idx = 0xFFFFFFFFu;
    for (uint32_t i = 0; i < n; i++) {
        if ((uintptr_t)_dyld_get_image_header(i) == gSelfHeader) { idx = i; break; }
    }
    if (idx == 0xFFFFFFFFu) return; // already hidden

    gInfoArray = const_cast<struct dyld_image_info*>(gAllImages->infoArray);
    gInfoCount = &gAllImages->infoArrayCount;
    if (!gInfoArray || !gInfoCount) return;
    const uint32_t an = *gInfoCount;
    gHideIdx = (int)idx;
    gHideN = n;
    gHideAfter = an;
    if (an == 0) return;

    // Prefer the index reported by dyld itself; fall back to a scan of the
    // info array (header or dclient path) when it is shorter.
    uint32_t use = idx;
    if (use >= an) {
        use = 0xFFFFFFFFu;
        for (uint32_t i = 0; i < an; i++) {
            if ((uintptr_t)gInfoArray[i].imageLoadAddress == gSelfHeader) { use = i; break; }
            const char* nm = gInfoArray[i].imageFilePath;
            if (nm && strstr(nm, "dclient")) { use = i; break; }
        }
        if (use == 0xFFFFFFFFu) return;
    }
    gHideW = makeWritable(gInfoArray, (size_t)an * sizeof(struct dyld_image_info)) ? 1 : 0;
    if (!gHideW) return;
    for (uint32_t j = use + 1; j < an; j++) gInfoArray[j - 1] = gInfoArray[j];
    if (makeWritable(gInfoCount, sizeof(uint32_t))) {
        *gInfoCount = an - 1;
    }
}

bool imageHiddenNow() {
    if (!gSelfHeader) return false;
    const uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        if ((uintptr_t)_dyld_get_image_header(i) == gSelfHeader) return false;
    }
    return true;
}

// ---- lansense-style Warden patch -------------------------------------------
// Warden lives inside UnityFramework and calls the dyld image APIs through
// its own GOT. We replace those GOT slots with filtered wrappers that skip
// our dylib, so Warden counts/ sees exactly the same images as in a clean
// game, even if the system list itself cannot be edited.

bool gWardenPatched = false;
bool gWardenScanDone = false;
bool gWardenFilter = false;
int gSelfIndex = -1;

uint32_t (*gRealImageCount)(void) = nullptr;
const char* (*gRealImageName)(uint32_t) = nullptr;
const struct mach_header* (*gRealImageHeader)(uint32_t) = nullptr;

bool selfInRealList(void) {
    if (gSelfIndex < 0 || !gRealImageHeader || !gSelfHeader) return false;
    return (uintptr_t)gRealImageHeader((uint32_t)gSelfIndex) == gSelfHeader;
}

bool filterActive(void) {
    return gWardenFilter && selfInRealList();
}

uint32_t wardenImageCount(void) {
    if (!gRealImageCount) return 0;
    const uint32_t n = gRealImageCount();
    if (n > 0 && filterActive()) return n - 1;
    return n;
}

const struct mach_header* wardenImageHeader(uint32_t idx) {
    if (!gRealImageHeader) return nullptr;
    if (!filterActive()) return gRealImageHeader(idx);
    const uint32_t real = (idx >= (uint32_t)gSelfIndex) ? idx + 1 : idx;
    return gRealImageHeader(real);
}

const char* wardenImageName(uint32_t idx) {
    if (!gRealImageName) return nullptr;
    if (!filterActive()) return gRealImageName(idx);
    const uint32_t real = (idx >= (uint32_t)gSelfIndex) ? idx + 1 : idx;
    return gRealImageName(real);
}

uintptr_t stripAuth(uintptr_t p) {
#if __has_feature(ptrauth_calls)
    return (uintptr_t)ptrauth_strip((void*)p, ptrauth_key_asia);
#else
    return p;
#endif
}

bool authEquals(uintptr_t original, uintptr_t expectedRaw, uintptr_t disc) {
#if __has_feature(ptrauth_calls)
    void* a = ptrauth_auth_data((void*)original, ptrauth_key_asia, disc);
    if (((uintptr_t)a >> 48) != 0) return false;
    return (uintptr_t)a == expectedRaw;
#else
    (void)original; (void)disc;
    return original == expectedRaw;
#endif
}

// Build the value to store in a UnityFramework GOT slot. The slot may be a
// plain pointer (arm64 / non-authenticated GOT) or an arm64e authenticated
// pointer whose discriminator is the address of the slot (or 0). We verify
// which scheme the original pointer uses by authenticating it with the real
// dyld function address; if none matches, the slot is left untouched.
uintptr_t makeReplacementPtr(uintptr_t original, uintptr_t expectedRaw,
                             uintptr_t slotAddr, void* replacement) {
    const uintptr_t rawRepl = stripAuth((uintptr_t)replacement);
    if (original == expectedRaw || original == rawRepl) return rawRepl;
#if __has_feature(ptrauth_calls)
    if ((original >> 48) == 0) return rawRepl;
    const uintptr_t discs[4] = {
        0,
        slotAddr,
        slotAddr & ~(uintptr_t)0x7,
        slotAddr & ~(uintptr_t)0xFFF,
    };
    for (int i = 0; i < 4; i++) {
        if (!authEquals(original, expectedRaw, discs[i])) continue;
        void* signedPtr =
            ptrauth_sign_unauthenticated((void*)rawRepl, ptrauth_key_asia, discs[i]);
        return (uintptr_t)signedPtr;
    }
    return 0; // unknown format: do not risk a crash
#else
    (void)expectedRaw; (void)slotAddr;
    return rawRepl;
#endif
}

bool isGotSection(const char* sectname) {
    static const char* kNames[] = {
        "__got", "__auth_got", "__la_symbol_ptr", "__nl_symbol_ptr", "__auth_ptr",
    };
    for (const char* n : kNames) {
        if (strncmp(sectname, n, 16) == 0) return true;
    }
    return false;
}

void patchWardenImports() {
    if (gWardenPatched || gWardenScanDone) return;
    if (!gSelfHeader) return;
    if (!gRealImageCount) gRealImageCount = _dyld_image_count;
    if (!gRealImageName) gRealImageName = _dyld_get_image_name;
    if (!gRealImageHeader) gRealImageHeader = _dyld_get_image_header;

    const uint32_t n = _dyld_image_count();
    const struct mach_header_64* uf = nullptr;
    intptr_t ufSlide = 0;
    for (uint32_t i = 0; i < n; i++) {
        const struct mach_header* h = _dyld_get_image_header(i);
        if ((uintptr_t)h == gSelfHeader) gSelfIndex = (int)i;
        if (uf) continue;
        const char* nm = _dyld_get_image_name(i);
        if (!nm || !strstr(nm, "UnityFramework")) continue;
        uf = (const struct mach_header_64*)h;
        ufSlide = _dyld_get_image_vmaddr_slide(i);
    }
    if (!uf || uf->magic != MH_MAGIC_64) return; // image not loaded yet: retry later
    gWardenScanDone = true;

    const uintptr_t mask = 0x0000FFFFFFFFFFFFULL;
    const uintptr_t realCount = stripAuth((uintptr_t)&_dyld_image_count);
    const uintptr_t realName = stripAuth((uintptr_t)&_dyld_get_image_name);
    const uintptr_t realHeader = stripAuth((uintptr_t)&_dyld_get_image_header);
    bool gotCount = false, gotName = false, gotHeader = false;

    uintptr_t cur = (uintptr_t)uf + sizeof(struct mach_header_64);
    for (uint32_t c = 0; c < uf->ncmds; c++) {
        struct load_command lc;
        if (!readMem(cur, &lc, sizeof(lc)) || lc.cmdsize < 8 || lc.cmdsize > 65536) break;
        if (lc.cmd == LC_SEGMENT_64) {
            struct segment_command_64 seg;
            if (readMem(cur, &seg, sizeof(seg)) && seg.nsects > 0 && seg.nsects < 4096) {
                for (uint32_t s = 0; s < seg.nsects; s++) {
                    struct section_64 sect;
                    const uintptr_t sAddr = cur + sizeof(struct segment_command_64) +
                                            (uintptr_t)s * sizeof(struct section_64);
                    if (!readMem(sAddr, &sect, sizeof(sect))) break;
                    if (!isGotSection(sect.sectname)) continue;
                    const uintptr_t base = (uintptr_t)(sect.addr + ufSlide);
                    const size_t size = (size_t)sect.size;
                    if (size < 8 || size > 8 * 1024 * 1024) continue;
                    for (size_t off = 0; off + 8 <= size; off += 8) {
                        uintptr_t val = 0;
                        if (!readMem(base + off, &val, 8)) break;
                        const uintptr_t low = val & mask;
                        void* repl = nullptr;
                        uintptr_t expected = 0;
                        int which = -1;
                        if (!gotCount && low == (realCount & mask)) {
                            which = 0; expected = realCount; repl = (void*)&wardenImageCount;
                        } else if (!gotName && low == (realName & mask)) {
                            which = 1; expected = realName; repl = (void*)&wardenImageName;
                        } else if (!gotHeader && low == (realHeader & mask)) {
                            which = 2; expected = realHeader; repl = (void*)&wardenImageHeader;
                        }
                        if (!repl) continue;
                        const uintptr_t slotAddr = base + off;
                        const uintptr_t newVal =
                            makeReplacementPtr(val, expected, slotAddr, repl);
                        if (!newVal) continue; // leave unknown slot untouched
                        makeWritable((void*)slotAddr, 8);
                        memcpy((void*)slotAddr, &newVal, 8);
                        if (which == 0) gotCount = true;
                        else if (which == 1) gotName = true;
                        else gotHeader = true;
                        if (gotCount && gotName && gotHeader) {
                            gWardenFilter = true;
                            gWardenPatched = true;
                            return;
                        }
                    }
                }
            }
        }
        cur += lc.cmdsize;
    }
    gWardenPatched = gotCount && gotName && gotHeader;
    gWardenFilter = gWardenPatched;
}

void scrubHeaders() {    if (gScrubbed) return;
    Dl_info info;
    if (!dladdr((void*)&scrubHeaders, &info) || !info.dli_fbase) return;
    gSelfHeader = (uintptr_t)info.dli_fbase;
    scrubMachoPaths((const struct mach_header_64*)gSelfHeader, "dclient", kFakeSelfPath, false);
    const uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const struct mach_header_64* h =
            (const struct mach_header_64*)_dyld_get_image_header(i);
        if ((uintptr_t)h == gSelfHeader) continue;
        const char* nm = _dyld_get_image_name(i);
        if (!nm || !strstr(nm, "UnityFramework")) continue;
        if (h && h->magic == MH_MAGIC_64) {
            scrubMachoPaths(h, "dclient", kFakeSelfPath, false);
        }
    }
    gScrubbed = true;
}

bool gNameScrubbed = false;

// Fallback when the dyld image list cannot be modified: dyld keeps its own
// copy of the install path, so overwrite it or _dyld_get_image_name() still
// exposes "dclient.dylib".
void scrubDyldName() {
    if (gNameScrubbed || !gSelfHeader) return;
    const uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const struct mach_header_64* h =
            (const struct mach_header_64*)_dyld_get_image_header(i);
        if ((uintptr_t)h != gSelfHeader) continue;
        const char* nm = _dyld_get_image_name(i);
        if (nm && strstr(nm, "dclient")) {
            const size_t need = strlen(kFakeSelfPath) + 1;
            if (strlen(nm) >= need && makeWritable((void*)nm, need)) {
                memcpy((void*)nm, kFakeSelfPath, need);
            }
        }
        gNameScrubbed = true;
        break;
    }
}

} // namespace

namespace antiban {

void install() {
    id saved = [[NSUserDefaults standardUserDefaults] objectForKey:OBFNS("dc.antiBanEnabled")];
    if (saved && ![saved boolValue]) return;
    scrubHeaders();
    hideOwnImage();
    if (!imageHiddenNow()) scrubDyldName();
    // Warden validates its own GOT for hooks, so the GOT replacement is kept
    // disabled: it made the game crash right after login while Warden ran its
    // fingerprint check. dyld list hiding + path masking are used instead.
}

void tick() {
    id saved = [[NSUserDefaults standardUserDefaults] objectForKey:OBFNS("dc.antiBanEnabled")];
    if (saved && ![saved boolValue]) return;
    if (!gScrubbed) scrubHeaders();
    hideOwnImage();
    if (!imageHiddenNow()) scrubDyldName();
}

const char* status() {
    if (imageHiddenNow()) return "hidden";
    if (gWardenPatched) return "hidden(warden)";
    if (gAllImages) return "visible";
    if (gScrubbed) return "scrub";
    static char buf[48];
    snprintf(buf, sizeof(buf), "no ptr(%s)", gLocateMethod);
    return buf;
}

const char* debugLine() {
    static char buf[128];
    snprintf(buf, sizeof(buf), "loc=%s idx=%d n=%u cnt=%u after=%u w=%d",
             gLocateMethod, gHideIdx, gHideN, gHideAfter, _dyld_image_count(), gHideW);
    return buf;
}

} // namespace antiban
