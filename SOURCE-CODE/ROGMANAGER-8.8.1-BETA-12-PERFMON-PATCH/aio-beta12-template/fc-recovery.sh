#!/system/bin/sh
# Persistent FC restore recovery. Kept outside the removable KernelSU module until restore + app cleanup succeed.
ROOT="${ROG_ROOT:-/data/adb/rogbattery}"
FC="$ROOT/fc"
HOOK="${ROG_RECOVERY_HOOK:-/data/adb/service.d/rogmanager-fc-recovery.sh}"
PENDING="$FC/uninstall.pending"
APK_PKG="${ROG_APK_PKG:-com.kynos88.rog}"
LOG="${ROG_RECOVERY_LOG:-$ROOT/logs/fc-recovery.log}"
PM="${ROG_PM:-/system/bin/pm}"
LOCK="$FC/recovery.lock"
mkdir -p "${LOG%/*}" "$FC" 2>/dev/null
log() { echo "[$(date '+%F %T' 2>/dev/null || echo recovery)] $*" >> "$LOG" 2>/dev/null; }
[ -f "$PENDING" ] || exit 0

# Atomic single-run lock; stale lock is removed only when its recorded PID is not alive.
if ! mkdir "$LOCK" 2>/dev/null; then
  _pid=$(cat "$LOCK/pid" 2>/dev/null)
  case "$_pid" in ''|*[!0-9]*) _pid= ;; esac
  if [ -n "$_pid" ] && kill -0 "$_pid" 2>/dev/null; then
    _cmd=$(tr '\000' ' ' < "/proc/$_pid/cmdline" 2>/dev/null)
    case "$_cmd" in *rogmanager-fc-recovery.sh*) log "RECOVERY_SKIP another instance pid=$_pid"; exit 0 ;; esac
  fi
  # PID may have been reused after reboot; remove only the stale lock directory.
  rm -f "$LOCK/pid" 2>/dev/null
  rmdir "$LOCK" 2>/dev/null || { log "RECOVERY_SKIP lock busy"; exit 0; }
  mkdir "$LOCK" 2>/dev/null || exit 0
fi
echo $$ > "$LOCK/pid"
cleanup_lock() { rm -f "$LOCK/pid"; rmdir "$LOCK" 2>/dev/null || true; }
trap cleanup_lock EXIT INT TERM HUP

# No hot retry loop: one bounded attempt per boot, then retain the hook for the next boot.
_i=0
while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "$_i" -lt 15 ]; do sleep 2; _i=$((_i+1)); done
[ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] || { log "RECOVERY_DEFER boot not completed; retry next boot"; exit 1; }

# Return tri-state package presence. A failed Binder/PM transaction is ERROR, never ABSENT.
# Output is stored in PKG_PROBE_OUT; return values: 0=PRESENT, 1=ABSENT, 2=ERROR.
probe_package() {
  PKG_PROBE_OUT=$("$PM" path "$APK_PKG" </dev/null 2>&1)
  _probe_rc=$?
  case "$PKG_PROBE_OUT" in
    package:*) [ "$_probe_rc" -eq 0 ] && return 0 ;;
    *"Unable to find package"*|*"Unknown package"*|*"package not found"*|*"Package not found"*) return 1 ;;
  esac
  # A nonzero path result is ambiguous: confirm using a second PM query.
  PKG_LIST_OUT=$("$PM" list packages --user 0 "$APK_PKG" </dev/null 2>&1)
  _list_rc=$?
  [ "$_list_rc" -eq 0 ] || return 2
  case "$PKG_LIST_OUT" in
    *"Failed transaction"*|*"Exception"*|*"Error:"*|*"Can't connect"*|*"not responding"*) return 2 ;;
  esac
  if printf '%s\n' "$PKG_LIST_OUT" | grep -F -x "package:$APK_PKG" >/dev/null 2>&1; then
    return 0
  fi
  return 1
}
has_owned_state() {
  for _f in hold hold.journal cap.journal qcom_cur.journal qcom_enable.journal smooth-values.journal smooth-permissions.journal mode.journal fc_flags.journal ultimate.journal ultimate.state ult.state ult.yield cap.active forced restore_fail; do
    [ ! -s "$FC/$_f" ] || return 0
  done
  return 1
}
if [ -s "$FC/backend.sh" ]; then
  _out=$(sh "$FC/backend.sh" shutdown_restore 2>&1); _rc=$?
  case "$_out" in OK\|*) [ "$_rc" -eq 0 ] || { log "RECOVERY_RESTORE_FAILED rc=$_rc output=$_out"; exit 1; } ;;
    *) log "RECOVERY_RESTORE_FAILED rc=$_rc output=$_out; HOLD/journals retained"; exit 1 ;;
  esac
elif has_owned_state; then
  log "RECOVERY_BACKEND_MISSING; ownership data retained"
  exit 1
