#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DAEMON="$ROOT/app/src/main/assets/fps/fps_daemon.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
for pair in 'capacity:72' 'current_now:-1250000' 'current_avg:-900000' 'voltage_now:3987000' 'charge_counter:3141000' 'charge_full:5220000' 'charge_full_design:5160000' 'temp:407' 'status:Not charging'; do
  printf '%s\n' "${pair#*:}" > "$TMP/${pair%%:*}"
done
# Load only the pure sysfs producer helpers, without starting the root daemon loop.
sed -n '/^BATTERY_SYSFS_ROOT=/,/^publish_telemetry() {/p' "$DAEMON" | sed '$d' > "$TMP/helpers.sh"
# Override root before the helper is evaluated.
{ echo "ROG_BATTERY_SYSFS_ROOT='$TMP'"; cat "$TMP/helpers.sh"; echo 'battery_telemetry';
  echo 'printf "%s|%s|%s|%s|%s|%s|%s\\n" "$B_LEVEL" "$B_CURRENT" "$B_VOLT" "$B_COUNTER" "$B_TEMP" "$B_STATUS" "$BS_OK"';
  echo 'printf "%s|%s|%s\\n" "$BV_battery_current_ua" "$BV_battery_charge_counter_uah" "$BV_battery_temp_deci_c"';
} > "$TMP/run.sh"
OUT="$(bash "$TMP/run.sh")"
EXPECTED=$'72|-1250000|3987000|3141000|407|Not charging|1\n1|1|1'
if [[ "$OUT" == "$EXPECTED" ]]; then echo 'BATTERY PRODUCER PASS'; else printf 'BATTERY PRODUCER FAIL\nExpected:\n%s\nGot:\n%s\n' "$EXPECTED" "$OUT"; exit 1; fi
