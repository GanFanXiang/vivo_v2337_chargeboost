#!/system/bin/sh
# chargeboostctl.sh - root backend for the vivo V2337A charge-boost WebUI.
# Author: FuXiang / 二改ExtremeGT
#
# Commands:
#   status                 print key=value lines consumed by webroot/index.html
#   set <mA>               switch to MANUAL mode and set target battery current (500..9800)
#   set_auto <csv>         switch to AUTO mode and replace the SOC stage table
#                          csv = "startSOC:targetmA,..." e.g. "0:4500,20:5500,40:6000"
#   set_bypass <off|on|auto>  native vivo direct/bypass charging three-state switch
#   set_safety <hiC> <resumeC>  set battery-temperature safety guard (35..55 / 30..hi-1)
#   enable | disable       set ENABLE=1 / ENABLE=0
#
# Only numeric / colon / comma values are accepted. The running daemon reloads
# config.conf every second, so successful changes take effect within ~1s.

MODDIR=${MODDIR:-$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)}
[ -n "$MODDIR" ] || MODDIR=/data/adb/modules/vivo_v2337_chargeboost

CONF="$MODDIR/config.conf"
LOG="$MODDIR/chargeboost.log"
PIDFILE="$MODDIR/chargeboost.pid"
STATE_FILE="$MODDIR/chargeboost.state"
SESSION_FILE="$MODDIR/charge_session.state"
PS=/sys/class/power_supply
BY=/sys/class/power_supply/battery
DBG_ROOT=/sys/kernel/debug
VOTE=""

is_uint() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; return 0; }

pid_is_charge() {
  _p="$1"
  case "$_p" in ''|*[!0-9]*) return 1 ;; esac
  _cl=$(tr '\0' ' ' < "/proc/$_p/cmdline" 2>/dev/null)
  case "$_cl" in
    *"$MODDIR/bin/chargeboostd.sh"*) return 0 ;;
  esac
  return 1
}

# Find the pmic-votable debugfs interface (mount debugfs if the daemon has not).
find_voter() {
  for d in "$DBG_ROOT" /sys/kernel/debug /data/local/tmp/chargeboost_dbg; do
    if [ -f "$d/pmic-votable/DCHG_FCC/force_active" ]; then
      VOTE="$d/pmic-votable/DCHG_FCC"
      return 0
    fi
  done
  for d in "$DBG_ROOT" /sys/kernel/debug /data/local/tmp/chargeboost_dbg; do
    [ -d "$d" ] || mkdir -p "$d" 2>/dev/null
    mount -t debugfs debugfs "$d" 2>/dev/null
    if [ -f "$d/pmic-votable/DCHG_FCC/force_active" ]; then
      VOTE="$d/pmic-votable/DCHG_FCC"
      return 0
    fi
  done
  return 1
}

# Replace or append a config line atomically. Value must be already formatted
# (numeric values are passed raw; AUTO_STAGES is passed including its quotes).
set_conf_raw() {
  key="$1"
  value="$2"
  tmp="$CONF.tmp.$$"
  if grep -q "^$key=" "$CONF" 2>/dev/null; then
    sed "s|^$key=.*|$key=$value|" "$CONF" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  else
    cat "$CONF" > "$tmp" 2>/dev/null || : > "$tmp"
    printf '%s=%s\n' "$key" "$value" >> "$tmp"
  fi
  mv "$tmp" "$CONF" || { rm -f "$tmp"; return 1; }
  chmod 644 "$CONF" 2>/dev/null
  return 0
}

emit() { printf '%s=%s\n' "$1" "$2"; }

fail() {
  printf 'error=%s\n' "$*" >&2
  exit 2
}

