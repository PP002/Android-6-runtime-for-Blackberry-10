# Patch Overview & Source Guide (`bb10-newdroid` `r350` -> `v13`)

This document indexes the exact source code, unified smali/shell diffs, and reproducible native binary patches behind the binaries shipped in `runtime/`.

- **Upstream baseline**: `bb10-newdroid` `r350` (`IMGVER=34`)
- **Target OS**: BlackBerry 10 OS `10.3.3.3216`
- **Tested device**: BlackBerry Passport

To make upstream review easier, changes are grouped into:
- **Section A — General Android 6 Runtime Fixes** (recommended for upstream merge)
- **Section B — App-Specific / Device-Specific Workarounds** (optional; can be generalized or dropped upstream)

> Note: Every `.patch`, `.smali`, `.java`, and script in `src/` and `patches/` matches the compiled files currently published in `runtime/` verbatim.

## Complete File Inventory

| Modified / added file in `runtime/` | Patch / source file in this repo | Category |
| --- | --- | --- |
| `newdroid-overlay.sh` | `patches/overlay/newdroid-overlay.sh.patch` | A + B |
| `payload.zip`: `var/android/ndstage/bin/dvm-detach.bytes` | `patches/native/dvm-detach.bytes`, `patches/native/dvm-detach.md` | A |
| `payload.zip`: `var/android/ndstage/lib/libdexinj.so` | `patches/native/patch_libdexinj.py` -> `patches/native/patch_libdexinj_v42.py` | A |
| `payload.zip`: `var/android/ndstage/lib/c.so` | `patches/native/emutls-lock.md` | A |
| `payload.zip`: `var/android/ndstage/lib/cx.so` | `patches/native/emutls-lock.md` | A |
| `payload.zip`: `var/android/ndstage/lib/libzz.so` | `patches/native/emutls-lock.md` | A |
| `payload.zip`: `var/android/ndstage/framework/core.jar` | `patches/smali/core.jar.patch` | A |
| `payload.zip`: `var/android/ndstage/framework/framework.jar` | `patches/smali/framework.jar.patch` | A + B |
| `payload.zip`: `var/android/ndstage/framework/services.jar` | `patches/smali/services.jar.patch` | A |
| `payload.zip`: `var/android/ndstage/l1/framework-newdroid23-full.jar` | `patches/smali/framework-newdroid23-full.jar.patch`, `src/smali/android/media/NdImageReaderGl.smali`, `src/java/android/media/NdImageReaderGl.java` | A (with small B hook) |
| `payload.zip`: `var/android/ndstage/l1/newdroid23-classes-stable.txt` | `patches/smali/newdroid23-classes-stable.txt.patch` | A |
| `vmopts.local` | `runtime/vmopts.local` | A |
| `subproc-reaper.sh` | `runtime/subproc-reaper.sh` | A |

---

## Section A — General Android 6 Runtime Fixes (Recommended for Upstream)

### 1. `libdvm.so` Native Thread Auto-Detach
- **Files**: `patches/native/dvm-detach.md`, `patches/native/dvm-detach.bytes`, `patches/overlay/newdroid-overlay.sh.patch`
- **What it fixes**: Prevents Dalvik from aborting when a JNI-attached native thread exits without calling `DetachCurrentThread()`.
- **How**: Applies a 44-byte ARM32 patch at `DVM_DETACH_OFF=466004` (`0x71c54`) on top of upstream's existing `DVM_OFF=615028` vtable patch. Updated `PATCHED_DVM` checksum is `512900853 941764`.
- **Opt-out**: `touch $RD/nd-stock-dvm` and rebuild the image.

