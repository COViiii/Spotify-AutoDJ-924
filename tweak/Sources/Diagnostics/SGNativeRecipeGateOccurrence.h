#pragma once
#if SG_DRIVER && defined(__cplusplus)
#include "GateOccurrence.hpp"
#include <string>
// Internal Core-only registration; caller supplies exact freshly held native
// owner/image/SID/control proof. No user-provided authority booleans.
bool SGNativeRecipeGateOccurrenceArmOnCore(const gate_occurrence_draft::Binding &,gate_occurrence_draft::Read,gate_occurrence_draft::ControlRead,
    const std::string &experimentalRecipe = {},bool compareOnly = false) noexcept;
void SGNativeRecipeGateOccurrenceStop() noexcept;
bool SGNativeRecipeGateOccurrenceIsArmed() noexcept;
size_t SGNativeRecipeGateOccurrenceCopy(gate_occurrence_draft::Event *,size_t,uint64_t &,bool *available=nullptr) noexcept;
// Call ONLY from the separately verified 288B gate forwarder observer. An old256B
// frame MUST NOT be cast to this type. Returns a borrowed replacement x5
// only for the explicitly armed, exact one-shot driver experiment.
uintptr_t SGNativeRecipeGateOccurrenceObserve(gate_occurrence_draft::Entry *) noexcept;
#endif
