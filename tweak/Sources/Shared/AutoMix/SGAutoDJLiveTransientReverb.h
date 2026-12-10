#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>

// Driver-only, single-capture whole-mix audition. It does not isolate decks,
// write a native recipe, or claim that a native effect rendered.
FOUNDATION_EXPORT NSDictionary *SGAutoDJLiveTransientReverbArm(NSDictionary *binding, NSString **error);
FOUNDATION_EXPORT void SGAutoDJLiveTransientReverbSetFinalWindow(BOOL allowed);
FOUNDATION_EXPORT void SGAutoDJLiveTransientReverbCancel(NSString *reason);
FOUNDATION_EXPORT NSDictionary *SGAutoDJLiveTransientReverbStatus(void);
FOUNDATION_EXPORT uint64_t SGAutoDJLiveTransientReverbCurrentRouteToken(void);
FOUNDATION_EXPORT void SGAutoDJLiveTransientReverbRender(AudioUnit output, uint64_t epoch, double sampleTime,
    double sampleRate, uint64_t hostTicks, BOOL upstreamVitrineDSPActive, UInt32 frames,
    UInt32 formatFlags, UInt32 channels, UInt32 bytesPerSample,
    AudioUnitRenderActionFlags *flags, AudioBufferList *data);
