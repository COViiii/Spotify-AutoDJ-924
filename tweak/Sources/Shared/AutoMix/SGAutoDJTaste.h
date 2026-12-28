#pragma once
#import <Foundation/Foundation.h>
#include <math.h>

#include "SGAutoDJAccentKinds.h"
#include "SGAutoDJStems.h"
// Learning only retains aggregate preferences and the last two style names.
// Per-pair settings are stored only on an explicit save, without media or URIs.
#define SGDJRecentKey @"spotifyglass.autodj.recentStyles"
#define SGDJLengthKey @"spotifyglass.autodj.preferredSeconds"
#define SGDJDepthKey @"spotifyglass.autodj.effectDepth"
#define SGDJStyleKey @"spotifyglass.autodj.transitionPreference"
#define SGDJTasteKey @"spotifyglass.autodj.styleVotes"
#define SGDJLearningOff @"spotifyglass.autodj.disableLearning"
static inline NSArray<NSString *> *SGDJStyles(void) {
    return @[@"Automatic", @"Long Blend", @"Bass Swap", @"Vocal Handoff", @"Drop Mix", @"Echo Out", @"Mashup",
        @"Double Drop", @"Hook Swap", @"Beat Roll", @"Reverb Out", @"Tape Stop", @"Acapella Bridge",
        @"Fake Drop", @"Extended Mashup", @"High Pass Sweep", @"Low Pass Sweep", @"Gate Chop",
        @"Spin Back", @"Dub Delay", @"Flanger", @"Reverse Slice", @"Pan Bounce"];
}
static inline SGDJAccent SGDJKind(NSString *name) {
    NSArray *names=@[@"", @"Drop Mix", @"Echo Out", @"Beat Roll", @"Reverb Out", @"Tape Stop",
        @"Fake Drop", @"High Pass Sweep", @"Low Pass Sweep", @"Gate Chop", @"Spin Back", @"Dub Delay",
        @"Flanger", @"Reverse Slice", @"Pan Bounce"];
    NSUInteger i=name ? [names indexOfObject:name] : NSNotFound;
    return i<SGDJAccentCount ? (SGDJAccent)i : SGDJDry;
}
static inline SGStemMode SGDJStemKind(NSString *name) {
    if ([name isEqual:@"Double Drop"]) return SGStemDoubleDrop;
    if ([name isEqual:@"Hook Swap"]) return SGStemHookSwap;
    if ([name isEqual:@"Acapella Bridge"]) return SGStemBridge;
    if ([name isEqual:@"Extended Mashup"]) return SGStemExtended;
    if ([name isEqual:@"Mashup"]) return SGStemMashup;
    return SGStemNone;
}
static inline NSString *SGDJFavoriteKey(NSString *a,NSString *b) {
    if (!a.length || !b.length || [a isEqual:b]) return nil;
    uint64_t h=14695981039346656037ULL;
    NSString *key=[NSString stringWithFormat:@"%@|%@",a,b];
    for (NSUInteger i=0;i<key.length;i++) h=(h^[key characterAtIndex:i])*1099511628211ULL;
    return [NSString stringWithFormat:@"spotifyglass.autodj.favorite.%016llx",(unsigned long long)h];
}
static inline NSDictionary *SGDJFavorite(NSString *a, NSString *b) {
    NSString *key=SGDJFavoriteKey(a,b);
    return key ? [NSUserDefaults.standardUserDefaults dictionaryForKey:key] : nil;
}
// A choice is bound to the playing occurrence, never persisted to disk.
#define SGDJSelectionDomain @"spotifyglass.autodj.currentChoice"
static inline NSDictionary *SGDJSelection(void) {
    return [NSUserDefaults.standardUserDefaults volatileDomainForName:SGDJSelectionDomain];
}
static inline void SGDJChooseOccurrence(NSString *style,NSString *uri,NSString *uid,NSString *playback) {
    NSUserDefaults *d=NSUserDefaults.standardUserDefaults;
    @synchronized(d) {
        [d removeVolatileDomainForName:SGDJSelectionDomain];
        if (uri.length && playback.length && style.length && ![style isEqual:@"Automatic"])
            [d setVolatileDomain:@{@"style":style,@"uri":uri,@"uid":uid ?: @"",@"playback":playback}
                forName:SGDJSelectionDomain];
    }
}
static inline BOOL SGDJMatchesOccurrence(NSDictionary *current,NSString *uri,NSString *uid,NSString *playback) {
    return uri.length && playback.length && [uri isEqual:current[@"uri"]] && [playback isEqual:current[@"playback"]] &&
        (!uid.length || ![current[@"uid"] length] || [uid isEqual:current[@"uid"]]);
}
static inline BOOL SGDJExpireOccurrence(NSString *uri,NSString *uid,NSString *playback) {
    NSDictionary *current=SGDJSelection();
    if (!current[@"style"] || !uri.length || !playback.length) return NO;
    if (SGDJMatchesOccurrence(current,uri,uid,playback)) return NO;
    SGDJChooseOccurrence(nil,nil,nil,nil);
    return YES;
}
static inline NSDictionary *SGDJProfile(void) {
    NSUserDefaults *d=NSUserDefaults.standardUserDefaults;
    return @{@"style":SGDJSelection()[@"style"] ?: [d stringForKey:SGDJStyleKey] ?: @"Automatic",
             @"recent":[d boolForKey:SGDJLearningOff] ? @[] : ([d stringArrayForKey:SGDJRecentKey] ?: @[]),
             @"seconds":@([d boolForKey:SGDJLearningOff] ? 0. : [d doubleForKey:SGDJLengthKey]),
             @"intensity":[d objectForKey:SGDJDepthKey] ?: @1,
             @"votes":[d boolForKey:SGDJLearningOff] ? @{} : ([d dictionaryForKey:SGDJTasteKey] ?: @{})};
}
static inline NSDictionary *SGDJPairProfile(NSString *a, NSString *b) {
    NSDictionary *profile=SGDJProfile();
    NSDictionary *selected=SGDJSelection();
    if (selected[@"uri"] && ![selected[@"uri"] isEqual:a]) {
        NSMutableDictionary *other=[profile mutableCopy]; other[@"style"]=@"Automatic"; profile=other;
    }
    if (![profile[@"style"] isEqual:@"Automatic"]) return profile;
    NSDictionary *saved=SGDJFavorite(a,b);
    if (!saved[@"style"] || ![SGDJStyles() containsObject:saved[@"style"]]) return profile;
    NSMutableDictionary *copy=[profile mutableCopy];
    [copy addEntriesFromDictionary:saved];
    return copy;
}
static inline void SGDJRememberLength(double seconds, double weight) {
    NSUserDefaults *d=NSUserDefaults.standardUserDefaults;
    if (!(seconds>=3 && seconds<=40) || !isfinite(weight) || [d boolForKey:SGDJLearningOff]) return;
    double old=[d doubleForKey:SGDJLengthKey];
    if (!(old>=8 && old<=30)) old=23;
    [d setDouble:fmin(30.,fmax(8.,old+weight*(seconds-old))) forKey:SGDJLengthKey];
}
static inline void SGDJRemember(NSString *style, double seconds, double weight) {
    NSUserDefaults *d=NSUserDefaults.standardUserDefaults;
    if (!style.length || [style isEqual:@"Automatic"] || [d boolForKey:SGDJLearningOff]) return;
    if (weight>0) {
        NSString *previous=[d stringArrayForKey:SGDJRecentKey].lastObject;
        [d setObject:previous ? @[previous,style] : @[style] forKey:SGDJRecentKey];
    }
    SGDJRememberLength(seconds,weight);
}
static inline void SGDJVote(NSString *style, double weight) {
    if (!style.length || ![SGDJStyles() containsObject:style] || [style isEqual:@"Automatic"] || !isfinite(weight)) return;
    NSUserDefaults *d=NSUserDefaults.standardUserDefaults;
    @synchronized(d) {
        if ([d boolForKey:SGDJLearningOff]) return;
        NSMutableDictionary *votes=[[d dictionaryForKey:SGDJTasteKey] mutableCopy] ?: [NSMutableDictionary dictionary];
        votes[style]=@(fmin(5.,fmax(-5.,.94*[votes[style] doubleValue]+weight)));
        [d setObject:votes forKey:SGDJTasteKey];
    }
}
typedef struct {
    double span, drift, energy, clash, tonal, stretch;
    BOOL aligned, hasEnergy, eq, echo, handoff, overlay;
} SGDJFeatures;
// Require contiguous measured coverage. Missing bins are never instrumental.
static inline BOOL SGDJBacking(NSArray *bins, double start, double end) {
    if (end-start<3 || start<0 || !isfinite(end)) return NO;
    double cursor=start;
    for (NSDictionary *bin in bins) {
        NSNumber *time=bin[@"time"], *energy=bin[@"value"];
        if (![time isKindOfClass:NSNumber.class] || !isfinite(time.doubleValue)) continue;
        double at=floor(time.doubleValue);
        if (at+1<=cursor) continue;
        if (at>cursor || ![energy isKindOfClass:NSNumber.class] ||
            !(energy.doubleValue>=0 && energy.doubleValue<.12)) return NO;
        cursor=at+1;
        if (cursor>=end) return YES;
    }
    return NO;
}
static inline NSString *SGDJClassify(SGDJFeatures f) {
    if (f.overlay && f.aligned && f.clash<1 && f.tonal<2) return @"Mashup";
    if (f.echo) return @"Echo Out";
    if (f.handoff && f.clash<1.) return @"Vocal Handoff";
    if (f.hasEnergy && f.energy>.28 && f.span<=8 && f.aligned) return @"Drop Mix";
    if (f.eq && f.aligned) return @"Bass Swap";
    if (f.span>=20 && f.span<=35) return @"Long Blend";
    return @"Automatic";
}
static inline double SGDJAdjustment(SGDJFeatures f, NSDictionary *profile, BOOL preferLong) {
    NSString *style=SGDJClassify(f);
    double votes=[profile[@"votes"][style] doubleValue];
    BOOL requested=![style isEqual:@"Automatic"] && [profile[@"style"] isEqual:style];
    double risk=fmax(f.clash/4.,fmax(f.tonal/3.,f.stretch/.06));
    if (f.hasEnergy) risk=fmax(risk,fabs(f.energy)/.35);
    if (isfinite(f.drift)) risk=fmax(risk,f.drift/.25);
    double target=risk>=1 ? 8 : preferLong && f.aligned ? 26 : 16;
    double learned=[profile[@"seconds"] doubleValue];
    if (risk<1. && f.aligned && preferLong && learned>=8 && learned<=30) target=.28*target+.72*learned;
    double length=1.-fmin(1.,fabs(f.span-target)/target);
    double preference=f.clash<2. && f.tonal<3. ? (requested ? 3.5 : 0.) + .3*fmin(5.,fmax(-5.,votes)) : 0.;
    if ([profile[@"style"] isEqual:@"Automatic"] && risk<1.) {
        if ([style isEqual:@"Vocal Handoff"]) preference-=.65;
        if ([style isEqual:@"Mashup"]) preference+=.45;
        if ([style isEqual:@"Echo Out"]) preference+=.35;
    }
    if (preferLong && risk<1 && f.aligned && f.span>=15 && f.span<=30) preference+=.85;
    return preference + 1.8*length - (risk>=1 ? .17*fmax(0.,f.span-10.) : 0.);
}

