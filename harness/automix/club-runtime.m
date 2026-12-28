// Targeted offline integration. No account, Spotify process, audio or network.
#define SG_STYLE_REPLAN_FIXTURE 1
#import "production-runtime-fallback-regression.m"
#import "Shared/AutoMix/SGAutoDJTaste.h"

@interface SGAutoDJStreamingRuntime (ClubTests)
- (void)prepareClubOrder:(NSDictionary *)state now:(double)now;
- (BOOL)clubWindow:(NSDictionary *)state at:(double)now;
@end

static NSDictionary *clubWitness(Fixture *f, NSArray *order, unsigned rev) {
    NSDictionary *s=f.state;
    NSString *station=[@"spotify:station:" stringByAppendingString:[s[@"contextURI"] substringFromIndex:8]];
    NSDictionary *base=@{@"autoplay.is_autoplay":@"true",@"context_uri":station,@"duration":@"195000"};
    NSMutableDictionary *current=[base mutableCopy]; current[ModeKey]=@"auto";
    NSMutableData *wire=NSMutableData.data;
    integer(wire,1,rev);
    bytes(wire,2,automaticProvidedBy(s[@"uri"],s[@"uid"],current,@"autoplay"));
    for (NSNumber *number in order) {
        unsigned i=number.unsignedIntValue;
        NSString *uri=i==0 ? s[@"nextURI"] : [NSString stringWithFormat:@"spotify:track:%022u",i];
        NSString *uid=i==0 ? s[@"nextUID"] : [NSString stringWithFormat:@"club-%u",i];
        bytes(wire,3,automaticProvidedBy(uri,uid,i==0?current:base,@"autoplay"));
    }
    NSMutableDictionary *q=[SGAutoDJOrderedQueueDecode(wire,s[@"uri"],s[@"uid"],NULL) mutableCopy];
    q[@"setQueueSourceWire"]=[wire copy]; q[@"acceptedGeneration"]=@(rev); q[@"receivedAt"]=@(f.now);
    q[@"boundIdentity"]=@[s[@"sessionID"],s[@"contextURI"],s[@"playbackID"],s[@"uri"],s[@"uid"],s[@"controlRevision"]];
    return [q copy];
}

static NSData *clubAnalysis(NSString *a,NSString *b,float bpm) {
    NSMutableData *o=NSMutableData.data, *p=NSMutableData.data, *cp=NSMutableData.data;
    integer(o,3,180000); integer(o,4,0); integer(o,5,6000);
    real32(o,6,1); real32(o,7,1); text(o,10,a); text(o,11,b); real32(o,16,bpm); real32(o,17,120);
    integer(p,1,1); integer(p,2,1); bytes(cp,1,p); real32(cp,2,.8f);
    NSMutableData *t=NSMutableData.data,*ts=NSMutableData.data,*result=NSMutableData.data;
    bytes(t,1,o); real32(t,2,.9f); bytes(t,3,cp); bytes(ts,1,t); bytes(result,1,ts);
    return result;
}

