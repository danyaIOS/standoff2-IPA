#import "cheat.hpp"
#import "il2cpp.hpp"
#import "obf.hpp"
#include <stdio.h>
#include <string.h>
#include <ctype.h>
#include <algorithm>
#include <string>
#include <vector>
#include <mach-o/dyld.h>

// ---------------------------------------------------------------------------
// In-game metadata dumper: walks every il2cpp class, keeps the candidates
// that look like gameplay objects (players / match root / anything with a
// health / team / dead / transform field) and renders them as text that the
// menu copies to the clipboard. No PC, no Frida and no disassembler needed.
// ---------------------------------------------------------------------------

namespace dump {
namespace {

using namespace il2;

bool icontains(const char* s, const char* sub) {
    if (!s || !sub || !*sub) return false;
    const size_t n = strlen(sub);
    for (const char* p = s; *p; p++) {
        size_t i = 0;
        while (i < n && p[i] &&
               tolower((unsigned char)p[i]) == tolower((unsigned char)sub[i])) i++;
        if (i == n) return true;
    }
    return false;
}

std::vector<void*> allImages() {
    std::vector<void*> v;
    if (!api.domain_get || !api.domain_get_assemblies) return v;
    void* domain = api.domain_get();
    if (!domain) return v;
    size_t count = 0;
    void** asms = api.domain_get_assemblies(domain, &count);
    for (size_t i = 0; i < count && asms; i++) {
        void* img = api.assembly_get_image(asms[i]);
        if (img) v.push_back(img);
    }
    return v;
}

int classScore(const char* name) {
    static const char* kNames[] = {
        "player", "character", "avatar", "facade", "match", "world",
        "entity", "battle", "team", "enemy", "hero", "role", "actor",
        "pawn", "unit", "weapon", "damage",
    };
    int score = 0;
    for (const char* k : kNames) {
        if (icontains(name, k)) { score += 3; break; }
    }
    return score;
}

int fieldScore(const char* name) {
    static const char* kFields[] = {
        "health", "hp", "team", "dead", "alive", "transform", "position",
    };
    int score = 0;
    for (const char* k : kFields) {
        if (icontains(name, k)) { score += 4; break; }
    }
    return score;
}

struct Candidate {
    std::string text;
    int score = 0;
};

std::string fieldLine(void* field) {
    const char* fn = (api.field_get_name) ? api.field_get_name(field) : nullptr;
    if (!fn) return std::string();
    size_t off = api.field_get_offset ? api.field_get_offset(field) : 0;

    char typeBuf[128] = "";
    if (api.field_get_type && api.type_get_name) {
        void* t = api.field_get_type(field);
        if (t) {
            char* tn = api.type_get_name(t);
            if (tn) {
                snprintf(typeBuf, sizeof(typeBuf), " : %s", tn);
                if (api.free_mem) api.free_mem(tn);
            }
        }
    }

    char line[320];
    snprintf(line, sizeof(line), "    %s%s @ 0x%zx\n", fn, typeBuf, off);
    return std::string(line);
}

} // namespace

#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>
#include <mach/vm_region.h>

// The iOS SDK marks <mach/mach_vm.h> as unsupported; declare the one call
// we need ourselves (the symbol lives in libSystem).
extern "C" kern_return_t mach_vm_region(mach_port_t target_task,
                                        mach_vm_address_t* address,
                                        mach_vm_size_t* size,
                                        vm_region_flavor_t flavor,
                                        vm_region_info_t info,
                                        mach_msg_type_number_t* infoCnt,
                                        mach_port_t* object_name);

namespace {

// --- diagnostics: which Unity images exist and what they export ------------

bool nameInteresting(const char* nm) {
    if (!nm) return false;
    static const std::string kBrand = OBF("dclient");
    return strstr(nm, "Shadow") || strstr(nm, "Tracker") || strstr(nm, "Unity") ||
           strstr(nm, "il2cpp") || strstr(nm, kBrand.c_str());
}

std::string unityImageList() {
    std::string out;
    const uint32_t n = _dyld_image_count();
    out += "images: " + std::to_string(n) + "\n";
    for (uint32_t i = 0; i < n; i++) {
        const char* nm = _dyld_get_image_name(i);
        if (!nm) continue;
        if (i != 0 && !nameInteresting(nm)) continue;
        out += "  [" + std::to_string(i) + "] " + nm + "\n";
    }
    return out;
}

struct TrieWalker {
    const uint8_t* base = nullptr;
    size_t size = 0;
    int maxNames = 0;
    int shown = 0;
    std::string out;

