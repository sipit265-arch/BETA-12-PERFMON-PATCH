#!/system/bin/sh
# Fast Charging
# Backend: charge limit, Boost/current limit, thermal control, session history

ACTION=$1
ARG=$2

MODID="rogbattery/fc"
FC_AUTHOR="Kynos88"
FC_BUILD="sandykinos"
FC_MARK="fastcharging-backend"   # penanda untuk memastikan folder modul berisi backend ini
CONF_DIR="/data/adb/rogbattery/fc"
CONF="$CONF_DIR/config"
LOGFILE="$CONF_DIR/fastcharge.log"
DEF_MA=3000
MIN_MA=1000
MAX_MA=6000

mkdir -p "$CONF_DIR" 2>/dev/null

write_log() {
    if [ -f "$LOGFILE" ]; then
        LINES=$(wc -l < "$LOGFILE" 2>/dev/null | tr -d ' ')
        if [ -n "$LINES" ] && [ "$LINES" -gt 2000 ] 2>/dev/null; then
            tail -n 800 "$LOGFILE" > "$LOGFILE.tmp" 2>/dev/null
            mv "$LOGFILE.tmp" "$LOGFILE" 2>/dev/null
        fi
    fi
    _line="[$(date +'%H:%M:%S')] [BACKEND] $1"
    if ! echo "$_line" >> "$LOGFILE" 2>/dev/null; then
        echo "$_line" >> /data/local/tmp/rog-manager-fc-backend.log 2>/dev/null || true
    fi
}

get_conf() {
    V=$(grep -m 1 "^$1=" "$CONF" 2>/dev/null | cut -d'=' -f2 | tr -d '\r\n ')
    [ -z "$V" ] && V="$2"
    echo "$V"
}

get_conf_int() { # key default min max; rejects corrupt/out-of-range values
    _v=$(get_conf "$1" "$2")
    case "$_v" in ''|*[!0-9]*) write_log "Invalid config $1='$_v'; using default $2"; _v=$2 ;; esac
    if [ "$_v" -lt "$3" ] || [ "$_v" -gt "$4" ]; then
        write_log "Out-of-range config $1='$_v'; using default $2"; _v=$2
    fi
    echo "$_v"
}

set_conf() {
    grep -v "^$1=" "$CONF" 2>/dev/null > "$CONF.tmp"
    echo "$1=$2" >> "$CONF.tmp"
    mv "$CONF.tmp" "$CONF" 2>/dev/null
}

rd() { cat "$1" 2>/dev/null | tr -d '\r\n'; }


# ---- Kepemilikan node (ownership journal) ----
# Setiap node yang diubah ROG dicatat dulu: "node|nilai_awal|nilai_tulis". nilai_tulis = "-" selama
# belum berhasil ditulis. Restore hanya untuk node yang masih memegang nilai_tulis milik ROG,
# dan kembali ke nilai_awal persis (bukan default yang diasumsikan).
J_HOLD="$CONF_DIR/hold.journal"
J_CAP="$CONF_DIR/cap.journal"
J_QCOM_CUR="$CONF_DIR/qcom_cur.journal"
J_QCOM_EN="$CONF_DIR/qcom_enable.journal"
J_SMOOTH="$CONF_DIR/smooth-values.journal"
J_SMOOTH_PERM="$CONF_DIR/smooth-permissions.journal"
MODE_J="$CONF_DIR/mode.journal"
# Journal written by the previous (Beta-0.9 GPT) Fast Charging profile; recovered once, never written again.
J_LEGACY_FC="$CONF_DIR/ultimate.journal"
# Legacy Smooth Thermals recovery only. New code never opens sysfs permissions,
# never writes thermal/JEITA thresholds, and never applies the old preset.
mode_restore() {
    [ -s "$J_SMOOTH_PERM" ] || return 0
    KEEP="$J_SMOOTH_PERM.keep"; : > "$KEEP"; FAIL=0
    while IFS='|' read -r N M0; do
        [ -n "$N" ] || continue
        [ -e "$N" ] || continue
        MC=$(stat -c %a "$N" 2>/dev/null)
        if [ "$MC" = 777 ]; then
            chmod "$M0" "$N" 2>/dev/null || { echo "$N|$M0" >> "$KEEP"; FAIL=1; }
        elif [ "$MC" != "$M0" ]; then
            write_log "Permission restore dilewati; mode $N berubah pihak lain ($MC)"
        fi
    done < "$J_SMOOTH_PERM"
    if [ "$FAIL" = 1 ]; then mv "$KEEP" "$J_SMOOTH_PERM"; return 1; fi
    rm -f "$KEEP" "$J_SMOOTH_PERM"; return 0
}
smooth_restore() {
    own_release "$J_SMOOTH" || return 1
    mode_restore || return 1
    return 0
}
RESTORE_FAIL="$CONF_DIR/restore_fail"
CAP_DENIED="$CONF_DIR/cap_denied"
CAP_ACTIVE="$CONF_DIR/cap.active"
NODES_STATE="$CONF_DIR/nodes"
CAP_NODE=/sys/class/power_supply/battery/constant_charge_current_max
CAP_NODE_MAIN=/sys/class/power_supply/main/constant_charge_current_max

