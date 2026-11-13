# Sourced by the build scripts: settings from config.sh, defaults from config.example.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -f "$HERE/config.sh" ] && . "$HERE/config.sh"
. "$HERE/config.example.sh"

OUT="$HERE/build"
TRAMP="$UNITY_IOS_SUPPORT/Trampoline"
MINOS=15.0

die() { echo "error: $*" >&2; exit 1; }
# require VAR... : must be set (config.sh)
require() { for v; do [ -n "${!v:-}" ] || die "$v is not set (copy config.example.sh to config.sh)"; done; }
# require_path VAR... : must name an existing file or folder
require_path() { for v; do require "$v"; [ -e "${!v}" ] || die "$v not found: ${!v}"; done; }

GAME_DATA="$GAME_APP/Contents/Resources/Data"

# fix_paths MACHO: macOS-style system framework paths (.../Versions/C/Foundation) -> iOS paths
fix_paths() {
  otool -L "$1" | tail -n +2 | awk '{print $1}' | while read -r lib; do
    if [[ "$lib" =~ ^/System/Library/Frameworks/([^/]+)\.framework/Versions/[A-Z]/([^/]+)$ ]]; then
      install_name_tool -change "$lib" "/System/Library/Frameworks/${BASH_REMATCH[1]}.framework/${BASH_REMATCH[2]}" "$1" 2>/dev/null
    fi
  done
}

# copy_game_data DEST: the macOS build's data in the iOS player's layout (APFS clones, no extra disk)
copy_game_data() {
  local D="$1" f
  mkdir -p "$D/Managed" "$D/Resources"
  for f in boot.config data.unity3d sharedassets0.resource sharedassets1.resource sharedassets2.resource \
           RuntimeInitializeOnLoads.json ScriptingAssemblies.json; do
    cp -c "$GAME_DATA/$f" "$D/$f"
  done
  cp -c -R "$GAME_DATA/il2cpp_data/Metadata" "$D/Managed/Metadata"
  cp -c -R "$GAME_DATA/il2cpp_data/Resources" "$D/Managed/Resources"
  cp -c "$GAME_DATA/Resources/unity default resources" "$D/unity default resources"
  cp -c "$GAME_DATA/Resources/unity default resources" "$D/Resources/unity default resources"
  cp -c -R "$GAME_DATA/StreamingAssets" "$D/Raw"
  ln -s Managed "$D/il2cpp_data"
  # The game shipped no working iOS EOS settings; use its macOS client / deployment for iOS.
  python3 - "$D/Raw/EOS" <<'PY'
import json, sys
from pathlib import Path
eos = Path(sys.argv[1])
ios, mac = (json.loads((eos / f"eos_{p}_config.json").read_text()) for p in ("ios", "macos"))
for key in ("clientCredentials", "deployment", "authScopeOptionsFlags"):
    ios[key] = mac[key]
(eos / "eos_ios_config.json").unlink()   # an APFS clone of the game's file: replace, don't write through
(eos / "eos_ios_config.json").write_text(json.dumps(ios, indent=4))
PY
}

# add_eos_proxy APP SDK: build the EOS proxy against the EOS SDK binary in the app and point the game's
# EOS P/Invokes (GameAssembly + metadata) at it
add_eos_proxy() {
  local APP="$1" SDK="$2"
  xcrun --sdk iphoneos swiftc -target "arm64-apple-ios$MINOS" -swift-version 5 -O -emit-library -module-name EOSDeviceIdShim \
    -module-cache-path "$OUT/swift-module-cache" -import-objc-header "$HERE/src/plugins/EOSTypes.h" \
    -o "$APP/Frameworks/libEOSSDK-DeviceIdShim" "$HERE/src/plugins/EOSDeviceIdShim.swift" \
    -Xlinker -install_name -Xlinker @rpath/libEOSSDK-DeviceIdShim -Xlinker -reexport_library -Xlinker "$SDK"
  python3 "$HERE/patches/patch_eos_name.py" \
    "$APP/Frameworks/GameAssembly.framework/GameAssembly" "$APP/Data/Managed/Metadata/global-metadata.dat"
}

