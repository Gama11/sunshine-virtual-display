#!/usr/bin/env bash
# Sunveil — watchdog, launched by stream-start.sh, stopped by stream-end.sh.
#
# Sunshine only runs the "undo" hook when a session is quit. If the client just
# drops, or Sunshine crashes, the physical monitors would stay off. So:
#
#   * Sunshine or the virtual monitor is gone -> full cleanup (stream-end.sh)
#   * nobody streaming for WATCHDOG_TIMEOUT s -> monitors back on, but the virtual
#     display is kept so the session can still be resumed
#   * client resumes after that               -> monitors off again
#
# Usage: watchdog.sh [SUNSHINE_PID]

set -uo pipefail

HOOKDIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LOG="$HOOKDIR/hook.log"
STATE="$HOOKDIR/state"
CONF="$HOOKDIR/sunveil.conf"
SUNSHINE_PID="${1:-}"

VM_NAME="sunshine-vm"
DISABLE_PHYSICAL=true
WATCHDOG_TIMEOUT=60
# shellcheck source=/dev/null
[ -f "$CONF" ] && source "$CONF"
POLL=5

log() { echo "[$(date '+%F %T')] watch: $*" >>"$LOG"; }

export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}"
export QT_QPA_PLATFORM="${QT_QPA_PLATFORM:-wayland}"

echo $$ >"$STATE/watchdog.pid"

# Sunshine binds its video UDP port (base port + 9) only while a client streams.
base="$(sed -n 's/^[[:space:]]*port[[:space:]]*=[[:space:]]*\([0-9]\{1,\}\).*/\1/p' \
  "$HOOKDIR/../sunshine.conf" 2>/dev/null | tail -n1)"
PORT_HEX="$(printf '%04X' $(( ${base:-47989} + 9 )))"

streaming()      { cat /proc/net/udp /proc/net/udp6 2>/dev/null | awk '{print $2}' | grep -q ":$PORT_HEX\$"; }
sunshine_alive() { [ -z "$SUNSHINE_PID" ] || [ -d "/proc/$SUNSHINE_PID" ]; }
vm_alive()       { pgrep -f "krfb-virtualmonitor.*$VM_NAME" >/dev/null; }

# Turn the physical monitors off again when a dropped client resumes.
blank_physical() {
  local vmout args=() name
  vmout="$(cat "$STATE/vm.output" 2>/dev/null)"
  [ -n "$vmout" ] || return
  while read -r name; do
    [ -n "$name" ] && [ "$name" != "$vmout" ] && args+=("output.$name.disable")
  done <"$STATE/enabled_before"
  kscreen-doctor "output.$vmout.enable" "output.$vmout.primary" >>"$LOG" 2>&1
  [ "${#args[@]}" -gt 0 ] && kscreen-doctor "${args[@]}" >>"$LOG" 2>&1
}

log "started (sunshine pid=${SUNSHINE_PID:-unknown}, timeout=${WATCHDOG_TIMEOUT}s)"
idle_since=$SECONDS
restored=false
while sleep "$POLL"; do
  # another watchdog took over, or the stream ended normally
  [ "$(cat "$STATE/watchdog.pid" 2>/dev/null)" = "$$" ] || exit 0

  if ! sunshine_alive || ! vm_alive; then
    log "Sunshine or the virtual monitor is gone; cleaning up"
    SUNVEIL_FROM_WATCHDOG=1 "$HOOKDIR/stream-end.sh"
    rm -f "$STATE/watchdog.pid"
    sleep 10      # let the background window fix finish; exiting would kill it
    exit 0
  fi

  [ "$DISABLE_PHYSICAL" = "true" ] || continue
  if streaming; then
    idle_since=$SECONDS
    if $restored; then
      log "client resumed; turning physical monitors off again"
      blank_physical
      restored=false
    fi
  elif ! $restored && [ $(( SECONDS - idle_since )) -ge "$WATCHDOG_TIMEOUT" ]; then
    log "no client for ${WATCHDOG_TIMEOUT}s; restoring monitors (session can still be resumed)"
    SUNVEIL_FROM_WATCHDOG=1 "$HOOKDIR/stream-end.sh" --keep-virtual
    restored=true
  fi
done
