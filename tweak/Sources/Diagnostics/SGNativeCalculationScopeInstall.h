#pragma once
#include <stdint.h>
#if SG_DRIVER
#ifdef __cplusplus
extern "C" {
#define SG_CALC_NOEXCEPT noexcept
#else
#include <stdbool.h>
#define SG_CALC_NOEXCEPT
#endif
// Core-only, caller already holds owner and revalidated exact expected session.
// Disarm recorder before install; arm separately only after success. Does not call
// native methods, arm recording, prove a current occurrence. Installs outer+38 thenC0; partial successful
// transparent hooks stay installed and MUST remain disarmed on false.
bool SGNativeCalculationScopeInstallOnCore(uintptr_t expectedImageBase,uintptr_t expectedController,
    bool coreOwnerHeld,bool expectedSessionMatches) SG_CALC_NOEXCEPT;
// For strict bounded native-vtable readers: invoke ONLY for exact +38/C0 slots.
// Normalizes ONLY an owned exact wrapper/original pair. Foreign/native/unowned
// entries pass through; caller still compares the expected native entry for slot.
uintptr_t SGNativeCalculationScopeUnwrapCalculator(uintptr_t table,uintptr_t entry) SG_CALC_NOEXCEPT;
uint32_t SGNativeCalculationScopeInstallerOwnedSlots(void) SG_CALC_NOEXCEPT; // bit0 outer,bit1 C0
// Off-Core-safe status: true only when both actual slots are owned. OwnedSlots
// is NOT permission to arm after a protection failure: only Install success is.
bool SGNativeCalculationScopeInstallerOwnsSlot(void) SG_CALC_NOEXCEPT;
const char *SGNativeCalculationScopeInstallerReason(void) SG_CALC_NOEXCEPT;
#ifdef __cplusplus
}
#endif
#undef SG_CALC_NOEXCEPT
#endif
