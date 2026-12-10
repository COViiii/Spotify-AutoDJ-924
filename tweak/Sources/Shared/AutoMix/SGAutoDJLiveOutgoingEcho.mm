#import "SGAutoDJLiveOutgoingEcho.h"
#import "Shared/Player/SpeedPitch.h"
#import <AVFoundation/AVFoundation.h>
#import <mach/mach_time.h>
#include "Core/SGAutoDJLiveOutgoingEcho.hpp"
#include <atomic>
#include <cmath>
#include <cstring>

using sg_autodj_live_outgoing_echo::Config;
using sg_autodj_live_outgoing_echo::kMaxRate;
using sg_autodj_live_outgoing_echo::Processor;
using sg_autodj_live_outgoing_echo::Proof;
using sg_autodj_live_outgoing_echo::State;
using sg_autodj_live_outgoing_echo::CallbackWindow;

enum : uint8_t { SGCallbackTerminalNone, SGCallbackFreshnessExpired,
    SGCallbackAudioContractInvalid, SGCallbackProcessorRejected, SGCallbackCompleted };

static Processor sg_liveOutgoingEcho;
static std::atomic_bool sg_liveEchoActive{false};
static std::atomic_bool sg_liveEchoDetectorWarmup{false};
static std::atomic_bool sg_liveEchoFinalWindow{false};
static std::atomic_bool sg_liveEchoRouteValid{true};
static std::atomic_bool sg_liveEchoFinished{false};
static std::atomic_bool sg_liveEchoCaptured{false};
static std::atomic_bool sg_liveEchoCompleted{false};
static std::atomic_bool sg_liveEchoExpired{false};
static std::atomic<uint8_t> sg_liveEchoCallbackTerminal{SGCallbackTerminalNone};
static std::atomic_uint_fast64_t sg_liveEchoWetFrames{0};
static std::atomic_uint_fast64_t sg_liveEchoFreshUntil{0};
static std::atomic_uint_fast64_t sg_liveEchoRouteGeneration{1};
// Output-local frame positions from the same callback that actually mixed the
// gesture. Retain their occurrence across promotion until the next arm.
static std::atomic_uint_fast64_t sg_echoExcerptFrame{0}, sg_echoFirstTapFrame{0}, sg_echoEndFrame{0};
static NSDictionary *sg_echoFrameIdentity;
static Config sg_liveEchoConfig{};
static NSDictionary *sg_liveEchoBinding;
static id sg_liveEchoRouteObserver;
static uint64_t sg_liveEchoGeneration;
static BOOL sg_liveEchoRegistered;
static BOOL sg_liveEchoResetPending;
static NSString *sg_liveEchoReason = @"idle";

static uint64_t sgSecondsToMachTicks(double seconds) {
    mach_timebase_info_data_t tb={0,0};mach_timebase_info(&tb);
    if(!tb.numer||!tb.denom||!std::isfinite(seconds)||seconds<=0)return 0;
    const double ticks=seconds*1e9*(double)tb.denom/(double)tb.numer;
    return std::isfinite(ticks)&&ticks>0&&ticks<(double)UINT64_MAX?(uint64_t)ticks:0;
}

static uint64_t sgRouteFingerprint(void) {
    AVAudioSessionRouteDescription *route=AVAudioSession.sharedInstance.currentRoute;
    if(!route)return 0;
    NSMutableArray<NSString *> *parts=[NSMutableArray array];
    for(AVAudioSessionPortDescription *port in route.inputs?:@[])
        [parts addObject:[NSString stringWithFormat:@"in:%@:%@",port.portType?:@"",port.UID?:@""]];
    for(AVAudioSessionPortDescription *port in route.outputs?:@[])
        [parts addObject:[NSString stringWithFormat:@"out:%@:%@",port.portType?:@"",port.UID?:@""]];
    if(!parts.count)return 0;
    NSString *text=[parts componentsJoinedByString:@"|"];
    const uint8_t *bytes=(const uint8_t *)text.UTF8String;
    uint64_t hash=UINT64_C(1469598103934665603);
    for(NSUInteger i=0;i<strlen((const char *)bytes);++i){hash^=bytes[i];hash*=UINT64_C(1099511628211);}
    return hash?:1;
}

