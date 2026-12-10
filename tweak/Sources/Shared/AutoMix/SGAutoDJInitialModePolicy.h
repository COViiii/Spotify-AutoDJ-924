#import <Foundation/Foundation.h>
#include <stdint.h>

typedef NS_ENUM(NSUInteger, SGAutoDJInitialPlaySelection) {
    SGAutoDJInitialPlayDefaultTrack = 0, // No skipTo object; track context only.
    SGAutoDJInitialPlayExplicitTrack = 1, // Only trackUri is set.
    SGAutoDJInitialPlayUnresolved = 2,
    SGAutoDJInitialPlayDefaultContext = 3, // Spotify selects the first item.
    SGAutoDJInitialPlayCatalogueRow = 4 // Spotify resolves the original row URI, UID, or index.
};

// Classify an existing Spotify skipTo. Leave its page, UID, index and URI untouched.
SGAutoDJInitialPlaySelection SGAutoDJInitialModeRowSelection(NSString *contextURI, NSString *trackURI,
    NSString *trackUID, NSNumber *trackIndex, id pageURL, NSNumber *pageIndex);

// A missing context metadata map is the native empty-map representation. A
// present non-dictionary (including NSNull), non-string value or over-budget map
// is invalid, never silently converted to absence. No mutation of caller data.
NSDictionary *SGAutoDJInitialModeNormalizedMetadata(id raw);

// Conditional owned-field restoration only. The caller must independently bind
// the session/context, OFF and completed track/native cleanup. Nil rejects an
// invalid map/baseline, foreign owner or externally changed mode. Other fields
// are preserved; this does not authorize replay of any full context or pages.
NSDictionary *SGAutoDJInitialModeRestorationMetadata(NSDictionary *metadata,
    NSString *owner, NSDictionary *tracksBaseline);

// Prepare the owned initial Play metadata. Each provider admission flag is
// written only when absent. The returned per-key baseline records presence and
// exact value; callers bind it to their existing owner/session lifecycle.
NSDictionary *SGAutoDJInitialModePreparedMetadata(NSDictionary *metadata,
    NSString *owner, NSDictionary **tracksBaseline, NSDictionary **providerFlagsBaseline);

// Same conditional restore as above, plus the queue/autoplay admission flags.
// Missing or malformed per-key baseline entries reject the operation.
NSDictionary *SGAutoDJInitialModeRestorationMetadataWithProviderFlags(
    NSDictionary *metadata, NSString *owner, NSDictionary *tracksBaseline,
    NSDictionary *providerFlagsBaseline);

// Whether an echo confirms a foreign value was preserved for an originally
// absent provider flag. A correctly removed flag is not relinquishment.
// A later, same-session state echo must match all owned metadata changes.
BOOL SGAutoDJInitialModeRestorationEchoMatches(NSDictionary *echo, NSDictionary *target);

BOOL SGAutoDJInitialModeProviderFlagsRelinquished(NSDictionary *echo,
    NSDictionary *restorationTarget, NSDictionary *providerFlagsBaseline);

// Immutable evidence that the live playback snapshot still belongs to the
// exact initial-mode owner/session/context and current occurrence. This grants
// no mutation authority; controlRevision must be the snapshot's stable epoch.
NSDictionary *SGAutoDJInitialModeInheritedQueueContextOwnershipProof(
    id owner, id ownedSessionID, id ownedContextURI,
    id liveSessionID, id liveContextURI, id playbackID, id currentURI, id currentUID,
    id liveContextMetadata, uint64_t controlRevision);

// No metadata writes here. An absent mode_on_tracks may be prepared; an
// explicit false, unknown, or non-string value is a veto in both Play wrappers.
BOOL SGAutoDJInitialModeMetadataAllowsPreparation(NSDictionary *contextMetadata);

// Track context copies captured at Play contain no proven recommendation
// pages. Any later queue material or source promotion requires a fresh complete
// context bound to that queue before UpdateContext may restore it.
BOOL SGAutoDJInitialModeTrackContextNeedsFreshCopy(NSString *contextURI,
    NSString *currentURI, NSArray *future, NSArray *reverse);

// Admission decision only. A YES does not publish metadata or prove that a
// prior context cleanup has completed.
BOOL SGAutoDJInitialModePolicyAdmits(BOOL smartAutoDJEnabled,
                                    BOOL supportedAndAccountPermits,
                                    NSString *contextURI,
                                    NSString *trackURI,
                                    NSDictionary *contextMetadata,
                                    SGAutoDJInitialPlaySelection selection);
