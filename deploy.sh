#!/bin/sh
# Unified installer for the merged Android 6 runtime (v14, bb10-newdroid, OS 10.3.3.3216).
# Supports both:
#   - Remote SSH deployment from macOS/Linux (cat + tar + sh; no scp/rsync/gzip needed on QNX)
#   - Local on-device installation on a rooted BlackBerry 10 device (auto-selected on QNX or --local)

set -eu

usage() {
    cat <<'EOF'
Usage:
  Remote SSH (macOS/Linux):
    ./deploy.sh <BB10_IP> [SSH_KEY] [--skip-webview] [--skip-reaper] [--skip-powersave] [--skip-vmopts] [--force-vmopts] [--webview-hw]

  On-device (BlackBerry 10 QNX; auto-bootstraps apk + sudo from non-root shell):
    sh deploy.sh [--local] [--skip-sudo] [--skip-webview] [--skip-reaper] [--skip-powersave] [--skip-vmopts] [--force-vmopts] [--webview-hw]

Examples:
  ./deploy.sh 192.168.0.198
  ./deploy.sh 192.168.0.198 ~/.ssh/bb10_key
  ./deploy.sh 192.168.0.198 ~/.ssh/bb10_key --skip-webview
  sh deploy.sh                                                       # auto-installs sudo via bundled install-sudo.sh if non-root
  /accounts/1000/shared/misc/apk/sudo sh "$PWD/deploy.sh" --local    # full path required; bb10-rootd runs in /

Options:
  --local          Force on-device installation mode (auto-selected on QNX with no IP)
  --skip-sudo      Skip auto-installing apk + sudo (bb10-rootd) when running as non-root
  --skip-webview   Skip installing webview.tar.gz (if already installed with matching SUMS)
  --skip-reaper    Skip installing/starting the idle sub-process reclaimer addon
  --skip-powersave Skip installing/starting the standby powersave addon
  --skip-vmopts    Skip installing vmopts.local Dalvik tuning
  --force-vmopts   Overwrite existing vmopts.local with the packaged version
  --webview-hw     Enable Chromium WebView GPU drawing (default: software drawing via hw off)
EOF
    exit 1
}

BB10_IP=""
SSH_KEY=""
LOCAL_MODE=0
SKIP_SUDO=0
ELEVATED=0
SKIP_WEBVIEW=0
SKIP_REAPER=0
SKIP_POWERSAVE=0
SKIP_VMOPTS=0
FORCE_VMOPTS=0
WEBVIEW_HW=0

for arg; do
    case "$arg" in
        -h|--help)      usage ;;
        --local)        LOCAL_MODE=1 ;;
        --skip-sudo)    SKIP_SUDO=1 ;;
        --elevated)     ELEVATED=1 ;;
        --skip-webview) SKIP_WEBVIEW=1 ;;
        --skip-reaper)    SKIP_REAPER=1 ;;
        --skip-powersave) SKIP_POWERSAVE=1 ;;
        --skip-vmopts)    SKIP_VMOPTS=1 ;;
        --force-vmopts) FORCE_VMOPTS=1 ;;
        --webview-hw)   WEBVIEW_HW=1 ;;
        -*)
            echo "ERROR: Unknown option: $arg" >&2
            usage
            ;;
        *)
            if [ -z "$BB10_IP" ]; then
                BB10_IP="$arg"
            elif [ -z "$SSH_KEY" ]; then
                SSH_KEY="$arg"
            else
                echo "ERROR: Unexpected argument: $arg" >&2
                usage
            fi
            ;;
    esac
done

UNAME_S="$(uname -s 2>/dev/null || echo unknown)"
if [ "$LOCAL_MODE" -eq 0 ] && [ -z "$BB10_IP" ]; then
    if [ "$UNAME_S" = "QNX" ]; then
        LOCAL_MODE=1
    else
        usage
    fi
fi

if [ "$LOCAL_MODE" -eq 1 ] && [ -n "$BB10_IP" ]; then
    echo "ERROR: Cannot combine --local with <BB10_IP> ($BB10_IP)." >&2
    usage
fi

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
RT_DIR="$SCRIPT_DIR/runtime"