uint64_t SGAutoDJLiveOutgoingEchoCurrentRouteToken(void) { return sgRouteFingerprint(); }

static void sgLiveEchoProcessor(AudioUnit output,uint64_t epoch,double sourceFrame,double sampleRate,
    UInt32 frames,BOOL audioActive,BOOL supported,AudioBufferList *data) {
    if(!sg_liveEchoActive.load(std::memory_order_acquire))return;
    const bool detectorWarmup=sg_liveEchoDetectorWarmup.load(std::memory_order_acquire);
    const bool finalWindow=sg_liveEchoFinalWindow.load(std::memory_order_acquire);
    const uint64_t deadline=sg_liveEchoFreshUntil.load(std::memory_order_acquire);
    const CallbackWindow window=sg_autodj_live_outgoing_echo::callbackWindow(
        true,detectorWarmup,finalWindow,deadline,mach_absolute_time());
    if(window==CallbackWindow::expired){
        sg_liveEchoExpired.store(true,std::memory_order_release);
        sg_liveEchoCallbackTerminal.store(SGCallbackFreshnessExpired,std::memory_order_release);
        sg_liveOutgoingEcho.cancel();sg_liveEchoActive.store(false,std::memory_order_release);
        sg_liveEchoFinished.store(true,std::memory_order_release);return;
    }
    if(!sg_liveEchoRouteValid.load(std::memory_order_acquire)||
       !audioActive||!supported||std::fabs(sampleRate-sg_liveEchoConfig.sampleRate)>.5||!data||data->mNumberBuffers!=2||!data->mBuffers[0].mData||
       !data->mBuffers[1].mData||data->mBuffers[0].mDataByteSize<frames*sizeof(float)||
       data->mBuffers[1].mDataByteSize<frames*sizeof(float)||!std::isfinite(sourceFrame)||sourceFrame<0||
       sourceFrame>static_cast<double>(UINT64_MAX)){
        sg_liveEchoCallbackTerminal.store(SGCallbackAudioContractInvalid,std::memory_order_release);
        sg_liveOutgoingEcho.cancel();sg_liveEchoActive.store(false,std::memory_order_release);
        sg_liveEchoFinished.store(true,std::memory_order_release);return;
    }
    const uint64_t route=sg_liveEchoConfig.routeToken;
    Proof proof{{sg_liveEchoConfig.occurrence.session,sg_liveEchoConfig.occurrence.pair},
        static_cast<uint64_t>((uintptr_t)output),route,epoch,true,
        true,audioActive,supported,YES,window==CallbackWindow::warmup||window==CallbackWindow::process,
        window==CallbackWindow::process};
    const uint64_t frame=static_cast<uint64_t>(std::llround(sourceFrame));
    if(!sg_liveOutgoingEcho.process(proof,frame,frames,(float *)data->mBuffers[0].mData,
        (float *)data->mBuffers[1].mData)){
        sg_liveEchoCallbackTerminal.store(SGCallbackProcessorRejected,std::memory_order_release);
        sg_liveEchoActive.store(false,std::memory_order_release);
        sg_liveEchoFinished.store(true,std::memory_order_release);return;
    }
    State state=sg_liveOutgoingEcho.state();
    if((state==State::captured||state==State::tail||state==State::complete)&&
       !sg_liveEchoCaptured.load(std::memory_order_relaxed)){
        sg_echoExcerptFrame.store(sg_liveOutgoingEcho.captureStartFrame(),std::memory_order_relaxed);
        sg_echoFirstTapFrame.store(sg_liveOutgoingEcho.firstWetFrame(),std::memory_order_relaxed);
        sg_echoEndFrame.store(sg_liveOutgoingEcho.tailEndFrame(),std::memory_order_relaxed);
        sg_liveEchoCaptured.store(true,std::memory_order_release);
    }
    sg_liveEchoWetFrames.store(sg_liveOutgoingEcho.wetFrames(),std::memory_order_release);
    if(state==State::complete||state==State::cancelled){
        if(state==State::complete){sg_liveEchoCompleted.store(true,std::memory_order_release);
            sg_liveEchoCallbackTerminal.store(SGCallbackCompleted,std::memory_order_release);}
        else sg_liveEchoCallbackTerminal.store(SGCallbackProcessorRejected,std::memory_order_release);
        sg_liveEchoActive.store(false,std::memory_order_release);
        sg_liveEchoFinished.store(true,std::memory_order_release);
    }
}

