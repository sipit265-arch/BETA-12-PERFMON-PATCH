#!/data/data/com.termux/files/usr/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/android-sdk}"
export ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-$ANDROID_HOME}"
cd "$ROOT"
command -v java >/dev/null || { echo 'JDK not found'; exit 1; }
command -v gradle >/dev/null || { echo 'Gradle not found'; exit 1; }
[ -d "$ANDROID_HOME/platforms/android-36" ] || { echo "Android platform android-36 not found in $ANDROID_HOME"; exit 1; }
gradle --no-daemon :app:assembleDebug
APK="$ROOT/app/build/outputs/apk/debug/app-debug.apk"
[ -s "$APK" ] || { echo 'APK was not generated'; exit 1; }
echo "BUILD SUCCESS: $APK"
if command -v apkanalyzer >/dev/null 2>&1; then
  CODE="$(apkanalyzer manifest version-code "$APK" 2>/dev/null | tail -n 1 | tr -d '\r')"
  NAME="$(apkanalyzer manifest version-name "$APK" 2>/dev/null | tail -n 1 | tr -d '\r')"
  [ "$CODE" = "898" ] || { echo "Incorrect version code: $CODE (expected 898)"; exit 1; }
  [ "$NAME" = "8.8.1 Beta-12" ] || { echo "Incorrect version name: $NAME"; exit 1; }
  echo "APK versionCode=$CODE versionName=$NAME"
fi
if command -v apksigner >/dev/null 2>&1; then apksigner verify --verbose "$APK"; fi
if [ -d /sdcard/Download ]; then
  cp "$APK" /sdcard/Download/ROGMANAGER-8.8.1-BETA-12.apk
  echo 'Copy: /sdcard/Download/ROGMANAGER-8.8.1-BETA-12.apk'
  sha256sum /sdcard/Download/ROGMANAGER-8.8.1-BETA-12.apk
fi
