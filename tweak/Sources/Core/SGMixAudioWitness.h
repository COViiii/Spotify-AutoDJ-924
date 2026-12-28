#pragma once
#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>

#ifdef __cplusplus
extern "C" {
#endif
static inline BOOL SGMixAudioWitnessSupportsRate(double rate) { return rate == 44100. || rate == 48000.; }
void SGMixAudioWitnessStart(void);
BOOL SGMixAudioWitnessIsArmed(void);
void SGMixAudioWitnessStop(void);
// +1 incoming louder, -1 outgoing louder, 0 no recent stable estimate.
int SGMixAudioWitnessDominance(uint64_t audioEpoch);
BOOL SGMixAudioWitnessIncomingSolo(uint64_t audioEpoch);
uint64_t SGMixAudioWitnessConfirmedTicks(uint64_t audioEpoch);
#if SG_DRIVER
void SGMixAudioWitnessResetTrace(void);
NSDictionary *SGMixAudioWitnessStatus(void);
#endif
void SGMixAudioWitnessSource(uintptr_t source, const float *pcm, size_t frames, uint64_t ticks);
void SGMixAudioWitnessOutput(uint64_t epoch, double rate, uint64_t ticks, UInt32 frames,
    UInt32 formatFlags, UInt32 channels, UInt32 stride, OSStatus status, AudioUnitRenderActionFlags renderFlags,
    const AudioBufferList *data);
#ifdef __cplusplus
}
#endif

