#!/data/data/com.termux/files/usr/bin/bash
# ROG MANAGER 8.8.1 Beta-12 release runner.
# Live output + complete log + clipboard copy; preserve the inner runner's real exit code.
if [ "${ROG_RELEASE_RUNNER_LOGGED:-0}" != "1" ]; then
  LOG_DIR="${ROG_RELEASE_LOG_DIR:-${TMPDIR:-$HOME}}"
  mkdir -p "$LOG_DIR" || { echo "ERROR: cannot create log directory: $LOG_DIR"; exit 1; }
  LOG="$LOG_DIR/ROGMANAGER-BETA-12-RELEASE-$(date +%Y%m%d-%H%M%S)-$$.log"
  ROG_RELEASE_RUNNER_LOGGED=1 "$BASH" "$0" "$@" 2>&1 | tee "$LOG"
  PIPE_RC=("${PIPESTATUS[@]}")
  RUN_RC="${PIPE_RC[0]}"
  TEE_RC="${PIPE_RC[1]}"
  if [ "$TEE_RC" -ne 0 ] && [ "$RUN_RC" -eq 0 ]; then RUN_RC="$TEE_RC"; fi
  printf '\nRELEASE RUNNER EXIT CODE: %s\nLOG FILE: %s\n' "$RUN_RC" "$LOG" | tee -a "$LOG"
  if command -v termux-clipboard-set >/dev/null 2>&1 && command -v termux-clipboard-get >/dev/null 2>&1; then
    if termux-clipboard-set < "$LOG" && termux-clipboard-get | cmp -s - "$LOG"; then
      echo 'CLIPBOARD: VERIFIED (complete release log copied)' | tee -a "$LOG"
      # Copy the final log, including its verification line, and verify that exact content.
      if ! termux-clipboard-set < "$LOG" || ! termux-clipboard-get | cmp -s - "$LOG"; then
        echo 'CLIPBOARD: FINAL COPY VERIFICATION FAILED' | tee -a "$LOG"
      fi
    else
      echo 'CLIPBOARD: ERROR (copy/verification failed)' | tee -a "$LOG"
    fi
  else
    echo 'CLIPBOARD: UNAVAILABLE (install Termux:API and termux-api)' | tee -a "$LOG"
  fi
  if [ "$RUN_RC" -eq 0 ]; then
    rm -f "$LOG"
  else
    printf 'DIAGNOSTIC LOG PRESERVED: %s\n' "$LOG" | tee -a "$LOG"
  fi
  exit "$RUN_RC"
fi

set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
EXPECTED_SIGNER_SHA256="088927c763447ebbbefd7b86690db0a74850cfa1f24a43e22d1dd3a3e2b2f67b"
OUTDIR="${1:-/sdcard/Download}"
mkdir -p "$OUTDIR"
OUTDIR="$(cd "$OUTDIR" && pwd)"
cd "$ROOT"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/android-sdk}"
export ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-$ANDROID_HOME}"
APK="$ROOT/app/build/outputs/apk/debug/app-debug.apk"
OUTAPK="$OUTDIR/ROGMANAGER-8.8.1-BETA-12.apk"
OUTAIO="$OUTDIR/ROGMANAGER-AIO-KSU-8.8.1-BETA-12.zip"

for c in java gradle unzip zip apkanalyzer apksigner sha256sum tee cmp; do
  command -v "$c" >/dev/null 2>&1 || { echo "ERROR: missing command: $c"; exit 1; }
done
[ -d "$ANDROID_HOME/platforms/android-36" ] || { echo "ERROR: Android SDK platform 36 missing: $ANDROID_HOME"; exit 1; }
command -v termux-clipboard-set >/dev/null 2>&1 || echo 'WARNING: termux-clipboard-set unavailable; release log will not be copied to clipboard.'

