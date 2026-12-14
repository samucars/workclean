#!/bin/sh
# Builds the app and packs it into build/WorkClean-<version>.dmg, with a
# shortcut to /Applications to drag it onto.
set -eu
cd "$(dirname "$0")/.."

scripts/build-app.sh
version=$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/WorkCleanCore/Format.swift)
dmg="build/WorkClean-$version.dmg"

work=$(mktemp -d)
stage="$work/stage" mount="$work/mount"
trap 'hdiutil detach -quiet "$mount" 2>/dev/null || true; rm -rf "$work"' EXIT
mkdir "$stage" "$mount"
cp -R build/WorkClean.app "$stage/"
ln -s /Applications "$stage/Applications"
# The volume shows the app's icon. It sits at the root of the image, not in the app.
cp build/WorkClean.app/Contents/Resources/AppIcon.icns "$stage/.VolumeIcon.icns"

echo "==> Packing"
rm -f "$dmg"
# hdiutil does not carry the folder's custom-icon flag over, so it is set on
# the mounted volume (SetFile comes with the Command Line Tools), then the
# image is compressed.
hdiutil create -quiet -volname "WorkClean $version" -srcfolder "$stage" -fs HFS+ -format UDRW "$work/rw.dmg"
hdiutil attach -quiet -nobrowse -noverify -mountpoint "$mount" "$work/rw.dmg"
SetFile -a C "$mount"
hdiutil detach -quiet "$mount"
hdiutil convert -quiet "$work/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$dmg"
hdiutil verify -quiet "$dmg"
echo "==> $dmg ($(du -h "$dmg" | cut -f1 | tr -d ' '))"
