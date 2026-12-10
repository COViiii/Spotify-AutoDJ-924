// AAPCS64 transparent pre-observer. No native return type is declared or interpreted.
// The immutable original address must be published before installing the vtable slot.
#if SG_DRIVER && defined(__arm64__)
.text
.p2align 2
.globl _SGNativeCalculationScopeForwarder
.private_extern _SGNativeCalculationScopeForwarder
_SGNativeCalculationScopeForwarder:
.cfi_startproc
    sub sp, sp, #256
.cfi_def_cfa_offset 256
    stp x0, x1, [sp, #0]
    stp x2, x3, [sp, #16]
    stp x4, x5, [sp, #32]
    stp x6, x7, [sp, #48]
    stp x8, x9, [sp, #64]
    stp x29, x30, [sp, #80]
.cfi_offset x29, -176
.cfi_offset x30, -168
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
    add x9, sp, #256
    str x9, [sp, #248]
    mov x0, sp
    bl _SGNativeCalculationScopeObserve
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
.cfi_restore x29
.cfi_restore x30
    add sp, sp, #256
.cfi_def_cfa_offset 0
    // x16 is AAPCS64 IP0, not an argument. No call/return adapter touches the native result.
    adrp x16, _SGNativeCalculationScopeOriginalTarget@GOTPAGE
    ldr x16, [x16, _SGNativeCalculationScopeOriginalTarget@GOTPAGEOFF]
    ldr x16, [x16]
    br x16
.cfi_endproc

#endif
