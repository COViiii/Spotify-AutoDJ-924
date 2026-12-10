// The Kit's bridge into Spotify: the now playing artwork. The player's state, its open and close and
// links are Shared's (Shared/Player/PlayerState.h, Shared/Player/PlayerEvents.h,
// Shared/Navigation/Links.h). SGRBridges.h names the hook and why it is the one.
#import "Core/SGCore.h"
#import "Shared/LocalFiles/LocalFiles.h"
#import "Shared/Player/PlayerEvents.h"
#import "Shared/AutoMix/StreamingAutoDJ.h"
#import "SGRBridges.h"
#import "SGRedesign.h"
#import "SGRRestyle.h"

#pragma mark - now playing artwork

@interface SPTPlayerTrack (SGRArtworkIdentity)
@property (nonatomic, readonly) id UID;
@end

NSNotificationName const SGRNowPlayingArtworkDidChangeNotification = @"spotifyglass.redesign.nowPlayingArtworkDidChange";
NSNotificationName const SGRPreparedArtworkDidBecomeAvailableNotification = @"spotifyglass.redesign.preparedArtworkReady";

// The picture published, the track it was published for, the picture it is (its key) and how it was had.
static UIImage *sg_artwork;
static NSString *sg_artworkURI, *sg_artworkKey;
static SGRArtworkQuality sg_artworkQuality;
static NSUInteger sg_artworkSerial;
// The playing track and the picture its metadata names.
static NSString *sg_wantedURI, *sg_wantedKey;
// Every picture published, held weakly, with the key it was published as. A view still showing one of
// these while another picture is wanted is showing the last track's.
static NSMapTable<UIImage *, NSString *> *sg_published;
static NSURLSessionDataTask *sg_fetch;
static NSString *sg_fetchKey;
static NSURLSessionDataTask *sg_nextArtworkFetch;
static NSString *sg_nextArtworkKey, *sg_nextArtworkURI;
static NSString *sg_nextArtworkUID;
static NSUInteger sg_nextArtworkGeneration;
static NSMutableDictionary<NSString *, UIImage *> *sg_exactArtworkCache;
static NSMutableArray<NSString *> *sg_exactArtworkCacheOrder;

static void cacheExactArtwork(NSString *key, UIImage *image) {
    if (!key.length || !image) return;
    if (!sg_exactArtworkCache) sg_exactArtworkCache = [NSMutableDictionary dictionary];
    if (!sg_exactArtworkCacheOrder) sg_exactArtworkCacheOrder = [NSMutableArray array];
    sg_exactArtworkCache[key] = image;
    [sg_exactArtworkCacheOrder removeObject:key];
    [sg_exactArtworkCacheOrder addObject:key];
    while (sg_exactArtworkCacheOrder.count > 4) {
        NSString *evict = nil;
        for (NSString *candidate in sg_exactArtworkCacheOrder) {
            if (![candidate isEqualToString:sg_artworkKey] && ![candidate isEqualToString:sg_nextArtworkKey]) {
                evict = candidate;
                break;
            }
        }
        if (!evict) break;
        [sg_exactArtworkCache removeObjectForKey:evict];
        [sg_exactArtworkCacheOrder removeObject:evict];
    }
}

static void postPreparedArtwork(NSString *uri, UIImage *image) {
    if (!uri.length || !image) return;
    [NSNotificationCenter.defaultCenter postNotificationName:SGRPreparedArtworkDidBecomeAvailableNotification object:nil userInfo:@{
        @"trackURI": uri, @"trackUID": sg_nextArtworkUID ?: @"", @"image": image
    }];
}

static NSString *artworkTrackUID(SPTPlayerTrack *track) {
    id uid = track.UID;
    if ([uid isKindOfClass:NSString.class]) return uid;
    if ([uid respondsToSelector:@selector(stringValue)]) return [uid stringValue];
    return uid ? [uid description] : nil;
}

// Retries of a fetch that failed, and how long before each.
static const NSTimeInterval kFetchRetry = 2;
static const NSUInteger kFetchAttempts = 2;

