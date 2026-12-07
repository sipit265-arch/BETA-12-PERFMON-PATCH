#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$ROOT/app/src/main/java/com/kynos88/rogbattery/FpsRecorderService.kt"
PASS=0; FAIL=0
ok(){ if [[ "$1" == "$2" ]]; then echo "PASS $3"; PASS=$((PASS+1)); else echo "FAIL $3 expected=[$1] got=[$2]"; FAIL=$((FAIL+1)); fi; }
ok 1 "$(grep -c '@Volatile private var initialized = false' "$SRC")" initialized_volatile
ok 3 "$(grep -c 'initialized = false' "$SRC")" failure_resets_initialized
ok 2 "$(sed -n '90,130p' "$SRC" | grep -c 'FpsDaemon.releaseConsumer()')" failure_releases_consumer
ok 2 "$(grep -c 'Tap FPS to retry' "$SRC")" retry_hint_present
ok 2 "$(sed -n '90,130p' "$SRC" | grep -c 'pollTask?.cancel(false)')" failure_cancels_poll
[[ "$FAIL" -eq 0 ]]
echo "FPS RETRY INIT CONTRACT: PASS=$PASS FAIL=$FAIL"
