#!/system/bin/sh
# battctlctl.sh - in-module backend for the memory-only battery voltage profile
# controller (original battctl by Desperado, merged into vivo_v2337_chargeboost).
#
# The 45 precompiled kernel objects bin/battctl/k_<top>_<cut>.o patch ONLY
# runtime memory of the battery voltage tables. insmod applies, rmmod restores
# the embedded factory defaults; a reboot always restores factory defaults.
# State (desired top stage/cut delta + enabled flag) lives at
# /data/adb/battctl/state.conf, the same path the standalone battctl used.
#
# Output protocol: key=value lines. Errors: error=<message> on stderr, rc!=0.

MODDIR=${MODDIR:-$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)}
[ -n "$MODDIR" ] || MODDIR=/data/adb/modules/vivo_v2337_chargeboost
STATE_DIR=/data/adb/battctl
STATE="$STATE_DIR/state.conf"
LOCK="$STATE_DIR/.lock"
LOG="$MODDIR/battctl.log"
KO_DIR="$MODDIR/bin/battctl"
GUARD_HELPER="$KO_DIR/guard_unload32"
GUARD_OPTIN_FILE="$STATE_DIR/allow_guard_bypass"
INSMOD=/system/bin/insmod
mkdir -p "$STATE_DIR" 2>/dev/null

err() { printf 'error=%s\n' "$*" >&2; return 1; }
blog() {
  printf '%s %s\n' "$(date '+%m-%d %H:%M:%S')" "$*" >> "$LOG" 2>/dev/null
  sz=$(wc -c < "$LOG" 2>/dev/null)
  case "$sz" in ''|*[!0-9]*) ;; *) if [ "$sz" -gt 131072 ]; then tail -n 200 "$LOG" > "$LOG.tmp" 2>/dev/null && mv "$LOG.tmp" "$LOG"; fi ;; esac
}
is_uint() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; return 0; }
is_sint() { case "$1" in ''|*[!0-9-]*|-) return 1 ;; esac; return 0; }
valid_top() { case "$1" in d|0|1|2|3|4|5|6|7) return 0 ;; *) return 1 ;; esac; }
valid_cut() { case "$1" in 0|50|100|150|200) return 0 ;; *) return 1 ;; esac; }

read_state() {
  enabled=0; top=d; cut=0
  if [ -r "$STATE" ]; then
    . "$STATE" 2>/dev/null || { enabled=0; top=d; cut=0; }
  fi
  case "$enabled" in 0|1) ;; *) enabled=0 ;; esac
  valid_top "$top" || top=d
  valid_cut "$cut" || cut=0
}

write_state() {
  mkdir -p "$STATE_DIR" 2>/dev/null
  _tmp="$STATE.tmp.$$"
  if printf 'enabled=%s\ntop=%s\ncut=%s\n' "$1" "$2" "$3" > "$_tmp" 2>/dev/null && mv "$_tmp" "$STATE" 2>/dev/null; then
    chmod 600 "$STATE" 2>/dev/null
    return 0
  fi
  rm -f "$_tmp" 2>/dev/null
  return 1
}

acquire_lock() {
  _i=0
  while :; do
    if mkdir "$LOCK" 2>/dev/null; then
      printf '%s\n' "$$" > "$LOCK/pid" 2>/dev/null
      break
    fi
    # A killed/crashed operation can leave the lock directory behind. Only
    # break it when the owner PID is positively gone.
    _owner=$(cat "$LOCK/pid" 2>/dev/null)
    if [ -n "$_owner" ] && ! kill -0 "$_owner" 2>/dev/null; then
      rm -f "$LOCK/pid" 2>/dev/null
      rmdir "$LOCK" 2>/dev/null
      continue
    fi
    _i=$((_i + 1))
    if [ "$_i" -ge 50 ]; then err "busy: another battctl operation is in progress"; return 1; fi
    /system/bin/sleep 0.1
  done
  trap 'rm -f "$LOCK/pid" 2>/dev/null; rmdir "$LOCK" 2>/dev/null' 0
  trap 'rm -f "$LOCK/pid" 2>/dev/null; rmdir "$LOCK" 2>/dev/null; exit 1' INT TERM HUP
  return 0
}

