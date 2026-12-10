#include "SGAutoDJPlanner.h"
#include <limits.h>
#include <math.h>

static unsigned groupOf(SGAutoDJAlgorithm algorithm) {
    return algorithm <= SGAutoDJBeatMatchedCrossfade ? 0 : algorithm <= SGAutoDJSoftSkip ? 1 : 2;
}

SGAutoDJResult SGAutoDJSelect(const SGAutoDJCandidate *candidates, size_t count,
                             uint64_t seed, SGAutoDJSelectionEntry *scratch, size_t capacity,
                             SGAutoDJSelection *out) {
    if (!out || (count && (!candidates || !scratch)) || capacity < count) return SGAutoDJInvalidInput;
    unsigned preferred = 3;
    for (size_t i = 0; i < count; ++i) {
        if (candidates[i].algorithm < SGAutoDJDance || candidates[i].algorithm > SGAutoDJFallbackCrossfade ||
            !isfinite(candidates[i].score)) return SGAutoDJInvalidInput;
        if (candidates[i].score > 0 && groupOf(candidates[i].algorithm) < preferred) preferred = groupOf(candidates[i].algorithm);
    }
    if (preferred == 3) return SGAutoDJNoCandidates;

    size_t used = 0;
    for (size_t i = 0; i < count; ++i) {
        SGAutoDJCandidate candidate = candidates[i];
        if (candidate.score <= 0 || groupOf(candidate.algorithm) != preferred) continue;
        SGAutoDJSelectionEntry entry = {i, candidate.score, candidate.styleID, 0};
        size_t j = used;
        while (j && (scratch[j - 1].score < entry.score ||
                     (scratch[j - 1].score == entry.score && scratch[j - 1].styleID > entry.styleID))) {
            scratch[j] = scratch[j - 1];
            --j;
        }
        scratch[j] = entry;
        ++used;
    }

    int64_t total = 0;
    // A single preferred candidate bypasses weight generation in the recovered selector.
    if (used > 1) for (size_t i = 0; i < used; ++i) {
        // Native signed conversions/additions trap. Refuse values outside that domain instead;
        // converting a double at 2^63 would otherwise be undefined in C.
        double scaled = scratch[i].score * 1000;
        if (!isfinite(scaled) || scaled >= 0x1p63) return SGAutoDJWeightOverflow;
        scratch[i].weight = (int64_t)scaled;
        if (scratch[i].weight > INT64_MAX - total) return SGAutoDJWeightOverflow;
        total += scratch[i].weight;
    }
    SGAutoDJSelection selection = {scratch[0].candidateIndex, used, preferred, total, 0};
    if (used > 1 && total > 0) {
        selection.draw = seed % (uint64_t)total;
        int64_t cumulative = 0;
        for (size_t i = 0; i < used; ++i) {
            cumulative += scratch[i].weight; // already checked by the total above
            if (selection.draw < (uint64_t)cumulative) {
                selection.candidateIndex = scratch[i].candidateIndex;
                break;
            }
        }
    }
    *out = selection;
    return SGAutoDJOK;
}

bool SGAutoDJSeedUTF8(const unsigned char *bytes, size_t count, uint64_t *out) {
    if (!out || (!bytes && count)) return false;
    uint64_t hash = 5381;
    for (size_t i = 0; i < count; ++i) hash = hash * 33 + bytes[i];
    *out = hash;
    return true;
}

const char *SGAutoDJAlgorithmName(SGAutoDJAlgorithm algorithm) {
    switch (algorithm) {
        case SGAutoDJDance: return "beat-matched-dance";
        case SGAutoDJHipHop: return "beat-matched-hip-hop";
        case SGAutoDJPop: return "beat-matched-pop";
        case SGAutoDJBeatMatchedCrossfade: return "beat-matched-filtered-crossfade";
        case SGAutoDJSmartCrossfade: return "smart-crossfade";
        case SGAutoDJDeadAirRemoval: return "dead-air-removal";
        case SGAutoDJSoftSkip: return "soft-skip";
        case SGAutoDJFallbackCrossfade: return "fallback-crossfade";
    }
    return "unknown";
}

int SGAutoDJRequiredComplexity(SGAutoDJAlgorithm algorithm) {
    static const unsigned char required[] = {3, 3, 3, 3, 2, 1, 2, 0};
    return algorithm >= SGAutoDJDance && algorithm <= SGAutoDJFallbackCrossfade ? required[algorithm] : -1;
}

bool SGAutoDJComplexityAllowed(SGAutoDJAlgorithm algorithm, unsigned maximumComplexity,
                               unsigned outgoingComplexities, unsigned incomingComplexities) {
    int required = SGAutoDJRequiredComplexity(algorithm);
    if (required < 0 || maximumComplexity > 3 || maximumComplexity < (unsigned)required) return false;
    unsigned bit = 1u << required;
    return (outgoingComplexities & bit) && (incomingComplexities & bit);
}

