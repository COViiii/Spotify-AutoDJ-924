#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
// Core-thread helper for the existing Spotify 9.1.90 publisher/controller map.
// Call only synchronously from SGAutoDJCachedContextReaderPerform's held-owner
// block. The output is a borrowed equality token for that invocation; never save it.
FOUNDATION_EXPORT BOOL SGAutoDJCurrentRefreshDiscoverHeldController(uintptr_t session,
    uintptr_t * _Nullable controller);
// Read-only native admission/mode snapshot from the unique held-session controller.
// Same held-Core lifetime requirement as discovery; never a renderer receipt.
FOUNDATION_EXPORT NSDictionary *SGAutoDJCurrentRefreshControllerStateHeldCore(uintptr_t session);

// Executes only on Spotify Core, synchronously inside the cached-context
// reader's held-owner callback. Candidate bytes are copied and fully rechecked;
// wrapper/session are borrowed for this call. Results distinguish call receipt
// from renderer observation (which this backend cannot prove).
FOUNDATION_EXPORT NSDictionary *SGAutoDJCurrentRefreshBackendRunHeldCore(
    uintptr_t wrapper, uintptr_t session, NSDictionary *candidate);
NS_ASSUME_NONNULL_END
