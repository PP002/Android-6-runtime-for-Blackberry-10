#!/usr/bin/env python3
"""Build patched libdexinj.so (v4.9) on top of libdexinj.so (after _fork deadlock fix).

Usage:
  python3 patch_libdexinj_v49.py <input_libdexinj_so> <output_libdexinj_so>

Patches applied (all v4.5 patches preserved + v4.6 additions):
1. DT_NEEDED BFS fallback in libandroidloader.so linker_dlsym.
2. _msize -> QNX libc.so.3 _msize bridge.
3. getrlimit64 RLIM64_INFINITY normalization.
4. __open / __openat Linux open-flag sanitization for libchost.so.
5. Relocated libandroidloader.so sopool[256] (SO_MAX=255) sync.
6. .nrelro PF_X binary compatibility rewrites (vfork, bstrlib, popen-null).
7. (v4.6) Zygote RLIMIT_NOFILE raise (1000 -> 4096) via setrlimit64(5, ...).
8. (v4.6) Shadow-mmap (nd_mmap64 / nd_munmap / nd_msync) hooked on libchost.so GOT
   to prevent QNX procnto (PID 1) 3,000-FD exhaustion from large numbers of small
   MAP_SHARED regular-file mappings (keeping the first 64 concurrent small mappings
   per process native, passing through /dev/shmem, PROT_EXEC, MAP_FIXED, >64 KB
   unless EMFILE/ENFILE, and multi-process sync suffixes -shm/.gxi/.lxi/.mmb/LOCK).
   Writable overflow mappings use MAP_PRIVATE|MAP_ANON + pread64 + FNV-1a dirty
   tracking with synchronous pwrite64 flush on munmap/msync, a lazy 2s background
9. (v4.6) nd_pipe hook across libutils, libjavacore, libandroid_runtime, libcutils,
   libchromium_net, libchost, c.so, cx.so, and libzz.so routing QNX pipe() through
   plain socketpair(AF_UNIX, SOCK_STREAM, 0, fds) (no shutdown(), fallback pipe())
   to eliminate system-wide 500-FD /proc/boot/pipe exhaustion.
10. (v4.7) nd_getaddrinfo host-block hook reading /accounts/devuser/rootdata/nd-hosts-block.txt
    (opt-out: nd-no-adblock) returning EAI_NONAME (8) for matched ad/incentive/telemetry domains.
11. (v4.8) QNX default pthread stack size hook (384 KB / 0x60000) via pthread_attr_init and
    non-libdvm pthread_create(attr == NULL), opt-out: /accounts/devuser/rootdata/nd-stock-libc.
12. (v4.8/v4.9) Adreno 330 eglsub-egl_oem.so HAL_PIXEL_FORMAT_YV12 pitch alignment guard forcing the
    built-in copy path whenever stride is not 64-byte aligned or mismatches ALIGN(width, 16),
    opt-out: /accounts/devuser/rootdata/nd-stock-eglsub.
    v4.9 hooks egl14.so os_lib_getaddr (in addition to dlsym) because egl14.so resolves
    eglSubDriverMain via libOSUser.so os_lib_getaddr (a tail call to dlsym), and optimizes
    nd_flush_thread with a 30s interval and unlocked slot pre-check in nd_flush_all_pass.
"""
import os
import shutil
import struct
import subprocess
import sys
import tempfile

EXPECTED_ORIG_SIZE = 470996
NEW_FILE_OFFSET = 0x73000
NEW_VADDR = 0x77000
NEW_SEG_SIZE = 0x4000
NEW_PH2_MEMSZ = 0x20400  # 0x56ac8 + 0x20400 = 0x76ec8 (< 0x77000)

# Hook sites in libdexinj.so (after patch_libdexinj.py _fork deadlock fix)
SITE_HOOK_OBJ_REL = 0xF438       # 4 bytes (beq.w 0xFAC6)
SITE_HOOK_OBJ_REL_EQ = 0xFAC6
SITE_HOOK_OBJ_REL_NE = 0xF43C
SITE_HOOK_OBJ_REL_NEXT = 0xFA54

SITE_OPEN_MASK_MOVW = 0x1589C    # 8 bytes: movw r5, #0xffc3; movt r5, #0x7f
SITE_OPEN_MASK_MOVT = 0x158A0    # patch movt r5, #0x7f -> movt r5, #0x0f
EXPECTED_OPEN_MASK_BYTES = bytes.fromhex("4ff6c375c0f27f05")
PATCHED_OPEN_MASK_MOVT = bytes.fromhex("c0f20f05")

SITE_OPENAT_ENTRY = 0x15A40      # 4 bytes: push {r4, r5, r6, r7, lr}; sub sp, #0x14
SITE_OPENAT_BODY = 0x15A44
EXPECTED_OPENAT_PROLOGUE = bytes.fromhex("f0b585b0")

SITE_RELRO_PRE_OPEN = 0x175A8    # 4 bytes: movw r2, #0x1ed
EXPECTED_RELRO_PRE_OPEN = bytes.fromhex("40f2ed12")

# In-place patches matching relocated libandroidloader.so sopool[256] @ 0x17048 (SO_MAX=255)
SOPOOL_PATCHES = [
    (0x0E234, bytes.fromhex("00f52a44"), bytes.fromhex("00f5b834"), "nd_iterate_phdr: add.w r4, r0, #0xaa00 -> #0x17000"),
    (0x0E23C, bytes.fromhex("5834"),     bytes.fromhex("4834"),     "nd_iterate_phdr: adds r4, #0x58 -> #0x48"),
    (0x0E2C8, bytes.fromhex("7f2d"),     bytes.fromhex("fe2d"),     "nd_iterate_phdr: cmp r5, #0x7f -> #0xfe"),
    (0x1D6E0, bytes.fromhex("7f2b"),     bytes.fromhex("fe2b"),     "relro_dvm_smart_dlopen: cmp r3, #0x7f -> #0xfe"),
    (0x26B8A, bytes.fromhex("03f52a46"), bytes.fromhex("03f5b836"), "JNI_CreateJavaVM: add.w r6, r3, #0xaa00 -> #0x17000"),
    (0x26B96, bytes.fromhex("5836"),     bytes.fromhex("4836"),     "JNI_CreateJavaVM: adds r6, #0x58 -> #0x48"),
    (0x4853F, b"/128",                   b"/255",                   "log_soinfo_count: used=%u/128 -> /255"),
]

# Existing ARM PLT stubs in libdexinj.orig.so (all verified against ELF GOT)
EXT_SYMS = {
    "ext_pthread_create": (0x64A8, True),
    "ext_munmap":         (0x6528, True),
    "ext_getpid":         (0x6558, True),
    "ext_memcpy":         (0x657C, True),
    "ext_getuid":         (0x65AC, True),
    "ext_sleep":          (0x65C4, True),
    "ext_pthread_detach": (0x6648, True),
    "ext_errno_ptr":      (0x6740, True),
    "ext_strstr":         (0x6770, True),
    "ext_dlopen":         (0x67C4, True),
    "ext_iofdinfo":       (0x6830, True),
    "ext_pthread_attr_init": (0x64F4, True),
    "ext_pthread_attr_setstacksize": (0x67AC, True),
    "ext_dlsym":          (0x6848, True),
    "ext_memset":         (0x6884, True),
    "ext_strcmp":         (0x68D8, True),
    "ext_msync":          (0x6900, True),
    "ext_strlen":         (0x6984, True),
    "ext_open":           (0x6990, True),
    "ext_mprotect":       (0x69C0, True),
    "ext_close":          (0x6A18, True),
}

