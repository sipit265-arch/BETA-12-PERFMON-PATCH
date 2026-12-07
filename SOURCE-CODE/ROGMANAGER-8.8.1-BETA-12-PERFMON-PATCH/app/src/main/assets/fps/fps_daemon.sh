#!/system/bin/sh
# ROG MANAGER FPS daemon (root). Usage: sh fps_daemon.sh <workdir>
# Lifecycle: FPS, Battery Monitor and PerfMon hold independent telemetry leases; FPS target has a separate lease.
# Closing one consumer releases only its own lease; the others can keep telemetry alive.
# target_pkg.txt = package name, or "auto" (follow the last game in front; ROG MANAGER and systemui are ignored).
# Files: running.flag, mode.txt, target_pkg.txt, fps_target.heartbeat, ipc battery/fps consumer heartbeats,
#        fps.txt (legacy latest line), pkg.txt (legacy package), fps.tick (atomic tick + package), fps.txt.pid (this shell's PID).
# Line: MINIMAL -> "status" ; FULL -> "status|cpuTemp|gpuFreq|socTemp|core0:core1:..."
# status: FPS with 1 decimal | "bg" (target not in foreground, auto-pause) | "nofps" (target in front, no layer yet)

export PATH="/data/adb/ksu/bin:/system/bin:/system/xbin:/vendor/bin:${PATH:-}"
D="$1"
IPC_DIR="${ROG_TELEMETRY_IPC:-}"
IPC_UID="${ROG_TELEMETRY_UID:-}"
cd "$D" || exit 1
# Atomic lock prevents duplicate daemons after repeated service starts.
if ! mkdir daemon.lock 2>/dev/null; then
  old=$(cat fps.txt.pid 2>/dev/null)
  if [ -n "$old" ] && [ -r "/proc/$old/cmdline" ] && tr '\000' ' ' < "/proc/$old/cmdline" | grep -q '[f]ps_daemon.sh'; then exit 0; fi
  rm -rf daemon.lock
  mkdir daemon.lock 2>/dev/null || exit 0
fi
echo $$ > fps.txt.pid
[ -z "$IPC_DIR" ] || printf '3\n' > "$D/ipc.version"
# Stale per-tick windows from an earlier daemon must never bind to a new seq.
rm -f stats.[0-9]* stats.tmp
RUN=1
trap 'RUN=0' TERM INT HUP

cleanup() {
  # Only disable timestats when this daemon enabled it.
  if [ "$TSTATS" -eq 1 ]; then sf_timestats -disable >/dev/null 2>&1; fi
  rm -f fps.txt.pid heartbeat ipc.version target_pkg.txt stats.tmp fps.tick fps.tick.tmp stats.[0-9]*
  rm -rf daemon.lock
}
trap 'RUN=0' TERM INT HUP

# cleanup is centralized after the loop

TSTATS=0

# SurfaceFlinger command seam for deterministic host regression tests. Production
# always uses Android dumpsys; the fake binary is honored only in explicit test mode.
sf_timestats() {
  if [ "${ROG_TEST_MODE:-0}" = "1" ] && [ -n "${ROG_TEST_DUMPSYS_BIN:-}" ] && [ -x "$ROG_TEST_DUMPSYS_BIN" ]; then
    "$ROG_TEST_DUMPSYS_BIN" SurfaceFlinger --timestats "$@"
  else
    dumpsys SurfaceFlinger --timestats "$@"
  fi
}

SELF=com.kynos88.rog
AUTO_PKG=""
MODE=FULL
read_mode() {
  case "$(cat mode.txt 2>/dev/null)" in
    MINIMAL) MODE=MINIMAL ;;
    *) MODE=FULL ;;
  esac
}

# Route foreground queries through the same explicit fake binary in host tests.
# In production this is exactly the Android dumpsys command.
rog_dumpsys() {
  if [ "${ROG_TEST_MODE:-0}" = "1" ] && [ -n "${ROG_TEST_DUMPSYS_BIN:-}" ] && [ -x "$ROG_TEST_DUMPSYS_BIN" ]; then
    "$ROG_TEST_DUMPSYS_BIN" "$@"
  else
    dumpsys "$@"
  fi
}

