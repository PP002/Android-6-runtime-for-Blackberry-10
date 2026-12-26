#!/bin/sh
# On-device installer for the merged Android 6 runtime package (v13, OS 10.3.3.3216).
# Run as root on a rooted BlackBerry 10 device from inside the unpacked package directory:
#   sh install-on-device.sh [--skip-webview] [--skip-reaper] [--skip-vmopts]

set -e

SKIP_WEBVIEW=0
SKIP_REAPER=0
SKIP_VMOPTS=0

for arg in "$@"; do
    case "$arg" in
        --skip-webview) SKIP_WEBVIEW=1 ;;
        --skip-reaper)  SKIP_REAPER=1 ;;
        --skip-vmopts)  SKIP_VMOPTS=1 ;;
        -h|--help)
            echo "Usage: sh install-on-device.sh [--skip-webview] [--skip-reaper] [--skip-vmopts]"
            exit 0
            ;;
        *)
            echo "ERROR: Unknown option: $arg" >&2
            exit 1
            ;;
    esac
done

PKG=/accounts/1000/shared/misc/apk/var/lib/newdroid
STATE=/accounts/1000/shared/misc/apk/var/lib/newdroid-state
BIN=/accounts/1000/shared/misc/apk/usr/bin
RD=/accounts/devuser/rootdata
REAPER_DIR=/var/addons/nd-subproc-reaper/init
RT_DIR=./runtime

[ -d "$RT_DIR" ] || { echo "ERROR: Run this script from the unpacked package root (missing ./runtime)." >&2; exit 1; }
[ -f "$RT_DIR/CKSUMS.txt" ] || { echo "ERROR: Missing $RT_DIR/CKSUMS.txt" >&2; exit 1; }

echo "==> Verifying package checksums ..."
while read -r c_exp s_exp fname; do
    [ -n "$fname" ] || continue
    if [ "$fname" = "webview.tar.gz" ] && [ "$SKIP_WEBVIEW" = "1" ]; then
        continue
    fi
    if [ "$fname" = "subproc-reaper.sh" ] && [ "$SKIP_REAPER" = "1" ]; then
        continue
    fi
    if [ "$fname" = "vmopts.local" ] && [ "$SKIP_VMOPTS" = "1" ]; then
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

echo "==> Backing up any existing runtime files ..."
mkdir -p "$PKG" "$STATE" "$RD"
if [ -f "$PKG/payload.zip" ] && [ ! -f "$RD/payload.zip.orig.bak" ]; then
    cp "$PKG/payload.zip" "$RD/payload.zip.orig.bak"
    echo "    saved $RD/payload.zip.orig.bak"
fi
if [ -f "$PKG/newdroid-overlay.sh" ] && [ ! -f "$RD/newdroid-overlay.sh.orig.bak" ]; then
    cp "$PKG/newdroid-overlay.sh" "$RD/newdroid-overlay.sh.orig.bak"
    echo "    saved $RD/newdroid-overlay.sh.orig.bak"
fi

install_one() {
    src="$1"
    dst="$2"
    mode="$3"
    cp "$src" "$dst.new"
    chmod "$mode" "$dst.new"
    mv -f "$dst.new" "$dst"
}

echo "==> Installing runtime payload and control scripts ..."
install_one "$RT_DIR/OSVERSION"           "$PKG/OSVERSION"           644
install_one "$RT_DIR/newdroid"            "$PKG/newdroid"            755
install_one "$RT_DIR/newdroid-fixdata.sh" "$PKG/newdroid-fixdata.sh" 755
install_one "$RT_DIR/newdroid-sud.sh"     "$PKG/newdroid-sud.sh"     755
install_one "$RT_DIR/newdroid-overlay.sh" "$PKG/newdroid-overlay.sh" 755
install_one "$RT_DIR/payload.zip"         "$PKG/payload.zip"         644

if [ -d "$BIN" ]; then
    install_one "$RT_DIR/newdroid" "$BIN/newdroid" 755
fi

if [ "$SKIP_VMOPTS" = "0" ]; then
    if [ ! -f "$RD/vmopts.local" ]; then
        install_one "$RT_DIR/vmopts.local" "$RD/vmopts.local" 644
        echo "    installed $RD/vmopts.local"
    else
        echo "    kept existing $RD/vmopts.local"
    fi
fi

if [ "$SKIP_REAPER" = "0" ]; then
    mkdir -p "$REAPER_DIR"
    install_one "$RT_DIR/subproc-reaper.sh" "$REAPER_DIR/start.sh" 755
    /proc/boot/pathtrust "!$REAPER_DIR/start.sh" >/dev/null 2>&1 || true
    /bin/sh "$REAPER_DIR/start.sh"
    echo "    installed and started nd-subproc-reaper"
fi

if [ "$SKIP_WEBVIEW" = "0" ] && [ -f "$RT_DIR/webview.tar.gz" ]; then
    echo "==> Installing Chromium WebView archive ..."
    PY=/base/usr/bin/python3.2
    TMPTAR=/tmp/nd_wv_extract_$$.py
    cat > "$TMPTAR" <<'PYEOF'
import sys, tarfile, os, shutil
src, pkg = sys.argv[1], sys.argv[2]
newdir = os.path.join(pkg, "webview.new")
if os.path.exists(newdir):
    shutil.rmtree(newdir)
os.makedirs(newdir)
with tarfile.open(src, "r:gz") as tf:
    tf.extractall(newdir)
wvin = os.path.join(newdir, "webview")
assert os.path.isdir(wvin), "webview dir missing in archive"
dst = os.path.join(pkg, "webview")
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
    PYTHONHOME=/base/usr "$PY" -u "$TMPTAR" "$RT_DIR/webview.tar.gz" "$PKG"
    rm -f "$TMPTAR"
fi

echo "==> Enabling Android 6 runtime and running newdroid-overlay.sh install ..."
: > "$STATE/enabled"
/bin/sh "$PKG/newdroid-overlay.sh" install

echo "==> Verification:"
/bin/sh "$PKG/newdroid-overlay.sh" status
sysctl net.inet6.ip6.v6only 2>/dev/null || true
cksum /system/lib/libdexinj.so /system/native/lib/libdexinj.so 2>/dev/null || true
[ -f /tmp/nd-subproc-reaper.pid ] && echo "nd-subproc-reaper pid=$(cat /tmp/nd-subproc-reaper.pid)"
echo "==> Done."
