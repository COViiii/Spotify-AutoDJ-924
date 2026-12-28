// The existing offline fake transport answers GetQueue only. The original
// fixture suite's main is deliberately not run and no SetQueue is sent.
#define main orderedQueueFixtureMain
#import "ordered-queue.m"
#undef main
#import "Shared/AdBlock/Protobuf.h"

static NSString *clubStation(NSString *seed) {
    return [@"spotify:station:" stringByAppendingString:[seed substringFromIndex:8]];
}

static NSData *clubRow(NSString *uri, NSString *uid, NSDictionary *extra) {
    NSMutableDictionary *metadata=[@{@"context_uri":clubStation(A),@"autoplay.is_autoplay":@"true",
        @"iteration":@"0",@"fixture.note":uid} mutableCopy];
    [metadata addEntriesFromDictionary:extra];
    return provided(track(uri,uid,metadata),@"autoplay",@[],@[]);
}

static NSData *clubGet(uint64_t revision, NSData *current, NSArray *next, NSArray *history) {
    NSMutableData *wire=[NSMutableData data];
    num(wire,1,revision); bytes(wire,2,current);
    for (NSData *r in next) bytes(wire,3,r);
    for (NSData *r in history) bytes(wire,4,r);
    return wire;
}

// Independently construct the entire expected SetQueue payload. Comparing
// the raw bytes covers key order, metadata, history and trailing opaque rows.
static NSData *clubExpected(uint64_t revision, NSArray *next, NSArray *history) {
    NSMutableData *wire=[NSMutableData data];
    num(wire,3,revision);
    for (NSData *r in next) bytes(wire,1,r);
    for (NSData *r in history) bytes(wire,2,r);
    return wire;
}

static NSMutableDictionary *clubSnapshot(NSData *wire, NSUInteger generation) {
    NSArray *top=SGPBParse(wire);
    NSArray *current=SGPBParse(SGPBFirst(top,2).payload);
    NSArray *item=SGPBParse(SGPBFirst(current,1).payload);
    NSString *uri=SGPBText(SGPBFirst(item,1)), *uid=SGPBText(SGPBFirst(item,2));
    NSMutableDictionary *w=[SGAutoDJOrderedQueueDecode(wire,uri,uid,NULL) mutableCopy];
    if (!w) return nil;
    w[@"setQueueSourceWire"]=wire;
    w[@"boundIdentity"]=@[@"sid",uri,@"playing-A",uri,uid,@7];
    w[@"acceptedGeneration"]=@(generation);
    w[@"receivedAt"]=@(10.+generation*.01);
    return w;
}

static NSArray *clubReplacing(NSArray *source, NSUInteger index, NSData *item) {
    NSMutableArray *copy=[source mutableCopy];
    copy[index]=item;
    return copy;
}

// Reverse the track fields without changing its decoded metadata map.
static NSData *clubReorderedWire(NSData *providedRow) {
    return SGPBEdit(providedRow,@[@1],^NSData *(NSData *item) {
        return SGPBSerialize(SGPBParse(item).reverseObjectEnumerator.allObjects);
    });
}

