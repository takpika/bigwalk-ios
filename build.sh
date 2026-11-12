#!/bin/bash
# Link Unity's iOS player (libiPhone-lib.a) and trampoline against the macOS game's GameAssembly
# (retagged to iOS and patched) -> build/BigWalkMac.app/Wrapper/BigWalk.app (unsigned, no data yet;
# package_mac.sh / package_device.sh finish it).
set -euo pipefail
. "$(dirname "$0")/env.sh"
require_path GAME_APP UNITY_IOS_SUPPORT

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
CC="xcrun --sdk iphoneos clang"
SWIFTC="xcrun --sdk iphoneos swiftc"
TARGET="-target arm64-apple-ios$MINOS"
OBJ="$OUT/obj"
APP="$OUT/BigWalkMac.app/Wrapper/BigWalk.app"
mkdir -p "$OBJ"

# --- trampoline: Unity's, with patches/trampoline.diff applied ---
TR="$OUT/tramp"
if [ ! -f "$TR/.patched" ] || [ "$HERE/patches/trampoline.diff" -nt "$TR/.patched" ]; then
  rm -rf "$TR"; cp -R "$TRAMP/Classes" "$TR"
  patch -s -p1 -d "$TR" < "$HERE/patches/trampoline.diff"
  touch "$TR/.patched"
fi
mkdir -p "$OUT/inc/UnityFramework"
cp "$TRAMP/UnityFramework/UnityFramework.h" "$OUT/inc/UnityFramework/"
find "$TR" -name "*.h" -exec ln -sf {} "$OUT/inc/UnityFramework/" \;
touch "$OUT/inc/pch-cpp.hpp" "$OUT/inc/pch-c.h"

# --- registration of every engine module / internal call (tools/gen_registration.py) ---
GEN="$OUT/gen"
if [ ! -f "$GEN/IcallRegistration.cpp" ] || [ "$HERE/tools/gen_registration.py" -nt "$GEN/IcallRegistration.cpp" ]; then
  python3 "$HERE/tools/gen_registration.py" "$TRAMP/Libraries/libiPhone-lib.a" \
    "$GAME_APP/Contents/Resources/Data/ScriptingAssemblies.json" "$GEN"
fi

# --- compile ---
INC=(-I"$OUT/inc" -I"$TR" -I"$TR/Unity" -I"$TR/UI" -I"$TR/PluginBase" -I"$TRAMP/Libraries")
COMMON=($TARGET -DUNITY_VERSION_VER=6000 -DUNITY_VERSION_MAJ=3 -DUNITY_VERSION_MIN=17 -isysroot "$SDK" -O1 -g -fno-common
        -fvisibility=default -include "$TR/Prefix.pch" "${INC[@]}")
SRCS=()
while IFS= read -r -d '' f; do SRCS+=("$f"); done < <(find "$TR" \( -name '*.mm' -o -name '*.m' -o -name '*.cpp' \) -print0)
SRCS+=("$TRAMP/Libraries/Il2CppOptions.cpp" "$GEN/UnityClassRegistration.cpp" "$GEN/IcallRegistration.cpp")

