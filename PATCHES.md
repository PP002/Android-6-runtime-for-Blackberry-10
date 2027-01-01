# Patch Overview & Source Guide (`bb10-newdroid` `r350` -> `v14`)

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
| `payload.zip`: `var/android/ndstage/bin/dvm-linearalloc.bytes` | `patches/native/dvm-linearalloc.bytes`, `patches/native/dvm-linearalloc.md` | A |
| `payload.zip`: `var/android/ndstage/bin/dvm-concstart.bytes` | `patches/native/dvm-concstart.bytes`, `patches/native/dvm-concstart.md` | A |
| `payload.zip`: `var/android/ndstage/bin/dvm-frag.bytes` | `patches/native/dvm-frag.bytes`, `patches/native/dvm-frag.md` | A |
| `payload.zip`: `var/android/ndstage/bin/dvm-markstack.bytes` | `patches/native/dvm-markstack.bytes`, `patches/native/dvm-markstack.md` | A |
| `payload.zip`: `var/android/ndstage/bin/libc-stacksize.bytes` | `patches/native/libc-stacksize.bytes`, `patches/native/libc-stacksize.md` | A |
| `payload.zip`: `var/android/ndstage/lib/libdexinj.so` | `patches/native/patch_libdexinj.py` -> `patches/native/patch_libdexinj_v49.py` | A |
| `nd-hosts-block.txt` | `runtime/nd-hosts-block.txt` | A + B |
| `lib/libandroidloader.so` (patched on-device in `prep()`) | `patches/native/patch_libandroidloader.py`, `patches/overlay/newdroid-overlay.sh.patch` | A |
| `lib/libchost.so` (patched on-device in `prep()`) | `patches/native/patch_libchost.py`, `patches/overlay/newdroid-overlay.sh.patch` | A |
| `payload.zip`: `var/android/ndstage/lib/c.so` | `patches/native/emutls-lock.md` | A |
| `payload.zip`: `var/android/ndstage/lib/cx.so` | `patches/native/emutls-lock.md` | A |
| `payload.zip`: `var/android/ndstage/lib/libzz.so` | `patches/native/emutls-lock.md` | A |
| `payload.zip`: `var/android/ndstage/app/DefaultContainerService.dex` | `patches/smali/DefaultContainerService.dex.patch` | A |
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

### 1. `libdvm.so` Native Thread Auto-Detach, `LinearAlloc` (`32 -> 96 MB`), Fragmentation Buffer, Proportional `CONCURRENT_START` & Mark-Stack Sizing
- **Files**: `patches/native/dvm-detach.md`, `patches/native/dvm-detach.bytes`, `patches/native/dvm-linearalloc.md`, `patches/native/dvm-linearalloc.bytes`, `patches/native/dvm-frag.md`, `patches/native/dvm-frag.bytes`, `patches/native/dvm-concstart.md`, `patches/native/dvm-concstart.bytes`, `patches/native/dvm-markstack.md`, `patches/native/dvm-markstack.bytes`, `patches/overlay/newdroid-overlay.sh.patch`
- **What it fixes**: Prevents Dalvik from aborting when a JNI-attached native thread exits without calling `DetachCurrentThread()`, expands Dalvik's `LinearAlloc` capacity from `32 MB` (`0x02000000`) to **`96 MB`** (`0x06000000`) so large multi-dex apps (30+ DEX files) do not abort with `LinearAlloc exceeded capacity (33554432)`, adds a **`32 MB` `mspace` expansion buffer** in `setIdealFootprint()` (`0xa2c3c`) while preserving `hs->softLimit` so fragmented `4–10 MB` allocations succeed without triggering `400–821 ms` STW `GC_FOR_ALLOC` pauses, replaces stock Android 4.3's hardcoded `128 KB` `CONCURRENT_START` margin with **`50%`** of free headroom (`48 MB` on `96 MB` headroom, `6 MB` on `12 MB` headroom) so `GC_CONCURRENT` sweeps keep ahead of rapid allocation bursts, and changes `dalvik-mark-stack` from `maximumSize / 3` (`128 MB` at `-Xmx384m`) to **`maximumSize >> 4`** (`24 MB` at `-Xmx384m`, reclaiming **`104 MB` 32-bit VA** per process).
- **How**: Applies the 44-byte auto-detach patch (`DVM_DETACH_OFF=466004`), 4-byte `LinearAlloc` patch (`DVM_LINEARALLOC_OFF=437560`), 44-byte fragmentation buffer patch (`DVM_FRAG_OFF=666684`), 20-byte `CONCURRENT_START` patch (`DVM_CONCSTART_OFF=671332`), and 12-byte mark-stack patch (`DVM_MARKSTACK_OFF=668360`) on top of upstream's `DVM_OFF=615028` vtable patch. Updated combined `PATCHED_DVM` checksum is **`124496507 941764`**.
- **Opt-out**: `touch $RD/nd-stock-dvm` and rebuild the image.

