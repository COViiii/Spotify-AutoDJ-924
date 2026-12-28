// The system has one like command. Saving takes priority over the optional artwork switch.
#import "Shared/HeadGestures/HeadGestures.h"
#import <MediaPlayer/MediaPlayer.h>
#import <stdatomic.h>
#import "Core/SGCore.h"
#import "AnimatedArtwork.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/AutoMix/StreamingAutoDJ.h"
#import "Shared/Player/PlayerState.h"

static NSString *const kLikeDislikeFlag = @"ios-feature-lockscreen.like_dislike_enabled";
static MPFeedbackCommand *sg_like;   // the command while the star is on it, else nil
static id sg_target;

@protocol SGLockCollectionState <NSObject>
+ (id)saved;
- (BOOL)contains:(id)flag;
@end
@protocol SGLockCollectionProvider <NSObject>
- (id)subscribeCollectionStateForURL:(NSURL *)url completion:(void (^)(id,NSError *))completion;
@end

static NSString *sg_savedURI, *sg_watchedURI;
static id sg_watchToken;
static NSUInteger sg_watchGeneration;
static void arm(void);
static BOOL savesSong(void);
static BOOL sg_known;
static void reflectStar(NSString *uri, BOOL liked, NSString *source) {
    if (!sg_known || liked != (sg_savedURI != nil)) {
        sg_known=YES;
        sg_savedURI=liked ? [uri copy] : nil;
        SGAutoDJReportStage(@"lockHeart", [source stringByAppendingString:liked ? @"-liked" : @"-unsaved"]);
    }
    if (sg_like && sg_like.active!=liked) {
        sg_like.localizedTitle=SGL(liked ? @"Remove from Liked Songs" : @"Save to Liked Songs");
        sg_like.active=liked;
    }
}
static void watchTrack(NSString *uri) {
    if (sg_watchToken && [uri isEqual:sg_watchedURI]) return;
    if (!uri && !sg_watchedURI) return;
    NSUInteger generation=++sg_watchGeneration;
    if ([sg_watchToken respondsToSelector:@selector(cancel)]) [sg_watchToken cancel];
    sg_watchToken=nil;
    if (![uri isEqual:sg_watchedURI]) {
        sg_savedURI=nil;
        sg_known=NO;
        sg_watchedURI=[uri copy];
    }
    if (!uri) return;
    id<SGLockCollectionProvider> provider=SGPlayingCollectionProvider();
    Class cls=NSClassFromString(@"SPTCollectionPlatformState");
    id saved=[cls respondsToSelector:@selector(saved)] ? [(Class<SGLockCollectionState>)cls saved] : nil;
    if (!saved || ![provider respondsToSelector:@selector(subscribeCollectionStateForURL:completion:)]) return;
    sg_watchToken=[provider subscribeCollectionStateForURL:[NSURL URLWithString:uri] completion:^(id state,NSError *error) {
        BOOL valid=!error && [state respondsToSelector:@selector(contains:)];
        BOOL liked=valid && [(id<SGLockCollectionState>)state contains:saved];
        dispatch_async(dispatch_get_main_queue(),^{
            if (generation!=sg_watchGeneration || ![uri isEqual:SGURIString(SGPlayerState().track.URI)]) return;
            if (!valid) {
                ++sg_watchGeneration;
                if ([sg_watchToken respondsToSelector:@selector(cancel)]) [sg_watchToken cancel];
                sg_watchToken=nil;
                return;
            }
            reflectStar(uri, liked, @"library");
        });
    }];
}
static BOOL savesSong(void) { return SGFlag(SGKeyLockSaveStar, YES); }
void SGLockScreenReflectPlayerStar(NSString *uri, BOOL liked) {
    if (![uri hasPrefix:@"spotify:track:"] || !savesSong() ||
        ![uri isEqual:SGURIString(SGPlayerState().track.URI)]) return;
    if (![uri isEqual:sg_watchedURI] || !sg_like) arm();
    if ([uri isEqual:sg_watchedURI]) reflectStar(uri, liked, @"player");
}
static BOOL starOn(void) {
    if (savesSong()) return YES;
    return SGHidden(SGKeyLockScreenStar) && SGLockScreenArtwork() != SGLockArtworkOff;
}

