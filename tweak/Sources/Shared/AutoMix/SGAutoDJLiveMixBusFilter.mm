#import "SGAutoDJLiveMixBusFilter.h"
#import "SGAutoDJLiveOutgoingEcho.h"
#import <AVFoundation/AVFoundation.h>
#import <mach/mach_time.h>
#include "Core/SGAutoDJMixBusFilter.hpp"
#include <atomic>
#include <cmath>
#include <cstring>

using sg_autodj_mix_bus_filter::Config;
using sg_autodj_mix_bus_filter::Processor;
using MixBusFilterStyle = sg_autodj_mix_bus_filter::Style;
using sg_autodj_mix_bus_filter::State;

enum : uint8_t { kLifeIdle, kLifeArming, kLifeActive, kLifeCancel };
#if SG_DRIVER
static Processor gMixBusProcessor;
#endif
static std::atomic<uint8_t> gLife{kLifeIdle};
#if SG_DRIVER
static std::atomic<uint32_t> gReaders{0};
#endif
static std::atomic<bool> gRouteValid{true};
static std::atomic<uint64_t> gFrame{0},gEpoch{0},gWetFrames{0};
#if SG_DRIVER
static std::atomic<uint64_t> gRoute{0},gOccurrence{0};
#endif
static std::atomic<uint64_t> gOutput{0};
static std::atomic<uint64_t> gHost{0},gRateBits{0},gSampleTimeBits{0};
static std::atomic_bool gClockValid{false};
#if SG_DRIVER
static std::atomic<uint32_t> gClockContinuousCallbacks{0};
#endif
static std::atomic<uint8_t> gReasonCode{0};
#if SG_DRIVER
static uint64_t gRenderExpectedSampleTime=0;
static bool gRenderSampleTimeSet=false;
static id gRouteObserver;
#endif
static NSDictionary *gBinding;
static NSString *gReason=@"idle";
#if SG_DRIVER
static std::atomic_bool gCancelRequested{false};

static void storeDouble(std::atomic<uint64_t>& slot,double value) {
    uint64_t bits=0;std::memcpy(&bits,&value,sizeof(bits));slot.store(bits,std::memory_order_release);
}
#endif
static double loadDouble(const std::atomic<uint64_t>& slot) {
    uint64_t bits=slot.load(std::memory_order_acquire);double value=0;std::memcpy(&value,&bits,sizeof(value));return value;
}
#if SG_DRIVER
static uint64_t hashOccurrence(NSDictionary *binding) {
    NSArray *keys=@[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"nextURI",@"nextUID",@"controlRevision"];
    NSMutableString *text=[NSMutableString string];
    for(NSString *key in keys){id value=binding[key];if(![value respondsToSelector:@selector(stringValue)]&&![value isKindOfClass:NSString.class])return 0;
        [text appendFormat:@"%@\x1f",[value isKindOfClass:NSString.class]?value:[value stringValue]];}
    const uint8_t *bytes=(const uint8_t *)text.UTF8String;uint64_t hash=UINT64_C(1469598103934665603);
    for(NSUInteger i=0;i<strlen((const char *)bytes);++i){hash^=bytes[i];hash*=UINT64_C(1099511628211);}return hash?:1;
}
static void installObserver(void) {
    if(gRouteObserver)return;
    gRouteObserver=[NSNotificationCenter.defaultCenter addObserverForName:AVAudioSessionRouteChangeNotification
        object:nil queue:nil usingBlock:^(NSNotification *note){(void)note;gRouteValid.store(false,std::memory_order_release);
            gClockValid.store(false,std::memory_order_release);gClockContinuousCallbacks.store(0,std::memory_order_release);
            gCancelRequested.store(true,std::memory_order_release);gLife.store(kLifeCancel,std::memory_order_release);}];
}
#endif

