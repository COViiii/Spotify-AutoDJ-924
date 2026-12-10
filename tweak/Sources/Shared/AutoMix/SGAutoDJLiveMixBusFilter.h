#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>

// Driver-only, exact-pair audition of an explicitly whole-mix gesture.
FOUNDATION_EXPORT NSDictionary *SGAutoDJLiveMixBusFilterClock(void);
FOUNDATION_EXPORT NSDictionary *SGAutoDJLiveMixBusFilterArm(NSDictionary *binding, NSString **error);
FOUNDATION_EXPORT void SGAutoDJLiveMixBusFilterCancel(NSString *reason);
FOUNDATION_EXPORT NSDictionary *SGAutoDJLiveMixBusFilterStatus(void);
FOUNDATION_EXPORT void SGAutoDJLiveMixBusFilterRender(AudioUnit output, uint64_t epoch, double sampleTime, double sampleRate,
    uint64_t hostTicks, BOOL upstreamVitrineDSPActive, UInt32 frames, UInt32 formatFlags, UInt32 channels, UInt32 bytesPerSample,
    AudioUnitRenderActionFlags *flags, AudioBufferList *data);
