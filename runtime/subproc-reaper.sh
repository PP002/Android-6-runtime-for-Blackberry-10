#!/bin/sh
# Idle multi-process Android sub-process reclaimer + no-background card-close cleaner for BB10 newdroid.
# Event-driven via QNX PPS (/pps/services/android/status?wait,delta & /pps/system/navigator/proc/.all?wait,delta):
# zero wakeups in standby.
# Optional overrides:
#   /accounts/devuser/rootdata/nd-reaper.conf  (single line suffix pattern, default ':appbrand')
#   /accounts/devuser/rootdata/nd-nobg.conf    (newline-separated packages cleaned immediately on card close)
#   /accounts/devuser/rootdata/nd-no-nobg      (opt-out of card-close cleanup)

if [ "$1" != "run" ] && [ "$1" != "nobg" ]; then
    exec /bin/on -d /bin/sh /var/addons/nd-subproc-reaper/init/start.sh run </dev/null >/dev/null 2>&1
    exit 0
fi

PIDFILE=/tmp/nd-subproc-reaper.pid
NOBG_PIDFILE=/tmp/nd-subproc-nobg.pid
LOGFILE=/tmp/nd-subproc-reaper.log
CONF=/accounts/devuser/rootdata/nd-reaper.conf
NOBG_CONF=/accounts/devuser/rootdata/nd-nobg.conf
NOBG_OFF=/accounts/devuser/rootdata/nd-no-nobg
PPS_STATUS=/pps/services/android/status
PPS_NAV_PROC=/pps/system/navigator/proc
PCMD=/apps/sys.android.gYABgKAOw1czN6neiAT72SGO.ns/native/scripts/android-player-cmd.sh
LDLIB=/system/lib:/proc/boot:/lib:/usr/lib:/lib/dll

log() {
    echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOGFILE"
    if [ -f "$LOGFILE" ]; then
        LC=$(wc -l < "$LOGFILE" 2>/dev/null | sed 's/ //g')
        if [ -n "$LC" ] && [ "$LC" -gt 400 ]; then
            sed -n "$((LC - 199)),${LC}p" "$LOGFILE" > "$LOGFILE.tmp" && mv -f "$LOGFILE.tmp" "$LOGFILE"
        fi
    fi
}

if [ "$1" = "nobg" ]; then
    # Single-instance guard for nobg watcher
    if [ -f "$NOBG_PIDFILE" ]; then
        IFS= read -r OLD_NP < "$NOBG_PIDFILE" || true
        if [ -n "$OLD_NP" ] && [ "$OLD_NP" != "$$" ]; then
            kill -9 "$OLD_NP" 2>/dev/null || true
        fi
    fi
    echo "$$" > "$NOBG_PIDFILE"
    chmod 644 "$NOBG_PIDFILE"

    get_nobg_pkgs() {
        if [ -f "$NOBG_CONF" ]; then
            grep -v '^[ ]*#' "$NOBG_CONF" 2>/dev/null | sed 's/^[ ]*//;s/[ ]*$//' | grep -v '^$'
        fi
    }

    has_open_card() {
        _pkg="$1"
        for _pf in "$PPS_NAV_PROC"/[0-9]*; do
            [ -f "$_pf" ] || continue
            if grep -q "^dname::${_pkg}\." "$_pf" 2>/dev/null; then
                return 0
            fi
        done
        return 1
    }

    pkg_has_proc() {
        _pkg="$1"
        pidin -F "%a %A" 2>/dev/null | grep -E "[ ]${_pkg}(:| |$)" | grep -v grep >/dev/null 2>&1
    }

    kill_nobg_pkg() {
        _pkg="$1"
        [ -f "$NOBG_OFF" ] && return 0
        [ -n "$_pkg" ] || return 0
        pkg_has_proc "$_pkg" || return 0
        has_open_card "$_pkg" && return 0
        sleep 2
        [ -f "$NOBG_OFF" ] && return 0
        has_open_card "$_pkg" && return 0
        pkg_has_proc "$_pkg" || return 0
        if [ -x "$PCMD" ]; then
            "$PCMD" am force-stop "$_pkg" </dev/null >/dev/null 2>&1 || true
        fi
        pidin -F "%a %A" 2>/dev/null | grep -E "[ ]${_pkg}(:| |$)" | grep -v grep | while read -r _p _rest; do
            [ -n "$_p" ] && kill -9 "$_p" 2>/dev/null || true
        done
        if ! pkg_has_proc "$_pkg"; then
            _lk="/data/data/${_pkg}/app_webview/webview_data.lock"
            [ -f "$_lk" ] && rm -f "$_lk" 2>/dev/null || true
        fi
        log "nobg-cleaned $_pkg (card closed)"
    }

    sweep_nobg() {
        [ -f "$NOBG_OFF" ] && return 0
        for _np in $(get_nobg_pkgs); do
            kill_nobg_pkg "$_np"
        done
    }

    log "nobg_watch started pid=$$"
    while [ ! -e "$PPS_NAV_PROC/.all" ]; do
        sleep 5
    done
    sweep_nobg
    exec 4< "${PPS_NAV_PROC}/.all?wait,delta"
    while :; do
        if ! IFS= read -r _nline <&4; then
            exec 4<&-
            sleep 5
            exec 4< "${PPS_NAV_PROC}/.all?wait,delta"
            continue
        fi
        case "$_nline" in
            -@*) sweep_nobg ;;
        esac
    done
    exit 0
