#pragma once
#import <AudioToolbox/AudioToolbox.h>
#import "SGAutoDJTempoBridge.h"

#ifdef __cplusplus
extern "C" {
#endif
void SGAutoDJTempoOutputStart(AudioUnit output, uint64_t sourceEpoch, uint64_t controlRevision, SGAutoDJTempoCurve curve);
void SGAutoDJTempoOutputStop(void);
void SGAutoDJTempoOutputRelease(void);
bool SGAutoDJTempoOutputArmed(void);
void SGAutoDJTempoOutputRender(AudioUnit output, uint64_t sourceEpoch, uint64_t controlRevision,
        double rate, double sampleTime, unsigned frames, unsigned formatFlags, unsigned channels,
        unsigned bytes, AudioUnitRenderActionFlags actionFlags, AudioBufferList *buffers);
#ifdef __cplusplus
}
#endif
