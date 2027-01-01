#!/system/bin/sh
# vivo X Fold3 Pro (V2337A) charge-boost daemon.
# Author: FuXiang / 二改ExtremeGT
# Version: v1.7.4 (safety fixes + charger-gated low-power standby + session statistics)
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

ENABLE=${ENABLE:-0}
MODE=${MODE:-manual}
FCC_MA=${FCC_MA:-6000}
SAFETY_TEMP_C=${SAFETY_TEMP_C:-48}
SAFETY_RESUME_C=${SAFETY_RESUME_C:-44}
HEARTBEAT_SEC=${HEARTBEAT_SEC:-0}
SOC_SAFE_START=${SOC_SAFE_START:-90}
SOC_SAFE_MA=${SOC_SAFE_MA:-2500}
DEFAULT_AUTO_STAGES="0:4500,20:5500,40:6000,60:5000,75:4000,90:2500"
AUTO_STAGES=${AUTO_STAGES:-$DEFAULT_AUTO_STAGES}
BYPASS_MODE=${BYPASS_MODE:-off}

is_uint() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; return 0; }
is_sint() { case "$1" in ''|*[!0-9-]*|-) return 1 ;; esac; return 0; }

LOG=${CB_LOG:-$MODDIR/chargeboost.log}
PIDFILE="$MODDIR/chargeboost.pid"
STATE_FILE="$MODDIR/chargeboost.state"
SESSION_FILE="$MODDIR/charge_session.state"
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
LAST_REARM_LOG=0
LAST_BYPASS_APPLIED=""
LAST_BYPASS_ERR=""
BYPASS_RELEASE_SINCE=0
BYPASS_CLEAR_TS=0
BYPASS_STALE_LOGGED=0
LAST_GAME_POLL=0
LAST_GAME_STATE="0"
LAST_CONFIG_SIG=""
WAIT_FIFO=""
WAIT_WRITER=""
USE_BUILTIN_WAIT=0

# -------- charging-session statistics (persisted across daemon restarts) --------
# All SESS_* vars below are also the on-disk keys (root-only module dir).
SESS_STATUS=none
SESS_START_TS=0
SESS_END_TS=0
SESS_UPDATED_TS=0
SESS_SAMPLES=0
SESS_DURATION_S=0
SESS_SOC_START=0
SESS_SOC_LAST=0
SESS_TYPE=""
SESS_USB_ENERGY_MWS=0
SESS_BAT_ENERGY_MWS=0
SESS_CHARGE_MAS=0
SESS_PIN_PEAK_MW=0
SESS_PBAT_PEAK_MW=0
SESS_PEAK_SOC=0
SESS_PEAK_BTEMP=0
SESS_PEAK_TS=0
SESS_LAST_TS=0
SESS_LAST_PIN_MW=0
SESS_LAST_PBAT_MW=0
SESS_LAST_BI_UA=0
SESS_IDLE_TICKS=0

log() { printf '%s %s\n' "$(date '+%m-%d %H:%M:%S')" "$*" >> "$LOG"; rotate_log; }

rotate_log() {
  [ -f "$LOG" ] || return 0
  size=$(wc -c < "$LOG" 2>/dev/null)
  case "$size" in ''|*[!0-9]*) return 0 ;; esac
  if [ "$size" -gt 131072 ]; then
    tail -n 200 "$LOG" > "$LOG.tmp" 2>/dev/null && mv "$LOG.tmp" "$LOG"
  fi
}

