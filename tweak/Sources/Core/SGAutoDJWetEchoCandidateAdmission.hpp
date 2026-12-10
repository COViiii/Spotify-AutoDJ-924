#pragma once

#include <cmath>

namespace sg_autodj_wet_echo_candidate {

// Exact runtime/native facts are intentionally separate from acoustic selector output. This
// adapter has no caller in the live planner; it only makes the future seam explicit and testable.
struct AdmissionContext {
    bool exactPairVerified;
    bool routeVerified;
    bool nativePlainShortFallback;
    bool beatGridVerified;
    bool sourceMappingTrusted;
    double incomingBPM;
    double sourceBoundsStart;
    double sourceBoundsEnd;
};

inline bool compatibleTempo(double outgoing, double incoming) noexcept {
    if (!std::isfinite(outgoing) || !std::isfinite(incoming) ||
        outgoing < 40.0 || outgoing > 240.0 || incoming < 40.0 || incoming > 240.0)
        return false;
    // Echo taps need a shared pulse, not an exact beatmatched deck rate. Accept
    // the common 1:1, 2:3, 3:2 and octave relationships with a bounded 4% error.
    const double ratio = incoming / outgoing;
    constexpr double relations[] = {0.5, 2.0 / 3.0, 1.0, 1.5, 2.0};
    for (double expected : relations)
        if (std::fabs(ratio / expected - 1.0) <= 0.04) return true;
    return false;
}

template <typename Candidate>
inline bool isAdmissible(const Candidate& candidate, const AdmissionContext& context) noexcept {
    // Candidate validity means the PCM selector verified exact feature/window
    // coverage, outgoing transient, vocal evidence and incoming RMS across the
    // entire planned wet tail. This adapter adds pair, route, source and tempo
    // checks without changing the native planner's general beatmatch policy.
    return context.exactPairVerified && context.routeVerified && context.nativePlainShortFallback &&
        context.beatGridVerified && context.sourceMappingTrusted && candidate.valid &&
        candidate.vocalEvidenceVerified && compatibleTempo(candidate.bpm, context.incomingBPM) &&
        std::isfinite(candidate.beatGridConfidence) && candidate.beatGridConfidence >= 0.90f &&
        candidate.beatGridConfidence <= 1.0f && std::isfinite(candidate.sourceSeconds) &&
        std::isfinite(context.sourceBoundsStart) && std::isfinite(context.sourceBoundsEnd) &&
        context.sourceBoundsStart >= 0.0 && context.sourceBoundsEnd > context.sourceBoundsStart &&
        candidate.sourceSeconds >= context.sourceBoundsStart &&
        candidate.sourceSeconds <= context.sourceBoundsEnd &&
        std::isfinite(candidate.transientStrength) && candidate.transientStrength >= 0.70f &&
        candidate.transientStrength <= 1.0f && std::isfinite(candidate.vocalLikelihood) &&
        candidate.vocalLikelihood >= 0.0f && candidate.vocalLikelihood <= 0.15f &&
        std::isfinite(candidate.echoTailSeconds) && candidate.echoTailSeconds > 0.0f &&
        candidate.echoTailSeconds <= 2.5f &&
        std::isfinite(candidate.incomingRMS) && candidate.incomingRMS >= 0.0f &&
        candidate.incomingRMS <= 0.01f;
}

} // namespace sg_autodj_wet_echo_candidate
