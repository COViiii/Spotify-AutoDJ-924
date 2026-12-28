#pragma once
#include <stddef.h>
#include <string.h>

// Syntax only, not permission to publish. Exact occurrence, native queue,
// mode, source-duration, control and deadline proofs are independently required.
// The seed track URI need not equal the currently playing recommendation after
// natural promotion. That equality is enforced ONLY at the initial Play boundary.
typedef enum {
    SGAutoDJContextUnsupported = 0,
    SGAutoDJContextAlbum,
    SGAutoDJContextTrack,
    SGAutoDJContextPlaylist,
    SGAutoDJContextArtist,
    SGAutoDJContextCollection,
    SGAutoDJContextStation,
    SGAutoDJContextTrackList,
    SGAutoDJContextVitrineDJ   // local set, never a catalogue or an initial Play preparation
} SGAutoDJContextKind;

static inline int SGAutoDJContextNeedsOrderedCatalogueRows(SGAutoDJContextKind kind) {
    return kind == SGAutoDJContextPlaylist || kind == SGAutoDJContextArtist ||
        kind == SGAutoDJContextCollection || kind == SGAutoDJContextStation || kind == SGAutoDJContextTrackList;
}

static inline int SGAutoDJContextIsCatalogue(SGAutoDJContextKind kind) {
    return kind == SGAutoDJContextAlbum || SGAutoDJContextNeedsOrderedCatalogueRows(kind);
}

static const char SGAutoDJArtistListPrefix[] = "spotify:list:popular-release-segments-main-roles:artist_";

static inline int SGAutoDJContextTextEquals(const char *bytes, size_t length, const char *literal) {
    return length == strlen(literal) && !memcmp(bytes, literal, length);
}

static inline int SGAutoDJConsumeContextPrefix(const char **bytes, size_t *length, const char *prefix) {
    const size_t count = strlen(prefix);
    if (*length < count || memcmp(*bytes, prefix, count)) return 0;
    *bytes += count;
    *length -= count;
    return 1;
}

static inline int SGAutoDJContextAlphanumeric(char c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9');
}

static inline int SGAutoDJContextID(const char *bytes, size_t length) {
    if (length != 22) return 0;
    for (size_t i = 0; i < length; ++i)
        if (!SGAutoDJContextAlphanumeric(bytes[i])) return 0;
    return 1;
}

