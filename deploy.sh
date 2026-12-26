#!/usr/bin/env bash
set -euo pipefail

# Deploy merged Android 6 runtime (v13, bb10-newdroid, OS 10.3.3.3216) to a rooted
# BlackBerry 10 device over root SSH using only cat + tar + sh (no scp/rsync/gzip
# required on the QNX device).

usage() {
    cat <<'EOF'
Usage:
  ./deploy.sh <BB10_IP> [SSH_KEY] [--skip-webview] [--skip-reaper] [--skip-vmopts]

Examples:
  ./deploy.sh 192.168.0.199
  ./deploy.sh 192.168.0.199 ~/.ssh/bb10_key
  ./deploy.sh 192.168.0.199 ~/.ssh/bb10_key --skip-webview

Options:
  --skip-webview   Skip uploading webview.tar.gz (if already installed with matching SUMS)
  --skip-reaper    Skip installing/starting the idle sub-process reclaimer addon
  --skip-vmopts    Skip installing vmopts.local Dalvik heap headroom tuning
EOF
    exit 1
}

[ $# -ge 1 ] || usage

BB10_IP=""
SSH_KEY=""
SKIP_WEBVIEW=0
SKIP_REAPER=0
SKIP_VMOPTS=0

for arg in "$@"; do
    case "$arg" in
        -h|--help) usage ;;
        --skip-webview) SKIP_WEBVIEW=1 ;;
        --skip-reaper)  SKIP_REAPER=1 ;;
        --skip-vmopts)  SKIP_VMOPTS=1 ;;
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

[ -n "$BB10_IP" ] || usage

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
RT_DIR="$SCRIPT_DIR/runtime"

for req in OSVERSION newdroid newdroid-fixdata.sh newdroid-sud.sh newdroid-overlay.sh payload.zip; do
    [ -f "$RT_DIR/$req" ] || { echo "ERROR: Missing $RT_DIR/$req" >&2; exit 1; }
done
if [ "$SKIP_WEBVIEW" -eq 0 ] && [ ! -f "$RT_DIR/webview.tar.gz" ]; then
    echo "ERROR: Missing $RT_DIR/webview.tar.gz (or pass --skip-webview)" >&2
    exit 1
fi
if [ "$SKIP_REAPER" -eq 0 ] && [ ! -f "$RT_DIR/subproc-reaper.sh" ]; then
    echo "ERROR: Missing $RT_DIR/subproc-reaper.sh (or pass --skip-reaper)" >&2
    exit 1
fi
if [ "$SKIP_VMOPTS" -eq 0 ] && [ ! -f "$RT_DIR/vmopts.local" ]; then
    echo "ERROR: Missing $RT_DIR/vmopts.local (or pass --skip-vmopts)" >&2
    exit 1
fi

SSH_OPTS=(
    -C
    -o KexAlgorithms=+diffie-hellman-group14-sha1
    -o Ciphers=aes128-ctr
    -o HostKeyAlgorithms=+ssh-rsa
    -o PubkeyAcceptedKeyTypes=+ssh-rsa
    -o MACs=+hmac-sha1,hmac-md5
    -o ConnectTimeout=20
    -o ServerAliveInterval=15
    -o ServerAliveCountMax=6
)
if [ -n "$SSH_KEY" ]; then
    SSH_OPTS+=(-i "$SSH_KEY" -o IdentitiesOnly=yes)
fi

REMOTE_PKG="/accounts/1000/shared/misc/apk/var/lib/newdroid"
REMOTE_STATE="/accounts/1000/shared/misc/apk/var/lib/newdroid-state"
REMOTE_BIN="/accounts/1000/shared/misc/apk/usr/bin"
REMOTE_BAK="/accounts/devuser/rootdata"
REMOTE_REAPER="/var/addons/nd-subproc-reaper/init"

rsh() {
    ssh "${SSH_OPTS[@]}" "root@${BB10_IP}" "$@"
}

