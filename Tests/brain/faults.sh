#!/bin/bash
# The line to Claude, broken in every way we know. Costs nothing.   Tests/brain/faults.sh <work folder>
export FAKE_CLAUDE="$(cd "$(dirname "$0")" && pwd)/fake-claude.py"; bad=0; pids=()
for i in 0 1 2 3 4 5; do mkdir -p "$1/homef$i"; CFFIXED_USER_HOME="$1/homef$i" "$1/pkg/.build/debug/Bubble" faults $i 6 > "$1/f$i.txt" 2>&1 & pids+=($!); done
for p in "${pids[@]}"; do wait "$p" || bad=1; done
cat "$1"/f[0-5].txt; exit $bad