    size_t uleb(size_t& p) const {
        uint64_t result = 0;
        int bit = 0;
        while (p < size) {
            uint8_t b = base[p++];
            result |= (uint64_t)(b & 0x7Fu) << bit;
            if ((b & 0x80u) == 0) break;
            bit += 7;
            if (bit > 63) break;
        }
        return (size_t)result;
    }

    void walk(size_t node, std::string& prefix) {
        if (node >= size || shown >= maxNames || !base) return;
        size_t p = node;
        size_t term = uleb(p);
        if (term != 0) {
            if (strstr(prefix.c_str(), "il2cpp")) {
                out += "    export: ";
                out += prefix;
                out += "\n";
                shown++;
            }
            p += term;
            if (p >= size) return;
        }
        if (p >= size) return;
        uint8_t childCount = base[p++];
        for (uint8_t c = 0; c < childCount && shown < maxNames; c++) {
            if (p >= size) return;
            std::string edge;
            while (p < size && base[p] != 0) edge.push_back((char)base[p++]);
            if (p >= size) return;
            p++; // skip the terminator
            size_t child = uleb(p);
            std::string np = prefix + edge;
            walk(child, np);
        }
    }
};

std::string unitySymbols(uint32_t index, int maxNames) {
    std::string out;
    const struct mach_header_64* hdr =
        (const struct mach_header_64*)_dyld_get_image_header(index);
    if (!hdr || hdr->magic != MH_MAGIC_64) return out;
    const intptr_t slide = _dyld_get_image_vmaddr_slide(index);

    const struct symtab_command* symtab = nullptr;
    const struct segment_command_64* linkedit = nullptr;
    const struct dyld_info_command* dyldInfo = nullptr;
    const struct linkedit_data_command* expTrie = nullptr;

    uintptr_t cur = (uintptr_t)hdr + sizeof(struct mach_header_64);
    for (uint32_t c = 0; c < hdr->ncmds; c++) {
        const struct load_command* lc = (const struct load_command*)cur;
        if (!lc) break;
        if (lc->cmd == LC_SYMTAB) {
            symtab = (const struct symtab_command*)lc;
        } else if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64* seg = (const struct segment_command_64*)lc;
            if (strncmp(seg->segname, "__LINKEDIT", 16) == 0) linkedit = seg;
        } else if (lc->cmd == LC_DYLD_INFO || lc->cmd == LC_DYLD_INFO_ONLY) {
            dyldInfo = (const struct dyld_info_command*)lc;
        } else if (lc->cmd == LC_DYLD_EXPORTS_TRIE) {
            expTrie = (const struct linkedit_data_command*)lc;
        }
        cur += lc->cmdsize;
    }
    if (!linkedit) {
        out += "  linkedit: none\n";
        return out;
    }

    int count = 0;
    if (symtab && symtab->nsyms) {
        out += "  symtab: " + std::to_string(symtab->nsyms) + " symbols\n";
        const uintptr_t symBase = (uintptr_t)linkedit->vmaddr + slide +
                                  (symtab->symoff - linkedit->fileoff);
        const uintptr_t strBase = (uintptr_t)linkedit->vmaddr + slide +
                                  (symtab->stroff - linkedit->fileoff);
        const struct nlist_64* syms = (const struct nlist_64*)symBase;
        const char* strs = (const char*)strBase;
        for (uint32_t s = 0; s < symtab->nsyms && count < maxNames; s++) {
            if (symtab->strsize && syms[s].n_un.n_strx >= symtab->strsize) continue;
            const char* sn = strs + syms[s].n_un.n_strx;
            if (icontains(sn, "il2cpp")) {
                out += "    sym: ";
                out += sn;
                out += "\n";
                count++;
            }
        }
    } else {
        out += "  symtab: none\n";
    }

