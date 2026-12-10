#pragma once

namespace sg_autoplay_echo_arbitration {

enum class Action { keepNative, substituteLocal, refuseLocal, skipConservativeNativeOriginal };

struct Evidence {
    bool selectedNativeEchoOut = false;
    bool exactOccurrence = false;
    bool completeBaseEffectMetadata = false;
    bool baseTimingMatchesSelectedPlan = false;
    bool baseEchoFamilyPresent = false;
    bool baseAlreadyMutatedOrUnknown = false;
    bool exactRouteVerified = false;
    bool conservativeNativeOriginal = false;
};

constexpr Action decide(const Evidence &e) noexcept {
    if (!e.selectedNativeEchoOut) return Action::keepNative;
    if (e.baseAlreadyMutatedOrUnknown) return Action::refuseLocal;
    if (!e.exactOccurrence || !e.exactRouteVerified || !e.completeBaseEffectMetadata)
        return Action::keepNative;
    if (e.baseTimingMatchesSelectedPlan && !e.baseEchoFamilyPresent)
        return Action::substituteLocal;
    return e.conservativeNativeOriginal ? Action::skipConservativeNativeOriginal : Action::keepNative;
}

} // namespace sg_autoplay_echo_arbitration