### 1b. `native/lib/libc.so` Default `pthread` Stack Size (`1024 KB -> 384 KB`, `IMGVER=53`–`54`)
- **Files**: `patches/native/libc-stacksize.md`, `patches/native/libc-stacksize.bytes`, `patches/native/patch_libdexinj_v48.py`, `runtime/newdroid-overlay.sh`
- **What it fixes**: Stock BB10 Bionic `libc.so` (`3013104895 294088`) reserves `1024 KB` per secondary thread in `pthread_attr_init()` (`0x10ffe`), and QNX `libc.so.3` likewise reserves `1028 KB` per secondary thread, consuming `~207–236 MB` of 32-bit VA across ~190–299 threads in heavy multi-DEX + embedded web engine processes even though measured peak touched stack is `40 KB` (97% `<= 28 KB`). Lowers both the Bionic default (`libc-stacksize.bytes`) and the QNX default (`libdexinj v4.8` hooking `pthread_attr_init` and non-`libdvm` `pthread_create(attr == NULL)`) to **`384 KB`** (`0x60000`, `9.6×` safety margin), reclaiming **`~120–140 MB` VA** from QNX threads on top of Bionic threads while keeping the `8 MB` main-thread stack and explicit `pthread_attr_setstacksize()` callers untouched. This allows raising `-Xmx` / `dalvik.vm.heapsize` from `384m` to **`448m`** (`+64 MB` Java heap + `+4 MB` mark-stack = `+68 MB` VA) with a net **`~50–70 MB` more free VA** than `IMGVER=53`.
- **How**: Applies the 4-byte Thumb-2 patch at `LIBC_STACK_OFF=69630` (`0x10ffe`: `4ff48012` -> `4ff4c022`), producing `PATCHED_LIBC="3273307014 294088"` (registered in `image_execs()` for QNX `pathtrust`), paired with `libdexinj v4.8` runtime hooks.
- **Opt-out**: `touch $RD/nd-stock-libc` (disables both the Bionic patch on rebuild and the QNX `libdexinj v4.8` stack hook).

### 1c. Adreno 330 `eglsub-egl_oem.so` `HAL_PIXEL_FORMAT_YV12` Pitch Alignment Guard (`IMGVER=54`–`55`)
- **Files**: `patches/native/patch_libdexinj_v49.py`
- **What it fixes**: On Adreno 330 (`rev >= 0x14a`), `eglsub-egl_oem.so`'s `CreateImage` sets `needs_copy = 0` whenever `buf->stride` is 32-byte aligned, and `GetImageAttributes` then ignores `buf->stride` and sets `Y_pitch = ALIGN(width, 16)` and `U/V_pitch = ALIGN(Y_pitch >> 1, 16)`. For widths such as `540` (`Y=544`, `U/V=272`) or `720` (`Y=736`, `U/V=368`) where `stride` is not 64-byte aligned (or mismatches `ALIGN(width, 16)`), chroma pitch is not 32-byte aligned on Adreno 330 hardware, causing diagonal color stripes during `YV12` video playback.
- **How**: `libdexinj v4.9` hooks `egl14.so`'s **`os_lib_getaddr`** (from `libOSUser.so`, a tail call to `dlsym`, which `egl14.so` uses to resolve `"eglSubDriverMain"`) alongside `dlsym` (verified via `ANDROID_IMAGE_MAGICID`), wraps `driver->CreateImage` (`+0x70`), and for `EGL_NATIVE_BUFFER_ANDROID` (`0x3140`) `HAL_PIXEL_FORMAT_YV12` (`0x32315659`) buffers whose `stride` is 32-byte aligned but not 64-byte aligned (or `stride != ALIGN(width, 16)`), temporarily sets `stride | 16` under a dedicated spinlock across `CreateImage` and immediately restores `orig_stride` — steering only affected buffers onto Qualcomm's built-in 32-byte-aligned copy path while keeping `576×1024` and other clean widths zero-copy. `v4.9` also changes `nd_flush_thread` from 15s to 30s and adds an unlocked slot pre-check in `nd_flush_all_pass` (`cksum 3127220760 487424`).
- **Opt-out**: `touch $RD/nd-stock-eglsub`.

### 1e. `NRELRO_VER`-Gated `.nrelro` Preservation & RAM-Aware Heap/Glyph Tuning (`IMGVER=55`–`56`)
- **Files**: `runtime/newdroid-overlay.sh`, `patches/overlay/newdroid-overlay.sh.patch`
- **What it fixes**:
  - Gates per-app `/data/data/*/cache/.nrelro` cleanup on `$RD/nd-nrelro-ver` (`NRELRO_VER=45`) instead of wiping `.nrelro` on every `IMGVER` rebuild, avoiding ~20–30 s first-launch `.so` rewrites across upgrades that do not change `.nrelro` rewrite rules (`IMGVER=56` captures `_prev_sig` before `rm -f $W/payload.cksum` in `prep()`).
  - Uses RAM-aware heap tuning (`3 GB`: `-Xmx448m`, `HeapMinFree=16m`, `HeapMaxFree=160m`, `HeapTargetUtilization=0.60`; `2 GB`: `-Xmx384m`, `HeapMinFree=12m`, `HeapMaxFree=64m`, `HeapTargetUtilization=0.70`) so heavy `largeHeap` apps grow soft limits to ~433 MB on 3 GB devices instead of clamping at 354 MB, while preventing RAM bloat on 2 GB devices.
  - Raises `ro.hwui.text_small_cache_width` to `2048` (`2 MB` glyph atlas) on 3 GB devices and `ro.hwui.text_small_cache_height` to `1024` (`1 MB` glyph atlas) on 2 GB devices to stop CJK glyph eviction/re-rasterization during feed scrolling.
  - Restores **`340 dpi`** (`2.125×`, `677 dp >= 600 dp` Android `sw600dp` tablet/Pad mode) as the default on 3 GB / `1440×1440` screens (`IMGVER=56`; overrideable via `$RD/nd-density`, e.g. `390` for phone mode; opt-out via `$RD/nd-stock-density`).

