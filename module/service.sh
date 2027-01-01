#!/system/bin/sh
# KernelSU late_start service entry. Starts the charge-boost daemon and the
# performance de-thermal daemon in background; arms battctl (if enabled).
MODDIR=${0%/*}
case "$MODDIR" in
  /*) ;;
  *) MODDIR=/data/adb/modules/vivo_v2337_chargeboost ;;
esac

# v1.5.0 model guard. V2337A only; set SKIP_MODEL_CHECK=1 to override at your own risk.
MODEL=$(getprop ro.product.model 2>/dev/null | tr -d '\r\n ')
if [ "$MODEL" != "V2337A" ] && [ "$SKIP_MODEL_CHECK" != "1" ]; then
  printf '%s service: unsupported model [%s]; V2337A only, skipped\n' \
    "$(date '+%m-%d %H:%M:%S')" "$MODEL" >> "$MODDIR/chargeboost.log" 2>/dev/null
  exit 0
fi

PIDFILE="$MODDIR/chargeboost.pid"
PERF_PIDFILE="$MODDIR/perfboost.pid"
SERVICE_LOCK="$MODDIR/.service.lock"

pid_is_ours() {
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  [ -r "/proc/$1/cmdline" ] || return 1
  _cl=$(tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null)
  case "$_cl" in
    *"$2"*) return 0 ;;
  esac
  return 1
}

# Serialize service.sh itself. Concurrent service calls previously could both
# see the same old PID and each start a new daemon pair.
if ! mkdir "$SERVICE_LOCK" 2>/dev/null; then
  _lockowner=$(cat "$SERVICE_LOCK/pid" 2>/dev/null)
  if pid_is_ours "$_lockowner" "$MODDIR/service.sh"; then
    exit 0
  fi
  rm -f "$SERVICE_LOCK/pid" 2>/dev/null
  rmdir "$SERVICE_LOCK" 2>/dev/null
  mkdir "$SERVICE_LOCK" 2>/dev/null || exit 0
fi
echo $$ > "$SERVICE_LOCK/pid" 2>/dev/null
trap 'rm -f "$SERVICE_LOCK/pid" 2>/dev/null; rmdir "$SERVICE_LOCK" 2>/dev/null' 0
trap 'rm -f "$SERVICE_LOCK/pid" 2>/dev/null; rmdir "$SERVICE_LOCK" 2>/dev/null; exit 1' INT TERM HUP

# Find every live instance of one of our daemon scripts, not only the PID in
# the pidfile. This cleans up orphans created by older versions (v1.7.0 and
# below) where a dying daemon could delete a newly written pidfile.
daemon_pids_for() {
  # One toybox ps call instead of forking `tr` for every /proc entry (the
  # latter made service.sh take ~105s on this phone).
  ps -A -o PID,ARGS 2>/dev/null | while read -r _p _dc; do
    case "$_p" in ''|*[!0-9]*) continue ;; esac
    [ "$_p" = "$$" ] && continue
    case "$_dc" in
      *"$1"*) printf '%s\n' "$_p" ;;
    esac
  done
}

stop_all_ours() {
  _pf="$1"
  _script="$2"
  _pids=$(daemon_pids_for "$_script")
  if [ -n "$_pids" ]; then
    for _p in $_pids; do kill -TERM "$_p" 2>/dev/null; done
    # Only poll the PIDs we signalled; do not rescan all of /proc every tick.
    # Verify cmdline before considering a PID still ours (protect PID reuse).
    _i=0
    _left=""
    while [ "$_i" -lt 40 ]; do
      sleep 0.25
      _left=""
      for _p in $_pids; do
        [ -r "/proc/$_p/cmdline" ] || continue
        _dc=$(tr '\0' ' ' < "/proc/$_p/cmdline" 2>/dev/null) || continue
        case "$_dc" in
          *"$_script"*) _left="$_left $_p" ;;
        esac
      done
      [ -z "$_left" ] && break
      _i=$((_i + 1))
    done
    if [ -n "$_left" ]; then
      printf '%s service: old daemon(s) still alive after TERM [%s]; refusing to start duplicates\n' \
        "$(date '+%m-%d %H:%M:%S')" "$_left" >> "$MODDIR/chargeboost.log" 2>/dev/null
      return 1
    fi
  fi
  rm -f "$_pf"
  return 0
}

# Always start one daemon pair (they read ENABLE live). WebUI can toggle
# ENABLE=0/1 without a reboot; absent/broken config fails safe to ENABLE=0.
if ! stop_all_ours "$PIDFILE" "$MODDIR/bin/chargeboostd.sh"; then exit 1; fi
if ! stop_all_ours "$PERF_PIDFILE" "$MODDIR/bin/perfboostd.sh"; then exit 1; fi
MODDIR="$MODDIR" setsid /system/bin/sh "$MODDIR/bin/chargeboostd.sh" </dev/null >/dev/null 2>&1 &
MODDIR="$MODDIR" setsid /system/bin/sh "$MODDIR/bin/perfboostd.sh" </dev/null >/dev/null 2>&1 &

# battctl (original memory-only battery-voltage module by Desperado) needs the
# battery power_supply drivers ready. Apply saved state once, 30s after service
# start; event-only log output. Default state is disabled.
# If battctl is already loaded and no LKM guard needs handling, a subsequent
# service.sh call must not queue another delayed unload/reload.
if [ -f "$MODDIR/bin/battctlctl.sh" ]; then
  if [ ! -d /sys/module/battctl ] || [ -d /sys/module/android_lkm_module_guard ]; then
    MODDIR="$MODDIR" setsid /system/bin/sh -c 'sleep 30; exec /system/bin/sh "$MODDIR/bin/battctlctl.sh" boot' >> "$MODDIR/battctl.log" 2>&1 &
  fi
fi
exit 0
