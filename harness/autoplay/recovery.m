#import <Foundation/Foundation.h>
#import "Shared/Player/SGAutoplayRecovery.h"
#import "Shared/Player/SGAutoplayContext.h"
#import "Shared/AdBlock/Protobuf.h"

static int checks;
#define CHECK(condition) do { ++checks; if (!(condition)) { NSLog(@"Autoplay failure, line %d", __LINE__); abort(); } } while (0)
static NSString *const seed = @"spotify:track:0000000000000000000001";
static NSString *const song = @"spotify:track:0000000000000000000002";
static NSString *const previous = @"spotify:track:0000000000000000000003";
static NSString *const artist = @"spotify:artist:0000000000000000000001";
static void codec(void) {
    CHECK(SGCoviTrackURI(seed));
    CHECK(!SGCoviTrackURI((id)NSNull.null));
    CHECK(!SGCoviTrackURI(@"spotify:track:short"));
    CHECK(!SGCoviTrackURI(@"spotify:track:000000000000000000000%"));
    CHECK(!SGCoviMusicContext(@"spotify:episode:0000000000000000000001"));
    CHECK(!SGCoviMusicContext(@"spotify:station:track:0000000000000000000001"));
    CHECK(!SGCoviMusicContext(@"spotify:internal:vitrine-dj:1"));
    CHECK(SGCoviMusicContext(@"spotify:album:0000000000000000000001"));
    CHECK(SGCoviMusicContext(@"spotify:playlist:0000000000000000000001"));
    CHECK(!SGCoviAutoplayBody(@"spotify:local:file", seed, @[]));
    CHECK(!SGCoviAutoplayBody(seed, @"spotify:ad:foo", @[]));
    NSArray *fields = SGPBParse(SGCoviAutoplayBody(seed, seed, @[previous, song, @"spotify:local:a", seed]));
    CHECK(fields.count == 4);
    CHECK([SGPBText(fields.firstObject) isEqual:seed] && ((SGPBField *)fields[0]).number == 1);
    CHECK([SGPBText(fields[1]) isEqual:song] && ((SGPBField *)fields[1]).number == 2);
    CHECK([SGPBText(fields[2]) isEqual:previous]);
    CHECK([SGPBText(fields[3]) isEqual:seed]);
    NSArray *rows = @[NSNull.null, @{@"uri":seed}, @{@"uri":song,@"metadata":@{@"hidden":@"true"}},
                      @{@"uri":@"spotify:episode:0000000000000000000001"}, @{@"uri":@1}, @{@"uri":song,@"metadata":NSNull.null},
                      @{@"uri":song,@"is_playable":@NO}, @{@"uri":song,@"metadata":@{@"is_ad":@YES}},
                      @{@"uri":song}, @{@"uri":previous}, @{@"uri":song}];
    NSDictionary *answer = @{@"pages":@[NSNull.null, @{@"tracks":rows}]};
    CHECK(([SGCoviAutoplaySongs(answer, [NSSet setWithObject:seed]) isEqual:@[song, previous]]));
    CHECK(([SGCoviAutoplaySongs(answer, [NSSet setWithArray:@[seed, previous]]) isEqual:@[song]]));
    CHECK(!SGCoviAutoplaySongs(@{@"pages":@[@{@"tracks":[rows subarrayWithRange:NSMakeRange(0, 8)]}]}, [NSSet setWithObject:seed]).count);
    for (id bad in @[@1, @"response", @[], NSNull.null, @{@"pages":@1}, @{@"pages":@[@{@"tracks":NSNull.null}]}])
        CHECK(!SGCoviAutoplaySongs(bad, nil).count);
    NSDictionary *meta = @{@"pages":@[@{@"tracks":@[@{@"uri":song,@"metadata":@{@"artist_uri":artist}}]}]};
    CHECK([SGCoviAutoplayArtists(meta, song).firstObject isEqual:artist]);
}

typedef NS_ENUM(NSInteger, Case) {
    success, off, playingElsewhere, earlyFill, userCleared, firstReadFull, switched, newSong, pausedDuringFetch,
    changedQueue, revisionChanged, emptyReply, timeout, lostQueue, cancelledOnSecondRead, duplicateReply,
    duplicateQueue, playerReturned, cancellingLate, countCases
};

static void test(Case scenario) {
    SGAutoplayRecovery *flow = [SGAutoplayRecovery new];
    NSArray *identity = @[@"same song", @"one occurrence"];
    __block int reads = 0, requests = 0, adds = 0;
    __block BOOL current = scenario != playingElsewhere;
    __block dispatch_block_t timer, timeoutAction;
    flow.after = ^(NSTimeInterval seconds, dispatch_block_t block) {
        if (seconds == 8) timer = [block copy]; else timeoutAction = [block copy];
    };
    flow.current = ^BOOL(NSArray *key) { return current && [identity isEqual:key]; };
    __weak SGAutoplayRecovery *weak = flow;
    flow.readQueue = ^(void (^reply)(BOOL, NSString *)) {
        reads++;
        if (scenario == lostQueue) return;
        if (scenario == cancelledOnSecondRead && reads == 2) [weak cancel];
        reply(!(scenario == firstReadFull || (scenario == changedQueue && reads == 2)),
              scenario == revisionChanged && reads == 2 ? @"different" : @"initial");
        if (scenario == duplicateQueue) reply(YES, @"initial");
    };
    flow.request = ^(BOOL (^valid)(void), void (^reply)(NSString *)) {
        requests++;
        CHECK(valid());
        [weak observe:identity playing:YES populated:NO]; // unrelated product update
        if (scenario == switched) [weak observe:nil playing:NO populated:NO];
        if (scenario == newSong) [weak observe:@[@"other"] playing:NO populated:NO];
        if (scenario == pausedDuringFetch) [weak observe:identity playing:NO populated:NO];
        if (scenario == timeout) timeoutAction();
        if (scenario == cancellingLate) current = NO;
        reply(scenario == emptyReply ? nil : song);
        if (scenario == duplicateReply) reply(previous);
    };
    flow.append = ^(NSString *uri) { CHECK([song isEqual:uri]); adds++; };
    [flow observe:identity playing:scenario != off populated:scenario == userCleared];
    if (scenario == earlyFill) [flow observe:identity playing:YES populated:YES];
    if (scenario == userCleared) [flow observe:identity playing:YES populated:NO];
    if (scenario == playerReturned) {
        [flow observe:identity playing:NO populated:NO];
        dispatch_block_t stale = timer;
        [flow observe:identity playing:YES populated:NO];
        stale();
        CHECK(reads == 0);
    }
    if (timer) timer();
    if (timeoutAction) timeoutAction();
    BOOL shouldAdd = scenario == success || scenario == duplicateQueue || scenario == duplicateReply || scenario == playerReturned;
    CHECK(adds == (int)shouldAdd);
    CHECK(requests <= 1 && reads <= 2);
    if (shouldAdd) {
        [flow observe:identity playing:YES populated:NO];
        timer();
        CHECK(reads == 2 && requests == 1 && adds == 1);
    }
    if (scenario == off || scenario == earlyFill || scenario == userCleared || scenario == playingElsewhere) CHECK(!reads && !requests);
    CHECK(!flow.waiting);
}
int main(void) {
    @autoreleasepool {
        codec();
        for (NSInteger i = 0; i < countCases; i++) test((Case)i);
        printf("Autoplay recovery PASS (%d checks, %ld scenarios)\n", checks, (long)countCases);
    }
    return 0;
}
