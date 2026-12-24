# Patch Overview & Source Guide (`bb10-newdroid` `r350` -> `v12`)

This document indexes the exact source code, unified smali/shell diffs, and reproducible native binary patches behind the binaries shipped in `runtime/`.

- **Upstream baseline**: `bb10-newdroid` `r350` (`IMGVER=34`)
- **Target OS**: BlackBerry 10 OS `10.3.3.3216`
- **Tested device**: BlackBerry Passport

To make upstream review easier, changes are grouped into:
- **Section A — General Android 6 Runtime Fixes** (recommended for upstream merge)
- **Section B — App-Specific / Device-Specific Workarounds** (optional; can be generalized or dropped upstream)

> Note: Every `.patch`, `.smali`, `.java`, and script in `src/` and `patches/` matches the compiled files currently published in `runtime/` verbatim.

## Complete File Inventory

| Modified file in `runtime/` | Patch / source file in this repo | Category |
| --- | --- | --- |
| `newdroid-overlay.sh` | `patches/overlay/newdroid-overlay.sh.patch` | A + B |
| `payload.zip`: `var/android/ndstage/bin/dvm-detach.bytes` | `patches/native/dvm-detach.bytes`, `patches/native/dvm-detach.md` | A |
| `payload.zip`: `var/android/ndstage/lib/libdexinj.so` | `patches/native/patch_libdexinj.py` | A |
| `payload.zip`: `var/android/ndstage/lib/c.so` | `patches/native/emutls-lock.md` | A |
| `payload.zip`: `var/android/ndstage/lib/cx.so` | `patches/native/emutls-lock.md` | A |
| `payload.zip`: `var/android/ndstage/lib/libzz.so` | `patches/native/emutls-lock.md` | A |
| `payload.zip`: `var/android/ndstage/framework/core.jar` | `patches/smali/core.jar.patch` | A |
| `payload.zip`: `var/android/ndstage/framework/framework.jar` | `patches/smali/framework.jar.patch` | A + B |
| `payload.zip`: `var/android/ndstage/framework/services.jar` | `patches/smali/services.jar.patch` | A |
| `payload.zip`: `var/android/ndstage/l1/framework-newdroid23-full.jar` | `patches/smali/framework-newdroid23-full.jar.patch`, `src/smali/android/media/NdImageReaderGl.smali`, `src/java/android/media/NdImageReaderGl.java` | A (with small B hook) |
| `payload.zip`: `var/android/ndstage/l1/newdroid23-classes-stable.txt` | `patches/smali/newdroid23-classes-stable.txt.patch` | A |

---

## Section A — General Android 6 Runtime Fixes (Recommended for Upstream)

### 1. `libdvm.so` Native Thread Auto-Detach
- **Files**: `patches/native/dvm-detach.md`, `patches/native/dvm-detach.bytes`, `patches/overlay/newdroid-overlay.sh.patch`
- **What it fixes**: Prevents Dalvik from aborting when a JNI-attached native thread exits without calling `DetachCurrentThread()`.
- **How**: Applies a 44-byte ARM32 patch at `DVM_DETACH_OFF=466004` (`0x71c54`) on top of upstream's existing `DVM_OFF=615028` vtable patch. Updated `PATCHED_DVM` checksum is `512900853 941764`.
- **Opt-out**: `touch $RD/nd-stock-dvm` and rebuild the image.

### 2. `libdexinj.so` QNX `_fork` vs `dlopen` AB-BA Deadlock Fix
- **File**: `patches/native/patch_libdexinj.py`
- **What it fixes**: Resolves an AB-BA deadlock between QNX `_fork` (`fg_mu`) and concurrent `dlopen` (`_dl_list_mutex`).
- **How**: Replaces `fg_fork_begin.part.0` (`0x11160..0x113d8`) and `fg_fork_end` (`0x113d8..0x114a8`) with ARM Thumb code that resolves `_dl_list_mutex` and `pthread_mutex_trylock` from `libc` and backs off using `trylock` instead of blocking with `fg_mu` held.
- **Usage**:
  ```sh
  python3 patches/native/patch_libdexinj.py <upstream_payload.zip_or_libdexinj.so> <output_libdexinj.so>
  ```
  Produces byte-for-byte identical output to `var/android/ndstage/lib/libdexinj.so` in `runtime/payload.zip`.

### 3. GCC `emutls_lock` Static Initializer Fix (`c.so`, `cx.so`, `libzz.so`)
- **File**: `patches/native/emutls-lock.md`
- **What it fixes**: In upstream `r350`, `emutls_lock` (`pthread_mutex_t`, 8 bytes in `.data`) in `c.so`, `cx.so`, and `libzz.so` is initialized to `{ 0x80000000, 0xffffffff }` instead of Bionic's unlocked `{ 0, 0 }`. Zeroing the 5 non-zero bytes (`80ffffffff` -> `0000000000`) fixes mutex initialization under Bionic.
- **Upstream note**: Best fixed at compile time by ensuring `emutls_lock` is zero-initialized (Bionic `PTHREAD_MUTEX_INITIALIZER`).

### 4. Dual-Stack IPv4/IPv6 Sockets
- **File**: `patches/overlay/newdroid-overlay.sh.patch`
- **What it fixes**: Runs `/sbin/sysctl -w net.inet6.ip6.v6only=0 >/dev/null 2>&1 || true` in both `arm()` and `ready()` so dual-stack IPv4-mapped IPv6 sockets work properly.

