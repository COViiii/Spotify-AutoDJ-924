// Offline unit tests for the production order scorer and source profile reader.
#import "Shared/AutoMix/SGAutoDJClubOrder.h"
#import "Shared/AutoMix/SGAutoDJStreamingPlan.h"

static unsigned checks, failures;
static void check(BOOL ok, const char *message) {
    checks++;
    if (!ok) { fprintf(stderr, "FAIL: %s\n", message); failures++; }
}
static NSString *track(NSUInteger index) {
    return [NSString stringWithFormat:@"spotify:track:%022lu",(unsigned long)index];
}
static NSArray *rows(NSArray *metadata) {
    NSMutableArray *items=[NSMutableArray array];
    for (NSDictionary *m in metadata)
        [items addObject:@{@"uri":track(items.count),@"metadata":m}];
    return [items copy];
}
static NSArray *profiles(NSArray *bpms, NSArray *features) {
    NSMutableArray *items=[NSMutableArray array];
    for (NSNumber *bpm in bpms) {
        NSUInteger i=items.count;
        NSMutableDictionary *p=[@{@"uri":track(i),@"bpm":bpm} mutableCopy];
        if (features) [p addEntriesFromDictionary:features[i]];
        [items addObject:[p copy]];
    }
    return [items copy];
}

