#import <Foundation/Foundation.h>

// Main-thread, transport-free ownership of absent -> automix.mode:auto writes.
// Every track dictionary contains sessionID/contextURI/uri/uid and a COMPLETE metadata
// dictionary of bounded UTF-8 strings. Nil/unknown metadata is never an empty map.
// Optional canonicalMode is absent|auto|conflict|unknown, independently aggregated
// from exact native Context-track projections; it never supplies/merges metadata.
// After proven current-mode consumption, cleanup requires canonicalMode=absent.
typedef NS_ENUM(NSInteger, SGAutoDJModeLeaseReadiness) {
    SGAutoDJModeLeaseUnknown = 0,
    SGAutoDJModeLeaseVeto = 1,
    SGAutoDJModeLeaseWaiting = 2,
    SGAutoDJModeLeaseReady = 3,
};
typedef NS_ENUM(NSInteger, SGAutoDJModeLeaseOutcome) {
    SGAutoDJModeLeaseAcknowledged = 0,
    SGAutoDJModeLeaseRejected = 1, // Definitive native rejection / never dispatched.
    SGAutoDJModeLeaseUnknownOutcome = 2, // Cancel/deadline cannot retract an applied write.
};
@interface SGAutoDJModeLease : NSObject
// Independent key-kind mask; identity-only records, <=128 unique keys in the
// currently enabled, valid reconciled SID/context. Whole replacement validates atomically;
// invalid input preserves protection. Empty, valid OFF, or endContext clears it.
// Restoring targets reject the entire new mask; claims cannot retract cleanup.
// Does not cancel dispatched operations, prove readiness, or change baselines.
// Marks only existing owned identities for conditional cleanup; no token/write.
// Baseline-looking observations still need restore ACK plus clean native echo.
- (BOOL)requestRestorationForTracks:(NSArray<NSDictionary *> *)identities error:(NSString **)error;
- (BOOL)setRestorationProtectedTracks:(NSArray<NSDictionary *> *)identities error:(NSString **)error;
// Authoritative echo requires vitrine.autodj.transaction to be ABSENT. A cached
// auto/restore echo retaining that nonce cannot authorize readiness or finish cleanup.
// Replaces the fresh observation set. Promotion/playbackID changes do not end a lease.
// A changed session/context ends old ownership WITHOUT claiming it was restored.
- (BOOL)reconcileEnabled:(BOOL)enabled sessionID:(NSString *)sessionID
             contextURI:(NSString *)contextURI records:(NSArray<NSDictionary *> *)records error:(NSString **)error;
// Narrow current-track consumption hint: caller already owns expectedRecipe.
// The hint must equal one supplied fresh full record, with absent mode, exact recipe,
// no nonce or conflicting mode fields. Existing absent->auto ownership is retained;
// ACK plus this proof may settle an outgoing/confirmation operation, never B readiness.
// With nil recipe, hint requires promotedIncoming=@YES plus a previously owned
// incoming ACK+clean-auto observation and canonicalMode=auto. Caller additionally
// proves previous-pair next identity became current in the SAME session/context.
// This promotion records consumption history only; it never retires a SET token.
- (BOOL)reconcileEnabled:(BOOL)enabled sessionID:(NSString *)sessionID
             contextURI:(NSString *)contextURI records:(NSArray<NSDictionary *> *)records
  consumedOutgoingTrack:(NSDictionary *)currentTrack expectedRecipe:(NSString *)recipe error:(NSString **)error;