// A manual rhythmic effect without a reliable beat grid uses a timed
// subdivision. Never advertise that as beat-matched or infer a track BPM.
static inline BOOL SGDJTimedManual(SGDJAccent kind,double beat,double span) {
    return !(beat>=.30 && beat<=.94) && isfinite(span) && span>=1.45 &&
        (kind==SGDJRoll || kind==SGDJGate || kind==SGDJReverse || kind==SGDJFake || kind==SGDJPanning);
}
// Use a measured pulse when it fits. The live scheduler can shorten a fill
// to three or four beats, but rejects periods below 300 ms as off-grid.
static inline double SGDJTimedAccentPeriod(double pulse,double span) {
    if (!isfinite(span) || span<1.45) return 0.;
    if (pulse>=.30 && pulse<=.94 && span>=5*pulse+.1) return pulse;
    return fmax(.30,fmin(.46,(span-.10)/5.));
}
// A re-created output must be able to capture the entire original slice
// and still finish before the same fade ends. Never shift it to a later beat.
static inline BOOL SGDJDryAccentFits(double wait,double length,double remaining) {
    return isfinite(wait) && wait>=0 && isfinite(length) && length>0 &&
        isfinite(remaining) && remaining<=60 && wait+length+.08<=remaining;
}
static inline BOOL SGDJFitsAccent(SGDJAccent kind,double beat,double span) {
    BOOL grid=beat>=.30 && beat<=.94;
    if (SGDJTimedManual(kind,beat,span)) return YES;
    if (kind==SGDJDrop) return grid && span>=5*beat+.08;
    if (kind==SGDJEcho) return span>=fmax(1.5,grid ? 3.25*beat+.08 : 1.5);
    if (!grid && (kind==SGDJRoll || kind==SGDJFake || kind==SGDJGate ||
        kind==SGDJReverse || kind==SGDJPanning)) return NO;
    return kind>SGDJEcho && kind<SGDJAccentCount && span>=(grid ? 4*beat+.08 : 1.6);
}
// A one-deck accent may use a measured source tempo even when the two
// songs cannot be beatmatched. Keep mixBeatSeconds exclusively for a grid
// shared by both decks. This value must never authorize a deck-rate change.
static inline double SGDJAccentPeriod(NSDictionary *pair) {
    double pairBeat=[pair[@"mixBeatSeconds"] doubleValue];
    if (isfinite(pairBeat) && pairBeat>=.30 && pairBeat<=.94) return pairBeat;
    double bpm=[pair[@"dj"][@"bpmA"] doubleValue];
    double rate=[pair[@"nativeRateA"] doubleValue] ?: 1.;
    double tempo=bpm*rate;
    if (tempo>160 && tempo<=220) tempo*=.5;
    if (tempo>=40 && tempo<64) tempo*=2.;
    return isfinite(tempo) && tempo>=64 && tempo<=200 ? 60./tempo : 0.;
}
// A clean capture and the four repeated beats must still fit the
// actual playback grid after a replacement or a player refresh.
static inline double SGDJFullRollEnd(NSDictionary *pair,double pulse,double span) {
    NSDictionary *m=pair[@"dj"];
    double end=[m[@"rollEnd"] doubleValue];
    if (![pair[@"nativeOutgoingCueReadback"] boolValue] || [pair[@"observationOnly"] boolValue] ||
        ![pair[@"isBeatmatched"] boolValue] || [m[@"unsafe"] boolValue] || [m[@"measuredVoice"] boolValue] ||
        ![m[@"gapInBoth"] boolValue] || [m[@"sparsePickup"] doubleValue] ||
        [m[@"voiceRowsA"] integerValue]<2 || [m[@"voiceRowsB"] integerValue]<2) return 0.;
    return span>=14. && span<=35. && pulse>=.30 && pulse<=.94 && end>=.30*span && end<=.80*span &&
        end>=5.*pulse+.6 && fabs([m[@"rollPulse"] doubleValue]-pulse)<.0001 &&
        fabs([pair[@"mixBeatSeconds"] doubleValue]-pulse)<.0001 && fabs(remainder(end,pulse))<.0001 ? end : 0.;
}
// Reserve at least one folded beat before the incoming line. The roll
// itself runs at A's original tempo, with no change to either deck.
static inline double SGDJVocalRollBoundary(double answer,double pulse) {
    double unit=.5*pulse;
    return floor((answer-pulse)/unit)*unit;
}
static inline double SGDJVocalRollEnd(NSDictionary *pair,NSString *requested,SGDJAccent kind,double pulse,double span) {
    if (kind!=SGDJRoll || ![requested isEqual:@"Beat Roll"] || !(pulse>=.54 && pulse<.75 && span>=16. && span<=32.01) ||
        ![pair[@"nativeOutgoingCueReadback"] boolValue] || [pair[@"observationOnly"] boolValue] ||
        [pair[@"isBeatmatched"] boolValue] || [pair[@"mixBeatSeconds"] doubleValue]!=0. ||
        [pair[@"nativeRateA"] doubleValue]!=1. || [pair[@"nativeRateB"] doubleValue]!=1.) return 0.;
    NSDictionary *m=pair[@"dj"];
    double answer=[m[@"rollAnswer"] doubleValue], handoff=[m[@"gainHandoff"] doubleValue]*span;
    if ([m[@"gapInBoth"] boolValue] || [m[@"measuredVoice"] boolValue] || [m[@"sparsePickup"] doubleValue] ||
        [m[@"shortFillEnd"] doubleValue] || [m[@"rollEnd"] doubleValue] || [m[@"voiceRowsA"] integerValue]<2 ||
        [m[@"voiceRowsB"] integerValue]<2 || ![m[@"gainPolicy"] isEqual:@"phrase-power"]) return 0.;
    double bpm=[m[@"bpmA"] doubleValue], end=SGDJVocalRollBoundary(answer,pulse);
    return bpm>160. && bpm<=220. && fabs([m[@"rollAnswerPulse"] doubleValue]-pulse)<.0001 && fabs(SGDJAccentPeriod(pair)-pulse)<.0001 &&
        fabs(answer-handoff)<=.75*pulse && end>=.30*span && end<=.70*span && end-2.*pulse>=.6 ? end : 0.;
}
// A two-beat window has separate evidence from a four-beat fill.
// Never replay the dry beat if it includes part of either lyric.
static inline double SGDJBriefFillEnd(NSDictionary *pair, SGDJAccent kind,double pulse,double span) {
    NSDictionary *m=pair[@"dj"];
    if ((kind!=SGDJGate && kind!=SGDJRoll) || ![pair[@"nativeOutgoingCueReadback"] boolValue] ||
        [m[@"unsafe"] boolValue] || [pair[@"observationOnly"] boolValue] ||
        [m[@"gapInBoth"] boolValue] || [m[@"measuredVoice"] boolValue] ||
        [m[@"voiceRowsA"] integerValue]<=0 || [m[@"voiceRowsB"] integerValue]<=0 ||
        (kind==SGDJRoll && ![m[@"cleanCapture"] boolValue])) return 0.;
    double end=[m[@"shortFillEnd"] doubleValue];
    BOOL half=[m[@"gateHalfBeat"] boolValue];
    if (half && (kind!=SGDJGate || span<14. || end>span-1.4 ||
        ![pair[@"isBeatmatched"] boolValue] || pulse<.6 ||
        fabs([pair[@"mixBeatSeconds"] doubleValue]-pulse)>.0001)) return 0.;
    double unit=half ? pulse*.5 : pulse;
    return pulse>=.30 && pulse<=.94 && span>=12. && end>=span*.30 && end<=span*(half ? .93 : .76) &&
        end>=3.*unit+.50 && fabs([m[@"shortFillPulse"] doubleValue]-pulse)<.0001 &&
        fabs(remainder(end,unit))<.0001 ? end : 0.;
}

