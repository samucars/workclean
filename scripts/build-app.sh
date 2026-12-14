#!/bin/sh
# Builds build/WorkClean.app: the menu bar app with the `workclean` command
# line tool inside it. Needs only the Command Line Tools (no Xcode).
set -eu
cd "$(dirname "$0")/.."

version=$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/WorkCleanCore/Format.swift)
minimum=$(sed -n 's/.*\.macOS(\.v\([0-9][0-9]*\)).*/\1/p' Package.swift).0
[ -n "$version" ] && [ "$minimum" != ".0" ] || { echo "build-app: could not read the version or the minimum macOS" >&2; exit 1; }

echo "==> Compiling (release)"
swift build -c release --product WorkCleanBar
swift build -c release --product workclean
bin=$(swift build -c release --show-bin-path)

app=build/WorkClean.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

# The tool sits beside the app's executable; the app links it into the PATH on request.
cp "$bin/WorkCleanBar" "$bin/workclean" "$app/Contents/MacOS/"
strip -rSTx "$app/Contents/MacOS/WorkCleanBar" "$app/Contents/MacOS/workclean"

echo "==> Making the icon"
# Only the .icns goes into the app; the source artwork stays in assets/.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -O -o "$work/make-icon" scripts/make-icon.swift
"$work/make-icon" assets/AppIcon-1024.png "$work/AppIcon.iconset"
iconutil -c icns -o "$app/Contents/Resources/AppIcon.icns" "$work/AppIcon.iconset"

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleDisplayName</key><string>WorkClean</string>
    <key>CFBundleExecutable</key><string>WorkCleanBar</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>br.com.workclean.bar</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>WorkClean</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$version</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key><string>$minimum</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
# The app's own texts follow the system language (Sources/WorkCleanCore/Localization.swift).
# Declaring the same localizations makes the system's texts (alert buttons,
# menus) match them: Portuguese for a Portuguese system, English otherwise.
for language in en pt pt-BR; do
    mkdir -p "$app/Contents/Resources/$language.lproj"
    printf '"CFBundleDisplayName" = "WorkClean";\n' > "$app/Contents/Resources/$language.lproj/InfoPlist.strings"
done
plutil -lint "$app/Contents/Info.plist" >/dev/null

echo "==> Signing (ad hoc)"
codesign --force --sign - --identifier br.com.workclean.cli "$app/Contents/MacOS/workclean"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

echo "==> $app ($(du -sh "$app" | cut -f1 | tr -d ' '), version $version, macOS $minimum+)"