# Forkless wait via a shell-builtin timed read on a FIFO kept open by one
# long-lived sleep writer. Removes per-tick fork/exec of /system/bin/sleep.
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
  WAIT_FIFO="$MODDIR/.chargeboost.$$.fifo"
  rm -f "$WAIT_FIFO"
  if mkfifo "$WAIT_FIFO" 2>/dev/null; then
    /system/bin/sleep 2147483647 > "$WAIT_FIFO" 2>/dev/null &
    WAIT_WRITER=$!
    if exec 3< "$WAIT_FIFO" 2>/dev/null; then USE_BUILTIN_WAIT=1; else WAIT_WRITER=""; fi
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
  # Fail safe: a missing/unreadable/broken config never arms the override.
  ENABLE=0
  MODE=manual
  FCC_MA=6000
  SAFETY_TEMP_C=48
  SAFETY_RESUME_C=44
  HEARTBEAT_SEC=0
  SOC_SAFE_START=90
  SOC_SAFE_MA=2500
  AUTO_STAGES="$DEFAULT_AUTO_STAGES"
  BYPASS_MODE=off
  if [ -r "$CONF" ]; then
    # Parse known KEY=value lines without executing the file (a malformed edit
    # cannot run shell code or abort the daemon). Missing/broken -> ENABLE=0.
    _cfg_bad=0
    while IFS= read -r _line || [ -n "$_line" ]; do
      case "$_line" in ''|'#'*) continue ;; esac
      case "$_line" in *=*) ;; *) _cfg_bad=1; continue ;; esac
      _k=${_line%%=*}
      _v=${_line#*=}
      case "$_v" in \"*\") _v=${_v#\"}; _v=${_v%\"} ;; esac
      case "$_k" in
        ENABLE) ENABLE=$_v ;;
        MODE) MODE=$_v ;;
        FCC_MA) FCC_MA=$_v ;;
        AUTO_STAGES) AUTO_STAGES=$_v ;;
        BYPASS_MODE) BYPASS_MODE=$_v ;;
        SAFETY_TEMP_C) SAFETY_TEMP_C=$_v ;;
        SAFETY_RESUME_C) SAFETY_RESUME_C=$_v ;;
        HEARTBEAT_SEC) HEARTBEAT_SEC=$_v ;;
        SOC_SAFE_START) SOC_SAFE_START=$_v ;;
        SOC_SAFE_MA) SOC_SAFE_MA=$_v ;;
        *) ;; # ignore unknown future keys
      esac
    done < "$CONF"
    [ "$_cfg_bad" = "1" ] && ENABLE=0
  fi

  case "$ENABLE" in 1) ;; *) ENABLE=0 ;; esac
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

  # Manual-mode full-charge guard: above SOC_SAFE_START never request more than
  # SOC_SAFE_MA. Set SOC_SAFE_MA=0 to disable; auto mode keeps its own stages.
  is_uint "$SOC_SAFE_START" || SOC_SAFE_START=90
  [ "$SOC_SAFE_START" -lt 50 ] && SOC_SAFE_START=50
  [ "$SOC_SAFE_START" -gt 100 ] && SOC_SAFE_START=100
  is_uint "$SOC_SAFE_MA" || SOC_SAFE_MA=2500
  if [ "$SOC_SAFE_MA" != "0" ]; then
    [ "$SOC_SAFE_MA" -lt 500 ] && SOC_SAFE_MA=500
    [ "$SOC_SAFE_MA" -gt 9800 ] && SOC_SAFE_MA=9800
  fi

  case "$AUTO_STAGES" in
    ''|*[!0-9:,]*) AUTO_STAGES="$DEFAULT_AUTO_STAGES" ;;
  esac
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

compute_target() {
  _ct_soc="$1"
  if [ "$MODE" = "auto" ]; then
    TARGET_MA=$(auto_target "$_ct_soc")
  else
    TARGET_MA=$FCC_MA
    if [ "$SOC_SAFE_MA" -gt 0 ] && [ "$_ct_soc" -ge "$SOC_SAFE_START" ] && [ "$TARGET_MA" -gt "$SOC_SAFE_MA" ]; then
      TARGET_MA=$SOC_SAFE_MA
    fi
  fi
}

charger_eligible() {
  [ "$online" = "1" ] && [ "$status" = "Charging" ] && [ -n "$rtype" ] || return 1
  # v1.7.4: no charger-type whitelist. Any real wired charger is accepted
  # (PD_PPS, PD, DCP, QC, ...). Data-only SDP and unknown/empty placeholders
  # are not real chargers and are excluded. Old ALLOWED_TYPES config is ignored.
  case "$rtype" in
    SDP|Unknown|'') return 1 ;;
  esac
  return 0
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

load_session() {
  if [ -f "$SESSION_FILE" ]; then
    # This file is written only by this daemon in the root module directory.
    . "$SESSION_FILE" 2>/dev/null || true
  fi
  case "$SESS_STATUS" in active|ended) ;; *) SESS_STATUS=none ;; esac
  for v in SESS_START_TS SESS_END_TS SESS_UPDATED_TS SESS_SAMPLES SESS_DURATION_S SESS_SOC_START SESS_SOC_LAST \
           SESS_USB_ENERGY_MWS SESS_BAT_ENERGY_MWS SESS_CHARGE_MAS SESS_PIN_PEAK_MW SESS_PBAT_PEAK_MW \
           SESS_PEAK_SOC SESS_PEAK_BTEMP SESS_PEAK_TS SESS_LAST_TS SESS_LAST_PIN_MW SESS_LAST_PBAT_MW SESS_IDLE_TICKS; do
    eval "is_uint \"\$$v\" || $v=0"
  done
  case "$SESS_LAST_BI_UA" in ''|*[!0-9-]*) SESS_LAST_BI_UA=0 ;; esac
}