fi

TARGET_SUFFIX=":appbrand"
if [ -f "$CONF" ]; then
    IFS= read -r _cfg < "$CONF" || true
    [ -n "$_cfg" ] && TARGET_SUFFIX="$_cfg"
fi

# Single-instance guard
if [ -f "$PIDFILE" ]; then
    IFS= read -r OLD_PID < "$PIDFILE" || true
    if [ -n "$OLD_PID" ] && [ "$OLD_PID" != "$$" ]; then
        kill "$OLD_PID" 2>/dev/null || true
    fi
fi
if [ -f "$NOBG_PIDFILE" ]; then
    IFS= read -r OLD_NP < "$NOBG_PIDFILE" || true
    if [ -n "$OLD_NP" ]; then
        kill -9 "$OLD_NP" 2>/dev/null || true
    fi
    rm -f "$NOBG_PIDFILE"
fi
echo "$$" > "$PIDFILE"
chmod 644 "$PIDFILE"

# Launch event-driven card-close cleaner in its own detached session
/bin/on -d /bin/sh /var/addons/nd-subproc-reaper/init/start.sh nobg </dev/null >/dev/null 2>&1 || true

REAPED_COUNT=0

reap_idle() {
    FORCE_DAEMON=$1
    REAPED_COUNT=0

    LIST=$(pidin ar 2>/dev/null | grep -F "$TARGET_SUFFIX" | grep -v grep)
    if [ -z "$LIST" ]; then
        rm -f /dev/shmem/ndsr_idle.*
        return 0
    fi

    MATCH_CNT=$(echo "$LIST" | wc -l | sed 's/ //g')
    [ -n "$MATCH_CNT" ] || MATCH_CNT=0
    FREE_MB=$(pidin info 2>/dev/null | sed -n 's/.*FreeMem:\([0-9]*\)[Mm][Bb].*/\1/p' | sed -n '1p')
    [ -n "$FREE_MB" ] || FREE_MB=1000

    # Fast path in foreground with plenty of RAM: keep 1 warm preloaded sub-process alive
    # and skip spawning dumpsys every tick to avoid AMS lock contention and respawn storms.
    if [ "$FORCE_DAEMON" != "1" ] && [ "$MATCH_CNT" -le 1 ] && [ "$FREE_MB" -ge 450 ]; then
        ACTIVE_PIDS=" "
        IFS_OLD=$IFS
        IFS='
'
        for line in $LIST; do
            IFS=$IFS_OLD
            [ -n "$line" ] || continue
            PID=$(echo "$line" | sed 's/^[ ]*\([0-9][0-9]*\).*/\1/')
            [ -n "$PID" ] && ACTIVE_PIDS="${ACTIVE_PIDS}${PID} "
        done
        IFS=$IFS_OLD
        for f in /dev/shmem/ndsr_idle.*; do
            [ -f "$f" ] || continue
            FP="${f##*.}"
            case "$ACTIVE_PIDS" in
                *" $FP "*) ;;
                *) rm -f "$f" ;;
            esac
        done
        return 0
    fi

    DUMPSYS_ACT=$(LD_LIBRARY_PATH=$LDLIB /system/bin/dumpsys activity activities 2>/dev/null)
    ACTS=$(echo "$DUMPSYS_ACT" | awk '
        /mFocusedActivity|mResumedActivity|mLastPausedActivity/ { print; next }
        /^[ ]*\* Recent #/ { in_recent = 1; next }
        in_recent { next }
        /^[ ]*\* TaskRecord\{/ { task_cnt++; next }
        task_cnt == 1 && /Hist #/ { print }
    ')
    if [ "$FORCE_DAEMON" != "1" ]; then
        case "$ACTS" in
            *AppBrandPreLoadingUI*|*AppBrandLaunchProxyUI*)
                return 0
                ;;
        esac
    fi

    OOM=$(LD_LIBRARY_PATH=$LDLIB /system/bin/dumpsys activity oom 2>/dev/null)

    PROTECTED=" "
    if [ "$FORCE_DAEMON" != "1" ]; then
        if echo "$ACTS" | grep -qE 'AppBrand(Plugin)?UI([^0-9]|$)'; then
            PROTECTED="${PROTECTED}appbrand0 "
        fi
        for idx in 1 2 3 4; do
            if echo "$ACTS" | grep -qE "AppBrand(Plugin)?UI${idx}([^0-9]|$)"; then
                PROTECTED="${PROTECTED}appbrand${idx} "
            fi
        done
    fi

    ACTIVE_PIDS=" "
    WARM_KEPT=0
    IFS_OLD=$IFS
    IFS='
'
    for line in $LIST; do
        IFS=$IFS_OLD
        [ -n "$line" ] || continue
        PID=$(echo "$line" | sed 's/^[ ]*\([0-9][0-9]*\).*/\1/')
        SLOT=$(echo "$line" | sed -n 's/.*:\([A-Za-z0-9_.-][A-Za-z0-9_.-]*\).*/\1/p')
        [ -n "$PID" ] && [ -n "$SLOT" ] || continue
        ACTIVE_PIDS="${ACTIVE_PIDS}${PID} "

        IS_ACT_PROT=0
        IS_OOM_PROT=0
        if [ "$FORCE_DAEMON" != "1" ]; then
            case "$PROTECTED" in
                *" $SLOT "*) IS_ACT_PROT=1 ;;
            esac
            if [ "$IS_ACT_PROT" = "0" ] && echo "$OOM" | grep "${PID}:" | grep -qE 'adj=fore|adj=vis |adj=prcp|adj=prev|\(top-activity\)|\(visible\)|\(perceptible\)|\(previous\)|\(fg-service\)|\(bound-fg\)|cur=0([^0-9]|$)'; then
                IS_OOM_PROT=1
            fi
        fi

        if [ "$IS_ACT_PROT" = "1" ]; then
            rm -f "/dev/shmem/ndsr_idle.$PID" "/dev/shmem/ndsr_kills.$SLOT"
            continue
        fi
        if [ "$IS_OOM_PROT" = "1" ]; then
            rm -f "/dev/shmem/ndsr_idle.$PID"
            continue
        fi

        # In foreground with ample free RAM, keep 1 idle sub-process warm to prevent respawn churn.
        if [ "$FORCE_DAEMON" != "1" ] && [ "$FREE_MB" -ge 450 ] && [ "$WARM_KEPT" = "0" ]; then
            WARM_KEPT=1
            rm -f "/dev/shmem/ndsr_idle.$PID"
            continue
        fi

        TICKS=0
        if [ -f "/dev/shmem/ndsr_idle.$PID" ]; then
            IFS= read -r TICKS < "/dev/shmem/ndsr_idle.$PID" || TICKS=0
        fi
        TICKS=$((TICKS + 1))
        echo "$TICKS" > "/dev/shmem/ndsr_idle.$PID"

        REQ=2
        if [ "$FORCE_DAEMON" = "1" ] || [ "$FREE_MB" -lt 450 ]; then
            REQ=1
        fi
        if [ "$TICKS" -lt "$REQ" ]; then
            continue
        fi

        NOW=$SECONDS
        KCNT=0
        KWSTART=$NOW
        if [ -f "/dev/shmem/ndsr_kills.$SLOT" ]; then
            read -r KCNT KWSTART < "/dev/shmem/ndsr_kills.$SLOT" 2>/dev/null || { KCNT=0; KWSTART=$NOW; }
            AGE=$((NOW - KWSTART))
            if [ "$AGE" -lt 0 ]; then
                KCNT=0
                KWSTART=$NOW
            elif [ "$KCNT" -ge 2 ]; then
                if [ "$AGE" -lt 180 ]; then
                    continue
                fi
                KCNT=0
                KWSTART=$NOW
            elif [ "$AGE" -ge 90 ]; then
                KCNT=0
                KWSTART=$NOW
            fi
        fi

        kill -9 "$PID" 2>/dev/null || continue
        KCNT=$((KCNT + 1))
        echo "$KCNT $KWSTART" > "/dev/shmem/ndsr_kills.$SLOT"
        rm -f "/dev/shmem/ndsr_idle.$PID"
        REAPED_COUNT=$((REAPED_COUNT + 1))
        log "reaped $SLOT pid=$PID free=${FREE_MB}MB kills=$KCNT mode=$FORCE_DAEMON"
    done
    IFS=$IFS_OLD

    for f in /dev/shmem/ndsr_idle.*; do
        [ -f "$f" ] || continue
        FP="${f##*.}"
        case "$ACTIVE_PIDS" in
            *" $FP "*) ;;
            *) rm -f "$f" ;;
        esac
    done
}

