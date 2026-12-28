#if SG_DRIVER
#import "SGAutoDJEchoTrial.h"
#import "SGAutoDJEchoTrialDSP.h"
#import "SGAutoDJEchoTrialLease.h"
#import "StreamingAutoDJ.h"
#import "Shared/Player/SpeedPitch.h"
#import <AVFAudio/AVFAudio.h>
#import <AudioToolbox/AudioToolbox.h>
#import <mach/mach_time.h>
#import <stdatomic.h>
#import <math.h>

enum { kTrialIdle=0, kTrialWaitingAnchor=1, kTrialWaitingArm=2, kTrialSearching=3,
       kTrialTail=4, kTrialComplete=5, kTrialCancelled=6 };
enum { kCancelNone=0, kCancelManual=1, kCancelRoute=2, kCancelPair=3, kCancelOutput=4,
       kCancelEpoch=5, kCancelFrame=6, kCancelInactive=7, kCancelFormat=8,
       kCancelWindowPassed=9, kCancelDeadline=10, kCancelDSP=11 };

typedef struct {
    atomic_bool anchorReady, armed, wetRequested;
    atomic_int lifecycle; // 0 idle, 1 active, 2 terminal
    atomic_uint_fast64_t generation;
    atomic_int cancelReason;
    atomic_uint_fast64_t epoch;
    atomic_uintptr_t output;
    atomic_uint_fast64_t anchorHost;
    atomic_uint_fast64_t currentFrame, expectedFrame, firstSearchFrame, lastSearchFrame;
    atomic_uint_fast64_t callbacks, frames, invalidCallbacks;
    atomic_uint_fast64_t pendingEpoch;
    atomic_bool awaitPromotion, promotionAuthorized;
    _Atomic(double) rate, anchorFrame;
} SGTrialLease;

static SGTrialLease gTrial = { .anchorReady=false, .armed=false,
    .wetRequested=false, .lifecycle=0,.generation=0,.cancelReason=kCancelNone, .epoch=0, .output=0, .anchorHost=0,
    .currentFrame=0, .expectedFrame=0, .firstSearchFrame=0,.lastSearchFrame=0,
    .callbacks=0, .frames=0, .invalidCallbacks=0,
    .pendingEpoch=0, .awaitPromotion=false, .promotionAuthorized=false,.rate=0, .anchorFrame=0 };
static dispatch_source_t gPoll;
static dispatch_source_t gQuiescencePoll;
static BOOL gStopping;
static int gStopReason;
static id gRouteObserver;
static NSDictionary *gBinding;
static float gBins64[64];
static NSString *gRouteSignature;
static double gSourceSeconds, gWidthSeconds, gBPM, gThreshold, gPositionAtArm;
static uint64_t gArmHost;
static uint64_t gInitialEpoch;
static double gTrialStartUptime;
static uint64_t gExpectedEpoch;
static NSDictionary *gPromotionIdentity;
static NSString *gTargetSide=@"outgoing";
static BOOL gWet;
static int gPhase=kTrialIdle;
static NSMutableDictionary *gLastResult;
static double gSecondsPerTick;
static atomic_flag gTrialCallbackBusy=ATOMIC_FLAG_INIT;

static NSString *sgText(id x){return [x isKindOfClass:NSString.class]?x:@"";}
static NSString *sgRoute(void){
    AVAudioSessionRouteDescription *route=AVAudioSession.sharedInstance.currentRoute;
    NSMutableArray *parts=[NSMutableArray array];
    for(AVAudioSessionPortDescription *p in route.outputs)
        [parts addObject:[NSString stringWithFormat:@"%@|%@",p.portType?:@"",p.UID?:@""]];
    return [parts componentsJoinedByString:@";"];
}
static NSString *sgCancelName(int reason){
    switch(reason){case kCancelManual:return @"manual";case kCancelRoute:return @"route-changed";
    case kCancelPair:return @"occurrence-or-admission-changed";case kCancelOutput:return @"output-changed";
    case kCancelEpoch:return @"source-epoch-changed";case kCancelFrame:return @"source-frame-discontinuity";
    case kCancelInactive:return @"audio-inactive";case kCancelFormat:return @"unsupported-format";
    case kCancelWindowPassed:return @"source-time-window-already-passed";case kCancelDeadline:return @"bounded-window-expired";
    case kCancelDSP:return @"recognizer-cancelled";default:return @"none";}
}
static void sgRequestCancel(int reason){
    SGTrialLeaseCancel(&gTrial.lifecycle,&gTrial.cancelReason,reason);
}

