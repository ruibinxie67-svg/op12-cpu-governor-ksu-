#!/system/bin/sh
# OP12 CPU Governor Pro - Quick Status & Health Check Action
MODDIR="${0%/*}"
CTL="$MODDIR/bin/op12_ctl.sh"

echo "========================================"
echo "  OP12 CPU Governor Pro · 状态快速自检"
echo "========================================"

if [ ! -x "$CTL" ]; then
  chmod 0755 "$CTL" 2>/dev/null || true
fi

if [ ! -f "$CTL" ]; then
  echo "[错误] 缺失核心引擎 bin/op12_ctl.sh，请重新刷入模块。"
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
echo "提示：请点击模块卡片上的 WebUI 按钮打开完整可视化控制台。"
