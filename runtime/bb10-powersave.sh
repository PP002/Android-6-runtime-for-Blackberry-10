#!/bin/sh
# Event-driven standby powersave daemon for BlackBerry 10 (OS 10.3.3.3216).
# Multi-device safe: auto-detects Broadcom wl_bcm_dhd/bcm0, stops unused legacy
# daemons, and safely trims heavy idle Android main processes after 5 minutes of
# screen-off (keeping :push processes alive and guarding active calls/audio).
#
# Opt-out flags (create empty files under /var/addons/bb10-powersave/data/):
#   no_wifi_tune     - skip Broadcom Wi-Fi multicast filters and PM2 tuning
#   no_trim_idle     - skip screen-off trimming of idle Android processes
#   keep_standbymon  - keep standbymon running
#   keep_legacy      - keep mdnsd, twonkystarter, bbmcore, EBMService, AppWorldService
#
# Optional config:
#   /accounts/devuser/rootdata/nd-idle-trim.conf  - one Android package name per line
#     (exact main-process match only, so :push and other service processes stay alive)

BASE=/var/addons/bb10-powersave
DATA=$BASE/data
PIDFILE=/tmp/bb10-powersave.pid
TRIM_PIDFILE=/tmp/bb10-powersave-trim.pid
LOGFILE=/tmp/bb10-powersave.log
TRIM_CONF=/accounts/devuser/rootdata/nd-idle-trim.conf
LCD_PPS=/pps/services/backlight/display0/state
DEFAULT_TRIM_PKG=""

if [ "$1" != "run" ]; then
    exec /bin/on -d /bin/sh "$BASE/init/start.sh" run </dev/null >/dev/null 2>&1
    exit 0
fi

mkdir -p "$DATA"

# Single-instance guard
if [ -f "$PIDFILE" ]; then
    IFS= read -r OLD_PID < "$PIDFILE" 2>/dev/null || OLD_PID=""
    if [ -n "$OLD_PID" ] && [ "$OLD_PID" != "$$" ]; then
        kill -9 "$OLD_PID" 2>/dev/null || true
    fi
fi
echo "$$" > "$PIDFILE"
chmod 644 "$PIDFILE"

log() {
    echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOGFILE"
    if [ -f "$LOGFILE" ]; then
        LC=$(wc -l < "$LOGFILE" 2>/dev/null | sed 's/ //g')
        if [ -n "$LC" ] && [ "$LC" -gt 300 ]; then
            sed -n "$((LC - 149)),${LC}p" "$LOGFILE" > "$LOGFILE.tmp" && mv -f "$LOGFILE.tmp" "$LOGFILE"
        fi
    fi
}

# Detect Broadcom Wi-Fi utility cleanly (skip gracefully on other chipsets)
WL=""
if [ -x /usr/sbin/wl_bcm_dhd ]; then
    WL=/usr/sbin/wl_bcm_dhd
elif [ -x /sbin/wl_bcm_dhd ]; then
    WL=/sbin/wl_bcm_dhd
fi

wifi_ready() {
    [ ! -f "$DATA/no_wifi_tune" ] && [ -n "$WL" ] && "$WL" -i bcm0 status >/dev/null 2>&1
}

wifi_init_filters() {
    wifi_ready || return 0
    "$WL" -i bcm0 pkt_filter_mode 0 >/dev/null 2>&1 || true
    "$WL" -i bcm0 pkt_filter_add 100 0 0 0 0xffffff 0x01005e >/dev/null 2>&1 || true
    "$WL" -i bcm0 pkt_filter_add 101 0 0 0 0xffff 0x3333 >/dev/null 2>&1 || true
    log "wifi filters 100/101 registered via $WL"
}

wifi_screen_off() {
    wifi_ready || return 0
    if call_or_audio_active; then
        log "wifi screen-off skipped: call or audio active"
        return 0
    fi
    "$WL" -i bcm0 PM 2 >/dev/null 2>&1 || true
    "$WL" -i bcm0 bcn_li_dtim 3 >/dev/null 2>&1 || true
    "$WL" -i bcm0 pm2_sleep_ret 50 >/dev/null 2>&1 || true
    "$WL" -i bcm0 arpoe 1 >/dev/null 2>&1 || true
    "$WL" -i bcm0 mpc 1 >/dev/null 2>&1 || true
    "$WL" -i bcm0 allmulti 0 >/dev/null 2>&1 || true
    "$WL" -i bcm0 pkt_filter_enable 100 1 >/dev/null 2>&1 || true
    "$WL" -i bcm0 pkt_filter_enable 101 1 >/dev/null 2>&1 || true
}

wifi_screen_on() {
    wifi_ready || return 0
    "$WL" -i bcm0 pkt_filter_enable 100 0 >/dev/null 2>&1 || true
    "$WL" -i bcm0 pkt_filter_enable 101 0 >/dev/null 2>&1 || true
    "$WL" -i bcm0 PM 2 >/dev/null 2>&1 || true
    "$WL" -i bcm0 bcn_li_dtim 0 >/dev/null 2>&1 || true
    "$WL" -i bcm0 pm2_sleep_ret 200 >/dev/null 2>&1 || true
}

stop_unused_daemons() {
    if [ ! -f "$DATA/keep_standbymon" ]; then
        slay -f -s KILL standbymon >/dev/null 2>&1 || true
    fi
    if [ ! -f "$DATA/keep_legacy" ]; then
        for d in mdnsd twonkystarter bbmcore EBMService AppWorldService; do
            slay -f -s KILL "$d" >/dev/null 2>&1 || true
        done
    fi
}

