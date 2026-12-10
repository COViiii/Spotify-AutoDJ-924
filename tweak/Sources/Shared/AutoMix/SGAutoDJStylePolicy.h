// Independent conservative transition-character policy, not a track-genre classifier.
#ifndef SG_AUTO_DJ_STYLE_POLICY_H
#define SG_AUTO_DJ_STYLE_POLICY_H
#include <stdbool.h>
#include <stdint.h>
typedef enum {
    SGAutoDJStyleDance, SGAutoDJStyleHipHop, SGAutoDJStylePop, SGAutoDJStyleBeatBlend,
    SGAutoDJStyleCrossfade, SGAutoDJStyleCleanCut, SGAutoDJStyleSilenceRemoval
} SGAutoDJStyleFamily;
// Primary techniques. Dance/Hip-Hop/Pop below remain suitability geometry, not
// primary user-facing styles or an inferred genre classification.
typedef enum {
    SGAutoDJTechniqueFallback, SGAutoDJTechniqueTempo, SGAutoDJTechniqueReverb,
    SGAutoDJTechniqueEcho, SGAutoDJTechniqueFilter, SGAutoDJTechniqueUnderwater,
    SGAutoDJTechniqueLoop, SGAutoDJTechniqueStutter
} SGAutoDJTechnique;
typedef enum {
    SGAutoDJEffectLoop = 1u << 0, SGAutoDJEffectStutter = 1u << 1,
    SGAutoDJEffectReverb = 1u << 2, SGAutoDJEffectEcho = 1u << 3,
    SGAutoDJEffectFilter = 1u << 4, SGAutoDJEffectUnderwater = 1u << 5,
    SGAutoDJEffectEQ = 1u << 6
} SGAutoDJEffect;
typedef enum {
    SGAutoDJStyleInvalid = 1u << 0, SGAutoDJStyleUnsafeGeometry = 1u << 1,
    SGAutoDJStyleTempoManipulation = 1u << 2, SGAutoDJStyleTempoMismatch = 1u << 3,
    SGAutoDJStyleUnknownTempo = 1u << 4, SGAutoDJStyleWrongShape = 1u << 5,
    SGAutoDJStyleIntrusiveRhythm = 1u << 6, SGAutoDJStyleEffectsRestricted = 1u << 7,
    SGAutoDJStyleMissingSilenceEvidence = 1u << 8,
    SGAutoDJStyleUnknownRhythmWindow = 1u << 9,
    SGAutoDJStyleComplexStack = 1u << 10
} SGAutoDJStyleReason;
typedef struct {
    bool beatmatched;
    int presetType; // 1 fade, 2 cut, 3 beat fade, 4 beat cut
    int bars;
    double durationSeconds, speedA, speedB;
    bool hasBpmA, hasBpmB;
    double bpmA, bpmB;
    double startASeconds, startBSeconds, outDurationSeconds, positionSeconds;
    // Verified native effect capabilities/presence only. No effect is requested or synthesized.
    uint32_t effects;
    uint32_t outgoingOnlyEffects; // verified outgoing-only automation; subset of effects
    double rhythmEffectSeconds; // verified active loop/stutter window; 0 means unknown
    bool hasSilenceEvidence;
    double leadingSilenceSeconds, trailingSilenceSeconds; // incoming leading, outgoing trailing; explicit verified evidence only
} SGAutoDJStyleInput;
typedef struct {
    bool eligible;
    double qualityScore; // finite 0..100; 0 on rejection
    uint32_t effectsAllowed;
    uint32_t reasons;
    SGAutoDJStyleFamily family;
} SGAutoDJStyleResult;
// Evaluate each family separately. A family describes this transition, not either song's genre.
// Policy thresholds are deliberately ours. Outgoing cues need >=2 seconds preparation, source
// rates stay within [.8,1.25], matched effective BPMs within log(1.04), allowing octave equivalence.
// Missing BPM remains unknown, caps quality, and cannot authorize rhythmic effects.
// Caller must not select an opaque candidate with effects outside effectsAllowed; this function
// does not remove automation. Rhythm effects require a known active window, not whole-overlap
// duration. Spatial tails/underwater additionally require proven outgoing-only native automation.
// Multiple complex effects are refused; no vocal/energy knowledge is inferred.
// SilenceRemoval requires explicit verified silence spans; native cue presence alone is insufficient.
SGAutoDJStyleResult SGAutoDJStyleEvaluate(const SGAutoDJStyleInput *input, SGAutoDJStyleFamily family);
SGAutoDJStyleResult SGAutoDJStyleBest(const SGAutoDJStyleInput *input);
const char *SGAutoDJStyleFamilyName(SGAutoDJStyleFamily family);
const char *SGAutoDJTechniqueName(SGAutoDJTechnique technique);
const char *SGAutoDJStyleReasonName(SGAutoDJStyleReason reason);
#endif
