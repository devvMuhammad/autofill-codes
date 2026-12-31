#!/usr/bin/env bash
# Adapted from Bridge’s mac/make-app.sh. See NOTICE and LICENSE.bridge.
set -euo pipefail
cd "$(dirname "$0")"
VERSION="${VERSION:-0.10.0}"
release_tag="${RELEASE_TAG:-v$VERSION-beta.1}"
phone_version=$(xmllint --xpath 'string(/*/@*[local-name()="versionName"])' ../share/AndroidManifest.xml)
[[ "$release_tag" =~ ^v[0-9A-Za-z.-]+$ && "$phone_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
case "${1:-}" in
    --beta) beta=1 ;;
    "") beta=0 ;;
    *) echo "Usage: $0 [--beta]" >&2; exit 1 ;;
esac
if [[ ! "$VERSION" =~ ^[0-9]{1,8}\.[0-9]{1,8}\.[0-9]{1,8}$ ]]; then
    echo "Expected a three-part numeric version." >&2
    exit 1
fi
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
mkdir -p build .build
staging=$(mktemp -d .build/stage.XXXXXX)
APP="$staging/Codes.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if (( beta )); then
    # Compile a distribution copy for both architectures with no workstation
    # paths or developer USB tooling. The Android installer travels separately.
    for arch in arm64 x86_64; do
        xcrun swiftc -swift-version 5 -O -whole-module-optimization -module-name Codes \
            -target "$arch-apple-macos13.0" -file-prefix-map "$PWD"=. \
            Sources/Codes/*.swift -o "$staging/Codes-$arch"
    done
    xcrun lipo -create "$staging/Codes-arm64" "$staging/Codes-x86_64" -output "$APP/Contents/MacOS/Codes"
    xcrun lipo "$APP/Contents/MacOS/Codes" -verify_arch arm64 x86_64
else
    swift build -c release
    cp .build/release/Codes "$APP/Contents/MacOS/Codes"
fi
resources="$APP/Contents/Resources"
cp -R Resources/Brands "$resources/"
cp ../docs/beta.txt "$resources/Quick Start.txt"
mkdir "$resources/Acknowledgements"
cp ../NOTICE ../LICENSE.bridge "$resources/Acknowledgements/"
cp ../share/NOTICE "$resources/Acknowledgements/Android.txt"
icons="$staging/Codes.iconset"
mkdir "$icons"
for points in 16 32 128 256 512; do
    for scale in 1 2; do
        suffix=""
        if [[ $scale == 2 ]]; then suffix=@2x; fi
        size=$((points * scale))
        sips -z "$size" "$size" Resources/Codes.png --out "$icons/icon_${points}x${points}$suffix.png" >/dev/null
    done
done
iconutil -c icns "$icons" -o "$resources/Codes.icns"
../share/transport.sh darwin-aarch64 darwin-x86_64
transport=../share/.build/transport/v0.40.3
xcrun lipo -create "$transport/darwin-aarch64" "$transport/darwin-x86_64" -output "$APP/Contents/MacOS/CodesTransport"
chmod 755 "$APP/Contents/MacOS/CodesTransport"
sign --force --sign "$SIGN_ID" --identifier com.codes.mac.transport "$APP/Contents/MacOS/CodesTransport"
cp ../LICENSE.dumbpipe "$APP/Contents/Resources/"
../share/build.sh
if (( !beta )); then
    cp ../share/.build/CodesShare.apk "$APP/Contents/Resources/"
    adb_path="${ADB_PATH:-$(command -v adb || true)}"
    if [[ ! -x "$adb_path" ]]; then echo "Missing adb for Android setup"; exit 1; fi
    cp -L "$adb_path" "$APP/Contents/MacOS/adb"
    sign --force --sign "$SIGN_ID" "$APP/Contents/MacOS/adb"
fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Codes</string>
    <key>CFBundleDisplayName</key><string>Codes</string>
    <key>CFBundleIdentifier</key><string>com.codes.mac</string>
    <key>CFBundleExecutable</key><string>Codes</string>
    <key>CFBundleIconFile</key><string>Codes.icns</string>
    <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
    <key>CodesShareDownload</key>
    <string>https://github.com/devvMuhammad/autofill-codes/releases/download/$release_tag/CodesShare-$phone_version.apk</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>Codes receives encrypted requests from your paired Android phone over Bluetooth when Wi-Fi is unavailable.</string>
    <key>NSBonjourServices</key>
    <array><string>_codes-pair._tcp</string></array>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Codes connects to your paired Android phone over Wi-Fi to request selected verification codes.</string>
    <key>NSCameraUsageDescription</key>
    <string>Codes uses the camera only while you scan a QR code to add authenticator accounts.</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>Codes checks the current browser tab for a site match. If you enable Apple Mail, your shortcut also checks recent emails for codes and sign-in links.</string>
</dict>
</plist>
PLIST
sign --force --sign "$SIGN_ID" --identifier com.codes.mac "$APP"
codesign --verify --strict --deep --all-architectures "$APP"
if (( beta )); then
    ./package-beta.sh "$APP" ../share/.build/CodesShare.apk build
    exit 0
fi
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
# A private archive for the same Mac. Preserve signing data and resource forks.
archive="build/Codes-$VERSION-macOS-$(uname -m).zip"
ditto -c -k --sequesterRsrc --keepParent build/Codes.app "$staging/Codes.zip"
mv "$staging/Codes.zip" "$archive"
echo "Built build/Codes.app and $archive"