NSDictionary *SGAutoDJLiveMixBusFilterClock(void) {
    const uint64_t route=SGAutoDJLiveOutgoingEchoCurrentRouteToken();
    const uint64_t epoch=gEpoch.load(std::memory_order_acquire);
    const uint64_t output=gOutput.load(std::memory_order_acquire);
    const uint64_t frame=gFrame.load(std::memory_order_acquire);
    const double rate=loadDouble(gRateBits),sampleTime=loadDouble(gSampleTimeBits);
    const uint64_t host=gHost.load(std::memory_order_acquire);
    BOOL valid=gClockValid.load(std::memory_order_acquire)&&route&&epoch&&frame&&host&&
        std::isfinite(rate)&&rate>=sg_autodj_mix_bus_filter::kMinRate&&
        rate<=sg_autodj_mix_bus_filter::kMaxRate&&std::isfinite(sampleTime);
    return @{@"valid":@(valid),@"frame":@(frame),@"epoch":@(epoch),@"routeToken":@(route),@"outputToken":@(output),
        @"sampleRate":@(rate),@"sampleTime":@(sampleTime),@"hostTicks":@(host),
        @"routeStable":@(gRouteValid.load(std::memory_order_acquire))};
}

NSDictionary *SGAutoDJLiveMixBusFilterArm(NSDictionary *b,NSString **error) {
#if !SG_DRIVER
    (void)b;if(error)*error=@"mixbus-filter-driver-only";return nil;
#else
    if(error)*error=nil;
    if(!NSThread.isMainThread){if(error)*error=@"main-thread-control-required";return nil;}
    if(![b[@"driverOptIn"]isEqual:@YES]||![b[@"wholeMixScope"]isEqual:@YES]||
       ![b[@"exactPair"]isEqual:@YES]||![b[@"presentedClockStable"]isEqual:@YES]||
       ![b[@"routeVerified"]isEqual:@YES]||![b[@"incomingNotYetExpected"]isEqual:@YES]||
       ![b[@"noNativeFilterApplied"]isEqual:@YES]||![b[@"nativeOverlayWritten"]isEqual:@NO]||
       ![b[@"tempoDriftVerified"]isEqual:@YES]){
        if(error)*error=@"mixbus-audition-admission-proof-missing";return nil;
    }
    NSArray *identity=@[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"nextURI",@"nextUID"];
    for(NSString *key in identity)if(![b[key]isKindOfClass:NSString.class]||![b[key]length]){
        if(error)*error=@"exact-pair-identity-required";return nil;}
    if(gReaders.load(std::memory_order_acquire)!=0){if(error)*error=@"mixbus-render-not-quiescent";return nil;}
    uint8_t expected=kLifeIdle;
    if(!gLife.compare_exchange_strong(expected,kLifeArming,std::memory_order_acq_rel)){
        if(error)*error=@"mixbus-filter-slot-busy";return nil;}
    NSDictionary *clock=SGAutoDJLiveMixBusFilterClock();
    const uint64_t route=[clock[@"routeToken"]unsignedLongLongValue],epoch=[clock[@"epoch"]unsignedLongLongValue];
    const uint64_t output=[clock[@"outputToken"]unsignedLongLongValue];
    const uint64_t occurrence=hashOccurrence(b),currentFrame=[clock[@"frame"]unsignedLongLongValue];
    const uint64_t currentHostTicks=[clock[@"hostTicks"]unsignedLongLongValue];
    NSNumber *start=b[@"startFrame"],*end=b[@"endFrame"],*bpm=b[@"bpm"],*drift=b[@"tempoDriftBeats"];
    double rate=[clock[@"sampleRate"]doubleValue];
    NSString *filterStyle=[b[@"filterStyle"]isKindOfClass:NSString.class]?b[@"filterStyle"]:@"open-sweep";
    const BOOL underwater=[filterStyle isEqual:@"underwater-low-pass"];
    if(!underwater&&![filterStyle isEqual:@"open-sweep"]){
        gLife.store(kLifeIdle,std::memory_order_release);if(error)*error=@"mixbus-filter-style-unsupported";return nil;}
    NSDictionary *outgoingOnly=b[@"outgoingOnlyIntervalProof"];
    NSNumber *boundaryFrame=outgoingOnly[@"outgoingOnlyBoundaryFrame"];
    NSNumber *incomingEarliestFrame=outgoingOnly[@"incomingEarliestFrame"];
    const uint64_t proofVerifiedTicks=[outgoingOnly[@"verifiedAtHostTicks"]unsignedLongLongValue];
    const uint64_t proofExpiresTicks=[outgoingOnly[@"expiresAtHostTicks"]unsignedLongLongValue];
    mach_timebase_info_data_t proofTimebase={0,0};mach_timebase_info(&proofTimebase);
    const double proofAgeSeconds=proofTimebase.denom&&currentHostTicks>=proofVerifiedTicks
        ?(double)(currentHostTicks-proofVerifiedTicks)*(double)proofTimebase.numer/(double)proofTimebase.denom/1e9:INFINITY;
    const double proofLifetimeSeconds=proofTimebase.denom&&proofExpiresTicks>=proofVerifiedTicks
        ?(double)(proofExpiresTicks-proofVerifiedTicks)*(double)proofTimebase.numer/(double)proofTimebase.denom/1e9:INFINITY;
    const BOOL outgoingOnlyVerified=underwater&&[outgoingOnly[@"verified"]isEqual:@YES]&&
        [outgoingOnly[@"verificationMethod"]isEqual:@"same-occurrence-native-usb-frame-map"]&&
        [outgoingOnly[@"pairOccurrence"]isEqual:b[@"pairOccurrence"]]&&
        [outgoingOnly[@"outgoingURI"]isEqual:b[@"uri"]]&&[outgoingOnly[@"outgoingUID"]isEqual:b[@"uid"]]&&
        [outgoingOnly[@"incomingURI"]isEqual:b[@"nextURI"]]&&[outgoingOnly[@"incomingUID"]isEqual:b[@"nextUID"]]&&
        [outgoingOnly[@"epoch"]unsignedLongLongValue]==epoch&&
        [outgoingOnly[@"routeToken"]unsignedLongLongValue]==route&&
        [outgoingOnly[@"outputToken"]unsignedLongLongValue]==output&&boundaryFrame&&incomingEarliestFrame&&
        proofAgeSeconds>=0&&proofAgeSeconds<=.75&&proofExpiresTicks>currentHostTicks&&
        proofLifetimeSeconds>0&&proofLifetimeSeconds<=1.0;
    const BOOL timing=![clock[@"valid"]isEqual:@NO]&&[clock[@"valid"]isEqual:@YES]&&
        [clock[@"routeStable"]isEqual:@YES]&&route&&epoch&&occurrence&&start&&end&&bpm&&drift&&
        start.unsignedLongLongValue>currentFrame&&end.unsignedLongLongValue>start.unsignedLongLongValue&&
        std::isfinite(rate)&&std::isfinite(bpm.doubleValue)&&std::isfinite(drift.doubleValue)&&
        std::fabs(drift.doubleValue)<=.10&&std::fabs([b[@"sampleRate"]doubleValue]-rate)<.5&&
        [b[@"epoch"]unsignedLongLongValue]==epoch&&[b[@"routeToken"]unsignedLongLongValue]==route&&
        [b[@"outputToken"]unsignedLongLongValue]==output&&
        (!underwater||(outgoingOnlyVerified&&end.unsignedLongLongValue<=boundaryFrame.unsignedLongLongValue&&
            end.unsignedLongLongValue<=incomingEarliestFrame.unsignedLongLongValue));
    if(!timing||!gRouteValid.load(std::memory_order_acquire)){
        gLife.store(kLifeIdle,std::memory_order_release);if(error)*error=@"mixbus-clock-route-or-frame-window-invalid";return nil;}
    Config config{epoch,route,occurrence,output,start.unsignedLongLongValue,end.unsignedLongLongValue,
        rate,bpm.doubleValue,true,true};
    config.style=underwater?MixBusFilterStyle::underwaterLowPass:MixBusFilterStyle::openSweep;
    if(underwater){config.outgoingOnlyIntervalVerified=outgoingOnlyVerified;
        config.outgoingOnlyProofOccurrence=occurrence;
        config.outgoingOnlyBoundaryFrame=boundaryFrame.unsignedLongLongValue;
        config.incomingEarliestFrame=incomingEarliestFrame.unsignedLongLongValue;}
    gMixBusProcessor.reset();
    if(!gMixBusProcessor.arm(config)){gLife.store(kLifeIdle,std::memory_order_release);
        if(error)*error=@"mixbus-dsp-bounds-rejected";return nil;}
    gEpoch.store(epoch,std::memory_order_release);gRoute.store(route,std::memory_order_release);
    gOccurrence.store(occurrence,std::memory_order_release);gWetFrames.store(0,std::memory_order_release);
    gCancelRequested.store(false,std::memory_order_release);gRouteValid.store(true,std::memory_order_release);
    gReasonCode.store(0,std::memory_order_release);
    gBinding=[b copy];gReason=underwater?@"armed-underwater-outgoing-only-filter":@"armed-whole-mix-filter";
    installObserver();
    gLife.store(kLifeActive,std::memory_order_release);
    return @{@"accepted":@YES,@"scope":@"mixBus",@"filterStyle":filterStyle,@"epoch":@(epoch),@"routeToken":@(route),@"outputToken":@(output),
        @"occurrenceToken":@(occurrence),@"startFrame":start,@"endFrame":end,@"sampleRate":@(rate),
        @"outgoingOnlyBoundaryFrame":underwater?boundaryFrame:@0,
        @"incomingEarliestFrame":underwater?incomingEarliestFrame:@0};
#endif
}

