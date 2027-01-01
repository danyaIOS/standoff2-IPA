#pragma once
#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <dlfcn.h>
#include <vector>
#include <atomic>
#include <dispatch/dispatch.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>

// Minimal runtime binding of the il2cpp API exported by UnityFramework.
// Nothing is linked at build time: every entry point is looked up at runtime.
//
// Loading is split in two stages so the game's main thread is never blocked:
//   1. beginLoad() tries the fast dlsym path on UnityFramework right away;
//   2. if some symbols are not exported via dlsym, a background thread scans
//      UnityFramework's LC_SYMTAB and finishes the binding.
// Call ready() from the main thread once beginLoad() has been kicked off.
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
    void*        (*runtime_invoke)(void* method, void* obj, void** params, void** exc);
    void*        (*object_unbox)(void* obj);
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
    void*        (*method_get_return_type)(void* method);
    void         (*free_mem)(void* ptr);
};

inline Api api{};

// ---- symbol lookup --------------------------------------------------------

inline bool nameMatches(const char* sym, const char* want) {
    if (!sym || !want) return false;
    if (strcmp(sym, want) == 0) return true;
    // Mach-O C symbols carry a leading underscore.
    return sym[0] == '_' && strcmp(sym + 1, want) == 0;
}

// Full handle list (all images), built lazily only by the background binder
// and by the in-game class dumper.
inline std::vector<void*>& imageHandles() {
    static std::vector<void*> handles;
    static bool built = false;
    if (built) return handles;
    built = true;
    const uint32_t n = _dyld_image_count();
    void* self = dlopen(NULL, RTLD_NOW);
    if (self) handles.push_back(self);
    for (uint32_t i = 0; i < n; i++) {
        const char* nm = _dyld_get_image_name(i);
        if (!nm) continue;
        void* h = dlopen(nm, RTLD_NOW | RTLD_NOLOAD);
        if (h) handles.push_back(h);
    }
    return handles;
}

// Scan LC_SYMTAB of UnityFramework (then the main executable) for a symbol.
// Slow on huge binaries: only ever called from the background binder.
inline uintptr_t scanSymtab(const char* name) {
    const uint32_t imageCount = _dyld_image_count();
    for (int pass = 0; pass < 2; pass++) {
        for (uint32_t i = 0; i < imageCount; i++) {
            const char* imgName = _dyld_get_image_name(i);
            const bool isUnity = imgName && strstr(imgName, "UnityFramework") != nullptr;
            if (pass == 0 && !isUnity) continue;
            if (pass == 1 && (i != 0 || isUnity)) continue;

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
    }
    return 0;
}

// Fast lookup: RTLD_DEFAULT + the UnityFramework handle only.
inline void* quickSymbol(const char* name) {
    void* p = dlsym(RTLD_DEFAULT, name);
    if (p) return p;

    static void* unityHandle = nullptr;
    if (!unityHandle) {
        const uint32_t n = _dyld_image_count();
        for (uint32_t i = 0; i < n; i++) {
            const char* nm = _dyld_get_image_name(i);
            if (!nm || !strstr(nm, "UnityFramework")) continue;
            void* h = dlopen(nm, RTLD_NOW | RTLD_NOLOAD);
            if (!h) h = dlopen(nm, RTLD_NOW);
            if (h) { unityHandle = h; break; }
        }
    }
    if (unityHandle) p = dlsym(unityHandle, name);
    return p;
}

// Complete lookup, including the symtab scan (background thread only).
inline void* fullSymbol(const char* name) {
    void* p = quickSymbol(name);
    if (p) return p;
    for (void* h : imageHandles()) {
        if (!h) continue;
        p = dlsym(h, name);
        if (p) return p;
    }
    return (void*)scanSymtab(name);
}

inline bool coreReady() {
    return api.domain_get && api.domain_get_assemblies && api.assembly_get_image &&
           api.class_from_name && api.class_get_method_from_name &&
           api.class_get_field_from_name && api.field_get_offset &&
           api.class_get_name && api.runtime_invoke && api.object_unbox &&
           api.class_get_type && api.type_get_object;
}

inline void bindAll(bool full) {
    auto R = [full](const char* n) -> void* {
        return full ? fullSymbol(n) : quickSymbol(n);
    };
    api.domain_get                 = (decltype(api.domain_get))R("il2cpp_domain_get");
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
    api.runtime_invoke             = (decltype(api.runtime_invoke))R("il2cpp_runtime_invoke");
    api.object_unbox               = (decltype(api.object_unbox))R("il2cpp_object_unbox");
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
    api.method_get_return_type     = (decltype(api.method_get_return_type))R("il2cpp_method_get_return_type");
    api.free_mem                   = (decltype(api.free_mem))R("il2cpp_free");
}

// 0 = not started, 1 = loading, 2 = ready, 3 = failed (game keeps running).
inline std::atomic<int>& loadState() {
    static std::atomic<int> s{0};
    return s;
}

inline void beginLoad() {
    std::atomic<int>& st = loadState();
    int expected = 0;
    if (!st.compare_exchange_strong(expected, 1)) return;

    // Fast path: exported il2cpp API symbols through dlsym.
    bindAll(false);
    if (coreReady()) {
        st.store(2, std::memory_order_release);
        return;
    }

    // Slow path: scan UnityFramework's symbol table off the main thread.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        bindAll(true);
        loadState().store(coreReady() ? 2 : 3, std::memory_order_release);
    });
}

inline bool ready() {
    return loadState().load(std::memory_order_acquire) == 2;
}

inline bool load() {
    beginLoad();
    return ready();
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