OBJS=()
for s in "${SRCS[@]}"; do
  case "$s" in
    "$TR"/*|"$TRAMP"/*) WARN=-w ;;   # Unity's code: not ours to warn about
    *) WARN=-Wall ;;
  esac
  o="$OBJ/$(echo "${s#$HERE/}" | sed "s|^$TRAMP/|unity/|" | tr '/ ' '__').o"
  OBJS+=("$o")
  if [ ! -f "$o" ] || [ "$s" -nt "$o" ]; then
    case "$s" in
      *.mm)  $CC "${COMMON[@]}" $WARN -x objective-c++ -std=gnu++17 -fobjc-arc -c "$s" -o "$o" ;;
      *.m)   $CC "${COMMON[@]}" $WARN -x objective-c -fobjc-arc -c "$s" -o "$o" ;;
      *.cpp) $CC "${COMMON[@]}" $WARN -x c++ -std=gnu++17 -c "$s" -o "$o" ;;
    esac
  fi
done

# --- our code: Swift (src/*.swift; src/Bridge.h is what it sees of the C / C++ / Objective-C side) ---
SWIFT_SRCS=("$HERE"/src/*.swift)
SWIFT_OBJ="$OBJ/shim_swift.o"
OBJS+=("$SWIFT_OBJ")
if [ ! -f "$SWIFT_OBJ" ] || [ -n "$(find "${SWIFT_SRCS[@]}" "$HERE/src/Bridge.h" -newer "$SWIFT_OBJ")" ]; then
  $SWIFTC $TARGET -sdk "$SDK" -swift-version 5 -O -g -wmo -module-name BigWalkShim \
    -import-objc-header "$HERE/src/Bridge.h" -module-cache-path "$OUT/swift-module-cache" \
    -c "${SWIFT_SRCS[@]}" -o "$SWIFT_OBJ"
fi

# --- player library: accept data built for macOS (patches/patch_player.py) ---
PLIB="$OUT/patched/libiPhone-lib.a"
if [ ! -f "$PLIB" ] || [ "$HERE/patches/patch_player.py" -nt "$PLIB" ]; then
  mkdir -p "$OUT/patched"
  (cd "$OUT/patched" && ar x "$TRAMP/Libraries/libiPhone-lib.a" Runtime_Serialize_1_d4es8.o && mv Runtime_Serialize_1_d4es8.o orig_Runtime_Serialize_1.o)
  python3 "$HERE/patches/patch_player.py" "$OUT/patched/orig_Runtime_Serialize_1.o" "$OUT/patched/Runtime_Serialize_1_d4es8.o"
  cp "$TRAMP/Libraries/libiPhone-lib.a" "$PLIB"
  (cd "$OUT/patched" && ar r "$PLIB" Runtime_Serialize_1_d4es8.o && ranlib "$PLIB")
fi

# --- fresh bundle each time (a launched bundle gets App Management protection and can't be edited) ---
WRAP="$OUT/BigWalkMac.app"
if [ -e "$WRAP" ]; then mkdir -p "$OUT/trash"; mv "$WRAP" "$OUT/trash/$(date +%s)"; fi
mkdir -p "$WRAP/Wrapper/BigWalk.app"; ln -s Wrapper/BigWalk.app "$WRAP/WrappedBundle"

# --- GameAssembly.framework: the macOS GameAssembly, arm64 slice, retagged to iOS, patched ---
FW="$APP/Frameworks/GameAssembly.framework"
mkdir -p "$FW"
lipo -thin arm64 "$GAME_APP/Contents/Frameworks/GameAssembly.dylib" -output "$FW/GameAssembly"
vtool -set-build-version ios "$MINOS" "$(xcrun --sdk iphoneos --show-sdk-version)" -replace -output "$FW/GameAssembly" "$FW/GameAssembly" 2>/dev/null
install_name_tool -id @rpath/GameAssembly.framework/GameAssembly "$FW/GameAssembly" 2>/dev/null
codesign --remove-signature "$FW/GameAssembly"
python3 "$HERE/patches/patch_gameassembly.py" "$FW/GameAssembly"
cat > "$FW/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>GameAssembly</string>
<key>CFBundleIdentifier</key><string>com.unity3d.gameassembly</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleSupportedPlatforms</key><array><string>iPhoneOS</string></array>
<key>MinimumOSVersion</key><string>$MINOS</string>
</dict></plist>
EOF

# --- link ---
FRAMEWORKS=(Foundation UIKit AVFoundation AudioToolbox AVKit CFNetwork CoreGraphics CoreMedia CoreMotion CoreVideo CoreText
            CoreLocation GameController Metal MetalKit QuartzCore Security SystemConfiguration MediaToolbox ReplayKit StoreKit
            UserNotifications AdSupport GameKit CoreHaptics CoreServices UniformTypeIdentifiers)
FWFLAGS=(); for f in "${FRAMEWORKS[@]}"; do FWFLAGS+=(-framework "$f"); done
$SWIFTC $TARGET -sdk "$SDK" -o "$APP/BigWalk" "${OBJS[@]}" \
  "$PLIB" "$TRAMP/Libraries/baselib.a" \
  -F"$APP/Frameworks" -framework GameAssembly \
  "${FWFLAGS[@]}" -liconv -lz -lc++ \
  -Xlinker -rpath -Xlinker @executable_path/Frameworks -Xlinker -ObjC -Xlinker -dead_strip

echo "linked: $APP/BigWalk"