### 1d. `framework.jar` `TextureView.destroySurface()` Null / `RuntimeException` Guard (`IMGVER=54`)
- **Files**: `patches/smali/framework.jar.patch`
- **What it fixes**: Guards `mSurface != null` before calling `detachFromGLContext()` and `release()` inside `TextureView.destroySurface()`, and catches `RuntimeException` from `detachFromGLContext()` so teardown after an already-lost/detached EGL context no longer crashes the app.

### 2. `libdexinj.so` QNX `_fork` vs `dlopen` AB-BA Deadlock Fix + `v4.6` Compatibility Patches
- **Files**: `patches/native/patch_libdexinj.py` (stage 1), `patches/native/patch_libdexinj_v46.py` (stage 2; supersedes `patch_libdexinj_v45.py`)
- **Stage 1 (`patch_libdexinj.py`)**: Replaces `fg_fork_begin.part.0` (`0x11160..0x113d8`) and `fg_fork_end` (`0x113d8..0x114a8`) so QNX `_fork` backs off using `pthread_mutex_trylock(&_dl_list_mutex)` instead of deadlocking with concurrent `dlopen`.
- **Stage 2 (`patch_libdexinj_v46.py`)**: Appends an ARM Thumb payload (`6076/16384` bytes in a new `PT_LOAD` segment at `0x77000`, BSS bumped to `0x76EC8`) preserving all `v4.5` fixes (1–6) and adding three `v4.6` fixes (7–9):
  1. **`DT_NEEDED` BFS in `libandroidloader.so` `linker_dlsym`**: Patches RW `libdl_symtab[3]` (`al_base + 0xa2ac`) to fall back across `DT_NEEDED` dependencies (`si->dynamic`), resolving transitive native symbols missed by single-library lookup (e.g. image codecs). `AL_RW_END_OFF` is extended to `0x2B000u` to cover relocated `sopool[256]`.
  2. **`_msize` -> QNX `libc.so.3` `_msize` bridge**: Intercepts `"_msize"` inside the `dlsym` wrapper and lazily resolves QNX `libc.so.3`'s `_msize`, fixing heap allocator `malloc_usable_size` crashes in modern JS engines (V8).
  3. **`getrlimit64` infinity normalization**: Hooks `libchost.so`'s `getrlimit64` import and maps QNX `RLIM64_INFINITY` (`0xFFFFFFFFFFFFFFFD`; any value `>= 0x40000000`) to `~0ull` so the truncated 32-bit low word matches Linux `RLIM_INFINITY` (`0xFFFFFFFF`), fixing libuv/Node `-4096-byte stack` thread-creation aborts.
  4. **`__open` / `__openat` Linux open-flag sanitization**: Tightens `libdexinj.so`'s `__open` wrapper mask (`0x158a0`) from `0x007fffc3` to `0x000fffc3` and hooks `__openat` entry (`0x15a40`) to map `__O_SYNC` (`0x00100000`) -> `O_DSYNC` (`0x00001000`) and mask with `0x000fffc3`. Prevents BB10 `libchost.so` `translate_open_flags` from returning `-1`/`EINVAL` on bits 20–22 (`__O_SYNC`, `O_PATH`, `__O_TMPFILE`).
  5. **`libandroidloader.so` relocated `sopool[256]` sync (`SO_MAX=255`)**: Updates `nd_iterate_phdr` (`0xe234`, `0xe23c`, `0xe2c8`), `relro_dvm_smart_dlopen` (`0x1d6e0`), `JNI_CreateJavaVM` diagnostic (`0x26b8a`, `0x26b96`), and `log_soinfo_count` format string (`0x4853f`) from `0xaa58` / `128` to `0x17048` / `255`.
  6. **`.nrelro` `PF_X` binary compatibility rewrites (`v4.4` / `v4.5`)**: Hooks `relro_strip_copy` (`0x175a8`: displaced `movw r2, #0x1ed`) to scan `PF_X` `PT_LOAD` segments of ELF32 LE binaries (2-byte aligned) for:
     - **(A) Bionic `vfork.S` stubs**: Statically-linked Android Bionic `vfork.S` (`mrc p15, #0, r3, c13, c0, #3; ldr r3, [r3, #4]; mov r0, #0; str r0, [r3, #0xc]` followed by raw Linux `svc #0` `__NR_vfork = 190`). Rewrites hybrid Thumb stubs (`bx pc`) to `movs r0, #0; mvns r0, r0; bx lr` and pure ARM stubs to `mvn r0, #0; bx lr` so callers receive `-1` cleanly instead of crashing with `SIGSEGV` at `0x4`.
     - **(B) `bstrlib` `bfindreplace(this+4)` null-object guard**: Matches the 20-byte Thumb-2 sequence checking only `cbz r6` and widens the guard to `cmp r6, #4; bls` so `CBString*(NULL) + 4` returns `-1` cleanly instead of crashing with `SIGSEGV` at `0xc`.
     - **(C) `popen()` -> `shared_ptr<CBString>` empty-string fallback**: Redirects the failure branches of `popen()`-to-`shared_ptr<CBString>` helpers that would otherwise return `NULL` so they fall through to `CBString(NULL)`, constructing a valid empty `CBString("")` for callers that dereference the returned string unconditionally.
     `newdroid-overlay.sh` clears stale per-app `.nrelro` caches on image rebuild so upgraded devices regenerate twins automatically.
  7. **Zygote `RLIMIT_NOFILE` raise (`1000 -> 4096`, `v4.6`)**: Raises QNX `RLIMIT_NOFILE` (`5`) soft/hard limits to `4096` via `setrlimit64` during `libchost.so` `getrlimit64` hooking at Zygote init so `system_server` and forked Android apps inherit 4096 per-process FDs.
  8. **Shadow-mmap for `procnto` 3,000-FD protection (`v4.6`, optimized in `IMGVER=50`)**: Hooks `libchost.so` `mmap64` / `munmap` / `msync`. Keeps the first 64 concurrent small regular-file mappings per process native (passing through `/dev/shmem`, `PROT_EXEC`, `MAP_FIXED`, `uid == 0`, `> 64 KB` unless `EMFILE`/`ENFILE`, and multi-process sync suffixes `-shm`/`.gxi`/`.lxi`/`.mmb`/`LOCK`; skips `iofdinfo` for `MAP_PRIVATE`). Uses O(1) `[min_addr, max_addr_end)` + `max_slot` + `real_small_used` fast-paths in `munmap`/`msync`, 4-byte word FNV-1a dirty detection, synchronous `pwrite64` flush on `munmap`/`msync`, a lazy 15 s background flush thread, and an `atexit` flush handler.
  9. **`nd_pipe` -> `AF_UNIX` `socketpair` hook (`v4.6`, `IMGVER=48`)**: Hooks `pipe` imports in `libutils`, `libjavacore`, `libandroid_runtime`, `libcutils`, `libchromium_net`, `libchost`, `c.so`, `cx.so`, and `libzz.so`, routing them through plain `libsocket.so.3` `socketpair(AF_UNIX, SOCK_STREAM, 0, fds)` (no `shutdown()`, fallback `libc.so.3` `pipe()`) to prevent Android `Looper` / `HandlerThread` pipes from exhausting QNX `/proc/boot/pipe`'s 500-FD system-wide limit.
