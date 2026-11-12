// steam_api for the iOS player: Steam is not running.
//
// The game's Steamworks.NET binding loads "steam_api" and, while Steam is not initialized, only calls
// these. Everything else it guards with SteamManager.Initialized (or patches/patch_gameassembly.py
// covers it); an unexpected call fails as a managed exception, not a crash.
#include <stdbool.h>
#include <stdint.h>

#define EXPORT __attribute__((visibility("default")))

EXPORT bool SteamAPI_RestartAppIfNecessary(uint32_t appId) { (void)appId; return false; }   // don't relaunch through Steam
EXPORT bool SteamAPI_Init(void) { return false; }
EXPORT bool SteamAPI_IsSteamRunning(void) { return false; }
