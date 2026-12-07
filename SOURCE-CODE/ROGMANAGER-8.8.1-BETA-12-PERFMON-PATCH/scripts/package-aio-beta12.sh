#!/data/data/com.termux/files/usr/bin/bash
# Build the Beta-12 KernelSU AIO from the current source tree only.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APK="${1:?Usage: bash scripts/package-aio-beta12.sh <beta12.apk> <output.zip>}"
OUT="${2:?Missing output ZIP}"
WANT_PKG=com.kynos88.rog
WANT_CODE=898
WANT_NAME="8.8.1 Beta-12"
MODULE_CODE=467
MODULE_VERSION="8.8.1 Beta-12"
for c in unzip zip sha256sum; do command -v "$c" >/dev/null 2>&1 || { echo "Missing command: $c"; exit 1; }; done
[ -s "$APK" ] || { echo 'APK missing or empty'; exit 1; }
if command -v apkanalyzer >/dev/null 2>&1; then
  PKG=$(apkanalyzer manifest application-id "$APK" | tail -n1 | tr -d '\r')
  CODE=$(apkanalyzer manifest version-code "$APK" | tail -n1 | tr -d '\r')
  NAME=$(apkanalyzer manifest version-name "$APK" | tail -n1 | tr -d '\r')
elif command -v aapt >/dev/null 2>&1; then
  B=$(aapt dump badging "$APK" | head -n1)
  PKG=$(printf '%s\n' "$B" | sed -n "s/^package: name='\\([^']*\\)'.*/\\1/p")
  CODE=$(printf '%s\n' "$B" | sed -n "s/.*versionCode='\\([^']*\\)'.*/\\1/p")
  NAME=$(printf '%s\n' "$B" | sed -n "s/.*versionName='\\([^']*\\)'.*/\\1/p")
else
  echo 'apkanalyzer or aapt required'; exit 1
fi
[ "$PKG" = "$WANT_PKG" ] && [ "$CODE" = "$WANT_CODE" ] && [ "$NAME" = "$WANT_NAME" ] || {
  echo "APK metadata mismatch: $PKG / $CODE / $NAME"; exit 1;
}
command -v apksigner >/dev/null 2>&1 && apksigner verify "$APK" >/dev/null || {
  echo 'ERROR: apksigner unavailable or APK signature invalid'; exit 1;
}
TMPROOT=$(mktemp -d "${TMPDIR:-$HOME}/rog-aio-beta12.XXXXXX")
trap 'rm -rf "$TMPROOT"' EXIT
WORK="$TMPROOT/module"
SRC="$ROOT/app/src/main/assets/payload"
TEMPLATE="$ROOT/aio-beta12-template"
mkdir -p "$WORK/payload" "$WORK/zygisk"

# Copy only current Beta-12 module control files; no old AIO ZIP is used as content.
for f in customize.sh service.sh module.prop README-ID.txt PAYLOAD-DECISION.md uninstall.sh fc-recovery.sh; do
  [ -s "$TEMPLATE/$f" ] || { echo "Missing current AIO template: $f"; exit 1; }
  cp -f "$TEMPLATE/$f" "$WORK/$f"
done
sh -n "$WORK/customize.sh"
sh -n "$WORK/service.sh"
sh -n "$WORK/uninstall.sh"
sh -n "$WORK/fc-recovery.sh"

# Replace payload directories wholesale to prevent stale files surviving from an older module.
[ -d "$SRC/rog" ] && [ -d "$SRC/fc" ] || { echo 'Canonical ROG/FC payload directories missing'; exit 1; }
cp -a "$SRC/rog" "$WORK/payload/rog"
cp -a "$SRC/fc" "$WORK/payload/fc"
while IFS= read -r f; do sh -n "$f"; done < <(find "$WORK/payload" -type f -name '*.sh' -print | sort)
[ -s "$WORK/payload/rog/zygisk/arm64-v8a.so" ] || { echo 'Current source Zygisk engine missing'; exit 1; }
cp -f "$WORK/payload/rog/zygisk/arm64-v8a.so" "$WORK/zygisk/arm64-v8a.so"
chmod 0644 "$WORK/zygisk/arm64-v8a.so" "$WORK/payload/rog/zygisk/arm64-v8a.so"

# Validate FC manifest against the exact current payload copied into AIO.
(cd "$WORK/payload/fc" && sha256sum -c integrity.sha256)

# Stage tests run against source template and source payload; test harnesses are not runtime module files.
(cd "$TEMPLATE" && sh stage-test.sh)
sh "$TEMPLATE/uninstall-static-test.sh"

printf '%s\n' "$WANT_CODE" > "$WORK/rog-manager.versionCode"
cp -f "$APK" "$WORK/rog-manager.apk"

