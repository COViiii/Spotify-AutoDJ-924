#if SG_DRIVER
#import "SGAutoDJCapture.h"
#include "SGAutoDJCaptureTimeline.h"
#include <CommonCrypto/CommonDigest.h>
#include <stdatomic.h>
#include <math.h>
#include <unistd.h>
#include <string.h>
#include <mach/mach_time.h>
#import <os/lock.h>

// Storage fits 30 seconds at 96 kHz or 60 seconds at 48 kHz, stereo Float32. No allocation, file I/O,
// Objective-C, waiting or spinning on the render thread. Concurrent renderers try once.
enum { CaptureFrames = 30 * 96000, CaptureSpans = 32768 };
enum { CapturePlaybackClockSamples = 128 };
static float samples[CaptureFrames * 2];
// One POD entry per admitted callback, including a zero-frame terminal invalid event.
// Stop before copying further PCM if this fills; never silently lose its timeline.
static SGAutoDJCaptureSpan spans[CaptureSpans];
static SGAutoDJCaptureTimeline timeline;
static atomic_bool active;
enum { CaptureStagePreVitrine = 0, CaptureStagePostVitrine = 1, CaptureStagePostRender = 2 };
static atomic_int captureStage;
static atomic_flag busy = ATOMIC_FLAG_INIT;
static atomic_uint_fast64_t dropped;
static uint64_t used, limit, epochChanges, discontinuities, invalid, clipped, silenceFlags;
static uint64_t lastEpoch, lastHost;
static double requestedFixedRate;
static double sampleRate, expectedFrame, peak, secondsPerTick, maxHostInterval;
static mach_timebase_info_data_t captureTimebase;
static bool timebaseValid;
static NSString *savedPath, *savedSidecarPath, *captureID;
static uint64_t captureGeneration;
static atomic_uint_fast64_t playbackClockGeneration;
static NSMutableArray<NSDictionary *> *promotionMarkers;
static uint64_t nextPromotionSequence;
static NSMutableArray<NSDictionary *> *playbackClockSamples;
static uint64_t playbackClockSampleDrops, playbackClockSampleEvictions;
static BOOL retainLatestClockSamples;
static os_unfair_lock playbackClockSamplesLock = OS_UNFAIR_LOCK_INIT;
static NSTimer *playbackClockTimer;
// A distinct post-render rolling mode. It reuses the bounded PCM allocation, but its file
// names, trigger, sample window and sidecar fields are separate from the legacy fixed capture.
static bool rollingCapture;
static bool rollingTriggered;
static bool rollingExpired;
static bool rollingMismatch;
static bool rollingExported;
static bool rollingPostTimedOut;
static uint64_t rollingCapacityFrames, rollingPreFrames, rollingPostFrames, rollingBoundaryFrame;
static uint64_t rollingExportStartFrame, rollingExportEndFrame;
static uint64_t rollingArmHostTicks, rollingTriggerHostTicks;
static double rollingTimeoutSeconds, rollingPreSeconds, rollingPostSeconds;
static NSDictionary *rollingOccurrence, *rollingIncoming;
static NSString *rollingMismatchReason;
#if SG_CAPTURE_TESTING
static void (*promotionSnapshotInterleaveHook)(void);
void SGAutoDJCaptureTestSetPromotionSnapshotInterleaveHook(void (*hook)(void)) {
    promotionSnapshotInterleaveHook = hook;
}
#endif

static void stopPlaybackClockTimerForGeneration(uint64_t generation) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ stopPlaybackClockTimerForGeneration(generation); });
        return;
    }
    if (atomic_load_explicit(&playbackClockGeneration, memory_order_acquire) == generation &&
        !atomic_load_explicit(&active, memory_order_acquire)) {
        [playbackClockTimer invalidate];
        playbackClockTimer = nil;
    }
}

static void storePlaybackClockSample(uint64_t generation, NSDictionary *sample) {
    if (![sample isKindOfClass:NSDictionary.class] || !atomic_load_explicit(&active, memory_order_acquire) ||
        atomic_load_explicit(&playbackClockGeneration, memory_order_acquire) != generation) return;
    os_unfair_lock_lock(&playbackClockSamplesLock);
    if (atomic_load_explicit(&active, memory_order_acquire) &&
        atomic_load_explicit(&playbackClockGeneration, memory_order_acquire) == generation) {
        if (retainLatestClockSamples && playbackClockSamples.count == CapturePlaybackClockSamples) {
            [playbackClockSamples removeObjectAtIndex:0];
            ++playbackClockSampleEvictions;
        }
        if (playbackClockSamples.count < CapturePlaybackClockSamples) {
            NSMutableDictionary *entry = [sample mutableCopy];
            NSDictionary *previous = playbackClockSamples.lastObject;
            NSString *continuityReason = @"first-sample-no-predecessor";
            double residual = NAN, elapsed = NAN;
            BOOL continuous = NO;
            if (previous) {
                NSArray *identityKeys=@[@"uri",@"uid",@"sessionID",@"playbackID",@"contextURI"];
                NSArray *routeKeys=@[@"routeInputs",@"routeOutputs"];
                BOOL identitySame=YES, routeSame=YES;
                for(NSString *key in identityKeys) if(![previous[key] isEqual:sample[key]]) identitySame=NO;
                for(NSString *key in routeKeys) if(![previous[key] isEqual:sample[key]]) routeSame=NO;
                double pBefore=[previous[@"monotonicBeforeTicks"] doubleValue];
                double pAfter=[previous[@"monotonicAfterTicks"] doubleValue];
                double cBefore=[sample[@"monotonicBeforeTicks"] doubleValue];
                double cAfter=[sample[@"monotonicAfterTicks"] doubleValue];
                double previousMid=(pBefore+pAfter)*.5, currentMid=(cBefore+cAfter)*.5;
                elapsed=(currentMid-previousMid)*secondsPerTick;
                double previousSpeed=[previous[@"playbackSpeed"] doubleValue];
                double currentSpeed=[sample[@"playbackSpeed"] doubleValue];
                double expected=elapsed*(previousSpeed+currentSpeed)*.5;
                residual=[sample[@"positionSeconds"] doubleValue]-[previous[@"positionSeconds"] doubleValue]-expected;
                BOOL epochsSame=[previous[@"sourceEpochAfter"] isEqual:sample[@"sourceEpochBefore"]] &&
                    [sample[@"sourceEpochBefore"] isEqual:sample[@"sourceEpochAfter"]];
                BOOL revisionsSame=[previous[@"controlRevisionAfter"] isEqual:sample[@"controlRevisionBefore"]] &&
                    [sample[@"controlRevisionBefore"] isEqual:sample[@"controlRevisionAfter"]];
                BOOL playingStable=[previous[@"playing"] boolValue] && [sample[@"playing"] boolValue] &&
                    ![previous[@"paused"] boolValue] && ![sample[@"paused"] boolValue] &&
                    ![previous[@"loading"] boolValue] && ![sample[@"loading"] boolValue];
                BOOL speedStable=isfinite(previousSpeed)&&isfinite(currentSpeed)&&fabs(previousSpeed-currentSpeed)<=.001;
                if(![previous[@"valid"] boolValue] || ![sample[@"valid"] boolValue]) continuityReason=@"invalid-sample";
                else if(!identitySame) continuityReason=@"occurrence-changed";
                else if(!epochsSame) continuityReason=@"source-epoch-changed";
                else if(!revisionsSame) continuityReason=@"control-revision-changed";
                else if(!routeSame) continuityReason=@"route-changed";
                else if(!playingStable) continuityReason=@"play-state-not-continuously-playing";
                else if(!speedStable) continuityReason=@"playback-speed-changed";
                else if(!isfinite(elapsed)||elapsed<=0||!isfinite(residual)||fabs(residual)>.25)
                    continuityReason=@"position-discontinuity-or-clock-drift";
                else { continuous=YES; continuityReason=@"continuous-from-previous-sample"; }
            }
            entry[@"captureGeneration"] = @(generation);
            entry[@"sequence"] = @(playbackClockSampleEvictions + playbackClockSamples.count);
            entry[@"continuousFromPrevious"] = @(continuous);
            entry[@"continuityReason"] = continuityReason;
            entry[@"continuityElapsedSeconds"] = isfinite(elapsed)?@(elapsed):(id)NSNull.null;
            entry[@"continuityResidualSeconds"] = isfinite(residual)?@(residual):(id)NSNull.null;
            entry[@"continuityPositionResidualLimitSeconds"] = @0.25;
            [playbackClockSamples addObject:[entry copy]];
        } else {
            ++playbackClockSampleDrops;
        }
    }
    os_unfair_lock_unlock(&playbackClockSamplesLock);
}

