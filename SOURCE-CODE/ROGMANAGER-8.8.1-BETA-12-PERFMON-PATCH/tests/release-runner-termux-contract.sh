#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUNNER="$ROOT/scripts/release-beta12-termux.sh"
pass=0; fail=0
ok(){ if [ "$2" = "$3" ]; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1 expected=[$3] got=[$2]"; fail=$((fail+1)); fi; }
bash -n "$RUNNER"
ok live_output_logged "$(grep -Fq '| tee "$LOG"' "$RUNNER" && echo yes || echo no)" yes
ok real_exit_code_preserved "$(grep -Fq 'PIPE_RC=("${PIPESTATUS[@]}")' "$RUNNER" && grep -Fq 'RUN_RC="${PIPE_RC[0]}"' "$RUNNER" && echo yes || echo no)" yes
ok full_log_copied_to_clipboard "$(grep -Fq 'termux-clipboard-set < "$LOG"' "$RUNNER" && grep -Fq 'termux-clipboard-get | cmp -s - "$LOG"' "$RUNNER" && echo yes || echo no)" yes
ok release_log_has_unique_timestamp "$(grep -Fq 'ROGMANAGER-BETA-12-RELEASE-' "$RUNNER" && echo yes || echo no)" yes
ok apk_staged_before_packaging "$(awk 'index($0,"cp -f") && index($0,"STAGED_APK"){c=NR} index($0,"package-aio-beta12.sh"){p=NR} END{if(c && p>c) print "yes"; else print "no"}' "$RUNNER")" yes
ok final_apk_publish_after_packaging "$(awk '/package-aio-beta12.sh/{p=NR} /mv -f "\$STAGED_APK" "\$OUTAPK"/{m=NR} END{if(p && m>p) print "yes"; else print "no"}' "$RUNNER")" yes
ok beta12_identity_present "$(grep -Fq "[ \"\$CODE\" = '898' ]" "$RUNNER" && grep -Fq "[ \"\$NAME\" = '8.8.1 Beta-12' ]" "$RUNNER" && echo yes || echo no)" yes
echo "RESULT PASS=$pass FAIL=$fail"
[ "$fail" -eq 0 ]
