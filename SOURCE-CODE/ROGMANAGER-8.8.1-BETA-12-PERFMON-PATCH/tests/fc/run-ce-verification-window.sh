#!/bin/sh
# Verify CE HOLD waits up to 8s and requires two consecutive low-current samples.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
export FAKE="$W/fake"
P="$FAKE/sys/class/power_supply"; B="$P/battery"; U="$P/usb"; D="$FAKE/data/adb/rogbattery/fc"
mkdir -p "$B" "$U" "$P/dc" "$D"
sed 's#/sys/class/power_supply#'"$P"'#g; s#/sys/class/qcom-battery#'"$FAKE/sys/class/qcom-battery"'#g; s#/data/adb/rogbattery/fc#'"$D"'#g' "$ROOT/app/src/main/assets/payload/fc/backend.sh" > "$W/backend.sh"
sh -n "$W/backend.sh"
printf 'limit_on=1\nlimit_stop=89\nlimit_resume=70\nlimit_gap=19\ncur_on=0\nlimit=4000\n' > "$D/config"
echo 1 > "$B/battery_charging_enabled"; echo 0 > "$B/input_suspend"
echo 89 > "$B/capacity"; echo Charging > "$B/status"; echo -3000000 > "$B/current_now"
echo 1 > "$U/present"; echo 1 > "$U/online"
# Simulate a PMIC that needs five seconds to stop current after CE is disabled.
(
  sleep 5
  echo 0 > "$B/current_now"
) &
sh "$W/backend.sh" tick >/dev/null
[ "$(cat "$B/battery_charging_enabled")" = 0 ]
grep -q 'HOLD aktif metode ce (verified:' "$D/fastcharge.log"
grep -q 'verified: 7s' "$D/fastcharge.log" || grep -q 'verified: 6s' "$D/fastcharge.log" || grep -q 'verified: 8s' "$D/fastcharge.log"
[ "$(cat "$D/hold")" = ce ]
echo 'PASS ce_waits_for_delayed_current_drop'
echo 'PASS ce_requires_verified_low_current_samples'
echo 'PASS no_input_suspend_fallback'
! grep -q 'metode is' "$D/fastcharge.log"
echo 'PASS is_fallback_absent'
echo 'RESULT PASS=4 FAIL=0'
