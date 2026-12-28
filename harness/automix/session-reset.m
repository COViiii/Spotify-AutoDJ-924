#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <assert.h>
#include <stdatomic.h>
#import "Core/SGAutoDJContextPolicy.h"
#import "SGAutoDJSessionPolicy.h"
#import "SGAutoDJMixHistory.h"

@interface Binding : NSObject
@property(nonatomic,strong) id transport;
@end
@implementation Binding
@end
static Binding *sg_streaming,*sg_refreshQueue,*sg_queueWitness,*sg_sourceDurationProbe;
static __weak id sg_transport,sg_stateClient;
static NSInteger sg_transportPriority;
static double sg_clientSeenAt;
static _Atomic uint64_t sg_transportGeneration,sg_accountRevision;
static _Atomic BOOL sg_waitsForAccount,sg_waitsForBlends;
static atomic_bool sg_wanted;
static NSDictionary *sg_pauseResumeRetainedPair;
static NSString *listener;
static NSNotificationName const SGAccountChanged=@"SessionTest";
static unsigned cancels;
static dispatch_queue_t prefsQueue;
static atomic_bool signedIn,loaded;
static BOOL readComplete;
static BOOL SGAccountSignedIn(void) { return signedIn; }
static NSString *SGAccount(void) { return listener; }
static BOOL SGAutoDJPortableHost(void) { return YES; }
static void SGAutoDJReportStage(NSString *key,NSString *value) {}
static void SGAutoDJStreamingRefresh(void) {}
static void SGAutoDJStreamingCancel(void) { ++cancels; }
static void SGAutoDJMenuEndSession(void) {}
static id SGPlayerState(void) { return nil; }
static BOOL holdReadyPausePresentation(id state,double now) { return NO; }
static dispatch_queue_t SGSpotifyPreferencesQueue(void) { return prefsQueue; }
static BOOL SGSpotifyPreferences(void) { return loaded; }
typedef struct { BOOL known; } Blends;
static Blends SGSpotifyKeptBlends(void) { return (Blends){readComplete}; }
static void SGSpotifyReadBlends(void) {
    dispatch_async(prefsQueue, ^{
        if (loaded) dispatch_async(dispatch_get_main_queue(), ^{ readComplete=YES; });
    });
}
static NSDictionary *sg_presentedPair;
static BOOL sg_visibleClockEnded, sg_incomingRevealed, sg_queueEditPending, exactIncoming;
static BOOL mixPresentationIncoming(id state) { return exactIncoming; }
#include "session-impl.inc"

static void checkCoverClock(void) {
    sg_presentedPair=@{@"uri":@"same", @"uid":@"row1", @"playbackID":@"first"};
    NSString *key=@"same|row1|first";
    SGAutoDJPlayerOutgoingClockEnded(key);
    assert(!sg_visibleClockEnded);
    exactIncoming=YES;
    for (NSString *stale in @[@"", @"same|row2|first", @"same|row1|second", @"other|row1|first"]) {
        SGAutoDJPlayerOutgoingClockEnded(stale);
        assert(!sg_visibleClockEnded);
    }
    sg_queueEditPending=YES;
    SGAutoDJPlayerOutgoingClockEnded(key);
    assert(!sg_visibleClockEnded);
    sg_queueEditPending=NO;
    sg_incomingRevealed=YES;
    SGAutoDJPlayerOutgoingClockEnded(key);
    assert(!sg_visibleClockEnded);
    sg_incomingRevealed=NO;
    SGAutoDJPlayerOutgoingClockEnded(key);
    assert(sg_visibleClockEnded);
    sg_visibleClockEnded=NO;
    sg_presentedPair=nil;
    exactIncoming=NO;
    puts("PASS only the current outgoing cover can release its own clock");
}


