#if defined(__arm64__)
.text
.p2align 2
.globl _SGAutoDJIncomingTransitionPendingForwarder
.private_extern _SGAutoDJIncomingTransitionPendingForwarder
_SGAutoDJIncomingTransitionPendingForwarder:
    // Native provider returns its vector in x8; x20 and x30 are the verified
    // outer renderer and exact reader call site retained by the native caller.
    mov x1, x8
    mov x2, x20
    mov x3, x30
    b _SGAutoDJIncomingTransitionPendingBridge

.p2align 2
.globl _SGAutoDJIncomingTransitionPendingInvoke
.private_extern _SGAutoDJIncomingTransitionPendingInvoke
_SGAutoDJIncomingTransitionPendingInvoke:
    mov x16, x0
    mov x0, x1
    mov x8, x2
    br x16

.p2align 2
.globl _SGAutoDJIncomingTransitionAdvanceForwarder
.private_extern _SGAutoDJIncomingTransitionAdvanceForwarder
_SGAutoDJIncomingTransitionAdvanceForwarder:
    // The advancing provider consumes x0-x4, including the reason at *x3.
    // Preserve those inputs while passing its x8 result and caller witness.
    mov x5, x8
    mov x6, x20
    mov x7, x30
    b _SGAutoDJIncomingTransitionAdvanceBridge

.p2align 2
.globl _SGAutoDJIncomingTransitionAdvanceInvoke
.private_extern _SGAutoDJIncomingTransitionAdvanceInvoke
_SGAutoDJIncomingTransitionAdvanceInvoke:
    mov x16, x0
    mov x0, x1
    mov x1, x2
    mov x2, x3
    mov x3, x4
    mov x4, x5
    mov x8, x6
    br x16
#endif
