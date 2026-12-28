// Foundation-only async native transport/occurrence tests. No Spotify runtime or network.
#import <Foundation/Foundation.h>
#import <CommonCrypto/CommonDigest.h>
#import "SGAutoDJStreamingRuntime.h"
#include <string.h>

static unsigned checks, failures;
static NSString *const RecipeKey = @"automix.auto_transition_recipe";
static NSString *const ModeKey = @"automix.mode";
static NSString *const TransactionKey = @"vitrine.autodj.transaction";
static NSString *const OutURI = @"spotify:track:0123456789ABCDEFGHIJKL";
static NSString *const InURI = @"spotify:track:abcdefghijklmnopqrstuv";
static void check(BOOL yes, const char *name) {
    ++checks; if (!yes) { ++failures; fprintf(stderr, "FAIL %s\n", name); }
}
static void pump(double seconds) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    do { @autoreleasepool { [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:until]; } }
    while ([until timeIntervalSinceNow] > 0);
}
static BOOL waitFor(BOOL (^predicate)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2];
    while (!predicate() && deadline.timeIntervalSinceNow > 0) pump(.005);
    return predicate();
}

// Independent fixture writer and request inspection; no production wire helpers are called.
static void vi(NSMutableData *d, uint64_t x) {
    do { uint8_t b = x & 127; x >>= 7; if (x) b |= 128; [d appendBytes:&b length:1]; } while (x);
}
static void integer(NSMutableData *d, unsigned f, uint64_t x) { vi(d, f * 8); vi(d, x); }
static void bytes(NSMutableData *d, unsigned f, NSData *x) { vi(d, f * 8 + 2); vi(d, x.length); [d appendData:x]; }
static void text(NSMutableData *d, unsigned f, NSString *s) { bytes(d, f, [s dataUsingEncoding:NSUTF8StringEncoding]); }
static void real32(NSMutableData *d, unsigned f, float x) {
    vi(d, f * 8 + 5); uint32_t u; memcpy(&u, &x, 4);
    uint8_t b[] = {(uint8_t)u, (uint8_t)(u >> 8), (uint8_t)(u >> 16), (uint8_t)(u >> 24)};
    [d appendBytes:b length:4];
}
// Genuine resolved header + typed Any, with independently encoded Mixability booleans.
static NSData *mixabilityForPair(int a, int b, NSString *outgoing, NSString *incoming) {
    NSMutableData *group = [NSMutableData data], *result = [NSMutableData data]; integer(group, 1, 219);
    NSArray *uris = @[outgoing, incoming]; int values[] = {a, b};
    for (unsigned i = 0; i < 2; ++i) {
        NSMutableData *entity = [NSMutableData data], *header = [NSMutableData data], *any = [NSMutableData data], *body = [NSMutableData data];
        text(entity, 1, uris[i]); integer(header, 1, 1); integer(header, 3, 200); integer(header, 4, 0); bytes(entity, 2, header);
        if (values[i] >= 0) {
            text(any, 1, @"type.googleapis.com/spotify.playlistmixing.extensions.mixability.Mixability");
            integer(body, 1, values[i]); bytes(any, 2, body); bytes(entity, 3, any);
        }
        bytes(group, 2, entity);
    }
    bytes(result, 1, group); return result;
}
static NSData *mixabilityResponse(int a, int b, NSString *incoming) {
    return mixabilityForPair(a,b,OutURI,incoming?:InURI);
}
static NSData *computedForPair(NSString *outgoing,NSString *incoming) {
    NSMutableData *o = [NSMutableData data], *p = [NSMutableData data], *cp = [NSMutableData data];
    integer(o, 3, 180000); integer(o, 4, 0); integer(o, 5, 8000);
    real32(o, 6, 1); real32(o, 7, 1); integer(o, 8, 16); integer(o, 9, 1);
    text(o, 10, outgoing); text(o, 11, incoming); real32(o, 16, 120); real32(o, 17, 120);
    integer(p, 1, 7); integer(p, 2, 3); bytes(cp, 1, p); real32(cp, 2, .8f);
    NSMutableData *t = [NSMutableData data], *ts = [NSMutableData data], *r = [NSMutableData data];
    bytes(t, 1, o); real32(t, 2, .9f); bytes(t, 3, cp); bytes(ts, 1, t); bytes(r, 1, ts); return r;
}
static NSData *computedResponse(void) { return computedForPair(OutURI,InURI); }
static NSData *contextResult(unsigned errorCode, NSString *reason) {
    NSMutableData *d = [NSMutableData data]; integer(d, 1, errorCode); if (reason) text(d, 2, reason); return d;
}
static uint64_t take(NSData *d, NSUInteger *position) {
    const uint8_t *p = d.bytes; uint64_t x = 0;
    for (unsigned shift = 0; shift < 64 && *position < d.length; shift += 7) {
        uint8_t b = p[(*position)++]; x |= (uint64_t)(b & 127) << shift; if (!(b & 128)) break;
    }
    return x;
}
static NSDictionary<NSNumber *, NSArray *> *inspect(NSData *d) {
    NSMutableDictionary *fields = [NSMutableDictionary dictionary]; NSUInteger pos = 0;
    while (pos < d.length) {
        uint64_t tag = take(d, &pos); unsigned wire = tag & 7; id value;
        if (wire == 0) value = @(take(d, &pos));
        else {
            NSUInteger length = wire == 2 ? (NSUInteger)take(d, &pos) : wire == 1 ? 8 : 4;
            if (length > d.length - pos) break;
            value = [d subdataWithRange:NSMakeRange(pos, length)]; pos += length;
        }
        NSNumber *field = @(tag >> 3); NSMutableArray *list = fields[field];
        if (!list) { list = [NSMutableArray array]; fields[field] = list; } [list addObject:value];
    }
    return fields;
}
static NSString *utf8(NSData *d) { return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding]; }
static NSDictionary *update(NSData *d) {
    NSDictionary *root = inspect(d), *track = inspect([root[@2] firstObject]);
    NSMutableDictionary *metadata = [NSMutableDictionary dictionary];
    for (NSData *entryBytes in track[@3]) {
        NSDictionary *entry = inspect(entryBytes); NSString *key = utf8([entry[@1] firstObject]);
        NSString *value = utf8([entry[@2] firstObject]); if (key && value) metadata[key] = value;
    }
    return @{@"sessionID":utf8([root[@1] firstObject]) ?: @"", @"uri":utf8([track[@1] firstObject]) ?: @"",
             @"uid":utf8([track[@2] firstObject]) ?: @"", @"metadata":metadata};
}

@interface Counter : NSObject
@property unsigned acquisitions, cancellations, deallocations;
@end
@implementation Counter @end
@interface Lifetime : NSObject <SGAutoDJNativeLifetime>
@property(nonatomic, strong) Counter *counter;
@property(nonatomic, copy) void (^onCancel)(void);
@property(nonatomic) BOOL cancelled;
@end
// Legacy transport lifetime: no optional acquire selector, cancellation is immediate.
@implementation Lifetime
- (void)cancel {
    if (_cancelled) return;
    _cancelled = YES; ++_counter.cancellations; if (_onCancel) _onCancel();
}
- (void)dealloc { [self cancel]; ++_counter.deallocations; }
@end
// Mirrors SPTEsperantoLifetimeImpl: acquire sets its gate; cancel and dealloc are
// inert before acquire, and an acquired lifetime invokes cancellation at most once.
@interface AcquiredLifetime : Lifetime
@property(nonatomic) BOOL acquired;
@property(nonatomic, copy) void (^onAcquire)(void);
@end
@implementation AcquiredLifetime
- (void)acquire { ++self.counter.acquisitions; _acquired = YES; if (_onAcquire) _onAcquire(); }
- (void)cancel { if (_acquired) [super cancel]; }
@end
@interface Call : NSObject
@property(nonatomic, copy) NSString *service, *method;
@property(nonatomic, copy) NSData *payload;
@property(nonatomic, copy) void (^reply)(NSData *);
@property(nonatomic, weak) Lifetime *lifetime;
@property(nonatomic, strong) Counter *counter;
@end
@implementation Call @end
@interface Transport : NSObject <SGAutoDJNativeTransport>
@property(nonatomic, strong) NSMutableArray<Call *> *calls, *fetchCalls;
@property(nonatomic) BOOL manualFetch;
@property(nonatomic) BOOL legacyLifetime;
@end
@implementation Transport
- (instancetype)init { if ((self = [super init])) { _calls = [NSMutableArray array]; _fetchCalls = [NSMutableArray array]; } return self; }
- (id)callSingle:(NSString *)service method:(NSString *)method payload:(NSData *)payload onResponse:(void (^)(NSData *))reply {
    check(NSThread.isMainThread, "all transport calls on main thread");
    Call *call = [Call new]; call.service = service; call.method = method; call.payload = payload; call.reply = reply;
    call.counter = [Counter new]; Lifetime *lifetime = _legacyLifetime ? [Lifetime new] : [AcquiredLifetime new]; lifetime.counter = call.counter;
    call.lifetime = lifetime;
    if ([method isEqual:@"Fetch"]) {
        [_fetchCalls addObject:call];
        // Synchronous native reply still enters the runtime's main-queue response guard.
        if (!_manualFetch) reply(mixabilityResponse(1, 1, nil));
    } else [_calls addObject:call];
    return lifetime;
}
@end
static void respond(Call *call, NSData *payload, BOOL worker) {
    if(!call || !call.reply){check(NO,"fixture response requires an existing callback");return;}
    dispatch_async(worker ? dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0) : dispatch_get_main_queue(), ^{ call.reply(payload); });
}

