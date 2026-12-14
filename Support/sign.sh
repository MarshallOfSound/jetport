#!/bin/bash
# Signs a built Jetport.app in place. Usage: Support/sign.sh <app> [identity]
#
# With no identity the signature is ad hoc. With a Developer ID identity it adds the hardened
# runtime and a secure timestamp, which notarization requires. This script only signs: it never
# builds or runs anything from the app, so it is safe to run where signing credentials are reachable.
set -euo pipefail

APP="${1:?usage: sign.sh <app> [identity]}"
IDENTITY="${2:--}"
HERE="$(cd "$(dirname "$0")" && pwd)"

ARGS=(--force --sign "$IDENTITY")
if [ "$IDENTITY" != "-" ]; then
  ARGS+=(--options runtime --timestamp)
fi

# Inside out: nested code first, then whatever contains it.
FRAMEWORKS="$APP/Contents/Frameworks"
if [ -d "$FRAMEWORKS/Squirrel.framework" ]; then
  # ShipIt is the helper that swaps in a downloaded update after the app quits.
  codesign "${ARGS[@]}" "$FRAMEWORKS/Squirrel.framework/Versions/A/Resources/ShipIt"
  for name in Mantle ReactiveObjC Squirrel; do
    codesign "${ARGS[@]}" "$FRAMEWORKS/$name.framework"
  done
fi
codesign "${ARGS[@]}" "$APP/Contents/Frameworks/WebRTC.framework"
codesign "${ARGS[@]}" --entitlements "$HERE/Jetport.entitlements" "$APP"
codesign --verify --deep --strict "$APP"
