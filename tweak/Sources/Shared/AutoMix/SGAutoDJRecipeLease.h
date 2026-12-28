#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, SGAutoDJRecipeLeaseReadiness) {
    SGAutoDJRecipeLeaseUnknown = 0,
    SGAutoDJRecipeLeaseVeto = 1,
    SGAutoDJRecipeLeaseWaiting = 2,
    SGAutoDJRecipeLeaseReady = 3,
};
typedef NS_ENUM(NSInteger, SGAutoDJRecipeLeaseOutcome) {
    SGAutoDJRecipeLeaseAcknowledged = 0,
    SGAutoDJRecipeLeaseRejected = 1, // Definitively never applied / never dispatched.
    SGAutoDJRecipeLeaseUnknownOutcome = 2, // Cancel/deadline cannot retract a native write.
};

// Main-thread, transport-free ownership of ONE key: automix.auto_transition_recipe.
// Records contain sessionID/contextURI/uri/uid plus COMPLETE string metadata. Unknown
// metadata is not an empty map. PlaybackID/promotion do not terminate ownership.
// The caller serializes native transport, deadlines/backoff and mode ownership.
@interface SGAutoDJRecipeLease : NSObject
// Independent key-kind mask; identity-only records, <=128 unique keys in the
// currently enabled, valid reconciled SID/context. Whole replacement validates atomically;
// invalid input preserves protection. Empty, valid OFF, or endContext clears it.
// Restoring targets reject the entire new mask; claims cannot retract cleanup.
// Does not cancel dispatched operations, prove readiness, or change baselines.
// Marks only existing owned identities for conditional cleanup; no token/write.
// Baseline-looking observations still need restore ACK plus clean native echo.
- (BOOL)requestRestorationForTracks:(NSArray<NSDictionary *> *)identities error:(NSString **)error;
- (BOOL)setRestorationProtectedTracks:(NSArray<NSDictionary *> *)identities error:(NSString **)error;
- (BOOL)reconcileEnabled:(BOOL)enabled sessionID:(NSString *)sessionID
             contextURI:(NSString *)contextURI records:(NSArray<NSDictionary *> *)records error:(NSString **)error;
// Reserve BEFORE dispatch. Returns an outcome token for a changed recipe. Nil/no
// error means a same-valued native recipe is borrowed or our identical ready recipe
// already owns its baseline. Nil/error means do not dispatch. The caller must report
// every reservation's outcome, including encoding/admission failure (Rejected).
- (NSNumber *)registerOutgoingRecipe:(NSDictionary *)track desiredRecipe:(NSString *)recipe error:(NSString **)error;
// Original string / NSNull (originally absent) / nil (no ownership).
- (id)priorRecipeForOwnedTrack:(NSDictionary *)track;
// Exact identities still owned by this lease ledger. Used to seed an OFF drain
// when the higher-level lookahead claims were already retired.
- (NSArray<NSDictionary *> *)ownedTrackIdentities;
// Historical publication proof, independent of whether this exact row
// still appears in the latest native queue. Does not settle restoration.
- (BOOL)hasConfirmedPublicationForOwnedTrack:(NSDictionary *)track;
// Caller must have a confirmed, occurrence-bound native queue removal. Absence
// in the lease's projected records alone is insufficient. No restore receipt.
- (BOOL)canReleaseUnappliedOutgoing:(NSDictionary *)track;
- (BOOL)releaseUnappliedOutgoing:(NSDictionary *)track;
- (BOOL)retireRemovedTrack:(NSDictionary *)track;
- (void)completeOperationID:(NSNumber *)operationID outcome:(SGAutoDJRecipeLeaseOutcome)outcome;
// Positive terminal evidence for this exact RESTORE operation only: operationID,
// kind, sessionID/contextURI/uri/uid, leaseKind and outcome=restored. One immutable
// last receipt is sufficient because reservations serialize on _operations.count;
// operation IDs never repeat within a lease instance. endContext clears it. A
// caller must bind its native token to this lease instance and operation before
// dispatch. Unknown/rejected/superseded/ended operations never create a receipt.
- (NSDictionary *)restorationReceiptForOperation:(NSDictionary *)operation;
// Readiness describes OWNED recipes only. An identical borrowed native recipe has
// no ownership entry (priorRecipe=nil) and returns Unknown; the caller already
// knows its desired value equals the fresh clean native value in that case.
- (SGAutoDJRecipeLeaseReadiness)readinessForTrack:(NSDictionary *)track;
// Explicit current-track restoration for pause/seek/incompatible-pair handling,
// including while Smart remains enabled. Uses the same conditional fresh-map
// reservation and ACK+clean baseline settlement as global cleanup. Nil/no error
// means this exact identity has no owned recipe; unavailable/pending returns error.
- (NSDictionary *)restorationOperationForTrack:(NSDictionary *)track error:(NSString **)error;
// Cleanup runs while off, or completes a restoration already started before
// re-enabling. A→B while on leaves A alone so its audible overlap can finish.
// Returns operationID,kind=restore,sessionID,contextURI,uri,uid,metadata. Only the
// recipe key changes; fresh unrelated fields (including an admission nonce) remain.
// ACK AND a nonce-absent exact baseline echo are required to finish cleanup.
- (NSDictionary *)nextCleanupOperationWithError:(NSString **)error;
- (void)endContext;
- (NSDictionary *)status;
@end
