#import <Foundation/Foundation.h>

#define SGAutoDJForceGaplessKey @"spotifyglass.autodj.forceGaplessAlbum"

static inline BOOL SGAutoDJGaplessMarker(id value) {
    return [value isEqual:@YES] || [value isEqual:@"1"] || [value isEqual:@"true"];
}

// A global gapless preference says nothing about the producer's intended
// transition. Require an album context and the native track metadata marker.
static inline BOOL SGAutoDJKeepGaplessPair(NSString *context, NSString *outProvider,
                                            NSString *inProvider, NSDictionary *outgoing,
                                            NSDictionary *incoming, BOOL shuffled, BOOL force) {
    if (force || shuffled || ![context hasPrefix:@"spotify:album:"] ||
        ![outProvider isEqual:@"context"] || ![inProvider isEqual:@"context"]) return NO;
    for (NSDictionary *metadata in @[outgoing ?: @{}, incoming ?: @{}]) {
        NSString *album=metadata[@"album_uri"];
        if (album && ![album isEqual:context]) return NO;
    }
    return SGAutoDJGaplessMarker(outgoing[@"audio.fade_gapless"]) ||
           SGAutoDJGaplessMarker(incoming[@"audio.fade_gapless"]);
}
