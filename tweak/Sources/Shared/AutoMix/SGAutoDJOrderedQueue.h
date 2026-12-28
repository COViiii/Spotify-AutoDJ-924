#import <Foundation/Foundation.h>
@protocol SGAutoDJNativeTransport;
// Pure strict GetQueue codec. All raw NEXT rows/maps remain in native order.
// initialSegment:YES marks only the contiguous prefix before the first delimiter;
// later projections cannot authorize targets or replace that prefix's full maps.
// Duplicate full rows must agree within the initial prefix; a UID naming multiple
// URIs anywhere rejects. Supplied current/prefix iteration tags must agree.
// Delimiters/incomplete rows are never skipped. Caller selects ONLY first two
// rows if both initialSegment and complete, distinct, and exact fresh SPTfuture0/1.
// Current/previous maps are validated independently; native consumption may make
// current metadata legitimately differ from a future projection of the same UID.
NSDictionary *SGAutoDJOrderedQueueDecode(NSData *response, NSString *currentURI,
    NSString *currentUID, NSString **error);
// Production Search admission. Only the exact current+NEXT[0] pair from a
// fresh bound receipt can authorize new work. context/context and the narrow
// autoplay/autoplay initial prefix are supported. Unknown providers, cross-
// provider edges and delimiter crossings remain closed in BOTH build variants.
// Autoplay structural admission is not device rendering/cleanup verification.
// Returns allowed/reason and bounded provenance; it never executes an update.
NSDictionary *SGAutoDJOrderedCurrentPairAdmission(NSDictionary *queue,
    NSDictionary *snapshot, double now);
// Read-only entry analysis may also inspect an exact manually queued NEXT[0].
NSDictionary *SGAutoDJOrderedEntryPreviewAdmission(NSDictionary *queue,
    NSDictionary *snapshot, double now);
// Narrow follow-on path for a manual occurrence that was NEXT[0] and is now
// CURRENT. `promotion` must be a caller-held natural NEXT-to-CURRENT proof;
// `provenance` also carries the prior accepted queue witness/snapshot and the
// time its pair admission was made. Missing or inconsistent provenance fails
// closed. It is only a structural admission result: it does not prove that
// CURRENT can be addressed by UpdateContextTrack, authorize SetQueue writes,
// or broaden ordinary current-pair admission.
NSDictionary *SGAutoDJOrderedPromotedManualPairAdmission(NSDictionary *queue,
    NSDictionary *snapshot, double now, NSDictionary *provenance);
// The observed return from a manually queued track to the original Search
// seed. Identifies an adjacent, read-only occurrence by its native iteration.
// This does not authorize edits to the seed or any later repeat.
// Exact album or playlist row after an explicitly queued track at the head.
NSDictionary *SGAutoDJOrderedCatalogueRecommendationRoute(NSDictionary *queue, NSString *contextURI, NSDictionary *nextRow);
BOOL SGAutoDJOrderedManualStationReturn(NSDictionary *queue, NSString *contextURI, NSUInteger stationIndex);
BOOL SGAutoDJOrderedHasTwoExplicitManualRows(NSDictionary *queue, NSString *contextURI);
NSString *SGAutoDJOrderedManualCatalogueReturnIteration(NSDictionary *queue,
    NSString *contextURI, NSUInteger catalogueIndex);
NSString *SGAutoDJOrderedManualSeedReturnIteration(NSDictionary *queue,
    NSString *contextURI, NSUInteger seedIndex);
// Pure conditional wire codec. This does not send SetQueue, establish provider
// authorization, or assert revision atomicity. target keys: role (next/previous),
// rawIndex, uri, uid, expectedMetadata, replacementMetadata. For restoreOwnedFields,
// ownedValues maps every changed key to its exact currently-owned value. futureRecipe
// also requires adjacentURI/adjacentUID naming NEXT[index+1]. If provided,
// adjacentIteration must match that read-only adjacent occurrence.
// A nil envelope emits only the known projection and revision fields; it does
// not supply options/logging. A supplied envelope is treated as opaque except
// for replacing its projections/revision, and is not proof those fields are valid.
typedef NS_ENUM(NSUInteger, SGAutoDJQueueMutationPurpose) {
    SGAutoDJQueuePublishIncomingMode = 1,
    SGAutoDJQueuePublishFutureRecipe = 2,
    SGAutoDJQueueRestoreOwnedFields = 3,
};
NSData *SGAutoDJOrderedQueueMutationRequest(NSData *getQueueResponse,
    NSData *opaqueSetQueueEnvelopeTemplateOrNil, NSString *currentURI,
    NSString *currentUID, NSString *queueRevision,
    SGAutoDJQueueMutationPurpose purpose, NSDictionary *target,
    NSDictionary *ownedValues, NSString **error);
