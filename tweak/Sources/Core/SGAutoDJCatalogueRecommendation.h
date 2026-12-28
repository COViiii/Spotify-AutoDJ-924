#pragma once
#import "SGAutoDJContextPolicy.h"

static inline BOOL SGAutoDJRecommendationOriginMatchesSource(NSString *origin, NSString *context) {
    return SGAutoDJAutoplayStationMatchesContext(origin, context) ||
           (SGAutoDJContextIsCatalogue(SGAutoDJContextKindForURI(context)) &&
            SGAutoDJRowOriginMatchesContext(origin, context));
}

// The caller verifies the autoplay provider, marker and exact adjacent occurrences.
// Spotify can keep the album URI on NEXT or switch to a seeded station.
static inline BOOL SGAutoDJCatalogueRecommendationMatches(NSString *context, NSString *currentTrack,
                                                          NSString *currentOrigin, NSString *nextOrigin) {
    if (!SGAutoDJContextIsCatalogue(SGAutoDJContextKindForURI(context)) ||
        SGAutoDJContextKindForURI(currentTrack) != SGAutoDJContextTrack ||
        !SGAutoDJRowOriginMatchesContext(currentOrigin, context)) return NO;
    return SGAutoDJRecommendationOriginMatchesSource(nextOrigin, context) ||
           SGAutoDJAutoplayStationMatchesContext(nextOrigin, currentTrack);
}

// A track-seeded station may outlive the final catalogue track that started it.
// seedTrack, when present, comes from that verified catalogue occurrence in the queue.
static inline BOOL SGAutoDJRecommendationContinuationMatches(NSString *context, NSString *currentOrigin,
                                                             NSString *nextOrigin, NSString *seedTrack) {
    if (!SGAutoDJContextIsCatalogue(SGAutoDJContextKindForURI(context))) return NO;
    BOOL verifiedSeed = SGAutoDJContextKindForURI(seedTrack) == SGAutoDJContextTrack;
    BOOL currentMatches = SGAutoDJRecommendationOriginMatchesSource(currentOrigin, context) ||
        (verifiedSeed && SGAutoDJAutoplayStationMatchesContext(currentOrigin, seedTrack));
    BOOL nextMatches = SGAutoDJRecommendationOriginMatchesSource(nextOrigin, context) ||
        (verifiedSeed && SGAutoDJAutoplayStationMatchesContext(nextOrigin, seedTrack));
    return currentMatches && nextMatches;
}

// Carry the two verified station origins through the final context replay.
// A track request has no station payload. Albums and playlists require the
// matching pair of origins from the ordered queue and the held provider rows.
static inline BOOL SGAutoDJReplayOriginMatches(NSString *context, NSDictionary *station) {
    if (!station) return SGAutoDJContextKindForURI(context)==SGAutoDJContextTrack;
    if (![station isKindOfClass:NSDictionary.class] || ![station[@"current"] isKindOfClass:NSString.class] ||
        ![station[@"next"] isKindOfClass:NSString.class] ||
        (station[@"seed"] && SGAutoDJContextKindForURI(station[@"seed"])!=SGAutoDJContextTrack) ||
        station.count!=(station[@"seed"] ? 3u : 2u)) return NO;
    return SGAutoDJRecommendationContinuationMatches(context,station[@"current"],station[@"next"],station[@"seed"]);
}
