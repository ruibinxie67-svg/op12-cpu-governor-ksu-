#!/system/bin/sh
# OP12 CPU Governor Pro - Flagship Core Engine v3.0
# SM8650 / ColorOS 17: Ultra-fast <15ms telemetry, 3-channel GPU pwrlevel, UAG/WALT/Schedutil, OPLUS battery/SOH, I/O & Uclamp

SYS_ROOT="${SYS_ROOT:-/sys}"
PROC_ROOT="${PROC_ROOT:-/proc}"
CPUCTL_ROOT="${CPUCTL_ROOT:-/dev/cpuctl}"
STATE_DIR="${STATE_DIR:-/data/adb/op12_cpu_governor}"
LOG_FILE="$STATE_DIR/op12_ctl.log"
BACKUP_FILE="$STATE_DIR/stock_backup.env"
SAFE_FLAG="$STATE_DIR/SAFE_MODE"

mkdir -p "$STATE_DIR" 2>/dev/null

log_msg() {
  lvl="$1"
  msg="$2"
  ts="$(date '+%H:%M:%S' 2>/dev/null || echo '00:00:00')"
  printf '[%s] [%s] %s\n' "$ts" "$lvl" "$msg" >> "$LOG_FILE" 2>/dev/null
  if [ -f "$LOG_FILE" ]; then
    lines="$(wc -l < "$LOG_FILE" 2>/dev/null || echo 0)"
    if [ "$lines" -gt 200 ]; then
      tail -n 120 "$LOG_FILE" > "$LOG_FILE.tmp" 2>/dev/null && mv "$LOG_FILE.tmp" "$LOG_FILE" 2>/dev/null
    fi
  fi
}

json_escape() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g; s/	/\\t/g' | tr '\n' ' ' | sed 's/ *$//'
}

read_val() {
  if [ -r "$1" ]; then
    IFS= read -r line < "$1" 2>/dev/null || true
    printf '%s' "${line%%$'\r'}"
  else
    printf ''
  fi
}

is_uint() {
  case "$1" in
    ''|*[!0-9]*) return 1 ;;
    *) return 0 ;;
  esac
}

is_int() {
  case "$1" in
    ''|-) return 1 ;;
    -[0-9]*)
      case "${1#-}" in *[!0-9]*) return 1 ;; *) return 0 ;; esac ;;
    *) is_uint "$1" ;;
  esac
}

in_list() {
  target="$1"
  list="$2"
  for item in $list; do
    [ "$item" = "$target" ] && return 0
  done
  return 1
}

write_sysfs_checked() {
  path="$1"
  val="$2"
  if [ ! -e "$path" ]; then
    log_msg "ERROR" "Missing node: $path"
    return 1
  fi
  if ! printf '%s' "$val" > "$path" 2>/dev/null; then
    log_msg "ERROR" "Write denied: $val -> $path"
    return 1
  fi
  actual="$(read_val "$path")"
  if [ "$actual" != "$val" ]; then
    log_msg "WARN" "Readback mismatch $path: wrote=$val actual=$actual"
    return 2
  fi
  return 0
}

# Map target GPU Hz to KGSL pwrlevel (0 = highest freq in descending table)
hz_to_pwrlevel() {
  target_hz="$1"
  avail_desc="$(printf '%s\n' $2 | sort -rn)"
  idx=0
  for f in $avail_desc; do
    if [ "$f" = "$target_hz" ]; then
      printf '%d' "$idx"
      return 0
    fi
    idx=$((idx + 1))
  done
  return 1
}

