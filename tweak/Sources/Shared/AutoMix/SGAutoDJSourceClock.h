#pragma once
#import "SGAutoDJStreamingRuntime.h"
#include <math.h>

// Main-thread state only. Ranking receives a scalar, never this state or a player.
// A confirmed B may be used again when B -> C is reselected. A new B -> C
// receipt must not overwrite it before C is actually promoted.
@interface SGAutoDJStreamingRuntime (SourceClockControl)
- (void)invalidateSourceClockForSeek;
@end

typedef struct {
    NSDictionary *__strong pending; // verified A -> B, without the recipe or the queue
    NSDictionary *__strong bound;   // same B, tied to its new playback ID
    NSString *__strong nextURI, *__strong nextUID;
    double lastA, lastAtA;
    double firstB, lastB, lastAtB;
    BOOL advancing;
    NSUInteger epoch;
} SGDJSourceClock;

static inline void SGDJClearSourceClock(SGDJSourceClock *clock) {
    NSUInteger epoch=clock->epoch+1;
    *clock=(SGDJSourceClock){0};
    clock->epoch=epoch;
}

static inline BOOL SGDJClockText(id value) {
    return [value isKindOfClass:NSString.class] && [value length]>0;
}

static inline BOOL SGDJClockNumber(id value) {
    return [value isKindOfClass:NSNumber.class] &&
        CFGetTypeID((__bridge CFTypeRef)value)!=CFBooleanGetTypeID() && isfinite([value doubleValue]);
}

static inline BOOL SGDJClockLocal(NSDictionary *s) {
    return [s[@"enabled"] isEqual:@YES] && [s[@"localOutput"] isEqual:@YES] &&
        [s[@"playing"] isEqual:@YES] && [s[@"paused"] isEqual:@NO] && [s[@"loading"] isEqual:@NO] &&
        ![s[@"repeatingTrack"] isEqual:@YES] && ![s[@"manualPairOnly"] isEqual:@YES] &&
        SGDJClockNumber(s[@"position"]) && [s[@"position"] doubleValue]>=0. &&
        SGDJClockNumber(s[@"speed"]) && fabs([s[@"speed"] doubleValue]-1.)<.001;
}

static inline BOOL SGDJClockScope(NSDictionary *key,NSDictionary *s) {
    return SGDJClockNumber(s[@"controlRevision"]) && [key[@"sessionID"] isEqual:s[@"sessionID"]] && [key[@"contextURI"] isEqual:s[@"contextURI"]] &&
        [key[@"controlRevision"] isEqual:s[@"controlRevision"]];
}

static inline BOOL SGDJClockHasPair(NSDictionary *s) {
    return SGDJClockText(s[@"nextURI"]) && SGDJClockText(s[@"nextUID"]) &&
        ![s[@"uri"] isEqual:s[@"nextURI"]] && ![s[@"uid"] isEqual:s[@"nextUID"]];
}

static inline BOOL SGDJClockBound(const SGDJSourceClock *clock,NSDictionary *s) {
    NSDictionary *k=clock->bound;
    return k && SGDJClockScope(k,s) && [k[@"incomingURI"] isEqual:s[@"uri"]] &&
        [k[@"incomingUID"] isEqual:s[@"uid"]] && [k[@"playbackID"] isEqual:s[@"playbackID"]] &&
        (!clock->nextUID || ((!s[@"nextUID"] || [s[@"nextUID"] isEqual:@""]) &&
                            (!s[@"nextURI"] || [s[@"nextURI"] isEqual:@""])) ||
         ([clock->nextURI isEqual:s[@"nextURI"]] && [clock->nextUID isEqual:s[@"nextUID"]]));
}

static inline double SGDJSourceClockProjection(const SGDJSourceClock *clock,NSDictionary *s,double length) {
    if (!clock->advancing || !clock->nextUID || !SGDJClockBound(clock,s) ||
        !SGDJClockLocal(s) || !SGDJClockHasPair(s) || !isfinite(length) ||
        fabs([clock->bound[@"length"] doubleValue]-length)>.002) return 0.;
    return [clock->bound[@"earlier"] doubleValue];
}

