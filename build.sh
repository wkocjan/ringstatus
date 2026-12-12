#!/bin/sh
# Builds RingStatus.app into ./build, signed with your Apple Development or Developer ID identity when there is one.
# The Oura client ID and token URL come from oura.env. The client secret stays on the site's Worker.
set -eu
cd "$(dirname "$0")"

. ./oura.env

# UNIVERSAL=1 builds for Apple silicon and Intel (release.sh sets it).
set -- -c release
if [ "${UNIVERSAL:-0}" = 1 ]; then set -- "$@" --arch arm64 --arch x86_64; fi
swift build "$@"
bin=$(swift build "$@" --show-bin-path)
app=build/RingStatus.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/RingStatus" "$app/Contents/MacOS/RingStatus"
if [ -f Art/AppIcon.icns ]; then cp Art/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"; fi

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Ring Status</string>
  <key>CFBundleIdentifier</key><string>app.ringstatus</string>
  <key>CFBundleExecutable</key><string>RingStatus</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>OuraClientID</key><string>$OURA_CLIENT_ID</string>
  <key>OuraTokenURL</key><string>$OURA_TOKEN_URL</string>
</dict>
</plist>
PLIST

# A stable identity keeps the keychain's "Always Allow" across rebuilds; ad-hoc signing changes every build.
identities=$(security find-identity -v -p codesigning)
identity="${SIGN_IDENTITY:-$(printf '%s\n' "$identities" | awk -F'"' '/Developer ID Application/ { print $2; exit }')}"
identity="${identity:-$(printf '%s\n' "$identities" | awk -F'"' '/Apple Development/ { print $2; exit }')}"
if [ -n "$identity" ]; then
  codesign --force --options runtime --timestamp --sign "$identity" "$app"
else
  codesign --force --sign - "$app"
fi
echo "$PWD/$app"
