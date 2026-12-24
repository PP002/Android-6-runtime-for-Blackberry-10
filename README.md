# Android 6 runtime for BlackBerry 10

Patched Android 6.0 (API 23) runtime overlay for **rooted BlackBerry 10 OS `10.3.3.3216`**, built on top of `bb10-newdroid` (`r350`) with additional compatibility fixes for VoIP voice/video calls, front/rear camera orientation, and dual-stack networking. Contains only patched Android 6 runtime files; no third-party app files are included or modified.

> **Credits**
> - Root on BlackBerry 10: **AutoRoot** by Oleksandr ([bb10.root.sx](https://bb10.root.sx/))
> - Android 6 runtime (`bb10-newdroid`): **Rubus** ([rubus.whytofly.de](https://rubus.whytofly.de/))

## Source Code & Patches (Review / Upstream Merge)

Full source code, unified diffs against upstream `bb10-newdroid` (`r350` / `IMGVER=34`), and reproducible native patch scripts are included for review:

- [`PATCHES.md`](PATCHES.md) — maintainer review guide separating **general Android 6 runtime fixes** (recommended for upstream) from **device-/app-specific workarounds** (optional)
- [`src/`](src/) — new runtime class source (`NdImageReaderGl.java` and exact compiled `NdImageReaderGl.smali`)
- [`patches/overlay/newdroid-overlay.sh.patch`](patches/overlay/newdroid-overlay.sh.patch) — unified diff for `newdroid-overlay.sh`
- [`patches/smali/`](patches/smali/) — unified smali diffs for `core.jar`, `framework.jar`, `services.jar`, `framework-newdroid23-full.jar` (`ImageReader.smali`), and `newdroid23-classes-stable.txt`
- [`patches/native/`](patches/native/) — reproducible `libdexinj.so` ARM Thumb patcher (`patch_libdexinj.py`), `libdvm.so` thread auto-detach patch (`dvm-detach.bytes` + `dvm-detach.md`), and `emutls_lock` fix (`emutls-lock.md`)

## Requirements

- Rooted BlackBerry 10 phone running **OS `10.3.3.3216`**
- Root SSH access enabled
- At least ~280 MB free storage on `/accounts`

## What's in `runtime/`

- `payload.zip` — patched `bb10-newdroid` runtime payload (`v12`):
  - `core.jar`: thread-scoped, one-shot `ByteBuffer.allocateDirect` reuse pool (`ndEnterPool` / `ndExitPool`, disabled by default, no `<clinit>`) to eliminate per-frame Dalvik `GC_FOR_ALLOC` freezes during video calls
  - `framework.jar`:
    - `android.hardware.Camera`: front/rear camera orientation handling for VoIP video calls
    - `android.media.MediaCodec`: software video-encode compatibility path so front and rear cameras reliably route through `NdImageReaderGl` after reboots
  - `framework-newdroid23-full.jar` (Layer 1):
    - `android.media.ImageReader` + `android.media.NdImageReaderGl`: GLES2/EGL14 Pbuffer readback consumer with buffer pooling, 60 ms pacing, `latchedVoipMode` (prevents stale `Camera.release()` from resetting orientation during mic/speaker toggles), and `uvBuf180` applied only to the front camera (`mode == 2`)
- `newdroid-overlay.sh` — patched overlay script (disables legacy square-only camera quirk and sets `net.inet6.ip6.v6only=0` for dual-stack IPv4/IPv6 VoIP calls)
- `webview.tar.gz` — bundled Chromium WebView payload (`nd-cwebview`)
- `OSVERSION`, `newdroid`, `newdroid-fixdata.sh`, `newdroid-sud.sh` — runtime control files
- `CKSUMS.txt` — POSIX `cksum` checksums for every file in `runtime/`

## Quick Deploy (`deploy.sh`)

Deploy to another rooted BB10 device over root SSH (uses only `cat` + `tar` + `sh` on the phone — no `scp`, `rsync`, or on-device `gzip` needed):

```sh
git clone https://github.com/PP002/Android-6-runtime-for-Blackberry-10.git
cd Android-6-runtime-for-Blackberry-10
chmod +x deploy.sh

# With SSH key
./deploy.sh <BB10_IP> /path/to/your_ssh_key

# Or with password prompt
./deploy.sh <BB10_IP>

# Skip WebView if the target already has the matching webview/SUMS
./deploy.sh <BB10_IP> /path/to/your_ssh_key --skip-webview
```

The script automatically:
1. Backs up any existing `payload.zip` and `newdroid-overlay.sh` to `/accounts/devuser/rootdata/*.orig.bak`
2. Streams every file with `cat | ssh` and verifies `cksum` before atomic `mv`
3. Streams and unpacks `webview.tar.gz` (decompressed on your computer into QNX `tar xf -`) unless skipped or already matching
4. Marks the runtime enabled and runs `sh /accounts/1000/shared/misc/apk/var/lib/newdroid/newdroid-overlay.sh install`
5. Prints status, `net.inet6.ip6.v6only`, and `/tmp/dexinject.log` verification

## Manual `cat` + `sh` Deployment (via root SSH)

If you prefer running the commands directly:

```sh
SSH_OPTS="-C -o KexAlgorithms=+diffie-hellman-group14-sha1 -o Ciphers=aes128-ctr -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedKeyTypes=+ssh-rsa -o MACs=+hmac-sha1,hmac-md5"
IP=<BB10_IP>
KEY="-i /path/to/your_ssh_key -o IdentitiesOnly=yes"
PKG=/accounts/1000/shared/misc/apk/var/lib/newdroid

ssh $SSH_OPTS $KEY root@$IP "mkdir -p $PKG /accounts/1000/shared/misc/apk/var/lib/newdroid-state"

for f in OSVERSION newdroid newdroid-fixdata.sh newdroid-sud.sh newdroid-overlay.sh payload.zip; do
  cat "runtime/$f" | ssh $SSH_OPTS $KEY root@$IP "cat > $PKG/$f.new && mv $PKG/$f.new $PKG/$f"
done

ssh $SSH_OPTS $KEY root@$IP "chmod 755 $PKG/newdroid $PKG/newdroid-fixdata.sh $PKG/newdroid-sud.sh $PKG/newdroid-overlay.sh"

# Stream WebView (decompress locally so QNX only needs tar)
gzip -dc runtime/webview.tar.gz | ssh $SSH_OPTS $KEY root@$IP "cd $PKG && tar xf -"

# Enable and install (rebuilds image & dexopts apps, ~3-5 minutes)
ssh $SSH_OPTS $KEY root@$IP ": > /accounts/1000/shared/misc/apk/var/lib/newdroid-state/enabled && sh $PKG/newdroid-overlay.sh install"

# Verify
ssh $SSH_OPTS $KEY root@$IP "sh $PKG/newdroid-overlay.sh status && sysctl net.inet6.ip6.v6only && grep 'dex-inject done' /tmp/dexinject.log"
```

## Notes

- After a reboot, wait for the **"Android 6 runtime: Ready"** notification (plus ~15–30 seconds) before opening heavy Android apps.
- Tested on **BlackBerry Passport** (`10.3.3.3216`). Other BB10 models (`Q5`, `Q10`, `Classic`, `Z10`, `Z30`, `Leap`) are untested with these runtime patches.
- Keep your device backed up before modifying system runtime overlays.