cmd_backup() {
  force="${1:-0}"
  if [ -f "$BACKUP_FILE" ] && [ "$force" != "force" ]; then
    return 0
  fi
  tmp="$BACKUP_FILE.tmp"
  : > "$tmp"
  for p in "$SYS_ROOT"/devices/system/cpu/cpufreq/policy*; do
    [ -d "$p" ] || continue
    pname="$(basename "$p")"
    printf '%s_min=%s\n%s_max=%s\n%s_gov=%s\n' \
      "$pname" "$(read_val "$p/scaling_min_freq")" \
      "$pname" "$(read_val "$p/scaling_max_freq")" \
      "$pname" "$(read_val "$p/scaling_governor")" >> "$tmp"
  done
  gdir="$SYS_ROOT/class/kgsl/kgsl-3d0/devfreq"
  if [ -d "$gdir" ]; then
    printf 'gpu_min=%s\ngpu_max=%s\ngpu_gov=%s\n' \
      "$(read_val "$gdir/min_freq")" \
      "$(read_val "$gdir/max_freq")" \
      "$(read_val "$gdir/governor")" >> "$tmp"
  fi
  kgsl="$SYS_ROOT/class/kgsl/kgsl-3d0"
  [ -r "$kgsl/min_pwrlevel" ] && printf 'gpu_min_pwr=%s\n' "$(read_val "$kgsl/min_pwrlevel")" >> "$tmp"
  [ -r "$kgsl/max_pwrlevel" ] && printf 'gpu_max_pwr=%s\n' "$(read_val "$kgsl/max_pwrlevel")" >> "$tmp"
  if [ -r "$CPUCTL_ROOT/top-app/cpu.uclamp.min" ]; then
    printf 'uclamp_top_min=%s\n' "$(read_val "$CPUCTL_ROOT/top-app/cpu.uclamp.min")" >> "$tmp"
  fi
  if [ -r "$SYS_ROOT/block/sda/queue/read_ahead_kb" ]; then
    printf 'sda_ra=%s\n' "$(read_val "$SYS_ROOT/block/sda/queue/read_ahead_kb")" >> "$tmp"
  fi
  mv "$tmp" "$BACKUP_FILE"
  log_msg "INFO" "Stock backup saved"
  return 0
}