bool SGAutoDJAcousticnessAllows(bool present, double value) {
    return !present || (isfinite(value) && (value < .85 || value > 1));
}

bool SGAutoDJDanceabilityAllows(bool present, double value) {
    return !present || (isfinite(value) && value >= .3 && value <= 1);
}

static double canonicalTempo(SGAutoDJTempo tempo) {
    return tempo.representation == SGAutoDJBeatDuration ? 60 / tempo.value : tempo.value;
}

static bool validTempo(SGAutoDJTempo tempo) {
    return tempo.representation >= SGAutoDJBeatsPerMinute && tempo.representation <= SGAutoDJBeatDuration &&
        isfinite(tempo.value) && tempo.value > 0 && isfinite(canonicalTempo(tempo)) && canonicalTempo(tempo) > 0;
}

bool SGAutoDJCompareTempos(SGAutoDJTempo first, SGAutoDJTempo second, double tolerance,
                           SGAutoDJTempoMatch *out) {
    if (!out || !validTempo(first) || !validTempo(second) || !isfinite(tolerance) || tolerance < 0) return false;
    static const double factors[] = {.5, 1, 2};
    double firstBPM = canonicalTempo(first), bestDistance = INFINITY, bestPayload = 0, bestFactor = 0;
    for (size_t i = 0; i < 3; ++i) {
        SGAutoDJTempo scaled = {second.representation == SGAutoDJBeatDuration ? second.value / factors[i] :
                                second.value * factors[i], second.representation};
        if (!validTempo(scaled)) continue;
        double distance = fabs(log(canonicalTempo(scaled)) - log(firstBPM));
        if (!bestFactor || distance < bestDistance) {
            bestDistance = distance; bestPayload = scaled.value; bestFactor = factors[i];
        }
    }
    if (!bestFactor) return false;
    bool identical = first.representation == second.representation ? first.value == bestPayload :
        firstBPM == canonicalTempo((SGAutoDJTempo){bestPayload, second.representation});
    SGAutoDJTempoMatch result = {identical ? SGAutoDJTempoIdentical : bestDistance <= tolerance ?
        SGAutoDJTempoSimilar : SGAutoDJTempoIncompatible, bestFactor, bestDistance};
    *out = result;
    return true;
}

bool SGAutoDJRhythmicCandidateEligible(const SGAutoDJRhythmicCandidateEvidence *e) {
    if (!e || !e->exactPairVerified || !e->routeVerified || !e->nativePlainShortFallback ||
        !e->selectorCompleted || !e->beatGridTrusted || !e->sourceMappingTrusted) return false;
    if (!isfinite(e->outgoingBPM) || !isfinite(e->incomingBPM) ||
        e->outgoingBPM < 40.0 || e->outgoingBPM > 240.0 ||
        e->incomingBPM < 40.0 || e->incomingBPM > 240.0 ||
        !isfinite(e->beatGridConfidence) || e->beatGridConfidence < 0.90 || e->beatGridConfidence > 1.0 ||
        !isfinite(e->sourceSeconds) || !isfinite(e->sourceBoundsStart) || !isfinite(e->sourceBoundsEnd) ||
        e->sourceBoundsStart < 0.0 || e->sourceBoundsEnd <= e->sourceBoundsStart ||
        e->sourceSeconds < e->sourceBoundsStart || e->sourceSeconds > e->sourceBoundsEnd ||
        !isfinite(e->transientStrength) || e->transientStrength < 0.70 || e->transientStrength > 1.0 ||
        !isfinite(e->vocalLikelihood) || e->vocalLikelihood < 0.0 || e->vocalLikelihood > 0.15 ||
        !isfinite(e->incomingQuietRMS) || e->incomingQuietRMS < 0.0 || e->incomingQuietRMS > 0.01) return false;
    SGAutoDJTempoMatch match;
    return SGAutoDJCompareTempos((SGAutoDJTempo){e->outgoingBPM, SGAutoDJBeatsPerMinute},
                                 (SGAutoDJTempo){e->incomingBPM, SGAutoDJBeatsPerMinute},
                                 0.04, &match) && match.relationship != SGAutoDJTempoIncompatible;
}

static const double slopeEpsilon = 1e-6;

