#import "SGAutoDJStreamingRuntime.h"

// A playback-owned action normally excludes auxiliary native reads. During the
// bounded first A→B preflight, Runtime can explicitly lend the transport slot to
// verified source-duration and ordered-queue prerequisite reads.
static inline BOOL SGAutoDJPrerequisiteReadsAllowed(SGAutoDJStreamingRuntime *runtime) {
    return runtime && ([runtime firstPairPrerequisitePriority] ||
        [runtime allowsPrerequisiteReadDuringAcknowledgedCleanupEcho] ||
        ![runtime reservesNativeTransport]);
}

// When the native slot is idle, fetch exact source lengths before queue proof.
// The pair identity is already bound to the live player projection; the later
// ordered witness is still mandatory before any plan can be published. This
// ordering gives the bounded first-pair planner the duration response first,
// without allowing concurrent unary reads or weakening either proof.
static inline BOOL SGAutoDJShouldPrioritizeSourceDurationRead(
    SGAutoDJStreamingRuntime *runtime, BOOL durationReadPending,
    BOOL queueWitnessReadPending, BOOL orderedQueueReadPending) {
    return runtime && !durationReadPending && !queueWitnessReadPending &&
        !orderedQueueReadPending && SGAutoDJPrerequisiteReadsAllowed(runtime);
}

// A first-pair current refresh is a native mutation. It may consume an already
// accepted ordered witness only after every auxiliary RPC has drained; otherwise
// its callback can race a read that was admitted under the prerequisite loan.
static inline BOOL SGAutoDJCanConsumeFirstPairOrderedWitness(
    SGAutoDJStreamingRuntime *runtime, NSDictionary *orderedWitness, BOOL auxiliaryReadPending) {
    return runtime && orderedWitness && !auxiliaryReadPending &&
        [runtime firstPairPrerequisitePriority] && SGAutoDJPrerequisiteReadsAllowed(runtime);
}

// Consume the already accepted recommendation proofs before the next
// background refresh can spend the idle native slot and age out a witness.
static inline BOOL SGAutoDJCanConsumeRecommendationWitness(
    SGAutoDJStreamingRuntime *runtime, NSDictionary *orderedWitness,
    BOOL canonicalFresh, BOOL sourceBoundsFresh, BOOL auxiliaryReadPending) {
    NSArray *next = orderedWitness[@"nextTracks"];
    BOOL recommendationAhead = [next isKindOfClass:NSArray.class] &&
        [next.firstObject isKindOfClass:NSDictionary.class] &&
        [next.firstObject[@"provider"] isEqual:@"autoplay"];
    return runtime &&
        ([orderedWitness[@"currentProvider"] isEqual:@"autoplay"] || recommendationAhead) &&
        canonicalFresh && sourceBoundsFresh && !auxiliaryReadPending &&
        ![runtime reservesNativeTransport];
}
