#!/bin/sh
# newdroid-overlay.sh — the Android 6 (API 23) runtime as ONE RAM-resident overlay.
#
# THE DESIGN, and why it is the only one this package ships (measured, not assumed):
# Writing the runtime INTO the Player tree (the old design) replaced signed system files
# (app_process, libsqlite.so); the next reboot then could not re-trust them and the device
# lost root PERMANENTLY -- 3 of 3 devices, even after a byte-perfect revert (2026-10-08).
# So NOTHING here writes under $AR. Everything the runtime needs lives in one image file,
# union-mounted `-o before` over $AR/system AFTER each boot, once root is already up. A
# mount is RAM: any reboot -- clean, crash or battery pull -- drops it and the untouched,
# signed stock files boot, which is the boot that keeps root. Proven: rebooting while armed
# came back stock with root (.234, 2026-10-08).
#
# Run as root (rootd, or btool's boot.d), always piped -- PathTrust will not interpret a
# file in the apk tree by path:   sh -s <cmd> < newdroid-overlay.sh
#   check   read-only compatibility preflight
#   prep    build the overlay image from the payload + this device's own stock files
#   arm     mount it, trust its binaries, (dex)opt what is missing, start the patched core
#   disarm  stop the patched core, unmount, start the stock core (image kept)
#   boot    what the boot hook runs: prep if needed, arm, verify health, fall back if not
#   settle  verify a just-armed runtime, mark it ready, install the queued Android apps
#   purge   disarm and delete everything this package created (uninstall)
#   status
set -u
AR=/apps/sys.android.gYABgKAOw1czN6neiAT72SGO.ns/native
SYS=$AR/system
RD=/accounts/devuser/rootdata
W=$RD/ndov
IMG=$W/sys.img; MNT=$W/mnt; PIDF=$W/loopback.pid
ST=$W/stage; S=$ST/var/android/ndstage
PKG=/accounts/1000/shared/misc/apk/var/lib/newdroid
STATE=/accounts/1000/shared/misc/apk/var/lib/newdroid-state     # apps-writable: enabled marker
FAILS=$W/boot.fails
PLAYER=sys.android.gYABgKAOw1czN6neiAT72SGO.ns
# SWAPPED_AP: the stock binary with the DT_NEEDED swap at AP_OFF AND the main-thread stack raised
# to 8 MB at AP_STACK_OFF (the QNT_STACK note's stacksize word; see app_process.stack below).
STOCK_AP="3255923337 13908"; SWAPPED_AP="3072152364 13908"; AP_OFF=2409; AP_STACK_OFF=376
LIBS="libdexinj.so c.so libzz.so libsqlite.so libndspawn.so libndwebp.so libndart.so cx.so libndq.so libndpdf.so libstagefrighthw.so libstagefrighthq.so libstagefright_soft_ndopusdec.so libstagefright_soft_ndvpxdec.so libstagefright_soft_ndhevcdec.so libstagefright_soft_ndmpeg2dec.so libjavacrypto.so"; NLIBS="libdexinj.so c.so libzz.so libmediandk.so"
# The WebView's network stack (libchromium_net.so, Android 4.3's own) switches TLS 1.1 and 1.2 off
# unconditionally: two ConfigureFlag(SSL_OP_NO_TLSv1_1 / _2, true) calls with a constant 1. Most
# servers now refuse TLS 1.0, so every in-app login page (Nextcloud's, OAuth sheets) was a broken
# page. libssl underneath is OpenSSL 1.0.1e, which speaks TLS 1.2. Derived on the device from the
# stock file like app_process: `movs r2, #1` -> `#0` at two offsets (vaddr 0x134fec, 0x134ffa).
STOCK_NET="3311615110 2037376"; PATCHED_NET="2705181006 2037376"; NET_OFFS="1265644 1265658"
# libandroid_runtime.so: Binder.restoreCallingIdentity's "temporary sanity check" throws "Restoring bad
# calling ident" for any calling uid 1..998 and returns WITHOUT restoring -- Android has no uids there,
# but BB10's shell is uid 800. Every privileged call from the shell (am force-stop, UiAutomation.connect,
# CTS setUp) failed in system_server, which also kept running under the cleared identity. One byte:
# the `bhi` past the throw becomes an unconditional `b` (0x82fbe: d80d -> e00d), so it always restores.
STOCK_ART="3493393430 790264"; PATCHED_ART="4065312864 790264"; ART_OFF=536511
# libbinder.so: IPCThreadState::stopProcess() runs when a command-line tool's main() returns. It
# close()s the binder driver, which on Linux wakes the Binder_N threads so the VM can end; BB10's binder
# never wakes them, so every tool that had binder threads (settings, content, appops via settings, CTS
# shell commands) hung for ever after printing its result, unkillable even by SIGKILL. Four bytes: the
# tail call to close() becomes `bx lr; nop` (0x22cea: fa f7 cb ba -> 70 47 00 bf) -- the commands are
# still flushed and the driver fd still marked -1; NdToolExit (layer2 batch223) then exits the tool.
STOCK_BND="460361315 196008"; PATCHED_BND="1079807319 196008"; BND_OFF=142570
# libstagefright.so: MediaCodec::onMessageReceived aborts the process on a FlushCompleted that arrives
# outside FLUSHING (MediaCodec.cpp:880 CHECK_EQ(mState, FLUSHING)): a decoder error during flush() makes 4.3
# answer the flush with an error and go back to STARTED, and ACodec's late FlushCompleted (or one arriving
# after the app's release(), RELEASING) then kills the app (MEASURED batch502: CTS AdaptivePlayback
# testMpeg4_earlyEos, OMX.google.mpeg4.decoder error 0x80001001). AOSP 5+ ignores such a FlushCompleted
# (warning, no state change, no reply). Ten bytes (batch505): the mismatch path at 0x86234 becomes
# ~AString(sp+32); b.w <function exit 0x871a2> (08a8 d1f76eef 00f0b2bf) -- no setState/signalResume/reply.
STOCK_SF="2812250491 1127208"; PATCHED_SF="1606882421 1127208"; SF_OFF=549428
# libdvm.so (batch527): Dalvik 4.3 createVtable (inlined in dvmLinkClass) refused to link a class whose virtual
# method has the name+proto of a FINAL super method it cannot access -- package-private in another package/loader
# ("Method X.clear overrides final androidx/lifecycle/ViewModel.clear" -> NoClassDefFoundError; Tasks.org "new task").
# Java/ART: an inaccessible package-private method is not overridden, so the subclass method is a NEW method in a
# new vtable slot, and the library's own calls still reach its method. 56 bytes at 0x96274: in the final branch,
# `cmp r0,#0; beq <next slot>` (r0 = the dvmCheckMethodAccess result the stock code already computes and only
# uses for a warning); the log/bail block is repacked to fit (same tag via [sp,#28], clazz->descriptor via r4).
# Only the path that today fails the link changes: every class that links on stock 4.3 gets the identical vtable
# (non-final package-private overrides stay as 4.3 does them, b/7301030). Opt-out: touch $RD/nd-stock-dvm, rebuild.
STOCK_DVM="3783597269 941764"; PATCHED_DVM="124496507 941764"; DVM_OFF=615028; DVM_DETACH_OFF=466004; DVM_LINEARALLOC_OFF=437560; DVM_FRAG_OFF=666684; DVM_CONCSTART_OFF=671332; DVM_MARKSTACK_OFF=668360
# lib/hw/camera.default.so: BB10's 2014 square-screen quirk list contains a hardcoded legacy app entry,
# restricting preview-size-values to square-only (720x720,480x480,352x352), rejecting 640x480
# in ACamera::isValidResolution ("Preview size should be square: 640x480"), and injecting
# 90/270-deg preview callback rotation. Patching byte 0x38e98 (233112: 'c'->'X') disables
# the legacy square-screen app quirk so affected camera apps get native 640x480/1280x720 preview.
# Opt-out: touch $RD/nd-stock-cam, rebuild.
STOCK_CAM="3288820274 275448"; PATCHED_CAM="3271628744 275448"; CAM_OFF=233112
# libandroidloader.so: BB10's Android 4.3 Bionic host linker has a hardcoded static
# sopool[128] (SO_MAX=128). Heavy apps with embedded web engines and native SDKs exceed
# 128 loaded libraries ("ERROR: too many libraries when loading ..."), causing dlopen
# failures and ANRs. Relocate sopool[256] into extended .bss (0x17048..0x2a848,
# PT_LOAD[1] memsz 0xcf6c -> 0x2112c, end 0x16e40 -> 0x2b000) and raise SO_MAX to 255
# (paired with libdexinj.so v4.3).
STOCK_AL="1997031209 38936"; PATCHED_AL="1180299929 38936"
# libchost.so: BB10's translate_sock_type (0x10f98) rejects Linux SOCK_CLOEXEC (0x80000) and
# SOCK_NONBLOCK (0x800), returning -1 so QNX socket() fails with EPROTONOSUPPORT (Linux errno 93)
# instead of EINVAL (22). Wrap host_socket (0x112f4) and host_socketpair (0x1135c) via a
# 224-byte Thumb-2 cave at 0x13850..0x13980 to strip those flags and apply FD_CLOEXEC / QNX
# O_NONBLOCK (0x80) through ARM PLT[fcntl] (0x6d08). Also normalizes host___fcntl64(F_SETFD)
# (0xbcb2) to return 0 on success instead of QNX's previous fd flags (which trips strict
# POSIX checks like Chromium Perfetto's fcntl_res == 0), and routes host_pipe (0x0c074) /
# host_pipe2 (0x0c0bc) through plain socketpair(AF_UNIX, SOCK_STREAM) (no shutdown(), fallback
# pipe()) to avoid the system-wide 500-FD /proc/boot/pipe cap, and translates QNX SO_ERROR
# (0x1007) errno codes via _convert_libc_errno in host_getsockopt (0x11bdc) so Chromium sees
# standard Linux errnos instead of raw QNX 261/260/254. Opt-out: touch $RD/nd-stock-chost, rebuild.
STOCK_CHOST="3537183448 86152"; PATCHED_CHOST="1033617589 86152"
# /system/native/lib/libc.so: Bionic pthread_attr_init (0x10ffe) defaults secondary thread stacks
# to 1024 KB (0x100000). Lowering to 384 KB (0x60000) preserves a 9.6x margin over observed 40 KB
# peak secondary-thread stack usage while reclaiming ~123 MB of 32-bit VA in heavy multi-thread apps.
# Main-thread 8 MB stack and explicit pthread_attr_setstacksize() callers stay untouched.
# Opt-out: touch $RD/nd-stock-libc, rebuild.
STOCK_LIBC="3013104895 294088"; PATCHED_LIBC="3273307014 294088"; LIBC_STACK_OFF=69630
# /system/bin/linker_helper, the android ELF loader of EXEC'D android programs, with the cx.so
# preload and /system/lib lookups (package: bin/linker_helper.nd; make-linker-helper.py says why).
# No stock program uses this loader -- all 54 files in /system/bin are QNX-native -- so it only
# ever serves an app's own executables. Opt out: touch $RD/nd-stock-helper, then rebuild the image.
STOCK_LKH="3509719475 39020"; PATCHED_LKH="3475864904 39020"
# /system/bin/linker, PT_INTERP of the same programs: it runs the helper -- and with it every
# constructor of the program and its libraries -- on a private 32 KB block; patched to 8 MB, lazily
# committed (package: bin/linker.nd; make-linker.py says why). Opt out: touch $RD/nd-stock-linker.
STOCK_LNK="3696676879 320088"; PATCHED_LNK="3908248249 320088"
IMG_MB=128
# OpenSSL 1.0.2u (ossl): the runtime's libcrypto.so + libssl.so are OpenSSL 1.0.1e (Feb 2013; BlackBerry's
# build has heartbeats compiled out and backports for CCS injection / Logjam, but misses every later 1.0.1 fix).
# 1.0.2u (Dec 2019) is the last release of the same ABI series, built by
# android-bb10/fork-runtime/tools/openssl/build.sh with AOSP 4.3's jsse
# additions, the ssl_st/SSL_SESSION offsets libjavacore reads, AOSP's channel-id ctrl numbers, the
# EXPORT/DES table entries the Java default list names, and the stock ENGINE dir (notes/ossl.md).
# Both or neither, only over the exact stock pair it was ABI-checked against. Opt out: touch
# $RD/nd-stock-ssl, then rebuild the image (rm $W/payload.cksum; the next arm/boot runs prep).
STOCK_CRYPTO="3288959244 928916"; STOCK_SSL="2320696001 240008"
NEW_CRYPTO="3561644910 1659252"; NEW_SSL="4267302858 327224"  # libssl: batch491 rebuild (SESSION_MAY_NOT_BE_CREATED; r329-r336 shipped 3859144522 327044)
# The stock ICU data (sys.android 10.3.3.213) the payload's tz/icudt50l.dat was built from: only its
# zoneinfo64/metaZones/timezoneTypes resources differ. Any other stock file keeps its own ICU.
STOCK_ICU="543335898 11608560"
# Bump when prep() builds a different image from the same payload (e.g. 2 = CA store added),
# so a package upgrade rebuilds existing images instead of keeping the old one. (3 = etc/nd-*.txt.)
IMGVER=56  # 56 = restore 340 dpi (677 dp >= 600 dp tablet/Pad mode) default on 3GB/1440x1440 (override via $RD/nd-density) + 2GB device tuning (HeapMaxFree=64m & 1024x1024 HWUI small glyph atlas) + capture _prev_sig before removing payload.cksum in prep(); 55 = libdexinj v4.9 (egl14.so os_lib_getaddr + dlsym hook fixing YV12 pitch alignment guard miss where egl14.so resolves eglSubDriverMain via libOSUser.so os_lib_getaddr; 30s shadow-mmap flush interval + unlocked slot pre-check) + NRELRO_VER-gated .nrelro cache preservation across upgrades + RAM-aware 3GB Dalvik heap tuning (448m/16m/160m/0.60) & 2048x1024 HWUI small glyph atlas; 54 = libdexinj v4.8 (QNX 384 KB default pthread stack hook via pthread_attr_init + non-libdvm pthread_create(attr==NULL), opt-out nd-stock-libc; Adreno 330 eglsub-egl_oem.so HAL_PIXEL_FORMAT_YV12 pitch alignment guard, opt-out nd-stock-eglsub; nd_str .hword table) + framework.jar TextureView.destroySurface() null/RuntimeException guard + -Xmx448m / dalvik.vm.heapsize=448m (+64 MB Java heap headroom while still ~50-70 MB net more free VA than IMGVER=53); 53 = libdvm.so mark-stack 1/16 heap (dvm-markstack.bytes, -104 MB VA) + native/lib/libc.so 384 KB default pthread stack (libc-stacksize.bytes, -123 MB VA) + HeapMinFree=12m / HeapMaxFree=96m / HeapTargetUtilization=0.70 + -Xjitthreshold:200; 52 = libdvm.so 32 MB fragmentation expansion buffer (dvm-frag.bytes) + 50% proportional CONCURRENT_START margin + libchost.so SO_ERROR errno translation (fixes Chromium raw QNX errno 261) + libdexinj v4.7 nd_getaddrinfo host-block hook (nd-hosts-block.txt); 51 = libdvm.so proportional concurrent GC start margin (25% of free headroom instead of fixed 128 KB, eliminating 900-1200 ms WAIT_FOR_CONCURRENT_GC UI freezes); 50 = -Xmx384m / HeapTargetUtilization=0.75 / HeapMinFree=8m / HeapMaxFree=64m (eliminates largeHeap GC_FOR_ALLOC STW thrashing & lowers idle RAM) + libdexinj v4.6 O(1) shadow-mmap fast-path & 15s flush interval; 49 = framework.jar RelativeLayout.onMeasure mLayoutParams null guard (AOSP 4.4+/6.0 fix); 48 = libdexinj v4.6 nd_pipe hook routing QNX pipe() via AF_UNIX socketpair across libutils/libjavacore/libandroid_runtime/libcutils/libchromium_net/c.so/cx.so/libzz.so (eliminates /proc/boot/pipe 500-FD exhaustion); 47 = libchost.so pipe/pipe2 via AF_UNIX socketpair (avoids 500-FD /proc/boot/pipe limit) + libdexinj v4.6 (RLIMIT_NOFILE=4096 + shadow-mmap avoiding procnto 3000-FD limit) + framework.jar TextureView/GLES20TextureLayer frame-listener & self-assign fixes; 46 = libchost.so POSIX F_SETFD 0-return normalization (fixes Chromium Perfetto PERFETTO_CHECK(fcntl_res == 0) trap); 45 = libchost.so SOCK_CLOEXEC/SOCK_NONBLOCK emulation in host_socket & host_socketpair + framework.jar WebViewFactory.getProviderClass() / NdCWebView.providerClass() for API 23 WebView provider wrappers; 44 = -Xmx320m / dalvik.vm.heapsize=320m (balanced largeHeap headroom for 30+ DEX apps while keeping ~92 MB VA savings vs upstream 384m; HeapGrowthLimit=192m unchanged) + libdexinj v4.5 .nrelro Bionic vfork + bstrlib/popen-null rewrites; 43 = 390 dpi (590 dp phone mode) default on 3GB/1440x1440 + DefaultContainerService FD leak fix + hardened app_ssl_watch + core.jar Thread.nativePeer, HttpURLConnection.fixedContentLengthLong & AnnotationFactory/ResourceBundle WeakHashMap sync + libdvm.so LinearAlloc 32->96 MB; 42 = restore 3GB HWUI caches (36/24/16, flushrate 0.5) for 340 dpi / 1440x1440 smoothness with -Xmx224m VA headroom; 41 = libandroidloader.so sopool 128 -> 255 (+ libdexinj v4.3 synced to 0x17048 / 255); 40 = -Xmx224m / dalvik.vm.heapsize=224m (+223 MB 32-bit VA headroom for in-process web engines) + balanced 3GB HWUI caches (24/16/8); 39 = 340 dpi (2.125x) default on 3GB/1440x1440 + nd-density in imgsig; 38 = RAM-aware HWUI caches + ro.sf.lcd_density (400 dpi default on 3GB/1440x1440, customizable via $RD/nd-density); 37 = NdDigestCache in /data/system/nd-digest-cache + Resources status_bar_height 1px app-UID floor; 36 = NdDigestCache + 0.5x default animations + 1440x1440 HWUI/glyph caches + vmopts +/+ regex; 35 = v13 libdexinj v4.2; 34 = b536: Chromium-based browsers in the built-in WebView exclusions (etc/nd-cwebview-exclude.txt); 33 = r346: lib/libc++.so -> nd/libc++.so symlink (SoLoader finds the platform libc++ on its system path; Instagram); 32 = batch527: libdvm.so createVtable package-private final patch (dvm-ppfinal.bytes); 31 = r341 (b507): batch505 libstagefright.so MediaCodec FlushCompleted patch (CHECK_EQ(mState, FLUSHING) -> ignored, AOSP 5+; b505 had claimed 29); 30 = r340: batch503 pmapp keeps one copy of a slot-free APK (hard link + pmapp tidy) and batch502 lib/nd/libc++.so with std::__1 aliases; 29 = r339: batch498 /system/nd-syscards/ (card icons of the bundled apps etc/nd-syscards.txt registers); 28 = batch491: cacerts named by subject_hash_old (Android names; with the batch491 core.jar) + libssl SESSION_MAY_NOT_BE_CREATED pin; 27 = r337: batch489 libjavacrypto.so in LIBS (AOSP 6 conscrypt JNI; image lib/ + arm pathtrust), with batch487 telephony-common in the payload; 26 = batch484: build.cfg dalvik.vm.heapsize=384m (largeHeap ceiling 512m -> 384m, matches vmopts -Xmx384m); 25 = batch481: Roboto 2 fonts for every Roboto family + sans-serif-light/-thin bold faces + sans-serif-condensed-light (fonts/ in the payload); 24 = r331: apigap (batch471-473: MediaCodec Image, ImageWriter, Element.YUV, RS strict float3 -0.0; framework.jar + L1 jar + libdexinj, no overlay logic change); 23 = r330: the Chromium WebView is part of bb10-newdroid ($PKG/webview), on for every app, etc/nd-cwebview-exclude.txt + nd-cwebview/chrome-version (wv-fold, which claimed 20); 22 = r329: OpenSSL 1.0.2u libcrypto.so + libssl.so (ossl) + media-pdf soft codecs (opus/vp9/hevc/mpeg2; vpx encoder not listed) + libndpdf.so; 21 = r328 merge (nd-gaps1 + later overlay changes in this release; wv-fold also claimed 20); 20 = IANA tzdata 2026f + ICU tz resources, etc/permissions: org.apache.http.legacy library + android.software.webview feature, NdSysIntents (nd-gaps1); 19 = Chromium WebView from bb10-webview in /system/nd-cwebview + app/webview.apk, pre-built shared twin (wv-pkg); 18 = fonts: medium family's bold faces as NdMedium-Bold*.ttf copies (r320-fonts v2); 17 = fonts/Roboto-Medium+Black + etc/system_fonts.xml (r320-fonts); 16 = nd-screencap direct write on /dev/shmem (r319b); 15 = bin/nd-screencap; 14 = bin/linker (constructor stack of exec'd programs); 13 = linker_helper + cx.so + libndq.so (terminals for exec'd programs); 4 = WebView TLS 1.2 (libchromium_net.so), 5 = ro.opengles.version, 6 = libndwebp.so, 7 = lib/nd/libc++.so, 8 = bin/appops, 9 = abilist + ro.boot.hardware, 10 = Binder identity patch, 11 = binder stopProcess patch, 12 = ro.debuggable + ro.adb.secure + security_patch
NRELRO_VER=45
export PYTHONHOME=/usr

ck()  { cksum < "$1" 2>/dev/null | { read a b c; echo "$a $b"; }; }
# What the image was built from: the payload, prep's own version, and the NAMES in the
# device's certmgr store (one readdir) -- so a changed certificate set rebuilds the image
# at the next boot instead of serving a stale snapshot.
# ... and the WebView's SUMS (wvsig, $PKG/webview, part of the package since wv-fold): a changed WebView or
# the nd-nowebview switch rebuilds the image exactly once, at the next arm.
imgsig() { echo "$(paysum) v${IMGVER}_d$(sed -n 1p $RD/nd-density 2>/dev/null)$([ -f $RD/nd-stock-density ] && echo s)$([ -f $RD/nd-stock-libc ] && echo l) $(ls /etc/openssl/certs 2>/dev/null | cksum | { read a b; echo $a; }) $(wvsig)"; }
# The payload's checksum, remembered against its inode, size and mtime ($W/payload.key): reading all
# 21 MB took ~3-8 s of every boot on the Q5 (2026-11-22). Every way a new payload arrives (apk, the
# deploy scripts' `mv`) gives it a new inode. Kill switch: $RD/nd-nofastsig or /dev/shmem/nd-nofastsig.
paysum() {
    k=$(ls -il $PKG/payload.zip 2>/dev/null | { read i m l u g sz rest; echo "$i $sz $rest"; })
    if [ -n "$k" ] && [ ! -f $RD/nd-nofastsig ] && [ ! -f /dev/shmem/nd-nofastsig ] && \
       [ "$k" = "$(sed -n 1p $W/payload.key 2>/dev/null)" ]; then
        c=$(sed -n 2p $W/payload.key 2>/dev/null); [ -n "$c" ] && { echo "$c"; return; }
    fi
    c=$(ck $PKG/payload.zip); echo "$c"
    [ -n "$k" ] && [ -d $W ] && { echo "$k"; echo "$c"; } > $W/payload.key 2>/dev/null
}
# Processes of the android_* users (/etc/passwd). By uid from ONE pidin: the `ls -ld /proc/*/as` form
# took 0.8 s per call on the Q5 (2026-11-22), and every wait loop calls this. Same set of users, so the
# same count (uid 829, drmserver, has no passwd name and is counted by neither).
# Kill switch: /dev/shmem/nd-noquickcnt.
AUIDS=$(sed -n 's/^android_[^:]*:[^:]*:\([0-9][0-9]*\):.*/\1/p' /etc/passwd 2>/dev/null | { r=; while read u; do r="$r${r:+|}$u"; done; echo $r; })
cnt() {
    if [ -n "$AUIDS" ] && [ ! -f /dev/shmem/nd-noquickcnt ]; then
        pidin -F "%U" 2>/dev/null | grep -c -E "^ *($AUIDS) *\$"
    else ls -ld /proc/[0-9]*/as 2>/dev/null | grep -c " android_"; fi
}
say() { echo "  $*"; }
die() { echo "newdroid: $*"; exit 1; }
zyg() { pidin -F "%a %U %N" 2>/dev/null | grep "bin/app_process" | grep " 800 " | { read p u n; echo $p; }; }
# READY exists only while THIS boot's Android 6 runtime is up and verified (RAM: a restart drops
# it). Android app packages check it from their install hooks: without it they put their APK in
# QUEUE instead of handing it to a runtime that cannot take it, and `settle` installs the queue.
READY=/dev/shmem/newdroid-ready
QUEUE=$STATE/pending-apks           # "<apk-package> <path to .apk>" per line
BOOTLOCK=/dev/shmem/newdroid-boot.lock
# batch529: the core died while READY said ready (gidwatch's corewatch): line 1 since when, line 2 why. World-readable,
# RAM; `newdroid status` reads it. CORELAST: the last time Android restarted system_server by itself (core kept going).
COREDOWN=/dev/shmem/newdroid-coredown
CORELAST=/dev/shmem/newdroid-corelast
# PROCESS GROUPS. BB10's /bin/sh, when it dies of SIGTERM, sends SIGTERM to its whole process
# group. The stock installer (activator.py) runs btool under a 30 s timeout that ends in exactly
# that SIGTERM, and activator.py ran in the group of whoever nudged it -- us. MEASURED (Classic,
# 2026-11-22): the timeout fired during the boot arm; the dying btool shell took the boot job, its
# arm subshell ("Terminated" twice in the boot log), gidwatch and coreServices2 with it. The
# runtime was armed but never verified or marked ready, and boot.fails stayed at 1.
# So: every job this script detaches gets a group of its own (`on -s`; kill switch $RD/nd-nopgrp),
# and so does the installer when we nudge it (`qon -s`; kill switch $RD/nd-noactpgrp).
# For the same reason NEVER send a plain `kill` to a shell here: use kill -9.
ONS=-s; [ -f $RD/nd-nopgrp ] && ONS=
AQ=-s; [ -f $RD/nd-noactpgrp ] && AQ=
# The pid of this boot's `boot` job while it runs (RAM). gidwatch finishes the boot if that pid is
# gone and the file is still there (see `bootrescue`).
BOOTRUN=/dev/shmem/newdroid-boot.run
# One line per event, kept across boots. The boot log is rewritten every boot, and the failure that
# mattered (Classic, 2026-10-24: "Could not start", then an upgrade's arm failing "/data never
# mounted" under a microG install) had left nothing behind by the time anyone looked.
HIST=$RD/newdroid-history.log
hist() { echo "$(date '+%Y-%m-%d %H:%M:%S') [$1] $2" >> $HIST 2>/dev/null; }
# Phase timestamps for the boot log (boot runs set ND_PH=1): where the minutes after a restart go.
ph() { [ -n "${ND_PH:-}" ] && echo "  @$(date '+%H:%M:%S') $*"; return 0; }
# last N lines of stdin. The device has no tail, and its grep -c "" fails; wc -l pads, which
# arithmetic ignores.
last() { f=/dev/shmem/nd-last.$$; cat > $f; n=$(wc -l < $f); s=$((n - $1 + 1)); [ $s -lt 1 ] && s=1; sed -n "$s,\$p" $f; rm -f $f; }
# What the core looked like when an arm failed, and the core's own words: the reason is only in
# slog2, and slog2 does not survive the restart the user makes next.
diag() {
    { echo "--- $(date '+%Y-%m-%d %H:%M:%S') diag: $*"
      echo "android procs: $(cnt)   zygote: $(zyg)   armed: $(mounted && echo yes || echo no)"
      ls -ld /data /data/dalvik-cache 2>&1
      echo "/dev/android: $(ls /dev/android 2>&1)"
      # AutoRoot v2/v3 write /tmp/root_update.log, v4 /tmp/root_install.log (same lines)
      cat /tmp/root_update.log /tmp/root_install.log 2>/dev/null | grep -E "Script finished|Sending start|active Android" | last 3
      slog2info 2>/dev/null | grep -E "android_launcher|pathmgr|Fatal|Unable to attach|daemon launcher|BOOT FAILURE|lowmemorykiller" | last 30
      echo "status: $(grep state /pps/services/android/status 2>&1)"
      sloginfo 2>/dev/null | grep "launcher:" | last 8      # why a start request was refused is only here
    } >> $HIST 2>&1
    n=$(wc -l < $HIST); [ "$n" -gt 3000 ] && { last 1500 < $HIST > $HIST.n && mv -f $HIST.n $HIST; }
}
# A boot job (the boot hook's `boot`, or `settle`) that is still running holds BOOTLOCK.
boot_running() { b=$(cat $BOOTLOCK 2>/dev/null); [ -n "$b" ] && [ "$b" != "$$" ] && kill -0 "$b" 2>/dev/null; }
# Is the image over $SYS? `df` asks only the servers of that one path; `mount` asks every server on the
# device and took 5 s on the Q5 (2026-11-22) -- twice before arm even started. Kill switch: /dev/shmem/nd-nofastmount.
mounted() {
    if [ -f /dev/shmem/nd-nofastmount ]; then mount | grep -q " on $SYS type"
    else df -k $SYS 2>/dev/null | grep -q "^/dev/ndov0 "; fi
}
zbcp() { sed -n 's/^ *export BOOTCLASSPATH //p' $AR/init.cfg | { read x; echo $x; }; }

loop_up() {   # never `slay -f devb-loopback`: it would also kill the system's /dev/lo0
    # detached from our stdout/stderr: an apk hook reads those through a pipe until EOF,
    # and a resident driver holding them kept `apk add` waiting for ever (Q5, r24->r47)
    devb-loopback loopback prefix=$1,fd=$IMG blk cache=2m </dev/null >/dev/null 2>&1 &
    echo $! > "$PIDF.$1"
    i=0; while [ ! -e /dev/${1}0 ] && [ $i -lt 20 ]; do sleep 1; i=$((i+1)); done
    [ -e /dev/${1}0 ] || { loop_down $1; die "image device /dev/${1}0 did not appear"; }
}
# The pid file is on disk and outlives a restart, and QNX hands out much the same pids every boot:
# a file left by an interrupted run names some other process now. Kill only what still is OUR loop
# driver (its arguments say prefix=<name>). Kill switch: $RD/nd-noloopcheck.
loop_down() {
    lp=$(cat "$PIDF.$1" 2>/dev/null); rm -f "$PIDF.$1"
    case "$lp" in ''|*[!0-9]*) return 0;; esac
    if [ ! -f $RD/nd-noloopcheck ] && ! pidin -p $lp arg 2>/dev/null | grep -q "prefix=$1,"; then
        hist core "loop_down $1: pid $lp is not our loop driver (stale pid file) -- left alone"; return 0
    fi
    kill $lp 2>/dev/null; return 0
}