# Android /system/bin/sh pada perangkat target tidak memproses pola parameter
# ${value#*|} / ${value%%|*} seperti yang diasumsikan script lama.
# Semua parsing record ber-delimiter wajib melalui cut agar konsisten.
field_get() { # $1 record, $2 nomor kolom (1-based)
    printf '%s\n' "$1" | cut -d'|' -f"$2"
}
own_ent() { # $1 journal, $2 node -> "v0|vt" bila ada
    grep -m 1 "^$2|" "$1" 2>/dev/null | cut -d'|' -f2-3
}
# FIX19: nilai asli vendor per node disimpan sekali di $CONF_DIR/orig/. Tidak pernah ditimpa nilai tulisan ROG.
ORIG_DIR="$CONF_DIR/orig"
orig_key() { printf '%s' "$1" | tr '/' '_'; }
orig_get() { [ -f "$ORIG_DIR/$(orig_key "$1")" ] && cat "$ORIG_DIR/$(orig_key "$1")" 2>/dev/null; }
orig_seed() { # $1 node, $2 nilai asli bawaan (dipakai bila belum ada catatan)
    [ -n "$(orig_get "$1")" ] && return 0
    mkdir -p "$ORIG_DIR" 2>/dev/null
    printf '%s\n' "$2" > "$ORIG_DIR/$(orig_key "$1")" 2>/dev/null
}
orig_default() { # Never guess a vendor/ROM default: snapshot the live value immediately before ROG first writes.
    rd "$1"
}
own_put() { # $1 journal, $2 node, $3 v0, $4 vt
    grep -v "^$2|" "$1" 2>/dev/null > "$1.tmp"
    echo "$2|$3|$4" >> "$1.tmp"
    mv "$1.tmp" "$1"
}
own_del() { # $1 journal, $2 node
    grep -v "^$2|" "$1" 2>/dev/null > "$1.tmp"
    if [ -s "$1.tmp" ]; then mv "$1.tmp" "$1"; else rm -f "$1.tmp" "$1"; fi
}
node_write() { # tulis $2 ke $1, lalu baca ulang sampai 2 detik; sukses hanya bila nilai read back sama
    # Sysfs vendor bisa menerapkan nilai sedikit terlambat (restrict_cur terbukti begitu di vayu).
    # Node read-only: echo failed langsung, tidak perlu menunggu (menjaga apply di bawah batas timeout bridge 20 s).
    NW_WHY=echo
    echo "$2" > "$1" 2>/dev/null || return 1
    NW_WHY=readback
    NW_I=0
    while [ "$NW_I" -lt 10 ]; do
        [ "$(rd "$1")" = "$2" ] && { NW_WHY=ok; return 0; }
        sleep 0.2; NW_I=$((NW_I + 1))
    done
    return 1
}
# Ambil alih satu node. $1 journal, $2 node, $3 target, $4 mode:
#   lower = hanya boleh menurunkan nilai kernel (untuk pengaman; ROG tidak menaikkan nilai kernel)
#   any   = boleh mengubah ke arah mana pun (hanya dipakai untuk node yang sudah dimiliki ROG)
own_take() {
    # FIX14: T lokal. Sebelumnya T global tertimpa oleh pemanggil own_take (mis. nilai 1 dari restrict_chg),
    # sehingga fallback FCC menulis constant_charge_current_max=1 (ditolak kernel).
    local T
    J=$1; N=$2; T=$3; MODE=$4; TAKE_WHY=""
    [ -e "$N" ] || return 1
    [ -w "$N" ] || { write_log "Cannot write $N (read-only)"; return 1; }
    CUR=$(rd "$N")
    case "$CUR" in ''|*[!0-9]*) write_log "Original value $N is invalid ('$CUR'): was not written"; return 1 ;; esac
    ENT=$(own_ent "$J" "$N")
    if [ -n "$ENT" ]; then
        # FIX19: journal lama bisa menyimpan nilai ROG sebagai V0; V0 yang benar adalah nilai asli vendor.
        orig_seed "$N" "$(orig_default "$N")"
        ORV=$(orig_get "$N"); [ -n "$ORV" ] && ENT="$ORV|$(field_get "$ENT" 2)"
    fi
    if [ "$CUR" = "$T" ]; then
        # Nilai yang kebetulan sama bukan bukti ROG menulis node.
        # Hanya pulihkan jurnal tertunda (nilai awal sudah dicatat sebelum write).
        if [ -n "$ENT" ]; then
            V0=$(field_get "$ENT" 1); VT=$(field_get "$ENT" 2)
            if [ "$VT" = "$T" ]; then return 0; fi
            if [ "$VT" = "-" ]; then own_put "$J" "$N" "$V0" "$T"; return 0; fi
        fi
        return 1
    fi
    if [ -n "$ENT" ]; then
        VT=$(field_get "$ENT" 2)
        if [ "$VT" != "-" ] && [ "$CUR" != "$VT" ]; then
            own_del "$J" "$N"; ENT=""
            write_log "$N was changed externally (current value $CUR): ownership released; value was not overwritten"
        fi
    fi
    if [ -n "$ENT" ]; then
        V0=$(field_get "$ENT" 1)
        if node_write "$N" "$T"; then own_put "$J" "$N" "$V0" "$T"; return 0; fi
        TAKE_WHY=$NW_WHY
        write_log "$(take_reason "$N" "$T" "$NW_WHY")"; return 1
    fi
    if [ "$MODE" = "lower" ] && [ "$T" -ge "$CUR" ]; then
        return 0
    fi
    orig_seed "$N" "$(orig_default "$N")"
    ORV=$(orig_get "$N"); [ -n "$ORV" ] || ORV=$CUR
    own_put "$J" "$N" "$ORV" "-"          # nilai asli dicatat SEBELUM tulisan pertama
    if node_write "$N" "$T"; then own_put "$J" "$N" "$ORV" "$T"; rm -f "$CAP_DENIED"; return 0; fi
    TAKE_WHY=$NW_WHY
    # tulis failed dan node tidak berubah: jangan klaim kepemilikan
    if [ "$(rd "$N")" = "$CUR" ]; then own_del "$J" "$N"; fi
    if [ "$NW_WHY" = "echo" ]; then echo "$(date +%s)" > "$CAP_DENIED"; fi
    write_log "$(take_reason "$N" "$T" "$NW_WHY")"
    return 1
}
# Pesan failed yang jujur: 'echo' = kernel/SELinux menolak penulisan; 'readback' = tulisan diterima tapi nilai berbeda (kemungkinan ditimpa pihak lain)
take_reason() { # $1 node, $2 target, $3 why
    case "$3" in
        echo) echo "Penulisan $1=$2 ditolak kernel/izin (echo failed)" ;;
        *)    echo "Nilai $1 does not match target $2 after write (read back $(rd "$1")): may have been changed externally; retry on the next operation" ;;
    esac
}
# Pulihkan node milik ROG. Return 0 bila semua beres. Bila failed, backup disimpan dan status ditulis.
own_release() { # $1 journal; retain unresolved ownership records, never overwrite external changes
    J=$1
    [ -s "$J" ] || { rm -f "$J"; return 0; }
    KEEP="$J.keep"; : > "$KEEP"; FAILS=0
    while IFS='|' read -r N V0 VT; do
        [ -n "$N" ] || continue
        ORV=$(orig_get "$N"); [ -n "$ORV" ] && V0=$ORV   # FIX19: restore ke nilai asli vendor
        if [ ! -f "$N" ]; then
            write_log "Restore $N failed: node not found or invalid; journal retained"
            FAILS=$((FAILS + 1)); echo "$N|$V0|$VT" >> "$KEEP"; continue
        fi
        CUR=$(rd "$N")
        [ "$CUR" = "$V0" ] && continue
        if [ "$VT" = "-" ]; then
            # A pending write has no proven ROG value. Only discard if still at original value.
            write_log "Restore conflict for $N: write is not verified; current value $CUR was left untouched"
            FAILS=$((FAILS + 1)); echo "$N|$V0|$VT" >> "$KEEP"; continue
        fi
        if [ "$CUR" != "$VT" ]; then
            write_log "Restore $N dilewati: nilai $CUR bukan milik ROG (tulis $VT); jurnal dilepas"
            continue
        fi
        if [ ! -w "$N" ]; then
            FAILS=$((FAILS + 1)); echo "$N|$V0|$VT" >> "$KEEP"; continue
        fi
        if node_write "$N" "$V0"; then
            write_log "Dipulihkan $N=$V0"
        else
            FAILS=$((FAILS + 1)); echo "$N|$V0|$VT" >> "$KEEP"
            write_log "Restore $N failed (read back $(rd "$N"), target $V0); backup dipertahankan"
        fi
    done < "$J"
    if [ "$FAILS" -gt 0 ]; then
        mv "$KEEP" "$J"; echo "$(date +%s) failed=$FAILS" > "$RESTORE_FAIL"; return 1
    fi
    rm -f "$KEEP" "$J"; return 0
}


