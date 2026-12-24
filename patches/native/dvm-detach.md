# `libdvm.so` Native Thread Auto-Detach Patch

- **Target file**: `/system/lib/libdvm.so` (BlackBerry 10 OS `10.3.3.3216`)
- **Stock `cksum`**: `3783597269 941764`
- **Patched `cksum`** (with upstream's existing `DVM_OFF=615028` vtable patch + this patch): `512900853 941764`
- **Patch offset**: `DVM_DETACH_OFF=466004` (`0x71c54`), length **44 bytes**
- **Binary blob**: `patches/native/dvm-detach.bytes` (shipped in `payload.zip` as `var/android/ndstage/bin/dvm-detach.bytes`)
- **Applied by**: `newdroid-overlay.sh` during image preparation
- **Opt-out**: `touch $RD/nd-stock-dvm` and rebuild the overlay image

## Purpose

On stock Android 4.3 Dalvik, if a native thread that was attached via JNI exits without calling `JNIEnv::DetachCurrentThread()`, Dalvik's `threadExitCheck` aborts the process. Newer Android apps and native media/VoIP SDKs rely on ART's behavior (or clean detach on exit) and trigger an abort under Dalvik.

This 44-byte ARM32 patch at `0x71c54` replaces the abort path with a clean call to detach the exiting thread and jump directly to the normal exit epilogue at `0x73874`.

## Raw Bytes (44 bytes)

```text
090000ea 3c309fe5 033096e7 cc0393e5 0410a0e1 46cbfeeb 08d08de2 7040bde8 fe0600ea 0000a0e1 0000a0e1
```

## ARM32 Disassembly (base `0x71c54`)

```asm
71c54: ea000009    b     0x71c80             ; skip inline thunk on normal path
71c58: e59f303c    ldr   r3, [pc, #0x3c]     ; literal pool @ 0x71c9c (gDvm GOT offset)
71c5c: e7963003    ldr   r3, [r6, r3]        ; &gDvm
71c60: e59303cc    ldr   r0, [r3, #0x3cc]    ; arg0 = gDvm.vmList (JavaVM*)
71c64: e1a01004    mov   r1, r4              ; arg1 = self (Thread*)
71c68: ebfecb46    bl    0x24988             ; detach thread
71c6c: e28dd008    add   sp, sp, #8
71c70: e8bd4070    pop   {r4, r5, r6, lr}
71c74: ea0006fe    b     0x73874             ; continue normal thread exit
71c78: e1a00000    mov   r0, r0              ; nop
71c7c: e1a00000    mov   r0, r0              ; nop
```