cmd_init() {
  cmd_backup
  safemode=0
  [ -f "$SAFE_FLAG" ] && safemode=1
  model="$(getprop ro.product.model 2>/dev/null || uname -m)"
  android_ver="$(getprop ro.build.version.release 2>/dev/null || echo 'unknown')"
  kernel_ver="$(uname -r 2>/dev/null || echo 'unknown')"
  selinux="$(getenforce 2>/dev/null || echo 'unknown')"

  daemons=""
  if command -v ps >/dev/null 2>&1; then
    daemons="$(ps -A -o NAME 2>/dev/null | grep -E 'horae|oplus_perf|thermal' | sort -u | tr '\n' ',' | sed 's/,$//')"
  fi

  uclamp_min=""
  [ -r "$CPUCTL_ROOT/top-app/cpu.uclamp.min" ] && uclamp_min="$(read_val "$CPUCTL_ROOT/top-app/cpu.uclamp.min")"

  batt_soh="$(read_val "$SYS_ROOT/class/oplus_chg/battery/battery_soh")"
  batt_fcc="$(read_val "$SYS_ROOT/class/oplus_chg/battery/battery_fcc")"
  io_sched="$(read_val "$SYS_ROOT/block/sda/queue/scheduler")"
  io_ra="$(read_val "$SYS_ROOT/block/sda/queue/read_ahead_kb")"

  printf '{"ok":true,"safemode":%d,"uclamp_min":"%s","batt_soh":"%s","batt_fcc":"%s","io_sched":"%s","io_ra":"%s","device":{"model":"%s","android":"%s","kernel":"%s","selinux":"%s","daemons":"%s"},"policies":[' \
    "$safemode" \
    "$(json_escape "$uclamp_min")" \
    "$(json_escape "$batt_soh")" \
    "$(json_escape "$batt_fcc")" \
    "$(json_escape "$io_sched")" \
    "$(json_escape "$io_ra")" \
    "$(json_escape "$model")" \
    "$(json_escape "$android_ver")" \
    "$(json_escape "$kernel_ver")" \
    "$(json_escape "$selinux")" \
    "$(json_escape "$daemons")"

  first_p=1
  for p in "$SYS_ROOT"/devices/system/cpu/cpufreq/policy*; do
    [ -d "$p" ] || continue
    pname="$(basename "$p")"
    [ "$first_p" -eq 0 ] && printf ','
    first_p=0
    rlimit=""
    for rl_node in "$p/uag/down_rate_limit_us" "$p/uag/rate_limit_us" "$p/uag/up_rate_limit_us" "$p/walt/down_rate_limit_us" "$p/walt/up_rate_limit_us" "$p/schedutil/rate_limit_us" "$p/schedutil/down_rate_limit_us"; do
      if [ -r "$rl_node" ]; then
        rlimit="$(read_val "$rl_node")"
        [ -n "$rlimit" ] && break
      fi
    done

    printf '{"name":"%s","cpus":"%s","gov":"%s","avail_govs":"%s","min":%s,"max":%s,"cur":%s,"hw_min":%s,"hw_max":%s,"avail_freqs":"%s","rate_limit_us":"%s"}' \
      "$(json_escape "$pname")" \
      "$(json_escape "$(read_val "$p/related_cpus")")" \
      "$(json_escape "$(read_val "$p/scaling_governor")")" \
      "$(json_escape "$(read_val "$p/scaling_available_governors")")" \
      "$(read_val "$p/scaling_min_freq")" \
      "$(read_val "$p/scaling_max_freq")" \
      "$(read_val "$p/scaling_cur_freq")" \
      "$(read_val "$p/cpuinfo_min_freq")" \
      "$(read_val "$p/cpuinfo_max_freq")" \
      "$(json_escape "$(read_val "$p/scaling_available_frequencies")")" \
      "$(json_escape "$rlimit")"
  done
  printf '],'

  gdir="$SYS_ROOT/class/kgsl/kgsl-3d0/devfreq"
  if [ -d "$gdir" ]; then
    printf '"gpu":{"supported":true,"min":%s,"max":%s,"cur":%s,"gov":"%s","avail_freqs":"%s","avail_govs":"%s","busy":"%s","min_pwr":"%s","max_pwr":"%s"}' \
      "$(read_val "$gdir/min_freq")" \
      "$(read_val "$gdir/max_freq")" \
      "$(read_val "$gdir/cur_freq")" \
      "$(json_escape "$(read_val "$gdir/governor")")" \
      "$(json_escape "$(read_val "$gdir/available_frequencies")")" \
      "$(json_escape "$(read_val "$gdir/available_governors")")" \
      "$(json_escape "$(read_val "$SYS_ROOT/class/kgsl/kgsl-3d0/gpubusy")")" \
      "$(json_escape "$(read_val "$SYS_ROOT/class/kgsl/kgsl-3d0/min_pwrlevel")")" \
      "$(json_escape "$(read_val "$SYS_ROOT/class/kgsl/kgsl-3d0/max_pwrlevel")")"
  else
    printf '"gpu":{"supported":false}'
  fi
  printf '}\n'
}

