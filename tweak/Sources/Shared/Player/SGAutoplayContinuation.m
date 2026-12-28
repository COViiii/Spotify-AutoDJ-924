// Autoplay and AutoDJ have different jobs. This supplies a single missing
// successor. It neither schedules a mix nor changes Spotify's account settings.
#import "Core/SGCore.h"
#import "SGAutoplayContext.h"
#import "SGAutoplayRecovery.h"
#import "Autoplay.h"
#import "PlayerState.h"
#import "PlayerVoice.h"
#import "SGAccount.h"
#import "EpisodeStep.h"
#import "SleepTimer.h"
#import "Shared/ArtistBlock/ArtistBlock.h"
#import "Shared/AutoMix/AutoMix.h"
#import "Shared/SpotifyMetadata/SpotifyMetadata.h"
#import "Shared/VitrineDJ/SGDJMessages.h"
#import "Shared/VitrineDJ/VitrineDJ.h"

@interface SPTPlayerState (SGAutoplayIdentity)
@property(nonatomic, readonly) id playbackId, sessionID;
@end
@interface SPTPlayerTrack (SGAutoplayTrack)
+ (instancetype)trackWithURI:(NSURL *)uri andUID:(NSString *)uid;
@end
@protocol SGContinuationQueue <NSObject>
@property(nonatomic, readonly) SPTPlayerTrack *track;
@property(nonatomic, readonly) NSArray *nextTracks;
@property(nonatomic, readonly) NSString *revision;
@end
@protocol SGContinuationTask <NSObject>
- (id)addCallback:(void (^)(id))completion;
- (id)addErrorCallback:(void (^)(NSError *))completion;
@end
@protocol SGContinuationPlayer <NSObject>
- (void)getQueueWithCallback:(void (^)(id<SGContinuationQueue>))callback;
- (id<SGContinuationTask>)addToQueue:(SPTPlayerTrack *)track;
@end

// Even a hidden row, ad, podcast, local file or unrecognized row prevents a
// write. The core can put one or two structural delimiters in an empty queue.
static BOOL hasItems(NSArray *rows) {
    if (![rows isKindOfClass:NSArray.class]) return YES;
    for (id row in rows) {
        if (![row respondsToSelector:@selector(URI)]) return YES;
        NSString *uri = SGURIString([row URI]);
        if (![uri isEqual:@"spotify:delimiter"] && ![uri isEqual:@"spotify:meta:delimiter"]) return YES;
    }
    return NO;
}

static NSArray *identity(SPTPlayerState *state) {
    id player = SGPlayer();
    NSString *account = SGAccount(), *uri = SGURIString(state.track.URI), *uid = state.track.UID;
    NSString *context = SGURIString(state.contextURI);
    if (!player || !uid.length || !account.length || !SGCoviTrackURI(uri) || !SGCoviMusicContext(context)) return nil;
    id session = [state respondsToSelector:@selector(sessionID)] ? state.sessionID : nil;
    id playback = [state respondsToSelector:@selector(playbackId)] ? state.playbackId : nil;
    return @[[NSValue valueWithNonretainedObject:player], account, context, uri, uid, session ?: @"", playback ?: @""];
}

static BOOL allowed(SPTPlayerState *state) {
    if (!state.isPlaying || state.isPaused || state.isLoading || !state.options || !SGAccountSignedIn() ||
        SGAutoplayNow() != SGAutoplayOn || SGPlaysElsewhere() || SGPlayerVoice() || SGVitrineDJPlays()) return NO;
    if (state.options.repeatingTrack || state.options.repeatingContext ||
        SGSleepTimerCurrentMode() != SGSleepTimerOff || ([state respondsToSelector:@selector(sleepTimer)] && state.sleepTimer.type)) return NO;
    NSString *jam = state.options.modes[@"jam"];
    if (jam && ![jam isEqual:@"off"]) return NO;
    if ([SGURIString(state.contextURI) isEqual:SGDJPlaylistURI] || state.track.metadata[@"segment"] ||
        [state.track.metadata[@"is_narration"] boolValue] || [state.track.metadata[@"is_ad"] boolValue]) return NO;
    if ([state respondsToSelector:@selector(isBuffering)] && state.isBuffering) return NO;
    if (!state.restrictions || state.restrictions.disallowSetQueue) return NO;
    id player = SGPlayer();
    return [player respondsToSelector:@selector(getQueueWithCallback:)] && [player respondsToSelector:@selector(addToQueue:)] &&
           [NSClassFromString(@"SPTPlayerTrack") respondsToSelector:@selector(trackWithURI:andUID:)];
}

static void readQueue(void (^reply)(BOOL, NSString *)) {
    id<SGContinuationPlayer> player = SGPlayer();
    __weak id<SGContinuationPlayer> weak = player;
    [player getQueueWithCallback:^(id<SGContinuationQueue> queue) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SPTPlayerTrack *track = SGPlayerState().track;
            if (!weak || weak != SGPlayer() || ![queue respondsToSelector:@selector(track)] ||
                ![queue respondsToSelector:@selector(nextTracks)] || !track.UID.length ||
                ![track.UID isEqual:queue.track.UID] || ![SGURIString(track.URI) isEqual:SGURIString(queue.track.URI)]) {
                reply(NO, nil);
                return;
            }
            NSString *revision = [queue respondsToSelector:@selector(revision)] ? queue.revision : nil;
            reply(!hasItems(queue.nextTracks), revision);
        });
    }];
}

