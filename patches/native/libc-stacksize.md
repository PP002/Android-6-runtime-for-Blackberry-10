# `native/lib/libc.so` Default `pthread` Stack Size Patch (`libc-stacksize.bytes`)

- **Target file**: `/system/native/lib/libc.so` (Bionic `libc.so`, BlackBerry 10 OS `10.3.3.3216`)
- **Stock `cksum`**: `3013104895 294088`
- **Patched `cksum`**: `3273307014 294088`
- **Patch offset**: `LIBC_STACK_OFF=69630` (`0x10ffe`), length **4 bytes**
- **Binary blob**: `patches/native/libc-stacksize.bytes` (shipped in `payload.zip` as `var/android/ndstage/bin/libc-stacksize.bytes`)
- **Applied by**: `newdroid-overlay.sh` during image preparation (and registered in `image_execs()` for QNX `pathtrust`)
- **Opt-out**: `touch $RD/nd-stock-libc` and rebuild the overlay image

## Purpose

Stock BB10 Bionic `libc.so` initializes `pthread_attr_t.stack_size` to **`1024 KB`** (`0x100000`) inside `pthread_attr_init()` (`0x10ffe`), and `pthread_create(NULL, ...)` calls `pthread_attr_init()` as well. In heavy apps spawning ~190–240 native/runtime secondary threads, that reserves **`~197+ MB`** of 32-bit virtual address space purely for unused thread stacks.

Measured QNX `smaps.txt` high-water marks across all 243 secondary threads in a heavy multi-DEX video + embedded Chromium 106 WebView process showed:
- Maximum touched stack on any secondary thread: **`40 KB`**
- 97% of secondary threads touched **`<= 28 KB`**

This 4-byte Thumb-2 patch lowers the default secondary-thread stack reservation from `1024 KB` (`0x100000`) to **`384 KB`** (`0x60000`):
- Preserves a **`9.6×` safety margin** over the `40 KB` empirical peak.
- Leaves the main thread stack (`8 MB`) and explicit `pthread_attr_setstacksize()` / `pthread_attr_setstack()` callers untouched.
- Reclaims **`~123 MB` of 32-bit VA** per heavy process (preventing `gralloc_map: Not enough memory`, `GL error 0x505`, and Chromium `SIGTRAP` OOM aborts).

## Raw Bytes (4 bytes)

- Stock (`0x10ffe` / `69630`): `4ff48012`
- Patched (`0x10ffe` / `69630`): `4ff4c022`

## Thumb-2 Disassembly (`pthread_attr_init`, `0x10ffc..0x11014`)

```asm
10ffc: 4603          mov     r3, r0
; Stock:   f44f 1280  mov.w  r2, #0x100000   ; 1024 KB default stack
; Patched: f44f 22c0  mov.w  r2, #0x60000    ; 384 KB default stack
10ffe: f44f 22c0     mov.w   r2, #0x60000
11002: 2000          movs    r0, #0x0
11004: f44f 5180     mov.w   r1, #0x1000     ; 4 KB guard page (unchanged)
11008: 6018          str     r0, [r3]
1100a: 6058          str     r0, [r3, #0x4]
1100c: 609a          str     r2, [r3, #0x8]  ; attr->stack_size
1100e: 60d9          str     r1, [r3, #0xc]  ; attr->guard_size
11010: 6118          str     r0, [r3, #0x10]
11012: 6158          str     r0, [r3, #0x14]
11014: 4770          bx      lr
```