static void musicalEvidence(void) {
    NSDictionary *base=@{@"bpm":@120}, *guest=@{@"artist_uri:2":@"spotify:artist:1234567890123456789012"};
    NSDictionary *host=@{@"artist_uri":guest[@"artist_uri:2"]};
    SGDJClubEdge neutral=SGDJClubDistance(@{},@{},base,base);
    SGDJClubEdge near=SGDJClubDistance(@{},@{},base,@{@"bpm":@123});
    SGDJClubEdge half=SGDJClubDistance(@{},@{},base,@{@"bpm":@60});
    SGDJClubEdge twice=SGDJClubDistance(@{},@{},base,@{@"bpm":@240});
    check(!neutral.mismatch && neutral.cost==0 && neutral.drift==0, "missing optional data is neutral");
    check(fabs(near.drift-.025)<1e-9 && near.cost>neutral.cost, "123/120 has 2.5 percent drift");
    check(half.drift==0 && twice.drift==0 && twice.cost==half.cost && half.cost>neutral.cost,
          "half and double time can lock but have a perceived tempo cost");
    check(SGDJClubSharedArtist(guest,host) && SGDJClubSharedArtist(host,guest) &&
          SGDJClubSharedArtist(@{@"artist_uri:1":guest[@"artist_uri:2"]},guest),
          "artist identity includes guests in either direction");
    check(!SGDJClubSharedArtist(@{@"artist":@"Same"},@{@"artist":@"Same"}) &&
          !SGDJClubSharedArtist(@{@"artist_uri":track(3)},@{@"artist_uri":track(3)}) &&
          !SGDJClubSharedArtist(@{@"artist_uri":@"spotify:artist:123"},@{@"artist_uri":@"spotify:artist:123"}),
          "names, track URIs and short IDs are not artist evidence");
    check(SGDJClubDistance(host,guest,base,base).cost<neutral.cost, "shared artist is a modest bonus");
    NSDictionary *pop=@{@"genre":@"Pop"}, *rock=@{@"genre":@"rock"};
    check(SGDJClubDistance(pop,rock,base,base).mismatch &&
          !SGDJClubDistance(pop,@{@"genre":@"POP"},base,base).mismatch &&
          SGDJClubDistance(pop,@{},base,base).cost==neutral.cost, "genre matching ignores case and missing evidence");
    NSArray *p=profiles(@[@120,@120,@120],nil);
    check(SGDJClubPromotion(rows(@[pop,rock,pop]),p)==2, "same-tempo genre conflict can justify promotion");
    check(SGDJClubPromotion(rows(@[host,@{},guest]),p)==NSNotFound,
          "a guest credit alone cannot disrupt a good first pair");
    NSDictionary *rockGuest=@{@"genre":@"rock",@"artist_uri:1":host[@"artist_uri"],@"collection.in_collection":@"true"};
    NSDictionary *popHost=@{@"genre":@"Pop",@"artist_uri":host[@"artist_uri"]};
    check(SGDJClubPromotion(rows(@[popHost,pop,rockGuest]),profiles(@[@120,@145,@120],nil))==NSNotFound,
          "a shared artist, saved song and perfect BPM cannot override a known genre conflict");
    check(SGDJClubDistance(@{@"genre":NSNull.null},rock,base,base).cost==neutral.cost &&
          SGDJClubDistance(@{@"genre":@""},rock,base,base).cost==neutral.cost,
          "empty or absent genre information is not a match");
    check(!SGDJClubDistance(pop,@{@"genre":@" pop \n"},base,base).mismatch &&
          !SGDJClubDistance(pop,@{@"genre":@"unknown"},base,base).evidence,
          "whitespace and unknown genre placeholders do not create false conflicts");
    NSArray *even=profiles(@[@100,@100,@100,@100],nil);
    check(SGDJClubPromotion(rows(@[pop,rock,@{},rock]),even)==NSNotFound &&
          SGDJClubPromotion(rows(@[pop,rock,@{@"genre":@" "},rock]),even)==NSNotFound,
          "an unlabeled recommendation does not fix a genre clash merely by lacking a label");
    check(SGDJClubPromotion(rows(@[pop,rock,pop,rock]),even)==2,
          "a documented genre fit keeps the two pop songs and the two rock songs together");
    check(SGDJClubPromotion(rows(@[pop,pop,pop]),profiles(@[@100,@190,@101],nil))==2 &&
          SGDJClubPromotion(rows(@[pop,pop,rock]),profiles(@[@100,@190,@100],nil))==NSNotFound,
          "a closer pulse is preferred over half-time unless genres clash");

    NSArray *three=rows(@[@{},@{},@{}]);
    NSArray *badTempo=@[@120,@140,@120];
    for (NSArray *dims in @[
        @[@"levelOut",@"levelIn",@(-12),@(-24),@(-13)],
        @[@"paceOut",@"paceIn",@40,@90,@40],
        @[@"keyOut",@"keyIn",@12,@6,@1],
        @[@"rhythmOut",@"rhythmIn",@.91,@.11,@.87],
        @[@"deliveryOut",@"deliveryIn",@.91,@.11,@.87]
    ]) {
        NSDictionary *out=@{dims[0]:dims[2]}, *clash=@{dims[1]:dims[3]}, *fit=@{dims[1]:dims[4]};
        NSString *label=dims[0];
        check(SGDJClubPromotion(three,profiles(badTempo,@[out,@{},clash]))==NSNotFound,
              [[label stringByAppendingString:@" conflict disqualifies a BPM-perfect candidate"] UTF8String]);
        check(SGDJClubPromotion(three,profiles(@[@120,@120,@120],@[out,clash,fit]))==2,
              [[label stringByAppendingString:@" conflict can be resolved without a tempo difference"] UTF8String]);
        check(SGDJClubPromotion(three,profiles(@[@120,@120,@120],@[out,clash,@{}]))==NSNotFound,
              [[label stringByAppendingString:@" conflict cannot be resolved by an unknown candidate"] UTF8String]);
        check(SGDJClubPromotion(three,profiles(badTempo,@[out,@{},@{}]))==2,
              [[label stringByAppendingString:@" without a counterpart supplies no penalty"] UTF8String]);
    }
    SGDJClubEdge drop=SGDJClubDistance(@{},@{},@{@"bpm":@120,@"rhythmOut":@.79},
                                      @{@"bpm":@120,@"rhythmIn":@.14});
    SGDJClubEdge rise=SGDJClubDistance(@{},@{},@{@"bpm":@120,@"rhythmOut":@.14},
                                      @{@"bpm":@120,@"rhythmIn":@.79});
    check(drop.mismatch && !rise.mismatch && drop.cost>rise.cost,
          "a lift into club percussion is less disruptive than losing the groove at the same BPM");
    SGDJClubEdge wrapped=SGDJClubDistance(@{},@{},@{@"bpm":@120,@"keyOut":@12},@{@"bpm":@120,@"keyIn":@1});
    check(!wrapped.mismatch && wrapped.cost==neutral.cost, "Camelot keys 12 and 1 are neighbors");
    NSDictionary *major=@{@"bpm":@120,@"keyOut":@8,@"minorOut":@NO};
    check(SGDJClubDistance(@{},@{},major,@{@"bpm":@120,@"keyIn":@8,@"minorIn":@YES}).cost==0. &&
          SGDJClubDistance(@{},@{},major,@{@"bpm":@120,@"keyIn":@9,@"minorIn":@YES}).cost>0.,
          "relative major and minor fit, moving a fifth and changing mode is a larger step");
}

