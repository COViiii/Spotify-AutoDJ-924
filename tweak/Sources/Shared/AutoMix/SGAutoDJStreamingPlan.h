// Control-thread Spotify streaming recipe planning. No audio buffers or private calls here.
#ifndef SG_AUTO_DJ_STREAMING_PLAN_H
#define SG_AUTO_DJ_STREAMING_PLAN_H
#import <Foundation/Foundation.h>
#include <stdint.h>
#include <math.h>
#define SGAutoDJPreferredStyleKey @"spotifyglass.autodj.preferredStyle"

// Both fades must describe the same real duration. After 9.2.4 refreshes
// a beatmatched context or queue, fade_overlap can use A's source clock.
// The bound incoming fade itself must always be on B's source clock.
static inline BOOL SGAutoDJFadeClocksMatch(double spanA, double rateA, double rateB,
    double fadeB, double overlap, BOOL allowSourceClock) {
    if (!isfinite(spanA) || spanA<1000. || spanA>45000. ||
        !isfinite(rateA) || rateA<.8 || rateA>1.2 || !isfinite(rateB) || rateB<.8 || rateB>1.2 ||
        !isfinite(fadeB) || !isfinite(overlap)) return NO;
    double wallMs=spanA/rateA;
    return fabs(fadeB-wallMs*rateB)<=1. &&
        (fabs(overlap-wallMs)<=1. || (allowSourceClock && overlap==spanA));
}

// Read-only summary for comparing Spotify-generated recommendations. No recipe.
// The response must identify both exact tracks. Call on the analysis queue.
FOUNDATION_EXPORT NSDictionary *SGAutoDJClubSourceProfile(NSData *response, NSString *outURI,
    NSString *inURI, double sourceDuration);

// Read only the source BPM of the final, stationary successor. A temporary
// speed change must be independently consistent with the two beat grids.
FOUNDATION_EXPORT NSDictionary *SGAutoDJClubSuccessorProfile(NSData *response, NSString *outURI,
    NSString *inURI, double incomingDuration);

// Encode exactly one es_automix.proto TrackPair. Speeds must be finite, in [.5, 2].
// Exact Spotify cue and preset. Prefer longer phrases in the order Spotify supplied.
FOUNDATION_EXPORT NSDictionary *SGAutoDJSpotifyMenuPlan(NSData *response, NSString *outURI,
    NSString *inURI, double outgoingSeconds, double incomingSeconds, double position, BOOL preferLong);

// Verified current pair only. Keep the typed source clock separate from the UI bound.
FOUNDATION_EXPORT NSDictionary *SGAutoDJPerformancePlan(NSData *response, NSString *outURI, NSString *inURI,
    double outgoingSeconds, double incomingSeconds, double presentationLimit, double position, BOOL preferLong);

// Optional original entry from a verified adjacent recommendation. A
// missing value leaves the ordinary phrase search unchanged. Zero is valid.
FOUNDATION_EXPORT NSDictionary *SGAutoDJPerformancePlanForPreparedEntry(NSData *response, NSString *outURI,
    NSString *inURI, double outgoingSeconds, double incomingSeconds, double presentationLimit, double position,
    BOOL preferLong, NSNumber *preparedEntryMs);

// A positive, confirmed offset describes A's audible timeline after
// a previous recommendation. It never changes the source limits or B.
FOUNDATION_EXPORT NSDictionary *SGAutoDJPerformancePlanForSourceClock(NSData *response, NSString *outURI,
    NSString *inURI, double outgoingSeconds, double incomingSeconds, double presentationLimit, double position,
    BOOL preferLong, NSNumber *preparedEntryMs, double earlierSeconds);

// Stage a confirmed vocal release while a manually queued pair is being
// prepared. The choice of live effect remains independent of this curve.
FOUNDATION_EXPORT NSDictionary *SGAutoDJPerformancePlanForPlayback(NSData *response, NSString *outURI, NSString *inURI,
    double outgoingSeconds, double incomingSeconds, double presentationLimit, double position, BOOL preferLong,
    NSNumber *preparedEntryMs, double earlierSeconds, BOOL prepareRelease);

// Only after the normal menu fails for an explicit queue insertion.
FOUNDATION_EXPORT NSDictionary *SGAutoDJQueuedMenuPlan(NSData *response, NSString *outURI,
    NSString *inURI, double outgoingSeconds, double incomingSeconds, double position);

FOUNDATION_EXPORT NSData *SGAutoDJComputedTransitionsRequest(NSString *outURI, NSString *inURI,
    double itemSpeedA, double itemSpeedB, NSString **error);

