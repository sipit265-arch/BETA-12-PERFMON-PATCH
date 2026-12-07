#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
KOTLINC="${KOTLINC:-kotlinc}"
"$KOTLINC" \
  "$ROOT/app/src/main/java/com/kynos88/rogbattery/FpsCore.kt" \
  "$ROOT/app/src/main/java/com/kynos88/rogbattery/FpsTimeStatsParser.kt" \
  "$ROOT/app/src/main/java/com/kynos88/rogbattery/FpsHudMetrics.kt" \
  "$ROOT/tests/fps/FpsHudMetricsAudit.kt" \
  -include-runtime -d "$TMP/fps-hud-audit.jar"
java -jar "$TMP/fps-hud-audit.jar"
