// The lyrics display, the vocal processor and calibration all read the same route.
// Cache the three keys together, so a frame never has to query the audio session.
#import <AVFoundation/AVFoundation.h>
#import <CommonCrypto/CommonDigest.h>
#import <os/lock.h>
#import <stdatomic.h>
#import "Core/SGPrefs.h"
#import "SGAirPlayCalibration.h"

typedef NS_ENUM(NSUInteger, SGRouteKey) { SGProfile, SGDelay, SGEnabledKey };
static os_unfair_lock routeLock = OS_UNFAIR_LOCK_INIT;
static NSArray<NSString *> *routeKeys;
static _Atomic BOOL onAirPlay;

static void readRoute(void) {
    NSMutableArray *identities = [NSMutableArray array], *names = [NSMutableArray array];
    BOOL airplay = NO;
    for (AVAudioSessionPortDescription *port in AVAudioSession.sharedInstance.currentRoute.outputs) {
        airplay |= [port.portType isEqual:AVAudioSessionPortAirPlay];
        [identities addObject:[NSString stringWithFormat:@"%@:%@", port.portType, port.UID.length ? port.UID : port.portName]];
        if (port.portName.length) [names addObject:port.portName];
    }
    NSArray<NSString *> *keys = nil;
    if (airplay) {
        // The sorted output set distinguishes speakers and multi-speaker groups.
        NSData *data = [[[identities sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@"|"] dataUsingEncoding:NSUTF8StringEncoding];
        unsigned char digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
        NSMutableString *key = [NSMutableString stringWithString:@"spotifyglass.sing.airplay."];
        for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; ++i) [key appendFormat:@"%02x", digest[i]];
        keys = @[[key copy], [key stringByAppendingString:@".delay"], [key stringByAppendingString:@".enabled"]];
        NSString *nameKey = [key stringByAppendingString:@".name"];
        NSString *name = [names componentsJoinedByString:@", "];
        // Defaults observers read the lyrics delay synchronously. Never write inside
        // the dispatch_once that starts the route watcher or they can re-enter it.
        dispatch_async(dispatch_get_main_queue(), ^{
            if (name.length && ![SGString(nameKey) isEqual:name]) {
                [NSUserDefaults.standardUserDefaults setObject:name forKey:nameKey];
                SGPrefsChanged();
            }
        });
    }
    os_unfair_lock_lock(&routeLock);
    routeKeys = keys;
    onAirPlay = airplay;
    os_unfair_lock_unlock(&routeLock);
}

static NSString *routeKey(SGRouteKey field) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:AVAudioSessionRouteChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            dispatch_async(dispatch_get_main_queue(), ^{ readRoute(); });
        }];
        readRoute();
    });
    if (!onAirPlay) return nil;
    os_unfair_lock_lock(&routeLock);
    NSString *key = routeKeys[field];
    os_unfair_lock_unlock(&routeLock);
    return key;
}

NSString *SGAirPlayProfileKey(void) {
    return routeKey(SGProfile);
}

NSInteger SGAirPlayLyricsDelay(void) {
    NSString *key = routeKey(SGDelay);
    if (!key) return 0;
    NSInteger ms = SGInt(key, 0);
    return MAX(0, MIN(10000, ms));
}

BOOL SGAirPlayKaraokeAllowed(void) {
    NSString *key = routeKey(SGEnabledKey);
    return key && SGFlag(key, NO);
}