APK_HOME=/accounts/1000/shared/misc/apk
SUDO_BIN=$APK_HOME/sudo
SUDO_INSTALLER=$SCRIPT_DIR/install-sudo.sh
PKG=/accounts/1000/shared/misc/apk/var/lib/newdroid
STATE=/accounts/1000/shared/misc/apk/var/lib/newdroid-state
BIN=/accounts/1000/shared/misc/apk/usr/bin
RD=/accounts/devuser/rootdata
REAPER_DIR=/var/addons/nd-subproc-reaper/init
POWERSAVE_DIR=/var/addons/bb10-powersave/init
BOOTD_ROOT=/accounts/1000/shared/misc/apk/rootd

verify_local_cksums() {
    [ -d "$RT_DIR" ] || { echo "ERROR: Missing runtime directory: $RT_DIR" >&2; exit 1; }
    [ -f "$RT_DIR/CKSUMS.txt" ] || { echo "ERROR: Missing $RT_DIR/CKSUMS.txt" >&2; exit 1; }

    echo "==> Verifying package checksums ..."
    while read -r c_exp s_exp fname; do
        [ -n "$fname" ] || continue
        if [ "$fname" = "webview.tar.gz" ] && [ "$SKIP_WEBVIEW" -eq 1 ]; then
            continue
        fi
        if [ "$fname" = "subproc-reaper.sh" ] && [ "$SKIP_REAPER" -eq 1 ]; then
            continue
        fi
        if [ "$fname" = "bb10-powersave.sh" ] && [ "$SKIP_POWERSAVE" -eq 1 ]; then
            continue
        fi
        if [ "$fname" = "vmopts.local" ] && [ "$SKIP_VMOPTS" -eq 1 ]; then
            continue
        fi
        [ -f "$RT_DIR/$fname" ] || { echo "ERROR: Missing $RT_DIR/$fname" >&2; exit 1; }
        set -- $(cksum "$RT_DIR/$fname")
        if [ "$1" != "$c_exp" ] || [ "$2" != "$s_exp" ]; then
            echo "ERROR: Checksum mismatch for $fname (got $1 $2, expected $c_exp $s_exp)" >&2
            exit 1
        fi
        echo "    ok $fname ($1 $2)"
    done < "$RT_DIR/CKSUMS.txt"
}

rsh() {
    if [ -n "$SSH_KEY" ]; then
        ssh -C \
            -i "$SSH_KEY" \
            -o IdentitiesOnly=yes \
            -o KexAlgorithms=+diffie-hellman-group14-sha1 \
            -o Ciphers=aes128-ctr \
            -o HostKeyAlgorithms=+ssh-rsa \
            -o PubkeyAcceptedAlgorithms=+ssh-rsa \
            -o MACs=+hmac-sha1,hmac-md5 \
            -o ConnectTimeout=20 \
            -o ServerAliveInterval=15 \
            -o ServerAliveCountMax=6 \
            "root@${BB10_IP}" "$@"
    else
        ssh -C \
            -o KexAlgorithms=+diffie-hellman-group14-sha1 \
            -o Ciphers=aes128-ctr \
            -o HostKeyAlgorithms=+ssh-rsa \
            -o PubkeyAcceptedAlgorithms=+ssh-rsa \
            -o MACs=+hmac-sha1,hmac-md5 \
            -o ConnectTimeout=20 \
            -o ServerAliveInterval=15 \
            -o ServerAliveCountMax=6 \
            "root@${BB10_IP}" "$@"
    fi
}