// Audio-thread only. SpeedPitch invokes this only on the music output, after
// source replacement and before downstream stages. No Objective-C, allocation,
// waits, or non-atomic state access is permitted here.
static void sgWetCallback(AudioUnit output,uint64_t epoch,double sourceFrame,double sampleRate,
                          UInt32 frames,BOOL audioActive,BOOL supportedFormat,AudioBufferList *data){
    uint64_t generation=atomic_load_explicit(&gTrial.generation,memory_order_acquire);
    if(atomic_load_explicit(&gTrial.lifecycle,memory_order_acquire)!=1)return;
#define SG_TRIAL_CALLBACK_RETURN do { atomic_flag_clear_explicit(&gTrialCallbackBusy,memory_order_release); return; } while(0)
    if(atomic_flag_test_and_set_explicit(&gTrialCallbackBusy,memory_order_acquire)){sgRequestCancel(kCancelFrame);return;}
    if(generation!=atomic_load_explicit(&gTrial.generation,memory_order_acquire)||
       atomic_load_explicit(&gTrial.lifecycle,memory_order_acquire)!=1){SG_TRIAL_CALLBACK_RETURN;}
    if(!audioActive){sgRequestCancel(kCancelInactive);SG_TRIAL_CALLBACK_RETURN;}
    if(!supportedFormat || !data || data->mNumberBuffers!=2 || !frames || frames>8192 ||
       !data->mBuffers[0].mData || !data->mBuffers[1].mData ||
       data->mBuffers[0].mNumberChannels!=1 || data->mBuffers[1].mNumberChannels!=1 ||
       data->mBuffers[0].mDataByteSize<(size_t)frames*sizeof(float) ||
       data->mBuffers[1].mDataByteSize<(size_t)frames*sizeof(float)){
        atomic_fetch_add_explicit(&gTrial.invalidCallbacks,1,memory_order_relaxed);sgRequestCancel(kCancelFormat);SG_TRIAL_CALLBACK_RETURN;
    }
    if((uintptr_t)output!=atomic_load_explicit(&gTrial.output,memory_order_relaxed)){
        sgRequestCancel(kCancelOutput);SG_TRIAL_CALLBACK_RETURN;
    }
    if(!epoch){sgRequestCancel(kCancelEpoch);SG_TRIAL_CALLBACK_RETURN;}
    if(!isfinite(sourceFrame)||sourceFrame<0||fabs(sourceFrame-nearbyint(sourceFrame))>.5||
       !isfinite(sampleRate)||sampleRate<8000||sampleRate>96000){
        sgRequestCancel(kCancelFormat);SG_TRIAL_CALLBACK_RETURN;
    }
    uint64_t frame=(uint64_t)llround(sourceFrame);
    atomic_fetch_add_explicit(&gTrial.callbacks,1,memory_order_relaxed);
    atomic_fetch_add_explicit(&gTrial.frames,frames,memory_order_relaxed);
    if(!atomic_load_explicit(&gTrial.anchorReady,memory_order_acquire)){
        bool awaiting=atomic_load_explicit(&gTrial.awaitPromotion,memory_order_relaxed);
        bool verified=atomic_load_explicit(&gTrial.promotionAuthorized,memory_order_acquire);
        if(!SGTrialEpochCanArm(gExpectedEpoch,epoch,awaiting,verified,&gTrial.pendingEpoch)){
            if(awaiting&&!verified)SG_TRIAL_CALLBACK_RETURN;
            sgRequestCancel(kCancelEpoch);SG_TRIAL_CALLBACK_RETURN;
        }
        if(awaiting&&!verified){
            atomic_store_explicit(&gTrial.anchorFrame,sourceFrame,memory_order_relaxed);
            atomic_store_explicit(&gTrial.anchorHost,mach_absolute_time(),memory_order_relaxed);
            atomic_store_explicit(&gTrial.rate,sampleRate,memory_order_relaxed);
            atomic_store_explicit(&gTrial.anchorReady,true,memory_order_release);
            SG_TRIAL_CALLBACK_RETURN;
        }
        atomic_store_explicit(&gTrial.anchorFrame,sourceFrame,memory_order_relaxed);
        atomic_store_explicit(&gTrial.anchorHost,mach_absolute_time(),memory_order_relaxed);
        atomic_store_explicit(&gTrial.rate,sampleRate,memory_order_relaxed);
        uint64_t host=atomic_load_explicit(&gTrial.anchorHost,memory_order_relaxed);
        double elapsed=host>=gArmHost?(host-gArmHost)*gSecondsPerTick:-1;
        uint64_t featureFrames=(uint64_t)llround(sampleRate*.120);
        uint64_t first=0,last=0;
        if(!SGTrialCalculateFrameWindow(gSourceSeconds,gWidthSeconds,gPositionAtArm+elapsed,
                sampleRate,frame,featureFrames,&first,&last)){
            sgRequestCancel(kCancelWindowPassed);SG_TRIAL_CALLBACK_RETURN;
        }
        if(!SGTrialDSPTryArmAndProcess(gBins64,sampleRate,first,last,gBPM,(float)gThreshold,gWet,
                frame,frames,(float *)data->mBuffers[0].mData,(float *)data->mBuffers[1].mData)){
            sgRequestCancel(kCancelDSP);SG_TRIAL_CALLBACK_RETURN;
        }
        atomic_store_explicit(&gTrial.expectedFrame,frame+frames,memory_order_relaxed);
        atomic_store_explicit(&gTrial.currentFrame,frame+frames,memory_order_relaxed);
        atomic_store_explicit(&gTrial.firstSearchFrame,first,memory_order_relaxed);
        atomic_store_explicit(&gTrial.lastSearchFrame,last,memory_order_relaxed);
        atomic_store_explicit(&gTrial.anchorReady,true,memory_order_release);
        atomic_store_explicit(&gTrial.armed,true,memory_order_release);
        atomic_store_explicit(&gTrial.awaitPromotion,false,memory_order_release);
        SG_TRIAL_CALLBACK_RETURN;
    }
    if(epoch!=atomic_load_explicit(&gTrial.epoch,memory_order_relaxed)){
        bool awaiting=atomic_load_explicit(&gTrial.awaitPromotion,memory_order_relaxed);
        bool verified=atomic_load_explicit(&gTrial.promotionAuthorized,memory_order_acquire);
        if(awaiting&&!verified&&
           !SGTrialEpochCanArm(atomic_load(&gTrial.epoch),epoch,awaiting,verified,&gTrial.pendingEpoch)){
            atomic_store_explicit(&gTrial.anchorReady,false,memory_order_release);
            SG_TRIAL_CALLBACK_RETURN;
        }
        sgRequestCancel(kCancelEpoch);SG_TRIAL_CALLBACK_RETURN;
    }
    if(fabs(sampleRate-atomic_load_explicit(&gTrial.rate,memory_order_relaxed))>0.5){sgRequestCancel(kCancelFormat);SG_TRIAL_CALLBACK_RETURN;}
    if(!atomic_load_explicit(&gTrial.armed,memory_order_acquire))SG_TRIAL_CALLBACK_RETURN;
    uint64_t expected=atomic_load_explicit(&gTrial.expectedFrame,memory_order_relaxed);
    if(frame!=expected){sgRequestCancel(kCancelFrame);SG_TRIAL_CALLBACK_RETURN;}
    atomic_store_explicit(&gTrial.expectedFrame,frame+frames,memory_order_relaxed);
    atomic_store_explicit(&gTrial.currentFrame,frame+frames,memory_order_relaxed);
    if(!SGTrialDSPProcess(frame,frames,(float *)data->mBuffers[0].mData,(float *)data->mBuffers[1].mData)){
        sgRequestCancel(kCancelDSP);SG_TRIAL_CALLBACK_RETURN;
    }
    int state=SGTrialDSPState();
    if(state==4)sgRequestCancel(kCancelDSP);
    SG_TRIAL_CALLBACK_RETURN;
#undef SG_TRIAL_CALLBACK_RETURN
}