# write_info_plist APP BUNDLE_ID
write_info_plist() {
cat > "$1/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>BigWalk</string>
<key>CFBundleIdentifier</key><string>$2</string>
<key>CFBundleName</key><string>Big Walk</string>
<key>CFBundleDisplayName</key><string>Big Walk</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.6.0</string>
<key>CFBundleSupportedPlatforms</key><array><string>iPhoneOS</string></array>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>DTPlatformName</key><string>iphoneos</string>
<key>LSRequiresIPhoneOS</key><true/>
<key>MinimumOSVersion</key><string>$MINOS</string>
<key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
<key>UIRequiredDeviceCapabilities</key><array><string>arm64</string><string>metal</string></array>
<key>UIRequiresFullScreen</key><true/>
<key>UIStatusBarHidden</key><true/>
<key>UIApplicationSupportsIndirectInputEvents</key><true/>
<key>UISupportedInterfaceOrientations</key><array><string>UIInterfaceOrientationLandscapeLeft</string><string>UIInterfaceOrientationLandscapeRight</string></array>
<key>UISupportedInterfaceOrientations~ipad</key><array><string>UIInterfaceOrientationLandscapeLeft</string><string>UIInterfaceOrientationLandscapeRight</string></array>
<key>UIApplicationExitsOnSuspend</key><false/>
<key>NSMicrophoneUsageDescription</key><string>Voice chat</string>
<key>NSLocalNetworkUsageDescription</key><string>LAN play</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>
<key>unityCloudProjectID</key><string></string>
<key>UIApplicationSceneManifest</key><dict>
  <key>UIApplicationSupportsMultipleScenes</key><true/>   <!-- needed for the external display scene -->
  <key>UISceneConfigurations</key><dict><key>UIWindowSceneSessionRoleApplication</key><array><dict>
    <key>UISceneConfigurationName</key><string>Default Configuration</string>
    <key>UISceneDelegateClassName</key><string>UnityScene</string>
  </dict></array>
  <key>UIWindowSceneSessionRoleExternalDisplayNonInteractive</key><array><dict>
    <key>UISceneConfigurationName</key><string>External Display</string>
    <key>UISceneDelegateClassName</key><string>BWExternalDisplayScene</string>
  </dict></array></dict>
</dict>
</dict></plist>
EOF
}

# add_game_assets APP: app icon (from the game's PlayerIcon.icns) and, if extracted, the game's icon
# font (tools/extract_icon_font.py) for the touch controls
add_game_assets() {
  local APP="$1" A="$OUT/assets"
  if [ ! -f "$A/Assets.xcassets/AppIcon.appiconset/AppIcon1024.png" ]; then
    rm -rf "$A/icon.iconset" "$A/Assets.xcassets"; mkdir -p "$A/Assets.xcassets/AppIcon.appiconset"
    iconutil -c iconset -o "$A/icon.iconset" "$GAME_APP/Contents/Resources/PlayerIcon.icns"
    # largest image; keep the artwork inside the macOS icon's rounded square (824 of 1024 px, centred,
    # cropped a little further so no corner shows), upscale, drop alpha (iOS icons are opaque, and iOS
    # applies its own corner mask)
    local src="$A/icon.iconset/$(ls -S "$A/icon.iconset" | head -1)" px
    px=$(sips -g pixelWidth "$src" | awk '/pixelWidth/ {print $2}')
    sips -c $((px * 780 / 1024)) $((px * 780 / 1024)) "$src" --out "$A/icon-crop.png" >/dev/null
    sips -s format jpeg -s formatOptions 100 -z 1024 1024 "$A/icon-crop.png" --out "$A/icon.jpg" >/dev/null
    sips -s format png "$A/icon.jpg" --out "$A/Assets.xcassets/AppIcon.appiconset/AppIcon1024.png" >/dev/null
    echo '{"images":[{"filename":"AppIcon1024.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}' \
      > "$A/Assets.xcassets/AppIcon.appiconset/Contents.json"
    echo '{"info":{"author":"xcode","version":1}}' > "$A/Assets.xcassets/Contents.json"
  fi
  xcrun actool "$A/Assets.xcassets" --compile "$APP" --platform iphoneos --minimum-deployment-target "$MINOS" \
    --app-icon AppIcon --target-device iphone --target-device ipad --output-partial-info-plist "$A/icon-info.plist" \
    --output-format human-readable-text >/dev/null
  python3 - "$APP/Info.plist" "$A/icon-info.plist" <<'PY'
import plistlib, sys
info = plistlib.load(open(sys.argv[1], 'rb')); info.update(plistlib.load(open(sys.argv[2], 'rb')))
plistlib.dump(info, open(sys.argv[1], 'wb'))
PY
  if [ -f "$A/HouseHouseIcons.ttf" ]; then cp "$A/HouseHouseIcons.ttf" "$APP/"
  else echo "note: build/assets/HouseHouseIcons.ttf missing (tools/extract_icon_font.py); touch controls use SF Symbols"; fi
}

# sign_app APP PROFILE ENTITLEMENTS: nested code first, then the app
sign_app() {
  local APP="$1" f
  cp "$2" "$APP/embedded.mobileprovision"
  for f in "$APP/Frameworks/"*; do codesign -f -s "$SIGN_IDENTITY" "$f" 2>/dev/null || die "codesign failed: $f"; done
  codesign -f -s "$SIGN_IDENTITY" --entitlements "$3" "$APP" 2>/dev/null || die "codesign failed: $APP"
  codesign --verify --deep --strict "$APP" || die "signature check failed: $APP"
}
