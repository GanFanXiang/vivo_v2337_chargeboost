#!/system/bin/sh
# vivo X Fold3 Pro (V2337A) performance thermal-control bypass daemon.
# Author: FuXiang / 二改ExtremeGT
# Version: v1.5.1 (adaptive power-saving patrol; write-failure logging)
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
INTERVAL=1.0
FAST_INTERVAL=0.2
SLEEP_INTERVAL=3.0
DARK_POLL_INTERVAL=1.0
FULL_SCAN_EVERY=5
BRIGHT_PATHS="/sys/class/backlight/panel0-backlight/brightness /sys/class/backlight/panel1-backlight/brightness"
SCREEN_ON=1
PREV_SCREEN_ON=1

PERF_CDEVS=""
HOT_CDEVS=""
PERF_NAMES=""
PERF_COUNT=0
FULL_SCAN_FORCE=1
FAST_LEFT=0
OVERRIDE_OK=0
CLEANED=0
FIXED_TOTAL=0
FIX_PENDING=0
LAST_FIX_TICK=-10000
LAST_PP_TICK=-100000
LAST_WRITE_FAIL_TS=0
TICK=0
WAIT_FIFO=""
WAIT_WRITER=""
USE_BUILTIN_WAIT=0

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
  HOT_CDEVS=""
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
        # These are the nodes the vendor thermal-engine actually rewrites at
        # runtime. Check them every tick; the full list less often.
        case "$ctype" in
          cpu-cluster*|gpu) HOT_CDEVS="$HOT_CDEVS $id" ;;
        esac
        ;;
    esac
  done
}

# Cheap screen-on probe: backlight brightness is a plain sysfs integer, read
# with the shell builtin (no process spawn). When both panels are dark we slow
# the patrol from 0.2s to 1.0s and skip settings/thermalservice heavy queries.
read_screen_state() {
  SCREEN_ON=0
  for f in $BRIGHT_PATHS; do
    b=
    read -r b < "$f" 2>/dev/null || continue
    case "$b" in
      ''|0|*[!0-9]*) ;;
      *) SCREEN_ON=1; return 0 ;;
    esac
  done
  return 0
}

# Forkless sleep: one long-lived writer keeps a FIFO open; each wait is a
# shell-builtin `read -t` on stdin (mksh returns 142 on timeout). This avoids
# fork/exec of /system/bin/sleep every patrol tick - the main standby cost.
wait_secs() {
  if [ "$USE_BUILTIN_WAIT" = "1" ]; then
    wdummy=
    read -t "$1" wdummy <&3 2>/dev/null
    wrc=$?
    if [ "$wrc" = "142" ] || [ "$wrc" = "0" ]; then return 0; fi
  fi
  sleep "$1"
}

setup_wait() {
  WAIT_FIFO="$MODDIR/.perfboost.$$.fifo"
  rm -f "$WAIT_FIFO"
  if mkfifo "$WAIT_FIFO" 2>/dev/null; then
    /system/bin/sleep 2147483647 > "$WAIT_FIFO" 2>/dev/null &
    WAIT_WRITER=$!
    if exec 3< "$WAIT_FIFO" 2>/dev/null; then USE_BUILTIN_WAIT=1; else WAIT_WRITER=""; fi
  fi
}

set_thermal_override() {
  "$CMDBIN" thermalservice override-status 0 >/dev/null 2>&1
}

cleanup() {
  [ "$CLEANED" = "1" ] && return 0
  CLEANED=1
  [ -n "$WAIT_WRITER" ] && kill "$WAIT_WRITER" 2>/dev/null
  [ -n "$WAIT_FIFO" ] && rm -f "$WAIT_FIFO" 2>/dev/null
  exec 3<&- 2>/dev/null
  "$CMDBIN" thermalservice reset >/dev/null 2>&1
  log "perfboost stopped: ThermalService override reset (always-on controller exited)"
  if [ -f "$PIDFILE" ] && [ "$(cat "$PIDFILE" 2>/dev/null)" = "$$" ]; then
    rm -f "$PIDFILE"
  fi
}

trap 'cleanup' EXIT
trap 'cleanup; exit 0' INT TERM HUP

echo $$ > "$PIDFILE"
setup_wait
rotate_log
detect_perf_cdevs
log "v1.5.1 perfboost started: always-on performance de-thermal; awake=${INTERVAL}s fast=${FAST_INTERVAL}s screen-off=${SLEEP_INTERVAL}s cdevs=${PERF_COUNT} [$PERF_NAMES]"

if set_thermal_override; then
  OVERRIDE_OK=1
  log "ThermalService override-status 0: OK"
else
  log "ThermalService override-status 0: retry pending"
fi