static void sgInstallRouteObserver(void) {
    if(sg_liveEchoRouteObserver)return;
    sg_liveEchoRouteObserver=[NSNotificationCenter.defaultCenter
        addObserverForName:AVAudioSessionRouteChangeNotification object:nil queue:nil
        usingBlock:^(NSNotification *note){
            (void)note;
            sg_liveEchoRouteGeneration.fetch_add(1,std::memory_order_acq_rel);
            sg_liveEchoRouteValid.store(false,std::memory_order_release);
            sg_liveEchoDetectorWarmup.store(false,std::memory_order_release);
            sg_liveEchoFinalWindow.store(false,std::memory_order_release);
            sg_liveEchoFreshUntil.store(0,std::memory_order_release);
            sg_liveEchoActive.store(false,std::memory_order_release);
            dispatch_async(dispatch_get_main_queue(),^{SGAutoDJLiveOutgoingEchoCancel(@"audio-route-changed");});
        }];
}

static void sgFinishResetAfterRenderQuiescence(uint64_t generation) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(.01*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        if(generation!=sg_liveEchoGeneration)return;
        if(sg_liveEchoRegistered){
            SGPlayerReplaceSourceWetProcessor(sgLiveEchoProcessor,NULL);
            sg_liveEchoRegistered=NO;
        }
        if(SGPlayerSourceWetProcessorReaders()!=0){sgFinishResetAfterRenderQuiescence(generation);return;}
        sg_liveOutgoingEcho.reset();sg_liveEchoResetPending=NO;
        if(!sg_liveEchoBinding)sg_liveEchoReason=sg_liveEchoReason?:@"cancelled";
    });
}

void SGAutoDJLiveOutgoingEchoCancel(NSString *reason) {
    if(!NSThread.isMainThread){dispatch_async(dispatch_get_main_queue(),^{SGAutoDJLiveOutgoingEchoCancel(reason);});return;}
    sg_liveEchoActive.store(false,std::memory_order_release);
    sg_liveEchoDetectorWarmup.store(false,std::memory_order_release);
    sg_liveEchoFinalWindow.store(false,std::memory_order_release);
    sg_liveEchoFreshUntil.store(0,std::memory_order_release);
    sg_liveEchoRouteValid.store(false,std::memory_order_release);
    sg_liveEchoBinding=nil;sg_liveEchoReason=[reason isKindOfClass:NSString.class]?([reason copy]):@"cancelled";
    if(!sg_liveEchoResetPending){sg_liveEchoResetPending=YES;++sg_liveEchoGeneration;
        sgFinishResetAfterRenderQuiescence(sg_liveEchoGeneration);}
}