static void artworkLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void artworkLog(NSString *format, ...) {
    static NSUInteger logged;
    if (logged++ >= 40) return;
    va_list args;
    va_start(args, format);
    SGLog(@"redesign kit: artwork %@", [[NSString alloc] initWithFormat:format arguments:args]);
    va_end(args);
}

// The image id in a metadata value: spotify:image:<id>, or an https URL ending in it.
static NSString *imageIDIn(id value) {
    if (![value isKindOfClass:NSString.class] || ![value length]) return nil;
    NSString *string = value;
    if ([string hasPrefix:@"spotify:image:"]) return [string substringFromIndex:@"spotify:image:".length];
    if ([string hasPrefix:@"https://"]) return string.lastPathComponent;
    return nil;
}

// The picture a track names, largest first, and where it can be fetched from. A local file's cover the
// user picked (Shared/LocalFiles) is a file of its own, named afresh for every new one, so its name is
// the picture.
static NSString *pictureOf(SPTPlayerTrack *track, NSURL **url) {
    NSDictionary *metadata = [track respondsToSelector:@selector(metadata)] ? track.metadata : nil;
    if (![metadata isKindOfClass:NSDictionary.class]) return nil;
    for (NSString *field in @[@"image_xlarge_url", @"image_large_url", @"image_url", @"image_small_url"]) {
        NSString *stored = SGLocalFileCoverInURL(metadata[field]);
        if (stored) {
            if (url) *url = [NSURL fileURLWithPath:stored];
            return [@"local:" stringByAppendingString:stored.lastPathComponent];
        }
        NSString *value = metadata[field], *identifier = imageIDIn(value);
        if (!identifier) continue;
        if (url) *url = [value hasPrefix:@"https://"] ? [NSURL URLWithString:value]
                                                     : [NSURL URLWithString:[@"https://i.scdn.co/image/" stringByAppendingString:identifier]];
        // Every size of one picture shares its last 24 digits; the first 16 are the size.
        return identifier.length == 40 ? [identifier substringFromIndex:16] : identifier;
    }
    return nil;
}

static void publish(UIImage *image, NSString *key, SGRArtworkQuality quality) {
    if (!image || !key.length) return;
    if ([key isEqualToString:sg_artworkKey] && image == sg_artwork && quality == sg_artworkQuality &&
        [sg_wantedURI isEqualToString:sg_artworkURI]) return;
    sg_artwork = image;
    sg_artworkURI = sg_wantedURI;
    sg_artworkKey = key;
    sg_artworkQuality = quality;
    sg_artworkSerial++;
    if (quality == SGRArtworkQualityExact) cacheExactArtwork(key, image);
    [sg_published setObject:key forKey:image];
    [NSNotificationCenter.defaultCenter postNotificationName:SGRNowPlayingArtworkDidChangeNotification object:nil userInfo:@{
        @"image": image,
        @"trackURI": sg_wantedURI ?: @"",
        @"quality": @(quality),
    }];
    if (quality == SGRArtworkQualityExact && [sg_nextArtworkKey isEqualToString:key])
        postPreparedArtwork(sg_nextArtworkURI, image);
}

static NSURLSession *artworkSession(void) {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.defaultSessionConfiguration;
        // An image id is the picture's own digest, so a stored answer never goes stale.
        NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
        configuration.URLCache = [[NSURLCache alloc] initWithMemoryCapacity:0 diskCapacity:24 * 1024 * 1024
                                                               directoryURL:[caches URLByAppendingPathComponent:@"spotifyglass-artwork"]];
        configuration.requestCachePolicy = NSURLRequestReturnCacheDataElseLoad;
        configuration.timeoutIntervalForRequest = 20;
        session = [NSURLSession sessionWithConfiguration:configuration];
    });
    return session;
}

