#import "SGAutoDJAutoplayHandoff.h"
#import "../../Core/SGAutoDJAutoplayRecipeBackend.h"
#import "../../Core/SGAutoDJCachedContextReader.h"
#import "../../Core/SGAutoDJControlEpoch.h"
#import "../../Core/SGAutoDJIncomingTransitionBackend.h"
#import "../../Core/SGAutoDJOutgoingTransitionBackend.h"
#import "../../Core/SGAutoDJAutoplayRecipeBackend.h"
#import <CoreFoundation/CoreFoundation.h>
#import <math.h>
#import <stdatomic.h>

@class SGAutoDJAutoplayHandoffJob;
static _Atomic(uint64_t) SGAutoDJAutoplayHandoffGeneration;
static SGAutoDJAutoplayHandoffJob *SGAutoDJActiveAutoplayHandoff;

static BOOL SGHandoffNumber(id value) {
    return [value isKindOfClass:NSNumber.class] &&
        CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID();
}

static BOOL SGHandoffString(id value, NSUInteger maximum) {
    if (![value isKindOfClass:NSString.class] || ![value length] || [value length] > maximum) return NO;
    NSData *bytes = [value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
    return bytes.length && bytes.length <= maximum && !memchr(bytes.bytes, 0, bytes.length);
}

static BOOL SGHandoffTrackURI(NSString *value) {
    return SGHandoffString(value, 36) && value.length == 36 &&
        [value hasPrefix:@"spotify:track:"];
}

@interface SGAutoDJAutoplayHandoffJob : NSObject {
    _Atomic(bool) _cancelRequested;
    _Atomic(bool) _finishedFlag;
    _Atomic(uint32_t) _coreCallCount;
}
@property(nonatomic, copy) NSDictionary *candidate;
@property(nonatomic, copy) NSDictionary *(^snapshot)(void);
@property(nonatomic, copy) SGAutoDJAutoplayHandoffCompletion completion;
@property(nonatomic, copy) NSDictionary *occurrence;
@property(nonatomic, copy) NSDictionary *initialResult;
@property(nonatomic, copy) NSDictionary<NSString *,NSData *> *expectedIncomingFadeSnapshot;
@property(nonatomic, copy) NSDictionary *trackInfoReceipt;
@property(nonatomic, strong) NSMutableArray<NSDictionary *> *retentionReads;
@property(nonatomic) uint64_t generation;
@property(nonatomic) uint64_t revision;
@property(nonatomic) double deadline;
@property(nonatomic) BOOL submissionStarted;
- (void)start;
- (void)initializeCancellation;
- (void)beginCoreCall;
- (void)endCoreCall;
- (void)releaseActiveIfDrained;
- (BOOL)canEnterCore;
- (void)scheduleRetentionRead:(NSUInteger)index delay:(NSTimeInterval)delay;
@end

@interface SGAutoDJAutoplayHandoffCoreCall : NSObject {
    _Atomic(bool) _workReturned;
    _Atomic(bool) _readerReturned;
    _Atomic(bool) _readerClaimed;
    _Atomic(bool) _released;
}
@property(nonatomic, strong) SGAutoDJAutoplayHandoffJob *owner;
- (instancetype)initWithOwner:(SGAutoDJAutoplayHandoffJob *)owner;
- (void)workReturned;
- (BOOL)claimReaderResult;
- (void)readerReturnedAdmitted:(BOOL)admitted completed:(BOOL)completed;
@end

@implementation SGAutoDJAutoplayHandoffJob

- (BOOL)isCurrent {
    return !atomic_load_explicit(&_finishedFlag, memory_order_acquire) &&
        self.generation == atomic_load_explicit(&SGAutoDJAutoplayHandoffGeneration, memory_order_acquire) &&
        self.revision == SGAutoDJControlEpochRead();
}

- (BOOL)isGenerationCurrent {
    return !atomic_load_explicit(&_finishedFlag, memory_order_acquire) &&
        self.generation == atomic_load_explicit(&SGAutoDJAutoplayHandoffGeneration, memory_order_acquire);
}

- (BOOL)ownsCurrentGeneration {
    return self.generation == atomic_load_explicit(&SGAutoDJAutoplayHandoffGeneration, memory_order_acquire);
}

- (void)initializeCancellation {
    atomic_init(&_cancelRequested, false);
    atomic_init(&_finishedFlag, false);
    atomic_init(&_coreCallCount, 0);
}

- (void)beginCoreCall {
    atomic_fetch_add_explicit(&_coreCallCount, 1, memory_order_acq_rel);
}

- (void)endCoreCall {
    const uint32_t previous = atomic_fetch_sub_explicit(&_coreCallCount, 1, memory_order_acq_rel);
    if (previous == 1) {
        if (NSThread.isMainThread) [self releaseActiveIfDrained];
        else dispatch_async(dispatch_get_main_queue(), ^{ [self releaseActiveIfDrained]; });
    }
}

- (void)releaseActiveIfDrained {
    if (atomic_load_explicit(&_finishedFlag, memory_order_acquire) &&
        atomic_load_explicit(&_coreCallCount, memory_order_acquire) == 0 &&
        SGAutoDJActiveAutoplayHandoff == self) SGAutoDJActiveAutoplayHandoff = nil;
}

- (BOOL)canEnterCore {
    return !atomic_load_explicit(&_finishedFlag, memory_order_acquire) &&
        !atomic_load_explicit(&_cancelRequested, memory_order_acquire) &&
        self.generation == atomic_load_explicit(&SGAutoDJAutoplayHandoffGeneration, memory_order_acquire) &&
        self.revision != 0 && self.revision == SGAutoDJControlEpochRead();
}

- (NSDictionary *)freshSnapshot {
    if (!self.snapshot) return nil;
    @try { return self.snapshot(); }
    @catch (__unused NSException *exception) { return nil; }
}

- (BOOL)matchesSnapshot:(NSDictionary *)snapshot {
    if (![snapshot isKindOfClass:NSDictionary.class] || !self.isCurrent ||
        NSProcessInfo.processInfo.systemUptime >= self.deadline) return NO;
    NSDictionary *o = self.occurrence;
    for (NSString *key in @[@"sessionID", @"contextURI", @"playbackID", @"controlRevision"]) {
        id expected = o[key];
        if (!expected || ![snapshot[key] isEqual:expected]) return NO;
    }
    if (![snapshot[@"uri"] isEqual:o[@"outgoingURI"]] ||
        ![snapshot[@"uid"] isEqual:o[@"outgoingUID"]] ||
        ![snapshot[@"nextURI"] isEqual:o[@"incomingURI"]] ||
        ![snapshot[@"nextUID"] isEqual:o[@"incomingUID"]]) return NO;
    return [snapshot[@"enabled"] isEqual:@YES] && [snapshot[@"localOutput"] isEqual:@YES] &&
        [snapshot[@"playing"] isEqual:@YES] && [snapshot[@"paused"] isEqual:@NO] &&
        [snapshot[@"loading"] isEqual:@NO];
}

- (BOOL)validateCandidate {
    NSDictionary *o = self.candidate[@"occurrence"];
    if (![o isKindOfClass:NSDictionary.class] || ![self.candidate[@"recipe"] isKindOfClass:NSString.class]) return NO;
    if (!SGHandoffString(o[@"sessionID"], 1024) || !SGHandoffString(o[@"contextURI"], 1024) ||
        !SGHandoffString(o[@"playbackID"], 1024) || !SGHandoffString(o[@"outgoingUID"], 256) ||
        !SGHandoffString(o[@"incomingUID"], 256)) return NO;
    if (!SGHandoffTrackURI(o[@"outgoingURI"]) || !SGHandoffTrackURI(o[@"incomingURI"]) ||
        [o[@"outgoingUID"] isEqual:o[@"incomingUID"]] ||
        !SGHandoffNumber(o[@"controlRevision"]) ||
        [o[@"controlRevision"] unsignedLongLongValue] == 0 ||
        [o[@"controlRevision"] unsignedLongLongValue] != self.revision) return NO;

    NSNumber *position = self.candidate[@"positionSeconds"];
    NSNumber *source = self.candidate[@"outgoingSourceDurationMs"];
    NSNumber *deadline = self.candidate[@"deadline"];
    NSNumber *startA = self.candidate[@"startAms"];
    NSNumber *startB = self.candidate[@"startBms"];
    NSNumber *duration = self.candidate[@"durationMs"];
    const double now = NSProcessInfo.processInfo.systemUptime;
    if (!SGHandoffNumber(position) || !SGHandoffNumber(source) || !SGHandoffNumber(deadline) ||
        !SGHandoffNumber(startA) || !SGHandoffNumber(startB) || !SGHandoffNumber(duration) ||
        !isfinite(position.doubleValue) || position.doubleValue < 0 ||
        !isfinite(source.doubleValue) || source.doubleValue <= 0 || source.doubleValue > 86400000 ||
        source.doubleValue != floor(source.doubleValue) ||
        position.doubleValue * 1000.0 >= source.doubleValue ||
        !isfinite(deadline.doubleValue) || deadline.doubleValue <= now || deadline.doubleValue > now + 12.0 ||
        !isfinite(startA.doubleValue) || startA.doubleValue <= 0 || startA.doubleValue >= source.doubleValue ||
        startA.doubleValue != floor(startA.doubleValue) ||
        startA.doubleValue / 1000.0 <= position.doubleValue + 12.0 ||
        !isfinite(startB.doubleValue) || startB.doubleValue < 0 || startB.doubleValue > 1800000 ||
        startB.doubleValue != floor(startB.doubleValue) ||
        !isfinite(duration.doubleValue) || duration.doubleValue < 250 || duration.doubleValue > 32000 ||
        duration.doubleValue != floor(duration.doubleValue) ||
        startA.doubleValue + duration.doubleValue > source.doubleValue) return NO;
    self.deadline = deadline.doubleValue;
    return YES;
}

- (NSDictionary *)readerRequest {
    const double now = NSProcessInfo.processInfo.systemUptime;
    const double readerDeadline = fmin(self.deadline, now + .85);
    if (!isfinite(now) || readerDeadline <= now) return nil;
    return @{@"sessionID":self.occurrence[@"sessionID"],
        @"contextURI":self.occurrence[@"contextURI"],
        @"trackURI":self.occurrence[@"outgoingURI"],
        @"trackUID":self.occurrence[@"outgoingUID"],
        @"controlEpoch":@(self.revision),
        @"generation":@(self.generation),
        @"deadlineUptime":@(readerDeadline),
        @"currentControllerIdentityFallback":@YES};
}

- (void)finish:(NSDictionary *)result {
    if (atomic_exchange_explicit(&_finishedFlag, true, memory_order_acq_rel)) return;
    [self releaseActiveIfDrained];
    SGAutoDJAutoplayHandoffCompletion completion = self.completion;
    self.completion = nil;
    self.snapshot = nil;
    if (completion) completion([result copy] ?: @{});
}

- (void)cancelCoreLeaseIfCurrent {
    if (!self.submissionStarted || !self.isGenerationCurrent) return;
    SGAutoDJIncomingTransitionStop();
    NSString *uri = self.occurrence[@"outgoingURI"];
    NSString *uid = self.occurrence[@"outgoingUID"];
    SGAutoDJOutgoingTransitionCancel(self.revision, uri.UTF8String, uid.UTF8String);
}

- (void)cancelAfterCoreWorkIfRequested {
    if (!atomic_load_explicit(&_cancelRequested, memory_order_acquire) || !self.ownsCurrentGeneration) return;
    SGAutoDJIncomingTransitionStop();
    NSString *uri = self.occurrence[@"outgoingURI"];
    NSString *uid = self.occurrence[@"outgoingUID"];
    SGAutoDJOutgoingTransitionCancel(self.revision, uri.UTF8String, uid.UTF8String);
}

- (void)fail:(NSString *)reason unknown:(BOOL)unknown evidence:(NSDictionary *)evidence {
    if (self.submissionStarted)
        atomic_store_explicit(&_cancelRequested, true, memory_order_release);
    [self cancelCoreLeaseIfCurrent];
    NSMutableDictionary *result = [@{@"available":@NO, @"reason":reason ?: @"autoplay-handoff-refused",
        @"retryAllowed":@NO, @"acceptanceUnknown":@(unknown),
        @"rendererVerified":@NO, @"effectRenderVerified":@NO,
        @"outgoingRetention":@{@"retained":@NO, @"reads":[self.retentionReads copy] ?: @[]}} mutableCopy];
    if (self.initialResult) result[@"initialHeldCore"] = self.initialResult;
    if (self.trackInfoReceipt) result[@"outgoingTrackInfo"] = self.trackInfoReceipt;
    if (self.initialResult[@"pendingProviderTiming"])
        result[@"pendingProviderTiming"] = self.initialResult[@"pendingProviderTiming"];
    if (evidence) result[@"failureEvidence"] = evidence;
    [self finish:result];
}

- (void)start {
    if (!NSThread.isMainThread || ![self validateCandidate] || ![self matchesSnapshot:[self freshSnapshot]]) {
        [self fail:@"autoplay-candidate-or-live-snapshot-unverified" unknown:NO evidence:nil];
        return;
    }
    if (!SGAutoDJOutgoingTransitionPrepareRouting()) {
        [self fail:@"autoplay-active-routing-unavailable" unknown:NO evidence:nil];
        return;
    }
    [self performInitialCoreCall];
}

- (void)performInitialCoreCall {
    if (!self.isCurrent || ![self matchesSnapshot:self.freshSnapshot]) {
        [self fail:@"autoplay-identity-changed-before-core-submit" unknown:NO evidence:nil]; return;
    }
    NSDictionary *request = self.readerRequest;
    if (!request) { [self fail:@"autoplay-reader-deadline-expired" unknown:NO evidence:nil]; return; }
    NSDictionary *candidate = self.candidate;
    [self beginCoreCall];
    SGAutoDJAutoplayHandoffCoreCall *coreCall = [[SGAutoDJAutoplayHandoffCoreCall alloc] initWithOwner:self];
    self.submissionStarted = YES;
    SGAutoDJCachedContextReaderPerform(request, ^NSDictionary *(uintptr_t wrapper, uintptr_t session) {
        NSDictionary *answer = nil;
        @try {
            answer = [self canEnterCore] ? SGAutoDJAutoplayRecipeRunHeldCore(wrapper, session, candidate) :
                @{@"available":@NO, @"reason":@"autoplay-core-admission-stale", @"retryAllowed":@NO,
                  @"acceptanceUnknown":@NO, @"rendererVerified":@NO};
        } @catch (__unused NSException *exception) {
            answer = @{@"available":@NO, @"reason":@"autoplay-core-admission-exception", @"retryAllowed":@NO,
                @"acceptanceUnknown":@YES, @"rendererVerified":@NO};
        } @finally {
            [self cancelAfterCoreWorkIfRequested];
            [coreCall workReturned];
        }
        return answer;
    }, ^(NSDictionary *readerResult) {
        if (![coreCall claimReaderResult]) return;
        NSDictionary *held = [readerResult[@"heldCoreWork"] isKindOfClass:NSDictionary.class] ? readerResult[@"heldCoreWork"] : nil;
        const BOOL admitted = [readerResult[@"heldCoreWorkAdmitted"] isEqual:@YES] || held != nil;
        [coreCall readerReturnedAdmitted:admitted completed:held != nil];
        if (atomic_load_explicit(&self->_finishedFlag, memory_order_acquire)) return;
        const BOOL callbackUnknown = [readerResult[@"acceptanceUnknown"] isEqual:@YES] ||
            [held[@"acceptanceUnknown"] isEqual:@YES] ||
            [held[@"contextReplay"][@"acceptanceUnknown"] isEqual:@YES] ||
            ([readerResult[@"heldCoreWorkAdmitted"] isEqual:@YES] && !held);
        if (![self matchesSnapshot:self.freshSnapshot]) {
            [self fail:@"autoplay-identity-changed-after-core-submit" unknown:callbackUnknown evidence:readerResult]; return;
        }
        const BOOL unknown = callbackUnknown || (admitted && !held);
        // A refused replacement before replay owns no new lease. Cancelling
        // the old A/B handoff here would silently discard a valid transition.
        if (candidate[@"priorStyleFields"] && !unknown && (!admitted ||
            ([held[@"invoked"] isEqual:@NO] && ![held[@"pendingProviderTiming"][@"armed"] boolValue]))) {
            [self finish:@{@"available":@NO,@"priorStyleIntact":@YES,
                @"reason":held[@"reason"] ?: readerResult[@"reason"] ?: @"replan-not-admitted"}];
            return;
        }
        if([held[@"reason"]isEqual:@"autoplay-native-echo-substituted-local-before-write"]){
            NSDictionary *proof=held[@"baseEffectProof"];
            const BOOL safe=[readerResult[@"available"]isEqual:@YES]&&!unknown&&
                [held[@"available"]isEqual:@YES]&&[held[@"invoked"]isEqual:@NO]&&
                [held[@"acceptanceUnknown"]isEqual:@NO]&&[held[@"nativeOverlayWritten"]isEqual:@NO]&&
                [held[@"spotifyBaseModified"]isEqual:@NO]&&[held[@"exactOccurrenceVerified"]isEqual:@YES]&&
                [proof[@"exactRouteVerified"]isEqual:@YES]&&
                [proof[@"completeOutgoingEffectMetadata"]isEqual:@YES]&&
                [proof[@"noEchoFamilyMetadata"]isEqual:@YES]&&
                [proof[@"baseTimingMatchesCandidate"]isEqual:@YES];
            if(safe){[self finish:held];return;}
            [self fail:@"autoplay-local-echo-base-proof-incomplete" unknown:unknown evidence:readerResult];return;
        }
        if([held[@"reason"]isEqual:@"autoplay-native-original-skipped-base-proof-refused"]){
            NSDictionary *proof=held[@"baseEffectProof"];
            const BOOL safe=[self.candidate[@"localEchoSubstitutionRequested"]isEqual:@YES]&&
                [self.candidate[@"nativeRecipeConservativeOriginalFallback"]isEqual:@YES]&&
                [self.candidate[@"effectVariant"]isEqual:@"native-original"]&&
                [readerResult[@"available"]isEqual:@YES]&&!unknown&&
                [held[@"available"]isEqual:@YES]&&[held[@"invoked"]isEqual:@NO]&&
                [held[@"acceptanceUnknown"]isEqual:@NO]&&[held[@"retryAllowed"]isEqual:@NO]&&
                [held[@"mutationAttempted"]isEqual:@NO]&&[held[@"cacheProjectionAttempted"]isEqual:@NO]&&
                [held[@"nativeOverlayWritten"]isEqual:@NO]&&[held[@"spotifyBaseModified"]isEqual:@NO]&&
                [held[@"exactOccurrenceVerified"]isEqual:@YES]&&
                [proof[@"exactRouteVerified"]isEqual:@YES]&&
                [proof[@"completeOutgoingEffectMetadata"]isEqual:@YES]&&
                (![proof[@"baseTimingMatchesCandidate"]isEqual:@YES]||
                 [proof[@"echoFamilyMetadataPresent"]isEqual:@YES]);
            if(safe){[self finish:held];return;}
            [self fail:@"autoplay-native-original-skip-proof-incomplete" unknown:unknown evidence:readerResult];return;
        }
        if (!unknown && [readerResult[@"available"] isEqual:@YES] &&
            [held[@"reason"] isEqual:@"autoplay-incoming-baseline-pending"] &&
            [held[@"invoked"] isEqual:@NO] && [held[@"retryAllowed"] isEqual:@YES]) {
            [self finish:held];
            return;
        }
        if (!held || ![readerResult[@"available"] isEqual:@YES] || unknown ||
            ![held[@"cacheRestored"] isEqual:@YES] ||
            ![held[@"nativeReturnObserved"] isEqual:@YES] ||
            ![held[@"contextReplay"][@"nativeReturnObserved"] isEqual:@YES] ||
            ![held[@"outgoingTrackInfo"][@"trackInfoMatches"] isEqual:@YES] ||
            ![held[@"outgoingTrackInfo"][@"attacherMatches"] isEqual:@YES] ||
            ![held[@"pendingProviderTiming"][@"armed"] isEqual:@YES]) {
            [self fail:held[@"reason"] ?: readerResult[@"reason"] ?: @"autoplay-held-core-submission-unverified"
                unknown:unknown evidence:readerResult]; return;
        }
        if([self.candidate[@"dualDeckGeometryExperiment"]isEqual:@YES]){
            self.expectedIncomingFadeSnapshot=[held[@"selectedIncomingFadeSnapshot"] isKindOfClass:NSDictionary.class]?
                held[@"selectedIncomingFadeSnapshot"]:nil;
            if(!self.expectedIncomingFadeSnapshot.count){[self fail:@"autoplay-dual-deck-geometry-initial-incoming-fade-missing" unknown:NO evidence:held];return;}
            NSMutableDictionary *reported=[held mutableCopy];[reported removeObjectForKey:@"selectedIncomingFadeSnapshot"];
            self.initialResult=[reported copy];
        }else self.initialResult = held;
        self.trackInfoReceipt = held[@"outgoingTrackInfo"];
        [self scheduleRetentionRead:0];
    });
}

- (void)scheduleRetentionRead:(NSUInteger)index {
    [self scheduleRetentionRead:index delay:0.2];
}

- (void)scheduleRetentionRead:(NSUInteger)index delay:(NSTimeInterval)delay {
    if (!self.isCurrent) { [self fail:@"autoplay-handoff-superseded" unknown:NO evidence:nil]; return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (atomic_load_explicit(&self->_finishedFlag, memory_order_acquire)) return;
        [self performRetentionRead:index];
    });
}