save_session() {
  {
    printf 'SESS_STATUS=%s\n' "$SESS_STATUS"
    printf 'SESS_START_TS=%s\n' "$SESS_START_TS"
    printf 'SESS_END_TS=%s\n' "$SESS_END_TS"
    printf 'SESS_UPDATED_TS=%s\n' "$SESS_UPDATED_TS"
    printf 'SESS_SAMPLES=%s\n' "$SESS_SAMPLES"
    printf 'SESS_DURATION_S=%s\n' "$SESS_DURATION_S"
    printf 'SESS_SOC_START=%s\n' "$SESS_SOC_START"
    printf 'SESS_SOC_LAST=%s\n' "$SESS_SOC_LAST"
    printf 'SESS_TYPE=%s\n' "$SESS_TYPE"
    printf 'SESS_USB_ENERGY_MWS=%s\n' "$SESS_USB_ENERGY_MWS"
    printf 'SESS_BAT_ENERGY_MWS=%s\n' "$SESS_BAT_ENERGY_MWS"
    printf 'SESS_CHARGE_MAS=%s\n' "$SESS_CHARGE_MAS"
    printf 'SESS_PIN_PEAK_MW=%s\n' "$SESS_PIN_PEAK_MW"
    printf 'SESS_PBAT_PEAK_MW=%s\n' "$SESS_PBAT_PEAK_MW"
    printf 'SESS_PEAK_SOC=%s\n' "$SESS_PEAK_SOC"
    printf 'SESS_PEAK_BTEMP=%s\n' "$SESS_PEAK_BTEMP"
    printf 'SESS_PEAK_TS=%s\n' "$SESS_PEAK_TS"
    printf 'SESS_LAST_TS=%s\n' "$SESS_LAST_TS"
    printf 'SESS_LAST_PIN_MW=%s\n' "$SESS_LAST_PIN_MW"
    printf 'SESS_LAST_PBAT_MW=%s\n' "$SESS_LAST_PBAT_MW"
    printf 'SESS_LAST_BI_UA=%s\n' "$SESS_LAST_BI_UA"
    printf 'SESS_IDLE_TICKS=%s\n' "$SESS_IDLE_TICKS"
  } > "$SESSION_FILE.tmp" 2>/dev/null && mv "$SESSION_FILE.tmp" "$SESSION_FILE" 2>/dev/null
  chmod 644 "$SESSION_FILE" 2>/dev/null
}