# Re-send until zero: one stop leaves a few processes and the launcher restarts the
# permanent Player, after which an unmount fails "Resource busy".
core_stop() {
    n=0
    while [ "$(cnt)" -gt 0 ] && [ $n -lt 15 ]; do
        echo '[ -e /dev/android/lowmemorykiller ] && echo shrink:-20 > /dev/android/lowmemorykiller; sleep 1; slay -f init' | /bin/__android_root 2>/dev/null
        echo 'slay -f shrimp' | /bin/__android_system 2>/dev/null
        sleep 3; n=$((n+1))
        ph "core_stop: after round $n procs $(cnt)"
        # Leftovers that neither slay reaches. MEASURED (Q5, 2026-11-10): a `binder` daemon (uid 810)
        # outlived init; it keeps the binder name, so every later core start failed at once and the
        # runtime stayed down (boot arm "stock core did not come back (procs 1)"). Kill whatever
        # android_* process is still there after two rounds -- by pid, from /proc ownership.
        [ $n -ge 2 ] && for p in $(ls -ld /proc/[0-9]*/as 2>/dev/null | grep " android_" | sed 's,.*/proc/\([0-9]*\)/as.*,\1,'); do
            hist core "core_stop: killing leftover $(pidin -p $p -f N 2>/dev/null | sed -n 2p) (pid $p)"; kill -9 $p 2>/dev/null
        done
    done
    [ "$(cnt)" = 0 ]
}
# With no android process running, two leftovers make every later start fail:
#  - /pps/services/android/status still saying "initializing". The BB10 launcher reads it on each
#    start request and answers "Launch not required because Android Runtime is running" (old logger:
#    `sloginfo | grep launcher:`), reply dat::0, and starts nothing. MEASURED (Classic, r261 deploy,
#    2026-11-15): core_stop's first round killed the core, the launcher restarted the Player 2 s
#    later, the next round killed that instance while it was initializing; eight start requests
#    over 25 minutes were refused until the object was removed. The stock clean-android-core.sh
#    removes the same object.
#  - sockets under a dead /data (system_server's /data/system/ndebugsocket): the path entry
#    outlives the killed process, /data looks non-empty, so core_start_data's stale-/data check
#    kept it and start-android-core.sh failed at `waitfor /data`.
# The 2 s re-check: not an instance the launcher is starting this very moment.
core_unstick() {
    [ "$(cnt)" = 0 ] || return 0
    sleep 2; [ "$(cnt)" = 0 ] || return 0
    if [ -e /pps/services/android/status ]; then
        hist core "core down but status says '$(grep state /pps/services/android/status 2>/dev/null)' -- removed (the launcher refuses starts on it)"
        rm -f /pps/services/android/status
    fi
    if [ -e /data ] && [ ! -d /data/dalvik-cache ]; then
        for s in $(find /data -type s 2>/dev/null); do
            hist core "leftover socket $s under a dead /data -- removed"; rm -f "$s"
        done
    fi
    # boot-classpath cache entries no zygote can use (root-owned / unfinished): see BOOT-CLASSPATH CACHE ENTRIES
    bcp_heal $APD/dalvik-cache
}
core_kick() {
    core_unstick
    exec 3<> /pps/services/launcher/control
    print -u3 "msg::start\ndat::$PLAYER,ORIENTATION=0\nid::newdroid"
    exec 3<&-
    # The boot chain's route as well (group nto via __devuser -> g_nto). Measured 2026-11-10: after
    # the navigator had closed the Player twice, a start written by root alone was ignored. Starting
    # a Player that is already running does nothing, so sending both is harmless.
    echo "echo 'print \"msg::start\\ndat::$PLAYER,ORIENTATION=0\\nid::newdroid\" > /pps/services/launcher/control' | /base/bin/g_nto" | /base/bin/__devuser >/dev/null 2>&1
}
core_wait() { i=0; while [ "$(cnt)" -lt 10 ] && [ $i -lt ${1:-45} ]; do sleep 2; i=$((i+1)); done; }
# Answer the BB10 installer's pending requests while system_server starts. The image adds a system
# app stock never had (NdDocuments.apk), so PackageManager asks the installer for a new gid
# (upd/current/android_new_gid_*) and BLOCKS until it is answered. The installer only acts when its
# activator runs, and the PPS watch that should run it does not fire on every device -- measured on a
# freshly flashed Classic (2026-10-11): system_server sat at 16 of 69 services for ten minutes, every
# arm, until activator.py was run by hand. Run it ourselves (the same one-shot sud_start runs at
# boot) whenever a request is waiting, until the activity service is up. Bounded: $1 seconds.
# Remove app data dirs a FAILED install left behind. A rolled-back install can leave
# /data/data/<pkg> holding nothing but its `lib` link, owned by the uid that attempt was given; the
# next install of that app gets a new uid and Android 4.3's installer refuses with -24
# INSTALL_FAILED_UID_CHANGED ("Unable to install this app") instead of replacing it. Seen with F-Droid
# on the Q5 (2026-10-12). Runs in arm's window where /data is up and system_server is not, so no
# install is in flight. Deliberately narrow: only a dir whose package is not in packages.list AND
# that contains nothing but `lib` -- never anything that could hold user data.
stale_datadirs() {
    L=${DD:-/data}/system/packages.list
    [ -s $L ] && [ "$(grep -c . $L)" -ge 20 ] || return 0
    for d in ${DD:-/data}/data/*; do
        [ -d "$d" ] || continue
        p=${d##*/}
        grep -q "^$p " $L && continue
        [ "$(ls -A "$d" 2>/dev/null)" = "lib" ] || continue
        rm -f "$d/lib" && rmdir "$d" 2>/dev/null && say "removed a failed install's leftover: $p"
    done
}
# One activator run at a time. Two that pick up the same request at once wreck it: one fails
# "File exists" on /apps/.new.<dname>, the other "No such file" -- measured on the Q5, 2026-10-26,
# this nudge and bar-install's in the same second (activator's own --pidfile did not stop it).
# bar-install takes the same lock; whoever finds it held by a live run skips, since that run is
# already answering the queue.
ACTLOCK=/dev/shmem/activator.nudge.lock
# ... and never next to the STOCK processor. A write to upd/current also starts sud.py (sud.sh, from
# the installer's PPS watch) a few seconds later, and the second of two processors on one request
# writes attempt::2 and rmtree()s /apps/.new.<dname> while the first is still copying into it: one
# reports "[Errno 93] Directory not empty", the other "success" minus the files the rmtree took.
# MEASURED (Classic, 2026-11-26, 11-27 and a controlled repeat 11-29): AutoRoot v2's btool reinstalls
# com.example.Term49 from /accounts/devuser/rootdata/Term49.bar on EVERY boot; sud.py took the job
# (12:19:09) and this nudge started activator.py one second later (12:19:10, nd-kick.job.Term49.bar
# "none 1") -> Term49 without META-INF/MANIFEST.MF -> "Unable to start Term49" (launcher err 2) after
# every restart. So: let a new request wait out the watch (INST_GRACE s), and skip while any sud.py
# or activator.py is alive -- a live one answers the queue anyway. bar-install 4.15 does the same.
# Kill switch: /accounts/devuser/rootdata/nd-kick-nocheck (the old behaviour).
INST_GRACE=8
installer_busy() { pidin -F "%A" 2>/dev/null | grep -q -e '[s]ud\.py' -e '[a]ctivator\.py'; }
installer_kick() {
    if [ ! -f $RD/nd-kick-nocheck ]; then
        installer_busy && return 0
        sleep $INST_GRACE
        installer_busy && return 0
    fi
    if ( set -C; echo $$ > $ACTLOCK ) 2>/dev/null; then
        qon $AQ -e STDIO_DEFAULT_BUFSIZE=32768 -e PYTHONIOENCODING=utf8:replace python3.2 \
            /base/usr/sbin/activator.py --timeout 5 --pidfile /var/run/activator.pid --best-effort >/dev/null 2>&1
        rm -f $ACTLOCK
    else
        kill -0 "$(cat $ACTLOCK 2>/dev/null)" 2>/dev/null || rm -f $ACTLOCK
    fi
}
# UNANS = the installer records without a result:: line, found with ONE grep over all of them.
# It was one grep per record, every 5 s for the whole boot: each spawn costs the storage driver
# several path lookups (the exec and its libraries). MEASURED (Classic, 55 records, 2026-11-17):
# 0.57 s per pass and ~40 ms/s of driver CPU at idle; one grep -c over all records: 12 ms.
# (ksh `read` cannot read a PPS object, so it has to be a grep.) Kill switch: /dev/shmem/nd-noonegrep.
unanswered() {
    UNANS=
    if [ -f /dev/shmem/nd-noonegrep ]; then
        for g in /pps/system/installer/upd/current/*; do
            [ -f "$g" ] && ! grep -q "^result::" "$g" 2>/dev/null && UNANS="$UNANS $g"
        done
        return 0
    fi
    for l in $(grep -c "^result::" /dev/null /pps/system/installer/upd/current/* 2>/dev/null); do
        case $l in /dev/null:*) continue ;; esac
        [ "${l##*:}" = 0 ] && UNANS="$UNANS ${l%:*}"
    done
}
gid_in() {
    for g in $UNANS; do case ${g##*/} in android_new_gid_*) return 0 ;; esac; done
    return 1
}
gid_pending() { unanswered; gid_in; }
# Any installer request still waiting for an answer: android_new_gid_*, android_install_* (the
# Android half of a BB10 install), runtimeInstall.*, job.*. BB10 answers these from activator.py,
# which a ppsnetd watch is supposed to start -- and neither test phone runs ppsnetd at all, so
# installs from the file browser, from apk/Rubus and from pm all depended on something else
# happening to nudge it. Each request gets at most 12 nudges (~1 min), so one that can never finish
# (a permissions prompt nobody answers, a stale object) cannot keep waking the phone.
req_in() {
    for g in $UNANS; do
        # The budget resets when the request moves (its progress:: line changes) -- e.g. after the
        # user accepts a permissions prompt -- so a live install is never left without a nudge.
        k=/dev/shmem/nd-kick.${g##*/}
        pr=$(grep "^progress::" "$g" 2>/dev/null); pr=${pr:-none}
        # At the permissions prompt the request waits for a TAP, not for the installer -- and an
        # activator run then processes it a second time, finds its apk already moved and writes a
        # bogus "OSError ... No such file" failure over the install that is still running (Q5,
        # 2026-10-26; the microG failure on the Classic, 2026-10-24). Leave it alone.
        [ "$pr" = "progress::50" ] && continue
        sp=; n=
        [ -f $k ] && read sp n < $k
        [ "$sp" = "$pr" ] || n=0
        n=${n:-0}
        [ "$n" -ge 12 ] && continue
        echo "$pr $((n + 1))" > $k
        return 0
    done
    return 1
}
# The stock "migration logging" that nobody stops. AutoRoot's install.sh leaves a switchzone record
# every boot; the first installer run after it (ours: installer_kick) therefore runs
# /base/scripts/migration_logging.sh preboot, which starts `sloginfo -w`, `slog2info -w` and
# migration_processes_info.sh writing into a 48 MB loop filesystem -- and only an OS migration's
# "final" step would stop them. MEASURED (Q5, 2026-11-23, ~8 h after boot): slog2info 22m28s of CPU,
# sloginfo 1m42s, the filesystem 100% full. Kill only, by the pids the stock script recorded, and
# only when they still name the loggers; the shell script gets -9 (see PROCESS GROUPS).
mig_stop() {
    mk=
    for f in /tmp/mig_sloginfo.pid /tmp/mig_slog2info.pid; do
        [ -f $f ] || continue
        p=; read p < $f 2>/dev/null
        case "$p" in ''|*[!0-9]*) continue;; esac
        pidin -p $p -F "%N" 2>/dev/null | grep -q "slog" && kill $p 2>/dev/null && mk="$mk $p"
        rm -f $f          # as the stock mig_stop_logging does: a stale pid must not be "stopped" later
    done
    for p in $(pidin -F "%a %A" 2>/dev/null | grep "[m]igration_processes_info" | sort -u | while read a b; do echo $a; done); do
        kill -9 $p 2>/dev/null && mk="$mk $p"
    done
    [ -n "$mk" ] && hist core "stopped the stock migration loggers (pids$mk)"
    return 0
}
# batch529: A DEAD CORE THAT STILL SAID "READY". MEASURED (.126, r341, batch528): system_server died twice
# (FATAL EXCEPTION IN SYSTEM PROCESS: PIMSyncWorker), the second time BB10's Android lowmemorykiller answered with
# "system server is killed, kill everything ... init is killed": no Android process left, the core never came back,
# yet $READY stayed, `newdroid status` said "ready: yes", the history said nothing, and Android apps silently did
# not start. corewatch runs in gidwatch's 5 s loop, only while $READY exists -- arm, disarm and install remove
# $READY before they stop a core, so a deliberate off/arm/upgrade is never judged. Cost: a `kill -0` of the
# remembered system_server pid (a shell builtin, no process) each round, one pidin a minute, and a pidin a round
# only while system_server is missing. (Measured: a kill -9 of system_server -> the lmk kills the whole core -> the
# launcher's one automatic restart brings it back in ~10 s; the next death stays down.)
# "Core alive" = a system_server process (uid 810) -- the process whose death takes the core down. Missing:
#   - system_server back within 120 s (Android's init restarted it, or the launcher's one automatic restart of the
#     whole core): only a history line and $CORELAST (apps were closed, the core goes on);
#   - no Android init for 30 s (and no system_server), or no system_server for 120 s: the core is down. $READY is
#     removed (app packages queue their APKs again), $COREDOWN says since when and why (the core's own log lines from slog2), one
#     history line, one BB10 notification. The launcher's stale state is cleared (core_unstick, only with no Android
#     process left) so a start can work -- but the core is NOT restarted here: the deaths seen were a crash that
#     repeats at every start (the PIM sync) and the storage floor, so an automatic start would die the same way, and
#     scripted core restarts have wedged the Player before. What starts it: opening an Android app (the navigator
#     starts the Player -- MEASURED .126: AntennaPod from the home screen, core up and re-verified in ~90 s, with a
#     shrimp left over from the dead core), `newdroid on` (core_revive) or a device restart.
#   - while $COREDOWN stands, every 30 s: a core that came back by other means (an app opened from the home screen)
#     is verified by settle and marked ready again.
# Kill switch: $RD/nd-nocorewatch.
sspid() { pidin -F "%a %U %A" 2>/dev/null | sed -n 's/^ *\([0-9][0-9]*\)  *810  *system_server *$/\1/p' | sed -n 1p; }
# "<system_server pid> <Android init pid>" (either may be empty), one pidin
corepids() { pidin -F "%a %U %N %A" 2>/dev/null | awk '$2 == 810 && $4 == "system_server" { s = $1 } $2 == 800 && $3 ~ /bin\/init$/ { i = $1 } END { print s " " i }'; }
navalive() { pidin -F "%N" 2>/dev/null | grep -q "navigator *$"; }
# core_why <HH:MM:SS of the loss>: the core's own reason, from the Android log lines in slog2 since a minute before it
# (slog2info ~4 s on the Q5; only when system_server is gone)
core_why() {
    slog2info 2>/dev/null | awk -v since="$1" '
        function secs(t,  a) { split(t, a, ":"); return a[1] * 3600 + a[2] * 60 + int(a[3]) }
        BEGIN { s0 = secs(since) - 60 }
        {   d = secs($3) - s0; if (d < -43200) d += 86400; if (d > 43200) d -= 86400; if (d < 0) next
            if (grab && $0 ~ /AndroidRuntime/) { m = $0; sub(/^.*AndroidRuntime\([^)]*\): */, "", m); exc = m; grab = 0 }
            if ($0 ~ /FATAL EXCEPTION IN SYSTEM PROCESS/) { m = $0; sub(/^.*SYSTEM PROCESS: */, "", m); fat = m; exc = ""; grab = 1 }
            if ($0 ~ /system server is killed/) sk = 1
            if ($0 ~ /init is killed/) ik = 1
            if ($0 ~ /lmk_cmd_shrink/) sh = 1 }
        END {
            if (length(exc) > 140) exc = substr(exc, 1, 140) "..."
            if (fat != "") { r = "system_server crashed: " (exc != "" ? exc : "an exception") " on thread " fat
                             if (sk || ik) r = r "; the low-memory killer then stopped the whole core" }
            else if (sk || ik) r = "system_server died and the low-memory killer stopped the whole core" (sh ? " (after a BB10 memory request)" : "")
            else r = "system_server died (no reason in the Android log)"
            print r }'
}
core_down() {
    cd_w=$(core_why "$cw_lt"); cd_n=$(cnt)
    [ -f $READY ] || return 0                   # an arm/off/install started meanwhile: theirs now
    rm -f $READY
    { echo "$cw_ld"; echo "$cd_w"; } > $COREDOWN; chmod 644 $COREDOWN
    hist core "the Android core is DOWN since $cw_lt (no system_server; android procs $cd_n): $cd_w -- ready mark removed; not restarted automatically (opening an Android app, newdroid on, or a restart starts it)"
    core_unstick
    notify "Android 6 runtime" "Android stopped and its apps were closed. Opening an Android app starts it again (about a minute); if it does not, restart the device." uib
}
corewatch() {
    [ -f $RD/nd-nocorewatch ] && return 0
    if [ ! -f $READY ]; then
        cw_ss=; cw_lost=; cw_z=; cw_n=0
        [ -f $COREDOWN ] || { cw_up=0; return 0; }
        cw_up=$((cw_up + 1)); [ $((cw_up % 6)) = 0 ] || return 0
        boot_running && return 0; [ -f $BOOTLOCK ] && return 0
        if [ -n "$(sspid)" ] && [ -n "$(zyg)" ]; then
            [ $cw_up -ge 12 ] || return 0            # twice, 30 s apart
            hist core "the Android core is running again (started by other means) -- verifying it"
            rm -f $COREDOWN; cw_up=0; settle_bg
        else cw_up=0; fi
        return 0
    fi
    cw_n=$((cw_n + 1))
    if [ -n "$cw_ss" ] && [ -z "$cw_lost" ] && kill -0 "$cw_ss" 2>/dev/null && [ $((cw_n % 12)) != 0 ]; then return 0; fi
    cw_p=$(corepids); cw_s=${cw_p% *}; cw_i=${cw_p#* }
    if [ -n "$cw_s" ]; then
        if [ -n "$cw_lost" ]; then
            # Who brought it back: Android's init (same init pid: it restarted zygote + system_server), or -- MEASURED
            # (.126, kill -9 of system_server) -- the lowmemorykiller killed the whole core ("system server is killed,
            # kill everything ... init is killed") and BB10's launcher started a new one at once: its ONE automatic
            # restart after an explicit start ("Restarts remaining=1" -> "Restart allowed"); the next death gets
            # "Restart denied" and the core stays down (batch528's 12:33 / 12:40).
            if [ -n "$cw_in" ] && [ "$cw_i" = "$cw_in" ]; then cw_h="Android restarted system_server"
            else cw_h="the whole core was stopped and BB10's launcher started it again (its one automatic restart: a second death stays down)"; fi
            cw_z2=$(zyg); grep -q "pid $cw_z2\] === dex-inject done: defined=" /tmp/dexinject.log 2>/dev/null && cw_j=yes || cw_j=NO
            cw_w=$(core_why "$cw_lt")
            echo "$(date) system_server died; $cw_h after $((SECONDS - cw_lost)) s: $cw_w" > $CORELAST; chmod 644 $CORELAST
            hist core "system_server died at $cw_lt; $cw_h after $((SECONDS - cw_lost)) s (pid $cw_ss -> $cw_s, injected zygote: $cw_j; apps were closed): $cw_w"
        fi
        cw_ss=$cw_s; cw_in=$cw_i; cw_lost=; cw_z=; return 0
    fi
    [ -n "$cw_lost" ] || { cw_lost=$SECONDS; cw_ld=$(date); set -- $cw_ld; cw_lt=$4; }
    # Android's init gone too = nothing in the core can bring system_server back. Not "no Android process": MEASURED
    # (.126) the lmk's "kill everything" left a shrimp (uid 810) alive, so a process count never reached 0.
    if [ -z "$cw_i" ]; then cw_z=${cw_z:-$SECONDS}; else cw_z=; fi
    if { [ -n "$cw_z" ] && [ $((SECONDS - cw_z)) -ge 30 ]; } || [ $((SECONDS - cw_lost)) -ge 120 ]; then
        navalive || return 0                     # the phone is shutting down: nobody to tell
        core_down; cw_ss=; cw_lost=; cw_z=
    fi
}
# b537: MEDIASERVER IN A RESTART LOOP. After a boot that took the arm's refresh path (a core started between mount and
# trust, r344 notes), the refreshed image files can be PathTrust-poisoned for the rest of the boot: the zygote gets
# `dlopen libmedia_jni.so: Not permitted` and mediaserver exits with status 1 ~0.4 s after every start; Android's init
# restarts it every ~5 s ("process 'media' killing any children"), system_server sits in "Waiting for service
# media.player", and the core dies twice and stays down (.117, r343/r344 and 2026-12-13 18:20). `newdroid on` alone keeps
# the poisoned inodes; `newdroid off` + `newdroid on` re-mounts the image (fresh inodes) and cures it. So that is done
# here, automatically, AT MOST ONCE PER BOOT ($MFDONE is in RAM): never a loop of core restarts.
# Detected two ways: gidwatch's mediawatch (5 s rounds while the boot is ready: a `kill -0` of the remembered
# mediaserver pid, a pidin only when it is gone) and, in the boot job, a 30 s sample when the health check failed.
# Kill switches: $RD/nd-nomediawatch (no watching), $RD/nd-nomediafix (detect and log, never recover).
# TEST HOOKS, one shot, never set in normal use: /dev/shmem/nd-test-medialoop (gidwatch acts as if mediaserver loops)
# and $RD/nd-test-medialoop-boot (the next boot job does, after its health check).
MFDONE=/dev/shmem/nd-mediafix.done
MWTEST=/dev/shmem/nd-test-medialoop
mspid() { pidin -F "%a %A" 2>/dev/null | sed -n 's/^ *\([0-9][0-9]*\)  *\/system\/bin\/mediaserver *$/\1/p' | sed -n 1p; }
# init's own words about 'media' (exits + "killing any children") in slog2 -- for the history line only (~4 s)
msloglines() { slog2info 2>/dev/null | grep -c "process 'media'"; }
# mw_sample <seconds>: 0 = mediaserver is restarting in a loop (gone, or a new pid, at >= 1/4 of 2 s polls)
mw_sample() {
    ms_t=$SECONDS; ms_n=0; ms_e=0; ms_l=$(mspid)
    while [ $((SECONDS - ms_t)) -lt ${1:-30} ]; do
        sleep 2; ms_p=$(mspid); ms_n=$((ms_n + 1))
        { [ -z "$ms_p" ] || [ "$ms_p" != "$ms_l" ]; } && ms_e=$((ms_e + 1))
        ms_l=$ms_p
    done
    mw_why="mediaserver gone or restarted at $ms_e of $ms_n polls in $((SECONDS - ms_t)) s"
    [ $ms_n -ge 4 ] && [ $((ms_e * 4)) -ge $ms_n ]
}
mediawatch() {
    [ -f $RD/nd-nomediawatch ] && return 0
    # (the boot hook's lock file outlives its job -- MEASURED on .126: a dead pid in it hours later -- so a live pid)
    if [ ! -f $READY ] || boot_running; then mw_p=; mw_e=0; return 0; fi
    if [ -f $MWTEST ]; then
        rm -f $MWTEST; mw_why="TEST ($MWTEST)"
    elif [ -n "$mw_p" ] && kill -0 "$mw_p" 2>/dev/null; then
        return 0                                     # the steady state: one builtin, no spawn
    else
        mw_new=$(mspid)
        # an event: the mediaserver we knew is gone, or there is none at all
        if [ -n "$mw_p" ] || [ -z "$mw_new" ]; then
            if [ $mw_e = 0 ] || [ $((SECONDS - mw_t0)) -gt 90 ]; then mw_e=0; mw_t0=$SECONDS; fi
            mw_e=$((mw_e + 1))
        fi
        mw_p=$mw_new
        # A crash that init restarts once is 1-2 events; the loop is one every round (~6 in 35 s).
        [ $mw_e -ge 6 ] || return 0
        mw_why="mediaserver gone or new $mw_e times in $((SECONDS - mw_t0)) s"
    fi
    mw_e=0; mw_p=
    if [ -f $MFDONE ]; then
        [ -f $MFDONE.said ] || { : > $MFDONE.said; hist core "mediaserver loops again ($mw_why) -- the automatic off+on was already used this boot; not again (newdroid off, newdroid on, or a restart)"; }
        return 0
    fi
    /bin/on $ONS -d /bin/sh -c "trap '' HUP; ( set -C; echo \$\$ > $BOOTLOCK ) 2>/dev/null || { [ -f $BOOTLOCK ] && kill -0 \$(cat $BOOTLOCK) 2>/dev/null && exit 0; echo \$\$ > $BOOTLOCK; }; /bin/sh -s mediafix '$mw_why' < $PKG/newdroid-overlay.sh >> $RD/newdroid-boot.log 2>&1; rm -f $BOOTLOCK" </dev/null >/dev/null 2>&1
}
# mediafix <why>: the one off+on of this boot. 0 = re-armed and verified (caller marks it ready); 1 = tried, did not
# work (stock restored, or the image could not be unmounted and stays armed); 2 = not tried (done already, or switched off).
mediafix() {
    if [ -f $RD/nd-nomediafix ]; then hist core "mediaserver loop ($1) -- automatic recovery switched off (nd-nomediafix)"; return 2; fi
    ( set -C; : > $MFDONE ) 2>/dev/null || { hist core "mediaserver loop ($1) -- the automatic off+on was already used this boot; not again"; return 2; }
    chmod 644 $MFDONE 2>/dev/null
    ND_PH=1; ph "mediafix: $1"
    hist core "mediaserver is restarting in a loop ($1; slog lines about 'media': $(msloglines)) -- one newdroid off + on (re-mount = fresh image inodes), once per boot"
    diag "mediafix: $1"
    disarm_quiet
    if mounted; then hist core "mediafix: the image could not be unmounted (busy) -- left armed"; return 1; fi
    ph "mediafix: off done (procs $(cnt))"
    ( arm ) || { hist core "mediafix: arm failed -- stock runtime (procs $(cnt))"; mounted && disarm_quiet; return 1; }
    ph "mediafix: on done"
    if healthy && ! mw_sample 20; then hist core "mediafix: runtime verified after off+on, mediaserver steady (pid $(mspid))"; return 0; fi
    hist core "mediafix: not healthy after off+on (zygote $(zyg), procs $(cnt); $mw_why) -- restoring stock"
    diag "mediafix: unhealthy"; disarm_quiet; return 1
}
# core_revive: `newdroid on` with the image armed but the core dead (corewatch's $COREDOWN, or no zygote and no
# system_server twice 5 s apart, nothing else starting it): ONE clean core start -- core_stop first, because a
# leftover (binder, uid 810, outlives init) makes every start fail -- then the usual wait for the services.
# 0 = started, 1 = not needed, 2 = the core did not come up.
core_revive() {
    [ -f $READY ] && return 1
    [ -f $RD/dex-inject.on ] || return 1
    if [ ! -f $COREDOWN ]; then
        [ -z "$(sspid)" ] && [ -z "$(zyg)" ] || return 1
        sleep 5; [ -z "$(sspid)" ] && [ -z "$(zyg)" ] || return 1
    fi
    hist core "newdroid on: armed, but the core is not running$([ -f $COREDOWN ] && echo " (down since $(sed -n 1p $COREDOWN))") -- one clean core start"
    say "Android 6 is armed but its core is not running -- starting it (a minute or two)"
    rm -f $COREDOWN $CORELAST
    core_stop
    core_start_data || { hist core "newdroid on: the core did not start (procs $(cnt))"; diag "core_revive"; return 2; }
    core_wait 45
    installer_answer 300 || say "WARNING: Android system services are slow to start"
    /bin/on $ONS -d /bin/sh -c "trap '' HUP; /bin/sh -s gidwatch < $PKG/newdroid-overlay.sh" </dev/null >/dev/null 2>&1
    return 0
}
# The same answer for the whole boot, not just while arm runs. system_server also asks for a gid when
# the NAVIGATOR restarts the Player (it closes it whenever no Android window is open) and finds an app
# without one -- measured: a half-installed APK made every later Player start sit at 16 services. On
# a device where ppsnetd is not running, nothing else ever answers. One instance; a request costs one
# activator run, the idle loop costs a directory glob every 5 s.
gw_lcd_on() {
    case "$(cat /pps/services/backlight/display0/state 2>/dev/null)" in
        *"CurrentBrightness:n:0.000"*) return 1 ;;
        *"CurrentBrightness:n:"*) return 0 ;;
    esac
    return 0
}
gw_wait_lcd_on() {
    _dp=/pps/services/backlight/display0/state
    if [ -e "$_dp" ] && exec 7< "$_dp?wait" 2>/dev/null; then
        while IFS= read -r _gl <&7; do
            case "$_gl" in
                *"CurrentBrightness:n:0.000"*) ;;
                *"CurrentBrightness:n:"*) break ;;
            esac
        done
        exec 7<&-
    else
        sleep 300
    fi
}
gidwatch() {
    P=$RD/nd-gidwatch.pid
    # A live pid is not proof: QNX hands out similar pids every boot, so a pid file left from the
    # previous boot named some unrelated process and no watcher ran at all (Classic, 2026-10-12).
    # One watcher -- but the one running THIS script. A package upgrade starts a new gidwatch while the
    # old one (started from the previous script, which it parsed whole at start) is still alive; it
    # used to return here, so the old code ran until the next restart. MEASURED (.117, 2026-11-29):
    # after the r318 upgrade the r317 watcher still nudged a second installer next to sud.py and a
    # CTS install failed with "META-INF/MANIFEST.MF: No such file" -- the Term49 race r318 fixes.
    # So the running watcher records its script's checksum, and a different one replaces it.
    GV=$(cksum < $PKG/newdroid-overlay.sh 2>/dev/null)
    if [ -f $P ] && pidin -p "$(cat $P)" arg 2>/dev/null | grep -q gidwatch; then
        [ "$(cat $P.ver 2>/dev/null)" = "$GV" ] && return 0
        kill -9 "$(cat $P)" 2>/dev/null
        hist core "replaced the install watcher from the previous script version"
    fi
    # Hold NOTHING open on /accounts for the life of the boot: this shell's stdin is this script
    # (`sh -s gidwatch < newdroid-overlay.sh`) and an open file there can keep shutdown from
    # unmounting it -- the first restart with gidwatch running hung (Classic, 2026-10-12). The
    # whole `case` below was parsed before this runs, so the script is no longer needed.
    # Every other descriptor too: started from arm it inherits rootd's output file (open for write,
    # already unlinked) as fd 4 -- the same kind of handle on the same filesystem.
    cd / ; exec 0</dev/null 1>/dev/null 2>&1 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&-
    echo $$ > $P; echo "$GV" > $P.ver
    RDD=/accounts/1000/shared/misc/apk/rootd
    mgn=0; mgd=
    cw_ss=; cw_in=; cw_lost=; cw_lt=; cw_ld=; cw_z=; cw_n=0; cw_up=0
    mw_p=; mw_e=0; mw_t0=0; mw_why=
    while [ -d $PKG ]; do
        if ! gw_lcd_on; then
            gw_wait_lcd_on
            continue
        fi
        corewatch
        mediawatch      # b537
        unanswered
        { gid_in || req_in; } && installer_kick
        spool_scan
        # Keep bb10-rootd alive for the boot. It died once mid-session on the Classic (2026-10-12,
        # cause not found) and every later `sudo` and newdroid upgrade then said "restart first".
        # Its own boot script trusts its dir and starts it; rootd refuses to run twice.
        rp=; read rp < $RDD/rootd.pid 2>/dev/null           # no cat: a spawn every 5 s
        if [ -f $RDD/boot.d/20-rootd.sh ] && ! kill -0 "${rp:-x}" 2>/dev/null; then
            /bin/sh -s < $RDD/boot.d/20-rootd.sh >/dev/null 2>&1
        fi
        # The boot job is gone but never said it was done: finish its work (see `bootrescue`).
        # Kill switch: $RD/nd-nobootrescue.
        if [ -f $BOOTRUN ] && [ ! -f $RD/nd-nobootrescue ]; then
            bp=; read bp < $BOOTRUN 2>/dev/null
            case "$bp" in ''|*[!0-9]*) bp=;; esac
            if [ -n "$bp" ] && ! kill -0 $bp 2>/dev/null; then
                /bin/on $ONS -d /bin/sh -c "trap '' HUP; /bin/sh -s bootrescue < $PKG/newdroid-overlay.sh >> $RD/newdroid-boot.log 2>&1" </dev/null >/dev/null 2>&1
            fi
        fi
        # The stock migration loggers (see mig_stop), once, when the boot has been ready and the
        # installer idle for ~2 minutes. Kill switch: $RD/nd-nomigstop.
        if [ -z "$mgd" ] && [ -f $READY ] && [ -f /tmp/mig_slog2info.pid ] && [ ! -f $ACTLOCK ] && [ ! -f $RD/nd-nomigstop ]; then
            mgn=$((mgn + 1)); [ $mgn -ge 24 ] && { mig_stop; mgd=1; }
        else mgn=0; fi
        cardwatch
        app_ssl_watch
        sleep 5
    done
    rm -f $P
}
# batch523: the bundled-app / slot-free cards (syscards, pmcards) back after BB10's INSTALLER dropped them.
# MEASURED (Q5 .126, r340, 2026-12-11): a developer install (bar-install of finishstart over its own slot,
# Dev Mode on) starts sud.py, whose startup "catalog reconcile" (deckard installer/processor.pyc: "Any catalogue
# referring to a non-existent app is updated to remove that entry") deletes every navigator entry without an
# /apps/<dname> -- slog: navigator "apps_delete: com.android.videoeditor.ndsysCard" 3 s before sud's first line.
# Cards 2 -> 0 at 03:15:00, still 0 after the install (03:18) and after Dev Mode off (03:19); Dev Mode on by
# itself changed nothing. The cards then stayed away until the next settle or restart (r339 known limitation).
# So: when the navigator's applications object is newer than our last card pass, the boot is ready, the core
# is up and no sud.py/activator.py runs (a running sud would reconcile them away again), redo the pass. Steady
# state is two shell tests every 5 s (-nt is a builtin: no spawn); the object changes only on installs.
# With it (b523-1, same cycle): 2 -> 0 at 03:59:37, back to 2 at 04:01:45 once sud.py had exited, still 2 after
# the install finished and after Dev Mode off.
# Kill switch: $RD/nd-nocardwatch.
CARDMARK=/dev/shmem/nd-cards.mark
cardwatch() {
    [ -f $READY ] && [ -d /data/dalvik-cache ] || return 0
    [ -f $CARDMARK ] && ! [ $SCN -nt $CARDMARK ] && return 0
    [ -f $RD/nd-nocardwatch ] && return 0
    installer_busy && return 0
    boot_running && return 0
    mounted || return 0
    syscards; pmcards
    : > $CARDMARK
    return 0
}
SSLMARK=/dev/shmem/nd-appssl.mark
app_ssl_watch() {
    [ -f $READY ] && [ -f /data/system/packages.list ] || return 0
    [ -f $RD/nd-no-appssl ] && return 0
    _need_ssl=0
    if [ ! -f $SSLMARK ] || [ /data/system/packages.list -nt $SSLMARK ] || [ /data/app-lib -nt $SSLMARK ]; then
        _need_ssl=1
    elif [ -d $RD/nd-appssl-cache ]; then
        for _sc in $RD/nd-appssl-cache/*; do
            [ -d "$_sc" ] || continue
            _sb=${_sc##*/}
            [ -d "/data/app-lib/$_sb" ] || { _need_ssl=1; break; }
            if [ -f "$_sc/libnds.so" ] && [ ! -f "/data/app-lib/$_sb/libnds.so" ]; then
                _need_ssl=1; break
            fi
            if [ -f "$_sc/libndcrpt.so" ] && [ ! -f "/data/app-lib/$_sb/libndcrpt.so" ]; then
                _need_ssl=1; break
            fi
        done
    fi
    [ "$_need_ssl" = 1 ] || return 0
    installer_busy && return 0
    boot_running && return 0
    mounted || return 0
    app_ssl_isolate
    : > $SSLMARK
    return 0
}
# Installs that Android apps hand over through PackageInstaller sessions (Aurora Store, and any store
# that installs split APK sets): the app's process cannot reach BB10's installer, so the Layer-1
# PackageInstaller writes the files to /data/nd-install/<uid>-<session>/ and a "commit" file, and
# root picks them up here. One rename claims a request, so a slow job is never started twice.
NDSPOOL=/data/nd-install
spool_scan() {
    [ -d /data/dalvik-cache ] || return 0          # core down: /data is a bare mountpoint
    [ -d $NDSPOOL ] || { mkdir $NDSPOOL 2>/dev/null && chmod 1777 $NDSPOOL; }
    for c in $NDSPOOL/*/commit; do
        [ -f "$c" ] || continue
        d=${c%/commit}
        mv -f "$c" "$d/taken" 2>/dev/null || continue
        /bin/on $ONS -d /bin/sh -c "trap '' HUP; /bin/sh -s spool '$d' < $PKG/newdroid-overlay.sh" </dev/null >/dev/null 2>&1
    done
}
# spool <dir>: run one claimed request, and answer it in <dir>/result as "<code> <message>"
# (0 installed, 1 failed, 3 the permissions screen was not answered) -- what the app's session waits for.
spool_job() {
    d=$1
    case "$d" in $NDSPOOL/*) ;; *) return 1 ;; esac
    req=$(sed -n 1p "$d/taken" 2>/dev/null); arg=$(sed -n 2p "$d/taken" 2>/dev/null)
    L=/dev/shmem/nd-spool.lock; n=0     # one at a time: BB10's installer takes one at a time anyway
    while ! ( set -C; echo $$ > $L ) 2>/dev/null; do
        kill -0 "$(cat $L 2>/dev/null)" 2>/dev/null || rm -f $L
        sleep 3; n=$((n+1)); [ $n -gt 1200 ] && { answer "$d" 1 "another install has been running for an hour"; return 1; }
    done
    bi_ready || { rm -f $L; answer "$d" 1 "bar-install is not installed"; return 1; }
    case "$req" in
    install)
        hist spool "install from $d${arg:+ ($arg)}"
        # Out of the Player's storage quota first: /data counts against it, and the install is
        # about to put two more copies there (BB10's /apps copy and Android's /data/app copy). With
        # the store's own download also inside it, a 46 MB app needed ~180 MB of a quota that had
        # 100 left (Q5, 2026-10-26: Aurora's VLC download died in write()). Root's staging dir is
        # outside it.
        # Moved, not copied, where it can be: one filesystem, so a rename costs no space at all (a cp
        # held a fourth full copy of the app during the install). cp only as the fallback.
        # Not Google's own Play services / Play Store / services framework. A store offers them as an
        # "update" to microG, which uses the same package names (Aurora, Q5 2026-10-27: Play services
        # 26.26.34 over microG 0.3.17). Signed by Google, they cannot replace microG (Android refuses
        # the other key), and without microG they install but cannot work here -- they need to be
        # privileged system apps on a Google-certified phone -- while every app that finds them stops
        # using microG. microG's own builds (version 0.x) still go through.
        for g_ in "$d"/*.apk; do
            [ -f "$g_" ] || continue
            gi_=$($BI --info "$g_" 2>/dev/null)
            gp_=$(echo "$gi_" | sed -n 's/^PACKAGE //p'); gv_=$(echo "$gi_" | sed -n 's/^VERSIONNAME //p')
            case "$gp_" in com.google.android.gms|com.android.vending|com.google.android.gsf)
                case "$gv_" in 0.*) ;; *)
                    rm -f $L; answer "$d" 1 "Google Play services cannot run on BlackBerry -- install microG from Rubus instead"; return 1 ;;
                esac ;;
            esac
        done
        # batch500: slot-free store installs (opt-in: $RD/nd-spool-pm). A single APK goes to Android's PackageManager;
        # the runtime registers it with BB10 itself (source::apk -- no developer slot).
        # batch501: a split set too, when bar-install can place splits for it (4.19 --splits-only); else bar-install below.
        sp_n=0; for g_ in "$d"/*.apk; do [ -f "$g_" ] && sp_n=$((sp_n + 1)); done
        if [ -f $RD/nd-spool-pm ] && { [ $sp_n = 1 ] || { [ $sp_n -gt 1 ] && bi_splits_ok; }; } && ! pmc_off; then
            if [ $sp_n = 1 ]; then for g_ in "$d"/*.apk; do sp_o=$(pmapp install "$g_" 2>&1 | sed -n '$p'); done
            else sp_o=$(pmapp install "$d" 2>&1 | sed -n '$p'); fi
            echo "spool (slot-free): $sp_o" >> $HIST
            rm -f "$d"/*.apk
            case "$sp_o" in OK*) answer "$d" 0 "installed" ;; *) answer "$d" 1 "${sp_o#FAILED }" ;; esac
            rm -f $L; return 0
        fi
        w=$RD/bar-tmp/spool.$$; mkdir -p $w; ok=1
        for f in "$d"/*.apk; do
            [ -f "$f" ] || continue
            mv -f "$f" $w/ 2>/dev/null || { cp "$f" $w/ 2>/dev/null && rm -f "$f"; } || { ok=0; break; }
        done
        if [ $ok = 0 ]; then mv -f $w/*.apk "$d"/ 2>/dev/null; rm -rf $w; w=$d; fi
        out=$($BI --system --apks "$w" </dev/null 2>&1); r=$?
        [ "$w" = "$d" ] || rm -rf $w
        bi_owner
        echo "$out" >> $HIST
        # BB10's sandbox keeps a full copy of the APK at /apps/<pkg>.<id>/android/ that only the install
        # itself reads (icon, manifest); the runtime runs from /data/app. A store install doubles every
        # app's size, and the perimeter's write threshold is reached long before the disk is full:
        # TikTok (201 MB, Q5 2026-11-09) failed with "Ran out of disk space" placing its native libs
        # while the device showed 1 GB free. Drop it once the install has succeeded.
        case "$r:$out" in 0:*"Installed successfully"*)
            # r345: NOT deleted any more. BB10's launch check (QNXInstallerService isNativeInstalled) hashes THIS
            # file, so deleting it made every launch fail "Missing apk for <dname>" (Classic, r343, 2026-12-12:
            # developer installs and, through the prefix glob <pkg>.*, other apps whose package name starts with
            # this one). Instead each copy of exactly this package that has the same bytes as Android's /data/app
            # copy becomes a hard link to it (pmc_linkone: link, then rename over) -- the space is saved the same way.
            case "$gp_" in ''|*[!A-Za-z0-9._]*) ;; *)
                for g_ in /apps/$gp_.*/android; do
                    g_=${g_#/apps/}; g_=${g_%/android}
                    case "${g_#$gp_.}" in ''|*.*) continue ;; esac   # <pkg>.<id>: the id has no dot (not a longer package name)
                    pmc_linkone $gp_ $g_
                done ;;
            esac ;;
        esac
        case "$r:$out" in
        0:*"Installed successfully"*) answer "$d" 0 "installed" ;;
        *"Nobody answered"*)          answer "$d" 3 "the permissions screen was not answered" ;;
        *) answer "$d" 1 "$(echo "$out" | grep -E "ERROR|Failed|WARNING: the app" | sed -n '$p')" ;;
        esac ;;
    uninstall)
        case "$arg" in ''|*[!A-Za-z0-9._]*) rm -f $L; answer "$d" 1 "bad package name"; return 1 ;; esac
        hist spool "uninstall $arg"
        # By BB10's own record of the app (/apps/<package>.<id>), not by an id derived from the APK:
        # apps installed by older tools carry other ids (Netflix on the Q5: andrB..., where the
        # APK derives testE...), and the derived one then reports "already removed".
        dn=$(ls -d /apps/$arg.* 2>/dev/null | sed -n 1p); id=${dn##*/$arg.}
        if [ -z "$dn" ] || [ -z "$id" ]; then answer "$d" 1 "$arg is not installed"
        else
            out=$($BI --remove-id "$id" </dev/null 2>&1); r=$?; bi_owner
            echo "$out" >> $HIST
            [ -d /data/app-splits/$arg ] && rm -rf /data/app-splits/$arg
            [ $r = 0 ] && answer "$d" 0 "uninstalled" || answer "$d" 1 "$(echo "$out" | sed -n '$p')"
        fi ;;
    *) answer "$d" 1 "unknown request '$req'" ;;
    esac
    rm -f $L
}
answer() { echo "$2 $3" > "$1/result.tmp"; chmod 644 "$1/result.tmp"; mv -f "$1/result.tmp" "$1/result"; hist spool "$1: $2 $3"; }
installer_answer() {
    i=0; r=0
    while [ $i -lt ${1:-120} ]; do
        $AR/scripts/android-player-cmd.sh service check activity 2>/dev/null | grep -q ": found" && return 0
        # The first boot after an update dexopts EVERY installed app inside system_server, minutes with
        # a few big apps, and the navigator closes the Player ~40-60 s after a launch request when no
        # Android window is open. MEASURED (Q5, r142, 2026-11-10): the core died mid-dexopt, the
        # launcher's own restart died the same way and left a stale /data, and the runtime stayed down
        # until someone opened an app. Restart it here (core_start_data clears a stale /data); the
        # dexopts already done are kept, so each round gets further.
        if [ "$(cnt)" = 0 ] && [ $r -lt 2 ]; then
            r=$((r+1)); hist core "core died during startup (round $r) -- started again"
            core_start_data || diag "arm: restart during startup"
        fi
        gid_pending && installer_kick
        sleep 3; i=$((i+3))
    done
    return 1
}

