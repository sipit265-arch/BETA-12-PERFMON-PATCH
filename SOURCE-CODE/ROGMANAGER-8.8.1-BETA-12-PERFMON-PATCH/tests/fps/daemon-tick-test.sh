#!/usr/bin/env bash
# Behavioural test of fps_daemon.sh with a FAKE dumpsys on PATH (no device needed).
# Verifies: atomic tick publishing (fps.tick = "seq uptime_ms line"), strictly increasing seq, FULL and MINIMAL
# line shapes, bg when the target is not in front, per-tick windows stats.<seq> with an exact "# tick=<seq>"
# header that is written BEFORE the tick is published (no mismatch while the daemon is busy), bounded retention,
# exact package matching when a second layer has a prefix-sharing name (com.game / com.game.lite), a daemon
# restart (seq reset, uptime rising), and atomic temp+rename writes.
# Limits: the fake dumpsys only mimics the output shape; no real SurfaceFlinger is involved.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DAEMON="${DAEMON:-$ROOT/app/src/main/assets/fps/fps_daemon.sh}"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; mkdir -p "$BIN"
BIN2="$TMP/bin_pkg"; mkdir -p "$BIN2"
pass=0; fail=0
ok(){ if [ "$1" = "true" ]; then echo "PASS $2"; pass=$((pass+1)); else echo "FAIL $2"; fail=$((fail+1)); fi; }

# Single-layer fake. FAKE_SLOW (seconds) delays the timestats dump so the daemon stays busy inside fps_of.
cat > "$BIN/dumpsys" <<'EOF'
#!/bin/sh
case "$*" in
  window*) echo "  mFocusedApp=ActivityRecord{1 u0 ${FAKE_FG:-com.test.game}/.MainActivity t5}" ;;
  *"--timestats -dump"*)
    [ -n "${FAKE_SLOW:-}" ] && sleep "$FAKE_SLOW"
    echo "statsStart = 1000000000"; echo "statsEnd = 2000000000"
    echo "layerName = SurfaceView[com.test.game/com.test.game.MainActivity]#1"
    echo "packageName = com.test.game"; echo "totalFrames = 60"; echo "droppedFrames = 1"
    echo "jankyFrames = 2"; echo "averageFPS = 59.9"
    echo "present2present histogram is as below:"; echo "16ms=55, 50ms=5" ;;
esac
exit 0
EOF
chmod +x "$BIN/dumpsys"

# Two layers whose names share a prefix. The busier lite layer (300 frames, 30 FPS) must NOT be picked for com.test.game.
cat > "$BIN2/dumpsys" <<'EOF'
#!/bin/sh
case "$*" in
  window*) echo "  mFocusedApp=ActivityRecord{1 u0 ${FAKE_FG:-com.test.game}/.MainActivity t5}" ;;
  *"--timestats -dump"*)
    echo "statsStart = 1000000000"; echo "statsEnd = 2000000000"
    echo "layerName = SurfaceView[com.test.game.lite/com.test.game.lite.Main](BLAST)#7"
    echo "packageName = com.test.game.lite"; echo "totalFrames = 300"; echo "droppedFrames = 9"
    echo "jankyFrames = 9"; echo "averageFPS = 30.0"
    echo "present2present histogram is as below:"; echo "33ms=300"
    echo "layerName = SurfaceView[com.test.game/com.test.game.MainActivity](BLAST)#1"
    echo "packageName = com.test.game"; echo "totalFrames = 60"; echo "droppedFrames = 1"
    echo "jankyFrames = 2"; echo "averageFPS = 59.9"
    echo "present2present histogram is as below:"; echo "16ms=55, 50ms=5" ;;
esac
exit 0
EOF
chmod +x "$BIN2/dumpsys"

