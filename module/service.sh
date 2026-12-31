#!/system/bin/sh
# KernelSU late_start service entry. Starts the charge-boost daemon in background.
MODDIR=${0%/*}
case "$MODDIR" in
  /*) ;;
  *) MODDIR=/data/adb/modules/vivo_v2337_chargeboost ;;
esac

PIDFILE="$MODDIR/chargeboost.pid"

stop_old() {
  [ -f "$PIDFILE" ] || return 0
  old=$(cat "$PIDFILE" 2>/dev/null)
  case "$old" in
    ''|*[!0-9]*) ;;
    *) kill "$old" 2>/dev/null; sleep 1 ;;
  esac
  rm -f "$PIDFILE"
}

# 始终启动守护进程（由守护进程实时读取 ENABLE）。
# 这样 WebUI 里把 ENABLE 从 0 切回 1 时会立即恢复接管，无需重启或重新手动启动。
stop_old
MODDIR="$MODDIR" setsid /system/bin/sh "$MODDIR/bin/chargeboostd.sh" </dev/null >/dev/null 2>&1 &
exit 0
