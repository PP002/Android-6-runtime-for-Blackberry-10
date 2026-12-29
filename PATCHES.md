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
| `payload.zip`: `var/android/ndstage/framework/services.jar` | `patches/smali/services.jar.patch`, `src/java/com/android/server/pm/NdDigestCache.java`, `src/smali/com/android/server/pm/NdDigestCache.smali` | A |
| `payload.zip`: `var/android/ndstage/l1/framework-newdroid23-full.jar` | `patches/smali/framework-newdroid23-full.jar.patch`, `src/smali/android/media/NdImageReaderGl.smali`, `src/java/android/media/NdImageReaderGl.java` | A (with small B hook) |
| `payload.zip`: `var/android/ndstage/l1/newdroid23-classes-stable.txt` | `patches/smali/newdroid23-classes-stable.txt.patch` | A |
| `vmopts.local` | `runtime/vmopts.local` | A |
| `subproc-reaper.sh` | `runtime/subproc-reaper.sh` | A |
| `bb10-powersave.sh` | `runtime/bb10-powersave.sh` | A |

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

### 6. Dalvik Heap, Explicit-GC & JIT Tuning (`vmopts.local`)
- **File**: `runtime/vmopts.local`
- **What it does**: Appends `-Xms16m`, `-XX:HeapMinFree=6m`, `-XX:HeapMaxFree=32m`, `-XX:HeapTargetUtilization=0.55`, `-XX:+DisableExplicitGC`, and `-Xjitthreshold:1000` (14 total VM options, within `libdexinj.so`'s 16-option cap). Eliminates main-thread `System.gc()` freezes (`1069–1247 ms` measured), reduces `GC_FOR_ALLOC` thrashing on large heaps, and prevents 32,768-entry `JitTable` overflow resets in large multi-dex apps. `newdroid-overlay.sh` accepts `+` and `,` in the `vmopts.local` filter regex.

### 7. Event-Driven Idle Sub-Process Reclaimer (`subproc-reaper.sh`)
- **File**: `runtime/subproc-reaper.sh` (installed to `/var/addons/nd-subproc-reaper/init/start.sh`)
- **What it fixes**: Heavy multi-process Android apps accumulate idle background sub-processes (e.g., `:appbrand0..3`, each hosting its own Chromium/V8 instance), which can push BB10 free RAM below the 200 MB `MemoryMonitor` severe threshold and trigger a force-stop of the entire foreground app.
- **How**: Blocks on QNX PPS (`/pps/services/android/status?wait,delta`) with 0% CPU and zero wakeups in standby. In foreground with `FreeMem >= 550 MB`, keeps 1 warm preloaded sub-process alive and skips spawning `dumpsys` when ≤ 1 matching sub-process exists (avoiding AMS lock contention and respawn churn), while immediately reclaiming 2nd+ idle sub-processes (and all idle sub-processes when `FreeMem < 550 MB` or leaving Android). Uses a `crashCount=2` cooldown window to prevent service respawn loops.

### 7b. `NdDigestCache`, `0.5x` Default Animation Scales & 1440×1440 HWUI/Glyph Caches (`IMGVER=36`–`37`)
- **Files**: `src/java/com/android/server/pm/NdDigestCache.java`, `src/smali/com/android/server/pm/NdDigestCache.smali`, `patches/smali/services.jar.patch`, `patches/overlay/newdroid-overlay.sh.patch`, `runtime/newdroid-overlay.sh`
- **What it fixes**:
  - `NdDigestCache` caches `QNXInstallerService.computeDigest()` SHA-1 results in memory and under `/data/system/nd-digest-cache` (moved from `/data/install/.nd-digest-cache` in `IMGVER=37` because BB10's `AndroidConfig.getPackageDnOfInstalledApplication()` expects every entry in `/data/install/` to end in `.SHA1`, crashing `com.android.systemapps` on focus changes otherwise), keyed by path, file size, and mtime, eliminating ~12.8 s APK re-hashing on every app launch/card re-open.
  - `WindowManagerService` lowers default `mWindowAnimationScale`, `mTransitionAnimationScale`, and `mAnimatorDurationScale` from `1.0f` to `0.5f` (still overridden by `Settings.Global`).
  - `newdroid-overlay.sh` (`IMGVER=36`) populates `ro.hwui.*` texture/layer caches (`72m`/`48m`) and `2048×1024` font glyph atlases in `/system/build.cfg` for 1440×1440 (480 DPI) CJK rendering.

### 7c. App-UID `1px` Floor for `status_bar_height` (`framework.jar`, `IMGVER=37`)
- **Files**: `patches/smali/framework.jar.patch` (`android/content/res/Resources.smali`)
- **What it fixes**:
  - BB10 reports `status_bar_height` (`0x0105000c`) as `0.0dp` (`0px`) with a 0-height `StatusBar` frame. Fullscreen/translucent-status apps that query `getDimension*` for `status_bar_height` treat `<= 0` as missing—either falling back to a hardcoded `25dp` (`82px`) offset (pushing secondary/collapsed headers down so they peek out under the real action bar) or retrying and aborting top-padding setup (leaving top list items occluded under the action bar).
  - For application processes (`Process.myUid() >= 10000`), `Resources.getDimension`, `getDimensionPixelOffset`, and `getDimensionPixelSize` return `1.0f` / `1` when `id == 0x0105000c` resolves to `<= 0`, while keeping `0` for system processes (`system_server`, `com.android.systemapps`). The `Process.myUid()` check runs outside the `mAccessLock` monitor block to satisfy Dalvik verification.

### 7d. `ro.sf.lcd_density` Support, RAM-Aware HWUI Caches, Dalvik GC & Standby Powersave (`IMGVER=38`)
- **Files**: `patches/smali/services.jar.patch` (`LocalDisplayAdapter$LocalDisplayDevice.smali`), `runtime/newdroid-overlay.sh`, `runtime/vmopts.local`, `runtime/subproc-reaper.sh`, `runtime/bb10-powersave.sh`, `deploy.sh`
- **What it fixes**:
  - `LocalDisplayAdapter$LocalDisplayDevice.getDisplayDeviceInfoLocked()` now honors `ro.sf.lcd_density` (`120..640`) and defaults to `400 dpi` on `>= 1440×1440` (`densityDpi >= 480`) screens so adaptive apps render comfortably scaled instead of upscaling to `576 dpi`. Lower-resolution models (Q5/Q10/Classic/Z10/Z30/Leap) keep native density untouched. Override via `/accounts/devuser/rootdata/nd-density` or opt out via `nd-stock-density`.
  - `newdroid-overlay.sh` dynamically sizes `ro.hwui.*` caches based on total RAM (`>= 2500 MB`: `36m/24m/16m`, `< 2500 MB`: `24m/16m/8m`) to avoid exhausting QNX GPU/KGSL memory when multi-process apps open.
  - `vmopts.local` removes `-XX:+DisableExplicitGC` so `onTrimMemory()` and activity transitions can reclaim dead native `Bitmap`/EGL buffers promptly.
  - `subproc-reaper.sh` fixes case-insensitive `[Mm][Bb]` RAM parsing and raises the foreground warm-keep threshold to `700 MB`; `deploy.sh` starts it after `newdroid-overlay.sh install` so its PPS fd binds to the active `android_core`.
  - `bb10-powersave.sh` packages the event-driven standby powersave addon (zero-wakeup backlight PPS listener, auto-detected Broadcom `wl_bcm_dhd`/`bcm0` multicast filters + `PM 2`/`bcn_li_dtim 3`/`pm2_sleep_ret 50` screen-off tuning and `PM 2`/`bcn_li_dtim 0`/`pm2_sleep_ret 200` on screen-on, stops `standbymon` + unused legacy daemons, and safely trims configured idle main processes after 5 min of screen-off only when CPU-idle over 2 s, keeping `:push` alive and guarding active calls/audio).

### 7e. Automatic Bundled-OpenSSL `.dynstr` SONAME Isolation (`newdroid-overlay.sh`)
- **Files**: `runtime/newdroid-overlay.sh`, `patches/overlay/newdroid-overlay.sh.patch`
- **What it fixes**: Android 6 lacks Android 7+ linker namespaces, so apps bundling their own OpenSSL/BoringSSL (`libcrypto.so`, `libssl.so`) collide with `/system/lib/` OpenSSL 1.0.2u and fail to resolve symbols at `dlopen()` time.
- **How**: `app_ssl_isolate()` scans `/data/app-lib/*` for apps shipping `libcrypto.so` or `libssl.so`, restores pristine `.so` files from the APK if leftover extra `.so` files indicate an earlier manual patch, and rewrites **only** ELF `.dynstr` entries (`libcrypto.so` -> `libndcrpt.so`, `libssl.so` -> `libnds.so`, identical byte lengths) — leaving non-ELF metadata files and `.rodata` untouched. Isolated copies are cached under `/accounts/devuser/rootdata/nd-appssl-cache/<app-dir>` with a `.stamp` checksum marker and restored automatically in `ready()` after boot-time `PackageManagerService` scans (and in `gidwatch()` via `app_ssl_watch()` whenever `/data/system/packages.list` updates).
- **Opt-out**: `touch /accounts/devuser/rootdata/nd-no-appssl`.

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

### 11. `TransitionInflater` Programmatic `android.R.transition.*` Mapping (`framework-newdroid23-full.jar`)
- **File**: `patches/smali/framework-newdroid23-full.jar.patch` (`android/transition/TransitionInflater.smali`)
- **What it fixes**: Stock Android 4.3 `framework-res.apk` has no `transition` resource type, so resource IDs `0x010f0000..0x010f0007` (`android.R.transition.*`) collide with `res/xml/*` (e.g., `0x010f0002` resolves to `res/xml/autotext.xml`, throwing `RuntimeException: Unknown scene name: words`).
- **How**: Adds `ndInflateSystemTransition(I)` called at the start of `TransitionInflater.inflateTransition(I)` to return programmatic `TransitionSet` (`no_transition`, `move`), `Fade`, `Explode`, `Slide` (`BOTTOM`/`TOP`/`RIGHT`/`LEFT`), or `AutoTransition` instances for `0x010fXXXX` IDs, while leaving app-local `0x7fXXXXXX` XML transitions untouched.

---

## Section B — App-Specific / Device-Specific Workarounds (Optional Upstream)

### 1. `lib/hw/camera.default.so` Square-Screen Quirk Opt-Out
- **File**: `patches/overlay/newdroid-overlay.sh.patch`
- **What it does**: Patches 1 byte at offset `CAM_OFF=233112` (`0x38e98`: `'c'` -> `'X'`, `cksum` `3288820274 275448` -> `3271628744 275448`) to disable BB10's 2014 square-screen camera quirk entry, allowing standard `640x480` / `1280x720` previews.
- **Opt-out**: `touch $RD/nd-stock-cam` and rebuild the image.

### 2. Front-Camera Orientation & Software Encoder Fallback (`framework.jar`)
- **File**: `patches/smali/framework.jar.patch`
  - `android/hardware/Camera.smali`: adds `ndFixCameraInfo()` (adjusts front-camera orientation `0` -> `180`; cleared in `release()`).
  - `android/media/MediaCodec.smali`: forces software video encoding on the affected VoIP video encoder path so frames route reliably through `NdImageReaderGl`.
