#include "SGAutoDJStylePolicy.h"
#include "SGAutoDJPlanner.h"
#include <math.h>

static SGAutoDJStyleResult reject(uint32_t reasons) {
    return (SGAutoDJStyleResult){false, 0, 0, reasons, SGAutoDJStyleBeatBlend};
}
static double bounded(double value) { return fmax(0, fmin(100, value)); }
static SGAutoDJStyleResult evaluate(const SGAutoDJStyleInput *v, SGAutoDJStyleFamily family) {
    const uint32_t all = (1u << 7) - 1;
    if (!v || family < SGAutoDJStyleDance || family > SGAutoDJStyleSilenceRemoval ||
        v->presetType < 1 || v->presetType > 4 || v->bars < 0 || (v->effects & ~all) || (v->outgoingOnlyEffects & ~v->effects) ||
        !isfinite(v->rhythmEffectSeconds) || v->rhythmEffectSeconds < 0 ||
        !isfinite(v->durationSeconds) || !isfinite(v->speedA) || !isfinite(v->speedB) ||
        !isfinite(v->startASeconds) || !isfinite(v->startBSeconds) ||
        !isfinite(v->outDurationSeconds) || !isfinite(v->positionSeconds) ||
        (v->hasBpmA && (!isfinite(v->bpmA) || v->bpmA <= 0)) ||
        (v->hasBpmB && (!isfinite(v->bpmB) || v->bpmB <= 0))) return reject(SGAutoDJStyleInvalid);
    if (v->hasSilenceEvidence && (!isfinite(v->leadingSilenceSeconds) || !isfinite(v->trailingSilenceSeconds) ||
        v->leadingSilenceSeconds < 0 || v->trailingSilenceSeconds < 0 ||
        v->trailingSilenceSeconds > v->outDurationSeconds)) return reject(SGAutoDJStyleInvalid);
    bool cut = v->presetType == 2 || v->presetType == 4;
    if (v->durationSeconds == 0 && v->effects) return reject(SGAutoDJStyleIntrusiveRhythm);
    if (v->durationSeconds < 0 || v->durationSeconds > 32 || (!cut && v->durationSeconds == 0) ||
        v->positionSeconds < 0 || v->outDurationSeconds <= 0 || v->startBSeconds < 0 ||
        v->startASeconds < v->positionSeconds + 2 ||
        v->startASeconds > v->outDurationSeconds ||
        v->durationSeconds > v->outDurationSeconds - v->startASeconds + .25)
        return reject(SGAutoDJStyleUnsafeGeometry);
    if (v->speedA < .8 || v->speedA > 1.25 || v->speedB < .8 || v->speedB > 1.25 ||
        (!v->beatmatched && (fabs(v->speedA - 1) > .000001 || fabs(v->speedB - 1) > .000001)))
        return reject(SGAutoDJStyleTempoManipulation);
    bool shortFilter = family == SGAutoDJStyleBeatBlend && v->bars == 2 &&
        v->presetType == 3 && v->durationSeconds >= 3 && v->durationSeconds <= 6 &&
        v->hasBpmA && v->hasBpmB &&
        v->speedA >= .90 && v->speedA <= 1.10 && v->speedB >= .90 && v->speedB <= 1.10 &&
        // For a short phrase, cumulative slip is the relevant limit. A
        // fixed 0.5% rate tolerance can reject a much tighter two-bar option.
        fabs(v->bpmA * v->speedA - v->bpmB * v->speedB) *
            (v->durationSeconds / v->speedA) / 60. <= .25 &&
        v->effects == (SGAutoDJEffectEQ | SGAutoDJEffectFilter) &&
        v->outgoingOnlyEffects == SGAutoDJEffectFilter;
    if (v->beatmatched && !shortFilter && (v->bars < 4 || v->bars % 4 || v->bars > 32 || v->presetType < 3))
        return reject(SGAutoDJStyleWrongShape);
    if (!v->beatmatched && v->presetType >= 3) return reject(SGAutoDJStyleWrongShape);
    bool known = v->hasBpmA && v->hasBpmB;
    uint32_t reasons = known ? 0 : SGAutoDJStyleUnknownTempo;
    if (known && v->beatmatched) {
        SGAutoDJTempoMatch match;
        if (!SGAutoDJCompareTempos((SGAutoDJTempo){v->bpmA * v->speedA, SGAutoDJBeatsPerMinute},
            (SGAutoDJTempo){v->bpmB * v->speedB, SGAutoDJBeatsPerMinute}, log(1.04), &match) ||
            match.relationship == SGAutoDJTempoIncompatible) return reject(SGAutoDJStyleTempoMismatch);
    }
    const uint32_t rhythm = SGAutoDJEffectLoop | SGAutoDJEffectStutter;
    const uint32_t complex = rhythm | SGAutoDJEffectReverb | SGAutoDJEffectEcho | SGAutoDJEffectUnderwater;
    uint32_t complexPresent = v->effects & complex;
    // Stutter is a specialized loop capability; the native adapter reports both bits.
    if (complexPresent & SGAutoDJEffectStutter) complexPresent &= ~SGAutoDJEffectLoop;
    if (complexPresent && (complexPresent & (complexPresent - 1))) return reject(SGAutoDJStyleComplexStack);
    if ((v->effects & rhythm) && v->rhythmEffectSeconds == 0) reasons |= SGAutoDJStyleUnknownRhythmWindow;
    if ((v->effects & rhythm) && (v->durationSeconds > 8 || v->bars > 8 || !v->beatmatched ||
        v->rhythmEffectSeconds > v->durationSeconds/v->speedA ||
        ((v->effects & SGAutoDJEffectLoop) && v->rhythmEffectSeconds > 8) ||
        ((v->effects & SGAutoDJEffectStutter) && v->rhythmEffectSeconds > 2)))
        return reject(SGAutoDJStyleIntrusiveRhythm);
    double correction = fmax(fabs(log(v->speedA)), fabs(log(v->speedB)));
    double score = 0;
    uint32_t allowed = SGAutoDJEffectEQ | SGAutoDJEffectFilter;
    switch (family) {
        case SGAutoDJStyleDance:
            if (!v->beatmatched || cut || (v->bars != 8 && v->bars != 16) || v->durationSeconds < 6 ||
                v->durationSeconds > 32 || correction > log(1.08)) return reject(reasons | SGAutoDJStyleWrongShape);
            score = 96 - fabs(v->durationSeconds - 12) * .65 - correction * 100;
            break;
        case SGAutoDJStyleHipHop:
            if (!v->beatmatched || (v->bars != 4 && v->bars != 8) || v->durationSeconds > 8 || correction > log(1.10))
                return reject(reasons | SGAutoDJStyleWrongShape);
            score = (cut ? 96 : 84) - fabs(v->durationSeconds - (cut ? 1 : 4)) * 1.5 - correction * 90;
            if (known) {
                if (v->durationSeconds > 0 && v->durationSeconds <= 8 && v->rhythmEffectSeconds > 0) {
                    if (v->rhythmEffectSeconds <= 8) allowed |= SGAutoDJEffectLoop;
                    if (v->rhythmEffectSeconds <= 2) allowed |= SGAutoDJEffectStutter;
                }
            }
            break;
        case SGAutoDJStylePop:
            if (!v->beatmatched || cut || (v->bars != 4 && v->bars != 8) || v->durationSeconds < 3 ||
                v->durationSeconds > 10 || correction > log(1.06)) return reject(reasons | SGAutoDJStyleWrongShape);
            score = 94 - fabs(v->durationSeconds - 6) * 2 - correction * 110;
            break;
        case SGAutoDJStyleBeatBlend:
            if (!v->beatmatched || cut || v->durationSeconds <= 0 || v->durationSeconds > 24)
                return reject(reasons | SGAutoDJStyleWrongShape);
            score = 80 - fabs(v->durationSeconds - 8) * .65 - correction * 80;
            break;
        case SGAutoDJStyleCrossfade:
            if (v->beatmatched || cut || v->durationSeconds > 12) return reject(reasons | SGAutoDJStyleWrongShape);
            score = 78 - fabs(v->durationSeconds - 5) * 2;
            break;
        case SGAutoDJStyleCleanCut:
            if (!cut || v->durationSeconds > 2) return reject(reasons | SGAutoDJStyleWrongShape);
            score = 83 - v->durationSeconds * 2 - correction * 80;
            allowed = 0;
            break;
        case SGAutoDJStyleSilenceRemoval:
            if (!v->hasSilenceEvidence) return reject(reasons | SGAutoDJStyleMissingSilenceEvidence);
            if (!cut || v->beatmatched || v->durationSeconds != 0 ||
                v->outDurationSeconds - v->startASeconds > v->trailingSilenceSeconds + .001 ||
                v->startBSeconds > v->leadingSilenceSeconds + .001 ||
                (v->startBSeconds == 0 && v->outDurationSeconds == v->startASeconds))
                return reject(reasons | SGAutoDJStyleWrongShape);
            score = 96; allowed = 0;
            break;
    }
    // These permissions use only native-built automation side and geometry. They make no
    // claim that vocals are absent or the music has low energy. Never synthesize a tail.
    if (((family == SGAutoDJStylePop && !cut && v->durationSeconds <= 10) ||
         (cut && v->durationSeconds <= 2)) && (v->outgoingOnlyEffects & SGAutoDJEffectReverb))
        allowed |= SGAutoDJEffectReverb;
    if (family == SGAutoDJStyleHipHop && known && v->durationSeconds <= 8 &&
        (v->outgoingOnlyEffects & SGAutoDJEffectEcho)) allowed |= SGAutoDJEffectEcho;
    if (v->durationSeconds <= 8 && correction <= log(1.08) &&
        (v->outgoingOnlyEffects & SGAutoDJEffectUnderwater)) allowed |= SGAutoDJEffectUnderwater;
    if (!known && v->beatmatched) score = fmin(score, family == SGAutoDJStyleBeatBlend ? 66 : 60);
    allowed &= v->effects;
    if (v->effects & ~allowed) reasons |= SGAutoDJStyleEffectsRestricted;
    for (uint32_t bits = v->effects; bits; bits &= bits - 1) score -= 1.5;
    return (SGAutoDJStyleResult){true, bounded(score), allowed, reasons, family};
}
SGAutoDJStyleResult SGAutoDJStyleEvaluate(const SGAutoDJStyleInput *input, SGAutoDJStyleFamily family) {
    SGAutoDJStyleResult result = evaluate(input, family);
    result.family = family;
    return result;
}
SGAutoDJStyleResult SGAutoDJStyleBest(const SGAutoDJStyleInput *input) {
    SGAutoDJStyleResult best = reject(SGAutoDJStyleWrongShape);
    for (int family = SGAutoDJStyleDance; family <= SGAutoDJStyleSilenceRemoval; ++family) {
        SGAutoDJStyleResult result = SGAutoDJStyleEvaluate(input, (SGAutoDJStyleFamily)family);
        if (!result.eligible || (input->effects & ~result.effectsAllowed)) {
            if (!best.eligible) best.reasons |= result.reasons;
            continue;
        }
        if (!best.eligible || result.qualityScore > best.qualityScore) best = result;
    }
    return best;
}
const char *SGAutoDJStyleFamilyName(SGAutoDJStyleFamily family) {
    switch (family) {
        case SGAutoDJStyleDance: return "dance";
        case SGAutoDJStyleHipHop: return "hip-hop";
        case SGAutoDJStylePop: return "pop";
        case SGAutoDJStyleBeatBlend: return "beat-blend";
        case SGAutoDJStyleCrossfade: return "crossfade";
        case SGAutoDJStyleCleanCut: return "clean-cut";
        case SGAutoDJStyleSilenceRemoval: return "silence-removal";
    }
    return "unknown";
}
const char *SGAutoDJTechniqueName(SGAutoDJTechnique technique) {
    switch(technique){
        case SGAutoDJTechniqueTempo:return "slow-down-speed-up";
        case SGAutoDJTechniqueReverb:return "reverb";
        case SGAutoDJTechniqueEcho:return "echo-delay";
        case SGAutoDJTechniqueFilter:return "filter";
        case SGAutoDJTechniqueUnderwater:return "underwater-low-pass";
        case SGAutoDJTechniqueLoop:return "loop";
        case SGAutoDJTechniqueStutter:return "stutter";
        case SGAutoDJTechniqueFallback:return "conservative-fallback";
    }
    return "conservative-fallback";
}
const char *SGAutoDJStyleReasonName(SGAutoDJStyleReason reason) {
    switch (reason) {
        case SGAutoDJStyleInvalid: return "invalid-input";
        case SGAutoDJStyleUnsafeGeometry: return "unsafe-source-geometry";
        case SGAutoDJStyleTempoManipulation: return "unsafe-tempo-manipulation";
        case SGAutoDJStyleTempoMismatch: return "effective-tempo-mismatch";
        case SGAutoDJStyleUnknownTempo: return "unknown-tempo";
        case SGAutoDJStyleWrongShape: return "different-transition-shape";
        case SGAutoDJStyleIntrusiveRhythm: return "intrusive-loop-or-stutter";
        case SGAutoDJStyleEffectsRestricted: return "unsupported-effect-for-evidence";
        case SGAutoDJStyleMissingSilenceEvidence: return "missing-silence-evidence";
        case SGAutoDJStyleUnknownRhythmWindow: return "unknown-rhythm-active-window";
        case SGAutoDJStyleComplexStack: return "stacked-complex-effects";
    }
    return "unknown";
}