is_loaded() { [ -d /sys/module/battctl ]; }
lkm_guard_active() { [ -d /sys/module/android_lkm_module_guard ]; }
guard_bypass_enabled() { [ -f "$GUARD_OPTIN_FILE" ]; }

# Explicit opt-in only. The native delete_module wrapper is kretprobe-hooked by
# android_lkm_module_guard; this 309-byte AArch32 ELF calls the 32-bit compat
# delete_module syscall for ONLY "android_lkm_module_guard", which unloads the
# guard for this boot. No kernel memory is modified. A new boot/root reload may
# install the guard again; that is fine because this helper is only run when
# the opt-in marker exists. Never run it silently without that marker.
maybe_unload_guard() {
  lkm_guard_active || return 0
  if ! guard_bypass_enabled; then
    err "blocked_by_android_lkm_module_guard: kernel module loading is denied; opt-in marker $GUARD_OPTIN_FILE is absent"
    return 1
  fi
  if [ ! -f "$GUARD_HELPER" ]; then
    blog "ERROR: guard bypass opt-in exists but helper $GUARD_HELPER is missing"
    err "guard_bypass_helper_missing"
    return 1
  fi
  _tmp="/data/local/tmp/.battctl_guard_unload.$$"
  if ! cp "$GUARD_HELPER" "$_tmp" 2>/dev/null || ! chmod 700 "$_tmp" 2>/dev/null; then
    rm -f "$_tmp" 2>/dev/null
    err "guard_bypass_helper_copy_failed"
    return 1
  fi
  "$_tmp"; _hrc=$?
  rm -f "$_tmp" 2>/dev/null
  /system/bin/sleep 0.2
  if lkm_guard_active; then
    blog "ERROR: guard bypass helper rc=$_hrc; android_lkm_module_guard still active"
    err "guard_bypass_failed rc=$_hrc: android_lkm_module_guard still active"
    return 1
  fi
  blog "android_lkm_module_guard temporarily unloaded via AArch32 compat delete_module (explicit opt-in; this boot only)"
  return 0
}

rmmod_one() {
  /system/bin/rmmod battctl >/dev/null 2>&1 && return 0
  for bb in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
    if [ -x "$bb" ] && "$bb" rmmod battctl >/dev/null 2>&1; then return 0; fi
  done
  return 1
}

do_unload() {
  if is_loaded; then
    maybe_unload_guard || return 1
    _i=0
    while [ "$_i" -lt 3 ]; do
      rmmod_one && break
      _i=$((_i + 1))
      /system/bin/sleep 0.2
    done
    if is_loaded; then
      blog "ERROR: battctl unload busy (factory tables not yet restored)"
      err "unload_busy: /sys/module/battctl still present"
      return 1
    fi
    blog "battctl unloaded: runtime voltage/shutdown tables restored to factory"
  fi
  return 0
}

do_load() {
  _t="$1"; _c="$2"
  if ! valid_top "$_t" || ! valid_cut "$_c"; then err "bad_args top/cut"; return 1; fi
  _ko="$KO_DIR/k_${_t}_${_c}.o"
  if [ ! -f "$_ko" ]; then err "missing_ko: $_ko"; return 1; fi
  maybe_unload_guard || return 1
  do_unload || return 1
  _out=
  if [ -x "$INSMOD" ]; then
    _out=$("$INSMOD" "$_ko" 2>&1); _rc=$?
  else
    _rc=127
    for bb in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
      if [ -x "$bb" ]; then _out=$("$bb" insmod "$_ko" 2>&1); _rc=$?; break; fi
    done
  fi
  /system/bin/sleep 0.1
  if [ "$_rc" -ne 0 ] || ! is_loaded; then
    _msg=$(printf '%s' "$_out" | tr '\n' ' ' | cut -c1-240)
    blog "ERROR: insmod top=$_t cut=$_c rc=$_rc [$_msg]"
    err "insmod rc=$_rc: $_msg"
    return 1
  fi
  blog "battctl applied top=$_t cut=$_c (memory only; rmmod/reboot restores factory tables)"
  return 0
}

