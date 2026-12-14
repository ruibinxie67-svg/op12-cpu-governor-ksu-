#!/system/bin/sh
# OP12 CPU Governor Pro - Defensive Core Control Engine
# POSIX sh / BusyBox ash compatible

SYS_ROOT="${SYS_ROOT:-/sys}"
STATE_DIR="${STATE_DIR:-/data/adb/op12_cpu_governor}"
LOG_FILE="$STATE_DIR/op12_ctl.log"
BACKUP_FILE="$STATE_DIR/stock_backup.env"
SAFE_FLAG="$STATE_DIR/SAFE_MODE"

mkdir -p "$STATE_DIR" 2>/dev/null

log_msg() {
  lvl="$1"
  msg="$2"
  ts="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo '0000-00-00 00:00:00')"
  printf '[%s] [%s] %s\n' "$ts" "$lvl" "$msg" >> "$LOG_FILE" 2>/dev/null
  if [ -f "$LOG_FILE" ]; then
    lines="$(wc -l < "$LOG_FILE" 2>/dev/null || echo 0)"
    if [ "$lines" -gt 250 ]; then
      tail -n 150 "$LOG_FILE" > "$LOG_FILE.tmp" 2>/dev/null && mv "$LOG_FILE.tmp" "$LOG_FILE" 2>/dev/null
    fi
  fi
}

json_escape() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g; s/	/\\t/g' | tr '\n' ' ' | sed 's/ *$//'
}

read_val() {
  if [ -r "$1" ]; then
    tr -d '\r\n' < "$1" 2>/dev/null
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

in_list() {
  target="$1"
  list="$2"
  for item in $list; do
    if [ "$item" = "$target" ]; then
      return 0
    fi
  done
  return 1
}

write_sysfs_checked() {
  path="$1"
  val="$2"
  if [ ! -e "$path" ]; then
    log_msg "ERROR" "Missing sysfs node: $path"
    return 1
  fi
  if ! printf '%s' "$val" > "$path" 2>/dev/null; then
    log_msg "ERROR" "Write failed: $val -> $path"
    return 1
  fi
  actual="$(read_val "$path")"
  if [ "$actual" != "$val" ]; then
    log_msg "WARN" "Readback mismatch on $path: wrote=$val actual=$actual"
    return 2
  fi
  return 0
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
    pmin="$(read_val "$p/scaling_min_freq")"
    pmax="$(read_val "$p/scaling_max_freq")"
    pgov="$(read_val "$p/scaling_governor")"
    printf '%s_min=%s\n%s_max=%s\n%s_gov=%s\n' \
      "$pname" "$pmin" "$pname" "$pmax" "$pname" "$pgov" >> "$tmp"
  done
  gdir="$SYS_ROOT/class/kgsl/kgsl-3d0/devfreq"
  if [ -d "$gdir" ]; then
    printf 'gpu_min=%s\ngpu_max=%s\ngpu_gov=%s\n' \
      "$(read_val "$gdir/min_freq")" \
      "$(read_val "$gdir/max_freq")" \
      "$(read_val "$gdir/governor")" >> "$tmp"
  fi
  mv "$tmp" "$BACKUP_FILE"
  log_msg "INFO" "Stock backup saved to $BACKUP_FILE"
  return 0
}

cmd_snapshot() {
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

  printf '{"ok":true,"safemode":%d,"device":{"model":"%s","android":"%s","kernel":"%s","selinux":"%s","daemons":"%s"},"policies":[' \
    "$safemode" \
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
    rcpus="$(read_val "$p/related_cpus")"
    cgov="$(read_val "$p/scaling_governor")"
    agovs="$(read_val "$p/scaling_available_governors")"
    smin="$(read_val "$p/scaling_min_freq")"
    smax="$(read_val "$p/scaling_max_freq")"
    scur="$(read_val "$p/scaling_cur_freq")"
    cmin="$(read_val "$p/cpuinfo_min_freq")"
    cmax="$(read_val "$p/cpuinfo_max_freq")"
    afreqs="$(read_val "$p/scaling_available_frequencies")"
    rlimit=""
    [ -r "$p/schedutil/rate_limit_us" ] && rlimit="$(read_val "$p/schedutil/rate_limit_us")"
    [ -z "$rlimit" ] && [ -r "$p/walt/down_rate_limit_us" ] && rlimit="$(read_val "$p/walt/down_rate_limit_us")"

    printf '{"name":"%s","cpus":"%s","gov":"%s","avail_govs":"%s","min":%s,"max":%s,"cur":%s,"hw_min":%s,"hw_max":%s,"avail_freqs":"%s","rate_limit_us":"%s"}' \
      "$(json_escape "$pname")" \
      "$(json_escape "$rcpus")" \
      "$(json_escape "$cgov")" \
      "$(json_escape "$agovs")" \
      "${smin:-0}" "${smax:-0}" "${scur:-0}" "${cmin:-0}" "${cmax:-0}" \
      "$(json_escape "$afreqs")" \
      "$(json_escape "$rlimit")"
  done
  printf '],'

  gdir="$SYS_ROOT/class/kgsl/kgsl-3d0/devfreq"
  if [ -d "$gdir" ]; then
    gmin="$(read_val "$gdir/min_freq")"
    gmax="$(read_val "$gdir/max_freq")"
    gcur="$(read_val "$gdir/cur_freq")"
    ggov="$(read_val "$gdir/governor")"
    gafreqs="$(read_val "$gdir/available_frequencies")"
    gagovs="$(read_val "$gdir/available_governors")"
    gbusy="$(read_val "$SYS_ROOT/class/kgsl/kgsl-3d0/gpubusy")"
    printf '"gpu":{"supported":true,"min":%s,"max":%s,"cur":%s,"gov":"%s","avail_freqs":"%s","avail_govs":"%s","busy":"%s"},' \
      "${gmin:-0}" "${gmax:-0}" "${gcur:-0}" \
      "$(json_escape "$ggov")" \
      "$(json_escape "$gafreqs")" \
      "$(json_escape "$gagovs")" \
      "$(json_escape "$gbusy")"
  else
    printf '"gpu":{"supported":false},'
  fi

  printf '"thermals":['
  first_t=1
  for z in "$SYS_ROOT"/class/thermal/thermal_zone*; do
    [ -d "$z" ] || continue
    ttype="$(read_val "$z/type")"
    case "$ttype" in
      *cpu*|*soc*|*skin*|*batt*|*shell*)
        ttemp="$(read_val "$z/temp")"
        is_uint "$ttemp" || continue
        [ "$first_t" -eq 0 ] && printf ','
        first_t=0
        printf '{"type":"%s","temp":%s}' "$(json_escape "$ttype")" "$ttemp"
        ;;
    esac
  done
  printf ']}'
  printf '\n'
}