# run_daemon <workdir> <target> <mode> <seconds> <samplefile>
# Env: BINDIR (fake dumpsys directory), SAMPLE_SLEEP (sampling interval), FAKE_SLOW (see above).
# Writes: <samplefile> (fps.tick lines), <samplefile>.hdr ("seq|header of stats.<seq>" or "seq|MISSING"),
#         <samplefile>.cnt (number of stats.* files at each sample).
run_daemon(){
  local w="$1" target="$2" mode="$3" secs="$4" sample="$5"
  mkdir -p "$w"; cd "$w"
  local ipc="${IPC_DIR:-$w/ipc}"
  mkdir -p "$ipc"
  echo "$mode" > mode.txt
  [ -z "$target" ] || echo "$target" > target_pkg.txt
  touch "$ipc/fps.heartbeat" "$ipc/fps_target.heartbeat" running.flag
  PATH="${BINDIR:-$BIN}:$PATH" ROG_TEST_MODE=1 ROG_TEST_DUMPSYS_BIN="${BINDIR:-$BIN}/dumpsys" ROG_TELEMETRY_IPC="$ipc" ROG_TELEMETRY_UID="${IPC_UID:-$(id -u)}" sh "$DAEMON" "$w" >/dev/null 2>&1 &
  local pid=$!
  : > "$sample"; : > "$sample.hdr"; : > "$sample.cnt"
  local end=$((SECONDS + secs))
  while [ "$SECONDS" -lt "$end" ]; do
    # fps.tick is read ONCE. The same bytes give the line for the sample file and the seq that selects stats.<seq>.
    # A second read could return a newer tick between the two reads and pair a window with the wrong tick.
    tl=$(cat fps.tick 2>/dev/null || true)
    if [ -n "$tl" ]; then
      printf '%s\n' "$tl" >> "$sample"
      t=${tl%% *}
      h=$(head -n 1 "stats.$t" 2>/dev/null || true)
      [ -n "$h" ] || h=MISSING
      echo "$t|$h" >> "$sample.hdr"
      ls stats.[0-9]* 2>/dev/null | wc -l >> "$sample.cnt" || true
    fi
    sleep "${SAMPLE_SLEEP:-0.2}"
  done
  rm -f running.flag
  # Signal first, then enforce a hard upper bound even if a fake dumpsys child
  # leaves the shell waiting in a foreground command.
  kill -TERM "$pid" 2>/dev/null || true
  for _ in 1 2 3 4 5; do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
  kill -KILL "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  cd "$ROOT"
}

# ---- FULL mode, target in front -------------------------------------------------------------
S1="$TMP/full.samples"
run_daemon "$TMP/w_full" "com.test.game" "FULL" 4 "$S1"
seqs=$(awk 'NF>=3 {print $1}' "$S1" | awk '!seen[$0]++')
n=$(printf '%s\n' "$seqs" | grep -c . || true)
ok "$([ "$n" -ge 3 ] && echo true || echo false)" "FULL: at least 3 distinct ticks observed (got $n)"
pkg_tick=$(awk 'NF>=4 {print $4}' "$S1" | sort -u | tr '\n' ' ')
ok "$([ "$pkg_tick" = "com.test.game " ] && echo true || echo false)" "package: each published FULL tick carries its own package (got '$pkg_tick')"
mono=$(printf '%s\n' "$seqs" | awk 'NR>1 && $1<=prev {bad=1} {prev=$1} END{print bad?"false":"true"}')
ok "$mono" "FULL: tick sequence strictly increasing"
shape=$(awk 'NF>=3 && $1 ~ /^[0-9]+$/ && ($2 ~ /^-?[0-9]+$/) {print "ok"}' "$S1" | sort -u)
ok "$([ "$shape" = "ok" ] && echo true || echo false)" "FULL: every tick is 'seq uptime_ms line'"
fps_ok=$(awk 'NF>=3 {split($3,a,"|"); if (a[1]=="59.9") c++} END{print (c>=3)?"true":"false"}' "$S1")
ok "$fps_ok" "FULL: fps field is 59.9 from averageFPS"
tele=$(awk 'NF>=3 {n=split($3,a,"|"); if (n>=6) c++} END{print (c>=1)?"true":"false"}' "$S1")
ok "$tele" "FULL: telemetry fields present (6 pipe-separated parts)"
ts_mono=$(awk 'NF>=3 && $2 ~ /^[0-9]+$/ {if (have && $2+0 < prev) bad=1; prev=$2+0; have=1} END{print bad?"false":"true"}' "$S1")
ok "$ts_mono" "FULL: uptime timestamps non-decreasing"
# Every sampled tick must find its own window: stats.<seq> exists and its header is exactly "# tick=<seq>".
hdr_ok=$(awk -F'|' 'NF==2 { c++; if ($2 != "# tick=" $1) bad++ } END { print (c>=5 && bad==0) ? "true" : "false" }' "$S1.hdr")
ok "$hdr_ok" "FULL: every sampled tick has stats.<seq> with header '# tick=<seq>'"
cnt_ok=$(awk '{ if ($1+0 > max) max = $1+0 } END { print (max>=1 && max<=3) ? "true" : "false" }' "$S1.cnt")
ok "$cnt_ok" "FULL: at most 3 per-tick window files are kept (retention)"

