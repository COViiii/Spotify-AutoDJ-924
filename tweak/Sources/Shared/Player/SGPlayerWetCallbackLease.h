#pragma once
#include <stdatomic.h>
#include <stdint.h>

static inline void SGPlayerWetLeaseEnter(atomic_uint *readers) {
    atomic_fetch_add_explicit(readers, 1, memory_order_seq_cst);
}
static inline void SGPlayerWetLeaseLeave(atomic_uint *readers) {
    atomic_fetch_sub_explicit(readers, 1, memory_order_seq_cst);
}
static inline uint32_t SGPlayerWetLeaseReaders(atomic_uint *readers) {
    return atomic_load_explicit(readers, memory_order_seq_cst);
}