# Batas arus (mA) = plafon constant_charge_current_max. Kernel tetap memilih arus di bawah plafon.
# constant_charge_current dan node usb/* tidak pernah ditulis.
# Daemon FC aktif hanya bila PID di daemon.pid masih berjalan dan cmdline-nya fc/service.sh.
daemon_alive() { # 1 = PID di daemon.pid masih proses service.sh FC yang sama (PID + waktu mulai cocok)
    [ -s "$CONF_DIR/daemon.pid" ] || { echo 0; return 0; }
    read -r DP DS < "$CONF_DIR/daemon.pid" 2>/dev/null || true
    case "$DP:$DS" in ''|:*|*:|*[!0-9:]*) echo 0; return ;; esac
    [ "$(sed 's/.*) //' "/proc/$DP/stat" 2>/dev/null | cut -d' ' -f20)" = "$DS" ] || { echo 0; return; }
    if tr '\0' ' ' < "/proc/$DP/cmdline" 2>/dev/null | grep -q "/data/adb/rogbattery/fc/service.sh"; then echo 1; else echo 0; fi
}
# ---- FCC adaptive path (Patch17): one proven backend only; never write USB ICL ----
QCOM=/sys/class/qcom-battery
QCOM_CUR="$QCOM/restrict_cur"
QCOM_EN="$QCOM/restrict_chg"
qcom_ready() {
    [ -e "$QCOM_CUR" ] && [ -e "$QCOM_EN" ] || return 1
    V=$(rd "$QCOM_CUR"); E=$(rd "$QCOM_EN")
    case "$V:$E" in ''|:*|*:|*[!0-9:]*) return 1 ;; esac
    return 0
}
qcom_release() {
    # Disable QCOM vote first, then restore the FCC value.
    own_release "$J_QCOM_EN" || return 1
    own_release "$J_QCOM_CUR" || return 1
    rm -f "$CAP_ACTIVE"
    return 0
}
cap_release() {
    qcom_release || return 1
    own_release "$J_CAP" || return 1
    rm -f "$CAP_ACTIVE"
    return 0
}
# ---- FastCharging (automatic unthrottle algorithm) ----
# ON  = automatic "unthrottle" algorithm, no manual current preset:
#         QCOM path   : restrict_chg -> 0 (release ROM restriction vote), restrict_cur -> ceiling
#         FCC fallback: exactly ONE of battery/main constant_charge_current_max raised to the ceiling
#         flags       : restricted_charging -> 0, step_charging_enabled -> 1 (journaled, owner-tracked)
#       The ceiling is the highest constant_charge_current_max the ROM itself exposes (battery/main,
#       pre-AIO value for owned nodes), bounded by MAX_MA. Nothing is ever lowered.
# Never written: constant_charge_current, AICL / usb current_max / input_current_*, charging_enabled,
# battery_charging_enabled, input_suspend (Charge Limit owns those), cooling devices, JEITA, thermal zones.
# If ROM/kernel changes an AIO-owned node afterwards, AIO yields (releases ownership, does not overwrite)
# until the charger is replugged or the user toggles ON again.
J_FLAGS="$CONF_DIR/fc_flags.journal"
ULT_YIELD="$CONF_DIR/ult.yield"
ULT_STATE_F="$CONF_DIR/ult.state"
ult_on() { [ "$(get_conf cur_on 0)" = "1" ]; }
ult_set() { # $1 state, $2 backend, $3 note
    ULT_ST=$1; ULT_BACK=${2:-none}
    echo "$1|${2:-none}|${3:-}" > "$ULT_STATE_F" 2>/dev/null
}
ult_ceiling() { # prints ceiling in uA; fails when no valid ROM-exposed value exists
    C=0
    for N in "$CAP_NODE" "$CAP_NODE_MAIN"; do
        [ -e "$N" ] || continue
        V=$(rd "$N")
        ENT=$(own_ent "$J_CAP" "$N")
        if [ -n "$ENT" ]; then
            O=$(orig_get "$N"); [ -n "$O" ] || O=$(field_get "$ENT" 1)
            case "$O" in ''|*[!0-9]*) ;; *) V=$O ;; esac
        fi
        case "$V" in ''|*[!0-9]*) continue ;; esac
        [ "$V" -gt "$C" ] && C=$V
    done
    CAPU=$((MAX_MA * 1000)); [ "$C" -gt "$CAPU" ] && C=$CAPU
    [ "$C" -ge $((MIN_MA * 1000)) ] || return 1
    echo "$C"
}
ult_node_yield() { # $1 journal, $2 node: owned node changed by ROM/kernel -> release ownership, never overwrite
    ENT=$(own_ent "$1" "$2"); [ -n "$ENT" ] || return 1
    VT=$(field_get "$ENT" 2); [ "$VT" = "-" ] && return 1
    [ "$(rd "$2")" = "$VT" ] && return 1
    own_del "$1" "$2"
    date +%s > "$ULT_YIELD"
    write_log "FastCharging yield: $2 changed by ROM/kernel (now $(rd "$2"), AIO wrote $VT); ownership released, value not overwritten"
    return 0
}
ult_yield_scan() {
    YS=1
    ult_node_yield "$J_QCOM_EN" "$QCOM_EN" && YS=0
    ult_node_yield "$J_QCOM_CUR" "$QCOM_CUR" && YS=0
    ult_node_yield "$J_CAP" "$CAP_NODE" && YS=0
    ult_node_yield "$J_CAP" "$CAP_NODE_MAIN" && YS=0
    for P in battery usb main; do
        for F in restricted_charging step_charging_enabled; do
            ult_node_yield "$J_FLAGS" "$PSD/$P/$F" && YS=0
        done
    done
    return $YS
}
ult_flags() { # journaled safety flags; a value that already matches is never claimed as owned
    FL_FAIL=0
    for P in battery usb main; do
        for F in restricted_charging step_charging_enabled; do
            N=$PSD/$P/$F; [ -e "$N" ] || continue
            if [ "$F" = "restricted_charging" ]; then V=0; else V=1; fi
            [ "$(rd "$N")" = "$V" ] && continue
            own_take "$J_FLAGS" "$N" "$V" any || FL_FAIL=1
        done
    done
}
ult_nodes_state() { # rebuild the verified-node list from the live journals
    : > "$NODES_STATE.tmp"
    for J in "$J_QCOM_EN" "$J_QCOM_CUR" "$J_CAP" "$J_FLAGS"; do
        [ -s "$J" ] || continue
        while IFS='|' read -r N V0 VT; do
            [ -n "$N" ] || continue
            if [ "$VT" != "-" ] && [ "$(rd "$N")" = "$VT" ]; then echo "$N|OK|$VT|$(rd "$N")" >> "$NODES_STATE.tmp"
            else echo "$N|FAIL|$VT|$(rd "$N")" >> "$NODES_STATE.tmp"; fi
        done < "$J"
    done
    mv "$NODES_STATE.tmp" "$NODES_STATE" 2>/dev/null
}
ult_apply() {
    [ -f "$CAP_DENIED" ] && [ "${CAP_RETRY:-0}" != "1" ] && return 1
    ULT_ST=""; ULT_BACK=none
    if [ -f "$ULT_YIELD" ]; then ult_set YIELDED none rom_changed_node; return 0; fi
    if ult_yield_scan; then ult_set YIELDED none rom_changed_node; ult_nodes_state; return 0; fi
    CEIL=$(ult_ceiling) || CEIL=""
    BACK=none; Q_FAIL=0; C_FAIL=0
    if qcom_ready; then
        [ ! -s "$J_CAP" ] || own_release "$J_CAP" || return 1     # never stack two FCC controls
        Q_OK=1
        if [ "$(rd "$QCOM_EN")" != "0" ]; then own_take "$J_QCOM_EN" "$QCOM_EN" 0 any || Q_OK=0; fi
        if [ "$Q_OK" = "1" ] && [ -n "$CEIL" ] && [ "$(rd "$QCOM_CUR")" -lt "$CEIL" ]; then
            own_take "$J_QCOM_CUR" "$QCOM_CUR" "$CEIL" any || Q_OK=0
        fi
        if [ "$Q_OK" = "1" ]; then
            BACK=qcom
        else
            Q_FAIL=1
            # roll back the partial QCOM vote before trying the single fallback node
            qcom_release >/dev/null 2>&1 || { write_log "QCOM rollback failed; fallback cancelled so two FCC backends are never active"; return 1; }
            write_log "QCOM FCC unavailable/denied; trying one battery/main FCC node"
        fi
    fi
    if [ "$BACK" = "none" ]; then
        qcom_release || return 1
        for NX in "$CAP_NODE" "$CAP_NODE_MAIN"; do                 # already-owned node stays the backend
            [ -e "$NX" ] || continue
            ENT=$(own_ent "$J_CAP" "$NX"); VT=$(field_get "$ENT" 2)
            if [ -n "$ENT" ] && [ "$VT" != "-" ] && [ "$(rd "$NX")" = "$VT" ]; then BACK=$NX; break; fi
        done
        if [ "$BACK" = "none" ] && [ -n "$CEIL" ]; then
            for NX in "$CAP_NODE" "$CAP_NODE_MAIN"; do
                [ -e "$NX" ] || continue
                V=$(rd "$NX"); case "$V" in ''|*[!0-9]*) continue ;; esac
                [ "$V" -lt "$CEIL" ] || continue
                if own_take "$J_CAP" "$NX" "$CEIL" any; then BACK=$NX; break; else C_FAIL=1; fi
            done
        fi
    fi
    ult_flags
    OWN=0
    for J in "$J_QCOM_EN" "$J_QCOM_CUR" "$J_CAP" "$J_FLAGS"; do [ -s "$J" ] && OWN=1; done
    if [ "$OWN" = "1" ] && [ "$BACK" != "none" ]; then echo "$BACK" > "$CAP_ACTIVE"; else rm -f "$CAP_ACTIVE"; fi
    ult_nodes_state
    # Only nodes that read back as a plain number count as validated; anything else is never forced.
    HAVE=0
    qcom_ready && HAVE=1
    for NX in "$CAP_NODE" "$CAP_NODE_MAIN"; do
        case "$(rd "$NX")" in ''|*[!0-9]*) ;; *) HAVE=1 ;; esac
    done
    for P in battery usb main; do
        for F in restricted_charging step_charging_enabled; do
            case "$(rd "$PSD/$P/$F")" in ''|*[!0-9]*) ;; *) HAVE=1 ;; esac
        done
    done
    if [ "$HAVE" = "0" ]; then ult_set UNSUPPORTED none no_supported_nodes; return 1; fi
    if [ "$OWN" = "1" ]; then
        N_=""; { [ "$Q_FAIL" = "1" ] || [ "$C_FAIL" = "1" ] || [ "$FL_FAIL" = "1" ]; } && N_=partial
        ult_set APPLIED "$BACK" "$N_"; rm -f "$CAP_DENIED" "$CONF_DIR/cap_pre"; return 0
    fi
    if [ "$Q_FAIL" = "1" ] || [ "$C_FAIL" = "1" ] || [ "$FL_FAIL" = "1" ]; then
        ult_set FAILED none write_denied; echo "$(date +%s)" > "$CAP_DENIED"
        write_log "FastCharging NOT APPLIED: nodes present but no write passed read-back"; return 1
    fi
    ult_set PREEXISTING none rom_already_unrestricted; rm -f "$CAP_DENIED"; echo 1 > "$CONF_DIR/cap_pre"; return 0
}
thermal_verify() { # live proof that every AIO-owned FastCharging node still holds the written value
    ACT=$(cat "$CAP_ACTIVE" 2>/dev/null); [ -n "$ACT" ] || return 1
    for J in "$J_QCOM_EN" "$J_QCOM_CUR" "$J_CAP" "$J_FLAGS"; do
        [ -s "$J" ] || continue
        while IFS='|' read -r N V0 VT; do
            [ -n "$N" ] || continue
            [ "$VT" != "-" ] && [ "$(rd "$N")" = "$VT" ] || return 1
        done < "$J"
    done
    return 0
}
apply_limit() { ult_apply; }

# ---- default bawaan kernel/ROM: snapshot saat boot, pulihkan saat Reset ----
STOCK="$CONF_DIR/stock"
FORCED="$CONF_DIR/forced"
LIM_NODES="current_max constant_charge_current constant_charge_current_max input_current_limit input_current_max hw_current_max pd_current_max ctm_current_max sdp_current_max restricted_current main_current_max usb_current_max fc_current_limit fast_charge_current_limit vbus_current_max screen_on_current_limit"
# One-time recovery of the previous Fast Charging profile (journal "ultimate.journal", config key
# ultimate_fast_on). Only nodes that still hold the value written by AIO are restored, to the exact recorded
# original; the persisted ON intent is carried over to cur_on so the user's choice survives the upgrade.
legacy_fc_recover() {
    if [ -s "$J_LEGACY_FC" ]; then
        own_release "$J_LEGACY_FC" || { write_log "Previous Fast Charging profile restore incomplete; journal retained"; return 1; }
        write_log "Previous Fast Charging profile restored from its ownership journal"
    fi
    rm -f "$J_LEGACY_FC" "$CONF_DIR/ultimate.state" 2>/dev/null
    return 0
}
# Pulihkan HANYA node plafon yang dimiliki ROG (dari journal), ke nilai awal persisnya.
# Snapshot boot (STOCK) tidak lagi dipakai untuk menulis ulang node.
restore_stock() {
    cap_release
    R=$?
    own_release "$J_FLAGS" || R=1
    if [ ! -s "$J_CAP" ] && [ ! -s "$J_QCOM_CUR" ] && [ ! -s "$J_QCOM_EN" ] && [ ! -s "$J_FLAGS" ]; then
        rm -f "$FORCED" "$CAP_ACTIVE" "$RESTORE_FAIL" "$ULT_YIELD" "$ULT_STATE_F" "$CONF_DIR/cap_pre"
    fi
    return $R
}
# FastCharging has no manual target: effective_limit prints the automatic ceiling in mA while ON, 0 while OFF.
effective_limit() {
    ult_on || { echo 0; return; }
    C=$(ult_ceiling) || { echo 0; return; }
    echo $((C / 1000))
}
apply_cfg() {
    if ult_on; then
        ult_apply
    else
        restore_stock >/dev/null 2>&1
    fi
}


