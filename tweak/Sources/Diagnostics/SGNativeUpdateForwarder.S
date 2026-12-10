// AAPCS64 transparent pre-observer. No native return type is declared or interpreted.
// The immutable original address must be published before installing the vtable slot.
#if SG_DRIVER && defined(__arm64__)
.text
.p2align 2
.globl _SGNativeUpdateForwarder
.private_extern _SGNativeUpdateForwarder
_SGNativeUpdateForwarder:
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
    // Observer sees session/track/options unchanged; the opaque indirect result is diagnostic only.
    mov x3, x8
    bl _SGNativeUpdateObserve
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
    adrp x16, _SGNativeUpdateOriginalTarget@GOTPAGE
    ldr x16, [x16, _SGNativeUpdateOriginalTarget@GOTPAGEOFF]
    ldr x16, [x16]
    br x16
.cfi_endproc
.p2align 2
.globl _SGNativeContextPublishForwarder
.private_extern _SGNativeContextPublishForwarder
_SGNativeContextPublishForwarder:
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
    // Observer sees publisher/state/context/options exactly as supplied.
    mov x4, x30
    bl _SGNativeContextPublishObserve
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
    adrp x16, _SGNativeContextPublishOriginalTarget@GOTPAGE
    ldr x16, [x16, _SGNativeContextPublishOriginalTarget@GOTPAGEOFF]
    ldr x16, [x16]
    br x16
.cfi_endproc
.p2align 2
.globl _SGNativeContextUpdateForwarder
.private_extern _SGNativeContextUpdateForwarder
_SGNativeContextUpdateForwarder:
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
    // Session/context/options plus opaque x8 and ORIGINAL caller LR; no frame walk.
    mov x3, x8
    mov x4, x30
    bl _SGNativeContextUpdateObserve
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
    adrp x16, _SGNativeContextUpdateOriginalTarget@GOTPAGE
    ldr x16, [x16, _SGNativeContextUpdateOriginalTarget@GOTPAGEOFF]
    ldr x16, [x16]
    br x16
.cfi_endproc
.p2align 2
.globl _SGNativeAuthorityUpdateForwarder
.private_extern _SGNativeAuthorityUpdateForwarder
_SGNativeAuthorityUpdateForwarder:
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
    // Observer sees publisher/state/context/options exactly as supplied.
    mov x4, x30
    bl _SGNativeAuthorityUpdateObserve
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
    adrp x16, _SGNativeAuthorityUpdateOriginalTarget@GOTPAGE
    ldr x16, [x16, _SGNativeAuthorityUpdateOriginalTarget@GOTPAGEOFF]
    ldr x16, [x16]
    br x16
.cfi_endproc
.p2align 2
.globl _SGNativeNodeRulesUpdateForwarder
.private_extern _SGNativeNodeRulesUpdateForwarder
_SGNativeNodeRulesUpdateForwarder:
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
    // Observe node_rules/state/context/options; preserve opaque x8 and original LR.
    mov x4, x30
    bl _SGNativeNodeRulesUpdateObserve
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
    adrp x16, _SGNativeNodeRulesUpdateOriginalTarget@GOTPAGE
    ldr x16, [x16, _SGNativeNodeRulesUpdateOriginalTarget@GOTPAGEOFF]
    ldr x16, [x16]
    br x16
.cfi_endproc
#endif