static void clubSynthetic(void) {
    NSString *D=@"spotify:track:dddddddddddddddddddddd", *E=@"spotify:track:eeeeeeeeeeeeeeeeeeeeee";
    NSString *F=@"spotify:track:ffffffffffffffffffffff", *G=@"spotify:track:gggggggggggggggggggggg";
    NSData *current=row(A,@"a",@{@"context_uri":A,@"iteration":@"0",
        @"automix.auto_transition_recipe":@"a-to-b",@"audio.fade_out_duration":@"20000"});
    NSData *b=clubRow(B,@"b",@{@"audio.fade_in_duration":@"20000",@"audio.fade_overlap":@"20000",
        @"audio.fade_in_start_time":@"0",@"automix.mode":@"auto",@"automix.transition_uri":@"prepared"});
    NSData *c=clubRow(C,@"c",@{}), *d=clubRow(D,@"d",@{}), *e=clubRow(E,@"e",@{}), *f=clubRow(F,@"f",@{});
    NSData *tail=provided(track(G,@"g",@{@"manually_queued":@"true"}),@"queue",@[],@[]);
    NSArray *next=@[b,c,d,e,f,tail];
    NSArray *history=@[row(G,@"prev-1",@{@"old":@"one"}),row(B,@"prev-2",@{@"old":@"two"})];
    const uint64_t rev=UINT64_MAX-1;
    NSData *original=clubGet(rev,current,next,history);
    __block double now=10.;
    NSDictionary *snapshot=@{@"sessionID":@"sid",@"contextURI":A,@"playbackID":@"playing-A",
        @"uri":A,@"uid":@"a",@"nextURI":B,@"nextUID":@"b",@"controlRevision":@7};
    SGAutoDJOrderedQueue *queue=[[SGAutoDJOrderedQueue alloc] initWithSnapshot:^{return snapshot;}
        clock:^{return now;}];
    Transport *transport=Transport.new;
    [queue setTransport:transport];
    CHECK([queue requestRefresh:NULL]);
    if (!transport.replies.count) return;
    answer(transport,0,original);
    NSDictionary *before=queue.witness;
    CHECK(before && [before[@"setQueueSourceWire"] isEqual:original] &&
          [before[@"boundIdentity"] isEqual:@[@"sid",A,@"playing-A",A,@"a",@7]]);
    if (!before) return;
    CHECK([SGAutoDJOrderedCurrentPairAdmission(before,snapshot,now)[@"allowed"] boolValue]);
    NSMutableDictionary *changedNext=[snapshot mutableCopy];
    changedNext[@"nextUID"]=@"another-b";
    CHECK(![SGAutoDJOrderedCurrentPairAdmission(before,changedNext,now)[@"allowed"] boolValue]);
    for (NSNumber *index in @[@0,@1,@4,@5,@(NSUIntegerMax)])
        CHECK(!SGAutoDJOrderedClubRequest(before,index.unsignedIntegerValue));
    for (NSUInteger index=2;index<=3;++index) {
        NSArray *order=index==2 ? @[b,d,c,e,f,tail] : @[b,e,c,d,f,tail];
        NSData *request=SGAutoDJOrderedClubRequest(before,index);
        CHECK([request isEqual:clubExpected(rev,order,history)]);
        CHECK([before[@"setQueueSourceWire"] isEqual:clubGet(rev,current,next,history)]);
        CHECK(!SGAutoDJOrderedClubEcho(before,before,index));
        now+=.125;
        CHECK([queue requestRefresh:NULL]);
        if (transport.replies.count<=index-1) return;
        answer(transport,index-1,clubGet(rev+1,current,order,history));
        NSDictionary *after=queue.witness;
        CHECK(SGAutoDJOrderedClubEcho(before,after,index));
        if (!after) return;
        CHECK([SGAutoDJOrderedCurrentPairAdmission(after,snapshot,now)[@"allowed"] boolValue]);
        CHECK(!SGAutoDJOrderedClubEcho(before,after,5-index));
        CHECK(!SGAutoDJOrderedClubEcho(before,after,1));
        NSMutableDictionary *stale=[after mutableCopy];
        stale[@"acceptedGeneration"]=before[@"acceptedGeneration"];
        CHECK(!SGAutoDJOrderedClubEcho(before,stale,index));
        for (NSUInteger i=0;i<6;++i) {
            NSMutableDictionary *foreign=[after mutableCopy];
            NSMutableArray *binding=[after[@"boundIdentity"] mutableCopy];
            binding[i]=i==5 ? @8 : @"changed";
            foreign[@"boundIdentity"]=binding;
            CHECK(!SGAutoDJOrderedClubEcho(before,foreign,index));
        }
        NSMutableArray *damaged=[NSMutableArray arrayWithArray:@[
            clubGet(rev,current,order,history), clubGet(rev+1,current,next,history),
            clubGet(rev+1,row(A,@"a",@{@"context_uri":A}),order,history),
            clubGet(rev+1,clubReorderedWire(current),order,history),
            clubGet(rev+1,current,order,@[]),clubGet(rev+1,current,order,history.reverseObjectEnumerator.allObjects),
            clubGet(rev+1,current,order,clubReplacing(history,0,clubReorderedWire(history[0]))),
            clubGet(rev+1,current,order,[history arrayByAddingObject:row(F,@"prev-3",@{})]),
            clubGet(rev+1,current,[order subarrayWithRange:NSMakeRange(0,order.count-1)],history)]];
        for (NSUInteger i=0;i<order.count;i++) {
            NSData *altered=clubReorderedWire(order[i]);
            CHECK(altered && ![altered isEqual:order[i]]);
            [damaged addObject:clubGet(rev+1,current,clubReplacing(order,i,altered),history)];
        }
        for (NSData *wire in damaged) {
            NSDictionary *wrong=clubSnapshot(wire,100);
            CHECK(wrong && !SGAutoDJOrderedClubEcho(before,wrong,index));
        }
    }
    now+=1.001;
    CHECK(!queue.witness && !SGAutoDJOrderedClubRequest(queue.witness,2));
    CHECK(![SGAutoDJOrderedCurrentPairAdmission(before,snapshot,now)[@"allowed"] boolValue]);
    [queue invalidate];
    CHECK(transport.calls==3);
    NSMutableDictionary *bad=[before mutableCopy];
    bad[@"queueRevision"]=@"1";
    CHECK(!SGAutoDJOrderedClubRequest(bad,2));
    bad=[before mutableCopy];
    bad[@"setQueueSourceWire"]=clubGet(rev,current,clubReplacing(next,2,clubRow(D,@"d",@{@"extra":@"field"})),history);
    CHECK(!SGAutoDJOrderedClubRequest(bad,2));
    bad[@"setQueueSourceWire"]=[original subdataWithRange:NSMakeRange(0,original.length-1)];
    CHECK(!SGAutoDJOrderedClubRequest(bad,3));
    CHECK(!SGAutoDJOrderedClubRequest(clubSnapshot(clubGet(0,current,next,history),1),2));
    CHECK(!SGAutoDJOrderedClubRequest(clubSnapshot(clubGet(rev,current,@[b,c,d],history),1),2));
    CHECK(!SGAutoDJOrderedClubRequest(clubSnapshot(clubGet(rev,current,@[b,c,d,e],history),1),3));
    NSData *manualTrack=provided(track(@"spotify:track:mmmmmmmmmmmmmmmmmmmmmm",@"manual",
        @{@"manually_queued":@"true"}),@"queue",@[],@[]);
    for (NSUInteger index=2;index<=3;++index) {
        for (NSUInteger i=0;i<=index+1;++i) {
            NSArray *manual=clubReplacing(next,i,manualTrack);
            NSDictionary *manualRow=clubSnapshot(clubGet(rev,current,manual,history),1);
            CHECK(manualRow && !SGAutoDJOrderedClubRequest(manualRow,index));
        }
        for (NSDictionary *flags in @[@{@"manually_queued":@"true"},@{@"is_queued":@"true"},@{@"queued_by":@"u"},
              @{@"collection.is_banned":@"true"},@{@"hidden":@"true"},@{@"autoplay.is_autoplay":@"false"},
              @{@"context_uri":clubStation(B)},@{@"vitrine.autodj.transaction":@"owned"},
              @{@"automix.auto_transition_recipe":@"busy"},@{@"automix.mode":@"auto"},
              @{@"automix.transition_uri":@"prepared"},@{@"audio.fade_out_duration":@"20000"},
              @{@"audio.fade_in_duration":@"18000"},@{@"audio.fade_overlap":@"18000"},
              @{@"audio.fade_in_start_time":@"0"},@{@"audio.fade_out_curves":@"reserved"},
              @{@"audio.fade_in_eq_low_gain_curves":@"reserved"},@{@"automix.auto_preset_id":@"1"},
              @{@"automix.fade_out_cuepoint.position":@"124500"}]) {
            NSArray *unsafe=clubReplacing(next,2,clubRow(D,@"d",flags));
            NSDictionary *badRow=clubSnapshot(clubGet(rev,current,unsafe,history),1);
            CHECK(badRow && !SGAutoDJOrderedClubRequest(badRow,index));
        }
        NSData *dTrack=SGPBFirst(SGPBParse(d),1).payload;
        for (NSArray *unsafe in @[@[b,c,d,e,f,d],@[b,c,c,e,f],@[b,c,clubRow(C,@"repeat",@{}),e,f],
              @[b,c,provided(dTrack,@"autoplay",@[@"removed"],@[]),e,f],
              @[b,c,provided(dTrack,@"autoplay",@[],@[@"blocked"]),e,f],
              @[b,c,clubRow(A,@"seed-again",@{}),e,f],@[b,c,row(@"spotify:delimiter",@"x",@{}),e,f],
              @[clubRow(B,@"b",@{@"audio.fade_out_duration":@"3000"}),c,d,e,f]]) {
            NSDictionary *badRow=clubSnapshot(clubGet(rev,current,unsafe,history),1);
            CHECK(badRow && !SGAutoDJOrderedClubRequest(badRow,index));
        }
        CHECK(!SGAutoDJOrderedClubRequest(clubSnapshot(clubGet(rev,current,next,@[d]),1),index));
        CHECK(!SGAutoDJOrderedClubRequest(clubSnapshot(clubGet(rev,tail,next,history),1),index));
        NSData *wrongStation=clubRow(A,@"a",@{@"context_uri":clubStation(C)});
        CHECK(!SGAutoDJOrderedClubRequest(clubSnapshot(clubGet(rev,wrongStation,next,history),1),index));
        NSMutableArray *foreignRows=[NSMutableArray array];
        for (NSDictionary *r in [before[@"nextTracks"] subarrayWithRange:NSMakeRange(0,5)])
            [foreignRows addObject:clubRow(r[@"uri"],r[@"uid"],@{@"context_uri":clubStation(C)})];
        NSDictionary *wrongSeed=clubSnapshot(clubGet(rev,current,foreignRows,history),1);
        CHECK(wrongSeed && !SGAutoDJOrderedClubRequest(wrongSeed,index));
        CHECK(![SGAutoDJOrderedCurrentPairAdmission(wrongSeed,snapshot,10.125)[@"allowed"] boolValue]);
        NSData *sameStation=clubRow(A,@"a",@{@"audio.fade_out_duration":@"20000"});
        NSDictionary *continuation=clubSnapshot(clubGet(rev,sameStation,next,history),1);
        CHECK(SGAutoDJOrderedClubRequest(continuation,index).length>0);
    }
}

