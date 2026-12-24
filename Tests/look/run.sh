#!/bin/bash
# Draws the screens, four at a time, each with data of its own. Pictures land in <work folder>/pics.
#   Tests/look/run.sh <work folder> [name of a scene ...]
set -uo pipefail
W="$1"; shift; mkdir -p "$W/pics"
all=("$@"); [ $# -gt 0 ] || all=(chat working empty connected nasty small huge very-long many tables settings questions draft big-table pill break)
printf '%s\n' "${all[@]}" | xargs -P 4 -I{} sh -c 'mkdir -p "$1/homes/{}/Library/Application Support"; CFFIXED_USER_HOME="$1/homes/{}" "$1/pkg/.build/debug/Bubble" "$1/pics" "{}" 2>/dev/null || echo "FAILED RUN {}"' _ "$W" | sort -u | grep -v "ALL GOOD"