// A stored cover is read and decoded off the main thread; there is nothing to try again.
static void loadStoredPicture(NSString *key, NSURL *url) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        UIImage *image = [UIImage imageWithContentsOfFile:url.path];
        image = image.imageByPreparingForDisplay ?: image;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!image) artworkLog(@"%@ not read, the screens stand in", key);
            else if ([key isEqualToString:sg_wantedKey]) publish(image, key, SGRArtworkQualityExact);
        });
    });
}

static void fetchPicture(NSString *key, NSURL *url, NSUInteger attempt) {
    if (url.isFileURL) {
        loadStoredPicture(key, url);
        return;
    }
    CFTimeInterval started = CACurrentMediaTime();
    sg_fetchKey = key;
    sg_fetch = [artworkSession() dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        UIImage *image = data.length && status == 200 ? [UIImage imageWithData:data] : nil;
        // Decoded here, off the main thread, rather than on the first frame that draws it.
        image = image.imageByPreparingForDisplay ?: image;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (error.code == NSURLErrorCancelled) return;
            if ([sg_fetchKey isEqualToString:key]) {
                sg_fetchKey = nil;
                sg_fetch = nil;
            }
            // A newer track asked for another picture meanwhile: this one would put the old one back.
            if (![key isEqualToString:sg_wantedKey]) {
                artworkLog(@"%@ came after the track moved on to %@, dropped", key, sg_wantedKey);
                return;
            }
            if (!image) {
                artworkLog(@"%@ not fetched (%ld, %@), attempt %lu", key, (long)status, error.localizedDescription, (unsigned long)attempt + 1);
                if (attempt + 1 >= kFetchAttempts) return;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kFetchRetry * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    if ([key isEqualToString:sg_wantedKey] && !([sg_artworkKey isEqualToString:key] && sg_artworkQuality == SGRArtworkQualityExact)) {
                        fetchPicture(key, url, attempt + 1);
                    }
                });
                return;
            }
            artworkLog(@"%@ fetched %.0fx%.0f in %.0f ms", key, image.size.width, image.size.height, (CACurrentMediaTime() - started) * 1000);
            publish(image, key, SGRArtworkQualityExact);
        });
    }];
    [sg_fetch resume];
}

