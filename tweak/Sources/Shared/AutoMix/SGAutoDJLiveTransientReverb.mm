#import "SGAutoDJLiveTransientReverb.h"
#import "Shared/Player/SpeedPitch.h"
#import "Shared/AudioEffects/AudioEffects.h"
#import "SGAutoDJLiveMixBusFilter.h"
#import "SGAutoDJLiveOutgoingEcho.h"
#import <AVFoundation/AVFoundation.h>
#import <mach/mach_time.h>
#include "Core/SGAutoDJLiveTransientReverb.hpp"
#include <atomic>
#include <cmath>
#include <cstring>

using sg_autodj_live_transient_reverb::Config;
using sg_autodj_live_transient_reverb::Processor;
using sg_autodj_live_transient_reverb::Proof;
using sg_autodj_live_transient_reverb::State;
using sg_autodj_live_transient_reverb::kMaxRate;

#if SG_DRIVER
enum : uint8_t { kTerminalNone, kTerminalExpired, kTerminalContract, kTerminalRejected, kTerminalComplete, kTerminalNoTransient };
static Processor gProcessor;
static std::atomic_bool gActive{false},gFinalWindow{false},gRouteValid{true},gFinished{false};
static std::atomic_uint gReaders{0};
static std::atomic<uint8_t> gState{static_cast<uint8_t>(State::idle)},gTerminal{kTerminalNone};
static std::atomic_uint_fast64_t gWetFrames{0},gFreshUntil{0},gRouteGeneration{1};
static std::atomic_uint_fast64_t gCaptureStart{0},gFirstWet{0},gEndFrame{0};
static std::atomic_uint_fast64_t gArmDeadline{0};
static std::atomic_bool gEnteredFinalWindow{false};
static Config gConfig{};
static NSDictionary *gBinding=nil,*gFrameIdentity=nil;
static id gRouteObserver=nil;
static uint64_t gGeneration=0;
static BOOL gResetPending=NO;
static NSString *gReason=@"idle";
static const double kMaximumArmSeconds=8.0;

static uint64_t secondsToTicks(double seconds) {
    mach_timebase_info_data_t tb={0,0};mach_timebase_info(&tb);
    if(!tb.numer||!tb.denom||!std::isfinite(seconds)||seconds<=0)return 0;
    const double ticks=seconds*1e9*(double)tb.denom/(double)tb.numer;
    return std::isfinite(ticks)&&ticks>0&&ticks<(double)UINT64_MAX?(uint64_t)ticks:0;
}
static uint64_t routeFingerprint(void) {
    AVAudioSessionRouteDescription *route=AVAudioSession.sharedInstance.currentRoute;
    if(!route)return 0;
    NSMutableArray<NSString *> *parts=[NSMutableArray array];
    for(AVAudioSessionPortDescription *port in route.inputs?:@[])
        [parts addObject:[NSString stringWithFormat:@"in:%@:%@",port.portType?:@"",port.UID?:@""]];
    for(AVAudioSessionPortDescription *port in route.outputs?:@[])
        [parts addObject:[NSString stringWithFormat:@"out:%@:%@",port.portType?:@"",port.UID?:@""]];
    if(!parts.count)return 0;
    const char *bytes=[[parts componentsJoinedByString:@"|"] UTF8String];if(!bytes)return 0;
    uint64_t hash=UINT64_C(1469598103934665603);
    for(NSUInteger i=0;i<strlen(bytes);++i){hash^=(uint8_t)bytes[i];hash*=UINT64_C(1099511628211);}
    return hash?:1;
}
static void finishAfterQuiescence(uint64_t generation);
static void installRouteObserver(void);
#endif

uint64_t SGAutoDJLiveTransientReverbCurrentRouteToken(void){
#if SG_DRIVER
    return routeFingerprint();
#else
    return 0;
#endif
}

#if SG_DRIVER
struct ReaderLease { ~ReaderLease(){gReaders.fetch_sub(1,std::memory_order_acq_rel);} };