- **Usage**:
  ```sh
  python3 patches/native/patch_libdexinj.py <upstream_libdexinj.so> /tmp/libdexinj_stage1.so
  python3 patches/native/patch_libdexinj_v46.py /tmp/libdexinj_stage1.so <output_libdexinj.so>
  ```
  Produces byte-for-byte identical output (`cksum 3593650349 487424`) to `var/android/ndstage/lib/libdexinj.so` in `runtime/payload.zip`.

### 2b. `libandroidloader.so` `SO_MAX` Expansion (`128` -> `255`, `IMGVER=41`)
- **Files**: `patches/native/patch_libandroidloader.py`, `patches/overlay/newdroid-overlay.sh.patch`
- **What it fixes**: Stock BB10 Android 4.3 `libandroidloader.so` (`cksum 1997031209 38936`) hardcodes `sopool[128]` (`SO_MAX = 128`). Heavy apps combining an embedded web engine with camera/ML/native SDK libraries exhaust all 128 slots (`ERROR: too many libraries when loading ...`), causing `UnsatisfiedLinkError` and fallback `dlopen` deadlocks/ANRs.
- **How**: Keeps file size unchanged (`38936` bytes), extends `PT_LOAD[1].p_memsz` (`0xcf6c` -> `0x2112c`), `.bss` `sh_size` (`0xcb20` -> `0x20ce0`), and `.dynsym` end symbols (`0x16e40` -> `0x2b000`), keeps `freelist` (`0xaa50`) and `socount` (`0xaa54`) in place, relocates `sopool[256]` from `0xaa58` (`0x9c00` bytes) to `0x17048` (`0x13800` bytes), raises `alloc_info` cap `0x80` -> `0xff`, and registers `lib/libandroidloader.so` in `image_execs()` for QNX `pathtrust`. Applied and verified in `prep()` (`PATCHED_AL="1180299929 38936"`).

