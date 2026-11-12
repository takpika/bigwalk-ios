// EOS proxy: re-exports the EOS SDK (iOS framework or the game's macOS library) and wraps EOS_Connect_Login.
//
// The game logs in with an EOS Device ID, but creating that Device ID (EOS_Connect_CreateDeviceId) was
// left to platform code that doesn't run here, so on a fresh device the login fails with "not found".
// Before a Device ID login, create one; if it already exists the SDK answers DuplicateNotAllowed and
// the login goes ahead unchanged.
//
// The game's EOS P/Invokes are pointed at this library by patches/patch_eos_name.py.
#include <dlfcn.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/utsname.h>

// --- the few EOS SDK types used here (layouts from eos_connect_types.h / eos_common.h) ------------
typedef struct EOS_ConnectHandle* EOS_HConnect;
enum { EOS_ECT_DEVICEID_ACCESS_TOKEN = 10 };
enum { EOS_CONNECT_CREATEDEVICEID_API_LATEST = 1 };

typedef struct { int32_t ApiVersion; const char* Token; int32_t Type; } EOS_Connect_Credentials;
typedef struct { int32_t ApiVersion; const char* DisplayName; const char* NsaIdToken; } EOS_Connect_UserLoginInfo;  // NsaIdToken: v2
typedef struct { int32_t ApiVersion; const EOS_Connect_Credentials* Credentials;
                 const EOS_Connect_UserLoginInfo* UserLoginInfo; } EOS_Connect_LoginOptions;
typedef struct { int32_t ApiVersion; const char* DeviceModel; } EOS_Connect_CreateDeviceIdOptions;
typedef struct { int32_t ResultCode; void* ClientData; } EOS_Connect_CreateDeviceIdCallbackInfo;
typedef void (*EOS_Connect_OnLoginCallback)(const void* data);
typedef void (*EOS_Connect_OnCreateDeviceIdCallback)(const EOS_Connect_CreateDeviceIdCallbackInfo* data);

void EOS_Connect_CreateDeviceId(EOS_HConnect, const EOS_Connect_CreateDeviceIdOptions*, void*, EOS_Connect_OnCreateDeviceIdCallback);

// --- the SDK's own EOS_Connect_Login -----------------------------------------------------------
typedef void (*LoginFn)(EOS_HConnect, const EOS_Connect_LoginOptions*, void*, EOS_Connect_OnLoginCallback);

static LoginFn RealLogin(void)
{
    static LoginFn fn;
    Dl_info info;
    void* sdk;
    // the SDK is the image that defines EOS_Connect_CreateDeviceId (re-exported through this library)
    if (!fn && dladdr((void*)EOS_Connect_CreateDeviceId, &info) && (sdk = dlopen(info.dli_fname, RTLD_NOW | RTLD_NOLOAD)))
        fn = (LoginFn)dlsym(sdk, "EOS_Connect_Login");
    return fn;
}

// The caller's options only live for the duration of the call: keep a copy until the Device ID
// request completes.
typedef struct
{
    EOS_HConnect handle;
    EOS_Connect_LoginOptions options;
    EOS_Connect_Credentials credentials;
    EOS_Connect_UserLoginInfo userInfo;
    void* clientData;
    EOS_Connect_OnLoginCallback callback;
} PendingLogin;

static char* Dup(const char* s) { return s ? strdup(s) : NULL; }

static void OnDeviceIdReady(const EOS_Connect_CreateDeviceIdCallbackInfo* info)
{
    PendingLogin* p = (PendingLogin*)info->ClientData;
    RealLogin()(p->handle, &p->options, p->clientData, p->callback);   // the SDK copies the options
    free((void*)p->credentials.Token);
    free((void*)p->userInfo.DisplayName);
    free((void*)p->userInfo.NsaIdToken);
    free(p);
}

__attribute__((visibility("default")))
void EOS_Connect_Login(EOS_HConnect handle, const EOS_Connect_LoginOptions* options, void* clientData,
                       EOS_Connect_OnLoginCallback callback)
{
    if (!options || !options->Credentials || options->Credentials->Type != EOS_ECT_DEVICEID_ACCESS_TOKEN)
    {
        RealLogin()(handle, options, clientData, callback);
        return;
    }

    PendingLogin* p = calloc(1, sizeof *p);
    p->handle = handle;
    p->clientData = clientData;
    p->callback = callback;
    p->options.ApiVersion = options->ApiVersion;
    p->credentials.ApiVersion = options->Credentials->ApiVersion;
    p->credentials.Type = options->Credentials->Type;
    p->credentials.Token = Dup(options->Credentials->Token);
    p->options.Credentials = &p->credentials;
    if (options->UserLoginInfo)
    {
        p->userInfo.ApiVersion = options->UserLoginInfo->ApiVersion;
        p->userInfo.DisplayName = Dup(options->UserLoginInfo->DisplayName);
        p->userInfo.NsaIdToken = options->UserLoginInfo->ApiVersion >= 2 ? Dup(options->UserLoginInfo->NsaIdToken) : NULL;
        p->options.UserLoginInfo = &p->userInfo;
    }

    static struct utsname machine;   // e.g. "iPhone17,3"
    uname(&machine);
    EOS_Connect_CreateDeviceIdOptions create = { EOS_CONNECT_CREATEDEVICEID_API_LATEST, machine.machine };
    EOS_Connect_CreateDeviceId(handle, &create, p, OnDeviceIdReady);
}
