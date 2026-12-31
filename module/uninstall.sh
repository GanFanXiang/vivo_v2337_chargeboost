#!/system/bin/sh
# Best-effort cleanup when the module is removed from KernelSU Manager.
MODDIR=${0%/*}
case "$MODDIR" in /*) ;; *) MODDIR=/data/adb/modules/vivo_v2337_chargeboost ;; esac
if [ -f "$MODDIR/chargeboost.pid" ]; then
  pid=$(cat "$MODDIR/chargeboost.pid" 2>/dev/null)
  case "$pid" in ''|*[!0-9]*) ;; *) kill "$pid" 2>/dev/null ;; esac
fi
# v1.3.0: stop always-on performance de-thermal daemon and unlock framework thermal status.
if [ -f "$MODDIR/perfboost.pid" ]; then
  ppid=$(cat "$MODDIR/perfboost.pid" 2>/dev/null)
  case "$ppid" in ''|*[!0-9]*) ;; *) kill "$ppid" 2>/dev/null ;; esac
fi
sleep 1
cmd thermalservice reset >/dev/null 2>&1
for d in /sys/kernel/debug /data/local/tmp/chargeboost_dbg; do
  if [ -f "$d/pmic-votable/DCHG_FCC/force_active" ]; then
    echo 0 > "$d/pmic-votable/DCHG_FCC/force_active" 2>/dev/null
  fi
done
# 取消模块接管的 vivo 原生直驱/旁路供电状态
settings put secure settings_battery_charge_director 0 2>/dev/null
settings put secure settings_battery_charge_director_game_cube 0 2>/dev/null
exit 0