cmd_status() {
  read_state
  _loaded=0; is_loaded && _loaded=1
  _cyc=0; read -r _cyc < /sys/class/power_supply/battery/cycle_count 2>/dev/null || _cyc=0
  is_sint "$_cyc" || _cyc=0
  _cf=0; read -r _cf < /sys/class/power_supply/battery/charge_full 2>/dev/null || _cf=0
  is_sint "$_cf" || _cf=0
  _ss=0; read -r _ss < /sys/class/power_supply/battery/sys_shutdown_volt 2>/dev/null || _ss=0
  is_sint "$_ss" || _ss=0
  _cs=0; read -r _cs < /sys/class/cms_class/shutdown_voltage 2>/dev/null || _cs=0
  is_sint "$_cs" || _cs=0
  _tp=0; read -r _tp < /sys/class/cms_class/main_batt_temp 2>/dev/null || _tp=0
  is_sint "$_tp" || _tp=0
  printf 'bt_enabled=%s\n' "$enabled"
  printf 'bt_top=%s\n' "$top"
  printf 'bt_cut=%s\n' "$cut"
  printf 'bt_loaded=%s\n' "$_loaded"
  if lkm_guard_active; then printf 'bt_lkm_guard=1\n'; else printf 'bt_lkm_guard=0\n'; fi
  printf 'bt_cycle=%s\n' "$_cyc"
  printf 'bt_charge_full=%s\n' "$_cf"
  printf 'bt_sys_shutdown=%s\n' "$_ss"
  printf 'bt_cms_shutdown=%s\n' "$_cs"
  printf 'bt_temp=%s\n' "$_tp"
}

cmd_apply() {
  _t="$2"; _c="$3"; _en="$4"
  if ! valid_top "$_t" || ! valid_cut "$_c"; then err "bad_args top/cut"; return 1; fi
  case "$_en" in 0|1) ;; *) err "bad_args enabled must be 0 or 1"; return 1 ;; esac
  acquire_lock || return 1
  if [ "$_en" = "1" ]; then
    maybe_unload_guard || return 1
    write_state 1 "$_t" "$_c" || { err "state_write_failed"; return 1; }
    do_load "$_t" "$_c" || return 1
    printf 'ok=1\nbt_enabled=1\nbt_loaded=1\nbt_top=%s\nbt_cut=%s\n' "$_t" "$_c"
  else
    do_unload || return 1
    write_state 0 "$_t" "$_c" || { err "state_write_failed"; return 1; }
    printf 'ok=1\nbt_enabled=0\nbt_loaded=0\nbt_top=%s\nbt_cut=%s\n' "$_t" "$_c"
  fi
}

cmd_boot() {
  read_state
  [ "$enabled" = "1" ] || return 0
  acquire_lock || return 1
  # Re-read after lock in case the UI changed state while we waited.
  read_state
  [ "$enabled" = "1" ] || return 0
  if lkm_guard_active && ! is_loaded && ! guard_bypass_enabled; then
    blog "boot deferred: enabled top=$top cut=$cut, but android_lkm_module_guard is active; nothing loaded"
    return 0
  fi
  do_load "$top" "$cut" || return 1
}

cmd_reset() {
  read_state
  acquire_lock || return 1
  write_state "$enabled" d 0 || { err "state_write_failed"; return 1; }
  if [ "$enabled" = "1" ]; then
    do_load d 0 || return 1
    printf 'ok=1\nbt_enabled=1\nbt_loaded=1\nbt_top=d\nbt_cut=0\n'
  else
    do_unload || return 1
    printf 'ok=1\nbt_enabled=0\nbt_loaded=0\nbt_top=d\nbt_cut=0\n'
  fi
}

cmd="$1"
case "$cmd" in
  status) cmd_status ;;
  apply) cmd_apply "$@" ;;
  on)
    read_state; acquire_lock || exit 1
    maybe_unload_guard || exit 1
    write_state 1 "$top" "$cut" || { err state_write_failed; exit 1; }
    do_load "$top" "$cut" || exit 1
    printf 'ok=1\nbt_enabled=1\nbt_loaded=1\n' ;;
  off)
    read_state; acquire_lock || exit 1
    do_unload || exit 1
    write_state 0 "$top" "$cut" || { err state_write_failed; exit 1; }
    printf 'ok=1\nbt_enabled=0\nbt_loaded=0\n' ;;
  reset) cmd_reset ;;
  boot) cmd_boot ;;
  unload)
    acquire_lock || exit 1
    do_unload || exit 1
    printf 'ok=1\nbt_loaded=0\n' ;;
  *) err "unknown_cmd: $cmd"; exit 1 ;;
esac
exit $?
