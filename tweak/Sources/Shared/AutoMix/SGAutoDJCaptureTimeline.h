#pragma once
// POD bookkeeping shared by the driver capture and its portable regression harness.
// The caller owns synchronization and storage. No allocation, waits, clocks or PCM access.
// outputSourceFrame is an output-local mixer-pull counter, NEVER recording position.
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <math.h>

enum {
    SGAutoDJCaptureEpochChange       = 1u << 0,
    SGAutoDJCaptureSourceJump        = 1u << 1,
    SGAutoDJCaptureHostReversal      = 1u << 2,
    SGAutoDJCaptureDroppedCallbacks  = 1u << 3,
    SGAutoDJCaptureInvalidInput      = 1u << 4,
    SGAutoDJCaptureNativeError       = 1u << 5,
    SGAutoDJCaptureNativeSilence     = 1u << 6,
    SGAutoDJCaptureSanitizedSamples  = 1u << 7,
    SGAutoDJCaptureLimitTruncated    = 1u << 8,
    SGAutoDJCaptureTimelineOverflow  = 1u << 9,
    SGAutoDJCaptureRateChange        = 1u << 10,
    SGAutoDJCaptureDropCounterReset  = 1u << 11,
};

typedef struct {
    uint64_t wavFrameOffset, epoch, hostTicks, droppedCallbacksTotal;
    double outputSourceFrame, sampleRate;
    uint32_t callbackFrames, capturedFrames;
    uint32_t formatFlags, channels, bytesPerFrame, nativeFlags, flags;
    int32_t nativeStatus;
    uint32_t sanitizedSamples;
} SGAutoDJCaptureSpan;

typedef struct {
    SGAutoDJCaptureSpan *spans;
    size_t capacity, count;
    uint64_t wavFrames;
    bool overflowed;
    // Kept separately when the ledger is full: zero captured frames, no unmapped PCM.
    SGAutoDJCaptureSpan overflowEvent;
} SGAutoDJCaptureTimeline;

static inline void SGAutoDJCaptureTimelineReset(SGAutoDJCaptureTimeline *timeline,
    SGAutoDJCaptureSpan *storage, size_t capacity) {
    *timeline = (SGAutoDJCaptureTimeline){.spans=storage, .capacity=capacity};
}

static inline uint32_t SGAutoDJCaptureFramesToTake(uint64_t limit, uint64_t used, uint32_t frames) {
    if (used >= limit) return 0;
    uint64_t remaining = limit - used;
    return remaining < frames ? (uint32_t)remaining : frames;
}

// Reserve BEFORE copying PCM. Returned storage is owned by the caller until it releases its lock.
// A zero-length invalid/native-error event is useful evidence and is not a WAV data span.
static inline SGAutoDJCaptureSpan *SGAutoDJCaptureTimelineAppend(SGAutoDJCaptureTimeline *timeline,
    SGAutoDJCaptureSpan observation) {
    if (timeline->overflowed) return NULL;
    observation.wavFrameOffset = timeline->wavFrames;
    if (observation.capturedFrames > observation.callbackFrames ||
        observation.capturedFrames > UINT64_MAX - timeline->wavFrames) {
        observation.capturedFrames = 0;
        observation.flags |= SGAutoDJCaptureInvalidInput;
    }
    if (observation.capturedFrames && observation.capturedFrames < observation.callbackFrames)
        observation.flags |= SGAutoDJCaptureLimitTruncated;
    if (timeline->count) {
        const SGAutoDJCaptureSpan *previous = &timeline->spans[timeline->count - 1];
        if (observation.epoch != previous->epoch) observation.flags |= SGAutoDJCaptureEpochChange;
        else if (isfinite(observation.outputSourceFrame) && isfinite(previous->outputSourceFrame) &&
            fabs(observation.outputSourceFrame - (previous->outputSourceFrame + previous->callbackFrames)) > .5)
            observation.flags |= SGAutoDJCaptureSourceJump;
        if (observation.hostTicks < previous->hostTicks) observation.flags |= SGAutoDJCaptureHostReversal;
        if (isfinite(observation.sampleRate) && isfinite(previous->sampleRate) &&
            observation.sampleRate != previous->sampleRate) observation.flags |= SGAutoDJCaptureRateChange;
        if (observation.droppedCallbacksTotal > previous->droppedCallbacksTotal)
            observation.flags |= SGAutoDJCaptureDroppedCallbacks;
        if (observation.droppedCallbacksTotal < previous->droppedCallbacksTotal)
            observation.flags |= SGAutoDJCaptureDropCounterReset;
    } else if (observation.droppedCallbacksTotal) observation.flags |= SGAutoDJCaptureDroppedCallbacks;
    if (!timeline->spans || timeline->count >= timeline->capacity) {
        observation.capturedFrames = 0;
        observation.flags |= SGAutoDJCaptureTimelineOverflow;
        timeline->overflowEvent = observation;
        timeline->overflowed = true;
        return NULL;
    }
    SGAutoDJCaptureSpan *span = &timeline->spans[timeline->count++];
    *span = observation;
    timeline->wavFrames += observation.capturedFrames;
    return span;
}

static inline uint64_t SGAutoDJCaptureTrailingDrops(const SGAutoDJCaptureTimeline *timeline, uint64_t total) {
    uint64_t recorded = timeline->overflowed ? timeline->overflowEvent.droppedCallbacksTotal :
        timeline->count ? timeline->spans[timeline->count - 1].droppedCallbacksTotal : 0;
    return total > recorded ? total - recorded : 0;
}
