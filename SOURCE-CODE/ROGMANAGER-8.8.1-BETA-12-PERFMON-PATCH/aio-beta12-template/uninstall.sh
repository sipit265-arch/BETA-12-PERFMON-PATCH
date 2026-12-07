#!/system/bin/sh
# ROG MANAGER AIO uninstall hook (8.8.1 Beta-12). Idempotent: safe to run twice or after an interrupted run.
# Order matters:
#   1. mark the uninstall so the ROG supervisor and game daemon exit instead of restarting
#   2. stop the daemons that could re-apply charging controls
#   3. restore ROG-owned charging controls through the ownership journals (fc/backend.sh shutdown_restore)
#   4. only then clean temporary files and remove the app
# Nothing under $ROOT is deleted: journals, backups and user data stay. If restoration is incomplete the journals
# are kept and the problem is logged, so a later run (or the next boot) can finish the restore.
ROOT="${ROG_ROOT:-/data/adb/rogbattery}"
FPS_TMP="${ROG_FPS_TMP:-/data/local/tmp/rogmanager_fps}"
APK_PKG="${ROG_APK_PKG:-com.kynos88.rog}"
PM="${ROG_PM:-pm}"
MODDIR="${0%/*}"
RECOVERY_HOOK="${ROG_RECOVERY_HOOK:-/data/adb/service.d/rogmanager-fc-recovery.sh}"
PENDING="$ROOT/fc/uninstall.pending"
LOG_DIR="$ROOT/logs"
LOG="$LOG_DIR/aio-uninstall.log"
mkdir -p "$LOG_DIR" 2>/dev/null
log() { echo "[$(date '+%F %T' 2>/dev/null || echo uninstall)] $*" >> "$LOG" 2>/dev/null; }
install_recovery_hook() {
  mkdir -p "${RECOVERY_HOOK%/*}" "$ROOT/fc" 2>/dev/null
  [ -f "$PENDING" ] || printf '%s\n' "apk_pkg=$APK_PKG" "requested_at=$(date +%s 2>/dev/null || echo 0)" > "$PENDING" 2>/dev/null
  if [ -s "$MODDIR/fc-recovery.sh" ] && cp -f "$MODDIR/fc-recovery.sh" "$RECOVERY_HOOK" 2>/dev/null && chmod 0755 "$RECOVERY_HOOK" 2>/dev/null; then
    log "RECOVERY_HOOK_INSTALLED $RECOVERY_HOOK"
    return 0
  fi
  log "RECOVERY_HOOK_INSTALL_FAILED; APK and pending marker preserved"
  return 1
}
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
wait_pm_ready() {
  _pm_try=0
  while [ "$_pm_try" -lt 6 ]; do
    if pm path android >/dev/null 2>&1 || dumpsys package android >/dev/null 2>&1; then return 0; fi
    _pm_try=$((_pm_try + 1)); sleep 5
  done
  return 1
}
log "UNINSTALL_BEGIN root=$ROOT"
mkdir -p "$ROOT/fc" 2>/dev/null
: > "$PENDING" 2>/dev/null || log "UNINSTALL_PENDING_MARKER_CREATE_FAILED"

# 1. Marker first. rog/service.sh and rog/gamed.sh check "$MODDIR/.uninstalling" in their loops.
mkdir -p "$ROOT/rog" 2>/dev/null
: > "$ROOT/rog/.uninstalling" 2>/dev/null && log "MARKER_CREATED $ROOT/rog/.uninstalling" || log "MARKER_FAILED"

# 2. Stop daemons. TERM first so they can clean up, wait, then KILL what is left.
STOP_PATTERNS="$ROOT/fc/service.sh|$ROOT/rog/service.sh|$ROOT/rog/gamed.sh|fps_daemon.sh"
stop_all() {
  _old_ifs=$IFS; IFS='|'
  for _pat in $STOP_PATTERNS; do pkill -"$1" -f "$_pat" 2>/dev/null; done
  IFS=$_old_ifs
}
any_alive() {
  _old_ifs=$IFS; IFS='|'
  for _pat in $STOP_PATTERNS; do
    if pgrep -f "$_pat" >/dev/null 2>&1; then IFS=$_old_ifs; return 0; fi
  done
  IFS=$_old_ifs; return 1
}
stop_all TERM
_i=0
while any_alive && [ "$_i" -lt 10 ]; do sleep 1; _i=$((_i + 1)); done
if any_alive; then
  log "DAEMONS_STILL_ALIVE_AFTER_TERM waited=${_i}s; sending KILL"
  stop_all KILL
  sleep 1
