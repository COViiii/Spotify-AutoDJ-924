#import <Foundation/Foundation.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN
#ifdef __cplusplus
extern "C" {
#endif

// `row` is a borrowed native ContextTrack row; read it synchronously from the
// exact held-Core callback and do not retain the address.
FOUNDATION_EXPORT NSDictionary<NSString *, NSData *> * _Nullable
SGAutoDJIncomingTransitionFadeSnapshot(uintptr_t row);

// Arm against an immutable exact A→B binding. The call copies identity and
// fade bytes, then installs only the pending/advance provider data slots.
// Returns nil on success or a stable refusal reason. Identity pointers are
// consumed synchronously; native row addresses must never escape held Core.
FOUNDATION_EXPORT NSString * _Nullable SGAutoDJIncomingTransitionArm(
    uint64_t revision, const char *currentURI, const char *currentUID,
    const char *nextURI, const char *nextUID, double validForSeconds,
    NSDictionary<NSString *, NSData *> *baseline,
    NSDictionary<NSString *, NSData *> *projected);
FOUNDATION_EXPORT void SGAutoDJIncomingTransitionStop(void);
// Diagnostic snapshot only; production behavior does not depend on this call.
FOUNDATION_EXPORT NSDictionary *SGAutoDJIncomingTransitionStatus(void);
// Pair-scoped diagnostic for the exact provider result copy. It deliberately
// does not inspect or claim mutation of the persistent queue row.
FOUNDATION_EXPORT NSDictionary *SGAutoDJIncomingTransitionStatusForPair(
    uint64_t revision, const char *currentURI, const char *currentUID,
    const char *nextURI, const char *nextUID,
    NSDictionary<NSString *, NSData *> *expectedProjectedFade);

#ifdef __cplusplus
}
#endif
NS_ASSUME_NONNULL_END
