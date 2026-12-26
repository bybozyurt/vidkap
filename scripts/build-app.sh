#!/bin/bash
# Builds VidKap.app: build-app.sh [release|debug] [output folder]
# UNIVERSAL=1 builds for Apple silicon and Intel instead of only this Mac.
# The debug app has its own identifier, so it can run next to an installed one.
set -euo pipefail
cd "$(dirname "$0")/.."

configuration="${1:-release}"
output="${2:-dist}"
version="$(sed -n 's/.*"version": "\(.*\)".*/\1/p' extension/manifest.json)"
identifier="local.vidkap.VidKap"
[ "$configuration" = debug ] && identifier="$identifier.debug"

options=(-c "$configuration")
[ -n "${UNIVERSAL:-}" ] && options+=(--arch arm64 --arch x86_64)
swift build "${options[@]}"
built="$(swift build "${options[@]}" --show-bin-path)"

app="$output/VidKap.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$built/VidKap" "$built/vidkap-host" "$app/Contents/MacOS/"
cp Resources/VidKap.icns "$app/Contents/Resources/"
cp -R extension "$app/Contents/Resources/Extension"

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$identifier</string>
  <key>CFBundleName</key><string>VidKap</string>
  <key>CFBundleExecutable</key><string>VidKap</string>
  <key>CFBundleIconFile</key><string>VidKap</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>CFBundleDevelopmentRegion</key><string>tr</string>
  <key>CFBundleLocalizations</key><array><string>tr</string></array>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <!-- Videos come from whatever site the user is on, including the few still without https. -->
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>
  <key>NSDownloadsFolderUsageDescription</key><string>İndirdiğin videolar bu klasöre kaydedilir.</string>
</dict>
</plist>
PLIST

# Not notarized: on other Macs a downloaded copy must be allowed by hand. Avoiding that needs an Apple Developer ID.
codesign --force --sign - "$app/Contents/MacOS/vidkap-host"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "$app"