fi
if has_owned_state; then
  log "RECOVERY_VERIFY_FAILED unresolved HOLD/journal remains"
  exit 1
fi
log "RECOVERY_RESTORE_VERIFIED"
if [ -s "$FC/backend.sh" ]; then
  _clean=$(sh "$FC/backend.sh" cleanup_runtime 2>&1); _clean_rc=$?
  case "$_clean" in OK\|*) [ "$_clean_rc" -eq 0 ] || { log "RECOVERY_RUNTIME_CLEANUP_FAILED rc=$_clean_rc output=$_clean"; exit 1; } ;;
    *) log "RECOVERY_RUNTIME_CLEANUP_FAILED rc=$_clean_rc output=$_clean; journals/config retained"; exit 1 ;;
  esac
fi
log "RECOVERY_RUNTIME_CLEANUP_VERIFIED"

# Device Faker belongs to its provider. Remove only the one ROG-generated block;
# preserve provider config and config.toml.anymore.bak. Invalid markers fail closed
# and retain this recovery hook for a later retry/manual repair.
FAKER_CFG="${FAKER_DIR:-/data/adb/device_faker/config}/config.toml"
if [ -f "$FAKER_CFG" ]; then
  FAKER_TMP="$FAKER_CFG.rog-cleanup.tmp"
  awk '
    BEGIN { inside=0; begins=0; ends=0; bad=0 }
    /^# >>> ANYMORE_ROG BEGIN \(generated automatically; do not edit inside this block\)$/ {
      begins++; if (inside || ends) bad=1; inside=1; next
    }
    /^# <<< ANYMORE_ROG END$/ {
      ends++; if (!inside || ends > 1) bad=1; inside=0; next
    }
    { if (!inside) print }
    END {
      if (inside || begins != ends || begins > 1 || bad) exit 2
      if (begins == 0 && ends == 0) exit 0
      exit 1
    }
  ' "$FAKER_CFG" > "$FAKER_TMP"
  _faker_rc=$?
  case "$_faker_rc" in
    0) rm -f "$FAKER_TMP"; log "RECOVERY_DEVICE_FAKER_NO_BLOCK" ;;
    1)
      if mv -f "$FAKER_TMP" "$FAKER_CFG"; then
        chmod 644 "$FAKER_CFG" 2>/dev/null
        chcon u:object_r:system_file:s0 "$FAKER_CFG" "${FAKER_CFG%/*}" 2>/dev/null
        log "RECOVERY_DEVICE_FAKER_ROG_BLOCK_REMOVED backup_preserved=1 provider_directory_preserved=1"
      else
        rm -f "$FAKER_TMP"; log "RECOVERY_DEVICE_FAKER_CLEANUP_FAILED; hook retained"; exit 1
      fi
      ;;
    *) rm -f "$FAKER_TMP"; log "RECOVERY_DEVICE_FAKER_MARKERS_INVALID; config untouched; hook retained"; exit 1 ;;
  esac
fi

# Release AIO ownership only after the FC backend has restored every owned record.
rm -f "$ROOT/.aio-module-version" "$ROOT/.aio-module-id" "$ROOT/rog/.uninstalling" 2>/dev/null

# PM is not required to restore sysfs. If it is not ready now, keep the hook and retry next boot.
_i=0
while [ "$_i" -lt 4 ]; do
  if "$PM" path android </dev/null >/dev/null 2>&1 || dumpsys package android >/dev/null 2>&1; then break; fi
  _i=$((_i+1)); sleep 5
done
[ "$_i" -lt 4 ] || { log "RECOVERY_RESTORE_VERIFIED_PM_NOT_READY; APK and hook retained for next boot"; exit 1; }

# Finish the deferred app uninstall. Keep this hook until PM positively confirms absence.
probe_package
_pkg_state=$?
case "$_pkg_state" in
  0)
    if ! "$PM" uninstall -k "$APK_PKG" </dev/null >/dev/null 2>&1; then
      log "RECOVERY_APP_UNINSTALL_FAILED package=$APK_PKG; retry next boot"
      exit 1
    fi
    ;;
  1) log "RECOVERY_APP_ALREADY_ABSENT package=$APK_PKG" ;;
  *) log "RECOVERY_APP_STATUS_UNKNOWN package=$APK_PKG output=$PKG_PROBE_OUT; retry next boot"; exit 1 ;;
esac
probe_package
_pkg_state=$?
case "$_pkg_state" in
  1) ;;
  0) log "RECOVERY_APP_STILL_PRESENT package=$APK_PKG; retry next boot"; exit 1 ;;
  *) log "RECOVERY_APP_VERIFY_UNKNOWN package=$APK_PKG output=$PKG_PROBE_OUT; retry next boot"; exit 1 ;;
esac
rm -f "$PENDING" "$HOOK" 2>/dev/null
log "RECOVERY_COMPLETE package=$APK_PKG hook_removed=1"
exit 0
