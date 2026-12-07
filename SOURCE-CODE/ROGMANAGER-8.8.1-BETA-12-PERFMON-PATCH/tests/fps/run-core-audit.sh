#!/usr/bin/env bash
# Patch 03A REV4 + tick-package binding regression runner.
# Exit 0 only when the JVM core suite compiles/runs, parser audit passes, and HUD metric audit passes.
# The FPS daemon lifecycle test is intentionally a separate runner (daemon-tick-test.sh); its result must be
# reported separately because it launches long-lived shell daemons and has its own process-cleanup contract.
# Compiler: `kotlinc` on PATH, or KOTLINC=<command> (for example a wrapper). Needs the kotlinc `-include-runtime` flag.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
EXPECT_CORE=132     # JVM checks in tests/fps/FpsCoreAudit.kt
RB="$ROOT/app/src/main/java/com/kynos88/rogbattery"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

KC="${KOTLINC:-}"
if [ -z "$KC" ]; then
  if command -v kotlinc >/dev/null 2>&1; then KC=kotlinc; else
    echo "FAIL: kotlinc tidak ditemukan (pasang kotlinc atau set KOTLINC=<perintah>). Tidak ada tes yang dijalankan."
    exit 2
  fi
fi

# 1) JVM core suite: compile, run, and read the RESULT line. A non-zero exit is never hidden.
"$KC" "$RB/FpsCore.kt" "$RB/FpsTimeStatsParser.kt" "$RB/FpsHistoryStore.kt" "$ROOT/tests/fps/FpsCoreAudit.kt" \
  -include-runtime -d "$WORK/core.jar"
rc=0; java -jar "$WORK/core.jar" > "$WORK/core.log" 2>&1 || rc=$?
grep -E '^(FAIL |RESULT )' "$WORK/core.log" || true
result=$(grep -E '^RESULT ' "$WORK/core.log" | tail -n 1 || true)
if [ "$rc" -ne 0 ] || [ -z "$result" ]; then echo "FAIL: JVM core exit=$rc, tanpa baris RESULT yang valid"; exit 1; fi
core_pass=$(sed -E 's/^RESULT PASS=([0-9]+) FAIL=([0-9]+)$/\1/' <<< "$result")
core_fail=$(sed -E 's/^RESULT PASS=([0-9]+) FAIL=([0-9]+)$/\2/' <<< "$result")
if [ "$core_fail" -ne 0 ] || [ "$core_pass" -ne "$EXPECT_CORE" ]; then
  echo "FAIL: JVM core $result (diharapkan PASS=$EXPECT_CORE FAIL=0)"; exit 1
fi
echo "OK: JVM core PASS=$core_pass FAIL=0"

# 2) Parser audit (FpsTimeStatsParser against its fixture).
"$KC" "$RB/FpsCore.kt" "$RB/FpsTimeStatsParser.kt" "$ROOT/tests/fps/FpsParserAudit.kt" \
  -include-runtime -d "$WORK/parser.jar"
rc=0; java -jar "$WORK/parser.jar" > "$WORK/parser.log" 2>&1 || rc=$?
if [ "$rc" -ne 0 ] || ! grep -q '^FPS_PARSER_AUDIT_PASS' "$WORK/parser.log"; then
  cat "$WORK/parser.log"; echo "FAIL: parser audit exit=$rc"; exit 1
fi
echo "OK: parser audit"

# 3) Pure JVM HUD metrics audit (tick/package binding, weighted frame time, CPU clock and temperature formatting).
bash "$ROOT/tests/fps/run-hud-metrics-audit.sh"
echo "OK: HUD metrics audit"

echo "CORE AUDIT PASS: core=$core_pass parser=1 hud=7"
