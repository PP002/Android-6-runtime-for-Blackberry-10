#!/bin/sh
# newdroid-sud.sh — make sure BB10's installer daemon is running, and leave it running.
#
# WHY THIS EXISTS, in one sentence: without it, installing an Android app deadlocks
# the whole of system_server.
#
# PackageManager asks the BB10 side to allocate a gid for every package it has not
# seen. That path is QNXNewGidService.getGid -> PPSNewGid.requestNewGid, which
# publishes `action::new_gid` into /pps/system/installer/upd/current/ and then blocks
# in Object.wait() -- WHILE HOLDING the global PackageManager lock. The only thing
# that answers is sud.py. If it is not running, the request is never answered, and an
# ANR dump then shows every other thread (main, ServerThread, all Binder_*,
# FileObserver) MONITOR-blocked on the lock tid=21 holds. `pm list packages` returns 0
# and the runtime looks dead for reasons that have nothing to do with the runtime.
#
# sud is normally started ON DEMAND by the BB10 installer UI -- sudtools.sh says as
# much ("the dynamic sud start/stop behaviour that is the normal runtime"). A headless
# install never triggers that, which is why this only bites outside the UI. Measured
# on the Classic 2026-09-21: four android_new_gid_* requests sat unanswered for hours,
# and draining them with one sud run turned `pm install` from a hang into `Success`.
#
# Only gids in 900..999 (and -1) take this path -- bar-installed developer apps land
# exactly there -- so a device whose apps came from the BB10 store may never hit it.
set -u
LOG=/accounts/devuser/rootdata/newdroid-sud.log
TIMEOUT="${1:-1800}"

# Getting this predicate right took two wrong versions, and BOTH failed silently in a
# way that looked like something else:
#   * `pidin -F "%a"` is the process NAME, which here is "python3.2" and never contains
#     "sud.py" -- so it always said "not running" and stacked a SECOND daemon per call.
#   * `pidin -F "%A"` is the full argument vector, which DOES contain "sud.py" -- but so
#     does the argument vector of the very `grep sud.py` doing the looking. So it always
#     matched itself, always said "already running", and never started anything. The
#     symptom was every bar-install failing `result::failure -2` with no daemon alive to
#     answer the transaction.
# Exclude the grep, and count only real lines.
running() { pidin arg 2>/dev/null | grep "sud\.py" | grep -v "grep" | grep -c .; }

if [ "$(running)" -gt 0 ]; then
    echo "  installer daemon already running"
    exit 0
fi

[ -f /base/usr/sbin/sud.py ] || { echo "  no /base/usr/sbin/sud.py on this device"; exit 1; }

# FULLY detached, and all three fds closed off the caller's terminal. Backgrounding
# alone is not enough over ssh: the session waits on any inherited stdout/stderr, so
# `newdroid sud` would hang until the daemon exited -- and when the caller was killed
# it took the daemon with it, which is the opposite of the point. stdin from /dev/null
# as well, or the daemon competes with the caller for the terminal.
# --timeout is the daemon's own inactivity timer, not a deadline for us.
( qon -p 10 /base/usr/bin/python3.2 /base/usr/sbin/sud.py --debug --timeout "$TIMEOUT" \
    </dev/null >> "$LOG" 2>&1 & ) </dev/null >/dev/null 2>&1 &
sleep 3

if [ "$(running)" -gt 0 ]; then
    echo "  installer daemon started (log: $LOG)"
else
    # Say so rather than reporting a success we did not achieve: a silent failure here
    # surfaces much later as a deadlocked system_server.
    echo "  WARNING: installer daemon did not start -- app installs will hang in"
    echo "           QNXNewGidService.requestNewGid and deadlock system_server."
    echo "           Run by hand to see why:"
    echo "             qon -p 10 /base/usr/bin/python3.2 /base/usr/sbin/sud.py --debug --timeout 60"
    exit 1
fi