install_file_remote() {
    src="$1"
    dst="$2"
    mode="$3"
    set -- $(cksum "$src")
    lsum="$1"
    lbytes="$2"
    echo "==> Uploading $(basename "$src") ($lbytes bytes) -> $dst"
    cat "$src" | rsh "
        cat > '$dst.new' || exit 1
        set -- \$(cksum '$dst.new')
        if [ \"\$1\" != '$lsum' ] || [ \"\$2\" != '$lbytes' ]; then
            echo \"ERROR: checksum mismatch for $dst (got \$1 \$2, expected $lsum $lbytes)\" >&2
            rm -f '$dst.new'
            exit 1
        fi
        chmod $mode '$dst.new'
        mv -f '$dst.new' '$dst'
        echo \"    ok (\$1 \$2)\"
    "
}

install_file_local() {
    src="$1"
    dst="$2"
    mode="$3"
    set -- $(cksum "$src")
    lsum="$1"
    lbytes="$2"
    cp "$src" "$dst.new"
    set -- $(cksum "$dst.new")
    if [ "$1" != "$lsum" ] || [ "$2" != "$lbytes" ]; then
        echo "ERROR: checksum mismatch for $dst (got $1 $2, expected $lsum $lbytes)" >&2
        rm -f "$dst.new"
        exit 1
    fi
    chmod "$mode" "$dst.new"
    mv -f "$dst.new" "$dst"
    echo "    ok $dst ($1 $2)"
}

install_file() {
    if [ "$LOCAL_MODE" -eq 1 ]; then
        install_file_local "$1" "$2" "$3"
    else
        install_file_remote "$1" "$2" "$3"
    fi
}

run_target() {
    if [ "$LOCAL_MODE" -eq 1 ]; then
        /bin/sh -c "$1"
    else
        rsh "$1"
    fi
}

if [ "$LOCAL_MODE" -eq 1 ]; then
    UID_VAL="$(id -u 2>/dev/null || true)"
    if [ -z "$UID_VAL" ]; then
        UID_VAL="$(pidin -p $$ -F '%U' 2>/dev/null | sed -n '2p' | sed 's/^[ 	]*//;s/[^0-9].*$//')"
    fi
    if [ -z "$UID_VAL" ]; then
        if [ -w /var/addons ] || [ -w /var ]; then
            UID_VAL=0
        else
            UID_VAL=unknown
        fi
    fi
    if [ "$UID_VAL" != "0" ]; then
        if [ "$ELEVATED" -eq 1 ]; then
            echo "ERROR: Elevation via $SUDO_BIN did not yield uid 0 (current uid: $UID_VAL)." >&2
            exit 1
        fi
        if [ ! -x "$SUDO_BIN" ]; then
            if [ "$SKIP_SUDO" -eq 1 ]; then
                echo "ERROR: On-device installation requires root privileges (current uid: $UID_VAL) and --skip-sudo was set." >&2
                echo "Install bb10-rootd or run as root: $SUDO_BIN sh \"$SCRIPT_DIR/deploy.sh\" --local" >&2
                exit 1
            fi
            if [ -s "$APK_HOME/lib/apk/db/installed" ] && [ -x "$APK_HOME/apk" ]; then
                echo "==> apk is installed but sudo (bb10-rootd) is missing; installing bb10-rootd ..."
                "$APK_HOME/apk" add bb10-rootd
            elif [ -r "$SUDO_INSTALLER" ]; then
                echo "==> Non-root shell detected; installing minimal apk + sudo (bb10-rootd) via bundled install-sudo.sh ..."
                /bin/sh "$SUDO_INSTALLER"
            else
                echo "ERROR: On-device installation requires root privileges (current uid: $UID_VAL)." >&2
                echo "Neither $SUDO_BIN nor $SUDO_INSTALLER was found. Run as root or install bb10-rootd first." >&2
                exit 1
            fi
        fi
        if [ ! -x "$SUDO_BIN" ]; then
            echo "ERROR: $SUDO_BIN is still missing after bootstrap." >&2
            exit 1
        fi
        if ! "$SUDO_BIN" /bin/sh -c 'exit 0' >/dev/null 2>&1; then
            echo "ERROR: bb10-rootd (sudo) is installed at $SUDO_BIN, but the root daemon is not responding yet." >&2
            echo "On AutoRoot v2/v3, reboot the device once, then re-run: sh \"$SCRIPT_DIR/deploy.sh\"" >&2
            exit 1
        fi
        echo "==> Elevating to root via $SUDO_BIN ..."
        if [ "$#" -gt 0 ]; then
            exec "$SUDO_BIN" /bin/sh "$SCRIPT_DIR/deploy.sh" --local --elevated "$@"
        else
            exec "$SUDO_BIN" /bin/sh "$SCRIPT_DIR/deploy.sh" --local --elevated
        fi
    fi
    echo "==> Mode: local on-device install ($UNAME_S)"
else
    echo "==> Mode: remote SSH install -> root@${BB10_IP}"
fi

verify_local_cksums

echo "==> Checking target BlackBerry 10 device and preparing directories ..."
run_target "
    set -e
    if [ -f /etc/os-version ]; then
        osv=\$(cat /etc/os-version)
        echo \"    OS version: \$osv\"
    elif [ -f '$PKG/OSVERSION' ]; then
        osv=\$(cat '$PKG/OSVERSION')
        echo \"    existing newdroid OSVERSION: \$osv\"
    fi
    echo \"    Free space on /accounts:\"
    df -k /accounts 2>/dev/null || df -k / 2>/dev/null || true
    mkdir -p '$PKG' '$STATE' '$RD'
    # Ensure android_root can traverse /accounts/devuser to read rootdata/dex-inject.on and vmopts
    [ -d /accounts/devuser ] && chmod o+x /accounts/devuser 2>/dev/null || true
    chmod 755 '$RD' 2>/dev/null || true
    # Remove legacy digest cache directory inside /data/install (breaks BB10 AndroidConfig *.SHA1 scan)
    rm -rf /data/install/.nd-digest-cache /accounts/1000/appdata/sys.android.*/data/apdata/install/.nd-digest-cache 2>/dev/null || true
    if [ -f '$PKG/payload.zip' ] && [ ! -f '$RD/payload.zip.orig.bak' ]; then
        cp '$PKG/payload.zip' '$RD/payload.zip.orig.bak'
        echo '    backed up existing payload.zip -> $RD/payload.zip.orig.bak'
    fi
    if [ -f '$PKG/newdroid-overlay.sh' ] && [ ! -f '$RD/newdroid-overlay.sh.orig.bak' ]; then
        cp '$PKG/newdroid-overlay.sh' '$RD/newdroid-overlay.sh.orig.bak'
        echo '    backed up existing newdroid-overlay.sh -> $RD/newdroid-overlay.sh.orig.bak'
    fi
"

echo "==> Installing runtime payload and control scripts ..."
install_file "$RT_DIR/OSVERSION"           "$PKG/OSVERSION"           644
install_file "$RT_DIR/newdroid"            "$PKG/newdroid"            755
install_file "$RT_DIR/newdroid-fixdata.sh" "$PKG/newdroid-fixdata.sh" 755
install_file "$RT_DIR/newdroid-sud.sh"     "$PKG/newdroid-sud.sh"     755
install_file "$RT_DIR/newdroid-overlay.sh" "$PKG/newdroid-overlay.sh" 755
install_file "$RT_DIR/payload.zip"         "$PKG/payload.zip"         644

if run_target "[ -d '$BIN' ]"; then
    install_file "$RT_DIR/newdroid" "$BIN/newdroid" 755
fi

run_target "
    for f in '$PKG/newdroid' '$PKG/newdroid-fixdata.sh' '$PKG/newdroid-sud.sh' '$PKG/newdroid-overlay.sh' '$BIN/newdroid'; do
        [ -f \"\$f\" ] && /proc/boot/pathtrust \"!\$f\" >/dev/null 2>&1 || true
    done
"

if [ "$SKIP_VMOPTS" -eq 0 ]; then
    OLD_VMOPTS_CK1="1339510917 70"
    OLD_VMOPTS_CK2="682611364 121"
    OLD_VMOPTS_CK3="1577324310 98"
    OLD_VMOPTS_CK4="1642150572 98"
    OLD_VMOPTS_CK5="1611742543 51"
    if [ "$FORCE_VMOPTS" -eq 1 ]; then
        echo "==> Updating $RD/vmopts.local (--force-vmopts) ..."
        install_file "$RT_DIR/vmopts.local" "$RD/vmopts.local" 644
    elif run_target "[ -f '$RD/vmopts.local' ]"; then
        CUR_VM_CK="$(run_target "cksum '$RD/vmopts.local' 2>/dev/null || true")"
        CUR_VM_PAIR=""
        if [ -n "$CUR_VM_CK" ]; then
            set -- $CUR_VM_CK
            CUR_VM_PAIR="$1 $2"
        fi
        if [ "$CUR_VM_PAIR" = "$OLD_VMOPTS_CK1" ] || [ "$CUR_VM_PAIR" = "$OLD_VMOPTS_CK2" ] || [ "$CUR_VM_PAIR" = "$OLD_VMOPTS_CK3" ] || [ "$CUR_VM_PAIR" = "$OLD_VMOPTS_CK4" ] || [ "$CUR_VM_PAIR" = "$OLD_VMOPTS_CK5" ]; then
            echo "==> Upgrading previous default $RD/vmopts.local ($CUR_VM_PAIR) ..."
            install_file "$RT_DIR/vmopts.local" "$RD/vmopts.local" 644
        else
            echo "==> Keeping existing custom $RD/vmopts.local ($CUR_VM_PAIR)"
        fi
    else
        install_file "$RT_DIR/vmopts.local" "$RD/vmopts.local" 644
    fi
else
    echo "==> Skipping vmopts.local (--skip-vmopts)"
fi

if [ -f "$RT_DIR/nd-hosts-block.txt" ]; then
    if run_target "[ -f '$RD/nd-hosts-block.txt' ]"; then
        echo "==> Keeping existing $RD/nd-hosts-block.txt"
    else
        install_file "$RT_DIR/nd-hosts-block.txt" "$RD/nd-hosts-block.txt" 644
    fi
fi

if [ "$SKIP_WEBVIEW" -eq 0 ]; then
    if [ "$LOCAL_MODE" -eq 1 ]; then
        echo "==> Checking/installing Chromium WebView archive ..."
        PY=/base/usr/bin/python3.2
        TMPTAR=/tmp/nd_wv_extract_$$.py
        cat > "$TMPTAR" <<'PYEOF'
import sys, tarfile, os, shutil, zlib
src, pkg = sys.argv[1], sys.argv[2]
dst = os.path.join(pkg, "webview")
dst_sums = os.path.join(dst, "SUMS")
with tarfile.open(src, "r:gz") as tf:
    try:
        m = tf.getmember("webview/SUMS")
        arch_sums = tf.extractfile(m).read()
    except KeyError:
        arch_sums = None
    if arch_sums is not None and os.path.isfile(dst_sums):
        with open(dst_sums, "rb") as f:
            cur_sums = f.read()
        if cur_sums == arch_sums:
            print("WEBVIEW_SKIP_MATCH")
            sys.exit(0)
    newdir = os.path.join(pkg, "webview.new")
    if os.path.exists(newdir):
        shutil.rmtree(newdir)
    os.makedirs(newdir)
    tf.extractall(newdir)
wvin = os.path.join(newdir, "webview")
assert os.path.isdir(wvin), "webview dir missing in archive"
old = os.path.join(pkg, "webview.old")
if os.path.exists(old):
    shutil.rmtree(old)
if os.path.exists(dst):
    os.rename(dst, old)
os.rename(wvin, dst)
shutil.rmtree(newdir)
if os.path.exists(old):
    shutil.rmtree(old)
print("WEBVIEW_OK")
PYEOF
        /proc/boot/pathtrust "!$TMPTAR" >/dev/null 2>&1 || true
        if ! PYTHONHOME=/base/usr "$PY" -u "$TMPTAR" "$RT_DIR/webview.tar.gz" "$PKG"; then
            rm -f "$TMPTAR"
            exit 1
        fi
        rm -f "$TMPTAR"
    else
        LOCAL_WVSUMS=""
        if tar tzf "$RT_DIR/webview.tar.gz" webview/SUMS >/dev/null 2>&1; then
            LOCAL_WVSUMS="$(tar xOzf "$RT_DIR/webview.tar.gz" webview/SUMS | cksum)"
        fi
        NEED_WV=1
        if [ -n "$LOCAL_WVSUMS" ]; then
            REMOTE_WVSUMS="$(rsh "[ -f '$PKG/webview/SUMS' ] && cksum '$PKG/webview/SUMS' || true")"
            if [ -n "$REMOTE_WVSUMS" ]; then
                set -- $LOCAL_WVSUMS
                ls="$1"
                lb="$2"
                set -- $REMOTE_WVSUMS
                rs="$1"
                rb="$2"
                if [ -n "$rs" ] && [ "$ls" = "$rs" ] && [ "$lb" = "$rb" ]; then
                    echo "==> webview/SUMS already matches target; skipping webview.tar.gz upload."
                    NEED_WV=0
                fi
            fi
        fi
        if [ "$NEED_WV" -eq 1 ]; then
            echo "==> Streaming webview.tar.gz (decompressed locally into QNX tar) ..."
            gzip -dc "$RT_DIR/webview.tar.gz" | rsh "cd '$PKG' && rm -rf webview.new && mkdir -p webview.new && cd webview.new && tar xf - && cd '$PKG' && if [ -d webview.new/webview ]; then rm -rf webview && mv webview.new/webview webview && rmdir webview.new; else echo 'ERROR: webview dir missing in archive' >&2; exit 1; fi"
            echo "    webview ok"
        fi
    fi
else
    echo "==> Skipping webview (--skip-webview)"
fi

echo "==> Installing boot hook ..."
run_target "
    if [ -d '$BOOTD_ROOT' ]; then
        BOOTD='$BOOTD_ROOT/boot.d'
        mkdir -p \"\$BOOTD\"
        cat > \"\$BOOTD/50-newdroid.sh.new\" <<'HOOKEOF'
#!/bin/sh
# Boot hook for Android 6 runtime (bb10-newdroid) via bb10-rootd boot.d.
OV=/accounts/1000/shared/misc/apk/var/lib/newdroid/newdroid-overlay.sh
[ -r \"\$OV\" ] || exit 0
[ -f /accounts/1000/shared/misc/apk/var/lib/newdroid-state/enabled ] || exit 0
L=/dev/shmem/nd-boot.lock
( set -C; echo \$\$ > \"\$L\" ) 2>/dev/null || exit 0
LOG=/accounts/devuser/rootdata/newdroid-boot.log
[ -f \"\$LOG.1\" ] && mv -f \"\$LOG.1\" \"\$LOG.2\" 2>/dev/null || true
[ -f \"\$LOG\" ] && mv -f \"\$LOG\" \"\$LOG.1\" 2>/dev/null || true
/bin/on -d /bin/sh -c \"trap '' HUP; /bin/sh -s boot < '\$OV' >'\$LOG' 2>&1\" </dev/null >/dev/null 2>&1
HOOKEOF
        chmod 775 \"\$BOOTD/50-newdroid.sh.new\"
        mv -f \"\$BOOTD/50-newdroid.sh.new\" \"\$BOOTD/50-newdroid.sh\"
        /proc/boot/pathtrust \"!\$BOOTD/50-newdroid.sh\" >/dev/null 2>&1 || true
        echo \"    installed boot hook \$BOOTD/50-newdroid.sh\"
    elif [ -d /var/addons ] || [ -d /var/rootdata ]; then
        ADDON_BOOT=/var/addons/bb10-newdroid/init
        mkdir -p \"\$ADDON_BOOT\"
        cat > \"\$ADDON_BOOT/start.sh.new\" <<'HOOKEOF'
#!/bin/sh
# Boot hook for Android 6 runtime (bb10-newdroid) via AutoRoot /var/addons.
/bin/on -d /bin/sh -c 'trap \"\" HUP; L=/dev/shmem/nd-boot.lock; ( set -C; echo \$\$ > \"\$L\" ) 2>/dev/null || exit 0; OV=/accounts/1000/shared/misc/apk/var/lib/newdroid/newdroid-overlay.sh; EN=/accounts/1000/shared/misc/apk/var/lib/newdroid-state/enabled; sleep 5; i=0; while [ \$i -lt 30 ] && [ ! -r \"\$OV\" ]; do sleep 2; i=\$((i + 1)); done; [ -r \"\$OV\" ] && [ -f \"\$EN\" ] || exit 0; LOG=/accounts/devuser/rootdata/newdroid-boot.log; [ -f \"\$LOG.1\" ] && mv -f \"\$LOG.1\" \"\$LOG.2\" 2>/dev/null || true; [ -f \"\$LOG\" ] && mv -f \"\$LOG\" \"\$LOG.1\" 2>/dev/null || true; /bin/sh -s boot < \"\$OV\" >\"\$LOG\" 2>&1' </dev/null >/dev/null 2>&1
HOOKEOF
        echo 'start.sh:0:0:0755' > \"\$ADDON_BOOT/perms\"
        chmod 755 \"\$ADDON_BOOT/start.sh.new\"
        mv -f \"\$ADDON_BOOT/start.sh.new\" \"\$ADDON_BOOT/start.sh\"
        /proc/boot/pathtrust \"!\$ADDON_BOOT/start.sh\" >/dev/null 2>&1 || true
        echo \"    installed fallback boot hook \$ADDON_BOOT/start.sh\"
    else
        echo '    neither bb10-rootd nor AutoRoot (/var/addons, /var/rootdata) found; skipping boot hook'
    fi
"

if [ "$WEBVIEW_HW" -eq 1 ]; then
    echo "==> Configuring Chromium WebView drawing mode: GPU (hw on) ..."
    WV_MODE=on
else
    echo "==> Configuring Chromium WebView drawing mode: software (hw off) ..."
    WV_MODE=off
fi
run_target "/bin/sh -s webview hw $WV_MODE < '$PKG/newdroid-overlay.sh' || true"

echo "==> Enabling Android 6 runtime and running newdroid-overlay.sh install ..."
run_target "
    mkdir -p '$STATE'
    : > '$STATE/enabled'
    /bin/sh -s install < '$PKG/newdroid-overlay.sh'
"

# Ensure the requested WebView mode is set even if data_prep created the directory during install
run_target "/bin/sh -s webview hw $WV_MODE < '$PKG/newdroid-overlay.sh' || true"

# Start event-driven daemons AFTER newdroid-overlay.sh install finishes so they attach
# to the live /pps/services/android/status node (not the unlinked pre-restart inode).
if [ "$SKIP_REAPER" -eq 0 ]; then
    run_target "mkdir -p '$REAPER_DIR'"
    install_file "$RT_DIR/subproc-reaper.sh" "$REAPER_DIR/start.sh" 755
    run_target "/proc/boot/pathtrust '!$REAPER_DIR/start.sh' >/dev/null 2>&1 || true; /bin/sh '$REAPER_DIR/start.sh'"
    echo "    nd-subproc-reaper started"
else
    echo "==> Skipping nd-subproc-reaper (--skip-reaper)"
fi

if [ "$SKIP_POWERSAVE" -eq 0 ]; then
    run_target "mkdir -p '$POWERSAVE_DIR' /var/addons/bb10-powersave/data"
    install_file "$RT_DIR/bb10-powersave.sh" "$POWERSAVE_DIR/start.sh" 755
    run_target "/proc/boot/pathtrust '!$POWERSAVE_DIR/start.sh' >/dev/null 2>&1 || true; /bin/sh '$POWERSAVE_DIR/start.sh'"
    echo "    bb10-powersave started"
else
    echo "==> Skipping bb10-powersave (--skip-powersave)"
fi

echo "==> Verification:"
run_target "
    echo '--- status ---'
    /bin/sh -s status < '$PKG/newdroid-overlay.sh'
    echo '--- webview status ---'
    /bin/sh -s webview status < '$PKG/newdroid-overlay.sh'
    echo '--- sysctl ---'
    sysctl net.inet6.ip6.v6only 2>/dev/null || true
    echo '--- libdexinj & libandroidloader cksum ---'
    cksum /system/lib/libdexinj.so /system/native/lib/libdexinj.so /system/lib/libandroidloader.so 2>/dev/null || true
    echo '--- dexinject ---'
    grep 'dex-inject done' /tmp/dexinject.log 2>/dev/null | tail -n 3 || true
    echo '--- perms & boot hook ---'
    ls -ld /accounts/devuser '$BOOTD_ROOT/boot.d/50-newdroid.sh' /var/addons/bb10-newdroid/init/start.sh 2>/dev/null || true
    echo '--- addons ---'
    [ -f /tmp/nd-subproc-reaper.pid ] && echo \"nd-subproc-reaper pid=\$(cat /tmp/nd-subproc-reaper.pid)\" || true
    [ -f /tmp/bb10-powersave.pid ] && echo \"bb10-powersave pid=\$(cat /tmp/bb10-powersave.pid)\" || true
    echo '--- density & hwui ---'
    grep -E '^ro\.(sf\.lcd_density|hwui\.)' /system/build.cfg 2>/dev/null || true
    echo '--- bundled-ssl cache ---'
    ls -d '$RD/nd-appssl-cache'/* 2>/dev/null || echo '(none yet; isolated automatically on app install)'
"

echo "==> Done."
