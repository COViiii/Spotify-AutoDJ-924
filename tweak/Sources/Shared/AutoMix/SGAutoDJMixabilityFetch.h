#import <Foundation/Foundation.h>
// Pure Spotify9.1.90 MetadataService.Fetch wire codec. No transport or policy writes.
typedef NS_ENUM(NSInteger, SGAutoDJMixabilityReadiness) {
    SGAutoDJMixabilityMalformed = -1,
    SGAutoDJMixabilityUnknown = 0,
    SGAutoDJMixabilityUnavailable = 1,
    SGAutoDJMixabilityReady = 2,
};
FOUNDATION_EXPORT NSData *SGAutoDJMixabilityFetchRequest(NSArray<NSString *> *uris, NSString **error);
// Diagnostic envelope summary; payload values are not exposed here.
FOUNDATION_EXPORT NSDictionary *SGAutoDJMixabilityFetchInspect(NSData *response, NSArray<NSString *> *uris, NSString **error);
// Both requested track occurrences must have resolved, typed, true Mixability.
// Equal URIs share one verified entity result.
// A resolved false remains unavailable even when the other track is unknown.
FOUNDATION_EXPORT SGAutoDJMixabilityReadiness SGAutoDJMixabilityFetchReadiness(NSData *response, NSArray<NSString *> *uris, NSString **error);
