#pragma once
#import <Foundation/Foundation.h>
#include <math.h>

// When the user replaces B, the player can retain the already loaded end
// of A. GetQueue then shows the new pair, while the renderer subtracts the
// new overlap from the earlier end. Keep only an observed A boundary. No
// recipe, admission, next-track data or selection survives a queue edit.
static inline BOOL SGDJCompleteSourceKey(NSArray *key) {
    if (key.count!=5) return NO;
    for (id value in key) if (![value isKindOfClass:NSString.class] || ![value length]) return NO;
    return YES;
}
static inline NSDictionary *SGDJRememberSourceWindow(NSDictionary *previous, NSArray *key,
    double startMs,double durationMs,double sourceSeconds) {
    double end=(startMs+durationMs)*.001;
    if (!SGDJCompleteSourceKey(key) || !isfinite(startMs) || startMs<=0. ||
        !isfinite(durationMs) || durationMs<1000. || durationMs>45000. ||
        !isfinite(sourceSeconds) || sourceSeconds<35. || sourceSeconds>43200. ||
        end>sourceSeconds+.001 || end<35.) return previous;
    if ([previous[@"source"] isEqual:key] && fabs([previous[@"length"] doubleValue]-sourceSeconds)<.002 &&
        [previous[@"end"] doubleValue]<=end+.005) return previous;
    return @{@"source":[key copy],@"length":@(sourceSeconds),@"end":@(end)};
}
static inline double SGDJBoundSourceWindow(NSDictionary *window, NSArray *key, double sourceSeconds,
    double proposed) {
    if (!window || ![window[@"source"] isEqual:key] || !SGDJCompleteSourceKey(key) ||
        !isfinite(sourceSeconds) || !isfinite(proposed) || proposed<=0. ||
        fabs([window[@"length"] doubleValue]-sourceSeconds)>=.002) return proposed;
    double end=[window[@"end"] doubleValue];
    // Ignore rounding and small phase changes. Reserve the planner's 2 ms
    // end guard so repeated selections don't consume time from this track.
    return isfinite(end) && end>=35. && end+.25<proposed ? end+.002 : proposed;
}

// The staged writer needs 16 seconds after reserving two before the
// cutoff. Rank inside the publishable part of the song, leaving 1.4 s
// for asynchronous analysis and queue readback. The phrase search adds
// a further 2.05 s on its own. Never change the live playback position.
static inline double SGDJWindowSearchFloor(double position, BOOL staged, BOOL direct) {
    return staged && !direct && isfinite(position) && position>=0. ? position+17.35 : position;
}
