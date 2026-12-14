#!/system/bin/sh
# OP12 CPU Governor Pro - KernelSU Installer & Hot-Install Script
SKIPUNZIP=0

ui_print "****************************************"
ui_print "  OP12 CPU Governor Pro · 企业级调频模块"
ui_print "  OnePlus 12 / ColorOS 17 / KernelSU"
ui_print "****************************************"

if [ "$ARCH" != "arm64" ] && [ -n "$ARCH" ]; then
  ui_print "! 警告: 检测到非 arm64 架构 ($ARCH)，部分节点可能不兼容"
fi

set_perm_recursive "$MODPATH/bin" 0 0 0755 0755 2>/dev/null || chmod -R 0755 "$MODPATH/bin"
[ -f "$MODPATH/action.sh" ] && chmod 0755 "$MODPATH/action.sh"
[ -f "$MODPATH/service.sh" ] && chmod 0755 "$MODPATH/service.sh"
[ -f "$MODPATH/uninstall.sh" ] && chmod 0755 "$MODPATH/uninstall.sh"

STATE_DIR="/data/adb/op12_cpu_governor"
mkdir -p "$STATE_DIR" 2>/dev/null

if [ -f "$MODPATH/bin/op12_ctl.sh" ]; then
  ui_print "- 正在验证后端引擎并备份原厂频率参数..."
  if STATE_DIR="$STATE_DIR" sh "$MODPATH/bin/op12_ctl.sh" backup >/dev/null 2>&1; then
    ui_print "- 原厂参数备份成功 ($STATE_DIR/stock_backup.env)"
  else
    ui_print "! 原厂备份跳过，将在首次打开 WebUI 时自动完成"
  fi
fi

ui_print "- 安装完成！临时 Root 用户无需重启，直接点击模块卡片上的 WebUI 即可使用。"
