// Transparent pre-observer, with a return witness for the verified loaded-current call.
// The immutable original address must be published before installing the vtable slot.
#if SG_DRIVER && defined(__arm64__)
.text
.p2align 2
.globl _SGNativeRecipeGateForwarder
.private_extern _SGNativeRecipeGateForwarder
_SGNativeRecipeGateForwarder:
.cfi_startproc
    sub sp, sp, #288
.cfi_def_cfa_offset 288
    stp x0, x1, [sp, #0]
    stp x2, x3, [sp, #16]
    stp x4, x5, [sp, #32]
    stp x6, x7, [sp, #48]
    stp x8, x9, [sp, #64]
    stp x29, x30, [sp, #80]
.cfi_offset x29, -208
.cfi_offset x30, -200
    stp q0, q1, [sp, #96]
    stp q2, q3, [sp, #128]
    stp q4, q5, [sp, #160]
    stp q6, q7, [sp, #192]
    mrs x9, FPCR
    str x9, [sp, #224]
    mrs x9, FPSR
    str x9, [sp, #232]
    mrs x9, NZCV
    str x9, [sp, #240]
    // Saved frame includes original SP; all native argument/result registers stay opaque.
    add x9, sp, #288
    str x9, [sp, #248]
    stp x19, x20, [sp, #256]
    str x22, [sp, #272]
    str xzr, [sp, #280]
.cfi_offset x19, -32
.cfi_offset x20, -24
.cfi_offset x22, -16
    mov x0, sp
    bl _SGNativeRecipeGateObserve
    cbz x0, 1f
    // Only a qualified, explicitly armed experimental call replaces x5.
    str x0, [sp, #40]
1:
    ldr x9, [sp, #224]
    msr FPCR, x9
    ldr x9, [sp, #232]
    msr FPSR, x9
    ldr x9, [sp, #240]
    msr NZCV, x9
    ldp q0, q1, [sp, #96]
    ldp q2, q3, [sp, #128]
    ldp q4, q5, [sp, #160]
    ldp q6, q7, [sp, #192]
    ldp x0, x1, [sp, #0]
    ldp x2, x3, [sp, #16]
    ldp x4, x5, [sp, #32]
    ldp x6, x7, [sp, #48]
    ldp x8, x9, [sp, #64]
    ldp x29, x30, [sp, #80]
    ldp x19, x20, [sp, #256]
    ldr x22, [sp, #272]
    ldr x16, [sp, #280]
    cbnz x16, Lobserve_return
.cfi_remember_state
.cfi_restore x19
.cfi_restore x20
.cfi_restore x22
.cfi_restore x29
.cfi_restore x30
    add sp, sp, #288
.cfi_def_cfa_offset 0
    // x16 is AAPCS64 IP0, not an argument. No call/return adapter touches the native result.
    adrp x16, _SGNativeRecipeGateOriginalTarget@GOTPAGE
    ldr x16, [x16, _SGNativeRecipeGateOriginalTarget@GOTPAGEOFF]
    ldr x16, [x16]
    br x16
Lobserve_return:
.cfi_restore_state
    // The verified wrapper consumes eight 64-bit stack operands. Its
    // indirect result still points into the original caller's frame.
    add x16, sp, #288
    sub sp, sp, #64
.cfi_def_cfa_offset 352
    ldp x10, x11, [x16, #0]
    ldp x12, x13, [x16, #16]
    stp x10, x11, [sp, #0]
    stp x12, x13, [sp, #16]
    ldp x10, x11, [x16, #32]
    ldp x12, x13, [x16, #48]
    stp x10, x11, [sp, #32]
    stp x12, x13, [sp, #48]
    adrp x16, _SGNativeRecipeGateOriginalTarget@GOTPAGE
    ldr x16, [x16, _SGNativeRecipeGateOriginalTarget@GOTPAGEOFF]
    ldr x16, [x16]
    blr x16
    add sp, sp, #64
.cfi_def_cfa_offset 288
    stp x0, x1, [sp, #0]
    stp q0, q1, [sp, #96]
    stp q2, q3, [sp, #128]
    mrs x9, FPCR
    str x9, [sp, #224]
    mrs x9, FPSR
    str x9, [sp, #232]
    mrs x9, NZCV
    str x9, [sp, #240]
    mov x0, sp
    bl _SGNativeRecipeGateObserveResult
    ldr x9, [sp, #224]
    msr FPCR, x9
    ldr x9, [sp, #232]
    msr FPSR, x9
    ldr x9, [sp, #240]
    msr NZCV, x9
    ldp x0, x1, [sp, #0]
    ldp q0, q1, [sp, #96]
    ldp q2, q3, [sp, #128]
    ldp x29, x30, [sp, #80]
    add sp, sp, #288
.cfi_def_cfa_offset 0
.cfi_restore x19
.cfi_restore x20
.cfi_restore x22
.cfi_restore x29
.cfi_restore x30
    ret
.cfi_endproc

#endif
