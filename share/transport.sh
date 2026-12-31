#!/usr/bin/env bash
# Pin both the release and the archive hashes. Nothing is downloaded at app runtime.
set -euo pipefail
cd "$(dirname "$0")"
version=v0.40.3
cache=.build/transport/$version
mkdir -p "$cache"
work=$(mktemp -d "$cache/fetch.XXXXXX")
trap 'rm -rf "$work"' EXIT
for target in "$@"; do
    case "$target" in
        darwin-aarch64) hash=1f2e25c129045db17c6ce9b8a94f3466a2f75028b170c2dbac9ba81ea91c98b4 ;;
        darwin-x86_64) hash=28ad72dcc513b96f7d020f4054777d3b1ee6e07051047afa4eba72a2f74e2aaf ;;
        linux-aarch64) hash=15d9a084538dddc92149716ea1f12af1b3911de2c312609b8eea2a732310f2ba ;;
        linux-x86_64) hash=c6677ab6fc621daa2e6f72a5c35673719455673a06e2c9fe6501c66dfdb5d445 ;;
        *) echo "Unsupported transport architecture" >&2; exit 1 ;;
    esac
    archive="$cache/$target.tar.gz"
    if [[ ! -s "$archive" ]]; then
        url="https://github.com/n0-computer/dumbpipe/releases/download/$version/dumbpipe-$version-$target.tar.gz"
        curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --max-time 120 "$url" -o "$work/archive"
        echo "$hash  $work/archive" | shasum -a 256 -c - >/dev/null
        mv "$work/archive" "$archive"
    fi
    echo "$hash  $archive" | shasum -a 256 -c - >/dev/null
    tar -xOzf "$archive" ./dumbpipe > "$work/$target"
    chmod 755 "$work/$target"
    mv "$work/$target" "$cache/$target"
done