static void clubReplay(NSString *path) {
    NSData *source=[NSData dataWithContentsOfFile:path];
    NSDictionary *actual=clubSnapshot(source,1);
    NSDictionary *first=[actual[@"nextTracks"] firstObject];
    CHECK([first[@"provider"] isEqual:@"queue"] &&
          [first[@"metadata"][@"manually_queued"] isEqual:@"true"]);
    CHECK(!SGAutoDJOrderedClubRequest(actual,2) && !SGAutoDJOrderedClubRequest(actual,3));
    NSArray *top=SGPBParse(source);
    NSData *current=SGPBFirst(top,2).payload;
    uint64_t rev=SGPBFirst(top,1).varint;
    NSMutableArray *next=[NSMutableArray array], *history=[NSMutableArray array];
    for (SGPBField *field in top) {
        if (field.number==3) [next addObject:field.payload];
        if (field.number==4) [history addObject:field.payload];
    }
    CHECK(next.count>=6 && [actual[@"nextTracks"] count]==next.count);
    if (next.count<6 || !actual) return;
    // Counterfactual local fixture only. Leave the recording and all other
    // rows unchanged, including every successor beyond the tested window.
    [next removeObjectAtIndex:0];
    NSDictionary *isolated=clubSnapshot(clubGet(rev,current,next,history),2);
    for (NSUInteger index=2;index<=3;++index) {
        NSMutableArray *expected=[next mutableCopy];
        if (index==3) [expected exchangeObjectAtIndex:2 withObjectAtIndex:3];
        [expected exchangeObjectAtIndex:1 withObjectAtIndex:2];
        CHECK([SGAutoDJOrderedClubRequest(isolated,index) isEqual:clubExpected(rev,expected,history)]);
        NSDictionary *echo=clubSnapshot(clubGet(rev==UINT64_MAX ? 1 : rev+1,current,expected,history),3);
        CHECK(SGAutoDJOrderedClubEcho(isolated,echo,index));
    }
    CHECK([source isEqual:[NSData dataWithContentsOfFile:path]]);
}