void SGLockScreenStarWillChange(void) {
    SGRestartWillChange(SGKeyLockScreenStar, ^id { return @([SGFlagOverride(kLikeDislikeFlag) boolValue] && starOn()); });
}

// What arm() turns on: the star, and whether it is filled.
static int starState(void) {
    if (savesSong()) return 4;
    return (starOn() ? 1 : 0) | (SGLockArtworkShowsLyrics(SGLockScreenArtwork()) ? 2 : 0);
}

static MPRemoteCommandHandlerStatus tapped(void) {
    if (savesSong()) {
        NSString *uri=[SGURIString(SGPlayerState().track.URI) copy];
        if (![uri hasPrefix:@"spotify:track:"]) return MPRemoteCommandHandlerStatusNoSuchContent;
        BOOL (^save)(void)=^BOOL{
            if (!savesSong() || ![uri isEqual:SGURIString(SGPlayerState().track.URI)]) return NO;
            // The library subscription owns the filled state, including
            // removals elsewhere. Sending a save is not confirmation.
            BOOL remove = sg_known && [sg_savedURI isEqual:uri];
            BOOL sent = SGSetPlayingTrackLiked(uri, !remove);
            if (sent) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 450 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                    if (!savesSong() || ![uri isEqual:SGURIString(SGPlayerState().track.URI)]) return;
                    ++sg_watchGeneration;
                    if ([sg_watchToken respondsToSelector:@selector(cancel)]) [sg_watchToken cancel];
                    sg_watchToken=nil;
                    arm();
                });
            }
            return sent;
        };
        if (NSThread.isMainThread) return save() ? MPRemoteCommandHandlerStatusSuccess : MPRemoteCommandHandlerStatusCommandFailed;
        dispatch_async(dispatch_get_main_queue(),^{ save(); });
        return MPRemoteCommandHandlerStatusSuccess;
    }
    SGLockArtwork choice = SGLockScreenArtwork();
    if (choice == SGLockArtworkOff) return MPRemoteCommandHandlerStatusCommandFailed;
    dispatch_async(dispatch_get_main_queue(), ^{
        // Back to the choice the star left when that one is on the other side, with lyrics or without; else to
        // Lyrics or Moving artwork. So Lyrics and Moving artwork with lyrics each swap with the moving artwork.
        BOOL lyrics = SGLockArtworkShowsLyrics(choice);
        SGLockArtwork back = (SGLockArtwork)SGInt(SGKeyLockScreenStarBack, SGLockArtworkOff);
        BOOL valid = back > SGLockArtworkOff && back <= SGLockArtworkMotionLyrics && SGLockArtworkShowsLyrics(back) != lyrics;
        SGSetInt(SGKeyLockScreenStarBack, choice);
        SGKaraokeReaderWillChange();
        SGSetInt(SGKeyLockScreenArtwork, valid ? back : lyrics ? SGLockArtworkMotion : SGLockArtworkLyrics);
        SGLog(@"lock star: tapped, the lock screen takes %ld", (long)SGLockScreenArtwork());
    });
    return MPRemoteCommandHandlerStatusSuccess;
}