NSDictionary *SGAutoDJLiveOutgoingEchoArm(NSDictionary *binding,NSString **error) {
    if(error)*error=nil;
    if(!NSThread.isMainThread){if(error)*error=@"main-thread-control-required";return nil;}
    if(sg_liveEchoResetPending||sg_liveEchoRegistered||SGPlayerSourceWetProcessorReaders()!=0){
        if(error)*error=@"wet-renderer-not-quiescent";return nil;
    }
    sgInstallRouteObserver();
    const uint64_t routeGeneration=sg_liveEchoRouteGeneration.load(std::memory_order_acquire);
    NSArray *identityKeys=@[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"nextURI",@"nextUID"];
    for(NSString *key in identityKeys){id value=binding[key];if(![value isKindOfClass:NSString.class]||![value length]||[value length]>1024){
        if(error)*error=@"exact-pair-identity-required";return nil;}}
    NSNumber *bpm=binding[@"bpmA"],*duration=binding[@"outgoingSourceSeconds"];
    uint64_t route=sgRouteFingerprint();AudioUnit output=SGPlayerMusicOutput();uint64_t epoch=SGPlayerSourceEpoch();
    AudioStreamBasicDescription clientFormat{};
    BOOL formatRead=SGPlayerMusicClientFormat(&clientFormat);
    const BOOL supportedClientFormat=formatRead&&clientFormat.mFormatID==kAudioFormatLinearPCM&&
        (clientFormat.mFormatFlags&kAudioFormatFlagIsFloat)&&
        (clientFormat.mFormatFlags&kAudioFormatFlagIsNonInterleaved)&&
        clientFormat.mChannelsPerFrame==2&&clientFormat.mBitsPerChannel==32&&
        clientFormat.mBytesPerFrame==sizeof(float)&&clientFormat.mBytesPerPacket==sizeof(float)&&
        clientFormat.mFramesPerPacket==1&&
        std::isfinite(clientFormat.mSampleRate)&&clientFormat.mSampleRate>=32000&&
        clientFormat.mSampleRate<=kMaxRate;
    NSDictionary *baseProof=[binding[@"nativeEchoBaseProof"]isKindOfClass:NSDictionary.class]?binding[@"nativeEchoBaseProof"]:nil;
    id nativeVariant=binding[@"nativeSelectedEffectVariant"];
    BOOL verifiedEchoSubstitution=[binding[@"nativeEchoSubstitutionVerified"]isEqual:@YES]&&
       [binding[@"nativeNoViableOverlap"]isEqual:@NO]&&
       [binding[@"nativeEchoSubstitutionRequested"]isEqual:@YES]&&
       SGAutoDJLiveEchoMatchesSelectedVariant(nativeVariant,binding[@"nativeRecipeEffectVariant"],
           binding[@"nativeRecipeConservativeOriginalFallback"])&&
       (([binding[@"nativeOverlayWritten"]isEqual:@NO] &&
         [binding[@"nativeEchoBaseProofKind"]isEqual:@"exact-active-trackinfo-complete-outgoing-metadata"]) ||
        ([binding[@"nativeOverlayWritten"]isEqual:@YES] &&
         [binding[@"nativeEchoBaseProofKind"]isEqual:@"exact-retained-outgoing-timing-without-echo"]))&&
       [baseProof[@"exactRouteVerified"]isEqual:@YES]&&
       [baseProof[@"completeOutgoingEffectMetadata"]isEqual:@YES]&&
       [baseProof[@"noEchoFamilyMetadata"]isEqual:@YES]&&
       [baseProof[@"baseTimingMatchesCandidate"]isEqual:@YES];
    BOOL localEchoAuthorized=[binding[@"nativeNoViableOverlap"]isEqual:@YES]||verifiedEchoSubstitution;
    if(![binding[@"automaticOptIn"]isEqual:@YES]||![binding[@"exactRecommendationPair"]isEqual:@YES]||
       !localEchoAuthorized||![binding[@"routeVerified"]isEqual:@YES]||
       ![binding[@"sourceDurationProofFresh"]isEqual:@YES]||!bpm||!duration||!isfinite(bpm.doubleValue)||
       bpm.doubleValue<40||bpm.doubleValue>240||!isfinite(duration.doubleValue)||duration.doubleValue<=0||
       !route||!output||!epoch||!supportedClientFormat||output!=SGPlayerMusicOutput()||epoch!=SGPlayerSourceEpoch()){
        if(error)*error=supportedClientFormat?@"opt-in-pair-route-tempo-or-source-bound-unverified":@"music-output-planar-float-stereo-format-unverified";
        return nil;
    }
    if(!SGPlayerReplaceSourceWetProcessor(NULL,sgLiveEchoProcessor)){
        if(error)*error=@"wet-renderer-slot-owned-by-another-processor";return nil;
    }
    sg_liveEchoRegistered=YES;
    const uint64_t token=++sg_liveEchoGeneration;
    // The wet callback receives the mixer's client rate, which can differ from
    // AVAudioSession's route/hardware rate. Configure against the same source
    // format that SpeedPitch passes to the render callback.
    const double sampleRate=clientFormat.mSampleRate;
    Config config{{token,token},static_cast<uint64_t>((uintptr_t)output),route,epoch,sampleRate,bpm.doubleValue,
        true,true,localEchoAuthorized,true};
    if(!sg_liveOutgoingEcho.arm(config)){
        SGPlayerReplaceSourceWetProcessor(sgLiveEchoProcessor,NULL);sg_liveEchoRegistered=NO;
        sg_liveOutgoingEcho.reset();
        if(error)*error=@"live-echo-dsp-bounds-rejected";return nil;
    }
    if(routeGeneration!=sg_liveEchoRouteGeneration.load(std::memory_order_acquire)||route!=sgRouteFingerprint()){
        SGPlayerReplaceSourceWetProcessor(sgLiveEchoProcessor,NULL);sg_liveEchoRegistered=NO;
        sg_liveOutgoingEcho.reset();if(error)*error=@"audio-route-changed-during-arm";return nil;
    }
    sg_liveEchoConfig=config;
    NSMutableDictionary *diagnosticBinding=[binding mutableCopy];
    diagnosticBinding[@"audioClientSampleRate"]=@(clientFormat.mSampleRate);
    diagnosticBinding[@"audioClientChannels"]=@(clientFormat.mChannelsPerFrame);
    diagnosticBinding[@"audioClientFormatFlags"]=@(clientFormat.mFormatFlags);
    sg_liveEchoBinding=[diagnosticBinding copy];sg_liveEchoRouteValid.store(true,std::memory_order_release);
    sg_liveEchoDetectorWarmup.store(false,std::memory_order_release);
    sg_liveEchoFinalWindow.store(false,std::memory_order_release);
    sg_liveEchoFinished.store(false,std::memory_order_release);
    sg_liveEchoCaptured.store(false,std::memory_order_release);sg_liveEchoWetFrames.store(0,std::memory_order_release);
    sg_liveEchoCompleted.store(false,std::memory_order_release);sg_liveEchoExpired.store(false,std::memory_order_release);
    sg_liveEchoCallbackTerminal.store(SGCallbackTerminalNone,std::memory_order_release);
    sg_liveEchoFreshUntil.store(0,std::memory_order_release);
    sg_echoFrameIdentity=@{@"playbackID":binding[@"playbackID"],@"sessionID":binding[@"sessionID"],
        @"contextURI":binding[@"contextURI"],@"controlRevision":binding[@"controlRevision"]?:NSNull.null,
        @"outgoingURI":binding[@"uri"],@"incomingURI":binding[@"nextURI"],
        @"outgoingUID":binding[@"uid"],@"incomingUID":binding[@"nextUID"],
        @"outputEpoch":@(epoch),@"sampleRate":@(sampleRate)};
    sg_liveEchoReason=@"armed-waiting-for-final-window";
    sg_liveEchoRouteValid.store(true,std::memory_order_release);
    sg_liveEchoDetectorWarmup.store(false,std::memory_order_release);
    sg_liveEchoActive.store(true,std::memory_order_release);
    if(routeGeneration!=sg_liveEchoRouteGeneration.load(std::memory_order_acquire)){
        sg_liveEchoRouteValid.store(false,std::memory_order_release);sg_liveEchoActive.store(false,std::memory_order_release);
        SGPlayerReplaceSourceWetProcessor(sgLiveEchoProcessor,NULL);sg_liveEchoRegistered=NO;
        sg_liveOutgoingEcho.reset();if(error)*error=@"audio-route-changed-during-arm";return nil;
    }
    return @{ @"accepted":@YES,@"pairIdentity":binding[@"playbackID"],
        @"bpmA":bpm,@"sourceSeconds":duration,@"routeToken":@(route),@"epoch":@(epoch),
        @"audioClientSampleRate":@(clientFormat.mSampleRate),
        @"audioClientChannels":@(clientFormat.mChannelsPerFrame),
        @"audioClientFormatFlags":@(clientFormat.mFormatFlags) };
}

