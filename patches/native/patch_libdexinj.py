#!/usr/bin/env python3
"""Patch libdexinj.so (fg_fork_begin.part.0 & fg_fork_end) to prevent QNX _fork vs dlopen AB-BA deadlock.

Usage:
    python3 patch_libdexinj.py <input_so_or_payload_zip> <output_so> [--clang PATH] [--objdump PATH]

If the input file is a ZIP archive (such as upstream r350 payload.zip), the script
extracts `var/android/ndstage/lib/libdexinj.so` from it automatically.
"""
import argparse
import os
import re
import shutil
import struct
import subprocess
import tempfile
import zipfile

ZIP_MEMBER = "var/android/ndstage/lib/libdexinj.so"
EXPECTED_SIZE = 470996

ADDR_FG_BEGIN = 0x11160
SIZE_FG_BEGIN = 0x278  # 632 bytes (0x11160..0x113d8)
ADDR_FG_END = 0x113d8
SIZE_FG_END = 0xd0     # 208 bytes (0x113d8..0x114a8)

ASM = r'''
.syntax unified
.thumb
.arch armv7-a

.set ADDR_FG_BEGIN,     0x11160
.set ADDR_FG_END,       0x113d8

.set G_FG_MU,           0x5a4c8
.set G_DL_LIST_MU,      0x5b148
.set G_FG_FORKING,      0x5c038
.set G_FG_WARN,         0x5d1f0
.set STR_LIBC,          0x46944
.set STR_WAITED,        0x49764
.set DATA_MUCV_INIT,    0x500c8

.section .text, "ax", %progbits

.global fg_fork_begin_new
.thumb_func
fg_fork_begin_new:
    push.w  {r4, r5, r6, r7, r8, r9, r10, lr}
    sub     sp, #16

    ldr     r4, .L_off_fg_mu
.L_pc_fg_mu:
    add     r4, pc
    ldr     r5, .L_off_fg_forking
.L_pc_fg_forking:
    add     r5, pc
    ldr     r6, .L_off_dl_mu
.L_pc_dl_mu:
    add     r6, pc

    ldr     r7, [r6, #0]
    ldr     r8, [r6, #4]
    cbz     r7, .L_resolve_dl
    cmp     r8, #0
    bne     .L_resolved
.L_resolve_dl:
    ldr     r0, .L_off_str_libc
.L_pc_str_libc:
    add     r0, pc
    movs    r1, #2
    blx     plt_dlopen
    cbz     r0, .L_resolved
    mov     r9, r0
    adr.w   r1, .L_str_dl_list_mutex
    blx     plt_dlsym
    mov     r7, r0
    mov     r0, r9
    adr.w   r1, .L_str_trylock
    blx     plt_dlsym
    mov     r8, r0
    cbz     r7, .L_resolved
    cmp     r8, #0
    beq     .L_resolved
    str     r8, [r6, #4]
    dmb     ish
    str     r7, [r6, #0]
.L_resolved:

    movs    r0, #0
    mov     r1, sp
    blx     plt_clock_gettime
    ldr     r3, [sp, #0]
    adds    r3, #2
    str     r3, [sp, #0]
    mov.w   r9, #0

.L_loop:
    mov     r0, r4
    blx     plt_mutex_lock
    ldr     r3, [r5, #0]
    adds    r3, #1
    str     r3, [r5, #0]
    b       .L_chk_inflight
.L_wait_inflight:
    add.w   r0, r4, #8
    mov     r1, r4
    mov     r2, sp
    blx     plt_cond_timedwait
    cmp.w   r0, #260
    bne     .L_chk_inflight
    mov.w   r9, #1
    b       .L_wait_done
.L_chk_inflight:
    ldr     r3, [r5, #4]
    cmp     r3, #0
    bgt     .L_wait_inflight
.L_wait_done:
    mov     r0, r4
    blx     plt_mutex_unlock

    cbz     r7, .L_ret_1
    cmp     r8, #0
    beq     .L_ret_1

    mov     r0, r7
    blx     r8
    cbz     r0, .L_ret_3

    mov     r0, r4
    blx     plt_mutex_lock
    ldr     r3, [r5, #0]
    cmp     r3, #0
    ble     .L_bcast_rel
    subs    r3, #1
    str     r3, [r5, #0]
.L_bcast_rel:
    add.w   r0, r4, #8
    blx     plt_cond_bcast
    mov     r0, r4
    blx     plt_mutex_unlock

    mov     r0, r7
    blx     plt_mutex_lock
    cbnz    r0, .L_lock_fail

    mov     r0, r4
    blx     plt_mutex_lock
    ldr     r3, [r5, #4]
    cmp     r3, #0
    ble     .L_take_both
    cmp     r9, #0
    bne     .L_take_both
    mov     r0, r4
    blx     plt_mutex_unlock
    mov     r0, r7
    blx     plt_mutex_unlock
    b       .L_loop

.L_take_both:
    ldr     r3, [r5, #0]
    adds    r3, #1
    str     r3, [r5, #0]
    mov     r0, r4
    blx     plt_mutex_unlock
    b       .L_ret_3

.L_lock_fail:
    mov     r0, r4
    blx     plt_mutex_lock
    ldr     r3, [r5, #0]
    adds    r3, #1
    str     r3, [r5, #0]
    mov     r0, r4
    blx     plt_mutex_unlock
.L_ret_1:
    movs    r10, #1
    b       .L_maybe_warn
.L_ret_3:
    movs    r10, #3
.L_maybe_warn:
    cmp     r9, #0
    beq     .L_exit_begin
    ldr     r2, .L_off_fg_warn
.L_pc_fg_warn:
    add     r2, pc
    ldr     r3, [r2, #0]
    cmp     r3, #2
    bgt     .L_exit_begin
    adds    r1, r3, #1
    str     r1, [r2, #0]
    ldr     r0, .L_off_str_waited
.L_pc_str_waited:
    add     r0, pc
    ldr     r1, [r5, #4]
    bl      fn_lg
.L_exit_begin:
    mov     r0, r10
    add     sp, #16
    pop.w   {r4, r5, r6, r7, r8, r9, r10, pc}

.balign 4
.L_off_fg_mu:       .word G_FG_MU       - (ADDR_FG_BEGIN + (.L_pc_fg_mu       - fg_fork_begin_new) + 4)
.L_off_fg_forking:  .word G_FG_FORKING  - (ADDR_FG_BEGIN + (.L_pc_fg_forking  - fg_fork_begin_new) + 4)
.L_off_dl_mu:       .word G_DL_LIST_MU  - (ADDR_FG_BEGIN + (.L_pc_dl_mu       - fg_fork_begin_new) + 4)
.L_off_str_libc:    .word STR_LIBC      - (ADDR_FG_BEGIN + (.L_pc_str_libc    - fg_fork_begin_new) + 4)
.L_off_fg_warn:     .word G_FG_WARN     - (ADDR_FG_BEGIN + (.L_pc_fg_warn     - fg_fork_begin_new) + 4)
.L_off_str_waited:  .word STR_WAITED    - (ADDR_FG_BEGIN + (.L_pc_str_waited  - fg_fork_begin_new) + 4)
.L_str_dl_list_mutex: .asciz "_dl_list_mutex"
.balign 4
.L_str_trylock:       .asciz "pthread_mutex_trylock"
.balign 4
.global fg_fork_begin_size
.set fg_fork_begin_size, . - fg_fork_begin_new

.global fg_fork_end_new
.thumb_func
fg_fork_end_new:
    push    {r4, r5, r6, lr}
    mov     r4, r0
    cbz     r1, .L_child

    tst     r4, #2
    beq     .L_chk_bit0
    ldr     r3, .L_end_off_dl_mu
.L_end_pc_dl_mu:
    add     r3, pc
    ldr     r0, [r3, #0]
    cbz     r0, .L_chk_bit0
    blx     plt_mutex_unlock

.L_chk_bit0:
    tst     r4, #1
    beq     .L_end_ret
    ldr     r5, .L_end_off_fg_mu
.L_end_pc_fg_mu:
    add     r5, pc
    mov     r0, r5
    blx     plt_mutex_lock
    ldr     r6, .L_end_off_fg_forking
.L_end_pc_fg_forking:
    add     r6, pc
    ldr     r3, [r6, #0]
    cmp     r3, #0
    ble     .L_end_bcast
    subs    r3, #1
    str     r3, [r6, #0]
.L_end_bcast:
    add.w   r0, r5, #8
    blx     plt_cond_bcast
    mov     r0, r5
    blx     plt_mutex_unlock
.L_end_ret:
    pop     {r4, r5, r6, pc}

.L_child:
    ldr     r2, .L_end_off_tpl
.L_end_pc_tpl:
    add     r2, pc
    ldr     r3, .L_end_off_fg_mu2
.L_end_pc_fg_mu2:
    add     r3, pc
    ldmia   r2!, {r0, r1, r4, r5}
    stmia   r3!, {r0, r1, r4, r5}
    ldr     r6, .L_end_off_fg_forking2
.L_end_pc_fg_forking2:
    add     r6, pc
    movs    r0, #0
    str     r0, [r6, #0]
    bl      fn_fg_depth
    cmp     r0, #0
    it      ne
    movne   r0, #1
    str     r0, [r6, #4]
    pop     {r4, r5, r6, pc}

.balign 4
.L_end_off_dl_mu:       .word G_DL_LIST_MU   - (ADDR_FG_END + (.L_end_pc_dl_mu       - fg_fork_end_new) + 4)
.L_end_off_fg_mu:       .word G_FG_MU        - (ADDR_FG_END + (.L_end_pc_fg_mu       - fg_fork_end_new) + 4)
.L_end_off_fg_forking:  .word G_FG_FORKING   - (ADDR_FG_END + (.L_end_pc_fg_forking  - fg_fork_end_new) + 4)
.L_end_off_tpl:         .word DATA_MUCV_INIT - (ADDR_FG_END + (.L_end_pc_tpl         - fg_fork_end_new) + 4)
.L_end_off_fg_mu2:      .word G_FG_MU        - (ADDR_FG_END + (.L_end_pc_fg_mu2      - fg_fork_end_new) + 4)
.L_end_off_fg_forking2: .word G_FG_FORKING   - (ADDR_FG_END + (.L_end_pc_fg_forking2 - fg_fork_end_new) + 4)
.global fg_fork_end_size
.set fg_fork_end_size, . - fg_fork_end_new
'''