// The quieter center of a melodic sweep is useful when only one
// vocal timeline exists. A time bound from this path must never be
// reused to repeat, gate, stop or reverse any part of an unknown voice.
static inline double SGDJMotionEnd(NSDictionary *pair,SGDJAccent kind,double pulse,double span) {
    if (kind!=SGDJHighPass && kind!=SGDJLowPass && kind!=SGDJFlange && kind!=SGDJPanning) return 0.;
    NSDictionary *m=pair[@"dj"];
    BOOL a=[m[@"voiceRowsA"] integerValue]>=3,b=[m[@"voiceRowsB"] integerValue]>=3;
    if (![pair[@"nativeOutgoingCueReadback"] boolValue] || [pair[@"observationOnly"] boolValue] ||
        [m[@"unsafe"] boolValue] || ![m[@"partialPhrases"] boolValue] || ![m[@"smoothEQ"] boolValue] ||
        ![m[@"gainPolicy"] isEqual:@"phrase-power"] || a==b || [m[@"beforePickup"] boolValue]!=b ||
        [(a ? m[@"voiceRowsB"] : m[@"voiceRowsA"]) integerValue]!=0) return 0.;
    double t=[m[@"motionEnd"] doubleValue];
    return span>=18. && span<=32.01 && pulse>=.30 && pulse<=.94 &&
        fabs([m[@"motionPulse"] doubleValue]-pulse)<.0001 && t>=5.*pulse+.62 &&
        t>=.35*span && t<=.84*span && fabs(remainder(t,pulse))<.0001 ? t : 0.;
}
// A source-only pulse can mark a short reverse between two known phrases.
// Recheck it after a refresh. A new grid or shortened fade invalidates it.
static inline BOOL SGDJReverseRoom(NSDictionary *pair,double pulse,double span) {
    NSDictionary *m=pair[@"dj"];
    double end=[m[@"fillPivot"] doubleValue];
    return [pair[@"nativeOutgoingCueReadback"] boolValue] && ![pair[@"observationOnly"] boolValue] &&
        ![pair[@"isBeatmatched"] boolValue] && [pair[@"mixBeatSeconds"] doubleValue]==0. &&
        [pair[@"nativeRateA"] doubleValue]==1. && [pair[@"nativeRateB"] doubleValue]==1. &&
        ![m[@"unsafe"] boolValue] && ![m[@"partialPhrases"] boolValue] &&
        [m[@"openIntro"] boolValue] && [m[@"gapInBoth"] boolValue] &&
        [m[@"voiceRowsA"] integerValue]>=2 && [m[@"voiceRowsB"] integerValue]>=2 &&
        pulse>=.30 && pulse<=.94 && fabs([m[@"reversePulse"] doubleValue]-pulse)<.0001 &&
        fabs([m[@"reverseEnd"] doubleValue]-end)<.0001 &&
        span>=16. && span<=35. && end>=.35*span && end<=.84*span &&
        end>=3.*pulse+.62 && fabs(remainder(end,pulse))<.0001;
}
// A phrase exchange already has a single bass change and a protected lead
// vocal. Rescoring it during a player refresh must not stack a second fill.
static inline BOOL SGDJClubPhraseLocked(NSDictionary *pair,NSDictionary *profile) {
    return (!profile[@"style"] || [profile[@"style"] isEqual:@"Automatic"]) &&
        ([pair[@"dj"][@"clubBridge"] isEqual:@YES] || [pair[@"dj"][@"clubBassSwap"] isEqual:@YES] ||
         [pair[@"dj"][@"clubContinuousVocals"] isEqual:@YES]);
}
// Only rank effects that can be rendered on this cue. Native cues still have
// to clear the separate vocal, harmony, timing and transport checks.
static inline NSArray *SGDJRanked(NSDictionary *pair,NSDictionary *profile,BOOL stems) {
    NSDictionary *m=pair[@"dj"];
    NSString *base=pair[@"transitionStyle"] ?: @"Automatic";
    if (SGDJClubPhraseLocked(pair,profile)) return @[base];
    double beat=[pair[@"mixBeatSeconds"] doubleValue];
    double span=[pair[@"durationMs"] doubleValue]/1000./([pair[@"nativeRateA"] doubleValue] ?: 1.);
    double lift=fmin(1.,fmax(-1.,[m[@"energy"] doubleValue]));
    double drums=[m[@"drums"] doubleValue], bass=[m[@"bass"] doubleValue];
    double voice=[m[@"voice"] doubleValue], phrase=[m[@"phrase"] boolValue] ? 1. : 0.;
    BOOL drop=[m[@"drop"] boolValue], quiet=voice<.2 && [m[@"measuredVoice"] boolValue];
    BOOL grid=beat>=.30 && beat<=.94;
    BOOL twoGaps=[m[@"gapInBoth"] boolValue] && [m[@"fillVoice"] doubleValue]<.035 &&
        [m[@"voiceRowsA"] unsignedIntegerValue] && [m[@"voiceRowsB"] unsignedIntegerValue];
    BOOL evidence=grid || [m[@"hasEnergy"] boolValue] || voice>0 || drums>0 || bass>0 || phrase || twoGaps;
    NSMutableDictionary *score=[NSMutableDictionary dictionary];
    score[base]=@([base isEqual:@"Automatic"] ? 1.1 : 3.35);
    if (evidence && ![base isEqual:@"Echo Out"] && ![pair[@"observationOnly"] boolValue] && ![m[@"unsafe"] boolValue]) {
        NSDictionary *values=@{@"Drop Mix":@(1.45+2*lift+1.8*drop+drums+.65*phrase),
            @"Echo Out":@(1.3+1.45*voice-.6*lift), @"Beat Roll":@(.8+2.9*drums+phrase-.9*voice),
            @"Reverb Out":@(1.1+voice-1.8*lift+.45*(1-drums)),
            @"Tape Stop":@(.3+1.6*quiet+1.9*drop-.6*drums),
            @"Fake Drop":@(.4+2.5*drop+1.3*quiet+.55*phrase),
            @"High Pass Sweep":@(.95+2.6*bass+.8*lift), @"Low Pass Sweep":@(1.15+1.5*bass-1.2*lift),
            @"Gate Chop":@(.65+2.4*drums+1.1*quiet+.35*phrase), @"Spin Back":@(.3+1.7*quiet+1.4*lift+.6*drop),
            @"Dub Delay":@(.75+1.4*voice+1.5*bass), @"Flanger":@(.55+1.6*phrase+1.3*drums+.4*quiet),
            @"Reverse Slice":@(.5+1.3*phrase+1.4*quiet+.65*lift), @"Pan Bounce":@(.65+2*quiet+drums-.5*bass)};
        for (NSString *name in values) {
            if (!SGDJFitsAccent(SGDJKind(name),beat,span) || SGDJTimedManual(SGDJKind(name),beat,span)) continue;
            if (!quiet && [@[@"Fake Drop",@"Tape Stop",@"Gate Chop",@"Spin Back",@"Reverse Slice"] containsObject:name]) continue;
            if (voice>.3 && [@[@"Beat Roll",@"Drop Mix"] containsObject:name]) continue;
            if ([name isEqual:@"Beat Roll"] && !quiet && (!drop || drums<.55)) continue;
            if (!score[name] || [score[name] doubleValue]<[values[name] doubleValue]) score[name]=values[name];
        }
    }
    // When the dance pulse gives way to a much slower verse, carry the
    // outgoing line over the pickup only if its repeats have space. A
    // measured change in energy takes precedence over inferred tempo.
    BOOL confirmed=[pair[@"nativeOutgoingCueReadback"] boolValue] && ![m[@"unsafe"] boolValue] &&
        ![pair[@"observationOnly"] boolValue] && ![base isEqual:@"Echo Out"] && span>=12.;
    double pace=[m[@"tempoStep"] doubleValue];
    if ([m[@"hasEnergy"] boolValue]) pace=lift;
    else if ([m[@"hasDelivery"] boolValue]) {
        double delivery=fmin(.55,fmax(-.55,[m[@"deliveryDelta"] doubleValue]));
        // More rapid delivery can change the character of a transition at
        // the same BPM. Preserve the direction of a large tempo change.
        pace=fabs(pace)>.21 ? pace+.18*delivery : pace+.68*delivery;
    }
    if (confirmed && [m[@"echoRoom"] boolValue] && [m[@"echoCapture"] doubleValue]>0. &&
        [m[@"voiceRowsA"] integerValue]>0 && [m[@"voiceRowsB"] integerValue]>0 && pace<-.16 &&
        SGDJFitsAccent(SGDJEcho,SGDJAccentPeriod(pair),span))
        score[@"Echo Out"]=@(3.45+fmin(.8,-pace));
    // A pair of timed lyric gaps can support a compact rhythmic fill,
    // even without separated stems. Do not promote a missing vocal map
    // or a single quiet line to a verified two-song instrumental section.
    if (twoGaps && confirmed && pace>=-.24) {
        double pulse=SGDJAccentPeriod(pair);
        if (pulse && SGDJFitsAccent(SGDJGate,pulse,span)) {
            double chop=2.3+.65*grid+.45*phrase+drums;
            double roll=2.4+.55*grid+.55*drop+.25*(pulse<.53)+drums+.45*(pace>.16);
            if (pulse<.55 && pace>=-.08 && SGDJFullRollEnd(pair,pulse,span)>0.) roll+=.65;
            score[@"Gate Chop"]=@(fmax(chop,[score[@"Gate Chop"] doubleValue]));
            score[@"Beat Roll"]=@(fmax(roll,[score[@"Beat Roll"] doubleValue]));
        }
    }
    if (confirmed && !twoGaps && pace>=-.20) {
        double pulse=SGDJAccentPeriod(pair);
        if (SGDJBriefFillEnd(pair,SGDJGate,pulse,span)>0.)
            score[@"Gate Chop"]=@(fmax(2.25+.35*grid+.20*phrase,[score[@"Gate Chop"] doubleValue]));
        if (SGDJBriefFillEnd(pair,SGDJRoll,pulse,span)>0.)
            score[@"Beat Roll"]=@(fmax(2.30+.35*grid+.45*(pace>.12)+.32*(pulse<.53),[score[@"Beat Roll"] doubleValue]));
    }
    // When neither stems nor measured energy are present, use only
    // positively bracketed space from BOTH songs. Filter direction
    // follows the change of pace. Echoes and destructive chops are
    // never inferred from the lack of a lyric.
    double sourcePulse=SGDJAccentPeriod(pair);
    if (confirmed && twoGaps && pace<-.24 && [base isEqual:@"Long Blend"] &&
        ![m[@"hasEnergy"] boolValue] && ![m[@"measuredVoice"] boolValue] &&
        [m[@"smoothEQ"] boolValue] && [m[@"edgeCollision"] doubleValue]<.12 &&
        [m[@"competingVoices"] doubleValue]<.12 && SGDJReverseRoom(pair,sourcePulse,span))
        score[@"Reverse Slice"]=@3.35;
    BOOL framed=confirmed && span>=18. && span<=32.01 && sourcePulse>=.30 && sourcePulse<=.94 &&
        [m[@"gainPolicy"] isEqual:@"phrase-power"] && [m[@"smoothEQ"] boolValue] &&
        ![m[@"hasEnergy"] boolValue] && [m[@"voiceRowsA"] integerValue]>=2 &&
        [m[@"voiceRowsB"] integerValue]>=2 && [m[@"edgeCollision"] doubleValue]<.18 &&
        [m[@"competingVoices"] doubleValue]<.12 && ![m[@"partialPhrases"] boolValue] &&
        [m[@"captureVoice"] isKindOfClass:NSNumber.class] &&
        [m[@"bpmB"] doubleValue]>=40. && [m[@"bpmB"] doubleValue]<=240.;
    if (framed && [m[@"sweepRoom"] boolValue] && [m[@"fillVoice"] doubleValue]<.035) {
        if (pace>.17) score[@"High Pass Sweep"]=@(3.43+fmin(.36,.60*pace));
        if (pace<-.17) score[@"Low Pass Sweep"]=@(3.44+fmin(.34,-.57*pace));
        if ([m[@"captureVoice"] doubleValue]<.04) {
            if (fabs(pace)<=.17 && grid)
                score[@"Flanger"]=@2.6;
            if (grid && pace>=-.10 && [m[@"echoRoom"] boolValue])
                score[@"Dub Delay"]=@2.64;
            if (pace>.24 && grid && [m[@"openIntro"] boolValue])
                score[@"Pan Bounce"]=@2.72;
        }
    } else if (framed && [m[@"releaseRoom"] boolValue] && ![m[@"echoRoom"] boolValue]) {
        score[@"Reverb Out"]=@(3.49+.18*(pace<0.));
    }
    // A staged queue can already have the slow, dry release and an
    // instrumental answer. Use a room only if the scheduled five pulses
    // surround the outgoing release and finish before the new voice.
    if (framed && [m[@"queuedRelease"] boolValue] && [m[@"tailApplied"] boolValue] &&
        [m[@"tailCandidate"] isEqual:@"Reverb Out"] && ![pair[@"isBeatmatched"] boolValue] &&
        ![m[@"echoRoom"] boolValue] && SGDJFitsAccent(SGDJReverb,sourcePulse,span)) {
        double release=[m[@"tailRelease"] doubleValue], end=[m[@"fillPivot"] doubleValue];
        double pickup=[m[@"roomPickup"] doubleValue];
        if (release>=span*.34 && release<=span*.69 && pickup>=span*.58 && pickup<=span*.80 &&
            end>=5.*sourcePulse && end-release>=sourcePulse && end-release<=4.*sourcePulse &&
            end+.04<=pickup && pickup-end<=sourcePulse)
            score[@"Reverb Out"]=@3.83;
    }
    // A line in the captured beat disqualifies a repeated slice, even
    // when the following four beats have an uninterrupted lyric gap.
    if ([m[@"captureVoice"] doubleValue]>.025 &&
        !SGDJFullRollEnd(pair,sourcePulse,span) &&
        !SGDJBriefFillEnd(pair,SGDJRoll,sourcePulse,span)) [score removeObjectForKey:@"Beat Roll"];
    if (confirmed && [base isEqual:@"Long Blend"] && ![m[@"hasEnergy"] boolValue] &&
        [m[@"bpmB"] doubleValue]>=40. && [m[@"bpmB"] doubleValue]<=240. &&
        SGDJMotionEnd(pair,SGDJHighPass,sourcePulse,span)>0.) {
        // A faster pickup can use stereo motion before the first word.
        // Avoid guessing double- versus half-time from a large ratio.
        if ([m[@"beforePickup"] boolValue] && pace>.16 && pace<.52)
            score[@"Pan Bounce"]=@2.59;
        else if (pace>.16 && pace<.52) score[@"High Pass Sweep"]=@3.52;
        else if (pace<-.16 && pace>-.52) score[@"Low Pass Sweep"]=@3.54;
        else if (fabs(pace)<.12) score[@"Flanger"]=@2.54;
    }
    // Rank the live stereo treatments separately from isolated stems.
    // A timing estimate alone cannot identify two drops or two hooks.
    if (confirmed && !stems && grid && span<=32.01 && [m[@"hasEnergy"] boolValue]) {
        if ([m[@"doubleDrop"] boolValue] && quiet && pace>=-.1) score[@"Double Drop"]=@5.65;
        if ([m[@"hook"] boolValue] && [m[@"measuredVoice"] boolValue] &&
            [m[@"edgeCollision"] doubleValue]<.15) score[@"Hook Swap"]=@5.1;
        if ([m[@"measuredVoice"] boolValue] && voice>.44 && pace<-.18 &&
            [m[@"edgeCollision"] doubleValue]<.12) score[@"Acapella Bridge"]=@(3.3+voice);
    }
    if (stems && grid && span>=6.5 && span<=35 && ![m[@"unsafe"] boolValue] &&
        fabs([pair[@"nativeRateA"] doubleValue]-1.)<=.0001 && fabs([pair[@"nativeRateB"] doubleValue]-1.)<=.0001) {
        if ([m[@"doubleDrop"] boolValue]) score[@"Double Drop"]=@5.7;
        if ([m[@"hook"] boolValue]) score[@"Hook Swap"]=@5.2;
        if (voice>.35) score[@"Acapella Bridge"]=@(3.1+voice);
        if (voice>.25 && span>=10) score[@"Mashup"]=@(3.2+voice);
        // The extended treatment is opt-in, including an explicitly saved favorite.
        if ([profile[@"style"] isEqual:@"Extended Mashup"] && voice>.25 && span>=20 && span<=35)
            score[@"Extended Mashup"]=@(4.+voice);
    }
    // Favor short rhythmic cuts on strong drums. Long breaks and reverse
    // edits still require evidence of an instrumental gap on both decks.
    NSDictionary *bias=@{@"Beat Roll":@(1.+drums),@"Gate Chop":@(1.3+drums),
        @"Spin Back":@(1.05+.6*drop),@"Dub Delay":@(1.05+.4*bass),
        @"Flanger":@(1.+.35*phrase),@"Reverse Slice":@(1.05+.45*phrase),@"Pan Bounce":@(1.+.45*drums)};
    for (NSString *name in bias) if (score[name])
        score[name]=@([score[name] doubleValue]+[bias[name] doubleValue]);
    NSArray *recent=profile[@"recent"];
    for (NSString *name in score.allKeys) {
        double value=[score[name] doubleValue]+.4*[profile[@"votes"][name] doubleValue];
        if ([recent.lastObject isEqual:name]) value-=recent.count>=2 && [recent.firstObject isEqual:name] ? 100. : 1.25;
        score[name]=@(value);
    }
    return [score.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a,NSString *b) {
        NSComparisonResult order=[score[b] compare:score[a]];
        return order==NSOrderedSame ? [a compare:b] : order;
    }];
}
// A player refresh can publish a different recipe for the same two tracks.
// A changed hash alone cannot confirm the user's last request.
static inline BOOL SGDJStyleReceiptMatches(NSDictionary *before, NSDictionary *fresh, NSString *expected) {
    return expected.length && [fresh[@"recipeIdentity"] isEqual:expected] &&
        ![before[@"recipeIdentity"] isEqual:expected];
}
// A prepared smooth, full-length fade already plays the requested blend.
// Replacing an identical native cue can also discard an unrelated B→C plan.
static inline BOOL SGDJAlreadyLongBlend(NSDictionary *pair) {
    double rate=[pair[@"nativeRateA"] doubleValue];
    double span=rate>0 ? [pair[@"durationMs"] doubleValue]/1000./rate : 0.;
    return span>=19.999 && span<=35. && [pair[@"nativeOutgoingCueReadback"] isEqual:@YES] &&
        ![pair[@"observationOnly"] boolValue] && ![pair[@"dj"][@"unsafe"] boolValue] &&
        ([pair[@"transitionStyle"] isEqual:@"Long Blend"] ||
        ([pair[@"dj"][@"gainPolicy"] isEqual:@"phrase-power"] &&
         ![pair[@"dj"][@"vocalRelay"] boolValue] && ![pair[@"dj"][@"verseExchange"] doubleValue]));
}
static inline NSString *SGDJPick(NSDictionary *pair,NSDictionary *profile,BOOL stems) {
    NSString *wanted=profile[@"style"];
    if (wanted.length && ![wanted isEqual:@"Automatic"]) {
        if ([wanted isEqual:@"Long Blend"] && SGDJAlreadyLongBlend(pair)) return wanted;
        if (SGDJKind(wanted)) {
            double span=[pair[@"durationMs"] doubleValue]/1000./([pair[@"nativeRateA"] doubleValue] ?: 1.);
            if (SGDJFitsAccent(SGDJKind(wanted),SGDJAccentPeriod(pair),span) ||
                (SGDJKind(wanted)==SGDJDrop && span>=3. && span<=45. &&
                 [pair[@"nativeOutgoingCueReadback"] boolValue] && ![pair[@"observationOnly"] boolValue])) return wanted;
        } else if ([wanted isEqual:pair[@"transitionStyle"]] ||
            (stems && SGDJStemKind(wanted) && [SGDJRanked(pair,profile,YES) containsObject:wanted])) return wanted;
        return pair[@"transitionStyle"] ?: @"Automatic";
    }
    return SGDJRanked(pair,profile,stems).firstObject ?: @"Automatic";
}