static NSDictionary *sgCurrentBinding(NSDictionary *status,NSString **why){
    NSDictionary *play=[status[@"playback"] isKindOfClass:NSDictionary.class]?status[@"playback"]:@{};
    NSDictionary *entry=[status[@"entryObservation"] isKindOfClass:NSDictionary.class]?status[@"entryObservation"]:@{};
    NSDictionary *current=[entry[@"currentSource"] isKindOfClass:NSDictionary.class]?entry[@"currentSource"]:@{};
    NSDictionary *next=[entry[@"nextObservation"] isKindOfClass:NSDictionary.class]?entry[@"nextObservation"]:@{};
    NSDictionary *admission=[next[@"pairAdmission"] isKindOfClass:NSDictionary.class]?next[@"pairAdmission"]:@{};
    NSString *session=sgText(current[@"sessionID"]),*context=sgText(current[@"contextURI"]),
      *pbid=sgText(current[@"playbackID"]),*uri=sgText(current[@"uri"]),*uid=sgText(current[@"uid"]),
      *nextURI=sgText(next[@"uri"]),*nextUID=sgText(next[@"uid"]);
    id rev=current[@"controlRevision"];
    NSDictionary *durationProbe=[status[@"sourceDurationProbe"] isKindOfClass:NSDictionary.class]?status[@"sourceDurationProbe"]:@{};
    NSDictionary *bounds=[durationProbe[@"bounds"] isKindOfClass:NSDictionary.class]?durationProbe[@"bounds"]:@{};
    NSDictionary *durationIdentity=[bounds[@"identity"] isKindOfClass:NSDictionary.class]?bounds[@"identity"]:@{};
    NSArray *bound=@[session,context,pbid,uri,uid,rev?:@0];
    BOOL exact=[admission[@"allowed"] isEqual:@YES] &&
      [admission[@"outgoingIdentity"] isEqual:@[uri,uid]] &&
      [admission[@"incomingIdentity"] isEqual:@[nextURI,nextUID]] &&
      [admission[@"boundIdentity"] isEqual:bound] &&
      [sgText(play[@"sessionID"]) isEqual:session] && [sgText(play[@"contextURI"]) isEqual:context] &&
      [sgText(play[@"playbackID"]) isEqual:pbid] && [sgText(play[@"uri"]) isEqual:uri] &&
      [sgText(play[@"uid"]) isEqual:uid] && [sgText(play[@"nextURI"]) isEqual:nextURI] &&
      [sgText(play[@"nextUID"]) isEqual:nextUID] && [rev isKindOfClass:NSNumber.class] &&
      [rev unsignedLongLongValue]>0 && [play[@"localOutput"] isEqual:@YES] &&
      [play[@"playing"] isEqual:@YES] && [play[@"paused"] isEqual:@NO] &&
      [play[@"loading"] isEqual:@NO] && fabs([play[@"speed"] doubleValue]-1.0)<.001;
    BOOL durationBound=[bounds[@"proof"] isEqual:@"TRACK_V4=10.duration7.sint32-ms"] &&
      [durationIdentity[@"sessionID"] isEqual:session] && [durationIdentity[@"contextURI"] isEqual:context] &&
      [durationIdentity[@"playbackID"] isEqual:pbid] && [durationIdentity[@"uri"] isEqual:uri] &&
      [durationIdentity[@"uid"] isEqual:uid] && [durationIdentity[@"nextURI"] isEqual:nextURI] &&
      [durationIdentity[@"nextUID"] isEqual:nextUID] &&
      [durationIdentity[@"controlRevision"] isEqual:rev] &&
      [durationProbe[@"fresh"] isEqual:@YES] && [bounds[@"outgoingSeconds"] isKindOfClass:NSNumber.class] &&
      [bounds[@"incomingSeconds"] isKindOfClass:NSNumber.class];
    if(!exact){if(why)*why=@"fresh-exact-ordered-pair-admission-required";return nil;}
    if(!durationBound){if(why)*why=@"fresh-native-source-duration-bound-required";return nil;}
    NSArray *pair=@[uri,uid,nextURI,nextUID];
    return @{@"pair":pair,@"sessionID":session,@"contextURI":context,@"playbackID":pbid,
      @"controlRevision":rev,@"position":play[@"position"]?:@-1,@"pairAdmission":[admission copy],
      @"sourceDurationSeconds":bounds[@"outgoingSeconds"],@"incomingDurationSeconds":bounds[@"incomingSeconds"],
      @"outgoingProvider":admission[@"currentProvider"]?:@"",@"incomingProvider":admission[@"nextProvider"]?:@""};
}

