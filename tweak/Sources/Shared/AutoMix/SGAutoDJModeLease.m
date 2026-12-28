#import "SGAutoDJModeLease.h"
#include <string.h>
static NSString *const Mode = @"automix.mode";
static NSString *const Transaction = @"vitrine.autodj.transaction";
static const NSUInteger Limit = 128;
static BOOL Text(id x, NSUInteger cap, BOOL empty) {
    if (![x isKindOfClass:NSString.class] || [x length] > cap || (!empty && ![x length])) return NO;
    NSData *d = [x dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
    return d && d.length <= cap && !memchr(d.bytes, 0, d.length);
}
static NSArray *Identity(id track) {
    if (![track isKindOfClass:NSDictionary.class]) return nil;
    NSMutableArray *key = [NSMutableArray array];
    for (NSString *field in @[@"sessionID", @"contextURI", @"uri", @"uid"]) {
        id value = track[field]; if (!Text(value, 1024, NO)) return nil; [key addObject:[value copy]];
    }
    NSString *uri = key[2];
    if (uri.length != 36 || ![uri hasPrefix:@"spotify:track:"] ||
        [[uri substringFromIndex:14] rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"] invertedSet]].location != NSNotFound) return nil;
    return [key copy];
}
static NSDictionary *Track(id raw) {
    NSArray *key = Identity(raw); id map = [raw isKindOfClass:NSDictionary.class] ? raw[@"metadata"] : nil;
    if (!key || ![map isKindOfClass:NSDictionary.class] || [map count] > 4096) return nil;
    NSMutableDictionary *copy = [NSMutableDictionary dictionary]; NSUInteger bytes = 0;
    for (id k in map) {
        id v = map[k]; if (!Text(k,4096,YES) || !Text(v,65536,YES)) return nil;
        bytes += [k lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + [v lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        if (bytes > 1024*1024) return nil; copy[[k copy]] = [v copy];
    }
    NSMutableDictionary *result=[@{@"sessionID":key[0], @"contextURI":key[1], @"uri":key[2], @"uid":key[3], @"metadata":[copy copy]} mutableCopy];
    id canonical=raw[@"canonicalMode"];
    if(canonical) {
        if(![canonical isKindOfClass:NSString.class] || ![@[@"absent",@"auto",@"conflict",@"unknown"] containsObject:canonical])return nil;
        result[@"canonicalMode"]=[canonical copy];
    }
    return [result copy];
}
static BOOL ConflictingMode(NSDictionary *map) {
    for(NSString *key in map) {
        if(([key hasPrefix:@"automix.mode"] && ![key isEqual:Mode]) ||
           [key isEqual:@"fade_in_mode"] || [key isEqual:@"fade_out_mode"] ||
           [key hasSuffix:@".fade_in_mode"] || [key hasSuffix:@".fade_out_mode"]) return YES;
    }
    return NO;
}
@interface SGModeEntry : NSObject
@property(nonatomic) BOOL acknowledged, observed, everObserved, seenAuto, restoring, needsCleanup, consumedObserved, restoreAcknowledged, restoreObserved, consumedHistory, incoming;
@property(nonatomic,strong) NSNumber *token;
@property(nonatomic,strong) NSNumber *interruptedAcknowledgment;
@property(nonatomic) BOOL retriedIncoming;
@property(nonatomic,copy) NSString *consumedRecipe;
@end
@implementation SGModeEntry
@end
@implementation SGAutoDJModeLease {
    NSString *_session, *_context;
    NSSet<NSArray *> *_restorationProtected;
    NSMutableDictionary<NSArray *, SGModeEntry *> *_owned;
    NSMutableSet<NSArray *> *_superseded;
    NSDictionary<NSArray *, NSDictionary *> *_fresh;
    NSMutableDictionary<NSNumber *, NSDictionary *> *_operations;
    NSDictionary *_restorationReceipt;
    NSUInteger _sequence, _endedOwned, _restored, _relinquished;
    BOOL _enabled, _valid, _ended;
}
- (instancetype)init {
    if ((self=[super init])) { _owned=[NSMutableDictionary dictionary]; _superseded=[NSMutableSet set];
        _fresh=@{}; _operations=[NSMutableDictionary dictionary]; }
    return self;
}
- (BOOL)setRestorationProtectedTracks:(NSArray<NSDictionary *> *)identities error:(NSString **)error {
    if(error)*error=nil;
    if(![identities isKindOfClass:NSArray.class] || identities.count>Limit || (identities.count&&(!_valid||!_enabled))) {
        if(error)*error=@"Invalid restoration protection scope or bound";return NO;
    }
    NSMutableSet *replacement=[NSMutableSet set];
    for(id raw in identities) {
        NSArray *key=Identity(raw);
        if(!key || ![key[0] isEqual:_session] || ![key[1] isEqual:_context] || [replacement containsObject:key] || _owned[key].restoring) {
            if(error)*error=@"Protection needs unique exact identities in the current scope";return NO;
        }
        [replacement addObject:key];
    }
    _restorationProtected=[replacement copy];return YES;
}
- (BOOL)requestRestorationForTracks:(NSArray<NSDictionary *> *)identities error:(NSString **)error {
    if(error)*error=nil;
    if(![identities isKindOfClass:NSArray.class]||identities.count>Limit||_operations.count){if(error)*error=@"Cleanup intent requires bounded identities and no pending operation";return NO;}
    NSMutableSet *keys=[NSMutableSet set];
    for(id raw in identities){NSArray*key=Identity(raw);if(!key||![key[0]isEqual:_session]||![key[1]isEqual:_context]||[keys containsObject:key]||[_restorationProtected containsObject:key]){if(error)*error=@"Cleanup intent requires unprotected exact scope identities";return NO;}[keys addObject:key];}
    for(NSArray*key in keys){SGModeEntry*e=_owned[key];if(!e)continue;e.restoring=YES;e.restoreAcknowledged=NO;e.restoreObserved=NO;}
    return YES;
}
- (void)endContext {
    _restorationProtected=nil; _restorationReceipt=nil;
    _endedOwned += _owned.count; [_owned removeAllObjects]; [_operations removeAllObjects];
    [_superseded removeAllObjects]; _fresh=@{}; _session=nil; _context=nil; _valid=NO; _enabled=NO; _ended=YES;
}
- (void)remove:(NSArray *)key restored:(BOOL)restored {
    SGModeEntry *e=_owned[key];
    NSDictionary *operation=e.token ? _operations[e.token] : nil;
    if(restored && e.restoring && e.restoreAcknowledged && [operation[@"kind"] isEqual:@"restore"] &&
       [operation[@"key"] isEqual:key]) {
        _restorationReceipt=@{@"operationID":[e.token copy],@"kind":@"restore",@"leaseKind":@"mode",@"outcome":@"restored",
            @"sessionID":key[0],@"contextURI":key[1],@"uri":key[2],@"uid":key[3]};
    }
    if(e.token) [_operations removeObjectForKey:e.token];
    [_owned removeObjectForKey:key]; if(restored) ++_restored; else { ++_relinquished; [_superseded addObject:key]; }
}
- (NSDictionary *)restorationReceiptForOperation:(NSDictionary *)operation {
    NSArray *key=Identity(operation);
    if(!key || ![operation[@"kind"] isEqual:@"restore"] ||
       ![operation[@"operationID"] isKindOfClass:NSNumber.class] ||
       ![operation[@"operationID"] isEqual:_restorationReceipt[@"operationID"]] ||
       ![key isEqual:Identity(_restorationReceipt)])return nil;
    return _restorationReceipt;
}
- (BOOL)reconcileEnabled:(BOOL)enabled sessionID:(NSString *)sid contextURI:(NSString *)context records:(NSArray<NSDictionary *> *)records error:(NSString **)error {
    return [self reconcileEnabled:enabled sessionID:sid contextURI:context records:records consumedOutgoingTrack:nil expectedRecipe:nil error:error];
}
- (BOOL)consumed:(SGModeEntry *)entry track:(NSDictionary *)track {
    NSDictionary *map=track[@"metadata"];
    return entry.consumedRecipe && map && !map[Mode] && !map[Transaction] && !ConflictingMode(map) &&
        [map[@"automix.auto_transition_recipe"] isEqual:entry.consumedRecipe];
}
- (BOOL)restored:(SGModeEntry *)entry track:(NSDictionary *)track {
    NSDictionary *map=track[@"metadata"];
    return map && !map[Mode] && !map[Transaction] && !ConflictingMode(map) &&
        (!entry.consumedHistory || [track[@"canonicalMode"] isEqual:@"absent"]);
}
- (BOOL)reconcileEnabled:(BOOL)enabled sessionID:(NSString *)sid contextURI:(NSString *)context records:(NSArray<NSDictionary *> *)records consumedOutgoingTrack:(NSDictionary *)currentTrack expectedRecipe:(NSString *)recipe error:(NSString **)error {
    if(error)*error=nil;
    _fresh=@{}; _valid=NO; _enabled=enabled;
    if(!Text(sid,1024,NO)||!Text(context,1024,NO)||![records isKindOfClass:NSArray.class]||records.count>256) {
        if(error)*error=@"Invalid lease scope or observation set"; return NO;
    }
    NSMutableDictionary *fresh=[NSMutableDictionary dictionary]; NSMutableSet *uids=[NSMutableSet set];
    for(id raw in records) {
        NSDictionary *track=Track(raw); NSArray *key=Identity(track);
        if(!track || ![key[0] isEqual:sid] || ![key[1] isEqual:context] || fresh[key] || [uids containsObject:key[3]]) {
            if(error)*error=@"Lease records need unique exact identities and complete string metadata"; return NO;
        }
        fresh[key]=track; [uids addObject:key[3]];
    }
    NSArray *consumedKey=nil; BOOL promotion=NO;
    if(currentTrack || recipe) {
        NSDictionary *hint=Track(currentTrack); consumedKey=Identity(hint); NSDictionary *map=hint[@"metadata"];
        NSDictionary *supplied=consumedKey ? fresh[consumedKey] : nil;
        BOOL common=hint && [supplied[@"metadata"] isEqual:map] && !map[Mode] && !map[Transaction] &&
            !ConflictingMode(map) && ![supplied[@"canonicalMode"] isEqual:@"conflict"];
        if(!recipe) {
            id role=[currentTrack isKindOfClass:NSDictionary.class] ? currentTrack[@"promotedIncoming"] : nil;
            SGModeEntry *entry=consumedKey ? _owned[consumedKey] : nil;
            promotion=common && [role isKindOfClass:NSNumber.class] && [role isEqual:@YES] &&
                [_session isEqual:sid] && [_context isEqual:context] && entry.incoming && entry.acknowledged &&
                entry.everObserved && !entry.token && !entry.restoring && [supplied[@"canonicalMode"] isEqual:@"auto"];
        }
        BOOL recipeProof=recipe && common && Text(recipe,65536,NO) && [map[@"automix.auto_transition_recipe"] isEqual:recipe];
        if(!promotion && !recipeProof) {
            if(error)*error=@"Consumption needs an exact clean owned recipe, or ACKed incoming promotion with canonical auto"; return NO;
        }
    }
    if(_session && (![_session isEqual:sid] || ![_context isEqual:context])) [self endContext];
    _session=[sid copy]; _context=[context copy]; _fresh=[fresh copy]; _valid=YES; _enabled=enabled; _ended=NO;if(!enabled)_restorationProtected=nil;
    if(consumedKey && _owned[consumedKey]) {
        _owned[consumedKey].consumedHistory=YES;
        if(!promotion)_owned[consumedKey].consumedRecipe=[recipe copy];
    }
    for(NSArray *key in [_owned.allKeys copy]) {
        SGModeEntry *e=_owned[key]; NSDictionary *track=_fresh[key]; if(!track)continue;
        id mode=track[@"metadata"][Mode];
        if(ConflictingMode(track[@"metadata"]) || [track[@"canonicalMode"] isEqual:@"conflict"]) { [self remove:key restored:NO]; continue; }
        if([mode isEqual:@"auto"])e.seenAuto=YES;
        // Cached publication precedes authoritative commit. The native bridge strips
        // this admission nonce only from the authoritative copy; do not settle from it.
        if(track[@"metadata"][Transaction])continue;
        if(e.restoring && !mode) {
            e.restoreObserved=[self restored:e track:track];
            if(e.restoreAcknowledged && e.restoreObserved) [self remove:key restored:YES];
            continue;
        }
        if([self consumed:e track:track]) {
            e.consumedObserved=YES;
            if(e.acknowledged && !e.restoring) {
                e.needsCleanup=NO;
                if(e.token) { [_operations removeObjectForKey:e.token]; e.token=nil; }
            }
            continue;
        }
        if([mode isEqual:@"auto"]) {
            e.observed=YES; e.everObserved=YES;
            if(e.acknowledged && !e.restoring)e.needsCleanup=NO;
            if(e.acknowledged && !e.restoring && e.token) { [_operations removeObjectForKey:e.token]; e.token=nil; }
            continue;
        }
        // Native current-track consumption can outlive the recipe itself (e.g. its
        // separate lease restores first). Keep mode ownership for canonical cleanup;
        // this historical exception never authorizes readiness or settles a SET.
        if(!mode && e.consumedHistory) { e.consumedObserved=NO; continue; }
        // A temporarily unavailable canonical projection is not evidence of a native
        // override when the current projection has consumed/omitted mode.
        if(!mode && [track[@"canonicalMode"] isEqual:@"unknown"])continue;
        // Absent before first echo can be subscription lag, including after a timeout.
        if(mode || e.everObserved) [self remove:key restored:NO];
    }
    return YES;
}
- (NSDictionary *)freshTrack:(NSDictionary *)track {
    if(!_valid)return nil; NSArray *key=Identity(track); return key ? _fresh[key] : nil;
}
- (SGAutoDJModeLeaseReadiness)readinessForTrack:(NSDictionary *)track {
    NSDictionary *fresh=[self freshTrack:track]; if(!fresh || !_enabled)return SGAutoDJModeLeaseUnknown;
    NSArray *key=Identity(fresh); if([_superseded containsObject:key] || ConflictingMode(fresh[@"metadata"]) || [fresh[@"canonicalMode"] isEqual:@"conflict"])return SGAutoDJModeLeaseVeto;
    if(fresh[@"metadata"][Transaction])return SGAutoDJModeLeaseWaiting;
    id mode=fresh[@"metadata"][Mode]; if(mode && ![mode isEqual:@"auto"])return SGAutoDJModeLeaseVeto;
    SGModeEntry *e=_owned[key];
    if(e)return e.acknowledged && e.observed && !e.restoring && !e.token && [mode isEqual:@"auto"] ? SGAutoDJModeLeaseReady : SGAutoDJModeLeaseWaiting;
    return [mode isEqual:@"auto"] ? SGAutoDJModeLeaseReady : SGAutoDJModeLeaseWaiting;
}
- (NSDictionary *)reserve:(NSArray *)key kind:(NSString *)kind {
    if([kind isEqual:@"restore"]&&[_restorationProtected containsObject:key])return nil;
    SGModeEntry *e=_owned[key]; NSDictionary *fresh=_fresh[key];
    NSMutableDictionary *map=[fresh[@"metadata"] mutableCopy];
    if([kind isEqual:@"restore"]) { [map removeObjectForKey:Mode]; e.restoring=YES; e.restoreAcknowledged=NO; e.restoreObserved=NO; }
    else { map[Mode]=@"auto"; e.acknowledged=NO; e.observed=NO; e.consumedObserved=NO; }
    NSNumber *token=@(++_sequence); e.token=token;
    NSDictionary *op=@{@"operationID":token,@"kind":kind,@"sessionID":fresh[@"sessionID"],@"contextURI":fresh[@"contextURI"],
        @"uri":fresh[@"uri"],@"uid":fresh[@"uid"],@"metadata":[map copy]};
    _operations[token]=@{@"key":key,@"kind":kind}; return op;
}
- (NSDictionary *)restorationOperationForTrack:(NSDictionary *)track error:(NSString **)error {
    if(error)*error=nil;NSDictionary *supplied=Track(track);NSArray *key=Identity(supplied);
    SGModeEntry *entry=key?_owned[key]:nil;if(!entry)return nil;
    if([_restorationProtected containsObject:key]){if(error)*error=@"Mode key is protected by an active claim";return nil;}
    NSDictionary *fresh=_fresh[key];
    if(!_valid || !fresh || ![supplied isEqual:fresh] || _operations.count) {
        if(error)*error=@"Targeted mode restoration needs exact fresh metadata and no pending operation";return nil;
    }
    NSDictionary *map=fresh[@"metadata"];id mode=map[Mode];
    BOOL restorable=[mode isEqual:@"auto"] || (!mode && (entry.restoring || entry.consumedHistory));
    if(!restorable || ConflictingMode(map) || [fresh[@"canonicalMode"]isEqual:@"conflict"]) {
        if(error)*error=@"Waiting for exact owned mode before conditional restoration";return nil;
    }
    return [self reserve:key kind:@"restore"];
}
- (NSDictionary *)nextOperationForIncomingTrack:(NSDictionary *)track error:(NSString **)error {
    if(error)*error=nil; if(!_valid || _operations.count)return nil;
    for(NSArray *key in _owned) {
        if([_restorationProtected containsObject:key])continue;
        SGModeEntry *e=_owned[key];
        BOOL dirtyUnknown=e.needsCleanup && _fresh[key][@"metadata"][Transaction];
        NSDictionary *map=_fresh[key][@"metadata"];
        BOOL restorable=[map[Mode] isEqual:@"auto"] || (!map[Mode] && (e.restoring || e.consumedHistory));
        if((_enabled && !e.restoring && !dirtyUnknown) || !_fresh[key] || !restorable)continue;
        return [self reserve:key kind:@"restore"];
    }
    if(!_enabled)return nil;
    // An earlier cancellation may have lost its ACK even though the authoritative
    // auto mode arrived. Confirm it using the CURRENT complete map, retaining its
    // original absent baseline. Recover outgoing as well as incoming ownership.
    for(NSArray *key in _owned) {
        if([_restorationProtected containsObject:key])continue;
        SGModeEntry *e=_owned[key]; NSDictionary *fresh=_fresh[key];
        if(!e.acknowledged && !e.restoring &&
           ((e.observed && [fresh[@"metadata"][Mode] isEqual:@"auto"] && !fresh[@"metadata"][Transaction]) ||
            (e.consumedObserved && [self consumed:e track:fresh])))
            return [self reserve:key kind:@"set"];
    }
    NSDictionary *fresh=[self freshTrack:track]; if(!fresh){if(error)*error=@"Incoming metadata is unavailable";return nil;}
    NSArray *key=Identity(fresh);
    if([_superseded containsObject:key] || ConflictingMode(fresh[@"metadata"]) || [fresh[@"canonicalMode"] isEqual:@"conflict"] || (fresh[@"metadata"][Mode] && ![fresh[@"metadata"][Mode] isEqual:@"auto"])) {
        if(error)*error=@"Explicit or superseding native mode is preserved";return nil;
    }
    if(_owned[key]) { _owned[key].incoming=YES; return nil; }
    if([fresh[@"metadata"][Mode] isEqual:@"auto"])return nil;
    if([fresh[@"canonicalMode"] isEqual:@"unknown"]) { if(error)*error=@"Unknown canonical incoming mode cannot supply an absent baseline";return nil; }
    if(_owned.count+_superseded.count>=Limit){if(error)*error=@"Mode lease ownership limit reached";return nil;}
    _owned[key]=[SGModeEntry new]; _owned[key].incoming=YES; return [self reserve:key kind:@"set"];
}
- (BOOL)incomingRetryExhaustedForTrack:(NSDictionary *)track {
    NSDictionary *fresh=[self freshTrack:track];
    if (!_enabled || !fresh || ![fresh[@"canonicalMode"] isEqual:@"absent"]) return NO;
    SGModeEntry *entry=_owned[Identity(fresh)];
    return entry.retriedIncoming && !entry.token && !entry.seenAuto && !entry.restoring;
}
- (NSDictionary *)retryUnobservedIncomingOperation:(NSDictionary *)operation {
    if (!_valid || !_enabled || _operations.count || ![operation[@"kind"] isEqual:@"set"]) return nil;
    NSArray *key=Identity(operation);
    SGModeEntry *entry=key ? _owned[key] : nil;
    if (!entry.incoming || entry.retriedIncoming || entry.seenAuto || entry.consumedHistory ||
        entry.restoring || entry.token || !entry.needsCleanup || [_restorationProtected containsObject:key] ||
        ![entry.interruptedAcknowledgment isEqual:operation[@"operationID"]]) return nil;
    NSDictionary *fresh=_fresh[key], *map=fresh[@"metadata"];
    if (![fresh[@"canonicalMode"] isEqual:@"absent"] || !map || map[Mode] ||
        map[Transaction] || ConflictingMode(map)) return nil;
    NSMutableDictionary *expected=[map mutableCopy];
    expected[Mode]=@"auto";
    if (![expected isEqual:operation[@"metadata"]]) return nil;
    entry.retriedIncoming=YES;
    entry.interruptedAcknowledgment=nil;
    return [self reserve:key kind:@"set"];
}
- (void)completeOperationID:(NSNumber *)token outcome:(SGAutoDJModeLeaseOutcome)outcome {
    if(![token isKindOfClass:NSNumber.class])return;
    NSDictionary *op=_operations[token]; if(!op)return; NSArray *key=op[@"key"]; SGModeEntry *e=_owned[key];
    if(![e.token isEqual:token])return;
    BOOL restore=[op[@"kind"] isEqual:@"restore"];
    if(outcome==SGAutoDJModeLeaseAcknowledged) {
        if(restore) {
            e.restoreAcknowledged=YES;
            if(e.restoreObserved && [self restored:e track:_fresh[key]]) [self remove:key restored:YES];
            return;
        }
        e.acknowledged=YES;
        BOOL cleanAuto=e.observed && [_fresh[key][@"metadata"][Mode] isEqual:@"auto"] && !_fresh[key][@"metadata"][Transaction];
        BOOL cleanConsumed=e.consumedObserved && [self consumed:e track:_fresh[key]];
        if(!cleanAuto && !cleanConsumed)return;
        e.needsCleanup=NO;
    }
    e.token=nil; [_operations removeObjectForKey:token];
    if(outcome==SGAutoDJModeLeaseUnknownOutcome) {
        if(restore)e.restoreAcknowledged=NO;
        else {
            if (e.acknowledged && e.incoming && !e.seenAuto && !e.retriedIncoming)
                e.interruptedAcknowledgment=token;
            e.acknowledged=NO; e.needsCleanup=YES;
        }
    }
    // Rejection of a retry says nothing about the original write. Keep its
    // baseline available for cleanup if a delayed echo arrives.
    if(outcome==SGAutoDJModeLeaseRejected && !restore && !e.seenAuto && !e.retriedIncoming) [_owned removeObjectForKey:key];
    // Unknown, restore ACK/rejection, and observed-but-rejected writes keep ownership.
    // Only a fresh absent-mode echo can complete restoration.
}
- (BOOL)confirmCanonicalRestorationForOperationID:(NSNumber *)token currentTrack:(NSDictionary *)raw {
    if(_enabled || !_valid || ![token isKindOfClass:NSNumber.class])return NO;
    NSDictionary *track=Track(raw);NSArray *key=Identity(track);NSDictionary *operation=_operations[token];
    SGModeEntry *entry=key ? _owned[key] : nil;NSDictionary *fresh=key ? _fresh[key] : nil;
    NSDictionary *map=track[@"metadata"];
    if(!track || ![track isEqual:fresh] || ![operation[@"key"] isEqual:key] ||
       ![operation[@"kind"] isEqual:@"restore"] || !entry || ![entry.token isEqual:token] ||
       !entry.restoring || !entry.restoreAcknowledged || !entry.incoming ||
       !entry.acknowledged || !entry.everObserved ||
       ![track[@"canonicalMode"] isEqual:@"absent"] || map[Transaction] ||
       ![map[Mode] isEqual:@"auto"] || ConflictingMode(map))return NO;
    // The immutable current-source projection can retain a generated auto value
    // after canonical Context restoration. Retire only this MODE lease; preserve
    // that projection and unrelated unresolved native transaction aliases.
    [self remove:key restored:YES];return YES;
}
- (BOOL)hasConfirmedPublicationForOwnedTrack:(NSDictionary *)track {
    NSArray *key=Identity(track);
    SGModeEntry *entry=key ? _owned[key] : nil;
    return entry && entry.acknowledged && entry.everObserved && entry.incoming &&
        !entry.token && !entry.consumedHistory;
}
- (BOOL)canReleaseUnappliedOutgoing:(NSDictionary *)track operation:(NSNumber *)token {
    NSArray *key=Identity(track);
    if (!_valid || !_enabled || !key || [_restorationProtected containsObject:key]) return NO;
    SGModeEntry *e=_owned[key];
    if (!token || ![e.token isEqual:token] || ![_operations[token][@"kind"] isEqual:@"outgoing"]) return NO;
    if (!e || !e.acknowledged || e.observed || e.restoring || e.incoming || e.everObserved || e.seenAuto || e.consumedHistory || e.interruptedAcknowledgment) return NO;
    return YES;
}
- (BOOL)releaseUnappliedOutgoing:(NSDictionary *)track operation:(NSNumber *)token {
    if (![self canReleaseUnappliedOutgoing:track operation:token]) return NO;
    NSArray *key=Identity(track);
    [_operations removeObjectForKey:token];
    [_owned removeObjectForKey:key];
    ++_relinquished;
    return YES;
}
- (BOOL)retireRemovedTrack:(NSDictionary *)track {
    NSArray *key=Identity(track);
    if (!_valid || !_enabled || !key || _operations.count ||
        ![key[0] isEqual:_session] || ![key[1] isEqual:_context] ||
        [_restorationProtected containsObject:key] || ![self hasConfirmedPublicationForOwnedTrack:track])
        return NO;
    for (NSArray *visible in _fresh) if ([visible[3] isEqual:key[3]]) return NO;
    [self remove:key restored:NO];
    return YES;
}
- (id)priorModeForOwnedTrack:(NSDictionary *)track {
    NSArray *key=Identity(track); return key && _owned[key] ? NSNull.null : nil;
}
- (NSArray<NSDictionary *> *)ownedTrackIdentities {
    NSMutableArray *identities=[NSMutableArray arrayWithCapacity:_owned.count];
    for(NSArray *key in _owned)if(key.count==4)
        [identities addObject:@{@"sessionID":key[0],@"contextURI":key[1],@"uri":key[2],@"uid":key[3]}];
    return [identities copy];
}
- (NSNumber *)registerOutgoingModeWhenRecipeSubmitted:(NSDictionary *)track error:(NSString **)error {
    if(error)*error=nil; NSDictionary *fresh=[self freshTrack:track];
    if(!_enabled || !fresh){if(error)*error=@"Outgoing lease scope or metadata unavailable";return nil;}
    NSArray *key=Identity(fresh); id mode=fresh[@"metadata"][Mode];
    if([_superseded containsObject:key] || ConflictingMode(fresh[@"metadata"]) || [fresh[@"canonicalMode"] isEqual:@"conflict"] || (mode && ![mode isEqual:@"auto"])) {if(error)*error=@"Explicit outgoing native mode is preserved";return nil;}
    SGModeEntry *entry=_owned[key];
    if(entry) {
        if(entry.restoring || entry.token || fresh[@"metadata"][Transaction]) {
            if(error)*error=@"Owned outgoing mode is awaiting authoritative settlement"; return nil;
        }
        BOOL canonicalAuto=entry.consumedHistory && !mode && [fresh[@"canonicalMode"] isEqual:@"auto"];
        if(entry.acknowledged && (entry.observed || (entry.consumedObserved && [self consumed:entry track:fresh]) || canonicalAuto))return nil;
        // A separate recipe cleanup may remove the old exact recipe proof. Preserve
        // the established baseline, but bind the new outgoing write to a new ACK.
        if(entry.consumedHistory && !mode && ([fresh[@"canonicalMode"] isEqual:@"auto"] || [fresh[@"canonicalMode"] isEqual:@"absent"])) {
            if([_restorationProtected containsObject:key]){if(error)*error=@"Protected mode cannot start outgoing recovery";return nil;}
            return [self reserve:key kind:@"outgoing"][@"operationID"];
        }
        if(error)*error=@"Owned outgoing mode is awaiting authoritative settlement"; return nil;
    }
    if(fresh[@"metadata"][Transaction]){if(error)*error=@"Outgoing mode has an uncommitted native transaction";return nil;}
    if([mode isEqual:@"auto"] || (!mode && [fresh[@"canonicalMode"] isEqual:@"auto"]))return nil;
    if(!mode && [fresh[@"canonicalMode"] isEqual:@"unknown"]) { if(error)*error=@"Unknown canonical outgoing mode cannot supply an absent baseline";return nil; }
    if(_owned.count+_superseded.count>=Limit || _operations.count){if(error)*error=@"Mode lease ownership limit or pending operation";return nil;}
    _owned[key]=[SGModeEntry new]; return [self reserve:key kind:@"outgoing"][@"operationID"];
}
- (NSDictionary *)status {
    NSUInteger pending=0,unavailable=0;
    for(NSArray *key in _owned) {
        SGModeEntry *e=_owned[key]; if(!_enabled || e.restoring || e.needsCleanup){++pending;if(!_fresh[key])++unavailable;}
    }
    return @{@"enabled":@(_enabled),@"valid":@(_valid),@"ended":@(_ended),@"owned":@(_owned.count),@"limit":@(Limit),@"restorationProtected":@(_restorationProtected.count),
        @"superseded":@(_superseded.count),@"operations":@(_operations.count),@"cleanupPending":@(pending),@"cleanupUnavailable":@(unavailable),
        @"endedOwned":@(_endedOwned),@"restored":@(_restored),@"relinquished":@(_relinquished)};
}
@end
