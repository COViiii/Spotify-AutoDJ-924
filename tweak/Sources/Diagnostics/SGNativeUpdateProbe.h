#import <Foundation/Foundation.h>
#include <stdint.h>

#if SG_DRIVER
#ifdef __cplusplus
extern "C" {
#endif
// Controller initializes this exactly once before patching; never change it after
// the forwarder becomes reachable. Stop disarms recording, not forwarding.
extern uintptr_t SGNativeUpdateOriginalTarget __attribute__((visibility("hidden")));
extern uintptr_t SGNativeContextPublishOriginalTarget __attribute__((visibility("hidden")));
void SGNativeContextPublishForwarder(void) __attribute__((visibility("hidden")));
void SGNativeUpdateForwarder(void) __attribute__((visibility("hidden")));
#ifdef __cplusplus
void SGNativeUpdateObserve(void *session, const void *track, const void *options, void *sret) noexcept __attribute__((visibility("hidden")));
#else
void SGNativeUpdateObserve(void *session, const void *track, const void *options, void *sret) __attribute__((visibility("hidden")));
#endif
#ifdef __cplusplus
void SGNativeContextPublishObserve(void *publisher, const void *state, const void *context, const void *options, uintptr_t originalLR) noexcept __attribute__((visibility("hidden")));
#else
void SGNativeContextPublishObserve(void *publisher, const void *state, const void *context, const void *options, uintptr_t originalLR) __attribute__((visibility("hidden")));
#endif
// Original LR is captured before the observer call; no frame walking or return parsing.
extern uintptr_t SGNativeContextUpdateOriginalTarget __attribute__((visibility("hidden")));
void SGNativeContextUpdateForwarder(void) __attribute__((visibility("hidden")));
#ifdef __cplusplus
void SGNativeContextUpdateObserve(void *session, const void *context, const void *options, void *opaqueSret, uintptr_t originalLR) noexcept __attribute__((visibility("hidden")));
#else
void SGNativeContextUpdateObserve(void *session, const void *context, const void *options, void *opaqueSret, uintptr_t originalLR) __attribute__((visibility("hidden")));
#endif
// imageBase/executableEnd delimit the verified main image's executable segment.
// Callers outside it are unverified and no raw address is exposed.
BOOL SGNativeUpdateProbeArmWithContextUpdateOnCore(const void *expectedSession, const void *expectedPublisher,
    NSString *sourceURI, NSString *sourceUID, uintptr_t imageBase, uintptr_t executableEnd,
    BOOL sessionValidated, NSString **error);
// Official authority wrapper input: opaque key/options/results are only forwarded.
extern uintptr_t SGNativeAuthorityUpdateOriginalTarget __attribute__((visibility("hidden")));
void SGNativeAuthorityUpdateForwarder(void) __attribute__((visibility("hidden")));
#ifdef __cplusplus
void SGNativeAuthorityUpdateObserve(void *authority, const void *context, const void *key, const void *options, uintptr_t originalLR) noexcept __attribute__((visibility("hidden")));
#else
void SGNativeAuthorityUpdateObserve(void *authority, const void *context, const void *key, const void *options, uintptr_t originalLR) __attribute__((visibility("hidden")));
#endif
BOOL SGNativeUpdateProbeArmWithAuthorityOnCore(const void *expectedSession, const void *expectedPublisher,
    const void *expectedAuthority, NSString *sourceURI, NSString *sourceUID, uintptr_t imageBase,
    uintptr_t executableEnd, BOOL sessionValidated, NSString **error);
// Node-rules publication input; opaque native results/options are forwarded unchanged.
extern uintptr_t SGNativeNodeRulesUpdateOriginalTarget __attribute__((visibility("hidden")));
void SGNativeNodeRulesUpdateForwarder(void) __attribute__((visibility("hidden")));
#ifdef __cplusplus
void SGNativeNodeRulesUpdateObserve(void *nodeRules, const void *state, const void *context, const void *options, uintptr_t originalLR) noexcept __attribute__((visibility("hidden")));
#else
void SGNativeNodeRulesUpdateObserve(void *nodeRules, const void *state, const void *context, const void *options, uintptr_t originalLR) __attribute__((visibility("hidden")));
#endif
BOOL SGNativeUpdateProbeArmWithNodeRulesOnCore(const void *expectedSession, const void *expectedPublisher,
    const void *expectedAuthority, const void *expectedNodeRules, NSString *sourceURI, NSString *sourceUID,
    uintptr_t imageBase, uintptr_t executableEnd, BOOL sessionValidated, NSString **error);
// Extended arm enables publisher recording only after the controller independently
// validates the actual publisher owner/vtable/slot and holds the native session.
BOOL SGNativeUpdateProbeArmWithPublisherOnCore(const void *expectedSession, const void *expectedPublisher,
    NSString *sourceURI, NSString *sourceUID, BOOL sessionValidated, NSString **error);
// Caller has already established exact native identity, Core scheduling, a held
// owner and exact session/URI/UID correspondence. False validation never arms.
// Configuration is replaced only under the same nonblocking lock as callbacks;
// a busy arm fails without changing the previous configuration. No native calls.
BOOL SGNativeUpdateProbeArmOnCore(const void *expectedThis, NSString *sourceURI,
                                 NSString *sourceUID, BOOL sessionValidated, NSString **error);
void SGNativeUpdateProbeStop(void);
NSDictionary *SGNativeUpdateProbeStatus(void);
#ifdef __cplusplus
}
#endif
#endif
