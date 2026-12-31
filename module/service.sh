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

# PID files can be stale and a reused PID may belong to an unrelated process.
# Only signal a PID when /proc/<pid>/cmdline contains our exact script path.
pid_is_ours() {
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  [ -r "/proc/$1/cmdline" ] || return 1
  _cl=$(tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null)
  case "$_cl" in
    *"$2"*) return 0 ;;
  esac
  return 1
}

stop_daemon() {
  _pf="$1"
  _script="$2"
  [ -f "$_pf" ] || return 0
  _old=$(cat "$_pf" 2>/dev/null)
  if pid_is_ours "$_old" "$_script"; then
    kill "$_old" 2>/dev/null
    sleep 1
  fi
  rm -f "$_pf"
}

# Always start daemons (they read ENABLE live). WebUI can toggle ENABLE=0/1
# without a reboot; an absent/broken config fails safe to ENABLE=0.
stop_daemon "$PIDFILE" "$MODDIR/bin/chargeboostd.sh"
stop_daemon "$PERF_PIDFILE" "$MODDIR/bin/perfboostd.sh"
MODDIR="$MODDIR" setsid /system/bin/sh "$MODDIR/bin/chargeboostd.sh" </dev/null >/dev/null 2>&1 &
MODDIR="$MODDIR" setsid /system/bin/sh "$MODDIR/bin/perfboostd.sh" </dev/null >/dev/null 2>&1 &

# battctl (merged from the original memory-only battery-voltage module, author
# Desperado) needs the battery power_supply drivers ready. Apply saved state once,
# 30s after service start; event-only log output. Default state is disabled.
if [ -f "$MODDIR/bin/battctlctl.sh" ]; then
  MODDIR="$MODDIR" setsid /system/bin/sh -c 'sleep 30; exec /system/bin/sh "$MODDIR/bin/battctlctl.sh" boot' >> "$MODDIR/battctl.log" 2>&1 &
fi
exit 0