static void vitrineSet(void) {
    NSString *context=@"spotify:internal:vitrine-dj:2AA331C8-B610-45AA-B95F-88130BE5898C";
    NSString *a=[context stringByAppendingString:@":932DCA95-182F-4D96-94D6-605EAF55E2A3"];
    NSString *b=[context stringByAppendingString:@":25EDE4C3-EA11-4B4F-B06B-2B24420A51B8"];
    CHECK(SGAutoDJContextKindForURI(context)==SGAutoDJContextVitrineDJ);
    CHECK(!SGAutoDJContextIsCatalogue(SGAutoDJContextKindForURI(context)));
    CHECK(SGAutoDJContextKindForURI(a)==SGAutoDJContextUnsupported);
    CHECK(SGAutoDJContextKindForURI(@"spotify:internal:vitrine-dj:2AA331C8-B610-45AA-B95F-88130BE5898Z")==SGAutoDJContextUnsupported);
    CHECK(!SGAutoDJVitrineOccurrence(context,[b stringByReplacingOccurrencesOfString:@"2AA3" withString:@"3AA3"]));
    CHECK(!SGAutoDJVitrineOccurrence(context,[b stringByAppendingString:@"X"]));
    NSMutableDictionary *s=[@{@"sessionID":@"sid",@"contextURI":context,@"playbackID":@"playing-A",
        @"uri":A,@"uid":a,@"nextURI":B,@"nextUID":b,@"controlRevision":@7,
        @"currentPairOnly":@YES,@"vitrineDJPair":@YES} mutableCopy];
    NSData *current=row(A,a,@{@"context_uri":context,@"iteration":@"0"});
    NSData *next=row(B,b,@{@"context_uri":context,@"iteration":@"0"});
    NSMutableDictionary *(^receipt)(NSArray *)=^NSMutableDictionary *(NSArray *rows) {
        NSMutableDictionary *w=[SGAutoDJOrderedQueueDecode(queue(rows,current),A,a,NULL) mutableCopy];
        w[@"acceptedGeneration"]=@1; w[@"receivedAt"]=@10;
        w[@"boundIdentity"]=@[@"sid",context,@"playing-A",A,a,@7];
        return w;
    };
    NSMutableDictionary *w=receipt(@[next]);
    CHECK([SGAutoDJOrderedCurrentPairAdmission(w,s,10)[@"allowed"] boolValue]);
    CHECK(![SGAutoDJOrderedCurrentPairAdmission(w,s,12)[@"allowed"] boolValue]);
    s[@"vitrineDJPair"]=@NO;
    CHECK(![SGAutoDJOrderedCurrentPairAdmission(w,s,10)[@"allowed"] boolValue]);
    s[@"vitrineDJPair"]=@YES;
    CHECK(![SGAutoDJOrderedCurrentPairAdmission(receipt(@[next,next]),s,10)[@"allowed"] boolValue]);
    CHECK(![SGAutoDJOrderedCurrentPairAdmission(receipt(@[row(B,b,@{@"context_uri":A})]),s,10)[@"allowed"] boolValue]);
    NSData *inserted=provided(track(B,b,@{@"manually_queued":@"true"}),@"queue",@[],@[]);
    CHECK(![SGAutoDJOrderedCurrentPairAdmission(receipt(@[inserted]),s,10)[@"allowed"] boolValue]);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        vitrineSet();
        clubSynthetic();
        if (argc==2) clubReplay(@(argv[1]));
        printf("club queue SG_DRIVER=%d, %u checks, %u failures, R26 replay %s\n",
            SG_DRIVER,checks,failures,argc==2 ? "included" : "not requested");
        return failures ? 1 : 0;
    }
}