    const uint8_t* trie = nullptr;
    size_t trieSize = 0;
    uint32_t off = 0, sz = 0;
    if (expTrie) { off = expTrie->dataoff; sz = expTrie->datasize; }
    else if (dyldInfo) { off = dyldInfo->export_off; sz = dyldInfo->export_size; }
    if (sz) {
        trie = (const uint8_t*)((uintptr_t)linkedit->vmaddr + slide +
                                (off - linkedit->fileoff));
        trieSize = sz;
    }
    if (trie && trieSize) {
        TrieWalker w;
        w.base = trie;
        w.size = trieSize;
        w.maxNames = maxNames - count;
        if (w.maxNames > 0) {
            std::string prefix;
            w.walk(0, prefix);
            out += w.out;
        }
    } else {
        out += "  exports: none\n";
    }
    return out;
}

std::string unityDiagnostics() {
    std::string out = "\n=== unity images ===\n";
    out += unityImageList();
    const uint32_t n = _dyld_image_count();
    int checked = 0;
    for (uint32_t i = 0; i < n && checked < 2; i++) {
        const char* nm = _dyld_get_image_name(i);
        if (!nm) continue;
        if (i != 0) continue; // only the main ShadowTrackerExtra image
        out += "=== symbols in [" + std::to_string(i) + "] ";
        out += nm;
        out += " ===\n";
        out += unitySymbols(i, 40);
        checked++;
    }
    return out;
}

// --- memory probe: no il2cpp API exported, so look for the metadata directly

struct ScanRegion {
    uintptr_t addr = 0;
    size_t size = 0;
    vm_prot_t prot = 0;
};

std::vector<ScanRegion> listRegions() {
    std::vector<ScanRegion> out;
    mach_vm_address_t addr = 0;
    for (int guard = 0; guard < 40000; guard++) {
        mach_vm_size_t size = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t object = MACH_PORT_NULL;
        kern_return_t kr = mach_vm_region(mach_task_self(), &addr, &size,
                                          VM_REGION_BASIC_INFO_64,
                                          (vm_region_info_t)&info, &count, &object);
        if (kr != KERN_SUCCESS) break;
        ScanRegion r;
        r.addr = (uintptr_t)addr;
        r.size = (size_t)size;
        r.prot = info.protection;
        out.push_back(r);
        if (size == 0) break;
        addr += size;
    }
    return out;
}

struct NameHit {
    uintptr_t addr = 0;
    int nameIdx = 0;
};

std::string probeText() {
    std::string out;
    out += "\n=== probe ===\n";
    const std::vector<ScanRegion> regs = listRegions();
    out += "regions: " + std::to_string(regs.size()) + "\n";

    static const char* kNames[] = { "GameFacade", "UAEPlayer", "Player", "health" };
    const int kNameCount = 4;

    std::vector<NameHit> hits;
    size_t scanned = 0;

    for (const ScanRegion& r : regs) {
        if (!(r.prot & VM_PROT_READ)) continue;
        if (r.prot & VM_PROT_EXECUTE) continue;
        if (r.size < 16 || r.size > (size_t)400 * 1024 * 1024) continue;
        if (scanned > (size_t)1200 * 1024 * 1024) break;
        scanned += r.size;

        for (int ni = 0; ni < kNameCount; ni++) {
            const char* name = kNames[ni];
            const size_t m = strlen(name) + 1; // exact string incl. terminator
            if (r.size < m) continue;
            const uint8_t* p = (const uint8_t*)r.addr;
            const uint8_t* end = p + r.size - m;
            const uint8_t* q = p;
            while (q <= end && hits.size() < 80) {
                const void* f = memchr(q, (unsigned char)name[0], (size_t)(end - q) + 1);
                if (!f) break;
                q = (const uint8_t*)f;
                if (memcmp(q, name, m) == 0) {
                    NameHit h;
                    h.addr = (uintptr_t)q;
                    h.nameIdx = ni;
                    hits.push_back(h);
                    q += m;
                } else {
                    q++;
                }
            }
        }
    }

    out += "scanned bytes: " + std::to_string(scanned) + "\n";
    out += "string hits: " + std::to_string(hits.size()) + "\n";
    for (const NameHit& h : hits) {
        char buf[160];
        snprintf(buf, sizeof(buf), "  str %s @ 0x%llx\n",
                 kNames[h.nameIdx], (unsigned long long)h.addr);
        out += buf;
    }

    out += "class candidates:\n";
    int found = 0;
    size_t scanned2 = 0;
    for (const ScanRegion& r : regs) {
        if (!(r.prot & VM_PROT_READ) || !(r.prot & VM_PROT_WRITE)) continue;
        if (r.size < 32 || r.size > (size_t)800 * 1024 * 1024) continue;
        if (scanned2 > (size_t)1200 * 1024 * 1024) break;
        scanned2 += r.size;

        const uintptr_t* p = (const uintptr_t*)r.addr;
        const size_t n = r.size / sizeof(uintptr_t);
        for (size_t i = 2; i < n && found < 24; i++) {
            const uintptr_t v = p[i];
            for (const NameHit& h : hits) {
                if (v != h.addr) continue;

                const uintptr_t at = r.addr + i * sizeof(uintptr_t);
                char buf[256];
                snprintf(buf, sizeof(buf), "  %s <- ptr @ 0x%llx, base(-0x10) 0x%llx\n",
                         kNames[h.nameIdx], (unsigned long long)at, (unsigned long long)(at - 0x10));
                out += buf;

                // raw dump of the candidate object head
                const uint8_t* d = (const uint8_t*)(at - 0x10);
                for (int row = 0; row < 0x80; row += 16) {
                    char line[96];
                    int pos = snprintf(line, sizeof(line), "    %04x:", row);
                    for (int c = 0; c < 16; c++) {
                        pos += snprintf(line + pos, sizeof(line) - (size_t)pos,
                                        " %02x", d[row + c]);
                    }
                    out += line;
                    out += "\n";
                }
                found++;
                break;
            }
        }
    }
    out += "candidates: " + std::to_string(found) +
           ", scanned2: " + std::to_string(scanned2) + "\n";
    return out;
}

} // namespace