# Foreground package: mFocusedApp, then mCurrentFocus, then the resumed activity. systemui is ignored.
pick_pkg() { sed -n 's/.*[ {]\([A-Za-z][A-Za-z0-9_.]*\)\/[^ }]*.*/\1/p' | head -n 1; }
fg_pkg() {
  p=$(rog_dumpsys window 2>/dev/null | grep -m1 'mFocusedApp' | pick_pkg)
  case "$p" in ''|com.android.systemui) p=$(rog_dumpsys window 2>/dev/null | grep -m1 'mCurrentFocus' | pick_pkg) ;; esac
  case "$p" in ''|com.android.systemui) p=$(rog_dumpsys activity activities 2>/dev/null | grep -m1 -E 'topResumedActivity|mResumedActivity' | pick_pkg) ;; esac
  case "$p" in ''|com.android.systemui) p=$(rog_dumpsys activity top 2>/dev/null | sed -n 's/.*ACTIVITY \([A-Za-z][A-Za-z0-9_.]*\)\/.*/\1/p' | head -n 1) ;; esac
  case "$p" in ''|com.android.systemui) ;; *) echo "$p" ;; esac
}

# FPS of the layer that belongs to package $1. The timestats dump has no FPS field; it has totalFrames per layer.
# The daemon clears timestats after each active sample; averageFPS is preferred when present.
fps_of() {
  # The window is written as stats.<seq> for the tick that publish_line writes next, BEFORE that tick is published.
  # The app reads fps.tick first and then stats.<seq> of that tick, so a later window can never replace the one
  # belonging to the tick being read. Only the last three windows are kept.
  n=$((TICK_SEQ + 1))
  { echo "# tick=$n"; sf_timestats -dump 2>/dev/null; } > stats.tmp 2>/dev/null
  mv stats.tmp "stats.$n" 2>/dev/null
  rm -f "stats.$((n - 3))"
  awk -v p="$1" '
    # Package of a layer name such as "SurfaceView[com.game/com.game.Main](BLAST)#1" or "com.game/com.game.Main#2".
    # Exact equality is required later; "com.game" must never match "com.game.lite".
    function layer_pkg(s,  t) {
      t = s
      if (match(t, /\[[A-Za-z0-9_.]+\//)) return substr(t, RSTART + 1, RLENGTH - 2)
      if (match(t, /^[A-Za-z0-9_.]+\//)) return substr(t, 1, RLENGTH - 1)
      return ""
    }
    function commit_layer() {
      if (layerMatch && layerFrames >= 0) {
        # Rank by frame count first, average rate second. Layer-name
        # heuristics are only a final tie-breaker, never the primary selector.
        priority = (index(name, "SurfaceView") > 0 ? 2 : (index(name, "BLAST") > 0 ? 1 : 0))
        rate = (layerRate > 0 ? layerRate : 0)
        if (layerFrames > bestFrames || (layerFrames == bestFrames && rate > bestRate) ||
            (layerFrames == bestFrames && rate == bestRate && priority > bestPriority)) {
          bestPriority = priority; bestFrames = layerFrames; bestRate = rate
        }
      }
    }
    /^statsStart = / { v = $0; sub(/^statsStart = /, "", v); t0 = v + 0 }
    /^statsEnd = /   { v = $0; sub(/^statsEnd = /, "", v);   t1 = v + 0 }
    /^layerName = /  { commit_layer(); name = $0; sub(/^layerName = /, "", name); layerMatch = (layer_pkg(name) == p); layerFrames = -1; layerRate = 0; next }
    /^packageName = / { pkg = $0; sub(/^packageName = /, "", pkg); if (pkg != "") layerMatch = (pkg == p); next }
    /^totalFrames = / && layerMatch { v = $0; sub(/^totalFrames = /, "", v); layerFrames = v + 0 }
    /^averageFPS = / && layerMatch { v = $0; sub(/^averageFPS = /, "", v); layerRate = v + 0 }
    END {
      commit_layer()
      if (bestRate > 0) printf "%.1f", bestRate
      else if (bestFrames > 0 && t1 > t0) {
        elapsed = t1 - t0
        # SurfaceFlinger timestamps are commonly nanoseconds; some builds
        # expose milliseconds or seconds. Normalize conservatively.
        if (elapsed > 1000000) elapsed = elapsed / 1000000000
        else if (elapsed > 10) elapsed = elapsed / 1000
        if (elapsed > 0 && elapsed <= 10) printf "%.1f", bestFrames / elapsed
        else printf "nofps"
      }
      else printf "nofps"
    }' "stats.$n" 2>/dev/null
}

thermal_max() { # $1 = shell case pattern; prints the hottest valid sensor in Celsius
  max=0
  for z in /sys/class/thermal/thermal_zone*; do
    [ -r "$z/type" ] && [ -r "$z/temp" ] || continue
    type=$(cat "$z/type" 2>/dev/null); t=$(cat "$z/temp" 2>/dev/null)
    case "$type" in $1) ;; *) continue ;; esac
    case "$t" in ''|*[!0-9]*) continue ;; esac
    [ "$t" -gt 0 ] 2>/dev/null && [ "$t" -lt 150000 ] 2>/dev/null || continue
    [ "$t" -gt "$max" ] && max=$t
  done
  [ "$max" -gt 0 ] && echo $((max / 1000)) || echo -
}

cpu_peak() {
  core=0; sub=0
  for z in /sys/class/thermal/thermal_zone*; do
    [ -r "$z/type" ] && [ -r "$z/temp" ] || continue
    type=$(cat "$z/type" 2>/dev/null); t=$(cat "$z/temp" 2>/dev/null)
    case "$t" in ''|*[!0-9]*) continue ;; esac
    [ "$t" -gt 0 ] 2>/dev/null && [ "$t" -lt 150000 ] 2>/dev/null || continue
    case "$type" in
      cpu-1-[0-7]-usr|cpu-[0-9]-[0-9]-usr|cpu-[0-9][0-9]-[0-9]-usr) [ "$t" -gt "$core" ] && core=$t;;
      cpuss-[0-9]*-usr) [ "$t" -gt "$sub" ] && sub=$t;;
    esac
  done
  [ "$core" -gt 0 ] && echo $((core / 1000)) || { [ "$sub" -gt 0 ] && echo $((sub / 1000)) || echo -; }
}
CPU_T=-; SOC_T=-; GPU_T=-; GPU=-; CORES=-
# Heavy telemetry, refreshed every 4 ticks while a valid FPS is being recorded (FULL mode).
telemetry() {
  CPU_T=$(cpu_peak)
  SOC_T=$(thermal_max '*soc*')
  [ "$SOC_T" = "-" ] && SOC_T=$(thermal_max '*tsens*')
  GPU_T=$(thermal_max 'gpuss-*')
  [ "$GPU_T" = "-" ] && GPU_T=$(thermal_max 'gpu_tmu*')
  [ "$GPU_T" = "-" ] && GPU_T=$(thermal_max '*gpu*')
  GPU=-
  hz=$(cat /sys/class/kgsl/kgsl-3d0/gpuclk 2>/dev/null)
  [ -n "$hz" ] || hz=$(cat /sys/class/kgsl/kgsl-3d0/devfreq/cur_freq 2>/dev/null)
  if [ -n "$hz" ] && [ "$hz" -gt 100000 ] 2>/dev/null; then GPU=$(( hz / 1000000 ))
  elif [ -n "$hz" ] && [ "$hz" -gt 0 ] 2>/dev/null; then GPU="$hz"
  elif [ -r /sys/kernel/ged/hal/current_freqency ]; then GPU=$(cat /sys/kernel/ged/hal/current_freqency 2>/dev/null)
  elif [ -r /proc/gpufreq/gpufreq_cur_freq ]; then GPU=$(cat /proc/gpufreq/gpufreq_cur_freq 2>/dev/null)
  fi
  CORES=$(for c in /sys/devices/system/cpu/cpu[0-9]*; do
    f=$(cat "$c/cpufreq/scaling_cur_freq" 2>/dev/null)
    printf '%s:' "${f:--}"
  done | sed 's/:$//')
}