### 2. `libdexinj.so` QNX `_fork` vs `dlopen` AB-BA Deadlock Fix + `v4.2` Compatibility Patches
- **Files**: `patches/native/patch_libdexinj.py` (stage 1), `patches/native/patch_libdexinj_v42.py` (stage 2)
- **Stage 1 (`patch_libdexinj.py`)**: Replaces `fg_fork_begin.part.0` (`0x11160..0x113d8`) and `fg_fork_end` (`0x113d8..0x114a8`) so QNX `_fork` backs off using `pthread_mutex_trylock(&_dl_list_mutex)` instead of deadlocking with concurrent `dlopen`.
- **Stage 2 (`patch_libdexinj_v42.py`)**: Appends a small ARM Thumb payload (`1004/8192` bytes in a new `PT_LOAD` segment at `0x77000`) providing four runtime fixes:
  1. **`DT_NEEDED` BFS in `libandroidloader.so` `linker_dlsym`**: Patches RW `libdl_symtab[3]` (`al_base + 0xa2ac`) to fall back across `DT_NEEDED` dependencies (`si->dynamic`), resolving transitive native symbols missed by single-library lookup (e.g. image codecs).
  2. **`_msize` -> QNX `libc.so.3` `_msize` bridge**: Intercepts `"_msize"` inside the `dlsym` wrapper and lazily resolves QNX `libc.so.3`'s `_msize`, fixing heap allocator `malloc_usable_size` crashes in modern JS engines (V8).
  3. **`getrlimit64` infinity normalization**: Hooks `libchost.so`'s `getrlimit64` import and maps QNX `RLIM64_INFINITY` (`0xFFFFFFFFFFFFFFFD`; any value `>= 0x40000000`) to `~0ull` so the truncated 32-bit low word matches Linux `RLIM_INFINITY` (`0xFFFFFFFF`), fixing libuv/Node `-4096-byte stack` thread-creation aborts.
  4. **`__open` / `__openat` Linux open-flag sanitization**: Tightens `libdexinj.so`'s `__open` wrapper mask (`0x158a0`) from `0x007fffc3` to `0x000fffc3` and hooks `__openat` entry (`0x15a40`) to map `__O_SYNC` (`0x00100000`) -> `O_DSYNC` (`0x00001000`) and mask with `0x000fffc3`. Prevents BB10 `libchost.so` `translate_open_flags` from returning `-1`/`EINVAL` on bits 20–22 (`__O_SYNC`, `O_PATH`, `__O_TMPFILE`).
- **Usage**:
  ```sh
  python3 patches/native/patch_libdexinj.py <upstream_libdexinj.so> /tmp/libdexinj_stage1.so
  python3 patches/native/patch_libdexinj_v42.py /tmp/libdexinj_stage1.so <output_libdexinj.so>
  ```
  Produces byte-for-byte identical output (`cksum 2224307546 479232`) to `var/android/ndstage/lib/libdexinj.so` in `runtime/payload.zip`.

### 3. GCC `emutls_lock` Static Initializer Fix (`c.so`, `cx.so`, `libzz.so`)
- **File**: `patches/native/emutls-lock.md`
- **What it fixes**: Zeroes the 5 non-zero bytes in `emutls_lock` (`{ 0x80000000, 0xffffffff }` -> `{ 0, 0 }`) to match Bionic's unlocked `PTHREAD_MUTEX_INITIALIZER`.

### 4. Dual-Stack IPv4/IPv6 Sockets
- **File**: `patches/overlay/newdroid-overlay.sh.patch`
- **What it fixes**: Runs `/sbin/sysctl -w net.inet6.ip6.v6only=0 >/dev/null 2>&1 || true` in both `arm()` and `ready()` so dual-stack IPv4-mapped IPv6 sockets work properly.

### 5. `gidwatch` LCD-Sleep Standby Optimization
- **File**: `patches/overlay/newdroid-overlay.sh.patch`
- **What it fixes**: Adds `gw_lcd_on()` and `gw_wait_lcd_on()` blocking on `/pps/services/backlight/display0/state?wait` so `gidwatch` does not poll every 5 seconds while the display is off, significantly reducing standby wakeups and battery drain.

### 6. Dalvik Heap Headroom Tuning (`vmopts.local`)
- **File**: `runtime/vmopts.local`
- **What it does**: Sets `-XX:HeapMinFree=2m`, `-XX:HeapMaxFree=16m`, and `-XX:HeapTargetUtilization=0.75` (instead of `8m`/`48m`/`0.4`), reducing unnecessary free-heap reservation per Android process under BB10's 3 GB RAM / 200 MB severe memory threshold.

### 7. Event-Driven Idle Sub-Process Reclaimer (`subproc-reaper.sh`)
- **File**: `runtime/subproc-reaper.sh` (installed to `/var/addons/nd-subproc-reaper/init/start.sh`)
- **What it fixes**: Heavy multi-process Android apps accumulate idle background sub-processes (e.g., `:appbrand0..3`, each hosting its own Chromium/V8 instance), which can push BB10 free RAM below the 200 MB `MemoryMonitor` severe threshold and trigger a force-stop of the entire foreground app.
- **How**: Blocks on QNX PPS (`/pps/services/android/status?wait,delta`) with 0% CPU and zero wakeups in standby. When Android is in foreground (`mode::normal`), reclaims idle non-foreground sub-processes matching `/accounts/devuser/rootdata/nd-reaper.conf` (default `:appbrand`) after ~16 seconds (or 1 tick if `FreeMem < 450 MB`), protects active foreground slots and launching proxy activities, and uses a `crashCount=2` cooldown window to prevent service respawn loops.

