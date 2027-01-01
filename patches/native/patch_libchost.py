#!/usr/bin/env python3
"""Emulate Linux SOCK_CLOEXEC and SOCK_NONBLOCK in BB10 libchost.so.

BB10's /system/lib/libchost.so translates Linux socket types in
translate_sock_type (0x10f98), which only accepts 1..5 and maps any type
with SOCK_CLOEXEC (0x80000) or SOCK_NONBLOCK (0x800) to -1. QNX socket()
then fails with EPROTONOSUPPORT (Linux errno 93 / -93) instead of EINVAL (22),
preventing callers that expect Linux socket flags or EINVAL fallback from
opening connections.

This patch extends PT_LOAD[0] (PF_R|PF_X) to map the zero-filled cave at
0x13850..0x13980, places Thumb-2 wrappers for host_socket (0x112f4),
host_socketpair (0x1135c), host___fcntl64 F_SETFD (0x0bcb2), and
host_pipe/host_pipe2 (0x0c074, 0x0c0bc -> socketpair(AF_UNIX, SOCK_STREAM)
without shutdown(), falling back to real QNX pipe() on error to avoid the
500-FD system-wide /proc/boot/pipe limit). Socket wrappers strip
SOCK_CLOEXEC | SOCK_NONBLOCK before calling the original implementation and
apply FD_CLOEXEC (F_SETFD=2, arg=1) and QNX O_NONBLOCK (0x80 via F_GETFL=3 /
F_SETFL=4) through ARM PLT[fcntl] (0x6d08 -> GOT 0x1555c) when the call
succeeds.

Compatible with Python 3.2+ and zero external dependencies so the same logic
runs offline and on-device inside QNX prep().

Usage:
  python3 patch_libchost.py <input_libchost.so> <output_libchost.so>
"""
import struct
import sys

EXPECTED_SIZE = 86152
CAVE_OFF = 0x13850
CAVE_END = 0x13980

# Verified Thumb-2 cave stub at VA 0x13850 (270 bytes):
#   0x13850: nd_host_socket(domain, type, protocol)
#   0x1387e: orig_host_socket trampoline (-> 0x112fa)
#   0x13888: nd_host_socketpair(domain, type, protocol, sv)
#   0x138c0: orig_host_socketpair trampoline (-> 0x11362)
#   0x138ca: nd_apply_sock_flags(fd, linux_sock_flags)
#   0x13902: nd_fcntl_setfd (POSIX/Linux: return 0 on success instead of old QNX fd flags)
#   0x13914: nd_pipe_via_socketpair(fds) (socketpair(AF_UNIX, SOCK_STREAM, 0, fds), fallback pipe(fds))
#   0x13930: nd_getsockopt_dispatch (SO_ERROR=0x1007 -> translate QNX errno via _convert_libc_errno)
# Calls ARM PLT[fcntl] at 0x6d08 (GOT 0x1555c), PLT[socketpair] at 0x629c (GOT 0x151f4),
# PLT[pipe] at 0x5f68 (GOT 0x150e8), PLT[getsockopt] at 0x6764, PLT[_convert_libc_errno] at 0x674c.
STUB_HEX = (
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

# (offset, expected_u32, new_u32, description)
U32_PATCHES = [
    (0x44, 0x00013850, CAVE_END, "ph[0].p_filesz"),
    (0x48, 0x00013850, CAVE_END, "ph[0].p_memsz"),
]

# (offset, expected_hex, new_hex, description)
HOOK_PATCHES = [
    (0x112f4, "0346a0f10100", "02f0acba00bf", "host_socket: b.w nd_host_socket; nop"),
    (0x1135c, "052908bf0221", "02f094ba00bf", "host_socketpair: b.w nd_host_socketpair; nop"),
    (0x0bcb2, "0221224647e1", "07f026be00bf", "host___fcntl64 F_SETFD: b.w nd_fcntl_setfd; nop"),
    (0x0c074, "f9f778ef", "07f04efc", "host_pipe: bl nd_pipe_via_socketpair"),
    (0x0c0bc, "f9f754ef", "07f02afc", "host_pipe2: bl nd_pipe_via_socketpair"),
    (0x11bdc, "41f207039a4240d0", "01f0a8be00bf00bf", "host_getsockopt SO_ERROR: b.w nd_getsockopt_dispatch; nop; nop"),
]


def patch_bytes(raw):
    if len(raw) != EXPECTED_SIZE:
        raise ValueError("unexpected size %d (expected %d)" % (len(raw), EXPECTED_SIZE))
    buf = bytearray(raw)
    for off, old_u32, new_u32, desc in U32_PATCHES:
        cur = struct.unpack_from("<I", buf, off)[0]
        if cur != old_u32:
            raise ValueError("%s @ 0x%x: got 0x%x, expected 0x%x" % (desc, off, cur, old_u32))
        struct.pack_into("<I", buf, off, new_u32)
    for b in buf[CAVE_OFF:CAVE_END]:
        if b != 0:
            raise ValueError("RX cave 0x%x..0x%x is not zero-filled" % (CAVE_OFF, CAVE_END))
    stub = bytearray.fromhex(STUB_HEX)
    if len(stub) > (CAVE_END - CAVE_OFF):
        raise ValueError("stub too large (%d > %d)" % (len(stub), CAVE_END - CAVE_OFF))
    buf[CAVE_OFF:CAVE_OFF + len(stub)] = stub
    for off, old_hex, new_hex, desc in HOOK_PATCHES:
        old_b = bytearray.fromhex(old_hex)
        new_b = bytearray.fromhex(new_hex)
        cur = bytes(buf[off:off + len(old_b)])
        if cur != bytes(old_b):
            raise ValueError("%s @ 0x%x: got %s, expected %s" % (desc, off, cur.hex(), old_hex))
        buf[off:off + len(new_b)] = new_b
    return bytes(buf)


def main():
    if len(sys.argv) != 3:
        sys.stderr.write("Usage: %s <input_libchost.so> <output_libchost.so>\n" % sys.argv[0])
        sys.exit(2)
    inp, outp = sys.argv[1], sys.argv[2]
    f = open(inp, "rb")
    try:
        raw = f.read()
    finally:
        f.close()
    patched = patch_bytes(raw)
    f = open(outp, "wb")
    try:
        f.write(patched)
    finally:
        f.close()
    sys.stdout.write("Wrote %s (%d bytes)\n" % (outp, len(patched)))


if __name__ == "__main__":
    main()
