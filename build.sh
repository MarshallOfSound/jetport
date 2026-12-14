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

# The updater (Squirrel.Mac) is optional. Support/build-squirrel.sh builds it, which needs Xcode;
# when its frameworks are present Jetport is compiled against them, and otherwise it has no updater.
SQUIRREL="${SQUIRREL_FRAMEWORKS:-.build/squirrel}"
SQUIRREL_ARGS=()
if [ -d "$SQUIRREL/Squirrel.framework" ]; then
  SQUIRREL="$(cd "$SQUIRREL" && pwd)"   # the compiler needs an absolute path
  SQUIRREL_ARGS=(-Xswiftc -F -Xswiftc "$SQUIRREL" -Xcc -F -Xcc "$SQUIRREL" -Xlinker -F -Xlinker "$SQUIRREL")
  echo "Building with the updater (Squirrel.Mac $(cat "$SQUIRREL/REVISION" 2>/dev/null || echo unknown))"
else
  echo "Building without the updater: no Squirrel frameworks in $SQUIRREL"
fi

BUILD=(swift build -c release ${SDK_ARGS[@]+"${SDK_ARGS[@]}"} ${SQUIRREL_ARGS[@]+"${SQUIRREL_ARGS[@]}"})
"${BUILD[@]}"
BIN="$("${BUILD[@]}" --show-bin-path)"

APP="dist/Jetport.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"
cp "$BIN/Jetport" "$APP/Contents/MacOS/Jetport"
cp Support/Info.plist "$APP/Contents/Info.plist"
ditto .build/artifacts/webrtc/WebRTC/WebRTC.xcframework/macos-x86_64_arm64/WebRTC.framework "$APP/Contents/Frameworks/WebRTC.framework"
# Jetport ships for Apple silicon only.
lipo "$APP/Contents/Frameworks/WebRTC.framework/Versions/A/WebRTC" -thin arm64 -output "$APP/Contents/Frameworks/WebRTC.framework/Versions/A/WebRTC"
if [ ${#SQUIRREL_ARGS[@]} -gt 0 ]; then
  for name in Squirrel ReactiveObjC Mantle; do
    ditto "$SQUIRREL/$name.framework" "$APP/Contents/Frameworks/$name.framework"
    # Headers and module maps are for compiling; they have no place in the shipped app.
    rm -rf "$APP/Contents/Frameworks/$name.framework/"{Headers,Modules} "$APP/Contents/Frameworks/$name.framework/Versions/A/"{Headers,Modules}
  done
fi
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/Jetport" 2>/dev/null || true

ICONSET="$(mktemp -d)/AppIcon.iconset"
swift ${SDK_ARGS[@]+-sdk "${SDK_ARGS[1]}"} Support/make-icon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# Ad hoc by default, which is enough to run locally. Set CODESIGN_IDENTITY for a distributable build.
Support/sign.sh "$APP" "${CODESIGN_IDENTITY:--}"
echo "Built $APP"
