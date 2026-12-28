#pragma once

#include <math.h>

// Karaoke processes the mixed signal downstream. An accepted native pair
// stays presentable, but mic mode cannot start an observation-only preview.
static inline int SGAutoDJCanPresentPair(int lossless, int singing, int accepted) {
    return !lossless && (!singing || accepted);
}

// A missing queue projection during refresh is not a replacement track.
static inline int SGAutoDJHoldMissingNext(int accepted, int outgoing, int editing,
                                         int missing, double age, double position, double cue) {
    return accepted && outgoing && !editing && missing && age >= 0 && age <= 2.0 &&
        isfinite(position) && position >= 0 && position < cue;
}

// Freeze only an existing Ready display while a tail edit is acknowledged.
// No readiness is minted here. A changed or unknown next occurrence, a
// reached cue, or an expired two-second queue read invalidates the hold.
static inline int SGAutoDJHoldReadyDuringEdit(int existingReady, int exactA,
    int exactB, double untilDeadline, double position, double cue) {
    return existingReady && exactA && exactB && isfinite(untilDeadline) &&
        untilDeadline > 0. && untilDeadline <= 2. && isfinite(position) &&
        isfinite(cue) && position >= 0. && position < cue;
}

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

typedef struct {
    double sample, movedAt;
    int valid;
} SGAutoDJIncomingClock;

// A cue offset can be positive even while the next decoder is stalled.
// Require two non-loading samples with real forward motion after a stall.
static inline int SGAutoDJIncomingMoving(SGAutoDJIncomingClock *clock, double now,
                                        double position, int playable) {
    if (!playable || !isfinite(position) || position<0 || !isfinite(now)) {
        clock->valid=0;
        return 0;
    }
    if (!clock->valid || position<clock->sample-.05) {
        clock->sample=position;
        clock->movedAt=-1;
        clock->valid=1;
        return 0;
    }
    if (position-clock->sample>=.08) {
        clock->sample=position;
        clock->movedAt=now;
    }
    return clock->movedAt>=0 && now-clock->movedAt<=.45;
}

// An acknowledged transition may still finish as an ordinary track change.
// Keep a bounded observation of A's *source* tail, never its shortened native
// queue duration. A fresh two-source match always takes priority over this clock.
typedef struct {
    double sampledAt, endsAt;
} SGAutoDJOutgoingTail;

static inline SGAutoDJOutgoingTail SGAutoDJObserveTail(double now, double position,
    double sourceDuration, double rate) {
    SGAutoDJOutgoingTail empty = {0, 0};
    if (!isfinite(now) || now<=0 || !isfinite(sourceDuration) || sourceDuration<=0 ||
        !isfinite(position) || position<0 || position>sourceDuration+1. ||
        !isfinite(rate) || rate<=0 || rate>4.) return empty;
    double remaining=fmax(0., sourceDuration-position)/rate;
    if (remaining>47.) return empty;
    SGAutoDJOutgoingTail sample = {now, now+remaining};
    return sample;
}

static inline int SGAutoDJOutgoingSpent(SGAutoDJOutgoingTail tail, double promotedAt,
    double now, int heard) {
    if (heard || !isfinite(now) || !isfinite(promotedAt) || promotedAt<=0 || now<promotedAt ||
        !isfinite(tail.sampledAt) || !isfinite(tail.endsAt) || tail.sampledAt<=0 ||
        promotedAt<tail.sampledAt || promotedAt-tail.sampledAt>2.) return 0;
    return now+.08>=tail.endsAt;
}

// Use sustained audio dominance first. Without a clear measurement, use
// elapsed source time within B's fade, excluding its nonzero start offset.
static inline int SGAutoDJRevealAtCrossover(int moving, int solo, int balance,
    double position, double startB, double endB, double duration, double sincePromotion, double gainHandoff) {
    if (!moving || !isfinite(position) || !isfinite(sincePromotion) || sincePromotion<.15) return 0;
    if (solo) return 1;
    if (!isfinite(startB) || startB<0) startB=0;
    double span=endB-startB;
    if (!isfinite(span) || span<=0 || span>60) span=duration;
    if (!isfinite(span) || span<=0 || span>60) return balance>0 || sincePromotion>=1.85;
    // A short fill in B can dominate a quiet bar in A at the beginning
    // of an otherwise long overlap. Wait for the crossover region unless
    // there is positive evidence that A has actually ended.
    if (balance>0) return span<8. || position-startB>=span*.375;
    if (balance<0) return 0;
    // A phrase-aware envelope can put equal gain away from halfway.
    // Only use that estimate when the witness cannot identify a leader.
    // Stay near the middle even on an unusually late vocal answer.
    double handoff=span>=8. && isfinite(gainHandoff) && gainHandoff>0. && gainHandoff<1. ?
        fmax(.45,fmin(.62,gainHandoff)) : .5;
    return position-startB>=span*handoff;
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

// The time for a manual, single-bus fill is independently observable even
// when filtering prevents PCM correlation. Reject late observations, seeks
// and a stalled start. This clock cannot confirm a two-source rendering.
static inline int SGAutoDJFollowingIncomingCue(int readBack, int moving, int solo,
    double atPromotion, double position, double startB, double endB, double elapsed) {
    return readBack && moving && !solo && isfinite(atPromotion) && atPromotion>=0 &&
        isfinite(position) && isfinite(startB) && startB>=0 && isfinite(endB) &&
        isfinite(elapsed) && elapsed>=.12 && elapsed<=4. && endB>startB && endB-startB<=45. &&
        fabs(atPromotion-startB)<=.85 && position>=startB+.08 && position<endB &&
        fabs(position-atPromotion-elapsed)<.55;
}

// The cover can change before the second PCM match (particularly during an
// effect). Keep a *visual* handoff for a read-back cue while B's clock moves.
// Never use this for audio evidence, render scheduling or listening history.
static inline int SGAutoDJDisplayMovingFade(int installed, int moving, int solo,
    double position, double start, double end, double elapsed) {
    return installed && moving && !solo && isfinite(position) && isfinite(start) &&
        isfinite(end) && isfinite(elapsed) && start>=0 && end>start && end-start<=45. &&
        position>=start && position<end && elapsed>=0 && elapsed<end-start+3.;
}

// The artwork handoff and audio state are independent. A ready signal belongs
// to the next occurrence only after the previous mix has finished.
static inline int SGAutoDJMixPhaseAfterPromotion(int overlapActive, int overlapEnded,
    int incomingRevealed, int nextPairReady) {
    if (overlapEnded) return nextPairReady ? 1 : 0;
    return overlapActive ? 2 : (!incomingRevealed || nextPairReady ? 1 : 0);
}