cmd_fast_tick() {
  safemode=0
  [ -f "$SAFE_FLAG" ] && safemode=1

  load1="0.00"
  if [ -r "$PROC_ROOT/loadavg" ]; then
    read -r load1 _ < "$PROC_ROOT/loadavg" 2>/dev/null || true
  fi

  mem_pct=0
  if [ -r "$PROC_ROOT/meminfo" ]; then
    mem_tot=0
    mem_avail=0
    while IFS=': ' read -r k v _; do
      case "$k" in
        MemTotal) mem_tot="$v" ;;
        MemAvailable) mem_avail="$v"; break ;;
      esac
    done < "$PROC_ROOT/meminfo"
    if [ "$mem_tot" -gt 0 ] 2>/dev/null; then
      mem_pct=$(( (mem_tot - mem_avail) * 100 / mem_tot ))
    fi
  fi

  stat_str=""
  if [ -r "$PROC_ROOT/stat" ]; then
    while read -r cname u n s idl iow irq sirq steal _; do
      case "$cname" in
        cpu|cpu[0-9]|cpu[0-9][0-9])
          tot=$((u + n + s + idl + iow + irq + sirq + steal))
          idle=$((idl + iow))
          stat_str="${stat_str}${cname}:${tot}:${idle},"
          ;;
        *) break ;;
      esac
    done < "$PROC_ROOT/stat"
  fi

  curr_raw="$(read_val "$SYS_ROOT/class/power_supply/battery/current_now")"
  volt_raw="$(read_val "$SYS_ROOT/class/power_supply/battery/voltage_now")"
  batt_cap="$(read_val "$SYS_ROOT/class/power_supply/battery/capacity")"
  batt_stat="$(read_val "$SYS_ROOT/class/power_supply/battery/status")"
  is_int "$curr_raw" || curr_raw=0
  is_int "$volt_raw" || volt_raw=0
  is_uint "$batt_cap" || batt_cap=0

  cpu_max_t=0
  gpu_max_t=0
  batt_t=0
  for z in "$SYS_ROOT"/class/thermal/thermal_zone*; do
    [ -r "$z/type" ] || continue
    ttype="$(read_val "$z/type")"
    case "$ttype" in
      *cpu*|*cpuss*|*cluster*|*soc*)
        tval="$(read_val "$z/temp")"
        if is_uint "$tval" && [ "$tval" -gt "$cpu_max_t" ] && [ "$tval" -lt 130000 ]; then
          cpu_max_t="$tval"
        fi
        ;;
      *gpu*|*kgsl*)
        tval="$(read_val "$z/temp")"
        if is_uint "$tval" && [ "$tval" -gt "$gpu_max_t" ] && [ "$tval" -lt 130000 ]; then
          gpu_max_t="$tval"
        fi
        ;;
      *batt*|*shell*)
        tval="$(read_val "$z/temp")"
        if is_uint "$tval" && [ "$tval" -gt "$batt_t" ] && [ "$tval" -lt 90000 ]; then
          batt_t="$tval"
        fi
        ;;
    esac
  done

  printf '{"ok":true,"safemode":%d,"load":"%s","mem_pct":%d,"cpu_temp":%d,"gpu_temp":%d,"batt_temp":%d,"curr_ua":%s,"volt_uv":%s,"batt_cap":%s,"batt_stat":"%s","stat":"%s","policies":[' \
    "$safemode" "$load1" "$mem_pct" "$cpu_max_t" "$gpu_max_t" "$batt_t" "$curr_raw" "$volt_raw" "$batt_cap" "$(json_escape "$batt_stat")" "${stat_str%,}"

  first_p=1
  for p in "$SYS_ROOT"/devices/system/cpu/cpufreq/policy*; do
    [ -d "$p" ] || continue
    [ "$first_p" -eq 0 ] && printf ','
    first_p=0
    printf '{"name":"%s","cur":%s,"min":%s,"max":%s,"gov":"%s"}' \
      "$(basename "$p")" \
      "$(read_val "$p/scaling_cur_freq")" \
      "$(read_val "$p/scaling_min_freq")" \
      "$(read_val "$p/scaling_max_freq")" \
      "$(read_val "$p/scaling_governor")"
  done
  printf '],'

  gdir="$SYS_ROOT/class/kgsl/kgsl-3d0/devfreq"
  if [ -d "$gdir" ]; then
    printf '"gpu":{"cur":%s,"min":%s,"max":%s,"gov":"%s","busy":"%s"}' \
      "$(read_val "$gdir/cur_freq")" \
      "$(read_val "$gdir/min_freq")" \
      "$(read_val "$gdir/max_freq")" \
      "$(read_val "$gdir/governor")" \
      "$(read_val "$SYS_ROOT/class/kgsl/kgsl-3d0/gpubusy")"
  else
    printf '"gpu":null'
  fi
  printf '}\n'
}