# /data exists only while the Android core runs, and the navigator closes the Player ~40-60 s
# after a launch request when no Android app is on screen. Dexopt work can outlast that
# window (measured on a fresh Classic: 22 dexopts lost /data mid-run), so re-open it on demand.
need_data() { [ -d /data/dalvik-cache ] || core_start_data; }
# Start the core and wait for /data. Two ways it never appears, both able to last the whole boot:
#  - a STALE /data: an android resmgr that died without unregistering (core_stop slays the core)
#    leaves a dead path entry, and start-android-core.sh then fails in 0.4 s at `waitfor /data`,
#    every time. With no android process running an EMPTY /data can only be that; removing it is
#    the measured fix (notes: "pathmgr_unlink() of /data failed").
#  - a start request that is dropped: nothing starts at all. One more request after 30 s.
core_start_data() {
    core_unstick
    if [ "$(cnt)" = 0 ] && [ -e /data ] && [ ! -d /data/dalvik-cache ] && [ -z "$(ls -A /data 2>/dev/null)" ]; then
        hist core "stale /data with the core down: $(ls -ld /data 2>&1) -- removed"
        rm -r /data 2>/dev/null
    fi
    core_kick
    n=0
    while [ ! -d /data/dalvik-cache ] && [ $n -lt 90 ]; do
        sleep 1; n=$((n+1))
        [ $n = 30 ] && [ "$(cnt)" -lt 3 ] && { hist core "not up after 30 s (procs $(cnt)) -- start requested again"; core_kick; }
    done
    [ -d /data/dalvik-cache ]
}
# dexopt_one <src-as-the-VM-sees-it> <src-on-disk> <cache-file>: installd's own call, with a
# retry if /data vanished underneath it.
dexopt_one() {
    for t in 1 2; do
        need_data || return 1
        # never with a boot jar's cache entry missing (see BOOT-CLASSPATH CACHE ENTRIES below); the first
        # try asks only "all there?" (one ls), a retry waits for the zygote to finish them all
        if [ $t = 1 ]; then bcp_present || bcp_wait || return 1; else bcp_wait || return 1; fi
        rm -f "$3"
        BOOTCLASSPATH=$ZB $DEXOPT --zip 3 4 "$1" v=a,o=v 3< "$2" 4<> "$3" >/dev/null 2>&1
        # Built = a finished header. dexopt writes a 40-byte placeholder header (0xff) and the extracted
        # classes.dex BEFORE it starts its VM, and the real header ("dey\n036") only at the very end: a
        # dexopt whose VM never came up left a non-empty file and was counted as built. Kill switch:
        # $RD/nd-nodexmagic (back to "non-empty").
        fin "$3" && \
            { chown android_system:android_system "$3" 2>/dev/null; chmod 644 "$3"; return 0; }
    done
    rm -f "$3"; return 1
}
DEXOPT=/system/bin/dexopt

# BOOT-CLASSPATH CACHE ENTRIES (r320-appdex, release issue 46). /data/dalvik-cache/system@framework@<jar>
# @classes.dex for the 11 jars of init.cfg's BOOTCLASSPATH belong to the ZYGOTE: its VM creates each one,
# holds a lock on it and has its own dexopt child fill it. Any OTHER VM that finds one MISSING creates it
# itself -- and ours run as root:
#  - a root `dexopt` (dexopt_one) cannot optimise a boot jar (it is a dexopt already: "Rejecting recursive
#    optimization attempt on core.jar"), so it leaves the file it created behind owned 0:0 with the
#    placeholder header (40 bytes of 0xff). The zygote cannot write a root-owned file, finds it "stale and
#    not writable", gets "No valid entries found in bootclasspath" and aborts -- every zygote after that.
#    init died, the launcher's one auto-restart was spent ("Restart denied"), a uid-810 leftover stayed.
#    MEASURED (Q5 .117, r320-rc1 deploy, 2026-11-30): all 11 entries root-owned and broken, core dead.
#  - a root `dalvikvm` (the L1 odex build in arm) builds them properly, but root-owned: valid now, and
#    the first core that finds one stale (other jars at those paths: the stock core at the next boot, the
#    next upgrade) cannot rebuild it -- the same death, later.
# prep deletes system@framework@* (a new image = new jars), so the window core's zygote is rebuilding them
# exactly while arm's L1 build and appdex start: EVERY install, upgrade and deploy met this race; the
# r320 split made telephony-common.jar bigger and its rebuild longer. So:
#  1. nothing here runs a VM while a boot entry is missing: bcp_wait (appdex, the L1 build) waits until
#     the zygote has finished all of them, bcp_present (each dexopt_one) checks they are still there.
#     Root-owned but VALID entries (left by an earlier version's L1 build) count as usable: a VM opens a
#     finished entry and creates nothing. Kill switch: $RD/nd-nobcpguard.
#  2. every core start (core_unstick, i.e. core_kick / core_start_data, with no android process left)
#     first removes boot entries that are root-owned or have no finished header -- through the Player's
#     data dir ($APD), as /data is not mounted with the core down -- and the zygote rebuilds them. Only
#     those 11 names, never anything else in the cache. Kill switch: $RD/nd-nobcpheal.
# Healthy entries are owned by the zygote's uid and start with "dey": nothing here then waits or removes.
fmagic() { dd if="$1" bs=4 count=1 2>/dev/null; }      # "dey" (+\n) once dexopt has finished the file
# fin <cache file>: present AND finished. A system@app / non-boot system@framework entry left with the 0xff
# placeholder header (a dexopt whose VM never came up: MEASURED .117, r320-rc1/rc2 with the old script, all
# 73 of them, 810-owned) is NOT reusable: no app uid can rewrite it ("stale and not writable" in
# ContactsProvider/TelephonyProvider -> ClassNotFoundException -> system_server died). appdex and
# appdex_ready treat such an entry as missing, so appdex rebuilds it in place -- as root, after bcp_wait,
# chowned like every entry it makes. Kill switch $RD/nd-nodexmagic (back to "non-empty").
fin() { [ -s "$1" ] && { [ -f $RD/nd-nodexmagic ] || [ "$(fmagic "$1")" = dey ]; }; }
# STALE SYSTEM CACHE ENTRIES (batch528). A system@app / non-boot system@framework entry records the boot jars'
# entries it was optimised against. When those change (any deploy, upgrade or restore: the zygote rebuilds them for
# the new jars), a FINISHED entry built before is stale ("odex has stale dependencies"), and no app uid can rewrite it
# in the 810-owned cache ("Unable to open or create cache") -> ClassNotFoundException. fin() alone reused them.
# MEASURED (Q5 .126, 2026-12-11, published r341 restored over batch526's framework.jar the hour before): appdex
# "1 built, 87 reused"; ContactsProvider's entry (10:00) older than the boot entries (11:48) -> android.process.acore
# died at every start -> BB10's PIM sync (SyncWorker.createAccount) threw in system_server -> "Lowmemorykiller:
# system server is killed, kill everything ... init is killed" -> the Android core down, twice in 8 min, at 423 MB
# free. So: such an entry counts as missing when it is older than the newest boot-classpath entry in the same cache.
# Kill switch: $RD/nd-noappdexstale (back to fin alone).
# newest_bcp <cache dir>: the newest boot-classpath entry's path there ("" if none). Needs BCPN or bcp_names.
newest_bcp() {
    [ -f $RD/nd-noappdexstale ] && return 0
    [ -n "${BCPN:-}" ] || BCPN=$(bcp_names); [ -n "$BCPN" ] || return 0
    nb_n=$(cd "$1" 2>/dev/null && ls -t $BCPN 2>/dev/null | sed -n 1p)
    [ -n "$nb_n" ] && echo "$1/$nb_n"
}
# fresh <cache file> <newest boot entry or "">: finished and not older than it. STALE counts the stale ones.
fresh() {
    fin "$1" || return 1
    [ -n "${2:-}" ] && [ "$1" -ot "$2" ] && { STALE=$((${STALE:-0} + 1)); return 1; }
    return 0
}
fuid() { ls -ln "$1" 2>/dev/null | { read a b u r; echo $u; }; }
# The cache names of the boot jars that the served /system has (a missing jar gets no entry). Kept in
# BCPN for the run: init.cfg is outside the image, and the image only replaces jars that stock has.
bcp_names() {
    for bn_p in $(zbcp | sed 's/:/ /g'); do
        [ -f "$AR$bn_p" ] && echo "$(echo "${bn_p#/}" | sed 's,/,@,g')@classes.dex"
    done
}
# bcp_bad <cache dir>: one line "<reason> <name>" per boot entry that is not finished and zygote-owned:
# missing | header (not finished: being written, or abandoned) | rootbad (root-owned, not finished) |
# root (root-owned, finished). Needs BCPN.
bcp_bad() {
    for bb_n in $BCPN; do
        bb_f=$1/$bb_n
        [ -e "$bb_f" ] || { echo "missing $bb_n"; continue; }
        bb_m=$(fmagic "$bb_f"); bb_u=$(fuid "$bb_f")
        if [ "$bb_u" = 0 ]; then [ "$bb_m" = dey ] && echo "root $bb_n" || echo "rootbad $bb_n"
        elif [ "$bb_m" != dey ]; then echo "header $bb_n"; fi
    done
}
# All boot entries present in /data/dalvik-cache? One ls. (A VM finding one present creates nothing:
# an entry being written is locked, and it waits.)
bcp_present() {
    [ -f $RD/nd-nobcpguard ] && return 0
    [ -n "${BCPN:-}" ] || BCPN=$(bcp_names); [ -n "$BCPN" ] || return 0
    bp_w=0; for bp_n in $BCPN; do bp_w=$((bp_w+1)); done
    [ "$(cd /data/dalvik-cache 2>/dev/null && ls $BCPN 2>/dev/null | grep -c .)" = "$bp_w" ]
}
# Wait (bounded, $BCPWAIT s) until the zygote has finished every boot entry in /data/dalvik-cache. A
# root-owned unfinished one can never be finished by the zygote: removed at once, it makes a new one.
bcp_wait() {
    [ -f $RD/nd-nobcpguard ] && return 0
    [ -n "${BCPN:-}" ] || BCPN=$(bcp_names); [ -n "$BCPN" ] || return 0
    bw_i=0; bw_s=
    while :; do
        need_data || return 1
        bw_b=$(bcp_bad /data/dalvik-cache | grep -v "^root ")
        if [ -z "$bw_b" ]; then
            [ -n "$bw_s" ] && { hist arm "boot-classpath cache finished by the zygote after ${bw_i} s"; ph "bcp_wait: ready after ${bw_i} s"; }
            return 0
        fi
        for bw_n in $(echo "$bw_b" | sed -n 's/^rootbad //p'); do
            hist arm "boot-classpath cache entry $bw_n root-owned and unfinished -- removed (the zygote cannot rebuild it)"
            rm -f /data/dalvik-cache/$bw_n
        done
        [ -z "$bw_s" ] && { bw_s=1; hist arm "waiting for the zygote's boot-classpath cache ($(echo $bw_b | sed 's/ \([^ ]*\)@classes.dex/=\1/g'))"; }
        [ $bw_i -ge ${BCPWAIT:-300} ] && { hist arm "boot-classpath cache not finished after ${bw_i} s ($(echo $bw_b)) -- nothing run against it"; return 1; }
        sleep 3; bw_i=$((bw_i+3))
    done
}
# STALE boot entries (v3; MEASURED .117, r320-rc3, 2026-11-30): finished, zygote-owned entries can still be
# built for OTHER jars at the same paths -- the stock core rebuilds all 11 for the stock jars every time it
# runs (each boot before arm, every disarm). The window core's zygote would rebuild them for the image's jars
# in place (it owns them), but bcp_wait saw "present and finished" at once and appdex's root dexopts found
# them stale: "dexopt: 0 built, 10 reused, 74 failed", stock restored. Whether an entry fits the served jar
# is in its dependency header, which this shell cannot read. So the window path starts from none: right
# before the window core starts (no core running) its 11 boot entries are removed through $APD, the window
# core's zygote builds all 11 for the image's jars (~30 s; it did exactly that after every prep), and
# bcp_wait waits for them as it does after prep. The window-skip path is untouched: no root VM runs there,
# and the patched zygote rebuilds stale entries it owns by itself. Kill switch: $RD/nd-nobcpdrop.
bcp_drop_window() {
    [ -f $RD/nd-nobcpdrop ] && return 0
    [ -d $APD/dalvik-cache ] || return 0
    [ "$(cnt)" = 0 ] || core_stop || { hist arm "window core: a core is still running -- boot entries left as they are"; return 0; }
    [ -n "${BCPN:-}" ] || BCPN=$(bcp_names); [ -n "$BCPN" ] || return 0
    bd_n=0; for bd_e in $BCPN; do [ -e $APD/dalvik-cache/$bd_e ] && rm -f $APD/dalvik-cache/$bd_e && bd_n=$((bd_n+1)); done
    [ $bd_n = 0 ] || hist arm "window core: removed $bd_n boot-classpath cache entries (built for whichever jars ran last) -- its zygote builds them for the image's jars before any dexopt of ours"
    return 0
}
# bcp_heal <cache dir>: with no core running, remove boot entries no zygote can use or rebuild. An
# unfinished zygote-owned one is removed only when no dexopt runs at all (none can be writing it then).
bcp_heal() {
    [ -f $RD/nd-nobcpheal ] && return 0
    [ -d "$1" ] || return 0
    [ -n "${BCPN:-}" ] || BCPN=$(bcp_names); [ -n "$BCPN" ] || return 0
    bh_d=; pidin -F "%A" 2>/dev/null | grep -q "[d]exopt" && bh_d=1
    bcp_bad "$1" | while read bh_r bh_n; do
        case "$bh_r" in
        root|rootbad) ;;
        header) [ -z "$bh_d" ] || continue ;;
        *) continue ;;
        esac
        rm -f "$1/$bh_n" && hist core "core start: boot-classpath cache entry $bh_n ($bh_r) removed -- the zygote rebuilds it"
    done
    return 0
}

# CHROMIUM WEBVIEW -- part of bb10-newdroid since wv-fold (2026-12-06, user decision: ONE package, Chromium for every
# app). The package carries the prepared Chromium 106 WebView under $WV (= $PKG/webview):
#   SUMS, VERSION                     "cksum size path" of every file below / the Chromium version (106.0.5249.225-rN)
#   nd-cwebview/wvres.apk             the processed com.android.webview APK (wv-prep, release key)
#   nd-cwebview/version               its versionCode (NdCWebView compares it with the installed package)
#   nd-cwebview/twin/*.so             the libraries as PRE-BUILT shared twins, host-built by make-pkg.sh with inject.c's
#                                     own relro_strip_copy (byte-identical to phone-written twins, MEASURED 3/3 r326)
#   nd-cwebview/twin-format           their TWIN_FORMAT, which this payload's libdexinj must serve (wv_injfmt)
# Prep COPIES them INTO the image -- nothing is exec'd (boot prep runs while PathTrust refuses exec of copied binaries)
# and nothing goes into the Player quota:
#   /system/app/webview.apk           the system app PackageManager registers (com.android.webview)
#   /system/nd-cwebview/wvres.apk     the same file (hard link): the 0x7e resources NdCWebView adds to each app
#   /system/nd-cwebview/version       versionCode; chrome-version: the Chromium version for the UA short-cut
#   /system/nd-cwebview/lib/*.so      each a hard link to its twin in lib/.nrelro/ (+ .nd-shared-twin, .twin-format-N):
#                                     libdexinj serves that twin read-only to every process
#   /system/etc/nd-cwebview-exclude.txt      the built-in exclusions ($WVXB)
# (feature android.software.webview: nd-gaps1 declares it unconditionally from the payload's permissions/, since the
# 4.3 WebView is a WebView too)
# Which apps use it (framework NdCWebView, read once per app process): every app with uid >= 10000, except the
# built-in exclusions and the user's ($WVEXCL, `newdroid webview exclude`); the user's include list ($WVLIST, the
# old r321-r327 opt-in list, `newdroid webview include`) wins over both. Kill switch $WVOFF (`newdroid webview off`).
# WebViewClassic (the 4.3 WebView) is the automatic fallback: Chromium failing to load, the kill switch, or no
# WebView in the image. Anything wrong here leaves the WebView out of the image and says why ($W/webview.state,
# `newdroid webview status`); it never fails prep or arm. $RD/nd-nowebview leaves it out on purpose (low space).
# The old separate package (bb10-webview r0-r1, /var/lib/bb10-webview) is never read: a not-yet-upgraded copy must
# not feed an image. Its transitional r9 has no files.
WV=$PKG/webview
OLDWV=/accounts/1000/shared/misc/apk/var/lib/bb10-webview
# (through the Player's data dir, which is /data for Android processes: reachable with the core up or down)
WVTMP=/accounts/1000/appdata/$PLAYER/data/apdata/local/tmp
WVLIST=$WVTMP/nd-cwebview.list; WVEXCL=$WVTMP/nd-cwebview.exclude; WVOFF=$WVTMP/nd-cwebview-off
WVHW=$WVTMP/nd-cwebview-hw   # GPU drawing (batch456: honoured only where plat_support's GraphicBuffer handoff is ready)
WVSW=$WVTMP/nd-cwebview-sw   # the user switched GPU drawing off (wv-gpudefault): wins over the default, see wv_hwdefault
# Built-in exclusions (extend from the soak): the 4.3 Browser drives WebViewClassic's hidden API; com.android.webview
# is the WebView itself; com.qnx.*/com.rim.* are BB10's own bridge packages. A trailing '*' matches a prefix
# (NdCWebView does the same, and has com.android.browser + com.android.webview built in).
# b536: Chromium-based browsers ship their OWN Chromium (assets/resources.pak, icudtl.dat, locale paks). With the WebView's
# wvres.apk added to their AssetManager, openNonAssetFd("assets/resources.pak") answered from the WebView's copy (MEASURED,
# Chrome 101 on .117: webview.apk mapped at the offsets of its icudtl.dat 0x8534 and resources.pak 0x878318, Chrome's own
# never mapped), resource 27610 (the baked-in popular sites JSON) was missing, JSONReader gave nullopt and
# PopularSitesImpl::RegisterProfilePrefs aborted ("Bad optional access"). They do not use the system WebView anyway.
WVXB="com.android.browser com.android.webview com.qnx.* com.rim.* com.android.chrome com.chrome.* org.chromium.chrome* com.brave.browser* com.kiwibrowser.browser com.vivaldi.browser* com.microsoft.emmx*"
wvsig() {
    if [ -f $RD/nd-nowebview ]; then echo wv:off
    elif [ -f $WV/SUMS ]; then echo "wv:$(ck $WV/SUMS | sed 's/ /./')"
    else echo wv:none; fi
}
# wv_plan: may the WebView go into this image? Sets WVMB (extra image MB, 0 = no), WVWHY (why not) and WVTF (the twin
# format). Reads $S (the unpacked payload).
WVMB=0; WVWHY=; WVTF=
# wv_injfmt <libdexinj.so> <format>: does that injector serve shared twins of this format? Static: this device's
# sed reads a binary file (MEASURED .117: finds both strings in r325's libdexinj, and no '/.twin-format-47');
# its grep does not (MEASURED .104 and .117: finds neither). [^0-9]: the string ends in a NUL in the file, so
# format 4 cannot match 46.
wv_injfmt() {
    [ -n "$(sed -n '\,/\.nd-shared-twin,{=;q;}' "$1" 2>/dev/null)" ] && [ -n "$(sed -n "\\,/\\.twin-format-$2[^0-9],{=;q;}" "$1" 2>/dev/null)" ]
}
wv_plan() {
    WVMB=0; WVWHY=; WVTF=
    [ -f $RD/nd-nowebview ] && { WVWHY="switched off ($RD/nd-nowebview)"; return 1; }
    [ -f $WV/SUMS ] || { WVWHY="this bb10-newdroid build carries no WebView ($WV)"; return 1; }
    [ -f $S/lib/libdexinj.so ] || { WVWHY="the payload has no libdexinj.so"; return 1; }
    # every file the image takes, as the package's SUMS lists it ("cksum size path")
    wp_kb=0; wp_bad=
    while read wp_ck wp_sz wp_p; do
        case "$wp_p" in nd-cwebview/*) ;; *) continue ;; esac
        [ "$(ck "$WV/$wp_p")" = "$wp_ck $wp_sz" ] || { wp_bad=$wp_p; break; }
        wp_kb=$((wp_kb + wp_sz / 1024 + 4))
    done < $WV/SUMS
    [ -z "$wp_bad" ] || { WVWHY="package file webview/$wp_bad does not match its SUMS (reinstall bb10-newdroid: apk fix -r bb10-newdroid)"; return 1; }
    for wp_f in nd-cwebview/wvres.apk nd-cwebview/version nd-cwebview/twin-format nd-cwebview/twin/libwebviewchromium.so; do
        grep -q " $wp_f\$" $WV/SUMS || { WVWHY="the package lists no webview/$wp_f"; return 1; }
    done
    # room: the image grows by the files (each stored once: hard links) + 16 MB of slack
    WVMB=$(( (wp_kb + 1023) / 1024 + 16 ))
    wp_fr=$(df -k $RD 2>/dev/null | sed -n '$p' | { read d t u f r; echo $f; })
    [ -f "$IMG" ] && wp_fr=$(( ${wp_fr:-0} + $(ls -ln "$IMG" | { read a b c d sz r; echo $(( ${sz:-0} / 1024 )); }) ))
    [ "${wp_fr:-0}" -gt $(( (IMG_MB + WVMB + 150) * 1024 )) ] || { WVWHY="low space: needs $((IMG_MB + WVMB + 150)) MB free in $RD (have $((${wp_fr:-0} / 1024)) MB)"; WVMB=0; return 1; }
    WVTF=$(sed -n 1p $WV/nd-cwebview/twin-format)
    case "$WVTF" in ''|*[!0-9]*) WVWHY="the package's twin format '$WVTF' is not a number (reinstall bb10-newdroid)"; WVMB=0; return 1 ;; esac
    # one release's host tool wrote the twins for this release's injector, so this only catches a mixed install
    wv_injfmt $S/lib/libdexinj.so $WVTF || { WVWHY="this runtime's injector does not serve shared twins of format $WVTF (reinstall bb10-newdroid)"; WVMB=0; return 1; }
    return 0
}
# wv_build: into the mounted new image ($MNT). Returns 1 with WVWHY set; the caller removes what it wrote.
wv_build() {
    D=$MNT/nd-cwebview
    mkdir -p $D/lib/.nrelro $MNT/etc || { WVWHY="mkdir failed"; return 1; }
    cat $WV/nd-cwebview/wvres.apk > $MNT/app/webview.apk || { WVWHY="no room for webview.apk"; return 1; }
    ln $MNT/app/webview.apk $D/wvres.apk 2>/dev/null || cat $MNT/app/webview.apk > $D/wvres.apk || { WVWHY="no room for wvres.apk"; return 1; }
    cat $WV/nd-cwebview/version > $D/version || { WVWHY="could not write version"; return 1; }
    sed -n '1s/-r[0-9]*$//p' $WV/VERSION > $D/chrome-version 2>/dev/null || { WVWHY="could not write chrome-version"; return 1; }
    wb_n=0
    for wb_l in $WV/nd-cwebview/twin/*.so; do   # copy only (nothing exec'd -- works during boot prep)
        [ -f "$wb_l" ] || continue
        wb_b=${wb_l##*/}
        cat "$wb_l" > $D/lib/.nrelro/$wb_b || { WVWHY="no room for the twin of $wb_b"; return 1; }
        [ "$(ls -ln $D/lib/.nrelro/$wb_b | { read a b c d sz r; echo $sz; })" = "$(ls -ln $wb_l | { read a b c d sz r; echo $sz; })" ] \
            || { WVWHY="the twin of $wb_b has the wrong size"; return 1; }
        if ! ln $D/lib/.nrelro/$wb_b $D/lib/$wb_b 2>/dev/null; then
            cat $D/lib/.nrelro/$wb_b > $D/lib/$wb_b && touch -r $D/lib/$wb_b $D/lib/.nrelro/$wb_b || { WVWHY="no room for $wb_b"; return 1; }
        fi
        wb_n=$((wb_n + 1))
    done
    [ -f $D/lib/.nrelro/libwebviewchromium.so ] || { WVWHY="no libwebviewchromium.so twin"; return 1; }
    : > $D/lib/.nrelro/.nd-shared-twin && : > $D/lib/.nrelro/.twin-format-$WVTF || { WVWHY="could not write the twin markers"; return 1; }
    [ "$(ck $D/wvres.apk)" = "$(sed -n 's, nd-cwebview/wvres.apk$,,p' $WV/SUMS | { read a b; echo "$a $b"; })" ] || { WVWHY="wvres.apk did not verify in the image"; return 1; }
    { echo "# Apps that keep the built-in WebView (WebViewClassic) although Chromium is on for every app. newdroid writes"
      echo "# this file into each image; your own exclusions: newdroid webview exclude <app>. '*' = prefix."
      for wb_x in $WVXB; do echo "$wb_x"; done; } > $MNT/etc/nd-cwebview-exclude.txt || { WVWHY="could not write etc/nd-cwebview-exclude.txt"; return 1; }
    chmod 755 $D $D/lib $D/lib/.nrelro
    chmod 644 $D/wvres.apk $D/version $D/chrome-version $D/lib/.nrelro/.nd-* $D/lib/.nrelro/.twin-format-* $MNT/etc/nd-cwebview-exclude.txt
    chmod 755 $D/lib/*.so $D/lib/.nrelro/*.so
    WVLIBS=$wb_n
    return 0
}
# wv_prep: called by prep with the new image mounted. Never fails. A WebView left out (low space, a failed write)
# stays out until the next image build: a newdroid update, or an explicit `newdroid install` (which rebuilds when
# the WebView was left out, see install). r321-r327's nd-twin / retry / post-ready live-install route is gone: the
# twins come pre-built from the same release, so nothing can only work "later in the boot".
wv_prep() {
    rm -f $W/webview.nodex $W/webview.live $W/webview.retry
    if [ "$WVMB" -gt 0 ] && wv_build; then
        echo "in image: Chromium $(sed -n 1p $WV/VERSION 2>/dev/null) (versionCode $(sed -n 1p $MNT/nd-cwebview/version), $WVLIBS libs, twin format $WVTF)" > $W/webview.state
        say "webview: Chromium $(sed -n 1p $WV/VERSION 2>/dev/null) in the image, for every app"
    else
        rm -rf $MNT/nd-cwebview; rm -f $MNT/app/webview.apk $MNT/etc/nd-cwebview-exclude.txt
        echo "left out: $WVWHY" > $W/webview.state; say "webview: left out -- $WVWHY (apps use the built-in WebView)"; hist prep "Chromium WebView left out of the image: $WVWHY"
    fi
}
# Is this image's WebView the one prep built (and not some stock file)?
wv_in_image() { [ -f $SYS/nd-cwebview/lib/.nrelro/.nd-shared-twin ] && [ -f $SYS/app/webview.apk ]; }

# newdroid webview status|off|on|exclude <pkg>...|include <pkg>...|hw on|off|status  (as root; see the CLI)
# + list|enable|disable for Rubus 1.0.92/1.0.93's Web engine page (enable = include, disable = exclude).
wv_names() {   # wv_names <file>: its package names, one per line (commas, blanks, newlines; '#' comments)
    [ -f "$1" ] || return 0
    while read wn_l; do wn_l=${wn_l%%#*}; for wn_p in $(echo "$wn_l" | sed 's/,/ /g'); do echo "$wn_p"; done; done < "$1" | sort -u
}
wv_builtin() {  # the built-in exclusions this image uses (its file; $WVXB without one)
    if [ -f $SYS/etc/nd-cwebview-exclude.txt ]; then wv_names $SYS/etc/nd-cwebview-exclude.txt
    else for wx_p in $WVXB; do echo "$wx_p"; done; fi
}
wv_inset() {    # wv_inset <pkg> <names...>: exact or '*'-prefix match (as NdCWebView.match)
    wi_p=$1; shift
    for wi_e in "$@"; do case "$wi_e" in *\*) case "$wi_p" in "${wi_e%\*}"*) return 0 ;; esac ;; "$wi_p") return 0 ;; esac; done
    return 1
}
wv_uses() {     # wv_uses <pkg>: does this app get Chromium (the framework's rule, NdCWebView.enabled)?
    [ -f $WVOFF ] && return 1
    wv_inset "$1" $(wv_names $WVLIST) && return 0
    wv_inset "$1" $(wv_names $WVEXCL) $(wv_builtin) && return 1
    return 0
}
wv_write() {   # wv_write <file> <header>; stdin: package names -> the file, atomically, world-readable
    [ -d $WVTMP ] || die "the Android data dir is not there ($WVTMP)"
    { echo "# $2 Read when an app's process starts."
      sort -u | sed '/^$/d'; } > $1.n && chmod 644 $1.n && mv -f $1.n $1 || die "could not write $1"
}
wv_without() { # wv_without <file> <pkgs...>: the file's names minus those
    ww_f=$1; shift
    for ww_p in $(wv_names $ww_f); do
        ww_d=; for ww_q in "$@"; do [ "$ww_p" = "$ww_q" ] && ww_d=1; done
        [ -n "$ww_d" ] || echo "$ww_p"
    done
}
wv_pkgok() { case "$1" in ''|*[!A-Za-z0-9._]*|.*) die "not a package name: '$1'";; esac; }
# GPU drawing is the DEFAULT (user decision 2026-12-03, wv-gpudefault). The framework (NdCWebView) and plat_support
# draw with the GPU only where $WVHW exists, so every arm (data_prep) and every install creates it -- unless the user
# switched GPU drawing off: `newdroid webview hw off` writes $WVSW and removes $WVHW, and $WVSW then wins here too.
# An existing $WVHW (the r322-r326 opt-in) is kept. Never fails the caller.
wv_hwdefault() {
    [ -d $WVTMP ] || return 0
    if [ -f $WVSW ]; then rm -f $WVHW 2>/dev/null
    elif [ ! -f $WVHW ]; then { : > $WVHW && chmod 644 $WVHW; } 2>/dev/null; fi
    return 0
}
wv_obsolete() { # the old separate package's files still on disk (r1 not upgraded to the empty r9)
    [ -f $OLDWV/SUMS ] && echo "bb10-webview $(sed -n 1p $OLDWV/VERSION 2>/dev/null) is still installed and no longer used (the WebView is part of bb10-newdroid now): upgrade it (Rubus: Upgrade All) or remove it (apk del bb10-webview) to free about 85 MB"
}
wv_cli() {
    wc_c=${1:-status}; [ $# -gt 0 ] && shift
    case "$wc_c" in
    status)
        if [ -f $WV/SUMS ]; then echo "webview   : Chromium $(sed -n 1p $WV/VERSION 2>/dev/null), part of bb10-newdroid"; else echo "webview   : not in this bb10-newdroid build"; fi
        echo "image     : $(cat $W/webview.state 2>/dev/null || echo 'no WebView in the image')"
        if mounted; then
            if wv_in_image; then echo "running   : yes (/system/nd-cwebview, versionCode $(sed -n 1p $SYS/nd-cwebview/version))"
            else echo "running   : no (this boot's image has no WebView: every app uses the built-in one)"; fi
            wc_s=$(sed 's/.* //' $W/payload.cksum 2>/dev/null)
            [ "$(wvsig)" != "${wc_s%+wvretry}" ] && echo "            the WebView changed since the image was built: the next restart rebuilds it"
            grep -q '^left out:' $W/webview.state 2>/dev/null && [ ! -f $RD/nd-nowebview ] && echo "            free the space or fix the reason, then: newdroid install"
        else echo "running   : no (Android 6 is not armed)"; fi
        wc_x=; for wc_p in $(wv_names $WVEXCL); do wc_x="$wc_x $wc_p"; done
        wc_b=; for wc_p in $(wv_builtin); do wc_b="$wc_b $wc_p"; done
        wc_i=; for wc_p in $(wv_names $WVLIST); do wc_i="$wc_i $wc_p"; done
        [ -f $WVOFF ] && echo "switch    : OFF (every app uses the built-in WebView; 'newdroid webview on')" \
            || echo "switch    : on: every app$([ -n "$wc_x" ] && echo ", except$wc_x") ('newdroid webview exclude <app>')"
        if [ -f $WVHW ]; then echo "drawing   : GPU (the default; an app whose GPU path is not ready falls back to software; 'newdroid webview hw off')"
        elif [ -f $WVSW ]; then echo "drawing   : software (GPU drawing switched off; 'newdroid webview hw on' for GPU drawing)"
        else echo "drawing   : software (GPU drawing, the default, starts with Android 6's next start; or 'newdroid webview hw on')"; fi
        echo "excluded  : $(echo "$wc_x" | wc -w | { read n; echo $n; }) by you${wc_x:+:$wc_x}; built in:$wc_b"
        [ -n "$wc_i" ] && echo "always    :$wc_i (included over any exclusion)"
        [ -f $WVTMP/nd-cwebview/wvres.apk ] && echo "note      : a test copy in /data/local/tmp/nd-cwebview is used instead of the image's"
        wc_o=$(wv_obsolete); [ -n "$wc_o" ] && echo "obsolete  : $wc_o"
        echo "A change applies when the app's process next starts (close the app first)." ;;
    list)
        # every installed Android app (and named ones that are not installed): <package> TAB on|off
        L=$APD/system/packages.list
        { [ -f $L ] && sed -n 's/^\([^ ]*\) .*/\1/p' $L; wv_names $WVLIST; wv_names $WVEXCL; } | sort -u | while read wl_p; do
            [ -n "$wl_p" ] || continue
            if wv_uses "$wl_p"; then wl_s=on; else wl_s=off; fi
            [ -f $L ] && ! grep -q "^$wl_p " $L && wl_s="$wl_s	not-installed"
            echo "$wl_p	$wl_s"
        done ;;
    exclude|include|enable|disable)
        [ $# -gt 0 ] || die "usage: newdroid webview $wc_c <package>..."
        for wc_p in "$@"; do wv_pkgok "$wc_p"; done
        case $wc_c in enable) wc_c=include ;; disable) wc_c=exclude ;; esac
        if [ $wc_c = include ]; then
            wv_without $WVEXCL "$@" | wv_write $WVEXCL "Apps that keep the built-in WebView (newdroid webview exclude/include)."
            # only where a built-in exclusion would otherwise win: the include list overrides it
            wc_k=; for wc_p in "$@"; do wv_inset "$wc_p" $(wv_builtin) && wc_k="$wc_k $wc_p"; done
            { wv_names $WVLIST; for wc_p in $wc_k; do echo "$wc_p"; done; } | wv_write $WVLIST "Apps that always use the Chromium WebView, over any exclusion (newdroid webview include)."
        else
            wv_without $WVLIST "$@" | wv_write $WVLIST "Apps that always use the Chromium WebView, over any exclusion (newdroid webview include)."
            { wv_names $WVEXCL; for wc_p in "$@"; do echo "$wc_p"; done; } | wv_write $WVEXCL "Apps that keep the built-in WebView (newdroid webview exclude/include)."
        fi
        for wc_p in "$@"; do say "$wc_p: $([ $wc_c = include ] && echo 'Chromium WebView' || echo 'built-in WebView (excluded from Chromium)')"; done
        [ $wc_c = include ] && [ -f $WVOFF ] && say "(the Chromium WebView is switched off for every app: newdroid webview on)"
        [ $wc_c = include ] && mounted && ! wv_in_image && [ ! -f $WVTMP/nd-cwebview/wvres.apk ] && say "(no WebView in the running image -- every app keeps the built-in one until it is)"
        say "applies the next time each app starts (close it first)"; hist webview "$wc_c $*" ;;
    off) : > $WVOFF && chmod 644 $WVOFF; say "Chromium WebView off for every app (from each app's next start)"; hist webview off ;;
    on)  rm -f $WVOFF; say "Chromium WebView on for every app except the excluded ones (from each app's next start)"; hist webview on ;;
    hw)  # GPU drawing: the flag file the framework reads at each app process start. GPU is the default
         # (wv_hwdefault); `hw off` records the user's choice in $WVSW so no arm/install turns it back on.
        case "${1:-status}" in
        on)  [ -d $WVTMP ] || die "the Android data dir is not there ($WVTMP)"
             rm -f $WVSW; : > $WVHW && chmod 644 $WVHW || die "could not write $WVHW"
             say "Chromium WebView GPU drawing on, the default (from each app's next start; an app whose GPU path is not ready keeps software drawing)"; hist webview "hw on" ;;
        off) [ -d $WVTMP ] || die "the Android data dir is not there ($WVTMP)"
             : > $WVSW && chmod 644 $WVSW || die "could not write $WVSW"
             rm -f $WVHW; say "Chromium WebView GPU drawing off: software drawing (from each app's next start; 'newdroid webview hw on' goes back to GPU)"; hist webview "hw off" ;;
        status) [ -f $WVHW ] && echo "GPU drawing: on" || echo "GPU drawing: off (software)" ;;
        *) die "usage: newdroid webview hw on|off|status" ;;
        esac ;;
    *) die "usage: newdroid webview status|off|on|exclude <pkg>...|include <pkg>...|hw on|off|status" ;;
    esac
}

