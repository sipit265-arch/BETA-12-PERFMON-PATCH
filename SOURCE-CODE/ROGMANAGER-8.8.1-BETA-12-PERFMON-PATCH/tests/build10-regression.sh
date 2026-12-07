#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
MAIN="$ROOT/app/src/main/java/com/kynos88/rogbattery/MainActivity.kt"
TOAST="$ROOT/app/src/main/java/com/kynos88/rogbattery/ToastReceiver.java"
SERVICE="$ROOT/aio-beta12-template/service.sh"
fail(){ echo "FAIL $1"; exit 1; }
grep -q 'rog_header_banner' "$MAIN" || fail welcome_banner_resource
grep -q 'WELCOME TO REPUBLIK OF GOSONG' "$MAIN" || fail welcome_title_preserved
grep -q '【　Ｒ　•　Ｏ　•　Ｇ　】' "$MAIN" || fail welcome_mark_preserved
grep -q 'Slide 1 of 2' "$MAIN" || fail welcome_slides
grep -q 'makeWelcomeButton("Skip")' "$MAIN" || fail welcome_skip
grep -q 'makeWelcomeButton("Continue", true)' "$MAIN" || fail welcome_continue
grep -q 'WelcomeGifView(this)' "$MAIN" || fail welcome_gif_renderer_missing
[ -s "$ROOT/app/src/main/res/raw/welcome_intro.gif" ] || fail welcome_gif_missing
grep -q 'R.drawable.welcome_qogk_artwork' "$MAIN" || fail qogk_artwork_missing
grep -q 'GlassPillDrawable' "$TOAST" || fail toast_liquid_glass_renderer
grep -q 'resolveModeColor' "$TOAST" || fail toast_mode_color_resolver
grep -q 'ToastReceiver' "$ROOT/app/src/main/assets/payload/rog/gamed.sh" || fail toast_receiver_kept
grep -q 'com.kynos88.rog/com.kynos88.rogbattery.ToastReceiver' "$ROOT/app/src/main/assets/payload/rog/gamed.sh" || fail toast_main_package_target
sh -n "$SERVICE" || fail service_shell_syntax
grep -q 'mkdir -p "$_backup_root"' "$SERVICE" || fail backup_parent_created
grep -q 'chmod 0700 "$_backup_root"' "$SERVICE" || fail backup_parent_private
echo 'BUILD10 source regression: PASS'