load_cfg() {
  ENABLE=0
  MODE=manual
  FCC_MA=6000
  SAFETY_TEMP_C=48
  SAFETY_RESUME_C=44
  HEARTBEAT_SEC=0
  SOC_SAFE_START=90
  SOC_SAFE_MA=2500
  AUTO_STAGES="0:4500,20:5500,40:6000,60:5000,75:4000,90:2500"
  BYPASS_MODE=off
  # Same non-executing parser as chargeboostd.sh. Never source config as shell
  # code: malformed config must not run commands or crash the WebUI backend.
  if [ -r "$CONF" ]; then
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
        *) ;; # ignore unknown / legacy keys (ALLOWED_TYPES is obsolete)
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
  is_uint "$HEARTBEAT_SEC" || HEARTBEAT_SEC=0
  if [ "$HEARTBEAT_SEC" -gt 0 ] && [ "$HEARTBEAT_SEC" -lt 5 ]; then HEARTBEAT_SEC=5; fi
  is_uint "$SOC_SAFE_START" || SOC_SAFE_START=90
  [ "$SOC_SAFE_START" -lt 50 ] && SOC_SAFE_START=50
  [ "$SOC_SAFE_START" -gt 100 ] && SOC_SAFE_START=100
  is_uint "$SOC_SAFE_MA" || SOC_SAFE_MA=2500
  if [ "$SOC_SAFE_MA" != "0" ]; then
    [ "$SOC_SAFE_MA" -lt 500 ] && SOC_SAFE_MA=500
    [ "$SOC_SAFE_MA" -gt 9800 ] && SOC_SAFE_MA=9800
  fi
  case "$AUTO_STAGES" in
    ''|*[!0-9:,]*) AUTO_STAGES="0:4500,20:5500,40:6000,60:5000,75:4000,90:2500" ;;
  esac
}

detect_game_mode() {
  g1=$(settings get secure is_game_mode 2>/dev/null | tr -d '\r\n')
  g2=$(settings get system is_game_mode 2>/dev/null | tr -d '\r\n')
  gp=$(settings get secure current_game_package 2>/dev/null | tr -d '\r\n')
  if [ "$g1" = "1" ] || [ "$g2" = "1" ]; then printf '1'; return 0; fi
  if [ -n "$gp" ] && [ "$gp" != "null" ] && [ "$gp" != "0" ]; then printf '1'; return 0; fi
  printf '0'
}

