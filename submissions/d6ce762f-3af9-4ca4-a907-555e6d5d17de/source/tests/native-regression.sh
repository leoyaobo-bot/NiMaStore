#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash tests/native-only.sh
node --test tests/*.test.cjs
scratch=$(mktemp -d)
trap 'rm -f "$scratch/check"; rmdir "$scratch"' EXIT
sources=()
for f in Sources/*.swift; do
    if [[ "$f" != Sources/main.swift ]]; then sources+=("$f"); fi
done
for f in tests/*Check.swift; do
    echo "$f"
    xcrun swiftc -swift-version 5 -enable-bare-slash-regex "${sources[@]}" "$f" -o "$scratch/check"
    "$scratch/check"
done
