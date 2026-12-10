// Presentation of an accepted native transition, in the outgoing recording's source clock.
// Pure C so boundary and failure cases can be checked without a phone or a mock UI.
#ifndef SGR_MIXING_WINDOW_H
#define SGR_MIXING_WINDOW_H
#include <stdbool.h>
#include <math.h>

typedef struct {
    bool acknowledged, observed, enabled, sameOccurrence, playing, paused, loading, localOutput;
    double playbackSpeed, sourcePosition, startMilliseconds, durationMilliseconds;
} SGRMixingWindow;

static inline bool SGRMixingWindowProgress(SGRMixingWindow window, double *progress) {
    if (progress) *progress = 0;
    if (!window.acknowledged || !window.observed || !window.enabled || !window.sameOccurrence ||
        !window.playing || window.paused || window.loading || !window.localOutput ||
        !isfinite(window.playbackSpeed) || fabs(window.playbackSpeed - 1) >= .001 ||
        !isfinite(window.sourcePosition) || window.sourcePosition < 0 ||
        !isfinite(window.startMilliseconds) || window.startMilliseconds < 0 ||
        !isfinite(window.durationMilliseconds) || window.durationMilliseconds <= 0) return false;
    double start = window.startMilliseconds / 1000;
    double duration = window.durationMilliseconds / 1000;
    double end = start + duration;
    if (!isfinite(end) || end <= start || window.sourcePosition < start || window.sourcePosition >= end) return false;
    if (progress) *progress = (window.sourcePosition - start) / duration;
    return true;
}
#endif