SYMS = {
    "plt_clock_gettime":  (0x6460, True),
    "plt_cond_bcast":     (0x66e8, True),
    "plt_dlopen":         (0x67c4, True),
    "plt_dlsym":          (0x6848, True),
    "plt_mutex_unlock":   (0x68e8, True),
    "plt_mutex_lock":     (0x6948, True),
    "plt_cond_timedwait": (0x69e8, True),
    "fn_fg_depth":        (0x8da8, False),
    "fn_lg":              (0x9a70, False),
}


def encode_thumb_bl_blx(pc: int, target: int, is_blx: bool) -> bytes:
    if is_blx:
        base = (pc + 4) & ~3
        diff = target - base
        assert (diff & 3) == 0, f"blx target not aligned: {hex(target)}"
    else:
        diff = target - (pc + 4)
        assert (diff & 1) == 0, f"bl target not halfword aligned: {hex(target)}"
    assert -(1 << 24) <= diff < (1 << 24), f"branch out of range: {diff}"
    s = (diff >> 24) & 1
    i1 = (diff >> 23) & 1
    i2 = (diff >> 22) & 1
    j1 = (~(i1 ^ s)) & 1
    j2 = (~(i2 ^ s)) & 1
    imm10 = (diff >> 12) & 0x3ff
    imm11 = (diff >> 1) & 0x7ff
    hw1 = 0xF000 | (s << 10) | imm10
    if is_blx:
        imm11 &= ~1
        hw2 = 0xC000 | (j1 << 13) | (j2 << 11) | imm11
    else:
        hw2 = 0xD000 | (j1 << 13) | (j2 << 11) | imm11
    return struct.pack("<HH", hw1, hw2)


