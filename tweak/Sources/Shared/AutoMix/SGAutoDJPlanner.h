// Independent transition-selection and timing primitives. No Apple private framework, resource,
// catalog service or Spotify deck is loaded here. See docs/automix-engine.md for the recovered
// behavior, remaining unknowns, and the two-source playback boundary.
#ifndef SG_AUTO_DJ_PLANNER_H
#define SG_AUTO_DJ_PLANNER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    SGAutoDJDance = 0,
    SGAutoDJHipHop = 1,
    SGAutoDJPop = 2,
    SGAutoDJBeatMatchedCrossfade = 3,
    SGAutoDJSmartCrossfade = 4,
    SGAutoDJDeadAirRemoval = 5,
    SGAutoDJSoftSkip = 6,
    SGAutoDJFallbackCrossfade = 7,
} SGAutoDJAlgorithm;

typedef struct {
    SGAutoDJAlgorithm algorithm;
    int64_t styleID;
    double score;
} SGAutoDJCandidate;

typedef enum {
    SGAutoDJOK,
    SGAutoDJNoCandidates,
    SGAutoDJInvalidInput,
    SGAutoDJWeightOverflow,
} SGAutoDJResult;

// Caller-owned scratch; size at least candidateCount. Selection is control-thread work, not an
// audio callback. Scratch is overwritten, candidates are read only. No allocation or randomness.
typedef struct {
    size_t candidateIndex;
    double score;
    int64_t styleID;
    int64_t weight;
} SGAutoDJSelectionEntry;

typedef struct {
    size_t candidateIndex;     // index in the caller's original candidates
    size_t preferredCount;
    unsigned priorityGroup;   // 0: beat matched, 1: simpler, 2: fallback
    int64_t totalWeight;
    uint64_t draw;             // seed % totalWeight, or 0 with no weighted draw
} SGAutoDJSelection;

// Reject non-finite/negative-tag input; discard finite scores <= 0. Prefer algorithms 0..3, then
// 4..6, then 7. Sort score descending, styleID ascending; exact ties retain input order. Weights
// truncate(score*1000). A singleton or all-zero weights selects the first preferred candidate.
// Sum/conversion overflow returns an error instead of reproducing a native integer trap.
// out is unchanged on failure. The seed producer is separate; this is not a fresh RNG draw.
SGAutoDJResult SGAutoDJSelect(const SGAutoDJCandidate *candidates, size_t candidateCount,
                             uint64_t seed, SGAutoDJSelectionEntry *scratch, size_t scratchCount,
                             SGAutoDJSelection *out);

// The recovered UTF-8 hash stage: unsigned wrapping h = h*33 + byte, initialized to 5381.
// This does not assume the still-unverified song-property/rounding stage that supplies its text.
bool SGAutoDJSeedUTF8(const unsigned char *bytes, size_t count, uint64_t *out);
const char *SGAutoDJAlgorithmName(SGAutoDJAlgorithm algorithm);

// Normalized metadata gates recovered separately from final candidate selection. Complexity tags:
// 0 fallback, 1 crossfade, 2 crossfade with effects, 3 time-stretched crossfade with effects.
// Each song's mask sets bit `tag` for every complexity it supports. Both must contain the exact
// required tag; a higher tag alone does not imply support for lower tags. Invalid input fails closed.
int SGAutoDJRequiredComplexity(SGAutoDJAlgorithm algorithm);
bool SGAutoDJComplexityAllowed(SGAutoDJAlgorithm algorithm, unsigned maximumComplexity,
                               unsigned outgoingComplexities, unsigned incomingComplexities);
// These main-section predicates occur in the shared Dance/Filtered-crossfade eligibility path.
// Missing metrics pass. The observed acousticness predicate also accepts values >1; do not infer
// that out-of-range metadata is a normal valid analysis score. Non-finite values fail here.
bool SGAutoDJAcousticnessAllows(bool present, double mainValue);
bool SGAutoDJDanceabilityAllows(bool present, double mainValue);