static void finishAfterQuiescence(uint64_t generation) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(.01*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        if(generation!=gGeneration)return;
        if(gReaders.load(std::memory_order_acquire)!=0){finishAfterQuiescence(generation);return;}
        gProcessor.reset();gResetPending=NO;
        if(!gBinding)gState.store(static_cast<uint8_t>(State::cancelled),std::memory_order_release);
    });
}
static void installRouteObserver(void) {
    if(gRouteObserver)return;
    gRouteObserver=[NSNotificationCenter.defaultCenter addObserverForName:AVAudioSessionRouteChangeNotification
        object:nil queue:nil usingBlock:^(NSNotification *note){(void)note;
            gRouteGeneration.fetch_add(1,std::memory_order_acq_rel);gRouteValid.store(false,std::memory_order_release);
            gFinalWindow.store(false,std::memory_order_release);gFreshUntil.store(0,std::memory_order_release);
            gActive.store(false,std::memory_order_release);
            dispatch_async(dispatch_get_main_queue(),^{SGAutoDJLiveTransientReverbCancel(@"audio-route-changed");});
        }];
}
#endif

void SGAutoDJLiveTransientReverbRender(AudioUnit output,uint64_t epoch,double sampleTime,double sampleRate,
    uint64_t hostTicks,BOOL upstreamVitrineDSPActive,UInt32 frames,UInt32 formatFlags,UInt32 channels,
    UInt32 bytesPerSample,AudioUnitRenderActionFlags *flags,AudioBufferList *data) {
#if SG_DRIVER
    (void)hostTicks;
    gReaders.fetch_add(1,std::memory_order_acq_rel);ReaderLease lease;
    if(!gActive.load(std::memory_order_acquire))return;
    const BOOL planar=(formatFlags&kAudioFormatFlagIsFloat)&&(formatFlags&kAudioFormatFlagIsNonInterleaved)&&
        channels==2&&bytesPerSample==sizeof(float)&&data&&data->mNumberBuffers==2&&
        data->mBuffers[0].mData&&data->mBuffers[1].mData&&
        data->mBuffers[0].mDataByteSize>=frames*sizeof(float)&&data->mBuffers[1].mDataByteSize>=frames*sizeof(float);
    const BOOL audioActive=flags&&!(*flags&kAudioUnitRenderAction_OutputIsSilence);
    if(upstreamVitrineDSPActive||!gRouteValid.load(std::memory_order_acquire)||!audioActive||!planar||!frames||
       epoch!=gConfig.epoch||static_cast<uint64_t>((uintptr_t)output)!=gConfig.outputToken||
       std::fabs(sampleRate-gConfig.sampleRate)>.5||!std::isfinite(sampleTime)||sampleTime<0||
       sampleTime>=static_cast<double>(UINT64_MAX)||frames>sg_autodj_live_transient_reverb::kMaxFramesPerCall||
       static_cast<uint64_t>(std::llround(sampleTime))>UINT64_MAX-frames){
        gTerminal.store(kTerminalContract,std::memory_order_release);gActive.store(false,std::memory_order_release);
        gFinished.store(true,std::memory_order_release);return;
    }
    const uint64_t firstFrame=static_cast<uint64_t>(std::llround(sampleTime));
    for(UInt32 offset=0;offset<frames;){
        if(!gActive.load(std::memory_order_acquire))return;
        const uint64_t now=mach_absolute_time(),deadline=gFreshUntil.load(std::memory_order_acquire);
        const bool finalWindow=gFinalWindow.load(std::memory_order_acquire);
        const uint64_t maxWindow=gArmDeadline.load(std::memory_order_acquire);
        if(finalWindow&&((maxWindow&&now>maxWindow)||!deadline||now>deadline)){
            gTerminal.store(kTerminalExpired,std::memory_order_release);
            gActive.store(false,std::memory_order_release);gFinished.store(true,std::memory_order_release);return;
        }
        const UInt32 count=std::min<UInt32>(256,frames-offset);
        Proof proof{{gConfig.occurrence.session,gConfig.occurrence.pair},
            static_cast<uint64_t>((uintptr_t)output),gConfig.routeToken,epoch,
            true,true,audioActive,planar,true,finalWindow};
        const bool ok=gProcessor.process(proof,firstFrame+offset,count,
            (float *)data->mBuffers[0].mData+offset,(float *)data->mBuffers[1].mData+offset);
        const State state=gProcessor.state();gState.store(static_cast<uint8_t>(state),std::memory_order_release);
        if(!ok){gTerminal.store(kTerminalRejected,std::memory_order_release);
            gActive.store(false,std::memory_order_release);gFinished.store(true,std::memory_order_release);return;}
        if(state==State::complete||state==State::noTransient||state==State::cancelled)break;
        offset+=count;
    }
    const State state=gProcessor.state();
    if(gProcessor.firstWetFrame()&&!gFirstWet.load(std::memory_order_relaxed)){
        gCaptureStart.store(gProcessor.captureStartFrame(),std::memory_order_relaxed);
        gFirstWet.store(gProcessor.firstWetFrame(),std::memory_order_relaxed);
        gEndFrame.store(gProcessor.tailEndFrame(),std::memory_order_relaxed);
    }
    gWetFrames.store(gProcessor.wetFrames(),std::memory_order_release);
    if(state==State::complete||state==State::noTransient||state==State::cancelled){
        const uint8_t terminal=state==State::complete?kTerminalComplete:
            (state==State::noTransient?kTerminalNoTransient:kTerminalRejected);
        gTerminal.store(terminal,std::memory_order_release);gActive.store(false,std::memory_order_release);
        gFinished.store(true,std::memory_order_release);
    }
#else
    (void)output;(void)epoch;(void)sampleTime;(void)sampleRate;(void)hostTicks;(void)upstreamVitrineDSPActive;
    (void)frames;(void)formatFlags;(void)channels;(void)bytesPerSample;(void)flags;(void)data;
#endif
}
void SGAutoDJLiveTransientReverbCancel(NSString *reason) {
#if !SG_DRIVER
    (void)reason;return;
#else
    if(!NSThread.isMainThread){dispatch_async(dispatch_get_main_queue(),^{SGAutoDJLiveTransientReverbCancel(reason);});return;}
    gActive.store(false,std::memory_order_release);gFinalWindow.store(false,std::memory_order_release);
    gFreshUntil.store(0,std::memory_order_release);gRouteValid.store(false,std::memory_order_release);
    gReason=[reason isKindOfClass:NSString.class]?[reason copy]:@"cancelled";
    if(!gResetPending){gResetPending=YES;++gGeneration;finishAfterQuiescence(gGeneration);}
#endif
}