static void appendPlaybackClockSample(uint64_t generation) {
    if (!NSThread.isMainThread ||
        atomic_load_explicit(&playbackClockGeneration, memory_order_acquire) != generation) return;
    if (!atomic_load_explicit(&active, memory_order_acquire)) {
        if (rollingCapture && !rollingExported)
            (void)SGAutoDJCaptureCommand(@{ @"action":@"stop-roll" }, NULL);
        [playbackClockTimer invalidate];
        playbackClockTimer = nil;
        return;
    }
    uint64_t nowTicks=mach_absolute_time();
    if (rollingCapture && timebaseValid && nowTicks >= rollingArmHostTicks &&
        ((!rollingTriggered && rollingTimeoutSeconds > 0 && (nowTicks - rollingArmHostTicks) * secondsPerTick >= rollingTimeoutSeconds) ||
         (rollingTriggered && rollingTriggerHostTicks &&
            (nowTicks - rollingTriggerHostTicks) * secondsPerTick >= rollingPostSeconds + 5.0))) {
        if(rollingTriggered)rollingPostTimedOut=true;else rollingExpired=true;
        atomic_store_explicit(&active, false, memory_order_release);
        (void)SGAutoDJCaptureCommand(@{ @"action":@"stop-roll" }, NULL);
        [playbackClockTimer invalidate];
        playbackClockTimer = nil;
        return;
    }
    NSDictionary *sample = SGAutoDJPlaybackClockSample();
    if (![sample isKindOfClass:NSDictionary.class]) return;
    storePlaybackClockSample(generation, sample);
}

static void startPlaybackClockTimer(uint64_t generation) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (atomic_load_explicit(&playbackClockGeneration, memory_order_acquire) != generation) return;
        if(!atomic_load_explicit(&active,memory_order_acquire)){
            if(rollingCapture&&!rollingExported&&(rollingTriggered||rollingExpired||rollingMismatch))
                (void)SGAutoDJCaptureCommand(@{@"action":@"stop-roll"},NULL);
            return;
        }
        [playbackClockTimer invalidate];
        appendPlaybackClockSample(generation);
        // repeats: there is no playback clock callback during a recording; ends when recording stops
        playbackClockTimer = [NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(__unused NSTimer *timer) {
            appendPlaybackClockSample(generation);
        }];
        playbackClockTimer.tolerance = .05;
        [NSRunLoop.mainRunLoop addTimer:playbackClockTimer forMode:NSRunLoopCommonModes];
    });
}

#if SG_CAPTURE_TESTING
void SGAutoDJCaptureTestAppendPlaybackClockSample(NSDictionary *sample) {
    storePlaybackClockSample(atomic_load_explicit(&playbackClockGeneration, memory_order_acquire), sample);
}
#endif

