#!/bin/bash
# Runs the fixed requests, three at a time, on the user's own Claude plan. MODEL, SET=hard and ONLY=id,id are optional.
#   Tests/brain/run.sh <work folder> <name of the result>
set -uo pipefail
WORK="$1"; OUT="$WORK/$2.jsonl"; pids=()
for i in 0 1 2; do
  mkdir -p "$WORK/home-$2-$i"
  CFFIXED_USER_HOME="$WORK/home-$2-$i" "$WORK/pkg/.build/debug/Bubble" ${SET:-bench} $i 3 > "$OUT.$i" 2> "$OUT.$i.err" & pids+=($!)
done
wait "${pids[@]}"; cat "$OUT".[012] > "$OUT"; rm -f "$OUT".[012]
python3 "$(dirname "$0")/report.py" "$OUT"
