#!/bin/sh
# Guard test for assets/payload/install-root.sh. Runs against a sandbox copy with /data/adb redirected.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
SRC="$HERE/../../app/src/main/assets/payload"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok(){ if [ "$2" = "$3" ]; then echo "PASS $1"; PASS=$((PASS+1)); else echo "FAIL $1 expected=[$3] got=[$2]"; FAIL=$((FAIL+1)); fi; }
sed "s#/data/adb#$T/data/adb#g" "$SRC/install-root.sh" > "$T/install-root.sh"
mkdir -p "$T/data/adb/modules/rog_manager_aio"
out=$(sh "$T/install-root.sh" "$SRC" 2>&1); rc=$?
ok aio_module_blocks_rc "$rc" 40; ok aio_module_blocks_msg "$out" "BLOCKED|aio_module_present_refusing_standalone_install"
ok aio_module_no_write "$([ -e $T/data/adb/rogbattery ] && echo wrote || echo none)" none
rm -rf "$T/data/adb/modules"; mkdir -p "$T/data/adb/rogbattery"; echo 436 > "$T/data/adb/rogbattery/.aio-module-version"
out=$(sh "$T/install-root.sh" "$SRC" 2>&1); rc=$?
ok aio_marker_blocks_rc "$rc" 40
rm -rf "$T/data/adb/rogbattery"
out=$(sh "$T/install-root.sh" "$SRC" 2>&1); rc=$?
ok standalone_rc "$rc" 0; ok standalone_version "$(cat $T/data/adb/rogbattery/.payload-version)" 33
echo "passed=$PASS failed=$FAIL"; [ "$FAIL" -eq 0 ]
