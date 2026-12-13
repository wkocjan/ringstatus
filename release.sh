#!/bin/sh
# Builds a universal RingStatus.app, signs it with the team's cloud-managed Developer ID certificate,
# notarizes it, packs build/RingStatus-<version>.dmg and writes build/appcast.xml for Sparkle.
# Needs Xcode signed in (Settings > Accounts) with an Apple ID that can use the team's
# cloud-managed Developer ID certificate. No local certificate or notary password is needed.
set -eu
cd "$(dirname "$0")"

command -v create-dmg >/dev/null || { echo "Needs create-dmg: brew install create-dmg" >&2; exit 1; }
team="${TEAM_ID:-G9DJH2XUMK}"
UNIVERSAL=1 SIGN_IDENTITY=- ./build.sh >/dev/null
app=build/RingStatus.app
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$app/Contents/Info.plist"; }
version=$(plist CFBundleShortVersionString)
plist SUPublicEDKey >/dev/null 2>&1 || { echo "Set SPARKLE_PUBLIC_KEY in oura.env: without it the app cannot update itself." >&2; exit 1; }

# xcodebuild only distributes archives, so wrap the built app in one.
archive=build/RingStatus.xcarchive
rm -rf "$archive" build/export build/notarized
mkdir -p "$archive/Products/Applications"
ditto "$app" "$archive/Products/Applications/RingStatus.app"
cat > "$archive/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>ApplicationProperties</key>
  <dict>
    <key>ApplicationPath</key><string>Applications/RingStatus.app</string>
    <key>Architectures</key><array><string>arm64</string><string>x86_64</string></array>
    <key>CFBundleIdentifier</key><string>$(plist CFBundleIdentifier)</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$(plist CFBundleVersion)</string>
    <key>SigningIdentity</key><string>Apple Development</string>
    <key>Team</key><string>$team</string>
  </dict>
  <key>ArchiveVersion</key><integer>2</integer>
  <key>CreationDate</key><date>$(date -u +%Y-%m-%dT%H:%M:%SZ)</date>
  <key>Name</key><string>RingStatus</string>
  <key>SchemeName</key><string>RingStatus</string>
</dict>
</plist>
PLIST
cat > build/ExportOptions.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>$team</string>
  <key>destination</key><string>upload</string>
</dict>
</plist>
PLIST

echo "Signing and uploading for notarization..."
xcodebuild -exportArchive -archivePath "$archive" -exportPath build/export \
  -exportOptionsPlist build/ExportOptions.plist -allowProvisioningUpdates -quiet

echo "Waiting for Apple's notary service..."
# Xcode answers "is processing and not ready" while Apple works; anything else is a real failure.
tries=0
until out=$(xcodebuild -exportNotarizedApp -archivePath "$archive" -exportPath build/notarized 2>&1); do
  if ! printf '%s\n' "$out" | grep -q "not ready for distribution"; then
    echo "Notarization failed:" >&2
    printf '%s\n' "$out" | grep -iE "error|reject|invalid" >&2 || printf '%s\n' "$out" | tail -20 >&2
    exit 1
  fi
  tries=$((tries + 1))
  if [ "$tries" -ge 60 ]; then
    echo "Notarization did not finish in 20 minutes. Try release.sh again." >&2
    exit 1
  fi
  sleep 20
done
notarized=build/notarized/RingStatus.app
spctl --assess --type exec "$notarized"
xcrun stapler validate -q "$notarized"

art=build/art
rm -rf "$art"; mkdir -p "$art"
swift scripts/make-dmg-art.swift "$art"
iconutil -c icns "$art/Volume.iconset" -o "$art/Volume.icns"
iconutil -c icns "$art/DmgFile.iconset" -o "$art/DmgFile.icns"
tiffutil -cathidpicheck "$art/dmg-background.png" "$art/dmg-background@2x.png" -out "$art/dmg-background.tiff" 2>/dev/null

dmg="build/RingStatus-$version.dmg"
staging=build/dmg
# Built next to the old DMG and moved over it only once it's complete.
building=build/RingStatus-building.dmg
rm -rf "$building" "$staging"; mkdir -p "$staging"
ditto "$notarized" "$staging/RingStatus.app"
create-dmg --volname "Ring Status" --volicon "$art/Volume.icns" --background "$art/dmg-background.tiff" \
  --window-size 640 420 --icon-size 128 --icon RingStatus.app 170 190 --app-drop-link 470 190 \
  --hide-extension RingStatus.app --no-internet-enable "$building" "$staging" >/dev/null
rm -rf "$staging"
hdiutil verify -quiet "$building"
mv -f "$building" "$dmg"
# The file icon is an extended attribute: Finder and AirDrop keep it, most browsers and chat apps drop it.
swift -e 'import AppKit; _ = NSWorkspace.shared.setIcon(NSImage(contentsOfFile: CommandLine.arguments[1]), forFile: CommandLine.arguments[2], options: [])' "$art/DmgFile.icns" "$dmg"

# Sparkle signs with the EdDSA private key from the login keychain (made once with generate_keys).
signature=$(.build/artifacts/sparkle/Sparkle/bin/sign_update "$dmg")
cat > build/appcast.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Ring Status</title>
    <item>
      <title>$version</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$(plist CFBundleVersion)</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <enclosure url="https://github.com/wkocjan/ringstatus/releases/download/v$version/RingStatus.dmg" type="application/octet-stream" $signature/>
    </item>
  </channel>
</rss>
XML
echo "$PWD/$dmg"
echo "$PWD/build/appcast.xml"
