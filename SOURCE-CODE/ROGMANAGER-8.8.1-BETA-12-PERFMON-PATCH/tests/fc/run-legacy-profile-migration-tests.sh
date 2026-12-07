#!/bin/sh
# Upgrade from the previous Fast Charging profile (Beta-10 as first shipped): its ownership journal
# (ultimate.journal) and config key (ultimate_fast_on) must be recovered once, exactly, and the ON intent kept.
# Fake sysfs only; NOT a device test.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT INT TERM
export FAKE="$W/fake"
P=$FAKE/sys/class/power_supply; Q=$FAKE/sys/class/qcom-battery; D=$FAKE/data/rogbattery/fc
sed 's#/sys/class/power_supply#$FAKE/sys/class/power_supply#g; s#/sys/class/qcom-battery#$FAKE/sys/class/qcom-battery#g; s#/data/adb/rogbattery/fc#$FAKE/data/rogbattery/fc#g' "$ROOT/app/src/main/assets/payload/fc/backend.sh" > "$W/backend.sh"
sh -n "$W/backend.sh" || { echo "FAIL syntax"; exit 1; }
cd "$W"
PASS=0; FAIL=0
ok(){ if [ "$2" = "$3" ]; then echo "PASS $1"; PASS=$((PASS+1)); else echo "FAIL $1 expected=[$3] got=[$2]"; FAIL=$((FAIL+1)); fi; }
b(){ sh backend.sh "$@" 2>/dev/null; }
legacy_state(){ # $1 = ultimate_fast_on value; device as the previous build left it while ON
  rm -rf "$FAKE"; mkdir -p "$P/battery" "$P/main" "$P/usb" "$Q" "$D"
  echo 5900000 > "$P/battery/constant_charge_current_max"; echo 3000000 > "$P/main/constant_charge_current_max"
  echo 1 > "$P/battery/battery_charging_enabled"; echo 0 > "$P/battery/input_suspend"
  echo 1 > "$P/battery/step_charging_enabled"; echo 0 > "$P/battery/restricted_charging"
  echo 50 > "$P/battery/capacity"; echo 30 > "$P/battery/temp"; echo Charging > "$P/battery/status"
  echo 1 > "$P/usb/present"; echo 1 > "$P/usb/online"; echo 2000000 > "$P/battery/current_now"; echo 4000000 > "$P/battery/voltage_now"
  echo 5900000 > "$Q/restrict_cur"; echo 0 > "$Q/restrict_chg"
  printf '%s\n' "$Q/restrict_cur|1000000|5900000" "$Q/restrict_chg|1|0" > "$D/ultimate.journal"
  echo 5900000 > "$D/ultimate.state"
  printf 'fc_policy_version=2\nultimate_fast_on=%s\ncur_on=0\n' "$1" > "$D/config"
}
echo "== M1 previous profile was ON: journal recovered, intent carried, new profile applied"
legacy_state 1
b reapply >/dev/null
ok legacy_journal_gone "$([ ! -s "$D/ultimate.journal" ] && echo yes || echo no)" yes
ok legacy_state_gone "$([ ! -e "$D/ultimate.state" ] && echo yes || echo no)" yes
ok legacy_key_cleared "$(grep -c '^ultimate_fast_on=[01]' "$D/config")" 0
ok intent_carried_to_cur_on "$(grep '^cur_on=' "$D/config" | cut -d= -f2)" 1
ok new_profile_ceiling "$(cat $Q/restrict_cur)" 5900000
ok new_profile_vote_off "$(cat $Q/restrict_chg)" 0
echo "== M2 OFF restores the ORIGINAL ROM values recorded by the previous profile (1000000 / 1)"
b charge off >/dev/null
ok off_restore_cur "$(cat $Q/restrict_cur)" 1000000
ok off_restore_vote "$(cat $Q/restrict_chg)" 1
ok no_journal_left "$([ ! -s "$D/qcom_cur.journal" ] && [ ! -s "$D/qcom_enable.journal" ] && [ ! -s "$D/fc_flags.journal" ] && [ ! -s "$D/ultimate.journal" ] && echo yes || echo no)" yes
echo "== M3 previous profile was OFF: leftover journal released, Fast Charging stays OFF"
legacy_state 0
b reapply >/dev/null
ok off_stays_off "$(grep '^cur_on=' "$D/config" | cut -d= -f2)" 0
ok off_released_cur "$(cat $Q/restrict_cur)" 1000000
echo "== M4 ROM changed the node after the previous profile wrote it: value is NOT overwritten"
legacy_state 0
echo 4200000 > "$Q/restrict_cur"
b reapply >/dev/null
ok external_value_kept "$(cat $Q/restrict_cur)" 4200000
echo "== M5 shutdown_restore also clears the previous journal"
legacy_state 1
b shutdown_restore >/dev/null
ok shutdown_restores_cur "$(cat $Q/restrict_cur)" 1000000
ok shutdown_journal_gone "$([ ! -s "$D/ultimate.journal" ] && echo yes || echo no)" yes
printf '\nLEGACY PROFILE MIGRATION: PASS=%s FAIL=%s\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