C_SOURCE = r'''
typedef unsigned char uint8_t;
typedef unsigned short uint16_t;
typedef unsigned int uint32_t;
typedef int int32_t;
typedef unsigned long long uint64_t;
typedef long long int64_t;
typedef unsigned int size_t;
typedef int ssize_t;
typedef unsigned int uintptr_t;

extern uint32_t nd_lib_base(void);
extern const char *nd_str(int id);
extern uint32_t nd_fn_addr(int id);

extern int ext_pthread_create(uint32_t *tid, const void *attr, void *(*start)(void *), void *arg);
extern int ext_munmap(void *addr, size_t len);
extern int ext_getpid(void);
extern void *ext_memcpy(void *dst, const void *src, size_t n);
extern uint32_t ext_getuid(void);
extern unsigned int ext_sleep(unsigned int seconds);
extern int ext_pthread_detach(uint32_t tid);
extern int *ext_errno_ptr(void);
extern char *ext_strstr(const char *hay, const char *needle);
extern void *ext_dlopen(const char *path, int mode);
extern int ext_iofdinfo(int fd, unsigned int flags, void *info, char *path, int maxlen);
extern int ext_pthread_attr_init(void *attr);
extern int ext_pthread_attr_setstacksize(void *attr, size_t stacksize);
extern void *ext_dlsym(void *handle, const char *sym);
extern void *ext_memset(void *dst, int c, size_t n);
extern int ext_strcmp(const char *a, const char *b);
extern int ext_msync(void *addr, size_t len, int flags);
extern size_t ext_strlen(const char *s);
extern int ext_open(const char *path, int oflag, int mode);
extern int ext_mprotect(void *addr, size_t len, int prot);
extern int ext_close(int fd);

/* BSS layout in bumped phdr[2] (0x76940..0x76EC0) */
#define OFF_REAL_LINKER_DLSYM    0x76940u
#define OFF_AL_BASE              0x76944u
#define OFF_CNT_AL_PATCHED       0x76948u
#define OFF_QNX_MSIZE            0x7694Cu
#define OFF_CNT_MSIZE_DLSYM      0x76950u
#define OFF_CNT_DLSYM_FB_HITS    0x76954u
#define OFF_REAL_GETRLIMIT64     0x76958u
#define OFF_CNT_GETRLIMIT_HOOKED 0x7695Cu
#define OFF_CNT_RLIM_FIXED       0x76960u
#define OFF_SHADOW_STATE         0x76970u

/* libandroidloader.so constants (extended .bss for sopool[256]) */
#define AL_SYMTAB3_OFF        0xA2ACu
#define AL_LINKER_DLSYM_OFF   0x1585u
#define AL_RW_START_OFF       0x9ED4u
#define AL_RW_END_OFF         0x2B000u

/* String IDs in tramps.s */
#define STR_MMAP64        0
#define STR_LIBANDROIDLD  1
#define STR_MSIZE         2
#define STR_LIBC3         3
#define STR_GETRLIMIT64   4
#define STR_LIBCHOST      5
#define STR_MUNMAP        6
#define STR_MSYNC         7
#define STR_SETRLIMIT64   8
#define STR_FSTAT64       9
#define STR_PREAD64       10
#define STR_PWRITE64      11
#define STR_ATEXIT        12
#define STR_LIBSOCKET3    13
#define STR_SOCKETPAIR    14
#define STR_PIPE          15
#define STR_LIBUTILS      16
#define STR_LIBJAVACORE   17
#define STR_LIBANDROIDRT  18
#define STR_LIBCUTILS     19
#define STR_LIBCHROMIUM   20
#define STR_CSO_SLASH     21
#define STR_CXSO_SLASH    22
#define STR_LIBZZ         23
#define STR_GETADDRINFO   24
#define STR_LIBSOCKET2    25
#define STR_HOSTS_BLOCK   26
#define STR_NO_ADBLOCK          27
#define STR_PTHREAD_ATTR_INIT   28
#define STR_PTHREAD_ATTR_DESTROY 29
#define STR_PTHREAD_CREATE      30
#define STR_LIBDVM              31
#define STR_LIBCSO              32
#define STR_NO_STOCK_LIBC       33
#define STR_DLSYM               34
#define STR_EGL14               35
#define STR_EGLSUB_MAIN         36
#define STR_ANDROID_IMG_MAGIC   37
#define STR_NO_EGLSUB_FIX       38
#define STR_OS_LIB_GETADDR      39

/* Function IDs in nd_fn_addr() */
#define FN_ANDROID_DLSYM_TRAMP 0
#define FN_MALLOC_USABLE_SIZE  1
#define FN_GETRLIMIT64         2
#define FN_MMAP64              3
#define FN_MUNMAP              4
#define FN_MSYNC               5
#define FN_FLUSH_THREAD        6
#define FN_ATEXIT_FLUSH        7
#define FN_PIPE                8
#define FN_GETADDRINFO         9
#define FN_PTHREAD_ATTR_INIT   10
#define FN_PTHREAD_CREATE      11
#define FN_EGL14_DLSYM         12
#define FN_EGLSUB_MAIN         13
#define FN_EGLSUB_CREATE_IMAGE 14

/* Verified QNX Neutrino constants */
#define QNX_RLIMIT_NOFILE  5
#define QNX_NOFILE_TARGET  4096ull
#define QNX_PROT_READ      0x100
#define QNX_PROT_WRITE     0x200
#define QNX_PROT_EXEC      0x400
#define QNX_MAP_SHARED     0x1
#define QNX_MAP_PRIVATE    0x2
#define QNX_MAP_FIXED      0x10
#define QNX_MAP_ANON       0x80000
#define QNX_O_RDONLY       0
#define QNX_O_WRONLY       1
#define QNX_EAI_NONAME     8
#define DNS_BLOCK_BUF_SIZE 4096u
#define QNX_ENFILE         23
#define QNX_EMFILE         24
#define QNX_S_IFMT         0170000u
#define QNX_S_IFREG        0100000u
#define QNX_DEV_SHMEM      1u
#define MAP_FAILED_PTR     ((void *)-1)

#define SHADOW_MAX_ENTRIES    4096u
#define SHADOW_TABLE_BYTES    0x120000u   /* 4096 * 288 */
#define SHADOW_SCRATCH_BYTES  0x40000u    /* 256 KB */
#define SHADOW_SMALL_LIMIT    65536u
#define SHADOW_FALLBACK_LIMIT 262144u
#define REAL_SMALL_SLOTS      64u

typedef void *(*fn_mmap64_t)(void *, size_t, int, int, int, int64_t);
typedef int (*fn_fstat64_t)(int, void *);
typedef ssize_t (*fn_pread64_t)(int, void *, size_t, int64_t);
typedef ssize_t (*fn_pwrite64_t)(int, const void *, size_t, int64_t);
typedef int (*fn_getrlimit64_t)(int, uint64_t *);
typedef int (*fn_setrlimit64_t)(int, const uint64_t *);
typedef int (*fn_atexit_t)(void (*)(void));
typedef int (*fn_socketpair_t)(int, int, int, int *);
typedef int (*fn_pipe_t)(int *);
typedef int (*fn_getaddrinfo_t)(const char *, const char *, const void *, void **);
typedef int (*fn_pthread_attr_destroy_t)(void *);
typedef int (*fn_eglsub_main_t)(void *);
typedef int (*fn_create_image_t)(void *, void *, uint32_t, void *, const int *, void **);

typedef struct {
    uintptr_t addr;
    uint32_t  map_len;
    uint32_t  file_len;
    uint32_t  prot;
    uint32_t  hash;
    uint64_t  off;
    uint8_t   in_use;
    uint8_t   writeback;
    uint8_t   flushing;
    uint8_t   _pad;
    char      path[252];
} NdShadowEntry;

_Static_assert(sizeof(NdShadowEntry) == 288u, "NdShadowEntry size must be 288");

typedef struct {
    fn_mmap64_t      real_mmap64;
    fn_fstat64_t     real_fstat64;
    fn_pread64_t     real_pread64;
    fn_pwrite64_t    real_pwrite64;
    fn_setrlimit64_t real_setrlimit64;
    fn_atexit_t      real_atexit;
    fn_socketpair_t  real_socketpair;
    fn_pipe_t        real_pipe;
    volatile uint32_t owner_pid;
    volatile uint32_t lock;
    volatile uint32_t flush_started;
    volatile uint32_t libc_inited;
    volatile uint32_t nofile_raised;
    volatile uint32_t table_ptr;
    volatile uint32_t scratch_ptr;
    volatile uint32_t max_slot;
    volatile uint32_t real_small_used;
    volatile uintptr_t min_addr;
    volatile uintptr_t max_addr_end;
    uint32_t real_small_addrs[REAL_SMALL_SLOTS];
    volatile uint32_t cnt_shadow_maps;
    volatile uint32_t cnt_shadow_flushes;
    volatile uint32_t cnt_emfile_fallbacks;
    volatile uint32_t cnt_nofile_raised;
    volatile uint32_t cnt_pipe_redirected;
    fn_getaddrinfo_t  real_getaddrinfo;
    volatile uint32_t dns_loaded;
    volatile uint32_t dns_buf_len;
    volatile uint32_t dns_buf_ptr;
    volatile uint32_t cnt_dns_blocked;
    fn_pthread_attr_destroy_t real_pthread_attr_destroy;
    volatile uint32_t qnx_stack_checked;
    volatile uint32_t qnx_stack_enabled;
    volatile uint32_t cnt_qnx_stack_set;
    fn_eglsub_main_t  real_eglsub_main;
    fn_create_image_t real_eglsub_create_image;
    volatile uint32_t eglsub_checked;
    volatile uint32_t eglsub_enabled;
    volatile uint32_t yv12_lock;
    volatile uint32_t cnt_yv12_fixed;
} NdShadowState;

_Static_assert(sizeof(NdShadowState) <= (0x76EC0u - OFF_SHADOW_STATE), "NdShadowState overflows BSS");

static NdShadowState *nd_shadow_state(void) {
    return (NdShadowState *)(nd_lib_base() + OFF_SHADOW_STATE);
}

static void nd_lock(volatile uint32_t *lk) {
    while (__sync_lock_test_and_set(lk, 1u) != 0u) {
        __asm__ volatile("yield" ::: "memory");
    }
}

static void nd_unlock(volatile uint32_t *lk) {
    __sync_lock_release(lk);
}

static void nd_copy_bytes(void *dst, const void *src, size_t n) {
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    for (size_t i = 0; i < n; i++) d[i] = s[i];
}

static void nd_zero_bytes(void *dst, size_t n) {
    volatile uint8_t *d = (volatile uint8_t *)dst;
    for (size_t i = 0; i < n; i++) d[i] = 0u;
}

static uint32_t nd_fnv1a(const uint8_t *p, uint32_t len) {
    uint32_t h = 2166136261u;
    uint32_t i = 0u;
    if ((((uintptr_t)p) & 3u) == 0u) {
        const uint32_t *w = (const uint32_t *)p;
        uint32_t nwords = len >> 2;
        for (uint32_t j = 0u; j < nwords; j++) {
            h ^= w[j];
            h *= 16777619u;
        }
        i = nwords << 2;
    }
    for (; i < len; i++) {
        h ^= (uint32_t)p[i];
        h *= 16777619u;
    }
    return h;
}

static void nd_shadow_fork_check(NdShadowState *st) {
    uint32_t pid = (uint32_t)ext_getpid();
    for (;;) {
        uint32_t cur = st->owner_pid;
        if (cur == pid) return;
        if (cur == 0xFFFFFFFFu) {
            __asm__ volatile("yield" ::: "memory");
            continue;
        }
        if (__sync_bool_compare_and_swap(&st->owner_pid, cur, 0xFFFFFFFFu)) {
            st->lock = 0u;
            st->flush_started = 0u;
            st->table_ptr = 0u;
            st->scratch_ptr = 0u;
            st->max_slot = 0u;
            st->real_small_used = 0u;
            st->min_addr = 0xFFFFFFFFu;
            st->max_addr_end = 0u;
            st->dns_loaded = 0u;
            nd_zero_bytes(st->real_small_addrs, sizeof(st->real_small_addrs));
            __asm__ volatile("dmb ish" ::: "memory");
            st->owner_pid = pid;
            return;
        }
    }
}

static int nd_shadow_ensure_libc(NdShadowState *st) {
    uint32_t B = nd_lib_base();
    if (st->libc_inited && st->real_mmap64 && st->real_fstat64 &&
        st->real_pread64 && st->real_pwrite64) {
        return 1;
    }
    void *h = ext_dlopen(nd_str(STR_LIBC3), 2);
    if (!h) return 0;
    if (!st->real_mmap64)
        st->real_mmap64 = (fn_mmap64_t)ext_dlsym(h, nd_str(STR_MMAP64));
    if (!st->real_fstat64)
        st->real_fstat64 = (fn_fstat64_t)ext_dlsym(h, nd_str(STR_FSTAT64));
    if (!st->real_pread64)
        st->real_pread64 = (fn_pread64_t)ext_dlsym(h, nd_str(STR_PREAD64));
    if (!st->real_pwrite64)
        st->real_pwrite64 = (fn_pwrite64_t)ext_dlsym(h, nd_str(STR_PWRITE64));
    if (!st->real_setrlimit64)
        st->real_setrlimit64 = (fn_setrlimit64_t)ext_dlsym(h, nd_str(STR_SETRLIMIT64));
    if (!st->real_atexit)
        st->real_atexit = (fn_atexit_t)ext_dlsym(h, nd_str(STR_ATEXIT));
    if (!*(volatile uint32_t *)(B + OFF_REAL_GETRLIMIT64)) {
        void *gr = ext_dlsym(h, nd_str(STR_GETRLIMIT64));
        if (gr) *(volatile uint32_t *)(B + OFF_REAL_GETRLIMIT64) = (uint32_t)gr;
    }
    __asm__ volatile("dmb ish" ::: "memory");
    if (st->real_mmap64 && st->real_fstat64 && st->real_pread64 && st->real_pwrite64) {
        st->libc_inited = 1u;
        return 1;
    }
    return 0;
}

static void nd_raise_nofile(void) {
    NdShadowState *st = nd_shadow_state();
    if (st->nofile_raised) return;
    if (!nd_shadow_ensure_libc(st)) return;
    uint32_t B = nd_lib_base();
    fn_getrlimit64_t fn_get = *(fn_getrlimit64_t *)(B + OFF_REAL_GETRLIMIT64);
    fn_setrlimit64_t fn_set = st->real_setrlimit64;
    if (!fn_get || !fn_set) return;
    uint64_t rl[2];
    if (fn_get(QNX_RLIMIT_NOFILE, rl) == 0) {
        int changed = 0;
        if (rl[1] < QNX_NOFILE_TARGET && ext_getuid() == 0u) {
            rl[0] = QNX_NOFILE_TARGET;
            rl[1] = QNX_NOFILE_TARGET;
            changed = 1;
        } else if (rl[1] >= QNX_NOFILE_TARGET && rl[0] < QNX_NOFILE_TARGET) {
            rl[0] = QNX_NOFILE_TARGET;
            changed = 1;
        }
        if (changed && fn_set(QNX_RLIMIT_NOFILE, rl) == 0) {
            st->cnt_nofile_raised++;
        }
    }
    st->nofile_raised = 1u;
}

/* Match multi-process sync file suffixes without emitting .rodata literals. */
static int nd_is_sync_path(const char *p, uint32_t n) {
    if (n >= 4u) {
        char a = p[n - 4u], b = p[n - 3u], c = p[n - 2u], d = p[n - 1u];
        if (a == '-' && b == 's' && c == 'h' && d == 'm') return 1;
        if (a == '.' && b == 'g' && c == 'x' && d == 'i') return 1;
        if (a == '.' && b == 'l' && c == 'x' && d == 'i') return 1;
        if (a == '.' && b == 'm' && c == 'm' && d == 'b') return 1;
    }
    if (n >= 5u) {
        char a = p[n - 5u], b = p[n - 4u], c = p[n - 3u], d = p[n - 2u], e = p[n - 1u];
        if ((a == '/' || a == '.') &&
            (b == 'L' || b == 'l') && (c == 'O' || c == 'o') &&
            (d == 'C' || d == 'c') && (e == 'K' || e == 'k')) {
            return 1;
        }
    }
    return 0;
}

static void nd_flush_one_buf(NdShadowState *st, const char *path, uint64_t off,
                             const uint8_t *data, uint32_t file_len) {
    if (file_len == 0u || !st->real_pwrite64 || !path[0]) return;
    int wfd = ext_open(path, QNX_O_WRONLY, 0);
    if (wfd < 0) return;
    uint32_t done = 0u;
    while (done < file_len) {
        ssize_t n = st->real_pwrite64(wfd, data + done, (size_t)(file_len - done),
                                      (int64_t)(off + (uint64_t)done));
        if (n <= 0) break;
        done += (uint32_t)n;
    }
    ext_close(wfd);
}

static void nd_flush_all_pass(NdShadowState *st) {
    NdShadowEntry *tbl = (NdShadowEntry *)st->table_ptr;
    uint8_t *scratch = (uint8_t *)st->scratch_ptr;
    if (!tbl || !st->real_pwrite64) return;
    uint32_t limit = st->max_slot;
    if (limit > SHADOW_MAX_ENTRIES) limit = SHADOW_MAX_ENTRIES;
    for (uint32_t i = 0u; i < limit; i++) {
        if (!tbl[i].in_use || !tbl[i].writeback || tbl[i].flushing) continue;
        nd_lock(&st->lock);
        NdShadowEntry *e = &tbl[i];
        if (!e->in_use || !e->writeback || e->flushing) {
            nd_unlock(&st->lock);
            continue;
        }
        e->flushing = 1u;
        uintptr_t addr = e->addr;
        uint32_t flen = e->file_len;
        uint64_t off = e->off;
        uint32_t old_hash = e->hash;
        char path[252];
        nd_copy_bytes(path, e->path, 252u);
        nd_unlock(&st->lock);

        uint32_t new_hash = nd_fnv1a((const uint8_t *)addr, flen);
        if (new_hash != old_hash) {
            if (scratch && flen <= SHADOW_SCRATCH_BYTES) {
                nd_copy_bytes(scratch, (const void *)addr, flen);
                nd_flush_one_buf(st, path, off, scratch, flen);
            } else {
                nd_flush_one_buf(st, path, off, (const uint8_t *)addr, flen);
            }
        }

        nd_lock(&st->lock);
        if (e->in_use && e->addr == addr) {
            if (new_hash != old_hash) {
                e->hash = new_hash;
                st->cnt_shadow_flushes++;
            }
            e->flushing = 0u;
        }
        nd_unlock(&st->lock);
    }
}

__attribute__((visibility("hidden")))
void nd_atexit_flush(void) {
    NdShadowState *st = nd_shadow_state();
    if (!st->table_ptr || st->owner_pid != (uint32_t)ext_getpid()) return;
    nd_flush_all_pass(st);
}

__attribute__((visibility("hidden")))
void *nd_flush_thread(void *arg) {
    NdShadowState *st = nd_shadow_state();
    uint32_t my_pid = st->owner_pid;
    for (;;) {
        ext_sleep(30u);
        if ((uint32_t)ext_getpid() != my_pid || st->owner_pid != my_pid) break;
        if (!st->table_ptr) continue;
        nd_flush_all_pass(st);
    }
    return (void *)0;
}

static void nd_spin_wait(void) {
    for (volatile int k = 0; k < 512; k++) {
        __asm__ volatile("yield" ::: "memory");
    }
}

static void *nd_shadow_map_create(NdShadowState *st, int fd, size_t len, int prot,
                                  int flags, int64_t off, int64_t st_size,
                                  const char *path, int have_path) {
    int is_shared = (flags & QNX_MAP_SHARED) != 0;
    int writeback = (is_shared && ((prot & QNX_PROT_WRITE) != 0)) ? 1 : 0;
    if (writeback && !have_path) return MAP_FAILED_PTR;

    uint32_t aligned_len = ((uint32_t)len + 4095u) & ~4095u;
    if (aligned_len == 0u) return MAP_FAILED_PTR;

    void *buf = st->real_mmap64((void *)0, aligned_len,
                                QNX_PROT_READ | QNX_PROT_WRITE,
                                QNX_MAP_PRIVATE | QNX_MAP_ANON, -1, 0);
    if (buf == MAP_FAILED_PTR) return MAP_FAILED_PTR;

    uint32_t file_len = 0u;
    if (st_size > off) {
        uint64_t rem = (uint64_t)(st_size - off);
        file_len = (rem < (uint64_t)len) ? (uint32_t)rem : (uint32_t)len;
    }
    uint32_t done = 0u;
    while (done < file_len) {
        ssize_t n = st->real_pread64(fd, (uint8_t *)buf + done,
                                     (size_t)(file_len - done),
                                     (int64_t)(off + (int64_t)done));
        if (n <= 0) break;
        done += (uint32_t)n;
    }

    if ((prot & (QNX_PROT_READ | QNX_PROT_WRITE)) != (QNX_PROT_READ | QNX_PROT_WRITE)) {
        ext_mprotect(buf, aligned_len, prot);
    }
    if (!writeback) {
        st->cnt_shadow_maps++;
        return buf;
    }

    uint32_t init_hash = nd_fnv1a((const uint8_t *)buf, file_len);

    void *new_tbl = (void *)0;
    void *new_scr = (void *)0;
    if (!st->table_ptr) {
        new_tbl = st->real_mmap64((void *)0, SHADOW_TABLE_BYTES,
                                  QNX_PROT_READ | QNX_PROT_WRITE,
                                  QNX_MAP_PRIVATE | QNX_MAP_ANON, -1, 0);
        if (new_tbl == MAP_FAILED_PTR) {
            ext_munmap(buf, aligned_len);
            return MAP_FAILED_PTR;
        }
    }
    if (!st->scratch_ptr) {
        new_scr = st->real_mmap64((void *)0, SHADOW_SCRATCH_BYTES,
                                  QNX_PROT_READ | QNX_PROT_WRITE,
                                  QNX_MAP_PRIVATE | QNX_MAP_ANON, -1, 0);
        if (new_scr == MAP_FAILED_PTR) new_scr = (void *)0;
    }

    int start_thread = 0;
    int installed = 0;
    nd_lock(&st->lock);
    if (!st->table_ptr && new_tbl) {
        st->table_ptr = (uint32_t)new_tbl;
        new_tbl = (void *)0;
    }
    if (!st->scratch_ptr && new_scr) {
        st->scratch_ptr = (uint32_t)new_scr;
        new_scr = (void *)0;
    }
    NdShadowEntry *tbl = (NdShadowEntry *)st->table_ptr;
    if (tbl) {
        for (uint32_t i = 0u; i < SHADOW_MAX_ENTRIES; i++) {
            if (!tbl[i].in_use) {
                NdShadowEntry *e = &tbl[i];
                e->addr = (uintptr_t)buf;
                e->map_len = aligned_len;
                e->file_len = file_len;
                e->prot = (uint32_t)prot;
                e->hash = init_hash;
                e->off = (uint64_t)off;
                e->writeback = 1u;
                e->flushing = 0u;
                e->_pad = 0u;
                nd_copy_bytes(e->path, path, 252u);
                e->path[251] = '\0';
                __asm__ volatile("dmb ish" ::: "memory");
                e->in_use = 1u;
                if (i + 1u > st->max_slot) st->max_slot = i + 1u;
                if ((uintptr_t)buf < st->min_addr) st->min_addr = (uintptr_t)buf;
                if ((uintptr_t)buf + aligned_len > st->max_addr_end)
                    st->max_addr_end = (uintptr_t)buf + aligned_len;
                st->cnt_shadow_maps++;
                installed = 1;
                if (!st->flush_started) {
                    st->flush_started = 1u;
                    start_thread = 1;
                }
                break;
            }
        }
    }
    nd_unlock(&st->lock);

    if (new_tbl) ext_munmap(new_tbl, SHADOW_TABLE_BYTES);
    if (new_scr) ext_munmap(new_scr, SHADOW_SCRATCH_BYTES);

    if (!installed) {
        ext_munmap(buf, aligned_len);
        return MAP_FAILED_PTR;
    }
    if (start_thread) {
        if (st->real_atexit) {
            st->real_atexit((void (*)(void))nd_fn_addr(FN_ATEXIT_FLUSH));
        }
        uint32_t tid = 0u;
        if (ext_pthread_create(&tid, (const void *)0,
                               (void *(*)(void *))nd_fn_addr(FN_FLUSH_THREAD),
                               (void *)0) == 0) {
            ext_pthread_detach(tid);
        }
    }
    return buf;
}

__attribute__((visibility("hidden")))
void *nd_mmap64(void *addr, size_t len, int prot, int flags, int fd, int64_t off) {
    NdShadowState *st = nd_shadow_state();
    if (!nd_shadow_ensure_libc(st)) return MAP_FAILED_PTR;
    nd_shadow_fork_check(st);

    if (fd < 0 || len == 0u || off < 0 ||
        (flags & QNX_MAP_ANON) || (flags & QNX_MAP_FIXED) ||
        (prot & QNX_PROT_EXEC) || len > SHADOW_FALLBACK_LIMIT ||
        ext_getuid() == 0u) {
        return st->real_mmap64(addr, len, prot, flags, fd, off);
    }

    uint8_t stbuf[160];
    if (st->real_fstat64(fd, stbuf) != 0) {
        return st->real_mmap64(addr, len, prot, flags, fd, off);
    }
    int64_t st_size = *(const int64_t *)(stbuf + 0x08u);
    uint32_t st_dev = *(const uint32_t *)(stbuf + 0x10u);
    uint32_t st_mode = *(const uint32_t *)(stbuf + 0x2Cu);
    if (((st_mode & QNX_S_IFMT) != QNX_S_IFREG) || st_dev == QNX_DEV_SHMEM) {
        return st->real_mmap64(addr, len, prot, flags, fd, off);
    }

    int is_shared = (flags & QNX_MAP_SHARED) != 0;
    uint8_t info[256];
    char path[252];
    int have_path = 0;
    int is_sync = 0;

    if (len <= SHADOW_SMALL_LIMIT) {
        if (is_shared) {
            int plen = ext_iofdinfo(fd, 0u, info, path, 252);
            if (plen > 0 && plen < 252) {
                path[plen] = '\0';
                uint32_t slen = (uint32_t)ext_strlen(path);
                if (slen > 0u) {
                    have_path = 1;
                    is_sync = nd_is_sync_path(path, slen);
                }
            }
        }

        if (!is_sync) {
            int has_slot = (st->real_small_used < REAL_SMALL_SLOTS);
            if (has_slot) {
                void *res = st->real_mmap64(addr, len, prot, flags, fd, off);
                if (res != MAP_FAILED_PTR) {
                    nd_lock(&st->lock);
                    for (uint32_t i = 0u; i < REAL_SMALL_SLOTS; i++) {
                        if (st->real_small_addrs[i] == 0u) {
                            st->real_small_addrs[i] = (uint32_t)res;
                            st->real_small_used++;
                            break;
                        }
                    }
                    nd_unlock(&st->lock);
                    return res;
                }
                int err = *ext_errno_ptr();
                if (err != QNX_EMFILE && err != QNX_ENFILE) return res;
                st->cnt_emfile_fallbacks++;
                void *sb = nd_shadow_map_create(st, fd, len, prot, flags, off, st_size, path, have_path);
                return (sb != MAP_FAILED_PTR) ? sb : res;
            }

            void *sb = nd_shadow_map_create(st, fd, len, prot, flags, off, st_size, path, have_path);
            if (sb != MAP_FAILED_PTR) return sb;
        }
    }

    void *res = st->real_mmap64(addr, len, prot, flags, fd, off);
    if (res != MAP_FAILED_PTR) return res;

    int err = *ext_errno_ptr();
    if (err == QNX_EMFILE || err == QNX_ENFILE) {
        st->cnt_emfile_fallbacks++;
        if (!have_path) {
            int plen = ext_iofdinfo(fd, 0u, info, path, 252);
            if (plen > 0 && plen < 252) {
                path[plen] = '\0';
                have_path = 1;
            }
        }
        void *sb = nd_shadow_map_create(st, fd, len, prot, flags, off, st_size, path, have_path);
        if (sb != MAP_FAILED_PTR) return sb;
    }
    return res;
}

__attribute__((visibility("hidden")))
int nd_munmap(void *addr, size_t len) {
    NdShadowState *st = nd_shadow_state();
    nd_shadow_fork_check(st);
    uintptr_t key = (uintptr_t)addr;

    int maybe_real = (st->real_small_used != 0u);
    int maybe_shadow = (st->table_ptr != 0u && key >= st->min_addr && key < st->max_addr_end);
    if (!maybe_real && !maybe_shadow) return ext_munmap(addr, len);

    for (;;) {
        int wait_flush = 0;
        int found = 0;
        uint32_t flen = 0u, saved_hash = 0u;
        uint64_t off = 0u;
        char path[252];

        nd_lock(&st->lock);
        if (maybe_real) {
            for (uint32_t i = 0u; i < REAL_SMALL_SLOTS; i++) {
                if (st->real_small_addrs[i] == (uint32_t)key) {
                    st->real_small_addrs[i] = 0u;
                    if (st->real_small_used > 0u) st->real_small_used--;
                    break;
                }
            }
        }
        NdShadowEntry *tbl = (NdShadowEntry *)st->table_ptr;
        if (maybe_shadow && tbl) {
            uint32_t limit = st->max_slot;
            if (limit > SHADOW_MAX_ENTRIES) limit = SHADOW_MAX_ENTRIES;
            for (uint32_t i = 0u; i < limit; i++) {
                NdShadowEntry *e = &tbl[i];
                if (e->in_use && e->addr == key) {
                    if (e->flushing) {
                        wait_flush = 1;
                    } else {
                        e->in_use = 0u;
                        flen = e->file_len;
                        saved_hash = e->hash;
                        off = e->off;
                        nd_copy_bytes(path, e->path, 252u);
                        found = 1;
                    }
                    break;
                }
            }
        }
        nd_unlock(&st->lock);

        if (wait_flush) {
            nd_spin_wait();
            continue;
        }
        if (found) {
            if (nd_fnv1a((const uint8_t *)addr, flen) != saved_hash) {
                nd_flush_one_buf(st, path, off, (const uint8_t *)addr, flen);
            }
        }
        break;
    }
    return ext_munmap(addr, len);
}

__attribute__((visibility("hidden")))
int nd_msync(void *addr, size_t len, int flags) {
    NdShadowState *st = nd_shadow_state();
    nd_shadow_fork_check(st);
    uintptr_t key = (uintptr_t)addr;
    if (!st->table_ptr || key < st->min_addr || key >= st->max_addr_end) {
        return ext_msync(addr, len, flags);
    }

    for (;;) {
        int wait_flush = 0;
        NdShadowEntry *hit = (NdShadowEntry *)0;
        uintptr_t base = 0u;
        uint32_t flen = 0u, saved_hash = 0u;
        uint64_t off = 0u;
        char path[252];

        nd_lock(&st->lock);
        NdShadowEntry *tbl = (NdShadowEntry *)st->table_ptr;
        if (tbl) {
            uint32_t limit = st->max_slot;
            if (limit > SHADOW_MAX_ENTRIES) limit = SHADOW_MAX_ENTRIES;
            for (uint32_t i = 0u; i < limit; i++) {
                NdShadowEntry *e = &tbl[i];
                if (e->in_use && key >= e->addr && key < e->addr + e->map_len) {
                    if (e->flushing) {
                        wait_flush = 1;
                    } else {
                        e->flushing = 1u;
                        hit = e;
                        base = e->addr;
                        flen = e->file_len;
                        saved_hash = e->hash;
                        off = e->off;
                        nd_copy_bytes(path, e->path, 252u);
                    }
                    break;
                }
            }
        }
        nd_unlock(&st->lock);

        if (wait_flush) {
            nd_spin_wait();
            continue;
        }
        if (hit) {
            uint32_t h = nd_fnv1a((const uint8_t *)base, flen);
            if (h != saved_hash) {
                nd_flush_one_buf(st, path, off, (const uint8_t *)base, flen);
            }
            nd_lock(&st->lock);
            if (hit->in_use && hit->addr == base) {
                if (h != saved_hash) {
                    hit->hash = h;
                    st->cnt_shadow_flushes++;
                }
                hit->flushing = 0u;
            }
            nd_unlock(&st->lock);
            return 0;
        }
        break;
    }
    return ext_msync(addr, len, flags);
}

__attribute__((visibility("hidden")))
int nd_pipe(int fds[2]) {
    NdShadowState *st = nd_shadow_state();
    fn_socketpair_t sp = st->real_socketpair;
    fn_pipe_t rp = st->real_pipe;
    if (!sp) {
        void *hs = ext_dlopen(nd_str(STR_LIBSOCKET3), 2);
        if (hs) sp = (fn_socketpair_t)ext_dlsym(hs, nd_str(STR_SOCKETPAIR));
        if (sp) {
            st->real_socketpair = sp;
            __asm__ volatile("dmb ish" ::: "memory");
        }
    }
    if (!rp) {
        void *hc = ext_dlopen(nd_str(STR_LIBC3), 2);
        if (hc) rp = (fn_pipe_t)ext_dlsym(hc, nd_str(STR_PIPE));
        if (rp) {
            st->real_pipe = rp;
            __asm__ volatile("dmb ish" ::: "memory");
        }
    }
    if (sp && sp(1, 1, 0, fds) == 0) {
        st->cnt_pipe_redirected++;
        return 0;
    }
    return rp ? rp(fds) : -1;
}

static char nd_tolower_ascii(char c) {
    return (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
}

static int nd_glob_match_ci(const char *s, uint32_t slen, const char *p, uint32_t plen) {
    uint32_t si = 0u, pi = 0u;
    uint32_t star_p = 0xFFFFFFFFu, star_s = 0u;
    while (si < slen) {
        if (pi < plen && nd_tolower_ascii(p[pi]) == nd_tolower_ascii(s[si])) {
            si++; pi++;
        } else if (pi < plen && p[pi] == '*') {
            star_p = pi++;
            star_s = si;
        } else if (star_p != 0xFFFFFFFFu) {
            pi = star_p + 1u;
            si = ++star_s;
        } else {
            return 0;
        }
    }
    while (pi < plen && p[pi] == '*') pi++;
    return (pi == plen);
}

static int nd_host_match_rule(const char *host, uint32_t hlen, const char *pat, uint32_t plen) {
    if (plen == 0u || hlen == 0u) return 0;
    if (pat[0] == '.') {
        /* Suffix rule: .example.com matches example.com and *.example.com */
        const char *bare = pat + 1;
        uint32_t blen = plen - 1u;
        if (blen == 0u) return 0;
        if (hlen == blen) return nd_glob_match_ci(host, hlen, bare, blen);
        if (hlen > blen && host[hlen - blen - 1u] == '.') {
            return nd_glob_match_ci(host + (hlen - blen), blen, bare, blen);
        }
        return 0;
    }
    return nd_glob_match_ci(host, hlen, pat, plen);
}

static void nd_dns_ensure_loaded(NdShadowState *st) {
    if (st->dns_loaded) return;
    if (!nd_shadow_ensure_libc(st)) {
        return;
    }
    nd_lock(&st->lock);
    if (st->dns_loaded) {
        nd_unlock(&st->lock);
        return;
    }
    st->dns_buf_len = 0u;
    /* Opt-out switch: /accounts/devuser/rootdata/nd-no-adblock */
    int off_fd = ext_open(nd_str(STR_NO_ADBLOCK), QNX_O_RDONLY, 0);
    if (off_fd >= 0) {
        ext_close(off_fd);
        st->dns_loaded = 1u;
        nd_unlock(&st->lock);
        return;
    }
    int fd = ext_open(nd_str(STR_HOSTS_BLOCK), QNX_O_RDONLY, 0);
    if (fd < 0) {
        st->dns_loaded = 1u;
        nd_unlock(&st->lock);
        return;
    }
    char *buf = (char *)st->dns_buf_ptr;
    if (!buf && st->real_mmap64) {
        void *m = st->real_mmap64((void *)0, DNS_BLOCK_BUF_SIZE,
                                  QNX_PROT_READ | QNX_PROT_WRITE,
                                  QNX_MAP_PRIVATE | QNX_MAP_ANON, -1, 0);
        if (m != MAP_FAILED_PTR) {
            buf = (char *)m;
            st->dns_buf_ptr = (uint32_t)m;
        }
    }
    if (buf && st->real_pread64) {
        uint32_t total = 0u;
        while (total < DNS_BLOCK_BUF_SIZE - 1u) {
            ssize_t n = st->real_pread64(fd, buf + total,
                                         (size_t)(DNS_BLOCK_BUF_SIZE - 1u - total),
                                         (int64_t)total);
            if (n <= 0) break;
            total += (uint32_t)n;
        }
        buf[total] = '\0';
        st->dns_buf_len = total;
    }
    ext_close(fd);
    __asm__ volatile("dmb ish" ::: "memory");
    st->dns_loaded = 1u;
    nd_unlock(&st->lock);
}

static int nd_dns_is_blocked(NdShadowState *st, const char *node) {
    if (!node || !node[0]) return 0;
    uint32_t blen = st->dns_buf_len;
    const char *buf = (const char *)st->dns_buf_ptr;
    if (!buf || blen == 0u) return 0;
    uint32_t hlen = (uint32_t)ext_strlen(node);
    while (hlen > 0u && node[hlen - 1u] == '.') hlen--;
    if (hlen == 0u) return 0;

    uint32_t i = 0u;
    while (i < blen) {
        while (i < blen && (buf[i] == ' ' || buf[i] == '\t' || buf[i] == '\r' || buf[i] == '\n')) i++;
        if (i >= blen) break;
        if (buf[i] == '#') {
            while (i < blen && buf[i] != '\n') i++;
            continue;
        }
        uint32_t start = i;
        while (i < blen && buf[i] != ' ' && buf[i] != '\t' && buf[i] != '\r' && buf[i] != '\n' && buf[i] != '#') i++;
        uint32_t plen = i - start;
        if (plen > 0u && nd_host_match_rule(node, hlen, buf + start, plen)) {
            return 1;
        }
        while (i < blen && buf[i] != '\n') i++;
    }
    return 0;
}

__attribute__((visibility("hidden")))
int nd_getaddrinfo(const char *node, const char *service, const void *hints, void **res) {
    NdShadowState *st = nd_shadow_state();
    nd_shadow_fork_check(st);
    fn_getaddrinfo_t rg = st->real_getaddrinfo;
    if (!rg) {
        void *hs = ext_dlopen(nd_str(STR_LIBSOCKET3), 2);
        if (hs) rg = (fn_getaddrinfo_t)ext_dlsym(hs, nd_str(STR_GETADDRINFO));
        if (!rg) {
            void *hs2 = ext_dlopen(nd_str(STR_LIBSOCKET2), 2);
            if (hs2) rg = (fn_getaddrinfo_t)ext_dlsym(hs2, nd_str(STR_GETADDRINFO));
        }
        if (rg) {
            st->real_getaddrinfo = rg;
            __asm__ volatile("dmb ish" ::: "memory");
        }
    }
    if (node && node[0]) {
        nd_dns_ensure_loaded(st);
        if (nd_dns_is_blocked(st, node)) {
            st->cnt_dns_blocked++;
            if (res) *res = (void *)0;
            return QNX_EAI_NONAME;
        }
    }
    return rg ? rg(node, service, hints, res) : QNX_EAI_NONAME;
}

static int nd_qnx_stack_active(NdShadowState *st) {
    if (st->qnx_stack_checked) return (int)st->qnx_stack_enabled;
    int fd = ext_open(nd_str(STR_NO_STOCK_LIBC), QNX_O_RDONLY, 0);
    uint32_t en = 1u;
    if (fd >= 0) {
        ext_close(fd);
        en = 0u;
    }
    st->qnx_stack_enabled = en;
    __asm__ volatile("dmb ish" ::: "memory");
    st->qnx_stack_checked = 1u;
    return (int)en;
}

__attribute__((visibility("hidden")))
int nd_pthread_attr_init(void *attr) {
    int rc = ext_pthread_attr_init(attr);
    if (rc == 0 && attr) {
        NdShadowState *st = nd_shadow_state();
        if (nd_qnx_stack_active(st)) {
            if (ext_pthread_attr_setstacksize(attr, 0x60000u) == 0) {
                st->cnt_qnx_stack_set++;
            }
        }
    }
    return rc;
}

__attribute__((visibility("hidden")))
int nd_pthread_create(uint32_t *tid, const void *attr, void *(*start)(void *), void *arg) {
    NdShadowState *st = nd_shadow_state();
    if (attr != (const void *)0 || !nd_qnx_stack_active(st)) {
        return ext_pthread_create(tid, attr, start, arg);
    }
    uint32_t local_attr[64];
    if (ext_pthread_attr_init(local_attr) != 0) {
        return ext_pthread_create(tid, (const void *)0, start, arg);
    }
    ext_pthread_attr_setstacksize(local_attr, 0x60000u);
    int rc = ext_pthread_create(tid, local_attr, start, arg);
    fn_pthread_attr_destroy_t dest = st->real_pthread_attr_destroy;
    if (!dest) {
        void *hc = ext_dlopen(nd_str(STR_LIBC3), 2);
        if (hc) dest = (fn_pthread_attr_destroy_t)ext_dlsym(hc, nd_str(STR_PTHREAD_ATTR_DESTROY));
        if (dest) {
            st->real_pthread_attr_destroy = dest;
            __asm__ volatile("dmb ish" ::: "memory");
        }
    }
    if (dest) dest(local_attr);
    if (rc == 0) st->cnt_qnx_stack_set++;
    return rc;
}

static int nd_eglsub_fix_active(NdShadowState *st) {
    if (st->eglsub_checked) return (int)st->eglsub_enabled;
    int fd = ext_open(nd_str(STR_NO_EGLSUB_FIX), QNX_O_RDONLY, 0);
    uint32_t en = 1u;
    if (fd >= 0) {
        ext_close(fd);
        en = 0u;
    }
    st->eglsub_enabled = en;
    __asm__ volatile("dmb ish" ::: "memory");
    st->eglsub_checked = 1u;
    return (int)en;
}

__attribute__((visibility("hidden")))
int nd_eglsub_create_image(void *driver, void *ctx, uint32_t target, void *buffer,
                           const int *attr_list, void **out_img) {
    NdShadowState *st = nd_shadow_state();
    fn_create_image_t fn = st->real_eglsub_create_image;
    if (!fn) return 0;
    if (target == 0x3140u && buffer != (void *)0 && nd_eglsub_fix_active(st)) {
        uint8_t *buf = (uint8_t *)buffer;
        uint32_t magic = *(volatile uint32_t *)(buf + 0x00u);
        uint32_t format = *(volatile uint32_t *)(buf + 0x2cu);
        if (magic == 0x5f626672u && format == 0x32315659u) {
            uint32_t w = *(volatile uint32_t *)(buf + 0x20u);
            uint32_t orig_stride = *(volatile uint32_t *)(buf + 0x28u);
            uint32_t y_al16 = (w + 15u) & ~15u;
            if ((orig_stride & 31u) == 0u && (((orig_stride & 63u) != 0u) || (orig_stride != y_al16))) {
                nd_lock(&st->yv12_lock);
                uint32_t cur_stride = *(volatile uint32_t *)(buf + 0x28u);
                *(volatile uint32_t *)(buf + 0x28u) = cur_stride | 16u;
                int rc = fn(driver, ctx, target, buffer, attr_list, out_img);
                *(volatile uint32_t *)(buf + 0x28u) = cur_stride;
                nd_unlock(&st->yv12_lock);
                st->cnt_yv12_fixed++;
                return rc;
            }
        }
    }
    return fn(driver, ctx, target, buffer, attr_list, out_img);
}

__attribute__((visibility("hidden")))
int nd_eglsub_main(void *driver) {
    NdShadowState *st = nd_shadow_state();
    fn_eglsub_main_t rm = st->real_eglsub_main;
    int rc = rm ? rm(driver) : 0;
    if (rc && driver) {
        uint32_t *slot = (uint32_t *)((uint8_t *)driver + 0x70u);
        uint32_t hook = nd_fn_addr(FN_EGLSUB_CREATE_IMAGE);
        if (*slot && *slot != hook) {
            st->real_eglsub_create_image = (fn_create_image_t)(*slot);
            __asm__ volatile("dmb ish" ::: "memory");
            *slot = hook;
        }
    }
    return rc;
}

__attribute__((visibility("hidden")))
void *nd_egl14_dlsym(void *handle, const char *sym) {
    void *r = ext_dlsym(handle, sym);
    if (r && handle && sym && sym[0] == 'e' && ext_strcmp(sym, nd_str(STR_EGLSUB_MAIN)) == 0) {
        if (ext_dlsym(handle, nd_str(STR_ANDROID_IMG_MAGIC)) != (void *)0) {
            NdShadowState *st = nd_shadow_state();
            st->real_eglsub_main = (fn_eglsub_main_t)r;
            __asm__ volatile("dmb ish" ::: "memory");
            return (void *)nd_fn_addr(FN_EGLSUB_MAIN);
        }
    }
    return r;
}

__attribute__((visibility("hidden")))
size_t nd_malloc_usable_size(void *p) {
    if (!p) return 0;
    size_t (*fn)(void *) = *(size_t (**)(void *))(nd_lib_base() + OFF_QNX_MSIZE);
    return fn ? fn(p) : 0;
}

__attribute__((visibility("hidden")))
int nd_getrlimit64(int res, uint64_t *rl) {
    uint32_t B = nd_lib_base();
    int (*fn)(int, uint64_t *) = *(int (**)(int, uint64_t *))(B + OFF_REAL_GETRLIMIT64);
    if (!fn) {
        void *h = ext_dlopen(nd_str(STR_LIBC3), 2);
        if (h) fn = (int (*)(int, uint64_t *))ext_dlsym(h, nd_str(STR_GETRLIMIT64));
        if (!fn) return -1;
        *(volatile uint32_t *)(B + OFF_REAL_GETRLIMIT64) = (uint32_t)fn;
    }
    int rc = fn(res, rl);
    if (rc == 0 && rl) {
        for (int i = 0; i < 2; i++) {
            if (rl[i] >= 0x40000000ull && rl[i] != ~0ull) {   /* >=1 GB is "unlimited" on 32-bit */
                rl[i] = ~0ull;                                 /* low word 0xFFFFFFFF = Linux RLIM_INFINITY */
                (*(volatile uint32_t *)(B + OFF_CNT_RLIM_FIXED))++;
            }
        }
    }
    return rc;
}

__attribute__((visibility("hidden")))
void *nd_android_dlsym_v2(void *handle, const char *sym) {
    uint32_t B = nd_lib_base();
    void *(*real_ldlsym)(void *, const char *) =
        *(void *(**)(void *, const char *))(B + OFF_REAL_LINKER_DLSYM);
    uint32_t al_base = *(volatile uint32_t *)(B + OFF_AL_BASE);
    if (!real_ldlsym) return (void *)0;

    void *r = real_ldlsym(handle, sym);
    if (r || !sym) return r;

    /* Fix A: satisfy c.so malloc_usable_size -> "_msize" via QNX libc.so.3 _msize */
    if (sym[0] == '_' && ext_strcmp(sym, nd_str(STR_MSIZE)) == 0) {
        uint32_t msz = *(volatile uint32_t *)(B + OFF_QNX_MSIZE);
        if (!msz) {
            void *hlibc = ext_dlopen(nd_str(STR_LIBC3), 2);
            if (hlibc) {
                msz = (uint32_t)ext_dlsym(hlibc, sym);
                if (msz) {
                    *(volatile uint32_t *)(B + OFF_QNX_MSIZE) = msz;
                    __asm__ volatile("dmb ish" ::: "memory");
                }
            }
        }
        if (msz) {
            (*(volatile uint32_t *)(B + OFF_CNT_MSIZE_DLSYM))++;
            return (void *)nd_fn_addr(FN_MALLOC_USABLE_SIZE);
        }
        return (void *)0;
    }

    /* Fix B: guarded BFS over DT_NEEDED soinfo* pointers stored in si->dynamic (+0x98) */
    uintptr_t si_lo = al_base + AL_RW_START_OFF;
    uintptr_t si_hi = al_base + AL_RW_END_OFF;
    uintptr_t h = (uintptr_t)handle;
    if (h < si_lo || h >= si_hi) return (void *)0;

    void *q[64];
    int qh = 0, qt = 0;
    q[qt++] = handle;

    while (qh < qt) {
        uint8_t *cur = (uint8_t *)q[qh++];
        uint32_t cur_base = *(uint32_t *)(cur + 0x8C);
        if (cur_base < 0x100000u || cur_base >= 0xF0000000u) continue;
        uint32_t *dyn = *(uint32_t **)(cur + 0x98);
        if ((uintptr_t)dyn < 0x100000u || (uintptr_t)dyn >= 0xF0000000u || ((uintptr_t)dyn & 3u)) continue;
        for (int step = 0; step < 128 && dyn[0] != 0; dyn += 2, step++) {
            if (dyn[0] != 1u) continue; /* DT_NEEDED overwritten with soinfo* */
            uintptr_t dep = dyn[1];
            if (dep < si_lo || dep >= si_hi || (dep & 3u)) continue;
            int seen = 0;
            for (int k = 0; k < qt; k++) {
                if ((uintptr_t)q[k] == dep) { seen = 1; break; }
            }
            if (seen) continue;
            r = real_ldlsym((void *)dep, sym);
            if (r) {
                (*(volatile uint32_t *)(B + OFF_CNT_DLSYM_FB_HITS))++;
                return r;
            }
            if (qt < 64) {
                q[qt++] = (void *)dep;
            }
        }
    }
    return (void *)0;
}

__attribute__((visibility("hidden")))
uint32_t nd_hook_dispatch(const char *sym, const char *obj, uint32_t base) {
    if (sym && obj && sym[0] == 'm' &&
        ext_strcmp(sym, nd_str(STR_MMAP64)) == 0 &&
        ext_strstr(obj, nd_str(STR_LIBANDROIDLD))) {
        uint32_t B = nd_lib_base();
        volatile uint32_t *slot = (volatile uint32_t *)(base + AL_SYMTAB3_OFF);
        uint32_t orig = *slot;
        if (orig == base + AL_LINKER_DLSYM_OFF) {
            *(volatile uint32_t *)(B + OFF_REAL_LINKER_DLSYM) = orig;
            *(volatile uint32_t *)(B + OFF_AL_BASE) = base;
            __asm__ volatile("dmb ish" ::: "memory");
            *slot = nd_fn_addr(FN_ANDROID_DLSYM_TRAMP);
            (*(volatile uint32_t *)(B + OFF_CNT_AL_PATCHED))++;
        }
    }
    if (sym && obj && ext_strstr(obj, nd_str(STR_LIBCHOST))) {
        if (sym[0] == 'g' && ext_strcmp(sym, nd_str(STR_GETRLIMIT64)) == 0) {
            nd_raise_nofile();
            (*(volatile uint32_t *)(nd_lib_base() + OFF_CNT_GETRLIMIT_HOOKED))++;
            return nd_fn_addr(FN_GETRLIMIT64);
        }
        if (sym[0] == 'm') {
            if (ext_strcmp(sym, nd_str(STR_MMAP64)) == 0) return nd_fn_addr(FN_MMAP64);
            if (ext_strcmp(sym, nd_str(STR_MUNMAP)) == 0) return nd_fn_addr(FN_MUNMAP);
            if (ext_strcmp(sym, nd_str(STR_MSYNC)) == 0)  return nd_fn_addr(FN_MSYNC);
        }
    }
    if (sym && obj && sym[0] == 'p' && ext_strcmp(sym, nd_str(STR_PIPE)) == 0) {
        if (ext_strstr(obj, nd_str(STR_LIBUTILS)) ||
            ext_strstr(obj, nd_str(STR_LIBJAVACORE)) ||
            ext_strstr(obj, nd_str(STR_LIBANDROIDRT)) ||
            ext_strstr(obj, nd_str(STR_LIBCUTILS)) ||
            ext_strstr(obj, nd_str(STR_LIBCHROMIUM)) ||
            ext_strstr(obj, nd_str(STR_LIBCHOST)) ||
            ext_strstr(obj, nd_str(STR_CSO_SLASH)) ||
            ext_strstr(obj, nd_str(STR_CXSO_SLASH)) ||
            ext_strstr(obj, nd_str(STR_LIBZZ)) ||
            ext_strcmp(obj, nd_str(STR_CSO_SLASH) + 1) == 0 ||
            ext_strcmp(obj, nd_str(STR_CXSO_SLASH) + 1) == 0) {
            return nd_fn_addr(FN_PIPE);
        }
    }
    if (sym && obj && sym[0] == 'g' && ext_strcmp(sym, nd_str(STR_GETADDRINFO)) == 0) {
        if (ext_strstr(obj, nd_str(STR_LIBCHOST)) ||
            ext_strstr(obj, nd_str(STR_LIBJAVACORE)) ||
            ext_strstr(obj, nd_str(STR_LIBCHROMIUM)) ||
            ext_strstr(obj, nd_str(STR_CSO_SLASH)) ||
            ext_strstr(obj, nd_str(STR_CXSO_SLASH)) ||
            ext_strstr(obj, nd_str(STR_LIBZZ)) ||
            ext_strcmp(obj, nd_str(STR_CSO_SLASH) + 1) == 0 ||
            ext_strcmp(obj, nd_str(STR_CXSO_SLASH) + 1) == 0) {
            return nd_fn_addr(FN_GETADDRINFO);
        }
    }
    if (sym && obj && sym[0] == 'p') {
        if (ext_strcmp(sym, nd_str(STR_PTHREAD_ATTR_INIT)) == 0 &&
            !ext_strstr(obj, nd_str(STR_LIBCSO))) {
            return nd_fn_addr(FN_PTHREAD_ATTR_INIT);
        }
        if (ext_strcmp(sym, nd_str(STR_PTHREAD_CREATE)) == 0 &&
            !ext_strstr(obj, nd_str(STR_LIBDVM)) &&
            !ext_strstr(obj, nd_str(STR_LIBCSO))) {
            return nd_fn_addr(FN_PTHREAD_CREATE);
        }
    }
    if (sym && obj && ext_strstr(obj, nd_str(STR_EGL14))) {
        if ((sym[0] == 'o' && ext_strcmp(sym, nd_str(STR_OS_LIB_GETADDR)) == 0) ||
            (sym[0] == 'd' && ext_strcmp(sym, nd_str(STR_DLSYM)) == 0)) {
            return nd_fn_addr(FN_EGL14_DLSYM);
        }
    }
    return 0; /* let hook_obj_rel handle everything else normally */
}

static uint16_t nd_rd16(const uint8_t *p) {
    return (uint16_t)((uint16_t)p[0] | ((uint16_t)p[1] << 8));
}

static uint32_t nd_rd32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static void nd_wr16(uint8_t *p, uint16_t v) {
    p[0] = (uint8_t)(v & 0xFFu);
    p[1] = (uint8_t)((v >> 8) & 0xFFu);
}

static void nd_wr32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xFFu);
    p[1] = (uint8_t)((v >> 8) & 0xFFu);
    p[2] = (uint8_t)((v >> 16) & 0xFFu);
    p[3] = (uint8_t)((v >> 24) & 0xFFu);
}

static int nd_is_thumb_bl(const uint8_t *p) {
    uint16_t hw1 = nd_rd16(p);
    uint16_t hw2 = nd_rd16(p + 2u);
    return (hw1 & 0xF800u) == 0xF000u && (hw2 & 0xD000u) == 0xD000u;
}

/* Apply QNX compatibility rewrites inside PF_X PT_LOAD segments before writing .nrelro twins. */
__attribute__((visibility("hidden")))
void nd_relro_patch_elf(uint8_t *buf, uint32_t len) {
    if (!buf || len < 52u) return;
    if (buf[0] != 0x7Fu || buf[1] != 'E' || buf[2] != 'L' || buf[3] != 'F') return;
    if (buf[4] != 1u || buf[5] != 1u) return; /* ELF32 little-endian only */

    uint32_t e_phoff = nd_rd32(buf + 28u);
    uint16_t e_phentsize = nd_rd16(buf + 42u);
    uint16_t e_phnum = nd_rd16(buf + 44u);
    if (e_phentsize < 32u || e_phoff > len) return;
    if ((uint32_t)e_phnum * (uint32_t)e_phentsize > len - e_phoff) return;

    for (uint32_t i = 0; i < (uint32_t)e_phnum; i++) {
        const uint8_t *ph = buf + e_phoff + i * (uint32_t)e_phentsize;
        uint32_t p_type = nd_rd32(ph);
        uint32_t p_offset = nd_rd32(ph + 4u);
        uint32_t p_filesz = nd_rd32(ph + 16u);
        uint32_t p_flags = nd_rd32(ph + 24u);
        if (p_type != 1u || !(p_flags & 1u)) continue; /* PT_LOAD + PF_X */
        if (p_filesz < 36u || p_offset > len || p_filesz > len - p_offset) continue;

        uint32_t seg_end = p_offset + p_filesz;
        for (uint32_t off = (p_offset + 1u) & ~1u; off + 16u <= seg_end; off += 2u) {
            uint32_t w0 = nd_rd32(buf + off);

            /* (A) Statically-linked Android Bionic vfork.S (ARM 4-byte aligned) */
            if ((off & 3u) == 0u && w0 == 0xEE1D3F70u &&
                nd_rd32(buf + off + 4u) == 0xE5933004u &&
                nd_rd32(buf + off + 8u) == 0xE3A00000u &&
                nd_rd32(buf + off + 12u) == 0xE583000Cu) {
                if (off >= p_offset + 4u && off + 0x22u <= seg_end &&
                    nd_rd16(buf + off - 4u) == 0x4778u &&               /* bx pc */
                    nd_rd16(buf + off + 0x1Eu) == 0x27BEu &&            /* movs r7, #0xbe (__NR_vfork) */
                    nd_rd16(buf + off + 0x20u) == 0xDF00u) {            /* svc #0 */
                    uint8_t *dst = buf + off - 4u;
                    dst[0] = 0x00u; dst[1] = 0x20u;
                    dst[2] = 0xC0u; dst[3] = 0x43u;
                    dst[4] = 0x70u; dst[5] = 0x47u;
                    continue;
                }

                for (uint32_t j = 16u; j <= 40u && off + j + 4u <= seg_end; j += 4u) {
                    if (nd_rd32(buf + off + j) == 0xEF000000u) {        /* ARM svc #0 */
                        uint8_t *dst = buf + off;
                        dst[0] = 0x00u; dst[1] = 0x00u; dst[2] = 0xE0u; dst[3] = 0xE3u;
                        dst[4] = 0x1Eu; dst[5] = 0xFFu; dst[6] = 0x2Fu; dst[7] = 0xE1u;
                        break;
                    }
                }
                continue;
            }

            /* (B) bstrlib bfindreplace(this+4) null-object guard (Thumb-2, 20 bytes) */
            if (w0 == 0x4688B1EEu && off + 20u <= seg_end &&
                nd_rd32(buf + off + 4u) == 0x3BFFF04Fu &&
                nd_rd32(buf + off + 8u) == 0x68B0B1D9u &&
                nd_rd32(buf + off + 12u) == 0x4692B1C8u &&
                nd_rd32(buf + off + 16u) == 0x3BFFF04Fu) {
                nd_wr32(buf + off,       0x3BFFF04Fu);
                nd_wr32(buf + off + 4u,  0xD91C2E04u);
                nd_wr32(buf + off + 8u,  0xB1D14688u);
                nd_wr32(buf + off + 12u, 0xB1C068B0u);
                nd_wr32(buf + off + 16u, 0xBF004692u);
                continue;
            }

            /* (C) popen() -> shared_ptr<CBString> helper */
            if (w0 == 0x2D002000u && off + 0x80u <= seg_end &&
                nd_rd32(buf + off + 4u) == 0x0000E9CDu &&
                nd_rd32(buf + off + 8u) == 0xD0419002u &&
                nd_rd32(buf + off + 0x56u) == 0xB1D09800u &&
                nd_rd32(buf + off + 0x5Au) == 0xB1C19901u &&
                nd_rd32(buf + off + 0x5Eu) == 0x21004408u &&
                nd_rd32(buf + off + 0x62u) == 0x1C01F800u &&
                nd_rd32(buf + off + 0x66u) == 0x21004640u &&
                nd_rd16(buf + off + 0x6Au) == 0x9C00u &&
                nd_is_thumb_bl(buf + off + 0x6Cu) &&
                nd_rd32(buf + off + 0x70u) == 0x2010B194u &&
                nd_is_thumb_bl(buf + off + 0x74u) &&
                nd_rd32(buf + off + 0x78u) == 0x46054621u &&
                nd_is_thumb_bl(buf + off + 0x7Cu)) {
                nd_wr16(buf + off + 0x0Au, 0xD02Cu);
                nd_wr16(buf + off + 0x58u, 0xB128u);
                nd_wr16(buf + off + 0x70u, 0xBF00u);
            }
        }
    }
}
'''

