#import <Foundation/Foundation.h>
// Pure bounded TRACK_V4=10 Fetch response codec. Returns requested URI -> exact
// positive catalogue milliseconds, or nil with error for unresolved/malformed/
// ambiguous or mismatched Track GIDs. This is a catalogue source bound, never an effective
// playback duration, native trim transform, or permission to extend an endpoint.
// Caller owns session/context/current+next UID binding and stale-reply rejection;
// this metadata API identifies catalogue URIs/GIDs only, not playback occurrences.
// Input requires one or two normal Spotify track URIs; equal URIs deduplicate.
// Every requested URI must resolve once, cacheValid/status200/nonempty, exact
// Any Track identity and one present sint32 duration7. Track gid1 must match
// the requested URI. canonical_uri36 must be a valid track URI and can name
// a different canonical release. Duration stays bound to the requested GID.
// Alternatives13 are refused; unknown unrelated fields remain opaque/skippable.
FOUNDATION_EXPORT NSDictionary<NSString *,NSNumber *> *SGAutoDJTrackDurationDecode(
    NSData *response, NSArray<NSString *> *requestedURIs, NSString **error);


// Pure LocalBatchedEntityRequest: exact current/next TRACK_V4=10 URI pair.
// Equal URIs deduplicate. No transport, diagnostic gate, or metadata writes.
FOUNDATION_EXPORT NSData *SGAutoDJTrackDurationRequest(NSArray<NSString *> *requestedURIs);
