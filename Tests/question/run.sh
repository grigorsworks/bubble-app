#!/bin/bash
# Is a waiting question always shown, once, with its buttons in reach? And what counts as a yes for paying?
# Draws into memory: no window, no app, no sound.   Tests/question/run.sh <work folder>
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; W="$1"; mkdir -p "$W/pics"
nice -n 15 "$HERE/../look/build.sh" "$W" "$HERE" | grep -E "error|omplete"
CFFIXED_USER_HOME="$W/home" nice -n 15 "$W/pkg/.build/debug/Bubble" "$W/pics" 2>/dev/null