static NSDictionary *sgSnapshot(void){return SGAutoDJStreamingStatus() ?: @{};}
static NSDictionary *sgVerifiedPromotion(NSDictionary *status){
    NSArray *pair=[gBinding[@"pair"] isKindOfClass:NSArray.class]?gBinding[@"pair"]:@[];
    NSDictionary *entry=[status[@"entryObservation"] isKindOfClass:NSDictionary.class]?status[@"entryObservation"]:@{};
    NSArray *history=[entry[@"recentPromotions"] isKindOfClass:NSArray.class]?entry[@"recentPromotions"]:@[];
    NSDictionary *play=[status[@"playback"] isKindOfClass:NSDictionary.class]?status[@"playback"]:@{};
    NSDictionary *liveCurrent=[entry[@"currentSource"] isKindOfClass:NSDictionary.class]?entry[@"currentSource"]:@{};
    if(pair.count!=4)return nil;
    for(NSDictionary *event in [history reverseObjectEnumerator]){
        NSDictionary *from=[event[@"from"] isKindOfClass:NSDictionary.class]?event[@"from"]:@{};
        NSDictionary *to=[event[@"to"] isKindOfClass:NSDictionary.class]?event[@"to"]:@{};
        NSDictionary *prior=[event[@"earlierNativeNext"] isKindOfClass:NSDictionary.class]?event[@"earlierNativeNext"]:@{};
        NSDictionary *admission=gBinding[@"pairAdmission"];
        NSDictionary *lastAdmission=prior[@"pairAdmission"];
        // The queue read can expire just as B becomes current. We pinned its exact
        // accepted row while A played. Reject positive conflicts and substantive rejections.
        if ([lastAdmission isKindOfClass:NSDictionary.class]) {
            if ([lastAdmission[@"allowed"] isEqual:@YES]) {
                if (![lastAdmission[@"boundIdentity"] isEqual:admission[@"boundIdentity"]] ||
                    ![lastAdmission[@"incomingIdentity"] isEqual:admission[@"incomingIdentity"]]) continue;
            } else if (![@[@"queue-witness-stale-or-unaccepted", @"queue-witness-unavailable"]
                         containsObject:lastAdmission[@"reason"] ?: @""]) continue;
        }
        BOOL witnessed=[event[@"sameOccurrenceObservedBeforePromotion"] isEqual:@YES]&&
          [event[@"observedAt"] isKindOfClass:NSNumber.class]&&
          [event[@"observedAt"] doubleValue]>gTrialStartUptime;
        BOOL exact=[from[@"sessionID"] isEqual:gBinding[@"sessionID"]]&&[to[@"sessionID"] isEqual:gBinding[@"sessionID"]]&&
          [from[@"contextURI"] isEqual:gBinding[@"contextURI"]]&&[to[@"contextURI"] isEqual:gBinding[@"contextURI"]]&&
          [from[@"controlRevision"] isEqual:gBinding[@"controlRevision"]]&&[to[@"controlRevision"] isEqual:gBinding[@"controlRevision"]]&&
          [from[@"playbackID"] isEqual:gBinding[@"playbackID"]]&&[from[@"uri"] isEqual:pair[0]]&&[from[@"uid"] isEqual:pair[1]]&&
          [to[@"uri"] isEqual:pair[2]]&&[to[@"uid"] isEqual:pair[3]]&&[to[@"playbackID"] isKindOfClass:NSString.class]&&
          [to[@"playbackID"] length]>0&&[prior[@"uri"] isEqual:pair[2]]&&[prior[@"uid"] isEqual:pair[3]]&&
          [admission[@"allowed"] isEqual:@YES]&&
          [admission[@"outgoingIdentity"] isEqual:@[pair[0],pair[1]]]&&
          [admission[@"incomingIdentity"] isEqual:@[pair[2],pair[3]]]&&
          [admission[@"boundIdentity"] isEqual:@[gBinding[@"sessionID"],gBinding[@"contextURI"],
              gBinding[@"playbackID"],pair[0],pair[1],gBinding[@"controlRevision"]]];
        BOOL current=[play[@"localOutput"] isEqual:@YES]&&[play[@"playing"] isEqual:@YES]&&[play[@"paused"] isEqual:@NO]&&
          [play[@"loading"] isEqual:@NO]&&[play[@"sessionID"] isEqual:to[@"sessionID"]]&&
          [play[@"contextURI"] isEqual:to[@"contextURI"]]&&[play[@"playbackID"] isEqual:to[@"playbackID"]]&&
          [play[@"uri"] isEqual:to[@"uri"]]&&[play[@"uid"] isEqual:to[@"uid"]]&&
          [liveCurrent[@"sessionID"] isEqual:to[@"sessionID"]]&&
          [liveCurrent[@"contextURI"] isEqual:to[@"contextURI"]]&&
          [liveCurrent[@"playbackID"] isEqual:to[@"playbackID"]]&&
          [liveCurrent[@"uri"] isEqual:to[@"uri"]]&&[liveCurrent[@"uid"] isEqual:to[@"uid"]];
        if(witnessed&&exact&&current)return to;
    }
    return nil;
}
static void sgStopAndSave(int reason){
    if(!gStopping){
        gStopping=YES;gStopReason=reason;
        atomic_store_explicit(&gTrial.lifecycle,2,memory_order_release);
        atomic_store_explicit(&gTrial.armed,false,memory_order_release);
        atomic_fetch_add_explicit(&gTrial.generation,1,memory_order_acq_rel);
        SGPlayerSetSourceWetProcessor(NULL);
        if(gRouteObserver){[NSNotificationCenter.defaultCenter removeObserver:gRouteObserver];gRouteObserver=nil;}
    }
    // SpeedPitch holds a render reader lease from before it snapshots the
    // callback pointer through the callback return. Teardown waits off-render.
    if(SGPlayerSourceWetProcessorReaders()!=0){
        if(!gQuiescencePoll){
            gQuiescencePoll=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,dispatch_get_main_queue());
            // repeats: the audio callback cannot notify a waiting consumer; ends on quiescence
            dispatch_source_set_timer(gQuiescencePoll,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_MSEC),
                NSEC_PER_MSEC,NSEC_PER_MSEC/2);
            dispatch_source_set_event_handler(gQuiescencePoll,^{
                if(SGPlayerSourceWetProcessorReaders()==0){
                    dispatch_source_cancel(gQuiescencePoll);gQuiescencePoll=nil;
                    sgStopAndSave(gStopReason);
                }
            });
            dispatch_resume(gQuiescencePoll);
        }
        return;
    }
    if(gPhase!=kTrialComplete && atomic_load_explicit(&gTrial.cancelReason,memory_order_acquire)==kCancelNone)
        atomic_store_explicit(&gTrial.cancelReason,reason,memory_order_release);
    int terminalState=SGTrialDSPState();
    gPhase=(terminalState==3 && reason==0)?kTrialComplete:kTrialCancelled;
    gLastResult=[@{@"phase":@(gPhase),@"cancelReason":sgCancelName(atomic_load(&gTrial.cancelReason)),
      @"wetRequested":@(gWet),@"sourceSeconds":@(gSourceSeconds),@"searchWidthSeconds":@(gWidthSeconds),
      @"sourceFrameAnchor":@(atomic_load(&gTrial.anchorFrame)),@"epoch":@(atomic_load(&gTrial.epoch)),
      @"expectedEpochAtStart":@(gInitialEpoch),@"outputUnitPointer":@(atomic_load(&gTrial.output)),
      @"positionAtFrameAnchor":@(gPositionAtArm),@"armHostTicks":@(gArmHost),
      @"firstSearchFrame":@(atomic_load(&gTrial.firstSearchFrame)),@"lastSearchFrame":@(atomic_load(&gTrial.lastSearchFrame)),
      @"callbacks":@(atomic_load(&gTrial.callbacks)),@"frames":@(atomic_load(&gTrial.frames)),
      @"invalidCallbacks":@(atomic_load(&gTrial.invalidCallbacks)),
      @"recognizerState":@(SGTrialDSPState()),@"bestScore":@(SGTrialDSPBestScore()),
      @"matchFrame":@(SGTrialDSPMatchFrame()),@"wetFrames":@(SGTrialDSPWetFrames()),
      @"binding":gBinding?:@{},@"verifiedPromotion":gPromotionIdentity?:@{},@"targetSide":gTargetSide?:@"outgoing",
      @"route":gRouteSignature?:@"",@"liveSourceEpoch":@(SGPlayerSourceEpoch()),@"dryByDefault":@YES,
      @"renderTimelineMeaning":@"source-local output frames; not a track clock"} mutableCopy];
    if(!SGTrialDSPReset()){
        gLastResult=nil;
        if(!gQuiescencePoll){
            gQuiescencePoll=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,dispatch_get_main_queue());
            // repeats: the audio callback cannot notify a waiting consumer; ends on quiescence
            dispatch_source_set_timer(gQuiescencePoll,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_MSEC),
                NSEC_PER_MSEC,NSEC_PER_MSEC/2);
            dispatch_source_set_event_handler(gQuiescencePoll,^{
                dispatch_source_cancel(gQuiescencePoll);gQuiescencePoll=nil;sgStopAndSave(gStopReason);
            });
            dispatch_resume(gQuiescencePoll);
        }
        return;
    }
    if(gPoll){dispatch_source_cancel(gPoll);gPoll=nil;}
    gStopping=NO;
}