cmd_status() {
  find_voter >/dev/null 2>&1 || true
  load_cfg
  VERSION=$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null | head -n 1)
  AUTHOR=$(sed -n 's/^author=//p' "$MODDIR/module.prop" 2>/dev/null | head -n 1)

  pid=""
  [ -f "$PIDFILE" ] && pid=$(cat "$PIDFILE" 2>/dev/null)
  running=0
  case "$pid" in
    ''|*[!0-9]*) pid="" ;;
    *) pid_is_charge "$pid" && running=1 || pid="" ;;
  esac

  state=stopped
  state_since=""
  if [ -f "$STATE_FILE" ]; then
    s=$(grep -m1 '^state=' "$STATE_FILE" 2>/dev/null | cut -d= -f2-)
    [ -n "$s" ] && state=$s
    state_since=$(grep -m1 '^since=' "$STATE_FILE" 2>/dev/null | cut -d= -f2-)
  fi

  usb_online=$(cat "$PS/usb/online" 2>/dev/null)
  usb_type=$(cat /sys/class/qcom-battery/usb_real_type 2>/dev/null)
  bat_status=$(cat "$BY/status" 2>/dev/null)
  capacity=$(cat "$BY/capacity" 2>/dev/null)
  uv=$(cat "$PS/usb/voltage_now" 2>/dev/null)
  ui=$(cat "$PS/usb/current_now" 2>/dev/null)
  bv=$(cat "$BY/voltage_now" 2>/dev/null)
  bi=$(cat "$BY/current_now" 2>/dev/null)
  btemp=$(cat /sys/class/cms_class/main_batt_temp 2>/dev/null)
  ptemp=$(cat /sys/class/cms_class/primary_board_temp 2>/dev/null)

  force_active=""
  force_val=""
  effective=""
  stock_fcc=""
  if [ -n "$VOTE" ]; then
    force_active=$(cat "$VOTE/force_active" 2>/dev/null)
    force_val=$(cat "$VOTE/force_val" 2>/dev/null)
    effective=$(grep -m1 'effective=' "$VOTE/status" 2>/dev/null | sed 's/^DCHG_FCC: //')
    stock_fcc=$(grep -m1 '^DCHG_FCC: USER_FCC_EVENT:' "$VOTE/status" 2>/dev/null | sed -n 's/.*v=\([0-9][0-9]*\).*/\1/p')
  fi
  last_log=$(tail -n 1 "$LOG" 2>/dev/null)

  # Charging-session statistics (live while charging; last session after unplug).
  SESS_STATUS=none
  SESS_START_TS=0; SESS_END_TS=0; SESS_SAMPLES=0; SESS_DURATION_S=0
  SESS_SOC_START=0; SESS_SOC_LAST=0; SESS_TYPE=""
  SESS_USB_ENERGY_MWS=0; SESS_BAT_ENERGY_MWS=0; SESS_CHARGE_MAS=0
  SESS_PIN_PEAK_MW=0; SESS_PBAT_PEAK_MW=0; SESS_PEAK_SOC=0; SESS_PEAK_BTEMP=0; SESS_PEAK_TS=0
  if [ -f "$SESSION_FILE" ]; then
    . "$SESSION_FILE" 2>/dev/null || true
  fi
  case "$SESS_STATUS" in active|ended) ;; *) SESS_STATUS=none ;; esac
  is_uint "$SESS_DURATION_S" || SESS_DURATION_S=0
  is_uint "$SESS_USB_ENERGY_MWS" || SESS_USB_ENERGY_MWS=0
  is_uint "$SESS_BAT_ENERGY_MWS" || SESS_BAT_ENERGY_MWS=0
  is_uint "$SESS_CHARGE_MAS" || SESS_CHARGE_MAS=0
  session_usb_avg_mw=0; session_bat_avg_mw=0
  if [ "$SESS_DURATION_S" -gt 0 ]; then
    session_usb_avg_mw=$((SESS_USB_ENERGY_MWS / SESS_DURATION_S))
    session_bat_avg_mw=$((SESS_BAT_ENERGY_MWS / SESS_DURATION_S))
  fi
  session_usb_energy_mwh=$((SESS_USB_ENERGY_MWS / 3600))
  session_bat_energy_mwh=$((SESS_BAT_ENERGY_MWS / 3600))
  session_charge_mah=$((SESS_CHARGE_MAS / 3600))

  native_director=$(settings get secure settings_battery_charge_director 2>/dev/null | tr -d '\r\n')
  native_game_cube=$(settings get secure settings_battery_charge_director_game_cube 2>/dev/null | tr -d '\r\n')
  bypass_flag=$(cat /sys/class/cms_class/game_bypass_charge_flag 2>/dev/null | tr -d '\r\n')
  bypass_prop=$(getprop persist.vivo.game_bypass_charge_flag 2>/dev/null)
  game_mode=$(detect_game_mode)
  game_package=$(settings get secure current_game_package 2>/dev/null | tr -d '\r\n')
  cycle_count=$(cat "$BY/cycle_count" 2>/dev/null | tr -d '\r\n')
  battery_soh=$(cat "$BY/soh" 2>/dev/null | tr -d '\r\n')
  battery_health=$(cat "$BY/health" 2>/dev/null | tr -d '\r\n')
  # Fuel-gauge full-charge capacity. On this V2337A battery/charge_full is
  # reported per cell in uAh (e.g. 2102000 -> 2102mAh/cell x2 = 4204mAh eq),
  # while firmware values above 3,000,000 are already whole-pack uAh. This is
  # the same normalization the original battctl UI uses for its estimate.
  charge_full_uah=$(cat "$BY/charge_full" 2>/dev/null | tr -d '\r\n')
  charge_full_design_uah=$(cat "$BY/charge_full_design" 2>/dev/null | tr -d '\r\n')
  is_uint "$charge_full_uah" || charge_full_uah=0
  is_uint "$charge_full_design_uah" || charge_full_design_uah=0
  battery_full_capacity_mah=0
  if [ "$charge_full_uah" -gt 0 ]; then
    if [ "$charge_full_uah" -le 3000000 ]; then
      battery_full_capacity_mah=$((charge_full_uah * 2 / 1000))
    else
      battery_full_capacity_mah=$((charge_full_uah / 1000))
    fi
  fi
  battery_design_capacity_mah=0
  if [ "$charge_full_design_uah" -gt 0 ]; then
    if [ "$charge_full_design_uah" -le 3000000 ]; then
      battery_design_capacity_mah=$((charge_full_design_uah * 2 / 1000))
    else
      battery_design_capacity_mah=$((charge_full_design_uah / 1000))
    fi
  fi

  emit version "$VERSION"
  emit author "$AUTHOR"
  emit enabled "$ENABLE"
  emit mode "$MODE"
  emit fcc_ma "$FCC_MA"
  emit auto_stages "$AUTO_STAGES"
  emit safety_temp_c "$SAFETY_TEMP_C"
  emit safety_resume_c "$SAFETY_RESUME_C"
  emit heartbeat_sec "$HEARTBEAT_SEC"
  emit soc_safe_start "$SOC_SAFE_START"
  emit soc_safe_ma "$SOC_SAFE_MA"
  emit charger_policy all_real
  emit bypass_mode "$BYPASS_MODE"
  emit native_director "$native_director"
  emit native_game_cube "$native_game_cube"
  emit bypass_flag "$bypass_flag"
  emit bypass_prop "$bypass_prop"
  emit game_mode "$game_mode"
  emit game_package "$game_package"
  emit daemon_pid "$pid"
  emit daemon_running "$running"
  emit state "$state"
  emit state_since "$state_since"
  emit usb_online "$usb_online"
  emit usb_real_type "$usb_type"
  emit battery_status "$bat_status"
  emit soc "$capacity"
  emit usb_voltage_uv "$uv"
  emit usb_current_ua "$ui"
  emit battery_voltage_uv "$bv"
  emit battery_current_ua "$bi"
  emit battery_temp_tenth "$btemp"
  emit board_temp_tenth "$ptemp"
  emit cycle_count "$cycle_count"
  emit battery_soh "$battery_soh"
  emit battery_health "$battery_health"
  emit battery_charge_full_uah "$charge_full_uah"
  emit battery_charge_full_design_uah "$charge_full_design_uah"
  emit battery_full_capacity_mah "$battery_full_capacity_mah"
  emit battery_design_capacity_mah "$battery_design_capacity_mah"
  emit force_active "$force_active"
  emit force_val "$force_val"
  emit effective "$effective"
  emit stock_fcc_ma "$stock_fcc"
  emit last_log "$last_log"
  emit session_state "$SESS_STATUS"
  emit session_start_ts "$SESS_START_TS"
  emit session_end_ts "$SESS_END_TS"
  emit session_duration_s "$SESS_DURATION_S"
  emit session_samples "$SESS_SAMPLES"
  emit session_type "$SESS_TYPE"
  emit session_soc_start "$SESS_SOC_START"
  emit session_soc_end "$SESS_SOC_LAST"
  emit session_usb_avg_mw "$session_usb_avg_mw"
  emit session_usb_peak_mw "$SESS_PIN_PEAK_MW"
  emit session_bat_avg_mw "$session_bat_avg_mw"
  emit session_bat_peak_mw "$SESS_PBAT_PEAK_MW"
  emit session_usb_energy_mwh "$session_usb_energy_mwh"
  emit session_bat_energy_mwh "$session_bat_energy_mwh"
  emit session_charge_mah "$session_charge_mah"
  emit session_peak_ts "$SESS_PEAK_TS"
  emit session_peak_soc "$SESS_PEAK_SOC"
  emit session_peak_btemp_tenth "$SESS_PEAK_BTEMP"
}