# Called once per charge loop with the current epoch seconds. Samples real power,
# integrates USB-input and battery-side energy, and persists a single "current or
# most recent" charging session. PC SDP connections are deliberately ignored.
session_tick() {
  _now="$1"
  # Builtin `read` avoids forking `cat` every second (standby power).
  s_online=
  read -r s_online < "$PS/usb/online" 2>/dev/null || s_online=
  s_bstatus=
  read -r s_bstatus < "$PS/battery/status" 2>/dev/null || s_bstatus=
  s_rtype=
  read -r s_rtype < /sys/class/qcom-battery/usb_real_type 2>/dev/null || s_rtype=
  s_bypass=
  read -r s_bypass < "$C/game_bypass_charge_flag" 2>/dev/null || s_bypass=
  # Cheap values already read above; reused by the main loop so idle polling
  # does not spawn duplicate `cat` processes.
  CUR_ONLINE=$s_online
  CUR_STATUS=$s_bstatus
  CUR_RTYPE=$s_rtype
  CUR_BYPASS_FLAG=$s_bypass
  s_active=0
  if [ "$s_online" = "1" ]; then
    case "$s_rtype" in
      SDP|Unknown|'') ;;
      *)
        # A native bypass flag only means "we are bypass charging" when the
        # module's current policy actually allows bypass. In off mode (or auto
        # with no detected game) a stale native flag must not keep the session
        # permanently active (v1.7.4).
        s_bypass_active=0
        if [ "$s_bypass" = "1" ]; then
          case "$BYPASS_MODE" in
            on) s_bypass_active=1 ;;
            auto) [ "$LAST_GAME_STATE" = "1" ] && s_bypass_active=1 ;;
          esac
        fi
        if [ "$s_bstatus" = "Charging" ] || [ "$s_bypass_active" = "1" ]; then s_active=1; fi
        ;;
    esac
  fi

  # In idle/unplugged state `_now` is intentionally empty to avoid forking
  # `date` every wake. Only an active session (or the tick that finalizes it)
  # needs the epoch timestamp.
  if [ -z "$_now" ] && { [ "$s_active" = "1" ] || [ "$SESS_STATUS" = "active" ]; }; then
    _now=$(date +%s)
  fi

  if [ "$s_active" = "1" ]; then
    s_soc=; read -r s_soc < "$PS/battery/capacity" 2>/dev/null || s_soc=; is_uint "$s_soc" || s_soc=0
    s_btemp=; read -r s_btemp < "$C/main_batt_temp" 2>/dev/null || s_btemp=; is_sint "$s_btemp" || s_btemp=0
    s_uv=; read -r s_uv < "$PS/usb/voltage_now" 2>/dev/null || s_uv=; is_uint "$s_uv" || s_uv=0
    s_ui=; read -r s_ui < "$PS/usb/current_now" 2>/dev/null || s_ui=; is_uint "$s_ui" || s_ui=0
    s_bv=; read -r s_bv < "$PS/battery/voltage_now" 2>/dev/null || s_bv=; is_uint "$s_bv" || s_bv=0
    s_bi=; read -r s_bi < "$PS/battery/current_now" 2>/dev/null || s_bi=
    case "$s_bi" in ''|*[!0-9-]*) s_bi=0 ;; esac
    s_pin=$(((s_uv / 1000) * (s_ui / 1000) / 1000))
    s_pbat=$((-(s_bi / 1000) * (s_bv / 1000) / 1000))
    [ "$s_pin" -lt 0 ] && s_pin=0
    [ "$s_pbat" -lt 0 ] && s_pbat=0

    if [ "$SESS_STATUS" != "active" ]; then
      SESS_STATUS=active
      SESS_START_TS=$_now
      SESS_END_TS=0
      SESS_UPDATED_TS=$_now
      SESS_SAMPLES=1
      SESS_DURATION_S=0
      SESS_SOC_START=$s_soc
      SESS_SOC_LAST=$s_soc
      SESS_TYPE=$s_rtype
      SESS_USB_ENERGY_MWS=0
      SESS_BAT_ENERGY_MWS=0
      SESS_CHARGE_MAS=0
      SESS_PIN_PEAK_MW=$s_pin
      SESS_PBAT_PEAK_MW=$s_pbat
      SESS_PEAK_SOC=$s_soc
      SESS_PEAK_BTEMP=$s_btemp
      SESS_PEAK_TS=$_now
      SESS_LAST_TS=$_now
      SESS_LAST_PIN_MW=$s_pin
      SESS_LAST_PBAT_MW=$s_pbat
      SESS_LAST_BI_UA=$s_bi
      SESS_IDLE_TICKS=0
      save_session
      log "charge session started: soc=${s_soc}% type=${s_rtype} pin=${s_pin}mW pbat=${s_pbat}mW"
    else
      SESS_DURATION_S=$((_now - SESS_START_TS))
      s_dt=$((_now - SESS_LAST_TS))
      # Integrate over time using the previous sample for the interval that just
      # elapsed. Gaps >30s (daemon stopped/suspended) are not counted as energy.
      if [ "$s_dt" -gt 0 ] && [ "$s_dt" -le 30 ]; then
        SESS_USB_ENERGY_MWS=$((SESS_USB_ENERGY_MWS + SESS_LAST_PIN_MW * s_dt))
        SESS_BAT_ENERGY_MWS=$((SESS_BAT_ENERGY_MWS + SESS_LAST_PBAT_MW * s_dt))
        if [ "$SESS_LAST_BI_UA" -lt 0 ]; then
          SESS_CHARGE_MAS=$((SESS_CHARGE_MAS + (-SESS_LAST_BI_UA / 1000) * s_dt))
        fi
      fi
      s_save=0
      if [ "$s_pin" -gt "$SESS_PIN_PEAK_MW" ]; then
        SESS_PIN_PEAK_MW=$s_pin
        SESS_PEAK_SOC=$s_soc
        SESS_PEAK_BTEMP=$s_btemp
        SESS_PEAK_TS=$_now
        s_save=1
      fi
      if [ "$s_pbat" -gt "$SESS_PBAT_PEAK_MW" ]; then SESS_PBAT_PEAK_MW=$s_pbat; s_save=1; fi
      SESS_SAMPLES=$((SESS_SAMPLES + 1))
      SESS_SOC_LAST=$s_soc
      SESS_LAST_TS=$_now
      SESS_LAST_PIN_MW=$s_pin
      SESS_LAST_PBAT_MW=$s_pbat
      SESS_LAST_BI_UA=$s_bi
      SESS_IDLE_TICKS=0
      if [ "$s_save" = "1" ] || [ $((_now - SESS_UPDATED_TS)) -ge 2 ]; then
        SESS_UPDATED_TS=$_now
        save_session
      fi
    fi
  else
    if [ "$SESS_STATUS" = "active" ]; then
      s_dt=$((_now - SESS_LAST_TS))
      # Same charger still online but status briefly leaves Charging (e.g. the
      # stock 50% resistance pulse / protocol re-handshake): bridge up to 5s.
      s_grace=0
      if [ "$s_online" = "1" ] && [ "$s_rtype" = "$SESS_TYPE" ] && [ "$s_rtype" != "SDP" ] && [ "$s_rtype" != "Unknown" ] && [ -n "$s_rtype" ]; then
        s_grace=1
      fi
      if [ "$s_grace" = "1" ] && [ "$SESS_IDLE_TICKS" -lt 5 ]; then
        SESS_IDLE_TICKS=$((SESS_IDLE_TICKS + 1))
        if [ "$s_dt" -gt 0 ] && [ "$s_dt" -le 30 ]; then
          SESS_USB_ENERGY_MWS=$((SESS_USB_ENERGY_MWS + SESS_LAST_PIN_MW * s_dt))
          SESS_BAT_ENERGY_MWS=$((SESS_BAT_ENERGY_MWS + SESS_LAST_PBAT_MW * s_dt))
          if [ "$SESS_LAST_BI_UA" -lt 0 ]; then
            SESS_CHARGE_MAS=$((SESS_CHARGE_MAS + (-SESS_LAST_BI_UA / 1000) * s_dt))
          fi
        fi
        SESS_DURATION_S=$((_now - SESS_START_TS))
        SESS_LAST_TS=$_now
        SESS_UPDATED_TS=$_now
        save_session
      else
        if [ "$s_dt" -gt 0 ] && [ "$s_dt" -le 30 ]; then
          SESS_USB_ENERGY_MWS=$((SESS_USB_ENERGY_MWS + SESS_LAST_PIN_MW * s_dt))
          SESS_BAT_ENERGY_MWS=$((SESS_BAT_ENERGY_MWS + SESS_LAST_PBAT_MW * s_dt))
          if [ "$SESS_LAST_BI_UA" -lt 0 ]; then
            SESS_CHARGE_MAS=$((SESS_CHARGE_MAS + (-SESS_LAST_BI_UA / 1000) * s_dt))
          fi
        fi
      s_soc=; read -r s_soc < "$PS/battery/capacity" 2>/dev/null || s_soc=; is_uint "$s_soc" && SESS_SOC_LAST=$s_soc
        SESS_DURATION_S=$((_now - SESS_START_TS))
        [ "$SESS_DURATION_S" -lt 1 ] && SESS_DURATION_S=1
        SESS_END_TS=$_now
        SESS_STATUS=ended
        SESS_UPDATED_TS=$_now
        save_session
        s_avg_u=$((SESS_USB_ENERGY_MWS / SESS_DURATION_S))
        s_avg_b=$((SESS_BAT_ENERGY_MWS / SESS_DURATION_S))
        s_eu=$((SESS_USB_ENERGY_MWS / 3600))
        s_eb=$((SESS_BAT_ENERGY_MWS / 3600))
        s_mah=$((SESS_CHARGE_MAS / 3600))
        log "charge session ended: duration=${SESS_DURATION_S}s soc=${SESS_SOC_START}%->${SESS_SOC_LAST}% avg_in=${s_avg_u}mW peak_in=${SESS_PIN_PEAK_MW}mW avg_bat=${s_avg_b}mW peak_bat=${SESS_PBAT_PEAK_MW}mW energy_in=${s_eu}mWh energy_bat=${s_eb}mWh net_charge=${s_mah}mAh"
      fi
    fi
  fi
}