# ---- Race: slow dumpsys keeps the daemon busy inside fps_of while the reader samples every 20 ms ----
S5="$TMP/race.samples"
FAKE_SLOW=0.15 SAMPLE_SLEEP=0.02 run_daemon "$TMP/w_race" "com.test.game" "FULL" 6 "$S5"
race_bad=$(awk -F'|' 'NF==2 { c++; if ($2 != "# tick=" $1) bad++ } END { print bad+0 }' "$S5.hdr")
race_n=$(awk -F'|' 'NF==2 { c++ } END { print c+0 }' "$S5.hdr")
ok "$([ "$race_n" -ge 50 ] && [ "$race_bad" -eq 0 ] && echo true || echo false)" "race: $race_n samples while the daemon is mid-window, mismatches=$race_bad (expected 0)"
race_missing=$(awk -F'|' '$2=="MISSING"{c++} END{print c+0}' "$S5.hdr")
ok "$([ "$race_missing" -eq 0 ] && echo true || echo false)" "race: no sampled tick is missing its window (missing=$race_missing)"

# ---- MINIMAL mode: same tick format, status only -----------------------------------------
S2="$TMP/min.samples"
run_daemon "$TMP/w_min" "com.test.game" "MINIMAL" 3 "$S2"
min_shape=$(awk 'NF>=3 {if ($3 ~ /^[0-9.]+$/) c++} END{print (c>=2)?"true":"false"}' "$S2")
ok "$min_shape" "MINIMAL: line is status only (no telemetry parts)"

# ---- Package matching: com.test.game must not take the com.test.game.lite layer ---------------
S6="$TMP/pkg_game.samples"
BINDIR="$BIN2" run_daemon "$TMP/w_pkg_game" "com.test.game" "FULL" 3 "$S6"
pkg_game=$(awk 'NF>=3 {split($3,a,"|"); print a[1]}' "$S6" | sort -u | tr '\n' ' ')
ok "$([ "$pkg_game" = "59.9 " ] && echo true || echo false)" "package: target com.test.game reports 59.9 only (got '$pkg_game')"
S7="$TMP/pkg_lite.samples"
FAKE_FG=com.test.game.lite BINDIR="$BIN2" run_daemon "$TMP/w_pkg_lite" "com.test.game.lite" "FULL" 3 "$S7"
pkg_lite=$(awk 'NF>=3 {split($3,a,"|"); print a[1]}' "$S7" | sort -u | tr '\n' ' ')
ok "$([ "$pkg_lite" = "30.0 " ] && echo true || echo false)" "package: target com.test.game.lite reports its own 30.0 only (got '$pkg_lite')"

# ---- target not in front -> 'bg' ---------------------------------------------------------
S3="$TMP/bg.samples"
run_daemon "$TMP/w_bg" "com.test.other" "FULL" 3 "$S3"
# FULL-mode lines carry telemetry after the status: "bg|-|-|-|-". The recorder reads the first field.
bg_ok=$(awk 'NF>=3 {split($3,a,"|"); if (a[1]=="bg") c++} END{print (c>=2)?"true":"false"}' "$S3")
ok "$bg_ok" "bg: target not in foreground publishes 'bg' with a sequence"
bg_nohdr=$(awk -F'|' 'NF==2 && $2 ~ /^# tick=/ {c++} END{ print (c==0)?"true":"false" }' "$S3.hdr")
ok "$bg_nohdr" "bg: no window is bound to a bg tick"