bool SGAutoDJTimeMapValid(const SGAutoDJTimeMap *map) {
    if (!map || !isfinite(map->songAnchor) || !isfinite(map->transitionAnchor)) return false;
    if (!map->hasRamp) return true;
    if (!isfinite(map->rampStart) || !isfinite(map->rampEnd) ||
        !isfinite(map->startRate) || !isfinite(map->endRate) ||
        map->startRate <= 0 || map->endRate <= 0 ||
        map->songAnchor > map->rampStart || map->rampStart > map->rampEnd) return false;
    double duration = map->rampEnd - map->rampStart;
    return isfinite(duration) && (!duration || isfinite((map->endRate - map->startRate) / duration));
}

static double rampSlope(const SGAutoDJTimeMap *map) {
    double duration = map->rampEnd - map->rampStart;
    return duration > 0 ? (map->endRate - map->startRate) / duration : 0;
}

static double meanRate(const SGAutoDJTimeMap *map) {
    return map->startRate * 0.5 + map->endRate * 0.5;
}

static double rampElapsed(const SGAutoDJTimeMap *map, double sourceOffset) {
    if (sourceOffset <= 0) return 0;
    double slope = rampSlope(map);
    if (fabs(slope) < slopeEpsilon) return sourceOffset / meanRate(map);
    double change = slope * sourceOffset / map->startRate;
    if (isfinite(change) && change > -.5) return log1p(change) / slope;
    // Near a vanishing endpoint, 1 + change can round to zero. Interpolate from
    // both positive endpoints instead; separate logs also avoid overflowing r/r0.
    double fraction = sourceOffset / (map->rampEnd - map->rampStart);
    double rate = (1 - fraction) * map->startRate + fraction * map->endRate;
    return (log(rate) - log(map->startRate)) / slope;
}

static double rampSource(const SGAutoDJTimeMap *map, double elapsed) {
    if (elapsed <= 0) return 0;
    double slope = rampSlope(map);
    if (fabs(slope) < slopeEpsilon) return elapsed * meanRate(map);
    double power = elapsed * slope;
    if (fabs(power) < .5) return map->startRate * expm1(power) / slope;
    // The rate can be representable even when exp(power) alone overflows.
    double logarithm = log(map->startRate) + power;
    double low = log(fmin(map->startRate, map->endRate));
    double high = log(fmax(map->startRate, map->endRate));
    double rate = exp(fmax(low, fmin(high, logarithm)));
    return (rate - map->startRate) / slope;
}

static bool publish(double value, double *out) {
    if (!out || !isfinite(value)) return false;
    *out = value;
    return true;
}

bool SGAutoDJTransitionTime(const SGAutoDJTimeMap *map, double songTime, double *out) {
    if (!out || !SGAutoDJTimeMapValid(map) || !isfinite(songTime)) return false;
    if (!map->hasRamp || songTime < map->songAnchor)
        return publish(map->transitionAnchor + (songTime - map->songAnchor), out);
    double before = fmax(0, fmin(map->rampStart, songTime) - map->songAnchor) / map->startRate;
    double offset = fmax(0, fmin(map->rampEnd, songTime) - map->rampStart);
    double after = fmax(0, songTime - map->rampEnd) / map->endRate;
    return publish(map->transitionAnchor + before + rampElapsed(map, offset) + after, out);
}

bool SGAutoDJSongTime(const SGAutoDJTimeMap *map, double transitionTime, double *out) {
    if (!out || !SGAutoDJTimeMapValid(map) || !isfinite(transitionTime)) return false;
    if (!map->hasRamp || transitionTime < map->transitionAnchor)
        return publish(map->songAnchor + (transitionTime - map->transitionAnchor), out);
    double before = (map->rampStart - map->songAnchor) / map->startRate;
    double duration = map->rampEnd - map->rampStart;
    double during = rampElapsed(map, duration);
    double elapsed = transitionTime - map->transitionAnchor;
    if (!isfinite(before) || !isfinite(during) || !isfinite(elapsed)) return false;
    double source = fmin(before, elapsed) * map->startRate;
    double ramp = rampSource(map, fmax(0, fmin(before + during, elapsed) - before));
    // Roundoff at the boundary must not advance a deck past its planned source endpoint.
    source += fmax(0, fmin(duration, ramp));
    source += fmax(0, elapsed - before - during) * map->endRate;
    return publish(map->songAnchor + source, out);
}

bool SGAutoDJPlaybackRate(const SGAutoDJTimeMap *map, double transitionTime, double *out) {
    double source;
    if (!out || !SGAutoDJSongTime(map, transitionTime, &source)) return false;
    if (!map->hasRamp) return publish(1, out);
    if (source >= map->rampEnd) return publish(map->endRate, out);
    if (source <= map->rampStart) return publish(map->startRate, out);
    return publish(map->startRate + (map->endRate - map->startRate) *
                   ((source - map->rampStart) / (map->rampEnd - map->rampStart)), out);
}
