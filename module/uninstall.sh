#!/system/bin/sh
# Best-effort cleanup when the merged module is removed from KernelSU Manager.
MODDIR=${0%/*}
case "$MODDIR" in /*) ;; *) MODDIR=/data/adb/modules/vivo_v2337_chargeboost ;; esac

pid_is_ours() {
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  [ -r "/proc/$1/cmdline" ] || return 1
  _cl=$(tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null)
  case "$_cl" in
    *"$2"*) return 0 ;;
  esac
  return 1
}

# Stop only our own daemons (cmdline validation prevents stale-PID mis-kill).
for spec in "chargeboost.pid:chargeboostd.sh" "perfboost.pid:perfboostd.sh"; do
  pf=${spec%%:*}
  sc=${spec##*:}
  f="$MODDIR/$pf"
  if [ -f "$f" ]; then
    pid=$(cat "$f" 2>/dev/null)
    if pid_is_ours "$pid" "$MODDIR/bin/$sc"; then kill "$pid" 2>/dev/null; fi
  fi
done
sleep 1

# Unload the battctl kernel module; its exit restores the embedded factory
# voltage/shutdown tables. Keep a fallback direct rmmod if the backend is gone.
if [ -f "$MODDIR/bin/battctlctl.sh" ]; then
  /system/bin/sh "$MODDIR/bin/battctlctl.sh" unload >/dev/null 2>&1
fi
if [ -d /sys/module/battctl ]; then
  /system/bin/rmmod battctl 2>/dev/null || /system/bin/sleep 0.2
  if [ -d /sys/module/battctl ]; then
    for bb in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
      [ -x "$bb" ] && "$bb" rmmod battctl 2>/dev/null && break
    done
  fi
fi

# Restore framework thermal status and release any forced charging override.
cmd thermalservice reset >/dev/null 2>&1
for d in /sys/kernel/debug /data/local/tmp/chargeboost_dbg; do
  if [ -f "$d/pmic-votable/DCHG_FCC/force_active" ]; then
    echo 0 > "$d/pmic-votable/DCHG_FCC/force_active" 2>/dev/null
  fi
done
# Remove the debugfs mount this module may have created (never system debugfs).
if grep -q ' /data/local/tmp/chargeboost_dbg ' /proc/mounts 2>/dev/null; then
  umount /data/local/tmp/chargeboost_dbg 2>/dev/null
fi
rmdir /data/local/tmp/chargeboost_dbg 2>/dev/null
# Cancel vivo native bypass/direct-charge state owned by this module.
settings put secure settings_battery_charge_director 0 2>/dev/null
settings put secure settings_battery_charge_director_game_cube 0 2>/dev/null
settings put secure gamecube_force_bypass_mode 0 2>/dev/null

# Clean runtime/state files, including FIFO files left by an abnormal exit.
rm -f "$MODDIR"/chargeboost.pid "$MODDIR"/perfboost.pid \
      "$MODDIR"/chargeboost.state "$MODDIR"/chargeboost.state.tmp* \
      "$MODDIR"/charge_session.state "$MODDIR"/.chargeboost.*.fifo "$MODDIR"/.perfboost.*.fifo \
      "$MODDIR"/chargeboost.log "$MODDIR"/perfboost.log "$MODDIR"/battctl.log
# battctl state lives outside the module dir (same path as the original
# standalone battctl); remove only its state files, never untouched user data.
rm -f /data/adb/battctl/state.conf /data/adb/battctl/state.conf.tmp.* /data/adb/battctl/boot.log 2>/dev/null
rmdir /data/adb/battctl 2>/dev/null
exit 0