static Fixture *clubFixture(void) {
    Fixture *f=automaticFixture();
    configureCapturedPair(f);
    f.state[@"clubOrderEnabled"]=@YES;
    f.state[@"prefetchUpcomingTracks"]=@YES;
    f.state[@"position"]=@17;
    f.state[@"orderedQueueWitness"]=clubWitness(f,@[@0,@1,@2,@3,@4],7);
    NSArray *rows=f.state[@"orderedQueueWitness"][@"nextTracks"];
    f.state[@"futureIdentities"]=@[rows[0],rows[1]];
    NSMutableDictionary *receipt=[pauseResumeReceiptForSnapshot(f.state) mutableCopy];
    [receipt addEntriesFromDictionary:@{@"startAms":@170000,@"durationMs":@20000,@"startBms":@0,
        @"recipe":@"test-recipe",@"transitionStyle":@"Long Blend",@"recipeSHA256":@"test-sha",
        @"reply":@{@"outgoingTrackInfo":@{@"trackInfoMatches":@YES,@"attacherMatches":@YES,
            @"expectedOutgoingFields":@{@"audio.fade_out_start_time":@"170000",@"audio.fade_out_duration":@"20000"},
            @"after":@{@"outStartMs":@170000,@"outDurationMs":@20000}},
            @"pendingProviderTiming":@{@"armed":@YES},@"outgoingRetention":@{@"retained":@YES}}}];
    [f.runtime setValue:receipt forKey:@"autoplayNativeReceipt"];
    [f.runtime setValue:firstPairBinding(f.state) forKey:@"pair"];
    // Match the real applied handoff. The autoplay writer owns A→B even
    // between receipts, so a tick must not restart catalogue planning.
    [f.runtime setValue:firstPairBinding(f.state) forKey:@"suppressedPair"];
    [f.runtime setAutoplayRecipeSubmitter:^(__unused NSDictionary *candidate, SGAutoDJCurrentRefreshCompletion completion) {
        check(NO,"a witness refresh cannot resubmit the already applied A to B handoff");
        completion(@{@"invoked":@NO});
    }];
    check([f.runtime playerMixReadyPair]!=nil,"an already bound autoplay pair is ready");
    [f.runtime prepareUpcomingCandidates:[f snapshot] now:f.now];
    check(f.transport.calls.count==4,"only the existing four adjacent reads");
    for (Call *c in f.transport.calls) {
        for (NSUInteger i=0;i<4;i++) {
            NSString *a=rows[i][@"uri"], *b=rows[i+1][@"uri"];
            if ([c.payload isEqual:SGAutoDJComputedTransitionsRequest(a,b,1.,1.,NULL)]) {
                c.reply(clubAnalysis(a,b,[@[@120,@86,@121,@88][i] floatValue]));
                break;
            }
        }
    }
    pump(.012);
    return f;
}

static BOOL prepareOrder(Fixture *f) {
    if (![f.runtime clubWindow:[f snapshot] at:f.now]) {
        fprintf(stderr,"initial club window not admitted\n");
        return NO;
    }
    [f.runtime prepareClubOrder:[f snapshot] now:f.now];
    waitFor(^BOOL{ return ![[f.runtime valueForKey:@"clubStatus"] isEqual:@"comparing"]; });
    return [f.runtime valueForKey:@"clubProposal"]!=nil;
}
static BOOL submitOrder(Fixture *f) {
    return [f.runtime submitClubOrderIfIdle:^{[f.state removeObjectForKey:@"orderedQueueWitness"];}];
}

static NSMutableDictionary *refreshClubWitness(Fixture *f, NSDictionary *original) {
    NSMutableDictionary *fresh=[original mutableCopy];
    fresh[@"receivedAt"]=@(f.now);
    fresh[@"acceptedGeneration"]=@([original[@"acceptedGeneration"] unsignedIntegerValue]+1);
    return fresh;
}

static void checkClubOrderedReader(void) {
    Fixture *f=clubFixture();
    NSData *wire=f.state[@"orderedQueueWitness"][@"setQueueSourceWire"];
    SGAutoDJOrderedQueue *reader=[[SGAutoDJOrderedQueue alloc] initWithSnapshot:^{return [f snapshot];}
        clock:^double{return f.now;}];
    [reader setTransport:f.transport];
    check([reader requestRefresh:NULL] && [f.transport.calls.lastObject.method isEqual:@"GetQueue"],
        "read the native queue through the same ordered reader as playback");
    f.transport.calls.lastObject.reply(wire);
    if (!waitFor(^BOOL{ return [reader witness]!=nil; })) {
        check(NO,"reader decodes and binds the autoplay queue");
        return;
    }
    f.state[@"orderedQueueWitness"]=[reader witness];
    check(prepareOrder(f),"rank from the ordered reader's accepted generation");
    f.now+=1.1;
    check(![reader witness],"the real reader withdraws the proof after one second");
    [f.state removeObjectForKey:@"orderedQueueWitness"];
    check(!submitOrder(f) && SGAutoDJPrerequisiteReadsAllowed(f.runtime) && f.transport.calls.count==5,
        "waiting leaves the reader idle until the regular refresh");
    __weak SGAutoDJOrderedQueue *weakReader=reader;
    __block BOOL submitted=NO;
    reader.didUpdate=^{
        f.state[@"orderedQueueWitness"]=[weakReader witness];
        submitted=[f.runtime submitClubOrderIfIdle:^{ [weakReader invalidate]; }];
    };
    check([reader requestRefresh:NULL] && f.transport.calls.count==6 &&
        [f.transport.calls.lastObject.method isEqual:@"GetQueue"],"regular refresh performs a single ordered read");
    f.transport.calls.lastObject.reply(wire);
    check(waitFor(^BOOL{ return submitted; }) && f.transport.calls.count==7 &&
        [f.transport.calls.lastObject.method isEqual:@"SetQueue"] && ![reader witness],
        "the ordered reader callback releases one write and invalidates the read before dispatch");
}

