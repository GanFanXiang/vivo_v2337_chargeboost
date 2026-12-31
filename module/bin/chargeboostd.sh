#!/system/bin/sh
# vivo X Fold3 Pro (V2337A) charge-boost daemon.
# Author: FuXiang / 二改ExtremeGT
# Version: v1.3.2 (event-only logging; performance de-thermal is bin/perfboostd.sh)
#
# Proven mechanism on V2337A (OriginOS 7 / kernel 6.1.172):
#   /sys/kernel/debug/pmic-votable/DCHG_FCC/force_val    <- target battery current (mA)
#   /sys/kernel/debug/pmic-votable/DCHG_FCC/force_active <- 1 enables the debug override
# The debug override replaces CMS's thermal USER_FCC vote. It does NOT fake any
# temperature reading. Release: force_active=0 (also on unplug, safety cutoff,
# ENABLE=0, and daemon exit).
#
# The config file (config.conf) is RELOADED EVERY LOOP, so the WebUI (through
# bin/chargeboostctl.sh) or a manual edit takes effect within about one second.

MODDIR=${MODDIR:-$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)}
[ -n "$MODDIR" ] || MODDIR=/data/adb/modules/vivo_v2337_chargeboost

CONF="$MODDIR/config.conf"
if [ -f "$CONF" ]; then . "$CONF"; fi

ENABLE=${ENABLE:-1}
MODE=${MODE:-manual}
FCC_MA=${FCC_MA:-6000}
ALLOWED_TYPES=${ALLOWED_TYPES:-PD_PPS}
SAFETY_TEMP_C=${SAFETY_TEMP_C:-48}
SAFETY_RESUME_C=${SAFETY_RESUME_C:-44}
HEARTBEAT_SEC=${HEARTBEAT_SEC:-0}
DEFAULT_AUTO_STAGES="0:4500,20:5500,40:6000,60:5000,75:4000,90:2500"
AUTO_STAGES=${AUTO_STAGES:-$DEFAULT_AUTO_STAGES}
BYPASS_MODE=${BYPASS_MODE:-off}

is_uint() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; return 0; }

LOG=${CB_LOG:-$MODDIR/chargeboost.log}
PIDFILE="$MODDIR/chargeboost.pid"
STATE_FILE="$MODDIR/chargeboost.state"
PS=/sys/class/power_supply
C=/sys/class/cms_class
DBG_ROOT=${CB_DEBUGFS:-/sys/kernel/debug}
VOTE=""
CURRENT_STATE=""
FORCE_ACTIVE=0
APPLIED_MA=""
HOT_LOCK=0
CLEANED=0
LAST_HB=0
LAST_BYPASS_APPLIED=""
LAST_BYPASS_ERR=""
LAST_GAME_POLL=0
LAST_GAME_STATE="0"
LAST_CONFIG_SIG=""

log() { printf '%s %s\n' "$(date '+%m-%d %H:%M:%S')" "$*" >> "$LOG"; rotate_log; }

rotate_log() {
  [ -f "$LOG" ] || return 0
  size=$(wc -c < "$LOG" 2>/dev/null)
  case "$size" in ''|*[!0-9]*) return 0 ;; esac
  if [ "$size" -gt 131072 ]; then
    tail -n 200 "$LOG" > "$LOG.tmp" 2>/dev/null && mv "$LOG.tmp" "$LOG"
  fi
}

find_voter() {
  for d in "$DBG_ROOT" /sys/kernel/debug /data/local/tmp/chargeboost_dbg "$MODDIR/debugfs"; do
    if [ -f "$d/pmic-votable/DCHG_FCC/force_active" ]; then
      VOTE="$d/pmic-votable/DCHG_FCC"
      DBG_ROOT="$d"
      return 0
    fi
  done
  return 1
}

