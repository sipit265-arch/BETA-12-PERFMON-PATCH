#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
MAIN="$ROOT/app/src/main/java/com/kynos88/rogbattery/MainActivity.kt"
READER="$ROOT/app/src/main/java/com/kynos88/rogbattery/DeviceDashboardReader.kt"
BUILD="$ROOT/app/build.gradle.kts"
# Source trace for assertions that intentionally follow later agreed changes (not the DEV39 text):
#  - 'STATS & OPTIONS' label: CHANGELOG-V63-GLASS.md (line 88).
#  - Battery rows (learned/FG/design capacity, health): CHANGELOG-V75-TELEMETRY-AUDIT-ID.md (line 24), CHANGELOG-V80 (health cap).
#  - zRAM Total/Used always visible: CHANGELOG-DEV41-AUDIT-FIXES.md (line 6).
#  - zRAM SOURCE is NOT settled: DEV39 says mm_stat+disksize; V87 reads /proc/swaps. This check accepts either kernel source
#    and must be decided by the owner (see PENDING in the report). Do not tighten or loosen it further without that decision.
pass=0; fail=0
zram_kernel_backed(){ grep -Fq "/sys/block/zram0/mm_stat" "$READER" || grep -Fq "awk '/zram/" "$READER"; }
version_at_least_57(){ local v; v=$(sed -n "s/.*versionCode = \([0-9]*\).*/\1/p" "$BUILD" | head -n 1); [ "${v:-0}" -ge 57 ]; }
check(){ local label="$1"; shift; if "$@"; then echo "PASS $label"; ((pass+=1)); else echo "FAIL $label"; ((fail+=1)); fi; }
contains(){ grep -Fq "$2" "$1"; }
not_contains(){ ! grep -Eiq "$2" "$1"; }
check 'merged HOME navigation (no Dashboard tab)' contains "$MAIN" 'val navPageIndexes = intArrayOf(0, 1, 2, 3)'
check 'Live Monitor UI removed' not_contains "$MAIN" 'Live Monitor|Live monitor|liveMonitor|LiveMonitor'
check 'CPU card opens CPU detail' contains "$MAIN" 'onClick = { showDashboardCpu() }'
check 'GPU card opens GPU detail' contains "$MAIN" 'onClick = { showDashboardGpu() }'
check 'Memory card opens Memory detail' contains "$MAIN" 'onClick = { showDashboardMemory() }'
check 'System card opens System detail' contains "$MAIN" 'onClick = { showDashboardSystem() }'
check 'Battery card exposes one FKM stats/options action' contains "$MAIN" 'fkmOutlinedButton("STATS & OPTIONS", R.drawable.fkm_ic_settings) { showBatteryMonitorDetail() }'
check 'Battery card includes learned / FG / design capacity' contains "$MAIN" 'FkmRow("Learned full capacity: $capacityText")' && grep -Fq 'FkmRow("FG estimated capacity: $fgEstimatedText")' "$MAIN" && grep -Fq 'FkmRow("Design capacity: $designCapacityText")' "$MAIN"
check 'Battery card includes level/status/health/current/voltage/temperature' contains "$MAIN" 'FkmRow("Charge level: $levelText")' && grep -Fq 'FkmRow("Status: ${sensorsNow.status ?: englishText(batteryStatus())}")' "$MAIN" && grep -Fq 'FkmRow("Health: $healthText")' "$MAIN" && grep -Fq 'FkmRow("Current: $currentText")' "$MAIN" && grep -Fq 'FkmRow("Voltage: $voltageText")' "$MAIN" && grep -Fq 'FkmRow("Temperature: $tempRounded")' "$MAIN"
check 'RAM uses ActivityManager.MemoryInfo' contains "$READER" 'manager.getMemoryInfo(info)'
check 'RAM available uses availMem' contains "$READER" 'info.availMem'
check 'zRAM card shows Total and Used, Unavailable fallback (DEV41)' grep -Eq 'FkmRow\("Total: \$\{(zTotal\?\.let|when)' "$MAIN" && grep -Eq 'FkmRow\("Used: \$\{(zUsed\?\.let|when)' "$MAIN"
check 'zRAM is kernel-backed (mm_stat+disksize per DEV39, or /proc/swaps as in V87; PENDING owner decision)' zram_kernel_backed
check 'Kernel build user/host exposed' contains "$READER" 'kernelBuildUserHost'
check 'Kernel compiler and build date parsed' contains "$READER" 'kernelCompiler' && grep -Fq 'kernelBuildDate' "$READER"
check 'System card shows architecture' contains "$MAIN" 'Architecture: $it'
check 'Memory detail page exists' contains "$MAIN" 'private fun memoryDetailText()'
check 'System detail page exists' contains "$MAIN" 'private fun systemDetailText()'
check 'Battery Monitor options remain accessible' contains "$MAIN" 'batteryMonitorDetail.addView(primaryButton("OPTIONS") { showOptions() })'
check 'APK versionCode is at or above UI4 level (57)' version_at_least_57
echo "RESULT PASS=$pass FAIL=$fail"
(( fail == 0 ))