static void checkClubWitnessWait(void) {
    Fixture *slow=clubFixture();
    __block unsigned refreshes=0;
    slow.runtime.clubOrderDidChange=^{ ++refreshes; };
    [slow.runtime prepareClubOrder:[slow snapshot] now:slow.now];
    slow.now+=2.;
    check(waitFor(^BOOL{ return ![slow.runtime valueForKey:@"clubTicket"]; }) &&
        ![slow.runtime valueForKey:@"clubProposal"] && !refreshes && !submitOrder(slow) &&
        ![slow.runtime reservesNativeTransport],"ranking completed after the deadline cannot request a refresh");
    for (NSString *kind in @[@"missing",@"aged"]) {
        Fixture *f=clubFixture();
        NSDictionary *original=f.state[@"orderedQueueWitness"];
        check(prepareOrder(f),"candidate ranked just before the next ordered read");
        f.now+=1.12;
        if ([kind isEqual:@"missing"]) [f.state removeObjectForKey:@"orderedQueueWitness"];
        __block unsigned invalidations=0;
        check(![f.runtime submitClubOrderIfIdle:^{ ++invalidations; }] && !invalidations &&
            [f.runtime valueForKey:@"clubProposal"] && [[f.runtime valueForKey:@"clubStatus"] isEqual:@"awaiting-witness"],
            "unavailable or aged proof defers the exact proposal without invalidating reads");
        check(![f.runtime reservesNativeTransport] && SGAutoDJPrerequisiteReadsAllowed(f.runtime) &&
            ![f.runtime awaitingClubOrderEcho] && ![f.runtime claimClubOrderRead] && f.transport.calls.count==4,
            "the regular ordered reader remains free and no echo or write starts");
        [f.runtime tick];
        check([f.runtime valueForKey:@"clubProposal"] && ![f.runtime reservesNativeTransport] &&
            f.transport.calls.count==4,"a normal tick can run while the proposal waits");
        f.now+=.13;
        f.state[@"orderedQueueWitness"]=refreshClubWitness(f,original);
        check(submitOrder(f) && f.transport.calls.count==5 && [f.transport.calls.lastObject.method isEqual:@"SetQueue"] &&
            !submitOrder(f),"one fresh identical read releases one write");
    }
    for (NSString *kind in @[@"control",@"player",@"adjacency",@"edit",@"disabled",@"cancel",@"deadline",
        @"tick-deadline",@"wire",@"revision",@"identity",@"future",@"invalid-generation",@"invalid-row",@"repeated",@"committed"]) {
        Fixture *f=clubFixture();
        NSDictionary *original=f.state[@"orderedQueueWitness"];
        check(prepareOrder(f),"prepare candidate before invalidation");
        [f.state removeObjectForKey:@"orderedQueueWitness"];
        f.now+=.2;
        check(!submitOrder(f) && [f.runtime valueForKey:@"clubProposal"],"missing proof is never permission to write");
        f.now+=.1;
        if ([kind isEqual:@"control"]) f.state[@"controlRevision"]=@11;
        else if ([kind isEqual:@"player"]) f.state[@"playbackID"]=@"other";
        else if ([kind isEqual:@"adjacency"]) f.state[@"futureIdentities"]=@[original[@"nextTracks"][0],original[@"nextTracks"][2]];
        else if ([kind isEqual:@"edit"]) [f.runtime preserveUserQueueOrder];
        else if ([kind isEqual:@"disabled"]) f.state[@"clubOrderEnabled"]=@NO;
        else if ([kind isEqual:@"cancel"]) [f.runtime invalidate];
        else if ([kind isEqual:@"committed"]) [f.runtime setValue:@"B-C" forKey:@"autoCandidateID"];
        else if ([kind hasSuffix:@"deadline"]) {
            f.now=[[f.runtime valueForKey:@"clubProposal"][@"expires"] doubleValue];
            if ([kind isEqual:@"tick-deadline"]) {
                [f.runtime tick];
                check(![f.runtime valueForKey:@"clubProposal"],"tick retires an expired proposal even without submit");
            } else f.state[@"orderedQueueWitness"]=refreshClubWitness(f,original);
        } else {
            NSMutableDictionary *q=refreshClubWitness(f,original);
            if ([kind isEqual:@"wire"]) q=[clubWitness(f,@[@0,@1,@3,@2,@4],7) mutableCopy];
            else if ([kind isEqual:@"revision"]) q[@"queueRevision"]=@8;
            else if ([kind isEqual:@"identity"]) q[@"boundIdentity"]=@[];
            else if ([kind isEqual:@"future"]) q[@"receivedAt"]=@(f.now+1.);
            else if ([kind isEqual:@"invalid-generation"]) q[@"acceptedGeneration"]=@YES;
            else if ([kind isEqual:@"invalid-row"]) q[@"nextTracks"]=@[];
            else if ([kind isEqual:@"repeated"]) q=[original mutableCopy];
            if ([kind isEqual:@"wire"] || [kind isEqual:@"revision"] || [kind hasPrefix:@"invalid-"]) f.now+=1.2;
            f.state[@"orderedQueueWitness"]=q;
        }
        check(!submitOrder(f) && ![f.runtime valueForKey:@"clubProposal"] &&
            ![f.runtime reservesNativeTransport] && f.transport.calls.count==4,kind.UTF8String);
        f.state[@"orderedQueueWitness"]=refreshClubWitness(f,original);
        check(!submitOrder(f) && f.transport.calls.count==4,"a later identical proof cannot resurrect a canceled proposal");
    }
}