SESSION="$CONF_DIR/session"

norm_ma() {
    R=$(rd /sys/class/power_supply/battery/current_now); R=${R#-}; [ -z "$R" ] && R=0
    [ "$R" -gt 20000 ] 2>/dev/null && R=$((R / 1000))
    echo "$R"
}
norm_mv() {
    R=$(rd /sys/class/power_supply/battery/voltage_now); [ -z "$R" ] && R=0
    [ "$R" -gt 100000 ] 2>/dev/null && R=$((R / 1000))
    echo "$R"
}
# Track current/power min-max for the current plugged or unplugged period.
# This telemetry is independent of charge-session history, so it remains useful on battery too.
RANGE="$CONF_DIR/power_range"
range_tick() {
    _st=$(rd /sys/class/power_supply/battery/status)
    _present=$(rd /sys/class/power_supply/usb/present)
    _online=$(rd /sys/class/power_supply/usb/online)
    _mode=battery
    if [ "$_st" = "Charging" ] || [ "$_st" = "Full" ] || [ "$_st" = "Held" ] || [ "$_present" = "1" ] || [ "$_online" = "1" ]; then _mode=charger; fi

    # Skip unavailable/invalid sensor samples instead of recording them as 0 mA/W.
    _rawma=$(rd /sys/class/power_supply/battery/current_now)
    _rawmv=$(rd /sys/class/power_supply/battery/voltage_now)
    case "$_rawma:$_rawmv" in ''|:*|*:|*[!0-9:-]*) return ;; esac
    _ma=${_rawma#-}; _mv=$_rawmv
    [ "$_ma" -gt 20000 ] 2>/dev/null && _ma=$((_ma / 1000))
    [ "$_mv" -gt 100000 ] 2>/dev/null && _mv=$((_mv / 1000))
    case "$_ma:$_mv" in ''|:*|*:|*[!0-9:]*) return ;; esac
    [ "$_ma" -gt 20000 ] && return
    [ "$_mv" -lt 2500 ] && return
    [ "$_mv" -gt 6000 ] && return
    _mw=$((_ma * _mv / 1000))
    [ "$_mw" -gt 35000 ] && return

    _oldmode=; _minma=0; _maxma=0; _minmw=0; _maxmw=0; _valid=0
    if [ -f "$RANGE" ]; then
        read -r _oldmode _minma _maxma _minmw _maxmw < "$RANGE"
        case "$_minma:$_maxma:$_minmw:$_maxmw" in
            ''|:*|*:|*[!0-9:]*) _valid=0 ;;
            *) _valid=1 ;;
        esac
    fi
    if [ "$_oldmode" != "$_mode" ] || [ "$_valid" != "1" ]; then
        _minma=$_ma; _maxma=$_ma; _minmw=$_mw; _maxmw=$_mw
    else
        [ "$_ma" -lt "$_minma" ] && _minma=$_ma
        [ "$_ma" -gt "$_maxma" ] && _maxma=$_ma
        [ "$_mw" -lt "$_minmw" ] && _minmw=$_mw
        [ "$_mw" -gt "$_maxmw" ] && _maxmw=$_mw
    fi
    _tmp="$RANGE.tmp.$$"
    if echo "$_mode $_minma $_maxma $_minmw $_maxmw" > "$_tmp" 2>/dev/null && mv -f "$_tmp" "$RANGE" 2>/dev/null; then
        :
    else
        rm -f "$_tmp"
    fi
}
range_fields() {
    _mode=battery; _minma=0; _maxma=0; _minmw=0; _maxmw=0
    [ -f "$RANGE" ] && read -r _mode _minma _maxma _minmw _maxmw < "$RANGE"
    case "$_mode" in charger|battery) ;; *) _mode=battery; _minma=0; _maxma=0; _minmw=0; _maxmw=0 ;; esac
    echo "$_mode|${_minma:-0}|${_maxma:-0}|${_minmw:-0}|${_maxmw:-0}"
}
# kapasitas penuh (mAh): bms/battery charge_full, fallback charge_full_design, fallback 5160
# Capacity override: config "capacity=<mAh>" (default 6000 = Deji BN61 battery). "capacity=auto" -> baca dari kernel.
DEF_CAP=6000
full_mah() {
    # FIX15: hanya 5160 / 5220 / 6000 (pilihan UI) atau otomatis (baca kernel). Nilai lain diabaikan.
    V=$(get_conf capacity "")
    case "$V" in
        5160|5220|6000) echo "$V"; return ;;
    esac
    for f in /sys/class/power_supply/bms/charge_full /sys/class/power_supply/battery/charge_full /sys/class/power_supply/bms/charge_full_design /sys/class/power_supply/battery/charge_full_design; do
        R=$(rd $f)
        if [ -n "$R" ] && [ "$R" -gt 0 ] 2>/dev/null; then
            [ "$R" -gt 100000 ] && R=$((R / 1000))
            echo "$R"; return
        fi
    done
    echo $DEF_CAP
}

# Beberapa ROM melaporkan baterai tanpa kabel sebagai "Not charging" sesaat,
# bukan "Discharging". Perlakukan itu sebagai discharge hanya bila daya eksternal
# benar-benar tidak terdeteksi; jangan mulai sesi saat status masih Unknown.

valid_ma() {
    case "$1" in
        ""|*[!0-9]*) return 1 ;;
    esac
    [ "$1" -ge "$MIN_MA" ] && [ "$1" -le "$MAX_MA" ]
}

# ---------- Charge Limit (ROG thermal automation removed) ----------
PSD=/sys/class/power_supply
HOLD="$CONF_DIR/hold"
THS="$CONF_DIR/thermal_state"
THR="$CONF_DIR/thermal_result"   # ok | denied | fail: hasil verifikasi penerapan Thermal terakhir
usb_plugged() {
    [ "$(rd "$PSD/usb/present")" = "1" ] || [ "$(rd "$PSD/usb/online")" = "1" ] ||
    [ "$(rd "$PSD/dc/present")" = "1" ] || [ "$(rd "$PSD/dc/online")" = "1" ]
}
plugged() {
    usb_plugged || [ "$ST_RAW" = "Charging" ] || [ "$ST" = "Charging" ]
}
# Hentikan pengisian: utama lewat battery_charging_enabled, cadangan input_suspend
# ---- Charge Limit: beberapa metode bertingkat, diverifikasi lewat arus charging ----
HMETHODS="ce is"   # battery_charging_enabled first; input_suspend only as a verified fallback (Charge Limit ownership).
cur_sign() { R=$(rd $PSD/battery/current_now); case "$R" in -*) echo neg ;; *) echo pos ;; esac; }
chg_active() { # true bila baterai masih menerima arus (besar & arah sama seperti saat mengisi)
    M=$(norm_ma); [ "${M:-0}" -ge 250 ] && [ "$(cur_sign)" = "$PRESIGN" ]
}
# Hold: hanya node yang benar-benar diambil alih ROG yang ditulis dan dicatat ke journal.
# Metode HOLD: battery_charging_enabled, lalu input_suspend sebagai cadangan terverifikasi (hanya Charge Limit).
# ---- Koordinator charging: SATU-SATUNYA pengelola HOLD ----
# Alasan HOLD disimpan sebagai penanda terpisah. HOLD ada selama minimal satu alasan aktif.
#   limit = Charge Limit (mulai di batas berhenti, lepas di batas lanjut)
# Kernel JEITA/thermal policy remains active and is never written by this backend.
# Fitur lain tidak boleh menulis battery_charging_enabled secara langsung.
REASONS="$CONF_DIR/reasons"
mkdir -p "$REASONS" 2>/dev/null
ST_RAW=""; LV=0
reason_set() { mkdir -p "$REASONS" 2>/dev/null; touch "$REASONS/$1" 2>/dev/null; }
reason_clear() { rm -f "$REASONS/$1"; }
reason_has() { [ -f "$REASONS/$1" ]; }
reasons_list() { R=""; reason_has limit && R=limit; echo "$R"; }
reasons_any() { [ -n "$(reasons_list)" ]; }

# Hold failed: kembalikan node yang kita ambil, tunggu cooldown sebelum mencoba lagi.
hold_abort() {
    echo "$(date +%s)" > "$CONF_DIR/holdfail"
    if own_release "$J_HOLD"; then rm -f "$HOLD"; fi
    write_log "Koordinator: HOLD failed, node dipulihkan (${LV}%)"
}
# Lepas HOLD: pulihkan hanya node milik ROG. Penanda HOLD dihapus hanya bila restore berhasil.
hold_release() { # $1 = alasan (untuk log)
    if own_release "$J_HOLD"; then
        rm -f "$HOLD"; write_log "Koordinator: HOLD dilepas ($1)"
    else
        write_log "Koordinator: restore failed, backup dipertahankan (lihat restore_fail)"
    fi
}
release_charge() { hold_release "perintah pengguna / reset"; }