static void sgPollTick(void){
    if(atomic_load_explicit(&gTrial.lifecycle,memory_order_acquire)!=1){
        int reason=atomic_load_explicit(&gTrial.cancelReason,memory_order_acquire);
        if(!gLastResult || gPhase!=kTrialComplete){if(SGTrialDSPState()==3){gPhase=kTrialComplete;reason=0;}sgStopAndSave(reason);}
        return;
    }
    if(![sgRoute() isEqual:gRouteSignature]){sgRequestCancel(kCancelRoute);return;}
    NSDictionary *whole=sgSnapshot();NSString *why=nil;NSDictionary *fresh=sgCurrentBinding(whole,&why);
    if(gPromotionIdentity){
        NSDictionary *play=[whole[@"playback"] isKindOfClass:NSDictionary.class]?whole[@"playback"]:@{};
        if(![play[@"sessionID"] isEqual:gPromotionIdentity[@"sessionID"]]||
           ![play[@"contextURI"] isEqual:gPromotionIdentity[@"contextURI"]]||
           ![play[@"playbackID"] isEqual:gPromotionIdentity[@"playbackID"]]||
           ![play[@"uri"] isEqual:gPromotionIdentity[@"uri"]]||![play[@"uid"] isEqual:gPromotionIdentity[@"uid"]]){
            sgRequestCancel(kCancelPair);return;
        }
    }else if(!fresh || ![fresh[@"pair"] isEqual:gBinding[@"pair"]] ||
       ![fresh[@"sessionID"] isEqual:gBinding[@"sessionID"]] ||
       ![fresh[@"contextURI"] isEqual:gBinding[@"contextURI"]] ||
       ![fresh[@"playbackID"] isEqual:gBinding[@"playbackID"]] ||
       ![fresh[@"controlRevision"] isEqual:gBinding[@"controlRevision"]]){
        if(!atomic_load_explicit(&gTrial.awaitPromotion,memory_order_relaxed)){
            sgRequestCancel(kCancelPair);return;
        }
    }
    if(atomic_load_explicit(&gTrial.awaitPromotion,memory_order_relaxed)&&!gPromotionIdentity){
        NSDictionary *promoted=sgVerifiedPromotion(whole);
        if(promoted){
            uint64_t pending=atomic_load_explicit(&gTrial.pendingEpoch,memory_order_acquire);
            uint64_t currentEpoch=SGPlayerSourceEpoch();
            if(!pending){
                // Promotion is known, but the source epoch has not yet rolled
                // over or been observed by the render callback. Keep waiting.
            }else if(!SGTrialPromotionEpochMatches(pending,gExpectedEpoch,currentEpoch)){
                sgRequestCancel(kCancelEpoch);return;
            }else{
                NSDictionary *play=whole[@"playback"];
                double promotedPosition=[play[@"position"] doubleValue];
                if(!isfinite(promotedPosition)||gSourceSeconds+gWidthSeconds<=promotedPosition){sgRequestCancel(kCancelWindowPassed);return;}
                gPromotionIdentity=[promoted copy];gPositionAtArm=promotedPosition;gArmHost=mach_absolute_time();
                if(!SGTrialDSPReset()){sgRequestCancel(kCancelDSP);return;}
                gExpectedEpoch=currentEpoch;
                atomic_store_explicit(&gTrial.epoch,currentEpoch,memory_order_release);
                atomic_store_explicit(&gTrial.pendingEpoch,0,memory_order_release);
                atomic_store_explicit(&gTrial.anchorReady,false,memory_order_release);
                atomic_store_explicit(&gTrial.armed,false,memory_order_release);
                atomic_store_explicit(&gTrial.promotionAuthorized,true,memory_order_release);
            }
        }
        if(!gPromotionIdentity && NSProcessInfo.processInfo.systemUptime-gTrialStartUptime>15.0){
            sgRequestCancel(kCancelDeadline);return;
        }
    }
    if(SGPlayerMusicOutput()!=(AudioUnit)atomic_load_explicit(&gTrial.output,memory_order_acquire)){
        sgRequestCancel(kCancelOutput);return;
    }
    if(!atomic_load_explicit(&gTrial.awaitPromotion,memory_order_relaxed)&&
       SGPlayerSourceEpoch()!=atomic_load_explicit(&gTrial.epoch,memory_order_acquire)){
        sgRequestCancel(kCancelEpoch);return;
    }
    if(atomic_load_explicit(&gTrial.anchorReady,memory_order_acquire))gPhase=kTrialSearching;
    int dsp=SGTrialDSPState();
    if(dsp==2)gPhase=kTrialTail;
    if(dsp==3){gPhase=kTrialComplete;sgStopAndSave(0);return;}
    if(dsp==4){sgRequestCancel(kCancelDSP);return;}
    NSDictionary *positionSource=gPromotionIdentity?whole[@"playback"]:fresh;
    double currentPos=[positionSource[@"position"] doubleValue];
    if(SGTrialSourceWindowExpired([gTargetSide isEqual:@"incoming"], gPromotionIdentity!=nil,
                                  currentPos, gSourceSeconds, gWidthSeconds, dsp)){sgRequestCancel(kCancelDeadline);return;}
}

