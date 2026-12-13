#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
sdk="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
tools="$sdk/build-tools/${BUILD_TOOLS:-35.0.1}"
api="$sdk/platforms/android-35/android.jar"
umask 077
out=.build
mkdir -p "$out"
work=$(mktemp -d "$out/build.XXXXXX")
trap 'rm -rf "$work"' EXIT
# This private developer key stays on the build Mac across updates.
keys="${CODES_SHARE_KEYS:-$HOME/.codes-share-signing}"
if [[ ! -e "$keys" ]]; then
    mkdir "$keys"
    openssl rand -hex 32 > "$keys/pass"
    keytool -genkeypair -keystore "$keys/share.p12" -storepass:file "$keys/pass" -alias codes-share \
        -keyalg RSA -keysize 3072 -validity 10000 -dname "CN=Codes Share"
fi
mkdir "$work/classes"
javac --release 11 -cp "$api" -d "$work/classes" ShareActivity.java
"$tools/d8" --min-api 31 --lib "$api" --output "$work" "$work"/classes/app/codes/share/*.class
"$tools/aapt2" compile --dir res -o "$work/res.zip"
"$tools/aapt2" link -I "$api" --manifest AndroidManifest.xml -o "$work/base.apk" "$work/res.zip"
(cd "$work"; zip -q base.apk classes.dex)
"$tools/zipalign" 4 "$work/base.apk" "$work/ready.apk"
"$tools/apksigner" sign --ks "$keys/share.p12" --ks-pass "file:$keys/pass" --out "$out/CodesShare.apk" "$work/ready.apk"
"$tools/apksigner" verify "$out/CodesShare.apk"
