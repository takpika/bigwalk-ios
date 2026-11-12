# Copy to config.sh and fill in. config.sh is git-ignored; the scripts source it.
# Every value can also be given as an environment variable of the same name.

# --- inputs -------------------------------------------------------------------------------------
# Your copy of the macOS game (Steam: Big Walk > Manage > Browse local files). Version 1.6.0 only:
# patches/patch_gameassembly.py checks every byte it changes.
GAME_APP="${GAME_APP:-$HOME/Library/Application Support/Steam/steamapps/common/Big Walk/Big Walk.app}"

# Unity 6000.3.17f1 iOS Build Support: the iOSSupport folder of an editor installed with Unity Hub,
# or the Payload/iOSSupport of the expanded installer package (see README).
UNITY_IOS_SUPPORT="${UNITY_IOS_SUPPORT:-/Applications/Unity/Hub/Editor/6000.3.17f1/PlaybackEngines/iOSSupport}"

# Epic Online Services SDK for iOS, 1.19.0.3 (dev.epicgames.com): the EOSSDK.framework folder.
# Only needed for the iPhone build.
EOS_IOS_FRAMEWORK="${EOS_IOS_FRAMEWORK:-$HOME/Downloads/EOS-SDK-iOS/SDK/Bin/IOS/EOSSDK.framework}"

# --- signing ------------------------------------------------------------------------------------
# `security find-identity -v -p codesigning` -> the 40-character hash of an "Apple Development" identity
SIGN_IDENTITY="${SIGN_IDENTITY:-}"
TEAM_ID="${TEAM_ID:-}"

# Mac ("Designed for iPad"): an iOS development profile for this bundle ID that lists this Mac.
MAC_BUNDLE_ID="${MAC_BUNDLE_ID:-}"
MAC_PROFILE="${MAC_PROFILE:-}"

# iPhone: an iOS development profile for this bundle ID with the increased-memory-limit,
# increased-debugging-memory-limit and extended-virtual-addressing capabilities (see README).
DEVICE_BUNDLE_ID="${DEVICE_BUNDLE_ID:-}"
DEVICE_PROFILE="${DEVICE_PROFILE:-}"

# --- iPhone connection (pymobiledevice3 RemotePairing, e.g. over Tailscale or the local network) ---
IPHONE_UDID="${IPHONE_UDID:-}"
IPHONE_HOST="${IPHONE_HOST:-}"
IPHONE_PORT="${IPHONE_PORT:-49152}"
