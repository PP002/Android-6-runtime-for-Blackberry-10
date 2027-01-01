# `libdvm.so` Proportional Concurrent GC Start Margin (`dvm-concstart.bytes`)

- **Target file**: `/system/lib/libdvm.so` (BlackBerry 10 OS `10.3.3.3216`)
- **Stock `cksum`**: `3783597269 941764`
- **Patched `cksum`** (with upstream `DVM_OFF=615028` vtable patch + `DVM_DETACH_OFF=466004` auto-detach patch + `DVM_LINEARALLOC_OFF=437560` LinearAlloc patch + `DVM_FRAG_OFF=666684` fragmentation buffer patch + this patch): `2097040087 941764`
- **Patch offset**: `DVM_CONCSTART_OFF=671332` (`0xa3e64`), length **20 bytes**
- **Binary blob**: `patches/native/dvm-concstart.bytes` (shipped in `payload.zip` as `var/android/ndstage/bin/dvm-concstart.bytes`)
- **Applied by**: `newdroid-overlay.sh` during image preparation
- **Opt-out**: `touch $RD/nd-stock-dvm` and rebuild the overlay image

## Purpose

Stock Android 4.3 Dalvik (`dvmHeapSourceGrowForUtilization` at `0xa3e64..0xa3e74`) hardcodes `CONCURRENT_START = 128 KB` (`subhs r0, r0, #131072`):

```c
if (allowedBytes > 256 * 1024) {
    heap->concurrentStartBytes = allowedBytes - 128 * 1024;
} else {
    heap->concurrentStartBytes = SIZE_MAX;
}
```

On a modern `largeHeap` app with a `245–255 MB` live heap and `64 MB` free headroom, a concurrent GC mark/sweep takes `~1,210 ms`. At `3+ MB/s` allocation rates, `128 KB` of trigger margin is exhausted in `~42 ms` — turning every steady-state `GC_CONCURRENT` into a `910–1,212 ms` `WAIT_FOR_CONCURRENT_GC` stall across 15–22 threads (including the main UI thread).

This 20-byte patch replaces the fixed `128 KB` subtraction with `50%` of the current free headroom:

```c
if (allowedBytes > heap->bytesAllocated) {
    heap->concurrentStartBytes = allowedBytes - ((allowedBytes - heap->bytesAllocated) >> 1);
} else {
    heap->concurrentStartBytes = SIZE_MAX;
}
```

- On a `largeHeap` app with `64 MB` headroom: `GC_CONCURRENT` starts with **`32 MB`** remaining (`256×` more runway than stock `128 KB`), preventing rapid video-switching allocation bursts (`~20 MB/s`) from outrunning the concurrent sweep.
- On small/helper processes with `8 MB` headroom: `GC_CONCURRENT` starts with **`4 MB`** remaining.
- If `allowedBytes <= heap->bytesAllocated`: sets `concurrentStartBytes = SIZE_MAX` (same disabled sentinel as stock).

## Raw Bytes (20 bytes)

- Stock (`0xa3e64` / `671332`): `01 07 50 e3 00 30 e0 33 02 08 40 22 2c 30 84 35 2c 00 84 25`
- Patched (`0xa3e64` / `671332`): `28 10 94 e5 01 10 50 e0 a1 00 40 80 00 00 e0 93 2c 00 84 e5`

## ARM32 Disassembly (`dvmHeapSourceGrowForUtilization`, `0xa3e64..0xa3e74`)

```asm
; r0 = allowedBytes, r4 = gHs (HeapSource*)
a3e64: e5941028    ldr   r1, [r4, #0x28]          ; r1 = heap->bytesAllocated
a3e68: e0501001    subs  r1, r0, r1               ; r1 = freeBytes = allowedBytes - bytesAllocated
a3e6c: 804000a1    subhi r0, r0, r1, lsr #1       ; if (allowedBytes > bytesAllocated) r0 = allowedBytes - (freeBytes >> 1)
a3e70: 93e00000    mvnls r0, #0                   ; else r0 = SIZE_MAX (0xffffffff)
a3e74: e584002c    str   r0, [r4, #0x2c]          ; heap->concurrentStartBytes = r0
```