NSDictionary *SGAutoDJLiveTransientReverbArm(NSDictionary *binding,NSString **error) {
#if !SG_DRIVER
    (void)binding;if(error)*error=@"transient-reverb-driver-only";return nil;
#else
    if(error)*error=nil;
    if(!NSThread.isMainThread){if(error)*error=@"main-thread-control-required";return nil;}
    if(gResetPending||gActive.load(std::memory_order_acquire)||
       gReaders.load(std::memory_order_acquire)!=0){if(error)*error=@"transient-renderer-not-quiescent";return nil;}
    NSArray *keys=@[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"nextURI",@"nextUID"];
    for(NSString *key in keys)if(![binding[key]isKindOfClass:NSString.class]||![binding[key]length]||[binding[key]length]>1024){
        if(error)*error=@"exact-pair-identity-required";return nil;}
    if(![binding[@"driverOptIn"]isEqual:@YES]||![binding[@"transientReverbAuditionRequested"]isEqual:@YES]||
       ![binding[@"mixBusScope"]isEqual:@"mixBus"]||![binding[@"exactOccurrenceVerified"]isEqual:@YES]||
       ![binding[@"routeVerified"]isEqual:@YES]||![binding[@"presentationClockStable"]isEqual:@YES]||
       ![binding[@"sourceDurationProofFresh"]isEqual:@YES]||![binding[@"nativeOverlayWritten"]isEqual:@NO]||
       ![binding[@"nativeReverbFamilyAbsentVerified"]isEqual:@YES]||
       ![binding[@"timingBasis"]isEqual:@"exact-occurrence-presented-playback-duration"]||SGAudioEffectsIsRunning()){
        if(error)*error=@"transient-reverb-admission-proof-missing";return nil;}
    NSNumber *decay=binding[@"decaySeconds"],*gain=binding[@"wetGain"];
    NSNumber *currentFrame=binding[@"currentOutputFrame"],*triggerStart=binding[@"triggerStartFrame"],
        *endFrame=binding[@"endFrameExclusive"];
    if(![decay isKindOfClass:NSNumber.class]||![gain isKindOfClass:NSNumber.class]||
       ![currentFrame isKindOfClass:NSNumber.class]||![triggerStart isKindOfClass:NSNumber.class]||
       ![endFrame isKindOfClass:NSNumber.class]||triggerStart.unsignedLongLongValue<=currentFrame.unsignedLongLongValue||
       endFrame.unsignedLongLongValue<=triggerStart.unsignedLongLongValue||
       !std::isfinite(decay.doubleValue)||decay.doubleValue<.45||decay.doubleValue>1.20||
       !std::isfinite(gain.doubleValue)||gain.doubleValue<.04||gain.doubleValue>.20){
        if(error)*error=@"transient-reverb-dsp-bounds-rejected";return nil;}
    installRouteObserver();
    uint64_t route=routeFingerprint(),routeGeneration=gRouteGeneration.load(std::memory_order_acquire);
    AudioUnit output=SGPlayerMusicOutput();uint64_t epoch=SGPlayerSourceEpoch();AudioStreamBasicDescription fmt{};
    NSDictionary *renderClock=SGAutoDJLiveMixBusFilterClock();
    BOOL format=SGPlayerMusicClientFormat(&fmt);
    const BOOL planar=format&&fmt.mFormatID==kAudioFormatLinearPCM&&
        (fmt.mFormatFlags&kAudioFormatFlagIsFloat)&&(fmt.mFormatFlags&kAudioFormatFlagIsNonInterleaved)&&
        fmt.mChannelsPerFrame==2&&fmt.mBitsPerChannel==32&&fmt.mBytesPerFrame==sizeof(float)&&
        fmt.mBytesPerPacket==sizeof(float)&&fmt.mFramesPerPacket==1&&std::isfinite(fmt.mSampleRate)&&
        fmt.mSampleRate>=32000&&fmt.mSampleRate<=kMaxRate;
    const BOOL otherLocalEffect=[SGAutoDJLiveOutgoingEchoStatus()[@"active"]isEqual:@YES]||
        [SGAutoDJLiveMixBusFilterStatus()[@"active"]isEqual:@YES];
    if(!route||!output||!epoch||!planar||SGAudioEffectsIsRunning()||otherLocalEffect){
        if(error){*error=otherLocalEffect?@"another-local-transition-effect-active":
            (SGAudioEffectsIsRunning()?@"upstream-vitrine-dsp-active":@"music-output-planar-float-stereo-format-unverified");}
        return nil;}
    if(gReaders.load(std::memory_order_acquire)!=0){
        if(error)*error=@"transient-renderer-not-quiescent";return nil;}
    const double clockSampleTime=[renderClock[@"sampleTime"]doubleValue];
    const BOOL clockBound=[renderClock[@"valid"]isEqual:@YES]&&[renderClock[@"routeStable"]isEqual:@YES]&&
        [renderClock[@"routeToken"]unsignedLongLongValue]==route&&
        [renderClock[@"epoch"]unsignedLongLongValue]==epoch&&
        [renderClock[@"outputToken"]unsignedLongLongValue]==static_cast<uint64_t>((uintptr_t)output)&&
        std::isfinite(clockSampleTime)&&clockSampleTime>=0&&clockSampleTime<static_cast<double>(UINT64_MAX)&&
        [currentFrame unsignedLongLongValue]==static_cast<uint64_t>(std::llround(clockSampleTime))&&
        std::fabs([renderClock[@"sampleRate"]doubleValue]-fmt.mSampleRate)<.5;
    if(!clockBound){if(error)*error=@"postrender-frame-clock-not-bound-to-current-output";return nil;}
    const uint64_t token=++gGeneration;
    Config config{{token,token},static_cast<uint64_t>((uintptr_t)output),route,epoch,
        triggerStart.unsignedLongLongValue,endFrame.unsignedLongLongValue,fmt.mSampleRate,
        decay.doubleValue,gain.doubleValue,true,true,true,true};
    if(!gProcessor.arm(config)){
        gProcessor.reset();if(error)*error=@"transient-reverb-processor-rejected";return nil;}
    if(routeGeneration!=gRouteGeneration.load(std::memory_order_acquire)||route!=routeFingerprint()||
       output!=SGPlayerMusicOutput()||epoch!=SGPlayerSourceEpoch()||SGAudioEffectsIsRunning()){
        gProcessor.reset();
        if(error)*error=@"occurrence-route-or-output-changed-during-arm";return nil;}
    gConfig=config;gBinding=[binding copy];
    gFrameIdentity=@{@"playbackID":binding[@"playbackID"],@"sessionID":binding[@"sessionID"],
        @"contextURI":binding[@"contextURI"],@"controlRevision":binding[@"controlRevision"]?:NSNull.null,
        @"outgoingURI":binding[@"uri"],@"incomingURI":binding[@"nextURI"],
        @"outgoingUID":binding[@"uid"],@"incomingUID":binding[@"nextUID"],
        @"outputEpoch":@(epoch),@"sampleRate":@(fmt.mSampleRate)};
    gRouteValid.store(true,std::memory_order_release);gActive.store(true,std::memory_order_release);
    gFinalWindow.store(false,std::memory_order_release);gFinished.store(false,std::memory_order_release);
    gState.store(static_cast<uint8_t>(State::armed),std::memory_order_release);gTerminal.store(kTerminalNone,std::memory_order_release);
    gWetFrames.store(0,std::memory_order_release);gCaptureStart.store(0,std::memory_order_release);
    gFirstWet.store(0,std::memory_order_release);gEndFrame.store(0,std::memory_order_release);
    gFreshUntil.store(0,std::memory_order_release);gArmDeadline.store(0,std::memory_order_release);
    gEnteredFinalWindow.store(false,std::memory_order_release);
    gReason=@"armed-whole-mix-transient-reverb";
    return @{@"accepted":@YES,@"scope":@"mixBus",@"sourceIsolationVerified":@NO,
        @"outputToken":@((uint64_t)(uintptr_t)output),@"routeToken":@(route),@"epoch":@(epoch),
        @"audioClientSampleRate":@(fmt.mSampleRate),@"currentOutputFrame":currentFrame,
        @"triggerStartFrame":triggerStart,@"endFrameExclusive":endFrame,@"decaySeconds":decay,@"wetGain":gain};
#endif
}

