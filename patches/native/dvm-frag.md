# `libdvm.so` Fragmentation Expansion Buffer Patch (`dvm-frag.bytes`)

- **Target file**: `/system/lib/libdvm.so` (BlackBerry 10 OS `10.3.3.3216`)
- **Stock `cksum`**: `3783597269 941764`
- **Patched `cksum`** (with `dvm-ppfinal.bytes` + `dvm-detach.bytes` + `dvm-linearalloc.bytes` + `dvm-concstart.bytes` + this patch): `2097040087 941764`
- **Patch offset**: `DVM_FRAG_OFF=666684` (`0xa2c3c`), length **44 bytes**
- **Binary blob**: `patches/native/dvm-frag.bytes` (shipped in `payload.zip` as `var/android/ndstage/bin/dvm-frag.bytes`)
- **Applied by**: `newdroid-overlay.sh` during image preparation
- **Opt-out**: `touch $RD/nd-stock-dvm` and rebuild the overlay image

## Purpose

In Android 4.3 Dalvik (`setIdealFootprint()` at `0xa2c3c..0xa2c64`), when `softLimit < current_footprint`, Dalvik calls `mspace_set_footprint_limit(msp, current_footprint)` and sets `hs->softLimit = SIZE_MAX`. That leaves **zero bytes** of expansion room in `mspace` for large contiguous `4–10 MB` allocations (such as video frame buffers and decoded bitmaps) inside a fragmented non-compacting heap — triggering repeated `400–821 ms` stop-the-world `GC_FOR_ALLOC` pauses even when `32%` (`~84 MB`) of total heap is free.

This 44-byte patch sets `mspace_footprint_limit` to:

```c
limit = min(max(softLimit, current_footprint + 32 * 1024 * 1024), heap->maximumSize);
mspace_set_footprint_limit(heap->msp, limit);
hs->softLimit = softLimit;
```

- `hs->softLimit` is always preserved so `dvmHeapSourceAlloc()` continues enforcing `bytesAllocated + n <= softLimit` and `dvmHeapSourceGrowForUtilization()` continues sizing against `softLimit`.
- Fragmented `4–10 MB` allocations succeed immediately in `mspace` without triggering STW `GC_FOR_ALLOC` storms.

## Raw Bytes (44 bytes)

- Stock (`0xa2c3c` / `666684`): `0010a0e10700a0e1010055e10200002af005feeb145084e5030000ea0510a0e1ec05feeb0030e0e3143084e5`
- Patched (`0xa2c3c` / `666684`): `021480e2050051e10510a031242094e5020051e10210a0810700a0e1ed05feeb145084e50000a0e10000a0e1`

## ARM32 Disassembly (`setIdealFootprint`, `0xa2c3c..0xa2c64`)

```asm
; r0 = current_footprint, r4 = gHs (HeapSource*), r5 = softLimit, r7 = heap->msp
a2c3c: e2801402    add   r1, r0, #33554432    ; current_footprint + 32 MB
a2c40: e1510005    cmp   r1, r5               ; vs softLimit
a2c44: 31a01005    movlo r1, r5               ; max(softLimit, current_footprint + 32 MB)
a2c48: e5942024    ldr   r2, [r4, #0x24]      ; heap->maximumSize
a2c4c: e1510002    cmp   r1, r2               ; vs maximumSize
a2c50: 81a01002    movhi r1, r2               ; cap at maximumSize
a2c54: e1a00007    mov   r0, r7               ; heap->msp
a2c58: ebfe05ed    bl    0x24414              ; mspace_set_footprint_limit
a2c5c: e5845014    str   r5, [r4, #0x14]      ; hs->softLimit = softLimit
a2c60: e1a00000    nop
a2c64: e1a00000    nop
```
