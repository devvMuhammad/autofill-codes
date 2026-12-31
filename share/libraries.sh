#!/usr/bin/env bash
# The APK uses aapt2 and D8 directly. Keep the complete runtime classpath
# pinned and validate cached artifacts on every build, just like transport.sh.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/jars
cd .build/jars
work=$(mktemp -d fetch.XXXXXX)
trap 'rm -rf "$work"' EXIT
fetch() {
    local file="${1##*/}"
    if [[ ! -s "$file" ]]; then
        curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --max-time 120 \
            "https://repo.maven.apache.org/maven2/$1" -o "$work/$file"
        echo "$2  $work/$file" | shasum -a 256 -c - >/dev/null
        mv "$work/$file" "$file"
    fi
    echo "$2  $file" | shasum -a 256 -c - >/dev/null
}
fetch com/google/zxing/core/3.6.0/core-3.6.0.jar \
    79f35eddfe9d72b3a0c84324a712d6fd4c14263e34cff15cb2ab1f3fad6e5392
fetch com/squareup/okhttp3/okhttp-android/5.5.1/okhttp-android-5.5.1.aar \
    ce00fd7751cf7e4f28ba73a0287b3cc0c62b8b83f038e428592eeef189513ee1
fetch com/squareup/okio/okio-jvm/3.18.1/okio-jvm-3.18.1.jar \
    b97b640557a650d15411f2be29aef558c4e422a83653cb18ba494311dbed18be
fetch org/jetbrains/kotlin/kotlin-stdlib/2.1.21/kotlin-stdlib-2.1.21.jar \
    263bdc679e1f62012db7b091796279b6d71cf36f4797a98ff1ace05835f201c8
unzip -p okhttp-android-5.5.1.aar classes.jar > "$work/okhttp.jar"
mv "$work/okhttp.jar" okhttp.jar
