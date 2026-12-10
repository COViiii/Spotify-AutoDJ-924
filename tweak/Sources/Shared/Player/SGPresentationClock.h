#pragma once
#include <math.h>
#include <stdbool.h>

// A UI clock for one playback occurrence. Duration is latched from its first
// valid source observation and never follows later presentation-duration edits.
typedef struct {
    double duration, position, sampledAt, rate;
    double recoveryPosition, recoveryAt;
    bool valid, stalled;
    unsigned progressingSamples, recoverySamples;
} SGPresentationClock;

static inline void SGPresentationClockReset(SGPresentationClock *clock) {
    *clock = (SGPresentationClock){0};
}

// A positive cue can be published with loading=true and speed=0 while Spotify
// is installing an authenticated incoming recipe. Latch that cue once; never
// let repeated loading snapshots pull the clock back to it.
static inline bool SGPresentationClockObserveLoadingCue(SGPresentationClock *clock,
    double duration, double position, double now, bool playing, bool authenticatedTransition) {
    if (!clock || clock->valid || !authenticatedTransition || !isfinite(duration) ||
        duration <= 0 || !isfinite(position) || position <= 0 || position >= duration || !isfinite(now)) return false;
    clock->duration = duration;
    clock->position = position;
    clock->sampledAt = now;
    clock->rate = playing ? 1. : 0.;
    clock->valid = true;
    return true;
}

static inline void SGPresentationClockObserve(SGPresentationClock *clock,
    double duration, double position, double now, double rate, bool paused,
    bool explicitSeek) {
    if (!clock || !isfinite(now) || !isfinite(position) || position < 0) return;
    if (!clock->valid) {
        if (!isfinite(duration) || duration <= position) return;
        clock->duration = duration;
        clock->position = position;
        clock->sampledAt = now;
        clock->rate = paused ? 0. : fmax(.1, rate);
        clock->valid = true;
        return;
    }
    // Spotify may publish a shortened recipe duration or a loading state's
    // zero position after the audio has already advanced. Neither is a seek.
    if (clock->stalled) {
        if (!explicitSeek && position < clock->position - 2.) {
            // A stale loading-zero report must not erase the clock. Accept a
            // remote backward seek only after a second, advancing non-loading
            // sample confirms the new position; explicit local seek targets
            // are accepted immediately.
            if (position < .5) { clock->recoverySamples = 0; return; }
            double projected = clock->recoveryPosition + fmax(0., now-clock->recoveryAt) *
                (paused ? 0. : fmax(.1, rate));
            if (!clock->recoverySamples || fabs(position-projected) > .35) {
                clock->recoveryPosition = position; clock->recoveryAt = now; clock->recoverySamples = 1;
                return;
            }
            if (++clock->recoverySamples < 2) return;
        }
        clock->position = position;
        clock->sampledAt = now;
        clock->rate = paused ? 0. : fmax(.1, rate);
        clock->stalled = false;
        clock->recoverySamples = 0;
        return;
    }
    double expected = clock->position + fmax(0., now - clock->sampledAt) * clock->rate;
    if (!explicitSeek && fabs(position - expected) > 2.) return;
    if (!explicitSeek && position < expected) {
        // Source snapshots can trail the projection slightly during an
        // occurrence handoff. Never rewind the displayed clock to reconcile
        // that lag. A true pause is authoritative for the final frozen point.
        if (paused) {
            clock->position = fmin(clock->duration, position);
            clock->sampledAt = now;
            clock->rate = 0.;
        } else if (expected-position <= .05) {
            if (expected > clock->position + .05) ++clock->progressingSamples;
            clock->position = fmin(clock->duration, expected);
            clock->sampledAt = now;
            clock->rate = fmax(.1, rate);
        }
        return;
    }
    if (!explicitSeek && position > clock->position + .05) ++clock->progressingSamples;
    clock->position = position;
    clock->sampledAt = now;
    clock->rate = paused ? 0. : fmax(.1, rate);
}

static inline bool SGPresentationClockHasProgressed(const SGPresentationClock *clock) {
    return clock && clock->valid && clock->progressingSamples > 0;
}

static inline void SGPresentationClockStall(SGPresentationClock *clock, double now) {
    if (!clock || !clock->valid) return;
    clock->position = fmin(clock->duration,
        fmax(0., clock->position + fmax(0., now-clock->sampledAt)*clock->rate));
    clock->sampledAt = now;
    clock->rate = 0.;
    clock->stalled = true;
}

// Freeze at the projected position without entering stale-loading recovery.
static inline void SGPresentationClockPause(SGPresentationClock *clock, double now) {
    if (!clock || !clock->valid || !isfinite(now)) return;
    clock->position = fmin(clock->duration,
        fmax(0., clock->position + fmax(0., now-clock->sampledAt)*clock->rate));
    clock->sampledAt = now;
    clock->rate = 0.;
}

static inline double SGPresentationClockExpectedPosition(const SGPresentationClock *clock, double now) {
    if (!clock || !clock->valid) return -1.;
    return fmin(clock->duration, fmax(0., clock->position + fmax(0., now-clock->sampledAt)*clock->rate));
}

static inline double SGPresentationClockPosition(const SGPresentationClock *clock, double now) {
    if (!clock || !clock->valid) return -1.;
    return SGPresentationClockExpectedPosition(clock, now);
}