def read_input_so(path: str) -> bytes:
    if zipfile.is_zipfile(path):
        with zipfile.ZipFile(path, "r") as zf:
            return zf.read(ZIP_MEMBER)
    with open(path, "rb") as f:
        return f.read()


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Patch libdexinj.so to prevent QNX _fork vs dlopen AB-BA deadlock."
    )
    parser.add_argument("input", help="Path to upstream libdexinj.so or payload.zip")
    parser.add_argument("output", help="Path to write patched libdexinj.so")
    parser.add_argument(
        "--clang",
        default=shutil.which("clang") or "/usr/bin/clang",
        help="Path to clang supporting -target armv7-none-eabi",
    )
    parser.add_argument(
        "--objdump",
        default=shutil.which("objdump") or "/usr/bin/objdump",
        help="Path to objdump supporting ARM Thumb disassembly",
    )
    args = parser.parse_args()

    orig_bytes = read_input_so(args.input)
    assert len(orig_bytes) == EXPECTED_SIZE, (
        f"Unexpected libdexinj.so size: {len(orig_bytes)} (expected {EXPECTED_SIZE})"
    )
    so = bytearray(orig_bytes)

    with tempfile.TemporaryDirectory() as td:
        s_path = os.path.join(td, "patch.s")
        o_path = os.path.join(td, "patch.o")
        with open(s_path, "w", encoding="utf-8") as f:
            f.write(ASM)
        subprocess.run(
            [args.clang, "-target", "armv7-none-eabi", "-mthumb", "-c", s_path, "-o", o_path],
            check=True,
        )
        obj = open(o_path, "rb").read()

    e_shoff = struct.unpack_from("<I", obj, 32)[0]
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", obj, 46)
    shs = [struct.unpack_from("<10I", obj, e_shoff + i * e_shentsize) for i in range(e_shnum)]
    shstr = obj[shs[e_shstrndx][4]:shs[e_shstrndx][4] + shs[e_shstrndx][5]]

    def sec_name(idx: int) -> str:
        off = shs[idx][0]
        return shstr[off:shstr.find(b"\x00", off)].decode()

    sec = {sec_name(i): shs[i] for i in range(e_shnum)}
    text_sh = sec[".text"]
    text = obj[text_sh[4]:text_sh[4] + text_sh[5]]
    sym_sh = sec[".symtab"]
    str_sh = sec[".strtab"]
    strtab = obj[str_sh[4]:str_sh[4] + str_sh[5]]

    syms = []
    sym_by_name = {}
    for off in range(sym_sh[4], sym_sh[4] + sym_sh[5], 16):
        st_name, st_val, _sz, _info, _other, _shndx = struct.unpack_from("<IIIBBH", obj, off)
        nm = strtab[st_name:strtab.find(b"\x00", st_name)].decode()
        syms.append((nm, st_val))
        sym_by_name[nm] = st_val

    begin_off = sym_by_name["fg_fork_begin_new"] & ~1
    begin_sz = sym_by_name["fg_fork_begin_size"]
    end_off = sym_by_name["fg_fork_end_new"] & ~1
    end_sz = sym_by_name["fg_fork_end_size"]
    assert begin_sz <= SIZE_FG_BEGIN, f"fg_fork_begin_new overflow: {begin_sz} > {SIZE_FG_BEGIN}"
    assert end_sz <= SIZE_FG_END, f"fg_fork_end_new overflow: {end_sz} > {SIZE_FG_END}"
    print(f"fg_fork_begin_new: {begin_sz}/{SIZE_FG_BEGIN} bytes")
    print(f"fg_fork_end_new:   {end_sz}/{SIZE_FG_END} bytes")

    so[ADDR_FG_BEGIN:ADDR_FG_BEGIN + SIZE_FG_BEGIN] = b"\x00\xbf" * (SIZE_FG_BEGIN // 2)
    so[ADDR_FG_END:ADDR_FG_END + SIZE_FG_END] = b"\x00\xbf" * (SIZE_FG_END // 2)
    so[ADDR_FG_BEGIN:ADDR_FG_BEGIN + begin_sz] = text[begin_off:begin_off + begin_sz]
    so[ADDR_FG_END:ADDR_FG_END + end_sz] = text[end_off:end_off + end_sz]

    rel_sh = sec[".rel.text"]
    for off in range(rel_sh[4], rel_sh[4] + rel_sh[5], 8):
        r_off, r_info = struct.unpack_from("<II", obj, off)
        r_type = r_info & 0xff
        r_sym = r_info >> 8
        nm = syms[r_sym][0]
        assert r_type == 10, f"Unexpected reloc type {r_type} for {nm}"
        target, is_blx = SYMS[nm]
        if begin_off <= r_off < begin_off + begin_sz:
            va = ADDR_FG_BEGIN + (r_off - begin_off)
        else:
            va = ADDR_FG_END + (r_off - end_off)
        so[va:va + 4] = encode_thumb_bl_blx(va, target, is_blx)

    assert len(so) == EXPECTED_SIZE
    out_dir = os.path.dirname(os.path.abspath(args.output))
    if out_dir:
        os.makedirs(out_dir, exist_ok=True)
    with open(args.output, "wb") as f:
        f.write(so)
    print(f"Wrote {args.output} ({len(so)} bytes)")

    # Verify disassembly, all branches, all PC-rel targets, and embedded strings
    dis = subprocess.check_output(
        [args.objdump, "-d", "--start-address=0x11160", "--stop-address=0x114a8", args.output],
        text=True,
    )
    expected_calls = {
        "blx\t0x67c4 <dlopen@plt>",
        "blx\t0x6848 <dlsym@plt>",
        "blx\t0x6460 <clock_gettime@plt>",
        "blx\t0x6948 <pthread_mutex_lock@plt>",
        "blx\t0x69e8 <pthread_cond_timedwait@plt>",
        "blx\t0x68e8 <pthread_mutex_unlock@plt>",
        "blx\t0x66e8 <pthread_cond_broadcast@plt>",
        "bl\t0x9a70 <lg>",
        "bl\t0x8da8 <fg_depth>",
    }
    found_calls = set()
    for line in dis.splitlines():
        if "\tblx\t0x" in line or "\tbl\t0x" in line:
            m = re.search(r'(blx?\s+0x[0-9a-f]+\s+<[^>]+>)', line)
            assert m, f"Unresolved branch in: {line}"
            found_calls.add(m.group(1))
        elif "\tblx\t" in line:
            assert "blx\tr8" in line, f"Unexpected indirect blx: {line}"
    assert found_calls == expected_calls, f"Call mismatch: {found_calls ^ expected_calls}"

    lines = dis.splitlines()
    pc_targets = []
    for i, line in enumerate(lines):
        m = re.search(r'^\s*([0-9a-f]+):.*ldr(?:\.w)?\s+(r\d+),\s+\[pc.*@\s+0x([0-9a-f]+)', line)
        if m:
            reg = m.group(2)
            pool_addr = int(m.group(3), 16)
            word_val = struct.unpack_from("<I", so, pool_addr)[0]
            add_pc = int(lines[i + 1].split(":")[0].strip(), 16)
            assert f"add\t{reg}, pc" in lines[i + 1], f"Expected add {reg}, pc at {lines[i + 1]}"
            pc_targets.append(hex((add_pc + 4 + word_val) & 0xffffffff))
    assert pc_targets == [
        "0x5a4c8", "0x5c038", "0x5b148", "0x46944", "0x5d1f0", "0x49764",
        "0x5b148", "0x5a4c8", "0x5c038", "0x500c8", "0x5a4c8", "0x5c038",
    ], f"PC-relative target mismatch: {pc_targets}"

    for line in lines:
        if "adr.w" in line:
            pc_addr = int(line.split(":")[0].strip(), 16)
            imm = int(line.split("#")[-1].strip())
            str_addr = ((pc_addr + 4) & ~3) + imm
            s = so[str_addr:so.find(b"\x00", str_addr)].decode()
            assert s in ("_dl_list_mutex", "pthread_mutex_trylock"), f"Unexpected string: {s!r}"

    print("ALL DISASSEMBLY CHECKS PASSED!")


if __name__ == "__main__":
    main()
