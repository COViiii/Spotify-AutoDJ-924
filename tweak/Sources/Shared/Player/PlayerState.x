#import "Core/SGCore.h"
#import "PlayerState.h"
#import "PlayerVoice.h"
#import "SGAccount.h"
#import <stdatomic.h>

NSString *SGURIString(id uri) {
    if ([uri isKindOfClass:NSString.class]) return uri;
    if ([uri isKindOfClass:NSURL.class]) return ((NSURL *)uri).absoluteString;
    return nil;
}

static NSHashTable<id<SGPlayerStateObserver>> *sg_stateObservers;
static SPTPlayerState *sg_playerState;
// What the last change was told from, so a report that moved none of them tells observers nothing.
static BOOL sg_stateSeen;
static NSString *sg_stateTrack, *sg_stateContext;
static int sg_stateBits;
// Set once the now playing platform has reported; the mod's own observer on the player stands down.
static BOOL sg_platformReported = NO, sg_signedOut;
static __weak id sg_player;
static _Atomic NSUInteger sg_session;
static SPTPlayerState *(*sg_lens)(SPTPlayerState *);

void SGSetPlayerStateLens(SPTPlayerState *(*lens)(SPTPlayerState *state)) {
    sg_lens = lens;
}

@protocol SGPlatformPlayerObserver <NSObject>
- (void)player:(id)player stateDidChange:(id)state;
@end

// The platform's observer, the player it was told by and the last state, for SGRetellPlayerState.
static __weak id sg_platform, sg_platformPlayer;
static SPTPlayerState *sg_platformState;

id<SGNowPlayingPlayer> SGNowPlayingPlayer(void) {
    return sg_platform;
}

void SGRetellPlayerState(void) {
    id platform = sg_platform, player = sg_platformPlayer;
    SPTPlayerState *state = sg_platformState;
    if (!platform || !player || !state) return;
    [(id<SGPlatformPlayerObserver>)platform player:player stateDidChange:state];
}

void SGAddPlayerStateObserver(id<SGPlayerStateObserver> observer) {
    if (!observer) return;
    if (!sg_stateObservers) sg_stateObservers = [NSHashTable weakObjectsHashTable];
    [sg_stateObservers addObject:observer];
}

SPTPlayerState *SGPlayerState(void) {
    return sg_playerState;
}

static BOOL sameURI(NSString *a, NSString *b) {
    return a == b || [a isEqualToString:b];
}

// What an observer is told about; the state object itself is new with every position report.
static void publish(SPTPlayerState *state) {
    sg_playerState = state;
    for (id<SGPlayerStateObserver> observer in sg_stateObservers.allObjects) {
        if ([observer respondsToSelector:@selector(playerStateDidReport:)]) [observer playerStateDidReport:state];
    }
    NSString *track = SGURIString(state.track.URI), *context = SGURIString(state.contextURI);
    SPTPlayerOptions *options = [state respondsToSelector:@selector(options)] ? state.options : nil;
    BOOL paused = state.isPaused, playing = state.isPlaying;
    BOOL loading = [state respondsToSelector:@selector(isLoading)] && state.isLoading;
    BOOL shuffling = [options respondsToSelector:@selector(shufflingContext)] && options.shufflingContext;
    int bits = paused | playing << 1 | loading << 2 | shuffling << 3 | SGPlayerVoice() << 4;
    if (sg_stateSeen && bits == sg_stateBits && sameURI(track, sg_stateTrack) && sameURI(context, sg_stateContext)) return;
    sg_stateSeen = YES;
    sg_stateTrack = track;
    sg_stateContext = context;
    sg_stateBits = bits;
    for (id<SGPlayerStateObserver> observer in sg_stateObservers.allObjects) [observer playerStateDidChange:state];
}

void SGReportPlayerStateAgain(void) {
    if (sg_playerState) publish(sg_playerState);
}

// A login may construct a new player while a screen still owns the old one. The
// now-playing observer supplies both the authoritative state and its sender.
// Never hand a new song to a listener that can only query the previous player.
static void report(id state, id platform, id player) {
    if (![state isKindOfClass:objc_getClass("SPTPlayerState")]) return;
    NSUInteger session = atomic_load(&sg_session);
    dispatch_block_t apply = ^{
        if (session != atomic_load(&sg_session) || sg_signedOut || !player) return;
        if (platform) {
            if ([player isKindOfClass:objc_getClass("SPTEsperantoPlayer")] && sg_player != player) {
                sg_player = player;
                sg_stateSeen = NO;   // even when resuming the exact same track
            }
            sg_platform = platform;
            sg_platformPlayer = player;
            sg_platformState = state;
            sg_platformReported = YES;
        } else if (sg_platformReported || player != sg_player) return;
        publish(state);
    };
    if (NSThread.isMainThread) apply();
    else dispatch_async(dispatch_get_main_queue(), apply);
}

@interface SGPlayerObserver : NSObject
@end

@implementation SGPlayerObserver
- (void)player:(id)player stateDidChange:(id)state {
    report(state, nil, player);
}
@end

static SGPlayerObserver *sg_ownObserver;

id SGPlayer(void) {
    return sg_player;
}

%hook _TtC23NowPlaying_PlatformImpl28StatefulPlayerImplementation
- (void)player:(id)player stateDidChange:(id)state {
    id shown = sg_lens && [state isKindOfClass:objc_getClass("SPTPlayerState")] ? sg_lens(state) : state;
    %orig(player, SGPlayerVoiceShown(shown ?: state));
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        SGLog(@"player state: from %@, a %@, on the main thread %d", [player class], [state class], NSThread.isMainThread);
    });
    report(state, self, player);
}
%end

// A fallback for startup, before Now Playing sees the first state. Observe one
// player per session, not one for the lifetime of the process. Never compete
// with the authoritative observer if it has already delivered a report.
%hook SPTEsperantoPlayer
- (void)addPlayerObserver:(id)observer {
    %orig;
    if ([observer isKindOfClass:SGPlayerObserver.class]) return;
    id player = self;
    NSUInteger session = atomic_load(&sg_session);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (session != atomic_load(&sg_session) || sg_signedOut || sg_player) return;
        sg_player = player;
        sg_stateSeen = NO;
        sg_platformReported = NO;
        sg_ownObserver = [SGPlayerObserver new];
        [(id<SPTPlayer>)player addPlayerObserver:sg_ownObserver];
        id state = [player respondsToSelector:@selector(state)] ? [(id<SPTPlayer>)player state] : nil;
        if (state) report(state, nil, player);
    });
}
%end

static void changedAccount(void) {
    static NSString *account;
    NSString *next = SGAccount();
    BOOL ended = account && ![account isEqual:next];
    account = [next copy];
    sg_signedOut = !next.length;
    if (!ended && !sg_signedOut) return;
    atomic_fetch_add(&sg_session, 1);
    sg_platformReported = sg_stateSeen = NO;
    sg_player = sg_platform = sg_platformPlayer = nil;
    sg_ownObserver = nil;
    sg_platformState = sg_playerState = nil;
    sg_stateTrack = sg_stateContext = nil;
}

%ctor {
    %init;
    [NSNotificationCenter.defaultCenter addObserverForName:SGAccountChanged object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
        changedAccount();
    }];
    SGRequireClasses(@[@"_TtC23NowPlaying_PlatformImpl28StatefulPlayerImplementation", @"SPTEsperantoPlayer", @"SPTPlayerState"]);
}
