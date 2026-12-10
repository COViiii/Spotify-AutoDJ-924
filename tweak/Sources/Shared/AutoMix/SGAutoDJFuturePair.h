#import <Foundation/Foundation.h>
#include <stdint.h>
@interface SGAutoDJEntryConstraint : NSObject
@property(nonatomic,copy,readonly) NSString *pairID;
@property(nonatomic,copy,readonly) NSArray<NSString *> *outgoingIdentity;
@property(nonatomic,copy,readonly) NSArray<NSString *> *incomingIdentity;
@property(nonatomic,copy,readonly) NSString *sessionID;
@property(nonatomic,copy,readonly) NSString *contextURI;
@property(nonatomic,readonly) uint64_t controlRevision;
@property(nonatomic,readonly) double incomingEndSourceSeconds;
@property(nonatomic,readonly) double minimumSoloSeconds;
@property(nonatomic,readonly) double earliestExitSourceSeconds;
@property(nonatomic,copy,readonly) NSString *recipe;
- (instancetype)initWithPlan:(NSDictionary *)plan pairID:(NSString *)pairID sessionID:(NSString *)sessionID
                  contextURI:(NSString *)contextURI controlRevision:(uint64_t)controlRevision
             outgoingIdentity:(NSArray<NSString *> *)outgoingIdentity incomingIdentity:(NSArray<NSString *> *)incomingIdentity;
- (BOOL)matchesIncomingProjection:(NSDictionary *)metadata;
@end
// Main-only, transport-free future-pair coordinator. No fake player state, native calls,
// private fields or independent leases. The host serializes every action through
// the existing runtime arbiter and reserves/reports the SAME lease tokens.
@interface SGAutoDJFuturePair : NSObject
// Requires exclusive transport admission. Shared settled key claims are owned by the host.
// supervisor is REAL current A, with enabled/local/playing/contextOptedIn booleans,
// SID/contextURI/playbackID/URI/UID/controlRevision, blendSeconds, position and futureIdentities
// containing actual SPT future[0..1] URI/UID. A verified source deadline is
// required; position is checked against that source-time bound, not a fixed
// early-position window. The inherited Context-track manual-queue route also
// requires inheritedParentContextProof: schema
// vitrine.autodj.inherited-context-auto-queue.v1, nonempty owner, boundIdentity
// equal to the six-field supervisor scope, and parentContextMetadata showing
// that owner's automix.mode=auto, automix.mode_on_tracks=true,
// automix.queue=true and automix.autoplay=true. Runtime must supply this only
// after verifying ownership and prior cleanup; contextOptedIn alone is not it.
// A later queue-backed CURRENT pair additionally requires a typed
// promotedManualCurrentProof containing the exact fresh typed queueWitness,
// B-scoped snapshot, original A/B admission + natural promotion provenance,
// parentContextOwner/parentContextMetadata continuity, and the unmodified result
// of SGAutoDJOrderedPromotedManualPairAdmission.
// FuturePair re-runs that codec and checks its result against NEXT[0] in this
// supervisor; queue metadata alone cannot manufacture this proof.
- (BOOL)beginWithSupervisor:(NSDictionary *)supervisor exclusiveAdmission:(BOOL)exclusive now:(double)now error:(NSString **)error;
// Immutable actions: generation,requestID,kind,deadline,real supervisor binding,
// pair identities; updates additionally carry exact fresh target whole metadata.
// Kinds: queue,mixability,durations,analysis,update,queueRecipe. queueRecipe
// targets exact NEXT[0] with the future-recipe SetQueue purpose and full maps.
// No action means wait/terminal.
- (NSDictionary *)nextActionWithSupervisor:(NSDictionary *)supervisor now:(double)now;
// Host-decoded result contracts: queue {currentURI,currentUID,nextTracks:[full
// records],queueRevision,acceptedGeneration,receivedAt,boundIdentity}; selected first2
// rows require initialSegment:YES and complete:YES. mixability {readiness:2}; durations {URI:positive ms};
// analysis existing intact StreamingPlan result; update {acknowledged:YES} only
// after strict ResponseWithReasons OK. The host must validate queue wire/typed
// source bytes/plan using existing native codecs, never substitute player maps.
// error/non-ACK is Unknown unless host proved never dispatched; host owns leases.
- (BOOL)completeAction:(NSDictionary *)action result:(NSDictionary *)result supervisor:(NSDictionary *)supervisor now:(double)now error:(NSString **)error;
// Stop disables admission only. cleanupRequired remains true after any emitted
// update until the shared lease owner proves clean restoration/context end.
- (void)stop;
// Accepted work may outlive the early-admission window; real pair/scope cannot change.
- (BOOL)isWaitingUnderSupervisor:(NSDictionary *)supervisor;
// Ready promotion returns immutable plan+real target identity; no native writes.
// Caller adopts SAME leases before resetting current-pair state. Exact B current,
// C next, SID/context/controlRevision must match; only actual new playbackID used.
// The inherited queue path also requires contextOptedIn and a fresh
// owner-identical inheritedParentContextProof rebound to B; runtime separately
// proves the natural A-to-B promotion event. Its naturalPromotionProof must bind
// the exact prior queue-recipe mutation echo, current coordinator generation,
// fresh promoted B/C admission, and a sequential natural-next observation. The
// coordinator validates those bindings; it does not establish renderer playback
// or native queue-consumption semantics.
- (NSDictionary *)adoptPromotionWithSupervisor:(NSDictionary *)supervisor now:(double)now;
- (NSDictionary *)status;
@end