preflight() {
    want=$(sed -n '1s/[[:space:]]*$//p' $PKG/OSVERSION 2>/dev/null)
    have=$(sed -n 's/^scmbundle::\(.*\)$/\1/p' /pps/services/deviceproperties 2>/dev/null | sed -n '1s/[[:space:]]*$//p')
    [ -n "$want" ] && [ "$want" = "$have" ] || die "this package is for BlackBerry 10 $want; this device runs ${have:-unknown}. Nothing was changed."
    if ! mounted; then
        [ "$(ck $SYS/bin/app_process)" = "$STOCK_AP" ] \
            || die "the Android Player's app_process is not the stock file ($(ck $SYS/bin/app_process)). Nothing was changed."
    fi
    # QNX df -k prints NO header line: take the last line, whatever precedes it.
    free=$(df -k $RD 2>/dev/null | sed -n '$p' | { read d t u f r; echo $f; })
    # An upgrade REPLACES the previous image (prep removes it before creating the new one), so its
    # space counts as available. Without this a phone that ran the last version fine refused the
    # next one for being 2 MB short of room for a second image (Q5, 2026-11-16).
    # (its real size: an image with the Chromium WebView is larger than IMG_MB)
    if [ -f "$IMG" ]; then ik=$(ls -ln "$IMG" | { read a b c d sz r; echo $(( ${sz:-0} / 1024 )); }); [ "$ik" -gt $((IMG_MB * 1024)) ] || ik=$((IMG_MB * 1024)); free=$(( ${free:-0} + ik )); fi
    [ "${free:-0}" -gt $(( (IMG_MB + 150) * 1024 )) ] || die "needs $((IMG_MB+150)) MB free in $RD (have $((${free:-0}/1024)) MB). Nothing was changed."
    [ -f $PKG/payload.zip ] || die "package payload missing ($PKG/payload.zip)"
}

# font_family <name> <file>...: one system_fonts.xml <family> (batch481 fonts, called from prep)
font_family() {
    echo '    <family>'; echo '        <nameset>'; echo "            <name>$1</name>"; echo '        </nameset>'
    echo '        <fileset>'; shift
    for f in "$@"; do echo "            <file>$f.ttf</file>"; done
    echo '        </fileset>'; echo '    </family>'; echo ''
}

prep() {
    preflight
    mounted && die "the runtime is armed; disarm before rebuilding"
    say "unpacking the runtime payload"
    # The image is mounted at $MNT, and on QNX a mount over a NON-EMPTY directory is a union:
    # anything already on the disk underneath -- left by a run whose mount failed -- takes the
    # writes meant for the image whenever the path exists only down there. MEASURED, Classic
    # 2026-10-19: ndov/mnt held an etc/security/ from Oct 14, so every rebuild since wrote the
    # trust store into that directory instead of the image, the runtime fell through to the
    # Player's unparsable store, and every HTTPS validation failed. Start from an empty one.
    if mount | grep -q " on $MNT "; then umount "$MNT" || die "a previous image is still mounted at $MNT"; fi
    rm -rf "$ST" "$MNT"; mkdir -p "$ST" "$MNT"
    ( cd "$ST" && unzip -o -q "$PKG/payload.zip" ) || die "could not unpack the payload"
    [ -f "$S/insertdex.py" ] && [ -d "$S/framework" ] && [ -d "$S/app" ] || die "payload incomplete"
    /proc/boot/pathtrust "!$S/insertdex.py" >/dev/null 2>&1
    PY=/usr/bin/python3.2
    "$PY" "$S/insertdex.py" >/dev/null 2>&1; [ $? = 2 ] || die "python cannot run insertdex.py"
    wv_plan || WVMB=0
    say "building the $((IMG_MB + WVMB)) MB overlay image"
    loop_down ndovp; rm -f "$IMG" $W/samemtime
    # The image's signature goes with the image: a build that stops halfway (a restart during it,
    # a full disk) on the SAME payload used to leave "image file there + signature current", and the
    # next boot armed whatever had been written so far. Kill switch: $RD/nd-keepcksum.
    _prev_sig=$(sed -n 1p "$W/payload.cksum" 2>/dev/null)
    [ -f $RD/nd-keepcksum ] || rm -f $W/payload.cksum
    dd if=/dev/zero of="$IMG" bs=1048576 count=$((IMG_MB + WVMB)) >/dev/null 2>&1 || die "could not create the image file"
    loop_up ndovp
    mkqnx6fs -q -b 4096 /dev/ndovp0 >/dev/null 2>&1 || { loop_down ndovp; die "mkqnx6fs failed"; }
    mount -t qnx6 /dev/ndovp0 "$MNT" || { loop_down ndovp; die "could not mount the new image"; }
    mkdir -p $MNT/framework $MNT/app $MNT/bin $MNT/lib $MNT/native/lib
    # Stock .odex files cannot be removed through a union, so each one is SHADOWED by an
    # empty file: Dalvik rejects the unreadable header and uses the jar's own classes.dex.
    nf=0; for j in $S/framework/*.jar; do
        b=$(basename $j); s=${b%.jar}
        cat "$j" > $MNT/framework/$b
        [ -f $SYS/framework/$s.odex ] && : > $MNT/framework/$s.odex
        nf=$((nf+1))
    done
    for a in $S/framework/*.apk; do [ -f "$a" ] && cat "$a" > $MNT/framework/$(basename $a); done
    na=0; fa=0; for d in $S/app/*.dex; do
        a=$(basename $d .dex); [ -f $SYS/app/$a.apk ] || continue
        cat $SYS/app/$a.apk > $MNT/app/$a.apk
        if "$PY" "$S/insertdex.py" $MNT/app/$a.apk "$d" >/dev/null 2>&1; then
            [ -f $SYS/app/$a.odex ] && : > $MNT/app/$a.odex
            na=$((na+1))
        else fa=$((fa+1)); say "insertdex FAILED: $a"; fi
    done
    for a in $S/sysapp/*.apk; do [ -f "$a" ] && cat "$a" > $MNT/app/$(basename $a); done   # NdDocuments, NdInstaller
    cat $SYS/bin/app_process > $MNT/bin/app_process
    dd if=$S/bin/app_process.swap of=$MNT/bin/app_process bs=1 seek=$AP_OFF conv=notrunc >/dev/null 2>&1
    # Main-thread stack 512 KB -> 8 MB, Android's size. app_process's QNX stack note says 0 ("the
    # default", 512 KB), and every app forked from the zygote inherits that stack. MEASURED, Temple
    # Run 2 (Unity, Classic, 2026-10-19): SIGSEGV on the main thread with sp 271 KB BELOW the guard
    # page -- one large frame jumped over it. QNX commits stack pages lazily, so this reserves
    # address space, not memory.
    dd if=$S/bin/app_process.stack of=$MNT/bin/app_process bs=1 seek=$AP_STACK_OFF conv=notrunc >/dev/null 2>&1
    # /system/bin/appops (Android 6 mock-location grant, see files/appops). A new name: image only.
    [ -f $S/bin/appops ] && { cat $S/bin/appops > $MNT/bin/appops; chmod 755 $MNT/bin/appops; }
    # /system/bin/nd-screencap (QNX-native screen capture for UiAutomation.takeScreenshot, batch408). Image only.
    [ -f $S/bin/nd-screencap ] && { cat $S/bin/nd-screencap > $MNT/bin/nd-screencap; chmod 755 $MNT/bin/nd-screencap; }
    for l in $LIBS;  do [ -f $S/lib/$l ] && cat $S/lib/$l > $MNT/lib/$l; done
    # The patched helper names /system/lib/cx.so as a preload: never install it without the pair.
    if [ -f $S/bin/linker_helper.nd ] && [ -f $MNT/lib/cx.so ] && [ -f $MNT/lib/libndq.so ] && [ ! -f $RD/nd-stock-helper ] \
       && [ "$(ck $SYS/bin/linker_helper)" = "$STOCK_LKH" ] && [ "$(ck $S/bin/linker_helper.nd)" = "$PATCHED_LKH" ]; then
        cat $S/bin/linker_helper.nd > $MNT/bin/linker_helper; chmod 755 $MNT/bin/linker_helper
        say "linker_helper: patched for exec'd android programs (cx.so preload)"
    else
        rm -f $MNT/bin/linker_helper
        say "linker_helper: stock"
    fi
    if [ -f $S/bin/linker.nd ] && [ ! -f $RD/nd-stock-linker ] \
       && [ "$(ck $SYS/bin/linker)" = "$STOCK_LNK" ] && [ "$(ck $S/bin/linker.nd)" = "$PATCHED_LNK" ]; then
        cat $S/bin/linker.nd > $MNT/bin/linker; chmod 755 $MNT/bin/linker
        say "linker: patched for exec'd android programs (8 MB constructor stack)"
    else
        rm -f $MNT/bin/linker
        say "linker: stock"
    fi
    # The platform libc++ for apps, OUTSIDE the linker's search path: libdexinj twins it into the app's
    # cache when an app library needs "libc++.so" (relro_preload_platform_cxx). Read, never exec'd here.
    if [ -f $S/lib/nd/libc++.so ]; then mkdir -p $MNT/lib/nd; cat $S/lib/nd/libc++.so > $MNT/lib/nd/libc++.so; chmod 755 $MNT/lib/nd; chmod 644 $MNT/lib/nd/libc++.so; fi
    # r346: SoLoader (Instagram's libigbitmap_runtime_for_v23.so) walks a library's DT_NEEDED itself and gives up
    # with "couldn't find DSO to load: libc++.so" unless the name EXISTS in one of its directories -- the app's
    # own, then LD_LIBRARY_PATH or /vendor/lib:/system/lib. For a system directory it only checks that the file
    # exists ("implicitly provided") and leaves the load to System.load of the app library, where libdexinj's
    # DT_NEEDED route twins nd/libc++.so as before. So a symlink is enough: same file, no second copy in the image.
    # Only when the name is free (never over a real libc++.so) and only to this runtime's own copy.
    if [ -f $MNT/lib/nd/libc++.so ] && [ ! -e $MNT/lib/libc++.so ] && [ ! -L $MNT/lib/libc++.so ]; then ln -s nd/libc++.so $MNT/lib/libc++.so; fi
    if [ "$(ck $SYS/lib/libchromium_net.so)" = "$STOCK_NET" ]; then
        cat $SYS/lib/libchromium_net.so > $MNT/lib/libchromium_net.so
        for o in $NET_OFFS; do dd if=/dev/zero of=$MNT/lib/libchromium_net.so bs=1 seek=$o count=1 conv=notrunc >/dev/null 2>&1; done
        # Anything but the exact expected bytes falls back to the stock file (WebView on TLS 1.0).
        [ "$(ck $MNT/lib/libchromium_net.so)" = "$PATCHED_NET" ] || { rm -f $MNT/lib/libchromium_net.so; say "WebView TLS 1.2 patch did not verify -- WebView keeps TLS 1.0"; }
    else say "libchromium_net.so is not the stock file -- WebView keeps TLS 1.0"; fi
    if [ "$(ck $SYS/lib/libandroid_runtime.so)" = "$STOCK_ART" ] && [ -f $S/bin/binder-restore.byte ]; then
        cat $SYS/lib/libandroid_runtime.so > $MNT/lib/libandroid_runtime.so
        dd if=$S/bin/binder-restore.byte of=$MNT/lib/libandroid_runtime.so bs=1 seek=$ART_OFF conv=notrunc >/dev/null 2>&1
        [ "$(ck $MNT/lib/libandroid_runtime.so)" = "$PATCHED_ART" ] || { rm -f $MNT/lib/libandroid_runtime.so; say "Binder identity patch did not verify -- stock libandroid_runtime.so kept"; }
    else say "libandroid_runtime.so is not the stock file -- Binder identity patch skipped"; fi
    if [ "$(ck $SYS/lib/libbinder.so)" = "$STOCK_BND" ] && [ -f $S/bin/binder-stop.bytes ]; then
        cat $SYS/lib/libbinder.so > $MNT/lib/libbinder.so
        dd if=$S/bin/binder-stop.bytes of=$MNT/lib/libbinder.so bs=1 seek=$BND_OFF conv=notrunc >/dev/null 2>&1
        [ "$(ck $MNT/lib/libbinder.so)" = "$PATCHED_BND" ] || { rm -f $MNT/lib/libbinder.so; say "binder stopProcess patch did not verify -- stock libbinder.so kept"; }
    else say "libbinder.so is not the stock file -- binder stopProcess patch skipped"; fi
    if [ "$(ck $SYS/lib/libstagefright.so)" = "$STOCK_SF" ] && [ -f $S/bin/sf-flush.bytes ] && [ ! -f $RD/nd-stock-sf ]; then
        cat $SYS/lib/libstagefright.so > $MNT/lib/libstagefright.so
        dd if=$S/bin/sf-flush.bytes of=$MNT/lib/libstagefright.so bs=1 seek=$SF_OFF conv=notrunc >/dev/null 2>&1
        [ "$(ck $MNT/lib/libstagefright.so)" = "$PATCHED_SF" ] || { rm -f $MNT/lib/libstagefright.so; say "MediaCodec flush patch did not verify -- stock libstagefright.so kept"; }
    else say "libstagefright.so is not the stock file (or nd-stock-sf) -- MediaCodec flush patch skipped"; fi
    if [ "$(ck $SYS/lib/libdvm.so)" = "$STOCK_DVM" ] && [ -f $S/bin/dvm-ppfinal.bytes ] && [ ! -f $RD/nd-stock-dvm ]; then
        cat $SYS/lib/libdvm.so > $MNT/lib/libdvm.so
        dd if=$S/bin/dvm-ppfinal.bytes of=$MNT/lib/libdvm.so bs=1 seek=$DVM_OFF conv=notrunc >/dev/null 2>&1
        [ -f $S/bin/dvm-detach.bytes ] && dd if=$S/bin/dvm-detach.bytes of=$MNT/lib/libdvm.so bs=1 seek=$DVM_DETACH_OFF conv=notrunc >/dev/null 2>&1
        [ -f $S/bin/dvm-linearalloc.bytes ] && dd if=$S/bin/dvm-linearalloc.bytes of=$MNT/lib/libdvm.so bs=1 seek=$DVM_LINEARALLOC_OFF conv=notrunc >/dev/null 2>&1
        [ -f $S/bin/dvm-frag.bytes ] && dd if=$S/bin/dvm-frag.bytes of=$MNT/lib/libdvm.so bs=1 seek=$DVM_FRAG_OFF conv=notrunc >/dev/null 2>&1
        [ -f $S/bin/dvm-concstart.bytes ] && dd if=$S/bin/dvm-concstart.bytes of=$MNT/lib/libdvm.so bs=1 seek=$DVM_CONCSTART_OFF conv=notrunc >/dev/null 2>&1
        [ -f $S/bin/dvm-markstack.bytes ] && dd if=$S/bin/dvm-markstack.bytes of=$MNT/lib/libdvm.so bs=1 seek=$DVM_MARKSTACK_OFF conv=notrunc >/dev/null 2>&1
        if [ "$(ck $MNT/lib/libdvm.so)" = "$PATCHED_DVM" ]; then
            say "libdvm.so: ppfinal + auto-detach + LinearAlloc 32->96 MB + 32 MB frag buffer + 50% GC_CONCURRENT margin + markStack 1/16"
        else
            rm -f $MNT/lib/libdvm.so; say "Dalvik patches did not verify -- stock libdvm.so kept"
        fi
    else say "libdvm.so is not the stock file (or nd-stock-dvm) -- Dalvik package-private final patch skipped"; fi
    if [ "$(ck $SYS/lib/hw/camera.default.so)" = "$STOCK_CAM" ] && [ ! -f $RD/nd-stock-cam ]; then
        mkdir -p $MNT/lib/hw
        cat $SYS/lib/hw/camera.default.so > $MNT/lib/hw/camera.default.so
        print -n X | dd of=$MNT/lib/hw/camera.default.so bs=1 seek=$CAM_OFF count=1 conv=notrunc >/dev/null 2>&1
        if [ "$(ck $MNT/lib/hw/camera.default.so)" = "$PATCHED_CAM" ]; then
            say "camera.default.so: disabled legacy square-screen app quirk"
        else
            rm -f $MNT/lib/hw/camera.default.so; rmdir $MNT/lib/hw 2>/dev/null
            say "camera.default.so patch did not verify -- stock camera.default.so kept"
        fi
    else say "camera.default.so is not the stock file (or nd-stock-cam) -- skipped"; fi
    if [ "$(ck $SYS/lib/libandroidloader.so)" = "$STOCK_AL" ]; then
        cat > $W/patch-al.py <<'NDPATCHAL'
import struct, sys
b = bytearray(open(sys.argv[1], "rb").read())
assert len(b) == 38936
for off, old, new in [
    (0x68, 0x0000cf6c, 0x0002112c),
    (0x978c, 0x0000cb20, 0x00020ce0),
    (0x60c, 0x00016e40, 0x0002b000),
    (0x6dc, 0x00016e40, 0x0002b000),
    (0x7ec, 0x00016e40, 0x0002b000),
    (0x89c, 0x00016e40, 0x0002b000),
]:
    assert struct.unpack_from("<I", b, off)[0] == old
    struct.pack_into("<I", b, off, new)
for off, old, new in [
    (0x1948, "802b", "ff2b"),
    (0x1994, "04f54472", "04f54942"),
    (0x1eba, "03f54473", "03f54943"),
    (0x1ebe, "03f51c42", "03f59c32"),
    (0x4b86, "0af5447a", "0af5494a"),
    (0x4b92, "0af51c43", "0af59c33"),
]:
    ob = bytearray.fromhex(old)
    nb = bytearray.fromhex(new)
    assert bytes(b[off:off + len(ob)]) == bytes(ob)
    b[off:off + len(nb)] = nb
open(sys.argv[2], "wb").write(b)
NDPATCHAL
        /proc/boot/pathtrust "!$W/patch-al.py" >/dev/null 2>&1
        "$PY" $W/patch-al.py $SYS/lib/libandroidloader.so $MNT/lib/libandroidloader.so >/dev/null 2>&1
        rm -f $W/patch-al.py
        if [ "$(ck $MNT/lib/libandroidloader.so)" = "$PATCHED_AL" ]; then
            say "libandroidloader.so: expanded sopool 128 -> 255"
        else
            rm -f $MNT/lib/libandroidloader.so
            say "libandroidloader.so patch did not verify -- stock libandroidloader.so kept"
        fi
    else say "libandroidloader.so is not the stock file -- sopool patch skipped"; fi
    if [ "$(ck $SYS/lib/libchost.so)" = "$STOCK_CHOST" ] && [ ! -f $RD/nd-stock-chost ]; then
        cat > $W/patch-chost.py <<'NDPATCHCHOST'
import struct, sys
b = bytearray(open(sys.argv[1], "rb").read())
assert len(b) == 86152
for off, old, new in [(0x44, 0x00013850, 0x00013980), (0x48, 0x00013850, 0x00013980)]:
    assert struct.unpack_from("<I", b, off)[0] == old
    struct.pack_into("<I", b, off, new)
assert all(x == 0 for x in b[0x13850:0x13980])
stub = bytearray.fromhex(
    "40f6000cc0f2080c11ea0c0f00f00f8070b501ea0c0521ea0c0100f008f80028"
    "04db0446294600f028f8204670bd0346a0f10100fdf739bd40f6000cc0f2080c"
    "11ea0c0f00f0148070b501ea0c0521ea0c011e4600f00cf8002808d130682946"
    "00f00bf87068294600f007f8002070bd052908bf0221fdf74cbd70b504460d46"
    "15f4002f04d0204602210122f3f714ea15f4006f0cd0204603210022f3f70cea"
    "002805db40f0800220460421f3f704ea70bd02212246f3f700ea0028a8bf0020"
    "f8f71cbb"
    "10b504460346012001210022f2f7bcec002802da2046f2f71eeb10bd"
    "41f207039a4210d14ff6ff7123460095f2f710ef00280546fef680a9206810b1"
    "f2f7fcee2060fef7dcb9fef743b9"
)
b[0x13850:0x13850 + len(stub)] = stub
for off, old, new in [
    (0x112f4, "0346a0f10100", "02f0acba00bf"),
    (0x1135c, "052908bf0221", "02f094ba00bf"),
    (0x0bcb2, "0221224647e1", "07f026be00bf"),
    (0x0c074, "f9f778ef", "07f04efc"),
    (0x0c0bc, "f9f754ef", "07f02afc"),
    (0x11bdc, "41f207039a4240d0", "01f0a8be00bf00bf"),
]:
    ob = bytearray.fromhex(old)
    nb = bytearray.fromhex(new)
    assert bytes(b[off:off + len(ob)]) == bytes(ob)
    b[off:off + len(nb)] = nb
open(sys.argv[2], "wb").write(b)
NDPATCHCHOST
        /proc/boot/pathtrust "!$W/patch-chost.py" >/dev/null 2>&1
        "$PY" $W/patch-chost.py $SYS/lib/libchost.so $MNT/lib/libchost.so >/dev/null 2>&1
        rm -f $W/patch-chost.py
        if [ "$(ck $MNT/lib/libchost.so)" = "$PATCHED_CHOST" ]; then
            say "libchost.so: SOCK_CLOEXEC/SOCK_NONBLOCK + F_SETFD 0-return + pipe-via-socketpair + SO_ERROR errno"
        else
            rm -f $MNT/lib/libchost.so
            say "libchost.so patch did not verify -- stock libchost.so kept"
        fi
    else say "libchost.so is not the stock file (or nd-stock-chost) -- socket flag patch skipped"; fi
    if [ -f $S/ssl/libcrypto.so ] && [ -f $S/ssl/libssl.so ] && [ ! -f $RD/nd-stock-ssl ] \
       && [ "$(ck $SYS/lib/libcrypto.so)" = "$STOCK_CRYPTO" ] && [ "$(ck $SYS/lib/libssl.so)" = "$STOCK_SSL" ]; then
        cat $S/ssl/libcrypto.so > $MNT/lib/libcrypto.so; cat $S/ssl/libssl.so > $MNT/lib/libssl.so
        if [ "$(ck $MNT/lib/libcrypto.so)" = "$NEW_CRYPTO" ] && [ "$(ck $MNT/lib/libssl.so)" = "$NEW_SSL" ]; then
            say "OpenSSL: 1.0.2u (stock 1.0.1e shadowed)"
        else rm -f $MNT/lib/libcrypto.so $MNT/lib/libssl.so; say "OpenSSL: the copy did not verify -- stock 1.0.1e kept"; fi
    elif [ -f $RD/nd-stock-ssl ]; then say "OpenSSL: stock 1.0.1e (opt-out $RD/nd-stock-ssl)"
    else say "OpenSSL: stock 1.0.1e (payload pair absent or the device's pair is not the stock 1.0.1e it was checked against)"; fi
    for l in $NLIBS; do [ -f $S/lib/$l ] && cat $S/lib/$l > $MNT/native/lib/$l; done
    if [ "$(ck $SYS/native/lib/libc.so)" = "$STOCK_LIBC" ] && [ -f $S/bin/libc-stacksize.bytes ] && [ ! -f $RD/nd-stock-libc ]; then
        cat $SYS/native/lib/libc.so > $MNT/native/lib/libc.so
        dd if=$S/bin/libc-stacksize.bytes of=$MNT/native/lib/libc.so bs=1 seek=$LIBC_STACK_OFF conv=notrunc >/dev/null 2>&1
        if [ "$(ck $MNT/native/lib/libc.so)" = "$PATCHED_LIBC" ]; then
            say "native/lib/libc.so: default pthread stack 1024 KB -> 384 KB"
        else
            rm -f $MNT/native/lib/libc.so
            say "native/lib/libc.so stack patch did not verify -- stock libc.so kept"
        fi
    else say "native/lib/libc.so is not the stock file (or nd-stock-libc) -- default pthread stack patch skipped"; fi
    # libzz.so's per-app switches (epoll opt-in etc.). New names, so they live in the image only.
    mkdir -p $MNT/etc && chmod 755 $MNT/etc
    for f in $S/etc/nd-*.txt; do [ -f "$f" ] && { cat "$f" > $MNT/etc/$(basename $f); chmod 644 $MNT/etc/$(basename $f); }; done
    # batch498: card icons of the bundled apps etc/nd-syscards.txt registers (syscards); the navigator reads them
    if [ -d $S/syscards ]; then mkdir -p $MNT/nd-syscards; chmod 755 $MNT/nd-syscards
        for f in $S/syscards/*.png; do [ -f "$f" ] && { cat "$f" > $MNT/nd-syscards/$(basename $f); chmod 644 $MNT/nd-syscards/$(basename $f); }; done; fi
    # media-pdf (gap 5): Android 6 soft decoders behind a composite vendor OMX plugin. lib/libstagefrighthw.so
    # (NdOMXPlugin) forwards BB10's own components to the stock plugin, shipped as libstagefrighthq.so (SONAME
    # bytes changed): never one without the other. etc/media_codecs.xml (stock + opus/vp9/hevc/mpeg2 decoders; the
    # stock OMX.google.vpx.encoder stays unlisted: bad frames on Surface input) shadows the 4.3 file. Opt-out: $RD/nd-stock-media.
    [ -f $S/etc/media_codecs.xml ] && { cat $S/etc/media_codecs.xml > $MNT/etc/media_codecs.xml; chmod 644 $MNT/etc/media_codecs.xml; }
    if [ ! -f $MNT/lib/libstagefrighthq.so ] || [ ! -f $MNT/lib/libstagefrighthw.so ] || [ -f $RD/nd-stock-media ]; then
        rm -f $MNT/lib/libstagefrighthw.so $MNT/lib/libstagefrighthq.so $MNT/etc/media_codecs.xml
        [ -f $RD/nd-stock-media ] && say "media: nd-stock-media set -- stock 4.3 codec list"
    fi
    # Android 6 data the 4.3 image lacks (nd-gaps1, IMGVER 20). Data files only, never exec'd: not in image_execs.
    # - etc/permissions/*.xml, NEW names (the union adds them to the stock directory): the
    #   org.apache.http.legacy shared library (its jar comes from the framework loop above) and the
    #   android.software.webview feature. PackageManager reads every XML in that directory.
    # - usr/share/zoneinfo/tzdata: IANA tzdata in the 4.3 format (ZoneInfoDB reads the per-zone raw offset
    #   that AOSP 6+ files leave 0, so it was built with the 4.3 ZoneCompactor layout), shadowing 2013e.
    # - usr/icu/icudt50l.dat: the stock ICU data with only its time zone resources replaced, so ICU's
    #   zone names/rules match tzdata. Only over the exact stock file it was built from.
    # Opt out of both tz files: touch $RD/nd-stock-tz, then rebuild.
    if [ -d $S/permissions ]; then
        mkdir -p $MNT/etc/permissions; chmod 755 $MNT/etc/permissions
        for f in $S/permissions/*.xml; do [ -f "$f" ] && { cat "$f" > $MNT/etc/permissions/$(basename $f); chmod 644 $MNT/etc/permissions/$(basename $f); }; done
    fi
    if [ -f $S/tz/tzdata ] && [ ! -f $RD/nd-stock-tz ]; then
        mkdir -p $MNT/usr/share/zoneinfo; chmod 755 $MNT/usr $MNT/usr/share $MNT/usr/share/zoneinfo
        cat $S/tz/tzdata > $MNT/usr/share/zoneinfo/tzdata; chmod 644 $MNT/usr/share/zoneinfo/tzdata
        if [ "$(ck $MNT/usr/share/zoneinfo/tzdata)" = "$(ck $S/tz/tzdata)" ] && [ "$(dd if=$S/tz/tzdata bs=6 count=1 2>/dev/null)" = tzdata ]; then
            say "tzdata: $(dd if=$S/tz/tzdata bs=1 skip=6 count=5 2>/dev/null) (stock 2013e shadowed)"
        else rm -f $MNT/usr/share/zoneinfo/tzdata; say "tzdata: the copy did not verify -- stock 2013e kept"; fi
        if [ -f $S/tz/icudt50l.dat ] && [ "$(ck $SYS/usr/icu/icudt50l.dat)" = "$STOCK_ICU" ]; then
            mkdir -p $MNT/usr/icu; chmod 755 $MNT/usr/icu
            cat $S/tz/icudt50l.dat > $MNT/usr/icu/icudt50l.dat; chmod 644 $MNT/usr/icu/icudt50l.dat
            if [ "$(ck $MNT/usr/icu/icudt50l.dat)" = "$(ck $S/tz/icudt50l.dat)" ]; then say "ICU: time zone resources updated"
            else rm -f $MNT/usr/icu/icudt50l.dat; say "ICU: the copy did not verify -- stock ICU kept"; fi
        else say "ICU: not the stock data file it was built from -- stock ICU kept"; fi
    else say "tzdata: stock"; fi
    # Roboto 2 (batch481, replaces the r320-fonts block): Android 6's own fonts (AOSP external/roboto-fonts at
    # android-6.0.1_r1, Roboto 2.01289, Apache License 2.0) for every Roboto family, plus the families 4.3 lacks.
    # 4.3 shipped Roboto 1: no rouble/rupee signs, little Latin Extended (e.g. U+0186), wider letterforms; and its
    # families have no bold faces where Android 6 picks a heavier weight (light+bold = Medium, thin+bold =
    # Regular, medium+bold = Black). CTS FontRenderingTests compares against Android 6 renderings: 22 of 26 failed.
    # How: the 18 Roboto files go to $MNT/fonts under their stock names (the union mount shows them in place of
    # Roboto 1; same hhea ascent/descent, so FontMetrics stay the same). 4.3 Skia takes a face's style slot
    # from the FILE's own bold/italic flags and skips a file name listed twice, so the extra weights are
    # copies with only OS/2.fsSelection + head.macStyle style bits changed (tools/fonts/mkfonts.py, glyphs
    # untouched): NdLight-Bold* = Medium, NdThin-Bold* = Regular/Italic, NdMedium-Bold* = Black, NdBlack-* =
    # Black without the bold bit (so sans-serif-black ITALIC is Black Italic, not upright Black).
    # system_fonts.xml = the device's own file with those copies added to sans-serif-light/-thin, then three
    # families appended: sans-serif-medium, sans-serif-black, sans-serif-condensed-light.
    # Data files, never exec'd: not in image_execs. Opt out: touch $RD/nd-stock-fonts, then rebuild.
    FX=$SYS/etc/system_fonts.xml
    FN="Roboto-Regular Roboto-Bold Roboto-Italic Roboto-BoldItalic Roboto-Light Roboto-LightItalic Roboto-Thin Roboto-ThinItalic"
    FN="$FN Roboto-Medium Roboto-MediumItalic Roboto-Black Roboto-BlackItalic RobotoCondensed-Regular RobotoCondensed-Bold"
    FN="$FN RobotoCondensed-Italic RobotoCondensed-BoldItalic RobotoCondensed-Light RobotoCondensed-LightItalic NdLight-Bold"
    FN="$FN NdLight-BoldItalic NdThin-Bold NdThin-BoldItalic NdMedium-Bold NdMedium-BoldItalic NdBlack-Regular NdBlack-Italic"
    nff=0; for f in $FN; do [ -f $S/fonts/$f.ttf ] && nff=$((nff+1)); done
    nl=0; for f in Roboto-Light Roboto-LightItalic Roboto-Thin Roboto-ThinItalic; do grep -q "<file>$f.ttf</file>" $FX 2>/dev/null && nl=$((nl+1)); done
    if [ $nff = 26 ] && [ $nl = 4 ] && [ ! -f $RD/nd-stock-fonts ] && [ -f $FX ] && grep -q '</familyset>' $FX \
       && ! grep -q 'sans-serif-medium' $FX && ! grep -q 'sans-serif-condensed-light' $FX; then
        mkdir -p $MNT/fonts; fok=1
        for f in $FN; do cat $S/fonts/$f.ttf > $MNT/fonts/$f.ttf; [ "$(ck $MNT/fonts/$f.ttf)" = "$(ck $S/fonts/$f.ttf)" ] || fok=0; done
        { while IFS= read -r l; do
            case "$l" in *'</familyset>'*) break;; esac
            echo "$l"
            case "$l" in
              *'<file>Roboto-Light.ttf</file>'*) echo '            <file>NdLight-Bold.ttf</file>';;
              *'<file>Roboto-LightItalic.ttf</file>'*) echo '            <file>NdLight-BoldItalic.ttf</file>';;
              *'<file>Roboto-Thin.ttf</file>'*) echo '            <file>NdThin-Bold.ttf</file>';;
              *'<file>Roboto-ThinItalic.ttf</file>'*) echo '            <file>NdThin-BoldItalic.ttf</file>';;
            esac
          done < $FX
          echo '    <!-- newdroid batch481: Roboto 2 (AOSP 6.0.1 external/roboto-fonts, Apache License 2.0). -->'
          font_family sans-serif-medium Roboto-Medium NdMedium-Bold Roboto-MediumItalic NdMedium-BoldItalic
          font_family sans-serif-black NdBlack-Regular Roboto-Black NdBlack-Italic Roboto-BlackItalic
          font_family sans-serif-condensed-light RobotoCondensed-Light RobotoCondensed-LightItalic
          echo '</familyset>'
        } > $MNT/etc/system_fonts.xml
        f0=$(grep -c '<family>' $FX); f1=$(grep -c '<family>' $MNT/etc/system_fonts.xml)
        n0=$(grep -c '<file>' $FX); n1=$(grep -c '<file>' $MNT/etc/system_fonts.xml)
        if [ $fok = 1 ] && [ "$f1" = "$((f0 + 3))" ] && [ "$n1" = "$((n0 + 14))" ] && grep -q '</familyset>' $MNT/etc/system_fonts.xml; then
            chmod 755 $MNT/fonts; chmod 644 $MNT/fonts/*.ttf $MNT/etc/system_fonts.xml
            say "fonts: Roboto 2 + sans-serif-medium, -black, -condensed-light"
        else
            rm -rf $MNT/fonts; rm -f $MNT/etc/system_fonts.xml
            say "fonts: system_fonts.xml or a font copy did not verify ($f0 -> $f1 families, $n0 -> $n1 files) -- stock fonts kept"
        fi
    else say "fonts: stock ($nff/26 fonts in the payload, $nl/4 stock light/thin entries)"; fi
    wv_prep     # Chromium WebView (part of the package), or the reason it stays out
    { grep -v '^dalvik\.vm\.heap' $SYS/build.cfg | sed 's/^ro\.build\.version\.release=.*/ro.build.version.release=6.0.1/'
      # RAM-aware Dalvik heap and HWUI texture/layer and glyph atlas caches (safe for both 2GB and 3GB BB10 models)
      _tot_mb=$(pidin info 2>/dev/null | sed -n 's/.*FreeMem:[0-9]*[Mm][Bb]\/\([0-9]*\)[Mm][Bb].*/\1/p' | sed -n '1p')
      [ -n "$_tot_mb" ] || _tot_mb=2048
      if [ "$_tot_mb" -ge 2500 ]; then
          echo 'dalvik.vm.heapstartsize=8m'; echo 'dalvik.vm.heapgrowthlimit=192m'; echo 'dalvik.vm.heapsize=448m'
          echo 'dalvik.vm.heaptargetutilization=0.60'; echo 'dalvik.vm.heapminfree=16m'; echo 'dalvik.vm.heapmaxfree=160m'
          _hwui_props="ro.hwui.texture_cache_size=36 ro.hwui.layer_cache_size=24 ro.hwui.r_buffer_cache_size=4 ro.hwui.path_cache_size=16 ro.hwui.gradient_cache_size=1 ro.hwui.drop_shadow_cache_size=4 ro.hwui.texture_cache_flushrate=0.5 ro.hwui.text_small_cache_width=2048 ro.hwui.text_small_cache_height=1024 ro.hwui.text_large_cache_width=2048 ro.hwui.text_large_cache_height=512"
      else
          echo 'dalvik.vm.heapstartsize=8m'; echo 'dalvik.vm.heapgrowthlimit=192m'; echo 'dalvik.vm.heapsize=384m'
          echo 'dalvik.vm.heaptargetutilization=0.70'; echo 'dalvik.vm.heapminfree=12m'; echo 'dalvik.vm.heapmaxfree=64m'
          _hwui_props="ro.hwui.texture_cache_size=24 ro.hwui.layer_cache_size=16 ro.hwui.r_buffer_cache_size=4 ro.hwui.path_cache_size=8 ro.hwui.gradient_cache_size=1 ro.hwui.drop_shadow_cache_size=4 ro.hwui.texture_cache_flushrate=0.6 ro.hwui.text_small_cache_width=1024 ro.hwui.text_small_cache_height=1024 ro.hwui.text_large_cache_width=1024 ro.hwui.text_large_cache_height=1024"
      fi
      for _hp in $_hwui_props; do
          grep -q "^${_hp%%=*}=" $SYS/build.cfg || echo "$_hp"
      done
      # Display density: custom override via $RD/nd-density (120..640), opt-out via $RD/nd-stock-density,
      # otherwise default to 340 dpi (2.125x, 677 dp >= 600 dp tablet/Pad mode) on 3GB (1440x1440) devices;
      # set $RD/nd-density=390 to force phone mode.
      if [ -f "$RD/nd-density" ]; then
          _nd_dpi=$(sed -n '1p' "$RD/nd-density" 2>/dev/null | sed 's/[^0-9]//g')
          if [ -n "$_nd_dpi" ] && [ "$_nd_dpi" -ge 120 ] && [ "$_nd_dpi" -le 640 ]; then
              echo "ro.sf.lcd_density=$_nd_dpi"
          fi
      elif [ ! -f "$RD/nd-stock-density" ] && [ "$_tot_mb" -ge 2500 ]; then
          grep -q '^ro\.sf\.lcd_density=' $SYS/build.cfg || echo 'ro.sf.lcd_density=340'
      fi
      # The OpenGL ES version apps are told (ConfigurationInfo.reqGlEsVersion). The Player never sets it,
      # so it read 0 -- "no GLES 2" -- and Google Maps, believing that, never drew its map (Q5,
      # 2026-11-01). Adreno 225 is OpenGL ES 2.0: 0x20000. Only set it when the stock file has none.
      grep -q '^ro\.opengles\.version=' $SYS/build.cfg || echo 'ro.opengles.version=131072'
      # Android 5+ ABI lists (Build.SUPPORTED_ABIS reads CPU_ABI/CPU_ABI2; CTS BuildTest compares the
      # two through getprop). Every BB10 phone is 32-bit ARM: no 64-bit ABIs, so abilist64 stays unset.
      grep -q '^ro\.product\.cpu\.abilist=' $SYS/build.cfg || echo 'ro.product.cpu.abilist=armeabi-v7a,armeabi'
      grep -q '^ro\.product\.cpu\.abilist32=' $SYS/build.cfg || echo 'ro.product.cpu.abilist32=armeabi-v7a,armeabi'
      # Standard Android 6 build facts the Player never set (CTS UsbDebuggingTest, SecurityFeaturesTest,
      # SecurityPatchTest). A user build: not debuggable; there is no adbd, so "secure adb" is trivially
      # true. The security patch level is the EARLIEST one Android defines (2015-10-01): this runtime
      # carries no Android security bulletin fixes, and any later date would overstate that.
      grep -q '^ro\.debuggable=' $SYS/build.cfg || echo 'ro.debuggable=0'
      grep -q '^ro\.adb\.secure=' $SYS/build.cfg || echo 'ro.adb.secure=1'
      grep -q '^ro\.build\.version\.security_patch=' $SYS/build.cfg || echo 'ro.build.version.security_patch=2015-10-01'
      # ro.boot.hardware (androidboot.hardware on a real kernel command line; CTS HardwareNameTest).
      # The Player sets ro.hardware to the BB10 model number at run time, so take the same value.
      _mn=$(sed -n 's/^modelnumber:://p' /pps/services/deviceproperties 2>/dev/null)
      [ -n "$_mn" ] && ! grep -q '^ro\.boot\.hardware=' $SYS/build.cfg && echo "ro.boot.hardware=$_mn"
    } > $MNT/build.cfg
    # System CA store. WITHOUT IT EVERY HTTPS CONNECTION FAILS: the patched core reads
    # /system/etc/security/cacerts, and the Player's own copy there leads each file with a
    # "SHA1 Fingerprint=" line the OpenSSL factory cannot parse -- measured on the overlay
    # edition 2026-10-09: suite 551/5, all five TLS ("Trust anchor ... not found"). No
    # certificates are shipped: this snapshots the device's OWN certmgr store, so the trust
    # set stays the user's. Written into the image here, never through the union mount --
    # a write to a name that exists only in the stock layer would land on the Player's disk.
    CSRC=/etc/openssl/certs; CDST=$MNT/etc/security/cacerts
    nc=$(ls $CSRC 2>/dev/null | wc -l | { read n; echo ${n:-0}; })
    [ "$nc" -gt 50 ] || { umount $MNT; loop_down ndovp; rm -f "$IMG"; die "the device trust store ($CSRC) has only $nc certificates -- refusing to build a runtime where HTTPS cannot work"; }
    mkdir -p $CDST
    # batch491: every file is named the way Android names a system CA -- <subject_hash_old>.<n>, MD5 over
    # the DER subject, as stock Android 6's /system/etc/security/cacerts -- not by BB10's OpenSSL 1.0
    # subject_hash. The core's TrustedCertificateStore.hash() uses the same old hash (batch491 core.jar);
    # the two ship together (either alone = no system CA found = every HTTPS validation fails). It is
    # computed here, from the certificates themselves, because the store is the user's own certmgr set
    # and no openssl binary exists on the device. One pass over the device store, then the modern public
    # roots the BB10 store never received (Google Trust Services, Amazon, Microsoft 2017, ...; list and
    # provenance in etc/cacerts-extra/SOURCES.txt): each takes the first free .N, an exact duplicate is
    # written once, a file that is not a parsable certificate keeps its own name (as before). The
    # user's own certificates all stay; the extras only add. Output: "<written> <kept> <duplicates>".
    # The same helper renames the files Android itself keeps per hash -- user-added CAs and the
    # tombstones of disabled system CAs, /data/misc/keychain -- once, so they stay found.
    cat > $W/cahash.py <<'NDCAHASH'
