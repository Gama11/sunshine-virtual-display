#!/usr/bin/env bash
# Sunveil — Sunshine stream-end hook.
#
# Restores the physical monitors and tears down the virtual monitor created by
# stream-start.sh. Safe to run even if start failed partway (it only acts on
# recorded state).
#
#   --keep-virtual   only bring the monitors back; leave the virtual monitor (and
#                    so the session) alive. Used by watchdog.sh.

set -uo pipefail

HOOKDIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LOG="$HOOKDIR/hook.log"
STATE="$HOOKDIR/state"
CONF="$HOOKDIR/sunveil.conf"

VM_NAME="sunshine-vm"
FIX_WINDOWS=true
KEEP_VIRTUAL=false
[ "${1:-}" = "--keep-virtual" ] && KEEP_VIRTUAL=true
# shellcheck source=/dev/null
[ -f "$CONF" ] && source "$CONF"

log() { echo "[$(date '+%F %T')] end:   $*" >>"$LOG"; }

export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}"
export QT_QPA_PLATFORM="${QT_QPA_PLATFORM:-wayland}"   # for runs from SSH or a text console
mkdir -p "$STATE"

# --- stop the watchdog (unless it called us) -------------------------------------
stop_watchdog() {
  local pid
  pid="$(cat "$STATE/watchdog.pid" 2>/dev/null)"
  rm -f "$STATE/watchdog.pid"
  [ -n "$pid" ] && grep -qa 'watchdog\.sh' "/proc/$pid/cmdline" 2>/dev/null && kill "$pid" 2>/dev/null
}
[ -n "${SUNVEIL_FROM_WATCHDOG:-}" ] || stop_watchdog

# --- re-enable every output that was on before the stream ----------------------
VMOUT="Virtual-$VM_NAME"
outputs="$(grep -vx "$VMOUT" "$STATE/enabled_before" 2>/dev/null | grep .)"
if [ -z "$outputs" ]; then
  log "WARN: no recorded monitors; enabling every connected one"
  outputs="$(kscreen-doctor -o 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' \
    | awk '/^Output:/{print $3}' | grep -v '^Virtual-')"
fi
enable_args=()
while read -r name; do
  [ -n "$name" ] && enable_args+=("output.$name.enable")
done <<<"$outputs"
if [ "${#enable_args[@]}" -gt 0 ]; then
  kscreen-doctor "${enable_args[@]}" >>"$LOG" 2>&1 \
    && log "re-enabled: ${enable_args[*]}" \
    || log "WARN: failed to re-enable some outputs"
else
  log "WARN: found no monitors to enable"
fi

# --- kill the virtual monitor --------------------------------------------------
if $KEEP_VIRTUAL; then
  log "keeping the virtual monitor"
elif [ -f "$STATE/vm.pid" ]; then
  VMPID="$(cat "$STATE/vm.pid")"
  if kill "$VMPID" 2>/dev/null; then
    log "killed krfb-virtualmonitor pid=$VMPID"
  else
    pkill -f "krfb-virtualmonitor.*$VM_NAME" 2>/dev/null && log "swept stray krfb (pid $VMPID gone)"
  fi
  rm -f "$STATE/vm.pid"
else
  pkill -f "krfb-virtualmonitor.*$VM_NAME" 2>/dev/null && log "swept krfb (no pidfile)"
fi

# --- restore the true primary that was set before the stream -------------------
PRIMARY=""
[ -f "$STATE/primary_before" ] && PRIMARY="$(cat "$STATE/primary_before")"
# fallback: first previously-enabled output if primary wasn't recorded
{ [ -z "$PRIMARY" ] || [ "$PRIMARY" = "$VMOUT" ]; } && PRIMARY="$(head -n1 <<<"$outputs")"
if [ -n "$PRIMARY" ]; then
  kscreen-doctor "output.$PRIMARY.primary" >>"$LOG" 2>&1 \
    && log "restored primary to $PRIMARY" \
    || log "WARN: failed to restore primary $PRIMARY"
fi

# --- move windows out from under the panel --------------------------------------
# Plasma re-creates the panel some time after the output returns, so make a few
# passes (each is a no-op if nothing overlaps). Runs in the background so it
# doesn't hold up Sunshine, and stops if a new stream has started.
fix_windows() {
  local plugin="sunveil-fix-windows" dest="org.kde.KWin" pass out id
  for pass in 1 2 3; do
    sleep 2
    ! $KEEP_VIRTUAL && [ -f "$STATE/vm.pid" ] && { log "new stream started; skipping window fix"; return; }
    gdbus call --session --dest "$dest" --object-path /Scripting \
      --method org.kde.kwin.Scripting.unloadScript "$plugin" >/dev/null 2>&1
    out="$(gdbus call --session --dest "$dest" --object-path /Scripting \
      --method org.kde.kwin.Scripting.loadScript "$HOOKDIR/fix-windows.js" "$plugin" 2>&1)"
    id="$(sed -n 's/^(\(int32 \)\{0,1\}\([0-9][0-9]*\),)$/\2/p' <<<"$out")"
    if [ -z "$id" ]; then
      log "WARN: could not load window fix: $out"; return
    fi
    out="$(gdbus call --session --dest "$dest" --object-path "/Scripting/Script$id" \
      --method org.kde.kwin.Script.run 2>&1)" \
      && log "window fix pass $pass" || log "WARN: window fix failed: $out"
    sleep 0.5
    gdbus call --session --dest "$dest" --object-path /Scripting \
      --method org.kde.kwin.Scripting.unloadScript "$plugin" >/dev/null 2>&1
  done
}
if [ "$FIX_WINDOWS" = "true" ] && [ -f "$HOOKDIR/fix-windows.js" ]; then
  if command -v gdbus >/dev/null 2>&1; then
    fix_windows </dev/null >>"$LOG" 2>&1 &
  else
    log "WARN: gdbus not found (package glib2); skipping window fix"
  fi
fi

log "done"
exit 0
