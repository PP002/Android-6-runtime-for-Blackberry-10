#!/bin/sh
# Idle multi-process Android sub-process reclaimer for BlackBerry 10 newdroid.
# Event-driven via QNX PPS (/pps/services/android/status?wait,delta): zero wakeups in standby.
# Optional override: /accounts/devuser/rootdata/nd-reaper.conf (single line suffix pattern, default ':appbrand').

if [ "$1" != "run" ]; then
    exec /bin/on -d /bin/sh /var/addons/nd-subproc-reaper/init/start.sh run </dev/null >/dev/null 2>&1
    exit 0
fi

PIDFILE=/tmp/nd-subproc-reaper.pid
LOGFILE=/tmp/nd-subproc-reaper.log
CONF=/accounts/devuser/rootdata/nd-reaper.conf
PPS_STATUS=/pps/services/android/status
LDLIB=/system/lib:/proc/boot:/lib:/usr/lib:/lib/dll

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
echo "$$" > "$PIDFILE"
chmod 644 "$PIDFILE"

log() {
    echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOGFILE"
    if [ -f "$LOGFILE" ]; then
        LC=$(wc -l < "$LOGFILE" 2>/dev/null | sed 's/ //g')
        if [ -n "$LC" ] && [ "$LC" -gt 400 ]; then
            sed -n "$((LC - 199)),${LC}p" "$LOGFILE" > "$LOGFILE.tmp" && mv -f "$LOGFILE.tmp" "$LOGFILE"
        fi
    fi
}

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
    if [ "$FORCE_DAEMON" != "1" ] && [ "$MATCH_CNT" -le 1 ] && [ "$FREE_MB" -ge 700 ]; then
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

    ACTS=$(LD_LIBRARY_PATH=$LDLIB /system/bin/dumpsys activity activities 2>/dev/null | grep -E 'mFocusedActivity|mResumedActivity')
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

        IS_PROT=0
        if [ "$FORCE_DAEMON" != "1" ]; then
            case "$PROTECTED" in
                *" $SLOT "*) IS_PROT=1 ;;
            esac
            if [ "$IS_PROT" = "0" ] && echo "$OOM" | grep "${PID}:" | grep -qE 'adj=fore|cur=0([^0-9]|$)'; then
                IS_PROT=1
            fi
        fi

        if [ "$IS_PROT" = "1" ]; then
            rm -f "/dev/shmem/ndsr_idle.$PID" "/dev/shmem/ndsr_kills.$SLOT"
            continue
        fi

        # In foreground with ample free RAM, keep 1 idle sub-process warm to prevent respawn churn.
        if [ "$FORCE_DAEMON" != "1" ] && [ "$FREE_MB" -ge 700 ] && [ "$WARM_KEPT" = "0" ]; then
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
        if [ "$FORCE_DAEMON" = "1" ] || [ "$FREE_MB" -lt 700 ]; then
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
            sleep 8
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
