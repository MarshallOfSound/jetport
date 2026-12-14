#!/bin/bash
# Builds Jetport.app into ./dist. Works with just the Command Line Tools (no Xcode needed).
set -euo pipefail
cd "$(dirname "$0")"

# The macOS 27 SDK turns SwiftUI's @State into a macro whose plugin only ships with Xcode,
# so prefer the 26.x SDK when building with the Command Line Tools alone.
SDK_ARGS=()
if ! xcodebuild -version >/dev/null 2>&1; then
  for sdk in /Library/Developer/CommandLineTools/SDKs/MacOSX26*.sdk; do
    [ -d "$sdk" ] && SDK_ARGS=(--sdk "$sdk")
  done
fi

swift build -c release ${SDK_ARGS[@]+"${SDK_ARGS[@]}"}
BIN="$(swift build -c release ${SDK_ARGS[@]+"${SDK_ARGS[@]}"} --show-bin-path)"

APP="dist/Jetport.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"
cp "$BIN/Jetport" "$APP/Contents/MacOS/Jetport"
cp Support/Info.plist "$APP/Contents/Info.plist"
ditto .build/artifacts/webrtc/WebRTC/WebRTC.xcframework/macos-x86_64_arm64/WebRTC.framework "$APP/Contents/Frameworks/WebRTC.framework"
ditto .build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework "$APP/Contents/Frameworks/Sparkle.framework"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/Jetport" 2>/dev/null || true

ICONSET="$(mktemp -d)/AppIcon.iconset"
swift ${SDK_ARGS[@]+-sdk "${SDK_ARGS[1]}"} Support/make-icon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# Ad hoc by default, which is enough to run locally. Set CODESIGN_IDENTITY for a distributable build.
Support/sign.sh "$APP" "${CODESIGN_IDENTITY:--}"
echo "Built $APP"
