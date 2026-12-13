#!/usr/bin/env bash
# Adapted from Bridge’s mac/make-app.sh. See NOTICE and LICENSE.bridge.
set -euo pipefail
cd "$(dirname "$0")"
VERSION="${VERSION:-0.3.0}"
# Never silently switch to an ad-hoc signature on a machine with saved accounts.
if [ -z "${SIGN_ID:-}" ]; then
    SIGN_ID=$(security find-identity -v -p codesigning | awk 'NR==1 && length($2)==40 {print $2}')
fi
if [ -z "$SIGN_ID" ]; then echo "Choose a signing identity with SIGN_ID." >&2; exit 1; fi
sign() {
    if [ -n "${SSH_CONNECTION:-}" ] && [ "$SIGN_ID" != "-" ] && sudo -n true 2>/dev/null; then
        sudo -n launchctl asuser "$(id -u)" sudo -n -u "$(id -un)" codesign "$@"
    else
        codesign "$@"
    fi
}
swift build -c release
mkdir -p build
staging=$(mktemp -d .build/stage.XXXXXX)
APP="$staging/Codes.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Codes "$APP/Contents/MacOS/Codes"
cp -R Resources/Brands "$APP/Contents/Resources/"
../share/build.sh
cp ../share/.build/CodesShare.apk "$APP/Contents/Resources/"
adb_path="${ADB_PATH:-$(command -v adb || true)}"
if [[ ! -x "$adb_path" ]]; then echo "Missing adb for Android setup"; exit 1; fi
cp -L "$adb_path" "$APP/Contents/MacOS/adb"
sign --force --sign "$SIGN_ID" "$APP/Contents/MacOS/adb"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Codes</string>
    <key>CFBundleDisplayName</key><string>Codes</string>
    <key>CFBundleIdentifier</key><string>com.codes.mac</string>
    <key>CFBundleExecutable</key><string>Codes</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSLocalNetworkUsageDescription</key>
<string>Codes receives only the digits you choose to share from a paired Android phone over Wi-Fi.</string>
<key>NSAppleEventsUsageDescription</key>
    <string>Codes asks your browser which site you're on, so it can pick that site's code.</string>
</dict>
</plist>
PLIST
sign --force --sign "$SIGN_ID" --identifier com.codes.mac "$APP"
codesign --verify --strict --deep "$APP"
for existing in "$HOME/Applications/Codes.app" build/Codes.app; do
    [ -d "$existing" ] || continue
    old=$(codesign -dr - "$existing" 2>&1 | grep '^designated')
    new=$(codesign -dr - "$APP" 2>&1 | grep '^designated')
    if [ "$old" != "$new" ]; then echo "Signature changed. Kept the previous build." >&2; exit 1; fi
done
if [ -d build/Codes.app ]; then
    mv build/Codes.app "$staging/Previous.bundle-backup"
fi
mv "$APP" build/Codes.app
echo "Built build/Codes.app"