- (SGAutoDJModeLeaseReadiness)readinessForTrack:(NSDictionary *)track;
// Cleanup takes priority while off or after an already-started restoration. Otherwise
// first cleans nonce-bearing unknown writes, then confirms owned clean auto
// writes whose ACK was lost, then prepares incoming's absent->auto write. One transport operation at a time. Returned
// immutable dictionary: operationID,kind(set|restore),sessionID,contextURI,uri,uid,metadata.
// Recovery can target any supplied owned record, including promoted outgoing A.
// Call even when incoming itself is already ready. Reservation precedes dispatch. Caller owns transport/deadline/backoff and MUST report
// its outcome, including encoding failure (Rejected). No retry timers/native calls here.
// Targeted cleanup while enabled: exact supplied fresh full record and owned
// conditional value only, never a global sweep or another key's operation.
- (NSDictionary *)restorationOperationForTrack:(NSDictionary *)track error:(NSString **)error;
- (NSDictionary *)nextOperationForIncomingTrack:(NSDictionary *)track error:(NSString **)error;
// Called only after a newer ordered queue read confirms the same playlist
// occurrence still has its original absent mode. Never grants readiness.
- (NSDictionary *)retryUnobservedIncomingOperation:(NSDictionary *)operation;
// A late clean echo may still arrive after the last allowed attempt.
- (BOOL)incomingRetryExhaustedForTrack:(NSDictionary *)track;
// ACK tokens remain pending through the echo deadline. Report UnknownOutcome on
// that SAME token when cancelling/turning off/expiring the echo wait, even after ACK.
// Restoration also requires ACK plus clean absent-mode echo; a lost ACK recovers
// through an idempotent full-fresh absent->absent restoration confirmation.
- (void)completeOperationID:(NSNumber *)operationID outcome:(SGAutoDJModeLeaseOutcome)outcome;
// Positive terminal evidence for this exact RESTORE operation only: operationID,
// kind, sessionID/contextURI/uri/uid, leaseKind and outcome=restored. One immutable
// last receipt is sufficient because reservations serialize on _operations.count;
// operation IDs never repeat within a lease instance. endContext clears it. A
// caller must bind its native token to this lease instance and operation before
// dispatch. Unknown/rejected/superseded/ended operations never create a receipt.
- (NSDictionary *)restorationReceiptForOperation:(NSDictionary *)operation;
// NSNull = originally absent; nil = no ownership. Use this baseline when promoted B
// becomes outgoing A, instead of treating our visible auto as a native baseline.
- (id)priorModeForOwnedTrack:(NSDictionary *)track;
// Exact identities still owned by this lease ledger. Used to seed an OFF drain
// when the higher-level lookahead claims were already retired.
- (NSArray<NSDictionary *> *)ownedTrackIdentities;
- (BOOL)hasConfirmedPublicationForOwnedTrack:(NSDictionary *)track;
// Only after a fresh native queue proves the exact upcoming occurrence was removed.
- (BOOL)canReleaseUnappliedOutgoing:(NSDictionary *)track operation:(NSNumber *)token;
- (BOOL)releaseUnappliedOutgoing:(NSDictionary *)track operation:(NSNumber *)token;
- (BOOL)retireRemovedTrack:(NSDictionary *)track;
// Register A's mode before submitting its recipe. Returns an outcome token for a new
// absent->auto registration, nil/no error if borrowed/already owned, nil/error on veto.
- (NSNumber *)registerOutgoingModeWhenRecipeSubmitted:(NSDictionary *)track error:(NSString **)error;
// Separate read-only settlement proof; NEVER rewrites/synthesizes a metadata map.
// Caller proves current occurrence and fresh canonical GetQueue after RESTORE ACK.
// Only OFF + ACKed restoration of a previously ACKed/clean-observed INCOMING
// lease may settle from canonical absence while clean current projection still
// says auto. Exact supplied record must equal our fresh record. Foreign nonce,
// conflicts, unknown/auto canonical state, wrong operation or outgoing-only lease
// remain guarded. Ordinary SET readiness and clean-absent settlement are unchanged.
- (BOOL)confirmCanonicalRestorationForOperationID:(NSNumber *)operationID
                                   currentTrack:(NSDictionary *)track;
- (void)endContext;
- (NSDictionary *)status;
@end
