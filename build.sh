#!/bin/bash
# Link our code (src/*.swift) against Unity's iOS player and trampoline and the macOS game's GameAssembly
# (tools/prepare_player.sh) -> build/BigWalkMac.app/Wrapper/BigWalk.app (unsigned, no data yet;
# package_mac.sh / package_device.sh finish it). The Xcode project (BigWalk.xcodeproj) does the same in Xcode.
set -euo pipefail
. "$(dirname "$0")/env.sh"
"$HERE/tools/prepare_player.sh"

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
SWIFTC="xcrun --sdk iphoneos swiftc"
TARGET="-target arm64-apple-ios$MINOS"
P="$OUT/player"
APP="$OUT/BigWalkMac.app/Wrapper/BigWalk.app"

# --- our code: Swift (src/*.swift; src/Bridge.h is what it sees of the C / C++ / Objective-C side) ---
SWIFT_SRCS=("$HERE"/src/*.swift)
SWIFT_OBJ="$OUT/obj/shim_swift.o"
if [ ! -f "$SWIFT_OBJ" ] || [ -n "$(find "${SWIFT_SRCS[@]}" "$HERE/src/Bridge.h" -newer "$SWIFT_OBJ")" ]; then
  $SWIFTC $TARGET -sdk "$SDK" -swift-version 5 -O -g -wmo -module-name BigWalkShim \
    -import-objc-header "$HERE/src/Bridge.h" -module-cache-path "$OUT/swift-module-cache" \
    -c "${SWIFT_SRCS[@]}" -o "$SWIFT_OBJ"
fi

# --- fresh bundle each time (a launched bundle gets App Management protection and can't be edited) ---
WRAP="$OUT/BigWalkMac.app"
if [ -e "$WRAP" ]; then mkdir -p "$OUT/trash"; mv "$WRAP" "$OUT/trash/$(date +%s)"; fi
mkdir -p "$APP/Frameworks"; ln -s Wrapper/BigWalk.app "$WRAP/WrappedBundle"
cp -R "$P/GameAssembly.framework" "$APP/Frameworks/"

# --- link ---
FRAMEWORKS=(Foundation UIKit AVFoundation AudioToolbox AVKit CFNetwork CoreGraphics CoreMedia CoreMotion CoreVideo CoreText
            CoreLocation GameController Metal MetalKit QuartzCore Security SystemConfiguration MediaToolbox ReplayKit StoreKit
            UserNotifications AdSupport GameKit CoreHaptics CoreServices UniformTypeIdentifiers)
FWFLAGS=(); for f in "${FRAMEWORKS[@]}"; do FWFLAGS+=(-framework "$f"); done
$SWIFTC $TARGET -sdk "$SDK" -o "$APP/BigWalk" "$SWIFT_OBJ" \
  "$P/libUnityPlayer.a" "$P/libiPhone-lib.a" "$P/baselib.a" \
  -F"$P" -framework GameAssembly \
  "${FWFLAGS[@]}" -liconv -lz -lc++ \
  -Xlinker -rpath -Xlinker @executable_path/Frameworks -Xlinker -ObjC -Xlinker -dead_strip

echo "linked: $APP/BigWalk"
