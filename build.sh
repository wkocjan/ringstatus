#!/bin/sh
# Builds RingStatus.app into ./build, signed with your Apple Development or Developer ID identity when there is one.
# The Oura client ID and token URL come from oura.env. The client secret stays on the site's Worker.
set -eu
cd "$(dirname "$0")"

. ./oura.env
version=0.1.1

# UNIVERSAL=1 builds for Apple silicon and Intel (release.sh sets it).
set -- -c release
if [ "${UNIVERSAL:-0}" = 1 ]; then set -- "$@" --arch arm64 --arch x86_64; fi
swift build "$@"
bin=$(swift build "$@" --show-bin-path)
app=build/RingStatus.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
cp "$bin/RingStatus" "$app/Contents/MacOS/RingStatus"
ditto "$bin/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
# The XPC services are only for sandboxed apps.
rm -rf "$app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices" "$app/Contents/Frameworks/Sparkle.framework/XPCServices"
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
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>OuraClientID</key><string>$OURA_CLIENT_ID</string>
  <key>OuraTokenURL</key><string>$OURA_TOKEN_URL</string>
</dict>
</plist>
PLIST
info="$app/Contents/Info.plist"
if [ -n "${PING_URL:-}" ]; then plutil -insert RingStatusPingURL -string "$PING_URL" "$info"; fi
if [ -n "${UPDATE_FEED_URL:-}" ] && [ -n "${SPARKLE_PUBLIC_KEY:-}" ]; then
  plutil -insert SUFeedURL -string "$UPDATE_FEED_URL" "$info"
  plutil -insert SUPublicEDKey -string "$SPARKLE_PUBLIC_KEY" "$info"
  plutil -insert SUEnableAutomaticChecks -bool YES "$info"
  plutil -insert SUAutomaticallyUpdate -bool YES "$info"
fi

# A stable identity keeps the keychain's "Always Allow" across rebuilds; ad-hoc signing changes every build.
identities=$(security find-identity -v -p codesigning)
identity="${SIGN_IDENTITY:-$(printf '%s\n' "$identities" | awk -F'"' '/Developer ID Application/ { print $2; exit }')}"
identity="${identity:-$(printf '%s\n' "$identities" | awk -F'"' '/Apple Development/ { print $2; exit }')}"
# Nested code first, without --deep, as Sparkle's docs ask.
sparkle="$app/Contents/Frameworks/Sparkle.framework"
if [ -n "$identity" ]; then sign() { codesign --force --options runtime --timestamp --sign "$identity" "$@"; }
else sign() { codesign --force --sign - "$@"; }
fi
sign "$sparkle/Versions/B/Autoupdate"
sign "$sparkle/Versions/B/Updater.app"
sign "$sparkle"
sign "$app"
echo "$PWD/$app"