# Verifikasi bahwa arus charging benar-benar berhenti: dua sampel arus rendah berturut-turut dalam 8 detik.
# Satu sampel sesaat tidak cukup. Mengatur CE_LOW dan CE_LAST (detik terakhir).
hold_verify() {
    CE_LOW=0; CE_LAST=0; CE_I=1
    while [ "$CE_I" -le 8 ]; do
        sleep 1
        if ! chg_active; then CE_LOW=$((CE_LOW + 1)); else CE_LOW=0; fi
        CE_LAST=$CE_I
        [ "$CE_LOW" -ge 2 ] && break
        CE_I=$((CE_I + 1))
    done
    [ "$CE_LOW" -ge 2 ]
}
# Pasang HOLD (Charge Limit saja, kepemilikan sendiri di J_HOLD). Metode bertingkat, masing-masing diverifikasi lewat arus:
#   1) ce: battery_charging_enabled=0
#   2) is: input_suspend=1 (hanya bila ce tidak menghentikan arus; Fast Charging tidak pernah menulis node ini)
# Bila tidak ada metode yang menghentikan arus, semua node milik ROG dipulihkan dan HOLD dibatalkan.
hold_engage() {
    HF=$(cat "$CONF_DIR/holdfail" 2>/dev/null); HF=${HF:-0}
    [ $(( $(date +%s) - HF )) -ge 90 ] || return 1
    PRESIGN=$(cat "$CONF_DIR/presign" 2>/dev/null); [ -n "$PRESIGN" ] || PRESIGN=$(cur_sign)
    CE_W=0; IS_W=0
    if own_take "$J_HOLD" "$PSD/battery/battery_charging_enabled" 0 lower; then
        CE_W=1
        if hold_verify; then
            echo "ce" > "$HOLD"; rm -f "$CONF_DIR/holdfail" "$CONF_DIR/hold_denied"
            write_log "Koordinator: HOLD aktif metode ce (verified: ${CE_LAST}s, 2 low-current samples; alasan: $(reasons_list), ${LV}%)"
            return 0
        fi
        write_log "Koordinator: metode ce belum menghentikan arus dalam 8s (${CE_LAST}s); mencoba input_suspend"
    fi
    if own_take "$J_HOLD" "$PSD/battery/input_suspend" 1 any; then
        IS_W=1
        if hold_verify; then
            echo "is" > "$HOLD"; rm -f "$CONF_DIR/holdfail" "$CONF_DIR/hold_denied"
            write_log "Koordinator: HOLD aktif metode is (verified: ${CE_LAST}s, 2 low-current samples; alasan: $(reasons_list), ${LV}%)"
            return 0
        fi
        write_log "Koordinator: metode is belum menghentikan arus dalam 8s (${CE_LAST}s); HOLD tidak diverifikasi"
    fi
    if [ "$CE_W" = "0" ] && [ "$IS_W" = "0" ]; then echo "$(date +%s)" > "$CONF_DIR/hold_denied"; fi
    hold_abort; return 1
}
# Sinkronkan HOLD dengan alasan. Satu-satunya tempat yang memutuskan tulis/lepas HOLD.
hold_sync() {
    _has_hold=0
    { [ -f "$HOLD" ] || [ -s "$J_HOLD" ]; } && _has_hold=1
    if ! reasons_any; then
        rm -f "$CONF_DIR/unplug_ticks"
        if [ "$_has_hold" = "1" ]; then hold_release "tidak ada alasan aktif"; fi
        return
    fi

    # Explicit external-power signals always prove a connected charger.
    if usb_plugged || [ "$ST_RAW" = "Charging" ]; then
        rm -f "$CONF_DIR/unplug_ticks"
    elif [ "$_has_hold" = "1" ] && { [ "$ST_RAW" = "Discharging" ] || { [ "$ST_RAW" = "Not charging" ] && [ "$(norm_ma)" -ge 250 ] && [ "$(cur_sign)" = "pos" ]; }; }; then
        # Confirmed Discharging (or positive discharge current) plus absent USB/DC signals counts as unplug.
        _u=$(cat "$CONF_DIR/unplug_ticks" 2>/dev/null); case "$_u" in ''|*[!0-9]*) _u=0 ;; esac
        _u=$((_u + 1)); echo "$_u" > "$CONF_DIR/unplug_ticks"
        if [ "$_u" -ge 3 ]; then
            reason_clear limit
            hold_release "charger unplugged (3 confirmed ticks)"
            rm -f "$CONF_DIR/unplug_ticks"
            return
        fi
        return
    elif [ "$_has_hold" = "1" ]; then
        # Not charging/unknown while a HOLD is owned is ambiguous, not proof of unplug.
        rm -f "$CONF_DIR/unplug_ticks"
        return
    else
        rm -f "$CONF_DIR/unplug_ticks"
    fi

    if [ -f "$HOLD" ]; then
        case "$(cat "$HOLD" 2>/dev/null)" in
            is) : ;; # Legacy owned input_suspend HOLD: preserve; do not retake/rewrite it.
            *) own_take "$J_HOLD" "$PSD/battery/battery_charging_enabled" 0 lower >/dev/null 2>&1 ;;
        esac
        return
    fi
    if [ "$ST_RAW" = "Charging" ]; then hold_engage; fi
}

# Level untuk melanjutkan pengisian (50-99, selalu di bawah level berhenti).
resume_lvl() {
    _S=$(get_conf_int limit_stop 80 51 100); _R=$(get_conf limit_resume "")
    case "$_R" in ''|*[!0-9]*) _R=$((_S - $(get_conf_int limit_gap 10 1 50))) ;; esac
    [ "$_R" -ge "$_S" ] && _R=$((_S - 1))
    [ "$_R" -lt 50 ] && _R=50
    echo "$_R"
}
# Alasan limit dari level baterai (histeresis: mulai di stop, lepas di resume)
limit_eval() {
    if [ "$(get_conf limit_on 0)" != "1" ]; then reason_clear limit; return; fi
    LSTOP=$(get_conf_int limit_stop 80 51 100); LRES=$(resume_lvl)
    if reason_has limit; then
        if [ "$LV" -le "$LRES" ]; then reason_clear limit; write_log "Charge limit: lanjut pada ${LV}%"; fi
    elif [ "$ST_RAW" = "Charging" ] && [ "$LV" -ge "$LSTOP" ]; then
        reason_set limit; write_log "Charge limit: mencapai ${LSTOP}%, charging is held"
    fi
}

# ROG thermal automation intentionally removed. Hardware/kernel thermal and JEITA policy stay with the kernel.
# Satu putaran koordinator: hitung alasan Charge Limit, lalu sinkronkan HOLD. Independen dari FastCharging.
coord_tick() {
    ST_RAW=$(rd $PSD/battery/status)
    LV=$(rd $PSD/battery/capacity); LV=${LV:-0}
    if [ "$ST_RAW" = "Charging" ] && [ "$(norm_ma)" -ge 500 ]; then cur_sign > "$CONF_DIR/presign"; fi
    limit_eval
    hold_sync
    plugged || rm -f "$ULT_YIELD"      # replug gives AIO one fresh attempt after a ROM override
}
cl_fields() {
    H=0; [ -f "$HOLD" ] && H=1
    CY=$(rd $PSD/battery/cycle_count); CY=${CY:-0}
    echo "$(get_conf limit_on 0)|$(get_conf limit_stop 80)|$(get_conf_int limit_gap 10 1 50)|$H|0|0|0|0|$CY|$(resume_lvl)"
}



case "$ACTION" in tick|applied|status|export|"") ;; *) write_log "CMD $ACTION ${ARG:-}" ;; esac
if [ -f "$CONF_DIR/uninstall.pending" ]; then
    case "$ACTION" in
        shutdown_restore|cleanup_runtime|status|export) : ;;
        *) echo "ERR|FC uninstall/recovery is pending; writes are blocked"; exit 75 ;;
    esac
