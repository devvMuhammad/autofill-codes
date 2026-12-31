#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
sdk="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
tools="$sdk/build-tools/${BUILD_TOOLS:-37.0.0}"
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
mkdir "$work/classes" "$work/generated"
./transport.sh linux-aarch64 linux-x86_64
./libraries.sh
libs=(.build/jars/{core-3.6.0,okhttp,okio-jvm-3.18.1,kotlin-stdlib-2.1.21}.jar)
classpath=$(IFS=:; echo "${libs[*]}")
mkdir -p "$work/lib/arm64-v8a" "$work/lib/x86_64" "$work/assets"
cp .build/transport/v0.40.3/linux-aarch64 "$work/lib/arm64-v8a/libcodes_transport.so"
cp .build/transport/v0.40.3/linux-x86_64 "$work/lib/x86_64/libcodes_transport.so"
cp ../LICENSE.dumbpipe NOTICE "$work/assets/"
cp ../LICENSE.bridge "$work/assets/LICENSE.apache"
unzip -p .build/jars/okhttp-android-5.5.1.aar assets/PublicSuffixDatabase.list > "$work/assets/PublicSuffixDatabase.list"
"$tools/aapt2" compile --dir res -o "$work/res.zip"
"$tools/aapt2" link -I "$api" --manifest AndroidManifest.xml --java "$work/generated" -o "$work/base.apk" "$work/res.zip"
javac --release 11 -cp "$api:$classpath" -d "$work/classes" "$work/generated/app/codes/share/R.java" ./*.java
javac --release 11 -cp "$work/classes:$classpath" -d "$work/tests" tests/*.java
java -cp "$work/classes:$work/tests" app.codes.share.CodeTextTest
java -cp "$work/classes:$work/tests:$classpath" app.codes.share.PairQrTest
"$tools/d8" --min-api 31 --lib "$api" --output "$work" "$work"/classes/app/codes/share/*.class "${libs[@]}"
(cd "$work"; zip -q base.apk classes.dex lib/*/*.so assets/*)
"$tools/zipalign" 4 "$work/base.apk" "$work/ready.apk"
"$tools/apksigner" sign --ks "$keys/share.p12" --ks-pass "file:$keys/pass" --out "$out/CodesShare.apk" "$work/ready.apk"
"$tools/apksigner" verify "$out/CodesShare.apk"
