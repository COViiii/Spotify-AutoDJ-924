#import <Foundation/Foundation.h>

// Both the planner bridge and the audio arm must agree on the native
// variant. A conservative original is eligible only for local substitution
// after the Core's exact clean-base timing proof.
static inline BOOL SGAutoDJLiveEchoMatchesSelectedVariant(id selected, id recipe, id conservativeOriginal) {
    return [selected isEqual:recipe]&&
        ([recipe isEqual:@"native-filter-out"]||[recipe isEqual:@"native-echo-out"]||
         ([recipe isEqual:@"native-original"]&&[conservativeOriginal isEqual:@YES]));
}

// Internal AutoDJ fallback interface. A caller must construct `binding` from a
// fresh exact recommendation admission and source-duration proof.
FOUNDATION_EXPORT NSDictionary *SGAutoDJLiveOutgoingEchoArm(NSDictionary *binding, NSString **error);
FOUNDATION_EXPORT void SGAutoDJLiveOutgoingEchoSetFinalWindow(BOOL allowed);
FOUNDATION_EXPORT void SGAutoDJLiveOutgoingEchoSetWindows(BOOL detectorWarmup, BOOL captureEligible);
FOUNDATION_EXPORT void SGAutoDJLiveOutgoingEchoCancel(NSString *reason);
FOUNDATION_EXPORT NSDictionary *SGAutoDJLiveOutgoingEchoStatus(void);
FOUNDATION_EXPORT uint64_t SGAutoDJLiveOutgoingEchoCurrentRouteToken(void);
