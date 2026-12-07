#!/bin/sh
# FastCharging (AIO) — fake-sysfs tests. NOT a device test.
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
setup(){ # $1 = with_qcom(1/0)
  rm -rf "$FAKE"; mkdir -p "$P/battery" "$P/main" "$P/usb" "$D" "$P/bms" "$FAKE/sys/class/thermal/cooling_device0"
  echo 3000000 > "$P/battery/constant_charge_current_max"; echo 6000000 > "$P/main/constant_charge_current_max"
  echo 1 > "$P/battery/battery_charging_enabled"; echo 0 > "$P/battery/input_suspend"; echo 1 > "$P/battery/charging_enabled"
  echo 4000000 > "$P/battery/constant_charge_current"; echo 2500000 > "$P/usb/current_max"; echo 777 > "$P/battery/input_current_limited"
  echo 1 > "$P/battery/restricted_charging"; echo 0 > "$P/battery/step_charging_enabled"
  echo 50 > "$P/battery/capacity"; echo 25 > "$P/battery/temp"; echo Charging > "$P/battery/status"
  echo 1 > "$P/usb/present"; echo 1 > "$P/usb/online"; echo 2000000 > "$P/battery/current_now"; echo 4000000 > "$P/battery/voltage_now"
  echo 3 > "$FAKE/sys/class/thermal/cooling_device0/cur_state"; echo 450 > "$P/bms/temp_warm"
  if [ "$1" = 1 ]; then mkdir -p "$Q"; echo 1500000 > "$Q/restrict_cur"; echo 1 > "$Q/restrict_chg"; fi
  sh backend.sh reapply >/dev/null 2>&1   # consume the one-time fc_policy_version migration
}
forbidden_snapshot(){ for f in "$P/battery/constant_charge_current" "$P/usb/current_max" "$P/battery/input_current_limited" "$P/battery/battery_charging_enabled" "$P/battery/charging_enabled" "$P/battery/input_suspend" "$FAKE/sys/class/thermal/cooling_device0/cur_state" "$P/bms/temp_warm"; do printf '%s=%s;' "$f" "$(cat $f)"; done; }