// ESPUpdateContextTrackRequest {sessionId:1, contextTrack:2}; context track URI:1, uid:2,
// metadata map:3 (entry key:1/value:2). Omit optional loggingParams. All metadata is preserved;
// literal string key ordering makes encoding deterministic. Requires a 22-base62 Spotify track ID, nonempty
// session/uid, string keys/values, <=4096 entries, key <=4096 bytes, value <=65536 bytes, and
// encoded request <=1 MiB. Invalid input returns nil with error. This only encodes a request.
FOUNDATION_EXPORT NSData *SGAutoDJContextTrackUpdateRequest(NSString *sessionID, NSString *uri,
    NSString *uid, NSDictionary<NSString *, NSString *> *metadata, NSString **error);

// ResponseWithReasons: error:1 enum OK0/FORBIDDEN1/NOT_FOUND2/CONFLICT3, reasons:2 string.
// Empty bytes are valid proto3 default OK. HTTP/native transport success alone is not an ACK.
// At most 64 KiB; strict wire framing, known-field types, singular duplicates and enum values.
// Unknown fields are ignored. Failure returns a human error with reason text capped at 512 UTF-16
// units, with control characters replaced by spaces. Success clears error.
FOUNDATION_EXPORT BOOL SGAutoDJContextUpdateSucceeded(NSData *response, NSString **error);

// Decode one GetComputedTransitionsResponse entry, validate native cues, and select one intact
// overlap/preset pair. Units: caller times are seconds; returned startAms/startBms/durationMs are
// source milliseconds. A ends at startA+duration; beatmatched B ends at startB+duration*speedB/speedA.
// A must start at least two seconds after outgoingPosition, so re-plan if playback advances before
// committing the recipe. A known, positive outgoingDuration is required. Incoming duration <=0
// means unknown. All scalar arguments must be finite; requested blend must be positive.
//
// Policy is ours, not a recovered Apple phrase policy: prefer the beatmatched algorithm group;
// within it give 8/16 bars more weight than other multiples of four. Favor length fit, later cues,
// lower native ranks and higher finite native scores. Blend length is a preference, never a cue
// truncation. SGAutoDJSelect performs the seeded weighted choice. Native zero/negative scores are
// usable. Preset types 1..4 and signed IDs are retained without translation.
//
// Result: recipe (base64 Transition, preference ON=2/OFF=1), startAms, startBms, durationMs,
// speedA/B, durationBars, isBeatmatched, presetID, presetType, algorithm, selectionScore,
// nativeTransitionRank/nativePresetRank (zero based), nativeTransitionScore/nativePresetScore
// (NSNull when absent/nonfinite), candidateCount, preferredCount, selectionDraw, and totalWeight.
// Unknown overlap/preset fields and nested automation bytes are preserved verbatim. Wire framing
// is checked through the preset level; opaque automation payloads remain the native DSP's input.
// Limits: 4 MiB response, 256 transitions and 1024 total ranked wire presets. Duplicate known singular
// fields, unsupported group wire types and malformed/overflowed framing fail closed.
FOUNDATION_EXPORT NSDictionary *SGAutoDJStreamingPlan(NSData *response,
    NSString *outURI, NSString *inURI, double outgoingDuration, double incomingDuration,
    double outgoingPosition, double blendSeconds, uint64_t seed, NSString **error);

// Primary techniques: slow-down/speed-up, reverb, echo/delay, filter,
// underwater/low-pass, loop and stutter. Family geometry is a secondary
// suitability guide. Consider only eligible intact native arrangements and
// bounded known outgoing effect variants; never lengthen or invent cues.
// No suitable technique => explicit conservative-fallback, djMixCandidate=NO.
// technique/strategy describe the primary behavior; suitability is the family.
// This classification is NOT audible behavior, beat-phase or listening proof.
// For an exact source-bounded menu containing only short nonbeat 1x geometries
// with consistently incompatible BPM evidence, the result can request a local
// outgoing echo (localEchoSubstitutionRequested=YES, effectVariant=native-echo-out).
// The base recipe and cue geometry remain the selected native bytes; runtime
// must pass exact clean-base pre-write proof before local DSP can arm. This
// request alone never proves echo was applied.
// The legacy entry above retains its ranking policy. Both automatic entries
// reject repetitions without content/window proof before ranking or fallback.
FOUNDATION_EXPORT NSDictionary *SGAutoDJStreamingDJPlan(NSData *response,
    NSString *outURI, NSString *inURI, double outgoingDuration, double incomingDuration,
    double outgoingPosition, double blendSeconds, uint64_t seed, NSString **error);