tick=0
IDLE_TICKS=0
# Every published line carries a monotonic tick sequence and the uptime (ms) of the tick, in ONE file,
# so the app always reads a matching (seq, ts, line) triple. fps.txt is kept for older readers.
# Line format of fps.tick: "<seq> <uptime_ms> <line> <package-or-dash>"; package is bound atomically to this tick.
# Sequence base = uptime in ms, so a restarted daemon starts ABOVE every seq of the previous daemon in this boot
# (each tick takes at least one ms of uptime). Without a readable uptime the base is 0 (older behaviour).
TICK_SEQ=$(awk '{printf "%d", $1 * 1000}' /proc/uptime 2>/dev/null)
case "$TICK_SEQ" in ''|*[!0-9]*) TICK_SEQ=0 ;; esac
TICK_PKG=-
# Heartbeat mtimes use wall-clock seconds (stat -c %Y), independent from Android elapsedRealtime.
beat_fresh() {
  [ -f "$1" ] || return 1
  _now=$(date +%s 2>/dev/null); _beat=$(stat -c %Y "$1" 2>/dev/null)
  case "$_now:$_beat" in *[!0-9:]*|:*) return 1 ;; esac
  [ $((_now - _beat)) -ge 0 ] && [ $((_now - _beat)) -le 30 ]
}
consumer_active() {
  beat_fresh "$IPC_DIR/battery.heartbeat" || beat_fresh "$IPC_DIR/fps.heartbeat" || beat_fresh "$IPC_DIR/perfmon.heartbeat"
}
publish_line() {
  TICK_SEQ=$((TICK_SEQ + 1))
  _pl_ts=$(awk '{printf "%d", $1 * 1000}' /proc/uptime 2>/dev/null); [ -n "$_pl_ts" ] || _pl_ts=-1
  echo "$1" > fps.tmp && mv fps.tmp fps.txt
  # Package and FPS payload are published together, so a reader can never pair an old tick with a new pkg.txt.
  echo "$TICK_SEQ $_pl_ts $1 ${TICK_PKG:--}" > fps.tick.tmp && mv fps.tick.tmp fps.tick
}
# Read one sysfs attribute with shell builtins; no cat process is spawned per battery node.
BATTERY_SYSFS_ROOT="${ROG_BATTERY_SYSFS_ROOT:-/sys/class/power_supply/battery}"
read_node() {
  _rn_path="$1"
  _rn_value=""
  if [ -r "$_rn_path" ]; then IFS= read -r _rn_value < "$_rn_path" 2>/dev/null || true; fi
  printf '%s' "$_rn_value"
}
valid_number() {
  case "$1" in
    ''|+) return 1 ;;
    -*) _vn=${1#-}; [ -n "$_vn" ] || return 1; case "$_vn" in *[!0-9]*) return 1;; esac ;;
    +*) _vn=${1#+}; [ -n "$_vn" ] || return 1; case "$_vn" in *[!0-9]*) return 1;; esac ;;
    *) case "$1" in *[!0-9]*) return 1;; esac ;;
  esac
  return 0
}
# Add schema-v2 value and explicit validity/source/error metadata.
field() {
  _f_name="$1"; _f_value="$2"; _f_source="$3"; _f_valid="$4"; _f_error="$5"
  printf '%s.value=%s\n%s.valid=%s\n%s.source=%s\n%s.error=%s\n' \
    "$_f_name" "$_f_value" "$_f_name" "$_f_valid" "$_f_name" "$_f_source" "$_f_name" "$_f_error"
}
battery_telemetry() {
  B_LEVEL=$(read_node "$BATTERY_SYSFS_ROOT/capacity")
  B_CURRENT=$(read_node "$BATTERY_SYSFS_ROOT/current_now")
  B_AVG=$(read_node "$BATTERY_SYSFS_ROOT/current_avg")
  B_VOLT=$(read_node "$BATTERY_SYSFS_ROOT/voltage_now")
  B_COUNTER=$(read_node "$BATTERY_SYSFS_ROOT/charge_counter")
  B_FULL=$(read_node "$BATTERY_SYSFS_ROOT/charge_full")
  B_DESIGN=$(read_node "$BATTERY_SYSFS_ROOT/charge_full_design")
  B_TEMP=$(read_node "$BATTERY_SYSFS_ROOT/temp")
  B_STATUS=$(read_node "$BATTERY_SYSFS_ROOT/status")
  for _pair in "battery_level:$B_LEVEL" "battery_current_ua:$B_CURRENT" "battery_current_avg_ua:$B_AVG" "battery_voltage_uv:$B_VOLT" "battery_charge_counter_uah:$B_COUNTER" "battery_charge_full_uah:$B_FULL" "battery_charge_design_uah:$B_DESIGN" "battery_temp_deci_c:$B_TEMP"; do
    _name=${_pair%%:*}; _value=${_pair#*:}; _ok=0; _err=unavailable
    if valid_number "$_value"; then _ok=1; _err=; fi
    eval "BT_${_name}=\$_value"; eval "BV_${_name}=\$_ok"; eval "BE_${_name}=\$_err"
  done
  case "$B_STATUS" in Charging|Discharging|Full|Not\ charging) BS_OK=1; BS_ERR= ;; *) BS_OK=0; BS_ERR=unavailable ;; esac
}