apply_cpu_policy() {
  pname="$1"; min_f="$2"; max_f="$3"; gov="$4"
  [ -f "$SAFE_FLAG" ] && { printf '{"ok":false,"error":"Safe mode active"}\n'; return 1; }
  p="$SYS_ROOT/devices/system/cpu/cpufreq/$pname"
  [ -d "$p" ] || { printf '{"ok":false,"error":"Policy not found"}\n'; return 1; }
  is_uint "$min_f" && is_uint "$max_f" || { printf '{"ok":false,"error":"Invalid freq"}\n'; return 1; }
  [ "$min_f" -le "$max_f" ] || { printf '{"ok":false,"error":"min > max"}\n'; return 1; }

  afreqs="$(read_val "$p/scaling_available_frequencies")"
  if [ -n "$afreqs" ]; then
    in_list "$min_f" "$afreqs" && in_list "$max_f" "$afreqs" || {
      printf '{"ok":false,"error":"Freq not in hardware table"}\n'; return 1;
    }
  fi
  if [ -n "$gov" ]; then
    agovs="$(read_val "$p/scaling_available_governors")"
    in_list "$gov" "$agovs" || { printf '{"ok":false,"error":"Unsupported governor"}\n'; return 1; }
  fi

  cmd_backup
  cur_max="$(read_val "$p/scaling_max_freq")"
  if [ -n "$cur_max" ] && is_uint "$cur_max" && [ "$min_f" -gt "$cur_max" ]; then
    write_sysfs_checked "$p/scaling_max_freq" "$max_f" || { printf '{"ok":false,"error":"Write max failed"}\n'; return 1; }
    write_sysfs_checked "$p/scaling_min_freq" "$min_f" || { printf '{"ok":false,"error":"Write min failed"}\n'; return 1; }
  else
    write_sysfs_checked "$p/scaling_min_freq" "$min_f" || { printf '{"ok":false,"error":"Write min failed"}\n'; return 1; }
    write_sysfs_checked "$p/scaling_max_freq" "$max_f" || { printf '{"ok":false,"error":"Write max failed"}\n'; return 1; }
  fi
  if [ -n "$gov" ]; then
    write_sysfs_checked "$p/scaling_governor" "$gov" || { printf '{"ok":false,"error":"Write gov failed"}\n'; return 1; }
  fi
  log_msg "INFO" "CPU $pname -> min=$min_f max=$max_f gov=$gov"
  printf '{"ok":true,"policy":"%s","min":%s,"max":%s,"gov":"%s"}\n' "$pname" "$min_f" "$max_f" "$gov"
}

