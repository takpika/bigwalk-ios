// The few EOS SDK types the EOS proxy uses (layouts from eos_connect_types.h / eos_common.h).
#include <stdint.h>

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

// from the SDK (re-exported through the proxy)
void EOS_Connect_CreateDeviceId(EOS_HConnect handle, const EOS_Connect_CreateDeviceIdOptions* options, void* clientData,
                                EOS_Connect_OnCreateDeviceIdCallback callback);