fi
DAEMON_STOP_FAILED=0
if any_alive; then
  DAEMON_STOP_FAILED=1
  log "DAEMONS_NOT_STOPPED; restoration deferred to persistent recovery hook"
else
  log "DAEMONS_STOPPED"
fi

# 3. Restore ROG-owned charging/thermal controls BEFORE anything is removed. Uses the ownership journals only:
#    values changed by the ROM or another service are never overwritten.
RESTORE=nothing
if [ "$DAEMON_STOP_FAILED" = 1 ]; then
  RESTORE=incomplete
  log "RESTORE_BLOCKED daemon still alive; no concurrent node writes permitted"
elif [ -f "$ROOT/fc/backend.sh" ]; then
  _out=$(sh "$ROOT/fc/backend.sh" shutdown_restore 2>&1)
  case "$_out" in
    OK\|*) RESTORE=ok; log "SHUTDOWN_RESTORE_OK $_out" ;;
    *)     RESTORE=incomplete; log "SHUTDOWN_RESTORE_INCOMPLETE $_out; ownership journals kept for a later retry" ;;
  esac
else
  # A missing backend is safe only when there is no evidence of FC ownership to restore.
  if [ -s "$ROOT/fc/hold" ] || [ -s "$ROOT/fc/hold.journal" ] || [ -s "$ROOT/fc/cap.journal" ] || [ -s "$ROOT/fc/qcom_cur.journal" ] || [ -s "$ROOT/fc/qcom_enable.journal" ] || [ -s "$ROOT/fc/smooth-values.journal" ] || [ -s "$ROOT/fc/smooth-permissions.journal" ] || [ -s "$ROOT/fc/mode.journal" ] || [ -s "$ROOT/fc/fc_flags.journal" ] || [ -s "$ROOT/fc/ultimate.journal" ] || [ -s "$ROOT/fc/ultimate.state" ] || [ -s "$ROOT/fc/cap.active" ] || [ -s "$ROOT/fc/forced" ] || [ -s "$ROOT/fc/restore_fail" ]; then
    RESTORE=incomplete
    log "FC_BACKEND_MISSING_WITH_OWNERSHIP; recovery required"
  else
    RESTORE=nothing
    log "FC_BACKEND_MISSING_NO_OWNERSHIP"
  fi
fi

# 3b. Failed restore is a hard stop: preserve APK, HOLD, journals and ownership markers.
#     A persistent service.d hook retries once per boot, without a hot loop.
if [ "$RESTORE" = incomplete ]; then
  install_recovery_hook || log "MANUAL_RECOVERY_REQUIRED; APK/JOURNALS/HOLD/OWNERSHIP_MARKERS_PRESERVED"
  log "UNINSTALL_DEFERRED restore=incomplete; APK uninstall forbidden until recovery succeeds"
  exit 0
fi

# 3c. Clean volatile FC artifacts only after restore and ownership verification.
if [ ! -f "$ROOT/fc/backend.sh" ] && [ "$RESTORE" = nothing ]; then
  # Backend is absent and all ownership markers were confirmed absent above; daemons were stopped.
  rm -f "$ROOT/fc/daemon.pid" "$ROOT/fc/nodes" "$ROOT/fc/presign" "$ROOT/fc/effect" "$ROOT/fc/tick" "$ROOT/fc/last_tick" "$ROOT/fc/cap.active" "$ROOT/fc/cap_denied" "$ROOT/fc/cap_pre" "$ROOT/fc/ultimate.state" "$ROOT/fc/ult.state" "$ROOT/fc/ult.yield" 2>/dev/null
  if [ -d "$ROOT/fc/daemon.lock" ]; then rm -f "$ROOT/fc/daemon.lock/owner" 2>/dev/null; rmdir "$ROOT/fc/daemon.lock" 2>/dev/null || true; fi
  log "FC_RUNTIME_CLEANUP_OK backend_missing_no_ownership; volatile artifacts removed; user data retained"
