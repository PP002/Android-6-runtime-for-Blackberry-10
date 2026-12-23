#!/bin/sh
# newdroid-fixdata.sh — clear a STALE /data path, and refuse to touch a live one.
#
# WHY THE REFUSALS MATTER MORE THAN THE FIX
# When an android_* process is killed without unregistering, its /data path manager
# entry survives as a real-looking directory. The next core start then fails with
#     android_launcher: pathmgr_unlink() of /data failed
#     android_launcher: Fatal: daemon launcher script failure, status=0x100
# in ~0.4 s -- far too fast for any of start-android-core.sh's 20 s waitfor calls,
# which is the tell that nothing timed out and the path simply could not be claimed.
# Removing the dead path fixes it.
#
# But when /data IS mounted it is the Android data tree itself, and removing it wipes
# app, app-lib, dalvik-cache, install and system. That wedges the runtime with
# launcher_migrate failing `opendir(): Permission denied` and `unable to create data
# directory` on every start, and there is no known no-reboot recovery. That is exactly
# how this script came to exist, on 2026-09-21: a blind `rm -r /data` three seconds
# after kill -9 caught the real mount instead of a stale path.
#
# So the check is the point. A STALE path is root:nto with no android processes alive;
# a LIVE mount is android_system:android_system. Refuse on anything ambiguous.
set -u

procs=$(ls -ld /proc/[0-9]*/as 2>/dev/null | grep -c " android_")
if [ "$procs" -gt 0 ]; then
    echo "REFUSING: $procs android process(es) are running -- /data may be the live mount."
    echo "  Stop the core first, then re-run."
    exit 1
fi

if [ ! -e /data ]; then
    echo "  /data is already gone -- nothing to do"
    exit 0
fi

owner=$(ls -ld /data 2>/dev/null | awk '{print $3":"$4}')
case "$owner" in
  root:nto) ;;
  *) echo "REFUSING: /data is owned by $owner, not root:nto."
     echo "  A stale path manager entry is root:nto; a LIVE Android mount is"
     echo "  android_system:android_system. Removing a live mount wipes the Android"
     echo "  data tree and wedges the runtime with no no-reboot recovery."
     exit 1 ;;
esac

echo "  /data is a stale path ($owner, no android processes) -- removing"
# "Bad file descriptor" here is expected: it is a dead resmgr's path, not a directory.
rm -r /data 2>&1 | sed 's/^/    /'
if [ -e /data ]; then
    echo "  WARNING: /data is still present -- do not start the core, investigate first"
    exit 1
fi
echo "  cleared; the next core start can claim /data"
