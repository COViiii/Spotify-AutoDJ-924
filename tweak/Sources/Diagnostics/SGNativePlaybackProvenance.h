#import <Foundation/Foundation.h>

#if SG_DRIVER
#ifdef __cplusplus
extern "C" {
#endif
// Read-only, version-bound inspection. Called off main by the diagnostic driver.
// Optional expectedSessionID reports only equality/byte length. Optional trackURI
// requires that session ID; trackUID selects an additional exact UID lookup.
// Matching expectedSessionID also enables restriction-count and publisher-address
// inspection on the held session. The exact pipeline can expose up to64 child
// vtable/method addresses without invoking children. A mismatch skips these reads and lookups.
// An exact same-record URI/UID match may also report cached recipe presence and
// mode-auto booleans using a prologue-checked native const getter; no values escape.
// Returned lookup booleans do not prove URI
// uniqueness and must never authorize a production occurrence update.
NSDictionary *SGNativePlaybackProvenanceCommand(NSDictionary *params, NSString **error);
// Diagnostic only; default status/off. Start checks main playback separately, then
// binds the exact Core session/cached source. This is not atomic native-current proof.
// Stop disarms recording; an installed transparent forwarder stays installed.
NSDictionary *SGNativeUpdateProbeCommand(NSDictionary *params, NSString **error);
// Read-only outer calculator/advance observer; selected-pair authority is unproved.
NSDictionary *SGNativeCalculationScopeProbeCommand(NSDictionary *params, NSString **error);
// Diagnostic-only asynchronous arm from an immutable exact A→B binding. The
// call returns immediately; completion runs on Main and contains the actual arm
// result. It never changes native renderer arguments.
void SGNativeCalculationScopeArmIncomingAsync(NSDictionary *binding,
                                               void (^completion)(NSDictionary *result));
// Submit a selected recommendation recipe from the runtime. Called off Main.
NSDictionary *SGNativeSubmitAutoplayRecipe(NSDictionary *candidate);
// Explicit action-only diagnostic: status/probe/refresh/restore; trusted Main input only.
NSDictionary *SGNativeCurrentRecipeRefreshCommand(NSDictionary *params, NSString **error);
#ifdef __cplusplus
}
#endif
#endif
