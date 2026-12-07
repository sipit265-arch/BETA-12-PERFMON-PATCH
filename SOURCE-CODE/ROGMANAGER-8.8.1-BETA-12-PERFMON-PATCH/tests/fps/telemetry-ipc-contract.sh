#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SESSION="$ROOT/app/src/main/java/com/kynos88/rogbattery/FpsSession.kt"
IPC="$ROOT/app/src/main/java/com/kynos88/rogbattery/TelemetryIpc.kt"
DAEMON="$ROOT/app/src/main/assets/fps/fps_daemon.sh"
BATTERY_READER="$ROOT/app/src/main/java/com/kynos88/rogbattery/BatterySensorReader.kt"
pass=0; fail=0
ok(){ if [ "$1" = true ]; then echo "PASS $2"; pass=$((pass+1)); else echo "FAIL $2"; fail=$((fail+1)); fi; }
read_block="$(sed -n '/fun readLatest(): FpsSnapshot? {/,/^    }/p' "$SESSION")"
ok "$(grep -q 'TelemetryIpc.latest()' <<<"$read_block" && ! grep -q 'rootOut\|RootShellSession' <<<"$read_block" && echo true || echo false)" "FPS polling reads the in-process IPC snapshot only"
ok "$(grep -q 'FileObserver' "$IPC" && grep -q 'FileObserver.MOVED_TO' "$IPC" && echo true || echo false)" "app observes atomic rename events directly"
ok "$(grep -q 'File(context.cacheDir, "ipc")' "$IPC" && echo true || echo false)" "IPC resides in app cache/ipc"
ok "$(grep -q 'fps_stats_b64' "$IPC" && grep -q 'Base64.decode' "$IPC" && echo true || echo false)" "per-tick frame stats are transported in the same snapshot"
ok "$(grep -q 'chmod 0644' "$DAEMON" && grep -q 'chown.*IPC_UID' "$DAEMON" && echo true || echo false)" "daemon sets app-readable permissions and app ownership"
ok "$(grep -q 'telemetry.state.tmp' "$DAEMON" && grep -q 'mv -f.*telemetry.state' "$DAEMON" && echo true || echo false)" "telemetry snapshot uses temp file and atomic rename"
ok "$(grep -q 'ROG_TELEMETRY_IPC' "$DAEMON" && grep -q 'ipc.version' "$DAEMON" && echo true || echo false)" "daemon advertises IPC-capable runtime"
# Independent consumer leases and target lease (P4).
BATTERY="$ROOT/app/src/main/java/com/kynos88/rogbattery/BatteryMonitorService.kt"
RECORDER="$ROOT/app/src/main/java/com/kynos88/rogbattery/FpsRecorderService.kt"
SESSION="$ROOT/app/src/main/java/com/kynos88/rogbattery/FpsSession.kt"
ok "$(grep -q 'heartbeat(consumer: String)' "$IPC" && grep -q 'heartbeatFpsTarget' "$IPC" && grep -q 'stopConsumer' "$IPC" && grep -q 'perfmon' "$IPC" && echo true || echo false)" "FPS, battery and PerfMon have separate app-owned heartbeat APIs"
ok "$(grep -q 'TelemetryIpc.heartbeat(\"battery\")' "$BATTERY" && grep -q 'FpsDaemon.ensureRunning' "$BATTERY" && grep -q 'stopConsumer(\"battery\")' "$BATTERY" && echo true || echo false)" "Battery Monitor registers/releases lease and cancels pending lifecycle work"
ok "$(grep -q 'TelemetryIpc.heartbeat(\"fps\")' "$SESSION" && grep -q 'heartbeatFpsTarget' "$SESSION" && echo true || echo false)" "FPS consumer and FPS target renew independently"
ok "$(grep -q 'releaseConsumer' "$RECORDER" && ! grep -q 'FpsDaemon.kill' "$RECORDER" && echo true || echo false)" "closing FPS HUD no longer kills shared telemetry daemon"
ok "$(grep -q 'battery.heartbeat' "$DAEMON" && grep -q 'fps.heartbeat' "$DAEMON" && grep -q 'perfmon.heartbeat' "$DAEMON" && grep -q 'fps_target.heartbeat' "$DAEMON" && echo true || echo false)" "daemon distinguishes consumer leases from FPS target lease"
ok "$(grep -qF "printf '3\\n'" "$DAEMON" && grep -q '== \"3\"' "$SESSION" && echo true || echo false)" "IPC lifecycle protocol is versioned as v3 (schema v2 payload)"

ok "$(grep -q 'schema=2' "$DAEMON" && grep -q 'end_marker=ROG_TELEMETRY_END' "$DAEMON" && grep -q 'timestamp_ms' "$DAEMON" && grep -q 'uptime_ms' "$DAEMON" && echo true || echo false)" "schema-v2 snapshot carries sequence, clocks and end marker"
ok "$(grep -q 'end_marker' "$IPC" && grep -q 'timestamp_ms' "$IPC" && grep -q 'now - ts > 5_000L' "$IPC" || grep -q 'now - timestamp > 5_000L' "$IPC" && echo true || echo false)" "reader rejects incomplete and stale snapshots"
ok "$(grep -q 'field battery_current_ua' "$DAEMON" && grep -q 'field battery_voltage_uv' "$DAEMON" && grep -q 'field battery_charge_counter_uah' "$DAEMON" && grep -q 'read_node()' "$DAEMON" && echo true || echo false)" "sysfs battery producer exports current, voltage and charge counter"
ok "$(grep -q 'readTelemetryIpc()' "$BATTERY_READER" && grep -q 'TelemetryIpc.latest()' "$BATTERY_READER" && grep -q 'val preliminary = merge(direct, sharedIpc)' "$BATTERY_READER" && echo true || echo false)" "BatterySensorReader consumes fresh IPC fields as a fallback before legacy root sampling"
echo "RESULT PASS=$pass FAIL=$fail"
[ "$fail" -eq 0 ]
