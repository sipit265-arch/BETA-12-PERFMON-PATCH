#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
MAIN="$ROOT/app/src/main/java/com/kynos88/rogbattery/MainActivity.kt"
CPU="$ROOT/app/src/main/java/com/kynos88/rogbattery/CpuFrequencySelection.kt"
DASH="$ROOT/app/src/main/java/com/kynos88/rogbattery/DeviceDashboardReader.kt"
BAT="$ROOT/app/src/main/java/com/kynos88/rogbattery/BatteryMonitorService.kt"
pass=0; fail=0
check() { if eval "$2"; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi; }
check 'CPU current clock falls back to scaling_cur_freq without max-cap suppression' "grep -q 'return scalingCurrent?.takeIf { it > 0L }' '$CPU'"
check 'CPU reader still prefers hardware current/average nodes' "grep -q 'cpuinfo_cur_freq' '$DASH' && grep -q 'cpuinfo_avg_freq' '$DASH'"
check 'GPU duplicate Model row removed' "! grep -q 'FkmRow(\"Model: \$gles\")' '$MAIN'"
check 'RAM free percentage complements rounded used percentage' "grep -q 'val freePercent = 100 - usedPercent' '$MAIN'"
check 'Banner uses full-bleed FrameLayout' "grep -q 'val singleHeaderCard = FrameLayout(this)' '$MAIN'"
check 'Banner includes dark gradient overlay' "grep -q 'GradientDrawable.Orientation.BOTTOM_TOP' '$MAIN'"
check 'Banner has Telegram and THEMES overlays' "grep -q 'openTelegramChannel()' '$MAIN' && grep -q 'THEMES  ▾' '$MAIN'"
check 'Version is rendered as two lines' "grep -q 'MODULE v\$module\\\\nAPK v\$apk' '$MAIN'"
check 'ROG temperature statistics refresh on UI loop' "grep -q 'step(\"rogTemperatureStats\")' '$MAIN'"
# Thermal ranges come from one fresh same-snapshot read; the accumulated TemperatureStatsStore.add path was retired.
check 'Battery service samples a fresh thermal snapshot every 5 s' "grep -q 'INTERVAL_MS = 5_000L' '$BAT' && grep -q 'ThermalSnapshotReader.read()' '$BAT'"
check 'APK version is 898 / 8.8.1 Beta-12' "grep -q 'versionCode = 898' '$ROOT/app/build.gradle.kts' && grep -q 'versionName = \"8.8.1 Beta-12\"' '$ROOT/app/build.gradle.kts'"
echo "BATTERY/CPU/UI REGRESSION AUDIT: PASS=$pass FAIL=$fail"
[ "$fail" -eq 0 ]