- (void)performRetentionRead:(NSUInteger)index {
    if (!self.isCurrent || ![self matchesSnapshot:self.freshSnapshot]) {
        [self fail:@"autoplay-identity-changed-before-retention-read" unknown:NO evidence:nil]; return;
    }
    NSDictionary *request = self.readerRequest;
    if (!request) { [self fail:@"autoplay-retention-deadline-expired" unknown:NO evidence:nil]; return; }
    NSString *uri = self.occurrence[@"outgoingURI"];
    NSString *uid = self.occurrence[@"outgoingUID"];
    NSDictionary *receipt = self.trackInfoReceipt;
    NSNumber *position=self.freshSnapshot[@"position"] ?: self.candidate[@"positionSeconds"];
    double lead=[self.candidate[@"startAms"] doubleValue]/1000.-position.doubleValue;
    BOOL enoughLead=SGHandoffNumber(position) && position.doubleValue>=0 && isfinite(lead) && lead>=6.;
    BOOL repaired=[self.retentionReads.firstObject[@"reapplied"] isEqual:@YES];
    if(index==2 || !enoughLead || repaired){
        if(![receipt isKindOfClass:NSDictionary.class]){[self fail:@"autoplay-final-retention-receipt-missing" unknown:NO evidence:nil];return;}
        NSMutableDictionary *observeOnly=[receipt mutableCopy];
        observeOnly[@"diagnosticObserveOnly"]=@YES;
        receipt=[observeOnly copy];
        NSMutableDictionary *refreshedRequest=[request mutableCopy];
        refreshedRequest[@"deadlineUptime"]=@(fmin(self.deadline,NSProcessInfo.processInfo.systemUptime+.85));
        request=[refreshedRequest copy];
    }
    const uint64_t revision = self.revision;
    const BOOL permitReapply = index == 0 && enoughLead;
    [self beginCoreCall];
    SGAutoDJAutoplayHandoffCoreCall *coreCall = [[SGAutoDJAutoplayHandoffCoreCall alloc] initWithOwner:self];
    SGAutoDJCachedContextReaderPerform(request, ^NSDictionary *(uintptr_t wrapper, uintptr_t session) {
        NSDictionary *answer = nil;
        @try {
            answer = [self canEnterCore] && wrapper && session && wrapper % 8 == 0 && session % 8 == 0 ?
                SGAutoDJOutgoingTransitionReconcile(revision, uri.UTF8String, uid.UTF8String, receipt, permitReapply) :
                @{@"reason":@"autoplay-retention-core-admission-stale"};
#if SG_DRIVER
            if(index==2&&[self.candidate[@"dualDeckGeometryExperiment"]isEqual:@YES]&&answer){
                NSMutableDictionary *verificationCandidate=[self.candidate mutableCopy];
                verificationCandidate[@"expectedIncomingFadeSnapshot"]=self.expectedIncomingFadeSnapshot?:@{};
                NSDictionary *incoming=SGAutoDJAutoplayRecipeVerifyIncomingTimingHeldCore(wrapper,session,verificationCandidate);
                NSMutableDictionary *withIncoming=[answer mutableCopy];
                withIncoming[@"dualDeckIncomingTimingReadback"]=incoming?:@{@"available":@NO,@"reason":@"geometry-readback-empty"};
                answer=[withIncoming copy];
            }
#endif
        } @catch (__unused NSException *exception) {
            answer = @{@"reason":@"autoplay-retention-core-admission-exception", @"acceptanceUnknown":@YES};
        } @finally {
            [self cancelAfterCoreWorkIfRequested];
            [coreCall workReturned];
        }
        return answer;
    }, ^(NSDictionary *readerResult) {
        if (![coreCall claimReaderResult]) return;
        NSDictionary *held = [readerResult[@"heldCoreWork"] isKindOfClass:NSDictionary.class] ? readerResult[@"heldCoreWork"] : nil;
        const BOOL admitted = [readerResult[@"heldCoreWorkAdmitted"] isEqual:@YES] || held != nil;
        [coreCall readerReturnedAdmitted:admitted completed:held != nil];
        if (atomic_load_explicit(&self->_finishedFlag, memory_order_acquire)) return;
        if (![self matchesSnapshot:self.freshSnapshot]) {
            const BOOL unknown = [readerResult[@"acceptanceUnknown"] isEqual:@YES] ||
                [held[@"acceptanceUnknown"] isEqual:@YES] ||
                ([readerResult[@"heldCoreWorkAdmitted"] isEqual:@YES] && !held);
            [self fail:@"autoplay-identity-changed-after-retention-read" unknown:unknown evidence:readerResult]; return;
        }
        const BOOL unknown = [readerResult[@"acceptanceUnknown"] isEqual:@YES] ||
            [held[@"acceptanceUnknown"] isEqual:@YES] || (admitted && !held);
        if (!held || ![readerResult[@"available"] isEqual:@YES] || unknown) {
            [self fail:readerResult[@"reason"] ?: @"autoplay-retention-read-unknown" unknown:unknown evidence:readerResult]; return;
        }
        [self.retentionReads addObject:[held copy]];
        if (index == 0) { [self scheduleRetentionRead:1]; return; }
        const BOOL geometryExperiment=[self.candidate[@"dualDeckGeometryExperiment"]isEqual:@YES];
        if (index == 1 && (geometryExperiment||[held[@"timingRetainedEchoOnlyMissing"] isEqual:@YES]||([held[@"nativeReplayRepair"] isEqual:@YES]&&
            [held[@"retained"]isEqual:@YES]&&[held[@"recipeMetadataRetained"]isEqual:@YES]))) {
            // Observe after a bounded settling interval. The final read is explicitly
            // read-only and cannot repeat the repair if native metadata reverts.
            [self scheduleRetentionRead:2 delay:0.65];
            return;
        }
        NSDictionary *first = self.retentionReads.count > 0 ? self.retentionReads[0] : nil;
        NSDictionary *second = self.retentionReads.count > 1 ? self.retentionReads[1] : nil;
        NSDictionary *final = self.retentionReads.count > 2 ? self.retentionReads[2] : nil;
        NSDictionary *geometryReadback=final[@"dualDeckIncomingTimingReadback"];
        const BOOL outgoingReadsRetained = self.retentionReads.count == 3 &&
            [first[@"retained"]isEqual:@YES]&&[first[@"timingRetained"]isEqual:@YES]&&
            [first[@"recipeMetadataRetained"]isEqual:@YES]&&
            [second[@"retained"]isEqual:@YES]&&[second[@"timingRetained"]isEqual:@YES]&&
            [second[@"recipeMetadataRetained"]isEqual:@YES]&&
            [final[@"retained"]isEqual:@YES]&&[final[@"timingRetained"]isEqual:@YES]&&
            [final[@"recipeMetadataRetained"]isEqual:@YES];
        const BOOL retained = self.retentionReads.count == (index==2 ? 3 : 2) &&
            [first[@"retained"]isEqual:@YES]&&[first[@"timingRetained"]isEqual:@YES]&&
            [first[@"recipeMetadataRetained"]isEqual:@YES]&&
            [second[@"retained"]isEqual:@YES]&&[second[@"timingRetained"]isEqual:@YES]&&
            [second[@"recipeMetadataRetained"]isEqual:@YES]&&
            (index!=2||([final[@"retained"]isEqual:@YES]&&[final[@"timingRetained"]isEqual:@YES]&&
                [final[@"recipeMetadataRetained"]isEqual:@YES]))&&
            (!geometryExperiment||([geometryReadback[@"available"]isEqual:@YES]&&
                [geometryReadback[@"exactPairVerified"]isEqual:@YES]&&
                [geometryReadback[@"providerReturnedMapVerified"]isEqual:@YES]));
        NSDictionary *providerProjection=geometryReadback[@"providerProjection"];
        const BOOL awaitingNaturalProviderRead=geometryExperiment&&
            outgoingReadsRetained&&[self matchesSnapshot:self.freshSnapshot]&&
            [providerProjection[@"available"]isEqual:@YES]&&[providerProjection[@"exactPairMatches"]isEqual:@YES]&&
            [providerProjection[@"exactPlanMatches"]isEqual:@YES]&&[providerProjection[@"armed"]isEqual:@YES]&&
            [providerProjection[@"calls"] isEqual:@0]&&[providerProjection[@"applied"]isEqual:@0]&&
            ![providerProjection[@"returnedCopyMapVerified"]isEqual:@YES];
        if(awaitingNaturalProviderRead){
            // The exact provider lease is still armed for the future cue. Finish
            // this short verification phase without stopping it; the provider
            // callback records its own one-shot result, which the natural
            // promotion status can read later. This is pending evidence, not
            // retained or rendered audio.
            [self finish:@{@"available":@NO,@"reason":@"autoplay-dual-deck-geometry-provider-consumption-pending",
                @"retryAllowed":@NO,@"acceptanceUnknown":@NO,@"providerConsumptionPending":@YES,
                @"pendingProviderTiming":self.initialResult[@"pendingProviderTiming"]?:@{},
                @"dualDeckIncomingTimingReadback":geometryReadback?:NSNull.null,
                @"outgoingRetention":@{@"retained":@NO,@"pendingProvider":@YES,
                    @"reads":[self.retentionReads copy]},@"rendererVerified":@NO,@"effectRenderVerified":@NO}];
            return;
        }
        if(geometryExperiment&&!outgoingReadsRetained){
            [self fail:@"autoplay-dual-deck-geometry-outgoing-retention-unverified" unknown:NO
                evidence:@{@"reads":[self.retentionReads copy]}];return;
        }
        if(geometryExperiment&&!retained){
            [self fail:[geometryReadback[@"reason"] isKindOfClass:NSString.class]?
                [@"autoplay-dual-deck-geometry-" stringByAppendingString:geometryReadback[@"reason"]]:
                @"autoplay-dual-deck-geometry-readback-unverified" unknown:NO evidence:@{@"reads":[self.retentionReads copy]}];return;
        }
        BOOL timingOnlyEcho=!geometryExperiment && self.retentionReads.count==3 &&
            ([self.candidate[@"effectVariant"] isEqual:@"native-echo-out"] ||
             [self.candidate[@"effectVariant"] isEqual:@"native-echo-filter-bridge"]);
        timingOnlyEcho=timingOnlyEcho && [final[@"timingRetainedEchoOnlyMissing"] isEqual:@YES];
        for (NSDictionary *read in self.retentionReads)
            timingOnlyEcho=timingOnlyEcho && [read[@"timingRetained"] isEqual:@YES] &&
                ([read[@"timingRetainedEchoOnlyMissing"] isEqual:@YES] || [read[@"recipeMetadataRetained"] isEqual:@YES]);
        if (!retained && !timingOnlyEcho) { [self fail:@"autoplay-outgoing-retention-unverified" unknown:NO evidence:@{@"reads":[self.retentionReads copy]}]; return; }
        NSMutableDictionary *retainedReply=[@{@"available":@YES, @"reason":@"autoplay-native-transition-retained",
            @"retryAllowed":@NO, @"acceptanceUnknown":@NO,
            @"initialHeldCore":self.initialResult ?: @{},
            @"outgoingTrackInfo":self.trackInfoReceipt ?: @{},
            @"pendingProviderTiming":self.initialResult[@"pendingProviderTiming"] ?: @{},
            @"outgoingRetention":@{@"retained":@YES, @"timingRetained":@YES,
                @"recipeMetadataRetained":@(!timingOnlyEcho),
                @"retentionMode":timingOnlyEcho?@"exact-timing-without-native-echo":geometryExperiment?@"exact-provider-returned-map":@"exact-selected-recipe-map",
                @"persistentQueueIncomingFadeMapMatches":geometryReadback[@"persistentQueueRowFadeMapMatches"]?:NSNull.null,
                @"effectRenderVerified":@NO,
                @"reads":[self.retentionReads copy]},
            @"dualDeckGeometryExperiment":@(geometryExperiment),
            @"dualDeckIncomingTimingReadback":geometryReadback?:NSNull.null,
            @"rendererVerified":@NO, @"effectRenderVerified":@NO} mutableCopy];
        NSDictionary *echoDecision=[self.initialResult[@"localEchoArbitration"] isKindOfClass:NSDictionary.class]?
            self.initialResult[@"localEchoArbitration"]:nil;
        if(timingOnlyEcho) echoDecision=@{@"decision":@"substitute-local", @"reason":@"selected-timing-retained-native-echo-absent"};
        if(echoDecision)retainedReply[@"localEchoArbitration"]=echoDecision;
        [self finish:retainedReply];
    });
}

