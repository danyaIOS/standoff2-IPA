#import "cheat.hpp"
#import "il2cpp.hpp"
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

std::string collect() {
    std::string out;
    out += "=== SilentEye dump ===\n";
    out += game::resolvedSummary();
    out += "\n";

    if (!il2::load()) {
        out += "il2cpp api: not available (images=";
        out += std::to_string(_dyld_image_count());
        out += ", handles=";
        out += std::to_string(il2::imageHandles().size());
        out += ")\n";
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
