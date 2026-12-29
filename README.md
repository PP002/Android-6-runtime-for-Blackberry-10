# Android 6 runtime for BlackBerry 10

Merged, patched Android 6.0 (API 23) runtime package (`v13`) for **rooted BlackBerry 10 OS `10.3.3.3216`**, built on top of `bb10-newdroid` (`r350`). Combines all runtime fixes into a single portable package for easy installation on other BB10 devices. Contains only patched Android 6 runtime files; no third-party app files are included or modified.

> **Note**: This GitHub repository tracks **source code, unified patches, and installer/daemon scripts only**. Release `.tar.gz` bundles and updated binary blobs (`runtime/payload.zip`, `runtime/webview.tar.gz`) are not pushed to GitHub (`patches/native/patch_libdexinj_v42.py` reproduces `libdexinj.so` `v4.2`, `cksum 2224307546 479232`, byte-for-byte).

> **Credits**
> - Root on BlackBerry 10: **AutoRoot** by Oleksandr ([bb10.root.sx](https://bb10.root.sx/))
> - Android 6 runtime (`bb10-newdroid`): **Rubus** ([rubus.whytofly.de](https://rubus.whytofly.de/))

## What's Included in `v13`

- **All `v12` fixes**:
  - `libdvm.so` native thread auto-detach (`dvm-detach.bytes`)
  - `libdexinj.so` QNX `_fork` vs `dlopen` AB-BA deadlock fix
  - GCC `emutls_lock` static initializer fix (`c.so`, `cx.so`, `libzz.so`)
  - Dual-stack IPv4/IPv6 sockets (`net.inet6.ip6.v6only=0`)
  - `core.jar` API 23 `DexPathList` / `JarURLConnectionImpl` + opt-in direct `ByteBuffer` pool
  - `framework.jar` / `services.jar` API 21–23 compatibility additions + camera orientation & software encoder fallback
  - `framework-newdroid23-full.jar`: GLES2/EGL14 `ImageReader` readback consumer (`NdImageReaderGl`)
  - `lib/hw/camera.default.so` square-screen quirk opt-out
- **New in `v13`**:
  - `libdexinj.so` **`v4.2`** (`cksum 2224307546 479232`):
    - `DT_NEEDED` BFS fallback in `libandroidloader.so` `linker_dlsym`
    - `_msize` -> QNX `libc.so.3` `_msize` bridge (fixes V8 allocator crashes)
    - `getrlimit64` infinity normalization (`0xFFFFFFFFFFFFFFFD` -> `~0ull`, fixes libuv/Node `-4096-byte stack` aborts)
    - `__open` / `__openat` Linux open-flag sanitization (`0x000fffc3`, maps `__O_SYNC` -> `O_DSYNC`, fixes `EINVAL` on media/file opens in `libchost.so`)
  - `newdroid-overlay.sh`: event-driven `gidwatch` LCD-sleep optimization (zero polling when the display is off)
  - `newdroid-overlay.sh` (`app_ssl_isolate` + `app_ssl_watch`): automatic ELF `.dynstr`-only SONAME isolation (`libcrypto.so` -> `libndcrpt.so`, `libssl.so` -> `libnds.so`) for apps that bundle their own OpenSSL/BoringSSL, preventing pre-Android-7 namespace collisions with `/system/lib/` OpenSSL 1.0.2u. Restores pristine libraries from the APK if leftover manual patches exist, never touches non-ELF metadata or `.rodata`, caches under `/accounts/devuser/rootdata/nd-appssl-cache`, and re-applies automatically after boot scans and app installs (`packages.list` watcher; opt-out via `/accounts/devuser/rootdata/nd-no-appssl`)
  - `vmopts.local`: tuned Dalvik heap headroom and JIT threshold (`-Xms12m`, `HeapMinFree=4m`, `HeapMaxFree=16m`, `HeapTargetUtilization=0.65`, `-Xjitthreshold:1000`; explicit GC enabled so native Bitmap/EGL buffers finalize promptly)
  - `subproc-reaper.sh`: event-driven idle sub-process reclaimer daemon (blocks on QNX PPS with 0% standby CPU; keeps 1 warm sub-process in foreground while free RAM ≥ 700 MB to avoid respawn churn and skips `dumpsys` polling when ≤ 1 match)
  - `bb10-powersave.sh`: event-driven standby powersave daemon (auto-detects Broadcom `wl_bcm_dhd`/`bcm0` for screen-off multicast filters and `PM 2`/`bcn_li_dtim 3`/`pm2_sleep_ret 50` tuning, stops unused legacy daemons, and safely trims configured idle main processes after 5 min of screen-off only when CPU-idle over 2 s, keeping `:push` alive and guarding active calls/audio)
  - `services.jar` (`NdDigestCache`): in-memory + persistent `/data/system/nd-digest-cache` APK SHA-1 cache keyed by path, size, and mtime (eliminates 12+ s re-hashing on every app launch/card re-open)
  - `services.jar` (`WindowManagerService`): default window/transition/animator scales lowered from `1.0f` to `0.5f` (still overridden by `Settings.Global`)
  - `services.jar` (`LocalDisplayAdapter`): honors `ro.sf.lcd_density` (`120..640`) and defaults to `400 dpi` on `>= 1440×1440` screens (customizable via `/accounts/devuser/rootdata/nd-density`, opt-out via `nd-stock-density`)
  - `framework.jar` (`Resources`): returns `1px` floor for `status_bar_height` (`0x0105000c`) to application UIDs (`>= 10000`) while keeping `0` for system processes
  - `framework-newdroid23-full.jar` (`TransitionInflater`): handles `android.R.transition.*` (`0x010fXXXX`) IDs programmatically so they do not collide with stock Android 4.3 `res/xml/*` resources (fixing `Unknown scene name: words` crashes when inflating `android.R.transition.fade` etc.)
  - `newdroid-overlay.sh` (`IMGVER=38`): RAM-aware `ro.hwui.*` caches (3 GB vs 2 GB profiles), `ro.sf.lcd_density`, and `vmopts.local` regex allowing `+` and `,`

## Source Code & Patches (Review / Upstream Merge)

- [`PATCHES.md`](PATCHES.md) — maintainer review guide separating general runtime fixes (Section A) from device-/app-specific workarounds (Section B)
- [`src/`](src/) — `NdImageReaderGl.java`/`.smali` and `NdDigestCache.java`/`.smali`
- [`patches/overlay/newdroid-overlay.sh.patch`](patches/overlay/newdroid-overlay.sh.patch) — unified diff for `newdroid-overlay.sh`
- [`patches/smali/`](patches/smali/) — unified smali diffs for `core.jar`, `framework.jar`, `services.jar`, `framework-newdroid23-full.jar`, and `newdroid23-classes-stable.txt`
- [`patches/native/`](patches/native/) — reproducible `libdexinj.so` patchers (`patch_libdexinj.py` + `patch_libdexinj_v42.py`), `dvm-detach.bytes`, and `emutls-lock.md`

## Requirements

- Rooted BlackBerry 10 phone running **OS `10.3.3.3216`**
- Root SSH access enabled (or copy the unpacked package directly onto the phone)
- At least ~280 MB free storage on `/accounts`

## Quick Deploy (`deploy.sh`)

`deploy.sh` is a single unified POSIX `sh` installer supporting both **remote SSH deployment** (from macOS/Linux) and **local on-device installation** (directly on a rooted BlackBerry 10 device).

### Option 1: Remote SSH from a Computer

```sh
# From the merged release tarball:
tar xzf bb10-android6-runtime-v13-merged.tar.gz
cd bb10-android6-runtime-v13

# Or clone the source repository (scripts/patches/docs only; supply your built runtime/payload.zip):
# git clone https://github.com/PP002/Android-6-runtime-for-Blackberry-10.git
# cd Android-6-runtime-for-Blackberry-10

chmod +x deploy.sh

# With SSH key
./deploy.sh <BB10_IP> /path/to/your_ssh_key

# Or with password prompt
./deploy.sh <BB10_IP>

# Optional flags
./deploy.sh <BB10_IP> /path/to/your_ssh_key --skip-webview --skip-reaper --skip-powersave --skip-vmopts --force-vmopts --webview-hw
```

### Option 2: On-Device Install (BlackBerry 10 QNX / Term49 / Non-Root SSH)

Stock BlackBerry 10 QNX has no `gzip` binary for `tar xzf`, and has no `id` binary (`deploy.sh` falls back to `pidin -p $$ -F '%U'` and root writability checks). Unpack with Python 3.2 as the normal user (`$`):

```sh
cd /accounts/1000/shared/downloads
PYTHONHOME=/base/usr /base/usr/bin/python3.2 -c "import tarfile; tarfile.open('bb10-android6-runtime-v13-merged.tar.gz').extractall()"
```

Then run `deploy.sh` as root. When using `bb10-rootd` `sudo` from Term49 or a non-root shell, always pass a full path (such as `"$PWD/deploy.sh"`) because `bb10-rootd` executes commands with working directory `/`:

```sh
# Via bb10-rootd sudo (non-root shell / Term49)
cd /accounts/1000/shared/downloads/bb10-android6-runtime-v13
/accounts/1000/shared/misc/apk/sudo sh "$PWD/deploy.sh" --local

# Or directly from a root shell
sh /accounts/1000/shared/downloads/bb10-android6-runtime-v13/deploy.sh --local
```

Supports the same `--skip-webview`, `--skip-reaper`, `--skip-powersave`, `--skip-vmopts`, `--force-vmopts`, and `--webview-hw` options.

### What `deploy.sh` Does

1. Verifies all local package files against `runtime/CKSUMS.txt` before touching the device
2. Ensures `/accounts/devuser` has `o+x` (so `android_root` / `zygote` can read `rootdata/dex-inject.on` and `vmopts` on fresh AutoRoot v4 installs) and sets `/accounts/devuser/rootdata` to `755`
3. Backs up any existing `payload.zip` and `newdroid-overlay.sh` to `/accounts/devuser/rootdata/*.orig.bak`
4. Installs every file with `cksum` verification before atomic `mv`
5. Installs `vmopts.local` (preserving any existing local customization)
6. Installs `webview.tar.gz` (skipping automatically if `webview/SUMS` already matches)
7. Installs `/accounts/1000/shared/misc/apk/rootd/boot.d/50-newdroid.sh` (`775`) when `bb10-rootd` is present so Android 6 auto-arms on reboot
8. Switches Chromium WebView to **software drawing** (`webview hw off`) by default to avoid Adreno 330 `eglWaitSyncKHR` `EGL_BAD_PARAMETER` / `SIGILL` crashes on BlackBerry Passport (pass `--webview-hw` to keep GPU drawing)
9. Marks the runtime enabled and runs `newdroid-overlay.sh install`
10. Installs, `pathtrust`s, and starts `/var/addons/nd-subproc-reaper/init/start.sh` and `/var/addons/bb10-powersave/init/start.sh` **after** `install` completes so both bind to the live PPS nodes, then prints full verification status

## Notes

- After a reboot, wait for the **"Android 6 runtime: Ready"** notification (plus ~15–30 seconds) before opening heavy Android apps.
- Configuration and opt-out switches:
  - `/accounts/devuser/rootdata/nd-density` — override display density (`120..640`); create `nd-stock-density` to keep stock density
  - `/accounts/devuser/rootdata/nd-no-appssl` — disable automatic bundled-OpenSSL `.dynstr` isolation (cache lives under `/accounts/devuser/rootdata/nd-appssl-cache`)
  - `/accounts/devuser/rootdata/nd-reaper.conf` — single-line sub-process suffix monitored by `nd-subproc-reaper` (default: `:appbrand`)
  - `/accounts/devuser/rootdata/nd-idle-trim.conf` — package names (one per line, exact main-process match only) eligible for screen-off idle trim by `bb10-powersave`
  - `/var/addons/bb10-powersave/data/` — create `no_wifi_tune`, `no_trim_idle`, `keep_standbymon`, or `keep_legacy` to opt out of individual powersave features
- Tested on **BlackBerry Passport** (`10.3.3.3216`). Other BB10 models (`Q5`, `Q10`, `Classic`, `Z10`, `Z30`, `Leap`) are untested with these runtime patches.
- Keep your device backed up before modifying system runtime overlays.