@end

@implementation SGAutoDJAutoplayHandoffCoreCall
- (instancetype)initWithOwner:(SGAutoDJAutoplayHandoffJob *)owner {
    self = [super init];
    if (self) {
        _owner = owner;
        atomic_init(&_workReturned, false);
        atomic_init(&_readerReturned, false);
        atomic_init(&_readerClaimed, false);
        atomic_init(&_released, false);
    }
    return self;
}
- (void)releaseOnce {
    if (!atomic_exchange_explicit(&_released, true, memory_order_acq_rel)) [self.owner endCoreCall];
}
- (void)workReturned {
    atomic_store_explicit(&_workReturned, true, memory_order_release);
    if (atomic_load_explicit(&_readerReturned, memory_order_acquire)) [self releaseOnce];
}
- (BOOL)claimReaderResult {
    return !atomic_exchange_explicit(&_readerClaimed, true, memory_order_acq_rel);
}
- (void)readerReturnedAdmitted:(BOOL)admitted completed:(BOOL)completed {
    atomic_store_explicit(&_readerReturned, true, memory_order_release);
    if (completed) atomic_store_explicit(&_workReturned, true, memory_order_release);
    if (!admitted || atomic_load_explicit(&_workReturned, memory_order_acquire)) [self releaseOnce];
}
@end

