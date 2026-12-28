#import <Foundation/Foundation.h>
#include <stdint.h>
#include <stddef.h>
#include <stddef.h>

NS_ASSUME_NONNULL_BEGIN
#ifdef __cplusplus
extern "C" {
#endif

// Raw native addresses are borrowed equality/read tokens and are only valid
// synchronously inside SGAutoDJCachedContextReaderPerform's held-Core block.
// Install only the UUID-bound routing hooks used by outgoing retention. This
// backend never installs the diagnostic resolve/determine event-ring hooks.
FOUNDATION_EXPORT BOOL SGAutoDJOutgoingTransitionPrepareRouting(void);
// Synchronously observe validated PCM returned by the native source reads.
// `pcm` is borrowed and must not escape the callback.
typedef void (*SGAutoDJSourcePCMObserver)(uintptr_t source, const float *pcm,
    size_t frames, uint64_t hostTicks);
FOUNDATION_EXPORT BOOL SGAutoDJInstallSourcePCMObserver(
    SGAutoDJSourcePCMObserver observer, BOOL (*active)(void));
// Exact adapter installed at the active player's AudioMetadata apply slot.
// Diagnostic observers may wrap this address; it owns timing projection and
// always forwards through the validated native original exactly once.
FOUNDATION_EXPORT uintptr_t SGAutoDJOutgoingTransitionAudioMetadataApplyHook(void);
// Install one explicitly recognized diagnostic observer over the Core adapter.
// The observer must forward to `forwardsTo` (the Core hook), exactly once;
// this API validates and conditionally replaces the same native vtable slot.
FOUNDATION_EXPORT BOOL SGAutoDJOutgoingTransitionRegisterAudioMetadataBridge(
    uintptr_t observer, uintptr_t forwardsTo);
FOUNDATION_EXPORT NSDictionary *SGAutoDJOutgoingTransitionWitness(
    const char * _Nullable currentURI, const char * _Nullable currentUID);
// Read-only classification of the exact active outgoing metadata before an
// autoplay recipe write. The complete map and exact route must be readable;
// this reports metadata presence only, never renderer/audibility proof.
FOUNDATION_EXPORT NSDictionary *SGAutoDJOutgoingTransitionInspectBaseEcho(
    uint64_t revision, const char *uri, const char *uid,
    int32_t expectedCue, int32_t expectedDuration);
#if SG_DRIVER
// Read-only exact current base inspection for a driver-only mix-bus audition.
// Reports whether filter/echo/reverb metadata families are present; no audio
// rendering or audibility is inferred.
FOUNDATION_EXPORT NSDictionary *SGAutoDJOutgoingTransitionInspectMixBusBase(
    uint64_t revision, const char *uri, const char *uid);
#endif
// The prior map must still belong to the same occurrence and audio output.
FOUNDATION_EXPORT NSDictionary *SGAutoDJOutgoingTransitionReplaceStyle(
    uint64_t revision, const char *uri, const char *uid, uintptr_t projectedSource,
    int32_t cue, int32_t duration, NSDictionary *priorFields);
FOUNDATION_EXPORT NSDictionary *SGAutoDJOutgoingTransitionApply(
    uint64_t revision, const char *uri, const char *uid, uintptr_t projectedSource,
    int32_t cue, int32_t duration);
#if SG_DRIVER
FOUNDATION_EXPORT NSDictionary *SGAutoDJOutgoingTransitionApplyEarlyFilterAudition(
    uint64_t revision, const char *uri, const char *uid, uintptr_t projectedSource,
    int32_t cue, int32_t duration);
// Driver-only native reverb audition. Preserves the exact six-field outgoing
// fade/EQ/filter base, adds only the six native reverb rows, and binds timing to
// the selected cue. It is reached only by an explicit style audition request.
FOUNDATION_EXPORT NSDictionary *SGAutoDJOutgoingTransitionApplyReverbOverNativeBaseAudition(
    uint64_t revision, const char *uri, const char *uid, uintptr_t projectedSource,
    int32_t cue, int32_t duration);
// Supplies a temporary outgoing AudioMetadata value to the engine's
// synchronous transition query. A NO result leaves forwarding to the caller.
FOUNDATION_EXPORT BOOL SGAutoDJOutgoingTransitionAuditionDetermine(
    uintptr_t outer, uintptr_t engine, const void *nativeOutgoing,
    void (^invoke)(const void *outgoing));
FOUNDATION_EXPORT BOOL SGAutoDJOutgoingTransitionCompiledCutoff(
    uintptr_t attacher, uint32_t *pointCount, uint64_t *signature);
#endif
// Same retention lease, with both the old active timing and the selected
// held-source map bound to an exact GetQueue replay.
FOUNDATION_EXPORT NSDictionary *SGAutoDJOutgoingTransitionApplyQueueReplay(
    uint64_t revision, const char *uri, const char *uid, uintptr_t projectedSource,
    int32_t cue, int32_t duration, NSDictionary *baselineTiming,
    NSDictionary *baselineMetadata, NSDictionary *selectedMetadata);
FOUNDATION_EXPORT NSDictionary *SGAutoDJOutgoingTransitionReconcile(
    uint64_t revision, const char *uri, const char *uid, NSDictionary *receipt,
    BOOL permitReapply);
FOUNDATION_EXPORT void SGAutoDJOutgoingTransitionCancel(
    uint64_t revision, const char *uri, const char *uid);
FOUNDATION_EXPORT BOOL SGAutoDJOutgoingTransitionNeedsCleanup(
    uint64_t revision, const char *uri, const char *uid);
FOUNDATION_EXPORT NSDictionary *SGAutoDJOutgoingTransitionRestore(
    uint64_t revision, const char *uri, const char *uid);

// Use only from the active player AudioMetadata apply hook. `self` and
// `metadata` are borrowed for this synchronous call and must not escape.
FOUNDATION_EXPORT BOOL SGAutoDJOutgoingTransitionForwardOwnedAudioTiming(
    void *self, const void *metadata, void (*original)(void *, const void *));

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
