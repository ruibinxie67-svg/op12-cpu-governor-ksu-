#!/system/bin/sh
# OP12 CPU Governor Pro - Clean Uninstall & Stock Restore
MODDIR="${0%/*}"
STATE_DIR="/data/adb/op12_cpu_governor"

if [ -f "$MODDIR/bin/op12_ctl.sh" ] && [ -f "$STATE_DIR/stock_backup.env" ]; then
  STATE_DIR="$STATE_DIR" sh "$MODDIR/bin/op12_ctl.sh" reset >/dev/null 2>&1 || true
fi

rm -rf "$STATE_DIR" 2>/dev/null || true