void SGAutoDJLiveTransientReverbSetFinalWindow(BOOL allowed) {
#if SG_DRIVER
    if(!gActive.load(std::memory_order_acquire))return;
    if(SGAudioEffectsIsRunning()){
        SGAutoDJLiveTransientReverbCancel(@"upstream-vitrine-dsp-became-active");return;
    }
    const uint64_t now=mach_absolute_time();
    const uint64_t hardDeadline=gArmDeadline.load(std::memory_order_acquire);
    if(allowed&&gEnteredFinalWindow.load(std::memory_order_acquire)&&hardDeadline&&now>hardDeadline){
        SGAutoDJLiveTransientReverbCancel(@"audition-window-timeout");return;
    }
    if(allowed){uint64_t delta=secondsToTicks(1.5);
        bool expected=false;
        if(gEnteredFinalWindow.compare_exchange_strong(expected,true,std::memory_order_acq_rel)){
            uint64_t maxDuration=secondsToTicks(kMaximumArmSeconds);
            if(maxDuration&&now<=UINT64_MAX-maxDuration)gArmDeadline.store(now+maxDuration,std::memory_order_release);
        }
        if(delta&&now<=UINT64_MAX-delta)gFreshUntil.store(now+delta,std::memory_order_release);
        gFinalWindow.store(true,std::memory_order_release);
    }else{gFreshUntil.store(0,std::memory_order_release);gFinalWindow.store(false,std::memory_order_release);}
#else
    (void)allowed;
#endif
}

