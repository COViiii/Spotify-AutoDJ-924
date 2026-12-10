#import "SGAutoDJPairClaims.h"
#include <string.h>

static const NSUInteger ClaimLimit=128;
static BOOL ClaimText(id value,NSUInteger cap) {
    if(![value isKindOfClass:NSString.class]||![value length]||[value length]>cap)return NO;
    NSData *bytes=[value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
    return bytes&&bytes.length<=cap&&!memchr(bytes.bytes,0,bytes.length);
}
static NSArray *ClaimTrack(id raw) {
    if(![raw isKindOfClass:NSDictionary.class])return nil;
    NSMutableArray *key=[NSMutableArray arrayWithCapacity:4];
    for(NSString *field in @[@"sessionID",@"contextURI",@"uri",@"uid"]){
        id value=raw[field];if(!ClaimText(value,1024))return nil;[key addObject:[value copy]];
    }
    NSString *uri=key[2];if(uri.length!=36||![uri hasPrefix:@"spotify:track:"])return nil;
    for(NSUInteger i=14;i<36;++i){unichar c=[uri characterAtIndex:i];if(!((c>='0'&&c<='9')||(c>='a'&&c<='z')||(c>='A'&&c<='Z')))return nil;}
    return [key copy];
}
static NSDictionary *ClaimIdentity(NSArray *key) {
    return @{@"sessionID":key[0],@"contextURI":key[1],@"uri":key[2],@"uid":key[3]};
}
static NSArray *SortedClaimKeys(NSSet *keys) {
    return [keys.allObjects sortedArrayUsingComparator:^NSComparisonResult(NSArray *a,NSArray *b){
        for(NSUInteger i=0;i<4;++i){NSComparisonResult result=[a[i] compare:b[i] options:NSLiteralSearch];if(result!=NSOrderedSame)return result;}
        return NSOrderedSame;
    }];
}
static NSDictionary *ClaimSets(NSDictionary *pairs) {
    NSMutableSet *modes=[NSMutableSet set],*recipes=[NSMutableSet set];
    for(NSDictionary *pair in pairs.allValues){[modes addObject:pair[@"out"]];[modes addObject:pair[@"in"]];[recipes addObject:pair[@"out"]];}
    return @{@"mode":modes,@"recipe":recipes};
}
static NSArray *ClaimIdentities(NSSet *keys) {
    NSMutableArray *result=[NSMutableArray array];for(NSArray *key in SortedClaimKeys(keys))[result addObject:ClaimIdentity(key)];return [result copy];
}
@interface SGAutoDJPairClaimProposal ()
@property(nonatomic,weak) SGAutoDJPairClaims *owner;
@property(nonatomic,readwrite) uint64_t baseRevision;
@property(nonatomic) uint64_t scopeEpoch;
@property(nonatomic,copy) NSString *pairID,*phase;
@property(nonatomic,copy) NSDictionary *pair;
@property(nonatomic,readwrite,copy) NSDictionary *protectionSnapshot;
@end
@implementation SGAutoDJPairClaimProposal
@end

@implementation SGAutoDJPairClaims {
    NSString *_session,*_context,*_currentID,*_futureID;
    NSMutableDictionary<NSString *,NSDictionary *> *_pairs;
    BOOL _enabled;
    uint64_t _revision,_scopeEpoch;
    NSUInteger _endedPairs,_offReleasedPairs,_releasedFuturePairs,_promotions;
}
- (instancetype)init {if((self=[super init]))_pairs=[NSMutableDictionary dictionary];return self;}
- (BOOL)main:(NSString **)error {
    if(error)*error=nil;if(NSThread.isMainThread)return YES;
    if(error)*error=@"Pair claims require Main";return NO;
}
- (void)clearClaims {_currentID=_futureID=nil;[_pairs removeAllObjects];}
- (BOOL)reconcileEnabled:(BOOL)enabled sessionID:(NSString *)sid contextURI:(NSString *)context error:(NSString **)error {
    if(![self main:error])return NO;
    if(!ClaimText(sid,1024)||!ClaimText(context,1024)){if(error)*error=@"Unknown pair-claim scope";return NO;}
    BOOL changed=![_session isEqual:sid]||![_context isEqual:context];
    if(changed){_endedPairs+=_pairs.count;[self clearClaims];_session=[sid copy];_context=[context copy];++_scopeEpoch;++_revision;}
    if(!enabled){if(_enabled||_pairs.count){_offReleasedPairs+=_pairs.count;[self clearClaims];++_revision;}_enabled=NO;}
    else if(!_enabled){_enabled=YES;++_revision;}
    return YES;
}
- (void)stopForMasterOff {
    if(!NSThread.isMainThread)return;
    if(_enabled||_pairs.count){_offReleasedPairs+=_pairs.count;[self clearClaims];++_revision;}_enabled=NO;
}
- (void)endContext {
    if(!NSThread.isMainThread)return;
    if(_session||_pairs.count){_endedPairs+=_pairs.count;[self clearClaims];_session=_context=nil;++_scopeEpoch;++_revision;}_enabled=NO;
}
- (BOOL)inScope:(NSArray *)key {return key&&[_session isEqual:key[0]]&&[_context isEqual:key[1]];}
- (NSDictionary *)snapshotForPairs:(NSDictionary *)pairs revision:(uint64_t)revision {
    NSDictionary *sets=ClaimSets(pairs);
    return @{@"sessionID":_session?:@"",@"contextURI":_context?:@"",@"scopeEpoch":@(_scopeEpoch),@"revision":@(revision),
        @"enabled":@(_enabled),@"modeTracks":ClaimIdentities(sets[@"mode"]),@"recipeTracks":ClaimIdentities(sets[@"recipe"])};
}
- (SGAutoDJPairClaimProposal *)proposal:(NSString *)pairID outgoing:(NSDictionary *)outgoing incoming:(NSDictionary *)incoming phase:(NSString *)phase error:(NSString **)error {
    if(![self main:error])return nil;
    NSArray *a=ClaimTrack(outgoing),*b=ClaimTrack(incoming);
    if(!_enabled||!ClaimText(pairID,128)||![self inScope:a]||![self inScope:b]||[a[3]isEqual:b[3]]){if(error)*error=@"Enabled scope and distinct exact track identities required";return nil;}
    NSString *slot=[phase isEqual:@"current"]?_currentID:_futureID;
    NSDictionary *existing=_pairs[pairID];
    if(existing){
        if(![slot isEqual:pairID]||![existing[@"phase"]isEqual:phase]||![existing[@"out"]isEqual:a]||![existing[@"in"]isEqual:b]){if(error)*error=@"Pair ID already names different retained work";return nil;}
    }else if(slot||_pairs.count>=ClaimLimit){if(error)*error=@"Pair slot or retained-ownership limit reached";return nil;}
    if([phase isEqual:@"current"]&&_futureID&&!existing){if(error)*error=@"Current migration cannot replace an existing future admission";return nil;}
    if([phase isEqual:@"future"]&&_currentID){NSDictionary *current=_pairs[_currentID];
        if(![a isEqual:current[@"in"]]||[b[3]isEqual:current[@"out"][3]]){if(error)*error=@"Future pair must extend the current pair with a new occurrence";return nil;}
    }
    for(NSString *otherID in _pairs){NSDictionary *other=_pairs[otherID];
        for(NSArray *key in @[other[@"out"],other[@"in"]])for(NSArray *candidate in @[a,b])
            if([key[3]isEqual:candidate[3]]&&![key[2]isEqual:candidate[2]]){if(error)*error=@"One occurrence UID names conflicting URIs";return nil;}
        if(![otherID isEqual:pairID]&&[other[@"out"]isEqual:a]){if(error)*error=@"Outgoing recipe already protected by retained pair";return nil;}
    }
    NSDictionary *pair=@{@"out":a,@"in":b,@"phase":phase};NSMutableDictionary *next=[_pairs mutableCopy];next[pairID]=pair;
    if([ClaimSets(next)[@"mode"]count]>ClaimLimit){if(error)*error=@"Unique track ownership limit reached";return nil;}
    SGAutoDJPairClaimProposal *proposal=[SGAutoDJPairClaimProposal new];proposal.owner=self;proposal.baseRevision=_revision;proposal.scopeEpoch=_scopeEpoch;
    proposal.pairID=[pairID copy];proposal.phase=phase;proposal.pair=pair;
    proposal.protectionSnapshot=[self snapshotForPairs:next revision:existing?_revision:_revision+1];return proposal;
}
- (SGAutoDJPairClaimProposal *)proposalForCurrentPairID:(NSString *)pairID outgoingTrack:(NSDictionary *)outgoing incomingTrack:(NSDictionary *)incoming error:(NSString **)error {
    return [self proposal:pairID outgoing:outgoing incoming:incoming phase:@"current" error:error];
}
- (SGAutoDJPairClaimProposal *)proposalForFuturePairID:(NSString *)pairID outgoingTrack:(NSDictionary *)outgoing incomingTrack:(NSDictionary *)incoming error:(NSString **)error {
    return [self proposal:pairID outgoing:outgoing incoming:incoming phase:@"future" error:error];
}
- (BOOL)commitProposal:(SGAutoDJPairClaimProposal *)proposal error:(NSString **)error {
    if(![self main:error])return NO;
    if(![proposal isKindOfClass:SGAutoDJPairClaimProposal.class]||proposal.owner!=self||proposal.baseRevision!=_revision||proposal.scopeEpoch!=_scopeEpoch||!_enabled){if(error)*error=@"Stale or foreign claim proposal";return NO;}
    SGAutoDJPairClaimProposal *checked=[self proposal:proposal.pairID outgoing:ClaimIdentity(proposal.pair[@"out"]) incoming:ClaimIdentity(proposal.pair[@"in"]) phase:proposal.phase error:error];
    if(!checked||![checked.protectionSnapshot isEqual:proposal.protectionSnapshot]){if(error&&!*error)*error=@"Claim proposal no longer matches protected ownership";return NO;}
    if(_pairs[proposal.pairID])return YES; // identical admission is idempotent
    _pairs[proposal.pairID]=proposal.pair;if([proposal.phase isEqual:@"current"])_currentID=proposal.pairID;else _futureID=proposal.pairID;++_revision;return YES;
}
- (BOOL)promoteFuturePairID:(NSString *)pairID currentTrack:(NSDictionary *)current nextTrack:(NSDictionary *)next error:(NSString **)error {
    if(![self main:error])return NO;
    NSDictionary *pair=ClaimText(pairID,128)?_pairs[pairID]:nil;
    if(!_enabled||![_futureID isEqual:pairID]||![ClaimTrack(current)isEqual:pair[@"out"]]||![ClaimTrack(next)isEqual:pair[@"in"]]){if(error)*error=@"Exact accepted future current/next identities required";return NO;}
    if(_currentID){NSMutableDictionary *retired=[_pairs[_currentID]mutableCopy];retired[@"phase"]=@"retired";_pairs[_currentID]=[retired copy];}
    NSMutableDictionary *promoted=[pair mutableCopy];promoted[@"phase"]=@"current";_pairs[pairID]=[promoted copy];_currentID=[pairID copy];_futureID=nil;++_promotions;++_revision;return YES;
}
- (BOOL)retireCurrentPairID:(NSString *)pairID error:(NSString **)error {
    if(![self main:error])return NO;
    if(!_enabled||!ClaimText(pairID,128)||![_currentID isEqual:pairID]){if(error)*error=@"Exact current pair required for retirement";return NO;}
    NSMutableDictionary *retired=[_pairs[pairID]mutableCopy];retired[@"phase"]=@"retired";_pairs[pairID]=[retired copy];_currentID=nil;++_revision;return YES;
}
- (NSDictionary *)releaseFuturePairID:(NSString *)pairID error:(NSString **)error {
    if(![self main:error])return nil;
    if(!ClaimText(pairID,128)||![_futureID isEqual:pairID]){if(error)*error=@"Exact future pair required for release";return nil;}
    NSDictionary *before=ClaimSets(_pairs);[_pairs removeObjectForKey:pairID];_futureID=nil;++_releasedFuturePairs;++_revision;
    NSDictionary *after=ClaimSets(_pairs);NSMutableSet *modes=[before[@"mode"]mutableCopy],*recipes=[before[@"recipe"]mutableCopy];
    [modes minusSet:after[@"mode"]];[recipes minusSet:after[@"recipe"]];
    return @{@"releasedPairID":[pairID copy],@"scopeEpoch":@(_scopeEpoch),@"revision":@(_revision),@"modeTargets":ClaimIdentities(modes),@"recipeTargets":ClaimIdentities(recipes)};
}
- (NSDictionary *)protectionSnapshot {return NSThread.isMainThread?[self snapshotForPairs:_pairs revision:_revision]:nil;}
- (BOOL)permitsRestorationOfTrack:(NSDictionary *)track keyKind:(SGAutoDJClaimKeyKind)kind revision:(uint64_t)revision {
    if(!NSThread.isMainThread||revision!=_revision||(kind!=SGAutoDJClaimMode&&kind!=SGAutoDJClaimRecipe))return NO;
    NSArray *key=ClaimTrack(track);if(![self inScope:key])return NO;
    return ![ClaimSets(_pairs)[kind==SGAutoDJClaimMode?@"mode":@"recipe"]containsObject:key];
}
- (NSDictionary *)status {
    if(!NSThread.isMainThread)return @{@"available":@NO,@"reason":@"Main required"};
    NSUInteger retired=0;for(NSDictionary *pair in _pairs.allValues)if([pair[@"phase"]isEqual:@"retired"])++retired;
    NSDictionary *sets=ClaimSets(_pairs);
    return @{@"available":@YES,@"enabled":@(_enabled),@"revision":@(_revision),@"scopeEpoch":@(_scopeEpoch),@"currentPairID":_currentID?:@"",@"futurePairID":_futureID?:@"",@"pairs":@(_pairs.count),@"retiredPairs":@(retired),@"modeTracks":[NSNumber numberWithUnsignedInteger:[sets[@"mode"]count]],@"recipeTracks":[NSNumber numberWithUnsignedInteger:[sets[@"recipe"]count]],@"pairLimit":@(ClaimLimit),@"trackLimit":@(ClaimLimit),@"endedPairs":@(_endedPairs),@"offReleasedPairs":@(_offReleasedPairs),@"releasedFuturePairs":@(_releasedFuturePairs),@"promotions":@(_promotions)};
}
@end
