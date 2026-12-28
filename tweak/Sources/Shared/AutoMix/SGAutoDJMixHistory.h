#import <Foundation/Foundation.h>

// Invoked by the presentation observer on the first confirmed post-render
// match for the exact prepared pair. A match establishes overlap, not FX.
FOUNDATION_EXPORT void SGAutoDJRecordConfirmedMixOverlap(NSDictionary *pair);
// Records the player presentation state, including cue-driven indications.
FOUNDATION_EXPORT void SGAutoDJRecordMixPresentation(NSDictionary *pair, BOOL mixing);

BOOL SGAutoDJIsAnalysisCallback(id callback);
void SGAutoDJRecordMenuSelection(NSDictionary *snapshot, NSDictionary *plan);

FOUNDATION_EXPORT NSDictionary *SGAutoDJTakeNativeMenuFallback(NSDictionary *pair, NSData *response, uint64_t revision);
FOUNDATION_EXPORT void SGAutoDJRecordNativeMenuFallback(NSDictionary *pair, NSDictionary *plan);