FOUNDATION_EXPORT NSDictionary *SGAutoDJStreamingDJPlanWithEarliestExit(NSData *response,
    NSString *outURI, NSString *inURI, double outgoingDuration, double incomingDuration,
    double outgoingPosition, double blendSeconds, uint64_t seed,
    double earliestAllowedExitSourceSeconds, NSString **error);

// Same native candidate policy, with the bounded local-echo alternative enabled
// for callers that have independently verified exact autoplay recommendation
// adjacency. Do not use for album/playlist planning, future projections or
// diagnostic auditions.
FOUNDATION_EXPORT NSDictionary *SGAutoDJStreamingAutoplayDJPlan(NSData *response,
    NSString *outURI, NSString *inURI, double outgoingDuration, double incomingDuration,
    double outgoingPosition, double blendSeconds, uint64_t seed, NSString **error);
// Exact-autoplay recovery for a shortened current presentation countdown. Keeps
// the selected native overlap duration and incoming cue, shifting only outgoing
// cue A by the minimum whole number of BPM-A bars (at most eight) needed for the
// complete overlap to fit. Requires a known native effect, valid outgoing BPM,
// source bounds and outgoing lead. Available timed lyrics can veto a shift
// that adds a vocal collision or cuts a phrase.
FOUNDATION_EXPORT NSDictionary *SGAutoDJStreamingAutoplayRetimedPlan(NSData *response,
    NSString *outURI, NSString *inURI, double outgoingDuration, double incomingDuration,
    double outgoingPosition, double blendSeconds, double presentationDuration, uint64_t seed,
    NSDictionary **candidateAudit, NSString **error);

// Same response recovery for a verified current pair. The original pair policy
// still determines the eligible techniques when the current cue is retimed.
FOUNDATION_EXPORT NSDictionary *SGAutoDJStreamingCurrentRetimedPlan(NSData *response,
    NSString *outURI, NSString *inURI, double outgoingDuration, double incomingDuration,
    double outgoingPosition, double blendSeconds, double presentationDuration, uint64_t seed,
    BOOL autoplay, NSDictionary **audit, NSString **error);

// Apply the current player's real countdown boundary before ranking source-bounded candidates.
FOUNDATION_EXPORT NSDictionary *SGAutoDJStreamingCurrentDJPlan(NSData *response,
    NSString *outURI, NSString *inURI, double outgoingDuration, double incomingDuration,
    double presentationDuration, double outgoingPosition, double blendSeconds, uint64_t seed,
    BOOL autoplay, NSDictionary **audit, NSString **error);

// Manual queue entries prefer a short native handoff when both songs keep a safe phrase boundary.
FOUNDATION_EXPORT NSDictionary *SGAutoDJStreamingCurrentDJPlanForQueue(NSData *response, NSString *outURI, NSString *inURI,
    double outgoingDuration, double incomingDuration, double presentationDuration, double outgoingPosition,
    double blendSeconds, uint64_t seed, BOOL autoplay, BOOL manualNext, NSDictionary **audit, NSString **error);

// Reserve 16 seconds for the two writes, 2 for cutoff and 2 for planning.
FOUNDATION_EXPORT NSDictionary *SGAutoDJStreamingStagedDJPlanForQueue(NSData *response, NSString *outURI, NSString *inURI,
    double outgoingDuration, double incomingDuration, double presentationDuration, double outgoingPosition,
    double blendSeconds, uint64_t seed, BOOL autoplay, BOOL manualNext, NSDictionary **audit, NSString **error);

// Source-clock cue-only fallback for a bounded live outgoing echo. It accepts
// only an intact native nonbeat candidate with exact pair identities, 1x source
// geometry and source-bounded cue; it does not select or publish a native recipe.
FOUNDATION_EXPORT NSDictionary *SGAutoDJStreamingEchoFallbackCue(NSData *response,
    NSString *outURI, NSString *inURI, double outgoingDuration, double incomingDuration,
    double outgoingPosition, NSString **error);

#if SG_DRIVER
// Individual audible verification only. Select the requested family or native effect
// through the SAME source bounds, tempo, effect-side and rhythm-window policy. A style
// with no eligible native candidate returns nil; never relabel a different fallback.
// This cannot authorize missing silence/vocal/phase evidence or manufacture cues.
FOUNDATION_EXPORT NSDictionary *SGAutoDJStreamingStyleAuditionPlan(NSData *response,
    NSString *outURI, NSString *inURI, double outgoingDuration, double incomingDuration,
    double outgoingPosition, double blendSeconds, uint64_t seed, NSString *style, NSString **error);