### 5. API 23 `DexPathList` / `BaseDexClassLoader` + `JarURLConnectionImpl`
- **File**: `patches/smali/core.jar.patch`
- **What it fixes**:
  - `dalvik/system/BaseDexClassLoader.smali`, `dalvik/system/DexPathList.smali`, `dalvik/system/DexPathList$Element.smali`: updates `nativeLibraryDirectories` / `systemNativeLibraryDirectories` to `List<File>` and adds `nativeLibraryPathElements` (`Element` fields/methods) to match API 23 expectations.
  - `libcore/net/url/JarURLConnectionImpl.smali`: calls `libcore.nd.NdJarStream.open(url)` before `connect()` in `getInputStream()`.

### 6. API 21–23 Framework & System Server Additions / Fixes
- **Files**: `patches/smali/framework.jar.patch`, `patches/smali/services.jar.patch`
- **Changes**:
  - `android/app/ActivityManager$RecentTaskInfo.smali`: adds `baseActivity`, `topActivity` fields and Parcel read/write.
  - `android/content/pm/ActivityInfo.smali`: adds `documentLaunchMode`, `maxRecents`, `persistableMode`.
  - `android/content/pm/PackageItemInfo.smali`: adds `banner`.
  - `android/os/Debug$MemoryInfo.smali`: adds `*PrivateClean`, `*SharedClean`, `*SwappablePss`, `*SwappedOut` fields and `getTotalSwappedOut()`.
  - `android/newdroid/NdAppMisc.smali`: copies `numActivities`, `baseActivity`, and `topActivity` (falling back to `origActivity` / `baseIntent.getComponent()`).
  - `android/newdroid/NdServiceIntent.smali`: exempts `android.bluetooth.*` implicit service intents from throwing `IllegalArgumentException`.
  - `android/newdroid/NdWindowInsets.smali`: adds a re-entrancy guard tag (`TAG_BRIDGING = -0x1ae7ffe`) in `bridgeFitSystemWindows()` to prevent infinite recursion.
  - `com/android/server/am/ActivityManagerService.smali`: populates `RecentTaskInfo.baseActivity` and `topActivity`.
  - `com/android/server/TelephonyRegistry.smali`: narrows `checkListenerPermission` bitmask from `0xec` to `0xc`.

### 7. GLES2/EGL14 `ImageReader` Readback Consumer + Direct `ByteBuffer` Pool
- **Files**:
  - `src/java/android/media/NdImageReaderGl.java` (readable Java source matching the smali 1:1)
  - `src/smali/android/media/NdImageReaderGl.smali` (exact compiled bytecode)
  - `patches/smali/framework-newdroid23-full.jar.patch` (hooks in `android/media/ImageReader.smali`)
  - `patches/smali/newdroid23-classes-stable.txt.patch` (registers `Landroid/media/NdImageReaderGl;`)
  - `patches/smali/core.jar.patch` (`java/nio/ByteBuffer.smali` opt-in thread-scoped pool)
- **What it fixes**:
  - Provides a GLES2/EGL14 Pbuffer readback consumer for `ImageReader` (`RGBA_8888`/`RGBX_8888`) with a 2-slot direct `ByteBuffer` readback pool, 2-slot copy pool, and 60 ms pacing via `SystemClock.uptimeMillis()`.
  - Adds opt-in, thread-scoped one-shot `ByteBuffer.allocateDirect` reuse (`ndEnterPool` / `ndExitPool`, disabled by default, no `<clinit>`) to avoid per-frame Dalvik `GC_FOR_ALLOC` stalls during video capture.
- **Upstream note**: `NdImageReaderGl` currently reads `android.hardware.Camera.ndWeChatVoipMode` (via `latchedVoipMode`) to pick `uvBuf180` vs `uvBufNormal`. That single check can be removed or replaced with a generic orientation parameter for upstream merge.

---

## Section B — App-Specific / Device-Specific Workarounds (Optional Upstream)

These workarounds solve BlackBerry Passport / VoIP app quirks encountered during testing. They are kept in the published `runtime/` binaries so this repo stays faithful to what was tested, but they do not need to be merged verbatim upstream.

### 1. `lib/hw/camera.default.so` Square-Screen Quirk Opt-Out
- **File**: `patches/overlay/newdroid-overlay.sh.patch`
- **What it does**: Patches 1 byte at offset `CAM_OFF=233112` (`0x38e98`: `'c'` -> `'X'`, `cksum` `3288820274 275448` -> `3271628744 275448`) to disable BB10's 2014 square-screen quirk entry for `com.tencent.mm`, allowing standard `640x480` / `1280x720` previews.
- **Opt-out**: `touch $RD/nd-stock-cam` and rebuild the image.

### 2. Front-Camera Orientation & Software Encoder Fallback (`framework.jar`)
- **File**: `patches/smali/framework.jar.patch`
  - `android/hardware/Camera.smali`: adds `ndFixCameraInfo()` (sets `ndWeChatVoipMode` to `1` rear / `2` front and adjusts front-camera orientation `0` -> `180`; cleared in `release()`).
  - `android/media/MediaCodec.smali`: adds `ndCheckWeChatVoipEnc()` to force software video encoding on the affected VoIP encoder path so frames route reliably through `NdImageReaderGl`.
- **Upstream note**: Specific to BlackBerry Passport front-camera orientation and VoIP codec behavior; can be dropped or gated behind a generic property/config if desired.

### 3. `wx_ssl_keep()` in `newdroid-overlay.sh` (Do NOT Merge Upstream)
- **File**: `patches/overlay/newdroid-overlay.sh.patch`
- **What it is**: A leftover local hook called inside `ready()`. It is a complete no-op unless a user-local directory `$RD/wechat_8042_ssl_patched` exists on the device. It should be omitted from any upstream merge.
