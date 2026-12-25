#!/usr/bin/env bash
# A measurement: Bubble on Wayland, under GNOME Shell without a screen. Run inside dbus-run-session,
# only on GitHub's computer. Where GNOME Shell does not start, the summary says "not tested".
set -u
built="$1" proof="$2"
mkdir -p "$proof"

not_tested() {
  { echo "### Wayland: not tested"; echo; echo "$1"; echo; echo '~~~text'; tail -n 30 "$proof/shell.log" 2>/dev/null; echo '~~~'; } | tee "$proof/results.md" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
  exit 0
}

command -v gnome-shell >/dev/null || not_tested "GNOME Shell could not be installed."
export XDG_RUNTIME_DIR="$(mktemp -d)" XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=GNOME
chmod 700 "$XDG_RUNTIME_DIR"
unset DISPLAY XAUTHORITY
gnome-shell --headless --wayland --virtual-monitor 1280x900 --wayland-display=wayland-ci > "$proof/shell.log" 2>&1 &
for _ in $(seq 60); do [ -S "$XDG_RUNTIME_DIR/wayland-ci" ] && break; sleep 1; done
[ -S "$XDG_RUNTIME_DIR/wayland-ci" ] || not_tested "$(gnome-shell --version) did not start a headless session."
export WAYLAND_DISPLAY=wayland-ci

# Bubble draws through XWayland, which GNOME starts for this.
for _ in $(seq 30); do ls /tmp/.X11-unix/X* >/dev/null 2>&1 && break; sleep 1; done
socket="$(ls -t /tmp/.X11-unix/X* 2>/dev/null | head -n 1)"
[ -n "$socket" ] || not_tested "$(gnome-shell --version) started, but without XWayland, which Bubble needs."
export DISPLAY=":${socket##*X}"
auth="$(ls "$XDG_RUNTIME_DIR"/.mutter-Xwaylandauth.* 2>/dev/null | head -n 1)"
[ -n "$auth" ] && export XAUTHORITY="$auth"

/usr/libexec/at-spi-bus-launcher --launch-immediately > "$proof/atspi.log" 2>&1 &
gsettings set org.gnome.desktop.interface toolkit-accessibility true
sleep 5
export BUBBLE_WAYLAND="$(gnome-shell --version), headless"
node ci/drive.mjs "$built" "$proof"
