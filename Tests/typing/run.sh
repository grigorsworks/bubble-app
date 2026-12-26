#!/bin/bash
# Bubble waits for someone who is typing to it. No app, no window.   Tests/typing/run.sh <work folder>
# Also looks whether every place that brings an app forward or hands over the keyboard asks first.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; mkdir -p "$1"
nice -n 15 swiftc -swift-version 6 -o "$1/typing" "$ROOT/Sources/Bubble/Typing.swift" "$ROOT/Tests/typing/main.swift" && nice -n 15 "$1/typing"
cd "$ROOT/Sources/Bubble"; bad=0
for line in $(grep -nE '\.activate\(\)|activateFileViewerSelecting|activates = |Opening\.forward\(|w\.orderOut\(nil\)' MacHands.swift Direct*.swift | cut -d: -f1,2); do
  f=${line%%:*}; n=${line##*:}; from=$((n > 16 ? n - 16 : 1))
  sed -n "${from},${n}p" "$f" | grep -q 'Typing\.shared' || { echo "FAIL $f:$n doesn't ask Typing first"; bad=1; }
done
# The closer look takes up to half a second, so it has to come before the keyboard is handed over. A game program has none.
for n in $(grep -n 'try handOver(to: app)' MacHands.swift | cut -d: -f1); do
  start=$(awk -v n="$n" 'NR <= n && /^    (nonisolated )?private func / { s = NR } END { print s }' MacHands.swift)
  part="$(sed -n "${start},${n}p" MacHands.swift)"
  grep -qE 'private func play\(|await closer\(|nameless\.follow\(' <<< "$part" || { echo "FAIL MacHands.swift:$n hands the keyboard over before the closer look"; bad=1; }
done
[ $bad = 0 ] && echo "every place asks first and looks first"; exit $bad
