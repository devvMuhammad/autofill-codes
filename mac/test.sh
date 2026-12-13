#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/Brands
cp Resources/Brands/* .build/Brands/
files=()
for file in Sources/Codes/*.swift; do
    if [[ "$file" != */main.swift ]]; then files+=("$file"); fi
done
swiftc -swift-version 5 "${files[@]}" Tests/main.swift -o .build/Tests
.build/Tests "$@"
