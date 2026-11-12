#!/bin/bash
# The game's native plugins (macOS dylibs) for the iOS player: arm64 slice, platform retagged to iOS so
# dyld loads them into an iOS process. Output names are what il2cpp's P/Invoke loader looks for.
set -euo pipefail
. "$(dirname "$0")/env.sh"
require_path GAME_APP
PL="$GAME_APP/Contents/PlugIns"
P="$OUT/plugins"
SDKVER="$(xcrun --sdk iphoneos --show-sdk-version)"
mkdir -p "$P"
retag() { # source, output name
  lipo -thin arm64 "$1" -output "$P/$2"
  vtool -set-build-version ios "$MINOS" "$SDKVER" -replace -output "$P/$2" "$P/$2" 2>/dev/null
  codesign --remove-signature "$P/$2" 2>/dev/null || true
}
# Steam itself is not shipped: a stand-in that reports Steam as not running
xcrun --sdk iphoneos swiftc -target "arm64-apple-ios$MINOS" -swift-version 5 -O -emit-library -module-name SteamAPIShim \
  -module-cache-path "$OUT/swift-module-cache" -o "$P/steam_api" "$HERE/src/plugins/SteamAPI.swift" \
  -Xlinker -install_name -Xlinker @rpath/steam_api
retag "$PL/libEOSSDK-Mac-Shipping.dylib" libEOSSDK-Mac-Shipping
install_name_tool -id @rpath/libEOSSDK-Mac-Shipping "$P/libEOSSDK-Mac-Shipping" 2>/dev/null   # file has no .dylib
retag "$PL/Rewired_MacOS.bundle" Rewired_MacOS
retag "$PL/opus.bundle" opus
retag "$PL/MicrophoneUtility_macos.dylib" MicrophoneUtility_macos
retag "$PL/AudioPluginDissonance.bundle" AudioPluginDissonance
retag "$PL/lib_burst_generated.bundle" lib_burst_generated