# Reload config.conf into global variables and sanitize every value.
load_config() {
  ENABLE=1
  MODE=manual
  FCC_MA=6000
  ALLOWED_TYPES="PD_PPS"
  SAFETY_TEMP_C=48
  SAFETY_RESUME_C=44
  HEARTBEAT_SEC=0
  AUTO_STAGES="$DEFAULT_AUTO_STAGES"
  BYPASS_MODE=off
  if [ -f "$CONF" ]; then . "$CONF"; fi

  [ "$ENABLE" = "0" ] || ENABLE=1
  case "$MODE" in auto|manual) ;; *) MODE=manual ;; esac
  case "$BYPASS_MODE" in on|auto|off) ;; *) BYPASS_MODE=off ;; esac

  is_uint "$FCC_MA" || FCC_MA=6000
  [ "$FCC_MA" -lt 500 ] && FCC_MA=500
  [ "$FCC_MA" -gt 9800 ] && FCC_MA=9800

  is_uint "$SAFETY_TEMP_C" || SAFETY_TEMP_C=48
  if [ "$SAFETY_TEMP_C" -gt 0 ]; then
    [ "$SAFETY_TEMP_C" -lt 35 ] && SAFETY_TEMP_C=35
    [ "$SAFETY_TEMP_C" -gt 55 ] && SAFETY_TEMP_C=55
  fi
  is_uint "$SAFETY_RESUME_C" || SAFETY_RESUME_C=44
  if [ "$SAFETY_TEMP_C" -gt 0 ]; then
    [ "$SAFETY_RESUME_C" -ge "$SAFETY_TEMP_C" ] && SAFETY_RESUME_C=$((SAFETY_TEMP_C - 3))
    [ "$SAFETY_RESUME_C" -lt 30 ] && SAFETY_RESUME_C=30
  fi
  if [ "$SAFETY_TEMP_C" = "0" ]; then
    SAFETY_HI=""
    SAFETY_LO=""
  else
    SAFETY_HI=$((SAFETY_TEMP_C * 10))
    SAFETY_LO=$((SAFETY_RESUME_C * 10))
  fi

  is_uint "$HEARTBEAT_SEC" || HEARTBEAT_SEC=0
  # 0 = event-only logging (default). Positive values are an optional debug
  # heartbeat; keep a sane floor so an accidental value cannot spam the log.
  if [ "$HEARTBEAT_SEC" -gt 0 ] && [ "$HEARTBEAT_SEC" -lt 5 ]; then HEARTBEAT_SEC=5; fi

  case "$AUTO_STAGES" in
    ''|*[!0-9:,]*) AUTO_STAGES="$DEFAULT_AUTO_STAGES" ;;
  esac
  [ -z "$ALLOWED_TYPES" ] && ALLOWED_TYPES="PD_PPS"
  return 0
}

# 1 when vivo's game-mode flag is active. Uses the system game mode flags and
# falls back to current_game_package (non-empty / non-null).
detect_game_mode() {
  g1=$(settings get secure is_game_mode 2>/dev/null | tr -d '\r\n')
  g2=$(settings get system is_game_mode 2>/dev/null | tr -d '\r\n')
  gp=$(settings get secure current_game_package 2>/dev/null | tr -d '\r\n')
  if [ "$g1" = "1" ] || [ "$g2" = "1" ]; then printf '1'; return 0; fi
  if [ -n "$gp" ] && [ "$gp" != "null" ] && [ "$gp" != "0" ]; then printf '1'; return 0; fi
  printf '0'
}

# Return target battery-side current (mA) for the given SOC (percent).
# AUTO_STAGES is a list "startSOC:targetmA,...". For a given SOC the stage with
# the largest startSOC <= SOC wins. This tolerates unsorted manual edits too.
auto_target() {
  soc="$1"
  result=""
  best=-1
  list=$(printf '%s' "$AUTO_STAGES" | tr ' ' ',')
  oldifs=$IFS
  IFS=','
  for tok in $list; do
    case "$tok" in
      *:*) ;;
      *) continue ;;
    esac
    st=${tok%%:*}
    ma=${tok##*:}
    is_uint "$st" || continue
    is_uint "$ma" || continue
    [ "$ma" -lt 500 ] && ma=500
    [ "$ma" -gt 9800 ] && ma=9800
    if [ "$st" -le "$soc" ] && [ "$st" -gt "$best" ]; then
      best=$st
      result=$ma
    fi
  done
  IFS=$oldifs
  if [ -z "$result" ]; then result=$FCC_MA; fi
  printf '%s' "$result"
}

