#import "SGAutoplayContext.h"
#import "Core/SGAutoDJContextPolicy.h"
#import "Shared/AdBlock/Protobuf.h"

BOOL SGCoviTrackURI(NSString *uri) {
    return SGAutoDJContextKindForURI(uri) == SGAutoDJContextTrack;
}

BOOL SGCoviMusicContext(NSString *uri) {
    switch (SGAutoDJContextKindForURI(uri)) {
        case SGAutoDJContextTrack:
        case SGAutoDJContextAlbum:
        case SGAutoDJContextPlaylist:
        case SGAutoDJContextArtist:
        case SGAutoDJContextCollection:
        case SGAutoDJContextTrackList:
            return YES;
        default:
            return NO;
    }
}

// AutoplayContextRequest uses field 1 for context_uri, 2 for recent_track_uri.
// Limit the history to this playback context. No search text or local paths.
NSData *SGCoviAutoplayBody(NSString *context, NSString *current, NSArray<NSString *> *previous) {
    if (!SGCoviMusicContext(context) || !SGCoviTrackURI(current)) return nil;
    NSMutableArray *fields = [NSMutableArray arrayWithObject:SGPBString(1, context)];
    NSUInteger n = MIN(previous.count, (NSUInteger)15);
    while (n) {
        NSString *uri = previous[--n];
        if (SGCoviTrackURI(uri) && ![uri isEqual:current]) [fields addObject:SGPBString(2, uri)];
    }
    [fields addObject:SGPBString(2, current)];
    return SGPBSerialize(fields);
}

static BOOL flag(id value) {
    return [value respondsToSelector:@selector(boolValue)] && [value boolValue];
}

NSArray<NSString *> *SGCoviAutoplaySongs(id json, NSSet<NSString *> *exclude) {
    id pages = [json isKindOfClass:NSDictionary.class] ? json[@"pages"] : nil;
    if (![pages isKindOfClass:NSArray.class] || [pages count] > 100) return @[];
    NSMutableOrderedSet *candidates = [NSMutableOrderedSet orderedSet];
    for (id page in pages) {
        id tracks = [page isKindOfClass:NSDictionary.class] ? page[@"tracks"] : nil;
        if (![tracks isKindOfClass:NSArray.class] || [tracks count] > 5000) continue;
        for (id row in tracks) {
            if (![row isKindOfClass:NSDictionary.class]) continue;
            NSString *song = row[@"uri"];
            if (!SGCoviTrackURI(song) || [exclude containsObject:song]) continue;
            id metadata = row[@"metadata"];
            if (metadata && ![metadata isKindOfClass:NSDictionary.class]) continue;
            if (flag(metadata[@"hidden"]) || flag(metadata[@"is_unavailable"]) || flag(metadata[@"is_blocked"]) ||
                flag(metadata[@"is_ad"]) || flag(row[@"hidden"]) ||
                (metadata[@"is_playable"] && !flag(metadata[@"is_playable"])) ||
                (row[@"is_playable"] && !flag(row[@"is_playable"]))) continue;
            [candidates addObject:song];
            if (candidates.count == 50) return candidates.array;
        }
    }
    return candidates.array;
}

NSArray<NSString *> *SGCoviAutoplayArtists(id json, NSString *song) {
    id pages = [json isKindOfClass:NSDictionary.class] ? json[@"pages"] : nil;
    if (![pages isKindOfClass:NSArray.class] || [pages count] > 100) return @[];
    for (id page in pages) {
        id tracks = [page isKindOfClass:NSDictionary.class] ? page[@"tracks"] : nil;
        if (![tracks isKindOfClass:NSArray.class] || [tracks count] > 5000) continue;
        for (id row in tracks) {
            if (![row isKindOfClass:NSDictionary.class] || ![row[@"uri"] isEqual:song]) continue;
            NSDictionary *metadata = row[@"metadata"];
            if (![metadata isKindOfClass:NSDictionary.class]) return @[];
            NSMutableArray *artists = [NSMutableArray array];
            for (NSUInteger i = 0; i < 16; i++) {
                NSString *key = i ? [NSString stringWithFormat:@"artist_uri:%lu", (unsigned long)i] : @"artist_uri";
                NSString *artist = metadata[key];
                if (SGAutoDJContextKindForURI(artist) != SGAutoDJContextArtist) break;
                [artists addObject:artist];
            }
            return artists;
        }
    }
    return @[];
}
