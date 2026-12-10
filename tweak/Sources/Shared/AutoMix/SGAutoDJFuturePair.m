#import "../../Core/SGAutoDJContextPolicy.h"
#import "SGAutoDJFuturePair.h"
#import "SGAutoDJOrderedQueue.h"
#include <math.h>
#include <string.h>
static NSString *const Mode=@"automix.mode",*const Recipe=@"automix.auto_transition_recipe",*const Nonce=@"vitrine.autodj.transaction";
static BOOL Str(id x,NSUInteger cap,BOOL empty){if(![x isKindOfClass:NSString.class]||[x length]>cap||(!empty&&![x length]))return NO;NSData*d=[x dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];return d&&d.length<=cap&&!memchr(d.bytes,0,d.length);}
static BOOL Number(id x){return [x isKindOfClass:NSNumber.class]&&CFGetTypeID((__bridge CFTypeRef)x)!=CFBooleanGetTypeID()&&isfinite([x doubleValue]);}
static BOOL URI(id x){if(!Str(x,36,NO)||[x length]!=36||![x hasPrefix:@"spotify:track:"])return NO;for(NSUInteger i=14;i<36;++i){unichar c=[x characterAtIndex:i];if(!((c>='a'&&c<='z')||(c>='A'&&c<='Z')||(c>='0'&&c<='9')))return NO;}return YES;}
static NSArray *Identity(id x){if(![x isKindOfClass:NSDictionary.class]||!URI(x[@"uri"])||!Str(x[@"uid"],1024,NO))return nil;return @[x[@"uri"],x[@"uid"]];}
@implementation SGAutoDJEntryConstraint {
 NSString *_incomingCueMs;
 NSString *_incomingOverlapMs;
}
- (instancetype)initWithPlan:(NSDictionary*)plan pairID:(NSString*)pairID sessionID:(NSString*)sessionID contextURI:(NSString*)contextURI controlRevision:(uint64_t)controlRevision outgoingIdentity:(NSArray<NSString*>*)outgoingIdentity incomingIdentity:(NSArray<NSString*>*)incomingIdentity {
 if(![plan isKindOfClass:NSDictionary.class]||!Str(pairID,128,NO)||!Str(sessionID,1024,NO)||!Str(contextURI,1024,NO)||!controlRevision||
    ![outgoingIdentity isKindOfClass:NSArray.class]||outgoingIdentity.count!=2||!URI(outgoingIdentity[0])||!Str(outgoingIdentity[1],1024,NO)||
    ![incomingIdentity isKindOfClass:NSArray.class]||incomingIdentity.count!=2||!URI(incomingIdentity[0])||!Str(incomingIdentity[1],1024,NO)||
    [outgoingIdentity[1] isEqual:incomingIdentity[1]]||!Str(plan[@"recipe"],65536,NO))return nil;
 for(NSString*k in @[@"startAms",@"startBms",@"durationMs",@"speedA",@"speedB"])if(!Number(plan[k]))return nil;
 id beat=plan[@"isBeatmatched"];
 if(![beat isKindOfClass:NSNumber.class]||CFGetTypeID((__bridge CFTypeRef)beat)!=CFBooleanGetTypeID())return nil;
 double startB=[plan[@"startBms"]doubleValue]/1000.,duration=[plan[@"durationMs"]doubleValue]/1000.,sa=[plan[@"speedA"]doubleValue],sb=[plan[@"speedB"]doubleValue];
 if(startB<0||duration<=0||sa<.5||sa>2||sb<.5||sb>2)return nil;
 BOOL beatmatched=[beat boolValue];double end=startB+duration*(beatmatched?sb/sa:1.);
 if(!isfinite(end))return nil;
 double solo=2.;id bpm=plan[@"bpmB"];
 if(Number(bpm)&&[bpm doubleValue]>=30&&[bpm doubleValue]<=300)solo=240./[bpm doubleValue];
 if(!isfinite(solo)||solo<=0||!isfinite(end+solo))return nil;
 if((self=[super init])){_pairID=[pairID copy];_sessionID=[sessionID copy];_contextURI=[contextURI copy];_controlRevision=controlRevision;_outgoingIdentity=[outgoingIdentity copy];_incomingIdentity=[incomingIdentity copy];_incomingEndSourceSeconds=end;_minimumSoloSeconds=solo;_earliestExitSourceSeconds=end+solo;_recipe=[plan[@"recipe"]copy];
  _incomingCueMs=[plan[@"startBms"] stringValue];
  _incomingOverlapMs=[plan[@"durationMs"] stringValue];
 }
 return self;
}
- (BOOL)matchesIncomingProjection:(NSDictionary *)metadata {
 SGAutoDJContextKind kind=SGAutoDJContextKindForURI(_contextURI);
 return [metadata isKindOfClass:NSDictionary.class]&&
     SGAutoDJContextIsCatalogue(kind)&&
     !metadata[Mode] && !metadata[Nonce] &&
     [metadata[@"audio.automix_mode"]isEqual:@"auto"] &&
     [metadata[@"automix.transition_uri"]isEqual:@"spotify:core-auto-transition"] &&
     [metadata[@"audio.fade_in_start_time"]isEqual:_incomingCueMs] &&
     [metadata[@"audio.fade_overlap"]isEqual:_incomingOverlapMs];
}
@end
static NSArray *Scope(NSDictionary*s){if(![s isKindOfClass:NSDictionary.class]||!Identity(s))return nil;NSMutableArray*a=[NSMutableArray array];for(NSString*k in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid"]){if(!Str(s[k],1024,NO))return nil;[a addObject:[s[k] copy]];}id r=s[@"controlRevision"];if(!Number(r)||!strchr("cCsSiIlLqQ",[r objCType][0])||[r doubleValue]<0)return nil;[a addObject:[r copy]];return a;}
static NSDictionary *InheritedParentContextProof(NSDictionary *s) {
 id raw=s[@"inheritedParentContextProof"];
 if(![raw isKindOfClass:NSDictionary.class])return nil;
 NSDictionary *proof=raw;
 NSDictionary *metadata=[proof[@"parentContextMetadata"] isKindOfClass:NSDictionary.class]?proof[@"parentContextMetadata"]:nil;
 NSString *owner=proof[@"owner"];
 NSArray *scope=Scope(s);
 if(!scope||![proof[@"schema"] isEqual:@"vitrine.autodj.inherited-context-auto-queue.v1"]||
    !Str(owner,1024,NO)||![proof[@"boundIdentity"] isEqual:scope]||!metadata||
    ![metadata[@"automix.mode"] isEqual:@"auto"]||
    ![metadata[@"automix.mode_on_tracks"] isEqual:@"true"]||
    ![metadata[@"automix.queue"] isEqual:@"true"]||
    ![metadata[@"automix.autoplay"] isEqual:@"true"]||
    ![metadata[@"vitrine.autodj.initial-mode-owner"] isEqual:owner])return nil;
 return [proof copy];
}
static BOOL DecimalQueueRevision(id value) {
 if(![value isKindOfClass:NSString.class]||![value length]||[value length]>20)return NO;
 for(NSUInteger i=0;i<[value length];++i){unichar c=[value characterAtIndex:i];if(c<'0'||c>'9')return NO;}
 return YES;
}
static NSDictionary *PromotedManualCurrentProof(NSDictionary *s, NSArray *next,
    double now, NSString **error) {
 NSDictionary *proof=[s[@"promotedManualCurrentProof"] isKindOfClass:NSDictionary.class]?
     s[@"promotedManualCurrentProof"]:nil;
 NSDictionary *queue=[proof[@"queueWitness"] isKindOfClass:NSDictionary.class]?proof[@"queueWitness"]:nil;
 NSDictionary *snapshot=[proof[@"snapshot"] isKindOfClass:NSDictionary.class]?proof[@"snapshot"]:nil;
 NSDictionary *provenance=[proof[@"provenance"] isKindOfClass:NSDictionary.class]?proof[@"provenance"]:nil;
 NSDictionary *supplied=[proof[@"admission"] isKindOfClass:NSDictionary.class]?proof[@"admission"]:nil;
 NSDictionary *runtimeProof=[proof[@"naturalPromotionProof"] isKindOfClass:NSDictionary.class]?proof[@"naturalPromotionProof"]:nil;
 NSDictionary *promotion=[provenance[@"naturalPromotion"] isKindOfClass:NSDictionary.class]?provenance[@"naturalPromotion"]:nil;
 NSDictionary *priorSnapshot=[provenance[@"priorSnapshot"] isKindOfClass:NSDictionary.class]?provenance[@"priorSnapshot"]:nil;
 NSDictionary *priorAdmission=[provenance[@"priorPairAdmission"] isKindOfClass:NSDictionary.class]?provenance[@"priorPairAdmission"]:nil;
 NSDictionary *echo=[runtimeProof[@"priorRecipeEcho"] isKindOfClass:NSDictionary.class]?runtimeProof[@"priorRecipeEcho"]:nil;
 NSDictionary *parentProof=InheritedParentContextProof(s);
 NSArray *binding=Scope(s);
 if(!proof||!queue||!snapshot||!provenance||!supplied||!binding||!parentProof||
    ![proof[@"parentContextOwner"] isEqual:parentProof[@"owner"]]||
    ![proof[@"parentContextMetadata"] isEqual:parentProof[@"parentContextMetadata"]]||
    ![runtimeProof[@"schema"] isEqual:@"vitrine.autodj.manual-queue-natural-promotion.v1"]||
    ![runtimeProof[@"observed"] isEqual:@YES]||![runtimeProof[@"typedControlInvalidated"] isEqual:@NO]||
    ![runtimeProof[@"evidenceSource"] isEqual:@"runtime-sequential-playback-observation"]||
    ![runtimeProof[@"rendererVerified"] isEqual:@NO]||![runtimeProof[@"nativeConsumptionVerified"] isEqual:@NO]||
    ![runtimeProof[@"parentContextOwner"] isEqual:parentProof[@"owner"]]||
    ![runtimeProof[@"parentContextMetadata"] isEqual:parentProof[@"parentContextMetadata"]]||
    ![runtimeProof[@"pairAdmission"] isEqual:supplied]||
    ![runtimeProof[@"naturalPromotion"] isEqual:promotion]||
    ![runtimeProof[@"sessionID"] isEqual:s[@"sessionID"]]||
    ![runtimeProof[@"contextURI"] isEqual:s[@"contextURI"]]||
    ![runtimeProof[@"controlRevision"] isEqual:s[@"controlRevision"]]||
    ![runtimeProof[@"fromPlaybackID"] isEqual:priorSnapshot[@"playbackID"]]||
    ![runtimeProof[@"toPlaybackID"] isEqual:s[@"playbackID"]]||
    ![runtimeProof[@"outgoingIdentity"] isEqual:@[priorSnapshot[@"uri"]?:@"",priorSnapshot[@"uid"]?:@""]]||
    ![runtimeProof[@"incomingIdentity"] isEqual:@[s[@"uri"],s[@"uid"]]]||
    ![runtimeProof[@"nextIdentity"] isEqual:next]||
    !Number(runtimeProof[@"futurePairGeneration"])||
    !strchr("cCsSiIlLqQ",[runtimeProof[@"futurePairGeneration"] objCType][0])||
    [runtimeProof[@"futurePairGeneration"] unsignedLongLongValue]==0||
    (strchr("csilq",[runtimeProof[@"futurePairGeneration"] objCType][0])&&
     [runtimeProof[@"futurePairGeneration"] longLongValue]<0)||
    ![promotion[@"kind"] isEqual:@"natural-next-to-current-v1"]||
    ![promotion[@"fromPlaybackID"] isEqual:priorSnapshot[@"playbackID"]]||
    ![promotion[@"toPlaybackID"] isEqual:s[@"playbackID"]]||
    ![promotion[@"sessionID"] isEqual:s[@"sessionID"]]||
    ![promotion[@"contextURI"] isEqual:s[@"contextURI"]]||
    ![promotion[@"controlRevision"] isEqual:s[@"controlRevision"]]||
    ![promotion[@"outgoingURI"] isEqual:priorSnapshot[@"uri"]]||
    ![promotion[@"outgoingUID"] isEqual:priorSnapshot[@"uid"]]||
    ![promotion[@"promotedURI"] isEqual:s[@"uri"]]||
    ![promotion[@"promotedUID"] isEqual:s[@"uid"]]||
    !DecimalQueueRevision(queue[@"queueRevision"])||
    !DecimalQueueRevision(priorAdmission[@"queueRevision"])||
    (!([priorAdmission[@"providerPolicy"] isEqual:@"manual-queue-preview"]||
       [priorAdmission[@"providerPolicy"] isEqual:@"manual-next-to-current-promotion-v1"]))||
    ![priorAdmission[@"allowed"] isEqual:@YES]||
    ![echo[@"echoed"] isEqual:@YES]||![echo[@"targetOpaqueFieldsVerified"] isEqual:@YES]||
    ![echo[@"targetRole"] isEqual:@"next"]||![echo[@"targetRawIndex"] isEqual:@0]||
    ![echo[@"targetIdentity"] isEqual:@[snapshot[@"uri"]?:@"",snapshot[@"uid"]?:@""]]||
    !DecimalQueueRevision(echo[@"priorRevision"])||!DecimalQueueRevision(echo[@"queueRevision"])||
    !DecimalQueueRevision(runtimeProof[@"recipeWriteRevision"])||
    ![runtimeProof[@"recipeWriteRevision"] isEqual:echo[@"priorRevision"]]||
    ![runtimeProof[@"recipeTargetIdentity"] isEqual:@[snapshot[@"uri"]?:@"",snapshot[@"uid"]?:@""]]||
    ![snapshot[@"sessionID"] isEqual:s[@"sessionID"]]||
    ![snapshot[@"contextURI"] isEqual:s[@"contextURI"]]||
    ![snapshot[@"playbackID"] isEqual:s[@"playbackID"]]||
    ![snapshot[@"uri"] isEqual:s[@"uri"]]||![snapshot[@"uid"] isEqual:s[@"uid"]]||
    ![snapshot[@"controlRevision"] isEqual:s[@"controlRevision"]]||
    ![snapshot[@"nextURI"] isEqual:next[0]]||![snapshot[@"nextUID"] isEqual:next[1]]) {
  if(error)*error=@"Promoted manual-current proof does not bind this exact B/C scope";
  return nil;
 }
 NSDictionary *checked=SGAutoDJOrderedPromotedManualPairAdmission(queue,snapshot,now,provenance);
 if(![checked[@"allowed"] isEqual:@YES]||![checked isEqual:supplied]||
    ![checked[@"boundIdentity"] isEqual:binding]||
    ![checked[@"outgoingIdentity"] isEqual:@[s[@"uri"],s[@"uid"]]]||
    ![checked[@"incomingIdentity"] isEqual:next]||
    ![checked[@"providerPolicy"] isEqual:@"manual-next-to-current-promotion-v1"]) {
  if(error)*error=@"Promoted manual-current typed admission or sidecar mismatch";
  return nil;
 }
 return [proof copy];
}
static NSArray *DeadlineBinding(NSDictionary*s){
 if(![s isKindOfClass:NSDictionary.class]||!Number(s[@"sourceDeadlineSeconds"])||
    ![s[@"sourceDeadlineBinding"]isKindOfClass:NSArray.class]||[s[@"sourceDeadlineBinding"]count]!=6)return nil;
 NSArray*b=s[@"sourceDeadlineBinding"];
 for(id x in b)if(!Str(x,1024,NO))return nil;
 NSArray*expected=@[s[@"sessionID"]?:@"",s[@"contextURI"]?:@"",s[@"playbackID"]?:@"",s[@"uri"]?:@"",s[@"uid"]?:@"",[s[@"controlRevision"] description]?:@""];
 if(![b isEqual:expected])return nil;
 return [b copy];
}
static BOOL Eligible(NSDictionary*s){return [s[@"enabled"] isEqual:@YES]&&[s[@"local"] isEqual:@YES]&&[s[@"playing"] isEqual:@YES]&&[s[@"contextOptedIn"] isEqual:@YES]&&Number(s[@"position"])&&[s[@"position"] doubleValue]>=0;}
static BOOL Map(id m,NSUInteger *bytes){if(![m isKindOfClass:NSDictionary.class]||[m count]>4096)return NO;for(id k in m){id v=m[k];if(!Str(k,4096,YES)||!Str(v,65536,YES))return NO;NSUInteger n=[k lengthOfBytesUsingEncoding:NSUTF8StringEncoding]+[v lengthOfBytesUsingEncoding:NSUTF8StringEncoding];if(n>2*1024*1024-*bytes)return NO;*bytes+=n;}return YES;}
static BOOL Veto(NSDictionary*m){if(m[Nonce]||(m[Mode]&&![m[Mode] isEqual:@"auto"]))return YES;for(NSString*k in m)if(([k hasPrefix:@"automix.mode"]&&![k isEqual:Mode])||[k isEqual:@"fade_in_mode"]||[k isEqual:@"fade_out_mode"]||[k hasSuffix:@".fade_in_mode"]||[k hasSuffix:@".fade_out_mode"])return YES;return NO;}
static BOOL InheritedCurrentMapSafe(NSDictionary *m) {
 if(![m isKindOfClass:NSDictionary.class]||m[Nonce]||
    (m[Mode]&&![m[Mode] isEqual:@"auto"])||
    (m[@"automix.mode_on_tracks"]&&![m[@"automix.mode_on_tracks"] isEqual:@"true"]))return NO;
 for(NSString *k in m)if((([k hasPrefix:@"automix.mode"]&&![k isEqual:Mode]&&![k isEqual:@"automix.mode_on_tracks"]))||
     [k isEqual:@"fade_in_mode"]||[k isEqual:@"fade_out_mode"]||
     [k hasSuffix:@".fade_in_mode"]||[k hasSuffix:@".fade_out_mode"])return NO;
 return YES;
}
static BOOL UniqueQueueOccurrence(NSDictionary *queue, NSArray *target) {
 NSUInteger hits=0;NSMutableDictionary *uriByUID=[NSMutableDictionary dictionary];
 NSArray *rows=[queue[@"nextTracks"] isKindOfClass:NSArray.class]?queue[@"nextTracks"]:@[];
 NSArray *previous=[queue[@"previousTracks"] isKindOfClass:NSArray.class]?queue[@"previousTracks"]:@[];
 NSArray *all=[@[ @{ @"uri":queue[@"currentURI"]?:@"", @"uid":queue[@"currentUID"]?:@"" } ] arrayByAddingObjectsFromArray:[rows arrayByAddingObjectsFromArray:previous]];
 for(NSDictionary *row in all){
  NSArray *identity=Identity(row);if(!identity)continue;
  NSString *priorURI=uriByUID[identity[1]];
  if(priorURI&&![priorURI isEqual:identity[0]])return NO;
  uriByUID[identity[1]]=identity[0];
  if([identity isEqual:target])++hits;
 }
 return hits==1;
}

static NSDictionary *FutureEchoRecipeMap(NSDictionary *map, NSDictionary *queue,
                                           NSDictionary *baseline, NSString *seedIteration) {
 NSDictionary *echo=[queue[@"mutationEcho"]isKindOfClass:NSDictionary.class]?queue[@"mutationEcho"]:nil;
 NSArray *derived=echo[@"materializedFilterKeys"];
 if(![echo[@"echoed"]isEqual:@YES]||![echo[@"targetOpaqueFieldsVerified"]isEqual:@YES])return map;
 BOOL filterAdded=[derived isEqual:@[@"audio.fade_out_filter_cutoff_curves",@"audio.fade_out_filter_resonance_curves"]];
 BOOL seedFadeReplaced=seedIteration&&[derived isEqual:@[@"audio.fade_out_filter_cutoff_curves",
     @"audio.fade_out_start_time",@"audio.fade_out_duration",@"audio.fade_out_curves",@"audio.fade_out_eq_low_gain_curves"]];
 if(!filterAdded&&!seedFadeReplaced)return map;
 NSMutableDictionary *normalized=[map mutableCopy];
 for(NSString *key in derived)normalized[key]=baseline[key];
 return normalized;
}
@implementation SGAutoDJFuturePair {
 NSArray *_scope,*_b,*_c,*_deadlineBinding;NSDictionary *_bMap,*_cMap,*_bBaseline,*_cBaseline,*_plan,*_bounds,*_action,*_manualContextProof,*_promotedManualCurrentProof;SGAutoDJEntryConstraint *_entryConstraint;NSString *_manualSeedReturnIteration,*_manualCatalogueReturnIteration;BOOL _manualStationReturn,_hasEntryConstraint,_manualTrackQueuePair,_autoplaySetQueue,_autoplayQueuePair;double _sourceDeadline;
 NSString *_stage,*_detail,*_revision,*_recipeWriteRevision; NSDictionary *_recipeEchoEvidence; NSNumber *_blend;NSUInteger _generation,_requestID,_emittedUpdates,_emittedQueueRecipes,_acceptedQueues; NSNumber *_lastQueueEpoch;
 double _deadline,_queueAt,_retryAt,_startedAt,_queueRequestAt;BOOL _cleanup,_ready,_adopted,_recommendationPair,_preserveIncomingModeAbsence;
}
- (instancetype)init{if((self=[super init]))_stage=@"idle";return self;}
- (void)fail:(NSString*)why{_stage=@"failed";_detail=[why copy];_action=nil;_ready=NO;++_generation;}
- (BOOL)beginWithSupervisor:(NSDictionary*)s exclusiveAdmission:(BOOL)exclusive now:(double)now error:(NSString**)error{
 if(error)*error=nil;if(_scope||!exclusive||!isfinite(now)||!Eligible(s)||!Scope(s)||!Number(s[@"blendSeconds"])||[s[@"blendSeconds"]doubleValue]<=0||SGAutoDJContextKindForURI(s[@"contextURI"])==SGAutoDJContextUnsupported){if(error)*error=@"Real playing album/playlist/track supervisor and exclusive transport required";return NO;}
#if SG_DRIVER
 _autoplaySetQueue=[s[@"diagnosticAutoplaySetQueue"]isEqual:@YES];
#endif
 id rawManualProof=s[@"inheritedParentContextProof"];
 NSDictionary *manualProof=nil;
 NSDictionary *promotedCurrentProof=nil;
 manualProof=rawManualProof?InheritedParentContextProof(s):nil;
 if(rawManualProof&&!manualProof){if(error)*error=@"Inherited context proof is malformed or out of scope";return NO;}
 id rawPromotedProof=s[@"promotedManualCurrentProof"];
 NSArray *deadlineBinding=DeadlineBinding(s);double deadline=[s[@"sourceDeadlineSeconds"]doubleValue];
 if(!deadlineBinding||!isfinite(deadline)||deadline<=0||[s[@"position"]doubleValue]>=deadline){if(error)*error=@"Verified current-source deadline is unavailable or already passed";return NO;}
 id f=s[@"futureIdentities"];NSArray*b=[f isKindOfClass:NSArray.class]&&[f count]>=2?Identity(f[0]):nil,*c=b?Identity(f[1]):nil;
 if(!b||!c||[b[1] isEqual:c[1]]||[b[1] isEqual:s[@"uid"]]||[c[1] isEqual:s[@"uid"]]){if(error)*error=@"Two distinct real future occurrences required";return NO;}
 if(rawPromotedProof){
  promotedCurrentProof=manualProof?PromotedManualCurrentProof(s,b,now,error):nil;
  if(!promotedCurrentProof){
   if(error&&!*error)*error=@"Promoted manual-current route requires the inherited context proof";
   return NO;
  }
 }
 if([s[@"entryConstraintInvalid"] isEqual:@YES]){if(error)*error=@"Known current entry plan is invalid; future dependency blocked";return NO;}
 id dependency=s[@"entryConstraint"];
 if(dependency){if(![dependency isKindOfClass:SGAutoDJEntryConstraint.class]){if(error)*error=@"Malformed current entry constraint";return NO;}SGAutoDJEntryConstraint*x=dependency;
  if(![x.outgoingIdentity isEqual:@[s[@"uri"],s[@"uid"]]]||![x.incomingIdentity isEqual:b]||![x.sessionID isEqual:s[@"sessionID"]]||![x.contextURI isEqual:s[@"contextURI"]]||x.controlRevision!=[s[@"controlRevision"] unsignedLongLongValue]){if(error)*error=@"Current entry constraint does not bind the immediate future occurrence";return NO;}
  _entryConstraint=x;_hasEntryConstraint=YES;
 }
 _blend=[s[@"blendSeconds"]copy];_scope=[Scope(s) copy];_deadlineBinding=deadlineBinding;_sourceDeadline=deadline;_b=[b copy];_c=[c copy];_manualContextProof=[manualProof copy];_promotedManualCurrentProof=[promotedCurrentProof copy];
 // The promotion witness and future queue requests have independent counters.
 // The new request is bound by scope and its own dispatch time.
 _startedAt=now;_stage=@"initial-queue";++_generation;return YES;
}
- (BOOL)matches:(NSDictionary *)s allowExpiredDeadline:(BOOL)allowExpiredDeadline {
 NSArray *binding=DeadlineBinding(s);
 // Fresh duration evidence is mandatory for every write. A fully echoed
 // candidate can survive the gap while that evidence is renewed.
 BOOL missingDeadline=!s[@"sourceDeadlineSeconds"]&&!s[@"sourceDeadlineBinding"];
 BOOL deadlineMatches=([binding isEqual:_deadlineBinding]&&[s[@"sourceDeadlineSeconds"]doubleValue]==_sourceDeadline)
     ||(allowExpiredDeadline&&missingDeadline);
 NSArray *future=[s[@"futureIdentities"]isKindOfClass:NSArray.class]?s[@"futureIdentities"]:nil;
 if(!deadlineMatches||![s[@"blendSeconds"]isEqual:_blend]||![Scope(s)isEqual:_scope]||
    future.count<2||![Identity(future[0])isEqual:_b]||![Identity(future[1])isEqual:_c]||
    [s[@"entryConstraintInvalid"]isEqual:@YES])return NO;
 id currentProof=s[@"inheritedParentContextProof"];
 if(_manualContextProof?![currentProof isEqual:_manualContextProof]:currentProof!=nil)return NO;
 id promotedProof=s[@"promotedManualCurrentProof"];
 if(_promotedManualCurrentProof?![promotedProof isEqual:_promotedManualCurrentProof]:promotedProof!=nil)return NO;
 id dependency=s[@"entryConstraint"];
 return _hasEntryConstraint?dependency==_entryConstraint:dependency==nil;
}
- (BOOL)queue:(NSDictionary*)r now:(double)now stage:(NSString*)stage error:(NSString**)error{
 id epoch=r[@"acceptedGeneration"],receipt=r[@"receivedAt"];
 if(!Number(epoch)||!strchr("cCsSiIlLqQ",[epoch objCType][0])||[epoch unsignedLongLongValue]==0||(_lastQueueEpoch&&[epoch compare:_lastQueueEpoch]!=NSOrderedDescending)||!Number(receipt)||[receipt doubleValue]>now||now-[receipt doubleValue]>1||[receipt doubleValue]<_queueRequestAt||![r[@"boundIdentity"]isEqual:_scope])goto bad;
 BOOL promotedQueueCurrent=NO;
 promotedQueueCurrent=_promotedManualCurrentProof&&
     [r[@"currentProvider"] isEqual:@"queue"]&&
     [r[@"currentStructurallyComplete"] isEqual:@YES]&&
     [r[@"currentCanonicalMode"] isEqual:@"auto"];
 if(SGAutoDJContextKindForURI(_scope[1])!=SGAutoDJContextAlbum &&
    ((! [r[@"currentProvider"]isEqual:@"context"] && ![r[@"currentProvider"]isEqual:@"autoplay"] && !promotedQueueCurrent)||
     (!promotedQueueCurrent&&![r[@"currentComplete"]isEqual:@YES])))goto bad;
 // A future pair may not bridge providers even if both rows decode correctly.
 if([r[@"currentProvider"]isEqual:@"autoplay"] &&
    (![r[@"currentStructurallyComplete"]isEqual:@YES]||![r[@"currentComplete"]isEqual:@YES]))goto bad;
 if(![r[@"currentURI"]isEqual:_scope[3]]||![r[@"currentUID"]isEqual:_scope[4]]||!Str(r[@"queueRevision"],20,NO)||![r[@"nextTracks"]isKindOfClass:NSArray.class])goto bad;
 {NSArray*rows=r[@"nextTracks"];if(rows.count<2||rows.count>512||![rows[0][@"initialSegment"]isEqual:@YES]||![rows[1][@"initialSegment"]isEqual:@YES]||![Identity(rows[0])isEqual:_b]||![Identity(rows[1])isEqual:_c])goto bad;
  BOOL manualQueueCandidate=NO;
  BOOL contextManualCandidate=_manualContextProof&&!_promotedManualCurrentProof&&
      [r[@"currentProvider"]isEqual:@"context"]&&[r[@"currentComplete"]isEqual:@YES];
  BOOL promotedManualCandidate=_promotedManualCurrentProof&&promotedQueueCurrent;
  NSString *seedReturnIteration=promotedManualCandidate?
      SGAutoDJOrderedManualSeedReturnIteration(r,_scope[1],1):nil;
  BOOL recommendationManualSource=_manualContextProof&&!_promotedManualCurrentProof&&[r[@"currentProvider"]isEqual:@"autoplay"];
  BOOL catalogueManualSource=contextManualCandidate||promotedManualCandidate;
  BOOL explicitManualSource=catalogueManualSource||recommendationManualSource;
  NSString *catalogueIteration=catalogueManualSource?SGAutoDJOrderedManualCatalogueReturnIteration(r,_scope[1],1):nil;
  BOOL twoManualInserts=explicitManualSource&&SGAutoDJOrderedHasTwoExplicitManualRows(r,_scope[1]);
  BOOL stationReturn=explicitManualSource&&SGAutoDJOrderedManualStationReturn(r,_scope[1],1);
  if(_manualTrackQueuePair&&_manualStationReturn!=stationReturn)goto bad;
  BOOL contextReturn=seedReturnIteration||catalogueIteration||stationReturn;
  if(_manualTrackQueuePair&&
     ((_manualSeedReturnIteration||seedReturnIteration)&&![_manualSeedReturnIteration isEqual:seedReturnIteration]))goto bad;
  if(_manualTrackQueuePair&&
     ((_manualCatalogueReturnIteration||catalogueIteration)&&![_manualCatalogueReturnIteration isEqual:catalogueIteration]))goto bad;
  BOOL trackQueuePair=(contextManualCandidate||promotedManualCandidate)&&
      SGAutoDJContextKindForURI(_scope[1])==SGAutoDJContextTrack;
  manualQueueCandidate=(trackQueuePair||contextReturn||twoManualInserts)&&
      [rows[0][@"provider"]isEqual:@"queue"]&&([rows[1][@"provider"]isEqual:@"queue"]||contextReturn)&&
      [rows[0][@"structurallyComplete"]isEqual:@YES]&&[rows[1][@"structurallyComplete"]isEqual:@YES];
  if(_manualTrackQueuePair&&!manualQueueCandidate)goto bad;
  if(manualQueueCandidate&&![r[@"currentMetadata"] isKindOfClass:NSDictionary.class])goto bad;
  BOOL manualQueue=_manualTrackQueuePair||manualQueueCandidate;
  if(manualQueue&&(!UniqueQueueOccurrence(r,_b)||(!contextReturn&&!UniqueQueueOccurrence(r,_c))))goto bad;
  SGAutoDJContextKind contextKind=SGAutoDJContextKindForURI(_scope[1]);
  BOOL catalogueHeads=SGAutoDJContextIsCatalogue(contextKind)&&
      ([r[@"currentProvider"]isEqual:@"context"]||promotedQueueCurrent)&&
      [rows[0][@"provider"]isEqual:@"context"]&&[rows[1][@"provider"]isEqual:@"context"]&&
      SGAutoDJRowOriginMatchesContext(rows[0][@"metadata"][@"context_uri"],_scope[1])&&
      SGAutoDJRowOriginMatchesContext(rows[1][@"metadata"][@"context_uri"],_scope[1]);
  NSUInteger bytes=0;NSMutableDictionary*known=[NSMutableDictionary dictionary];
  for(NSUInteger i=0;i<rows.count;++i){
   NSDictionary *row=rows[i];
   if(![row isKindOfClass:NSDictionary.class])goto bad;
   if([row[@"kind"]isEqual:@"delimiter"])break;
   // The ordered decoder can close a manual prefix before Spotify repeats the
   // Search seed. Keep that suffix in the wire used by SetQueue.
   if(manualQueue&&i>=2&&[row[@"initialSegment"]isEqual:@NO]&&
      [r[@"nextProjectionComplete"]isEqual:@YES]&&
      [r[@"initialSegmentCount"]isEqual:@(i)]&&
      [row[@"projectionSegment"]isEqual:@1])break;
   NSArray *identity=Identity(row);
   BOOL manualPrefix=manualQueue&&((catalogueIteration||stationReturn)?i==0:!twoManualInserts||i<2||[row[@"provider"]isEqual:@"queue"]);
   BOOL complete=manualPrefix?(([row[@"provider"]isEqual:@"queue"]||(seedReturnIteration&&i==1))&&
       [row[@"initialSegment"]isEqual:@YES]&&[row[@"structurallyComplete"]isEqual:@YES]):
       [row[@"complete"]isEqual:@YES];
   // A catalogue return can be followed by Spotify's recommendation tail.
   // Those rows are copied verbatim and never targeted by this recipe.
   if((catalogueIteration||catalogueHeads||twoManualInserts||stationReturn)&&i>=(stationReturn?1u:2u)&&[row[@"provider"]isEqual:@"autoplay"]&&[row[@"kind"]isEqual:@"track"]&&
      [row[@"structurallyComplete"]isEqual:@YES])complete=YES;
   if(!identity||!complete||!Map(row[@"metadata"],&bytes))goto bad;
   NSDictionary *prior=known[identity[1]];
   if(prior&&(![prior[@"uri"]isEqual:identity[0]]||
              ![prior[@"metadata"]isEqual:row[@"metadata"]]))goto bad;
   known[identity[1]]=row;
  }
  if(!manualQueue&&[r[@"currentProvider"]isEqual:@"autoplay"] &&
     (![rows[0][@"provider"]isEqual:@"autoplay"]||![rows[1][@"provider"]isEqual:@"autoplay"]))goto bad;
  if (!manualQueue && SGAutoDJContextIsCatalogue(contextKind) && [r[@"currentProvider"] isEqual:@"autoplay"] &&
      (!SGAutoDJOrderedCatalogueRecommendationRoute(r,_scope[1],rows[0]) ||
       !SGAutoDJOrderedCatalogueRecommendationRoute(r,_scope[1],rows[1]))) goto bad;
  if(SGAutoDJContextNeedsOrderedCatalogueRows(contextKind) && !catalogueIteration && !twoManualInserts && !stationReturn &&
     !(_promotedManualCurrentProof[@"admission"][@"manualCatalogueReturnIteration"]&&promotedQueueCurrent&&
       catalogueHeads) &&
     (![rows[0][@"provider"]isEqual:r[@"currentProvider"]]||![rows[1][@"provider"]isEqual:r[@"currentProvider"]]))goto bad;
  if(manualQueue&&(!InheritedCurrentMapSafe(r[@"currentMetadata"])||
     ![rows[0][@"provider"]isEqual:@"queue"]||(!contextReturn&&![rows[1][@"provider"]isEqual:@"queue"])))goto bad;
  NSDictionary*b=rows[0][@"metadata"],*c=rows[1][@"metadata"];if(Veto(b)||Veto(c))goto bad;
  if(manualQueue&&(b[Mode]||(!contextReturn&&c[Mode])))goto bad;
  NSString*iteration=nil;for(id m in @[r[@"currentMetadata"]?:@{},b,c]){id value=m[@"iteration"];if(value){if(!Str(value,32,NO)||(iteration&&![iteration isEqual:value]))goto bad;iteration=value;}}
  for(id m in @[b,c])if(m[@"hidden"]&&![m[@"hidden"]isEqual:@"false"])goto bad;
  BOOL autoplayCandidate=_autoplaySetQueue&&_manualContextProof&&
       [r[@"currentProvider"]isEqual:@"autoplay"]&&[rows[0][@"provider"]isEqual:@"autoplay"]&&
       [rows[1][@"provider"]isEqual:@"autoplay"]&&!b[Mode]&&!c[Mode]&&
       UniqueQueueOccurrence(r,_b)&&UniqueQueueOccurrence(r,_c);
  if(_autoplayQueuePair&&!autoplayCandidate)goto bad;
  if(manualQueue||autoplayCandidate){
   if(!_manualTrackQueuePair&&!_autoplayQueuePair){
    if(![stage isEqual:@"initial-queue"]||b[Recipe])goto bad;
    _bBaseline=[b copy];_cBaseline=[c copy];_manualTrackQueuePair=manualQueue;_autoplayQueuePair=autoplayCandidate;
    _manualSeedReturnIteration=[seedReturnIteration copy];
    _manualCatalogueReturnIteration=[catalogueIteration copy];_manualStationReturn=stationReturn;
   }else if([stage isEqual:@"publish-queue"]){
    if(![b isEqual:_bBaseline]||![c isEqual:_cBaseline])goto bad;
   }else if([stage isEqual:@"echo-b"]){
    NSMutableDictionary *expected=[_bBaseline mutableCopy];expected[Recipe]=_plan[@"recipe"];
    BOOL beforeEcho=[b isEqual:_bBaseline]&&[c isEqual:_cBaseline];
    BOOL exactEcho=[FutureEchoRecipeMap(b,r,_bBaseline,_manualSeedReturnIteration) isEqual:expected]&&[c isEqual:_cBaseline];
    if(!beforeEcho&&!exactEcho){
     NSString *echoError=[r[@"mutationEchoError"] isKindOfClass:NSString.class]?r[@"mutationEchoError"]:nil;
     if(error)*error=echoError.length?echoError:@"SetQueue echo changed the target or its adjacent row";
     return NO;
    }
   }else goto bad;
  }
  _bMap=[b copy];_cMap=[c copy];_queueAt=[receipt doubleValue];_lastQueueEpoch=[epoch copy];_revision=[r[@"queueRevision"]copy];++_acceptedQueues;return YES;
 }
bad:if(error)*error=@"Unknown, incomplete or ambiguous ordered future queue";return NO;
}
- (NSDictionary*)nextActionWithSupervisor:(NSDictionary*)s now:(double)now{
 if(!_scope||_adopted||[_stage isEqual:@"failed"]||[_stage isEqual:@"stopped"]||_ready)return nil;
 if(!isfinite(now)||now<_startedAt||now-_startedAt>30||![self matches:s allowExpiredDeadline:NO]||!Eligible(s)||[s[@"position"]doubleValue]>=_sourceDeadline){[self fail:@"Supervisor, source deadline or attempt lifetime changed"];return nil;}
 if(_action){if(now>=_deadline)[self fail:@"Action or clean echo deadline expired"];return nil;}
 if(now<_retryAt)return nil;
 NSString*kind=nil;NSMutableDictionary*fields=[NSMutableDictionary dictionary];
 if([_stage hasSuffix:@"queue"]||[_stage hasPrefix:@"echo-"]){kind=@"queue";_queueRequestAt=now;}
 else if([_stage isEqual:@"mixability"])kind=@"mixability";
 else if([_stage isEqual:@"durations"])kind=@"durations";
 else if([_stage isEqual:@"analysis"]){kind=@"analysis";fields[@"sourceDurationsMs"]=_bounds;fields[@"blendSeconds"]=_blend;fields[@"minimumFutureSourcePosition"]=@0;if(_entryConstraint)fields[@"earliestAllowedExitSourceSeconds"]=@(_entryConstraint.earliestExitSourceSeconds);}
 else if([_stage hasPrefix:@"write-"]){
  if(now<_queueAt||now-_queueAt>1){_stage=[_stage isEqual:@"write-b"]?@"publish-queue":@"echo-b";return [self nextActionWithSupervisor:s now:now];}
  BOOL b=[_stage isEqual:@"write-b"];
  if(_manualTrackQueuePair||_autoplayQueuePair){
   if(!b||_bBaseline[Recipe]||!Str(_plan[@"recipe"],65536,NO)){[self fail:@"Manual queue recipe target or baseline changed"];return nil;}
   NSMutableDictionary *replacement=[_bBaseline mutableCopy];replacement[Recipe]=_plan[@"recipe"];
   kind=@"queueRecipe";fields[@"purpose"]=@"publishFutureRecipe";fields[@"role"]=@"next";fields[@"rawIndex"]=@0;
   fields[@"uri"]=_b[0];fields[@"uid"]=_b[1];fields[@"adjacentURI"]=_c[0];fields[@"adjacentUID"]=_c[1];
   fields[@"queueRevision"]=_revision;fields[@"expectedMetadata"]=_bBaseline;fields[@"replacementMetadata"]=[replacement copy];_recipeWriteRevision=[_revision copy];
   fields[@"inheritedParentContextProof"]=_manualContextProof;
   if(_manualStationReturn)fields[@"manualStationReturn"]=@YES;
   if(_manualSeedReturnIteration)fields[@"manualSeedReturnIteration"]=_manualSeedReturnIteration;
   if(_manualCatalogueReturnIteration)fields[@"manualCatalogueReturnIteration"]=_manualCatalogueReturnIteration;
   if(_autoplayQueuePair)fields[@"autoplaySetQueue"]=@YES;
  }else{
   if(!b&&[_cMap[Mode]isEqual:@"auto"]){_ready=YES;_stage=@"catalogue-ready";return nil;}
   if(b)_preserveIncomingModeAbsence=[_entryConstraint matchesIncomingProjection:_bMap];
   NSMutableDictionary*m=[(b?_bMap:_cMap)mutableCopy];
   if(b&&_preserveIncomingModeAbsence)fields[@"preserveIncomingModeAbsence"]=@YES;
   else m[Mode]=@"auto";
   if(b)m[Recipe]=_plan[@"recipe"];
   fields[@"uri"]=b?_b[0]:_c[0];fields[@"uid"]=b?_b[1]:_c[1];fields[@"metadata"]=[m copy];fields[@"priorMetadata"]=b?_bMap:_cMap;fields[@"role"]=b?@"outgoing-recipe":@"incoming-mode";kind=@"update";
  }
 }
 if(!kind)return nil;
 // Echo polling shares the WRITE deadline, never a fresh8s on every GetQueue.
 BOOL echo=[_stage hasPrefix:@"echo-"];if(!echo)_deadline=now+8;
 if(now>=_deadline){[self fail:@"Clean echo deadline expired"];return nil;}
 fields[@"issuedAt"]=@(now);fields[@"kind"]=kind;fields[@"generation"]=@(_generation);fields[@"requestID"]=@(++_requestID);fields[@"deadline"]=@(_deadline);fields[@"stage"]=_stage;fields[@"supervisor"]=_scope;fields[@"outgoingIdentity"]=_b;fields[@"incomingIdentity"]=_c;
 if([kind isEqual:@"update"]){++_emittedUpdates;_cleanup=YES;}
 if([kind isEqual:@"queueRecipe"]){++_emittedQueueRecipes;_cleanup=YES;}
 _action=[fields copy];return _action;
}
- (BOOL)outgoingQueueEchoMatches {
 if(![_bMap[Recipe]isEqual:_plan[@"recipe"]])return NO;
 return _preserveIncomingModeAbsence ? [_entryConstraint matchesIncomingProjection:_bMap] :
     [_bMap[Mode]isEqual:@"auto"];
}
- (BOOL)completeAction:(NSDictionary*)a result:(NSDictionary*)r supervisor:(NSDictionary*)s now:(double)now error:(NSString**)error{
 if(error)*error=nil;if(!_action||![_action isEqual:a]){if(error)*error=@"Stale or duplicate action";return NO;}
 if(!isfinite(now)||now>=_deadline||now<[a[@"issuedAt"]doubleValue]||now<_startedAt||now-_startedAt>30||![self matches:s allowExpiredDeadline:NO]||!Eligible(s)||[s[@"position"]doubleValue]>=_sourceDeadline){[self fail:@"Late response, source deadline, or changed supervisor"];if(error)*error=_detail;return NO;}
 NSString*stage=_stage;_action=nil;
 if(![r isKindOfClass:NSDictionary.class]){[self fail:@"Unknown operation outcome"];if(error)*error=_detail;return NO;}
 NSString*why=nil;
 if([a[@"kind"]isEqual:@"queue"]){
  if(![self queue:r now:now stage:stage error:&why])goto fail;
  if([stage isEqual:@"initial-queue"]){
   if(_bMap[Recipe]){why=@"Existing future outgoing recipe must not be replaced";goto fail;}
   _recommendationPair=[r[@"currentProvider"]isEqual:@"autoplay"];
   _stage=@"mixability";
  }
  else if([stage isEqual:@"publish-queue"]){if(_bMap[Recipe]){why=@"B recipe changed before publication";goto fail;}_stage=@"write-b";}
  else if([stage isEqual:@"echo-b"]){
   if(_manualTrackQueuePair||_autoplayQueuePair){
    NSMutableDictionary *expected=[_bBaseline mutableCopy];expected[Recipe]=_plan[@"recipe"];
    if([FutureEchoRecipeMap(_bMap,r,_bBaseline,_manualSeedReturnIteration) isEqual:expected]&&[_cMap isEqual:_cBaseline]){
     NSDictionary *echo=[r[@"mutationEcho"] isKindOfClass:NSDictionary.class]?r[@"mutationEcho"]:nil;
     if(![echo[@"echoed"]isEqual:@YES]||![echo[@"targetOpaqueFieldsVerified"]isEqual:@YES]||
        ![echo[@"targetRole"]isEqual:@"next"]||![echo[@"targetIdentity"]isEqual:_b]||
        ![echo[@"targetRawIndex"]isEqual:@0]||![echo[@"priorRevision"]isEqual:_recipeWriteRevision]||
        ![echo[@"queueRevision"]isEqual:r[@"queueRevision"]]){why=@"Raw SetQueue recipe echo proof is missing or mismatched";goto fail;}
     _recipeEchoEvidence=[echo copy];
     _ready=YES;_stage=@"catalogue-ready";
    }else {_retryAt=now+.5;}
   }else if([self outgoingQueueEchoMatches]){_stage=@"write-c";}
   else {_retryAt=now+.5;}
  }else if([stage isEqual:@"echo-c"]){
   if(![self outgoingQueueEchoMatches]){why=@"B changed before C echo";goto fail;}
   if([_cMap[Mode]isEqual:@"auto"]){_ready=YES;_stage=@"catalogue-ready";}else _retryAt=now+.5;
  }
 }else if([stage isEqual:@"mixability"]){if(!Number(r[@"readiness"])||[r[@"readiness"]doubleValue]!=2){why=@"Native pair mixability not ready";goto fail;}_stage=@"durations";}
 else if([stage isEqual:@"durations"]){for(NSString*u in @[_b[0],_c[0]])if(!Number(r[u])||[r[u]doubleValue]<=0||[r[u]doubleValue]>INT32_MAX){why=@"Typed catalogue source length unavailable";goto fail;}_bounds=[r copy];_stage=@"analysis";}
 else if([stage isEqual:@"analysis"]){
  if((_recommendationPair&&[r[@"djMixCandidate"]isEqual:@NO])||
     ((_manualSeedReturnIteration||_manualCatalogueReturnIteration||_manualStationReturn)&&![r[@"djMixCandidate"]isEqual:@YES])){
   why=@"No suitable DJ technique for this adjacent pair";goto fail;
  }
  for(NSString*k in @[@"startAms",@"startBms",@"durationMs",@"speedA",@"speedB"])if(!Number(r[k])){why=@"Invalid intact native plan scalar";goto fail;}
  double startA=[r[@"startAms"]doubleValue],startB=[r[@"startBms"]doubleValue],d=[r[@"durationMs"]doubleValue],sa=[r[@"speedA"]doubleValue],sb=[r[@"speedB"]doubleValue];
  double endB=startB+d*([r[@"isBeatmatched"]boolValue]?sb/sa:1);
  double earliest=_entryConstraint?_entryConstraint.earliestExitSourceSeconds:0;
  if(!Str(r[@"recipe"],65536,NO)||startA<2000||startA/1000.<earliest||startB<0||d<=0||sa<.5||sa>2||sb<.5||sb>2||!isfinite(endB)||startA+d>[_bounds[_b[0]]doubleValue]||endB>[_bounds[_c[0]]doubleValue]){why=@"Native plan exceeds typed future source bounds or occupied B entry";goto fail;}
  _plan=[r copy];_stage=@"publish-queue";
 }else if([a[@"kind"]isEqual:@"update"]||[a[@"kind"]isEqual:@"queueRecipe"]){
  if(![r[@"acknowledged"]isEqual:@YES]){why=@"Update not acknowledged; preserve unknown ownership";goto fail;}
  if([a[@"kind"]isEqual:@"queueRecipe"]&&((!_manualTrackQueuePair&&!_autoplayQueuePair)||![stage isEqual:@"write-b"])){why=@"Queue recipe action is outside the inherited manual pair";goto fail;}
  _stage=[stage isEqual:@"write-b"]?@"echo-b":@"echo-c";
 }
 return YES;
fail:[self fail:why?:@"Invalid decoded operation result"];if(error)*error=_detail;return NO;
}
- (BOOL)isWaitingUnderSupervisor:(NSDictionary *)s {
 return _ready&&[self matches:s allowExpiredDeadline:YES]&&Eligible(s);
}
- (void)stop{++_generation;_action=nil;_ready=NO;_stage=@"stopped";}
- (NSDictionary*)adoptPromotionWithSupervisor:(NSDictionary*)s now:(double)now{
 if(!_ready||_adopted||![s[@"blendSeconds"]isEqual:_blend]||!isfinite(now)||now<_startedAt||![s[@"sessionID"]isEqual:_scope[0]]||![s[@"contextURI"]isEqual:_scope[1]]||![s[@"controlRevision"]isEqual:_scope[5]]||![Identity(s)isEqual:_b]||!Str(s[@"playbackID"],1024,NO)||![Identity(s[@"nextTrack"])isEqual:_c]||![s[@"enabled"]isEqual:@YES]||![s[@"local"]isEqual:@YES]||![s[@"playing"]isEqual:@YES])return nil;
 NSDictionary *newParentProof=nil,*naturalProof=nil;
 if(_manualTrackQueuePair){
  newParentProof=InheritedParentContextProof(s);
  naturalProof=[s[@"naturalPromotionProof"]isKindOfClass:NSDictionary.class]?s[@"naturalPromotionProof"]:nil;
  NSDictionary *admission=[naturalProof[@"pairAdmission"] isKindOfClass:NSDictionary.class]?naturalProof[@"pairAdmission"]:nil;
  NSDictionary *promotion=[naturalProof[@"naturalPromotion"] isKindOfClass:NSDictionary.class]?naturalProof[@"naturalPromotion"]:nil;
  NSArray *currentBinding=Scope(s);
  id admittedGeneration=admission[@"acceptedGeneration"];
  id naturalGeneration=naturalProof[@"futurePairGeneration"];
  id receipt=admission[@"queueReceivedAt"];
  id revision=admission[@"queueRevision"];
  id observedAt=promotion[@"observedAt"];
  BOOL generationValid=[admittedGeneration isKindOfClass:NSNumber.class]&&CFGetTypeID((__bridge CFTypeRef)admittedGeneration)!=CFBooleanGetTypeID()&&
      strchr("cCsSiIlLqQ",[admittedGeneration objCType][0])&&[admittedGeneration unsignedLongLongValue]>0;
  BOOL pairGenerationValid=[naturalGeneration isKindOfClass:NSNumber.class]&&
      CFGetTypeID((__bridge CFTypeRef)naturalGeneration)!=CFBooleanGetTypeID()&&
      strchr("cCsSiIlLqQ",[naturalGeneration objCType][0])&&
      [naturalGeneration unsignedLongLongValue]==_generation;
  BOOL receiptValid=Number(receipt)&&[receipt doubleValue]<=now&&now-[receipt doubleValue]<=1.0&&
      Number(observedAt)&&[observedAt doubleValue]>=_queueAt&&[observedAt doubleValue]<=[receipt doubleValue]&&
      [receipt doubleValue]-[observedAt doubleValue]<=3.0;
  BOOL revisionValid=Str(revision,20,NO);
  if(!newParentProof||![s[@"contextOptedIn"]isEqual:@YES]||
     [s[@"playbackID"]isEqual:_scope[2]]||
     ![newParentProof[@"owner"]isEqual:_manualContextProof[@"owner"]]||
     ![newParentProof[@"parentContextMetadata"]isEqual:_manualContextProof[@"parentContextMetadata"]]||
     ![naturalProof[@"schema"]isEqual:@"vitrine.autodj.manual-queue-natural-promotion.v1"]||
     ![naturalProof[@"observed"]isEqual:@YES]||![naturalProof[@"typedControlInvalidated"]isEqual:@NO]||
     ![naturalProof[@"evidenceSource"]isEqual:@"runtime-sequential-playback-observation"]||
     ![naturalProof[@"rendererVerified"]isEqual:@NO]||
     ![naturalProof[@"nativeConsumptionVerified"]isEqual:@NO]||
     ![naturalProof[@"sessionID"]isEqual:_scope[0]]||![naturalProof[@"contextURI"]isEqual:_scope[1]]||
     ![naturalProof[@"controlRevision"]isEqual:_scope[5]]||
     ![naturalProof[@"fromPlaybackID"]isEqual:_scope[2]]||![naturalProof[@"toPlaybackID"]isEqual:s[@"playbackID"]]||
     ![naturalProof[@"outgoingIdentity"]isEqual:@[_scope[3],_scope[4]]]||
     ![naturalProof[@"incomingIdentity"]isEqual:_b]||![naturalProof[@"nextIdentity"]isEqual:_c]||
     ![promotion[@"kind"]isEqual:@"natural-next-to-current-v1"]||
     ![promotion[@"fromPlaybackID"]isEqual:_scope[2]]||
     ![promotion[@"toPlaybackID"]isEqual:s[@"playbackID"]]||
     ![promotion[@"sessionID"]isEqual:_scope[0]]||
     ![promotion[@"contextURI"]isEqual:_scope[1]]||
     ![promotion[@"controlRevision"]isEqual:_scope[5]]||
     ![promotion[@"outgoingURI"]isEqual:_scope[3]]||
     ![promotion[@"outgoingUID"]isEqual:_scope[4]]||
     ![promotion[@"promotedURI"]isEqual:_b[0]]||
     ![promotion[@"promotedUID"]isEqual:_b[1]]||
     !pairGenerationValid||
     ![naturalProof[@"priorRecipeEcho"]isEqual:_recipeEchoEvidence]||
     ![admission[@"allowed"]isEqual:@YES]||
     ![admission[@"providerPolicy"]isEqual:@"manual-next-to-current-promotion-v1"]||
     ((_manualSeedReturnIteration||admission[@"manualSeedReturnIteration"])&&
      ![_manualSeedReturnIteration isEqual:admission[@"manualSeedReturnIteration"]])||
     (_manualStationReturn!=[admission[@"manualStationReturn"]isEqual:@YES])||
     ((_manualCatalogueReturnIteration||admission[@"manualCatalogueReturnIteration"])&&
      ![_manualCatalogueReturnIteration isEqual:admission[@"manualCatalogueReturnIteration"]])||
     ![admission[@"outgoingIdentity"]isEqual:_b]||![admission[@"incomingIdentity"]isEqual:_c]||
     ![admission[@"boundIdentity"]isEqual:currentBinding]||
     !revisionValid||!generationValid||!receiptValid)return nil;
 }
 _adopted=YES;_stage=@"adopted";NSMutableDictionary *result=[@{@"plan":_plan,@"outgoingIdentity":_b,@"incomingIdentity":_c,@"playbackID":s[@"playbackID"],@"sessionID":_scope[0],@"contextURI":_scope[1],@"controlRevision":_scope[5]} mutableCopy];
 if(_manualTrackQueuePair){result[@"manualInheritedQueuePromotion"]=@YES;result[@"inheritedParentContextProof"]=newParentProof;result[@"naturalPromotionProof"]=naturalProof;}
 return [result copy];
}
- (NSDictionary*)status{NSMutableDictionary*s=[@{@"phase":_stage?:@"idle",@"detail":_detail?:@"",@"pending":@(_action!=nil),@"generation":@(_generation),@"catalogueReady":@(_ready),@"sourceConsumptionVerified":@NO,@"cleanupRequired":@(_cleanup),@"emittedUpdates":@(_emittedUpdates),@"emittedQueueRecipes":@(_emittedQueueRecipes),@"inheritedManualQueuePair":@(_manualTrackQueuePair),@"acceptedQueues":@(_acceptedQueues),@"queueRevision":_revision?:@"",@"outgoingURI":_b?_b[0]:@"",@"outgoingUID":_b?_b[1]:@"",@"incomingURI":_c?_c[0]:@"",@"incomingUID":_c?_c[1]:@""} mutableCopy];if(_entryConstraint){s[@"earliestAllowedExitSourceSeconds"]=@(_entryConstraint.earliestExitSourceSeconds);s[@"incomingEndSourceSeconds"]=@(_entryConstraint.incomingEndSourceSeconds);s[@"minimumSoloSeconds"]=@(_entryConstraint.minimumSoloSeconds);}return [s copy];}
@end


