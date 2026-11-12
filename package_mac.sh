#!/bin/bash
# Mac: finish build.sh's app as a "Designed for iPad" app (Info.plist, game data, plugins, icon) and sign it.
set -euo pipefail
. "$(dirname "$0")/env.sh"
require_path GAME_APP MAC_PROFILE
require SIGN_IDENTITY MAC_BUNDLE_ID
APP="$OUT/BigWalkMac.app/Wrapper/BigWalk.app"
[ -x "$APP/BigWalk" ] || die "run ./build.sh first"

write_info_plist "$APP" "$MAC_BUNDLE_ID"

[ -d "$APP/Data" ] || copy_game_data "$APP/Data"
add_game_assets "$APP"

"$HERE/retag_plugins.sh"
cp "$OUT/plugins/"* "$APP/Frameworks/"
add_eos_proxy "$APP" "$APP/Frameworks/libEOSSDK-Mac-Shipping"

security cms -D -i "$MAC_PROFILE" > "$OUT/mac-profile.plist"
plutil -extract Entitlements xml1 -o "$OUT/mac-entitlements.plist" "$OUT/mac-profile.plist"
sign_app "$APP" "$MAC_PROFILE" "$OUT/mac-entitlements.plist"
echo "packaged: $OUT/BigWalkMac.app"