typedef enum {
    SGAutoDJBeatsPerMinute = 0,
    SGAutoDJBeatDuration = 1, // seconds per beat
} SGAutoDJTempoRepresentation;
typedef struct {
    double value;
    SGAutoDJTempoRepresentation representation;
} SGAutoDJTempo;
typedef enum {
    SGAutoDJTempoIncompatible,
    SGAutoDJTempoIdentical,
    SGAutoDJTempoSimilar,
} SGAutoDJTempoRelationship;
typedef struct {
    SGAutoDJTempoRelationship relationship;
    double secondTempoScale; // .5, 1 or 2, applied to the SECOND argument's BPM
    double logarithmicDistance;
} SGAutoDJTempoMatch;

// Recovered Dance/Filtered eligibility tolerance; natural-log BPM ratio, not a BPM percentage.
#define SG_AUTO_DJ_BEAT_MATCHED_TEMPO_TOLERANCE 0.287
// Choose .5, 1, 2 in that order to minimize abs(log(scaled second BPM) - log(first BPM)).
// Strictly smaller distances replace the best, so ties keep the earlier factor. For beat-duration
// payloads scaling divides the payload; exact equality compares payloads when representations match.
// Positive finite tempos/canonical BPM and finite nonnegative tolerance required (a deliberate
// guard absent from the native primitive). Incompatible is a successful comparison, not an error.
// secondTempoScale reports the nearest factor even for incompatible results; do not render it then.
bool SGAutoDJCompareTempos(SGAutoDJTempo first, SGAutoDJTempo second, double tolerance,
                           SGAutoDJTempoMatch *out);

// Quarantined admission gate for a future PCM-derived rhythmic transfer candidate. This is
// deliberately not called by the production streaming planner: the native Spotify recipe and
// its fallback remain authoritative until the live selector has physical-device evidence.
// Values must come from a bounded selector over the exact outgoing/incoming PCM windows, and the
// booleans must be backed by the caller's exact pair/route/source-map witnesses.
typedef struct {
    bool exactPairVerified;
    bool routeVerified;
    bool nativePlainShortFallback;
    bool selectorCompleted;
    bool beatGridTrusted;
    bool sourceMappingTrusted;
    double outgoingBPM;
    double incomingBPM;
    double beatGridConfidence;
    double sourceSeconds;
    double sourceBoundsStart;
    double sourceBoundsEnd;
    double transientStrength;
    double vocalLikelihood;
    double incomingQuietRMS;
} SGAutoDJRhythmicCandidateEvidence;

// True only for an exact, mapped pair with trusted near-matched beat grids, a strong low-vocal
// outgoing transient, and a quiet incoming region. Does not authorize playback or replace a
// native recipe. A NULL or malformed evidence record fails closed.
bool SGAutoDJRhythmicCandidateEligible(const SGAutoDJRhythmicCandidateEvidence *evidence);

typedef struct {
    double songAnchor;
    double transitionAnchor;
    bool hasRamp;
    // Source-song seconds, not output time. songAnchor <= rampStart <= rampEnd.
    double rampStart;
    double rampEnd;
    double startRate;
    double endRate;
} SGAutoDJTimeMap;

// A missing ramp, and queries before the anchor, use unit-slope extrapolation. A present ramp is
// linear in source time, with constant-rate tails. Elapsed output time integrates 1/r(source).
// The near-flat branch uses mean rate when abs(source-time slope) < 1e-6. log1p/expm1 improve
// numerical stability; this is mathematically equivalent, not a bit-identical Apple implementation.
// No allocation, locks, logging, I/O or Objective-C. Finite positive rates only. False leaves out
// unchanged. The public SongSchedule's closed-range check belongs to the caller, not this map.
bool SGAutoDJTimeMapValid(const SGAutoDJTimeMap *map);
bool SGAutoDJTransitionTime(const SGAutoDJTimeMap *map, double songTime, double *out);
bool SGAutoDJSongTime(const SGAutoDJTimeMap *map, double transitionTime, double *out);
bool SGAutoDJPlaybackRate(const SGAutoDJTimeMap *map, double transitionTime, double *out);

#ifdef __cplusplus
}
#endif
#endif
