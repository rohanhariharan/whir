#!/bin/sh
# Build Jet for Linux. Run it on Linux, with Ghostty's library built in ~/ghostty
# (zig build -Demit-lib-vt). The two -Xfrontend words get Debian's Swift past
# GTK's headers.
cd "$(dirname "$0")"
PKG_CONFIG_PATH="$HOME/ghostty/zig-out/lib/pkgconfig" exec swift build \
    --scratch-path "${SCRATCH:-$HOME/jet-linux-build}" \
    -Xswiftc -Xfrontend -Xswiftc -validate-tbd-against-ir=none \
    -Xlinker "$HOME/ghostty/zig-out/lib/libghostty-vt.a" "$@"