TRAMPS_ASM = r'''
.syntax unified
.thumb
.arch armv7-a

.section .text.tramps, "ax", %progbits

.global nd_lib_base
.thumb_func
nd_lib_base:
    adr.w   r0, .L_base_anchor
    ldr     r1, .L_base_vaddr
    subs    r0, r0, r1
    bx      lr
.balign 4
.L_base_anchor:
    .word   0
.global nd_base_vaddr_patch
.L_base_vaddr:
nd_base_vaddr_patch:
    .word   0

.global nd_str
.thumb_func
nd_str:
    adr.w   r1, .L_str_tbl
    ldrh    r0, [r1, r0, lsl #1]
    add     r0, r1, r0
    bx      lr
.balign 4
.L_str_tbl:
    .hword  (.L_s0 - .L_str_tbl)
    .hword  (.L_s1 - .L_str_tbl)
    .hword  (.L_s2 - .L_str_tbl)
    .hword  (.L_s3 - .L_str_tbl)
    .hword  (.L_s4 - .L_str_tbl)
    .hword  (.L_s5 - .L_str_tbl)
    .hword  (.L_s6 - .L_str_tbl)
    .hword  (.L_s7 - .L_str_tbl)
    .hword  (.L_s8 - .L_str_tbl)
    .hword  (.L_s9 - .L_str_tbl)
    .hword  (.L_s10 - .L_str_tbl)
    .hword  (.L_s11 - .L_str_tbl)
    .hword  (.L_s12 - .L_str_tbl)
    .hword  (.L_s13 - .L_str_tbl)
    .hword  (.L_s14 - .L_str_tbl)
    .hword  (.L_s15 - .L_str_tbl)
    .hword  (.L_s16 - .L_str_tbl)
    .hword  (.L_s17 - .L_str_tbl)
    .hword  (.L_s18 - .L_str_tbl)
    .hword  (.L_s19 - .L_str_tbl)
    .hword  (.L_s20 - .L_str_tbl)
    .hword  (.L_s21 - .L_str_tbl)
    .hword  (.L_s22 - .L_str_tbl)
    .hword  (.L_s23 - .L_str_tbl)
    .hword  (.L_s24 - .L_str_tbl)
    .hword  (.L_s25 - .L_str_tbl)
    .hword  (.L_s26 - .L_str_tbl)
    .hword  (.L_s27 - .L_str_tbl)
    .hword  (.L_s28 - .L_str_tbl)
    .hword  (.L_s29 - .L_str_tbl)
    .hword  (.L_s30 - .L_str_tbl)
    .hword  (.L_s31 - .L_str_tbl)
    .hword  (.L_s32 - .L_str_tbl)
    .hword  (.L_s33 - .L_str_tbl)
    .hword  (.L_s34 - .L_str_tbl)
    .hword  (.L_s35 - .L_str_tbl)
    .hword  (.L_s36 - .L_str_tbl)
    .hword  (.L_s37 - .L_str_tbl)
    .hword  (.L_s38 - .L_str_tbl)
    .hword  (.L_s39 - .L_str_tbl)
.balign 2
.L_s0:  .asciz "mmap64"
.balign 2
.L_s1:  .asciz "libandroidloader"
.balign 2
.L_s2:  .asciz "_msize"
.balign 2
.L_s3:  .asciz "libc.so.3"
.balign 2
.L_s4:  .asciz "getrlimit64"
.balign 2
.L_s5:  .asciz "libchost"
.balign 2
.L_s6:  .asciz "munmap"
.balign 2
.L_s7:  .asciz "msync"
.balign 2
.L_s8:  .asciz "setrlimit64"
.balign 2
.L_s9:  .asciz "fstat64"
.balign 2
.L_s10: .asciz "pread64"
.balign 2
.L_s11: .asciz "pwrite64"
.balign 2
.L_s12: .asciz "atexit"
.balign 2
.L_s13: .asciz "libsocket.so.3"
.balign 2
.L_s14: .asciz "socketpair"
.balign 2
.L_s15: .asciz "pipe"
.balign 2
.L_s16: .asciz "libutils"
.balign 2
.L_s17: .asciz "libjavacore"
.balign 2
.L_s18: .asciz "libandroid_runtime"
.balign 2
.L_s19: .asciz "libcutils"
.balign 2
.L_s20: .asciz "libchromium_net"
.balign 2
.L_s21: .asciz "/c.so"
.balign 2
.L_s22: .asciz "/cx.so"
.balign 2
.L_s23: .asciz "libzz"
.balign 2
.L_s24: .asciz "getaddrinfo"
.balign 2
.L_s25: .asciz "libsocket.so.2"
.balign 2
.L_s26: .asciz "/accounts/devuser/rootdata/nd-hosts-block.txt"
.balign 2
.L_s27: .asciz "/accounts/devuser/rootdata/nd-no-adblock"
.balign 2
.L_s28: .asciz "pthread_attr_init"
.balign 2
.L_s29: .asciz "pthread_attr_destroy"
.balign 2
.L_s30: .asciz "pthread_create"
.balign 2
.L_s31: .asciz "libdvm"
.balign 2
.L_s32: .asciz "libc.so"
.balign 2
.L_s33: .asciz "/accounts/devuser/rootdata/nd-stock-libc"
.balign 2
.L_s34: .asciz "dlsym"
.balign 2
.L_s35: .asciz "egl14"
.balign 2
.L_s36: .asciz "eglSubDriverMain"
.balign 2
.L_s37: .asciz "ANDROID_IMAGE_MAGICID"
.balign 2
.L_s38: .asciz "/accounts/devuser/rootdata/nd-stock-eglsub"
.balign 2
.L_s39: .asciz "os_lib_getaddr"
.balign 4

/* Returns (nd_lib_base() + fn_vaddr[id]) | 1 */
.global nd_fn_addr
.thumb_func
nd_fn_addr:
    adr.w   r1, .L_base_anchor
    ldr.w   r2, .L_base_vaddr
    subs    r1, r1, r2
    adr.w   r2, .L_fn_tbl
    ldr.w   r0, [r2, r0, lsl #2]
    add     r0, r1, r0
    orr     r0, r0, #1
    bx      lr
.balign 4
.global nd_fn_tbl_patch
nd_fn_tbl_patch:
.L_fn_tbl:
    .word   0   /* FN_ANDROID_DLSYM_TRAMP */
    .word   0   /* FN_MALLOC_USABLE_SIZE  */
    .word   0   /* FN_GETRLIMIT64         */
    .word   0   /* FN_MMAP64              */
    .word   0   /* FN_MUNMAP              */
    .word   0   /* FN_MSYNC               */
    .word   0   /* FN_FLUSH_THREAD        */
    .word   0   /* FN_ATEXIT_FLUSH        */
    .word   0   /* FN_PIPE                */
    .word   0   /* FN_GETADDRINFO         */
    .word   0   /* FN_PTHREAD_ATTR_INIT   */
    .word   0   /* FN_PTHREAD_CREATE      */
    .word   0   /* FN_EGL14_DLSYM         */
    .word   0   /* FN_EGLSUB_MAIN         */
    .word   0   /* FN_EGLSUB_CREATE_IMAGE */

/* Installed into libandroidloader.so libdl_symtab[3] (al_base + 0xa2ac) */
.global nd_android_dlsym_tramp
.thumb_func
nd_android_dlsym_tramp:
    adds    r3, r0, #3
    cmp     r3, #3
    bls     .L_adlsym_spec
    b.w     nd_android_dlsym_v2
.L_adlsym_spec:
    adr.w   r2, .L_base_anchor
    ldr.w   r12, .L_base_vaddr
    subs    r2, r2, r12
    movw    r12, #0x6940
    movt    r12, #0x0007
    ldr.w   r2, [r2, r12]
    cbz     r2, .L_adlsym_null
    bx      r2
.L_adlsym_null:
    movs    r0, #0
    bx      lr
.balign 4

/* Patched at 0x15A40 (__openat wrapper entry) */
.global nd_openat_sanitize_tramp
.thumb_func
nd_openat_sanitize_tramp:
    tst.w   r2, #0x00100000
    it      ne
    orrne.w r2, r2, #0x1000
    movw    r12, #0xffc3
    movt    r12, #0x000f
    and.w   r2, r2, r12
    push    {r4, r5, r6, r7, lr}
    sub     sp, #0x14
    b.w     ret_openat_body
.balign 4

/* Patched at 0xF438: r5=symname, r4=obj_name, r8=reloc type,
 * [sp+0x4c]=r_offset, [sp+0x74]=base, [sp+0xdc]=patched_count* */
.global relro_hook_dispatch_tramp
.thumb_func
relro_hook_dispatch_tramp:
    push    {r0, r1, r2, r3, r12, lr}
    mov     r0, r5
    mov     r1, r4
    ldr     r2, [sp, #0x8c]
    bl      nd_hook_dispatch
    cbz     r0, .L_disp_miss
    str     r0, [sp, #0]
    pop     {r0, r1, r2, r3, r12, lr}
    ldr     r1, [sp, #0x4c]
    ldr     r2, [sp, #0x74]
    str     r0, [r2, r1]
    ldr     r2, [sp, #0xdc]
    ldr     r1, [r2]
    adds    r1, r1, #1
    str     r1, [r2]
    b.w     ret_hook_next
.L_disp_miss:
    pop     {r0, r1, r2, r3, r12, lr}
    cmp.w   r8, #0x15
    bne     .L_disp_ne
    b.w     ret_hook_eq
.L_disp_ne:
    b.w     ret_hook_ne

/* Hooked at 0x175A8 (relro_strip_copy pre-open: displaced movw r2, #0x1ed) */
.global nd_relro_patch_elf_tramp
.thumb_func
nd_relro_patch_elf_tramp:
    ldr     r0, [sp, #0x3c]
    ldr     r1, [sp, #0x34]
    ldr     r0, [r0]
    ldr     r1, [r1]
    push    {r4, lr}
    bl      nd_relro_patch_elf
    movw    r2, #0x1ed
    pop     {r4, pc}
.balign 4
'''