apply_cpu_policy() {
  pname="$1"
  min_f="$2"
  max_f="$3"
  gov="$4"

  if [ -f "$SAFE_FLAG" ]; then
    printf '{"ok":false,"error":"Safe mode is active; writes blocked"}\n'
    return 1
  fi

  p="$SYS_ROOT/devices/system/cpu/cpufreq/$pname"
  if [ ! -d "$p" ]; then
    printf '{"ok":false,"error":"Policy not found: %s"}\n' "$(json_escape "$pname")"
    return 1
  fi

  is_uint "$min_f" && is_uint "$max_f" || {
    printf '{"ok":false,"error":"Invalid frequency integer"}\n'
    return 1
  }
  if [ "$min_f" -gt "$max_f" ]; then
    printf '{"ok":false,"error":"min_freq cannot exceed max_freq"}\n'
    return 1
  fi

  afreqs="$(read_val "$p/scaling_available_frequencies")"
  if [ -n "$afreqs" ]; then
    in_list "$min_f" "$afreqs" && in_list "$max_f" "$afreqs" || {
      printf '{"ok":false,"error":"Frequency not in scaling_available_frequencies"}\n'
      return 1
    }
  fi

  if [ -n "$gov" ]; then
    agovs="$(read_val "$p/scaling_available_governors")"
    in_list "$gov" "$agovs" || {
      printf '{"ok":false,"error":"Governor not supported: %s"}\n' "$(json_escape "$gov")"
      return 1
    }
  fi

  cmd_backup

  cur_max="$(read_val "$p/scaling_max_freq")"
  if [ -n "$cur_max" ] && is_uint "$cur_max" && [ "$min_f" -gt "$cur_max" ]; then
    write_sysfs_checked "$p/scaling_max_freq" "$max_f" || {
      printf '{"ok":false,"error":"Failed writing scaling_max_freq (EPERM or override)"}\n'
      return 1
    }
    write_sysfs_checked "$p/scaling_min_freq" "$min_f" || {
      printf '{"ok":false,"error":"Failed writing scaling_min_freq"}\n'
      return 1
    }
  else
    write_sysfs_checked "$p/scaling_min_freq" "$min_f" || {
      printf '{"ok":false,"error":"Failed writing scaling_min_freq"}\n'
      return 1
    }
    write_sysfs_checked "$p/scaling_max_freq" "$max_f" || {
      printf '{"ok":false,"error":"Failed writing scaling_max_freq (EPERM or override)"}\n'
      return 1
    }
  fi

  if [ -n "$gov" ]; then
    write_sysfs_checked "$p/scaling_governor" "$gov" || {
      printf '{"ok":false,"error":"Failed writing scaling_governor"}\n'
      return 1
    }
  fi

  log_msg "INFO" "Applied $pname: min=$min_f max=$max_f gov=$gov"
  printf '{"ok":true,"policy":"%s","min":%s,"max":%s,"gov":"%s"}\n' \
    "$(json_escape "$pname")" "$min_f" "$max_f" "$(json_escape "$gov")"
  return 0
}