fi
if [ -f "$ROOT/fc/backend.sh" ]; then
  _clean=$(sh "$ROOT/fc/backend.sh" cleanup_runtime 2>&1)
  case "$_clean" in
    OK\|*) log "FC_RUNTIME_CLEANUP_OK $_clean" ;;
    *) RESTORE=incomplete; log "FC_RUNTIME_CLEANUP_INCOMPLETE $_clean; recovery required"; install_recovery_hook || true; exit 0 ;;
  esac
fi

# 3c.0 Remove only ROG MANAGER-generated Device Faker configuration. The provider
# owns /data/adb/device_faker itself; never delete that directory or its backup.
# Run after ROG daemons stop and FC restoration succeeds. A malformed marker layout
# is left untouched and reported for manual review.
if [ -x "$MODDIR/payload/rog/spoof.sh" ] || [ -f "$MODDIR/payload/rog/spoof.sh" ]; then
  _faker_out=$(sh "$MODDIR/payload/rog/spoof.sh" cleanup 2>&1)
  case "$_faker_out" in
    OK\|device_faker_cleanup) log "DEVICE_FAKER_ROG_BLOCK_REMOVED backup_preserved=1 provider_directory_preserved=1" ;;
    *) log "DEVICE_FAKER_CLEANUP_DEFERRED output=$_faker_out; provider config left untouched"; install_recovery_hook || log "DEVICE_FAKER_RECOVERY_HOOK_FAILED"; log "UNINSTALL_DEFERRED device_faker_cleanup_incomplete; APK retained"; exit 0 ;;
  esac
else
  log "DEVICE_FAKER_CLEANUP_SKIPPED spoof_script_missing"
fi

# 3c.1 Temporary FPS files are safe to remove after restore and daemon stop; do this even if PackageManager
# is unavailable, so a deferred APK cleanup does not leave transient recording files behind.
if [ -n "$FPS_TMP" ] && [ -d "$FPS_TMP" ]; then
  rm -rf "$FPS_TMP" 2>/dev/null && log "FPS_TMP_REMOVED $FPS_TMP"
fi

# 3d. Release module ownership ONLY after a successful restore. The standalone installer refuses to run while
#     .aio-module-version exists, so a leftover marker would block the standalone engine after the module is gone.
rm -f "$ROOT/.aio-module-version" "$ROOT/.aio-module-id" 2>/dev/null && log "AIO_OWNERSHIP_MARKERS_REMOVED"
if ! wait_pm_ready; then
  install_recovery_hook || log "MANUAL_APP_CLEANUP_REQUIRED; pending marker retained"
  log "UNINSTALL_DEFERRED PackageManager not ready after FC restore; APK retained"
  exit 0
fi

# 5. Remove the app. -k keeps app data. Never interpret a PM/Binder error as absence.
probe_package
_pkg_state=$?
case "$_pkg_state" in
  0)
    if "$PM" uninstall -k "$APK_PKG" </dev/null >/dev/null 2>&1; then
      log "APK_UNINSTALL_REQUEST_ACCEPTED $APK_PKG"
    elif cmd package uninstall -k "$APK_PKG" </dev/null >/dev/null 2>&1; then
      log "APK_UNINSTALL_REQUEST_ACCEPTED $APK_PKG via cmd package"
    else
      log "APK_UNINSTALL_FAILED $APK_PKG; recovery retained"
    fi
    ;;
  1) log "APK_CONFIRMED_ABSENT $APK_PKG" ;;
  *)
    log "APK_STATUS_UNKNOWN_PM_ERROR output=$PKG_PROBE_OUT; recovery retained"
    install_recovery_hook || log "MANUAL_APP_CLEANUP_REQUIRED; pending marker retained"
    log "UNINSTALL_DEFERRED package_status=unknown"
    exit 0
    ;;
esac

# Verify package state before removing the persistent recovery path.
probe_package
_pkg_state=$?
case "$_pkg_state" in
  0) log "APK_STILL_PRESENT $APK_PKG; pending marker and recovery hook retained" ;;
  1)
    rm -f "$PENDING" "$RECOVERY_HOOK" 2>/dev/null
    log "APK_ABSENCE_CONFIRMED; UNINSTALL_PENDING_AND_RECOVERY_HOOK_CLEARED"
    ;;
  *)
    log "APK_VERIFY_UNKNOWN_PM_ERROR output=$PKG_PROBE_OUT; pending marker and recovery hook retained"
    ;;
esac

log "UNINSTALL_END restore=$RESTORE"
exit 0
