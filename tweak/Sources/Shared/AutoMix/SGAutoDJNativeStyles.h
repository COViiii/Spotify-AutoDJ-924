#import <Foundation/Foundation.h>
#import "SGAutoDJStylePolicy.h"

// Static Spotify9.1.90 protobuf contract and complete six-style catalogue verified
// by build35 GetStylesForPresetId (22 native presets). No target code/DSP executes
// here. Present family overrides replace catalogue IDs, including explicit NONE0.
// A native fade preset can contain EQ; "crossfade" does not promise linear volume.
// Each entry: preset(NSData), effects(NSNumber SGAutoDJEffect mask), variant(NSString),
// knownPreset(NSNumber BOOL), outgoingOnlyEffects(NSNumber mask), rhythmEffectBeats(0
// when active span is unknown), rhythmEffectFullSpan(BOOL: use full overlap upper bound).
// First entry preserves the input bytes exactly.
// volumeStyleID/eqStyleID report effective PRESENT-aware catalogue IDs;
// catalogueShapeOnly is false when explicit curves override those shapes.
// These describe the selected native input, never measured audio rendering.
// Unknown constructs remain opaque, are never rewritten, and set knownPreset=NO.
// Variants use verified native style IDs, only from the conservative simpleFade/simpleCut
// bases with no existing filter/FX/rhythmic automation. Loop/stutter require matched rhythm.
// "underwater" means native low-pass-filter-out; "stutter" means native one-beat/halving loop.
// Explicit FX masks describe declared, point-bearing automation families; actual curve
// rendering still depends on native permission and nonzero fx_style. Explicit curves are
// preserved and always suppress generated variants. Signed unknown IDs remain opaque.
// Neither alias denotes a separate native DSP implementation. At most 9 entries are returned.
FOUNDATION_EXPORT NSArray<NSDictionary *> *SGAutoDJNativePresetVariants(
    NSData *preset, BOOL beatmatched, NSInteger bars, NSString **error);

// Audible-technique profile additionally uses the verified fullOverlap7/EQ1
// preset2 for loops and a short last-bar stutter. Its normalized outgoing block
// coordinates are validated by the9.1.90 native scheduler; repeat periods reuse
// native halvingEnd5 (1, .5, .25 beats). A returned rhythmEffectSpanFraction
// bounds active time within the native overlap; it is never the loop period.
// Legacy callers above retain their exact candidate catalogue.
FOUNDATION_EXPORT NSArray<NSDictionary *> *SGAutoDJAudibleNativePresetVariants(
    NSData *preset, BOOL beatmatched, NSInteger bars, NSString **error);
