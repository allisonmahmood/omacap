#!/usr/bin/env bash
# A hidden nested Hyprland for testing Turin's overlays without touching your session.
#
#   scripts/nested-hyprland.sh start STATE_DIR   # prints the env to export
#   scripts/nested-hyprland.sh stop STATE_DIR
#
# The nested compositor opens as a window on a hidden special workspace of the running
# Hyprland and keeps rendering there (render_unfocused). Point clients at it with the
# printed WAYLAND_DISPLAY and HYPRLAND_INSTANCE_SIGNATURE; `grim` captures it.
set -euo pipefail
command=${1:?start or stop}
state=$(realpath -m -- "${2:?state directory}")
mkdir -p "$state"
# Identify the child by its private config and display, never by the first
# new socket. A second compositor can appear or disappear during a test.
is_child() {
  local lock=$XDG_RUNTIME_DIR/hypr/$1/hyprland.lock
  [[ $1 =~ ^[[:alnum:]]+_[0-9]+_[0-9]+$ && $1 != "${HYPRLAND_INSTANCE_SIGNATURE:-}" &&
     $2 =~ ^wayland-[0-9]+$ && $2 != "${WAYLAND_DISPLAY:-}" && -f $lock ]] || return 1
  pid=$(head -1 "$lock") || return 1
  [[ $pid =~ ^[1-9][0-9]*$ && $(sed -n '2p' "$lock") == "$2" ]] &&
    grep -zFxq -- "$state/hyprland.lua" "/proc/$pid/cmdline" &&
    grep -zFxq HYPRLAND_NO_SD_NOTIFY=1 "/proc/$pid/environ" &&
    ! grep -zq '^NOTIFY_SOCKET=' "/proc/$pid/environ"
}
case $command in
start)
  # The path goes through both Lua and the compositor's shell.
  [[ $state =~ ^/[[:alnum:]_./-]+$ && ! -e $state/env ]] || { echo "Use a fresh state path without shell metacharacters" >&2; exit 1; }
  cat >"$state/hyprland.lua" <<'CONF'
hl.monitor({ output = "", mode = "1600x1000", position = "auto", scale = 1 })
hl.config({
    misc = { disable_hyprland_logo = true, disable_splash_rendering = true },
    animations = { enabled = false },
})
CONF
  # This command runs inside the host compositor's service. With NotifyAccess=all,
  # a child's STOPPING=1 on the inherited socket ends the user's graphical session.
  launch="env -u HYPRLAND_INSTANCE_SIGNATURE -u NOTIFY_SOCKET HYPRLAND_NO_SD_NOTIFY=1 HYPRLAND_NO_SD_VARS=1 HYPRLAND_NO_SD_TARGET=1"
  hyprctl dispatch "hl.dsp.exec_cmd(\"$launch Hyprland --config $state/hyprland.lua > $state/hyprland.log 2>&1\", { workspace = \"special:turintest silent\", float = true, size = \"1600 1000\", render_unfocused = true })" >/dev/null
  for _ in $(seq 100); do
    for dir in "$XDG_RUNTIME_DIR"/hypr/*; do
      [[ -S $dir/.socket.sock && -f $dir/hyprland.lock ]] || continue
      display=$(sed -n '2p' "$dir/hyprland.lock") || continue
      instance=${dir##*/}
      if is_child "$instance" "$display"; then
        printf 'WAYLAND_DISPLAY=%s\nHYPRLAND_INSTANCE_SIGNATURE=%s\n' "$display" "$instance" | tee "$state/env"
        exit 0
      fi
    done
    sleep 0.1
  done
  echo "Could not identify an isolated test compositor; see $state/hyprland.log" >&2
  exit 1
  ;;
stop)
  [[ -f $state/env ]] || exit 0
  instance=$(sed -n 's/^HYPRLAND_INSTANCE_SIGNATURE=//p' "$state/env")
  display=$(sed -n 's/^WAYLAND_DISPLAY=//p' "$state/env")
  if ! is_child "$instance" "$display"; then
    echo "Cannot confirm ownership of the test compositor; nothing was stopped" >&2
    exit 1
  fi
  # Hyprland removes its lock, which holds its pid, when it exits.
  lock=$XDG_RUNTIME_DIR/hypr/$instance/hyprland.lock
  # Hyprland's Lua configs take `hl.dsp.exit()`; older ones the plain `exit`.
  HYPRLAND_INSTANCE_SIGNATURE=$instance hyprctl dispatch 'hl.dsp.exit()' >/dev/null 2>&1 ||
    HYPRLAND_INSTANCE_SIGNATURE=$instance hyprctl dispatch exit >/dev/null 2>&1 || true
  running() { [[ -e $lock ]] || { [[ -n $pid ]] && kill -0 "$pid" 2>/dev/null; }; }
  for _ in $(seq 50); do
    running || break
    sleep 0.1
  done
  if running; then
    echo "the nested Hyprland${pid:+ (pid $pid)} is still running; $state/env is kept" >&2
    exit 1
  fi
  rm -rf -- "$XDG_RUNTIME_DIR/hypr/$instance"
  rm -f "$state/env"
  ;;
*) echo "usage: $0 start|stop STATE_DIR" >&2; exit 2 ;;
esac