cmd_set_manual() {
  ma="$1"
  is_uint "$ma" || fail "电流必须是整数 mA"
  if [ "$ma" -lt 500 ] || [ "$ma" -gt 9800 ]; then
    fail "电流需在 500~9800 mA 范围内（本机 fchg 硬件上限 9800mA）"
  fi
  set_conf_raw MODE manual || fail "写入配置失败"
  set_conf_raw FCC_MA "$ma" || fail "写入配置失败"
  emit ok 1
  emit mode manual
  emit fcc_ma "$ma"
}

cmd_set_auto() {
  csv="$1"
  case "$csv" in
    ''|*[!0-9:,]*) fail "自动档阶段格式应为 起始电量:目标电流, ..." ;;
  esac
  oldifs=$IFS
  IFS=','
  prev=-1
  count=0
  norm=""
  for tok in $csv; do
    case "$tok" in
      *:*) ;;
      *) IFS=$oldifs; fail "阶段缺少冒号" ;;
    esac
    st=${tok%%:*}
    ma=${tok##*:}
    if ! is_uint "$st" || ! is_uint "$ma"; then IFS=$oldifs; fail "阶段值必须为整数"; fi
    if [ "$st" -lt 0 ] || [ "$st" -gt 99 ]; then IFS=$oldifs; fail "起始电量必须在 0~99%"; fi
    if [ "$st" -le "$prev" ]; then IFS=$oldifs; fail "起始电量必须严格递增且不重复"; fi
    if [ "$ma" -lt 500 ] || [ "$ma" -gt 9800 ]; then IFS=$oldifs; fail "电流需在 500~9800 mA"; fi
    prev=$st
    count=$((count + 1))
    [ -z "$norm" ] && norm="$tok" || norm="$norm,$tok"
  done
  IFS=$oldifs
  if [ "$count" -lt 1 ]; then fail "至少需要一个阶段"; fi
  if [ "$count" -gt 24 ]; then fail "阶段最多 24 个"; fi
  first=${norm%%,*}
  if [ "${first%%:*}" != "0" ]; then fail "第一个阶段必须从 0% 开始"; fi
  set_conf_raw MODE auto || fail "写入配置失败"
  set_conf_raw AUTO_STAGES "\"$norm\"" || fail "写入配置失败"
  emit ok 1
  emit mode auto
  emit auto_stages "$norm"
}

