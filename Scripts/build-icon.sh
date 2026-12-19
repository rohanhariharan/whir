#!/bin/zsh
# Draw Whir's icon and compile it, after changing App/Icon/draw.py. Needs
# Xcode 26 or later. What comes out is kept in the repository, so building the
# app needs none of this.
set -euo pipefail
cd "${0:A:h}/.."

python3 App/Icon/draw.py
work=$(mktemp -d)
trap 'rm -rf $work' EXIT

# The app's own icon: layers that macOS lights, darkens and tints.
xcrun actool $PWD/App/Icon/Whir.icon --compile $work --app-icon Whir --platform macosx \
  --minimum-deployment-target 14.0 --output-partial-info-plist $work/info.plist >/dev/null
mkdir -p App/Icon/compiled
cp $work/Assets.car $work/Whir.icns App/Icon/compiled/

# Pictures of its styles, for Settings, the welcome and the Dock.
tool="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
for pair in Default:icon-light Dark:icon-dark ClearLight:icon-glass; do
  "$tool" App/Icon/Whir.icon --export-image --output-file Sources/whir/Resources/${pair#*:}.png \
    --platform macOS --rendition ${pair%:*} --width 512 --height 512 --scale 1 >/dev/null
done
# The clear one comes on grey, where glass should show what is behind it.
swift App/Icon/clear.swift Sources/whir/Resources/icon-glass.png
