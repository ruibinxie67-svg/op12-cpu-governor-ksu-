#!/system/bin/sh
# OP12 CPU Governor Pro - KernelSU Installer & Force-Extract Script
SKIPUNZIP=0

ui_print "****************************************"
ui_print "  OP12 CPU Governor Pro · 企业级调频模块"
ui_print "  OnePlus 12 / ColorOS 17 / KernelSU"
ui_print "****************************************"

if [ "$ARCH" != "arm64" ] && [ -n "$ARCH" ]; then
  ui_print "! 警告: 检测到非 arm64 架构 ($ARCH)"
fi

# Force-extract bin and webroot in case manager skipped subdirectories
if [ -n "$ZIPFILE" ] && [ -f "$ZIPFILE" ]; then
  mkdir -p "$MODPATH/bin" "$MODPATH/webroot"
  unzip -o "$ZIPFILE" 'bin/*' 'webroot/*' -d "$MODPATH" >/dev/null 2>&1 || true
fi

# Set executable permissions ONLY for scripts/bin (never touch webroot SELinux context)
set_perm_recursive "$MODPATH/bin" 0 0 0755 0755 2>/dev/null || chmod -R 0755 "$MODPATH/bin"
[ -f "$MODPATH/action.sh" ] && chmod 0755 "$MODPATH/action.sh"
[ -f "$MODPATH/service.sh" ] && chmod 0755 "$MODPATH/service.sh"
[ -f "$MODPATH/uninstall.sh" ] && chmod 0755 "$MODPATH/uninstall.sh"

# Immediate install-time verification
if [ -f "$MODPATH/bin/op12_ctl.sh" ]; then
  ui_print "- 校验核心引擎 (bin/op12_ctl.sh): 已就位"
else
  ui_print "! 错误: bin/op12_ctl.sh 缺失"
fi

if [ -f "$MODPATH/webroot/index.html" ]; then
  ui_print "- 校验控制台界面 (webroot/index.html): 已就位"
else
  ui_print "! 错误: webroot/index.html 缺失"
fi

STATE_DIR="/data/adb/op12_cpu_governor"
mkdir -p "$STATE_DIR" 2>/dev/null

if [ -f "$MODPATH/bin/op12_ctl.sh" ]; then
  if STATE_DIR="$STATE_DIR" sh "$MODPATH/bin/op12_ctl.sh" backup >/dev/null 2>&1; then
    ui_print "- 原厂参数备份成功"
  fi
fi

ui_print "- 安装完成！请软重启（勿完整重启）后点击 <> 打开控制台。"