cmd_set_gpu() {
  min_f="$1"
  max_f="$2"
  gov="$3"
  if [ -f "$SAFE_FLAG" ]; then
    printf '{"ok":false,"error":"Safe mode is active; writes blocked"}\n'
    return 1
  fi
  gdir="$SYS_ROOT/class/kgsl/kgsl-3d0/devfreq"
  [ -d "$gdir" ] || {
    printf '{"ok":false,"error":"GPU devfreq not available"}\n'
    return 1
  }
  is_uint "$min_f" && is_uint "$max_f" || {
    printf '{"ok":false,"error":"Invalid GPU frequency"}\n'
    return 1
  }
  [ "$min_f" -le "$max_f" ] || {
    printf '{"ok":false,"error":"GPU min cannot exceed max"}\n'
    return 1
  }
  afreqs="$(read_val "$gdir/available_frequencies")"
  if [ -n "$afreqs" ]; then
    in_list "$min_f" "$afreqs" && in_list "$max_f" "$afreqs" || {
      printf '{"ok":false,"error":"GPU freq not in available_frequencies"}\n'
      return 1
    }
  fi
  cmd_backup
  cur_max="$(read_val "$gdir/max_freq")"
  if [ -n "$cur_max" ] && is_uint "$cur_max" && [ "$min_f" -gt "$cur_max" ]; then
    write_sysfs_checked "$gdir/max_freq" "$max_f" || { printf '{"ok":false,"error":"GPU max write failed"}\n'; return 1; }
    write_sysfs_checked "$gdir/min_freq" "$min_f" || { printf '{"ok":false,"error":"GPU min write failed"}\n'; return 1; }
  else
    write_sysfs_checked "$gdir/min_freq" "$min_f" || { printf '{"ok":false,"error":"GPU min write failed"}\n'; return 1; }
    write_sysfs_checked "$gdir/max_freq" "$max_f" || { printf '{"ok":false,"error":"GPU max write failed"}\n'; return 1; }
  fi
  if [ -n "$gov" ]; then
    agovs="$(read_val "$gdir/available_governors")"
    in_list "$gov" "$agovs" || { printf '{"ok":false,"error":"GPU governor unsupported"}\n'; return 1; }
    write_sysfs_checked "$gdir/governor" "$gov" || { printf '{"ok":false,"error":"GPU gov write failed"}\n'; return 1; }
  fi
  log_msg "INFO" "Applied GPU: min=$min_f max=$max_f gov=$gov"
  printf '{"ok":true,"min":%s,"max":%s,"gov":"%s"}\n' "$min_f" "$max_f" "$(json_escape "$gov")"
}

pick_freq_by_pct() {
  freqs="$1"
  pct="$2"
  count=0
  for f in $freqs; do count=$((count + 1)); done
  [ "$count" -eq 0 ] && return 1
  idx=$(( (count - 1) * pct / 100 + 1 ))
  [ "$idx" -lt 1 ] && idx=1
  [ "$idx" -gt "$count" ] && idx="$count"
  i=1
  for f in $freqs; do
    if [ "$i" -eq "$idx" ]; then
      printf '%s' "$f"
      return 0
    fi
    i=$((i + 1))
  done
}