// Vitrine DJ owns the session and set. Test the production duration reader and
// planner with its actual UID format, a native context queue and no B/C scheduling.
static void checkVitrinePair(void) {
    Fixture *f=automaticFixture();
    NSString *context=@"spotify:internal:vitrine-dj:2AA331C8-B610-45AA-B95F-88130BE5898C";
    [f.state removeObjectForKey:@"fixtureSourceBounds"];
    [f.runtime setCurrentRecipeRefreshSubmitter:^(NSDictionary *candidate, SGAutoDJCurrentRefreshCompletion completion) {
        (void)candidate; (void)completion;
    }];
    f.state[@"contextURI"]=context;
    f.state[@"uid"]=[context stringByAppendingString:@":932DCA95-182F-4D96-94D6-605EAF55E2A3"];
    f.state[@"nextUID"]=[context stringByAppendingString:@":25EDE4C3-EA11-4B4F-B06B-2B24420A51B8"];
    f.state[@"currentPairOnly"]=@YES;
    f.state[@"entryRequiresOrderedProof"]=@YES;
    f.state[@"vitrineDJPair"]=@YES;
    f.state[@"prefetchUpcomingTracks"]=@NO;
    f.state[@"clubOrderEnabled"]=@NO;
    f.state[@"futureIdentities"]=@[];
    f.state[@"position"]=@2;
    f.state[@"contextMetadata"]=@{@"context_description":@"Vitrine DJ"};
    f.state[@"metadata"]=@{@"context_uri":context};
    f.state[@"nextMetadata"]=@{@"context_uri":context};
    NSString *a=f.state[@"uri"], *b=f.state[@"nextURI"];
    NSMutableData *wire=NSMutableData.data;
    integer(wire,1,7);
    bytes(wire,2,automaticProvidedBy(a,f.state[@"uid"],f.state[@"metadata"],@"context"));
    bytes(wire,3,automaticProvidedBy(b,f.state[@"nextUID"],f.state[@"nextMetadata"],@"context"));
    NSMutableDictionary *w=[SGAutoDJOrderedQueueDecode(wire,a,f.state[@"uid"],NULL) mutableCopy];
    w[@"boundIdentity"]=@[f.state[@"sessionID"],context,f.state[@"playbackID"],a,f.state[@"uid"],f.state[@"controlRevision"]];
    w[@"acceptedGeneration"]=@7; w[@"receivedAt"]=@(f.now);
    f.state[@"orderedQueueWitness"]=w;
    check([SGAutoDJOrderedCurrentPairAdmission(w,f.state,f.now)[@"allowed"] boolValue],"adjacent DJ song occurrences with context providers");
    SGAutoDJSourceDurationProbe *probe=[[SGAutoDJSourceDurationProbe alloc] initWithSnapshot:^{return [f snapshot];}
        clock:^double{return f.now;} request:^NSData *(NSArray *uris) {
        check([uris isEqual:@[a,b]],"DJ durations are requested for the exact visible pair");
        return [NSData dataWithBytes:"x" length:1];
    }];
    [probe setTransport:f.transport]; [probe observeAutomatically]; [probe tick];
    check([probe.status[@"pending"] boolValue],"DJ context is eligible for duration lookup");
    if (!f.transport.fetchCalls.count) return;
    futureRespond(f,f.transport.fetchCalls.lastObject,durationDataForURIs(@[a,b]));
    NSDictionary *live=[probe augmentSnapshot:[f snapshot]];
    NSDictionary *bounds=SGAutoDJVerifiedSourceBounds(live,f.now);
    check(bounds!=nil,"verified DJ durations accepted");
    if (!bounds) return;
    NSMutableDictionary *stale=[live mutableCopy]; stale[@"nextUID"]=@"inserted";
    check(!SGAutoDJVerifiedSourceBounds(stale,f.now),"changed DJ occurrence invalidates durations");
    check(!SGAutoDJVerifiedSourceBounds(live,f.now+31),"expired DJ durations cannot be reused");
    f.state[@"sourceDurationBounds"]=bounds;
    f.state[@"sourceDurationToken"]=live[@"sourceDurationToken"];
    f.state[@"nativeSourceBounds"]=bounds;
    [f.runtime tick];
    check(f.transport.fetchCalls.count==2,"ordinary DJ set reaches mixability service");
    if (f.transport.fetchCalls.count==2) {
        fetchReplyAt(f,1,mixabilityForPair(1,1,a,b));
        check(waitFor(^BOOL{ for(Call *c in f.transport.calls) if([c.method isEqual:@"GetComputedTransitions"])return YES;return NO;}),
            "DJ set reaches transition analysis");
    }
    for(Call *c in f.transport.calls)
        check(![c.method isEqual:@"SetQueue"]&&![c.method isEqual:@"Seek"]&&![c.method isEqual:@"Play"],"analysis preserves the DJ queue and playback position");
}