# cahash.py <out-dir> <src-dir|file>...   (python3.2+, no third-party modules)
# cahash.py --rename <dir>: rename, in place, each certificate file not already named <its hash>.<n>.
# Writes every certificate found into <out-dir> as PEM named the way Android names system CAs:
# <subject_hash_old>.<n> = first 4 bytes, little-endian, of MD5 over the DER subject Name (OpenSSL
# X509_NAME_hash_old), n = 0, 1, ... in input order; an exact duplicate (same DER) is written once.
# A file that is not a parsable certificate keeps its own name (as before). A certificate signed with
# md2WithRSA (the 1996 VeriSign Class 1/2/3 PCA roots) is left out: stock Android 6 no longer ships them, and
# AOSP 6 cannot verify their self-signature (user-approved, r338). Prints "<written> <kept> <dups> <md2 dropped>".
import sys, os, base64, hashlib, binascii
def tlv(b, i):
    t = b[i]; l = b[i + 1]; h = 2
    if l & 0x80:
        n = l & 0x7f
        if n == 0 or n > 4: raise ValueError("length")
        l = int(binascii.hexlify(b[i + 2:i + 2 + n]), 16); h = 2 + n
    if i + h + l > len(b): raise ValueError("truncated")
    return t, i + h, i + h + l        # tag, content start, end
def der_of(raw):
    k = raw.find(b"-----BEGIN CERTIFICATE-----")
    if k < 0:
        return raw if raw[:1] == b"\x30" else None
    e = raw.find(b"-----END CERTIFICATE-----", k)
    if e < 0: return None
    return base64.b64decode(b"".join(raw[k + 27:e].split()))
def subject(der):
    t, s, e = tlv(der, 0)               # Certificate
    if t != 0x30: raise ValueError("cert")
    t, s, e = tlv(der, s)               # tbsCertificate
    if t != 0x30: raise ValueError("tbs")
    i = s; fields = []
    while i < e and len(fields) < 6:
        t, cs, ce = tlv(der, i); fields.append((t, i, ce)); i = ce
    if fields and fields[0][0] == 0xa0: fields = fields[1:]   # [0] version
    # serial, signature, issuer, validity, subject
    t, a, b = fields[4]
    if t != 0x30 or fields[0][0] != 0x02: raise ValueError("layout")
    return der[a:b]
MD2RSA = b"\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x01\x02"
def md2_signed(der):
    t, s, e = tlv(der, 0)               # Certificate
    t, s2, e2 = tlv(der, s)             # tbsCertificate
    t, a, b = tlv(der, e2)              # signatureAlgorithm
    return t == 0x30 and der[a:a + len(MD2RSA)] == MD2RSA
def name_of(der):
    d = hashlib.md5(subject(der)).digest()
    return "%08x" % (d[0] | d[1] << 8 | d[2] << 16 | d[3] << 24)
def pem(der):
    b = base64.b64encode(der).decode("ascii")
    return "-----BEGIN CERTIFICATE-----\n" + "\n".join(b[i:i + 64] for i in range(0, len(b), 64)) + "\n-----END CERTIFICATE-----\n"
if sys.argv[1] == "--rename":
    d = sys.argv[2]; todo = []; mv = 0
    for f in sorted(os.listdir(d)):
        try:
            h = name_of(der_of(open(os.path.join(d, f), "rb").read()))
        except Exception:
            continue                    # empty tombstone or not a certificate: not ours
        if not f.startswith(h + "."): todo.append((f, h))
    for f, h in todo:
        n = 0
        while os.path.exists(os.path.join(d, "%s.%d" % (h, n))): n += 1
        os.rename(os.path.join(d, f), os.path.join(d, "%s.%d" % (h, n))); mv += 1
    print(mv); sys.exit(0)
out = sys.argv[1]; srcs = []
for a in sys.argv[2:]:
    if os.path.isdir(a): srcs += [os.path.join(a, f) for f in sorted(os.listdir(a))]
    elif os.path.isfile(a): srcs.append(a)
seen = {}; w = kept = dup = md2 = 0
for f in srcs:
    if not os.path.isfile(f): continue
    raw = open(f, "rb").read()
    try:
        der = der_of(raw); h = name_of(der)
    except Exception:
        der = None
    if der is None:     # not ours to judge: keep it under its own name, as the store did before
        base = os.path.basename(f)
        if not os.path.exists(os.path.join(out, base)):
            open(os.path.join(out, base), "wb").write(raw); kept += 1
        continue
    if der in seen: dup += 1; continue
    try:
        if md2_signed(der): md2 += 1; seen[der] = None; continue   # its other copies count as duplicates
    except Exception:
        pass
    n = 0
    while os.path.exists(os.path.join(out, "%s.%d" % (h, n))): n += 1
    nm = "%s.%d" % (h, n); seen[der] = nm
    open(os.path.join(out, nm), "w").write(pem(der)); w += 1
print("%d %d %d %d" % (w, kept, dup, md2))
NDCAHASH
    /proc/boot/pathtrust "!$W/cahash.py" >/dev/null 2>&1 || true
    cr=$("$PY" $W/cahash.py $CDST $CSRC $S/cacerts-extra 2>/dev/null)
    nca=${cr%% *}
    [ -n "$nca" ] && [ "$nca" -gt 50 ] 2>/dev/null || { umount $MNT; loop_down ndovp; rm -f "$IMG"; die "naming the trust store failed ($CSRC, '$cr') -- refusing to build a runtime where HTTPS cannot work"; }
    for kd in $APD/misc/keychain/cacerts-added $APD/misc/keychain/cacerts-removed; do
        [ -d $kd ] && [ -n "$(ls $kd 2>/dev/null)" ] && "$PY" $W/cahash.py --rename $kd >/dev/null 2>&1
    done
    rm -f $W/cahash.py
    # A stock name certmgr no longer has would show through the union in the unparsable
    # format; a shadow makes it absent, as it is in the device's own store. batch491: the stock
    # Player names are BB10's (<subject_hash>.N and cert_<SHA1>.pem), none of which is an Android
    # name any more, so EVERY stock file (~250) gets a shadow -- and it is an empty DIRECTORY, not an
    # empty file: a 0-byte file is a tombstone to TrustedCertificateStore but still a file to
    # anything that lists the directory and parses what it finds (AOSP 6's own store skips
    # non-files; CTS TrustedCertificateStoreTest#testSystemCaCertsUseCorrectFileNames fails on a
    # 0-byte one). Both cores' lookups see a directory as "no certificate here".
    for f in $(ls $SYS/etc/security/cacerts 2>/dev/null); do [ -e $CDST/$f ] || mkdir $CDST/$f; done
    chown -R apps:10011 $MNT; chmod 755 $MNT $MNT/framework $MNT/app $MNT/bin $MNT/lib $MNT/native $MNT/native/lib
    chmod 644 $MNT/framework/* $MNT/app/* $CDST/*; chmod 640 $MNT/build.cfg; chmod 755 $MNT/etc $MNT/etc/security $CDST
    chmod 777 $MNT/bin/app_process; chmod 755 $MNT/lib/* $MNT/native/lib/*; [ -f $MNT/lib/hw/camera.default.so ] && chmod 755 $MNT/lib/hw/camera.default.so
    AP=$(ck $MNT/bin/app_process)
    umount $MNT; loop_down ndovp
    [ "$AP" = "$SWAPPED_AP" ] || { rm -f "$IMG"; die "built injector binary is $AP, expected $SWAPPED_AP -- image discarded"; }
    [ $fa = 0 ] || { rm -f "$IMG"; die "$fa system app(s) could not be patched -- image discarded"; }
    # The previous image's cache entries are keyed by path and would be checked against new
    # bytes; drop OURS only (system@*). data@app belongs to the user's apps -- never touched.
    [ -d /data/dalvik-cache ] && rm -f /data/dalvik-cache/system@framework@* /data/dalvik-cache/system@app@* 2>/dev/null
    echo "$(imgsig)" > $W/payload.cksum
    say "image ready: $nf framework jars, $na system apps, $nca trust anchors$(set -- $cr; [ "${4:-0}" -gt 0 ] 2>/dev/null && echo " ($4 MD2-signed roots left out)")$([ -f $W/webview.state ] && grep -q '^in image' $W/webview.state && echo ', Chromium WebView')"
    # Clear stale per-app .nrelro twins only when binary-rewrite rules (NRELRO_VER) change
    _nr_cur=$(sed -n 1p "$RD/nd-nrelro-ver" 2>/dev/null)
    if [ "$_nr_cur" != "$NRELRO_VER" ]; then
        case "$_prev_sig" in
            *" v4"[5-9]"_"*|*" v5"[0-9]"_"*) ;;
            *) [ -n "${PLAYER:-}" ] && rm -rf /accounts/1000/appdata/$PLAYER/data/apdata/data/*/cache/.nrelro 2>/dev/null || true ;;
        esac
        echo "$NRELRO_VER" > "$RD/nd-nrelro-ver" 2>/dev/null || true
    fi
}

