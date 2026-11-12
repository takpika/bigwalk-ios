// Minimal helpers for calling managed code through the il2cpp API exported by GameAssembly.
#pragma once
#import <Foundation/Foundation.h>
#include <stdint.h>

extern "C" {
void* il2cpp_domain_get();
void* il2cpp_domain_assembly_open(void*, const char*);
void* il2cpp_assembly_get_image(void*);
void* il2cpp_class_from_name(void*, const char*, const char*);
void* il2cpp_class_get_method_from_name(void*, const char*, int);
void* il2cpp_string_new(const char*);
void* il2cpp_runtime_invoke(void*, void*, void**, void**);
void* il2cpp_object_unbox(void*);
int il2cpp_string_length(void*);
uint16_t* il2cpp_string_chars(void*);
uintptr_t il2cpp_array_length(void*);
void* il2cpp_array_new(void*, uintptr_t);
void* il2cpp_get_corlib();
void* il2cpp_class_get_methods(void*, void**);
uint32_t il2cpp_method_get_param_count(void*);
void* il2cpp_method_get_param(void*, uint32_t);
const char* il2cpp_method_get_name(void*);
char* il2cpp_type_get_name(void*);
void* il2cpp_class_get_type(void*);
void* il2cpp_type_get_object(void*);
void* il2cpp_object_new(void*);
void* il2cpp_class_get_parent(void*);
void** il2cpp_domain_get_assemblies(void*, size_t*);
const char* il2cpp_image_get_name(void*);
const char* il2cpp_class_get_name(void*);
const char* il2cpp_class_get_namespace(void*);
bool il2cpp_class_is_valuetype(void*);
size_t il2cpp_image_get_class_count(void*);
void* il2cpp_class_get_fields(void*, void**);
const char* il2cpp_field_get_name(void*);
void il2cpp_field_static_get_value(void*, void*);
int il2cpp_field_get_flags(void*);
void* il2cpp_class_get_field_from_name(void*, const char*);
size_t il2cpp_field_get_offset(void*);
void* il2cpp_field_get_type(void*);
void* il2cpp_image_get_class(void*, size_t);
void* il2cpp_object_get_class(void*);
}

namespace il2 {
inline void* Klass(const char* assembly, const char* ns, const char* cls)
{
    void* a = il2cpp_domain_assembly_open(il2cpp_domain_get(), assembly);
    return a ? il2cpp_class_from_name(il2cpp_assembly_get_image(a), ns, cls) : nullptr;
}
inline void* KlassAnywhere(const char* ns, const char* cls, const char** foundIn = nullptr)
{
    size_t n = 0; void** as = il2cpp_domain_get_assemblies(il2cpp_domain_get(), &n);
    for (size_t i = 0; i < n; ++i)
    {
        void* img = il2cpp_assembly_get_image(as[i]);
        if (void* k = il2cpp_class_from_name(img, ns, cls)) { if (foundIn) *foundIn = il2cpp_image_get_name(img); return k; }
    }
    return nullptr;
}
inline void* Method(const char* assembly, const char* ns, const char* cls, const char* meth, int argc)
{
    void* k = Klass(assembly, ns, cls);
    return k ? il2cpp_class_get_method_from_name(k, meth, argc) : nullptr;
}
// Overload-aware lookup: first parameter's type name must equal firstParam (e.g. "System.Single[]").
inline void* MethodSig(void* klass, const char* meth, int argc, const char* firstParam)
{
    if (!klass) return nullptr;
    void* iter = nullptr; void* m;
    while ((m = il2cpp_class_get_methods(klass, &iter)))
    {
        if (strcmp(il2cpp_method_get_name(m), meth) || (int)il2cpp_method_get_param_count(m) != argc) continue;
        if (!firstParam || argc == 0) return m;
        char* tn = il2cpp_type_get_name(il2cpp_method_get_param(m, 0));
        bool ok = tn && !strcmp(tn, firstParam);
        // (allocated by il2cpp; leaked deliberately — debug path only)
        if (ok) return m;
    }
    return nullptr;
}
inline void* TypeObject(void* klass) { return klass ? il2cpp_type_get_object(il2cpp_class_get_type(klass)) : nullptr; }
// Invoke; returns boxed result for value types, object for reference types.
inline void* Invoke(void* method, void* self, void** args = nullptr, bool* threw = nullptr)
{
    if (!method) { if (threw) *threw = true; return nullptr; }
    void* exc = nullptr;
    void* r = il2cpp_runtime_invoke(method, self, args, &exc);
    if (threw) *threw = exc != nullptr;
    return r;
}
template <typename T> inline T Unbox(void* boxed, T def = T()) { return boxed ? *(T*)il2cpp_object_unbox(boxed) : def; }
inline NSString* Str(void* s)
{
    if (!s) return @"(null)";
    return [NSString stringWithCharacters: il2cpp_string_chars(s) length: il2cpp_string_length(s)];
}
inline void** ArrayData(void* arr) { return (void**)((char*)arr + 32); } // Il2CppArray header: klass, monitor, bounds, max_length
inline const char* Core() { return "UnityEngine.CoreModule"; }
}