cmd_set_gpu() {
  min_f="$1"; max_f="$2"; gov="$3"
  [ -f "$SAFE_FLAG" ] && { printf '{"ok":false,"error":"Safe mode active"}\n'; return 1; }
  kgsl="$SYS_ROOT/class/kgsl/kgsl-3d0"
  gdir="$kgsl/devfreq"
  [ -d "$gdir" ] || { printf '{"ok":false,"error":"GPU devfreq missing"}\n'; return 1; }
  is_uint "$min_f" && is_uint "$max_f" || { printf '{"ok":false,"error":"Invalid GPU freq"}\n'; return 1; }
  [ "$min_f" -le "$max_f" ] || { printf '{"ok":false,"error":"GPU min > max"}\n'; return 1; }
  afreqs="$(read_val "$gdir/available_frequencies")"
  if [ -n "$afreqs" ]; then
    in_list "$min_f" "$afreqs" && in_list "$max_f" "$afreqs" || {
      printf '{"ok":false,"error":"GPU freq not in table"}\n'; return 1;
    }
  fi
  cmd_backup
  cur_max="$(read_val "$gdir/max_freq")"
  if [ -n "$cur_max" ] && is_uint "$cur_max" && [ "$min_f" -gt "$cur_max" ]; then
    write_sysfs_checked "$gdir/max_freq" "$max_f" || { printf '{"ok":false,"error":"GPU max failed"}\n'; return 1; }
    write_sysfs_checked "$gdir/min_freq" "$min_f" || { printf '{"ok":false,"error":"GPU min failed"}\n'; return 1; }
  else
    write_sysfs_checked "$gdir/min_freq" "$min_f" || { printf '{"ok":false,"error":"GPU min failed"}\n'; return 1; }
    write_sysfs_checked "$gdir/max_freq" "$max_f" || { printf '{"ok":false,"error":"GPU max failed"}\n'; return 1; }
  fi

  # 3-channel SM8650 pwrlevel + kernel gpu clock sync
  if [ -n "$afreqs" ]; then
    p_min="$(hz_to_pwrlevel "$min_f" "$afreqs" || true)"
    p_max="$(hz_to_pwrlevel "$max_f" "$afreqs" || true)"
    if [ -n "$p_max" ] && [ -w "$kgsl/max_pwrlevel" ]; then
      printf '%s' "$p_max" > "$kgsl/max_pwrlevel" 2>/dev/null || true
    fi
    if [ -n "$p_min" ] && [ -w "$kgsl/min_pwrlevel" ]; then
      printf '%s' "$p_min" > "$kgsl/min_pwrlevel" 2>/dev/null || true
    fi
  fi
  min_mhz=$((min_f / 1000000))
  max_mhz=$((max_f / 1000000))
  [ -w "$SYS_ROOT/kernel/gpu/gpu_min_clock" ] && printf '%s' "$min_mhz" > "$SYS_ROOT/kernel/gpu/gpu_min_clock" 2>/dev/null || true
  [ -w "$SYS_ROOT/kernel/gpu/gpu_max_clock" ] && printf '%s' "$max_mhz" > "$SYS_ROOT/kernel/gpu/gpu_max_clock" 2>/dev/null || true

  if [ -n "$gov" ]; then
    agovs="$(read_val "$gdir/available_governors")"
    in_list "$gov" "$agovs" || { printf '{"ok":false,"error":"GPU gov unsupported"}\n'; return 1; }
    write_sysfs_checked "$gdir/governor" "$gov" || { printf '{"ok":false,"error":"GPU gov failed"}\n'; return 1; }
  fi
  log_msg "INFO" "GPU -> min=$min_f max=$max_f gov=$gov"
  printf '{"ok":true,"min":%s,"max":%s,"gov":"%s"}\n' "$min_f" "$max_f" "$gov"
}

cmd_set_ratelimit() {
  val="$1"
  [ -f "$SAFE_FLAG" ] && { printf '{"ok":false,"error":"Safe mode active"}\n'; return 1; }
  is_uint "$val" && [ "$val" -ge 500 ] && [ "$val" -le 50000 ] || {
    printf '{"ok":false,"error":"rate_limit_us must be 500..50000"}\n'; return 1;
  }
  applied=0
  for p in "$SYS_ROOT"/devices/system/cpu/cpufreq/policy*; do
    [ -d "$p" ] || continue
    for rl_node in "$p/uag/down_rate_limit_us" "$p/uag/up_rate_limit_us" "$p/uag/rate_limit_us" "$p/walt/down_rate_limit_us" "$p/walt/up_rate_limit_us" "$p/schedutil/rate_limit_us" "$p/schedutil/down_rate_limit_us" "$p/schedutil/up_rate_limit_us"; do
      if [ -w "$rl_node" ]; then
        printf '%s' "$val" > "$rl_node" 2>/dev/null && applied=$((applied+1))
      fi
    done
  done
  log_msg "INFO" "rate_limit_us=$val (nodes=$applied)"
  printf '{"ok":true,"val":%s,"nodes":%d}\n' "$val" "$applied"
}

