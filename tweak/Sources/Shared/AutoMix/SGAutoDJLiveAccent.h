#pragma once
#import <AudioToolbox/AudioToolbox.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif
#include "SGAutoDJAccentKinds.h"
typedef struct {
    SGDJAccent kind;
    double wait, period;
    unsigned cycles;
} SGDJAccentPlan;

// A short, non-reconstructable onset envelope. No audio is retained.
typedef struct { double period, next, confidence; unsigned jumps, silentBuffers, bins; } SGDJBeatEstimate;
void SGDJResetBeatWindow(void);
void SGDJBalanceBegin(double elapsed,double span);
void SGDJBalanceEnd(void);
// Observe dry input after the source witness. During an admitted handoff this
// also applies stereo-linked support before any deliberate rhythmic cuts.
SGDJBeatEstimate SGDJReadBeat(uint64_t epoch,uint64_t control);
void SGDJObserveBeat(uint64_t epoch,uint64_t control,double rate,double time,
    unsigned frames,unsigned flags,unsigned channels,unsigned bytes,AudioUnitRenderActionFlags action,AudioBufferList *data);

// elapsed and span are on the rendered clock, relative to the admitted cue.
SGDJAccentPlan SGDJAccentSchedule(SGDJAccent kind, double beat, double elapsed, double span);
void SGDJAccentStart(AudioUnit output, uint64_t epoch, uint64_t control, SGDJAccentPlan plan);
void SGDJAccentStartIntensity(AudioUnit output, uint64_t epoch, uint64_t control, SGDJAccentPlan plan, float intensity);
// Preserve part of the dry center band during an edit over a known lyric.
void SGDJAccentStartProtected(AudioUnit output, uint64_t epoch, uint64_t control, SGDJAccentPlan plan,
                             float intensity, float centerProtection);
// Optional one-shot adjustment of a rhythmic fill within the permitted cue.
// Zero retains the exact original timing (including measured lyric gaps).
void SGDJAccentStartOnPulse(AudioUnit output, uint64_t epoch, uint64_t control, SGDJAccentPlan plan,
                           float intensity, float centerProtection, double tolerance);
// For a verified full roll only. tailSeconds is the available overlap AFTER
// the scheduled roll, in output seconds. Zero leaves the normal release.
void SGDJAccentStartOnPulseWithRollBass(AudioUnit output, uint64_t epoch, uint64_t control, SGDJAccentPlan plan,
                                       float intensity, float centerProtection, double tolerance, double tailSeconds);
// A scheduled roll may precede the first measured overlap. Confirm only
// this exact request. The render thread samples the token once at capture.
bool SGDJAccentConfirmRollBass(uint64_t expectedID, AudioUnit output, uint64_t epoch, uint64_t control,
                              double tailSeconds);
// Offline processing uses a separate instance. Call only on a worker thread.
bool SGDJAccentPreview(float *stereo, unsigned frames, double rate, SGDJAccentPlan plan, float intensity);
// Stage an aligned, local two-source mix on a worker. Publication and cancellation
// use generation tokens. The audio thread only reads fixed storage.
uint64_t SGDJStemStage(const float *stereo,unsigned frames);
bool SGDJStemStart(uint64_t token,AudioUnit output,uint64_t epoch,uint64_t control,double elapsed);
int SGDJStemAlign(uint64_t token,const float *reference,unsigned frames);
void SGDJAccentStop(void);
bool SGDJAccentArmed(void);
// Save the nonzero request ID at scheduling time. During an output rebind
// only that pending, still-dry bus effect can be withdrawn for replanning.
uint64_t SGDJAccentRequestID(void);
bool SGDJAccentCancelIfStillDry(uint64_t expectedID);
unsigned SGDJAccentWetFrames(void);
unsigned SGDJAccentChangedFrames(void);
// Separate from the four wet beats. Excludes the initial bass-level probe.
unsigned SGDJAccentRollBassFrames(void);
void SGDJAccentRender(AudioUnit output, uint64_t epoch, uint64_t control, double rate,
    double sampleTime, unsigned frames, unsigned flags, unsigned channels, unsigned bytes,
    AudioUnitRenderActionFlags actionFlags, AudioBufferList *data);
#ifdef __cplusplus
}
#endif