# PackageManager will not dexopt anything that has a sibling .odex -- even our empty
# shadow -- so build the cache entries it would have built, with installd's own call.
appdex() {
    export ANDROID_DATA=/data LD_LIBRARY_PATH=/system/lib:/proc/boot:/lib:/usr/lib:/lib/dll
    ZB=$(zbcp); [ -n "$ZB" ] || { say "no BOOTCLASSPATH in init.cfg"; return 1; }
    ok=0; skip=0; bad=0
    # not one root dexopt before the zygote has finished the boot jars' entries (BOOT-CLASSPATH CACHE ENTRIES)
    bcp_wait || { say "the zygote did not finish the boot classpath's dexopt -- nothing built"; return 1; }
    NB=$(newest_bcp /data/dalvik-cache); STALE=0      # batch528: entries older than the boot jars' are rebuilt
    # progress only: every 10th item of both loops below (an upper bound: some are skipped)
    pk=0; pn=$(( $(ls $SYS/app/ 2>/dev/null | grep -c '\.apk$') + $(ls $W/stage/var/android/ndstage/framework/ 2>/dev/null | grep -c '\.jar$') ))
    say "preparing apps (dexopt): $pn to check..."
    for a in $(ls $SYS/app/ 2>/dev/null | sed -n 's/\.apk$//p'); do
        pk=$((pk+1)); [ $((pk % 10)) = 0 ] && say "preparing apps (dexopt) $pk/$pn"
        [ -f $W/stage/var/android/ndstage/app/$a.dex ] || [ -f $W/stage/var/android/ndstage/sysapp/$a.apk ] || continue
        c=/data/dalvik-cache/system@app@$a.apk@classes.dex
        need_data && fresh $c "$NB" && { skip=$((skip+1)); continue; }
        if dexopt_one /system/app/$a.apk $SYS/app/$a.apk $c; then ok=$((ok+1)); else bad=$((bad+1)); fi
    done
    for j in $W/stage/var/android/ndstage/framework/*.jar; do
        pk=$((pk+1)); [ $((pk % 10)) = 0 ] && say "preparing apps (dexopt) $pk/$pn"
        b=$(basename $j)
        case ":$ZB:" in *:/system/framework/$b:*) continue;; esac
        c=/data/dalvik-cache/system@framework@$b@classes.dex
        need_data && fresh $c "$NB" && { skip=$((skip+1)); continue; }
        if dexopt_one /system/framework/$b $SYS/framework/$b $c; then ok=$((ok+1)); else bad=$((bad+1)); fi
    done
    # The injected-class jar needs a dalvik-cache entry too, built against the zygote's boot classpath --
    # not for the injector (it reads the sibling .odex in the image) but for PackageManager: at startup
    # it asks DexFile.isDexOptNeeded() of every /system/framework jar, and this was the only one "needed"
    # (its sibling .odex was built with the jar itself on the classpath, so its dependencies never match,
    # and installd refuses to dexopt any jar that has a sibling .odex). One "needed" file makes PM assume
    # the system changed and DELETE EVERY APP'S data@app odex -- 22 on the Q5, every boot (2026-11-22),
    # then re-dexopt them for a minute after "ready". Not fatal; kill switch: $RD/nd-nol1cache.
    if [ -f $SYS/framework/framework-newdroid-full.jar ] && [ ! -f $RD/nd-nol1cache ]; then
        c=/data/dalvik-cache/system@framework@framework-newdroid-full.jar@classes.dex
        if need_data && fresh $c "$NB"; then skip=$((skip+1))
        elif dexopt_one /system/framework/framework-newdroid-full.jar $SYS/framework/framework-newdroid-full.jar $c; then ok=$((ok+1))
        else say "could not build the injected-class jar's cache entry (PackageManager will prune app odexes)"; fi
    fi
    # The Chromium WebView's dex (31.8k methods), pre-optimised here so no opted-in app dexopts it. Never fatal:
    # without the entry PackageManager builds it later, or an app loads it into its own dir (NdCWebView).
    if wv_in_image && [ ! -f $W/webview.nodex ]; then
        c=/data/dalvik-cache/system@app@webview.apk@classes.dex
        if need_data && fresh $c "$NB"; then skip=$((skip+1))
        elif dexopt_one /system/app/webview.apk $SYS/app/webview.apk $c; then ok=$((ok+1))
        else : > $W/webview.nodex; say "could not pre-optimise the Chromium WebView (PackageManager does it later)"; hist arm "webview.apk dexopt failed -- left to PackageManager"; fi
    fi
    say "dexopt: $ok built, $skip reused, $bad failed"
    [ "$STALE" = 0 ] || hist arm "appdex: $STALE system cache entr(ies) older than the boot classpath's -- rebuilt (stale dependencies)"
    [ $bad = 0 ]
}

# /storage, as on every Android phone since 4.2: a process-manager symlink (RAM, gone at the next
# restart, nothing on disk) to the shared storage the runtime serves as /mnt/sdcard. Apps assume it
# exists. Nextcloud's FileProvider declares two roots under one name, and the second, root-path
# "/storage/", replaces its external-storage root; with no /storage, "upload from camera" threw
# "Failed to find configured root" (Classic, 2026-10-31). Inside an app it resolves to /mnt/sdcard,
# the same canonical prefix as getExternalFilesDir (measured with diag-app on the Q5).
storage_link() { [ -e /storage ] || ln -sP /mnt/sdcard /storage 2>/dev/null; }

# The image's executables and libraries, relative to $SYS: what arm trusts. Only files that are really the
# image's own (the patched ones verified by checksum), so refresh_execs never writes a stock-layer name.
image_execs() {
    echo bin/app_process
    [ -f $SYS/bin/appops ] && echo bin/appops
    [ -f $SYS/bin/nd-screencap ] && echo bin/nd-screencap
    [ "$(ck $SYS/bin/linker_helper)" = "$PATCHED_LKH" ] && echo bin/linker_helper
    [ "$(ck $SYS/bin/linker)" = "$PATCHED_LNK" ] && echo bin/linker
    for l in $LIBS;  do [ -f $SYS/lib/$l ] && echo lib/$l; done
    [ "$(ck $SYS/lib/libchromium_net.so)" = "$PATCHED_NET" ] && echo lib/libchromium_net.so
    [ "$(ck $SYS/lib/libandroid_runtime.so)" = "$PATCHED_ART" ] && echo lib/libandroid_runtime.so
    [ "$(ck $SYS/lib/libbinder.so)" = "$PATCHED_BND" ] && echo lib/libbinder.so
    [ "$(ck $SYS/lib/libstagefright.so)" = "$PATCHED_SF" ] && echo lib/libstagefright.so
    [ "$(ck $SYS/lib/libdvm.so)" = "$PATCHED_DVM" ] && echo lib/libdvm.so
    [ "$(ck $SYS/lib/hw/camera.default.so)" = "$PATCHED_CAM" ] && echo lib/hw/camera.default.so
    [ "$(ck $SYS/lib/libandroidloader.so)" = "$PATCHED_AL" ] && echo lib/libandroidloader.so
    [ "$(ck $SYS/lib/libchost.so)" = "$PATCHED_CHOST" ] && echo lib/libchost.so
    [ "$(ck $SYS/lib/libcrypto.so)" = "$NEW_CRYPTO" ] && [ "$(ck $SYS/lib/libssl.so)" = "$NEW_SSL" ] && { echo lib/libcrypto.so; echo lib/libssl.so; }
    for l in $NLIBS; do [ -f $SYS/native/lib/$l ] && echo native/lib/$l; done
    [ "$(ck $SYS/native/lib/libc.so)" = "$PATCHED_LIBC" ] && echo native/lib/libc.so
    # the Chromium WebView's pre-built twins (the raw lib/<name>.so are hard links to them: same inode)
    if wv_in_image; then for l in $SYS/nd-cwebview/lib/.nrelro/*.so; do [ -f "$l" ] && echo nd-cwebview/lib/.nrelro/${l##*/}; done; fi
}
# PathTrust refuses an inode that ran before it was trusted, for the whole boot, and re-trusting does
# not help; a fresh copy renamed into place (a new inode, in the image -- measured: inode 206 -> 509)
# and trusted does. Run when a core may have started between the mount and the trust.
refresh_execs() {
    n=0
    for f in $(image_execs); do
        p=$SYS/$f; m=755; [ "$f" = bin/app_process ] && m=777
        a=$(ck $p)
        # trusted BEFORE the rename (trust follows the inode), so no core can find it untrusted at $p
        cat $p > $p.nd && chown apps:10011 $p.nd && chmod $m $p.nd && [ "$(ck $p.nd)" = "$a" ] && \
            /proc/boot/pathtrust "!$p.nd" && mv -f $p.nd $p \
            || { rm -f $p.nd; hist arm "refresh of $f failed"; continue; }
        /proc/boot/pathtrust "!$p"; n=$((n+1))
    done
    hist arm "refreshed and re-trusted $n image files"
}
# Would appdex build anything? Asked of the Player's own data dir ($APD = what android_resmgr serves as
# /data), so it can be answered with no core running.
APD=/accounts/1000/appdata/$PLAYER/data/apdata
appdex_ready() {
    ZB=$(zbcp); [ -n "$ZB" ] && [ -d $APD/dalvik-cache ] && [ -d $S/app ] && [ -d $S/framework ] || return 1
    NB=$(newest_bcp $APD/dalvik-cache)      # batch528: an entry older than the boot jars' is not ready
    for a in $(ls $SYS/app/ 2>/dev/null | sed -n 's/\.apk$//p'); do
        [ -f $S/app/$a.dex ] || [ -f $S/sysapp/$a.apk ] || continue
        fresh $APD/dalvik-cache/system@app@$a.apk@classes.dex "$NB" || return 1
    done
    for j in $S/framework/*.jar; do
        b=$(basename $j)
        case ":$ZB:" in *:/system/framework/$b:*) continue;; esac
        fresh $APD/dalvik-cache/system@framework@$b@classes.dex "$NB" || return 1
    done
    if [ -f $SYS/framework/framework-newdroid-full.jar ] && [ ! -f $RD/nd-nol1cache ]; then
        fresh $APD/dalvik-cache/system@framework@framework-newdroid-full.jar@classes.dex "$NB" || return 1
    fi
    if wv_in_image && [ ! -f $W/webview.nodex ]; then fresh $APD/dalvik-cache/system@app@webview.apk@classes.dex "$NB" || return 1; fi
    return 0
}

# AUTOROOT V3 runs `chmod -R 777 "/apps"` when it builds its image, which makes the Player's init
# configs world-writable; Android's init then skips them ("init: skipping insecure file .../init.cfg"),
# starts no services and never populates /data -- the stock runtime is dead, and arm waited 90 s for
# /data/dalvik-cache ("arm: /data never mounted", every boot; Q5 v3, 2026-11-24). v2/v4: 640, no-op.
# Fixed here as root before arming; the cores arm starts next read the fixed files.
player_cfg_fix() {
    for f in $AR/default.cfg $AR/init.cfg $SYS/build.cfg; do
        case "$(ls -l "$f" 2>/dev/null)" in
            -????w*|-???????w*) chmod 640 "$f" && hist arm "init config $f was group/other-writable (autoroot v3) -- set to 640" ;;
        esac
    done
    return 0
}

arm() {
    [ -f "$IMG" ] || die "no runtime image -- run prep (newdroid install)"
    if mounted; then       # batch529: armed with a dead core -> one clean start (core_revive)
        core_revive; cv=$?
        [ $cv = 2 ] && die "the Android core did not start -- restart the device"
        [ $cv = 1 ] && say "already armed"
        return 0
    fi
    rm -f $COREDOWN $CORELAST
    player_cfg_fix
    preflight
    rm -f $READY
    storage_link
    /sbin/sysctl -w net.inet6.ip6.v6only=0 >/dev/null 2>&1 || true
    ph "arm: stopping the stock core (procs $(cnt))"
    say "stopping the stock Android runtime..."
    core_stop || say "WARNING: the stock core did not fully stop"
    ph "arm: stock core stopped"
    # The injector flag is on disk and survives a restart. Until the line after the trust loop removed
    # it, "mounted + flag" (= armed, to disarm_quiet and bootrescue) was true for an image that was
    # not trusted yet. The stock runtime never reads it, so it can go before the mount.
    rm -f $RD/dex-inject.on
    # THE STOCK FILES' TIMESTAMPS for the image's system apps, once per image. PackageManager keeps
    # each system app's signatures only while the .apk's timestamp is the one it recorded; ours are
    # the stock .apk plus a classes.dex and carried the image's build time, so the stock core (every
    # boot, before this arm) and then the patched core each re-read the certificates of all 64
    # (PM scan 23-25 s of every boot, Q5 2026-11-22). Same certificates either way -- the entry PM
    # reads them from is the stock one -- so the image's copies take the stock files' timestamps.
    # References are taken here, while $SYS is still stock, and applied once the image is trusted.
    # Opt out: touch $RD/nd-nosamemtime, then rebuild the image.
    mt=
    if [ ! -f $RD/nd-nosamemtime ] && [ ! -f $W/samemtime ] && [ -d $S/app ]; then
        rm -f /dev/shmem/nd-mt.*
        for d in $S/app/*.dex; do
            a=${d##*/}; a=${a%.dex}
            [ -f $SYS/app/$a.apk ] && touch -r $SYS/app/$a.apk /dev/shmem/nd-mt.$a 2>/dev/null
        done
        mt=1
    fi
    loop_up ndov
    if ! mount -o before -t qnx6 /dev/ndov0 $SYS; then
        loop_down ndov; core_kick; die "could not mount the runtime image (stock runtime restarted)"
    fi
    [ "$(ck $SYS/bin/app_process)" = "$SWAPPED_AP" ] || { umount $SYS; loop_down ndov; core_kick; die "image does not serve the injector binary (stock runtime restarted)"; }
    # bin/appops is exec'd from apps (Runtime.exec). An image file run while untrusted is refused
    # ("Operation not permitted") for the rest of the boot, and trusting it later does not help.
    # Trusted BEFORE anything can load it: a library exec'd while untrusted stays refused for the boot.
    # TEST HOOK, one shot, never set in normal use: $RD/nd-test-refresh makes the launcher start a
    # core HERE, between the mount and the trust -- the race described below, on purpose, so that the
    # refresh path can be seen to work in a real boot.
    tr=
    if [ -f $RD/nd-test-refresh ]; then
        rm -f $RD/nd-test-refresh; tr=1
        hist arm "TEST (nd-test-refresh): starting a core between mount and trust"
        core_kick; i=0; while [ "$(cnt)" = 0 ] && [ $i -lt 30 ]; do sleep 1; i=$((i+1)); done
        sleep 6; ph "arm: TEST core running before trust (procs $(cnt), zygote '$(zyg)')"
    fi
    for f in $(image_execs); do /proc/boot/pathtrust "!$SYS/$f"; done
    rm -f $RD/dex-inject.on
    ph "arm: image mounted and trusted"
    # RACE: the BB10 launcher restarts the Player about a second after core_stop's last kill. MEASURED
    # (Q5, 2026-11-22): it started one at 20:29:24, between our mount and our trust; its zygote ran the
    # image's app_process untrusted and every zygote of that boot exited with status 1 (stock after 10 min).
    # A core running now may have done that: stop it and trust fresh copies. Kill switch: $RD/nd-norefresh.
    if [ ! -f $RD/nd-norefresh ] && { [ "$(cnt)" -gt 0 ] || [ -n "$tr" ]; }; then
        hist arm "a core started during mount/trust (procs $(cnt)${tr:+, TEST}) -- refreshing the image's binaries"
        core_stop; refresh_execs; ph "arm: refreshed after an early core start"
    fi
    if [ -n "$mt" ]; then
        n=0; for r in /dev/shmem/nd-mt.*; do
            [ -f $r ] || continue
            touch -r $r $SYS/app/${r#/dev/shmem/nd-mt.}.apk 2>/dev/null && n=$((n+1))
        done
        rm -f /dev/shmem/nd-mt.*; echo $n > $W/samemtime
        hist arm "system apps given the stock files' timestamps ($n)"; ph "arm: timestamps set ($n)"
    fi
    # No window core when nothing needs /data's dexopt work: with every cache in place it only served
    # /data, and /data's files are reachable with no core at $APD. The next core is the patched one.
    # Kill switch: $RD/nd-nowindowskip.
    if [ ! -f $RD/nd-nowindowskip ] && [ "$(cnt)" = 0 ] && [ -s $SYS/framework/framework-newdroid-full.odex ] && appdex_ready; then
        DD=$APD; stale_datadirs; data_prep; DD=/data
        [ "$(cnt)" = 0 ] || core_stop        # a window core the launcher started meanwhile
        : > $RD/dex-inject.on
        hist arm "caches ready -- no window core"
        ph "arm: data prepared without a core"
        say "starting Android 6..."
        core_start_data || diag "arm: patched core start"; ph "arm: patched core /data up"
        arm_finish; return
    fi
    # Everything below needs /data, which only a running core provides. The core starts;
    # the zygote cannot come up yet (no injected classes) -- that window is what we use.
    bcp_drop_window
    say "starting a temporary Android core to prepare the apps..."
    core_start_data || { diag "arm: /data never mounted"; disarm_quiet; diag "arm: after restoring stock"; die "/data never mounted -- stock runtime restored"; }
    # Layer 1: the injected class jar, dexopted against THIS (overlaid) framework. Its odex
    # lives in the image, so later arms reuse it.
    if [ ! -s $SYS/framework/framework-newdroid-full.odex ]; then
        say "building the injected-class odex"
        mkdir -p $RD/dexinject
        cat $S/l1/framework-newdroid23-full.jar > $RD/dexinject/framework-newdroid23-full.jar
        cat $S/l1/newdroid23-classes-stable.txt > $RD/dexinject/newdroid23-classes-stable.txt
        chmod 644 $RD/dexinject/*
        export ANDROID_DATA=/data LD_LIBRARY_PATH=/system/lib:/proc/boot:/lib:/usr/lib:/lib/dll
        need_data || { disarm_quiet; die "/data unavailable for the injected-class odex -- stock runtime restored"; }
        rm -f /data/dalvik-cache/*newdroid*
        # this root VM would create (root-owned) any boot entry the zygote has not made yet
        bcp_wait || { disarm_quiet; die "the zygote did not finish the boot classpath's dexopt -- stock runtime restored"; }
        BOOTCLASSPATH=$(zbcp):$RD/dexinject/framework-newdroid23-full.jar /system/bin/dalvikvm -cp /dev/null X >/dev/null 2>&1
        O=/data/dalvik-cache/accounts@devuser@rootdata@dexinject@framework-newdroid23-full.jar@classes.dex
        [ -s "$O" ] || { disarm_quiet; die "could not build the injected-class odex -- stock runtime restored"; }
        cat "$O" > $SYS/framework/framework-newdroid-full.odex
        cat $RD/dexinject/framework-newdroid23-full.jar > $SYS/framework/framework-newdroid-full.jar
        cat $RD/dexinject/newdroid23-classes-stable.txt > $SYS/framework/newdroid-classes.txt
        chmod 644 $SYS/framework/framework-newdroid-full.* $SYS/framework/newdroid-classes.txt
    fi
    ph "arm: /data up (window core)"
    appdex || { disarm_quiet; die "could not prepare the system apps -- stock runtime restored"; }
    ph "arm: appdex done"
    stale_datadirs
    ph "arm: stale_datadirs done"
    DD=/data; data_prep
    : > $RD/dex-inject.on
    ph "arm: stopping the window core"
    core_stop; ph "arm: window core stopped"
    say "starting Android 6..."
    core_start_data || diag "arm: patched core start"; ph "arm: patched core /data up"
    arm_finish
}
# KEEP THE APP ODEXES THE STOCK CORE REWRITES (batch485). Before every patched core start a STOCK core runs
# (each boot until arm stops it, and between disarm and arm). Its 4.3 PackageManager parses only the apps
# with minSdkVersion <= 18 -- MEASURED (Q5 .117, r333): Telegram X (16) and de.nd.tapprobe (18), the only
# two of nine -- finds their odexes stale against the STOCK boot jars and rebuilds them; the patched core
# then finds them stale against the image's boot jars and rebuilds them again, in performBootDexOpt, on
# system_server's critical path: 12.4 s between "Accessibility Manager" and "Mount Service" (TGX alone:
# 7 s on an idle phone). installd unlinks before it writes, so a hard link keeps the patched build at no
# space cost: odex_keep links every finished data@app odex into $OKEEP (2 min after each "ready", and at
# disarm), with the image signature it was built for; odex_restore (data_prep, no patched core
# yet) puts a kept odex back when the live one is a different file, the image is the same and the APK is
# older than the kept odex. A wrong restore costs exactly what this saves: PackageManager's own dexopt
# check rejects it and rebuilds. Kill switch: $RD/nd-noodexkeep.
OKEEP=nd-odexkeep
ino() { ls -i "$1" 2>/dev/null | { read i r; echo $i; }; }
odex_keep() {   # odex_keep <where /data's files are>: a core is up and PackageManager has settled
    ok_d=${1:-/data}; ok_k=$ok_d/$OKEEP
    [ -d $ok_d/dalvik-cache ] && [ -s $W/payload.cksum ] && [ ! -f $RD/nd-noodexkeep ] || return 0
    pidin -f a 2>/dev/null | grep -q "[d]exopt" && return 0      # installd is still writing one
    [ -d $ok_k ] || { mkdir $ok_k && chmod 700 $ok_k; } || return 0
    ok_n=0
    for ok_o in $ok_d/dalvik-cache/data@app@*@classes.dex; do
        [ -f "$ok_o" ] && fin "$ok_o" || continue
        ok_b=${ok_o##*/}
        [ "$(ino "$ok_o")" = "$(ino "$ok_k/$ok_b")" ] && continue
        ln -f "$ok_o" "$ok_k/$ok_b" 2>/dev/null && ok_n=$((ok_n + 1))
    done
    for ok_l in $ok_k/data@app@*@classes.dex; do        # uninstalled: let the space go
        [ -f "$ok_l" ] && [ ! -f "$ok_d/dalvik-cache/${ok_l##*/}" ] && rm -f "$ok_l"
    done
    # MEASURED (.117, deploy 2): one detached run left .sig EMPTY (cause not found); restore then keeps nothing,
    # which is safe -- but write it only when it was read, and say so when it was not.
    ok_g=$(cat $W/payload.cksum 2>/dev/null)
    if [ -n "$ok_g" ]; then echo "$ok_g" > $ok_k/.sig; else hist core "odex keep: could not read $W/payload.cksum"; fi
    [ $ok_n = 0 ] || hist core "odex keep: linked $ok_n app odex(es)"
}
odex_restore() {   # $DD: /data with the window core up, $APD with none; the patched core is not up yet
    ok_k=$DD/$OKEEP
    [ -s $ok_k/.sig ] && [ ! -f $RD/nd-noodexkeep ] || return 0
    # Kept for another image (new boot jars: PackageManager rebuilds every app now): of no use, and on a
    # nearly full phone their space is what that rebuild needs -- drop them before the patched core starts.
    [ "$(cat $ok_k/.sig)" = "$(cat $W/payload.cksum 2>/dev/null)" ] || { rm -f $ok_k/data@app@* $ok_k/.sig; hist arm "odex keep: kept for another image -- dropped, nothing restored"; return 0; }
    ok_n=0; ok_s=
    for ok_l in $ok_k/data@app@*@classes.dex; do
        [ -f "$ok_l" ] || continue
        ok_b=${ok_l##*/}; ok_a=${ok_b#data@app@}; ok_a=$DD/app/${ok_a%@classes.dex}; ok_o=$DD/dalvik-cache/$ok_b
        [ "$(ino "$ok_o")" = "$(ino "$ok_l")" ] && continue  # still the live file
        # the APK and the live odex still there (a removed odex is PackageManager's decision), APK unchanged
        if [ -f "$ok_a" ] && [ -f "$ok_o" ] && fin "$ok_l" && [ "$ok_l" -nt "$ok_a" ]; then
            ln -f "$ok_l" "$ok_o" && { ok_n=$((ok_n + 1)); ok_s="$ok_s ${ok_a##*/}"; }
        else rm -f "$ok_l"; fi                           # of no use any more: free its space
    done
    [ $ok_n = 0 ] || hist arm "odex keep: restored $ok_n app odex(es) rewritten since the patched core ran:$ok_s"
}
# 2 min after "ready": PackageManager has rebuilt what was stale by then. Detached, like drain_bg.
odexkeep_bg() { [ -f $RD/nd-noodexkeep ] || /bin/on $ONS -d /bin/sh -c "trap '' HUP; sleep 120; /bin/sh -s odexkeep < $PKG/newdroid-overlay.sh" </dev/null >/dev/null 2>&1; }
# Everything arm prepares on /data besides the dexopt work. $DD is where /data's files are: /data while a
# core runs, or $APD (the same files) while none does.
data_prep() {
    odex_restore   # batch485: before the patched core, see odex_keep
    # Heap headroom after a GC: free = live * (1/target - 1), clamped to [MinFree, MaxFree].
    # At -Xmx320m with 48m/0.4, heavy largeHeap video-feed apps reached 258-273 MB live heap (~319 MB footprint),
    # leaving 0 room for GC_CONCURRENT and triggering 1.2-2.45 s STW GC_FOR_ALLOC storms while push/helper
    # processes ballooned to 113 MB+ and drove FreeMem down to 256 MB (causing eMMC thrashing).
    # Restoring -Xmx384m with 0.70 / 12m / 96m keeps small/helper processes compact while giving
    # 200-230 MB largeHeap video apps a full 96 MB headroom (48 MB inter-GC budget and 48 MB
    # concurrent runway with dvm-concstart 50%), cutting GC_CONCURRENT frequency by ~33-50%
    # without falling back to STW GC_FOR_ALLOC pauses.
    # Keep build.cfg's dalvik.vm.heap* (prep(), getLargeMemoryClass) equal; rootdata/vmopts.local overrides.
    _vm_tot=$(pidin info 2>/dev/null | sed -n 's/.*FreeMem:[0-9]*[Mm][Bb]\/\([0-9]*\)[Mm][Bb].*/\1/p' | sed -n '1p')
    [ -n "$_vm_tot" ] || _vm_tot=2048
    if [ "$_vm_tot" -ge 2500 ]; then
        { echo -Xmx448m; echo -XX:HeapGrowthLimit=192m; echo -XX:HeapMinFree=16m; echo -XX:HeapMaxFree=160m; echo -XX:HeapTargetUtilization=0.60; echo -Xss256k; echo -Xstacktracefile:/data/anr/traces.txt; } > $RD/vmopts
    else
        { echo -Xmx384m; echo -XX:HeapGrowthLimit=192m; echo -XX:HeapMinFree=12m; echo -XX:HeapMaxFree=64m; echo -XX:HeapTargetUtilization=0.70; echo -Xss256k; echo -Xstacktracefile:/data/anr/traces.txt; } > $RD/vmopts
    fi
    # QUICKEN EVERY CLASS, not only verified ones. The injector runs every app VM with -Xverify:none
    # (Dalvik's verifier rejects ART-era bytecode, see inject.c), and Dalvik's default -Xdexopt:verified
    # then quickens NOTHING that is optimised inside an app process: secondary dexes, plugin loaders.
    # MEASURED (Classic, 2026-11-17): Aurora Store's classes2 odex 0% optimised; its profile showed
    # unquickened field/invoke ops 3.9% vs 1.5% quickened while scrolling at 26 fps. Apps already run
    # unverified, so this only adds the quickened opcodes. Kill switch: $RD/nd-nodexoptall.
    [ -f $RD/nd-nodexoptall ] || echo -Xdexopt:all >> $RD/vmopts
    # Local tuning: lines in $RD/vmopts.local are appended LAST (Dalvik takes the last value of an option),
    # e.g. heap headroom experiments. Only lines that look like VM options: a malformed one stops
    # CreateJavaVM and the whole runtime with it.
    [ -f $RD/vmopts.local ] && grep -E '^-X[A-Za-z:+]+[A-Za-z0-9.=:/_,+-]*$' $RD/vmopts.local >> $RD/vmopts
    # ...and once, drop the secondary-dex odexes our multidex loader built before this (0% quickened):
    # each app rebuilds its own on its next start. Classic, Aurora Store: scroll 26-28 -> 40-44 fps.
    if [ ! -f $RD/nd-nodexoptall ] && [ ! -f $RD/nd-dexoptall.done ] && [ -d $DD/data ]; then
        n=0
        for o in $DD/data/*/bb10-secondary-dex/opt/*; do [ -f "$o" ] && rm -f "$o" && n=$((n + 1)); done
        hist arm "-Xdexopt:all: dropped $n unquickened secondary-dex odex(es)"
        : > $RD/nd-dexoptall.done
    fi
    # SIGQUIT thread dumps, as on any Android device (kill -QUIT <pid> appends every Java thread's
    # stack). dalvik.vm.stack-trace-file cannot be set on this image, so it is a VM option; an app uid
    # cannot CREATE the file, so it is made here, world-writable like /data/anr on stock.
    mkdir -p $DD/anr 2>/dev/null; [ -f $DD/anr/traces.txt ] || : > $DD/anr/traces.txt; chmod 777 $DD/anr 2>/dev/null; chmod 666 $DD/anr/traces.txt 2>/dev/null
    chmod 666 $RD/vmopts
    # Chrome draws with the GPU only when its GPU thread runs in the browser process: the Player
    # hands a window surface only to the process that owns the window. framework NdPrefsCompat
    # turns on Chrome's "read the command-line file" preference; this supplies the flag. A file
    # that already exists is the user's own and is left alone.
    [ -f $DD/local/tmp/chrome-command-line ] || { echo "_ --in-process-gpu" > $DD/local/tmp/chrome-command-line && chmod 644 $DD/local/tmp/chrome-command-line; } 2>/dev/null
    wv_hwdefault   # Chromium WebView: GPU drawing unless the user switched it off
    tz_dataprep    # an older /data/misc/zoneinfo/tzdata would hide the image's
}
# 4.3's ZoneInfoDB reads /data/misc/zoneinfo/tzdata BEFORE /system/usr/share/zoneinfo/tzdata, whatever the
# versions (the TZINFO update path). MEASURED (Q5 .126, 2026-12-06): a 2015g copy there (uid 810, Nov 15)
# hid the image's newer file. An older data copy is replaced by the payload's (old copy kept as
# tzdata.nd-<version>), so the newest data wins -- also after a later downgrade. Opt out: $RD/nd-stock-tz.
tz_dataprep() {
    Z=$DD/misc/zoneinfo; N=$ST/var/android/ndstage/tz/tzdata
    [ -f $Z/tzdata ] && [ -f $N ] && [ ! -f $RD/nd-stock-tz ] || return 0
    zv=$(dd if=$Z/tzdata bs=1 skip=6 count=5 2>/dev/null); nv=$(dd if=$N bs=1 skip=6 count=5 2>/dev/null)
    [ ${#zv} = 5 ] && [ ${#nv} = 5 ] && [ "$zv" != "$nv" ] || return 0
    [ "$({ echo "$zv"; echo "$nv"; } | sort | sed -n 1p)" = "$zv" ] || return 0
    zo=$(ls -ln $Z/tzdata | awk '{print $3":"$4}')
    cat $N > $Z/tzdata.nd-new 2>/dev/null && [ "$(ck $Z/tzdata.nd-new)" = "$(ck $N)" ] || { rm -f $Z/tzdata.nd-new; hist arm "tzdata: could not replace /data/misc/zoneinfo $zv"; return 0; }
    [ -f $Z/tzdata.nd-$zv ] || cp -p $Z/tzdata $Z/tzdata.nd-$zv
    mv $Z/tzdata.nd-new $Z/tzdata; echo "$nv" | dd of=$Z/version bs=5 count=1 2>/dev/null
    chown $zo $Z/tzdata $Z/version 2>/dev/null; chmod 644 $Z/tzdata $Z/version
    hist arm "tzdata: /data/misc/zoneinfo $zv replaced by $nv (old copy tzdata.nd-$zv)"
}
arm_finish() {
    core_wait 45; ph "arm: patched core procs $(cnt)"
    say "waiting for Android's system services (can take a few minutes)..."
    installer_answer 300 || say "WARNING: Android system services are slow to start"
    ph "arm: activity service up"
    /bin/on $ONS -d /bin/sh -c "trap '' HUP; /bin/sh -s gidwatch < $PKG/newdroid-overlay.sh" </dev/null >/dev/null 2>&1
    say "Android 6 runtime armed (android procs: $(cnt))"
}

# The injector flag goes only when the image is really unmounted. MEASURED (Q5, r274 upgrade,
# 2026-11-16): a program outside the core still mapped the image's libraries (an exec'd test
# program that could not be killed), so the unmount failed "Resource busy". The flag was already
# removed, and the core that came back ran the Android 6 framework WITHOUT the injector:
# SystemUI and system_server died in drawableStateChanged, twice, and the runtime stayed down
# until the flag was put back by hand. A mounted image with the flag is the armed state, and it
# works; a mounted image without it never does.
disarm_quiet() {
    rm -f $READY $COREDOWN $CORELAST
    syscards off   # batch498
    pmcards off    # batch500
    [ -f $RD/dex-inject.on ] && mounted && odex_keep /data   # batch485: the patched core's odexes, before the stock core runs
    core_stop
    mounted && umount $SYS
    if mounted; then hist core "could not unmount the runtime (busy) -- it stays armed"; : > $RD/dex-inject.on
    else rm -f $RD/dex-inject.on; loop_down ndov; fi
    core_start_data || { hist core "the core did not come back after disarm (procs $(cnt), $(mounted && echo "still armed" || echo stock))"; diag "disarm: core start"; }
    core_wait 30
}
disarm() {
    mounted || { say "not armed"; return 0; }
    disarm_quiet
    mounted && die "could not unmount the runtime (busy) -- a restart will clear it"
    say "stock Android runtime restored (android procs: $(cnt))"
}

# A BB10 notification, posted the way btool posts "the device has been successfully rooted".
# The patched runtime only takes over a minute or two after the root notification (see `boot`),
# and an Android app opened before that runs on the stock runtime and is closed by the switch --
# so say when it is live, and say so too when this boot falls back to stock.
# $3 = the sys.service event type; default alertuib (no settings object of its own -> the category's: sound,
# vibrate, LED, toast as the phone's notification settings say). "uib" = evt.uib.sys.service, a stock settings object
# with sound::off vibrate::off display::off badge::off: a silent Hub item whatever the volume (r344, corewatch).
notify() {
    print "msg::Notify\ndat:json:{\"Title\":\"$1\",\"Subtitle\":\"$2\",\"Type\":\"${3:-alertuib}\",\"AppId\":\"sys.service\",\"ItemId\":\"newdroid`date -t`\"}" >> /pps/system/notify/control 2>/dev/null
}

# A working runtime: the core up, and one zygote, carrying the injected classes, that stays the same
# zygote for 20 s. Polled: this used to be two fixed 30 s sleeps, a full minute of every restart
# before Android apps could install. A broken runtime crashes the zygote within seconds of its first
# fork, and init then starts a new one -- a new pid, so the 20 s start over. Bounded: 2 minutes.
healthy() {
    hz=; hs=0; hn=0; ht=$SECONDS
    # every listed class must have been defined; the count comes from the list, not a constant
    # (a hard-coded 573 failed every arm once the list grew to 574 -> boots fell back to stock)
    hc=$(grep -c . $SYS/framework/newdroid-classes.txt 2>/dev/null)
    while [ $hn -lt 40 ]; do
        z=$(zyg)
        if [ -n "$z" ] && [ "$z" = "$hz" ] && [ "$(cnt)" -ge 10 ] && \
           grep -q "pid $z\] === dex-inject done: defined=$hc/$hc" /tmp/dexinject.log 2>/dev/null; then
            # The 20 s are measured, not counted. Counting 3 s per poll ignored what a poll itself
            # costs on a busy boot (~2 s), so "20 s" took 39-40 s (Q5, 2026-11-22, two boots).
            # Kill switch: $RD/nd-nofasthealthy.
            if [ -f $RD/nd-nofasthealthy ]; then hs=$((hs + 3)); else hs=$((SECONDS - ht)); fi
            [ $hs -ge 20 ] && return 0
        else hs=0; ht=$SECONDS; fi
        hz=$z; sleep 3; hn=$((hn + 1))
    done
    return 1
}

# batch498: bundled Android system apps (Gallery, Movie Studio) get a BB10 card of their own.
# BB10 shows Android only in a card, and the navigator starts one only for an entry in its applications object;
# the installer writes those for installed apps, never for /system/app ones, so nothing could bring them to the
# front (batch497). An entry appended here is taken by the navigator as an installed Qnx/Android app (own name,
# own icon, on the home screen), and the runtime maps the package to its URL, so am start / system intents get
# that card. One `>>` echo per entry (a `>` would wipe the object; reads of the PPS file only via cat).
# The navigator rebuilds the object from the installer at every restart, so the entries never outlive a boot:
# settle adds them, disarm removes them. services.jar NdSysCard answers isInstalled for the "<pkg>.ndsysCard"
# dname, so a launch from the home-screen icon works too. Kill switch: /data/system/nd-nosyscards or
# $RD/nd-nosyscards (entries then removed).
SCN=/pps/system/navigator/applications/applications; SCSUF=.ndsysCard
syscards() {
    sc_s=/dev/shmem/nd-navapps.$$
    cat $SCN > $sc_s 2>/dev/null || { rm -f $sc_s; return 0; }
    if [ "${1:-}" = off ] || [ -f $RD/nd-nosyscards ] || [ -f /data/system/nd-nosyscards ] || ! mounted || [ ! -f $SYS/etc/nd-syscards.txt ]; then
        sed -n "s/^\([A-Za-z0-9_.]*$SCSUF\)::.*/\1/p" $sc_s | while read sc_d; do
            echo "-$sc_d" >> $SCN && hist syscards "removed $sc_d"; done
        rm -f $sc_s; return 0
    fi
    sc_n=0
    while IFS='|' read sc_p sc_a sc_l sc_i; do
        case "$sc_p" in ''|'#'*|*[!A-Za-z0-9_.]*) continue;; esac
        sc_d=$sc_p$SCSUF
        sc_e="$sc_d::../sys.android.gYABgKAOw1czN6neiAT72SGO.ns/native/system/nd-syscards/$sc_i,$sc_l,,,,,,,,qnx/android,android://$sc_p?activity-name=$sc_a,,,1"
        sc_ok=1
        grep -q "^$sc_p " /data/system/packages.list 2>/dev/null || sc_ok=0          # not installed (or uninstalled)
        grep -v "^$sc_d::" $sc_s | grep -F -q "android://$sc_p?" && sc_ok=0          # a real BB10 app has it
        [ -f $SYS/nd-syscards/$sc_i ] || sc_ok=0
        if [ $sc_ok = 0 ]; then
            grep -q "^$sc_d::" $sc_s && { echo "-$sc_d" >> $SCN; hist syscards "removed $sc_d"; }
            continue
        fi
        grep -F -x -q "$sc_e" $sc_s && continue                                      # there already this boot
        echo "$sc_e" >> $SCN && sc_n=$((sc_n + 1))
    done < $SYS/etc/nd-syscards.txt
    rm -f $sc_s; [ $sc_n -gt 0 ] && hist syscards "added $sc_n"
    return 0
}