static void change(NSString *account) {
    listener=account;
    signedIn=account.length>0;
    [NSNotificationCenter.defaultCenter postNotificationName:SGAccountChanged object:nil];
}
static void drain(void) {
    dispatch_sync(prefsQueue, ^{});
    dispatch_sync(prefsQueue, ^{});
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
}
static void see(id transport) {
    transportSeen(transport,@"spotify.player.esperanto.proto.ContextPlayer",@"GetState");
    observeSearchClient(transport);
}
static void checkBindings(id expected) {
    assert(sg_transport==expected && sg_streaming.transport==expected &&
        sg_refreshQueue.transport==expected && sg_queueWitness.transport==expected &&
        sg_sourceDurationProbe.transport==expected);
}
static void checkAccounts(void) {
    prefsQueue=dispatch_queue_create("test.preferences",DISPATCH_QUEUE_SERIAL);
    sg_streaming=[Binding new]; sg_queueWitness=[Binding new];
    sg_refreshQueue=[Binding new]; sg_sourceDurationProbe=[Binding new];
    loaded=YES; installObserver();
    NSObject *first=[NSObject new],*second=[NSObject new],*third=[NSObject new];
    see(first); drain(); checkBindings(first);
    change(@"one"); drain(); checkBindings(first);
    assert(!cancels && sg_stateClient==first && sg_transportPriority>0);
    see(second); drain(); checkBindings(first); // same account and priority
    change(@"one"); assert(!cancels);
    see(first); change(nil); checkBindings(nil);
    assert(cancels==1 && !sg_stateClient && !sg_transportPriority && sg_waitsForBlends);
    see(first); change(@"one"); drain(); checkBindings(nil);
    assert(!sg_stateClient && !sg_waitsForBlends && readComplete);
    see(second); drain(); checkBindings(second); assert(sg_stateClient==second);
    readComplete=NO; loaded=NO;
    see(second); change(@"two"); drain(); checkBindings(nil);
    assert(cancels==2 && !sg_stateClient && sg_waitsForBlends && !readComplete);
    loaded=YES; SGAutoMixReconcile(); drain();
    assert(!sg_waitsForBlends && readComplete);
    see(third); drain(); checkBindings(third); assert(sg_stateClient==third);
    change(nil); change(@"two"); change(nil); drain();
    assert(sg_waitsForBlends && !sg_stateClient && !SGAccountSignedIn());
    checkBindings(nil);
    puts("PASS first login, equal-priority stability, logout, re-login, direct switch and stale callbacks");
}

static NSDictionary *lastHistory(void) {
    NSData *data=[NSData dataWithContentsOfFile:NSProcessInfo.processInfo.environment[@"AUTODJ_HISTORY_TEST_FILE"]];
    if (!data) return nil;
    NSDictionary *history=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [history[@"pairs"] lastObject];
}
static void checkHistory(void) {
    NSMutableDictionary *s=[@{@"uri":@"spotify:track:0000000000000000000001",
        @"nextURI":@"spotify:track:0000000000000000000002",@"uid":@"a",@"nextUID":@"b",
        @"playbackID":@"first",@"controlRevision":@5} mutableCopy];
    SGRecordMixEvent(s,@"observation",@"current-and-next-visible",nil,nil);
    SGAutoDJRecordMixPresentation(s,NO);
    SGAutoDJRecordMixPresentation(s,YES);
    assert(!SGAutoDJHistoryHasOverlap(nil) && !SGAutoDJHistoryHasOverlap(@{}));
    assert(!SGAutoDJHistoryHasOverlap(@{@"outcome":@"mixing-indicator-active"}));
    assert(!SGAutoDJHistoryTitle(s[@"uri"]) && !SGAutoDJHistoryTitle(NSNull.null));
    SGAutoDJRecordConfirmedMixOverlap(s);
    for (int i=0; i<100 && !lastHistory()[@"audio"]; ++i) [NSThread sleepForTimeInterval:.01];
    NSDictionary *initial=lastHistory();
    assert(SGAutoDJHistoryHasOverlap(initial[@"audio"][@"details"]));
    assert(!SGAutoDJHistoryTitle(initial[@"observation"][@"details"][@"trackTitle"]));
    s[@"trackTitle"]=@"One"; SGRecordMixEvent(s,@"observation",@"current-and-next-visible",nil,nil);
    [s removeObjectForKey:@"trackTitle"]; s[@"nextTitle"]=@"Two";
    SGRecordMixEvent(s,@"observation",@"current-and-next-visible",nil,nil);
    for (int i=0; i<100 && !lastHistory()[@"observation"][@"details"][@"nextTitle"]; ++i)
        [NSThread sleepForTimeInterval:.01];
    NSDictionary *finished=lastHistory(),*titles=finished[@"observation"][@"details"];
    assert([titles[@"trackTitle"] isEqual:@"One"] && [titles[@"nextTitle"] isEqual:@"Two"]);
    assert([finished[@"audio"] isEqual:initial[@"audio"]]);
    assert(!SGAutoDJHistoryHasOverlap(finished[@"readySignal"][@"details"]));
    assert(!SGAutoDJHistoryHasOverlap(finished[@"mixingSignal"][@"details"]));
    puts("PASS confirmed overlap with missing titles, late title merge and separate UI signals");
}
int main(void) {
    @autoreleasepool { checkAccounts(); checkHistory(); checkCoverClock(); }
    return 0;
}
