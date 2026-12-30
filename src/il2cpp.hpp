#pragma once
#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <dlfcn.h>
#include <vector>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>

// Minimal runtime binding of the il2cpp API exported by UnityFramework.
// Nothing is linked at build time: every entry point is looked up at runtime.
//
// dlsym(RTLD_DEFAULT) alone is not enough: UnityFramework is loaded by the
// app with a local scope, so its exports are invisible to the global lookup.
// We therefore try the UnityFramework handle first, then every loaded image,
// and as a last resort read the image's LC_SYMTAB (nlist) directly.
namespace il2 {

struct Api {
    void*        (*domain_get)();
    void**       (*domain_get_assemblies)(void* domain, size_t* count);
    void*        (*assembly_get_image)(void* assembly);
    void*        (*class_from_name)(void* image, const char* ns, const char* name);
    const char*  (*image_get_name)(void* image);
    const char*  (*class_get_name)(void* klass);
    void*        (*class_get_field_from_name)(void* klass, const char* name);
    size_t       (*field_get_offset)(void* field);
    void*        (*class_get_parent)(void* klass);
    void*        (*class_get_method_from_name)(void* klass, const char* name, int argc);
    void*        (*resolve_icall)(const char* name);
    void         (*field_static_get_value)(void* field, void* value);
    void         (*field_get_value)(void* obj, void* field, void* value);
    void         (*field_set_value)(void* obj, void* field, const void* value);
    void*        (*object_get_class)(void* obj);
    uint32_t     (*array_length)(void* array);
    const char*  (*class_get_namespace)(void* klass);
    void*        (*image_get_class)(void* image, size_t index);
    size_t       (*image_get_class_count)(void* image);
    void*        (*class_get_fields)(void* klass, void** iter);
    const char*  (*field_get_name)(void* field);
    void*        (*field_get_type)(void* field);
    char*        (*type_get_name)(void* type);
    void*        (*class_get_type)(void* klass);
    void*        (*type_get_object)(void* type);
    void         (*free_mem)(void* ptr);
};

inline Api api{};

// ---- symbol lookup --------------------------------------------------------

inline std::vector<void*>& imageHandles() {
    static std::vector<void*> handles;
    if (handles.empty()) {
        const uint32_t n = _dyld_image_count();
        // UnityFramework goes first: that is where il2cpp lives.
        for (uint32_t pass = 0; pass < 3; pass++) {
            for (uint32_t i = 0; i < n; i++) {
                const char* nm = _dyld_get_image_name(i);
                if (!nm) continue;
                const bool isUnity = strstr(nm, "UnityFramework") != nullptr;
                if ((pass == 0) != isUnity) continue;
                if (pass == 2) continue; // third pass handled below (dlopen(NULL))
                void* h = dlopen(nm, RTLD_NOW | RTLD_NOLOAD);
                if (!h && isUnity) h = dlopen(nm, RTLD_NOW);
                if (h) handles.push_back(h);
            }
        }
        void* self = dlopen(NULL, RTLD_NOW);
        if (self) handles.push_back(self);
    }
    return handles;
}

inline bool nameMatches(const char* sym, const char* want) {
    if (!sym || !want) return false;
    if (strcmp(sym, want) == 0) return true;
    // Mach-O C symbols carry a leading underscore.
    return sym[0] == '_' && strcmp(sym + 1, want) == 0;
}

inline uintptr_t scanSymtab(const char* name) {
    const uint32_t imageCount = _dyld_image_count();
    for (uint32_t i = 0; i < imageCount; i++) {
        const struct mach_header_64* hdr =
            (const struct mach_header_64*)_dyld_get_image_header(i);
        if (!hdr || hdr->magic != MH_MAGIC_64) continue;
        const intptr_t slide = _dyld_get_image_vmaddr_slide(i);

        const struct symtab_command* symtab = nullptr;
        const struct segment_command_64* linkedit = nullptr;
        uintptr_t cur = (uintptr_t)hdr + sizeof(struct mach_header_64);
        for (uint32_t c = 0; c < hdr->ncmds; c++) {
            const struct load_command* lc = (const struct load_command*)cur;
            if (!lc) break;
            if (lc->cmd == LC_SYMTAB) {
                symtab = (const struct symtab_command*)lc;
            } else if (lc->cmd == LC_SEGMENT_64) {
                const struct segment_command_64* seg =
                    (const struct segment_command_64*)lc;
                if (strncmp(seg->segname, "__LINKEDIT", 16) == 0) linkedit = seg;
            }
            cur += lc->cmdsize;
        }
        if (!symtab || !linkedit || symtab->nsyms == 0) continue;

        const uintptr_t symBase = (uintptr_t)linkedit->vmaddr + slide +
                                  (symtab->symoff - linkedit->fileoff);
        const uintptr_t strBase = (uintptr_t)linkedit->vmaddr + slide +
                                  (symtab->stroff - linkedit->fileoff);
        const struct nlist_64* syms = (const struct nlist_64*)symBase;
        const char* strs = (const char*)strBase;

        for (uint32_t s = 0; s < symtab->nsyms; s++) {
            if (symtab->strsize && syms[s].n_un.n_strx >= symtab->strsize) continue;
            const char* sn = strs + syms[s].n_un.n_strx;
            if (!nameMatches(sn, name)) continue;
            if ((syms[s].n_type & N_TYPE) == N_SECT && syms[s].n_value) {
                return (uintptr_t)syms[s].n_value + (uintptr_t)slide;
            }
        }
    }
    return 0;
}

inline void* lookupSymbol(const char* name) {
    void* p = dlsym(RTLD_DEFAULT, name);
    if (p) return p;
    for (void* h : imageHandles()) {
        if (!h) continue;
        p = dlsym(h, name);
        if (p) return p;
    }
    const uintptr_t a = scanSymtab(name);
    return (void*)a;
}

// ---- api binding ----------------------------------------------------------

inline bool load() {
    static bool ok = false;
    if (ok) return ok;

    // Cheap probe first: if the il2cpp API is not reachable yet, do not pay
    // for 20 more lookups on every retry.
    void* probe = lookupSymbol("il2cpp_domain_get");
    if (!probe) return false;

    auto R = [](const char* n) -> void* { return lookupSymbol(n); };
    api.domain_get                 = (decltype(api.domain_get))probe;
    api.domain_get_assemblies      = (decltype(api.domain_get_assemblies))R("il2cpp_domain_get_assemblies");
    api.assembly_get_image         = (decltype(api.assembly_get_image))R("il2cpp_assembly_get_image");
    api.class_from_name            = (decltype(api.class_from_name))R("il2cpp_class_from_name");
    api.image_get_name             = (decltype(api.image_get_name))R("il2cpp_image_get_name");
    api.class_get_name             = (decltype(api.class_get_name))R("il2cpp_class_get_name");
    api.class_get_field_from_name  = (decltype(api.class_get_field_from_name))R("il2cpp_class_get_field_from_name");
    api.field_get_offset           = (decltype(api.field_get_offset))R("il2cpp_field_get_offset");
    api.class_get_parent           = (decltype(api.class_get_parent))R("il2cpp_class_get_parent");
    api.class_get_method_from_name = (decltype(api.class_get_method_from_name))R("il2cpp_class_get_method_from_name");
    api.resolve_icall              = (decltype(api.resolve_icall))R("il2cpp_resolve_icall");
    api.field_static_get_value     = (decltype(api.field_static_get_value))R("il2cpp_field_static_get_value");
    api.field_get_value            = (decltype(api.field_get_value))R("il2cpp_field_get_value");
    api.field_set_value            = (decltype(api.field_set_value))R("il2cpp_field_set_value");
    api.object_get_class           = (decltype(api.object_get_class))R("il2cpp_object_get_class");
    api.array_length               = (decltype(api.array_length))R("il2cpp_array_length");
    api.class_get_namespace        = (decltype(api.class_get_namespace))R("il2cpp_class_get_namespace");
    api.image_get_class            = (decltype(api.image_get_class))R("il2cpp_image_get_class");
    api.image_get_class_count      = (decltype(api.image_get_class_count))R("il2cpp_image_get_class_count");
    api.class_get_fields           = (decltype(api.class_get_fields))R("il2cpp_class_get_fields");
    api.field_get_name             = (decltype(api.field_get_name))R("il2cpp_field_get_name");
    api.field_get_type             = (decltype(api.field_get_type))R("il2cpp_field_get_type");
    api.type_get_name              = (decltype(api.type_get_name))R("il2cpp_type_get_name");
    api.class_get_type             = (decltype(api.class_get_type))R("il2cpp_class_get_type");
    api.type_get_object            = (decltype(api.type_get_object))R("il2cpp_type_get_object");
    api.free_mem                   = (decltype(api.free_mem))R("il2cpp_free");

    ok = api.domain_get && api.domain_get_assemblies && api.assembly_get_image &&
         api.class_from_name && api.class_get_method_from_name;
    return ok;
}

// MethodInfo layout differs a little between Unity versions: the native
// entry point is either the first or the second pointer of the struct.
inline void* methodPointer(void* methodInfo) {
    if (!methodInfo) return nullptr;
    void** words = (void**)methodInfo;
    void* fn = words[0];
    if (!fn) fn = words[1];
    return fn;
}

// Il2CppArray: { Il2CppObject obj; Il2CppArrayBounds* bounds; il2cpp_array_size_t max_length; data ... }
struct Array {
    void* klass;
    void* monitor;
    void* bounds;
    uint64_t maxLength;
    inline uintptr_t data() const { return (uintptr_t)this + 32; }
};

} // namespace il2
