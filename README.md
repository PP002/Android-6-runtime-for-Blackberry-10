# Android 6 runtime for BlackBerry 10

Merged, patched Android 6.0 (API 23) runtime package (`v14`) for **rooted BlackBerry 10 OS `10.3.3.3216`**, built on top of `bb10-newdroid` (`r350`). Combines all runtime fixes into a single portable package for easy installation on other BB10 devices. Contains only patched Android 6 runtime files; no third-party app files are included or modified.

> **Note**: This GitHub repository tracks **source code, unified patches, and installer/daemon scripts only**. Release `.tar.gz` bundles, the bundled self-contained `install-sudo.sh` (3.9 MB `apk` + `bb10-rootd` bootstrap), and updated binary blobs (`runtime/payload.zip`, `runtime/webview.tar.gz`) are not pushed to GitHub (`patches/native/patch_libdexinj_v49.py` reproduces `libdexinj.so` `v4.9`, `cksum 3127220760 487424`, and `patches/native/patch_libandroidloader.py` reproduces `libandroidloader.so`, `cksum 1180299929 38936`, byte-for-byte).

> **Credits**
> - Root on BlackBerry 10: **AutoRoot** by Oleksandr ([bb10.root.sx](https://bb10.root.sx/))
> - Android 6 runtime (`bb10-newdroid`): **Rubus** ([rubus.whytofly.de](https://rubus.whytofly.de/))

## What's Included in `v14`

- **New in `v14` (`IMGVER=56`)**:
  - `newdroid-overlay.sh` (`IMGVER=56`):
    - **Restores `340 dpi` (`677 dp >= 600 dp` tablet/Pad mode) default** on 3 GB / `1440×1440` screens (override via `$RD/nd-density`, e.g. `390` for phone mode; opt-out via `$RD/nd-stock-density`)
    - **2 GB device tuning**: caps `HeapMaxFree=64m` (with `384m / 12m / 0.70`) to prevent RAM bloat while keeping `60 MB` GC headroom, and widens `ro.hwui.text_small_cache_height` to `1024` (`1 MB` CJK glyph atlas)
    - **Fixes `_prev_sig` capture order in `prep()`**: records the previous `payload.cksum` signature before removing it during image rebuild so `NRELRO_VER` checks work accurately
- **Previous `v14` (`IMGVER=55`)**:
  - `libdexinj.so` **`v4.9`** (`patches/native/patch_libdexinj_v49.py`, `cksum 3127220760 487424`):
    - **Fixes `egl14.so` `os_lib_getaddr` hook miss for Adreno 330 `HAL_PIXEL_FORMAT_YV12`**: `egl14.so` resolves `"eglSubDriverMain"` via `libOSUser.so`'s `os_lib_getaddr` (a tail call to `dlsym`), not `dlsym`; `v4.9` hooks both `os_lib_getaddr` and `dlsym` on `egl14` so `nd_eglsub_create_image` actually fires and eliminates diagonal color stripes on `540p`/`720p` video (opt-out: `$RD/nd-stock-eglsub`)
    - **Shadow-mmap flush optimization**: increases `nd_flush_thread` interval from `15s` to `30s` and adds an unlocked slot pre-check in `nd_flush_all_pass` to cut background lock contention
  - `newdroid-overlay.sh` (`IMGVER=55`):
    - **`NRELRO_VER`-gated `.nrelro` cache preservation**: tracks `$RD/nd-nrelro-ver` (`NRELRO_VER=45`) so upgrades that do not alter `.nrelro` rewrite rules keep existing per-app twins instead of forcing ~20–30 s first-launch `.so` rewrites
    - **RAM-aware 3 GB Dalvik heap & glyph atlas tuning**: sets `448m` / `HeapMinFree=16m` / `HeapMaxFree=160m` / `HeapTargetUtilization=0.60` on 3 GB devices (`384m` / `12m` / `96m` / `0.70` on 2 GB) to raise soft limits to ~433 MB and cut `GC_CONCURRENT` sweeps; widens `ro.hwui.text_small_cache_width` to `2048` (`2 MB` atlas) on 3 GB devices to prevent CJK glyph eviction
- **Previous `v14` (`IMGVER=54`)**:
  - `libdexinj.so` **`v4.8`** (`patches/native/patch_libdexinj_v48.py`, `cksum 256298541 487424`):
    - **QNX 384 KB default `pthread` stack hook** (`pthread_attr_init` + non-`libdvm` `pthread_create(attr == NULL)`): shrinks QNX `libc.so.3` secondary-thread stacks from `1028 KB` to `384 KB` (`388 KB` in `pidin`), reclaiming **`~120–140 MB` 32-bit VA** per heavy process alongside Bionic's `libc-stacksize.bytes` patch (opt-out: `$RD/nd-stock-libc`)
    - **Adreno 330 `eglsub-egl_oem.so` `HAL_PIXEL_FORMAT_YV12` pitch alignment guard**: hooks `eglSubDriverMain` -> `driver->CreateImage` and steers `YV12` buffers whose `stride` is 32-byte aligned but not 64-byte aligned (or `stride != ALIGN(width, 16)`) onto Qualcomm's built-in 32-byte-aligned copy path while keeping `576×1024` zero-copy (opt-out: `$RD/nd-stock-eglsub`)
    - Upgraded `nd_str` string table from `.byte` to `.hword` offsets (supports up to 64 KB)
  - `framework.jar` (`TextureView.destroySurface()`): guards `mSurface != null` before `detachFromGLContext()` and `release()` and catches `RuntimeException` from `detachFromGLContext()` so teardown after a lost/detached EGL context does not crash
  - `newdroid-overlay.sh` (`IMGVER=54`): raises `-Xmx` / `dalvik.vm.heapsize` from `384m` to **`448m`** (`+64 MB` Java heap headroom + `+4 MB` mark-stack while retaining a net `~50–70 MB` more free VA than `IMGVER=53` thanks to the QNX thread-stack hook)
  - `deploy.sh`: adds AutoRoot `/var/addons/bb10-newdroid` delayed boot hook (with `perms` metadata and `/var/rootdata` detection) for devices without `bb10-rootd`
- **Previous `v14` (`IMGVER=53` and earlier)**:
  - `libdvm.so` (`patches/native/dvm-markstack.bytes`, `PATCHED_DVM="124496507 941764"`): changes `dalvik-mark-stack` in `dvmHeapSourceStartup` (`0xa32c8`) from `maximumSize / 3` (`128 MB` at `-Xmx384m`) to **`maximumSize >> 4`** (`24 MB`), reclaiming **`104 MB` 32-bit VA** in every Dalvik process (opt-out: `$RD/nd-stock-dvm`)
  - `native/lib/libc.so` (`patches/native/libc-stacksize.bytes`, `PATCHED_LIBC="3273307014 294088"`, registered in `image_execs()`): lowers Bionic `pthread_attr_init` (`0x10ffe`) default secondary-thread stack reservation from `1024 KB` to **`384 KB`** (`9.6×` margin over measured `40 KB` peak; main-thread `8 MB` stack and explicit `pthread_attr_setstacksize()` untouched), reclaiming **`~123 MB` VA** per heavy process (`~227 MB` total VA reclaimed; opt-out: `$RD/nd-stock-libc`)
  - `newdroid-overlay.sh` & `vmopts.local` (`IMGVER=53`): raises heap headroom to `HeapMinFree=12m`, `HeapMaxFree=96m`, `HeapTargetUtilization=0.70` (with `-Xmx384m` and `50%` `dvm-concstart`: `48 MB` inter-GC budget & concurrent runway, ~33–50% fewer `GC_CONCURRENT` sweeps) and lowers `-Xjitthreshold:1000` -> **`-Xjitthreshold:200`** for faster JIT warmup on startup and initial swipes (`deploy.sh` auto-upgrades previous default `vmopts.local` `1611742543 51`)
  - `libdvm.so` (`patches/native/dvm-frag.bytes`, `patches/native/dvm-concstart.bytes`): adds a `32 MB` `mspace` expansion buffer in `setIdealFootprint()` (`0xa2c3c`) while preserving `hs->softLimit` so fragmented `4–10 MB` allocations avoid `400–821 ms` STW `GC_FOR_ALLOC` pauses, and raises `CONCURRENT_START` from stock `128 KB` to **`50%`** of free headroom (`48 MB` on `96 MB`-headroom `largeHeap` apps, `6 MB` on `12 MB`-headroom helpers)
  - `libchost.so` (`patches/native/patch_libchost.py`, `PATCHED_CHOST="1033617589 86152"`): adds `SO_ERROR` (`0x1007`) errno translation via `_convert_libc_errno` in `host_getsockopt` (`0x11bdc`) so Chromium sees standard Linux errnos instead of raw QNX `261`/`260`/`254` (`Unknown error 261 mapped to net::ERR_FAILED`), alongside existing `SOCK_CLOEXEC`/`SOCK_NONBLOCK`, `F_SETFD` `0`-return, and `pipe-via-socketpair` fixes
  - `libdexinj.so` **`v4.7`** (`patches/native/patch_libdexinj_v47.py`, `cksum 1942015953 487424`): adds `nd_getaddrinfo` runtime host-block hook across `libchost`/`libjavacore`/`libchromium_net`/`c.so`/`cx.so`/`libzz.so` reading `/accounts/devuser/rootdata/nd-hosts-block.txt` (opt-out: `nd-no-adblock`) and returning `EAI_NONAME` (`8`) for matched ad, red-packet/coin/earn-money incentive, e-commerce popup, and telemetry spam domains (never blocking login/captcha/video CDN hosts)
  - `subproc-reaper.sh`: adds event-driven `nobg_watch` listening on `/pps/system/navigator/proc/.all?wait,delta` (0% standby CPU; config: `/accounts/devuser/rootdata/nd-nobg.conf`, opt-out: `nd-no-nobg`) to run `am force-stop`, kill remaining processes, and clear stale `webview_data.lock` immediately when the BB10 card is closed
  - `newdroid-overlay.sh` (`IMGVER=50`): sets `-Xmx384m` / `dalvik.vm.heapsize=384m` with `HeapTargetUtilization=0.75`, `HeapMinFree=8m`, and `HeapMaxFree=64m` (`HeapGrowthLimit=192m` unchanged), letting `200–230 MB` `largeHeap` video apps complete `GC_CONCURRENT` sweeps without falling back to `850–1065 ms` STW `GC_FOR_ALLOC` pauses while keeping helper processes compact
  - `framework.jar` (`RelativeLayout.onMeasure`): guards `mLayoutParams != null` before reading `mLayoutParams.width` / `mLayoutParams.height` (matching AOSP 4.4+/6.0), preventing `NullPointerException` when apps measure an unattached `RelativeLayout` directly
  - `libchost.so` (`patches/native/patch_libchost.py`, `PATCHED_CHOST="1364508367 86152"`, registered in `image_execs()`): routes `host_pipe` (`0x0c074`) and `host_pipe2` (`0x0c0bc`) through plain `socketpair(AF_UNIX, SOCK_STREAM)` (no `shutdown()`, falling back to `PLT[pipe]` on error) to avoid the system-wide 500-FD `/proc/boot/pipe` cap; also wraps `host_socket` (`0x112f4`) and `host_socketpair` (`0x1135c`) to strip Linux `SOCK_CLOEXEC` (`0x80000`) / `SOCK_NONBLOCK` (`0x800`) and apply `FD_CLOEXEC` / QNX `O_NONBLOCK` (`0x80`) via `PLT[fcntl]` (`0x6d08`), and hooks `host___fcntl64(F_SETFD)` (`0xbcb2`) to return POSIX `0` on success instead of QNX's previous fd flags (opt-out: `$RD/nd-stock-chost`)
  - `libdexinj.so` **`v4.6`** (`patches/native/patch_libdexinj_v46.py`, `cksum 3593650349 487424`): raises Zygote `RLIMIT_NOFILE` (`5`) from `1000` to `4096` via `setrlimit64`, hooks `libchost.so` `mmap64` / `munmap` / `msync` with an O(1) fast-path shadow-mmap layer (first 64 concurrent small regular-file mappings stay native; skips `iofdinfo` for `MAP_PRIVATE`; `[min_addr, max_addr_end)` + `max_slot` + `real_small_used` guards; 4-byte word FNV-1a dirty tracking with `pwrite64` flush on `munmap`/`msync`, a lazy 15 s flush thread, and `atexit`), and hooks `pipe()` in `libutils`/`libjavacore`/`libandroid_runtime`/`libcutils`/`libchromium_net`/`libchost`/`c.so`/`cx.so`/`libzz.so` via plain `AF_UNIX` `socketpair` (no `shutdown()`) to prevent Android `Looper` / `HandlerThread` pipes from exhausting `/proc/boot/pipe`'s 500-FD limit
  - `framework.jar` (`TextureView` & `GLES20TextureLayer`): guards `setSurfaceTexture()` against self-assignment releasing the active `SurfaceTexture`, and re-attaches `mUpdateListener` inside both `setSurfaceTexture()` and `getHardwareLayer()` (`mUpdateSurface` branch) so video/surface updates do not freeze on the first frame
  - `framework.jar` (`WebViewFactory.getProviderClass()` & `NdCWebView.providerClass()`): exposes AOSP API 23 `WebViewFactory.getProviderClass()` backed by cached `NdCWebView.providerClass()` (reused by `NdCWebView.provider()`), preventing API 23 WebView provider wrappers from throwing `NoSuchMethodException` / `NullPointerException` and falling back to Android 4.3 `WebViewClassic`
  - `newdroid-overlay.sh` (`IMGVER=47`): balanced `-Xmx320m` / `dalvik.vm.heapsize=320m` (`~444 MB` zygote Dalvik VA reservation, `~92 MB` VA savings vs upstream `384m`, `+28 MB` net VA headroom after `+64 MB` LinearAlloc expansion; `HeapGrowthLimit=192m` unchanged) preventing `OutOfMemoryError` and `GC_BEFORE_OOM` thrashing on 30+ DEX `largeHeap` apps peaking near `184 MB`
  - `libdexinj.so` **`v4.5`** (`patches/native/patch_libdexinj_v45.py`, `cksum 4026476262 479232`): hooks `relro_strip_copy` (`0x175a8`) to apply QNX compatibility rewrites inside `PF_X` `PT_LOAD` segments of per-app `.nrelro` twins (2-byte aligned scan): rewrites statically-linked Android Bionic `vfork.S` stubs (which dereference QNX-null `TPIDRURO` and issue raw Linux `svc #0` `__NR_vfork`) so they return `-1` cleanly instead of faulting with `SIGSEGV` at `0x4`; widens `bstrlib` `bfindreplace(this+4)`'s null check to `cmp r6, #4; bls` so `CBString*(NULL)+4` returns `-1` instead of faulting at `0xc`; and redirects `popen()`-to-`shared_ptr<CBString>` helper failure branches to construct a valid empty `CBString("")` via `CBString(NULL)` instead of returning `NULL`. `newdroid-overlay.sh` clears stale per-app `.nrelro` caches on image rebuild so upgraded devices regenerate twins automatically
  - `libdvm.so` (`patches/native/dvm-linearalloc.bytes`, `PATCHED_DVM="2964267006 941764"`): expands Dalvik `LinearAlloc` capacity from `32 MB` (`0x02000000`) to **`96 MB`** (`0x06000000`, `MAP_LAZY` + `PROT_NONE`, zero extra physical RAM for apps under 32 MB) so large multi-dex apps (30+ DEX files) do not abort with `LinearAlloc exceeded capacity (33554432)`
  - `core.jar` (`java.lang.Thread`): adds API 21–23 compatibility field `private volatile long nativePeer` (default `0L`) and updates `isAlive()` to check `(vmThread != null) || (nativePeer != 0L)` so thread-convergence / reflection frameworks expecting ART's `Thread.nativePeer` do not throw `NoSuchFieldException`, while keeping `nativePeer == 0L` on real Dalvik threads so native stack/ANR profilers never read a bogus pointer
  - `core.jar` (`java.net.HttpURLConnection`): adds API 19 `protected long fixedContentLengthLong = -1L` and implements `setFixedLengthStreamingMode(long)` (syncing `fixedContentLength` / `fixedContentLengthLong` and checking both in `setChunkedStreamingMode(int)`) so Cronet/HTTP stacks reading `fixedContentLengthLong` do not throw `NoSuchFieldError`
  - `core.jar` (`org.apache.harmony.lang.annotation.AnnotationFactory` & `java.util.ResourceBundle`): synchronizes `AnnotationFactory.cache` `get()`/`put()` (keeping reflection outside the lock to avoid deadlocks) and `ResourceBundle.clearCache()` `WeakHashMap.remove()` calls so concurrent reflection (e.g., Retrofit / proxy annotation parsing) cannot corrupt `WeakHashMap` bucket chains into infinite CPU-spinning loops
  - `DefaultContainerService.dex` (`patches/smali/DefaultContainerService.dex.patch`):
    - Replaces `MeasurementUtils.measureDirectory()` with an iterative, symlink-safe pure-Java implementation (`ArrayDeque` + `File.list()` + `Libcore.os.lstat()`), removing `System.loadLibrary("defcontainer_jni")` so stock BB10 `libdefcontainer_jni.so`'s `openat`/`fdopendir` leak (which exhausts QNX's 1000-FD limit and causes `copyResource()` to receive `null` / fail large APK installs with `-2`) is eliminated
    - Closes `ParcelFileDescriptor.AutoCloseOutputStream` via `IoUtils.closeQuietly()` in `DefaultContainerService$1.copyResource()` on both normal return and exception paths (fixing leaked `vmdl*.tmp` descriptors under `-XX:+DisableExplicitGC`)
  - `services.jar` (`PackageManagerService$FileInstallArgs.copyApk()`): checks `imcs.copyResource()` return value against `PackageManager.INSTALL_SUCCEEDED` (`1`) instead of falling through to `NativeLibraryHelper` and masking copy errors as `-2` (`INSTALL_FAILED_INVALID_APK`)
  - `services.jar` (`LocalDisplayAdapter`) & `newdroid-overlay.sh`: updates default density on 3 GB / `1440×1440` screens from `340 dpi` (`677 dp`, triggers Android `sw600dp` tablet mode) to **`390 dpi`** (`590 dp < 600 dp`, smallest phone-mode DPI on `1440×1440`; customizable via `/accounts/devuser/rootdata/nd-density`, opt-out via `nd-stock-density`)
  - `newdroid-overlay.sh` (`app_ssl_watch()`): also triggers `app_ssl_isolate()` when `/data/app-lib` is newer than the marker or any cached app's `libnds.so` / `libndcrpt.so` is missing from `/data/app-lib/<dir>/`, handling in-place reinstalls and post-boot PackageManager re-extractions

- **All `v13` & `v12` fixes**:
  - `libdvm.so` native thread auto-detach (`dvm-detach.bytes`)
  - `libdexinj.so` QNX `_fork` vs `dlopen` AB-BA deadlock fix
  - GCC `emutls_lock` static initializer fix (`c.so`, `cx.so`, `libzz.so`)
  - Dual-stack IPv4/IPv6 sockets (`net.inet6.ip6.v6only=0`)
  - `core.jar` API 23 `DexPathList` / `JarURLConnectionImpl` + opt-in direct `ByteBuffer` pool
  - `framework.jar` / `services.jar` API 21–23 compatibility additions + camera orientation & software encoder fallback
  - `framework-newdroid23-full.jar`: GLES2/EGL14 `ImageReader` readback consumer (`NdImageReaderGl`)
  - `lib/hw/camera.default.so` square-screen quirk opt-out
- **New in `v13`**:
  - `libandroidloader.so` **`SO_MAX` 128 -> 255** (`cksum 1180299929 38936`, applied in `prep()`, registered in `image_execs()` for QNX `pathtrust`): relocates `sopool[256]` into extended `.bss` (`0x17048..0x2a848`, end `0x2b000`) to prevent `too many libraries` `dlopen` failures and ANRs in heavy apps with embedded web engines and native SDKs
  - `libdexinj.so` **`v4.5`** (`cksum 4026476262 479232`):
    - `DT_NEEDED` BFS fallback in `libandroidloader.so` `linker_dlsym` (`AL_RW_END_OFF=0x2B000u`)
    - `_msize` -> QNX `libc.so.3` `_msize` bridge (fixes V8 allocator crashes)
    - `getrlimit64` infinity normalization (`0xFFFFFFFFFFFFFFFD` -> `~0ull`, fixes libuv/Node `-4096-byte stack` aborts)
    - `__open` / `__openat` Linux open-flag sanitization (`0x000fffc3`, maps `__O_SYNC` -> `O_DSYNC`, fixes `EINVAL` on media/file opens in `libchost.so`)
    - Syncs `nd_iterate_phdr`, `relro_dvm_smart_dlopen`, `JNI_CreateJavaVM`, and `log_soinfo_count` (`used=%u/255`) with the relocated `sopool[256]` (`0x17048`)
    - `.nrelro` `PF_X` rewrites (2-byte aligned): statically-linked Android Bionic `vfork.S` stubs -> return `-1` cleanly; `bstrlib` `bfindreplace(this+4)` null-object guard (`cmp r6, #4; bls`); and `popen()`-to-`shared_ptr<CBString>` empty `CBString("")` fallback on failure
  - `newdroid-overlay.sh`: event-driven `gidwatch` LCD-sleep optimization (zero polling when the display is off)
  - `newdroid-overlay.sh` (`app_ssl_isolate` + `app_ssl_watch`): automatic ELF `.dynstr`-only SONAME isolation (`libcrypto.so` -> `libndcrpt.so`, `libssl.so` -> `libnds.so`) for apps that bundle their own OpenSSL/BoringSSL, preventing pre-Android-7 namespace collisions with `/system/lib/` OpenSSL 1.0.2u. Restores pristine libraries from the APK if leftover manual patches exist, never touches non-ELF metadata or `.rodata`, caches under `/accounts/devuser/rootdata/nd-appssl-cache`, and re-applies automatically after boot scans and app installs (`packages.list` watcher; opt-out via `/accounts/devuser/rootdata/nd-no-appssl`)
  - `vmopts.local`: `-Xms16m`, `-XX:+DisableExplicitGC`, `-Xjitthreshold:1000` (inherits `newdroid-overlay.sh`'s `-Xmx384m`, `HeapMinFree=8m`, `HeapMaxFree=64m`, `HeapTargetUtilization=0.75` defaults to prevent `GC_EXPLICIT`, `GC_FOR_ALLOC`, and `largeHeap` `GC_BEFORE_OOM` freezes)
  - `subproc-reaper.sh`: event-driven idle sub-process reclaimer daemon (blocks on QNX PPS with 0% standby CPU; polls every 12 s in foreground, protects top-task paused sub-processes and Android 4.3 OOM states, keeps 1 warm sub-process in foreground while free RAM ≥ 450 MB, avoids resetting kill-cooldown state on transient service binds, and skips `dumpsys` polling when ≤ 1 match)
  - `bb10-powersave.sh`: event-driven standby powersave daemon (auto-detects Broadcom `wl_bcm_dhd`/`bcm0` for screen-off multicast filters and `PM 2`/`bcn_li_dtim 3`/`pm2_sleep_ret 50` tuning, stops unused legacy daemons, safely trims configured idle main processes after 5 min of screen-off only when CPU-idle over 2 s keeping `:push` alive, and uses exact BB10 PPS + Android `dumpsys audio` call/VoIP detection to guard screen-off Wi-Fi sleep and sub-process trimming)
  - `services.jar` (`NdDigestCache`): in-memory + persistent `/data/system/nd-digest-cache` APK SHA-1 cache keyed by path, size, and mtime (eliminates 12+ s re-hashing on every app launch/card re-open)
  - `services.jar` (`WindowManagerService`): default window/transition/animator scales lowered from `1.0f` to `0.5f` (still overridden by `Settings.Global`)
  - `services.jar` (`LocalDisplayAdapter`): honors `ro.sf.lcd_density` (`120..640`) and defaults to `390 dpi` (`2.4375×`, `590 dp` phone mode) on `>= 1440×1440` screens (customizable via `/accounts/devuser/rootdata/nd-density`, opt-out via `nd-stock-density`)
  - `framework.jar` (`Activity`): makes `finishAndRemoveTask()` invoke private `ndFinishSelf()` (non-virtual) to prevent `StackOverflowError` when subclasses override `finish()` to call `finishAndRemoveTask()`
  - `framework.jar` (`NdCodecMime`): checks `MediaCodecList` once to verify whether `OMX.qcom.video.encoder.avc` supports `0x7fa30c02` before rewriting color formats; preserves MSM8960 behavior and prevents `does not support color format 2141391874` encoder failures on MSM8974 (Passport) by mapping only `COLOR_FormatYUV420Flexible` to `21` (`COLOR_FormatYUV420SemiPlanar`) with repack disabled
  - `framework.jar` (`Camera$Parameters`): remaps landscape (`w > h`) preview requests to `480×480` on square-capable cameras for face-recognition SDK callers to avoid 1.78× vertical stretching and detection timeouts on `1440×1440` screens
  - `framework.jar` (`Resources`): returns `1px` floor for `status_bar_height` (`0x0105000c`) to application UIDs (`>= 10000`) while keeping `0` for system processes
  - `framework-newdroid23-full.jar` (`TransitionInflater`): handles `android.R.transition.*` (`0x010fXXXX`) IDs programmatically so they do not collide with stock Android 4.3 `res/xml/*` resources (fixing `Unknown scene name: words` crashes when inflating `android.R.transition.fade` etc.)
  - `newdroid-overlay.sh` (`IMGVER=44`): `390 dpi` phone-mode default on 3 GB / `1440×1440`, hardened `app_ssl_watch()`, per-app `.nrelro` cache clear on image rebuild, `libandroidloader.so` `sopool` `128 -> 255` (paired with `libdexinj.so` `v4.5`), `-Xmx320m` / `dalvik.vm.heapsize=320m` (`~444 MB` zygote Dalvik VA reservation, `~92 MB` VA savings vs upstream `384m`, `+28 MB` net VA headroom after `+64 MB` LinearAlloc expansion; `HeapGrowthLimit=192m` unchanged, overrideable via `vmopts.local`), restored 3 GB RAM `ro.hwui.*` caches (`36m/24m/16m`, flushrate `0.5`, `1024×1024` / `2048×512` glyph atlases), `ro.sf.lcd_density` (tracked in `imgsig`), and `vmopts.local` regex allowing `+` and `,`
  - `install-sudo.sh` *(included in the merged release tarball)*: self-contained HTTPS bootstrap installer for minimal `apk` + `bb10-rootd` (`sudo`, no Rubus GUI) so `sh deploy.sh` works directly from a non-root shell (`$` / Term49) on other rooted BB10 devices

## Source Code & Patches (Review / Upstream Merge)

- [`PATCHES.md`](PATCHES.md) — maintainer review guide separating general runtime fixes (Section A) from device-/app-specific workarounds (Section B)
- [`src/`](src/) — `NdImageReaderGl.java`/`.smali` and `NdDigestCache.java`/`.smali`
- [`patches/overlay/newdroid-overlay.sh.patch`](patches/overlay/newdroid-overlay.sh.patch) — unified diff for `newdroid-overlay.sh`
- [`patches/smali/`](patches/smali/) — unified smali diffs for `core.jar`, `framework.jar`, `services.jar`, `framework-newdroid23-full.jar`, and `newdroid23-classes-stable.txt`
- [`patches/native/`](patches/native/) — reproducible `libandroidloader.so` (`patch_libandroidloader.py`), `libchost.so` (`patch_libchost.py`), and `libdexinj.so` (`patch_libdexinj.py` + `patch_libdexinj_v45.py` + `patch_libdexinj_v46.py` + `patch_libdexinj_v47.py`) patchers, `dvm-detach.bytes`, `dvm-linearalloc.bytes`, `dvm-frag.bytes`, `dvm-concstart.bytes`, `dvm-markstack.bytes`, `libc-stacksize.bytes`, and `emutls-lock.md`

## Requirements

- Rooted BlackBerry 10 phone running **OS `10.3.3.3216`**
- Root SSH access enabled (or copy the unpacked package directly onto the phone)
- At least ~280 MB free storage on `/accounts`

## Quick Deploy (`deploy.sh`)

`deploy.sh` is a single unified POSIX `sh` installer supporting both **remote SSH deployment** (from macOS/Linux) and **local on-device installation** (directly on a rooted BlackBerry 10 device).

### Option 1: Remote SSH from a Computer

```sh
# From the merged release tarball:
tar xzf bb10-android6-runtime-v14-merged.tar.gz
cd bb10-android6-runtime-v14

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

Stock BlackBerry 10 QNX has no `gzip` binary for `tar xzf`, and has no `id` binary (`deploy.sh` falls back to `pidin -p $$ -F '%U'` and root writability checks). Unpack with Python 3.2 as the normal user (`$`) and run `sh deploy.sh`:

```sh
cd /accounts/1000/shared/downloads
PYTHONHOME=/base/usr /base/usr/bin/python3.2 -c "import tarfile; tarfile.open('bb10-android6-runtime-v14-merged.tar.gz').extractall()"
cd bb10-android6-runtime-v14
sh deploy.sh
```

When run from a non-root shell (`$` / Term49), `deploy.sh` automatically:
1. Installs minimal `apk` + `bb10-rootd` (`sudo`) via the bundled `install-sudo.sh` if `sudo` is not present yet (on **AutoRoot v2/v3**, reboot once if prompted and re-run `sh deploy.sh`; **AutoRoot v4** starts immediately).
2. Re-execs itself as root via `/accounts/1000/shared/misc/apk/sudo` using its full path (required because `bb10-rootd` executes commands with working directory `/`).

Manual equivalents (if you prefer explicit elevation or root SSH):

```sh
# Via bb10-rootd sudo (non-root shell / Term49)
cd /accounts/1000/shared/downloads/bb10-android6-runtime-v14
/accounts/1000/shared/misc/apk/sudo sh "$PWD/deploy.sh" --local

# Or directly from a root SSH shell (#): python3.2 disables -c for euid 0, and
# freshly unpacked scripts need pathtrust before running via sh.
cd /accounts/1000/shared/downloads
cat > /tmp/u.py <<'EOF'
import tarfile
tarfile.open('bb10-android6-runtime-v14-merged.tar.gz', 'r:gz').extractall()
EOF
/proc/boot/pathtrust '!/tmp/u.py' 2>/dev/null || true
PYTHONHOME=/base/usr /base/usr/bin/python3.2 /tmp/u.py && rm -f /tmp/u.py
/proc/boot/pathtrust '!/accounts/1000/shared/downloads/bb10-android6-runtime-v14/deploy.sh'
sh /accounts/1000/shared/downloads/bb10-android6-runtime-v14/deploy.sh --local
```

When `bb10-rootd` is present, `deploy.sh` installs the boot hook to `/accounts/1000/shared/misc/apk/rootd/boot.d/50-newdroid.sh`; on AutoRoot root-SSH-only devices without `bb10-rootd`, it falls back to `/var/addons/bb10-newdroid/init/start.sh` and runs `pathtrust` automatically.

Supports `--skip-sudo`, `--skip-webview`, `--skip-reaper`, `--skip-powersave`, `--skip-vmopts`, `--force-vmopts`, and `--webview-hw`.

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