def find_clang() -> str:
    for c in (shutil.which("clang"), "/usr/bin/clang"):
        if c and os.path.exists(c):
            return c
    raise SystemExit("ERROR: clang not found (required for cross-compiling ARM Thumb payload)")


def encode_thumb_bl_blx(pc: int, target: int, is_blx: bool) -> bytes:
    if is_blx:
        base = (pc + 4) & ~3
        diff = target - base
        assert (diff & 3) == 0, f"blx target not 4-byte aligned: {hex(target)}"
    else:
        diff = target - (pc + 4)
        assert (diff & 1) == 0, f"bl target not 2-byte aligned: {hex(target)}"
    assert -(1 << 24) <= diff < (1 << 24), f"bl/blx out of range: {hex(pc)} -> {hex(target)}"
    s = (diff >> 24) & 1
    i1 = (diff >> 23) & 1
    i2 = (diff >> 22) & 1
    j1 = (~(i1 ^ s)) & 1
    j2 = (~(i2 ^ s)) & 1
    imm10 = (diff >> 12) & 0x3FF
    imm11 = (diff >> 1) & 0x7FF
    hw1 = 0xF000 | (s << 10) | imm10
    if is_blx:
        imm11 &= ~1
        hw2 = 0xC000 | (j1 << 13) | (j2 << 11) | imm11
    else:
        hw2 = 0xD000 | (j1 << 13) | (j2 << 11) | imm11
    return struct.pack("<HH", hw1, hw2)