// Promote a single unprepared recommendation to NEXT[1]. NEXT[0], CURRENT,
// every manual/catalogue row, all maps and all history stay byte-identical.
// This pure codec cannot authorize dispatch. The caller must rebind the
// exact live occurrence, queue bytes and revision just before the operation.
NSData *SGAutoDJOrderedClubRequest(NSDictionary *witness, NSUInteger sourceIndex);
BOOL SGAutoDJOrderedClubEcho(NSDictionary *before, NSDictionary *after, NSUInteger sourceIndex);
// Echo evidence only; the caller still enforces freshness/scope and must not
// treat a native ACK as an echo. The post-write revision is parsed and returned,
// with no ordering/atomicity assumption about Spotify's revision semantics.
NSDictionary *SGAutoDJOrderedQueueMutationEcho(NSData *beforeResponse,
    NSData *afterResponse, NSString *currentURI, NSString *currentUID,
    NSDictionary *target, NSString *priorRevision, NSString **error);
// Unchanged queue projection replay. This preserves
// NEXT/PREV raw row bytes and order; CURRENT is verified by the later echo.
NSData *SGAutoDJOrderedQueueReplayRequest(NSData *response,
    NSString *currentURI, NSString *currentUID, NSString *revision,
    NSString **error);
// Post-replay queue comparison. It allows map-entry ordering to
// differ only for unique metadata keys and only these observed native-derived
// values on CURRENT and NEXT[0]. A changed entry cue requires a matching
// pair clock. A changed set of EQ bands additionally requires both volume
// curves and all six EQ curves to match the exact stored phrase recipe.
// All identities, row/provider/order/revision, non-allowlisted values,
// and opaque fields must remain exact. This is not renderer verification.
NSDictionary *SGAutoDJOrderedQueueDerivedReplayComparison(NSData *beforeResponse,
    NSData *afterResponse, NSString *currentURI, NSString *currentUID,
    NSString *nextURI, NSString *nextUID, NSString *revision,
    NSDictionary *plannedTiming, NSString **error);
#if SG_DRIVER
// Experimental SetQueue codec only; does not send a command. Requires the exact
// revision and full original map for the manually queued NEXT[0] occurrence.
// An owned mode can also be removed from an exact PREVIOUS occurrence.
// Only automix.mode may change. All other queue rows retain their raw bytes.
NSData *SGAutoDJOrderedQueueModeRequest(NSData *response, NSString *currentURI,
    NSString *currentUID, NSString *revision, NSString *incomingURI,
    NSString *incomingUID, NSDictionary *expectedMetadata,
    NSDictionary *replacementMetadata, NSString **error);
// Driver-only queue readback evidence for one exact adjacent pair. Only the
// current+NEXT[0] or NEXT[0]+NEXT[1] occurrences may supply the outgoing recipe.
// This reports metadata publication evidence; it does not verify rendering.
NSDictionary *SGAutoDJOrderedPairRecipeEvidence(NSDictionary *queue,
    NSDictionary *occurrenceBinding, double now);
#endif
// All methods/properties MAIN only. Transport callbacks may arrive anywhere.
// Explicit read admission lets a caller's single action arbiter own every RPC.
@interface SGAutoDJOrderedQueue : NSObject
- (instancetype)initWithSnapshot:(NSDictionary *(^)(void))snapshot clock:(double (^)(void))clock;
@property(nonatomic,copy) dispatch_block_t didUpdate;
- (void)setTransport:(id<SGAutoDJNativeTransport>)transport;
// Before every write/cancel, even if identity is unchanged: advances read epoch,
// cancels old read and clears accepted evidence. Backoff remains in force.
- (void)invalidate;
- (BOOL)requestRefresh:(NSString **)error;
// Handles pending read deadlines/binding changes only; never issues an RPC.
- (void)tick;
// nil unless accepted receipt is <=1s old and real A binding still exactly matches.
// Adds acceptedGeneration (positive integer),receivedAt, and boundIdentity array:
// @[SID, contextURI, playbackID, currentURI, currentUID, controlRevision].
- (NSDictionary *)witness;
- (NSDictionary *)status;
@end


