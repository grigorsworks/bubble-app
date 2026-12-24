#!/bin/bash
# Builds Bubble.app into ./build.noindex. The version comes from the VERSION file:
# raise it, run this, and the installed app offers the update.
set -euo pipefail
cd "$(dirname "$0")"
# BUBBLE_OUT=<folder> makes a trial build somewhere else, which is never offered as an update.
OUT="${BUBBLE_OUT:-build.noindex}"
VERSION="$(tr -d '[:space:]' < VERSION)"
swift build -c release
mkdir -p "$OUT"
STAGE="$(mktemp -d "$OUT/.stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Bubble.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp "$(swift build -c release --show-bin-path)/Bubble" "$APP/Contents/MacOS/Bubble"
# The voice: Kokoro's files, ONNX Runtime, and the small C file between them and Bubble.
mkdir -p "$APP/Contents/Frameworks"
cp -R Kokoro/model "$APP/Contents/Resources/Kokoro"
cp Kokoro/lib/libonnxruntime.dylib "$APP/Contents/Frameworks/"
clang -O2 -Wall -target arm64-apple-macos26.0 -IKokoro/include -dynamiclib Kokoro/voice.c -LKokoro/lib -lonnxruntime \
  -install_name @rpath/libbubblevoice.dylib -Wl,-rpath,@loader_path -o "$APP/Contents/Frameworks/libbubblevoice.dylib"
# The lines of "what's new" travel with the build, so the app in use can show them before updating.
NOTES="$(sed -n 's/^ *"\(.*\)",*$/<string>\1<\/string>/p' Sources/Bubble/WhatsNew.swift | sed 's/&/\&amp;/g')"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Bubble</string>
<key>CFBundleDisplayName</key><string>Bubble</string>
<key>CFBundleIdentifier</key><string>local.bubble.app</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleExecutable</key><string>Bubble</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>BubbleUpdateSource</key><string>$PWD/build.noindex/Bubble.app</string>
<key>BubbleNotes</key><array>$NOTES</array>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
<key>NSMicrophoneUsageDescription</key><string>Bubble listens when you click it, or for its name unless you switch that off in Settings.</string>
<key>NSCalendarsFullAccessUsageDescription</key><string>Bubble looks in your calendar and adds events when you ask it to.</string>
<key>NSRemindersFullAccessUsageDescription</key><string>Bubble reads and adds reminders when you ask it to.</string>
<key>NSDesktopFolderUsageDescription</key><string>Bubble finds, reads and tidies files here when you ask it to.</string>
<key>NSDocumentsFolderUsageDescription</key><string>Bubble finds, reads and tidies files here when you ask it to.</string>
<key>NSDownloadsFolderUsageDescription</key><string>Bubble finds, reads and tidies files here when you ask it to.</string>
<key>NSRemovableVolumesUsageDescription</key><string>Bubble finds, reads and tidies files here when you ask it to.</string>
<key>NSNetworkVolumesUsageDescription</key><string>Bubble finds, reads and tidies files here when you ask it to.</string>
<key>NSAppleEventsUsageDescription</key><string>Bubble reads pages and mails, and writes drafts, when you ask it to.</string>
</dict></plist>
P
if [ -n "${BUBBLE_OUT:-}" ]; then
# A trial needs no certificate, so macOS asks for no password. It is never installed.
for f in "$APP"/Contents/Frameworks/*.dylib "$APP"; do codesign --force --sign - "$f"; done
codesign --verify --strict "$APP"
else
# One fixed local certificate, so macOS knows it is the same app and keeps its permissions after an update.
IDENTITY=508496DBFDD8074E39C088B1FEDC2E3D9C83AB2E
if ! security find-certificate -a -Z -c "Bubble Local Signing" | grep -q "$IDENTITY"; then
  echo "The certificate \"Bubble Local Signing\" is missing from the login keychain. Nothing was built." >&2
  exit 1
fi
codesign --force --sign "$IDENTITY" "$APP"/Contents/Frameworks/*.dylib
codesign --force --sign "$IDENTITY" "$APP"
codesign --verify --strict -R="identifier \"local.bubble.app\" and certificate leaf = H\"$IDENTITY\"" "$APP"
fi
# Swap in the finished app in one go, so a half-made build is never offered.
[ -e "$OUT/Bubble.app" ] && mv "$OUT/Bubble.app" "$STAGE/old.app"
mv "$APP" "$OUT/Bubble.app"
echo "Built Bubble $VERSION"
