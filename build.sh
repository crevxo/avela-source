#!/bin/bash
# Builds Avela.app and puts it in Applications.
set -euo pipefail
cd "$(dirname "$0")"
VERSION="0.1.0"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Avela.app"
INSTALLED="${INSTALL_DIR:-/Applications}/Avela.app"

swift build -c release
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Avela" "$APP/Contents/MacOS/Avela"
[ -d Resources/Sounds ] && cp -R Resources/Sounds "$APP/Contents/Resources/Sounds"
strip -x "$APP/Contents/MacOS/Avela"
xcrun actool Resources/Avela.icon --compile "$APP/Contents/Resources" --app-icon Avela \
  --platform macosx --minimum-deployment-target 26.0 --enable-on-demand-resources NO \
  --output-partial-info-plist "$STAGE/icon.plist" --output-format human-readable-text > /dev/null

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Avela</string>
    <key>CFBundleDisplayName</key><string>Avela</string>
    <key>CFBundleExecutable</key><string>Avela</string>
    <key>CFBundleIdentifier</key><string>com.avela.app</string>
    <key>CFBundleIconFile</key><string>Avela</string>
    <key>CFBundleIconName</key><string>Avela</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSMicrophoneUsageDescription</key><string>Avela listens while you talk to it.</string>
    <key>NSSpeechRecognitionUsageDescription</key><string>Avela turns what you say into text on this Mac.</string>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP"

if pgrep -qf "$INSTALLED/Contents/MacOS/"; then
  osascript -e 'quit app id "com.avela.app"' > /dev/null 2>&1 || true
  sleep 1
fi
rm -rf "$INSTALLED"
ditto "$APP" "$INSTALLED"
# Permissions belong to one exact build. Old ones look switched on and don't
# work, so let the app ask again.
tccutil reset All com.avela.app > /dev/null 2>&1 || true
echo "Installed $INSTALLED ($(du -sh "$INSTALLED" | cut -f1))"
