#!/usr/bin/env bash
# Build and install a locally signed release without touching app data.
set -euo pipefail
cd "$(dirname "$0")"
./make-app.sh
build/Codes.app/Contents/MacOS/Codes --install
/usr/bin/open "$HOME/Applications/Codes.app"