// Live arrangements use stereo center/side and a short backing capture.
// Keep them separate from the eligibility and reporting of real stems.
static inline SGDJAccent SGDJBusArrangement(NSString *style) {
    if ([style isEqual:@"Bass Swap"]) return SGDJBassExchange;
    if ([style isEqual:@"Vocal Handoff"]) return SGDJPhraseLift;
    if ([style isEqual:@"Mashup"]) return SGDJLayer;
    if ([style isEqual:@"Double Drop"]) return SGDJTwinDrop;
    if ([style isEqual:@"Hook Swap"]) return SGDJHookAnswer;
    if ([style isEqual:@"Acapella Bridge"]) return SGDJBridge;
    if ([style isEqual:@"Extended Mashup"]) return SGDJLayerLong;
    return SGDJDry;
}
static inline SGDJAccent SGDJPlayableArrangement(NSDictionary *pair,NSDictionary *profile) {
    NSString *name=profile[@"style"];
    SGDJAccent mode=SGDJBusArrangement(name);
    if (!mode || !pair || [pair[@"observationOnly"] boolValue] || ![pair[@"nativeOutgoingCueReadback"] boolValue]) return SGDJDry;
    double span=[pair[@"durationMs"] doubleValue]/1000./([pair[@"nativeRateA"] doubleValue] ?: 1.);
    if (!isfinite(span) || span>45. || span<(mode==SGDJLayerLong ? 12. : 5.)) return SGDJDry;
    return mode;
}
static inline NSString *SGDJPlayableStyle(NSDictionary *pair,NSDictionary *profile,BOOL prepared) {
    // A prepared token can belong to the style selected before the edit.
    // A valid manual arrangement wins regardless of that token's presence.
    if (SGDJPlayableArrangement(pair,profile)) return profile[@"style"];
    return SGDJPick(pair,profile,prepared);
}
static inline SGDJAccent SGDJRenderChoice(NSDictionary *pair, NSDictionary *profile, NSString *choice) {
    SGDJAccent explicitMode=SGDJPlayableArrangement(pair,profile);
    if (explicitMode) return explicitMode;
    if (SGDJClubPhraseLocked(pair,profile)) return SGDJDry;
    if ([profile[@"style"] isEqual:@"Automatic"] && [pair[@"nativeOutgoingCueReadback"] boolValue] &&
        ![pair[@"observationOnly"] boolValue] && ![pair[@"dj"][@"unsafe"] boolValue]) {
        // A native bass exchange already includes the two EQ curves.
        // Avoid doubling it, and never choose Extended Mashup implicitly.
        SGDJAccent mode=SGDJBusArrangement(choice);
        if (mode && mode!=SGDJLayerLong && mode!=SGDJBassExchange)
            return SGDJPlayableArrangement(pair,@{@"style":choice});
    }
    return SGDJKind(choice);
}

