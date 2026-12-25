#!/bin/zsh
# Builds dist/OpenSky.app. Set SIGN_IDENTITY to a certificate name to keep permissions across updates.
set -euo pipefail
cd "${0:A:h}/.."
version=$(sed -n 's/.*version = "\(.*\)".*/\1/p' Sources/OpenSkyCore/*.swift | head -1)
swift build -c release --product OpenSky
app=dist/OpenSky.app
mkdir -p dist; [[ -e $app ]] && mv "$app" "$(mktemp -d)/"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/OpenSky "$app/Contents/MacOS/OpenSky"
strip -x "$app/Contents/MacOS/OpenSky" 2>/dev/null || true
icons=$(mktemp -d)/OpenSky.iconset
"$app/Contents/MacOS/OpenSky" --icon "$icons"
iconutil -c icns "$icons" -o "$app/Contents/Resources/OpenSky.icns"
cp LICENSE "$app/Contents/Resources/LICENSE"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.opensky.assistant</string>
<key>CFBundleName</key><string>OpenSky</string>
<key>CFBundleDisplayName</key><string>OpenSky</string>
<key>CFBundleExecutable</key><string>OpenSky</string>
<key>CFBundleIconFile</key><string>OpenSky</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$(git rev-list --count HEAD 2>/dev/null || echo 1)</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>de</string></array>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
<key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSHumanReadableCopyright</key><string>GNU AGPL 3.0 or later</string>
<key>NSMicrophoneUsageDescription</key><string>OpenSky listens for its wake word and your requests. Speech is recognised on this Mac. / OpenSky hört auf seinen Rufnamen und deine Aufträge. Die Sprache wird auf diesem Mac erkannt.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Speech is recognised on this Mac. / Die Sprache wird auf diesem Mac erkannt.</string>
<key>NSCalendarsFullAccessUsageDescription</key><string>So OpenSky can read and add events when you ask. / Damit OpenSky auf deinen Wunsch Termine lesen und eintragen kann.</string>
<key>NSRemindersFullAccessUsageDescription</key><string>So OpenSky can read and add reminders when you ask. / Damit OpenSky auf deinen Wunsch Erinnerungen lesen und eintragen kann.</string>
<key>NSDocumentsFolderUsageDescription</key><string>To open pictures you ask about, and for connected services stored there. / Um Bilder zu öffnen, nach denen du fragst, und für verbundene Dienste, die dort liegen.</string>
<key>NSDownloadsFolderUsageDescription</key><string>To open pictures you ask about, and for connected services stored there. / Um Bilder zu öffnen, nach denen du fragst, und für verbundene Dienste, die dort liegen.</string>
<key>NSDesktopFolderUsageDescription</key><string>To save screenshots, open pictures you ask about, and for connected services stored there. / Um Bildschirmfotos zu speichern, Bilder zu öffnen, nach denen du fragst, und für verbundene Dienste, die dort liegen.</string>
<key>NSBluetoothAlwaysUsageDescription</key><string>So OpenSky can switch Bluetooth and connect your headphones when you ask. / Damit OpenSky auf deinen Wunsch Bluetooth schalten und deine Kopfhörer verbinden kann.</string>
<key>NSLocalNetworkUsageDescription</key><string>To reach Home Assistant and other services in your network. / Um Home Assistant und andere Dienste in deinem Netz zu erreichen.</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
# A fixed identity keeps permissions across builds. Only one from Apple also keeps access to the keychain,
# which otherwise asks once per build. The self-signed one from scripts/identity.sh is the second choice.
own="$(security find-identity -v -p codesigning | awk '/"Apple Development: / { print $2; exit }')"
[[ -n $own ]] || own="$(security find-identity -p codesigning | awk '/"OpenSky Local Signing"/ { print $2; exit }')"
codesign --force --options runtime --entitlements scripts/OpenSky.entitlements --sign "${SIGN_IDENTITY:-${own:--}}" "$app"
codesign --verify --strict "$app"
echo "$app $version"