static void captureIngest(int expectedStage, uint64_t epoch, double frame, double rate, uint64_t host,
    UInt32 frames, UInt32 flags, UInt32 channels, UInt32 stride, OSStatus status,
    AudioUnitRenderActionFlags renderFlags, const AudioBufferList *data) {
    if (!atomic_load_explicit(&active, memory_order_acquire) ||
        atomic_load_explicit(&captureStage, memory_order_relaxed) != expectedStage) return;
    if (atomic_flag_test_and_set_explicit(&busy, memory_order_acquire)) {
        atomic_fetch_add_explicit(&dropped, 1, memory_order_relaxed); return;
    }
    if (!atomic_load_explicit(&active, memory_order_relaxed) ||
        atomic_load_explicit(&captureStage, memory_order_relaxed) != expectedStage) goto done;
    SGAutoDJCaptureSpan observation = {.epoch=epoch, .outputSourceFrame=frame, .sampleRate=rate,
        .hostTicks=host, .callbackFrames=frames, .formatFlags=flags, .channels=channels,
        .bytesPerFrame=stride, .nativeStatus=status, .nativeFlags=renderFlags,
        .droppedCallbacksTotal=atomic_load_explicit(&dropped, memory_order_relaxed)};
    if (status != noErr) observation.flags |= SGAutoDJCaptureNativeError;
    if (renderFlags & kAudioUnitRenderAction_OutputIsSilence) observation.flags |= SGAutoDJCaptureNativeSilence;
    BOOL planar = (flags & kAudioFormatFlagIsNonInterleaved) != 0;
    if (status != noErr || !epoch || !frames || frames > 16384 || !isfinite(frame) || frame < 0 ||
        !isfinite(rate) || rate < 8000 || rate > 96000 || (sampleRate && rate != sampleRate) ||
        (requestedFixedRate && rate != requestedFixedRate) ||
        channels < 1 || channels > 2 || !(flags & kAudioFormatFlagIsFloat) ||
        !(flags & kAudioFormatFlagIsPacked) ||
        (flags & (kAudioFormatFlagIsBigEndian | kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsAlignedHigh)) ||
        stride != sizeof(float) * (planar ? 1 : channels) || !data ||
        data->mNumberBuffers != (planar ? channels : 1)) {
        observation.flags |= SGAutoDJCaptureInvalidInput;
        SGAutoDJCaptureTimelineAppend(&timeline, observation);
        ++invalid; atomic_store_explicit(&active, false, memory_order_release); goto done;
    }
    for (UInt32 b = 0; b < data->mNumberBuffers; ++b) {
        if (!data->mBuffers[b].mData || data->mBuffers[b].mNumberChannels != (planar ? 1 : channels) ||
            data->mBuffers[b].mDataByteSize < (size_t)frames * stride ||
            (uintptr_t)data->mBuffers[b].mData % _Alignof(float)) {
            observation.flags |= SGAutoDJCaptureInvalidInput;
            SGAutoDJCaptureTimelineAppend(&timeline, observation);
            ++invalid; atomic_store_explicit(&active, false, memory_order_release); goto done;
        }
    }
    if (rollingCapture && !rollingCapacityFrames && rate >= 8000 && rate <= 96000) {
        rollingPreFrames = (uint64_t)(rate * rollingPreSeconds);
        rollingPostFrames = (uint64_t)(rate * rollingPostSeconds);
        rollingCapacityFrames = rollingPreFrames + rollingPostFrames;
    }
    uint64_t end = MIN((uint64_t)CaptureFrames, (uint64_t)(rate * limit));
    if (rollingCapture) {
        uint64_t targetEnd = rollingTriggered ? rollingBoundaryFrame + rollingPostFrames : UINT64_MAX;
        observation.capturedFrames = rollingTriggered ?
            (uint32_t)MIN((uint64_t)frames, targetEnd > timeline.wavFrames ? targetEnd - timeline.wavFrames : 0) : frames;
    } else {
        observation.capturedFrames = SGAutoDJCaptureFramesToTake(end, used, frames);
    }
    SGAutoDJCaptureSpan *span = SGAutoDJCaptureTimelineAppend(&timeline, observation);
    if (!span) { atomic_store_explicit(&active, false, memory_order_release); goto done; }
    if (lastEpoch && epoch != lastEpoch) ++epochChanges;
    if (lastEpoch && (host < lastHost || (epoch == lastEpoch && fabs(frame - expectedFrame) > .5))) ++discontinuities;
    if (lastHost && host >= lastHost) maxHostInterval = fmax(maxHostInterval, (host - lastHost) * secondsPerTick);
    lastEpoch = epoch; lastHost = host; expectedFrame = frame + frames; sampleRate = rate;
    if (renderFlags & kAudioUnitRenderAction_OutputIsSilence) ++silenceFlags;
    UInt32 take = span->capturedFrames;
    for (UInt32 i = 0; i < take; ++i) {
        for (UInt32 c = 0; c < 2; ++c) {
            UInt32 channel = MIN(c, channels - 1);
            const float *p = data->mBuffers[planar ? channel : 0].mData;
            // Native OutputIsSilence means no source PCM is available; never copy stale bytes.
            float value = (renderFlags & kAudioUnitRenderAction_OutputIsSilence) ? 0 :
                p[planar ? i : (size_t)i * channels + channel];
            if (!isfinite(value)) {
                ++invalid; ++span->sanitizedSamples;
                span->flags |= SGAutoDJCaptureSanitizedSamples;
                value = 0;
            }
            double amplitude = fabsf(value);
            if (amplitude >= 1) ++clipped;
            if (amplitude > peak) peak = amplitude;
            uint64_t frameIndex = rollingCapture ?
                (rollingCapacityFrames ? (span->wavFrameOffset + i) % rollingCapacityFrames : 0) : used;
            samples[frameIndex * 2 + c] = value;
        }
        ++used;
    }
    if (rollingCapture) {
        if (rollingTriggered && timeline.wavFrames >= rollingBoundaryFrame + rollingPostFrames)
            atomic_store_explicit(&active, false, memory_order_release);
    } else if (used >= end) atomic_store_explicit(&active, false, memory_order_release);
done:
    atomic_flag_clear_explicit(&busy, memory_order_release);
}
void SGAutoDJCaptureIngest(uint64_t epoch, double frame, double rate, uint64_t host,
    UInt32 frames, UInt32 flags, UInt32 channels, UInt32 stride, OSStatus status,
    AudioUnitRenderActionFlags renderFlags, const AudioBufferList *data) {
    captureIngest(CaptureStagePreVitrine, epoch, frame, rate, host, frames, flags, channels,
        stride, status, renderFlags, data);
}
void SGAutoDJCaptureIngestPostVitrine(uint64_t epoch, double frame, double rate, uint64_t host,
    UInt32 frames, UInt32 flags, UInt32 channels, UInt32 stride, OSStatus status,
    AudioUnitRenderActionFlags renderFlags, const AudioBufferList *data) {
    captureIngest(CaptureStagePostVitrine, epoch, frame, rate, host, frames, flags, channels,
        stride, status, renderFlags, data);
}
void SGAutoDJCaptureIngestPostRender(uint64_t epoch, double sampleTime, double rate, uint64_t host,
    UInt32 frames, UInt32 flags, UInt32 channels, UInt32 stride,
    AudioUnitRenderActionFlags renderFlags, const AudioBufferList *data) {
    captureIngest(CaptureStagePostRender, epoch, sampleTime, rate, host, frames, flags, channels,
        stride, noErr, renderFlags, data);
}