std::string collect() {
    std::string out;
    out += OBF("=== dclient dump ===");
    out += "\n";
    out += game::resolvedSummary();
    out += "\n";
    out += unityDiagnostics();
    out += "\n=== classes ===\n";

    if (!il2::load()) {
        out += "il2cpp api: not available (images=";
        out += std::to_string(_dyld_image_count());
        out += ", handles=";
        out += std::to_string(il2::imageHandles().size());
        out += ")\n";
        out += probeText();
        return out;
    }
    if (!api.image_get_class_count || !api.image_get_class || !api.class_get_fields) {
        out += "il2cpp class enumeration: not available in this Unity build\n";
        return out;
    }

    std::vector<Candidate> cands;

    for (void* img : allImages()) {
        const char* iname = api.image_get_name ? api.image_get_name(img) : nullptr;
        if (!iname) iname = "?";

        size_t cc = api.image_get_class_count(img);
        if (cc > 200000) continue; // sanity

        for (size_t i = 0; i < cc; i++) {
            void* k = api.image_get_class(img, i);
            if (!k) continue;
            const char* kn = api.class_get_name ? api.class_get_name(k) : nullptr;
            if (!kn || !*kn) continue;

            int score = classScore(kn);

            std::string fields;
            int shown = 0;
            void* iter = nullptr;
            void* f = nullptr;
            while ((f = api.class_get_fields(k, &iter)) != nullptr) {
                const char* fn = api.field_get_name ? api.field_get_name(f) : nullptr;
                if (!fn) continue;
                score += fieldScore(fn);
                if (shown < 200) {
                    std::string line = fieldLine(f);
                    if (!line.empty()) { fields += line; shown++; }
                }
            }

            if (score <= 0 || fields.empty()) continue;

            std::string t;
            t += "\n=== ";
            t += iname;
            t += " :: ";
            const char* ns = api.class_get_namespace ? api.class_get_namespace(k) : nullptr;
            if (ns && *ns) { t += ns; t += "."; }
            t += kn;
            t += " (score=";
            t += std::to_string(score);
            t += ")\n";
            t += fields;

            Candidate c;
            c.text = t;
            c.score = score;
            cands.push_back(c);
        }
    }

    std::sort(cands.begin(), cands.end(),
              [](const Candidate& a, const Candidate& b) { return a.score > b.score; });

    size_t total = 0;
    int emitted = 0;
    for (const Candidate& c : cands) {
        if (emitted >= 150 || total > 180000) break;
        out += c.text;
        total += c.text.size();
        emitted++;
    }

    out += "\n=== end: ";
    out += std::to_string(emitted);
    out += " classes of ";
    out += std::to_string(cands.size());
    out += " candidates ===\n";
    return out;
}

} // namespace dump