def encode_thumb_bw(pc: int, target: int) -> bytes:
    diff = target - (pc + 4)
    assert (diff & 1) == 0, f"b.w target not 2-byte aligned: {hex(target)}"
    assert -(1 << 24) <= diff < (1 << 24), f"b.w out of range: {hex(pc)} -> {hex(target)}"
    s = (diff >> 24) & 1
    i1 = (diff >> 23) & 1
    i2 = (diff >> 22) & 1
    j1 = (~(i1 ^ s)) & 1
    j2 = (~(i2 ^ s)) & 1
    imm10 = (diff >> 12) & 0x3FF
    imm11 = (diff >> 1) & 0x7FF
    hw1 = 0xF000 | (s << 10) | imm10
    hw2 = 0x9000 | (j1 << 13) | (j2 << 11) | imm11
    return struct.pack("<HH", hw1, hw2)


def parse_elf_obj(path: str):
    obj = open(path, "rb").read()
    e_shoff = struct.unpack_from("<I", obj, 32)[0]
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", obj, 46)
    shs = [struct.unpack_from("<10I", obj, e_shoff + i * e_shentsize) for i in range(e_shnum)]
    shstr = obj[shs[e_shstrndx][4]:shs[e_shstrndx][4] + shs[e_shstrndx][5]]

    def sname(idx: int) -> str:
        o = shs[idx][0]
        return shstr[o:shstr.find(b"\x00", o)].decode()

    names = [sname(i) for i in range(e_shnum)]
    secs = {names[i]: (i, shs[i]) for i in range(e_shnum)}
    sym_sh = secs[".symtab"][1]
    str_sh = secs[".strtab"][1]
    strtab = obj[str_sh[4]:str_sh[4] + str_sh[5]]
    syms = []
    for off in range(sym_sh[4], sym_sh[4] + sym_sh[5], 16):
        st_name, st_val, st_sz, st_info, st_other, st_shndx = struct.unpack_from("<IIIBBH", obj, off)
        nm = strtab[st_name:strtab.find(b"\x00", st_name)].decode()
        syms.append((nm, st_val, st_sz, st_info, st_shndx))
    return obj, names, shs, secs, syms


