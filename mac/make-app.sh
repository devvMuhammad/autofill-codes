#!/usr/bin/env bash
# Adapted from Bridge’s mac/make-app.sh. See NOTICE and LICENSE.bridge.
set -euo pipefail
cd "$(dirname "$0")"
VERSION="${VERSION:-0.9.0}"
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
cp -R Resources/Brands "$APP/Contents/Resources/"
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
    mac_folder="Codes-$VERSION-macOS"
    phone_version=$(xmllint --xpath 'string(/*/@*[local-name()="versionName"])' ../share/AndroidManifest.xml)
    [[ "$phone_version" =~ ^[0-9]+(\.[0-9]+)+$ ]] || { echo "Invalid Android version" >&2; exit 1; }
    phone_file="CodesShare-$phone_version.apk"
    package="$staging/$mac_folder"
    mkdir -p "$package/Acknowledgements"
    mv "$APP" "$package/Codes.app"
    cp ../docs/beta.txt "$package/START HERE.txt"
    cp ../NOTICE ../LICENSE.bridge ../LICENSE.dumbpipe Resources/Brands/SOURCES.txt "$package/Acknowledgements/"
    cp ../share/NOTICE "$package/Acknowledgements/Android.txt"
    # Keep the Mac download independent of the optional Android companion.
    ditto -c -k --norsrc --keepParent "$package" "$staging/Mac.zip"
    ditto -x -k "$staging/Mac.zip" "$staging/verify"
    codesign --verify --strict --deep --all-architectures "$staging/verify/$mac_folder/Codes.app"
    cp ../share/.build/CodesShare.apk "$staging/$phone_file"

    folder="Codes-$VERSION-Beta"
    mv "$package" "$staging/$folder"
    package="$staging/$folder"
    mkdir "$package/Android"
    cp "$staging/$phone_file" "$package/Android/CodesShare.apk"
    archive="build/$folder.zip"
    ditto -c -k --norsrc --keepParent "$package" "$staging/Beta.zip"
    ditto -x -k "$staging/Beta.zip" "$staging/verify"
    codesign --verify --strict --deep --all-architectures "$staging/verify/$folder/Codes.app"
    cmp ../share/.build/CodesShare.apk "$staging/verify/$folder/Android/CodesShare.apk"
    mv "$staging/Beta.zip" "$archive"
    mv "$staging/Mac.zip" "build/$mac_folder.zip"
    mv "$staging/$phone_file" "build/$phone_file"
    (cd build && shasum -a 256 "$folder.zip" > "$folder.zip.sha256")
    echo "Built build/$mac_folder.zip, build/$phone_file and $archive"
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