// The caller has verified the native queue admission and the exact outgoing
// track-info readback. Never infer the original B entry from a missing field.
static inline void SGDJArmSourceClock(SGDJSourceClock *clock,NSDictionary *receipt,
    NSDictionary *promotion,NSDictionary *s,double now,BOOL exactRecommendation) {
    clock->pending=nil;
    if (!exactRecommendation || !isfinite(now) || !SGDJClockLocal(s) || !SGDJClockHasPair(s) ||
        ![receipt[@"state"] isEqual:@"applied"] || ![receipt[@"auditionOnly"] isEqual:@NO] ||
        !SGDJClockText(receipt[@"recipeSHA256"]) || !SGDJClockNumber(receipt[@"nativeRateB"]) ||
        ![receipt[@"nativeRateB"] isEqual:@1] || !SGDJClockNumber(receipt[@"outgoingSourceSeconds"])) return;
    NSDictionary *o=receipt[@"occurrence"];
    if (![o isKindOfClass:NSDictionary.class] || !SGDJClockScope(o,s) ||
        !SGDJClockText(o[@"sessionID"]) || !SGDJClockText(o[@"contextURI"]) || !SGDJClockText(o[@"playbackID"]) ||
        !SGDJClockNumber(o[@"controlRevision"]) || [o[@"controlRevision"] doubleValue]<=0. ||
        !SGDJClockText(o[@"outgoingURI"]) || !SGDJClockText(o[@"outgoingUID"]) ||
        ![o[@"playbackID"] isEqual:s[@"playbackID"]] || ![o[@"outgoingURI"] isEqual:s[@"uri"]] ||
        ![o[@"outgoingUID"] isEqual:s[@"uid"]] || ![o[@"incomingURI"] isEqual:s[@"nextURI"]] ||
        ![o[@"incomingUID"] isEqual:s[@"nextUID"]]) return;
    NSNumber *n=promotion[@"preparedEntryMs"], *p=receipt[@"startBms"], *a=receipt[@"startAms"];
    NSNumber *length=receipt[@"incomingSourceSeconds"];
    if (!SGDJClockNumber(n) || !SGDJClockNumber(p) || !SGDJClockNumber(a) || !SGDJClockNumber(length) ||
        ![n isEqual:promotion[@"fadeInStartMs"]] || n.doubleValue!=floor(n.doubleValue) ||
        p.doubleValue!=floor(p.doubleValue) || p.doubleValue<0. || n.doubleValue>35000. ||
        length.doubleValue<35. || length.doubleValue>43200. || n.doubleValue>=length.doubleValue*1000.) return;
    double earlier=(n.doubleValue-p.doubleValue)*.001;
    if (!(earlier>=2. && earlier<=30.)) return;
    double current=SGDJSourceClockProjection(clock,s,[receipt[@"outgoingSourceSeconds"] doubleValue]);
    double cue=a.doubleValue*.001-current;
    if (!(cue>[s[@"position"] doubleValue])) return;
    NSMutableDictionary *key=[o mutableCopy];
    key[@"receiptOccurrence"]=[o copy];
    key[@"entry"]=@(p.doubleValue*.001);
    key[@"earlier"]=@(earlier);
    key[@"cue"]=@(cue);
    key[@"length"]=length;
    key[@"recipeSHA256"]=receipt[@"recipeSHA256"];
    clock->pending=[key copy];
    clock->lastA=[s[@"position"] doubleValue];
    clock->lastAtA=now;
}