cmd_set_bypass() {
  mode="$1"
  case "$mode" in
    off|on|auto) ;;
    *) fail "旁路模式只能是 off / on / auto" ;;
  esac
  set_conf_raw BYPASS_MODE "$mode" || fail "写入配置失败"
  emit ok 1
  emit bypass_mode "$mode"
}

cmd_set_safety() {
  hi="$1"
  lo="$2"
  is_uint "$hi" || fail "触发兜底温度必须是整数 °C"
  is_uint "$lo" || fail "恢复温度必须是整数 °C"
  if [ "$hi" -lt 35 ] || [ "$hi" -gt 55 ]; then
    fail "触发兜底温度需在 35~55°C（请按本机电池 SOH/循环次数和散热情况设定）"
  fi
  if [ "$lo" -lt 30 ] || [ "$lo" -ge "$hi" ]; then
    fail "恢复温度需在 30°C 到触发温度-1°C 之间"
  fi
  set_conf_raw SAFETY_TEMP_C "$hi" || fail "写入配置失败"
  set_conf_raw SAFETY_RESUME_C "$lo" || fail "写入配置失败"
  emit ok 1
  emit safety_temp_c "$hi"
  emit safety_resume_c "$lo"
}

case "${1:-status}" in
  status)
    cmd_status
    ;;
  set)
    cmd_set_manual "${2:-}"
    ;;
  set_auto)
    cmd_set_auto "${2:-}"
    ;;
  set_bypass)
    cmd_set_bypass "${2:-}"
    ;;
  set_safety)
    cmd_set_safety "${2:-}" "${3:-}"
    ;;
  enable)
    set_conf_raw ENABLE 1 || fail "写入配置失败"
    pid=""
    [ -f "$PIDFILE" ] && pid=$(cat "$PIDFILE" 2>/dev/null)
    case "$pid" in
      ''|*[!0-9]*) pid="" ;;
      *) pid_is_charge "$pid" || pid="" ;;
    esac
    if [ -z "$pid" ]; then
      MODDIR="$MODDIR" setsid /system/bin/sh "$MODDIR/service.sh" </dev/null >/dev/null 2>&1 &
    fi
    emit ok 1
    emit enabled 1
    ;;
  disable)
    set_conf_raw ENABLE 0 || fail "写入配置失败"
    emit ok 1
    emit enabled 0
    ;;
  *)
    fail "未知命令：$1（支持 status / set <mA> / set_auto <csv> / enable / disable）"
    ;;
esac
