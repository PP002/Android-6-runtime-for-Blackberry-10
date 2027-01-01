#!/usr/bin/env python3
"""Build patched libdexinj.so (v4.5) on top of libdexinj.so (after _fork deadlock fix).

Usage:
  python3 patch_libdexinj_v45.py <input_libdexinj_so> <output_libdexinj_so>

Patches applied:
1. DT_NEEDED BFS fallback in libandroidloader.so linker_dlsym:
   - Hooks hook_obj_rel (0xf438) to patch libandroidloader.so RW libdl_symtab[3]
     (al_base + 0xa2ac) to nd_android_dlsym_tramp (tail-call for special handles
     -3..0; guarded DT_NEEDED BFS over si->dynamic for real soinfo*).
   - Uses AL_RW_END_OFF = 0x2B000u to cover the relocated sopool[256] (0x17048..0x2a848).
2. _msize -> QNX libc.so.3 _msize bridge:
   - Intercepts "_msize" inside nd_android_dlsym_v2 and returns nd_malloc_usable_size,
     lazily resolved via ext_dlopen("libc.so.3", 2) + ext_dlsym.
3. getrlimit64 RLIM64_INFINITY normalization:
   - Hooks getrlimit64 imported by libchost.so -> nd_getrlimit64.
   - Rewrites QNX RLIM64_INFINITY (0xFFFFFFFFFFFFFFFD; any value >= 0x40000000) to
     ~0ull so the truncated 32-bit low word equals Linux RLIM_INFINITY (0xFFFFFFFF).
4. __open / __openat Linux open-flag sanitization for libchost.so:
   - Tightens __open wrapper (0x15898) mask at 0x158a0 from 0x007fffc3 to 0x000fffc3,
     stripping bits 20..22 (__O_SYNC, O_PATH, __O_TMPFILE) rejected with EINVAL by
     libchost.so translate_open_flags while preserving O_DSYNC (0x00001000).
   - Hooks __openat wrapper entry (0x15a40) via nd_openat_sanitize_tramp to map
     __O_SYNC (0x00100000) -> O_DSYNC (0x00001000) and mask flags with 0x000fffc3.
5. Relocated libandroidloader.so sopool[256] (SO_MAX=255) sync (v4.3):
   - nd_iterate_phdr (0xe234, 0xe23c, 0xe2c8): base 0xaa58 -> 0x17048, bound 0x7f -> 0xfe.
   - relro_dvm_smart_dlopen (0x1d6e0): socount sanity bound 0x7f -> 0xfe.
   - JNI_CreateJavaVM diagnostic (0x26b8a, 0x26b96): base 0xaa58 -> 0x17048.
   - log_soinfo_count format string (0x4853f): "/128" -> "/255".
6. .nrelro PF_X binary compatibility rewrites (v4.4 / v4.5):
   - Hooks relro_strip_copy pre-open site (0x175a8: movw r2, #0x1ed) to scan PF_X
     PT_LOAD segments of ELF32 LE binaries (2-byte aligned) for:
     (A) Statically-linked Android Bionic vfork.S reading QNX-null TPIDRURO followed
         by raw Linux svc #0 (__NR_vfork = 190); rewrites hybrid Thumb stubs to
         `movs r0, #0; mvns r0, r0; bx lr` and pure ARM stubs to `mvn r0, #0; bx lr`
         so callers receive -1 cleanly instead of faulting at 0x4.
     (B) bstrlib bfindreplace(this+4) missing null-object guard (20-byte Thumb-2
         sequence checking only `cbz r6`); widens the guard to `cmp r6, #4; bls`
         so `CBString*(NULL) + 4` returns -1 instead of faulting at 0xc.
     (C) popen() -> shared_ptr<CBString> helper returning NULL when popen() fails
         or yields 0 bytes; redirects the failure branches to construct a valid empty
         CBString("") via CBString(NULL) so callers do not dereference NULL.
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
NEW_SEG_SIZE = 0x2000
NEW_PH2_MEMSZ = 0x1FF70  # 0x56ac8 + 0x1ff70 = 0x76a38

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

# Existing PLT stubs in libdexinj.so (all ARM mode)
EXT_SYMS = {
    "ext_strstr":  (0x6770, True),
    "ext_dlopen":  (0x67C4, True),
    "ext_dlsym":   (0x6848, True),
    "ext_strcmp":  (0x68D8, True),
}

C_SOURCE = r'''
typedef unsigned char uint8_t;
typedef unsigned short uint16_t;
typedef unsigned int uint32_t;
typedef unsigned long long uint64_t;
typedef unsigned int size_t;
typedef unsigned int uintptr_t;

extern uint32_t nd_lib_base(void);
extern const char *nd_str(int id);
extern uint32_t nd_fn_addr(int id);

extern char *ext_strstr(const char *hay, const char *needle);
extern void *ext_dlopen(const char *path, int mode);
extern void *ext_dlsym(void *handle, const char *sym);
extern int ext_strcmp(const char *a, const char *b);

/* BSS layout in bumped phdr[2] (0x76940..0x76964) */
#define OFF_REAL_LINKER_DLSYM    0x76940u
#define OFF_AL_BASE              0x76944u
#define OFF_CNT_AL_PATCHED       0x76948u
#define OFF_QNX_MSIZE            0x7694Cu
#define OFF_CNT_MSIZE_DLSYM      0x76950u
#define OFF_CNT_DLSYM_FB_HITS    0x76954u
#define OFF_REAL_GETRLIMIT64     0x76958u
#define OFF_CNT_GETRLIMIT_HOOKED 0x7695Cu
#define OFF_CNT_RLIM_FIXED       0x76960u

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

/* Function IDs in nd_fn_addr() */
#define FN_ANDROID_DLSYM_TRAMP 0
#define FN_MALLOC_USABLE_SIZE  1
#define FN_GETRLIMIT64         2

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
    if (sym && obj && sym[0] == 'g' &&
        ext_strcmp(sym, nd_str(STR_GETRLIMIT64)) == 0 &&
        ext_strstr(obj, nd_str(STR_LIBCHOST))) {
        (*(volatile uint32_t *)(nd_lib_base() + OFF_CNT_GETRLIMIT_HOOKED))++;
        return nd_fn_addr(FN_GETRLIMIT64);
    }
    return 0; /* let hook_obj_rel handle mmap64 normally */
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
                    /* Thumb-16: movs r0, #0; mvns r0, r0; bx lr -> returns -1 */
                    uint8_t *dst = buf + off - 4u;
                    dst[0] = 0x00u; dst[1] = 0x20u;
                    dst[2] = 0xC0u; dst[3] = 0x43u;
                    dst[4] = 0x70u; dst[5] = 0x47u;
                    continue;
                }

                for (uint32_t j = 16u; j <= 40u && off + j + 4u <= seg_end; j += 4u) {
                    if (nd_rd32(buf + off + j) == 0xEF000000u) {        /* ARM svc #0 */
                        /* ARM32: mvn r0, #0; bx lr -> returns -1 */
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
                /* mov.w r11, #-1; cmp r6, #4; bls +0x38; mov r8, r1; cbz r1, +0x34;
                 * ldr r0, [r6, #8]; cbz r0, +0x30; mov r10, r2; nop */
                nd_wr32(buf + off,       0x3BFFF04Fu);
                nd_wr32(buf + off + 4u,  0xD91C2E04u);
                nd_wr32(buf + off + 8u,  0xB1D14688u);
                nd_wr32(buf + off + 12u, 0xB1C068B0u);
                nd_wr32(buf + off + 16u, 0xBF004692u);
                continue;
            }

            /* (C) popen() -> shared_ptr<CBString> helper: construct empty CBString("")
             * instead of NULL when popen() fails or produces 0 bytes. */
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
                nd_wr16(buf + off + 0x0Au, 0xD02Cu); /* beq off+0x66 */
                nd_wr16(buf + off + 0x58u, 0xB128u); /* cbz r0, off+0x66 */
                nd_wr16(buf + off + 0x70u, 0xBF00u); /* nop (construct CBString(NULL)="") */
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
    ldrb    r0, [r1, r0]
    add     r0, r1, r0, lsl #1
    bx      lr
.balign 4
.L_str_tbl:
    .byte   (.L_s0 - .L_str_tbl) / 2
    .byte   (.L_s1 - .L_str_tbl) / 2
    .byte   (.L_s2 - .L_str_tbl) / 2
    .byte   (.L_s3 - .L_str_tbl) / 2
    .byte   (.L_s4 - .L_str_tbl) / 2
    .byte   (.L_s5 - .L_str_tbl) / 2
.balign 2
.L_s0: .asciz "mmap64"
.balign 2
.L_s1: .asciz "libandroidloader"
.balign 2
.L_s2: .asciz "_msize"
.balign 2
.L_s3: .asciz "libc.so.3"
.balign 2
.L_s4: .asciz "getrlimit64"
.balign 2
.L_s5: .asciz "libchost"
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

/* Installed into libandroidloader.so libdl_symtab[3] (al_base + 0xa2ac):
 * Tail-call preserving r0, r1, lr, sp for special handles (-3..0). */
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

/* Patched at 0x15A40 (__openat wrapper entry):
 * Convert Linux __O_SYNC (0x00100000) -> O_DSYNC (0x00001000) and mask flags with 0x000fffc3
 * so libchost.so translate_open_flags (0xaae0) does not reject bits 20..22 with EINVAL. */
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
    ldr     r2, [sp, #0x8c]   /* 0x74 + 24 bytes pushed */
    bl      nd_hook_dispatch
    cbz     r0, .L_disp_miss
    str     r0, [sp, #0]      /* pop restores r0 = replacement ptr */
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

/* Hooked at 0x175A8 (relro_strip_copy pre-open: displaced movw r2, #0x1ed).
 * Scans the copied ELF buffer for QNX compatibility rewrites before writing .nrelro twin. */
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
    assert orig[SITE_OPEN_MASK_MOVW:SITE_OPEN_MASK_MOVW + 8] == EXPECTED_OPEN_MASK_BYTES, (
        f"Unexpected __open mask bytes at {hex(SITE_OPEN_MASK_MOVW)}"
    )
    assert orig[SITE_OPENAT_ENTRY:SITE_OPENAT_ENTRY + 4] == EXPECTED_OPENAT_PROLOGUE, (
        f"Unexpected __openat prologue bytes at {hex(SITE_OPENAT_ENTRY)}"
    )
    assert orig[SITE_RELRO_PRE_OPEN:SITE_RELRO_PRE_OPEN + 4] == EXPECTED_RELRO_PRE_OPEN, (
        f"Unexpected relro_strip_copy pre-open bytes at {hex(SITE_RELRO_PRE_OPEN)}"
    )
    for off, old_b, new_b, desc in SOPOOL_PATCHES:
        assert len(old_b) == len(new_b)
        assert orig[off:off + len(old_b)] == old_b, (
            f"Unexpected bytes for {desc} at {hex(off)}: {orig[off:off + len(old_b)].hex()} != {old_b.hex()}"
        )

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
        struct.pack_into("<III", payload, fn_tbl_off,
                         gmap["nd_android_dlsym_tramp"],
                         gmap["nd_malloc_usable_size"],
                         gmap["nd_getrlimit64"])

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
