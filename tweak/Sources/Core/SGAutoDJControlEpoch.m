#include "SGAutoDJControlEpoch.h"
#include <stdatomic.h>
_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "64-bit cancellation epochs require lock-free atomics");
_Static_assert(__atomic_always_lock_free(sizeof(uint64_t), 0), "uint64_t atomics must always be lock-free");
static _Atomic(uint64_t) epoch = 1;
uint64_t SGAutoDJControlEpochRead(void) {
    return atomic_load_explicit(&epoch, memory_order_acquire);
}
uint64_t SGAutoDJControlEpochInvalidate(void) {
    uint64_t current = atomic_load_explicit(&epoch, memory_order_acquire);
    for (;;) {
        if (!current) return 0;
        uint64_t next = current == UINT64_MAX ? 0 : current + 1;
        if (atomic_compare_exchange_weak_explicit(&epoch, &current, next,
                memory_order_acq_rel, memory_order_acquire)) return next;
    }
}
#if SG_AUTODJ_CONTROL_EPOCH_TESTING
void SGAutoDJControlEpochTestSet(uint64_t value) {
    atomic_store_explicit(&epoch, value, memory_order_release);
}
#endif
