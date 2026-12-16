#!/bin/sh
# Build libghostty-vt as an xcframework for SwiftPM.
# Needs: zig >= 0.17.0 (Ghostty's build.zig.zon pins the minimum) and Xcode.
set -eu
cd "$(dirname "$0")/.."

REV="${GHOSTTY_REV:-main}"
if [ ! -d Vendor/ghostty ]; then
  mkdir -p Vendor
  git clone --depth 1 --branch "$REV" https://github.com/ghostty-org/ghostty Vendor/ghostty
fi

cd Vendor/ghostty
zig build -Demit-lib-vt -Demit-xcframework -Doptimize=ReleaseFast
echo "built: Vendor/ghostty/zig-out/lib/ghostty-vt.xcframework"