static void sgStart(NSDictionary *params,NSString **error){
    if(!NSThread.isMainThread){if(error)*error=@"echo-trial start must run on main";return;}
    if(gPoll || atomic_load_explicit(&gTrial.lifecycle,memory_order_acquire)==1){if(error)*error=@"a trial is already active";return;}
    if(gStopping||SGPlayerSourceWetProcessorReaders()!=0){
        if(error)*error=@"the previous callback lease is still draining; retry after trial status becomes idle";return;
    }
    atomic_store_explicit(&gTrial.lifecycle,0,memory_order_release);
    atomic_fetch_add_explicit(&gTrial.generation,1,memory_order_acq_rel);
    NSDictionary *status=sgSnapshot();NSString *why=nil;NSDictionary *binding=sgCurrentBinding(status,&why);
    if(!binding){if(error)*error=why?:@"no exact natural pair";return;}
    id bins=params[@"bins64"];
    if([bins isKindOfClass:NSString.class]){
        NSData *data=[bins dataUsingEncoding:NSUTF8StringEncoding];
        bins=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
    }
    if(![bins isKindOfClass:NSArray.class]||[(NSArray *)bins count]!=64){if(error)*error=@"bins64 must contain 64 normalized feature values";return;}
    for(id x in bins)if(![x isKindOfClass:NSNumber.class]||!isfinite([x doubleValue])){if(error)*error=@"bins64 contains a non-finite feature";return;}
    NSString *expectedOutURI=sgText(params[@"outgoingURI"]),*expectedOutUID=sgText(params[@"outgoingUID"]);
    NSString *expectedInURI=sgText(params[@"incomingURI"]),*expectedInUID=sgText(params[@"incomingUID"]);
    NSString *expectedSession=sgText(params[@"sessionID"]),*expectedContext=sgText(params[@"contextURI"]);
    NSString *expectedPlayback=sgText(params[@"outgoingPlaybackID"]);
    id expectedRevision=params[@"controlRevision"];
    if(![binding[@"pair"] isEqual:@[expectedOutURI,expectedOutUID,expectedInURI,expectedInUID]]){
        if(error)*error=@"live admitted pair does not match caller-pinned outgoing/incoming URI and UID";return;
    }
    if(![binding[@"sessionID"] isEqual:expectedSession]||![binding[@"contextURI"] isEqual:expectedContext]||
       ![binding[@"playbackID"] isEqual:expectedPlayback]||![binding[@"controlRevision"] isEqual:expectedRevision]){
        if(error)*error=@"live occurrence does not match caller-pinned session, context, playbackID, and controlRevision";return;
    }
    NSDictionary *play=status[@"playback"];
    double source=[params[@"sourceSeconds"] doubleValue],width=[params[@"searchWidthSeconds"] doubleValue];
    double pos=[play[@"position"] doubleValue];
    double bpm=[params[@"bpm"] doubleValue],threshold=[params[@"threshold"] doubleValue];
    NSString *targetSide=sgText(params[@"targetSide"]);if(!targetSide.length)targetSide=@"outgoing";
    if(![@[@"outgoing",@"incoming"] containsObject:targetSide]){if(error)*error=@"targetSide must be outgoing or incoming";return;}
    double nativeDuration=[binding[[targetSide isEqual:@"incoming"]?@"incomingDurationSeconds":@"sourceDurationSeconds"] doubleValue];
    BOOL wet=[params[@"wet"] isEqual:@YES]||[params[@"wet"] isEqual:@"true"]||[params[@"wet"] isEqual:@"1"];
    NSNumber *expectedEpoch=params[@"expectedEpoch"];
    if(!isfinite(source)||!isfinite(width)||source<0||width<.05||width>15||
       !isfinite(nativeDuration)||nativeDuration<=0||source+width>nativeDuration||!isfinite(pos)||pos<0||
       ([targetSide isEqual:@"outgoing"]&&source<=pos)||
       ![expectedEpoch isKindOfClass:NSNumber.class]||expectedEpoch.unsignedLongLongValue==0||
       !isfinite(bpm)||bpm<40||bpm>240||!isfinite(threshold)||threshold<=0||threshold>=1){
        if(error)*error=@"sourceSeconds plus the fixed search width must remain within the live native bound; outgoing targets must be ahead of playback; expectedEpoch required, BPM 40–240, threshold 0–1";return;
    }
    AudioStreamBasicDescription format={0};
    if(!SGPlayerMusicOutput()||!SGPlayerSpeedAllowed()||!SGPlayerMusicClientFormat(&format)||
       format.mChannelsPerFrame!=2||format.mBitsPerChannel!=32||!(format.mFormatFlags&kAudioFormatFlagIsFloat)||
       !(format.mFormatFlags&kAudioFormatFlagIsNonInterleaved)||format.mSampleRate<8000||format.mSampleRate>96000){
        if(error)*error=@"local music output must be active stereo planar Float32";return;
    }
    gBinding=binding;gTargetSide=[targetSide copy];for(unsigned i=0;i<64;i++)gBins64[i]=[bins[i] floatValue];
    gRouteSignature=sgRoute();gSourceSeconds=source;gWidthSeconds=width;
    gBPM=bpm;gThreshold=threshold;gWet=wet;gPositionAtArm=pos;
    gExpectedEpoch=expectedEpoch.unsignedLongLongValue;
    gInitialEpoch=gExpectedEpoch;
    mach_timebase_info_data_t tb={0};mach_timebase_info(&tb);gSecondsPerTick=(double)tb.numer/(double)tb.denom/1e9;
    gArmHost=mach_absolute_time();gTrialStartUptime=NSProcessInfo.processInfo.systemUptime;
    gPhase=kTrialWaitingAnchor;gLastResult=nil;gPromotionIdentity=nil;
    atomic_store(&gTrial.cancelReason,kCancelNone);atomic_store(&gTrial.lifecycle,0);
    atomic_store(&gTrial.anchorReady,false);atomic_store(&gTrial.armed,false);
    atomic_store(&gTrial.epoch,gExpectedEpoch);atomic_store(&gTrial.output,(uintptr_t)SGPlayerMusicOutput());atomic_store(&gTrial.callbacks,0);
    atomic_store(&gTrial.frames,0);atomic_store(&gTrial.invalidCallbacks,0);atomic_store(&gTrial.rate,0);
    atomic_store(&gTrial.anchorFrame,0);atomic_store(&gTrial.currentFrame,0);atomic_store(&gTrial.expectedFrame,0);
    atomic_store(&gTrial.firstSearchFrame,0);atomic_store(&gTrial.lastSearchFrame,0);
    atomic_store(&gTrial.pendingEpoch,0);atomic_store(&gTrial.awaitPromotion,[targetSide isEqual:@"incoming"]);
    atomic_store(&gTrial.promotionAuthorized,false);
    if(!SGTrialDSPReset()){if(error)*error=@"recognizer lease is busy; no trial was armed";return;}
    gRouteObserver=[NSNotificationCenter.defaultCenter addObserverForName:AVAudioSessionRouteChangeNotification
      object:nil queue:nil usingBlock:^(NSNotification *n){(void)n;sgRequestCancel(kCancelRoute);}];
    SGPlayerSetSourceWetProcessor(sgWetCallback);
    if(![sgRoute() isEqual:gRouteSignature]||SGPlayerMusicOutput()!=(AudioUnit)atomic_load(&gTrial.output)){
        sgStopAndSave(kCancelRoute);if(error)*error=@"route or music output changed during trial admission";return;
    }
    if(!SGTrialLeaseTryActivate(&gTrial.lifecycle)){
        sgStopAndSave(atomic_load(&gTrial.cancelReason));if(error)*error=@"route or session changed before trial activation";return;
    }
    gPoll=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,dispatch_get_main_queue());
    // repeats: samples arrive without control-thread notifications; ends when the trial is stopped
    dispatch_source_set_timer(gPoll,dispatch_time(DISPATCH_TIME_NOW,0),NSEC_PER_MSEC*100, NSEC_PER_MSEC*15);
    dispatch_source_set_event_handler(gPoll,^{sgPollTick();});dispatch_resume(gPoll);
}

