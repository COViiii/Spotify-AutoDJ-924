// Normal-master rolling lookahead uses the existing native transport fixtures.
#define main baseline_future_runtime_main
#import "future-runtime.m"
#undef main
#import "../../tweak/Sources/Shared/AutoMix/SGAutoDJOrderedQueue.h"
#import "../../tweak/Sources/Shared/AutoMix/SGAutoDJQueueWitness.h"
#import "../../tweak/Sources/Shared/AutoMix/SGAutoDJSourceDurationProbe.h"
#import "../../tweak/Sources/Shared/AutoMix/SGAutoDJTrackDuration.h"
#import "../../tweak/Sources/Shared/AutoMix/SGAutoDJPrerequisiteReadArbiter.h"
#import "../../tweak/Sources/Shared/AutoMix/SGAutoDJModeLease.h"
#import "../../tweak/Sources/Shared/AutoMix/SGAutoDJRecipeLease.h"
#import "../../tweak/Sources/Shared/AutoMix/SGAutoDJFuturePair.h"
#import "../../tweak/Sources/Shared/AutoMix/SGAutoDJPairClaims.h"
#import "../../tweak/Sources/Shared/AutoMix/SGAutoDJLiveOutgoingEcho.h"
#include <math.h>
#if SG_DRIVER
extern BOOL SGAutoDJDiagnosticNativeReverbAuditionRouteAllowed(NSDictionary *plan,NSDictionary *snapshot,
    BOOL hasAutoplaySubmitter,double now);
#endif
#if SG_DRIVER
extern BOOL SGAutoDJDiagnosticSourceMismatchRetryReady(NSDictionary *receipt,NSDictionary *snapshot,
    NSDictionary *plan,double now,BOOL retryAlreadyUsed);
#endif
@interface SGAutoDJStreamingRuntime (MixingPresentationVerification)
- (void)updateMixingPresentation:(NSDictionary *)snapshot;
- (void)prepareUpcomingCandidates:(NSDictionary *)snapshot now:(double)now;
- (id)readCandidates:(NSData *)request response:(void (^)(NSData *))response;
- (void)automaticTick:(NSDictionary *)snapshot now:(double)now;
- (void)observeInheritedManualTransition:(NSDictionary *)snapshot now:(double)now;
- (BOOL)firstPairHoldIncomingMode:(NSDictionary *)snapshot now:(double)now;
- (void)automaticPreflight:(NSDictionary *)snapshot now:(double)now;
- (void)reconcileOwnership:(NSDictionary *)snapshot;
- (BOOL)automaticCleanupTargetIsAtOrBehindHead:(NSDictionary *)target snapshot:(NSDictionary *)snapshot;
- (void)automaticRecordQueue:(NSDictionary *)queue snapshot:(NSDictionary *)snapshot now:(double)now;
- (NSDictionary *)currentRecipeRefreshCandidateWithError:(NSString **)error;
- (NSDictionary *)futureSupervisor:(NSDictionary *)snapshot;
- (BOOL)stageTypedControlChangeCleanup:(NSString *)kind;
- (void)invalidateForTypedControlChange:(NSString *)kind controlRevision:(NSNumber *)revision;
- (void)discardTypedControlChangeCleanup;
- (BOOL)observeQueueWitnessForTypedControlChange:(NSDictionary *)snapshot;
- (NSDictionary *)currentRecipeRefreshRestorationCandidateWithError:(NSString **)error;
- (void)completeFirstRefreshCleanup:(NSDictionary *)result candidate:(NSDictionary *)candidate;
- (BOOL)beginInheritedQueueReplay:(NSDictionary *)snapshot now:(double)now;
- (void)futureDispatch:(NSDictionary *)action snapshot:(NSDictionary *)snapshot;
- (void)automaticCompleteAction:(NSDictionary *)action result:(NSDictionary *)result snapshot:(NSDictionary *)snapshot now:(double)now error:(NSString *)error;
- (void)automaticStopForControl:(NSString *)reason;
- (void)automaticDrainTick:(NSDictionary *)snapshot now:(double)now;
- (NSArray *)futureNativeBinding:(NSDictionary *)snapshot;
- (NSArray *)futureLeaseRecords:(NSDictionary *)queue snapshot:(NSDictionary *)snapshot;
@end
#if SG_DRIVER
extern NSArray *SGAutoDJDiagnosticModeLeaseRecords(NSDictionary *snapshot,NSArray *records,double now);
#endif
static NSString *FUB=@"B-uid",*FUC=@"C-uid";
static int GIDOffset;
static NSMutableDictionary *refreshCleanupAnswer(NSDictionary *candidate,NSString *outcome);
static SGAutoDJModeLease*acknowledgedIncomingModeLease(Fixture*f,NSDictionary**transactionMap);
#if SG_DRIVER
extern NSString *SGAutoDJDiagnosticCanonicalWriteBlock(NSDictionary *snapshot,NSString *uri,NSString *uid,double now);
#endif
static NSData*automaticQueueData(Fixture*f,NSDictionary*b,NSDictionary*c){NSMutableData*q=NSMutableData.data;integer(q,1,UINT64_MAX);bytes(q,2,provided(f.state[@"uri"],f.state[@"uid"],f.state[@"metadata"]));bytes(q,3,provided(FB,FUB,b));bytes(q,3,provided(FC,FUC,c));return q;}
static NSData*automaticQueueDataWithCurrent(Fixture*f,NSDictionary*current,NSDictionary*b,NSDictionary*c){NSMutableData*q=NSMutableData.data;integer(q,1,UINT64_MAX);bytes(q,2,provided(f.state[@"uri"],f.state[@"uid"],current));if(b)bytes(q,3,provided(f.state[@"nextURI"],f.state[@"nextUID"],b));if(c)bytes(q,3,provided(FC,FUC,c));return q;}
static NSData*automaticProvidedBy(NSString*uri,NSString*uid,NSDictionary*map,NSString*provider){NSMutableData*t=NSMutableData.data,*p=NSMutableData.data;text(t,1,uri);text(t,2,uid);for(NSString*k in map){NSMutableData*e=NSMutableData.data;text(e,1,k);text(e,2,map[k]);bytes(t,3,e);}bytes(p,1,t);text(p,4,provider);return p;}
static NSDictionary*inheritedModeQueueWitness(Fixture*f,NSDictionary*current,NSDictionary*next){
 NSMutableData*wire=NSMutableData.data;integer(wire,1,119);
 bytes(wire,2,automaticProvidedBy(f.state[@"uri"],f.state[@"uid"],current,@"context"));
 bytes(wire,3,automaticProvidedBy(f.state[@"nextURI"],f.state[@"nextUID"],next,@"queue"));
 NSString*error=nil;NSDictionary*decoded=SGAutoDJOrderedQueueDecode(wire,f.state[@"uri"],f.state[@"uid"],&error);
 check(decoded!=nil&&error.length==0,"inherited-mode fixture decodes exact context-current/manual-queue-next wire rows");
 if(!decoded)return @{};NSMutableDictionary*w=[decoded mutableCopy];w[@"setQueueSourceWire"]=wire;w[@"acceptedGeneration"]=@119;w[@"receivedAt"]=@(f.now);w[@"boundIdentity"]=@[
  f.state[@"sessionID"],f.state[@"contextURI"],f.state[@"playbackID"],f.state[@"uri"],f.state[@"uid"],f.state[@"controlRevision"]];return [w copy];
}
#if SG_DRIVER
static NSData*inheritedReplayQueueWire(Fixture*f,NSDictionary*current,NSArray*currentKeys,NSDictionary*next,NSArray*nextKeys){
 NSMutableData*q=NSMutableData.data;integer(q,1,UINT64_MAX);
 NSArray*rows=@[@[f.state[@"uri"],f.state[@"uid"],current,currentKeys,@"context"],
                 @[f.state[@"nextURI"],f.state[@"nextUID"],next,nextKeys,@"queue"]];NSUInteger index=0;
 for(NSArray*rowSpec in rows){
  NSMutableData*t=NSMutableData.data,*p=NSMutableData.data;text(t,1,rowSpec[0]);text(t,2,rowSpec[1]);
  for(NSString*k in rowSpec[3]){NSMutableData*e=NSMutableData.data;text(e,1,k);text(e,2,rowSpec[2][k]);bytes(t,3,e);}
  bytes(p,1,t);text(p,4,rowSpec[4]);bytes(q,index++?3:2,p);
 }
 return q;
}
#endif
static NSData*durationDataForURIs(NSArray*uris){NSMutableData*g=NSMutableData.data,*r=NSMutableData.data;integer(g,1,10);const char*alphabet="0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";for(NSString*uri in uris){unsigned __int128 value=0;for(NSUInteger i=14;i<uri.length;++i){const char*digit=strchr(alphabet,(char)[uri characterAtIndex:i]);if(!digit)return NSData.data;value=value*62+(unsigned)(digit-alphabet);}uint8_t gid[16]={0};for(int i=15;i>=0;--i){gid[i]=(uint8_t)value;value>>=8;}NSMutableData*t=NSMutableData.data,*h=NSMutableData.data,*a=NSMutableData.data,*e=NSMutableData.data;bytes(t,1,[NSData dataWithBytes:gid length:16]);integer(t,7,800000);text(t,36,uri);integer(h,1,1);integer(h,3,200);text(a,1,@"type.googleapis.com/spotify.metadata.Track");bytes(a,2,t);text(e,1,uri);bytes(e,2,h);bytes(e,3,a);bytes(g,2,e);}bytes(r,1,g);return r;}
static NSData*automaticDurationData(void){return durationDataForURIs(@[FB,FC]);}
#define queueData automaticQueueData
#define durationData automaticDurationData
static NSMutableDictionary*cleanUpdate(Call*c){NSMutableDictionary*m=[update(c.payload)[@"metadata"]mutableCopy];[m removeObjectForKey:TransactionKey];return m;}
static void offerFuturePlan(Fixture*f,NSUInteger call,NSUInteger fetch,NSDictionary*b,NSDictionary*c){
 [f.runtime tick];replyAt(f,call,queueData(f,b,c));fetchReplyAt(f,fetch,mixabilityForPair(1,1,FB,FC));fetchReplyAt(f,fetch+1,durationData());replyAt(f,call+1,computedFutureChoice());replyAt(f,call+2,queueData(f,b,c));
}
static void autoThroughRecipe(Fixture*f,NSUInteger call,NSUInteger fetch,NSDictionary*b,NSDictionary*c){
 offerFuturePlan(f,call,fetch,b,c);
 check(f.transport.calls.count>call+3&&[f.transport.calls[call+3].method isEqual:@"UpdateContextTrack"],"automatic future recipe publication");
}
static Fixture*automaticFixture(void){FB=@"spotify:track:0000000000000000000001";FC=@"spotify:track:0000000000000000000002";FUB=@"B-uid";FUC=@"C-uid";GIDOffset=0;Fixture*f=futureFixture();f.state[@"diagnosticFuturePairExclusive"]=@NO;f.state[@"automaticFuturePairScheduling"]=@YES;return f;}
static void testUpcomingPairCache(void) {
    Fixture *fixture=automaticFixture();
    NSMutableDictionary *snapshot=[[fixture snapshot] mutableCopy];
    snapshot[@"preserveUpcomingGapless"]=@YES;
    check(![[fixture.runtime futureSupervisor:snapshot][@"playing"] boolValue],
          "native lookahead leaves a marked upcoming gapless album pair alone");
    [snapshot removeObjectForKey:@"preserveUpcomingGapless"];
    snapshot[@"prefetchUpcomingTracks"]=@YES;
    NSString *fourth=@"spotify:track:0000000000000000000003";
    NSMutableArray *rows=[NSMutableArray array];
    for (NSString *uri in @[FB, FC, fourth])
        [rows addObject:@{@"uri":uri,@"kind":@"track",@"structurallyComplete":@YES,
                          @"metadata":@{@"duration":@"120000"}}];
    NSMutableDictionary *queue=[@{@"currentURI":snapshot[@"uri"],@"receivedAt":@(fixture.now),
                                  @"nextTracks":rows} mutableCopy];
    snapshot[@"orderedQueueWitness"]=queue;
    dispatch_semaphore_t measured=dispatch_semaphore_create(0);
    fixture.runtime.prepareTrackEdges=^(NSString *uri,double duration) {
        if ([uri isEqual:fourth] && duration==120.) dispatch_semaphore_signal(measured);
    };
    [fixture.runtime prepareUpcomingCandidates:snapshot now:fixture.now];
    check(fixture.transport.calls.count==2,"prefetch two adjacent pairs across the three queued tracks");
    check(dispatch_semaphore_wait(measured,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC))==0,
          "speculative edge prep receives track duration in seconds on the worker queue");
    if (fixture.transport.calls.count!=2) return;
    NSData *bc=SGAutoDJComputedTransitionsRequest(FB,FC,1,1,NULL);
    NSData *cd=SGAutoDJComputedTransitionsRequest(FC,fourth,1,1,NULL);
    NSData *fixtureResponse=[@"native analysis" dataUsingEncoding:NSUTF8StringEncoding];
    Call *first=fixture.transport.calls[0];
    Call *second=fixture.transport.calls[1];
    Call *abandoned=[first.payload isEqual:cd]?first:second;
    Call *retained=abandoned==first?second:first;
    check([retained.payload isEqual:bc] && [abandoned.payload isEqual:cd],"speculative requests use the actual adjacent URIs");
    [fixture.runtime prepareUpcomingCandidates:snapshot now:fixture.now];
    check(fixture.transport.calls.count==2,"repeated queue report coalesces both speculative reads");
    queue[@"nextTracks"]=[rows subarrayWithRange:NSMakeRange(0,2)];
    [fixture.runtime prepareUpcomingCandidates:snapshot now:fixture.now];
    abandoned.reply(fixtureResponse);
    retained.reply(fixtureResponse);
    pump(.03);
    __block NSData *observed=nil;
    [fixture.runtime readCandidates:bc response:^(NSData *response){ observed=response; }];
    check([observed isEqual:fixtureResponse] && fixture.transport.calls.count==2,
          "ready native bytes are reused for the surviving pair");
    observed=nil;
    [fixture.runtime readCandidates:cd response:^(NSData *response){ observed=response; }];
    check(!observed && fixture.transport.calls.count==3,"removed pair's late response cannot repopulate the cache");
}

static void testQueueWitnessSnapshotOwnership(void){
 Fixture*enabled=automaticFixture();enabled.exerciseQueueWitnessOwnership=YES;
 NSDictionary*enabledStatus=enabled.runtime.status;
 check(enabledStatus&&enabled.snapshotProviderReads==1,"runtime status snapshot completes without recursing through queue-witness status");
 Fixture*owned=automaticFixture();autoThroughRecipe(owned,0,0,@{ @"B-only":@"preserve" },@{ @"C-only":@"preserve" });
 owned.state[@"enabled"]=@NO;owned.exerciseQueueWitnessOwnership=YES;
 NSUInteger before=owned.snapshotProviderReads;NSDictionary*ownedStatus=owned.runtime.status;NSDictionary*ownedSnapshot=[owned snapshot];
 check(ownedStatus&&owned.snapshotProviderReads==before+2,"disabled runtime status snapshot remains bounded after recipe ownership");
 check([owned.runtime hasOwnedRecipeOrModeLease]&&[ownedSnapshot[@"canonicalWitnessActive"]boolValue],"snapshot provider keeps canonical witness active for outstanding owned cleanup while AutoDJ is off");
 Fixture*debt=automaticFixture();debt.state[@"enabled"]=@NO;debt.exerciseQueueWitnessOwnership=YES;
 [debt.runtime setValue:@YES forKey:@"firstRefreshCleanupDebt"];
 NSDictionary*debtStatus=debt.runtime.status;NSDictionary*debtSnapshot=[debt snapshot];
 check(debtStatus&&[debtSnapshot[@"canonicalWitnessActive"]boolValue],"snapshot provider retains witness for native refresh cleanup debt with empty track lease ledgers");
 [debt.runtime setValue:@NO forKey:@"firstRefreshCleanupDebt"];
 check(![debt.runtime hasOwnedRecipeOrModeLease],"verified cleanup release removes the snapshot ownership hold");
}
#if SG_DRIVER
static NSDictionary *modeLeaseQueueWitness(Fixture *f,NSDictionary *currentMap,NSString *canonicalOverride,double age){
 NSDictionary*s=[f snapshot];NSData*wire=automaticQueueDataWithCurrent(f,currentMap,@{ModeKey:@"auto"},@{@"next-only":@"keep"});
 NSDictionary*decoded=SGAutoDJOrderedQueueDecode(wire,s[@"uri"],s[@"uid"],NULL);
 if(!decoded)return @{};NSMutableDictionary*w=[decoded mutableCopy];w[@"setQueueSourceWire"]=wire;
 w[@"acceptedGeneration"]=@77;w[@"receivedAt"]=@(f.now-age);w[@"boundIdentity"]=[f.runtime futureNativeBinding:s];
 if(canonicalOverride)w[@"currentCanonicalMode"]=canonicalOverride;return [w copy];
}
static void testFreshExactQueueCurrentBaselineForModeLease(void){
 Fixture*f=automaticFixture();f.state[@"enabled"]=@YES;NSDictionary*s=[f snapshot];
 NSDictionary*authoritative=@{@"queue-current":@"keep"};NSDictionary*w=modeLeaseQueueWitness(f,authoritative,nil,0);
 f.state[@"orderedQueueWitness"]=w;s=[f snapshot];
 NSDictionary*staleCurrent=@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"uri":s[@"uri"],@"uid":s[@"uid"],
  @"metadata":@{@"player-projection":@"discard"},@"canonicalMode":@"unknown"};
 NSDictionary*incoming=@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"uri":s[@"nextURI"],@"uid":s[@"nextUID"],
  @"metadata":@{@"old-next":@"discard"},@"canonicalMode":@"absent"};
 NSArray*base=@[staleCurrent,incoming];NSArray*records=SGAutoDJDiagnosticModeLeaseRecords(s,base,f.now);
 f.state[@"trackRecords"]=base;s=[f snapshot];
 check(SGAutoDJDiagnosticCanonicalWriteBlock(s,OutURI,@"out-uid",f.now)==nil,
       "cleanup accepts exact fresh canonical queue absence despite the stale unknown player projection");
 f.state[@"orderedQueueWitness"]=modeLeaseQueueWitness(f,@{ModeKey:@"user"},nil,0);s=[f snapshot];
 check(SGAutoDJDiagnosticCanonicalWriteBlock(s,OutURI,@"out-uid",f.now)!=nil,
       "cleanup still refuses a conflicting canonical queue mode");
 f.state[@"orderedQueueWitness"]=modeLeaseQueueWitness(f,authoritative,nil,2);s=[f snapshot];
 check(SGAutoDJDiagnosticCanonicalWriteBlock(s,OutURI,@"out-uid",f.now)!=nil,
       "cleanup still refuses a stale authoritative queue baseline");
 f.state[@"orderedQueueWitness"]=w;s=[f snapshot];
 NSDictionary*current=records[0];
 check([current[@"metadata"]isEqual:authoritative]&&[current[@"canonicalMode"]isEqual:@"absent"],
       "fresh exact complete transaction-free CURRENT map replaces only stale player projection and supplies absent mode baseline");
 SGAutoDJModeLease*lease=[SGAutoDJModeLease new];check([lease reconcileEnabled:YES sessionID:s[@"sessionID"] contextURI:s[@"contextURI"] records:records error:NULL],
       "fresh current queue witness yields a valid exact lease observation set");NSString*error=nil;
 NSNumber*token=[lease registerOutgoingModeWhenRecipeSubmitted:current error:&error];
 check(token&&[[lease priorModeForOwnedTrack:current]isEqual:NSNull.null],
       "absent outgoing lease preserves authoritative whole CURRENT map, never merges stale player metadata");

 Fixture*autoFixture=automaticFixture();autoFixture.state[@"enabled"]=@YES;NSDictionary*as=[autoFixture snapshot];
 NSDictionary*autoMap=@{ModeKey:@"auto"};autoFixture.state[@"orderedQueueWitness"]=modeLeaseQueueWitness(autoFixture,autoMap,nil,0);as=[autoFixture snapshot];
 NSDictionary*autoCurrent=@{@"sessionID":as[@"sessionID"],@"contextURI":as[@"contextURI"],@"uri":as[@"uri"],@"uid":as[@"uid"],@"metadata":@{@"stale":@"yes"},@"canonicalMode":@"unknown"};
 NSDictionary*autoIncoming=@{@"sessionID":as[@"sessionID"],@"contextURI":as[@"contextURI"],@"uri":as[@"nextURI"],@"uid":as[@"nextUID"],@"metadata":@{},@"canonicalMode":@"absent"};
 NSArray*autoRecords=SGAutoDJDiagnosticModeLeaseRecords(as,@[autoCurrent,autoIncoming],autoFixture.now);SGAutoDJModeLease*autoLease=[SGAutoDJModeLease new];
 [autoLease reconcileEnabled:YES sessionID:as[@"sessionID"] contextURI:as[@"contextURI"] records:autoRecords error:NULL];error=nil;
 check(![autoLease registerOutgoingModeWhenRecipeSubmitted:autoRecords[0] error:&error]&&!error,
       "fresh exact CURRENT auto baseline is borrowed without creating a Vitrine-owned mode write");

 for(NSDictionary*caseInfo in @[
   @{ @"name":@"stale",@"map":authoritative,@"override":NSNull.null,@"age":@2},
   @{ @"name":@"canonical-mismatch",@"map":authoritative,@"override":@"auto",@"age":@0},
   @{ @"name":@"transaction",@"map":@{TransactionKey:@"foreign"},@"override":NSNull.null,@"age":@0},
   @{ @"name":@"conflict",@"map":@{@"automix.mode_on_tracks":@"false"},@"override":NSNull.null,@"age":@0}]){
  Fixture*bad=automaticFixture();bad.state[@"enabled"]=@YES;NSDictionary*bs=[bad snapshot];
  NSString*override=caseInfo[@"override"]==NSNull.null?nil:caseInfo[@"override"];
  bad.state[@"orderedQueueWitness"]=modeLeaseQueueWitness(bad,caseInfo[@"map"],override,[caseInfo[@"age"]doubleValue]);bs=[bad snapshot];
  NSDictionary*bc=@{@"sessionID":bs[@"sessionID"],@"contextURI":bs[@"contextURI"],@"uri":bs[@"uri"],@"uid":bs[@"uid"],@"metadata":@{@"player-projection":@"keep"},@"canonicalMode":@"unknown"};
  NSDictionary*bi=@{@"sessionID":bs[@"sessionID"],@"contextURI":bs[@"contextURI"],@"uri":bs[@"nextURI"],@"uid":bs[@"nextUID"],@"metadata":@{},@"canonicalMode":@"absent"};
  NSArray*br=SGAutoDJDiagnosticModeLeaseRecords(bs,@[bc,bi],bad.now);SGAutoDJModeLease*bl=[SGAutoDJModeLease new];
  BOOL valid=[bl reconcileEnabled:YES sessionID:bs[@"sessionID"] contextURI:bs[@"contextURI"] records:br error:NULL];error=nil;
  NSNumber*badToken=valid?[bl registerOutgoingModeWhenRecipeSubmitted:br[0] error:&error]:nil;
  check(!badToken&&[br[0][@"canonicalMode"]isEqual:@"unknown"],
        [[NSString stringWithFormat:@"%@ current mode evidence fails closed",caseInfo[@"name"]] UTF8String]);
 }
 Fixture*duplicate=automaticFixture();duplicate.state[@"enabled"]=@YES;NSDictionary*ds=[duplicate snapshot];
 duplicate.state[@"orderedQueueWitness"]=modeLeaseQueueWitness(duplicate,authoritative,nil,0);ds=[duplicate snapshot];
 NSDictionary*dc=@{@"sessionID":ds[@"sessionID"],@"contextURI":ds[@"contextURI"],@"uri":ds[@"uri"],@"uid":ds[@"uid"],@"metadata":@{},@"canonicalMode":@"unknown"};
 NSDictionary*di=@{@"sessionID":ds[@"sessionID"],@"contextURI":ds[@"contextURI"],@"uri":ds[@"nextURI"],@"uid":ds[@"nextUID"],@"metadata":@{},@"canonicalMode":@"absent"};
 NSArray*dupRecords=SGAutoDJDiagnosticModeLeaseRecords(ds,@[dc,dc,di],duplicate.now);
 check([dupRecords[0][@"canonicalMode"]isEqual:@"unknown"]&&[dupRecords[1][@"canonicalMode"]isEqual:@"unknown"],
       "duplicate exact CURRENT player occurrences are not repaired from one queue witness");
}
static void testModeCleanupDiagnosticSeparatesDispatchAckAndEcho(void){
 Fixture*f=automaticFixture();f.state[@"enabled"]=@NO;NSDictionary*s=[f snapshot];
 NSDictionary*baseMap=@{@"native-keep":@"yes"};
 NSDictionary*row=@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],
  @"uri":s[@"uri"],@"uid":s[@"uid"],@"metadata":baseMap,@"canonicalMode":@"absent"};
 f.state[@"trackRecords"]=@[row];
 NSMutableDictionary*w=[modeLeaseQueueWitness(f,baseMap,@"absent",0)mutableCopy];
 w[@"currentCanonicalMode"]=@"absent";f.state[@"orderedQueueWitness"]=[w copy];s=[f snapshot];
 NSDictionary*idle=f.runtime.status[@"diagnosticModeCleanup"];
 check([idle[@"operationKind"]isEqual:@""]&&![idle[@"acknowledged"]boolValue]&&
       [idle[@"owned"]unsignedIntegerValue]==0,
       "mode cleanup diagnostics distinguish no restoration operation from an outstanding lease");

 [f.runtime setValue:@{@"operationID":@17,@"kind":@"restore"} forKey:@"modeOperation"];
 [f.runtime setValue:@YES forKey:@"pending"];[f.runtime setValue:@YES forKey:@"restoring"];
 [f.runtime setValue:@NO forKey:@"modeAcknowledged"];
 NSDictionary*sent=f.runtime.status[@"diagnosticModeCleanup"];
 check([sent[@"operationKind"]isEqual:@"restore"]&&[sent[@"operationID"]unsignedIntegerValue]==17&&
       ![sent[@"acknowledged"]boolValue]&&[sent[@"queueWitnessFreshBoundComplete"]boolValue],
       "sent mode restore is visible separately from ACK and fresh post-write queue witness");
 [f.runtime setValue:@YES forKey:@"modeAcknowledged"];
 w=[w mutableCopy];w[@"receivedAt"]=@(f.now-2);f.state[@"orderedQueueWitness"]=[w copy];
 NSDictionary*ackedStale=f.runtime.status[@"diagnosticModeCleanup"];
 check([ackedStale[@"acknowledged"]boolValue]&&![ackedStale[@"queueWitnessFreshBoundComplete"]boolValue]&&
       [ackedStale[@"queueCanonicalMode"]isEqual:@"unknown"],
       "restore ACK without a fresh exact queue echo remains explicitly unverified");
 f.now+=.1;f.state[@"orderedQueueWitness"]=modeLeaseQueueWitness(f,baseMap,@"absent",0);
 NSDictionary*echo=f.runtime.status[@"diagnosticModeCleanup"];
 check([echo[@"acknowledged"]boolValue]&&[echo[@"queueWitnessFreshBoundComplete"]boolValue]&&
       [echo[@"queueCanonicalMode"]isEqual:@"absent"]&&
       ![echo[@"queueCurrentHasMode"]boolValue]&&![echo[@"queueCurrentHasTransaction"]boolValue]&&
       [echo[@"exactCurrentPlayerRows"]unsignedIntegerValue]==1,
       "post-ACK diagnostic exposes the fresh exact absent-mode echo and unique current row needed to settle cleanup");
}
#endif
static Fixture *fixtureWithOwnedOutgoingModeAndRecipe(void){
 Fixture*f=automaticFixture();[f enableTransactions];f.state[@"enabled"]=@YES;
 NSDictionary*base=@{@"sessionID":f.state[@"sessionID"],@"contextURI":f.state[@"contextURI"],
  @"uri":f.state[@"uri"],@"uid":f.state[@"uid"],@"metadata":@{@"A-only":@"preserve"},@"canonicalMode":@"absent"};
 NSDictionary*next=record(f,FB,FUB,@{@"B-only":@"preserve"});NSArray*records=@[base,next];
 SGAutoDJModeLease*modes=[SGAutoDJModeLease new];NSString*error=nil;
 check([modes reconcileEnabled:YES sessionID:f.state[@"sessionID"] contextURI:f.state[@"contextURI"] records:records error:&error],
       "mode-cleanup fixture starts from exact complete A/B metadata");
 NSDictionary*modeOp=[modes nextOperationForIncomingTrack:base error:&error];
 check([modeOp[@"kind"]isEqual:@"set"]&&[modeOp[@"metadata"][ModeKey]isEqual:@"auto"],
       "mode-cleanup fixture owns its outgoing auto-mode update");
 [modes completeOperationID:modeOp[@"operationID"] outcome:SGAutoDJModeLeaseAcknowledged];
 NSMutableDictionary*aAuto=[base mutableCopy];NSMutableDictionary*aAutoMap=[base[@"metadata"]mutableCopy];aAutoMap[ModeKey]=@"auto";aAuto[@"metadata"]=[aAutoMap copy];aAuto[@"canonicalMode"]=@"auto";
 records=@[aAuto,next];check([modes reconcileEnabled:YES sessionID:f.state[@"sessionID"] contextURI:f.state[@"contextURI"] records:records error:&error],
       "mode lease observes its exact acknowledged auto echo");
 SGAutoDJRecipeLease*recipes=[SGAutoDJRecipeLease new];
 check([recipes reconcileEnabled:YES sessionID:f.state[@"sessionID"] contextURI:f.state[@"contextURI"] records:records error:&error],
       "recipe-cleanup fixture observes the same complete outgoing map");
 NSNumber*recipeToken=[recipes registerOutgoingRecipe:aAuto desiredRecipe:@"owned-A-recipe" error:&error];
 check(recipeToken!=nil,"recipe-cleanup fixture owns its outgoing recipe update");
 [recipes completeOperationID:recipeToken outcome:SGAutoDJRecipeLeaseAcknowledged];
 NSMutableDictionary*aBoth=[aAuto mutableCopy];NSMutableDictionary*aBothMap=[aAuto[@"metadata"]mutableCopy];aBothMap[RecipeKey]=@"owned-A-recipe";aBoth[@"metadata"]=[aBothMap copy];
 records=@[aBoth,next];check([recipes reconcileEnabled:YES sessionID:f.state[@"sessionID"] contextURI:f.state[@"contextURI"] records:records error:&error],
       "recipe lease observes its exact acknowledged recipe echo");
 check([modes reconcileEnabled:YES sessionID:f.state[@"sessionID"] contextURI:f.state[@"contextURI"] records:records error:&error],
       "mode lease retains its exact owned mode while the recipe is also present");
 f.state[@"metadata"]=aBothMap;f.state[@"trackRecords"]=records;
 [f.runtime setValue:modes forKey:@"modes"];[f.runtime setValue:recipes forKey:@"recipes"];
 return f;
}
static void testOffCleanupRestoresModeBeforeRecipeWhileExactRowExists(void){
 Fixture*f=fixtureWithOwnedOutgoingModeAndRecipe();
 f.state[@"enabled"]=@NO;[f.runtime tick];pump(.01);
 check(f.transport.calls.count==1&&[f.transport.calls[0].method isEqual:@"UpdateContextTrack"],
       "OFF cleanup sends one mode restore before recipe cleanup can age out the outgoing occurrence");
 Call*modeRestore=f.transport.calls.count?f.transport.calls[0]:nil;NSDictionary*modeUpdate=modeRestore?update(modeRestore.payload):@{};
 NSDictionary*modeMap=modeUpdate[@"metadata"];
 check([modeUpdate[@"uri"]isEqual:f.state[@"uri"]]&&[modeUpdate[@"uid"]isEqual:f.state[@"uid"]]&&
       !modeMap[ModeKey]&&[modeMap[RecipeKey]isEqual:@"owned-A-recipe"]&&[modeMap[@"A-only"]isEqual:@"preserve"],
       "mode restore mutates only its key and preserves the still-owned recipe and unrelated metadata");
 futureRespond(f,modeRestore,contextResult(0,nil));
 SGAutoDJModeLease*modes=[f.runtime valueForKey:@"modes"];NSDictionary*modeStatus=[modes status];
 check([modeStatus[@"owned"]unsignedIntegerValue]==1&&f.transport.calls.count==1,
       "mode restore ACK alone does not release ownership or start recipe cleanup");
 NSMutableDictionary*modeEcho=[modeMap mutableCopy];[modeEcho removeObjectForKey:TransactionKey];
 f.state[@"metadata"]=modeEcho;f.state[@"trackRecords"]=@[record(f,f.state[@"uri"],f.state[@"uid"],modeEcho),record(f,FB,FUB,@{@"B-only":@"preserve"})];
 [f.runtime tick];pump(.02);
 modeStatus=[modes status];
 check([modeStatus[@"owned"]unsignedIntegerValue]==0&&
       [modeStatus[@"restored"]unsignedIntegerValue]==1&&f.transport.calls.count==2,
       "fresh exact absent-mode echo settles the mode lease before the recipe restore is dispatched");
 Call*recipeRestore=f.transport.calls[1];NSDictionary*recipeUpdate=update(recipeRestore.payload);NSDictionary*recipeMap=recipeUpdate[@"metadata"];
 check([recipeRestore.method isEqual:@"UpdateContextTrack"]&&!recipeMap[RecipeKey]&&!recipeMap[ModeKey]&&
       [recipeMap[@"A-only"]isEqual:@"preserve"],
       "subsequent recipe cleanup preserves the newly restored absent mode and unrelated values");
 futureRespond(f,recipeRestore,contextResult(0,nil));
 SGAutoDJRecipeLease*recipes=[f.runtime valueForKey:@"recipes"];NSDictionary*recipeStatus=[recipes status];
 check([recipeStatus[@"owned"]unsignedIntegerValue]==1,
       "recipe restore ACK alone still awaits its own authoritative echo");
 NSMutableDictionary*recipeEcho=[recipeMap mutableCopy];[recipeEcho removeObjectForKey:TransactionKey];
 f.state[@"metadata"]=recipeEcho;f.state[@"trackRecords"]=@[record(f,f.state[@"uri"],f.state[@"uid"],recipeEcho),record(f,FB,FUB,@{@"B-only":@"preserve"})];
 [f.runtime tick];pump(.02);
 recipeStatus=[recipes status];
 check([recipeStatus[@"owned"]unsignedIntegerValue]==0&&
       [recipeStatus[@"restored"]unsignedIntegerValue]==1,
       "fresh exact recipe baseline echo completes the independently owned recipe cleanup");
}
static void testOffCleanupDoesNotWriteWhenOwnedRowDisappeared(void){
 Fixture*f=fixtureWithOwnedOutgoingModeAndRecipe();
 f.state[@"uri"]=FB;f.state[@"uid"]=FUB;f.state[@"metadata"]=@{@"B-only":@"preserve"};
 f.state[@"nextURI"]=FC;f.state[@"nextUID"]=FUC;f.state[@"nextMetadata"]=@{@"C-only":@"preserve"};
 f.state[@"trackRecords"]=@[record(f,FB,FUB,f.state[@"metadata"]),record(f,FC,FUC,f.state[@"nextMetadata"])];
 f.state[@"enabled"]=@NO;[f.runtime tick];pump(.01);
 check(f.transport.calls.count==0,
       "OFF cleanup never synthesizes a write after the exact old outgoing occurrence disappears");
 SGAutoDJModeLease*modes=[f.runtime valueForKey:@"modes"];SGAutoDJRecipeLease*recipes=[f.runtime valueForKey:@"recipes"];
 NSDictionary*modeStatus=[modes status],*recipeStatus=[recipes status];
 check([modeStatus[@"owned"]unsignedIntegerValue]==1&&
       [modeStatus[@"cleanupUnavailable"]unsignedIntegerValue]==1&&
       [recipeStatus[@"owned"]unsignedIntegerValue]==1,
       "missing old row retains both ownership debts for a future exact read or context end");
}
static Fixture*automaticCurrentBWithProjection(NSString *cue, BOOL recipeAlreadyConsumed){
 Fixture *f=automaticFixture();
 NSDictionary *firstC=@{@"C-only":@"preserve"};
 autoThroughRecipe(f,0,0,@{@"B-only":@"preserve"},firstC);
 NSMutableDictionary *b=cleanUpdate(f.transport.calls[3]);
 replyAt(f,3,contextResult(0,nil));replyAt(f,4,queueData(f,b,firstC));
 NSMutableDictionary *c=cleanUpdate(f.transport.calls[5]);
 replyAt(f,5,contextResult(0,nil));replyAt(f,6,queueData(f,b,c));
 if(recipeAlreadyConsumed){
  NSDictionary *plan=f.runtime.futurePairStatus[@"plan"];
  [b removeObjectForKey:RecipeKey];
  b[ModeKey]=@"auto";
  b[@"audio.fade_out_start_time"]=[plan[@"startAms"]stringValue];
  b[@"audio.fade_out_duration"]=[plan[@"durationMs"]stringValue];
 }
 if(cue){
  [c removeObjectForKey:ModeKey];
  c[@"audio.automix_mode"]=@"auto";
  c[@"automix.transition_uri"]=@"spotify:core-auto-transition";
  NSDictionary *accepted=f.runtime.futurePairStatus[@"plan"];
  c[@"audio.fade_in_start_time"]=[@([accepted[@"startBms"]integerValue]+cue.integerValue) stringValue];
  c[@"audio.fade_overlap"]=[accepted[@"durationMs"] stringValue];
 }
 f.state[@"uri"]=FB;f.state[@"uid"]=FUB;f.state[@"metadata"]=b;
 f.state[@"playbackID"]=@"actual-B";f.state[@"position"]=@1;
 FB=FC;FUB=FUC;FC=@"spotify:track:0000000000000000000003";FUC=@"D-uid";GIDOffset=1;
 f.state[@"nextURI"]=FB;f.state[@"nextUID"]=FUB;f.state[@"nextMetadata"]=c;
 f.state[@"futureIdentities"]=@[@{@"uri":FB,@"uid":FUB},@{@"uri":FC,@"uid":FUC}];
 offerFuturePlan(f,7,2,c,@{@"D-only":@"preserve"});
 return f;
}
static Fixture*automaticCurrentB(void){return automaticCurrentBWithProjection(nil,NO);}
static NSData*automaticChoiceAtStartA(int startA){NSMutableData*o=NSMutableData.data,*t=NSMutableData.data,*ts=NSMutableData.data,*r=NSMutableData.data;integer(o,3,startA);integer(o,4,0);integer(o,5,32000);real32(o,6,1);real32(o,7,1);integer(o,8,16);integer(o,9,1);text(o,10,FB);text(o,11,FC);real32(o,16,120);real32(o,17,120);bytes(t,1,o);real32(t,2,.9f);NSMutableData*p=NSMutableData.data,*cp=NSMutableData.data;integer(p,1,1);integer(p,2,3);bytes(cp,1,p);real32(cp,2,.8f);bytes(t,3,cp);bytes(ts,1,t);bytes(r,1,ts);return r;}
static Fixture*automaticBEntryGate(void){Fixture*f=automaticFixture();autoThroughRecipe(f,0,0,@{@"B-only":@"preserve"},@{@"C-only":@"preserve"});NSMutableDictionary*b=cleanUpdate(f.transport.calls[3]);replyAt(f,3,contextResult(0,nil));replyAt(f,4,queueData(f,b,@{@"C-only":@"preserve"}));NSMutableDictionary*c=cleanUpdate(f.transport.calls[5]);replyAt(f,5,contextResult(0,nil));replyAt(f,6,queueData(f,b,c));f.state[@"uri"]=FB;f.state[@"uid"]=FUB;f.state[@"metadata"]=b;f.state[@"playbackID"]=@"actual-B";f.state[@"position"]=@1;FB=FC;FUB=FUC;FC=@"spotify:track:0000000000000000000003";FUC=@"D-uid";GIDOffset=1;f.state[@"nextURI"]=FB;f.state[@"nextUID"]=FUB;f.state[@"nextMetadata"]=c;f.state[@"futureIdentities"]=@[@{@"uri":FB,@"uid":FUB},@{@"uri":FC,@"uid":FUC}];[f.runtime tick];replyAt(f,7,queueData(f,c,@{@"D-only":@"preserve"}));fetchReplyAt(f,2,mixabilityForPair(1,1,FB,FC));fetchReplyAt(f,3,durationData());return f;}
static NSData*automaticDrainQueue(Fixture*f,NSDictionary*b,NSDictionary*c,BOOL departed){
 NSMutableData*q=NSMutableData.data;integer(q,1,19);
 bytes(q,2,provided(f.state[@"uri"],f.state[@"uid"],departed?c:b));
 if(departed){bytes(q,3,provided(@"spotify:track:0000000000000000000003",@"D-uid",@{@"D-only":@"preserve"}));bytes(q,4,provided(@"spotify:track:0000000000000000000001",@"B-uid",b));}
 else bytes(q,3,provided(@"spotify:track:0000000000000000000002",@"C-uid",c));
 return q;
}
static NSDictionary*orderedWitnessFromNativeQueue(Fixture*f,NSDictionary*b,NSDictionary*c,void(^accepted)(NSDictionary*)){
 SGAutoDJOrderedQueue*reader=[[SGAutoDJOrderedQueue alloc]initWithSnapshot:^{return [f snapshot];} clock:^double{return f.now;}];
 __weak SGAutoDJOrderedQueue*weakReader=reader;__block NSUInteger acceptedCallbacks=0;reader.didUpdate=^{++acceptedCallbacks;SGAutoDJOrderedQueue*strongReader=weakReader;if(accepted&&strongReader)accepted([strongReader witness]);};
 [reader setTransport:f.transport];NSString*error=nil;check([reader requestRefresh:&error],"ordered queue adapter admits native authoritative map read");
#if SG_DRIVER
 NSDictionary *pendingAttempt=[reader.status[@"attempts"] lastObject];
 check([pendingAttempt[@"outcome"]isEqual:@"pending"]&&[pendingAttempt[@"pairIdentity"]isEqual:@[
   f.state[@"sessionID"],f.state[@"contextURI"],f.state[@"playbackID"],f.state[@"uri"],f.state[@"uid"],f.state[@"controlRevision"],f.state[@"nextURI"],f.state[@"nextUID"]]],
   "ordered queue attempt token carries the exact current-plus-next pair while pending");
#endif
 if(!f.transport.calls.count)return @{};futureRespond(f,f.transport.calls.lastObject,automaticQueueData(f,b,c));
#if SG_DRIVER
 NSDictionary *acceptedAttempt=[[reader status][@"attempts"]lastObject];
 check([acceptedAttempt[@"outcome"]isEqual:@"accepted"]&&[acceptedAttempt[@"currentURI"]isEqual:f.state[@"uri"]]&&
   [acceptedAttempt[@"nextURI"]isEqual:f.state[@"nextURI"]]&&[acceptedAttempt[@"firstNextComplete"]isEqual:@YES],
   "accepted ordered queue attempt records the returned exact current and first-next rows");
#endif
 NSMutableDictionary*w=[[reader witness]mutableCopy]?:[NSMutableDictionary new];w[@"fixtureAcceptedCallbacks"]=@(acceptedCallbacks);w[@"fixtureRequestCount"]=[reader.status[@"requests"]copy];reader.didUpdate=nil;return [w copy];
}
static NSDictionary*decodedOrderedWitness(Fixture*f,NSDictionary*current,NSDictionary*b,NSDictionary*c){
 NSString*error=nil;NSDictionary*decoded=SGAutoDJOrderedQueueDecode(automaticQueueDataWithCurrent(f,current,b,c),f.state[@"uri"],f.state[@"uid"],&error);
 check(decoded!=nil,"native ordered queue decoder accepts the exact current and first incoming full maps");
 if(!decoded)return @{};NSMutableDictionary*w=[decoded mutableCopy];w[@"acceptedGeneration"]=@77;w[@"receivedAt"]=@(f.now);w[@"boundIdentity"]=@[
  f.state[@"sessionID"],f.state[@"contextURI"],f.state[@"playbackID"],f.state[@"uri"],f.state[@"uid"],f.state[@"controlRevision"]];return [w copy];
}
static NSArray*firstPairBinding(NSDictionary*s);
static NSDictionary *refreshReceiptForIdentity(NSDictionary *identity);
static Fixture *refreshLifecycleFixture(NSMutableArray **requests,NSMutableArray **completions);
static Fixture *typedCleanupFixture(void){
 Fixture*f=automaticFixture();f.state[@"enabled"]=@YES;
 f.state[@"metadata"]=@{@"A-only":@"preserve"};NSDictionary*s=[f snapshot];
 [f.runtime setValue:@YES forKey:@"firstRefreshCleanupDebt"];
 [f.runtime setValue:@NO forKey:@"firstRefreshCleanupUnknown"];
 [f.runtime setValue:@NO forKey:@"firstRefreshUnknown"];
 [f.runtime setValue:@NO forKey:@"firstRefreshCleanupPending"];
 [f.runtime setValue:NSNull.null forKey:@"firstRefreshPriorRecipe"];
 [f.runtime setValue:refreshReceiptForIdentity(s) forKey:@"firstRefreshReceipt"];
 [f.runtime setValue:@YES forKey:@"autoDraining"];
 return f;
}
static void testTypedONControlCleanupIsExactAndOneShot(void){
 Fixture*f=typedCleanupFixture();NSString*error=nil;
 check(![f.runtime currentRecipeRefreshRestorationCandidateWithError:&error]&&
       [error isEqual:@"native-cleanup-requires-typed-control-authorization"],
       "ON cleanup is rejected without a typed user-control authorization");
 NSDictionary*receipt=[f.runtime valueForKey:@"firstRefreshReceipt"];
 check([f.runtime stageTypedControlChangeCleanup:@"seek"],"settled known receipt can stage a typed seek cleanup");
 f.state[@"controlRevision"]=@2;[f.runtime invalidateForTypedControlChange:@"seek" controlRevision:@2];
 NSDictionary*candidate=[f.runtime currentRecipeRefreshRestorationCandidateWithError:&error];
 check([candidate[@"enabled"]isEqual:@YES]&&[candidate[@"restoration"]isEqual:@YES]&&
       [candidate[@"controlChangeCleanup"]isEqual:@YES]&&[candidate[@"nativeReceipt"]isEqual:receipt]&&
       [candidate[@"controlRevision"]isEqual:@2]&&![candidate[@"controlRevision"]isEqual:receipt[@"controlRevision"]],
       "ON restoration carries actual ON state, new stable revision and exact old receipt");
 if(candidate)[f.runtime completeFirstRefreshCleanup:refreshCleanupAnswer(candidate,@"restored") candidate:candidate];
 check(![[f.runtime valueForKey:@"firstRefreshCleanupDebt"]boolValue]&&
       ![f.runtime valueForKey:@"typedControlCleanupAuthorization"],
       "bound same-source restore clears exactly the first-refresh cleanup debt");

 Fixture*ended=typedCleanupFixture();NSDictionary*oldReceipt=[ended.runtime valueForKey:@"firstRefreshReceipt"];
 check([ended.runtime stageTypedControlChangeCleanup:@"skip"],"known first receipt stages a typed skip cleanup");
 ended.state[@"uri"]=@"spotify:track:0000000000000000000009";ended.state[@"uid"]=@"new-current-uid";
 ended.state[@"playbackID"]=@"new-playback";ended.state[@"metadata"]=@{@"new-only":@"preserve"};
 ended.state[@"controlRevision"]=@2;[ended.runtime invalidateForTypedControlChange:@"skip" controlRevision:@2];
 NSDictionary*endedCandidate=[ended.runtime currentRecipeRefreshRestorationCandidateWithError:&error];
 check([endedCandidate[@"uri"]isEqual:ended.state[@"uri"]]&&
       [endedCandidate[@"nativeReceipt"]isEqual:oldReceipt]&&
       !endedCandidate[@"sourceEnded"],
       "changed-source skip candidate binds actual new identity and exact old receipt without a caller ended claim");
 if(endedCandidate)[ended.runtime completeFirstRefreshCleanup:refreshCleanupAnswer(endedCandidate,@"endedAndNoLongerOwned") candidate:endedCandidate];
 check(![[ended.runtime valueForKey:@"firstRefreshCleanupDebt"]boolValue],
       "Core ended-source proof can discharge debt while AutoDJ remains ON");

 Fixture*stale=typedCleanupFixture();[stale.runtime stageTypedControlChangeCleanup:@"seek"];
 stale.state[@"controlRevision"]=@2;[stale.runtime invalidateForTypedControlChange:@"seek" controlRevision:@1];
 check(![stale.runtime currentRecipeRefreshRestorationCandidateWithError:NULL]&&
       [[stale.runtime valueForKey:@"firstRefreshCleanupDebt"]boolValue],
       "stale control revision cannot authorize or erase ON cleanup debt");

 Fixture*interrupted=typedCleanupFixture();[interrupted.runtime stageTypedControlChangeCleanup:@"seek"];
 interrupted.state[@"controlRevision"]=@2;[interrupted.runtime invalidateForTypedControlChange:@"seek" controlRevision:@2];
 check([interrupted.runtime valueForKey:@"typedControlCleanupAuthorization"]!=nil,
       "typed seek mints one bound authorization");
 [interrupted.runtime invalidate];
 check(![interrupted.runtime valueForKey:@"typedControlCleanupAuthorization"]&&
       ![interrupted.runtime currentRecipeRefreshRestorationCandidateWithError:NULL],
       "generic interruption revokes stale ON authorization but retains debt");
 [interrupted.runtime stageTypedControlChangeCleanup:@"play"];
 interrupted.state[@"controlRevision"]=@3;[interrupted.runtime invalidateForTypedControlChange:@"play" controlRevision:@3];
 NSDictionary*playCandidate=[interrupted.runtime currentRecipeRefreshRestorationCandidateWithError:NULL];
 check([playCandidate[@"controlChangeCleanup"]isEqual:@YES]&&[playCandidate[@"controlRevision"]isEqual:@3],
       "explicit new Play replaces authorization with the latest control epoch");

 Fixture*unknown=typedCleanupFixture();[unknown.runtime setValue:@YES forKey:@"firstRefreshCleanupUnknown"];
 check(![unknown.runtime stageTypedControlChangeCleanup:@"skip"],
       "typed control never authorizes an unknown native cleanup outcome");
}
static NSDictionary *queueEditWitness(Fixture *f, NSUInteger revision, NSDictionary *headMap,
                                      NSDictionary *tail, NSDictionary *previous) {
 NSMutableData *wire=[NSMutableData data];
 NSDictionary *current=@{@"context_uri":f.state[@"uri"]};
 integer(wire,1,revision);
 bytes(wire,2,automaticProvidedBy(f.state[@"uri"],f.state[@"uid"],current,@"context"));
 bytes(wire,3,automaticProvidedBy(f.state[@"nextURI"],f.state[@"nextUID"],headMap,@"queue"));
 if(tail)bytes(wire,3,automaticProvidedBy(tail[@"uri"],tail[@"uid"],tail[@"metadata"],@"queue"));
 if(previous)bytes(wire,4,automaticProvidedBy(previous[@"uri"],previous[@"uid"],previous[@"metadata"],@"queue"));
 NSMutableDictionary *queue=[SGAutoDJOrderedQueueDecode(wire,f.state[@"uri"],f.state[@"uid"],NULL) mutableCopy];
 queue[@"boundIdentity"]=[f.runtime futureNativeBinding:f.state];
 queue[@"acceptedGeneration"]=@(revision);
 queue[@"receivedAt"]=@(f.now);
 return queue;
}
static void testRemovedManualHeadUnblocksCurrentRestore(void) {
 for(NSString *variant in @[@"removed",@"semantic-edit-projection-lag",@"edit-before-witness",@"edit-before-witness-stale",@"edit-before-witness-reordered",@"returned-in-history",@"new-revision",@"unknown-write"]){
  Fixture *f=typedCleanupFixture();
  f.state[@"contextURI"]=f.state[@"uri"];
  f.state[@"nextUID"]=@"q29";
  [f.runtime setValue:refreshReceiptForIdentity([f snapshot]) forKey:@"firstRefreshReceipt"];
  [f.runtime setValue:@NO forKey:@"autoDraining"];

  SGAutoDJRecipeLease *lease=[f.runtime valueForKey:@"recipes"];
  NSDictionary *baseline=@{@"manually_queued":@"true"};
  NSDictionary *head=@{@"sessionID":f.state[@"sessionID"],@"contextURI":f.state[@"contextURI"],
    @"uri":f.state[@"nextURI"],@"uid":f.state[@"nextUID"],@"provider":@"queue",@"metadata":baseline};
  [lease reconcileEnabled:YES sessionID:f.state[@"sessionID"] contextURI:f.state[@"contextURI"] records:@[head] error:NULL];
  NSString *recipe=@"observed-filter-recipe";
  NSNumber *write=[lease registerOutgoingRecipe:head desiredRecipe:recipe error:NULL];
  BOOL confirmed=![variant isEqual:@"unknown-write"];
  [lease completeOperationID:write outcome:confirmed?SGAutoDJRecipeLeaseAcknowledged:SGAutoDJRecipeLeaseUnknownOutcome];
  NSDictionary *headMap=@{@"manually_queued":@"true",RecipeKey:recipe};
  NSMutableDictionary *echo=[head mutableCopy];
  echo[@"metadata"]=headMap;
  [lease reconcileEnabled:YES sessionID:f.state[@"sessionID"] contextURI:f.state[@"contextURI"] records:@[echo] error:NULL];
  NSArray *key=@[head[@"sessionID"],head[@"contextURI"],head[@"uri"],head[@"uid"]];
  [f.runtime setValue:[@{key:@{@"identity":head,@"recipe":recipe}} mutableCopy] forKey:@"futureManualRecipeOwnership"];
  BOOL early=[variant hasPrefix:@"edit-before-witness"];
  BOOL projectionLag=early||[variant isEqual:@"semantic-edit-projection-lag"];
  if(projectionLag){
   NSArray *occurrence=@[f.state[@"uri"],f.state[@"uid"],f.state[@"sessionID"],f.state[@"playbackID"],f.state[@"contextURI"]];
   [f.runtime setValue:@[occurrence,head[@"uri"],head[@"uid"],@5,f.state[@"controlRevision"]]
                  forKey:@"firstRefreshBinding"];
  }
  f.state[@"orderedQueueWitness"]=queueEditWitness(f,1,projectionLag?baseline:headMap,nil,nil);
  check(![f.runtime observeQueueWitnessForTypedControlChange:f.state],"first ordered read records exact manual identity");

  f.state[@"nextURI"]=FC;
  f.state[@"nextUID"]=@"q30";
  f.state[@"orderedQueueWitness"]=queueEditWitness(f,2,baseline,nil,nil);
  if(!early)check([f.runtime observeQueueWitnessForTypedControlChange:f.state],"changed native revision and head signal typed queue edit");
  check([f.runtime stageTypedControlChangeCleanup:@"setQueue"],"known held renderer receipt can stage typed cleanup");
  SGAutoDJPairClaims *claims=[SGAutoDJPairClaims new];
  [claims reconcileEnabled:YES sessionID:f.state[@"sessionID"] contextURI:f.state[@"contextURI"] error:NULL];
  [f.runtime setValue:claims forKey:@"autoClaims"];
  [f.runtime setValue:@YES forKey:@"autoActive"];
  f.state[@"controlRevision"]=@2;
  [f.runtime invalidateForTypedControlChange:@"setQueue" controlRevision:@2];

  if ([variant isEqual:@"edit-before-witness"]) {
   double verifyUntil=[[f.runtime valueForKey:@"queueEditVerifyUntil"] doubleValue];
   check(verifyUntil>f.now && verifyUntil-f.now<2,
         "a typed q0 replacement arms a sub-two-second fresh verification window for a displaced recipe");
  }
  NSUInteger revision=[variant isEqual:@"new-revision"]?3:
      [variant isEqual:@"edit-before-witness-stale"]?1:2;
  NSDictionary *previous=[variant isEqual:@"returned-in-history"]?echo:nil;
  NSDictionary *tail=[variant isEqual:@"edit-before-witness-reordered"]?echo:nil;
  NSDictionary *post=queueEditWitness(f,revision,baseline,tail,previous);
  f.state[@"orderedQueueWitness"]=post;
  [lease reconcileEnabled:YES sessionID:f.state[@"sessionID"] contextURI:f.state[@"contextURI"]
                 records:previous?@[previous]:tail?@[tail]:@[] error:NULL];
  [f.runtime automaticRecordQueue:post snapshot:f.state now:f.now];
  [f.runtime automaticDrainTick:f.state now:f.now];
  BOOL removed=[variant isEqual:@"removed"]||[variant isEqual:@"new-revision"]||[variant isEqual:@"edit-before-witness"]||
      [variant isEqual:@"semantic-edit-projection-lag"];
  check((![lease priorRecipeForOwnedTrack:head])==removed,
        "only an exact confirmed head removed from fresh NEXT and PREVIOUS releases the lease");
  check(([f.runtime currentRecipeRefreshRestorationCandidateWithError:NULL]!=nil)==removed,
        "confirmed removal releases current restore for the new next while AutoDJ stays on");
  if(!previous&&!tail)check(f.transport.calls.count==0,"absent row never receives a native restoration write");
 }
}
static NSDictionary *singleRecommendationEditWitness(Fixture *f, NSUInteger revision,
                                                      NSDictionary *currentMap, NSDictionary *nextMap,
                                                      NSDictionary *previous) {
    NSMutableData *wire=[NSMutableData data];
    integer(wire,1,revision);
    bytes(wire,2,automaticProvidedBy(f.state[@"uri"],f.state[@"uid"],currentMap,@"context"));
    bytes(wire,3,automaticProvidedBy(f.state[@"nextURI"],f.state[@"nextUID"],nextMap,@"autoplay"));
    if(previous)bytes(wire,4,automaticProvidedBy(previous[@"uri"],previous[@"uid"],previous[@"metadata"],@"autoplay"));
    NSMutableDictionary *queue=[SGAutoDJOrderedQueueDecode(wire,f.state[@"uri"],f.state[@"uid"],NULL) mutableCopy];
    queue[@"boundIdentity"]=[f.runtime futureNativeBinding:f.state];
    queue[@"acceptedGeneration"]=@(revision);
    queue[@"receivedAt"]=@(f.now);
    return queue;
}

static void testSingleRecommendationDeletionUnblocksReplan(void) {
    for (NSString *variant in @[@"edit-before-witness",@"edit-after-witness",@"edit-burst",@"burst-reinserted",@"still-in-history",@"unconfirmed-mode"]) {
        Fixture *f=typedCleanupFixture();
        NSString *album=@"spotify:album:234ru3foNJfv2w7TIEKmrK";
        NSDictionary *clean=@{@"context_uri":album,@"A-only":@"preserve"};
        NSDictionary *recommendation=@{@"autoplay.is_autoplay":@"true",@"context_uri":album};
        NSDictionary *oldProjection=@{@"context_uri":album,@"A-only":@"preserve",RecipeKey:@"recipe-for-removed-song"};
        f.state[@"contextURI"]=album;
        f.state[@"uri"]=@"spotify:track:62PwHp0wK20Hwz72Zbt9ya";
        f.state[@"nextURI"]=@"spotify:track:4Rul3kcQk0n5yy20MlYtdl";
        f.state[@"nextUID"]=@"original-recommendation";
        f.state[@"metadata"]=oldProjection;
        NSDictionary *oldReceipt=refreshReceiptForIdentity([f snapshot]);
        [f.runtime setValue:oldReceipt forKey:@"firstRefreshReceipt"];
        [f.runtime setValue:firstPairBinding([f snapshot]) forKey:@"firstRefreshBinding"];
        [f.runtime setValue:@NO forKey:@"autoDraining"];

        SGAutoDJModeLease *modes=[f.runtime valueForKey:@"modes"];
        NSMutableDictionary *head=[@{@"sessionID":f.state[@"sessionID"],@"contextURI":album,@"uri":f.state[@"nextURI"],
            @"uid":f.state[@"nextUID"],@"metadata":recommendation} mutableCopy];
        check([modes reconcileEnabled:YES sessionID:f.state[@"sessionID"] contextURI:album records:@[head] error:NULL],
              "recommendation mode lease has the exact original NEXT");
        NSDictionary *operation=[modes nextOperationForIncomingTrack:head error:NULL];
        check(operation!=nil,"fixture reserves the incoming mode which can survive a queue edit");
        [modes completeOperationID:operation[@"operationID"] outcome:[variant isEqual:@"unconfirmed-mode"]?
            SGAutoDJModeLeaseUnknownOutcome:SGAutoDJModeLeaseAcknowledged];
        NSMutableDictionary *armed=[recommendation mutableCopy];armed[ModeKey]=@"auto";head[@"metadata"]=armed;
        [modes reconcileEnabled:YES sessionID:f.state[@"sessionID"] contextURI:album records:@[head] error:NULL];
        f.state[@"nextMetadata"]=armed;
        f.state[@"orderedQueueWitness"]=singleRecommendationEditWitness(f,1,oldProjection,armed,nil);
        check(![f.runtime observeQueueWitnessForTypedControlChange:f.state],"first recommendation read establishes the original head");

        f.state[@"nextURI"]=@"spotify:track:45YLcptW9ZSzbyOlXBsGny";
        f.state[@"nextUID"]=@"replacement-recommendation";
        f.state[@"nextMetadata"]=recommendation;
        NSDictionary *previous=[variant isEqual:@"still-in-history"]?head:nil;
        if (![variant isEqual:@"edit-before-witness"]) {
            f.state[@"orderedQueueWitness"]=singleRecommendationEditWitness(f,2,oldProjection,recommendation,previous);
            check([f.runtime observeQueueWitnessForTypedControlChange:f.state],"replacement recommendation signals the exact queue edit");
        }
        check([f.runtime stageTypedControlChangeCleanup:@"setQueue"],"settled first activation permits typed cleanup");
        SGAutoDJPairClaims *claims=[SGAutoDJPairClaims new];
        [claims reconcileEnabled:YES sessionID:f.state[@"sessionID"] contextURI:album error:NULL];
        [f.runtime setValue:claims forKey:@"autoClaims"];
        [f.runtime setValue:@YES forKey:@"autoActive"];
        f.state[@"controlRevision"]=@2;
        [f.runtime invalidateForTypedControlChange:@"setQueue" controlRevision:@2];

        BOOL burst=[variant containsString:@"burst"];
        if (burst) {
            f.state[@"nextURI"]=@"spotify:track:0000000000000000000008";
            f.state[@"nextUID"]=@"final-recommendation";
            if ([variant isEqual:@"burst-reinserted"]) previous=head;
            check([f.runtime stageTypedControlChangeCleanup:@"setQueue"],"second edit retains original cleanup receipt");
            f.state[@"controlRevision"]=@3;
            [f.runtime invalidateForTypedControlChange:@"setQueue" controlRevision:@3];
        }
        NSDictionary *updated=singleRecommendationEditWitness(f,burst?3:2,clean,recommendation,previous);
        f.state[@"orderedQueueWitness"]=updated;
        [modes reconcileEnabled:YES sessionID:f.state[@"sessionID"] contextURI:album records:previous?@[previous]:@[] error:NULL];
        [f.runtime automaticRecordQueue:updated snapshot:f.state now:f.now];
        [f.runtime automaticDrainTick:f.state now:f.now];

        BOOL removed=[variant hasPrefix:@"edit-"];
        check((![modes priorModeForOwnedTrack:head])==removed,
              "only a confirmed, actually removed recommendation releases its old incoming mode");
        NSDictionary *candidate=[f.runtime currentRecipeRefreshRestorationCandidateWithError:NULL];
        check((candidate!=nil)==removed,"removed recommendation cannot block the single's replacement transition");
        if (candidate) {
            check([candidate[@"metadata"] isEqual:clean] && [candidate[@"nativeReceipt"] isEqual:oldReceipt],
                  "fresh ordered current map restores the old mix while the UI still shows its previous recipe");
            [f.runtime completeFirstRefreshCleanup:refreshCleanupAnswer(candidate,@"restored") candidate:candidate];
            check(![[f.runtime valueForKey:@"firstRefreshCleanupDebt"] boolValue],"verified restoration releases the current track");
            NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(updated,f.state,f.now);
            check([admission[@"allowed"] isEqual:@YES] &&
                  [admission[@"incomingIdentity"][1] isEqual:f.state[@"nextUID"]],
                  "the single can now prepare AutoMix with the actual replacement recommendation");
        }
    }
}

static void testNaturalSourceEndProofIsReadOnlyAndLeaseIndependent(void){
 Fixture*f=typedCleanupFixture();NSDictionary*receipt=[f.runtime valueForKey:@"firstRefreshReceipt"];
 SGAutoDJModeLease*lease=acknowledgedIncomingModeLease(f,NULL);
 [f.runtime setValue:lease forKey:@"modes"];
 check([[[f.runtime status][@"modeOwnership"] objectForKey:@"owned"]unsignedIntegerValue]>0,
       "natural-end fixture retains an independently owned incoming mode lease");
 f.state[@"uri"]=@"spotify:track:0000000000000000000009";f.state[@"uid"]=@"natural-B";
 f.state[@"playbackID"]=@"natural-B-playback";f.state[@"metadata"]=@{@"B-only":@"preserve"};
 NSString*error=nil;NSDictionary*candidate=[f.runtime currentRecipeRefreshRestorationCandidateWithError:&error];
 check(candidate&&[candidate[@"enabled"]isEqual:@YES]&&[candidate[@"sourceEndProofOnly"]isEqual:@YES]&&
       !candidate[@"controlChangeCleanup"]&&[candidate[@"nativeReceipt"]isEqual:receipt]&&
       [candidate[@"controlRevision"]isEqual:receipt[@"controlRevision"]],
       "natural source change admits proof-only cleanup with actual ON, exact receipt and unchanged control revision despite pending leases");
 NSUInteger nativeCalls=f.transport.calls.count;
 if(candidate)[f.runtime completeFirstRefreshCleanup:refreshCleanupAnswer(candidate,@"endedAndNoLongerOwned") candidate:candidate];
 check(f.transport.calls.count==nativeCalls&&
       ![[f.runtime valueForKey:@"firstRefreshCleanupDebt"]boolValue]&&
       [[[f.runtime status][@"modeOwnership"] objectForKey:@"owned"]unsignedIntegerValue]>0,
       "ended receipt proof retires only its own debt without native writes or clearing independent mode lease");

 Fixture*same=typedCleanupFixture();same.state[@"playbackID"]=@"new-playback-same-native-source";
 check(![same.runtime currentRecipeRefreshRestorationCandidateWithError:NULL]&&
       [[same.runtime valueForKey:@"firstRefreshCleanupDebt"]boolValue],
       "playback identifier change alone cannot mint natural source-end proof");

 Fixture*changedEpoch=typedCleanupFixture();changedEpoch.state[@"uri"]=@"spotify:track:0000000000000000000008";
 changedEpoch.state[@"uid"]=@"natural-C";changedEpoch.state[@"controlRevision"]=@2;
 check(![changedEpoch.runtime currentRecipeRefreshRestorationCandidateWithError:NULL]&&
       [[changedEpoch.runtime valueForKey:@"firstRefreshCleanupDebt"]boolValue],
       "natural proof cannot cross a changed control epoch without its typed user-control authorization");

 Fixture*unknown=typedCleanupFixture();unknown.state[@"uri"]=@"spotify:track:0000000000000000000007";
 unknown.state[@"uid"]=@"natural-D";[unknown.runtime setValue:@YES forKey:@"firstRefreshUnknown"];
 check(![unknown.runtime currentRecipeRefreshRestorationCandidateWithError:NULL]&&
       [[unknown.runtime valueForKey:@"firstRefreshCleanupDebt"]boolValue],
       "source occurrence change cannot turn an unknown C0 outcome into a settled receipt");
 Fixture*forged=typedCleanupFixture();NSDictionary*forgedReceipt=[forged.runtime valueForKey:@"firstRefreshReceipt"];
 forged.state[@"uri"]=@"spotify:track:0000000000000000000009";forged.state[@"uid"]=@"natural-B";
 forged.state[@"playbackID"]=@"natural-B-playback";forged.state[@"metadata"]=@{@"B-only":@"preserve"};
 NSDictionary*forgedCandidate=[forged.runtime currentRecipeRefreshRestorationCandidateWithError:NULL];
 if(forgedCandidate)[forged.runtime completeFirstRefreshCleanup:refreshCleanupAnswer(forgedCandidate,@"restored") candidate:forgedCandidate];
 check(forgedCandidate&&[[forged.runtime valueForKey:@"firstRefreshReceipt"]isEqual:forgedReceipt]&&
       [[forged.runtime valueForKey:@"firstRefreshCleanupDebt"]boolValue],
       "proof-only ON admission cannot settle as restored or authorize a native C0 call");

 Fixture*dispatched=typedCleanupFixture();NSDictionary*dispatchReceipt=[dispatched.runtime valueForKey:@"firstRefreshReceipt"];
 dispatched.state[@"uri"]=@"spotify:track:0000000000000000000009";dispatched.state[@"uid"]=@"natural-B";
 dispatched.state[@"playbackID"]=@"natural-B-playback";dispatched.state[@"metadata"]=@{@"B-only":@"preserve"};
 SGAutoDJModeLease*ownedLease=acknowledgedIncomingModeLease(dispatched,NULL);[dispatched.runtime setValue:ownedLease forKey:@"modes"];
 [dispatched.runtime setValue:@YES forKey:@"autoActive"];
 [dispatched.runtime setValue:@NO forKey:@"autoDraining"];
 [dispatched.runtime setValue:@[dispatched.state[@"sessionID"],dispatched.state[@"contextURI"]] forKey:@"autoScope"];
 __block NSUInteger submissions=0;__block NSDictionary*submitted=nil;__block SGAutoDJCurrentRefreshCompletion completion=nil;
 [dispatched.runtime setCurrentRecipeRefreshSubmitter:^(NSDictionary*candidate,SGAutoDJCurrentRefreshCompletion done){
  ++submissions;submitted=[candidate copy];completion=[done copy];
 }];
 [dispatched.runtime tick];
 check(submissions==1&&[submitted[@"sourceEndProofOnly"]isEqual:@YES]&&
       [submitted[@"nativeReceipt"]isEqual:dispatchReceipt],
       "normal automatic tick dispatches natural source-end proof through the production submitter");
 [dispatched.runtime tick];
 check(submissions==1,"an in-flight proof-only cleanup is not submitted twice");
 NSUInteger writesBefore=dispatched.transport.calls.count;
 if(completion)completion(refreshCleanupAnswer(submitted,@"endedAndNoLongerOwned"));pump(.03);
 NSUInteger mutationsAfter=0;for(Call*call in dispatched.transport.calls)
  if([@[@"UpdateContextTrack",@"SetQueue",@"Play",@"playContext"]containsObject:call.method])++mutationsAfter;
 NSUInteger mutationsBefore=0;for(NSUInteger i=0;i<writesBefore;++i){Call*call=dispatched.transport.calls[i];
  if([@[@"UpdateContextTrack",@"SetQueue",@"Play",@"playContext"]containsObject:call.method])++mutationsBefore;}
 check(mutationsAfter==mutationsBefore&&
       ![[dispatched.runtime valueForKey:@"firstRefreshCleanupDebt"]boolValue]&&
       [[[dispatched.runtime status][@"modeOwnership"]objectForKey:@"owned"]unsignedIntegerValue]>0,
       "production callback settles receipt proof without a transport write or independent lease retirement");

 // Device-shaped state: B/q4 is current, its mode SET is ACKed and echoed,
 // but drain still owns its restoration orphan until that row leaves CURRENT.
 Fixture*draining=typedCleanupFixture();NSDictionary*drainReceipt=[draining.runtime valueForKey:@"firstRefreshReceipt"];
 draining.state[@"nextURI"]=FB;draining.state[@"nextUID"]=@"q4";draining.state[@"nextMetadata"]=@{@"B-only":@"preserve"};
 SGAutoDJModeLease*currentLease=acknowledgedIncomingModeLease(draining,NULL);[draining.runtime setValue:currentLease forKey:@"modes"];
 draining.state[@"uri"]=FB;draining.state[@"uid"]=@"q4";draining.state[@"playbackID"]=@"natural-q4";
 NSMutableDictionary*q4Map=[draining.state[@"nextMetadata"]mutableCopy];q4Map[ModeKey]=@"auto";draining.state[@"metadata"]=[q4Map copy];
 draining.state[@"nextURI"]=FC;draining.state[@"nextUID"]=@"q5";draining.state[@"nextMetadata"]=@{@"q5-only":@"preserve"};
 NSDictionary*drainSnapshot=[draining snapshot];NSDictionary*q4Track=@{@"sessionID":drainSnapshot[@"sessionID"],@"contextURI":drainSnapshot[@"contextURI"],
  @"uri":drainSnapshot[@"uri"],@"uid":drainSnapshot[@"uid"],@"metadata":drainSnapshot[@"metadata"]};
 [draining.runtime setValue:@YES forKey:@"autoActive"];[draining.runtime setValue:@YES forKey:@"autoDraining"];
 [draining.runtime setValue:@YES forKey:@"futureExclusive"];[draining.runtime setValue:@YES forKey:@"futureCleaning"];
 [draining.runtime setValue:@[drainSnapshot[@"sessionID"],drainSnapshot[@"contextURI"]] forKey:@"autoScope"];
 SGAutoDJPairClaims*drainClaims=[draining.runtime valueForKey:@"autoClaims"];if(!drainClaims){drainClaims=[SGAutoDJPairClaims new];[draining.runtime setValue:drainClaims forKey:@"autoClaims"];}NSString*claimError=nil;
 [drainClaims reconcileEnabled:YES sessionID:drainSnapshot[@"sessionID"] contextURI:drainSnapshot[@"contextURI"] error:&claimError];
 SGAutoDJPairClaimProposal*drainProposal=[drainClaims proposalForFuturePairID:@"drain-q4" outgoingTrack:@{@"sessionID":drainSnapshot[@"sessionID"],@"contextURI":drainSnapshot[@"contextURI"],@"uri":drainReceipt[@"uri"],@"uid":drainReceipt[@"uid"]} incomingTrack:q4Track error:&claimError];
 SGAutoDJModeLease*drainModes=[draining.runtime valueForKey:@"modes"];id drainRecipes=[draining.runtime valueForKey:@"recipes"];
 [drainRecipes reconcileEnabled:YES sessionID:drainSnapshot[@"sessionID"] contextURI:drainSnapshot[@"contextURI"] records:drainSnapshot[@"trackRecords"] error:&claimError];
 BOOL drainClaimCommitted=drainProposal&&[drainModes setRestorationProtectedTracks:drainProposal.protectionSnapshot[@"modeTracks"] error:&claimError]&&
  [drainRecipes setRestorationProtectedTracks:drainProposal.protectionSnapshot[@"recipeTracks"] error:&claimError]&&[drainClaims commitProposal:drainProposal error:&claimError];
 NSDictionary*releasedDrainClaim=drainClaimCommitted?[drainClaims releaseFuturePairID:@"drain-q4" error:&claimError]:nil;
 NSMutableArray*drainOrphans=[NSMutableArray array];for(NSDictionary*t in releasedDrainClaim[@"modeTargets"])[drainOrphans addObject:@{@"track":t,@"leaseKind":@"mode",@"revision":releasedDrainClaim[@"revision"]}];
 [draining.runtime setValue:[drainOrphans copy] forKey:@"autoOrphans"];
 NSMutableData*drainWire=NSMutableData.data;integer(drainWire,1,19);
 bytes(drainWire,2,automaticProvidedBy(drainSnapshot[@"uri"],drainSnapshot[@"uid"],q4Map,@"queue"));
 bytes(drainWire,3,automaticProvidedBy(draining.state[@"nextURI"],draining.state[@"nextUID"],draining.state[@"nextMetadata"],@"queue"));
 NSString*queueError=nil;NSMutableDictionary*drainQueue=[[SGAutoDJOrderedQueueDecode(drainWire,drainSnapshot[@"uri"],drainSnapshot[@"uid"],&queueError) mutableCopy]?:[NSMutableDictionary new] mutableCopy];
 drainQueue[@"acceptedGeneration"]=@88;drainQueue[@"receivedAt"]=@(draining.now);drainQueue[@"boundIdentity"]=@[drainSnapshot[@"sessionID"],drainSnapshot[@"contextURI"],drainSnapshot[@"playbackID"],drainSnapshot[@"uri"],drainSnapshot[@"uid"],drainSnapshot[@"controlRevision"]];
 [draining.runtime setValue:drainQueue forKey:@"autoQueue"];
 [draining.runtime setValue:@[drainSnapshot[@"sessionID"],drainSnapshot[@"contextURI"],drainSnapshot[@"playbackID"],drainSnapshot[@"uri"],drainSnapshot[@"uid"],drainSnapshot[@"controlRevision"]] forKey:@"autoQueueScope"];
 [draining.runtime setValue:@(draining.now) forKey:@"autoQueueAt"];
 __block NSUInteger drainSubmissions=0;__block NSDictionary*drainCandidate=nil;__block SGAutoDJCurrentRefreshCompletion drainCompletion=nil;
 [draining.runtime setCurrentRecipeRefreshSubmitter:^(NSDictionary*candidate,SGAutoDJCurrentRefreshCompletion done){
  ++drainSubmissions;drainCandidate=[candidate copy];drainCompletion=[done copy];
 }];
 NSUInteger drainCallsBefore=draining.transport.calls.count;[draining.runtime tick];
 check(drainSubmissions==1&&[drainCandidate[@"sourceEndProofOnly"]isEqual:@YES]&&
       [drainCandidate[@"nativeReceipt"]isEqual:drainReceipt]&&draining.transport.calls.count==drainCallsBefore,
       "idle drain proves the ended receipt before a current-row manual orphan can starve proof dispatch");
 [draining.runtime tick];
 check(drainSubmissions==1&&[[draining.runtime valueForKey:@"firstRefreshCleanupPending"]boolValue],
       "proof-only callback pending suppresses duplicate proof and competing orphan transport");
 if(drainCompletion)drainCompletion(refreshCleanupAnswer(drainCandidate,@"endedAndNoLongerOwned"));pump(.03);
 NSDictionary*drainStatus=[draining.runtime status];
 check(drainClaimCommitted&&releasedDrainClaim&&[queueError length]==0&&
       ![[draining.runtime valueForKey:@"firstRefreshCleanupDebt"]boolValue]&&
       [[drainStatus[@"modeOwnership"] objectForKey:@"owned"]unsignedIntegerValue]>0&&
       [[drainStatus[@"lookahead"] objectForKey:@"orphanKeys"]unsignedIntegerValue]==1&&
       [[drainStatus[@"lookahead"] objectForKey:@"active"]boolValue]&&[[drainStatus[@"lookahead"] objectForKey:@"draining"]boolValue],
       "ended-source proof retires only the original receipt while current q4 mode ownership remains draining");
 for(NSUInteger invalid=0;invalid<3;++invalid){
  Fixture*guarded=typedCleanupFixture();
  if(invalid!=0){guarded.state[@"uri"]=FB;guarded.state[@"uid"]=@"q4";guarded.state[@"playbackID"]=@"guarded-q4";
   guarded.state[@"metadata"]=@{@"B-only":@"preserve"};}
  if(invalid==1)guarded.state[@"controlRevision"]=@2;
  if(invalid==2)guarded.state[@"uid"]=NSNull.null;
  [guarded.runtime setValue:@YES forKey:@"autoActive"];[guarded.runtime setValue:@YES forKey:@"autoDraining"];
  [guarded.runtime setValue:@YES forKey:@"futureExclusive"];[guarded.runtime setValue:@YES forKey:@"futureCleaning"];
  [guarded.runtime setValue:@[guarded.state[@"sessionID"],guarded.state[@"contextURI"]] forKey:@"autoScope"];
  [guarded.runtime setValue:@[] forKey:@"autoOrphans"];
  __block NSUInteger guardedSubmissions=0;
  [guarded.runtime setCurrentRecipeRefreshSubmitter:^(NSDictionary*candidate,SGAutoDJCurrentRefreshCompletion done){(void)candidate;(void)done;++guardedSubmissions;}];
  [guarded.runtime tick];
  check(guardedSubmissions==0&&[[guarded.runtime valueForKey:@"firstRefreshCleanupDebt"]boolValue],
        invalid==0?"same native occurrence never dispatches source-end proof":
        (invalid==1?"stale control revision never dispatches source-end proof":"malformed current identity never dispatches source-end proof"));
 }

 Fixture*busy=typedCleanupFixture();busy.state[@"uri"]=@"spotify:track:0000000000000000000009";busy.state[@"uid"]=@"natural-B";
 busy.state[@"playbackID"]=@"natural-B-playback";busy.state[@"metadata"]=@{@"B-only":@"preserve"};
 NSDictionary*busySnapshot=[busy snapshot];SGAutoDJModeLease*busyLease=[SGAutoDJModeLease new];NSString*leaseError=nil;
 [busyLease reconcileEnabled:YES sessionID:busySnapshot[@"sessionID"] contextURI:busySnapshot[@"contextURI"] records:busySnapshot[@"trackRecords"] error:&leaseError];
 NSDictionary*incoming=@{@"sessionID":busySnapshot[@"sessionID"],@"contextURI":busySnapshot[@"contextURI"],@"uri":busySnapshot[@"nextURI"],@"uid":busySnapshot[@"nextUID"],@"metadata":busySnapshot[@"nextMetadata"]};
 NSDictionary*operation=[busyLease nextOperationForIncomingTrack:incoming error:&leaseError];
 [busy.runtime setValue:busyLease forKey:@"modes"];[busy.runtime setValue:@YES forKey:@"autoActive"];
 [busy.runtime setValue:@NO forKey:@"autoDraining"];
 [busy.runtime setValue:@[busy.state[@"sessionID"],busy.state[@"contextURI"]] forKey:@"autoScope"];
 __block NSUInteger busySubmissions=0;[busy.runtime setCurrentRecipeRefreshSubmitter:^(NSDictionary*candidate,SGAutoDJCurrentRefreshCompletion done){(void)candidate;(void)done;++busySubmissions;}];
 [busy.runtime tick];
 check(operation&&busySubmissions==0&&[[busy.runtime valueForKey:@"firstRefreshCleanupDebt"]boolValue],
       "active mode metadata operation blocks proof dispatch until its authoritative echo settles");
}
static void testPausedReceiptDrainAndResumeAuthorization(void){
 Fixture*f=typedCleanupFixture();
 NSUInteger nativeCalls=f.transport.calls.count;
 f.state[@"paused"]=@YES;f.state[@"playing"]=@NO;
 check([f.runtime stageTypedControlChangeCleanup:@"pause"],"actual pause event stages known first-refresh receipt cleanup");
 f.state[@"controlRevision"]=@2;[f.runtime invalidateForTypedControlChange:@"pause" controlRevision:@2];
 NSDictionary*paused=[f.runtime currentRecipeRefreshRestorationCandidateWithError:NULL];
 check(paused&&[paused[@"enabled"]isEqual:@YES]&&[paused[@"controlChangeCleanup"]isEqual:@YES]&&
       [paused[@"nativeReceipt"]isEqual:[f.runtime valueForKey:@"firstRefreshReceipt"]]&&
       ![[f.runtime status][@"lookahead"][@"active"]boolValue]&&
       ![f.runtime valueForKey:@"pair"],
       "pause drains stale automatic work but retains exact receipt authorization while master stays ON");
 f.state[@"paused"]=@NO;f.state[@"playing"]=@YES;
 check([f.runtime stageTypedControlChangeCleanup:@"resume"],"observed same-occurrence paused-to-playing edge stages another known receipt cleanup");
 f.state[@"controlRevision"]=@3;[f.runtime invalidateForTypedControlChange:@"resume" controlRevision:@3];
 NSDictionary*resumed=[f.runtime currentRecipeRefreshRestorationCandidateWithError:NULL];
 check(resumed&&[resumed[@"controlRevision"]isEqual:@3]&&[resumed[@"nativeReceipt"]isEqual:paused[@"nativeReceipt"]],
       "resume binds the latest control epoch to the unchanged original receipt");
 if(resumed)[f.runtime completeFirstRefreshCleanup:refreshCleanupAnswer(resumed,@"restored") candidate:resumed];
 BOOL playRPC=NO;for(Call*c in f.transport.calls)if([c.method isEqual:@"Play"]||[c.method isEqual:@"playContext"]){playRPC=YES;break;}
 check(!playRPC&&f.transport.calls.count==nativeCalls&&
       ![[f.runtime valueForKey:@"firstRefreshCleanupDebt"]boolValue],
       "pause/resume cleanup neither restarts Spotify nor loses the exactly proved receipt");

 NSMutableArray*calls=nil,*replies=nil;Fixture*pending=refreshLifecycleFixture(&calls,&replies);
 check(calls.count==1&&[[pending.runtime status][@"firstTransition"][@"pending"]boolValue],
       "pending-refresh pause fixture starts with one unresolved native refresh");
 pending.state[@"paused"]=@YES;pending.state[@"playing"]=@NO;pending.state[@"controlRevision"]=@2;
 check(![pending.runtime stageTypedControlChangeCleanup:@"pause"],
       "pause cannot mint cleanup authorization while C0 is unresolved");
 [pending.runtime invalidateForTypedControlChange:@"pause" controlRevision:@2];
 check([[pending.runtime valueForKey:@"firstRefreshUnknown"]boolValue]&&
       ![pending.runtime valueForKey:@"typedControlCleanupAuthorization"]&&
       ![pending.runtime currentRecipeRefreshRestorationCandidateWithError:NULL],
       "pause during an in-flight refresh retains unknown outcome debt without ON cleanup authorization");
}
static NSDictionary *pauseResumeReceiptForSnapshot(NSDictionary *s) {
 return @{ @"state":@"applied", @"technique":@"native-echo-out", @"auditionOnly":@NO,
  @"startAms":@100000, @"durationMs":@5000,
  @"occurrence":@{ @"sessionID":s[@"sessionID"], @"contextURI":s[@"contextURI"],
   @"playbackID":s[@"playbackID"], @"controlRevision":s[@"controlRevision"]?:@0,
   @"outgoingURI":s[@"uri"], @"outgoingUID":s[@"uid"],
   @"incomingURI":s[@"nextURI"], @"incomingUID":s[@"nextUID"] } };
}
static NSDictionary *pauseResumeReadyMarkerForSnapshot(NSDictionary *s) {
 return @{ @"sessionID":s[@"sessionID"], @"contextURI":s[@"contextURI"],
  @"playbackID":s[@"playbackID"], @"controlRevision":s[@"controlRevision"]?:@0,
  @"uri":s[@"uri"], @"uid":s[@"uid"], @"nextURI":s[@"nextURI"], @"nextUID":s[@"nextUID"],
  @"pauseRouteOutputs":@[ @"fixture-speaker" ] };
}
static void testPausedConfirmedAutoplayReceiptSurvivesStaleQueueAndResume(void) {
 Fixture *f=automaticFixture();
 NSDictionary *initial=[f snapshot], *receipt=pauseResumeReceiptForSnapshot(initial);
 NSArray *binding=firstPairBinding(initial);
 [f.runtime setValue:binding forKey:@"pair"];
 [f.runtime setValue:receipt forKey:@"autoplayNativeReceipt"];
 f.state[@"orderedQueueWitness"]=@{ @"queueRevision":@"old", @"receivedAt":@(f.now-3600),
  @"boundIdentity":@[] };
 f.state[@"paused"]=@YES;f.state[@"playing"]=@NO;
 f.state[@"pauseResumeReadyPair"]=pauseResumeReadyMarkerForSnapshot([f snapshot]);
 [f.runtime tick];
 check([[f.runtime status][@"detail"] isEqual:@"Holding the exact pre-overlap pair until playback resumes"]&&
       [[f.runtime valueForKey:@"pair"] isEqual:binding]&&
       [[f.runtime status][@"autoplayNativeHandoff"] isEqual:receipt],
       "confirmed exact autoplay receipt holds its pair through pause despite stale queue evidence");
 f.now+=7200;[f.runtime tick];
 check([[f.runtime valueForKey:@"pair"] isEqual:binding]&&
       [[f.runtime status][@"autoplayNativeHandoff"] isEqual:receipt]&&f.transport.calls.count==0,
       "long paused interval beyond queue freshness preserves the applied receipt without native writes");

 f.state[@"paused"]=@NO;f.state[@"playing"]=@YES;
 [f.state removeObjectForKey:@"pauseResumeReadyPair"];
 // Resume must reacquire current queue evidence before admitting the retained pair.
 [f.runtime tick];
 check([[f.runtime status][@"autoplayNativeHandoff"] isEqual:receipt]&&
       ![[f.runtime status][@"detail"] isEqual:@"Holding the exact pre-overlap pair until playback resumes"],
       "same-occurrence resume leaves the confirmed receipt available while stale queue proof is reacquired");

 Fixture *changed=automaticFixture();NSDictionary *s=[changed snapshot];NSArray *oldBinding=firstPairBinding(s);
 [changed.runtime setValue:oldBinding forKey:@"pair"];
 [changed.runtime setValue:pauseResumeReceiptForSnapshot(s) forKey:@"autoplayNativeReceipt"];
 changed.state[@"paused"]=@YES;changed.state[@"playing"]=@NO;
 changed.state[@"pauseResumeReadyPair"]=pauseResumeReadyMarkerForSnapshot(s);
 changed.state[@"nextUID"]=@"changed-next-uid";
 [changed.runtime tick];
 check(![[changed.runtime status][@"detail"] isEqual:@"Holding the exact pre-overlap pair until playback resumes"]&&
       ![[changed.runtime valueForKey:@"pair"] isEqual:oldBinding],
       "changed immediate NEXT rejects the old paused ready-pair marker");
}
static void testOnlyExternalFreshNextChangeAuthorizesQueueCleanup(void){
 Fixture*f=automaticFixture();
 f.state[@"metadata"]=@{RecipeKey:@"owned-A",ModeKey:@"auto",@"A-only":@"preserve"};
 f.state[@"nextMetadata"]=@{@"B-only":@"preserve"};NSDictionary*s=[f snapshot];
 [f.runtime setValue:@YES forKey:@"firstRefreshCleanupDebt"];
 [f.runtime setValue:@NO forKey:@"firstRefreshCleanupUnknown"];
 [f.runtime setValue:@NO forKey:@"firstRefreshUnknown"];
 [f.runtime setValue:refreshReceiptForIdentity(s) forKey:@"firstRefreshReceipt"];
 NSMutableDictionary*w=[decodedOrderedWitness(f,s[@"metadata"],s[@"nextMetadata"],nil)mutableCopy];
 w[@"queueRevision"]=@"100";f.state[@"orderedQueueWitness"]=[w copy];
 check(![f.runtime observeQueueWitnessForTypedControlChange:[f snapshot]],
       "first exact native current/next receipt only establishes a queue baseline");
 NSMutableDictionary*metadataOnly=[s[@"nextMetadata"]mutableCopy];metadataOnly[@"Vitrine-write"]=@"new";
 w=[decodedOrderedWitness(f,s[@"metadata"],metadataOnly,nil)mutableCopy];w[@"queueRevision"]=@"101";f.state[@"orderedQueueWitness"]=[w copy];
 check(![f.runtime observeQueueWitnessForTypedControlChange:[f snapshot]],
       "Vitrine same-pair metadata revision cannot authorize control cleanup");
 f.state[@"nextURI"]=@"spotify:track:0000000000000000000003";f.state[@"nextUID"]=@"D-uid";
 f.state[@"nextMetadata"]=@{@"D-only":@"preserve"};
 w=[decodedOrderedWitness(f,s[@"metadata"],f.state[@"nextMetadata"],nil)mutableCopy];w[@"queueRevision"]=@"102";f.state[@"orderedQueueWitness"]=[w copy];
 check([f.runtime observeQueueWitnessForTypedControlChange:[f snapshot]],
       "fresh same-current changed immediate NEXT UID authorizes the manual queue transition once");
 check(![f.runtime observeQueueWitnessForTypedControlChange:[f snapshot]],
       "the same opaque queue revision cannot authorize a second cleanup");
 NSMutableDictionary*empty=[decodedOrderedWitness(f,s[@"metadata"],nil,nil)mutableCopy];empty[@"queueRevision"]=@"103";
 check([empty[@"nextProjectionComplete"]isEqual:@YES]&&[empty[@"nextTrackCount"]isEqual:@0]&&[empty[@"nextTracks"]count]==0,
       "a successfully decoded full queue carries an explicit complete empty NEXT sentinel");
 f.state[@"orderedQueueWitness"]=[empty copy];
 check([f.runtime observeQueueWitnessForTypedControlChange:[f snapshot]],
       "removing the sole NEXT row is a same-current typed queue change");
 check(![f.runtime observeQueueWitnessForTypedControlChange:[f snapshot]],
       "the same complete empty queue revision authorizes only once");
 NSMutableDictionary*incomplete=[empty mutableCopy];incomplete[@"queueRevision"]=@"104";[incomplete removeObjectForKey:@"nextProjectionComplete"];
 f.state[@"orderedQueueWitness"]=[incomplete copy];
 check(![f.runtime observeQueueWitnessForTypedControlChange:[f snapshot]],
       "an absent empty-prefix completeness marker is unknown and never means queue empty");
 f.state[@"nextURI"]=@"spotify:track:0000000000000000000005";f.state[@"nextUID"]=@"F-uid";f.state[@"nextMetadata"]=@{@"F-only":@"preserve"};
 NSMutableDictionary*later=[decodedOrderedWitness(f,s[@"metadata"],f.state[@"nextMetadata"],nil)mutableCopy];later[@"queueRevision"]=@"105";f.state[@"orderedQueueWitness"]=[later copy];
 check([f.runtime observeQueueWitnessForTypedControlChange:[f snapshot]],
       "a later fresh NEXT row is observed after the explicit empty witness");
 f.state[@"uri"]=f.state[@"nextURI"];f.state[@"uid"]=f.state[@"nextUID"];f.state[@"playbackID"]=@"natural-promotion";
 f.state[@"metadata"]=f.state[@"nextMetadata"];f.state[@"nextURI"]=@"spotify:track:0000000000000000000004";f.state[@"nextUID"]=@"E-uid";
 f.state[@"nextMetadata"]=@{@"E-only":@"preserve"};
 w=[decodedOrderedWitness(f,f.state[@"metadata"],f.state[@"nextMetadata"],nil)mutableCopy];w[@"queueRevision"]=@"106";f.state[@"orderedQueueWitness"]=[w copy];
 check(![f.runtime observeQueueWitnessForTypedControlChange:[f snapshot]],
       "natural promotion changes current occurrence and never masquerades as a user queue edit");
 [f.runtime setValue:@NO forKey:@"firstRefreshCleanupDebt"];
 [f.runtime setValue:@{@"state":@"applied"} forKey:@"autoplayNativeReceipt"];
 f.state[@"nextURI"]=@"spotify:track:0000000000000000000006";f.state[@"nextUID"]=@"replacement-head";
 NSMutableDictionary *replacement=[decodedOrderedWitness(f,f.state[@"metadata"],f.state[@"nextMetadata"],nil) mutableCopy];
 replacement[@"queueRevision"]=@"107";f.state[@"orderedQueueWitness"]=replacement;
 check([f.runtime observeQueueWitnessForTypedControlChange:[f snapshot]],
       "removing a Spotify queue head replans even when the active mix used the autoplay writer");

}
@interface SGAutoDJStreamingRuntime (BadgeTest)
- (void)rememberBadgeForPlan:(NSDictionary *)plan binding:(NSArray *)binding;
- (BOOL)awaitingAppliedFadesAt:(double)position snapshot:(NSDictionary *)s;
@end
#import "../../tweak/Sources/Shared/AutoMix/SGAutoDJStreamingPlan.h"
static void testQueueChangeRequiresUnchangedFullMaps(void){
    // Manual queue, 9.2.4. A is 20,645 ms and B is 20,211 ms.
    double rate=20645./20211.;
    check(SGAutoDJFadeClocksMatch(20645,rate,1.,20211,20645,YES) &&
          SGAutoDJFadeClocksMatch(20645,rate,1.,20211,20211,NO),
          "manual beatmatch accepts source overlap or wall overlap");
    check(!SGAutoDJFadeClocksMatch(20645,rate,1.,20211,20645,NO) &&
          !SGAutoDJFadeClocksMatch(20645,rate,1.,20645,20645,YES) &&
          !SGAutoDJFadeClocksMatch(20645,rate,1.,20211,5161,YES),
          "source overlap cannot excuse a stale fade or an unverified route");
    check(!SGAutoDJFadeClocksMatch(20645,NAN,1.,20211,20645,YES) &&
          !SGAutoDJFadeClocksMatch(20645,rate,1.,INFINITY,20645,YES) &&
          !SGAutoDJFadeClocksMatch(20645,rate,1.,20211,0,YES),
          "invalid clocks and missing overlap fail closed");

 @autoreleasepool {
    Fixture *held=automaticFixture();
    [held.runtime setValue:@YES forKey:@"autoActive"];
    [held.runtime setValue:@YES forKey:@"autoDraining"];
    [held.runtime setValue:@YES forKey:@"futureExclusive"];
    [held.runtime setValue:@YES forKey:@"futureCleaning"];
    [held.runtime futureDispatch:@{@"kind":@"queue",@"deadline":@(held.now+8.)} snapshot:[held snapshot]];
    Call *late=held.transport.calls.lastObject;
    [held.runtime automaticDrainTick:[held snapshot] now:held.now+7.9];
    check(late && !late.counter.cancellations,"a live cleanup read keeps its slot before the deadline");
    held.now+=8.1;
    [held.runtime automaticDrainTick:[held snapshot] now:held.now];
    check(late.counter.cancellations==1 && ![[held.runtime valueForKey:@"pending"] boolValue] &&
          ![[held.runtime valueForKey:@"autoPending"] boolValue],"expired cleanup read releases the recommendation slot");
    if (late) futureRespond(held,late,NSData.data);
    check(![held.runtime valueForKey:@"autoQueue"] && ![held.runtime playerMixReadyPair],
          "late cleanup response cannot arm an old transition");
    // Native current-pair refresh may publish its fade geometry only
    // after the player seeks. Reproduce a 122.172 s seek to a 124.291 s
    // transition and require both maps before granting renderer readiness.
    Fixture *lateRead=automaticFixture();
    lateRead.state[@"currentPairOnly"]=@YES;
    lateRead.state[@"position"]=@36.58;
    lateRead.state[@"metadata"]=@{ModeKey:@"auto"};
    lateRead.state[@"contextMetadata"]=@{@"automix.mode_on_tracks":@"true",ModeKey:@"auto"};
    NSArray *seekBinding=firstPairBinding([lateRead snapshot]);
    NSDictionary *applied=@{@"startAms":@124291,@"startBms":@0,@"durationMs":@20000,@"recipe":@"late-read"};
    NSDictionary *token=@{@"token":@"applied"};
    [lateRead.runtime setValue:token forKey:@"firstRefreshReceipt"];
    [lateRead.runtime setValue:@{@"binding":seekBinding,@"start":@124291,@"span":@20000,
        @"recipe":@"late-read",@"appliedPlan":applied,@"receipt":token,
        @"generation":[lateRead.runtime valueForKey:@"generation"],@"requestID":@42} forKey:@"preparedBadge"];
    [lateRead.runtime setValue:seekBinding forKey:@"pair"];
    [lateRead.runtime setValue:seekBinding[0] forKey:@"ownedOccurrence"];
    [lateRead.runtime setValue:@"late-read" forKey:@"ownedRecipe"];
    [lateRead.runtime setValue:applied forKey:@"plan"];
    [lateRead.runtime setValue:@122.291 forKey:@"stagedCutoff"];
    for (NSString *key in @[@"autoActive",@"stagedWaitingIncoming",@"observed",@"ownedObserved",@"acknowledged"])
        [lateRead.runtime setValue:@YES forKey:key];
    check([lateRead.runtime canKeepPreparedPairForSeek:122.172] && ![lateRead.runtime playerMixReadyPair],
          "applied album receipt tolerates a late seek without inventing renderer ownership");
    check([lateRead.runtime awaitingAppliedFadesAt:122.75 snapshot:[lateRead snapshot]] &&
          ![lateRead.runtime awaitingAppliedFadesAt:124.291 snapshot:[lateRead snapshot]] &&
          ![lateRead.runtime canKeepPreparedPairForSeek:123.75],
          "read-only grace ends at the cue and cannot authorize a seek past the cutoff");
    [lateRead.runtime setValue:@117.0 forKey:@"stagedCutoff"];
    check(![lateRead.runtime awaitingAppliedFadesAt:118 snapshot:[lateRead snapshot]],
          "an earlier independent native fallback boundary never moves");
    [lateRead.runtime setValue:@122.291 forKey:@"stagedCutoff"];
    for (NSString *key in @[@"pending",@"restoring",@"restoreNeeded",@"firstRefreshUnknown",@"firstRefreshCleanupPending",@"queueChangePending"]) {
        [lateRead.runtime setValue:@YES forKey:key];
        check(![lateRead.runtime awaitingAppliedFadesAt:122.75 snapshot:[lateRead snapshot]],
              "pending writes and cleanup exclude read-only grace");
        [lateRead.runtime setValue:@NO forKey:key];
    }
    lateRead.state[@"nextUID"]=@"moved";
    check(![lateRead.runtime awaitingAppliedFadesAt:122.75 snapshot:[lateRead snapshot]],
          "a changed queue row cancels the read-only grace");
    Fixture *badge=automaticFixture();
    NSArray *ids=firstPairBinding([badge snapshot]);
    [badge.runtime setValue:ids forKey:@"pair"];
    [badge.runtime setValue:ids[0] forKey:@"ownedOccurrence"];
    [badge.runtime setValue:@"filter-a-b" forKey:@"ownedRecipe"];
    [badge.runtime setValue:@{@"recipe":@"filter-a-b",@"djMixCandidate":@YES,@"startAms":@55497,@"durationMs":@11999} forKey:@"plan"];
    badge.state[@"position"]=@10;
    badge.state[@"metadata"]=@{};
    check(![badge.runtime hasAcknowledgedMixBadge],"no badge before native acknowledgement");
    [badge.runtime setValue:@YES forKey:@"acknowledged"];
    check([badge.runtime hasAcknowledgedMixBadge] && ![badge.runtime playerMixReadyPair],"ack without echo enables badge only, never renderer ownership");
    badge.state[@"metadata"]=@{RecipeKey:@"conflicting"};
    check(![badge.runtime hasAcknowledgedMixBadge],"conflicting recipe suppresses prepared badge");
    badge.state[@"metadata"]=@{};
    badge.state[@"position"]=@68;
    check(![badge.runtime hasAcknowledgedMixBadge],"expired cue hides badge");
    badge.state[@"position"]=@10;
    [badge.runtime setValue:@NO forKey:@"acknowledged"];
    [badge.runtime setValue:nil forKey:@"ownedRecipe"];
    [badge.runtime setValue:@{@"binding":ids,@"start":@55497,@"span":@11999,@"recipe":@"filter-a-b"} forKey:@"preparedBadge"];
    check([badge.runtime hasAcknowledgedMixBadge] && ![badge.runtime playerMixReadyPair],"verified first single transition retains display after lease release");
    check(![badge.runtime canKeepPreparedPairForSeek:20],"a badge alone cannot preserve an unconfirmed seek");
    NSDictionary *displayOnly=[badge.runtime valueForKey:@"preparedBadge"];
    NSDictionary *receipt=@{@"token":NSUUID.UUID.UUIDString};
    NSDictionary *plan=@{@"recipe":@"verified-ab",@"startAms":@221500,@"durationMs":@21334,
                         @"startBms":@7526,@"outgoingSourceSeconds":@247.833,@"incomingSourceSeconds":@206.010};
    [badge.runtime setValue:receipt forKey:@"firstRefreshReceipt"];
    [badge.runtime setValue:@{@"binding":ids,@"start":@221500,@"span":@21334,@"recipe":@"verified-ab",
        @"appliedPlan":plan,@"receipt":receipt,@"generation":[badge.runtime valueForKey:@"generation"],
        @"requestID":@1} forKey:@"preparedBadge"];
    check([[badge.runtime playerMixReadyPair][@"startAms"] isEqual:@221500] &&
        [badge.runtime canKeepPreparedPairForSeek:218.25],"applied native pair survives missing UI metadata");
    check([[badge.runtime playerMixReadyPair][@"incomingSourceSeconds"] isEqual:@206.010],
        "the first transition retains B's full source duration for the player clock");
    badge.state[@"metadata"]=@{RecipeKey:@"other"};
    check(![badge.runtime playerMixReadyPair],"conflicting metadata cancels native readiness");
    badge.state[@"metadata"]=@{};
    [badge.runtime setValue:nil forKey:@"firstRefreshReceipt"];
    check(![badge.runtime playerMixReadyPair],"released receipt cannot drive a seek");
    [badge.runtime setValue:displayOnly forKey:@"preparedBadge"];
    badge.state[@"metadata"]=@{RecipeKey:@"filter-a-b"};
    check([badge.runtime canKeepPreparedPairForSeek:20],"early seek preserves the exact confirmed player recipe");
    check(![badge.runtime canKeepPreparedPairForSeek:54],"a seek into the cue margin requires replanning");
    badge.state[@"nextUID"]=@"replacement";
    check(![badge.runtime canKeepPreparedPairForSeek:20],"do not keep the badge for a different queue head");
    badge.state[@"nextUID"]=ids[2];
    badge.state[@"metadata"]=@{};
    badge.state[@"pauseResumeReadyPair"]=pauseResumeReadyMarkerForSnapshot([badge snapshot]);
    badge.state[@"paused"]=@YES;
    badge.state[@"playing"]=@NO;
    badge.state[@"localOutput"]=@NO;
    [badge.runtime tick];
    check([badge.runtime hasAcknowledgedMixBadge] && ![badge.runtime playerMixReadyPair],
          "pause keeps the exact prepared label without granting renderer ownership");
    badge.state[@"nextUID"]=@"other";
    check(![badge.runtime hasAcknowledgedMixBadge],"pause cannot retain a label for another next track");
    badge.state[@"nextUID"]=ids[2];
    badge.state[@"paused"]=@NO;
    badge.state[@"playing"]=@YES;
    check([badge.runtime hasAcknowledgedMixBadge],"prepared badge stays while local audio reconnects");
    badge.state[@"localOutput"]=@YES;
    [badge.state removeObjectForKey:@"pauseResumeReadyPair"];
    check([badge.runtime hasAcknowledgedMixBadge],"same pair restores the prepared badge after resume");
    badge.state[@"controlRevision"]=@999;
    check(![badge.runtime hasAcknowledgedMixBadge],"old receipt cannot cross a queue edit");
    NSArray *newPair=firstPairBinding([badge snapshot]);
    [badge.runtime setValue:ids forKey:@"firstRefreshBinding"];
    [badge.runtime setValue:@YES forKey:@"firstPairStageFailed"];
    [badge.runtime rememberBadgeForPlan:@{@"recipe":@"next",@"djMixCandidate":@YES,@"startAms":@105376,@"durationMs":@5000} binding:newPair];
    check([badge.runtime hasAcknowledgedMixBadge],"following acknowledged pair displays independently of first transition");
    badge.state[@"nextUID"]=@"replacement";
    check(![badge.runtime hasAcknowledgedMixBadge],"replacement occurrence invalidates badge");
 }

 Fixture*f=automaticFixture();f.state[@"metadata"]=@{RecipeKey:@"settled-current-recipe",ModeKey:@"auto"};
 f.state[@"nextMetadata"]=@{@"B-only":@"before-edit"};NSDictionary*s=[f snapshot];NSDictionary*current=[s[@"metadata"]copy];
 NSDictionary*incoming=[s[@"nextMetadata"]copy];NSMutableDictionary*w=[decodedOrderedWitness(f,current,incoming,nil) mutableCopy];
 w[@"queueRevision"]=@"rev-before";f.state[@"orderedQueueWitness"]=[w copy];
 NSDictionary*receipt=refreshReceiptForIdentity(s);
 NSArray*binding=firstPairBinding(s);
 [f.runtime setValue:binding forKey:@"pair"];
 [f.runtime setValue:binding[0] forKey:@"ownedOccurrence"];
 [f.runtime setValue:current[RecipeKey] forKey:@"ownedRecipe"];
 [f.runtime setValue:@YES forKey:@"acknowledged"];
 [f.runtime setValue:@YES forKey:@"observed"];
 [f.runtime setValue:@YES forKey:@"ownedObserved"];
 [f.runtime setValue:@YES forKey:@"firstRefreshCleanupDebt"];
 [f.runtime setValue:@NO forKey:@"firstRefreshCleanupUnknown"];
 [f.runtime setValue:@NO forKey:@"firstRefreshUnknown"];
 [f.runtime setValue:receipt forKey:@"firstRefreshReceipt"];
 check([f.runtime beginQueueChange],"settled exact pair allows tail edit while retaining known first-refresh cleanup debt");
 NSMutableDictionary*changed=[incoming mutableCopy];changed[@"B-only"]=@"changed-by-user";f.state[@"nextMetadata"]=changed;
 w=[decodedOrderedWitness(f,current,changed,nil) mutableCopy];w[@"queueRevision"]=@"rev-after";f.state[@"orderedQueueWitness"]=[w copy];
 check(![f.runtime finishQueueChangeAfterFreshQueueRead],
       "same A/B IDs and new revision cannot preserve edit when full B metadata changed");
 check([[f.runtime valueForKey:@"firstRefreshReceipt"]isEqual:receipt]&&[[f.runtime valueForKey:@"firstRefreshCleanupDebt"]boolValue],
       "queue edit preserves the original receipt-bound cleanup debt after witness mismatch");
}
static SGAutoDJModeLease*acknowledgedIncomingModeLease(Fixture*f,NSDictionary**transactionMap){
 NSDictionary*s=[f snapshot];NSArray*initial=[s[@"trackRecords"]copy];SGAutoDJModeLease*lease=[SGAutoDJModeLease new];NSString*error=nil;
 check([lease reconcileEnabled:YES sessionID:s[@"sessionID"] contextURI:s[@"contextURI"] records:initial error:&error],"incoming lease starts from complete exact native records");
 NSDictionary*incoming=@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"uri":s[@"nextURI"],@"uid":s[@"nextUID"],@"metadata":s[@"nextMetadata"]};
 NSDictionary*operation=[lease nextOperationForIncomingTrack:incoming error:&error];
 check([operation[@"kind"]isEqual:@"set"],"incoming A/B mode operation is owned before ACK");
 if(operation)[lease completeOperationID:operation[@"operationID"] outcome:SGAutoDJModeLeaseAcknowledged];
 NSMutableDictionary*map=[operation[@"metadata"]mutableCopy]?:[NSMutableDictionary new];map[TransactionKey]=@"native-transaction-pending";
 if(transactionMap)*transactionMap=[map copy];
 if(operation){NSMutableDictionary*echo=[map mutableCopy];[echo removeObjectForKey:TransactionKey];NSMutableArray*records=[initial mutableCopy];
  for(NSUInteger i=0;i<records.count;++i)if([records[i][@"uid"]isEqual:s[@"nextUID"]]&&[records[i][@"uri"]isEqual:s[@"nextURI"]]){
   NSMutableDictionary*row=[records[i]mutableCopy];row[@"metadata"]=[echo copy];row[@"canonicalMode"]=@"auto";records[i]=[row copy];break;}
  check([lease reconcileEnabled:YES sessionID:s[@"sessionID"] contextURI:s[@"contextURI"] records:records error:&error],
        "incoming owned mode lease settles ACK from a clean exact auto echo");}
 return lease;
}
static NSArray*firstPairBinding(NSDictionary*s){NSArray*origin=@[s[@"uri"],s[@"uid"],s[@"sessionID"],s[@"playbackID"],s[@"contextURI"]];return @[origin,s[@"nextURI"],s[@"nextUID"],s[@"blendSeconds"]?:@5,s[@"controlRevision"]?:@0];}
static NSDictionary *inheritedParentProofFixture(NSDictionary*s){
 NSString*owner=@"fixture-owner";NSArray*identity=@[s[@"sessionID"],s[@"contextURI"],s[@"playbackID"],s[@"uri"],s[@"uid"],s[@"controlRevision"]];
 return @{@"schema":@"vitrine.autodj.inherited-context-auto-queue.v1",@"owner":owner,@"boundIdentity":identity,
  @"parentContextMetadata":@{@"automix.mode":@"auto",@"automix.mode_on_tracks":@"true",@"automix.queue":@"true",
    @"automix.autoplay":@"true",@"vitrine.autodj.initial-mode-owner":owner}};
}
static Fixture*inheritedModeReleaseFixture(NSDictionary*options){
 Fixture*f=automaticFixture();NSString*uri=@"spotify:track:0000000000000000000001";f.state[@"uri"]=uri;f.state[@"uid"]=@"A-uid";
 NSString *context=options[@"catalogueContext"]?:uri;
 f.state[@"nextURI"]=@"spotify:track:0000000000000000000002";f.state[@"nextUID"]=@"B-uid";f.state[@"contextURI"]=context;
 f.state[@"playbackID"]=@"inherited-mode-A";f.state[@"position"]=@0;f.state[@"fixtureSourceBounds"]=@YES;
 f.state[@"metadata"]=@{ModeKey:@"auto",RecipeKey:@"owned-A-recipe",@"context_uri":context,@"A-only":@"preserve"};
 NSMutableDictionary*incoming=[@{@"B-only":@"preserve",@"manually_queued":@"true",@"is_queued":@"true"}mutableCopy];if([options[@"explicitIncomingMode"]isEqual:@YES])incoming[ModeKey]=@"auto";
 f.state[@"nextMetadata"]=[incoming copy];f.state[@"diagnosticInheritedQueueMode"]=options[@"pref"]?:([options[@"replay"]isEqual:@YES]?@YES:@NO);
 f.state[@"diagnosticInheritedQueueReplay"]=options[@"replay"]?:@NO;
 BOOL contextQueue=options[@"contextQueue"]?[options[@"contextQueue"]isEqual:@YES]:YES;
 f.state[@"contextMetadata"]=@{@"automix.mode":@"auto",@"automix.mode_on_tracks":@"true",@"automix.queue":contextQueue?@"true":@"false",
  @"automix.autoplay":@"true",@"vitrine.autodj.initial-mode-owner":@"fixture-owner",@"context_uri":context};
 NSDictionary*s=[f snapshot];NSMutableDictionary*w=[inheritedModeQueueWitness(f,s[@"metadata"],s[@"nextMetadata"])mutableCopy];
 f.state[@"inheritedQueueContextOwnership"]=@{@"available":options[@"ownerBound"]?:@YES,
  @"schema":@"vitrine.autodj.inherited-context-ownership.v1",@"owner":@"fixture-owner",@"ownerMarker":@"fixture-owner",
  @"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],
  @"currentOccurrence":@{@"playbackID":s[@"playbackID"],@"uri":s[@"uri"],@"uid":s[@"uid"]},
  @"controlRevision":s[@"controlRevision"]};
 if([options[@"badNextUID"]isEqual:@YES]){NSMutableDictionary*row=[w[@"nextTracks"][0]mutableCopy];row[@"uid"]=@"wrong-B";w[@"nextTracks"]=@[row];}
 f.state[@"orderedQueueWitness"]=[w copy];s=[f snapshot];
 NSArray*binding=firstPairBinding(s),*occurrence=binding[0];NSDictionary*receipt=refreshReceiptForIdentity(s);
 NSMutableDictionary*before=[@{@"readOnly":@YES,@"available":@YES,@"sourceOccurrenceBound":@YES,@"controlMatches":@YES,
  @"rawQueueAdmissionFlagKnown":options[@"beforeKnown"]?:@YES,@"rawQueueAdmissionFlag":options[@"beforeValue"]?:@YES}mutableCopy];
 NSMutableDictionary*after=[before mutableCopy];after[@"rawQueueAdmissionFlagKnown"]=options[@"afterKnown"]?:@YES;after[@"rawQueueAdmissionFlag"]=options[@"afterValue"]?:@YES;
 for(NSString*k in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"controlRevision"]){before[k]=s[k];after[k]=s[k];}
 NSDictionary*answer=@{@"invoked":@YES,@"originalNativeRefreshCompleted":@YES,@"receiptApplied":@YES,@"receiptIdentityVerified":@YES,
  @"rendererVerified":@NO,@"nativeReceipt":receipt,@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],
  @"playbackID":s[@"playbackID"],@"uri":s[@"uri"],@"uid":s[@"uid"],@"controlRevision":s[@"controlRevision"],
  @"cachedControllerBeforeRefresh":[before copy],@"cachedControllerAfterRefresh":[after copy]};
 [f.runtime setValue:@YES forKey:@"autoActive"];[f.runtime setValue:@[s[@"sessionID"],s[@"contextURI"]] forKey:@"autoScope"];
 [f.runtime setValue:binding forKey:@"firstRefreshBinding"];[f.runtime setValue:binding forKey:@"firstRefreshScope"];
 [f.runtime setValue:occurrence forKey:@"ownedOccurrence"];[f.runtime setValue:@"owned-A-recipe" forKey:@"ownedRecipe"];
 [f.runtime setValue:@YES forKey:@"acknowledged"];[f.runtime setValue:@YES forKey:@"observed"];[f.runtime setValue:@YES forKey:@"ownedObserved"];
 [f.runtime setValue:receipt forKey:@"firstRefreshReceipt"];[f.runtime setValue:@YES forKey:@"firstRefreshCleanupDebt"];
 [f.runtime setValue:answer forKey:@"firstRefreshResult"];[f.runtime setValue:@"native-refresh-completed" forKey:@"firstRefreshState"];
 [f.runtime setValue:@YES forKey:@"firstPairStaging"];[f.runtime setValue:@YES forKey:@"firstPairModeReleasePending"];
 [f.runtime setValue:@(f.now+5) forKey:@"firstPairReleaseDeadline"];
 [f.runtime setValue:@(f.now+18) forKey:@"firstPairDeadline"];
 if(![f.state[@"diagnosticInheritedQueueMode"]isEqual:@YES]){
  [f.runtime setValue:binding forKey:@"inheritedManualModeHoldPair"];
  [f.runtime setValue:inheritedParentProofFixture(s) forKey:@"inheritedManualModeHoldProof"];
 }
#if SG_DRIVER
 [f.runtime setValue:@([f.state[@"diagnosticInheritedQueueMode"]isEqual:@YES]) forKey:@"diagnosticInheritedQueueModeRequested"];
 [f.runtime setValue:@([options[@"replay"]isEqual:@YES]) forKey:@"diagnosticInheritedQueueReplayRequested"];
 [f.runtime setValue:binding forKey:@"diagnosticInheritedQueueModeRequestPair"];
 [f.runtime setValue:@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"playbackID":s[@"playbackID"],
  @"uri":s[@"uri"],@"uid":s[@"uid"],@"nextURI":s[@"nextURI"],@"nextUID":s[@"nextUID"]} forKey:@"diagnosticInheritedQueueModeIdentity"];
#endif
 return f;
}
static void testInheritedQueueModeExperiment(void){
 Fixture*valid=inheritedModeReleaseFixture(@{});NSDictionary*s=[valid snapshot];
 [valid.runtime automaticTick:s now:valid.now];NSDictionary*validStatus=[valid.runtime status];
 check([validStatus[@"firstTransition"][@"state"]isEqual:@"first-A-B-inherited-queue-mode"]&&
       [validStatus[@"firstTransition"][@"result"][@"inheritedQueueModeExperiment"][@"incomingModeWriteSuppressed"]isEqual:@YES],
       "exact receipt, manual NEXT, context-owner and before/after raw queue-flag proof admits the distinct A-only state");
 check(valid.transport.calls.count==1&&[valid.transport.calls[0].method isEqual:@"SetQueue"]&&[[valid.runtime valueForKey:@"firstPairModeReleasePending"]isEqual:@NO]&&
       [[valid.runtime valueForKey:@"modes"]priorModeForOwnedTrack:@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"uri":s[@"nextURI"],@"uid":s[@"nextUID"]}]==nil&&
       [[valid.runtime valueForKey:@"modes"]readinessForTrack:@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"uri":s[@"nextURI"],@"uid":s[@"nextUID"]}]==SGAutoDJModeLeaseUnknown,
       "A-only state sends no B write and creates no incoming mode ownership or readiness");
 BOOL samePairHeld=[valid.runtime firstPairHoldIncomingMode:[valid snapshot] now:valid.now];
 check(samePairHeld&&valid.transport.calls.count==1&&[[valid.runtime valueForKey:@"inheritedManualModeHoldPair"]isEqual:firstPairBinding([valid snapshot])],
       "same admitted pair remains protected from later ordinary incoming mode SETs");
 valid.state[@"diagnosticInheritedQueueMode"]=@NO;
 BOOL preferenceOffHeld=[valid.runtime firstPairHoldIncomingMode:[valid snapshot] now:valid.now];
 check(preferenceOffHeld&&valid.transport.calls.count==1,
       "ordinary incoming-mode suppression is bound to native context ownership and pair, not a diagnostic preference");
 Fixture*readGap=inheritedModeReleaseFixture(@{});
 NSDictionary*exactQueue=readGap.state[@"orderedQueueWitness"];
 [readGap.runtime setValue:@"preparing-first-A-B" forKey:@"firstRefreshState"];
 readGap.state[@"orderedQueueWitness"]=nil;
 check([readGap.runtime firstPairHoldIncomingMode:[readGap snapshot] now:readGap.now]&&
       ![[readGap.runtime valueForKey:@"firstPairStageFailed"]boolValue]&&readGap.transport.calls.count==0,
       "invalidated queue during publication keeps B held without declaring fallback or issuing a write");
 readGap.state[@"orderedQueueWitness"]=exactQueue;
 check([readGap.runtime firstPairHoldIncomingMode:[readGap snapshot] now:readGap.now]&&
       ![[readGap.runtime valueForKey:@"firstPairStageFailed"]boolValue],
       "a renewed exact manual queue witness preserves the original first-pair hold");
 NSMutableDictionary*conflictingQueue=[exactQueue mutableCopy];
 conflictingQueue[@"nextTracks"]=@[];
 readGap.state[@"orderedQueueWitness"]=conflictingQueue;
 check([readGap.runtime firstPairHoldIncomingMode:[readGap snapshot] now:readGap.now]&&
       [[readGap.runtime valueForKey:@"firstPairStageFailed"]boolValue]&&readGap.transport.calls.count==0,
       "fresh conflicting queue still fails closed without an incoming mode write");
 Fixture*changedControl=inheritedModeReleaseFixture(@{});NSDictionary*changedSnapshot=[changedControl snapshot];
 [changedControl.runtime automaticTick:changedSnapshot now:changedControl.now];changedControl.state[@"controlRevision"]=@2;
 check(![changedControl.runtime firstPairHoldIncomingMode:[changedControl snapshot] now:changedControl.now]&&
       ![[changedControl.runtime valueForKey:@"inheritedManualModeHoldProof"]isEqual:inheritedParentProofFixture([changedControl snapshot])]&&changedControl.transport.calls.count==1,
       "changed control revision invalidates inherited-mode admission without issuing a B write");
 Fixture*changedOccurrence=inheritedModeReleaseFixture(@{});NSDictionary*occurrenceSnapshot=[changedOccurrence snapshot];
 [changedOccurrence.runtime automaticTick:occurrenceSnapshot now:changedOccurrence.now];changedOccurrence.state[@"nextUID"]=@"new-B-occurrence";
 check(![changedOccurrence.runtime firstPairHoldIncomingMode:[changedOccurrence snapshot] now:changedOccurrence.now]&&
       ![[changedOccurrence.runtime valueForKey:@"inheritedManualModeHoldPair"]isEqual:firstPairBinding([changedOccurrence snapshot])],
       "a genuinely different NEXT occurrence is not blocked by the old inherited-mode pair");
 for(NSDictionary*bad in @[
   @{@"ownerBound":@NO},@{@"beforeKnown":@NO},@{@"beforeValue":@NO},@{@"afterKnown":@NO},@{@"afterValue":@NO},
   @{@"explicitIncomingMode":@YES},@{@"badNextUID":@YES},@{@"contextQueue":@NO}]){
  Fixture*g=inheritedModeReleaseFixture(bad);NSDictionary*gs=[g snapshot];[g.runtime automaticTick:gs now:g.now];
  BOOL gatePassed=![[g.runtime status][@"firstTransition"][@"state"]isEqual:@"first-A-B-inherited-queue-mode"]&&
        g.transport.calls.count==0&&[[g.runtime valueForKey:@"modes"]readinessForTrack:@{@"sessionID":gs[@"sessionID"],@"contextURI":gs[@"contextURI"],@"uri":gs[@"nextURI"],@"uid":gs[@"nextUID"]}]==SGAutoDJModeLeaseUnknown;
  check(gatePassed,
        "missing owner/flag, explicit B mode, stale NEXT, changed preference or queue context fails closed without a B write");
  if(!gatePassed)NSLog(@"INHERITED GATE FAILURE options=%@ state=%@ failed=%@ calls=%@",bad,[g.runtime status][@"firstTransition"][@"state"],[g.runtime valueForKey:@"firstPairStageFailed"],g.transport.calls);
 }
}
static Fixture *inheritedQueueRecipeDispatchFixture(void){
 NSString *third=@"spotify:track:0000000000000000000003";
 Fixture*f=inheritedModeReleaseFixture(@{});f.state[@"contextMetadata"]=@{@"automix.mode":@"auto",
  @"automix.mode_on_tracks":@"true",@"automix.queue":@"true",@"automix.autoplay":@"true",
  @"vitrine.autodj.initial-mode-owner":@"fixture-owner",@"context_uri":f.state[@"contextURI"]};
 NSDictionary*s=[f snapshot];NSMutableData*wire=NSMutableData.data;integer(wire,1,120);
 bytes(wire,2,automaticProvidedBy(s[@"uri"],s[@"uid"],s[@"metadata"],@"context"));
 bytes(wire,3,automaticProvidedBy(s[@"nextURI"],s[@"nextUID"],@{@"B-only":@"keep"},@"queue"));
 bytes(wire,3,automaticProvidedBy(third,FUC,@{@"C-only":@"keep"},@"queue"));
 NSDictionary*decoded=SGAutoDJOrderedQueueDecode(wire,s[@"uri"],s[@"uid"],NULL);
 NSMutableDictionary*q=[decoded mutableCopy];q[@"setQueueSourceWire"]=wire;q[@"acceptedGeneration"]=@120;
 q[@"receivedAt"]=@(f.now);q[@"boundIdentity"]=[f.runtime futureNativeBinding:s];
 f.state[@"orderedQueueWitness"]=q;
 [f.runtime setValue:@YES forKey:@"autoActive"];
 [f.runtime setValue:@[s[@"sessionID"],s[@"contextURI"]] forKey:@"autoScope"];
 [f.runtime setValue:@YES forKey:@"futureExclusive"];
 [f.runtime setValue:q forKey:@"autoQueue"];
 [f.runtime setValue:q forKey:@"futureSourceQueue"];
 [f.runtime setValue:[f.runtime futureNativeBinding:s] forKey:@"autoQueueScope"];
 [f.runtime setValue:@(f.now) forKey:@"autoQueueAt"];
 SGAutoDJPairClaims*claims=[SGAutoDJPairClaims new];[claims reconcileEnabled:YES sessionID:s[@"sessionID"] contextURI:s[@"contextURI"] error:NULL];
 [f.runtime setValue:claims forKey:@"autoClaims"];
 NSArray*records=[f.runtime futureLeaseRecords:q snapshot:s];
 [[f.runtime valueForKey:@"modes"]reconcileEnabled:YES sessionID:s[@"sessionID"] contextURI:s[@"contextURI"] records:records error:NULL];
 [[f.runtime valueForKey:@"recipes"]reconcileEnabled:YES sessionID:s[@"sessionID"] contextURI:s[@"contextURI"] records:records error:NULL];
 return f;
}
static void testInheritedQueueRecipeUnknownSetQueueOutcome(void){
 for(unsigned lost=0;lost<2;++lost){
  Fixture*f=inheritedQueueRecipeDispatchFixture();NSDictionary*s=[f snapshot];
  NSString *third=@"spotify:track:0000000000000000000003";
  NSDictionary*supervisor=[f.runtime futureSupervisor:s];NSDictionary*proof=supervisor[@"inheritedParentContextProof"];
  NSDictionary*b=s[@"orderedQueueWitness"][@"nextTracks"][0][@"metadata"];
  NSMutableDictionary*replacement=[b mutableCopy];replacement[RecipeKey]=@"typed-recipe-only-test";
  NSDictionary*action=@{@"kind":@"queueRecipe",@"purpose":@"publishFutureRecipe",@"role":@"next",@"rawIndex":@0,
   @"uri":s[@"nextURI"],@"uid":s[@"nextUID"],@"adjacentURI":third,@"adjacentUID":FUC,
   @"queueRevision":s[@"orderedQueueWitness"][@"queueRevision"],@"expectedMetadata":b,
   @"replacementMetadata":replacement,@"inheritedParentContextProof":proof,
   @"outgoingIdentity":@[s[@"nextURI"],s[@"nextUID"]],@"incomingIdentity":@[third,FUC],
   @"deadline":@(f.now+8),@"generation":@1,@"stage":@"write-b"};
  [f.runtime futureDispatch:action snapshot:s];
  check(f.transport.calls.count==1&&[f.transport.calls[0].method isEqual:@"SetQueue"],
        "manual NEXT recipe publication uses one guarded SetQueue request");
  if(!f.transport.calls.count)continue;
  Call*call=f.transport.calls[0];
  if(lost){f.now+=9;[f.runtime tick];pump(.02);}
  else{futureRespond(f,call,NSData.data);pump(.02);}
  NSDictionary*status=[f.runtime status];
  check([status[@"recipeOwnership"][@"owned"]unsignedIntegerValue]>0&&
        [status[@"recipeOwnership"][@"operations"]unsignedIntegerValue]==0,
        lost?"lost SetQueue reply expires as unknown while retaining manual recipe debt":
             "malformed SetQueue reply is unknown and retains manual recipe debt");
  check(f.transport.calls.count==1,"unknown manual SetQueue outcome is not blindly retried");
 }
}
static void testManualPromotionRetainsAdmittedSourceBounds(void){
 Fixture *f=inheritedModeReleaseFixture(@{});
 NSDictionary *s=[f snapshot];
 NSMutableDictionary *prior=[s mutableCopy];
 NSMutableDictionary *identity=[NSMutableDictionary dictionary];
 for(NSString *key in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"nextURI",@"nextUID",@"controlRevision"])
  identity[key]=prior[key];
 NSString *token=NSUUID.UUID.UUIDString;
 prior[@"sourceDurationToken"]=token;
 prior[@"sourceDurationBounds"]=@{@"identity":identity,@"token":token,
    @"proof":@"TRACK_V4=10.duration7.sint32-ms",@"generation":@1,
    @"issuedAt":@(f.now),@"expiresAt":@(f.now+30),@"outgoingSeconds":@73.053,@"incomingSeconds":@98.544};
 prior[@"nativeSourceBounds"]=prior[@"sourceDurationBounds"];
 check(SGAutoDJVerifiedSourceBounds(prior,f.now)!=nil,"manual promotion fixture starts with attested source bounds");
 check([f.runtime futureSupervisor:s][@"inheritedParentContextProof"]!=nil,"manual promotion fixture binds the inherited parent");
 [f.runtime setValue:prior forKey:@"futureManualPriorSnapshot"];
 [f.runtime setValue:firstPairBinding(prior) forKey:@"futureManualPriorPair"];
 [f.runtime setValue:@(f.now) forKey:@"futureManualPriorAdmissionAt"];
 [f.runtime setValue:[f.runtime valueForKey:@"generation"] forKey:@"futureManualPriorGeneration"];
 NSDictionary *pair=@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],
    @"playbackID":s[@"playbackID"],@"controlRevision":s[@"controlRevision"],
    @"outgoingURI":s[@"uri"],@"outgoingUID":s[@"uid"],
    @"incomingURI":s[@"nextURI"],@"incomingUID":s[@"nextUID"]};
 [f.runtime setValue:@{@"pairOccurrence":pair,@"startAms":@67250,@"durationMs":@5000,
    @"sourceDurationToken":token} forKey:@"plan"];
 f.now+=66;
 NSMutableDictionary *live=[s mutableCopy];
 [live removeObjectForKey:@"nativeSourceBounds"];
 live[@"position"]=@65.76;live[@"duration"]=@64.25;
 [f.runtime observeInheritedManualTransition:live now:f.now];
 check([f.runtime valueForKey:@"futureManualLastOutgoingSnapshot"]!=nil,
       "manual promotion observes the native lead-in after the admitted duration read has expired");
 [f.runtime setValue:nil forKey:@"futureManualLastOutgoingSnapshot"];
 live[@"duration"]=@62;
 [f.runtime observeInheritedManualTransition:live now:f.now];
 check(![f.runtime valueForKey:@"futureManualLastOutgoingSnapshot"],
       "unrelated early projection does not authorize manual promotion observation");
 [f.runtime setValue:nil forKey:@"plan"];
 live[@"duration"]=@64.25;
 for(NSNumber *length in @[@98544,@98543]){
  NSDictionary *cataloguePlan=@{@"pairOccurrence":pair,@"startAms":@67250,@"durationMs":@5000,
      @"sourceDurationsMs":@{s[@"uri"]:@73053,s[@"nextURI"]:length}};
  [f.runtime setValue:@{@"plan":cataloguePlan,@"inheritedManualQueuePromotion":@YES} forKey:@"autoCurrent"];
  [f.runtime setValue:nil forKey:@"futureManualLastOutgoingSnapshot"];
  [f.runtime observeInheritedManualTransition:live now:f.now];
  BOOL observed=[f.runtime valueForKey:@"futureManualLastOutgoingSnapshot"]!=nil;
  check(observed==[length isEqual:@98544],
        "an exactly promoted catalogue plan observes the next handoff only with matching source lengths");
 }
}
static void testCataloguePromotionUsesConfirmedIncomingCue(void){
 Fixture *f=inheritedModeReleaseFixture(@{@"catalogueContext":@"spotify:album:0000000000000000000003"});
 NSMutableDictionary *prior=[[f snapshot] mutableCopy];
 NSArray *keys=@[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"nextURI",@"nextUID",@"controlRevision"];
 NSMutableDictionary *identity=[NSMutableDictionary new];
 for(NSString *key in keys)identity[key]=prior[key];
 NSString *token=NSUUID.UUID.UUIDString;
 prior[@"nativeSourceBounds"]=@{@"identity":identity,@"token":token,
   @"proof":@"TRACK_V4=10.duration7.sint32-ms",@"generation":@1,
   @"issuedAt":@(f.now),@"expiresAt":@(f.now+2),@"outgoingSeconds":@259.266,@"incomingSeconds":@129.697};
 NSDictionary *pair=@{@"sessionID":prior[@"sessionID"],@"contextURI":prior[@"contextURI"],
   @"playbackID":prior[@"playbackID"],@"controlRevision":prior[@"controlRevision"],
   @"outgoingURI":prior[@"uri"],@"outgoingUID":prior[@"uid"],@"incomingURI":prior[@"nextURI"],@"incomingUID":prior[@"nextUID"]};
 [f.runtime setValue:prior forKey:@"futureManualPriorSnapshot"];
 [f.runtime setValue:firstPairBinding(prior) forKey:@"futureManualPriorPair"];
 [f.runtime setValue:@(f.now) forKey:@"futureManualPriorAdmissionAt"];
 [f.runtime setValue:[f.runtime valueForKey:@"generation"] forKey:@"futureManualPriorGeneration"];
 [f.runtime setValue:@{@"manualCatalogueReturnIteration":@"0"} forKey:@"futureManualPriorAdmission"];
 [f.runtime setValue:@{@"paired":@YES,@"echoed":@YES} forKey:@"futureManualRecipeEcho"];
 [f.runtime setValue:@{@"pairOccurrence":pair,@"startAms":@230080,@"startBms":@4850,
    @"durationMs":@10400,@"sourceDurationToken":token} forKey:@"plan"];
 [f.runtime setValue:@"first-A-B-inherited-queue-mode" forKey:@"firstRefreshState"];
 f.now+=210;
 NSMutableDictionary *last=[prior mutableCopy];
 [last removeObjectForKey:@"nativeSourceBounds"];
 last[@"position"]=@213;last[@"duration"]=@227.08;
 [f.runtime observeInheritedManualTransition:last now:f.now];
 check(![f.runtime valueForKey:@"futureManualLastOutgoingSnapshot"],
   "early catalogue progress alone does not authorize promotion");
 [f.runtime setValue:@{@"inheritedQueueReplay":@{@"plannedTimingEchoVerified":@YES,@"semanticQueuePreserved":@YES}}
              forKey:@"firstRefreshResult"];
 [f.runtime observeInheritedManualTransition:last now:f.now];
 check([[f.runtime valueForKey:@"futureManualLastOutgoingSnapshot"][@"manualCatalogueObservedIncomingCue"]isEqual:@4850],
   "replayed catalogue pair retains the exact entry cue even with a projected lead-in");
 NSMutableDictionary *promoted=[last mutableCopy];
 promoted[@"uri"]=last[@"nextURI"];promoted[@"uid"]=last[@"nextUID"];promoted[@"playbackID"]=@"B";
 promoted[@"nextURI"]=@"spotify:track:0000000000000000000004";promoted[@"nextUID"]=@"C-uid";
 NSMutableDictionary *ownership=[last[@"inheritedQueueContextOwnership"] mutableCopy];
 ownership[@"currentOccurrence"]=@{@"playbackID":@"B",@"uri":promoted[@"uri"],@"uid":promoted[@"uid"]};
 promoted[@"inheritedQueueContextOwnership"]=ownership;
 promoted[@"position"]=@0.5;
 [f.runtime observeInheritedManualTransition:promoted now:f.now+.4];
 check(![f.runtime valueForKey:@"futureManualPromotionSnapshot"],
   "an early start at the beginning of the song cannot borrow a nonzero entry cue");
 promoted[@"position"]=@5.23;
 [f.runtime observeInheritedManualTransition:promoted now:f.now+.8];
 check([[f.runtime valueForKey:@"futureManualPromotionSnapshot"][@"playbackID"]isEqual:@"B"],
   "the exact promoted occurrence enters the bounded queue proof window");
}

static void testPromotedManualCurrentQueueRecipeDispatch(void){
 for(unsigned invalidProof=0;invalidProof<2;++invalidProof){
 Fixture*f=inheritedModeReleaseFixture(@{});NSString*A=@"spotify:track:0000000000000000000001";
 NSString*B=@"spotify:track:0000000000000000000002";NSString*C=@"spotify:track:0000000000000000000003";
 NSString*D=@"spotify:track:0000000000000000000004";NSString*BU=FUB,*CU=FUC,*DU=@"D-uid";
 f.state[@"uri"]=B;f.state[@"uid"]=BU;f.state[@"playbackID"]=@"promoted-B";
 f.state[@"contextURI"]=A;f.state[@"metadata"]=@{RecipeKey:@"B-recipe",@"B-current":@"preserve"};
 f.state[@"nextURI"]=C;f.state[@"nextUID"]=CU;f.state[@"nextMetadata"]=@{@"C-only":@"keep"};
 f.state[@"futureIdentities"]=@[@{@"uri":C,@"uid":CU},@{@"uri":D,@"uid":DU}];
 f.state[@"contextMetadata"]=@{@"automix.mode":@"auto",@"automix.mode_on_tracks":@"true",
  @"automix.queue":@"true",@"automix.autoplay":@"true",@"vitrine.autodj.initial-mode-owner":@"fixture-owner"};
 f.state[@"inheritedQueueContextOwnership"]=@{@"available":@YES,
  @"schema":@"vitrine.autodj.inherited-context-ownership.v1",@"owner":@"fixture-owner",@"ownerMarker":@"fixture-owner",
  @"sessionID":f.state[@"sessionID"],@"contextURI":f.state[@"contextURI"],
  @"currentOccurrence":@{@"playbackID":f.state[@"playbackID"],@"uri":B,@"uid":BU},
  @"controlRevision":f.state[@"controlRevision"]};
 NSDictionary*s=[f snapshot];NSMutableData*wire=NSMutableData.data;integer(wire,1,121);
 bytes(wire,2,automaticProvidedBy(B,BU,f.state[@"metadata"],@"queue"));
 bytes(wire,3,automaticProvidedBy(C,CU,f.state[@"nextMetadata"],@"queue"));
 bytes(wire,3,automaticProvidedBy(D,DU,@{@"D-only":@"keep"},@"queue"));
 NSDictionary*decoded=SGAutoDJOrderedQueueDecode(wire,B,BU,NULL);
 NSMutableDictionary*q=[decoded mutableCopy];q[@"setQueueSourceWire"]=wire;q[@"acceptedGeneration"]=@121;
 q[@"currentCanonicalMode"]=@"auto";
 q[@"receivedAt"]=@(f.now);q[@"boundIdentity"]=[f.runtime futureNativeBinding:s];
 f.state[@"orderedQueueWitness"]=q;s=[f snapshot];
 [f.runtime setValue:@YES forKey:@"autoActive"];
 [f.runtime setValue:@[s[@"sessionID"],s[@"contextURI"]] forKey:@"autoScope"];
 [f.runtime setValue:@YES forKey:@"futureExclusive"];
 [f.runtime setValue:q forKey:@"autoQueue"];
 [f.runtime setValue:q forKey:@"futureSourceQueue"];
 [f.runtime setValue:[f.runtime futureNativeBinding:s] forKey:@"autoQueueScope"];
 [f.runtime setValue:@(f.now) forKey:@"autoQueueAt"];
 SGAutoDJPairClaims*claims=[SGAutoDJPairClaims new];[claims reconcileEnabled:YES sessionID:s[@"sessionID"] contextURI:s[@"contextURI"] error:NULL];
 [f.runtime setValue:claims forKey:@"autoClaims"];
 NSDictionary*parent=[f.runtime futureSupervisor:s][@"inheritedParentContextProof"];
 NSDictionary*admission=@{@"allowed":@YES,@"providerPolicy":@"manual-next-to-current-promotion-v1",
  @"boundIdentity":[f.runtime futureNativeBinding:s],@"outgoingIdentity":@[B,BU],@"incomingIdentity":@[C,CU],
  @"acceptedGeneration":@120,@"queueRevision":@"120",@"queueReceivedAt":@(f.now-.1)};
 NSDictionary*natural=@{@"schema":@"vitrine.autodj.manual-queue-natural-promotion.v1",
  @"toPlaybackID":s[@"playbackID"],@"incomingIdentity":@[B,BU],@"nextIdentity":@[C,CU],
  @"evidenceSource":@"runtime-sequential-playback-observation",@"rendererVerified":@NO,@"nativeConsumptionVerified":@NO};
 NSMutableDictionary*naturalProof=[natural mutableCopy];if(invalidProof)naturalProof[@"nextIdentity"]=@[@"wrong-uri",@"wrong-uid"];
 NSDictionary*sidecar=@{@"snapshot":s,@"queueWitness":q,@"admission":admission,
  @"naturalPromotionProof":[naturalProof copy],@"inheritedParentContextProof":parent,
  @"parentContextOwner":parent[@"owner"],@"parentContextMetadata":parent[@"parentContextMetadata"]};
 [f.runtime setValue:sidecar forKey:@"futureManualCurrentProof"];
 NSArray*records=[f.runtime futureLeaseRecords:q snapshot:s];
 [[f.runtime valueForKey:@"modes"]reconcileEnabled:YES sessionID:s[@"sessionID"] contextURI:s[@"contextURI"] records:records error:NULL];
 [[f.runtime valueForKey:@"recipes"]reconcileEnabled:YES sessionID:s[@"sessionID"] contextURI:s[@"contextURI"] records:records error:NULL];
 NSDictionary*proof=[f.runtime futureSupervisor:s][@"inheritedParentContextProof"];
 NSDictionary*cMap=q[@"nextTracks"][0][@"metadata"];NSMutableDictionary*replacement=[cMap mutableCopy];replacement[RecipeKey]=@"C-recipe-only";
 NSDictionary*action=@{@"kind":@"queueRecipe",@"purpose":@"publishFutureRecipe",@"role":@"next",@"rawIndex":@0,
  @"uri":C,@"uid":CU,@"adjacentURI":D,@"adjacentUID":DU,
  @"queueRevision":q[@"queueRevision"],@"expectedMetadata":cMap,@"replacementMetadata":replacement,
  @"inheritedParentContextProof":proof,@"outgoingIdentity":@[C,CU],@"incomingIdentity":@[D,DU],
  @"deadline":@(f.now+8),@"generation":@1,@"stage":@"write-b"};
 [f.runtime futureDispatch:action snapshot:s];
 if(invalidProof){check(f.transport.calls.count==0,
       "malformed promoted proof cannot authorize a manual CURRENT queue recipe write");}
 else{
  check(f.transport.calls.count==1&&[f.transport.calls[0].method isEqual:@"SetQueue"],
        "fresh promoted queue CURRENT B plus C/D evidence dispatches recipe-only SetQueue for C");
  for(Call*call in f.transport.calls)check(![call.method isEqual:@"UpdateContextTrack"],
        "promoted manual NEXT never uses UpdateContextTrack");
 }
 }
}
static void testManualQueueRecipeCleanupRequiresExactEcho(void){
 Fixture*f=inheritedQueueRecipeDispatchFixture();NSDictionary*s=[f snapshot];
 SGAutoDJRecipeLease*lease=[SGAutoDJRecipeLease new];NSString*error=nil;
 NSDictionary*base=@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"uri":s[@"nextURI"],@"uid":s[@"nextUID"],@"metadata":@{@"B-only":@"preserve"}};
 check([lease reconcileEnabled:YES sessionID:s[@"sessionID"] contextURI:s[@"contextURI"] records:@[base] error:&error],
       "manual cleanup fixture admits one complete NEXT baseline");
 NSNumber*token=[lease registerOutgoingRecipe:base desiredRecipe:@"owned-manual-B" error:&error];
 check(token!=nil,"manual cleanup fixture reserves exact recipe ownership before write");
 if(!token)return;
 [lease completeOperationID:token outcome:SGAutoDJRecipeLeaseAcknowledged];
 NSMutableDictionary*ownedMap=[base[@"metadata"]mutableCopy];ownedMap[RecipeKey]=@"owned-manual-B";
 NSDictionary*owned=[@{@"sessionID":base[@"sessionID"],@"contextURI":base[@"contextURI"],@"uri":base[@"uri"],@"uid":base[@"uid"],@"metadata":[ownedMap copy]} copy];
 check([lease reconcileEnabled:YES sessionID:s[@"sessionID"] contextURI:s[@"contextURI"] records:@[owned] error:&error],
       "manual cleanup fixture settles the owned recipe from a fresh exact map");
 check([lease reconcileEnabled:NO sessionID:s[@"sessionID"] contextURI:s[@"contextURI"] records:@[owned] error:&error],
       "OFF marks the known manual NEXT recipe for conditional restoration");
 NSDictionary*cleanup=[lease nextCleanupOperationWithError:&error];check(cleanup!=nil,"OFF yields one exact recipe restoration operation");
 if(!cleanup)return;
 [f.runtime setValue:lease forKey:@"recipes"];
 [f.runtime setValue:@YES forKey:@"autoActive"];
 [f.runtime setValue:@YES forKey:@"autoDraining"];
 [f.runtime setValue:@YES forKey:@"futureExclusive"];
 [f.runtime setValue:@YES forKey:@"futureCleaning"];
 [f.runtime setValue:cleanup forKey:@"futureCleanup"];
 [f.runtime setValue:@YES forKey:@"futureCleanupAck"];
 [f.runtime setValue:@{@"queueMutation":@YES,@"targetRole":@"next",@"targetRawIndex":@0,
  @"queueRevision":@"119",@"uri":s[@"nextURI"],@"uid":s[@"nextUID"]} forKey:@"futureWrite"];
 NSDictionary*withoutEcho=@{@"queueRevision":@"120",@"nextTracks":@[]};
 [f.runtime automaticCompleteAction:@{@"kind":@"queue"} result:withoutEcho snapshot:s now:f.now error:nil];
 NSDictionary*after=[lease status];
 check([after[@"owned"]unsignedIntegerValue]==1&&[after[@"operations"]unsignedIntegerValue]<=1,
       "missing native ordered/opaque SetQueue echo leaves manual recipe restoration debt owned in both builds");
 NSDictionary*runtimeStatus=[f.runtime status];NSDictionary*lookahead=runtimeStatus[@"lookahead"];
 check([lookahead[@"draining"]boolValue]&&[after[@"owned"]unsignedIntegerValue]==1,
       "unproved OFF restoration cannot be reported settled");
}
static NSDictionary *recommendationDrainWitness(Fixture *f, NSDictionary *manual) {
 NSMutableData *wire=NSMutableData.data;
 integer(wire,1,119);
 bytes(wire,2,automaticProvidedBy(f.state[@"uri"],f.state[@"uid"],@{},@"autoplay"));
 bytes(wire,3,automaticProvidedBy(f.state[@"nextURI"],f.state[@"nextUID"],@{},@"autoplay"));
 if(manual)bytes(wire,3,automaticProvidedBy(manual[@"uri"],manual[@"uid"],manual[@"metadata"],@"queue"));
 NSMutableDictionary *result=[SGAutoDJOrderedQueueDecode(wire,f.state[@"uri"],f.state[@"uid"],NULL) mutableCopy];
 result[@"boundIdentity"]=[f.runtime futureNativeBinding:f.state];
 result[@"acceptedGeneration"]=@119;
 result[@"receivedAt"]=@(f.now);
 return result;
}
static NSData *recommendationDrainAnalysis(BOOL tempo, BOOL earlyFilter) {
 NSMutableData *overlap=NSMutableData.data,*transition=NSMutableData.data,*candidate=NSMutableData.data;
 NSMutableData *preset=NSMutableData.data,*set=NSMutableData.data,*result=NSMutableData.data;
 integer(overlap,3,180000);integer(overlap,4,0);integer(overlap,5,earlyFilter?3410:8000);
 real32(overlap,6,1);real32(overlap,7,tempo?120.f/114.f:1.f);
 integer(overlap,8,earlyFilter?0:4);integer(overlap,9,!earlyFilter);
 text(overlap,10,FB);text(overlap,11,FC);real32(overlap,16,120);real32(overlap,17,tempo?114:120);
 integer(preset,1,tempo?2:1);integer(preset,2,earlyFilter?1:3);
 bytes(candidate,1,preset);real32(candidate,2,.8f);
 bytes(transition,1,overlap);bytes(transition,3,candidate);bytes(set,1,transition);bytes(result,1,set);
 return result;
}
#if SG_DRIVER
static void testAutoplayPreAdmissionSourceMismatchRetryPolicy(void) {
 Fixture *f=automaticFixture();
 f.state[@"contextURI"]=@"spotify:track:0000000000000000000009";
 f.state[@"uri"]=FB;f.state[@"nextURI"]=FC;
 f.state[@"uid"]=@"retry-current";f.state[@"nextUID"]=@"retry-next";f.now=100;
 f.state[@"orderedQueueWitness"]=recommendationDrainWitness(f,nil);
 NSDictionary *snapshot=[f snapshot];
 NSDictionary *occurrence=@{@"sessionID":snapshot[@"sessionID"],@"contextURI":snapshot[@"contextURI"],
     @"playbackID":snapshot[@"playbackID"],@"controlRevision":snapshot[@"controlRevision"],
     @"outgoingURI":FB,@"outgoingUID":@"retry-current",@"incomingURI":FC,@"incomingUID":@"retry-next"};
 NSString *recipeSHA=@"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
 NSDictionary *plan=@{@"pairOccurrence":occurrence,@"startAms":@180000,@"recipe":@"exact-native-recipe",
     @"recipeSHA256":recipeSHA};
 NSDictionary *failure=@{@"sourceRecordDiagnostic":@{@"lookupFound":@NO,
     @"requestedURIMatches":@NO,@"requestedUIDMatches":@NO}};
 NSDictionary *receipt=@{@"state":@"not-admitted",@"reason":@"source-record-mismatch",
     @"occurrence":occurrence,@"recipe":plan[@"recipe"],@"recipeSHA256":recipeSHA,
     @"submittedAt":@99,@"submissionQueueEvidence":@{@"exact":@NO,@"queueRevision":@"119",
        @"acceptedGeneration":@118},@"preAdmissionNoWork":@YES,@"heldCoreWorkAdmitted":@NO,
     @"operationInvoked":@NO,@"mutationAttempted":@NO,@"acceptanceUnknown":@NO,
     @"retryAllowed":@NO,@"failureEvidence":failure};
 check(SGAutoDJDiagnosticSourceMismatchRetryReady(receipt,snapshot,plan,f.now,NO),
     "a later fresh exact ordered autoplay witness permits one retry after proven pre-admission source miss");
 check(!SGAutoDJDiagnosticSourceMismatchRetryReady(receipt,snapshot,plan,f.now,YES),
     "the same occurrence cannot spend a second fresh-evidence retry");
 NSMutableDictionary *accepted=[receipt mutableCopy];accepted[@"state"]=@"applied";
 check(!SGAutoDJDiagnosticSourceMismatchRetryReady(accepted,snapshot,plan,f.now,NO),
     "an accepted occurrence is never retried");
 NSMutableDictionary *unknown=[receipt mutableCopy];unknown[@"acceptanceUnknown"]=@YES;
 check(!SGAutoDJDiagnosticSourceMismatchRetryReady(unknown,snapshot,plan,f.now,NO),
     "an unknown outcome is never retried");
 NSMutableDictionary *mutated=[receipt mutableCopy];mutated[@"mutationAttempted"]=@YES;
 check(!SGAutoDJDiagnosticSourceMismatchRetryReady(mutated,snapshot,plan,f.now,NO),
     "any attempted mutation disqualifies retry");
 NSMutableDictionary *admitted=[receipt mutableCopy];admitted[@"heldCoreWorkAdmitted"]=@YES;
 check(!SGAutoDJDiagnosticSourceMismatchRetryReady(admitted,snapshot,plan,f.now,NO),
     "any held-core admission disqualifies retry");
 NSMutableDictionary *wrong=[snapshot mutableCopy];wrong[@"nextUID"]=@"other-next";
 check(!SGAutoDJDiagnosticSourceMismatchRetryReady(receipt,wrong,plan,f.now,NO),
     "a changed next occurrence cannot reuse the old native plan");
 NSMutableDictionary *latePlan=[plan mutableCopy];latePlan[@"startAms"]=@10000;
 check(!SGAutoDJDiagnosticSourceMismatchRetryReady(receipt,snapshot,latePlan,f.now,NO),
     "a plan inside the twelve-second safety lead window is not retried");
 NSMutableDictionary *sameGeneration=[receipt mutableCopy];
 sameGeneration[@"submissionQueueEvidence"]=@{@"exact":@NO,@"queueRevision":@"119",@"acceptedGeneration":@119};
 check(!SGAutoDJDiagnosticSourceMismatchRetryReady(sameGeneration,snapshot,plan,f.now,NO),
     "replayed queue evidence with no newer accepted generation is not a retry trigger");
 NSMutableDictionary *differentRevision=[receipt mutableCopy];
 differentRevision[@"submissionQueueEvidence"]=@{@"exact":@NO,@"queueRevision":@"old-revision",@"acceptedGeneration":@118};
 check(!SGAutoDJDiagnosticSourceMismatchRetryReady(differentRevision,snapshot,plan,f.now,NO),
     "a different queue revision cannot stand in for the submitted pair witness");
}
#endif
static void testRecommendationWhileManualRecipeRemainsOwned(void) {
 NSArray *modes=@[@"automatic",@"unconfirmed",@"mode-confirmed",@"mode-unconfirmed",@"deferred-restore"];
#if SG_DRIVER
 modes=[modes arrayByAddingObjectsFromArray:@[@"tempo",@"filter-early-sweep"]];
#endif
 for(NSString *mode in modes){
  BOOL tempo=[mode isEqual:@"tempo"],earlyFilter=[mode isEqual:@"filter-early-sweep"];
  BOOL confirmed=![mode hasSuffix:@"unconfirmed"];
  BOOL modeLease=[mode hasPrefix:@"mode-"];
  Fixture *f=automaticFixture();
  if(tempo||earlyFilter)f.state[@"diagnosticStyleAudition"]=mode;
  f.state[@"contextURI"]=@"spotify:track:0000000000000000000009";
  f.state[@"uri"]=FB;f.state[@"nextURI"]=FC;
  f.state[@"uid"]=@"recommendation-current";f.state[@"nextUID"]=@"recommendation-next";
  f.state[@"nativeSourceBounds"]=[f snapshot][@"nativeSourceBounds"];
  __block NSDictionary *submitted=nil;
  [f.runtime setAutoplayRecipeSubmitter:^(NSDictionary *candidate,SGAutoDJCurrentRefreshCompletion completion){
   submitted=[candidate copy];
   completion(@{@"reason":@"test-only-no-write",@"invoked":@NO});
  }];
  SGAutoDJRecipeLease *recipes=[f.runtime valueForKey:@"recipes"];
  SGAutoDJModeLease *modesLedger=[f.runtime valueForKey:@"modes"];
  id lease=modeLease?(id)modesLedger:recipes;
  NSDictionary *manual=@{@"sessionID":f.state[@"sessionID"],@"contextURI":f.state[@"contextURI"],
    @"uri":@"spotify:track:0000000000000000000008",@"uid":@"q11",@"metadata":@{}};
  [lease reconcileEnabled:YES sessionID:f.state[@"sessionID"] contextURI:f.state[@"contextURI"] records:@[manual] error:NULL];
  NSNumber *write=modeLease?[modesLedger nextOperationForIncomingTrack:manual error:NULL][@"operationID"]:[recipes registerOutgoingRecipe:manual desiredRecipe:@"settled-queue-recipe" error:NULL];
  check(write!=nil,"drain fixture issues exact old recipe");
  if(!write)continue;
  if(modeLease)[modesLedger completeOperationID:write outcome:confirmed?SGAutoDJModeLeaseAcknowledged:SGAutoDJModeLeaseUnknownOutcome];
  else [recipes completeOperationID:write outcome:confirmed?SGAutoDJRecipeLeaseAcknowledged:SGAutoDJRecipeLeaseUnknownOutcome];
  NSMutableDictionary *echo=[manual mutableCopy];echo[@"metadata"]=modeLease?@{ModeKey:@"auto"}:@{RecipeKey:@"settled-queue-recipe"};
  [lease reconcileEnabled:YES sessionID:f.state[@"sessionID"] contextURI:f.state[@"contextURI"] records:@[echo] error:NULL];
  SGAutoDJPairClaims *claims=[SGAutoDJPairClaims new];
  [claims reconcileEnabled:YES sessionID:f.state[@"sessionID"] contextURI:f.state[@"contextURI"] error:NULL];
  [f.runtime setValue:claims forKey:@"autoClaims"];
  [f.runtime setValue:@YES forKey:@"autoActive"];
  [f.runtime setValue:@[f.state[@"sessionID"],f.state[@"contextURI"]] forKey:@"autoScope"];
  [f.runtime automaticStopForControl:@"prior manual sequence ended"];
  if([mode isEqual:@"deferred-restore"]){
   [recipes requestRestorationForTracks:@[manual] error:NULL];
   NSDictionary *op=[recipes restorationOperationForTrack:echo error:NULL];
   check(op!=nil,"removed track had a real restore awaiting confirmation");
   [recipes completeOperationID:op[@"operationID"] outcome:SGAutoDJRecipeLeaseUnknownOutcome];
   NSArray *key=@[manual[@"sessionID"],manual[@"contextURI"],manual[@"uri"],manual[@"uid"],@"recipe"];
   [f.runtime setValue:[@{key:echo} mutableCopy] forKey:@"autoCleanupAttempts"];
  }
  [f.runtime automaticRecordQueue:recommendationDrainWitness(f,nil) snapshot:f.state now:f.now];
  [f.runtime tick];
  NSDictionary *look=[f.runtime status][@"lookahead"];
  check([look[@"draining"]boolValue]&&[(modeLease?[modesLedger status]:[recipes status])[@"owned"]integerValue]==1,
    "forward recommendation work keeps the exact recipe obligation available for cleanup");
  check([look[@"recommendationsWhileDraining"]boolValue]==confirmed,
    "only a previously confirmed publication may yield the drain transport");
  if(!confirmed)continue;
  check(![f.runtime reservesNativeTransport]&&f.transport.calls.count==0,
    "the idle drain lends its slot to ordinary recommendation evidence readers");
  f.state[@"orderedQueueWitness"]=recommendationDrainWitness(f,nil);
  [f.runtime tick];
  check([[f.runtime status][@"lookahead"][@"recommendationsWhileDraining"]boolValue]&&
     f.transport.fetchCalls.count==1,
     "initializing a recommendation pair preserves the loan and issues its exact mixability read");
  f.state[@"nextUID"]=@"";
  [f.runtime tick];
  check(f.transport.calls.count==0&&[[f.runtime status][@"pending"]boolValue],
    "a transient empty queue cannot start cleanup while the loaned transport is busy");
  f.state[@"nextUID"]=@"recommendation-next";
  fetchReplyAt(f,0,mixabilityForPair(1,1,FB,FC));
  [f.state removeObjectForKey:@"orderedQueueWitness"];
  NSData *analysis=recommendationDrainAnalysis(tempo,earlyFilter);
  replyAt(f,0,analysis);
  check(!submitted&&[[f.runtime status][@"phase"]isEqual:@"awaiting-recommendation-proof"]&&
        [f.runtime valueForKey:@"publicationWaitingForQueue"]!=nil&&
        SGAutoDJPrerequisiteReadsAllowed(f.runtime)&&!f.transport.calls[0].lifetime.cancelled,
        "completed recommendation analysis yields to the fresh ordered queue without resubmission");
  f.state[@"orderedQueueWitness"]=recommendationDrainWitness(f,nil);
  check(SGAutoDJCanConsumeRecommendationWitness(f.runtime,f.state[@"orderedQueueWitness"],YES,YES,NO)&&
        !SGAutoDJCanConsumeRecommendationWitness(f.runtime,f.state[@"orderedQueueWitness"],YES,YES,YES),
        "the retained recommendation plan can advance only after the refreshed witness reader drains");
  [f.runtime tick];
  check([submitted[@"occurrence"][@"outgoingUID"]isEqual:@"recommendation-current"]&&
        [submitted[@"occurrence"][@"incomingUID"]isEqual:@"recommendation-next"]&&
        [submitted[@"startAms"]isEqual:(tempo||earlyFilter)?@180000:@156000],
        "the guarded recommendation submitter receives the planned cue while the old recipe remains owned");
  NSDictionary *receipt=[f.runtime status][@"autoplayNativeHandoff"];
  NSString *technique=receipt[@"technique"];
  check(technique.length&&[technique isEqual:@"slow-down-speed-up"]==tempo,
        "the four-bar tempo recipe is submitted only for an explicitly armed current audition");
  check([receipt[@"recipeSHA256"] length]==64&&[receipt[@"effectVariant"] length]>0&&
        [receipt[@"styleAudition"] isEqual:(tempo||earlyFilter)?mode:NSNull.null],
        "the recommendation receipt identifies the submitted recipe and explicit audition before render verification");
#if SG_DRIVER
  if(earlyFilter){
   NSDictionary *audition=SGAutoDJStreamingStyleAuditionPlan(analysis,FB,FC,200,200,0,5,0,mode,NULL);
   check([receipt[@"effectVariant"] isEqual:@"native-filter-out-early-sweep"]&&
         [receipt[@"recipeSHA256"] isEqual:audition[@"recipeSHA256"]]&&
         [submitted[@"recipe"] isEqual:audition[@"recipe"]]&&
         [submitted[@"styleAudition"] isEqual:mode],
         "the recommendation handoff submits the exact early cutoff override encoded by the planner");
  }
#endif
  if([mode isEqual:@"deferred-restore"]){
   NSString *oldB=FB,*oldC=FC;
   FB=oldC;FC=@"spotify:track:0000000000000000000003";
   f.state[@"uri"]=FB;f.state[@"uid"]=@"recommendation-next";
   f.state[@"nextURI"]=FC;f.state[@"nextUID"]=@"third-occurrence";
   f.state[@"playbackID"]=@"second-playback";
   [f.state removeObjectForKey:@"nativeSourceBounds"];
   f.state[@"nativeSourceBounds"]=[f snapshot][@"nativeSourceBounds"];
   f.state[@"orderedQueueWitness"]=recommendationDrainWitness(f,nil);
   submitted=nil;[f.runtime tick];
   check(f.transport.fetchCalls.count==2,"second consecutive recommendation starts after deferred restore");
   if(f.transport.fetchCalls.count==2){
    fetchReplyAt(f,1,mixabilityForPair(1,1,FB,FC));
    if(f.transport.calls.count==2)replyAt(f,1,recommendationDrainAnalysis(NO,NO));
    [f.runtime tick];
   }
   check([submitted[@"occurrence"][@"incomingUID"]isEqual:@"third-occurrence"],
      "second consecutive pair reaches the native submitter with its own identity");
   FB=oldB;FC=oldC;
  }
  // Recheck the entire NEXT on the ordered reader, including rows after NEXT[0].
  f.state[@"orderedQueueWitness"]=recommendationDrainWitness(f,echo);
  [f.runtime tick];
  check(![[f.runtime status][@"lookahead"][@"recommendationsWhileDraining"]boolValue],
    "reappearance in the forward queue ends the temporary loan");
  check([(modeLease?[modesLedger status]:[recipes status])[@"owned"]integerValue]==1&&[f.runtime reservesNativeTransport],
    "reappearance returns priority to exact cleanup without relinquishing the recipe");
 }
}
#if SG_DRIVER
static void testNativeReverbAuditionPublicationRoute(void) {
 Fixture *f=automaticFixture();
 f.state[@"contextURI"]=@"spotify:track:0000000000000000000009";
 f.state[@"uri"]=FB;f.state[@"nextURI"]=FC;
 f.state[@"uid"]=@"reverb-current";f.state[@"nextUID"]=@"reverb-next";
 f.state[@"orderedQueueWitness"]=recommendationDrainWitness(f,nil);
 NSDictionary *plan=@{@"styleAudition":@"native-reverb-over-base",@"auditionOnly":@YES};
 check(SGAutoDJDiagnosticNativeReverbAuditionRouteAllowed(plan,f.state,YES,f.now),
       "exact ordered autoplay track-context pair can reach the dedicated reverb audition submitter");
 NSMutableDictionary *discovery=[plan mutableCopy];discovery[@"diagnosticDiscoveryOnly"]=@YES;
 check(!SGAutoDJDiagnosticNativeReverbAuditionRouteAllowed(discovery,f.state,YES,f.now),
       "read-only candidate discovery cannot publish even on an otherwise eligible autoplay pair");
 check(!SGAutoDJDiagnosticNativeReverbAuditionRouteAllowed(plan,f.state,NO,f.now),
       "reverb audition is refused when the dedicated submitter is unavailable");
 NSMutableDictionary *manual=[f.state mutableCopy];
 NSMutableDictionary *w=[manual[@"orderedQueueWitness"] mutableCopy];
 NSMutableArray *rows=[w[@"nextTracks"] mutableCopy];
 NSMutableDictionary *row=[rows[0] mutableCopy];row[@"provider"]=@"queue";rows[0]=row;
 w[@"nextTracks"]=[rows copy];manual[@"orderedQueueWitness"]=[w copy];
 check(!SGAutoDJDiagnosticNativeReverbAuditionRouteAllowed(plan,manual,YES,f.now),
       "manual explicit queue cannot fall through to ordinary recipe publication for this audition");
 NSMutableDictionary *playlist=[f.state mutableCopy];
 playlist[@"contextURI"]=@"spotify:playlist:0000000000000000000001";
 check(!SGAutoDJDiagnosticNativeReverbAuditionRouteAllowed(plan,playlist,YES,f.now),
       "playlist context cannot fall through to ordinary recipe publication for this audition");
}
#endif
#if SG_DRIVER
static void testInheritedQueueNoopReplay(void){
 Fixture*f=inheritedModeReleaseFixture(@{@"replay":@YES});NSDictionary*s=[f snapshot];
 NSString *evidenceDir=[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/spotifyglass-driver"];
 [NSFileManager.defaultManager createDirectoryAtPath:evidenceDir withIntermediateDirectories:YES attributes:nil error:NULL];
 [@"stale-before" writeToFile:[evidenceDir stringByAppendingPathComponent:@"native-queue-replay-before.pb"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
 [@"stale-after" writeToFile:[evidenceDir stringByAppendingPathComponent:@"native-queue-replay-after.pb"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
 [f.runtime automaticTick:s now:f.now];
 check(f.transport.calls.count==1&&[f.transport.calls[0].method isEqual:@"SetQueue"],
       "second explicit diagnostic preference admits one no-op SetQueue replay after exact A-only admission");
 if(f.transport.calls.count!=1)return;
 NSData*before=s[@"orderedQueueWitness"][@"setQueueSourceWire"];
 NSData*expected=SGAutoDJOrderedQueueReplayRequest(before,s[@"uri"],s[@"uid"],s[@"orderedQueueWitness"][@"queueRevision"],NULL);
 check(expected&&[expected isEqual:f.transport.calls[0].payload],"runtime sends the byte-preserving supported queue projection replay");
 replyAt(f,0,contextResult(0,nil));
 waitFor(^BOOL{return f.transport.calls.count==2;});
 check(f.transport.calls.count==2&&[f.transport.calls[1].method isEqual:@"GetQueue"],"SetQueue ACK is followed by one direct fresh GetQueue readback");
 NSData *afterWire=nil;
 if(f.transport.calls.count==2){
  NSMutableData*q=[NSMutableData new];integer(q,1,120);
  bytes(q,2,automaticProvidedBy(s[@"uri"],s[@"uid"],s[@"metadata"],@"context"));
  bytes(q,3,automaticProvidedBy(s[@"nextURI"],s[@"nextUID"],s[@"nextMetadata"],@"queue"));
  afterWire=[q copy];
  replyAt(f,1,q);
 }
 NSDictionary*result=[f.runtime status][@"firstTransition"][@"result"][@"inheritedQueueReplay"];
 check([result[@"state"]isEqual:@"no-op-replay-echoed"]&&[result[@"exactUnchangedQueue"]isEqual:@YES]&&
       [result[@"currentUnchanged"]isEqual:@YES]&&[result[@"opaqueRowsAndOrderVerified"]isEqual:@YES]&&
       [result[@"rendererVerified"]isEqual:@NO]&&[result[@"incomingModeLeaseReady"]isEqual:@NO],
       "fresh changed revision echo proves exact unchanged queue and CURRENT without renderer or mode readiness claims");
 NSString *beforePath=result[@"beforeWireFile"],*afterPath=result[@"afterWireFile"];
 NSData *capturedBefore=beforePath?[NSData dataWithContentsOfFile:beforePath]:nil;
 NSData *capturedAfter=afterPath?[NSData dataWithContentsOfFile:afterPath]:nil;
 check([result[@"beforeWireCaptureState"]isEqual:@"captured"]&&[result[@"afterWireCaptureState"]isEqual:@"captured"]&&
       [capturedBefore isEqual:s[@"orderedQueueWitness"][@"setQueueSourceWire"]]&&capturedAfter.length>0&&
       [capturedAfter isEqual:afterWire]&&
       [result[@"beforeWireLength"]unsignedIntegerValue]==capturedBefore.length&&
       [result[@"afterWireLength"]unsignedIntegerValue]==capturedAfter.length&&
       [result[@"beforeWireSHA256"]length]==64&&[result[@"afterWireSHA256"]length]==64,
       "driver replay keeps bounded before/after raw queue captures in cache and exposes only path, length, and hashes");
 [NSFileManager.defaultManager removeItemAtPath:beforePath error:NULL];
 [NSFileManager.defaultManager removeItemAtPath:afterPath error:NULL];
 NSDictionary*incoming=@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"uri":s[@"nextURI"],@"uid":s[@"nextUID"]};
 SGAutoDJModeLease*admittedModes=[f.runtime valueForKey:@"modes"];NSDictionary*admittedModeStatus=[admittedModes status];
 check([f.runtime valueForKey:@"diagnosticInheritedQueueModeAdmitted"]&&
       [admittedModes priorModeForOwnedTrack:incoming]==nil&&
       [admittedModeStatus[@"owned"]isEqual:@0]&&[admittedModeStatus[@"operations"]isEqual:@0],
       "no-op replay creates no incoming mode lease and keeps the inherited experiment distinct");
 [f.runtime automaticTick:[f snapshot] now:f.now];
 NSUInteger setQueueCount=0;for(Call*c in f.transport.calls)if([c.method isEqual:@"SetQueue"])++setQueueCount;
 check(setQueueCount==1,"an echoed replay is one-shot for the exact pair");

 // Readback classification remains independent from the strict exact-byte echo.
 // CURRENT-only native recalculation and metadata-entry order-only changes are
 // semantic evidence, never exact queue equality or renderer verification.
 __block NSDictionary *retentionCandidate=nil;
 NSDictionary*(^runSemanticReadback)(BOOL,BOOL,BOOL)=^NSDictionary*(BOOL currentChange,BOOL reorder,BOOL newEntry){
  Fixture*x=inheritedModeReleaseFixture(@{@"replay":@(!newEntry)});
  [x.runtime setManualQueueOutgoingSubmitter:^(NSDictionary *candidate, SGAutoDJCurrentRefreshCompletion completion){
    retentionCandidate=[candidate copy];
    completion(@{@"reason":@"test-held-core-return",@"trackInfoMatches":@YES,@"attacherMatches":@YES});
  }];
  NSMutableDictionary*cm=[x.state[@"metadata"]mutableCopy];
  cm[@"audio.fade_out_start_time"]=@"100950";cm[@"audio.fade_out_duration"]=@"3050";
  cm[@"audio.fade_out_curves"]=@"old-out";cm[@"audio.fade_out_eq_low_gain_curves"]=@"old-eq";cm[@"audio.fade_out_filter_cutoff_curves"]=@"old-filter";
  NSMutableDictionary*nm=[x.state[@"nextMetadata"]mutableCopy];
  nm[@"audio.fade_in_duration"]=@"3200";nm[@"audio.fade_overlap"]=@"3050";nm[@"audio.fade_in_curves"]=@"old-in";
  nm[@"audio.fade_in_start_time"]=@"150";
  nm[@"audio.fade_in_eq_low_gain_curves"]=@"old-in-eq";nm[@"audio.fade_in_filter_cutoff_curves"]=@"old-in-filter";nm[@"audio.speed_automation"]=@"speed-old";
  x.state[@"metadata"]=[cm copy];x.state[@"nextMetadata"]=[nm copy];
  NSArray*ck=[[cm allKeys]sortedArrayUsingSelector:@selector(compare:)],*nk=[[nm allKeys]sortedArrayUsingSelector:@selector(compare:)];
  NSData*before=inheritedReplayQueueWire(x,cm,ck,nm,nk);
  NSMutableDictionary*w=[inheritedModeQueueWitness(x,cm,nm)mutableCopy];w[@"setQueueSourceWire"]=before;w[@"queueRevision"]=@"18446744073709551615";x.state[@"orderedQueueWitness"]=[w copy];
  [x.runtime automaticTick:[x snapshot] now:x.now];
  replyAt(x,0,contextResult(0,nil));waitFor(^BOOL{return x.transport.calls.count==2;});
  NSMutableDictionary*afterC=[cm mutableCopy],*afterN=[nm mutableCopy];NSArray*afterCK=ck,*afterNK=nk;
  if(currentChange)afterC[@"audio.fade_out_duration"]=@"6110";
  if(newEntry){
    NSDictionary *plan=@{@"startAms":@99430,@"durationMs":@6110,@"startBms":@1280};
    [x.runtime setValue:plan forKey:@"plan"];
    afterC[@"audio.fade_out_start_time"]=@"99430";
    afterN[@"audio.fade_in_start_time"]=@"1280";afterN[@"audio.fade_overlap"]=@"6110";
  }
  if(reorder){afterCK=[[ck reverseObjectEnumerator]allObjects];afterNK=[[nk reverseObjectEnumerator]allObjects];}
  NSData*after=inheritedReplayQueueWire(x,afterC,afterCK,afterN,afterNK);
  if(x.transport.calls.count==2)replyAt(x,1,after);
  if(newEntry)waitFor(^BOOL{return [[x.runtime status][@"firstTransition"][@"result"][@"inheritedQueueReplay"][@"outgoingTrackInfo"][@"trackInfoMatches"] isEqual:@YES];});
  return [x.runtime status][@"firstTransition"][@"result"][@"inheritedQueueReplay"]?:@{};
 };
 NSDictionary*currentOnly=runSemanticReadback(YES,NO,NO);
 check([currentOnly[@"state"]isEqual:@"no-op-replay-derived-fields-preserved"]&&
       [currentOnly[@"semanticQueuePreserved"]isEqual:@YES]&&[currentOnly[@"currentUnchanged"]isEqual:@NO]&&
       [currentOnly[@"exactUnchangedQueue"]isEqual:@NO]&&[currentOnly[@"derivedChangedFieldCount"]isEqual:@1]&&
       [currentOnly[@"rendererVerified"]isEqual:@NO]&&[currentOnly[@"incomingModeLeaseReady"]isEqual:@NO],
       "CURRENT-only allowed recalculation is classified semantically without exact-echo, renderer, or mode-ready claims");
 NSDictionary*orderOnly=runSemanticReadback(NO,YES,NO);
 check([orderOnly[@"state"]isEqual:@"no-op-replay-semantically-preserved"]&&
       [orderOnly[@"semanticQueuePreserved"]isEqual:@YES]&&[orderOnly[@"currentOccurrenceUnchanged"]isEqual:@YES]&&
       [orderOnly[@"exactUnchangedQueue"]isEqual:@NO]&&[orderOnly[@"currentUnchanged"]isEqual:@NO]&&
       [orderOnly[@"derivedChangedFieldCount"]isEqual:@0]&&[orderOnly[@"rendererVerified"]isEqual:@NO],
       "timely map-entry reorder-only readback is semantically preserved but remains distinct from exact-byte echo");

 NSDictionary*entryChange=runSemanticReadback(YES,NO,YES);
 check([entryChange[@"state"]isEqual:@"no-op-replay-derived-fields-preserved"]&&
       [entryChange[@"plannedTimingEchoVerified"]isEqual:@YES]&&
       [entryChange[@"derivedChangedNextKeys"]containsObject:@"audio.fade_in_start_time"]&&
       [entryChange[@"rendererVerified"]isEqual:@NO],
       "normal replay records exact changed entry timing without claiming renderer application");
 check([retentionCandidate[@"timingBefore"][@"startAms"] isEqual:@100950]&&
       [retentionCandidate[@"timingAfter"][@"startAms"] isEqual:@99430]&&
       [retentionCandidate[@"baselineMetadata"][@"audio.fade_out_duration"] isEqual:@"3050"]&&
       [retentionCandidate[@"currentMetadata"][@"audio.fade_out_duration"] isEqual:@"6110"]&&
       [entryChange[@"outgoingTrackInfo"][@"attacherMatches"] isEqual:@YES],
       "normal replay submits one exact outgoing retention candidate and records its independent Core result");

 Fixture*dedup=inheritedModeReleaseFixture(@{@"replay":@YES});NSDictionary*ds=[dedup snapshot];
 [dedup.runtime automaticTick:ds now:dedup.now];replyAt(dedup,0,contextResult(0,nil));waitFor(^BOOL{return dedup.transport.calls.count==2;});
 if(dedup.transport.calls.count==2)replyAt(dedup,1,ds[@"orderedQueueWitness"][@"setQueueSourceWire"]);
 NSString*dedupState=[dedup.runtime status][@"firstTransition"][@"result"][@"inheritedQueueReplay"][@"state"];
 NSUInteger dedupWrites=0;for(Call*c in dedup.transport.calls)if([c.method isEqual:@"SetQueue"])++dedupWrites;
 check([dedupState isEqual:@"no-op-deduplicated"]&&dedupWrites==1,
       "unchanged queue revision is recorded as deduplicated and never retried");

 Fixture*off=inheritedModeReleaseFixture(@{@"replay":@NO});[off.runtime automaticTick:[off snapshot] now:off.now];
 check(off.transport.calls.count==1&&[off.transport.calls[0].method isEqual:@"SetQueue"],
       "normal inherited mode submits exactly one queue recalculation with diagnostic preferences OFF");
 NSDictionary*offSnapshot=[off snapshot];
 NSDictionary*offQueue=offSnapshot[@"orderedQueueWitness"];
 NSData*expectedReplay=SGAutoDJOrderedQueueReplayRequest(offQueue[@"setQueueSourceWire"],
       offSnapshot[@"uri"],offSnapshot[@"uid"],offQueue[@"queueRevision"],NULL);
 check(expectedReplay&&[off.transport.calls[0].payload isEqual:expectedReplay],
       "automatic recalculation reuses the unchanged NEXT/PREV projection");
 Fixture*stale=inheritedModeReleaseFixture(@{@"replay":@YES});NSMutableDictionary*w=[stale.state[@"orderedQueueWitness"]mutableCopy];
 w[@"receivedAt"]=@(stale.now-2);stale.state[@"orderedQueueWitness"]=[w copy];[stale.runtime automaticTick:[stale snapshot] now:stale.now];
 check(stale.transport.calls.count==0,"stale queue witness cannot admit a SetQueue replay");

 Fixture*badEcho=inheritedModeReleaseFixture(@{@"replay":@YES});NSDictionary*bs=[badEcho snapshot];
 [badEcho.runtime automaticTick:bs now:badEcho.now];replyAt(badEcho,0,contextResult(0,nil));waitFor(^BOOL{return badEcho.transport.calls.count==2;});
 if(badEcho.transport.calls.count==2){NSMutableData*q=[NSMutableData new];integer(q,1,119);
  bytes(q,2,automaticProvidedBy(bs[@"uri"],bs[@"uid"],bs[@"metadata"],@"context"));
  NSMutableDictionary *derivedMap=[bs[@"nextMetadata"]mutableCopy];derivedMap[@"audio.fade_overlap"]=@"6110";
  bytes(q,3,automaticProvidedBy(bs[@"nextURI"],bs[@"nextUID"],derivedMap,@"queue"));replyAt(badEcho,1,q);}
 NSString*badEchoState=[badEcho.runtime status][@"firstTransition"][@"result"][@"inheritedQueueReplay"][@"state"];
 NSDictionary *derivedEvidence=[badEcho.runtime status][@"firstTransition"][@"result"][@"inheritedQueueReplay"];
 NSData *derivedBefore=[NSData dataWithContentsOfFile:derivedEvidence[@"beforeWireFile"]];
 NSData *derivedAfter=[NSData dataWithContentsOfFile:derivedEvidence[@"afterWireFile"]];
 NSUInteger badEchoWrites=0;for(Call*c in badEcho.transport.calls)if([c.method isEqual:@"SetQueue"])++badEchoWrites;
 BOOL badEchoPass=[badEchoState isEqual:@"no-op-replay-unknown"]&&[derivedEvidence[@"reason"]isEqual:@"Track field layout changed"]&&
       badEchoWrites==1&&[derivedBefore isEqual:bs[@"orderedQueueWitness"][@"setQueueSourceWire"]]&&
       derivedAfter.length>0&&[derivedEvidence[@"beforeWireSHA256"]length]==64&&[derivedEvidence[@"afterWireSHA256"]length]==64;
 check(badEchoPass,
       "synthetic native-derived metadata drift remains unknown while bounded before/after raw wires are preserved for an exact future diff");
 [NSFileManager.defaultManager removeItemAtPath:derivedEvidence[@"beforeWireFile"] error:NULL];
 [NSFileManager.defaultManager removeItemAtPath:derivedEvidence[@"afterWireFile"] error:NULL];

 Fixture*lateAck=inheritedModeReleaseFixture(@{@"replay":@YES});[lateAck.runtime automaticTick:[lateAck snapshot] now:lateAck.now];
 lateAck.now+=8.1;[lateAck.runtime tick];
 NSString*lateAckState=[lateAck.runtime status][@"firstTransition"][@"result"][@"inheritedQueueReplay"][@"state"];
 NSUInteger lateAckWrites=0;for(Call*c in lateAck.transport.calls)if([c.method isEqual:@"SetQueue"])++lateAckWrites;
 if(lateAckWrites!=1||![lateAckState isEqual:@"no-op-replay-unknown"])NSLog(@"INHERITED LATE ACK state=%@ calls=%@ first=%@",lateAckState,lateAck.transport.calls,[lateAck.runtime status][@"firstTransition"]);
 check(lateAckWrites==1&&[lateAckState isEqual:@"no-op-replay-unknown"],
       "missing SetQueue ACK times out as unknown and does not retry");

 Fixture*lateRead=inheritedModeReleaseFixture(@{@"replay":@YES});NSDictionary*ls=[lateRead snapshot];
 [lateRead.runtime automaticTick:ls now:lateRead.now];replyAt(lateRead,0,contextResult(0,nil));waitFor(^BOOL{return lateRead.transport.calls.count==2;});
 lateRead.now+=8.1;
 if(lateRead.transport.calls.count==2)replyAt(lateRead,1,ls[@"orderedQueueWitness"][@"setQueueSourceWire"]);
 NSString*lateReadState=[lateRead.runtime status][@"firstTransition"][@"result"][@"inheritedQueueReplay"][@"state"];
 NSUInteger lateReadWrites=0;for(Call*c in lateRead.transport.calls)if([c.method isEqual:@"SetQueue"])++lateReadWrites;
 check([lateReadState isEqual:@"no-op-replay-unknown"]&&lateReadWrites==1,
       "late GetQueue read cannot be misclassified as a deduplicated or successful echo");

 Fixture*prefChanged=inheritedModeReleaseFixture(@{@"replay":@YES});[prefChanged.runtime automaticTick:[prefChanged snapshot] now:prefChanged.now];
 prefChanged.state[@"diagnosticInheritedQueueReplay"]=@NO;replyAt(prefChanged,0,contextResult(0,nil));
 NSString*changedPrefState=[prefChanged.runtime status][@"firstTransition"][@"result"][@"inheritedQueueReplay"][@"state"];
 check(prefChanged.transport.calls.count==1&&[changedPrefState isEqual:@"post-ack-binding-changed"],
       "preference OFF during SetQueue prevents readback from being attributed to the admitted experiment");
}
#endif
static void testFirstPairRearmsByOccurrenceAndControl(void){
 Fixture*f=automaticFixture();f.state[@"position"]=@20;
 [f.runtime setCurrentRecipeRefreshSubmitter:^(NSDictionary*candidate,SGAutoDJCurrentRefreshCompletion completion){(void)candidate;(void)completion;}];
 NSDictionary*s=[f snapshot];
 [f.runtime automaticPreflight:s now:f.now];NSArray*first=firstPairBinding(s);double initial=[[f.runtime valueForKey:@"firstPairDeadline"]doubleValue];
 check([[f.runtime valueForKey:@"firstRefreshBinding"]isEqual:first]&&initial>f.now,
       "first-pair timer binds a verified current occurrence beyond the old 15-second gate");
 f.state[@"nextURI"]=@"spotify:track:0000000000000000000003";f.state[@"nextUID"]=@"D-uid";
 f.state[@"futureIdentities"]=@[@{@"uri":f.state[@"nextURI"],@"uid":f.state[@"nextUID"]},@{@"uri":@"spotify:track:0000000000000000000004",@"uid":@"E-uid"}];
 f.now+=1;s=[f snapshot];[f.runtime automaticPreflight:s now:f.now];
 check([[f.runtime valueForKey:@"firstRefreshBinding"]isEqual:firstPairBinding(s)]&&
       [[f.runtime valueForKey:@"firstPairDeadline"]doubleValue]>f.now,
       "actual incoming UID change rearms the first-current pair within the same session");
 f.state[@"controlRevision"]=@2;f.state[@"position"]=@40;f.now+=1;s=[f snapshot];
 [f.runtime automaticPreflight:s now:f.now];
 check([[f.runtime valueForKey:@"firstRefreshBinding"]isEqual:firstPairBinding(s)]&&
       [[f.runtime valueForKey:@"firstPairDeadline"]doubleValue]>f.now,
       "settled pause/seek control epoch can rearm the same occurrence after playback resumes");
 Fixture*lateBounds=automaticFixture();lateBounds.state[@"fixtureSourceBounds"]=@NO;NSDictionary*missing=[lateBounds snapshot];
 [lateBounds.runtime automaticPreflight:missing now:lateBounds.now];double provisional=[[lateBounds.runtime valueForKey:@"firstPairDeadline"]doubleValue];
 lateBounds.state[@"fixtureSourceBounds"]=@YES;lateBounds.now+=1;NSDictionary*arrived=[lateBounds snapshot];
 [lateBounds.runtime automaticPreflight:arrived now:lateBounds.now];
 check(provisional>lateBounds.now&&[[lateBounds.runtime valueForKey:@"firstPairDeadline"]doubleValue]>lateBounds.now,
       "source bounds arriving after pair admission rebind the deadline once without repeated extension");
 [lateBounds.runtime setValue:@YES forKey:@"queueChangePending"];[lateBounds.runtime invalidate];
 check(![[lateBounds.runtime valueForKey:@"queueChangePending"]boolValue],
       "hard control invalidation clears a suspended queue-change lifetime");
}
static void testNearFirstPairCueDoesNotConsumeBoundedDeadline(void){
 Fixture*f=automaticFixture();f.state[@"position"]=@20;NSDictionary*s=[f snapshot];
 NSMutableDictionary*identity=[NSMutableDictionary dictionary];for(NSString*k in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"nextURI",@"nextUID",@"controlRevision"])identity[k]=s[k];
 NSString*token=NSUUID.UUID.UUIDString;f.state[@"nativeSourceBounds"]=@{@"identity":identity,@"proof":@"TRACK_V4=10.duration7.sint32-ms",
  @"token":token,@"issuedAt":@(f.now-.1),@"expiresAt":@(f.now+20),@"outgoingSeconds":@200,@"incomingSeconds":@200};
 s=[f snapshot];[f.runtime setValue:@{@"startAms":@25000,@"sourceDurationToken":token} forKey:@"plan"];
 [f.runtime setValue:firstPairBinding(s) forKey:@"pair"];
 [f.runtime automaticPreflight:s now:f.now];double deadline=[[f.runtime valueForKey:@"firstPairDeadline"]doubleValue];
 check(fabs(deadline-(f.now+18.0))<.001&&![[f.runtime valueForKey:@"firstPairDeadlineSourceBound"]boolValue],
       "five-second first cue does not consume or replace the bounded first-pair deadline");
 f.now=deadline+0.1;[f.runtime automaticPreflight:s now:f.now];
 NSDictionary*result=[f.runtime status][@"firstTransition"][@"result"],*diag=result[@"cueDiagnostic"];
 check([result[@"reason"]isEqual:@"first-A-B-cue-too-near-for-stage"]&&
       fabs([diag[@"cueSeconds"]doubleValue]-25.)<.001&&fabs([diag[@"positionSeconds"]doubleValue]-20.)<.001&&
       fabs([diag[@"leadSeconds"]doubleValue]-5.)<.001&&fabs([diag[@"deadlineSeconds"]doubleValue]-deadline)<.001,
       "bounded fallback identifies the cue, position, lead and unchanged first-pair deadline");
}
static void testFutureDeadlineNeverReopensAfterCue(void){
 Fixture*f=automaticFixture();f.state[@"position"]=@45;NSDictionary*s=[f snapshot];
 [f.runtime setValue:@{@"startAms":@50000} forKey:@"plan"];
 [f.runtime setValue:firstPairBinding(s) forKey:@"pair"];
 NSDictionary*before=[f.runtime futureSupervisor:s];
 check(fabs([before[@"sourceDeadlineSeconds"]doubleValue]-50.)<.001,
       "known incoming cue tightens future source deadline before the A/B overlap");
 f.state[@"position"]=@50;s=[f snapshot];NSDictionary*atCue=[f.runtime futureSupervisor:s];
 check(fabs([atCue[@"sourceDeadlineSeconds"]doubleValue]-50.)<.001,
       "passed current cue remains the future deadline instead of widening back to source end");
 SGAutoDJFuturePair*p=[SGAutoDJFuturePair new];
 check(![p beginWithSupervisor:atCue exclusiveAdmission:YES now:f.now error:NULL],
       "future job cannot begin at or after the known incoming native cue");
}
static NSDictionary *refreshReceiptForIdentity(NSDictionary *identity) {
 NSMutableDictionary *receipt=[NSMutableDictionary dictionary];
 for(NSString *key in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"controlRevision"])
  receipt[key]=[identity[key]copy];
 receipt[@"token"]=NSUUID.UUID.UUIDString;return [receipt copy];
}
static NSMutableDictionary *refreshAppliedAnswer(NSDictionary *candidate) {
 NSMutableDictionary *answer=[NSMutableDictionary dictionary];
 for(NSString *key in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"controlRevision"])
  answer[key]=candidate[key];
 answer[@"invoked"]=@YES;answer[@"originalNativeRefreshCompleted"]=@YES;
 answer[@"receiptApplied"]=@YES;answer[@"receiptIdentityVerified"]=@YES;
 answer[@"nativeReceipt"]=refreshReceiptForIdentity(candidate);
 answer[@"acceptanceUnknown"]=@NO;answer[@"retryAllowed"]=@NO;
 return answer;
}
static NSMutableDictionary *refreshCleanupAnswer(NSDictionary *candidate,NSString *outcome) {
 NSMutableDictionary *answer=[NSMutableDictionary dictionary];
 for(NSString *key in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"controlRevision",@"nativeReceipt"])
  answer[key]=candidate[key];
 answer[@"receiptIdentityVerified"]=@YES;answer[@"cleanupOutcome"]=outcome;
 BOOL control=[candidate[@"enabled"]isEqual:@YES]&&[candidate[@"controlChangeCleanup"]isEqual:@YES];
 BOOL sourceEnd=[candidate[@"enabled"]isEqual:@YES]&&[candidate[@"sourceEndProofOnly"]isEqual:@YES];
 BOOL off=[candidate[@"enabled"]isEqual:@NO]&&!candidate[@"controlChangeCleanup"]&&!candidate[@"sourceEndProofOnly"];
 answer[@"restorationAdmissionBound"]=@YES;answer[@"offAdmissionBound"]=@(off);
 answer[@"controlChangeAdmissionBound"]=@(control);
 answer[@"sourceEndProofAdmissionBound"]=@(sourceEnd);
 answer[@"receiptApplied"]=@NO;answer[@"originalNativeRefreshCompleted"]=@NO;
 answer[@"invoked"]=@NO;answer[@"readOnly"]=@YES;answer[@"acceptanceUnknown"]=@NO;answer[@"retryAllowed"]=@NO;
 if([outcome isEqual:@"restored"]){
  answer[@"invoked"]=@YES;answer[@"originalNativeRefreshCompleted"]=@YES;
  answer[@"protectedRecipeRestoredVerified"]=@YES;
 }else if([outcome isEqual:@"endedAndNoLongerOwned"]){
  answer[@"newCacheProtectedRecipeAbsentVerified"]=@YES;
  answer[@"oldSourceRestored"]=@NO;answer[@"alreadyAdmittedOverlapRetracted"]=@NO;
  answer[@"cleanupEvidence"]=@{@"admissionOpen":@YES,@"restorationAdmissionBound":@YES,
   @"offAdmissionBound":@(off),@"controlChangeAdmissionBound":@(control),@"sourceEndProofAdmissionBound":@(sourceEnd),@"sourceIdentityChanged":@YES,@"currentSourceBound":@YES,
   @"nativeMapCopied":@YES,@"nativeMapTransactionAbsent":@YES,@"sourceIdentityRechecked":@YES,@"protectedCachesRechecked":@YES,
   @"currentMapMatches":@YES,@"controllerURIMatches":@YES,@"protectedCachesReadable":@YES,
   @"ownedRecipeAbsent":@YES,@"controlMatches":@YES};
 }else if([outcome isEqual:@"deferred"]){
  answer[@"retryAllowed"]=@YES;answer[@"sourceEnded"]=@YES;
  answer[@"newCacheProtectedRecipeAbsentVerified"]=@NO;
  answer[@"reason"]=@"owned-source-ended-or-replaced-deferred";
 }else if([outcome isEqual:@"unknown"]){
  answer[@"invoked"]=@YES;answer[@"acceptanceUnknown"]=@YES;
 }
 return answer;
}
static void finishRefresh(NSMutableArray *completions,NSUInteger index,NSDictionary *answer) {
 check(index<completions.count,"refresh callback exists before delivery");if(index>=completions.count)return;
 SGAutoDJCurrentRefreshCompletion completion=completions[index];__block BOOL delivered=NO;
 completion(answer);dispatch_async(dispatch_get_main_queue(),^{delivered=YES;});
 check(waitFor(^BOOL{return delivered;}),"refresh callback completes on Main before assertions");
}
static Fixture *refreshLifecycleFixtureWithIncomingMode(NSMutableArray **requests,NSMutableArray **completions, NSString *contextURI, BOOL autoIncoming) {
 // Begin at the acknowledged A-recipe boundary. The metadata lease ledger has
 // separate end-to-end tests below; these tests drive the actual C0 submitter
 // callbacks and never seed the receipt, cleanup debt or cleanup outcome.
 Fixture *f=automaticFixture();NSMutableArray *calls=[NSMutableArray array],*replies=[NSMutableArray array];
 if(contextURI)f.state[@"contextURI"]=contextURI;
 f.state[@"metadata"]=@{@"A-only":@"preserve",ModeKey:@"auto",RecipeKey:@"owned-lifecycle-A"};
 f.state[@"nextMetadata"]=@{@"B-only":@"preserve"};
 const BOOL playlist=[contextURI hasPrefix:@"spotify:playlist:"];
 if(playlist){
  NSMutableDictionary *current=[f.state[@"metadata"] mutableCopy];
  current[@"duration"]=@"216000";
  current[@"audio.fade_out_start_time"]=@"206769";
  current[@"audio.fade_out_duration"]=@"3692";
  current[@"automix.transition_uri"]=@"spotify:core-auto-transition";
  f.state[@"metadata"]=[current copy];
  f.state[@"nextMetadata"]=@{@"B-only":@"preserve",@"audio.fade_overlap":@"3692",
      @"automix.transition_uri":@"spotify:core-auto-transition"};
 }
 NSMutableDictionary *identity=[NSMutableDictionary dictionary];
 for(NSString *key in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"nextURI",@"nextUID",@"controlRevision"])
  identity[key]=f.state[key];
 NSString *sourceToken=NSUUID.UUID.UUIDString;
 f.state[@"nativeSourceBounds"]=@{@"identity":identity,@"proof":@"TRACK_V4=10.duration7.sint32-ms",@"token":sourceToken,
  @"issuedAt":@(f.now-.1),@"expiresAt":@(f.now+20),@"outgoingSeconds":@200,@"incomingSeconds":@200};
 if(autoIncoming){
  NSMutableDictionary *map=[f.state[@"nextMetadata"]mutableCopy];map[ModeKey]=@"auto";
  f.state[@"nextMetadata"]=map;
 }
 f.state[@"orderedQueueWitness"]=decodedOrderedWitness(f,f.state[@"metadata"],f.state[@"nextMetadata"],nil);
 NSDictionary *s=[f snapshot],*plan=@{@"recipe":@"owned-lifecycle-A",@"sourceDurationToken":sourceToken,
  @"startAms":@(playlist?204923:100000),@"startBms":@0,@"durationMs":@5000,@"isBeatmatched":@NO};
 NSArray *binding=firstPairBinding(s);SGAutoDJPairClaims *claims=[SGAutoDJPairClaims new];
 check([claims reconcileEnabled:YES sessionID:s[@"sessionID"] contextURI:s[@"contextURI"] error:NULL],"lifecycle fixture binds the automatic claim scope");
 [f.runtime setValue:claims forKey:@"autoClaims"];[f.runtime setValue:@YES forKey:@"autoActive"];
 [f.runtime setValue:@[s[@"sessionID"],s[@"contextURI"]] forKey:@"autoScope"];
 [f.runtime setValue:@[s[@"sessionID"],s[@"contextURI"]] forKey:@"firstRefreshScope"];
 [f.runtime setValue:binding forKey:@"firstRefreshBinding"];[f.runtime setValue:binding forKey:@"pair"];
 [f.runtime setValue:binding[0] forKey:@"ownedOccurrence"];
 [f.runtime setValue:@"owned-lifecycle-A" forKey:@"ownedRecipe"];[f.runtime setValue:plan forKey:@"plan"];
 [f.runtime setValue:@{RecipeKey:NSNull.null,ModeKey:@"auto"} forKey:@"priorValues"];
 [f.runtime setValue:@YES forKey:@"acknowledged"];[f.runtime setValue:@YES forKey:@"observed"];
 [f.runtime setValue:@YES forKey:@"ownedObserved"];[f.runtime setValue:@"preparing-first-A-B" forKey:@"firstRefreshState"];
 if(autoIncoming)[f.runtime setValue:@YES forKey:@"firstPairStaging"];
 [f.runtime setValue:@(f.now+6) forKey:@"firstPairDeadline"];
 [f.runtime setValue:@(f.now+3600) forKey:@"autoRetryAt"];
 [f.runtime setValue:@{@"pairID":@"lifecycle-pair",@"out":@[s[@"uri"],s[@"uid"]],@"in":@[s[@"nextURI"],s[@"nextUID"]],
  @"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"plan":plan} forKey:@"autoCurrent"];
 [f.runtime setCurrentRecipeRefreshSubmitter:^(NSDictionary *candidate,SGAutoDJCurrentRefreshCompletion completion){
  [calls addObject:[candidate copy]];[replies addObject:[completion copy]];
 }];
 [f.runtime automaticTick:s now:f.now];
 check(calls.count==1&&[[f.runtime status][@"firstTransition"][@"pending"]boolValue],"lifecycle fixture submits the real first-current callback once");
 NSDictionary *first=[f.runtime status][@"firstTransition"];
 check([first[@"refreshDeadline"]doubleValue]>f.now+4.0&&
       [first[@"refreshDeadline"]doubleValue]<=[first[@"deadline"]doubleValue],
       "refresh proof deadline uses remaining first-pair budget without exceeding it");
 if(requests)*requests=calls;if(completions)*completions=replies;return f;
}
static Fixture *refreshLifecycleFixtureInContext(NSMutableArray **requests,NSMutableArray **completions, NSString *contextURI) {
 return refreshLifecycleFixtureWithIncomingMode(requests,completions,contextURI,NO);
}
static Fixture *refreshLifecycleFixture(NSMutableArray **requests,NSMutableArray **completions) {
 return refreshLifecycleFixtureInContext(requests,completions,nil);
}
static void refreshMasterOff(Fixture *f) {
 f.state[@"enabled"]=@NO;f.state[@"controlRevision"]=@([f.state[@"controlRevision"]unsignedLongLongValue]+1);
 f.state[@"metadata"]=@{@"A-only":@"preserve",ModeKey:@"auto"};
 f.state[@"orderedQueueWitness"]=nil;[f.runtime tick];
}
static void completeCleanupRetryQueue(Fixture *f,NSUInteger index) {
 check(index<f.transport.calls.count,"cleanup retry admits a new native queue observation");if(index>=f.transport.calls.count)return;
 check([f.transport.calls[index].method isEqual:@"GetQueue"],"cleanup retry evidence uses the existing read-only GetQueue transport");
 replyAt(f,index,automaticQueueDataWithCurrent(f,f.state[@"metadata"],f.state[@"nextMetadata"],nil));
 f.now+=.21;[f.runtime tick];
}
static void testNativeRefreshCleanupCallbacks(void) {
 // Deferred native reads may replace diagnostics, never the applied receipt.
 {NSMutableArray *calls=nil,*replies=nil;Fixture *f=refreshLifecycleFixture(&calls,&replies);
  if(calls.count!=1)return;NSDictionary *applied=refreshAppliedAnswer(calls[0]),*receipt=applied[@"nativeReceipt"];
  finishRefresh(replies,0,applied);refreshMasterOff(f);
  check(calls.count==2&&[calls[1][@"nativeReceipt"]isEqual:receipt]&&![calls[1][@"controlRevision"]isEqual:receipt[@"controlRevision"]],
   "OFF cleanup keeps original receipt epoch separate from the current control observation");
  if(calls.count<2)return;finishRefresh(replies,1,refreshCleanupAnswer(calls[1],@"deferred"));
  NSDictionary *first=[f.runtime status][@"firstTransition"];
  check([first[@"cleanupDebt"]boolValue]&&![first[@"cleanupPending"]boolValue]&&[first[@"nativeReceipt"]isEqual:receipt]&&
        [first[@"cleanupResult"][@"sourceEnded"]boolValue]&&[first[@"cleanupBlockedReason"]length]>0,
   "source-ended deferral keeps receipt debt and exposes the blocked reason without claiming restoration");
  f.now+=9;[f.runtime tick];check(calls.count==2,"deferred cleanup respects bounded retry backoff");
  NSUInteger queue=f.transport.calls.count;f.now+=1.1;[f.runtime tick];
  check(calls.count==2&&f.transport.calls.count==queue+1,"backoff expiry alone reads fresh evidence without repeating native cleanup");
  [f.runtime tick];check(f.transport.calls.count==queue+1,"a pending retry witness is not fetched twice");
  completeCleanupRetryQueue(f,queue);check(calls.count==3&&[calls[2][@"nativeReceipt"]isEqual:receipt],
   "fresh native queue evidence retries from immutable applied receipt despite originalNativeRefreshCompleted NO on last result");
  if(calls.count<3)return;NSMutableDictionary *readerRejected=refreshCleanupAnswer(calls[2],@"deferred");
  [readerRejected removeObjectForKey:@"nativeReceipt"];[readerRejected removeObjectForKey:@"receiptIdentityVerified"];
  readerRejected[@"reason"]=@"cached-context-read-deadline";
  finishRefresh(replies,2,readerRejected);queue=f.transport.calls.count;f.now+=10.1;[f.runtime tick];
  check(calls.count==3,"another clock-only retry keeps the original receipt deferred");completeCleanupRetryQueue(f,queue);
  check(calls.count==4&&[calls[3][@"nativeReceipt"]isEqual:receipt],
   "known non-invoked reader deadline retries from retained receipt without fabricating native receipt evidence");
  if(calls.count<4)return;finishRefresh(replies,3,refreshCleanupAnswer(calls[3],@"restored"));
  first=[f.runtime status][@"firstTransition"];
  check(![first[@"cleanupDebt"]boolValue]&&![first[@"cleanupPending"]boolValue]&&![first[@"nativeReceipt"]count]&&
        ![[f.runtime status][@"lookahead"][@"draining"]boolValue],"matching verified restoration releases native debt and lookahead drain");
 }
 // A new context cannot overwrite the receipt. With ON retained, the actual
 // current identity may only admit a read-only ended-source proof.
 {NSMutableArray *calls=nil,*replies=nil;Fixture *f=refreshLifecycleFixture(&calls,&replies);
  if(calls.count!=1)return;NSDictionary *applied=refreshAppliedAnswer(calls[0]),*receipt=applied[@"nativeReceipt"];
  finishRefresh(replies,0,applied);f.state[@"sessionID"]=@"new-session";f.state[@"contextURI"]=@"spotify:album:new-context";
  f.state[@"playbackID"]=@"new-playback";f.state[@"metadata"]=@{@"new-current":@"preserve"};
  f.state[@"orderedQueueWitness"]=nil;[f.runtime tick];
  NSDictionary *first=[f.runtime status][@"firstTransition"];
  check(calls.count==2&&[first[@"nativeReceipt"]isEqual:receipt]&&[first[@"cleanupDebt"]boolValue]&&
        [calls[1][@"sourceEndProofOnly"]isEqual:@YES]&&[calls[1][@"enabled"]isEqual:@YES]&&
        [calls[1][@"nativeReceipt"]isEqual:receipt]&&[calls[1][@"sessionID"]isEqual:@"new-session"]&&
        [f.state[@"enabled"]isEqual:@YES],
   "context reset retains the receipt and admits only proof-only cleanup with actual ON");
  if(calls.count<2)return;finishRefresh(replies,1,refreshCleanupAnswer(calls[1],@"endedAndNoLongerOwned"));
  first=[f.runtime status][@"firstTransition"];
  check(![first[@"cleanupDebt"]boolValue]&&[first[@"state"]isEqual:@"native-refresh-cleanup-ended-no-longer-owned"]&&
        [first[@"cleanupResult"][@"oldSourceRestored"]isEqual:@NO]&&![[f.runtime status][@"lookahead"][@"draining"]boolValue],
   "positive ended and cache-absence proof settles debt without claiming the old source was restored");
 }
 // Core completion can be valid for the submitted observation while Main has
 // moved, aged past admission or acquired a different complete map. Preserve
 // debt until a new exact read confirms it again.
 for(unsigned stale=0;stale<4;++stale){NSMutableArray *calls=nil,*replies=nil;Fixture *f=refreshLifecycleFixture(&calls,&replies);
  if(calls.count!=1)return;NSDictionary *applied=refreshAppliedAnswer(calls[0]),*receipt=applied[@"nativeReceipt"];
  finishRefresh(replies,0,applied);refreshMasterOff(f);if(calls.count<2)return;
  if(stale==0){f.state[@"playbackID"]=@"changed-before-cleanup-main";f.state[@"uid"]=@"new-source-uid";}
  else if(stale==1)f.now+=1;
  else if(stale==2)f.state[@"metadata"]=@{@"A-only":@"preserve",ModeKey:@"auto",@"native-added":@"fresh"};
  NSMutableDictionary *terminal=refreshCleanupAnswer(calls[1],@"restored");
  if(stale==3){terminal[@"heldCoreEvidenceStale"]=@YES;terminal[@"heldCoreEvidenceStaleReason"]=@"stale-control-or-deadline";}
  finishRefresh(replies,1,terminal);
  check([[f.runtime status][@"firstTransition"][@"cleanupDebt"]boolValue]&&calls.count==2,
   "stale identity, expired admission, changed complete map or stale held owner cannot release a terminal Core cleanup receipt");
  NSUInteger queue=f.transport.calls.count;f.now+=10.1;[f.runtime tick];
  if(stale==1||stale==3){check(calls.count==2,"age-only or stale-handoff retry waits for a fresh bound native read");completeCleanupRetryQueue(f,queue);}
  check(calls.count==3&&[calls[2][@"nativeReceipt"]isEqual:receipt]&&
    [calls[2][@"playbackID"]isEqual:f.state[@"playbackID"]]&&[calls[2][@"metadata"]isEqual:f.state[@"metadata"]],
    "stale terminal callback reacquires a fresh current observation for the same receipt");
  if(calls.count<3)return;NSMutableDictionary *revalidated=refreshCleanupAnswer(calls[2],stale==0?@"endedAndNoLongerOwned":@"restored");
  revalidated[@"invoked"]=@NO;if(stale)revalidated[@"restorationPreviouslyCompleted"]=@YES;
  finishRefresh(replies,2,revalidated);
  check(![[f.runtime status][@"firstTransition"][@"cleanupDebt"]boolValue],"fresh read-only terminal revalidation settles retained stale-callback debt without a second mutation");
 }
 // Receipt identity, top-level control echo, and each positive terminal proof
 // are independent requirements; a reason string or partial proof is not enough.
 for(unsigned invalid=0;invalid<7;++invalid){NSMutableArray *calls=nil,*replies=nil;Fixture *f=refreshLifecycleFixture(&calls,&replies);
  if(calls.count!=1)return;finishRefresh(replies,0,refreshAppliedAnswer(calls[0]));refreshMasterOff(f);if(calls.count<2)return;
  NSMutableDictionary *answer=refreshCleanupAnswer(calls[1],invalid<5?@"endedAndNoLongerOwned":@"restored");
  if(invalid==0){NSMutableDictionary *wrong=[answer[@"nativeReceipt"]mutableCopy];wrong[@"token"]=NSUUID.UUID.UUIDString;answer[@"nativeReceipt"]=wrong;}
  else if(invalid==1)answer[@"controlRevision"]=@999;
  else if(invalid==2){NSMutableDictionary *evidence=[answer[@"cleanupEvidence"]mutableCopy];evidence[@"protectedCachesReadable"]=@NO;answer[@"cleanupEvidence"]=evidence;}
  else if(invalid<5){NSMutableDictionary *bad=[answer[@"nativeReceipt"]mutableCopy];bad[invalid==3?@"token":@"uri"]=invalid==3?@"not-a-UUID":@"spotify:track:malformed";answer[@"nativeReceipt"]=bad;}
  else{answer[@"heldCoreEvidenceStale"]=@YES;answer[@"heldCoreEvidenceStaleReason"]=invalid==5?@"identity-or-generation-mismatch":@"held-owner-changed";}
  finishRefresh(replies,1,answer);f.now+=30;[f.runtime tick];
  check([[f.runtime status][@"firstTransition"][@"cleanupDebt"]boolValue]&&calls.count==2,
   "foreign receipt, malformed proof or reader binding mismatch cannot clear debt or blindly retry");
 }
 for(NSString *missing in @[@"offAdmissionBound",@"nativeMapCopied",@"nativeMapTransactionAbsent",@"sourceIdentityRechecked",@"protectedCachesRechecked"]){
  NSMutableArray *calls=nil,*replies=nil;Fixture *f=refreshLifecycleFixture(&calls,&replies);if(calls.count!=1)return;
  finishRefresh(replies,0,refreshAppliedAnswer(calls[0]));refreshMasterOff(f);if(calls.count<2)return;
  NSMutableDictionary *answer=refreshCleanupAnswer(calls[1],@"endedAndNoLongerOwned");
  NSMutableDictionary *evidence=[answer[@"cleanupEvidence"]mutableCopy];[evidence removeObjectForKey:missing];answer[@"cleanupEvidence"]=evidence;
  finishRefresh(replies,1,answer);f.now+=30;[f.runtime tick];
  check([[f.runtime status][@"firstTransition"][@"cleanupDebt"]boolValue]&&calls.count==2,
   "each complete held-Core map/cache/identity and OFF proof is independently required at Main handoff");
 }
 {NSMutableArray *calls=nil,*replies=nil;Fixture *f=refreshLifecycleFixture(&calls,&replies);
  if(calls.count!=1)return;NSDictionary *applied=refreshAppliedAnswer(calls[0]),*receipt=applied[@"nativeReceipt"];
  finishRefresh(replies,0,applied);refreshMasterOff(f);if(calls.count<2)return;
  finishRefresh(replies,1,refreshCleanupAnswer(calls[1],@"unknown"));f.now+=100;[f.runtime tick];[f.runtime invalidate];
  f.state[@"sessionID"]=@"unknown-new-session";f.state[@"enabled"]=@YES;[f.runtime tick];
  NSDictionary *first=[f.runtime status][@"firstTransition"];
  check(calls.count==2&&[first[@"cleanupDebt"]boolValue]&&[first[@"acceptanceUnknown"]boolValue]&&[first[@"nativeReceipt"]isEqual:receipt]&&
        [first[@"cleanupBlockedReason"]isEqual:@"native-cleanup-outcome-unknown"],
   "unknown admitted cleanup retains original receipt across invalidation and new run without a mutation retry");
 }
 // Even with a newly fetched identical map, an expired or reader-stale
 // publication receipt may establish ownership but cannot make B mode ready.
 for(unsigned stale=0;stale<2;++stale){NSMutableArray *calls=nil,*replies=nil;Fixture *f=refreshLifecycleFixture(&calls,&replies);
  if(calls.count!=1)return;NSMutableDictionary *applied=refreshAppliedAnswer(calls[0]);NSDictionary *receipt=applied[@"nativeReceipt"];
  [f.runtime setValue:@YES forKey:@"firstPairStaging"];
  if(stale==0){f.now+=.9;f.state[@"orderedQueueWitness"]=decodedOrderedWitness(f,f.state[@"metadata"],f.state[@"nextMetadata"],nil);}
  else{applied[@"heldCoreEvidenceStale"]=@YES;applied[@"heldCoreEvidenceStaleReason"]=@"stale-control-or-deadline";}
  finishRefresh(replies,0,applied);NSDictionary *first=[f.runtime status][@"firstTransition"];
  check([first[@"cleanupDebt"]boolValue]&&![first[@"acceptanceUnknown"]boolValue]&&[first[@"nativeReceipt"]isEqual:receipt]&&
        ![[f.runtime valueForKey:@"firstPairModeReleasePending"]boolValue]&&!f.transport.calls.count&&calls.count==1,
   "same-identity expired or stale publication retains applied ownership without releasing incoming B mode");
  refreshMasterOff(f);check(calls.count==2,"late same-identity applied receipt remains eligible for actual OFF cleanup");
  if(calls.count<2)return;finishRefresh(replies,1,refreshCleanupAnswer(calls[1],@"restored"));
  check(![[f.runtime status][@"firstTransition"][@"cleanupDebt"]boolValue],"late publication receipt settles only through verified native cleanup");
 }
 // Applied native ownership is retained even when control changes while the
 // original publication callback is waiting to enter Main.
 {NSMutableArray *calls=nil,*replies=nil;Fixture *f=refreshLifecycleFixture(&calls,&replies);
  if(calls.count!=1)return;NSDictionary *applied=refreshAppliedAnswer(calls[0]),*receipt=applied[@"nativeReceipt"];
  f.state[@"playbackID"]=@"late-publication-current";f.state[@"uid"]=@"late-publication-new-uid";refreshMasterOff(f);[f.runtime invalidate];
  finishRefresh(replies,0,applied);NSDictionary *first=[f.runtime status][@"firstTransition"];
  check([first[@"cleanupDebt"]boolValue]&&![first[@"acceptanceUnknown"]boolValue]&&[first[@"nativeReceipt"]isEqual:receipt]&&
        ![[f.runtime valueForKey:@"firstPairModeReleasePending"]boolValue]&&calls.count==2,
   "late applied publication retains submitted-origin ownership and admits cleanup without releasing stale B");
  if(calls.count<2)return;finishRefresh(replies,1,refreshCleanupAnswer(calls[1],@"endedAndNoLongerOwned"));
  check(![[f.runtime status][@"firstTransition"][@"cleanupDebt"]boolValue],"late applied receipt settles only from a bound terminal cleanup callback");
 }
}
static void testNativeRefreshCleanupRetryEvidence(void) {
 {NSMutableArray *calls=nil,*replies=nil;Fixture *f=refreshLifecycleFixture(&calls,&replies);if(calls.count!=1)return;
  finishRefresh(replies,0,refreshAppliedAnswer(calls[0]));
  f.state[@"enabled"]=@NO;f.state[@"controlRevision"]=@([f.state[@"controlRevision"]unsignedLongLongValue]+1);
  f.state[@"metadata"]=@{@"A-only":@"preserve",ModeKey:@"auto"};
  NSDictionary *witness=decodedOrderedWitness(f,f.state[@"metadata"],f.state[@"nextMetadata"],nil);
  f.state[@"orderedQueueWitness"]=witness;[f.runtime tick];if(calls.count<2)return;
  finishRefresh(replies,1,refreshCleanupAnswer(calls[1],@"deferred"));f.now+=10.1;
  NSString *reason=nil;check(![f.runtime currentRecipeRefreshRestorationCandidateWithError:&reason]&&
    [reason isEqual:@"native-cleanup-awaiting-fresh-evidence"],"an aged identical queue snapshot cannot license another native cleanup");
  for(unsigned invalid=0;invalid<8;++invalid){NSMutableDictionary *bad=[witness mutableCopy];
   bad[@"acceptedGeneration"]=@78;bad[@"receivedAt"]=@(f.now);
   switch(invalid){case 0:bad[@"acceptedGeneration"]=@77;break; // Retimestamping is not a new accepted read.
    case 1:bad[@"receivedAt"]=@(f.now-2);break;case 2:bad[@"receivedAt"]=@(f.now+1);break;
    case 3:bad[@"currentUID"]=@"same-URI-wrong-occurrence";break;
    case 4:{NSMutableArray *identity=[bad[@"boundIdentity"]mutableCopy];identity[5]=@999;bad[@"boundIdentity"]=identity;break;}
    case 5:bad[@"currentComplete"]=@NO;break;
    case 6:bad[@"currentMetadata"]=@{TransactionKey:@"unresolved-lease"};break;
    case 7:bad[@"acceptedGeneration"]=@YES;break;
   }
   f.state[@"orderedQueueWitness"]=bad;reason=nil;
   check(![f.runtime currentRecipeRefreshRestorationCandidateWithError:&reason]&&
     [reason isEqual:@"native-cleanup-awaiting-fresh-evidence"],"stale, replayed, incomplete or wrong-occurrence queue evidence retains native receipt debt");
  }
  NSMutableDictionary *fresh=[witness mutableCopy];fresh[@"acceptedGeneration"]=@78;fresh[@"receivedAt"]=@(f.now);
  f.state[@"orderedQueueWitness"]=fresh;[f.runtime tick];check(calls.count==3,"a newly accepted complete witness permits the retained receipt's bounded retry");
  if(calls.count<3)return;finishRefresh(replies,2,refreshCleanupAnswer(calls[2],@"restored"));
  check(![[f.runtime status][@"firstTransition"][@"cleanupDebt"]boolValue]&&![[f.runtime status][@"lookahead"][@"draining"]boolValue],
   "native terminal proof, not the fresh queue token itself, closes debt and draining");
 }
 {NSMutableArray *calls=nil,*replies=nil;Fixture *f=refreshLifecycleFixture(&calls,&replies);if(calls.count!=1)return;
  finishRefresh(replies,0,refreshAppliedAnswer(calls[0]));refreshMasterOff(f);if(calls.count<2)return;
  finishRefresh(replies,1,refreshCleanupAnswer(calls[1],@"deferred"));
  f.state[@"metadata"]=@{@"A-only":@"preserve",ModeKey:@"auto",@"native-added":@"changed"};f.now+=5;[f.runtime tick];
  check(calls.count==2,"even a changed complete state preserves the native cleanup retry backoff");
  f.now+=5.1;[f.runtime tick];check(calls.count==3,"changed complete metadata permits a new native proof attempt after backoff");
  if(calls.count<3)return;finishRefresh(replies,2,refreshCleanupAnswer(calls[2],@"restored"));
 }
 {NSMutableArray *calls=nil,*replies=nil;Fixture *f=refreshLifecycleFixture(&calls,&replies);if(calls.count!=1)return;
  finishRefresh(replies,0,refreshAppliedAnswer(calls[0]));
  // A context change cancels the active transport request but retains the
  // first refresh receipt for cleanup in the new scope.
  [f.runtime setValue:@YES forKey:@"pending"];
  [f.runtime setValue:@YES forKey:@"autoPending"];
  f.state[@"sessionID"]=@"cleanup-only-session";
  f.state[@"contextURI"]=@"spotify:album:cleanup-only-context";f.state[@"playbackID"]=@"cleanup-only-playback";
  f.state[@"enabled"]=@NO;f.state[@"controlRevision"]=@2;
  [f.runtime tick];
  check(![[f.runtime status][@"lookahead"][@"pending"] boolValue],
        "scope change releases the cancelled automatic request before receipt-only cleanup");
  if(calls.count<2)return;
  check(![[f.runtime status][@"lookahead"][@"active"]boolValue],"original native receipt survives an inactive automatic scheduler");
  finishRefresh(replies,1,refreshCleanupAnswer(calls[1],@"deferred"));NSUInteger queue=f.transport.calls.count;
  f.now+=10.1;[f.runtime tick];check(f.transport.calls.count==queue+1,"inactive cleanup drain admits one bounded retry read");
  if(f.transport.calls.count<=queue)return;Call *expired=f.transport.calls[queue];
  f.now+=8.1;[f.runtime tick];check(expired.counter.cancellations==1&&![[f.runtime status][@"pending"]boolValue]&&calls.count==2,
   "missing read-only queue callback times out without consuming the original native cleanup receipt");
  futureRespond(f,expired,automaticQueueDataWithCurrent(f,f.state[@"metadata"],f.state[@"nextMetadata"],nil));
  check(calls.count==2,"late retry evidence from a cancelled queue generation cannot resubmit native cleanup");
  f.now+=9;[f.runtime tick];check(f.transport.calls.count==queue+1,"failed retry observation preserves its own backoff");
  f.now+=1.1;[f.runtime tick];completeCleanupRetryQueue(f,queue+1);check(calls.count==3,
   "receipt-only draining retains newly fetched evidence even after the automatic scheduler ends");
  if(calls.count<3)return;finishRefresh(replies,2,refreshCleanupAnswer(calls[2],@"endedAndNoLongerOwned"));
  check(![[f.runtime status][@"firstTransition"][@"cleanupDebt"]boolValue]&&![[f.runtime status][@"lookahead"][@"draining"]boolValue],
   "inactive scheduler's original receipt and draining finish in the same process");
 }
}

// Exercise ordinary metadata cleanup through the same transport and transaction
// callbacks used by the automatic coordinator. No lease/runtime state is seeded:
// the original write is ACKed and observed before its restoration is requested.
static Fixture *metadataCleanupRetirementFixtureUsing(Fixture *f, BOOL recipe, Call **cleanup) {
 if(recipe){
  Call *publication=submit(f);
  if(!publication)return nil;
  NSDictionary *applied=cleanMap(acknowledge(f,publication)[@"metadata"]);
  f.state[@"metadata"]=applied;[f.runtime tick];
  check([f.runtime.status[@"recipeOwnership"][@"owned"]unsignedIntegerValue]==1,
   "cleanup retirement fixture owns the published recipe after its clean echo");
  NSMutableDictionary *departed=[applied mutableCopy];departed[@"keep"]=@"fresh-before-cleanup";
  departed[@"native-added"]=@"preserve";
  f.state[@"uri"]=InURI;f.state[@"uid"]=@"in-uid";f.state[@"metadata"]=@{ModeKey:@"auto"};
  f.state[@"playbackID"]=@"cleanup-retirement-B";f.state[@"nextURI"]=OutURI;
  f.state[@"nextUID"]=@"C-uid";f.state[@"nextMetadata"]=@{ModeKey:@"auto"};
  extraRecords(f,@[record(f,OutURI,@"out-uid",departed)]);
 }else{
  f.transport.manualFetch=YES;f.state[@"nextMetadata"]=@{@"incoming-native":@"preserve"};
  [f.runtime tick];
  check(f.transport.calls.count==1&&[f.transport.calls.lastObject.method isEqual:@"UpdateContextTrack"],
   "cleanup retirement fixture acquires the incoming mode through native transport");
  if(f.transport.calls.count!=1)return nil;
  Call *acquire=f.transport.calls.lastObject;
  futureRespond(f,acquire,contextResult(0,nil));
  f.state[@"nextMetadata"]=cleanMap(update(acquire.payload)[@"metadata"]);[f.runtime tick];
  check([f.runtime.status[@"modeOwnership"][@"owned"]unsignedIntegerValue]==1,
   "cleanup retirement fixture owns the incoming mode after its clean echo");
 }
 NSUInteger before=f.transport.calls.count;f.state[@"enabled"]=@NO;[f.runtime tick];
 check(f.transport.calls.count==before+1&&[f.transport.calls.lastObject.method isEqual:@"UpdateContextTrack"],
  recipe?"OFF dispatches exact departed-recipe cleanup":"OFF dispatches exact incoming-mode cleanup");
 if(f.transport.calls.count!=before+1)return nil;
 Call *restore=f.transport.calls.lastObject;NSDictionary *request=update(restore.payload),*map=request[@"metadata"];
 check([request[@"uid"]isEqual:recipe?@"out-uid":@"in-uid"]&&[map[TransactionKey]length]>0,
  "restoration carries its exact occurrence and independently registered native token");
 if(recipe)check([map[RecipeKey]isEqual:@"native-original"]&&[map[@"keep"]isEqual:@"fresh-before-cleanup"]&&
                  [map[@"native-added"]isEqual:@"preserve"],
  "departed-recipe restoration keeps its baseline and fresh unrelated fields");
 else check(!map[ModeKey]&&[map[@"incoming-native"]isEqual:@"preserve"],
  "incoming-mode restoration keeps its original absence and unrelated fields");
 if(cleanup)*cleanup=restore;return f;
}
static Fixture *metadataCleanupRetirementFixture(BOOL recipe, Call **cleanup) {
 Fixture *f=[Fixture new];[f enableTransactions];
 return metadataCleanupRetirementFixtureUsing(f,recipe,cleanup);
}
static void observeMetadataCleanupEcho(Fixture *f,Call *cleanup,BOOL recipe) {
 NSDictionary *request=update(cleanup.payload),*map=cleanMap(request[@"metadata"]);
 if(recipe)extraRecords(f,@[record(f,request[@"uri"],request[@"uid"],map)]);
 else f.state[@"nextMetadata"]=map;
 [f.runtime tick];
}
static void testSettledCleanupTransactionInvalidation(void) {
 for(unsigned kind=0;kind<2;++kind)for(unsigned order=0;order<3;++order){
  BOOL recipe=kind==1;Call *cleanup=nil;Fixture *f=metadataCleanupRetirementFixture(recipe,&cleanup);
  if(!f||!cleanup)continue;
  NSString *ledger=recipe?@"recipeOwnership":@"modeOwnership";
  NSString *token=update(cleanup.payload)[@"metadata"][TransactionKey];
  if(order==0){
   observeMetadataCleanupEcho(f,cleanup,recipe);
   check([f.runtime.status[ledger][@"owned"]unsignedIntegerValue]==1&&
         ![f.transactionCompletes containsObject:token],
    "clean restoration echo alone retains the lease and exact native transaction");
  }
  if(order<2){
   // Wait for the actual Main callback; do not tick Runtime between this ACK
   // and the control invalidation in the echo-before-ACK regression.
   futureRespond(f,cleanup,contextResult(0,nil));
   if(order==1){
    check([f.runtime.status[ledger][@"owned"]unsignedIntegerValue]==1&&
          ![f.transactionCompletes containsObject:token],
     "restoration ACK alone retains the lease and exact native transaction");
    check([f.runtime reservesNativeTransport]&&
          [f.runtime allowsPrerequisiteReadDuringAcknowledgedCleanupEcho]&&
          SGAutoDJPrerequisiteReadsAllowed(f.runtime),
     "ACKed cleanup keeps mutation reserved while allowing a read-only canonical echo probe");
    f.state[@"controlRevision"]=@1;
    SGAutoDJQueueWitness *echoProbe=[[SGAutoDJQueueWitness alloc]initWithSnapshot:^{return [f snapshot];} clock:^double{return f.now;}];
    [echoProbe setTransport:f.transport];[echoProbe tick];
    check([[echoProbe status][@"pending"]boolValue],
     "canonical GetQueue probe is admitted during cleanup echo wait");
    check([f.runtime reservesNativeTransport],
     "read-only canonical probe does not release native mutation reservation");
    observeMetadataCleanupEcho(f,cleanup,recipe);
   }
   NSDictionary *settled=f.runtime.status[ledger];
   check([settled[@"owned"]unsignedIntegerValue]==0&&[settled[@"operations"]unsignedIntegerValue]==0&&
         [settled[@"restored"]unsignedIntegerValue]==1,
    "both restoration proofs settle the exact lease before control invalidation");
   NSUInteger calls=f.transport.calls.count;
   [f.runtime invalidate];
   NSUInteger completions=0;for(NSString *completed in f.transactionCompletes)if([completed isEqual:token])++completions;
   check(completions==1,recipe?
    "settled recipe cleanup completes its exact native token across immediate invalidation":
    "settled mode cleanup completes its exact native token across immediate invalidation");
   [f.runtime tick];
   check(f.transport.calls.count==calls&&[f.runtime.status[ledger][@"owned"]unsignedIntegerValue]==0,
    "settled cleanup requires no replacement write after invalidation");
  }else{
   // Neither proof was accepted before cancellation. A late reply is obsolete,
   // and a later clean map cannot acknowledge the canceled transaction token.
   [f.runtime invalidate];
   futureRespond(f,cleanup,contextResult(0,nil));
   observeMetadataCleanupEcho(f,cleanup,recipe);
   check([f.transactionCancels containsObject:token]&&![f.transactionCompletes containsObject:token]&&
         [f.runtime.status[ledger][@"owned"]unsignedIntegerValue]==1,
    recipe?"unknown recipe cleanup retains its old native alias after late ACK and clean echo":
           "unknown mode cleanup retains its old native alias after late ACK and clean echo");
  }
 }
}
static void testCurrentRecipeCleanupDepartureAfterProof(void) {
 Fixture *f=[Fixture new];[f enableTransactions];Call *publication=submit(f);
 if(!publication)return;
 f.state[@"metadata"]=cleanMap(acknowledge(f,publication)[@"metadata"]);[f.runtime tick];
 NSUInteger before=f.transport.calls.count;f.state[@"enabled"]=@NO;[f.runtime tick];
 check(f.transport.calls.count==before+1&&[f.transport.calls.lastObject.method isEqual:@"UpdateContextTrack"],
  "current-recipe proof fixture dispatches its original occurrence restoration");
 if(f.transport.calls.count!=before+1)return;
 Call *cleanup=f.transport.calls.lastObject;NSDictionary *request=update(cleanup.payload);
 NSString *token=request[@"metadata"][TransactionKey];NSDictionary *clean=cleanMap(request[@"metadata"]);
 f.state[@"metadata"]=clean;[f.runtime tick];
 check([f.runtime.status[@"recipeOwnership"][@"owned"]unsignedIntegerValue]==1&&
       ![f.transactionCompletes containsObject:token],"current-recipe clean echo waits for its own ACK");
 // The source changes before the ACK callback reads the player, with no
 // intervening Runtime tick. Its stored exact A echo remains valid proof.
 f.state[@"uri"]=InURI;f.state[@"uid"]=@"in-uid";f.state[@"metadata"]=@{ModeKey:@"auto",@"B-only":@"preserve"};
 f.state[@"playbackID"]=@"current-cleanup-departed";f.state[@"nextURI"]=OutURI;
 f.state[@"nextUID"]=@"C-uid";f.state[@"nextMetadata"]=@{ModeKey:@"auto"};
 extraRecords(f,@[record(f,request[@"uri"],request[@"uid"],clean)]);
 futureRespond(f,cleanup,contextResult(0,nil));[f.runtime invalidate];
 check([f.runtime.status[@"recipeOwnership"][@"owned"]unsignedIntegerValue]==0&&
       [f.transactionCompletes containsObject:token]&&![f.transactionCancels containsObject:token],
  "proved current-recipe restoration retires its A token before processing source B");
 check(f.transport.calls.count==before+1&&[f.state[@"metadata"]isEqual:@{ModeKey:@"auto",@"B-only":@"preserve"}],
  "proved departed-current cleanup neither retries nor writes old metadata onto B");
}
static void testNonRestoredCleanupDoesNotCompleteToken(void) {
 for(unsigned kind=0;kind<2;++kind)for(unsigned ended=0;ended<2;++ended){
  BOOL recipe=kind==1;Call *cleanup=nil;Fixture *f=metadataCleanupRetirementFixture(recipe,&cleanup);
  if(!f||!cleanup)continue;
  NSString *ledger=recipe?@"recipeOwnership":@"modeOwnership";
  NSDictionary *request=update(cleanup.payload);NSString *token=request[@"metadata"][TransactionKey];
  futureRespond(f,cleanup,contextResult(0,nil));
  if(ended){
   f.state[@"sessionID"]=@"cleanup-new-session";f.state[@"contextURI"]=@"spotify:album:0000000000000000000009";
   [f.state removeObjectForKey:@"trackRecords"];
  }else{
   NSMutableDictionary *foreign=[cleanMap(request[@"metadata"])mutableCopy];
   foreign[recipe?RecipeKey:ModeKey]=recipe?@"foreign-user-recipe":@"manual";
   if(recipe)extraRecords(f,@[record(f,request[@"uri"],request[@"uid"],foreign)]);
   else f.state[@"nextMetadata"]=foreign;
  }
  [f.runtime tick];NSDictionary *status=f.runtime.status[ledger];
  check([status[@"owned"]unsignedIntegerValue]==0&&[status[@"operations"]unsignedIntegerValue]==0&&
        [status[ended?@"endedOwned":@"relinquished"]unsignedIntegerValue]==1,
   "scope end or foreign replacement removes the lease without proving restoration");
  [f.runtime invalidate];
  check(![f.transactionCompletes containsObject:token],recipe?
   "ended or superseded recipe cleanup cannot complete its native token from empty lease counts":
   "ended or superseded mode cleanup cannot complete its native token from empty lease counts");
 }
}
static void testMetadataCompletionReentryKeepsNewToken(void) {
 Fixture *f=[Fixture new];__weak Fixture *weak=f;
 __block NSString *retiring=nil,*newToken=nil;__block NSUInteger reentries=0;
 [f.runtime setMetadataTransactionPreparer:^NSDictionary *(NSDictionary *s,NSString *uri,NSString *uid,NSDictionary *desired,NSString **error){
  (void)error;check(NSThread.isMainThread&&s&&uri.length&&uid.length,"reentrant transaction uses fresh Main identities");
  Fixture *g=weak;NSString *token=[NSString stringWithFormat:@"fixture-transaction-%u",++g.transactionSequence];
  NSMutableDictionary *map=[desired mutableCopy];map[TransactionKey]=token;
  return @{@"metadata":[map copy],@"operationToken":token};
 } cancel:^(NSString *token){[weak.transactionCancels addObject:token];} complete:^(NSString *token){
  Fixture *g=weak;[g.transactionCompletes addObject:token];if(![token isEqual:retiring])return;
  if(++reentries!=1)return;
  g.state[@"enabled"]=@YES;g.state[@"controlRevision"]=@1;g.state[@"nextUID"]=@"completion-reentry-next";
  g.state[@"nextMetadata"]=@{@"incoming-native":@"fresh-after-completion"};[g.state removeObjectForKey:@"trackRecords"];
  [g.runtime invalidate];[g.runtime tick];
  NSDictionary *request=update(g.transport.calls.lastObject.payload);
  check([g.transport.calls.lastObject.method isEqual:@"UpdateContextTrack"]&&
        [request[@"uid"]isEqual:@"completion-reentry-next"]&&[request[@"metadata"][ModeKey]isEqual:@"auto"],
   "completion callback admits a real new incoming-mode update after control change");
  newToken=[request[@"metadata"][TransactionKey]copy];
 }];
 Call *cleanup=nil;if(!metadataCleanupRetirementFixtureUsing(f,NO,&cleanup)||!cleanup)return;
 retiring=[update(cleanup.payload)[@"metadata"][TransactionKey]copy];
 observeMetadataCleanupEcho(f,cleanup,NO);futureRespond(f,cleanup,contextResult(0,nil));[f.runtime tick];
 check(reentries==1&&newToken.length&&![newToken isEqual:retiring]&&[f.runtime.status[@"pending"]boolValue]&&
       ![f.transactionCancels containsObject:retiring]&&![f.transactionCompletes containsObject:newToken],
  "completion reentry detaches only the restored token and preserves the new pending reservation");
 f.state[@"enabled"]=@NO;[f.runtime invalidate];
 check(newToken.length&&[f.transactionCancels containsObject:newToken]&&![f.transactionCompletes containsObject:newToken],
  "subsequent control invalidation still owns and cancels the exact newly registered token");
}

#ifndef SG_AUTOMATIC_RUNTIME_ENTRY
#define SG_AUTOMATIC_RUNTIME_ENTRY main
#endif
#if SG_DRIVER
static NSDictionary *firstRefreshReadAttemptOutcome(NSString *readOutcome,BOOL admitted,BOOL withRecipe){
 Fixture *e=automaticFixture();NSDictionary *s=[e snapshot];NSArray *binding=firstPairBinding(s);
 [e.runtime setValue:@YES forKey:@"autoActive"];[e.runtime setValue:@YES forKey:@"acknowledged"];
 [e.runtime setValue:@YES forKey:@"ownedObserved"];[e.runtime setValue:@"owned-A-recipe" forKey:@"ownedRecipe"];
 [e.runtime setValue:binding[0] forKey:@"ownedOccurrence"];[e.runtime setValue:binding forKey:@"firstRefreshBinding"];
 [e.runtime setValue:@"preparing-first-A-B" forKey:@"firstRefreshState"];
 [e.runtime setValue:@{@"out":@[s[@"uri"],s[@"uid"]],@"in":@[s[@"nextURI"],s[@"nextUID"]]} forKey:@"autoCurrent"];
 [e.runtime setValue:@{@"publish-ack-snapshot":@{@"uptime":@(e.now)}} forKey:@"firstRefreshEvidence"];
 NSArray *pairIdentity=@[s[@"sessionID"],s[@"contextURI"],s[@"playbackID"],s[@"uri"],s[@"uid"],s[@"controlRevision"],s[@"nextURI"],s[@"nextUID"]];
 NSMutableDictionary *attempt=[@{@"token":@42,@"queueGeneration":@9,@"pairIdentity":pairIdentity,
   @"startedAt":@(e.now),@"outcome":readOutcome,@"reason":readOutcome,@"admitted":@(admitted)} mutableCopy];
 if([readOutcome isEqual:@"accepted"]){attempt[@"finishedAt"]=@(e.now+.01);attempt[@"acceptedGeneration"]=@9;
  attempt[@"currentRecipePresent"]=@(withRecipe);attempt[@"currentURI"]=s[@"uri"];attempt[@"currentUID"]=s[@"uid"];
  attempt[@"nextURI"]=s[@"nextURI"];attempt[@"nextUID"]=s[@"nextUID"];attempt[@"firstNextComplete"]=@YES;}
 NSDictionary *readStatus=@{@"pending":@([readOutcome isEqual:@"pending"]),@"fresh":@NO,
  @"generation":@9,@"acceptedGeneration":@0,@"requests":@1,@"timeouts":@0,@"rejections":@0,
  @"cancellations":@0,@"reason":readOutcome,@"retryAt":@0};
 if(readOutcome.length) {NSMutableDictionary *withAttempts=[readStatus mutableCopy];withAttempts[@"attempts"]=@[attempt];readStatus=[withAttempts copy];}
 e.state[@"orderedQueueReadStatus"]=readStatus;
 __block NSUInteger submits=0;[e.runtime setCurrentRecipeRefreshSubmitter:^(NSDictionary*candidate,SGAutoDJCurrentRefreshCompletion completion){(void)candidate;(void)completion;++submits;}];
 [e.runtime automaticTick:[e snapshot] now:e.now];
 NSDictionary *evidence=[e.runtime status][@"firstRefreshEvidence"][@"post-ack-ordered-read"];
 check(submits==0,"first-refresh read diagnostics do not bypass the C0 exact-current-map gate");
 return evidence[@"firstPairReadAttempt"];
}
static void testFirstRefreshReadAttemptOutcomes(void){
 NSDictionary *pending=firstRefreshReadAttemptOutcome(@"pending",YES,NO);
 check([pending[@"outcome"]isEqual:@"pending"]&&[pending[@"token"]unsignedIntegerValue]==42,"first A/B evidence binds a pending GetQueue attempt token to the exact pair");
 NSDictionary *cancelled=firstRefreshReadAttemptOutcome(@"cancelled",YES,NO);
 check([cancelled[@"outcome"]isEqual:@"cancelled"],"first A/B evidence preserves canceled exact-pair read outcome");
 NSDictionary *timeout=firstRefreshReadAttemptOutcome(@"timeout",YES,NO);
 check([timeout[@"outcome"]isEqual:@"timeout"],"first A/B evidence preserves timed-out exact-pair read outcome");
 NSDictionary *rejected=firstRefreshReadAttemptOutcome(@"rejected",YES,NO);
 check([rejected[@"outcome"]isEqual:@"rejected"],"first A/B evidence preserves rejected exact-pair read outcome");
 NSDictionary *notAdmitted=firstRefreshReadAttemptOutcome(@"not-admitted",NO,NO);
 check([notAdmitted[@"outcome"]isEqual:@"not-admitted"],"first A/B evidence distinguishes an attempted but unadmitted read from an RPC");
 NSDictionary *withoutRecipe=firstRefreshReadAttemptOutcome(@"accepted",YES,NO);
 check([withoutRecipe[@"outcome"]isEqual:@"fresh-row-without-recipe"],"accepted exact-pair GetQueue row without the recipe is reported directly");
 NSDictionary *noRequest=firstRefreshReadAttemptOutcome(@"",NO,NO);
 check([noRequest[@"outcome"]isEqual:@"no-request"]&&![noRequest[@"pairIdentityMatched"]boolValue],"absence of an exact-pair post-ACK read is explicit");
}
#endif
int SG_AUTOMATIC_RUNTIME_ENTRY(void){@autoreleasepool{
 testUpcomingPairCache();
 testQueueWitnessSnapshotOwnership();
#if SG_DRIVER
 testFreshExactQueueCurrentBaselineForModeLease();
 testModeCleanupDiagnosticSeparatesDispatchAckAndEcho();
#endif
 testOffCleanupRestoresModeBeforeRecipeWhileExactRowExists();
 testOffCleanupDoesNotWriteWhenOwnedRowDisappeared();
 testInheritedQueueModeExperiment();
 testInheritedQueueRecipeUnknownSetQueueOutcome();
 testManualPromotionRetainsAdmittedSourceBounds();
 testCataloguePromotionUsesConfirmedIncomingCue();
 testPromotedManualCurrentQueueRecipeDispatch();
 testManualQueueRecipeCleanupRequiresExactEcho();
 testRecommendationWhileManualRecipeRemainsOwned();
 #if SG_DRIVER
 testNativeReverbAuditionPublicationRoute();
 testInheritedQueueNoopReplay();
 #endif
 testFirstPairRearmsByOccurrenceAndControl();
 testNearFirstPairCueDoesNotConsumeBoundedDeadline();
 testFutureDeadlineNeverReopensAfterCue();
 testOnlyExternalFreshNextChangeAuthorizesQueueCleanup();
 testTypedONControlCleanupIsExactAndOneShot();
 testRemovedManualHeadUnblocksCurrentRestore();testSingleRecommendationDeletionUnblocksReplan();
 check(SGAutoDJLiveEchoMatchesSelectedVariant(@"native-original",@"native-original",@YES),
       "a timing-verified conservative original can reach both local echo gates");
 check(!SGAutoDJLiveEchoMatchesSelectedVariant(@"native-original",@"native-original",@NO)&&
       !SGAutoDJLiveEchoMatchesSelectedVariant(@"native-filter-out",@"native-original",@YES),
       "an unclassified original or mismatched recipe cannot reach the wet processor");
 check(SGAutoDJLiveEchoMatchesSelectedVariant(@"native-filter-out",@"native-filter-out",@NO)&&
       SGAutoDJLiveEchoMatchesSelectedVariant(@"native-echo-out",@"native-echo-out",@NO),
       "previous exact native effect variants remain eligible for substitution");
 testNaturalSourceEndProofIsReadOnlyAndLeaseIndependent();
 testPausedReceiptDrainAndResumeAuthorization();
 testPausedConfirmedAutoplayReceiptSurvivesStaleQueueAndResume();
 testQueueChangeRequiresUnchangedFullMaps();
 {
  NSMutableArray *resolvedRequests=nil;
  refreshLifecycleFixtureInContext(&resolvedRequests,NULL,@"spotify:playlist:0000000000000000000003");
  NSDictionary *candidate=[resolvedRequests firstObject];
  check([candidate[@"sourceBounds"][@"proof"] isEqual:@"TRACK_V4+resolved-ordered-current-duration"]&&
        [candidate[@"sourceBounds"][@"outgoingSeconds"] isEqual:@216]&&
        [candidate[@"sourceBounds"][@"catalogueOutgoingSeconds"] isEqual:@200],
        "a fresh materialized playlist pair authorizes the resolved outgoing length for the actual first refresh");
 }
 {
  NSMutableArray *requests=nil,*replies=nil;
  Fixture *replay=refreshLifecycleFixtureWithIncomingMode(&requests,&replies,@"spotify:album:0000000000000000000003",YES);
  NSDictionary *candidate=requests.firstObject;
  check([candidate[@"catalogueIncomingAlreadyAuto"]isEqual:@YES]&&
        [candidate[@"nextMetadata"][ModeKey]isEqual:@"auto"],
        "an already authoritative catalogue successor uses exact current refresh with the observed B mode");
  if(candidate){
   finishRefresh(replies,0,refreshAppliedAnswer(candidate));
   [replay.runtime automaticTick:[replay snapshot] now:replay.now];
   check([[replay.runtime status][@"firstTransition"][@"state"]isEqual:@"first-A-B-mode-ready"]&&
         ![[replay.runtime valueForKey:@"firstPairModeReleasePending"]boolValue]&&
         !replay.transport.calls.count,"an already authoritative B accepts the refreshed recipe without writing B mode again");
  }
 }
 testNativeRefreshCleanupCallbacks();
 testNativeRefreshCleanupRetryEvidence();
 testSettledCleanupTransactionInvalidation();
 testCurrentRecipeCleanupDepartureAfterProof();
 testNonRestoredCleanupDoesNotCompleteToken();
 testMetadataCompletionReentryKeepsNewToken();
 // Native refresh cleanup is a separate receipt-bound request. The runtime
 // exposes it only after OFF and after the exact pre-A recipe baseline returns.
 {Fixture*cleanup=automaticFixture();cleanup.state[@"enabled"]=@NO;
  cleanup.state[@"metadata"]=@{@"A-only":@"preserve"};
  [cleanup.runtime setValue:@YES forKey:@"firstRefreshCleanupDebt"];
  [cleanup.runtime setValue:refreshReceiptForIdentity(cleanup.state) forKey:@"firstRefreshReceipt"];
  [cleanup.runtime setValue:@[cleanup.state[@"sessionID"],cleanup.state[@"contextURI"]] forKey:@"firstRefreshScope"];
  NSArray*origin=@[cleanup.state[@"uri"],cleanup.state[@"uid"],cleanup.state[@"sessionID"],cleanup.state[@"playbackID"],cleanup.state[@"contextURI"]];
  [cleanup.runtime setValue:@[origin,cleanup.state[@"nextURI"],cleanup.state[@"nextUID"],cleanup.state[@"blendSeconds"],cleanup.state[@"controlRevision"]] forKey:@"firstRefreshBinding"];
  [cleanup.runtime setValue:NSNull.null forKey:@"firstRefreshPriorRecipe"];
  NSString*cleanupError=nil;NSDictionary*restore=[cleanup.runtime currentRecipeRefreshRestorationCandidateWithError:&cleanupError];
  check([restore[@"restoration"]isEqual:@YES]&&[restore[@"enabled"]isEqual:@NO]&&[restore[@"metadata"]isEqual:cleanup.state[@"metadata"]],"conditional native cleanup candidate binds the complete restored baseline");
  cleanup.state[@"metadata"]=@{RecipeKey:@"native-owned-recipe"};
  check(![cleanup.runtime currentRecipeRefreshRestorationCandidateWithError:NULL],"native cleanup candidate rejects a still-owned recipe echo");}
 // The production first-pair stage releases B only from a receipt-bound state.
 {Fixture*release=automaticFixture();release.state[@"metadata"]=[@{RecipeKey:@"owned-A-recipe"} mutableCopy];release.state[@"nextMetadata"]=@{@"B-only":@"preserve"};NSDictionary*s=[release snapshot];
  [release.runtime setCurrentRecipeRefreshSubmitter:^(NSDictionary*candidate,SGAutoDJCurrentRefreshCompletion completion){(void)candidate;(void)completion;}];
  SGAutoDJModeLease*lease=[SGAutoDJModeLease new];NSString*leaseError=nil;check([lease reconcileEnabled:YES sessionID:s[@"sessionID"] contextURI:s[@"contextURI"] records:s[@"trackRecords"] error:&leaseError],"staged B mode lease reconciles the exact native absent map");[release.runtime setValue:lease forKey:@"modes"];
  [release.runtime setValue:@YES forKey:@"autoActive"];[release.runtime setValue:@"owned-A-recipe" forKey:@"ownedRecipe"];
  [release.runtime setValue:@[s[@"sessionID"],s[@"contextURI"]] forKey:@"autoScope"];
  [release.runtime setValue:firstPairBinding(s) forKey:@"firstRefreshBinding"];
  [release.runtime setValue:@[s[@"uri"],s[@"uid"],s[@"sessionID"],s[@"playbackID"],s[@"contextURI"]] forKey:@"ownedOccurrence"];
  [release.runtime setValue:@"native-refresh-completed" forKey:@"firstRefreshState"];
  [release.runtime setValue:@YES forKey:@"firstPairStaging"];[release.runtime setValue:@YES forKey:@"firstPairModeReleasePending"];
  [release.runtime setValue:refreshReceiptForIdentity(s) forKey:@"firstRefreshReceipt"];
  [release.runtime automaticTick:s now:release.now];
  check(!release.transport.calls.count&&[[release.runtime valueForKey:@"firstPairModeReleasePending"]boolValue]&&[[release.runtime valueForKey:@"firstRefreshState"]isEqual:@"native-refresh-completed"],"receipt with invalidated ordered queue defers release without consulting stale projection");
  check([release.runtime firstPairPrerequisitePriority],"post-receipt active A/B reacquires bounded read priority without reserving a mutation");
  release.state[@"orderedQueueWitness"]=decodedOrderedWitness(release,release.state[@"metadata"],release.state[@"nextMetadata"],nil);
  [release.runtime automaticTick:[release snapshot] now:release.now];
  check(release.transport.calls.count==1&&[release.transport.calls[0].method isEqual:@"UpdateContextTrack"]&&[update(release.transport.calls[0].payload)[@"uri"]isEqual:s[@"nextURI"]]&&[[release.runtime valueForKey:@"firstRefreshState"]isEqual:@"first-A-B-releasing-mode"],"fresh exact A recipe and absent B witness admits one ordinary incoming B mode SET");
  check(![[release.runtime status][@"firstTransition"][@"state"]isEqual:@"first-A-B-inherited-mode-experiment"],"with the diagnostic preference absent the ordinary receipt-bound B mode SET remains in force");
  replyAt(release,0,contextResult(0,nil));release.state[@"orderedQueueWitness"]=nil;
  [release.runtime automaticTick:[release snapshot] now:release.now];
  check([[release.runtime valueForKey:@"firstPairModeReleasePending"]boolValue]&&[[release.runtime valueForKey:@"firstRefreshState"]isEqual:@"first-A-B-releasing-mode"]&&[release.runtime firstPairPrerequisitePriority],"B SET ACK with invalidated queue waits for authoritative mode echo without fallback and admits read-only proof reacquisition");
  NSMutableDictionary*cleanAutoB=[release.state[@"nextMetadata"]mutableCopy];cleanAutoB[ModeKey]=@"auto";
  release.state[@"orderedQueueWitness"]=decodedOrderedWitness(release,release.state[@"metadata"],cleanAutoB,nil);
  [release.runtime tick];
  NSUInteger bSets=0;for(Call*call in release.transport.calls)if([call.method isEqual:@"UpdateContextTrack"]&&[update(call.payload)[@"uri"]isEqual:s[@"nextURI"]])++bSets;
  check(bSets==1&&[[release.runtime valueForKey:@"firstRefreshState"]isEqual:@"first-A-B-mode-ready"]&&![[release.runtime valueForKey:@"firstPairModeReleasePending"]boolValue],"clean exact B auto echo settles the one issued SET exactly once");}
 {Fixture*expired=automaticFixture();expired.state[@"metadata"]=[@{RecipeKey:@"owned-A-recipe"} mutableCopy];expired.state[@"nextMetadata"]=[@{@"B-only":@"preserve"} mutableCopy];NSDictionary*s=[expired snapshot];
  [expired.runtime setCurrentRecipeRefreshSubmitter:^(NSDictionary*candidate,SGAutoDJCurrentRefreshCompletion completion){(void)candidate;(void)completion;}];
  [expired.runtime setValue:@YES forKey:@"autoActive"];[expired.runtime setValue:@"owned-A-recipe" forKey:@"ownedRecipe"];
  [expired.runtime setValue:firstPairBinding(s) forKey:@"firstRefreshBinding"];
  [expired.runtime setValue:@[s[@"uri"],s[@"uid"],s[@"sessionID"],s[@"playbackID"],s[@"contextURI"]] forKey:@"ownedOccurrence"];
  [expired.runtime setValue:@"native-refresh-completed" forKey:@"firstRefreshState"];
  [expired.runtime setValue:@YES forKey:@"firstPairStaging"];[expired.runtime setValue:@YES forKey:@"firstPairModeReleasePending"];
  [expired.runtime setValue:refreshReceiptForIdentity(s) forKey:@"firstRefreshReceipt"];
  [expired.runtime automaticTick:s now:expired.now];expired.now+=3.1;[expired.runtime automaticTick:[expired snapshot] now:expired.now];
  check(!expired.transport.calls.count&&[[expired.runtime valueForKey:@"firstRefreshState"]isEqual:@"first-A-B-fallback"]&&![[expired.runtime valueForKey:@"firstPairModeReleasePending"]boolValue],"release proof timeout falls back without releasing B or retrying C0");}
 {Fixture*changed=automaticFixture();changed.state[@"metadata"]=[@{RecipeKey:@"owned-A-recipe"} mutableCopy];changed.state[@"nextMetadata"]=[@{@"B-only":@"preserve"} mutableCopy];NSDictionary*s=[changed snapshot];
  [changed.runtime setValue:@YES forKey:@"autoActive"];[changed.runtime setValue:@"owned-A-recipe" forKey:@"ownedRecipe"];
  [changed.runtime setValue:firstPairBinding(s) forKey:@"firstRefreshBinding"];
  [changed.runtime setValue:@[s[@"uri"],s[@"uid"],s[@"sessionID"],s[@"playbackID"],s[@"contextURI"]] forKey:@"ownedOccurrence"];
  [changed.runtime setValue:@"native-refresh-completed" forKey:@"firstRefreshState"];
  [changed.runtime setValue:@YES forKey:@"firstPairModeReleasePending"];
  [changed.runtime setValue:refreshReceiptForIdentity(s) forKey:@"firstRefreshReceipt"];
  changed.state[@"playbackID"]=@"different-playback";[changed.runtime automaticTick:[changed snapshot] now:changed.now];
  BOOL changedPairBWrite=NO;for(Call*call in changed.transport.calls)if([call.method isEqual:@"UpdateContextTrack"]&&[update(call.payload)[@"uri"]isEqual:s[@"nextURI"]])changedPairBWrite=YES;
  check(!changedPairBWrite&&![[changed.runtime valueForKey:@"firstPairModeReleasePending"]boolValue],"changed playback identity rejects the old delayed B release");}
 {Fixture*foreign=automaticFixture();foreign.state[@"metadata"]=[@{RecipeKey:@"owned-A-recipe"} mutableCopy];foreign.state[@"nextMetadata"]=[@{@"B-only":@"preserve",ModeKey:@"auto",TransactionKey:@"foreign-token"} mutableCopy];NSDictionary*s=[foreign snapshot];
  [foreign.runtime setValue:@YES forKey:@"autoActive"];[foreign.runtime setValue:@[s[@"sessionID"],s[@"contextURI"]] forKey:@"autoScope"];
  [foreign.runtime setValue:@"owned-A-recipe" forKey:@"ownedRecipe"];[foreign.runtime setValue:firstPairBinding(s) forKey:@"firstRefreshBinding"];
  [foreign.runtime setValue:@[s[@"uri"],s[@"uid"],s[@"sessionID"],s[@"playbackID"],s[@"contextURI"]] forKey:@"ownedOccurrence"];
  [foreign.runtime setValue:@"first-A-B-releasing-mode" forKey:@"firstRefreshState"];[foreign.runtime setValue:@YES forKey:@"firstPairModeReleasePending"];
  [foreign.runtime setValue:refreshReceiptForIdentity(s) forKey:@"firstRefreshReceipt"];
  [foreign.runtime setValue:@{@"kind":@"set",@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"uri":s[@"nextURI"],@"uid":s[@"nextUID"]} forKey:@"modeOperation"];
  [foreign.runtime setValue:@"owned-token" forKey:@"metadataToken"];[foreign.runtime setValue:@"mode-set" forKey:@"metadataKind"];
  foreign.state[@"orderedQueueWitness"]=decodedOrderedWitness(foreign,foreign.state[@"metadata"],foreign.state[@"nextMetadata"],nil);
  [foreign.runtime automaticTick:[foreign snapshot] now:foreign.now];
  check([[foreign.runtime valueForKey:@"firstRefreshState"]isEqual:@"first-A-B-fallback"]&&!foreign.transport.calls.count,
    "foreign B transaction nonce cannot be adopted as the owned release echo");}
 {Fixture*noReceipt=automaticFixture();noReceipt.state[@"metadata"]=[@{RecipeKey:@"owned-A-recipe"} mutableCopy];NSDictionary*s=[noReceipt snapshot];
  SGAutoDJModeLease*lease=[SGAutoDJModeLease new];NSString*leaseError=nil;[lease reconcileEnabled:YES sessionID:s[@"sessionID"] contextURI:s[@"contextURI"] records:s[@"trackRecords"] error:&leaseError];[noReceipt.runtime setValue:lease forKey:@"modes"];
  [noReceipt.runtime setValue:@YES forKey:@"autoActive"];[noReceipt.runtime setValue:@"owned-A-recipe" forKey:@"ownedRecipe"];
  [noReceipt.runtime setValue:firstPairBinding(s) forKey:@"firstRefreshBinding"];
  [noReceipt.runtime setValue:@"native-refresh-completed" forKey:@"firstRefreshState"];
  [noReceipt.runtime setValue:@YES forKey:@"firstPairStaging"];[noReceipt.runtime setValue:@YES forKey:@"firstPairModeReleasePending"];
  [noReceipt.runtime setValue:@{@"receiptApplied":@NO} forKey:@"firstRefreshResult"];
  [noReceipt.runtime automaticTick:s now:noReceipt.now];
  check(!noReceipt.transport.calls.count&&[noReceipt.runtime status][@"firstTransition"]!=nil,"missing current-refresh receipt cannot release B mode");}
 // First A/B planning has a finite priority window. If native evidence never
 // arrives, the runtime records fallback and releases later B/C work.
 {Fixture*deadline=automaticFixture();deadline.state[@"metadata"]=@{ModeKey:@"auto",@"A-only":@"preserve"};deadline.state[@"nextMetadata"]=@{@"B-only":@"preserve"};__block NSUInteger submitted=0;
  [deadline.runtime setCurrentRecipeRefreshSubmitter:^(NSDictionary*candidate,SGAutoDJCurrentRefreshCompletion completion){(void)candidate;(void)completion;++submitted;}];
  [deadline.runtime tick];check(deadline.transport.fetchCalls.count==1,"first A/B planning begins while playback remains active");
  // The active mixability request still owns the arbiter. Once it drains,
  // preparing-first-A-B must release the arbiter so Core duration/queue proofs
  // can start rather than canceling themselves indefinitely.
  [deadline.runtime setValue:nil forKey:@"lifetime"];[deadline.runtime setValue:@NO forKey:@"pending"];
  [deadline.runtime setValue:@NO forKey:@"responseReceived"];[deadline.runtime setValue:@NO forKey:@"fetching"];
  check([[deadline.runtime valueForKey:@"firstRefreshState"]isEqual:@"preparing-first-A-B"]&&[deadline.runtime firstPairPrerequisitePriority]&&![deadline.runtime reservesNativeTransport],"first A/B prerequisite window yields arbiter after runtime transport drains");
  [deadline.runtime setValue:@YES forKey:@"pending"];
  check(![deadline.runtime firstPairPrerequisitePriority]&&[deadline.runtime reservesNativeTransport],"real pending native transport retains arbiter during first priority window");
  [deadline.runtime setValue:@NO forKey:@"pending"];
  deadline.now+=20;[deadline.runtime tick];[deadline.runtime tick];pump(.02);
  NSDictionary*first=[deadline.runtime status][@"firstTransition"];
  check([first[@"state"]isEqual:@"first-A-B-fallback"]&&![first[@"pending"]boolValue],"unresolved first A/B reaches bounded explicit fallback");
  BOOL futureRead=NO;for(Call*call in deadline.transport.calls)if([call.method isEqual:@"GetQueue"])futureRead=YES;
  check(submitted==0&&futureRead,"B/C lookahead resumes after first fallback without a refresh retry");
 }
 // AutoDJ remains enabled between transitions, but passive ownership must not
 // starve the serialized prerequisite readers needed to form the next pair.
 {Fixture*idle=automaticFixture();[idle.runtime setValue:@YES forKey:@"autoActive"];
  [idle.runtime setValue:@"first-A-B-fallback" forKey:@"firstRefreshState"];
  [idle.runtime setValue:@NO forKey:@"pending"];[idle.runtime setValue:nil forKey:@"lifetime"];
  [idle.runtime setValue:@NO forKey:@"autoPending"];[idle.runtime setValue:@NO forKey:@"futureExclusive"];
  [idle.runtime setValue:@NO forKey:@"autoDraining"];[idle.runtime setValue:@NO forKey:@"autoFault"];
  check(![idle.runtime reservesNativeTransport]&&SGAutoDJPrerequisiteReadsAllowed(idle.runtime),
        "idle enabled lookahead releases the native slot for fresh queue and duration prerequisites");
  [idle.runtime setValue:@YES forKey:@"restoreNeeded"];
  check(![idle.runtime reservesNativeTransport]&&SGAutoDJPrerequisiteReadsAllowed(idle.runtime),
        "cleanup blocked on canonical mode still releases the slot for the fresh queue witness it needs");
  [idle.runtime setValue:@NO forKey:@"restoreNeeded"];
  [idle.runtime setValue:@YES forKey:@"autoPending"];
  check([idle.runtime reservesNativeTransport]&&!SGAutoDJPrerequisiteReadsAllowed(idle.runtime),
        "active future native action keeps prerequisite readers out");
  [idle.runtime setValue:@NO forKey:@"autoPending"];[idle.runtime setValue:@YES forKey:@"futureExclusive"];
  check([idle.runtime reservesNativeTransport]&&!SGAutoDJPrerequisiteReadsAllowed(idle.runtime),
        "exclusive future claim keeps prerequisite readers out");
  [idle.runtime setValue:@NO forKey:@"futureExclusive"];[idle.runtime setValue:@YES forKey:@"autoDraining"];
  check([idle.runtime reservesNativeTransport]&&!SGAutoDJPrerequisiteReadsAllowed(idle.runtime),
        "cleanup drain retains the native slot");}
 // Exercise the same caller arbitration used by StreamingAutoDJ.x with real
 // source-duration and queue readers. First-pair preparation must yield the
 // transport until both prerequisites have actually started; a changed A
 // occurrence then invalidates the old callbacks and lifetimes.
 {Fixture*reads=automaticFixture();reads.state[@"metadata"]=@{ModeKey:@"auto",@"A-only":@"preserve"};reads.state[@"nextMetadata"]=@{@"B-only":@"preserve"};
  [reads.runtime setCurrentRecipeRefreshSubmitter:^(NSDictionary*candidate,SGAutoDJCurrentRefreshCompletion completion){(void)candidate;(void)completion;}];
  [reads.runtime tick];check(reads.transport.fetchCalls.count==1,"first-pair runtime starts its required mixability read");
  fetchReplyAt(reads,0,mixabilityForPair(1,1,reads.state[@"uri"],reads.state[@"nextURI"]));
  // The current read-only analysis owns the arbiter until it drains. Simulate
  // that native lifetime settling before admitting caller prerequisite reads.
  [reads.runtime setValue:nil forKey:@"lifetime"];[reads.runtime setValue:@NO forKey:@"pending"];
  [reads.runtime setValue:@NO forKey:@"responseReceived"];[reads.runtime setValue:@NO forKey:@"fetching"];
  check([[reads.runtime status][@"firstTransition"][@"state"]isEqual:@"preparing-first-A-B"]&&[reads.runtime firstPairPrerequisitePriority],"first A/B reaches bounded prerequisite priority after mixability completes");
  SGAutoDJQueueWitness*queue=[[SGAutoDJQueueWitness alloc]initWithSnapshot:^{return [reads snapshot];} clock:^double{return reads.now;}];[queue setTransport:reads.transport];
  __block NSArray*expectedPair=@[reads.state[@"uri"],reads.state[@"nextURI"]];SGAutoDJSourceDurationProbe*source=[[SGAutoDJSourceDurationProbe alloc]initWithSnapshot:^{return [reads snapshot];} clock:^double{return reads.now;} request:^NSData*(NSArray*uris){check([uris isEqual:expectedPair],"source probe binds the exact current A/B pair");return NSData.data;}];[source setTransport:reads.transport];
  BOOL allowed=SGAutoDJPrerequisiteReadsAllowed(reads.runtime);check(allowed,"first-pair priority grants the caller prerequisite-read slot");
  if(allowed){[queue tick];if(![queue.status[@"pending"]boolValue]){[source observeAutomatically];[source tick];}}
  NSUInteger queueCallIndex=reads.transport.calls.count?reads.transport.calls.count-1:NSNotFound;
  check([queue.status[@"pending"]boolValue]&&queueCallIndex!=NSNotFound&&[reads.transport.calls[queueCallIndex].method isEqual:@"GetQueue"],"caller starts the canonical queue witness after the simulated analysis lifetime drains");
  check(![source.status[@"pending"]boolValue]&&[source.status[@"requests"]unsignedIntegerValue]==0,"caller waits for the queue witness before requesting source bounds");
  NSUInteger queueCancels=[queue.status[@"cancellations"]unsignedIntegerValue];
  if(SGAutoDJPrerequisiteReadsAllowed(reads.runtime)){[queue tick];if(![queue.status[@"pending"]boolValue]){[source observeAutomatically];[source tick];}}
  check([queue.status[@"pending"]boolValue]&&[queue.status[@"cancellations"]unsignedIntegerValue]==queueCancels&&![source.status[@"requests"]unsignedIntegerValue],"repeated caller refresh preserves queue work and does not starve later source fetch");
  Call*oldQueue=reads.transport.calls[queueCallIndex];futureRespond(reads,oldQueue,automaticQueueData(reads,@{ModeKey:@"auto"},@{ModeKey:@"auto"}));
  if(SGAutoDJPrerequisiteReadsAllowed(reads.runtime)){[queue tick];if(![queue.status[@"pending"]boolValue]){[source observeAutomatically];[source tick];}}
  check([queue.status[@"fresh"]boolValue]&&[source.status[@"pending"]boolValue]&&[source.status[@"requests"]unsignedIntegerValue]==1&&reads.transport.fetchCalls.count==2,"after the queue response, the same first-pair caller launches the exact TRACK_V4 source request");
  NSUInteger sourceCancels=[source.status[@"cancellations"]unsignedIntegerValue];Call*oldSource=reads.transport.fetchCalls[1];reads.state[@"uri"]=@"spotify:track:0000000000000000000009";reads.state[@"uid"]=@"changed-A-occurrence";reads.state[@"playbackID"]=@"changed-playback";expectedPair=@[reads.state[@"uri"],reads.state[@"nextURI"]];
  [queue tick];[source observeAutomatically];[source tick];
  check(oldSource.counter.cancellations==1&&[source.status[@"cancellations"]unsignedIntegerValue]>sourceCancels,"changed A identity cancels stale duration request before accepting bounds");
  check(![queue.status[@"fresh"]boolValue]&&[queue.status[@"acceptedGeneration"]unsignedIntegerValue]==0,"changed current A invalidates the previously accepted queue witness");
  futureRespond(reads,oldSource,automaticDurationData());
  pump(.02);check(![source.status[@"fresh"]boolValue]&&![queue.status[@"fresh"]boolValue],"late duration reply from the stale A/B pair cannot create source or queue proof");
 }

 // Reproduce production's first tick with automatically acquired TRACK_V4
 // bounds and a real ordered GetQueue decode. No private runtime state or
 // preloaded recipe/mode lease is seeded.
 {Fixture*live=automaticFixture();live.state[@"position"]=@0;live.state[@"metadata"]=@{ModeKey:@"auto",@"A-only":@"preserve"};live.state[@"nextMetadata"]=@{@"B-only":@"preserve"};
  [live.runtime setCurrentRecipeRefreshSubmitter:^(NSDictionary*candidate,SGAutoDJCurrentRefreshCompletion completion){(void)candidate;(void)completion;}];
  NSDictionary*queue=orderedWitnessFromNativeQueue(live,@{@"B-only":@"preserve"},@{@"C-only":@"preserve"},nil);live.state[@"orderedQueueWitness"]=queue;
  SGAutoDJSourceDurationProbe*automatic=[[SGAutoDJSourceDurationProbe alloc]initWithSnapshot:^{return [live snapshot];} clock:^double{return live.now;} request:^NSData*(NSArray*uris){check([uris isEqual:@[live.state[@"uri"],live.state[@"nextURI"]]],"automatic duration service binds the exact current A/B pair");uint8_t request=1;return [NSData dataWithBytes:&request length:1];}];
  live.state[@"speed"]=@1.04;
  [automatic setTransport:live.transport];[automatic observeAutomatically];[automatic tick];
  check([automatic.status[@"pending"]boolValue],"ordinary automatic source reader launches a fresh duration request");
  futureRespond(live,live.transport.fetchCalls.lastObject,durationDataForURIs(@[live.state[@"uri"],live.state[@"nextURI"]]));
  live.state[@"speed"]=@1;
  NSDictionary*augmented=[automatic augmentSnapshot:[live snapshot]];
  check(![augmented[@"diagnosticCatalogueDurationProbe"]boolValue]&&SGAutoDJVerifiedSourceBounds(augmented,live.now)!=nil,"automatic duration evidence is separate from an explicitly armed diagnostic probe");
  for(NSString*key in @[@"sourceDurationBounds",@"sourceDurationToken"])if(augmented[key])live.state[key]=augmented[key];
  live.state[@"nativeSourceBounds"]=SGAutoDJVerifiedSourceBounds(augmented,live.now);
  [live.runtime tick];
  BOOL modeSet=NO;for(Call*c in live.transport.calls)if([c.method isEqual:@"UpdateContextTrack"])modeSet=YES;
  check(live.transport.fetchCalls.count==2&&!modeSet,"fresh absent-B automatic snapshot starts mixability without an incoming-mode SET");
  fetchReplyAt(live,1,mixabilityForPair(1,1,live.state[@"uri"],live.state[@"nextURI"]));
  BOOL analyzed=waitFor(^BOOL{for(Call*c in live.transport.calls)if([c.method isEqual:@"GetComputedTransitions"])return YES;return NO;});
  check(analyzed,"unseeded first tick with real duration proof and decoded absent-B map reaches native analysis");
 }

 // First A/B stages from an exact clean absent-mode B map. Planning is allowed
 // while B remains absent; no mode SET may race the native recipe/current refresh.
 {Fixture*echo=automaticFixture();echo.state[@"position"]=@0;echo.state[@"metadata"]=@{@"A-only":@"preserve",ModeKey:@"auto"};
  echo.state[@"nextMetadata"]=@{@"B-only":@"preserve"};echo.state[@"nativeSourceBounds"]=@{
   @"proof":@"TRACK_V4=10.duration7.sint32-ms",@"token":NSUUID.UUID.UUIDString,@"issuedAt":@(echo.now-.1),@"expiresAt":@(echo.now+20),
   @"outgoingSeconds":@200,@"incomingSeconds":@100,@"identity":@{@"sessionID":echo.state[@"sessionID"],@"contextURI":echo.state[@"contextURI"],@"playbackID":echo.state[@"playbackID"],
   @"uri":echo.state[@"uri"],@"uid":echo.state[@"uid"],@"nextURI":echo.state[@"nextURI"],@"nextUID":echo.state[@"nextUID"],@"controlRevision":echo.state[@"controlRevision"]}};
  [echo.runtime setCurrentRecipeRefreshSubmitter:^(NSDictionary*candidate,SGAutoDJCurrentRefreshCompletion completion){(void)candidate;(void)completion;}];
  [echo.runtime tick];check(echo.transport.fetchCalls.count==1&&(echo.transport.calls.count==0||![echo.transport.calls[0].method isEqual:@"UpdateContextTrack"]),
   "first A/B can resolve mixability while B stays absent and no mode SET is sent");
  NSDictionary*cleanB=@{@"B-only":@"preserve"};
  NSDictionary*witness=orderedWitnessFromNativeQueue(echo,cleanB,@{@"C-only":@"preserve"},^(NSDictionary*fresh){echo.state[@"orderedQueueWitness"]=fresh;[echo.runtime tick];});
  echo.state[@"orderedQueueWitness"]=witness;[echo.runtime tick];
  check(echo.transport.fetchCalls.count==1&&(echo.transport.calls.count==0||![echo.transport.calls[0].method isEqual:@"UpdateContextTrack"]),
   "fresh exact absent-mode B row preserves first-pair staging without a premature mode SET");
  check([witness[@"fixtureAcceptedCallbacks"]unsignedIntegerValue]==1&&[witness[@"fixtureRequestCount"]unsignedIntegerValue]==1&&echo.transport.calls.count==1,
   "fresh ordered callback advances once without recursively requesting another queue witness");
  fetchReplyAt(echo,0,mixabilityForPair(1,1,echo.state[@"uri"],echo.state[@"nextURI"]));
  BOOL computed=waitFor(^BOOL{for(Call*c in echo.transport.calls)if([c.method isEqual:@"GetComputedTransitions"])return YES;return NO;});
  check(computed,"clean absent-mode B echo advances the same A/B flow into native transition analysis");
 }
 // A terminal read-only current A/B analysis failure relinquishes its slot to
 // the exact adjacent future pair immediately, instead of holding the first
 // path's longer priority window until the future exposure window is gone.
 {Fixture*handoff=automaticFixture();handoff.state[@"position"]=@0;
  handoff.state[@"metadata"]=@{@"A-only":@"preserve",ModeKey:@"auto"};
  handoff.state[@"nextMetadata"]=@{@"B-only":@"preserve"};
  NSDictionary*identity=@{@"sessionID":handoff.state[@"sessionID"],@"contextURI":handoff.state[@"contextURI"],
   @"playbackID":handoff.state[@"playbackID"],@"uri":handoff.state[@"uri"],@"uid":handoff.state[@"uid"],
   @"nextURI":handoff.state[@"nextURI"],@"nextUID":handoff.state[@"nextUID"],@"controlRevision":handoff.state[@"controlRevision"]};
  handoff.state[@"nativeSourceBounds"]=@{@"identity":identity,@"proof":@"TRACK_V4=10.duration7.sint32-ms",
   @"token":NSUUID.UUID.UUIDString,@"issuedAt":@(handoff.now-.1),@"expiresAt":@(handoff.now+20),
   @"outgoingSeconds":@200,@"incomingSeconds":@100};
  [handoff.runtime setCurrentRecipeRefreshSubmitter:^(NSDictionary*candidate,SGAutoDJCurrentRefreshCompletion completion){(void)candidate;(void)completion;}];
  [handoff.runtime tick];check(handoff.transport.fetchCalls.count==1,"first-current mixability read starts before the future handoff");
  fetchReplyAt(handoff,0,mixabilityForPair(1,1,handoff.state[@"uri"],handoff.state[@"nextURI"]));
  NSUInteger analysis=NSNotFound;for(NSUInteger i=0;i<handoff.transport.calls.count;++i)
   if([handoff.transport.calls[i].method isEqual:@"GetComputedTransitions"]){analysis=i;break;}
  check(analysis!=NSNotFound,"terminal handoff fixture reaches current native transition analysis");
  if(analysis!=NSNotFound)replyAt(handoff,analysis,NSData.data);
  NSDictionary*first=[handoff.runtime status][@"firstTransition"];
  check([first[@"state"]isEqual:@"first-A-B-fallback"]&&[first[@"result"][ @"fallback"]isEqual:@YES]&&
        [[handoff.runtime valueForKey:@"firstPairStageFailed"]boolValue],
        "read-only no-plan response marks the exact first A/B occurrence terminal without a native receipt");
  NSUInteger before=handoff.transport.calls.count;[handoff.runtime tick];
  check([[handoff.runtime status][@"lookahead"][ @"active"]isEqual:@YES]&&
        [handoff.runtime.futurePairStatus[@"phase"]isEqual:@"initial-queue"]&&
        handoff.transport.calls.count==before+1&&[handoff.transport.calls.lastObject.method isEqual:@"GetQueue"],
        "terminal first A/B handoff starts the bound future-pair queue read while the early window remains");
  for(Call*c in handoff.transport.calls)check(![c.method isEqual:@"UpdateContextTrack"],
        "read-only terminal handoff performs no native metadata write");
 }
 // A recipe ACK is only projected in the player snapshot. A clean current-A
 // row from the exact fresh ordered queue is the authoritative echo that lets
 // the production staged path observe A and submit the held native refresh.
 for(BOOL missingEcho=NO;;missingEcho=YES){Fixture*postAck=automaticFixture();postAck.state[@"uri"]=FB;postAck.state[@"uid"]=@"A-uid";postAck.state[@"nextURI"]=FC;postAck.state[@"nextUID"]=@"B-uid";postAck.state[@"position"]=@0;postAck.state[@"metadata"]=@{ModeKey:@"auto",@"A-only":@"preserve"};postAck.state[@"nextMetadata"]=@{@"B-only":@"preserve"};
#if SG_DRIVER
  postAck.state[@"diagnosticInheritedQueueMode"]=@YES;
  postAck.state[@"diagnosticInheritedQueueReplay"]=@YES;
#endif
  postAck.state[@"nativeSourceBounds"]=@{@"proof":@"TRACK_V4=10.duration7.sint32-ms",@"token":NSUUID.UUID.UUIDString,
   @"issuedAt":@(postAck.now-.1),@"expiresAt":@(postAck.now+20),@"outgoingSeconds":@200,@"incomingSeconds":@200,
   @"identity":@{@"sessionID":postAck.state[@"sessionID"],@"contextURI":postAck.state[@"contextURI"],@"playbackID":postAck.state[@"playbackID"],
    @"uri":postAck.state[@"uri"],@"uid":postAck.state[@"uid"],@"nextURI":postAck.state[@"nextURI"],@"nextUID":postAck.state[@"nextUID"],@"controlRevision":postAck.state[@"controlRevision"]}};
  postAck.state[@"orderedQueueWitness"]=decodedOrderedWitness(postAck,postAck.state[@"metadata"],postAck.state[@"nextMetadata"],nil);
  __block NSUInteger refreshSubmits=0;__block NSDictionary*refreshCandidate=nil;
  [postAck.runtime setCurrentRecipeRefreshSubmitter:^(NSDictionary*candidate,SGAutoDJCurrentRefreshCompletion completion){(void)completion;++refreshSubmits;refreshCandidate=[candidate copy];}];
  [postAck.runtime tick];check(postAck.transport.fetchCalls.count==1,"first-A mixability starts from the plain enabled snapshot");
  fetchReplyAt(postAck,0,mixabilityForPair(1,1,postAck.state[@"uri"],postAck.state[@"nextURI"]));
  check(waitFor(^BOOL{return postAck.transport.calls.count>0;})&&[postAck.transport.calls.firstObject.method isEqual:@"GetComputedTransitions"],"first-A analysis starts after the ordinary mixability reply");
  NSUInteger analysisIndex=NSNotFound;for(NSUInteger i=0;i<postAck.transport.calls.count;++i)if([postAck.transport.calls[i].method isEqual:@"GetComputedTransitions"]){analysisIndex=i;break;}
  check(analysisIndex!=NSNotFound,"first-A flow requests a native computed transition");
  if(analysisIndex!=NSNotFound){NSDictionary*request=inspect(postAck.transport.calls[analysisIndex].payload);NSData*pairBytes=[request[@1]firstObject];NSDictionary*pair=inspect(pairBytes);NSString*requestedA=utf8([pair[@1]firstObject]),*requestedB=utf8([pair[@2]firstObject]);
   check([requestedA isEqual:postAck.state[@"uri"]]&&[requestedB isEqual:postAck.state[@"nextURI"]],"first native analysis request is bound to current A→next B, not future B→C");
   replyAt(postAck,analysisIndex,computedFutureChoice());}
  __block NSUInteger recipeIndex=NSNotFound;waitFor(^BOOL{for(NSUInteger i=0;i<postAck.transport.calls.count;++i)if([postAck.transport.calls[i].method isEqual:@"UpdateContextTrack"]){recipeIndex=i;return YES;}return NO;});
  check(recipeIndex!=NSNotFound,"first-A computed plan publishes an owned recipe");if(recipeIndex==NSNotFound)missingFutureEvent(postAck,"first-A recipe update dispatched after computed plan");
  Call*recipeCall=postAck.transport.calls[recipeIndex];NSDictionary*published=update(recipeCall.payload);check([published[@"uri"]isEqual:postAck.state[@"uri"]]&&published[@"metadata"][RecipeKey]!=nil,"plain first-pair planning publishes the owned A recipe before any incoming-mode write");
  replyAt(postAck,recipeIndex,contextResult(0,nil));NSMutableDictionary*cleanA=cleanUpdate(recipeCall);
  check(![postAck.state[@"metadata"][RecipeKey] isEqual:cleanA[RecipeKey]],"ACK leaves the source player projection lagging the native A recipe");
  if(missingEcho){
   postAck.now+=9;
   postAck.state[@"position"]=@9;
   postAck.state[@"orderedQueueWitness"]=decodedOrderedWitness(postAck,postAck.state[@"metadata"],postAck.state[@"nextMetadata"],nil);
   [postAck.runtime tick];
   NSDictionary *first=[postAck.runtime status][@"firstTransition"];
   check([first[@"result"][@"reason"]isEqual:@"first-recipe-ack-without-ordered-echo"]&&refreshSubmits==0,
     "ACK with unchanged authoritative current row ends the staged attempt without a native refresh");
   break;
  }
  NSDictionary*validCurrent=decodedOrderedWitness(postAck,cleanA,@{@"B-only":@"preserve"},nil);
  postAck.state[@"orderedQueueWitness"]=validCurrent;
  check([[postAck.runtime status][@"firstTransition"][ @"binding"] isEqual:firstPairBinding([postAck snapshot])],"first-transition binding is exactly the snapshot A→B occurrence");
  check([[postAck.runtime status][@"orderedCurrentRecipeMatch"]boolValue],"fresh exact complete current-A row matches the owned recipe without exposing its map");
  // Match StreamingAutoDJ.x caller ordering: another auxiliary canonical
  // GetQueue is already pending when the ordered current-A echo is accepted.
  // The native mutation must wait until that RPC's didUpdate re-enters refresh.
  SGAutoDJQueueWitness *canonical=[[SGAutoDJQueueWitness alloc]initWithSnapshot:^{return [postAck snapshot];} clock:^double{return postAck.now;}];
  [canonical setTransport:postAck.transport];
  __weak SGAutoDJQueueWitness *weakCanonical=canonical;
  __block NSUInteger callerReentries=0,callerObservations=0;
  canonical.didUpdate=^{++callerReentries;
   NSDictionary *accepted=[postAck.state[@"orderedQueueWitness"] copy];
   BOOL pending=[[weakCanonical status][@"pending"] boolValue];
   if(SGAutoDJCanConsumeFirstPairOrderedWitness(postAck.runtime,accepted,pending)) {
    [postAck.runtime tick];++callerObservations;
    if(![postAck.runtime reservesNativeTransport]){[postAck.runtime tick];++callerObservations;}
   }
  };
  [canonical tick];
  check([canonical.status[@"pending"]boolValue]&&
        !SGAutoDJCanConsumeFirstPairOrderedWitness(postAck.runtime,validCurrent,YES),
        "pending canonical auxiliary read suppresses pre-tick consumption of the ordered echo");
  check(![[postAck.runtime status][@"recipeObserved"]boolValue]&&refreshSubmits==0,
        "first-pair callback cannot mutate current metadata while canonical queue RPC is in flight");
  Call *canonicalCall=postAck.transport.calls.lastObject;
  futureRespond(postAck,canonicalCall,automaticQueueDataWithCurrent(postAck,cleanA,@{@"B-only":@"preserve"},nil));
  waitFor(^BOOL{return refreshSubmits==1;});
  check([[postAck.runtime status][@"recipeObserved"]boolValue]&&[[postAck.runtime status][@"recipeOwnership"][@"owned"]unsignedIntegerValue]>0,
   "native current-A recipe echo reconciles ownership and marks recipe observed while source projection stays stale");
  check(callerReentries==1&&callerObservations==2,
        "canonical didUpdate re-entry consumes the fresh ordered map, observes once, and admits one refresh");
  check(refreshSubmits==1&&[refreshCandidate[@"metadata"][RecipeKey]isEqual:cleanA[RecipeKey]]&&
        !refreshCandidate[@"metadata"][TransactionKey]&&!refreshCandidate[@"nextMetadata"][ModeKey],
   "same exact queue echo unlocks one current-refresh submission with the complete nonce-free A map and absent B map");
#if SG_DRIVER
  check([refreshCandidate[@"diagnosticInheritedQueueMode"]isEqual:@YES],"C0 candidate freezes the opt-in inherited-mode preference at admission");
  check([refreshCandidate[@"diagnosticInheritedQueueReplay"]isEqual:@YES],"C0 candidate freezes the independent replay preference at admission");
  postAck.state[@"diagnosticInheritedQueueMode"]=@NO;
  postAck.state[@"diagnosticInheritedQueueReplay"]=@NO;
#endif
  check(!refreshCandidate[@"consumedModeExperiment"],"ordinary auto-mode A candidate never opts into the consumed-mode experiment");
  check([refreshCandidate[@"uri"]isEqual:postAck.state[@"uri"]]&&[refreshCandidate[@"uid"]isEqual:postAck.state[@"uid"]]&&
        [refreshCandidate[@"nextURI"]isEqual:postAck.state[@"nextURI"]]&&[refreshCandidate[@"nextUID"]isEqual:postAck.state[@"nextUID"]],
   "held native refresh candidate retains the exact A/B occurrence binding");
  check([refreshCandidate[@"enabled"] isKindOfClass:NSNumber.class]&&
        CFGetTypeID((__bridge CFTypeRef)refreshCandidate[@"enabled"])==CFBooleanGetTypeID()&&
        [refreshCandidate[@"enabled"] isEqual:@YES]&&
        [refreshCandidate[@"restoration"] isKindOfClass:NSNumber.class]&&
        CFGetTypeID((__bridge CFTypeRef)refreshCandidate[@"restoration"])==CFBooleanGetTypeID()&&
        [refreshCandidate[@"restoration"] isEqual:@NO],
   "publication candidate carries explicit Core-required CFBoolean enabled/restoration shape");
  [postAck.runtime tick];check(refreshSubmits==1,"later ordinary ticks cannot duplicate the first current-refresh submission");
  for(NSUInteger invalid=0;invalid<7;++invalid){NSMutableDictionary*bad=[validCurrent mutableCopy];
   if(invalid==0)bad[@"receivedAt"]=@(postAck.now-2);
   else if(invalid==1)bad[@"currentUID"]=@"wrong-current-uid";
   else if(invalid==2){NSMutableArray*binding=[bad[@"boundIdentity"]mutableCopy];binding[1]=@"spotify:album:wrong";bad[@"boundIdentity"]=[binding copy];}
   else if(invalid==3){NSMutableDictionary*map=[cleanA mutableCopy];map[TransactionKey]=@"still-pending";bad[@"currentMetadata"]=[map copy];}
   else if(invalid==4){NSMutableDictionary*map=[cleanA mutableCopy];map[RecipeKey]=@"foreign-recipe";bad[@"currentMetadata"]=[map copy];}
   else if(invalid==5)bad[@"currentComplete"]=@NO;
   else bad[@"acceptedGeneration"]=@0;
   postAck.state[@"orderedQueueWitness"]=[bad copy];NSString*rejection=nil;
   BOOL rejected=![[postAck.runtime status][@"orderedCurrentRecipeMatch"]boolValue]&&
         ![postAck.runtime currentRecipeRefreshCandidateWithError:&rejection]&&refreshSubmits==1;
   check(rejected,
   "stale, wrong-UID, rebound, nonce-bearing, mismatched, incomplete, or zero-generation current-A maps cannot authorize another refresh");
  }
 }
#if SG_DRIVER
 // Explicit driver-only experiment: Spotify consumed A's mode while retaining
 // the exact owned recipe. The same normal A/B plan and candidate gates apply;
 // only the isolated candidate marker differs. B stays absent until a verified
 // native receipt returns through the ordinary completion path.
 {Fixture*consumed=automaticFixture();consumed.state[@"uri"]=FB;consumed.state[@"uid"]=@"A-uid";consumed.state[@"nextURI"]=FC;consumed.state[@"nextUID"]=@"B-uid";consumed.state[@"position"]=@0;
  consumed.state[@"metadata"]=@{ModeKey:@"auto",@"A-only":@"preserve"};consumed.state[@"nextMetadata"]=@{@"B-only":@"preserve"};
  consumed.state[@"diagnosticConsumedModeExperiment"]=@YES;
  consumed.state[@"nativeSourceBounds"]=@{@"proof":@"TRACK_V4=10.duration7.sint32-ms",@"token":NSUUID.UUID.UUIDString,
   @"issuedAt":@(consumed.now-.1),@"expiresAt":@(consumed.now+20),@"outgoingSeconds":@200,@"incomingSeconds":@200,
   @"identity":@{@"sessionID":consumed.state[@"sessionID"],@"contextURI":consumed.state[@"contextURI"],@"playbackID":consumed.state[@"playbackID"],
    @"uri":consumed.state[@"uri"],@"uid":consumed.state[@"uid"],@"nextURI":consumed.state[@"nextURI"],@"nextUID":consumed.state[@"nextUID"],@"controlRevision":consumed.state[@"controlRevision"]}};
  consumed.state[@"orderedQueueWitness"]=decodedOrderedWitness(consumed,consumed.state[@"metadata"],consumed.state[@"nextMetadata"],nil);
  __block NSUInteger submits=0;__block NSDictionary*submitted=nil;__block SGAutoDJCurrentRefreshCompletion finish=nil;
  [consumed.runtime setCurrentRecipeRefreshSubmitter:^(NSDictionary*candidate,SGAutoDJCurrentRefreshCompletion completion){
    ++submits;submitted=[candidate copy];finish=[completion copy];
  }];
  [consumed.runtime tick];if(consumed.transport.fetchCalls.count)fetchReplyAt(consumed,0,mixabilityForPair(1,1,consumed.state[@"uri"],consumed.state[@"nextURI"]));
  __block NSUInteger analysis=NSNotFound;waitFor(^BOOL{for(NSUInteger i=0;i<consumed.transport.calls.count;++i)if([consumed.transport.calls[i].method isEqual:@"GetComputedTransitions"]){analysis=i;return YES;}return NO;});
  if(analysis!=NSNotFound)replyAt(consumed,analysis,computedFutureChoice());
  __block NSUInteger publication=NSNotFound;waitFor(^BOOL{for(NSUInteger i=0;i<consumed.transport.calls.count;++i)if([consumed.transport.calls[i].method isEqual:@"UpdateContextTrack"]){publication=i;return YES;}return NO;});
  check(publication!=NSNotFound,"consumed-mode experiment first publishes the ordinary owned A recipe");
  if(publication!=NSNotFound){Call*recipeCall=consumed.transport.calls[publication];NSMutableDictionary*cleanA=cleanUpdate(recipeCall);[cleanA removeObjectForKey:ModeKey];
   replyAt(consumed,publication,contextResult(0,nil));
   consumed.state[@"orderedQueueWitness"]=decodedOrderedWitness(consumed,cleanA,@{@"B-only":@"preserve"},nil);
   [consumed.runtime tick];[consumed.runtime tick];
   waitFor(^BOOL{return submits==1;});
   check(submits==1&&[submitted[@"consumedModeExperiment"]isEqual:@YES]&&
         [submitted[@"metadata"][RecipeKey]isEqual:cleanA[RecipeKey]]&&!submitted[@"metadata"][ModeKey]&&
         !submitted[@"metadata"][TransactionKey]&&submitted[@"nextMetadata"][ModeKey]==nil,
         "explicit arm requires the exact consumed A recipe map and clean absent-mode B witness");
   NSDictionary*accepted=[consumed.state[@"orderedQueueWitness"]copy];NSMutableDictionary*stale=[accepted mutableCopy];stale[@"receivedAt"]=@(consumed.now-2);
   consumed.state[@"orderedQueueWitness"]=[stale copy];NSString*staleError=nil;
   BOOL staleDenied=![consumed.runtime currentRecipeRefreshCandidateWithError:&staleError];
   NSMutableDictionary*wrong=[accepted mutableCopy];NSMutableDictionary*wrongMap=[cleanA mutableCopy];wrongMap[RecipeKey]=@"foreign-recipe";wrong[@"currentMetadata"]=[wrongMap copy];
   consumed.state[@"orderedQueueWitness"]=[wrong copy];NSString*wrongError=nil;
   BOOL wrongDenied=![consumed.runtime currentRecipeRefreshCandidateWithError:&wrongError];
   consumed.state[@"orderedQueueWitness"]=accepted;
   check(staleDenied&&wrongDenied&&submits==1,"stale queue age or wrong owned recipe cannot authorize a second consumed-mode experiment");
   check(consumed.transport.calls.count==publication+1,"no B mode write is admitted before the experiment receipt");
   NSDictionary*identity=@{@"sessionID":consumed.state[@"sessionID"],@"contextURI":consumed.state[@"contextURI"],@"playbackID":consumed.state[@"playbackID"],
     @"uri":consumed.state[@"uri"],@"uid":consumed.state[@"uid"],@"controlRevision":consumed.state[@"controlRevision"]};
   if(finish)finish(@{@"invoked":@YES,@"originalNativeRefreshCompleted":@YES,@"receiptApplied":@YES,@"acceptanceUnknown":@NO,
      @"rendererVerified":@NO,@"retryAllowed":@NO,@"receiptIdentityVerified":@YES,@"nativeReceipt":refreshReceiptForIdentity(identity), @"sessionID":identity[@"sessionID"],@"contextURI":identity[@"contextURI"],
      @"playbackID":identity[@"playbackID"],@"uri":identity[@"uri"],@"uid":identity[@"uid"],@"controlRevision":identity[@"controlRevision"]});
   waitFor(^BOOL{return consumed.transport.calls.count>publication+1;});
   NSUInteger bWrite=NSNotFound;for(NSUInteger i=publication+1;i<consumed.transport.calls.count;++i)if([consumed.transport.calls[i].method isEqual:@"UpdateContextTrack"]){bWrite=i;break;}
   check(bWrite!=NSNotFound,"verified consumed-mode receipt releases B through the ordinary mode lease path");
   if(bWrite!=NSNotFound){NSDictionary*bUpdate=update(consumed.transport.calls[bWrite].payload);check([bUpdate[@"uri"]isEqual:consumed.state[@"nextURI"]]&&[bUpdate[@"metadata"][ModeKey]isEqual:@"auto"],
      "post-receipt mode release targets exact incoming B only");}
   if(bWrite!=NSNotFound){NSString*modeToken=[consumed.runtime valueForKey:@"metadataToken"];
    NSMutableDictionary*ownNonceB=[@{@"B-only":@"preserve",ModeKey:@"auto",TransactionKey:modeToken?:@""} mutableCopy];
    consumed.state[@"orderedQueueWitness"]=decodedOrderedWitness(consumed,cleanA,ownNonceB,nil);[consumed.runtime tick];
    check([[consumed.runtime valueForKey:@"firstPairModeReleasePending"]boolValue]&&[[consumed.runtime valueForKey:@"firstRefreshState"]isEqual:@"first-A-B-releasing-mode"]&&
          consumed.transport.calls.count==bWrite+1,"own B transaction nonce is tolerated only while its exact mode SET is outstanding and never marks ready");
    replyAt(consumed,bWrite,contextResult(0,nil));consumed.state[@"orderedQueueWitness"]=nil;[consumed.runtime tick];
    check([[consumed.runtime valueForKey:@"firstPairModeReleasePending"]boolValue]&&[[consumed.runtime valueForKey:@"firstRefreshState"]isEqual:@"first-A-B-releasing-mode"]&&[consumed.runtime firstPairPrerequisitePriority],
      "B SET ACK invalidation retains the single release operation and admits only fresh read proof");
    consumed.state[@"orderedQueueWitness"]=decodedOrderedWitness(consumed,cleanA,ownNonceB,nil);[consumed.runtime tick];
    check([[consumed.runtime valueForKey:@"firstPairModeReleasePending"]boolValue]&&[[consumed.runtime valueForKey:@"firstRefreshState"]isEqual:@"first-A-B-releasing-mode"],
      "same owned nonce after ACK remains pending until the updater strips it");
    NSMutableDictionary*cleanB=[@{@"B-only":@"preserve",ModeKey:@"auto"} mutableCopy];
    consumed.state[@"orderedQueueWitness"]=decodedOrderedWitness(consumed,cleanA,cleanB,nil);[consumed.runtime tick];
    NSUInteger bSetCount=0;for(Call*call in consumed.transport.calls)if([call.method isEqual:@"UpdateContextTrack"]&&[update(call.payload)[@"uri"]isEqual:consumed.state[@"nextURI"]])++bSetCount;
    check(bSetCount==1&&[[consumed.runtime valueForKey:@"firstRefreshState"]isEqual:@"first-A-B-mode-ready"]&&![[consumed.runtime valueForKey:@"firstPairModeReleasePending"]boolValue],
      "clean exact B auto echo settles consumed-mode release once without retrying the SET");}
   [consumed.runtime tick];check(submits==1,"receipt-bound release path cannot submit the consumed-mode experiment twice");
  }
 }
#endif
 // Reproduce the live state where lookahead has already become active after
 // ownership observation, while the public observation latch still reflects
 // the pre-ACK player projection. A fresh exact native A map must settle that
 // latch before the first-refresh branch can decide whether to return.
 {Fixture*active=automaticFixture();active.state[@"uri"]=FB;active.state[@"uid"]=@"A-uid";active.state[@"nextURI"]=FC;active.state[@"nextUID"]=@"B-uid";active.state[@"position"]=@0;active.state[@"metadata"]=@{ModeKey:@"auto",@"A-only":@"preserve"};active.state[@"nextMetadata"]=@{@"B-only":@"preserve"};
  active.state[@"nativeSourceBounds"]=@{@"proof":@"TRACK_V4=10.duration7.sint32-ms",@"token":NSUUID.UUID.UUIDString,
   @"issuedAt":@(active.now-.1),@"expiresAt":@(active.now+20),@"outgoingSeconds":@200,@"incomingSeconds":@200,
   @"identity":@{@"sessionID":active.state[@"sessionID"],@"contextURI":active.state[@"contextURI"],@"playbackID":active.state[@"playbackID"],
    @"uri":active.state[@"uri"],@"uid":active.state[@"uid"],@"nextURI":active.state[@"nextURI"],@"nextUID":active.state[@"nextUID"],@"controlRevision":active.state[@"controlRevision"]}};
  active.state[@"orderedQueueWitness"]=decodedOrderedWitness(active,active.state[@"metadata"],active.state[@"nextMetadata"],nil);
  __block NSUInteger submits=0;__block NSDictionary*submitted=nil;
  [active.runtime setCurrentRecipeRefreshSubmitter:^(NSDictionary*candidate,SGAutoDJCurrentRefreshCompletion completion){(void)completion;++submits;submitted=[candidate copy];}];
  [active.runtime tick];if(active.transport.fetchCalls.count)fetchReplyAt(active,0,mixabilityForPair(1,1,active.state[@"uri"],active.state[@"nextURI"]));
  __block NSUInteger analysis=NSNotFound;waitFor(^BOOL{for(NSUInteger i=0;i<active.transport.calls.count;++i)if([active.transport.calls[i].method isEqual:@"GetComputedTransitions"]){analysis=i;return YES;}return NO;});
  if(analysis!=NSNotFound)replyAt(active,analysis,computedFutureChoice());
  __block NSUInteger publication=NSNotFound;waitFor(^BOOL{for(NSUInteger i=0;i<active.transport.calls.count;++i)if([active.transport.calls[i].method isEqual:@"UpdateContextTrack"]){publication=i;return YES;}return NO;});
  if(publication!=NSNotFound){NSMutableDictionary*cleanA=cleanUpdate(active.transport.calls[publication]);replyAt(active,publication,contextResult(0,nil));
   active.state[@"orderedQueueWitness"]=decodedOrderedWitness(active,cleanA,@{@"B-only":@"preserve"},nil);
   [active.runtime reconcileOwnership:[active snapshot]];
   check([[active.runtime valueForKey:@"ownedObserved"]boolValue]&&![[active.runtime valueForKey:@"observed"]boolValue],
    "exact A map reconciles owned recipe while the public observation latch is still false");
   [active.runtime tick];
   check([[active.runtime status][@"lookahead"][@"active"]boolValue]&&[[active.runtime status][@"recipeObserved"]boolValue]&&submits==1&&
         [submitted[@"uri"]isEqual:active.state[@"uri"]]&&[submitted[@"nextURI"]isEqual:active.state[@"nextURI"]],
    "natural active-lookahead first A/B settles observation before its refresh gate and submits same A/B once");
  }else check(NO,"active A/B regression receives a native A recipe publication");
 }
 // Stale, rebound, wrong-B, and nonce-bearing native maps cannot authorize
 // first-pair source bounds/current refresh planning.
 for(unsigned invalid=0;invalid<4;++invalid){
  Fixture*blocked=automaticFixture();blocked.state[@"position"]=@0;blocked.state[@"metadata"]=@{@"A-only":@"preserve",ModeKey:@"auto"};blocked.state[@"nextMetadata"]=@{@"B-only":@"preserve"};
  [blocked.runtime setCurrentRecipeRefreshSubmitter:^(NSDictionary*candidate,SGAutoDJCurrentRefreshCompletion completion){(void)candidate;(void)completion;}];
  [blocked.runtime tick];
  NSDictionary*queueB=invalid==3?@{@"B-only":@"preserve",TransactionKey:@"pending"}:@{@"B-only":@"preserve"};
  NSMutableDictionary*witness=[orderedWitnessFromNativeQueue(blocked,queueB,@{@"C-only":@"preserve"},nil)mutableCopy]?:[NSMutableDictionary new];
  if(invalid==0)witness[@"acceptedGeneration"]=@0;
  if(invalid==1){NSMutableArray*binding=[witness[@"boundIdentity"]mutableCopy];if(binding.count>1)binding[1]=@"spotify:album:wrong";witness[@"boundIdentity"]=[binding copy];}
  if(invalid==2){NSMutableArray*rows=[witness[@"nextTracks"]mutableCopy];if(rows.count){NSMutableDictionary*row=[rows[0]mutableCopy];row[@"uid"]=@"wrong-B-uid";rows[0]=row;}witness[@"nextTracks"]=[rows copy];}
  blocked.state[@"orderedQueueWitness"]=[witness copy];fetchReplyAt(blocked,0,mixabilityForPair(1,1,blocked.state[@"uri"],blocked.state[@"nextURI"]));[blocked.runtime tick];
  NSUInteger analysis=NSNotFound;for(NSUInteger i=0;i<blocked.transport.calls.count;++i)if([blocked.transport.calls[i].method isEqual:@"GetComputedTransitions"])analysis=i;
  if(analysis!=NSNotFound){replyAt(blocked,analysis,computedFutureChoice());pump(.01);}
  BOOL published=NO;for(Call*c in blocked.transport.calls)if([c.method isEqual:@"UpdateContextTrack"])published=YES;
  check(!published,"stale, rebound, wrong-B, and nonce-bearing queue maps cannot authorize native publication");
 }

 // A->B is already the current owned transition when the B->C candidate runs.
 // The inherited source bound is separate from B's playhead and rejects a
 // native response that would start C before B's occupied entry has finished.
 {Fixture*g=automaticBEntryGate();NSDictionary*status=g.runtime.futurePairStatus;check(fabs([status[@"earliestAllowedExitSourceSeconds"]doubleValue]-18.)<.001,"B/C runtime candidate inherits A/B end plus one 4-beat solo bar");check(g.transport.calls.count==9&&[g.transport.calls[8].method isEqual:@"GetComputedTransitions"],"B/C reaches native analysis after current A/B promotion");NSUInteger before=g.transport.calls.count;futureRespond(g,g.transport.calls[8],automaticChoiceAtStartA(5000));waitFor(^BOOL{return [g.runtime.futurePairStatus[@"phase"]isEqual:@"failed"]||g.transport.calls.count>before;});NSUInteger bRecipes=0;for(NSUInteger i=0;i<g.transport.calls.count;++i){Call*c=g.transport.calls[i];if([c.method isEqual:@"UpdateContextTrack"]){NSDictionary*u=update(c.payload);if([u[@"uri"]isEqual:FB]&&[u[@"uid"]isEqual:FUB])++bRecipes;}}check(bRecipes==1,"B-to-C plan before occupied B entry ends cannot publish a replacement B recipe");}
 // PREVIOUS is retained independently for cleanup, never made a future prefix.
 {NSMutableData*q=NSMutableData.data;integer(q,1,7);bytes(q,2,provided(OutURI,@"out-uid",@{@"source":@"current"}));bytes(q,3,provided(FB,@"B-uid",@{}));bytes(q,4,provided(OutURI,@"out-uid",@{ModeKey:@"auto",@"canonical":@"previous"}));NSDictionary*d=SGAutoDJOrderedQueueDecode(q,OutURI,@"out-uid",NULL);check(d&&[d[@"nextTracks"]count]==1&&[d[@"previousTracks"]count]==1,"decoder preserves separate NEXT and PREVIOUS projections");check(!d[@"currentMetadata"][ModeKey]&&[d[@"previousTracks"][0][@"metadata"][ModeKey]isEqual:@"auto"],"current consumed mode differs from previous canonical whole map without merge");NSMutableData*bad=[q mutableCopy];bytes(bad,4,provided(OutURI,@"out-uid",@{ModeKey:@"none"}));check(!SGAutoDJOrderedQueueDecode(bad,OutURI,@"out-uid",NULL),"conflicting PREVIOUS duplicates fail closed");bad=[q mutableCopy];bytes(bad,4,provided(FC,@"out-uid",@{}));check(!SGAutoDJOrderedQueueDecode(bad,OutURI,@"out-uid",NULL),"PREVIOUS UID cannot change URI");NSMutableData*seg=NSMutableData.data;integer(seg,1,1);bytes(seg,2,provided(OutURI,@"out-uid",@{}));bytes(seg,4,provided(@"spotify:delimiter",@"boundary",@{}));bytes(seg,4,provided(FB,@"B-uid",@{}));d=SGAutoDJOrderedQueueDecode(seg,OutURI,@"out-uid",NULL);check(d&&[d[@"previousTracks"]count]==2&&![d[@"previousTracks"][1][@"initialSegment"]boolValue],"PREVIOUS delimiter retained and later segment never promoted to initial cleanup prefix");}

 Fixture*f=automaticFixture();
 autoThroughRecipe(f,0,0,@{@"B-only":@"preserve"},@{@"C-only":@"preserve"});
 NSMutableDictionary*bm=cleanUpdate(f.transport.calls[3]);replyAt(f,3,contextResult(0,nil));replyAt(f,4,queueData(f,bm,@{@"C-only":@"preserve"}));NSMutableDictionary*cm=cleanUpdate(f.transport.calls[5]);replyAt(f,5,contextResult(0,nil));replyAt(f,6,queueData(f,bm,cm));
 check([f.runtime.futurePairStatus[@"catalogueReady"]boolValue],"normal master automatically readies B/C without arm");
 check([f.state[@"metadata"]isEqual:@{@"A-only":@"preserve"}],"automatic A playing never mutates A");
 f.state[@"uri"]=FB;f.state[@"uid"]=FUB;f.state[@"metadata"]=bm;f.state[@"playbackID"]=@"actual-B";f.state[@"position"]=@1;
 FB=FC;FUB=FUC;FC=@"spotify:track:0000000000000000000003";FUC=@"D-uid";GIDOffset=1;
 f.state[@"nextURI"]=FB;f.state[@"nextUID"]=FUB;f.state[@"nextMetadata"]=cm;f.state[@"futureIdentities"]=@[@{@"uri":FB,@"uid":FUB},@{@"uri":FC,@"uid":FUC}];
 autoThroughRecipe(f,7,2,cm,@{@"D-only":@"preserve"});
 NSDictionary*write=update(f.transport.calls[10].payload);check([write[@"uri"]isEqual:FB]&&[write[@"uid"]isEqual:FUB],"B current prepares C recipe exact occurrence");check([write[@"metadata"][ModeKey]isEqual:@"auto"],"C recipe preserves already-owned shared C mode");check([f.state[@"metadata"]isEqual:bm],"C/D preparation preserves B complete metadata");
 NSMutableDictionary*cm2=cleanUpdate(f.transport.calls[10]);replyAt(f,10,contextResult(0,nil));replyAt(f,11,queueData(f,cm2,@{@"D-only":@"preserve"}));NSMutableDictionary*dm=cleanUpdate(f.transport.calls[12]);replyAt(f,12,contextResult(0,nil));replyAt(f,13,queueData(f,cm2,dm));
 check([f.runtime.futurePairStatus[@"catalogueReady"]boolValue],"normal repeated C/D catalogue ready");
 check([[f.runtime status][@"lookahead"][@"claims"][@"promotions"]integerValue]==1,"one exact B promotion claim");
 f.state[@"uri"]=FB;f.state[@"uid"]=FUB;f.state[@"metadata"]=cm2;f.state[@"playbackID"]=@"actual-C";f.state[@"position"]=@9;
 FB=FC;FUB=FUC;FC=@"spotify:track:0000000000000000000004";FUC=@"E-uid";GIDOffset=2;f.state[@"nextURI"]=FB;f.state[@"nextUID"]=FUB;f.state[@"nextMetadata"]=dm;f.state[@"futureIdentities"]=@[@{@"uri":FB,@"uid":FUB},@{@"uri":FC,@"uid":FUC}];
 autoThroughRecipe(f,14,4,dm,@{@"E-only":@"preserve"});
 check([[f.runtime status][@"lookahead"][@"current"][@"out"][0]isEqual:f.state[@"uri"]],"natural C promotion retains C/D plan while preparing D/E");check([f.state[@"metadata"]isEqual:cm2],"third future plan leaves real current C map intact");check([[f.runtime status][@"mixingWindow"][@"active"]boolValue],"natural incoming C shows the observed prior B overlap during future D/E work");check(![[f.runtime status][@"mixingWindow"][@"audioRenderVerified"]boolValue],"mixing UI receipt never claims audio rendering proof");
 for(NSDictionary*change in @[@{@"position":@20},@{@"uid":@"different-occurrence"},@{@"controlRevision":@99},@{@"paused":@YES,@"playing":@NO},@{@"enabled":@NO}]){NSMutableDictionary*other=[f.state mutableCopy];[other addEntriesFromDictionary:change];[f.runtime updateMixingPresentation:other];check(![[f.runtime status][@"mixingWindow"][@"active"]boolValue],"mixing indication excludes expired, foreign, controlled, paused and disabled playback");}
 [f.runtime updateMixingPresentation:f.state];check([[f.runtime status][@"mixingWindow"][@"active"]boolValue],"read-only UI verification does not mutate the accepted overlap receipt");
 NSMutableDictionary*dm2=cleanUpdate(f.transport.calls[17]);replyAt(f,17,contextResult(0,nil));replyAt(f,18,queueData(f,dm2,@{@"E-only":@"preserve"}));NSMutableDictionary*em=cleanUpdate(f.transport.calls[19]);replyAt(f,19,contextResult(0,nil));replyAt(f,20,queueData(f,dm2,em));check([f.runtime.futurePairStatus[@"catalogueReady"]boolValue],"three pairs B/C C/D D/E prepared across five songs");
 f.state[@"uri"]=FB;f.state[@"uid"]=FUB;f.state[@"metadata"]=dm2;f.state[@"playbackID"]=@"actual-D";f.state[@"nextURI"]=FC;f.state[@"nextUID"]=FUC;f.state[@"nextMetadata"]=em;f.state[@"futureIdentities"]=@[@{@"uri":FC,@"uid":FUC}];[f.runtime tick];
 NSDictionary*claims=[f.runtime status][@"lookahead"][@"claims"];check([claims[@"promotions"]integerValue]==3&&[claims[@"retiredPairs"]integerValue]==2,"promotion retains two prior overlap debts");check([claims[@"modeTracks"]integerValue]==4&&[claims[@"recipeTracks"]integerValue]==3,"overlap debt protects original four mode and three recipe identities");check(f.transport.calls.count==21,"natural D promotion does not rewrite accepted source");
 // OFF removes all masks, restores every available owned baseline, and preserves unrelated metadata.
 NSMutableDictionary*maps=[@{@"B-uid":bm,@"C-uid":cm2,@"D-uid":dm2,@"E-uid":em}mutableCopy];NSArray*uids=@[@"B-uid",@"C-uid",@"D-uid",@"E-uid"];NSArray*uris=@[@"spotify:track:0000000000000000000001",@"spotify:track:0000000000000000000002",@"spotify:track:0000000000000000000003",@"spotify:track:0000000000000000000004"];
 f.state[@"enabled"]=@NO;NSUInteger offCursor=21;
 for(int loop=0;loop<40;++loop){NSMutableArray*records=[NSMutableArray array];for(NSUInteger i=0;i<uids.count;++i){NSDictionary*m=maps[uids[i]];[records addObject:@{@"sessionID":f.state[@"sessionID"],@"contextURI":f.state[@"contextURI"],@"uri":uris[i],@"uid":uids[i],@"metadata":m,@"canonicalMode":m[ModeKey]?@"auto":@"absent"}];}f.state[@"trackRecords"]=records;f.state[@"metadata"]=@{@"D-only":@"preserve"};f.state[@"nextMetadata"]=@{@"E-only":@"preserve"};f.now+=.1;[f.runtime tick];pump(.005);if(f.transport.calls.count>offCursor){Call*call=f.transport.calls[offCursor++];if([call.method isEqual:@"GetQueue"]){NSMutableData*q=NSMutableData.data;integer(q,1,1);bytes(q,2,provided(f.state[@"uri"],f.state[@"uid"],maps[@"D-uid"]));for(NSUInteger i=0;i<uids.count;++i)if(![uids[i]isEqual:@"D-uid"])bytes(q,[uids[i]isEqual:@"E-uid"]?3:4,provided(uris[i],uids[i],maps[uids[i]]));futureRespond(f,call,q);continue;}check([call.method isEqual:@"UpdateContextTrack"],"OFF performs restoration only");NSDictionary*u=update(call.payload);check([uids containsObject:u[@"uid"]],"OFF cleanup exact owned occurrence");maps[u[@"uid"]]=cleanUpdate(call);f.state[@"metadata"]=maps[@"D-uid"];f.state[@"nextMetadata"]=maps[@"E-uid"];futureRespond(f,call,contextResult(0,nil));}NSDictionary*st=[f.runtime status];if([st[@"modeOwnership"][@"owned"]integerValue]==0&&[st[@"recipeOwnership"][@"owned"]integerValue]==0)break;}
 NSDictionary*off=[f.runtime status];check([off[@"modeOwnership"][@"owned"]integerValue]==0&&[off[@"recipeOwnership"][@"owned"]integerValue]==0,"OFF settles current and retired owned debt from fresh complete records");check([off[@"modeOwnership"][@"restorationProtected"]integerValue]==0&&[off[@"recipeOwnership"][@"restorationProtected"]integerValue]==0,"OFF clears both masks");for(NSString*uid in uids)check(!maps[uid][ModeKey]&&!maps[uid][RecipeKey],"every owned mode and recipe original absence restored");check([maps[@"B-uid"][@"B-only"]isEqual:@"preserve"]&&[maps[@"C-uid"][@"C-only"]isEqual:@"preserve"]&&[maps[@"D-uid"][@"D-only"]isEqual:@"preserve"]&&[maps[@"E-uid"][@"E-only"]isEqual:@"preserve"],"all unrelated whole-map fields retained on OFF");

 // Spotify can project the accepted incoming cue while consuming its control key.
 for(NSString *cue in @[@"0",@"1"]){
  Fixture *g=automaticCurrentBWithProjection(cue,NO);
  BOOL matched=[cue isEqual:@"0"];
  check((g.transport.calls.count==11)==matched,"only the accepted incoming projection can authorize another recipe");
  if(g.transport.calls.count!=11)continue;
  NSDictionary *wire=update(g.transport.calls[10].payload);
  NSMutableDictionary *recipeMap=cleanUpdate(g.transport.calls[10]);
  check([wire[@"uri"]isEqual:FB]&&[wire[@"uid"]isEqual:FUB]&&recipeMap[RecipeKey]&&
        !recipeMap[ModeKey]&&[recipeMap[@"audio.fade_overlap"]isEqual:@"8000"],
        "publish C recipe while preserving its already-projected incoming mode");
  replyAt(g,10,contextResult(0,nil));
  replyAt(g,11,queueData(g,recipeMap,@{@"D-only":@"preserve"}));
  if(g.transport.calls.count<13){check(NO,"recipe-only echo reaches incoming D mode");continue;}
  NSDictionary *d=cleanUpdate(g.transport.calls[12]);
  replyAt(g,12,contextResult(0,nil));replyAt(g,13,queueData(g,recipeMap,d));
  check([g.runtime.futurePairStatus[@"catalogueReady"]boolValue],"C/D is ready after recipe-only C and normal D echoes");
 }
 // A materialized current recipe may clear its input key before the next write echoes.
 for(unsigned scenario=0;scenario<4;++scenario){
  BOOL exact=scenario%2==0;
  BOOL observedFirst=scenario<2;
  Fixture *g=automaticCurrentBWithProjection(@"0",!observedFirst);
  if(g.transport.calls.count!=11){check(NO,"materialized-current fixture needs pending C publication");break;}
  Call *pending=g.transport.calls[10];
  if(observedFirst)[g.runtime reconcileOwnership:[g snapshot]];
  check([[g.runtime valueForKey:@"ownedObserved"]boolValue]==observedFirst,
        "test materialization both before and after the recipe is seen on the current source");
  NSMutableDictionary *current=[g.state[@"metadata"]mutableCopy];
  [current removeObjectForKey:RecipeKey];
  current[ModeKey]=@"auto";
  NSDictionary *plan=g.runtime.status[@"lookahead"][@"current"][@"plan"];
  current[@"audio.fade_out_start_time"]=exact?[plan[@"startAms"]stringValue]:@"1";
  current[@"audio.fade_out_duration"]=[plan[@"durationMs"]stringValue];
  g.state[@"metadata"]=current;
  [g.state removeObjectForKey:@"orderedQueueWitness"];
  [g.runtime reconcileOwnership:[g snapshot]];
  check(pending.counter.cancellations==0,"subscription without a recipe waits for an authoritative promoted row");
  NSDictionary *incoming=observedFirst?g.state[@"nextMetadata"]:@{ModeKey:@"auto"};
  g.state[@"orderedQueueWitness"]=decodedOrderedWitness(g,current,incoming,@{});
  [g.runtime reconcileOwnership:[g snapshot]];
  check((pending.counter.cancellations==0)==exact,
        "only an exact materialized pair preserves the pending next-pair transaction");
 }
 // A rejected future D write releases only C.recipe/D.mode; B/C stays current.
 {Fixture*g=automaticCurrentB();NSDictionary*current=[g.state[@"metadata"]copy];NSMutableDictionary*c=cleanUpdate(g.transport.calls[10]);replyAt(g,10,contextResult(0,nil));replyAt(g,11,queueData(g,c,@{@"D-only":@"preserve"}));NSMutableDictionary*d=cleanUpdate(g.transport.calls[12]);replyAt(g,12,contextResult(1,@"rejected"));
 NSDictionary*look=[g.runtime status][@"lookahead"];check([look[@"current"][@"out"][0]isEqual:g.state[@"uri"]],"candidate rejection retains current B/C plan");check([look[@"claims"][@"modeTracks"]integerValue]==2&&[look[@"claims"][@"recipeTracks"]integerValue]==1,"failed candidate preserves current B and C masks");check([look[@"orphanKeys"]integerValue]==2,"failure releases exactly C recipe and D mode keys");
 NSUInteger cursor=13;for(int loop=0;loop<30&&[[g.runtime status][@"lookahead"][@"orphanKeys"]integerValue];++loop){g.now+=.3;if(loop==0)g.now+=11;[g.runtime tick];pump(.005);if(g.transport.calls.count<=cursor)continue;Call*call=g.transport.calls[cursor++];if([call.method isEqual:@"GetQueue"])futureRespond(g,call,queueData(g,c,d));else{check([call.method isEqual:@"UpdateContextTrack"],"orphan cleanup emits only typed native update");NSDictionary*u=update(call.payload);if([u[@"uri"]isEqual:FB]){c=cleanUpdate(call);check([c[ModeKey]isEqual:@"auto"]&&!c[RecipeKey],"C recipe restore preserves shared C mode");}else{check([u[@"uri"]isEqual:FC],"orphan cleanup only C or D, never current B");d=cleanUpdate(call);check(!d[ModeKey],"D mode restores only owned original absence");}futureRespond(g,call,contextResult(0,nil));}}
 check([[g.runtime status][@"lookahead"][@"orphanKeys"]integerValue]==0,"target-only orphan cleanup settles both keys");check([g.state[@"metadata"]isEqual:current],"failed future cleanup preserves complete current B map");check([[g.runtime status][@"lookahead"][@"claims"][@"modeTracks"]integerValue]==2,"shared C mode stays protected after orphan cleanup");}
 // A failed future recipe that becomes current stays owned while the
 // unrelated following pair gets its native analysis.
 {Fixture *g=automaticCurrentB();
  NSMutableDictionary *c=cleanUpdate(g.transport.calls[10]);
  replyAt(g,10,contextResult(0,nil));
  replyAt(g,11,queueData(g,c,@{@"D-only":@"preserve"}));
  replyAt(g,12,contextResult(1,@"rejected"));
  NSString *orphanUID=FUB;
  g.state[@"uri"]=FB;g.state[@"uid"]=FUB;g.state[@"metadata"]=c;
  g.state[@"playbackID"]=@"orphan-promoted";g.state[@"position"]=@1;
  FB=FC;FUB=FUC;FC=@"spotify:track:0000000000000000000004";FUC=@"E-uid";GIDOffset=2;
  NSDictionary *d=@{@"D-only":@"preserve"},*e=@{@"E-only":@"preserve"};
  g.state[@"nextURI"]=FB;g.state[@"nextUID"]=FUB;g.state[@"nextMetadata"]=d;
  g.state[@"futureIdentities"]=@[@{@"uri":FB,@"uid":FUB},@{@"uri":FC,@"uid":FUC}];
  g.now+=11;[g.runtime tick];pump(.01);
  for(NSUInteger i=13;i<g.transport.calls.count&&i<17;++i){
   Call *call=g.transport.calls[i];
   if(![call.method isEqual:@"GetQueue"])break;
   replyAt(g,i,queueData(g,d,e));g.now+=.3;[g.runtime tick];pump(.01);
  }
  NSDictionary *status=g.runtime.status;
  check([status[@"lookahead"][@"orphanKeys"]unsignedIntegerValue]==1,
        "the newly current orphan retains its cleanup obligation");
  check([g.transport.calls.lastObject.method isEqual:@"GetMixability"] ||
        [g.runtime.futurePairStatus[@"phase"]isEqual:@"mixability"],
        "cleanup of the current orphan does not prevent planning the next pair");
  for(NSUInteger i=13;i<g.transport.calls.count;++i){
   Call *call=g.transport.calls[i];
   if([call.method isEqual:@"UpdateContextTrack"])
    check(![update(call.payload)[@"uid"]isEqual:orphanUID],"no cleanup write targets the orphan while it is current");
  }
  NSDictionary *parked=[[g.runtime valueForKey:@"_autoOrphans"]firstObject];
  check([parked[@"seenAtOrBehindHead"]isEqual:@YES],"the queue head proves which orphan passed into playback");
  g.state[@"uri"]=FB;g.state[@"uid"]=FUB;g.state[@"playbackID"]=@"next-occurrence";
  NSDictionary *later=@{@"currentURI":FB,@"currentUID":FUB,@"nextTracks":@[]};
  [g.runtime automaticRecordQueue:later snapshot:[g snapshot] now:g.now];
  check([g.runtime automaticCleanupTargetIsAtOrBehindHead:parked snapshot:[g snapshot]],
        "dropping old history rows does not eliminate the same occurrence proof");
  NSMutableDictionary *requeued=[later mutableCopy];
  requeued[@"nextTracks"]=@[parked[@"track"]?:@{}];
  [g.runtime automaticRecordQueue:requeued snapshot:[g snapshot] now:g.now];
  check(![g.runtime automaticCleanupTargetIsAtOrBehindHead:parked snapshot:[g snapshot]],
        "a proven old UID reappearing in NEXT is no longer safe to defer");
 }
 // Controls synchronously cancel the one lifetime; stale ACK cannot continue.
 for(unsigned scenario=0;scenario<4;++scenario){Fixture*g=automaticCurrentB();Call*pending=g.transport.calls[10];NSUInteger count=g.transport.calls.count;if(scenario==0){g.state[@"paused"]=@YES;g.state[@"playing"]=@NO;}else if(scenario==1)g.state[@"controlRevision"]=@2;else if(scenario==2)g.state[@"futureIdentities"]=@[];else g.state[@"enabled"]=@NO;[g.runtime invalidate];check(pending.counter.acquisitions==1&&pending.counter.cancellations==1,"pause seek queue off cancel one native pending lifetime");futureRespond(g,pending,contextResult(0,nil));check(g.transport.calls.count==count,"obsolete future ACK cannot publish or enqueue work");check([[g.runtime status][@"lookahead"][@"draining"]boolValue],"control disables new acquisition while retaining drain owner");check(![[g.runtime status][@"mixingWindow"][@"active"]boolValue],"controls clear overlap presentation synchronously");check(g.transactionCancels.count>0,"unknown canceled write retains native nonce ledger alias");}

 // Master OFF must seed the drain from the independent lease ledgers even if
 // the lookahead claim snapshot has already been retired. This reproduces the
 // live first-A/B failure: claim counts are zero while native ownership remains.
 {Fixture*g=automaticCurrentB();SGAutoDJModeLease*modes=[g.runtime valueForKey:@"_modes"];SGAutoDJRecipeLease*recipes=[g.runtime valueForKey:@"_recipes"];
  NSArray*modeIDs=[modes ownedTrackIdentities],*recipeIDs=[recipes ownedTrackIdentities];
  check(modeIDs.count>0&&recipeIDs.count>0,"fixture has independent owned mode and recipe leases before master OFF");
  [g.runtime setValue:[SGAutoDJPairClaims new] forKey:@"_autoClaims"];
  g.state[@"enabled"]=@NO;[g.runtime invalidate];NSDictionary*look=[g.runtime status][@"lookahead"];
  check([look[@"draining"]isEqual:@YES]&&[look[@"orphanKeys"]unsignedIntegerValue]>=modeIDs.count+recipeIDs.count,
        "master OFF drain retains targets from lease ledgers after lookahead claims are empty");
  check([modes ownedTrackIdentities].count==modeIDs.count&&[recipes ownedTrackIdentities].count==recipeIDs.count,
        "seeding the OFF drain does not retire native ownership before fresh cleanup evidence");}

 // Main stays ON after pause: both known-clean and unknown B writes drain through
 // native complete maps, not a source-subscription baseline that can lag them.
 for(unsigned known=0;known<3;++known){Fixture*g=automaticFixture();autoThroughRecipe(g,0,0,@{@"B-only":@"preserve"},@{@"C-only":@"preserve"});NSMutableDictionary*b=cleanUpdate(g.transport.calls[3]),*c=[@{@"C-only":@"preserve"}mutableCopy];NSUInteger cursor=4;Call*obsolete=g.transport.calls[3];if(known==1){replyAt(g,3,contextResult(0,nil));replyAt(g,4,queueData(g,b,c));c=cleanUpdate(g.transport.calls[5]);replyAt(g,5,contextResult(0,nil));replyAt(g,6,queueData(g,b,c));cursor=7;}else if(known==2){b=[@{@"B-only":@"preserve"}mutableCopy];}
 g.state[@"playing"]=@NO;g.state[@"paused"]=@YES;[g.runtime invalidate];NSUInteger settled=g.transactionCompletes.count;
 check([[g.runtime status][@"lookahead"][@"draining"]boolValue],"ON pause retains dedicated draining state");check([[g.runtime status][@"recipeOwnership"][@"owned"]integerValue]>0,"ON pause retains recipe baseline before native proof");
 if(known!=1){futureRespond(g,obsolete,contextResult(0,nil));check(g.transactionCompletes.count==settled,"obsolete ACK never completes cancelled transaction");}
 for(int loop=0;loop<45&&[[g.runtime status][@"lookahead"][@"draining"]boolValue];++loop){g.now+=.25;[g.runtime tick];pump(.002);if(g.transport.calls.count<=cursor)continue;Call*call=g.transport.calls[cursor++];if([call.method isEqual:@"GetQueue"])futureRespond(g,call,queueData(g,b,c));else{check([call.method isEqual:@"UpdateContextTrack"],"ON drain cannot analyze or acquire");NSDictionary*u=update(call.payload);if([u[@"uid"]isEqual:FUB])b=cleanUpdate(call);else{check([u[@"uid"]isEqual:FUC],"ON drain only cancels its exact future targets");c=cleanUpdate(call);}futureRespond(g,call,contextResult(0,nil));}}
 NSDictionary*st=[g.runtime status];check(![st[@"lookahead"][@"draining"]boolValue]&&[st[@"modeOwnership"][@"owned"]integerValue]==0&&[st[@"recipeOwnership"][@"owned"]integerValue]==0,"ON pause drains known clean or unknown metadata fully");check(!b[RecipeKey]&&!b[ModeKey]&&!c[ModeKey],"cancelled future native metadata restores original absences while master remains ON");check([g.state[@"enabled"]isEqual:@YES]&&[g.state[@"metadata"]isEqual:@{@"A-only":@"preserve"}],"ON drain preserves master and real A complete map");
 if(known==1){NSUInteger resumed=g.transport.calls.count;g.state[@"playing"]=@YES;g.state[@"paused"]=@NO;g.state[@"position"]=@1;g.now+=.1;[g.runtime tick];pump(.002);check(g.transport.calls.count==resumed+1&&[g.transport.calls[resumed].method isEqual:@"GetQueue"],"normal Resume after complete drain admits a fresh native queue for the same occurrence");check([[g.runtime status][@"lookahead"][@"active"]boolValue],"resume restarts automatic future preparation without diagnostic arming");}
 }
 // A promoted CURRENT can retain generated auto in its source projection after
 // a successful restore ACK. Its absence is unknowable until an exact later
 // canonical record appears; repeated identical writes would exhaust aliases.
 {Fixture*g=automaticFixture();autoThroughRecipe(g,0,0,@{@"B-only":@"preserve"},@{@"C-only":@"preserve"});
  NSMutableDictionary*b=cleanUpdate(g.transport.calls[3]);replyAt(g,3,contextResult(0,nil));replyAt(g,4,queueData(g,b,@{@"C-only":@"preserve"}));
  NSMutableDictionary*c=cleanUpdate(g.transport.calls[5]);replyAt(g,5,contextResult(0,nil));replyAt(g,6,queueData(g,b,c));
  g.state[@"uri"]=FB;g.state[@"uid"]=@"B-uid";g.state[@"metadata"]=b;g.state[@"playbackID"]=@"promoted-B";g.state[@"position"]=@1;
  g.state[@"nextURI"]=FC;g.state[@"nextUID"]=@"C-uid";g.state[@"nextMetadata"]=c;[g.runtime tick];
  g.state[@"enabled"]=@NO;[g.runtime invalidate];g.state[@"enabled"]=@YES;NSUInteger cursor=g.transport.calls.count;NSUInteger bModeWrites=0;BOOL departed=NO;double firstModeAt=NAN;
  for(int loop=0;loop<450;++loop){g.now+=.5;[g.runtime tick];pump(.002);if(g.transport.calls.count<=cursor)continue;Call*call=g.transport.calls[cursor++];
   if([call.method isEqual:@"GetQueue"]){futureRespond(g,call,automaticDrainQueue(g,b,c,departed));continue;}
   check([call.method isEqual:@"UpdateContextTrack"],"stale-current drain only performs native cleanup");NSDictionary*u=update(call.payload);NSString*uid=u[@"uid"];
   if([uid isEqual:@"B-uid"]){if(!u[@"metadata"][ModeKey]){++bModeWrites;if(!isfinite(firstModeAt))firstModeAt=g.now;if(departed)b=cleanUpdate(call);else {NSMutableDictionary*stale=[b mutableCopy];stale[TransactionKey]=u[@"metadata"][TransactionKey];b=stale;g.state[@"metadata"]=b;}}else {b=cleanUpdate(call);g.state[@"metadata"]=b;}}
   else if([uid isEqual:@"C-uid"])c=cleanUpdate(call);else check(NO,"drain writes only exact B/C leases");
   futureRespond(g,call,contextResult(0,nil));
  }
  NSDictionary*waiting=[g.runtime status];check(isfinite(firstModeAt)&&g.now-firstModeAt>8*9&&bModeWrites==1,"stale CURRENT auto cannot allocate eight identical restore aliases across nine deadlines");
  check([waiting[@"lookahead"][@"draining"]boolValue]&&[waiting[@"modeOwnership"][@"owned"]integerValue]>0&&g.transactionCancels.count>0,"inconclusive current restoration retains lease and unresolved transaction");
  NSArray *gate=[g.runtime valueForKey:@"lastCleanupGate"];
  NSDictionary *expected=@{@"role":@"current",@"lease":@"mode",@"restore":@"pending-confirmation",@"record":@"unchanged"};
  check([gate.firstObject isEqual:@"queue-edit-awaiting-cleanup-echo"] && [gate.lastObject containsObject:expected],
        "unchanged promoted mode is reported as a current-track pending confirmation");
  NSString*unresolved=g.transactionCancels.lastObject;
  departed=YES;NSMutableDictionary*cleanB=[b mutableCopy];[cleanB removeObjectForKey:ModeKey];[cleanB removeObjectForKey:TransactionKey];b=cleanB;
  g.state[@"uri"]=FC;g.state[@"uid"]=@"C-uid";g.state[@"metadata"]=c;g.state[@"playbackID"]=@"actual-C";g.state[@"nextURI"]=@"spotify:track:0000000000000000000003";g.state[@"nextUID"]=@"D-uid";g.state[@"nextMetadata"]=@{@"D-only":@"preserve"};
  for(int loop=0;loop<60&&[[g.runtime status][@"lookahead"][@"draining"]boolValue];++loop){g.now+=.4;[g.runtime tick];pump(.002);if(g.transport.calls.count<=cursor)continue;Call*call=g.transport.calls[cursor++];
   if([call.method isEqual:@"GetQueue"]){futureRespond(g,call,automaticDrainQueue(g,b,c,departed));continue;}
   NSDictionary*u=update(call.payload);check([u[@"uid"]isEqual:@"B-uid"],"changed exact PREVIOUS evidence permits B verification restore");++bModeWrites;b=cleanUpdate(call);futureRespond(g,call,contextResult(0,nil));
  }
  check(bModeWrites==2&&[[g.runtime status][@"modeOwnership"][@"owned"]integerValue]==0,"exact clean PREVIOUS echo settles after one verification ACK");
  check(unresolved.length&&![g.transactionCompletes containsObject:unresolved],"later clean echo does not retire the earlier unknown nonce alias");
 }
#if SG_DRIVER
 // An UpdateContext ACK with no fresh exact CURRENT recipe echo must remain
 // blocked before C0, while retaining why the post-ACK ordered read was unusable.
 {Fixture*e=automaticFixture();NSDictionary*s=[e snapshot];NSArray*binding=firstPairBinding(s);
  [e.runtime setValue:@YES forKey:@"autoActive"];
  [e.runtime setValue:@YES forKey:@"acknowledged"];
  [e.runtime setValue:@YES forKey:@"ownedObserved"];
  [e.runtime setValue:@"owned-A-recipe" forKey:@"ownedRecipe"];
  [e.runtime setValue:binding[0] forKey:@"ownedOccurrence"];
  [e.runtime setValue:binding forKey:@"firstRefreshBinding"];
  [e.runtime setValue:@"preparing-first-A-B" forKey:@"firstRefreshState"];
  [e.runtime setValue:@{ @"out":@[s[@"uri"],s[@"uid"]],@"in":@[s[@"nextURI"],s[@"nextUID"]] } forKey:@"autoCurrent"];
  e.state[@"orderedQueueReadStatus"]=@{@"pending":@NO,@"fresh":@NO,@"generation":@4,
    @"acceptedGeneration":@0,@"requests":@2,@"timeouts":@1,@"rejections":@1,
    @"cancellations":@1,@"reason":@"decode-failed",@"retryAt":@(e.now+10)};
  __block NSUInteger submits=0;[e.runtime setCurrentRecipeRefreshSubmitter:^(NSDictionary*candidate,SGAutoDJCurrentRefreshCompletion completion){(void)candidate;(void)completion;++submits;}];
  [e.runtime automaticTick:[e snapshot] now:e.now];
  NSDictionary*evidence=[e.runtime status][@"firstRefreshEvidence"][@"post-ack-ordered-read"];
  check([evidence isKindOfClass:NSDictionary.class]&&![evidence[@"orderedMapFresh"]boolValue]&&
    ![evidence[@"recipeMatchesOwned"]boolValue]&&[evidence[@"orderedRead"][@"reason"]isEqual:@"decode-failed"]&&
    [evidence[@"orderedRead"][@"rejections"]unsignedIntegerValue]==1,
    "first-refresh evidence retains why the exact post-ACK ordered map is unavailable");
  check(submits==0&&![ [e.runtime status][@"firstRefreshEvidence"] objectForKey:@"core-admission-result"],
    "missing post-ACK recipe echo remains fail-closed before current-controller refresh");
 }
 testFirstRefreshReadAttemptOutcomes();
#endif
#if SG_DRIVER
 testAutoplayPreAdmissionSourceMismatchRetryPolicy();
#endif
 printf("Automatic runtime: %u checks, %u failures\n",checks,failures);return failures?1:0;
}}
