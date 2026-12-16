#!/bin/sh
# Build libghostty-vt as an xcframework for SwiftPM.
# Needs zig 0.17 (Ghostty's build.zig.zon pins the minimum) and Xcode.
#
# Whir follows one commit of Ghostty, since the library's interface still
# changes. To try another: GHOSTTY_REV=<commit> Scripts/build-libghostty.sh
set -eu
cd "$(dirname "$0")/.."

REV="${GHOSTTY_REV:-5a4fa5eb335133a856d44c4929dfd7c8ca81cf0e}"
if [ ! -d Vendor/ghostty ]; then
  git init -q Vendor/ghostty
  git -C Vendor/ghostty remote add origin https://github.com/ghostty-org/ghostty
fi
cd Vendor/ghostty
git fetch -q --depth 1 origin "$REV"
git checkout -q FETCH_HEAD

zig build -Demit-lib-vt -Demit-xcframework -Doptimize=ReleaseFast
echo "built: Vendor/ghostty/zig-out/lib/ghostty-vt.xcframework"
