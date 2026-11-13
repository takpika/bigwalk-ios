#!/bin/bash
# Everything from Unity and the game that the app links against or carries, ready in build/player:
#   libUnityPlayer.a        Unity's trampoline (patches/trampoline.diff applied) + engine module / internal-call
#                           registration (tools/gen_registration.py), compiled
#   libiPhone-lib.a         Unity's iOS player, accepting data built for macOS (patches/patch_player.py)
#   baselib.a               Unity's
#   GameAssembly.framework  the macOS game's code: arm64 slice, retagged to iOS, patched
#                           (patches/patch_gameassembly.py), EOS P/Invokes pointed at the EOS proxy
#   Data                    the game's data in the iOS player's layout (APFS clones)
# Used by build.sh and by the Xcode project (BigWalk.xcodeproj). Only redoes what is out of date.
set -euo pipefail
. "$(dirname "$0")/../env.sh"
require_path GAME_APP UNITY_IOS_SUPPORT

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
CC="xcrun --sdk iphoneos clang"
TARGET="-target arm64-apple-ios$MINOS"
OBJ="$OUT/obj"
P="$OUT/player"
mkdir -p "$OBJ" "$P"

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

# --- compile Unity's code (not ours to warn about) -> libUnityPlayer.a ---
INC=(-I"$OUT/inc" -I"$TR" -I"$TR/Unity" -I"$TR/UI" -I"$TR/PluginBase" -I"$TRAMP/Libraries")
COMMON=($TARGET -DUNITY_VERSION_VER=6000 -DUNITY_VERSION_MAJ=3 -DUNITY_VERSION_MIN=17 -isysroot "$SDK" -O1 -g -fno-common
        -fvisibility=default -include "$TR/Prefix.pch" "${INC[@]}" -w)
SRCS=()
while IFS= read -r -d '' f; do SRCS+=("$f"); done < <(find "$TR" \( -name '*.mm' -o -name '*.m' -o -name '*.cpp' \) -print0)
SRCS+=("$TRAMP/Libraries/Il2CppOptions.cpp" "$GEN/UnityClassRegistration.cpp" "$GEN/IcallRegistration.cpp")
OBJS=(); CHANGED=0
for s in "${SRCS[@]}"; do
  o="$OBJ/$(echo "${s#$OUT/}" | sed "s|^$TRAMP/|unity/|" | tr '/ ' '__').o"
  OBJS+=("$o")
  if [ ! -f "$o" ] || [ "$s" -nt "$o" ]; then
    CHANGED=1
    case "$s" in
      *.mm)  $CC "${COMMON[@]}" -x objective-c++ -std=gnu++17 -fobjc-arc -c "$s" -o "$o" ;;
      *.m)   $CC "${COMMON[@]}" -x objective-c -fobjc-arc -c "$s" -o "$o" ;;
      *.cpp) $CC "${COMMON[@]}" -x c++ -std=gnu++17 -c "$s" -o "$o" ;;
    esac
  fi
done
if [ "$CHANGED" = 1 ] || [ ! -f "$P/libUnityPlayer.a" ]; then
  rm -f "$P/libUnityPlayer.a"
  xcrun libtool -static -no_warning_for_no_symbols -o "$P/libUnityPlayer.a" "${OBJS[@]}"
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
ln -sf "$PLIB" "$P/libiPhone-lib.a"
ln -sf "$TRAMP/Libraries/baselib.a" "$P/baselib.a"

# --- the game's data in the iOS player's layout ---
if [ ! -f "$P/Data/data.unity3d" ]; then
  rm -rf "$P/Data"; copy_game_data "$P/Data"
fi

# --- GameAssembly.framework: the macOS GameAssembly, arm64 slice, retagged to iOS, patched ---
FW="$P/GameAssembly.framework"
SRC_GA="$GAME_APP/Contents/Frameworks/GameAssembly.dylib"
if [ ! -f "$FW/GameAssembly" ] || [ "$SRC_GA" -nt "$FW/GameAssembly" ] \
   || [ "$HERE/patches/patch_gameassembly.py" -nt "$FW/GameAssembly" ] || [ "$HERE/patches/patch_eos_name.py" -nt "$FW/GameAssembly" ]; then
  rm -rf "$FW"; mkdir -p "$FW"
  lipo -thin arm64 "$SRC_GA" -output "$FW/GameAssembly"
  vtool -set-build-version ios "$MINOS" "$(xcrun --sdk iphoneos --show-sdk-version)" -replace -output "$FW/GameAssembly" "$FW/GameAssembly" 2>/dev/null
  install_name_tool -id @rpath/GameAssembly.framework/GameAssembly "$FW/GameAssembly" 2>/dev/null
  codesign --remove-signature "$FW/GameAssembly"
  python3 "$HERE/patches/patch_gameassembly.py" "$FW/GameAssembly"
  fix_paths "$FW/GameAssembly"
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
fi
# the game's EOS P/Invokes -> the EOS proxy (both on a Mac and on the iPhone)
python3 "$HERE/patches/patch_eos_name.py" "$FW/GameAssembly" "$P/Data/Managed/Metadata/global-metadata.dat"
echo "player ready: $P"
