#!/bin/bash
# iOS Simulator (e.g. iPhone Duo): the device app (SLIM=1 ./package_device.sh) with every Mach-O retagged
# to the simulator platform, ad-hoc signed, installed on the booted simulator (or SIM=<udid>), the game data
# copied to its Documents, then launched (BW_* variables are passed on). Output: build/sim-run.log. Online login doesn't work here (EOS
# can't use the simulator's keychain with an ad-hoc signature).
set -euo pipefail
. "$(dirname "$0")/env.sh"
SRC="$OUT/device/BigWalk.app"
[ -d "$SRC" ] && [ -d "$OUT/device/Data" ] || die "run ./build.sh && SLIM=1 ./package_device.sh first"
SIM="${SIM:-booted}"
APP="$OUT/sim/BigWalk.app"
rm -rf "$APP"; mkdir -p "$OUT/sim"; cp -R "$SRC" "$APP"
rm -rf "$APP/_CodeSignature" "$APP/embedded.mobileprovision"
while IFS= read -r -d '' f; do
  if file "$f" | grep -q Mach-O; then
    vtool -set-build-version 7 "$MINOS" "$(xcrun --sdk iphonesimulator --show-sdk-version)" -replace -output "$f" "$f" 2>/dev/null   # 7: iOS Simulator
  fi
done < <(find "$APP" -type f -print0)
find "$APP" -name _CodeSignature -prune -exec rm -rf {} \;
for f in "$APP"/Frameworks/*; do codesign -f -s - "$f" 2>/dev/null; done
codesign -f -s - "$APP" 2>/dev/null

ID="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Info.plist")"
xcrun simctl install "$SIM" "$APP"
DATA="$(xcrun simctl get_app_container "$SIM" "$ID" data)/Documents/Data"
if [ ! -f "$DATA/data.unity3d" ]; then mkdir -p "$DATA"; cp -Rc "$OUT/device/Data/." "$DATA/"; fi   # APFS clones: instant
for v in $(env | grep -oE "^BW_[A-Z_]+" || true); do export "SIMCTL_CHILD_$v=${!v}"; done   # BW_* into the app
xcrun simctl launch --console-pty --terminate-running-process "$SIM" "$ID" > "$OUT/sim-run.log" 2>&1 &
echo "launched $ID (log: $OUT/sim-run.log)"
