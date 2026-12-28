#import "Shared/Player/SGAccount.h"
#import "SGAutoDJSessionPolicy.h"
#import "SGAutoDJTaste.h"
#import "SGAutoDJClubOrder.h"
#import <objc/message.h>
#import "Core/SGAutoDJContextPolicy.h"
// Spotify 9.1.90's verified Esperanto/ContextTrack boundary. The native timeline renders both
// streams and their per-deck automation. The exact-version native Context bridge preserves
// complete materialized album updates; Spotify retains its timeline, decoders and DSP.
#import "Core/SGCore.h"
#import <objc/message.h>
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/SpeedPitch.h"
#import "Shared/Player/SleepTimer.h"
#import "Shared/Sing/Sing.h"
#import "Shared/VitrineDJ/VitrineDJ.h"
#import "Shared/Sing/SGSingVocalActivity.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/Lossless/SGLossless.h"
#import "AutoMix.h"
#import "StreamingAutoDJ.h"
#import "SGAutoDJPresentationGrace.h"
#import "SGAutoDJStreamingRuntime.h"
#import "SGAutoDJSourceClock.h"
#import "SGAutoDJMixHistory.h"
#import "SGAutoDJMusicMap.h"
#import "Shared/Lyrics/SGKaraokePlannerSnapshot.h"
#import "SGAutoDJPrerequisiteReadArbiter.h"
#import "SGAutoDJNativeContext.h"
#import "SGAutoDJQueueWitness.h"
#import "SGAutoDJTrackDuration.h"
#import "SGAutoDJStreamingPlan.h"
#import "SGAutoDJInitialModePolicy.h"
#import "SGAutoDJPlaybackSettings.h"
#import "SGAutoDJSilence.h"
#import "SGAutoDJGaplessPolicy.h"
#if SG_DRIVER
#import "SGAutoDJCapture.h"
#endif
#import "Core/SGAutoDJCachedContextReader.h"
#import "Core/SGAutoDJCurrentRefreshBackend.h"
#import "Core/SGAutoDJOutgoingTransitionBackend.h"
#import "Core/SGMixAudioWitness.h"
#import "SGAutoDJTempoOutput.h"
#import "SGAutoDJLiveAccent.h"
#import "SGAutoDJAccentClock.h"
#import "Core/SGAutoDJAutoplayRecipeBackend.h"
#import "Core/SGAutoDJIncomingTransitionBackend.h"
#import "SGAutoDJAutoplayHandoff.h"
#import "Core/SGAutoDJCurrentRefreshAttemptPolicy.h"
#import "Core/SGAutoDJCurrentRefreshResult.h"
#import "SGAutoDJSourceDurationProbe.h"
#import "SGAutoDJOrderedQueue.h"
#import "SGAutoDJCurrentRefreshQueue.h"
#import "SGAutoDJUpdateContextWire.h"
#import "Core/SGAutoDJParentContextCleanupBackend.h"
#if SG_DRIVER
#import "Diagnostics/Diagnostics.h"
#import "Diagnostics/SGNativePlaybackProvenance.h"
#import "Diagnostics/SGNativeTransitionProbe.h"
#import "SGAutoDJMixabilityFetch.h"
#import <os/lock.h>
#import <CommonCrypto/CommonDigest.h>
#endif
#include "SGAutoDJQuiet.h"
#include "SGAutoDJPlanner.h"
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#include <stdatomic.h>
#include "Core/SGAutoDJControlEpoch.h"
#import "Core/SGAutoDJCurrentRecipeRefresh.h"
#include <string.h>
#include <dlfcn.h>
#include <mach/mach_time.h>

@interface SPTPlayerState (SGAutoDJNativeState)
@property (nonatomic, readonly) id playbackId;
@property (nonatomic, readonly) id sessionID;
@property (nonatomic, readonly) NSDictionary *contextMetadata;
@end
@interface SPTPlayerTrack (SGAutoDJNativeTrack)
@property (nonatomic, readonly) id UID;
- (void)setMetadataValue:(NSString *)value forKey:(NSString *)key;
#if SG_DRIVER
- (void)setUID:(id)UID;
#endif
@end
@interface SPTPlayerContext : NSObject <NSCopying>
@property (nonatomic, copy) NSDictionary *metadata;
@property (nonatomic, copy) id URI;
+ (instancetype)contextWithTracks:(NSArray *)tracks;
@end

@interface SPTPlayOptions : NSObject
@property (nonatomic, readonly) id skipTo;
@end
@interface SPTSkipToTrack : NSObject
@property (nonatomic, readonly) id trackUri;
@property (nonatomic, readonly) id trackUid;
@property (nonatomic, readonly) id trackIndex;
@property (nonatomic, readonly) id pageUrl;
@property (nonatomic, readonly) id pageIndex;
@end

static SGAutoDJStreamingRuntime *sg_streaming;
static _Atomic(int) sg_playerMixPresentationState;
NSNotificationName const SGAutoDJPlayerMixPresentationDidChangeNotification = @"SGAutoDJPlayerMixPresentationDidChange";
static NSDictionary *sg_presentedPair;
static NSString *sg_panelOutgoingTitle, *sg_panelIncomingTitle;
static NSDictionary *sg_boundEnvelope;
static double sg_lastExactFutureAt;
static NSDictionary *sg_pauseResumeRetainedPair;
static NSString *sg_promotedPlaybackID;
static NSTimer *sg_mixPresentationTimer;
static AudioUnit sg_mixPresentationOutput;
static NSArray *sg_mixPresentationRoute;
static double sg_lastMixReadyAt, sg_promotedAt, sg_mixBeganAt, sg_mixingShownAt, sg_nativeMixBeganAt;
static SGAutoDJIncomingClock sg_handoffClock;
static SGAutoDJOutgoingTail sg_outgoingTail;
static BOOL sg_visibleClockEnded;
// Visual continuity only. The previous pair can be retired in the same
// notification that starts the dissolve, before the view reads its badge.
static NSDictionary *sg_badgeHandoffPair;
static NSString *sg_badgeHandoffPlaybackID;
static double sg_badgeHandoffAt;
static NSString *sg_restartPlayback, *sg_restartUID, *sg_restartURI;
static double sg_restartUntil;
static NSArray *sg_restartRoute;
static double sg_incomingPositionAtPromotion;
static uint64_t sg_lastMixWitnessTicks;
static double sg_pauseResumeRevalidationDeadline;
static BOOL sg_pauseObserved;
static NSString *sg_lastNotifiedHeldURI;
static BOOL sg_witnessPrimed, sg_incomingRevealed, sg_outgoingMixBadgeObserved;
static double sg_outgoingMixBadgeObservedAt;
static NSString *text(id value);
static NSArray *mixRouteIdentity(AVAudioSessionRouteDescription *route) {
    NSMutableArray *identity=[NSMutableArray array];
    for(AVAudioSessionPortDescription *port in route.outputs?:@[]){
        NSString *type=text(port.portType),*uid=text(port.UID);
        if(!type.length||!uid.length)return nil;
        [identity addObject:@[type,uid]];
    }
    return identity.count?[identity copy]:nil;
}
static NSArray *mixOutputRouteIdentity(void) {
    return mixRouteIdentity(AVAudioSession.sharedInstance.currentRoute);
}
static BOOL mixPairsSharePlaybackIdentity(NSDictionary *a,NSDictionary *b) {
    for(NSString *key in @[@"uri",@"uid",@"sessionID",@"playbackID",@"contextURI",@"nextURI",@"nextUID",@"controlRevision"])
        if(![a[key]isEqual:b[key]])return NO;
    return YES;
}
static BOOL mixPresentationPairsEquivalent(NSDictionary *a, NSDictionary *b) {
    if (!mixPairsSharePlaybackIdentity(a,b)) return NO;
    if ([a[@"observationOnly"] boolValue] || [b[@"observationOnly"] boolValue])
        return [a[@"observationOnly"] boolValue] && [b[@"observationOnly"] boolValue];
    // Runtime generation, recipe digest, and transition geometry define the
    // admitted renderer transaction. Other dictionary fields are diagnostics
    // and may legitimately refresh without resetting the PCM history.
    for (NSString *key in @[@"runtimeGeneration", @"planGeneration", @"recipeIdentity", @"startAms", @"startBms",
                             @"durationMs", @"incomingEndSeconds", @"incomingEndMeasured"])
        if (![a[key] isEqual:b[key]]) return NO;
    return YES;
}
// Main-only queue edit barrier. A settled schedule may survive a tail edit only
// after a new authoritative queue revision proves that the immediate pair stayed
// unchanged. Pending native work still uses the synchronous hard cancellation.
static BOOL sg_queueEditPending;
static NSString *sg_queueEditRevision;
static double sg_queueEditDeadline, sg_queueEditPollAt;
static NSArray *sg_lastObservedPlaybackOccurrence;
static BOOL sg_lastObservedPlaybackPaused,sg_hasObservedPlaybackState;
static SGAutoDJQueueWitness *sg_queueWitness;
static SGAutoDJSourceDurationProbe *sg_sourceDurationProbe;
static SGAutoDJOrderedQueue *sg_refreshQueue;
static uint64_t sg_currentRefreshReaderGeneration;
static NSDictionary *sg_cachedContextPolicyIdentity;
static NSDictionary *sg_cachedContextPolicyProof;
static NSDictionary *sg_cachedContextPolicyStatus;
static NSDictionary *sg_cachedContextPolicyDiagnostic;
static NSDictionary *sg_cachedContextPolicySourceRecordDiagnostic;
static NSDictionary *sg_cachedContextPolicyPendingIdentity;
static uint64_t sg_cachedContextPolicyGeneration;
static double sg_cachedContextPolicyRetryAt;
static double sg_cachedContextPolicyNextReadAt;
static BOOL sg_cachedContextPolicyPending;
static _Atomic(bool) sg_wanted;
static BOOL sg_supported;
BOOL SGAutoDJPortableHost(void) {
    NSString *version=[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    return [@[@"9.2.4"] containsObject:version];
}
BOOL SGAutoDJUsesPlayerRuntime(void) { return sg_supported; }
static __weak id sg_transport;
static NSInteger sg_transportPriority;
static _Atomic uint64_t sg_transportGeneration;
static dispatch_block_t sg_installCoordinator;
// The initial context mode is owned separately from per-track recipe leases.
// A unique context marker prevents OFF from restoring another owner's mode.
static NSString *const SGInitialModeOwnerKey=@"vitrine.autodj.initial-mode-owner";
static SPTPlayerContext *sg_initialModeContext;
static NSString *sg_initialModeOwner;
static NSString *sg_initialModeSession;
static NSString *sg_seedOccurrence, *sg_priorSearchPlayback;
static double sg_clientSeenAt,sg_searchSentAt;
static NSString *sg_refreshOwner, *sg_refreshSession;
static NSDictionary *sg_initialModeTracksBaseline;
static NSDictionary *sg_initialModeProviderFlagsBaseline;
static double sg_initialModeSubmittedAt;
static BOOL sg_initialModeContextMayBeStale;
static NSDictionary *sg_initialModeRestorationMetadata;
static id sg_initialModeUpdate;
static BOOL sg_initialModeCleanupSubmitted;
static NSString *sg_initialModeState=@"idle";
static void initialModeCleanupTick(void);
static NSArray *sg_heldParentCleanupBinding;
#if SG_DRIVER
static NSDictionary *sg_parentCleanupProbeResult;
#endif

#if SG_DRIVER
static _Atomic(uint64_t) sg_contextCalls, sg_contextPrepared, sg_contextWrongClass, sg_contextNotWanted;
static _Atomic(uint64_t) sg_contextProtected, sg_contextAlreadyPrepared, sg_executeCalls;
static _Atomic(uint64_t) sg_transportCalls;
static BOOL sg_unflaggedContextProbe;
static NSDictionary *sg_lastPrepareProbe;
static NSMutableArray *sg_playTransportTrace;
static os_unfair_lock sg_naturalContextCaptureLock = OS_UNFAIR_LOCK_INIT;
static uint64_t sg_naturalContextCaptureGeneration;
static dispatch_queue_t sg_naturalContextCaptureQueue;
static NSDictionary *sg_naturalContextCaptureStatus;
static NSMutableDictionary *sg_naturalContextCaptureCounters;
static NSString *sg_naturalContextCaptureLastOutcome = @"idle";
static NSDictionary *sg_directUpdateWithContextLast;
static double sg_lastSerializedUpdateContextAt;
static _Atomic(uint64_t) sg_initialAutoCalls, sg_initialAutoApplied;
static os_unfair_lock sg_initialAutoLock = OS_UNFAIR_LOCK_INIT;
static NSDictionary *sg_initialAutoLast;
static NSDictionary *sg_firstPairCallerStatus;
static uint64_t sg_firstPairCallerRefreshes,sg_firstPairCallerTicks;
static BOOL initialAutoDiagnosticEnabled(void);
// Lock only immutable diagnostic pointer publication, never native getters.
static void recordInitialAutoBinding(NSDictionary *value) {
    NSDictionary *next=[value copy], *previous;
    os_unfair_lock_lock(&sg_initialAutoLock); previous=sg_initialAutoLast; sg_initialAutoLast=next;
    os_unfair_lock_unlock(&sg_initialAutoLock); (void)previous;
}
static NSDictionary *initialAutoBinding(void) {
    os_unfair_lock_lock(&sg_initialAutoLock); NSDictionary *result=sg_initialAutoLast;
    os_unfair_lock_unlock(&sg_initialAutoLock); return result ?: @{};
}
static NSString *methodImage(NSString *className, NSString *selector) {
    IMP implementation = class_getMethodImplementation(objc_getClass(className.UTF8String), NSSelectorFromString(selector));
    Dl_info info = {0};
    if (!implementation || !dladdr((const void *)implementation, &info) || !info.dli_fname) return @"unknown";
    return [@(info.dli_fname) lastPathComponent];
}
#endif
static NSArray *sg_quietOccurrence, *sg_trimmedOccurrence;
static double sg_quietPosition = -1, sg_quietAdvancedAt;
static NSUInteger sg_quietTrims;
static void silenceTick(void);

// Actual native unary transport ABI; shared by release duration composition.
static BOOL sourceDurationUnaryABI(id transport) {
    if(!transport || !([transport isKindOfClass:objc_getClass("SPTEsperantoCosmosTransport")] ||
                      [transport isKindOfClass:objc_getClass("SPTEsperantoTransportBridgeImpl")]))return NO;
    Method method=class_getInstanceMethod(object_getClass(transport),@selector(callSingle:method:payload:onResponse:));
    if(!method || method_getNumberOfArguments(method)!=6)return NO;
    char type[128];method_getReturnType(method,type,sizeof type);if(strcmp(type,@encode(id)))return NO;
    for(unsigned i=2;i<6;++i){method_getArgumentType(method,i,type,sizeof type);if(strcmp(type,i==5?"@?":"@"))return NO;}
    return YES;
}

static NSString *text(id value) { return [value isKindOfClass:NSString.class] ? value : @""; }

// MAIN only. Historical observations help test whether the first recommendation
// was visible before promotion. They never supply a UID, opt-in or write permit.
static NSDictionary *sg_entryObservedSource;
static NSDictionary *sg_entryObservedNext;
static NSDictionary *sg_entryPromotionAwaitingFreshQueue;
static NSMutableArray *sg_entryPromotionHistory;
static NSMutableArray *sg_entryTransientIdentityHistory;
static NSDictionary *sg_entryLastPlayBoundary;
static NSDictionary *incomingProjectionAtPromotion(NSDictionary *from,NSDictionary *to){
    NSDictionary *status=SGAutoDJIncomingTransitionStatus()?:@{};
    NSDictionary *event=[status[@"lastProviderConsumption"]isKindOfClass:NSDictionary.class]?status[@"lastProviderConsumption"]:@{};
    BOOL planMatches=[status[@"snapshotAvailable"]isEqual:@YES]&&
        [status[@"controlRevision"]isEqual:from[@"controlRevision"]]&&
        [status[@"outgoingURI"]isEqual:from[@"uri"]]&&[status[@"outgoingUID"]isEqual:from[@"uid"]]&&
        [status[@"incomingURI"]isEqual:to[@"uri"]]&&[status[@"incomingUID"]isEqual:to[@"uid"]];
    BOOL eventMatches=planMatches&&[event[@"returnedCopyMapVerified"]isEqual:@YES]&&
        [event[@"planID"]isEqual:status[@"planID"]]&&[event[@"controlRevision"]isEqual:status[@"controlRevision"]]&&
        [event[@"outgoingURI"]isEqual:from[@"uri"]]&&[event[@"outgoingUID"]isEqual:from[@"uid"]]&&
        [event[@"incomingURI"]isEqual:to[@"uri"]]&&[event[@"incomingUID"]isEqual:to[@"uid"]];
    return @{@"available":@YES,@"readOnly":@YES,@"source":@"provider-result-copy",
        @"exactPromotionPairMatchesPlan":@(planMatches),@"providerReturnedCopyObserved":@(eventMatches),
        @"planID":planMatches?status[@"planID"]:@0,@"providerConsumptionEvent":eventMatches?event:@{},
        @"queueRowMutationClaimed":@NO,@"rendererVerified":@NO,@"effectRenderVerified":@NO};
}
#if SG_DRIVER
static NSDictionary *recordEntryTimingAttempt(NSDictionary *promotion, NSDictionary *attempt) {
    if(!promotion || !attempt || !sg_entryPromotionHistory.count)return promotion;
    for(NSInteger i=(NSInteger)sg_entryPromotionHistory.count-1;i>=0;--i){
        NSDictionary *candidate=sg_entryPromotionHistory[(NSUInteger)i];
        if(![candidate[@"observedAt"]isEqual:promotion[@"observedAt"]]||
           ![candidate[@"from"][@"playbackID"]isEqual:promotion[@"from"][@"playbackID"]]||
           ![candidate[@"to"][@"playbackID"]isEqual:promotion[@"to"][@"playbackID"]])continue;
        NSMutableDictionary *updated=[candidate mutableCopy];updated[@"timingWitnessAttempt"]=attempt;
        NSDictionary *saved=[updated copy];sg_entryPromotionHistory[(NSUInteger)i]=saved;
        if(sg_entryPromotionAwaitingFreshQueue&&
           [sg_entryPromotionAwaitingFreshQueue[@"observedAt"]isEqual:promotion[@"observedAt"]])
            sg_entryPromotionAwaitingFreshQueue=saved;
        return saved;
    }
    return promotion;
}
#endif
static void observeEntryQueue(NSDictionary *s, NSDictionary *queue) {
    double now=NSProcessInfo.processInfo.systemUptime;
    NSDictionary *identity=@{@"sessionID":text(s[@"sessionID"]),@"contextURI":text(s[@"contextURI"]),
        @"playbackID":text(s[@"playbackID"]),@"uri":text(s[@"uri"]),@"uid":text(s[@"uid"]),
        @"controlRevision":s[@"controlRevision"]?:@0};
    BOOL completeIdentity=[identity[@"sessionID"]length]&&[identity[@"contextURI"]length]&&
        [identity[@"playbackID"]length]&&[identity[@"uri"]length]&&[identity[@"uid"]length]&&
        [identity[@"controlRevision"]isKindOfClass:NSNumber.class]&&
        [identity[@"controlRevision"]unsignedLongLongValue]>0;
    if(!completeIdentity){
        BOOL stableScope=sg_entryObservedSource && [identity[@"sessionID"]length]&&[identity[@"contextURI"]length]&&
            [identity[@"controlRevision"]isKindOfClass:NSNumber.class]&&
            [identity[@"controlRevision"]unsignedLongLongValue]>0 &&
            [identity[@"sessionID"]isEqual:sg_entryObservedSource[@"sessionID"]]&&
            [identity[@"contextURI"]isEqual:sg_entryObservedSource[@"contextURI"]]&&
            [identity[@"controlRevision"]isEqual:sg_entryObservedSource[@"controlRevision"]];
        if(stableScope){
            if(!sg_entryTransientIdentityHistory)sg_entryTransientIdentityHistory=[NSMutableArray array];
            if(sg_entryTransientIdentityHistory.count==8)[sg_entryTransientIdentityHistory removeObjectAtIndex:0];
            [sg_entryTransientIdentityHistory addObject:@{@"identity":identity,@"observedAt":@(now)}];
        }else{
            // Unknown or changed scope invalidates carry-over; never bridge a session,
            // context or control-revision boundary using a prior occurrence.
            sg_entryObservedSource=nil;sg_entryObservedNext=nil;sg_entryPromotionAwaitingFreshQueue=nil;
            [sg_entryTransientIdentityHistory removeAllObjects];
        }
        return;
    }
    if(![identity isEqual:sg_entryObservedSource]){
        BOOL sameSession=sg_entryObservedSource &&
            [identity[@"sessionID"]isEqual:sg_entryObservedSource[@"sessionID"]] &&
            [identity[@"contextURI"]isEqual:sg_entryObservedSource[@"contextURI"]] &&
            [identity[@"controlRevision"]isEqual:sg_entryObservedSource[@"controlRevision"]];
        BOOL promoted=sameSession && ![identity[@"playbackID"]isEqual:sg_entryObservedSource[@"playbackID"]];
        sg_entryPromotionAwaitingFreshQueue=nil;
        if(promoted){
            BOOL match=sg_entryObservedNext && [sg_entryObservedNext[@"uri"]isEqual:identity[@"uri"]] &&
                [sg_entryObservedNext[@"uid"]isEqual:identity[@"uid"]];
            NSDictionary *event=@{@"from":sg_entryObservedSource,@"to":identity,@"observedAt":@(now),
                @"earlierNativeNext":sg_entryObservedNext?:@{},@"sameOccurrenceObservedBeforePromotion":@(match),
                @"transientIdentityObservations":[sg_entryTransientIdentityHistory copy]?:@[],
                @"firstObservedLeadSeconds":match?@(now-[sg_entryObservedNext[@"firstObservedAt"]doubleValue]):@0,
                @"incomingTransitionProjection":incomingProjectionAtPromotion(sg_entryObservedSource,identity),
                @"audioCueVerified":@NO,
                @"timingWitnessAttempt":@{@"recorded":@NO,@"reason":match?@"awaiting-fresh-current-queue":@"pre-promotion-pair-not-observed"}};
            if(!sg_entryPromotionHistory)sg_entryPromotionHistory=[NSMutableArray array];
            if(sg_entryPromotionHistory.count==8)[sg_entryPromotionHistory removeObjectAtIndex:0];
            [sg_entryPromotionHistory addObject:event];
            sg_entryPromotionAwaitingFreshQueue=match?event:nil;
        }
        sg_entryObservedSource=identity;sg_entryObservedNext=nil;
        [sg_entryTransientIdentityHistory removeAllObjects];
    }
    NSArray *expected=@[identity[@"sessionID"],identity[@"contextURI"],identity[@"playbackID"],
        identity[@"uri"],identity[@"uid"],identity[@"controlRevision"]];
    if(![queue[@"boundIdentity"]isEqual:expected] ||
       ![queue[@"currentURI"]isEqual:identity[@"uri"]] || ![queue[@"currentUID"]isEqual:identity[@"uid"]]){
#if SG_DRIVER
        NSDictionary *pending=sg_entryPromotionAwaitingFreshQueue;
        if(pending&&[pending[@"to"][@"playbackID"]isEqual:identity[@"playbackID"]]){
            double promotedAt=[pending[@"observedAt"]doubleValue];
            NSArray *reportedBinding=[queue[@"boundIdentity"]isKindOfClass:NSArray.class]?queue[@"boundIdentity"]:nil;
            BOOL otherScope=reportedBinding.count>=6&&
                (![reportedBinding[0]isEqual:identity[@"sessionID"]]||![reportedBinding[1]isEqual:identity[@"contextURI"]]||
                 ![reportedBinding[5]isEqual:identity[@"controlRevision"]]);
            NSString *reason=otherScope?@"fresh-queue-scope-mismatch":@"fresh-queue-not-yet-bound-to-promoted-occurrence";
            if(isfinite(promotedAt)&&now>=promotedAt&&now-promotedAt>3.0)reason=@"promotion-proof-window-expired";
            pending=recordEntryTimingAttempt(pending,@{@"recorded":@NO,@"reason":reason,@"observedAt":@(now)});
            if([reason isEqual:@"fresh-queue-scope-mismatch"]||[reason isEqual:@"promotion-proof-window-expired"])
                sg_entryPromotionAwaitingFreshQueue=nil;
        }
#endif
        return;
    }
#if SG_DRIVER
    NSDictionary *promotion=sg_entryPromotionAwaitingFreshQueue;
    if(promotion && [promotion[@"to"][ @"playbackID"] isEqual:identity[@"playbackID"]]){
        double promotedAt=[promotion[@"observedAt"]doubleValue];
        if(isfinite(promotedAt)&&now>=promotedAt&&now-promotedAt<=3.0){
            NSDictionary *witness=SGAutoDJCaptureRecordNaturalPromotionWitness(promotion,queue,now);
            promotion=recordEntryTimingAttempt(promotion,witness);
            if([witness[@"recorded"]isEqual:@YES]){
                NSUInteger last=sg_entryPromotionHistory.count?sg_entryPromotionHistory.count-1:NSNotFound;
                if(last!=NSNotFound){NSMutableDictionary *updated=[sg_entryPromotionHistory[last]mutableCopy];
                    updated[@"timingWitness"]=witness;sg_entryPromotionHistory[last]=[updated copy];}
                sg_entryPromotionAwaitingFreshQueue=nil;
            }
        }else if(isfinite(promotedAt)&&now-promotedAt>3.0){
            recordEntryTimingAttempt(promotion,@{@"recorded":@NO,@"reason":@"promotion-proof-window-expired",@"observedAt":@(now)});
            sg_entryPromotionAwaitingFreshQueue=nil;
        }
    }
#endif
    if(sg_initialModeOwner && [queue[@"currentProvider"]isEqual:@"autoplay"])sg_initialModeContextMayBeStale=YES;
    NSArray *rows=[queue[@"nextTracks"]isKindOfClass:NSArray.class]?queue[@"nextTracks"]:nil;
    NSDictionary *row=rows.count&&[rows[0]isKindOfClass:NSDictionary.class]?rows[0]:nil;
    if(!row || ![row[@"kind"]isEqual:@"track"] || ![row[@"structurallyComplete"]isEqual:@YES] ||
       ![row[@"initialSegment"]isEqual:@YES]){sg_entryObservedNext=nil;return;}
    BOOL same=[row[@"uri"]isEqual:sg_entryObservedNext[@"uri"]] && [row[@"uid"]isEqual:sg_entryObservedNext[@"uid"]] &&
        [row[@"provider"]isEqual:sg_entryObservedNext[@"provider"]];
    sg_entryObservedNext=@{@"uri":row[@"uri"],@"uid":row[@"uid"],@"provider":row[@"provider"],
        @"firstObservedAt":same?sg_entryObservedNext[@"firstObservedAt"]:@(now),@"latestObservedAt":@(now),
        @"queueRevision":queue[@"queueRevision"]?:@"",@"positionReport":s[@"position"]?:@0,
        @"pairAdmission":SGAutoDJOrderedCurrentPairAdmission(queue,s,now),@"historicalObservationOnly":@YES};
}
static void recordPlayBoundary(NSString *method,id context,id options) {
    if(!NSThread.isMainThread)return;
    NSString *uri=[context isKindOfClass:objc_getClass("SPTPlayerContext")]?SGURIString(((SPTPlayerContext *)context).URI):@"";
    BOOL known=options==nil || [options isMemberOfClass:objc_getClass("SPTPlayOptions")];
    id skip=known?((SPTPlayOptions *)options).skipTo:nil;
    BOOL exact=[skip isMemberOfClass:objc_getClass("SPTSkipToTrack")];
    sg_entryLastPlayBoundary=@{@"method":method,@"contextURI":uri?:@"",@"observedAt":@(NSProcessInfo.processInfo.systemUptime),
        @"contextClass":context?NSStringFromClass([context class]):@"nil",
        @"optionsClass":options?NSStringFromClass([options class]):@"nil",@"optionsKnown":@(known),@"skipPresent":@(skip!=nil),
        @"skipURI":exact?(SGURIString(((SPTSkipToTrack *)skip).trackUri)?:@""):@"",
        @"skipUIDPresent":@(exact&&((SPTSkipToTrack *)skip).trackUid!=nil),
        @"skipIndexPresent":@(exact&&((SPTSkipToTrack *)skip).trackIndex!=nil),
        @"skipPagePresent":@(exact&&(((SPTSkipToTrack *)skip).pageUrl!=nil||((SPTSkipToTrack *)skip).pageIndex!=nil))};
}

// Copy only complete typed native maps. An unknown map remains unknown.
static NSDictionary *completeTrackMetadata(id raw) {
    if (![raw isKindOfClass:NSDictionary.class] || [raw count]>4096) return nil;
    NSMutableDictionary *copy=[NSMutableDictionary dictionary]; NSUInteger total=0;
    for(id key in raw) {
        id value=raw[key];
        if(![key isKindOfClass:NSString.class] || ![value isKindOfClass:NSString.class]) return nil;
        NSData *k=[key dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
        NSData *v=[value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
        if(!k || !v || k.length>4096 || v.length>65536 || memchr(k.bytes,0,k.length) || memchr(v.bytes,0,v.length)) return nil;
        total+=k.length+v.length; if(total>1024*1024)return nil;
        copy[[key copy]]=[value copy];
    }
    return [copy copy];
}
static NSArray *freshTrackRecords(SPTPlayerState *state, SPTPlayerTrack *current, SPTPlayerTrack *next) {
    NSString *sid=text(state.sessionID), *context=SGURIString(state.contextURI) ?: @"";
    NSMutableArray *records=[NSMutableArray array], *tracks=[NSMutableArray array];
    if(current)[tracks addObject:current];if(next)[tracks addObject:next];
    if([state.reverse isKindOfClass:NSArray.class] && state.reverse.count<=256)[tracks addObjectsFromArray:state.reverse];
    if([state.future isKindOfClass:NSArray.class] && state.future.count<=256)[tracks addObjectsFromArray:state.future];
    // Current-track generation can consume auto mode while canonical Context
    // copies in lookahead still retain it. Keep that evidence separate from the
    // chosen complete metadata map; never synthesize a combined map.
    NSMutableDictionary *canonical=[NSMutableDictionary dictionary];
    if([state.future isKindOfClass:NSArray.class] && state.future.count<=256){
        for(id raw in state.future){
            if(![raw isKindOfClass:objc_getClass("SPTPlayerTrack")])continue;
            SPTPlayerTrack *t=raw;NSString *uid=text(t.UID),*uri=SGURIString(t.URI);
            if(!uid.length || !uri.length)continue;
            NSDictionary *m=completeTrackMetadata(t.metadata);NSString *w=@"unknown";
            if(m && !m[@"vitrine.autodj.transaction"]){
                id mode=m[@"automix.mode"];w=!mode ? @"absent" : [mode isEqual:@"auto"] ? @"auto" : @"conflict";
                for(NSString *k in m)if(([k hasPrefix:@"automix.mode"] && ![k isEqual:@"automix.mode"]) ||
                    [k isEqual:@"fade_in_mode"] || [k isEqual:@"fade_out_mode"] ||
                    [k hasSuffix:@".fade_in_mode"] || [k hasSuffix:@".fade_out_mode"])w=@"conflict";
            }
            NSDictionary *prior=canonical[uid];
            if(prior && ![prior[@"uri"] isEqual:uri])w=@"unknown";
            else if([prior[@"mode"] isEqual:@"conflict"] || [w isEqual:@"conflict"])w=@"conflict";
            else if(prior && ![prior[@"mode"] isEqual:w])w=@"unknown";
            canonical[uid]=@{@"uri":uri,@"mode":w};
        }
    }
    NSMutableDictionary<NSString *,NSString *> *uris=[NSMutableDictionary dictionary];
    for(id raw in tracks) {
        if(![raw isKindOfClass:objc_getClass("SPTPlayerTrack")])continue;
        SPTPlayerTrack *track=raw; NSString *uri=SGURIString(track.URI), *uid=text(track.UID);
        if(!uri.length || !uid.length)continue;
        // GetQueue/state lookahead can project the same occurrence repeatedly. Prefer
        // current, then next, then reverse/future; never combine their different maps.
        if(uris[uid]){if(![uris[uid] isEqual:uri])return @[(id)NSNull.null];continue;}
        uris[uid]=uri;
        NSDictionary *metadata=completeTrackMetadata(track.metadata);
        // An unknown preferred projection cannot be replaced by a lower-priority map.
        if(!metadata)continue;
        if(records.count==256)return @[(id)NSNull.null];
        [records addObject:@{@"sessionID":sid,@"contextURI":context,@"uri":uri,@"uid":uid,@"metadata":metadata,
            @"canonicalMode":[canonical[uid][@"uri"] isEqual:uri] ? canonical[uid][@"mode"] : @"unknown"}];
    }
    return [records copy];
}

static NSDictionary *cachedContextPolicyIdentity(NSDictionary *s) {
    NSString *session=text(s[@"sessionID"]),*context=SGURIString(s[@"contextURI"]),*uri=SGURIString(s[@"uri"]),*uid=text(s[@"uid"]);
    uint64_t epoch=[s[@"controlRevision"]unsignedLongLongValue];
    if(![s[@"enabled"]boolValue]||![s[@"localOutput"]boolValue]||![s[@"playing"]boolValue]||[s[@"paused"]boolValue]||[s[@"loading"]boolValue]||
       !session.length||!context.length||SGAutoDJContextKindForURI(context)==SGAutoDJContextUnsupported||!uri.length||!uid.length||!epoch)return nil;
    return @{@"sessionID":session,@"contextURI":context,@"trackURI":uri,@"trackUID":uid,@"controlEpoch":@(epoch)};
}
static BOOL cachedContextPolicyMatches(NSDictionary *left,NSDictionary *right) {
    if(![left isKindOfClass:NSDictionary.class]||![right isKindOfClass:NSDictionary.class])return NO;
    for(NSString *key in @[@"sessionID",@"contextURI",@"trackURI",@"trackUID",@"controlEpoch"])
        if(![left[key]isEqual:right[key]])return NO;
    return YES;
}
static void scheduleCachedContextPolicyRead(NSMutableDictionary *snapshot) {
    if(!NSThread.isMainThread)return;
    NSDictionary *identity=cachedContextPolicyIdentity(snapshot);
    if(!identity){sg_cachedContextPolicyIdentity=nil;sg_cachedContextPolicyProof=nil;sg_cachedContextPolicyPendingIdentity=nil;sg_cachedContextPolicyPending=NO;sg_cachedContextPolicyDiagnostic=nil;sg_cachedContextPolicySourceRecordDiagnostic=nil;return;}
    if(!cachedContextPolicyMatches(identity,sg_cachedContextPolicyIdentity)){
        sg_cachedContextPolicyIdentity=identity;sg_cachedContextPolicyProof=nil;sg_cachedContextPolicyPendingIdentity=nil;sg_cachedContextPolicyPending=NO;sg_cachedContextPolicyRetryAt=0;sg_cachedContextPolicyNextReadAt=0;sg_cachedContextPolicyDiagnostic=nil;sg_cachedContextPolicySourceRecordDiagnostic=nil;
    }
    double now=NSProcessInfo.processInfo.systemUptime;
    if(sg_cachedContextPolicyProof&&(!cachedContextPolicyMatches(identity,sg_cachedContextPolicyIdentity)||
       now-[sg_cachedContextPolicyProof[@"readUptime"]doubleValue]>=1.0))sg_cachedContextPolicyProof=nil;
    if(sg_cachedContextPolicyProof){
        NSMutableDictionary *flags=[sg_cachedContextPolicyProof mutableCopy];[flags removeObjectForKey:@"readUptime"];
        snapshot[@"cachedContextFlags"]=[flags copy];
    }
    NSMutableDictionary *policyStatus=[@{@"pending":@(sg_cachedContextPolicyPending),@"generation":@(sg_cachedContextPolicyGeneration),
        @"available":@(sg_cachedContextPolicyProof!=nil),@"ageSeconds":@(sg_cachedContextPolicyProof?now-[sg_cachedContextPolicyProof[@"readUptime"]doubleValue]:-1),
        @"reason":sg_cachedContextPolicyProof?@"fresh-exact-native-context":(sg_cachedContextPolicyStatus[@"reason"]?:@"awaiting-read")} mutableCopy];
    if(sg_cachedContextPolicyDiagnostic)policyStatus[@"delegateVTableDiagnostics"]=sg_cachedContextPolicyDiagnostic;
    if(sg_cachedContextPolicySourceRecordDiagnostic)policyStatus[@"sourceRecordDiagnostic"]=sg_cachedContextPolicySourceRecordDiagnostic;
    sg_cachedContextPolicyStatus=[policyStatus copy];
    if(sg_cachedContextPolicyPending||now<sg_cachedContextPolicyRetryAt||now<sg_cachedContextPolicyNextReadAt)return;
    if(sg_cachedContextPolicyGeneration==UINT64_MAX)return;
    uint64_t generation=++sg_cachedContextPolicyGeneration;sg_cachedContextPolicyPending=YES;sg_cachedContextPolicyPendingIdentity=identity;
    sg_cachedContextPolicyStatus=@{@"pending":@YES,@"generation":@(generation),@"available":@(sg_cachedContextPolicyProof!=nil),
        @"ageSeconds":@(sg_cachedContextPolicyProof?now-[sg_cachedContextPolicyProof[@"readUptime"]doubleValue]:-1),@"reason":@"read-pending"};
    NSDictionary *request=[identity mutableCopy];NSMutableDictionary *mutableRequest=[request mutableCopy];
    mutableRequest[@"generation"]=@(generation);mutableRequest[@"deadlineUptime"]=@(now+.85);
    SGAutoDJCachedContextReaderRead([mutableRequest copy],^(NSDictionary *answer){
        if(generation!=sg_cachedContextPolicyGeneration||!sg_cachedContextPolicyPending||
           !cachedContextPolicyMatches(identity,sg_cachedContextPolicyPendingIdentity))return;
        sg_cachedContextPolicyPending=NO;sg_cachedContextPolicyPendingIdentity=nil;
        SPTPlayerState *fresh=SGPlayerState();SPTPlayerTrack *track=fresh.track;
        BOOL current=[fresh.sessionID isEqual:identity[@"sessionID"]]&&[SGURIString(fresh.contextURI)isEqual:identity[@"contextURI"]]&&
            [SGURIString(track.URI)isEqual:identity[@"trackURI"]]&&[text(track.UID)isEqual:identity[@"trackUID"]]&&
            SGAutoDJControlEpochRead()==[identity[@"controlEpoch"]unsignedLongLongValue];
        BOOL exact=current&&[answer[@"available"]isEqual:@YES]&&[answer[@"sessionID"]isEqual:identity[@"sessionID"]]&&
            [answer[@"contextURI"]isEqual:identity[@"contextURI"]]&&[answer[@"trackURI"]isEqual:identity[@"trackURI"]]&&
            [answer[@"trackUID"]isEqual:identity[@"trackUID"]]&&[answer[@"controlEpoch"]isEqual:identity[@"controlEpoch"]]&&
            [answer[@"generation"]unsignedLongLongValue]==generation&&[answer[@"sourceRecordMatches"]isEqual:@YES];
        double completedAt=NSProcessInfo.processInfo.systemUptime;
        double readAt=[answer[@"nativeReadUptime"] isKindOfClass:NSNumber.class]?[answer[@"nativeReadUptime"]doubleValue]:-1;
        exact=exact&&isfinite(readAt)&&readAt>0&&readAt<=completedAt&&completedAt-readAt<1.0;
        if(exact){
            sg_cachedContextPolicyDiagnostic=nil;
            sg_cachedContextPolicySourceRecordDiagnostic=nil;
            NSMutableDictionary *proof=[answer mutableCopy];proof[@"readUptime"]=@(readAt);sg_cachedContextPolicyProof=[proof copy];
            // The proof-driven refresh must not immediately start another Core
            // read. Renew at a bounded cadence while keeping the proof <=1s old.
            sg_cachedContextPolicyNextReadAt=readAt+.5;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                if(generation==sg_cachedContextPolicyGeneration&&cachedContextPolicyMatches(identity,sg_cachedContextPolicyIdentity))SGAutoDJStreamingRefresh();
            });
        }
        else{sg_cachedContextPolicyProof=nil;sg_cachedContextPolicyRetryAt=NSProcessInfo.processInfo.systemUptime+.5;
            sg_cachedContextPolicyDiagnostic=[answer[@"delegateVTableDiagnostics"] isKindOfClass:NSDictionary.class]?[answer[@"delegateVTableDiagnostics"] copy]:nil;
            sg_cachedContextPolicySourceRecordDiagnostic=[answer[@"sourceRecordDiagnostic"] isKindOfClass:NSDictionary.class]?[answer[@"sourceRecordDiagnostic"] copy]:nil;}
        NSMutableDictionary *finishedStatus=[@{@"pending":@NO,@"generation":@(generation),@"available":@(exact),
            @"ageSeconds":@(exact?completedAt-readAt:-1),@"reason":exact?@"fresh-exact-native-context":(answer[@"reason"]?:@"playback-identity-changed")} mutableCopy];
        if(sg_cachedContextPolicyDiagnostic)finishedStatus[@"delegateVTableDiagnostics"]=sg_cachedContextPolicyDiagnostic;
        if(sg_cachedContextPolicySourceRecordDiagnostic)finishedStatus[@"sourceRecordDiagnostic"]=sg_cachedContextPolicySourceRecordDiagnostic;
        sg_cachedContextPolicyStatus=[finishedStatus copy];
        SGAutoDJStreamingRefresh();
    });
}

static __weak id sg_routeAggregator;
void SGAutoDJObserveConnectRoute(id aggregator) {
    sg_routeAggregator=aggregator;
}

// Connect can establish local playback before a PCM tap exists. This only
// authorizes player metadata and UI. PCM processing still requires the tap.
static BOOL portableLocalRoute(SPTPlayerState *state) {
    if (!SGAutoDJPortableHost() || !state.isPlaying || state.isPaused) return NO;
    id route=sg_routeAggregator;
    if (![route respondsToSelector:@selector(isPlayingRemotely)]) {
        SGAutoDJReportStage(@"connect",@"unknown");
        return NO;
    }
    BOOL remote=((BOOL (*)(id,SEL))objc_msgSend)(route,@selector(isPlayingRemotely));
    AVAudioSessionPortDescription *port=AVAudioSession.sharedInstance.currentRoute.outputs.firstObject;
    SGAutoDJReportStage(@"connect",[NSString stringWithFormat:@"remote=%d port=%@",remote,port.portType ?: @"none"]);
    return !remote && port!=nil;
}

static void recordQueueHead(SPTPlayerState *state) {
    if (!NSThread.isMainThread || !state.track) return;
    NSMutableArray *rows=[NSMutableArray arrayWithObject:state.track];
    for (id item in state.future) {
        if (rows.count==4 || ![item isKindOfClass:objc_getClass("SPTPlayerTrack")]) break;
        [rows addObject:item];
    }
    NSMutableArray *identities=[NSMutableArray array];
    for (SPTPlayerTrack *row in rows)
        [identities addObject:@[SGURIString(row.URI)?:@"",text(row.UID),text(row.provider)]];
    NSString *value=[NSString stringWithFormat:@"%@ %@",text(state.playbackId),identities];
    static NSString *previous;
    if ([value isEqual:previous]) return;
    previous=[value copy];
    SGAutoDJReportStage(@"queueHead",value);
}
static NSDictionary *rawSnapshot(void) {
    const uint64_t controlRevision=SGAutoDJControlEpochRead();
    SPTPlayerState *state = SGPlayerState();
    recordQueueHead(state);
    SPTPlayerTrack *current = state.track;
    id future = state.future.firstObject;
    SPTPlayerTrack *next = [future isKindOfClass:objc_getClass("SPTPlayerTrack")] ? future : nil;
    BOOL dj = [SGURIString(state.contextURI) hasPrefix:@"spotify:internal:vitrine-dj:"];
    SGTransitionSettings preferences={0};
    NSString *disabledReason = !sg_supported ? @"Unsupported player adapter" :
        !SGFlag(SGKeyAutoMix, NO) ? @"AutoDJ is off" :
        SGAutoMixCurrentStyle()!=SGAutoMixBeatMatched ? @"Crossfade selected" :
        !controlRevision ? @"Waiting for playback controls" :
        !SGAccountSignedIn() ? @"Waiting for a signed-in Spotify account" :
        !SGTransitionSettingsKept(&preferences) ? @"Waiting for Spotify playback settings" :
        !preferences.automix ? @"Spotify AutoMix is disabled" :
        dj && !SGVitrineDJCanMix(state) ? @"Waiting for two adjacent songs without a DJ introduction or seek" : nil;
    BOOL enabled = disabledReason == nil;
    BOOL forceGapless=SGFlag(SGAutoDJForceGaplessKey,NO);
    BOOL gapless=enabled && SGAutoDJKeepGaplessPair(SGURIString(state.contextURI),current.provider,
        next.provider,current.metadata,next.metadata,state.options.shufflingContext,forceGapless);
    enabled=enabled && !gapless;
    atomic_store(&sg_wanted, enabled);
    BOOL routeLocal=portableLocalRoute(state);
    BOOL local = (SGPlayerMusicOutput() && SGPlayerSpeedAllowed()) || routeLocal;
    if (SGAutoDJPortableHost()) SGAutoDJReportStage(@"output",local ? @"local" : (sg_routeAggregator ? @"remote or idle" : @"waiting for Connect"));
    double speed = SGPlayerSpeed();
    NSString *reason = gapless ? @"Preserving an album gapless transition" : !state ? @"Waiting for Spotify playback" : !local ? @"Waiting for local playback" :
        SGHidden(SGKeyLossless) ? @"Local-file replacement is active" :
        fabs(speed - 1) > .001 ? @"AutoDJ waits for normal playback speed" : @"Waiting for a streaming track and its next track";
    BOOL airPlay=NO;
    for (AVAudioSessionPortDescription *port in AVAudioSession.sharedInstance.currentRoute.outputs)
        if ([port.portType isEqual:AVAudioSessionPortAirPlay]) { airPlay=YES; break; }
    NSMutableDictionary *result = [@{@"enabled":@(enabled), @"localOutput":@(local && !SGHidden(SGKeyLossless)), @"airPlay":@(airPlay), @"airPlayMenuEligible":@(airPlay && !SGHidden(SGKeyLossless) && !(SGPlayerMusicOutput() && SGPlayerSpeedAllowed())),
        @"playing":@(state.isPlaying), @"paused":@(state.isPaused),
        @"loading":@(state.isLoading), @"sing":@(SGSingBlocksAutoDJ()),
        @"sleepTimerActive":@(state.sleepTimer.type != 0 || SGSleepTimerCurrentMode() != SGSleepTimerOff),
        @"repeatingTrack":@(state.options.repeatingTrack), @"speed":@(speed),
#if SG_DRIVER
        @"repeatMode":state.options ? (state.options.repeatingTrack ? @"track" :
            (state.options.repeatingContext ? @"context" : @"off")) : @"unknown",
#endif
        @"uri":SGURIString(current.URI) ?: @"", @"nextURI":SGURIString(next.URI) ?: @"",
        @"uid":text(current.UID), @"nextUID":text(next.UID), @"playbackID":text(state.playbackId),
        @"sessionID":text(state.sessionID), @"contextURI":SGURIString(state.contextURI) ?: @"",
        @"metadata":completeTrackMetadata(current.metadata) ?: (id)NSNull.null,
        @"nextMetadata":completeTrackMetadata(next.metadata) ?: (id)NSNull.null,
        @"trackTitle":text(current.trackTitle), @"nextTitle":text(next.trackTitle),
        @"trackRecords":freshTrackRecords(state,current,next),
        @"contextMetadata":[state.contextMetadata copy] ?: @{},
        @"position":@(state ? SGSingSourcePosition(state) : 0), @"duration":@(state.duration),
        // The native service validates incoming source duration. Do not guess units of arbitrary metadata.
        @"incomingDuration":@0, @"blendSeconds":@(enabled ? MAX(1, preferences.milliseconds / 1000.) : 5),
        @"controlRevision":@(controlRevision), @"reason":reason} mutableCopy];
    if (!enabled) result[@"disabledReason"]=disabledReason ?: reason;
    NSDictionary *held=sg_pauseResumeRetainedPair;
    if((state.isPaused||state.isPlaying)&&held&&SGAutoDJControlEpochRead()==[held[@"controlRevision"]unsignedLongLongValue]&&
       [held[@"pauseRouteOutputs"]isEqual:mixOutputRouteIdentity()]&&
       [text(state.sessionID)isEqual:held[@"sessionID"]]&&[SGURIString(state.contextURI)isEqual:held[@"contextURI"]]&&
       [text(state.playbackId)isEqual:held[@"playbackID"]]&&[SGURIString(current.URI)isEqual:held[@"uri"]]&&
       [text(current.UID)isEqual:held[@"uid"]]&&[SGURIString(next.URI)isEqual:held[@"nextURI"]]&&
       [text(next.UID)isEqual:held[@"nextUID"]])result[@"pauseResumeReadyPair"]=held;
    NSDictionary *liveContextMetadata=[state.contextMetadata isKindOfClass:NSDictionary.class]?state.contextMetadata:@{};
    uint64_t stableOwnershipControl=controlRevision && SGAutoDJControlEpochRead()==controlRevision ? controlRevision : 0;
    result[@"inheritedQueueContextOwnership"]=
        SGAutoDJInitialModeInheritedQueueContextOwnershipProof(sg_initialModeOwner,sg_initialModeSession,
            SGURIString(sg_initialModeContext.URI),state.sessionID,SGURIString(state.contextURI),
            text(state.playbackId),SGURIString(current.URI),text(current.UID),liveContextMetadata,
            stableOwnershipControl);
    // Real future identities remain separate from current/next playback fields.
    // Native ordered GetQueue supplies the complete publication maps.
    NSMutableArray *futureIdentities=[NSMutableArray array];
    if(!dj && [state.future isKindOfClass:NSArray.class] && state.future.count>=2){
        for(NSUInteger i=0;i<2;++i){
            id raw=state.future[i];
            if(![raw isKindOfClass:objc_getClass("SPTPlayerTrack")]){[futureIdentities removeAllObjects];break;}
            NSString *uri=SGURIString(((SPTPlayerTrack *)raw).URI),*uid=text(((SPTPlayerTrack *)raw).UID);
            if(!uri.length || !uid.length){[futureIdentities removeAllObjects];break;}
            [futureIdentities addObject:@{@"uri":uri,@"uid":uid}];
        }
    }
    if (futureIdentities.count==2) {
        SPTPlayerTrack *following=state.future[1];
        result[@"preserveUpcomingGapless"]=@(SGAutoDJKeepGaplessPair(SGURIString(state.contextURI),
            next.provider,following.provider,next.metadata,following.metadata,state.options.shufflingContext,forceGapless));
    }
    result[@"futureIdentities"]=[futureIdentities copy];

    result[@"automaticFuturePairScheduling"]=@YES;
    if (SGAutoDJPortableHost()) {
        result[@"currentPairOnly"]=@YES;
        // A manual insertion changes A/B immediately. Do not let the B/C
        // scheduler reserve the only transport through the return to autoplay.
        BOOL manualEdge=[current.provider isEqual:@"queue"] || [next.provider isEqual:@"queue"] ||
            [current.metadata[@"manually_queued"] isEqual:@"true"] || [next.metadata[@"manually_queued"] isEqual:@"true"];
        if (manualEdge) {
            result[@"automaticFuturePairScheduling"]=@NO;
            result[@"manualPairOnly"]=@YES;
        }
        // On portable 9.2.4 hosts, use outgoing-first staged publication for Search
        // seeds (context->autoplay), Search continuation (autoplay->autoplay), and
        // non-playlist contexts (Home/Album) whenever a verified fade bound exists.
        NSString *seed=SGURIString(state.contextURI);
        BOOL nonPlaylistContext=![seed hasPrefix:@"spotify:playlist:"];
        BOOL stagedCandidate=enabled && (nonPlaylistContext || manualEdge) &&
            (manualEdge || [next.provider isEqual:@"autoplay"] || [seed hasPrefix:@"spotify:album:"] || [seed hasPrefix:@"spotify:track:"]) &&
            isfinite(state.duration) && state.duration>0 && preferences.milliseconds>=0;
        if (stagedCandidate) {
            double fade=preferences.crossfade ? preferences.milliseconds/1000. : 0.;
            if (fade<state.duration) result[@"searchFallbackStart"]=@(state.duration-fade);
        }
    }
    if (dj) {
        // The DJ owns the order and the next set. No B/C planning across it.
        result[@"currentPairOnly"]=@YES;
        result[@"entryRequiresOrderedProof"]=@YES;
        result[@"vitrineDJPair"]=@(enabled);
    }
    result[@"prefetchUpcomingTracks"]=@(!dj);
    result[@"clubOrderEnabled"]=@(enabled && !dj && state.options && !state.options.shufflingContext &&
        !state.options.repeatingContext && !state.options.repeatingTrack &&
        !forceGapless && SGDJClubOrderEnabled());
#if SG_DRIVER
    result[@"diagnosticUnflaggedContextProbe"] = @(sg_unflaggedContextProbe);
    // Explicit operator fixture, debug only. Recipe-first ordering covers every
    // pair while armed; only the configured pair may publish with a verified cue.
    // Other pairs fail closed before publication and never acquire a fresh mode.
    // The supplied fallback cue must come
    // from native-settings readback plus independent original-source evidence;
    // this never derives it from AutoDJ's requested blend or mutable UI duration.
    NSUserDefaults *probeDefaults=NSUserDefaults.standardUserDefaults;
    result[@"diagnosticRecipeSelectorEnabled"]=@([probeDefaults boolForKey:@"spotifyglass.autodj.recipeSelectorDiagnostic"]);
    result[@"diagnosticMixBusFilterAudition"]=@([probeDefaults boolForKey:@"spotifyglass.autodj.mixBusFilterAudition"]);
    result[@"diagnosticUnderwaterFilterAudition"]=@([probeDefaults boolForKey:@"spotifyglass.autodj.underwaterFilterAudition"]);
    id recipeHash=[probeDefaults objectForKey:@"spotifyglass.autodj.recipeSHA256Diagnostic"];
    if([recipeHash isKindOfClass:NSString.class]&&[recipeHash length]<=128)
        result[@"diagnosticRecipeSelectorSHA256"]=[recipeHash copy];
    id responseHash=[probeDefaults objectForKey:@"spotifyglass.autodj.nativeResponseSHA256Diagnostic"];
    if([responseHash isKindOfClass:NSString.class]&&[responseHash length]<=128)
        result[@"diagnosticExpectedNativeResponseSHA256"]=[responseHash copy];
    // Debug-only per-style listening test. Normal playback needs only the master
    // switch; release builds do not read or expose this audition preference.
    id audition=[probeDefaults objectForKey:@"spotifyglass.autodj.styleAudition"];
    if([audition isKindOfClass:NSString.class]&&[audition length]&&[audition length]<=64)
        result[@"diagnosticStyleAudition"]=[audition copy];
    result[@"diagnosticFuturePairExclusive"]=@([probeDefaults boolForKey:@"spotifyglass.autodj.futurePairDiagnostic"]);
    if([probeDefaults boolForKey:@"spotifyglass.autodj.recipeFirstDiagnostic"] ||
       [probeDefaults boolForKey:@"spotifyglass.autodj.futurePairDiagnostic"])
        result[@"automaticFuturePairScheduling"]=@NO;
    result[@"diagnosticHoldIncomingRecipeRefresh"]=@([probeDefaults boolForKey:@"spotifyglass.autodj.holdIncomingRecipeRefresh"]);
    result[@"diagnosticConsumedModeExperiment"]=@([probeDefaults boolForKey:@"spotifyglass.autodj.consumedmodeexperiment"]);
    // SG_DRIVER-only inherited-mode experiment. Snapshot once with playback state so
    // runtime admission cannot observe a preference change halfway through a pair.
    result[@"diagnosticInheritedQueueMode"]=@([probeDefaults boolForKey:@"spotifyglass.autodj.inheritedQueueModeExperiment"]);
    result[@"diagnosticAutoplaySetQueue"]=@([probeDefaults boolForKey:@"spotifyglass.autodj.autoplaySetQueueExperiment"]);
    result[@"diagnosticInheritedQueueReplay"]=@([probeDefaults boolForKey:@"spotifyglass.autodj.inheritedQueueReplayExperiment"]);
    NSDictionary *contextMetadata=liveContextMetadata;
    result[@"diagnosticInheritedQueueContextOwned"]=@(sg_initialModeOwner.length>0 &&
        sg_initialModeSession.length>0 && [sg_initialModeSession isEqual:state.sessionID] &&
        [SGURIString(sg_initialModeContext.URI) isEqual:SGURIString(state.contextURI)] &&
        [contextMetadata[SGInitialModeOwnerKey] isEqual:sg_initialModeOwner]);

    if([probeDefaults boolForKey:@"spotifyglass.autodj.recipeFirstDiagnostic"]) {
        result[@"diagnosticPublishRecipeBeforeIncoming"]=@YES;
        id a=[probeDefaults objectForKey:@"spotifyglass.autodj.recipeFirstURI_A"];
        id b=[probeDefaults objectForKey:@"spotifyglass.autodj.recipeFirstURI_B"];
        id ms=[probeDefaults objectForKey:@"spotifyglass.autodj.recipeFirstFallbackMs"];
        if([a isKindOfClass:NSString.class] && [b isKindOfClass:NSString.class] &&
           [a length]==36 && [b length]==36 && [result[@"uri"] isEqual:a] &&
           [result[@"nextURI"] isEqual:b] && [ms isKindOfClass:NSNumber.class] &&
           isfinite([ms doubleValue]) && [ms doubleValue]>0 && [ms doubleValue]<=86400000)
            result[@"diagnosticVerifiedFallbackStart"]=@([ms doubleValue]/1000.);
    }

#endif
    scheduleCachedContextPolicyRead(result);
    result[@"nativeContextPolicy"] = sg_cachedContextPolicyStatus ?: @{@"pending":@NO,@"available":@NO,@"reason":@"uninitialized"};
    return result;
}

static BOOL needsQueueWitness(NSDictionary *raw) {
    return [raw[@"enabled"] boolValue] || [sg_streaming hasOwnedRecipeOrModeLease];
}
#if SG_DRIVER
static NSString *clockTicksString(uint64_t ticks) {
    return [NSString stringWithFormat:@"%llu", (unsigned long long)ticks];
}
static NSArray *clockRoutePorts(NSArray<AVAudioSessionPortDescription *> *ports) {
    NSMutableArray *result=[NSMutableArray arrayWithCapacity:ports.count];
    for(AVAudioSessionPortDescription *port in ports) {
        if(![port isKindOfClass:AVAudioSessionPortDescription.class]) continue;
        [result addObject:@{@"name":port.portName?:@"", @"type":port.portType?:@"", @"uid":port.UID?:@""}];
    }
    return result;
}
NSDictionary *SGAutoDJPlaybackClockSample(void) {
    SPTPlayerState *state=SGPlayerState();
    if(!state) return @{@"valid":@NO,@"reason":@"player-state-unavailable"};
    SPTPlayerTrack *track=state.track;
    NSString *uri=SGURIString(track.URI)?:@"", *uid=text(track.UID);
    NSString *session=text(state.sessionID), *playback=text(state.playbackId);
    NSString *context=SGURIString(state.contextURI)?:@"";
    uint64_t revision=SGAutoDJControlEpochRead(), epochBefore=SGPlayerSourceEpoch();
    NSArray *routeInputsBefore=clockRoutePorts(AVAudioSession.sharedInstance.currentRoute.inputs?:@[]);
    NSArray *routeOutputsBefore=clockRoutePorts(AVAudioSession.sharedInstance.currentRoute.outputs?:@[]);
    uint64_t before=mach_absolute_time();
    double position=state.position;
    uint64_t after=mach_absolute_time();
    uint64_t epochAfter=SGPlayerSourceEpoch(), revisionAfter=SGAutoDJControlEpochRead();
    SPTPlayerState *latest=SGPlayerState();
    BOOL sameState=latest==state;
    BOOL identityStable=sameState && [SGURIString(latest.track.URI) isEqual:uri] &&
        [text(latest.track.UID) isEqual:uid] && [text(latest.sessionID) isEqual:session] &&
        [text(latest.playbackId) isEqual:playback] && [SGURIString(latest.contextURI) isEqual:context];
    AVAudioSessionRouteDescription *route=AVAudioSession.sharedInstance.currentRoute;
    NSArray *routeInputs=clockRoutePorts(route.inputs?:@[]), *routeOutputs=clockRoutePorts(route.outputs?:@[]);
    BOOL routeStable=[routeInputsBefore isEqual:routeInputs] && [routeOutputsBefore isEqual:routeOutputs];
    AudioStreamBasicDescription format={0};
    BOOL formatKnown=SGPlayerMusicClientFormat(&format);
    uint64_t bracketTicks=after>=before?after-before:UINT64_MAX;
    mach_timebase_info_data_t timebase={0};
    BOOL timebaseValid=mach_timebase_info(&timebase)==KERN_SUCCESS && timebase.numer && timebase.denom;
    double bracketSeconds=timebaseValid && bracketTicks!=UINT64_MAX ?
        (double)bracketTicks*timebase.numer/timebase.denom/1e9 : INFINITY;
    NSString *reason=!identityStable?@"identity-changed-during-sample":
        revision!=revisionAfter?@"control-revision-changed-during-sample":
        epochBefore!=epochAfter?@"source-epoch-changed-during-sample":
        !routeStable?@"route-changed-during-sample":
        !timebaseValid?@"mach-timebase-unavailable":
        bracketSeconds>.02?@"position-getter-exceeded-20ms-bracket":
        !uri.length||!uid.length||!session.length||!playback.length||!context.length?@"occurrence-identity-incomplete":
        !isfinite(position)?@"position-not-finite":@"";
    return @{@"valid":@(!reason.length), @"reason":reason,
        @"getter":@"SPTPlayerState.position", @"positionSeconds":@(position),
        @"monotonicBeforeTicks":clockTicksString(before), @"monotonicAfterTicks":clockTicksString(after),
        @"getterBracketSeconds":isfinite(bracketSeconds)?@(bracketSeconds):(id)NSNull.null,
        @"sourceEpochBefore":clockTicksString(epochBefore), @"sourceEpochAfter":clockTicksString(epochAfter),
        @"controlRevisionBefore":@(revision), @"controlRevisionAfter":@(revisionAfter),
        @"positionTimestampUnixSeconds":@(state.timestamp.timeIntervalSince1970),
        @"positionAsOfTimestampSeconds":@(state.positionAsOfTimestamp),
        @"playbackSpeed":@(state.playbackSpeed), @"playing":@(state.isPlaying),
        @"paused":@(state.isPaused), @"loading":@(state.isLoading), @"durationSeconds":@(state.duration),
        @"uri":uri, @"uid":uid, @"sessionID":session, @"playbackID":playback, @"contextURI":context,
        @"routeInputs":routeInputs, @"routeOutputs":routeOutputs,
        @"musicOutputAvailable":@(SGPlayerMusicOutput()!=NULL), @"musicOutputSampleRate":formatKnown?@(format.mSampleRate):(id)NSNull.null,
        @"sourceFrameToPlaybackPositionAnchorVerified":@NO};
}
#endif
BOOL SGAutoDJCanUsePlayerMenu(NSDictionary *pair) {
    if (!NSThread.isMainThread || !sg_streaming || sg_queueEditPending || !SGAutoDJPortableHost()) return NO;
    NSDictionary *live=rawSnapshot();
    return mixPairsSharePlaybackIdentity(live,pair) && [sg_streaming canUsePlayerMenuForSnapshot:live];
}
static NSDictionary *snapshot(void) {
    NSDictionary *raw=rawSnapshot();
    NSMutableDictionary *result=[[sg_queueWitness augmentSnapshot:raw] ?: raw mutableCopy];
    result[@"canonicalWitnessActive"]=@(sg_queueWitness && needsQueueWitness(raw));
    NSDictionary *canonicalStatus=[sg_queueWitness status];
    result[@"canonicalWitnessAvailable"]=canonicalStatus[@"fresh"] ?: @NO;
    result[@"canonicalWitnessGeneration"]=canonicalStatus[@"generation"] ?: NSNull.null;
    result[@"canonicalWitnessAcceptedGeneration"]=canonicalStatus[@"acceptedGeneration"] ?: NSNull.null;
    result=[[sg_sourceDurationProbe augmentSnapshot:result] ?: result mutableCopy];
    NSDictionary *sourceBounds=SGAutoDJVerifiedSourceBounds(result,NSProcessInfo.processInfo.systemUptime);
    if(sourceBounds)result[@"nativeSourceBounds"]=sourceBounds;else[result removeObjectForKey:@"nativeSourceBounds"];
    NSDictionary *queue=[sg_refreshQueue witness];
    observeEntryQueue(result,queue);
    if([queue[@"currentProvider"]isEqual:@"autoplay"])result[@"entryRequiresOrderedProof"]=@YES;
    if(queue && SGAutoDJPortableHost()) {
        NSDictionary *next=[queue[@"nextTracks"] firstObject];
        NSString *origin=queue[@"currentMetadata"][@"context_uri"];
        NSString *station=next[@"metadata"][@"context_uri"];
        NSString *seed=result[@"uri"];
        BOOL exact=[seed hasPrefix:@"spotify:track:"] && [station isEqual:[@"spotify:station:" stringByAppendingString:[seed substringFromIndex:8]]];
        SGAutoDJReportStage(@"queueSource",[NSString stringWithFormat:@"%@ -> %@ origin=%@ station=%@ autoplay=%d",
            queue[@"currentProvider"]?:@"?",next[@"provider"]?:@"?",origin?([origin isEqual:seed]?@"seed":@"other"):@"missing",
            exact?@"exact":!station?@"missing":[station isEqual:seed]?@"seed-uri":
                [station hasPrefix:@"spotify:station:track:"]?@"other-track":
                [station hasPrefix:@"spotify:station:"]?@"opaque":@"other",
            [next[@"metadata"][@"autoplay.is_autoplay"] isEqual:@"true"]]);
    }
    if(queue){result[@"orderedQueueWitness"]=queue;result[@"firstRefreshQueueAvailable"]=@YES;}
    else{[result removeObjectForKey:@"orderedQueueWitness"];result[@"firstRefreshQueueAvailable"]=@NO;}
#if SG_DRIVER
    NSDictionary *orderedRead=[sg_refreshQueue status] ?: @{};
    NSMutableDictionary *boundedRead=[NSMutableDictionary dictionary];
    for(NSString *key in @[@"pending",@"fresh",@"generation",@"acceptedGeneration",@"requests",
                           @"timeouts",@"rejections",@"cancellations",@"reason",@"retryAt",@"attempts"])
        if(orderedRead[key])boundedRead[key]=orderedRead[key];
    result[@"orderedQueueReadStatus"]=[boundedRead copy];
#endif
    return [result copy];
}
#if SG_DRIVER
// Keep an exact copy of a naturally submitted full Context only when explicitly
// armed for a driver experiment. The file is evidence, never a restore source.
static void naturalContextCaptureNote(NSString *counter, NSString *outcome) {
    os_unfair_lock_lock(&sg_naturalContextCaptureLock);
    if (!sg_naturalContextCaptureCounters) sg_naturalContextCaptureCounters = [NSMutableDictionary new];
    sg_naturalContextCaptureCounters[counter] = @([sg_naturalContextCaptureCounters[counter] unsignedLongLongValue] + 1);
    sg_naturalContextCaptureLastOutcome = [outcome copy];
    if ([counter isEqual:@"naturalUpdateContextSeen"]) sg_lastSerializedUpdateContextAt = NSProcessInfo.processInfo.systemUptime;
    os_unfair_lock_unlock(&sg_naturalContextCaptureLock);
}
static void observeDirectUpdateWithContext(id context) {
    if (![NSUserDefaults.standardUserDefaults boolForKey:@"spotifyglass.autodj.captureCurrentUpdateContext"]) return;
    BOOL onMain = NSThread.isMainThread;
    BOOL exactClass = context && [context isMemberOfClass:objc_getClass("SPTPlayerContext")];
    NSDictionary *metadata = onMain && exactClass && [((SPTPlayerContext *)context).metadata isKindOfClass:NSDictionary.class]
        ? ((SPTPlayerContext *)context).metadata : nil;
    NSMutableDictionary *event = [@{
        @"observedAtUptime": @(NSProcessInfo.processInfo.systemUptime),
        @"boundary": @"SPTEsperantoPlayer.updateWithContext:",
        @"contextClassExact": @(exactClass), @"contextURI": onMain && exactClass ? (SGURIString(((SPTPlayerContext *)context).URI) ?: @"") : @"",
        @"contextMetadataCount": @(metadata.count), @"ownerMarkerMatches": @(metadata && sg_initialModeOwner.length &&
            onMain && [metadata[SGInitialModeOwnerKey] isEqual:sg_initialModeOwner]),
        @"ownerMarkerEvaluated": @(onMain),
        @"cleanupSubmittedAtEntry": onMain ? @(sg_initialModeCleanupSubmitted) : NSNull.null,
        @"initialModeStateAtEntry": onMain ? (sg_initialModeState ?: @"idle") : @"unavailable-off-main",
        @"rawContextRetained": @NO, @"scope": @"direct-call-observation-only"
    } mutableCopy];
    if (onMain) {
        SPTPlayerState *state = SGPlayerState();
        SPTPlayerTrack *track = state.track;
        event[@"sessionID"] = text(state.sessionID);
        event[@"playbackID"] = text(state.playbackId);
        event[@"currentURI"] = SGURIString(track.URI) ?: @"";
        event[@"currentUID"] = text(track.UID);
        event[@"controlRevision"] = @(SGAutoDJControlEpochRead());
        event[@"identityComplete"] = @([event[@"sessionID"] length] && [event[@"playbackID"] length] &&
            [event[@"contextURI"] length] && [event[@"currentURI"] length] && [event[@"currentUID"] length]);
    } else {
        event[@"identityComplete"] = @NO;
        event[@"identityReadReason"] = @"callback-not-on-main-thread";
    }
    os_unfair_lock_lock(&sg_naturalContextCaptureLock);
    if (!sg_naturalContextCaptureCounters) sg_naturalContextCaptureCounters = [NSMutableDictionary new];
    sg_naturalContextCaptureCounters[@"directUpdateWithContext"] = @([sg_naturalContextCaptureCounters[@"directUpdateWithContext"] unsignedLongLongValue] + 1);
    sg_directUpdateWithContextLast = [event copy];
    os_unfair_lock_unlock(&sg_naturalContextCaptureLock);
}
static void captureNaturalUpdateContext(NSString *service, NSString *method, NSData *payload) {
    if (![NSUserDefaults.standardUserDefaults boolForKey:@"spotifyglass.autodj.captureCurrentUpdateContext"] ||
        ![service isEqual:@"spotify.player.esperanto.proto.ContextPlayer"] || ![method isEqual:@"UpdateContext"]) return;
    if (!NSThread.isMainThread) {
        naturalContextCaptureNote(@"nonMainDispatch", @"queued-main-validation");
        NSData *stablePayload = [payload isKindOfClass:NSData.class] ? [payload copy] : nil;
        NSString *stableService = [service copy], *stableMethod = [method copy];
        dispatch_async(dispatch_get_main_queue(), ^{ captureNaturalUpdateContext(stableService, stableMethod, stablePayload); });
        return;
    }
    naturalContextCaptureNote(@"naturalUpdateContextSeen", @"inspecting");
    if (![payload isKindOfClass:NSData.class] || !payload.length) {
        naturalContextCaptureNote(@"malformed", @"malformed-empty-request"); return;
    }
    if (payload.length > 1024u * 1024u) {
        naturalContextCaptureNote(@"oversize", @"request-over-1MiB"); return;
    }

    SGAutoDJUpdateContextWire wire = {0};
    if (!SGAutoDJUpdateContextParse(payload.bytes, payload.length, &wire)) {
        naturalContextCaptureNote(@"malformed", @"malformed-update-context-envelope"); return;
    }
    SPTPlayerState *state = SGPlayerState();
    SPTPlayerTrack *track = state.track;
    NSString *session = text(state.sessionID), *contextURI = SGURIString(state.contextURI) ?: @"";
    NSString *currentURI = SGURIString(track.URI) ?: @"", *currentUID = text(track.UID);
    NSString *playbackID = text(state.playbackId);
    uint64_t control = SGAutoDJControlEpochRead();
    if (!session.length || !contextURI.length || !currentURI.length || !currentUID.length ||
        !playbackID.length || !control ||
        !SGAutoDJUpdateContextSessionMatches(payload.bytes, &wire, (const uint8_t *)session.UTF8String,
            [session lengthOfBytesUsingEncoding:NSUTF8StringEncoding])) {
        naturalContextCaptureNote(@"mismatch", @"initial-playback-binding-mismatch"); return;
    }

    NSDictionary *queue = [sg_refreshQueue witness];
    NSArray *bound = [queue[@"boundIdentity"] isKindOfClass:NSArray.class] ? queue[@"boundIdentity"] : nil;
    double received = [queue[@"receivedAt"] doubleValue], now = NSProcessInfo.processInfo.systemUptime;
    if (bound.count != 6 || ![queue[@"acceptedGeneration"] unsignedLongLongValue] || !isfinite(received) || received <= 0 || now < received || now - received > 1.0 ||
        ![bound[0] isEqual:session] || ![bound[1] isEqual:contextURI] || ![bound[2] isEqual:playbackID] ||
        ![bound[3] isEqual:currentURI] || ![bound[4] isEqual:currentUID] ||
        [bound[5] unsignedLongLongValue] != control) {
        naturalContextCaptureNote(@"noFreshWitness", @"no-exact-fresh-queue-witness"); return;
    }

    NSData *contextBytes = [payload subdataWithRange:NSMakeRange(wire.contextOffset, wire.contextLength)];
    NSString *contextClassName = @"ESPContext";
    id contextClass = (id)objc_getClass(contextClassName.UTF8String);
    id parsed = nil;
    @try { parsed = ((id(*)(id,SEL,id,id))objc_msgSend)(contextClass, NSSelectorFromString(@"parseFromData:error:"), contextBytes, NULL); }
    @catch (__unused NSException *exception) { naturalContextCaptureNote(@"malformed", @"native-context-parse-exception"); return; }
    NSString *wireContextURI = nil;
    @try { wireContextURI = [parsed valueForKey:@"uri"]; }
    @catch (__unused NSException *exception) { naturalContextCaptureNote(@"malformed", @"native-context-uri-unavailable"); return; }
    if (!parsed || ![wireContextURI isKindOfClass:NSString.class]) {
        naturalContextCaptureNote(@"malformed", @"native-context-parse-failed"); return;
    }
    if (![wireContextURI isEqual:contextURI]) {
        naturalContextCaptureNote(@"mismatch", @"context-uri-mismatch"); return;
    }

    // The generated parser may take time. Rebind both playback identity and the
    // already-accepted queue witness before retaining any bytes; never refresh it here.
    SPTPlayerState *afterParse = SGPlayerState();
    SPTPlayerTrack *afterTrack = afterParse.track;
    NSDictionary *afterQueue = [sg_refreshQueue witness];
    NSArray *afterBound = [afterQueue[@"boundIdentity"] isKindOfClass:NSArray.class] ? afterQueue[@"boundIdentity"] : nil;
    if (![text(afterParse.sessionID) isEqual:session] || ![SGURIString(afterParse.contextURI) isEqual:contextURI] ||
        ![text(afterParse.playbackId) isEqual:playbackID] || ![SGURIString(afterTrack.URI) isEqual:currentURI] ||
        ![text(afterTrack.UID) isEqual:currentUID] || SGAutoDJControlEpochRead() != control || afterBound.count != 6 ||
        ![afterQueue[@"acceptedGeneration"] isEqual:queue[@"acceptedGeneration"]] ||
        ![afterBound isEqual:bound]) {
        naturalContextCaptureNote(@"mismatch", @"binding-changed-during-context-parse"); return;
    }
    naturalContextCaptureNote(@"accepted", @"accepted-awaiting-atomic-file");

    NSData *stable = [contextBytes copy];
    NSMutableDictionary *manifest = [@{
        @"schema": @1, @"readOnly": @YES, @"source": @"natural-ContextPlayer.UpdateContext-field-2",
        @"capturedAtUptime": @(now), @"contextBytes": @(stable.length),
        @"sessionID": session, @"contextURI": contextURI, @"playbackID": playbackID,
        @"currentURI": currentURI, @"currentUID": currentUID, @"controlRevision": @(control),
        @"queueWitnessAcceptedGeneration": queue[@"acceptedGeneration"] ?: @0,
        @"queueRevision": queue[@"queueRevision"] ?: @"", @"queueWitnessReceivedAt": @(received),
        @"automaticRestore": @NO, @"bindingScope": @"capture-time-only",
        @"notRestoreAuthorization": @YES
    } mutableCopy];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(stable.bytes, (CC_LONG)stable.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; ++i) [hex appendFormat:@"%02x", digest[i]];
    manifest[@"contextSHA256"] = hex;

    os_unfair_lock_lock(&sg_naturalContextCaptureLock);
    uint64_t generation = ++sg_naturalContextCaptureGeneration;
    os_unfair_lock_unlock(&sg_naturalContextCaptureLock);
    NSString *captureID = NSUUID.UUID.UUIDString;
    manifest[@"captureID"] = captureID;
    manifest[@"initialModeCleanupSubmittedAtCapture"] = @(sg_initialModeCleanupSubmitted);
    manifest[@"initialModeSubmittedAtCapture"] = @(sg_initialModeSubmittedAt);
    manifest[@"initialModeStateAtCapture"] = sg_initialModeState ?: @"idle";
    NSDictionary *immutableManifest = [manifest copy];
    if (!sg_naturalContextCaptureQueue)
        sg_naturalContextCaptureQueue = dispatch_queue_create("com.spotifyglass.autodj.current-context-capture", DISPATCH_QUEUE_SERIAL);
    dispatch_async(sg_naturalContextCaptureQueue, ^{
        os_unfair_lock_lock(&sg_naturalContextCaptureLock);
        BOOL latest = generation == sg_naturalContextCaptureGeneration;
        os_unfair_lock_unlock(&sg_naturalContextCaptureLock);
        if (!latest) { naturalContextCaptureNote(@"superseded", @"newer-capture-superseded-this-candidate"); return; }
        NSString *relative = @"Library/Caches/spotifyglass-driver/current-context-update";
        NSString *root = [NSHomeDirectory() stringByAppendingPathComponent:relative];
        NSString *staging = [root stringByAppendingPathComponent:[@".pending-" stringByAppendingString:captureID]];
        NSString *directory = [root stringByAppendingPathComponent:[@"candidate-" stringByAppendingString:captureID]];
        NSError *writeError = nil;
        if (![NSFileManager.defaultManager createDirectoryAtPath:staging withIntermediateDirectories:YES attributes:nil error:&writeError]) {
            naturalContextCaptureNote(@"persistFailure", @"capture-directory-create-failed"); return;
        }
        NSDictionary *protected = @{NSFileProtectionKey: NSFileProtectionCompleteUntilFirstUserAuthentication};
        [NSFileManager.defaultManager setAttributes:protected ofItemAtPath:staging error:NULL];
        NSString *contextPath = [staging stringByAppendingPathComponent:@"context.pb"];
        if (![stable writeToFile:contextPath options:NSDataWritingAtomic error:&writeError]) { [NSFileManager.defaultManager removeItemAtPath:staging error:NULL]; naturalContextCaptureNote(@"persistFailure", @"context-file-write-failed"); return; }
        [NSFileManager.defaultManager setAttributes:protected ofItemAtPath:contextPath error:NULL];
        NSData *json = [NSJSONSerialization dataWithJSONObject:immutableManifest options:NSJSONWritingPrettyPrinted error:&writeError];
        if (!json || ![json writeToFile:[staging stringByAppendingPathComponent:@"manifest.json"] options:NSDataWritingAtomic error:&writeError]) {
            [NSFileManager.defaultManager removeItemAtPath:staging error:NULL]; naturalContextCaptureNote(@"persistFailure", @"manifest-write-failed"); return;
        }
        [NSFileManager.defaultManager setAttributes:protected ofItemAtPath:[staging stringByAppendingPathComponent:@"manifest.json"] error:NULL];
        if (![NSFileManager.defaultManager moveItemAtPath:staging toPath:directory error:&writeError]) { [NSFileManager.defaultManager removeItemAtPath:staging error:NULL]; naturalContextCaptureNote(@"persistFailure", @"atomic-candidate-publish-failed"); return; }
        // Atomic per-candidate directory publication keeps bytes and provenance paired.
        // Retain only the new latest candidate after its complete directory exists.
        NSArray *existing = [NSFileManager.defaultManager contentsOfDirectoryAtPath:root error:NULL];
        for (NSString *name in existing) if ([name hasPrefix:@"candidate-"] && ![name isEqualToString:[directory lastPathComponent]])
            [NSFileManager.defaultManager removeItemAtPath:[root stringByAppendingPathComponent:name] error:NULL];
        os_unfair_lock_lock(&sg_naturalContextCaptureLock);
        if (generation == sg_naturalContextCaptureGeneration) sg_naturalContextCaptureStatus = @{
            @"capturedForEvidence": @YES, @"bindingScope": @"capture-time-only", @"contextBytes": @(stable.length), @"contextSHA256": hex,
            @"relativeDirectory": [relative stringByAppendingPathComponent:[directory lastPathComponent]], @"captureGeneration": @(generation),
            @"captureID": captureID
        };
        os_unfair_lock_unlock(&sg_naturalContextCaptureLock);
        naturalContextCaptureNote(@"persisted", @"persisted-capture-time-evidence");
    });
}
#endif
static BOOL canPresentCurrentMix(void) {
    BOOL accepted=sg_presentedPair && ![sg_presentedPair[@"observationOnly"] boolValue];
    return SGAutoDJCanPresentPair(SGHidden(SGKeyLossless),SGSingBlocksAutoDJ(),accepted);
}
static BOOL mixPresentationEnvironmentMatches(SPTPlayerState *state) {
    NSArray *route=mixOutputRouteIdentity();
    AudioUnit output=SGPlayerMusicOutput();
    // Spotify can briefly detach the local output on promotion. SpeedAllowed
    // reads that same output, so it cannot validate locality during this gap.
    BOOL sameOutput = state.isLoading || (output && output==sg_mixPresentationOutput && SGPlayerSpeedAllowed());
    return sg_presentedPair && state && SGFlag(SGKeyAutoMix,NO) && SGAutoMixCurrentStyle()==SGAutoMixBeatMatched &&
        SGAutoDJControlEpochRead()==[sg_presentedPair[@"controlRevision"]unsignedLongLongValue] &&
        ((sg_mixPresentationOutput && sameOutput) || portableLocalRoute(state)) &&
        canPresentCurrentMix() && route.count && [route isEqual:sg_mixPresentationRoute] &&
        [text(state.sessionID)isEqual:sg_presentedPair[@"sessionID"]] &&
        [SGURIString(state.contextURI)isEqual:sg_presentedPair[@"contextURI"]];
}
static void retainDryAccentOnRebind(SPTPlayerState *state, AudioUnit output, BOOL incoming);
static BOOL rebindMixPresentationOutputForExactOccurrence(SPTPlayerState *state) {
    if (!sg_presentedPair || !state || !SGFlag(SGKeyAutoMix,NO) ||
        SGAutoMixCurrentStyle()!=SGAutoMixBeatMatched ||
        SGAutoDJControlEpochRead()!=[sg_presentedPair[@"controlRevision"]unsignedLongLongValue] ||
        !canPresentCurrentMix() ||
        ![text(state.sessionID)isEqual:sg_presentedPair[@"sessionID"]] ||
        ![SGURIString(state.contextURI)isEqual:sg_presentedPair[@"contextURI"]]) return NO;
    NSArray *route=mixOutputRouteIdentity();
    AudioUnit output=SGPlayerMusicOutput();
    if (!output || output==sg_mixPresentationOutput || !route.count ||
        ![route isEqual:sg_mixPresentationRoute]) return NO;
    NSString *uri=SGURIString(state.track.URI), *uid=text(state.track.UID), *playback=text(state.playbackId);
    BOOL outgoing=[uri isEqual:sg_presentedPair[@"uri"]] && [uid isEqual:sg_presentedPair[@"uid"]] &&
        [playback isEqual:sg_presentedPair[@"playbackID"]];
    BOOL incoming=[uri isEqual:sg_presentedPair[@"nextURI"]] && [uid isEqual:sg_presentedPair[@"nextUID"]] &&
        playback.length && ![playback isEqual:sg_presentedPair[@"playbackID"]];
    if ((!outgoing && !incoming) || state.isPaused || !state.isPlaying) return NO;
    // An AudioUnit recreation invalidates the prior PCM witness history. Keep
    // the exact pair bound on the same route, then let fresh PCM or native
    // provider evidence independently establish the Mixing onset.
    retainDryAccentOnRebind(state,output,incoming);
    if (sg_witnessPrimed) SGMixAudioWitnessStop();
    sg_witnessPrimed=NO;
    sg_lastMixWitnessTicks=0;
    sg_mixBeganAt=sg_mixingShownAt=sg_nativeMixBeganAt=0;
    SGDJAccentStop();
    sg_mixPresentationOutput=output;
    return YES;
}
static BOOL mixPresentationScopeMatches(SPTPlayerState *state) {
    return mixPresentationEnvironmentMatches(state) && state.isPlaying &&
        !state.isPaused && !state.isLoading;
}

static BOOL mixPresentationIncoming(SPTPlayerState *state) {
    NSString *playbackID=text(state.playbackId);
    return mixPresentationEnvironmentMatches(state) && (playbackID.length || state.isLoading) &&
        (state.isLoading || ![playbackID isEqual:sg_presentedPair[@"playbackID"]]) &&
        (!sg_promotedPlaybackID || [playbackID isEqual:sg_promotedPlaybackID] || state.isLoading) &&
        !state.isPaused && (state.isLoading || state.isPlaying) &&
        [SGURIString(state.track.URI)isEqual:sg_presentedPair[@"nextURI"]] &&
        ([text(state.track.UID)isEqual:sg_presentedPair[@"nextUID"]] ||
         (state.isLoading && !text(state.track.UID).length && [sg_presentedPair[@"nextURI"] length] &&
          ![sg_presentedPair[@"uri"] isEqual:sg_presentedPair[@"nextURI"]]));
}

static BOOL mixPresentationOutgoingOccurrenceMatches(SPTPlayerState *state) {
    return state && mixPresentationScopeMatches(state) &&
        [text(state.playbackId)isEqual:sg_presentedPair[@"playbackID"]] &&
        [SGURIString(state.track.URI)isEqual:sg_presentedPair[@"uri"]] &&
        [text(state.track.UID)isEqual:sg_presentedPair[@"uid"]];
}

static double mixPresentationCueSeconds(SPTPlayerState *state) {
    double cue=[sg_presentedPair[@"startAms"]doubleValue]/1000.;
    double duration=[sg_presentedPair[@"durationMs"]doubleValue]/1000.;
    double lead=MAX(12.,duration+2.);
    if (cue==0 && state.duration>0) cue=MAX(0.,state.duration-lead);
    return cue;
}
static BOOL nativePlannedOverlapWindowActive(SPTPlayerState *state) {
    if (!sg_presentedPair || !sg_nativeMixBeganAt || !mixPresentationIncoming(state) ||
        ![text(state.playbackId)isEqual:sg_promotedPlaybackID]) return NO;
    return SGAutoDJNativeExecutionOverlapInWindow(1,1,1,
        [sg_presentedPair[@"startAms"]doubleValue]/1000.,
        [sg_presentedPair[@"startBms"]doubleValue]/1000.,
        [sg_presentedPair[@"durationMs"]doubleValue]/1000.,
        SGSingSourcePosition(state),
        [sg_presentedPair[@"incomingEndSeconds"]doubleValue]-[sg_presentedPair[@"startBms"]doubleValue]/1000.);
}

static BOOL nativeExecutingOverlapActive(SPTPlayerState *state) {
    // Once exact execution and cue evidence has started the badge, keep that
    // evidence latched for this promoted occurrence through its bounded fade.
    if (sg_nativeMixBeganAt) return nativePlannedOverlapWindowActive(state);
    if (!sg_presentedPair || !sg_promotedAt || !mixPresentationIncoming(state)) return NO;
    NSDictionary *from=@{ @"sessionID":sg_presentedPair[@"sessionID"],
        @"contextURI":sg_presentedPair[@"contextURI"], @"playbackID":sg_presentedPair[@"playbackID"],
        @"uri":sg_presentedPair[@"uri"], @"uid":sg_presentedPair[@"uid"],
        @"controlRevision":sg_presentedPair[@"controlRevision"] };
    NSDictionary *to=@{ @"sessionID":sg_presentedPair[@"sessionID"],
        @"contextURI":sg_presentedPair[@"contextURI"], @"playbackID":text(state.playbackId),
        @"uri":SGURIString(state.track.URI)?:@"", @"uid":text(state.track.UID),
        @"controlRevision":sg_presentedPair[@"controlRevision"] };
    NSDictionary *projection=incomingProjectionAtPromotion(from,to);
    NSDictionary *event=[projection[@"providerConsumptionEvent"]isKindOfClass:NSDictionary.class]?
        projection[@"providerConsumptionEvent"]:@{};
    BOOL exactPair=[projection[@"exactPromotionPairMatchesPlan"]isEqual:@YES] &&
        [event[@"planID"]isEqual:projection[@"planID"]] &&
        [event[@"controlRevision"]isEqual:sg_presentedPair[@"controlRevision"]] &&
        [event[@"outgoingURI"]isEqual:sg_presentedPair[@"uri"]] &&
        [event[@"outgoingUID"]isEqual:sg_presentedPair[@"uid"]] &&
        [event[@"incomingURI"]isEqual:sg_presentedPair[@"nextURI"]] &&
        [event[@"incomingUID"]isEqual:sg_presentedPair[@"nextUID"]];
    BOOL returnedMap=[projection[@"providerReturnedCopyObserved"]isEqual:@YES] &&
        [event[@"returnedCopyMapVerified"]isEqual:@YES] &&
        [event[@"rendererVerified"]isEqual:@NO];
    NSDictionary *metadata=completeTrackMetadata(state.track.metadata);
    id cue=metadata[@"automix.fade_in_cuepoint.position"];
    NSNumber *expectedCue=sg_presentedPair[@"startBms"];
    BOOL cueMetadataMatches=[cue isKindOfClass:NSString.class] && [expectedCue isKindOfClass:NSNumber.class] &&
        [cue isEqualToString:expectedCue.stringValue];
    BOOL plannedZeroCue=[expectedCue isKindOfClass:NSNumber.class] && expectedCue.doubleValue==0.;
    BOOL metadataAbsentOrZero=!cue || ([cue isKindOfClass:NSString.class] && [cue isEqualToString:@"0"]) ||
        ([cue isKindOfClass:NSNumber.class] && [cue isEqualToNumber:@0]);
    BOOL zeroCueDefault=SGAutoDJNativeZeroIncomingCueDefaultAllowed(plannedZeroCue,metadataAbsentOrZero,
        [sg_presentedPair[@"nativeOutgoingCueReadback"] isEqual:@YES]);
    BOOL cueMatches=cueMetadataMatches||zeroCueDefault;
    return SGAutoDJNativeExecutionOverlapInWindow(exactPair,returnedMap,cueMatches,
        [sg_presentedPair[@"startAms"]doubleValue]/1000.,
        [sg_presentedPair[@"startBms"]doubleValue]/1000.,
        [sg_presentedPair[@"durationMs"]doubleValue]/1000.,
        SGSingSourcePosition(state),
        [sg_presentedPair[@"incomingEndSeconds"]doubleValue]-[sg_presentedPair[@"startBms"]doubleValue]/1000.);
}

static BOOL mixPresentationPairWindowContainsOutgoing(SPTPlayerState *state) {
    if (!mixPresentationOutgoingOccurrenceMatches(state)) return NO;
    double cue=mixPresentationCueSeconds(state);
    double duration=[sg_presentedPair[@"durationMs"]doubleValue]/1000.;
    double position=SGSingSourcePosition(state);
    return SGAutoDJPresentationGraceWindowContains(cue,duration,position);
}

static id presentationNextTrack(SPTPlayerState *state) {
    SPTPlayerTrack *head=state.future.firstObject;
    if (state.future.count<2 || ![head isKindOfClass:objc_getClass("SPTPlayerTrack")] ||
        !text(head.UID).length || ![head.UID isEqual:state.track.UID] ||
        ![head.URI isEqual:state.track.URI] || [head.provider isEqual:@"queue"]) return head;
    return state.future[1];
}
static BOOL mixPresentationFutureMatchesPair(SPTPlayerState *state) {
    id next=presentationNextTrack(state);
    return [next isKindOfClass:objc_getClass("SPTPlayerTrack")] &&
        [SGURIString(((SPTPlayerTrack *)next).URI)isEqual:sg_presentedPair[@"nextURI"]] &&
        [text(((SPTPlayerTrack *)next).UID)isEqual:sg_presentedPair[@"nextUID"]];
}

// The B solo curve can outlive A's presentation transaction. Pin it to the
// actual playing occurrence, output and transport control revision independently.
static NSArray *sg_lastTempoOutgoing;
static NSTimer *sg_tempoGuard;
static BOOL tempoTransportAvailable(SPTPlayerState *state) {
    return state && state.isPlaying && !state.isPaused && !state.isLoading &&
        !sg_queueEditPending && SGFlag(SGKeyAutoMix,NO) && SGAutoMixCurrentStyle()==SGAutoMixBeatMatched &&
        SGPlayerSpeedAllowed() && fabs(SGPlayerSpeed()-1.)<.001 && fabs(SGPlayerPitch())<.001 &&
        !SGHidden(SGKeyLossless) && !SGSingBlocksAutoDJ();
}

// The recommendation path already transfers the replayed B envelope.
// A manual or catalogue refresh can instead leave fields from the previous
// cue in the player. Bind one immutable before/after pair per receipt.
static void bindMaterializedEnvelope(NSDictionary *ready,SPTPlayerState *state) {
    NSDictionary *envelope=ready[@"incomingEnvelope"];
    if (!envelope || sg_boundEnvelope==envelope || sg_mixBeganAt || sg_promotedAt ||
        ![ready[@"nativeOutgoingCueReadback"] isEqual:@YES] || ![ready[@"nativeRateB"] isEqual:@1] ||
        !tempoTransportAvailable(state) || !mixPresentationOutgoingOccurrenceMatches(state) ||
        !mixPresentationFutureMatchesPair(state)) return;
    double untilCue=[ready[@"startAms"] doubleValue]/1000.-SGSingSourcePosition(state);
    if (!isfinite(untilCue) || untilCue<=.5) return;
    NSString *error=SGAutoDJIncomingTransitionArm([ready[@"controlRevision"] unsignedLongLongValue],
        [ready[@"uri"] UTF8String],[ready[@"uid"] UTF8String],[ready[@"nextURI"] UTF8String],
        [ready[@"nextUID"] UTF8String],untilCue+[ready[@"durationMs"] doubleValue]/1000.+60.,
        envelope[@"original"],envelope[@"selected"]);
    if (![error isEqual:@"pending-provider-busy"]) sg_boundEnvelope=envelope;
}

// Only prepare the outgoing track. The incoming solo must remain at source speed.
static void beginOutgoingTempo(SPTPlayerState *state, NSDictionary *pair, NSArray *route) {
    // A short transition has no runway for a second time-stretch before the
    // cue. Keep the source at normal speed and leave the overlap to the player.
    if ([pair[@"durationMs"] doubleValue]<9000 || SGDJAccentArmed()) return;
    NSDictionary *tempos=pair[@"tempoBridge"];
    if (![tempos isKindOfClass:NSDictionary.class] || !tempos.count ||
        ![tempos[@"outgoingBPM"] isKindOfClass:NSNumber.class] || ![tempos[@"incomingBPM"] isKindOfClass:NSNumber.class] ||
        !tempoTransportAvailable(state) || !text(state.playbackId).length) return;
    SGAutoDJTempoCurve curve=SGAutoDJTempoCurveMake([tempos[@"outgoingBPM"] doubleValue],
        [tempos[@"incomingBPM"] doubleValue], [pair[@"nativeRateA"] doubleValue],
        [pair[@"nativeRateB"] doubleValue], [pair[@"isBeatmatched"] boolValue], false);
    if (!curve.seconds) return;
    double position=SGSingSourcePosition(state);
    if (!isfinite(position) || position < 0) return;
    {
        if (!mixPresentationOutgoingOccurrenceMatches(state) || !mixPresentationFutureMatchesPair(state) ||
            [pair[@"nativeOutgoingCueReadback"] isEqual:@NO] || sg_mixBeganAt ||
            !sg_witnessPrimed || SGMixAudioWitnessConfirmedTicks(SGPlayerSourceEpoch())) return;
        double cue=[pair[@"startAms"] doubleValue]/1000.;
        double remaining=cue-position;
        if (!isfinite(cue) || cue > state.duration || remaining > curve.seconds ||
            remaining < 2.5) return;
        // Accommodate a late admission/seek and one scheduling quantum. End
        // before the validated native overlap, even with timer jitter.
        curve.seconds=remaining-.10;
    }
    NSString *playback=[text(state.playbackId) copy], *uri=[SGURIString(state.track.URI) copy];
    NSString *uid=[text(state.track.UID) copy], *session=[text(state.sessionID) copy];
    NSString *context=[SGURIString(state.contextURI) copy];
    if (!session.length || !context.length || !uid.length || !uri.length) return;
    NSArray *key=@[session,context,playback,uri,uid,pair[@"controlRevision"],pair[@"nextUID"]];
    if ([key isEqual:sg_lastTempoOutgoing]) return;
    AudioUnit output=SGPlayerMusicOutput();
    uint64_t epoch=SGPlayerSourceEpoch(), revision=SGAutoDJControlEpochRead();
    if (!output || !epoch || !route.count || ![route isEqual:mixOutputRouteIdentity()] || revision!=[pair[@"controlRevision"] unsignedLongLongValue]) return;
    sg_lastTempoOutgoing=key;
    [sg_tempoGuard invalidate];
    SGAutoDJTempoOutputStart(output,epoch,revision,curve);
    double started=NSProcessInfo.processInfo.systemUptime;
    // repeats: the transport can drift between playback events; ends at the end of the curve or on interruption
    // timer: exact (stop tempo changes on the first invalid tick)
    sg_tempoGuard=[NSTimer timerWithTimeInterval:.1 repeats:YES block:^(NSTimer *timer) {
        SPTPlayerState *live=SGPlayerState();
        double elapsed=NSProcessInfo.processInfo.systemUptime-started;
        BOOL valid=SGAutoDJTempoOutputArmed() && elapsed<=curve.seconds+.25 &&
            SGPlayerMusicOutput()==output && SGPlayerSourceEpoch()==epoch && SGAutoDJControlEpochRead()==revision &&
            tempoTransportAvailable(live) && [text(live.playbackId) isEqual:playback] &&
            [SGURIString(live.track.URI) isEqual:uri] && [text(live.track.UID) isEqual:uid] &&
            [text(live.sessionID) isEqual:session] && [SGURIString(live.contextURI) isEqual:context] &&
            [route isEqual:mixOutputRouteIdentity()] && fabs(SGSingSourcePosition(live)-position-elapsed)<.45;
        if (valid) valid=mixPresentationPairsEquivalent(pair,sg_presentedPair) &&
            mixPresentationFutureMatchesPair(live) && !sg_mixBeganAt && !SGMixAudioWitnessConfirmedTicks(epoch);
        if (!valid) {
            // New source, seek or output: pass its first sample intact. A
            // superseded plan on the same continuous audio can release softly.
            BOOL continuous=live.isPlaying && !live.isPaused && !live.isLoading &&
                SGPlayerSourceEpoch()==epoch && SGPlayerMusicOutput()==output &&
                SGAutoDJControlEpochRead()==revision && [text(live.playbackId) isEqual:playback] &&
                [text(live.track.UID) isEqual:uid] && [route isEqual:mixOutputRouteIdentity()] &&
                fabs(SGSingSourcePosition(live)-position-elapsed)<.45;
            if (continuous) SGAutoDJTempoOutputRelease(); else SGAutoDJTempoOutputStop();
            [timer invalidate];
        }
    }];
    [NSRunLoop.mainRunLoop addTimer:sg_tempoGuard forMode:NSRunLoopCommonModes];
}

static double sg_readySeekUntil, sg_foregroundReadyUntil;

// Count only closely spaced, distinct two-source detections. Never infer
// audio duration from the badge, a loading stall or a planned fade length.
static double sg_verifiedSeconds, sg_evidenceAt, sg_replayUntil;
static NSDictionary *sg_replayPair;
static NSArray *sg_replayRoute;
static BOOL sg_votedSkip;
static NSString *sg_accentStyle, *sg_replayStyle;
static NSDictionary *sg_overlapProfile;
static BOOL sg_accentAttempted,sg_balanceAttempted;
static NSDictionary *sg_preparedStems, *sg_preparePair, *sg_onePair;
static NSString *sg_oneStyle, *sg_prepareStyle, *sg_stemMessage;
static NSUInteger sg_prepareSerial;
static NSDictionary *activeProfile(NSDictionary *pair) {
    NSDictionary *p=SGDJPairProfile(pair[@"uri"],pair[@"nextURI"]);
    if (!sg_oneStyle || !mixPresentationPairsEquivalent(pair,sg_onePair)) return p;
    NSMutableDictionary *override=[p mutableCopy];
    override[@"style"]=sg_oneStyle;
    return override;
}
static void prepareStemsIfNeeded(NSDictionary *pair) {
    if (!pair || [pair[@"observationOnly"] boolValue] || sg_mixBeganAt ||
        mixPresentationPairsEquivalent(sg_preparePair,pair)) return;
    NSUInteger serial=++sg_prepareSerial;
    sg_preparePair=pair;
    sg_preparedStems=nil; sg_prepareStyle=nil; sg_stemMessage=nil;
    NSDictionary *profile=activeProfile(pair);
    NSString *requested=profile[@"style"];
    BOOL automatic=[requested isEqual:@"Automatic"];
    if (!automatic && !SGDJStemKind(requested)) return;
    if (!pair[@"dj"] || ![pair[@"dj"] count] || !SGDJMatchedFile(pair[@"uri"]) || !SGDJMatchedFile(pair[@"nextURI"])) {
        if (!automatic && ![requested isEqual:pair[@"transitionStyle"]]) sg_stemMessage=SGDJPlayableArrangement(pair,profile) ?
            @"Live stereo arrangement. Separate vocal and backing tracks are unavailable." :
            @"No room for a stereo arrangement on this transition.";
        return;
    }
    NSString *style=SGDJPick(pair,profile,YES);
    if (!SGDJStemKind(style)) {
        if (!automatic) sg_stemMessage=SGDJPlayableArrangement(pair,profile) ?
            @"Live stereo arrangement. This cue does not fit separated tracks." :
            @"No compatible vocal or drop cue for this pair.";
        return;
    }
    sg_prepareStyle=style;
    sg_stemMessage=@"Preparing separated vocals and backing…";
    BOOL (^current)(void)=^BOOL{
        return serial==sg_prepareSerial && mixPresentationPairsEquivalent(pair,sg_presentedPair) &&
            !sg_queueEditPending && !sg_mixBeganAt;
    };
    SGSingPrepareDJ(pair,style,[profile[@"intensity"] floatValue],current,^(NSDictionary *result,NSString *reason) {
        if (!current()) return;
        sg_preparedStems=result;
        sg_stemMessage=result ? @"Separated mix ready. Playback sync will be checked at the cue." : reason;
        SGAutoDJReportStage(@"stemMix",sg_stemMessage);
    });
}
static void alignProbe(uint64_t token,NSData *ref,int attempts) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,40*NSEC_PER_MSEC),dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        int status=SGDJStemAlign(token,ref.bytes,(unsigned)(ref.length/sizeof(float)));
        if (!status && attempts>0) { alignProbe(token,ref,attempts-1); return; }
        dispatch_async(dispatch_get_main_queue(),^{
            if (token!=[sg_preparedStems[@"token"] unsignedLongLongValue]) return;
            SGAutoDJReportStage(@"stemSync",status==1 ? @"aligned" : @"recording not confirmed · native playback retained");
        });
    });
}
static NSString *heardMixStyle(void) {
    return sg_accentStyle && SGDJAccentChangedFrames() ? sg_accentStyle :
        (sg_presentedPair[@"transitionStyle"] ?: @"Automatic");
}
// The PCM witness is authoritative for the Mixing label, but can arrive
// after a short transition has already reached solo. An admitted, unchanged
// outgoing cue can schedule a bus accent directly on its own source clock.
static SGDJAccentClock sg_accentClock;
static BOOL sg_scheduledAtCue;
static BOOL sg_retriedDryCue;
// Only a scheduled bus effect inside an admitted overlap is eligible.
// A replacement unit must establish fresh two-source evidence before
// the original capture deadline, even if the UI still shows Mixing.
static uint64_t sg_overlapAccentRequest;
static SGDJAccentPlan sg_overlapAccentPlan;
static double sg_overlapCaptureAt;
static double sg_pendingRollTail;
static AudioUnit sg_retryAccentOutput;
static void retainDryAccentOnRebind(SPTPlayerState *state, AudioUnit output, BOOL incoming) {
    sg_retryAccentOutput=NULL;
    if (!sg_overlapAccentRequest || sg_retriedDryCue || sg_scheduledAtCue || !sg_accentAttempted ||
        !sg_witnessPrimed || !sg_accentStyle || !sg_overlapProfile ||
        ![sg_presentedPair[@"nativeOutgoingCueReadback"] boolValue] ||
        [sg_presentedPair[@"observationOnly"] boolValue] ||
        !tempoTransportAvailable(state) || SGAutoDJTempoOutputArmed() ||
        SGMixAudioWitnessIncomingSolo(SGPlayerSourceEpoch()) ||
        NSProcessInfo.processInfo.systemUptime>=sg_overlapCaptureAt) return;
    if (incoming) {
        if (sg_promotedPlaybackID && ![text(state.playbackId) isEqual:sg_promotedPlaybackID]) return;
    } else if (sg_promotedAt || !mixPresentationFutureMatchesPair(state)) return;
    if (!SGDJAccentCancelIfStillDry(sg_overlapAccentRequest)) return;
    sg_retriedDryCue=YES;
    sg_retryAccentOutput=output;
    SGAutoDJReportStage(@"liveAccent",@"output changed · waiting for fresh overlap");
}
// The player may decline every two-track recipe. Honor an explicit single-bus
// effect on the verified outgoing occurrence only. Never create a ready receipt,
// label, or two-deck success record for a solo ending.
static void startProtectedAccent(NSDictionary *pair, NSDictionary *profile, SGDJAccentPlan plan, double tolerance, double rollTail) {
    SGDJAccent kind=plan.kind;
    float depth=[profile[@"intensity"] floatValue];
    float protection=0.f;
    double voice=[pair[@"dj"][@"fillVoice"] doubleValue];
    // The playback pulse may already have been converted to source
    // time on promotion or on rebind. Validate the score against its
    // original pulse so the unknown singer stays protected in both cases.
    double motion=SGDJMotionEnd(pair,kind,SGDJAccentPeriod(pair),
        [pair[@"durationMs"] doubleValue]*.001/([pair[@"nativeRateA"] doubleValue] ?: 1.));
    if (motion>0. && [profile[@"style"] isEqual:@"Automatic"]) {
        // The other voice is unknown. Keep the lead band stable through
        // the sweep and preserve the side movement and full source time.
        protection=.82f;
        depth*=.75f;
    }
    BOOL halfGate=kind==SGDJGate && [pair[@"dj"][@"gateHalfBeat"] boolValue];
    double nominalPulse=halfGate ? 2.*plan.period : plan.period;
    double requestedPulse=[pair[@"dj"][@"shortFillPulse"] doubleValue];
    // Rebinds retain the rendered pulse. Validate the corresponding
    // score pulse before lifting protection on a confirmed short rest.
    if (plan.cycles==3 && requestedPulse>0. && [pair[@"isBeatmatched"] boolValue] &&
        fabs(nominalPulse-requestedPulse*[pair[@"nativeRateA"] doubleValue])<.0001)
        nominalPulse=requestedPulse;
    BOOL hasBriefRest=plan.cycles==3 && SGDJBriefFillEnd(pair,kind,nominalPulse,
        [pair[@"durationMs"] doubleValue]*.001/([pair[@"nativeRateA"] doubleValue] ?: 1.))>0.;
    BOOL fullRoll=kind==SGDJRoll && plan.cycles==5 && SGDJFullRollEnd(pair,SGDJAccentPeriod(pair),
        [pair[@"durationMs"] doubleValue]*.001/([pair[@"nativeRateA"] doubleValue] ?: 1.))>0.;
    if (hasBriefRest || fullRoll) voice=0.;
    else if (kind==SGDJRoll || kind==SGDJSpin || kind==SGDJTape || kind==SGDJReverse)
        voice=fmax(voice,[pair[@"dj"][@"captureVoice"] doubleValue]);
    if (![pair[@"dj"][@"measuredVoice"] boolValue] &&
        (kind==SGDJTape || kind==SGDJSpin || kind==SGDJReverse || kind==SGDJFake))
        voice=fmax(.46,voice); // Never replace a whole word on uncertain material.
    if (voice>.12 && (kind==SGDJRoll || kind==SGDJTape || kind==SGDJSpin ||
        kind==SGDJFake || kind==SGDJReverse || kind==SGDJDrop || kind==SGDJGate)) {
        BOOL destructive=kind==SGDJSpin || kind==SGDJTape || kind==SGDJReverse || kind==SGDJFake;
        depth*=1.f-(float)fmin(.40,voice*.50);
        protection=(float)fmin(1.,voice*1.7)*(destructive ? .64f : .32f);
    }
    // A rapid roll on the full stereo bus can mask the last syllable.
    // Preserve more of the centre when a line spans the fill. Leave
    // percussion and the stereo sides pulsing at the selected intensity.
    if (kind==SGDJRoll || kind==SGDJGate) {
        NSDictionary *d=pair[@"dj"];
        BOOL complete=[d[@"voiceRowsA"] integerValue]>0 && [d[@"voiceRowsB"] integerValue]>0;
        float floor=complete ? .0f : .36f;
        // An exact short rest has already been checked against both
        // decks, including the rate-adjusted pulse. Keep all four chops
        // distinct. Under a short vocal tag, protect the centre instead.
        if (hasBriefRest || fullRoll) floor=.30f;
        if (plan.cycles==4 && SGDJVocalRollEnd(pair,profile[@"style"],kind,2.*plan.period,
            [pair[@"durationMs"] doubleValue]*.001)>0.) floor=.92f;
        if ([d[@"sparsePickup"] doubleValue]>0.) floor=kind==SGDJRoll ? .78f : .67f;
        protection=fmaxf(protection,fmaxf(floor,(float)fmin(.72,1.12*voice)));
    }
    SGDJAccentStartOnPulseWithRollBass(SGPlayerMusicOutput(),SGPlayerSourceEpoch(),SGAutoDJControlEpochRead(),
                                      plan,depth,protection,tolerance,fullRoll ? rollTail : 0.);
}
static void resumeDryAccentOnOverlap(SPTPlayerState *state) {
    AudioUnit output=sg_retryAccentOutput;
    sg_retryAccentOutput=NULL;
    if (!output || output!=SGPlayerMusicOutput() || output!=sg_mixPresentationOutput ||
        !tempoTransportAvailable(state) || SGAutoDJTempoOutputArmed() || SGDJAccentArmed() ||
        SGDJAccentWetFrames() || SGDJAccentChangedFrames() ||
        SGMixAudioWitnessIncomingSolo(SGPlayerSourceEpoch()) ||
        [sg_presentedPair[@"controlRevision"] unsignedLongLongValue]!=SGAutoDJControlEpochRead()) return;
    BOOL incoming=mixPresentationIncoming(state);
    if (!incoming && !(mixPresentationOutgoingOccurrenceMatches(state) && mixPresentationFutureMatchesPair(state))) return;
    double end=incoming ? [sg_presentedPair[@"incomingEndSeconds"] doubleValue] :
        ([sg_presentedPair[@"startAms"] doubleValue]+[sg_presentedPair[@"durationMs"] doubleValue])/1000.;
    double rate=[sg_presentedPair[incoming ? @"nativeRateB" : @"nativeRateA"] doubleValue];
    double position=SGSingSourcePosition(state);
    SGDJAccentPlan plan=sg_overlapAccentPlan;
    plan.wait=sg_overlapCaptureAt-NSProcessInfo.processInfo.systemUptime;
    if (!(rate>0) || !(position>=0) || !SGDJDryAccentFits(plan.wait,plan.period*plan.cycles,(end-position)/rate)) return;
    startProtectedAccent(sg_presentedPair,sg_overlapProfile,plan,0.,0.);
    if (SGDJAccentArmed()) SGAutoDJReportStage(@"liveAccent",
        [NSString stringWithFormat:@"%@ · rearmed before capture · wait %.2f",sg_accentStyle,plan.wait]);
}
static double mixFillEnd(NSDictionary *pair, SGDJAccentPlan *scheduled, double span, NSString *requested) {
    SGDJAccentPlan plan=*scheduled;
    if (plan.kind==SGDJRoll && plan.cycles==5) {
        double end=SGDJFullRollEnd(pair,plan.period,span);
        if (end>0.) return end;
    }
    double brief=SGDJBriefFillEnd(pair,plan.kind,plan.period,span);
    if (brief>0.) {
        if ([pair[@"dj"][@"gateHalfBeat"] boolValue]) scheduled->period*=.5;
        scheduled->cycles=3; // one unmodified subdivision and two audible subdivisions
        return brief;
    }
    NSDictionary *detail=pair[@"dj"];
    double answer=SGDJVocalRollEnd(pair,requested,plan.kind,plan.period,span);
    if (answer>0.) {
        scheduled->period*=.5;
        scheduled->cycles=4; // one dry beat plus three repetitions at the original source tempo
        return answer;
    }
    double motion=SGDJMotionEnd(pair,plan.kind,plan.period,span);
    if (motion>0.) return motion;
    if (plan.kind==SGDJDrop) {
        // Drop Mix already lands on a downbeat near the crossover. A later
        // lyric gap is not a drop. Only a measured attack can move it.
        double attack=[detail[@"pivot"] doubleValue];
        return [detail[@"drop"] boolValue] && attack>=span*.25 && attack<=span*.72 ? attack : 0.;
    }
    double pickup=[detail[@"sparsePickup"] doubleValue];
    if ((plan.kind==SGDJGate || plan.kind==SGDJRoll) && pickup>0. && pickup<span &&
        plan.period>=.30 && plan.period<=.94) {
        // Finish the repetitions on the last pulse before the first
        // sustained line; reserve the phase correction allowance.
        double end=floor((pickup-.18)/plan.period)*plan.period;
        if (end>=plan.period*plan.cycles) return end;
    }
    if (plan.kind==SGDJEcho) {
        double capture=[detail[@"echoCapture"] doubleValue];
        double end=capture+plan.period*plan.cycles;
        if (capture>0. && isfinite(end) && end<span-.08) return end;
    }
    return [detail[@"fillPivot"] doubleValue] ?: [detail[@"pivot"] doubleValue];
}
static void scheduleManualOutro(SPTPlayerState *state,double position) {
    if (sg_accentAttempted || sg_mixBeganAt || !sg_witnessPrimed || sg_queueEditPending ||
        ![sg_presentedPair[@"observationOnly"] boolValue] || SGAutoDJTempoOutputArmed()) return;
    double remaining=state.duration-position;
    if (!(remaining>.7 && remaining<4.9) || !tempoTransportAvailable(state)) return;
    NSDictionary *selection=SGDJSelection();
    NSString *name=selection[@"style"];
    SGDJAccent kind=SGDJKind(name);
    uint64_t epoch=SGPlayerSourceEpoch(),control=SGAutoDJControlEpochRead();
    if (!kind || ![selection[@"playback"] isEqual:sg_presentedPair[@"playbackID"]] ||
        [sg_presentedPair[@"controlRevision"] unsignedLongLongValue]!=control ||
        !mixPresentationOutgoingOccurrenceMatches(state) || !mixPresentationFutureMatchesPair(state)) return;
    SGDJBeatEstimate pulse=SGDJReadBeat(epoch,control);
    if (pulse.bins<30) return;
    // The final outgoing beat is the anchor. Unmeasured fills have a bounded
    // clock subdivision, never reported as a measured tempo or downbeat.
    double period=pulse.period ?: .42;
    unsigned cycles=kind==SGDJDrop ? 4 : 3;
    double wait=remaining-.16-cycles*period;
    if (wait>1.1 || wait<-.06) return;
    if (pulse.period && wait>=pulse.next)
        wait=pulse.next+floor((wait-pulse.next)/period)*period;
    SGDJAccentPlan plan={kind,fmax(0.,wait),period,cycles};
    NSDictionary *profile=activeProfile(sg_presentedPair);
    SGDJAccentStartIntensity(SGPlayerMusicOutput(),epoch,control,plan,[profile[@"intensity"] floatValue]);
    if (!SGDJAccentArmed()) return;
    sg_scheduledAtCue=YES; sg_accentAttempted=YES; sg_accentStyle=name; sg_overlapProfile=profile;
    SGAutoDJReportStage(@"outro",[NSString stringWithFormat:@"%@ · solo ending · %@ %.3f · confidence %.2f",
        name,pulse.period ? @"pulse" : @"timed",period,pulse.confidence]);
}
static void scheduleOutgoingAccent(SPTPlayerState *state,double position,double cue) {
    NSDictionary *pair=sg_presentedPair;
    if (state.duration>0 && cue>state.duration && cue-state.duration<=6.25) cue=state.duration;
    if (sg_accentAttempted || sg_mixBeganAt || sg_queueEditPending || !sg_witnessPrimed ||
        [pair[@"observationOnly"] boolValue] || !isfinite(position) || !isfinite(cue) ||
        cue<=0 || position<cue-5.5 || position>cue+.65 || !tempoTransportAvailable(state) ||
        [pair[@"controlRevision"] unsignedLongLongValue]!=SGAutoDJControlEpochRead() ||
        !mixPresentationOutgoingOccurrenceMatches(state) || !mixPresentationFutureMatchesPair(state)) return;
    // A seek can return a new output before its first non-silent buffer.
    // Wait for a short contiguous window on this exact source and control.
    if (SGDJReadBeat(SGPlayerSourceEpoch(),SGAutoDJControlEpochRead()).bins<25) return;
    NSDictionary *receipt=[sg_streaming playerMixReadyPair];
    if (receipt && !mixPresentationPairsEquivalent(pair,receipt)) return;
    if (!receipt && ![pair[@"recipeIdentity"] length]) return;
    NSDictionary *profile=activeProfile(pair);
    // Resolve the same override as the menu and startMixAccent. Scheduling
    // the underlying drop here would consume the only slot for a stereo edit.
    NSString *style=SGDJPlayableStyle(pair,profile,sg_preparedStems!=nil);
    if (SGDJClubPhraseLocked(pair,profile)) return;
    SGDJAccent kind=SGDJKind(style);
    if (!kind || (kind==SGDJEcho && [pair[@"transitionStyle"] isEqual:@"Echo Out"])) return;
    double speed=[pair[@"nativeRateA"] doubleValue] ?: 1.;
    double beat=SGDJAccentPeriod(pair),span=[pair[@"durationMs"] doubleValue]/1000./speed;
    double elapsed=(position-cue)/speed;
    if (SGDJTimedManual(kind,beat,span) || (kind==SGDJDrop && !beat && [profile[@"style"] isEqual:@"Drop Mix"])) {
        SGDJBeatEstimate pulse=SGDJReadBeat(SGPlayerSourceEpoch(),SGAutoDJControlEpochRead());
        beat=SGDJTimedAccentPeriod(pulse.period,span);
    }
    SGDJAccentPlan plan=SGDJAccentSchedule(kind,beat,fmax(0.,elapsed),span);
    if (!plan.kind) return;
    double pivot=mixFillEnd(pair,&plan,span,profile[@"style"]);
    if (pivot>=fmax(0.,elapsed)+plan.period*plan.cycles && pivot<span-.08)
        plan.wait=pivot-fmax(0.,elapsed)-plan.period*plan.cycles;
    plan.wait+=fmax(0.,-elapsed);
    // Short handoffs can promote the incoming track early. Keep the first
    // (dry capture) beat, then use a compact two-beat fill at the handoff.
    // Respect measured voice coverage when positioning the fill.
    if (span<9 && elapsed<0) {
        if (kind!=SGDJDrop) plan.cycles=3;
        double pre=[pair[@"dj"][@"fillLead"] doubleValue];
        if (!(pre>=1.25 && pre<=2.25)) pre=beat>0 ? ceil(1.35/beat)*beat : 1.4;
        double lead=plan.period*plan.cycles;
        // After a short seek there may be less runway. Never chop the fill
        // in half, and do not push a late attempt into the next track.
        if (-elapsed<lead+.12) return;
        pre=fmin(pre,-elapsed-lead);
        plan.wait=fmax(0.,-elapsed-pre-lead);
    }
    if (plan.wait>1.1 || SGAutoDJTempoOutputArmed()) return;
    startProtectedAccent(pair,profile,plan,0.,0.);
    if (!SGDJAccentArmed()) return;
    sg_scheduledAtCue=YES;sg_accentAttempted=YES;sg_accentStyle=style;sg_overlapProfile=profile;
    SGAutoDJReportStage(@"liveAccent",[NSString stringWithFormat:@"%@ · outgoing cue · wait %.2f · span %.2f",style,plan.wait,span]);
}
static void startMixAccent(SPTPlayerState *state) {
    NSDictionary *pair=sg_presentedPair;
    if (sg_accentAttempted || !pair || !tempoTransportAvailable(state) ||
        [pair[@"controlRevision"] unsignedLongLongValue]!=SGAutoDJControlEpochRead() ||
        SGMixAudioWitnessIncomingSolo(SGPlayerSourceEpoch())) return;
    BOOL incoming=mixPresentationIncoming(state), observation=[pair[@"observationOnly"] boolValue];
    double rateA=[pair[@"nativeRateA"] doubleValue], rateB=[pair[@"nativeRateB"] doubleValue];
    if (!(rateA>0)) rateA=1.;
    if (!(rateB>0)) rateB=1.;
    double cue=[pair[incoming ? @"startBms" : @"startAms"] doubleValue]/1000.;
    double pos=SGSingSourcePosition(state);
    if (!observation && (!isfinite(pos) || pos<cue-.5)) return;
    sg_accentAttempted=YES;
    double elapsed=observation ? 0 : fmax(0.,(pos-cue)/(incoming ? rateB : rateA));
    // With audio evidence alone, allow only a short echo while evidence lasts.
    double span=observation ? 1.5 : [pair[@"durationMs"] doubleValue]/1000./rateA;
    double beat=SGDJAccentPeriod(pair);
    if (!beat && [pair[@"isBeatmatched"] boolValue]) {
        double bpm=[pair[@"tempoBridge"][@"incomingBPM"] doubleValue]*rateB;
        if (bpm>=65 && bpm<=200) beat=60./bpm;
    }
    NSDictionary *profile=sg_overlapProfile ?: activeProfile(pair);
    if (sg_preparedStems && !observation && mixPresentationPairsEquivalent(pair,sg_preparePair) &&
        !SGSingBlocksAutoDJ() && !SGAutoDJTempoOutputArmed() && [sg_prepareStyle isEqual:SGDJPlayableStyle(pair,profile,YES)]) {
        uint64_t token=[sg_preparedStems[@"token"] unsignedLongLongValue];
        if (SGDJStemStart(token,SGPlayerMusicOutput(),SGPlayerSourceEpoch(),SGAutoDJControlEpochRead(),elapsed)) {
            sg_accentStyle=sg_preparedStems[@"style"];
            alignProbe(token,sg_preparedStems[@"ref"],18);
            return;
        }
    }
    NSString *choice=SGDJPlayableStyle(pair,profile,NO);
    SGDJAccent kind=SGDJRenderChoice(pair,profile,choice);
    if ((observation && kind!=SGDJEcho) || ([pair[@"transitionStyle"] isEqual:@"Echo Out"] && kind==SGDJEcho)) return;
    if (SGDJTimedManual(kind,beat,span) || (kind==SGDJDrop && !beat && [profile[@"style"] isEqual:@"Drop Mix"])) {
        SGDJBeatEstimate pulse=SGDJReadBeat(SGPlayerSourceEpoch(),SGAutoDJControlEpochRead());
        beat=SGDJTimedAccentPeriod(pulse.period,span);
    }
    // After promotion the displayed B time may already lead the bus.
    // Only move a future accent in a confirmed long recipe. The incoming
    // source clock must return to 1x and the outgoing pulse must be stable.
    double runway=0., pulseScale=1.;
    if (incoming && !observation && span>=12. && rateB==1. &&
        (rateA==1. || ([pair[@"isBeatmatched"] boolValue] && fabs(rateA-1.)<=.035)) &&
        [pair[@"nativeOutgoingCueReadback"] boolValue]) {
        double lead=SGDJAccentClockLead(&sg_accentClock,SGAutoDJControlEpochRead(),
            [pair[@"startAms"] doubleValue]/1000.,sg_promotedAt,NSProcessInfo.processInfo.systemUptime,elapsed);
        runway=fmax(0.,lead-elapsed);
        pulseScale=SGDJSourcePulseScale(lead,rateA,rateB,beat,[pair[@"isBeatmatched"] boolValue]);
        elapsed=fmax(0.,elapsed-lead)/pulseScale;
    }
    SGDJAccentPlan plan=SGDJAccentSchedule(kind,beat,elapsed,span);
    if (plan.kind==SGDJDry) {
        SGAutoDJReportStage(@"liveAccent",[NSString stringWithFormat:@"native %@ · beat %.3f · %.2fs left",
            pair[@"transitionStyle"] ?: @"Automatic",beat,span-elapsed]);
        return;
    }
    double pivot=[pair[@"dj"][@"pivot"] doubleValue];
    double originalPeriod=plan.period;
    if (kind<SGDJAccentCount) pivot=mixFillEnd(pair,&plan,span,profile[@"style"]);
    BOOL fullRoll=kind==SGDJRoll && SGDJFullRollEnd(pair,originalPeriod,span)>0.;
    if (fullRoll && plan.cycles!=5) return;
    BOOL vocalRoll=plan.cycles==4 && SGDJVocalRollEnd(pair,profile[@"style"],kind,originalPeriod,span)>0.;
    BOOL reverse=kind==SGDJReverse && plan.cycles==3 && SGDJReverseRoom(pair,originalPeriod,span);
    BOOL contained=fullRoll || vocalRoll || reverse || (plan.cycles==3 && SGDJBriefFillEnd(pair,kind,originalPeriod,span)>0.) ||
        ([profile[@"style"] isEqual:@"Automatic"] && SGDJMotionEnd(pair,kind,originalPeriod,span)>0.);
    // A late callback must not relocate a protected fill into a new line.
    if (contained && pivot<elapsed+plan.period*plan.cycles) return;
    if (kind>SGDJAccentCount) {
        double length=plan.period*plan.cycles;
        // A remote phrase near the end can otherwise move the effect onto
        // a solo verse. Keep both decks present for the live arrangement.
        if (kind==SGDJPhraseLift || pivot<span*.25 || pivot>span*.75)
            pivot=span*([pair[@"dj"][@"gainHandoff"] doubleValue] ?: .5);
        // Keep the whole phrase inside the handoff. If the user picked
        // the effect too late, use the remaining window rather than replay it.
        double lead=[pair[@"dj"][@"leadPivot"] doubleValue];
        if ((kind==SGDJBridge || kind==SGDJLayer) && lead>=span*.27 && lead<=span*.73 &&
            lead>=elapsed+.5*(length+plan.period) && lead+.5*(length-plan.period)<=span-.08)
            pivot=lead;
        if (pivot>0 && pivot<span)
            plan.wait=fmax(0.,fmin(span-.08-elapsed-length,pivot-elapsed-.5*(length+plan.period)));
    } else if (pivot>=elapsed+plan.period*plan.cycles && pivot<span-.08)
        plan.wait=pivot-elapsed-plan.period*plan.cycles;
    // An outgoing BPM supplies spacing, but not an absolute downbeat. Let
    // the bus refine these fills only when no stronger two-track cue exists.
    double tolerance=0.;
    if (!observation && !contained && span>=12. && plan.wait>=3. && [pair[@"mixBeatSeconds"] doubleValue]==0. &&
        ![pair[@"isBeatmatched"] boolValue] && ![pair[@"dj"][@"drop"] boolValue] &&
        ![pair[@"dj"][@"gapInBoth"] boolValue] && ![pair[@"dj"][@"measuredVoice"] boolValue] &&
        SGDJAccentPeriod(pair)>0. && fabs(SGDJAccentPeriod(pair)-plan.period)<.0001)
        tolerance=fmax(0.,fmin(.18,span-elapsed-plan.wait-plan.period*plan.cycles-.12));
    // Apply the conversion once, after choosing the protected phrase
    // window. The delay before the actual overlap is already wall time.
    plan.wait=runway+plan.wait*pulseScale;
    plan.period*=pulseScale;
    sg_overlapCaptureAt=NSProcessInfo.processInfo.systemUptime+plan.wait;
    // The promotion clock can precede the first two-source measurement.
    // Reserve the duration, but only activate it once we observe the mix.
    double rollTail=0.;
    if (fullRoll && !observation && sg_witnessPrimed && !tolerance)
        rollTail=fmax(0.,runway+(span-elapsed)*pulseScale-plan.wait-plan.period*plan.cycles-.08);
    BOOL heard=sg_mixBeganAt && rollTail>0. && SGMixAudioWitnessConfirmedTicks(SGPlayerSourceEpoch());
    startProtectedAccent(pair,profile,plan,tolerance,heard ? rollTail : 0.);
    sg_overlapAccentRequest=SGDJAccentRequestID();
    sg_pendingRollTail=sg_overlapAccentRequest && !heard ? rollTail : 0.;
    if (!sg_overlapAccentRequest) return;
    sg_overlapAccentPlan=plan;
    sg_overlapProfile=profile;
    sg_accentStyle=choice;
    SGAutoDJReportStage(@"liveAccent",[NSString stringWithFormat:@"%@ scheduled · wait %.2f · slice %.3f",
        choice,plan.wait,plan.period]);
}
// Called only on a new, exact-pair two-source observation. After a rebind,
// cancellation or late observation leave the original roll unextended.
static void confirmPendingRollBass(SPTPlayerState *state, double now) {
    double seconds=sg_pendingRollTail;
    sg_pendingRollTail=0.;
    if (seconds<.15 || !(now<sg_overlapCaptureAt) || !sg_witnessPrimed || !sg_mixBeganAt ||
        !sg_accentAttempted || sg_queueEditPending || !tempoTransportAvailable(state) ||
        [sg_presentedPair[@"controlRevision"] unsignedLongLongValue]!=SGAutoDJControlEpochRead() ||
        SGMixAudioWitnessIncomingSolo(SGPlayerSourceEpoch())) return;
    SGDJAccentConfirmRollBass(sg_overlapAccentRequest,SGPlayerMusicOutput(),SGPlayerSourceEpoch(),
                              SGAutoDJControlEpochRead(),seconds);
}
// A validated Mix Again command already carries explicit taste and duration
// feedback. Keep one in-memory receipt until the next audible transition.
static NSDictionary *sg_replayFeedback;
static double mixPlanPlaybackSeconds(NSDictionary *pair) {
    double rate=pair[@"nativeRateA"] ? [pair[@"nativeRateA"] doubleValue] : 1.;
    return isfinite(rate) && rate>0 ? [pair[@"durationMs"] doubleValue]/1000./rate : 0.;
}
static void finishMixAudit(void) {
    if (sg_accentStyle && !sg_evidenceAt)
        SGAutoDJReportStage(@"liveAccent",[NSString stringWithFormat:@"%@ · %u changed · overlap unconfirmed",
            sg_accentStyle,SGDJAccentChangedFrames()]);
    if (!sg_evidenceAt || !sg_presentedPair) return;
    NSString *style=heardMixStyle();
    if (sg_accentStyle) SGAutoDJReportStage(@"liveAccent",[NSString stringWithFormat:@"%@ · %u wet frames, %u changed, %u low-end frames",
        sg_accentStyle,SGDJAccentWetFrames(),SGDJAccentChangedFrames(),SGDJAccentRollBassFrames()]);
    if (sg_replayPair && [sg_replayPair[@"playbackID"] isEqual:sg_presentedPair[@"playbackID"]]) sg_replayStyle=style;
    // PCM ticks establish a lower bound on overlap. Only the accepted cue
    // and its outgoing playback rate describe the intended listening time.
    double span=mixPlanPlaybackSeconds(sg_presentedPair);
    BOOL solo=sg_witnessPrimed && SGMixAudioWitnessIncomingSolo(SGPlayerSourceEpoch());
    BOOL enough=isfinite(span) && span>0 && isfinite(sg_verifiedSeconds) && sg_verifiedSeconds>=fmin(4.,span*.6);
    NSString *wanted=sg_overlapProfile[@"style"];
    BOOL selected=wanted.length && ![wanted isEqual:@"Automatic"];
    // The picker also accepts a confirmed full-length native fade as Long
    // Blend, even if the underlying cue carries a different EQ label.
    NSString *credited=!sg_accentStyle && [wanted isEqual:@"Long Blend"] && SGDJAlreadyLongBlend(sg_presentedPair) ?
        wanted : style;
    BOOL delivered=(!selected || [wanted isEqual:credited]) && (!sg_accentStyle || SGDJAccentChangedFrames()>0) &&
        ![credited isEqual:@"Automatic"] && [SGDJStyles() containsObject:credited];
    BOOL explicitReplay=sg_replayFeedback && [sg_replayFeedback[@"style"] isEqual:credited] &&
        mixPairsSharePlaybackIdentity(sg_replayFeedback,sg_presentedPair);
    // The seek itself may synchronously close the old audit. Only a new
    // confirmed overlap recreates sg_replayPair after the request clears it.
    BOOL repeated=sg_replayFeedback && sg_replayPair && mixPairsSharePlaybackIdentity(sg_replayPair,sg_presentedPair);
    if (repeated) sg_replayFeedback=nil;
    if (solo && enough && delivered && !sg_votedSkip && ![sg_presentedPair[@"observationOnly"] boolValue]) {
        // A saved favorite can play again without a new request. Only
        // automatic choices participate in the automatic repeat penalty.
        BOOL favorite=sg_overlapProfile[@"recipe"] && !([sg_oneStyle isEqual:credited] &&
            mixPresentationPairsEquivalent(sg_onePair,sg_presentedPair));
        if (explicitReplay) {
            // Zero seconds appends the heard style without a second EMA update.
            if (repeated) SGDJRemember(credited,0.,.24);
        } else {
            SGDJVote(credited,selected && !favorite ? .57 : .15);
            if (selected) SGDJRememberLength(span,.08);
            else SGDJRemember(credited,span,.08);
        }
    }
    if (solo && SGAutoDJTempoOutputArmed()) SGAutoDJTempoOutputRelease();
    // A single simultaneous-source observation proves overlap but gives no
    // interval. Never display it as a zero-length transition or use the
    // planned length to fill gaps in the observations.
    NSString *observed=isfinite(sg_verifiedSeconds) && sg_verifiedSeconds>=.1 ?
        [NSString stringWithFormat:@"%.1fs observed",floor(sg_verifiedSeconds*10.)/10.] :
        @"Overlap detected, duration unknown";
    NSString *planned=isfinite(span) && span>0 ?
        [NSString stringWithFormat:@" / %.1fs planned",span] : @"";
    NSString *report=[NSString stringWithFormat:@"%@ · %@%@%@",style,observed,planned,
        sg_votedSkip ? @" · skipped" : @""];
    NSString *evidence=!solo ? @"solo unconfirmed" : enough ? @"solo confirmed" : @"sparse evidence";
    SGAutoDJReportStage(@"mixQuality",[NSString stringWithFormat:@"%@ | %@",report,evidence]);
    [NSUserDefaults.standardUserDefaults setObject:report forKey:@"spotifyglass.autodj.lastQuality"];
}
static void clearMixPresentationHold(void) {
    SGDJBalanceEnd();
    sg_balanceAttempted=NO;
    SGDJAccentStop();
    if (sg_witnessPrimed) {
        SGDJBeatEstimate pulse=SGDJReadBeat(SGPlayerSourceEpoch(),SGAutoDJControlEpochRead());
        if (pulse.bins) SGAutoDJReportStage(@"audioContinuity",[NSString stringWithFormat:
            @"bins=%u clockJumps=%u silenceFlags=%u pulse=%.3f",pulse.bins,pulse.jumps,pulse.silentBuffers,pulse.period]);
    }
    finishMixAudit();
    ++sg_prepareSerial;
    sg_preparedStems=nil; sg_preparePair=nil; sg_prepareStyle=nil; sg_stemMessage=nil;
    sg_onePair=nil; sg_oneStyle=nil;
    sg_accentStyle=nil;
    sg_overlapProfile=nil;
    sg_accentClock=(SGDJAccentClock){0};
    sg_accentAttempted=NO; sg_scheduledAtCue=NO; sg_retriedDryCue=NO;
    sg_overlapAccentRequest=0; sg_retryAccentOutput=NULL; sg_pendingRollTail=0.;
    sg_verifiedSeconds=sg_evidenceAt=0;
    sg_votedSkip=NO;
    sg_readySeekUntil=0;
    sg_foregroundReadyUntil=0;
    sg_pauseResumeRevalidationDeadline=0;
    if (sg_witnessPrimed) SGMixAudioWitnessStop();
    sg_witnessPrimed=NO;
    sg_incomingRevealed=NO;
    sg_outgoingMixBadgeObserved=NO;
    sg_outgoingMixBadgeObservedAt=0;
    sg_incomingPositionAtPromotion=-1;
    sg_presentedPair=nil;
    sg_panelOutgoingTitle=sg_panelIncomingTitle=nil;
    sg_boundEnvelope=nil;
    sg_lastExactFutureAt=0;
    sg_promotedPlaybackID=nil;
    sg_mixPresentationOutput=NULL;
    sg_mixPresentationRoute=nil;
    sg_lastMixReadyAt=sg_promotedAt=sg_mixBeganAt=sg_mixingShownAt=sg_nativeMixBeganAt=0;
    sg_handoffClock=(SGAutoDJIncomingClock){0};
    sg_outgoingTail=(SGAutoDJOutgoingTail){0};
    sg_visibleClockEnded=NO;
    sg_lastMixWitnessTicks=0;
    [sg_mixPresentationTimer invalidate];
    sg_mixPresentationTimer=nil;
}

static void publishMixPresentation(int state) {
    BOOL outro=state==0 && [sg_presentedPair[@"observationOnly"] boolValue] && !sg_promotedAt;
    if (state!=2 && !((state==1 || outro) && sg_scheduledAtCue && !sg_mixBeganAt)) SGDJAccentStop();
    int previous=atomic_exchange_explicit(&sg_playerMixPresentationState,state,memory_order_acq_rel);
    if (previous!=state && SGAutoDJPortableHost())
        SGAutoDJReportStage(@"presentation",state==2 ? @"mixing" : state==1 ? @"ready" : @"hidden");
    NSString *heldURI=SGAutoDJPlayerHeldOutgoingURI();
    // A queue edit can replace B while the badge stays ready. The artwork
    // prefetch must observe that replacement in the same presentation update.
    static NSDictionary *lastNotifiedPair;
    if (previous==state && (lastNotifiedPair==sg_presentedPair ||
        mixPresentationPairsEquivalent(lastNotifiedPair,sg_presentedPair)) &&
        (sg_lastNotifiedHeldURI==heldURI || [sg_lastNotifiedHeldURI isEqual:heldURI])) return;
#if SG_DRIVER
    SGLog(@"autodj UI: state %d -> %d held=%@ incoming=%@ PCM=%d native=%d",
        previous,state,heldURI ?: @"-",sg_presentedPair[@"nextURI"] ?: @"-",
        sg_lastMixWitnessTicks!=0,sg_nativeMixBeganAt!=0);
#endif
    if (state==1 || state==2) SGAutoDJRecordMixPresentation(sg_presentedPair,state==2);
    lastNotifiedPair=sg_presentedPair;
    sg_lastNotifiedHeldURI=[heldURI copy];
    [NSNotificationCenter.defaultCenter postNotificationName:SGAutoDJPlayerMixPresentationDidChangeNotification object:nil];
}

// A first native transition can start before a current-recipe receipt becomes
// available. Observe the two exact occurrences near the end of A, without
// presenting a prepared recipe. Only a two-source output match can show Mixing.
static NSDictionary *mixObservationPair(SPTPlayerState *state) {
    if (sg_queueEditPending || !atomic_load(&sg_wanted) || !state || !SGAutoDJMixObservationWindow(state.duration, SGSingSourcePosition(state)))
        return nil;
    NSDictionary *s=rawSnapshot();
    if (![s[@"enabled"] boolValue] || ![s[@"localOutput"] boolValue] || ![s[@"playing"] boolValue] ||
        [s[@"loading"] boolValue] || [s[@"paused"] boolValue] || [s[@"sing"] boolValue] ||
        [s[@"sleepTimerActive"] boolValue] || [s[@"repeatingTrack"] boolValue] ||
        fabs([s[@"speed"] doubleValue]-1)>.001 ||
        SGAutoDJContextKindForURI(s[@"contextURI"])==SGAutoDJContextUnsupported ||
        SGAutoDJContextKindForURI(s[@"uri"])!=SGAutoDJContextTrack ||
        SGAutoDJContextKindForURI(s[@"nextURI"])!=SGAutoDJContextTrack ||
        [s[@"uri"] isEqual:s[@"nextURI"]] || ![s[@"uid"] length] || ![s[@"nextUID"] length] ||
        ![s[@"playbackID"] length] || ![s[@"sessionID"] length] || !mixOutputRouteIdentity().count) return nil;
    return @{@"uri":s[@"uri"], @"uid":s[@"uid"], @"nextURI":s[@"nextURI"], @"nextUID":s[@"nextUID"],
        @"sessionID":s[@"sessionID"], @"playbackID":s[@"playbackID"], @"contextURI":s[@"contextURI"],
        @"controlRevision":s[@"controlRevision"], @"observationOnly":@YES};
}

static void primeMixWitness(SPTPlayerState *state) {
    if (sg_witnessPrimed || !mixPresentationScopeMatches(state)) return;
    double cue=mixPresentationCueSeconds(state);
    double position=SGSingSourcePosition(state);
    // Prime far enough ahead of the earliest supported outgoing blend so the
    // PCM matcher has source history even if Spotify promotes the incoming item early.
    double lead=MAX(12.,[sg_presentedPair[@"durationMs"] doubleValue]/1000.+2.);
    if (!isfinite(cue) || cue<0 || !isfinite(position) || position<0) return;
    if (![sg_presentedPair[@"observationOnly"] boolValue] &&
        !mixPresentationIncoming(state) && position<MAX(0.,cue-lead)) return;
    AudioStreamBasicDescription format={};
    if (!SGPlayerMusicClientFormat(&format) || !SGMixAudioWitnessSupportsRate(format.mSampleRate) ||
        format.mChannelsPerFrame!=2 || format.mFormatID!=kAudioFormatLinearPCM ||
        !(format.mFormatFlags&kAudioFormatFlagIsFloat)) return;
#if SG_DRIVER
    BOOL installed=SGNativeInstallMixSourceWitness();
#else
    BOOL installed=SGAutoDJInstallSourcePCMObserver(SGMixAudioWitnessSource,SGMixAudioWitnessIsArmed);
#endif
    if (!installed) return;
    SGAutoDJSilenceInstall();
    if (!SGMixAudioWitnessIsArmed()) { SGDJResetBeatWindow(); SGMixAudioWitnessStart(); }
    sg_witnessPrimed=SGMixAudioWitnessIsArmed();
    if (SGAutoDJPortableHost()) SGAutoDJReportStage(@"audioWitness",sg_witnessPrimed ? @"armed" : @"unavailable");
}

static void observeMixOverlap(SPTPlayerState *state, double now, BOOL exactPair) {
    if (!sg_witnessPrimed || !exactPair || sg_queueEditPending) return;
    uint64_t ticks = SGMixAudioWitnessConfirmedTicks(SGPlayerSourceEpoch());
    if (!ticks || ticks == sg_lastMixWitnessTicks) return;
    sg_lastMixWitnessTicks = ticks;
    if (sg_evidenceAt && now>sg_evidenceAt && now-sg_evidenceAt<=.45)
        sg_verifiedSeconds+=now-sg_evidenceAt;
    sg_evidenceAt=now;
    if (!sg_mixBeganAt && ![sg_presentedPair[@"observationOnly"] boolValue]) {
        sg_replayStyle=nil;
        sg_replayPair=[sg_presentedPair copy];
        sg_replayRoute=[mixOutputRouteIdentity() copy];
        sg_replayUntil=now+fmin(50.,[sg_presentedPair[@"durationMs"] doubleValue]/1000.)+30.;
    }
    if (!sg_mixBeganAt) {
        sg_mixBeganAt = now;
        if (!sg_overlapProfile) sg_overlapProfile=activeProfile(sg_presentedPair);
        if (SGAutoDJPortableHost()) SGAutoDJReportStage(@"audioWitness",@"overlap-confirmed");
        SGAutoDJRecordConfirmedMixOverlap(sg_presentedPair);
    }
    if (sg_retryAccentOutput) resumeDryAccentOnOverlap(state);
    else if (!sg_accentAttempted) startMixAccent(state);
    else if (sg_pendingRollTail>0.) confirmPendingRollBass(state,now);
    sg_mixingShownAt = now;
}

static BOOL promotedMixStillActive(SPTPlayerState *state, double now) {
    if (!sg_mixBeganAt) return NO;
    // An intermittent PCM match does not end an active overlap. Use the
    // confirmed pair's incoming source-time boundary and fresh audio evidence.
    double incomingEnd = [sg_presentedPair[@"incomingEndSeconds"] doubleValue];
    double position = SGSingSourcePosition(state);
    // The rendered output can lag the incoming playhead. A fresh positive
    // audio match wins; otherwise bridge brief gaps within the incoming fade.
    if ([sg_presentedPair[@"observationOnly"] boolValue])
        return SGMixAudioWitnessConfirmedTicks(SGPlayerSourceEpoch())!=0;
    if (now-sg_mixingShownAt<=.30) return YES;
    return isfinite(position) && position>=0 && isfinite(incomingEnd) &&
        position<incomingEnd;
}

static BOOL loadingForPreparedPair(SPTPlayerState *state, double now) {
    return (now < sg_readySeekUntil || now < sg_foregroundReadyUntil) &&
        state.isLoading && !sg_queueEditPending && mixPresentationEnvironmentMatches(state) &&
        [text(state.playbackId) isEqual:sg_presentedPair[@"playbackID"]] &&
        [SGURIString(state.track.URI) isEqual:sg_presentedPair[@"uri"]] &&
        [text(state.track.UID) isEqual:sg_presentedPair[@"uid"]] &&
        mixPresentationFutureMatchesPair(state);
}

// A timer or the leading presentation refresh can run ahead of the state
// observer. Neither owns the receipt. Only the observer may release it after
// the first confirmed resume, even when a ready response is already visible.
static BOOL holdReadyPausePresentation(SPTPlayerState *state,double now) {
    NSDictionary *held=sg_pauseResumeRetainedPair;
    // A system transport can go directly to paused without calling -pause:.
    // In that case the existing presented receipt and its original local
    // route are the only candidates. Never mint a plan from a cached label.
    BOOL direct=!held && state.isPaused && !state.isLoading &&
        atomic_load(&sg_playerMixPresentationState)==1 &&
        ![sg_presentedPair[@"observationOnly"] boolValue] && sg_mixPresentationRoute.count;
    if (direct) held=sg_presentedPair;
    if (!held || !state || !sg_presentedPair || sg_queueEditPending ||
        sg_mixBeganAt || sg_nativeMixBeganAt || sg_mixingShownAt || sg_promotedAt || sg_incomingRevealed ||
        !mixPairsSharePlaybackIdentity(held,sg_presentedPair) ||
        SGAutoDJControlEpochRead()!=[held[@"controlRevision"] unsignedLongLongValue] ||
        !SGFlag(SGKeyAutoMix,NO) || SGAutoMixCurrentStyle()!=SGAutoMixBeatMatched ||
        !canPresentCurrentMix() || ![(direct ? sg_mixPresentationRoute : held[@"pauseRouteOutputs"]) isEqual:mixOutputRouteIdentity()] ||
        ![text(state.sessionID) isEqual:held[@"sessionID"]] ||
        ![SGURIString(state.contextURI) isEqual:held[@"contextURI"]] ||
        ![text(state.playbackId) isEqual:held[@"playbackID"]] ||
        ![SGURIString(state.track.URI) isEqual:held[@"uri"]] ||
        ![text(state.track.UID) isEqual:held[@"uid"]] || !mixPresentationFutureMatchesPair(state)) return NO;
    double pos=SGSingSourcePosition(state), cue=[held[@"startAms"] doubleValue]/1000.;
    if (!(pos>=0 && pos<cue)) return NO;
    if (state.isPaused) {
        if (direct) {
            NSMutableDictionary *receipt=[held mutableCopy];
            receipt[@"pauseRouteOutputs"]=sg_mixPresentationRoute;
            sg_pauseResumeRetainedPair=[receipt copy];
            sg_pauseResumeRevalidationDeadline=0;
        }
        sg_pauseObserved=YES;
    } else {
        // Before the pause acknowledgement Spotify can still report playing.
        // A rejected pause may not keep the presentation frozen indefinitely.
        if (!sg_pauseObserved) return now<[held[@"pausePendingUntil"] doubleValue];
        if (!state.isPlaying) return NO;
        if (!sg_pauseResumeRevalidationDeadline) sg_pauseResumeRevalidationDeadline=now+MIN(10.,cue-pos);
        if (now>=sg_pauseResumeRevalidationDeadline) return NO;
    }
    if (sg_witnessPrimed) SGMixAudioWitnessStop();
    sg_witnessPrimed=NO;
    return YES;
}
static void refreshMixPresentation(BOOL checkNewReadyPair) {
    if (!NSThread.isMainThread) return;
    double now=NSProcessInfo.processInfo.systemUptime;
    SPTPlayerState *state=SGPlayerState();
    if (sg_scheduledAtCue && !sg_retriedDryCue && !sg_promotedAt && !sg_mixBeganAt &&
        !SGDJAccentArmed() && !SGDJAccentWetFrames() && !SGDJAccentChangedFrames() &&
        !sg_queueEditPending && sg_presentedPair && mixPresentationOutgoingOccurrenceMatches(state) &&
        mixPresentationFutureMatchesPair(state) && tempoTransportAvailable(state) &&
        [sg_presentedPair[@"controlRevision"] unsignedLongLongValue]==SGAutoDJControlEpochRead()) {
        // Only a cancelled dry capture may retry, once on the same pair.
        sg_retriedDryCue=YES; sg_scheduledAtCue=NO; sg_accentAttempted=NO; sg_accentStyle=nil;
        SGAutoDJReportStage(@"liveAccent",@"dry capture interrupted · rechecking cue");
    }
    if (sg_scheduledAtCue && sg_accentStyle && SGDJAccentChangedFrames() && !SGDJAccentArmed()) {
        SGAutoDJReportStage(@"rendered",[NSString stringWithFormat:@"%@ · %u changed",sg_accentStyle,SGDJAccentChangedFrames()]);
        sg_scheduledAtCue=NO;
    }
    if (sg_balanceAttempted && (!tempoTransportAvailable(state) || sg_queueEditPending ||
        SGMixAudioWitnessIncomingSolo(SGPlayerSourceEpoch()))) SGDJBalanceEnd();
    if (SGDJAccentArmed() && (!tempoTransportAvailable(state) ||
        SGMixAudioWitnessIncomingSolo(SGPlayerSourceEpoch()))) SGDJAccentStop();
    rebindMixPresentationOutputForExactOccurrence(state);
    if (sg_retryAccentOutput && (now>=sg_overlapCaptureAt || !tempoTransportAvailable(state) ||
        SGMixAudioWitnessIncomingSolo(SGPlayerSourceEpoch()))) sg_retryAccentOutput=NULL;
    if (state.isPaused || sg_queueEditPending) sg_accentClock=(SGDJAccentClock){0};
    // A tail edit can invalidate the queue witness for a single tick. The
    // previous Ready display may survive only a fully identified A/B pair.
    // Skip all witness updates, scheduling and presentation of Mixing while
    // waiting. The fresh queue read below still decides whether A/B survive.
    if (sg_queueEditPending && state && sg_presentedPair && !sg_promotedAt &&
        !sg_mixBeganAt && !sg_nativeMixBeganAt && !sg_incomingRevealed &&
        ![sg_presentedPair[@"observationOnly"] boolValue] &&
        SGAutoDJHoldReadyDuringEdit(atomic_load(&sg_playerMixPresentationState)==1,
            mixPresentationOutgoingOccurrenceMatches(state),mixPresentationFutureMatchesPair(state),
            sg_queueEditDeadline-now,SGSingSourcePosition(state),
            [sg_presentedPair[@"startAms"] doubleValue]/1000.)) return;
    if (loadingForPreparedPair(state, now)) return;
    // Spotify can mark A loading before it publishes B. Keep the existing
    // snapshot across that gap only for this occurrence and the same queue.
    if (state.isLoading && !sg_queueEditPending && !sg_promotedAt && sg_presentedPair &&
        now-sg_lastMixReadyAt<=2. && mixPresentationEnvironmentMatches(state) &&
        [SGURIString(state.track.URI) isEqual:sg_presentedPair[@"uri"]] &&
        [text(state.track.UID) isEqual:sg_presentedPair[@"uid"]] &&
        [text(state.playbackId) isEqual:sg_presentedPair[@"playbackID"]] &&
        (!presentationNextTrack(state) || mixPresentationFutureMatchesPair(state))) return;
    BOOL finishedPromotion=NO;
    BOOL observingOnly=[sg_presentedPair[@"observationOnly"] boolValue];
    if (holdReadyPausePresentation(state,now)) return;
    if (sg_pauseResumeRetainedPair) {
        // A transport change, different queue, lost proof or elapsed cue
        // must not extend the bridge. A rejected pause keeps playing as-is.
        BOOL rejected=!sg_pauseObserved && !state.isPaused && state.isPlaying &&
            now>=[sg_pauseResumeRetainedPair[@"pausePendingUntil"] doubleValue];
        sg_pauseResumeRetainedPair=nil;
        if (!rejected) {
            clearMixPresentationHold();
            publishMixPresentation(0);
        }
    }
    if (mixPresentationIncoming(state)) {
        if (!sg_promotedAt) {
            // Promotion can precede PCM overlap. Preserve A's selected effect
            // independently of B's menu, which is already back on Automatic.
            if (!sg_overlapProfile) sg_overlapProfile=activeProfile(sg_presentedPair);
            if (!state.isLoading && text(state.playbackId).length) sg_promotedPlaybackID=[text(state.playbackId) copy];
            sg_promotedAt=now;
            SGLog(@"autodj UI: promotion tail %.2f, sample age %.2f, source %.2f, menu %d",
                sg_outgoingTail.endsAt>0 ? sg_outgoingTail.endsAt-now : -1.,
                sg_outgoingTail.sampledAt>0 ? now-sg_outgoingTail.sampledAt : -1.,
                [sg_presentedPair[@"outgoingSourceSeconds"] doubleValue],[sg_presentedPair[@"playerMenu"] boolValue]);
            sg_incomingPositionAtPromotion=state.isLoading ? -1 : SGSingSourcePosition(state);
        }
        if (sg_promotedAt && !state.isLoading && !sg_promotedPlaybackID && text(state.playbackId).length)
            sg_promotedPlaybackID=[text(state.playbackId) copy];
        if (sg_promotedAt) {
            // The first output may be recreated as Spotify promotes B. Source
            // monitoring must then re-arm against B's clock, not A's late cue.
            primeMixWitness(state);
            observeMixOverlap(state,now, !state.isLoading && text(state.playbackId).length>0);
            // The provider can supply both envelopes during a hard cut. Use
            // those bounds to carry an observed mix, never to start one.
            BOOL nativeOverlap=!observingOnly && sg_mixBeganAt && nativeExecutingOverlapActive(state);
            if (nativeOverlap && !sg_nativeMixBeganAt) sg_nativeMixBeganAt=now;
            BOOL incomingSolo=sg_witnessPrimed && SGMixAudioWitnessIncomingSolo(SGPlayerSourceEpoch());
            BOOL overlapActive=!incomingSolo && (nativeOverlap || promotedMixStillActive(state,now));
            BOOL overlapEnded=incomingSolo || ((sg_mixBeganAt || sg_nativeMixBeganAt) && !overlapActive);
            double incomingPosition=SGSingSourcePosition(state);
            double incomingEnd=[sg_presentedPair[@"incomingEndSeconds"] doubleValue];
            double incomingStart=[sg_presentedPair[@"startBms"] doubleValue]/1000.;
            double duration=[sg_presentedPair[@"durationMs"] doubleValue]/1000.;
            double elapsed=now-sg_promotedAt;
            BOOL moving=SGAutoDJIncomingMoving(&sg_handoffClock,now,incomingPosition,
                !state.isLoading && state.isPlaying && !state.isPaused && state.duration>0 &&
                state.playbackSpeed>0 && text(state.playbackId).length>0);
            // A recipe is not proof that both decks started. If A actually
            // played to its source end, a nominal 20 s fade must not pin its
            // title, artwork, video and 0:00 clock for another ten seconds.
            BOOL witnessed=sg_evidenceAt>0. || sg_mixBeganAt>0. || overlapActive;
            BOOL spent=!observingOnly && (SGAutoDJOutgoingSpent(sg_outgoingTail,sg_promotedAt,now,witnessed)
                || (sg_visibleClockEnded && !witnessed));
            BOOL displayFade=SGAutoDJDisplayMovingFade(!spent && !observingOnly &&
                [sg_presentedPair[@"nativeOutgoingCueReadback"] boolValue] && !sg_queueEditPending,
                moving,incomingSolo,incomingPosition,incomingStart,incomingEnd,elapsed);
            // A moving receipt is independent of both the badge and the
            // style. Do not compensate a paused, skipped or unverified cue.
            if (!spent && !sg_balanceAttempted && !observingOnly && !sg_queueEditPending && sg_witnessPrimed &&
                tempoTransportAvailable(state) && !SGSingBlocksAutoDJ() &&
                [text(state.playbackId) isEqual:sg_promotedPlaybackID] &&
                [sg_presentedPair[@"controlRevision"] unsignedLongLongValue]==SGAutoDJControlEpochRead() &&
                SGAutoDJFollowingIncomingCue([sg_presentedPair[@"nativeOutgoingCueReadback"] boolValue],
                    moving,incomingSolo,sg_incomingPositionAtPromotion,incomingPosition,incomingStart,incomingEnd,elapsed)) {
                sg_balanceAttempted=YES;
                SGDJBalanceBegin(incomingPosition-incomingStart,incomingEnd-incomingStart);
            }
            // A filter or pitch change may decorrelate the PCM reference.
            // A manual or automatically ranked effect can still follow a
            // consumed cue. Require the exact pair and an advancing B clock.
            if (!spent && !sg_accentAttempted && !observingOnly && !sg_queueEditPending && moving && !incomingSolo &&
                incomingPosition>=incomingStart && incomingPosition<incomingEnd &&
                [text(state.playbackId) isEqual:sg_promotedPlaybackID] &&
                (SGAutoDJFollowingIncomingCue([sg_presentedPair[@"nativeOutgoingCueReadback"] boolValue],
                    moving,incomingSolo,sg_incomingPositionAtPromotion,incomingPosition,incomingStart,incomingEnd,elapsed) ||
                    nativeExecutingOverlapActive(state)))
                startMixAccent(state);
            if (!sg_incomingRevealed) {
                if (!observingOnly) {
                    int balance=sg_witnessPrimed ? SGMixAudioWitnessDominance(SGPlayerSourceEpoch()) : 0;
                    double handoff=[sg_presentedPair[@"nativeOutgoingCueReadback"] boolValue] ?
                        [sg_presentedPair[@"dj"][@"gainHandoff"] doubleValue] : 0.;
                    sg_incomingRevealed=SGAutoDJRevealAtCrossover(moving,incomingSolo || spent,balance,
                        incomingPosition,incomingStart,incomingEnd,duration,elapsed,handoff);
                    if (sg_incomingRevealed)
                        SGLog(@"autodj UI: reveal after %.2fs, B %.2f / %.2f, balance %d solo %d, tail %d clock %d",
                            elapsed,incomingPosition-incomingStart,incomingEnd-incomingStart,balance,incomingSolo,spent,sg_visibleClockEnded);
                } else {
                    // No accepted timing for a hard cut. Do not assume a long fade.
                    sg_incomingRevealed=SGAutoDJMixPresentationShouldRevealIncoming(overlapActive,
                        sg_outgoingMixBadgeObserved,now-sg_outgoingMixBadgeObservedAt,elapsed,
                        sg_incomingPositionAtPromotion,incomingPosition,.25,.55,.70,moving);
                }
                if (sg_incomingRevealed && !observingOnly && !spent && sg_promotedPlaybackID.length) {
                    sg_badgeHandoffPair=sg_presentedPair;
                    sg_badgeHandoffPlaybackID=sg_promotedPlaybackID;
                    sg_badgeHandoffAt=now;
                    // Remember the actual B occurrence independently of the
                    // short-lived badge, including while B/C is being planned.
                    sg_restartPlayback=[sg_promotedPlaybackID copy];
                    sg_restartUID=[text(state.track.UID) copy];
                    sg_restartURI=[SGURIString(state.track.URI) copy];
                    sg_restartRoute=[mixOutputRouteIdentity() copy];
                    sg_restartUntil=now+12.+fmin(45.,fmax(0.,incomingEnd-incomingPosition));
                }
            }
            if (spent && sg_incomingRevealed) {
                // Let a late PCM match arrive, without projecting a visual
                // fade onto a solo track or postponing preparation of B/C.
                if (elapsed<1.5) {
                    publishMixPresentation(0);
                    return;
                }
                overlapEnded=YES;
            }
            // A transient loss of a match must not clear the title or expose
            // Spotify's loading slider. Retain only this exact pair, bounded
            // even when a decoder never starts or the clock stops entirely.
            if (!observingOnly && !sg_incomingRevealed && elapsed<fmin(65.,fmax(10.,duration+6.))) {
                publishMixPresentation(overlapActive || displayFade ? 2 : 1);
                return;
            }
            // If A cut straight to B, no dual-source observation can end
            // the pair. Release at B's measured fade end so B/C can bind.
            if (!overlapActive && sg_incomingRevealed && moving &&
                [sg_presentedPair[@"incomingEndMeasured"] boolValue] &&
                isfinite(incomingEnd) && incomingEnd>incomingStart && incomingPosition>=incomingEnd)
                overlapEnded=YES;
            // After a cold, unplanned handoff, allow a delayed first PCM match.
            // A hard cut must release the observer promptly for B’s own pair.
            double limit = observingOnly ? 1.5 : MAX(10., [sg_presentedPair[@"durationMs"] doubleValue] / 1000. + 4.);
            if(isfinite(incomingEnd)&&incomingEnd>0&&isfinite(incomingPosition)&&incomingPosition>=0)
                limit=MAX(limit,incomingEnd-incomingPosition+2.);
            // Buffering can consume the wall-clock budget before B has
            // crossed its fade. Keep a confirmed, advancing fade alive.
            BOOL advancingFade=overlapActive && moving && elapsed<65. &&
                isfinite(incomingEnd) && incomingPosition<incomingEnd;
            if (!overlapEnded && ((observingOnly && overlapActive) || advancingFade ||
                SGAutoDJMixPresentationUnconfirmedWindowOpen(elapsed,fmin(65.,limit)))) {
                publishMixPresentation(observingOnly ? (overlapActive ? 2 : 0) :
                    SGAutoDJMixPhaseAfterPromotion(overlapActive || displayFade,NO,sg_incomingRevealed,NO));
                return;
            }
        }
        // Bind B/C in this very update if it is ready. A's old timer is about
        // to be invalidated and cannot deliver another readiness refresh.
        finishedPromotion=YES;
        checkNewReadyPair=YES;
        clearMixPresentationHold();
    } else if (sg_presentedPair) {
        BOOL sameOutgoing=mixPresentationOutgoingOccurrenceMatches(state);
        BOOL futureMatches=mixPresentationFutureMatchesPair(state);
        double cue=[sg_presentedPair[@"startAms"]doubleValue]/1000.;
        double duration=[sg_presentedPair[@"durationMs"]doubleValue]/1000.;
        double position=SGSingSourcePosition(state);
        if (sameOutgoing && futureMatches) sg_lastExactFutureAt=now;
        if (sameOutgoing && !sg_promotedAt && !observingOnly && !sg_queueEditPending) {
            double source=[sg_presentedPair[@"outgoingSourceSeconds"] doubleValue];
            // The player-menu receipt can omit the full source bounds. Its
            // native duration may stop at the start of a planned overlap.
            if (!(source>0.) && cue>0. && duration>0.)
                source=fmax(state.duration,cue+duration);
            if (state.playbackSpeed>0. && isfinite(position))
                sg_outgoingTail=SGAutoDJObserveTail(now,position,source,state.playbackSpeed);
        }
        if (!observingOnly && sameOutgoing && futureMatches && !sg_queueEditPending &&
            tempoTransportAvailable(state) && position>=cue-5. &&
            [sg_presentedPair[@"nativeOutgoingCueReadback"] boolValue])
            SGDJObserveAccentClock(&sg_accentClock,SGAutoDJControlEpochRead(),cue,position,now);
        if (sg_lastExactFutureAt && !sg_mixBeganAt && !sg_nativeMixBeganAt &&
            SGAutoDJHoldMissingNext(!observingOnly,sameOutgoing,sg_queueEditPending,
                !presentationNextTrack(state),now-sg_lastExactFutureAt,position,cue)) {
            publishMixPresentation(1);
            return;
        }
        BOOL stillOutgoing=SGAutoDJPresentationContinuationAllowed(
            sameOutgoing,futureMatches,sg_queueEditPending,cue,duration,position);
        if (!stillOutgoing || (observingOnly && !SGAutoDJMixObservationWindow(state.duration,position)))
            clearMixPresentationHold();
        else {
            // This timestamp marks continued identity/scope validation, not
            // audible overlap. `Mixing` remains gated by confirmed PCM below.
            sg_lastMixReadyAt=now;
            primeMixWitness(state);
            // Renderer overlap can begin while the outgoing occurrence is
            // still current. Latch it for this exact pair across promotion.
            if (sameOutgoing && futureMatches) {
                if (observingOnly) scheduleManualOutro(state,position);
                else scheduleOutgoingAccent(state,position,cue);
            }
            observeMixOverlap(state,now, sameOutgoing && futureMatches);
            if (sameOutgoing && futureMatches && !sg_mixBeganAt) beginOutgoingTempo(state,sg_presentedPair,sg_mixPresentationRoute);

            if (sg_mixBeganAt) {
                BOOL active=!SGMixAudioWitnessIncomingSolo(SGPlayerSourceEpoch()) &&
                    (observingOnly ? SGMixAudioWitnessConfirmedTicks(SGPlayerSourceEpoch())!=0 :
                        (now-sg_mixingShownAt<=.30 || (position>=cue && position<cue+duration)));
                publishMixPresentation(active ? 2 : 0);
                return;
            }
        }
    }
    if (!checkNewReadyPair) {
        if (!sg_presentedPair) publishMixPresentation(0);
        return;
    }
    NSDictionary *ready=sg_queueEditPending ? nil : [sg_streaming playerMixReadyPair];
    NSDictionary *candidate=ready ?: (sg_presentedPair ? nil : mixObservationPair(state));
    if (candidate) {
        sg_lastMixReadyAt=now;
        BOOL receiptForWarmPair=ready && [sg_presentedPair[@"observationOnly"] boolValue] &&
            mixPairsSharePlaybackIdentity(sg_presentedPair,ready);
        if (!receiptForWarmPair && !mixPresentationPairsEquivalent(sg_presentedPair,candidate)) {
            clearMixPresentationHold();
            sg_presentedPair=candidate;
            if (ready && mixPresentationFutureMatchesPair(state)) sg_lastExactFutureAt=now;
            sg_mixPresentationOutput=SGPlayerMusicOutput();
            sg_mixPresentationRoute=mixOutputRouteIdentity();
            sg_lastMixReadyAt=now;
            // repeats: the mix can start between track callbacks; ends when the presented pair is cleared
            sg_mixPresentationTimer=[NSTimer timerWithTimeInterval:.10 repeats:YES block:^(__unused NSTimer *timer) {
                refreshMixPresentation(NO);
            }];
            sg_mixPresentationTimer.tolerance=.01;
            [NSRunLoop.mainRunLoop addTimer:sg_mixPresentationTimer forMode:NSRunLoopCommonModes];
            primeMixWitness(state);
        } else {
            // Keep current diagnostics fresh without throwing away the
            // confirmed source history for transient telemetry changes.
            sg_presentedPair=candidate;
        }
    }
    // Keep the two names with this exact occurrence. During an overlap the
    // live queue may already show B and C while the panel describes A and B.
    if (sg_presentedPair && !sg_promotedAt && mixPresentationOutgoingOccurrenceMatches(state)
        && mixPresentationFutureMatchesPair(state)) {
        SPTPlayerTrack *following=presentationNextTrack(state);
        if (text(state.track.trackTitle).length) sg_panelOutgoingTitle=[state.track.trackTitle copy];
        if (text(following.trackTitle).length) sg_panelIncomingTitle=[following.trackTitle copy];
    }
    if (ready && sg_presentedPair) {
        // A menu pick may precede the first ready receipt. Pin it to this
        // outgoing occurrence before the chooser advances to the next one.
        NSDictionary *pick=SGDJSelection();
        if (!sg_promotedAt && !sg_mixBeganAt && [pick[@"playback"] isEqual:ready[@"playbackID"]] &&
            [pick[@"uri"] isEqual:ready[@"uri"]] && [pick[@"style"] length])
            sg_overlapProfile=activeProfile(ready);
        bindMaterializedEnvelope(ready,state);
        prepareStemsIfNeeded(sg_presentedPair);
    }
    // Keep the prepared label if the admitted pair remains the exact next
    // occurrence. If the projection has advanced to another item, retain only
    // the bounded PCM observer; do not show a stale Auto mix label for B.
    BOOL samePreparedNext=sg_presentedPair && ![sg_presentedPair[@"observationOnly"] boolValue] &&
        mixPresentationOutgoingOccurrenceMatches(state) &&
        mixPresentationFutureMatchesPair(state);
    publishMixPresentation(finishedPromotion ? SGAutoDJMixPhaseAfterPromotion(NO,YES,YES,ready!=nil) :
        (ready || samePreparedNext ? 1 : 0));
}
static void SGAutoDJStreamingCancelForTypedControl(NSString *kind);
#import "SGAutoDJMixNow.inc"
static BOOL replayOutgoing(SPTPlayerState *live, NSDictionary *pair) {
    SPTPlayerTrack *next=presentationNextTrack(live);
    if (![next isKindOfClass:objc_getClass("SPTPlayerTrack")]) return NO;
    return [pair[@"uri"] isEqual:SGURIString(live.track.URI)] &&
        [pair[@"uid"] isEqual:text(live.track.UID)] &&
        [pair[@"nextURI"] isEqual:SGURIString(next.URI)] &&
        [pair[@"nextUID"] isEqual:text(next.UID)];
}
static BOOL replayScope(SPTPlayerState *live, NSDictionary *pair) {
    return live && pair && !sg_queueEditPending && SGFlag(SGKeyAutoMix,NO) &&
        NSProcessInfo.processInfo.systemUptime<sg_replayUntil &&
        [sg_replayRoute isEqual:mixOutputRouteIdentity()] &&
        [pair[@"sessionID"] isEqual:text(live.sessionID)] &&
        [pair[@"contextURI"] isEqual:SGURIString(live.contextURI)] &&
        (SGPlayerMusicOutput() || portableLocalRoute(live));
}
NSDictionary *SGAutoDJReplayCandidate(void) {
    if (!NSThread.isMainThread || !sg_replayPair) return nil;
    SPTPlayerState *live=SGPlayerState();
    NSDictionary *p=sg_replayPair;
    if (!replayScope(live,p) || live.isLoading || [p[@"startAms"] doubleValue]<=0) return nil;
    if (replayOutgoing(live,p) && [p[@"playbackID"] isEqual:text(live.playbackId)]) return p;
    if ([p[@"nextUID"] isEqual:text(live.track.UID)] && [p[@"nextURI"] isEqual:SGURIString(live.track.URI)] &&
        [SGPlayer() respondsToSelector:@selector(skipToPreviousTrackWithOptions:)]) return p;
    return nil;
}
BOOL SGAutoDJReplay(NSDictionary *pair) {
    if (!pair || pair!=SGAutoDJReplayCandidate() || ![SGPlayer() respondsToSelector:@selector(seekTo:)]) return NO;
    double target=fmax(0.,[pair[@"startAms"] doubleValue]/1000.-5.);
    BOOL previous=!replayOutgoing(SGPlayerState(),pair);
    if (previous) [SGPlayer() skipToPreviousTrackWithOptions:nil];
    __block BOOL done=NO;
    for (int i=0;i<(previous ? 12 : 1);i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,i*150*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            if (done || pair!=sg_replayPair) return;
            SPTPlayerState *state=SGPlayerState();
            if (state.isLoading || !replayScope(state,pair) || !replayOutgoing(state,pair) || target>=state.duration) return;
            done=YES;
            sg_replayPair=nil;
            NSString *heard=sg_replayStyle ?: (mixPairsSharePlaybackIdentity(pair,sg_presentedPair) ?
                heardMixStyle() : pair[@"transitionStyle"]);
            sg_replayFeedback=nil;
            NSMutableDictionary *feedback=nil;
            if (heard.length && ![heard isEqual:@"Automatic"] && [SGDJStyles() containsObject:heard] &&
                ![NSUserDefaults.standardUserDefaults boolForKey:SGDJLearningOff]) {
                SGDJVote(heard,1.);
                SGDJRememberLength(mixPlanPlaybackSeconds(pair),.24);
                feedback=[[pair dictionaryWithValuesForKeys:@[@"sessionID",@"contextURI",@"uri",@"uid",
                    @"nextURI",@"nextUID",@"controlRevision"]] mutableCopy];
                feedback[@"playbackID"]=text(state.playbackId);
                feedback[@"style"]=heard;
                sg_replayFeedback=feedback;
            }
            [SGPlayer() seekTo:target];
            // The normal seek handler can advance the control epoch.
            feedback[@"controlRevision"]=@(SGAutoDJControlEpochRead());
            SGAutoDJReportStage(@"mixAgain",@"seek-requested");
        });
    }
    return YES;
}
static NSDictionary *pauseReadyPairBeforeOverlap(SPTPlayerState *state) {
    if(!state||sg_queueEditPending||sg_incomingRevealed||sg_promotedPlaybackID||sg_mixBeganAt||sg_nativeMixBeganAt||sg_mixingShownAt||
       !SGFlag(SGKeyAutoMix,NO)||SGAutoMixCurrentStyle()!=SGAutoMixBeatMatched||
       (!state.isPaused&&!SGPlayerSpeedAllowed())||!canPresentCurrentMix()||state.isLoading)return nil;
    NSDictionary *ready=SGAutoDJPlayerMixPresentationState()==1 ? sg_presentedPair : nil;
    if(!ready && [sg_streaming hasAcknowledgedMixBadge]){
        NSDictionary *s=rawSnapshot();
        ready=[s dictionaryWithValuesForKeys:@[@"uri",@"uid",@"playbackID",@"sessionID",@"contextURI",
                                              @"nextURI",@"nextUID",@"controlRevision"]];
    }
    if(!ready||SGAutoDJControlEpochRead()!=[ready[@"controlRevision"]unsignedLongLongValue])return nil;
    id next=presentationNextTrack(state);
    if(!ready||![text(state.sessionID)isEqual:ready[@"sessionID"]]||
       ![SGURIString(state.contextURI)isEqual:ready[@"contextURI"]]||
       ![text(state.playbackId)isEqual:ready[@"playbackID"]]||
       ![SGURIString(state.track.URI)isEqual:ready[@"uri"]]||![text(state.track.UID)isEqual:ready[@"uid"]]||
       ![next isKindOfClass:objc_getClass("SPTPlayerTrack")]||
       ![SGURIString(((SPTPlayerTrack *)next).URI)isEqual:ready[@"nextURI"]]||
       ![text(((SPTPlayerTrack *)next).UID)isEqual:ready[@"nextUID"]])return nil;
    NSArray *route=mixOutputRouteIdentity();
    if(!route.count)return nil;
    NSMutableDictionary *held=[ready mutableCopy];held[@"pauseRouteOutputs"]=route;
    held[@"pausePendingUntil"]=@(NSProcessInfo.processInfo.systemUptime+1.);
    return [held copy];
}
static NSArray *playbackOccurrenceForResumeObservation(NSDictionary *s) {
    NSMutableArray *identity=[NSMutableArray arrayWithCapacity:5];
    for(NSString *key in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid"]){
        id value=s[key];if(![value isKindOfClass:NSString.class]||![value length])return nil;
        [identity addObject:[value copy]];
    }
    return [identity copy];
}
static void observePauseResumeEdge(NSDictionary *s) {
    if(!NSThread.isMainThread)return;
    if (sg_presentedPair && !sg_overlapProfile && SGDJSelection()[@"style"] &&
        [SGDJSelection()[@"playback"] isEqual:sg_presentedPair[@"playbackID"]] &&
        [s[@"uri"] isEqual:sg_presentedPair[@"nextURI"]] && [s[@"uid"] isEqual:sg_presentedPair[@"nextUID"]])
        sg_overlapProfile=activeProfile(sg_presentedPair);
    if (SGDJExpireOccurrence(s[@"uri"],s[@"uid"],s[@"playbackID"]))
        SGAutoDJReportStage(@"chooser",@"Automatic · new track");
    NSArray *occurrence=playbackOccurrenceForResumeObservation(s);
    BOOL paused=[s[@"paused"]isEqual:@YES],playing=[s[@"playing"]isEqual:@YES];
    BOOL resumed=occurrence&&sg_hasObservedPlaybackState&&sg_lastObservedPlaybackPaused&&!paused&&playing&&
        [sg_lastObservedPlaybackOccurrence isEqual:occurrence];
    if(!occurrence){sg_lastObservedPlaybackOccurrence=nil;sg_hasObservedPlaybackState=NO;return;}
    sg_lastObservedPlaybackOccurrence=occurrence;sg_lastObservedPlaybackPaused=paused;
    sg_hasObservedPlaybackState=YES;
    NSDictionary *held=sg_pauseResumeRetainedPair;
    if (paused && held && mixPairsSharePlaybackIdentity(held,s)) sg_pauseObserved=YES;
    if (!playing || paused || (!resumed && !held)) return;
    BOOL same=held && SGAutoDJControlEpochRead()==[held[@"controlRevision"] unsignedLongLongValue] &&
        mixPairsSharePlaybackIdentity(held,s) && [held[@"pauseRouteOutputs"] isEqual:mixOutputRouteIdentity()] &&
        SGFlag(SGKeyAutoMix,NO) && SGAutoMixCurrentStyle()==SGAutoMixBeatMatched && canPresentCurrentMix();
    if (!same) {
        sg_pauseResumeRetainedPair=nil;
        SGAutoDJStreamingCancelForTypedControl(@"resume");
        return;
    }
    double now=NSProcessInfo.processInfo.systemUptime;
    if (!resumed && !sg_pauseObserved) {
        if (now>=[held[@"pausePendingUntil"] doubleValue]) sg_pauseResumeRetainedPair=nil;
        return;
    }
    sg_pauseObserved=YES;
    if (!sg_pauseResumeRevalidationDeadline) sg_pauseResumeRevalidationDeadline=now+10.;
    if (now>=sg_pauseResumeRevalidationDeadline) {
        sg_pauseResumeRetainedPair=nil;
        clearMixPresentationHold();
        publishMixPresentation(0);
        return;
    }
    if ([s[@"localOutput"] isEqual:@YES]) {
        NSDictionary *ready=[sg_streaming playerMixReadyPair];
        if (ready && mixPairsSharePlaybackIdentity(ready,held)) {
            sg_pauseResumeRetainedPair=nil;
            sg_pauseResumeRevalidationDeadline=0;
        }
    }
}
void SGAutoDJStreamingRefresh(void) {
    dispatch_block_t refresh = ^{ if (sg_supported) {
        // Keep the UI query constant-time. The runtime computes this only on
        // main and binds readiness to its current exact occurrence pair.
        refreshMixPresentation(YES);
        if (loadingForPreparedPair(SGPlayerState(), NSProcessInfo.processInfo.systemUptime)) return;
        if ([sg_streaming awaitingClubOrderEcho]) {
            [sg_refreshQueue tick];
            if (![[sg_refreshQueue status][@"pending"] boolValue] && [sg_streaming claimClubOrderRead]) {
                if ([sg_refreshQueue witness]) [sg_refreshQueue invalidate];
                [sg_refreshQueue requestRefresh:NULL];
            }
            return;
        }
        if(sg_queueEditPending){
            double now=NSProcessInfo.processInfo.systemUptime;
            if(!SGFlag(SGKeyAutoMix,NO)||now>=sg_queueEditDeadline){
                SGAutoDJStreamingCancelForTypedControl(@"setQueue");
            }else{
                [sg_refreshQueue tick];
                NSDictionary *witness=[sg_refreshQueue witness];
                NSString *revision=witness[@"queueRevision"];
                if(revision.length&&![revision isEqual:sg_queueEditRevision]){
                    sg_queueEditPending=NO;sg_queueEditRevision=nil;
                    BOOL changed=[sg_streaming observeQueueWitnessForTypedControlChange:snapshot()];
                    BOOL preserved=[sg_streaming finishQueueChangeAfterFreshQueueRead];
                    if(changed || !preserved) {
                        SGAutoDJStreamingCancelForTypedControl(@"setQueue");
                        return;
                    }
                    [sg_streaming discardTypedControlChangeCleanup];
                }else{
                    if(witness)[sg_refreshQueue invalidate];
                    if(![[sg_refreshQueue status][@"pending"]boolValue]&&now>=sg_queueEditPollAt){
                        sg_queueEditPollAt=now+.15;
                        [sg_refreshQueue requestRefresh:NULL];
                    }
                    return; // No planner write can race the outstanding user edit.
                }
            }
        }
        NSDictionary *playback = snapshot();
        if (SGAutoDJPortableHost()) {
            static NSArray *lastPair;
            static NSUInteger pairNumber;
            NSArray *pair=@[playback[@"playbackID"] ?: @"",playback[@"uid"] ?: @"",playback[@"nextUID"] ?: @""];
            if (![lastPair isEqual:pair] && [pair[1] length] && [pair[2] length]) {
                lastPair=[pair copy];
                ++pairNumber;
            }
            if (pairNumber) SGAutoDJReportStage(@"pair",@(pairNumber).stringValue);
        }
        if (SGAutoDJPortableHost() && playback[@"searchFallbackStart"])
            SGAutoDJReportStage(@"publicationOrder",@"outgoing-first");
        observePauseResumeEdge(playback);
        if ([playback[@"enabled"] boolValue] && [playback[@"localOutput"] boolValue] &&
            [playback[@"playing"] boolValue] && ![playback[@"sing"] boolValue])
            SGKaraokePrepareAutoDJLyrics(playback[@"uri"],playback[@"nextURI"]);
        if(sg_streaming&&[sg_streaming observeQueueWitnessForTypedControlChange:snapshot()]){
            // Search Add/Remove/Reorder may mutate the queue without crossing
            // SPTEsperantoPlayer.setQueue. Authorize only the semantic fresh
            // same-current/new-NEXT revision edge; same-pair metadata writes
            // and natural current promotion do not match this predicate.
            SGAutoDJStreamingCancelForTypedControl(@"setQueue");return;
        }
        initialModeCleanupTick();
        if (SGAutoDJPortableHost() && [playback[@"playing"] boolValue]) {
            NSDictionary *q=[sg_refreshQueue status];
            if (![q[@"pending"] boolValue] && ![q[@"fresh"] boolValue] && [q[@"reason"] length])
                SGAutoDJReportStage(@"queueUnavailable",q[@"reason"]);
        }
        // The control request is finished. Read the exact ordered rows on
        // this turn before another metadata read can displace their echo.
        if ([sg_streaming awaitingPortableQueueEcho]) {
            [sg_refreshQueue tick];
            if ([[sg_refreshQueue status][@"pending"] boolValue]) return;
            NSDictionary *echo = [sg_refreshQueue witness];
            if (!echo) {
                NSString *failure = nil;
                [sg_refreshQueue requestRefresh:&failure];
                if (failure.length) SGAutoDJReportStage(@"queueRead",failure);
                return;
            }
            NSArray *rows = echo[@"nextTracks"];
            NSDictionary *next = rows.firstObject;
            SPTPlayerState *liveState=SGPlayerState();
            id first=liveState.future.firstObject;
            SPTPlayerTrack *liveNext=[first isKindOfClass:objc_getClass("SPTPlayerTrack")] ? first : nil;
            BOOL same=[SGURIString(liveState.track.URI) isEqual:echo[@"currentURI"]] &&
                [liveState.track.UID isEqual:echo[@"currentUID"]] &&
                [SGURIString(liveNext.URI) isEqual:next[@"uri"]] && [liveNext.UID isEqual:next[@"uid"]];
            NSString *liveMode=!same ? @"pair-changed" : !liveNext.metadata[@"automix.mode"] ?
                @"absent" : [liveNext.metadata[@"automix.mode"] isEqual:@"auto"] ? @"auto" : @"other";
            NSString *recipeKey=@"automix.auto_transition_recipe";
            NSString *playerRecipe=liveState.track.metadata[recipeKey];
            NSString *queueRecipe=echo[@"currentMetadata"][recipeKey];
            SGAutoDJReportStage(@"outgoingRead",!same ? @"pair-changed" :
                [playerRecipe isEqual:queueRecipe] && playerRecipe.length ? @"both-match" :
                playerRecipe.length && queueRecipe.length ? @"conflict" :
                playerRecipe.length ? @"player-only" : queueRecipe.length ? @"queue-only" : @"both-absent");
            SGAutoDJReportStage(@"directRead",[NSString stringWithFormat:@"generation=%@ player=%@ queue=%@",
                echo[@"acceptedGeneration"],liveMode,next[@"canonicalMode"]?:@"unknown"]);
            SGAutoDJReportStage(@"queueRead",[NSString stringWithFormat:@"current=%@ next=%@ recipe=%d",
                echo[@"currentCanonicalMode"] ?: @"unknown",next[@"canonicalMode"] ?: @"unknown",
                echo[@"currentMetadata"][@"automix.auto_transition_recipe"] != nil]);
            [sg_streaming tick];
            refreshMixPresentation(YES);
            return;
        }
        BOOL prerequisiteReadsAllowed=SGAutoDJPrerequisiteReadsAllowed(sg_streaming);
        // A fresh ordered GetQueue response is already authoritative work in
        // hand. Let the first A→B runtime consume that exact current-row echo
        // before starting another auxiliary queue read, whose pending callback
        // would otherwise return below and postpone native reconciliation.
        BOOL auxiliaryReadPending=[[sg_queueWitness status][@"pending"] boolValue] ||
            [[sg_sourceDurationProbe status][@"pending"] boolValue] ||
            [[sg_refreshQueue status][@"pending"] boolValue];
        if (!auxiliaryReadPending && !sg_queueEditPending && !sg_mixBeganAt && !sg_accentAttempted &&
            [sg_streaming submitClubOrderIfIdle:^{
                [sg_queueWitness invalidate];
                [sg_refreshQueue invalidate];
                // The first read follows dispatch. Further attempts are bounded
                // and cannot loop on an unchanged native queue revision.
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,120*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                    if ([sg_streaming awaitingClubOrderEcho]) SGAutoDJStreamingRefresh();
                });
            }]) return;
        NSDictionary *acceptedOrderedWitness=[sg_refreshQueue witness];
#if SG_DRIVER
        BOOL firstPriority=[sg_streaming firstPairPrerequisitePriority];
        BOOL reservedBefore=[sg_streaming reservesNativeTransport];
        BOOL callerGate=SGAutoDJCanConsumeFirstPairOrderedWitness(sg_streaming,acceptedOrderedWitness,auxiliaryReadPending);
        NSMutableDictionary *callerEvidence=[@{ @"refresh":@(++sg_firstPairCallerRefreshes),
            @"firstPairPriority":@(firstPriority),@"reservesBefore":@(reservedBefore),
            @"auxiliaryReadPending":@(auxiliaryReadPending),
            @"orderedWitnessFresh":@(acceptedOrderedWitness!=nil),
            @"orderedGeneration":acceptedOrderedWitness[@"acceptedGeneration"]?:@0,
            @"orderedAgeSeconds":acceptedOrderedWitness[@"receivedAt"]?@(NSProcessInfo.processInfo.systemUptime-[acceptedOrderedWitness[@"receivedAt"]doubleValue]):@(-1),
            @"preTickGate":@(callerGate),@"preTickCount":@0,@"secondTickGate":@NO,
            @"secondTickCount":@0} mutableCopy];
        if(!firstPriority)callerEvidence[@"blockedReason"]=@"first-pair-priority-false";
        else if(auxiliaryReadPending)callerEvidence[@"blockedReason"]=@"auxiliary-read-pending";
        else if(!acceptedOrderedWitness)callerEvidence[@"blockedReason"]=@"ordered-witness-unavailable";
        else if(!callerGate)callerEvidence[@"blockedReason"]=@"native-reservation-active";
        sg_firstPairCallerStatus=[callerEvidence copy];
#else
        BOOL callerGate=SGAutoDJCanConsumeFirstPairOrderedWitness(sg_streaming,acceptedOrderedWitness,auxiliaryReadPending);
#endif
        if(callerGate) {
            [sg_streaming tick];
#if SG_DRIVER
            ++sg_firstPairCallerTicks;callerEvidence[@"preTickCount"]=@1;
#endif
            if([sg_streaming reservesNativeTransport]){
#if SG_DRIVER
                callerEvidence[@"exitReserves"]=@YES;callerEvidence[@"ticksTotal"]=@(sg_firstPairCallerTicks);sg_firstPairCallerStatus=[callerEvidence copy];
#endif
                silenceTick();return;
            }
#if SG_DRIVER
            callerEvidence[@"reservesAfterFirstTick"]=@NO;
#endif
            // The first bounded tick reconciles the ACK against the fresh A row;
            // the second admits the held refresh. Recheck every reader and the
            // one-second witness before either native mutation can be submitted.
            auxiliaryReadPending=[[sg_queueWitness status][@"pending"] boolValue] ||
                [[sg_sourceDurationProbe status][@"pending"] boolValue] ||
                [[sg_refreshQueue status][@"pending"] boolValue];
            acceptedOrderedWitness=[sg_refreshQueue witness];
            BOOL secondTickGate=SGAutoDJCanConsumeFirstPairOrderedWitness(sg_streaming,acceptedOrderedWitness,auxiliaryReadPending);
#if SG_DRIVER
            callerEvidence[@"secondTickGate"]=@(secondTickGate);
#endif
            if(secondTickGate) {
                [sg_streaming tick];
#if SG_DRIVER
                ++sg_firstPairCallerTicks;callerEvidence[@"secondTickCount"]=@1;
#endif
                if([sg_streaming reservesNativeTransport]){
#if SG_DRIVER
                    callerEvidence[@"exitReserves"]=@YES;callerEvidence[@"ticksTotal"]=@(sg_firstPairCallerTicks);sg_firstPairCallerStatus=[callerEvidence copy];
#endif
                    silenceTick();return;
                }
            }
        }
#if SG_DRIVER
        callerEvidence[@"ticksTotal"]=@(sg_firstPairCallerTicks);
        callerEvidence[@"exitReserves"]=@([sg_streaming reservesNativeTransport]);
        sg_firstPairCallerStatus=[callerEvidence copy];
#endif
        BOOL recommendationTicked=NO;
        if(!callerGate&&SGAutoDJCanConsumeRecommendationWitness(
            sg_streaming,acceptedOrderedWitness,
            [[sg_queueWitness status][@"fresh"] boolValue],
            [[sg_sourceDurationProbe status][@"fresh"] boolValue],auxiliaryReadPending)){
            [sg_streaming tick];
            recommendationTicked=YES;
            if([sg_streaming reservesNativeTransport]){silenceTick();return;}
        }
        // The exact A/B track URIs are already present in the player snapshot.
        // Start the duration read before queue-witness reads when the native
        // unary slot is idle; the subsequent ordered-row proof remains required
        // before planning can publish or mutate metadata. Both reads stay
        // serialized, and the duration probe revalidates the full pair identity
        // on response.
        BOOL durationReadPending=[[sg_sourceDurationProbe status][@"pending"] boolValue];
        BOOL queueReadPending=[[sg_queueWitness status][@"pending"] boolValue];
        BOOL orderedQueueReadPending=[[sg_refreshQueue status][@"pending"] boolValue];
        if(SGAutoDJShouldPrioritizeSourceDurationRead(sg_streaming,durationReadPending,
                                                     queueReadPending,orderedQueueReadPending)){
            [sg_sourceDurationProbe observeAutomatically];
            [sg_sourceDurationProbe tick];
            if([[sg_sourceDurationProbe status][@"pending"] boolValue]){silenceTick();return;}
        }
        [sg_refreshQueue tick];
        if ([[sg_refreshQueue status][@"pending"] boolValue]) {
            if (!prerequisiteReadsAllowed) [sg_refreshQueue invalidate];
            else { silenceTick(); return; }
        }
        // One native arbiter: the runtime's active operation/future scheduler
        // excludes auxiliary reads. An idle post-ACK cleanup may need fresh
        // canonical queue proof, so pending echo state alone never reserves it.
        if(!prerequisiteReadsAllowed) {
            if([[sg_queueWitness status][@"pending"] boolValue])[sg_queueWitness invalidate];
            if([[sg_sourceDurationProbe status][@"pending"] boolValue])[sg_sourceDurationProbe invalidate];
            if([[sg_refreshQueue status][@"pending"] boolValue])[sg_refreshQueue invalidate];
        } else {
            if(needsQueueWitness(rawSnapshot()))[sg_queueWitness tick];else[sg_queueWitness invalidate];
            if([[sg_queueWitness status][@"pending"] boolValue]){silenceTick();return;}
            [sg_sourceDurationProbe observeAutomatically];
            [sg_sourceDurationProbe tick];
            if([[sg_sourceDurationProbe status][@"pending"] boolValue]){silenceTick();return;}
            NSDictionary *s=rawSnapshot();
            if(needsQueueWitness(s) && [s[@"localOutput"]boolValue] && [s[@"playing"]boolValue] &&
               SGAutoDJContextKindForURI(s[@"contextURI"])!=SGAutoDJContextUnsupported && ![sg_refreshQueue witness]){
                NSString *error=nil;[sg_refreshQueue requestRefresh:&error];
                if([[sg_refreshQueue status][@"pending"]boolValue]){silenceTick();return;}
            }
        }
        if(!recommendationTicked)[sg_streaming tick];
        refreshMixPresentation(YES);
        silenceTick();
    } };
    if (NSThread.isMainThread) refresh(); else dispatch_async(dispatch_get_main_queue(), refresh);
}

static NSUInteger sg_styleRequest;
static NSString *sg_styleMessage;
static NSDictionary *sg_stylePair;
static BOOL styleEffectHeard(void) {
    // A short fill can finish before promotion. Keep the edit window closed
    // until this occurrence is cleared, even after its request has disarmed.
    return sg_accentAttempted && sg_accentStyle.length && SGDJAccentChangedFrames()>0;
}
static BOOL styleMixStarted(void) {
    return styleEffectHeard() || sg_mixBeganAt || sg_nativeMixBeganAt || sg_promotedAt || SGAutoDJPlayerMixPresentationState()==2 ||
        (sg_witnessPrimed && SGMixAudioWitnessConfirmedTicks(SGPlayerSourceEpoch()));
}
NSDictionary *SGAutoDJNextTransition(void) {
    if (!NSThread.isMainThread || !sg_presentedPair || sg_queueEditPending) return nil;
    NSMutableDictionary *p=[sg_presentedPair mutableCopy];
    NSDictionary *profile=sg_overlapProfile ?: activeProfile(p);
    NSString *planned=SGDJPlayableStyle(p,profile,sg_preparedStems!=nil);
    BOOL heard=styleEffectHeard();
    p[@"chosen"]=heard ? heardMixStyle() : planned;
    p[@"effectRendered"]=@(heard);
    p[@"intensity"]=profile[@"intensity"] ?: @1;
    if (sg_panelOutgoingTitle.length) p[@"trackTitle"]=sg_panelOutgoingTitle;
    if (sg_panelIncomingTitle.length) p[@"nextTitle"]=sg_panelIncomingTitle;
    if (sg_stemMessage) p[@"stemStatus"]=sg_stemMessage;
    return p;
}
static void refreshPreparation(void) {
    ++sg_prepareSerial;
    sg_preparePair=nil; sg_preparedStems=nil;
    prepareStemsIfNeeded(sg_presentedPair);
}
void SGAutoDJRegenerate(void) {
    NSDictionary *pair=SGAutoDJNextTransition();
    if (!pair || styleMixStarted()) return;
    NSArray *rank=SGDJRanked(pair,SGDJProfile(),NO);
    NSUInteger i=[rank indexOfObject:pair[@"chosen"]];
    for (NSUInteger j=0;j<rank.count;j++) {
        NSString *option=rank[((i==NSNotFound?0:i+1)+j)%rank.count];
        if (![option isEqual:pair[@"chosen"]] && SGDJKind(option)) {
            sg_onePair=sg_presentedPair; sg_oneStyle=option;
            sg_stylePair=sg_presentedPair;
            sg_styleMessage=[NSString stringWithFormat:@"%@ · this transition only",option];
            refreshPreparation();
            return;
        }
    }
    sg_stylePair=sg_presentedPair; sg_styleMessage=@"No other compatible effect on this cue.";
}
void SGAutoDJSetDepth(float depth) {
    if (depth<.25 || depth>1 || !isfinite(depth)) return;
    NSUserDefaults *prefs=NSUserDefaults.standardUserDefaults;
    [prefs setFloat:depth forKey:SGDJDepthKey];
    NSString *key=SGDJFavoriteKey(sg_presentedPair[@"uri"],sg_presentedPair[@"nextURI"]);
    if (!styleMixStarted() && key && [SGDJProfile()[@"style"] isEqual:@"Automatic"]) {
        NSMutableDictionary *saved=[[prefs dictionaryForKey:key] mutableCopy];
        if (saved) { saved[@"intensity"]=@(depth); [prefs setObject:saved forKey:key]; }
    }
    if (!styleMixStarted()) refreshPreparation();
}
void SGAutoDJToggleFavorite(NSDictionary *pair) {
    if (!mixPresentationPairsEquivalent(sg_presentedPair,pair)) return;
    NSString *key=SGDJFavoriteKey(pair[@"uri"],pair[@"nextURI"]);
    if (!key || ![pair[@"recipeIdentity"] isKindOfClass:NSString.class] || ![pair[@"recipeIdentity"] length]) return;
    NSUserDefaults *prefs=NSUserDefaults.standardUserDefaults;
    if ([prefs dictionaryForKey:key]) [prefs removeObjectForKey:key];
    else [prefs setObject:@{@"recipe":pair[@"recipeIdentity"],@"style":pair[@"chosen"],
        @"intensity":pair[@"intensity"]} forKey:key];
    if (!styleMixStarted()) refreshPreparation();
}
NSString *SGAutoDJTransitionStyleStatus(void) {
    if ([sg_presentedPair[@"observationOnly"] boolValue] && !sg_mixBeganAt) {
        NSString *picked=SGDJSelection()[@"style"];
        if (SGDJKind(picked)) return [NSString stringWithFormat:@"%@ · ending effect only unless a mix is confirmed.",picked];
        if (SGDJStemKind(picked)) return @"Waiting for compatible timing and two matched local recordings.";
        return nil;
    }
    if (styleEffectHeard() && !sg_promotedAt && !sg_mixBeganAt && !sg_nativeMixBeganAt)
        return @"The effect has started. Automatic returns on the next song.";
    if (styleMixStarted()) return @"Mixing now. Automatic returns on the next song.";
    if (sg_presentedPair && !sg_queueEditPending) {
        NSDictionary *profile=activeProfile(sg_presentedPair);
        NSString *wanted=profile[@"style"];
        // A live stereo fallback does not verify a new phrase window.
        if (sg_styleMessage.length && ([wanted isEqual:@"Vocal Handoff"] || SGDJTailEdit(sg_presentedPair,wanted)) &&
            mixPairsSharePlaybackIdentity(sg_stylePair,sg_presentedPair)) return sg_styleMessage;
        if (SGDJPlayableArrangement(sg_presentedPair,profile) && !sg_preparedStems)
            return [NSString stringWithFormat:@"%@ · live stereo · this song only",wanted];
        if ([sg_styleMessage hasSuffix:@"checking current pair"] &&
            mixPairsSharePlaybackIdentity(sg_stylePair,sg_presentedPair)) return sg_styleMessage;
        if (![wanted isEqual:@"Automatic"] && ![wanted isEqual:SGDJPlayableStyle(sg_presentedPair,profile,sg_preparedStems!=nil)] && !sg_stemMessage)
            return [NSString stringWithFormat:@"%@ needs another cue. The current transition is unchanged.",wanted];
    }
    return mixPairsSharePlaybackIdentity(sg_stylePair,sg_presentedPair) ? sg_styleMessage : nil;
}
static void verifyStyleReceipt(NSUInteger serial, NSDictionary *old, NSString *style, NSString *expected, int left) {
    if (serial!=sg_styleRequest || styleMixStarted() || sg_queueEditPending) return;
    NSDictionary *ready=[sg_streaming playerMixReadyPair];
    if (ready && !mixPairsSharePlaybackIdentity(old,ready)) return;
    if (SGDJStyleReceiptMatches(old,ready,expected)) {
        sg_styleMessage=[NSString stringWithFormat:@"%@ · updated for this transition.",style];
        SGAutoDJReportStage(@"styleChange",sg_styleMessage);
        refreshMixPresentation(YES);
    } else if (left>0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,250*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            verifyStyleReceipt(serial,old,style,expected,left-1);
        });
    } else {
        sg_styleMessage=@"No new cue confirmed for this song.";
        SGAutoDJReportStage(@"styleChange",sg_styleMessage);
    }
}
void SGAutoDJSelectTransitionStyle(NSString *style) {
    if (!NSThread.isMainThread || ![SGDJStyles() containsObject:style]) return;
    // A previous menu write can briefly hide the receipt or leave the old
    // one visible. Remember only which replacement that write may produce.
    static NSDictionary *lastSubmission;
    BOOL started=styleMixStarted();
    if (!started && sg_scheduledAtCue) {
        SGDJAccentStop(); sg_scheduledAtCue=NO; sg_accentAttempted=NO; sg_overlapProfile=nil; sg_accentStyle=nil;
    }
    if (started && !sg_overlapProfile && sg_presentedPair) sg_overlapProfile=activeProfile(sg_presentedPair);
    NSDictionary *ready=started ? nil : [sg_streaming playerMixReadyPair];
    NSDictionary *anchor=sg_presentedPair;
    NSUInteger serial=++sg_styleRequest;
    sg_stylePair=ready;
    sg_styleMessage=nil;
    SPTPlayerState *liveStyle=SGPlayerState();
    if (started) {
        // The UI can already be showing B while A→B is still audible.
        // Keep A's rendering frozen but bind the menu choice to B→C.
        NSString *liveID=text(liveStyle.playbackId);
        if (liveID.length && [sg_presentedPair[@"playbackID"] length] &&
            ![liveID isEqual:sg_presentedPair[@"playbackID"]] && mixPresentationIncoming(liveStyle)) {
            SGDJChooseOccurrence(style,SGURIString(liveStyle.track.URI),text(liveStyle.track.UID),liveID);
            SGAutoDJReportStage(@"styleChange",[style stringByAppendingString:@" · incoming track only"]);
        } else SGAutoDJReportStage(@"styleChange",@"current transition already underway");
        return;
    }
    SGDJChooseOccurrence(style,SGURIString(liveStyle.track.URI),text(liveStyle.track.UID),text(liveStyle.playbackId));
    sg_onePair=nil; sg_oneStyle=nil;
    if (!started && ready && SGDJKind(style)) {
        sg_onePair=ready; sg_oneStyle=style;
    }
    if (!started) {
        sg_overlapProfile=ready && ![style isEqual:@"Automatic"] ? activeProfile(ready) : nil;
        refreshPreparation();
    }
    // A menu pick is local to A→B. Invalidating the global planner here
    // also retracts an unrelated B→C request and can trigger queue cleanup.
    if (!SGDJKind(style))
        [NSNotificationCenter.defaultCenter postNotificationName:@"SGAutoDJPlanSettingsChanged" object:nil];
    SGAutoDJStreamingRefresh();
    if (sg_queueEditPending || (!ready && !anchor)) {
        SGAutoDJReportStage(@"styleChange",[style stringByAppendingString:@" · current track only"]);
        return;
    }
    void (^request)(NSDictionary *)=^(NSDictionary *target) {
        sg_stylePair=target;
        [sg_streaming replanReadyPair:target style:style stillReady:^BOOL{
            return serial==sg_styleRequest && !sg_queueEditPending && !styleMixStarted() &&
                mixPairsSharePlaybackIdentity(target,sg_presentedPair) &&
                [target[@"recipeIdentity"] isEqual:sg_presentedPair[@"recipeIdentity"]];
        } report:^(NSString *message, NSString *submittedRecipe) {
            if (serial!=sg_styleRequest) return;
            sg_styleMessage=[NSString stringWithFormat:@"%@ · %@",style,message];
            SGAutoDJReportStage(@"styleChange",sg_styleMessage);
            if (!submittedRecipe.length) return;
            lastSubmission=@{@"pair":target,@"recipe":submittedRecipe,@"style":style,
                             @"until":@(NSProcessInfo.processInfo.systemUptime+8.)};
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,250*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                verifyStyleReceipt(serial,target,style,submittedRecipe,32);
            });
        }];
    };
    if (lastSubmission && (NSProcessInfo.processInfo.systemUptime>=[lastSubmission[@"until"] doubleValue] ||
        !mixPresentationPairsEquivalent(lastSubmission[@"pair"],anchor))) lastSubmission=nil;
    if (ready && !lastSubmission) { request(ready); return; }

    // Defer only the new, unsent choice once. A working live effect needs
    // no replacement. Never resend the preceding command or follow a new pair.
    BOOL (^playsLocally)(NSDictionary *)=^BOOL(NSDictionary *p) {
        // Match replanReadyPair: an effect on the existing bus cannot
        // change B's pickup or the outgoing vocal curves.
        if (([style isEqual:@"Vocal Handoff"] && ![p[@"dj"][@"vocalRelay"] boolValue]) ||
            SGDJTailEdit(p,style)) return NO;
        NSDictionary *profile=@{@"style":style};
        return SGDJPlayableArrangement(p,profile) ||
            ([style isEqual:@"Long Blend"] && SGDJAlreadyLongBlend(p)) ||
            (SGDJKind(style) && [SGDJPlayableStyle(p,profile,NO) isEqual:style]);
    };
    BOOL alreadySubmitted=[style isEqual:lastSubmission[@"style"]];
    if (![anchor[@"recipeIdentity"] length] || [anchor[@"observationOnly"] boolValue] ||
        (!lastSubmission && playsLocally(anchor)) ||
        !mixPresentationOutgoingOccurrenceMatches(liveStyle) || !mixPresentationFutureMatchesPair(liveStyle)) return;
    NSString *expected=lastSubmission[@"recipe"];
    __weak typeof(sg_streaming) owner=sg_streaming;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,600*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        if (!owner || owner!=sg_streaming || serial!=sg_styleRequest || sg_queueEditPending || styleMixStarted() ||
            ![style isEqual:SGDJProfile()[@"style"]]) return;
        SPTPlayerState *live=SGPlayerState();
        if (!tempoTransportAvailable(live) || !mixPresentationOutgoingOccurrenceMatches(live) ||
            !mixPresentationFutureMatchesPair(live)) return;
        NSDictionary *fresh=[sg_streaming playerMixReadyPair];
        if (!mixPairsSharePlaybackIdentity(anchor,fresh) ||
            ![anchor[@"runtimeGeneration"] isEqual:fresh[@"runtimeGeneration"]] ||
            !(mixPresentationPairsEquivalent(anchor,fresh) || SGDJStyleReceiptMatches(anchor,fresh,expected))) return;
        // The runtime checks its full 12/18 s lead and queue proof again.
        double pos=SGSingSourcePosition(live);
        if (!(pos>=0 && [anchor[@"startAms"] doubleValue]/1000.-pos>12. &&
            [fresh[@"startAms"] doubleValue]/1000.-pos>12.)) return;
        // The superseded verifier cannot refresh the UI for us. Only adopt
        // the exact receipt of our previous write over its original plan.
        if (!mixPresentationPairsEquivalent(fresh,sg_presentedPair) &&
            mixPresentationPairsEquivalent(anchor,sg_presentedPair) &&
            SGDJStyleReceiptMatches(anchor,fresh,expected)) refreshMixPresentation(YES);
        if (!alreadySubmitted && !playsLocally(fresh) && serial==sg_styleRequest && !sg_queueEditPending && !styleMixStarted() &&
            mixPresentationPairsEquivalent(fresh,sg_presentedPair)) request(fresh);
    });
}

void SGAutoDJStreamingStyleChanged(void) {
    dispatch_block_t replan = ^{
        [NSNotificationCenter.defaultCenter postNotificationName:@"SGAutoDJPlanSettingsChanged" object:nil];
        [sg_streaming replanFuturePairForStyleChange];
        SGAutoDJStreamingRefresh();
    };
    if (NSThread.isMainThread) replan(); else dispatch_async(dispatch_get_main_queue(), replan);
}

void SGAutoDJStreamingCancel(void) {
    SGDJAccentStop();
    atomic_store_explicit(&sg_playerMixPresentationState, 0, memory_order_release);
    SGAutoDJControlEpochInvalidate();
    dispatch_block_t cancel = ^{
        sg_pauseResumeRetainedPair=nil;
        clearMixPresentationHold();
        publishMixPresentation(0);
        sg_queueEditPending=NO;sg_queueEditRevision=nil;
        sg_queueEditDeadline=sg_queueEditPollAt=0;
        [sg_sourceDurationProbe invalidate];
        [sg_refreshQueue invalidate];
        [sg_queueWitness invalidate]; [sg_streaming invalidate]; SGAutoDJSilenceReset(); sg_quietPosition = -1; sg_quietAdvancedAt = 0; };
    if (NSThread.isMainThread) cancel(); else dispatch_async(dispatch_get_main_queue(), cancel);
}

static void SGAutoDJStreamingCancelForTypedControl(NSString *kind) {
    SGDJAccentStop();
    atomic_store_explicit(&sg_playerMixPresentationState, 0, memory_order_release);
    const uint64_t revision=SGAutoDJControlEpochInvalidate();
    dispatch_block_t cancel=^{
        sg_pauseResumeRetainedPair=nil;
        clearMixPresentationHold();
        publishMixPresentation(0);
        sg_queueEditPending=NO;sg_queueEditRevision=nil;
        sg_queueEditDeadline=sg_queueEditPollAt=0;
        if(!sg_streaming)return;
        [sg_streaming stageTypedControlChangeCleanup:kind];
        [sg_sourceDurationProbe invalidate];[sg_refreshQueue invalidate];[sg_queueWitness invalidate];
        [sg_streaming invalidateForTypedControlChange:kind controlRevision:@(revision)];
        SGAutoDJSilenceReset();sg_quietPosition=-1;sg_quietAdvancedAt=0;
        if ([kind isEqual:@"setQueue"]) dispatch_async(dispatch_get_main_queue(), ^{ SGAutoDJStreamingRefresh(); });
    };
    if(NSThread.isMainThread)cancel();else dispatch_async(dispatch_get_main_queue(),cancel);
}

NSString *SGAutoDJPlayerHeldOutgoingURI(void) {
    if (NSThread.isMainThread && sg_presentedPair &&
        (sg_promotedAt || NSProcessInfo.processInfo.systemUptime-sg_lastMixReadyAt<=2) &&
        mixPresentationIncoming(SGPlayerState()) && !sg_incomingRevealed) return sg_presentedPair[@"uri"];
    return nil;
}

void SGAutoDJPlayerOutgoingClockEnded(NSString *occurrence) {
    if (!NSThread.isMainThread || !sg_presentedPair || sg_visibleClockEnded ||
        sg_incomingRevealed || sg_queueEditPending || !occurrence.length ||
        !mixPresentationIncoming(SGPlayerState())) return;
    NSString *outgoing=[NSString stringWithFormat:@"%@|%@|%@",sg_presentedPair[@"uri"],
        sg_presentedPair[@"uid"],sg_presentedPair[@"playbackID"]];
    // Let the next normal tick update the cover, title and clock together.
    // Never deliver a recursive UI notification during layout.
    if ([occurrence isEqualToString:outgoing]) sg_visibleClockEnded=YES;
}

void SGAutoDJPlayerMixingPresentationObserved(void) {
    if (!NSThread.isMainThread || !sg_presentedPair || (!sg_mixBeganAt&&!sg_nativeMixBeganAt) ||
        SGAutoDJPlayerMixPresentationState()!=2 ||
        !(mixPresentationOutgoingOccurrenceMatches(SGPlayerState()) ||
          SGAutoDJPlayerHeldOutgoingURI().length)) return;
    if (!sg_outgoingMixBadgeObserved) {
        sg_outgoingMixBadgeObserved=YES;
        SGAutoDJReportStage(@"mixingBadge",@"drawn");
        sg_outgoingMixBadgeObservedAt=NSProcessInfo.processInfo.systemUptime;
    }
}

SPTPlayerTrack *SGAutoDJPlayerPreparedIncomingTrack(void) {
    NSInteger presentation=SGAutoDJPlayerMixPresentationState();
    if (!NSThread.isMainThread || !sg_presentedPair || sg_promotedPlaybackID ||
        (presentation!=1&&presentation!=2)) return nil;
    SPTPlayerState *state=SGPlayerState();
    if (mixPresentationIncoming(state) || !mixPresentationScopeMatches(state) ||
        !mixPresentationOutgoingOccurrenceMatches(state) || !mixPresentationFutureMatchesPair(state)) return nil;
    id next=presentationNextTrack(state);
    if (![next isKindOfClass:objc_getClass("SPTPlayerTrack")]) return nil;
    SPTPlayerTrack *track=next;
    return [SGURIString(track.URI)isEqual:sg_presentedPair[@"nextURI"]] &&
        [text(track.UID)isEqual:sg_presentedPair[@"nextUID"]] ? track : nil;
}

NSString *SGAutoDJPlayerLateCueOutgoingURI(void) {
    if (!NSThread.isMainThread || !sg_presentedPair || !sg_witnessPrimed ||
        sg_promotedPlaybackID || sg_queueEditPending) return nil;
    SPTPlayerState *state=SGPlayerState();
    if (!mixPresentationPairWindowContainsOutgoing(state)) return nil;
    double cue=mixPresentationCueSeconds(state);
    double position=SGSingSourcePosition(state);
    if (!isfinite(cue) || !isfinite(position) || position<cue-12. || position>cue+12.) return nil;
    return sg_presentedPair[@"uri"];
}

double SGAutoDJPlayerIncomingSourceDuration(void) {
    if (!NSThread.isMainThread || !sg_presentedPair || sg_queueEditPending) return 0.;
    SPTPlayerState *state=SGPlayerState();
    if (!mixPresentationIncoming(state)) return 0.;
    double seconds=[sg_presentedPair[@"incomingSourceSeconds"] doubleValue];
    return isfinite(seconds) && seconds>0 && seconds<=43200. ? seconds : 0.;
}

double SGAutoDJPlayerOutgoingPresentationDuration(void) {
    if (!NSThread.isMainThread) return 0;
    SPTPlayerState *state = SGPlayerState();
    if (!SGAutoDJPlayerHeldOutgoingURI().length &&
        (!mixPresentationScopeMatches(state) || ![text(state.playbackId) isEqual:sg_presentedPair[@"playbackID"]] ||
         ![SGURIString(state.track.URI) isEqual:sg_presentedPair[@"uri"]] ||
         ![text(state.track.UID) isEqual:sg_presentedPair[@"uid"]])) return 0;
    // The displayed clock follows source position. Native presentation duration
    // may already end at the queue promotion while this song is still audible.
    double sourceDuration = [sg_presentedPair[@"outgoingSourceSeconds"] doubleValue];
    return isfinite(sourceDuration) && sourceDuration > 0 ? sourceDuration :
        [sg_presentedPair[@"presentationDurationSeconds"] doubleValue];
}

void SGAutoDJMenuReady(BOOL ready) {
    if (!NSThread.isMainThread || sg_supported) return;
    int state = ready ? 1 : 0;
    if (atomic_exchange(&sg_playerMixPresentationState, state) != state)
        [NSNotificationCenter.defaultCenter postNotificationName:SGAutoDJPlayerMixPresentationDidChangeNotification object:nil];
}

NSInteger SGAutoDJPlayerMixPresentationState(void) {
    return (NSInteger)atomic_load_explicit(&sg_playerMixPresentationState, memory_order_acquire);
}

// Keep the badge independent of the title/cover switch. The regular
// overlap signal still owns longer mixes. Bridge missing level samples
// only inside this occurrence's own incoming fade, never the next pair.
static BOOL incomingBadgeVisible(void) {
    static __weak NSDictionary *loadingPair;
    static double loadingUntil;
    NSDictionary *pair=sg_badgeHandoffPair;
    if (!pair) { loadingUntil=0.; return NO; }
    SPTPlayerState *live=SGPlayerState();
    double now=NSProcessInfo.processInfo.systemUptime;
    double elapsed=now-sg_badgeHandoffAt;
    BOOL same=elapsed>=0 && elapsed<65. && !sg_queueEditPending &&
        SGFlag(SGKeyAutoMix,NO) && SGAutoMixCurrentStyle()==SGAutoMixBeatMatched &&
        !SGHidden(SGKeyLossless) && !SGSingBlocksAutoDJ() &&
        SGAutoDJControlEpochRead()==[pair[@"controlRevision"] unsignedLongLongValue] &&
        [text(live.playbackId) isEqual:sg_badgeHandoffPlaybackID] &&
        [text(live.sessionID) isEqual:pair[@"sessionID"]] && [text(live.contextURI) isEqual:pair[@"contextURI"]] &&
        [SGURIString(live.track.URI) isEqual:pair[@"nextURI"]] && [text(live.track.UID) isEqual:pair[@"nextUID"]];
    if (loadingUntil && (!live.isLoading || !same || live.isPaused || loadingPair!=pair)) {
        loadingPair=nil;
        loadingUntil=0.;
    }
    if (same && live.isPlaying && !live.isPaused) {
        // Keep Mixing through the entire dissolve and briefly on B even
        // when solo detection and the artwork change land in one frame.
        if (elapsed<1. && !live.isLoading) return YES;
        if (sg_presentedPair==pair && sg_incomingRevealed) {
            double start=[pair[@"startBms"] doubleValue]/1000.;
            double span=[pair[@"incomingEndSeconds"] doubleValue]-start;
            if (!live.isLoading && (!isfinite(span) || span<=0 || span>60.))
                span=[pair[@"durationMs"] doubleValue]/1000.;
            double progress=SGSingSourcePosition(live)-start;
            if (span>0 && span<=60. && progress>=0 && progress<span && elapsed<span+2.) {
                if (!live.isLoading) return YES;
                // One short gap while B rebuilds the timeline. Only measured
                // fade bounds qualify, and refreshes cannot move the deadline.
                if ([pair[@"incomingEndMeasured"] boolValue] && [pair[@"startBms"] isKindOfClass:NSNumber.class] &&
                    isfinite(start) && start>=0.) {
                    if (!loadingUntil) { loadingPair=pair; loadingUntil=now+.45; }
                    if (now<loadingUntil) return YES;
                }
            }
        }
    }
    sg_badgeHandoffPair=nil;
    sg_badgeHandoffPlaybackID=nil;
    return NO;
}

static NSInteger livePlayerBadgeState(void) {
    NSInteger state = SGAutoDJPlayerMixPresentationState();
    if (NSThread.isMainThread && incomingBadgeVisible()) return 2;
    // Holding a cover while the incoming decoder loads is not a mix.
    // The active presentation or a verified moving fade drives the glow.
    if (NSThread.isMainThread && state!=2 && SGAutoDJPlayerHeldOutgoingURI().length)
        return 0;
    if (state || !NSThread.isMainThread || !sg_supported || sg_queueEditPending ||
        sg_incomingRevealed || sg_mixBeganAt || sg_promotedPlaybackID ||
        !SGFlag(SGKeyAutoMix,NO) || SGAutoMixCurrentStyle()!=SGAutoMixBeatMatched) return state;
    if (SGHidden(SGKeyLossless)) return 0;
    return [sg_streaming hasAcknowledgedMixBadge] ? 1 : 0;
}

// Display only. A paused player may drop its audio unit and temporarily
// omit the future rows. Never use this snapshot to start a transition.
NSInteger SGAutoDJPlayerBadgeState(void) {
    static NSDictionary *lastReady;
    NSInteger badge=livePlayerBadgeState();
    if (!NSThread.isMainThread) return badge;
    SPTPlayerState *live=SGPlayerState();
    if (!SGFlag(SGKeyAutoMix,NO) ||
        SGAutoMixCurrentStyle()!=SGAutoMixBeatMatched || SGHidden(SGKeyLossless) || SGSingBlocksAutoDJ() ||
        (SGVitrineDJPlays() && !SGVitrineDJCanMix(live))) {
        lastReady=nil;
        return 0;
    }
    if (!live) {
        lastReady=nil;
        return badge==1 && !sg_queueEditPending && [sg_streaming hasAcknowledgedMixBadge] ? 1 : 0;
    }
    SPTPlayerTrack *next=presentationNextTrack(live);
    if (![next isKindOfClass:objc_getClass("SPTPlayerTrack")]) next=nil;
    uint64_t revision=SGAutoDJControlEpochRead();
    BOOL (^matches)(NSDictionary *)=^BOOL(NSDictionary *saved) {
        return saved && [saved[@"controlRevision"] unsignedLongLongValue]==revision &&
            [text(live.sessionID) isEqual:saved[@"sessionID"]] &&
            [text(live.playbackId) isEqual:saved[@"playbackID"]] &&
            [(SGURIString(live.contextURI) ?: @"") isEqual:saved[@"contextURI"]] &&
            [text(live.track.UID) isEqual:saved[@"uid"]] &&
            [SGURIString(live.track.URI) isEqual:saved[@"uri"]] &&
            (!next || ([text(next.UID) isEqual:saved[@"nextUID"]] &&
                       [SGURIString(next.URI) isEqual:saved[@"nextURI"]]));
    };
    if (sg_queueEditPending) {
        lastReady=nil;
        return badge==1 && next && matches(sg_presentedPair) ? 1 : 0;
    }
    if (badge==2) {
        lastReady=nil;
        if (live.isPaused) return 0;
        return sg_badgeHandoffPair || matches(sg_presentedPair) || mixPresentationIncoming(live) ? 2 : 0;
    }
    if (lastReady && !matches(lastReady)) lastReady=nil;
    if (badge==1 && sg_presentedPair && ![sg_presentedPair[@"observationOnly"] boolValue] &&
        !matches(sg_presentedPair)) badge=0;
    // A first acknowledgement can arrive after the pause but before iOS
    // detaches the output. Save it while both exact rows are still present.
    if (badge==1 && !lastReady && next && text(live.track.UID).length && text(next.UID).length &&
        text(live.playbackId).length && text(live.sessionID).length) {
        lastReady=@{@"sessionID":text(live.sessionID),@"playbackID":text(live.playbackId),
            @"contextURI":SGURIString(live.contextURI) ?: @"", @"uid":text(live.track.UID),
            @"uri":SGURIString(live.track.URI) ?: @"", @"nextUID":text(next.UID),
            @"nextURI":SGURIString(next.URI) ?: @"",@"controlRevision":@(revision)};
    }
    if (live.isPaused) return (lastReady || badge==1) ? 1 : 0;
    if (!badge && lastReady && live.isPlaying && next && sg_pauseResumeRetainedPair &&
        NSProcessInfo.processInfo.systemUptime<sg_pauseResumeRevalidationDeadline &&
        mixPairsSharePlaybackIdentity(lastReady,sg_pauseResumeRetainedPair) &&
        [sg_pauseResumeRetainedPair[@"pauseRouteOutputs"] isEqual:mixOutputRouteIdentity()]) return 1;
    if (badge!=1) lastReady=nil;
    return badge;
}

static void beginQueueEdit(void) {
    if (NSThread.isMainThread) [sg_streaming preserveUserQueueOrder];
    SGDJAccentStop();
    SGAutoDJTempoOutputStop();
    if (NSThread.isMainThread) {
        if (sg_queueEditPending) return;
    }
    if(NSThread.isMainThread&&sg_supported&&
       [sg_streaming beginQueueChange]){
        [sg_streaming stageTypedControlChangeCleanup:@"setQueue"];
        sg_queueEditRevision=[[sg_refreshQueue witness][@"queueRevision"]copy];
        sg_queueEditPending=YES;
        sg_queueEditDeadline=NSProcessInfo.processInfo.systemUptime+2;
        sg_queueEditPollAt=0;
        [sg_sourceDurationProbe invalidate];
        [sg_queueWitness invalidate];
        [sg_refreshQueue invalidate];
        // A tick is required even if Spotify emits no state notification for a
        // no-op/rejected command. Timeout retains the old cleanup obligations.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC),dispatch_get_main_queue(),^{
            if(sg_queueEditPending)SGAutoDJStreamingRefresh();
        });
    }else SGAutoDJStreamingCancelForTypedControl(@"setQueue");
}

NSDictionary *SGAutoDJStreamingStatus(void) {
    __block NSDictionary *result;
    dispatch_block_t read = ^{
        NSMutableDictionary *status = [[sg_streaming status] mutableCopy] ?: [NSMutableDictionary new];
        status[@"entryObservation"]=@{@"lastPlayBoundary":sg_entryLastPlayBoundary?:@{},
            @"currentSource":sg_entryObservedSource?:@{},@"nextObservation":sg_entryObservedNext?:@{},
            @"transientIdentityObservations":[sg_entryTransientIdentityHistory copy]?:@[],
            @"timingWitnessPending":sg_entryPromotionAwaitingFreshQueue?:@{},
            @"recentPromotions":[sg_entryPromotionHistory copy]?:@[],@"audioVerified":@NO};
        status[@"initialModeOwnership"]=@{@"state":sg_initialModeState ?: @"idle",
            @"owned":@(sg_initialModeOwner!=nil),@"cleanupSubmitted":@(sg_initialModeCleanupSubmitted),
            @"restorationEchoVerified":@([sg_initialModeState isEqual:@"restored"] ||
                [sg_initialModeState isEqual:@"restored-provider-flag-relinquished"])};
#if SG_DRIVER
        status[@"mixerInputInventory"] = SGPlayerMixerInputInventory();
        status[@"parentCleanupProbe"] = sg_parentCleanupProbeResult ?: @{};
#endif
        status[@"nativeContext"] = SGAutoDJNativeContextStatus();
        status[@"queueWitness"] = [sg_queueWitness status] ?: @{};
        status[@"supported"] = @(sg_supported); status[@"spotifyVersion"] = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"";
        status[@"silenceTrimCount"] = @(sg_quietTrims); status[@"silence"] = SGAutoDJSilenceSnapshot();
        status[@"silenceEarlyCutEnabled"] = @NO;
        status[@"silenceEarlyCutReason"] = @"Remaining-tail silence is not verified; past quiet cannot authorize an early cut";
        status[@"selectionPolicy"] = @"quality-first";
#if SG_DRIVER
        os_unfair_lock_lock(&sg_naturalContextCaptureLock);
        NSMutableDictionary *contextCaptureStatus = [sg_naturalContextCaptureStatus mutableCopy] ?: [NSMutableDictionary new];
        contextCaptureStatus[@"capturedForEvidence"] = @(sg_naturalContextCaptureStatus != nil);
        contextCaptureStatus[@"bindingScope"] = @"capture-time-only";
        contextCaptureStatus[@"armed"] = @([NSUserDefaults.standardUserDefaults boolForKey:@"spotifyglass.autodj.captureCurrentUpdateContext"]);
        contextCaptureStatus[@"lastOutcome"] = sg_naturalContextCaptureLastOutcome ?: @"idle";
        contextCaptureStatus[@"counters"] = [sg_naturalContextCaptureCounters copy] ?: @{};
        contextCaptureStatus[@"lastDirectUpdateWithContext"] = sg_directUpdateWithContextLast ?: @{};
        double directAt = [sg_directUpdateWithContextLast[@"observedAtUptime"] doubleValue];
        contextCaptureStatus[@"directSeenWithoutSerializedRequestAfterIt"] = @(directAt > 0 && directAt > sg_lastSerializedUpdateContextAt);
        contextCaptureStatus[@"serializedUpdateContextSeenAtUptime"] = @(sg_lastSerializedUpdateContextAt);
        os_unfair_lock_unlock(&sg_naturalContextCaptureLock);
        status[@"naturalUpdateContextCapture"] = contextCaptureStatus;
        NSDictionary *s = snapshot();
        status[@"sourceDurationProbe"]=[sg_sourceDurationProbe status] ?: @{};
        // Read-only diagnostic for the bounded full-map GetQueue proof used by
        // the first-current path. Do not trigger another native read here.
        NSMutableDictionary *orderedStatus=[[sg_refreshQueue status] mutableCopy] ?: [NSMutableDictionary new];
        NSDictionary *ordered=[sg_refreshQueue witness];
        NSArray *orderedRows=[ordered[@"nextTracks"] isKindOfClass:NSArray.class]?ordered[@"nextTracks"]:@[];
        NSDictionary *orderedFirst=orderedRows.count&&[orderedRows[0] isKindOfClass:NSDictionary.class]?orderedRows[0]:nil;
        NSMutableDictionary *firstEvidence=[NSMutableDictionary new];
        if(orderedFirst){
            NSDictionary *map=[orderedFirst[@"metadata"] isKindOfClass:NSDictionary.class]?orderedFirst[@"metadata"]:@{};
            firstEvidence[@"uri"]=orderedFirst[@"uri"]?:@"";
            firstEvidence[@"uid"]=orderedFirst[@"uid"]?:@"";
            firstEvidence[@"initialSegment"]=orderedFirst[@"initialSegment"]?:@NO;
            firstEvidence[@"complete"]=orderedFirst[@"complete"]?:@NO;
            firstEvidence[@"canonicalMode"]=orderedFirst[@"canonicalMode"]?:@"unknown";
            firstEvidence[@"modeValue"]=map[@"automix.mode"]?:NSNull.null;
            firstEvidence[@"transactionNoncePresent"]=@(map[@"vitrine.autodj.transaction"]!=nil);
            firstEvidence[@"metadataFieldCount"]=@(map.count);
        }
        orderedStatus[@"firstIncoming"]=firstEvidence;
        // Bounded evidence for the CURRENT row from the same accepted native
        // GetQueue response. Diagnostic only: it does not turn a Spotify ACK or
        // player-state projection into an authoritative recipe observation.
        NSDictionary *currentMap=[ordered[@"currentMetadata"] isKindOfClass:NSDictionary.class]?ordered[@"currentMetadata"]:@{};
        NSMutableDictionary *currentEvidence=[NSMutableDictionary new];
        if(ordered){
            currentEvidence[@"uri"]=ordered[@"currentURI"]?:@"";
            currentEvidence[@"uid"]=ordered[@"currentUID"]?:@"";
            currentEvidence[@"complete"]=ordered[@"currentComplete"]?:@NO;
            currentEvidence[@"canonicalMode"]=ordered[@"currentCanonicalMode"]?:@"unknown";
            currentEvidence[@"modeValue"]=currentMap[@"automix.mode"]?:NSNull.null;
            currentEvidence[@"modeOnTracksValue"]=currentMap[@"automix.mode_on_tracks"]?:NSNull.null;
            currentEvidence[@"transactionNoncePresent"]=@(currentMap[@"vitrine.autodj.transaction"]!=nil);
            currentEvidence[@"metadataFieldCount"]=@(currentMap.count);
            currentEvidence[@"recipePresent"]=@(currentMap[@"automix.auto_transition_recipe"]!=nil);
            currentEvidence[@"recipeMatchesPlayerProjection"]=@([currentMap[@"automix.auto_transition_recipe"] isEqual:s[@"metadata"][@"automix.auto_transition_recipe"]]);
            currentEvidence[@"matchesOwnedRecipe"]=[sg_streaming status][@"orderedCurrentRecipeMatch"]?:@NO;
            currentEvidence[@"acceptedAt"]=ordered[@"receivedAt"]?:NSNull.null;
        }
        orderedStatus[@"current"]=currentEvidence;
        orderedStatus[@"witnessAgeSeconds"]=ordered[@"receivedAt"]?@(NSProcessInfo.processInfo.systemUptime-[ordered[@"receivedAt"]doubleValue]):@(-1);
        orderedStatus[@"boundIdentity"]=ordered[@"boundIdentity"]?:@[];
        status[@"orderedQueueWitnessStatus"]=orderedStatus;
        if(sg_firstPairCallerStatus)status[@"firstPairCaller"]=sg_firstPairCallerStatus;
        NSMutableDictionary *context = [NSMutableDictionary new];
        for (id key in s[@"contextMetadata"]) {
            if (![key isKindOfClass:NSString.class] || ![key hasPrefix:@"automix."]) continue;
            id value = s[@"contextMetadata"][key];
            context[key] = [value isKindOfClass:NSString.class] || [value isKindOfClass:NSNumber.class] ? value : NSStringFromClass([value class]);
        }
        NSMutableDictionary *playback = [NSMutableDictionary new];
        for (NSString *key in @[@"enabled", @"localOutput", @"playing", @"paused", @"loading", @"speed",
            @"uri", @"nextURI", @"uid", @"nextUID", @"sessionID", @"playbackID", @"contextURI", @"position", @"duration", @"controlRevision"])
            if(s[key])playback[key] = s[key];
#if SG_DRIVER
        playback[@"repeatMode"] = s[@"repeatMode"] ?: @"unknown";
#endif
        status[@"playback"] = playback;
        status[@"diagnosticPublishRecipeBeforeIncoming"]=s[@"diagnosticPublishRecipeBeforeIncoming"] ?: @NO;
        status[@"diagnosticVerifiedFallbackStart"]=s[@"diagnosticVerifiedFallbackStart"] ?: NSNull.null;
        status[@"diagnosticInheritedQueueMode"]=s[@"diagnosticInheritedQueueMode"] ?: @NO;
        status[@"diagnosticInheritedQueueReplay"]=s[@"diagnosticInheritedQueueReplay"] ?: @NO;
        status[@"diagnosticInheritedQueueContextOwned"]=s[@"diagnosticInheritedQueueContextOwned"] ?: @NO;
        status[@"trackRecordCount"]=@([s[@"trackRecords"] count]);
        status[@"futureProjectionCount"]=@(SGPlayerState().future.count);
        for(NSDictionary *record in s[@"trackRecords"]){
            if(![record isKindOfClass:NSDictionary.class])continue;
            if([record[@"uri"] isEqual:s[@"uri"]] && [record[@"uid"] isEqual:s[@"uid"]])status[@"currentCanonicalMode"]=record[@"canonicalMode"] ?: @"unknown";
            if([record[@"uri"] isEqual:s[@"nextURI"]] && [record[@"uid"] isEqual:s[@"nextUID"]])status[@"nextCanonicalMode"]=record[@"canonicalMode"] ?: @"unknown";
        }
        status[@"contextAutomixMetadata"] = context;
        status[@"diagnosticUnflaggedContextProbe"] = @(sg_unflaggedContextProbe);
        status[@"lastPrepareRequest"] = sg_lastPrepareProbe ?: @{};
        status[@"playTransportTrace"] = [sg_playTransportTrace copy] ?: @[];
        status[@"initialAutoDiagnostic"] = @{@"enabled":@(initialAutoDiagnosticEnabled()),
            @"calls":@(atomic_load(&sg_initialAutoCalls)),@"applied":@(atomic_load(&sg_initialAutoApplied)),
            @"lastBinding":initialAutoBinding()};
        status[@"contextMetadataKeys"] = [[s[@"contextMetadata"] allKeys] sortedArrayUsingSelector:@selector(compare:)];
        status[@"transportClass"] = sg_transport ? NSStringFromClass([sg_transport class]) : @"";
        status[@"nativeContextPolicy"] = s[@"nativeContextPolicy"] ?: @{};
        status[@"hookImages"] = @{
            @"play":methodImage(@"SPTEsperantoPlayer", @"playContext:options:loggingParams:origin:"),
            @"execute":methodImage(@"SPTEsperantoPlayer", @"executePlayCommand:options:loggingParams:origin:"),
            @"prepare":methodImage(@"SPTEsperantoPlayer", @"preparePlaybackOfContext:options:viewURI:playOrigin:"),
            @"cosmos":methodImage(@"SPTEsperantoCosmosTransport", @"callSingle:method:payload:onResponse:"),
            @"bridge":methodImage(@"SPTEsperantoTransportBridgeImpl", @"callSingle:method:payload:onResponse:")};
        status[@"contextPreparation"] = @{@"calls":@(atomic_load(&sg_contextCalls)),
            @"prepared":@(atomic_load(&sg_contextPrepared)), @"wrongClass":@(atomic_load(&sg_contextWrongClass)),
            @"notWanted":@(atomic_load(&sg_contextNotWanted)), @"protectedMode":@(atomic_load(&sg_contextProtected)),
            @"alreadyPrepared":@(atomic_load(&sg_contextAlreadyPrepared)), @"executeCalls":@(atomic_load(&sg_executeCalls)),
            @"transportCalls":@(atomic_load(&sg_transportCalls))};
#endif
        result = status;
    };
    if (NSThread.isMainThread) read(); else dispatch_sync(dispatch_get_main_queue(), read);
    return result;
}

#if SG_DRIVER
@interface NSObject (SGAutoDJProbeMessage)
+ (id)parseFromData:(NSData *)data error:(NSError **)error;
- (NSData *)data;
- (id)playContext:(id)context options:(id)options;
@end

typedef NS_ENUM(NSUInteger, SGAutoDJProbeRange) {
    SGAutoDJProbeRangeNone, SGAutoDJProbeRangeIncomingEntry, SGAutoDJProbeRangeOutgoingStop
};

// setUID: is verified at native1054B52F4. Check the live ABI before changing only a copy;
// a fresh diagnostic occurrence ID is not evidence that Spotify recreated its audio source.
static BOOL probeUIDSetterABI(id track) {
    Method method = class_getInstanceMethod(object_getClass(track), @selector(setUID:));
    if (!method || method_getNumberOfArguments(method) != 3) return NO;
    char type[64];
    method_getReturnType(method, type, sizeof type);
    if (strcmp(type, @encode(void))) return NO;
    method_getArgumentType(method, 2, type, sizeof type);
    return !strcmp(type, @encode(id));
}

// Native ContextTrack duration metadata is decimal milliseconds. Treat missing, malformed or
// implausible values as unknown; NSString's permissive numeric conversion cannot prove a guard.
static int64_t probeDurationMilliseconds(id value) {
    if (![value isKindOfClass:NSString.class] || ![value length] || [value length] > 8) return 0;
    int64_t milliseconds = 0;
    for (NSUInteger i = 0; i < [value length]; ++i) {
        unichar c = [value characterAtIndex:i];
        if (c < '0' || c > '9') return 0;
        milliseconds = milliseconds * 10 + c - '0';
    }
    return milliseconds > 0 && milliseconds <= 86400000 ? milliseconds : 0;
}

// pause: is verified at native1011CBBA0 and returns an Objective-C command object.
// Pausing immediately after playContext only requests ordering; the caller must read back
// the paused leading occurrence before resuming this diagnostic context.
static BOOL probePauseABI(id player) {
    Method method = class_getInstanceMethod(object_getClass(player), @selector(pause:));
    if (!method || method_getNumberOfArguments(method) != 3) return NO;
    char type[64];
    method_getReturnType(method, type, sizeof type);
    if (strcmp(type, @encode(id))) return NO;
    method_getArgumentType(method, 2, type, sizeof type);
    return !strcmp(type, @encode(id));
}

// The lead experiment uses only the three scoped copies. Refuse existing native fade or
// range instructions anywhere in the trio, rather than overriding a server-authored plan.
static NSDictionary *probeLeadFields(NSArray *tracks, NSString **error) {
    if (tracks.count != 3) {
        if (error) *error = @"lead=1 requires current, next and one following native track";
        return nil;
    }
    NSMutableArray *uris = [NSMutableArray new];
    for (id candidate in tracks) {
        if (![candidate isKindOfClass:objc_getClass("SPTPlayerTrack")]) {
            if (error) *error = @"Lead probe requires three native track copies";
            return nil;
        }
        SPTPlayerTrack *track = candidate;
        NSString *uri = SGURIString(track.URI);
        if (!uri.length || ![track.UID isKindOfClass:NSString.class] || ![track.UID length] ||
            ![track.metadata isKindOfClass:NSDictionary.class]) {
            if (error) *error = @"Lead probe requires URI, occurrence ID and metadata on all three tracks";
            return nil;
        }
        for (id key in track.metadata) {
            if (![key isKindOfClass:NSString.class] || ![track.metadata[key] isKindOfClass:NSString.class] ||
                [key hasPrefix:@"audio.fade_"] || [key isEqual:@"audio.only_allow_fade_on_advance"] ||
                [key isEqual:@"media.start_position"] || [key isEqual:@"media.stop_position"]) {
                if (error) *error = @"Lead probe refuses malformed metadata or existing native fade/range instructions";
                return nil;
            }
        }
        [uris addObject:uri];
    }
    // A becomes incoming after the reorder, so its existing mode must also be empty.
    id firstMode = ((SPTPlayerTrack *)tracks[0]).metadata[@"automix.mode"];
    if (firstMode && (![firstMode isKindOfClass:NSString.class] || [firstMode length])) {
        if (error) *error = @"Lead probe refuses an explicit incoming native automix.mode";
        return nil;
    }
    SPTPlayerTrack *lead = tracks[2];
    int64_t duration = probeDurationMilliseconds(lead.metadata[@"duration"]);
    if ([uris[2] isEqual:uris[0]] || [uris[2] isEqual:uris[1]] || duration <= 8000) {
        if (error) *error = @"Lead track must differ from both fade tracks and have native duration greater than 8000ms";
        return nil;
    }
    return @{@"leadURI":uris[2], @"leadUID":lead.UID, @"leadDurationMs":@(duration), @"leadStopMs":@3000};
}

// Start only the explicit current + next (+ one following) temporary test context. Native track
// copies retain all metadata; no library/playlist edit or persistent queue rewrite is performed.
NSDictionary *SGAutoDJNativeContextProbeCommand(NSDictionary *params, NSString **error) {
    if (NSThread.isMainThread) { if (error) *error = @"context probe must run off main"; return nil; }
    NSString *recipe = params[@"recipe"];
    if (![@[@"on", @"off", @"plain", @"fade"] containsObject:recipe]) { if (error) *error = @"recipe=on|off|plain|fade required; restarts current track in a temporary context"; return nil; }
    NSString *pairAutoToken = params[@"pairAuto"] ?: @"0";
    if (![@[@"0", @"1"] containsObject:pairAutoToken] ||
        (params[@"pairAuto"] && ![recipe isEqual:@"on"])) {
        if (error) *error = @"pairAuto=0|1 is supported only by recipe=on";
        return nil;
    }
    BOOL pairAuto = [pairAutoToken isEqual:@"1"];
    NSString *rangeToken = params[@"range"] ?: @"none";
    if (![@[@"none", @"incoming-entry", @"outgoing-stop"] containsObject:rangeToken]) {
        if (error) *error = @"range=none|incoming-entry|outgoing-stop required";
        return nil;
    }
    SGAutoDJProbeRange range = [rangeToken isEqual:@"incoming-entry"] ? SGAutoDJProbeRangeIncomingEntry :
        [rangeToken isEqual:@"outgoing-stop"] ? SGAutoDJProbeRangeOutgoingStop : SGAutoDJProbeRangeNone;
    if (range != SGAutoDJProbeRangeNone && ![recipe isEqual:@"plain"]) {
        if (error) *error = @"Range probes require recipe=plain; range and fades cannot be combined";
        return nil;
    }
    NSString *leadToken = params[@"lead"] ?: @"0";
    if (![@[@"0", @"1"] containsObject:leadToken] ||
        ([leadToken isEqual:@"1"] && (![recipe isEqual:@"fade"] || range != SGAutoDJProbeRangeNone))) {
        if (error) *error = @"lead=0|1; lead=1 requires recipe=fade with range=none";
        return nil;
    }
    BOOL lead = [leadToken isEqual:@"1"];
    BOOL direct = [recipe isEqual:@"plain"] || [recipe isEqual:@"fade"];
    NSString *gaplessToken = params[@"gapless"] ?: @"none";
    NSString *freshUIDToken = params[@"freshUID"] ?: @"0";
    if (![@[@"none", @"both", @"outgoing"] containsObject:gaplessToken] ||
        (![gaplessToken isEqual:@"none"] && ![recipe isEqual:@"fade"])) {
        if (error) *error = @"gapless=none|both|outgoing; non-none requires recipe=fade";
        return nil;
    }
    if (![@[@"0", @"1"] containsObject:freshUIDToken] ||
        (params[@"freshUID"] && (!direct || range != SGAutoDJProbeRangeNone))) {
        if (error) *error = @"freshUID=0|1 is supported only by plain/fade with range=none";
        return nil;
    }
    BOOL freshUID = [freshUIDToken isEqual:@"1"];
    if (freshUID && ![gaplessToken isEqual:@"none"]) {
        if (error) *error = @"freshUID=1 cannot combine with a non-none gapless route probe";
        return nil;
    }
    NSString *earlyToken = params[@"early"] ?: @"0";
    NSString *advanceOnlyToken = params[@"advanceOnly"] ?: @"1";
    if (![@[@"0", @"1"] containsObject:earlyToken] || ([earlyToken isEqual:@"1"] && !direct)) {
        if (error) *error = @"early=0|1 is supported only by plain/fade probes";
        return nil;
    }
    if (![@[@"0", @"1"] containsObject:advanceOnlyToken] || (params[@"advanceOnly"] && !direct)) {
        if (error) *error = @"advanceOnly=0|1 is supported only by plain/fade probes";
        return nil;
    }
    if (range != SGAutoDJProbeRangeNone && [earlyToken isEqual:@"1"]) {
        if (error) *error = @"Range probes cannot combine an early fade cue";
        return nil;
    }
    __block NSDictionary *s;
    __block NSMutableArray *tracks;
    if (!SGRunOnMain(5, ^{
        s = snapshot(); SPTPlayerState *state = SGPlayerState();
        if (state.track && state.future.count) {
            tracks = [NSMutableArray arrayWithObject:[state.track copy]];
            for (id next in state.future) {
                if (![next isKindOfClass:objc_getClass("SPTPlayerTrack")] || tracks.count == 3) break;
                [tracks addObject:[next copy]];
            }
        }
    }) || tracks.count < 2 || ![s[@"localOutput"] boolValue]) {
        if (error) *error = @"Need local current and next tracks"; return nil;
    }
    // Direct fade metadata belongs to the native audio API. Enabling the per-track
    // AutoMix generator causes native103AEFD7C/103AF014C to clear outgoing fade timing.
    // Do not override an explicit server-selected incoming AutoMix mode to bypass that policy.
    id incomingMode = ((SPTPlayerTrack *)tracks[1]).metadata[@"automix.mode"];
    if (direct && incomingMode && (![incomingMode isKindOfClass:NSString.class] || [incomingMode length])) {
        if (error) *error = @"Direct probes refuse a next track with an explicit native automix.mode";
        return nil;
    }
    if (pairAuto && incomingMode && (![incomingMode isKindOfClass:NSString.class] ||
        ([incomingMode length] && ![incomingMode isEqual:@"auto"]))) {
        if (error) *error = @"Pair-auto probe refuses an incompatible incoming native automix.mode";
        return nil;
    }
    NSDictionary *leadFields = lead ? probeLeadFields(tracks, error) : nil;
    if (lead && !leadFields) return nil;
    int64_t incomingDurationMs = 0;
    if (range != SGAutoDJProbeRangeNone) {
        SPTPlayerTrack *affected = tracks[range == SGAutoDJProbeRangeIncomingEntry ? 1 : 0];
        if (affected.metadata[@"media.start_position"] || affected.metadata[@"media.stop_position"]) {
            if (error) *error = @"Range probe refuses existing media.start_position or media.stop_position";
            return nil;
        }
        for (SPTPlayerTrack *track in @[tracks[0], tracks[1]]) {
            for (NSString *key in track.metadata) if ([key hasPrefix:@"audio.fade_"]) {
                if (error) *error = @"Range probes require a pair without existing native fade metadata";
                return nil;
            }
        }
        if (range == SGAutoDJProbeRangeIncomingEntry) {
            incomingDurationMs = probeDurationMilliseconds(((SPTPlayerTrack *)tracks[1]).metadata[@"duration"]);
            if (incomingDurationMs <= 8000) {
                if (error) *error = @"Incoming-entry probe needs native incoming duration greater than 8000ms";
                return nil;
            }
        } else {
            double duration = [s[@"duration"] doubleValue];
            if (!isfinite(duration) || duration <= 20 || duration > 86400) {
                if (error) *error = @"Outgoing-stop probe needs native outgoing duration greater than 20s and at most 24h";
                return nil;
            }
        }
    }
    NSString *diagnosticUID = @"";
    if (freshUID) {
        if (!probeUIDSetterABI(tracks.firstObject)) {
            if (error) *error = @"Native setUID: ABI differs; temporary context was not started";
            return nil;
        }
        diagnosticUID = [[[[NSUUID UUID] UUIDString] stringByReplacingOccurrencesOfString:@"-" withString:@""] lowercaseString];
        if (diagnosticUID.length != 32) {
            if (error) *error = @"Could not create diagnostic occurrence ID";
            return nil;
        }
        diagnosticUID = [diagnosticUID substringToIndex:20];
    }
    NSDictionary *plan;
    if (range != SGAutoDJProbeRangeNone) {
        plan = @{@"strategy":@"diagnostic-native-source-range", @"range":rangeToken,
                 @"incomingEntryMs":@(range == SGAutoDJProbeRangeIncomingEntry ? 3000 : 0),
                 @"outgoingStopMs":@(range == SGAutoDJProbeRangeOutgoingStop ? 15000 : 0),
                 @"incomingDurationMs":@(incomingDurationMs)};
    } else if (direct) {
        double duration = [s[@"duration"] doubleValue];
        if (!isfinite(duration) || duration < 15 || duration > 86400) {
            if (error) *error = @"Direct fade probe requires a verified outgoing duration of 15s..24h";
            return nil;
        }
        plan = @{@"startAms":[earlyToken isEqual:@"1"] ? @10000 : @(llround(duration * 1000) - 5000), @"startBms":@0,
                 @"durationMs":@5000, @"strategy":@"diagnostic-linear-fade-api"};
    } else {
    NSDictionary *analysis = SGAutoDJNativeAnalyzeCommand(@{}, error);
    if (!analysis) return nil;
    if (![analysis[@"path"] isKindOfClass:NSString.class]) {
        if (error) *error = @"Native analysis reply could not be saved; temporary context was not started";
        return nil;
    }
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:analysis[@"path"]];
    NSData *response = [NSData dataWithContentsOfFile:path];
    NSString *failure;
    NSData *pairBytes = [[@[s[@"uri"], s[@"nextURI"]] componentsJoinedByString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    uint64_t pairSeed = 0; SGAutoDJSeedUTF8(pairBytes.bytes, pairBytes.length, &pairSeed);
    plan = SGAutoDJStreamingPlan(response, s[@"uri"], s[@"nextURI"], [s[@"duration"] doubleValue],
        0, 0, [s[@"blendSeconds"] doubleValue], pairSeed, &failure);
    if (!plan) { if (error) *error = failure; return nil; }
    }
    BOOL overrides = [params[@"overrides"] isEqual:@"1"], ignoreSetting = [params[@"ignoreSetting"] isEqual:@"1"];
    if (overrides && !direct) {
        NSMutableData *bytes = [[[NSData alloc] initWithBase64EncodedString:plan[@"recipe"] options:0] mutableCopy];
        const uint8_t flags[] = {0x18, 1, 0x20, 1}; // Transition.is_overlap_override / is_preset_id_override
        [bytes appendBytes:flags length:sizeof(flags)];
        NSMutableDictionary *changed = [plan mutableCopy]; changed[@"recipe"] = [bytes base64EncodedStringWithOptions:0]; plan = changed;
    }
    __block BOOL invoked = NO, pauseRequested = NO;
    if (!SGRunOnMain(5, ^{
        NSDictionary *fresh = snapshot();
        for (NSString *key in @[@"uri", @"uid", @"nextURI", @"nextUID", @"sessionID", @"contextURI", @"controlRevision"])
            if (![fresh[key] isEqual:s[key]]) return;
        @try {
            id player = SGKaraokePlayer();
            if (![player respondsToSelector:@selector(playContext:options:)] || (lead && !probePauseABI(player))) return;
            if (direct) {
                id next = SGPlayerState().future.firstObject;
                if (![next isKindOfClass:objc_getClass("SPTPlayerTrack")]) return;
                id mode = ((SPTPlayerTrack *)next).metadata[@"automix.mode"];
                if (mode && (![mode isKindOfClass:NSString.class] || [mode length])) return;
            }
            if (pairAuto) {
                // The analysis reply can lag native edits. Preserve both original full maps and
                // identities; only the scoped copies receive the explicit diagnostic pair modes.
                SPTPlayerState *native = SGPlayerState();
                id next = native.future.firstObject;
                if (![next isKindOfClass:objc_getClass("SPTPlayerTrack")] || ![fresh[@"localOutput"] boolValue]) return;
                NSArray *original = @[native.track, next];
                for (NSUInteger i = 0; i < 2; ++i) {
                    SPTPlayerTrack *track = original[i], *copy = tracks[i];
                    if (![SGURIString(track.URI) isEqual:SGURIString(copy.URI)] ||
                        ![track.UID isEqual:copy.UID] || ![track.metadata isEqual:copy.metadata]) return;
                }
                id mode = ((SPTPlayerTrack *)next).metadata[@"automix.mode"];
                if (mode && (![mode isKindOfClass:NSString.class] || ([mode length] && ![mode isEqual:@"auto"]))) return;
            }
            if (lead) {
                // Check all original source fields again before changing any scoped copy.
                // The third future track is not covered by snapshot's current/next identity keys.
                SPTPlayerState *native = SGPlayerState();
                if (native.future.count < 2 || ![fresh[@"duration"] isEqual:s[@"duration"]] ||
                    ![fresh[@"localOutput"] boolValue] || !probeLeadFields(tracks, NULL)) return;
                NSArray *sources = @[native.track ?: NSNull.null, native.future[0], native.future[1]];
                for (NSUInteger i = 0; i < 3; ++i) {
                    id source = sources[i]; SPTPlayerTrack *copy = tracks[i];
                    if (![source isKindOfClass:objc_getClass("SPTPlayerTrack")]) return;
                    SPTPlayerTrack *track = source;
                    if (![SGURIString(track.URI) isEqual:SGURIString(copy.URI)] ||
                        ![track.UID isEqual:copy.UID] || ![track.metadata isEqual:copy.metadata]) return;
                }
            }
            SPTPlayerTrack *out = tracks.firstObject;
            if (range != SGAutoDJProbeRangeNone) {
                SPTPlayerTrack *affected = tracks[range == SGAutoDJProbeRangeIncomingEntry ? 1 : 0];
                // Recheck the scoped copy immediately before its only permitted range edit.
                if (affected.metadata[@"media.start_position"] || affected.metadata[@"media.stop_position"]) return;
                if (range == SGAutoDJProbeRangeIncomingEntry)
                    [affected setMetadataValue:@"3000" forKey:@"media.start_position"];
                else
                    [affected setMetadataValue:@"15000" forKey:@"media.stop_position"];
            }
            if ([recipe isEqual:@"on"]) {
                [out setMetadataValue:plan[@"recipe"] forKey:@"automix.auto_transition_recipe"];
                [out setMetadataValue:@"auto" forKey:@"automix.mode"];
                if (pairAuto) [(SPTPlayerTrack *)tracks[1] setMetadataValue:@"auto" forKey:@"automix.mode"];
            } else if ([recipe isEqual:@"fade"]) {
                SPTPlayerTrack *incoming = tracks[1];
                NSDictionary *outgoingFields = @{
                    @"audio.fade_out_start_time":[plan[@"startAms"] stringValue],
                    @"audio.fade_out_duration":@"5000", @"audio.fade_out_end_volume":@"0",
                    @"audio.only_allow_fade_on_advance":[advanceOnlyToken isEqual:@"1"] ? @"true" : @"false",
                    // Unlike only_allow_fade_on_advance, the native parser uses
                    // base-10 stoi for this boolean. Text "false" throws.
                    @"audio.fade_gapless":[gaplessToken isEqual:@"none"] ? @"0" : @"1",
                    @"audio.fade_out_curves":@"[{\"start_point\":0,\"end_point\":1,\"fade_curve\":[{\"x\":0,\"y\":1},{\"x\":1,\"y\":0}]}]"};
                NSDictionary *incomingFields = @{
                    @"audio.fade_in_start_time":@"0", @"audio.fade_in_duration":@"5000",
                    @"audio.fade_in_start_volume":@"0", @"audio.fade_overlap":@"5000",
                    @"audio.fade_gapless":[gaplessToken isEqual:@"both"] ? @"1" : @"0",
                    @"audio.only_allow_fade_on_advance":[advanceOnlyToken isEqual:@"1"] ? @"true" : @"false",
                    @"audio.fade_in_curves":@"[{\"start_point\":0,\"end_point\":1,\"fade_curve\":[{\"x\":0,\"y\":0},{\"x\":1,\"y\":1}]}]"};
                // Scoped copies only. Never replace server-authored fade instructions.
                for (SPTPlayerTrack *track in @[out, incoming])
                    for (NSString *key in track.metadata)
                        if ([key hasPrefix:@"audio.fade_"] || [key isEqual:@"audio.only_allow_fade_on_advance"]) return;
                for (NSString *key in outgoingFields) [out setMetadataValue:outgoingFields[key] forKey:key];
                for (NSString *key in incomingFields) [incoming setMetadataValue:incomingFields[key] forKey:key];
            }
            if (freshUID) {
                if (!probeUIDSetterABI(out)) return;
                [out setUID:diagnosticUID];
                if (![out.UID isEqual:diagnosticUID]) return;
            }
            if (lead) {
                // Apply A/B fields and A's optional fresh UID before reordering. C starts first;
                // A enters this newly materialized context as a future occurrence.
                SPTPlayerTrack *leadTrack = tracks[2];
                [leadTrack setMetadataValue:@"3000" forKey:@"media.stop_position"];
                tracks = [NSMutableArray arrayWithArray:@[leadTrack, out, tracks[1]]];
            }
            SPTPlayerContext *context = [objc_getClass("SPTPlayerContext") contextWithTracks:tracks];
            context.URI = [NSURL URLWithString:s[@"contextURI"]];
            NSMutableDictionary *metadata = [@{@"vitrine.diagnostic_context":@"true"} mutableCopy];
            if (!direct) metadata[@"automix.mode_on_tracks"] = @"true";
            if (ignoreSetting) metadata[@"automix.ignore_setting"] = @"true";
            context.metadata = metadata;
            [player playContext:context options:nil];
            if (lead) { [player pause:nil]; pauseRequested = YES; }
            invoked = YES;
        } @catch (NSException *exception) { invoked = NO; }
    }) || !invoked) { if (error) *error = @"Playback changed or temporary context command failed; inspect state before retry"; return nil; }
    NSMutableDictionary *safePlan = [plan mutableCopy]; [safePlan removeObjectForKey:@"recipe"];
    safePlan[@"gapless"] = gaplessToken; safePlan[@"freshUID"] = @(freshUID); safePlan[@"diagnosticUID"] = diagnosticUID;
    safePlan[@"lead"] = @(lead); safePlan[@"pauseRequested"] = @(pauseRequested); safePlan[@"pairAuto"] = @(pairAuto);
    if (lead) [safePlan addEntriesFromDictionary:leadFields];
    return @{@"commandInvoked":@YES, @"renderVerified":@NO, @"recipe":recipe, @"range":rangeToken, @"tracks":@(tracks.count),
             @"lead":@(lead), @"pauseRequested":@(pauseRequested),
             @"gapless":gaplessToken, @"freshUID":@(freshUID), @"diagnosticUID":diagnosticUID,
             @"overrides":@(overrides), @"ignoreSetting":@(ignoreSetting), @"pairAuto":@(pairAuto),
             @"plan":safePlan, @"previousContextURI":s[@"contextURI"], @"uri":s[@"uri"], @"nextURI":s[@"nextURI"]};
}

// Record method names only. Keep playback input and response bodies out of
// this trace so a new entry path can be identified without changing its request.
static void recordPlayTransport(NSString *service, NSString *method) {
    if(![service isKindOfClass:NSString.class] || ![method isKindOfClass:NSString.class] ||
       service.length>160 || method.length>80 ||
       ([method rangeOfString:@"play" options:NSCaseInsensitiveSearch].location==NSNotFound &&
        ![method isEqual:@"UpdateContext"]))return;
    NSDictionary *event=@{@"service":[service copy],@"method":[method copy],
        @"at":@(NSProcessInfo.processInfo.systemUptime)};
    dispatch_async(dispatch_get_main_queue(), ^{
        if(!sg_playTransportTrace)sg_playTransportTrace=[NSMutableArray new];
        if(sg_playTransportTrace.count==24)[sg_playTransportTrace removeObjectAtIndex:0];
        [sg_playTransportTrace addObject:event];
    });
}

static void inspectPreparePayload(NSString *service, NSString *method, NSData *payload) {
    if([service isEqual:@"spotify.playlist_esperanto.proto.PlaylistPlayService"] &&
       [method isEqual:@"Play"] && [payload isKindOfClass:NSData.class] &&
       payload.length>0 && payload.length<=1024*1024) {
        NSData *captured=[payload copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
            NSString *dir=[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/spotifyglass-driver"];
            [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
            [captured writeToFile:[dir stringByAppendingPathComponent:@"search-play-request.pb"] options:NSDataWritingAtomic error:NULL];
        });
    }
    if (![service isEqual:@"spotify.player.esperanto.proto.ContextPlayer"] ||
        (![method isEqual:@"PreparePlay"] && ![method isEqual:@"Play"]) ||
        ![payload isKindOfClass:NSData.class] || payload.length > 4 * 1024 * 1024) return;
    NSDictionary *result;
    @try {
        id request = [objc_getClass([method isEqual:@"Play"] ? "ESPPlayRequest" : "ESPPreparePlayRequest") parseFromData:payload error:NULL];
        if ([method isEqual:@"Play"]) request = [request valueForKey:@"preparePlayRequest"];
        id context = [request valueForKey:@"context"];
        NSDictionary *metadata = [context valueForKey:@"metadata"];
        NSMutableDictionary *selected = [NSMutableDictionary new];
        for (id key in metadata) if ([key isKindOfClass:NSString.class] && [key hasPrefix:@"automix."])
            selected[key] = metadata[key];
        id uri=[context respondsToSelector:NSSelectorFromString(@"uri")]?[context valueForKey:@"uri"]:nil;
        result = @{@"bytes":@(payload.length), @"method":method,
                   @"contextURI":[uri isKindOfClass:NSString.class]?uri:@"",
                   @"requestClass":request?NSStringFromClass([request class]):@"nil",
                   @"observedAt":@(NSProcessInfo.processInfo.systemUptime),@"readOnly":@YES,@"contextAutomixMetadata":selected,
                   @"contextMetadataCount":@(metadata.count)};
    } @catch (NSException *exception) { result = @{@"inspectionFailed":@YES}; }
    dispatch_async(dispatch_get_main_queue(), ^{ sg_lastPrepareProbe = result; });
}

// Whitelisted, reversible targeting experiment. It can change only this diagnostic metadata
// key on an authoritative current/next track; it cannot submit arbitrary RPCs or edit recipes.
// Only the fixed, already tested volume-fade fields are available to this probe.
// It does not author recipes, effects, trim metadata or arbitrary RPC payloads.
static NSDictionary *probeLateFadeFields(NSDictionary *s, NSDictionary *metadata,
    NSString *action, NSString *target, NSString *session, NSDictionary **plan, NSString **error) {
    if (plan) *plan = nil;
    BOOL incoming = [action isEqual:@"late-fade-in"];
    if ((!incoming && ![action isEqual:@"late-fade-out"]) ||
        ![target isEqual:(incoming ? @"next" : @"current")] || ![session isEqual:@"current"]) {
        if (error) *error = @"late-fade-in requires target=next; late-fade-out requires target=current; session=current only";
        return nil;
    }
    if (![s[@"contextMetadata"][@"vitrine.diagnostic_context"] isEqual:@"true"] ||
        ![s[@"paused"] boolValue] || ![s[@"localOutput"] boolValue] || [s[@"loading"] boolValue] ||
        ![s[@"sessionID"] isKindOfClass:NSString.class] || ![s[@"sessionID"] length]) {
        if (error) *error = @"Late fades require a paused local diagnostic context and current session";
        return nil;
    }
    if (![metadata isKindOfClass:NSDictionary.class] || ![s[@"duration"] isKindOfClass:NSNumber.class]) {
        if (error) *error = @"Late fade requires authoritative typed duration and target metadata";
        return nil;
    }
    double duration = [s[@"duration"] doubleValue];
    if (!isfinite(duration) || duration < 15 || duration > 86400) {
        if (error) *error = @"Late fades require a verified outgoing duration of 15s..24h";
        return nil;
    }
    int64_t startA = llround(duration * 1000) - 5000;
    double position = [s[@"position"] doubleValue];
    if (![s[@"position"] isKindOfClass:NSNumber.class] || !isfinite(position) || position < 0 ||
        position * 1000 > startA - 2000) {
        if (error) *error = @"Late fades require a verified source position at least 2s before the outgoing cue";
        return nil;
    }
    if (incoming && probeDurationMilliseconds(metadata[@"duration"]) <= 5000) {
        if (error) *error = @"Late fade-in requires native incoming duration greater than 5000ms";
        return nil;
    }
    for (id key in metadata) {
        if (![key isKindOfClass:NSString.class] || [key hasPrefix:@"audio.fade_"] ||
            [key isEqual:@"audio.only_allow_fade_on_advance"] ||
            [key isEqual:@"media.start_position"] || [key isEqual:@"media.stop_position"]) {
            if (error) *error = @"Late fade refuses existing fade, advance or source-range instructions on its target";
            return nil;
        }
    }
    if (plan) *plan = @{@"strategy":@"diagnostic-late-linear-fade-api", @"action":action,
        @"target":target, @"startAms":@(startA), @"startBms":@0, @"durationMs":@5000,
        @"gapless":@"0", @"advanceOnly":@"false", @"renderVerified":@NO};
    return incoming ? @{
        @"audio.fade_in_start_time":@"0", @"audio.fade_in_duration":@"5000",
        @"audio.fade_in_start_volume":@"0", @"audio.fade_overlap":@"5000",
        @"audio.fade_gapless":@"0", @"audio.only_allow_fade_on_advance":@"false",
        @"audio.fade_in_curves":@"[{\"start_point\":0,\"end_point\":1,\"fade_curve\":[{\"x\":0,\"y\":0},{\"x\":1,\"y\":1}]}]"} : @{
        @"audio.fade_out_start_time":[@(startA) stringValue], @"audio.fade_out_duration":@"5000",
        @"audio.fade_out_end_volume":@"0", @"audio.fade_gapless":@"0",
        @"audio.only_allow_fade_on_advance":@"false",
        @"audio.fade_out_curves":@"[{\"start_point\":0,\"end_point\":1,\"fade_curve\":[{\"x\":0,\"y\":1},{\"x\":1,\"y\":0}]}]"};
}

NSDictionary *SGAutoDJNativeTrackProbeCommand(NSDictionary *params, NSString **error) {
    if (NSThread.isMainThread) { if (error) *error = @"track probe must run off main"; return nil; }
    NSString *action = params[@"action"] ?: @"roundtrip";
    NSString *target = params[@"target"] ?: @"current";
    NSString *session = params[@"session"] ?: @"current";
    BOOL lateFade = [action isEqual:@"late-fade-in"] || [action isEqual:@"late-fade-out"];
    if (![@[@"roundtrip", @"mark", @"remove", @"late-fade-in", @"late-fade-out"] containsObject:action] ||
        ![@[@"current", @"next"] containsObject:target] || ![@[@"current", @"omit"] containsObject:session]) {
        if (error) *error = @"action=roundtrip|mark|remove|late-fade-in|late-fade-out target=current|next session=current|omit"; return nil;
    }
    id markerValue = params[@"markerValue"];
    if (markerValue && (![action isEqual:@"mark"] || ![target isEqual:@"current"] || ![session isEqual:@"current"] ||
        ![markerValue isKindOfClass:NSString.class] || ![[[NSUUID alloc] initWithUUIDString:markerValue].UUIDString isEqual:markerValue])) {
        if (error) *error = @"markerValue requires current/current mark and a canonical UUID"; return nil;
    }
    dispatch_semaphore_t reply = dispatch_semaphore_create(0);
    __block NSData *request, *response;
    __block NSString *failure;
    __block NSDictionary *identity, *roundtrip, *latePlan;
    __block id<SGAutoDJNativeLifetime> lifetime;
    __block BOOL received = NO;
    __block atomic_bool cancelled; atomic_init(&cancelled, false);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (atomic_load(&cancelled)) return;
        NSDictionary *s = snapshot();
        SPTPlayerState *state = SGPlayerState();
        id track = [target isEqual:@"next"] ? state.future.firstObject : state.track;
        if (![track isKindOfClass:objc_getClass("SPTPlayerTrack")] || !sg_transport) {
            failure = @"No authoritative track or native transport"; dispatch_semaphore_signal(reply); return;
        }
        NSString *uri = SGURIString(((SPTPlayerTrack *)track).URI), *uid = text(((SPTPlayerTrack *)track).UID);
        NSDictionary *originalMetadata = [((SPTPlayerTrack *)track).metadata copy] ?: @{};
        NSMutableDictionary *metadata = [originalMetadata mutableCopy];
        if (lateFade) {
            NSDictionary *fields = probeLateFadeFields(s, originalMetadata, action, target, session, &latePlan, &failure);
            if (!fields || !uid.length || ![uri isEqual:s[[target isEqual:@"next"] ? @"nextURI" : @"uri"]] ||
                ![uid isEqual:s[[target isEqual:@"next"] ? @"nextUID" : @"uid"]]) {
                failure = failure ?: @"Late fade target identity differs from authoritative playback";
                dispatch_semaphore_signal(reply); return;
            }
            // The paired range probe is a separate experiment; do not combine it
            // with late volume fades. The other side's fade fields are retained.
            for (SPTPlayerTrack *member in @[state.track ?: (id)NSNull.null, state.future.firstObject ?: (id)NSNull.null]) {
                if (![member isKindOfClass:objc_getClass("SPTPlayerTrack")] ||
                    member.metadata[@"media.start_position"] || member.metadata[@"media.stop_position"]) {
                    failure = @"Late fade requires a current/next pair without source-range overrides";
                    dispatch_semaphore_signal(reply); return;
                }
            }
            [metadata addEntriesFromDictionary:fields];
        }
        if ([action isEqual:@"mark"]) metadata[@"vitrine.diagnostic_probe"] = markerValue ?: NSUUID.UUID.UUIDString;
        if ([action isEqual:@"remove"]) [metadata removeObjectForKey:@"vitrine.diagnostic_probe"];
        identity = @{@"uri":uri ?: @"", @"uid":uid, @"session":session, @"target":target,
                     @"marker":metadata[@"vitrine.diagnostic_probe"] ?: NSNull.null};
        request = SGAutoDJContextTrackUpdateRequest(s[@"sessionID"], uri, uid, metadata, &failure);
        if (request && [session isEqual:@"omit"]) {
            // Remove only the first known length-delimited session field; keep ContextTrack bytes.
            NSUInteger n = [s[@"sessionID"] lengthOfBytesUsingEncoding:NSUTF8StringEncoding], prefix = 2;
            for (NSUInteger v = n; v >= 128; v >>= 7) ++prefix;
            prefix += n;
            if (prefix >= request.length || ((const uint8_t *)request.bytes)[0] != 10) request = nil;
            else request = [request subdataWithRange:NSMakeRange(prefix, request.length - prefix)];
        }
        BOOL same = NO;
        @try {
            NSError *decodeError;
            id native = request ? [objc_getClass("ESPUpdateContextTrackRequest") parseFromData:request error:&decodeError] : nil;
            id nativeTrack = [native valueForKey:@"contextTrack"];
            NSDictionary *nativeMetadata = [nativeTrack valueForKey:@"metadata"];
            same = native && [[nativeTrack valueForKey:@"uri"] isEqual:uri] &&
                [[nativeTrack valueForKey:@"uid"] isEqual:uid] && [nativeMetadata isEqual:metadata] &&
                [[native valueForKey:@"sessionId"] isEqual:([session isEqual:@"omit"] ? @"" : s[@"sessionID"])];
            roundtrip = @{@"matchesNativeFields":@(same), @"metadataCount":@(nativeMetadata.count),
                          @"nativeBytes":@([[native data] length])};
        } @catch (NSException *exception) { failure = @"Native request field inspection failed"; }
        if (!same) { failure = @"Native request roundtrip did not preserve fields"; dispatch_semaphore_signal(reply); return; }
        if ([action isEqual:@"roundtrip"]) { dispatch_semaphore_signal(reply); return; }
        if (lateFade) {
            NSDictionary *fresh = snapshot();
            for (NSString *key in @[@"uri", @"uid", @"nextURI", @"nextUID", @"sessionID", @"contextURI", @"controlRevision", @"duration"])
                if (![fresh[key] isEqual:s[key]]) {
                    failure = @"Playback changed while preparing late fade"; dispatch_semaphore_signal(reply); return;
                }
            SPTPlayerState *freshState = SGPlayerState();
            SPTPlayerTrack *freshTrack = [target isEqual:@"next"] ? freshState.future.firstObject : freshState.track;
            if (![freshTrack isKindOfClass:objc_getClass("SPTPlayerTrack")]) {
                failure = @"Late fade target class changed before native dispatch";
                dispatch_semaphore_signal(reply); return;
            }
            NSDictionary *freshMetadata = [freshTrack.metadata copy] ?: @{};
            if (!probeLateFadeFields(fresh, freshMetadata, action, target, session, NULL, &failure) ||
                ![freshMetadata isEqual:originalMetadata] || ![SGURIString(freshTrack.URI) isEqual:uri] ||
                ![text(freshTrack.UID) isEqual:uid]) {
                failure = failure ?: @"Late fade target changed before native dispatch";
                dispatch_semaphore_signal(reply); return;
            }
        }
        lifetime = [(id<SGAutoDJNativeTransport>)sg_transport callSingle:@"spotify.player.esperanto.proto.ContextPlayer"
            method:@"UpdateContextTrack" payload:request onResponse:^(NSData *data) {
                NSData *bytes = [data isKindOfClass:NSData.class] && data.length <= 65536 ? [data copy] : nil;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (received || atomic_load(&cancelled)) return;
                    received = YES; response = bytes; dispatch_semaphore_signal(reply);
                });
            }];
    });
    if (dispatch_semaphore_wait(reply, dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC))) {
        atomic_store(&cancelled, true);
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([lifetime respondsToSelector:@selector(acquire)]) [(id)lifetime acquire];
            if ([lifetime respondsToSelector:@selector(cancel)]) [lifetime cancel];
        });
        if (error) *error = @"Track probe timed out; inspect queue before retrying"; return nil;
    }
    if (failure) { if (error) *error = failure; return nil; }
    BOOL readOnly = [action isEqual:@"roundtrip"];
    BOOL acknowledged = !readOnly && SGAutoDJContextUpdateSucceeded(response, &failure);
    return @{@"readOnly":@(readOnly), @"identity":identity ?: @{}, @"roundtrip":roundtrip ?: @{},
             @"action":action, @"lateFade":@(lateFade), @"plan":latePlan ?: @{}, @"renderVerified":@NO,
             @"requestBytes":@(request.length), @"responseBytes":@(response.length),
             @"acknowledged":@(acknowledged), @"nativeError":failure ?: NSNull.null,
             @"applied":@NO, @"note":@"ACK is not proof of an applied metadata change; compare GetQueue"};
}

// Descriptor-bound GetStylesForPresetId diagnostic. es_automix.proto request has
// repeated int32 preset_ids=1; response has repeated PresetIdStyle=1. The latter
// contains preset_id=1 and six nested style messages2..7, each int32 id=1.
// Numeric enum identities1..22 are independently recovered in effects-contract.json.
static NSArray<NSNumber *> *styleProbeIDs(id value) {
    if (!value) value = @"1";
    if (![value isKindOfClass:NSString.class]) return nil;
    if ([value isEqual:@"all"]) {
        NSMutableArray *ids = [NSMutableArray arrayWithCapacity:22];
        for (NSInteger i = 1; i <= 22; ++i) [ids addObject:@(i)];
        return ids;
    }
    if ([value length] == 0 || [value length] > 2) return nil;
    NSInteger number = [value integerValue];
    if (number < 1 || number > 22 || ![value isEqual:[NSString stringWithFormat:@"%ld", (long)number]]) return nil;
    return @[@(number)];
}
static NSData *styleProbeRequest(NSArray<NSNumber *> *ids) {
    // Canonical proto3 packed int32: all admitted values and packed length fit one byte.
    uint8_t bytes[24] = {10, (uint8_t)ids.count};
    for (NSUInteger i = 0; i < ids.count; ++i) bytes[i + 2] = ids[i].unsignedCharValue;
    return [NSData dataWithBytes:bytes length:ids.count + 2];
}
typedef struct { const uint8_t *bytes; NSUInteger length, position; BOOL bad; NSUInteger *budget; } SGStyleProbeWire;
typedef struct { uint32_t number, wire; uint64_t integer; const uint8_t *bytes; NSUInteger length; } SGStyleProbeField;
static BOOL styleProbeVarint(SGStyleProbeWire *r, uint64_t *value) {
    uint64_t result = 0;
    for (unsigned i = 0; i < 10; ++i) {
        if (r->position == r->length) break;
        uint8_t byte = r->bytes[r->position++];
        if (i == 9 && byte > 1) break;
        result |= (uint64_t)(byte & 127) << (i * 7);
        if (!(byte & 128)) { *value = result; return YES; }
    }
    r->bad = YES; return NO;
}
static BOOL styleProbeNext(SGStyleProbeWire *r, SGStyleProbeField *f) {
    if (r->bad || r->position == r->length) return NO;
    if (!*r->budget) { r->bad = YES; return NO; }
    --*r->budget;
    uint64_t tag = 0, length = 0;
    *f = (SGStyleProbeField){0};
    if (!styleProbeVarint(r, &tag) || tag >> 3 == 0 || tag >> 3 > 0x1fffffff) { r->bad = YES; return NO; }
    f->number = (uint32_t)(tag >> 3); f->wire = tag & 7;
    if (f->wire == 0) return styleProbeVarint(r, &f->integer);
    if (f->wire == 1) length = 8;
    else if (f->wire == 5) length = 4;
    else if (f->wire == 2) { if (!styleProbeVarint(r, &length)) return NO; }
    else { r->bad = YES; return NO; }
    if (length > r->length - r->position) { r->bad = YES; return NO; }
    f->bytes = r->bytes + r->position; f->length = (NSUInteger)length; r->position += (NSUInteger)length;
    return YES;
}
static BOOL styleProbeInt32(uint64_t raw) {
    return raw <= INT32_MAX || raw >= UINT64_C(0xffffffff80000000);
}
static NSDictionary *styleProbeDecode(NSData *data, NSArray<NSNumber *> *requested, NSString **error) {
    if (![data isKindOfClass:NSData.class] || data.length > 65536) {
        if (error) *error = @"Native styles response exceeds64KiB or has invalid type"; return nil;
    }
    NSUInteger budget = 2048;
    SGStyleProbeWire wire = {data.bytes, data.length, 0, NO, &budget}; SGStyleProbeField field;
    NSMutableArray *entries = [NSMutableArray array]; NSMutableSet *seenIDs = [NSMutableSet set];
    BOOL unknown = NO;
    NSArray *names = @[@"volumeStyle", @"eqStyle", @"filterFxStyle", @"fxStyle", @"jogwheelStyle", @"loopingStyle"];
    while (styleProbeNext(&wire, &field)) {
        if (field.number != 1) { unknown = YES; continue; }
        if (field.wire != 2 || entries.count >= requested.count) { wire.bad = YES; break; }
        SGStyleProbeWire entry = {field.bytes, field.length, 0, NO, &budget}; SGStyleProbeField member;
        NSMutableDictionary *row = [NSMutableDictionary dictionary]; uint32_t seen = 0;
        while (styleProbeNext(&entry, &member)) {
            if (member.number > 7) { unknown = YES; continue; }
            uint32_t bit = 1u << member.number;
            if (seen & bit) { entry.bad = YES; break; } seen |= bit;
            if (member.number == 1) {
                if (member.wire != 0 || !styleProbeInt32(member.integer)) { entry.bad = YES; break; }
                row[@"presetID"] = @((int32_t)member.integer);
            } else {
                if (member.wire != 2) { entry.bad = YES; break; }
                SGStyleProbeWire style = {member.bytes, member.length, 0, NO, &budget}; SGStyleProbeField idField;
                BOOL idSeen = NO; int32_t styleID = 0;
                while (styleProbeNext(&style, &idField)) {
                    if (idField.number != 1) { unknown = YES; continue; }
                    if (idSeen || idField.wire != 0 || !styleProbeInt32(idField.integer)) { style.bad = YES; break; }
                    idSeen = YES; styleID = (int32_t)idField.integer;
                }
                if (style.bad) { entry.bad = YES; break; }
                // Empty proto3 style message is an explicit style id0, not missing.
                row[names[member.number - 2]] = @(styleID);
            }
        }
        NSNumber *preset = row[@"presetID"];
        if (entry.bad || !preset || ![requested containsObject:preset] || [seenIDs containsObject:preset]) { wire.bad = YES; break; }
        [seenIDs addObject:preset]; row[@"allSixStylesPresent"] = @((seen & 0xfc) == 0xfc);
        [entries addObject:row];
    }
    if (wire.bad) { if (error) *error = @"Malformed, duplicate, unexpected or over-budget native styles response"; return nil; }
    return @{@"presetCount":@(entries.count), @"styles":entries,
             @"allRequestedReturned":@(entries.count == requested.count), @"unknownFieldsObserved":@(unknown),
             @"classification":@"native numeric style IDs only; no policy override"};
}

// Read-only descriptor-bound EQ1 / two-bar probe. Response is saved raw for
// off-device inspection of six EQ curves and value_semantics; no engine writes.
static NSData *eqStyleProbeRequest(void) {
    // GetEqStylesForEqStyleIdRequest: packed int32 eq_style_ids=1, int32 num_bars=2.
    const uint8_t wire[] = {10, 1, 1, 16, 2};
    return [NSData dataWithBytes:wire length:sizeof(wire)];
}

// TRACK_V4 probe uses the same verified unary Fetch envelope as Mixability.
// These helpers are defined below in this SG_DRIVER-only diagnostic section.
static BOOL mixabilityTransportABI(id transport, BOOL fetch);
static BOOL mixabilityTrackURI(NSString *uri);
static void mixabilityVarint(NSMutableData *data, uint64_t value);
static void mixabilityBytes(NSMutableData *data, unsigned field, NSData *value);
static NSData *sourceDurationProbeRequest(NSArray<NSString *> *uris) {
    if (![uris isKindOfClass:NSArray.class] || uris.count != 2) return nil;
    for (id uri in uris) if (!mixabilityTrackURI(uri)) return nil;
    NSMutableData *query = [NSMutableData data], *request = [NSMutableData data];
    mixabilityVarint(query, 8); mixabilityVarint(query, 10); // ExtensionKind.TRACK_V4
    for (NSString *uri in [NSOrderedSet orderedSetWithArray:uris])
        mixabilityBytes(query, 2, [uri dataUsingEncoding:NSUTF8StringEncoding]);
    mixabilityBytes(request, 1, query);
    return request;
}
static NSDictionary *sourceDurationProbeIdentity(NSDictionary *s) {
    NSMutableDictionary *identity = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"sessionID", @"contextURI", @"playbackID", @"uri", @"uid", @"nextURI", @"nextUID"]){
        if (![s[key] isKindOfClass:NSString.class] || ![s[key] length]) return nil;
        identity[key] = [s[key] copy];
    }
    if (![s[@"controlRevision"] isKindOfClass:NSNumber.class]) return nil;
    identity[@"controlRevision"] = s[@"controlRevision"];
    return [identity copy];
}

// Bounded reads used for exact Spotify recommendation pairs.
static NSData *autoplayPlanRead(NSString *service, NSString *method, NSData *payload) {
    if(!payload)return nil;
    dispatch_semaphore_t reply=dispatch_semaphore_create(0);
    __block NSData *answer;
    __block id<SGAutoDJNativeLifetime> lifetime;
    __block BOOL received=NO;
    __block atomic_bool cancelled;
    atomic_init(&cancelled,false);
    dispatch_async(dispatch_get_main_queue(), ^{
        if(atomic_load(&cancelled))return;
        id<SGAutoDJNativeTransport> transport=sg_transport;
        if(!mixabilityTransportABI(transport,YES)){dispatch_semaphore_signal(reply);return;}
        lifetime=[transport callSingle:service method:method payload:payload onResponse:^(NSData *data){
            NSData *bounded=[data isKindOfClass:NSData.class] && data.length<=4*1024*1024 ? [data copy] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                if(received||atomic_load(&cancelled))return;
                received=YES;
                answer=bounded;
                dispatch_semaphore_signal(reply);
            });
        }];
        if(!lifetime)dispatch_semaphore_signal(reply);
    });
    if(dispatch_semaphore_wait(reply,dispatch_time(DISPATCH_TIME_NOW,4*NSEC_PER_SEC))){
        atomic_store(&cancelled,true);
        dispatch_async(dispatch_get_main_queue(), ^{
            if([lifetime respondsToSelector:@selector(acquire)])[lifetime acquire];
            if([lifetime respondsToSelector:@selector(cancel)])[lifetime cancel];
        });
        return nil;
    }
    return answer;
}

static NSDictionary *nativeSourceDurations(NSArray<NSString *> *uris, NSString **error) {
    NSData *metadata=autoplayPlanRead(@"spotify.mdata_esperanto.proto.MetadataService",@"Fetch",
        SGAutoDJTrackDurationRequest(uris));
    return metadata ? SGAutoDJTrackDurationDecode(metadata,uris,error) : nil;
}

#if SG_DRIVER
// Read-only projected queue pair analysis. The pair is bound to fresh queue rows;
// the playback ID belongs only to the real current scope, never to a future row.
static NSDictionary *projectedPairAnalysis(NSDictionary *params, NSString **error) {
    NSString *indexText=params[@"pairIndex"],*expectedRevision=params[@"queueRevision"];
    NSArray *scopeKeys=@[@"sessionID",@"contextURI",@"playbackID",@"controlRevision"];
    NSUInteger pairIndex=0;
    if(![indexText isKindOfClass:NSString.class]||!indexText.length||indexText.length>1||
       ![@[@"0",@"1",@"2",@"3",@"4",@"5"] containsObject:indexText]||
       ![expectedRevision isKindOfClass:NSString.class]||!expectedRevision.length||expectedRevision.length>20){
        if(error)*error=@"Projected pair requires pairIndex=0..5 and an exact queue revision";return nil;
    }
    pairIndex=indexText.integerValue;
    for(NSString *key in scopeKeys)if(![params[key] isKindOfClass:NSString.class]||![params[key] length]){
        if(error)*error=@"Projected pair requires the real current session, context, playback and control scope";return nil;}
    __block NSDictionary *initial=nil;
    if(!SGRunOnMain(5,^{initial=snapshot();})||!initial){if(error)*error=@"Could not read current playback scope";return nil;}
    for(NSString *key in scopeKeys){NSString *snapshotKey=[key isEqual:@"controlRevision"]?key:key;
        NSString *actual=[initial[snapshotKey] respondsToSelector:@selector(stringValue)]?[initial[snapshotKey] stringValue]:initial[snapshotKey];
        if(![actual isEqual:params[key]]){if(error)*error=@"Current playback scope changed before projected pair analysis";return nil;}}
    NSData *queueBytes=autoplayPlanRead(@"spotify.player.esperanto.proto.ContextPlayer",@"GetQueue",NSData.data);
    NSString *decodeError=nil;NSDictionary *queue=queueBytes?SGAutoDJOrderedQueueDecode(queueBytes,initial[@"uri"],initial[@"uid"],&decodeError):nil;
    if(!queue||![queue[@"queueRevision"] isEqual:expectedRevision]){if(error)*error=decodeError?:@"Fresh GetQueue revision differs from the enumerated queue";return nil;}
    NSArray *rows=[@[@{ @"uri":queue[@"currentURI"]?:@"",@"uid":queue[@"currentUID"]?:@"",
        @"provider":queue[@"currentProvider"]?:@"",@"complete":queue[@"currentComplete"]?:@NO,
        @"initialSegment":@YES }] arrayByAddingObjectsFromArray:queue[@"nextTracks"]?:@[]];
    if(rows.count<=pairIndex+1){if(error)*error=@"Projected pair index is beyond the fresh queue prefix";return nil;}
    NSDictionary *a=rows[pairIndex],*b=rows[pairIndex+1];
    if(![a[@"provider"] isEqual:@"autoplay"]||![b[@"provider"] isEqual:@"autoplay"]||
       ![a[@"complete"] isEqual:@YES]||![b[@"complete"] isEqual:@YES]||
       ![a[@"initialSegment"] isEqual:@YES]||![b[@"initialSegment"] isEqual:@YES]||
       ![a[@"uri"] isKindOfClass:NSString.class]||![b[@"uri"] isKindOfClass:NSString.class]||
       ![a[@"uid"] isKindOfClass:NSString.class]||![b[@"uid"] isKindOfClass:NSString.class]||
       ![a[@"uri"] length]||![b[@"uri"] length]||![a[@"uid"] length]||![b[@"uid"] length]||
       [a[@"uri"] isEqual:b[@"uri"]]||[a[@"uid"] isEqual:b[@"uid"]]){
        if(error)*error=@"Projected pair is not two distinct complete adjacent autoplay rows";return nil;}
    NSString *outURI=a[@"uri"],*inURI=b[@"uri"];
    NSDictionary *durations=nativeSourceDurations(@[outURI,inURI],&decodeError);
    NSData *request=SGAutoDJComputedTransitionsRequest(outURI,inURI,1,1,&decodeError);
    NSData *response=request?autoplayPlanRead(@"spotify.automix.esperanto.proto.Automix",@"GetComputedTransitions",request):nil;
    if(!durations||!response){if(error)*error=decodeError?:@"Native pair analysis or exact TRACK_V4 source bounds failed";return nil;}
    double outDuration=[durations[outURI] doubleValue]/1000.,inDuration=[durations[inURI] doubleValue]/1000.;
    double position=pairIndex==0?[initial[@"position"] doubleValue]:0.;
    NSDictionary *audit=nil;NSString *planError=nil;
    NSDictionary *regular=SGAutoDJStreamingDJPlanWithCandidateAudit(response,outURI,inURI,outDuration,inDuration,position,
        [initial[@"blendSeconds"] doubleValue],0,0,&audit,&planError);
    NSDictionary *geometryEligibility=SGAutoDJStreamingGeometryTrialEligibility(regular);
    NSString *geometryError=nil;
    NSDictionary *geometry=[geometryEligibility[@"eligible"]isEqual:@YES]?
        SGAutoDJStreamingGeometryAuditionPlanMatchingRecipeSHA256(response,outURI,inURI,outDuration,inDuration,position,
            [initial[@"blendSeconds"] doubleValue],0,regular[@"recipeSHA256"],&geometryError):nil;
    if(![geometryEligibility[@"eligible"]isEqual:@YES])geometryError=geometryEligibility[@"reason"];
    __block NSDictionary *finalSnapshot=nil;
    if(!SGRunOnMain(5,^{finalSnapshot=snapshot();})||!finalSnapshot){if(error)*error=@"Could not recheck current scope after projected analysis";return nil;}
    for(NSString *key in scopeKeys){NSString *actual=[finalSnapshot[key] respondsToSelector:@selector(stringValue)]?[finalSnapshot[key] stringValue]:finalSnapshot[key];
        if(![actual isEqual:params[key]]){if(error)*error=@"Current playback scope changed during projected pair analysis";return nil;}}
    NSData *finalQueueBytes=autoplayPlanRead(@"spotify.player.esperanto.proto.ContextPlayer",@"GetQueue",NSData.data);
    NSDictionary *finalQueue=finalQueueBytes?SGAutoDJOrderedQueueDecode(finalQueueBytes,initial[@"uri"],initial[@"uid"],&decodeError):nil;
    NSArray *finalRows=[@[@{ @"uri":finalQueue[@"currentURI"]?:@"",@"uid":finalQueue[@"currentUID"]?:@"",
        @"provider":finalQueue[@"currentProvider"]?:@"",@"complete":finalQueue[@"currentComplete"]?:@NO,@"initialSegment":@YES }] arrayByAddingObjectsFromArray:finalQueue[@"nextTracks"]?:@[]];
    if(!finalQueue||![finalQueue[@"queueRevision"]isEqual:expectedRevision]||finalRows.count<=pairIndex+1||
       ![finalRows[pairIndex][@"uri"]isEqual:outURI]||![finalRows[pairIndex][@"uid"]isEqual:a[@"uid"]]||
       ![finalRows[pairIndex+1][@"uri"]isEqual:inURI]||![finalRows[pairIndex+1][@"uid"]isEqual:b[@"uid"]]){
        if(error)*error=@"Queue revision or adjacent pair changed during native analysis";return nil;}
    return @{ @"readOnly":@YES,@"applied":@NO,@"projectionOnly":@YES,@"pairIndex":@(pairIndex),
        @"pairBindingKind":@"projected-queue-rows-not-playback-occurrence",@"queueRevision":expectedRevision,
        @"boundCurrentScope":@{ @"sessionID":initial[@"sessionID"],@"contextURI":initial[@"contextURI"],
            @"playbackID":initial[@"playbackID"],@"controlRevision":initial[@"controlRevision"] },
        @"outgoingIdentity":@{ @"uri":outURI,@"uid":a[@"uid"] },@"incomingIdentity":@{ @"uri":inURI,@"uid":b[@"uid"] },
        @"sourceBoundsMs":durations,@"regularPlan":regular?:NSNull.null,@"regularPlanError":planError?:NSNull.null,
        @"nativeCandidateAudit":audit?:NSNull.null,@"geometryTrialEligibility":geometryEligibility,
        @"geometryPlan":geometry?:NSNull.null,
        @"geometryPlanError":geometryError?:NSNull.null };
}
#endif

NSNumber *SGAutoDJDiagnosticSourceDuration(NSString *uri, NSString *nextURI) {
    if (NSThread.isMainThread || !uri.length || !nextURI.length || [uri isEqual:nextURI]) return nil;
    return nativeSourceDurations(@[uri,nextURI],NULL)[uri];
}

static NSDictionary *nativeAutoplayPlan(BOOL afterPromotion, NSString *style, NSString *recipeSHA256,
    NSString *expectedResponseSHA256, NSString **error) {
    if((recipeSHA256&&![recipeSHA256 isKindOfClass:NSString.class])||
       (expectedResponseSHA256&&![expectedResponseSHA256 isKindOfClass:NSString.class])){
        if(error)*error=@"Recipe and response hashes must be strings";
        return nil;
    }
    __block NSDictionary *s;
    if(!SGRunOnMain(2, ^{s=snapshot();}) || ![s[@"localOutput"]boolValue] || [s[@"paused"]boolValue]){
        if(error)*error=@"Autoplay plan requires active local playback";
        return nil;
    }
    NSDictionary *bound=sourceDurationProbeIdentity(s);
    if(!bound){if(error)*error=@"Missing playback identity";return nil;}
    NSString *contextService=@"spotify.player.esperanto.proto.ContextPlayer";
    NSData *wire=autoplayPlanRead(contextService,@"GetQueue",NSData.data);
    NSDictionary *queue=wire?SGAutoDJOrderedQueueDecode(wire,s[@"uri"],s[@"uid"],error):nil;
    NSArray *rows=queue[@"nextTracks"];
    const NSUInteger count=afterPromotion?3:1;
    if(![queue[@"currentProvider"]isEqual:@"autoplay"] || ![queue[@"currentComplete"]isEqual:@YES] ||
       rows.count<count || ![rows[0][@"uri"]isEqual:s[@"nextURI"]] || ![rows[0][@"uid"]isEqual:s[@"nextUID"]]){
        if(error)*error=@"No complete autoplay horizon bound to playback";
        return nil;
    }
    NSMutableArray *identities=[NSMutableArray arrayWithCapacity:count];
    NSMutableSet *uids=[NSMutableSet setWithObject:s[@"uid"]];
    for(NSUInteger i=0;i<count;++i){
        NSDictionary *row=rows[i];
        if(![row[@"provider"]isEqual:@"autoplay"] || ![row[@"complete"]isEqual:@YES] ||
           ![row[@"initialSegment"]isEqual:@YES] || [uids containsObject:row[@"uid"]]){
            if(error)*error=@"Autoplay horizon changed or crossed a provider boundary";
            return nil;
        }
        [identities addObject:@{@"uri":row[@"uri"],@"uid":row[@"uid"]}];
        [uids addObject:row[@"uid"]];
    }
    NSArray *uris=afterPromotion?@[identities[1][@"uri"],identities[2][@"uri"]]:@[s[@"uri"],identities[0][@"uri"]];
    NSDictionary *durations=nativeSourceDurations(uris,error);
    if(!durations){if(error)*error=@"Source duration read failed";return nil;}
    NSData *request=SGAutoDJComputedTransitionsRequest(uris[0],uris[1],1,1,error);
    NSData *analysis=autoplayPlanRead(@"spotify.automix.esperanto.proto.Automix",@"GetComputedTransitions",request);
    if(!analysis){if(error)*error=@"Native pair analysis read failed";return nil;}
    unsigned char responseDigest[CC_SHA256_DIGEST_LENGTH];CC_SHA256(analysis.bytes,(CC_LONG)analysis.length,responseDigest);
    NSMutableString *responseSHA=[NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH*2];
    for(NSUInteger i=0;i<CC_SHA256_DIGEST_LENGTH;++i)[responseSHA appendFormat:@"%02x",responseDigest[i]];
    if(expectedResponseSHA256.length){
        NSCharacterSet *hex=[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"];
        if(expectedResponseSHA256.length!=64||[expectedResponseSHA256 rangeOfCharacterFromSet:hex.invertedSet].location!=NSNotFound||
           ![responseSHA isEqualToString:expectedResponseSHA256.lowercaseString]){
            if(error)*error=@"Native response SHA256 does not match the requested offline A/B fixture";
            return nil;
        }
    }
    NSData *freshWire=autoplayPlanRead(contextService,@"GetQueue",NSData.data);
    NSDictionary *fresh=freshWire?SGAutoDJOrderedQueueDecode(freshWire,s[@"uri"],s[@"uid"],error):nil;
    __block BOOL live=NO;
    __block double position=0;
    if(!SGRunOnMain(2, ^{
        NSDictionary *now=snapshot();
        live=[sourceDurationProbeIdentity(now)isEqual:bound]&&[now[@"localOutput"]boolValue]&&![now[@"paused"]boolValue];
        position=[now[@"position"]doubleValue];
    }) || !live || ![fresh[@"queueRevision"]isEqual:queue[@"queueRevision"]] ||
       ![fresh[@"nextTracks"]isEqual:rows]){
        if(error)*error=@"Queue or control changed during autoplay plan reads";
        return nil;
    }
    double outgoing=[durations[uris[0]]doubleValue]/1000;
    double incoming=[durations[uris[1]]doubleValue]/1000;
    double outgoingPosition=afterPromotion?0:position, blend=[s[@"blendSeconds"]doubleValue];
    NSString *pairText=[NSString stringWithFormat:@"%@\n%@",uris[0],uris[1]];
    NSData *pairBytes=[pairText dataUsingEncoding:NSUTF8StringEncoding];uint64_t seed=0;
    if(pairBytes)SGAutoDJSeedUTF8(pairBytes.bytes,pairBytes.length,&seed);
    NSDictionary *plan=nil,*ordinaryPlan=nil;
    if(recipeSHA256.length||[style isEqual:@"phrase-aligned-eq"]){
        NSString *ordinaryError=nil;
        ordinaryPlan=SGAutoDJStreamingDJPlan(analysis,uris[0],uris[1],outgoing,incoming,
            outgoingPosition,blend,seed,&ordinaryError);
    }
    if(recipeSHA256.length){
        if([style isEqual:@"native-reverb-over-base"])
            plan=SGAutoDJStreamingNativeReverbOverBasePlan(analysis,uris[0],uris[1],
                outgoing,incoming,outgoingPosition,blend,seed,recipeSHA256,error);
        else if([style isEqual:@"phrase-aligned-eq"])
            plan=SGAutoDJStreamingPhraseAlignedEQAuditionPlanMatchingRecipeSHA256(analysis,uris[0],uris[1],
                outgoing,incoming,outgoingPosition,blend,seed,0,recipeSHA256,error);
        else plan=SGAutoDJStreamingDJPlanMatchingRecipeSHA256(analysis,uris[0],uris[1],
                outgoing,incoming,outgoingPosition,blend,seed,0,recipeSHA256,error);
    }else if([style isEqual:@"native-reverb-over-base"])
        plan=SGAutoDJStreamingNativeReverbOverBasePlan(analysis,uris[0],uris[1],
            outgoing,incoming,outgoingPosition,blend,seed,nil,error);
    else if(style.length)
        plan=SGAutoDJStreamingStyleAuditionPlan(analysis,uris[0],uris[1],outgoing,incoming,
            outgoingPosition,blend,seed,style,error);
    else plan=SGAutoDJStreamingDJPlan(analysis,uris[0],uris[1],outgoing,incoming,outgoingPosition,blend,seed,error);
    if(!plan)return nil;
    NSMutableDictionary *boundPlan=[plan mutableCopy];
    NSDictionary *pairOccurrence=@{@"outgoingURI":uris[0],@"outgoingUID":afterPromotion?identities[1][@"uid"]:s[@"uid"],
        @"incomingURI":uris[1],@"incomingUID":afterPromotion?identities[2][@"uid"]:identities[0][@"uid"]};
    boundPlan[@"nativeResponseSHA256"]=responseSHA;boundPlan[@"nativeResponseBytes"]=@(analysis.length);
    boundPlan[@"readOnlyComparison"]=@YES;boundPlan[@"nativeRecipeApplied"]=@NO;
    boundPlan[@"pairOccurrence"]=pairOccurrence;
    NSMutableDictionary *boundOrdinary=ordinaryPlan?[ordinaryPlan mutableCopy]:nil;
    if(boundOrdinary){boundOrdinary[@"nativeResponseSHA256"]=responseSHA;boundOrdinary[@"nativeResponseBytes"]=@(analysis.length);
        boundOrdinary[@"pairOccurrence"]=pairOccurrence;boundOrdinary[@"readOnlyComparison"]=@YES;
        boundOrdinary[@"nativeRecipeApplied"]=@NO;}
    return @{@"plan":[boundPlan copy],@"boundIdentity":bound,@"forwardIdentities":[identities copy],
        @"queueRevision":queue[@"queueRevision"],@"sourceDurationsMs":durations,
        @"ordinaryPlan":boundOrdinary? [boundOrdinary copy]:([style isEqual:@"phrase-aligned-eq"]?NSNull.null:[boundPlan copy]),
        @"comparisonMode":recipeSHA256.length?@"exact-recipe-sha":@"candidate-discovery",
        @"applied":@NO,@"readOnly":@YES};
}

// Bounded native probes. Only the explicitly selected settings-set branch writes two playback
// fields; analysis, queue and settings reads never change playback. Runs on the driver worker.
NSDictionary *SGAutoDJNativeAnalyzeCommand(NSDictionary *params, NSString **error) {
    if (NSThread.isMainThread) { if (error) *error = @"analysis probe must run off main"; return nil; }
    NSString *query = params[@"query"] ?: @"analysis";
#if SG_DRIVER
    if([query isEqual:@"projected-pair"])return projectedPairAnalysis(params,error);
    BOOL hasExplicitPair=params[@"outgoingURI"]!=nil||params[@"incomingURI"]!=nil;
    NSDictionary *replayOccurrence=nil;
    if(hasExplicitPair&&![query isEqual:@"analysis"]){
        if(error)*error=@"Explicit URI replay is only available with query=analysis";
        return nil;
    }
    if([query isEqual:@"analysis"]&&hasExplicitPair){
        NSString *outURI=params[@"outgoingURI"],*inURI=params[@"incomingURI"];
        NSString *outUID=params[@"outgoingUID"],*inUID=params[@"incomingUID"];
        NSString *sessionID=params[@"sessionID"],*contextURI=params[@"contextURI"],*playbackID=params[@"playbackID"];
        NSString *revision=params[@"controlRevision"];
        BOOL validRevision=[revision isKindOfClass:NSString.class]&&revision.length>0&&revision.length<=18;
        for(NSUInteger i=0;validRevision&&i<revision.length;++i){unichar c=[revision characterAtIndex:i];validRevision=c>='0'&&c<='9';}
        if(!mixabilityTrackURI(outURI)||!mixabilityTrackURI(inURI)||[outURI isEqual:inURI]||
           ![outUID isKindOfClass:NSString.class]||!outUID.length||outUID.length>128||
           ![inUID isKindOfClass:NSString.class]||!inUID.length||inUID.length>128||
           ![sessionID isKindOfClass:NSString.class]||!sessionID.length||sessionID.length>256||
           ![contextURI isKindOfClass:NSString.class]||!contextURI.length||contextURI.length>1024||
           ![playbackID isKindOfClass:NSString.class]||!playbackID.length||playbackID.length>256||!validRevision){
            if(error)*error=@"Explicit replay requires distinct valid track URIs and complete original occurrence IDs";
            return nil;
        }
        replayOccurrence=@{@"sessionID":sessionID,@"contextURI":contextURI,@"playbackID":playbackID,
            @"controlRevision":@(revision.longLongValue),@"outgoingURI":outURI,@"outgoingUID":outUID,
            @"incomingURI":inURI,@"incomingUID":inUID};
    }
#endif
    if([query isEqual:@"promoted-forward-plan"] || [query isEqual:@"current-autoplay-plan"])
        return nativeAutoplayPlan([query isEqual:@"promoted-forward-plan"],params[@"styleAudition"],
            params[@"recipeSHA256"],params[@"expectedResponseSHA256"],error);
    if([query isEqual:@"bound-forward-plan"]){
        __block NSDictionary *plan;
        if(!SGRunOnMain(5, ^{plan=[sg_streaming diagnosticBoundForwardPlan];}) || !plan){
            if(error)*error=@"No fresh bound plan for the two forward tracks";
            return nil;
        }
        return plan;
    }
    if (![@[@"analysis", @"queue", @"settings", @"settings-set", @"styles", @"volume-styles", @"eq-styles", @"loop-blocks", @"source-duration"] containsObject:query]) {
        if (error) *error = @"Unknown native query"; return nil;
    }
    BOOL sourceDuration = [query isEqual:@"source-duration"];
#if SG_DRIVER
    BOOL replayOnly=replayOccurrence!=nil;
#else
    BOOL replayOnly=NO;
#endif
    BOOL exportBoundPlan = !replayOnly && [query isEqual:@"analysis"] && [params[@"exportBoundPlan"] isEqual:@"1"];
    BOOL volumeStyles = [query isEqual:@"volume-styles"];
    BOOL eqStyles = [query isEqual:@"eq-styles"];
    BOOL loopBlocks = [query isEqual:@"loop-blocks"];
    BOOL styles = [query isEqual:@"styles"];
    NSArray<NSNumber *> *styleIDs = styles ? styleProbeIDs(params[@"presetID"]) : nil;
    if (styles && !styleIDs) { if (error) *error = @"styles requires presetID=1..22|all (default1)"; return nil; }
    BOOL queue = [query isEqual:@"queue"];
    BOOL settingsWrite = [query isEqual:@"settings-set"];
    BOOL settings = [query isEqual:@"settings"] || settingsWrite;
    NSInteger settingsMs = 0;
    NSNumber *settingsGapless = nil;
    if (settingsWrite) {
        NSString *enabled = params[@"crossfade"], *milliseconds = params[@"ms"];
        BOOL digits = [milliseconds isKindOfClass:NSString.class] && milliseconds.length > 0 && milliseconds.length <= 5;
        for (NSUInteger i = 0; digits && i < milliseconds.length; ++i) {
            unichar c = [milliseconds characterAtIndex:i]; digits = c >= '0' && c <= '9';
        }
        if (![@[@"0", @"1"] containsObject:enabled] || !digits || milliseconds.integerValue > 12000) {
            if (error) *error = @"Settings set requires crossfade=0|1 and integer ms=0..12000"; return nil;
        }
        settingsMs = milliseconds.integerValue;
        if (params[@"gapless"]) {
            if (![@[@"0", @"1"] containsObject:params[@"gapless"]]) {
                if (error) *error = @"Optional gapless must be 0 or 1"; return nil;
            }
            settingsGapless = @([params[@"gapless"] isEqual:@"1"]);
        }
    }
    dispatch_semaphore_t reply = dispatch_semaphore_create(0);
    __block NSDictionary *s, *sourceIdentity;
    __block NSData *request, *response;
    __block NSString *failure;
    __block id<SGAutoDJNativeLifetime> lifetime;
    __block BOOL received = NO;
    __block atomic_bool cancelled;
    atomic_init(&cancelled, false);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (atomic_load(&cancelled)) return;
        s = snapshot();
        if (exportBoundPlan && (!sourceDurationProbeIdentity(s) || !s[@"nativeSourceBounds"] ||
                               ![s[@"localOutput"] boolValue] || [s[@"paused"] boolValue])) {
            failure = @"Bound plan requires active local playback and verified source durations";
            dispatch_semaphore_signal(reply); return;
        }
        id<SGAutoDJNativeTransport> transport = sg_transport;
        if (!transport) {
            failure = @"No captured native transport; start a different playlist first";
            dispatch_semaphore_signal(reply); return;
        }
        // GetQueueRequest has no fields in Spotify 9.1.90. This branch never edits playback,
        // context metadata or queue contents; decode its bounded raw reply off-device.
        request = styles ? styleProbeRequest(styleIDs) : (queue || volumeStyles || eqStyles) ? NSData.data :
#if SG_DRIVER
            replayOnly ? SGAutoDJComputedTransitionsRequest(replayOccurrence[@"outgoingURI"],replayOccurrence[@"incomingURI"],1,1,&failure) :
#endif
            SGAutoDJComputedTransitionsRequest(s[@"uri"], s[@"nextURI"], 1, 1, &failure);
        if (volumeStyles) {
            // Descriptor: packed int32 volume_style_ids=1, int32 num_bars=2.
            // Compare preset1/crossShape6 with preset2/fullOverlap7; no playback writes.
            const uint8_t wire[] = {10, 2, 6, 7, 16, 2};
            failure = nil; request = [NSData dataWithBytes:wire length:sizeof(wire)];
        }
        if (eqStyles) {
            if (!mixabilityTransportABI(transport, YES)) {
                failure = @"EQ styles read requires verified unary transport ABI";
                dispatch_semaphore_signal(reply); return;
            }
            failure = nil; request = eqStyleProbeRequest();
        }
        if(loopBlocks){
            // Verified GetLoopingBlocksRequest: packed int32 IDs field1.
            // Read native two/four-beat and halving-end/one-beat blocks intact;
            // positions are NOT interpreted as seconds or authored here.
            if(!mixabilityTransportABI(transport,YES)){failure=@"Loop block read requires verified unary transport ABI";dispatch_semaphore_signal(reply);return;}
            failure=nil;request=styleProbeRequest(@[@1,@2,@5,@8]);
        }
        if (settings) {
            failure = nil;
            request = settingsWrite ? SGAutoDJPlaybackSettingsSetRequestWithGapless([params[@"crossfade"] boolValue], settingsMs, settingsGapless, &failure) :
                SGAutoDJPlaybackSettingsGetRequest();
        }
        if (sourceDuration) {
            failure = nil;
            sourceIdentity = sourceDurationProbeIdentity(s);
            request = sourceIdentity ? sourceDurationProbeRequest(@[s[@"uri"], s[@"nextURI"]]) : nil;
            if (!request || !mixabilityTransportABI(transport, YES)) {
                failure = @"TRACK_V4 Fetch requires exact current/next identity and verified unary transport ABI";
                dispatch_semaphore_signal(reply); return;
            }
        }
        if (!request) { dispatch_semaphore_signal(reply); return; }
        lifetime = [transport callSingle:sourceDuration ? @"spotify.mdata_esperanto.proto.MetadataService" : queue ? @"spotify.player.esperanto.proto.ContextPlayer" :
            settings ? @"spotify.playback_settings.esperanto.proto.PlaybackSettings" : @"spotify.automix.esperanto.proto.Automix"
            method:sourceDuration ? @"Fetch" : loopBlocks ? @"GetLoopingBlocks" : volumeStyles ? @"GetVolumeStylesForVolumeStyleId" : eqStyles ? @"GetEqStylesForEqStyleId" : queue ? @"GetQueue" : settingsWrite ? @"SetSettings" : settings ? @"GetSettings" : styles ? @"GetStylesForPresetId" : @"GetComputedTransitions"
            payload:request onResponse:^(NSData *data) {
                NSData *bytes = [data isKindOfClass:NSData.class] && data.length <= ((styles || volumeStyles || eqStyles || loopBlocks) ? 65536 : 4 * 1024 * 1024) ? [data copy] : nil;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (received || atomic_load(&cancelled)) return;
                    received = YES;
                    if (sourceDuration && ![sourceDurationProbeIdentity(snapshot()) isEqual:sourceIdentity])
                        failure = @"Playback identity changed during TRACK_V4 Fetch; retry the read";
                    if (exportBoundPlan) {
                        NSDictionary *fresh = snapshot();
                        if (![sourceDurationProbeIdentity(fresh) isEqual:sourceDurationProbeIdentity(s)] ||
                            ![fresh[@"nativeSourceBounds"] isEqual:s[@"nativeSourceBounds"]])
                            failure = @"Playback or source duration evidence changed during analysis";
                        else
                            s = fresh;
                    }
                    response = bytes; dispatch_semaphore_signal(reply);
                });
            }];
    });
    if (dispatch_semaphore_wait(reply, dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC))) {
        atomic_store(&cancelled, true);
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([lifetime respondsToSelector:@selector(acquire)]) [lifetime acquire];
            if ([lifetime respondsToSelector:@selector(cancel)]) [lifetime cancel];
        });
        if (error) {
            *error = settingsWrite ? @"Settings write timed out; it may have applied. Read settings before retrying" :
            settings ? @"Native settings service did not reply in 8 seconds" :
            sourceDuration ? @"Native TRACK_V4 Fetch did not reply in 8 seconds" : eqStyles ? @"Native EQ styles service did not reply in 8 seconds" : queue ? @"Native queue service did not reply in 8 seconds" : styles ? @"Native styles service did not reply in 8 seconds" : @"Native analysis service did not reply in 8 seconds";
        }
        return nil;
    }
    if (failure) { if (error) *error = failure; return nil; }
    if (!response) { if (error) *error = @"Native response was not bounded NSData"; return nil; }
    NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/spotifyglass-driver"];
    NSError *saveError;
    BOOL saved = [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&saveError];
    NSString *filename = sourceDuration ? @"native-track-v4.pb" : loopBlocks ? @"native-loop-blocks.pb" : volumeStyles ? @"native-volume-styles.pb" : eqStyles ? @"native-eq-styles.pb" : styles ? @"native-styles.pb" : queue ? @"native-queue.pb" : settingsWrite ? @"native-settings-ack.pb" : settings ? @"native-settings.pb" :
#if SG_DRIVER
        replayOnly ? @"native-analysis-replay.pb" :
#endif
        @"native-analysis.pb";
    NSString *relativePath = [@"Library/Caches/spotifyglass-driver" stringByAppendingPathComponent:filename];
    if (saved) saved = [response writeToFile:[dir stringByAppendingPathComponent:filename] options:NSDataWritingAtomic error:&saveError];
    if (sourceDuration) {
        return @{@"requestBytes":@(request.length), @"responseBytes":@(response.length),
            @"path":saved ? relativePath : NSNull.null, @"saveError":saveError.localizedDescription ?: NSNull.null,
            @"query":query, @"readOnly":@YES, @"extensionKind":@10, @"boundIdentity":sourceIdentity,
            @"requestedURIs":[NSOrderedSet orderedSetWithArray:@[s[@"uri"],s[@"nextURI"]]].array,
            @"parsed":@NO, @"applied":@NO, @"durationUnitsVerified":@NO};
    }
    if (styles) {
        NSDictionary *summary = styleProbeDecode(response, styleIDs, &failure);
        return @{@"requestBytes":@(request.length), @"responseBytes":@(response.length), @"requestedPresetIDs":styleIDs,
            @"path":saved ? relativePath : NSNull.null, @"saveError":saveError.localizedDescription ?: NSNull.null,
            @"query":query, @"readOnly":@YES, @"stylesSummary":summary ?: NSNull.null,
            @"decodeError":failure ?: NSNull.null, @"applied":@NO};
    }
    if(loopBlocks){
        return @{@"requestBytes":@(request.length),@"responseBytes":@(response.length),
            @"path":saved?relativePath:NSNull.null,@"saveError":saveError.localizedDescription?:NSNull.null,
            @"query":query,@"readOnly":@YES,@"applied":@NO,@"parsed":@NO,
            @"requestedLoopStyleIDs":@[@1,@2,@5,@8],@"positionUnitsVerified":@NO};
    }
    if (eqStyles) {
        return @{@"requestBytes":@(request.length), @"responseBytes":@(response.length),
            @"path":saved ? relativePath : NSNull.null, @"saveError":saveError.localizedDescription ?: NSNull.null,
            @"query":query, @"readOnly":@YES, @"applied":@NO, @"parsed":@NO,
            @"requestedEqStyleIDs":@[@1], @"numBars":@2};
    }
    if (volumeStyles) {
        return @{@"requestBytes":@(request.length), @"responseBytes":@(response.length),
            @"path":saved ? relativePath : NSNull.null, @"saveError":saveError.localizedDescription ?: NSNull.null,
            @"query":query, @"readOnly":@YES, @"applied":@NO,
            @"requestedVolumeStyleIDs":@[@6,@7], @"numBars":@2};
    }
    if (queue || settings) {
        NSDictionary *values = settings && !settingsWrite ? SGAutoDJPlaybackSettingsDecodeResponse(response, &failure) : nil;
        return @{@"requestBytes":@(request.length), @"responseBytes":@(response.length),
            @"path":saved ? relativePath : NSNull.null, @"saveError":saveError.localizedDescription ?: NSNull.null,
            @"query":query, @"readOnly":@(!settingsWrite),
            @"settings":values ?: NSNull.null, @"decodeError":failure ?: NSNull.null,
            @"applied":@NO, @"readBackRequired":@(settingsWrite)};
    }
#if SG_DRIVER
    if(replayOnly){
        unsigned char digest[CC_SHA256_DIGEST_LENGTH];CC_SHA256(response.bytes,(CC_LONG)response.length,digest);
        NSMutableString *sha=[NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH*2];
        for(NSUInteger i=0;i<CC_SHA256_DIGEST_LENGTH;++i)[sha appendFormat:@"%02x",digest[i]];
        NSDictionary *sidecar=@{@"replayOnly":@YES,@"requestedPairOccurrence":replayOccurrence,
            @"responseBytes":@(response.length),@"responseSHA256":sha,@"rawFile":relativePath,
            @"lookupDoesNotRepresentOriginalPlanningResponse":@YES};
        NSData *json=[NSJSONSerialization dataWithJSONObject:sidecar options:NSJSONWritingSortedKeys error:&saveError];
        if(saved&&json)[json writeToFile:[dir stringByAppendingPathComponent:@"native-analysis-replay.json"] options:NSDataWritingAtomic error:&saveError];
        return @{@"query":query,@"replayOnly":@YES,@"readOnly":@YES,@"applied":@NO,
            @"requestedPairOccurrence":replayOccurrence,@"responseBytes":@(response.length),
            @"responseSHA256":sha,@"path":saved?relativePath:NSNull.null,
            @"saveError":saveError.localizedDescription?:NSNull.null};
    }
#endif
    NSDictionary *plan = SGAutoDJStreamingPlan(response, s[@"uri"], s[@"nextURI"], [s[@"duration"] doubleValue],
        [s[@"incomingDuration"] doubleValue], [s[@"position"] doubleValue], [s[@"blendSeconds"] doubleValue], 0, &failure);
    if (exportBoundPlan) {
        NSDictionary *bounds = s[@"nativeSourceBounds"];
        plan = SGAutoDJStreamingDJPlan(response, s[@"uri"], s[@"nextURI"],
            [bounds[@"outgoingSeconds"] doubleValue], [bounds[@"incomingSeconds"] doubleValue],
            [s[@"position"] doubleValue], [s[@"blendSeconds"] doubleValue], 0, &failure);
        return @{@"query":query, @"readOnly":@YES, @"boundIdentity":sourceDurationProbeIdentity(s),
                 @"plan":plan?:NSNull.null, @"planError":failure?:NSNull.null};
    }
    NSMutableDictionary *safePlan = [plan mutableCopy]; [safePlan removeObjectForKey:@"recipe"];
    return @{@"requestBytes":@(request.length), @"responseBytes":@(response.length),
        @"plan":safePlan ?: NSNull.null, @"planError":failure ?: NSNull.null,
        @"path":saved ? relativePath : NSNull.null, @"saveError":saveError.localizedDescription ?: NSNull.null,
        @"query":query, @"readOnly":@YES};
}

// Debug-only metadata fetch/subscription: no player/context writes or inferred Mixability values.
@protocol SGAutoDJMixabilityTransport <NSObject>
- (id)callStream:(NSString *)service method:(NSString *)method payload:(NSData *)payload
     onResponse:(void (^)(NSData *payload))response;
@end
static BOOL mixabilityTransportABI(id transport, BOOL fetch) {
    if (!transport || !([transport isKindOfClass:objc_getClass("SPTEsperantoCosmosTransport")] ||
                       [transport isKindOfClass:objc_getClass("SPTEsperantoTransportBridgeImpl")])) return NO;
    Method method = class_getInstanceMethod(object_getClass(transport), NSSelectorFromString(fetch ? @"callSingle:method:payload:onResponse:" : @"callStream:method:payload:onResponse:"));
    if (!method || method_getNumberOfArguments(method) != 6) return NO;
    char type[128]; method_getReturnType(method, type, sizeof type);
    if (strcmp(type, @encode(id))) return NO;
    for (unsigned i = 2; i < 6; ++i) {
        method_getArgumentType(method, i, type, sizeof type);
        if (strcmp(type, i == 5 ? "@?" : "@")) return NO;
    }
    return YES;
}
static BOOL mixabilityTrackURI(NSString *uri) {
    if (![uri isKindOfClass:NSString.class] || uri.length != 36 || ![uri hasPrefix:@"spotify:track:"]) return NO;
    for (NSUInteger i = 14; i < uri.length; ++i) {
        unichar c = [uri characterAtIndex:i];
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9'))) return NO;
    }
    return YES;
}
static void mixabilityVarint(NSMutableData *data, uint64_t value) {
    do { uint8_t byte = value & 127; value >>= 7; if (value) byte |= 128; [data appendBytes:&byte length:1]; } while (value);
}
static void mixabilityBytes(NSMutableData *data, unsigned field, NSData *value) {
    mixabilityVarint(data, (uint64_t)field * 8 + 2); mixabilityVarint(data, value.length); [data appendData:value];
}
static NSData *mixabilityRequest(NSArray<NSString *> *uris, BOOL updates) {
    NSMutableData *request = [NSMutableData data];
    for (NSString *uri in [NSOrderedSet orderedSetWithArray:uris]) {
        if (!mixabilityTrackURI(uri)) return nil;
        NSMutableData *query = [NSMutableData data];
        mixabilityBytes(query, 1, [uri dataUsingEncoding:NSUTF8StringEncoding]);
        mixabilityVarint(query, 16); mixabilityVarint(query, 219); // ExtensionKind.MIXABILITY
        if (updates) { mixabilityVarint(query, 24); mixabilityVarint(query, 1); } // notify_on_local_cache_changes
        mixabilityBytes(request, 1, query);
    }
    mixabilityBytes(request, 2, [@"vitrine-autodj-mixability-probe" dataUsingEncoding:NSUTF8StringEncoding]);
    // The optional diagnostic subscription remains bounded by the same 8s/8-response limits.
    return request;
}
static BOOL mixabilityReadVarint(const uint8_t *bytes, NSUInteger length, NSUInteger *cursor, uint64_t *value) {
    *value = 0;
    for (unsigned i = 0; i < 10; ++i) {
        if (*cursor == length) return NO;
        uint8_t byte = bytes[(*cursor)++]; if (i == 9 && byte > 1) return NO;
        *value |= (uint64_t)(byte & 127) << (7 * i); if (!(byte & 128)) return YES;
    }
    return NO;
}
// Inspect only the verified ObserveResponse.pending_response envelope flag. Never decode or
// report Any.value as Mixability until its type URL has been verified off-device.
static BOOL mixabilityPending(NSData *data, BOOL *pending) {
    const uint8_t *bytes = data.bytes; NSUInteger cursor = 0, fields = 0; BOOL seen = NO; *pending = NO;
    while (cursor < data.length) {
        uint64_t key, value = 0, length = 0;
        if (++fields > 8192 || !mixabilityReadVarint(bytes, data.length, &cursor, &key) || !(key >> 3) || (key >> 3) > 0x1fffffff) return NO;
        unsigned wire = key & 7;
        if ((key >> 3) == 2) {
            if (wire || seen || !mixabilityReadVarint(bytes, data.length, &cursor, &value) || value > 1) return NO;
            seen = YES; *pending = value != 0; continue;
        }
        if ((key >> 3) == 1 && wire != 2) return NO;
        if (wire == 0) { if (!mixabilityReadVarint(bytes, data.length, &cursor, &value)) return NO; continue; }
        if (wire == 1) length = 8;
        else if (wire == 5) length = 4;
        else if (wire == 2) { if (!mixabilityReadVarint(bytes, data.length, &cursor, &length)) return NO; }
        else return NO;
        if (length > data.length - cursor) return NO; cursor += (NSUInteger)length;
    }
    return YES;
}
static atomic_bool sg_mixabilityProbeBusy;
NSDictionary *SGAutoDJNativeMixabilityCommand(NSDictionary *params, NSString **error) {
    if (error) *error = nil;
    NSString *query = params[@"query"] ?: @"observe";
    if (![@[@"observe", @"fetch"] containsObject:query]) { if (error) *error = @"query must be observe or fetch"; return nil; }
    BOOL fetch = [query isEqual:@"fetch"];
    NSString *updateToken = params[@"updates"] ?: @"0";
    if (![@[@"0", @"1"] containsObject:updateToken]) { if (error) *error = @"updates must be 0 or 1"; return nil; }
    BOOL updates = [updateToken isEqual:@"1"];
    if (fetch && updates) { if (error) *error = @"updates applies only to query=observe"; return nil; }
    const NSUInteger maxResponses = fetch ? 1 : 8;
    const NSUInteger maxResponseBytes = fetch ? 64 * 1024 : 1024 * 1024;
    const NSUInteger maxTotalBytes = fetch ? 64 * 1024 : 4 * 1024 * 1024;
    if (NSThread.isMainThread) { if (error) *error = @"Mixability probe must run off main"; return nil; }
    if (!SGAutoDJNativeContextRecognizesImage()) {
        if (error) *error = @"Diagnostic mixability layout is unverified for this image"; return nil;
    }
    if (atomic_exchange(&sg_mixabilityProbeBusy, true)) {
        if (error) *error = @"A Mixability probe is already running"; return nil;
    }
    @try {
    dispatch_queue_t collector = dispatch_queue_create("dev.vitrine.autodj.mixability-probe", DISPATCH_QUEUE_SERIAL);
    dispatch_semaphore_t reply = dispatch_semaphore_create(0);
    __block atomic_bool closed; atomic_init(&closed, false);
    __block atomic_uint_fast32_t admitted; atomic_init(&admitted, 0);
    __block atomic_uint_fast64_t admittedBytes; atomic_init(&admittedBytes, 0);
    __block id<SGAutoDJNativeLifetime> lifetime;
    __block BOOL cancellationDone = NO; // main only
    __block dispatch_source_t deadlineTimer; // collector only
    __block NSData *request;
    __block NSDictionary *identity = @{}, *result, *fetchSummary;
    __block NSString *fetchDecodeError;
    __block NSUInteger totalBytes = 0;
    NSMutableArray<NSData *> *responses = [NSMutableArray array];
    // Collector owns completion and response state; native lifetime ownership stays on main.
    void (^finish)(NSString *) = ^(NSString *status) {
        if (atomic_exchange(&closed, true)) return;
        dispatch_source_t timer = deadlineTimer; deadlineTimer = nil;
        if (timer) dispatch_source_cancel(timer);
        result = @{@"status":status, @"identity":identity, @"request":request ?: NSData.data,
                   @"responses":[responses copy], @"responseBytes":@(totalBytes),
                   @"fetchSummary":fetchSummary ?: NSNull.null, @"fetchDecodeError":fetchDecodeError ?: NSNull.null};
        dispatch_async(dispatch_get_main_queue(), ^{
            if (cancellationDone) return;
            cancellationDone = YES; id<SGAutoDJNativeLifetime> old = lifetime; lifetime = nil;
            if ([old respondsToSelector:@selector(cancel)]) {
                if ([old respondsToSelector:@selector(acquire)]) [old acquire];
                [old cancel];
            }
        });
        dispatch_semaphore_signal(reply);
    };
    deadlineTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, collector);
    dispatch_source_set_timer(deadlineTimer, dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), DISPATCH_TIME_FOREVER, 0);
    dispatch_source_set_event_handler(deadlineTimer, ^{ finish(@"deadline"); });
    dispatch_resume(deadlineTimer);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (atomic_load(&closed)) return;
        SPTPlayerState *state = SGPlayerState(); id future = state.future.firstObject;
        SPTPlayerTrack *next = [future isKindOfClass:objc_getClass("SPTPlayerTrack")] ? future : nil;
        NSString *currentURI = SGURIString(state.track.URI), *nextURI = SGURIString(next.URI);
        id transport = sg_transport;
        if (!mixabilityTrackURI(currentURI) || !mixabilityTrackURI(nextURI)) {
            dispatch_async(collector, ^{ finish(@"no-current-and-future-tracks"); }); return;
        }
        NSDictionary *captured = @{@"currentURI":currentURI, @"firstFutureURI":nextURI,
                                  @"transportClass":transport ? NSStringFromClass([transport class]) : @""};
        dispatch_async(collector, ^{ if (!atomic_load(&closed)) identity = captured; });
        if (!mixabilityTransportABI(transport, fetch)) {
            dispatch_async(collector, ^{ finish(fetch ? @"unverified-unary-transport-ABI" : @"unverified-stream-transport-ABI"); }); return;
        }
        NSArray<NSString *> *requestedURIs = @[currentURI, nextURI];
        NSData *payload = fetch ? SGAutoDJMixabilityFetchRequest(requestedURIs, NULL) : mixabilityRequest(requestedURIs, updates);
        dispatch_async(collector, ^{ if (!atomic_load(&closed)) request = payload; });
        if (atomic_load(&closed)) return;
        @try {
        void (^onResponse)(NSData *) = ^(NSData *data) {
                if (atomic_load(&closed)) return;
                // Reserve callback capacity before copying, so a fast native stream cannot
                // queue unbounded NSData copies ahead of the serial collector.
                uint_fast32_t slot = atomic_load(&admitted);
                do { if (slot >= maxResponses) return; }
                while (!atomic_compare_exchange_weak(&admitted, &slot, slot + 1));
                BOOL bounded = [data isKindOfClass:NSData.class] && data.length <= maxResponseBytes;
                BOOL byteBudget = bounded && atomic_fetch_add(&admittedBytes, data.length) + data.length <= maxTotalBytes;
                NSData *bytes = byteBudget ? [data copy] : nil;
                dispatch_async(collector, ^{
                    if (atomic_load(&closed)) return;
                    if (!bytes) { finish(bounded ? @"response-byte-limit" : @"invalid-or-oversized-response"); return; }
                    if (responses.count >= maxResponses || bytes.length > maxTotalBytes - totalBytes) { finish(@"response-limit"); return; }
                    [responses addObject:bytes]; totalBytes += bytes.length;
                    if (fetch) {
                        fetchSummary = SGAutoDJMixabilityFetchInspect(bytes, requestedURIs, &fetchDecodeError);
                        finish(fetchSummary ? @"fetch-complete" : @"malformed-fetch-response");
                        return;
                    }
                    BOOL pending;
                    if (!mixabilityPending(bytes, &pending)) finish(@"malformed-envelope");
                    else if (!pending && !updates) finish(@"initial-results-complete");
                    else if (responses.count == maxResponses || totalBytes == maxTotalBytes) finish(@"response-limit");
                });
            };
        if (fetch)
            lifetime = [(id<SGAutoDJNativeTransport>)transport callSingle:@"spotify.mdata_esperanto.proto.MetadataService"
                method:@"Fetch" payload:payload onResponse:onResponse];
        else
            lifetime = [(id<SGAutoDJMixabilityTransport>)transport callStream:@"spotify.mdata_esperanto.proto.MetadataService"
                method:@"Observe" payload:payload onResponse:onResponse];
        } @catch (NSException *exception) {
            dispatch_async(collector, ^{ finish(fetch ? @"native-unary-call-exception" : @"native-stream-call-exception"); });
        }
    });
    // This is the driver worker, never main. The serial timer closes the native probe at8s;
    // the extra second only protects against delayed worker scheduling and never extends it.
    if (dispatch_semaphore_wait(reply, dispatch_time(DISPATCH_TIME_NOW, 9 * NSEC_PER_SEC)))
        dispatch_sync(collector, ^{ finish(@"deadline"); });
    NSDictionary *captured = result;
    // One fixed probe cache plus a busy gate bounds persistence across repeated commands.
    NSString *relative = fetch ? @"Library/Caches/spotifyglass-driver/native-mixability-fetch" : @"Library/Caches/spotifyglass-driver/native-mixability";
    NSString *directory = [NSHomeDirectory() stringByAppendingPathComponent:relative]; NSError *writeError;
    if (![NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:&writeError]) {
        if (error) *error = writeError.localizedDescription; return nil;
    }
    for (NSUInteger stale = 0; stale <= 9; ++stale) {
        NSString *file = stale == 0 ? @"request.pb" : stale == 9 ? @"manifest.json" :
            [NSString stringWithFormat:@"response-%02lu.pb", (unsigned long)stale];
        NSString *path = [directory stringByAppendingPathComponent:file];
        if ([NSFileManager.defaultManager fileExistsAtPath:path] &&
            ![NSFileManager.defaultManager removeItemAtPath:path error:&writeError]) {
            if (error) *error = writeError.localizedDescription; return nil;
        }
    }
    NSData *payload = captured[@"request"];
    if (payload.length && ![payload writeToFile:[directory stringByAppendingPathComponent:@"request.pb"] options:NSDataWritingAtomic error:&writeError]) {
        if (error) *error = writeError.localizedDescription; return nil;
    }
    NSMutableArray *files = [NSMutableArray array]; NSUInteger index = 0;
    for (NSData *bytes in captured[@"responses"]) {
        NSString *file = [NSString stringWithFormat:@"response-%02lu.pb", (unsigned long)++index];
        if (![bytes writeToFile:[directory stringByAppendingPathComponent:file] options:NSDataWritingAtomic error:&writeError]) {
            if (error) *error = writeError.localizedDescription; return nil;
        }
        [files addObject:@{@"path":[relative stringByAppendingPathComponent:file], @"bytes":@(bytes.length)}];
    }
    NSMutableDictionary *summary = [@{@"status":captured[@"status"] ?: @"deadline", @"readOnly":@YES,
        @"metadataDecoded":@NO, @"extensionKind":@219, @"notifyOnLocalCacheChanges":@(updates),
        @"service":@"spotify.mdata_esperanto.proto.MetadataService", @"method":fetch ? @"Fetch" : @"Observe",
        @"identity":captured[@"identity"] ?: @{}, @"requestBytes":@(payload.length),
        @"requestPath":payload.length ? [relative stringByAppendingPathComponent:@"request.pb"] : NSNull.null,
        @"responseBytes":captured[@"responseBytes"] ?: @0, @"responses":files,
        @"deadlineSeconds":@8, @"cancellationScheduledOnMain":@YES,
        @"manifestPath":[relative stringByAppendingPathComponent:@"manifest.json"]} mutableCopy];
    if (fetch) {
        summary[@"query"] = @"fetch";
        summary[@"fetchSummary"] = captured[@"fetchSummary"];
        summary[@"fetchDecodeError"] = captured[@"fetchDecodeError"];
    }
    NSData *manifest = [NSJSONSerialization dataWithJSONObject:summary options:NSJSONWritingPrettyPrinted error:&writeError];
    if (!manifest || ![manifest writeToFile:[directory stringByAppendingPathComponent:@"manifest.json"] options:NSDataWritingAtomic error:&writeError]) {
        if (error) *error = writeError.localizedDescription; return nil;
    }
    return summary;
    } @finally { atomic_store(&sg_mixabilityProbeBusy, false); }
}

NSDictionary *SGAutoDJNativeRenderProbeCommand(NSDictionary *params, NSString **error) {
    NSString *action = params[@"action"] ?: @"status";
    if (![@[@"start",@"stop",@"status"] containsObject:action]) {
        if (error) *error = @"action must be start, stop or status"; return nil;
    }
    __block NSDictionary *result;
    if (!SGRunOnMain(5, ^{
        if (![action isEqualToString:@"status"]) {
            sg_unflaggedContextProbe = [action isEqualToString:@"start"];
            SGAutoDJStreamingCancel(); SGAutoDJStreamingRefresh();
        }
        result = SGAutoDJStreamingStatus();
    })) { if (error) *error = @"Main thread did not answer; inspect probe status before retrying"; return nil; }
    return result;
}
#endif

static NSArray *quietOccurrence(NSDictionary *s) {
    return @[text(s[@"uri"]), text(s[@"uid"]), text(s[@"sessionID"]), text(s[@"playbackID"]), text(s[@"contextURI"])];
}
static SGAutoDJQuietEvidence quietEvidence(NSDictionary *measurement) {
    return (SGAutoDJQuietEvidence){.known=[measurement[@"known"] boolValue],
        .quietSeconds=[measurement[@"quietSeconds"] doubleValue], .heardSeconds=[measurement[@"heardSeconds"] doubleValue],
        .lastAgeSeconds=[measurement[@"lastAgeSeconds"] doubleValue], .epoch=[measurement[@"epoch"] unsignedLongLongValue],
        .generation=[measurement[@"generation"] unsignedLongLongValue]};
}
static BOOL quietCompatible(NSDictionary *s) {
    NSDictionary *context = s[@"contextMetadata"];
    NSString *mode = text(context[@"automix.mode"]);
    return [s[@"enabled"] boolValue] && [s[@"localOutput"] boolValue] && [s[@"playing"] boolValue] &&
        ![s[@"paused"] boolValue] && ![s[@"loading"] boolValue] && ![s[@"sing"] boolValue] &&
        ![s[@"sleepTimerActive"] boolValue] && ![s[@"repeatingTrack"] boolValue] &&
        fabs([s[@"speed"] doubleValue] - 1) < .001 &&
        [text(s[@"uri"]) hasPrefix:@"spotify:track:"] && [text(s[@"nextURI"]) hasPrefix:@"spotify:track:"] &&
        text(s[@"uid"]).length && text(s[@"nextUID"]).length && text(s[@"sessionID"]).length &&
        text(s[@"playbackID"]).length && text(s[@"contextURI"]).length &&
        ![mode isEqual:@"none"] && ![mode isEqual:@"mixed"] && [context[@"automix.mode_on_tracks"] isEqual:@"true"];
}
static void silenceTick(void) {
    refreshMixPresentation(YES);
    NSDictionary *s = snapshot();
    BOOL compatible = quietCompatible(s);
    // The retained mdata loudness schema has no established units/aggregation or complete-tail
    // guarantee. Observe only in diagnostics until that forward-looking evidence is available.
    #if SG_DRIVER
    SGAutoDJSilenceSetEnabled(compatible);
    #else
    SGAutoDJSilenceSetEnabled(NO);
    #endif
    NSArray *occurrence = quietOccurrence(s);
    double position = [s[@"position"] doubleValue], now = NSProcessInfo.processInfo.systemUptime;
    BOOL same = [sg_quietOccurrence isEqual:occurrence];
    if (!same || !compatible || (sg_quietPosition >= 0 && position < sg_quietPosition - .05)) {
        SGAutoDJSilenceReset(); sg_quietPosition = -1; sg_quietAdvancedAt = 0;
        sg_quietOccurrence = occurrence;
        if (!same) sg_trimmedOccurrence = nil;
    }
    if (!compatible) return;
    BOOL advanced = sg_quietPosition >= 0 && position > sg_quietPosition + .02;
    if (advanced) sg_quietAdvancedAt = now;
    sg_quietPosition = position;
    NSDictionary *measurement = SGAutoDJSilenceSnapshot();
    SGAutoDJQuietEvidence evidence = quietEvidence(measurement);
    SGAutoDJQuietContext context = {.enabled=YES, .localPlaying=YES, .normalSpeed=YES, .nextKnown=YES,
        .verifiedRemainingTailQuiet=NO,
        .progressAdvancing=sg_quietAdvancedAt > 0 && now - sg_quietAdvancedAt <= .4,
        .sameOccurrence=same, .alreadyTrimmed=[sg_trimmedOccurrence isEqual:occurrence],
        .positionSeconds=position, .durationSeconds=[s[@"duration"] doubleValue],
        .epoch=evidence.epoch, .generation=evidence.generation};
    NSDictionary *runtime = [sg_streaming status];
    // A pending/acknowledged native recipe owns the seam. Silence trimming is a last-resort
    // terminal fallback; it never advances a pair that our native transition is already handling.
    if ([runtime[@"pending"] boolValue] || [runtime[@"recipeAcknowledged"] boolValue] ||
        !SGAutoDJQuietTerminalEligible(evidence, context)) return;
    NSDictionary *fresh = snapshot();
    if (!quietCompatible(fresh) || ![quietOccurrence(fresh) isEqual:occurrence] ||
        ![fresh[@"nextUID"] isEqual:s[@"nextUID"]] || ![fresh[@"nextURI"] isEqual:s[@"nextURI"]] ||
        ![fresh[@"controlRevision"] isEqual:s[@"controlRevision"]]) return;
    context.positionSeconds = [fresh[@"position"] doubleValue]; context.durationSeconds = [fresh[@"duration"] doubleValue];
    if (!SGAutoDJQuietTerminalEligible(evidence, context)) return;
    id<SPTPlayer> player = SGKaraokePlayer();
    SPTPlayerState *native = player.state;
    id next = native.future.firstObject;
    if (![next isKindOfClass:objc_getClass("SPTPlayerTrack")] || native.isPaused || !native.isPlaying || native.isLoading ||
        native.options.repeatingTrack || native.sleepTimer.type || SGSleepTimerCurrentMode() != SGSleepTimerOff ||
        ![SGURIString(native.track.URI) isEqual:fresh[@"uri"]] || ![text(native.track.UID) isEqual:fresh[@"uid"]] ||
        ![text(native.sessionID) isEqual:fresh[@"sessionID"]] || ![text(native.playbackId) isEqual:fresh[@"playbackID"]] ||
        ![SGURIString(native.contextURI) isEqual:fresh[@"contextURI"]] ||
        ![SGURIString(((SPTPlayerTrack *)next).URI) isEqual:fresh[@"nextURI"]] ||
        ![text(((SPTPlayerTrack *)next).UID) isEqual:fresh[@"nextUID"]] ||
        ![player respondsToSelector:@selector(skipToNextTrackWithOptions:)]) return;
    NSDictionary *finalContext = [native.contextMetadata isKindOfClass:NSDictionary.class] ? native.contextMetadata : @{};
    NSString *finalMode = text(finalContext[@"automix.mode"]);
    context.positionSeconds = SGSingSourcePosition(native); context.durationSeconds = native.duration;
    SGAutoDJQuietEvidence latest = quietEvidence(SGAutoDJSilenceSnapshot());
    if ([finalMode isEqual:@"none"] || [finalMode isEqual:@"mixed"] ||
        ![finalContext[@"automix.mode_on_tracks"] isEqual:@"true"] ||
        latest.epoch != evidence.epoch || latest.generation != evidence.generation ||
        SGPlayerSourceEpoch() != latest.epoch ||
        SGAutoDJControlEpochRead() != [fresh[@"controlRevision"] unsignedLongLongValue] ||
        !SGAutoDJQuietTerminalEligible(latest, context)) return;
    sg_trimmedOccurrence = occurrence; ++sg_quietTrims;
    SGLog(@"autodj: trimming measured terminal silence (%.2f s quiet)", evidence.quietSeconds);
    SGAutoDJStreamingCancel();
    [player skipToNextTrackWithOptions:nil];
}

static void transportSeen(id transport, NSString *service, NSString *method) {
    if (([service containsString:@"Player"] || [service containsString:@"Queue"]) &&
        ([method containsString:@"Queue"] || [method containsString:@"Context"] || [method isEqual:@"Play"]) &&
        ![method hasPrefix:@"Get"]) {
        NSArray *stack=NSThread.callStackSymbols;
        NSArray *frames=[stack subarrayWithRange:NSMakeRange(0,MIN(10,stack.count))];
        SGAutoDJReportStage(@"queueCommand",[NSString stringWithFormat:@"%@.%@ via %@ %@",
            service,method,NSStringFromClass([transport class]),
            frames]);
    }
#if SG_DRIVER
    atomic_fetch_add(&sg_transportCalls, 1);
#endif
    if (![service isEqual:@"spotify.player.esperanto.proto.ContextPlayer"] &&
        ![service isEqual:@"spotify.playlist_esperanto.proto.PlaylistPlayService"]) return;
    uint64_t generation=sg_transportGeneration;
    if (!SGAutoDJSessionCanBind(generation,generation,SGAccountSignedIn())) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!SGAutoDJSessionCanBind(generation,sg_transportGeneration,SGAccountSignedIn())) return;
        BOOL bridge=[transport isKindOfClass:objc_getClass("SPTEsperantoTransportBridgeImpl")];
        NSInteger priority=bridge ? 2 : 1;
        // A queue read issued by AutoDJ must never promote its own transport.
        BOOL playerControl=[service isEqual:@"spotify.player.esperanto.proto.ContextPlayer"] &&
            [@[@"Play",@"PreparePlay",@"GetState",@"Resume",@"SetOptions"] containsObject:method];
        if (SGAutoDJPortableHost() && playerControl) priority+=2;
        // The native bridge can forward into Cosmos. Pick the bridge once available, rather than
        // cancelling work every time the same request traverses two different transport objects.
        if (sg_transport && (priority < sg_transportPriority || (priority == sg_transportPriority && sg_transport != transport))) return;
        // Search can first surface the player-specific transport on Resume.
        // Rebinding it would discard the exact queue receipt, prepared audio
        // and transition that are still live on the original transport.
        // Keep only this validated pre-cue pause. A subsequent Play or any
        // changed pair, route or control epoch goes through normal binding.
        if (sg_transport && transport!=sg_transport && playerControl && [method isEqual:@"Resume"] &&
            sg_pauseResumeRetainedPair &&
            holdReadyPausePresentation(SGPlayerState(),NSProcessInfo.processInfo.systemUptime)) return;
        sg_transport = transport; sg_transportPriority = priority;
        if (SGAutoDJPortableHost()) SGAutoDJReportStage(@"binding",
            playerControl ? (bridge ? @"player-bridge" : @"player-cosmos") :
                            (bridge ? @"shared-bridge" : @"shared-cosmos"));
        [sg_queueWitness setTransport:transport];
        [sg_sourceDurationProbe setTransport:transport];
        [sg_refreshQueue setTransport:transport];
        [sg_streaming setTransport:transport];
        SGAutoDJStreamingRefresh();
    });
}

static id preparedContext(id context) {
    // Outer wrappers and UpdateContext must preserve the exact object. Only the
    // final validated Play boundary creates an owned copy of absent flags.
    // This prevents an unsupported selection or OFF restoration acquiring an
    // unowned mode_on_tracks flag merely by passing through a wrapper.
#if SG_DRIVER
    atomic_fetch_add(&sg_contextCalls, 1);
    if (!atomic_load(&sg_wanted)) atomic_fetch_add(&sg_contextNotWanted, 1);
    if (![context isKindOfClass:objc_getClass("SPTPlayerContext")]) atomic_fetch_add(&sg_contextWrongClass, 1);
#endif
    return context;
}

#if SG_DRIVER
static BOOL initialAutoURI(id value, NSString *prefix) {
    if(![value isKindOfClass:NSString.class] || [value length]!=36 || ![value hasPrefix:prefix])return NO;
    for(NSUInteger i=prefix.length;i<36;++i){unichar c=[value characterAtIndex:i];
        if(!((c>='0'&&c<='9')||(c>='a'&&c<='z')||(c>='A'&&c<='Z')))return NO;}
    return YES;
}
static BOOL initialAutoDiagnosticEnabled(void) {
    id value=[NSUserDefaults.standardUserDefaults objectForKey:@"spotifyglass.autodj.initialAutoDiagnostic"];
    return [value isKindOfClass:NSNumber.class] && [value isEqual:@1];
}
#endif
// Final verified pre-serialization boundary. Start audio immediately with auto enabled;
// the recipe is computed asynchronously while A plays. Never replace an explicit mode.
static id preparedPlayContext(id context, id options) {
    id prepared=preparedContext(context);
    if(!NSThread.isMainThread)return prepared;
    BOOL applied=NO;
    NSString *reason=@"invalid-play-context";
    NSString *trackURI=@"";
    BOOL fixture=NO;
#if SG_DRIVER
    fixture=initialAutoDiagnosticEnabled();
    atomic_fetch_add(&sg_initialAutoCalls,1);
#endif
    do {
        if(![context isMemberOfClass:objc_getClass("SPTPlayerContext")] ||
           (options && ![options isMemberOfClass:objc_getClass("SPTPlayOptions")]))break;
        NSString *contextURI=SGURIString(((SPTPlayerContext *)context).URI);
        SPTSkipToTrack *skip=((SPTPlayOptions *)options).skipTo;
        SGAutoDJInitialPlaySelection selection=SGAutoDJInitialPlayUnresolved;
        SGAutoDJContextKind kind=SGAutoDJContextKindForURI(contextURI);
        if(!skip && kind==SGAutoDJContextTrack){
            selection=SGAutoDJInitialPlayDefaultTrack;trackURI=contextURI;
        }else if(!skip && SGAutoDJContextIsCatalogue(kind)){
            selection=SGAutoDJInitialPlayDefaultContext;
        }else if([skip isMemberOfClass:objc_getClass("SPTSkipToTrack")]){
            trackURI=SGURIString(skip.trackUri) ?: @"";
            selection=SGAutoDJInitialModeRowSelection(contextURI,trackURI,skip.trackUid,skip.trackIndex,skip.pageUrl,skip.pageIndex);
        }else{reason=@"skip-class-or-unresolved-default";break;}
        // Prepare the owned Context even before Spotify's preferences are
        // available on cold start. CurrentStyle falls back to the saved user
        // choice; the live runtime still requires verified native settings.
        BOOL enabled=SGFlag(SGKeyAutoMix,NO)&&SGAutoMixCurrentStyle()==SGAutoMixBeatMatched;
        NSDictionary *original=SGAutoDJInitialModeNormalizedMetadata(((SPTPlayerContext *)context).metadata);
        if(!original){reason=@"invalid-context-metadata-map";break;}
        if(!SGAutoDJInitialModePolicyAdmits(enabled,sg_supported && SGAccountSignedIn(),
            contextURI,trackURI,original,selection)){
            if (!enabled) reason = @"smart-settings-unavailable-or-disabled";
            else if (!sg_supported || !SGAccountSignedIn()) reason = @"account-or-build-ineligible";
            else if (selection == SGAutoDJInitialPlayUnresolved) reason = @"unresolved-track-selection";
            else if (!SGAutoDJInitialModeMetadataAllowsPreparation(original) || original[@"automix.mode"])
                reason = @"initial-mode-metadata-preserved";
            else reason = @"initial-mode-selection-rejected";
            break;
        }
#if SG_DRIVER
        // Explicit fixture mode remains available for reproducible comparisons;
        // normal operation needs no diagnostic preference or track whitelist.
        if(fixture){
            NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
            id expectedContext=[defaults objectForKey:@"spotifyglass.autodj.initialAutoContextURI"];
            id expectedA=[defaults objectForKey:@"spotifyglass.autodj.initialAutoURI_A"];
            if(!initialAutoURI(expectedContext,@"spotify:album:") || !initialAutoURI(expectedA,@"spotify:track:") ||
               ![SGURIString(((SPTPlayerContext *)context).URI) isEqual:expectedContext] || ![trackURI isEqual:expectedA]){
                reason=@"fixture-binding";break;
            }
        }
#endif
        if(![prepared isMemberOfClass:objc_getClass("SPTPlayerContext")]){
            reason=@"prepared-context";break;
        }
        NSString *owner=NSUUID.UUID.UUIDString;
        NSDictionary *tracksBaseline=nil,*providerFlagsBaseline=nil;
        NSDictionary *metadata=SGAutoDJInitialModePreparedMetadata(original,owner,
            &tracksBaseline,&providerFlagsBaseline);
        if(!metadata){reason=@"initial-mode-metadata-preparation-rejected";break;}
        SPTPlayerContext *copy=[prepared copy];
        // Bind the copied Play context; no saved album or queue is reconstructed.
        copy.metadata=metadata;prepared=copy;applied=YES;reason=@"applied";
        if (SGAutoDJPortableHost()) {
            SEL pagesSelector=NSSelectorFromString(@"pages");
            id pages=[copy respondsToSelector:pagesSelector] ? ((id(*)(id,SEL))objc_msgSend)(copy,pagesSelector) : nil;
            SGAutoDJReportStage(@"contextPages",[pages isKindOfClass:NSArray.class] ? @([pages count]).stringValue : @"unavailable");
        }
        sg_initialModeTracksBaseline=tracksBaseline;
        sg_initialModeProviderFlagsBaseline=providerFlagsBaseline;
        sg_initialModeContext=[copy copy];sg_initialModeOwner=owner;sg_initialModeSession=nil;
        sg_initialModeCleanupSubmitted=NO;sg_initialModeContextMayBeStale=NO;sg_initialModeRestorationMetadata=nil;sg_initialModeUpdate=nil;sg_initialModeState=@"awaiting-context-echo";
    } while(NO);
#if SG_DRIVER
    if(applied)atomic_fetch_add(&sg_initialAutoApplied,1);
    recordInitialAutoBinding(@{@"enabled":@YES,@"automatic":@(!fixture),@"fixture":@(fixture),
        @"applied":@(applied),@"reason":reason,@"trackURI":trackURI});
#else
    if (SGAutoDJPortableHost()) SGAutoDJReportStage(@"playContext",applied?@"auto-prepared":reason);
    (void)fixture;
#endif
    return prepared;
}

static void rememberSearchPlayback(void) {
    sg_priorSearchPlayback=[text(SGPlayerState().playbackId) copy];
}
// Bounded protobuf reader shared by Search Play preparation and its unchanged
// Only prepare a unique materialized seed on the original Search command.
static NSString *prepareSearchSeed(id context, NSString *uri) {
    @try {
        if (![context respondsToSelector:NSSelectorFromString(@"pagesArray")]) return @"no-pages-api";
        NSArray *pages=[context valueForKey:@"pagesArray"];
        if (!pages.count) {
            // Search can supply only the selected track URI. Assign a local occurrence only to a new row.
            if (![uri hasPrefix:@"spotify:track:"] || ![[context valueForKey:@"uri"] isEqual:uri])
                return @"unresolved-no-pages";
            id page=[NSClassFromString(@"ESPContextPage") new];
            id selected=[NSClassFromString(@"ESPContextTrack") new];
            if (!page || !selected) return @"seed-codec-missing";
            [selected setValue:uri forKey:@"uri"];
            NSString *localUID=[[NSUUID.UUID.UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""] lowercaseString];
            [selected setValue:localUID forKey:@"uid"];
            [selected setValue:[@{@"automix.mode":@"auto"} mutableCopy] forKey:@"metadata"];
            [page setValue:[NSMutableArray arrayWithObject:selected] forKey:@"tracksArray"];
            [context setValue:[NSMutableArray arrayWithObject:page] forKey:@"pagesArray"];
            if ([context respondsToSelector:NSSelectorFromString(@"url")] &&
                [[context valueForKey:@"url"] length]) {
                SGAutoDJReportStage(@"seedURL",@"present");
                [context setValue:@"" forKey:@"url"];
                if ([[context valueForKey:@"url"] length]) return @"invalid";
            } else SGAutoDJReportStage(@"seedURL",@"absent");
            return @"uri-seed";
        }
        if (pages.count>64) return @"page-limit";
        id seed=nil;
        NSUInteger total=0;
        for (id page in pages) {
            NSArray *tracks=[page valueForKey:@"tracksArray"];
            if (tracks.count>1024-total) return @"track-limit";
            total+=tracks.count;
            for (id candidate in tracks) {
                if (![[candidate valueForKey:@"uri"] isEqual:uri]) continue;
                if (seed) return @"not-single-seed";
                seed=candidate;
            }
        }
        if (!total) return @"unresolved-empty-pages";
        if (!seed) return @"different-seed";
        NSDictionary *original=[seed valueForKey:@"metadata"] ?: @{};
        if (![original isKindOfClass:NSDictionary.class] || original[@"automix.mode"] ||
            original[@"automix.auto_transition_recipe"] ||
            !SGAutoDJInitialModeMetadataAllowsPreparation(original)) return @"preserved";
        NSMutableDictionary *copy=[original mutableCopy];
        copy[@"automix.mode"]=@"auto";
        [seed setValue:copy forKey:@"metadata"];
        if (![[seed valueForKey:@"metadata"] isEqual:copy]) return @"invalid";
        return @"prepared";
    } @catch(NSException *exception) { return @"invalid"; }
}

// raw-play cancellation guard. Unknown top-level fields stay in the original bytes.
@interface NSObject (SGAutoDJRawPlayParsing)
+ (id)parseFromData:(NSData *)data error:(NSError **)error;
@end
typedef struct { const uint8_t *bytes; NSUInteger length,position; BOOL bad; NSUInteger *budget; } SGRawPlayWire;
typedef struct { uint32_t number,wire; const uint8_t *bytes; NSUInteger length; } SGRawPlayField;
static BOOL rawPlayVarint(SGRawPlayWire *r,uint64_t *value) {
    uint64_t result=0;
    for(unsigned i=0;i<10;++i){if(r->position==r->length)break;uint8_t byte=r->bytes[r->position++];
        if(i==9&&byte>1)break;result|=(uint64_t)(byte&127)<<(i*7);if(!(byte&128)){*value=result;return YES;}}
    r->bad=YES;return NO;
}
static BOOL rawPlayNext(SGRawPlayWire *r,SGRawPlayField *f) {
    if(r->bad||r->position==r->length)return NO;if(!*r->budget){r->bad=YES;return NO;}--*r->budget;
    uint64_t tag=0,length=0;if(!rawPlayVarint(r,&tag)||tag>>3==0||tag>>3>0x1fffffff){r->bad=YES;return NO;}
    *f=(SGRawPlayField){0};f->number=(uint32_t)(tag>>3);f->wire=(uint32_t)(tag&7);
    if(f->wire==0)return rawPlayVarint(r,&length);
    if(f->wire==1)length=8;else if(f->wire==5)length=4;else if(f->wire==2){if(!rawPlayVarint(r,&length))return NO;}
    else{r->bad=YES;return NO;}
    if(length>r->length-r->position){r->bad=YES;return NO;}
    f->bytes=r->bytes+r->position;f->length=(NSUInteger)length;r->position+=(NSUInteger)length;return YES;
}

// Physical Search capture + shipped playlist_play_request.proto identify
// field 2 as ESPContext. Preserve every other request byte in both build modes.
static void searchPlayVarint(NSMutableData *data, uint64_t value) {
    do { uint8_t byte=value&127;value>>=7;if(value)byte|=128;
        [data appendBytes:&byte length:1]; } while(value);
}
static id searchPlaySnapshotValue(NSDictionary *snapshot,NSString *key) {
    id value=snapshot[key];return value==NSNull.null?nil:value;
}
static NSDictionary *searchPlayOwnerSnapshot(void) {
    return @{ @"context":sg_initialModeContext ?: NSNull.null,
        @"owner":sg_initialModeOwner ?: NSNull.null,@"session":sg_initialModeSession ?: NSNull.null,
        @"tracksBaseline":sg_initialModeTracksBaseline ?: NSNull.null,
        @"providerFlagsBaseline":sg_initialModeProviderFlagsBaseline ?: NSNull.null,
        @"submittedAt":@(sg_initialModeSubmittedAt),@"contextMayBeStale":@(sg_initialModeContextMayBeStale),
        @"restorationMetadata":sg_initialModeRestorationMetadata ?: NSNull.null,
        @"update":sg_initialModeUpdate ?: NSNull.null,@"cleanupSubmitted":@(sg_initialModeCleanupSubmitted),
        @"state":sg_initialModeState ?: NSNull.null };
}
static void rollbackUnpublishedSearchPlayOwner(NSString *attemptOwner,NSString *uri,NSDictionary *prior) {
    // Restore the exact previous owner only while this not-yet-submitted owner
    // remains current and unchanged. A reentrant bind/cleanup keeps its evidence.
    if(![attemptOwner isKindOfClass:NSString.class] || !attemptOwner.length ||
       [attemptOwner isEqual:searchPlaySnapshotValue(prior,@"owner")] ||
       ![sg_initialModeOwner isEqual:attemptOwner] || sg_initialModeSession ||
       sg_initialModeCleanupSubmitted || ![sg_initialModeState isEqual:@"awaiting-context-echo"] || !sg_initialModeContext ||
       ![SGURIString(sg_initialModeContext.URI)isEqual:uri] ||
       ![sg_initialModeContext.metadata[SGInitialModeOwnerKey]isEqual:attemptOwner])return;
    sg_initialModeContext=searchPlaySnapshotValue(prior,@"context");
    sg_initialModeOwner=searchPlaySnapshotValue(prior,@"owner");
    sg_initialModeSession=searchPlaySnapshotValue(prior,@"session");
    sg_initialModeTracksBaseline=searchPlaySnapshotValue(prior,@"tracksBaseline");
    sg_initialModeProviderFlagsBaseline=searchPlaySnapshotValue(prior,@"providerFlagsBaseline");
    sg_initialModeSubmittedAt=[prior[@"submittedAt"]doubleValue];
    sg_initialModeContextMayBeStale=[prior[@"contextMayBeStale"]boolValue];
    sg_initialModeRestorationMetadata=searchPlaySnapshotValue(prior,@"restorationMetadata");
    sg_initialModeUpdate=searchPlaySnapshotValue(prior,@"update");
    sg_initialModeCleanupSubmitted=[prior[@"cleanupSubmitted"]boolValue];
    sg_initialModeState=searchPlaySnapshotValue(prior,@"state");
}
static BOOL rawPlayContextSupportsPreparation(SGAutoDJContextKind kind) {
    return kind==SGAutoDJContextTrack || SGAutoDJContextIsCatalogue(kind);
}
static NSData *preparedSearchPlayPayload(NSString *service, NSString *method, NSData *payload) {
    if(!NSThread.isMainThread || !sg_supported ||
       ![service isEqual:@"spotify.playlist_esperanto.proto.PlaylistPlayService"] ||
       ![method isEqual:@"Play"] || ![payload isKindOfClass:NSData.class] ||
       !payload.length || payload.length>1024*1024)return payload;
    NSUInteger budget=4096;SGRawPlayWire reader={payload.bytes,payload.length,0,NO,&budget};
    SGRawPlayField field;NSData *contextBytes=nil;NSRange contextRange=NSMakeRange(0,0);
    while(reader.position<reader.length){
        NSUInteger start=reader.position;
        if(!rawPlayNext(&reader,&field))return payload;
        if(field.number==2){
            if(contextBytes || field.wire!=2)return payload;
            contextBytes=[NSData dataWithBytes:field.bytes length:field.length];
            contextRange=NSMakeRange(start,reader.position-start);
        }
    }
    if(reader.bad || !contextBytes)return payload;
    NSString *attemptOwner=nil,*attemptURI=nil;NSDictionary *priorOwnerState=searchPlayOwnerSnapshot();
    @try {
        id native=[objc_getClass("ESPContext") parseFromData:contextBytes error:NULL];
        NSString *uri=[native valueForKey:@"uri"];
        attemptURI=[uri copy];
        NSDictionary *metadata=SGAutoDJInitialModeNormalizedMetadata([native valueForKey:@"metadata"]);
        // A context with any existing owner marker is not an unowned Search seed.
        if(!metadata || metadata[SGInitialModeOwnerKey]!=nil)return payload;
        BOOL enabled=SGFlag(SGKeyAutoMix,NO)&&SGAutoMixCurrentStyle()==SGAutoMixBeatMatched;
        SGAutoDJContextKind kind=SGAutoDJContextKindForURI(uri);
        if(!rawPlayContextSupportsPreparation(kind))return payload;
        // PlaylistPlayService carries album and playlist row selection outside
        // Context. Leave that selection with Spotify and prepare only metadata.
        BOOL trackContext=kind==SGAutoDJContextTrack;
        if(!SGAutoDJInitialModePolicyAdmits(enabled,SGAccountSignedIn(),uri,trackContext?uri:nil,
               metadata,trackContext?SGAutoDJInitialPlayDefaultTrack:SGAutoDJInitialPlayDefaultContext))return payload;
        // Only the original command knows its materialized queue. OFF must use
        // the fresh-command restoration, never replay this ownership holder.
        SPTPlayerContext *holder=[objc_getClass("SPTPlayerContext") contextWithTracks:@[]];
        holder.URI=[NSURL URLWithString:uri];holder.metadata=metadata;
        SPTPlayerContext *prepared=preparedPlayContext(holder,nil);
        attemptOwner=[sg_initialModeOwner copy];
        if(![prepared.metadata[SGInitialModeOwnerKey]isKindOfClass:NSString.class] ||
           ![prepared.metadata[SGInitialModeOwnerKey]isEqual:attemptOwner] ||
           ![attemptOwner isKindOfClass:NSString.class] || !attemptOwner.length ||
           ![sg_initialModeContext.URI isKindOfClass:NSURL.class] ||
           ![SGURIString(sg_initialModeContext.URI)isEqual:uri]){
            rollbackUnpublishedSearchPlayOwner(attemptOwner,uri,priorOwnerState);return payload;
        }
        NSString *seedStatus=nil,*verifiedUID=nil;
        if (SGAutoDJPortableHost() && trackContext && [prepared.metadata[@"automix.mode_on_tracks"] isEqual:@"true"]) {
            seedStatus=prepareSearchSeed(native,uri);

            if ([seedStatus isEqual:@"invalid"]) {
                native=[objc_getClass("ESPContext") parseFromData:contextBytes error:NULL];
                if (!native) { rollbackUnpublishedSearchPlayOwner(attemptOwner,uri,priorOwnerState); return payload; }
            }
        }
        [native setValue:prepared.metadata forKey:@"metadata"];
        NSData *encoded=[native data];
        if(!encoded.length || encoded.length>1024*1024){rollbackUnpublishedSearchPlayOwner(attemptOwner,uri,priorOwnerState);return payload;}
        if (SGAutoDJPortableHost() && trackContext) {
            id decoded=[objc_getClass("ESPContext") parseFromData:encoded error:NULL];
            if ([seedStatus isEqual:@"uri-seed"]) {
                NSArray *pages=[decoded valueForKey:@"pagesArray"];
                NSArray *items=[pages.firstObject valueForKey:@"tracksArray"];
                id item=items.firstObject;
                verifiedUID=[[item valueForKey:@"uid"] copy];
                id sentPage=[[native valueForKey:@"pagesArray"] firstObject];
                id sentItem=[[sentPage valueForKey:@"tracksArray"] firstObject];
                if (verifiedUID.length!=32 || ![verifiedUID isEqual:[sentItem valueForKey:@"uid"]] || ([decoded respondsToSelector:NSSelectorFromString(@"url")] && [[decoded valueForKey:@"url"] length]) || pages.count!=1 || items.count!=1 || ![[item valueForKey:@"uri"] isEqual:uri] ||
                    ![[item valueForKey:@"metadata"][@"automix.mode"] isEqual:@"auto"]) {
                    SGAutoDJReportStage(@"seedMode",@"seed-roundtrip-failed");
                    rollbackUnpublishedSearchPlayOwner(attemptOwner,uri,priorOwnerState);
                    return payload;
                }
            }
            NSDictionary *sent=SGAutoDJInitialModeNormalizedMetadata([decoded valueForKey:@"metadata"]);
            if (![[decoded valueForKey:@"uri"] isEqual:uri] || ![sent isEqual:prepared.metadata]) {
                SGAutoDJReportStage(@"searchWire",@"readback-mismatch");
                rollbackUnpublishedSearchPlayOwner(attemptOwner,uri,priorOwnerState);
                return payload;
            }
            SGAutoDJReportStage(@"searchWire",sent[@"automix.mode_on_tracks"]?@"track-opt-in":@"context-auto");
            rememberSearchPlayback();
            sg_seedOccurrence=verifiedUID;
            if (seedStatus) { sg_searchSentAt=NSProcessInfo.processInfo.systemUptime; SGAutoDJReportStage(@"seedMode",seedStatus); }
        }
        NSMutableData *result=[NSMutableData new];
        [result appendData:[payload subdataWithRange:NSMakeRange(0,contextRange.location)]];
        searchPlayVarint(result,18);searchPlayVarint(result,encoded.length);[result appendData:encoded];
        NSUInteger end=NSMaxRange(contextRange);
        [result appendData:[payload subdataWithRange:NSMakeRange(end,payload.length-end)]];
        sg_initialModeContextMayBeStale=YES;
        return result;
    } @catch(NSException *exception) {
        if(!attemptOwner && ![sg_initialModeOwner isEqual:searchPlaySnapshotValue(priorOwnerState,@"owner")])
            attemptOwner=[sg_initialModeOwner copy];
        rollbackUnpublishedSearchPlayOwner(attemptOwner,attemptURI,priorOwnerState);
        return payload;
    }
}

// Search, album and playlist Play may bypass the public playContext hook.
// Admit only the exact Play service/method and a supported bounded Context;
// this boundary never matches SetQueue or context metadata writes.
static BOOL isVerifiedRawSearchPlay(NSString *service,NSString *method,NSData *payload) {
    if(![service isEqual:@"spotify.playlist_esperanto.proto.PlaylistPlayService"]||
       ![method isEqual:@"Play"]||![payload isKindOfClass:NSData.class]||!payload.length||payload.length>1024*1024)return NO;
    NSUInteger budget=4096;SGRawPlayWire reader={payload.bytes,payload.length,0,NO,&budget};
    SGRawPlayField field;NSData *contextBytes=nil;
    while(reader.position<reader.length){
        if(!rawPlayNext(&reader,&field))return NO;
        if(field.number==2){if(contextBytes||field.wire!=2)return NO;contextBytes=[NSData dataWithBytes:field.bytes length:field.length];}
    }
    if(reader.bad||!contextBytes)return NO;
    @try { id native=[objc_getClass("ESPContext") parseFromData:contextBytes error:NULL];
        return rawPlayContextSupportsPreparation(SGAutoDJContextKindForURI([native valueForKey:@"uri"]));
    } @catch(NSException *exception) { return NO; }
}

static void restoreHeldParentContext(SPTPlayerState *state, NSString *uri, NSString *session) {
    if(!NSThread.isMainThread || sg_currentRefreshReaderGeneration==UINT64_MAX ||
       !state.isPlaying || state.isPaused || state.isLoading ||
       !SGPlayerMusicOutput() || !SGPlayerSpeedAllowed() || SGHidden(SGKeyLossless))return;
    NSDictionary *native=SGAutoDJNativeContextStatus();
    if([native[@"ownedTrackSlots"]unsignedIntegerValue] || [native[@"pending"]boolValue])return;
    NSString *currentURI = SGURIString(state.track.URI), *currentUID = state.track.UID;
    NSString *playbackID = state.playbackId, *owner = sg_initialModeOwner;
    uint64_t epoch = SGAutoDJControlEpochRead();
    NSDictionary *metadata = SGAutoDJInitialModeNormalizedMetadata(state.contextMetadata);
    if (!uri.length || !session.length || !currentURI.length || !currentUID.length ||
        !playbackID.length || !owner.length || !epoch) return;
    NSDictionary *restored = SGAutoDJInitialModeRestorationMetadataWithProviderFlags(metadata, owner,
        sg_initialModeTracksBaseline, sg_initialModeProviderFlagsBaseline);
    if(!restored)return;
    NSArray *binding = @[owner, session, uri, playbackID, currentURI, currentUID, @(epoch)];
    if([binding isEqual:sg_heldParentCleanupBinding])return;

    NSDictionary *absent = @{@"present":@NO, @"value":NSNull.null};
    NSDictionary *baselines = @{@"automix.mode":absent, SGInitialModeOwnerKey:absent,
        @"automix.mode_on_tracks":sg_initialModeTracksBaseline,
        @"automix.queue":sg_initialModeProviderFlagsBaseline[@"automix.queue"],
        @"automix.autoplay":sg_initialModeProviderFlagsBaseline[@"automix.autoplay"]};
    NSMutableArray *rows = [NSMutableArray arrayWithCapacity:baselines.count];
    for (NSString *key in baselines) {
        NSString *ownedValue = [key isEqual:SGInitialModeOwnerKey] ? owner :
            ([key isEqual:@"automix.mode"] ? @"auto" : @"true");
        NSDictionary *baseline = baselines[key];
        [rows addObject:@{@"key":key, @"present":baseline[@"present"],
            @"value":baseline[@"value"], @"ownedValue":ownedValue}];
    }
    NSDictionary *request = @{@"version":@1, @"action":@"invoke", @"controlOff":@YES,
        @"controlRevision":@(epoch), @"sessionID":session, @"contextURI":uri,
        @"currentURI":currentURI, @"currentUID":currentUID, @"owner":owner,
        @"expectedParentMetadata":metadata, @"baselines":[rows copy]};
    NSDictionary *reader = @{@"sessionID":session, @"contextURI":uri, @"trackURI":currentURI,
        @"trackUID":currentUID, @"controlEpoch":@(epoch), @"generation":@(++sg_currentRefreshReaderGeneration),
        @"deadlineUptime":@(NSProcessInfo.processInfo.systemUptime+1.0), @"cleanupCurrentIdentityFallback":@YES};
    sg_heldParentCleanupBinding=binding;
    sg_initialModeRestorationMetadata=restored;
    sg_initialModeCleanupSubmitted=YES;
    sg_initialModeSubmittedAt=NSProcessInfo.processInfo.systemUptime;
    sg_initialModeState=@"awaiting-held-context-restoration-echo";
#if SG_DRIVER
    sg_parentCleanupProbeResult=@{@"reason":@"held-parent-cleanup-invoke-pending"};
#endif
    SGAutoDJCachedContextReaderPerform(reader, ^NSDictionary *(uintptr_t wrapper, uintptr_t heldSession) {
        return SGAutoDJParentContextCleanupRunHeldCore(wrapper, heldSession, request);
    }, ^(NSDictionary *reply) {
        if(![sg_heldParentCleanupBinding isEqual:binding])return;
        NSDictionary *core=reply[@"heldCoreWork"];
#if SG_DRIVER
        sg_parentCleanupProbeResult=core?:@{@"reason":reply[@"reason"]?:@"held-reader-unavailable"};
#endif
        // Only a subsequent same-session state echo completes cleanup. A
        // proven refusal can make way for a genuine native update or retry
        // on the next occurrence. Never retry an admitted unknown outcome.
        BOOL refused=core ? [core[@"invocationKnown"]isEqual:@YES] && [core[@"invoked"]isEqual:@NO] :
            [reply[@"available"]isEqual:@NO] && ![reply[@"heldCoreWorkAdmitted"]boolValue] && ![reply[@"acceptanceUnknown"]boolValue];
        if(refused && [sg_initialModeOwner isEqual:owner] && SGAutoDJControlEpochRead()==epoch){
            sg_initialModeCleanupSubmitted=NO;
            sg_initialModeState=@"held-context-restoration-refused";
        }
    });
}

// updateWithContext: is Spotify's ESPUpdateContextRequest boundary, distinct
// from PreparePlay. Completion is accepted only from a later context-state echo.
static void outgoingTrackInfoCleanupTick(void) {
    static BOOL pending;
    static double nextReadAt;
    const double now=NSProcessInfo.processInfo.systemUptime;
    if(pending || now<nextReadAt || sg_currentRefreshReaderGeneration==UINT64_MAX) return;
    SPTPlayerState *state=SGPlayerState();
    NSString *context=SGURIString(state.contextURI),*session=state.sessionID;
    NSString *uri=SGURIString(state.track.URI),*uid=state.track.UID;
    const uint64_t revision=SGAutoDJControlEpochRead();
    if (!context.length || !session.length || !uri.length || !uid.length ||
        !SGAutoDJOutgoingTransitionNeedsCleanup(revision,uri.UTF8String,uid.UTF8String)) return;
    NSDictionary *reader=@{@"sessionID":session,@"contextURI":context,@"trackURI":uri,
        @"trackUID":uid,@"controlEpoch":@(revision),@"generation":@(++sg_currentRefreshReaderGeneration),
        @"deadlineUptime":@(now+1),@"cleanupCurrentIdentityFallback":@YES};
    pending=YES;
    nextReadAt=now+.8;
    SGAutoDJCachedContextReaderPerform(reader,^NSDictionary *(uintptr_t wrapper,uintptr_t heldSession){
        (void)wrapper; (void)heldSession;
        return SGAutoDJOutgoingTransitionRestore(revision,uri.UTF8String,uid.UTF8String);
    },^(__unused NSDictionary *reply){
        pending=NO;
    });
}

static void initialModeCleanupTick(void) {
    outgoingTrackInfoCleanupTick();
    if(!sg_initialModeOwner || !sg_initialModeContext)return;
    SPTPlayerState *state=SGPlayerState();
    NSDictionary *metadata=state.contextMetadata;
    if(![metadata isKindOfClass:NSDictionary.class])return;
    NSString *uri=SGURIString(state.contextURI),*session=state.sessionID;
    BOOL sameURI=[uri isEqual:SGURIString(sg_initialModeContext.URI)];
    BOOL marker=[metadata[SGInitialModeOwnerKey] isEqual:sg_initialModeOwner];
    if (sameURI && SGAutoDJPortableHost() && [uri hasPrefix:@"spotify:album:"])
        SGAutoDJReportStage(@"albumState",[NSString stringWithFormat:@"owner=%d auto=%d tracks=%d current=%d next=%d",marker,
            [metadata[@"automix.mode"] isEqual:@"auto"],[metadata[@"automix.mode_on_tracks"] isEqual:@"true"],
            [state.track.metadata[@"automix.mode"] isEqual:@"auto"],[((SPTPlayerTrack *)state.future.firstObject).metadata[@"automix.mode"] isEqual:@"auto"]]);
    if (sameURI && SGAutoDJPortableHost() && [uri hasPrefix:@"spotify:track:"]) {
        NSString *flags=[NSString stringWithFormat:@"owner=%d auto=%d tracks=%d autoplay=%d",
            marker,[metadata[@"automix.mode"] isEqual:@"auto"],
            [metadata[@"automix.mode_on_tracks"] isEqual:@"true"],
            [metadata[@"automix.autoplay"] isEqual:@"true"]];
        SGAutoDJReportStage(@"contextReadback",flags);
    }
    if (SGAutoDJPortableHost() && sameURI && session.length &&
        [uri hasPrefix:@"spotify:track:"] && [uri isEqual:SGURIString(state.track.URI)] &&
        ![sg_refreshOwner isEqual:sg_initialModeOwner]) {
        if (sg_priorSearchPlayback.length && [sg_priorSearchPlayback isEqual:text(state.playbackId)]) {
            SGAutoDJReportStage(@"binding924",@"waiting-for-new-playback");
            return;
        }
        sg_refreshOwner=[sg_initialModeOwner copy];
        sg_refreshSession=[session copy];
        SGAutoDJReportStage(@"boundFlags",[NSString stringWithFormat:@"owner=%d auto=%d tracks=%d",marker,[metadata[@"automix.mode"] isEqual:@"auto"],[metadata[@"automix.mode_on_tracks"] isEqual:@"true"]]);
        SGAutoDJReportStage(@"contextRefresh",@"session-bound");
    }
    if(!sg_initialModeSession){
        if(!sameURI || !marker || !session.length)return;
        sg_initialModeSession=[session copy];sg_initialModeState=@"owned";
    }
    if(!sameURI || ![session isEqual:sg_initialModeSession]){
        sg_initialModeState=@"context-ended";
        sg_initialModeContext=nil;sg_initialModeOwner=nil;sg_initialModeUpdate=nil;return;
    }
    if(!marker){
        BOOL restored=sg_initialModeCleanupSubmitted &&
            SGAutoDJInitialModeRestorationEchoMatches(metadata,sg_initialModeRestorationMetadata);
        BOOL providerFlagRelinquished=restored && SGAutoDJInitialModeProviderFlagsRelinquished(
            metadata,sg_initialModeRestorationMetadata,sg_initialModeProviderFlagsBaseline);
        sg_initialModeState=restored ?
            (providerFlagRelinquished ? @"restored-provider-flag-relinquished" : @"restored") : @"ownership-relinquished";
        sg_initialModeContext=nil;sg_initialModeOwner=nil;sg_initialModeUpdate=nil;return;
    }
    if(![metadata[@"automix.mode"] isEqual:@"auto"]){
        // An external writer changed the mode: never overwrite it.
        sg_initialModeState=@"external-mode-preserved";return;
    }
    if(SGAutoDJInitialModeTrackContextNeedsFreshCopy(uri,SGURIString(state.track.URI),state.future,state.reverse))
        sg_initialModeContextMayBeStale=YES;
    if(SGFlag(SGKeyAutoMix,NO))return;
    if(sg_initialModeCleanupSubmitted){
        if(NSProcessInfo.processInfo.systemUptime-sg_initialModeSubmittedAt>5)
            sg_initialModeState=@"restoration-outcome-unknown-awaiting-echo";
        return; // Never blindly replay an update whose application is unknown.
    }
    if([sg_streaming hasOwnedRecipeOrModeLease]){
        sg_initialModeState=@"waiting-track-cleanup";return;
    }
    if(sg_initialModeContextMayBeStale){
        sg_initialModeState=SGAutoDJContextKindForURI(uri)==SGAutoDJContextTrack ?
            @"track-context-full-copy-queue-binding-unverified" : @"context-changed-awaiting-authoritative-copy";
        if(SGAutoDJContextKindForURI(uri)==SGAutoDJContextTrack)
            restoreHeldParentContext(state,uri,session);
        return;
    }
    id player=SGPlayer();SEL update=NSSelectorFromString(@"updateWithContext:");
    if(![player isKindOfClass:objc_getClass("SPTEsperantoPlayer")] || ![player respondsToSelector:update])return;
    SPTPlayerContext *restored=[sg_initialModeContext copy];
    NSDictionary *fresh=SGAutoDJInitialModeRestorationMetadataWithProviderFlags(metadata,
        sg_initialModeOwner,sg_initialModeTracksBaseline,sg_initialModeProviderFlagsBaseline);
    if(!fresh){sg_initialModeState=@"owned-context-metadata-not-restorable";return;}
    restored.metadata=fresh;sg_initialModeRestorationMetadata=fresh;
    sg_initialModeCleanupSubmitted=YES;sg_initialModeSubmittedAt=NSProcessInfo.processInfo.systemUptime;sg_initialModeState=@"awaiting-restoration-echo";
    sg_initialModeUpdate=((id(*)(id,SEL,id))objc_msgSend)(player,update,restored);
}

// An existing caller's UpdateContext command is not a saved Play replay.
// When OFF, strip only our still-owned flags from THAT incoming object, keeping
// every page/restriction/order decision the caller was already going to send.
// No extra native call, guessed getter or second context update is introduced.
// If no such command arrives, stale full-context cleanup remains deferred.
static id forwardedInitialModeCleanup(id player,id context) {
    if(!NSThread.isMainThread || SGFlag(SGKeyAutoMix,NO) || !sg_streaming ||
       !sg_initialModeOwner || !sg_initialModeSession || sg_initialModeCleanupSubmitted ||
       player!=SGPlayer() || ![context isMemberOfClass:objc_getClass("SPTPlayerContext")] ||
       [sg_streaming hasOwnedRecipeOrModeLease])return context;
    SPTPlayerState *state=SGPlayerState();
    NSDictionary *live=SGAutoDJInitialModeNormalizedMetadata(state.contextMetadata);
    NSString *uri=SGURIString(((SPTPlayerContext *)context).URI);
    if(!live || ![state.sessionID isEqual:sg_initialModeSession] ||
       ![SGURIString(state.contextURI)isEqual:uri] ||
       ![SGURIString(sg_initialModeContext.URI)isEqual:uri] ||
       ![live[SGInitialModeOwnerKey]isEqual:sg_initialModeOwner] ||
       ![live[@"automix.mode"]isEqual:@"auto"])return context;
    NSDictionary *restored=SGAutoDJInitialModeRestorationMetadataWithProviderFlags(
        ((SPTPlayerContext *)context).metadata,sg_initialModeOwner,sg_initialModeTracksBaseline,
        sg_initialModeProviderFlagsBaseline);
    if(!restored)return context;
    SPTPlayerContext *copy=[context copy];copy.metadata=restored;
    sg_initialModeRestorationMetadata=restored;sg_initialModeCleanupSubmitted=YES;
    sg_initialModeSubmittedAt=NSProcessInfo.processInfo.systemUptime;
    sg_initialModeState=@"awaiting-forwarded-restoration-echo";
    // Only a subsequent same-session state echo can retire this ownership.
    return copy;
}

// Preserve the original Play opt-in across an app-authored refresh of the
// same Search seed. Only update the context metadata in the native request.
static NSData *rejectedSearchRefresh(NSData *payload, NSString *reason) {
    SGAutoDJReportStage(@"refreshRejected",reason);
    return payload;
}

static NSData *searchContextRefresh(NSString *service, NSString *method, NSData *payload) {
    if (![method isEqual:@"UpdateContext"] ||
        ![service isEqual:@"spotify.player.esperanto.proto.ContextPlayer"]) return payload;
    if (!NSThread.isMainThread) {
        SGAutoDJReportStage(@"refreshInput",@"off-main");
        return payload;
    }
    if (!SGAutoDJPortableHost()) return payload;
    SGAutoDJReportStage(@"refreshInput",@"received");
    if (!sg_supported || !sg_initialModeOwner.length || sg_initialModeCleanupSubmitted)
        return rejectedSearchRefresh(payload,@"inactive-owner");
    if (!SGFlag(SGKeyAutoMix,NO) || !SGAccountSignedIn() || !atomic_load(&sg_wanted))
        return rejectedSearchRefresh(payload,@"settings-or-account");
    if (sg_queueEditPending) return rejectedSearchRefresh(payload,@"queue-edit");
    if (![payload isKindOfClass:NSData.class] || payload.length>1024*1024)
        return rejectedSearchRefresh(payload,@"invalid-payload");

    SPTPlayerState *state=SGPlayerState();
    NSString *uri=SGURIString(state.contextURI);
    NSString *session=text(state.sessionID);
    NSDictionary *owned=sg_initialModeContext.metadata;
    if (![uri hasPrefix:@"spotify:track:"] || ![uri isEqual:SGURIString(state.track.URI)] ||
        ![uri isEqual:SGURIString(sg_initialModeContext.URI)] || !session.length ||
        ([sg_refreshOwner isEqual:sg_initialModeOwner] && ![session isEqual:sg_refreshSession]) ||
        (sg_initialModeSession && ![session isEqual:sg_initialModeSession]) ||
        ![owned[SGInitialModeOwnerKey] isEqual:sg_initialModeOwner] ||
        ![owned[@"automix.mode"] isEqual:@"auto"] ||
        !SGAutoDJInitialModeMetadataAllowsPreparation(state.contextMetadata ?: @{})) return rejectedSearchRefresh(payload,@"live-context-or-owner");
    SGAutoDJUpdateContextWire wire={0};
    BOOL parsed=SGAutoDJUpdateContextParse(payload.bytes,payload.length,&wire);
    BOOL matched=parsed && SGAutoDJUpdateContextSessionMatches(payload.bytes,&wire,(const uint8_t *)session.UTF8String,
            [session lengthOfBytesUsingEncoding:NSUTF8StringEncoding]);
    if (NSThread.currentThread.threadDictionary[@"sg.autodj.internal-context-rebind"]) {
        // The typed rebind already owns its flags. Do not treat it as an app-authored refresh.
        BOOL readable=parsed || SGAutoDJInspectUpdateContext(payload.bytes,payload.length,&wire);
        SGAutoDJReportStage(@"rebindEnvelope",!readable ? @"unsupported-envelope" : !parsed ? @"session-omitted" : matched ? @"matched" : @"different-session");
        if (readable) {
            @try {
                NSData *body=[payload subdataWithRange:NSMakeRange(wire.contextOffset,wire.contextLength)];
                id context=[objc_getClass("ESPContext") parseFromData:body error:NULL];
                NSArray *pages=[context valueForKey:@"pagesArray"];
                NSArray *items=[pages.firstObject valueForKey:@"tracksArray"];
                id item=items.firstObject;
                NSDictionary *map=[item valueForKey:@"metadata"];
                SGAutoDJReportStage(@"rebindRow",[NSString stringWithFormat:@"context=%d uid=%d recipe=%d auto=%d",
                    [[context valueForKey:@"uri"] isEqual:uri],[[item valueForKey:@"uid"] isEqual:state.track.UID],
                    [map[@"automix.auto_transition_recipe"] length]>0,[map[@"automix.mode"] isEqual:@"auto"]]);
                NSDictionary *intent=NSThread.currentThread.threadDictionary[@"sg.autodj.internal-context-rebind"];
                if (!parsed && pages.count==1 && items.count==1 && [intent isKindOfClass:NSDictionary.class] &&
                    [session isEqual:sg_refreshSession] && [session isEqual:intent[@"session"]] &&
                    [text(state.playbackId) isEqual:intent[@"playback"]] &&
                    [state.track.UID isEqual:intent[@"uid"]] && [[item valueForKey:@"uid"] isEqual:state.track.UID] &&
                    [[item valueForKey:@"uri"] isEqual:uri] && [[context valueForKey:@"uri"] isEqual:uri] &&
                    [map[@"automix.auto_transition_recipe"] isEqual:intent[@"recipe"]] && [map[@"automix.mode"] isEqual:@"auto"]) {
                    NSData *identifier=[session dataUsingEncoding:NSUTF8StringEncoding];
                    NSMutableData *out=[NSMutableData dataWithLength:payload.length+4099];
                    size_t n=SGAutoDJBindPlaybackContext(payload.bytes,payload.length,identifier.bytes,identifier.length,out.mutableBytes,out.length);
                    if (n) {
                        out.length=n;
                        SGAutoDJReportStage(@"rebindBinding",@"verified");
                        return [out copy];
                    }
                }
                SGAutoDJReportStage(@"rebindBinding",matched ? @"already-bound" : @"unchanged");
            } @catch(NSException *exception) { SGAutoDJReportStage(@"rebindRow",@"unreadable"); }
        }
        return payload;
    }
    if (!matched) return rejectedSearchRefresh(payload,parsed ? @"different-session" : @"unsupported-envelope");

    @try {
        NSData *bytes=[payload subdataWithRange:NSMakeRange(wire.contextOffset,wire.contextLength)];
        id cls=(id)objc_getClass("ESPContext");
        id context=[cls parseFromData:bytes error:NULL];
        NSDictionary *original=SGAutoDJInitialModeNormalizedMetadata([context valueForKey:@"metadata"]);
        if (!original || ![[context valueForKey:@"uri"] isEqual:uri] ||
            ![[context data] isEqual:bytes] || original[SGInitialModeOwnerKey] ||
            original[@"automix.mode"] || !SGAutoDJInitialModeMetadataAllowsPreparation(original)) return rejectedSearchRefresh(payload,@"metadata-or-existing-mode");
        for (NSString *key in @[@"automix.queue",@"automix.autoplay"]) {
            id baseline=sg_initialModeProviderFlagsBaseline[key][@"value"];
            if (![baseline isEqual:(original[key] ?: NSNull.null)]) return rejectedSearchRefresh(payload,@"provider-baseline");
        }
        if (![sg_initialModeTracksBaseline[@"value"] isEqual:(original[@"automix.mode_on_tracks"] ?: NSNull.null)]) return rejectedSearchRefresh(payload,@"track-baseline");
        NSMutableDictionary *updated=[original mutableCopy];
        for (NSString *key in @[@"automix.mode",@"automix.mode_on_tracks",@"automix.autoplay",@"automix.queue",SGInitialModeOwnerKey]) {
            if (!updated[key] && owned[key]) updated[key]=owned[key];
        }
        [context setValue:updated forKey:@"metadata"];
        NSData *encoded=[context data];
        id check=[cls parseFromData:encoded error:NULL];
        if (!encoded.length || ![[check valueForKey:@"metadata"] isEqual:updated]) return rejectedSearchRefresh(payload,@"readback");
        [check setValue:original forKey:@"metadata"];
        if (![[check data] isEqual:bytes]) return rejectedSearchRefresh(payload,@"roundtrip");
        NSMutableData *out=[[payload subdataWithRange:NSMakeRange(0,wire.contextFieldOffset)] mutableCopy];
        searchPlayVarint(out,18);
        searchPlayVarint(out,encoded.length);
        [out appendData:encoded];
        NSUInteger end=wire.contextOffset+wire.contextLength;
        [out appendData:[payload subdataWithRange:NSMakeRange(end,payload.length-end)]];
        if (out.length>1024*1024) return rejectedSearchRefresh(payload,@"size");
        // A matching native update can precede the first periodic state tick.
        sg_refreshOwner=[sg_initialModeOwner copy];
        sg_refreshSession=[session copy];
        SGAutoDJReportStage(@"contextRefresh",@"forwarded-auto");
        return out;
    } @catch (NSException *exception) {
        SGAutoDJReportStage(@"contextRefresh",@"original-preserved");
        return payload;
    }
}

// PlaylistPlayService can bypass updateWithContext:. Handle only a genuine
// outgoing ContextPlayer update. Keep its session, options and all unknown
// request fields byte for byte and never send a second native command.
static NSData *forwardedRawInitialModeCleanup(NSString *service,NSString *method,NSData *payload) {
    if(!NSThread.isMainThread||!sg_supported||SGFlag(SGKeyAutoMix,NO)||!sg_streaming||
       !sg_initialModeOwner||!sg_initialModeSession||sg_initialModeCleanupSubmitted||
       ![service isEqual:@"spotify.player.esperanto.proto.ContextPlayer"]||
       ![method isEqual:@"UpdateContext"]||![payload isKindOfClass:NSData.class]||
       [sg_streaming hasOwnedRecipeOrModeLease])return payload;

    SGAutoDJUpdateContextWire wire={0};
    if(!SGAutoDJUpdateContextParse(payload.bytes,payload.length,&wire))return payload;
    SPTPlayerState *state=SGPlayerState();
    NSString *session=text(state.sessionID),*uri=SGURIString(state.contextURI);
    NSString *playback=text(state.playbackId),*owner=[sg_initialModeOwner copy];
    uint64_t epoch=SGAutoDJControlEpochRead();
    if(!epoch||!playback.length||![session isEqual:sg_initialModeSession]||![uri isEqual:SGURIString(sg_initialModeContext.URI)]||
       ![state.contextMetadata[SGInitialModeOwnerKey]isEqual:sg_initialModeOwner]||
       ![state.contextMetadata[@"automix.mode"]isEqual:@"auto"]||
       !SGAutoDJUpdateContextSessionMatches(payload.bytes,&wire,(const uint8_t *)session.UTF8String,
           [session lengthOfBytesUsingEncoding:NSUTF8StringEncoding]))return payload;

    @try {
        NSData *bytes=[payload subdataWithRange:NSMakeRange(wire.contextOffset,wire.contextLength)];
        id contextClass=(id)objc_getClass("ESPContext");
        id native=[contextClass parseFromData:bytes error:NULL];
        NSDictionary *original=SGAutoDJInitialModeNormalizedMetadata([native valueForKey:@"metadata"]);
        if(![[native valueForKey:@"uri"]isEqual:uri]||![[native data]isEqual:bytes])return payload;
        NSDictionary *restored=SGAutoDJInitialModeRestorationMetadataWithProviderFlags(original,
            sg_initialModeOwner,sg_initialModeTracksBaseline,sg_initialModeProviderFlagsBaseline);
        if(!restored)return payload;
        [native setValue:restored forKey:@"metadata"];
        NSData *encoded=[native data];
        if(!encoded.length||encoded.length>1024u*1024u)return payload;
        id readback=[contextClass parseFromData:encoded error:NULL];
        if(![SGAutoDJInitialModeNormalizedMetadata([readback valueForKey:@"metadata"])isEqual:restored])return payload;
        [readback setValue:original forKey:@"metadata"];
        if(![[readback data]isEqual:bytes])return payload;

        NSMutableData *out=[NSMutableData new];
        [out appendData:[payload subdataWithRange:NSMakeRange(0,wire.contextFieldOffset)]];
        searchPlayVarint(out,18);
        searchPlayVarint(out,encoded.length);
        [out appendData:encoded];
        NSUInteger end=wire.contextOffset+wire.contextLength;
        [out appendData:[payload subdataWithRange:NSMakeRange(end,payload.length-end)]];
        if(out.length>1024u*1024u)return payload;

        SPTPlayerState *latest=SGPlayerState();
        if(SGAutoDJControlEpochRead()!=epoch||SGFlag(SGKeyAutoMix,NO)||
           ![sg_initialModeOwner isEqual:owner]||sg_initialModeCleanupSubmitted||
           [sg_streaming hasOwnedRecipeOrModeLease]||
           ![latest.sessionID isEqual:session]||![latest.playbackId isEqual:playback]||
           ![SGURIString(latest.contextURI)isEqual:uri]||
           ![latest.contextMetadata[SGInitialModeOwnerKey]isEqual:owner]||
           ![latest.contextMetadata[@"automix.mode"]isEqual:@"auto"])return payload;
        sg_initialModeRestorationMetadata=restored;
        sg_initialModeCleanupSubmitted=YES;
        sg_initialModeSubmittedAt=NSProcessInfo.processInfo.systemUptime;
        sg_initialModeState=@"awaiting-forwarded-wire-restoration-echo";
        return out;
    } @catch(__unused NSException *exception) {
        return payload;
    }
}

@interface SGAutoDJStateObserver : NSObject <SGPlayerStateObserver>
@end
@implementation SGAutoDJStateObserver
- (void)playerStateDidChange:(SPTPlayerState *)state { SGAutoDJStreamingRefresh(); }
- (void)playerStateDidReport:(SPTPlayerState *)state { SGAutoDJStreamingRefresh(); }
@end

static __weak id sg_stateClient;
static BOOL sg_clientReturnsLifetime;
static void observeSearchClient(id instance) {
    uint64_t generation=sg_transportGeneration;
    if (!SGAutoDJSessionCanBind(generation,generation,SGAccountSignedIn())) return;
    __weak id client=instance;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (client && SGAutoDJSessionCanBind(generation,sg_transportGeneration,SGAccountSignedIn())) {
            sg_stateClient=client; sg_clientSeenAt=NSProcessInfo.processInfo.systemUptime;
            SGAutoDJReportStage(@"stateClient",@"observed");
        }
    });
}
%group SGSearchPlayerClient
%hook ESPContextPlayerClientImpl
- (void)getState:(id)request onResponse:(id)response {
    observeSearchClient(self);
    %orig;
}
%end
%end
%group SGSearchPlayerSubscription
%hook SGSearchSubscriptionClient
- (id)getState:(id)request onResponse:(id)response {
    observeSearchClient(self);
    return %orig;
}
%end
%end

static NSData *albumPlayFlags(NSString *service, NSString *method, NSData *payload) {
    if (![service isEqual:@"spotify.player.esperanto.proto.ContextPlayer"] ||
        (![method isEqual:@"Play"] && ![method isEqual:@"PreparePlay"]) ||
        ![payload isKindOfClass:NSData.class] || !payload.length || payload.length>4*1024*1024 ||
        !SGAutoDJPortableHost()) return payload;
    @try {
        BOOL play=[method isEqual:@"Play"];
        id outer=[objc_getClass(play ? "ESPPlayRequest" : "ESPPreparePlayRequest") parseFromData:payload error:NULL];
        id req=play ? [outer valueForKey:@"preparePlayRequest"] : outer;
        id ctx=[req valueForKey:@"context"];
        NSString *uri=[ctx valueForKey:@"uri"];
        if (![uri hasPrefix:@"spotify:album:"]) { SGAutoDJReportStage(@"playEnvelope",@"other-or-empty"); return payload; }
        NSDictionary *m=SGAutoDJInitialModeNormalizedMetadata([ctx valueForKey:@"metadata"]);
        NSArray *pages=[ctx valueForKey:@"pagesArray"];
        NSUInteger count=0;
        for (id page in pages) count+=[[page valueForKey:@"tracksArray"] count];
        SGAutoDJReportStage(@"albumWire",[NSString stringWithFormat:@"%@ main=%d pages=%lu rows=%lu owner=%d auto=%d tracks=%d",method,
            NSThread.isMainThread,(unsigned long)pages.count,(unsigned long)count,m[SGInitialModeOwnerKey]!=nil,
            [m[@"automix.mode"] isEqual:@"auto"],[m[@"automix.mode_on_tracks"] isEqual:@"true"]]);
        return payload;
    } @catch (__unused NSException *e) { SGAutoDJReportStage(@"albumWire",@"unavailable"); return payload; }
}

%group SGAutoDJStreamHooks
%hook SPTEsperantoCosmosTransport
- (id)callSingle:(NSString *)service method:(NSString *)method payload:(NSData *)payload onResponse:(id)response {
    NSMutableDictionary *thread=NSThread.currentThread.threadDictionary;
    NSString *guard=@"sg.raw-search-play-control-boundary";
    BOOL owner=thread[guard]==nil;
    if(owner&&isVerifiedRawSearchPlay(service,method,payload)){
        thread[guard]=@YES;SGAutoDJStreamingCancelForTypedControl(@"play");
    }
    payload=albumPlayFlags(service,method,payload);
    payload=preparedSearchPlayPayload(service,method,payload);
    payload=searchContextRefresh(service,method,payload);
    payload=forwardedRawInitialModeCleanup(service,method,payload);
#if SG_DRIVER
    recordPlayTransport(service, method);
    inspectPreparePayload(service, method, payload);
    captureNaturalUpdateContext(service, method, payload);
#endif
    transportSeen(self, service, method);
    id result=nil;
    @try {
        result=%orig;
    }
    @finally { if(owner&&thread[guard])[thread removeObjectForKey:guard]; }
    return result;
}
%end
%hook SPTEsperantoTransportBridgeImpl
- (id)callSingle:(NSString *)service method:(NSString *)method payload:(NSData *)payload onResponse:(id)response {
    NSMutableDictionary *thread=NSThread.currentThread.threadDictionary;
    NSString *guard=@"sg.raw-search-play-control-boundary";
    BOOL owner=thread[guard]==nil;
    if(owner&&isVerifiedRawSearchPlay(service,method,payload)){
        thread[guard]=@YES;SGAutoDJStreamingCancelForTypedControl(@"play");
    }
    payload=albumPlayFlags(service,method,payload);
    payload=preparedSearchPlayPayload(service,method,payload);
    payload=searchContextRefresh(service,method,payload);
    payload=forwardedRawInitialModeCleanup(service,method,payload);
#if SG_DRIVER
    recordPlayTransport(service, method);
    inspectPreparePayload(service, method, payload);
    captureNaturalUpdateContext(service, method, payload);
#endif
    transportSeen(self, service, method);
    id result=nil;
    @try {
        result=%orig;
    }
    @finally { if(owner&&thread[guard])[thread removeObjectForKey:guard]; }
    return result;
}
%end
%hook SPTEsperantoPlayer
- (id)playContext:(id)context options:(id)options loggingParams:(id)logging origin:(id)origin {
    recordPlayBoundary(@"playContext:options:loggingParams:origin:",context,options);
    SGAutoDJStreamingCancelForTypedControl(@"play");
    // The already signature-checked public Play boundary covers callers which
    // do not pass executePlayCommand. Nested calls see explicit auto and do not
    // create a second owner or change Spotify's chosen order.
    id result=%orig(preparedPlayContext(context,options), options, logging, origin);
    dispatch_async(dispatch_get_main_queue(),^{SGAutoDJStreamingRefresh();});return result;
}
- (id)executePlayCommand:(id)context options:(id)options loggingParams:(id)logging origin:(id)origin {
    // Verified last Objective-C context boundary before ESPPreparePlayRequest conversion.
    // Covers callers that enter beneath the public playContext wrappers.
#if SG_DRIVER
    atomic_fetch_add(&sg_executeCalls, 1);
#endif
    recordPlayBoundary(@"executePlayCommand:options:loggingParams:origin:",context,options);
    return %orig(preparedPlayContext(context, options), options, logging, origin);
}
- (id)preparePlaybackOfContext:(id)context options:(id)options viewURI:(id)viewURI playOrigin:(id)origin {
    recordPlayBoundary(@"preparePlaybackOfContext:options:viewURI:playOrigin:",context,options);
    return %orig(preparedContext(context), options, viewURI, origin);
}
- (id)updateWithContext:(id)context {
    if (NSThread.currentThread.threadDictionary[@"sg.autodj.internal-context-rebind"]) {
        return %orig(context);
    }
    SGAutoDJReportStage(@"typedUpdate",NSThread.isMainThread ? @"main" : @"off-main");
#if SG_DRIVER
    observeDirectUpdateWithContext(context);
#endif
    id restored=forwardedInitialModeCleanup(self,context);
    if(restored!=context)return %orig(restored);
    if(NSThread.isMainThread && sg_initialModeOwner && !sg_initialModeCleanupSubmitted){
        if([context isMemberOfClass:objc_getClass("SPTPlayerContext")] &&
           [((SPTPlayerContext *)context).metadata[SGInitialModeOwnerKey] isEqual:sg_initialModeOwner]){
            sg_initialModeContext=[context copy];
            // Receiving an owned context object is not proof that its pages
            // still represent the live queue. Once stale, stay blocked until a
            // separately verified full-context/queue binding is available.
        }else sg_initialModeContextMayBeStale=YES;
    }
    return %orig(preparedContext(context));
}
- (id)seekTo:(double)position relative:(long long)relative options:(id)options creatorTimestampPositionMs:(double)creator {
    // Native slider commands can arrive off Main. Resolve them on the same
    // queue that owns the confirmed pair, before scheduling the refresh.
    dispatch_block_t handleSeek = ^{
        SPTPlayerState *state = SGPlayerState();
        [sg_streaming invalidateSourceClockForSeek];
        NSDictionary *ready = sg_presentedPair;
        double cue = [ready[@"startAms"] doubleValue] / 1000.;
        BOOL preserve = relative == 0 && ready && ![ready[@"observationOnly"] boolValue] &&
            mixPresentationEnvironmentMatches(state) && !sg_queueEditPending &&
            [text(state.playbackId) isEqual:ready[@"playbackID"]] &&
            [SGURIString(state.track.URI) isEqual:ready[@"uri"]] &&
            [text(state.track.UID) isEqual:ready[@"uid"]] &&
            mixPresentationFutureMatchesPair(state) && !sg_promotedPlaybackID &&
            !sg_mixBeganAt && !sg_nativeMixBeganAt && isfinite(cue) &&
            isfinite(position) && position >= 0 && position < cue;
        if (!preserve && relative==0 && !sg_queueEditPending && !sg_promotedPlaybackID &&
            !sg_mixBeganAt && !sg_nativeMixBeganAt && [sg_streaming canKeepPreparedPairForSeek:position])
            preserve=YES;
        BOOL keepWrite=relative==0 && !sg_queueEditPending && !sg_mixBeganAt &&
            !sg_nativeMixBeganAt && [sg_streaming canKeepSearchWriteForSeek:position];
        if (SGAutoDJPortableHost())
            SGAutoDJReportStage(@"seek",keepWrite ? @"kept-pending" : preserve ? @"kept-ready" : @"cancelled");
        if (sg_scheduledAtCue) {
            SGDJAccentStop();sg_scheduledAtCue=NO;sg_accentAttempted=NO;sg_overlapProfile=nil;sg_accentStyle=nil;
        }
        if (keepWrite) {
            if (sg_witnessPrimed) SGMixAudioWitnessStop();
            sg_witnessPrimed=NO;
            return;
        }
        if (preserve) {
            sg_readySeekUntil = NSProcessInfo.processInfo.systemUptime + 2.;
            sg_lastMixWitnessTicks=0;
            if (sg_witnessPrimed) SGMixAudioWitnessStop();
            sg_witnessPrimed = NO;
        } else {
            sg_handoffClock=(SGAutoDJIncomingClock){0};
            sg_outgoingTail=(SGAutoDJOutgoingTail){0};
            sg_visibleClockEnded=NO;
            if (!sg_queueEditPending && [sg_streaming settleAbsentWriteBeforeSeek])
                SGAutoDJReportStage(@"seekSettlement",@"released-unapplied");
            SGAutoDJStreamingCancelForTypedControl(@"seek");
        }
    };
    if (NSThread.isMainThread) handleSeek();
    else dispatch_async(dispatch_get_main_queue(), handleSeek);
    id result=%orig;
    dispatch_async(dispatch_get_main_queue(),^{SGAutoDJStreamingRefresh();});return result;
}
- (id)skipToNextTrackWithOptions:(id)options track:(id)track loggingParams:(id)logging {
    if (NSThread.isMainThread && sg_evidenceAt && !sg_votedSkip &&
        NSProcessInfo.processInfo.systemUptime-sg_evidenceAt<.8) {
        sg_votedSkip=YES;
        NSString *heard=heardMixStyle();
        if (heard.length && ![heard isEqual:@"Automatic"] && [SGDJStyles() containsObject:heard]) {
            SGDJVote(heard,-.65);
            SGDJRememberLength(mixPlanPlaybackSeconds(sg_presentedPair),-.12);
        }
    }
    SGAutoDJStreamingCancelForTypedControl(@"skip");id result=%orig;
    dispatch_async(dispatch_get_main_queue(),^{SGAutoDJStreamingRefresh();});return result;
}
- (id)skipToPreviousTrackWithOptions:(id)options track:(id)track loggingParams:(id)logging {
    SGAutoDJStreamingCancelForTypedControl(@"skip");id result=%orig;
    dispatch_async(dispatch_get_main_queue(),^{SGAutoDJStreamingRefresh();});return result;
}
- (id)pause:(id)options {
    dispatch_block_t prepare=^{
        NSDictionary *retained=pauseReadyPairBeforeOverlap(SGPlayerState());
        sg_pauseResumeRetainedPair=retained;
        sg_pauseObserved=NO;
        sg_pauseResumeRevalidationDeadline=0;
        if(retained){if(sg_witnessPrimed)SGMixAudioWitnessStop();sg_witnessPrimed=NO;}
        else SGAutoDJStreamingCancelForTypedControl(@"pause");
    };
    if(NSThread.isMainThread)prepare();else dispatch_async(dispatch_get_main_queue(),prepare);
    id result=%orig;
    dispatch_async(dispatch_get_main_queue(),^{SGAutoDJStreamingRefresh();});return result;
}
- (id)stop {
    SGAutoDJStreamingCancel();
    return %orig;
}
- (id)setQueue:(id)queue options:(id)options loggingParams:(id)logging {
    if(sg_initialModeOwner)sg_initialModeContextMayBeStale=YES;
    beginQueueEdit();
    id command=%orig;
    dispatch_async(dispatch_get_main_queue(),^{SGAutoDJStreamingRefresh();});
    return command;
}
- (id)setOptions:(id)options loggingParams:(id)logging {
    if(sg_initialModeOwner)sg_initialModeContextMayBeStale=YES;
    SGAutoDJStreamingCancel();
    return %orig;
}
%end
%end

// Gate every hook against the selected version and actual Objective-C encodings. Analysis constants
// and the native Context bridge separately verifies its exact main-image UUID, code and data layout.
static BOOL methodMatches(Class cls, NSString *selector, const char *result, NSArray<NSString *> *arguments) {
    Method method = class_getInstanceMethod(cls, NSSelectorFromString(selector));
    if (!method || method_getNumberOfArguments(method) != arguments.count + 2) return NO;
    char type[128]; method_getReturnType(method, type, sizeof type);
    if (strcmp(type, result)) return NO;
    for (NSUInteger i = 0; i < arguments.count; ++i) {
        method_getArgumentType(method, (unsigned)i + 2, type, sizeof type);
        const char *wanted = arguments[i].UTF8String;
        if (wanted[0] == '@') { if (type[0] != '@') return NO; }
        else if (strcmp(type, wanted)) return NO;
    }
    return YES;
}

static void detachSessionTransport(void) {
    // The ordered queue and queue witness retain the transport, even after
    // invalidate. Without detaching it, a new bridge of equal priority loses.
    [sg_queueWitness setTransport:nil];
    [sg_refreshQueue setTransport:nil];
    [sg_sourceDurationProbe setTransport:nil];
    [sg_streaming setTransport:nil];
    sg_transport=nil;
    sg_transportPriority=0;
    sg_stateClient=nil;
}

void SGAutoDJStreamingEndSession(void) {
    NSCAssert(NSThread.isMainThread, @"Account changes arrive on main");
    ++sg_transportGeneration;
    atomic_store(&sg_wanted, false);
    SGAutoDJStreamingCancel();
    SGAutoDJMenuEndSession();
    detachSessionTransport();
    sg_clientSeenAt=sg_searchSentAt=0;
    sg_badgeHandoffPair=nil;
    sg_badgeHandoffPlaybackID=nil;
    sg_replayPair=sg_replayFeedback=nil;
    sg_replayRoute=sg_restartRoute=nil;
    sg_replayUntil=sg_restartUntil=0;
    sg_restartPlayback=sg_restartUID=sg_restartURI=nil;
    sg_hasObservedPlaybackState=NO;
    sg_lastObservedPlaybackOccurrence=nil;
    ++sg_cachedContextPolicyGeneration;
    scheduleCachedContextPolicyRead(nil);
    sg_cachedContextPolicyStatus=nil;
    sg_initialModeContext=nil;
    sg_initialModeOwner=sg_initialModeSession=sg_seedOccurrence=sg_priorSearchPlayback=nil;
    sg_refreshOwner=sg_refreshSession=nil;
    sg_initialModeUpdate=nil;
    sg_initialModeTracksBaseline=sg_initialModeProviderFlagsBaseline=sg_initialModeRestorationMetadata=nil;
    sg_initialModeCleanupSubmitted=sg_initialModeContextMayBeStale=NO;
    sg_initialModeState=@"idle";
    sg_heldParentCleanupBinding=nil;
    // Operations owned by the former session cannot be replayed or restored
    // into this one. Replace the coordinator, keeping one observer and timer.
    if (sg_installCoordinator) sg_installCoordinator();
}

// Only the validated image may use direct controller bindings. Other tested
// hosts share the queue, recipe, acknowledgement and presentation runtime.
%ctor {
    [NSUserDefaults.standardUserDefaults removeObjectForKey:SGDJStyleKey];
    BOOL direct=SGAutoDJNativeContextRecognizesImage();
    if (!direct && !SGAutoDJPortableHost()) return;
    Class player = objc_getClass("SPTEsperantoPlayer");
    BOOL valid = YES;
    for (NSString *name in @[@"SPTEsperantoCosmosTransport", @"SPTEsperantoTransportBridgeImpl"])
        valid &= methodMatches(objc_getClass(name.UTF8String), @"callSingle:method:payload:onResponse:", @encode(id), @[@"@",@"@",@"@",@"@"]);
    for (NSString *name in @[@"playContext:options:loggingParams:origin:", @"executePlayCommand:options:loggingParams:origin:", @"preparePlaybackOfContext:options:viewURI:playOrigin:"])
        valid &= methodMatches(player, name, @encode(id), @[@"@",@"@",@"@",@"@"]);
    for (NSString *name in @[@"skipToNextTrackWithOptions:track:loggingParams:", @"skipToPreviousTrackWithOptions:track:loggingParams:", @"setQueue:options:loggingParams:"])
        valid &= methodMatches(player, name, @encode(id), @[@"@",@"@",@"@"]);
    valid &= methodMatches(player, @"seekTo:relative:options:creatorTimestampPositionMs:", @encode(id), @[@(@encode(double)),@(@encode(long long)),@"@",@(@encode(double))]);
    valid &= methodMatches(player, @"setOptions:loggingParams:", @encode(id), @[@"@",@"@"]);
    for (NSString *name in @[@"updateWithContext:", @"pause:"]) valid &= methodMatches(player, name, @encode(id), @[@"@"]);
    valid &= methodMatches(player, @"stop", @encode(id), @[]);
    valid &= methodMatches(player, @"skipToNextTrackWithOptions:", @encode(id), @[@"@"]);
    for (NSString *name in @[@"sessionID", @"playbackId", @"contextMetadata"])
        valid &= methodMatches(objc_getClass("SPTPlayerState"), name, @encode(id), @[]);
    valid &= methodMatches(objc_getClass("SPTPlayerTrack"), @"UID", @encode(id), @[]);
    valid &= methodMatches(objc_getClass("SPTPlayOptions"), @"skipTo", @encode(id), @[]);
    for (NSString *name in @[@"trackUri", @"trackUid", @"trackIndex", @"pageUrl", @"pageIndex"])
        valid &= methodMatches(objc_getClass("SPTSkipToTrack"), name, @encode(id), @[]);
    valid &= methodMatches(objc_getClass("SPTPlayerContext"), @"metadata", @encode(id), @[]);
    valid &= methodMatches(objc_getClass("SPTPlayerContext"), @"setMetadata:", @encode(void), @[@"@"]);
    if (!valid) { SGAutoDJReportStage(@"runtime",@"signature mismatch"); SGLog(@"autodj: native transport/control signatures differ; recipe adapter inactive"); return; }
    if (!direct) {
        Class client=objc_getClass("ESPContextPlayerClientImpl");
        BOOL read=methodMatches(client,@"getState:onResponse:",@encode(void),@[@"@",@"@"]);
        BOOL write=methodMatches(client,@"updateContextTrack:onResponse:",@encode(void),@[@"@",@"@"]);
        BOOL subscription=methodMatches(client,@"getState:onResponse:",@encode(id),@[@"@",@"@"]);
        sg_clientReturnsLifetime=methodMatches(client,@"updateContextTrack:onResponse:",@encode(id),@[@"@",@"@"]);
        if (write || sg_clientReturnsLifetime) {
            if (read) { %init(SGSearchPlayerClient); }
            else if (subscription) { %init(SGSearchPlayerSubscription, SGSearchSubscriptionClient=client); }
        }
        SGAutoDJReportStage(@"stateClient",!client ? @"class-unavailable" :
            !(read || subscription) ? @"no-subscription" :
            !(write || sg_clientReturnsLifetime) ? @"no-track-method" : @"available");
        SGAutoDJReportStage(@"clientABI",[NSString stringWithFormat:@"read=%d subscription=%d write=%d lifetime=%d",
            read,subscription,write,sg_clientReturnsLifetime]);
    }
    sg_supported = YES;
    SGAutoDJReportStage(@"backend924",direct ? @"native" : @"portable");
    if (!direct) SGAutoDJReportStage(@"runtime",@"player adapter started");
    %init(SGAutoDJStreamHooks);
    // Install operational routing/player hooks without the diagnostic recorder.
    if (direct) SGAutoDJOutgoingTransitionPrepareRouting();
    dispatch_async(dispatch_get_main_queue(), ^{
        if (direct) SGAutoDJCachedContextReaderStart();
        sg_installCoordinator = ^{
        const uint64_t sessionGeneration=sg_transportGeneration;
        sg_queueWitness=[[SGAutoDJQueueWitness alloc] initWithSnapshot:^{return rawSnapshot();}
            clock:^{return NSProcessInfo.processInfo.systemUptime;}];
        sg_queueWitness.didUpdate=^{SGAutoDJStreamingRefresh();};
        sg_refreshQueue=[[SGAutoDJOrderedQueue alloc] initWithSnapshot:^{return rawSnapshot();}
            clock:^{return NSProcessInfo.processInfo.systemUptime;}];
        // Consume a fresh ordered native queue as soon as GetQueue completes.
        // Its one-second proof window is too short to rely on the next timer tick.
        sg_refreshQueue.didUpdate=^{SGAutoDJStreamingRefresh();};
        sg_sourceDurationProbe=[[SGAutoDJSourceDurationProbe alloc] initWithSnapshot:^{return rawSnapshot();}
            clock:^{return NSProcessInfo.processInfo.systemUptime;}
            request:^NSData *(NSArray *uris){return SGAutoDJTrackDurationRequest(uris);}];
        sg_sourceDurationProbe.didUpdate=^{SGAutoDJStreamingRefresh();};
        if(sg_transport){[sg_refreshQueue setTransport:sg_transport];[sg_sourceDurationProbe setTransport:sg_transport];}
        sg_streaming = [[SGAutoDJStreamingRuntime alloc] initWithSnapshot:^{
            return sessionGeneration==sg_transportGeneration ? snapshot() : @{};
        }
            clock:^{ return NSProcessInfo.processInfo.systemUptime; }
            event:^(NSString *message) {
                SGLog(@"autodj: %@", message);
                if (!direct) {
                    SGAutoDJReportStage(@"runtime",message);
                    if ([message hasPrefix:@"preparing-incoming: Preparing the exact upcoming queue row"])
                        SGAutoDJReportStage(@"queueWire",@"verified-auto");
                    if ([message hasPrefix:@"fallback:"]) SGAutoDJReportStage(@"lastFallback",message);
                }
                // Native ACK/echo callbacks settle asynchronously. Refresh the
                // cached presentation state on the next main-queue turn.
                dispatch_async(dispatch_get_main_queue(), ^{ SGAutoDJStreamingRefresh(); });
            }];
        if (!direct) sg_streaming.submitSearchUpdate=^BOOL(NSData *request, void (^reply)(NSData *), id __autoreleasing *lifetime) {
            id client=sg_stateClient;
            SEL update=NSSelectorFromString(@"updateContextTrack:onResponse:");
            if (!client || ![client respondsToSelector:update]) {
                SGAutoDJReportStage(@"writePath",@"shared-transport");
                return NO;
            }
            id message=[objc_getClass("ESPUpdateContextTrackRequest") parseFromData:request error:NULL];
            if (!message) return NO;
            SPTPlayerState *bound=SGPlayerState();
            id row=[message valueForKey:@"contextTrack"];
            NSString *sid=[[message valueForKey:@"sessionId"] copy], *uid=[[row valueForKey:@"uid"] copy];
            NSString *uri=[[row valueForKey:@"uri"] copy];
            NSDictionary *q=[sg_refreshQueue witness];
            SGAutoDJReportStage(@"seedIdentity",!sg_seedOccurrence ? @"not-materialized" :
                [sg_seedOccurrence isEqual:uid] ? @"preserved" : @"replaced");
            BOOL sidOK=sid.length && [sid isEqual:bound.sessionID];
            BOOL uidOK=uid.length && [uid isEqual:bound.track.UID] && [uri isEqual:SGURIString(bound.track.URI)];
            SPTPlayerTrack *following=bound.future.firstObject;
            SGAutoDJReportStage(@"writeIdentity",[NSString stringWithFormat:@"sid=%d uid=%d queue=%@ client=%@ currentContext=%d nextAutoplay=%d",sidOK,uidOK,
                !q ? @"unknown" : [uid isEqual:q[@"currentUID"]] ? @"match" : @"different",
                sg_clientSeenAt>=sg_searchSentAt ? @"after" : @"before",
                [bound.track.provider isEqual:@"context"],[following.provider isEqual:@"autoplay"]]);
            if (!sidOK || !uidOK) { SGAutoDJReportStage(@"writePath",@"stale-skipped"); reply(nil); return YES; }
            void (^completion)(id)=^(id result) {
                NSData *data=[result isKindOfClass:NSData.class] ? result :
                    [result respondsToSelector:@selector(data)] ? [result data] : nil;
                SGAutoDJReportStage(@"typedReply",data ? @"received" : @"missing");
                SGAutoDJReportStage(@"replyShape",!data ? @"missing" : !data.length ? @"empty" :
                    [NSString stringWithFormat:@"bytes=%lu accepted=%d",(unsigned long)data.length,SGAutoDJContextUpdateSucceeded(data,NULL)]);
                // Always notify runtime (including nil on missing reply) so pending state never wedges.
                reply(data);
            };
            SGAutoDJReportStage(@"writePath",@"state-client");
            @try {
                if (sg_clientReturnsLifetime) {
                    id token=((id (*)(id,SEL,id,id))objc_msgSend)(client,update,message,completion);
                    if ([token respondsToSelector:@selector(cancel)]) *lifetime=token;
                } else {
                    ((void (*)(id,SEL,id,id))objc_msgSend)(client,update,message,completion);
                }
            } @catch (NSException *exception) {
                SGAutoDJReportStage(@"typedReply",@"dispatch-error");
                reply(nil);
            }
            return YES;
        };
        if (!direct) sg_streaming.rebindSearchUpdate=^BOOL(NSDictionary *snap, NSString *recipe, void (^done)(BOOL submitted, BOOL accepted)) {
            SPTPlayerState *now=SGPlayerState();
            NSString *sid=snap[@"sessionID"], *uri=snap[@"uri"], *uid=snap[@"uid"];
            if (!sid.length || !uri.length || !uid.length || !recipe.length ||
                ![sid isEqual:now.sessionID] || ![uid isEqual:now.track.UID] ||
                ![uri isEqual:SGURIString(now.track.URI)] || sg_queueEditPending ||
                ![now.track.provider isEqual:@"context"] || !SGAccountSignedIn()) {
                SGAutoDJReportStage(@"liveRebind",@"not-eligible");
                return NO;
            }
            SPTPlayerTrack *next=now.future.firstObject;
            if (![uri isEqual:SGURIString(now.contextURI)]) {
                SGAutoDJReportStage(@"liveRebind",@"preserve-multitrack-context");
                return NO;
            }
            if (!sg_initialModeOwner.length || ![sid isEqual:sg_refreshSession] ||
                ![snap[@"playbackID"] isEqual:text(now.playbackId)] ||
                ![snap[@"nextUID"] isEqual:next.UID] || ![snap[@"nextURI"] isEqual:SGURIString(next.URI)] ||
                ![snap[@"localOutput"] boolValue] || ![snap[@"enabled"] boolValue] ||
                !SGAutoDJInitialModeMetadataAllowsPreparation(now.contextMetadata ?: @{})) {
                SGAutoDJReportStage(@"liveRebind",!sg_initialModeOwner.length ? @"no-owner" :
                    ![sid isEqual:sg_refreshSession] ? @"session-changed" :
                    ![snap[@"playbackID"] isEqual:text(now.playbackId)] ? @"playback-changed" :
                    ![snap[@"nextUID"] isEqual:next.UID] || ![snap[@"nextURI"] isEqual:SGURIString(next.URI)] ? @"next-changed" :
                    ![snap[@"localOutput"] boolValue] || ![snap[@"enabled"] boolValue] ? @"inactive" : @"mode-conflict");
                return NO;
            }
            for (SPTPlayerTrack *item in now.future) {
                if (![item.provider isEqual:@"autoplay"]) {
                    SGAutoDJReportStage(@"liveRebind",@"preserve-user-queue");
                    return NO;
                }
            }
            // Only rebind single-track Search contexts whose context URI matches the current track
            // so we never truncate multi-track album/playlist pages.
            if (![uri isEqual:SGURIString(now.contextURI)] ||
                now.track.metadata[@"automix.auto_transition_recipe"] != nil) {
                SGAutoDJReportStage(@"liveRebind",@"context-not-single-track");
                return NO;
            }
            id player=SGPlayer();
            SEL refresh=NSSelectorFromString(@"updateWithContext:");
            if (![player respondsToSelector:refresh]) {
                SGAutoDJReportStage(@"liveRebind",@"unsupported");
                return NO;
            }
            @try {
                SPTPlayerTrack *track=[(id)now.track copy];
                if (!track || track==now.track || ![track.UID isEqual:uid] ||
                    ![track.metadata isEqual:now.track.metadata] ||
                    (track.metadata[@"automix.mode"] && ![track.metadata[@"automix.mode"] isEqual:@"auto"])) {
                    SGAutoDJReportStage(@"liveRebind",@"incompatible-row");
                    return NO;
                }
                [track setMetadataValue:recipe forKey:@"automix.auto_transition_recipe"];
                [track setMetadataValue:@"auto" forKey:@"automix.mode"];
                SPTPlayerContext *ctx=[objc_getClass("SPTPlayerContext") contextWithTracks:@[track]];
                ctx.URI=now.contextURI;
                NSString *owner=sg_initialModeOwner ?: NSUUID.UUID.UUIDString;
                NSDictionary *tracks=nil,*providers=nil;
                NSDictionary *prep=SGAutoDJInitialModePreparedMetadata(now.contextMetadata ?: @{},owner,&tracks,&providers);
                if (!ctx || ![prep[SGInitialModeOwnerKey] isEqual:owner]) {
                    SGAutoDJReportStage(@"liveRebind",@"metadata-not-prepared");
                    return NO;
                }
                ctx.metadata=prep;
                if (![track.metadata[@"automix.auto_transition_recipe"] isEqual:recipe]) {
                    SGAutoDJReportStage(@"liveRebind",@"encode-failed");
                    return NO;
                }
                if (tracks) sg_initialModeTracksBaseline=tracks;
                if (providers) sg_initialModeProviderFlagsBaseline=providers;
                NSMutableDictionary *td=NSThread.currentThread.threadDictionary;
                td[@"sg.autodj.internal-context-rebind"]=@{@"session":sid,@"uid":uid,@"recipe":recipe,@"playback":snap[@"playbackID"]};
                @try {
                    sg_initialModeUpdate=((id(*)(id,SEL,id))objc_msgSend)(player,refresh,ctx);
                } @finally {
                    [td removeObjectForKey:@"sg.autodj.internal-context-rebind"];
                }
                SGAutoDJReportStage(@"liveRebind",@"submitted");
                if (done) done(YES, YES);
                return YES;
            } @catch(NSException *exception) {
                SGAutoDJReportStage(@"liveRebind",@"exception");
                return NO;
            }
        };
        if (!direct) sg_streaming.encodeSearchUpdate=^NSData *(NSData *request, NSDictionary *live, NSDictionary *metadata) {
            // Serialize with this version's own message class and compare all
            // track fields again after serialization, before issuing any write.
            id cls=(id)objc_getClass("ESPUpdateContextTrackRequest");
            if (![cls respondsToSelector:@selector(parseFromData:error:)]) {
                SGAutoDJReportStage(@"nativeEncoding",@"codec-unavailable");
                return request;
            }
            @try {
                id decoded=[cls parseFromData:request error:NULL];
                NSData *encoded=[decoded data];
                if (!encoded.length || encoded.length>1024*1024) return nil;
                id check=[cls parseFromData:encoded error:NULL];
                id track=[check valueForKey:@"contextTrack"];
                BOOL matches=[[check valueForKey:@"sessionId"] isEqual:live[@"sessionID"]] &&
                    [[track valueForKey:@"uri"] isEqual:live[@"uri"]] &&
                    [[track valueForKey:@"uid"] isEqual:live[@"uid"]] &&
                    [[track valueForKey:@"metadata"] isEqual:metadata];
                SGAutoDJReportStage(@"nativeEncoding",matches ? @"verified" : @"field-mismatch");
                return matches ? encoded : nil;
            } @catch (NSException *exception) {
                SGAutoDJReportStage(@"nativeEncoding",@"unrecognized-message");
                return nil;
            }
        };
        if (!direct) sg_streaming.observeSettlement=^(NSString *message) { SGAutoDJReportStage(@"settlement",message); };
        if (!direct) sg_streaming.observeSelection=^(NSDictionary *plan) {
            SGAutoDJReportStage(@"selection",[NSString stringWithFormat:@"count=%@ max=%@ chosen=%@ start=%@ type=%@",
                plan[@"menuCount"],plan[@"menuMax"],plan[@"durationMs"],plan[@"startAms"],plan[@"presetType"]]);
        };
        if (!direct) sg_streaming.invalidateQueueAfterWrite=^(BOOL incoming) {
            [sg_refreshQueue invalidate];
            [sg_queueWitness invalidate];
            SGAutoDJReportStage(@"ack",incoming ? @"incoming mode" : @"outgoing recipe");
            NSDictionary *sent=rawSnapshot();
            dispatch_async(dispatch_get_main_queue(), ^{
                NSDictionary *live=rawSnapshot();
                for (NSString *k in @[@"sessionID",@"playbackID",@"uid",@"nextUID",@"controlRevision"])
                    if (![live[k] isEqual:sent[k]]) return;
                if (sg_queueEditPending || ![live[@"enabled"] boolValue] || ![live[@"localOutput"] boolValue]) return;
                BOOL waiting=[sg_streaming awaitingPortableQueueEcho];
                SGAutoDJReportStage(@"ackRead",waiting ? @"waiting" : [sg_streaming outgoingSettlementState] ?: @"idle");
                if (waiting && ![sg_refreshQueue witness] && ![[sg_refreshQueue status][@"pending"] boolValue]) {
                    NSString *failure=nil;
                    [sg_refreshQueue requestRefresh:&failure];
                    SGAutoDJReportStage(@"ackReadRequest",failure ?: @"started");
                }
            });
        };
        sg_streaming.clubOrderDidChange=^{ SGAutoDJStreamingRefresh(); };
        sg_streaming.prepareTrackEdges=^(NSString *uri,double duration){ SGAutoDJPrecomputeMatchedEdges(uri,duration); };
        [sg_streaming setFuturePairDurationRequestBuilder:^NSData *(NSArray<NSString *> *uris){
            return sourceDurationUnaryABI(sg_transport) ? SGAutoDJTrackDurationRequest(uris) : nil;
        }];
        if (direct) {
        [sg_streaming setMetadataTransactionPreparer:^NSDictionary *(NSDictionary *state, NSString *uri, NSString *uid, NSDictionary *metadata, NSString **error) {
            [sg_queueWitness invalidate];
            [sg_refreshQueue invalidate];
            return SGAutoDJNativeContextRegisterTransaction(state[@"sessionID"],state[@"contextURI"],uri,uid,metadata,error);
        } cancel:^(NSString *token) {
            [sg_refreshQueue invalidate];
            [sg_queueWitness invalidate]; SGAutoDJNativeContextCancelTransaction(token); }
          complete:^(NSString *token) {
            [sg_refreshQueue invalidate];
            [sg_queueWitness invalidate]; SGAutoDJNativeContextCompleteTransaction(token); }];
        [sg_streaming setMetadataAcknowledgment:^(NSString *token){
            SGAutoDJNativeContextAcknowledgeTransaction(token);
        } completeRestoredScope:^BOOL(NSString *token, NSDictionary *receipt){
            if(!SGAutoDJNativeContextCompleteRestoredScope(token,receipt))return NO;
            [sg_refreshQueue invalidate];[sg_queueWitness invalidate];
            return YES;
        }];
        [sg_streaming setAutoplayRecipeSubmitter:^(NSDictionary *candidate, SGAutoDJCurrentRefreshCompletion completion) {
            SGAutoDJAutoplaySubmitRecipe(candidate, ^NSDictionary *{return snapshot();}, completion);
        }];
        [sg_streaming setManualQueueOutgoingSubmitter:^(NSDictionary *candidate, SGAutoDJCurrentRefreshCompletion completion) {
            const uint64_t revision=[candidate[@"controlRevision"] unsignedLongLongValue];
            NSDictionary *request=@{@"sessionID":candidate[@"sessionID"],@"contextURI":candidate[@"contextURI"],
                @"trackURI":candidate[@"uri"],@"trackUID":candidate[@"uid"],@"controlEpoch":@(revision),
                @"generation":@(++sg_currentRefreshReaderGeneration),@"deadlineUptime":candidate[@"deadline"],
                @"currentControllerIdentityFallback":@YES};
            SGAutoDJCachedContextReaderPerform(request,^NSDictionary *(uintptr_t wrapper,uintptr_t session){
                return SGAutoDJManualQueueRetainOutgoingHeldCore(wrapper,session,candidate);
            },^(NSDictionary *reply){
                completion(reply[@"heldCoreWork"]?:@{@"reason":reply[@"reason"]?:@"manual-queue-held-reader-unavailable",
                    @"acceptanceUnknown":@([reply[@"acceptanceUnknown"] boolValue]),@"rendererVerified":@NO});
            });
        }];
        [sg_streaming setCurrentRecipeRefreshSubmitter:^(NSDictionary *candidate, SGAutoDJCurrentRefreshCompletion completion) {
            if(!completion)return;
            NSDictionary *immutable=[candidate copy];
            __block NSDictionary *preNativeRefreshObserver=nil;
            SGAutoDJCurrentRefreshCompletion finish=^(NSDictionary *answer){
                NSMutableDictionary *record=[answer isKindOfClass:NSDictionary.class]?[answer mutableCopy]:[NSMutableDictionary dictionary];
                if(preNativeRefreshObserver)record[@"preNativeRefreshObserver"]=[preNativeRefreshObserver copy];
                completion(SGAutoDJCurrentRefreshResultForCandidate(immutable,record));
            };
            if(!NSThread.isMainThread){
                finish(@{@"reason":@"reader-request-unavailable",@"invoked":@NO,@"acceptanceUnknown":@NO,@"retryAllowed":@YES,@"rendererVerified":@NO});
                return;
            }
            const double now=NSProcessInfo.processInfo.systemUptime;
            const BOOL restoration=[candidate[@"restoration"]isEqual:@YES];
            const double expires=[candidate[@"admissionExpiresAt"]doubleValue];
            const double deadline=fmin(expires,now+(restoration?1.0:.8));
            if(!isfinite(now)||!isfinite(expires)||deadline<=now){
                finish(@{@"reason":@"candidate-window-expired-before-reader",@"invoked":@NO,@"acceptanceUnknown":@NO,@"retryAllowed":@YES,@"rendererVerified":@NO});return;
            }
            __block void (^performAttempt)(NSUInteger)=nil;
            performAttempt=^(NSUInteger attempt){
                if(sg_currentRefreshReaderGeneration==UINT64_MAX||NSProcessInfo.processInfo.systemUptime>=deadline){
                    performAttempt=nil;
                    finish(@{@"reason":@"reader-window-expired-before-admission",@"invoked":@NO,@"acceptanceUnknown":@NO,@"retryAllowed":@YES,@"rendererVerified":@NO,@"restoration":@(restoration)});return;
                }
                NSDictionary *request=@{@"sessionID":immutable[@"sessionID"]?:@"",
                    @"contextURI":immutable[@"contextURI"]?:@"",@"trackURI":immutable[@"uri"]?:@"",
                    @"trackUID":immutable[@"uid"]?:@"",@"controlEpoch":immutable[@"controlRevision"]?:@0,
                    @"generation":@(++sg_currentRefreshReaderGeneration),@"deadlineUptime":@(deadline)};
                NSMutableDictionary *heldRequest=[request mutableCopy];
                if(restoration)heldRequest[@"cleanupCurrentIdentityFallback"]=@YES;
                else heldRequest[@"currentControllerIdentityFallback"]=@YES;
                request=[heldRequest copy];
                SGAutoDJCachedContextReaderPerform(request,^NSDictionary *(uintptr_t wrapper,uintptr_t session){
                    return SGAutoDJCurrentRefreshBackendRunHeldCore(wrapper,session,immutable);
                },^(NSDictionary *readerResult){
                NSMutableDictionary *result=[NSMutableDictionary new];
                NSDictionary *backend=[readerResult[@"heldCoreWork"]isKindOfClass:NSDictionary.class]?readerResult[@"heldCoreWork"]:nil;
                if(backend)[result addEntriesFromDictionary:backend];
                else if([readerResult[@"acceptanceUnknown"]isEqual:@YES]||
                        ([readerResult[@"heldCoreWorkAdmitted"]isEqual:@YES]&&[readerResult[@"retryAllowed"]isEqual:@NO])){
                    result[@"reason"]=readerResult[@"reason"]?:@"held-core-work-outcome-unknown";
                    result[@"invoked"]=@YES;result[@"acceptanceUnknown"]=@YES;result[@"retryAllowed"]=@NO;result[@"invocationKnown"]=@NO;
                }else{
                    result[@"reason"]=readerResult[@"reason"]?:@"cached-context-reader-rejected";
                    result[@"invoked"]=@NO;result[@"acceptanceUnknown"]=@NO;
                    result[@"retryAllowed"]=@(![readerResult[@"retryAllowed"]isEqual:@NO]);
                }
                NSMutableDictionary *readerIdentity=[NSMutableDictionary dictionary];
                for(NSString *key in @[@"sessionID",@"contextURI",@"trackURI",@"trackUID",@"controlEpoch",@"generation"])
                    if(readerResult[key])readerIdentity[key]=readerResult[key];
                result[@"readerIdentity"]=[readerIdentity copy];
                // Keep reader coordinates visible, but never fill missing Core
                // session/context proof from the enclosing request's echoes.
                for(NSString *key in @[@"trackURI",@"trackUID",@"controlEpoch",@"generation"])
                    if(!result[key]&&readerResult[key])result[key]=readerResult[key];
                result[@"heldCoreReaderAvailable"]=@([readerResult[@"available"]isEqual:@YES]);
                if(readerResult[@"cleanupCurrentIdentityFallback"])[result setValue:readerResult[@"cleanupCurrentIdentityFallback"] forKey:@"cleanupCurrentIdentityFallback"];
                if([readerResult[@"cleanupCurrentIdentityProof"]isKindOfClass:NSDictionary.class])
                    result[@"cleanupCurrentIdentityProof"]=[readerResult[@"cleanupCurrentIdentityProof"]copy];
                for(NSString *key in @[@"heldCoreEvidenceStale",@"heldCoreEvidenceStaleReason"])
                    if(readerResult[key])result[key]=readerResult[key];
                result[@"rendererVerified"]=@NO;
                result[@"restoration"]=@(restoration);
                // The first Core call may only capture the actual native B map.
                // Exactly one fresh second call consumes that witness. Never chain
                // after admission, timeout, an unknown result, or another rejection.
                if(SGAutoDJCurrentRefreshMayConsumeCapturedNextWitness(result,restoration,attempt,
                    NSProcessInfo.processInfo.systemUptime,deadline)){performAttempt(2);return;}
                performAttempt=nil;finish([result copy]);
            });
            };
            void (^beginNativeRefresh)(void)=^{performAttempt(1);};
#if SG_DRIVER
            const BOOL observeFirstRefresh=!restoration&&
                [NSUserDefaults.standardUserDefaults boolForKey:@"spotifyglass.autodj.observeFirstRefresh"]&&
                [immutable[@"nextURI"] isKindOfClass:NSString.class]&&[immutable[@"nextURI"] length]&&
                [immutable[@"nextUID"] isKindOfClass:NSString.class]&&[immutable[@"nextUID"] length];
            if(observeFirstRefresh){
                SGNativeCalculationScopeArmIncomingAsync(immutable,^(NSDictionary *arm){
                    NSMutableDictionary *evidence=[arm isKindOfClass:NSDictionary.class]?[arm mutableCopy]:[NSMutableDictionary dictionary];
                    evidence[@"source"]=@"first-refresh-submit-before-native-c0";
                    evidence[@"startedBeforeNativeRefresh"]=@YES;
                    evidence[@"aheadOfIncomingModeRelease"]=@YES;
                    evidence[@"observerActuallyArmedBeforeNativeRefresh"]=@([evidence[@"observerArmValid"]isEqual:@YES]);
                    evidence[@"rendererVerified"]=@NO;
                    preNativeRefreshObserver=[evidence copy];
                    NSDictionary *latest=rawSnapshot();
                    BOOL unchanged=SGAutoDJControlEpochRead()==[immutable[@"controlRevision"] unsignedLongLongValue];
                    for(NSString *key in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"nextURI",@"nextUID",@"controlRevision"])
                        unchanged=unchanged&&immutable[key]&&[latest[key] isEqual:immutable[key]];
                    const double resumedAt=NSProcessInfo.processInfo.systemUptime;
                    if(!unchanged||!isfinite(resumedAt)||resumedAt>=deadline){
                        performAttempt=nil;
                        finish(@{@"reason":@"candidate-expired-during-pre-refresh-observer",@"invoked":@NO,
                            @"acceptanceUnknown":@NO,@"retryAllowed":@YES,@"rendererVerified":@NO,
                            @"restoration":@(restoration)});
                        return;
                    }
                    beginNativeRefresh();
                });
                return;
            }
#endif
            beginNativeRefresh();
        }];
        }
        if (sg_transport) { [sg_queueWitness setTransport:sg_transport];[sg_refreshQueue setTransport:sg_transport];[sg_sourceDurationProbe setTransport:sg_transport];[sg_streaming setTransport:sg_transport]; }
        };
        sg_installCoordinator();
        for (NSString *name in @[SGAutoDJMusicMapDidChangeNotification,SGKaraokeLinesKeptNotification]) {
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
                if (![note.object isKindOfClass:NSString.class]) return;
                dispatch_async(dispatch_get_main_queue(), ^{
                    BOOL lyrics=[note.name isEqual:SGKaraokeLinesKeptNotification];
                    NSString *uri=lyrics?[@"spotify:track:" stringByAppendingString:note.object]:note.object;
                    if (lyrics && !SGKaraokeVocalPhrasesSnapshotForTrack(note.object).count) return;
                    [sg_streaming musicalEvidenceAvailableForURI:uri kind:lyrics?@"lyrics":@"apple"];
                });
            }];
        }
        static SGAutoDJStateObserver *observer;
        observer = [SGAutoDJStateObserver new]; SGAddPlayerStateObserver(observer);
        // repeats: Spotify can omit changes to the next cue; ends with the process-wide playback observer
        NSTimer *refresh = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) {
            if (SGFlag(SGKeyAutoMix, NO)) SGAutoDJStreamingRefresh();
        }];
        refresh.tolerance = .1;
        [NSNotificationCenter.defaultCenter addObserverForName:AVAudioSessionRouteChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            AVAudioSessionRouteDescription *previous=note.userInfo[AVAudioSessionRouteChangePreviousRouteKey];
            dispatch_async(dispatch_get_main_queue(), ^{
                NSArray *current=mixOutputRouteIdentity();
                if (current.count && [current isEqual:mixRouteIdentity(previous)]) {
                    SGAutoDJStreamingRefresh();
                } else SGAutoDJStreamingCancel();
            });
        }];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillEnterForegroundNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
            if (sg_presentedPair && ![sg_presentedPair[@"observationOnly"] boolValue] && !sg_mixBeganAt)
                sg_foregroundReadyUntil=NSProcessInfo.processInfo.systemUptime+2.;
        }];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
            SGAutoDJStreamingRefresh();
        }];
        SGAutoDJStreamingRefresh();
    });
}

#if SG_DRIVER
NSDictionary *SGAutoDJDiagnosticPlaybackIdentity(void) {
    if (!NSThread.isMainThread || !sg_supported) return nil;
    NSDictionary *s=rawSnapshot();
    return @{ @"sessionID":s[@"sessionID"]?:@"", @"uri":s[@"uri"]?:@"", @"uid":s[@"uid"]?:@"",
              @"enabled":s[@"enabled"]?:@NO, @"localOutput":s[@"localOutput"]?:@NO,
              @"paused":s[@"paused"]?:@YES, @"loading":s[@"loading"]?:@YES,
              @"position":s[@"position"]?:NSNull.null, @"playbackID":s[@"playbackID"]?:@"",
              @"contextURI":s[@"contextURI"]?:@"", @"nextURI":s[@"nextURI"]?:@"", @"nextUID":s[@"nextUID"]?:@"" };
}
NSDictionary *SGAutoDJDiagnosticCurrentRecipeRefreshInput(BOOL restoration, NSString **error) {
    if(error)*error=nil;
    if(!NSThread.isMainThread || !sg_supported || !sg_streaming) {
        if(error)*error=@"Current recipe refresh requires the initialized Main runtime";return nil;
    }
    const uint64_t before=SGAutoDJControlEpochRead();
    if(!before){if(error)*error=@"Current recipe control epoch is unavailable";return nil;}
    if(SGFlag(SGKeyAutoMix, NO)==restoration) {
        if(error)*error=@"The Smart AutoDJ master switch does not match the requested refresh action";return nil;
    }
    NSDictionary *candidate=restoration ? [sg_streaming diagnosticCurrentRecipeRestorationCandidateWithError:error] :
        [sg_streaming diagnosticCurrentRecipeRefreshCandidateWithError:error];
    if(!candidate)return nil;
    // Metadata leases and the native transaction ledger are independent proofs.
    // A lost/unknown native operation must settle before invoking a cache refresh.
    NSDictionary *ledger=SGAutoDJNativeContextStatus();
    for(NSString *key in @[@"ownedNonces",@"unresolvedNonces",@"ownedTrackSlots"]) {
        if(![ledger[key] isKindOfClass:NSNumber.class] || [ledger[key] unsignedLongLongValue]) {
            if(error)*error=@"Current recipe native transaction ownership is unresolved";return nil;
        }
    }
    if(![ledger[@"pending"] isKindOfClass:NSNumber.class] || [ledger[@"pending"] boolValue] ||
       ![candidate[@"controlRevision"] isKindOfClass:NSNumber.class] ||
       [candidate[@"controlRevision"] unsignedLongLongValue]!=before || SGAutoDJControlEpochRead()!=before) {
        if(error)*error=@"Current recipe control changed or native transaction is pending";return nil;
    }
    if(!restoration) {
        // Runtime admission above retains every UI policy veto. Never substitute a
        // filtered map or search later forward projections for a matching URI.
        NSDictionary *queue=[sg_refreshQueue witness];
        if(!queue) {
            if([sg_streaming reservesNativeTransport] || [[sg_queueWitness status][@"pending"] boolValue] ||
               [[sg_sourceDurationProbe status][@"pending"] boolValue]) {
                if(error)*error=@"Canonical refresh queue awaits the native read arbiter";return nil;
            }
            NSString *why=nil;[sg_refreshQueue requestRefresh:&why];
            if(error)*error=why?:@"Canonical refresh queue requested; retry the held refresh after read completion";
            return nil;
        }
        candidate=SGAutoDJCurrentRefreshBindQueue(candidate,queue,NSProcessInfo.processInfo.systemUptime);
        if(!candidate){if(error)*error=@"Canonical incoming queue scope, first row, policy or freshness mismatch";return nil;}
        if(SGAutoDJControlEpochRead()!=before){if(error)*error=@"Control changed during canonical incoming binding";return nil;}
    }
    return [candidate copy];
}
NSDictionary *SGAutoDJDiagnosticSourceBoundsCommand(NSDictionary *params,NSString **error) {
    if(!NSThread.isMainThread){if(error)*error=@"source-bounds command requires guarded Main dispatch";return nil;}
    NSString *action=params[@"action"] ?: @"status";
    if(![@[@"arm",@"stop",@"status"] containsObject:action]){if(error)*error=@"action must be arm, stop or status";return nil;}
    if(!sg_sourceDurationProbe){if(error)*error=@"source-bounds probe unavailable";return nil;}
    if(![action isEqual:@"status"]){
        // Do not arm while any current runtime ownership needs restoration.
        // A pre-publication read with no leases may be cancelled by invalidate.
        NSDictionary *owned=[sg_streaming status];
        if([action isEqual:@"arm"] && ([owned[@"recipeOwnership"][@"owned"] unsignedIntegerValue] ||
            [owned[@"modeOwnership"][@"owned"] unsignedIntegerValue])) {
            if(error)*error=@"clear existing runtime ownership before arming source bounds";return nil;
        }
        [sg_streaming invalidate];
        if([action isEqual:@"arm"]){if(![sg_sourceDurationProbe armCurrentPair:error])return nil;}
        else [sg_sourceDurationProbe stop];
        SGAutoDJStreamingRefresh();
    }
    return [sg_sourceDurationProbe status];
}
NSDictionary *SGAutoDJDiagnosticFuturePairCommand(NSDictionary *params,NSString **error) {
    if(!NSThread.isMainThread){if(error)*error=@"future-pair command requires guarded Main dispatch";return nil;}
    NSString *action=params[@"action"] ?: @"status";
    if(![@[@"arm",@"stop",@"status"] containsObject:action]){if(error)*error=@"action must be arm, stop or status";return nil;}
    if(!sg_streaming){if(error)*error=@"future-pair runtime unavailable";return nil;}
    if([action isEqual:@"arm"]){if(![sg_streaming armFuturePairWithError:error])return nil;}
    else if([action isEqual:@"stop"])[sg_streaming stopFuturePair];
    if(![action isEqual:@"status"])SGAutoDJStreamingRefresh();
    return [sg_streaming futurePairStatus];
}
#endif
