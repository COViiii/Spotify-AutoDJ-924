#import <Foundation/Foundation.h>
#include <stdint.h>

#if SG_DRIVER
#ifdef __cplusplus
extern "C" {
#endif
// Observation only: installs two version-bound data-vtable observers. Logging
// defaults off. Start BEFORE native song selection to see the first request.
// action=status (default), start (clears ring), stop. No playback commands.
BOOL SGNativeTransitionPrepareRouting(void);
BOOL SGNativeInstallMixSourceWitness(void);
NSDictionary *SGNativeTransitionProbeCommand(NSDictionary *params, NSString **error);
// Captured while Core holds the exact first-forward occurrence. Values are opaque.
NSDictionary<NSString *, NSData *> *SGNativePendingIncomingFadeSnapshot(uintptr_t row);
// Debug experiment after recertification of both occurrences on Core.
NSString *SGNativePendingProviderArm(uint64_t controlRevision, const char *currentURI,
    const char *currentUID, const char *nextURI, const char *nextUID,
    NSDictionary<NSString *, NSData *> *baseline, NSDictionary<NSString *, NSData *> *projected);
void SGNativePendingProviderStop(void);
// Call inside the held-Core diagnostic after proving the current occurrence.
// Reports only booleans and timing scalars. Never mutates the native player.
NSDictionary *SGNativeOutgoingRoutingWitness(const char *currentURI, const char *currentUID);
// Held Core only. Main schedules cleanup for the current playback identity.
NSDictionary *SGNativeApplyOutgoingTrackInfo(uint64_t revision,const char *uri,const char *uid,
    uintptr_t projectedSource,int32_t cue,int32_t duration);
NSDictionary *SGNativeReconcileOutgoingTrackInfo(uint64_t revision,const char *uri,const char *uid,
    NSDictionary *receipt,BOOL permitReapply);
void SGNativeCancelOutgoingTrackInfo(uint64_t revision,const char *uri,const char *uid);
BOOL SGNativeOutgoingTrackInfoNeedsCleanup(uint64_t revision,const char *uri,const char *uid);
NSDictionary *SGNativeRestoreOutgoingTrackInfo(uint64_t revision,const char *uri,const char *uid);
#ifdef __cplusplus
}
#endif
#endif
