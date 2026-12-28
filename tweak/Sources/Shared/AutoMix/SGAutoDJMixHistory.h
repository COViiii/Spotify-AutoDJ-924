#import <Foundation/Foundation.h>

// A ready signal, a UI caption or an empty stage is never audio evidence.
static inline BOOL SGAutoDJHistoryHasOverlap(id details) {
    return [details isKindOfClass:NSDictionary.class] &&
        [details[@"outcome"] isEqual:@"two-source-overlap-confirmed"];
}

static inline NSString *SGAutoDJHistoryTitle(id value) {
    if (![value isKindOfClass:NSString.class] || ![value length] || [value length]>512 ||
        [value hasPrefix:@"spotify:"]) return nil;
    return value;
}

// Invoked by the presentation observer on the first confirmed post-render
// match for the exact prepared pair. A match establishes overlap, not FX.
FOUNDATION_EXPORT void SGAutoDJRecordConfirmedMixOverlap(NSDictionary *pair);
// Records the player presentation state, including cue-driven indications.
FOUNDATION_EXPORT void SGAutoDJRecordMixPresentation(NSDictionary *pair, BOOL mixing);

BOOL SGAutoDJIsAnalysisCallback(id callback);
void SGAutoDJRecordMenuSelection(NSDictionary *snapshot, NSDictionary *plan);

FOUNDATION_EXPORT NSDictionary *SGAutoDJTakeNativeMenuFallback(NSDictionary *pair, NSData *response, uint64_t revision);
FOUNDATION_EXPORT void SGAutoDJRecordNativeMenuFallback(NSDictionary *pair, NSDictionary *plan);