# ---- Restart: second daemon run in the same directory -----------------------------------------
S4a="$TMP/restart1.samples"; S4b="$TMP/restart2.samples"
W4="$TMP/w_restart"
run_daemon "$W4" "com.test.game" "FULL" 3 "$S4a"
run_daemon "$W4" "com.test.game" "FULL" 3 "$S4b"
first_b=$(awk 'NF>=3 {print $1; exit}' "$S4b")
last_a=$(awk 'NF>=3 {last=$1} END{print last+0}' "$S4a")
ok "$([ -n "$first_b" ] && [ "$first_b" -gt "$last_a" ] && echo true || echo false)" "restart: second run starts above the last seq of run 1 (first=$first_b, last_run1=$last_a)"
distinct_b=$(awk 'NF>=3 {print $1}' "$S4b" | awk '!seen[$0]++' | grep -c . || true)
ok "$([ "$distinct_b" -ge 2 ] && echo true || echo false)" "restart: new ticks keep being published after the seq reset (got $distinct_b)"
hdr_b=$(awk -F'|' 'NF==2 { c++; if ($2 != "# tick=" $1) bad++ } END { print (c>=2 && bad==0) ? "true" : "false" }' "$S4b.hdr")
ok "$hdr_b" "restart: windows of the second run bind to its own seq (no stale window from run 1)"
up_mono=$(cat "$S4a" "$S4b" | awk 'NF>=3 && $2 ~ /^[0-9]+$/ {if (have && $2+0 < prev) bad=1; prev=$2+0; have=1} END{print bad?"false":"true"}')
ok "$up_mono" "restart: uptime stays non-decreasing across the daemon restart"

# ---- Atomic publish: temp file then rename, never a direct write ---------------------------
atomic_tick=$(grep -cF 'echo "$TICK_SEQ $_pl_ts $1 ${TICK_PKG:--}" > fps.tick.tmp && mv fps.tick.tmp fps.tick' "$DAEMON" || true)
ok "$([ "$atomic_tick" -ge 1 ] && echo true || echo false)" "atomic: fps.tick is written to fps.tick.tmp and renamed"
atomic_stats=$(grep -cF 'mv stats.tmp "stats.$n"' "$DAEMON" || true)
ok "$([ "$atomic_stats" -ge 1 ] && echo true || echo false)" "atomic: stats.<seq> is written to stats.tmp and renamed"
direct=$(grep -cE '(^|[^.])> *fps\.tick( |$)|> *stats\.[^t]' "$DAEMON" || true)
ok "$([ "$direct" -eq 0 ] && echo true || echo false)" "atomic: no direct write to fps.tick or stats.<seq>"

# ---- Atomic app-readable IPC snapshot ------------------------------------------------------
IPC="$TMP/ipc"; mkdir -p "$IPC"
IPC_DIR="$IPC" IPC_UID="$(id -u)" run_daemon "$TMP/w_ipc" "com.test.game" "FULL" 3 "$TMP/ipc.samples"
state="$IPC/telemetry.state"
ipc_exists="$([ -s "$state" ] && echo true || echo false)"
ok "$ipc_exists" "IPC: telemetry.state is published"
ipc_keys="$([ -s "$state" ] && grep -q '^fps_tick=' "$state" && grep -q '^fps_line=' "$state" && grep -q '^fps_pkg=' "$state" && grep -q '^fps_stats_b64=' "$state" && echo true || echo false)"
ok "$ipc_keys" "IPC: FPS tick, line, package and stats are in one snapshot"
ipc_mode="$([ -f "$state" ] && [ "$(stat -c %a "$state")" = 644 ] && echo true || echo false)"
ok "$ipc_mode" "IPC: snapshot permissions are 0644"
ipc_owner="$([ -f "$state" ] && [ "$(stat -c %u "$state")" = "$(id -u)" ] && echo true || echo false)"
ok "$ipc_owner" "IPC: snapshot is owned by the app uid"

