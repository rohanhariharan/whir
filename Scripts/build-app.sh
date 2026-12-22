#!/bin/zsh
# Build Jet.app into .build/app, with two zips of it: jet-<version> to download,
# and whir-<version>, the same app named Whir.app, which the updater fetches.
# Copies from before the new name take nothing else.
#
#   Scripts/build-app.sh            for Apple silicon and Intel
#   Scripts/build-app.sh --native   for this Mac only, which is quicker
#
# Without WHIR_SIGN_IDENTITY the app is signed for this Mac only: one that was
# downloaded is stopped by macOS until its owner allows it. To share it freely,
# sign with a "Developer ID Application" identity and have Apple notarize it.
set -euo pipefail
cd "${0:A:h}/.."

flags=(-c release)
arch=macos-universal
case ${1:-} in
  "") flags+=(--arch arm64 --arch x86_64) ;;
  --native) arch=macos-$(uname -m) ;;
  *) echo "usage: Scripts/build-app.sh [--native]" >&2; exit 2 ;;
esac

swift build $flags
products=$(swift build $flags --show-bin-path)

out=.build/app
app=$out/Jet.app
rm -rf $app $out/Whir.app
mkdir -p $app/Contents/MacOS $app/Contents/Resources

cp $products/jet $app/Contents/MacOS/jet
# Debug notes name the folders it was built in.
strip -S -x $app/Contents/MacOS/jet
cp -R $products/jet_jet.bundle $app/Contents/Resources/
cp App/Icon/compiled/Assets.car App/Icon/compiled/Jet.icns $app/Contents/Resources/
cp -R App/Licenses $app/Contents/Resources/Licenses
cp LICENSE $app/Contents/Resources/Licenses/Jet.txt
cp App/Info.plist $app/Contents/Info.plist
# Counting commits gives each build a higher number than the last.
plutil -replace CFBundleVersion -string "$(git rev-list --count HEAD)" $app/Contents/Info.plist
version=$(plutil -extract CFBundleShortVersionString raw $app/Contents/Info.plist)

# Boxes run in a helper of their own, built on Apple's Containerization. It
# only runs on Apple silicon with macOS 26, so it is built for arm64 alone.
(cd Box && swift build -c release --arch arm64)
mkdir -p $app/Contents/Helpers
cp "$(cd Box && swift build -c release --arch arm64 --show-bin-path)/whir-box" $app/Contents/Helpers/whir-box
strip -S -x $app/Contents/Helpers/whir-box
mkdir -p $app/Contents/Resources/Licenses/whir-box
for package in Box/.build/checkouts/*(/); do
  for file in $package/LICENSE*(N.) $package/COPYING*(N.); do
    cp $file $app/Contents/Resources/Licenses/whir-box/${package:t}.txt
    break
  done
  for file in $package/NOTICE*(N.); do
    cp $file "$app/Contents/Resources/Licenses/whir-box/${package:t} notice.txt"
    break
  done
done

identity=${WHIR_SIGN_IDENTITY:--}
sign=(--force --options runtime --entitlements App/whir.entitlements --sign $identity)
# Notarizing needs a time from Apple's server, which only a real identity gets.
[[ $identity == - ]] || sign+=(--timestamp)
# The helper first, with the one entitlement it needs to make VMs.
helper=(--force --options runtime --entitlements Box/vz.entitlements --sign $identity)
[[ $identity == - ]] || helper+=(--timestamp)
codesign $helper $app/Contents/Helpers/whir-box
codesign $sign $app
codesign --verify --strict --deep $app

zip=$out/jet-$version-$arch.zip
rm -f $zip
ditto -c -k --keepParent $app $zip

# The update: the same bundle under the old name. The signature doesn't cover
# what the folder is called.
update=$out/whir-$version-$arch.zip
ditto $app $out/Whir.app
rm -f $update
ditto -c -k --keepParent $out/Whir.app $update
rm -rf $out/Whir.app
echo "$PWD/$app"
echo "$PWD/$zip"
echo "$PWD/$update"