printf '\n[1/8] Run complete source regression suite\n'
bash tests/ui/beta12-feature-contract.sh
bash tests/fc/run-fastcharge-tests.sh
bash tests/fc/run-fastcharge-ui-contract.sh
bash tests/fc/run-legacy-profile-migration-tests.sh
bash tests/fc/run-hold-input-suspend-fallback-tests.sh
bash tests/qs-density-regression.sh
bash tests/cpu/run-cpu-restore-tests.sh
bash tests/fc/run-fc-logic-tests.sh
bash tests/fc/run-fc-reset-isolation-tests.sh
bash tests/fc/run-ce-verification-window.sh
sh tests/fc-runtime-cleanup-contract.sh
sh tests/fc-uninstall-recovery-test.sh
bash tests/version-consistency-check.sh
bash tests/ui/8.8.1-regression-audit.sh
bash tests/qs-theme-regression.sh
bash tests/qs-overlay-regression.sh
bash tests/logging-release-contract.sh
bash tests/source-merge-regression.sh
bash tests/package-migration-regression.sh
bash tests/runtime-regression-contract.sh
bash tests/ui/battery-cpu-ui-regression-audit.sh
bash tests/release-signer-pin-contract.sh
bash tests/build10-regression.sh
bash tests/theme-text-color-regression.sh
bash tests/debug-report-contract.sh
bash tests/temperature-live-refresh-contract.sh
bash tests/fps/overlay-state-regression.sh
bash tests/fps/retry-init-contract.sh
bash tests/fps/auto-overlay-contract.sh
bash tests/fps/overlay-welcome-regression.sh
bash tests/localization-english-regression.sh
bash tests/aio-release-safety-regression.sh
bash tests/aio-packager-source-only-contract.sh
bash tests/faker/uninstall-cleanup-tests.sh
bash tests/release-runner-termux-contract.sh
(cd aio-beta12-template && sh stage-test.sh)
sh aio-beta12-template/uninstall-static-test.sh

printf '\n[2/8] Build APK from this exact source tree\n'
gradle --no-daemon :app:assembleDebug
[ -s "$APK" ] || { echo 'ERROR: APK not generated'; exit 1; }

printf '\n[3/8] Verify APK identity and signature structure\n'
PKG="$(apkanalyzer manifest application-id "$APK" | tail -n1 | tr -d '\r')"
CODE="$(apkanalyzer manifest version-code "$APK" | tail -n1 | tr -d '\r')"
NAME="$(apkanalyzer manifest version-name "$APK" | tail -n1 | tr -d '\r')"
printf 'package=%s\nversionCode=%s\nversionName=%s\n' "$PKG" "$CODE" "$NAME"
[ "$PKG" = 'com.kynos88.rog' ] && [ "$CODE" = '898' ] && [ "$NAME" = '8.8.1 Beta-12' ] || { echo 'ERROR: APK metadata mismatch'; exit 1; }
apksigner verify --verbose "$APK"

printf '\n[4/8] Verify APK payload is byte-identical to current source\n'
bash tests/apk-source-pairing-check.sh "$APK"

printf '\n[5/8] Verify pinned APK signing certificate\n'
NEW_CERT="$(apksigner verify --print-certs "$APK" | sed -n 's/^Signer #1 certificate SHA-256 digest: //p' | head -n1)"
printf 'expected signer SHA256=%s\nactual signer SHA256=%s\n' "$EXPECTED_SIGNER_SHA256" "$NEW_CERT"
[ -n "$NEW_CERT" ] && [ "$NEW_CERT" = "$EXPECTED_SIGNER_SHA256" ] || { echo 'ERROR: APK signing certificate does not match pinned Android Debug certificate; refusing release'; exit 1; }

printf '\n[6/8] Package AIO in a private staging directory (do not publish partial release)\n'
STAGE_DIR="$(mktemp -d "$OUTDIR/.rog-beta12-release.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT
STAGED_APK="$STAGE_DIR/ROGMANAGER-8.8.1-BETA-12.apk"
STAGED_AIO="$STAGE_DIR/ROGMANAGER-AIO-KSU-8.8.1-BETA-12.zip"
cp -f "$APK" "$STAGED_APK"
[ "$(sha256sum "$APK" | cut -d' ' -f1)" = "$(sha256sum "$STAGED_APK" | cut -d' ' -f1)" ] || { echo 'ERROR: staged APK copy hash mismatch'; exit 1; }
bash scripts/package-aio-beta12.sh "$STAGED_APK" "$STAGED_AIO"
[ -s "$STAGED_AIO" ] || { echo 'ERROR: AIO package missing or empty'; exit 1; }
unzip -tq "$STAGED_AIO"

printf '\n[7/8] Publish the verified APK/AIO pair\n'
# Neither final artifact is copied to Download until both have passed validation.
mv -f "$STAGED_APK" "$OUTAPK"
mv -f "$STAGED_AIO" "$OUTAIO"
[ -s "$OUTAPK" ] && [ -s "$OUTAIO" ] || { echo 'ERROR: final release pair is incomplete'; exit 1; }

printf '\n[8/8] Final release pair and SHA-256\n'
printf 'APK: %s\nAIO: %s\n' "$OUTAPK" "$OUTAIO"
sha256sum "$OUTAPK" "$OUTAIO"
printf '\nRELEASE PAIR VERIFIED: ROG MANAGER 8.8.1 Beta-12\n'