### 2c. `libchost.so` `SOCK_CLOEXEC` / `SOCK_NONBLOCK` Emulation, POSIX `F_SETFD` Return & Pipe-via-Socketpair (`IMGVER=45`–`47`)
- **Files**: `patches/native/patch_libchost.py`, `patches/overlay/newdroid-overlay.sh.patch`
- **What it fixes**:
  1. BB10's `/system/lib/libchost.so` (`cksum 3537183448 86152`) translates Linux socket types in `translate_sock_type` (`0x10f98`), which accepts only `1..5` and rejects `SOCK_CLOEXEC` (`0x80000`) / `SOCK_NONBLOCK` (`0x800`) as `-1`. QNX `socket()` then returns `EPROTONOSUPPORT` (Linux errno `93` / `-93`) instead of `EINVAL` (`22`), aborting callers that expect Linux socket flags or `EINVAL` fallback (e.g., FFmpeg/VCN `ff_socket()` streaming connections).
  2. QNX's `fcntl(fd, F_SETFD, FD_CLOEXEC)` returns the previous FD flag value (`1` when `FD_CLOEXEC` was already set) instead of POSIX/Linux `0`, tripping Chromium 106 Perfetto's `PERFETTO_CHECK(fcntl_res == 0)` trap (`unix_socket.cc:343`).
  3. QNX `/proc/boot/pipe` caps out at 500 pipe FDs (~250 pipes) across the entire OS; heavy multi-process Android apps exhaust it and cause `EMFILE` across both Android apps and native shells.
- **How**: Extends `PT_LOAD[0]` (`PF_R|PF_X`) into the zero-filled cave `0x13850..0x13980` (file size unchanged at `86152` bytes), installs Thumb-2 wrappers for `host_socket` (`0x112f4`) and `host_socketpair` (`0x1135c`) to strip `0x80800` and apply `FD_CLOEXEC` (`F_SETFD=2, arg=1`) and QNX `O_NONBLOCK` (`0x80` via `F_GETFL=3` / `F_SETFL=4`) through ARM `PLT[fcntl]` (`0x6d08 -> GOT 0x1555c`), hooks `host___fcntl64` `case F_SETFD` (`0xbcb2`) to normalize any non-negative return to `0`, and routes `host_pipe` (`0x0c074`) and `host_pipe2` (`0x0c0bc`) through plain `socketpair(AF_UNIX, SOCK_STREAM, 0, fds)` (no `shutdown()`, falling back to `PLT[pipe]` at `0x5f68` on error). Registered in `image_execs()` for QNX `pathtrust` and verified in `prep()` (`PATCHED_CHOST="1364508367 86152"`, opt-out: `$RD/nd-stock-chost`).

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
- **What it does**: Appends `-Xms16m`, `-XX:+DisableExplicitGC`, and `-Xjitthreshold:200` (11 total VM options, within `libdexinj.so`'s 16-option cap; pairs with `newdroid-overlay.sh`'s `-Xmx384m`, `HeapMinFree=12m`, `HeapMaxFree=96m`, and `HeapTargetUtilization=0.70`). Accelerates JIT compilation of hot UI/scroll/playback methods, eliminates 697–2032 ms `GC_EXPLICIT` pauses and `GC_FOR_ALLOC` thrashing during camera/video workloads while giving `200–230 MB` `largeHeap` apps a `96 MB` headroom (`48 MB` inter-GC budget and `48 MB` concurrent runway with `50%` `dvm-concstart`), and cuts `GC_CONCURRENT` frequency by ~33–50%. `newdroid-overlay.sh` accepts `+` and `,` in the `vmopts.local` filter regex. `deploy.sh` automatically upgrades previous default `vmopts.local` files (`1339510917 70`, `682611364 121`, `1577324310 98`, `1642150572 98`, `1611742543 51`) while keeping custom edits.

### 7. Event-Driven Idle Sub-Process Reclaimer (`subproc-reaper.sh`)
- **File**: `runtime/subproc-reaper.sh` (installed to `/var/addons/nd-subproc-reaper/init/start.sh`)
- **What it fixes**: Heavy multi-process Android apps accumulate idle background sub-processes (e.g., `:appbrand0..3`, each hosting its own Chromium/V8 instance), which can push BB10 free RAM below the 200 MB `MemoryMonitor` severe threshold and trigger a force-stop of the entire foreground app.
- **How**: Blocks on QNX PPS (`/pps/services/android/status?wait,delta`) with 0% CPU and zero wakeups in standby. In foreground with `FreeMem >= 450 MB`, polls every `12 s`, keeps 1 warm preloaded sub-process alive, and skips spawning `dumpsys` when ≤ 1 matching sub-process exists (avoiding AMS lock contention and respawn churn). Scans the full top `TaskRecord` `Hist #` stack plus `mFocusedActivity`/`mResumedActivity`/`mLastPausedActivity` so a sub-process paused behind a main-process activity (e.g. camera/verification UI) stays protected, and respects Android 4.3 OOM states (`adj=fore`, `adj=vis `, `adj=prcp`, `adj=prev`, `(top-activity)`, `(visible)`, `(perceptible)`, `(previous)`, `(fg-service)`, `(bound-fg)`). Only clears the `crashCount=2` respawn cooldown counter on real activity protection (never on transient service binds), eliminating kill/respawn storms. Foreground tick threshold is `REQ=2` (24 s) or `REQ=1` (12 s) below `450 MB`, and `REQ=1` when leaving Android.