// A menu preference is a constraint only after the normal eligibility checks.
// One native cue may satisfy more than one request (e.g. long with bass EQ).
static inline BOOL SGDJMatchesRequestedStyle(NSString *style, SGDJFeatures f, double beat) {
    if ([style isEqual:@"Automatic"]) return YES;
    if ([style isEqual:@"Echo Out"]) return f.echo || f.span>=1.5;
    if (f.clash>=2. || f.tonal>=3.) return NO;
    if (SGDJKind(style)) return SGDJFitsAccent(SGDJKind(style),beat,f.span);
    if (SGDJStemKind(style) && ![style isEqual:@"Mashup"]) {
        if (!f.aligned || beat<.30 || beat>.94 || f.stretch>.0001 || f.span<6.5 || f.span>35) return NO;
        if ([style isEqual:@"Extended Mashup"]) return f.span>=20 && f.span<=35;
        return YES;
    }
    if ([style isEqual:@"Long Blend"]) return f.span>=20 && f.span<=35;
    if ([style isEqual:@"Bass Swap"]) return f.eq && f.aligned;
    if ([style isEqual:@"Vocal Handoff"]) return f.handoff && f.clash<1.;
    if ([style isEqual:@"Mashup"]) return f.overlay && f.aligned && f.clash<1. && f.tonal<2.;
    return NO;
}

