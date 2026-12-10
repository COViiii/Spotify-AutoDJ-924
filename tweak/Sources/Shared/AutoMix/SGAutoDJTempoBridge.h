// A temporary, pitch-preserving change to the pace of one solo passage.
// The streaming mixer supplies exactly as many source frames as it plays. The
// integral of the curve is therefore constrained to the original duration.
#pragma once
#include <math.h>
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    double seconds;
    double entryRate;
    double exitRate;
    double easeInSeconds; // 1x B reaching entryRate after an unwarped native overlap
} SGAutoDJTempoCurve;

static inline SGAutoDJTempoCurve SGAutoDJTempoCurveMake(double bpmA, double bpmB,
        double nativeRateA, double nativeRateB, bool beatmatched, bool incoming) {
    SGAutoDJTempoCurve none = {0, 1, 1, 0};
    if (!isfinite(bpmA) || !isfinite(bpmB) || bpmA < 40 || bpmB > 240 ||
        bpmB < bpmA * 1.015 || bpmB > bpmA * 1.16 ||
        !isfinite(nativeRateA) || !isfinite(nativeRateB)) return none;

    // For two native tempo-locked decks, approach their actual playback rates
    // at the edges. Small discrepancies between independent tempo estimates
    // are normal; a disagreement bigger than 1.5% can't justify a ramp.
    if (beatmatched) {
        if (nativeRateA < .998 || nativeRateA > 1.08 || nativeRateB < .92 || nativeRateB > 1.002 ||
            fabs(log(bpmA * nativeRateA / (bpmB * nativeRateB))) > log(1.015)) return none;
    } else if (!incoming || fabs(nativeRateA - 1) > .001 || fabs(nativeRateB - 1) > .001) {
        return none;
    }
    double delta = incoming ? (beatmatched ? 1 - nativeRateB : 1 - sqrt(bpmA / bpmB)) : nativeRateA - 1;
    if (delta < .005) return none;
    // Keep the solo passage within five percent of its source tempo.
    delta = fmin(delta, .05);
    double seconds = fmin(12., fmax(5., 16. * 60. / (incoming ? bpmB : bpmA)));
    SGAutoDJTempoCurve curve = {seconds, incoming ? 1 - delta : 1, incoming ? 1 : 1 + delta, beatmatched ? 0 : .60};
    return curve;
}

// Hermite interpolation of the *lag*, with zero lag at both ends. At 1x the
// source and output clocks agree. Each compensation lobe peaks at one third
// of the requested change for matched curves. The unity-entry version accounts
// for its short lead in separately. The live read pointer never runs ahead.
static inline double SGAutoDJTempoDelay(SGAutoDJTempoCurve curve, double t) {
    if (t <= 0 || t >= 1) return 0.;
    if (curve.easeInSeconds > 0) {
        double w = curve.easeInSeconds / curve.seconds;
        double delta = 1. - curve.entryRate;
        if (t < w) {
            double u = t / w;
            return curve.easeInSeconds * delta * .5 * (u - sin(M_PI * u) / M_PI);
        }
        double s = (t - w) / (1. - w);
        double initialLag = .5 * curve.easeInSeconds * delta;
        return (1. - s) * (1. - s) * (initialLag * (1. + 2. * s) +
            s * (curve.seconds - curve.easeInSeconds) * delta);
    }
    double remaining = 1 - t;
    return curve.seconds * t * remaining *
        ((1 - curve.entryRate) * remaining + (curve.exitRate - 1) * t);
}

enum { SGTempoRingFrames = 16384, SGTempoRingMask = SGTempoRingFrames - 1 };
typedef struct {
    // Both channels share one delay search, preserving the stereo image.
    float history[2][SGTempoRingFrames];
    int length, at, hop, phase, oldDelay, newDelay, search, correlation;
    int releaseLength, releaseAt;
    double rate;
    SGAutoDJTempoCurve curve;
} SGAutoDJTempoDSP;

static inline bool SGAutoDJTempoDSPBegin(SGAutoDJTempoDSP *d, SGAutoDJTempoCurve curve, double rate) {
    if (!d) return false;
    d->length = 0;
    if (!isfinite(rate) || rate < 22050 || rate > 96000 || !isfinite(curve.seconds) ||
        curve.seconds < .5 || curve.seconds > 12 || !isfinite(curve.entryRate) ||
        !isfinite(curve.exitRate) || curve.entryRate < .945 || curve.entryRate > 1 ||
        curve.exitRate < 1 || curve.exitRate > 1.055 ||
        !isfinite(curve.easeInSeconds) || curve.easeInSeconds < 0 || curve.easeInSeconds >= curve.seconds ||
        (curve.entryRate != 1 && curve.exitRate != 1) || (curve.easeInSeconds && curve.exitRate != 1) || (curve.entryRate == 1 && curve.exitRate == 1)) return false;
    d->releaseLength = d->releaseAt = 0;
    d->rate = rate;
    d->length = (int)llround(curve.seconds * rate);
    d->at = d->phase = d->oldDelay = d->newDelay = 0;
    d->hop = (int)llround(rate * .012);
    d->search = (int)llround(rate * .0025);
    d->correlation = (int)llround(rate * .006);
    d->curve = curve;
    return true;
}

