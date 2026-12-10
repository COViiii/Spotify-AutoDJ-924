// Read-only supplied-analysis probe. Never attaches audio or changes Spotify state.
#if SG_DRIVER
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import "SGAutoDJPlanner.h"
#include <errno.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

static BOOL number(id value, double *out) {
    if (![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return NO;
    double d = [value doubleValue];
    if (!isfinite(d)) return NO;
    *out = d;
    return YES;
}

static BOOL integer(id value, int64_t *out) {
    double d;
    if (!number(value, &d)) return NO;
    // Preserve integer NSNumber values without a conversion through Double (notably INT64_MAX).
    const char *type = [value objCType];
    if (strchr("csilq", type[0]) && type[1] == '\0') { *out = [value longLongValue]; return YES; }
    if (strchr("CSILQ", type[0]) && type[1] == '\0') {
        unsigned long long u = [value unsignedLongLongValue];
        if (u > INT64_MAX) return NO;
        *out = (int64_t)u; return YES;
    }
    // Decimal-backed JSON numbers can carry more precision than Double. Compare exactly first.
    if ([value isKindOfClass:NSDecimalNumber.class]) {
        NSDecimalNumber *n = value;
        NSDecimalNumberHandler *round = [NSDecimalNumberHandler decimalNumberHandlerWithRoundingMode:NSRoundDown scale:0
            raiseOnExactness:NO raiseOnOverflow:NO raiseOnUnderflow:NO raiseOnDivideByZero:NO];
        if ([n compare:[n decimalNumberByRoundingAccordingToBehavior:round]] != NSOrderedSame ||
            [n compare:[NSDecimalNumber decimalNumberWithString:@"-9223372036854775808"]] == NSOrderedAscending ||
            [n compare:[NSDecimalNumber decimalNumberWithString:@"9223372036854775807"]] == NSOrderedDescending) return NO;
        *out = n.longLongValue; return YES;
    }
    if (floor(d) != d || d < -0x1p63 || d >= 0x1p63) return NO;
    *out = (int64_t)d; return YES;
}

static id jsonArgument(id value) {
    if (![value isKindOfClass:NSString.class]) return value;
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    return data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingFragmentsAllowed error:NULL] : nil;
}

static NSDictionary *bad(NSString **error, NSString *message) {
    if (error) *error = message;
    return nil;
}

NSDictionary *SGAutoDJPlanCommand(NSDictionary *params, NSString **error) {
    if (error) *error = nil;
    if (![params isKindOfClass:NSDictionary.class]) return bad(error, @"Expected parameter dictionary");
    id seedText = params[@"seed"];
    if (![seedText isKindOfClass:NSString.class] || ![seedText length] || [seedText length] > 20)
        return bad(error, @"seed must be a decimal uint64 string");
    const char *digits = [seedText UTF8String];
    for (NSUInteger i = 0; i < [seedText length]; ++i) {
        unichar digit = [seedText characterAtIndex:i];
        if (digit < '0' || digit > '9') return bad(error, @"seed must contain decimal digits only");
    }
    errno = 0; char *end = NULL;
    unsigned long long seed = strtoull(digits, &end, 10);
    if (errno == ERANGE || !end || *end) return bad(error, @"seed is outside uint64 range");
    id candidates = jsonArgument(params[@"candidates"]);
    if (![candidates isKindOfClass:NSArray.class] || [candidates count] > 256)
        return bad(error, @"candidates must be a JSON array of at most 256 entries");
    SGAutoDJCandidate entries[256]; SGAutoDJSelectionEntry scratch[256];
    NSUInteger count = [candidates count];
    for (NSUInteger i = 0; i < count; ++i) {
        id c = candidates[i]; int64_t algorithm, style; double score;
        if (![c isKindOfClass:NSDictionary.class] || !integer(c[@"algorithm"], &algorithm) || algorithm < 0 || algorithm > 7 ||
            !integer(c[@"styleID"], &style) || !number(c[@"score"], &score))
            return bad(error, @"Each candidate requires algorithm 0..7, signed int64 styleID and finite numeric score");
        entries[i] = (SGAutoDJCandidate){(SGAutoDJAlgorithm)algorithm, style, score};
    }
    SGAutoDJTimeMap map = {0}; double songTime = 0, transitionTime = 0, mappedTransition = 0, mappedSong = 0, rate = 0;
    BOOL hasMap = params[@"map"] != nil;
    if (hasMap) {
        id m = jsonArgument(params[@"map"]);
        if (![m isKindOfClass:NSDictionary.class]) return bad(error, @"map must be a JSON object");
        id ramp = m[@"hasRamp"];
        if (![ramp isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)ramp) != CFBooleanGetTypeID() ||
            !number(m[@"songAnchor"], &map.songAnchor) || !number(m[@"transitionAnchor"], &map.transitionAnchor) ||
            !number(m[@"rampStart"], &map.rampStart) || !number(m[@"rampEnd"], &map.rampEnd) ||
            !number(m[@"startRate"], &map.startRate) || !number(m[@"endRate"], &map.endRate) ||
            !number(m[@"songTime"], &songTime) || !number(m[@"transitionTime"], &transitionTime))
            return bad(error, @"map requires boolean hasRamp and finite numeric anchors, ramp bounds, rates and query times");
        map.hasRamp = [ramp boolValue];
        if (!SGAutoDJTimeMapValid(&map) || !SGAutoDJTransitionTime(&map, songTime, &mappedTransition) ||
            !SGAutoDJSongTime(&map, transitionTime, &mappedSong) || !SGAutoDJPlaybackRate(&map, transitionTime, &rate))
            return bad(error, @"Invalid time map or query");
    }
    BOOL hasTempo = params[@"tempo"] != nil;
    SGAutoDJTempoMatch tempoMatch = {0};
    double tolerance = SG_AUTO_DJ_BEAT_MATCHED_TEMPO_TOLERANCE;
    if (hasTempo) {
        id t = jsonArgument(params[@"tempo"]);
        double first, second; int64_t firstRepresentation, secondRepresentation;
        if (![t isKindOfClass:NSDictionary.class] || !number(t[@"firstValue"], &first) ||
            !number(t[@"secondValue"], &second) || !integer(t[@"firstRepresentation"], &firstRepresentation) ||
            !integer(t[@"secondRepresentation"], &secondRepresentation) || firstRepresentation < 0 || firstRepresentation > 1 ||
            secondRepresentation < 0 || secondRepresentation > 1 ||
            (t[@"tolerance"] && !number(t[@"tolerance"], &tolerance)))
            return bad(error, @"tempo requires finite numeric values, integer representations 0 or 1 and optional finite tolerance");
        if (!SGAutoDJCompareTempos((SGAutoDJTempo){first, (SGAutoDJTempoRepresentation)firstRepresentation},
                                  (SGAutoDJTempo){second, (SGAutoDJTempoRepresentation)secondRepresentation},
                                  tolerance, &tempoMatch))
            return bad(error, @"Invalid tempo comparison");
    }
    SGAutoDJSelection selection;
    SGAutoDJResult result = SGAutoDJSelect(entries, count, (uint64_t)seed, scratch, 256, &selection);
    if (result != SGAutoDJOK) return bad(error, [NSString stringWithFormat:@"Selection failed (%u)", (unsigned)result]);
    SGAutoDJCandidate selected = entries[selection.candidateIndex];
    int64_t selectedWeight = 0;
    for (size_t i = 0; i < selection.preferredCount; ++i)
        if (scratch[i].candidateIndex == selection.candidateIndex) selectedWeight = scratch[i].weight;
    NSMutableDictionary *output = [@{@"candidateIndex": @(selection.candidateIndex), @"styleID": @(selected.styleID),
        @"algorithm": @(selected.algorithm), @"algorithmName": @(SGAutoDJAlgorithmName(selected.algorithm)),
        @"candidateCount": @(count), @"preferredCount": @(selection.preferredCount), @"priorityGroup": @(selection.priorityGroup),
        @"selectedWeight": @(selectedWeight), @"score": @(selected.score), @"totalWeight": @(selection.totalWeight), @"draw": [NSString stringWithFormat:@"%llu", (unsigned long long)selection.draw],
        @"seed": [NSString stringWithFormat:@"%llu", seed], @"rendererAttached": @NO, @"sourceBackend": @"supplied-analysis"} mutableCopy];
    if (hasMap) output[@"map"] = @{@"transitionTimeForSongTime": @(mappedTransition), @"songTimeForTransitionTime": @(mappedSong), @"playbackRate": @(rate)};
    if (hasTempo) {
        NSString *relationship = tempoMatch.relationship == SGAutoDJTempoIdentical ? @"identical" :
            tempoMatch.relationship == SGAutoDJTempoSimilar ? @"similar" : @"incompatible";
        output[@"tempo"] = @{@"relationship": relationship, @"secondTempoScale": @(tempoMatch.secondTempoScale),
            @"logarithmicDistance": @(tempoMatch.logarithmicDistance), @"tolerance": @(tolerance)};
    }
    return output;
}
#endif
