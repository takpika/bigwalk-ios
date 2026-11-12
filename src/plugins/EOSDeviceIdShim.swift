// EOS proxy: re-exports the EOS SDK (iOS framework or the game's macOS library) and wraps EOS_Connect_Login.
//
// The game logs in with an EOS Device ID, but creating that Device ID (EOS_Connect_CreateDeviceId) was
// left to platform code that doesn't run here, so on a fresh device the login fails with "not found".
// Before a Device ID login, create one; if it already exists the SDK answers DuplicateNotAllowed and the
// login goes ahead unchanged.
//
// The game's EOS P/Invokes are pointed at this library by patches/patch_eos_name.py.
import Darwin

typealias LoginFn = @convention(c) (EOS_HConnect?, UnsafePointer<EOS_Connect_LoginOptions>?, UnsafeMutableRawPointer?,
                                    EOS_Connect_OnLoginCallback?) -> Void

/// The SDK's own EOS_Connect_Login: the image that defines EOS_Connect_CreateDeviceId (re-exported here)
private let realLogin: LoginFn? = {
    var info = Dl_info()
    guard let createDeviceId = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "EOS_Connect_CreateDeviceId"),   // RTLD_DEFAULT
          dladdr(createDeviceId, &info) != 0, let sdk = dlopen(info.dli_fname, RTLD_NOW | RTLD_NOLOAD),
          let fn = dlsym(sdk, "EOS_Connect_Login") else { return nil }
    return unsafeBitCast(fn, to: LoginFn.self)
}()

/// This device's model, e.g. "iPhone17,3"
private let deviceModel: UnsafeMutablePointer<CChar> = {
    var machine = utsname()
    uname(&machine)
    return withUnsafeBytes(of: &machine.machine) { strdup($0.bindMemory(to: CChar.self).baseAddress!)! }
}()

/// The caller's options only live for the duration of the call: a copy, kept until the Device ID request
/// completes
private final class PendingLogin {
    let handle: EOS_HConnect?
    let clientData: UnsafeMutableRawPointer?
    let callback: EOS_Connect_OnLoginCallback?
    let options = UnsafeMutablePointer<EOS_Connect_LoginOptions>.allocate(capacity: 1)
    let credentials = UnsafeMutablePointer<EOS_Connect_Credentials>.allocate(capacity: 1)
    let userInfo = UnsafeMutablePointer<EOS_Connect_UserLoginInfo>.allocate(capacity: 1)

    init(handle: EOS_HConnect?, options o: EOS_Connect_LoginOptions, clientData: UnsafeMutableRawPointer?,
         callback: EOS_Connect_OnLoginCallback?) {
        self.handle = handle
        self.clientData = clientData
        self.callback = callback
        let c = o.Credentials!.pointee
        credentials.initialize(to: EOS_Connect_Credentials(ApiVersion: c.ApiVersion, Token: dup(c.Token), Type: c.Type))
        options.initialize(to: EOS_Connect_LoginOptions(ApiVersion: o.ApiVersion, Credentials: UnsafePointer(credentials), UserLoginInfo: nil))
        if let u = o.UserLoginInfo?.pointee {
            userInfo.initialize(to: EOS_Connect_UserLoginInfo(ApiVersion: u.ApiVersion, DisplayName: dup(u.DisplayName),
                                                              NsaIdToken: u.ApiVersion >= 2 ? dup(u.NsaIdToken) : nil))
            options.pointee.UserLoginInfo = UnsafePointer(userInfo)
        } else {
            userInfo.initialize(to: EOS_Connect_UserLoginInfo())
        }
    }

    deinit {
        free(UnsafeMutablePointer(mutating: credentials.pointee.Token))
        free(UnsafeMutablePointer(mutating: userInfo.pointee.DisplayName))
        free(UnsafeMutablePointer(mutating: userInfo.pointee.NsaIdToken))
        options.deallocate(); credentials.deallocate(); userInfo.deallocate()
    }
}

private func dup(_ s: UnsafePointer<CChar>?) -> UnsafePointer<CChar>? { s.flatMap { strdup($0) }.map { UnsafePointer($0) } }

private let onDeviceIdReady: EOS_Connect_OnCreateDeviceIdCallback = { info in
    guard let data = info?.pointee.ClientData else { return }
    let p = Unmanaged<PendingLogin>.fromOpaque(data).takeRetainedValue()
    realLogin?(p.handle, p.options, p.clientData, p.callback)   // the SDK copies the options
}

@_cdecl("EOS_Connect_Login")
public func eosConnectLogin(_ handle: EOS_HConnect?, _ options: UnsafePointer<EOS_Connect_LoginOptions>?,
                            _ clientData: UnsafeMutableRawPointer?, _ callback: EOS_Connect_OnLoginCallback?) {
    guard let o = options?.pointee, let c = o.Credentials, c.pointee.Type == Int32(EOS_ECT_DEVICEID_ACCESS_TOKEN) else {
        realLogin?(handle, options, clientData, callback)
        return
    }
    let pending = PendingLogin(handle: handle, options: o, clientData: clientData, callback: callback)
    var create = EOS_Connect_CreateDeviceIdOptions(ApiVersion: Int32(EOS_CONNECT_CREATEDEVICEID_API_LATEST), DeviceModel: deviceModel)
    EOS_Connect_CreateDeviceId(handle, &create, Unmanaged.passRetained(pending).toOpaque(), onDeviceIdReady)
}
