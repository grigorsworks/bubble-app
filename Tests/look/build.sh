#!/bin/bash
# Compiles the app's own source with a test in place of its start. Never touches the app or its data.
#   Tests/look/build.sh <work folder> <folder with the test's main.swift>
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; WORK="$1"; TEST="$(cd "$2" && pwd)"
mkdir -p "$WORK/pkg/Sources/Bubble" "$WORK/home/Library/Application Support"; cd "$WORK/pkg"
cp "$ROOT/Package.swift" .
find Sources/Bubble -type l -delete
for f in "$ROOT"/Sources/Bubble/*.swift "$TEST"/*.swift; do
  [ "$f" = "$ROOT/Sources/Bubble/main.swift" ] || ln -sf "$f" "Sources/Bubble/$(basename "$f")"
done
sed '/^\/\/ The helper that Cloud AIs start/,$d;/^ToolBridge.runIfAsked()/,$d' "$ROOT/Sources/Bubble/main.swift" > Sources/Bubble/AppStart.swift
# The tests may read replies the way the chat does.
if [ "$(basename "$TEST")" = look ]; then rm -f Sources/Bubble/Transcript.swift; sed -E "s/^private (struct (Block|MarkdownParser)|enum Inline)/\1/" "$ROOT/Sources/Bubble/Transcript.swift" > Sources/Bubble/Transcript.swift; fi
swift build 2>&1 | grep -E 'error:|Build|Compiling' | tail -20
