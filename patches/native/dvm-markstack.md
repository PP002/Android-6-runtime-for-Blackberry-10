# `libdvm.so` Mark-Stack Sizing Patch (`dvm-markstack.bytes`)

- **Target file**: `/system/lib/libdvm.so` (BlackBerry 10 OS `10.3.3.3216`)
- **Stock `cksum`**: `3783597269 941764`
- **Patched `cksum`** (with upstream `DVM_OFF=615028` vtable patch + `DVM_DETACH_OFF=466004` auto-detach patch + `DVM_LINEARALLOC_OFF=437560` LinearAlloc patch + `DVM_FRAG_OFF=666684` fragmentation buffer patch + `DVM_CONCSTART_OFF=671332` proportional `CONCURRENT_START` patch + this patch): `124496507 941764`
- **Patch offset**: `DVM_MARKSTACK_OFF=668360` (`0xa32c8`), length **12 bytes**
- **Binary blob**: `patches/native/dvm-markstack.bytes` (shipped in `payload.zip` as `var/android/ndstage/bin/dvm-markstack.bytes`)
- **Applied by**: `newdroid-overlay.sh` during image preparation
- **Opt-out**: `touch $RD/nd-stock-dvm` and rebuild the overlay image

## Purpose

In stock Android 4.3 Dalvik (`dvmHeapSourceStartup` at `0xa32c4..0xa32d0`), `dalvik-mark-stack` is allocated at `(maximumSize * 4) / 12 = maximumSize / 3`. On a `-Xmx384m` heap, that reserves **`128.0 MB`** of contiguous 32-bit virtual address space (capacity for 32M simultaneous gray object pointers) in every Dalvik process, even though actual peak gray-pointer depth is `< 2 MB`.

On memory-intensive apps loading an embedded web engine, native media decoders, and 30+ DEX files inside BB10's 2 GB user VA space, wasting `128 MB` on `dalvik-mark-stack` pushes peak VSS past `1875 MB`, leaving no contiguous hole for `7.9 MB` (`1440×1440×4`) graphics surfaces or `2 MB` PartitionAlloc superpages — resulting in `gralloc_map: Not enough memory`, `GL error 0x505`, and `SIGTRAP` OOM aborts.

This 12-byte patch changes the mark-stack size calculation from `maximumSize / 3` to **`maximumSize >> 4` (`1/16`)**:
- At `-Xmx384m`: `24.0 MB` (capacity for 6.29M simultaneous gray object pointers) — reclaiming **`104.0 MB` VA** in every process while remaining exact 4 KB page-aligned for any multiple-of-16 MB heap.
- At `-Xmx192m`: `12.0 MB` (capacity for 3.14M simultaneous gray object pointers).

## Raw Bytes (12 bytes)

- Stock (`0xa32c8` / `668360`): `0c10a0e30001a0e102fdfdeb`
- Patched (`0xa32c8` / `668360`): `2002a0e10000a0e10000a0e1`

## ARM32 Disassembly (`dvmHeapSourceStartup`, `0xa32c4..0xa32d4`)

```asm
; r4 = gHs (HeapSource*), [r4, #0x8] = heap->maximumSize
; Stock:
;   a32c4: e5940008    ldr   r0, [r4, #0x8]   ; r0 = maximumSize
;   a32c8: e3a0100c    mov   r1, #12          ; divisor = 12
;   a32cc: e1a00100    lsl   r0, r0, #2       ; r0 = maximumSize * 4
;   a32d0: ebfdfd02    bl    __udivsi3        ; r0 = (maximumSize * 4) / 12
;
; Patched:
a32c4: e5940008    ldr   r0, [r4, #0x8]       ; r0 = maximumSize
a32c8: e1a00220    lsr   r0, r0, #4           ; r0 = maximumSize / 16 (24 MB at -Xmx384m)
a32cc: e1a00000    nop
a32d0: e1a00000    nop
```
