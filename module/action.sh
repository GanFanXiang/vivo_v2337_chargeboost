#!/system/bin/sh
# KernelSU Manager action button: display current configuration and status.
MODDIR=${0%/*}
case "$MODDIR" in /*) ;; *) MODDIR=/data/adb/modules/vivo_v2337_chargeboost ;; esac

echo "=== vivo X Fold3 Pro (V2337A) 去温控快充 · FuXiang 二改ExtremeGT ==="
if [ -f "$MODDIR/config.conf" ]; then
  grep -E '^(ENABLE|MODE|FCC_MA|AUTO_STAGES|BYPASS_MODE|ALLOWED_TYPES|SAFETY_TEMP_C|SAFETY_RESUME_C|HEARTBEAT_SEC)=' "$MODDIR/config.conf"
fi
echo "提示：功率档位/自动档/游戏旁路请在 KernelSU Manager 的模块 WebUI 中设置。"
echo "--- 守护进程 ---"
if [ -f "$MODDIR/chargeboost.pid" ]; then
  pid=$(cat "$MODDIR/chargeboost.pid" 2>/dev/null)
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    echo "running (pid $pid)"
  else
    echo "not running (stale pid file)"
  fi
else
  echo "not running"
fi
echo "--- 当前充电状态 ---"
bt=$(cat /sys/class/cms_class/main_batt_temp 2>/dev/null)
case "$bt" in
  ''|*[!0-9]*) echo "battery: $(cat /sys/class/power_supply/battery/status 2>/dev/null) temp=unknown" ;;
  *) echo "battery: $(cat /sys/class/power_supply/battery/status 2>/dev/null) temp=$((bt / 10)).$((bt % 10))C" ;;
esac
echo "usb: online=$(cat /sys/class/power_supply/usb/online 2>/dev/null) type=$(cat /sys/class/qcom-battery/usb_real_type 2>/dev/null)"
if [ -r /sys/kernel/debug/pmic-votable/DCHG_FCC/status ]; then
  echo "DCHG_FCC: $(grep -m1 effective /sys/kernel/debug/pmic-votable/DCHG_FCC/status 2>/dev/null)"
fi
echo "bypass: prop=$(getprop persist.vivo.game_bypass_charge_flag 2>/dev/null) cms=$(cat /sys/class/cms_class/game_bypass_charge_flag 2>/dev/null) game_mode=$(settings get secure is_game_mode 2>/dev/null)"
echo "--- 最近日志 ---"
tail -n 12 "$MODDIR/chargeboost.log" 2>/dev/null
