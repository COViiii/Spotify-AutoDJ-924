#import "SGAutoDJRecipeLease.h"
#include <string.h>

static NSString *const Recipe = @"automix.auto_transition_recipe";
static NSString *const Transaction = @"vitrine.autodj.transaction";
static const NSUInteger Limit = 128;

static BOOL Text(id value, NSUInteger limit, BOOL empty) {
    if (![value isKindOfClass:NSString.class] || [value length] > limit || (!empty && ![value length])) return NO;
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
    return data && data.length <= limit && !memchr(data.bytes, 0, data.length);
}
static NSArray *Identity(id raw) {
    if (![raw isKindOfClass:NSDictionary.class]) return nil;
    NSMutableArray *key = [NSMutableArray array];
    for (NSString *field in @[@"sessionID", @"contextURI", @"uri", @"uid"]) {
        id value = raw[field]; if (!Text(value, 1024, NO)) return nil; [key addObject:[value copy]];
    }
    NSString *uri = key[2];
    if (uri.length != 36 || ![uri hasPrefix:@"spotify:track:"] ||
        [[uri substringFromIndex:14] rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:
            @"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"] invertedSet]].location != NSNotFound) return nil;
    return [key copy];
}
static NSDictionary *Track(id raw, NSUInteger *remaining) {
    NSArray *key = Identity(raw); id map = [raw isKindOfClass:NSDictionary.class] ? raw[@"metadata"] : nil;
    if (!key || ![map isKindOfClass:NSDictionary.class] || [map count] > 4096) return nil;
    NSMutableDictionary *copy = [NSMutableDictionary dictionary]; NSUInteger bytes = 0;
    for (id k in map) {
        id v = map[k]; if (!Text(k, 4096, YES) || !Text(v, 65536, YES)) return nil;
        NSUInteger size = [k lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + [v lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        if (size > 1024 * 1024 - bytes || size > *remaining) return nil;
        bytes += size; *remaining -= size; copy[[k copy]] = [v copy];
    }
    return @{@"sessionID":key[0], @"contextURI":key[1], @"uri":key[2], @"uid":key[3], @"metadata":[copy copy]};
}
static id Value(NSDictionary *track) { return track[@"metadata"][Recipe] ?: NSNull.null; }
static BOOL Clean(NSDictionary *track) { return track && !track[@"metadata"][Transaction]; }

@interface SGRecipeEntry : NSObject
@property(nonatomic, strong) id baseline;
@property(nonatomic, copy) NSString *expected, *previousExpected;
@property(nonatomic) BOOL acknowledged, observed, seenExpected, restoring, restoreAcknowledged, restoreObserved;
@property(nonatomic) BOOL previousAcknowledged, previousObserved, previousSeen;
@property(nonatomic, strong) NSNumber *token;
@end
@implementation SGRecipeEntry @end

@implementation SGAutoDJRecipeLease {
    NSString *_session, *_context;
    NSSet<NSArray *> *_restorationProtected;
    NSMutableDictionary<NSArray *, SGRecipeEntry *> *_owned;
    NSMutableArray<NSArray *> *_order;
    NSMutableSet<NSArray *> *_superseded;
    NSDictionary<NSArray *, NSDictionary *> *_fresh;
    NSMutableDictionary<NSNumber *, NSDictionary *> *_operations;
    NSDictionary *_restorationReceipt;
    NSUInteger _sequence, _endedOwned, _restored, _relinquished;
    BOOL _enabled, _valid, _ended;
}
- (instancetype)init {
    if ((self = [super init])) {
        _owned = [NSMutableDictionary dictionary]; _order = [NSMutableArray array];
        _superseded = [NSMutableSet set]; _fresh = @{}; _operations = [NSMutableDictionary dictionary];
    }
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
    for(NSArray*key in keys){SGRecipeEntry*e=_owned[key];if(!e)continue;e.restoring=YES;e.restoreAcknowledged=NO;e.restoreObserved=NO;}
    return YES;
}
- (void)endContext {
    _restorationProtected=nil; _restorationReceipt=nil;
    _endedOwned += _owned.count; [_owned removeAllObjects]; [_order removeAllObjects];
    [_operations removeAllObjects]; [_superseded removeAllObjects]; _fresh = @{};
    _session = nil; _context = nil; _valid = NO; _enabled = NO; _ended = YES;
}
- (void)remove:(NSArray *)key restored:(BOOL)restored superseded:(BOOL)superseded {
    SGRecipeEntry *e = _owned[key]; if (!e) return;
    NSDictionary *operation=e.token ? _operations[e.token] : nil;
    if(restored && e.restoring && e.restoreAcknowledged && [operation[@"kind"] isEqual:@"restore"] &&
       [operation[@"key"] isEqual:key]) {
        _restorationReceipt=@{@"operationID":[e.token copy],@"kind":@"restore",@"leaseKind":@"recipe",@"outcome":@"restored",
            @"sessionID":key[0],@"contextURI":key[1],@"uri":key[2],@"uid":key[3]};
    }
    if (e.token) [_operations removeObjectForKey:e.token];
    [_owned removeObjectForKey:key]; [_order removeObject:key];
    if (restored) ++_restored;
    else if (superseded) { ++_relinquished; [_superseded addObject:key]; }
}
- (NSDictionary *)restorationReceiptForOperation:(NSDictionary *)operation {
    NSArray *key=Identity(operation);
    if(!key || ![operation[@"kind"] isEqual:@"restore"] ||
       ![operation[@"operationID"] isKindOfClass:NSNumber.class] ||
       ![operation[@"operationID"] isEqual:_restorationReceipt[@"operationID"]] ||
       ![key isEqual:Identity(_restorationReceipt)])return nil;
    return _restorationReceipt;
}
- (NSDictionary *)freshTrack:(NSDictionary *)track {
    if (!_valid) return nil; NSArray *key = Identity(track); return key ? _fresh[key] : nil;
}
- (BOOL)hasConfirmedPublicationForOwnedTrack:(NSDictionary *)track {
    NSArray *key=Identity(track);
    SGRecipeEntry *entry=key ? _owned[key] : nil;
    return entry && entry.acknowledged && entry.observed && !entry.token && !entry.previousExpected;
}
- (BOOL)canReleaseUnappliedOutgoing:(NSDictionary *)track {
    NSArray *key=Identity(track);
    if (!_valid || !_enabled || !key || [_restorationProtected containsObject:key]) return NO;
    SGRecipeEntry *e=_owned[key];
    if (!e || !e.acknowledged || e.observed || e.token || e.restoring || e.seenExpected || e.previousExpected || e.baseline!=NSNull.null) return NO;
    return YES;
}
- (BOOL)releaseUnappliedOutgoing:(NSDictionary *)track {
    if (![self canReleaseUnappliedOutgoing:track]) return NO;
    NSArray *key=Identity(track);
    [_owned removeObjectForKey:key];
    [_order removeObject:key];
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
    [self remove:key restored:NO superseded:YES];
    return YES;
}
- (BOOL)settled:(SGRecipeEntry *)e track:(NSDictionary *)track {
    return e && !e.restoring && e.acknowledged && e.observed && !e.token && Clean(track) && [Value(track) isEqual:e.expected];
}
- (void)finishSetIfSettled:(NSArray *)key {
    SGRecipeEntry *e = _owned[key]; NSDictionary *track = _fresh[key];
    if (!e || e.restoring || !e.acknowledged || !e.observed || !Clean(track) || ![Value(track) isEqual:e.expected]) return;
    if (e.token) [_operations removeObjectForKey:e.token]; e.token = nil; e.previousExpected = nil;
}
- (BOOL)reconcileEnabled:(BOOL)enabled sessionID:(NSString *)sid contextURI:(NSString *)context
                records:(NSArray<NSDictionary *> *)records error:(NSString **)error {
    if (error) *error = nil; _fresh = @{}; _valid = NO; _enabled = enabled;
    if (!Text(sid,1024,NO) || !Text(context,1024,NO) || ![records isKindOfClass:NSArray.class] || records.count > 256) {
        if (error) *error = @"Invalid recipe lease scope or observation set"; return NO;
    }
    NSMutableDictionary *fresh = [NSMutableDictionary dictionary]; NSMutableSet *uids = [NSMutableSet set];
    NSUInteger remaining = 4 * 1024 * 1024;
    for (id raw in records) {
        NSDictionary *track = Track(raw, &remaining); NSArray *key = Identity(track);
        if (!track || ![key[0] isEqual:sid] || ![key[1] isEqual:context] || fresh[key] || [uids containsObject:key[3]]) {
            if (error) *error = @"Recipe records need unique exact identities and complete string metadata"; return NO;
        }
        fresh[key] = track; [uids addObject:key[3]];
    }
    if (_session && (![_session isEqual:sid] || ![_context isEqual:context])) [self endContext];
    _session = [sid copy]; _context = [context copy]; _fresh = [fresh copy];
    _enabled = enabled; _valid = YES; _ended = NO;if(!enabled)_restorationProtected=nil;
    for (NSArray *key in [_order copy]) {
        SGRecipeEntry *e = _owned[key]; NSDictionary *track = _fresh[key]; if (!track) continue;
        id value = Value(track);
        if ([value isEqual:e.expected]) e.seenExpected = YES;
        // Cached publications prove possible application only. They cannot establish
        // authoritative observation, native replacement, or completed restoration.
        if (!Clean(track)) continue;
        if (e.restoring) {
            if ([value isEqual:e.baseline]) {
                e.restoreObserved = YES;
                if (e.restoreAcknowledged) [self remove:key restored:YES superseded:NO];
            } else if (![value isEqual:e.expected] && ![value isEqual:e.previousExpected]) {
                [self remove:key restored:NO superseded:YES];
            }
            continue;
        }
        if ([value isEqual:e.expected]) { e.observed = YES; [self finishSetIfSettled:key]; continue; }
        if (!e.observed && ([value isEqual:e.baseline] || [value isEqual:e.previousExpected])) continue;
        [self remove:key restored:NO superseded:YES];
    }
    return YES;
}
- (NSNumber *)registerOutgoingRecipe:(NSDictionary *)track desiredRecipe:(NSString *)recipe error:(NSString **)error {
    if (error) *error = nil; NSDictionary *fresh = [self freshTrack:track];
    if (!_enabled || !fresh || !Text(recipe,65536,NO)) {
        if (error) *error = @"Recipe lease scope, metadata or desired recipe is unavailable"; return nil;
    }
    NSArray *key = Identity(fresh); SGRecipeEntry *e = _owned[key];
    if ([_superseded containsObject:key]) { if (error) *error = @"Native recipe replacement is preserved"; return nil; }
    if (!Clean(fresh)) { if (error) *error = @"Waiting for authoritative recipe metadata"; return nil; }
    if (e && [self settled:e track:fresh] && [e.expected isEqual:recipe]) return nil;
    if (_operations.count || (e && ![self settled:e track:fresh])) {
        if (error) *error = @"Recipe lease has an unsettled operation"; return nil;
    }
    if (!e) {
        if ([Value(fresh) isEqual:recipe]) return nil; // Borrow an identical native value.
        if (_owned.count + _superseded.count >= Limit) { if (error) *error = @"Recipe ownership limit reached"; return nil; }
        e = [SGRecipeEntry new]; e.baseline = [Value(fresh) copy]; _owned[key] = e; [_order addObject:key];
    } else {
        e.previousExpected = e.expected; e.previousAcknowledged = e.acknowledged;
        e.previousObserved = e.observed; e.previousSeen = e.seenExpected;
    }
    e.expected = [recipe copy]; e.acknowledged = e.observed = e.seenExpected = NO;
    NSNumber *token = @(++_sequence); e.token = token;
    _operations[token] = @{@"key":key, @"kind":@"set"}; return token;
}
- (id)priorRecipeForOwnedTrack:(NSDictionary *)track {
    NSArray *key = Identity(track); return key && _owned[key] ? _owned[key].baseline : nil;
}
- (NSArray<NSDictionary *> *)ownedTrackIdentities {
    NSMutableArray *identities=[NSMutableArray arrayWithCapacity:_owned.count];
    for(NSArray *key in _order)if(key.count==4&&_owned[key])
        [identities addObject:@{@"sessionID":key[0],@"contextURI":key[1],@"uri":key[2],@"uid":key[3]}];
    return [identities copy];
}
- (SGAutoDJRecipeLeaseReadiness)readinessForTrack:(NSDictionary *)track {
    NSDictionary *fresh = [self freshTrack:track]; if (!_enabled || !fresh) return SGAutoDJRecipeLeaseUnknown;
    NSArray *key = Identity(fresh); if ([_superseded containsObject:key]) return SGAutoDJRecipeLeaseVeto;
    SGRecipeEntry *e = _owned[key]; if (!e) return SGAutoDJRecipeLeaseUnknown;
    return [self settled:e track:fresh] ? SGAutoDJRecipeLeaseReady : SGAutoDJRecipeLeaseWaiting;
}
- (void)completeOperationID:(NSNumber *)token outcome:(SGAutoDJRecipeLeaseOutcome)outcome {
    if (![token isKindOfClass:NSNumber.class]) return;
    NSDictionary *op = _operations[token]; if (!op) return; NSArray *key = op[@"key"]; SGRecipeEntry *e = _owned[key];
    if (![e.token isEqual:token]) return;
    BOOL restore = [op[@"kind"] isEqual:@"restore"];
    if (outcome == SGAutoDJRecipeLeaseAcknowledged) {
        if (restore) {
            e.restoreAcknowledged = YES;
            if (e.restoreObserved && Clean(_fresh[key]) && [Value(_fresh[key]) isEqual:e.baseline])
                [self remove:key restored:YES superseded:NO];
        } else {
            e.acknowledged = YES; e.token = nil; [_operations removeObjectForKey:token];
            [self finishSetIfSettled:key];
        }
        // A set ACK releases its transport reservation, but not recipe ownership or
        // readiness. This lets Smart-off clean a possibly applied cached-only set.
        // A restore ACK waits for its baseline echo (or caller-reported deadline).
        return;
    }
    e.token = nil; [_operations removeObjectForKey:token];
    if (restore) e.restoreAcknowledged = NO;
    if (!restore && outcome == SGAutoDJRecipeLeaseRejected && !e.seenExpected) {
        if (e.previousExpected) {
            e.expected = e.previousExpected; e.previousExpected = nil;
            e.acknowledged = e.previousAcknowledged; e.observed = e.previousObserved; e.seenExpected = e.previousSeen;
        } else [self remove:key restored:NO superseded:NO];
    }
    // Unknowns, observed rejected writes and failed restorations retain ownership.
}
- (NSDictionary *)reserveRestorationForKey:(NSArray *)key error:(NSString **)error {
    SGRecipeEntry *e = _owned[key]; NSDictionary *fresh = _fresh[key];
    if (!e) return nil;
    if([_restorationProtected containsObject:key]){if(error)*error=@"Recipe key is protected by an active claim";return nil;}
    if (!_valid || !fresh || _operations.count) {
        if (error) *error = @"Recipe restoration metadata is unavailable or an operation is pending"; return nil;
    }
    id value = Value(fresh);
    BOOL ownValue = [value isEqual:e.expected] || [value isEqual:e.previousExpected];
    // After an unobserved set or failed/unknown restoration, confirming a clean
    // exact baseline is a no-op key write. An active reservation still blocks
    // entry above. Caller owns retry/backoff and the ACK+clean-echo deadline.
    BOOL baselineConfirmation = [value isEqual:e.baseline] &&
        (e.restoring || (!e.observed && Clean(fresh)));
    if (!ownValue && !baselineConfirmation) {
        if (error) *error = @"Waiting for the exact owned recipe before conditional restoration"; return nil;
    }
    NSMutableDictionary *map = [fresh[@"metadata"] mutableCopy];
    if (e.baseline == NSNull.null) [map removeObjectForKey:Recipe]; else map[Recipe] = e.baseline;
    e.restoring = YES; e.restoreAcknowledged = e.restoreObserved = NO;
    NSNumber *token = @(++_sequence); e.token = token; _operations[token] = @{@"key":key, @"kind":@"restore"};
    return @{@"operationID":token,@"kind":@"restore",@"sessionID":fresh[@"sessionID"],@"contextURI":fresh[@"contextURI"],
        @"uri":fresh[@"uri"],@"uid":fresh[@"uid"],@"metadata":[map copy]};
}
- (NSDictionary *)restorationOperationForTrack:(NSDictionary *)track error:(NSString **)error {
    if (error) *error = nil; NSArray *key = Identity(track);
    return key && _owned[key] ? [self reserveRestorationForKey:key error:error] : nil;
}
- (NSDictionary *)nextCleanupOperationWithError:(NSString **)error {
    if (error) *error = nil; if (!_valid || _operations.count) return nil;
    for (NSArray *key in _order) {
        if([_restorationProtected containsObject:key])continue;
        SGRecipeEntry *e = _owned[key]; if (_enabled && !e.restoring) continue;
        NSDictionary *operation = [self reserveRestorationForKey:key error:NULL]; if (operation) return operation;
    }
    return nil;
}
- (NSDictionary *)status {
    NSUInteger cleanup = 0, unavailable = 0, waiting = 0;
    for (NSArray *key in _order) {
        SGRecipeEntry *e = _owned[key];
        if (!_enabled || e.restoring) { ++cleanup; if (!_fresh[key]) ++unavailable; }
        if (![self settled:e track:_fresh[key]]) ++waiting;
    }
    return @{@"enabled":@(_enabled),@"valid":@(_valid),@"ended":@(_ended),@"owned":@(_owned.count),@"limit":@(Limit),@"restorationProtected":@(_restorationProtected.count),
        @"operations":@(_operations.count),@"cleanupPending":@(cleanup),@"cleanupUnavailable":@(unavailable),
        @"waitingAuthoritative":@(waiting),@"superseded":@(_superseded.count),@"restored":@(_restored),
        @"relinquished":@(_relinquished),@"endedOwned":@(_endedOwned)};
}
@end