// Ask for the picture of only the still-admitted next occurrence. Its image id is content identity;
// successful answers go into a four-image exact cache and are published to views only on promotion.
void SGRPrefetchArtworkForTrack(SPTPlayerTrack *track) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGRPrefetchArtworkForTrack(track); });
        return;
    }
    SPTPlayerTrack *admitted = SGAutoDJPlayerPreparedIncomingTrack();
    NSString *uri = SGURIString(track.URI);
    NSString *uid = artworkTrackUID(track);
    if (!track || !admitted || !uri.length || ![uri isEqualToString:SGURIString(admitted.URI)] ||
        !uid.length || ![uid isEqualToString:artworkTrackUID(admitted)]) {
        [sg_nextArtworkFetch cancel];
        sg_nextArtworkFetch = nil;
        sg_nextArtworkKey = sg_nextArtworkURI = sg_nextArtworkUID = nil;
        ++sg_nextArtworkGeneration;
        return;
    }
    NSURL *url = nil;
    NSString *key = pictureOf(track, &url);
    if (!key.length || !url) {
        [sg_nextArtworkFetch cancel];
        sg_nextArtworkFetch = nil;
        sg_nextArtworkKey = sg_nextArtworkURI = sg_nextArtworkUID = nil;
        ++sg_nextArtworkGeneration;
        return;
    }
    if (![sg_nextArtworkKey isEqualToString:key]) {
        [sg_nextArtworkFetch cancel];
        sg_nextArtworkFetch = nil;
        ++sg_nextArtworkGeneration;
    }
    sg_nextArtworkKey = [key copy];
    sg_nextArtworkURI = [uri copy];
    sg_nextArtworkUID = [uid copy];
    UIImage *image = sg_exactArtworkCache[key];
    if (!image && [sg_artworkKey isEqualToString:key] && sg_artworkQuality == SGRArtworkQualityExact)
        image = sg_artwork;
    if (image) {
        if (sg_nextArtworkFetch) {
            [sg_nextArtworkFetch cancel];
            sg_nextArtworkFetch = nil;
            ++sg_nextArtworkGeneration;
        }
        cacheExactArtwork(key, image);
        postPreparedArtwork(uri, image);
        return;
    }
    // The current track may already be fetching this album image. Reuse its exact request and let
    // publish() signal the admitted next URI when that answer lands.
    if ([sg_fetchKey isEqualToString:key] && sg_fetch.state != NSURLSessionTaskStateCompleted) return;
    if (sg_nextArtworkFetch && [key isEqualToString:sg_nextArtworkKey]) return;

    NSUInteger generation = sg_nextArtworkGeneration;
    NSURLSessionDataTask *task = [artworkSession() dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        UIImage *fetched = data.length && status == 200 ? [UIImage imageWithData:data] : nil;
        fetched = fetched.imageByPreparingForDisplay ?: fetched;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != sg_nextArtworkGeneration || ![key isEqualToString:sg_nextArtworkKey]) return;
            sg_nextArtworkFetch = nil;
            SPTPlayerTrack *stillPrepared = SGAutoDJPlayerPreparedIncomingTrack();
            NSString *preparedURI = SGURIString(stillPrepared.URI);
            NSString *preparedUID = artworkTrackUID(stillPrepared);
            NSString *playingURI = SGURIString(SGPlayerState().track.URI);
            NSString *playingUID = artworkTrackUID(SGPlayerState().track);
            NSURL *currentURL = nil;
            NSString *currentKey = pictureOf(SGPlayerState().track, &currentURL);
            BOOL prepared = stillPrepared && [preparedURI isEqualToString:sg_nextArtworkURI] &&
                [preparedUID isEqualToString:sg_nextArtworkUID];
            BOOL promoted = [playingURI isEqualToString:sg_nextArtworkURI] &&
                [playingUID isEqualToString:sg_nextArtworkUID] && [currentKey isEqualToString:key];
            if (!prepared && !promoted) return;
            if (!fetched || error) {
                artworkLog(@"prefetch %@ failed (%ld, %@)", key, (long)status, error.localizedDescription);
                return;
            }
            NSString *targetURI = [sg_nextArtworkURI copy];
            cacheExactArtwork(key, fetched);
            if (promoted) publish(fetched, key, SGRArtworkQualityExact);
            else postPreparedArtwork(targetURI, fetched);
        });
    }];
    sg_nextArtworkFetch = task;
    [task resume];
}

// A local file whose metadata names no picture: its own cover, found where Spotify shows it elsewhere
// (Shared/LocalFiles/LocalCover.m), as the picture the track names, so a screen's placeholder never
// replaces it. A cover picked in Edit info is named by the metadata and never gets here. NO when there
// is none to publish.
static BOOL publishLocalCover(void) {
    if (![sg_wantedKey hasPrefix:@"track:"]) return NO;
    UIImage *cover = SGLocalFileFallbackCover(SGPlayerState().track);
    if (!cover) return NO;
    if (cover != sg_artwork) publish(cover, sg_wantedKey, SGRArtworkQualityExact);
    return YES;
}

