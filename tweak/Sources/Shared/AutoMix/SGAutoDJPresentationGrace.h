#pragma once

#include <math.h>

// The planner admits up to 45 seconds of outgoing source time. Allow two
// more seconds of decoder/output history (maximum matched lead is 1.65 s).
// This bound only starts observation; it cannot announce a prepared fade.
static inline int SGAutoDJMixObservationWindow(double duration, double position) {
    return isfinite(duration) && duration > 0 && isfinite(position) && position >= 0 &&
        position >= fmax(0.,duration-47.) && position <= duration+2.;
}

// Shared pure policy for the native player and its regression check. This
// preserves only an already admitted pair while the same outgoing occurrence
// is current; time bounds never create an audible-mix signal.
static inline int SGAutoDJPresentationGraceWindowContains(double cueSeconds,
    double durationSeconds, double positionSeconds) {
    if (!isfinite(cueSeconds) || cueSeconds < 0 ||
        !isfinite(durationSeconds) || durationSeconds <= 0 ||
        !isfinite(positionSeconds) || positionSeconds < 0) return 0;
    double lead = fmax(12., durationSeconds + 2.);
    return positionSeconds >= fmax(0., cueSeconds - lead) &&
        positionSeconds <= cueSeconds + durationSeconds + 2.;
}

static inline int SGAutoDJPresentationContinuationAllowed(int exactOutgoing,
    int futureMatches, int queueEditPending, double cueSeconds,
    double durationSeconds, double positionSeconds) {
    if (!exactOutgoing || queueEditPending) return 0;
    return futureMatches || SGAutoDJPresentationGraceWindowContains(cueSeconds,
        durationSeconds, positionSeconds);
}

// An exact applied autoplay receipt can present its native outgoing fade cue
// on A before promotion. This is UI timing evidence only; it does not claim
// that the incoming deck is audible.
static inline int SGAutoDJNativeOutgoingCuePresentationActive(int exactOutgoing,
    int acceptedCueReadback, double cueSeconds, double durationSeconds,
    double sourcePositionSeconds) {
    if (!exactOutgoing || !acceptedCueReadback || !isfinite(cueSeconds) || cueSeconds <= 0 ||
        !isfinite(durationSeconds) || durationSeconds <= 0 ||
        !isfinite(sourcePositionSeconds) || sourcePositionSeconds < 0) return 0;
    return sourcePositionSeconds >= cueSeconds &&
        sourcePositionSeconds < cueSeconds + durationSeconds;
}
static inline int SGAutoDJNativeZeroIncomingCueDefaultAllowed(int plannedCueIsZero,
    int metadataAbsentOrZero, int exactAppliedPair) {
    return plannedCueIsZero && metadataAbsentOrZero && exactAppliedPair;
}
static inline int SGAutoDJNativeOutgoingCueCrossed(double cueSeconds,
    double previousPositionSeconds, double sourcePositionSeconds, double sampleAgeSeconds) {
    if (!isfinite(cueSeconds) || cueSeconds <= 0 ||
        !isfinite(previousPositionSeconds) || previousPositionSeconds < 0 ||
        !isfinite(sourcePositionSeconds) || sourcePositionSeconds < cueSeconds ||
        !isfinite(sampleAgeSeconds) || sampleAgeSeconds < 0 || sampleAgeSeconds > .5) return 0;
    return previousPositionSeconds < cueSeconds &&
        sourcePositionSeconds >= previousPositionSeconds &&
        sourcePositionSeconds - previousPositionSeconds <= 2.0;
}

// Keep the outgoing clock visible only until either a real two-source overlap
// has earned the coordinated handoff, or the live incoming playhead has
// demonstrably advanced. Time alone is a bounded escape hatch for a stalled
// native promotion; it never asserts that audio was mixed.
static inline int SGAutoDJMixPresentationShouldRevealIncoming(int confirmedOverlap,
    int outgoingBadgeObserved, double secondsSinceOutgoingBadgeObserved,
    double secondsSincePromotion, double incomingPositionAtPromotion,
    double incomingPositionNow, double advancementThreshold,
    double minimumUnconfirmedHold, double maximumUnconfirmedHold,
    int incomingPositionValid) {
    if (!incomingPositionValid || !isfinite(incomingPositionNow) || incomingPositionNow <= 0 ||
        !isfinite(secondsSincePromotion) || secondsSincePromotion < 0) return 0;
    if (confirmedOverlap) {
        double elapsed = outgoingBadgeObserved ? secondsSinceOutgoingBadgeObserved : secondsSincePromotion;
        return isfinite(elapsed) && elapsed >= .35;
    }
    if (!isfinite(minimumUnconfirmedHold) || minimumUnconfirmedHold < 0 ||
        secondsSincePromotion < minimumUnconfirmedHold) return 0;
    if (isfinite(incomingPositionAtPromotion) && incomingPositionAtPromotion >= 0 &&
        isfinite(incomingPositionNow) && incomingPositionNow >= incomingPositionAtPromotion &&
        isfinite(advancementThreshold) && advancementThreshold > 0 &&
        incomingPositionNow - incomingPositionAtPromotion >= advancementThreshold) return 1;
    return isfinite(maximumUnconfirmedHold) && maximumUnconfirmedHold > 0 &&
        secondsSincePromotion >= maximumUnconfirmedHold;
}

static inline int SGAutoDJMixPresentationUnconfirmedWindowOpen(double secondsSincePromotion,
    double maximumWindow) {
    return isfinite(secondsSincePromotion) && secondsSincePromotion >= 0 &&
        isfinite(maximumWindow) && maximumWindow > 0 && secondsSincePromotion < maximumWindow;
}

// A native handoff can establish the UI onset when Spotify consumed the
// exact pair's returned fade map and the promoted playhead is inside that
// exact incoming/outgoing overlap window. This is separate from PCM proof.
static inline int SGAutoDJNativeExecutionOverlapInWindow(int exactPair,
    int returnedFadeMapVerified, int incomingFadeCueMatches,
    double outgoingStart, double incomingStart, double duration,
    double incomingPosition, double incomingDuration) {
    if (!exactPair || !returnedFadeMapVerified || !incomingFadeCueMatches ||
        !isfinite(outgoingStart) || outgoingStart < 0 ||
        !isfinite(incomingStart) || incomingStart < 0 ||
        !isfinite(duration) || duration <= 0 ||
        !isfinite(incomingPosition) || !isfinite(incomingDuration) || incomingDuration <= 0) return 0;
    double elapsed = incomingPosition - incomingStart;
    double outgoingPosition = outgoingStart + elapsed * duration / incomingDuration;
    return elapsed >= 0 && isfinite(outgoingPosition) &&
        outgoingPosition >= outgoingStart && outgoingPosition < outgoingStart + duration;
}

// The artwork handoff and audio state are independent. A ready signal belongs
// to the next occurrence only after the previous mix has finished.
static inline int SGAutoDJMixPhaseAfterPromotion(int overlapActive, int overlapEnded,
    int incomingRevealed, int nextPairReady) {
    if (overlapEnded) return nextPairReady ? 1 : 0;
    return overlapActive ? 2 : (!incomingRevealed || nextPairReady ? 1 : 0);
}