set_state() {
  [ "$CURRENT_STATE" = "$1" ] && return 0
  CURRENT_STATE="$1"
  printf 'state=%s\nsince=%s\n' "$1" "$(date +%s)" > "$STATE_FILE" 2>/dev/null
}

release_override() {
  echo 0 > "$VOTE/force_active" 2>/dev/null
  FORCE_ACTIVE=0
  APPLIED_MA=""
}

cleanup() {
  [ "$CLEANED" = "1" ] && return 0
  CLEANED=1
  if [ "$FORCE_ACTIVE" = "1" ]; then
    echo 0 > "$VOTE/force_active" 2>/dev/null
    log "daemon stop: override released (force_active=0)"
  fi
  if [ "$LAST_BYPASS_APPLIED" = "1" ]; then
    settings put secure settings_battery_charge_director 0 2>/dev/null
    settings put secure settings_battery_charge_director_game_cube 0 2>/dev/null
    log "daemon stop: native direct_charge restored to 0"
  fi
  [ "$CURRENT_STATE" = "error" ] || set_state stopped
  rm -f "$PIDFILE" 2>/dev/null
}
trap 'cleanup; exit 0' INT TERM HUP
trap 'cleanup' 0

if ! find_voter; then
  for d in "$DBG_ROOT" /sys/kernel/debug /data/local/tmp/chargeboost_dbg; do
    [ -d "$d" ] || mkdir -p "$d" 2>/dev/null
    mount -t debugfs debugfs "$d" 2>/dev/null
    if [ -f "$d/pmic-votable/DCHG_FCC/force_active" ]; then
      DBG_ROOT="$d"
      VOTE="$d/pmic-votable/DCHG_FCC"
      break
    fi
  done
fi

if [ -z "$VOTE" ] || [ ! -f "$VOTE/force_active" ]; then
  log "ERROR: debugfs pmic-votable/DCHG_FCC not found; daemon exits"
  set_state error
  exit 1
fi

echo $$ > "$PIDFILE" 2>/dev/null
rotate_log
load_config
  log "daemon v1.3.2 started (event-only logs; optional hb=${HEARTBEAT_SEC}s): ENABLE=$ENABLE MODE=$MODE FCC_MA=$FCC_MA types=[$ALLOWED_TYPES] safety=${SAFETY_TEMP_C}C/${SAFETY_RESUME_C}C bypass=$BYPASS_MODE stages=[$AUTO_STAGES]"

# A previous instance may have been killed hard while force_active=1.
if [ "$(cat "$VOTE/force_active" 2>/dev/null)" != "0" ]; then
  echo 0 > "$VOTE/force_active" 2>/dev/null
  log "startup: cleared stale force_active"
fi

