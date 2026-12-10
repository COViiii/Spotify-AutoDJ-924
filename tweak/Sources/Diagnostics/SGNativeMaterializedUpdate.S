#if SG_DRIVER
.text
.p2align 2
.globl _SGNativeMaterializedUpdateForwarder
.private_extern _SGNativeMaterializedUpdateForwarder
_SGNativeMaterializedUpdateForwarder:
    // Native B8: x0 owner, x1 Context, x2 key, x3 options, x8 opaque result.
    // Tail into a void bridge: preserve the caller's LR/SP and pass result as x4.
    mov x4, x8
    b _SGNativeMaterializedUpdateBridge
.p2align 2
.globl _SGNativeMaterializedUpdateInvoke
.private_extern _SGNativeMaterializedUpdateInvoke
_SGNativeMaterializedUpdateInvoke:
    // No frame: exception unwinds directly from original into the C++ bridge.
    mov x16, x0
    mov x0, x1
    mov x1, x2
    mov x2, x3
    mov x3, x4
    mov x8, x5
    br x16
#endif
