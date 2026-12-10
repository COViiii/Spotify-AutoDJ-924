#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
typedef void (^SGAutoDJCachedContextReadCompletion)(NSDictionary *result);
// Synchronous work executed only after the fresh native context/source checks,
// on Spotify Core, while the exact weak_ptr-derived shared owner is still held.
// The two addresses are borrowed for this block only: never retain or dispatch
// them. The callback must independently validate every object it dereferences.
typedef NSDictionary * _Nullable (^SGAutoDJCachedContextHeldCoreWork)(uintptr_t wrapper, uintptr_t session);

// Read only. The request binds a live session/context/source occurrence and a
// control generation; the reply returns on main and is rejected when stale.
FOUNDATION_EXPORT BOOL SGAutoDJCachedContextReaderStart(void);
FOUNDATION_EXPORT void SGAutoDJCachedContextReaderRead(NSDictionary *request,
    SGAutoDJCachedContextReadCompletion completion);
FOUNDATION_EXPORT void SGAutoDJCachedContextReaderPerform(NSDictionary *request,
    SGAutoDJCachedContextHeldCoreWork work, SGAutoDJCachedContextReadCompletion completion);
FOUNDATION_EXPORT id _Nullable SGAutoDJCachedContextReaderCachedScope(void);
FOUNDATION_EXPORT id _Nullable SGAutoDJCachedContextReaderCachedAdapter(void);
#if SG_DRIVER
// Host regression seam: walks the same verified delegate chain used by the
// Core reader and returns only its rejection reason (or the downstream reason).
FOUNDATION_EXPORT NSDictionary *SGAutoDJCachedContextReaderTestDelegateChain(
    const void *wrapper, const void *machHeader, uintptr_t imageBase);
#endif
NS_ASSUME_NONNULL_END
