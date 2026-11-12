// steam_api for the iOS player: Steam is not running.
//
// The game's Steamworks.NET binding loads "steam_api" and, while Steam is not initialized, only calls
// these. Everything else it guards with SteamManager.Initialized (or patches/patch_gameassembly.py covers
// it); an unexpected call fails as a managed exception, not a crash.

/// Don't relaunch through Steam
@_cdecl("SteamAPI_RestartAppIfNecessary")
public func steamAPIRestartAppIfNecessary(_ appId: UInt32) -> Bool { false }

@_cdecl("SteamAPI_Init")
public func steamAPIInit() -> Bool { false }

@_cdecl("SteamAPI_IsSteamRunning")
public func steamAPIIsSteamRunning() -> Bool { false }