upload_file() {
    local local_path="$1"
    local remote_path="$2"
    local mode="${3:-644}"
    local lsum lbytes
    read -r lsum lbytes _ < <(cksum "$local_path")
    echo "==> Uploading $(basename "$local_path") ($lbytes bytes) -> $remote_path"
    cat "$local_path" | rsh "
        cat > '$remote_path.new' || exit 1
        set -- \$(cksum '$remote_path.new')
        if [ \"\$1\" != '$lsum' ] || [ \"\$2\" != '$lbytes' ]; then
            echo \"ERROR: checksum mismatch for $remote_path (got \$1 \$2, expected $lsum $lbytes)\" >&2
            rm -f '$remote_path.new'
            exit 1
        fi
        chmod $mode '$remote_path.new'
        mv -f '$remote_path.new' '$remote_path'
        echo \"    ok (\$1 \$2)\"
    "
}

echo "==> Checking target BlackBerry 10 device ($BB10_IP) ..."
rsh "
    set -e
    if [ -f /etc/os-version ]; then
        osv=\$(cat /etc/os-version)
        echo \"    OS version: \$osv\"
    elif [ -f '$REMOTE_PKG/OSVERSION' ]; then
        osv=\$(cat '$REMOTE_PKG/OSVERSION')
        echo \"    existing newdroid OSVERSION: \$osv\"
    fi
    echo \"    Free space on /accounts:\"
    df -k /accounts 2>/dev/null || df -k / 2>/dev/null || true
    mkdir -p '$REMOTE_PKG' '$REMOTE_STATE' '$REMOTE_BAK'
    if [ -f '$REMOTE_PKG/payload.zip' ] && [ ! -f '$REMOTE_BAK/payload.zip.orig.bak' ]; then
        cp '$REMOTE_PKG/payload.zip' '$REMOTE_BAK/payload.zip.orig.bak'
        echo '    backed up existing payload.zip -> $REMOTE_BAK/payload.zip.orig.bak'
    fi
    if [ -f '$REMOTE_PKG/newdroid-overlay.sh' ] && [ ! -f '$REMOTE_BAK/newdroid-overlay.sh.orig.bak' ]; then
        cp '$REMOTE_PKG/newdroid-overlay.sh' '$REMOTE_BAK/newdroid-overlay.sh.orig.bak'
        echo '    backed up existing newdroid-overlay.sh -> $REMOTE_BAK/newdroid-overlay.sh.orig.bak'
    fi
"

upload_file "$RT_DIR/OSVERSION"           "$REMOTE_PKG/OSVERSION"           644
upload_file "$RT_DIR/newdroid"            "$REMOTE_PKG/newdroid"            755
upload_file "$RT_DIR/newdroid-fixdata.sh" "$REMOTE_PKG/newdroid-fixdata.sh" 755
upload_file "$RT_DIR/newdroid-sud.sh"     "$REMOTE_PKG/newdroid-sud.sh"     755
upload_file "$RT_DIR/newdroid-overlay.sh" "$REMOTE_PKG/newdroid-overlay.sh" 755
upload_file "$RT_DIR/payload.zip"         "$REMOTE_PKG/payload.zip"         644

# Mirror the CLI helper if the apk bin directory exists
if rsh "[ -d '$REMOTE_BIN' ]"; then
    upload_file "$RT_DIR/newdroid" "$REMOTE_BIN/newdroid" 755
fi

# Install Dalvik heap headroom tuning if not already customized
if [ "$SKIP_VMOPTS" -eq 0 ]; then
    if rsh "[ -f '$REMOTE_BAK/vmopts.local' ]"; then
        echo "==> Keeping existing $REMOTE_BAK/vmopts.local"
    else
        upload_file "$RT_DIR/vmopts.local" "$REMOTE_BAK/vmopts.local" 644
    fi
else
    echo "==> Skipping vmopts.local (--skip-vmopts)"
fi

# Upload Chromium WebView payload (decompressed locally so QNX only needs tar)
if [ "$SKIP_WEBVIEW" -eq 0 ]; then
    LOCAL_WVSUMS=""
    if tar tzf "$RT_DIR/webview.tar.gz" webview/SUMS >/dev/null 2>&1; then
        LOCAL_WVSUMS="$(tar xOzf "$RT_DIR/webview.tar.gz" webview/SUMS | cksum)"
    fi
    NEED_WV=1
    if [ -n "$LOCAL_WVSUMS" ]; then
        REMOTE_WVSUMS="$(rsh "[ -f '$REMOTE_PKG/webview/SUMS' ] && cksum '$REMOTE_PKG/webview/SUMS' || true")"
        read -r ls lb _ <<< "$LOCAL_WVSUMS"
        read -r rs rb _ <<< "$REMOTE_WVSUMS"
        if [ -n "$rs" ] && [ "$ls" = "$rs" ] && [ "$lb" = "$rb" ]; then
            echo "==> webview/SUMS already matches target; skipping webview.tar.gz upload."
            NEED_WV=0
        fi
    fi
    if [ "$NEED_WV" -eq 1 ]; then
        echo "==> Streaming webview.tar.gz (decompressed locally into QNX tar) ..."
        gzip -dc "$RT_DIR/webview.tar.gz" | rsh "cd '$REMOTE_PKG' && rm -rf webview.new && mkdir -p webview.new && cd webview.new && tar xf - && cd '$REMOTE_PKG' && if [ -d webview.new/webview ]; then rm -rf webview && mv webview.new/webview webview && rmdir webview.new; else echo 'ERROR: webview dir missing in archive' >&2; exit 1; fi"
        echo "    webview ok"
    fi
else
    echo "==> Skipping webview (--skip-webview)"
fi

# Install and start idle sub-process reclaimer addon
if [ "$SKIP_REAPER" -eq 0 ]; then
    rsh "mkdir -p '$REMOTE_REAPER'"
    upload_file "$RT_DIR/subproc-reaper.sh" "$REMOTE_REAPER/start.sh" 755
    rsh "/proc/boot/pathtrust '!$REMOTE_REAPER/start.sh' >/dev/null 2>&1 || true; /bin/sh '$REMOTE_REAPER/start.sh'"
    echo "    nd-subproc-reaper started"
else
    echo "==> Skipping nd-subproc-reaper (--skip-reaper)"
fi

echo "==> Enabling Android 6 runtime and running newdroid-overlay.sh install ..."
rsh "
    mkdir -p '$REMOTE_STATE'
    : > '$REMOTE_STATE/enabled'
    sh '$REMOTE_PKG/newdroid-overlay.sh' install
"

echo "==> Verifying installation ..."
rsh "
    echo '--- status ---'
    sh '$REMOTE_PKG/newdroid-overlay.sh' status
    echo '--- sysctl ---'
    sysctl net.inet6.ip6.v6only 2>/dev/null || true
    echo '--- libdexinj cksum ---'
    cksum /system/lib/libdexinj.so /system/native/lib/libdexinj.so 2>/dev/null || true
    echo '--- dexinject ---'
    grep 'dex-inject done' /tmp/dexinject.log 2>/dev/null | tail -n 3 || true
    echo '--- reaper ---'
    [ -f /tmp/nd-subproc-reaper.pid ] && echo \"nd-subproc-reaper pid=\$(cat /tmp/nd-subproc-reaper.pid)\" || true
"

echo "==> Done."
