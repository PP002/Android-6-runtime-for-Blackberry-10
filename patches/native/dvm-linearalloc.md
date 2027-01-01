# `libdvm.so` Dalvik `LinearAlloc` Expansion Patch (`32 MB -> 96 MB`)

- **Target file**: `/system/lib/libdvm.so` (BlackBerry 10 OS `10.3.3.3216`)
- **Stock `cksum`**: `3783597269 941764`
- **Patched `cksum`** (with upstream `DVM_OFF=615028` vtable patch + `DVM_DETACH_OFF=466004` auto-detach patch + this patch): `2964267006 941764`
- **Patch offset**: `DVM_LINEARALLOC_OFF=437560` (`0x6ad38`), length **4 bytes**
- **Binary blob**: `patches/native/dvm-linearalloc.bytes` (shipped in `payload.zip` as `var/android/ndstage/bin/dvm-linearalloc.bytes`)
- **Applied by**: `newdroid-overlay.sh` during image preparation
- **Opt-out**: `touch $RD/nd-stock-dvm` and rebuild the overlay image

## Purpose

Stock BlackBerry 10 Dalvik allocates a fixed `32 MB` (`0x02000000`, `33554432` bytes) `LinearAlloc` region inside `dvmLinearAllocCreate`. Large multi-dex apps (30+ DEX files) exceed 32 MB of class/method metadata during startup and abort with:

```text
E/dalvikvm: LinearAlloc exceeded capacity (33554432), last=...
E/dalvikvm: VM aborting
```

Raising `pHdr->mapLength` from `32 MB` to **`96 MB`** (`0x06000000`, `100663296` bytes) gives large multi-dex apps ample headroom. Because `dvmLinearAllocCreate` maps the region with `MAP_PRIVATE | MAP_ANON | MAP_LAZY` (`flags=0x80082`) and immediately applies `mprotect(..., PROT_NONE)`, unused pages consume **zero physical RAM** (only `+64 MB` of virtual address reservation, leaving `+28 MB` net 32-bit VA headroom over upstream thanks to `-Xmx320m` saving `~92 MB` vs upstream `384m`).

Every other routine (`dvmLinearAlloc`, `dvmLinearAllocDestroy`, `dvmLinearAllocDump`, `dvmLinearAllocContains`) reads `pHdr->mapLength` dynamically from `[pHdr, #0x10]`, and `ENFORCE_READ_ONLY` is compiled out (`writeRefCount` is unused).

## Raw Bytes (4 bytes)

- Stock (`0x6ad38` / `437560`): `02 14 a0 e3` -> `mov r1, #33554432` (`0x02000000`, 32 MB)
- Patched (`0x6ad38` / `437560`): `06 14 a0 e3` -> `mov r1, #100663296` (`0x06000000`, 96 MB)

## ARM32 Disassembly (`dvmLinearAllocCreate`, base `0x6ad24`)

```asm
6ad30: ebfeed51    bl    0x2627c        ; calloc(1, 28)
6ad34: e3013004    movw  r3, #0x1004
6ad38: e3a01406    mov   r1, #100663296 ; pHdr->mapLength = 96 MB (was 33554432)
6ad3c: e5803014    str   r3, [r0, #0x14]
6ad40: e3a02000    mov   r2, #0
...
6ad4c: e5801010    str   r1, [r0, #0x10]
```
