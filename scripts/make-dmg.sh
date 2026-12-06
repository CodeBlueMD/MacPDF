#!/bin/zsh
# Builds a Release MacPDF.app and packages it as build/MacPDF-<version>.dmg
# (drag-to-Applications layout). Run from the repo root after fetch-pdfium.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

xcodegen generate >/dev/null
xcodebuild -scheme MacPDF -configuration Release -derivedDataPath build build -quiet

app="build/Build/Products/Release/MacPDF.app"
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Contents/Info.plist")
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

cp -R "$app" "$stage/"
ln -s /Applications "$stage/Applications"

dmg="build/MacPDF-$version.dmg"
rm -f "$dmg"
hdiutil create -volname "MacPDF $version" -srcfolder "$stage" -fs HFS+ -format UDZO -ov "$dmg" >/dev/null
hdiutil verify "$dmg" >/dev/null
echo "$dmg"
