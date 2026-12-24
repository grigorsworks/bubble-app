#!/bin/bash
# Compiles and runs the hearing tests, each in a process and with data of its own, six at a time.
#   Tests/voice/run.sh <work folder> [number of one test]
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; W="$1"; mkdir -p "$W/sounds"
"$HERE/../look/build.sh" "$W" "$HERE" | grep -E "error|Complete|complete" 
n=$(grep -c '^    Case(name' "$HERE/main.swift")
(if [ $# -gt 1 ]; then echo "$2"; else seq 0 $((n-1)); fi) | xargs -P 6 -I{} sh -c 'mkdir -p "$1/homes/{}/Library/Application Support"; CFFIXED_USER_HOME="$1/homes/{}" "$1/pkg/.build/debug/Bubble" "$1/sounds" {} '"$n"' 2>"$1/err{}.txt" || true' _ "$W"