### 7b. `NdDigestCache`, `0.5x` Default Animation Scales & 1440×1440 HWUI/Glyph Caches (`IMGVER=36`–`37`)
- **Files**: `src/java/com/android/server/pm/NdDigestCache.java`, `src/smali/com/android/server/pm/NdDigestCache.smali`, `patches/smali/services.jar.patch`, `patches/overlay/newdroid-overlay.sh.patch`, `runtime/newdroid-overlay.sh`
- **What it fixes**:
  - `NdDigestCache` caches `QNXInstallerService.computeDigest()` SHA-1 results in memory and under `/data/system/nd-digest-cache` (moved from `/data/install/.nd-digest-cache` in `IMGVER=37` because BB10's `AndroidConfig.getPackageDnOfInstalledApplication()` expects every entry in `/data/install/` to end in `.SHA1`, crashing `com.android.systemapps` on focus changes otherwise), keyed by path, file size, and mtime, eliminating ~12.8 s APK re-hashing on every app launch/card re-open.
  - `WindowManagerService` lowers default `mWindowAnimationScale`, `mTransitionAnimationScale`, and `mAnimatorDurationScale` from `1.0f` to `0.5f` (still overridden by `Settings.Global`).
  - `newdroid-overlay.sh` (`IMGVER=36`) populates `ro.hwui.*` texture/layer caches (`72m`/`48m`) and `2048×1024` font glyph atlases in `/system/build.cfg` for 1440×1440 (480 DPI) CJK rendering.

### 7c. App-UID `1px` Floor for `status_bar_height` & `RelativeLayout.onMeasure` Null Guard (`framework.jar`, `IMGVER=37`, `IMGVER=49`)
- **Files**: `patches/smali/framework.jar.patch` (`android/content/res/Resources.smali`, `android/widget/RelativeLayout.smali`)
- **What it fixes**:
  - `RelativeLayout.onMeasure()` (`IMGVER=49`): guards `mLayoutParams != null` before reading `mLayoutParams.width` / `mLayoutParams.height` (matching AOSP 4.4+/6.0), preventing `NullPointerException` crashes when apps measure an unattached `RelativeLayout` directly.
  - BB10 reports `status_bar_height` (`0x0105000c`) as `0.0dp` (`0px`) with a 0-height `StatusBar` frame. Fullscreen/translucent-status apps that query `getDimension*` for `status_bar_height` treat `<= 0` as missing—either falling back to a hardcoded `25dp` (`82px`) offset (pushing secondary/collapsed headers down so they peek out under the real action bar) or retrying and aborting top-padding setup (leaving top list items occluded under the action bar).
  - For application processes (`Process.myUid() >= 10000`), `Resources.getDimension`, `getDimensionPixelOffset`, and `getDimensionPixelSize` return `1.0f` / `1` when `id == 0x0105000c` resolves to `<= 0`, while keeping `0` for system processes (`system_server`, `com.android.systemapps`). The `Process.myUid()` check runs outside the `mAccessLock` monitor block to satisfy Dalvik verification.

### 7d. `ro.sf.lcd_density` Support, RAM-Aware HWUI Caches, Dalvik 32-bit VA Headroom, GC & Standby Powersave (`IMGVER=38`–`50`)
- **Files**: `patches/smali/services.jar.patch` (`LocalDisplayAdapter$LocalDisplayDevice.smali`, `PackageManagerService$FileInstallArgs.smali`), `runtime/newdroid-overlay.sh`, `runtime/vmopts.local`, `runtime/subproc-reaper.sh`, `runtime/bb10-powersave.sh`, `deploy.sh`
- **What it fixes**:
  - `LocalDisplayAdapter$LocalDisplayDevice.getDisplayDeviceInfoLocked()` now honors `ro.sf.lcd_density` (`120..640`) and defaults to **`390 dpi`** (`2.4375×`, `590 dp < 600 dp` phone mode) on `>= 1440×1440` (`densityDpi >= 480`) screens so adaptive apps render compactly (including top/bottom bars) without triggering Android `sw600dp` tablet mode (which `340 dpi` / `677 dp` did). Lower-resolution models (Q5/Q10/Classic/Z10/Z30/Leap) keep native density untouched. Override via `/accounts/devuser/rootdata/nd-density` or opt out via `nd-stock-density` (both tracked in `imgsig()` as of `IMGVER=39`).
  - `IMGVER=40` lowered Dalvik's max large-heap ceiling (`-Xmx` / `dalvik.vm.heapsize`) from `384m` to `224m`, `IMGVER=44` tuned it to `320m`, and `IMGVER=50` restores **`384m`** with `HeapTargetUtilization=0.75`, `HeapMinFree=8m`, and `HeapMaxFree=64m` (`HeapGrowthLimit=192m` unchanged; overrideable via `$RD/vmopts.local`). At `0.75`, small/helper processes keep only `10–20 MB` free (`FreeMem ~900+ MB`), while `200–230 MB` `largeHeap` apps receive a `64 MB` runway so `GC_CONCURRENT` sweeps (~30–50 ms pause) complete cleanly without falling back to `850–1065 ms` STW `GC_FOR_ALLOC` pauses.
  - `newdroid-overlay.sh` (`IMGVER=42`–`44`) dynamically sizes `ro.hwui.*` caches based on total RAM (`>= 2500 MB`: restored `36m/24m/16m` flushrate `0.5` with `1024×1024` / `2048×512` glyph atlases for smooth `1440×1440` rendering alongside `-Xmx320m` VA headroom; `< 2500 MB`: `24m/16m/8m` flushrate `0.6` with `1024×512` / `1024×1024` glyph atlases).
  - `vmopts.local` keeps `-XX:+DisableExplicitGC` and defers heap sizing to `newdroid-overlay.sh`'s `8m/48m/0.4` defaults to prevent `GC_EXPLICIT` and `GC_FOR_ALLOC` freezes.
  - `subproc-reaper.sh` fixes case-insensitive `[Mm][Bb]` RAM parsing, protects top-task paused sub-processes and Android 4.3 OOM states, keeps 1 warm sub-process above `450 MB`, and avoids resetting kill-cooldown state on transient service binds; `deploy.sh` starts it after `newdroid-overlay.sh install` so its PPS fd binds to the active `android_core`.
  - `bb10-powersave.sh` packages the event-driven standby powersave addon (zero-wakeup backlight PPS listener, auto-detected Broadcom `wl_bcm_dhd`/`bcm0` multicast filters + `PM 2`/`bcn_li_dtim 3`/`pm2_sleep_ret 50` screen-off tuning and `PM 2`/`bcn_li_dtim 0`/`pm2_sleep_ret 200` on screen-on, stops `standbymon` + unused legacy daemons, and safely trims configured idle main processes after 5 min of screen-off only when CPU-idle over 2 s, keeping `:push` alive). Uses exact BB10 PPS fields plus Android `dumpsys audio` focus/mode detection in `call_or_audio_active()` to guard `wifi_screen_off()`, `trim_idle_subprocs()`, and `trim_idle_main_procs()` so active voice/video calls never drop when the screen dims or turns off.

### 7e. Automatic Bundled-OpenSSL `.dynstr` SONAME Isolation (`newdroid-overlay.sh`)
- **Files**: `runtime/newdroid-overlay.sh`, `patches/overlay/newdroid-overlay.sh.patch`
- **What it fixes**: Android 6 lacks Android 7+ linker namespaces, so apps bundling their own OpenSSL/BoringSSL (`libcrypto.so`, `libssl.so`) collide with `/system/lib/` OpenSSL 1.0.2u and fail to resolve symbols at `dlopen()` time.
- **How**: `app_ssl_isolate()` scans `/data/app-lib/*` for apps shipping `libcrypto.so` or `libssl.so`, restores pristine `.so` files from the APK if leftover extra `.so` files indicate an earlier manual patch, and rewrites **only** ELF `.dynstr` entries (`libcrypto.so` -> `libndcrpt.so`, `libssl.so` -> `libnds.so`, identical byte lengths) — leaving non-ELF metadata files and `.rodata` untouched. Isolated copies are cached under `/accounts/devuser/rootdata/nd-appssl-cache/<app-dir>` with a `.stamp` checksum marker and restored automatically in `ready()` after boot-time `PackageManagerService` scans (and in `gidwatch()` via `app_ssl_watch()` whenever `/data/system/packages.list` or `/data/app-lib` updates, or when a cached app's `libnds.so` / `libndcrpt.so` is missing from `/data/app-lib/<dir>/`).
- **Opt-out**: `touch /accounts/devuser/rootdata/nd-no-appssl`.

### 7f. `DefaultContainerService` FD Leak Fix & `copyApk` Error Propagation (`IMGVER=43`)
- **Files**: `patches/smali/DefaultContainerService.dex.patch`, `patches/smali/services.jar.patch` (`PackageManagerService$FileInstallArgs.smali`)
- **What it fixes**:
  - Stock BB10 `/system/lib/libdefcontainer_jni.so` (`calculate_dir_size`) calls `openat(dfd, name, O_NOACC|O_DIRECTORY)` and passes the descriptor recursively to `fdopendir()`/`closedir()` without calling `close()`. On QNX, `closedir()` after `fdopendir()` does not close the underlying descriptor, so `com.android.defcontainer` permanently leaks one FD per walked subdirectory until it hits QNX's 1000-FD limit (`EMFILE`). Once exhausted, Binder cannot duplicate the destination `ParcelFileDescriptor` into `com.android.defcontainer`, causing `copyResource()` to receive `null` and silently fail installs.
  - Replaces `MeasurementUtils.measureDirectory()` with an iterative, symlink-safe pure-Java implementation using `ArrayDeque`, `File.list()`, `Libcore.os.lstat()`, and `OsConstants.S_ISDIR()`, and removes `System.loadLibrary("defcontainer_jni")`.
  - Closes `ParcelFileDescriptor.AutoCloseOutputStream` via `IoUtils.closeQuietly()` in a `finally`/shared exit path inside `DefaultContainerService$1.copyResource()` so temporary `vmdl*.tmp` descriptors do not leak under `-XX:+DisableExplicitGC`.
  - Checks `imcs.copyResource()`'s return code in `PackageManagerService$FileInstallArgs.copyApk()` and returns early on failure instead of calling `NativeLibraryHelper` on an empty temp file and masking the failure as `INSTALL_FAILED_INVALID_APK` (`-2`).

### 8. API 23 `DexPathList` / `BaseDexClassLoader`, `Thread.nativePeer`, `HttpURLConnection.fixedContentLengthLong`, `WeakHashMap` Sync & `JarURLConnectionImpl`
- **File**: `patches/smali/core.jar.patch`
- **What it fixes**:
  - Updates `nativeLibraryDirectories` / `systemNativeLibraryDirectories` to `List<File>` and adds `nativeLibraryPathElements` (`Element` fields/methods) to match API 23 expectations.
  - Adds `private volatile long nativePeer` (default `0L`) to `java.lang.Thread` and updates `isAlive()` to return `(vmThread != null) || (nativePeer != 0L)` so ART-targeting thread-convergence/reflection code does not throw `NoSuchFieldException: nativePeer`, while real Dalvik threads keep `nativePeer == 0L` so native stack/ANR profilers never dereference a fake pointer.
  - Adds API 19 `protected long fixedContentLengthLong = -1L` to `java.net.HttpURLConnection` and implements `setFixedLengthStreamingMode(long)` (keeping `fixedContentLength` / `fixedContentLengthLong` synchronized and checking both in `setChunkedStreamingMode(int)`) so Cronet/HTTP stacks reading `fixedContentLengthLong` do not throw `NoSuchFieldError`.
  - Synchronizes `org.apache.harmony.lang.annotation.AnnotationFactory.cache` (`WeakHashMap`) `get()`/`put()` in `getElementsDescription()` while keeping `isAnnotation()`, `getDeclaredMethods()`, and `getDefaultValue()` outside the monitor (matching AOSP 4.4–6.0), and synchronizes `java.util.ResourceBundle.clearCache()` / `clearCache(ClassLoader)` on `ResourceBundle.cache`. Prevents concurrent annotation reflection from corrupting `WeakHashMap` bucket chains into infinite CPU-spinning loops.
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
  - `Activity`: extracts `ndFinishSelf()` so `finishAndRemoveTask()` performs a non-virtual finish (matching AOSP 6 `finish(int)`) instead of recursing back into subclasses that override `finish()` to call `finishAndRemoveTask()` (`StackOverflowError`).
  - `NdCodecMime`: probes `MediaCodecList` once (cached in `sQcomAvcEnc16m2ka`) to check whether `OMX.qcom.video.encoder.avc` advertises `0x7fa30c02` (`QCOM_NV12_16M2KA`). Preserves upstream MSM8960 remapping/repack when supported, while on MSM8974 devices (Passport) maps only `COLOR_FormatYUV420Flexible` (`0x7f420888`) -> `21` (`COLOR_FormatYUV420SemiPlanar`) and leaves standard YUV formats untouched with repack disabled (fixing `does not support color format 2141391874` encoder failures).
  - `WebViewFactory.getProviderClass()` & `NdCWebView.providerClass()` (`IMGVER=45`): exposes the API 23 `private static Class getProviderClass()` method on `android.webkit.WebViewFactory` backed by a cached `NdCWebView.providerClass()` helper (reused by `NdCWebView.provider()`). Prevents API 23 WebView provider wrappers (such as `TTWebProviderWrapper` / `SysProviderCreator.getSysProviderForM()`) from hitting `NoSuchMethodException` -> `NullPointerException` and permanently downgrading the process to Android 4.3 `WebViewClassic`.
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

### 2. Front-Camera Orientation, Square-Preview Aspect Remap & Software Encoder Fallback (`framework.jar`)
- **File**: `patches/smali/framework.jar.patch`
  - `android/hardware/Camera.smali`: adds `ndFixCameraInfo()` (adjusts front-camera orientation `0` -> `180`; cleared in `release()`).
  - `android/hardware/Camera$Parameters.smali`: adds `ndShouldUseSquarePreview(II)` in `setPreviewSize(II)` to remap landscape (`w > h`) preview requests to `480x480` on square-preview-capable cameras for face-recognition SDK callers, preventing 1.78× vertical stretching and width-based face-distance timeout loops on `1440×1440` displays while leaving VoIP and other callers unchanged.
  - `android/media/MediaCodec.smali`: forces software video encoding on the affected VoIP video encoder path so frames route reliably through `NdImageReaderGl`.