publish_telemetry() {
  [ -n "$IPC_DIR" ] && [ -d "$IPC_DIR" ] || return 0
  _stats=""
  case "$TICK_SEQ" in ''|*[!0-9]*) ;; *)
    if [ -s "stats.$TICK_SEQ" ] && command -v base64 >/dev/null 2>&1; then
      _stats=$(base64 "stats.$TICK_SEQ" 2>/dev/null | tr -d '\n')
    fi;;
  esac
  battery_telemetry
  _tmp="$IPC_DIR/telemetry.state.tmp.$$"
  _uptime=$(awk '{printf "%d", $1 * 1000}' /proc/uptime 2>/dev/null); valid_number "$_uptime" || _uptime=0
  _timestamp=$(date +%s 2>/dev/null); if valid_number "$_timestamp" && [ "$_timestamp" -gt 0 ] 2>/dev/null; then _timestamp="${_timestamp}000"; else _timestamp=0; fi
  {
    printf 'schema=2\nseq=%s\nuptime_ms=%s\ntimestamp_ms=%s\n' "$TICK_SEQ" "$_uptime" "$_timestamp"
    printf 'fps_tick=%s %s %s %s\n' "$TICK_SEQ" "$_pl_ts" "$1" "${TICK_PKG:--}"
    printf 'fps_line=%s\nfps_pkg=%s\nfps_stats_b64=%s\n' "$1" "${TICK_PKG:--}" "$_stats"
    field fps_line "$1" daemon 1 ''
    field fps_pkg "${TICK_PKG:--}" daemon 1 ''
    field fps_stats_b64 "$_stats" surfaceflinger "$( [ -n "$_stats" ] && echo 1 || echo 0 )" "$( [ -n "$_stats" ] || echo unavailable )"
    field cpu_temp "$CPU_T" thermal  "$( [ "$CPU_T" != - ] && echo 1 || echo 0 )" "$( [ "$CPU_T" != - ] || echo unavailable )"
    field soc_temp "$SOC_T" thermal "$( [ "$SOC_T" != - ] && echo 1 || echo 0 )" "$( [ "$SOC_T" != - ] || echo unavailable )"
    field gpu_temp "$GPU_T" thermal "$( [ "$GPU_T" != - ] && echo 1 || echo 0 )" "$( [ "$GPU_T" != - ] || echo unavailable )"
    field gpu_mhz "$GPU" sysfs "$( [ "$GPU" != - ] && echo 1 || echo 0 )" "$( [ "$GPU" != - ] || echo unavailable )"
    field cpu_cores "$CORES" sysfs "$( [ "$CORES" != - ] && echo 1 || echo 0 )" "$( [ "$CORES" != - ] || echo unavailable )"
    field battery_level "$B_LEVEL" sysfs "$BV_battery_level" "$BE_battery_level"
    field battery_current_ua "$B_CURRENT" sysfs "$BV_battery_current_ua" "$BE_battery_current_ua"
    field battery_current_avg_ua "$B_AVG" sysfs "$BV_battery_current_avg_ua" "$BE_battery_current_avg_ua"
    field battery_voltage_uv "$B_VOLT" sysfs "$BV_battery_voltage_uv" "$BE_battery_voltage_uv"
    field battery_charge_counter_uah "$B_COUNTER" sysfs "$BV_battery_charge_counter_uah" "$BE_battery_charge_counter_uah"
    field battery_charge_full_uah "$B_FULL" sysfs "$BV_battery_charge_full_uah" "$BE_battery_charge_full_uah"
    field battery_charge_design_uah "$B_DESIGN" sysfs "$BV_battery_charge_design_uah" "$BE_battery_charge_design_uah"
    field battery_temp_deci_c "$B_TEMP" sysfs "$BV_battery_temp_deci_c" "$BE_battery_temp_deci_c"
    field battery_status "$B_STATUS" sysfs "$BS_OK" "$BS_ERR"
    printf 'end_marker=ROG_TELEMETRY_END\n'
  } > "$_tmp" || return 0
  chmod 0644 "$_tmp" 2>/dev/null || true
  [ -z "$IPC_UID" ] || chown "$IPC_UID:$IPC_UID" "$_tmp" 2>/dev/null || true
  mv -f "$_tmp" "$IPC_DIR/telemetry.state" 2>/dev/null || rm -f "$_tmp"
}