echo "== U1 QCOM path ON"
setup 1; FS=$(forbidden_snapshot)
OUT=$(b charge on); echo "$OUT" | grep -q '^OK|' && A=ok || A=bad; ok qcom_on_ok "$A" ok
ok qcom_vote_released "$(cat $Q/restrict_chg)" 0
ok qcom_cur_raised_to_ceiling "$(cat $Q/restrict_cur)" 6000000
ok qcom_backend "$(cat $D/cap.active)" qcom
ok qcom_fcc_nodes_untouched "$(cat $P/battery/constant_charge_current_max)/$(cat $P/main/constant_charge_current_max)" 3000000/6000000
ok flags_restricted_cleared "$(cat $P/battery/restricted_charging)" 0
ok flags_step_enabled "$(cat $P/battery/step_charging_enabled)" 1
ok flags_journaled "$(grep -c step_charging_enabled $D/fc_flags.journal)" 1
ok forbidden_nodes_untouched "$(forbidden_snapshot)" "$FS"
AP=$(b applied); echo "$AP" | grep -q 'cur_state=APPLIED' && A=APPLIED || A=BAD; ok qcom_status_applied "$A" APPLIED
echo "$AP" | grep -q 'cap_backend=qcom' && A=qcom || A=BAD; ok status_backend "$A" qcom
echo "== U2 OFF restores exact ROM values; Charge Limit config untouched"
b climit 1:80:70 >/dev/null
b charge off >/dev/null
ok off_restore_chg "$(cat $Q/restrict_chg)" 1
ok off_restore_cur "$(cat $Q/restrict_cur)" 1500000
ok off_restore_restricted "$(cat $P/battery/restricted_charging)" 1
ok off_restore_step "$(cat $P/battery/step_charging_enabled)" 0
ok off_journals_gone "$(ls $D/*.journal 2>/dev/null | wc -l | tr -d ' ')" 0
ok off_charge_limit_kept "$(grep -m1 '^limit_on=' $D/config | cut -d= -f2)" 1
AP=$(b applied); echo "$AP" | grep -q 'cur_state=DISABLED' && A=DISABLED || A=BAD; ok off_status_disabled "$A" DISABLED
echo "== U3 RESET idempotent"
b charge on >/dev/null
R1=$(b reset_fastcharge); R2=$(b reset_fastcharge); R3=$(b reset_fastcharge)
printf '%s\n%s\n%s\n' "$R1" "$R2" "$R3" | grep -c '^OK|' | tr -d ' ' > cnt; ok reset_three_times_ok "$(cat cnt)" 3
ok reset_value_chg "$(cat $Q/restrict_chg)" 1
ok reset_value_cur "$(cat $Q/restrict_cur)" 1500000
ok reset_cur_on_zero "$(grep -m1 '^cur_on=' $D/config | cut -d= -f2)" 0
echo "== U4 FCC fallback (no QCOM)"
setup 0; FS=$(forbidden_snapshot)
b charge on >/dev/null
ok fcc_single_node_raised "$(cat $P/battery/constant_charge_current_max)" 6000000
ok fcc_main_untouched "$(cat $P/main/constant_charge_current_max)" 6000000
ok fcc_backend "$(cat $D/cap.active)" "$FAKE/sys/class/power_supply/battery/constant_charge_current_max"
ok fcc_constant_charge_current_untouched "$(forbidden_snapshot)" "$FS"
b charge off >/dev/null
ok fcc_restore_exact "$(cat $P/battery/constant_charge_current_max)" 3000000
echo "== U5 ceiling is bounded and never lowers"
setup 0; echo 9000000 > "$P/main/constant_charge_current_max"; b charge on >/dev/null
ok ceiling_bounded_6A "$(cat $P/battery/constant_charge_current_max)" 6000000
ok never_lowers_main "$(cat $P/main/constant_charge_current_max)" 9000000
b reset_fastcharge >/dev/null
echo "== U6 PREEXISTING: nothing to do claims no ownership"
setup 0; echo 6000000 > "$P/battery/constant_charge_current_max"; echo 0 > "$P/battery/restricted_charging"; echo 1 > "$P/battery/step_charging_enabled"
b charge on >/dev/null; AP=$(b applied)
echo "$AP" | grep -q 'cur_state=PREEXISTING' && A=PREEXISTING || A=BAD; ok preexisting_state "$A" PREEXISTING
ok preexisting_no_journal "$(ls $D/*.journal 2>/dev/null | wc -l | tr -d ' ')" 0
echo "== U7 unvalidated nodes are never forced (UNSUPPORTED -> rollback, OFF)"
setup 0; rm -f "$P/battery/constant_charge_current_max"; mkdir "$P/battery/constant_charge_current_max"
rm -rf "$P/main"; mkdir -p "$P/main"; rm -f "$P/battery/restricted_charging" "$P/battery/step_charging_enabled"
OUT=$(b charge on); echo "$OUT" | grep -q '^ERR|' && A=ERR || A=BAD; ok unsupported_reports_err "$A" ERR
ok unsupported_cur_on_zero "$(grep -m1 '^cur_on=' $D/config | cut -d= -f2)" 0
ok unsupported_no_journal "$(ls $D/*.journal 2>/dev/null | wc -l | tr -d ' ')" 0
echo "== U7b rollback when the second write of a pair is rejected"
setup 1; touch "$W/immutable_ok"; if chattr +i "$Q/restrict_cur" 2>/dev/null; then
  OUT=$(b charge on); echo "$OUT" | grep -q '^OK|' && A=OK || A=ERR
  # restrict_cur immutable -> QCOM pair fails -> partial vote must be rolled back (restrict_chg back to 1)
  ok qcom_partial_rolled_back "$(cat $Q/restrict_chg)" 1
  chattr -i "$Q/restrict_cur" 2>/dev/null