static void promotionPolicy(void) {
    NSArray *three=rows(@[@{},@{},@{}]), *four=rows(@[@{},@{},@{},@{}]);
    // Consecutive source clocks read from three archived five-track windows.
    // Exercise the BPM-only path without depending on anyone's account or files.
    NSArray *five=rows(@[@{},@{},@{},@{},@{}]);
    check(SGDJClubPromotion(five,profiles(@[@120.997,@195.998,@120.004,@174.001,@136.985],nil))==2,
          "G10: take the steady 120 beat before the half-time change");
    check(SGDJClubPromotion(five,profiles(@[@90,@87,@116.999,@78.001,@100],nil))==NSNotFound,
          "G13: preserve the close 90 to 87 handoff");
    check(SGDJClubPromotion(five,profiles(@[@100,@190.003,@174.001,@130.001,@128.012],nil))==NSNotFound,
          "G16: no closer pulse, leave the original order");
    NSArray *good=profiles(@[@120,@140,@120],nil);
    check(SGDJClubPromotion(three,good)==2, "resolve a clear tempo mismatch behind the prepared track");
    check(SGDJClubPromotion(three,profiles(@[@120,@124,@120],nil))==NSNotFound, "preserve a close original");
    check(SGDJClubPromotion(three,profiles(@[@120,@127,@124],nil))==NSNotFound, "reject marginal improvement");
    check(SGDJClubPromotion(three,profiles(@[@120,@150,@126],nil))==NSNotFound, "reject excessive candidate drift");
    check(SGDJClubPromotion(three,profiles(@[@120,@150,@60],nil))==2, "half-time remains an eligible repair");
    check(SGDJClubPromotion(three,profiles(@[@120,@140],nil))==NSNotFound &&
          SGDJClubPromotion(three,profiles(@[@120,@140,@120,@130],nil))==NSNotFound &&
          SGDJClubPromotion(four,profiles(@[@120,@140,@120,@130,@120],nil))==NSNotFound,
          "reject insufficient, unbound and oversized windows");
    for (id invalid in @[@{},NSNull.null,@{@"uri":track(1),@"bpm":@120},@{@"uri":track(2)},
                          @{@"uri":track(2),@"bpm":@"120"},@{@"uri":track(2),@"bpm":@(NAN)},
                          @{@"uri":track(2),@"bpm":@(INFINITY)},@{@"uri":track(2),@"bpm":@39},
                          @{@"uri":track(2),@"bpm":@241}]) {
        check(SGDJClubPromotion(three,@[good[0],good[1],invalid])==NSNotFound,
              "missing, stale or invalid profile keeps Spotify's order");
    }
    // All three links matter. Moving 120 in front of 128 just displaces the jump.
    check(SGDJClubPromotion(four,profiles(@[@120,@128,@120,@120],nil))==NSNotFound,
          "do not move the same tempo jump one song later");
    NSDictionary *pop=@{@"genre":@"pop"};
    NSArray *sameGenre=rows(@[pop,pop,pop,pop]);
    NSArray *outMissing=@[@{@"levelOut":@(-10)},@{@"levelIn":@(-10),@"levelOut":@(-24)},
                          @{@"levelIn":@(-10)},@{@"levelIn":@(-24)}];
    check(SGDJClubPromotion(sameGenre,profiles(@[@100,@106,@100,@100],outMissing))==NSNotFound,
          "an unmeasured exit cannot erase a known 14 dB jump at the next join");
    NSArray *nextMissing=@[@{@"levelOut":@(-10)},@{@"levelIn":@(-10)},
                           @{@"levelIn":@(-10),@"levelOut":@(-10)},@{@"levelIn":@(-24)}];
    check(SGDJClubPromotion(sameGenre,profiles(@[@100,@106,@100,@100],nextMissing))==NSNotFound,
          "the second displaced exit requires the same evidence as its predecessor");
    NSArray *genreShift=@[@{@"keyOut":@5,@"minorOut":@NO},
                           @{@"keyIn":@8,@"keyOut":@2,@"minorIn":@NO,@"minorOut":@NO},
                           @{@"keyIn":@2,@"keyOut":@8,@"minorIn":@NO,@"minorOut":@NO},
                           @{@"keyIn":@2,@"minorIn":@NO}];
    check(SGDJClubPromotion(rows(@[pop,@{@"genre":@"rock"},pop,pop]),
          profiles(@[@100,@100,@100,@100],genreShift))==NSNotFound,
          "a harmonic improvement must not push both abrupt genre changes one song later");
    NSArray *outLost=@[@{},@{},@{@"rhythmOut":@.87},@{@"rhythmIn":@.05}];
    check(SGDJClubPromotion(four,profiles(@[@120,@156,@120,@156],outLost))==NSNotFound,
          "keep a final rhythm measurement when the displaced song has no outgoing beat data");
    NSArray *directions=@[@{},@{@"keyIn":@8,@"keyOut":@8},@{@"keyIn":@8,@"keyOut":@2},@{@"keyIn":@2}];
    // B->C and C->D match. Moving C forward would clash on both C->B and B->D.
    check(SGDJClubPromotion(four,profiles(@[@120,@144,@120,@133],directions))==NSNotFound,
          "a large first tempo gain must not introduce two new harmonic clashes");
    NSArray *oneClash=@[@{},@{@"levelIn":@(-28),@"levelOut":@(-12)},@{@"levelIn":@(-12),@"levelOut":@(-12)}];
    check(SGDJClubPromotion(three,profiles(@[@120,@144,@120],oneClash))==NSNotFound,
          "a new loudness cliff on the remaining join defeats a tempting first match");
    NSArray *equalFits=profiles(@[@120,@120,@120,@120],
                               @[@{@"keyOut":@8},@{@"keyIn":@2},@{@"keyIn":@8},@{@"keyIn":@8}]);
    check(SGDJClubPromotion(four,equalFits)==2, "equally suitable candidates favor the smaller move");
    NSArray *last=profiles(@[@120,@143,@144,@120],nil);
    check(SGDJClubPromotion(four,last)==3, "a stronger fourth row may win without changing the held track");
    check(SGDJClubPromotion(@[four[0],four[3],four[1],four[2]],@[last[0],last[3],last[1],last[2]])==NSNotFound,
          "an accepted order is stable on the next evaluation");
    check(SGDJClubPromotion(five,last)==NSNotFound, "a missing successor blocks an unpriced new join");
    check(SGDJClubPromotion(five,profiles(@[@120,@143,@144,@120,@144],nil))==3,
          "the untouched final track can confirm a stronger new join");
    check(SGDJClubPromotion(five,profiles(@[@120,@143,@144,@120,@144],
          @[@{},@{},@{@"keyOut":@2},@{@"keyOut":@8},@{@"keyIn":@8}]))==NSNotFound,
          "do not promote a fourth row when the resulting last join would clash");
    BOOL stable=YES;
    for (NSUInteger i=0;i<64;i++) {
        if (SGDJClubPromotion(four,last)!=3 || SGDJClubPromotion(three,good)!=2) stable=NO;
    }
    check(stable && [last isEqual:profiles(@[@120,@143,@144,@120],nil)] &&
          [four isEqual:rows(@[@{},@{},@{},@{}])], "repeated scoring is deterministic and does not edit inputs");
}

