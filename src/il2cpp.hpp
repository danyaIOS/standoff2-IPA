#pragma once
#include <stdint.h>
#include <stddef.h>
#include <dlfcn.h>

// Minimal runtime binding of the il2cpp API exported by UnityFramework.
// Nothing is linked at build time: every entry point is looked up with
// dlsym, which keeps the dylib free of import-table entries a scanner
// could match against.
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
    void*        (*object_get_class)(void* obj);
    uint32_t     (*array_length)(void* array);
    const char*  (*class_get_namespace)(void* klass);
    void*        (*image_get_class)(void* image, size_t index);
    size_t       (*image_get_class_count)(void* image);
    void*        (*class_get_fields)(void* klass, void** iter);
    const char*  (*field_get_name)(void* field);
    void*        (*field_get_type)(void* field);
    char*        (*type_get_name)(void* type);
    void         (*free_mem)(void* ptr);
};

inline Api api{};

inline bool load() {
    static bool tried = false;
    static bool ok = false;
    if (tried) return ok;
    tried = true;

    auto S = [](const char* n) -> void* { return dlsym(RTLD_DEFAULT, n); };
    api.domain_get                 = (decltype(api.domain_get))S("il2cpp_domain_get");
    api.domain_get_assemblies      = (decltype(api.domain_get_assemblies))S("il2cpp_domain_get_assemblies");
    api.assembly_get_image         = (decltype(api.assembly_get_image))S("il2cpp_assembly_get_image");
    api.class_from_name            = (decltype(api.class_from_name))S("il2cpp_class_from_name");
    api.image_get_name             = (decltype(api.image_get_name))S("il2cpp_image_get_name");
    api.class_get_name             = (decltype(api.class_get_name))S("il2cpp_class_get_name");
    api.class_get_field_from_name  = (decltype(api.class_get_field_from_name))S("il2cpp_class_get_field_from_name");
    api.field_get_offset           = (decltype(api.field_get_offset))S("il2cpp_field_get_offset");
    api.class_get_parent           = (decltype(api.class_get_parent))S("il2cpp_class_get_parent");
    api.class_get_method_from_name = (decltype(api.class_get_method_from_name))S("il2cpp_class_get_method_from_name");
    api.resolve_icall              = (decltype(api.resolve_icall))S("il2cpp_resolve_icall");
    api.field_static_get_value     = (decltype(api.field_static_get_value))S("il2cpp_field_static_get_value");
    api.object_get_class           = (decltype(api.object_get_class))S("il2cpp_object_get_class");
    api.array_length               = (decltype(api.array_length))S("il2cpp_array_length");
    api.class_get_namespace        = (decltype(api.class_get_namespace))S("il2cpp_class_get_namespace");
    api.image_get_class            = (decltype(api.image_get_class))S("il2cpp_image_get_class");
    api.image_get_class_count      = (decltype(api.image_get_class_count))S("il2cpp_image_get_class_count");
    api.class_get_fields           = (decltype(api.class_get_fields))S("il2cpp_class_get_fields");
    api.field_get_name             = (decltype(api.field_get_name))S("il2cpp_field_get_name");
    api.field_get_type             = (decltype(api.field_get_type))S("il2cpp_field_get_type");
    api.type_get_name              = (decltype(api.type_get_name))S("il2cpp_type_get_name");
    api.free_mem                   = (decltype(api.free_mem))S("il2cpp_free");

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
    // elements start here (offset 32 on 64-bit)
    inline uintptr_t data() const { return (uintptr_t)this + 32; }
};

} // namespace il2
