#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/Brands
cp Resources/Brands/* .build/Brands/
cp Resources/Codes.png .build/Codes.png
files=()
for file in Sources/Codes/*.swift; do
    if [[ "$file" != */main.swift ]]; then files+=("$file"); fi
done
if [[ "${1:-}" == "--benchmark" ]]; then
    swiftc -swift-version 5 -O -whole-module-optimization "${files[@]}" Tests/*.swift -o .build/Bench
    .build/Bench "$@"
else
    # Parse this small suite once, keeping debug checks for the UI fixtures.
    swiftc -swift-version 5 -whole-module-optimization -Onone "${files[@]}" Tests/*.swift -o .build/Tests
    .build/Tests "$@"
fi
