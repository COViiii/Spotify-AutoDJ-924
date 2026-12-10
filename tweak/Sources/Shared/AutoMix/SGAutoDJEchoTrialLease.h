#pragma once
#include <math.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>

static inline bool SGTrialLeaseTryActivate(atomic_int *lifecycle) {
    int idle = 0;
    return atomic_compare_exchange_strong_explicit(lifecycle, &idle, 1,
        memory_order_acq_rel, memory_order_relaxed);
}

// Publish the first cancellation reason before the terminal state becomes
// visible to the main-thread supervisor.
static inline void SGTrialLeaseCancel(atomic_int *lifecycle, atomic_int *reason, int value) {
    int none = 0;
    atomic_compare_exchange_strong_explicit(reason, &none, value,
        memory_order_release, memory_order_relaxed);
    atomic_store_explicit(lifecycle, 2, memory_order_release);
}

// A mismatched epoch is deferred only while waiting for a verified natural
// promotion. It never authorizes processing by itself.
static inline bool SGTrialEpochCanArm(uint64_t expected, uint64_t observed,
                                      bool awaitingPromotion, bool promotionVerified,
                                      atomic_uint_fast64_t *pending) {
    if (!expected || !observed) return false;
    if (expected == observed) return !awaitingPromotion || promotionVerified;
    if (!awaitingPromotion || promotionVerified || !pending) return false;
    uint64_t zero = 0;
    atomic_compare_exchange_strong_explicit(pending, &zero, observed,
        memory_order_acq_rel, memory_order_relaxed);
    return false;
}

static inline bool SGTrialPromotionEpochMatches(uint64_t pending, uint64_t expected,
                                                uint64_t observed) {
    return pending != 0 && expected != 0 && observed != 0 &&
        observed != expected && pending == observed;
}

// Maps the remaining portion of a fixed track-time window onto output-local
// frames. When the requested start has passed, search starts at the next frame;
// the end never moves beyond sourceSeconds + widthSeconds.
static inline bool SGTrialCalculateFrameWindow(double sourceSeconds, double widthSeconds,
    double currentTrackSeconds, double sampleRate, uint64_t currentFrame,
    uint64_t featureFrames, uint64_t *firstFrame, uint64_t *lastFrame) {
    if (!isfinite(sourceSeconds) || !isfinite(widthSeconds) ||
        !isfinite(currentTrackSeconds) || !isfinite(sampleRate) ||
        sourceSeconds < 0 || widthSeconds <= 0 || sampleRate < 8000 || sampleRate > 96000 ||
        !featureFrames || !firstFrame || !lastFrame) return false;
    double startOffset = sourceSeconds - currentTrackSeconds;
    double endOffset = sourceSeconds + widthSeconds - currentTrackSeconds;
    if (endOffset < 0 || endOffset * sampleRate < (double)featureFrames) return false;
    if (startOffset < 0) startOffset = 0;
    double firstDelta = round(startOffset * sampleRate);
    double endDelta = round(endOffset * sampleRate);
    if (firstDelta < 0 || endDelta < (double)featureFrames ||
        firstDelta > (double)(UINT64_MAX-currentFrame) ||
        endDelta > (double)(UINT64_MAX-currentFrame)) return false;
    uint64_t first = currentFrame + (uint64_t)firstDelta;
    uint64_t last = currentFrame + (uint64_t)endDelta - featureFrames;
    if (last < first) return false;
    *firstFrame = first;
    *lastFrame = last;
    return true;
}

// An incoming cue uses B's clock only after the exact B occurrence is current.
// The host-clock promotion deadline bounds the preceding wait on A.
static inline bool SGTrialSourceWindowExpired(bool incoming, bool promoted, double position,
                                               double cue, double width, int dspState) {
    return (!incoming || promoted) && dspState < 2 && position > cue + width + 2.0;
}
