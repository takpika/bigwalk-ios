#!/bin/bash
# iPhone: a plain (non-wrapped) iOS app from build.sh's output -> build/device/BigWalk.app
#   - macOS framework install names (.../Versions/C/Foundation) rewritten to iOS paths
#   - the iOS EOS SDK behind the EOS proxy (src/plugins/eos_login_shim.c) instead of the macOS library
#   - signed with a profile that has the increased-memory-limit capabilities
#   - SLIM=1: leave the 3.4 GB data files out of the bundle; the app reads them from Documents/Data
#     (device/push_data.py). build/device/Data always holds the full tree.
set -euo pipefail
. "$(dirname "$0")/env.sh"
require_path GAME_APP EOS_IOS_FRAMEWORK DEVICE_PROFILE
require SIGN_IDENTITY TEAM_ID DEVICE_BUNDLE_ID
SRC="$OUT/BigWalkMac.app/Wrapper/BigWalk.app"
[ -x "$SRC/BigWalk" ] || die "run ./build.sh first"
DOUT="$OUT/device"
APP="$DOUT/BigWalk.app"

rm -rf "$DOUT"; mkdir -p "$APP/Frameworks"
cp "$SRC/BigWalk" "$APP/"
cp -R "$SRC/Frameworks/GameAssembly.framework" "$APP/Frameworks/"

# --- EOS: the iOS SDK (the proxy in front of it is added with the data below) ---
cp -R "$EOS_IOS_FRAMEWORK" "$APP/Frameworks/EOSSDK.framework"
find "$APP/Frameworks/EOSSDK.framework" -name "*.meta" -delete   # if taken from a Unity plugin package
install_name_tool -id @executable_path/Frameworks/EOSSDK.framework/EOSSDK "$APP/Frameworks/EOSSDK.framework/EOSSDK" 2>/dev/null

# --- the game's other native plugins ---
"$HERE/retag_plugins.sh"
for f in "$OUT/plugins/"*; do
  [ "$(basename "$f")" = libEOSSDK-Mac-Shipping ] || cp "$f" "$APP/Frameworks/"
done

# macOS-style system framework paths -> iOS paths
fix_paths() {
  otool -L "$1" | tail -n +2 | awk '{print $1}' | while read -r lib; do
    if [[ "$lib" =~ ^/System/Library/Frameworks/([^/]+)\.framework/Versions/[A-Z]/([^/]+)$ ]]; then
      install_name_tool -change "$lib" "/System/Library/Frameworks/${BASH_REMATCH[1]}.framework/${BASH_REMATCH[2]}" "$1" 2>/dev/null
    fi
  done
}
fix_paths "$APP/Frameworks/GameAssembly.framework/GameAssembly"
for f in "$APP/Frameworks/"*; do [ -f "$f" ] && fix_paths "$f"; done

# --- Info.plist ---
write_info_plist "$APP" "$DEVICE_BUNDLE_ID"
plutil -replace UILaunchScreen -dictionary "$APP/Info.plist"        # otherwise iOS letterboxes the app
plutil -replace UIFileSharingEnabled -bool true "$APP/Info.plist"   # Documents/Data visible in Finder
plutil -replace LSApplicationCategoryType -string public.app-category.games "$APP/Info.plist"   # Game Mode
plutil -replace GCSupportsGameMode -bool true "$APP/Info.plist"
plutil -replace GCSupportsControllerUserInteraction -bool true "$APP/Info.plist"
plutil -replace GCSupportedGameControllers -json '[{"ProfileName":"ExtendedGamepad"}]' "$APP/Info.plist"

# --- resources ---
cp /etc/ssl/cert.pem "$APP/cacert.pem"   # CA bundle for the EOS SDK's OpenSSL (ConfigureOpenSSLTrust in src/shims.mm)
add_game_assets "$APP"

# --- data ---
copy_game_data "$APP/Data"
add_eos_proxy "$APP" "$APP/Frameworks/EOSSDK.framework/EOSSDK"
cp -c -R "$APP/Data" "$DOUT/Data"   # full tree for device/push_data.py
if [ "${SLIM:-0}" = 1 ]; then
  rm -f "$APP/Data/data.unity3d" "$APP/Data"/sharedassets*.resource
  echo "SLIM: large data files left out of the bundle (push build/device/Data to Documents/Data)"
fi

# --- sign ---
cat > "$DOUT/entitlements.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>application-identifier</key><string>$TEAM_ID.$DEVICE_BUNDLE_ID</string>
<key>com.apple.developer.team-identifier</key><string>$TEAM_ID</string>
<key>get-task-allow</key><true/>
<key>com.apple.developer.kernel.increased-memory-limit</key><true/>
<key>com.apple.developer.kernel.increased-debugging-memory-limit</key><true/>
<key>com.apple.developer.kernel.extended-virtual-addressing</key><true/>
</dict></plist>
EOF
sign_app "$APP" "$DEVICE_PROFILE" "$DOUT/entitlements.plist"
echo "packaged: $APP ($(du -sh "$APP" | cut -f1))"
