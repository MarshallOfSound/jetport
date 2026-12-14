#!/bin/bash
# Builds Squirrel.Mac (the app updater) and its two dependencies from source, for arm64.
# Usage: Support/build-squirrel.sh <output-dir>
#
# Needs Xcode: Squirrel.Mac builds with GN and Ninja against Chromium's build files, exactly as its
# own CI does. Everything fetched is pinned: Squirrel.Mac and depot_tools by the commits below, and
# the toolchain and libraries by the revisions in Squirrel.Mac's DEPS file.
#
# Jetport builds without this too; it then simply has no updater (see build.sh).
set -euo pipefail

SQUIRREL_REVISION=4ad097499fab49c34755981aefaa66ffcd608d71
# The depot_tools revision Squirrel.Mac's own CI uses at SQUIRREL_REVISION.
DEPOT_TOOLS_REVISION=ed9c87f6f12f6b87210e7025d4a36a5a72a2ccd4

OUT="${1:?usage: build-squirrel.sh <output-dir>}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fetch() { git init -q "$2" && git -C "$2" fetch -q --depth 1 "$1" "$3" && git -C "$2" checkout -q FETCH_HEAD; }
fetch https://github.com/Squirrel/Squirrel.Mac.git "$WORK/squirrel" "$SQUIRREL_REVISION"
fetch https://chromium.googlesource.com/chromium/tools/depot_tools.git "$WORK/depot_tools" "$DEPOT_TOOLS_REVISION"

export PATH="$WORK/depot_tools:$PATH" DEPOT_TOOLS_UPDATE=0 DEPOT_TOOLS_METRICS=0
cd "$WORK/squirrel"
cp standalone.gclient .gclient
gclient sync --no-history --shallow
buildtools/mac/gn gen out/Release --args='is_debug=false target_cpu="arm64"'
third_party/ninja/ninja -C out/Release squirrel_framework reactiveobjc_framework mantle_framework

rm -rf "$OUT"
mkdir -p "$OUT"
for name in Squirrel ReactiveObjC Mantle; do
  ditto "out/Release/$name.framework" "$OUT/$name.framework"
  # The frameworks ship Objective-C headers only. A module map lets Swift import them.
  mkdir -p "$OUT/$name.framework/Versions/A/Modules"
  printf 'framework module %s {\n  umbrella header "%s.h"\n  export *\n  module * { export * }\n}\n' "$name" "$name" \
    > "$OUT/$name.framework/Versions/A/Modules/module.modulemap"
  ln -sfn Versions/Current/Modules "$OUT/$name.framework/Modules"
done
echo "$SQUIRREL_REVISION" > "$OUT/REVISION"
echo "Built Squirrel.Mac $SQUIRREL_REVISION into $OUT"