# SLOT-FREE ANDROID INSTALLS (batch500). bar-install makes every Android app a BB10 DEVELOPER install
# (extras source::apk,source::developer), and BB10 allows 100 of those for the life of the device: removed
# apps keep their record in /pps/system/installer/removedapps, so slots never come back ("upd 532 all 100
# development slots are already in use", Q5 .126, 2026-12-08).
# MEASURED (Classic .104, r335, 2026-12-09): an APK installed by Android's own PackageManager (`pm install`
# in the runtime) is registered with BB10 by the runtime's stock QNXInstallerService ("Embedded Apk2Bar" ->
# sud): a real BB10 app (/apps/<pkg>.andr<id>, its own card + icon, authman defapp under that dname, caps
# from the manifest incl. access_shared/access_internet/post_notification, Hub notification settings) whose
# registeredapps record reads `source::apk,client::android` -- NOT source::developer. That is BB10's own
# sideload path (Amazon Appstore apps have the same record), so `pmapp install <apk>` (and the store spool,
# with $RD/nd-spool-pm) install through it.
# Fallback, when the runtime does not register the app with BB10 (the embedded Apk2Bar refuses it): the
# batch498 mechanism -- pmcards appends a navigator entry "<pkg>.ndpmCard", label + icon from the APK
# (services.jar NdPmCard tool), and NdSysCard answers isInstalled for that dname. Registry:
# /data/system/nd-pmcards/<pkg>.card ("pkg|activity|label") + <pkg>.png (the icon path in the entry is relative
# to /apps/<dname>/, which QNX resolves lexically). It survives reboots; the entries do not (the navigator
# rebuilds its object from the installer), so settle re-asserts them after syscards. A registry entry is
# dropped as soon as BB10 has an app for the package. `pmcards discover` also registers Android-only packages
# in /data/app that neither BB10 nor this registry knows (not run by default). Kill switch:
# /data/system/nd-nopmcards or $RD/nd-nopmcards (pmapp refuses, entries removed; the apps stay installed).
PMC=/data/system/nd-pmcards; PMSUF=.ndpmCard
pmc_off() { [ -f $RD/nd-nopmcards ] || [ -f /data/system/nd-nopmcards ]; }
# pmc_rm <pkg> <ext...>: drop registry files of one package (literal dir; a bad name is refused)
pmc_rm() {
    pr_p=$1; shift
    case "$pr_p" in ''|*[!A-Za-z0-9_.]*) return 1;; esac
    for pr_x in "$@"; do rm -f "/data/system/nd-pmcards/$pr_p.$pr_x"; done
}
# pmc_tool <pkg> <png>: one line CARD/NONE/ERR from the services.jar tool, 90 s at most. Killed by its own
# argument (the wrapper's pid is not the VM's).
pmc_tool() {
    pt_o=/dev/shmem/nd-pmc.$$.out; rm -f /dev/shmem/nd-pmc.$$.out
    ( CLASSPATH=${PMC_JAR:-/system/framework/services.jar} $AR/scripts/android-player-cmd.sh app_process /system/bin \
        com.android.server.pm.NdPmCard "$1" "$2" </dev/null > $pt_o 2>/dev/null ) &
    pt_w=$!; pt_n=0
    while kill -0 $pt_w 2>/dev/null && [ $pt_n -lt 90 ]; do sleep 1; pt_n=$((pt_n + 1)); done
    if kill -0 $pt_w 2>/dev/null; then
        pidin -F "%a %A" 2>/dev/null | grep "[N]dPmCard $1 " | while read pt_p pt_r; do kill -9 $pt_p 2>/dev/null; done
        echo "ERR timed out"
    else grep -E '^(CARD|NONE|ERR) ' $pt_o 2>/dev/null | sed -n 1p; fi
    rm -f /dev/shmem/nd-pmc.$$.out
}
# pmc_make <pkg>: (re)write the registry files of one package. 0 = it has a card spec now.
pmc_make() {
    [ -d /data/dalvik-cache ] || return 1
    case "$1" in ''|*[!A-Za-z0-9_.]*) return 1;; esac
    [ -d $PMC ] || { mkdir -p $PMC && chown android_system:android_system $PMC; chmod 755 $PMC; }
    pm_png=/dev/shmem/nd-pmc.$$.png; rm -f /dev/shmem/nd-pmc.$$.png
    pm_l=$(pmc_tool "$1" $pm_png)
    case "$pm_l" in
    "CARD $1|"*)
        [ -s $pm_png ] || { hist pmcards "$1: no icon written"; return 1; }
        cat $pm_png > $PMC/$1.png && echo "${pm_l#CARD }" > $PMC/$1.card || { rm -f /dev/shmem/nd-pmc.$$.png; return 1; }
        chmod 644 $PMC/$1.png $PMC/$1.card; pmc_rm "$1" none; rm -f /dev/shmem/nd-pmc.$$.png
        hist pmcards "card for $1: ${pm_l#CARD }"; return 0 ;;
    "NONE "*) echo "${pm_l#NONE }" > $PMC/$1.none; pmc_rm "$1" card png; rm -f /dev/shmem/nd-pmc.$$.png
        hist pmcards "no card for $1: ${pm_l#NONE }"; return 1 ;;
    *) hist pmcards "card for $1 failed: ${pm_l:-no output}"; rm -f /dev/shmem/nd-pmc.$$.png; return 1 ;;
    esac
}
# pmcards [off|discover]
pmcards() {
    pc_s=/dev/shmem/nd-navapps-pm.$$
    cat $SCN > $pc_s 2>/dev/null || { rm -f /dev/shmem/nd-navapps-pm.$$; return 0; }
    if [ "${1:-}" = off ] || pmc_off || ! mounted || [ ! -d /data/dalvik-cache ]; then
        # core down: /data (registry and icons) is gone, so the entries go too; settle puts them back
        sed -n "s/^\([A-Za-z0-9_.]*$PMSUF\)::.*/\1/p" $pc_s | while read pc_d; do
            echo "-$pc_d" >> $SCN && hist pmcards "removed $pc_d"; done
        rm -f /dev/shmem/nd-navapps-pm.$$; return 0
    fi
    if [ "${1:-}" = discover ]; then
        for pc_f in /data/app/*.apk; do
            [ -f "$pc_f" ] || continue
            pc_p=${pc_f##*/}; pc_p=${pc_p%-[0-9]*.apk}
            case "$pc_p" in ''|*[!A-Za-z0-9_.]*) continue;; esac
            [ -f $PMC/$pc_p.card ] || [ -f $PMC/$pc_p.none ] && continue
            grep -F -q "android://$pc_p?" $pc_s && continue                         # a BB10 app
            ls -d /apps/$pc_p.* >/dev/null 2>&1 && continue
            pmc_make "$pc_p"
        done
    fi
    pc_n=0; pc_rmd=
    for pc_c in $PMC/*.card; do
        [ -f "$pc_c" ] || continue
        IFS='|' read -r pc_p pc_a pc_l < "$pc_c"
        case "$pc_p" in ''|*[!A-Za-z0-9_.]*) continue;; esac
        case "$pc_a" in ''|*[!A-Za-z0-9_.\$]*) continue;; esac
        pc_d=$pc_p$PMSUF
        pc_e="$pc_d::../../data/system/nd-pmcards/$pc_p.png,$pc_l,,,,,,,,qnx/android,android://$pc_p?activity-name=$pc_a,,,1"
        pc_ok=1
        if ! grep -q "^$pc_p " /data/system/packages.list 2>/dev/null; then          # uninstalled behind our back
            pc_ok=0; pmc_rm "$pc_p" card png; hist pmcards "$pc_p is not installed -- registry entry dropped"
        elif grep -v "^$pc_d::" $pc_s | grep -F -q "android://$pc_p?" || ls -d /apps/$pc_p.* >/dev/null 2>&1; then
            pc_ok=0; pmc_rm "$pc_p" card png; hist pmcards "$pc_p is a BB10 app now -- registry entry dropped"
        fi
        [ -f $PMC/$pc_p.png ] || pc_ok=0
        if [ $pc_ok = 0 ]; then
            grep -q "^$pc_d::" $pc_s && { echo "-$pc_d" >> $SCN; hist pmcards "removed $pc_d"; pc_rmd="$pc_rmd $pc_d "; }
            continue
        fi
        grep -F -x -q "$pc_e" $pc_s && continue
        echo "$pc_e" >> $SCN && pc_n=$((pc_n + 1))
    done
    # entries whose registry file is gone (pmapp uninstall, or removed by hand)
    sed -n "s/^\([A-Za-z0-9_.]*\)$PMSUF::.*/\1/p" $pc_s | while read pc_p; do
        case "$pc_rmd" in *" $pc_p$PMSUF "*) continue;; esac
        [ -f $PMC/$pc_p.card ] || { echo "-$pc_p$PMSUF" >> $SCN; hist pmcards "removed $pc_p$PMSUF"; }
    done
    rm -f /dev/shmem/nd-navapps-pm.$$; [ $pc_n -gt 0 ] && hist pmcards "added $pc_n"
    return 0
}
# live (not zombie) processes of one QNX uid: a zombie left by an earlier close counts in pidin -F %U
pmc_live() { pidin -F "%U %N" 2>/dev/null | grep -E "^ *$1 " | grep -v -c "(Zombie)"; }
# pmc_close <pkg> <dname>: close the app's card through the navigator, if the app runs, and wait until its process is
# gone. A card is never killed behind the navigator's back (that wedges its launch queue).
pmc_close() {
    pk_u=$(grep "^$1 " /data/system/packages.list 2>/dev/null | { read a b c; echo $b; })
    case "$pk_u" in ''|*[!0-9]*) return 0;; esac
    pk_q=$((pk_u * 10000 + 1000))
    [ "$(pmc_live $pk_q)" = 0 ] && return 0
    print "msg::terminateApp\ndat::${2:-$1$PMSUF}" > /dev/shmem/nd-pmc-nav.$$; chmod 644 /dev/shmem/nd-pmc-nav.$$
    cat /dev/shmem/nd-pmc-nav.$$ >> /pps/system/navigator/control 2>/dev/null || \
        echo "echo 'cat /dev/shmem/nd-pmc-nav.$$ >> /pps/system/navigator/control' | /base/bin/g_nto" | /base/bin/__devuser
    pk_n=0
    while [ "$(pmc_live $pk_q)" != 0 ] && [ $pk_n -lt 45 ]; do sleep 1; pk_n=$((pk_n + 1)); done
    rm -f /dev/shmem/nd-pmc-nav.$$
    # still running = a background process with no card; Android's own stop (pm replaces/removes it) is right then
    return 0
}
# pmc_bb10 <pkg>: the BB10 dname of the package, if BB10 has an app for it
pmc_bb10() { ls -d /apps/$1.* 2>/dev/null | sed -n 's,^/apps/,,p' | sed -n 1p; }
# pmc_linkcopy <pkg> <dname> [ref]: batch503 -- stop storing a slot-free app's APK twice.
# Apk2Bar (the runtime's QNXInstallerService) packs the APK into the BB10 app, and sud keeps it at
# /apps/<dname>/android/<pkg>.apk for as long as the app is installed, next to the /data/app copy the
# runtime runs: Fennec 143 took 105 MB twice, Fennec 68 54 MB (Classic, 2026-12-09). The /apps copy cannot
# simply go: every home-screen launch asks the installer isInstalled(), which is isNativeInstalled() -- the
# SHA1 of THAT file against /data/install/<dname>.SHA1 -- and "Missing apk" makes the launcher
# re-run the install (which then fails for want of the file). Both copies hold the same bytes (pm and
# Apk2Bar were given the same APK), and /apps and /data are one qnx6 filesystem, so the /apps name becomes a
# HARD LINK to the /data/app file: one copy on disk, the digest still matches, the launch still passes.
# Only after the install marker exists (newer than [ref]) and only when the two cksums are equal. sud's
# uninstall removes /apps/<dname> whole and pm removes /data/app, so the bytes go with the last name. An
# update gets a fresh /apps copy from sud (and a new /data/app file): pmapp links it again, `pmapp tidy`
# does the same for apps updated outside pmapp.
# batch513 [pre-inode]: an UPDATE (pmapp passes the inode the /apps APK had before `pm install -r`). MEASURED (Q5,
# r340, probe APK): an update with new bytes gets a new marker together with sud's new /apps copy (3 s); a
# reinstall of the SAME bytes (a package release whose APK did not change, batch512's Total Commander r90->r91)
# also gets a new /apps copy from sud (~4 s after pm) but NO new marker -- the old one still holds the right
# digest -- so waiting for the marker cost the full 120 s every time. For an update it is also enough that the
# /apps name holds a NEW inode (sud replaced the copy) with the bytes of the new /data/app file, seen on two polls
# in a row (sud is done with it); then the old marker matches as well, and the copy is linked at once.
pmc_linkcopy() {
    case "$2" in $1.andr*) ;; *) return 1 ;; esac
    pd_m=/data/install/$(echo "$2" | sed 's/-/./g').SHA1; pd_n=0; pd_w=${PMC_WAIT:-120}   # named after the app dir
    [ -n "${PD_NOWAIT:-}" ] && pd_w=0
    pd_i0=${4:-}; pd_ci=; pd_up=
    while [ $pd_n -lt $pd_w ]; do
        [ -f $pd_m ] && { [ -z "${3:-}" ] || [ $pd_m -nt $3 ]; } && break
        if [ -n "$pd_i0" ]; then
            pd_a=$(ls /apps/$2/android/*.apk 2>/dev/null | sed -n 1p)
            pd_i=$(ls -i "$pd_a" 2>/dev/null | awk '{print $1}')
            if [ -n "$pd_i" ] && [ "$pd_i" != "$pd_i0" ]; then
                [ "$pd_i" = "$pd_ci" ] && { pd_up=1; break; }   # the same new copy on two polls: sud is done
                pd_c=$(cksum < "$pd_a" 2>/dev/null)
                for pd_s in /data/app/$1-*.apk; do
                    [ -f "$pd_s" ] && [ -n "$pd_c" ] && [ "$(cksum < "$pd_s" 2>/dev/null)" = "$pd_c" ] && pd_ci=$pd_i
                done
            fi
        fi
        sleep 2; pd_n=$((pd_n + 2))
    done
    if [ -n "$pd_up" ]; then
        hist pmapp "$1: update -- BB10 replaced its APK copy after ${pd_n}s with no new install marker (same APK bytes: the old digest matches)"
    elif ! { [ -f $pd_m ] && { [ -z "${3:-}" ] || [ $pd_m -nt $3 ]; }; }; then
        hist pmapp "$1: kept BB10's APK copy (no install marker after ${pd_n}s)"; return 1
    fi
    pmc_linkone $1 $2
}
# pmc_linkone <pkg> <dname>: the link step of pmc_linkcopy (r345: also after a spool install, see the bar-install path).
# Each BB10 copy whose bytes equal a /data/app copy becomes a hard link to it: linked to a temp name first, then
# renamed over the copy (one atomic step); the copy is never unlinked first, and a copy that cannot be replaced is
# left as it is. rc 0 = one file now.
pmc_linkone() {
    pd_r=1
    for pd_f in /apps/$2/android/*.apk; do
        [ -f "$pd_f" ] || continue
        pd_c=$(cksum < "$pd_f" 2>/dev/null)
        for pd_s in /data/app/$1-*.apk; do
            [ -f "$pd_s" ] || continue
            [ "$(ls -i "$pd_s" | awk '{print $1}')" = "$(ls -i "$pd_f" | awk '{print $1}')" ] && { pd_r=0; break; }   # already one file
            [ -n "$pd_c" ] && [ "$(cksum < "$pd_s" 2>/dev/null)" = "$pd_c" ] || continue
            rm -f "$pd_f.ndlink"
            if ln "$pd_s" "$pd_f.ndlink" 2>/dev/null && mv -f "$pd_f.ndlink" "$pd_f"; then
                hist pmapp "$1: $pd_f is now a link to $pd_s ($(echo $pd_c | awk '{print $2}') bytes stored once)"; pd_r=0
            else
                rm -f "$pd_f.ndlink"; hist pmapp "$1: could not link $pd_f to $pd_s -- copy kept"
            fi
            break
        done
    done
    return $pd_r
}
# batch524: pa_stage <apk>: put the APK where pm and bar-install (run as root) can read it, WITHOUT a second full
# copy on disk where that is possible. Sets pa_sd (what the caller removes: a stage dir of its own, or the RAM file), pa_t (the
# staged file), pa_how, or pa_why on failure. Before, the CLI copied the APK into /data/local/tmp and pmapp copied that again,
# so a 64 MB APK needed ~190 MB of staging on top of the install itself and failed INSUFFICIENT_STORAGE at 438 MB
# free (Q5, batch521). In order:
#  1. a hard link in /data/local/tmp: no bytes copied. The apk tree, rootdata and /data are one filesystem
#     (/dev/emmc/user0). Only for a file anyone can read: pm reads it as an Android uid, and a chmod on the link
#     would change the original's mode.
#  2. a copy in RAM, when it fits with PA_RAM_KEEP MB of free memory to spare (default 300). /dev/shmem has no hard
#     links and no subdirectories (mkdir "works" but nothing can be created inside), so this one is a flat file and
#     pa_sd is the file itself. Checked byte for byte: a RAM file that runs out of memory can come back short.
#  3. a copy in /data/local/tmp, as before (other filesystem, unreadable file and no room in RAM).
# The source itself is never moved, renamed or chmod'ed.
pa_stage() {
    pa_sd=; pa_t=; pa_how=; pa_why=
    pg_z=$(ls -l "$1" 2>/dev/null | awk '{print $5}'); case "$pg_z" in ''|*[!0-9]*) pa_why="cannot read $1"; return 1 ;; esac
    [ -h "$1" ] || case "$(ls -l "$1" 2>/dev/null)" in ???????r*)
        pa_sd=/data/local/tmp/nd-pmapp.$$; rm -rf $pa_sd
        if mkdir $pa_sd 2>/dev/null && chmod 755 $pa_sd && ln "$1" $pa_sd/in.apk 2>/dev/null; then
            pa_t=$pa_sd/in.apk; pa_how=link; return 0
        fi
        rm -rf $pa_sd ;;
    esac
    pg_m=$(pidin info 2>/dev/null | sed -n 's/.*FreeMem:\([0-9]*\)MB.*/\1/p' | sed -n 1p)
    if [ -n "$pg_m" ] && [ $(( pg_z / 1048576 + ${PA_RAM_KEEP:-300} )) -lt $pg_m ]; then
        pa_sd=/dev/shmem/nd-pmapp.$$.apk; rm -f $pa_sd     # a flat file: /dev/shmem has no subdirectories
        if ( cat "$1" > $pa_sd ) 2>/dev/null && chmod 644 $pa_sd && [ "$(ck $pa_sd)" = "$(ck "$1")" ]; then
            pa_t=$pa_sd; pa_how=ram; return 0
        fi
        rm -f $pa_sd; hist pmapp "staging ${1##*/} in RAM failed ($pg_m MB free memory) -- copying it on disk"
    fi
    pa_sd=/data/local/tmp/nd-pmapp.$$; rm -rf $pa_sd
    if [ -d /data/local/tmp ] && mkdir $pa_sd 2>/dev/null && chmod 755 $pa_sd && cat "$1" > $pa_sd/in.apk 2>/dev/null &&
       chmod 644 $pa_sd/in.apk && [ "$(ck $pa_sd/in.apk)" = "$(ck "$1")" ]; then
        pa_t=$pa_sd/in.apk; pa_how=copy; hist pmapp "staged a copy of ${1##*/} ($((pg_z / 1048576)) MB) on disk"; return 0
    fi
    rm -rf $pa_sd; pa_sd=; pa_why="storage full? $((pg_z / 1048576)) MB needed"; return 1
}
# pmapp install <apk> | uninstall <pkg>: the slot-free install path. Prints one result line; rc 0 = done.
# batch501: `install` also takes a split set (a dir of APKs, or .apks/.xapk/.apkm/.zip). This runtime's
# package manager is 4.3's: it takes ONE APK (`pm install-create` does not exist here), so the base goes in
# through `pm install` as above (BB10 registers it: source::apk, no developer slot) and bar-install >= 4.19
# `--splits-only` then places the ABI split's libraries and the merged screen/language resources exactly as
# its own `--apks` install does (/data/app-lib/<pkg>-N, /data/app-splits/<pkg>/). The "pending" marker goes
# in before the base, so a first start in between waits for the splits (NdSplits) instead of caching none.
# MEASURED (Classic .104, r335, 2026-12-09): YouTube 17.34.36 (base + armeabi_v7a + xhdpi + en) -> BB10 app
# com.google.android.youtube.andr..., source::apk,client::android, 6 s after pm; 17 libs + merged.apk placed.
# Only for packages that are not BB10 developer installs: an app bar-install put there (dname <pkg>.test...)
# is updated/removed through BB10 -- a second registration of the same package under the Apk2Bar dname
# (<pkg>.andr...) would be a second uid binding and a second card.
pmapp() {
    [ -f $READY ] && [ -d /data/dalvik-cache ] || { echo "FAILED Android 6 is not running"; return 1; }
    pmc_off && { echo "FAILED slot-free installs are switched off (nd-nopmcards)"; return 1; }
    PCMD=$AR/scripts/android-player-cmd.sh
    case "${1:-}" in
    install)
        pa_f=${2:-}; pa_set=
        bi_ready || { echo "FAILED bar-install (APK reader) is not installed"; return 1; }
        case "$pa_f" in *.apks|*.xapk|*.apkm|*.zip)
            [ -f "$pa_f" ] || { echo "FAILED no such file: $pa_f"; return 1; }
            pa_set=$RD/bar-tmp/pmapp-set.$$; rm -rf $pa_set; mkdir -p $pa_set
            ( cd $pa_set && unzip -o -q -j "$pa_f" '*.apk' ) 2>/dev/null
            ;;
        esac
        if [ -n "$pa_set" ] || [ -d "$pa_f" ]; then
            [ -n "$pa_set" ] || pa_set=$pa_f
            pmapp_set "$pa_set"; pa_r=$?
            case "$pa_set" in $RD/bar-tmp/pmapp-set.*) rm -rf "$pa_set" ;; esac
            return $pa_r
        fi
        [ -f "$pa_f" ] || { echo "FAILED no such file: $pa_f"; return 1; }
        # batch524: staged without a second copy on disk where possible (pa_stage); the stage dir goes in every case
        pa_stage "$pa_f" || { echo "FAILED could not stage the APK ($pa_why)"; return 1; }
        pmapp_apk; pa_r=$?
        rm -rf "$pa_sd"
        return $pa_r ;;
    uninstall)
        pa_p=${2:-}; case "$pa_p" in ''|*[!A-Za-z0-9_.]*) echo "FAILED bad package name"; return 1;; esac
        pa_d=$(pmc_bb10 $pa_p)
        case "$pa_d" in ''|$pa_p.andr*) ;; *) echo "FAILED $pa_p is a BlackBerry developer install ($pa_d) -- remove it there"; return 1;; esac
        grep -q "^$pa_p " /data/system/packages.list || { pmc_rm "$pa_p" card png none; pmcards; echo "FAILED $pa_p is not installed"; return 1; }
        pmc_close $pa_p $pa_d
        pa_o=$($PCMD pm uninstall $pa_p </dev/null 2>&1 | grep -v NewdroidServices)
        echo "$pa_o" >> $HIST
        case "$pa_o" in *Success*) ;; *) echo "FAILED $(echo "$pa_o" | sed -n '$p')"; return 1;; esac
        pmc_rm "$pa_p" card png none
        [ -d /data/app-splits/$pa_p ] && rm -rf /data/app-splits/$pa_p   # batch501: a split set's resources
        pmcards
        # the runtime removes the BB10 app on its own as well
        pa_n=0; while [ -n "$pa_d" ] && [ -d /apps/$pa_d ] && [ $pa_n -lt ${PMC_WAIT:-120} ]; do sleep 2; pa_n=$((pa_n + 2)); done
        [ -n "$pa_d" ] && [ -d /apps/$pa_d ] && { hist pmapp "uninstalled $pa_p; BB10 still has $pa_d"; echo "OK uninstalled $pa_p (BlackBerry app $pa_d still registered)"; return 0; }
        hist pmapp "uninstalled $pa_p${pa_d:+ (BB10 app $pa_d removed after ${pa_n}s)}"; echo "OK uninstalled $pa_p"; return 0 ;;
    tidy)
        # batch503: BB10's APK copies of slot-free apps installed before pmapp linked them (or by a plain
        # `pm install`, or updated since): only andr (source::apk) apps whose package Android has and whose
        # install marker exists; a copy whose bytes differ from /data/app is left alone
        pt_n=0; PD_NOWAIT=1
        for pt_f in /apps/*.andr*/android/*.apk; do
            [ -f "$pt_f" ] || continue
            pt_d=${pt_f#/apps/}; pt_d=${pt_d%%/*}; pt_p=${pt_d%.andr*}
            case "${pt_d##*.}" in andr*) ;; *) continue ;; esac   # <pkg>.andr<id>: the id has no dot
            case "$pt_p" in ''|*[!A-Za-z0-9_.]*) continue ;; esac
            grep -q "^$pt_p " /data/system/packages.list || continue
            pmc_linkcopy $pt_p $pt_d && pt_n=$((pt_n + 1))
        done
        PD_NOWAIT=
        echo "OK $pt_n app(s) keep their APK once (BB10's copy is a link to /data/app)"; return 0 ;;
    *) echo "usage: pmapp install <file.apk|split-set dir|.apks|.xapk|.apkm> | uninstall <package> | tidy"; return 2 ;;
    esac
}
# pmapp_apk: the single-APK install of pmapp, on the staged file $pa_t in $pa_sd (pa_stage); $pa_f names it in messages
pmapp_apk() {
    pa_i=$($BI --info "$pa_t" 2>/dev/null)
    pa_p=$(echo "$pa_i" | sed -n 's/^PACKAGE //p'); pa_v=$(echo "$pa_i" | sed -n 's/^VERSIONNAME //p')
    case "$pa_p" in ''|*[!A-Za-z0-9_.]*) echo "FAILED not an APK: $pa_f"; return 1;; esac
    case "$pa_p" in com.google.android.gms|com.android.vending|com.google.android.gsf)
        case "$pa_v" in 0.*) ;; *) echo "FAILED Google Play services cannot run on BlackBerry"; return 1;; esac ;;
    esac
    pa_d=$(pmc_bb10 $pa_p)
    case "$pa_d" in ''|$pa_p.andr*) ;; *) echo "FAILED $pa_p is a BlackBerry developer install ($pa_d) -- update it there"; return 1;; esac
    # named after the package: BB10 keeps the file name in /apps/<dname>/android/ (a rename in the stage dir; in RAM
    # only when no file of that name is there already -- the name is cosmetic, the stage name works as well)
    if [ "$pa_how" = ram ]; then
        [ -e /dev/shmem/$pa_p.apk ] || { mv -f "$pa_t" /dev/shmem/$pa_p.apk && pa_t=/dev/shmem/$pa_p.apk && pa_sd=$pa_t; }
    else
        mv -f "$pa_t" "$pa_sd/$pa_p.apk" || { echo "FAILED could not stage the APK (rename)"; return 1; }
        pa_t=$pa_sd/$pa_p.apk
    fi
    pmc_close $pa_p $pa_d
    # a split set: mark it pending BEFORE the base becomes launchable (bar-install 4.18's rule)
    [ -n "${PA_SPLITS:-}" ] && { mkdir -p /data/app-splits/$pa_p && chmod 755 /data/app-splits /data/app-splits/$pa_p &&
        date > /data/app-splits/$pa_p/pending && chmod 644 /data/app-splits/$pa_p/pending; }
    pa_ref=/dev/shmem/nd-pmapp-ref.$$; date > $pa_ref
    # batch513: an update (BB10 has the app already): the inode of its /apps APK copy now, for pmc_linkcopy
    pa_i0=; pa_a0=; [ -n "$pa_d" ] && pa_a0=$(ls /apps/$pa_d/android/*.apk 2>/dev/null | sed -n 1p)
    [ -n "$pa_a0" ] && pa_i0=$(ls -i "$pa_a0" 2>/dev/null | awk '{print $1}')
    pa_o=$($PCMD pm install -r $pa_t </dev/null 2>&1 | grep -v NewdroidServices)
    echo "$pa_o" >> $HIST
    case "$pa_o" in *Success*) ;; *)
        [ -n "${PA_SPLITS:-}" ] && { rm -f /data/app-splits/$pa_p/pending; rmdir /data/app-splits/$pa_p 2>/dev/null; }
        rm -f $pa_ref
        echo "FAILED $(echo "$pa_o" | grep -E 'Failure|Error' | sed -n '$p')"; return 1;; esac
    hist pmapp "installed $pa_p $pa_v (Android PackageManager; APK staged by $pa_how)"
    if [ -n "${PA_SPLITS:-}" ]; then
        # bar-install removes the marker last, also when it fails
        pa_so=$($BI --splits-only "$PA_SPLITS" </dev/null 2>&1); pa_sr=$?
        echo "$pa_so" >> $HIST
        if [ $pa_sr != 0 ]; then
            rm -f /data/app-splits/$pa_p/pending; rmdir /data/app-splits/$pa_p 2>/dev/null
            hist pmapp "$pa_p: placing the splits failed"
            echo "FAILED $pa_p is installed, but its splits were not placed: $(echo "$pa_so" | grep -E 'ERROR|exit|not' | sed -n '$p')"; return 1
        fi
        hist pmapp "$pa_p: $(echo "$pa_so" | grep 'Splits placed' | sed -n 1p | sed 's/^ *//')"
    fi
    # the runtime registers it with BB10 on its own (sud, source::apk) ~5-30 s later: wait for the card
    pa_n=0
    while [ $pa_n -lt ${PMC_WAIT:-120} ]; do
        pa_d=$(pmc_bb10 $pa_p)
        [ -n "$pa_d" ] && cat $SCN 2>/dev/null | grep -q "^$pa_d::" && break
        sleep 2; pa_n=$((pa_n + 2))
    done
    if [ -n "$pa_d" ] && cat $SCN 2>/dev/null | grep -q "^$pa_d::"; then
        pmc_rm $pa_p card png none; pmcards
        hist pmapp "$pa_p registered by BB10 as $pa_d after ${pa_n}s"
        pmc_linkcopy $pa_p $pa_d $pa_ref $pa_i0; rm -f $pa_ref
        echo "OK installed $pa_p (BlackBerry app $pa_d)"; return 0
    fi
    rm -f $pa_ref
    hist pmapp "$pa_p: no BB10 registration after ${pa_n}s -- fallback card"
    if pmc_make $pa_p; then pmcards; echo "OK installed $pa_p (fallback card: $pa_p$PMSUF)"
    else pmcards; echo "OK installed $pa_p (no card: $(cat $PMC/$pa_p.none 2>/dev/null || echo see history))"; fi
    return 0
}
# bi_splits_ok: bar-install knows --splits-only (4.19+)
bi_splits_ok() {
    case "$($BI --version 2>/dev/null)" in
    "bar-install 4."1[0-8]|"bar-install 4."[0-9]|"bar-install "[0-3].*|"") return 1 ;;
    esac
    return 0
}
# pmapp_set <dir>: a split set through pmapp -- the base APK via pm, then the splits via bar-install --splits-only.
pmapp_set() {
    ps_d=$1; ps_b=; ps_n=0; ps_p=
    # bar-install 4.19 or newer (--splits-only); older ones would install the base AGAIN as a developer install
    bi_splits_ok || { echo "FAILED split sets need bar-install 4.19 or newer (--splits-only)"; return 1; }
    for ps_f in "$ps_d"/*.apk; do
        [ -f "$ps_f" ] || continue
        ps_i=$($BI --info "$ps_f" 2>/dev/null)
        ps_q=$(echo "$ps_i" | sed -n 's/^PACKAGE //p')
        case "$ps_q" in ''|*[!A-Za-z0-9_.]*) echo "FAILED not an APK: $ps_f"; return 1;; esac
        [ -z "$ps_p" ] || [ "$ps_p" = "$ps_q" ] || { echo "FAILED $ps_f belongs to $ps_q, not $ps_p"; return 1; }
        ps_p=$ps_q; ps_n=$((ps_n + 1))
        [ -n "$(echo "$ps_i" | sed -n 's/^SPLIT //p')" ] && continue
        [ -z "$ps_b" ] || { echo "FAILED two base APKs in $ps_d"; return 1; }
        ps_b=$ps_f
    done
    [ -n "$ps_b" ] || { echo "FAILED no base APK in $ps_d"; return 1; }
    [ $ps_n -gt 1 ] || { pmapp install "$ps_b"; return $?; }
    # set and cleared explicitly: a prefix assignment on a function call is not scoped in every sh
    PA_SPLITS=$ps_d; pmapp install "$ps_b"; ps_r=$?; PA_SPLITS=
    return $ps_r
}

# Mark this boot's runtime ready and install what Android app packages queued while it was not.
app_ssl_isolate() {
    [ -f $RD/nd-no-appssl ] && return 0
    [ -d /data/app-lib ] || return 0
    asi_root=$RD/nd-appssl-cache
    if [ -d "$asi_root" ]; then
        for asi_o in "$asi_root"/*; do
            [ -d "$asi_o" ] || continue
            asi_ob=${asi_o##*/}
            [ -d "/data/app-lib/$asi_ob" ] || rm -rf "$asi_o" 2>/dev/null || true
        done
    fi
    asi_py=/usr/bin/python3.2; asi_ph=/usr
    [ -x /base/usr/bin/python3.2 ] && { asi_py=/base/usr/bin/python3.2; asi_ph=/base/usr; }
    for asi_d in /data/app-lib/*; do
        [ -d "$asi_d" ] || continue
        [ -f "$asi_d/libcrypto.so" ] || [ -f "$asi_d/libssl.so" ] || continue
        asi_b=${asi_d##*/}
        asi_c=$asi_root/$asi_b
        asi_kc=""; [ -f "$asi_d/libcrypto.so" ] && asi_kc=$(ck "$asi_d/libcrypto.so")
        asi_ks=""; [ -f "$asi_d/libssl.so" ] && asi_ks=$(ck "$asi_d/libssl.so")
        asi_k="${asi_kc}|${asi_ks}"
        if [ -f "$asi_c/.stamp" ]; then
            _sk=""; _sf=""; _sc=""
            { IFS= read -r _sk; IFS= read -r _sf; IFS= read -r _sc; } < "$asi_c/.stamp" 2>/dev/null || true
            if [ "$_sk" = "$asi_k" ]; then
                [ "$_sf" = "NONE" ] && continue
                if [ -n "$_sf" ] && [ -f "$asi_d/$_sf" ] && [ "$(ck "$asi_d/$_sf")" = "$_sc" ] \
                   && { [ ! -f "$asi_c/libndcrpt.so" ] || [ -f "$asi_d/libndcrpt.so" ]; } \
                   && { [ ! -f "$asi_c/libnds.so" ] || [ -f "$asi_d/libnds.so" ]; }; then
                    continue
                fi
                asi_ref="$asi_d/libcrypto.so"; [ -f "$asi_ref" ] || asi_ref="$asi_d/libssl.so"
                asi_ug=$(ls -ldn "$asi_ref" 2>/dev/null | awk '{print $3":"$4}')
                asi_pkg=${asi_b%-[0-9]*}
                asi_rc=0
                for asi_f in "$asi_c"/*.so; do
                    [ -f "$asi_f" ] || continue
                    asi_fn=${asi_f##*/}
                    cat "$asi_f" > "$asi_d/$asi_fn.ndtmp" 2>/dev/null \
                        && mv -f "$asi_d/$asi_fn.ndtmp" "$asi_d/$asi_fn" 2>/dev/null \
                        || { rm -f "$asi_d/$asi_fn.ndtmp"; continue; }
                    [ -n "$asi_ug" ] && chown "$asi_ug" "$asi_d/$asi_fn" 2>/dev/null || true
                    chmod 755 "$asi_d/$asi_fn" 2>/dev/null || true
                    [ -f "/data/data/$asi_pkg/cache/.nrelro/$asi_fn" ] && rm -f "/data/data/$asi_pkg/cache/.nrelro/$asi_fn" 2>/dev/null || true
                    [ -f "/data/data/$asi_pkg/app_recovery_lib/$asi_fn" ] && rm -f "/data/data/$asi_pkg/app_recovery_lib/$asi_fn" 2>/dev/null || true
                    asi_rc=$((asi_rc + 1))
                done
                hist appssl "restored $asi_rc isolated OpenSSL libs in $asi_b after PM scan"
                continue
            fi
        fi
        [ -x "$asi_py" ] || continue
        asi_ps=/dev/shmem/nd-appssl.$$.py
        cat > "$asi_ps" <<'NDAPPSSL'
import os, re, shutil, struct, sys, zipfile

libdir = sys.argv[1]
cache_dir = sys.argv[2]
base_name = os.path.basename(libdir)

def write_atomic(path, raw, uid=None, gid=None):
    tmp = path + ".ndtmp"
    f = open(tmp, "wb")
    try:
        f.write(raw)
    finally:
        f.close()
    if uid is not None and gid is not None:
        try:
            os.chown(tmp, uid, gid)
        except OSError:
            pass
    os.chmod(tmp, 0o755)
    os.rename(tmp, path)

def get_dynstr_ranges(data):
    if len(data) < 52 or data[:4] != b"\x7fELF" or data[4] != 1 or data[5] != 1:
        return []
    e_phoff = struct.unpack_from("<I", data, 28)[0]
    e_shoff = struct.unpack_from("<I", data, 32)[0]
    e_phentsize, e_phnum, e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHHHH", data, 42)
    ranges = []
    if e_shoff and e_shnum and e_shstrndx < e_shnum:
        shs = [struct.unpack_from("<10I", data, e_shoff + i * e_shentsize) for i in range(e_shnum)]
        shstr_sh = shs[e_shstrndx]
        shstr = data[shstr_sh[4]:shstr_sh[4] + shstr_sh[5]]
        for sh in shs:
            nm_off = sh[0]
            end = shstr.find(b"\x00", nm_off)
            nm = shstr[nm_off:end] if end != -1 else b""
            if nm == b".dynstr" and sh[4] + sh[5] <= len(data):
                ranges.append((sh[4], sh[4] + sh[5]))
    if ranges:
        return ranges
    loads = []
    dyn_off = dyn_sz = 0
    for i in range(e_phnum):
        p_type, p_off, p_vaddr, p_paddr, p_filesz, p_memsz, p_flags, p_align = struct.unpack_from("<8I", data, e_phoff + i * e_phentsize)
        if p_type == 1:
            loads.append((p_vaddr, p_filesz, p_off))
        elif p_type == 2:
            dyn_off, dyn_sz = p_off, p_filesz
    if dyn_off and dyn_sz:
        strtab_va = strsz = 0
        for off in range(dyn_off, dyn_off + dyn_sz, 8):
            tag, val = struct.unpack_from("<II", data, off)
            if tag == 0:
                break
            elif tag == 5:
                strtab_va = val
            elif tag == 10:
                strsz = val
        if strtab_va and strsz:
            for va, fsz, foff in loads:
                if va <= strtab_va and strtab_va + strsz <= va + fsz:
                    s = foff + (strtab_va - va)
                    ranges.append((s, s + strsz))
                    break
    return ranges

def patch_dynstr(data, repls):
    ranges = get_dynstr_ranges(data)
    if not ranges or not repls:
        return None, 0
    buf = bytearray(data)
    total = 0
    for s, e in ranges:
        sub = buf[s:e]
        changed = False
        for old, new in repls:
            pos = 0
            while True:
                idx = sub.find(old, pos)
                if idx == -1:
                    break
                sub[idx:idx + len(old)] = new
                total += 1
                changed = True
                pos = idx + len(old) - 1
        if changed:
            buf[s:e] = sub
    if total == 0:
        return None, 0
    return bytes(buf), total

pkg_name = re.sub(r"-\d+$", "", base_name)
apk_path = None
xml_path = "/data/system/packages.xml"
if os.path.isfile(xml_path):
    try:
        xml_txt = open(xml_path, "r", errors="ignore").read()
        for m in re.finditer(r"<package\s+[^>]*>", xml_txt):
            tag = m.group(0)
            np_m = re.search(r'nativeLibraryPath="([^"]+)"', tag)
            if np_m and np_m.group(1) == libdir:
                nm_m = re.search(r'name="([^"]+)"', tag)
                cp_m = re.search(r'codePath="([^"]+)"', tag)
                if nm_m:
                    pkg_name = nm_m.group(1)
                if cp_m:
                    cp = cp_m.group(1)
                    if os.path.isfile(cp):
                        apk_path = cp
                    elif os.path.isdir(cp) and os.path.isfile(os.path.join(cp, "base.apk")):
                        apk_path = os.path.join(cp, "base.apk")
                break
    except Exception:
        pass
if not apk_path:
    cand = "/data/app/" + base_name + ".apk"
    if os.path.isfile(cand):
        apk_path = cand

ref_path = os.path.join(libdir, "libcrypto.so")
if not os.path.isfile(ref_path):
    ref_path = os.path.join(libdir, "libssl.so")
st = os.stat(ref_path)
uid, gid = st.st_uid, st.st_gid

if apk_path and os.path.isfile(apk_path):
    try:
        zf = zipfile.ZipFile(apk_path, "r")
        try:
            names = zf.namelist()
            prefix = "lib/armeabi-v7a/"
            if not any(n.startswith(prefix) for n in names):
                prefix = "lib/armeabi/"
            apk_sos = {}
            for n in names:
                if n.startswith(prefix) and n.endswith(".so"):
                    bn = os.path.basename(n)
                    if bn:
                        apk_sos[bn] = n
            if apk_sos:
                cur_sos = [f for f in os.listdir(libdir) if f.endswith(".so")]
                has_extra = any(f not in apk_sos for f in cur_sos)
                if has_extra:
                    for bn, zname in apk_sos.items():
                        write_atomic(os.path.join(libdir, bn), zf.read(zname), uid, gid)
        finally:
            zf.close()
    except Exception:
        pass

has_crypto = os.path.isfile(os.path.join(libdir, "libcrypto.so"))
has_ssl = os.path.isfile(os.path.join(libdir, "libssl.so"))
repls = []
if has_crypto:
    repls.append((b"\x00libcrypto.so\x00", b"\x00libndcrpt.so\x00"))
if has_ssl:
    repls.append((b"\x00libssl.so\x00", b"\x00libnds.so\x00"))

if os.path.exists(cache_dir):
    shutil.rmtree(cache_dir)
os.makedirs(cache_dir)
os.chmod(cache_dir, 0o755)

patched = []
consumers = []
for fn in sorted(os.listdir(libdir)):
    if not fn.endswith(".so") or fn in ("libndcrpt.so", "libnds.so"):
        continue
    full = os.path.join(libdir, fn)
    if not os.path.isfile(full):
        continue
    raw = open(full, "rb").read()
    res, cnt = patch_dynstr(raw, repls)
    if res is None:
        continue
    if fn == "libcrypto.so":
        out_name = "libndcrpt.so"
    elif fn == "libssl.so":
        out_name = "libnds.so"
    else:
        out_name = fn
        consumers.append(out_name)
    write_atomic(os.path.join(cache_dir, out_name), res)
    write_atomic(os.path.join(libdir, out_name), res, uid, gid)
    patched.append(out_name)

check_target = consumers[0] if consumers else (patched[0] if patched else "NONE")
tf = open(os.path.join(cache_dir, ".check_target"), "w")
tf.write(check_target + "\n")
tf.close()

for sub in (
    os.path.join("/data/data", pkg_name, "cache", ".nrelro"),
    os.path.join("/data/data", pkg_name, "app_recovery_lib"),
):
    if os.path.isdir(sub):
        for fn in patched:
            fp = os.path.join(sub, fn)
            if os.path.isfile(fp):
                try:
                    os.remove(fp)
                except OSError:
                    pass
