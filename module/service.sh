#!/system/bin/sh
# KernelSU late_start service entry. Starts the charge-boost daemon and the
# always-on performance de-thermal daemon in background.
MODDIR=${0%/*}
case "$MODDIR" in
  /*) ;;
  *) MODDIR=/data/adb/modules/vivo_v2337_chargeboost ;;
esac

PIDFILE="$MODDIR/chargeboost.pid"
PERF_PIDFILE="$MODDIR/perfboost.pid"

stop_old() {
  [ -f "$PIDFILE" ] || return 0
  old=$(cat "$PIDFILE" 2>/dev/null)
  case "$old" in
    ''|*[!0-9]*) ;;
    *) kill "$old" 2>/dev/null; sleep 1 ;;
  esac
  rm -f "$PIDFILE"
}

stop_perf_old() {
  [ -f "$PERF_PIDFILE" ] || return 0
  old_perf=$(cat "$PERF_PIDFILE" 2>/dev/null)
  case "$old_perf" in
    ''|*[!0-9]*) ;;
    *) kill "$old_perf" 2>/dev/null; sleep 1 ;;
  esac
  rm -f "$PERF_PIDFILE"
}

# 始终启动守护进程（由守护进程实时读取 ENABLE）。
# 这样 WebUI 里把 ENABLE 从 0 切回 1 时会立即恢复接管，无需重启或重新手动启动。
stop_old
stop_perf_old
MODDIR="$MODDIR" setsid /system/bin/sh "$MODDIR/bin/chargeboostd.sh" </dev/null >/dev/null 2>&1 &
# v1.3.0 性能去温控：刷入即启用，没有用户开关；CPU/GPU 性能冷却 + 框架热状态。
MODDIR="$MODDIR" setsid /system/bin/sh "$MODDIR/bin/perfboostd.sh" </dev/null >/dev/null 2>&1 &
exit 0
