# Android 6 runtime for BlackBerry 10

Merged, patched Android 6.0 (API 23) runtime package (`v13`) for **rooted BlackBerry 10 OS `10.3.3.3216`**, built on top of `bb10-newdroid` (`r350`). Combines all runtime fixes into a single portable package for easy installation on other BB10 devices. Contains only patched Android 6 runtime files; no third-party app files are included or modified.

> **Note**: This git commit pushes source code, patches, and scripts only — `patches/native/patch_libdexinj_v42.py` reproduces `libdexinj.so` `v4.2` (`cksum 2224307546 479232`) byte-for-byte, and `runtime/payload.zip` in git was not updated with binary blobs.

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
  - `vmopts.local`: tighter Dalvik free-heap headroom (`HeapMinFree=2m`, `HeapMaxFree=16m`, `HeapTargetUtilization=0.75`)
  - `subproc-reaper.sh`: event-driven idle sub-process reclaimer daemon (blocks on QNX PPS with 0% standby CPU; prevents multi-process apps from hitting BB10's 200 MB severe memory killer)

## Source Code & Patches (Review / Upstream Merge)

- [`PATCHES.md`](PATCHES.md) — maintainer review guide separating general runtime fixes (Section A) from device-/app-specific workarounds (Section B)
- [`src/`](src/) — `NdImageReaderGl.java` and exact compiled `NdImageReaderGl.smali`
- [`patches/overlay/newdroid-overlay.sh.patch`](patches/overlay/newdroid-overlay.sh.patch) — unified diff for `newdroid-overlay.sh`
- [`patches/smali/`](patches/smali/) — unified smali diffs for `core.jar`, `framework.jar`, `services.jar`, `framework-newdroid23-full.jar`, and `newdroid23-classes-stable.txt`
- [`patches/native/`](patches/native/) — reproducible `libdexinj.so` patchers (`patch_libdexinj.py` + `patch_libdexinj_v42.py`), `dvm-detach.bytes`, and `emutls-lock.md`

## Requirements

- Rooted BlackBerry 10 phone running **OS `10.3.3.3216`**
- Root SSH access enabled (or copy the unpacked package directly onto the phone)
- At least ~280 MB free storage on `/accounts`

## Quick Deploy from a Computer (`deploy.sh`)

```sh
tar xzf bb10-android6-runtime-v13-merged.tar.gz
cd bb10-android6-runtime-v13
chmod +x deploy.sh

# With SSH key
./deploy.sh <BB10_IP> /path/to/your_ssh_key

# Or with password prompt
./deploy.sh <BB10_IP>

# Optional flags
./deploy.sh <BB10_IP> /path/to/your_ssh_key --skip-webview --skip-reaper --skip-vmopts
```

The script automatically:
1. Backs up any existing `payload.zip` and `newdroid-overlay.sh` to `/accounts/devuser/rootdata/*.orig.bak`
2. Streams every file with `cat | ssh` and verifies `cksum` before atomic `mv`
3. Installs `vmopts.local` (preserving any existing local customization)
4. Streams and unpacks `webview.tar.gz` (decompressed locally into QNX `tar xf -`) unless skipped or already matching
5. Installs, `pathtrust`s, and starts `/var/addons/nd-subproc-reaper/init/start.sh`
6. Marks the runtime enabled and runs `newdroid-overlay.sh install`
7. Prints status, `net.inet6.ip6.v6only`, `libdexinj.so` checksum, and reclaimer PID

## On-Device Install (`install-on-device.sh`)

If you copy `bb10-android6-runtime-v13-merged.tar.gz` directly onto a rooted BB10 device, unpack it and run as root:

```sh
cd bb10-android6-runtime-v13
sh install-on-device.sh
```

Supports the same `--skip-webview`, `--skip-reaper`, and `--skip-vmopts` options.

## Notes

- After a reboot, wait for the **"Android 6 runtime: Ready"** notification (plus ~15–30 seconds) before opening heavy Android apps.
- Override the idle sub-process suffix monitored by `nd-subproc-reaper` by writing a single line to `/accounts/devuser/rootdata/nd-reaper.conf` (default: `:appbrand`).
- Tested on **BlackBerry Passport** (`10.3.3.3216`). Other BB10 models (`Q5`, `Q10`, `Classic`, `Z10`, `Z30`, `Leap`) are untested with these runtime patches.
- Keep your device backed up before modifying system runtime overlays.