log "started pid=$$ target=$TARGET_SUFFIX"

while [ ! -e "$PPS_STATUS" ]; do
    sleep 10
done

# One-shot sweep if idle sub-processes already exist while Android is not foreground
if ! grep -q 'mode::normal' "$PPS_STATUS" 2>/dev/null; then
    reap_idle 1
fi

exec 3< "${PPS_STATUS}?wait,delta"
while :; do
    if grep -q 'mode::normal' "$PPS_STATUS" 2>/dev/null; then
        while grep -q 'mode::normal' "$PPS_STATUS" 2>/dev/null; do
            reap_idle 0
            sleep 12
        done
        # Android left foreground / screen locked: wait briefly then sweep and suppress service respawn
        sleep 8
        if ! grep -q 'mode::normal' "$PPS_STATUS" 2>/dev/null; then
            reap_idle 1
            if [ "$REAPED_COUNT" -gt 0 ]; then
                sleep 7
                if ! grep -q 'mode::normal' "$PPS_STATUS" 2>/dev/null; then
                    reap_idle 1
                fi
            fi
        fi
        exec 3<&-
        exec 3< "${PPS_STATUS}?wait,delta"
        continue
    fi
    if ! IFS= read -r _line <&3; then
        exec 3<&-
        sleep 5
        exec 3< "${PPS_STATUS}?wait,delta"
    fi
done