// Brings the playing track's picture up to date with the player's state, and fetches a picture newly
// wanted. Called on every state report and before any view read is believed, whichever comes first.
static void followPlayer(void) {
    SPTPlayerTrack *track = SGPlayerState().track;
    NSString *uri = SGURIString(track.URI);
    if (!uri) return;
    // The same track is looked at again only while its metadata has named no picture yet.
    if ([uri isEqualToString:sg_wantedURI] && ![sg_wantedKey hasPrefix:@"track:"]) return;
    sg_wantedURI = uri;
    NSURL *url = nil;
    // A track whose metadata names no picture is its own key: only the screens can show it then.
    NSString *key = pictureOf(track, &url) ?: [@"track:" stringByAppendingString:uri];
    if ([key isEqualToString:sg_wantedKey]) {
        // Consecutive tracks can share one album image. The already verified bitmap is still right,
        // but its publication must be rebound to this track so the player can hand it off atomically.
        if ([key isEqualToString:sg_artworkKey] && sg_artworkQuality == SGRArtworkQualityExact &&
            ![sg_artworkURI isEqualToString:uri]) publish(sg_artwork, key, SGRArtworkQualityExact);
        else if (url && ![sg_fetchKey isEqualToString:key]) fetchPicture(key, url, 0);
        return;
    }
    sg_wantedKey = key;
    [sg_fetch cancel];
    sg_fetch = nil;
    sg_fetchKey = nil;
    if ([key isEqualToString:sg_artworkKey] && sg_artworkQuality == SGRArtworkQualityExact) return;
    UIImage *cached = sg_exactArtworkCache[key];
    if (cached) {
        publish(cached, key, SGRArtworkQualityExact);
        return;
    }
    if (url) fetchPicture(key, url, 0);
    else publishLocalCover();
}

void SGRSetNowPlayingArtwork(UIImage *image, NSString *trackURI, SGRArtworkQuality quality) {
    if (!image || !trackURI) return;
    followPlayer();
    // Read for a track that is no longer playing.
    if (![trackURI isEqualToString:sg_wantedURI]) return;
    NSString *key = sg_wantedKey;
    NSString *publishedAs = [sg_published objectForKey:image];
    // The screen still shows a picture published for another one.
    if (publishedAs && ![publishedAs isEqualToString:key]) {
        artworkLog(@"%@ still on screen while %@ is wanted, not believed", publishedAs, key);
        return;
    }
    if ([key isEqualToString:sg_artworkKey] && (image == sg_artwork || quality < sg_artworkQuality)) return;
    publish(image, key, MIN(quality, SGRArtworkQualityHigh));
}

UIImage *SGRNowPlayingArtwork(NSString **trackURI, NSString **identity) {
    if (trackURI) *trackURI = sg_artworkURI;
    // A fetched picture is known for what it is; one read off a screen is only what it looked like then,
    // so each of those is a picture of its own and a field redraws it.
    if (identity) {
        *identity = !sg_artwork ? nil : sg_artworkQuality == SGRArtworkQualityExact
            ? [sg_artworkKey stringByAppendingString:@"#exact"]
            : [NSString stringWithFormat:@"%@#%lu", sg_artworkKey, (unsigned long)sg_artworkSerial];
    }
    return sg_artwork;
}

UIImage *SGRVerifiedArtworkForTrack(NSString *trackURI) {
    if (!trackURI.length || ![trackURI isEqualToString:sg_artworkURI] ||
        sg_artworkQuality != SGRArtworkQualityExact) return nil;
    return sg_artwork;
}

// The player's reports, in the order they come.
@interface SGRArtworkFollower : NSObject <SGPlayerStateObserver>
@end

@implementation SGRArtworkFollower
- (void)playerStateDidChange:(SPTPlayerState *)state {
    followPlayer();
}
@end

static SGRArtworkFollower *sg_follower;

static char kBarCardKey, kBarImageKey;
static __weak UIView *sg_barView;

static void publishBarArtwork(void) {
    followPlayer();
    if (publishLocalCover()) return;
    UIView *card = SGRFindByIdentifier(sg_barView, @"SPTNowPlayingBar", &kBarCardKey);
    UIView *holder = SGRFindByIdentifier(card, @"Encore.ImageView", &kBarImageKey);
    UIImageView *cover = nil;
    for (UIView *sub in holder.subviews) {
        if ([sub isKindOfClass:UIImageView.class]) cover = (UIImageView *)sub;
    }
    UIImage *image = cover.image;
    NSString *uri = SGURIString(SGPlayerState().track.URI);
    if (!image || !uri) return;
    SGRSetNowPlayingArtwork(image, uri, SGRArtworkQualityLow);
}

// The bar sets its picture when the image has loaded, which lays nothing out, so a track change looks
// again a few times while the picture comes in. One that loads later still is the fetch's to bring.
@interface SGRBarArtworkWatcher : NSObject <SGPlayerStateObserver>
@end