NDAPPSSL
        /proc/boot/pathtrust "!$asi_ps" >/dev/null 2>&1 || true
        mkdir -p "$asi_root" 2>/dev/null || true
        if PYTHONHOME="$asi_ph" "$asi_py" "$asi_ps" "$asi_d" "$asi_c" >/dev/null 2>&1 && [ -f "$asi_c/.check_target" ]; then
            asi_cf=""; IFS= read -r asi_cf < "$asi_c/.check_target" 2>/dev/null || asi_cf="NONE"
            rm -f "$asi_c/.check_target"
            asi_ck=""
            [ -n "$asi_cf" ] && [ "$asi_cf" != "NONE" ] && [ -f "$asi_c/$asi_cf" ] && asi_ck=$(ck "$asi_c/$asi_cf")
            { echo "$asi_k"; echo "${asi_cf:-NONE}"; echo "$asi_ck"; } > "$asi_c/.stamp"
            [ -n "$asi_cf" ] && [ "$asi_cf" != "NONE" ] && hist appssl "isolated bundled OpenSSL in $asi_b (check: $asi_cf)"
        fi
        rm -f "$asi_ps"
    done
    return 0
}
ready() { /sbin/sysctl -w net.inet6.ip6.v6only=0 >/dev/null 2>&1 || true; app_ssl_isolate; : > /dev/shmem/nd-appssl.mark; date > $READY; chmod 644 $READY; rm -f $COREDOWN; }
# The queue's dir is created by whichever app installed newdroid (Rubus or Term49 -- different users,
# one group), and before r50 only its owner could write it. Root opens it to the group.
state_perms() { [ -d $STATE ] && chmod 2775 $STATE 2>/dev/null; [ -f $QUEUE ] && chmod 664 $QUEUE 2>/dev/null; }
# The real binary, run directly: the apk tree's `bar-install` is a wrapper that hands the command to
# /bin/__devuser, which returns on DISPATCH -- from here it would report every install as done at once.
BI=/accounts/devuser/rootdata/bar-install
# bb10-bar-install puts it there as devuser; on the Q5 that copy had failed (devuser could not read
# the package's file) and nothing said so. Root can repair it from the copy apk keeps.
# bar-install keeps its staging under $RD (bar-stage, bar-tmp) and normally runs as devuser. Run as
# root it leaves those dirs root-owned, and every later install -- Rubus's own self-upgrade included
# -- then fails to stage (Q5, 2026-10-26: Rubus sat at "awaiting navigator kill"). Give them back.
bi_owner() { for bo_ in $RD/bar-stage $RD/bar-tmp; do [ -e $bo_ ] && chown -R devuser:devuser $bo_; done; }   # not $d: callers use it
bi_ready() {
    [ -x $BI ] && return 0
    st=/accounts/1000/shared/misc/apk/var/bar-install-stage
    [ -f $st ] || return 1
    cat $st > $BI && chown devuser:devuser $BI && chmod 755 $BI && hist queue "restored a missing $BI"
    [ -x $BI ]
}
dequeue() { [ -f $QUEUE ] && grep -v -x -F "$1" $QUEUE > $QUEUE.n; cat $QUEUE.n > $QUEUE 2>/dev/null; rm -f $QUEUE.n; }
# The packages are installed, the apps are not: their hooks ran while Android 6 was down (installed
# together with newdroid, or on a boot where it could not start). Each install brings up the
# permissions screen, so say so first. A failure stays queued for the next boot, and is not retried
# in this one -- nobody may be holding the phone, and every attempt waits up to 10 min for a tap.
# A queued install whose permissions screen nobody answered in bar-install's 10 minutes. The screen
# stays up, and accepting it hours later still installs the app (Classic, 2026-10-29: four prompts
# from 05:46-06:17, three accepted at 02:12 the next night, all installed). So this is not a failure:
# wait for it. The installer rewrites the request's result to success when Android is done; any other
# result but the "missing file" it writes when the prompt comes up means the prompt was declined.
# 0 installed, 1 declined, 2 not settled (still waiting after a day, or the request was lost).
REQ=/pps/system/installer/upd/current
await_accept() {   # <android package> <request id> <ref file>
    # Android names its marker after the app dir, where the id's '-' are '.' (bar-install's
    # android_installed has the same rule). Kept as-is, every id with a '-' never matched.
    aa_dn=$(echo "$2" | sed 's/-/./g'); aa_n=0
    while [ $aa_n -lt 8640 ]; do
        [ /data/install/$1.$aa_dn.SHA1 -nt $3 ] && return 0
        aa_r=$(grep "^result::" $REQ/runtimeInstall.$2 2>/dev/null)
        case "$aa_r" in
        *success*) return 0 ;;
        *failure*OSError*"No such file"*|"") ;;
        *subdirectory*) hist queue "$1: $aa_r"; return 2 ;;   # the installer lost the request: retry next boot
        *failure*) hist queue "$1: $aa_r"; return 1 ;;
        esac
        sleep 10; aa_n=$((aa_n + 1))
    done
    return 2
}
# Spare staging copies of Android apps that are installed: BB10's installer keeps postBoot<id> in
# /var/android for good, a full copy of every app (bar-install 4.6 removes its own; this clears the
# ones from before). Only where Android's done marker is NEWER than the dir -- a postBoot staged
# for an update still in progress is newer than the marker of the version being replaced.
drop_postboots() {
    for pb_ in /var/android/postBoot*; do
        [ -d "$pb_" ] || continue
        id_=$(echo "${pb_#/var/android/postBoot}" | sed 's/-/./g')
        for m_ in /data/install/*.$id_.SHA1; do
            [ -f "$m_" ] && [ "$m_" -nt "$pb_" ] || continue
            rm -rf "$pb_" && hist space "removed the spare copy ${pb_##*/}"
            break
        done
    done
}
# r344: BB10's own registration of an Android app stages the APK in /var/android/<ms>_<file>_apk; when that
# registration fails (ENOSPC near the storage floor: Seal/OpenVPN/OM, r342 findings) the 40-64 MB folder is never
# deleted. Remove such a folder only when ALL hold: no installer (sud.py/activator.py) running, nothing in it
# changed for an hour, no installer request names it, Android's packages.xml does not name it, no file in it has a
# second hard link, and no /apps entry links into it. One history line per folder. Kill switch: $RD/nd-novarclean.
# r345 apkheal: BB10's APK copy /apps/<dname>/android/<pkg>.apk is what its launch check hashes; when it is missing,
# every launch fails "Missing apk for <dname>" (Classic, r343: removed by the spool's old cleanup). If BB10's install
# marker for the app exists and Android has the package's APK at /data/app/<pkg>-N.apk, link that back (hard link to a
# temp name, then rename: nothing existing is touched). Kill switch $RD/nd-noapkheal.
apkheal() {
    [ -f $RD/nd-noapkheal ] && return 0
    for ah_a in /apps/*/android; do
        [ -d "$ah_a" ] || continue
        ah_d=${ah_a#/apps/}; ah_d=${ah_d%/android}; ah_p=${ah_d%.*}
        case "$ah_p" in ''|sys.*|*[!A-Za-z0-9_.]*) continue ;; esac
        case "${ah_d##*.}" in ''|*[!A-Za-z0-9_-]*) continue ;; esac
        ls "$ah_a"/*.apk >/dev/null 2>&1 && continue
        [ -f /data/install/$(echo "$ah_d" | sed 's/-/./g').SHA1 ] || continue
        ah_s=$(ls -t /data/app/$ah_p-*.apk 2>/dev/null | sed -n 1p)
        [ -n "$ah_s" ] && [ -f "$ah_s" ] || continue
        ah_t=$ah_a/$ah_p.apk
        rm -f "$ah_t.ndheal"
        if ln "$ah_s" "$ah_t.ndheal" 2>/dev/null && mv -f "$ah_t.ndheal" "$ah_t" 2>/dev/null; then
            hist apkheal "$ah_d: BB10's APK copy was missing -- linked $ah_s back as $ah_t"
        else
            rm -f "$ah_t.ndheal"; hist apkheal "$ah_d: BB10's APK copy is missing and could not be linked back from $ah_s"
        fi
    done
    return 0
}
drop_varstage() {
    [ -f $RD/nd-novarclean ] && return 0
    installer_busy && return 0
    for vs_ in /var/android/[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]_*_apk; do
        [ -d "$vs_" ] && [ ! -L "$vs_" ] || continue
        [ -z "$(find "$vs_" -mmin -60 2>/dev/null)" ] || continue                     # touched within the hour
        vn_=${vs_##*/}
        grep -l -F -- "$vn_" /pps/system/installer/upd/current/* >/dev/null 2>&1 && continue  # a request names it
        grep -q -F -- "$vs_" ${DD:-/data}/system/packages.xml 2>/dev/null && continue  # an Android code path
        ls -lR "$vs_" 2>/dev/null | grep -q '^-[^ ]* *[2-9]' && continue               # a file shared by a hard link
        ls -l /apps/*/ 2>/dev/null | grep -q -F -- "$vs_" && continue                 # an installed app links into it
        installer_busy && return 0
        vk_=$(du -sk "$vs_" 2>/dev/null | sed 's/^ *//; s/[^0-9].*//')
        rm -rf "$vs_" && hist space "removed BB10's leftover staging folder /var/android/$vn_ (${vk_:-?} KB, unchanged for over an hour, no installer running, no app uses it)"
    done
    return 0
}
# batch506: the drain installs a queued single APK slot-free -- through Android's own PackageManager (pmapp: no
# BlackBerry developer slot, no permissions screen) -- and records that next to the APK (<apk>.pmapp = the Android
# package) for the package's update and `apk del` hooks. bar-install stays for an APK whose package asked for
# bar-install flags (<apk>.bar-flags, only "--hidden": microG Companion has no screen of its own), for an app BB10
# has as a developer install (pmapp refuses those: no second registration), and for whatever else pmapp refuses.
# The Android app packages' hooks grep the next line: with it, a queued install needs nobody at the phone.
DRAIN_PMAPP=1
# batch524: pmapp stages the APK itself (pa_stage); the CLI greps the next line and then passes the path unchanged
PMAPP_STAGE=1
# q_flags <apk>: "--hidden" or "" for the bar-install flags the package asked for; "-" = none asked
q_flags() {
    [ -f "$1.bar-flags" ] || { echo -; return 0; }
    case "$(cat "$1.bar-flags" 2>/dev/null)" in --hidden) echo --hidden ;; *) echo ;; esac
}
# q_pmmark <apk> <android package>: the slot-free marker, rewritable by the package's hooks (any app user)
q_pmmark() { echo "$2" > "$1.pmapp" 2>/dev/null && chmod 666 "$1.pmapp" 2>/dev/null; }
# q_have <file>: Android already has the queued APK's package at its version -> dequeued (rc 0). Uses and sets the
# drain's $apk $pkg $apkg $avc; an unreadable file (empty --info) is rc 1 and leaves $apkg/$avc empty.
q_have() {
    ai=$($BI --info "$1" 2>/dev/null); bi_owner
    apkg=$(echo "$ai" | sed -n 's/^PACKAGE //p'); avc=$(echo "$ai" | sed -n 's/^VERSIONCODE //p')
    [ -n "$apkg" ] && [ -n "$avc" ] && grep -q "<package name=\"$apkg\" .*version=\"$avc\"" /data/system/packages.xml 2>/dev/null || return 1
    hist queue "$apk: Android already has $apkg $avc -- done"; dequeue "$pkg $apk"
    case "$(pmc_bb10 $apkg)" in $apkg.andr*) q_pmmark "$apk" $apkg ;; esac
    return 0
}
drain() {
    [ -s $QUEUE ] || return 0
    bi_ready || { hist queue "no bar-install -- $(wc -l < $QUEUE) app(s) left queued"; return 1; }
    D=/dev/shmem/nd-drained.$$; : > $D
    while :; do
        new=0
        cp $QUEUE $D.q 2>/dev/null || break
        while read pkg apk; do
            [ -n "$apk" ] || continue
            grep -q -x -F "$pkg $apk" $D && continue
            echo "$pkg $apk" >> $D; new=1
            [ -f "$apk" ] || { hist queue "$apk is gone (package removed?) -- dropped"; dequeue "$pkg $apk"; continue; }
            name=$(cat "$apk.label" 2>/dev/null); name=${name:-$pkg}
            qf=$(q_flags "$apk")
            if [ "$qf" = - ] && ! pmc_off; then notify "Installing $name" "It appears on the home screen when it is done."
            else notify "Installing $name" "Tap Accept when the phone asks which permissions to allow."; fi
            # b538: the slot-free path gets the package's own APK. pmapp stages it itself (PMAPP_STAGE, pa_stage: a hard
            # link in /data/local/tmp, no bytes copied). Before, the drain first copied it into /dev/shmem and pmapp's
            # pa_stage, which cannot hard-link a RAM file, copied THAT into RAM a second time: 2 x 132 MB of RAM for
            # Bluesky on a Classic with ~560 MB free (that install failed INSTALL_FAILED_CONTAINER_ERROR and fell back to
            # bar-install = a permissions screen; cause of the -18 not confirmed, notes/b538-queue-bigapk.md). Measured
            # on the Q5: r348 "APK staged by ram" with two RAM copies, b538 "staged by link". The shmem copy is now
            # made only for bar-install.
            st=/dev/shmem/nd-q-${apk##*/}; apkg=; avc=
            if [ "$qf" = - ] && ! pmc_off; then
                # Already there? (read in place: a failed read only skips this check; it is repeated on the shmem copy)
                q_have "$apk" && continue
                po=$(pmapp install "$apk" </dev/null 2>&1 | sed -n '$p')
                st=/dev/shmem/nd-q-${apk##*/}   # pmapp's helpers reuse $st (bi_ready): recomputed afterwards
                case "$po" in "OK installed "*)
                    hist queue "installed $apk slot-free: $po"; dequeue "$pkg $apk"
                    pp=${po#OK installed }; q_pmmark "$apk" "${pp%% *}"
                    continue ;;
                esac
                hist queue "$apk: slot-free install not done (${po:-no answer}) -- bar-install"
            fi
            # root cannot read the package's own copy through bar-install (its manifest parse fails on
            # the bars dir); a flat file in shmem works. The overrides travel with it, same names.
            cat "$apk" > $st; chmod 644 $st
            for x in icon.png label; do [ -f "$apk.$x" ] && { cat "$apk.$x" > $st.$x; chmod 644 $st.$x; }; done
            if [ "$(ck $st)" != "$(ck $apk)" ]; then
                hist queue "staging $apk failed (space?)"; rm -f $st $st.icon.png $st.label; continue
            fi
            # Already there? The permissions screen stays up after bar-install stops waiting for it,
            # and accepting it hours later still installs the app (Q5, 2026-10-26: prompt at 04:32,
            # bar-install gave up at 04:43, Accept at 13:13, installed). Do not ask a second time.
            q_have "$st" && { rm -f $st $st.icon.png $st.label; continue; }
            hist queue "installing $apk"
            qf=${qf#-}
            ref=/dev/shmem/nd-qref.${apk##*/}; echo > $ref; id=
            out=$($BI --system $qf --apk $st </dev/null 2>&1); r=$?
            rm -f $st $st.icon.png $st.label; bi_owner
            echo "$out" >> $HIST
            # Only bar-install's own success line counts: it can exit 0 after "ERROR:", and a shell
            # that could not run it at all exits 0 here too (measured: "cannot execute", dequeued).
            case "$out" in *"Installed successfully"*) ;; *) [ $r = 0 ] && r=1 ;; esac
            # Unanswered, in either of bar-install's two words for it: the prompt is still up.
            # Wait for it HERE, before the next app: a second install sent while one waits at its
            # prompt fails at once "install_apk can only be used on a subdirectory" (Classic,
            # 2026-10-29: microG Companion, sent while microG's prompt was up), and one prompt at a
            # time is also what the person at the phone can follow.
            case "$out" in *"Nobody answered"*|*"did not install it"*)
                id=$(echo "$out" | sed -n 's|.*Staging kept at /var/android/current\([^ ]*\) .*|\1|p')
                if [ -n "$apkg" ] && [ -n "$id" ]; then
                    hist queue "$apk: permissions screen not answered yet -- waiting for it"
                    notify "$name is waiting for you" "Tap Accept on its permissions screen to finish installing it."
                    await_accept "$apkg" "$id" "$ref"; r=$?
                    case $r in
                    0) out="Installed successfully"; hist queue "$apkg: permissions accepted later" ;;
                    1) hist queue "$apk: permissions declined -- dropped from the queue"; dequeue "$pkg $apk"; rm -f $ref
                       notify "$name was not installed" "Its permissions were declined. Reinstall it from Rubus to try again."
                       continue ;;
                    esac
                fi ;;
            esac
            if [ $r = 0 ]; then
                hist queue "installed $apk"; dequeue "$pkg $apk"; rm -f $ref
                [ -n "$id" ] && notify "$name installed" "Thanks -- the app is ready."   # only after a wait
            else
                hist queue "$apk failed ($r) -- kept for the next boot"; rm -f $ref
                notify "$name was not installed" "It is tried again after the next restart (or: newdroid queue)."
            fi
        done < $D.q
        [ $new = 1 ] || break
    done
    rm -f $D $D.q
}
# The queue runs as its own job, not inside the boot job: it can wait hours for a permissions screen,
# and the boot job's lock (BOOTLOCK) makes `install` and `arm` stand aside while it is held.
QLOCK=/dev/shmem/newdroid-queue.lock
drain_bg() { /bin/on $ONS -d /bin/sh -c "trap '' HUP; /bin/sh -s queue < $PKG/newdroid-overlay.sh" </dev/null >/dev/null 2>&1; }
queue_job() {
    [ -f $READY ] || die "Android 6 is not running yet -- queued apps install once it is"
    if ! ( set -C; echo $$ > $QLOCK ) 2>/dev/null; then
        kill -0 "$(cat $QLOCK 2>/dev/null)" 2>/dev/null && { say "the queued apps are already being installed"; return 0; }
        echo $$ > $QLOCK
    fi
    drain; drop_postboots
    rm -f $QLOCK
}
# batch521: LOW SPACE. Below ~250 MB free on / the Player's appdata gets ENOSPC (the free-space floor, measured r341 on the
# Q5: a 64 KB write into apdata fails, installs fail, a freshly armed core died ~1 min after settle at 248 MB) -- and
# nothing said so. Under LOWSPACE_MB the settle/boot report says it (history + the Ready notification's text); the CLI
# shows it in `newdroid status` and refuses `newdroid on`/`install` under 280 MB. Prints the free MB when low.
LOWSPACE_MB=300
lowspace() {
    ls_m=$(df -k / 2>/dev/null | sed -n '$p' | { read d t u f r; echo $(( ${f:-0} / 1024 )); })
    [ "${ls_m:-0}" -gt 0 ] && [ "$ls_m" -lt $LOWSPACE_MB ] || return 1
    hist space "LOW STORAGE: $ls_m MB free on /, $(( ls_m > 256 ? ls_m - 256 : 0 )) MB usable by Android (BB10 keeps the last 256 MB of the device from /accounts/1000 and /apps: writes there fail at 256 MB free) -- free some space"
    echo "$ls_m"
}
lowspace_ready_text() {   # the Ready notification's subtitle
    if ls_t=$(lowspace); then echo "Ready -- but storage is low ($ls_t MB free): free some space, or Android apps may fail to install or start."
    else echo "Ready -- Android apps now run on Android 6."; fi
}
settle() {
    if healthy; then ready; hist settle "runtime verified"; lowspace >/dev/null; syscards; pmcards; drop_postboots; drop_varstage; apkheal; drain_bg; odexkeep_bg; return 0; fi
    hist settle "runtime not healthy after arming (zygote $(zyg), procs $(cnt))"; diag "settle: unhealthy"
    return 1
}
# settle in the background, once: the boot job does it itself, and holds the lock while it does.
settle_bg() {
    /bin/on $ONS -d /bin/sh -c "trap '' HUP; ( set -C; echo \$\$ > $BOOTLOCK ) 2>/dev/null || { [ -f $BOOTLOCK ] && kill -0 \$(cat $BOOTLOCK) 2>/dev/null && exit 0; echo \$\$ > $BOOTLOCK; }; /bin/sh -s settle < $PKG/newdroid-overlay.sh; rm -f $BOOTLOCK" </dev/null >/dev/null 2>&1
}

case "${1:-status}" in
check)  preflight; echo "newdroid: compatible -- OS $want, $(mounted && echo "Android 6 runtime active" || echo "stock runtime"), space OK" ;;
prep)   prep ;;
install)
    # Idempotent, so a package UPGRADE (post-upgrade runs this) works on an armed device:
    # same payload -> nothing to rebuild; new payload -> disarm, rebuild, arm.
    cur=$(imgsig); old=$(cat $W/payload.cksum 2>/dev/null)
    # an explicit install retries a WebView that was left out (installed package, not switched off)
    [ -f $WV/SUMS ] && [ ! -f $RD/nd-nowebview ] && grep -q '^left out:' $W/webview.state 2>/dev/null && [ "$cur" = "$old" ] && old="$old+retry"
    # This boot's own setup is still running (the first minutes after a restart): leave it alone.
    # Arming here as well stopped the core under it, and both failed. The boot job installs
    # whatever got queued meanwhile, and a changed payload is rebuilt at the next restart.
    if boot_running; then
        hist install "boot setup still running -- left to it"
        say "Android 6 is being started by this restart's setup right now; it finishes on its own."
        # exit 3 = "a restart is still needed", which the post-install hook tells the user plainly.
        [ "$cur" = "$old" ] || { say "The new runtime version is applied at the next restart."; exit 3; }
        exit 0
    fi
    state_perms; storage_link   # also on an upgrade that finds the runtime already armed
    wv_hwdefault                # Chromium WebView GPU drawing default (also when the payload is the same)
    hist install "payload $([ "$cur" = "$old" ] && echo same || echo new), $(mounted && echo armed || echo stock)"
    if [ -f "$IMG" ] && [ "$cur" = "$old" ]; then
        if mounted; then
            say "Android 6 runtime already installed and armed"
            /bin/on $ONS -d /bin/sh -c "trap '' HUP; /bin/sh -s gidwatch < $PKG/newdroid-overlay.sh" </dev/null >/dev/null 2>&1
        else arm || exit 1; fi
    else
        # Every refusal BEFORE the running version is touched: preflight ran only inside prep, after
        # the switch back to stock, so "needs N MB free ... Nothing was changed" left the phone on the
        # stock runtime with Android 6 gone (Q5, 2026-11-16).
        preflight
        mounted && { say "new runtime version -- switching back to stock to rebuild"; disarm_quiet; }
        if mounted; then
            # still in use by a running program: the old version keeps running (see disarm_quiet);
            # the boot job rebuilds from the new payload, because payload.cksum is still the old one
            hist install "the running version could not be unmounted -- new payload left for the next restart"
            say "The running version is still in use and could not be replaced now."
            say "The new runtime version is applied at the next restart."
            [ -f $READY ] || settle_bg
            exit 3
        fi
        prep && arm || exit 1
    fi
    [ -f $READY ] || settle_bg
    ;;
arm)    boot_running && die "this restart's setup is still running -- try again in a few minutes"
        rm -f $FAILS; arm && { [ -f $READY ] || settle_bg; } ;;   # an explicit `newdroid on` clears the two-failed-boots stop
settle) settle ;;
# b537: started by gidwatch's mediawatch (holding BOOTLOCK): the once-per-boot off+on for a looping mediaserver
mediafix)
    mediafix "${2:-mediaserver loop}"; mf=$?
    if [ $mf = 0 ]; then ready; hist core "mediafix: ready"
        syscards; pmcards; drop_postboots; drop_varstage; apkheal; drain_bg; odexkeep_bg
    elif [ $mf = 1 ] && ! mounted; then
        notify "Android 6 runtime" "Could not start this time -- Android apps use the stock runtime until the next restart."
    fi ;;
apkheal) apkheal ;;   # r345: re-link missing BB10 APK copies (also run by settle and the boot paths)
# queue: install the apps queued while Android 6 was not running, one permissions screen at a time.
# queue-bg: the same, detached (`newdroid queue`, Rubus).
queue)  queue_job ;;
queue-bg) [ -f $READY ] || die "Android 6 is not running yet -- queued apps install once it is (a few minutes after a restart)"
          [ -s $QUEUE ] || { say "nothing is waiting to install"; exit 0; }
          drain_bg; say "installing $(wc -l < $QUEUE | { read n; echo $n; }) queued app(s) -- tap Accept if a permissions screen comes up" ;;
spool)  spool_job "${2:-}" ;;
# install-apks <file|dir>: a split APK set (.apks .xapk .apkm, or a dir of APKs) from the command line.
# Staged on disk first: bar-install run as root reads /accounts/1000/shared poorly (see drain).
apks)
    f=${2:-}; [ -e "$f" ] || die "usage: newdroid install-apks <file.apks|.xapk|.apkm|dir>"
    bi_ready || die "bar-install is not installed"
    S=$RD/bar-tmp/apks-in.$$; mkdir -p $S
    if [ -d "$f" ]; then cp "$f"/*.apk $S/ || die "could not copy $f"; in=$S
    else in=$S/${f##*/}; cat "$f" > "$in" || die "could not copy $f"; fi
    $BI --system --apks "$in" </dev/null; r=$?
    rm -rf $S; bi_owner
    exit $r ;;
disarm) disarm ;;
syscards) syscards "${2:-}" ;;   # batch498: (re)add the bundled-app cards, or "off"
pmcards) pmcards "${2:-}" ;;     # batch500: (re)assert the slot-free apps' cards, "off", or "discover"
pmapp)  pmapp "${2:-}" "${3:-}" ;;  # batch500: install <apk> | uninstall <pkg> through Android's PackageManager (no BB10 slot)
odexkeep) [ -f $READY ] && odex_keep /data ;;   # batch485 (odexkeep_bg)
gidwatch) gidwatch ;;
boot)
    # Runs after root is established, backgrounded by the boot hook. Whatever happens here
    # cannot cost root; at worst it costs this boot's Android 6 runtime, and then it falls
    # back to stock on its own.
    [ -f $STATE/enabled ] || { echo "disabled -- staying stock"; exit 0; }
    f=$(cat $FAILS 2>/dev/null); case "$f" in ''|*[!0-9]*) f=0;; esac
    if [ "$f" -ge 2 ]; then
        echo "two boots in a row failed to arm -- staying stock. Run 'newdroid on' to try again."
        exit 0
    fi
    mkdir -p "$W"; echo $((f + 1)) > $FAILS
    echo $$ > $BOOTRUN
    hist boot "start (failed boots before this one: $f)"; state_perms
    ND_PH=1; ph "boot: start"
    if [ ! -f "$IMG" ] || [ "$(imgsig)" != "$(cat $W/payload.cksum 2>/dev/null)" ]; then ( prep ) || { hist boot "prep failed"; notify "Android 6 runtime" "Could not start this time -- Android apps use the stock runtime until the next restart."; rm -f $BOOTRUN; exit 1; }; fi
    ph "boot: image checked"
    ( arm ); ar=$?
    # A failed arm has normally put stock back itself. One that ends with the image still mounted has
    # not -- the subshell was killed, or the unmount was refused -- and "Could not start ... use the
    # stock runtime" would then be said about a phone running the Android 6 image, never verified and
    # never marked ready. Such an arm is judged like a successful one: verified, or stock restored.
    # Kill switch: $RD/nd-noarmjudge.
    if [ $ar != 0 ]; then
        if [ -f $RD/nd-noarmjudge ] || ! mounted; then
            hist boot "arm failed"; notify "Android 6 runtime" "Could not start this time -- Android apps use the stock runtime until the next restart."; rm -f $BOOTRUN; exit 1
        fi
        hist boot "arm ended with status $ar and the image still mounted (flag $([ -f $RD/dex-inject.on ] && echo on || echo off), procs $(cnt)) -- judged by the health check"
        echo "arm ended with status $ar, image still mounted -- checking the runtime"
        [ -f $RD/dex-inject.on ] && [ "$(cnt)" = 0 ] && core_start_data
    fi
    bh=1; { [ $ar = 0 ] || [ -f $RD/dex-inject.on ]; } && healthy && bh=0
    # b537: a mediaserver restart loop (the refresh path's poisoned inodes, see mediawatch) -> the once-per-boot off+on
    # instead of giving up. A HEALTHY boot is left to gidwatch's mediawatch (it also catches a loop that starts later).
    mb=; mf=2
    if [ -f $RD/nd-test-medialoop-boot ]; then rm -f $RD/nd-test-medialoop-boot; mb="TEST (nd-test-medialoop-boot)"
    elif [ $bh != 0 ] && [ ! -f $RD/nd-nomediawatch ] && mounted && [ -f $RD/dex-inject.on ] && mw_sample 30; then mb="$mw_why, health check failed"; fi
    if [ -n "$mb" ]; then ph "boot: media loop ($mb)"; mediafix "$mb"; mf=$?; [ $mf = 0 ] && bh=0; fi
    if [ $bh = 0 ]; then rm -f $FAILS; ph "boot: healthy"; echo "boot arm OK"; ready; hist boot "ready$([ $mf = 0 ] && echo " (after the media off+on)")"
        notify "Android 6 runtime" "$(lowspace_ready_text)"
        syscards; pmcards; drop_postboots; drop_varstage; apkheal; drain_bg; odexkeep_bg   # r339: the bundled-app / slot-free cards on the boot path too (batch498/500 only had settle)
    elif [ $mf = 1 ]; then echo "mediaserver loop: the off+on did not help -- stock"; hist boot "unhealthy (mediaserver loop, off+on did not help) -- $(mounted && echo "left armed (busy)" || echo "stock restored")"
        notify "Android 6 runtime" "Could not start this time -- Android apps use the stock runtime until the next restart."
    else echo "patched runtime unhealthy -- restoring stock"; diag "boot: unhealthy"; disarm_quiet; hist boot "unhealthy -- stock restored"
        notify "Android 6 runtime" "Could not start this time -- Android apps use the stock runtime until the next restart."
    fi
    rm -f $BOOTRUN
    ;;
# bootrescue: this boot's `boot` job is gone without having finished (its pid is in $BOOTRUN and no
# longer lives). Started by gidwatch, in a process group of its own. Whatever the job left behind,
# this ends in one of two states: the Android 6 runtime VERIFIED and marked ready, or stock.
# boot.fails is cleared only by the first; a boot that needed rescuing and still failed counts.
bootrescue)
    mv $BOOTRUN $BOOTRUN.rescue 2>/dev/null || exit 0      # the rename is the claim: one rescue
    echo $$ > $BOOTLOCK
    ND_PH=1; ph "bootrescue: the boot job (pid $(cat $BOOTRUN.rescue 2>/dev/null)) is gone"
    hist boot "the boot job vanished before finishing -- taking over (armed $(mounted && echo yes || echo no), flag $([ -f $RD/dex-inject.on ] && echo on || echo off), procs $(cnt))"
    diag "bootrescue"
    # What is left of the job itself: its ( prep ) / ( arm ) subshell has the same command line and
    # (pidin shows `sh -s boot` as "/bin/sh /bin/sh boot"; `bootrescue` does not match) and
    # may still be working. Let it finish (an arm is bounded: ~7 min at worst); what is left after
    # that gets -9 -- never a plain kill to a shell (see PROCESS GROUPS).
    lo() { pidin -F "%a %A" 2>/dev/null | grep "/sh boot *\$" | sort -u | while read a b; do echo $a; done; }
    i=0; while [ $i -lt 100 ] && [ -n "$(lo)" ]; do sleep 5; i=$((i+1)); done
    [ $i -gt 0 ] && ph "bootrescue: waited $((i * 5)) s for the job's subshell"
    for p in $(lo); do
        kill -9 $p 2>/dev/null && hist boot "bootrescue: stopped a leftover of the boot job (pid $p)"
    done
    if [ -f $READY ]; then
        # The job got as far as "ready" this boot (arm removes the mark): only its last steps are missing.
        hist boot "the boot job vanished after ready -- finishing its last steps"
        syscards; pmcards; drop_postboots; drop_varstage; apkheal; drain_bg; odexkeep_bg   # r339: the bundled-app / slot-free cards on the boot path too (batch498/500 only had settle)
        rm -f $BOOTLOCK $BOOTRUN.rescue; exit 0
    fi
    if mounted && [ -f $RD/dex-inject.on ]; then
        # Armed as far as the injector flag: the image is trusted and everything on /data is prepared.
        # If a zygote carrying the injected classes is up (or comes up), the job died while waiting or
        # verifying -- leave the core alone. Otherwise what runs is the window core, or nothing.
        hc=$(grep -c . $SYS/framework/newdroid-classes.txt 2>/dev/null)
        pz() { z=$(zyg); [ -n "$z" ] && grep -q "pid $z\] === dex-inject done: defined=$hc/$hc" /tmp/dexinject.log 2>/dev/null; }
        i=0; while ! pz && [ $i -lt 20 ]; do sleep 3; i=$((i+1)); done      # a core that is just starting
        if ! pz; then
            ph "bootrescue: no patched zygote after 60 s -- one clean core start"
            core_stop; core_start_data || diag "bootrescue: core start"; core_wait 45
        fi
        installer_answer 300 || say "WARNING: Android system services are slow to start"
        ph "bootrescue: activity service up"
        if healthy; then rm -f $FAILS; ph "bootrescue: healthy"; echo "boot arm OK (after the boot job vanished)"; ready; hist boot "ready (after the boot job vanished)"
            notify "Android 6 runtime" "$(lowspace_ready_text)"
            syscards; pmcards; drop_postboots; drop_varstage; apkheal; drain_bg; odexkeep_bg   # r339: the bundled-app / slot-free cards on the boot path too (batch498/500 only had settle)
        else echo "patched runtime unhealthy -- restoring stock"; diag "bootrescue: unhealthy"; disarm_quiet; hist boot "unhealthy after the boot job vanished -- stock restored"
            notify "Android 6 runtime" "Could not start this time -- Android apps use the stock runtime until the next restart."
        fi
    elif mounted; then
        # Mounted, but the job never got as far as switching the injector on: /data is not prepared.
        echo "boot job vanished mid-arm -- restoring stock"; disarm_quiet; hist boot "the boot job vanished mid-arm -- stock restored"
        notify "Android 6 runtime" "Could not start this time -- Android apps use the stock runtime until the next restart."
    else
        # Not mounted: stock is what there is. A loop driver without a mount, and a stopped core, are
        # the two things the job can have left.
        loop_down ndov
        [ "$(cnt)" = 0 ] && { core_start_data || diag "bootrescue: stock core start"; }
        echo "boot job vanished before the runtime was mounted -- staying stock"; hist boot "the boot job vanished before mounting -- stock (procs $(cnt))"
        notify "Android 6 runtime" "Could not start this time -- Android apps use the stock runtime until the next restart."
    fi
    rm -f $BOOTLOCK $BOOTRUN.rescue
    ;;
purge)
    disarm_quiet
    # -9: a shell that dies of SIGTERM takes its process group with it (see PROCESS GROUPS); and only
    # a pid that still names the watcher (QNX hands out similar pids every boot).
    gp=$(cat $RD/nd-gidwatch.pid 2>/dev/null)
    [ -n "$gp" ] && pidin -p "$gp" arg 2>/dev/null | grep -q gidwatch && kill -9 "$gp" 2>/dev/null; rm -f $RD/nd-gidwatch.pid
    rm -rf "$W" $RD/dexinject $RD/dex-inject.on $RD/vmopts $RD/newdroid-boot.log
    [ -d /data/dalvik-cache ] && rm -f /data/dalvik-cache/system@framework@* /data/dalvik-cache/system@app@* /data/dalvik-cache/*newdroid* 2>/dev/null
    rm -rf $STATE
    say "removed: runtime image, injector state, our dalvik-cache entries. Disk was never modified."
    ;;
webview) shift; wv_cli "$@" ;;
status)
    echo "image: $([ -f $IMG ] && echo present || echo none)   armed: $(mounted && echo yes || echo no)   enabled: $([ -f $STATE/enabled ] && echo yes || echo no)"
    echo "served app_process: $(ck $SYS/bin/app_process)   android procs: $(cnt)"
    ;;
*) echo "usage: check | prep | install | arm | disarm | boot | settle | purge | status | webview"; exit 2 ;;
esac