else echo "SKIP write-denied injection (chattr +i unavailable in this sandbox)"; fi
echo "== U8 ROM changes an owned node -> AIO yields, never overwrites"
setup 1; b charge on >/dev/null
echo 1 > "$Q/restrict_chg"; echo 900000 > "$Q/restrict_cur"      # ROM thermal engine re-asserts restriction
b tick >/dev/null; b tick >/dev/null
ok yield_keeps_rom_chg "$(cat $Q/restrict_chg)" 1
ok yield_keeps_rom_cur "$(cat $Q/restrict_cur)" 900000
AP=$(b applied); echo "$AP" | grep -q 'cur_state=YIELDED' && A=YIELDED || A=BAD; ok yield_status "$A" YIELDED
echo 0 > "$P/usb/present"; echo 0 > "$P/usb/online"; echo Discharging > "$P/battery/status"; b tick >/dev/null
ok replug_clears_yield "$([ -f $D/ult.yield ] && echo yes || echo no)" no
b reset_fastcharge >/dev/null
echo "== U9 daemon restart / recovery"
setup 1; b charge on >/dev/null
b reapply >/dev/null
ok restart_state_kept "$(cat $Q/restrict_chg)/$(cat $Q/restrict_cur)" 0/6000000
ok restart_journal_kept "$(grep -c . $D/qcom_enable.journal)" 1
b reset_fastcharge >/dev/null
ok restart_then_reset_exact "$(cat $Q/restrict_chg)/$(cat $Q/restrict_cur)" 1/1500000
echo "== U10 Charge Limit isolation"
setup 1; b charge on >/dev/null; b climit 1:80:70 >/dev/null
( while :; do if [ "$(cat $P/battery/battery_charging_enabled 2>/dev/null)" = 0 ]; then echo 0 > $P/battery/current_now; else echo 2000000 > $P/battery/current_now; fi; sleep 0.2; done ) & MOCK=$!
echo 85 > "$P/battery/capacity"; sleep 1; b tick >/dev/null; sleep 1; b tick >/dev/null
ok climit_hold_works_with_fc "$(cat $P/battery/battery_charging_enabled)" 0
ok climit_hold_not_in_fc_journal "$(grep -c battery_charging_enabled $D/fc_flags.journal $D/cap.journal $D/qcom_enable.journal $D/qcom_cur.journal 2>/dev/null | grep -vc ':0')" 0
b reset_fastcharge >/dev/null
ok reset_keeps_hold "$(cat $P/battery/battery_charging_enabled)" 0
ok reset_keeps_hold_journal "$([ -s $D/hold.journal ] && echo yes || echo no)" yes
kill $MOCK 2>/dev/null; wait $MOCK 2>/dev/null
echo "== U11 reset retains journal when restore fails"
setup 1; b charge on >/dev/null
rm -f "$Q/restrict_chg"; mkdir "$Q/restrict_chg"
OUT=$(b reset_fastcharge); echo "$OUT" | grep -q '^ERR|' && A=ERR || A=BAD; ok reset_failure_err "$A" ERR
ok reset_failure_journal_kept "$([ -s $D/qcom_enable.journal ] && echo yes || echo no)" yes
echo "== U12 static: no forbidden writes in backend source"
BK="$ROOT/app/src/main/assets/payload/fc/backend.sh"
ok no_write_constant_charge_current "$(grep -E '(echo|own_take|node_write).*constant_charge_current([^_]|$)' $BK | grep -vc '^\s*#')" 0
ok no_usb_current_max_write "$(grep -E '(echo|own_take|node_write).*(usb|main)/current_max' $BK | grep -vc '^\s*#')" 0
ok no_cooling_device_write "$(grep -c 'cooling_device' $BK)" 0
ok ult_never_touches_ce_is "$(sed -n '/^ult_apply()/,/^apply_limit()/p' $BK | grep -Ec '(battery_charging_enabled|[ /]charging_enabled|input_suspend)')" 0
printf '\nRESULT PASS=%s FAIL=%s\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