### 8. API 23 `DexPathList` / `BaseDexClassLoader` + `JarURLConnectionImpl`
- **File**: `patches/smali/core.jar.patch`
- **What it fixes**:
  - Updates `nativeLibraryDirectories` / `systemNativeLibraryDirectories` to `List<File>` and adds `nativeLibraryPathElements` (`Element` fields/methods) to match API 23 expectations.
  - Calls `libcore.nd.NdJarStream.open(url)` before `connect()` in `JarURLConnectionImpl.getInputStream()`.

### 9. API 21–23 Framework & System Server Additions / Fixes
- **Files**: `patches/smali/framework.jar.patch`, `patches/smali/services.jar.patch`
- **Changes**:
  - `RecentTaskInfo`: adds `baseActivity`, `topActivity` fields and Parcel read/write.
  - `ActivityInfo`: adds `documentLaunchMode`, `maxRecents`, `persistableMode`.
  - `PackageItemInfo`: adds `banner`.
  - `Debug$MemoryInfo`: adds `*PrivateClean`, `*SharedClean`, `*SwappablePss`, `*SwappedOut` fields and `getTotalSwappedOut()`.
  - `NdAppMisc`: copies `numActivities`, `baseActivity`, and `topActivity`.
  - `NdServiceIntent`: exempts `android.bluetooth.*` implicit service intents from throwing `IllegalArgumentException`.
  - `NdWindowInsets`: adds a re-entrancy guard tag (`TAG_BRIDGING = -0x1ae7ffe`) in `bridgeFitSystemWindows()`.
  - `ActivityManagerService`: populates `RecentTaskInfo.baseActivity` and `topActivity`.
  - `TelephonyRegistry`: narrows `checkListenerPermission` bitmask from `0xec` to `0xc`.

### 10. GLES2/EGL14 `ImageReader` Readback Consumer + Direct `ByteBuffer` Pool
- **Files**: `src/java/android/media/NdImageReaderGl.java`, `src/smali/android/media/NdImageReaderGl.smali`, `patches/smali/framework-newdroid23-full.jar.patch`, `patches/smali/newdroid23-classes-stable.txt.patch`, `patches/smali/core.jar.patch`
- **What it fixes**: Provides a GLES2/EGL14 Pbuffer readback consumer for `ImageReader` (`RGBA_8888`/`RGBX_8888`) with buffer pooling and 60 ms pacing, plus opt-in thread-scoped `ByteBuffer.allocateDirect` reuse (`ndEnterPool` / `ndExitPool`, disabled by default).

---

## Section B — App-Specific / Device-Specific Workarounds (Optional Upstream)

### 1. `lib/hw/camera.default.so` Square-Screen Quirk Opt-Out
- **File**: `patches/overlay/newdroid-overlay.sh.patch`
- **What it does**: Patches 1 byte at offset `CAM_OFF=233112` (`0x38e98`: `'c'` -> `'X'`, `cksum` `3288820274 275448` -> `3271628744 275448`) to disable BB10's 2014 square-screen camera quirk entry, allowing standard `640x480` / `1280x720` previews.
- **Opt-out**: `touch $RD/nd-stock-cam` and rebuild the image.

### 2. Front-Camera Orientation & Software Encoder Fallback (`framework.jar`)
- **File**: `patches/smali/framework.jar.patch`
  - `android/hardware/Camera.smali`: adds `ndFixCameraInfo()` (adjusts front-camera orientation `0` -> `180`; cleared in `release()`).
  - `android/media/MediaCodec.smali`: adds `ndCheckWeChatVoipEnc()` to force software video encoding on the affected VoIP encoder path so frames route reliably through `NdImageReaderGl`.

### 3. `wx_ssl_keep()` in `newdroid-overlay.sh` (Do NOT Merge Upstream)
- **File**: `patches/overlay/newdroid-overlay.sh.patch`
- **What it is**: A leftover local hook called inside `ready()`. It is a complete no-op unless a user-local directory exists on the device. It should be omitted from any upstream merge.