while :; do
  now=$(date +%s)
  load_config

  cfg_sig="$ENABLE|$MODE|$FCC_MA|$AUTO_STAGES|$BYPASS_MODE|$SAFETY_TEMP_C|$SAFETY_RESUME_C|$HEARTBEAT_SEC"
  if [ "$cfg_sig" != "$LAST_CONFIG_SIG" ]; then
    if [ -n "$LAST_CONFIG_SIG" ]; then
      log "config reload: ENABLE=$ENABLE MODE=$MODE FCC_MA=$FCC_MA BYPASS=$BYPASS_MODE safety=${SAFETY_TEMP_C}/${SAFETY_RESUME_C} hb=${HEARTBEAT_SEC} stages=[$AUTO_STAGES]"
    fi
    LAST_CONFIG_SIG=$cfg_sig
  fi

  # -------- native vivo direct/bypass charging: off / on / auto --------
  # Native control: secure settings_battery_charge_director.
  # Setting it makes vivo's BatteryDirectorService set
  # persist.vivo.game_bypass_charge_flag and cms_class/game_bypass_charge_flag.
  # While bypass is engaged we RELEASE our forced DCHG_FCC override so the
  # native GAME_BYPASS_CHARGE_EVENT path can power the system directly.
  game_mode=0
  if [ "$BYPASS_MODE" = "auto" ]; then
    if [ $((now - LAST_GAME_POLL)) -ge 2 ]; then
      LAST_GAME_POLL=$now
      new_game=$(detect_game_mode)
      if [ "$new_game" != "$LAST_GAME_STATE" ]; then
        LAST_GAME_STATE=$new_game
        log "game mode detected -> $new_game"
      fi
    fi
    game_mode=$LAST_GAME_STATE
  fi
  bypass_desired=0
  [ "$BYPASS_MODE" = "on" ] && bypass_desired=1
  if [ "$BYPASS_MODE" = "auto" ] && [ "$game_mode" = "1" ]; then bypass_desired=1; fi
  if [ "$bypass_desired" != "$LAST_BYPASS_APPLIED" ]; then
    perr=$(settings put secure settings_battery_charge_director "$bypass_desired" 2>&1)
    prc=$?
    perr2=$(settings put secure settings_battery_charge_director_game_cube "$bypass_desired" 2>&1)
    prc2=$?
    if [ "$prc" = "0" ] && [ "$prc2" = "0" ]; then
      LAST_BYPASS_APPLIED=$bypass_desired
      LAST_BYPASS_ERR=""
      log "BYPASS mode=$BYPASS_MODE game=$game_mode -> native direct_charge=$bypass_desired director_game_cube=$bypass_desired"
    elif [ "$LAST_BYPASS_ERR" != "$bypass_desired" ]; then
      LAST_BYPASS_ERR=$bypass_desired
      log "ERROR: native direct_charge setting failed rc=$prc/$prc2 [$perr] [$perr2]"
    fi
  fi
  bypass_flag=$(cat "$C/game_bypass_charge_flag" 2>/dev/null)
  case "$bypass_flag" in ''|*[!0-9]*) bypass_flag=0 ;; esac
  if [ "$bypass_desired" = "1" ] || [ "$bypass_flag" = "1" ]; then
    if [ "$FORCE_ACTIVE" = "1" ]; then
      release_override
      log "BYPASS engaged: released forced charging current (native direct power takes over)"
    fi
    HOT_LOCK=0
    if [ "$CURRENT_STATE" != "bypass" ] && [ "$CURRENT_STATE" != "bypass_wait" ]; then
      log "BYPASS state: mode=$BYPASS_MODE game=$game_mode flag=$bypass_flag desired=$bypass_desired"
    fi
    if [ "$bypass_flag" = "1" ]; then set_state bypass; else set_state bypass_wait; fi
    sleep 1
    continue
  fi

  # ENABLE=0: release immediately but keep the daemon alive so WebUI can
  # toggle back to ENABLE=1 and re-arm without a reboot.
  if [ "$ENABLE" != "1" ]; then
    if [ "$FORCE_ACTIVE" = "1" ]; then
      release_override
      log "disabled by config (ENABLE=0): override released"
    fi
    HOT_LOCK=0
    set_state disabled
    sleep 1
    continue
  fi

  online=$(cat "$PS/usb/online" 2>/dev/null)
  status=$(cat "$PS/battery/status" 2>/dev/null)
  rtype=$(cat /sys/class/qcom-battery/usb_real_type 2>/dev/null)
  soc=$(cat "$PS/battery/capacity" 2>/dev/null)
  is_uint "$soc" || soc=0
  btemp=$(cat "$C/main_batt_temp" 2>/dev/null)
  case "$btemp" in ''|*[!0-9]*) btemp=$(cat "$PS/battery/temp" 2>/dev/null) ;; esac
  case "$btemp" in ''|*[!0-9]*) btemp=0 ;; esac

  if [ "$MODE" = "auto" ]; then
    TARGET_MA=$(auto_target "$soc")
  else
    TARGET_MA=$FCC_MA
  fi

  eligible=0
  if [ "$online" = "1" ] && [ "$status" = "Charging" ]; then
    case " $ALLOWED_TYPES " in
      *" $rtype "*) eligible=1 ;;
    esac
  fi

  if [ "$FORCE_ACTIVE" = "1" ]; then
    if [ "$eligible" != "1" ]; then
      release_override
      log "release: charger unplugged/not eligible (type=$rtype online=$online status=$status)"
      set_state idle
    elif [ -n "$SAFETY_HI" ] && [ "$btemp" -ge "$SAFETY_HI" ]; then
      release_override
      HOT_LOCK=1
      log "SAFETY release: battery ${btemp} (0.1C) >= ${SAFETY_HI}; stock thermal control restored, waiting <= ${SAFETY_LO}"
      set_state hot_lock
    elif [ "$TARGET_MA" != "$APPLIED_MA" ]; then
      echo "$TARGET_MA" > "$VOTE/force_val" 2>/dev/null
      APPLIED_MA=$TARGET_MA
      log "UPDATE mode=$MODE soc=$soc% target=${TARGET_MA}mA active=1"
    fi
  else
    if [ "$eligible" = "1" ]; then
      if [ -n "$SAFETY_HI" ]; then
        if [ "$btemp" -ge "$SAFETY_HI" ]; then
          if [ "$HOT_LOCK" != "1" ]; then
            HOT_LOCK=1
            log "HOT LOCK: battery ${btemp} (0.1C) >= ${SAFETY_HI}; not arming"
          fi
        elif [ "$HOT_LOCK" = "1" ] && [ "$btemp" -le "$SAFETY_LO" ]; then
          HOT_LOCK=0
          log "cooled: battery ${btemp} (0.1C) <= ${SAFETY_LO}; re-arming allowed"
        fi
      fi

      if [ "$HOT_LOCK" = "1" ]; then
        set_state hot_lock
      else
        echo "$TARGET_MA" > "$VOTE/force_val" 2>/dev/null
        echo 1 > "$VOTE/force_active" 2>/dev/null
        a=$(cat "$VOTE/force_active" 2>/dev/null)
        if [ "$a" = "1" ]; then
          FORCE_ACTIVE=1
          APPLIED_MA=$TARGET_MA
          LAST_HB=0
          eff=$(grep -m1 effective "$VOTE/status" 2>/dev/null)
          log "ARM mode=$MODE soc=$soc% type=$rtype btemp=$btemp target=${TARGET_MA}mA active=1 | $eff"
          set_state forced
        else
          echo 0 > "$VOTE/force_active" 2>/dev/null
          log "ERROR: arm failed (force_active='$a'); retry in 5s"
          set_state error
          sleep 5
        fi
      fi
    else
      HOT_LOCK=0
      set_state idle
    fi
  fi

  # Periodic charging heartbeat is OPT-IN for debugging only. Default 0 means
  # logs are purely event-driven: state changes, config reloads, actual errors.
  if [ "$HEARTBEAT_SEC" -gt 0 ] && [ "$FORCE_ACTIVE" = "1" ] && [ $((now - LAST_HB)) -ge "$HEARTBEAT_SEC" ]; then
    LAST_HB=$now
    uv=$(cat "$PS/usb/voltage_now" 2>/dev/null)
    ui=$(cat "$PS/usb/current_now" 2>/dev/null)
    bv=$(cat "$PS/battery/voltage_now" 2>/dev/null)
    bi=$(cat "$PS/battery/current_now" 2>/dev/null)
    case "$uv" in ''|*[!0-9]*) uv=0 ;; esac
    case "$ui" in ''|*[!0-9]*) ui=0 ;; esac
    case "$bv" in ''|*[!0-9]*) bv=0 ;; esac
    case "$bi" in ''|*[!0-9-]*) bi=0 ;; esac
    # mV * mA / 1000 = mW; divide first to avoid 32-bit shell arithmetic overflow.
    uw=$(((uv / 1000) * (ui / 1000) / 1000))
    bw=$((-(bi / 1000) * (bv / 1000) / 1000))
    log "hb mode=$MODE soc=$soc% target=${TARGET_MA}mA btemp=$btemp vbus=$((uv / 1000))mV ibus=$((ui / 1000))mA pin=${uw}mW vbat=$((bv / 1000))mV ibat=$((bi / 1000))mA pbat=${bw}mW"
    rotate_log
  fi

  sleep 1
done
