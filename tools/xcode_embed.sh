#!/bin/bash
# Xcode build phase (BigWalk target, after the resources): what the app carries besides our code, into the
# built app, with nested code signed by the app's identity (Xcode signs the app itself afterwards):
#   GameAssembly.framework, the iOS EOS SDK and the EOS proxy in front of it, the game's native plugins,
#   the CA bundle for the EOS SDK's OpenSSL, the app icon and icon font, and the game's data
#   (BW_SLIM = YES: only the small files; the app reads the large ones from Documents/Data).
set -euo pipefail
. "$(dirname "$0")/../env.sh"
require_path EOS_IOS_FRAMEWORK
APP="${CODESIGNING_FOLDER_PATH:-$TARGET_BUILD_DIR/$WRAPPER_NAME}"
P="$OUT/player"
[ -f "$P/GameAssembly.framework/GameAssembly" ] || die "tools/prepare_player.sh didn't run"
mkdir -p "$APP/Frameworks"

# --- GameAssembly ---
rsync -a --delete "$P/GameAssembly.framework/" "$APP/Frameworks/GameAssembly.framework/"

# --- EOS: the iOS SDK, and the proxy that re-exports it (src/plugins/EOSDeviceIdShim.swift) ---
if [ ! -f "$P/EOSSDK.framework/EOSSDK" ] || [ "$EOS_IOS_FRAMEWORK/EOSSDK" -nt "$P/EOSSDK.framework/EOSSDK" ]; then
  rm -rf "$P/EOSSDK.framework"; cp -R "$EOS_IOS_FRAMEWORK" "$P/EOSSDK.framework"
  find "$P/EOSSDK.framework" -name "*.meta" -delete   # if taken from a Unity plugin package
  install_name_tool -id @executable_path/Frameworks/EOSSDK.framework/EOSSDK "$P/EOSSDK.framework/EOSSDK" 2>/dev/null
fi
PROXY="$P/libEOSSDK-DeviceIdShim"
if [ ! -f "$PROXY" ] || [ "$HERE/src/plugins/EOSDeviceIdShim.swift" -nt "$PROXY" ] || [ "$P/EOSSDK.framework/EOSSDK" -nt "$PROXY" ]; then
  xcrun --sdk iphoneos swiftc -target "arm64-apple-ios$MINOS" -swift-version 5 -O -emit-library -module-name EOSDeviceIdShim \
    -module-cache-path "$OUT/swift-module-cache" -import-objc-header "$HERE/src/plugins/EOSTypes.h" \
    -o "$PROXY" "$HERE/src/plugins/EOSDeviceIdShim.swift" \
    -Xlinker -install_name -Xlinker @rpath/libEOSSDK-DeviceIdShim -Xlinker -reexport_library -Xlinker "$P/EOSSDK.framework/EOSSDK"
fi
rsync -a --delete "$P/EOSSDK.framework/" "$APP/Frameworks/EOSSDK.framework/"
cp "$PROXY" "$APP/Frameworks/"

# --- the game's other native plugins (retag_plugins.sh; steam_api is our stand-in) ---
"$HERE/retag_plugins.sh"
for f in "$OUT/plugins/"*; do
  [ "$(basename "$f")" = libEOSSDK-Mac-Shipping ] && continue
  cp "$f" "$APP/Frameworks/"
  fix_paths "$APP/Frameworks/$(basename "$f")"
done

# --- resources ---
cp /etc/ssl/cert.pem "$APP/cacert.pem"   # CA bundle for the EOS SDK's OpenSSL (configureOpenSSLTrust in src/Shims.swift)
add_game_assets "$APP"

# --- data ---
if [ "${BW_SLIM:-NO}" = YES ]; then
  rsync -a --delete --delete-excluded --exclude data.unity3d --exclude 'sharedassets*.resource' "$P/Data/" "$APP/Data/"
  echo "BW_SLIM: the large data files are not in the app (device/push_data.py puts them in Documents/Data)"
elif [ ! -f "$APP/Data/data.unity3d" ]; then
  rm -rf "$APP/Data"; cp -c -R "$P/Data" "$APP/Data"   # APFS clones when on the same volume
else
  rsync -a --delete "$P/Data/" "$APP/Data/"
fi

# --- sign the nested code ---
if [ "${CODE_SIGNING_ALLOWED:-NO}" = YES ] && [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
  for f in "$APP/Frameworks/"*; do
    codesign -f -s "$EXPANDED_CODE_SIGN_IDENTITY" --timestamp=none --preserve-metadata=identifier,flags "$f" 2>/dev/null \
      || die "codesign failed: $f"
  done
fi
