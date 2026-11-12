#!/bin/bash
# Mac: register the "Designed for iPad" wrapper with LaunchServices and launch it (the only way macOS
# runs an iOS app). Every BW_* environment variable is passed on; extra arguments go to the player.
# Output: build/stdout.log (Unity / game), build/stderr.log (shims / system)
set -euo pipefail
. "$(dirname "$0")/env.sh"
APP="$OUT/BigWalkMac.app"
[ -e "$APP/Wrapper/BigWalk.app/embedded.mobileprovision" ] || die "run ./build.sh && ./package_mac.sh first"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f -R "$APP"
: > "$OUT/stdout.log"; : > "$OUT/stderr.log"
ENVS=(); for v in $(env | grep -oE "^BW_[A-Z_]+" || true); do ENVS+=(--env "$v=${!v}"); done
open -n ${ENVS[@]+"${ENVS[@]}"} --stdout "$OUT/stdout.log" --stderr "$OUT/stderr.log" "$APP" --args -ApplePersistenceIgnoreState YES "$@"