while [ "$RUN" -eq 1 ] && [ -f running.flag ]; do
  touch heartbeat
  target=$(head -n 1 target_pkg.txt 2>/dev/null | tr -d '\r')
  if ! consumer_active; then
    # No telemetry consumer has renewed its lease. Give services a short restart grace period.
    [ "$TSTATS" -eq 1 ] && sf_timestats -disable >/dev/null 2>&1
    TSTATS=0
    rm -f target_pkg.txt fps_target.heartbeat stats.[0-9]* stats.tmp
    IDLE_TICKS=$((IDLE_TICKS + 1))
    [ "$IDLE_TICKS" -ge 30 ] && break
    sleep 1
    continue
  fi
  IDLE_TICKS=0

  if [ -z "$target" ]; then
    # Telemetry-only consumers: publish low-frequency system telemetry without dumpsys/FPS target work.
    [ "$TSTATS" -eq 1 ] && sf_timestats -disable >/dev/null 2>&1
    TSTATS=0
    rm -f stats.[0-9]* stats.tmp
    if [ "$MODE" = "FULL" ] && [ $((tick % 4)) -eq 0 ]; then telemetry; fi
    TICK_PKG=-
    line="bg|$CPU_T|$GPU|$SOC_T|$CORES|$GPU_T"
    publish_line "$line"
    publish_telemetry "$line"
    tick=$((tick + 1))
    sleep 1
    continue
  fi

  # FPS target lease is separate from telemetry consumer leases; it is checked BEFORE any dumpsys work.
  if ! beat_fresh "$IPC_DIR/fps_target.heartbeat"; then
    # Expired FPS lease (HUD closed, no recording): drop the stale target and stop every FPS poll.
    # Never fall back to "auto". The next pass takes the battery-only path while a battery lease is valid.
    rm -f target_pkg.txt fps_target.heartbeat stats.[0-9]* stats.tmp
    [ "$TSTATS" -eq 1 ] && sf_timestats -disable >/dev/null 2>&1
    TSTATS=0
    [ -f target_pkg.txt ] && sleep 1   # guard against a hot loop if the stale target cannot be removed
    continue
  fi
  read_mode
  fgp=$(fg_pkg)
  if [ "$target" = "auto" ]; then
    # Follow the last game that came to the front. The ROG app and systemui never count as a game.
    case "$fgp" in
      ''|"$SELF"|com.android.systemui) ;;
      *) AUTO_PKG="$fgp" ;;
    esac
    track="$AUTO_PKG"
  else
    track="$target"
  fi

  if [ -z "$track" ] || [ "$fgp" != "$track" ]; then
    fps="bg"
    [ "$TSTATS" -eq 1 ] && sf_timestats -disable >/dev/null 2>&1
    TSTATS=0
    rm -f stats.[0-9]* stats.tmp
  else
    if [ "$TSTATS" -eq 0 ]; then
      sf_timestats -enable >/dev/null 2>&1
      sf_timestats -clear >/dev/null 2>&1
      TSTATS=1
    fi
    fps=$(fps_of "$track")
    [ -z "$fps" ] && fps="nofps"
    # Per-second window: clear after each read so the next value covers the last second only.
    sf_timestats -clear >/dev/null 2>&1
  fi
  echo "$track" > pkg.tmp && mv pkg.tmp pkg.txt

  if [ -n "$track" ]; then TICK_PKG="$track"; else TICK_PKG=-; fi
  if [ $((tick % 2)) -eq 0 ] && [ "$fps" != "bg" ] && [ "$MODE" = "FULL" ]; then telemetry; fi

  if [ "$MODE" = "MINIMAL" ]; then
    line="$fps"
  else
    line="$fps|$CPU_T|$GPU|$SOC_T|$CORES|$GPU_T"
  fi
  publish_line "$line"
  publish_telemetry "$line"

  tick=$((tick + 1))
  sleep 1
done

cleanup