void SGAutoDJAutoplaySubmitRecipe(NSDictionary *candidate, NSDictionary *(^snapshot)(void),
    SGAutoDJAutoplayHandoffCompletion completion) {
    if (!completion) return;
    void (^submitOnMain)(void) = ^{
        if (SGAutoDJActiveAutoplayHandoff) {
            completion(@{@"available":@NO, @"reason":@"autoplay-handoff-already-in-flight",
                @"invoked":@NO, @"retryAllowed":@YES, @"acceptanceUnknown":@NO,
                @"rendererVerified":@NO, @"effectRenderVerified":@NO});
            return;
        }
        const uint64_t current = atomic_load_explicit(&SGAutoDJAutoplayHandoffGeneration, memory_order_acquire);
        if (current == UINT64_MAX) {
            completion(@{@"available":@NO, @"reason":@"autoplay-handoff-generation-exhausted",
                @"retryAllowed":@NO, @"acceptanceUnknown":@NO,
                @"rendererVerified":@NO, @"effectRenderVerified":@NO});
            return;
        }
        SGAutoDJAutoplayHandoffJob *job = [SGAutoDJAutoplayHandoffJob new];
        job.generation = current + 1;
        atomic_store_explicit(&SGAutoDJAutoplayHandoffGeneration, job.generation, memory_order_release);
        [job initializeCancellation];
        NSMutableDictionary *ownedCandidate = [candidate isKindOfClass:NSDictionary.class] ? [candidate mutableCopy] : [NSMutableDictionary new];
        NSMutableDictionary *ownedOccurrence = [ownedCandidate[@"occurrence"] isKindOfClass:NSDictionary.class] ?
            [ownedCandidate[@"occurrence"] mutableCopy] : [NSMutableDictionary new];
        for (NSString *key in @[@"sessionID", @"contextURI", @"playbackID", @"controlRevision",
                                @"outgoingURI", @"outgoingUID", @"incomingURI", @"incomingUID"]) {
            if (ownedOccurrence[key] && [ownedOccurrence[key] respondsToSelector:@selector(copy)])
                ownedOccurrence[key] = [ownedOccurrence[key] copy];
        }
        job.occurrence = [ownedOccurrence copy];
        ownedCandidate[@"occurrence"] = job.occurrence;
        for (NSString *key in @[@"recipe", @"recipeSHA256", @"positionSeconds", @"outgoingSourceDurationMs", @"deadline",
                                @"startAms", @"startBms", @"durationMs"]) {
            if (ownedCandidate[key] && [ownedCandidate[key] respondsToSelector:@selector(copy)])
                ownedCandidate[key] = [ownedCandidate[key] copy];
        }
        job.candidate = [ownedCandidate copy];
        job.snapshot = [snapshot copy];
        job.completion = [completion copy];
        job.revision = [job.occurrence[@"controlRevision"] unsignedLongLongValue];
        job.retentionReads = [NSMutableArray arrayWithCapacity:3];
        SGAutoDJActiveAutoplayHandoff = job;
        [job start];
    };
    if (NSThread.isMainThread) submitOnMain();
    else dispatch_async(dispatch_get_main_queue(), submitOnMain);
}
