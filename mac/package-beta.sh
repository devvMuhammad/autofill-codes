#!/usr/bin/env bash
# Package the same way before and after notarization. Finder should extract
# exactly one application, with the guide and acknowledgements inside it.
set -euo pipefail
if [[ $# != 3 || ${1##*/} != Codes.app ]]; then
    echo "Usage: $0 /path/to/Codes.app /path/to/CodesShare.apk output-folder" >&2
    exit 1
fi
root=$(cd "$(dirname "$0")" && pwd)
app=$1
phone=$2
dest=$3
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
phone_version=$(xmllint --xpath 'string(/*/@*[local-name()="versionName"])' "$root/../share/AndroidManifest.xml")
for number in "$version" "$phone_version"; do
    [[ "$number" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid build version." >&2; exit 1; }
done
mkdir -p "$dest"
work=$(mktemp -d "$dest/package.XXXXXX")
trap 'rm -rf "$work"' EXIT
mac_file="Codes-$version-macOS.zip"
phone_file="CodesShare-$phone_version.apk"
download=$(/usr/libexec/PlistBuddy -c 'Print :CodesShareDownload' "$app/Contents/Info.plist")
if [[ "$download" != "https://github.com/devvMuhammad/autofill-codes/releases/download/${RELEASE_TAG:-v$version-beta.1}/$phone_file" ]]; then
    echo "The download QR does not point to this release's APK." >&2
    exit 1
fi
tools="${ANDROID_HOME:-$HOME/Library/Android/sdk}/build-tools/${BUILD_TOOLS:-37.0.0}"
"$tools/apksigner" verify "$phone"
package=$("$tools/aapt2" dump badging "$phone" | sed -n '/^package: /p')
if [[ "$package" != "package: name='app.codes.share' "*"versionName='$phone_version'"* ]]; then
    echo "Choose the signed Codes Share $phone_version APK." >&2
    exit 1
fi
ditto -c -k --norsrc --keepParent "$app" "$work/$mac_file"
ditto -x -k "$work/$mac_file" "$work/verify"
[[ $(ls -A "$work/verify") == Codes.app ]]
copy="$work/verify/Codes.app"
codesign --verify --strict --deep --all-architectures "$copy"
xcrun lipo "$copy/Contents/MacOS/Codes" -verify_arch arm64 x86_64
[[ -s "$copy/Contents/Resources/Codes.icns" && -s "$copy/Contents/Resources/Quick Start.txt" ]]
[[ ! -e "$copy/Contents/MacOS/adb" && ! -e "$copy/Contents/Resources/CodesShare.apk" ]]
cp "$phone" "$work/$phone_file"
(cd "$work"; shasum -a 256 "$mac_file" "$phone_file" > SHA256SUMS.txt)
mv "$work/$mac_file" "$work/$phone_file" "$work/SHA256SUMS.txt" "$dest/"
echo "Built $dest/$mac_file and $dest/$phone_file"
