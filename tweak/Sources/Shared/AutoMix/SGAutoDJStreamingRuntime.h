#import <Foundation/Foundation.h>

#if SG_DRIVER && SG_AUTODJ_TEST
// Harness-only override for the bounded native planning wire archive.
void SGAutoDJSetNativePlanArchiveDirectoryForTesting(NSString *directory);
#endif

// The inspected Spotify transport takes ONE NSData callback argument. HTTP/native errors do not
// necessarily call it, so the coordinator also owns a deadline and the returned cancel lifetime.
@protocol SGAutoDJNativeTransport <NSObject>
- (id)callSingle:(NSString *)service method:(NSString *)method payload:(NSData *)payload
      onResponse:(void (^)(NSData *payload))response;
@end
@protocol SGAutoDJNativeLifetime <NSObject>
- (void)cancel;
@optional
// SPTEsperantoLifetimeImpl cancellation is gated by acquire. Acquire only when
// explicitly cancelling; an unacquired lifetime can be released normally after ACK.
- (void)acquire;
@end

typedef void (^SGAutoDJCurrentRefreshCompletion)(NSDictionary *result);
typedef void (^SGAutoDJCurrentRefreshSubmitter)(NSDictionary *candidate,
    SGAutoDJCurrentRefreshCompletion completion);

// Main-thread control coordinator. Resolves native mixability with bounded metadata Fetch before
// analysis; unresolved/false values never authorize a recipe. Spotify owns the decoders, timeline, queue,
// route/seek handling and DSP. This class obtains analyzed overlap candidates and submits one
// selected native recipe, without replacing PCM, seeking, skipping or changing a playlist.
// The snapshot provider must return fresh immutable values at publication time, not a captured
// player state. See StreamingAutoDJ.x for the adapter and harness/automix/runtime.m for fixtures.
@interface SGAutoDJStreamingRuntime : NSObject
- (instancetype)initWithSnapshot:(NSDictionary *(^)(void))snapshot
                            clock:(double (^)(void))clock
                            event:(void (^)(NSString *message))event;
@property(nonatomic,copy) void (^prepareTrackEdges)(NSString *uri, double duration);
- (void)setTransport:(id<SGAutoDJNativeTransport>)transport;
// The adapter binds each native metadata write to its authoritative materialized
// Context transaction. Tests can omit this and use an independent transport fixture.
- (void)setMetadataTransactionPreparer:(NSDictionary *(^)(NSDictionary *snapshot, NSString *uri, NSString *uid, NSDictionary *metadata, NSString **error))preparer
                               cancel:(void (^)(NSString *operationToken))cancel
                             complete:(void (^)(NSString *operationToken))complete;
- (void)setMetadataAcknowledgment:(void (^)(NSString *operationToken))acknowledge
    completeRestoredScope:(BOOL (^)(NSString *operationToken, NSDictionary *receipt))complete;
// Submits an already planned, occurrence-bound first A→B current refresh. The
// adapter must return explicit native invocation/receipt/cleanup fields; ACK or
// metadata echo alone never counts as renderer observation.
- (void)setCurrentRecipeRefreshSubmitter:(SGAutoDJCurrentRefreshSubmitter)submitter;
// Main-only immutable candidate for the real first A→B occurrence. Returns nil
// until ACK/echo, source duration, and exact ordered incoming-row evidence agree.
- (NSDictionary *)currentRecipeRefreshCandidateWithError:(NSString **)error;
// Main-only conditional cleanup for an already observed native refresh receipt.
// It is available only after the native metadata lease has returned to its baseline.
- (NSDictionary *)currentRecipeRefreshRestorationCandidateWithError:(NSString **)error;

// Main-only exact-occurrence handoff. No generic queue write.
- (void)setAutoplayRecipeSubmitter:(SGAutoDJCurrentRefreshSubmitter)submitter;
- (void)setManualQueueOutgoingSubmitter:(SGAutoDJCurrentRefreshSubmitter)submitter;
#if SG_DRIVER
// Main-only, read-only app-owned evidence for the explicit native refresh control.
// Neither return value grants native receiver/source ownership or mutation authority.
FOUNDATION_EXPORT NSString *SGAutoDJDiagnosticCanonicalWriteBlock(NSDictionary *snapshot,
    NSString *uri, NSString *uid, double now);
- (NSDictionary *)diagnosticCurrentRecipeRefreshCandidateWithError:(NSString **)error;
- (NSDictionary *)diagnosticCurrentRecipeRestorationCandidateWithError:(NSString **)error;
#endif
- (void)setFuturePairDurationRequestBuilder:(NSData *(^)(NSArray<NSString *> *uris))builder;
- (BOOL)armFuturePairWithError:(NSString **)error;
- (void)stopFuturePair;
- (void)replanFuturePairForStyleChange;
- (NSDictionary *)futurePairStatus;
// Main-only arbiter reservation; adapter quiesces auxiliary native reads before tick.
- (BOOL)firstPairPrerequisitePriority;
- (BOOL)reservesNativeTransport;
// A read-only canonical probe may proceed after a cleanup ACK while the
// authoritative metadata echo is still pending. This does not release the
// native mutation reservation.
- (BOOL)allowsPrerequisiteReadDuringAcknowledgedCleanupEcho;
// A portable SET has released the transport but still needs a queue echo.
- (BOOL)awaitingPortableQueueEcho;
// Discard pre-write reads synchronously, before inspecting the ACK snapshot.
@property(nonatomic,copy) void (^invalidateQueueAfterWrite)(BOOL incoming);
// Snapshot-provider safe: reads only lease ledgers and never calls the snapshot
// provider or status method. Keeps native queue evidence available for cleanup.
- (BOOL)hasOwnedRecipeOrModeLease;
- (void)tick;
// New analysis can rescore an in-flight, unpublished candidate once on the existing native response.
- (void)musicalEvidenceAvailableForURI:(NSString *)uri kind:(NSString *)kind;
// Called synchronously on main before native control commands. Stale async work cannot publish.
- (void)invalidate;
// Typed user controls may authorize repayment of a known first-refresh receipt
// while master remains ON. Stage before the control, then commit only with the
// exact newly observed stable control revision. Generic invalidate revokes it.
- (BOOL)stageTypedControlChangeCleanup:(NSString *)kind;
- (void)invalidateForTypedControlChange:(NSString *)kind controlRevision:(NSNumber *)revision;
- (void)discardTypedControlChangeCleanup;
// Returns YES once per fresh queue revision only when exact current occurrence
// and control epoch stayed fixed while the immediate ordered NEXT UID changed.
- (BOOL)observeQueueWitnessForTypedControlChange:(NSDictionary *)snapshot;
// Two-phase queue-only change. Begin requires an idle settled owned schedule and
// snapshots complete A/B maps. A known applied first-refresh receipt may remain
// as cleanup debt. Finish requires a fresh changed queue revision plus unchanged
// A/B identities and maps; YES is not proof that audio rendered.
- (BOOL)beginQueueChange;
- (BOOL)finishQueueChangeAfterFreshQueueRead;
- (NSDictionary *)status;
// Main-thread presentation state for the player. Returns ready only while the
// exact current/next pair has an acknowledged and observed native recipe.
- (NSInteger)playerMixPresentationState;
- (NSDictionary *)playerMixReadyPair;
#if SG_DRIVER
- (NSDictionary *)diagnosticBoundForwardPlan;
#endif
@end