def main() -> None:
    if len(sys.argv) != 3:
        raise SystemExit(f"Usage: {sys.argv[0]} <input_libdexinj_so> <output_libdexinj_so>")
    input_so, output_so = sys.argv[1], sys.argv[2]
    clang = find_clang()

    orig = open(input_so, "rb").read()
    assert len(orig) == EXPECTED_ORIG_SIZE, f"Unexpected input size: {len(orig)} (expected {EXPECTED_ORIG_SIZE})"
    assert orig[SITE_OPEN_MASK_MOVW:SITE_OPEN_MASK_MOVW + 8] == EXPECTED_OPEN_MASK_BYTES
    assert orig[SITE_OPENAT_ENTRY:SITE_OPENAT_ENTRY + 4] == EXPECTED_OPENAT_PROLOGUE
    assert orig[SITE_RELRO_PRE_OPEN:SITE_RELRO_PRE_OPEN + 4] == EXPECTED_RELRO_PRE_OPEN
    for off, old_b, new_b, desc in SOPOOL_PATCHES:
        assert len(old_b) == len(new_b)
        assert orig[off:off + len(old_b)] == old_b, f"Unexpected bytes for {desc} at {hex(off)}"

    with tempfile.TemporaryDirectory() as td:
        c_path = os.path.join(td, "nd_fix.c")
        s_path = os.path.join(td, "tramps.s")
        co_path = os.path.join(td, "nd_fix.o")
        so_path = os.path.join(td, "tramps.o")
        with open(c_path, "w") as f:
            f.write(C_SOURCE)
        with open(s_path, "w") as f:
            f.write(TRAMPS_ASM)

        subprocess.run([
            clang, "-target", "armv7-none-eabi", "-mthumb", "-Os", "-fPIC",
            "-ffreestanding", "-fno-stack-protector", "-fno-builtin",
            "-fno-optimize-sibling-calls",
            "-fno-exceptions", "-fno-unwind-tables", "-fno-asynchronous-unwind-tables",
            "-Wall", "-Wextra", "-Wno-unused-parameter", "-Werror",
            "-c", c_path, "-o", co_path,
        ], check=True)
        subprocess.run([
            clang, "-target", "armv7-none-eabi", "-mthumb",
            "-c", s_path, "-o", so_path,
        ], check=True)

        c_obj, c_names, c_shs, c_secs, c_syms = parse_elf_obj(co_path)
        t_obj, t_names, t_shs, t_secs, t_syms = parse_elf_obj(so_path)

        for i, nm in enumerate(c_names):
            sh = c_shs[i]
            if (sh[2] & 0x2) and nm not in (".text", ".ARM.exidx"):
                assert sh[5] == 0, f"Unexpected allocated section {nm} ({sh[5]} bytes) in nd_fix.o"

        t_text_idx, t_text_sh = t_secs[".text.tramps"]
        c_text_idx, c_text_sh = c_secs[".text"]

        t_bytes = bytearray(t_obj[t_text_sh[4]:t_text_sh[4] + t_text_sh[5]])
        while len(t_bytes) & 3:
            t_bytes.append(0)
        c_base_off = len(t_bytes)
        c_bytes = bytearray(c_obj[c_text_sh[4]:c_text_sh[4] + c_text_sh[5]])
        payload = t_bytes + c_bytes
        assert len(payload) <= NEW_SEG_SIZE, f"Payload overflow: {len(payload)} > {NEW_SEG_SIZE}"
        print(f"tramps.text: {c_base_off} bytes, nd_fix.text: {len(c_bytes)} bytes, total: {len(payload)}/{NEW_SEG_SIZE} bytes")

        gmap = {nm: addr for nm, (addr, _) in EXT_SYMS.items()}
        gmap["ret_hook_eq"] = SITE_HOOK_OBJ_REL_EQ
        gmap["ret_hook_ne"] = SITE_HOOK_OBJ_REL_NE
        gmap["ret_hook_next"] = SITE_HOOK_OBJ_REL_NEXT
        gmap["ret_openat_body"] = SITE_OPENAT_BODY

        for nm, val, sz, info, shndx in t_syms:
            if shndx == t_text_idx and nm and not nm.startswith("$"):
                gmap[nm] = NEW_VADDR + (val & ~1)
        for nm, val, sz, info, shndx in c_syms:
            if shndx == c_text_idx and nm and not nm.startswith("$"):
                gmap[nm] = NEW_VADDR + c_base_off + (val & ~1)

        base_vaddr_off = gmap["nd_base_vaddr_patch"] - NEW_VADDR
        anchor_vaddr = gmap["nd_base_vaddr_patch"] - 4
        struct.pack_into("<I", payload, base_vaddr_off, anchor_vaddr)

        fn_tbl_off = gmap["nd_fn_tbl_patch"] - NEW_VADDR
        struct.pack_into("<15I", payload, fn_tbl_off,
                         gmap["nd_android_dlsym_tramp"],
                         gmap["nd_malloc_usable_size"],
                         gmap["nd_getrlimit64"],
                         gmap["nd_mmap64"],
                         gmap["nd_munmap"],
                         gmap["nd_msync"],
                         gmap["nd_flush_thread"],
                         gmap["nd_atexit_flush"],
                         gmap["nd_pipe"],
                         gmap["nd_getaddrinfo"],
                         gmap["nd_pthread_attr_init"],
                         gmap["nd_pthread_create"],
                         gmap["nd_egl14_dlsym"],
                         gmap["nd_eglsub_main"],
                         gmap["nd_eglsub_create_image"])

        def apply_rels(obj, secs, rel_sec_name, syms, base_off_in_payload):
            if rel_sec_name not in secs:
                return
            rel_sh = secs[rel_sec_name][1]
            for off in range(rel_sh[4], rel_sh[4] + rel_sh[5], 8):
                r_off, r_info = struct.unpack_from("<II", obj, off)
                r_type = r_info & 0xFF
                r_sym = r_info >> 8
                sym_nm = syms[r_sym][0]
                assert sym_nm in gmap, f"Unresolved symbol {sym_nm!r} (reloc type {r_type} at {hex(r_off)})"
                target = gmap[sym_nm]
                is_arm = EXT_SYMS.get(sym_nm, (0, False))[1]
                poff = base_off_in_payload + r_off
                pc = NEW_VADDR + poff
                if r_type == 10:  # R_ARM_THM_CALL
                    payload[poff:poff + 4] = encode_thumb_bl_blx(pc, target, is_arm)
                elif r_type == 30:  # R_ARM_THM_JUMP24
                    assert not is_arm
                    payload[poff:poff + 4] = encode_thumb_bw(pc, target)
                else:
                    raise AssertionError(f"Unsupported reloc type {r_type} for {sym_nm}")

        apply_rels(t_obj, t_secs, ".rel.text.tramps", t_syms, 0)
        apply_rels(c_obj, c_secs, ".rel.text", c_syms, c_base_off)

    so = bytearray(orig)
    assert len(so) <= NEW_FILE_OFFSET
    so.extend(b"\x00" * (NEW_FILE_OFFSET - len(so)))
    seg_buf = bytearray(payload)
    seg_buf.extend(b"\x00" * (NEW_SEG_SIZE - len(seg_buf)))
    so.extend(seg_buf)

    e_phoff = struct.unpack_from("<I", so, 28)[0]
    e_phentsize, e_phnum = struct.unpack_from("<HH", so, 42)
    assert e_phoff == 52 and e_phentsize == 32 and e_phnum == 5

    p2 = struct.unpack_from("<8I", so, e_phoff + 2 * 32)
    assert p2[0] == 1 and p2[1] == 0x55AC8 and p2[2] == 0x56AC8 and p2[5] == 0x1FE70
    struct.pack_into("<I", so, e_phoff + 2 * 32 + 20, NEW_PH2_MEMSZ)

    p4 = struct.unpack_from("<8I", so, e_phoff + 4 * 32)
    assert p4[0] == 0x6474E551
    struct.pack_into("<8I", so, e_phoff + 4 * 32,
                     1, NEW_FILE_OFFSET, NEW_VADDR, NEW_VADDR,
                     NEW_SEG_SIZE, NEW_SEG_SIZE, 5, 0x1000)

    so[SITE_HOOK_OBJ_REL:SITE_HOOK_OBJ_REL + 4] = encode_thumb_bw(
        SITE_HOOK_OBJ_REL, gmap["relro_hook_dispatch_tramp"]
    )
    so[SITE_OPEN_MASK_MOVT:SITE_OPEN_MASK_MOVT + 4] = PATCHED_OPEN_MASK_MOVT
    so[SITE_OPENAT_ENTRY:SITE_OPENAT_ENTRY + 4] = encode_thumb_bw(
        SITE_OPENAT_ENTRY, gmap["nd_openat_sanitize_tramp"]
    )
    so[SITE_RELRO_PRE_OPEN:SITE_RELRO_PRE_OPEN + 4] = encode_thumb_bl_blx(
        SITE_RELRO_PRE_OPEN, gmap["nd_relro_patch_elf_tramp"], False
    )
    for off, old_b, new_b, desc in SOPOOL_PATCHES:
        so[off:off + len(new_b)] = new_b
        print(f"patched {desc} @ {hex(off)}")

    with open(output_so, "wb") as f:
        f.write(so)
    print(f"Wrote {output_so} ({len(so)} bytes)")


if __name__ == "__main__":
    main()