// A live effect normally leaves the prepared curves alone. Request the
// regular, fully checked replacement only for a proven outgoing release,
// also when reverting that choice. A late or rejected edit stays local.
static inline BOOL SGDJTailEdit(NSDictionary *ready,NSString *style) {
    NSDictionary *m=ready[@"dj"];
    NSString *name=m[@"tailCandidate"];
    if (!([name isEqual:@"Echo Out"] || [name isEqual:@"Reverb Out"]) ||
        ![m[@"gainPolicy"] isEqual:@"phrase-power"] || ![m[@"smoothEQ"] boolValue] ||
        [ready[@"playerMenu"] boolValue] || [ready[@"observationOnly"] boolValue] ||
        [ready[@"isBeatmatched"] boolValue] || !style.length) return NO;
    // A queued release is part of the base envelope. Switching the
    // live effect back to Automatic keeps those same dry vocal timings.
    if ([m[@"queuedRelease"] boolValue] && [m[@"tailApplied"] boolValue]) return NO;
    return [name isEqual:style]!=[m[@"tailApplied"] boolValue];
}
static inline BOOL SGDJTailEditMatches(NSDictionary *ready,NSString *style,NSDictionary *plan) {
    NSDictionary *m=ready[@"dj"],*next=plan[@"dj"];
    if (![m[@"tailCandidate"] isEqual:style]) return ![next[@"tailApplied"] boolValue];
    for (NSString *k in @[@"startAms",@"startBms",@"durationMs"])
        if (![plan[k] isEqual:ready[k]]) return NO;
    return [next[@"tailApplied"] boolValue] && [next[@"tailCandidate"] isEqual:style] &&
        fabs([next[@"tailRelease"] doubleValue]-[m[@"tailRelease"] doubleValue])<.005;
}

static inline BOOL SGDJCanReplaceCurrent(NSDictionary *ready, NSDictionary *live, double lead) {
    if (!ready || !live || ![live[@"playing"] boolValue] || [live[@"paused"] boolValue] ||
        [live[@"loading"] boolValue] || ![live[@"enabled"] boolValue] || ![live[@"localOutput"] boolValue] ||
        ![live[@"position"] isKindOfClass:NSNumber.class]) return NO;
    for (NSString *key in @[@"uri",@"uid",@"sessionID",@"playbackID",@"contextURI",@"nextURI",@"nextUID",@"controlRevision"])
        if (![ready[key] isEqual:live[key]]) return NO;
    double pos=[live[@"position"] doubleValue], cue=[ready[@"startAms"] doubleValue]/1000.;
    return isfinite(pos) && isfinite(cue) && pos>=0 && cue-pos>lead;
}