NSDictionary *SGAutoDJEchoTrialCommand(NSDictionary *params,NSString **error){
    if(!NSThread.isMainThread){if(error)*error=@"command must run on main";return nil;}
    NSString *action=[params[@"action"] isKindOfClass:NSString.class]?params[@"action"]:@"status";
    if([action isEqual:@"start"]){sgStart(params,error);if(error&&*error)return nil;
        return @{@"accepted":@YES,@"phase":@(gPhase),@"liveSourceEpoch":@(SGPlayerSourceEpoch()),
          @"wetRequested":@(gWet),@"targetSide":gTargetSide?:@"outgoing",@"route":gRouteSignature?:@"",
          @"sourceSeconds":@(gSourceSeconds),@"searchWidthSeconds":@(gWidthSeconds),@"binding":gBinding?:@{},
          @"frameClock":@"source-local output frame anchored by the first authorized callback; not a track clock",
          @"positionMapping":@"track position sampled at arm/rearm and advanced by host elapsed time; no callback marks track onset"};}
    if([action isEqual:@"cancel"]){sgRequestCancel(kCancelManual);sgPollTick();return gLastResult?:@{@"cancelRequested":@YES};}
    if(![action isEqual:@"status"]){if(error)*error=@"action must be start, status, or cancel";return nil;}
    if(gLastResult){NSMutableDictionary *done=[gLastResult mutableCopy];done[@"liveSourceEpoch"]=@(SGPlayerSourceEpoch());return done;}
    return @{@"phase":@(gPhase),@"active":@(atomic_load(&gTrial.lifecycle)==1),@"liveSourceEpoch":@(SGPlayerSourceEpoch()),@"wetRequested":@(gWet),
      @"sourceSeconds":@(gSourceSeconds),@"searchWidthSeconds":@(gWidthSeconds),@"binding":gBinding?:@{},
      @"route":gRouteSignature?:@"",@"anchorReady":@(atomic_load(&gTrial.anchorReady)),
      @"armed":@(atomic_load(&gTrial.armed)),@"callbacks":@(atomic_load(&gTrial.callbacks)),
      @"frames":@(atomic_load(&gTrial.frames)),@"recognizerState":@(SGTrialDSPState()),
      @"bestScore":@(SGTrialDSPBestScore()),@"matchFrame":@(SGTrialDSPMatchFrame()),
      @"wetFrames":@(SGTrialDSPWetFrames()),@"firstSearchFrame":@(atomic_load(&gTrial.firstSearchFrame)),
      @"lastSearchFrame":@(atomic_load(&gTrial.lastSearchFrame)),@"targetSide":gTargetSide?:@"outgoing",
      @"awaitingPromotion":@(atomic_load(&gTrial.awaitPromotion)),@"verifiedPromotion":gPromotionIdentity?:@{},
      @"positionAtFrameAnchor":@(gPositionAtArm),@"armHostTicks":@(gArmHost),
      @"outputUnitPointer":@(atomic_load(&gTrial.output)),@"expectedEpochAtStart":@(gInitialEpoch),
      @"dryByDefault":@YES};
}
#endif