// Only the diagnostic worker waits, never the renderer. Short bounded render sections own the flag.
static BOOL lockCapture(void) {
    for (unsigned i = 0; i < 1000; ++i) {
        if (!atomic_flag_test_and_set_explicit(&busy, memory_order_acquire)) return YES;
        usleep(1000);
    }
    return NO;
}
static uint64_t rollingBoundaryForHostTicks(uint64_t hostTicks) {
    // The callback host tick marks the start of each stored span. Select the first captured
    // callback at or after the promotion observation; this is a conservative output-frame
    // boundary with at most one callback of timing granularity, not an audible onset claim.
    for(size_t i=0;i<timeline.count;i++){
        const SGAutoDJCaptureSpan *span=&timeline.spans[i];
        if(span->capturedFrames&&span->hostTicks>=hostTicks)return span->wavFrameOffset;
    }
    return timeline.wavFrames;
}
static void word(NSMutableData *d, uint32_t value, unsigned bytes) {
    uint8_t little[4];
    for (unsigned i = 0; i < bytes; ++i) little[i] = (value >> (i * 8)) & 255;
    [d appendBytes:little length:bytes];
}
// All Foundation, hashing and serialization below are on the diagnostic command worker.
static NSString *SGCaptureUnsignedDecimal(uint64_t value) { return [NSString stringWithFormat:@"%llu", (unsigned long long)value]; }
static id finiteNumber(double value) { return isfinite(value) ? @(value) : (id)NSNull.null; }
static NSDictionary *spanJSON(SGAutoDJCaptureSpan span) {
    BOOL postRender = atomic_load_explicit(&captureStage, memory_order_relaxed) == CaptureStagePostRender;
    NSMutableArray *reasons = [NSMutableArray array];
    const struct { uint32_t flag; const char *name; } names[] = {
        {SGAutoDJCaptureEpochChange,"epoch-change"}, {SGAutoDJCaptureSourceJump,"output-source-counter-jump"},
        {SGAutoDJCaptureHostReversal,"host-ticks-reversed"}, {SGAutoDJCaptureDroppedCallbacks,"callbacks-dropped"},
        {SGAutoDJCaptureInvalidInput,"invalid-input-no-pcm-captured"}, {SGAutoDJCaptureNativeError,"native-render-error"},
        {SGAutoDJCaptureNativeSilence,"native-silence-no-source-pcm"}, {SGAutoDJCaptureSanitizedSamples,"nonfinite-samples-replaced"},
        {SGAutoDJCaptureLimitTruncated,"capture-limit-truncated-callback"}, {SGAutoDJCaptureTimelineOverflow,"span-capacity-exhausted"},
        {SGAutoDJCaptureRateChange,"sample-rate-changed"}, {SGAutoDJCaptureDropCounterReset,"drop-counter-reversed"},
    };
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); ++i)
        if (span.flags & names[i].flag) [reasons addObject:[NSString stringWithUTF8String:names[i].name]];
    NSMutableDictionary *entry = [@{@"wavFrameOffset":@(span.wavFrameOffset), @"capturedFrames":@(span.capturedFrames),
        @"callbackFrames":@(span.callbackFrames), @"epoch":SGCaptureUnsignedDecimal(span.epoch),
        @"hostTicks":SGCaptureUnsignedDecimal(span.hostTicks),
        @"sampleRate":finiteNumber(span.sampleRate), @"nativeStatus":@(span.nativeStatus),
        @"nativeFlags":@(span.nativeFlags), @"formatFlags":@(span.formatFlags), @"channels":@(span.channels),
        @"bytesPerFramePerBuffer":@(span.bytesPerFrame), @"droppedCallbacksTotal":SGCaptureUnsignedDecimal(span.droppedCallbacksTotal),
        @"sanitizedSamples":@(span.sanitizedSamples), @"flags":@(span.flags), @"reasons":reasons} mutableCopy];
    entry[postRender ? @"audioUnitSampleTime" : @"outputLocalSourceFrame"] = finiteNumber(span.outputSourceFrame);
    return entry;
}
static NSString *sha256(NSData *data) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *text = [NSMutableString stringWithCapacity:sizeof(digest) * 2];
    for (size_t i = 0; i < sizeof(digest); ++i) [text appendFormat:@"%02x", digest[i]];
    return text;
}
static NSDictionary *sidecarJSON(NSData *wav) {
    int stage = atomic_load_explicit(&captureStage, memory_order_relaxed);
    BOOL postVitrine = stage == CaptureStagePostVitrine;
    BOOL postRender = stage == CaptureStagePostRender;
    NSString *stageName = postRender ? @"post-vitrine-audio-effects-render-notify" :
        postVitrine ? @"post-vitrine-source-wet" : @"native-output-before-vitrine-effects";
    NSString *tapMeaning = postRender ?
        @"AudioEffects.x post-render callback for SGPlayerMusicOutput, after its AudioEffects processing; callback order relative to independent render notifies is not recorded, and this is not a physical route capture" :
        postVitrine ?
        @"after Vitrine source-wet callback; before Sing stage, render-notify gain, Spotify downstream effects, and hardware output" :
        @"native mixer output before source replacement and Vitrine source-wet callback";
    NSString *wavName = rollingCapture ? @"transition-post-render-roll.wav" : postRender ? @"transition-post-render.wav" :
        postVitrine ? @"transition-post-vitrine.wav" : @"transition.wav";
    NSMutableArray *entries = [NSMutableArray arrayWithCapacity:timeline.count];
    for (size_t i = 0; i < timeline.count; ++i) {
        SGAutoDJCaptureSpan span=timeline.spans[i];
        if(rollingCapture){
            uint64_t start=span.wavFrameOffset,end=start+span.capturedFrames;
            if(span.capturedFrames){
                uint64_t clippedStart=MAX(start,rollingExportStartFrame);
                uint64_t clippedEnd=MIN(end,rollingExportEndFrame);
                if(clippedEnd<=clippedStart)continue;
                span.wavFrameOffset=clippedStart-rollingExportStartFrame;
                span.capturedFrames=(uint32_t)(clippedEnd-clippedStart);
            }else if(start<rollingExportStartFrame||start>rollingExportEndFrame)continue;
            NSMutableDictionary *entry=[spanJSON(span) mutableCopy];
            entry[@"captureTimelineFrameOffset"]=@(start);
            [entries addObject:[entry copy]];
        }else [entries addObject:spanJSON(span)];
    }
    uint64_t droppedNow = atomic_load_explicit(&dropped, memory_order_relaxed);
    os_unfair_lock_lock(&playbackClockSamplesLock);
    NSArray *clockSamples = [playbackClockSamples copy] ?: @[];
    uint64_t clockSampleDrops = playbackClockSampleDrops;
    uint64_t clockSampleEvictions = playbackClockSampleEvictions;
    os_unfair_lock_unlock(&playbackClockSamplesLock);
    NSMutableDictionary *result=[@{@"schemaVersion":@1, @"captureID":captureID ?: (id)NSNull.null,
        @"stage":stageName, @"tapMeaning":tapMeaning, @"audioQualityVerified":@NO,
        @"spanFrameMeaning":postRender ? @"AudioUnit post-render timestamp sample time; output-unit clock, not track position" :
            @"output-local native mixer pull counter; not track position",
        @"postRenderNativeStatusMeaning":postRender ?
            @"AudioUnit post-render notify does not expose the upstream render status; nativeStatus zero only records callback admission" :
            @"native AudioUnitRender status is observed by the source pull callback",
        @"routeEvidenceMeaning":@"route inputs and outputs are low-rate playback-clock snapshots; no physical output path or audible capture is verified",
        @"rendererVerified":@NO, @"recordingSourceAnchorVerified":@NO, @"audibleClockAlignmentVerified":@NO,
        @"outputLocalSourceFrameMeaning":@"output-local native mixer pull counter; not track position",
        @"hostTicksMeaning":@"mach_absolute_time at source observation; not audible output time",
        @"uint64Encoding":@"epoch, hostTicks and droppedCallbacksTotal use unsigned decimal strings",
        @"wavFrameMeaning":@"interleaved stereo frame; 8 bytes in the Float32 WAV payload",
        @"wavFile":wav ? (id)wavName : (id)NSNull.null,
        @"wavSHA256":wav ? (id)sha256(wav) : (id)NSNull.null,
        @"wavBytes":@(wav.length), @"wavFrames":@(rollingCapture ? rollingExportEndFrame-rollingExportStartFrame : used), @"wavSampleRate":@(sampleRate),
        @"samplesAtOrAboveFullScale":@(clipped), @"expectedSampleRate":@(requestedFixedRate), @"expectedFixedSampleRate":@(rollingCapture?0:requestedFixedRate), @"writerClippedSamples":@0,
        @"clippingCounterMeaning":@"legacy clippedSamples and samplesAtOrAboveFullScale count finite input samples with abs(sample)>=1.0; the Float32 WAV writer preserves them without clamping",
        @"allCapturedFramesMapped":@(timeline.wavFrames == used),
        @"machTimebase":@{@"valid":@(timebaseValid), @"numer":@(captureTimebase.numer),
            @"denom":@(captureTimebase.denom), @"secondsPerTick":timebaseValid ? (id)@(secondsPerTick) : (id)NSNull.null},
        @"spanCapacity":@(CaptureSpans), @"spanCount":@(timeline.count),
        @"stoppedForSpanCapacity":@(timeline.overflowed),
        @"overflowEvent":timeline.overflowed ? (id)spanJSON(timeline.overflowEvent) : (id)NSNull.null,
        @"droppedCallbacks":SGCaptureUnsignedDecimal(droppedNow),
        @"trailingDroppedCallbacksWithoutSpan":SGCaptureUnsignedDecimal(SGAutoDJCaptureTrailingDrops(&timeline, droppedNow)),
        @"missingCallbackFrameCountsKnown":@NO,
        @"epochChanges":@(epochChanges), @"sourceDiscontinuities":@(discontinuities),
        @"invalidSamplesOrInputs":@(invalid), @"clippedSamples":@(clipped),
        @"nativeSilenceCallbacks":@(silenceFlags), @"maxHostIntervalSeconds":@(maxHostInterval), @"spans":entries,
        @"promotionMarkers":promotionMarkers ? [promotionMarkers copy] : @[],
        @"playbackClockSamplesSchemaVersion":@1,
        @"playbackClockSamplesMeaning":@"2Hz main-queue player position getter bracketed by device mach ticks; exact occurrence and route snapshots; continuity flags are conservative diagnostics only",
        @"playbackClockPositionSemantics":@"hooked SPTPlayerState.position may include SpeedPitch or Sing clock correction; use only with captured same-clock PCM validation",
        @"playbackClockSamples":clockSamples, @"playbackClockSampleDrops":@(clockSampleDrops),
        @"playbackClockSampleEvictions":@(clockSampleEvictions),
        @"sourceFrameToPlaybackPositionAnchorVerified":@NO} mutableCopy];
    if(rollingCapture){
        result[@"captureMode"]=@"exact-occurrence-promotion-triggered-circular-post-render";
        result[@"rollingCapture"]=@YES;
        result[@"rollingOccurrence"]=rollingOccurrence?:@{};
        result[@"rollingIncoming"]=rollingIncoming?:@{};
        result[@"rollingPreRollSecondsRequested"]=@(rollingPreSeconds);
        result[@"rollingPostRollSecondsRequested"]=@(rollingPostSeconds);
        result[@"rollingArmTimeoutSeconds"]=@(rollingTimeoutSeconds);
        result[@"promotionTriggerMatched"]=@(rollingTriggered&&!rollingMismatch);
        result[@"promotionTriggerExpired"]=@(rollingExpired);
        result[@"promotionTriggerMismatch"]=@(rollingMismatch);
        result[@"postRollTimedOut"]=@(rollingPostTimedOut);
        result[@"promotionTriggerMismatchReason"]=rollingMismatchReason?:@"";
        result[@"promotionTriggerHostTicks"]=rollingTriggerHostTicks?SGCaptureUnsignedDecimal(rollingTriggerHostTicks):(id)NSNull.null;
        result[@"ringBoundaryFrame"]=rollingTriggered?@(rollingBoundaryFrame):(id)NSNull.null;
        result[@"exportStartCaptureTimelineFrame"]=@(rollingExportStartFrame);
        result[@"exportEndCaptureTimelineFrame"]=@(rollingExportEndFrame);
        result[@"promotionBoundaryFrameInWav"]=rollingTriggered&&rollingBoundaryFrame>=rollingExportStartFrame?
            @(rollingBoundaryFrame-rollingExportStartFrame):(id)NSNull.null;
        result[@"spanOffsetMeaning"]=@"wavFrameOffset is rebased to this exported clip; captureTimelineFrameOffset preserves the absolute frame offset since arming";
        result[@"rollingCountersScope"]=@"diagnostic counters cover the entire armed interval, including PCM overwritten before export";
    }
    return result;
}
NSDictionary *SGAutoDJCaptureRecordNaturalPromotionWitness(NSDictionary *promotion,
    NSDictionary *freshQueue, double observedAt) {
    NSDictionary *from = [promotion[@"from"] isKindOfClass:NSDictionary.class] ? promotion[@"from"] : nil;
    NSDictionary *to = [promotion[@"to"] isKindOfClass:NSDictionary.class] ? promotion[@"to"] : nil;
    NSDictionary *priorNext = [promotion[@"earlierNativeNext"] isKindOfClass:NSDictionary.class] ?
        promotion[@"earlierNativeNext"] : nil;
    NSDictionary *pairAdmission = [priorNext[@"pairAdmission"] isKindOfClass:NSDictionary.class] ?
        priorNext[@"pairAdmission"] : nil;
    NSArray *binding = [freshQueue[@"boundIdentity"] isKindOfClass:NSArray.class] ? freshQueue[@"boundIdentity"] : nil;
    id revision = from[@"controlRevision"];
    NSNumber *receivedAt = [freshQueue[@"receivedAt"] isKindOfClass:NSNumber.class] ? freshQueue[@"receivedAt"] : nil;
    NSString *provider = [priorNext[@"provider"] isKindOfClass:NSString.class] ? priorNext[@"provider"] : @"";
    NSString *admissionReason = [pairAdmission[@"reason"] isKindOfClass:NSString.class] ? pairAdmission[@"reason"] : @"";
    NSString *providerPolicy = [pairAdmission[@"providerPolicy"] isKindOfClass:NSString.class] ? pairAdmission[@"providerPolicy"] : @"";
    if (![promotion[@"sameOccurrenceObservedBeforePromotion"] isEqual:@YES])
        return @{ @"recorded":@NO, @"reason":@"pre-promotion-pair-not-observed" };
    if (![from[@"sessionID"] isKindOfClass:NSString.class] || ![from[@"sessionID"] length] ||
        ![to[@"sessionID"] isEqual:from[@"sessionID"]] ||
        ![from[@"contextURI"] isKindOfClass:NSString.class] || ![from[@"contextURI"] length] ||
        ![to[@"contextURI"] isEqual:from[@"contextURI"]] ||
        ![from[@"controlRevision"] isKindOfClass:NSNumber.class] ||
        ![to[@"controlRevision"] isEqual:from[@"controlRevision"]])
        return @{ @"recorded":@NO, @"reason":@"promotion-session-context-or-revision-mismatch" };
    if (![from[@"playbackID"] isKindOfClass:NSString.class] || ![from[@"playbackID"] length] ||
        ![to[@"playbackID"] isKindOfClass:NSString.class] || ![to[@"playbackID"] length] ||
        [from[@"playbackID"] isEqual:to[@"playbackID"]])
        return @{ @"recorded":@NO, @"reason":@"playback-occurrence-identity-mismatch" };
    if (![from[@"uri"] isKindOfClass:NSString.class] || ![from[@"uid"] isKindOfClass:NSString.class] ||
        ![to[@"uri"] isKindOfClass:NSString.class] || ![to[@"uid"] isKindOfClass:NSString.class] ||
        ![priorNext[@"uri"] isEqual:to[@"uri"]] || ![priorNext[@"uid"] isEqual:to[@"uid"]])
        return @{ @"recorded":@NO, @"reason":@"incoming-uri-or-uid-mismatch" };
    BOOL exactPairAdmission = [pairAdmission[@"allowed"] isEqual:@YES] &&
        [pairAdmission[@"outgoingIdentity"] isEqual:@[from[@"uri"] ?: @"", from[@"uid"] ?: @""]] &&
        [pairAdmission[@"incomingIdentity"] isEqual:@[priorNext[@"uri"] ?: @"", priorNext[@"uid"] ?: @""]] &&
        [pairAdmission[@"boundIdentity"] isEqual:@[from[@"sessionID"] ?: @"", from[@"contextURI"] ?: @"",
            from[@"playbackID"] ?: @"", from[@"uri"] ?: @"", from[@"uid"] ?: @"", revision ?: @0]];
    BOOL naturalProvider =
        ([provider isEqual:@"context"] && [admissionReason isEqual:@"exact-context-provider-adjacent-pair"] &&
            [providerPolicy isEqual:@"context-prefix"] && [pairAdmission[@"currentProvider"] isEqual:@"context"] &&
            [pairAdmission[@"nextProvider"] isEqual:@"context"]) ||
        ([provider isEqual:@"autoplay"] && [admissionReason isEqual:@"exact-autoplay-provider-adjacent-pair"] &&
            [providerPolicy isEqual:@"same-provider-autoplay-prefix-v1"] && [pairAdmission[@"currentProvider"] isEqual:@"autoplay"] &&
            [pairAdmission[@"nextProvider"] isEqual:@"autoplay"]);
    if (!exactPairAdmission)
        return @{ @"recorded":@NO, @"reason":@"natural-pair-admission-identity-mismatch" };
    if (!naturalProvider)
        return @{ @"recorded":@NO, @"reason":@"natural-provider-policy-unsupported" };
    if (![freshQueue[@"currentURI"] isEqual:to[@"uri"]] || ![freshQueue[@"currentUID"] isEqual:to[@"uid"]])
        return @{ @"recorded":@NO, @"reason":@"fresh-queue-current-occurrence-mismatch" };
    if (binding.count < 6 || ![binding[0] isEqual:from[@"sessionID"]] ||
        ![binding[1] isEqual:from[@"contextURI"]] || ![binding[2] isEqual:to[@"playbackID"]] ||
        ![binding[3] isEqual:to[@"uri"]] || ![binding[4] isEqual:to[@"uid"]] || ![binding[5] isEqual:revision])
        return @{ @"recorded":@NO, @"reason":@"fresh-queue-scope-or-occurrence-mismatch" };
    if (!receivedAt || !isfinite(observedAt))
        return @{ @"recorded":@NO, @"reason":@"fresh-queue-receipt-time-missing" };
    if (observedAt < receivedAt.doubleValue)
        return @{ @"recorded":@NO, @"reason":@"fresh-queue-receipt-time-in-future" };
    if (observedAt - receivedAt.doubleValue > 1.0)
        return @{ @"recorded":@NO, @"reason":@"fresh-queue-too-old" };
    if (!lockCapture()) return @{ @"recorded":@NO, @"reason":@"capture-busy" };
    if (!atomic_load_explicit(&active, memory_order_relaxed) || !captureID) {
        atomic_flag_clear_explicit(&busy, memory_order_release);
        return @{ @"recorded":@NO, @"reason":@"capture-not-active" };
    }
    if (promotionMarkers.count >= 8) {
        atomic_flag_clear_explicit(&busy, memory_order_release);
        return @{ @"recorded":@NO, @"reason":@"promotion-marker-capacity" };
    }
    NSString *runID = captureID;
    uint64_t runGeneration = captureGeneration;
    uint64_t sequence = ++nextPromotionSequence;
    atomic_flag_clear_explicit(&busy, memory_order_release);
#if SG_CAPTURE_TESTING
    if (promotionSnapshotInterleaveHook) promotionSnapshotInterleaveHook();
#endif
    uint64_t host = mach_absolute_time();
    NSMutableDictionary *marker = [@{
        @"recorded":@YES,
        @"kind":@"queue-confirmed-natural-promotion", @"captureID":runID,
        @"captureGeneration":@(runGeneration), @"sequence":@(sequence),
        @"hostTicks":SGCaptureUnsignedDecimal(host),
        @"observedAtSystemUptime":@(observedAt), @"sameOccurrenceObservedBeforePromotion":@YES,
        @"sessionID":from[@"sessionID"], @"contextURI":from[@"contextURI"],
        @"controlRevision":revision, @"fromPlaybackID":from[@"playbackID"], @"toPlaybackID":to[@"playbackID"],
        @"outgoingURI":from[@"uri"], @"outgoingUID":from[@"uid"],
        @"incomingURI":to[@"uri"], @"incomingUID":to[@"uid"],
        @"provider":provider, @"pairAdmissionReason":admissionReason, @"providerPolicy":providerPolicy,
        @"queueRevision":priorNext[@"queueRevision"] ?: @"",
        @"firstObservedAt":priorNext[@"firstObservedAt"] ?: @0,
        @"latestObservedAt":priorNext[@"latestObservedAt"] ?: @0,
        @"epochCorrelation":@"offline-window-analysis-required",
        @"nativeRendererVerified":@NO, @"effectAuthorizationGranted":@NO
    } mutableCopy];
    if (!lockCapture()) return @{ @"recorded":@NO, @"reason":@"capture-busy" };
    if (!atomic_load_explicit(&active, memory_order_relaxed) || captureGeneration != runGeneration ||
        ![captureID isEqual:runID]) {
        atomic_flag_clear_explicit(&busy, memory_order_release);
        return @{ @"recorded":@NO, @"reason":@"capture-ended-or-restarted" };
    }
    if (promotionMarkers.count >= 8) {
        atomic_flag_clear_explicit(&busy, memory_order_release);
        return @{ @"recorded":@NO, @"reason":@"promotion-marker-capacity" };
    }
    if(rollingCapture){
        BOOL exactTarget=[rollingOccurrence[@"sessionID"] isEqual:from[@"sessionID"]]&&
            [rollingOccurrence[@"contextURI"] isEqual:from[@"contextURI"]]&&
            [rollingOccurrence[@"playbackID"] isEqual:from[@"playbackID"]]&&
            [rollingOccurrence[@"uri"] isEqual:from[@"uri"]]&&[rollingOccurrence[@"uid"] isEqual:from[@"uid"]]&&
            [rollingOccurrence[@"controlRevision"] isEqual:revision]&&
            [rollingIncoming[@"uri"] isEqual:to[@"uri"]]&&[rollingIncoming[@"uid"] isEqual:to[@"uid"]];
        if(exactTarget){
            rollingTriggered=true;rollingTriggerHostTicks=host;
            rollingBoundaryFrame=rollingBoundaryForHostTicks(host);
            marker[@"rollingTargetMatched"]=@YES;
            marker[@"rollingBoundaryFrame"]=@(rollingBoundaryFrame);
            marker[@"rollingBoundaryPolicy"]=@"first-captured-callback-at-or-after-promotion-observation";
        }else{
            rollingMismatch=true;rollingMismatchReason=@"different-occurrence-or-incoming-than-armed-target";
            marker[@"rollingTargetMatched"]=@NO;
            marker[@"rollingMismatchReason"]=rollingMismatchReason;
            rollingTriggerHostTicks=host;
            atomic_store_explicit(&active,false,memory_order_release);
        }
    }
    [promotionMarkers addObject:[marker copy]];
    atomic_flag_clear_explicit(&busy, memory_order_release);
    return [marker copy];
}
NSDictionary *SGAutoDJCaptureCommand(NSDictionary *params, NSString **error) {
    NSString *verb = params[@"action"] ?: @"status";
    if (![@[@"start", @"stop", @"status", @"start-roll", @"stop-roll"] containsObject:verb]) {
        if (error) *error = @"action must be start, stop, status, start-roll or stop-roll"; return nil;
    }
    BOOL startFixed=[verb isEqualToString:@"start"];
    BOOL startRoll=[verb isEqualToString:@"start-roll"];
    BOOL stopRoll=[verb isEqualToString:@"stop-roll"];
    if([verb isEqualToString:@"status"]&&rollingCapture&&!rollingExported&&
        !atomic_load_explicit(&active,memory_order_acquire))
        return SGAutoDJCaptureCommand(@{@"action":@"stop-roll"},error);
    if((startFixed||startRoll)&&rollingCapture&&!rollingExported){
        if(error)*error=@"rolling capture is pending export; collect it before arming another capture";return nil;
    }
    if ((startFixed||startRoll)&&atomic_load_explicit(&active,memory_order_acquire)) {
        if (error) *error = @"capture-already-active; stop the current capture before arming another"; return nil;
    }
    if (stopRoll&&!rollingCapture) {
        if (error) *error = @"no rolling capture is active or pending export"; return nil;
    }
    uint64_t stoppedGeneration = 0;
    if ([verb isEqualToString:@"stop"]||stopRoll) atomic_store_explicit(&active, false, memory_order_release);
    if (!lockCapture()) { if (error) *error = @"capture is busy; retry"; return nil; }
    stoppedGeneration = captureGeneration;
    if (startFixed||startRoll) {
        double seconds=30, expectedRate=0;
        id rate=params[@"expectedSampleRate"];
        if(rate){
            expectedRate=[rate respondsToSelector:@selector(doubleValue)]?[rate doubleValue]:NAN;
            if(!isfinite(expectedRate) || expectedRate<8000 || expectedRate>96000 ||
               expectedRate!=floor(expectedRate)){
                atomic_flag_clear_explicit(&busy,memory_order_release);
                if(error)*error=@"expectedSampleRate must be an integer in 8000..96000"; return nil;
            }
        }
        double availableSeconds=expectedRate?MIN(60.,floor(CaptureFrames/expectedRate)):30.;
        if(startFixed){
            seconds = params[@"seconds"] ? [params[@"seconds"] doubleValue] : 30;
            if (!isfinite(seconds) || seconds < 1 || seconds > availableSeconds || floor(seconds) != seconds) {
                atomic_flag_clear_explicit(&busy, memory_order_release);
                if (error) *error = @"requested seconds exceed fixed capture capacity for this sample rate"; return nil;
            }
        }else{
            rollingPreSeconds=params[@"preRollSeconds"]?[params[@"preRollSeconds"] doubleValue]:15;
            rollingPostSeconds=params[@"postRollSeconds"]?[params[@"postRollSeconds"] doubleValue]:15;
            rollingTimeoutSeconds=params[@"armTimeoutSeconds"]?[params[@"armTimeoutSeconds"] doubleValue]:60;
            NSDictionary *occurrence=[params[@"occurrence"] isKindOfClass:NSDictionary.class]?params[@"occurrence"]:nil;
            NSDictionary *incoming=[params[@"incoming"] isKindOfClass:NSDictionary.class]?params[@"incoming"]:nil;
            NSArray *stringKeys=@[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid"];
            BOOL bindingOK=occurrence!=nil&&incoming!=nil;
            for(NSString *key in stringKeys) bindingOK=bindingOK&&[occurrence[key] isKindOfClass:NSString.class]&&[occurrence[key] length]>0;
            bindingOK=bindingOK&&[occurrence[@"controlRevision"] isKindOfClass:NSNumber.class]&&
                [incoming[@"uri"] isKindOfClass:NSString.class]&&[incoming[@"uri"] length]>0&&
                [incoming[@"uid"] isKindOfClass:NSString.class]&&[incoming[@"uid"] length]>0;
            if(!bindingOK||!isfinite(rollingPreSeconds)||!isfinite(rollingPostSeconds)||
               rollingPreSeconds<1||rollingPostSeconds<1||rollingPreSeconds+rollingPostSeconds>availableSeconds||
               floor(rollingPreSeconds)!=rollingPreSeconds||floor(rollingPostSeconds)!=rollingPostSeconds||
               !isfinite(rollingTimeoutSeconds)||rollingTimeoutSeconds<1||rollingTimeoutSeconds>120){
                atomic_flag_clear_explicit(&busy,memory_order_release);
                if(error)*error=@"start-roll requires exact occurrence/incoming identity, positive integral pre/post lengths within capture capacity, and timeout 1..120";
                return nil;
            }
            NSString *requestedStage=params[@"stage"]?:@"post-vitrine-audio-effects-render-notify";
            if(![requestedStage isEqual:@"post-vitrine-audio-effects-render-notify"]){
                atomic_flag_clear_explicit(&busy,memory_order_release);
                if(error)*error=@"start-roll supports only post-vitrine-audio-effects-render-notify";return nil;
            }
            rollingOccurrence=[occurrence copy];rollingIncoming=[incoming copy];
            rollingCapture=true;rollingTriggered=false;rollingExpired=false;rollingMismatch=false;rollingExported=false;
            rollingPostTimedOut=false;
            rollingMismatchReason=nil;rollingCapacityFrames=rollingPreFrames=rollingPostFrames=rollingBoundaryFrame=0;
            rollingExportStartFrame=rollingExportEndFrame=rollingTriggerHostTicks=0;
            rollingArmHostTicks=mach_absolute_time();
        }
        NSString *requestedStage = startRoll ? @"post-vitrine-audio-effects-render-notify" :
            (params[@"stage"] ?: @"native-output-before-vitrine-effects");
        int selectedStage = [requestedStage isEqual:@"native-output-before-vitrine-effects"] ? CaptureStagePreVitrine :
            [requestedStage isEqual:@"post-vitrine-source-wet"] ? CaptureStagePostVitrine :
            [requestedStage isEqual:@"post-vitrine-audio-effects-render-notify"] ? CaptureStagePostRender : -1;
        if (selectedStage < 0) {
            atomic_flag_clear_explicit(&busy, memory_order_release);
            if (error) *error = @"stage must be native-output-before-vitrine-effects, post-vitrine-source-wet or post-vitrine-audio-effects-render-notify"; return nil;
        }
        if(startFixed){
            rollingCapture=false;rollingTriggered=false;rollingExpired=false;rollingMismatch=false;
            rollingExported=false;rollingPostTimedOut=false;rollingOccurrence=nil;rollingIncoming=nil;rollingMismatchReason=nil;
            rollingCapacityFrames=rollingPreFrames=rollingPostFrames=rollingBoundaryFrame=0;
        }
        atomic_store_explicit(&captureStage, selectedStage, memory_order_relaxed);
        used = epochChanges = discontinuities = invalid = clipped = silenceFlags = lastEpoch = lastHost = 0;
        promotionMarkers = [NSMutableArray arrayWithCapacity:8];
        nextPromotionSequence = 0;
        os_unfair_lock_lock(&playbackClockSamplesLock);
        playbackClockSamples = [NSMutableArray arrayWithCapacity:CapturePlaybackClockSamples];
        playbackClockSampleDrops = playbackClockSampleEvictions = 0;
        retainLatestClockSamples = startRoll;
        os_unfair_lock_unlock(&playbackClockSamplesLock);
        captureTimebase = (mach_timebase_info_data_t){0};
        timebaseValid = mach_timebase_info(&captureTimebase) == KERN_SUCCESS && captureTimebase.numer && captureTimebase.denom;
        secondsPerTick = timebaseValid ? (double)captureTimebase.numer / captureTimebase.denom / 1e9 : 0;
        requestedFixedRate = expectedRate;
        limit = startRoll?30:(uint64_t)seconds; sampleRate = expectedFrame = peak = maxHostInterval = 0;
        savedPath = savedSidecarPath = nil; captureID = NSUUID.UUID.UUIDString;
        used=0;
        if (++captureGeneration == 0) ++captureGeneration;
        stoppedGeneration = captureGeneration;
        atomic_store_explicit(&playbackClockGeneration, captureGeneration, memory_order_release);
        SGAutoDJCaptureTimelineReset(&timeline, spans, CaptureSpans);
        atomic_store_explicit(&dropped, 0, memory_order_relaxed);
        atomic_store_explicit(&active, true, memory_order_release);
    } else if (([verb isEqualToString:@"stop"]||stopRoll) && captureID && (!stopRoll||rollingCapture)) {
        if(rollingCapture){
            rollingExportEndFrame=timeline.wavFrames;
            rollingExportStartFrame=rollingTriggered?
                (rollingBoundaryFrame>rollingPreFrames?rollingBoundaryFrame-rollingPreFrames:0):
                (rollingCapacityFrames&&rollingExportEndFrame>rollingCapacityFrames?
                    rollingExportEndFrame-rollingCapacityFrames:0);
            if(rollingExportStartFrame>rollingExportEndFrame)rollingExportStartFrame=rollingExportEndFrame;
        }else{
            rollingExportStartFrame=0;rollingExportEndFrame=used;
        }
        NSMutableData *wav = nil;
        uint64_t outputFrames=rollingCapture?rollingExportEndFrame-rollingExportStartFrame:used;
        if (outputFrames && sampleRate) {
            uint32_t bytes = (uint32_t)(outputFrames * 2 * sizeof(float));
            wav = [NSMutableData dataWithCapacity:44 + bytes];
            [wav appendBytes:"RIFF" length:4]; word(wav, 36 + bytes, 4); [wav appendBytes:"WAVEfmt " length:8];
            word(wav, 16, 4); word(wav, 3, 2); word(wav, 2, 2); word(wav, sampleRate, 4);
            word(wav, sampleRate * 8, 4); word(wav, 8, 2); word(wav, 32, 2);
            [wav appendBytes:"data" length:4]; word(wav, bytes, 4);
            if(rollingCapture){
                uint64_t firstFrame=rollingExportStartFrame%rollingCapacityFrames;
                uint64_t firstCount=MIN(outputFrames,rollingCapacityFrames-firstFrame);
                [wav appendBytes:&samples[firstFrame*2] length:(NSUInteger)(firstCount*2*sizeof(float))];
                if(firstCount<outputFrames)
                    [wav appendBytes:samples length:(NSUInteger)((outputFrames-firstCount)*2*sizeof(float))];
            }else{
                [wav appendBytes:samples length:(NSUInteger)(used*2*sizeof(float))];
            }
        }
        NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/spotifyglass-driver"];
#if SG_CAPTURE_TESTING
        dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"vitrine-autodj-capture-harness"];
#endif
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
        int stage=atomic_load_explicit(&captureStage,memory_order_relaxed);
        NSString *wavName = rollingCapture ? @"transition-post-render-roll.wav" : stage==CaptureStagePostRender ? @"transition-post-render.wav" :
            stage==CaptureStagePostVitrine ? @"transition-post-vitrine.wav" : @"transition.wav";
        NSString *jsonName = rollingCapture ? @"transition-post-render-roll.json" : stage==CaptureStagePostRender ? @"transition-post-render.json" :
            stage==CaptureStagePostVitrine ? @"transition-post-vitrine.json" : @"transition.json";
        NSString *path = [dir stringByAppendingPathComponent:wavName];
        NSString *sidecarPath = [dir stringByAppendingPathComponent:jsonName];
        NSError *writeError = nil;
        savedPath = savedSidecarPath = nil;
        NSData *json = [NSJSONSerialization dataWithJSONObject:sidecarJSON(wav) options:NSJSONWritingPrettyPrinted error:&writeError];
        if (!json) {
            atomic_flag_clear_explicit(&busy, memory_order_release);
            if (error) *error = writeError.localizedDescription ?: @"capture sidecar could not be serialized"; return nil;
        }
        // Do not leave a preceding run's timeline beside a newly written WAV, even if its PCM is identical.
        // The two files are not a filesystem transaction: publish paths only once both writes succeed.
        if ([NSFileManager.defaultManager fileExistsAtPath:sidecarPath] &&
            ![NSFileManager.defaultManager removeItemAtPath:sidecarPath error:&writeError]) {
            atomic_flag_clear_explicit(&busy, memory_order_release);
            if (error) *error = writeError.localizedDescription; return nil;
        }
        if (wav && ![wav writeToFile:path options:NSDataWritingAtomic error:&writeError]) {
            atomic_flag_clear_explicit(&busy, memory_order_release);
            if (error) *error = writeError.localizedDescription; return nil;
        }
        if (!wav && [NSFileManager.defaultManager fileExistsAtPath:path] &&
            ![NSFileManager.defaultManager removeItemAtPath:path error:&writeError]) {
            atomic_flag_clear_explicit(&busy, memory_order_release);
            if (error) *error = writeError.localizedDescription; return nil;
        }
        if (![json writeToFile:sidecarPath options:NSDataWritingAtomic error:&writeError]) {
            atomic_flag_clear_explicit(&busy, memory_order_release);
            if (error) *error = writeError.localizedDescription ?: @"capture sidecar could not be saved"; return nil;
        }
        if (wav) savedPath = [@"Library/Caches/spotifyglass-driver" stringByAppendingPathComponent:wavName];
        savedSidecarPath = [@"Library/Caches/spotifyglass-driver" stringByAppendingPathComponent:jsonName];
#if SG_CAPTURE_TESTING
        if (wav) savedPath = path;
        savedSidecarPath = sidecarPath;
#endif
        if(rollingCapture)rollingExported=true;
    }
    uint64_t statusFrames=rollingCapture&&rollingCapacityFrames?MIN(timeline.wavFrames,rollingCapacityFrames):used;
    NSMutableDictionary *answer = [@{@"active":@(atomic_load_explicit(&active, memory_order_relaxed)),
        @"frames":@(statusFrames), @"seconds":@(sampleRate ? statusFrames / sampleRate : 0), @"sampleRate":@(sampleRate),
        @"peak":@(peak), @"clippedSamples":@(clipped), @"samplesAtOrAboveFullScale":@(clipped),
        @"expectedSampleRate":@(requestedFixedRate), @"expectedFixedSampleRate":@(rollingCapture?0:requestedFixedRate), @"writerClippedSamples":@0, @"invalid":@(invalid),
        @"droppedCallbacks":@(atomic_load_explicit(&dropped, memory_order_relaxed)),
        @"epochChanges":@(epochChanges), @"sourceDiscontinuities":@(discontinuities),
        @"maxHostIntervalSeconds":@(maxHostInterval),
        @"nativeSilenceCallbacks":@(silenceFlags), @"path":savedPath ?: NSNull.null,
        @"sidecarPath":savedSidecarPath ?: NSNull.null, @"captureID":captureID ?: NSNull.null,
        @"spanCount":@(timeline.count), @"spanCapacity":@(CaptureSpans),
        @"stoppedForSpanCapacity":@(timeline.overflowed), @"allCapturedFramesMapped":@(timeline.wavFrames == used),
        @"promotionMarkerCount":@(promotionMarkers.count),
        @"stage":(atomic_load_explicit(&captureStage,memory_order_relaxed)==CaptureStagePostRender ?
            @"post-vitrine-audio-effects-render-notify" :
            atomic_load_explicit(&captureStage,memory_order_relaxed)==CaptureStagePostVitrine ?
                @"post-vitrine-source-wet" : @"native-output-before-vitrine-effects"), @"audioQualityVerified":@NO} mutableCopy];
    if(rollingCapture){
        answer[@"captureMode"]=@"exact-occurrence-promotion-triggered-circular-post-render";
        answer[@"promotionTriggered"]=@(rollingTriggered);
        answer[@"promotionTriggerExpired"]=@(rollingExpired);
        answer[@"promotionTriggerMismatch"]=@(rollingMismatch);
        answer[@"postRollTimedOut"]=@(rollingPostTimedOut);
        answer[@"promotionTriggerMismatchReason"]=rollingMismatchReason?:@"";
        answer[@"ringCapacityFrames"]=@(rollingCapacityFrames);
        answer[@"ringBufferedSeconds"]=@(sampleRate?statusFrames/sampleRate:0);
        answer[@"postRollRemainingSeconds"]=@(rollingTriggered&&sampleRate&&timeline.wavFrames<rollingBoundaryFrame+rollingPostFrames?
            (rollingBoundaryFrame+rollingPostFrames-timeline.wavFrames)/sampleRate:0);
        answer[@"rollingOccurrence"]=rollingOccurrence?:@{};
        answer[@"rollingIncoming"]=rollingIncoming?:@{};
    }
    atomic_flag_clear_explicit(&busy, memory_order_release);
    if (startFixed||startRoll) startPlaybackClockTimer(stoppedGeneration);
    else if ([verb isEqualToString:@"stop"]||stopRoll) stopPlaybackClockTimerForGeneration(stoppedGeneration);
    return [answer copy];
}
#endif
