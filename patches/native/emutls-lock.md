# GCC `emutls_lock` Static Initializer Fix (`c.so`, `cx.so`, `libzz.so`)

## Root Cause

In upstream `bb10-newdroid` (`r350`), three helper shared libraries under `var/android/ndstage/lib/` contain a GCC-compiled `emutls_lock` (`pthread_mutex_t`, 8 bytes in `.data`) statically initialized to the non-Bionic/QNX unlocked sentinel `{ 0x80000000, 0xffffffff }` (little-endian bytes: `00 00 00 80 ff ff ff ff`).

When called under Android's Bionic `pthread_mutex_lock`, an unlocked mutex is expected to be `{ 0x00000000, 0x00000000 }`. Passing `0x80000000, 0xffffffff` causes contention/deadlock on thread-local storage initialization.

Zeroing the 5 non-zero bytes (`80ffffffff` -> `0000000000`) sets `emutls_lock` to Bionic's `PTHREAD_MUTEX_INITIALIZER` (`0, 0`).

## Exact Locations & Checksums

| Library (in `payload.zip`) | Size | Symbol (`st_size=8`) | Symbol Offset / VMA | Patched Offset (5 B) | Change | Original SHA-256 | Patched SHA-256 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `var/android/ndstage/lib/c.so` | 150656 | `emutls_lock` | `0x17c48` / `0x18c48` | `0x17c4b..0x17c50` | `80ffffffff` -> `0000000000` | `6cca1ea06d5fcf8b8019bf4fcc5a7c68cf1edd1ae12559b9e189bc7861460923` | `0edc972f0f74624fed526d4d06805658053b84354086a76b29028a0e2d7f89fa` |
| `var/android/ndstage/lib/cx.so` | 191832 | `emutls_lock` | `0x1e890` / `0x1f890` | `0x1e893..0x1e898` | `80ffffffff` -> `0000000000` | `7540a3e99dd06336caff3d7d5a04b8826c4fdc039513c97039f97f5b4ec25425` | `0f4631665155b22e7b008bcf43cfff0e302756da631673460ecfce0d53ec012b` |
| `var/android/ndstage/lib/libzz.so` | 61200 | `emutls_lock` | `0x0a04c` / `0x0b04c` | `0x0a04f..0x0a054` | `80ffffffff` -> `0000000000` | `eb44e2d87fd29e143fd7a55c50c7493d5a384c88c3cf12fae99496478390e07b` | `9b7132cb0312e1d10a295c16073fec36e124fe8501c3b00b62af9e5e10a5a11e` |

## Reproducing the Patch

```python
PATCHES = {
    "c.so": 0x17c48,
    "cx.so": 0x1e890,
    "libzz.so": 0x0a04c,
}

for filename, off in PATCHES.items():
    data = bytearray(open(filename, "rb").read())
    assert data[off:off + 8] == bytes.fromhex("00000080ffffffff"), f"unexpected bytes in {filename}"
    data[off:off + 8] = b"\x00" * 8
    open(filename, "wb").write(data)
```

For upstream builds, the cleanest long-term fix is ensuring `emutls_lock` is compiled with Bionic's `PTHREAD_MUTEX_INITIALIZER` (zero-initialized) when building those three libraries.
