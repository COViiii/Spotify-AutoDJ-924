#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
// Process-wide control cancellation epoch. Initial1; zero is permanent poison
// after UINT64_MAX, never a valid admission generation. No callbacks/allocation.
uint64_t SGAutoDJControlEpochRead(void);
uint64_t SGAutoDJControlEpochInvalidate(void);
#if SG_AUTODJ_CONTROL_EPOCH_TESTING
// Test-only quiescent reset/injection. Never present in production objects.
void SGAutoDJControlEpochTestSet(uint64_t value);
#endif
#ifdef __cplusplus
}
#endif