# Enforce byte-for-byte APK/source pairing for every embedded payload asset.
while IFS= read -r _src_file; do
  _rel="${_src_file#"$SRC/"}"
  APK_HASH=$(unzip -p "$APK" "assets/payload/$_rel" | sha256sum | cut -d' ' -f1)
  SRC_HASH=$(sha256sum "$_src_file" | cut -d' ' -f1)
  [ "$APK_HASH" = "$SRC_HASH" ] || { echo "APK payload differs from source: $_rel; rebuild APK from this source tree"; exit 1; }
done < <(find "$SRC" -type f -print | sort)
APK_INSTALL_VERSION=$(unzip -p "$APK" assets/payload/install-root.sh | sed -n 's/^VERSION=//p' | head -n1)
[ "$APK_INSTALL_VERSION" = '33' ] || { echo 'APK standalone installer payload version is not 33'; exit 1; }
grep -q 'PAYLOAD_VERSION = "33"' "$ROOT/app/src/main/java/com/kynos88/rogbattery/RootEngineInstaller.kt" || { echo 'Kotlin standalone payload marker is not 33'; exit 1; }

# Generate a manifest from the exact final AIO contents.
APK_SHA=$(sha256sum "$WORK/rog-manager.apk" | cut -d' ' -f1)
MODULE_SHA=$(sha256sum "$WORK/module.prop" | cut -d' ' -f1)
ROG_SHA=$(sha256sum "$WORK/payload/rog/service.sh" | cut -d' ' -f1)
FC_SHA=$(sha256sum "$WORK/payload/fc/backend.sh" | cut -d' ' -f1)
FC_SERVICE_SHA=$(sha256sum "$WORK/payload/fc/service.sh" | cut -d' ' -f1)
STAGE=$(sed -n 's/^STAGE_VERSION=//p' "$WORK/service.sh" | head -n1)
{
  echo 'ROG MANAGER AIO BUILD MANIFEST'
  echo "APK_PACKAGE=$PKG"
  echo "APK_VERSION_NAME=$NAME"
  echo "APK_VERSION_CODE=$CODE"
  echo "APK_SHA256=$APK_SHA"
  echo "AIO_MODULE_ID=$(sed -n 's/^id=//p' "$WORK/module.prop" | head -n1)"
  echo "AIO_MODULE_VERSION=$(sed -n 's/^version=//p' "$WORK/module.prop" | head -n1)"
  echo "AIO_MODULE_VERSION_CODE=$(sed -n 's/^versionCode=//p' "$WORK/module.prop" | head -n1)"
  echo "AIO_MODULE_PROP_SHA256=$MODULE_SHA"
  echo "RUNTIME_STAGE_VERSION=$STAGE"
  echo "ROG_SERVICE_SHA256=$ROG_SHA"
  echo "FC_BACKEND_SHA256=$FC_SHA"
  echo "FC_SERVICE_SHA256=$FC_SERVICE_SHA"
  echo "ZYGISK_ENGINE_SHA256=$(sha256sum "$WORK/zygisk/arm64-v8a.so" | cut -d' ' -f1)"
  echo "GENERATED_UTC=$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
} > "$WORK/BUILD-MANIFEST.txt"
{ echo '[FILE_SHA256]'; find "$WORK" -type f ! -name BUILD-MANIFEST.txt -print | sort | while IFS= read -r _f; do (cd "$WORK" && sha256sum "${_f#"$WORK"/}"); done; } >> "$WORK/BUILD-MANIFEST.txt"

mkdir -p "$(dirname "$OUT")"
OUT="$(cd "$(dirname "$OUT")" && pwd)/$(basename "$OUT")"
rm -f "$OUT"
(cd "$WORK" && zip -qr -X "$OUT" .)
unzip -tq "$OUT"
if unzip -Z1 "$OUT" | grep -Eq 'ROGToastHelper|rogtoast|toast_install'; then
  echo 'ERROR: standalone Toast Helper artifact found in AIO archive'
  exit 1
fi
[ "$(unzip -p "$OUT" module.prop | sed -n 's/^versionCode=//p')" = "$MODULE_CODE" ]
[ "$(unzip -p "$OUT" rog-manager.versionCode | tr -d '\r\n')" = "$WANT_CODE" ]
[ "$(unzip -p "$OUT" module.prop | sed -n 's/^version=//p')" = "$MODULE_VERSION" ]
[ "$(unzip -p "$OUT" payload/rog/zygisk/arm64-v8a.so | sha256sum | cut -d' ' -f1)" = "$(sha256sum "$SRC/rog/zygisk/arm64-v8a.so" | cut -d' ' -f1)" ]
[ "$(unzip -p "$OUT" zygisk/arm64-v8a.so | sha256sum | cut -d' ' -f1)" = "$(sha256sum "$SRC/rog/zygisk/arm64-v8a.so" | cut -d' ' -f1)" ]
echo "AIO 8.8.1 Beta-12 READY: $OUT"
sha256sum "$OUT"