@interface Fixture : NSObject
@property(nonatomic, strong) NSMutableDictionary *state;
@property(nonatomic, strong) Transport *transport;
@property(nonatomic, strong) SGAutoDJStreamingRuntime *runtime;
@property(nonatomic, strong) NSMutableArray<NSString *> *events;
@property double now;
@property unsigned transactionSequence;
@property(nonatomic,strong) NSMutableArray *transactionCancels, *transactionCompletes;
@property(nonatomic) BOOL exerciseQueueWitnessOwnership;
@property(nonatomic) NSUInteger snapshotProviderReads;
- (NSDictionary *)snapshot;
- (void)enableTransactions;
@end
@implementation Fixture
- (instancetype)init {
    if ((self = [super init])) {
        _now = 1000; _transport = [Transport new]; _events = [NSMutableArray array];
        _transactionCancels=[NSMutableArray array]; _transactionCompletes=[NSMutableArray array];
        _state = [@{@"enabled":@YES, @"localOutput":@YES, @"playing":@YES, @"paused":@NO,
            @"repeatingTrack":@NO, @"uri":OutURI, @"uid":@"out-uid", @"sessionID":@"session",
            @"playbackID":@"occurrence", @"contextURI":@"spotify:playlist:fixture",
            @"nextURI":InURI, @"nextUID":@"in-uid", @"position":@100, @"duration":@200,
            @"incomingDuration":@100, @"blendSeconds":@8, @"speed":@1,
            @"contextMetadata":@{ModeKey:@"auto", @"automix.mode_on_tracks":@"true"},
            @"metadata":@{RecipeKey:@"native-original", ModeKey:@"auto", @"keep":@"old"},
            @"nextMetadata":@{ModeKey:@"auto", @"incoming-native":@"preserved"}} mutableCopy];
        __weak Fixture *weak = self;
        _runtime = [[SGAutoDJStreamingRuntime alloc] initWithSnapshot:^NSDictionary *{ return [weak snapshot]; }
            clock:^double { return weak.now; } event:^(NSString *message) {
                check(NSThread.isMainThread, "all runtime events on main thread"); [weak.events addObject:message];
            }];
        [_runtime setTransport:_transport];
    }
    return self;
}
- (NSDictionary *)snapshot {
    ++_snapshotProviderReads;
    NSMutableDictionary *s=[_state mutableCopy];
    for(NSString *key in @[@"metadata",@"nextMetadata"])
        if([s[key] isKindOfClass:NSDictionary.class])s[key]=[s[key] copy];
    if(!s[@"trackRecords"]){
        NSMutableArray *records=[NSMutableArray array];
        for(NSString *prefix in @[@"",@"next"]){
            BOOL next=prefix.length>0;
            // Ordinary fixture maps represent complete canonical Context maps.
            // Consumption/projection tests explicitly supply a separate witness.
            NSDictionary *map=[s[next?@"nextMetadata":@"metadata"] isKindOfClass:NSDictionary.class]?s[next?@"nextMetadata":@"metadata"]:nil;
            NSString *canonical=(!map || map[TransactionKey])?@"unknown":!map[ModeKey]?@"absent":[map[ModeKey] isEqual:@"auto"]?@"auto":@"conflict";
            [records addObject:@{@"sessionID":s[@"sessionID"]?:NSNull.null,@"contextURI":s[@"contextURI"]?:NSNull.null,
                @"uri":s[next?@"nextURI":@"uri"]?:NSNull.null,@"uid":s[next?@"nextUID":@"uid"]?:NSNull.null,
                @"metadata":s[next?@"nextMetadata":@"metadata"]?:NSNull.null,
                @"canonicalMode":s[next?@"nextCanonicalMode":@"canonicalMode"]?:canonical}];
        }
        s[@"trackRecords"]=[records copy];
    }
    NSDictionary *storedBounds=[_state[@"nativeSourceBounds"]isKindOfClass:NSDictionary.class]?_state[@"nativeSourceBounds"]:nil;
    NSDictionary *storedIdentity=[storedBounds[@"identity"]isKindOfClass:NSDictionary.class]?storedBounds[@"identity"]:nil;
    BOOL storedMatches=storedIdentity&&[storedIdentity[@"sessionID"]isEqual:s[@"sessionID"]]&&
        [storedIdentity[@"contextURI"]isEqual:s[@"contextURI"]]&&[storedIdentity[@"playbackID"]isEqual:s[@"playbackID"]]&&
        [storedIdentity[@"uri"]isEqual:s[@"uri"]]&&[storedIdentity[@"uid"]isEqual:s[@"uid"]]&&
        [storedIdentity[@"nextURI"]isEqual:s[@"nextURI"]]&&[storedIdentity[@"nextUID"]isEqual:s[@"nextUID"]]&&
        [storedIdentity[@"controlRevision"]isEqual:s[@"controlRevision"]];
    if([_state[@"fixtureSourceBounds"]isEqual:@YES]&&!storedMatches){
        NSDictionary *identity=@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"playbackID":s[@"playbackID"],
            @"uri":s[@"uri"],@"uid":s[@"uid"],@"nextURI":s[@"nextURI"],@"nextUID":s[@"nextUID"],@"controlRevision":s[@"controlRevision"]};
        s[@"nativeSourceBounds"]=@{@"proof":@"TRACK_V4=10.duration7.sint32-ms",@"token":NSUUID.UUID.UUIDString,
            @"identity":identity,@"issuedAt":@(_now-1),@"expiresAt":@(_now+29),
            @"outgoingSeconds":s[@"duration"]?:@200,@"incomingSeconds":s[@"incomingDuration"]?:@100};
    }
    if(_exerciseQueueWitnessOwnership)
        s[@"canonicalWitnessActive"]=@([s[@"enabled"] boolValue] || [_runtime hasOwnedRecipeOrModeLease]);
    return [s copy];
}
- (void)enableTransactions {
    __weak Fixture *weak=self;
    [_runtime setMetadataTransactionPreparer:^NSDictionary *(NSDictionary *s,NSString *uri,NSString *uid,NSDictionary *desired,NSString **error){
        (void)error;
        check(NSThread.isMainThread && s && uri.length && uid.length,"transaction preparation has fresh main-thread identities");
        Fixture *f=weak; NSString *token=[NSString stringWithFormat:@"fixture-transaction-%u",++f.transactionSequence];
        NSMutableDictionary *map=[desired mutableCopy]; map[TransactionKey]=token;
        return @{@"metadata":[map copy],@"operationToken":token};
    } cancel:^(NSString *token){[weak.transactionCancels addObject:token];}
      complete:^(NSString *token){[weak.transactionCompletes addObject:token];}];
}
@end
static Call *beginAt(Fixture *f,int line) {
    [f.runtime tick]; pump(.01); check(f.transport.calls.count == 1, "resolved Fetch precedes one computed request on eligible tick");
    if(f.transport.calls.count!=1)fprintf(stderr,"begin failed at line %d: phase=%s detail=%s\n",line,
        [f.runtime.status[@"phase"] UTF8String],[f.runtime.status[@"detail"] UTF8String]);
    check(f.transport.fetchCalls.count == 1, "one actual native metadata prefetch before analysis");
    Call *call = f.transport.calls.firstObject;
    check([call.method isEqual:@"GetComputedTransitions"] && [call.service isEqual:@"spotify.automix.esperanto.proto.Automix"],
          "exact native computed-candidate service/method");
    check(call.lifetime != nil && [f.runtime.status[@"pending"] boolValue], "runtime retains native cancellation lifetime"); return call;
}
#define begin(f) beginAt((f),__LINE__)
static Call *submitAt(Fixture *f,int line) {
    Call *call = beginAt(f,line); respond(call, computedResponse(), YES);
    check(waitFor(^BOOL { return f.transport.calls.count >= 2; }), "async computed reply produces update");
    return f.transport.calls.count >= 2 ? f.transport.calls[1] : nil;
}
#define submit(f) submitAt((f),__LINE__)
static NSDictionary *acknowledgeAt(Fixture *f, Call *call, int line) {
    NSDictionary *decoded = update(call.payload); respond(call, NSData.data, NO);
    BOOL acknowledged=waitFor(^BOOL { return [f.runtime.status[@"recipeAcknowledged"] boolValue]; });
    if(!acknowledged)fprintf(stderr,"ACK wait failed at line %d: uid=%s phase=%s detail=%s calls=%lu\n",
        line,[decoded[@"uid"] UTF8String],[f.runtime.status[@"phase"] UTF8String],[f.runtime.status[@"detail"] UTF8String],(unsigned long)f.transport.calls.count);
    check(acknowledged, "one-NSData update callback acknowledges");
    return decoded;
}
#define acknowledge(f, call) acknowledgeAt((f), (call), __LINE__)
static NSDictionary *cleanMap(NSDictionary *map) {
    NSMutableDictionary *clean=[map mutableCopy]; [clean removeObjectForKey:TransactionKey]; return [clean copy];
}
static NSDictionary *consumedMode(NSDictionary *map) {
    NSMutableDictionary *clean=[cleanMap(map) mutableCopy];[clean removeObjectForKey:ModeKey];return [clean copy];
}
static void delayedQueueWitnessIntegration(void) {
    for(unsigned outcome=0;outcome<4;++outcome){
        Fixture *f=[Fixture new];Call *analysis=begin(f);
        f.state[@"canonicalWitnessActive"]=@YES;f.state[@"canonicalWitnessAvailable"]=@NO;
        respond(analysis,computedResponse(),YES);
        check(waitFor(^BOOL{return [f.runtime.status[@"phase"] isEqual:@"awaiting-queue"];}),
              "computed plan waits for an explicitly active missing canonical queue witness");
        check(f.transport.calls.count==1&&[f.runtime.status[@"pending"] boolValue]&&
              [f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==0,
              "queue wait retains the original bounded request without publishing or reserving a recipe baseline");
        if(outcome==0){
            f.now+=7.999;[f.runtime tick];pump(.01);
            check([f.runtime.status[@"pending"] boolValue]&&[f.runtime.status[@"timeouts"] intValue]==0,
                  "missing queue witness may wait until the existing analysis deadline");
            f.state[@"canonicalWitnessAvailable"]=@YES;
            check(waitFor(^BOOL{return f.transport.calls.count==2;}),"fresh canonical witness resumes the retained parsed plan");
            Call *publish=f.transport.calls.lastObject;NSDictionary *app=acknowledge(f,publish)[@"metadata"];
            f.state[@"metadata"]=app;[f.runtime tick];pump(.01);
            check([f.runtime.status[@"recipeObserved"] boolValue]&&[f.runtime.status[@"phase"] isEqual:@"scheduled"]&&
                  f.transport.fetchCalls.count==1,"resumed witness publication uses the original analysis instead of requesting a new plan");
        }else{
            if(outcome==1){f.now+=8;[f.runtime tick];pump(.01);}
            else if(outcome==2)[f.runtime invalidate];
            else f.now+=8; // Witness arrives after expiry before any ordinary tick.
            f.state[@"canonicalWitnessAvailable"]=@YES;pump(.25);
            check(f.transport.calls.count==1&&! [f.runtime.status[@"pending"] boolValue]&&
                  [f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==0,
                  "expired or cancelled queue wait cannot publish later when its witness arrives");
            if(outcome!=2)check([f.runtime.status[@"timeouts"] intValue]==1,
                  "queue wait expires at eight seconds rather than extending its deadline per retry");
        }
    }
    // B can lose its consumed current projection before GetQueue has supplied a
    // canonical witness. Preserve the previous pair's promotion role across ticks.
    for(unsigned ownedIncoming=0;ownedIncoming<2;++ownedIncoming){
        Fixture *f=[Fixture new];f.transport.manualFetch=YES;
        f.state[@"nextMetadata"]=ownedIncoming?@{@"keep":@"promoted"}:@{ModeKey:@"auto",@"keep":@"promoted"};
        [f.runtime tick];pump(.01);
        if(ownedIncoming){
            Call *bset=f.transport.calls.firstObject;NSDictionary *bmap=update(bset.payload)[@"metadata"];
            respond(bset,NSData.data,NO);pump(.02);f.state[@"nextMetadata"]=bmap;[f.runtime tick];pump(.01);
        }
        check(f.transport.fetchCalls.count==1,"initial incoming mode is settled or borrowed before promotion test");
        f.state[@"uri"]=InURI;f.state[@"uid"]=@"in-uid";f.state[@"metadata"]=@{@"keep":@"promoted"};
        f.state[@"playbackID"]=@"promoted-before-queue";f.state[@"canonicalMode"]=@"unknown";
        f.state[@"nextURI"]=OutURI;f.state[@"nextUID"]=@"C-uid";f.state[@"nextMetadata"]=@{ModeKey:@"auto"};
        f.state[@"canonicalWitnessActive"]=@YES;f.state[@"canonicalWitnessAvailable"]=@NO;
        [f.runtime tick];pump(.01);[f.runtime tick];pump(.01);
        check(f.transport.fetchCalls.count==2&&[f.runtime.status[@"modeOwnership"][@"owned"] unsignedIntValue]==ownedIncoming&&
              [f.runtime.status[@"modeOwnership"][@"superseded"] intValue]==0&&
              [f.runtime.status[@"modeOwnership"][@"relinquished"] intValue]==0,
              "unknown canonical promoted B neither receives a guessed consumption hint nor loses incoming ownership");
        f.state[@"canonicalMode"]=@"auto";f.state[@"canonicalWitnessAvailable"]=@YES;[f.runtime tick];pump(.01);
        respond(f.transport.fetchCalls.lastObject,mixabilityForPair(1,1,InURI,OutURI),NO);pump(.02);
        Call *analysis=f.transport.calls.lastObject;
        check([analysis.method isEqual:@"GetComputedTransitions"],"fresh promotion witness permits the correct B-to-C analysis");
        respond(analysis,computedForPair(InURI,OutURI),YES);
        NSUInteger expected=ownedIncoming?3:2;
        check(waitFor(^BOOL{return f.transport.calls.count==expected;}),"promoted B publishes after delayed canonical auto witness");
        Call *publish=f.transport.calls.lastObject;NSDictionary *map=update(publish.payload);
        check([map[@"uid"] isEqual:@"in-uid"]&&[map[@"metadata"][@"keep"] isEqual:@"promoted"]&&
              [map[@"metadata"][ModeKey] isEqual:@"auto"]&&
              [f.runtime.status[@"modeOwnership"][@"owned"] unsignedIntValue]==ownedIncoming,
              "delayed promotion retains owned absence or borrows canonical native auto without a separate B mode write");
        NSDictionary *app=acknowledge(f,publish)[@"metadata"];f.state[@"metadata"]=consumedMode(app);[f.runtime tick];pump(.01);
        check([f.runtime.status[@"recipeObserved"] boolValue]&&[f.runtime.status[@"phase"] isEqual:@"scheduled"],
              "retained promotion role survives unknown queue ticks and accepts B's consumed recipe echo");
    }
}
static void consumedCurrentModeIntegration(void) {
    for(unsigned originallyAbsent=0;originallyAbsent<2;++originallyAbsent){
        for(unsigned beforeAck=0;beforeAck<2;++beforeAck){
            Fixture *f=[Fixture new];[f enableTransactions];
            f.state[@"canonicalMode"]=originallyAbsent?@"absent":@"auto";
            if(originallyAbsent)f.state[@"metadata"]=@{RecipeKey:@"native-original",@"keep":@"native"};
            Call *publish=submit(f);NSDictionary *app=update(publish.payload)[@"metadata"];f.state[@"canonicalMode"]=@"auto";
            f.state[@"metadata"]=app;[f.runtime tick];pump(.01);
            check(![f.runtime.status[@"recipeObserved"] boolValue],"cached recipe nonce cannot authorize consumed-current-mode readiness");
            if(!beforeAck){respond(publish,NSData.data,NO);pump(.02);}
            f.state[@"metadata"]=consumedMode(app);[f.runtime tick];pump(.01);
            check(![f.runtime.status[@"phase"] isEqual:@"native-override"]&&
                  [f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==1,
                  "exact clean owned recipe with consumed current mode preserves ownership before and after ACK");
            if(beforeAck){
                check(![f.runtime.status[@"recipeAcknowledged"] boolValue]&&[f.runtime.status[@"pending"] boolValue],
                      "clean consumed-mode recipe echo cannot substitute for the RPC ACK");
                respond(publish,NSData.data,NO);pump(.02);[f.runtime tick];pump(.01);
            }
            check([f.runtime.status[@"recipeAcknowledged"] boolValue]&&[f.runtime.status[@"recipeObserved"] boolValue]&&
                  [f.runtime.status[@"phase"] isEqual:@"scheduled"]&&! [f.runtime.status[@"pending"] boolValue]&&
                  [f.runtime.status[@"modeOwnership"][@"operations"] intValue]==0&&f.transport.calls.count==2&&
                  !f.state[@"metadata"][ModeKey],
                  "ACK plus clean consumed-mode recipe schedules without inventing visible auto or republishing");
        }
    }

    // The consumption allowance belongs only to current A. B still needs its
    // own exact clean auto echo before the selected pair can remain scheduled.
    Fixture *f=[Fixture new];[f enableTransactions];Call *publish=submit(f);
    NSDictionary *app=update(publish.payload)[@"metadata"];respond(publish,NSData.data,NO);pump(.02);
    f.state[@"metadata"]=consumedMode(app);f.state[@"nextMetadata"]=@{@"keep":@"B-unset"};[f.runtime tick];pump(.02);
    check(![f.runtime.status[@"phase"] isEqual:@"scheduled"]&&f.transport.calls.count==3&&
          [update(f.transport.calls.lastObject.payload)[@"uid"] isEqual:@"in-uid"]&&
          [update(f.transport.calls.lastObject.payload)[@"metadata"][ModeKey] isEqual:@"auto"],
          "current mode consumption never treats an unset incoming B as ready");

    for(NSString *mode in @[@"manual",@"none",@"mixed",@"",@"unknown"]){
        f=[Fixture new];[f enableTransactions];publish=submit(f);app=update(publish.payload)[@"metadata"];
        NSMutableDictionary *conflict=[consumedMode(app) mutableCopy];conflict[ModeKey]=mode;
        f.state[@"metadata"]=conflict;[f.runtime tick];pump(.01);respond(publish,NSData.data,NO);pump(.02);[f.runtime tick];pump(.01);
        check(![f.runtime.status[@"recipeObserved"] boolValue]&&! [f.runtime.status[@"phase"] isEqual:@"scheduled"]&&
              [f.state[@"metadata"][ModeKey] isEqual:mode]&&f.transport.calls.count==2,
              "explicit current nonauto modes remain external overrides rather than native consumption");
    }
    f=[Fixture new];[f enableTransactions];publish=submit(f);app=update(publish.payload)[@"metadata"];
    respond(publish,NSData.data,NO);pump(.02);f.state[@"metadata"]=consumedMode(app);f.state[@"canonicalMode"]=@"auto";
    [f.runtime tick];pump(.01);f.state[@"canonicalMode"]=@"conflict";[f.runtime tick];pump(.01);
    check(f.transport.calls.count==2&&! [f.runtime.status[@"phase"] isEqual:@"scheduled"],
          "canonical-only explicit mode conflict vetoes consumed-current scheduling");
    f.state[@"enabled"]=@NO;[f.runtime tick];pump(.02);
    check(f.transport.calls.count==2&&[f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==1,
          "off defers projected-map restoration rather than overwriting canonical-only native mode conflict");
    f.state[@"canonicalMode"]=@"unknown";[f.runtime tick];pump(.01);
    check(f.transport.calls.count==2&&[f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==1,
          "unknown canonical current mode also defers full-map recipe cleanup without losing baseline");
    f.state[@"canonicalMode"]=@"auto";[f.runtime tick];pump(.01);
    check(f.transport.calls.count==3&&[update(f.transport.calls.lastObject.payload)[@"metadata"][RecipeKey] isEqual:@"native-original"],
          "fresh canonical auto witness permits previously deferred conditional recipe cleanup");

    // Pause and explicit seek invalidation restore the recipe independently of
    // native consumption, then off confirms the owned mode's original absence.
    for(unsigned seek=0;seek<2;++seek){
        f=[Fixture new];[f enableTransactions];f.state[@"metadata"]=@{RecipeKey:@"native-original",@"keep":@"native"};f.state[@"canonicalMode"]=@"absent";
        publish=submit(f);app=update(publish.payload)[@"metadata"];f.state[@"canonicalMode"]=@"auto";respond(publish,NSData.data,NO);pump(.02);
        f.state[@"metadata"]=consumedMode(app);[f.runtime tick];pump(.01);
        if(seek)[f.runtime invalidate];f.state[@"paused"]=@YES;[f.runtime tick];pump(.02);
        Call *cleanup=f.transport.calls.lastObject;NSDictionary *restored=update(cleanup.payload)[@"metadata"];
        check(f.transport.calls.count==3&&[restored[RecipeKey] isEqual:@"native-original"]&&[restored[ModeKey] isEqual:@"auto"],
              "pause or seek restores original recipe with canonical leased auto despite consumed current projection");
        f.state[@"metadata"]=restored;[f.runtime tick];pump(.01);respond(cleanup,NSData.data,NO);pump(.02);[f.runtime tick];pump(.01);
        check([f.runtime.status[@"pending"] boolValue]&&[f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==1,
              "consumed-current recipe cleanup still requires authoritative nonce-free metadata");
        f.state[@"metadata"]=consumedMode(restored);[f.runtime tick];pump(.02);
        check([f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==0&&
              [f.runtime.status[@"modeOwnership"][@"owned"] intValue]==1&&! [f.runtime.status[@"pending"] boolValue],
              "clean consumed restoration echo settles recipe while retaining independent mode baseline");
        f.state[@"enabled"]=@NO;[f.runtime tick];pump(.02);cleanup=f.transport.calls.lastObject;restored=update(cleanup.payload)[@"metadata"];
        check(f.transport.calls.count==4&&!restored[ModeKey]&&[restored[RecipeKey] isEqual:@"native-original"],
              "off dispatches separate canonical mode-absence confirmation after consumed recipe cleanup");
        f.state[@"metadata"]=restored;[f.runtime tick];pump(.01);respond(cleanup,NSData.data,NO);pump(.02);[f.runtime tick];pump(.01);
        check([f.runtime.status[@"modeOwnership"][@"owned"] intValue]==1&&[f.runtime.status[@"pending"] boolValue],
              "mode-absence ACK with cached nonce cannot prematurely erase consumed lease ownership");
        f.state[@"metadata"]=cleanMap(restored);[f.runtime tick];pump(.02);
        check([f.runtime.status[@"modeOwnership"][@"owned"] intValue]==1,
              "consumed current absence cannot settle mode cleanup while canonical Context still says auto");
        f.state[@"canonicalMode"]=@"unknown";[f.runtime tick];pump(.01);
        check([f.runtime.status[@"modeOwnership"][@"owned"] intValue]==1&&[f.runtime.status[@"pending"] boolValue],
              "unknown canonical mode cannot certify consumed-current mode cleanup");
        f.state[@"canonicalMode"]=@"absent";[f.runtime tick];pump(.02);
        check([f.runtime.status[@"modeOwnership"][@"owned"] intValue]==0&&
              [f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==0&&! [f.runtime.status[@"pending"] boolValue],
              "consumed-current off cleanup ends both leases only after separate ACK and clean echoes");
    }
}
static void pairedModeIntegration(void) {
    Fixture *f=[Fixture new]; [f enableTransactions]; f.state[@"nextMetadata"]=@{@"incoming-native":@"keep"};
    [f.runtime tick]; pump(.02);
    check(f.transport.calls.count==1 && f.transport.fetchCalls.count==0,"unset B prepares mode before any Fetch or A recipe");
    Call *bset=f.transport.calls.firstObject; NSDictionary *bupdate=update(bset.payload),*bmap=bupdate[@"metadata"];
    check([bupdate[@"uid"] isEqual:@"in-uid"] && [bmap[ModeKey] isEqual:@"auto"] &&
          [bmap[@"incoming-native"] isEqual:@"keep"] && bmap[TransactionKey] && !bmap[RecipeKey],
          "incoming write is a complete fresh B map plus auto/nonce, never A recipe");
    respond(bset,NSData.data,YES); pump(.03); [f.runtime tick]; pump(.01);
    check(f.transport.calls.count==1 && f.transport.fetchCalls.count==0 && [f.runtime.status[@"pending"] boolValue],
          "B ACK alone keeps reservation pending and cannot start analysis");
    f.state[@"nextMetadata"]=bmap; [f.runtime tick]; pump(.02);
    check(f.transport.calls.count==1 && f.transport.fetchCalls.count==0 && f.transactionCompletes.count==0,
          "initial nonce-bearing B echo cannot settle ownership or authorize analysis");
    f.state[@"nextMetadata"]=cleanMap(bmap); [f.runtime tick]; pump(.02);
    check(f.transport.fetchCalls.count==1 && f.transport.calls.count==2 &&
          [f.transport.calls.lastObject.method isEqual:@"GetComputedTransitions"] && f.transactionCompletes.count==1,
          "clean B auto echo completes transaction then permits Fetch and analysis");
    respond(f.transport.calls.lastObject,computedResponse(),YES);
    check(waitFor(^BOOL{return f.transport.calls.count==3;}),"analysis after clean B mode publishes A recipe");
    Call *aset=f.transport.calls.lastObject; NSDictionary *amap=update(aset.payload)[@"metadata"];
    check([update(aset.payload)[@"uid"] isEqual:@"out-uid"] && amap[RecipeKey] && amap[TransactionKey],
          "A recipe gets its independent guarded metadata transaction");
    acknowledge(f,aset); f.state[@"metadata"]=amap; [f.runtime tick]; pump(.02);
    check(![f.runtime.status[@"recipeObserved"] boolValue] && ![f.runtime.status[@"phase"] isEqual:@"scheduled"] &&
          f.transactionCompletes.count==1,"nonce-bearing A recipe echo cannot mark scheduled or finish transaction");
    f.state[@"metadata"]=cleanMap(amap); [f.runtime tick]; pump(.02);
    check([f.runtime.status[@"recipeObserved"] boolValue] && [f.runtime.status[@"phase"] isEqual:@"scheduled"] &&
          f.transactionCompletes.count==2,"clean A recipe echo schedules and completes its own transaction");

    // Off while B is acknowledged but not authoritatively settled: no A publish,
    // and restoration must preserve unrelated metadata and await a clean echo.
    f=[Fixture new]; [f enableTransactions]; f.state[@"nextMetadata"]=@{@"incoming-native":@"keep"};
    [f.runtime tick]; pump(.01); bset=f.transport.calls.firstObject; bmap=update(bset.payload)[@"metadata"];
    respond(bset,NSData.data,NO); pump(.02); f.state[@"nextMetadata"]=bmap; f.state[@"enabled"]=@NO;
    [f.runtime tick]; pump(.02); f.state[@"nextMetadata"]=cleanMap(bmap); [f.runtime tick]; pump(.02);
    check(f.transport.fetchCalls.count==0 && f.transport.calls.count==2,"off during B wait only submits conditional B cleanup, no A plan");
    Call *cleanup=f.transport.calls.lastObject; NSDictionary *restored=update(cleanup.payload)[@"metadata"];
    check([update(cleanup.payload)[@"uid"] isEqual:@"in-uid"] && !restored[ModeKey] &&
          [restored[@"incoming-native"] isEqual:@"keep"] && restored[TransactionKey],"cleanup restores B original mode absence with unrelated fields intact");
    respond(cleanup,NSData.data,NO); pump(.02); f.state[@"nextMetadata"]=restored; [f.runtime tick]; pump(.01);
    check([f.runtime.status[@"modeOwnership"][@"owned"] intValue]==1,"nonce cleanup echo cannot relinquish B ownership");
    f.state[@"nextMetadata"]=cleanMap(restored); [f.runtime tick]; pump(.01);
    check([f.runtime.status[@"modeOwnership"][@"owned"] intValue]==0 && f.transport.calls.count==2,
          "clean absence echo completes B restoration without any A publish");

    // Cancellation and echo timeout are unknown outcomes, including after ACK.
    // A late native auto observation must still be conditionally restored off.
    for(unsigned scenario=0;scenario<3;++scenario){
        f=[Fixture new]; [f enableTransactions]; f.state[@"nextMetadata"]=@{@"keep":@"late"};
        [f.runtime tick]; pump(.01); bset=f.transport.calls.firstObject; bmap=update(bset.payload)[@"metadata"];
        if(scenario==2){respond(bset,NSData.data,NO);pump(.02);}
        if(scenario==0)[f.runtime invalidate];else{f.now+=8;[f.runtime tick];pump(.01);}
        check([f.runtime.status[@"modeOwnership"][@"owned"] intValue]==1,"cancel or timeout retains unknown B mode ownership");
        f.state[@"enabled"]=@NO; f.state[@"nextMetadata"]=cleanMap(bmap); f.now+=10; [f.runtime tick]; pump(.02);
        check(f.transport.calls.count==2 && f.transport.fetchCalls.count==0 &&
              !update(f.transport.calls.lastObject.payload)[@"metadata"][ModeKey],
              "late auto after unknown outcome is cleaned, never treated as native baseline");
    }

    // An owned B promoted to current A retains its originally absent mode even
    // though its visible metadata says auto. Turning off removes that owned mode.
    f=[Fixture new]; f.transport.manualFetch=YES; f.state[@"nextMetadata"]=@{@"keep":@"promoted"};
    [f.runtime tick]; pump(.01); bset=f.transport.calls.firstObject; bmap=update(bset.payload)[@"metadata"];
    respond(bset,NSData.data,NO);pump(.02);f.state[@"nextMetadata"]=bmap;[f.runtime tick];pump(.02);
    check(f.transport.fetchCalls.count==1,"settled B lease can precede an outstanding analysis Fetch");
    f.state[@"uri"]=InURI;f.state[@"uid"]=@"in-uid";f.state[@"metadata"]=bmap;f.state[@"playbackID"]=@"promoted-occurrence";
    f.state[@"nextURI"]=OutURI;f.state[@"nextUID"]=@"third-uid";f.state[@"nextMetadata"]=@{ModeKey:@"auto"};
    f.state[@"enabled"]=@NO;[f.runtime tick];pump(.02);
    check(f.transport.calls.count==2 && [update(f.transport.calls.lastObject.payload)[@"uid"] isEqual:@"in-uid"] &&
          !update(f.transport.calls.lastObject.payload)[@"metadata"][ModeKey],
          "B promotion preserves original absence rather than borrowing our auto as native baseline");

    f=[Fixture new];f.transport.manualFetch=YES;f.state[@"nextMetadata"]=@{@"keep":@"promoted-recipe"};
    [f.runtime tick];pump(.01);bset=f.transport.calls.firstObject;bmap=update(bset.payload)[@"metadata"];
    respond(bset,NSData.data,NO);pump(.02);f.state[@"nextMetadata"]=bmap;[f.runtime tick];pump(.02);
    f.state[@"uri"]=InURI;f.state[@"uid"]=@"in-uid";f.state[@"metadata"]=bmap;f.state[@"playbackID"]=@"B-playing";
    f.state[@"canonicalMode"]=@"auto";
    f.state[@"nextURI"]=OutURI;f.state[@"nextUID"]=@"C-uid";f.state[@"nextMetadata"]=@{ModeKey:@"auto"};
    [f.runtime tick];pump(.02);
    check(f.transport.fetchCalls.count==2,"promoted B pair starts a fresh occurrence-bound Fetch");
    respond(f.transport.fetchCalls.lastObject,mixabilityForPair(1,1,InURI,OutURI),NO);pump(.02);
    check(f.transport.calls.count==2 && [f.transport.calls.lastObject.method isEqual:@"GetComputedTransitions"],
          "promoted owned-auto B can analyze with native-auto C");
    respond(f.transport.calls.lastObject,computedForPair(InURI,OutURI),YES);
    check(waitFor(^BOOL{return f.transport.calls.count==3;}),"promoted B publishes a new outgoing recipe");
    aset=f.transport.calls.lastObject;amap=acknowledge(f,aset)[@"metadata"];f.state[@"metadata"]=consumedMode(amap);[f.runtime tick];pump(.01);
    check([f.runtime.status[@"recipeObserved"] boolValue]&&[f.runtime.status[@"phase"] isEqual:@"scheduled"],
          "promoted B keeps its absent-mode baseline while native consumption permits its exact new outgoing recipe");
    f.state[@"enabled"]=@NO;[f.runtime tick];pump(.02);
    restored=update(f.transport.calls.lastObject.payload)[@"metadata"];
    check(f.transport.calls.count==4 && [update(f.transport.calls.lastObject.payload)[@"uid"] isEqual:@"in-uid"] &&
          [restored[ModeKey] isEqual:@"auto"] && !restored[RecipeKey] && [restored[@"keep"] isEqual:@"promoted-recipe"],
          "promoted B recipe cleanup keeps its leased auto until recipe settlement");
    cleanup=f.transport.calls.lastObject;respond(cleanup,NSData.data,NO);pump(.02);
    f.state[@"metadata"]=restored;[f.runtime tick];pump(.02);
    check(f.transport.calls.count==5 && !update(f.transport.calls.lastObject.payload)[@"metadata"][ModeKey],
          "promoted B mode absence restored only after separate recipe clean echo");
    cleanup=f.transport.calls.lastObject;restored=update(cleanup.payload)[@"metadata"];
    respond(cleanup,NSData.data,NO);pump(.02);f.state[@"metadata"]=restored;f.state[@"canonicalMode"]=@"absent";[f.runtime tick];pump(.01);
    check([f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==0 && [f.runtime.status[@"modeOwnership"][@"owned"] intValue]==0,
          "promoted B serial recipe and mode cleanup finishes at original absence");
    for(NSString *mode in @[@"manual",@"none",@"mixed",@"",@"unknown"]){
        f=[Fixture new];f.state[@"nextMetadata"]=@{@"keep":@"B"};f.state[@"metadata"]=@{ModeKey:mode};
        [f.runtime tick];pump(.01);
        check(f.transport.calls.count==0 && f.transport.fetchCalls.count==0 && [f.runtime.status[@"phase"] isEqual:@"fallback"],
              "explicit outgoing nonauto mode vetoes both A recipe and B mode writes");
    }
    for(NSString *key in @[@"fade_in_mode",@"audio.fade_out_mode",@"automix.mode_override"]){
        f=[Fixture new];f.state[@"nextMetadata"]=@{@"keep":@"B"};f.state[@"metadata"]=@{ModeKey:@"auto",key:@"mixed"};
        [f.runtime tick];pump(.01);
        check(f.transport.calls.count==0 && f.transport.fetchCalls.count==0,
              "explicit fade or alternate automix mode veto preserves both tracks without publication");
    }
    f=[Fixture new];f.state[@"nextMetadata"]=@{@"keep":@"B"};
    [f.runtime setMetadataTransactionPreparer:^NSDictionary *(NSDictionary *s,NSString *uri,NSString *uid,NSDictionary *desired,NSString **error){
        (void)s;(void)uri;(void)uid;(void)desired;if(error)*error=@"Native admission unavailable";return nil;
    } cancel:nil complete:nil];
    [f.runtime tick];pump(.02);
    check(f.transport.calls.count==0 && f.transport.fetchCalls.count==0 && ![f.runtime.status[@"pending"] boolValue],
          "failed transaction preparation never dispatches B or authorizes A analysis");
    f=[Fixture new];f.transport.manualFetch=YES;f.state[@"nextMetadata"]=@{@"keep":@"unavailable"};
    [f.runtime tick];pump(.01);bset=f.transport.calls.firstObject;bmap=update(bset.payload)[@"metadata"];
    respond(bset,NSData.data,NO);pump(.02);f.state[@"nextMetadata"]=bmap;[f.runtime tick];pump(.01);
    f.state[@"nextMetadata"]=NSNull.null;f.state[@"enabled"]=@NO;[f.runtime tick];pump(.01);
    check(f.transport.calls.count==1 && [f.runtime.status[@"modeOwnership"][@"owned"] intValue]==1,
          "unknown fresh B metadata defers cleanup without dropping mode ownership or writing empty map");
    f.state[@"nextMetadata"]=bmap;[f.runtime tick];pump(.01);
    check(f.transport.calls.count==2 && !update(f.transport.calls.lastObject.payload)[@"metadata"][ModeKey],
          "fresh complete B metadata permits deferred conditional cleanup");
}
static NSDictionary *record(Fixture *f,NSString *uri,NSString *uid,NSDictionary *map) {
    return @{@"sessionID":f.state[@"sessionID"],@"contextURI":f.state[@"contextURI"],@"uri":uri,@"uid":uid,@"metadata":[map copy]};
}
static void extraRecords(Fixture *f,NSArray *extras) {
    [f.state removeObjectForKey:@"trackRecords"];
    NSMutableArray *records=[[f snapshot][@"trackRecords"] mutableCopy];[records addObjectsFromArray:extras];f.state[@"trackRecords"]=[records copy];
}
static void departedRecipeIntegration(void) {
    for(unsigned replacement=0;replacement<2;++replacement){
        Fixture *f=[Fixture new];[f enableTransactions];Call *publish=submit(f);
        NSDictionary *app=cleanMap(acknowledge(f,publish)[@"metadata"]);
        f.state[@"metadata"]=app;[f.runtime tick];pump(.01);
        check([f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==1,"observed A recipe has occurrence-independent ledger ownership");
        NSMutableDictionary *departed=[app mutableCopy];departed[@"keep"]=@"fresh-after-A";departed[@"native-added"]=@"preserve";
        if(replacement)departed[RecipeKey]=@"user-replacement";
        f.transport.manualFetch=YES;f.state[@"uri"]=InURI;f.state[@"uid"]=@"in-uid";f.state[@"metadata"]=@{ModeKey:@"auto"};
        f.state[@"playbackID"]=@"B-occurrence";f.state[@"nextURI"]=OutURI;f.state[@"nextUID"]=@"C-uid";f.state[@"nextMetadata"]=@{ModeKey:@"auto"};
        extraRecords(f,@[record(f,OutURI,@"out-uid",departed)]);[f.runtime tick];pump(.02);
        check(f.transport.calls.count==2,"A departure while Smart on leaves its overlap recipe untouched");
        f.state[@"enabled"]=@NO;[f.runtime tick];pump(.02);
        if(replacement){
            check(f.transport.calls.count==2&&[f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==0,
                  "departed A external recipe replacement relinquishes ownership without cleanup overwrite");
            continue;
        }
        check(f.transport.calls.count==3,"off cleans departed A after local active-recipe ownership was dropped");
        Call *cleanup=f.transport.calls.lastObject;NSDictionary *restored=update(cleanup.payload)[@"metadata"];
        check([update(cleanup.payload)[@"uid"] isEqual:@"out-uid"]&&[restored[RecipeKey] isEqual:@"native-original"]&&
              [restored[@"keep"] isEqual:@"fresh-after-A"]&&[restored[@"native-added"] isEqual:@"preserve"],
              "departed cleanup targets exact A and preserves fresh unrelated native metadata");
        respond(cleanup,NSData.data,NO);pump(.02);extraRecords(f,@[record(f,OutURI,@"out-uid",restored)]);[f.runtime tick];pump(.01);
        check([f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==1&&[f.runtime.status[@"pending"] boolValue],
              "departed recipe cleanup nonce echo remains owned pending authoritative settlement");
        NSDictionary *clean=cleanMap(restored);extraRecords(f,@[record(f,OutURI,@"out-uid",clean)]);[f.runtime tick];pump(.01);
        check([f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==0&&! [f.runtime.status[@"pending"] boolValue],
              "departed A clean baseline echo ends recipe ledger ownership");
        [f.state removeObjectForKey:@"trackRecords"];f.state[@"uri"]=OutURI;f.state[@"uid"]=@"out-uid";f.state[@"metadata"]=clean;
        f.state[@"nextURI"]=InURI;f.state[@"nextUID"]=@"in-uid";f.state[@"nextMetadata"]=@{ModeKey:@"auto"};
        f.state[@"playbackID"]=@"A-revisited";f.state[@"enabled"]=@YES;[f.runtime tick];pump(.02);
        check([f.state[@"metadata"][RecipeKey] isEqual:@"native-original"]&&f.transport.fetchCalls.count==3&&
              ![f.runtime.status[@"phase"] isEqual:@"native-override"],"revisited A has no stale app recipe or restored-entry veto");
    }
    // Current restoration can echo BEFORE its RPC ACK. Preserve the restoration
    // reservation; then allow a normal enabled replan after ACK+clean baseline.
    Fixture *f=[Fixture new];Call *publish=submit(f);NSDictionary *app=acknowledge(f,publish)[@"metadata"];
    f.state[@"metadata"]=app;[f.runtime tick];pump(.01);f.state[@"paused"]=@YES;[f.runtime tick];pump(.01);
    Call *cleanup=f.transport.calls.lastObject;NSDictionary *restored=update(cleanup.payload)[@"metadata"];
    f.state[@"metadata"]=restored;[f.runtime tick];pump(.01);
    check(f.transport.calls.count==3&&[f.runtime.status[@"pending"] boolValue]&&![f.runtime.status[@"phase"] isEqual:@"native-override"],
          "current restore baseline echo before ACK does not trigger a native override");
    respond(cleanup,NSData.data,NO);pump(.02);[f.runtime tick];pump(.01);
    check([f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==0&&! [f.runtime.status[@"pending"] boolValue],
          "current restore ACK settles its already-seen clean baseline");
    f.state[@"paused"]=@NO;[f.runtime tick];pump(.02);
    check(f.transport.calls.count==4&&[f.transport.calls.lastObject.method isEqual:@"GetComputedTransitions"],
          "enabled replan after pause restoration is not vetoed by its own baseline");
    respond(f.transport.calls.lastObject,computedResponse(),NO);
    check(waitFor(^BOOL{return f.transport.calls.count==5;}),"enabled current-track replan can publish after recipe ledger settlement");

    // ACK does not retract an applied write or settle an unobserved restoration.
    f=[Fixture new];publish=submit(f);app=acknowledge(f,publish)[@"metadata"];
    f.state[@"metadata"]=app;[f.runtime tick];pump(.01);f.state[@"enabled"]=@NO;[f.runtime tick];pump(.01);
    cleanup=f.transport.calls.lastObject;respond(cleanup,NSData.data,NO);pump(.02);f.now+=8;[f.runtime tick];pump(.01);
    check([f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==1&&[f.runtime.status[@"timeouts"] intValue]==1&&
          ![f.runtime.status[@"pending"] boolValue],"restoration ACK without echo times out as unknown while retaining recipe baseline");
    f.now+=10;[f.runtime tick];pump(.01);
    check(f.transport.calls.count==4&&[update(f.transport.calls.lastObject.payload)[@"metadata"][RecipeKey] isEqual:@"native-original"],
          "unknown restoration outcome retries exact conditional original recipe after backoff");

    // Outgoing recipe ACK still needs a clean authoritative echo by its deadline.
    f=[Fixture new];[f enableTransactions];publish=submit(f);app=acknowledge(f,publish)[@"metadata"];
    check([f.runtime.status[@"pending"] boolValue],"outgoing recipe ACK keeps its clean-echo deadline pending");
    f.now+=8;[f.runtime tick];pump(.01);
    check([f.runtime.status[@"timeouts"] intValue]==1&&! [f.runtime.status[@"pending"] boolValue]&&
          [f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==1&&f.transport.calls.count==2,
          "outgoing ACK without clean echo becomes unknown at deadline without losing recipe ownership");
    f.state[@"enabled"]=@NO;f.state[@"metadata"]=cleanMap(app);f.now+=10;[f.runtime tick];pump(.02);
    check(f.transport.calls.count==3&&[update(f.transport.calls.lastObject.payload)[@"metadata"][RecipeKey] isEqual:@"native-original"],
          "late observed recipe after ACK echo timeout is conditionally restored off");

    // Native metadata may change during background candidate parsing. Publication
    // must refresh both ledgers before reserving its exact original recipe value.
    f=[Fixture new];Call *analysis=begin(f);
    f.state[@"metadata"]=@{ModeKey:@"auto",RecipeKey:@"native-fresh-at-publication",@"keep":@"fresh"};
    respond(analysis,computedResponse(),YES);
    check(waitFor(^BOOL{return f.transport.calls.count==2;}),"asynchronous analysis publishes against changed fresh metadata");
    publish=f.transport.calls.lastObject;app=acknowledge(f,publish)[@"metadata"];
    check([app[@"keep"] isEqual:@"fresh"],"publication copies newest complete unrelated native fields");
    f.state[@"metadata"]=app;[f.runtime tick];pump(.01);f.state[@"enabled"]=@NO;[f.runtime tick];pump(.01);
    restored=update(f.transport.calls.lastObject.payload)[@"metadata"];
    check([restored[RecipeKey] isEqual:@"native-fresh-at-publication"]&&[restored[@"keep"] isEqual:@"fresh"],
          "asynchronous publication captures fresh native recipe baseline rather than pre-analysis snapshot");

    // Never-ACKed A submission may have applied after departure. The ledger
    // survives absence, and a revisit restores it before permitting a new plan.
    f=[Fixture new];publish=submit(f);app=update(publish.payload)[@"metadata"];f.transport.manualFetch=YES;
    f.state[@"uri"]=InURI;f.state[@"uid"]=@"in-uid";f.state[@"metadata"]=@{ModeKey:@"auto"};
    f.state[@"nextURI"]=OutURI;f.state[@"nextUID"]=@"C-uid";f.state[@"nextMetadata"]=@{ModeKey:@"auto"};f.state[@"playbackID"]=@"departed-unknown";
    [f.runtime tick];pump(.01);
    check([f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==1,"unknown A submission retains recipe ownership through departed-record absence");
    f.state[@"uri"]=OutURI;f.state[@"uid"]=@"out-uid";f.state[@"metadata"]=app;
    f.state[@"nextURI"]=InURI;f.state[@"nextUID"]=@"in-uid";f.state[@"playbackID"]=@"revisited-unknown";
    [f.runtime tick];pump(.02);
    check(f.transport.calls.count==3&&[f.transport.calls.lastObject.method isEqual:@"UpdateContextTrack"]&&
          [update(f.transport.calls.lastObject.payload)[@"metadata"][RecipeKey] isEqual:@"native-original"],
          "revisited unknown recipe is restored before any new recipe can overwrite its baseline");
    cleanup=f.transport.calls.lastObject;restored=update(cleanup.payload)[@"metadata"];
    respond(cleanup,NSData.data,NO);pump(.02);f.state[@"metadata"]=restored;[f.runtime tick];pump(.02);
    check([f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==0&&f.transport.fetchCalls.count==3,
          "revisited unknown cleanup ACK and clean echo permit fresh pair analysis");

    // An unknown set may never have applied. Confirm its original baseline with
    // a bounded no-op transaction instead of retaining an unrecoverable lease.
    for(unsigned scenario=0;scenario<3;++scenario){
        f=[Fixture new];[f enableTransactions];publish=submit(f);f.transport.manualFetch=YES;
        NSDictionary *baseline=@{ModeKey:@"auto",RecipeKey:@"native-original",@"keep":@"fresh-never-applied"};
        f.state[@"metadata"]=baseline;
        if(scenario==2){
            f.state[@"uri"]=InURI;f.state[@"uid"]=@"in-uid";f.state[@"metadata"]=@{ModeKey:@"auto"};
            f.state[@"nextURI"]=OutURI;f.state[@"nextUID"]=@"C-uid";f.state[@"nextMetadata"]=@{ModeKey:@"auto"};
            f.state[@"playbackID"]=@"never-applied-departure";[f.runtime tick];pump(.01);
            f.state[@"uri"]=OutURI;f.state[@"uid"]=@"out-uid";f.state[@"metadata"]=baseline;
            f.state[@"nextURI"]=InURI;f.state[@"nextUID"]=@"in-uid";f.state[@"playbackID"]=@"never-applied-revisit";
        }else{
            if(scenario==1){f.now+=8;[f.runtime tick];pump(.01);f.now+=10;}
            else [f.runtime invalidate];
            f.state[@"paused"]=@YES;
        }
        [f.runtime tick];pump(.02);cleanup=f.transport.calls.lastObject;
        restored=update(cleanup.payload)[@"metadata"];
        check(f.transport.calls.count==3&&[cleanup.method isEqual:@"UpdateContextTrack"]&&
              [restored[RecipeKey] isEqual:@"native-original"]&&[restored[@"keep"] isEqual:@"fresh-never-applied"]&&
              [f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==1,
              "cancelled, timed-out, or revisited never-applied set reserves fresh no-op baseline confirmation");
        respond(publish,NSData.data,YES);pump(.01);
        check([f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==1,
              "late original set ACK cannot release a different baseline-confirmation reservation");
        f.state[@"metadata"]=restored;[f.runtime tick];pump(.01);
        respond(cleanup,NSData.data,NO);pump(.02);[f.runtime tick];pump(.01);
        check([f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==1&&[f.runtime.status[@"pending"] boolValue],
              "never-applied confirmation ACK and cached nonce still retain the original baseline");
        f.state[@"metadata"]=cleanMap(restored);[f.runtime tick];pump(.01);
        check([f.runtime.status[@"recipeOwnership"][@"owned"] intValue]==0&&
              ![f.runtime.status[@"phase"] isEqual:@"native-override"],
              "clean baseline confirmation settles never-applied ownership without external-override veto");
    }
}

#import "SGAutoDJStreamingPlan.h"
#import "SGAutoDJPlanner.h"
static NSString *FB=@"spotify:track:0000000000000000000001",*FC=@"spotify:track:0000000000000000000002";
static NSData*provided(NSString*u,NSString*i,NSDictionary*m){NSMutableData*t=NSMutableData.data,*p=NSMutableData.data;text(t,1,u);text(t,2,i);for(NSString*k in m){NSMutableData*e=NSMutableData.data;text(e,1,k);text(e,2,m[k]);bytes(t,3,e);}bytes(p,1,t);text(p,4,@"context");return p;}
static NSData*queueData(Fixture*f,NSDictionary*b,NSDictionary*c){NSMutableData*q=NSMutableData.data;integer(q,1,UINT64_MAX);bytes(q,2,provided(f.state[@"uri"],f.state[@"uid"],f.state[@"metadata"]));bytes(q,3,provided(FB,@"B-uid",b));bytes(q,3,provided(FC,@"C-uid",c));return q;}
static NSData*durationData(void){NSMutableData*g=NSMutableData.data,*r=NSMutableData.data;integer(g,1,10);NSArray*uris=@[FB,FC];for(int n=1;n<=2;++n){uint8_t gid[16]={0};gid[15]=n;NSMutableData*t=NSMutableData.data,*h=NSMutableData.data,*a=NSMutableData.data,*e=NSMutableData.data;bytes(t,1,[NSData dataWithBytes:gid length:16]);integer(t,7,400000);text(t,36,uris[n-1]);integer(h,1,1);integer(h,3,200);text(a,1,@"type.googleapis.com/spotify.metadata.Track");bytes(a,2,t);text(e,1,uris[n-1]);bytes(e,2,h);bytes(e,3,a);bytes(g,2,e);}bytes(r,1,g);return r;}
static NSData*computedFutureChoice(void){NSMutableData*o=NSMutableData.data,*t=NSMutableData.data,*ts=NSMutableData.data,*r=NSMutableData.data;integer(o,3,180000);integer(o,4,0);integer(o,5,8000);real32(o,6,1);real32(o,7,1);integer(o,8,16);integer(o,9,1);text(o,10,FB);text(o,11,FC);real32(o,16,120);real32(o,17,120);bytes(t,1,o);real32(t,2,.9f);for(unsigned i=1;i<=16;++i){NSMutableData*p=NSMutableData.data,*cp=NSMutableData.data;integer(p,1,i);integer(p,2,3);bytes(cp,1,p);real32(cp,2,.8f);bytes(t,3,cp);}bytes(ts,1,t);bytes(r,1,ts);return r;}
static Fixture*futureFixture(void){Fixture*f=[Fixture new];f.transport.manualFetch=YES;f.state[@"position"]=@0;f.state[@"contextURI"]=@"spotify:album:0000000000000000000003";f.state[@"metadata"]=@{@"A-only":@"preserve"};f.state[@"nextURI"]=FB;f.state[@"nextUID"]=@"B-uid";f.state[@"nextMetadata"]=@{@"B-only":@"preserve"};f.state[@"controlRevision"]=@1;f.state[@"fixtureSourceBounds"]=@YES;f.state[@"diagnosticFuturePairExclusive"]=@YES;f.state[@"futureIdentities"]=@[@{@"uri":FB,@"uid":@"B-uid"},@{@"uri":FC,@"uid":@"C-uid"}];[f enableTransactions];[f.runtime setFuturePairDurationRequestBuilder:^NSData*(NSArray*uris){check([uris isEqual:@[FB,FC]],"typed request exact real future B/C URIs");return [NSData dataWithBytes:(uint8_t[]){1}length:1];}];return f;}
static BOOL futureTerminal(Fixture*f){NSDictionary*s=f.runtime.futurePairStatus;return [s[@"cleaning"]boolValue]||[s[@"phase"]isEqual:@"failed"]||[s[@"phase"]isEqual:@"stopped"];}
static void missingFutureEvent(Fixture*f,const char*name){check(NO,name);fprintf(stderr,"future event failure: %s\n",f.runtime.futurePairStatus.description.UTF8String);exit(1);}
static void futureRespond(Fixture*f,Call*call,NSData*data){
    if(!call||!call.reply)missingFutureEvent(f,"future response requires an existing callback");
    __block BOOL delivered=NO;
    dispatch_async(dispatch_get_main_queue(),^{
        call.reply(data);
        // Native reply enqueues its Main processing BEFORE this FIFO marker.
        // This waits for the actual callback event, never advances f.now, and
        // does not guess a scheduler delay under parallel sanitizer/build load.
        dispatch_async(dispatch_get_main_queue(),^{delivered=YES;});
    });
    if(!waitFor(^BOOL{return delivered;}))missingFutureEvent(f,"future callback Main event completed within bounded host wait");
}
static void replyAt(Fixture*f,NSUInteger i,NSData*d){
    BOOL event=waitFor(^BOOL{return f.transport.calls.count>i||futureTerminal(f);});
    check(event&&f.transport.calls.count>i,"expected serialized future transport event exists");
    if(!event||f.transport.calls.count<=i)missingFutureEvent(f,"missing future RPC, guarded before indexing");
    futureRespond(f,f.transport.calls[i],d);
}
static void fetchReplyAt(Fixture*f,NSUInteger i,NSData*d){
    BOOL event=waitFor(^BOOL{return f.transport.fetchCalls.count>i||futureTerminal(f);});
    if(!event||f.transport.fetchCalls.count<=i)missingFutureEvent(f,"missing native future Fetch event, guarded before indexing");
    futureRespond(f,f.transport.fetchCalls[i],d);
}
static void throughB(Fixture*f){
    NSString*error=nil;check([f.runtime armFuturePairWithError:&error],"future arm accepted under exclusive real A");
    if(error)missingFutureEvent(f,"future arm failed before native work");
    [f.runtime tick];replyAt(f,0,queueData(f,@{@"B-only":@"preserve"},@{@"C-only":@"preserve"}));
    BOOL first=waitFor(^BOOL{return f.transport.fetchCalls.count==1||futureTerminal(f);});check(first&&f.transport.fetchCalls.count==1,"219 follows real native ordered queue");
    fetchReplyAt(f,0,mixabilityForPair(1,1,FB,FC));
    BOOL second=waitFor(^BOOL{return f.transport.fetchCalls.count==2||futureTerminal(f);});check(second&&f.transport.fetchCalls.count==2,"typed duration follows mixability");
    fetchReplyAt(f,1,durationData());
    if(!waitFor(^BOOL{return f.transport.calls.count>1||futureTerminal(f);})||f.transport.calls.count<=1)missingFutureEvent(f,"analysis RPC missing after native source durations");
    check([f.transport.calls[1].method isEqual:@"GetComputedTransitions"],"future native computed plan");
    replyAt(f,1,computedFutureChoice());replyAt(f,2,queueData(f,@{@"B-only":@"fresh"},@{@"C-only":@"fresh"}));
    if(!waitFor(^BOOL{return f.transport.calls.count>3||futureTerminal(f);})||f.transport.calls.count<=3)missingFutureEvent(f,"B publication missing after valid plan and fresh queue");
    check([f.transport.calls[3].method isEqual:@"UpdateContextTrack"],"valid future plan publishes B only");
}
static NSData*promotedQueue(Fixture*f,NSDictionary*b,NSDictionary*c){NSMutableData*q=NSMutableData.data;integer(q,1,9);bytes(q,2,provided(f.state[@"uri"],f.state[@"uid"],f.state[@"metadata"]));bytes(q,3,provided(FC,@"C-uid",c));bytes(q,3,provided(@"spotify:delimiter",@"delimiter0",@{}));bytes(q,3,provided(FB,@"B-uid",b));return q;}
#if SG_DRIVER && SG_AUTODJ_TEST
static NSDictionary *archiveIndex(NSString *directory) {
    NSData *data=[NSData dataWithContentsOfFile:[directory stringByAppendingPathComponent:@"index.json"]];
    return data?[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL]:nil;
}
static NSData *rejectedComputedResponse(void) { const uint8_t wire[]={0x0a,0x00};return [NSData dataWithBytes:wire length:sizeof wire]; }
static void nativePlanArchiveRegression(void) {
    NSString *directory=[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"autodj-plan-archive-%@",NSUUID.UUID.UUIDString]];
    SGAutoDJSetNativePlanArchiveDirectoryForTesting(directory);
    Fixture *f=[Fixture new];Call *first=begin(f);NSData *firstWire=rejectedComputedResponse();
    respond(first,firstWire,YES);
    check(waitFor(^BOOL{return [f.runtime.status[@"phase"] isEqual:@"fallback"];}),"empty decoded native candidate set reaches normal planner fallback");
    check(waitFor(^BOOL{return [archiveIndex(directory)[@"records"] count]==1;}),"normal planner response is archived asynchronously");
    NSDictionary *firstIndex=archiveIndex(directory);NSDictionary *one=[firstIndex[@"records"] lastObject];
    check([one[@"pairOccurrence"][@"outgoingUID"] isEqual:@"out-uid"]&&[one[@"pairOccurrence"][@"incomingUID"] isEqual:@"in-uid"],
          "archive binds outgoing and incoming occurrence IDs");
    check([one[@"rejectionReason"] isKindOfClass:NSString.class]&&[one[@"rejectionReason"] length]>0,
          "archive records the planner rejection reason");
    check([one[@"requestKind"]isEqual:@"production-planner"]&&
          [one[@"responseTiming"][@"requestKind"]isEqual:@"production-planner"],
          "normal production response is explicitly distinguished from read-only planning");
    NSDictionary *firstAudit=one[@"candidateAudit"],*firstTiming=one[@"responseTiming"];
    check([firstAudit[@"outgoingURI"]isEqual:one[@"pairOccurrence"][@"outgoingURI"]]&&
          [firstAudit[@"incomingURI"]isEqual:one[@"pairOccurrence"][@"incomingURI"]]&&
          [firstAudit[@"pairOccurrence"][@"outgoingUID"]isEqual:@"out-uid"]&&
          [firstAudit[@"pairOccurrence"][@"incomingUID"]isEqual:@"in-uid"]&&
          [firstAudit[@"status"]isEqual:@"no-admissible-candidates"],
          "decoded summary is bound to both exact identities from the response request");
    check([firstAudit[@"reasonCounts"][@"native-candidate-count-zero"]unsignedIntegerValue]==1&&
          [firstAudit[@"plannerStatus"]isEqual:@"rejected-native-plan"]&&
          [firstTiming[@"requestStatus"]isEqual:@"analyzing"]&&
          [firstTiming[@"responseLagSeconds"]doubleValue]>=0,
          "empty response records a concrete reason, request status and response lag");
    check([[NSData dataWithContentsOfFile:[directory stringByAppendingPathComponent:one[@"rawFile"]]] isEqual:firstWire],
          "archive preserves the exact original native response bytes");
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];CC_SHA256(firstWire.bytes,(CC_LONG)firstWire.length,digest);
    NSMutableString *expectedSHA=[NSMutableString string];for(NSUInteger i=0;i<sizeof digest;++i)[expectedSHA appendFormat:@"%02x",digest[i]];
    check([one[@"responseSHA256"] isEqual:expectedSHA],"archive SHA-256 matches the exact native bytes");

    f.state[@"uri"]=InURI;f.state[@"uid"]=@"in-uid";f.state[@"playbackID"]=@"promoted-B";
    f.state[@"metadata"]=f.state[@"nextMetadata"];f.state[@"nextURI"]=OutURI;f.state[@"nextUID"]=@"third-uid";
    f.state[@"nextMetadata"]=@{ModeKey:@"auto",@"incoming-native":@"third"};f.state[@"position"]=@1;f.now+=15;
    [f.runtime tick];
    check(waitFor(^BOOL{return f.transport.calls.count==2;}),"promoted occurrence requests its fresh B-to-C native analysis");
    Call *second=f.transport.calls.lastObject;NSData *secondWire=firstWire;
    respond(second,secondWire,YES);
    check(waitFor(^BOOL{return [archiveIndex(directory)[@"records"] count]==2;}),"promoted pair is appended without losing prior pair");
    NSArray *records=archiveIndex(directory)[@"records"];
    check([records[0][@"pairOccurrence"][@"outgoingUID"] isEqual:@"out-uid"]&&
          [records[1][@"pairOccurrence"][@"outgoingUID"] isEqual:@"in-uid"]&&
          [records[1][@"pairOccurrence"][@"incomingUID"] isEqual:@"third-uid"],
          "two-slot archive keeps previous and promoted current pair identities");
    NSDictionary *secondAudit=records[1][@"candidateAudit"];
    check([secondAudit[@"outgoingURI"]isEqual:records[1][@"pairOccurrence"][@"outgoingURI"]]&&
          [secondAudit[@"incomingURI"]isEqual:records[1][@"pairOccurrence"][@"incomingURI"]]&&
          [secondAudit[@"pairOccurrence"][@"outgoingUID"]isEqual:@"in-uid"]&&
          [secondAudit[@"pairOccurrence"][@"incomingUID"]isEqual:@"third-uid"]&&
          ![secondAudit[@"outgoingURI"]isEqual:records[0][@"candidateAudit"][@"outgoingURI"]],
          "promoted response summary cannot be attributed to the prior or future pair");
    check([[NSData dataWithContentsOfFile:[directory stringByAppendingPathComponent:records[1][@"rawFile"]]] isEqual:secondWire],
          "promoted pair archive retains its own response bytes");

    f.state[@"uri"]=OutURI;f.state[@"uid"]=@"out-uid";f.state[@"playbackID"]=@"promoted-C";
    f.state[@"metadata"]=@{ModeKey:@"auto"};f.state[@"nextURI"]=InURI;f.state[@"nextUID"]=@"fourth-uid";
    f.state[@"nextMetadata"]=@{ModeKey:@"auto"};f.state[@"position"]=@2;f.now+=15;
    [f.runtime tick];check(waitFor(^BOOL{return f.transport.calls.count==3;}),"next promoted occurrence requests another exact native response");
    respond(f.transport.calls.lastObject,firstWire,YES);
    check(waitFor(^BOOL{return [archiveIndex(directory)[@"records"]count]==2&&[archiveIndex(directory)[@"nextSequence"]unsignedIntegerValue]==3;}),
          "bounded archive advances its two-record ring on a third normal response");
    check([NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:NULL].count==3,
          "two-slot raw archive retains only its index and two protobuf files");
    NSArray *bounded=archiveIndex(directory)[@"records"];
    check([bounded[0][@"pairOccurrence"][@"outgoingUID"]isEqual:@"in-uid"]&&
          [bounded[1][@"pairOccurrence"][@"outgoingUID"]isEqual:@"out-uid"]&&
          [bounded[1][@"pairOccurrence"][@"incomingUID"]isEqual:@"fourth-uid"],
          "two-record retention keeps only the immediately previous and current production pairs");
    check([[NSData dataWithContentsOfFile:[directory stringByAppendingPathComponent:bounded[1][@"rawFile"]]]isEqual:firstWire],
          "ring overwrite preserves exact bytes for the newest normal response");
    [f.runtime invalidate];
    [NSFileManager.defaultManager removeItemAtPath:directory error:NULL];

    NSString *readDirectory=[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"autodj-readonly-archive-%@",NSUUID.UUID.UUIDString]];
    SGAutoDJSetNativePlanArchiveDirectoryForTesting(readDirectory);
    Fixture *preview=[Fixture new];preview.transport.manualFetch=YES;preview.state[@"automaticFuturePairScheduling"]=@NO;
    preview.state[@"controlRevision"]=@1;
    preview.state[@"contextURI"]=@"spotify:playlist:0123456789ABCDEFGHIJKL";preview.state[@"fixtureSourceBounds"]=@YES;
    preview.state[@"contextMetadata"]=@{};preview.state[@"metadata"]=@{};preview.state[@"nextMetadata"]=@{};
    NSArray *previewIdentity=@[preview.state[@"sessionID"],preview.state[@"contextURI"],preview.state[@"playbackID"],
        preview.state[@"uri"],preview.state[@"uid"],preview.state[@"controlRevision"]];
    preview.state[@"nativeSourceBounds"]=@{@"token":NSUUID.UUID.UUIDString,@"proof":@"TRACK_V4=10.duration7.sint32-ms",
        @"issuedAt":@(preview.now-1),@"expiresAt":@(preview.now+20),@"outgoingSeconds":@200,@"incomingSeconds":@100,
        @"identity":@{@"sessionID":preview.state[@"sessionID"],@"contextURI":preview.state[@"contextURI"],
            @"playbackID":preview.state[@"playbackID"],@"uri":preview.state[@"uri"],@"uid":preview.state[@"uid"],
            @"nextURI":preview.state[@"nextURI"],@"nextUID":preview.state[@"nextUID"],@"controlRevision":preview.state[@"controlRevision"]}};
    NSDictionary *origin=@{@"autoplay.is_autoplay":@"true",@"context_uri":preview.state[@"contextURI"]};
    preview.state[@"orderedQueueWitness"]=@{@"boundIdentity":previewIdentity,@"currentURI":OutURI,@"currentUID":@"out-uid",
        @"currentProvider":@"autoplay",@"currentComplete":@YES,@"currentStructurallyComplete":@YES,
        @"currentMetadata":origin,@"acceptedGeneration":@1,@"receivedAt":@(preview.now),@"queueRevision":@"readonly-rev-1",
        @"nextTracks":@[@{@"uri":InURI,@"uid":@"in-uid",@"provider":@"autoplay",@"kind":@"track",
            @"rawIndex":@0,@"initialSegment":@YES,@"complete":@YES,@"structurallyComplete":@YES,@"metadata":origin}]};
    [preview.runtime tick];check(preview.transport.fetchCalls.count==1&&preview.transport.calls.count==0,
          "read-only autoplay preview starts with metadata Fetch and no write");
    fetchReplyAt(preview,0,mixabilityForPair(1,1,OutURI,InURI));
    BOOL previewAnalysis=waitFor(^BOOL{return preview.transport.calls.count==1||! [preview.runtime.status[@"entryFlow"][@"readOnlyPending"]boolValue];});
    check(previewAnalysis&&preview.transport.calls.count==1,"read-only autoplay preview requests its exact native response");
    if(!preview.transport.calls.count){fprintf(stderr,"preview archive fixture: %s\n",preview.runtime.status.description.UTF8String);[NSFileManager.defaultManager removeItemAtPath:readDirectory error:NULL];return;}
    Call *previewRequest=preview.transport.calls[0];NSData *previewWire=computedResponse();respond(previewRequest,previewWire,YES);
    check(waitFor(^BOOL{return ![preview.runtime.status[@"entryFlow"][@"readOnlyPending"]boolValue];}),
          "read-only autoplay response reaches bounded planning completion");
    check(waitFor(^BOOL{return [archiveIndex(readDirectory)[@"records"]count]==1;}),
          "read-only autoplay response enters the same bounded raw archive");
    NSDictionary *previewRecord=[archiveIndex(readDirectory)[@"records"]lastObject];
    check([previewRecord[@"requestKind"]isEqual:@"read-only-entry-preview"]&&
          [previewRecord[@"pairOccurrence"][@"outgoingUID"]isEqual:@"out-uid"]&&
          [previewRecord[@"pairOccurrence"][@"incomingUID"]isEqual:@"in-uid"]&&
          [previewRecord[@"responseTiming"][@"requestID"]unsignedIntegerValue]>0&&
          [previewRecord[@"responseTiming"][@"queueRevision"]isEqual:@"readonly-rev-1"],
          "read-only archive labels purpose and both exact occurrence IDs");
    check([[NSData dataWithContentsOfFile:[readDirectory stringByAppendingPathComponent:previewRecord[@"rawFile"]]]isEqual:previewWire],
          "read-only archive stores byte-identical native response");
    unsigned char previewDigest[CC_SHA256_DIGEST_LENGTH];CC_SHA256(previewWire.bytes,(CC_LONG)previewWire.length,previewDigest);
    NSMutableString *previewSHA=[NSMutableString string];for(NSUInteger i=0;i<sizeof previewDigest;++i)[previewSHA appendFormat:@"%02x",previewDigest[i]];
    check([previewRecord[@"responseSHA256"]isEqual:previewSHA],"read-only archive SHA-256 is computed from exact response bytes");
    BOOL previewWrote=NO;for(Call *call in preview.transport.calls)if([call.method isEqual:@"UpdateContextTrack"])previewWrote=YES;
    check(!previewWrote&&![preview.runtime hasOwnedRecipeOrModeLease],
          "archiving read-only candidate does not publish or acquire metadata ownership");
    [preview.runtime invalidate];[NSFileManager.defaultManager removeItemAtPath:readDirectory error:NULL];
}
#endif
int main(void){@autoreleasepool{
 Fixture*f=futureFixture();[f.runtime tick];pump(.01);check(f.transport.calls.count==0&&f.transport.fetchCalls.count==0,"prearm exclusive flag blocks fresh default B mode/Fetch");throughB(f);
 NSDictionary*b=update(f.transport.calls[3].payload);check([b[@"uri"]isEqual:FB]&&[b[@"uid"]isEqual:@"B-uid"],"future outgoing update exact B occurrence");check([b[@"metadata"][@"B-only"]isEqual:@"fresh"],"future update preserves freshest whole B map");check([f.state[@"metadata"]isEqual:@{@"A-only":@"preserve"}],"real current A metadata untouched");check(f.transactionCompletes.count==0,"ACK cannot complete native transaction");
 NSMutableDictionary*bm=[b[@"metadata"]mutableCopy];[bm removeObjectForKey:TransactionKey];replyAt(f,3,contextResult(0,nil));check(f.transactionCompletes.count==0,"B ACK still awaits clean native echo");replyAt(f,4,queueData(f,bm,@{@"C-only":@"latest"}));check(f.transactionCompletes.count==1,"B authoritative clean echo completes only B nonce");NSDictionary*c=update(f.transport.calls[5].payload);check([c[@"uri"]isEqual:FC]&&[c[@"uid"]isEqual:@"C-uid"],"C mode acquisition follows B clean echo");check([c[@"metadata"][@"C-only"]isEqual:@"latest"],"C uses fresh native complete map");check(!c[@"metadata"][RecipeKey],"C carries no fabricated outgoing recipe");NSMutableDictionary*cm=[c[@"metadata"]mutableCopy];[cm removeObjectForKey:TransactionKey];replyAt(f,5,contextResult(0,nil));replyAt(f,6,queueData(f,bm,cm));check([f.runtime.futurePairStatus[@"catalogueReady"]boolValue],"future catalogue ready only after both native echoes");check(![f.runtime.futurePairStatus[@"sourceConsumptionVerified"]boolValue],"native rendering unverified stays explicit");check(f.transactionCompletes.count==2,"both transaction tokens complete independently");NSUInteger count=f.transport.calls.count;
 f.state[@"uri"]=FB;f.state[@"uid"]=@"B-uid";f.state[@"metadata"]=bm;f.state[@"playbackID"]=@"actual-B-playback";f.state[@"nextURI"]=FC;f.state[@"nextUID"]=@"C-uid";f.state[@"nextMetadata"]=cm;f.state[@"position"]=@1;[f.runtime tick];check([f.runtime.futurePairStatus[@"phase"]isEqual:@"adopted"],"actual B promotion adopts future plan once");check(f.transport.calls.count==count,"promotion does not rewrite/recreate source");
 // Independent selected plan fixture binds choice to REAL B/C, not supervisor A/B.
 {uint64_t seed=0;NSData*seedBytes=[[@[FB,FC]componentsJoinedByString:@"\n"]dataUsingEncoding:NSUTF8StringEncoding];SGAutoDJSeedUTF8(seedBytes.bytes,seedBytes.length,&seed);NSDictionary*expected=SGAutoDJStreamingDJPlan(computedFutureChoice(),FB,FC,200,200,0,8,seed,NULL);check([bm[RecipeKey]isEqual:expected[@"recipe"]],"published B recipe is intact native B/C seeded plan");uint64_t wrongSeed=0;NSData*wrongBytes=[[@[OutURI,FB]componentsJoinedByString:@"\n"]dataUsingEncoding:NSUTF8StringEncoding];SGAutoDJSeedUTF8(wrongBytes.bytes,wrongBytes.length,&wrongSeed);NSDictionary*wrong=SGAutoDJStreamingDJPlan(computedFutureChoice(),FB,FC,200,200,0,8,wrongSeed,NULL);check(![expected[@"recipe"]isEqual:wrong[@"recipe"]],"fixture distinguishes wrong supervisor A/B seed from future B/C seed");}
 // Clean both future baselines through native whole maps while actual A stays A.
 Fixture*k=futureFixture();throughB(k);NSMutableDictionary*kb=[update(k.transport.calls[3].payload)[@"metadata"]mutableCopy];[kb removeObjectForKey:TransactionKey];replyAt(k,3,contextResult(0,nil));replyAt(k,4,queueData(k,kb,@{@"C-only":@"fresh"}));NSMutableDictionary*kc=[update(k.transport.calls[5].payload)[@"metadata"]mutableCopy];[kc removeObjectForKey:TransactionKey];replyAt(k,5,contextResult(0,nil));replyAt(k,6,queueData(k,kb,kc));check([k.runtime.futurePairStatus[@"catalogueReady"]boolValue],"cleanup fixture accepted both writes");[k.runtime stopFuturePair];NSUInteger cursor=7;for(unsigned loop=0;loop<30&&[k.runtime.futurePairStatus[@"exclusiveAdmission"]boolValue];++loop){k.now+=.21;[k.runtime tick];pump(.01);if(k.transport.calls.count<=cursor)continue;Call*call=k.transport.calls[cursor++];if([call.method isEqual:@"GetQueue"])futureRespond(k,call,queueData(k,kb,kc));else if([call.method isEqual:@"UpdateContextTrack"]){NSDictionary*u=update(call.payload);NSMutableDictionary*m=[u[@"metadata"]mutableCopy];[m removeObjectForKey:TransactionKey];if([u[@"uri"]isEqual:FB])kb=m;else if([u[@"uri"]isEqual:FC])kc=m;else check(NO,"cleanup never targets actual A");futureRespond(k,call,contextResult(0,nil));}else check(NO,"cleanup does not plan or acquire");pump(.02);}
 check(![k.runtime.futurePairStatus[@"exclusiveAdmission"]boolValue],"exclusive future cleanup settles both baselines");check(!kb[RecipeKey]&&!kb[ModeKey]&&!kc[ModeKey],"future recipe and two owned auto modes restored absent");check([kb[@"B-only"]isEqual:@"fresh"]&&[kc[@"C-only"]isEqual:@"fresh"],"cleanup preserves unrelated canonical fields");check([k.state[@"uri"]isEqual:OutURI]&&[k.state[@"metadata"]isEqual:@{@"A-only":@"preserve"}],"cleanup never fabricates current state");
 // Timely B ACK and first clean queue at exact deadline must not submit C.
 Fixture*g=futureFixture();throughB(g);NSDictionary*gb=update(g.transport.calls[3].payload);NSMutableDictionary*gm=[gb[@"metadata"]mutableCopy];[gm removeObjectForKey:TransactionKey];replyAt(g,3,contextResult(0,nil));g.now+=8;replyAt(g,4,queueData(g,gm,@{}));check([g.runtime.futurePairStatus[@"cleaning"]boolValue],"same tick late echo retains cleanup ownership");check(g.transport.calls.count==5,"late B echo never acquires C");check(g.transactionCompletes.count==0,"late B clean read cannot retire nonce token");
 // Stop while B write unresolved cancels exactly one native lifetime, no C.
 Fixture*h=futureFixture();throughB(h);Counter*counter=h.transport.calls[3].counter;[h.runtime stopFuturePair];check(counter.acquisitions==1&&counter.cancellations==1,"future stop acquire/cancels pending native lifetime once");check(h.transport.calls.count==4,"stop does not publish C");check([h.runtime.futurePairStatus[@"cleaning"]boolValue],"future stop preserves conditional cleanup owner");
 // Snapshot reentry during native reply must not mutate the canceled action.
 {Fixture*j=futureFixture();__weak Fixture*weak=j;__block BOOL stopOnRead=NO;j.runtime=[[SGAutoDJStreamingRuntime alloc]initWithSnapshot:^NSDictionary*{NSDictionary*x=[weak snapshot];if(stopOnRead){stopOnRead=NO;[weak.runtime stopFuturePair];}return x;}clock:^double{return weak.now;}event:nil];[j.runtime setTransport:j.transport];[j enableTransactions];[j.runtime setFuturePairDurationRequestBuilder:^NSData*(NSArray*u){(void)u;return NSData.data;}];throughB(j);stopOnRead=YES;replyAt(j,3,contextResult(0,nil));check(j.transport.calls.count==4,"snapshot reentry obsolete ACK cannot dispatch cleanup/read/new action");check(j.transactionCompletes.count==0&&[j.runtime.futurePairStatus[@"cleaning"]boolValue],"reentrant stop preserves unresolved native ownership");}
 // A definitely undispatched registered nonce is COMPLETED, not left unresolved.
 {Fixture*j=futureFixture();__weak Fixture*weak=j;[j.runtime setMetadataTransactionPreparer:^NSDictionary*(NSDictionary*x,NSString*u,NSString*i,NSDictionary*m,NSString**e){(void)x;(void)u;(void)i;(void)e;NSMutableDictionary*bad=[m mutableCopy];bad[@"too-large"]=[@"x" stringByPaddingToLength:65537 withString:@"x" startingAtIndex:0];return @{@"metadata":bad,@"operationToken":@"never-dispatched"};}cancel:^(NSString*t){[weak.transactionCancels addObject:t];}complete:^(NSString*t){[weak.transactionCompletes addObject:t];}];NSString*e=nil;check([j.runtime armFuturePairWithError:&e],"predispatch fixture arm");[j.runtime tick];replyAt(j,0,queueData(j,@{},@{}));fetchReplyAt(j,0,mixabilityForPair(1,1,FB,FC));fetchReplyAt(j,1,durationData());replyAt(j,1,computedFutureChoice());replyAt(j,2,queueData(j,@{},@{}));check(j.transport.calls.count==3,"invalid prepared metadata never dispatches write");check([j.transactionCompletes containsObject:@"never-dispatched"]&&j.transactionCancels.count==0,"never dispatched token completed rather than canceled");}
 // Valid new SID/context ends old ownership even if new current is not a track.
 {Fixture*j=futureFixture();throughB(j);j.state[@"sessionID"]=@"newSID";j.state[@"contextURI"]=@"spotify:show:other";j.state[@"uri"]=@"spotify:episode:other";[j.runtime tick];check(![j.runtime.futurePairStatus[@"exclusiveAdmission"]boolValue],"unsupported new context ends exclusive old ownership");check([j.runtime.futurePairStatus[@"recipeLeases"][@"owned"]integerValue]==0&&[j.runtime.futurePairStatus[@"recipeLeases"][@"endedOwned"]integerValue]>0,"context end is not a false restore claim");check(j.transport.calls.count==4,"old target never written into new context");}
 // Promoted B preferred clean auto may lag canonical absence after restoration.
 {Fixture*j=futureFixture();throughB(j);NSMutableDictionary*jb=[update(j.transport.calls[3].payload)[@"metadata"]mutableCopy];[jb removeObjectForKey:TransactionKey];replyAt(j,3,contextResult(0,nil));replyAt(j,4,queueData(j,jb,@{}));NSMutableDictionary*jc=[update(j.transport.calls[5].payload)[@"metadata"]mutableCopy];[jc removeObjectForKey:TransactionKey];replyAt(j,5,contextResult(0,nil));replyAt(j,6,queueData(j,jb,jc));j.state[@"uri"]=FB;j.state[@"uid"]=@"B-uid";j.state[@"playbackID"]=@"actual-promoted-B";j.state[@"metadata"]=[jb copy];j.state[@"nextURI"]=FC;j.state[@"nextUID"]=@"C-uid";j.state[@"nextMetadata"]=[jc copy];[j.runtime stopFuturePair];NSUInteger cursor=7;for(unsigned loop=0;loop<30&&[j.runtime.futurePairStatus[@"exclusiveAdmission"]boolValue];++loop){j.now+=.21;[j.runtime tick];pump(.01);if(j.transport.calls.count<=cursor)continue;Call*call=j.transport.calls[cursor++];if([call.method isEqual:@"GetQueue"])futureRespond(j,call,promotedQueue(j,jb,jc));else {NSDictionary*u=update(call.payload);NSMutableDictionary*m=[u[@"metadata"]mutableCopy];[m removeObjectForKey:TransactionKey];if([u[@"uri"]isEqual:FB]){jb=m;NSMutableDictionary*source=[m mutableCopy];source[ModeKey]=@"auto";j.state[@"metadata"]=source;}else jc=m;futureRespond(j,call,contextResult(0,nil));}pump(.02);}check(![j.runtime.futurePairStatus[@"exclusiveAdmission"]boolValue],"promoted incoming B mode settles through new postACK canonical absence");check([j.state[@"metadata"][ModeKey]isEqual:@"auto"]&&!jb[ModeKey],"canonical settlement does not rewrite stale source-current projection");}
 #if SG_DRIVER && SG_AUTODJ_TEST
 nativePlanArchiveRegression();
 #endif
 printf("Future runtime adapter: %u checks, %u failures\n",checks,failures);return failures?1:0;
}}
