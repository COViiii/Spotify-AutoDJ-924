#import <Foundation/Foundation.h>

#if SG_DRIVER
#ifdef __cplusplus
extern "C" {
#endif
// Explicit driver-only arming. NSException reasons and safely typed
// invalid_argument messages stay in the bounded private log.
NSDictionary *SGNativeExceptionProbeCommand(NSDictionary *params, NSString **error);
#ifdef __cplusplus
}
#endif
#endif