@implementation SGRBarArtworkWatcher {
    NSString *_track;
}

- (void)playerStateDidChange:(SPTPlayerState *)state {
    NSString *track = SGURIString(state.track.URI);
    if (!track || [track isEqualToString:_track]) return;
    _track = track;
    for (NSNumber *delay in @[@0, @0.3, @1, @2.5]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ publishBarArtwork(); });
    }
}

@end

static SGRBarArtworkWatcher *sg_barWatcher;

%group SGRBarArtworkHooks
%hook _TtC18NowPlaying_BarImpl27NowPlayingBarViewController
- (void)viewDidLayoutSubviews {
    %orig;
    sg_barView = ((UIViewController *)self).viewIfLoaded;
    publishBarArtwork();
}
%end
%end

#pragma mark - the player's open and close

BOOL SGRPlayerIsTransitioning(void) {
    return SGPlayerTransitionEnds() > 0;
}

@interface SGRTransitionObservation : NSObject
@property (nonatomic, strong) NSArray *tokens;
@end

@implementation SGRTransitionObservation
- (void)dealloc {
    for (id token in self.tokens) [NSNotificationCenter.defaultCenter removeObserver:token];
}
@end

static char kTransitionKey;

NSNotificationName const SGRCoveringWindowDidChangeNotification = @"SGRCoveringWindowDidChange";
static __weak UIWindow *sg_coveringWindow;

void SGRSetCoveringWindow(UIWindow *window) {
    if (window == sg_coveringWindow) return;
    sg_coveringWindow = window;
    [NSNotificationCenter.defaultCenter postNotificationName:SGRCoveringWindowDidChangeNotification object:nil];
}

BOOL SGRCoveredByWindow(UIView *view) {
    UIWindow *covering = sg_coveringWindow;
    return covering && view.window && view.window != covering;
}

void SGRObservePlayerTransition(id owner, void (^began)(id owner), void (^ended)(id owner)) {
    if (!owner) return;
    __weak id weakOwner = owner;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    NSMutableArray *tokens = [NSMutableArray array];
    if (began) {
        [tokens addObject:[center addObserverForName:SGPlayerTransitionNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            id strongOwner = weakOwner;
            if (strongOwner) began(strongOwner);
        }]];
    }
    if (ended) {
        [tokens addObject:[center addObserverForName:SGPlayerTransitionEndedNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            id strongOwner = weakOwner;
            if (strongOwner) ended(strongOwner);
        }]];
    }
    SGRTransitionObservation *observation = [SGRTransitionObservation new];
    observation.tokens = tokens;
    NSMutableArray *kept = objc_getAssociatedObject(owner, &kTransitionKey);
    if (!kept) {
        kept = [NSMutableArray array];
        objc_setAssociatedObject(owner, &kTransitionKey, kept, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [kept addObject:observation];
}

%ctor {
    if (!SGRedesignedUI()) return;
    // By pointer: two images of one picture are still two reads.
    sg_published = [[NSMapTable alloc] initWithKeyOptions:NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality
                                             valueOptions:NSPointerFunctionsStrongMemory capacity:16];
    // Ahead of the watchers, so the picture a track wants is known before any screen is read for it.
    sg_follower = [SGRArtworkFollower new];
    SGAddPlayerStateObserver(sg_follower);
    sg_barWatcher = [SGRBarArtworkWatcher new];
    SGAddPlayerStateObserver(sg_barWatcher);
    // A cover picked or removed for the local file playing changes the picture with no new track, so the
    // track is looked at again. Posted on the main thread.
    [NSNotificationCenter.defaultCenter addObserverForName:SGLocalFileEditsDidChangeNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *note) {
        if (![note.object isEqual:sg_wantedURI]) return;
        sg_wantedURI = nil;
        followPlayer();
    }];
    %init(SGRBarArtworkHooks);
    SGRequireClasses(@[@"_TtC18NowPlaying_BarImpl27NowPlayingBarViewController"]);
}
