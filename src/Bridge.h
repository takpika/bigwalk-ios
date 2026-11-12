// What the Swift code sees of the C / C++ / Objective-C world: the il2cpp API exported by GameAssembly,
// the Unity trampoline's C functions, a few functions of Unity's iOS player (C++, declared under their
// mangled names: 6000.3.17f1's libiPhone-lib.a), and AppKit methods used on a Mac through the runtime.
#import <UIKit/UIKit.h>
#include <mach-o/loader.h>
#include <stdbool.h>
#include <stdint.h>

// ------------------------------------------------------------------ il2cpp (GameAssembly)
void* il2cpp_domain_get(void);
void* il2cpp_domain_assembly_open(void* domain, const char* name);
void** il2cpp_domain_get_assemblies(void* domain, size_t* count);
void* il2cpp_assembly_get_image(void* assembly);
void* il2cpp_class_from_name(void* image, const char* ns, const char* name);
void* il2cpp_class_get_methods(void* klass, void** iter);
void* il2cpp_class_get_parent(void* klass);
void* il2cpp_class_get_type(void* klass);
void* il2cpp_class_get_field_from_name(void* klass, const char* name);
size_t il2cpp_field_get_offset(void* field);
void il2cpp_field_static_get_value(void* field, void* value);
const char* il2cpp_method_get_name(void* method);
uint32_t il2cpp_method_get_param_count(void* method);
void* il2cpp_method_get_param(void* method, uint32_t index);
char* il2cpp_type_get_name(void* type);
void* il2cpp_type_get_object(void* type);
void* il2cpp_runtime_invoke(void* method, void* obj, void** params, void** exc);
void* il2cpp_object_new(void* klass);
void* il2cpp_object_unbox(void* obj);
void* il2cpp_string_new(const char* str);
uintptr_t il2cpp_array_length(void* array);
void* il2cpp_gchandle_new(void* obj, bool pinned);   // Il2CppGCHandle: pointer-sized
void* il2cpp_gchandle_get_target(void* handle);
void il2cpp_gchandle_free(void* handle);
void il2cpp_add_internal_call(const char* name, const void* method);
void* il2cpp_resolve_icall(const char* name);

// ------------------------------------------------------------------ Unity trampoline
UIView* UnityGetGLView(void);
UIViewController* UnityGetGLViewController(void);
void UnitySetKeyboardKeyState(int key, int state);
void UnitySendKeyboardCommand(UIKeyCommand* command, int code);
typedef int (*GetAudioEffectDefinitionsFn)(void*** definitions);
void UnityRegisterAudioPlugin(GetAudioEffectDefinitionsFn fn);

@interface UnityFramework : NSObject
+ (UnityFramework*)getInstance;
- (void)setExecuteHeader:(const struct mach_header_64*)header;
- (void)runUIApplicationMainWithArgc:(int)argc argv:(char**)argv;
@end

// ------------------------------------------------------------------ Unity's iOS player (C++)
typedef struct { uint32_t numerator, denominator; } BWRefreshRate;
typedef struct { int32_t value; } BWEntityId;

void* Engine_GetInputManager(void) __asm("__Z15GetInputManagerv");   // InputManager&
void* Engine_GetPlayerSettings(void) __asm("__Z17GetPlayerSettingsv");   // PlayerSettings&
void* Engine_ReadObjectFromPersistentManager(BWEntityId id) __asm("__Z31ReadObjectFromPersistentManager8EntityId");
void* Engine_ScriptingWrapperFor(void* object) __asm("__ZN9Scripting19ScriptingWrapperForEP6Object");

int Engine_ScreenWidth(void) __asm("__Z27Screen_Get_Custom_PropWidthv");
int Engine_ScreenHeight(void) __asm("__Z28Screen_Get_Custom_PropHeightv");
void Engine_SetResolution(int width, int height, int fullscreenMode, const BWRefreshRate* rate)
    __asm("__Z27Screen_CUSTOM_SetResolutionii14FullscreenModeRK11RefreshRate");
// orientation: 1 portrait, 2 upside down, 4 landscape left, 8 landscape right
void Engine_SetOrientationEnabled(int orientation, unsigned char enabled)
    __asm("__Z35Screen_CUSTOM_SetOrientationEnabled18EnabledOrientationh");
void Engine_RequestOrientation(int orientation) __asm("__Z32Screen_CUSTOM_RequestOrientation17ScreenOrientation");

int Engine_GetTargetFrameRate(void) __asm("__Z42Application_Get_Custom_PropTargetFrameRatev");
void Engine_SetTargetFrameRate(int fps) __asm("__Z42Application_Set_Custom_PropTargetFrameRatei");
void Engine_SetVSyncCount(int count) __asm("__Z41QualitySettings_Set_Custom_PropVSyncCounti");
int Engine_GetGlobalTextureMipmapLimit(void) __asm("__Z55QualitySettings_Get_Custom_PropGlobalTextureMipmapLimitv");
void Engine_SetGlobalTextureMipmapLimit(int limit) __asm("__Z55QualitySettings_Set_Custom_PropGlobalTextureMipmapLimiti");

// ------------------------------------------------------------------ AppKit, through the runtime (Mac)
// Methods of NSEvent instances; an event object is bit-cast to this protocol to call them.
@protocol BWAppKitEvent <NSObject>
@property (readonly) NSUInteger type;
@property (readonly) NSInteger buttonNumber;
@property (readonly) double deltaX;
@property (readonly) double deltaY;
@property (readonly) double scrollingDeltaX;
@property (readonly) double scrollingDeltaY;
@property (readonly) BOOL hasPreciseScrollingDeltas;
@end
