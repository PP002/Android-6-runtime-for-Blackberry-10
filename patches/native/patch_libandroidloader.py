#!/usr/bin/env python3
"""Expand libandroidloader.so sopool from 128 to 255 slots (SO_MAX=255).

Compatible with Python 3.2+ and zero external dependencies so the same logic
can run both offline during review/build and on-device inside QNX prep().

Usage:
  python3 patch_libandroidloader.py <input_libandroidloader.so> <output_libandroidloader.so>

Layout changes (file size remains 38,936 bytes; .bss has filesz=0):
  - freelist remains at 0xa748 + 0x308 = 0xaa50
  - socount  remains at 0xa748 + 0x30c = 0xaa54
  - sopool[256] relocated from 0xa748 + 0x310 = 0xaa58 (size 0x9c00)
                              to 0xa748 + 0xc900 = 0x17048 (size 0x13800)
  - PT_LOAD[1] p_memsz: 0xcf6c -> 0x2112c (end 0x16e40 -> 0x2b000)
  - .bss sh_size:       0xcb20 -> 0x20ce0 (end 0x16e40 -> 0x2b000)
  - .dynsym _bss_end__/__end__/_end/__bss_end__: 0x16e40 -> 0x2b000
  - SO_MAX check in alloc_info: 0x80 (128) -> 0xff (255)
"""
import struct
import sys

EXPECTED_SIZE = 38936

# (offset, expected_bytes_hex, new_bytes_hex, description)
CODE_PATCHES = [
    (0x1948, "802b",     "ff2b",     "alloc_info: cmp r3, #0x80 -> #0xff"),
    (0x1994, "04f54472", "04f54942", "alloc_info: add.w r2, r4, #0x310 -> #0xc900"),
    (0x1eba, "03f54473", "03f54943", "reloc_library: add.w r3, r3, #0x310 -> #0xc900"),
    (0x1ebe, "03f51c42", "03f59c32", "reloc_library: add.w r2, r3, #0x9c00 -> #0x13800"),
    (0x4b86, "0af5447a", "0af5494a", "unload_library: add.w r10, r10, #0x310 -> #0xc900"),
    (0x4b92, "0af51c43", "0af59c33", "unload_library: add.w r3, r10, #0x9c00 -> #0x13800"),
]

# (offset, expected_u32, new_u32, description)
U32_PATCHES = [
    (0x68,   0x0000cf6c, 0x0002112c, "ph[1].p_memsz"),
    (0x978c, 0x0000cb20, 0x00020ce0, "sh[21] (.bss) sh_size"),
    (0x60c,  0x00016e40, 0x0002b000, "dynsym _bss_end__"),
    (0x6dc,  0x00016e40, 0x0002b000, "dynsym __end__"),
    (0x7ec,  0x00016e40, 0x0002b000, "dynsym _end"),
    (0x89c,  0x00016e40, 0x0002b000, "dynsym __bss_end__"),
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
    for off, old_hex, new_hex, desc in CODE_PATCHES:
        old_b = bytearray.fromhex(old_hex)
        new_b = bytearray.fromhex(new_hex)
        if len(old_b) != len(new_b):
            raise ValueError("%s length mismatch" % desc)
        cur = bytes(buf[off:off + len(old_b)])
        if cur != bytes(old_b):
            raise ValueError("%s @ 0x%x: got %s, expected %s" % (
                desc, off, cur.hex(), old_hex))
        buf[off:off + len(new_b)] = new_b
    return bytes(buf)


def main():
    if len(sys.argv) != 3:
        sys.stderr.write("Usage: %s <input_libandroidloader.so> <output_libandroidloader.so>\n" % sys.argv[0])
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