// Exact-recipe pin for a driver-only style audition. The requested style is
// checked against the decoded variant before the pinned candidate is returned.
FOUNDATION_EXPORT NSDictionary *SGAutoDJStreamingStyleAuditionPlanMatchingRecipeSHA256(NSData *response,
    NSString *outURI, NSString *inURI, double outgoingDuration, double incomingDuration,
    double outgoingPosition, double blendSeconds, uint64_t seed, NSString *style,
    NSString *recipeSHA256, NSString **error);
// Read-only discovery when hash is nil; exact candidate revalidation when a
// hash is supplied. The discovery result carries diagnosticDiscoveryOnly=YES
// and must never enter a publisher.
FOUNDATION_EXPORT NSDictionary *SGAutoDJStreamingNativeReverbOverBasePlan(NSData *response,
    NSString *outURI, NSString *inURI, double outgoingDuration, double incomingDuration,
    double outgoingPosition, double blendSeconds, uint64_t seed, NSString *recipeSHA256,
    NSString **error);
// Driver-only diagnostic selector. The hash filters already decoded, admissible
// native recipes; it cannot inject recipe bytes or relax candidate policy.
FOUNDATION_EXPORT NSDictionary *SGAutoDJStreamingDJPlanMatchingRecipeSHA256(NSData *response,
    NSString *outURI, NSString *inURI, double outgoingDuration, double incomingDuration,
    double outgoingPosition, double blendSeconds, uint64_t seed,
    double earliestAllowedExitSourceSeconds, NSString *recipeSHA256, NSString **error);
// Driver-only exact native candidate audition for a phrase-aligned EQ/bass arrangement.
// The SHA selects the exact decoded recipe; this never creates or rewrites cue geometry.
FOUNDATION_EXPORT NSDictionary *SGAutoDJStreamingPhraseAlignedEQAuditionPlanMatchingRecipeSHA256(NSData *response,
    NSString *outURI, NSString *inURI, double outgoingDuration, double incomingDuration,
    double outgoingPosition, double blendSeconds, uint64_t seed,
    double earliestAllowedExitSourceSeconds, NSString *recipeSHA256, NSString **error);
// Driver-only bounded audit of the decoded native candidate menu. The summary is
// returned even when planning rejects the response; it contains no raw audio or recipe bytes.
FOUNDATION_EXPORT NSDictionary *SGAutoDJStreamingDJPlanWithCandidateAudit(NSData *response,
    NSString *outURI, NSString *inURI, double outgoingDuration, double incomingDuration,
    double outgoingPosition, double blendSeconds, uint64_t seed,
    double earliestAllowedExitSourceSeconds, NSDictionary **candidateAudit, NSString **error);
FOUNDATION_EXPORT NSDictionary *SGAutoDJStreamingAutoplayDJPlanWithCandidateAudit(NSData *response,
    NSString *outURI, NSString *inURI, double outgoingDuration, double incomingDuration,
    double outgoingPosition, double blendSeconds, uint64_t seed,
    double earliestAllowedExitSourceSeconds, NSDictionary **candidateAudit, NSString **error);
// Shared driver-only admission predicate for the bounded 8-second geometry audition.
// It admits only a short native-original fallback or a short native outgoing filter;
// the runtime still binds a current exact autoplay occurrence before use.
FOUNDATION_EXPORT NSDictionary *SGAutoDJStreamingGeometryTrialEligibility(NSDictionary *regularPlan);
// The selected ordinary plan hash pins the exact incoming native transition/preset
// before the driver-only geometry edit. No candidate reranking or effects relabelling.
FOUNDATION_EXPORT NSDictionary *SGAutoDJStreamingGeometryAuditionPlanMatchingRecipeSHA256(
    NSData *response, NSString *outURI, NSString *inURI, double outgoingDuration, double incomingDuration,
    double outgoingPosition, double blendSeconds, uint64_t seed, NSString *regularRecipeSHA256, NSString **error);
#endif
#endif

FOUNDATION_EXPORT NSString *SGRecipeSHA256(NSData *recipe);

FOUNDATION_EXPORT BOOL SGAutoDJMatchesUnityTransitionRequest(NSData *request, NSString *outURI, NSString *inURI);