NSDictionary *SGAutoDJLiveTransientReverbStatus(void) {
#if !SG_DRIVER
    return @{@"active":@NO,@"scope":@"mixBus",@"sourceIsolationVerified":@NO,
        @"reason":@"transient-reverb-driver-only",@"effectRenderVerified":@NO};
#else
    if(NSThread.isMainThread&&gActive.load(std::memory_order_acquire)&&
       gEnteredFinalWindow.load(std::memory_order_acquire)){
        const uint64_t deadline=gArmDeadline.load(std::memory_order_acquire);
        if(deadline&&mach_absolute_time()>deadline)SGAutoDJLiveTransientReverbCancel(@"audition-window-timeout");
    }
    if(NSThread.isMainThread&&gFinished.load(std::memory_order_acquire)&&!gResetPending)
        SGAutoDJLiveTransientReverbCancel(gReason);
    NSString *reason=gReason?:@"idle";
    switch(gTerminal.load(std::memory_order_acquire)){
        case kTerminalExpired:reason=@"audition-window-expired";break;
        case kTerminalContract:reason=@"audio-callback-contract-invalid";break;
        case kTerminalRejected:reason=@"dsp-callback-rejected";break;
        case kTerminalComplete:reason=@"diffuse-tail-complete";break;
        case kTerminalNoTransient:reason=@"no-suitable-transient-before-safe-end";break;
        default:break;
    }
    const BOOL captured=gFirstWet.load(std::memory_order_acquire)!=0;
    NSDictionary *window=captured&&gFrameIdentity?@{@"identity":gFrameIdentity,@"clock":@"music-output-local-frames",
        @"captureStart":@(gCaptureStart.load(std::memory_order_relaxed)),@"firstWet":@(gFirstWet.load(std::memory_order_relaxed)),
        @"endExclusive":@(gEndFrame.load(std::memory_order_relaxed))}:@{};
    return @{@"active":@(gActive.load(std::memory_order_acquire)),@"armed":@(gState.load(std::memory_order_acquire)==static_cast<uint8_t>(State::armed)),
        @"state":@(gState.load(std::memory_order_acquire)),@"finalWindow":@(gFinalWindow.load(std::memory_order_acquire)),
        @"finished":@(gFinished.load(std::memory_order_acquire)),@"captured":@(captured),@"renderedReverbFrames":@(gWetFrames.load(std::memory_order_acquire)),
        @"frameWindow":window,@"reason":reason,@"scope":@"mixBus",@"sourceIsolationVerified":@NO,
        @"timingBasis":@"exact-occurrence-presented-playback-duration",@"nativeOverlayWritten":@NO,
        @"callbackSamplesChanged":@(gWetFrames.load(std::memory_order_acquire)>0),@"audibilityVerified":@NO,
        @"binding":gBinding?:@{}};
#endif
}
