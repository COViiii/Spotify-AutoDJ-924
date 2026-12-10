#if SG_DRIVER
#include "SGNativeCalculationScopeProbe.h"
namespace {sg_calculation_scope::Recorder recorder;}
extern "C" {
__attribute__((visibility("hidden"))) uintptr_t SGNativeCalculationScopeOriginalTarget=0;
__attribute__((visibility("hidden"))) uintptr_t SGNativeAdvanceScopeOriginalTarget=0;
__attribute__((visibility("hidden"))) void SGNativeCalculationScopeObserve(const sg_calculation_scope::Entry *entry) noexcept {
    if(entry)recorder.observeOuterCallback(*entry);
}
__attribute__((visibility("hidden"))) void SGNativeAdvanceScopeObserve(const sg_calculation_scope::Entry *entry) noexcept {
    if(entry)recorder.observeAdvance(*entry);
}
}
bool SGNativeCalculationScopeArmOnCore(const sg_calculation_scope::Proof &proof,const char *uri,size_t uriBytes,const char *uid,size_t uidBytes,sg_calculation_scope::Read reader) noexcept {
    return recorder.arm(proof,uri,uriBytes,uid,uidBytes,reader);
}
void SGNativeCalculationScopeStop() noexcept {recorder.stop();}
bool SGNativeCalculationScopeIsArmed() noexcept {return recorder.isArmed();}
size_t SGNativeCalculationScopeCopy(sg_calculation_scope::Event *out,size_t capacity,uint64_t &dropped,bool *available) noexcept {return recorder.copy(out,capacity,dropped,available);}
#endif
