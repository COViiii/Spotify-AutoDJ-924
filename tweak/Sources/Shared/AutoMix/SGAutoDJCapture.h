#if SG_DRIVER
#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>
// Diagnostic only. Never changes samples. Command is called off main; ingest is render safe.
// stop exports the fixed-window WAV and sidecar. start-roll arms a separate diagnostic-only
// post-render circular pre-roll bound to one exact occurrence and incoming URI/UID; a validated
// natural promotion triggers bounded post-roll and exports transition-post-render-roll.wav/.json.
// The rolling action never overwrites fixed-capture artifacts.
// Verify sidecar captureID against the command result and wavSHA256 against the WAV. Spans map captured WAV frame
// offsets to output-local source counters and native observation host ticks, NOT track/audible time.
// Invalid input has a zero-frame event; native silence is synthetic zero PCM, not observed silence.
// If the bounded span ledger fills, capture stops before any further unmapped PCM is copied.
NSDictionary *SGAutoDJCaptureCommand(NSDictionary *params, NSString **error);
// Called by the capture's low-rate main-queue sampler, never from the render callback.
// The provider brackets one exact player-position getter with device mach ticks and returns
// the then-current occurrence, output epoch and route. Samples are raw evidence only.
NSDictionary *SGAutoDJPlaybackClockSample(void);
#if SG_CAPTURE_TESTING
void SGAutoDJCaptureTestAppendPlaybackClockSample(NSDictionary *sample);
#endif
// Driver-only correlation marker. Records only a queue-confirmed natural A→B promotion while capture is active.
// Output epoch changes are joined offline against a full window on both sides; no callback marks track onset.
// This never enables or authorizes an audio effect.
NSDictionary *SGAutoDJCaptureRecordNaturalPromotionWitness(NSDictionary *promotion,
    NSDictionary *freshQueue, double observedAt);
void SGAutoDJCaptureIngest(uint64_t epoch, double sourceFrame, double rate, uint64_t host,
    UInt32 frames, UInt32 flags, UInt32 channels, UInt32 stride, OSStatus status,
    AudioUnitRenderActionFlags renderFlags, const AudioBufferList *data);
// Optional second tap after Vitrine's source-wet callback. This remains before Sing,
// render-notify gain, Spotify downstream effects, and hardware output processing.
void SGAutoDJCaptureIngestPostVitrine(uint64_t epoch, double sourceFrame, double rate, uint64_t host,
    UInt32 frames, UInt32 flags, UInt32 channels, UInt32 stride, OSStatus status,
    AudioUnitRenderActionFlags renderFlags, const AudioBufferList *data);
// Full hardware-format buffer from AudioEffects.x's selected-music-output post-render callback.
// sampleTime is the AudioUnit timestamp, not a Spotify track position; status is not exposed by this callback.
void SGAutoDJCaptureIngestPostRender(uint64_t epoch, double sampleTime, double rate, uint64_t host,
    UInt32 frames, UInt32 flags, UInt32 channels, UInt32 stride,
    AudioUnitRenderActionFlags renderFlags, const AudioBufferList *data);
#endif