static inline int SGAutoDJContextHex(char c) {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

static inline int SGAutoDJContextUUID(const char *bytes, size_t length) {
    if (!bytes || length != 36) return 0;
    for (size_t i = 0; i < length; ++i) {
        int dash = i == 8 || i == 13 || i == 18 || i == 23;
        if (dash ? bytes[i] != '-' : !SGAutoDJContextHex(bytes[i])) return 0;
    }
    return 1;
}

// Usernames and genre names are URI components. Keep their exact wire spelling.
static inline int SGAutoDJContextComponent(const char *bytes, size_t length) {
    if (!length || length > 255) return 0;
    for (size_t i = 0; i < length; ++i) {
        char c = bytes[i];
        if (SGAutoDJContextAlphanumeric(c) || c == '-' || c == '.' || c == '_' || c == '~' || c == '+') continue;
        if (c != '%' || i + 2 >= length || !SGAutoDJContextHex(bytes[i+1]) || !SGAutoDJContextHex(bytes[i+2])) return 0;
        i += 2;
    }
    return 1;
}

static inline SGAutoDJContextKind SGAutoDJContextKindBytes(const char *bytes, size_t length) {
    if (!bytes || length > 512) return SGAutoDJContextUnsupported;
    if (SGAutoDJConsumeContextPrefix(&bytes, &length, SGAutoDJArtistListPrefix))
        return SGAutoDJContextID(bytes, length) ? SGAutoDJContextArtist : SGAutoDJContextUnsupported;
    if (!SGAutoDJConsumeContextPrefix(&bytes, &length, "spotify:")) return SGAutoDJContextUnsupported;

    if (SGAutoDJConsumeContextPrefix(&bytes, &length, "internal:vitrine-dj:"))
        return SGAutoDJContextUUID(bytes, length) ? SGAutoDJContextVitrineDJ : SGAutoDJContextUnsupported;
    const int station = SGAutoDJConsumeContextPrefix(&bytes, &length, "station:");
    SGAutoDJContextKind kind = SGAutoDJContextUnsupported;
    if (SGAutoDJConsumeContextPrefix(&bytes, &length, "album:")) kind = SGAutoDJContextAlbum;
    else if (SGAutoDJConsumeContextPrefix(&bytes, &length, "track:")) kind = SGAutoDJContextTrack;
    else if (SGAutoDJConsumeContextPrefix(&bytes, &length, "playlist:")) kind = SGAutoDJContextPlaylist;
    else if (SGAutoDJConsumeContextPrefix(&bytes, &length, "artist:")) {
        kind = SGAutoDJContextArtist;
        if (!station && length > 22 && SGAutoDJContextTextEquals(bytes+22, length-22, ":top:tracks")) length = 22;
    } else if (station && SGAutoDJConsumeContextPrefix(&bytes, &length, "genre:")) {
        return SGAutoDJContextComponent(bytes, length) ? SGAutoDJContextStation : SGAutoDJContextUnsupported;
    } else if (!station && (SGAutoDJContextTextEquals(bytes, length, "collection:tracks") ||
                            SGAutoDJContextTextEquals(bytes, length, "collection:songs"))) {
        return SGAutoDJContextCollection;
    } else if (!station && SGAutoDJConsumeContextPrefix(&bytes, &length, "dailymix:")) {
        return SGAutoDJContextComponent(bytes, length) ? SGAutoDJContextTrackList : SGAutoDJContextUnsupported;
    } else if (!station && SGAutoDJContextTextEquals(bytes, length, "recently-played")) {
        return SGAutoDJContextTrackList;
    } else if (!station && SGAutoDJConsumeContextPrefix(&bytes, &length, "list:")) {
        if (SGAutoDJContextTextEquals(bytes, length, "play-history:v1") ||
            SGAutoDJContextTextEquals(bytes, length, "recent-searches:default") ||
            SGAutoDJContextTextEquals(bytes, length, "recents:page") ||
            SGAutoDJContextTextEquals(bytes, length, "offline-playable:all")) return SGAutoDJContextTrackList;
        if (SGAutoDJConsumeContextPrefix(&bytes, &length, "liked-songs-artist:")) {
            SGAutoDJConsumeContextPrefix(&bytes, &length, "artist_");
            kind = SGAutoDJContextCollection;
        }
    } else if (SGAutoDJConsumeContextPrefix(&bytes, &length, "user:")) {
        const char *separator = (const char *)memchr(bytes, ':', length);
        if (!separator || !SGAutoDJContextComponent(bytes, (size_t)(separator-bytes))) return SGAutoDJContextUnsupported;
        length -= (size_t)(separator+1-bytes);
        bytes = separator+1;
        if (SGAutoDJConsumeContextPrefix(&bytes, &length, "playlist:")) kind = SGAutoDJContextPlaylist;
        else if (!station && SGAutoDJContextTextEquals(bytes, length, "top:tracks")) return SGAutoDJContextTrackList;
        else if (!station && SGAutoDJContextTextEquals(bytes, length, "collection")) return SGAutoDJContextCollection;
        else if (!station && SGAutoDJConsumeContextPrefix(&bytes, &length, "collection:artist:")) kind = SGAutoDJContextCollection;
    }
    if (kind == SGAutoDJContextUnsupported || !SGAutoDJContextID(bytes, length)) return SGAutoDJContextUnsupported;
    return station ? SGAutoDJContextStation : kind;
}

#ifdef __OBJC__
#import <Foundation/Foundation.h>
static inline SGAutoDJContextKind SGAutoDJContextKindForURI(id value) {
    if (![value isKindOfClass:NSString.class]) return SGAutoDJContextUnsupported;
    NSData *utf8 = [value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
    return SGAutoDJContextKindBytes((const char *)utf8.bytes, utf8.length);
}
// The DJ stamps a fresh occurrence UUID after its session address. A listener
// insertion or a row carried over from another session has no such authority.
static inline BOOL SGAutoDJVitrineOccurrence(NSString *context, NSString *uid) {
    if (SGAutoDJContextKindForURI(context) != SGAutoDJContextVitrineDJ ||
        ![uid isKindOfClass:NSString.class] || uid.length != context.length + 37 ||
        ![uid hasPrefix:context] || [uid characterAtIndex:context.length] != ':') return NO;
    NSData *suffix = [[uid substringFromIndex:context.length + 1] dataUsingEncoding:NSUTF8StringEncoding];
    return SGAutoDJContextUUID((const char *)suffix.bytes, suffix.length);
}

static inline NSString *SGAutoDJArtistIDForContextURI(NSString *uri) {
    if (SGAutoDJContextKindForURI(uri) != SGAutoDJContextArtist) return nil;
    NSUInteger start = [uri hasPrefix:@"spotify:artist:"] ? 15 : sizeof(SGAutoDJArtistListPrefix)-1;
    return [uri substringWithRange:NSMakeRange(start, 22)];
}

// Only use artist aliases for a queue row's declared origin. The session,
// occurrence, playback and receipt still bind to their original full URIs.
static inline BOOL SGAutoDJRowOriginMatchesContext(NSString *rowOrigin, NSString *contextURI) {
    if (![rowOrigin isKindOfClass:NSString.class] || ![contextURI isKindOfClass:NSString.class] ||
        !rowOrigin.length || !contextURI.length) return NO;
    if ([rowOrigin isEqualToString:contextURI]) return YES;
    NSString *artist = SGAutoDJArtistIDForContextURI(contextURI);
    return artist && [artist isEqualToString:SGAutoDJArtistIDForContextURI(rowOrigin)];
}

static inline BOOL SGAutoDJAutoplayStationMatchesContext(NSString *stationURI, NSString *contextURI) {
    NSString *stationPrefix = @"spotify:station:";
    if (![stationURI isKindOfClass:NSString.class] || ![stationURI hasPrefix:stationPrefix] ||
        ![contextURI isKindOfClass:NSString.class] || ![contextURI hasPrefix:@"spotify:"]) return NO;
    if ([contextURI hasPrefix:stationPrefix]) return [stationURI isEqualToString:contextURI];
    NSString *seed = [@"spotify:" stringByAppendingString:[stationURI substringFromIndex:stationPrefix.length]];
    return SGAutoDJRowOriginMatchesContext(seed, contextURI);
}
#endif
