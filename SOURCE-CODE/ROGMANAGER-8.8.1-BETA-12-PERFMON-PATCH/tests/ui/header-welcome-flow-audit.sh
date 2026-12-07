#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$ROOT/app/src/main/java/com/kynos88/rogbattery/MainActivity.kt"
RES="$ROOT/app/src/main/res/raw/welcome_intro.gif"
python3 - "$SRC" "$RES" <<'PY'
from pathlib import Path
import sys
s=Path(sys.argv[1]).read_text()
video=Path(sys.argv[2])
checks={
    'header card attached to HOME page only': 'pages[0].addView(singleHeaderCard, 0' in s and all(f'pages[{i}].addView(singleHeaderCard' not in s for i in (1,2,3)),
    'header version text is visible and styled': 'val versionTextView = TextView(this).apply {' in s and 'visibility = View.GONE' not in s[s.index('val versionTextView = TextView(this)'):s.index('val singleHeaderCard')],
    'header version text is part of HOME card': 'singleHeaderCard.addView(versionTextView' in s,
    'unused detached header frame removed': 'val headerFrame' not in s,
    'welcome slideshow setup called from startup': 'showWelcomeVideoSetupIfNeeded { showFirstLaunchSetupIfNeeded() }' in s,
    'root setup is chained after welcome dismissal': 'showWelcomeVideoSetupIfNeeded { showFirstLaunchSetupIfNeeded() }' in s and 'showFirstLaunchSetupIfNeeded()' not in s[s.index('override fun onCreate'):s.index('showWelcomeVideoSetupIfNeeded { showFirstLaunchSetupIfNeeded() }')],
    'welcome animated GIF is a bundled resource': video.is_file() and video.stat().st_size > 100_000,
    'welcome GIF renderer is attached to slide one': 'WelcomeGifView(this)' in s and 'welcomeGif.visibility = if (slide == 0)' in s,
    'Qog_K artwork is layered on slide one': 'R.drawable.welcome_qogk_artwork' in s and 'qogArtwork.visibility = if (slide == 0)' in s,
    'intro does not launch a second permission flow': 'requestNotificationAndOverlayPermissions(autoViaRoot = true)' not in s[s.index('private fun showWelcomeVideoSetupIfNeeded'):s.index('private fun buildUi')],
}
for name,ok in checks.items(): print(('PASS' if ok else 'FAIL') + ': ' + name)
print(f'HEADER_WELCOME_AUDIT: {sum(checks.values())} passed, {len(checks)-sum(checks.values())} failed')
if not all(checks.values()): raise SystemExit(1)
PY
