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

# Inside out: nested code first, then whatever contains it. No --deep: Sparkle's pieces must be
# signed one at a time, in this order, and its downloader service keeps its own entitlements.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
if [ -d "$SPARKLE" ]; then
  codesign "${ARGS[@]}" "$SPARKLE/Versions/B/XPCServices/Installer.xpc"
  codesign "${ARGS[@]}" --preserve-metadata=entitlements "$SPARKLE/Versions/B/XPCServices/Downloader.xpc"
  codesign "${ARGS[@]}" "$SPARKLE/Versions/B/Autoupdate"
  codesign "${ARGS[@]}" "$SPARKLE/Versions/B/Updater.app"
  codesign "${ARGS[@]}" "$SPARKLE"
fi
codesign "${ARGS[@]}" "$APP/Contents/Frameworks/WebRTC.framework"
codesign "${ARGS[@]}" --entitlements "$HERE/Jetport.entitlements" "$APP"
codesign --verify --deep --strict "$APP"
