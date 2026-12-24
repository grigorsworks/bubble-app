#!/bin/bash
# Compiles the app's own source with the tests in place of its start. Never touches the app or its data.
#   Tests/brain/build.sh <work folder>
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; WORK="$1"
mkdir -p "$WORK/pkg/Sources/Bubble" "$WORK/home"; cd "$WORK/pkg"
cp "$ROOT/Package.swift" .
find Sources/Bubble -type l -delete
for f in "$ROOT"/Sources/Bubble/*.swift "$ROOT"/Tests/brain/*.swift; do
  n="$(basename "$f")"; [ "$f" = "$ROOT/Sources/Bubble/main.swift" ] || ln -sf "$f" "Sources/Bubble/$n"
done
sed '/^\/\/ The helper that Cloud AIs start/,$d' "$ROOT/Sources/Bubble/main.swift" > Sources/Bubble/AppStart.swift
swift build 2>&1 | grep -E 'error:|Compiling|Build' | tail -20