while :; do
  TICK=$((TICK+1))
  PREV_SCREEN_ON=$SCREEN_ON
  read_screen_state
  if [ "$SCREEN_ON" = "1" ] && [ "$PREV_SCREEN_ON" = "0" ]; then
    # Just woke up: catch any throttling immediately.
    FULL_SCAN_FORCE=1
  fi
  if [ "$SCREEN_ON" != "1" ]; then
    # Screen off AND not charging: suspend performance enforcement completely.
    # The vendor may throttle freely here (no interactive performance demand).
    # Only a tiny backlight/charger watch remains: two builtin reads per second,
    # no cooling/GPU/thermal-service/settings work at all.
    dark_batt_status=
    read -r dark_batt_status < /sys/class/power_supply/battery/status 2>/dev/null || dark_batt_status=
    dark_bypass_flag=
    read -r dark_bypass_flag < /sys/class/cms_class/game_bypass_charge_flag 2>/dev/null || dark_bypass_flag=
    if [ "$dark_batt_status" != "Charging" ] && [ "$dark_batt_status" != "Full" ] && [ "$dark_bypass_flag" != "1" ]; then
      wait_secs "$DARK_POLL_INTERVAL"
      continue
    fi
  fi

  # Vendor thermal-engine rewrites these cooling states on temperature thresholds.
  # Releasing them immediately restores CPU cluster max-freq and GPU max pwrlevel.
  if [ -z "$PERF_CDEVS" ]; then
    detect_perf_cdevs
  fi
  fixed_now=0
  write_fail_ids=""
  scan_list=$HOT_CDEVS
  if [ "$FULL_SCAN_FORCE" = "1" ] || [ $((TICK % FULL_SCAN_EVERY)) -eq 0 ]; then
    scan_list=$PERF_CDEVS
    FULL_SCAN_FORCE=0
  fi
  for id in $scan_list; do
    state=
    read -r state < "$CDEV_DIR/cooling_device$id/cur_state" 2>/dev/null || continue
    case "$state" in
      ''|0) continue ;;
    esac
    if echo 0 > "$CDEV_DIR/cooling_device$id/cur_state" 2>/dev/null; then
      fixed_now=$((fixed_now+1))
    else
      write_fail_ids="$write_fail_ids $id"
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
        else
          write_fail_ids="$write_fail_ids gpu_pwrlevel"
        fi
        ;;
    esac
  fi

  # Do not silently ignore failed writes. One warning per 10 minutes at most.
  if [ -n "$write_fail_ids" ]; then
    nowf=$(date +%s)
    if [ $((nowf - LAST_WRITE_FAIL_TS)) -ge 600 ]; then
      log "WARN: failed to clear cooling state(s):$write_fail_ids"
      LAST_WRITE_FAIL_TS=$nowf
    fi
  fi

  if [ "$fixed_now" -gt 0 ]; then
    FIXED_TOTAL=$((FIXED_TOTAL+fixed_now))
    FIX_PENDING=$((FIX_PENDING+fixed_now))
    if [ "$SCREEN_ON" = "1" ]; then FAST_LEFT=100; fi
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
  elif [ "$SCREEN_ON" = "1" ] && [ $((TICK % 9000)) -eq 0 ]; then
    # Idempotent health check, about every 30 minutes while awake. Not in
    # screen-off standby; the override stays locked across suspend.
    set_thermal_override
  fi

  # vivo's PEM dynamic performance wall writes this setting when hot.
  # `settings` is a heavy Java process: only query while the screen is on and
  # at most once per ~30 seconds (immediately after screen-on if overdue).
  if [ "$SCREEN_ON" = "1" ] && [ $((TICK - LAST_PP_TICK)) -ge 150 ]; then
    LAST_PP_TICK=$TICK
    pp=$("$SETTINGS_BIN" get secure peak_profile 2>/dev/null)
    case "$pp" in
      0|'') ;;
      *)
        if "$SETTINGS_BIN" put secure peak_profile 0 >/dev/null 2>&1; then
          log "dynamic wall peak_profile $pp -> 0"
        else
          nowf=$(date +%s)
          if [ $((nowf - LAST_WRITE_FAIL_TS)) -ge 600 ]; then
            log "WARN: failed to reset peak_profile $pp -> 0"
            LAST_WRITE_FAIL_TS=$nowf
          fi
        fi
        ;;
    esac
  fi

  if [ "$SCREEN_ON" = "1" ]; then
    if [ "$FAST_LEFT" -gt 0 ]; then
      FAST_LEFT=$((FAST_LEFT-1))
      wait_secs "$FAST_INTERVAL"
    else
      wait_secs "$INTERVAL"
    fi
  else
    wait_secs "$SLEEP_INTERVAL"
  fi
done