cmd_set_uclamp() {
  val="$1"
  [ -f "$SAFE_FLAG" ] && { printf '{"ok":false,"error":"Safe mode active"}\n'; return 1; }
  is_uint "$val" && [ "$val" -ge 0 ] && [ "$val" -le 60 ] || {
    printf '{"ok":false,"error":"uclamp must be 0..60"}\n'; return 1;
  }
  node="$CPUCTL_ROOT/top-app/cpu.uclamp.min"
  [ -e "$node" ] || { printf '{"ok":false,"error":"uclamp node not supported"}\n'; return 1; }
  cmd_backup
  printf '%s' "$val" > "$node" 2>/dev/null || { printf '{"ok":false,"error":"uclamp write denied"}\n'; return 1; }
  log_msg "INFO" "top-app uclamp.min=$val"
  printf '{"ok":true,"val":%s}\n' "$val"
}

cmd_set_io() {
  ra="$1"
  [ -f "$SAFE_FLAG" ] && { printf '{"ok":false,"error":"Safe mode active"}\n'; return 1; }
  is_uint "$ra" && [ "$ra" -ge 128 ] && [ "$ra" -le 2048 ] || {
    printf '{"ok":false,"error":"read_ahead_kb must be 128..2048"}\n'; return 1;
  }
  node="$SYS_ROOT/block/sda/queue/read_ahead_kb"
  [ -w "$node" ] || { printf '{"ok":false,"error":"I/O read_ahead not writable"}\n'; return 1; }
  cmd_backup
  printf '%s' "$ra" > "$node" 2>/dev/null || { printf '{"ok":false,"error":"I/O write failed"}\n'; return 1; }
  log_msg "INFO" "sda read_ahead_kb=$ra"
  printf '{"ok":true,"ra":%s}\n' "$ra"
}

pick_freq_by_pct() {
  freqs="$1"; pct="$2"; count=0
  for f in $freqs; do count=$((count + 1)); done
  [ "$count" -eq 0 ] && return 1
  idx=$(( (count - 1) * pct / 100 + 1 ))
  [ "$idx" -lt 1 ] && idx=1
  [ "$idx" -gt "$count" ] && idx="$count"
  i=1
  for f in $freqs; do
    [ "$i" -eq "$idx" ] && { printf '%s' "$f"; return 0; }
    i=$((i + 1))
  done
}

cmd_preset() {
  mode="$1"
  [ -f "$SAFE_FLAG" ] && { printf '{"ok":false,"error":"Safe mode active"}\n'; return 1; }
  cmd_backup
  for p in "$SYS_ROOT"/devices/system/cpu/cpufreq/policy*; do
    [ -d "$p" ] || continue
    pname="$(basename "$p")"
    afreqs="$(read_val "$p/scaling_available_frequencies")"
    agovs="$(read_val "$p/scaling_available_governors")"
    sorted="$(printf '%s\n' $afreqs | sort -n | tr '\n' ' ')"
    f_min="$(pick_freq_by_pct "$sorted" 0)"
    f_mid="$(pick_freq_by_pct "$sorted" 45)"
    f_eco="$(pick_freq_by_pct "$sorted" 65)"
    f_max="$(pick_freq_by_pct "$sorted" 100)"
    def_gov="schedutil"
    in_list "walt" "$agovs" && def_gov="walt"
    in_list "uag" "$agovs" && def_gov="uag"

    case "$mode" in
      eco) apply_cpu_policy "$pname" "$f_min" "$f_eco" "$def_gov" >/dev/null || return 1 ;;
      balance) apply_cpu_policy "$pname" "$f_min" "$f_max" "$def_gov" >/dev/null || return 1 ;;
      performance) apply_cpu_policy "$pname" "$f_mid" "$f_max" "$def_gov" >/dev/null || return 1 ;;
      lock_max)
        gov_perf="$def_gov"
        in_list "performance" "$agovs" && gov_perf="performance"
        apply_cpu_policy "$pname" "$f_max" "$f_max" "$gov_perf" >/dev/null || return 1
        ;;
      *) printf '{"ok":false,"error":"Unknown preset"}\n'; return 1 ;;
    esac
  done
  log_msg "INFO" "Preset -> $mode"
  printf '{"ok":true,"preset":"%s"}\n' "$mode"
}

