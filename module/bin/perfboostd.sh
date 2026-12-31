#!/system/bin/sh
# vivo X Fold3 Pro (V2337A) performance thermal-control bypass daemon.
# Author: FuXiang / 二改ExtremeGT
# Version: v1.4.0 (event-only logging)
#
# Always enabled after the module is installed (no user switch).
#
# Scope (performance only):
#   * release CPU / GPU / DDR / UFS / display-fps cooling states that the
#     vendor thermal-engine and kernel thermal framework write in sysfs;
#   * keep the GPU thermal power level at maximum;
#   * keep Android ThermalService overridden to status 0 so the framework
#     does not throttle FPS/brightness/background work from temperature;
#   * reset vivo's dynamic performance wall (Settings.Secure peak_profile).
#
# It intentionally does NOT write battery/charging thermal cooling, charging
# protocol nodes, or DCHG_FCC. The charge daemon's safety cutoff stays active.
# No temperature is faked and thermal zones/critical shutdown trips remain.

MODDIR=${MODDIR:-$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)}
[ -n "$MODDIR" ] || MODDIR=/data/adb/modules/vivo_v2337_chargeboost

LOG=${PB_LOG:-$MODDIR/perfboost.log}
PIDFILE="$MODDIR/perfboost.pid"
CDEV_DIR=/sys/class/thermal
KGSL_DIR=/sys/class/kgsl/kgsl-3d0
CMDBIN=/system/bin/cmd
SETTINGS_BIN=/system/bin/settings
INTERVAL=0.2

PERF_CDEVS=""
PERF_NAMES=""
PERF_COUNT=0
OVERRIDE_OK=0
CLEANED=0
FIXED_TOTAL=0
FIX_PENDING=0
LAST_FIX_TICK=-10000
TICK=0

log() {
  printf '%s %s\n' "$(date '+%m-%d %H:%M:%S')" "$*" >> "$LOG"
  rotate_log
}

rotate_log() {
  [ -f "$LOG" ] || return 0
  size=$(wc -c < "$LOG" 2>/dev/null)
  case "$size" in ''|*[!0-9]*) return 0 ;; esac
  if [ "$size" -gt 131072 ]; then
    tail -n 200 "$LOG" > "$LOG.tmp" 2>/dev/null && mv "$LOG.tmp" "$LOG"
  fi
}

detect_perf_cdevs() {
  PERF_CDEVS=""
  PERF_NAMES=""
  PERF_COUNT=0
  for c in "$CDEV_DIR"/cooling_device*; do
    [ -d "$c" ] || continue
    id=${c##*cooling_device}
    read -r ctype < "$c/type" 2>/dev/null || continue
    case "$ctype" in
      cpu-cluster*|cpufreq-cpu*|thermal-cluster-*|cpu-hotplug*|pause-cpu*|thermal-pause-*|gpu|devfreq-*kgsl*|ddr-cdev|display-fps|ufs1)
        PERF_CDEVS="$PERF_CDEVS $id"
        PERF_NAMES="$PERF_NAMES ${id}:${ctype}"
        PERF_COUNT=$((PERF_COUNT+1))
        ;;
    esac
  done
}

set_thermal_override() {
  "$CMDBIN" thermalservice override-status 0 >/dev/null 2>&1
}

cleanup() {
  [ "$CLEANED" = "1" ] && return 0
  CLEANED=1
  "$CMDBIN" thermalservice reset >/dev/null 2>&1
  log "perfboost stopped: ThermalService override reset (always-on controller exited)"
  if [ -f "$PIDFILE" ] && [ "$(cat "$PIDFILE" 2>/dev/null)" = "$$" ]; then
    rm -f "$PIDFILE"
  fi
}

trap 'cleanup' EXIT
trap 'cleanup; exit 0' INT TERM HUP

echo $$ > "$PIDFILE"
rotate_log
detect_perf_cdevs
log "v1.4.0 perfboost started: always-on performance de-thermal; cdevs=${PERF_COUNT} [$PERF_NAMES]"

if set_thermal_override; then
  OVERRIDE_OK=1
  log "ThermalService override-status 0: OK"
else
  log "ThermalService override-status 0: retry pending"
fi

while :; do
  TICK=$((TICK+1))

  # Vendor thermal-engine rewrites these cooling states on temperature thresholds.
  # Releasing them immediately restores CPU cluster max-freq and GPU max pwrlevel.
  if [ -z "$PERF_CDEVS" ]; then
    detect_perf_cdevs
  fi
  fixed_now=0
  for id in $PERF_CDEVS; do
    state=
    read -r state < "$CDEV_DIR/cooling_device$id/cur_state" 2>/dev/null || continue
    case "$state" in
      ''|0) continue ;;
    esac
    if echo 0 > "$CDEV_DIR/cooling_device$id/cur_state" 2>/dev/null; then
      fixed_now=$((fixed_now+1))
    fi
  done

  # Direct safety net for the GPU power level (normally follows cooling_device40).
  if [ -d "$KGSL_DIR" ]; then
    gp=
    read -r gp < "$KGSL_DIR/thermal_pwrlevel" 2>/dev/null
    case "$gp" in
      ''|0) ;;
      *)
        if echo 0 > "$KGSL_DIR/thermal_pwrlevel" 2>/dev/null; then
          fixed_now=$((fixed_now+1))
        fi
        ;;
    esac
  fi

  if [ "$fixed_now" -gt 0 ]; then
    FIXED_TOTAL=$((FIXED_TOTAL+fixed_now))
    FIX_PENDING=$((FIX_PENDING+fixed_now))
  fi
  # Event log for real corrections, rate-limited to one line per ~60 seconds.
  # First correction is logged immediately; later fixes are aggregated.
  if [ "$FIX_PENDING" -gt 0 ] && [ $((TICK - LAST_FIX_TICK)) -ge 300 ]; then
    log "released $FIX_PENDING performance cooling state(s) (total=$FIXED_TOTAL)"
    FIX_PENDING=0
    LAST_FIX_TICK=$TICK
  fi

  # Android framework thermal status: lock to 0; retry until the service is up.
  if [ "$OVERRIDE_OK" = "0" ]; then
    if [ $((TICK % 5)) -eq 0 ] && set_thermal_override; then
      OVERRIDE_OK=1
      log "ThermalService override-status 0: OK (retry)"
    fi
  elif [ $((TICK % 300)) -eq 0 ]; then
    # Idempotent health check, about every 2 minutes.
    set_thermal_override
  fi

  # vivo's PEM dynamic performance wall writes this setting when hot.
  # Check every ~5 seconds (starting over briefly just after launch).
  if [ $((TICK % 12)) -eq 0 ]; then
    pp=$("$SETTINGS_BIN" get secure peak_profile 2>/dev/null)
    case "$pp" in
      0|'') ;;
      *)
        if "$SETTINGS_BIN" put secure peak_profile 0 >/dev/null 2>&1; then
          log "dynamic wall peak_profile $pp -> 0"
        fi
        ;;
    esac
  fi

  sleep "$INTERVAL"
done
