#!/system/bin/sh
# OP12 CPU Governor Pro - Quick Status & Health Check Action
MODDIR="$(cd "$(dirname "$0")" && pwd)"
[ ! -f "$MODDIR/bin/op12_ctl.sh" ] && MODDIR="/data/adb/modules/op12_cpu_governor"
CTL="$MODDIR/bin/op12_ctl.sh"

echo "========================================"
echo "  OP12 CPU Governor Pro · 状态快速自检"
echo "========================================"
echo "模块路径: $MODDIR"
echo "WebUI文件: $([ -f "$MODDIR/webroot/index.html" ] && echo '已就位' || echo '未找到')"

if [ ! -x "$CTL" ]; then
  chmod 0755 "$CTL" 2>/dev/null || true
fi

if [ ! -f "$CTL" ]; then
  echo "[错误] 仍未找到 bin/op12_ctl.sh，当前目录内容如下："
  ls -la "$MODDIR" 2>/dev/null
  exit 1
fi

echo "- 当前系统：$(getprop ro.product.model 2>/dev/null) / Android $(getprop ro.build.version.release 2>/dev/null)"
echo "- 安全模式：$([ -f /data/adb/op12_cpu_governor/SAFE_MODE ] && echo '已开启（写入锁定）' || echo '未开启（正常可调）')"
echo ""
echo "--- 各 CPU 簇实时频率与调度器 ---"
for p in /sys/devices/system/cpu/cpufreq/policy*; do
  [ -d "$p" ] || continue
  pname="$(basename "$p")"
  cur="$(cat "$p/scaling_cur_freq" 2>/dev/null)"
  minf="$(cat "$p/scaling_min_freq" 2>/dev/null)"
  maxf="$(cat "$p/scaling_max_freq" 2>/dev/null)"
  gov="$(cat "$p/scaling_governor" 2>/dev/null)"
  echo "$pname | 当前:$((cur/1000))MHz | 范围:$((minf/1000))-$((maxf/1000))MHz | 调度:$gov"
done

echo ""
echo "提示：若模块卡片仍未显示 WebUI 按钮，可在管理器右上角尝试软重启，或安装 KSUWebUIStandalone 打开界面。"