# ---- Battery-only consumer: daemon remains active without FPS target or SurfaceFlinger work ----
WB="$TMP/w_battery_only"; mkdir -p "$WB/ipc"; echo FULL > "$WB/mode.txt"
touch "$WB/ipc/battery.heartbeat" "$WB/running.flag"
PATH="$BIN:$PATH" ROG_TELEMETRY_IPC="$WB/ipc" ROG_TELEMETRY_UID="$(id -u)" sh "$DAEMON" "$WB" >/dev/null 2>&1 & BPID=$!
sleep 1
battery_seq1=$(sed -n 's/^fps_tick=\([0-9][0-9]*\).*/\1/p' "$WB/ipc/telemetry.state" 2>/dev/null)
sleep 2
battery_seq2=$(sed -n 's/^fps_tick=\([0-9][0-9]*\).*/\1/p' "$WB/ipc/telemetry.state" 2>/dev/null)
battery_alive="$(kill -0 "$BPID" 2>/dev/null && echo true || echo false)"
ok "$([ -n "$battery_seq1" ] && [ -n "$battery_seq2" ] && [ "$battery_seq2" -gt "$battery_seq1" ] && echo true || echo false)" "battery-only: telemetry snapshots advance with no FPS target (seq=$battery_seq1->$battery_seq2)"
ok "$battery_alive" "battery-only: daemon remains alive while battery consumer lease is fresh"
rm -f "$WB/ipc/battery.heartbeat" "$WB/running.flag"
kill -TERM "$BPID" 2>/dev/null || true
for _ in 1 2 3 4 5; do kill -0 "$BPID" 2>/dev/null || break; sleep 1; done
kill -KILL "$BPID" 2>/dev/null || true; wait "$BPID" 2>/dev/null || true

# ---- Expired FPS target must not terminate a still-live battery consumer ----------------------
WR="$TMP/w_stale_target"; mkdir -p "$WR/ipc"; echo FULL > "$WR/mode.txt"
echo com.test.game > "$WR/target_pkg.txt"
touch "$WR/ipc/battery.heartbeat" "$WR/running.flag"
# A deliberately old target lease; consumer heartbeat remains fresh.
touch -d '2 minutes ago' "$WR/ipc/fps_target.heartbeat"
PATH="$BIN:$PATH" ROG_TELEMETRY_IPC="$WR/ipc" ROG_TELEMETRY_UID="$(id -u)" sh "$DAEMON" "$WR" >/dev/null 2>&1 & RPID=$!
sleep 2
stale_target_cleared="$([ ! -e "$WR/target_pkg.txt" ] && echo true || echo false)"
rooted_consumer_alive="$(kill -0 "$RPID" 2>/dev/null && echo true || echo false)"
ok "$stale_target_cleared" "stale FPS target: daemon clears expired target lease"
ok "$rooted_consumer_alive" "stale FPS target: daemon stays alive for battery consumer"
rm -f "$WR/ipc/battery.heartbeat" "$WR/running.flag"
for _ in 1 2 3 4 5; do kill -0 "$RPID" 2>/dev/null || break; sleep 1; done
kill -TERM "$RPID" 2>/dev/null || true; wait "$RPID" 2>/dev/null || true

# ---- Consumer and target heartbeat are separate protocol fields ------------------------------
contract_ok="$([ -f "$IPC" ] 2>/dev/null || true)"
ok "$(grep -q 'battery.heartbeat' "$DAEMON" && grep -q 'fps.heartbeat' "$DAEMON" && grep -q 'perfmon.heartbeat' "$DAEMON" && grep -q 'fps_target.heartbeat' "$DAEMON" && ! grep -q 'client.heartbeat' "$DAEMON" && echo true || echo false)" "lifecycle: consumer leases and FPS target lease are independent"

echo "RESULT PASS=$pass FAIL=$fail"
(( fail == 0 ))
