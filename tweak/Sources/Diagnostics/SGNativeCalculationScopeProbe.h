#pragma once
#if SG_DRIVER && defined(__cplusplus)
#include "SGNativeCalculationScopeRecorder.hpp"
// Scratch only; installer and Core ownership validation are supplied separately.
// Arm on the SAME verified Core thread that invokes outer+38. Proof booleans are
// internal prerequisites, NOT user/caller-provided native authority.
bool SGNativeCalculationScopeArmOnCore(const sg_calculation_scope::Proof &proof,
    const char *expectedURI,size_t uriBytes,const char *expectedUID,size_t uidBytes,
    sg_calculation_scope::Read reader) noexcept;
void SGNativeCalculationScopeStop() noexcept;
bool SGNativeCalculationScopeIsArmed() noexcept;
size_t SGNativeCalculationScopeCopy(sg_calculation_scope::Event *out,size_t capacity,uint64_t &dropped,bool *snapshotAvailable=nullptr) noexcept;
extern "C" {
// Install owner publishes immutable original target BEFORE any vtable CAS.
extern uintptr_t SGNativeCalculationScopeOriginalTarget;
extern uintptr_t SGNativeAdvanceScopeOriginalTarget;
void SGNativeCalculationScopeForwarder(void);
void SGNativeAdvanceScopeForwarder(void);
void SGNativeCalculationScopeObserve(const sg_calculation_scope::Entry *) noexcept;
void SGNativeAdvanceScopeObserve(const sg_calculation_scope::Entry *) noexcept;
}
#endif