void SGAutoDJLiveMixBusFilterCancel(NSString *reason) {
#if SG_DRIVER
    gReason=[reason isKindOfClass:NSString.class]?[reason copy]:@"cancelled";
    gCancelRequested.store(true,std::memory_order_release);gLife.store(kLifeCancel,std::memory_order_release);
#else
    (void)reason;
#endif
}

void SGAutoDJLiveMixBusFilterRender(AudioUnit output,uint64_t epoch,double sampleTime,double sampleRate,uint64_t hostTicks,
    BOOL upstreamVitrineDSPActive,UInt32 frames,UInt32 formatFlags,UInt32 channels,UInt32 bytes,
    AudioUnitRenderActionFlags *flags,AudioBufferList *data) {
#if SG_DRIVER
    gReaders.fetch_add(1,std::memory_order_acq_rel);
    const uint64_t outputToken=(uint64_t)(uintptr_t)output;
    uint64_t priorOutput=gOutput.exchange(outputToken,std::memory_order_acq_rel);
    if(priorOutput&&priorOutput!=outputToken){gFrame.store(0,std::memory_order_release);gClockValid.store(false,std::memory_order_release);
        gClockContinuousCallbacks.store(0,std::memory_order_release);
        if(gLife.load(std::memory_order_acquire)==kLifeActive)gCancelRequested.store(true,std::memory_order_release);}
    uint64_t currentEpoch=gEpoch.load(std::memory_order_acquire);
    if(!currentEpoch||currentEpoch!=epoch){
        if(gLife.load(std::memory_order_acquire)==kLifeActive)gCancelRequested.store(true,std::memory_order_release);
        gFrame.store(0,std::memory_order_release);gEpoch.store(epoch,std::memory_order_release);
        gRenderSampleTimeSet=false;gClockContinuousCallbacks.store(0,std::memory_order_release);gClockValid.store(false,std::memory_order_release);
    }
    const uint64_t frame=gFrame.fetch_add(frames,std::memory_order_acq_rel);
    const bool sampleValid=std::isfinite(sampleTime)&&sampleTime>=0&&std::isfinite(sampleRate)&&sampleRate>=32000;
    if(sampleValid&&gRenderSampleTimeSet&&std::fabs(sampleTime-static_cast<double>(gRenderExpectedSampleTime))>1.5){
        gClockContinuousCallbacks.store(0,std::memory_order_release);
        gClockValid.store(false,std::memory_order_release);
        if(gLife.load(std::memory_order_acquire)==kLifeActive)gCancelRequested.store(true,std::memory_order_release);
    }
    const bool sampleContinuous=sampleValid&&gRenderSampleTimeSet&&
        std::fabs(sampleTime-static_cast<double>(gRenderExpectedSampleTime))<=1.5;
    if(sampleValid){gRenderExpectedSampleTime=static_cast<uint64_t>(std::llround(sampleTime))+frames;gRenderSampleTimeSet=true;}
    else {gRenderSampleTimeSet=false;gClockContinuousCallbacks.store(0,std::memory_order_release);gClockValid.store(false,std::memory_order_release);}
    if(sampleValid&&gRouteValid.load(std::memory_order_acquire)){
        uint32_t continuous=sampleContinuous?gClockContinuousCallbacks.fetch_add(1,std::memory_order_acq_rel)+1:1;
        if(!sampleContinuous)gClockContinuousCallbacks.store(1,std::memory_order_release);
        gClockValid.store(continuous>=2,std::memory_order_release);storeDouble(gRateBits,sampleRate);
        storeDouble(gSampleTimeBits,sampleTime);gHost.store(hostTicks,std::memory_order_release);
    }
    uint8_t life=gLife.load(std::memory_order_acquire);
    if(upstreamVitrineDSPActive&&life==kLifeActive){
        gReasonCode.store(4,std::memory_order_release);gMixBusProcessor.cancel();
        gLife.store(kLifeIdle,std::memory_order_release);life=kLifeIdle;
    }
    if(life==kLifeCancel||gCancelRequested.exchange(false,std::memory_order_acq_rel)){
        gMixBusProcessor.cancel();gLife.store(kLifeIdle,std::memory_order_release);life=kLifeIdle;
    }
    if(life==kLifeActive){
        const bool planar=(formatFlags&kAudioFormatFlagIsFloat)&&(formatFlags&kAudioFormatFlagIsNonInterleaved)&&
            channels==2&&bytes==sizeof(float)&&data&&data->mNumberBuffers==2&&
            data->mBuffers[0].mData&&data->mBuffers[1].mData&&
            data->mBuffers[0].mDataByteSize>=frames*sizeof(float)&&data->mBuffers[1].mDataByteSize>=frames*sizeof(float);
        const bool active=flags&&!(*flags&kAudioUnitRenderAction_OutputIsSilence);
        if(!gRouteValid.load(std::memory_order_acquire)||
           !gMixBusProcessor.process(epoch,gRoute.load(std::memory_order_acquire),
                gOccurrence.load(std::memory_order_acquire),outputToken,frame,frames,sampleRate,planar,active,
                planar?(float *)data->mBuffers[0].mData:nullptr,planar?(float *)data->mBuffers[1].mData:nullptr)){
            gReasonCode.store(3,std::memory_order_release);
            gMixBusProcessor.cancel();gLife.store(kLifeIdle,std::memory_order_release);
        }else if(gMixBusProcessor.state()==State::complete){
            gWetFrames.store(gMixBusProcessor.wetFrames(),std::memory_order_release);
            gReasonCode.store(2,std::memory_order_release);gLife.store(kLifeIdle,std::memory_order_release);
            if(flags)*flags&=~kAudioUnitRenderAction_OutputIsSilence;
        }else gWetFrames.store(gMixBusProcessor.wetFrames(),std::memory_order_release);
    }
    gReaders.fetch_sub(1,std::memory_order_release);
#else
    (void)output;(void)epoch;(void)sampleTime;(void)sampleRate;(void)hostTicks;(void)upstreamVitrineDSPActive;(void)frames;(void)formatFlags;
    (void)channels;(void)bytes;(void)flags;(void)data;
#endif
}

NSDictionary *SGAutoDJLiveMixBusFilterStatus(void) {
    const uint8_t life=gLife.load(std::memory_order_acquire);
    const uint8_t code=gReasonCode.load(std::memory_order_acquire);
    NSString *reason=code==1?@"cancelled":(code==2?@"mixbus-filter-complete":
        (code==3?@"mixbus-render-continuity-or-format-failed":
        (code==4?@"upstream-vitrine-dsp-became-active":(gReason?:@"idle"))));
    return @{@"active":@(life==kLifeActive||life==kLifeArming),@"scope":@"mixBus",
        @"filterStyle":gBinding[@"filterStyle"]?:@"open-sweep",
        @"renderedFrames":@(gWetFrames.load(std::memory_order_acquire)),@"reason":reason,
        @"binding":gBinding?:@{},@"routeStable":@(gRouteValid.load(std::memory_order_acquire))};
}
