#!/bin/sh
# Builds the app and packs it into build/WorkClean-<version>.dmg, with a
# shortcut to /Applications to drag it onto.
set -eu
cd "$(dirname "$0")/.."

scripts/build-app.sh
version=$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/WorkCleanCore/Format.swift)
dmg="build/WorkClean-$version.dmg"

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
cp -R build/WorkClean.app "$stage/"
ln -s /Applications "$stage/Applications"

echo "==> Packing"
rm -f "$dmg"
hdiutil create -quiet -volname "WorkClean $version" -srcfolder "$stage" -fs HFS+ \
    -format UDZO -imagekey zlib-level=9 "$dmg"
hdiutil verify -quiet "$dmg"
echo "==> $dmg ($(du -h "$dmg" | cut -f1 | tr -d ' '))"