cmd_preset() {
  mode="$1"
  if [ -f "$SAFE_FLAG" ]; then
    printf '{"ok":false,"error":"Safe mode is active"}\n'
    return 1
  fi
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
    in_list "schedutil" "$agovs" && def_gov="schedutil"

    case "$mode" in
      eco)
        apply_cpu_policy "$pname" "$f_min" "$f_eco" "$def_gov" >/dev/null || return 1
        ;;
      balance)
        apply_cpu_policy "$pname" "$f_min" "$f_max" "$def_gov" >/dev/null || return 1
        ;;
      performance)
        apply_cpu_policy "$pname" "$f_mid" "$f_max" "$def_gov" >/dev/null || return 1
        ;;
      lock_max)
        gov_perf="$def_gov"
        in_list "performance" "$agovs" && gov_perf="performance"
        apply_cpu_policy "$pname" "$f_max" "$f_max" "$gov_perf" >/dev/null || return 1
        ;;
      *)
        printf '{"ok":false,"error":"Unknown preset"}\n'
        return 1
        ;;
    esac
  done
  log_msg "INFO" "Applied preset: $mode"
  printf '{"ok":true,"preset":"%s"}\n' "$(json_escape "$mode")"
}

cmd_reset() {
  if [ ! -f "$BACKUP_FILE" ]; then
    printf '{"ok":false,"error":"No stock backup found"}\n'
    return 1
  fi
  . "$BACKUP_FILE"
  for p in "$SYS_ROOT"/devices/system/cpu/cpufreq/policy*; do
    [ -d "$p" ] || continue
    pname="$(basename "$p")"
    eval "bmin=\${${pname}_min:-}"
    eval "bmax=\${${pname}_max:-}"
    eval "bgov=\${${pname}_gov:-}"
    if [ -n "$bmin" ] && [ -n "$bmax" ]; then
      rm -f "$SAFE_FLAG" 2>/dev/null
      apply_cpu_policy "$pname" "$bmin" "$bmax" "$bgov" >/dev/null || true
    fi
  done
  if [ -n "${gpu_min:-}" ] && [ -n "${gpu_max:-}" ]; then
    cmd_set_gpu "$gpu_min" "$gpu_max" "${gpu_gov:-}" >/dev/null || true
  fi
  log_msg "INFO" "Restored stock frequencies and governors"
  printf '{"ok":true,"restored":true}\n'
}

cmd_safemode() {
  action="$1"
  if [ "$action" = "on" ]; then
    cmd_reset >/dev/null 2>&1 || true
    touch "$SAFE_FLAG"
    log_msg "WARN" "Safe mode enabled"
    printf '{"ok":true,"safemode":1}\n'
  else
    rm -f "$SAFE_FLAG"
    log_msg "INFO" "Safe mode disabled"
    printf '{"ok":true,"safemode":0}\n'
  fi
}

cmd_diag() {
  printf '=== OP12 CPU GOVERNOR PRO DIAGNOSTIC ===\n'
  printf 'Timestamp: %s\n' "$(date 2>/dev/null)"
  printf 'Snapshot:\n'
  cmd_snapshot
  printf '\nBackup:\n'
  cat "$BACKUP_FILE" 2>/dev/null || echo 'none'
  printf '\nRecent Logs:\n'
  tail -n 40 "$LOG_FILE" 2>/dev/null || echo 'none'
}

case "${1:-}" in
  snapshot) cmd_snapshot ;;
  backup) cmd_backup "${2:-0}" && printf '{"ok":true}\n' ;;
  set_cpu) apply_cpu_policy "$2" "$3" "$4" "$5" ;;
  set_gpu) cmd_set_gpu "$2" "$3" "$4" ;;
  preset) cmd_preset "$2" ;;
  reset) cmd_reset ;;
  safemode) cmd_safemode "$2" ;;
  diag) cmd_diag ;;
  *)
    printf '{"ok":false,"error":"Usage: op12_ctl.sh {snapshot|backup|set_cpu|set_gpu|preset|reset|safemode|diag}"}\n'
    exit 1
    ;;
esac