static void archivedProfiles(NSString *directory) {
    NSArray *files=[[NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:NULL]
                    sortedArrayUsingSelector:@selector(compare:)];
    unsigned tested=0;
    NSDictionary *prior=nil;
    for (NSString *name in files) {
        if (tested==3) break;
        if (![name hasPrefix:@"decision-"] || ![name.pathExtension isEqual:@"bin"]) continue;
        tested++;
        NSString *path=[directory stringByAppendingPathComponent:name];
        NSData *menu=[NSData dataWithContentsOfFile:path];
        NSData *sidecar=[NSData dataWithContentsOfFile:[path.stringByDeletingPathExtension stringByAppendingPathExtension:@"json"]];
        id json=sidecar ? [NSJSONSerialization JSONObjectWithData:sidecar options:0 error:NULL] : nil;
        if (!menu.length || ![json isKindOfClass:NSDictionary.class] || ![json[@"dj"] isKindOfClass:NSDictionary.class] ||
            ![json[@"A"] isKindOfClass:NSString.class] || ![json[@"B"] isKindOfClass:NSString.class] ||
            ![json[@"a"] isKindOfClass:NSNumber.class] || ![json[@"dj"][@"bpmA"] isKindOfClass:NSNumber.class]) {
            check(NO, "missing decision menu or A/B/a/dj.bpmA sidecar fields");
            continue;
        }
        NSString *a=json[@"A"], *b=json[@"B"];
        double duration=[json[@"a"] doubleValue], expected=[json[@"dj"][@"bpmA"] doubleValue];
        NSDictionary *profile=SGAutoDJClubSourceProfile(menu,a,b,duration);
        double measured=[profile[@"bpm"] doubleValue];
        printf("%s: outgoing %.4f BPM, reference %.4f BPM\n",name.UTF8String,measured,expected);
        check([profile[@"uri"] isEqual:a] && expected>0 && fabs(measured-expected)<.01,
              "outgoing source BPM matches the recorded decision, independent of incoming tempo");
        if ([prior[@"uri"] isEqual:a]) check(fabs([prior[@"bpm"] doubleValue]-measured)<.01,
              "previous incoming source BPM is confirmed by this track's independent outgoing reading");
        prior=SGAutoDJClubSuccessorProfile(menu,a,b,[json[@"b"] doubleValue]);
        if (prior) printf("  untouched successor %.4f BPM\n",[prior[@"bpm"] doubleValue]);
        if (json[@"dj"][@"bpmB"] && json[@"b"])
            check([prior[@"uri"] isEqual:b] && fabs([prior[@"bpm"] doubleValue]-[json[@"dj"][@"bpmB"] doubleValue])<.01,
                "use raw incoming source BPM, never a temporary mix speed");
        check(!SGAutoDJClubSourceProfile(menu,track(42),b,duration) &&
              !SGAutoDJClubSourceProfile(menu,a,track(42),duration) &&
              !SGAutoDJClubSourceProfile(menu,b,a,duration), "wrong identities and reversed pair are rejected");
        check(!SGAutoDJClubSourceProfile(menu,a,b,NAN) && !SGAutoDJClubSourceProfile(menu,a,b,duration*1000.),
              "source duration is finite and expressed in seconds");
    }
    check(tested>0,"archive argument must provide decision-*.bin menus");
}

int main(int argc,const char *argv[]) { @autoreleasepool {
    musicalEvidence();
    promotionPolicy();
    if (argc==2) archivedProfiles([NSString stringWithUTF8String:argv[1]]);
    printf("club scoring (SG_DRIVER=%d): %u checks, %u failures, archive %s\n",
           SG_DRIVER,checks,failures,argc==2?"included":"skipped");
    return failures ? 1 : 0;
} }
