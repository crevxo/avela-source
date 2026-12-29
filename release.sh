#!/bin/bash
# Makes the two files of a release from what is committed: a DMG for people and a
# zip that Avela updates itself from.
set -euo pipefail
cd "$(dirname "$0")"
[ -z "$(git status --porcelain)" ] || { echo "Commit everything first." >&2; exit 1; }
rm -rf dist
mkdir -p dist/dmg
INSTALL_DIR="$PWD/dist/dmg" ./build.sh
APP="dist/dmg/Avela.app"
codesign --verify --deep --strict "$APP"
# An update without this certificate is turned down by every Avela out there.
codesign -d -r- "$APP" 2>&1 | grep -q 'certificate' || { echo "It isn't signed with Avela Signing." >&2; exit 1; }
if strings - "$APP/Contents/MacOS/Avela" | grep -q "$HOME"; then echo "Your home folder is named in it." >&2; exit 1; fi
ditto -c -k --keepParent "$APP" dist/Avela.zip
ln -s /Applications dist/dmg/Applications
hdiutil create -quiet -volname Avela -srcfolder dist/dmg -ov -format UDZO dist/Avela.dmg
echo "$(git rev-parse --short HEAD): version $(defaults read "$PWD/$APP/Contents/Info.plist" CFBundleShortVersionString)"
shasum -a 256 dist/Avela.dmg dist/Avela.zip