// Position and monotonic time are observed together, including in background.
// A post-fade clock correction of about one second is normal. A typed seek
// invalidates separately, even when Spotify keeps the current recipe.
static inline void SGDJObserveSourceClock(SGDJSourceClock *clock,NSDictionary *s,
                                          NSDictionary *receipt,double now) {
    if (!clock->pending && !clock->bound) return;
    // A loading notification can precede the first live B position. It is not
    // evidence of arrival. The next playable sample must still pass the seam.
    NSDictionary *expected=clock->pending ?: clock->bound;
    if (isfinite(now) && [s[@"loading"] isEqual:@YES] && SGDJClockScope(expected,s) &&
        [s[@"enabled"] isEqual:@YES] && [s[@"localOutput"] isEqual:@YES] && [s[@"paused"] isEqual:@NO] &&
        ![s[@"manualPairOnly"] isEqual:@YES] &&
        (([expected[@"outgoingUID"] isEqual:s[@"uid"]] && [expected[@"outgoingURI"] isEqual:s[@"uri"]] &&
          [expected[@"playbackID"] isEqual:s[@"playbackID"]] && clock->pending) ||
         ([expected[@"incomingUID"] isEqual:s[@"uid"]] && [expected[@"incomingURI"] isEqual:s[@"uri"]] &&
          (clock->pending || [expected[@"playbackID"] isEqual:s[@"playbackID"]])))) return;
    if (!isfinite(now) || !SGDJClockLocal(s)) { SGDJClearSourceClock(clock); return; }
    double pos=[s[@"position"] doubleValue];
    if (clock->bound) {
        double dt=now-clock->lastAtB;
        if (!SGDJClockBound(clock,s) || dt<0. || fabs(pos-clock->lastB-dt)>1.55) {
            clock->bound=nil;clock->nextURI=nil;clock->nextUID=nil;clock->advancing=NO;
        } else {
            if (!clock->nextUID && SGDJClockHasPair(s)) {
                clock->nextURI=[s[@"nextURI"] copy];clock->nextUID=[s[@"nextUID"] copy];
            }
            if (dt>0. && pos-clock->firstB>=.08) clock->advancing=YES;
            clock->lastAtB=now;clock->lastB=pos;
        }
    }
    NSDictionary *k=clock->pending;
    if (!k) return;
    if (!SGDJClockScope(k,s) || ![receipt[@"state"] isEqual:@"applied"] ||
        ![k[@"recipeSHA256"] isEqual:receipt[@"recipeSHA256"]] ||
        ![k[@"receiptOccurrence"] isEqual:receipt[@"occurrence"]] || now<clock->lastAtA) {
        clock->pending=nil;return;
    }
    if ([k[@"playbackID"] isEqual:s[@"playbackID"]]) {
        if (fabs(pos-clock->lastA-(now-clock->lastAtA))>1.55 ||
            ![k[@"outgoingUID"] isEqual:s[@"uid"]] || ![k[@"outgoingURI"] isEqual:s[@"uri"]] ||
            ![k[@"incomingUID"] isEqual:s[@"nextUID"]] || ![k[@"incomingURI"] isEqual:s[@"nextURI"]]) {
            clock->pending=nil;return;
        }
        clock->lastA=pos;clock->lastAtA=now;
        return;
    }
    clock->pending=nil;
    if (!SGDJClockText(s[@"playbackID"]) || ![k[@"incomingURI"] isEqual:s[@"uri"]] ||
        ![k[@"incomingUID"] isEqual:s[@"uid"]]) return;
    double entryProgress=pos-[k[@"entry"] doubleValue];
    double seam=[k[@"cue"] doubleValue]-clock->lastA-(now-clock->lastAtA)+entryProgress;
    if (entryProgress<-.08 || entryProgress>1.55 || seam<-.35 || seam>1.75) return;
    NSMutableDictionary *bound=[k mutableCopy];
    bound[@"playbackID"]=[s[@"playbackID"] copy];
    clock->bound=[bound copy];
    clock->firstB=clock->lastB=pos;clock->lastAtB=now;
    clock->nextURI=SGDJClockHasPair(s) ? [s[@"nextURI"] copy] : nil;
    clock->nextUID=clock->nextURI ? [s[@"nextUID"] copy] : nil;
    clock->advancing=NO;
}
