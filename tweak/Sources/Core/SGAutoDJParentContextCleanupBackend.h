#import <Foundation/Foundation.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

// Synchronous backend. Invoke only from the
// cached-context reader's held-Core callback. wrapper/session are borrowed for
// this call and must not escape. The backend never claims renderer verification
// or cleanup merely because the native ContextSession method returned.
FOUNDATION_EXPORT NSDictionary *SGAutoDJParentContextCleanupRunHeldCore(
    uintptr_t wrapper, uintptr_t session, NSDictionary *request);

// Reapply an unchanged track context with exact current and next occurrences.
FOUNDATION_EXPORT NSDictionary *SGAutoDJParentContextReapplyRunHeldCore(
    uintptr_t wrapper, uintptr_t session, NSDictionary *request);

NS_ASSUME_NONNULL_END