static void askSpotify(BOOL (^valid)(void), void (^reply)(NSString *)) {
    SPTPlayerState *state = SGPlayerState();
    NSString *uri = SGURIString(state.track.URI);
    NSMutableArray *before = [NSMutableArray array];
    for (id track in state.reverse) {
        if (![track respondsToSelector:@selector(URI)]) continue;
        NSString *previous = SGURIString([track URI]);
        if (SGCoviTrackURI(previous)) [before addObject:previous];
        if (before.count == 15) break;
    }
    NSData *body = SGCoviAutoplayBody(SGURIString(state.contextURI), uri, before);
    NSSet *exclude = [[NSSet setWithArray:before] setByAddingObject:uri];
    SGSpotifyAutoplayContext(body, valid, ^(id json, NSInteger status) {
        if (!valid()) return;
        NSString *first = SGCoviAutoplaySongs(json, exclude).firstObject;
        SGLog(@"autoplay: empty queue, resolver status %ld, candidate %d", (long)status, first != nil);
        if (!first) { reply(nil); return; }
        // Respect the user's artist exclusions even if a context row lacks artist metadata.
        if (SGFlag(SGKeyArtistBlock, NO) && SGBlockedArtists().count) {
            NSArray *artists = SGCoviAutoplayArtists(json, first);
            if (!artists.count) { reply(nil); return; }
            for (NSString *artist in artists) if (SGArtistBlocked(artist)) { reply(nil); return; }
        }
        SGAskSongBlocked(first, ^(BOOL blocked) { reply(blocked ? nil : first); });
    });
}

static void appendSong(NSString *uri) {
    id<SGContinuationPlayer> player = SGPlayer();
    if (!SGCoviTrackURI(uri) || SGSongBlocked(uri)) return;
    SPTPlayerTrack *track = [NSClassFromString(@"SPTPlayerTrack") trackWithURI:[NSURL URLWithString:uri] andUID:nil];
    if (!track) return;
    id<SGContinuationTask> task = [player addToQueue:track];
    if ([task respondsToSelector:@selector(addCallback:)])
        [task addCallback:^(__unused id result) { SGLog(@"autoplay: Spotify accepted one continuation"); }];
    if ([task respondsToSelector:@selector(addErrorCallback:)])
        [task addErrorCallback:^(NSError *error) { SGLog(@"autoplay: queue unchanged, code %ld", (long)error.code); }];
}

@interface SGAutoplayContinuation : NSObject <SGPlayerStateObserver, SGAutoplayObserver>
@end

@implementation SGAutoplayContinuation {
    SGAutoplayRecovery *_flow;
    __weak SPTCoreProductState *_observed;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _flow = [SGAutoplayRecovery new];
    _flow.current = ^BOOL(NSArray *key) {
        SPTPlayerState *state = SGPlayerState();
        return [key isEqual:identity(state)] && allowed(state) && !hasItems(state.future ?: @[]);
    };
    _flow.after = ^(NSTimeInterval delay, dispatch_block_t action) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), action);
    };
    _flow.readQueue = ^(void (^reply)(BOOL, NSString *)) { readQueue(reply); };
    _flow.request = ^(BOOL (^valid)(void), void (^reply)(NSString *)) { askSpotify(valid, reply); };
    _flow.append = ^(NSString *song) { appendSong(song); };
    return self;
}

- (void)accountChanged:(NSNotification *)note {
    [_flow observe:nil playing:NO populated:NO];
    [_observed removeObserver:self];
    _observed = nil;
    dispatch_async(dispatch_get_main_queue(), ^{ [self playerStateDidChange:SGPlayerState()]; });
}

- (void)productState:(id)state stateDidChange:(id)change {
    if (state == _observed) [self playerStateDidChange:SGPlayerState()];
}

- (void)playerStateDidChange:(SPTPlayerState *)state {
    if (_observed != SGProductState()) {
        [_observed removeObserver:self];
        _observed = SGProductState();
        SGAddAutoplayObserver(self);
    }
    NSArray *key = identity(state);
    BOOL populated = key && hasItems(state.future ?: @[]);
    [_flow observe:key playing:key && !populated && allowed(state) populated:populated];
}

- (void)playerStateDidReport:(SPTPlayerState *)state {
    // A late fill often happens without a song/position discontinuity.
    if (_flow.waiting && state.future.count && hasItems(state.future))
        [_flow observe:identity(state) playing:NO populated:YES];
}
@end

__attribute__((constructor)) static void watchForMissingContinuation(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        static SGAutoplayContinuation *watcher;
        watcher = [SGAutoplayContinuation new];
        SGAddPlayerStateObserver(watcher);
        [NSNotificationCenter.defaultCenter addObserver:watcher selector:@selector(accountChanged:) name:SGAccountChanged object:nil];
        if (SGPlayerState()) [watcher playerStateDidChange:SGPlayerState()];
    });
}