lcd_is_on() {
    [ -r "$LCD_PPS" ] || return 0
    _b=$(sed -n 's/^CurrentBrightness:n:\([0-9.]*\).*/\1/p' "$LCD_PPS" 2>/dev/null | sed -n '1p')
    case "$_b" in
        ""|0|0.0|0.00|0.000) return 1 ;;
        *) return 0 ;;
    esac
}

call_or_audio_active() {
    if [ -r /pps/services/phone/public/status ]; then
        if grep -q '^phone_active:b:true' /pps/services/phone/public/status 2>/dev/null; then
            return 0
        fi
        if grep '^phone_state::' /pps/services/phone/public/status 2>/dev/null | grep -qvE '^phone_state::idle([[:space:]]|$)'; then
            return 0
        fi
    fi
    if [ -r /pps/services/audio/audio_router_status ]; then
        if grep -E '^voiceservices\.(cellular|voip|naturalsound)\.status::' /pps/services/audio/audio_router_status 2>/dev/null | grep -qvE '::off([[:space:]]|$)'; then
            return 0
        fi
    fi
    if [ -r /pps/services/audio/voice_status ]; then
        if grep -iE '^voice\.mode::' /pps/services/audio/voice_status 2>/dev/null | grep -qviE '::off([[:space:]]|$)'; then
            return 0
        fi
    fi
    if [ -r /pps/services/audio/status ]; then
        if grep -E '^audio\.mode::' /pps/services/audio/status 2>/dev/null | grep -qvE '::audio([[:space:]]|$)'; then
            return 0
        fi
    fi
    if [ -x /system/bin/dumpsys ]; then
        _au=$(LD_LIBRARY_PATH=/system/lib:/proc/boot:/lib:/usr/lib:/lib/dll /system/bin/dumpsys audio 2>/dev/null || true)
        if echo "$_au" | grep -qE 'source:android\.os\.BinderProxy|mMode=2|mMode=3'; then
            return 0
        fi
    fi
    return 1
}

trim_idle_subprocs() {
    pidin ar 2>/dev/null | grep -F ":appbrand" | grep -v grep | while read -r _p _rest; do
        case "$_p" in ''|*[!0-9]*) continue ;; esac
        kill -9 "$_p" 2>/dev/null || true
    done
}

trim_idle_main_procs() {
    [ -f "$DATA/no_trim_idle" ] && return 0
    if lcd_is_on; then
        return 0
    fi
    if call_or_audio_active; then
        log "trim skipped: call or audio active"
        return 0
    fi
    if [ -f "$TRIM_CONF" ]; then
        _pkgs=$(grep -v '^[[:space:]]*#' "$TRIM_CONF" 2>/dev/null | sed '/^[[:space:]]*$/d')
    else
        _pkgs="$DEFAULT_TRIM_PKG"
    fi
    for _pkg in $_pkgs; do
        # Exact main-process match only (NF==2, i.e., "<pid> <pkg>"), preserving ":push" etc.
        pidin ar 2>/dev/null | awk -v pkg="$_pkg" '$2 == pkg && NF == 2 { print $1 }' | while read -r _pid; do
            case "$_pid" in ''|*[!0-9]*) continue ;; esac
            _t1=$(pidin -p "$_pid" times 2>/dev/null || true)
            sleep 2
            if lcd_is_on; then
                break
            fi
            _t2=$(pidin -p "$_pid" times 2>/dev/null || true)
            if [ -n "$_t1" ] && [ "$_t1" != "$_t2" ]; then
                log "trim skipped: $_pkg pid=$_pid active"
                continue
            fi
            kill -9 "$_pid" 2>/dev/null && log "trimmed idle main proc $_pkg pid=$_pid"
        done
    done
}

cancel_trim_timer() {
    if [ -f "$TRIM_PIDFILE" ]; then
        IFS= read -r _tp < "$TRIM_PIDFILE" 2>/dev/null || _tp=""
        if [ -n "$_tp" ]; then
            kill -9 "$_tp" 2>/dev/null || true
        fi
        rm -f "$TRIM_PIDFILE"
    fi
}

schedule_screen_off_actions() {
    cancel_trim_timer
    if [ ! -f "$DATA/no_trim_idle" ] && ! call_or_audio_active; then
        trim_idle_subprocs
    fi
    (
        sleep 3
        if ! lcd_is_on; then
            wifi_screen_off
        fi
        if [ ! -f "$DATA/no_trim_idle" ]; then
            sleep 297
            trim_idle_main_procs
        fi
    ) </dev/null >/dev/null 2>&1 &
    echo "$!" > "$TRIM_PIDFILE"
}

log "started pid=$$ wl=${WL:-none}"
stop_unused_daemons
wifi_init_filters

while [ ! -e "$LCD_PPS" ]; do
    sleep 10
done

LAST_STATE=""
if lcd_is_on; then
    LAST_STATE="on"
    wifi_screen_on
else
    LAST_STATE="off"
    wifi_screen_off
    schedule_screen_off_actions
fi

exec 7< "${LCD_PPS}?wait"
while :; do
    if ! IFS= read -r _ev <&7; then
        exec 7<&-
        sleep 5
        exec 7< "${LCD_PPS}?wait"
        continue
    fi
    if lcd_is_on; then
        if [ "$LAST_STATE" != "on" ]; then
            LAST_STATE="on"
            cancel_trim_timer
            wifi_screen_on
        fi
    else
        if [ "$LAST_STATE" != "off" ]; then
            LAST_STATE="off"
            wifi_screen_off
            schedule_screen_off_actions
        fi
    fi
done
