#import <Foundation/Foundation.h>
#include <stdint.h>
NS_ASSUME_NONNULL_BEGIN
#ifdef __cplusplus
extern "C" {
#endif
// Synchronous held-Core operation only. Addresses never escape the reader's owner scope.
// Candidate contains occurrence, recipe, positionSeconds, outgoingSourceDurationMs, deadline.
// No playback/UI queries or diagnostic command dispatcher are called here.
FOUNDATION_EXPORT NSDictionary *SGAutoDJAutoplayRecipeRunHeldCore(uintptr_t wrapper, uintptr_t session, NSDictionary *candidate);
#if SG_DRIVER
// Driver-only, read-only exact A→B incoming timing probe used after a bounded settling delay.
FOUNDATION_EXPORT NSDictionary *SGAutoDJAutoplayRecipeVerifyIncomingTimingHeldCore(
    uintptr_t wrapper, uintptr_t session, NSDictionary *candidate);
#endif
// Repairs only the outgoing part of a witnessed manual queue replay.
FOUNDATION_EXPORT NSDictionary *SGAutoDJManualQueueRetainOutgoingHeldCore(
    uintptr_t wrapper, uintptr_t session, NSDictionary *candidate);
#ifdef __cplusplus
}
#endif
NS_ASSUME_NONNULL_END