fi
case "$ACTION" in
    "export")
        EXD="${FC_EXPORT_DIR:-/sdcard/Download}"; mkdir -p "$EXD" 2>/dev/null
        OUT="$EXD/rog-fc-export-$(date +%Y%m%d-%H%M%S).txt"
        {
            echo "== ROG FC EXPORT $(date)"
            echo "== APPLIED"; sh "$0" applied
            echo "== CONFIG"; cat "$CONF" 2>/dev/null
            echo "== JOURNAL cap"; cat "$J_CAP" 2>/dev/null
            echo "== JOURNAL qcom_cur"; cat "$J_QCOM_CUR" 2>/dev/null
            echo "== JOURNAL qcom_enable"; cat "$J_QCOM_EN" 2>/dev/null
            echo "== JOURNAL hold"; cat "$J_HOLD" 2>/dev/null
            echo "== JOURNAL fc flags"; cat "$J_FLAGS" 2>/dev/null
            echo "== ULT STATE"; cat "$ULT_STATE_F" 2>/dev/null
            echo "== JOURNAL smooth values"; cat "$J_SMOOTH" 2>/dev/null
            echo "== JOURNAL smooth permissions"; cat "$J_SMOOTH_PERM" 2>/dev/null
            echo "== JOURNAL mode"; cat "$MODE_J" 2>/dev/null
            echo "== NODES"; cat "$NODES_STATE" 2>/dev/null
            echo "== SYSFS"
            for n in $PSD/battery/current_now $PSD/battery/voltage_now $PSD/battery/temp $PSD/battery/status $PSD/battery/capacity $PSD/battery/constant_charge_current_max $PSD/battery/battery_charging_enabled $PSD/battery/input_suspend $PSD/battery/charge_control_limit $PSD/battery/charge_control_limit_max $PSD/battery/sw_jeita_enabled $PSD/battery/dc_thermal_levels $PSD/battery/charger_temp_max $PSD/battery/step_charging_enabled $PSD/battery/input_current_limited $PSD/usb/present $PSD/usb/online $PSD/usb/type $PSD/usb/current_max $PSD/usb/hw_current_max $PSD/usb/pd_current_max $PSD/main/current_max $PSD/main/constant_charge_current_max $PSD/dc/present $PSD/dc/input_suspend $QCOM/restrict_cur $QCOM/restrict_chg $QCOM/parallel_pct $QCOM/fcc_stepping_in_progress; do
                [ -e "$n" ] && echo "$n=$(rd "$n")"
            done
            echo "== LOG (800 baris terakhir)"; tail -n 800 "$LOGFILE" 2>/dev/null
            echo "== LOGCAT APLIKASI & FC (filter)"; logcat -d -v threadtime 2>/dev/null | grep -Ei "rogbattery|kynos88|fastcharg|backend\.sh|charg|battery" | tail -n 2000
            echo "== LOGCAT (1500 baris terakhir, semua tag)"; logcat -d -v threadtime 2>/dev/null | tail -n 1500
            echo "== DMESG (300 baris terakhir)"; dmesg 2>/dev/null | tail -n 300
        } > "$OUT" 2>&1
        if [ -s "$OUT" ]; then echo "OK|$OUT"; else echo "ERR|export failed"; fi
        ;;
    "wmset")
        case "$ARG" in
            on)  set_conf watermark 1; echo "OK|watermark on" ;;
            off) set_conf watermark 0; echo "OK|watermark off" ;;
            *)   echo "ERR|pakai: on atau off" ;;
        esac
        ;;
    "wmflag")
        get_conf watermark 0
        ;;
    "watermark")
        # Penanda author harus tetap ada di file utama. Kalau hilang, dicatat di log.
        MD="/data/adb/rogbattery/fc"
        MISS=""
        for f in backend.sh service.sh; do
            grep -q "$FC_AUTHOR" "$MD/$f" 2>/dev/null || MISS="$MISS $f"
        done
        if [ -z "$MISS" ]; then
            echo "OK|$FC_AUTHOR|$FC_BUILD"
        else
            echo "MISSING|${MISS# }"
            write_log "Penanda author hilang di:$MISS"
        fi
        ;;
    "integrity")
        # Bandingkan file modul dengan integrity.sha256 (dibuat saat rilis). Hanya mendeteksi perubahan, bukan pembuat palsu.
        MD="/data/adb/rogbattery/fc"
        if ! command -v sha256sum >/dev/null 2>&1; then
            echo "NA|sha256sum is unavailable"
        elif [ ! -f "$MD/integrity.sha256" ]; then
            echo "NA|manifest not found"
        else
            BAD=$(cd "$MD" && sha256sum -c integrity.sha256 2>/dev/null | grep -v ': OK$' | cut -d: -f1 | paste -sd ',' - )
            if [ -z "$BAD" ]; then
                echo "OK"
            else
                echo "CHANGED|$BAD"
                write_log "Integrity warning: module file changed: $BAD"
            fi
        fi
        ;;
    "status")
        B=/sys/class/power_supply/battery
        U=/sys/class/power_supply/usb

        CAP=$(rd $B/capacity)
        ST=$(rd $B/status)
        [ -f "$HOLD" ] && ST="Held"

        RAW=$(rd $B/current_now); RAW=${RAW#-}; [ -z "$RAW" ] && RAW=0
        [ "$RAW" -gt 20000 ] 2>/dev/null && RAW=$((RAW / 1000))
        MA=$RAW

        RAW=$(rd $B/voltage_now); [ -z "$RAW" ] && RAW=0
        [ "$RAW" -gt 100000 ] 2>/dev/null && RAW=$((RAW / 1000))
        MV=$RAW

        RAW=$(rd $B/temp); [ -z "$RAW" ] && RAW=0
        TEMP="$((RAW / 10)).$((RAW % 10))"

        TYPE=$(rd $U/real_type)
        [ -z "$TYPE" ] && TYPE=$(rd $U/type)
        [ -z "$TYPE" ] && TYPE=$(rd $B/charge_type)
        [ -z "$TYPE" ] && TYPE="-"

        LIMIT=$(get_conf limit $DEF_MA)
        AUTO=0

        DAEMON=$(daemon_alive)

        ROOT=0
        [ "$(id -u 2>/dev/null)" = "0" ] && ROOT=1

        FULL=$(full_mah)
        S_ACTIVE=0; S_START=0; S_SLVL=0; S_END=0; S_ELVL=0; S_N=0; S_SUM=0; S_MAX=0; S_HELD=0
        [ -f "$SESSION" ] && read -r S_ACTIVE S_START S_SLVL S_END S_ELVL S_N S_SUM S_MAX S_SUMMW S_HELD < "$SESSION"
        case "$S_HELD" in ''|*[!0-9]*) S_HELD=0 ;; esac
        S_AVG=0; S_AVGMW=0
        [ "${S_N:-0}" -gt 0 ] 2>/dev/null && S_AVG=$((S_SUM / S_N))
        [ "${S_N:-0}" -gt 0 ] 2>/dev/null && S_AVGMW=$((${S_SUMMW:-0} / S_N))
        NOW=$(date +%s)

        echo "${CAP:-0}|${ST:-Unknown}|$MA|$MV|$TEMP|$TYPE|$LIMIT|$AUTO|$DAEMON|$ROOT|$FULL|${S_ACTIVE:-0}|${S_START:-0}|${S_SLVL:-0}|${S_END:-0}|${S_ELVL:-0}|$S_AVG|${S_MAX:-0}|$NOW|$(cl_fields)|$(range_fields)|$S_AVGMW|${S_HELD:-0}"
        ;;

    "charge")  # ARG = on | off   (legacy "on:<mA>" / "<mA>" is accepted as ON; the number is ignored)
        case "$ARG" in
            "off"|"0"|"def"|"")
                # FastCharging is independent from Charge Limit: only AIO-owned FCC/flag nodes are released.
                set_conf cur_on 0
                rm -f "$CAP_DENIED"
                if ! restore_stock; then
                    write_log "FastCharging OFF: restore incomplete; journal retained"
                    echo "ERR|Node restoration is incomplete; the ownership journal was retained. Check the log."
                    exit 1
                fi
                write_log "FastCharging OFF: ROM/kernel controls charging current"
                echo "OK|FastCharging OFF (ROM/kernel controls charging current)"
                exit 0 ;;
            on|on:*|[0-9]*) ;;
            *) echo "ERR|Invalid FastCharging argument (use on or off)"; exit 0 ;;
        esac
        set_conf cur_on 1
        CAP_RETRY=1
        rm -f "$CAP_DENIED" "$CONF_DIR/cap_pre" "$ULT_YIELD"
        if ult_apply; then
            write_log "FastCharging ON: state=$ULT_ST backend=$ULT_BACK"
            echo "OK|FastCharging ON · state=$ULT_ST · backend=$ULT_BACK · values read back; actual current stays under hardware/kernel control"
            exit 0
        fi
        # Rollback: undo everything taken during this attempt and leave the feature OFF.
        set_conf cur_on 0
        if restore_stock; then
            write_log "FastCharging ON failed ($ULT_ST); rolled back"
            echo "ERR|FastCharging could not be applied (${ULT_ST:-FAILED}); changes were rolled back. USB ICL/AICL and Charge Limit nodes were not modified."
        else
            write_log "FastCharging ON failed ($ULT_ST); rollback incomplete, journal retained"
            echo "ERR|FastCharging failed and rollback is incomplete; the ownership journal was retained."
        fi
        exit 1
        ;;

    "climit")  # ARG = on:stop:resume
        #  (resume = level untuk melanjutkan pengisian, 50..stop-1)
        set -- $(echo "$ARG" | tr ':' ' ')
        CON=$1; CST=$2; CRS=$3
        case "$CON$CST$CRS" in ''|*[!0-9]*) echo "ERR|Value is invalid"; exit 0 ;; esac
        if [ "$CST" -lt 51 ] || [ "$CST" -gt 100 ] || [ "$CRS" -lt 50 ] || [ "$CRS" -gt 100 ]; then echo "ERR|Range is invalid"; exit 0; fi
        # level lanjut harus di bawah level berhenti
        [ "$CRS" -ge "$CST" ] && CRS=$((CST - 1))
        set_conf limit_on "$CON"; set_conf limit_stop "$CST"; set_conf limit_resume "$CRS"; set_conf limit_gap "$((CST - CRS))"
        if [ "$CON" = "1" ]; then
            ST=$(rd /sys/class/power_supply/battery/status); LV=$(rd /sys/class/power_supply/battery/capacity); LV=${LV:-0}
            rm -f "$CONF_DIR/hold_denied" "$CONF_DIR/holdfail"
            coord_tick
            echo "OK|Charge Limit enabled: stop at $CST%, resume at $CRS%."
        else
            reason_clear limit
            coord_tick
            echo "OK|Charge Limit disabled."
        fi
        ;;

    # Nilai yang BENAR-BENAR read back dari node (bukan nilai konfigurasi pengguna)
    "applied")
        # Live status: derived from journals + read-back, never from the saved toggle alone.
        ACTIVE_NODE=$(cat "$CAP_ACTIVE" 2>/dev/null)
        LIVE_OWN=0; LIVE_BAD=0
        for _J in "$J_QCOM_EN" "$J_QCOM_CUR" "$J_CAP" "$J_FLAGS"; do
            [ -s "$_J" ] || continue
            while IFS='|' read -r _N _V0 _VT; do
                [ -n "$_N" ] || continue
                LIVE_OWN=$((LIVE_OWN + 1))
                [ "$_VT" != "-" ] && [ "$(rd "$_N")" = "$_VT" ] || LIVE_BAD=1
            done < "$_J"
        done
        CAPNOW=0
        if [ "$ACTIVE_NODE" = "qcom" ]; then CAPNOW=$(rd "$QCOM_CUR")
        elif [ -n "$ACTIVE_NODE" ]; then CAPNOW=$(rd "$ACTIVE_NODE"); fi
        case "$CAPNOW" in ''|*[!0-9]*) CAPNOW=0 ;; esac
        OWNCAP=0; [ "$LIVE_OWN" -gt 0 ] && [ "$LIVE_BAD" = 0 ] && OWNCAP=1
        ULT_LINE=$(cat "$ULT_STATE_F" 2>/dev/null); ULT_S=$(printf '%s' "$ULT_LINE" | cut -d'|' -f1)
        OWNHOLD=0; [ -s "$J_HOLD" ] && OWNHOLD=1
        HS=0; [ -f "$HOLD" ] && HS=1
        RF=0; [ -f "$RESTORE_FAIL" ] && RF=1
        CD=0; [ -f "$CAP_DENIED" ] && CD=1
        TA=0
        HF=0; [ -f "$CONF_DIR/holdfail" ] && HF=1
        HD=0; [ -f "$CONF_DIR/hold_denied" ] && HD=1
        DM=$(daemon_alive)
        TRES=$(cat "$THR" 2>/dev/null)
        CE_NOW=$(rd $PSD/battery/battery_charging_enabled); IS_NOW=$(rd $PSD/battery/input_suspend)
        HOLD_OK=0
        case "$(cat "$HOLD" 2>/dev/null)" in ce) [ "$CE_NOW" = "0" ] && HOLD_OK=1 ;; is) [ "$IS_NOW" = "1" ] && HOLD_OK=1 ;; esac
        LS=$(get_conf limit_stop 80); LR=$(get_conf limit_resume ""); [ -z "$LR" ] && LR=$((LS - $(get_conf_int limit_gap 10 1 50)))
        CL_OK=0
        case "$LS$LR" in ''|*[!0-9]*) ;; *) [ "$LS" -ge 51 ] && [ "$LS" -le 100 ] && [ "$LR" -ge 50 ] && [ "$LR" -lt "$LS" ] && CL_OK=1 ;; esac
        if ! ult_on; then CS=DISABLED
        elif [ -f "$ULT_YIELD" ]; then CS=YIELDED
        elif [ "$LIVE_BAD" = "1" ]; then CS=YIELDED
        elif [ "$LIVE_OWN" -gt 0 ]; then CS=APPLIED
        elif [ -n "$ULT_S" ]; then CS=$ULT_S
        elif [ "$CD" = "1" ]; then CS=FAILED
        else CS=NOT_VERIFIED; fi
        if [ "$(get_conf limit_on 0)" != "1" ]; then CLS=DISABLED
        elif [ "$RF" = "1" ]; then CLS=RESTORE_FAILED
        elif [ "$DM" != "1" ]; then CLS=DAEMON_STOPPED
        elif [ "$CL_OK" != "1" ]; then CLS=INVALID
        elif ! reason_has limit; then CLS=IDLE
        elif [ "$HD" = "1" ]; then CLS=UNSUPPORTED
        elif [ "$HS" = "1" ] && [ "$HOLD_OK" = "1" ]; then CLS=ACTIVE
        elif [ "$HF" = "1" ]; then CLS=FAILED
        else CLS=APPLYING; fi
        THS_=REMOVED; TCAP=REMOVED; SS=REMOVED
        TICK=$(rd "$CONF_DIR/tick"); TICK=${TICK:-0}; TAGE=$(( $(date +%s) - TICK ))
        MAINNOW=$(rd "$CAP_NODE_MAIN" 2>/dev/null); case "${MAINNOW:-x}" in *[!0-9]*|"") MAINNOW=-1 ;; *) MAINNOW=$((MAINNOW / 1000)) ;; esac
        NOK=$(grep -c '|OK|' "$NODES_STATE" 2>/dev/null); NOK=${NOK:-0}
        NTOT=$(grep -c . "$NODES_STATE" 2>/dev/null); NTOT=${NTOT:-0}
        EFS=${ULT_S:-NO_DATA}
        CBACK=$(cat "$CAP_ACTIVE" 2>/dev/null); [ -n "$CBACK" ] || CBACK=none
        echo "cap_backend=$CBACK|nodes_ok=$NOK|nodes_total=$NTOT|effect_state=$EFS|hold_method=$(cat "$HOLD" 2>/dev/null)|hold_reasons=$(reasons_list)|thermal_cap_state=$TCAP|smart_state=$SS|smart_on=0|tick_age=$TAGE|ult_state=${ULT_S:-none}|ult_owned_nodes=$LIVE_OWN|cfg_limit=0|applied_mA=$((CAPNOW / 1000))|main_mA=$MAINNOW|cap_owned=$OWNCAP|hold=$HS|hold_owned=$OWNHOLD|restore_fail=$RF|thermal_active=$TA|cap_denied=$CD|cur_state=$CS|climit_state=$CLS|thermal_state=$THS_|daemon=$DM|capacity_state=SAVED"
        ;;

    "audit")  # hanya membaca: not found tulisan ke node. Untuk diagnosis permission, konteks SELinux, dan nilai.
        for n in battery/constant_charge_current_max main/constant_charge_current_max battery/battery_charging_enabled battery/input_suspend usb/current_max; do
            f=$PSD/$n
            echo "== $n"
            if [ -e "$f" ]; then ls -lZ "$f" 2>&1; echo "value=$(rd "$f")"; else echo "not found"; fi
        done
        for f in "$QCOM_CUR" "$QCOM_EN"; do
            echo "== $f"
            if [ -f "$f" ]; then ls -lZ "$f" 2>&1; echo "value=$(rd "$f")"; else echo "not found"; fi
        done
        echo "cap_denied=$([ -f "$CAP_DENIED" ] && echo 1 || echo 0)"
        ;;

    "capacity")
        case "$ARG" in
            auto) set_conf capacity auto; echo "OK|Capacity: automatic (kernel)" ;;
            5160|5220|6000) set_conf capacity "$ARG"; echo "OK|Capacity set to $ARG mAh" ;;
            *) echo "ERR|Invalid selection (auto, 5160, 5220, 6000)" ;;
        esac
        ;;

    # dipanggil oleh service.sh (loop) saat sedang mengisi daya
    "reapply")
        # Upgrade from the previous Fast Charging profile: restore its journal first, then carry the ON intent over.
        if [ -s "$J_LEGACY_FC" ] || [ -n "$(get_conf ultimate_fast_on "")" ]; then
            _was_on=$(get_conf ultimate_fast_on 0)
            if legacy_fc_recover; then
                set_conf ultimate_fast_on ""
                [ "$_was_on" = "1" ] && set_conf cur_on 1
                write_log "Previous Fast Charging profile migrated (was_on=$_was_on)"
            fi
        fi
        # Policy migration: legacy builds could persist cur_on=1. New policy is OFF by default.
        # Disable first, then restore only journal-owned nodes; never apply the legacy preset.
        # Keep retrying restoration on later starts if a node is temporarily unavailable.
        if [ "$(get_conf fc_policy_version 0)" != "2" ]; then
            set_conf cur_on 0
            if restore_stock; then
                set_conf fc_policy_version 2
                write_log "FC policy migrated to v2: manual Fast Charging defaults OFF; legacy preset not restored"
            else
                write_log "FC policy migration restore incomplete; Fast Charging remains OFF and ownership journal retained"
            fi
        fi
        # probe penulisan plafon sekali per boot; pemulihan memakai journal kepemilikan (tanpa snapshot)
        rm -f "$CAP_DENIED"
        # Preserve a limit reason while an owned HOLD/journal exists across daemon restart.
        # A temporary Not charging state can be caused by our own HOLD, not an unplug.
        if [ "$(get_conf limit_on 0)" != "1" ]; then reason_clear limit; fi
        rm -f "$THS" "$DENYLIST"
        # Recover legacy Smooth Thermals journals only; never reapply the old preset.
        smooth_restore >/dev/null 2>&1 || true
        FCC_RC=0
        apply_cfg || FCC_RC=$?
        # FCC failure must never prevent the independent Charge Limit coordinator
        # from running. Keep its truthful failure journal/status and continue daemon.
        coord_tick
        if [ "$FCC_RC" -ne 0 ]; then
            write_log "FCC reapply pending/unsupported; Charge Limit coordinator remains active"
            echo "WARN|FCC is not verified; Charge Limit remains active"
        else
            echo "OK|FCC reapply completed; Charge Limit coordinator is active."
        fi
        exit 0
        ;;

    # dipanggil service.sh tiap beberapa detik: catat sesi charging dan terapkan limit
    "tick")
        range_tick
        NOW=$(date +%s)
        echo "$NOW" > "$CONF_DIR/tick"
        coord_tick
        ST=$(rd /sys/class/power_supply/battery/status)
        [ -f "$HOLD" ] && ST="Held"
        A=0; T0=0; L0=0; T1=0; L1=0; N=0; SUM=0; MX=0; SUMMW=0
        [ -f "$SESSION" ] && read -r A T0 L0 T1 L1 N SUM MX SUMMW HELDS < "$SESSION"
        case "$HELDS" in ''|*[!0-9]*) HELDS=0 ;; esac
        case "$SUMMW" in ''|*[!0-9]*) SUMMW=0 ;; esac
        # Ditahan limit (Held) saat charger masih terpasang: sesi tetap berjalan, tanpa sampel daya
        if [ "$ST" = "Charging" ] || { [ "$ST" = "Held" ] && plugged; }; then
            MA=0; MV=0; MW=0
            if [ "$ST" = "Charging" ]; then MA=$(norm_ma); MV=$(norm_mv); MW=$((MA * MV / 1000)); fi
            # Sesi baru bila belum aktif, atau sesi lama tidak diperbarui > 3 menit (daemon sempat mati)
            case "$T1" in ''|*[!0-9]*) T1=0 ;; esac
            if [ "$A" != "1" ] || [ $(( NOW - T1 )) -gt 180 ]; then
                A=1; T0=$NOW; L0=$LV; N=0; SUM=0; MX=0; SUMMW=0; HELDS=0
            fi
            # buang pembacaan tidak masuk akal (glitch sensor): baterai ini tidak mungkin > 6,5A / 35W
            [ "$MX" -gt 35000 ] && MX=0
            if [ "$ST" = "Charging" ] && [ "$MA" -le 6500 ] && [ "$MW" -le 35000 ]; then
                N=$((N + 1)); SUM=$((SUM + MA)); SUMMW=$((SUMMW + MW))
                [ "$MW" -gt "$MX" ] && MX=$MW
            fi
            if [ "$ST" = "Held" ] && [ $(( NOW - T1 )) -ge 0 ] && [ $(( NOW - T1 )) -le 15 ]; then HELDS=$((HELDS + NOW - T1)); fi
            T1=$NOW; L1=$LV
            echo "$A $T0 $L0 $T1 $L1 $N $SUM $MX $SUMMW $HELDS" > "$SESSION"
            rm -f "$THR"
            apply_cfg
        elif [ "$A" = "1" ]; then
            echo "0 $T0 $L0 $NOW $LV $N $SUM $MX $SUMMW ${HELDS:-0}" > "$SESSION"
        fi
        ;;

    "smooth_restore")
        if smooth_restore; then echo "OK|Smooth Thermals values and sysfs permissions restored"; else echo "ERR|Smooth restore incomplete; ownership journal retained"; exit 1; fi
        ;;
    "cleanup_runtime")
        # Called only after shutdown_restore has verified that all node ownership is released.
        # Preserve config, session history, orig/ backups and logs; remove only volatile daemon state.
        for _j in "$J_HOLD" "$J_CAP" "$J_QCOM_CUR" "$J_QCOM_EN" "$J_FLAGS" "$J_SMOOTH" "$J_SMOOTH_PERM" "$MODE_J" "$J_LEGACY_FC"; do
            [ ! -s "$_j" ] || { echo "ERR|Runtime cleanup blocked: ownership journal remains ($_j)"; exit 1; }
        done
        [ ! -f "$HOLD" ] || { echo "ERR|Runtime cleanup blocked: HOLD marker remains"; exit 1; }
        [ ! -f "$RESTORE_FAIL" ] || { echo "ERR|Runtime cleanup blocked: restore failure marker remains"; exit 1; }
        [ "$(daemon_alive)" = "0" ] || { echo "ERR|Runtime cleanup blocked: FC daemon is still alive"; exit 1; }
        if [ -d "$CONF_DIR/daemon.lock" ]; then
            read -r _lp _ls < "$CONF_DIR/daemon.lock/owner" 2>/dev/null || true
            case "$_lp:$_ls" in *[!0-9:]*|:|:*) _lp=; _ls= ;; esac
            if [ -n "$_lp" ] && [ -n "$_ls" ] && [ "$(sed 's/.*) //' "/proc/$_lp/stat" 2>/dev/null | cut -d' ' -f20)" = "$_ls" ] && tr '\000' ' ' < "/proc/$_lp/cmdline" 2>/dev/null | grep -Fq "$CONF_DIR/service.sh"; then
                echo "ERR|Runtime cleanup blocked: lock owner is alive ($_lp)"; exit 1
            fi
            rm -f "$CONF_DIR/daemon.lock/owner" 2>/dev/null
            rmdir "$CONF_DIR/daemon.lock" 2>/dev/null || { echo "ERR|Runtime cleanup blocked: stale daemon lock could not be removed"; exit 1; }
        fi
        rm -f "$CONF_DIR/daemon.pid" "$NODES_STATE" "$CONF_DIR/presign" "$CONF_DIR/effect" "$CONF_DIR/tick" "$CONF_DIR/last_tick" "$CAP_ACTIVE" "$CAP_DENIED" "$CONF_DIR/cap_pre" "$ULT_STATE_F" "$ULT_YIELD" 2>/dev/null
        write_log "Uninstall runtime cleanup completed; persistent config/session/backups/logs retained"
        echo "OK|FC runtime artifacts cleaned; config, session, backups and logs retained"
        ;;
    "shutdown_restore")
        release_charge || { echo "ERR|Charge HOLD restore failed; journal retained"; exit 1; }
        restore_stock || { echo "ERR|FCC restore failed; ownership journal retained"; exit 1; }
        legacy_fc_recover || { echo "ERR|Previous Fast Charging profile restore failed; ownership journal retained"; exit 1; }
        smooth_restore || { echo "ERR|Smooth restore failed; ownership journal retained"; exit 1; }
        for _j in "$J_HOLD" "$J_CAP" "$J_QCOM_CUR" "$J_QCOM_EN" "$J_FLAGS" "$J_SMOOTH" "$J_SMOOTH_PERM" "$MODE_J" "$J_LEGACY_FC"; do
            [ ! -s "$_j" ] || { echo "ERR|Ownership journal remains: $_j"; exit 1; }
        done
        [ ! -f "$HOLD" ] || { echo "ERR|HOLD marker remains"; exit 1; }
        rm -f "$RESTORE_FAIL"
        echo "OK|AIO-owned charging and thermal controls restored and verified"
        ;;
    "reset_fastcharge")
        # Restore the ROM values recorded before AIO took over. Idempotent; journals are removed only after
        # every owned node is verified restored. Charge Limit, statistics and session history are untouched.
        set_conf cur_on 0
        rm -f "$CAP_DENIED" "$CONF_DIR/cap_pre"
        if ! restore_stock >/dev/null 2>&1; then
            write_log "FastCharging reset incomplete; ownership journal retained"
            echo "ERR|FastCharging restore incomplete; ownership journal retained"
            exit 1
        fi
        write_log "FastCharging reset: AIO-owned nodes restored; Charge Limit/configuration preserved"
        echo "OK|FastCharging reset; ROM/kernel now controls current. Charge Limit and statistics preserved"
        ;;

    "reset")
        set_conf limit 0
        set_conf auto 0
        set_conf limit_on 0
        set_conf thermal_on 0; set_conf smart_on 0
        rm -f "$REASONS"/* 2>/dev/null
        # pulihkan hanya node milik ROG (journal); penanda dihapus oleh release bila berhasil
        release_charge || { echo "ERR|Charge HOLD restoration failed; the ownership journal was retained."; exit 1; }
        restore_stock >/dev/null 2>&1 || { write_log "Reset failed: restore journal belum selesai"; echo "ERR|FCC restoration is incomplete; the ownership journal was retained."; exit 1; }
        rm -f "$THS" "$THR" "$CONF_DIR/hold_denied"
        write_log "Standalone reset: configuration cleared; ROG-owned nodes restored; kernel controls untouched"
        echo "OK|Config reset; kernel protections untouched"
        ;;

    "pdcheck")
        B=/sys/class/power_supply/battery
        U=/sys/class/power_supply/usb
        Q=/sys/class/power_supply/bq2597x-standalone
        show_mv() { V=$(rd "$1"); if [ -n "$V" ]; then echo "$2=$((V / 1000))mV"; else echo "$2=-"; fi; }
        show_ma() { V=$(rd "$1"); if [ -n "$V" ]; then echo "$2=$((V / 1000))mA"; else echo "$2=-"; fi; }
        echo "== Port USB"
        echo "type=$(rd $U/type)"
        echo "online=$(rd $U/online)"
        echo "pd_active=$(rd $U/pd_active)"
        show_mv $U/voltage_now usb_now
        show_mv $U/voltage_max usb_vmax
        show_ma $U/current_max usb_imax
        echo "== Battery"
        echo "status=$(rd $B/status)"
        show_ma $B/current_now bat_now
        show_mv $B/voltage_now bat_v
        T=$(rd $B/temp); [ -n "$T" ] && echo "temp=$((T / 10))C" || echo "temp=-"
        echo "== Charger bq2597x"
        echo "status=$(rd $Q/status)"
        echo "charging_enabled=$(rd $Q/charging_enabled)"
        show_mv $Q/ti_bus_voltage bus_v
        echo "== Modul"
        [ -f "$HOLD" ] && echo "hold=yes" || echo "hold=no"
        echo "== Kesimpulan"
        VM=$(rd $U/voltage_max); VN=$(rd $U/voltage_now)
        BV=$(rd $Q/ti_bus_voltage)
        if [ "${VM:-0}" -ge 9000000 ] 2>/dev/null || [ "${BV:-0}" -ge 8000 ] 2>/dev/null; then
            echo "Voltage is above 5V: PD/PPS negotiation appears active."
        else
            echo "Voltage remains at 5V: the kernel has not requested 9V or higher PD/PPS."
        fi
        ;;
esac