int main(void) { @autoreleasepool {
    checkVitrinePair();
    checkClubOrderedReader();
    checkClubWitnessWait();
    Fixture *f=clubFixture();
    BOOL ready=prepareOrder(f);
    check(ready,"rankings produce a bound one-row proposal behind B");
    if (!ready) return 1;
    check(submitOrder(f) && f.transport.calls.count==5,"one local SetQueue, no play, seek or skip");
    if (f.transport.calls.count<5) return 1;
    Call *change=f.transport.calls[4];
    check([change.method isEqual:@"SetQueue"] && [f.runtime reservesNativeTransport],"queue mutation holds the writer");
    change.reply(NSData.data); pump(.01);
    check([f.runtime awaitingClubOrderEcho],"empty success cannot prove ordering");
    f.state[@"orderedQueueWitness"]=clubWitness(f,@[@0,@2,@1,@3,@4],8);
    check([f.runtime awaitingClubOrderEcho] && ![f.runtime claimClubOrderRead] &&
          [f.runtime reservesNativeTransport],"asynchronous comparison holds the writer and suppresses more reads");
    check(waitFor(^BOOL{ return [[f.runtime valueForKey:@"clubStatus"] isEqual:@"waiting-for-player-order"]; }) &&
        [f.runtime awaitingClubOrderEcho],"fresh native echo alone cannot replace player adjacency");
    NSArray *newOrder=f.state[@"orderedQueueWitness"][@"nextTracks"];
    f.state[@"futureIdentities"]=@[newOrder[0],newOrder[1]];
    check(![f.runtime awaitingClubOrderEcho] && [[f.runtime valueForKey:@"clubStatus"] isEqual:@"confirmed"],
        "exact ordered bytes and player adjacency confirm B D C E F and preserve CURRENT");
    check([f.runtime playerMixReadyPair]!=nil,"same ready pair after reordering");
    [f.runtime prepareClubOrder:[f snapshot] now:f.now];
    check(!submitOrder(f) && f.transport.calls.count==5,"cannot reorder twice in one play");

    for (NSString *key in @[@"loading",@"paused",@"sing",@"airPlay",@"sleepTimerActive",@"preserveUpcomingGapless",
        @"manualPairOnly",@"late",@"stale",@"head",@"identity",@"edit",@"off",@"unprepared",@"control",@"pending",@"committed",@"deferred"]) {
        Fixture *test=clubFixture();
        if ([key isEqual:@"late"]) test.state[@"position"]=@154;
        else if ([key isEqual:@"stale"]) test.now+=1.5;
        else if ([key isEqual:@"head"]) test.state[@"futureIdentities"]=@[];
        else if ([key isEqual:@"identity"]) test.state[@"playbackID"]=@"changed";
        else if ([key isEqual:@"edit"]) [test.runtime preserveUserQueueOrder];
        else if ([key isEqual:@"off"]) test.state[@"clubOrderEnabled"]=@NO;
        else if ([key isEqual:@"unprepared"]) [test.runtime setValue:nil forKey:@"autoplayNativeReceipt"];
        else if ([key isEqual:@"control"]) test.state[@"controlRevision"]=@12;
        else if ([key isEqual:@"pending"]) [test.runtime setValue:@YES forKey:@"autoPending"];
        else if ([key isEqual:@"committed"]) [test.runtime setValue:@"B-C" forKey:@"autoCandidateID"];
        else if ([key isEqual:@"deferred"]) [test.runtime setValue:@"club-1" forKey:@"clubDeferredUID"];
        else test.state[key]=@YES;
        check(![test.runtime clubWindow:[test snapshot] at:test.now],key.UTF8String);
        [test.runtime prepareClubOrder:[test snapshot] now:test.now];
        check(![test.runtime valueForKey:@"clubTicket"] && !submitOrder(test) && test.transport.calls.count==4,
            "protected playback never stages or submits a write");
    }
    Fixture *stale=clubFixture();
    check(prepareOrder(stale),"prepare before external edit");
    stale.state[@"orderedQueueWitness"]=clubWitness(stale,@[@0,@1,@3,@2,@4],9);
    check(!submitOrder(stale) && stale.transport.calls.count==4,"discard earlier proposal on new revision");
    Fixture *timeout=clubFixture();
    check(prepareOrder(timeout) && submitOrder(timeout),"transport timeout fixture");
    check(![timeout.runtime claimClubOrderRead],"do not poll inside the writer call");
    for (unsigned i=0;i<6;i++) {
        timeout.now+=.25;
        check([timeout.runtime claimClubOrderRead] && ![timeout.runtime claimClubOrderRead],"one echo request per interval");
    }
    timeout.now+=.25;
    check(![timeout.runtime claimClubOrderRead],"hard cap on reads even when the player keeps returning the old revision");
    timeout.now+=.4;
    check(![timeout.runtime awaitingClubOrderEcho] && ![timeout.runtime reservesNativeTransport],"deadline releases the arbiter");
    timeout.state[@"orderedQueueWitness"]=clubWitness(timeout,@[@0,@1,@2,@3,@4],8);
    check(![timeout.runtime clubWindow:[timeout snapshot] at:timeout.now],"unknown outcome prevents a second write");
    Fixture *mismatch=clubFixture();
    check(prepareOrder(mismatch) && submitOrder(mismatch),"external edit race fixture");
    mismatch.state[@"orderedQueueWitness"]=clubWitness(mismatch,@[@0,@3,@1,@2,@4],11);
    check([mismatch.runtime awaitingClubOrderEcho] &&
        waitFor(^BOOL{ return [[mismatch.runtime valueForKey:@"clubStatus"] isEqual:@"unconfirmed"]; }),
        "an unrelated changed revision never counts as our requested order");
    check(mismatch.transport.calls.count==5,"no corrective rewrite on an external edit");
    printf("club runtime: %u checks, %u failures\n",checks,failures);
    return failures!=0;
} }