// Main thread, on every player state and each change of starState(): the command is touched only when the star's state
// changed, or when Spotify's lock screen policy turned it off under the star, which the log says.
static void arm(void) {
    static BOOL lastOn, lastActive, lastSave;
    BOOL save=savesSong();
    NSString *uri=SGURIString(SGPlayerState().track.URI);
    watchTrack(save && [uri hasPrefix:@"spotify:track:"] ? uri : nil);
    BOOL on=save ? [uri hasPrefix:@"spotify:track:"] : starOn();
    BOOL active=on && (save ? sg_savedURI!=nil : SGLockArtworkShowsLyrics(SGLockScreenArtwork()));
    if (sg_like && !sg_like.enabled) {
        static int told;
        if (told++ < 3) SGLog(@"lock star: the like command was off under the star, set again");
        sg_like.enabled = YES;
    }
    if (on == lastOn && active == lastActive && save==lastSave && on == (sg_like != nil) &&
        (!on || sg_like.active==active)) return;
    lastSave=save;
    lastOn = on;
    lastActive = active;
    if (!on && !sg_like) return;   // the command is Spotify's
    MPFeedbackCommand *like = MPRemoteCommandCenter.sharedCommandCenter.likeCommand;
    if (!on) {
        sg_like = nil;
        [like removeTarget:sg_target];
        sg_target = nil;
        like.enabled = NO;
        like.active = NO;
        SGLog(@"lock star: off");
        return;
    }
    if (!sg_like) {
        // Spotify's handler, if the flag had it on one, would like the song on the same tap.
        [like removeTarget:nil];
        sg_target = [like addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) { return tapped(); }];

        sg_like = like;
        SGLog(@"lock star: on the like command");
    }
    like.localizedTitle=SGL(save ? (active ? @"Remove from Liked Songs" : @"Save to Liked Songs") : @"Lock screen lyrics");
    like.enabled = YES;
    like.active = active;
}

// Spotify's two ways of taking the like command back under the star: turning it off is kept on; taking the
// handlers off is let through and logged, with the star armed again on the next player state.
%hook MPFeedbackCommand
- (void)setActive:(BOOL)active {
    if (NSThread.isMainThread && self==sg_like && sg_known && savesSong() &&
        [sg_watchedURI isEqual:SGURIString(SGPlayerState().track.URI)]) active=sg_savedURI!=nil;
    %orig(active);
}
%end

%hook MPRemoteCommand
- (void)setEnabled:(BOOL)enabled {
    if (!enabled && sg_like && self == sg_like) {
        static int told;
        if (told++ < 3) SGLog(@"lock star: Spotify turned the like command off, kept on");
        enabled = YES;
    }
    %orig(enabled);
}
- (void)removeTarget:(id)target {
    if (sg_like && self == sg_like && target != sg_target) {
        SGLog(@"lock star: Spotify took %@ off the like command", target ? @"its handler" : @"every handler");
        if (!target) sg_like = nil;
    }
    %orig;
}
%end

@interface SGLockScreenStar : NSObject <SGPlayerStateObserver>
@end

@implementation SGLockScreenStar
- (void)playerStateDidChange:(SPTPlayerState *)state {
    if (NSThread.isMainThread) arm(); else dispatch_async(dispatch_get_main_queue(),^{ arm(); });
}
@end

%ctor {
    if (@available(iOS 26.0, *)) {
        // Read at launch as Spotify reads the flag; the row locks from the switches as they are stored now.
        BOOL atLaunch = starOn();
        SGRegisterFlagForcer(YES, ^id(NSString *key) {
            return atLaunch && [key isEqualToString:kLikeDislikeFlag] ? @NO : nil;
        }, ^id(NSString *key) {
            return starOn() && [key isEqualToString:kLikeDislikeFlag] ? @NO : nil;
        });
        %init;
        static SGLockScreenStar *observer;
        observer = [SGLockScreenStar new];
        SGAddPlayerStateObserver(observer);
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
            object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
                ++sg_watchGeneration;
                if ([sg_watchToken respondsToSelector:@selector(cancel)]) [sg_watchToken cancel];
                sg_watchToken=nil;
                arm();
            }];
        // Heard on the writing thread, compared there, and handed to main without waiting only when the star's
        // state moved (AGENTS.md).
        static _Atomic int seen;
        seen = starState();
        SGObservePrefs(^{
            int now = starState();
            if (atomic_exchange(&seen, now) == now) return;
            dispatch_async(dispatch_get_main_queue(), ^{ arm(); });
        });
        SGLog(@"lock star: %@", atLaunch ? @"on, Spotify's like and dislike buttons forced off" : @"off");
    }
}
