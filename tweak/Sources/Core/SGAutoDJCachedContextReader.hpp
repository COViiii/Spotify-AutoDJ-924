#pragma once
#include <memory>
#include <utility>
#include <atomic>
#include <string>
#include "SGAutoDJGateOccurrence.hpp"
using SGAutoDJCachedContextMetadataGetter = const std::string *(*)(const void *, const std::string *);
namespace sg_autodj_held_core_work {
enum class Phase:int { Queued=0,Admitted=1,Finished=2,TimedOutBeforeAdmission=3,TimedOutAfterAdmission=4 };
enum class Timeout:int { BeforeAdmission,AfterAdmission,AlreadyFinished };
struct State {
    std::atomic<int> phase{static_cast<int>(Phase::Queued)};
    bool admit() noexcept {int q=static_cast<int>(Phase::Queued);return phase.compare_exchange_strong(q,static_cast<int>(Phase::Admitted),std::memory_order_acq_rel);}
    Timeout timeout() noexcept {
        int q=static_cast<int>(Phase::Queued);
        if(phase.compare_exchange_strong(q,static_cast<int>(Phase::TimedOutBeforeAdmission),std::memory_order_acq_rel))return Timeout::BeforeAdmission;
        int a=static_cast<int>(Phase::Admitted);
        if(phase.compare_exchange_strong(a,static_cast<int>(Phase::TimedOutAfterAdmission),std::memory_order_acq_rel))return Timeout::AfterAdmission;
        return Timeout::AlreadyFinished;
    }
    // Complete synchronous Core work before scheduling its Main handoff. A
    // timeout that already won is final; a late result cannot overwrite it.
    bool finish() noexcept {
        int p=phase.load(std::memory_order_acquire);
        while(p==static_cast<int>(Phase::Queued)||p==static_cast<int>(Phase::Admitted))
            if(phase.compare_exchange_weak(p,static_cast<int>(Phase::Finished),std::memory_order_acq_rel))return true;
        return p==static_cast<int>(Phase::Finished);
    }
};
}
// A missing catalogue row may enter only a held Core operation after an
// independent exact current-controller proof. It never upgrades that result
// into a catalogue match and is deliberately unavailable to cleanup-only work.
inline bool SGAutoDJCachedContextReaderAllowsUncataloguedCurrentWorkFallback(
    bool requested,bool hasHeldWork,bool cleanupFallback,bool exactCurrentIdentity) noexcept {
    return requested&&hasHeldWork&&!cleanupFallback&&exactCurrentIdentity;
}
#if defined(__OBJC__)
#import <Foundation/Foundation.h>
// Non-pointer evidence for the narrowly scoped current-controller fallback.
// The caller attaches this on both success and rejection so a missing/incorrect
// proof is diagnosable without making the fallback more permissive.
inline NSDictionary *SGAutoDJCurrentControllerFallbackEvidence(
    bool requested,bool hasHeldWork,bool cleanupFallback,bool controllerDiscovered,
    const gate_occurrence_draft::CurrentIdentityProof &proof) {
    NSDictionary *identity=@{
        @"controlStable":@(proof.controlStable),
        @"sessionIDKnown":@(proof.sessionIDKnown),@"sessionIDMatches":@(proof.sessionIDMatches),
        @"contextURIKnown":@(proof.contextURIKnown),@"contextURIMatches":@(proof.contextURIMatches),
        @"currentPresenceKnown":@(proof.currentPresenceKnown),@"currentPresent":@(proof.currentPresent),
        @"currentURIKnown":@(proof.currentURIKnown),@"currentURIMatches":@(proof.currentURIMatches),
        @"currentUIDKnown":@(proof.currentUIDKnown),@"currentUIDMatches":@(proof.currentUIDMatches),
        @"controllerURIKnown":@(proof.controllerURIKnown),@"controllerURIMatches":@(proof.controllerURIMatches),
        @"reads":@(proof.reads)};
    return @{@"requested":@(requested),@"hasHeldCoreWork":@(hasHeldWork),
        @"cleanupFallback":@(cleanupFallback),@"controllerDiscovered":@(controllerDiscovered),
        @"proof":identity,
        @"fallbackEligible":@(SGAutoDJCachedContextReaderAllowsUncataloguedCurrentWorkFallback(
            requested,hasHeldWork,cleanupFallback,proof.exact()))};
}
#endif
// Keeps Core work lexically inside the native shared-owner lifetime. This does
// not turn the pointer into a lease: callers must finish synchronously.
template<class Owner,class Work>
auto SGAutoDJCachedContextReaderWithHeldOwner(const std::shared_ptr<Owner>& owner,Work&& work)
    -> decltype(work(owner.get())) {
    if(!owner)return {};
    return work(owner.get());
}
#if defined(__OBJC__)
// A stale delivery cannot erase an immutable result already produced on Core.
// Preserve it as evidence, but require the caller to reacquire current proof.
// This helper never grants retry permission for admitted or unknown work.
inline NSDictionary *SGAutoDJCachedContextReaderHandoffFailure(NSDictionary *base,
    NSDictionary *answer, NSString *reason) {
    NSMutableDictionary *failure=[base mutableCopy];
    failure[@"available"]=@NO;failure[@"reason"]=reason;
    NSDictionary *held=[answer[@"heldCoreWork"]isKindOfClass:NSDictionary.class]?answer[@"heldCoreWork"]:nil;
    const BOOL admitted=held||[answer[@"heldCoreWorkAdmitted"]isEqual:@YES];
    const BOOL invoked=[held[@"invoked"]isEqual:@YES]||[held[@"nativeCallInvoked"]isEqual:@YES];
    const BOOL completed=[held[@"originalNativeRefreshCompleted"]isEqual:@YES]||[held[@"nativeReturnCompleted"]isEqual:@YES];
    const BOOL readOnly=[held[@"invoked"]isEqual:@NO]&&!invoked&&[held[@"acceptanceUnknown"]isEqual:@NO];
    const BOOL unknown=[answer[@"acceptanceUnknown"]isEqual:@YES]||[held[@"acceptanceUnknown"]isEqual:@YES]||
        (admitted&&!((invoked&&completed)||readOnly));
    if(held){
        failure[@"heldCoreWork"]=[held copy];
        failure[@"heldCoreEvidenceStale"]=@YES;
        failure[@"heldCoreEvidenceStaleReason"]=reason;
    }
    if(admitted||unknown){
        failure[@"heldCoreWorkAdmitted"]=@YES;
        failure[@"acceptanceUnknown"]=@(unknown);
        failure[@"invocationKnown"]=@(!unknown);
        failure[@"retryAllowed"]=@NO;
    }else if([answer[@"retryAllowed"]isEqual:@NO]){
        failure[@"retryAllowed"]=@NO;
    }
    return [failure copy];
}
NSDictionary *SGAutoDJCachedContextReaderFlagsOnHeldContext(const void *context,
    const std::string &expectedContextURI, SGAutoDJCachedContextMetadataGetter getter,
    bool exactSourceRecord);
#endif