cmd_reset() {
  [ -f "$BACKUP_FILE" ] || { printf '{"ok":false,"error":"No stock backup"}\n'; return 1; }
  . "$BACKUP_FILE"
  rm -f "$SAFE_FLAG" 2>/dev/null
  for p in "$SYS_ROOT"/devices/system/cpu/cpufreq/policy*; do
    [ -d "$p" ] || continue
    pname="$(basename "$p")"
    eval "bmin=\${${pname}_min:-}"
    eval "bmax=\${${pname}_max:-}"
    eval "bgov=\${${pname}_gov:-}"
    if [ -n "$bmin" ] && [ -n "$bmax" ]; then
      apply_cpu_policy "$pname" "$bmin" "$bmax" "$bgov" >/dev/null || true
    fi
  done
  if [ -n "${gpu_min:-}" ] && [ -n "${gpu_max:-}" ]; then
    cmd_set_gpu "$gpu_min" "$gpu_max" "${gpu_gov:-}" >/dev/null || true
  fi
  if [ -n "${uclamp_top_min:-}" ] && [ -w "$CPUCTL_ROOT/top-app/cpu.uclamp.min" ]; then
    printf '%s' "$uclamp_top_min" > "$CPUCTL_ROOT/top-app/cpu.uclamp.min" 2>/dev/null || true
  fi
  if [ -n "${sda_ra:-}" ] && [ -w "$SYS_ROOT/block/sda/queue/read_ahead_kb" ]; then
    printf '%s' "$sda_ra" > "$SYS_ROOT/block/sda/queue/read_ahead_kb" 2>/dev/null || true
  fi
  log_msg "INFO" "Restored stock values"
  printf '{"ok":true,"restored":true}\n'
}

cmd_safemode() {
  if [ "$1" = "on" ]; then
    cmd_reset >/dev/null 2>&1 || true
    touch "$SAFE_FLAG"
    log_msg "WARN" "Safe mode ON"
    printf '{"ok":true,"safemode":1}\n'
  else
    rm -f "$SAFE_FLAG"
    log_msg "INFO" "Safe mode OFF"
    printf '{"ok":true,"safemode":0}\n'
  fi
}

cmd_logs() {
  tail -n 60 "$LOG_FILE" 2>/dev/null || printf '暂无操作日志\n'
}

cmd_diag() {
  printf '=== OP12 CPU GOVERNOR PRO v3.0 DIAGNOSTIC ===\n'
  cmd_init
  cmd_fast_tick
  printf '\nLogs:\n'
  cmd_logs
}

case "${1:-}" in
  init) cmd_init ;;
  fast_tick) cmd_fast_tick ;;
  snapshot) cmd_init ;;
  backup) cmd_backup "${2:-0}" && printf '{"ok":true}\n' ;;
  set_cpu) apply_cpu_policy "$2" "$3" "$4" "$5" ;;
  set_gpu) cmd_set_gpu "$2" "$3" "$4" ;;
  set_ratelimit) cmd_set_ratelimit "$2" ;;
  set_uclamp) cmd_set_uclamp "$2" ;;
  set_io) cmd_set_io "$2" ;;
  preset) cmd_preset "$2" ;;
  reset) cmd_reset ;;
  safemode) cmd_safemode "$2" ;;
  logs) cmd_logs ;;
  diag) cmd_diag ;;
  *) printf '{"ok":false,"error":"Unknown command"}\n'; exit 1 ;;
esac
