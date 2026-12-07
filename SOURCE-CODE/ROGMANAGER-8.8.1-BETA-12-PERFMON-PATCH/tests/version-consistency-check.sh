#!/usr/bin/env bash
# Beta-12 version / staging identity consistency. Static checks only.
# Canonical release identity is documented in README.md.
# Numeric floors protect upgrade monotonicity; older on-device migration handling is tested separately.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
A="$ROOT/app/src/main/assets/payload"
K="$ROOT/app/src/main/java/com/kynos88/rogbattery"
pass=0; fail=0
eq() { if [ "$2" = "$3" ]; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1 expected=[$3] got=[$2]"; fail=$((fail+1)); fi; }
gt() { if [ "$2" -gt "$3" ] 2>/dev/null; then echo "PASS $1 ($2 > $3)"; pass=$((pass+1)); else echo "FAIL $1 value=[$2] must be > $3"; fail=$((fail+1)); fi; }
prop() { sed -n "s/^$2=//p" "$1" | head -n 1 | tr -d '\r'; }

APK_CODE=$(sed -n 's/.*versionCode = \([0-9]*\).*/\1/p' "$ROOT/app/build.gradle.kts" | head -n1)
APK_NAME=$(sed -n 's/.*versionName = "\(.*\)".*/\1/p' "$ROOT/app/build.gradle.kts" | head -n1)
eq "APK versionCode" "$APK_CODE" 898
gt "APK versionCode above minimum supported floor" "$APK_CODE" 894
eq "APK versionName" "$APK_NAME" "8.8.1 Beta-12"
eq "build-termux.sh expects the same versionCode" "$(sed -n 's/.*\[ "\$CODE" = "\([0-9]*\)" \].*/\1/p' "$ROOT/build-termux.sh")" "$APK_CODE"
eq "build-termux.sh expects the same versionName" "$(sed -n 's/.*\[ "\$NAME" = "\(.*\)" \].*/\1/p' "$ROOT/build-termux.sh")" "$APK_NAME"
eq "packager WANT_CODE" "$(sed -n 's/^WANT_CODE=//p' "$ROOT/scripts/package-aio-beta12.sh")" "$APK_CODE"
eq "packager WANT_NAME" "$(sed -n 's/^WANT_NAME=//p' "$ROOT/scripts/package-aio-beta12.sh" | tr -d '"')" "$APK_NAME"

AIO="$ROOT/aio-beta12-template/module.prop"
eq "runtime B7 waits for expired lease cleanup" "$(grep -Fq 'Wait for the daemon to process the expired lease' "$ROOT/tests/runtime-regression-contract.sh" && echo yes || echo no)" yes
eq "runtime B7 waits for real polling event" "$(grep -Fq 'Wait for an actual SurfaceFlinger dump' "$ROOT/tests/runtime-regression-contract.sh" && echo yes || echo no)" yes
eq "AIO module id unchanged"          "$(prop "$AIO" id)" rog_manager_aio
eq "AIO module version = APK version" "$(prop "$AIO" version)" "$APK_NAME"
eq "AIO module versionCode"           "$(prop "$AIO" versionCode)" 467
eq "packager MODULE_CODE = module.prop" "$(sed -n 's/^MODULE_CODE=//p' "$ROOT/scripts/package-aio-beta12.sh")" "$(prop "$AIO" versionCode)"
eq "packager MODULE_VERSION = module.prop" "$(sed -n 's/^MODULE_VERSION=//p' "$ROOT/scripts/package-aio-beta12.sh" | tr -d '"')" "$(prop "$AIO" version)"
gt "AIO versionCode is above minimum supported floor release (no downgrade)" "$(prop "$AIO" versionCode)" 463

ENG="$A/rog/module.prop"
eq "ROG engine id unchanged"          "$(prop "$ENG" id)" rog_manager_engine
eq "ROG engine version = APK version" "$(prop "$ENG" version)" "$APK_NAME"
eq "ROG engine versionCode"           "$(prop "$ENG" versionCode)" 448
gt "ROG engine versionCode above minimum supported floor" "$(prop "$ENG" versionCode)" 444
eq "no DEV/STAGE development tag in active module.prop" "$(grep -ciE 'DEV[0-9]|STAGE[0-9]|HOTFIX' "$AIO" "$ENG" | awk -F: '{s+=$2} END{print s+0}')" 0

STAGE=$(sed -n 's/^STAGE_VERSION=//p' "$ROOT/aio-beta12-template/service.sh")
eq "AIO STAGE_VERSION" "$STAGE" 41
gt "STAGE_VERSION is above minimum supported floor marker (32)" "$STAGE" 32

eq "install-root VERSION"                 "$(sed -n 's/^VERSION=//p' "$A/install-root.sh")" 33
gt "install-root payload above minimum supported floor" "$(sed -n 's/^VERSION=//p' "$A/install-root.sh")" 29
eq "Kotlin PAYLOAD_VERSION = install-root" "$(sed -n 's/.*PAYLOAD_VERSION = "\([0-9]*\)".*/\1/p' "$K/RootEngineInstaller.kt")" "$(sed -n 's/^VERSION=//p' "$A/install-root.sh")"
eq "packager validates standalone APK payload version" "$(grep -c APK_INSTALL_VERSION "$ROOT/scripts/package-aio-beta12.sh")" 2
eq "FC_PAYLOAD_VERSION" "$(sed -n 's/^FC_PAYLOAD_VERSION=//p' "$A/fc/service.sh")" 37
gt "FC payload above minimum supported floor" "$(sed -n 's/^FC_PAYLOAD_VERSION=//p' "$A/fc/service.sh")" 32
gt "FC payload remains above minimum FC payload floor (31)" "$(sed -n 's/^FC_PAYLOAD_VERSION=//p' "$A/fc/service.sh")" 31
eq "fc_policy_version schema check still compares against 2" "$(grep -c 'get_conf fc_policy_version 0)" != "2"' "$A/fc/backend.sh")" 1
eq "fc_policy_version still migrates to 2" "$(grep -c 'set_conf fc_policy_version 2' "$A/fc/backend.sh")" 1

eq "FC integrity manifest: backend.sh" "$(sed -n 's/^\([0-9a-f]*\)  backend.sh$/\1/p' "$A/fc/integrity.sha256")" "$(sha256sum "$A/fc/backend.sh" | cut -d' ' -f1)"
eq "FC integrity manifest: service.sh" "$(sed -n 's/^\([0-9a-f]*\)  service.sh$/\1/p' "$A/fc/integrity.sha256")" "$(sha256sum "$A/fc/service.sh" | cut -d' ' -f1)"

eq "README release string" "$(grep -Fq '| Versi | `8.8.1 Beta-12` |' "$ROOT/README.md" && echo "$APK_NAME")" "$APK_NAME"
eq "README APK versionCode" "$(grep -Fq '| APK versionCode | `898` |' "$ROOT/README.md" && echo "$APK_CODE")" "$APK_CODE"
eq "README AIO module versionCode" "$(grep -Fq '| AIO versionCode | `467` |' "$ROOT/README.md" && echo "$(prop "$AIO" versionCode)")" "$(prop "$AIO" versionCode)"
eq "README Kotlin namespace" "$(grep -Fq '| Kotlin namespace | `com.kynos88.rogbattery` |' "$ROOT/README.md" && echo com.kynos88.rogbattery)" com.kynos88.rogbattery

# legacy migration compatibility that must survive the cleanup
eq "legacy package com.kynos88.rogbattery cleanup retained" "$(grep -c 'LEGACY_PKG=com.kynos88.rogbattery' "$ROOT/aio-beta12-template/service.sh")" 1
eq "legacy service.d hook retirement retained (AIO)" "$(grep -c 'SERVICE_D_HOOK_RETIRED' "$ROOT/aio-beta12-template/service.sh")" 1
eq "legacy service.d hook retirement retained (standalone)" "$(grep -c 'service.d/rogbattery.sh' "$A/install-root.sh" | awk '{print ($1>0)?"retained":"missing"}')" retained
eq "Kotlin namespace unchanged"   "$(sed -n 's/.*namespace = "\(.*\)".*/\1/p' "$ROOT/app/build.gradle.kts")" com.kynos88.rogbattery
eq "applicationId unchanged"      "$(sed -n 's/.*applicationId = "\(.*\)".*/\1/p' "$ROOT/app/build.gradle.kts")" com.kynos88.rog

eq "no Ultimate wording in Fast Charging UI/backend/docs (legacy migration identifiers excepted)" "$(grep -rIi ultimate "$ROOT/app/src/main/java" "$ROOT/app/src/main/assets/payload" "$ROOT/README.md" 2>/dev/null | grep -v 'Mate 70 RS Ultimate Design' | grep -v 'ultimate\.journal\|ultimate\.state\|ultimate_fast_on' | grep -c .)" 0
echo "VERSION CONSISTENCY: PASS=$pass FAIL=$fail"
[ "$fail" -eq 0 ]