cleanup() {
  [ "$CLEANED" = "1" ] && return 0
  CLEANED=1
  [ -n "$WAIT_WRITER" ] && kill "$WAIT_WRITER" 2>/dev/null
  [ -n "$WAIT_FIFO" ] && rm -f "$WAIT_FIFO" 2>/dev/null
  exec 3<&- 2>/dev/null
  if [ "$FORCE_ACTIVE" = "1" ]; then
    echo 0 > "$VOTE/force_active" 2>/dev/null
    log "daemon stop: override released (force_active=0)"
  fi
  if [ "$LAST_BYPASS_APPLIED" = "1" ]; then
    settings put secure settings_battery_charge_director 0 2>/dev/null
    settings put secure settings_battery_charge_director_game_cube 0 2>/dev/null
    settings put secure gamecube_force_bypass_mode 0 2>/dev/null
    log "daemon stop: native direct_charge restored to 0"
  fi
  [ "$CURRENT_STATE" = "error" ] || set_state stopped
  # Only remove the PID file if it is still ours. A new daemon may already
  # have replaced it after a fast service restart; an orphan cleanup must not
  # delete the new daemon's PID file (that caused duplicate daemons).
  if [ -f "$PIDFILE" ] && [ "$(cat "$PIDFILE" 2>/dev/null)" = "$$" ]; then
    rm -f "$PIDFILE" 2>/dev/null
  fi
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
  log "daemon v1.7.4 started (event-only logs; optional hb=${HEARTBEAT_SEC}s): ENABLE=$ENABLE MODE=$MODE FCC_MA=$FCC_MA charger_policy=all_real(sdp/unknown excluded) safety=${SAFETY_TEMP_C}C/${SAFETY_RESUME_C}C bypass=$BYPASS_MODE stages=[$AUTO_STAGES]"

# A previous instance may have been killed hard while force_active=1.
if [ "$(cat "$VOTE/force_active" 2>/dev/null)" != "0" ]; then
  echo 0 > "$VOTE/force_active" 2>/dev/null
  log "startup: cleared stale force_active"
fi

load_session
if [ "$SESS_STATUS" = "active" ]; then
  log "charge session resumed across daemon restart (start_ts=$SESS_START_TS samples=$SESS_SAMPLES)"
fi
setup_wait

while :; do
  load_config

  cfg_sig="$ENABLE|$MODE|$FCC_MA|$AUTO_STAGES|$BYPASS_MODE|$SAFETY_TEMP_C|$SAFETY_RESUME_C|$HEARTBEAT_SEC|$SOC_SAFE_START|$SOC_SAFE_MA"
  if [ "$cfg_sig" != "$LAST_CONFIG_SIG" ]; then
    if [ -n "$LAST_CONFIG_SIG" ]; then
      log "config reload: ENABLE=$ENABLE MODE=$MODE FCC_MA=$FCC_MA BYPASS=$BYPASS_MODE safety=${SAFETY_TEMP_C}/${SAFETY_RESUME_C} hb=${HEARTBEAT_SEC} stages=[$AUTO_STAGES] safe_cap=${SOC_SAFE_START}/${SOC_SAFE_MA}"
    fi
    LAST_CONFIG_SIG=$cfg_sig
  fi

  # Always-on charging statistics (works even while bypass/disabled; no user switch).
  session_tick ""

  # -------- charger-gated low-power standby (v1.4.2) --------
  # While unplugged (or on a PC SDP data port) suspend the full charging/bypass
  # loop. Only this shell wakes every 4s, reads a few sysfs values with the
  # builtin `read`, then sleeps again: no cat/settings/thermalservice forks.
  # A real charger is picked up within ~4s and the full control loop resumes.
  charger_ok=0
  if [ "$CUR_ONLINE" = "1" ]; then
    case "$CUR_RTYPE" in
      SDP|Unknown|'') ;;
      *) charger_ok=1 ;;
    esac
  fi
  if [ "$charger_ok" != "1" ]; then
    if [ "$FORCE_ACTIVE" = "1" ]; then
      release_override
      log "release: charger unplugged/not eligible (type=$CUR_RTYPE online=$CUR_ONLINE status=$CUR_STATUS)"
    fi
    HOT_LOCK=0
    LAST_GAME_STATE="0"
    LAST_GAME_POLL=0
    # Keep the native bypass setting consistent without polling game mode.
    # BYPASS_MODE=on may be armed while unplugged; auto is off without a game.
    idle_bypass=0
    [ "$BYPASS_MODE" = "on" ] && idle_bypass=1
    if [ "$idle_bypass" != "$LAST_BYPASS_APPLIED" ]; then
      perr=$(settings put secure settings_battery_charge_director "$idle_bypass" 2>&1)
      prc=$?
      perr2=$(settings put secure settings_battery_charge_director_game_cube "$idle_bypass" 2>&1)
      prc2=$?
      if [ "$idle_bypass" = "0" ]; then
        settings put secure gamecube_force_bypass_mode 0 2>/dev/null
      fi
      if [ "$prc" = "0" ] && [ "$prc2" = "0" ]; then
        LAST_BYPASS_APPLIED=$idle_bypass
        LAST_BYPASS_ERR=""
        log "BYPASS idle mode=$BYPASS_MODE -> native direct_charge=$idle_bypass director_game_cube=$idle_bypass"
      elif [ "$LAST_BYPASS_ERR" != "$idle_bypass" ]; then
        LAST_BYPASS_ERR=$idle_bypass
        log "ERROR: native direct_charge setting failed rc=$prc/$prc2 [$perr] [$perr2]"
      fi
    fi
    if [ "$ENABLE" != "1" ]; then set_state disabled; else set_state idle; fi
    wait_secs 4
    continue
  fi

  # Real charger attached: only now do we pay for epoch time and the full loop.
  now=$(date +%s)

  # -------- native vivo direct/bypass charging: off / on / auto --------
  # Native control: secure settings_battery_charge_director.
  # Setting it makes vivo's BatteryDirectorService set
  # persist.vivo.game_bypass_charge_flag and cms_class/game_bypass_charge_flag.
  # While bypass is engaged we RELEASE our forced DCHG_FCC override so the
  # native GAME_BYPASS_CHARGE_EVENT path can power the system directly.
  game_mode=0
  if [ "$BYPASS_MODE" = "auto" ]; then
    # Game-mode detection is only useful while a real wired charger is attached.
    # In particular, an idle PC SDP connection must not spawn `settings` every 2s
    # on battery (standby drain). `settings` is the expensive part of this loop.
    game_probe=0
    if [ "$CUR_ONLINE" = "1" ]; then
      case "$CUR_RTYPE" in
        SDP|Unknown|'') ;;
        *) game_probe=1 ;;
      esac
    fi
    if [ "$game_probe" = "1" ]; then
      if [ $((now - LAST_GAME_POLL)) -ge 2 ]; then
        LAST_GAME_POLL=$now
        new_game=$(detect_game_mode)
        if [ "$new_game" != "$LAST_GAME_STATE" ]; then
          LAST_GAME_STATE=$new_game
          log "game mode detected -> $new_game"
        fi
      fi
    fi
    game_mode=$LAST_GAME_STATE
  fi
  bypass_desired=0
  [ "$BYPASS_MODE" = "on" ] && bypass_desired=1
  if [ "$BYPASS_MODE" = "auto" ] && [ "$game_mode" = "1" ]; then bypass_desired=1; fi
  bypass_flag=$(cat "$C/game_bypass_charge_flag" 2>/dev/null)
  case "$bypass_flag" in ''|*[!0-9]*) bypass_flag=0 ;; esac

  # A desired OFF must not be overridden forever by a stale native flag.
  # Start/clear the hardware release grace only when the desired state changes
  # or the flag actually falls back to 0.
  if [ "$bypass_desired" = "1" ] || [ "$bypass_flag" != "1" ]; then
    BYPASS_RELEASE_SINCE=0
    BYPASS_STALE_LOGGED=0
  fi
  bypass_write_needed=0
  [ "$bypass_desired" != "$LAST_BYPASS_APPLIED" ] && bypass_write_needed=1
  # While OFF and the native flag is still 1, re-assert the native OFF keys.
  # This catches both delayed clearing and another writer flipping the setting
  # back to 1. Rate-limited because each `settings` call is a Java process.
  if [ "$bypass_desired" = "0" ] && [ "$bypass_flag" = "1" ]; then
    bypass_clear_interval=2
    # After the 5s grace a flag that is still stuck is logged once as stale;
    # keep re-asserting OFF only every 30s (avoid Java settings every 2s).
    if [ "$BYPASS_RELEASE_SINCE" != "0" ] && [ $((now - BYPASS_RELEASE_SINCE)) -ge 5 ]; then
      bypass_clear_interval=30
    fi
    if [ $((now - BYPASS_CLEAR_TS)) -ge "$bypass_clear_interval" ]; then
      bypass_write_needed=1
    fi
  fi
  if [ "$bypass_write_needed" = "1" ]; then
    perr=$(settings put secure settings_battery_charge_director "$bypass_desired" 2>&1)
    prc=$?
    perr2=$(settings put secure settings_battery_charge_director_game_cube "$bypass_desired" 2>&1)
    prc2=$?
    if [ "$bypass_desired" = "0" ]; then
      # Independent game-cube force-bypass key seen on OriginOS; best-effort OFF.
      perr3=$(settings put secure gamecube_force_bypass_mode 0 2>&1)
      prc3=$?
    else
      perr3=""
      prc3=0
    fi
    if [ "$prc" = "0" ] && [ "$prc2" = "0" ]; then
      LAST_BYPASS_APPLIED=$bypass_desired
      LAST_BYPASS_ERR=""
      if [ "$bypass_desired" = "0" ]; then BYPASS_CLEAR_TS=$now; fi
      log "BYPASS mode=$BYPASS_MODE game=$game_mode -> native direct_charge=$bypass_desired director_game_cube=$bypass_desired"
    elif [ "$LAST_BYPASS_ERR" != "$bypass_desired" ]; then
      LAST_BYPASS_ERR=$bypass_desired
      log "ERROR: native direct_charge setting failed rc=$prc/$prc2 [$perr] [$perr2]"
    fi
  fi

  bypass_engaged=0
  if [ "$bypass_desired" = "1" ]; then
    bypass_engaged=1
  elif [ "$bypass_flag" = "1" ]; then
    if [ "$BYPASS_RELEASE_SINCE" = "0" ]; then
      BYPASS_RELEASE_SINCE=$now
      log "BYPASS release requested: mode=$BYPASS_MODE flag=$bypass_flag; waiting up to 5s for native flag to clear"
    fi
    if [ "$LAST_BYPASS_APPLIED" != "0" ]; then
      # We have not yet managed to write native OFF (e.g. settings service
      # still starting). Stay conservative and keep force released; never
      # treat the flag as stale before a successful director=0 write.
      bypass_engaged=1
    elif [ $((now - BYPASS_RELEASE_SINCE)) -lt 5 ]; then
      # Hardware is still unwinding; do not fight it with force_active yet.
      bypass_engaged=1
    elif [ "$BYPASS_STALE_LOGGED" = "0" ]; then
      log "WARN: native bypass flag stayed=1 after director=0 for 5s; mode=$BYPASS_MODE desired=0 -> treating flag as stale, resuming charge control"
      BYPASS_STALE_LOGGED=1
    fi
  fi
  if [ "$bypass_engaged" = "1" ]; then
    if [ "$FORCE_ACTIVE" = "1" ]; then
      release_override
      log "BYPASS engaged: released forced charging current (native direct power takes over)"
    fi
    HOT_LOCK=0
    if [ "$CURRENT_STATE" != "bypass" ] && [ "$CURRENT_STATE" != "bypass_wait" ]; then
      log "BYPASS state: mode=$BYPASS_MODE game=$game_mode flag=$bypass_flag desired=$bypass_desired"
    fi
    if [ "$bypass_flag" = "1" ]; then set_state bypass; else set_state bypass_wait; fi
    wait_secs 1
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
    wait_secs 1
    continue
  fi

  online=$CUR_ONLINE
  status=$CUR_STATUS
  rtype=$CUR_RTYPE
  soc=$(cat "$PS/battery/capacity" 2>/dev/null)
  is_uint "$soc" || soc=0
  btemp=$(cat "$C/main_batt_temp" 2>/dev/null)
  is_sint "$btemp" || btemp=$(cat "$PS/battery/temp" 2>/dev/null)
  is_sint "$btemp" || btemp=0

  compute_target "$soc"

  eligible=0
  if charger_eligible; then eligible=1; fi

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
          wait_secs 5
        fi
      fi
    else
      HOT_LOCK=0
      set_state idle
    fi
  fi

  # Verify the kernel/debugfs override was not cleared or rewritten by stock
  # thermal voting. If so, re-apply target/active immediately (event-log REARM,
  # throttled to one line per 60s). Never re-arm after unplug/safety release.
  if [ "$FORCE_ACTIVE" = "1" ] && [ "$eligible" = "1" ]; then
    rearm_ok=1
    if [ -n "$SAFETY_HI" ] && [ "$btemp" -ge "$SAFETY_HI" ]; then rearm_ok=0; fi
    if [ "$rearm_ok" = "1" ]; then
      fa=; read -r fa < "$VOTE/force_active" 2>/dev/null || fa=
      fv=; read -r fv < "$VOTE/force_val" 2>/dev/null || fv=
      if [ "$fa" != "1" ] || [ "$fv" != "$TARGET_MA" ]; then
        echo "$TARGET_MA" > "$VOTE/force_val" 2>/dev/null
        echo 1 > "$VOTE/force_active" 2>/dev/null
        fa2=; read -r fa2 < "$VOTE/force_active" 2>/dev/null || fa2=
        fv2=; read -r fv2 < "$VOTE/force_val" 2>/dev/null || fv2=
        if [ "$fa2" = "1" ] && [ "$fv2" = "$TARGET_MA" ]; then
          APPLIED_MA=$TARGET_MA
          if [ $((now - LAST_REARM_LOG)) -ge 60 ]; then
            log "REARM: override was cleared/changed (was active=$fa val=$fv) -> target=${TARGET_MA}mA"
            LAST_REARM_LOG=$now
          fi
          set_state forced
        else
          release_override
          if [ $((now - LAST_REARM_LOG)) -ge 60 ]; then
            log "ERROR: REARM failed (force_active=$fa2 force_val=$fv2 target=$TARGET_MA)"
            LAST_REARM_LOG=$now
          fi
          set_state error
        fi
      fi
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

  wait_secs 1
done
