#pragma once
#import <Foundation/Foundation.h>

// GetQueue can echo the new gain and EQ but leave a speed ramp and the
// old automatic low-pass on B. Only prepare a correction after the caller
// has verified this pair's applied receipt and BOTH materialized clocks.
// The player compares every incoming field again before consuming this.
static inline NSDictionary *SGDJIncomingEnvelope(NSDictionary *plan, NSDictionary *b) {
    if (![plan[@"djMixCandidate"] isEqual:@YES] || ![plan[@"speedB"] isEqual:@1] ||
        ![plan[@"knownPreset"] isEqual:@YES] || ![b isKindOfClass:NSDictionary.class]) return nil;
    NSString *speed=@"audio.speed_automation", *cut=@"audio.fade_in_filter_cutoff_curves",
             *res=@"audio.fade_in_filter_resonance_curves";
    // Match exactly the stock B filter, not a custom, unknown or selected
    // sweep. The native preset must explicitly resolve to FILTER_NONE.
    BOOL filter=[plan[@"filterStyleID"] isEqual:@0] &&
        [plan[@"dj"][@"gainPolicy"] isEqual:@"phrase-power"] &&
        [b[cut] isEqual:@"[{\"start_point\":0,\"end_point\":0.5,\"fade_curve\":[{\"x\":0,\"y\":0},{\"x\":0,\"y\":0},{\"x\":1,\"y\":0.5},{\"x\":1,\"y\":0.5}]},{\"start_point\":0.5,\"end_point\":1,\"fade_curve\":[{\"x\":0,\"y\":0.5},{\"x\":1,\"y\":0.5}]}]"] &&
        [b[res] isEqual:@"[{\"start_point\":0,\"end_point\":1,\"fade_curve\":[{\"x\":0,\"y\":0.5},{\"x\":1,\"y\":0.5}]}]"];
    if (!filter && !b[speed]) return nil;
    NSMutableDictionary *before=[NSMutableDictionary dictionary];
    NSUInteger bytesLeft=512*1024;
    for (NSString *key in b) {
        if (![key isKindOfClass:NSString.class]) return nil;
        if (![key hasPrefix:@"audio.fade_in_"] && ![key isEqual:@"audio.fade_overlap"] &&
            ![key isEqual:speed]) continue;
        if (![b[key] isKindOfClass:NSString.class] || [b[key] length]>65536 || before.count>=64) return nil;
        NSData *bytes=[b[key] dataUsingEncoding:NSUTF8StringEncoding];
        if (!bytes.length || bytes.length>65536 || bytes.length>bytesLeft) return nil;
        bytesLeft-=bytes.length;
        before[key]=bytes;
    }
    if (!before[@"audio.fade_in_duration"] || !before[@"audio.fade_overlap"]) return nil;
    NSMutableDictionary *after=[before mutableCopy];
    [after removeObjectForKey:speed];
    if (filter) [after removeObjectsForKeys:@[cut,res]];
    return @{@"original":[before copy],@"selected":[after copy]};
}