static inline double SGAutoDJTempoScore(const SGAutoDJTempoDSP *d, int delay, int target, int step) {
    double xy = 0, xx = 1e-14, yy = 1e-14;
    for (int k = 1; k <= d->correlation; k += step) {
        unsigned i = (unsigned)(d->at - k - d->oldDelay) & SGTempoRingMask;
        unsigned j = (unsigned)(d->at - k - delay) & SGTempoRingMask;
        for (unsigned c = 0; c < 2; c++) {
            float x = d->history[c][i], y = d->history[c][j];
            xy += x * y; xx += x * x; yy += y * y;
        }
    }
    // Discourage accumulating drift on tonal or silent material where many
    // adjacent peaks are equally good. Always score against the absolute clock.
    return xy / sqrt(xx * yy) - .04 * fabs((double)delay - target) / d->search;
}

static inline int SGAutoDJTempoNextDelay(SGAutoDJTempoDSP *d) {
    // Make the last full grain meet the original source before handing it back.
    if (d->length - d->at <= 2 * d->hop) return 0;
    double t = (d->at + d->hop * .5) / d->length;
    int target = (int)llround(d->rate * SGAutoDJTempoDelay(d->curve, t));
    int maxHistory = d->at - d->correlation;
    if (maxHistory <= 0 || target <= 0) return 0;
    if (d->oldDelay > maxHistory) return d->oldDelay;
    int low = target > d->search ? target - d->search : 0;
    int high = target + d->search;
    if (high > maxHistory) high = maxHistory;
    if (target > high) target = high;
    if (low > high) return high;
    int coarse = (int)fmax(2, round(d->rate / 12000.));
    int best = target;
    double bestScore = SGAutoDJTempoScore(d, target, target, coarse);
    for (int i = low; i <= high; i += coarse) {
        double score = SGAutoDJTempoScore(d, i, target, coarse);
        if (score > bestScore) { bestScore = score; best = i; }
    }
    int a = best - coarse, b = best + coarse;
    if (a < low) a = low;
    if (b > high) b = high;
    for (int i = a; i <= b; i++) {
        double score = SGAutoDJTempoScore(d, i, target, coarse);
        if (score > bestScore) { bestScore = score; best = i; }
    }
    return best;
}

// Single render-thread owner, arbitrary callback sizes. Grain playback is 1x:
// only the source position between successive grains changes. No allocation,
// locks, nonlocal state or sample interpolation. After duration the PCM passes
// through byte-for-byte, including the rest of a partially consumed buffer.
static inline void SGAutoDJTempoDSPProcess(SGAutoDJTempoDSP *d, float *left, float *right,
                                           unsigned frames, unsigned stride) {
    if (!d || !left || !right || !stride) return;
    for (unsigned i = 0; i < frames && d->at < d->length; i++, left += stride, right += stride) {
        if (!d->phase) {
            d->oldDelay = d->newDelay;
            d->newDelay = SGAutoDJTempoNextDelay(d);
        }
        unsigned write = (unsigned)d->at & SGTempoRingMask;
        d->history[0][write] = *left;
        d->history[1][write] = *right;
        unsigned a = (unsigned)(d->at - d->oldDelay) & SGTempoRingMask;
        unsigned b = (unsigned)(d->at - d->newDelay) & SGTempoRingMask;
        float u = (float)d->phase / d->hop;
        float w = u * u * (3.f - 2.f * u);
        *left = d->history[0][a] + w * (d->history[0][b] - d->history[0][a]);
        *right = d->history[1][a] + w * (d->history[1][b] - d->history[1][a]);
        if (d->releaseLength) {
            float dry = (float)++d->releaseAt / d->releaseLength;
            dry = dry * dry * (3.f - 2.f * dry);
            *left += dry * (d->history[0][write] - *left);
            *right += dry * (d->history[1][write] - *right);
            if (d->releaseAt >= d->releaseLength) { d->at = d->length; return; }
        }
        d->at++;
        if (++d->phase == d->hop) d->phase = 0;
    }
}