void SGAutoDJLiveOutgoingEchoSetFinalWindow(BOOL allowed) {
    SGAutoDJLiveOutgoingEchoSetWindows(allowed,allowed);
}

void SGAutoDJLiveOutgoingEchoSetWindows(BOOL detectorWarmup,BOOL captureEligible) {
    if(!sg_liveEchoActive.load(std::memory_order_acquire))return;
    if(captureEligible)detectorWarmup=YES;
    sg_liveEchoDetectorWarmup.store(detectorWarmup,std::memory_order_release);
    sg_liveEchoFinalWindow.store(captureEligible,std::memory_order_release);
    if(detectorWarmup||captureEligible){
        const uint64_t now=mach_absolute_time(),delta=sgSecondsToMachTicks(1.5);
        if(delta&&now<=UINT64_MAX-delta)sg_liveEchoFreshUntil.store(now+delta,std::memory_order_release);
    }else sg_liveEchoFreshUntil.store(0,std::memory_order_release);
}

NSDictionary *SGAutoDJLiveOutgoingEchoStatus(void) {
    NSString *reason=sg_liveEchoReason?:@"idle";
    switch(sg_liveEchoCallbackTerminal.load(std::memory_order_acquire)){
        case SGCallbackFreshnessExpired:reason=@"final-window-freshness-expired";break;
        case SGCallbackAudioContractInvalid:reason=@"audio-callback-contract-invalid";break;
        case SGCallbackProcessorRejected:reason=@"dsp-callback-rejected";break;
        case SGCallbackCompleted:reason=@"gesture-completed";break;
        default:break;
    }
    BOOL captured=sg_liveEchoCaptured.load(std::memory_order_acquire);
    NSDictionary *frameWindow=captured&&sg_echoFrameIdentity?@{
        @"identity":sg_echoFrameIdentity,@"clock":@"music-output-local-frames",
        @"excerptStart":@(sg_echoExcerptFrame.load(std::memory_order_relaxed)),
        @"scheduledFirstTap":@(sg_echoFirstTapFrame.load(std::memory_order_relaxed)),
        @"scheduledEndExclusive":@(sg_echoEndFrame.load(std::memory_order_relaxed))}:@{};
    return @{ @"active":@(sg_liveEchoActive.load(std::memory_order_acquire)),
        @"frameWindow":frameWindow,
        @"detectorWarmup":@(sg_liveEchoDetectorWarmup.load(std::memory_order_acquire)),
        @"finalWindow":@(sg_liveEchoFinalWindow.load(std::memory_order_acquire)),
        @"finished":@(sg_liveEchoFinished.load(std::memory_order_acquire)),
        @"captured":@(captured),
        @"renderedTapFrames":@(sg_liveEchoWetFrames.load(std::memory_order_acquire)),
        @"completed":@(sg_liveEchoCompleted.load(std::memory_order_acquire)),
        @"expired":@(sg_liveEchoExpired.load(std::memory_order_acquire)),
        @"reason":reason,@"binding":sg_liveEchoBinding?:@{} };
}
