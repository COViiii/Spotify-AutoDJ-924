#import "../../Core/SGAutoDJContextPolicy.h"
#import "SGAutoDJTempoPreference.h"
#import "SGAutoDJTaste.h"
#import "SGAutoDJClubOrder.h"
#import "SGAutoDJIncomingEnvelope.h"
#import "SGAutoDJSourceWindow.h"
#import "SGAutoDJSourceClock.h"
#import "SGAutoDJStreamingRuntime.h"
#import "SGAutoDJMixHistory.h"
#import <objc/runtime.h>
#import <TargetConditionals.h>
#import "SGAutoDJStreamingPlan.h"
#import "SGAutoDJMixabilityFetch.h"
#import "SGAutoDJModeLease.h"
#import "SGAutoDJRecipeLease.h"
#include "SGAutoDJPlanner.h"
#include <math.h>
#include <string.h>
#if SG_DRIVER
#import "SGAutoDJSourceDurationProbe.h"
#import "SGAutoDJLiveMixBusFilter.h"
#import "../AudioEffects/AudioEffects.h"
#import "../../Core/SGAutoDJOutgoingTransitionBackend.h"
#import <CommonCrypto/CommonDigest.h>
#import <mach/mach_time.h>
#endif
#import "SGAutoDJFuturePair.h"
#import "SGAutoDJOrderedQueue.h"
#import "SGAutoDJTrackDuration.h"
#import "SGAutoDJQueueWitness.h"
#import "SGAutoDJPairClaims.h"
#import "SGAutoDJLiveOutgoingEcho.h"
#import "Shared/Player/SGPlayerAudioContract.h"

static NSString *const SGRecipeKey = @"automix.auto_transition_recipe";
static NSString *const SGModeKey = @"automix.mode";
static NSString *const SGTransactionKey = @"vitrine.autodj.transaction";
static NSString *const SGPlayerService = @"spotify.player.esperanto.proto.ContextPlayer";
static NSString *const SGAutomixService = @"spotify.automix.esperanto.proto.Automix";

static NSString *SGText(id value) { return [value isKindOfClass:NSString.class] ? value : @""; }
// Only the allowlisted song, occurrence and cue fields cross onto the I/O queue.
// Different plays of the same song pair retain distinct records.
static void SGRecordMixEvent(NSDictionary *s, NSString *stage, NSString *outcome,
                             NSString *reason, NSDictionary *plan) {
    NSString *outURI=SGText(s[@"uri"]), *inURI=SGText(s[@"nextURI"]);
    if (![outURI hasPrefix:@"spotify:track:"] || outURI.length!=36 ||
        ![inURI hasPrefix:@"spotify:track:"] || inURI.length!=36) return;
    NSMutableDictionary *identity=[NSMutableDictionary dictionaryWithDictionary:@{@"uri":outURI,@"nextURI":inURI}];
    for (NSString *key in @[@"uid",@"nextUID",@"playbackID"]) {
        NSString *value=SGText(s[key]);
        if (!value.length || value.length>128) return;
        identity[key]=[value copy];
    }
    if ([s[@"controlRevision"] isKindOfClass:NSNumber.class]) identity[@"controlRevision"]=s[@"controlRevision"];
    NSMutableDictionary *event=[NSMutableDictionary dictionaryWithObject:outcome forKey:@"outcome"];
    if ([stage isEqual:@"observation"] && SGAutoDJContextKindForURI(s[@"contextURI"]) != SGAutoDJContextUnsupported)
        event[@"contextURI"] = [s[@"contextURI"] copy];
    if ([stage isEqual:@"observation"]) {
        for (NSString *key in @[@"airPlay",@"localOutput"])
            if ([s[key] isKindOfClass:NSNumber.class]) event[key]=s[key];
        for (NSString *key in @[@"trackTitle",@"nextTitle"]) {
            NSString *title=SGAutoDJHistoryTitle(s[key]);
            if (title) event[key]=[title copy];
        }
    }
    if (SGText(reason).length) event[@"reason"]=[reason substringToIndex:MIN(reason.length, 320u)];
    if ([stage isEqual:@"prerequisite"] && plan[@"cleanupTargets"])
        event[@"cleanupTargets"]=plan[@"cleanupTargets"];
    if (plan[@"presentationDurationSeconds"]) {
        NSDictionary *active = plan[@"activePromotionEnvelope"];
        event[@"timingBound"] = active ? @"source-with-active-promotion-envelope" : @"presentation";
        if (active) event[@"activePromotionEnvelope"] = active;
    }
    for (NSString *key in @[@"technique",@"effectVariant",@"musicUnderstandingCoverage",@"timedLyricCoverage",@"energyDirection",@"camelotAtCues"]) {
        NSString *value=SGText(plan[key]);
        if (value.length && value.length<=80) event[key]=value;
    }
    for (NSString *key in @[@"startAms",@"startBms",@"durationMs",@"durationBars",@"presetID",
                            @"volumeStyleID",@"eqStyleID",@"filterStyleID",@"fxStyleID",@"loopStyleID",@"overlapPlaybackSeconds",@"presentationDurationSeconds",
                            @"outgoingSourceSeconds",@"estimatedBeatDriftBeats",@"presentationShiftMilliseconds"]) {
        NSNumber *number=plan[key];
        if ([number isKindOfClass:NSNumber.class] && isfinite(number.doubleValue)) event[key]=number;
    }
    NSDictionary *bridge=plan[@"tempoBridge"];
    if ([bridge isKindOfClass:NSDictionary.class]) {
        for (NSString *key in @[@"outgoingBPM", @"incomingBPM"]) {
            NSNumber *bpm=bridge[key];
            if ([bpm isKindOfClass:NSNumber.class] && bpm.doubleValue>=25 && bpm.doubleValue<=320) event[key]=bpm;
        }
    }
    static dispatch_queue_t queue;
    static NSString *file;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
#if TARGET_OS_OSX
        file=NSProcessInfo.processInfo.environment[@"AUTODJ_HISTORY_TEST_FILE"];
#else
        NSString *cache=NSSearchPathForDirectoriesInDomains(NSCachesDirectory,NSUserDomainMask,YES).firstObject;
        file=[cache stringByAppendingPathComponent:@"Vitrine/AutoDJ-history.json"];
#endif
        queue=dispatch_queue_create("dev.vitrine.autodj.mix-history", DISPATCH_QUEUE_SERIAL);
    });
    if (!file.length) return;
    NSTimeInterval time=NSDate.date.timeIntervalSince1970;
    dispatch_async(queue, ^{
        static NSMutableArray<NSDictionary *> *records;
        if (!records) {
            NSError *error=nil;
            NSData *data=[NSData dataWithContentsOfFile:file options:0 error:&error];
            if (!data && error.code!=NSFileReadNoSuchFileError) return;
            NSDictionary *existing=data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
            if ([existing isKindOfClass:NSDictionary.class] && [existing[@"version"] isEqual:@1] &&
                [existing[@"pairs"] isKindOfClass:NSArray.class] && [existing[@"pairs"] count]<=64)
                records=[existing[@"pairs"] mutableCopy];
            if (!records) records=[NSMutableArray array];
        }
        NSUInteger index=[records indexOfObjectPassingTest:^BOOL(NSDictionary *row, __unused NSUInteger i, __unused BOOL *stop) {
            return [row isKindOfClass:NSDictionary.class] && [row[@"pair"] isEqual:identity];
        }];
        NSMutableDictionary *record=index==NSNotFound ? [@{@"pair":identity,@"firstSeenAt":@(time)} mutableCopy] :
            [records[index] mutableCopy];
        if ([stage isEqual:@"observation"] && [record[stage] isKindOfClass:NSDictionary.class]) {
            NSDictionary *previous=record[stage][@"details"];
            if ([previous isKindOfClass:NSDictionary.class]) {
                for (NSString *key in @[@"trackTitle",@"nextTitle"])
                    if (!event[key] && SGAutoDJHistoryTitle(previous[key])) event[key]=previous[key];
            }
        }
        if ([record[stage][@"details"] isEqual:event]) return;
        record[stage]=@{@"time":@(time),@"details":event};
        NSMutableArray *updated=[records mutableCopy];
        if (index!=NSNotFound) [updated removeObjectAtIndex:index];
        [updated addObject:record];
        if (updated.count>64) [updated removeObjectAtIndex:0];
        NSData *json=[NSJSONSerialization dataWithJSONObject:@{@"version":@1,@"pairs":updated} options:0 error:NULL];
        if (!json) return;
        [NSFileManager.defaultManager createDirectoryAtPath:file.stringByDeletingLastPathComponent
            withIntermediateDirectories:YES attributes:nil error:NULL];
        if ([json writeToFile:file options:NSDataWritingAtomic error:NULL]) records=updated;
    });
}

// A lookup performed by our analyzer cannot acknowledge a player transition.
static char analysisMarker;
static void (^analysisCallback(void (^callback)(NSData *)))(NSData *) {
    void (^wrapped)(NSData *) = [^(NSData *data){ callback(data); } copy];
    objc_setAssociatedObject(wrapped, &analysisMarker, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return wrapped;
}
BOOL SGAutoDJIsAnalysisCallback(id callback) {
    return callback && objc_getAssociatedObject(callback, &analysisMarker) != nil;
}
static NSDictionary *nativeMenuFallback;
static NSArray *nativeMenuIdentity(NSDictionary *pair) {
    NSMutableArray *values=[NSMutableArray array];
    for (NSString *key in @[@"uri",@"uid",@"nextURI",@"nextUID",@"playbackID"]) {
        NSString *value=SGText(pair[key]);
        if (!value.length) return nil;
        [values addObject:value];
    }
    return values;
}
static NSDictionary *nativeMenuQueueGate;
static NSDictionary *nativeMenuSelectedOccurrence;
static BOOL SGNativeMenuQueueReason(NSString *reason) {
    return [reason isEqual:@"provider-unverified"] || [reason isEqual:@"queue-witness-unavailable"] ||
        [reason isEqual:@"queue-witness-stale-or-unaccepted"] || [reason isEqual:@"airplay-local-audio-unavailable"];
}
static BOOL SGNativeMenuAlreadySelected(NSDictionary *pair) {
    NSArray *identity=nativeMenuIdentity(pair);
    @synchronized(NSProcessInfo.class) {
        return identity && [nativeMenuSelectedOccurrence[@"identity"] isEqual:identity] &&
            [nativeMenuSelectedOccurrence[@"revision"] isEqual:pair[@"controlRevision"]] &&
            (!nativeMenuSelectedOccurrence[@"plan"] ||
             ([nativeMenuSelectedOccurrence[@"sessionID"] isEqual:pair[@"sessionID"]] &&
              [nativeMenuSelectedOccurrence[@"contextURI"] isEqual:pair[@"contextURI"]]));

    }
}
static void SGSetNativeMenuQueueGate(NSDictionary *pair, NSString *reason) {
    NSArray *identity=nativeMenuIdentity(pair);
    uint64_t revision=[pair[@"controlRevision"] unsignedLongLongValue];
    @synchronized(NSProcessInfo.class) {
        BOOL selected=[nativeMenuSelectedOccurrence[@"identity"] isEqual:identity] &&
            [nativeMenuSelectedOccurrence[@"revision"] isEqual:pair[@"controlRevision"]];
        nativeMenuQueueGate=identity && revision && !selected && SGNativeMenuQueueReason(reason) &&
            [pair[@"enabled"] isEqual:@YES] && ([pair[@"localOutput"] isEqual:@YES] ||
            ([reason isEqual:@"airplay-local-audio-unavailable"] && [pair[@"airPlayMenuEligible"] isEqual:@YES])) ?
            @{@"identity":identity,@"revision":@(revision),@"reason":reason,
              @"expires":@(NSProcessInfo.processInfo.systemUptime+3.)} : nil;
    }
}
NSDictionary *SGAutoDJTakeNativeMenuFallback(NSDictionary *pair, NSData *response, uint64_t revision) {
    if (!revision || ![response isKindOfClass:NSData.class] || !response.length || response.length>4*1024*1024) return nil;
    NSArray *identity=nativeMenuIdentity(pair);
    if (!identity) return nil;
    if ([pair[@"playerMenu"] isEqual:@YES]) {
        if ([pair[@"controlRevision"] unsignedLongLongValue]!=revision ||
            [pair[@"menuDeadline"] doubleValue]<=NSProcessInfo.processInfo.systemUptime || ![pair[@"sessionID"] length]) return nil;
        NSMutableDictionary *chosen=[SGAutoDJSpotifyMenuPlan(response,pair[@"uri"],pair[@"nextURI"],
            [pair[@"duration"] doubleValue],[pair[@"incoming"] doubleValue],[pair[@"position"] doubleValue],
            SGAutoDJPrefersLongOverlap()) mutableCopy];
        chosen[@"menuFallbackReason"]=@"spotify-player-menu";
        chosen[@"styleMenu"]=[response copy];
        return [chosen copy];
    }
    NSDictionary *gate;
    @synchronized(NSProcessInfo.class) {
        NSDictionary *saved=nativeMenuFallback;
        NSDictionary *plan=saved[@"plan"];
        if ([saved[@"revision"] unsignedLongLongValue]==revision && [saved[@"identity"] isEqual:identity] &&
            [plan[@"nativeResponseSHA256"] isEqual:SGRecipeSHA256(response)] &&
            [plan[@"startAms"] doubleValue]>=([pair[@"position"] doubleValue]+2.)*1000.) {
            nativeMenuFallback=nil;
            return plan;
        }
        gate=nativeMenuQueueGate;
    }
    if ([gate[@"revision"] unsignedLongLongValue]!=revision || ![gate[@"identity"] isEqual:identity] ||
        [gate[@"expires"] doubleValue]<=NSProcessInfo.processInfo.systemUptime) return nil;
    double outgoing=[pair[@"duration"] doubleValue], incoming=[pair[@"incoming"] doubleValue];
    double position=[pair[@"position"] doubleValue];
    NSDictionary *plan=SGAutoDJStreamingCurrentDJPlan(response,pair[@"uri"],pair[@"nextURI"],outgoing,incoming,
        outgoing,position,[pair[@"blend"] doubleValue],[identity hash],NO,NULL,NULL);
    if (![plan[@"djMixCandidate"] boolValue] || [plan[@"startAms"] doubleValue]<(position+2.)*1000.) return nil;
    @synchronized(NSProcessInfo.class) {
        // The normal publisher can revoke this admission as soon as queue proof arrives.
        NSDictionary *current=nativeMenuQueueGate;
        if (![current[@"identity"] isEqual:identity] || [current[@"revision"] unsignedLongLongValue]!=revision ||
            [current[@"expires"] doubleValue]<=NSProcessInfo.processInfo.systemUptime) return nil;
        nativeMenuQueueGate=nil;
        nativeMenuSelectedOccurrence=@{@"identity":identity,@"revision":@(revision)};
    }
    NSMutableDictionary *selected=[plan mutableCopy];
    selected[@"menuFallbackReason"]=gate[@"reason"];
    return selected;
}
void SGAutoDJRecordNativeMenuFallback(NSDictionary *pair, NSDictionary *plan) {
    // Commit only once the selected response has actually been delivered.
    NSArray *identity=nativeMenuIdentity(pair);
    if (identity && [pair[@"playerMenu"] isEqual:@YES] && [plan[@"djMixCandidate"] boolValue] &&
        [plan[@"menuFallbackReason"] isEqual:@"spotify-player-menu"] && [pair[@"sessionID"] length]) {
        @synchronized(NSProcessInfo.class) {
            nativeMenuQueueGate=nil;
            nativeMenuSelectedOccurrence=@{@"identity":identity,@"revision":pair[@"controlRevision"],
                @"sessionID":pair[@"sessionID"],@"contextURI":pair[@"contextURI"],@"plan":[plan copy]};
        }
    }
    SGRecordMixEvent(pair,@"analysis",@"planned",plan[@"menuFallbackReason"],plan);
    SGRecordMixEvent(pair,@"publication",@"selected-native-menu",
        plan[@"menuFallbackReason"] ?: @"unsupported-platform-menu-fallback",plan);
}
static void SGStageNativeMenuFallback(NSDictionary *pair, NSDictionary *plan, NSDictionary *reply) {
    NSString *reason=reply[@"reason"];
    NSDictionary *evidence=reply[@"failureEvidence"];
    NSDictionary *held=evidence[@"heldCoreWork"];
    BOOL readerRefused=[reason isEqual:@"unsupported-concrete-platform"] &&
        ![evidence[@"heldCoreWorkAdmitted"] boolValue] && !held;
    BOOL sourceMissing=[reason isEqual:@"source-record-mismatch"] &&
        [evidence[@"preAdmissionNoWork"] isEqual:@YES] &&
        [evidence[@"heldCoreWorkAdmitted"] isEqual:@NO] &&
        [evidence[@"operationInvoked"] isEqual:@NO] && !held;
    BOOL nativeModeRefused=[reason isEqual:@"autoplay-native-admission-unverified"] &&
        [held[@"reason"] isEqual:reason] && [held[@"invoked"] isEqual:@NO] &&
        [held[@"acceptanceUnknown"] isEqual:@NO];
    if (!(readerRefused || sourceMissing || nativeModeRefused) ||
        ![reply[@"acceptanceUnknown"] isEqual:@NO] || reply[@"initialHeldCore"] ||
        ![plan[@"djMixCandidate"] boolValue] || ![plan[@"nativeResponseSHA256"] isKindOfClass:NSString.class]) return;
    NSArray *identity=nativeMenuIdentity(pair);
    uint64_t revision=[pair[@"controlRevision"] unsignedLongLongValue];
    if (!identity || !revision) return;
    @synchronized(NSProcessInfo.class) {
        NSMutableDictionary *fallback=[plan mutableCopy];
        fallback[@"menuFallbackReason"]=reason;
        nativeMenuFallback=@{@"identity":identity,@"revision":@(revision),@"plan":[fallback copy]};
    }
}

void SGAutoDJRecordMenuSelection(NSDictionary *s, NSDictionary *plan) {
    SGRecordMixEvent(s,@"observation",@"native-menu-pair",nil,nil);
    SGRecordMixEvent(s,@"analysis",@"selected-native-menu",nil,plan);
}
void SGAutoDJRecordConfirmedMixOverlap(NSDictionary *pair) {
    SGRecordMixEvent(pair,@"audio",@"two-source-overlap-confirmed",nil,nil);
}

void SGAutoDJRecordMixPresentation(NSDictionary *pair, BOOL mixing) {
    SGRecordMixEvent(pair,mixing?@"mixingSignal":@"readySignal",
        mixing?@"mixing-indicator-active":@"auto-mix-indicator-ready",nil,nil);
}

static BOOL SGCleanupSameObservedContent(NSDictionary *a, NSDictionary *b) {
    if(![a isKindOfClass:NSDictionary.class]||![b isKindOfClass:NSDictionary.class])return NO;
    NSMutableDictionary *left=[a mutableCopy],*right=[b mutableCopy];
    // The admission nonce can surface in a cached projection. Ignore it only
    // when deciding whether another identical write would add evidence.
    [left removeObjectForKey:SGTransactionKey];[right removeObjectForKey:SGTransactionKey];
    return [left isEqual:right];
}
static NSNumber *SGCanonicalEpoch(NSDictionary *s,NSString *key) {
    id value=s[key];
    if(![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID() ||
       !strchr("cCsSiIlLqQ",[value objCType][0]) ||
       (strchr("csilq",[value objCType][0]) && [value longLongValue]<0))return nil;
    return value;
}
// A receipt identifies the original native mutation. The current cleanup
// observation has its own identity/control epoch and must never replace it.
static NSDictionary *SGCurrentRefreshReceipt(id value) {
    if(![value isKindOfClass:NSDictionary.class]||[value count]!=7)return nil;
    NSDictionary *raw=value;NSMutableDictionary *receipt=[NSMutableDictionary dictionary];
    for(NSString *key in @[@"token",@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid"]){
        NSString *text=SGText(raw[key]);if(!text.length||text.length>1024)return nil;
        NSData *utf8=[text dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
        if(!utf8.length||utf8.length>1024||memchr(utf8.bytes,0,utf8.length))return nil;
        receipt[key]=[text copy];
    }
    NSString *token=receipt[@"token"],*uri=receipt[@"uri"];
    if(token.length!=36||uri.length!=36||![uri hasPrefix:@"spotify:track:"])return nil;
    for(NSUInteger i=0;i<36;++i){
        unichar c=[token characterAtIndex:i];
        if(i==8||i==13||i==18||i==23){if(c!='-')return nil;}
        else if(!((c>='0'&&c<='9')||(c>='A'&&c<='F')||(c>='a'&&c<='f')))return nil;
    }
    for(NSUInteger i=14;i<36;++i){unichar c=[uri characterAtIndex:i];
        if(!((c>='0'&&c<='9')||(c>='A'&&c<='Z')||(c>='a'&&c<='z')))return nil;}
    NSNumber *control=SGCanonicalEpoch(raw,@"controlRevision");if(!control||!control.unsignedLongLongValue)return nil;
    receipt[@"controlRevision"]=[control copy];return [receipt copy];
}
static BOOL SGCurrentRefreshIdentityMatches(NSDictionary *a,NSDictionary *b) {
    if(![a isKindOfClass:NSDictionary.class]||![b isKindOfClass:NSDictionary.class])return NO;
    for(NSString *key in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid"])
        if(!SGText(a[key]).length||![a[key]isEqual:b[key]])return NO;
    NSNumber *control=SGCanonicalEpoch(a,@"controlRevision");
    return control&&control.unsignedLongLongValue>0&&[control isEqual:SGCanonicalEpoch(b,@"controlRevision")];
}
static BOOL SGNativeOccurrenceDiffersFromReceipt(NSDictionary *receipt,NSDictionary *snapshot) {
    if(![receipt isKindOfClass:NSDictionary.class]||![snapshot isKindOfClass:NSDictionary.class])return NO;
    NSArray *keys=@[@"sessionID",@"contextURI",@"uri",@"uid"];
    for(NSString *key in keys)if(!SGText(receipt[key]).length||!SGText(snapshot[key]).length)return NO;
    for(NSString *key in keys)if(![receipt[key]isEqual:snapshot[key]])return YES;
    return NO;
}
static BOOL SGSourceEndProofMatchesReceipt(NSDictionary *receipt,NSDictionary *snapshot) {
    NSNumber *receiptControl=SGCanonicalEpoch(receipt,@"controlRevision");
    NSNumber *currentControl=SGCanonicalEpoch(snapshot,@"controlRevision");
    return receiptControl&&currentControl&&receiptControl.unsignedLongLongValue>0&&
        [receiptControl isEqual:currentControl]&&SGNativeOccurrenceDiffersFromReceipt(receipt,snapshot);
}
static BOOL SGCurrentRefreshTerminalProof(NSDictionary *result,NSDictionary *candidate) {
    BOOL on=[candidate[@"enabled"]isEqual:@YES]&&[candidate[@"controlChangeCleanup"]isEqual:@YES];
    BOOL sourceEnd=[candidate[@"enabled"]isEqual:@YES]&&[candidate[@"sourceEndProofOnly"]isEqual:@YES];
    BOOL off=[candidate[@"enabled"]isEqual:@NO]&&candidate[@"controlChangeCleanup"]==nil;
    BOOL admitted=[result[@"restorationAdmissionBound"]isEqual:@YES]&&
        ((on&&[result[@"controlChangeAdmissionBound"]isEqual:@YES])||
         (sourceEnd&&[result[@"sourceEndProofAdmissionBound"]isEqual:@YES])||
         (off&&[result[@"offAdmissionBound"]isEqual:@YES]));
    if(!admitted)return NO;
    if(sourceEnd&&![result[@"cleanupOutcome"]isEqual:@"endedAndNoLongerOwned"])return NO;
    if([result[@"cleanupOutcome"]isEqual:@"restored"])
        return [result[@"protectedRecipeRestoredVerified"]isEqual:@YES]&&
            [result[@"originalNativeRefreshCompleted"]isEqual:@YES];
    if(![result[@"cleanupOutcome"]isEqual:@"endedAndNoLongerOwned"]||
       ![result[@"invoked"]isEqual:@NO]||![result[@"readOnly"]isEqual:@YES]||
       ![result[@"newCacheProtectedRecipeAbsentVerified"]isEqual:@YES]||
       ![result[@"oldSourceRestored"]isEqual:@NO]||![result[@"alreadyAdmittedOverlapRetracted"]isEqual:@NO])return NO;
    NSDictionary *evidence=[result[@"cleanupEvidence"]isKindOfClass:NSDictionary.class]?result[@"cleanupEvidence"]:nil;
    for(NSString *key in @[@"admissionOpen",@"sourceIdentityChanged",@"currentSourceBound",@"currentMapMatches",
                           @"nativeMapCopied",@"nativeMapTransactionAbsent",@"sourceIdentityRechecked",@"protectedCachesRechecked",
                           @"controllerURIMatches",@"protectedCachesReadable",@"ownedRecipeAbsent",@"controlMatches"])
        if(![evidence[key]isEqual:@YES])return NO;
    if(![evidence[@"restorationAdmissionBound"]isEqual:@YES]||
       (on&&![evidence[@"controlChangeAdmissionBound"]isEqual:@YES])||
       (sourceEnd&&![evidence[@"sourceEndProofAdmissionBound"]isEqual:@YES])||
       (off&&![evidence[@"offAdmissionBound"]isEqual:@YES]))return NO;
    return YES;
}
static NSArray *SGOccurrence(NSDictionary *s) {
    return @[SGText(s[@"uri"]), SGText(s[@"uid"]), SGText(s[@"sessionID"]),
             SGText(s[@"playbackID"]), SGText(s[@"contextURI"])];
}
static NSArray *SGPair(NSDictionary *s) {
    NSArray *pair=@[SGOccurrence(s), SGText(s[@"nextURI"]), SGText(s[@"nextUID"]), s[@"blendSeconds"] ?: @5,
             s[@"controlRevision"] ?: @0];
#if SG_DRIVER
    if([s[@"diagnosticCatalogueDurationProbe"] isEqual:@YES])
        pair=[pair arrayByAddingObjectsFromArray:@[@"diagnostic-source-bounds",s[@"diagnosticCatalogueDurationToken"] ?: NSNull.null]];
    if([s[@"diagnosticPublishRecipeBeforeIncoming"] isEqual:@YES])
        return [pair arrayByAddingObjectsFromArray:@[@"diagnostic-recipe-first",s[@"diagnosticVerifiedFallbackStart"] ?: NSNull.null]];
#endif
    return pair;
}
static NSArray *SGLiveEchoReadPairKey(NSDictionary *s) {
    return @[SGText(s[@"sessionID"]),SGText(s[@"contextURI"]),SGText(s[@"playbackID"]),
        SGText(s[@"uri"]),SGText(s[@"uid"]),SGText(s[@"nextURI"]),SGText(s[@"nextUID"])];
}
static NSDictionary *SGInheritedQueueOwnership(NSDictionary *s) {
    NSDictionary *ownership=[s[@"inheritedQueueContextOwnership"] isKindOfClass:NSDictionary.class]?
        s[@"inheritedQueueContextOwnership"]:nil;
    NSDictionary *occurrence=[ownership[@"currentOccurrence"] isKindOfClass:NSDictionary.class]?
        ownership[@"currentOccurrence"]:nil;
    NSDictionary *context=[s[@"contextMetadata"]isKindOfClass:NSDictionary.class]?s[@"contextMetadata"]:@{};
    NSString *owner=SGText(ownership[@"owner"]),*marker=SGText(ownership[@"ownerMarker"]);
    NSNumber *control=SGCanonicalEpoch(s,@"controlRevision");
    if(!ownership||![ownership[@"available"]isEqual:@YES]||
       ![ownership[@"schema"]isEqual:@"vitrine.autodj.inherited-context-ownership.v1"]||
       !owner.length||![marker isEqual:owner]||![ownership[@"sessionID"]isEqual:s[@"sessionID"]]||
       ![ownership[@"contextURI"]isEqual:s[@"contextURI"]]||
       ![occurrence[@"playbackID"]isEqual:s[@"playbackID"]]||
       ![occurrence[@"uri"]isEqual:s[@"uri"]]||![occurrence[@"uid"]isEqual:s[@"uid"]]||
       !control||![ownership[@"controlRevision"]isEqual:control]||
       ![context[@"vitrine.autodj.initial-mode-owner"]isEqual:owner]||
       ![context[@"automix.mode"]isEqual:@"auto"]||
       ![context[@"automix.mode_on_tracks"]isEqual:@"true"]||
       ![context[@"automix.queue"]isEqual:@"true"]||
       ![context[@"automix.autoplay"]isEqual:@"true"])return nil;
    return ownership;
}
static BOOL SGInheritedQueueModeContextIsOwned(NSDictionary *s) {
    return SGInheritedQueueOwnership(s)!=nil;
}
static BOOL SGInheritedQueueModeControllerFlag(NSDictionary *observation,NSDictionary *snapshot) {
    return [observation isKindOfClass:NSDictionary.class]&&
        [observation[@"readOnly"]isEqual:@YES]&&[observation[@"available"]isEqual:@YES]&&
        [observation[@"sourceOccurrenceBound"]isEqual:@YES]&&[observation[@"controlMatches"]isEqual:@YES]&&
        [observation[@"rawQueueAdmissionFlagKnown"]isEqual:@YES]&&
        [observation[@"rawQueueAdmissionFlag"]isEqual:@YES]&&
        SGCurrentRefreshIdentityMatches(observation,snapshot);
}
static NSDictionary *SGInheritedParentContextProof(NSDictionary *s) {
    NSDictionary *ownership=SGInheritedQueueOwnership(s);
    NSDictionary *context=[s[@"contextMetadata"]isKindOfClass:NSDictionary.class]?s[@"contextMetadata"]:@{};
    NSNumber *control=SGCanonicalEpoch(s,@"controlRevision");
    if(!ownership||SGAutoDJContextKindForURI(s[@"contextURI"])==SGAutoDJContextUnsupported||!control)return nil;
    NSArray *identity=@[SGText(s[@"sessionID"]),SGText(s[@"contextURI"]),SGText(s[@"playbackID"]),
        SGText(s[@"uri"]),SGText(s[@"uid"]),control];
    for(id value in identity)if(![value isKindOfClass:NSString.class]&&![value isKindOfClass:NSNumber.class])return nil;
    NSString *owner=ownership[@"owner"];
    return @{ @"schema":@"vitrine.autodj.inherited-context-auto-queue.v1",@"owner":owner,
        @"boundIdentity":identity,@"parentContextMetadata":@{
            @"automix.mode":context[@"automix.mode"],@"automix.mode_on_tracks":context[@"automix.mode_on_tracks"],
            @"automix.queue":context[@"automix.queue"],@"automix.autoplay":context[@"automix.autoplay"],
            @"vitrine.autodj.initial-mode-owner":owner} };
}
#if SG_DRIVER
static NSDictionary *SGInheritedQueueModeIdentity(NSDictionary *s) {
    NSArray *keys=@[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"nextURI",@"nextUID"];
    NSMutableDictionary *identity=[NSMutableDictionary dictionaryWithCapacity:keys.count];
    for(NSString *key in keys){NSString *value=SGText(s[key]);if(!value.length)return nil;identity[key]=value;}
    return [identity copy];
}
#endif
static BOOL SGSamePair(NSDictionary *s, NSArray *pair) { return s && [SGPair(s) isEqual:pair]; }
static BOOL SGHasIdentity(NSDictionary *s) {
    for (NSString *key in @[@"uri", @"uid", @"sessionID", @"playbackID", @"contextURI", @"nextURI", @"nextUID"])
        if (!SGText(s[key]).length) return NO;
    return YES;
}
static BOOL SGUnsignedDecimalString(id value) {
    NSString *text=SGText(value);if(!text.length||text.length>20)return NO;
    for(NSUInteger i=0;i<text.length;++i){unichar c=[text characterAtIndex:i];if(c<'0'||c>'9')return NO;}
    return YES;
}
static BOOL SGHasAdjacentFuturePair(NSDictionary *s) {
    NSArray *future=[s[@"futureIdentities"] isKindOfClass:NSArray.class]?s[@"futureIdentities"]:nil;
    if(future.count<2||!SGHasIdentity(s))return NO;
    NSDictionary *b=[future[0] isKindOfClass:NSDictionary.class]?future[0]:nil;
    NSDictionary *c=[future[1] isKindOfClass:NSDictionary.class]?future[1]:nil;
    NSString *bURI=SGText(b[@"uri"]),*bUID=SGText(b[@"uid"]),*cURI=SGText(c[@"uri"]),*cUID=SGText(c[@"uid"]);
    return bUID.length&&cUID.length&&cURI.length==36&&[cURI hasPrefix:@"spotify:track:"]&&
        [bURI isEqual:s[@"nextURI"]]&&[bUID isEqual:s[@"nextUID"]]&&
        ![bUID isEqual:cUID]&&![s[@"uid"] isEqual:bUID]&&![s[@"uid"] isEqual:cUID];
}
static NSDictionary *SGLeaseTrack(NSDictionary *s, BOOL incoming) {
    id metadata = s[incoming ? @"nextMetadata" : @"metadata"];
    if (![metadata isKindOfClass:NSDictionary.class]) return nil;
    return @{@"sessionID":SGText(s[@"sessionID"]), @"contextURI":SGText(s[@"contextURI"]),
        @"uri":SGText(s[incoming ? @"nextURI" : @"uri"]), @"uid":SGText(s[incoming ? @"nextUID" : @"uid"]), @"metadata":metadata};
}
static NSDictionary *SGRestorationOperationIdentity(NSDictionary *operation) {
    if(![operation isKindOfClass:NSDictionary.class] || ![operation[@"kind"] isEqual:@"restore"])return nil;
    NSNumber *token=SGCanonicalEpoch(operation,@"operationID");if(!token || !token.unsignedLongLongValue)return nil;
    NSMutableDictionary *identity=[@{@"operationID":[token copy],@"kind":@"restore"} mutableCopy];
    for(NSString *key in @[@"sessionID",@"contextURI",@"uri",@"uid"]){
        NSString *value=SGText(operation[key]);if(!value.length || value.length>1024)return nil;
        identity[key]=[value copy];
    }
    return [identity copy];
}
static NSDictionary *SGConsumedTrack(NSDictionary *s, NSString *recipe) {
    NSDictionary *track=SGLeaseTrack(s,NO), *m=track[@"metadata"];
    if(!recipe.length || ![m[SGRecipeKey] isEqual:recipe] || m[SGModeKey] || m[SGTransactionKey])return nil;
    for(NSString *k in m)if(([k hasPrefix:@"automix.mode"] && ![k isEqual:SGModeKey]) ||
        [k isEqual:@"fade_in_mode"] || [k isEqual:@"fade_out_mode"] ||
        [k hasSuffix:@".fade_in_mode"] || [k hasSuffix:@".fade_out_mode"])return nil;
    return track;
}
static NSDictionary *SGPromotedTrack(NSDictionary *s, NSArray *pair) {
    if(pair.count<3 || ![pair[0] isKindOfClass:NSArray.class] || [pair[0] count]<5)return nil;
    NSArray *old=pair[0];NSDictionary *track=SGLeaseTrack(s,NO),*m=track[@"metadata"];
    if(!track || m[SGModeKey] || m[SGTransactionKey] ||
       ![s[@"uri"] isEqual:pair[1]] || ![s[@"uid"] isEqual:pair[2]] ||
       ![s[@"sessionID"] isEqual:old[2]] || ![s[@"contextURI"] isEqual:old[4]])return nil;
    NSMutableDictionary *hint=[track mutableCopy];hint[@"promotedIncoming"]=@YES;return hint;
}
static NSArray *SGLeaseRecords(NSDictionary *s) {
    if ([s[@"trackRecords"] isKindOfClass:NSArray.class]) return s[@"trackRecords"];
    NSMutableArray *records = [NSMutableArray array];
    NSDictionary *a=SGLeaseTrack(s,NO), *b=SGLeaseTrack(s,YES);
    if(a)[records addObject:a]; if(b)[records addObject:b]; return records;
}
// The player state projection may keep the update nonce after the native ordered
// queue has already published B's complete authoritative map. For mode ownership
// only, replace exactly B with that fresh bound row. Never merge maps or strip a
// nonce; invalid/stale witnesses leave the player projection untouched.
static BOOL SGManualQueueNextAdmission(NSDictionary *row,NSDictionary *s,double now);
static BOOL SGIncomingAlreadyAuto(NSDictionary *row,NSDictionary *s,double now);
static BOOL SGCatalogueIncomingAuto(NSDictionary *row,NSDictionary *s);
static BOOL SGRecommendationPublicationAdmitted(NSDictionary *admission) {
    return [admission[@"allowed"]isEqual:@YES] &&
        ([admission[@"providerPolicy"]isEqual:@"same-provider-autoplay-prefix-v1"] ||
         [admission[@"providerPolicy"]isEqual:@"track-seed-autoplay-next-zero-v1"] ||
         ([admission[@"providerPolicy"] isEqual:@"manual-current-to-autoplay-next-zero-v1"] &&
          [admission[@"manualCurrentVerified"] isEqual:@YES] &&
          [admission[@"currentProvider"] isEqual:@"queue"] && [admission[@"nextProvider"] isEqual:@"autoplay"] &&
          [admission[@"manualTrackStationReturn"] isEqual:@YES] && SGText(admission[@"recommendationNextOrigin"]).length));
}
static BOOL SGNativeRecommendationContextReady(NSDictionary *s) {
    SGAutoDJContextKind kind=SGAutoDJContextKindForURI(s[@"contextURI"]);
    if (kind==SGAutoDJContextTrack) return YES;
    NSDictionary *flags=s[@"cachedContextFlags"];
    if (!SGAutoDJContextIsCatalogue(kind)) return NO;
    if (flags) return [flags[@"available"] isEqual:@YES] &&
        [flags[@"contextURIMatches"] isEqual:@YES] && [flags[@"modeAuto"] isEqual:@YES] &&
        [flags[@"modeOnTracksTrue"] isEqual:@YES] && [flags[@"autoplayTrue"] isEqual:@YES];
    // Station rows after a single or album are not members of the original
    // catalogue. A true lookup miss can route *planning* to the recommendation
    // backend. A mismatching record cannot. The ordered admission still binds
    // NEXT[0] and both occurrences. The backend independently verifies both
    // held station rows, the live context flags and actual playback settings.
    NSDictionary *policy=s[@"nativeContextPolicy"];
    if (![s[@"currentPairOnly"] isEqual:@YES] || ![s[@"automaticFuturePairScheduling"] isEqual:@YES] ||
        ![s[@"localOutput"] isEqual:@YES] ||
        ![policy[@"sourceRecordDiagnostic"][@"lookupFound"] isEqual:@NO]) return NO;
    NSDictionary *queue=s[@"orderedQueueWitness"];
    NSArray *rows=[queue[@"nextTracks"] isKindOfClass:NSArray.class] ? queue[@"nextTracks"] : nil;
    NSDictionary *next=[rows.firstObject isKindOfClass:NSDictionary.class] ? rows.firstObject : nil;
    return [queue[@"currentURI"] isEqual:s[@"uri"]] && [queue[@"currentUID"] isEqual:s[@"uid"]] &&
        [next[@"uri"] isEqual:s[@"nextURI"]] && [next[@"uid"] isEqual:s[@"nextUID"]] &&
        [next[@"rawIndex"] isEqual:@0] && [queue[@"currentMetadata"][SGModeKey] isEqual:@"auto"] &&
        ![next[@"metadata"][SGModeKey] isEqual:@"off"] &&
        SGAutoDJOrderedCatalogueRecommendationRoute(queue,s[@"contextURI"],next)!=nil;
}
static NSDictionary *SGFreshOrderedNextRow(NSDictionary *s,double now) {
    NSDictionary *w=[s[@"orderedQueueWitness"]isKindOfClass:NSDictionary.class]?s[@"orderedQueueWitness"]:nil;
    NSArray *binding=w[@"boundIdentity"];
    NSNumber *generation=SGCanonicalEpoch(w,@"acceptedGeneration"),*received=w[@"receivedAt"];
    NSArray *expected=@[SGText(s[@"sessionID"]),SGText(s[@"contextURI"]),SGText(s[@"playbackID"]),
        SGText(s[@"uri"]),SGText(s[@"uid"]),SGCanonicalEpoch(s,@"controlRevision")?:NSNull.null];
    NSArray *rows=[w[@"nextTracks"] isKindOfClass:NSArray.class]?w[@"nextTracks"]:@[];
    NSDictionary *row=rows.count&&[rows[0] isKindOfClass:NSDictionary.class]?rows[0]:nil;
    double at=[received doubleValue];
    BOOL complete=[row[@"initialSegment"]isEqual:@YES]&&[row[@"complete"]isEqual:@YES];
    BOOL admittedManual=SGManualQueueNextAdmission(row,s,now);
    BOOL admittedRecommendation=NO;
    if (!complete && [row[@"provider"] isEqual:@"autoplay"]) {
        NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(w,s,now);
        admittedRecommendation=SGRecommendationPublicationAdmitted(admission) ||
            [admission[@"providerPolicy"] isEqual:@"catalogue-autoplay-next-zero-v1"] ||
            [admission[@"providerPolicy"] isEqual:@"manual-current-to-autoplay-next-zero-v1"];
    }
    BOOL valid=[binding isEqual:expected]&&[w[@"currentURI"]isEqual:s[@"uri"]]&&[w[@"currentUID"]isEqual:s[@"uid"]]&&
        [generation isKindOfClass:NSNumber.class]&&generation.unsignedLongLongValue>0&&
        [received isKindOfClass:NSNumber.class]&&isfinite(now)&&isfinite(at)&&at<=now&&now-at<=1.0&&
        (complete||admittedManual||admittedRecommendation)&&
        [row[@"uri"]isEqual:s[@"nextURI"]]&&[row[@"uid"]isEqual:s[@"nextUID"]]&&
        [row[@"metadata"] isKindOfClass:NSDictionary.class]&&
        [@[@"absent",@"auto",@"conflict",@"unknown"] containsObject:row[@"canonicalMode"]?:@""];
    return valid?row:nil;
}
static BOOL SGHasExactAutoplayRecommendationPair(NSDictionary *s,double now) {
    NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(s[@"orderedQueueWitness"],s,now);
    NSDictionary *next=SGFreshOrderedNextRow(s,now);
    return [admission[@"allowed"]isEqual:@YES]&&
        [admission[@"providerPolicy"]isEqual:@"same-provider-autoplay-prefix-v1"]&&
        [admission[@"currentProvider"]isEqual:@"autoplay"]&&
        [admission[@"nextProvider"]isEqual:@"autoplay"]&&
        [next[@"provider"]isEqual:@"autoplay"]&&
        [next[@"uri"]isEqual:s[@"nextURI"]]&&[next[@"uid"]isEqual:s[@"nextUID"]];
}
static BOOL SGManualQueueNextAdmission(NSDictionary *row,NSDictionary *s,double now) {
    if(!row||![row[@"provider"]isEqual:@"queue"]||![row[@"initialSegment"]isEqual:@YES]||
       ![row[@"structurallyComplete"]isEqual:@YES]||![row[@"rawIndex"]isEqual:@0]||
       ![row[@"metadata"][@"manually_queued"]isEqual:@"true"]||row[@"metadata"][SGTransactionKey]||
       ![row[@"uri"]isEqual:s[@"nextURI"]]||![row[@"uid"]isEqual:s[@"nextUID"]])return NO;
    NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(s[@"orderedQueueWitness"],s,now);
    NSString *policy=SGText(admission[@"providerPolicy"]);
    return [admission[@"allowed"]isEqual:@YES]&&
        ([policy isEqual:@"exact-manually-queued-context-track-v1"]||
         [policy isEqual:@"exact-catalogue-manual-queue-next-zero-v1"]||
         [policy isEqual:@"exact-autoplay-manual-queue-next-zero-v1"]||
         [policy isEqual:@"manual-current-to-queue-next-zero-v1"]);
}
static BOOL SGIncomingAlreadyAuto(NSDictionary *row,NSDictionary *s,double now) {
    if(SGCatalogueIncomingAuto(row,s))return YES;
    NSDictionary *map=[row[@"metadata"]isKindOfClass:NSDictionary.class]?row[@"metadata"]:nil;
    NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(s[@"orderedQueueWitness"],s,now);
    BOOL manualCurrent=[admission[@"manualCurrentVerified"] isEqual:@YES];
    BOOL firstRecommendation=[admission[@"providerPolicy"] isEqual:@"catalogue-autoplay-next-zero-v1"];
    return (firstRecommendation||manualCurrent||SGManualQueueNextAdmission(row,s,now))&&[row[@"canonicalMode"]isEqual:@"auto"]&&
        [map[SGModeKey]isEqual:@"auto"]&&!map[SGTransactionKey];
}
static BOOL SGCatalogueIncomingAuto(NSDictionary *row, NSDictionary *s) {
    SGAutoDJContextKind kind=SGAutoDJContextKindForURI(s[@"contextURI"]);
    NSDictionary *map=row[@"metadata"];
    return SGAutoDJContextIsCatalogue(kind)&&
        [row[@"provider"]isEqual:@"context"]&&[row[@"complete"]isEqual:@YES]&&
        [row[@"initialSegment"]isEqual:@YES]&&
        [row[@"canonicalMode"]isEqual:@"auto"]&&[map isKindOfClass:NSDictionary.class]&&
        [map[SGModeKey]isEqual:@"auto"]&&!map[SGTransactionKey];
}
static NSDictionary *SGFreshInheritedQueueNextRow(NSDictionary *s,double now) {
    NSDictionary *proof=SGInheritedParentContextProof(s);
    NSDictionary *w=[s[@"orderedQueueWitness"]isKindOfClass:NSDictionary.class]?s[@"orderedQueueWitness"]:nil;
    if(!proof||!w||![w[@"currentProvider"]isEqual:@"context"]||![w[@"currentComplete"]isEqual:@YES]||
       ![w[@"currentURI"]isEqual:s[@"uri"]]||![w[@"currentUID"]isEqual:s[@"uid"]])return nil;
    NSDictionary *admission=SGAutoDJOrderedEntryPreviewAdmission(w,s,now);
    if(![admission[@"allowed"]isEqual:@YES]||![admission[@"providerPolicy"]isEqual:@"manual-queue-preview"])return nil;
    NSArray *rows=[w[@"nextTracks"]isKindOfClass:NSArray.class]?w[@"nextTracks"]:@[];
    NSDictionary *row=rows.count&&[rows[0]isKindOfClass:NSDictionary.class]?rows[0]:nil;
    NSDictionary *map=[row[@"metadata"]isKindOfClass:NSDictionary.class]?row[@"metadata"]:nil;
    if(!row||!map||![row[@"initialSegment"]isEqual:@YES]||![row[@"rawIndex"]isEqual:@0]||
       ![row[@"provider"]isEqual:@"queue"]||![row[@"structurallyComplete"]isEqual:@YES]||
       ![row[@"uri"]isEqual:s[@"nextURI"]]||![row[@"uid"]isEqual:s[@"nextUID"]]||
       ![row[@"canonicalMode"]isEqual:@"absent"]||map[SGModeKey]||map[SGTransactionKey]||map[SGRecipeKey])return nil;
    return row;
}
static NSDictionary *SGFreshOrderedCurrentMap(NSDictionary *s,double now);
static NSArray *SGModeLeaseRecords(NSDictionary *s,NSArray *baseRecords,double now) {
    NSArray *records=baseRecords?:SGLeaseRecords(s);
    NSDictionary *row=SGFreshOrderedNextRow(s,now);
    NSDictionary *currentMap=SGFreshOrderedCurrentMap(s,now);
    NSDictionary *w=[s[@"orderedQueueWitness"]isKindOfClass:NSDictionary.class]?s[@"orderedQueueWitness"]:nil;
    id currentCanonical=w[@"currentCanonicalMode"];
    BOOL currentConflict=NO;id currentMode=currentMap[SGModeKey];
    if(currentMap){
        currentConflict=currentMode&&![currentMode isEqual:@"auto"];
        for(NSString *key in currentMap)if(([key hasPrefix:@"automix.mode"]&&![key isEqual:SGModeKey])||
            [key isEqual:@"fade_in_mode"]||[key isEqual:@"fade_out_mode"]||
            [key hasSuffix:@".fade_in_mode"]||[key hasSuffix:@".fade_out_mode"])currentConflict=YES;
    }
    NSString *derivedCurrentCanonical=currentMap?(currentConflict?@"conflict":
        (currentMap[SGTransactionKey]?@"unknown":(currentMode?@"auto":@"absent"))):nil;
    // SGFreshOrderedCurrentMap also admits the exact, structurally complete
    // manual CURRENT with a verified adjacent occurrence. Its generic
    // currentComplete bit is false even after the player's recipe echo.
    NSDictionary *current=(currentMap &&
        [derivedCurrentCanonical isEqual:currentCanonical]&&
        ([currentCanonical isEqual:@"absent"]||[currentCanonical isEqual:@"auto"]))?
        @{ @"sessionID":SGText(s[@"sessionID"]), @"contextURI":SGText(s[@"contextURI"]),
           @"uri":SGText(s[@"uri"]), @"uid":SGText(s[@"uid"]), @"metadata":currentMap,
           @"canonicalMode":currentCanonical }:nil;
    if(current){
        NSUInteger matches=0;
        for(id raw in records)if([raw isKindOfClass:NSDictionary.class]&&
            [raw[@"sessionID"]isEqual:current[@"sessionID"]]&&[raw[@"contextURI"]isEqual:current[@"contextURI"]]&&
            [raw[@"uri"]isEqual:current[@"uri"]]&&[raw[@"uid"]isEqual:current[@"uid"]])++matches;
        // A fresh queue row cannot repair a missing or duplicate player
        // occurrence; the lease registry must already contain one exact row.
        if(matches!=1)current=nil;
    }
    if(!row&&!current)return records;
    NSArray *expected=@[SGText(s[@"sessionID"]),SGText(s[@"contextURI"]),SGText(s[@"playbackID"]),
        SGText(s[@"uri"]),SGText(s[@"uid"]),SGCanonicalEpoch(s,@"controlRevision")?:NSNull.null];
    NSMutableArray *replacement=[NSMutableArray arrayWithCapacity:records.count+1];
    for(id raw in records){
        if(![raw isKindOfClass:NSDictionary.class]){[replacement addObject:raw];continue;}
        BOOL exactCurrent=current&&[raw[@"sessionID"]isEqual:expected[0]]&&[raw[@"contextURI"]isEqual:expected[1]]&&
            [raw[@"uri"]isEqual:expected[3]]&&[raw[@"uid"]isEqual:expected[4]];
        if(exactCurrent){[replacement addObject:current];continue;}
        if(row&&[raw[@"sessionID"]isEqual:expected[0]]&&[raw[@"contextURI"]isEqual:expected[1]]&&
            [raw[@"uri"]isEqual:s[@"nextURI"]]&&[raw[@"uid"]isEqual:s[@"nextUID"]])continue;
        [replacement addObject:raw];
    }
    if(row)[replacement addObject:@{@"sessionID":expected[0],@"contextURI":expected[1],@"uri":row[@"uri"],@"uid":row[@"uid"],
        @"metadata":row[@"metadata"],@"canonicalMode":row[@"canonicalMode"]}];
    return [replacement copy];
}
#if SG_DRIVER
NSArray *SGAutoDJDiagnosticModeLeaseRecords(NSDictionary *s,NSArray *records,double now) {
    return SGModeLeaseRecords(s,records,now);
}
#endif
static NSString *SGCanonicalWriteBlock(NSDictionary *s, NSString *uri, NSString *uid, double now) {
    // A fresh complete ordered GetQueue row can supersede the stale player
    // projection for this exact current occurrence. Keep the same identity,
    // uniqueness, freshness, and canonical-mode checks used by lease reconcile;
    // never infer absence from a partial map or from another queue row.
    NSArray *records=SGModeLeaseRecords(s,SGLeaseRecords(s),now);
    for(id raw in records){
        if(![raw isKindOfClass:NSDictionary.class])continue;
        NSDictionary *record=raw;
        if(![record[@"uri"] isEqual:uri] || ![record[@"uid"] isEqual:uid])continue;
        id canonical=record[@"canonicalMode"];
        if([canonical isEqual:@"conflict"] || ([canonical isEqual:@"unknown"] && !record[@"metadata"][SGModeKey]))
            return @"Waiting for canonical transition settings before changing track metadata";
    }
    return nil;
}
#if SG_DRIVER
NSString *SGAutoDJDiagnosticCanonicalWriteBlock(NSDictionary *s,NSString *uri,NSString *uid,double now) {
    return SGCanonicalWriteBlock(s,uri,uid,now);
}
#endif
// Scratch diagnostic only; production defaults retain the current ordering.
static BOOL SGStagedPublication(NSDictionary *s) {
    if ([s[@"currentPairOnly"] isEqual:@YES] &&
        [s[@"searchFallbackStart"] isKindOfClass:NSNumber.class]) return YES;
#if SG_DRIVER
    return [s[@"diagnosticPublishRecipeBeforeIncoming"] isEqual:@YES];
#else
    (void)s; return NO;
#endif
}
// Source catalogue lengths bound native recipe endpoints only. Presentation
// duration/position stay untouched; no offset or trim transform is inferred.
static BOOL SGFutureReserved(NSDictionary*s){
#if SG_DRIVER
 return [s[@"diagnosticFuturePairExclusive"]isEqual:@YES];
#else
 (void)s;return NO;
#endif
}
static BOOL SGSourceProbe(NSDictionary *s) {
#if SG_DRIVER
    return [s[@"diagnosticCatalogueDurationProbe"] isEqual:@YES];
#else
    (void)s;return NO;
#endif
}
static NSDictionary *SGFreshOrderedCurrentMap(NSDictionary *s,double now);

static NSUInteger SGQueueMilliseconds(id value) {
    if(!SGUnsignedDecimalString(value)||[value length]>8)return 0;
    NSUInteger ms=(NSUInteger)[value longLongValue];
    return ms<=86400000?ms:0;
}

// When the player has already prepared a two-deck transition, its displayed
// duration can end at the queue promotion, three seconds before the A fade.
static NSDictionary *SGActivePromotionEnvelope(NSDictionary *s, double now, double outSeconds, double inSeconds) {
    double shown = [s[@"duration"] doubleValue];
    if (!isfinite(shown) || !isfinite(outSeconds) || !isfinite(inSeconds) ||
        shown <= 0 || shown >= outSeconds || inSeconds <= 0) return nil;
    NSDictionary *out = SGFreshOrderedCurrentMap(s, now);
    NSDictionary *row = SGFreshOrderedNextRow(s, now);
    NSDictionary *in = row[@"metadata"];
    if (!out || !in || ![row[@"rawIndex"] isEqual:@0] || ![row[@"initialSegment"] isEqual:@YES] ||
        !([row[@"complete"] isEqual:@YES] || [row[@"structurallyComplete"] isEqual:@YES]) ||
        ![SGAutoDJOrderedCurrentPairAdmission(s[@"orderedQueueWitness"],s,now)[@"allowed"] isEqual:@YES] ||
        [row[@"canonicalMode"] isEqual:@"conflict"] || [s[@"orderedQueueWitness"][@"currentCanonicalMode"] isEqual:@"conflict"] ||
        [out[SGModeKey] isEqual:@"off"] || [in[SGModeKey] isEqual:@"off"] || in[SGTransactionKey] ||
        ![out[@"automix.transition_uri"] isEqual:@"spotify:core-auto-transition"] ||
        ![in[@"automix.transition_uri"] isEqual:@"spotify:core-auto-transition"]) return nil;
    NSUInteger start = SGQueueMilliseconds(out[@"audio.fade_out_start_time"]);
    NSUInteger span = SGQueueMilliseconds(out[@"audio.fade_out_duration"]);
    NSUInteger overlap = SGQueueMilliseconds(in[@"audio.fade_overlap"]);
    NSString *inStartValue = in[@"audio.fade_in_start_time"];
    NSUInteger inStart = SGQueueMilliseconds(inStartValue);
    NSUInteger inSpan = SGQueueMilliseconds(in[@"audio.fade_in_duration"]);
    if (!start || !span || !overlap || !inSpan || (inStartValue && !inStart && ![inStartValue isEqual:@"0"]) ||
        start + span > outSeconds * 1000. + .5 || inStart + inSpan > inSeconds * 1000. + .5 ||
        // Playback overlap can differ from either source span at non-unity deck rates.
        // Admit only the observed unity outgoing case with an exact paired duration.
        overlap != span || fabs(start - shown * 1000. - 3000.) > 1.) return nil;
    NSMutableDictionary *observed=[@{@"fadeOutStartMs":@(start), @"fadeOutDurationMs":@(span),
        @"fadeInStartMs":@(inStart), @"fadeInDurationMs":@(inSpan), @"overlapMs":@(overlap)} mutableCopy];
    // Missing entry metadata used to decode as zero. Only an explicit
    // observation is a reliable clock for the next recommendation.
    if (inStartValue) observed[@"preparedEntryMs"]=@(inStart);
    return [observed copy];
}

// On a preloaded recommendation, B advances relative to the end of the
// player's original A envelope. The recording can extend well beyond that
// end. Use the same clock for both initial selection and live re-selection.
static double SGPerformanceLimit(NSDictionary *promotion,double source,double shown) {
    if (!promotion) return fmin(shown,source);
    double stop=([promotion[@"fadeOutStartMs"] doubleValue]+[promotion[@"fadeOutDurationMs"] doubleValue])*.001;
    return isfinite(stop) && stop>shown && stop<=source+.0005 ? fmin(source,stop) : fmin(source,shown);
}

static NSDictionary *SGResolvedPlaylistSourceBounds(NSDictionary *bounds,NSDictionary *s,double now) {
    if(SGAutoDJContextKindForURI(s[@"contextURI"])!=SGAutoDJContextPlaylist)return bounds;
    NSDictionary *current=SGFreshOrderedCurrentMap(s,now);
    NSDictionary *queue=s[@"orderedQueueWitness"];
    NSArray *rows=queue[@"nextTracks"];
    NSDictionary *next=rows.count?rows[0]:nil;
    NSDictionary *incoming=next[@"metadata"];
    if(!current||![queue[@"currentProvider"] isEqual:@"context"]||
       ![next[@"provider"] isEqual:@"context"]||![next[@"complete"] isEqual:@YES]||
       ![next[@"initialSegment"] isEqual:@YES]||![next[@"uri"] isEqual:s[@"nextURI"]]||
       ![next[@"uid"] isEqual:s[@"nextUID"]]||incoming[SGTransactionKey]||
       ![current[@"automix.transition_uri"] isEqual:@"spotify:core-auto-transition"]||
       ![incoming[@"automix.transition_uri"] isEqual:@"spotify:core-auto-transition"])return bounds;

    NSUInteger length=SGQueueMilliseconds(current[@"duration"]);
    NSUInteger cue=SGQueueMilliseconds(current[@"audio.fade_out_start_time"]);
    NSUInteger span=SGQueueMilliseconds(current[@"audio.fade_out_duration"]);
    NSUInteger overlap=SGQueueMilliseconds(incoming[@"audio.fade_overlap"]);
    double catalogue=[bounds[@"outgoingSeconds"] doubleValue]*1000;
    // Use the resolved CURRENT row only when the renderer has already
    // materialized a paired envelope that cannot fit the requested edition.
    if(!length||!cue||!span||span!=overlap||cue+span<=catalogue||
       cue+span>length||length<=catalogue)return bounds;

    NSMutableDictionary *resolved=[bounds mutableCopy];
    resolved[@"proof"]=@"TRACK_V4+resolved-ordered-current-duration";
    resolved[@"catalogueOutgoingSeconds"]=bounds[@"outgoingSeconds"];
    resolved[@"outgoingSeconds"]=@(length/1000.);
    return [resolved copy];
}

static NSDictionary *SGVerifiedNativeSourceBounds(NSDictionary *s,double now) {
    NSDictionary *b=[s[@"nativeSourceBounds"] isKindOfClass:NSDictionary.class]?s[@"nativeSourceBounds"]:nil;
    NSDictionary *identity=b[@"identity"];
    if(!b||![b[@"proof"] isEqual:@"TRACK_V4=10.duration7.sint32-ms"]||
       ![b[@"token"] isKindOfClass:NSString.class]||![[[NSUUID alloc]initWithUUIDString:b[@"token"]].UUIDString isEqual:b[@"token"]]||
       ![identity isKindOfClass:NSDictionary.class])return nil;
    for(NSString *key in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"nextURI",@"nextUID",@"controlRevision"])
        if(![identity[key] isEqual:s[key]])return nil;
    double issued=[b[@"issuedAt"] doubleValue],expires=[b[@"expiresAt"] doubleValue];
    double a=[b[@"outgoingSeconds"] doubleValue],z=[b[@"incomingSeconds"] doubleValue];
    if(!isfinite(now)||!isfinite(issued)||!isfinite(expires)||!isfinite(a)||!isfinite(z)||
       now<issued||now>=expires||expires-issued>30||a<1||a>86400||z<1||z>86400)return nil;
    return SGResolvedPlaylistSourceBounds(b,s,now);
}
static NSDictionary *SGPlanOccurrence(NSDictionary *,NSString *,NSString *,NSString *,NSString *);

static long long SGLiveEchoSourceDurationMilliseconds(id seconds) {
    if(![seconds isKindOfClass:NSNumber.class]||!isfinite([seconds doubleValue])||[seconds doubleValue]<=0||
       [seconds doubleValue]>86400)return -1;
    return llround([seconds doubleValue]*1000.0);
}

// Read-only fallback analysis crosses several asynchronous callbacks. TRACK_V4
// proof tokens rotate on refresh, so bind every stage to the exact occurrence,
// current ordered autoplay adjacency, and identical source milliseconds instead.
static NSDictionary *SGLiveEchoReadOnlyBindingCheck(NSDictionary *s,NSArray *expectedPair,
    NSDictionary *expectedOccurrence,double expectedOutgoing,double expectedIncoming,
    NSString *initialSourceToken,double now) {
    NSArray *observedPair=SGLiveEchoReadPairKey(s);
    NSDictionary *occurrence=SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"]);
    NSDictionary *queue=s[@"orderedQueueWitness"];
    NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(queue,s,now);
    NSDictionary *next=SGFreshOrderedNextRow(s,now);
    NSDictionary *bounds=SGVerifiedNativeSourceBounds(s,now);
    long long expectedOutMs=SGLiveEchoSourceDurationMilliseconds(@(expectedOutgoing));
    long long expectedInMs=SGLiveEchoSourceDurationMilliseconds(@(expectedIncoming));
    long long observedOutMs=bounds?SGLiveEchoSourceDurationMilliseconds(bounds[@"outgoingSeconds"]):-1;
    long long observedInMs=bounds?SGLiveEchoSourceDurationMilliseconds(bounds[@"incomingSeconds"]):-1;
    NSString *reason=nil;
    if(![observedPair isEqual:expectedPair])reason=@"current-pair-changed";
    else if(![occurrence isEqual:expectedOccurrence])reason=@"occurrence-or-control-changed";
    else if(![admission[@"allowed"]isEqual:@YES]||
            ![admission[@"providerPolicy"]isEqual:@"same-provider-autoplay-prefix-v1"]||
            ![next[@"provider"]isEqual:@"autoplay"]||![next[@"uri"]isEqual:s[@"nextURI"]]||
            ![next[@"uid"]isEqual:s[@"nextUID"]])reason=@"ordered-next-proof-changed";
    else if(!bounds)reason=@"fresh-source-bounds-unavailable-or-unbound";
    else if(expectedOutMs<0||expectedInMs<0||observedOutMs!=expectedOutMs||observedInMs!=expectedInMs)
        reason=@"source-duration-milliseconds-changed";
    NSMutableDictionary *result=[@{@"valid":@(reason==nil),@"reason":reason?:@"exact-read-only-binding",
        @"expectedOutgoingDurationMs":@(expectedOutMs),@"expectedIncomingDurationMs":@(expectedInMs),
        @"observedOutgoingDurationMs":@(observedOutMs),@"observedIncomingDurationMs":@(observedInMs),
        @"sourceTokenRotated":@(initialSourceToken.length&&![initialSourceToken isEqual:bounds[@"token"]]),
        @"orderedQueueRevision":queue[@"queueRevision"]?:NSNull.null,
        @"admissionReason":admission[@"reason"]?:NSNull.null,
        @"sourceProof":bounds[@"proof"]?:NSNull.null} mutableCopy];
    if(bounds[@"token"])result[@"sourceToken"]=bounds[@"token"];
    return [result copy];
}
static NSDictionary *SGCurrentRefreshWholeMap(id raw) {
    if(![raw isKindOfClass:NSDictionary.class]||[raw count]>4096)return nil;
    NSMutableDictionary *out=[NSMutableDictionary dictionary];NSUInteger total=0;
    for(id key in raw){id value=raw[key];
        if(![key isKindOfClass:NSString.class]||![value isKindOfClass:NSString.class])return nil;
        NSData*k=[key dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
        NSData*v=[value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
        if(!k||!v||!k.length||k.length>1024||v.length>65536||memchr(k.bytes,0,k.length)||memchr(v.bytes,0,v.length)||total>2*1024*1024-k.length-v.length)return nil;
        total+=k.length+v.length;out[[key copy]]=[value copy];
    }
    return [out copy];
}
// A fresh ordered GetQueue result is authoritative for the current occurrence
// as well as the incoming row. Use it as a whole map only when its binding and
// occurrence are exact, complete, and transaction-free. Never merge it with
// the player projection or strip a native transaction nonce.
static NSDictionary *SGFreshOrderedCurrentMap(NSDictionary *s,double now) {
    NSDictionary *w=[s[@"orderedQueueWitness"] isKindOfClass:NSDictionary.class]?s[@"orderedQueueWitness"]:nil;
    NSArray *binding=w[@"boundIdentity"];
    NSArray *expected=@[SGText(s[@"sessionID"]),SGText(s[@"contextURI"]),SGText(s[@"playbackID"]),
        SGText(s[@"uri"]),SGText(s[@"uid"]),SGCanonicalEpoch(s,@"controlRevision")?:NSNull.null];
    NSNumber *generation=SGCanonicalEpoch(w,@"acceptedGeneration"),*received=w[@"receivedAt"];
    double at=[received doubleValue];
    NSDictionary *map=SGCurrentRefreshWholeMap(w[@"currentMetadata"]);
    BOOL complete=[w[@"currentComplete"] isEqual:@YES] ||
        ([w[@"currentProvider"] isEqual:@"queue"] &&
         [SGAutoDJOrderedCurrentPairAdmission(w,s,now)[@"manualCurrentVerified"] isEqual:@YES]);
    BOOL valid=[binding isEqual:expected]&&[w[@"currentURI"] isEqual:s[@"uri"]]&&[w[@"currentUID"] isEqual:s[@"uid"]]&&
        complete&&generation&&generation.unsignedLongLongValue>0&&
        [received isKindOfClass:NSNumber.class]&&isfinite(now)&&isfinite(at)&&at<=now&&now-at<=1.0&&
        map&&!map[SGTransactionKey];
    return valid?map:nil;
}
// A retry witness is a newly accepted, occurrence-bound complete queue read.
// Its generation is scoped to its producer; a renewed timestamp alone is not
// fresh evidence. This token never replaces the held-Core terminal map proof.
static NSDictionary *SGCurrentRefreshCleanupQueueEvidence(NSDictionary *w,NSDictionary *s,double now) {
    if(![w isKindOfClass:NSDictionary.class])return nil;
    NSArray *expected=@[SGText(s[@"sessionID"]),SGText(s[@"contextURI"]),SGText(s[@"playbackID"]),
        SGText(s[@"uri"]),SGText(s[@"uid"]),SGCanonicalEpoch(s,@"controlRevision")?:NSNull.null];
    NSNumber *generation=SGCanonicalEpoch(w,@"acceptedGeneration"),*received=w[@"receivedAt"];
    NSDictionary *map=SGCurrentRefreshWholeMap(w[@"currentMetadata"]);
    BOOL valid=[w[@"boundIdentity"]isEqual:expected]&&[w[@"currentURI"]isEqual:s[@"uri"]]&&
        [w[@"currentUID"]isEqual:s[@"uid"]]&&[w[@"currentComplete"]isEqual:@YES]&&
        generation&&generation.unsignedLongLongValue>0&&[received isKindOfClass:NSNumber.class]&&
        CFGetTypeID((__bridge CFTypeRef)received)!=CFBooleanGetTypeID()&&
        isfinite(now)&&isfinite(received.doubleValue)&&received.doubleValue>=0&&received.doubleValue<=now&&
        map&&!map[SGTransactionKey];
    return valid?@{@"acceptedGeneration":generation,@"receivedAt":[received copy]}:nil;
}
// The decoder projects all rows, including rows outside the publication
// prefix. A lost head can still be present later or in playback history.
static BOOL SGOrderedQueueOmitsUID(NSDictionary *queue,NSString *uid) {
    NSArray *next=queue[@"nextTracks"],*previous=queue[@"previousTracks"];
    if(!uid.length||[queue[@"currentUID"]isEqual:uid]||
       ![queue[@"nextProjectionComplete"]isEqual:@YES]||
       ![next isKindOfClass:NSArray.class]||![previous isKindOfClass:NSArray.class]||
       ![queue[@"rawNextTrackCount"]isEqual:@(next.count)]||
       ![queue[@"rawPreviousTrackCount"]isEqual:@(previous.count)])return NO;
    for(NSArray *rows in @[next,previous])
        for(NSDictionary *row in rows)if([row[@"uid"]isEqual:uid])return NO;
    return YES;
}
static NSDictionary *SGRecipeCurrentMap(NSDictionary *s,double now) {
    NSDictionary *native=SGFreshOrderedCurrentMap(s,now);
    return native?:SGCurrentRefreshWholeMap(s[@"metadata"]);
}
static NSArray *SGRecipeLeaseRecords(NSDictionary *s,NSArray *records,double now) {
    NSDictionary *native=SGFreshOrderedCurrentMap(s,now);
    if(!native)return records?:SGLeaseRecords(s);
    NSArray *base=records?:SGLeaseRecords(s);NSMutableArray *out=[NSMutableArray arrayWithCapacity:base.count+1];
    for(id raw in base){
        if(![raw isKindOfClass:NSDictionary.class]){[out addObject:raw];continue;}
        if([raw[@"uri"] isEqual:s[@"uri"]]&&[raw[@"uid"] isEqual:s[@"uid"]])continue;
        [out addObject:raw];
    }
    [out addObject:@{@"sessionID":SGText(s[@"sessionID"]),@"contextURI":SGText(s[@"contextURI"]),
        @"uri":SGText(s[@"uri"]),@"uid":SGText(s[@"uid"]),@"metadata":native}];
    return [out copy];
}
// An explicit queue item disables B/C scheduling, not A/B source timing.
static BOOL SGNeedsPairBounds(NSDictionary *s) {
    return [s[@"automaticFuturePairScheduling"] isEqual:@YES] ||
        ([s[@"currentPairOnly"] isEqual:@YES] && [s[@"manualPairOnly"] isEqual:@YES]);
}
static BOOL SGPlanDurations(NSDictionary *s,double now,double *a,double *b) {
    *a=[s[@"duration"] doubleValue];*b=[s[@"incomingDuration"] doubleValue];
    if(SGNeedsPairBounds(s)){
        NSDictionary *bounds=SGVerifiedNativeSourceBounds(s,now);if(!bounds)return NO;
        *a=[bounds[@"outgoingSeconds"] doubleValue];*b=[bounds[@"incomingSeconds"] doubleValue];
        return YES;
    }
#if SG_DRIVER
    if(SGSourceProbe(s)) {
        NSDictionary *bounds=SGAutoDJDiagnosticSourceBounds(s,now);
        if(!bounds)return NO;
        *a=[bounds[@"outgoingSeconds"] doubleValue];*b=[bounds[@"incomingSeconds"] doubleValue];
    }
#endif
    return YES;
}
#if SG_DRIVER
static BOOL SGRefreshText(id value,NSUInteger cap) {
    if(![value isKindOfClass:NSString.class] || ![value length] || [value length]>cap)return NO;
    NSData *bytes=[value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
    return bytes && bytes.length<=cap && !memchr(bytes.bytes,0,bytes.length);
}
static NSDictionary *SGRefreshMap(id value) {
    if(![value isKindOfClass:NSDictionary.class] || [value count]>4096)return nil;
    NSMutableDictionary *copy=[NSMutableDictionary new];NSUInteger total=0;
    for(id key in value){id item=value[key];if(!SGRefreshText(key,1024) || ![item isKindOfClass:NSString.class] || [item length]>65536)return nil;
        NSData *data=[item dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
        if(!data || data.length>65536 || (data.length && memchr(data.bytes,0,data.length)))return nil;
        NSUInteger keyBytes=[key lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        if(keyBytes>2*1024*1024-total || data.length>2*1024*1024-total-keyBytes)return nil;
        total+=keyBytes+data.length;copy[[key copy]]=[item copy];}
    return [copy copy];
}
static NSDictionary *SGRefreshCurrentIdentity(NSDictionary *s) {
    if(![s isKindOfClass:NSDictionary.class])return nil;NSMutableDictionary *d=[NSMutableDictionary new];
    for(NSString *key in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid"]){if(!SGRefreshText(s[key],1024))return nil;d[key]=[s[key] copy];}
    NSString *uri=d[@"uri"];if(uri.length!=36 || ![uri hasPrefix:@"spotify:track:"])return nil;
    for(NSUInteger i=14;i<36;++i){unichar c=[uri characterAtIndex:i];if(!((c>='a'&&c<='z')||(c>='A'&&c<='Z')||(c>='0'&&c<='9')))return nil;}
    NSNumber *control=SGCanonicalEpoch(s,@"controlRevision");if(!control || !control.unsignedLongLongValue)return nil;
    d[@"controlRevision"]=[control copy];return [d copy];
}
static BOOL SGRefreshModesClear(NSDictionary *metadata) {
    if(metadata[SGModeKey] && ![metadata[SGModeKey] isEqual:@"auto"])return NO;
    for(NSString *key in metadata)if(([key hasPrefix:@"automix.mode"] && ![key isEqual:SGModeKey]) ||
        [key isEqual:@"fade_in_mode"] || [key isEqual:@"fade_out_mode"] ||
        [key hasSuffix:@".fade_in_mode"] || [key hasSuffix:@".fade_out_mode"])return NO;
    return YES;
}
#endif
static uint64_t SGPairSeedForURIs(NSArray<NSString *> *uris) {
    NSData *bytes = [[uris componentsJoinedByString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    uint64_t seed = 0;
    if (bytes) SGAutoDJSeedUTF8(bytes.bytes, bytes.length, &seed);
    return seed;
}
static uint64_t SGPairSeed(NSDictionary *s) {
    // Our occurrence-stable seed. Apple's duration rounding stage remains unresolved.
    return SGPairSeedForURIs(@[SGText(s[@"uri"]), SGText(s[@"nextURI"])]);
}
static NSDictionary *SGPlanOccurrence(NSDictionary *s,NSString *outURI,NSString *outUID,NSString *inURI,NSString *inUID){
    return @{@"sessionID":SGText(s[@"sessionID"]),@"contextURI":SGText(s[@"contextURI"]),
        @"playbackID":SGText(s[@"playbackID"]),@"controlRevision":s[@"controlRevision"]?:@0,
        @"outgoingURI":SGText(outURI),@"outgoingUID":SGText(outUID),
        @"incomingURI":SGText(inURI),@"incomingUID":SGText(inUID)};
}
static NSDictionary *SGAutoplayOrderedEvidenceStamp(NSDictionary *snapshot,double now) {
    NSDictionary *w=[snapshot[@"orderedQueueWitness"] isKindOfClass:NSDictionary.class]?
        snapshot[@"orderedQueueWitness"]:@{};
    NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(w,snapshot,now);
    NSDictionary *next=SGFreshOrderedNextRow(snapshot,now);
    BOOL exact=[admission[@"allowed"]isEqual:@YES]&&
        [admission[@"providerPolicy"]isEqual:@"same-provider-autoplay-prefix-v1"]&&
        [admission[@"currentProvider"]isEqual:@"autoplay"]&&
        [admission[@"nextProvider"]isEqual:@"autoplay"]&&
        [next[@"provider"]isEqual:@"autoplay"]&&
        [next[@"uri"]isEqual:snapshot[@"nextURI"]]&&[next[@"uid"]isEqual:snapshot[@"nextUID"]];
    return @{@"exact":@(exact),@"queueRevision":w[@"queueRevision"]?:NSNull.null,
        @"acceptedGeneration":w[@"acceptedGeneration"]?:NSNull.null,
        @"receivedAt":w[@"receivedAt"]?:NSNull.null,
        @"boundIdentity":admission[@"boundIdentity"]?:NSNull.null,
        @"outgoingIdentity":admission[@"outgoingIdentity"]?:NSNull.null,
        @"incomingIdentity":admission[@"incomingIdentity"]?:NSNull.null};
}
static BOOL SGAutoplaySourceMismatchRetryReady(NSDictionary *receipt,NSDictionary *snapshot,
    NSDictionary *plan,double now,BOOL retryAlreadyUsed) {
    if(retryAlreadyUsed||![receipt[@"state"]isEqual:@"not-admitted"]||
       ![receipt[@"reason"]isEqual:@"source-record-mismatch"]||
       ![receipt[@"preAdmissionNoWork"]isEqual:@YES]||
       ![receipt[@"heldCoreWorkAdmitted"]isEqual:@NO]||
       ![receipt[@"operationInvoked"]isEqual:@NO]||
       ![receipt[@"mutationAttempted"]isEqual:@NO]||
       ![receipt[@"acceptanceUnknown"]isEqual:@NO]||
       ![receipt[@"retryAllowed"]isEqual:@NO]||
       ![receipt[@"failureEvidence"][ @"sourceRecordDiagnostic"][ @"lookupFound"]isEqual:@NO]||
       ![receipt[@"failureEvidence"][ @"sourceRecordDiagnostic"][ @"requestedURIMatches"]isEqual:@NO]||
       ![receipt[@"failureEvidence"][ @"sourceRecordDiagnostic"][ @"requestedUIDMatches"]isEqual:@NO])return NO;
    NSDictionary *occurrence=receipt[@"occurrence"];
    if(![occurrence isKindOfClass:NSDictionary.class]||
       ![occurrence isEqual:SGPlanOccurrence(snapshot,snapshot[@"uri"],snapshot[@"uid"],
                                             snapshot[@"nextURI"],snapshot[@"nextUID"]) ]||
       ![plan[@"pairOccurrence"]isEqual:occurrence]||
       ![plan[@"recipe"]isEqual:receipt[@"recipe"]]||
       ![plan[@"recipeSHA256"]isEqual:receipt[@"recipeSHA256"]])return NO;
    double start=[plan[@"startAms"]doubleValue]/1000.,position=[snapshot[@"position"]doubleValue];
    if(!isfinite(now)||!isfinite(start)||!isfinite(position)||start<=position+12.)return NO;
    NSDictionary *fresh=SGAutoplayOrderedEvidenceStamp(snapshot,now);
    if(![fresh[@"exact"]isEqual:@YES])return NO;
    NSDictionary *old=[receipt[@"submissionQueueEvidence"]isKindOfClass:NSDictionary.class]?
        receipt[@"submissionQueueEvidence"]:@{};
    double submitted=[receipt[@"submittedAt"]doubleValue],received=[fresh[@"receivedAt"]doubleValue];
    if(!isfinite(submitted)||!isfinite(received)||received<=submitted)return NO;
    NSNumber *oldGeneration=[old[@"acceptedGeneration"] isKindOfClass:NSNumber.class]?old[@"acceptedGeneration"]:nil;
    NSNumber *newGeneration=[fresh[@"acceptedGeneration"] isKindOfClass:NSNumber.class]?fresh[@"acceptedGeneration"]:nil;
    if(!newGeneration||!newGeneration.unsignedLongLongValue||
       (oldGeneration&&newGeneration.unsignedLongLongValue<=oldGeneration.unsignedLongLongValue))return NO;
    NSString *oldRevision=[old[@"queueRevision"] isKindOfClass:NSString.class]?old[@"queueRevision"]:@"";
    NSString *newRevision=[fresh[@"queueRevision"] isKindOfClass:NSString.class]?fresh[@"queueRevision"]:@"";
    if(oldRevision.length&&![oldRevision isEqual:newRevision])return NO;
    return YES;
}
#if SG_DRIVER
BOOL SGAutoDJDiagnosticSourceMismatchRetryReady(NSDictionary *receipt,NSDictionary *snapshot,
    NSDictionary *plan,double now,BOOL retryAlreadyUsed) {
    return SGAutoplaySourceMismatchRetryReady(receipt,snapshot,plan,now,retryAlreadyUsed);
}
#endif
#if SG_DRIVER
#if SG_AUTODJ_TEST
static NSString *sg_nativePlanArchiveTestDirectory;
void SGAutoDJSetNativePlanArchiveDirectoryForTesting(NSString *directory) {
    sg_nativePlanArchiveTestDirectory=[directory copy];
}
#endif
static dispatch_queue_t SGNativePlanArchiveQueue(void) {
    static dispatch_queue_t queue; static dispatch_once_t once;
    dispatch_once(&once, ^{ queue=dispatch_queue_create("dev.vitrine.autodj.native-plan-archive", DISPATCH_QUEUE_SERIAL); });
    return queue;
}
static NSString *SGNativePlanArchiveDirectory(void) {
#if SG_AUTODJ_TEST
    if(sg_nativePlanArchiveTestDirectory.length)return sg_nativePlanArchiveTestDirectory;
#endif
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/spotifyglass-driver/native-plan-archive"];
}
// Called from the planner's utility queue after the exact response has been decoded.
// A two-slot ring keeps the previous and current recommendation pairs across promotion.
// Disk work is always handed to its own serial queue, never the native/audio callback.
static void SGArchiveNativePlanResponse(NSData *wire,NSDictionary *occurrence,NSString *requestKind,
    NSString *rejectionReason,NSDictionary *candidateAudit,NSDictionary *responseTiming) {
    if(![wire isKindOfClass:NSData.class]||wire.length>4*1024*1024||
       ![occurrence isKindOfClass:NSDictionary.class]||
       ![requestKind isKindOfClass:NSString.class]||
       ![@[@"production-planner",@"read-only-entry-preview",@"read-only-local-echo-analysis"] containsObject:requestKind])return;
    NSData *bytes=[wire copy];NSDictionary *pair=[occurrence copy];NSString *kind=[requestKind copy];NSString *reason=[rejectionReason copy];
    NSDictionary *audit=[candidateAudit isKindOfClass:NSDictionary.class]?[candidateAudit copy]:nil;
    NSDictionary *timing=[responseTiming isKindOfClass:NSDictionary.class]?[responseTiming copy]:nil;
    dispatch_async(SGNativePlanArchiveQueue(), ^{
        NSString *directory=SGNativePlanArchiveDirectory();NSFileManager *fm=NSFileManager.defaultManager;
        NSError *error=nil;if(![fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:&error])return;
        NSString *indexPath=[directory stringByAppendingPathComponent:@"index.json"];
        NSDictionary *old=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:indexPath]?:NSData.data options:NSJSONReadingMutableContainers error:NULL];
        NSUInteger sequence=[old[@"nextSequence"] unsignedIntegerValue];NSUInteger slot=sequence%2;
        unsigned char digest[CC_SHA256_DIGEST_LENGTH];CC_SHA256(bytes.bytes,(CC_LONG)bytes.length,digest);
        NSMutableString *sha=[NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH*2];
        for(NSUInteger i=0;i<CC_SHA256_DIGEST_LENGTH;++i)[sha appendFormat:@"%02x",digest[i]];
        NSString *rawName=[NSString stringWithFormat:@"pair-%lu.pb",(unsigned long)slot];
        if(![bytes writeToFile:[directory stringByAppendingPathComponent:rawName] options:NSDataWritingAtomic error:&error])return;
        NSMutableArray *records=[NSMutableArray array];
        for(id value in [old[@"records"] isKindOfClass:NSArray.class]?old[@"records"]:@[]){
            if(![value isKindOfClass:NSDictionary.class])continue;
            NSDictionary *existing=value;
            if([existing[@"slot"] unsignedIntegerValue]<2&&[existing[@"slot"] unsignedIntegerValue]!=slot)
                [records addObject:existing];
        }
        NSMutableDictionary *record=[@{@"sequence":@(sequence),@"slot":@(slot),@"rawFile":rawName,
            @"requestKind":kind,
            @"responseBytes":@(bytes.length),@"responseSHA256":sha,@"pairOccurrence":pair} mutableCopy];
        record[@"rejectionReason"]=reason.length?reason:NSNull.null;
        if(audit&&audit.count<=32){NSMutableDictionary *boundAudit=[audit mutableCopy];
            boundAudit[@"pairOccurrence"]=pair;if(timing)boundAudit[@"responseTiming"]=timing;
            record[@"candidateAudit"]=[boundAudit copy];}
        if(timing&&timing.count<=16)record[@"responseTiming"]=timing;
        [records addObject:[record copy]];
        [records sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){
            return [a[@"sequence"] compare:b[@"sequence"]];
        }];
        while(records.count>2)[records removeObjectAtIndex:0];
        NSDictionary *index=@{@"version":@2,@"nextSequence":@(sequence+1),@"records":[records copy]};
        NSData *json=[NSJSONSerialization dataWithJSONObject:index options:NSJSONWritingSortedKeys error:&error];
        if(json)[json writeToFile:indexPath options:NSDataWritingAtomic error:NULL];
    });
}
static NSDictionary *SGDiagnosticRecipeConfiguration(NSDictionary *s){
    BOOL enabled=[s[@"diagnosticRecipeSelectorEnabled"]isEqual:@YES];
    id hash=s[@"diagnosticRecipeSelectorSHA256"];
    return @{@"enabled":@(enabled),@"sha256":enabled&&[hash isKindOfClass:NSString.class]?[hash lowercaseString]:NSNull.null,
        @"expectedResponseSHA256":enabled?(s[@"diagnosticExpectedNativeResponseSHA256"]?:NSNull.null):NSNull.null,
        @"audition":SGText(s[@"diagnosticStyleAudition"])};
}
static NSDictionary *SGDiagnosticPairQueueEvidence(NSDictionary *queue,NSDictionary *plan,double now){
    NSMutableDictionary *binding=[plan[@"pairOccurrence"]mutableCopy];
    if(plan[@"recipeSHA256"])binding[@"recipeSHA256"]=plan[@"recipeSHA256"];
    NSMutableDictionary *evidence=[SGAutoDJOrderedPairRecipeEvidence(queue,binding,now)mutableCopy];
    if([evidence[@"available"]isEqual:@YES]){
        evidence[@"pairOccurrence"]=[binding copy];evidence[@"observedAt"]=@(now);
        evidence[@"historicalObservation"]=@YES;evidence[@"audioRenderVerified"]=@NO;
    }
    return [evidence copy];
}
// The native-reverb-over-base audition has a dedicated held-Core submitter.
// Do not let this diagnostic style fall through to the ordinary queue/context
// publisher, which applies the selected recipe without the exact-base merger.
#if SG_DRIVER
BOOL SGAutoDJDiagnosticNativeReverbAuditionRouteAllowed(NSDictionary *plan,NSDictionary *snapshot,
    BOOL hasAutoplaySubmitter,double now) {
    if([plan[@"diagnosticDiscoveryOnly"] isEqual:@YES] ||
       ![plan[@"styleAudition"] isEqual:@"native-reverb-over-base"] ||
       ![plan[@"auditionOnly"] isEqual:@YES] || !hasAutoplaySubmitter ||
       ![SGText(snapshot[@"contextURI"]) hasPrefix:@"spotify:track:"])return NO;
    NSDictionary *w=[snapshot[@"orderedQueueWitness"] isKindOfClass:NSDictionary.class]?
        snapshot[@"orderedQueueWitness"]:nil;
    NSDictionary *next=SGFreshOrderedNextRow(snapshot,now);
    return [w[@"currentProvider"] isEqual:@"autoplay"] &&
        [next[@"provider"] isEqual:@"autoplay"];
}
#endif
static BOOL SGDiagnosticRecipeHashValid(id value) {
    if (![value isKindOfClass:NSString.class] || [value length] != 64) return NO;
    NSCharacterSet *hex=[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"];
    return [value rangeOfCharacterFromSet:hex.invertedSet].location==NSNotFound;
}
static NSString *SGDiagnosticNativeResponseSHA256(NSData *response) {
    if(![response isKindOfClass:NSData.class]||!response.length)return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];CC_SHA256(response.bytes,(CC_LONG)response.length,digest);
    NSMutableString *hex=[NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH*2];
    for(NSUInteger i=0;i<CC_SHA256_DIGEST_LENGTH;++i)[hex appendFormat:@"%02x",digest[i]];
    return hex;
}
static NSDictionary *SGDiagnosticContextTrackRecipeEvidence(NSDictionary *occurrence,NSString *recipe,
    NSString *expectedRecipeSHA256,NSData *requestPayload) {
    if(![occurrence isKindOfClass:NSDictionary.class]||![recipe isKindOfClass:NSString.class]||
       !recipe.length||recipe.length>8192||![requestPayload isKindOfClass:NSData.class]||
       !requestPayload.length||requestPayload.length>32768||
       !SGDiagnosticRecipeHashValid(expectedRecipeSHA256))return nil;
    for(NSString *key in @[@"sessionID",@"contextURI",@"playbackID",@"outgoingURI",@"outgoingUID",@"incomingURI",@"incomingUID"])
        if(![occurrence[key] isKindOfClass:NSString.class]||![occurrence[key] length])return nil;
    NSData *recipeBytes=[[NSData alloc]initWithBase64EncodedString:recipe options:0];
    if(!recipeBytes.length||recipeBytes.length>3072||
       ![[recipeBytes base64EncodedStringWithOptions:0] isEqual:recipe]||
       ![[SGDiagnosticNativeResponseSHA256(recipeBytes) lowercaseString] isEqual:[expectedRecipeSHA256 lowercaseString]])return nil;
    return @{@"classification":@"context-track-update-recipe-request",
        @"writerKind":@"context-track-update",@"writerBoundary":@"context-track-update-transport-submission",
        @"occurrence":[occurrence copy],@"recipeBase64":[recipe copy],
        @"recipeByteCount":@(recipeBytes.length),@"recipeSHA256":[expectedRecipeSHA256 lowercaseString],
        @"requestPayloadBase64":[requestPayload base64EncodedStringWithOptions:0],
        @"requestPayloadByteCount":@(requestPayload.length),
        @"requestPayloadSHA256":SGDiagnosticNativeResponseSHA256(requestPayload),
        @"requestTransportSubmitted":@NO,@"serverAcknowledged":@NO,
        @"nativeConsumptionVerified":@NO};
}
static NSDictionary *SGDiagnosticPinnedStreamingPlan(NSData *response,NSString *outURI,NSString *inURI,
    double outDuration,double inDuration,double position,double blend,uint64_t seed,double earliest,
    NSString *style,NSString *recipeSHA256,NSString **error) {
    if([style isEqual:@"phrase-aligned-eq"])
        return SGAutoDJStreamingPhraseAlignedEQAuditionPlanMatchingRecipeSHA256(response,outURI,inURI,
            outDuration,inDuration,position,blend,seed,earliest,recipeSHA256,error);
    if([style isEqual:@"native-reverb-over-base"])
        return SGAutoDJStreamingStyleAuditionPlanMatchingRecipeSHA256(response,outURI,inURI,
            outDuration,inDuration,position,blend,seed,style,recipeSHA256,error);
    return SGAutoDJStreamingDJPlanMatchingRecipeSHA256(response,outURI,inURI,outDuration,inDuration,
        position,blend,seed,earliest,recipeSHA256,error);
}
static NSDictionary *SGDiagnosticRecipeBinding(NSDictionary *s, NSString *outURI, NSString *outUID,
    NSString *inURI, NSString *inUID, NSString *durationToken, NSString *requestedHash) {
    return @{ @"sessionID":SGText(s[@"sessionID"]), @"contextURI":SGText(s[@"contextURI"]),
        @"playbackID":SGText(s[@"playbackID"]), @"controlRevision":s[@"controlRevision"]?:@0,
        @"outgoingURI":SGText(outURI), @"outgoingUID":SGText(outUID),
        @"incomingURI":SGText(inURI), @"incomingUID":SGText(inUID),
        @"sourceDurationToken":durationToken?:NSNull.null,
        @"requestedRecipeSHA256":requestedHash?:NSNull.null };
}
#endif

// New context paths and observed autoplay segments require the strict ordered
// pair proof. Preserve the existing album path and legacy diagnostic contracts.
static BOOL SGEntryRequiresOrderedProof(NSDictionary *s) {
    if (![s isKindOfClass:NSDictionary.class]) return NO;
    NSDictionary *metadata = [s[@"nextMetadata"] isKindOfClass:NSDictionary.class] ? s[@"nextMetadata"] : nil;
    NSDictionary *queue = [s[@"orderedQueueWitness"] isKindOfClass:NSDictionary.class] ? s[@"orderedQueueWitness"] : nil;
    NSArray *tracks = [queue[@"nextTracks"] isKindOfClass:NSArray.class] ? queue[@"nextTracks"] : nil;
    NSDictionary *next = [tracks.firstObject isKindOfClass:NSDictionary.class] ? tracks.firstObject : nil;
    SGAutoDJContextKind k=SGAutoDJContextKindForURI(s[@"contextURI"]);
    return k==SGAutoDJContextTrack || SGAutoDJContextNeedsOrderedCatalogueRows(k) ||
        ([s[@"currentPairOnly"] isEqual:@YES] && SGAutoDJContextIsCatalogue(k)) ||
        [metadata[@"autoplay.is_autoplay"] isEqual:@"true"] ||
        [next[@"provider"] isEqual:@"autoplay"] ||
        [queue[@"currentProvider"]isEqual:@"autoplay"] ||
        [queue[@"currentProvider"]isEqual:@"queue"] ||
        [s[@"entryRequiresOrderedProof"]isEqual:@YES];
}

#if SG_DRIVER
static NSDictionary *SGCaptureInheritedReplayWire(NSString *prefix, NSData *wire);
#endif

@interface SGAutoDJStreamingRuntime (InheritedQueueReplay)
- (void)recordInheritedQueueReplayState:(NSString *)state evidence:(NSDictionary *)evidence;
- (BOOL)inheritedReplayScopeAllowed:(NSDictionary *)snapshot;
- (BOOL)beginInheritedQueueReplay:(NSDictionary *)snapshot now:(double)now;
- (void)readbackInheritedQueueReplayAfterAckAt:(double)ackAt generation:(NSUInteger)generation;
@end
@interface SGAutoDJStreamingRuntime (LiveOutgoingEcho)
- (void)stageLiveOutgoingEchoForPlan:(NSDictionary *)plan analyzedSnapshot:(NSDictionary *)analyzedSnapshot;
- (void)updateLiveOutgoingEchoForSnapshot:(NSDictionary *)snapshot now:(double)now;
#if SG_DRIVER
- (void)stageLiveMixBusFilterForPlan:(NSDictionary *)plan analyzedSnapshot:(NSDictionary *)snapshot;
- (void)updateLiveMixBusFilterForSnapshot:(NSDictionary *)snapshot now:(double)now;
#endif
- (void)cancelLiveEchoAnalysis:(NSString *)reason;
- (void)scheduleLiveEchoReadRetryForPair:(NSArray *)pair occurrence:(NSDictionary *)occurrence
    failureCheck:(NSDictionary *)failureCheck;
@end
// Evaluate the same response at most twice. The callback on main remains the sole publication boundary.
static void SGRankMusicalEvidence(dispatch_block_t (^rank)(void), BOOL (^needsAnotherPass)(void)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        dispatch_block_t publish=rank();
        dispatch_async(dispatch_get_main_queue(), ^{
            if (needsAnotherPass && needsAnotherPass()) SGRankMusicalEvidence(rank,nil);
            else publish();
        });
    });
}
@implementation SGAutoDJStreamingRuntime {
    NSDictionary *_preparedBadge;
    NSDictionary *_renderSourceWindow; // main-thread observation, immutable during ranking
    SGDJSourceClock _sourceClock; // one playback occurrence plus its confirmed successor
    // Only the last immutable transition menu, never a player/source pointer.
    NSData *_styleMenu;
    NSDictionary *_styleOccurrence;
    NSUInteger _styleSerial;
    NSArray *_musicalEvidencePair;
    NSMutableSet<NSArray *> *_musicalEvidenceSources;
    NSUInteger _musicalRevision;
    NSArray *_historyGatePair;
    unsigned _historyObservedFields;
    NSMutableSet<NSString *> *_historyGateReasons;
    NSArray *_lastCleanupGate;
#if SG_DRIVER
    NSDictionary *_diagnosticRecipeQueue,*_diagnosticRecipeComparison;
    NSDictionary *_diagnosticCurrentRecipeEvidence,*_diagnosticFutureRecipeEvidence;
    NSDictionary *_diagnosticPublishedRecipeEvidence;
    NSDictionary *_liveMixBusFilterPending,*_liveMixBusFilterBinding,*_liveMixBusFilterAttemptedOccurrence;
    BOOL _geometryTrialSpent;
#endif
    NSDictionary *_mixingPresentation, *_mixingStatus;
    NSArray *_entryBinding, *_entryAttempt;
    NSDictionary *_entryPlan;
    NSString *_entryReason, *_entryQueueRevision, *_entrySourceToken;
    NSUInteger _entryGeneration;
    BOOL _entryPending;
    double _entryStartedAt, _entryDeadline;
    id<SGAutoDJNativeLifetime> _entryLifetime;
    NSDictionary *(^_snapshot)(void);
    double (^_clock)(void);
    void (^_event)(NSString *);
    __weak id<SGAutoDJNativeTransport> _transport;
    id<SGAutoDJNativeLifetime> _lifetime;
    NSArray *_pair, *_ownedOccurrence, *_suppressedPair;
    NSDictionary *_plan, *_priorValues, *_restoreValues, *_publicationValues;
    SGAutoDJModeLease *_modes;
    SGAutoDJRecipeLease *_recipes;
    NSDictionary *_recipeCleanupOperation;
    NSNumber *_outgoingRecipeToken, *_currentRestoreRecipeToken;
    BOOL _recipeCleanupAcknowledged;
    NSDictionary *_modeOperation;
    NSArray *_menuWindowPair;
    double _menuWindowEnd;
    NSDictionary *_portableIncomingAck;
    NSNumber *_outgoingModeToken, *_modeRestoreAckEpoch;
    BOOL _modeAcknowledged;
    NSString *_metadataToken, *_metadataKind;
    NSDictionary *_metadataRestorationBinding;
    id _metadataRestorationLease;
    NSDictionary *(^_prepareMetadata)(NSDictionary *, NSString *, NSString *, NSDictionary *, NSString **);
    void (^_cancelMetadata)(NSString *), (^_completeMetadata)(NSString *), (^_acknowledgeMetadata)(NSString *);
    BOOL (^_completeRestoredMetadataScope)(NSString *,NSDictionary *);
    SGAutoDJCurrentRefreshSubmitter _currentRecipeRefreshSubmitter;
    SGAutoDJCurrentRefreshSubmitter _autoplayRecipeSubmitter;
    SGAutoDJCurrentRefreshSubmitter _manualQueueOutgoingSubmitter;
    NSDictionary *_autoplayNativeReceipt,*_autoplayPreAdmissionOccurrence,*_catalogueIncomingFade;
    NSUInteger _autoplayPreAdmissionRetries;
    BOOL _autoplayFreshEvidenceRetryUsed;
    NSDictionary *_liveOutgoingEchoBinding,*_liveOutgoingEchoAttemptedOccurrence;
    NSDictionary *_liveEchoPendingPresentationPlan;
    NSDictionary *_liveEchoAnalysisStatus;
    NSDictionary *_liveEchoTimingStatus;
    NSDictionary *_liveEchoCachedFallbackPlan;
    NSArray *_liveEchoCachedPairKey;
    double _liveEchoCachedOutgoingSeconds,_liveEchoCachedIncomingSeconds,_liveEchoCachedExpiresAt;
    NSArray *_liveEchoPresentationClockOccurrence;
    NSString *_liveEchoPresentationClockReason;
    BOOL _liveEchoPresentationClockValid;
    NSUInteger _liveEchoPresentationClockSamples;
    double _liveEchoPresentationClockLastPosition,_liveEchoPresentationClockLastAt;
    double _liveEchoPresentationClockLastDuration,_liveEchoPresentationClockLastSpeed;
    NSArray *_liveEchoAnalysisPair;
    NSString *_liveEchoAnalysisAttemptKey,*_liveEchoAnalysisSourceToken,*_liveEchoAnalysisQueueRevision;
    NSArray *_liveEchoAnalysisRetryPair;
    NSUInteger _liveEchoAnalysisRetryCount;
    double _liveEchoAnalysisRetryAfter;
    NSUInteger _liveEchoAnalysisGeneration;
    BOOL _liveEchoAnalysisPending;
    double _liveEchoAnalysisDeadline,_liveEchoAnalysisOutgoingSeconds,_liveEchoAnalysisIncomingSeconds;
    id<SGAutoDJNativeLifetime> _liveEchoAnalysisLifetime;
    NSArray *_firstRefreshBinding,*_firstRefreshScope;
    NSArray *_diagnosticConsumedModeBinding;
    NSDictionary *_firstRefreshResult,*_firstRefreshReceipt,*_firstRefreshCleanupResult,*_firstRefreshCleanupAttemptEvidence;
    NSArray *_inheritedManualModeHoldPair;
    NSDictionary *_inheritedManualModeHoldProof;
    NSDictionary *_typedControlCleanupStage,*_typedControlCleanupAuthorization;
    NSArray *_lastObservedQueueOccurrence,*_lastObservedQueueNextIdentity;
    NSString *_lastObservedQueueRevision;
    NSNumber *_lastObservedQueueControlRevision;
    NSDictionary *_lastObservedOwnedQueueHead,*_observedRemovedQueueHead;
    NSDictionary *_queueEditModeHead;
    double _queueEditVerifyUntil;
#if SG_DRIVER
    NSDictionary *_queueEditDrainEvidence;
#endif
    NSDictionary *_firstRefreshEvidence;
    NSString *_firstRefreshState,*_firstRefreshOwnedRecipe,*_firstRefreshCleanupBlockedReason;
    id _firstRefreshPriorRecipe;
    NSUInteger _firstRefreshGeneration;
    double _firstPairDeadline,_firstRefreshDeadline,_firstPairReleaseDeadline,_firstRefreshUnknownAt,_firstRefreshCleanupRetryAt;
    BOOL _firstRefreshPending,_firstRefreshUnknown,_firstRefreshCleanupDebt,_firstRefreshCleanupPending,_firstRefreshCleanupUnknown;
    BOOL _firstPairStaging,_firstPairModeReleasePending,_firstPairStageFailed,_firstPairIncomingWasAuto;
#if SG_DRIVER
    BOOL _diagnosticConsumedModeAttempted;
    BOOL _diagnosticInheritedQueueModeRequested,_diagnosticInheritedQueueModeAdmitted,_diagnosticInheritedQueueModeBlocked;
    NSArray *_diagnosticInheritedQueueModeRequestPair,*_diagnosticInheritedQueueModePair;
    NSDictionary *_diagnosticInheritedQueueModeIdentity;
#endif
    BOOL _diagnosticInheritedQueueReplayRequested,_diagnosticInheritedQueueReplayAttempted,_diagnosticInheritedQueueReplayPending;
    NSArray *_diagnosticInheritedQueueReplayPair;
    NSDictionary *_diagnosticInheritedQueueReplayTarget;
    NSData *_diagnosticInheritedQueueReplayBeforeWire;
    NSDictionary *_diagnosticInheritedQueueReplayBeforeWireEvidence;
    NSString *_diagnosticInheritedQueueReplayRevision,*_diagnosticInheritedQueueReplayState;
    NSUInteger _diagnosticInheritedQueueReplayGeneration;
    double _diagnosticInheritedQueueReplayReceivedAt;
    NSNumber *_diagnosticInheritedQueueReplayBeforeAcceptedGeneration;
    NSString *_ownedRecipe, *_phase, *_detail;
    NSUInteger _generation, _requestID, _requests, _commits, _timeouts, _cancellations;
    BOOL _pending, _responseReceived, _acknowledged, _observed, _restoring, _stagedWaitingIncoming;
    BOOL _ownedObserved, _restoreNeeded, _restoreAcknowledged, _ownedModeConsumed;
    BOOL _finalReadRequested, _stagedRebindAttempted, _stagedRebindPending, _suppressedForInsufficientLead;
    NSUInteger _outgoingAckGeneration, _stagedPostAckEmptyReads, _stagedLastEmptyGen;
    double _suppressedLeadCutoff;
    NSDictionary *_lastOwnershipMismatch;
    NSDictionary *_lastNativeDeadline;
    NSDictionary *_publicationWaitingForQueue;
    NSArray *_queueChangePair;
    NSString *_queueChangeRevision;
    NSDictionary *_queueChangeCurrentMap,*_queueChangeNextMap;
    BOOL _queueChangePending;
    BOOL _firstPairDeadlineSourceBound;
    BOOL _firstPairDeadlineBoundsSeen;
    BOOL _preservingTypedControlCleanupAuthorization;
    NSArray *_pendingPromotionPair;
    BOOL _fetching, _mixabilityReady, _mixabilityStopped;
    NSUInteger _fetchAttempts;
    double _deadline, _retryAt, _stagedCutoff;
    NSMutableDictionary<NSData *, NSDictionary *> *_aheadCandidates;
    NSArray *_aheadScope;
    NSArray *_clubChecked, *_clubUserQueue, *_clubUncertainQueue;
    NSString *_clubDeferredUID, *_clubStatus;
    NSDictionary *_clubInFlight, *_clubProposal;
    id<SGAutoDJNativeLifetime> _clubLifetime;
    NSObject *_clubTicket;
    NSData *_clubEchoWire;
    double _clubDeadline, _clubPollAt;
    unsigned _clubReads;
    SGAutoDJFuturePair *_futurePair;
    NSData *(^_futureDurationRequest)(NSArray<NSString *> *);
    NSDictionary *_futureAction, *_futureWrite, *_futureCleanup, *_futurePlan;
    NSArray *_futureOriginalScope;
    NSNumber *_futureModeToken, *_futureRecipeToken;
    NSDictionary *_futureSourceQueue,*_futureManualRecipeIdentity,*_futureManualRecipeProof;
    NSMutableDictionary<NSArray *,NSDictionary *> *_futureManualRecipeOwnership;
    // Immutable raw witness from immediately before the SetQueue mutation.
    // Poll replies must never replace the echo-comparison baseline.
    NSDictionary *_futureMutationBaselineQueue;
#if SG_DRIVER
    NSNumber *_futureRecipeEchoCaptureRequest;
#endif
    NSDictionary *_futureManualPriorQueueWitness,*_futureManualPriorSnapshot,*_futureManualPriorAdmission;
    NSDictionary *_futureManualLastOutgoingSnapshot,*_futureManualPromotionSnapshot,*_futureManualRecipeEcho;
    NSDictionary *_futureManualCurrentProof;
    NSArray *_futureManualPriorPair;
    NSNumber *_futureManualPriorGeneration;
    double _futureManualPriorAdmissionAt,_futureManualLastOutgoingAt,_futureManualPromotionAt;
    NSString *_futureManualRecipeExpected;
    BOOL _futureExclusive, _futureCleaning, _futureCleanupAck;
    NSUInteger _futureQueueEpoch,_futureRestoreAckEpoch;
    double _futurePollAt,_futureEvidenceAt;
    NSArray *_futureEvidenceScope;
    NSString *_futureLeaseSID,*_futureLeaseContext;
    id _futureOriginalControl,_futureOriginalBlend;
    SGAutoDJPairClaims *_autoClaims;
    BOOL _autoActive,_autoPending,_autoCancelling,_autoFault,_autoDraining;
    NSDictionary *_autoDrainDebt;
    NSMutableDictionary<NSArray *, NSDictionary *> *_autoCleanupAttempts;
    NSArray *_autoScope,*_autoOrphans,*_autoQueueScope;
    NSArray *_autoDrainRecommendationScope;
    NSDictionary *_autoCurrent,*_autoQueue,*_autoCandidateSelection,*_autoFailedSelection;
    SGAutoDJEntryConstraint *_autoEntryConstraint;
    NSString *_autoCandidateID,*_autoDetail;
    double _autoQueueAt,_autoRetryAt;
}

- (instancetype)initWithSnapshot:(NSDictionary *(^)(void))snapshot clock:(double (^)(void))clock
                            event:(void (^)(NSString *))event {
    if ((self = [super init])) {
        _snapshot = [snapshot copy]; _clock = [clock copy]; _event = [event copy];
        _modes = [SGAutoDJModeLease new]; _recipes=[SGAutoDJRecipeLease new];
        _phase = @"waiting"; _detail = @"Waiting for Spotify playback";
        _firstRefreshState = @"waiting-first-pair";
    }
    return self;
}

- (void)markFirstRefreshUnknownAt:(double)now reason:(NSString *)reason {
    _firstRefreshPending=NO;_firstRefreshUnknown=YES;_firstRefreshUnknownAt=now;
    _firstRefreshCleanupDebt=YES;_firstRefreshCleanupUnknown=YES;
    _firstRefreshCleanupBlockedReason=@"native-cleanup-outcome-unknown";
    _firstRefreshState=@"acceptance-unknown";
    _firstRefreshResult=@{@"acceptanceUnknown":@YES,@"retryAllowed":@NO,@"reason":reason};
}
- (void)setCurrentRecipeRefreshSubmitter:(SGAutoDJCurrentRefreshSubmitter)submitter {
    NSAssert(NSThread.isMainThread,@"Main only");
    if(_firstRefreshPending){
        // The native call may already have been admitted. Preserve an explicit
        // unknown state and never retry under a replacement adapter.
        [self markFirstRefreshUnknownAt:_clock() reason:@"refresh-adapter-changed-after-admission"];
    }
    if(_firstRefreshCleanupPending){_firstRefreshCleanupUnknown=YES;
        _firstRefreshCleanupBlockedReason=@"native-cleanup-outcome-unknown";}
    _currentRecipeRefreshSubmitter=[submitter copy];
}
- (void)setAutoplayRecipeSubmitter:(SGAutoDJCurrentRefreshSubmitter)submitter {
    NSAssert(NSThread.isMainThread,@"Main only");
    _autoplayRecipeSubmitter=[submitter copy];
}
#if SG_DRIVER
- (void)recordFirstRefreshMapEvidence:(NSString *)stage snapshot:(NSDictionary *)s now:(double)now map:(NSDictionary *)map {
    if(![stage isKindOfClass:NSString.class]||stage.length>32)return;
    NSDictionary *queue=[s[@"orderedQueueWitness"] isKindOfClass:NSDictionary.class]?s[@"orderedQueueWitness"]:@{};
    id received=queue[@"receivedAt"];
    NSMutableDictionary *item=[@{@"uptime":@(isfinite(now)?now:0),@"orderedMapFresh":@(map!=nil),
        @"orderedGeneration":queue[@"acceptedGeneration"]?:@0,@"orderedReceivedAt":received?:@0,
        @"orderedAgeSeconds":[received isKindOfClass:NSNumber.class]&&isfinite(now)?@(now-[received doubleValue]):@(-1),
        @"modePresent":@(map[SGModeKey]!=nil),@"recipePresent":@(map[SGRecipeKey]!=nil),
        @"recipeMatchesOwned":@(_ownedRecipe.length&&[map[SGRecipeKey] isEqual:_ownedRecipe]),
        @"noncePresent":@(map[SGTransactionKey]!=nil)} mutableCopy];
    NSMutableDictionary *identity=[NSMutableDictionary dictionary];
    for(NSString *key in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"nextURI",@"nextUID"]){
        id value=s[key];if([value isKindOfClass:NSString.class]&&[value length]>0&&[value length]<=1024)identity[key]=[value copy];
    }
    NSNumber *control=SGCanonicalEpoch(s,@"controlRevision");if(control)identity[@"controlRevision"]=control;
    item[@"identity"]=identity;
    if([map[SGModeKey] isKindOfClass:NSString.class])item[@"modeValue"]=map[SGModeKey];
    item[@"ownedObserved"]=@(_ownedObserved);
    item[@"acknowledged"]=@(_acknowledged);
    NSDictionary *readStatus=[s[@"orderedQueueReadStatus"] isKindOfClass:NSDictionary.class]?
        s[@"orderedQueueReadStatus"]:@{};
    NSMutableDictionary *boundedRead=[NSMutableDictionary dictionary];
    for(NSString *key in @[@"pending",@"fresh",@"generation",@"acceptedGeneration",@"requests",
                           @"timeouts",@"rejections",@"cancellations",@"reason",@"retryAt",@"attempts"])
        if(readStatus[key])boundedRead[key]=readStatus[key];
    if([stage isEqual:@"post-ack-ordered-read"]){
        NSArray *pairIdentity=@[SGText(s[@"sessionID"]),SGText(s[@"contextURI"]),SGText(s[@"playbackID"]),
            SGText(s[@"uri"]),SGText(s[@"uid"]),SGCanonicalEpoch(s,@"controlRevision")?:NSNull.null,
            SGText(s[@"nextURI"]),SGText(s[@"nextUID"])];
        NSDictionary *ack=[_firstRefreshEvidence[@"publish-ack-snapshot"] isKindOfClass:NSDictionary.class]?
            _firstRefreshEvidence[@"publish-ack-snapshot"]:@{};
        double ackAt=[ack[@"uptime"] doubleValue];NSDictionary *matched=nil;
        NSArray *attempts=[readStatus[@"attempts"] isKindOfClass:NSArray.class]?readStatus[@"attempts"]:@[];
        for(NSDictionary *attempt in attempts.reverseObjectEnumerator){
            if(![attempt isKindOfClass:NSDictionary.class]||![attempt[@"pairIdentity"] isEqual:pairIdentity])continue;
            double started=[attempt[@"startedAt"] doubleValue];if(!isfinite(started)||started+1e-6<ackAt)continue;
            matched=attempt;break;
        }
        NSString *outcome=@"no-request";
        if(matched){
            NSString *readOutcome=[matched[@"outcome"] isKindOfClass:NSString.class]?matched[@"outcome"]:@"unknown";
            if([readOutcome isEqual:@"not-admitted"])outcome=@"not-admitted";
            else if([readOutcome isEqual:@"pending"])outcome=@"pending";
            else if([readOutcome isEqual:@"cancelled"])outcome=@"cancelled";
            else if([readOutcome isEqual:@"timeout"])outcome=@"timeout";
            else if([readOutcome isEqual:@"rejected"])outcome=@"rejected";
            else if([readOutcome isEqual:@"accepted"]){
                BOOL exactRows=[matched[@"currentURI"] isEqual:s[@"uri"]]&&[matched[@"currentUID"] isEqual:s[@"uid"]]&&
                    [matched[@"nextURI"] isEqual:s[@"nextURI"]]&&[matched[@"nextUID"] isEqual:s[@"nextUID"]]&&
                    [matched[@"firstNextComplete"] isEqual:@YES];
                if(!exactRows)outcome=@"accepted-different-row";
                else if(![matched[@"currentRecipePresent"] isEqual:@YES])outcome=@"fresh-row-without-recipe";
                else if(map&&[map[SGRecipeKey] isEqual:_ownedRecipe])outcome=@"fresh-exact-recipe-echo";
                else if(map)outcome=@"fresh-row-recipe-mismatch";
                else outcome=@"fresh-row-has-recipe-map-unavailable";
            }else outcome=readOutcome;
        }
        NSMutableDictionary *attemptEvidence=[NSMutableDictionary dictionaryWithDictionary:@{@"outcome":outcome,
            @"pairIdentityMatched":@(matched!=nil),@"ackUptime":@(isfinite(ackAt)?ackAt:0)}];
        if(matched)for(NSString *key in @[@"token",@"queueGeneration",@"startedAt",@"finishedAt",@"acceptedGeneration",@"reason",@"currentRecipePresent"])
            if(matched[key])attemptEvidence[key]=matched[key];
        item[@"firstPairReadAttempt"]=[attemptEvidence copy];
    }
    item[@"orderedRead"]=boundedRead;
    NSMutableDictionary *all=[_firstRefreshEvidence mutableCopy]?:[NSMutableDictionary dictionary];
    if(all.count>=5&&!all[stage])[all removeObjectForKey:all.allKeys.firstObject];
    all[stage]=[item copy];_firstRefreshEvidence=[all copy];
}
#endif
- (NSDictionary *)currentRecipeRefreshCandidateWithError:(NSString **)error {
    NSAssert(NSThread.isMainThread,@"Main only");if(error)*error=nil;
    NSDictionary *s=_snapshot();double now=_clock();
    NSDictionary *bounds=SGVerifiedNativeSourceBounds(s,now),*queue=s[@"orderedQueueWitness"];
    NSDictionary *current=SGFreshOrderedCurrentMap(s,now);
#if SG_DRIVER
    [self recordFirstRefreshMapEvidence:@"runtime-candidate" snapshot:s now:now map:current];
#endif
    NSArray *rows=[queue[@"nextTracks"] isKindOfClass:NSArray.class]?queue[@"nextTracks"]:@[];
    NSDictionary *first=rows.count&&[rows[0]isKindOfClass:NSDictionary.class]?rows[0]:nil;
    NSDictionary *inheritedManualRow=SGFreshInheritedQueueNextRow(s,now);
    BOOL inheritedManualCandidate=inheritedManualRow&&[inheritedManualRow isEqual:first];
    NSDictionary *incoming=SGCurrentRefreshWholeMap(first[@"metadata"]);
    BOOL incomingAlreadyAuto=SGIncomingAlreadyAuto(first,s,now);
    NSNumber *generation=queue[@"acceptedGeneration"],*received=queue[@"receivedAt"];
    NSArray *queueBound=@[s[@"sessionID"]?:NSNull.null,s[@"contextURI"]?:NSNull.null,
        s[@"playbackID"]?:NSNull.null,s[@"uri"]?:NSNull.null,s[@"uid"]?:NSNull.null,
        s[@"controlRevision"]?:NSNull.null];
    NSDictionary *plan=_plan;double startA=[plan[@"startAms"]doubleValue]/1000.,startB=[plan[@"startBms"]doubleValue]/1000.;
    double span=[plan[@"durationMs"]doubleValue]/1000.;
    if([plan[@"isBeatmatched"]boolValue])span*=[plan[@"speedB"]doubleValue]/[plan[@"speedA"]doubleValue];
    NSString *recipe=_ownedRecipe;NSData *recipeBytes=[recipe dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
    double expires=fmin(now+.8,fmin([bounds[@"expiresAt"]doubleValue],[received doubleValue]+1));
    BOOL valid=!_firstRefreshCleanupDebt&&!_firstRefreshReceipt&&!_firstRefreshUnknown&&
        isfinite(now)&&bounds&&current&&incoming&&[self automaticWanted:s]&&[self eligible:s]&&[self modeReady:s]&&
        _acknowledged&&_observed&&_ownedObserved&&!_pending&&!_restoring&&!_restoreNeeded&&!_autoFault&&
        [_firstRefreshBinding isEqual:SGPair(s)]&&[_ownedOccurrence isEqual:SGOccurrence(s)]&&
        [_ownedRecipe isEqual:current[SGRecipeKey]]&&!current[SGTransactionKey]&&!incoming[SGTransactionKey]&&
        recipe.length&&recipe.length<=4096&&recipeBytes.length&&[plan[@"recipe"]isEqual:recipe]&&
        [plan[@"sourceDurationToken"]isEqual:bounds[@"token"]]&&isfinite(startA)&&isfinite(startB)&&isfinite(span)&&span>0&&
        startA>=[s[@"position"]doubleValue]+2&&startA+[plan[@"durationMs"]doubleValue]/1000.<=[bounds[@"outgoingSeconds"]doubleValue]&&
        startB+span<=[bounds[@"incomingSeconds"]doubleValue]&&
        [bounds[@"identity"][@"sessionID"]isEqual:s[@"sessionID"]]&&[bounds[@"identity"][@"contextURI"]isEqual:s[@"contextURI"]]&&
        [bounds[@"identity"][@"playbackID"]isEqual:s[@"playbackID"]]&&[bounds[@"identity"][@"uri"]isEqual:s[@"uri"]]&&
        [bounds[@"identity"][@"uid"]isEqual:s[@"uid"]]&&[bounds[@"identity"][@"nextURI"]isEqual:s[@"nextURI"]]&&
        [bounds[@"identity"][@"nextUID"]isEqual:s[@"nextUID"]]&&[bounds[@"identity"][@"controlRevision"]isEqual:s[@"controlRevision"]]&&
        [queue[@"boundIdentity"]isEqual:queueBound]&&[generation isKindOfClass:NSNumber.class]&&generation.unsignedLongLongValue>0&&
        [received isKindOfClass:NSNumber.class]&&isfinite(received.doubleValue)&&received.doubleValue<=now&&now-received.doubleValue<=1&&
        [queue[@"currentURI"]isEqual:s[@"uri"]]&&[queue[@"currentUID"]isEqual:s[@"uid"]]&&
        [first[@"initialSegment"]isEqual:@YES]&&([first[@"complete"]isEqual:@YES]||inheritedManualCandidate||[SGFreshOrderedNextRow(s,now) isEqual:first])&&
        [first[@"uri"]isEqual:s[@"nextURI"]]&&[first[@"uid"]isEqual:s[@"nextUID"]]&&
        (([first[@"canonicalMode"]isEqual:@"absent"]&&!incoming[SGModeKey])||incomingAlreadyAuto)&&
        !incoming[SGTransactionKey]&&isfinite(expires)&&expires>now;
    if(!valid){if(error)*error=@"First A/B refresh needs an observed owned recipe, exact fresh source bounds and the actual canonical first B row";return nil;}
    NSMutableDictionary *candidate=[@{@"enabled":@YES,@"restoration":@NO,@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],
        @"playbackID":s[@"playbackID"],@"uri":s[@"uri"],@"uid":s[@"uid"],@"nextURI":s[@"nextURI"],@"nextUID":s[@"nextUID"],
        @"controlRevision":s[@"controlRevision"],@"metadata":current,@"nextMetadata":incoming,@"recipe":recipe,
        @"recipeUTF8":recipeBytes,@"sourceBounds":bounds,@"orderedQueueWitness":queue,@"plan":plan,
        @"capturedAt":@(now),@"admissionExpiresAt":@(expires),@"canonicalIncomingQueueGeneration":generation,
        @"canonicalIncomingQueueReceivedAt":received} mutableCopy];
    if(incomingAlreadyAuto){
        candidate[@"incomingModeAlreadyAuto"]=@YES;
        if ([first[@"provider"] isEqual:@"queue"]) candidate[@"manualIncomingAlreadyAuto"]=@YES;
        else if (SGCatalogueIncomingAuto(first,s)) candidate[@"catalogueIncomingAlreadyAuto"]=@YES;
        else if ([SGAutoDJOrderedCurrentPairAdmission(queue,s,now)[@"providerPolicy"] isEqual:@"catalogue-autoplay-next-zero-v1"])
            candidate[@"catalogueRecommendationIncomingAlreadyAuto"]=@YES;
        else {
            candidate[@"manualReturnIncomingAlreadyAuto"]=@YES;
            NSString *seed=SGAutoDJOrderedCurrentPairAdmission(queue,s,now)[@"recommendationSeedTrack"];
            if (seed) candidate[@"recommendationSeedTrack"]=seed;
        }
    }
    if(inheritedManualCandidate)candidate[@"inheritedParentContextProof"]=SGInheritedParentContextProof(s);
    id baseline=_priorValues[SGRecipeKey];
    if([baseline isKindOfClass:NSString.class]&&[baseline length])
        candidate[@"observedBaselineRecipe"]=baseline;
#if SG_DRIVER
    candidate[@"diagnosticInheritedQueueMode"]=@([s[@"diagnosticInheritedQueueMode"]isEqual:@YES]);
    candidate[@"diagnosticInheritedQueueReplay"]=@([s[@"diagnosticInheritedQueueReplay"]isEqual:@YES]);
#endif
    NSDictionary *fresh=_snapshot();double freshNow=_clock();
    NSNumber *freshControl=SGCanonicalEpoch(fresh,@"controlRevision");
    if(![SGPair(fresh)isEqual:SGPair(s)]||![_ownedRecipe isEqual:SGFreshOrderedCurrentMap(fresh,freshNow)[SGRecipeKey]]||
       ![freshControl isEqual:s[@"controlRevision"]]||
       freshNow<now||freshNow>=expires){if(error)*error=@"First A/B candidate changed or expired while copying";return nil;}
#if SG_DRIVER
    // This is an explicitly armed, driver-only experiment for the one observed
    // case where native consumed A's mode while retaining the exact owned
    // recipe. It does not change the ordinary Publish candidate or its guard.
    // The normal receipt callback still owns completion, unknown outcomes, and
    // the receipt-bound B-mode release.
    NSDictionary *freshCurrent=SGFreshOrderedCurrentMap(fresh,freshNow);
    NSArray *binding=SGPair(s);
    BOOL consumedExperiment=[s[@"diagnosticConsumedModeExperiment"] isEqual:@YES]&&
        _ownedModeConsumed&&!_diagnosticConsumedModeAttempted&&
        (!_diagnosticConsumedModeBinding||![_diagnosticConsumedModeBinding isEqual:binding])&&
        _acknowledged&&_observed&&_ownedObserved&&
        [_firstRefreshBinding isEqual:binding]&&[_ownedOccurrence isEqual:SGOccurrence(s)]&&
        freshCurrent&&[freshCurrent isEqual:current]&&!freshCurrent[SGModeKey]&&
        !freshCurrent[SGTransactionKey]&&[freshCurrent[SGRecipeKey] isEqual:_ownedRecipe]&&
        !incoming[SGModeKey]&&!incoming[SGTransactionKey]&&[first[@"canonicalMode"]isEqual:@"absent"]&&
        [SGPair(fresh)isEqual:binding]&&[freshControl isEqual:s[@"controlRevision"]]&&
        freshNow<expires;
    if(consumedExperiment)candidate[@"consumedModeExperiment"]=@YES;
#endif
    // An observed recipe can outlive the outgoing mode Spotify consumed.
    // Keep reading the exact ordered row within the refresh window, but do
    // not submit a normal Publish that the held-Core guard must reject.
    if(![current[SGModeKey] isEqual:@"auto"]&&![candidate[@"consumedModeExperiment"] isEqual:@YES]){
        if(error)*error=@"The exact outgoing row has no live auto mode";
        return nil;
    }
    return [candidate copy];
}

- (NSArray *)firstRefreshCleanupStateForSnapshot:(NSDictionary *)s {
    NSDictionary *metadata=SGCurrentRefreshWholeMap(s[@"metadata"]);
    if(!metadata||!SGCurrentRefreshIdentityMatches(s,s))return nil;
    NSMutableArray *occurrence=[NSMutableArray array];for(NSString *field in SGOccurrence(s))[occurrence addObject:[field copy]];
    return @[[occurrence copy],SGCanonicalEpoch(s,@"controlRevision"),s[@"enabled"]?:NSNull.null,metadata];
}
- (NSDictionary *)firstRefreshCleanupQueueEvidenceForSnapshot:(NSDictionary *)s now:(double)now {
    NSMutableDictionary *evidence=[NSMutableDictionary dictionary];
    NSDictionary *projected=SGCurrentRefreshCleanupQueueEvidence(s[@"orderedQueueWitness"],s,now);
    NSDictionary *automatic=SGCurrentRefreshCleanupQueueEvidence(_autoQueue,s,now);
    if(projected)evidence[@"ordered-snapshot-reader"]=projected;
    if(automatic&&[_autoQueueScope isEqual:[self futureNativeBinding:s]])evidence[@"automatic-queue-reader"]=automatic;
    return [evidence copy];
}
- (BOOL)firstRefreshCleanupHasNewEvidenceForSnapshot:(NSDictionary *)s now:(double)now {
    NSDictionary *attempt=_firstRefreshCleanupAttemptEvidence;
    if(!attempt)return YES;
    NSArray *state=[self firstRefreshCleanupStateForSnapshot:s];
    if(state&&![state isEqual:attempt[@"state"]])return YES;
    NSDictionary *witnesses=[self firstRefreshCleanupQueueEvidenceForSnapshot:s now:now];
    NSDictionary *prior=[attempt[@"queueWitnesses"]isKindOfClass:NSDictionary.class]?attempt[@"queueWitnesses"]:@{};
    double attemptedAt=[attempt[@"capturedAt"]doubleValue];
    for(NSString *origin in witnesses){NSDictionary *fresh=witnesses[origin];double at=[fresh[@"receivedAt"]doubleValue];
        if(isfinite(attemptedAt)&&at>attemptedAt&&now>=at&&now-at<=1&&
           [fresh[@"acceptedGeneration"]unsignedLongLongValue]>[prior[origin][@"acceptedGeneration"]unsignedLongLongValue])return YES;
    }
    return NO;
}
- (NSDictionary *)firstRefreshCleanupCurrentMap:(NSDictionary *)s now:(double)now {
    NSDictionary *projected=SGCurrentRefreshWholeMap(s[@"metadata"]);
    if (![self typedControlCleanupAuthorizedForSnapshot:s] ||
        ![SGOccurrence(_firstRefreshReceipt) isEqual:SGOccurrence(s)]) return projected;
    // Restoration of the old recipe may echo in GetQueue ahead of the player projection.
    if (SGCurrentRefreshCleanupQueueEvidence(_autoQueue,s,now) &&
        [_autoQueueScope isEqual:[self futureNativeBinding:s]])
        return SGCurrentRefreshWholeMap(_autoQueue[@"currentMetadata"]);
    return SGFreshOrderedCurrentMap(s,now) ?: projected;
}

- (NSString *)firstRefreshCleanupBlockForSnapshot:(NSDictionary *)s now:(double)now {
    if(!_firstRefreshCleanupDebt)return nil;
    if(_firstRefreshCleanupUnknown||_firstRefreshUnknown)
        return _firstRefreshCleanupBlockedReason?:@"native-cleanup-outcome-unknown";
    if(_firstRefreshCleanupPending)return @"native-cleanup-request-pending";
    if(!_firstRefreshReceipt)return @"native-cleanup-receipt-unavailable";
    BOOL enabledOff=[s[@"enabled"]isEqual:@NO];
    BOOL typedOn=!enabledOff&&[self typedControlCleanupAuthorizedForSnapshot:s];
    BOOL sourceEndProofOnly=!enabledOff&&!typedOn&&SGSourceEndProofMatchesReceipt(_firstRefreshReceipt,s);
    if(!enabledOff&&!typedOn&&!sourceEndProofOnly)
        return @"native-cleanup-requires-typed-control-authorization";
    NSDictionary *modes=[_modes status],*recipes=[_recipes status];
    if(_pending||_restoring||[modes[@"operations"]unsignedIntegerValue]||[recipes[@"operations"]unsignedIntegerValue]||
       (!sourceEndProofOnly&&([modes[@"owned"]unsignedIntegerValue]||[recipes[@"owned"]unsignedIntegerValue])))
        return @"native-cleanup-awaiting-metadata-leases";
    NSDictionary *metadata=[self firstRefreshCleanupCurrentMap:s now:now];
    BOOL sameOriginalOccurrence=[SGOccurrence(_firstRefreshReceipt)isEqual:SGOccurrence(s)];
    BOOL baselineRecipe=([_firstRefreshPriorRecipe isEqual:NSNull.null]&&!metadata[SGRecipeKey])||
        ([_firstRefreshPriorRecipe isKindOfClass:NSString.class]&&[metadata[SGRecipeKey]isEqual:_firstRefreshPriorRecipe]);
    if(!metadata||metadata[SGTransactionKey]||(sameOriginalOccurrence&&!baselineRecipe))
        return @"native-cleanup-awaiting-restored-current-map";
    if(!SGCurrentRefreshIdentityMatches(s,s)||!isfinite(now)||now<0)
        return @"native-cleanup-current-identity-unavailable";
    if(now<_firstRefreshCleanupRetryAt)return _firstRefreshCleanupBlockedReason?:@"native-cleanup-retry-backoff";
    if(![self firstRefreshCleanupHasNewEvidenceForSnapshot:s now:now])return @"native-cleanup-awaiting-fresh-evidence";
    return nil;
}
- (NSDictionary *)currentRecipeRefreshRestorationCandidateWithError:(NSString **)error {
    NSAssert(NSThread.isMainThread,@"Main only");if(error)*error=nil;
    NSDictionary *s=_snapshot();double now=_clock();
    NSString *blocked=[self firstRefreshCleanupBlockForSnapshot:s now:now];
    if(!_firstRefreshCleanupDebt||blocked){
        if(error)*error=blocked?:@"No native refresh cleanup receipt is owned";return nil;
    }
    NSDictionary *metadata=[self firstRefreshCleanupCurrentMap:s now:now];
    NSNumber *control=SGCanonicalEpoch(s,@"controlRevision");
    BOOL enabledOn=[s[@"enabled"]isEqual:@YES];
    BOOL typed=enabledOn&&[self typedControlCleanupAuthorizedForSnapshot:s];
    BOOL sourceEndProofOnly=enabledOn&&!typed&&SGSourceEndProofMatchesReceipt(_firstRefreshReceipt,s);
    NSArray *retryState=[self firstRefreshCleanupStateForSnapshot:s];
    if(!retryState){if(error)*error=@"Cleanup retry state is unavailable";return nil;}
    double expires=now+.8;
    NSMutableDictionary *candidate=[@{@"enabled":@(enabledOn),@"restoration":@YES,@"nativeReceipt":_firstRefreshReceipt,
        @"sessionID":[s[@"sessionID"]copy],@"contextURI":[s[@"contextURI"]copy],
        @"playbackID":[s[@"playbackID"]copy],@"uri":[s[@"uri"]copy],@"uid":[s[@"uid"]copy],
        @"controlRevision":control,@"metadata":metadata,@"capturedAt":@(now),@"admissionExpiresAt":@(expires),
        @"cleanupAttemptEvidence":@{@"state":retryState,@"capturedAt":@(now),
            @"queueWitnesses":[self firstRefreshCleanupQueueEvidenceForSnapshot:s now:now]}} mutableCopy];
    if(typed)candidate[@"controlChangeCleanup"]=@YES;
    if(sourceEndProofOnly)candidate[@"sourceEndProofOnly"]=@YES;
    NSDictionary *fresh=_snapshot();double freshNow=_clock();
    if(![fresh[@"enabled"]isEqual:@(enabledOn)]||!SGCurrentRefreshIdentityMatches(candidate,fresh)||
       (typed&&![self typedControlCleanupAuthorizedForSnapshot:fresh])||
       (sourceEndProofOnly&&!SGSourceEndProofMatchesReceipt(candidate[@"nativeReceipt"],fresh))||
       ![metadata isEqual:[self firstRefreshCleanupCurrentMap:fresh now:freshNow]]||
       !isfinite(freshNow)||freshNow<now||freshNow>=expires){
        if(error)*error=@"Cleanup identity, OFF state or complete map changed while copying";return nil;
    }
    return candidate;
}
- (void)completeFirstRefreshCleanup:(NSDictionary *)result candidate:(NSDictionary *)candidate {
    NSDictionary *answer=[result isKindOfClass:NSDictionary.class]?result:@{};
    NSDictionary *fresh=_snapshot();double now=_clock();
    _firstRefreshCleanupPending=NO;_firstRefreshCleanupResult=[answer copy];
    NSDictionary *receipt=SGCurrentRefreshReceipt(answer[@"nativeReceipt"]);
    BOOL receiptBound=_firstRefreshReceipt&&[candidate[@"nativeReceipt"]isEqual:_firstRefreshReceipt]&&
        [receipt isEqual:_firstRefreshReceipt]&&[answer[@"receiptIdentityVerified"]isEqual:@YES];
    BOOL echoed=SGCurrentRefreshIdentityMatches(answer,candidate);
    BOOL staleHandoff=[answer[@"heldCoreEvidenceStale"]isEqual:@YES];
    BOOL retryableHandoff=!staleHandoff||[answer[@"heldCoreEvidenceStaleReason"]isEqual:@"stale-control-or-deadline"];
    double captured=[candidate[@"capturedAt"]doubleValue],expires=[candidate[@"admissionExpiresAt"]doubleValue];
    BOOL controlCleanup=[candidate[@"enabled"]isEqual:@YES]&&[candidate[@"controlChangeCleanup"]isEqual:@YES]&&
        [self typedControlCleanupAuthorizedForSnapshot:candidate];
    BOOL sourceEndProofOnly=[candidate[@"enabled"]isEqual:@YES]&&[candidate[@"sourceEndProofOnly"]isEqual:@YES]&&
        SGSourceEndProofMatchesReceipt(candidate[@"nativeReceipt"],candidate)&&
        SGSourceEndProofMatchesReceipt(candidate[@"nativeReceipt"],fresh);
    BOOL offCleanup=[candidate[@"enabled"]isEqual:@NO]&&candidate[@"controlChangeCleanup"]==nil&&
        [fresh[@"enabled"]isEqual:@NO];
    BOOL current=((controlCleanup||sourceEndProofOnly)?[fresh[@"enabled"]isEqual:@YES]:offCleanup)&&
        !staleHandoff&&SGCurrentRefreshIdentityMatches(candidate,fresh)&&
        [candidate[@"capturedAt"]isKindOfClass:NSNumber.class]&&[candidate[@"admissionExpiresAt"]isKindOfClass:NSNumber.class]&&
        isfinite(now)&&isfinite(captured)&&isfinite(expires)&&captured>=0&&now>=captured&&now<expires&&
        [candidate[@"metadata"]isEqual:[self firstRefreshCleanupCurrentMap:fresh now:now]];
    BOOL unknown=[answer[@"cleanupOutcome"]isEqual:@"unknown"]||[answer[@"acceptanceUnknown"]isEqual:@YES]||
        ([answer[@"invoked"]isEqual:@YES]&&![answer[@"originalNativeRefreshCompleted"]isEqual:@YES]);
    BOOL terminal=receiptBound&&echoed&&!unknown&&[answer[@"acceptanceUnknown"]isEqual:@NO]&&
        [answer[@"retryAllowed"]isEqual:@NO]&&SGCurrentRefreshTerminalProof(answer,candidate);
    if(terminal&&current){
        _firstRefreshCleanupDebt=NO;_firstRefreshCleanupUnknown=NO;_firstRefreshUnknown=NO;
        _firstRefreshReceipt=nil;_firstRefreshCleanupBlockedReason=nil;_firstRefreshCleanupRetryAt=0;_autoRetryAt=0;
        _firstRefreshCleanupAttemptEvidence=nil;_typedControlCleanupAuthorization=nil;_typedControlCleanupStage=nil;
        _firstRefreshState=[answer[@"cleanupOutcome"]isEqual:@"restored"]?
            @"native-refresh-cleanup-verified":@"native-refresh-cleanup-ended-no-longer-owned";
    }else if(!unknown&&retryableHandoff&&((terminal&&!current)||
              ([answer[@"cleanupOutcome"]isEqual:@"deferred"]&&[answer[@"retryAllowed"]isEqual:@YES]&&
               [answer[@"acceptanceUnknown"]isEqual:@NO]&&![answer[@"invoked"]isEqual:@YES]&&echoed))){
        // A read-only deferral has not consumed the applied receipt. A terminal
        // Core observation delivered after a Main identity change also needs a
        // new bound read; it must not be mistaken for current proof. Retain the
        // admitted snapshot, so a new clock tick cannot manufacture new proof.
        _firstRefreshCleanupAttemptEvidence=[candidate[@"cleanupAttemptEvidence"]copy];
        _firstRefreshState=@"native-refresh-cleanup-pending";
        _firstRefreshCleanupBlockedReason=terminal?@"native-cleanup-current-observation-changed-or-expired":
            (SGText(answer[@"reason"]).length?answer[@"reason"]:@"native-cleanup-proof-deferred");
        _firstRefreshCleanupRetryAt=isfinite(now)?now+10:DBL_MAX;
    }else{
        // An admitted unknown or an unbound/malformed completion never licenses
        // another mutation. Keep both the receipt and the visible cleanup debt.
        _firstRefreshCleanupUnknown=YES;_firstRefreshState=@"unknown-cleanup-debt";
        _typedControlCleanupAuthorization=nil;_typedControlCleanupStage=nil;
        _firstRefreshCleanupBlockedReason=unknown?@"native-cleanup-outcome-unknown":
            (!retryableHandoff?@"native-cleanup-reader-binding-unverified":@"native-cleanup-result-unverified");
        _firstRefreshCleanupRetryAt=0;
    }
}

- (void)recordMixGate:(NSString *)reason snapshot:(NSDictionary *)s {
    [self recordMixGate:reason snapshot:s cleanupTargets:nil];
}

- (void)recordMixGate:(NSString *)reason snapshot:(NSDictionary *)s cleanupTargets:(NSArray *)targets {
    if (![s[@"enabled"] boolValue] || !SGHasIdentity(s)) return;
    if (!SGSamePair(s,_historyGatePair)) {
        _historyGatePair=SGPair(s);
        _historyObservedFields=0;
        _historyGateReasons=[NSMutableSet set];
        _lastCleanupGate=nil;
    }
    if (targets.count) {
        NSArray *gate=@[reason,targets];
        if (![_lastCleanupGate isEqual:gate]) {
            _lastCleanupGate=gate;
            SGRecordMixEvent(s,@"prerequisite",@"waiting",reason,@{@"cleanupTargets":targets});
        }
        return;
    }
    if ([_historyGateReasons containsObject:reason] || _historyGateReasons.count>=8) return;
    _lastCleanupGate=nil;
    [_historyGateReasons addObject:reason];
    SGRecordMixEvent(s,@"prerequisite",@"waiting",reason,nil);
}

- (void)note:(NSString *)phase detail:(NSString *)detail {
    BOOL changed = ![_phase isEqual:phase] || ![_detail isEqual:detail];
    _phase = phase; _detail = detail;
    if(changed && ([phase hasPrefix:@"waiting"]||[phase isEqual:@"fallback"]||[phase isEqual:@"native-fallback"]) &&
       !_historyGateReasons.count && _historyGatePair && _snapshot){
        NSDictionary *snapshot=_snapshot();
        if(SGSamePair(snapshot,_historyGatePair))[self recordMixGate:phase snapshot:snapshot];
    }
    if (changed && _event) _event([NSString stringWithFormat:@"%@: %@", phase, detail]);
}

- (void)setMetadataTransactionPreparer:(NSDictionary *(^)(NSDictionary *, NSString *, NSString *, NSDictionary *, NSString **))preparer
                               cancel:(void (^)(NSString *))cancel complete:(void (^)(NSString *))complete {
    [self invalidate]; _prepareMetadata=[preparer copy]; _cancelMetadata=[cancel copy]; _completeMetadata=[complete copy];
}
- (void)setMetadataAcknowledgment:(void (^)(NSString *))acknowledge
    completeRestoredScope:(BOOL (^)(NSString *, NSDictionary *))complete {
    _acknowledgeMetadata=[acknowledge copy];_completeRestoredMetadataScope=[complete copy];
}
- (id<SGAutoDJNativeLifetime>)callPlayerMethod:(NSString *)method payload:(NSData *)payload
                                    response:(void (^)(NSData *))response {
    NSString *token=[method isEqual:@"UpdateContextTrack"] ? [_metadataToken copy] : nil;
    void (^acknowledge)(NSString *)=_acknowledgeMetadata;
    if(!token || !acknowledge)
        return [_transport callSingle:SGPlayerService method:method payload:payload onResponse:response];
    return [_transport callSingle:SGPlayerService method:method payload:payload onResponse:^(NSData *data){
        // Keep the response tied to the request that carried this nonce, even
        // after a seek, OFF, or generation change drops its runtime callback.
        if(SGAutoDJContextUpdateSucceeded(data,NULL))
            dispatch_async(dispatch_get_main_queue(), ^{acknowledge(token);});
        response(data);
    }];
}
- (void)finishMetadataTransaction {
    NSString *token=_metadataToken;
    _metadataToken=nil; _metadataKind=nil; _metadataRestorationBinding=nil; _metadataRestorationLease=nil;
    // Completion invalidates native queue subscriptions and can reenter. Never
    // let this older transaction clear a newly admitted token on its return.
    if (token && _completeMetadata) _completeMetadata(token);
}
- (void)bindMetadataRestoration:(NSDictionary *)operation leaseKind:(NSString *)leaseKind metadataKind:(NSString *)kind {
    _metadataRestorationBinding=nil;_metadataRestorationLease=nil;
    NSDictionary *identity=SGRestorationOperationIdentity(operation);
    if(!identity || ![@[@"mode",@"recipe"] containsObject:leaseKind])return;
    _metadataRestorationLease=[leaseKind isEqual:@"recipe"] ? (id)_recipes : (id)_modes;
    _metadataRestorationBinding=@{@"operation":identity,@"leaseKind":[leaseKind copy],@"metadataKind":[kind copy],
        @"nativeToken":[_metadataToken copy]?:@"",@"generation":@(_generation)};
}
- (BOOL)finishRestoredMetadataTransaction {
    NSDictionary *binding=_metadataRestorationBinding,*operation=binding[@"operation"];
    NSString *kind=binding[@"metadataKind"],*leaseKind=binding[@"leaseKind"],*token=binding[@"nativeToken"];
    if(!binding || ![binding[@"generation"] isEqual:@(_generation)])return NO;
    BOOL recipe=[leaseKind isEqual:@"recipe"];
    if(_metadataRestorationLease!=(recipe ? (id)_recipes : (id)_modes))return NO;
    if(token.length ? ![token isEqual:_metadataToken] || ![kind isEqual:_metadataKind] :
       (_metadataToken!=nil || (_metadataKind && ![kind isEqual:_metadataKind])))return NO;
    BOOL mode=[kind isEqual:@"mode-restore"] && !recipe && _modeAcknowledged &&
        [SGRestorationOperationIdentity(_modeOperation) isEqual:operation];
    BOOL departed=[kind isEqual:@"departed-recipe-restore"] && recipe && _recipeCleanupAcknowledged &&
        [SGRestorationOperationIdentity(_recipeCleanupOperation) isEqual:operation];
    BOOL current=[kind isEqual:@"recipe-restore"] && recipe && _restoreAcknowledged &&
        [_currentRestoreRecipeToken isEqual:operation[@"operationID"]];
    BOOL future=[kind isEqual:@"future"] && _futureCleanupAck && [leaseKind isEqual:_futureCleanup[@"leaseKind"]] &&
        [SGRestorationOperationIdentity(_futureCleanup) isEqual:operation];
    if(!mode && !departed && !current && !future)return NO;
    NSDictionary *receipt=recipe ? [_recipes restorationReceiptForOperation:operation] : [_modes restorationReceiptForOperation:operation];
    if(![receipt[@"outcome"] isEqual:@"restored"] || ![receipt[@"leaseKind"] isEqual:leaseKind])return NO;

    // Retire only the bound operation, before any external completion callback.
    // ACK+echo can settle inside either the ACK handler or the lease reconciler;
    // a later invalidation must not turn that proved completion into cancellation.
    if(mode){_modeOperation=nil;_modeAcknowledged=NO;_modeRestoreAckEpoch=nil;_pending=_restoring=NO;}
    if(departed){_recipeCleanupOperation=nil;_recipeCleanupAcknowledged=NO;_pending=_restoring=NO;}
    if(current){_currentRestoreRecipeToken=nil;_pending=_restoring=NO;[self clearOwnership];}
    if(future){
        NSDictionary *finished=_futureCleanup;
        _futureCleanup=nil;_futureCleanupAck=NO;_futureWrite=nil;_futureRestoreAckEpoch=0;
        if(_autoActive){
            NSMutableArray *remaining=[NSMutableArray array];
            for(NSDictionary *orphan in _autoOrphans)if(!([orphan[@"leaseKind"] isEqual:leaseKind] &&
                [orphan[@"track"][@"uri"] isEqual:finished[@"uri"]] && [orphan[@"track"][@"uid"] isEqual:finished[@"uid"]]))[remaining addObject:orphan];
            _autoOrphans=[remaining copy];
            NSDictionary *target=@{@"track":finished,@"leaseKind":leaseKind};
            [_autoCleanupAttempts removeObjectForKey:[self automaticCleanupKey:target]];
        }
    }
    _metadataToken=nil;_metadataKind=nil;_metadataRestorationBinding=nil;_metadataRestorationLease=nil;
    if(token.length){
        BOOL settled=_completeRestoredMetadataScope &&
            ![_modes priorModeForOwnedTrack:receipt] && ![_recipes priorRecipeForOwnedTrack:receipt] &&
            _completeRestoredMetadataScope(token,receipt);
        if(!settled && _completeMetadata)_completeMetadata(token);
    }
    // Callers leave this snapshot: a reentrant completion may have admitted new
    // work. Ordinary cleanup may continue only with a fresh, guarded tick.
    return YES;
}
- (NSDictionary *)prepareMetadata:(NSDictionary *)metadata snapshot:(NSDictionary *)s uri:(NSString *)uri uid:(NSString *)uid kind:(NSString *)kind error:(NSString **)error {
    if (_metadataToken && _cancelMetadata) _cancelMetadata(_metadataToken);
    _metadataToken=nil; _metadataKind=nil; _metadataRestorationBinding=nil; _metadataRestorationLease=nil;
    if (!_prepareMetadata) return metadata;
    NSDictionary *prepared=_prepareMetadata(s,uri,uid,metadata,error);
    if (![prepared[@"metadata"] isKindOfClass:NSDictionary.class] || !SGText(prepared[@"operationToken"]).length) {
        if(error && !*error)*error=@"Native Context transaction was not prepared"; return nil;
    }
    _metadataToken=[prepared[@"operationToken"] copy]; _metadataKind=[kind copy]; return prepared[@"metadata"];
}
- (void)cancelWork {
    [self cancelLiveEchoAnalysis:@"runtime-work-cancelled"];
    if(_liveEchoAnalysisPending){
        _liveEchoAnalysisPending=NO;++_liveEchoAnalysisGeneration;
        id<SGAutoDJNativeLifetime> live=_liveEchoAnalysisLifetime;_liveEchoAnalysisLifetime=nil;
        if([live respondsToSelector:@selector(cancel)]){
            if([live respondsToSelector:@selector(acquire)])[live acquire];[live cancel];
        }
    }
    if(_diagnosticInheritedQueueReplayPending){
        _diagnosticInheritedQueueReplayPending=NO;
        [self recordInheritedQueueReplayState:@"no-op-replay-unknown" evidence:@{@"reason":@"cancelled-or-deadline"}];
    }
    if(_autoActive&&_autoPending&&!_autoCancelling)[self automaticFailCandidate:@"Current native work cancelled"];
    if(_recipeCleanupOperation)[_recipes completeOperationID:_recipeCleanupOperation[@"operationID"] outcome:SGAutoDJRecipeLeaseUnknownOutcome];
    _recipeCleanupOperation=nil;_recipeCleanupAcknowledged=NO;
    if(_outgoingRecipeToken)[_recipes completeOperationID:_outgoingRecipeToken outcome:SGAutoDJRecipeLeaseUnknownOutcome];
    if(_currentRestoreRecipeToken)[_recipes completeOperationID:_currentRestoreRecipeToken outcome:SGAutoDJRecipeLeaseUnknownOutcome];
    _outgoingRecipeToken=_currentRestoreRecipeToken=nil;
    if (_modeOperation) [_modes completeOperationID:_modeOperation[@"operationID"] outcome:SGAutoDJModeLeaseUnknownOutcome];
    _modeOperation=nil; _modeAcknowledged=NO; _modeRestoreAckEpoch=nil;
    if (_outgoingModeToken) [_modes completeOperationID:_outgoingModeToken outcome:SGAutoDJModeLeaseUnknownOutcome];
    _outgoingModeToken=nil;
    if (_metadataToken && _cancelMetadata) _cancelMetadata(_metadataToken);
    _metadataToken=nil; _metadataKind=nil; _metadataRestorationBinding=nil; _metadataRestorationLease=nil;
    ++_generation;
    ++_requestID; _responseReceived = NO;
    if (_pending) ++_cancellations;
    _pending = NO;
    _publicationWaitingForQueue=nil;
    _autoPending = NO;
    _queueChangePending=NO;_queueChangePair=nil;_queueChangeRevision=nil;_queueChangeCurrentMap=nil;_queueChangeNextMap=nil;
    _restoring = _fetching = _mixabilityReady = NO;
    _restoreAcknowledged=NO;
    // Drop our strong ownership before calling native cancellation, which can reenter.
    id<SGAutoDJNativeLifetime> lifetime = _lifetime; _lifetime = nil;
    if ([lifetime respondsToSelector:@selector(cancel)]) {
        // Spotify 9.1.90: acquire enables cancellation (1009A6E70); cancel checks that
        // gate before invoking its block (10294F0B0). Normal ACK release stays unacquired.
        if ([lifetime respondsToSelector:@selector(acquire)]) [lifetime acquire];
        [lifetime cancel];
    }
}

- (void)invalidateSourceClockForSeek {
    SGDJClearSourceClock(&_sourceClock);
}

- (void)invalidate {
    SGDJClearSourceClock(&_sourceClock);
    [self invalidatePlanning];
}

// A natural pair change retires the planner, but may have just confirmed
// the source clock of the promoted track at the beginning of this tick.
- (void)invalidatePlanning {
    [self cancelClubOrder];
    ++_styleSerial; _styleMenu=nil; _styleOccurrence=nil;
    [self cancelLiveEchoAnalysis:@"runtime-invalidated"];
    SGAutoDJLiveOutgoingEchoCancel(@"runtime-invalidated");
    _liveOutgoingEchoBinding=nil;
    _liveEchoPendingPresentationPlan=nil;
    _observedRemovedQueueHead=nil;
    if(!_preservingTypedControlCleanupAuthorization){
        _typedControlCleanupStage=nil;_typedControlCleanupAuthorization=nil;
        _queueEditModeHead=nil;_queueEditVerifyUntil=0;
    }
    [self cancelEntryPreparation:@"control-or-session-invalidated"];_entryAttempt=nil;
    _autoDrainRecommendationScope=nil;
    _mixingPresentation=_mixingStatus=nil;
    if(_firstRefreshPending)[self markFirstRefreshUnknownAt:_clock() reason:@"control-invalidated-after-refresh-admission"];
    if(_firstPairStaging||_firstPairModeReleasePending){_firstPairStaging=NO;_firstPairModeReleasePending=NO;_firstPairStageFailed=YES;}
    if(_autoActive)[self automaticStopForControl:@"Playback control invalidated automatic work"];
    if(_futureExclusive)[self stopFuturePair];
    // Cancelling a transport subscription cannot retract a native metadata update. Restore an
    // owned recipe on the same outgoing occurrence before any incompatible pair is submitted.
    if (_ownedRecipe) _restoreNeeded = YES;
    [self cancelWork];
    _pair = nil; _plan = nil; _acknowledged = _observed = NO; _retryAt = 0; _stagedCutoff=0; _stagedWaitingIncoming=NO;
    _finalReadRequested = _stagedRebindAttempted = _stagedRebindPending = NO;
    _outgoingAckGeneration = _stagedPostAckEmptyReads = _stagedLastEmptyGen = 0;
    if (_suppressedForInsufficientLead) { _suppressedPair = nil; _suppressedForInsufficientLead = NO; _suppressedLeadCutoff = 0; }
    _mixabilityReady = _mixabilityStopped = NO; _fetchAttempts = 0;
}

- (NSDictionary *)observeLiveEchoPresentationClock:(NSDictionary *)s now:(double)now {
    NSArray *occurrence=@[s[@"sessionID"]?:@"",s[@"contextURI"]?:@"",s[@"playbackID"]?:@"",
        s[@"uri"]?:@"",s[@"uid"]?:@"",s[@"controlRevision"]?:@""];
    double position=[s[@"position"]doubleValue],duration=[s[@"duration"]doubleValue],speed=[s[@"speed"]doubleValue];
    BOOL identityComplete=YES;for(NSUInteger i=0;i<occurrence.count;i++){
        id value=occurrence[i];BOOL present=[value isKindOfClass:NSString.class]?[value length]>0:
            (i==5&&[value isKindOfClass:NSNumber.class]);if(!present)identityComplete=NO;
    }
    double remaining=duration-position;
    BOOL sampleValid=identityComplete&&isfinite(now)&&isfinite(position)&&position>=0&&isfinite(duration)&&
        duration>0&&isfinite(speed)&&speed>0&&[s[@"playing"]isEqual:@YES]&&[s[@"paused"]isEqual:@NO]&&
        [s[@"loading"]isEqual:@NO];
    if(![_liveEchoPresentationClockOccurrence isEqual:occurrence]){
        _liveEchoPresentationClockOccurrence=[occurrence copy];
        _liveEchoPresentationClockLastPosition=position;_liveEchoPresentationClockLastDuration=duration;
        _liveEchoPresentationClockLastSpeed=speed;_liveEchoPresentationClockLastAt=now;
        _liveEchoPresentationClockSamples=sampleValid?1:0;
        _liveEchoPresentationClockValid=sampleValid&&remaining>14.0;
        _liveEchoPresentationClockReason=!sampleValid?@"invalid-first-presentation-sample":
            remaining<=14.0?@"late-first-pin-inside-window-margin":@"waiting-for-continuous-presentation-clock";
    }else if(!sampleValid){
        _liveEchoPresentationClockValid=NO;_liveEchoPresentationClockSamples=0;
        _liveEchoPresentationClockReason=@"presentation-clock-sample-invalid";
    }else if(_liveEchoPresentationClockValid){
        double elapsed=now-_liveEchoPresentationClockLastAt;
        double expected=elapsed*(_liveEchoPresentationClockLastSpeed+speed)*.5;
        double actual=position-_liveEchoPresentationClockLastPosition;
        if(isfinite(elapsed)&&elapsed==0&&actual==0){
            _liveEchoPresentationClockReason=@"same-monotonic-sample-no-new-evidence";
        }else if(!isfinite(elapsed)||elapsed<0||elapsed>5.0){
            _liveEchoPresentationClockValid=NO;_liveEchoPresentationClockSamples=0;
            _liveEchoPresentationClockReason=@"presentation-clock-sample-gap";
        }else if(fabs(speed-_liveEchoPresentationClockLastSpeed)>.001||actual<0||
            fabs(actual-expected)>fmax(.75,elapsed*.02)){
            _liveEchoPresentationClockValid=NO;_liveEchoPresentationClockSamples=0;
            _liveEchoPresentationClockReason=@"presentation-clock-discontinuity-or-seek";
        }else{
            BOOL durationChanged=fabs(duration-_liveEchoPresentationClockLastDuration)>.5;
            _liveEchoPresentationClockSamples=durationChanged?1:_liveEchoPresentationClockSamples+1;
            _liveEchoPresentationClockReason=durationChanged?@"presentation-duration-changed-replanning":
                @"continuous-presentation-clock";
        }
        _liveEchoPresentationClockLastPosition=position;_liveEchoPresentationClockLastAt=now;
        _liveEchoPresentationClockLastDuration=duration;_liveEchoPresentationClockLastSpeed=speed;
    }else{
        // A transient seek or sampling gap during a long recommendation must
        // not poison the countdown through every subsequent natural beat.
        if(remaining>14.0&&now>_liveEchoPresentationClockLastAt){
            _liveEchoPresentationClockValid=YES;
            _liveEchoPresentationClockSamples=1;
            _liveEchoPresentationClockReason=@"reacquiring-presentation-clock-after-discontinuity";
        }
        _liveEchoPresentationClockLastPosition=position;_liveEchoPresentationClockLastAt=now;
        _liveEchoPresentationClockLastDuration=duration;_liveEchoPresentationClockLastSpeed=speed;
    }
    BOOL stable=_liveEchoPresentationClockValid&&_liveEchoPresentationClockSamples>=2;
    NSDictionary *result=@{ @"valid":@(_liveEchoPresentationClockValid),@"stable":@(stable),@"reason":_liveEchoPresentationClockReason?:@"unknown",
        @"occurrence":occurrence,@"sampleCount":@(_liveEchoPresentationClockSamples),@"sampledAt":@(now),
        @"positionSeconds":isfinite(position)?@(position):(id)NSNull.null,
        @"presentedDurationSeconds":isfinite(duration)?@(duration):(id)NSNull.null,
        @"remainingPresentedSeconds":isfinite(remaining)?@(remaining):(id)NSNull.null,
        @"acquisitionMode":position<=2.0?@"near-track-start":@"continuous-mid-track-countdown",
        @"playbackSpeed":isfinite(speed)?@(speed):(id)NSNull.null,
        @"timingBasis":@"exact-occurrence-presented-playback-duration",
        @"nativeCueAlignmentVerified":@NO};
    _liveEchoTimingStatus=result;
    return result;
}

- (BOOL)ownsConfirmedUpcomingTrack:(NSDictionary *)track {
    return [_recipes hasConfirmedPublicationForOwnedTrack:track] ||
        [_modes hasConfirmedPublicationForOwnedTrack:track];
}

- (NSDictionary *)confirmedOwnedHeadForHeldRefresh {
    if(_firstRefreshBinding.count<5||
       ![_firstRefreshBinding[0]isEqual:SGOccurrence(_firstRefreshReceipt)]||
       ![_firstRefreshBinding[4]isEqual:_firstRefreshReceipt[@"controlRevision"]]||
       ![_lastObservedQueueOccurrence isEqual:_firstRefreshBinding[0]]||
       ![_lastObservedQueueControlRevision isEqual:_firstRefreshBinding[4]])return nil;
    NSArray *oldNext=@[_firstRefreshBinding[1],_firstRefreshBinding[2]];
    if(![oldNext isEqual:_lastObservedQueueNextIdentity])return nil;
    NSDictionary *track=_futureManualRecipeOwnership[@[_firstRefreshReceipt[@"sessionID"],
        _firstRefreshReceipt[@"contextURI"],oldNext[0],oldNext[1]]][@"identity"];
    // The lease ledger retains its authoritative echo when a later
    // auxiliary projection drops the materialized recipe fields.
    if (track && [self ownsConfirmedUpcomingTrack:track]) return track;
    NSDictionary *fallback=@{@"sessionID":_firstRefreshReceipt[@"sessionID"],
        @"contextURI":_firstRefreshReceipt[@"contextURI"],@"uri":oldNext[0],@"uid":oldNext[1]};
    return [self ownsConfirmedUpcomingTrack:fallback] ? fallback : nil;
}

- (BOOL)stageTypedControlChangeCleanup:(NSString *)kind {
    NSAssert(NSThread.isMainThread,@"Main only");
    NSDictionary *removal=[kind isEqual:@"setQueue"]?_observedRemovedQueueHead:nil;
    _observedRemovedQueueHead=nil;
    if ([kind isEqual:@"setQueue"]) {
        NSDictionary *snapshot=_snapshot();
        NSArray *occurrence=SGOccurrence(snapshot);
        NSDictionary *head=removal[@"track"] ?: _lastObservedOwnedQueueHead;
        if ([_lastObservedQueueOccurrence isEqual:occurrence] && _lastObservedQueueRevision.length &&
            [self ownsConfirmedUpcomingTrack:head]) {
            _queueEditModeHead=@{@"track":head,@"occurrence":occurrence,
                @"revision":removal[@"revision"] ?: _lastObservedQueueRevision,
                @"omissionObserved":@(removal!=nil)};
        } else if (![_queueEditModeHead[@"occurrence"] isEqual:occurrence]) {
            _queueEditModeHead=nil;
        }
    } else {
        _queueEditModeHead=nil;
    }
    NSDictionary *priorAuthorization=_typedControlCleanupAuthorization;
    id priorRemoval=priorAuthorization[@"removedQueueHead"];
    id priorHead=priorAuthorization[@"previousQueueHead"];
    if ([kind isEqual:@"setQueue"] && [priorAuthorization[@"kind"] isEqual:kind] && !removal &&
        [priorRemoval isKindOfClass:NSDictionary.class] &&
        [priorRemoval[@"occurrence"] isEqual:SGOccurrence(_snapshot())])
        removal=priorRemoval;
    if(![@[@"setQueue",@"seek",@"skip",@"play",@"pause",@"resume"] containsObject:kind?:@""]||
       !_firstRefreshCleanupDebt||_firstRefreshCleanupUnknown||_firstRefreshUnknown||
       _firstRefreshCleanupPending||_firstRefreshPending||!_firstRefreshReceipt||
       !SGCurrentRefreshReceipt(_firstRefreshReceipt))return NO;
    // SetQueue can arrive after the player projects the new head but before
    // the ordered reader sees it. Carry the last confirmed old head across
    // invalidation so the drain can prove the omission with its own read.
    NSDictionary *track=[kind isEqual:@"setQueue"]&&!removal?[self confirmedOwnedHeadForHeldRefresh]:nil;
    NSDictionary *previousHead=track&&_lastObservedQueueRevision.length?@{@"track":track,
        @"occurrence":_lastObservedQueueOccurrence,@"revision":_lastObservedQueueRevision,
        @"next":_lastObservedQueueNextIdentity}:nil;
    if ([kind isEqual:@"setQueue"] && !previousHead && [priorAuthorization[@"kind"] isEqual:kind] &&
        [priorHead isKindOfClass:NSDictionary.class] && [priorHead[@"occurrence"] isEqual:SGOccurrence(_snapshot())])
        previousHead=priorHead;
    _typedControlCleanupStage=@{@"kind":[kind copy],@"nativeReceipt":[_firstRefreshReceipt copy],
        @"originalControlRevision":_firstRefreshReceipt[@"controlRevision"],@"removedQueueHead":removal?:NSNull.null,
        @"previousQueueHead":previousHead?:NSNull.null};
    _typedControlCleanupAuthorization=nil;
    return YES;
}

- (void)discardTypedControlChangeCleanup {
    NSAssert(NSThread.isMainThread,@"Main only");
    _typedControlCleanupStage=nil;_typedControlCleanupAuthorization=nil;
    _queueEditModeHead=nil;_queueEditVerifyUntil=0;
}

- (void)invalidateForTypedControlChange:(NSString *)kind controlRevision:(NSNumber *)revision {
    NSAssert(NSThread.isMainThread,@"Main only");
    NSDictionary *stage=_typedControlCleanupStage;NSDictionary *receipt=_firstRefreshReceipt;
    NSDictionary *before=_snapshot();NSDictionary *after=_snapshot();
    NSNumber *old=SGCanonicalEpoch(stage,@"originalControlRevision");
    NSNumber *newRevision=SGCanonicalEpoch(@{@"controlRevision":revision?:NSNull.null},@"controlRevision");
    BOOL stable=[kind isEqual:stage[@"kind"]]&&[stage[@"nativeReceipt"]isEqual:receipt]&&
        _firstRefreshCleanupDebt&&!_firstRefreshCleanupUnknown&&!_firstRefreshUnknown&&
        !_firstRefreshCleanupPending&&old&&old.unsignedLongLongValue>0&&newRevision&&
        ![old isEqual:newRevision]&&[SGCanonicalEpoch(before,@"controlRevision")isEqual:newRevision]&&
        [SGCanonicalEpoch(after,@"controlRevision")isEqual:newRevision]&&
        [before[@"enabled"]isEqual:@YES]&&[after[@"enabled"]isEqual:@YES]&&
        [SGOccurrence(before)isEqual:SGOccurrence(after)];
    if (_queueEditModeHead && [kind isEqual:@"setQueue"] && newRevision &&
        [SGCanonicalEpoch(after,@"controlRevision") isEqual:newRevision] &&
        [after[@"enabled"] isEqual:@YES] && [_queueEditModeHead[@"occurrence"] isEqual:SGOccurrence(after)]) {
        NSMutableDictionary *bound=[_queueEditModeHead mutableCopy];
        bound[@"controlRevision"]=newRevision;
        _queueEditModeHead=[bound copy];
        _queueEditVerifyUntil=_clock()+1.75;
        _autoRetryAt=0;
    } else {
        _queueEditModeHead=nil;_queueEditVerifyUntil=0;
    }
    _typedControlCleanupStage=nil;
    _liveEchoPresentationClockOccurrence=nil;_liveEchoPresentationClockValid=NO;
    _liveEchoPresentationClockSamples=0;_liveEchoPresentationClockReason=@"typed-control-invalidated";
    if(stable)_typedControlCleanupAuthorization=@{@"kind":[kind copy],@"nativeReceipt":[receipt copy],
        @"originalControlRevision":old,@"controlRevision":newRevision,@"authorizedAt":@(_clock()),
        @"removedQueueHead":stage[@"removedQueueHead"]?:NSNull.null,
        @"previousQueueHead":stage[@"previousQueueHead"]?:NSNull.null};
    else _typedControlCleanupAuthorization=nil;
    // A transport gesture cancels an unfinished read. Its dedupe key omits
    // controlRevision, so a subsequent resume of the same tracks would
    // otherwise suppress the replacement read for the entire occurrence.
    if (_liveEchoAnalysisPending && ([kind isEqual:@"pause"] ||
        [kind isEqual:@"resume"] || [kind isEqual:@"seek"])) {
        _liveEchoAnalysisPair=nil;
        _liveEchoAnalysisAttemptKey=nil;
    }
    _preservingTypedControlCleanupAuthorization=YES;[self invalidate];_preservingTypedControlCleanupAuthorization=NO;
}

- (BOOL)typedControlCleanupAuthorizedForSnapshot:(NSDictionary *)s {
    NSDictionary *auth=_typedControlCleanupAuthorization;
    NSNumber *old=SGCanonicalEpoch(auth,@"originalControlRevision");
    NSNumber *new=SGCanonicalEpoch(auth,@"controlRevision");
    return _autoDraining&&_firstRefreshCleanupDebt&&!_firstRefreshCleanupUnknown&&!_firstRefreshUnknown&&
        !_firstRefreshCleanupPending&&_firstRefreshReceipt&&[auth[@"nativeReceipt"]isEqual:_firstRefreshReceipt]&&
        [@[@"setQueue",@"seek",@"skip",@"play",@"pause",@"resume"] containsObject:auth[@"kind"]?:@""]&&
        [s[@"enabled"]isEqual:@YES]&&old&&old.unsignedLongLongValue>0&&new&&
        ![old isEqual:new]&&[SGCanonicalEpoch(s,@"controlRevision")isEqual:new];
}

- (BOOL)observeQueueWitnessForTypedControlChange:(NSDictionary *)s {
    if(!NSThread.isMainThread)return NO;
    // The planner tick can be deferred by outstanding queue reads during
    // promotion. Take this already-supplied playback sample before that wait.
    double now=_clock();
    SGDJObserveSourceClock(&_sourceClock,s,_autoplayNativeReceipt,now);
    NSDictionary *current=SGFreshOrderedCurrentMap(s,now);
    NSDictionary *w=[s[@"orderedQueueWitness"]isKindOfClass:NSDictionary.class]?s[@"orderedQueueWitness"]:nil;
    NSString *revision=SGText(w[@"queueRevision"]);
    NSNumber *control=SGCanonicalEpoch(s,@"controlRevision");
    NSArray *occurrence=SGOccurrence(s);
    NSArray *rows=[w[@"nextTracks"]isKindOfClass:NSArray.class]?w[@"nextTracks"]:nil;
    NSDictionary *next=SGFreshOrderedNextRow(s,now);
    // An explicit queue row can be structurally complete without publication
    // permission. Here it witnesses a user edit and never authorizes a recipe.
    if(!next&&current&&rows.count){
        NSDictionary *head=rows[0];
        if([head[@"provider"]isEqual:@"queue"]&&[head[@"structurallyComplete"]isEqual:@YES]&&
           [head[@"initialSegment"]isEqual:@YES]&&[head[@"rawIndex"]isEqual:@0]&&
           [head[@"metadata"][@"manually_queued"]isEqual:@"true"]&&!head[@"metadata"][SGTransactionKey]&&
           [head[@"uri"]isEqual:s[@"nextURI"]]&&[head[@"uid"]isEqual:s[@"nextUID"]])next=head;
    }
    NSArray *nextIdentity=nil;
    if([w[@"nextProjectionComplete"]isEqual:@YES]&&rows&&[w[@"nextTrackCount"]isEqual:@(rows.count)]){
        if(next)nextIdentity=@[SGText(next[@"uri"]),SGText(next[@"uid"])];
        else if(!rows.count)nextIdentity=@[@"",@""];
    }
    BOOL valid=isfinite(now)&&current&&nextIdentity&&revision.length&&control;
    BOOL knownReceipt=_firstRefreshCleanupDebt&&!_firstRefreshCleanupUnknown&&!_firstRefreshUnknown&&
        !_firstRefreshCleanupPending&&!_firstRefreshPending&&SGCurrentRefreshReceipt(_firstRefreshReceipt);
    BOOL hasPairWork=_pair!=nil||_autoplayNativeReceipt!=nil||[_modes hasConfirmedPublicationForOwnedTrack:_lastObservedOwnedQueueHead];
    BOOL changed=valid&&(knownReceipt||hasPairWork)&&[s[@"enabled"]isEqual:@YES]&&
        _lastObservedQueueRevision.length&&![_lastObservedQueueRevision isEqual:revision]&&
        [_lastObservedQueueOccurrence isEqual:occurrence]&&
        [_lastObservedQueueControlRevision isEqual:control]&&
        ![_lastObservedQueueNextIdentity isEqual:nextIdentity];
    _observedRemovedQueueHead=nil;
    NSDictionary *oldHead=changed?(_lastObservedOwnedQueueHead?:[self confirmedOwnedHeadForHeldRefresh]):nil;
    BOOL heldReceiptMatches=knownReceipt&&[occurrence isEqual:SGOccurrence(_firstRefreshReceipt)]&&
        [control isEqual:_firstRefreshReceipt[@"controlRevision"]];
    if(changed&&oldHead&&(heldReceiptMatches||[_modes hasConfirmedPublicationForOwnedTrack:oldHead])&&
       SGOrderedQueueOmitsUID(w,oldHead[@"uid"])){
        _observedRemovedQueueHead=@{@"track":oldHead,@"occurrence":occurrence,
            @"revision":revision,@"next":nextIdentity};
    }
    if(valid){
        NSDictionary *track=next ? @{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],
            @"uri":nextIdentity[0],@"uid":nextIdentity[1]} : nil;
        _lastObservedOwnedQueueHead=[self ownsConfirmedUpcomingTrack:track] ? track : nil;
        _lastObservedQueueOccurrence=[occurrence copy];_lastObservedQueueNextIdentity=[nextIdentity copy];
        _lastObservedQueueRevision=[revision copy];_lastObservedQueueControlRevision=[control copy];
    }
    return changed;
}

// Protect the planned A→B mix. Only B's uncommitted follower may change.
// Lookahead already owns the comparison data. No new analysis requests,
// player seeks or skips. A manual edit retires this feature for that queue.
- (BOOL)clubContext:(NSDictionary *)s queue:(NSDictionary *)q at:(double)now {
    if (![_aheadCandidates count] || ![s[@"clubOrderEnabled"] isEqual:@YES] ||
        ![s[@"prefetchUpcomingTracks"] isEqual:@YES] || !_transport ||
        ![self eligible:s] || [s[@"sing"] boolValue] || [s[@"sleepTimerActive"] boolValue] ||
        [s[@"loading"] boolValue] || [s[@"airPlay"] boolValue] ||
        [s[@"preserveUpcomingGapless"] boolValue] || [s[@"manualPairOnly"] boolValue] ||
        [s[@"position"] doubleValue]<4. || [s[@"duration"] doubleValue]-[s[@"position"] doubleValue]<60. ||
        [s[@"position"] doubleValue]>.5*[s[@"duration"] doubleValue] ||
        _queueChangePending || _restoring || _restoreNeeded || _stagedRebindPending ||
        _autoDraining || _autoPending || _autoCandidateID || _futureAction || _futureWrite || _futureCleanup ||
        [[_futurePair status][@"catalogueReady"] boolValue] ||
        _futureExclusive || _futureCleaning || _autoFault || _firstRefreshUnknown ||
        _firstRefreshCleanupUnknown || _firstRefreshPending || _firstRefreshCleanupPending ||
        _entryPending || _pending || _lifetime || _modeOperation || _metadataToken ||
        !SGHasAdjacentFuturePair(s) || !isfinite(now)) return NO;
    NSArray *rows=q[@"nextTracks"];
    if (rows.count<4 || ![q[@"setQueueSourceWire"] isKindOfClass:NSData.class] ||
        ![rows[0][@"provider"] isEqual:@"autoplay"] ||
        ![rows[1][@"provider"] isEqual:@"autoplay"] ||
        [rows[1][@"uid"] isEqual:_clubDeferredUID] ||
        ![rows[1][@"uid"] isEqual:s[@"futureIdentities"][1][@"uid"]] ||
        ![rows[1][@"uri"] isEqual:s[@"futureIdentities"][1][@"uri"]]) return NO;
    NSArray *scope=@[s[@"sessionID"],s[@"contextURI"]];
    if ([scope isEqual:_clubUserQueue] || [scope isEqual:_clubUncertainQueue]) return NO;
    // Saved pair favorites are intentional boundaries, too.
    return [SGDJPairProfile(s[@"uri"],s[@"nextURI"])[@"style"] isEqual:@"Automatic"];
}
- (BOOL)clubWindow:(NSDictionary *)s at:(double)now {
    NSDictionary *q=s[@"orderedQueueWitness"];
    if (![self clubContext:s queue:q at:now] ||
        ![SGAutoDJOrderedCurrentPairAdmission(q,s,now)[@"allowed"] isEqual:@YES]) return NO;
    NSDictionary *ready=[self playerMixReadyPair];
    return ready && [ready[@"uri"] isEqual:s[@"uri"]] && [ready[@"uid"] isEqual:s[@"uid"]] &&
        [ready[@"nextURI"] isEqual:s[@"nextURI"]] && [ready[@"nextUID"] isEqual:s[@"nextUID"]] &&
        [ready[@"playbackID"] isEqual:s[@"playbackID"]] &&
        [ready[@"controlRevision"] isEqual:s[@"controlRevision"]] &&
        ![ready[@"observationOnly"] boolValue] &&
        [ready[@"startAms"] doubleValue]/1000.>[s[@"position"] doubleValue]+30.;
}

- (void)prepareClubOrder:(NSDictionary *)s now:(double)now {
    if (![s[@"clubOrderEnabled"] boolValue] || _clubInFlight || _clubProposal || _clubTicket ||
        _aheadCandidates.count<3 || !s[@"orderedQueueWitness"] ||
        [_clubChecked isEqual:SGOccurrence(s)] || ![self clubWindow:s at:now]) return;
    NSDictionary *queue=s[@"orderedQueueWitness"];
    NSArray *rows=queue[@"nextTracks"];
    NSUInteger count=MIN((NSUInteger)4,rows.count-1);
    NSMutableArray *menus=[NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i=0;i<count;i++) {
        NSDictionary *a=rows[i],*b=rows[i+1];
        if (![a[@"provider"] isEqual:@"autoplay"] || ![b[@"provider"] isEqual:@"autoplay"] ||
            ![b[@"initialSegment"] isEqual:@YES] || SGDJFavorite(a[@"uri"],b[@"uri"])) return;
        NSData *key=SGAutoDJComputedTransitionsRequest(a[@"uri"],b[@"uri"],1,1,NULL);
        NSDictionary *cache=key ? _aheadCandidates[key] : nil;
        if (!cache[@"bytes"] || [cache[@"expires"] doubleValue]<=now) return;
        [menus addObject:cache[@"bytes"]];
    }
    NSArray *occurrence=SGOccurrence(s), *pair=SGPair(s);
    const double expires=now+2.;
    _clubChecked=occurrence;
    _clubStatus=@"comparing";
    NSObject *ticket=_clubTicket=[NSObject new];
    __weak typeof(self) weakSelf=self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{ @autoreleasepool {
        NSMutableArray *profiles=[NSMutableArray arrayWithCapacity:count];
        for (NSUInteger i=0;i<count;i++) {
            id duration=rows[i][@"metadata"][@"duration"];
            if (![duration isKindOfClass:NSString.class] || !SGUnsignedDecimalString(duration)) break;
            NSDictionary *p=SGAutoDJClubSourceProfile(menus[i],rows[i][@"uri"],rows[i+1][@"uri"],[duration doubleValue]/1000.);
            if (!p) break;
            [profiles addObject:p];
        }
        id lastDuration=rows[count][@"metadata"][@"duration"];
        if (profiles.count==count && [lastDuration isKindOfClass:NSString.class] && SGUnsignedDecimalString(lastDuration)) {
            NSDictionary *last=SGAutoDJClubSuccessorProfile(menus.lastObject,rows[count-1][@"uri"],
                rows[count][@"uri"],[lastDuration doubleValue]/1000.);
            if (last) [profiles addObject:last];
        }
        NSUInteger index=profiles.count>=count ? SGDJClubPromotion(rows,profiles) : NSNotFound;
        NSData *request=index!=NSNotFound ? SGAutoDJOrderedClubRequest(queue,index) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) owner=weakSelf;
            if (!owner || owner->_clubTicket!=ticket) return;
            owner->_clubTicket=nil;
            double completed=owner->_clock();
            if (request && (!isfinite(completed) || completed<now || completed>=expires)) {
                owner->_clubStatus=@"expired";
                return;
            }
            owner->_clubStatus=profiles.count<count ? @"insufficient-analysis" :
                index==NSNotFound ? @"kept-order" : !request ? @"protected-order" : @"prepared";
            if (request) owner->_clubProposal=@{@"pair":pair,@"queue":queue,@"index":@(index),
                @"request":request,@"expires":@(expires)};
            if (request && owner.clubOrderDidChange) owner.clubOrderDidChange();
        });
    } });
}
- (void)cancelClubOrder {
    if (_clubTicket || _clubProposal || _clubInFlight) _clubStatus=@"interrupted";
    _clubTicket=nil; _clubProposal=nil; _clubEchoWire=nil;
    if (!_clubInFlight) return;
    _clubInFlight=nil;
    id<SGAutoDJNativeLifetime> life=_clubLifetime; _clubLifetime=nil;
    if ([life respondsToSelector:@selector(cancel)]) {
        if ([life respondsToSelector:@selector(acquire)]) [life acquire];
        [life cancel];
    }
}
- (void)preserveUserQueueOrder {
    if (!NSThread.isMainThread) return;
    NSDictionary *live=_snapshot();
    _clubUserQueue=@[SGText(live[@"sessionID"]),SGText(live[@"contextURI"])];
    [self cancelClubOrder];
    _clubStatus=@"user-queue";
}
// A GetQueue receipt can expire during background ranking. Leave the normal
// prerequisite reader free to refresh it, without extending the comparison's
// deadline. Only a newer receipt can release a proposal once it has waited.
- (BOOL)clubProposalReady:(NSDictionary *)live at:(double)now {
    NSDictionary *proposal=_clubProposal, *old=proposal[@"queue"], *q=live[@"orderedQueueWitness"];
    if (!proposal) return NO;
    BOOL current=now<[proposal[@"expires"] doubleValue] && now>=[old[@"receivedAt"] doubleValue] &&
        [proposal[@"pair"] isEqual:SGPair(live)] && SGCanonicalEpoch(live,@"controlRevision") &&
        (!q || [q isKindOfClass:NSDictionary.class]);
    NSNumber *generation=old[@"acceptedGeneration"], *received=old[@"receivedAt"];
    if (current && q && q!=old) {
        generation=SGCanonicalEpoch(q,@"acceptedGeneration");
        received=q[@"receivedAt"];
        current=generation.unsignedLongLongValue>=[old[@"acceptedGeneration"] unsignedLongLongValue] &&
            [received isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)received)!=CFBooleanGetTypeID() &&
            received.doubleValue>=[old[@"receivedAt"] doubleValue] && received.doubleValue<=now;
        if (current) {
            // Only the read envelope may differ. Compare the revision, bytes,
            // bound identity and decoded rows, including any manual edits.
            NSMutableDictionary *content=[q mutableCopy];
            content[@"acceptedGeneration"]=old[@"acceptedGeneration"];
            content[@"receivedAt"]=old[@"receivedAt"];
            current=[old isEqual:content];
        }
    }
    if (current && (!q || now-received.doubleValue>1.)) {
        if ([self clubContext:live queue:old at:now]) {
            if (generation.unsignedLongLongValue>[proposal[@"waitThrough"] unsignedLongLongValue]) {
                NSMutableDictionary *waiting=[proposal mutableCopy];
                waiting[@"waitThrough"]=generation;
                _clubProposal=[waiting copy];
            }
            _clubStatus=@"awaiting-witness";
            return NO;
        }
    } else if (current && generation.unsignedLongLongValue>[proposal[@"waitThrough"] unsignedLongLongValue] &&
               ![self reservesNativeTransport] && [self clubWindow:live at:now]) return _clubProposal==proposal;
    _clubProposal=nil;
    _clubStatus=@"expired";
    return NO;
}
- (BOOL)submitClubOrderIfIdle:(dispatch_block_t)invalidateReads {
    if (!NSThread.isMainThread || !_clubProposal || _clubInFlight || !invalidateReads) return NO;
    NSDictionary *live=_snapshot(), *q=live[@"orderedQueueWitness"];
    double now=_clock();
    if (![self clubProposalReady:live at:now]) return NO;
    NSDictionary *proposal=_clubProposal; _clubProposal=nil;
    // One attempt per occurrence. A timeout never causes a replay. Until
    // byte-preserving readback, don't attempt another edit in this station.
    _clubInFlight=proposal;
    _clubUncertainQueue=@[live[@"sessionID"],live[@"contextURI"]];
    _clubDeferredUID=q[@"nextTracks"][1][@"uid"];
    _clubDeadline=now+2.; _clubPollAt=now+.10; _clubReads=0; _clubEchoWire=nil;
    _clubStatus=@"awaiting-readback";
    invalidateReads();
    if (_clubInFlight!=proposal) return NO;
    __weak typeof(self) weakSelf=self;
    id life=[self callPlayerMethod:@"SetQueue" payload:proposal[@"request"] response:^(NSData *data) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) owner=weakSelf;
            if (!owner || owner->_clubInFlight!=proposal) return;
            owner->_clubLifetime=nil;
            // A reply cannot prove the ordering. Only a fresh native queue can.
            if (!SGAutoDJContextUpdateSucceeded(data,NULL) && !owner->_clubEchoWire && !owner->_clubTicket)
                owner->_clubStatus=@"awaiting-readback-after-error";
            if (owner.clubOrderDidChange) owner.clubOrderDidChange();
        });
    }];
    if (_clubInFlight==proposal) _clubLifetime=life;
    return YES;
}

- (BOOL)claimClubOrderRead {
    if (!NSThread.isMainThread || !_clubInFlight || _clubTicket || _clubEchoWire || _clubReads>=6) return NO;
    double now=_clock();
    if (!isfinite(now) || now<_clubPollAt || now>=_clubDeadline) return NO;
    _clubPollAt=now+.24;
    ++_clubReads;
    return YES;
}

- (BOOL)awaitingClubOrderEcho {
    if (!NSThread.isMainThread || !_clubInFlight) return NO;
    NSDictionary *pending=_clubInFlight, *live=_snapshot(), *after=live[@"orderedQueueWitness"];
    double now=_clock();
    if (![pending[@"pair"] isEqual:SGPair(live)] || ![live[@"clubOrderEnabled"] boolValue] ||
        ![self eligible:live] || !isfinite(now) || now>=_clubDeadline) {
        [self cancelClubOrder];
        return NO;
    }
    if (_clubTicket) return YES; // keep the writer reserved during comparison
    NSDictionary *before=pending[@"queue"];
    if (_clubEchoWire) {
        // The ordered service and the player's visible queue update separately.
        // Don't let B→C planning start against the previous player projection.
        NSArray *rows=before[@"nextTracks"];
        NSDictionary *winner=rows[[pending[@"index"] unsignedIntegerValue]];
        if (!SGHasAdjacentFuturePair(live) ||
            ![live[@"futureIdentities"][1][@"uri"] isEqual:winner[@"uri"]] ||
            ![live[@"futureIdentities"][1][@"uid"] isEqual:winner[@"uid"]]) return YES;
        BOOL consistent=!after || [after[@"setQueueSourceWire"] isEqual:_clubEchoWire];
        if (consistent) _clubUncertainQueue=nil;
        _clubInFlight=nil; _clubLifetime=nil; _clubEchoWire=nil;
        _clubStatus=consistent ? @"confirmed" : @"unconfirmed";
        return NO;
    }
    if (!after || [before[@"queueRevision"] isEqual:after[@"queueRevision"]] ||
        ![SGAutoDJOrderedCurrentPairAdmission(after,live,now)[@"allowed"] isEqual:@YES]) return YES;
    _clubStatus=@"checking-order";
    NSObject *ticket=_clubTicket=[NSObject new];
    __weak typeof(self) weakSelf=self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{ @autoreleasepool {
        BOOL applied=SGAutoDJOrderedClubEcho(before,after,[pending[@"index"] unsignedIntegerValue]);
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) owner=weakSelf;
            if (!owner || owner->_clubTicket!=ticket || owner->_clubInFlight!=pending) return;
            owner->_clubTicket=nil;
            if (applied) {
                owner->_clubEchoWire=after[@"setQueueSourceWire"];
                owner->_clubStatus=@"waiting-for-player-order";
            } else {
                owner->_clubStatus=@"unconfirmed"; owner->_clubInFlight=nil; owner->_clubLifetime=nil;
            }
            if (owner.clubOrderDidChange) owner.clubOrderDidChange();
        });
    } });
    return YES;
}

// Cache only the immutable native analysis bytes. Duration, queue ownership and
// pair-occurrence checks still run at the time a recipe is selected.
- (void)prepareUpcomingCandidates:(NSDictionary *)s now:(double)now {
    NSDictionary *queue=s[@"orderedQueueWitness"];
    NSArray *rows=queue[@"nextTracks"];
    NSArray *scope=@[s[@"sessionID"] ?: @"", s[@"contextURI"] ?: @""];
    if (![s[@"enabled"] boolValue] || ![s[@"playing"] boolValue] ||
        ![_aheadScope isEqual:scope]) {
        _aheadCandidates=nil;
        _aheadScope=scope;
    }
    if (![s[@"prefetchUpcomingTracks"] boolValue] || ![s[@"enabled"] boolValue] || ![s[@"playing"] boolValue] || !_transport ||
        ![scope[0] length] || ![scope[1] length] || ![rows isKindOfClass:NSArray.class] ||
        ![queue[@"currentURI"] isEqual:s[@"uri"]] || now-[queue[@"receivedAt"] doubleValue]>1) return;
    if (!_aheadCandidates) _aheadCandidates=[NSMutableDictionary dictionary];
    NSMutableDictionary<NSData *, NSArray *> *rowsByRequest=[NSMutableDictionary dictionary];
    for (NSUInteger i=1; i<MIN(rows.count,5u); i++) {
        NSDictionary *a=rows[i-1], *b=rows[i];
        if (![a[@"kind"] isEqual:@"track"] || ![b[@"kind"] isEqual:@"track"] ||
            ![a[@"structurallyComplete"] boolValue] || ![b[@"structurallyComplete"] boolValue]) break;
        NSData *request=SGAutoDJComputedTransitionsRequest(a[@"uri"],b[@"uri"],1,1,NULL);
        if (request) rowsByRequest[request]=@[a,b];
    }
    // Retain the newly promoted current pair while it is being consumed.
    NSData *current=SGAutoDJComputedTransitionsRequest(s[@"uri"],s[@"nextURI"],1,1,NULL);
    for (NSData *key in [_aheadCandidates.allKeys copy])
        if ((!rowsByRequest[key] && ![key isEqual:current]) ||
            [_aheadCandidates[key][@"expires"] doubleValue]<=now) [_aheadCandidates removeObjectForKey:key];
    for (NSData *key in rowsByRequest) {
        if (_aheadCandidates[key]) continue;
        NSObject *token=[NSObject new];
        NSMutableDictionary *entry=[@{@"token":token,@"expires":@(now+30)} mutableCopy];
        _aheadCandidates[key]=entry;
        NSArray *tracks=rowsByRequest[key];
        void (^prepareEdges)(NSString *,double)=self.prepareTrackEdges;
        if (prepareEdges) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
                for (NSDictionary *row in tracks) {
                    id duration=row[@"metadata"][@"duration"];
                    if ([duration isKindOfClass:NSString.class] || [duration isKindOfClass:NSNumber.class])
                        prepareEdges(row[@"uri"],[duration doubleValue]/1000.0);
                }
            });
        }
        __weak typeof(self) weakSelf=self;
        id life=[_transport callSingle:SGAutomixService method:@"GetComputedTransitions" payload:key onResponse:analysisCallback(^(NSData *data) {
            NSData *bytes=[data isKindOfClass:NSData.class] && data.length && data.length<=4*1024*1024 ? [data copy] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) owner=weakSelf;
                if (!owner || owner->_aheadCandidates[key][@"token"]!=token || !bytes) return;
                owner->_aheadCandidates[key]=@{@"bytes":bytes,@"expires":@(owner->_clock()+300)};
            });
        })];
        if (life) entry[@"lifetime"]=life;
    }
}
- (id)readCandidates:(NSData *)request response:(void (^)(NSData *))response {
    NSDictionary *entry=_aheadCandidates[request];
    if (entry[@"bytes"] && [entry[@"expires"] doubleValue]>_clock()) {
        response(entry[@"bytes"]);
        return nil;
    }
    return [_transport callSingle:SGAutomixService method:@"GetComputedTransitions" payload:request onResponse:analysisCallback(response)];
}

- (void)setTransport:(id<SGAutoDJNativeTransport>)transport {
    if (_transport == transport) return;
    [self invalidate]; _aheadCandidates=nil; _transport = transport;
}

// Read-only preparation is deliberately independent of how Play reached Spotify.
// It never acquires a lease, edits context, calls refresh or publishes a recipe.
// A missing native opt-in is NOT converted into permission by observing playback.
- (void)cancelEntryPreparation:(NSString *)reason {
    ++_entryGeneration; _entryPending=NO; _entryBinding=nil; _entryPlan=nil;
    _entryQueueRevision=nil; _entrySourceToken=nil;
    id<SGAutoDJNativeLifetime> life=_entryLifetime; _entryLifetime=nil;
    if([life respondsToSelector:@selector(cancel)]){
        if([life respondsToSelector:@selector(acquire)])[life acquire];[life cancel];
    }
    _entryReason=reason?:@"invalidated";
}
- (BOOL)entryPreparationStillBound:(NSDictionary *)s now:(double)now {
    if(!_entryPending || !isfinite(now) || now<_entryStartedAt || now>=_entryDeadline ||
       ![self eligible:s] || ![SGPair(s)isEqual:_entryBinding] || [self modeReady:s])return NO;
    NSDictionary *bound=SGVerifiedNativeSourceBounds(s,now);
    if(!bound || ![bound[@"token"]isEqual:_entrySourceToken])return NO;
    // A newer available queue is decisive; never hide an observed reorder behind
    // the older receipt retained by the read-only job. Absence grants no write.
    NSDictionary *queue=s[@"orderedQueueWitness"];
    if(queue && (![queue[@"queueRevision"]isEqual:_entryQueueRevision] ||
       ![SGAutoDJOrderedEntryPreviewAdmission(queue,s,now)[@"allowed"]isEqual:@YES]))return NO;
    return YES;
}
- (void)prepareEntryWithoutNativeMode:(NSDictionary *)s now:(double)now {
    if(SGAutoDJContextKindForURI(s[@"contextURI"])==SGAutoDJContextUnsupported){
        _entryReason=@"unsupported-actual-context";return;
    }
    if([s[@"loading"]boolValue]){_entryReason=@"waiting-source-ready";return;}
    NSDictionary *metadata=[s[@"contextMetadata"]isKindOfClass:NSDictionary.class]?s[@"contextMetadata"]:nil;
    if(!metadata || (metadata[SGModeKey] && ![metadata[SGModeKey]isEqual:@"auto"]) ||
       (metadata[@"automix.mode_on_tracks"] && ![metadata[@"automix.mode_on_tracks"]isEqual:@"true"])){
        _entryReason=@"explicit-or-unknown-context-mode-preserved";return;
    }
    NSDictionary *native=s[@"cachedContextFlags"];
    if([native[@"available"]isEqual:@YES] &&
       ([native[@"modeNone"]isEqual:@YES] || [native[@"modeMixed"]isEqual:@YES] ||
        [native[@"modeValueValid"]isEqual:@NO] || [native[@"modeOnTracksValueValid"]isEqual:@NO] ||
        ([native[@"modeOnTracksPresent"]isEqual:@YES]&&![native[@"modeOnTracksTrue"]isEqual:@YES]))){
        _entryReason=@"native-mode-veto-preserved";return;
    }
    if(_pending || _restoring || _autoActive || _autoDraining || _futureExclusive ||
       _ownedRecipe || _metadataToken || _modeOperation || _recipeCleanupOperation ||
       _firstRefreshCleanupDebt || _firstRefreshPending || _firstRefreshUnknown ||
       [[_recipes status][@"owned"]unsignedIntegerValue] || [[_modes status][@"owned"]unsignedIntegerValue]){
        _entryReason=@"waiting-existing-ownership";return;
    }
    NSDictionary *queue=s[@"orderedQueueWitness"];
    NSDictionary *admission=SGAutoDJOrderedEntryPreviewAdmission(queue,s,now);
    if(![admission[@"allowed"]isEqual:@YES]){_entryReason=admission[@"reason"];return;}
    NSDictionary *bounds=SGVerifiedNativeSourceBounds(s,now);
    if(!bounds){_entryReason=@"waiting-verified-source-bounds";return;}
    NSArray *attempt=@[SGPair(s),queue[@"queueRevision"]?:@"",[metadata copy]];
    // At most one completed/failed read-only attempt per pair/revision/policy.
    // Control invalidation or a new observed pair reopens preparation.
    if([_entryAttempt isEqual:attempt])return;
    if(!_transport){_entryReason=@"waiting-native-transport";return;}
    NSString *error=nil;
    NSArray *uris=@[s[@"uri"],s[@"nextURI"]];
    NSData *request=SGAutoDJMixabilityFetchRequest(uris,&error);
    if(!request){_entryReason=error?:@"mixability-request-unavailable";return;}
    _entryAttempt=attempt;_entryBinding=SGPair(s);_entrySourceToken=[bounds[@"token"]copy];
    _entryQueueRevision=[queue[@"queueRevision"]copy];_entryPlan=nil;
    _entryPending=YES;_entryStartedAt=now;_entryDeadline=now+8;_entryReason=@"read-only-mixability";
    NSUInteger generation=++_entryGeneration;__weak typeof(self)weak=self;
    id<SGAutoDJNativeLifetime> life=[_transport callSingle:@"spotify.mdata_esperanto.proto.MetadataService"
        method:@"Fetch" payload:request onResponse:^(NSData *data){
        NSData *bytes=[data isKindOfClass:NSData.class]&&data.length<=65536?[data copy]:nil;
        dispatch_async(dispatch_get_main_queue(),^{
            typeof(self)self=weak;if(!self || generation!=self->_entryGeneration || !self->_entryPending || ![self->_entryReason isEqual:@"read-only-mixability"])return;
            NSDictionary *fresh=self->_snapshot();double received=self->_clock();
            if(![self entryPreparationStillBound:fresh now:received]){[self cancelEntryPreparation:@"entry-read-superseded-or-late"];return;}
            self->_entryLifetime=nil;NSString *why=nil;
            if(!bytes || SGAutoDJMixabilityFetchReadiness(bytes,uris,&why)!=SGAutoDJMixabilityReady){
                self->_entryPending=NO;self->_entryReason=why?:@"native-mixability-unavailable";return;
            }
            [self analyzeReadOnlyEntry:fresh generation:generation];
        });
    }];
    if(_entryPending&&generation==_entryGeneration)_entryLifetime=life;
}
- (void)analyzeReadOnlyEntry:(NSDictionary *)s generation:(NSUInteger)generation {
    double now=_clock();NSDictionary *bounds=SGVerifiedNativeSourceBounds(s,now);
    if(!bounds || ![self entryPreparationStillBound:s now:now]){[self cancelEntryPreparation:@"entry-bounds-expired"];return;}
    NSString *error=nil;NSData *request=SGAutoDJComputedTransitionsRequest(s[@"uri"],s[@"nextURI"],1,1,&error);
    if(!request){_entryPending=NO;_entryReason=error?:@"native-analysis-unavailable";return;}
    _entryDeadline=fmin(_entryStartedAt+18,now+8);_entryReason=@"read-only-native-analysis";
    __weak typeof(self)weak=self;
    id<SGAutoDJNativeLifetime> life=[_transport callSingle:SGAutomixService method:@"GetComputedTransitions" payload:request onResponse:analysisCallback(^(NSData *data){
        NSData *bytes=[data isKindOfClass:NSData.class]&&data.length<=4*1024*1024?[data copy]:nil;
        dispatch_async(dispatch_get_main_queue(),^{
            typeof(self)self=weak;if(!self || generation!=self->_entryGeneration || !self->_entryPending || ![self->_entryReason isEqual:@"read-only-native-analysis"])return;
            NSDictionary *fresh=self->_snapshot();double received=self->_clock();
            if(!bytes || ![self entryPreparationStillBound:fresh now:received]){[self cancelEntryPreparation:@"entry-analysis-superseded-or-late"];return;}
            self->_entryLifetime=nil;self->_entryReason=@"read-only-planning";
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
                NSString *why=nil;
                BOOL exactAutoplay=SGHasExactAutoplayRecommendationPair(fresh,self->_clock());
#if SG_DRIVER
                NSDictionary *candidateAudit=nil;
                BOOL pin=[fresh[@"diagnosticRecipeSelectorEnabled"]isEqual:@YES];
                NSString *audition=SGText(fresh[@"diagnosticStyleAudition"]);
                id pinnedHash=fresh[@"diagnosticRecipeSelectorSHA256"];
                id expectedResponse=fresh[@"diagnosticExpectedNativeResponseSHA256"];
                NSDictionary *plan=nil;
                if(pin&&expectedResponse&&(!SGDiagnosticRecipeHashValid(expectedResponse)||
                    ![SGDiagnosticNativeResponseSHA256(bytes)isEqualToString:[expectedResponse lowercaseString]])){
                    why=@"Native response SHA256 changed since A/B candidate discovery";
                }else if(pin&&SGDiagnosticRecipeHashValid(pinnedHash)){
                    plan=SGDiagnosticPinnedStreamingPlan(bytes,fresh[@"uri"],fresh[@"nextURI"],
                        [bounds[@"outgoingSeconds"]doubleValue],[bounds[@"incomingSeconds"]doubleValue],
                        [fresh[@"position"]doubleValue],[fresh[@"blendSeconds"]doubleValue],SGPairSeed(fresh),0,
                        audition,pinnedHash,&why);
                }else if(pin){why=@"Pinned audition requires a valid exact recipe SHA256";}
                else if(exactAutoplay){
                    plan=SGAutoDJStreamingAutoplayDJPlanWithCandidateAudit(bytes,fresh[@"uri"],fresh[@"nextURI"],
                        [bounds[@"outgoingSeconds"]doubleValue],[bounds[@"incomingSeconds"]doubleValue],
                        [fresh[@"position"]doubleValue],[fresh[@"blendSeconds"]doubleValue],SGPairSeed(fresh),0,&candidateAudit,&why);
                }else{
                    plan=SGAutoDJStreamingDJPlanWithCandidateAudit(bytes,fresh[@"uri"],fresh[@"nextURI"],
                        [bounds[@"outgoingSeconds"]doubleValue],[bounds[@"incomingSeconds"]doubleValue],
                        [fresh[@"position"]doubleValue],[fresh[@"blendSeconds"]doubleValue],SGPairSeed(fresh),0,&candidateAudit,&why);
                }
#else
                NSDictionary *plan=exactAutoplay?
                    SGAutoDJStreamingAutoplayDJPlan(bytes,fresh[@"uri"],fresh[@"nextURI"],
                        [bounds[@"outgoingSeconds"]doubleValue],[bounds[@"incomingSeconds"]doubleValue],
                        [fresh[@"position"]doubleValue],[fresh[@"blendSeconds"]doubleValue],SGPairSeed(fresh),&why):
                    SGAutoDJStreamingDJPlan(bytes,fresh[@"uri"],fresh[@"nextURI"],
                        [bounds[@"outgoingSeconds"]doubleValue],[bounds[@"incomingSeconds"]doubleValue],
                        [fresh[@"position"]doubleValue],[fresh[@"blendSeconds"]doubleValue],SGPairSeed(fresh),&why);
#endif
                dispatch_async(dispatch_get_main_queue(),^{
                    typeof(self)self=weak;if(!self || generation!=self->_entryGeneration || !self->_entryPending || ![self->_entryReason isEqual:@"read-only-planning"])return;
                    NSDictionary *latest=self->_snapshot();double finished=self->_clock();
                    if(![self entryPreparationStillBound:latest now:finished]){[self cancelEntryPreparation:@"entry-plan-superseded-or-late"];return;}
                    BOOL previewReady=plan&&[plan[@"startAms"]doubleValue]/1000.-[latest[@"position"]doubleValue]>=8;
                    NSString *previewFailure=plan?(previewReady?nil:@"no-safe-cue-before-deadline"):(why?:@"No eligible native preview");
#if SG_DRIVER
                    NSMutableDictionary *archiveAudit=[candidateAudit mutableCopy];
                    if(archiveAudit){archiveAudit[@"plannerStatus"]=previewReady?@"read-only-preview-ready":@"read-only-preview-rejected";
                        archiveAudit[@"plannerFailureReason"]=previewFailure?:NSNull.null;}
                    NSDictionary *archiveTiming=@{@"requestKind":@"read-only-entry-preview",@"requestStatus":@"completed",
                        @"queueRevision":self->_entryQueueRevision?:NSNull.null,@"requestStartedAt":@(self->_entryStartedAt),
                        @"requestID":@(generation),@"sourceDurationToken":self->_entrySourceToken?:NSNull.null,
                        @"responseCompletedAt":@(finished),@"responseLagSeconds":@(finished-self->_entryStartedAt)};
                    SGArchiveNativePlanResponse(bytes,SGPlanOccurrence(latest,latest[@"uri"],latest[@"uid"],latest[@"nextURI"],latest[@"nextUID"]),
                        @"read-only-entry-preview",previewFailure,archiveAudit,archiveTiming);
#endif
                    self->_entryPending=NO;
                    if(!previewReady){
                        self->_entryReason=previewFailure?:@"no-safe-cue-before-deadline";return;
                    }
                    NSMutableDictionary *evidence=[plan mutableCopy];[evidence removeObjectForKey:@"recipe"];
                    evidence[@"readOnly"]=@YES;evidence[@"publicationAuthorized"]=@NO;
                    evidence[@"rendererVerified"]=@NO;evidence[@"queueRevision"]=self->_entryQueueRevision;
                    evidence[@"sourceDurationToken"]=self->_entrySourceToken;
                    evidence[@"pairOccurrence"]=SGPlanOccurrence(latest,latest[@"uri"],latest[@"uid"],latest[@"nextURI"],latest[@"nextUID"]);
                    self->_entryPlan=[evidence copy];self->_entryReason=@"plan-ready-native-activation-and-restoration-unverified";
                    // Never forward this preview to publish:. The normal path must
                    // acquire fresh mode/queue/bounds and calculate again.
                });
            });
        });
    })];
    if(_entryPending&&generation==_entryGeneration)_entryLifetime=life;
}
- (NSDictionary *)entryFlowStatus:(NSDictionary *)s now:(double)now {
    NSString *reason=_entryReason?:@"observing-playback";
    NSString *classification=@"blocked";
    SGAutoDJContextKind kind=SGAutoDJContextKindForURI(s[@"contextURI"]);
    if(![s[@"enabled"]boolValue])reason=@"master-off";
    else if(kind==SGAutoDJContextUnsupported)reason=@"unsupported-actual-spotify-context";
    else if(!SGText(s[@"nextURI"]).length || !SGText(s[@"nextUID"]).length){
        reason=@"next-occurrence-not-exposed-native-fallback";classification=@"native-fallback";
    }else if([self modeReady:s]){
        NSDictionary *gate=SGAutoDJOrderedCurrentPairAdmission(s[@"orderedQueueWitness"],s,now);
        reason=gate[@"reason"];classification=[gate[@"allowed"]isEqual:@YES]?@"normal-guarded-runtime":@"blocked";
    }else if(_entryPending)classification=@"read-only-preparation";
    return @{@"classification":classification,@"reason":reason?:@"awaiting-proof",
        @"actualContextURI":SGText(s[@"contextURI"]),@"sessionID":SGText(s[@"sessionID"]),
        @"currentIdentity":@[SGText(s[@"uri"]),SGText(s[@"uid"])],
        @"nextIdentity":@[SGText(s[@"nextURI"]),SGText(s[@"nextUID"])],
        @"entryOriginRequired":@NO,@"spotifyOrderPreserved":@YES,
        @"readOnlyPending":@(_entryPending),@"readOnlyPlan":_entryPlan?:@{},
        @"deviceAudioVerified":@NO};
}

- (BOOL)eligible:(NSDictionary *)s {
    return [s[@"metadata"] isKindOfClass:NSDictionary.class] && [s[@"nextMetadata"] isKindOfClass:NSDictionary.class] &&
        [s[@"enabled"] boolValue] && [s[@"localOutput"] boolValue] && [s[@"playing"] boolValue] &&
        ![s[@"paused"] boolValue] && ![s[@"repeatingTrack"] boolValue] && SGHasIdentity(s) &&
        isfinite([s[@"position"] doubleValue]) && [s[@"position"] doubleValue] >= 0 &&
        isfinite([s[@"duration"] doubleValue]) && [s[@"duration"] doubleValue] > 0 &&
        fabs([s[@"speed"] doubleValue] - 1) < .001;
}

// A pause is a temporary transport state, not a change to the admitted pair.
// Keep only a pair the player layer independently latched while it was ready
// before overlap. The marker is exact to both occurrences and this control
// epoch; queue based autoplay still has to reacquire a fresh witness on resume.
- (BOOL)canHoldReadyPairWhilePaused:(NSDictionary *)s {
    NSDictionary *held=[s[@"pauseResumeReadyPair"] isKindOfClass:NSDictionary.class]?
        s[@"pauseResumeReadyPair"]:nil;
    BOOL paused=[s[@"paused"]isEqual:@YES];
    BOOL resumeAudioPending=[s[@"playing"]isEqual:@YES];
    if(!held||![s[@"enabled"]isEqual:@YES]||(!paused&&!resumeAudioPending)||[s[@"loading"]isEqual:@YES]||
       [s[@"repeatingTrack"]isEqual:@YES]||fabs([s[@"speed"]doubleValue]-1)>=.001||
       ![held[@"uri"]isEqual:s[@"uri"]]||![held[@"uid"]isEqual:s[@"uid"]]||
       ![held[@"sessionID"]isEqual:s[@"sessionID"]]||![held[@"playbackID"]isEqual:s[@"playbackID"]]||
       ![held[@"contextURI"]isEqual:s[@"contextURI"]]||![held[@"nextURI"]isEqual:s[@"nextURI"]]||
       ![held[@"nextUID"]isEqual:s[@"nextUID"]]||
       ![held[@"controlRevision"]isEqual:s[@"controlRevision"]])return NO;
    NSDictionary *context=[s[@"contextMetadata"]isKindOfClass:NSDictionary.class]?s[@"contextMetadata"]:@{};
    NSDictionary *trackMetadata=[s[@"metadata"]isKindOfClass:NSDictionary.class]?s[@"metadata"]:@{};
    if((context[SGModeKey]&&![context[SGModeKey]isEqual:@"auto"])||
       (context[@"automix.mode_on_tracks"]&&![context[@"automix.mode_on_tracks"]isEqual:@"true"])||
       (trackMetadata[SGModeKey]&&![trackMetadata[SGModeKey]isEqual:@"auto"]))return NO;
    NSDictionary *native=[s[@"cachedContextFlags"]isKindOfClass:NSDictionary.class]?s[@"cachedContextFlags"]:@{};
    NSDictionary *nativeStatus=[s[@"nativeContextPolicy"]isKindOfClass:NSDictionary.class]?s[@"nativeContextPolicy"]:@{};
    double nativeAge=[nativeStatus[@"ageSeconds"]doubleValue];
    BOOL exactFreshNative=isfinite(nativeAge)&&nativeAge>=0&&nativeAge<1.0&&
        [native[@"available"]isEqual:@YES]&&[native[@"contextURIMatches"]isEqual:@YES]&&
        [native[@"sourceRecordMatches"]isEqual:@YES]&&[native[@"sessionID"]isEqual:s[@"sessionID"]]&&
        [native[@"contextURI"]isEqual:s[@"contextURI"]]&&[native[@"trackURI"]isEqual:s[@"uri"]]&&
        [native[@"trackUID"]isEqual:s[@"uid"]]&&[native[@"controlEpoch"]isEqual:s[@"controlRevision"]];
    if(exactFreshNative&&([native[@"modeNone"]isEqual:@YES]||[native[@"modeMixed"]isEqual:@YES]||
       ([native[@"modeOnTracksPresent"]isEqual:@YES]&&![native[@"modeOnTracksTrue"]isEqual:@YES])||
       [native[@"modeValueValid"]isEqual:@NO]||[native[@"modeOnTracksValueValid"]isEqual:@NO]))return NO;
    BOOL pairBound=SGSamePair(s,_pair);
    BOOL ownedPlan=pairBound&&_plan&&_ownedRecipe.length&&_acknowledged&&_observed&&!_pending&&!_restoring&&
        [_ownedOccurrence isEqual:SGOccurrence(s)]&&
        !_restoreNeeded&&[_ownedRecipe isEqual:SGText(_plan[@"recipe"])];
    NSDictionary *receipt=_autoplayNativeReceipt;
    NSDictionary *receiptOccurrence=[receipt[@"occurrence"]isKindOfClass:NSDictionary.class]?receipt[@"occurrence"]:@{};
    NSString *technique=SGText(receipt[@"technique"]);
    BOOL appliedReceipt=[receipt[@"state"]isEqual:@"applied"]&&
        ![receipt[@"auditionOnly"]isEqual:@YES]&&
        technique.length&&![technique isEqual:@"conservative-fallback"]&&![technique isEqual:@"crossfade"]&&
        isfinite([receipt[@"startAms"]doubleValue])&&[receipt[@"startAms"]doubleValue]>0&&
        isfinite([receipt[@"durationMs"]doubleValue])&&[receipt[@"durationMs"]doubleValue]>0&&
        [receiptOccurrence isEqual:SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"])];
    return ownedPlan||appliedReceipt;
}

- (BOOL)modeReady:(NSDictionary *)s {
    if(s[@"contextMetadata"] && ![s[@"contextMetadata"]isKindOfClass:NSDictionary.class])return NO;
    NSDictionary *metadata = [s[@"contextMetadata"] isKindOfClass:NSDictionary.class] ? s[@"contextMetadata"] : @{};
    NSString *mode = SGText(metadata[SGModeKey]);
    id stateOptIn=metadata[@"automix.mode_on_tracks"];
    BOOL stateExplicitOptIn=stateOptIn!=nil;
    BOOL optedIn = [stateOptIn isEqual:@"true"];
    NSDictionary *native = [s[@"cachedContextFlags"] isKindOfClass:NSDictionary.class] ? s[@"cachedContextFlags"] : @{};
    NSDictionary *policyStatus=[s[@"nativeContextPolicy"]isKindOfClass:NSDictionary.class]?s[@"nativeContextPolicy"]:@{};
    double nativeAge=[policyStatus[@"ageSeconds"]doubleValue];
    BOOL nativeBound = isfinite(nativeAge)&&nativeAge>=0&&nativeAge<1.0&&
        [native[@"available"] isEqual:@YES] && [native[@"contextURIMatches"] isEqual:@YES] &&
        [native[@"localMode"] isEqual:@YES] && [native[@"sourceRecordMatches"] isEqual:@YES] &&
        [native[@"sessionID"] isEqual:s[@"sessionID"]] && [native[@"contextURI"] isEqual:s[@"contextURI"]] &&
        [native[@"trackURI"] isEqual:s[@"uri"]] && [native[@"trackUID"] isEqual:s[@"uid"]] &&
        [native[@"controlEpoch"] isEqual:s[@"controlRevision"]];
    BOOL nativeIdentity=nativeBound&&[native[@"modeOnTracksValueValid"]isEqual:@YES]&&[native[@"modeValueValid"]isEqual:@YES];
    BOOL explicitStateConflict=stateExplicitOptIn&&!optedIn;
    BOOL explicitNativeConflict=nativeBound&&
        (([native[@"modeOnTracksPresent"] isEqual:@YES]&&![native[@"modeOnTracksTrue"] isEqual:@YES])||
         [native[@"modeOnTracksValueValid"] isEqual:@NO]||[native[@"modeNone"] isEqual:@YES]||
         [native[@"modeMixed"] isEqual:@YES]||[native[@"modeValueValid"] isEqual:@NO]);
    if(explicitStateConflict||explicitNativeConflict)return NO;
    BOOL nativeAllowed = nativeIdentity && [native[@"modeOnTracksTrue"] isEqual:@YES] &&
        ![native[@"modeNone"] isEqual:@YES] && ![native[@"modeMixed"] isEqual:@YES];
    // Explicit state-level none/mixed remains a veto. Native cached Context proof
    // supplies opt-in only when Spotify's state projection omits those flags.
    if(metadata[SGModeKey] && ![metadata[SGModeKey] isEqual:@"auto"])return NO;
    (void)mode;
    // The user's explicit Smart AutoDJ master and automatic scheduling choice
    // permits per-track preparation when Spotify omits context opt-in. This is
    // app policy, not a fabricated native source-record or renderer proof.
    BOOL userAutomaticOptIn=[s[@"enabled"]isEqual:@YES]&&[self automaticWanted:s];
#if SG_DRIVER
    // Explicit diagnostic fixture remains driver-only and never affects production.
    BOOL diagnosticOptIn=[s[@"diagnosticUnflaggedContextProbe"]boolValue];
#else
    BOOL diagnosticOptIn=NO;
#endif
    return optedIn||nativeAllowed||userAutomaticOptIn||diagnosticOptIn;
}

// This admits selection inside a player request only. Queue writes still require
// a fresh ordered receipt. Preserve edited playlists and explicit opt-outs.
- (BOOL)canUsePlayerMenuForSnapshot:(NSDictionary *)s {
    if (![s[@"currentPairOnly"] isEqual:@YES] || ![self eligible:s] || ![self modeReady:s] ||
        _pending || _restoring || _ownedRecipe || _modeOperation || _queueChangePending ||
        _autoActive || _futureExclusive || _restoreNeeded || [s[@"loading"] boolValue] ||
        [s[@"sleepTimerActive"] boolValue] || [s[@"sing"] boolValue] ||
        SGAutoDJContextKindForURI(s[@"contextURI"]) == SGAutoDJContextUnsupported ||
        [s[@"uid"] hasPrefix:@"automix_preview_"] || [s[@"nextUID"] hasPrefix:@"automix_preview_"] ||
        [s[@"uri"] isEqual:s[@"nextURI"]] || [s[@"uid"] isEqual:s[@"nextUID"]]) return NO;
    for (NSDictionary *map in @[s[@"metadata"],s[@"nextMetadata"]]) {
        if (map[SGTransactionKey] || (map[SGModeKey] && ![map[SGModeKey] isEqual:@"auto"]) ||
            map[@"automix.transition_uri"] || map[SGRecipeKey]) return NO;
    }
    return YES;
}

- (void)clearOwnership {
    _ownedRecipe = nil; _priorValues = nil; _restoreValues=_publicationValues=nil; _ownedOccurrence = nil;
    _ownedObserved = _restoreNeeded = _restoreAcknowledged = _ownedModeConsumed = NO;
    _finalReadRequested = _stagedRebindAttempted = _stagedRebindPending = NO;
    _outgoingAckGeneration = _stagedPostAckEmptyReads = _stagedLastEmptyGen = 0;
}

- (NSString *)outgoingSettlementState {
    if (_ownedObserved && _acknowledged && _ownedRecipe) return @"applied-confirmed";
    if (_stagedRebindPending) return @"rebinding";
    if (_acknowledged && _ownedRecipe && !_ownedObserved) return @"acknowledged-unapplied";
    if (_pending && _ownedRecipe && !_responseReceived) return @"submitted";
    return @"idle";
}

- (BOOL)matchesPrior:(NSDictionary *)metadata {
    // Pre-publication values can differ from original restore values: promoted B
    // already carries our auto mode, while a first outgoing A may still be unset.
    NSDictionary *prior = _restoreValues ?: (!_ownedObserved ? _publicationValues : nil) ?: _priorValues;
    return !metadata[SGTransactionKey] && [(metadata[SGRecipeKey] ?: NSNull.null) isEqual:prior[SGRecipeKey]] &&
        ([(metadata[SGModeKey] ?: NSNull.null) isEqual:prior[SGModeKey]] ||
         (_ownedModeConsumed && !metadata[SGModeKey] && [prior[SGModeKey] isEqual:@"auto"]));
}

- (void)reconcileOwnership:(NSDictionary *)s {
    if (!_ownedRecipe) return;
    // During the receipt-bound B release, C0's current A map is the ownership
    // source. The player projection can still show the pre-publication recipe
    // while the B mode SET invalidates GetQueue; do not treat that projection
    // lag as a native override or cancel the one admitted B operation.
    if(_firstPairModeReleasePending&&[_firstRefreshBinding isEqual:SGPair(s)]&&
       [_ownedOccurrence isEqual:SGOccurrence(s)]&&!SGFreshOrderedCurrentMap(s,_clock()))return;
    if (![SGOccurrence(s) isEqual:_ownedOccurrence]) {
        // Spotify makes the incoming source current at overlap entry. Preserve
        // only a qualified natural promotion's observed outgoing plan for UI;
        // never rewrite a player clock or infer a renderer acknowledgement.
        if (_acknowledged && _ownedObserved && !_restoring && !_restoreNeeded && _plan && _pair.count>=5 &&
            [self eligible:s] && [self modeReady:s] && [s[@"uri"]isEqual:_pair[1]] && [s[@"uid"]isEqual:_pair[2]] &&
            [s[@"sessionID"]isEqual:_ownedOccurrence[2]] && [s[@"contextURI"]isEqual:_ownedOccurrence[4]] &&
            [s[@"controlRevision"]isEqual:_pair[4]]) {
            double duration=[_plan[@"durationMs"]doubleValue];
            if([_plan[@"isBeatmatched"]boolValue])duration*=[_plan[@"speedB"]doubleValue]/[_plan[@"speedA"]doubleValue];
            if(isfinite(duration)&&duration>0)_mixingPresentation=@{@"uri":s[@"uri"],@"uid":s[@"uid"],
                @"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"playbackID":s[@"playbackID"],
                @"controlRevision":s[@"controlRevision"],@"startMilliseconds":_plan[@"startBms"],@"durationMilliseconds":@(duration)};
        }
        if (_restoring) [self cancelWork];
        [self clearOwnership]; return;
    }
    NSDictionary *orderedCurrent = SGFreshOrderedCurrentMap(s,_clock());
    NSDictionary *metadata = orderedCurrent ?: SGCurrentRefreshWholeMap(s[@"metadata"]) ?: @{};
    if (_restoreAcknowledged && [self matchesPrior:metadata]) {
        // A reserved recipe restoration is settled by its exact lease receipt,
        // never by dropping the token before that lease sees the complete echo.
        if(_currentRestoreRecipeToken)return;
        _pending = _restoring = NO; _currentRestoreRecipeToken=nil;
        BOOL finish=[_metadataKind isEqual:@"recipe-restore"];
        [self clearOwnership];
        if(finish)[self finishMetadataTransaction];
        return;
    }
    if ([metadata[SGRecipeKey] isEqual:_ownedRecipe] && (!metadata[SGModeKey] || [metadata[SGModeKey] isEqual:@"auto"])) {
        if (!metadata[SGTransactionKey]) {
            _ownedObserved = YES;
            if(!metadata[SGModeKey])_ownedModeConsumed=YES;
            if (_acknowledged && !_restoring && !_modeOperation && !_recipeCleanupOperation && !_fetching
                && !_autoPending
                ) {
                _pending=NO; _outgoingModeToken=_outgoingRecipeToken=nil;
                if ([_metadataKind isEqual:@"recipe"]) [self finishMetadataTransaction];
            }
        }
        return;
    }
    // A nonce-bearing cached publication is not an authoritative override/echo.
    if (metadata[SGTransactionKey]) return;
    if ([self matchesPrior:metadata] && (_restoreValues || _restoreAcknowledged || !_ownedObserved)) {
        // Before first observation this can be subscription lag. After restoration ACK it is
        // the expected restored baseline; wait for this echo before capturing another baseline.
        if (_restoreAcknowledged) [self clearOwnership];
        return;
    }
    // A future queue echo can be promoted after Spotify has already consumed
    // the recipe key. Use the ordered current row to settle that ownership.
    // The future publisher validates the incoming row separately when writing
    // its recipe. Its timing projection can lag the current recipe removal.
    if(_autoActive&&_autoEntryConstraint&&_acknowledged&&[_autoCurrent[@"plan"]isEqual:_plan]&&
       !_restoring&&!_restoreNeeded&&!metadata[SGRecipeKey]&&_priorValues[SGRecipeKey]==NSNull.null&&
       (!metadata[SGModeKey]||[metadata[SGModeKey]isEqual:@"auto"])&&[_pair isEqual:SGPair(s)]){
        if(!orderedCurrent)return;
        if([orderedCurrent[@"audio.fade_out_start_time"]isEqual:[_plan[@"startAms"] stringValue]]&&
           [orderedCurrent[@"audio.fade_out_duration"]isEqual:[_plan[@"durationMs"] stringValue]])return;
    }
    // Once our keys have been observed, any replacement (including a mode-only change) belongs
    // to the native player/user. Do not restore over it or immediately submit over the override.
    _lastOwnershipMismatch=@{@"recipeEqualsOwned":@([metadata[SGRecipeKey] isEqual:_ownedRecipe]),
        @"recipeEqualsBaseline":@([(metadata[SGRecipeKey] ?: NSNull.null) isEqual:_priorValues[SGRecipeKey]]),
        @"recipePresent":@(metadata[SGRecipeKey]!=nil),@"mode":metadata[SGModeKey] ?: @"(absent)",
        @"noncePresent":@(metadata[SGTransactionKey]!=nil),@"acknowledged":@(_acknowledged),
        @"orderedCurrentFresh":@(orderedCurrent!=nil),
        @"expectedOutgoingCueMs":_plan[@"startAms"]?:NSNull.null,
        @"expectedOutgoingDurationMs":_plan[@"durationMs"]?:NSNull.null,
        @"orderedOutgoingCueMs":orderedCurrent[@"audio.fade_out_start_time"]?:NSNull.null,
        @"orderedOutgoingDurationMs":orderedCurrent[@"audio.fade_out_duration"]?:NSNull.null,
        @"ownedObserved":@(_ownedObserved),@"restoring":@(_restoring)};
    [self cancelWork]; [self clearOwnership];
    _plan = nil; _acknowledged = _observed = NO; _suppressedPair = SGPair(s);
    if (s[@"searchFallbackStart"] && ![_lastOwnershipMismatch[@"ownedObserved"] boolValue] &&
        ![_lastOwnershipMismatch[@"recipePresent"] boolValue]) {
        [self note:@"fallback" detail:@"Outgoing recipe never appeared before ownership changed"];
    } else {
        [self note:@"native-override" detail:@"Spotify changed this pair's transition; preserving its replacement"];
    }
}

- (void)restoreIfOwned:(NSDictionary *)s {
    if (!_ownedRecipe || _restoring || _restoreAcknowledged || !_transport) return;
    NSDictionary *current = [s[@"metadata"] isKindOfClass:NSDictionary.class] ? s[@"metadata"] : @{};
    if (![SGOccurrence(s) isEqual:_ownedOccurrence]) {
        [self clearOwnership]; return;
    }
    if (![current[SGRecipeKey] isEqual:_ownedRecipe] ||
        (current[SGModeKey] && ![current[SGModeKey] isEqual:@"auto"])) {
        // The command can be acknowledged before the state subscription publishes its metadata.
        // Retain ownership while that same occurrence still shows the original values. Forget it
        // only after an actual superseding edit or a different occurrence; never restore onto B.
        if (_ownedObserved || ![self matchesPrior:current]) {
            [self clearOwnership]; return;
        }
        // A cancelled write can have never applied. Confirming the clean baseline
        // through the lease is a no-op recipe write, settled by its own ACK+echo.
    }
    if (_clock() < _retryAt) return;
    NSString *canonicalBlock=SGCanonicalWriteBlock(s,s[@"uri"],s[@"uid"],_clock());
    if(canonicalBlock){[self note:@"cleanup-pending" detail:canonicalBlock];return;}
    NSString *reservationError;
    NSDictionary *restoration=[_recipes restorationOperationForTrack:SGLeaseTrack(s,NO) error:&reservationError];
    if(reservationError){[self note:@"cleanup-pending" detail:reservationError];return;}
    _currentRestoreRecipeToken=restoration[@"operationID"];
    NSMutableDictionary *metadata = [restoration ? restoration[@"metadata"] : current mutableCopy];
    NSMutableDictionary *restore=[_priorValues mutableCopy];
    // Recipe and mode ownership settle separately. Keep an owned auto until its
    // conditional ModeLease cleanup (including while off) can receive its own echo.
    if ([_modes priorModeForOwnedTrack:SGLeaseTrack(s,NO)]) restore[SGModeKey]=@"auto";
    _restoreValues=[restore copy];
    for (NSString *key in @[SGRecipeKey, SGModeKey]) {
        id value = _restoreValues[key];
        if (value && value != NSNull.null) metadata[key] = value;
        else [metadata removeObjectForKey:key];
    }
    NSString *error;
    NSDictionary *prepared=[self prepareMetadata:metadata snapshot:s uri:s[@"uri"] uid:s[@"uid"] kind:@"recipe-restore" error:&error];
    NSData *request = prepared ? SGAutoDJContextTrackUpdateRequest(s[@"sessionID"], s[@"uri"], s[@"uid"], prepared, &error) : nil;
    if (!request) {
        if(_currentRestoreRecipeToken)[_recipes completeOperationID:_currentRestoreRecipeToken outcome:SGAutoDJRecipeLeaseRejected];
        _currentRestoreRecipeToken=nil;
        [self finishMetadataTransaction];
        [self note:@"cleanup-pending" detail:error ?: @"Waiting for a native Context restoration"]; return;
    }
    _restoring = YES; NSUInteger generation = _generation, requestID = ++_requestID;
    _responseReceived = NO;
    _pending = YES; _deadline = _clock() + 8;
    [self bindMetadataRestoration:restoration leaseKind:@"recipe" metadataKind:@"recipe-restore"];
    __weak typeof(self) weak = self;
    _lifetime = [self callPlayerMethod:@"UpdateContextTrack" payload:request response:^(NSData *data) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weak;
            if (!self || generation != self->_generation || requestID != self->_requestID ||
                !self->_pending || self->_responseReceived || ![data isKindOfClass:NSData.class]) return;
            if (self->_clock() >= self->_deadline) { [self tick]; return; }
            self->_responseReceived = YES;
            self->_lifetime = nil;
            NSString *failure;
            if (!SGAutoDJContextUpdateSucceeded(data, &failure)) {
                self->_pending = self->_restoring = NO;
                if(self->_currentRestoreRecipeToken)[self->_recipes completeOperationID:self->_currentRestoreRecipeToken outcome:SGAutoDJRecipeLeaseRejected];
                self->_currentRestoreRecipeToken=nil;
                self->_retryAt = self->_clock() + 10;
                [self note:@"restore-retry" detail:failure];
                return;
            }
            if(self->_currentRestoreRecipeToken)[self->_recipes completeOperationID:self->_currentRestoreRecipeToken outcome:SGAutoDJRecipeLeaseAcknowledged];
            self->_restoreAcknowledged = YES;
            if([self finishRestoredMetadataTransaction])return;
            // State publication may lag the ACK. Retain the baseline until its echo, so an
            // enabled replan cannot accidentally save our previous recipe as the original.
            [self reconcileOwnership:self->_snapshot()];
            if(generation!=self->_generation || requestID!=self->_requestID)return;
            BOOL enabled = [self->_snapshot()[@"enabled"] boolValue];
            [self note:enabled ? @"restoring" : @"off"
                  detail:enabled ? @"Restored the previous transition; waiting for native state before replanning" :
                                   @"Restored the outgoing track's previous transition"];
        });
    }];
}

// A 9.2.4 track station materializes recommendations in the ordered queue.
 // Bind the edit to the same admission used by planning and to NEXT[0].
static BOOL SGPortableQueueTarget(NSDictionary *s, NSDictionary *row, double now) {
    NSDictionary *queue=s[@"orderedQueueWitness"];
    if (!row || ![queue[@"setQueueSourceWire"] isKindOfClass:NSData.class] ||
        ![row[@"initialSegment"] isEqual:@YES]) return NO;
    NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(queue,s,now);
    if (![admission[@"allowed"] isEqual:@YES]) return NO;
    if ([row[@"provider"] isEqual:@"queue"]) return SGManualQueueNextAdmission(row,s,now);
    if ([row[@"provider"] isEqual:@"context"])
        return SGAutoDJContextIsCatalogue(SGAutoDJContextKindForURI(s[@"contextURI"])) &&
            [queue[@"currentProvider"] isEqual:@"context"] && [row[@"complete"] isEqual:@YES];
    return [row[@"provider"] isEqual:@"autoplay"] && [row[@"structurallyComplete"] isEqual:@YES] &&
        (([admission[@"manualCurrentVerified"] isEqual:@YES] &&
          [admission[@"providerPolicy"] isEqual:@"manual-current-to-autoplay-next-zero-v1"]) ||
         SGRecommendationPublicationAdmitted(admission) ||
         [admission[@"providerPolicy"] isEqual:@"catalogue-autoplay-next-zero-v1"]);
}

- (NSDictionary *)retryInterruptedPortableMode:(NSDictionary *)s now:(double)now {
    NSDictionary *ack=_portableIncomingAck;
    if (!ack || ![s[@"currentPairOnly"] isEqual:@YES] ||
        ![ack[@"pair"] isEqual:SGLiveEchoReadPairKey(s)]) return nil;
    NSDictionary *queue=s[@"orderedQueueWitness"];
    NSDictionary *row=SGFreshOrderedNextRow(s,now);
    // Wait out the original echo window even if a pause cancelled it early.
    // Only a newly fetched NEXT[0] can authorize a new revision-bound request.
    if (!row || [queue[@"receivedAt"] doubleValue]<[ack[@"deadline"] doubleValue] ||
        [queue[@"acceptedGeneration"] unsignedLongLongValue]<=[ack[@"generation"] unsignedLongLongValue] ||
        ![row[@"canonicalMode"] isEqual:@"absent"] || !SGPortableQueueTarget(s,row,now)) return nil;
    NSDictionary *retry=[_modes retryUnobservedIncomingOperation:ack[@"operation"]];
    if (!retry) return nil;
    _portableIncomingAck=nil;
    NSMutableDictionary *result=[retry mutableCopy];
    result[@"orderedRetry"]=@YES;
    return result;
}

- (BOOL)beginModeOperation:(NSDictionary *)operation snapshot:(NSDictionary *)s {
    if (!operation || _pending || !_transport) return NO;
    NSString *error=nil;
    NSString *kind=[operation[@"kind"] isEqual:@"restore"] ? @"mode-restore" : @"mode-set";
    NSString *method=@"UpdateContextTrack";
    NSData *request=nil;
    // 9.2.4 ACKs a context-track edit without applying it to the materialized
    // playlist row. Use the player's revision-bound queue command for that
    // exact NEXT[0] only. Never reconstruct a row from the player projection.
    if ([s[@"currentPairOnly"] isEqual:@YES] &&
        [operation[@"uri"] isEqual:s[@"nextURI"]] && [operation[@"uid"] isEqual:s[@"nextUID"]] &&
        [operation[@"sessionID"] isEqual:s[@"sessionID"]] && [operation[@"contextURI"] isEqual:s[@"contextURI"]]) {
        double at=_clock();
        NSDictionary *receipt=s[@"orderedQueueWitness"];
        NSDictionary *incoming=SGFreshOrderedNextRow(s,at);
        BOOL restoring=[kind isEqual:@"mode-restore"];
        if (SGPortableQueueTarget(s,incoming,at) &&
            [incoming[@"canonicalMode"] isEqual:restoring ? @"auto" : @"absent"]) {
            method=@"SetQueue";
            NSDictionary *target=@{@"role":@"next",@"rawIndex":@0,@"uri":operation[@"uri"],@"uid":operation[@"uid"],
                @"expectedMetadata":incoming[@"metadata"],@"replacementMetadata":operation[@"metadata"]};
            request=SGAutoDJOrderedQueueMutationRequest(receipt[@"setQueueSourceWire"],nil,s[@"uri"],s[@"uid"],
                receipt[@"queueRevision"],restoring ? SGAutoDJQueueRestoreOwnedFields : SGAutoDJQueuePublishIncomingMode,
                target,restoring ? @{SGModeKey:@"auto"} : nil,&error);
            if (request) {
                NSDictionary *live=_snapshot();
                NSDictionary *latest=live[@"orderedQueueWitness"];
                if (!SGSamePair(live,SGPair(s)) || ![SGFreshOrderedNextRow(live,_clock()) isEqual:incoming] ||
                    ![latest[@"acceptedGeneration"] isEqual:receipt[@"acceptedGeneration"]] ||
                    ![latest[@"setQueueSourceWire"] isEqual:receipt[@"setQueueSourceWire"]] ||
                    (!restoring && (![self eligible:live] || ![self modeReady:live]))) {
                    request=nil; error=@"Queue changed during incoming mode preparation";
                }
            }
        }
    }
#if SG_DRIVER
    double now=_clock();
    NSDictionary *queue=s[@"orderedQueueWitness"];
    NSDictionary *row=SGFreshOrderedNextRow(s,now);
    BOOL manualNext=[row[@"providerPolicy"]isEqual:@"manual-current-pair-experiment"]&&
        [row[@"uri"]isEqual:operation[@"uri"]]&&[row[@"uid"]isEqual:operation[@"uid"]];
    if(manualNext){
        method=@"SetQueue";
        request=SGAutoDJOrderedQueueModeRequest(queue[@"setQueueSourceWire"],s[@"uri"],s[@"uid"],
            queue[@"queueRevision"],operation[@"uri"],operation[@"uid"],
            row[@"metadata"],operation[@"metadata"],&error);
    }
#endif
    if([method isEqual:@"UpdateContextTrack"] && ![operation[@"orderedRetry"] boolValue]){
        NSDictionary *metadata=[self prepareMetadata:operation[@"metadata"] snapshot:s
            uri:operation[@"uri"] uid:operation[@"uid"] kind:kind error:&error];
        if(metadata)request=SGAutoDJContextTrackUpdateRequest(operation[@"sessionID"],
            operation[@"uri"],operation[@"uid"],metadata,&error);
    }
    if(!request) {
        [_modes completeOperationID:operation[@"operationID"] outcome:SGAutoDJModeLeaseRejected];
        [self finishMetadataTransaction];
        _retryAt=_clock()+10; [self note:@"fallback" detail:error ?: @"Could not prepare incoming AutoDJ mode"]; return NO;
    }
    _modeOperation=operation; _modeAcknowledged=NO; _modeRestoreAckEpoch=nil; _pending=YES; _restoring=[kind isEqual:@"mode-restore"];
    _deadline=_clock()+8; _responseReceived=NO; ++_requests;
    BOOL captureQueueAck=[method isEqual:@"SetQueue"] && !_restoring &&
        ![operation[@"orderedRetry"] boolValue] && [s[@"currentPairOnly"] isEqual:@YES];
    NSNumber *queueGeneration=captureQueueAck ? SGCanonicalEpoch(s[@"orderedQueueWitness"],@"acceptedGeneration") : nil;
    NSArray *queuePair=queueGeneration ? SGLiveEchoReadPairKey(s) : nil;
    NSUInteger generation=_generation, requestID=++_requestID;
    if([kind isEqual:@"mode-restore"])[self bindMetadataRestoration:operation leaseKind:@"mode" metadataKind:kind];
    [self note:_restoring ? @"cleanup-pending" : @"preparing-incoming" detail:_restoring ? @"Restoring owned AutoDJ modes" :
        ([method isEqual:@"SetQueue"] ? @"Preparing the exact upcoming queue row" : @"Preparing the incoming song for native mixing")];
    __weak typeof(self) weak=self;
    _lifetime=[self callPlayerMethod:method payload:request response:^(NSData *data) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self=weak;
            if(!self || generation!=self->_generation || requestID!=self->_requestID || !self->_modeOperation || self->_responseReceived) return;
            if(self->_clock()>=self->_deadline){[self tick];return;}
            self->_responseReceived=YES; self->_lifetime=nil; NSString *failure;
            BOOL ack=[data isKindOfClass:NSData.class] && SGAutoDJContextUpdateSucceeded(data,&failure);
            [self->_modes completeOperationID:operation[@"operationID"] outcome:ack ? SGAutoDJModeLeaseAcknowledged : SGAutoDJModeLeaseRejected];
            if(!ack) {
                self->_modeOperation=nil; self->_pending=self->_restoring=NO;
                if([self->_firstRefreshState isEqual:@"first-A-B-releasing-mode"]){self->_firstPairModeReleasePending=NO;self->_firstPairStageFailed=YES;self->_firstRefreshState=@"first-A-B-fallback";}
                if(self->_metadataToken && self->_cancelMetadata)self->_cancelMetadata(self->_metadataToken);
                self->_metadataToken=nil;self->_metadataKind=nil;self->_metadataRestorationBinding=nil;self->_metadataRestorationLease=nil;self->_retryAt=self->_clock()+10;
                [self note:@"fallback" detail:failure ?: @"Native incoming-mode request failed"]; return;
            }
            self->_modeAcknowledged=YES;
            if (queuePair) {
                self->_portableIncomingAck=@{@"pair":queuePair,@"generation":queueGeneration,
                    @"operation":operation,@"deadline":@(self->_deadline)};
            }
            if (!self->_restoring && self.invalidateQueueAfterWrite) self.invalidateQueueAfterWrite(YES);
            if([self finishRestoredMetadataTransaction])return;
            self->_modeRestoreAckEpoch=[operation[@"kind"] isEqual:@"restore"] ? [SGCanonicalEpoch(self->_snapshot(),@"canonicalWitnessGeneration") copy] : nil;
            [self note:self->_restoring ? @"cleanup-pending" : @"awaiting-incoming"
                 detail:[method isEqual:@"SetQueue"] ? @"Waiting for the updated queue row" : @"Waiting for authoritative mode metadata without the transaction nonce"];
        });
    }]; return YES;
}

- (BOOL)beginRecipeCleanup:(NSDictionary *)operation snapshot:(NSDictionary *)s {
    if(!operation || _pending || !_transport)return NO;
    NSString *error=SGCanonicalWriteBlock(s,operation[@"uri"],operation[@"uid"],_clock());
    if(error){
        [_recipes completeOperationID:operation[@"operationID"] outcome:SGAutoDJRecipeLeaseRejected];
        _retryAt=_clock()+10;[self note:@"cleanup-pending" detail:error];return NO;
    }
    NSDictionary *metadata=[self prepareMetadata:operation[@"metadata"] snapshot:s uri:operation[@"uri"] uid:operation[@"uid"] kind:@"departed-recipe-restore" error:&error];
    NSData *request=metadata ? SGAutoDJContextTrackUpdateRequest(operation[@"sessionID"],operation[@"uri"],operation[@"uid"],metadata,&error) : nil;
    if(!request){
        [_recipes completeOperationID:operation[@"operationID"] outcome:SGAutoDJRecipeLeaseRejected];
        [self finishMetadataTransaction];_retryAt=_clock()+10;
        [self note:@"cleanup-pending" detail:error ?: @"Waiting to restore the previous song's recipe"];return NO;
    }
    _recipeCleanupOperation=operation;_recipeCleanupAcknowledged=NO;_pending=_restoring=YES;
    _deadline=_clock()+8;_responseReceived=NO;++_requests;
    NSUInteger generation=_generation,requestID=++_requestID;
    [self bindMetadataRestoration:operation leaseKind:@"recipe" metadataKind:@"departed-recipe-restore"];
    [self note:@"cleanup-pending" detail:@"Restoring owned recipes on previously played songs"];
    __weak typeof(self) weak=self;
    _lifetime=[self callPlayerMethod:@"UpdateContextTrack" payload:request response:^(NSData *data){
        dispatch_async(dispatch_get_main_queue(),^{
            typeof(self) self=weak;
            if(!self || generation!=self->_generation || requestID!=self->_requestID || !self->_recipeCleanupOperation || self->_responseReceived)return;
            if(self->_clock()>=self->_deadline){[self tick];return;}
            self->_responseReceived=YES;self->_lifetime=nil;NSString *failure;
            BOOL ack=[data isKindOfClass:NSData.class] && SGAutoDJContextUpdateSucceeded(data,&failure);
            [self->_recipes completeOperationID:operation[@"operationID"] outcome:ack ? SGAutoDJRecipeLeaseAcknowledged : SGAutoDJRecipeLeaseRejected];
            if(!ack){
                self->_recipeCleanupOperation=nil;self->_pending=self->_restoring=NO;self->_retryAt=self->_clock()+10;
                if(self->_metadataToken && self->_cancelMetadata)self->_cancelMetadata(self->_metadataToken);
                self->_metadataToken=nil;self->_metadataKind=nil;self->_metadataRestorationBinding=nil;self->_metadataRestorationLease=nil;
                [self note:@"cleanup-pending" detail:failure ?: @"Recipe cleanup was not acknowledged"];return;
            }
            self->_recipeCleanupAcknowledged=YES;
            if([self finishRestoredMetadataTransaction])return;
            [self note:@"cleanup-pending" detail:@"Waiting for the restored recipe's authoritative metadata"];
        });
    }];return YES;
}

- (void)publish:(NSDictionary *)plan pair:(NSArray *)pair generation:(NSUInteger)generation {
    if (generation != _generation || !_pending) return;
    if(_clock()>=_deadline){[self tick];return;}
    NSDictionary *fresh = _snapshot();
    _publicationWaitingForQueue=nil;
    if(![self eligible:fresh]||!SGSamePair(fresh,pair)){[self invalidate];return;}
    NSDictionary *detail=[plan[@"dj"] isKindOfClass:NSDictionary.class] ? plan[@"dj"] : nil;
    NSNumber *projected=detail[@"earlierSourceSeconds"];
    if (projected && (!SGDJClockNumber(projected) || !SGDJClockNumber(plan[@"outgoingSourceSeconds"]) ||
        projected.doubleValue!=SGDJSourceClockProjection(&_sourceClock,fresh,[plan[@"outgoingSourceSeconds"] doubleValue]))) {
        [self cancelWork]; _retryAt=0.;
        [self note:@"waiting" detail:@"The source clock changed before transition publication"];
        return;
    }
    NSNumber *plannedPresentationDuration = plan[@"presentationDurationSeconds"];
    if (plannedPresentationDuration &&
        fabs(plannedPresentationDuration.doubleValue - [fresh[@"duration"] doubleValue]) > .25) {
        [self invalidate];
        [self note:@"waiting" detail:@"The player's duration changed before transition publication"];
        return;
    }
#if SG_DRIVER
    if([plan[@"diagnosticDiscoveryOnly"] isEqual:@YES]){
        _diagnosticRecipeComparison=@{@"state":@"discovery-only",
            @"reason":@"native-reverb-over-base requires an exact recipe pin before publication",
            @"recipeSHA256":plan[@"recipeSHA256"]?:NSNull.null,
            @"pairOccurrence":SGPlanOccurrence(fresh,fresh[@"uri"],fresh[@"uid"],fresh[@"nextURI"],fresh[@"nextUID"])};
        [self cancelWork];
        [self note:@"audition-discovery-only" detail:@"Pin the exact read-only recipe before any reverb publication"];
        return;
    }
    if([plan[@"styleAudition"] isEqual:@"native-reverb-over-base"] &&
       !SGAutoDJDiagnosticNativeReverbAuditionRouteAllowed(plan,fresh,_autoplayRecipeSubmitter!=nil,_clock())){
        _diagnosticRecipeComparison=@{@"state":@"incomparable",
            @"reason":@"native-reverb-over-base audition requires exact ordered autoplay publication",
            @"pairOccurrence":SGPlanOccurrence(fresh,fresh[@"uri"],fresh[@"uid"],fresh[@"nextURI"],fresh[@"nextUID"])};
        [self cancelWork];
        [self note:@"audition-not-admitted" detail:@"This audition is restricted to the exact autoplay handoff path"];
        return;
    }
#endif
#if SG_DRIVER
    NSDictionary *selector=plan[@"diagnosticSelectorConfiguration"];
    BOOL selectorChanged=selector&&![selector isEqual:SGDiagnosticRecipeConfiguration(fresh)];
    BOOL pinned=[selector[@"enabled"]isEqual:@YES];
    if(selectorChanged||(pinned&&[plan[@"startAms"]doubleValue]/1000.<[fresh[@"position"]doubleValue]+2)){
        NSString *reason=selectorChanged?@"Diagnostic selector changed before publication":@"Pinned cue passed before publication";
        _diagnosticRecipeComparison=@{@"state":@"incomparable",@"reason":reason,@"configuration":selector?:@{}};
        [self cancelWork];[self note:@"incomparable" detail:reason];return;
    }
#endif
    NSDictionary *searchQueueProof=fresh[@"orderedQueueWitness"];
    BOOL entryOrderedProof=SGEntryRequiresOrderedProof(fresh);
    BOOL planUsesResolvedPlaylistSource=[plan[@"sourceDurationProof"] isEqual:@"TRACK_V4+resolved-ordered-current-duration"];
    BOOL orderedAdmissionRequired=entryOrderedProof||_autoDrainRecommendationScope||
        [plan[@"requiresRecommendationQueueProof"]isEqual:@YES]||planUsesResolvedPlaylistSource;
    NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(searchQueueProof,fresh,_clock());
    if(orderedAdmissionRequired){
        if(![admission[@"allowed"]isEqual:@YES]){
            NSString *reason=admission[@"reason"];
            SGSetNativeMenuQueueGate(fresh,reason);
            [self recordMixGate:reason ?: @"queue-pair-unconfirmed" snapshot:fresh];
            if([reason isEqual:@"queue-witness-unavailable"]||[reason isEqual:@"queue-witness-stale-or-unaccepted"]){
                _publicationWaitingForQueue=@{@"plan":plan,@"pair":pair};
                [self note:@"awaiting-recommendation-proof" detail:reason];
            }else{[self cancelWork];[self note:@"waiting-recommendation-proof" detail:reason];}
            return;
        }
    }
    NSDictionary *authoritativeCurrent=SGFreshOrderedCurrentMap(fresh,_clock());
    if(authoritativeCurrent){NSMutableDictionary *bound=[fresh mutableCopy];bound[@"metadata"]=authoritativeCurrent;fresh=[bound copy];}
    if(![self eligible:fresh] || !SGSamePair(fresh,pair)){[self invalidate];return;}
    if([fresh[@"canonicalWitnessActive"] boolValue] && ![fresh[@"canonicalWitnessAvailable"] boolValue]){
        if(_clock()>=_deadline){[self tick];return;}
        [self note:@"awaiting-queue" detail:@"Waiting for fresh native queue evidence before publishing the transition"];
        if(orderedAdmissionRequired){
            _publicationWaitingForQueue=@{@"plan":plan,@"pair":pair};
            return;
        }
        __weak typeof(self) weak=self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(.2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            typeof(self) self=weak;
            if(self && self->_pending && generation==self->_generation)[self publish:plan pair:pair generation:generation];
        });return;
    }
    NSString *leaseError;
    NSDictionary *consumed=SGConsumedTrack(fresh,[SGOccurrence(fresh) isEqual:_ownedOccurrence] ? _ownedRecipe : nil);
    NSString *consumedRecipe=consumed ? _ownedRecipe : nil;
    if(!consumed){
        NSDictionary *newPromotion=SGPromotedTrack(fresh,_pair);
        NSDictionary *promoted=newPromotion ?: SGPromotedTrack(fresh,_pendingPromotionPair);
        if([_modes priorModeForOwnedTrack:promoted]){
            if(newPromotion)_pendingPromotionPair=_pair;
            for(id raw in SGLeaseRecords(fresh)){
                if(![raw isKindOfClass:NSDictionary.class])continue;
                NSDictionary *record=raw;
                if([record[@"uri"] isEqual:fresh[@"uri"]] && [record[@"uid"] isEqual:fresh[@"uid"]] &&
                   [record[@"canonicalMode"] isEqual:@"auto"]){consumed=promoted;break;}
            }
        }else _pendingPromotionPair=nil;
    }
    BOOL modesValid=[_modes reconcileEnabled:[fresh[@"enabled"] boolValue] sessionID:SGText(fresh[@"sessionID"]) contextURI:SGText(fresh[@"contextURI"]) records:SGModeLeaseRecords(fresh,SGLeaseRecords(fresh),_clock()) consumedOutgoingTrack:consumed expectedRecipe:consumedRecipe error:&leaseError];
    BOOL recipesValid=[_recipes reconcileEnabled:[fresh[@"enabled"] boolValue] sessionID:SGText(fresh[@"sessionID"]) contextURI:SGText(fresh[@"contextURI"]) records:SGRecipeLeaseRecords(fresh,SGLeaseRecords(fresh),_clock()) error:&leaseError];
    if(!modesValid || !recipesValid){[self cancelWork];[self note:@"fallback" detail:leaseError ?: @"Track metadata changed before publication"];return;}
    [self reconcileOwnership:fresh];
    NSDictionary *previousStyle=nil;
    if (plan[@"replaceStyleReceipt"]) {
        NSDictionary *old=_autoplayNativeReceipt;
        if (_restoreNeeded || ![old[@"state"] isEqual:@"applied"] ||
            ![old[@"occurrence"] isEqual:plan[@"pairOccurrence"]] ||
            ![old[@"recipeSHA256"] isEqual:plan[@"replaceStyleReceipt"]] ||
            ![plan[@"matchedPreference"] isEqual:SGDJProfile()[@"style"]] ||
            [old[@"startAms"] doubleValue]/1000.-[fresh[@"position"] doubleValue]<=12 ||
            !SGRecommendationPublicationAdmitted(admission) || !_autoplayRecipeSubmitter ||
            !SGNativeRecommendationContextReady(fresh) ||
            ![SGFreshOrderedNextRow(fresh,_clock())[@"provider"] isEqual:@"autoplay"]) {
            _pending=NO; return;
        }
        previousStyle=old;
    }
    if (_restoreNeeded || (!previousStyle && [SGPair(fresh) isEqual:_suppressedPair])) return;
    double aEnd = ([plan[@"startAms"] doubleValue] + [plan[@"durationMs"] doubleValue]) / 1000;
    double bDuration = [plan[@"durationMs"] doubleValue] / 1000;
    if ([plan[@"isBeatmatched"] boolValue]) bDuration *= [plan[@"speedB"] doubleValue] / [plan[@"speedA"] doubleValue];
    double bEnd = [plan[@"startBms"] doubleValue] / 1000 + bDuration;
    double outgoingDuration=0,incomingDuration=0;
    BOOL exactSourceBounds=SGSourceProbe(fresh)||SGNeedsPairBounds(fresh);
    BOOL durationBoundsValid=SGPlanDurations(fresh,exactSourceBounds ? _clock() : 0,&outgoingDuration,&incomingDuration);
    double presentationDuration = [fresh[@"duration"] doubleValue];
    double renderEnd = [plan[@"startAms"] doubleValue] / 1000. + [plan[@"renderDurationSeconds"] doubleValue];
    NSDictionary *plannedEnvelope = plan[@"activePromotionEnvelope"];
    if (plannedEnvelope && ![plannedEnvelope isEqual:SGActivePromotionEnvelope(fresh, _clock(), outgoingDuration, incomingDuration)]) {
        SGRecordMixEvent(fresh,@"publication",@"withheld",@"active-promotion-envelope-changed",plan);
        [self invalidate];
        [self note:@"waiting" detail:@"The native audio timing changed before transition publication"];
        return;
    }
    double endLimit = plannedEnvelope ? outgoingDuration : presentationDuration;
    BOOL missesPlaybackEnd = plan[@"presentationDurationSeconds"] && endLimit > 0 &&
        (plannedEnvelope || endLimit < outgoingDuration) && fmax(aEnd, renderEnd) > endLimit + .0005;
    NSDictionary *currentSourceProof=SGNeedsPairBounds(fresh)?SGVerifiedNativeSourceBounds(fresh,_clock()):nil;
#if SG_DRIVER
    if(!currentSourceProof&&SGSourceProbe(fresh))currentSourceProof=SGAutoDJDiagnosticSourceBounds(fresh,_clock());
    NSDictionary *diagnosticBinding=[plan[@"diagnosticSelectorBinding"] isKindOfClass:NSDictionary.class]?plan[@"diagnosticSelectorBinding"]:nil;
    BOOL diagnosticBoundsValid=!diagnosticBinding || (currentSourceProof&&
        [diagnosticBinding[@"sourceDurationToken"] isEqual:currentSourceProof[@"token"]]);
#endif
    if (!durationBoundsValid || missesPlaybackEnd || ((SGNeedsPairBounds(fresh)||[plan[@"manualPairBound"] boolValue])&&(!currentSourceProof||![plan[@"sourceDurationToken"]isEqual:currentSourceProof[@"token"]])) ||
#if SG_DRIVER
        !diagnosticBoundsValid ||
#endif
        (SGSourceProbe(fresh) && ![self automaticWanted:fresh] && [fresh[@"position"] doubleValue]>15) ||
        ![self eligible:fresh] || ![self modeReady:fresh] || !SGSamePair(fresh, pair) ||
        [plan[@"startAms"] doubleValue] / 1000 < [fresh[@"position"] doubleValue] + 2 ||
        !isfinite(aEnd) || aEnd > outgoingDuration + (exactSourceBounds ? 0 : .25) || !isfinite(bEnd) ||
        !isfinite(incomingDuration) || (incomingDuration > 0 && bEnd > incomingDuration)) {
        SGRecordMixEvent(fresh,@"publication",@"withheld",missesPlaybackEnd?@"overlap-exceeds-playback-end":@"playback-or-source-bounds-changed",plan);
        [self invalidate]; [self note:@"waiting" detail:@"Playback changed before the plan was ready"]; return;
    }
    NSDictionary *nativeQueueNext=SGFreshOrderedNextRow(fresh,_clock());
    BOOL nativeRecommendation=_autoplayRecipeSubmitter && SGRecommendationPublicationAdmitted(admission);
    BOOL recommendationReady=nativeRecommendation && [nativeQueueNext[@"provider"] isEqual:@"autoplay"] &&
        SGNativeRecommendationContextReady(fresh);
    // Both songs may already be station rows, even though the player still
    // reports the album as its context. During a fresh context read the
    // station lookup is temporarily absent. A generic album write can ACK
    // without ever reaching either row and then block the following pair.
    // Defer before taking ownership. The next tick revalidates the original
    // pair, transport, queue, source clocks and existing publication deadline.
    if (nativeRecommendation && !recommendationReady && !fresh[@"cachedContextFlags"] &&
        [fresh[@"currentPairOnly"] isEqual:@YES] && [fresh[@"automaticFuturePairScheduling"] isEqual:@YES] &&
        [fresh[@"nativeContextPolicy"] isKindOfClass:NSDictionary.class] &&
        [admission[@"providerPolicy"] isEqual:@"same-provider-autoplay-prefix-v1"] &&
        SGAutoDJContextIsCatalogue(SGAutoDJContextKindForURI(fresh[@"contextURI"]))) {
        _publicationWaitingForQueue=@{@"plan":plan,@"pair":pair};
        [self note:@"awaiting-recommendation-proof" detail:@"Waiting for the confirmed station context before publication"];
        return;
    }
    if (recommendationReady) {
        NSDictionary *occurrence=SGPlanOccurrence(fresh,fresh[@"uri"],fresh[@"uid"],fresh[@"nextURI"],fresh[@"nextUID"]);
        [self reconcileAppliedControlRevision:fresh occurrence:occurrence];
        // A refreshed playback ID can still refer to the same materialized rows.
        // Reuse the applied handoff only when the active row retains its exact recipe.
        NSDictionary *prior = _autoplayNativeReceipt[@"occurrence"];
        if ([_autoplayNativeReceipt[@"state"] isEqual:@"applied"] && prior &&
            ![prior[@"playbackID"] isEqual:occurrence[@"playbackID"]]) {
            NSMutableDictionary *rebound = [prior mutableCopy];
            rebound[@"playbackID"] = occurrence[@"playbackID"];
            NSString *encoded = SGText(SGRecipeCurrentMap(fresh, _clock())[SGRecipeKey]);
            NSData *active = encoded.length && encoded.length <= 65536 ?
                [[NSData alloc] initWithBase64EncodedString:encoded options:0] : nil;
            if ([rebound isEqual:occurrence] && active.length &&
                [SGRecipeSHA256(active) isEqual:_autoplayNativeReceipt[@"recipeSHA256"]]) {
                NSMutableDictionary *receipt = [_autoplayNativeReceipt mutableCopy];
                receipt[@"occurrence"] = occurrence;
                _autoplayNativeReceipt = [receipt copy];
            }
        }
        if(![_autoplayPreAdmissionOccurrence isEqual:occurrence]){
            _autoplayPreAdmissionOccurrence=[occurrence copy];_autoplayPreAdmissionRetries=0;
            _autoplayFreshEvidenceRetryUsed=NO;
        }
        if (!previousStyle && [_autoplayNativeReceipt[@"occurrence"] isEqual:occurrence] &&
            ![_autoplayNativeReceipt[@"state"] isEqual:@"not-admitted"]) {
            [self cancelWork];
            _suppressedPair=pair;
            return;
        }
        const BOOL geometryExperiment=[plan[@"dualDeckGeometryExperiment"]isEqual:@YES]&&
            [plan[@"auditionOnly"]isEqual:@YES]&&[plan[@"styleAudition"]isEqual:@"geometry-linear-8s"];
        const double lead = [plan[@"startAms"] doubleValue]/1000. - [fresh[@"position"] doubleValue];
        NSString *blocked = nil;
        if (lead <= 12 || !isfinite(lead)) blocked = @"insufficient-cue-lead";
        else if (![plan[@"pairOccurrence"] isEqual:occurrence]) blocked = @"pair-changed";
        else if (!([plan[@"djMixCandidate"] isEqual:@YES] || geometryExperiment)) blocked = @"candidate-not-mixable";
        else if (authoritativeCurrent[SGRecipeKey] || nativeQueueNext[@"metadata"][SGRecipeKey]) blocked = @"existing-recipe";
        else if (_ownedRecipe || _metadataToken || _outgoingModeToken || _outgoingRecipeToken ||
                 _modeOperation || _recipeCleanupOperation) blocked = @"prior-operation-pending";
        else if (_autoDraining && !(_autoDrainRecommendationScope &&
                 [self drainQueueAllowsRecommendation:searchQueueProof snapshot:fresh now:_clock()])) blocked = @"drain-queue-not-confirmed";
        else if (!authoritativeCurrent) blocked = @"current-track-metadata-unavailable";
        if (blocked && previousStyle) { _pending=NO; return; }
        if (blocked) {
            NSString *reason = [NSString stringWithFormat:@"%@ (cue lead %.2fs)", blocked, lead];
            SGRecordMixEvent(fresh,@"publication",@"not-admitted",reason,plan);
            if (([blocked isEqual:@"current-track-metadata-unavailable"] || [blocked isEqual:@"prior-operation-pending"]) &&
                lead > 15 && _autoplayPreAdmissionRetries < 3) {
                ++_autoplayPreAdmissionRetries;
                __weak typeof(self) weakSelf = self;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                    typeof(self) owner = weakSelf;
                    if (owner && owner->_pending && owner->_generation == generation)
                        [owner publish:plan pair:pair generation:generation];
                });
                return;
            }
            [self cancelWork];
            _suppressedPair=pair;
            _autoplayNativeReceipt=@{@"state":@"not-admitted",@"occurrence":occurrence,@"reason":blocked};
            [self note:@"native-fallback" detail:@"Recommendation pair did not admit native handoff"];
            return;
        }
        // The recipe contains the original native variant when a short, tempo-
        // incompatible pair is offered a local gesture. Keep that distinction
        // through submission, including when base inspection declines it.
        BOOL localOnly=[plan[@"localEchoSubstitutionRequested"]isEqual:@YES];
        id nativeVariant=localOnly?plan[@"nativeRecipeEffectVariant"]:plan[@"effectVariant"];
        id nativeTechnique=localOnly?plan[@"nativeRecipeTechnique"]:plan[@"technique"];
        BOOL requestLocalEcho=localOnly||[nativeVariant isEqual:@"native-echo-out"];
        NSDictionary *candidate=@{@"occurrence":occurrence,@"recipe":plan[@"recipe"],
            @"providerPolicy":admission[@"providerPolicy"],
            @"recommendationCurrentOrigin":admission[@"recommendationCurrentOrigin"]?:@"",
            @"recommendationNextOrigin":admission[@"recommendationNextOrigin"]?:@"",
            @"recipeSHA256":plan[@"recipeSHA256"]?:NSNull.null,
            @"positionSeconds":fresh[@"position"],@"outgoingSourceDurationMs":@((uint64_t)llround(outgoingDuration*1000)),
            @"startAms":plan[@"startAms"],@"startBms":plan[@"startBms"],@"durationMs":plan[@"durationMs"],
            @"effectVariant":nativeVariant?:@"",@"localEchoSubstitutionRequested":@(requestLocalEcho),
            @"localEchoProvenance":plan[@"localEchoProvenance"]?:@"",
            @"nativeRecipeConservativeOriginalFallback":plan[@"nativeRecipeConservativeOriginalFallback"]?:@NO,
            @"nativeRecipeTimingPolicy":plan[@"nativeRecipeTimingPolicy"]?:@"",
            @"playbackPresentationDurationSeconds":fresh[@"duration"]?:NSNull.null,
            @"deadline":@(_clock()+2)};
        if (previousStyle) {
            NSMutableDictionary *change=[candidate mutableCopy];
            change[@"priorStyleCue"]=previousStyle[@"startAms"];
            change[@"priorStyleDuration"]=previousStyle[@"durationMs"];
            change[@"priorStyleFields"]=previousStyle[@"reply"][@"outgoingTrackInfo"][@"expectedOutgoingFields"];
            if (![change[@"priorStyleFields"] count]) { _pending=NO; return; }
            candidate=[change copy];
        }
        if (admission[@"recommendationSeedTrack"]) {
            NSMutableDictionary *bound=[candidate mutableCopy];
            bound[@"recommendationSeedTrack"]=admission[@"recommendationSeedTrack"];candidate=[bound copy];
        }
#if SG_DRIVER
        if ([plan[@"styleAudition"] isEqual:@"filter-early-sweep"]||
            [plan[@"styleAudition"] isEqual:@"phrase-aligned-eq"]||geometryExperiment) {
            NSMutableDictionary *auditionCandidate = [candidate mutableCopy];
            auditionCandidate[@"styleAudition"] = plan[@"styleAudition"];
            if([plan[@"styleAudition"]isEqual:@"phrase-aligned-eq"]){
                auditionCandidate[@"secondaryArrangement"]=plan[@"secondaryArrangement"]?:@"native-phrase-aligned-bass-eq";
                auditionCandidate[@"phraseEQArrangementAudition"]=@YES;
                auditionCandidate[@"auditionOnly"]=@YES;
                auditionCandidate[@"audibleTechniqueClaim"]=@NO;
            }
            if(geometryExperiment)auditionCandidate[@"dualDeckGeometryExperiment"]=@YES;
            candidate = auditionCandidate;
        }
        if([plan[@"styleAudition"]isEqual:@"native-reverb-over-base"]&&
           [plan[@"auditionOnly"]isEqual:@YES]&&[plan[@"effectVariant"]isEqual:@"native-reverb-out"]){
            NSMutableDictionary *auditionCandidate=[candidate mutableCopy];
            auditionCandidate[@"styleAudition"]=@"native-reverb-over-base";
            auditionCandidate[@"nativeReverbOverBaseAudition"]=@YES;
            auditionCandidate[@"auditionOnly"]=@YES;
            auditionCandidate[@"audibleTechniqueClaim"]=@NO;
            candidate=[auditionCandidate copy];
        }
        if(geometryExperiment)_geometryTrialSpent=YES;
#endif
        _deadline=_clock()+12;
        double submissionAt=_clock();
        NSUInteger clockEpoch=_sourceClock.epoch;
        BOOL clockRecommendation=[admission[@"providerPolicy"] isEqual:@"same-provider-autoplay-prefix-v1"] ||
            [admission[@"providerPolicy"] isEqual:@"track-seed-autoplay-next-zero-v1"];
        NSDictionary *submissionQueueEvidence=SGAutoplayOrderedEvidenceStamp(fresh,submissionAt);
        if (!previousStyle) _autoplayNativeReceipt=@{@"state":@"submitting",@"occurrence":occurrence,
            @"submittedAt":@(submissionAt),@"submissionQueueEvidence":submissionQueueEvidence,
            @"recipe":plan[@"recipe"]?:NSNull.null,@"recipeSHA256":plan[@"recipeSHA256"]?:NSNull.null};
        [self note:@"publishing-autoplay" detail:@"Submitting the bound native recommendation transition"];
        __weak typeof(self) weak=self;
        _autoplayRecipeSubmitter(candidate,^(NSDictionary *reply){
            typeof(self) self=weak;
            if (!self || generation!=self->_generation || !self->_pending) return;
            NSDictionary *latest=self->_snapshot();
            if (!SGSamePair(latest,pair) ||
                ![occurrence isEqual:SGPlanOccurrence(latest,latest[@"uri"],latest[@"uid"],latest[@"nextURI"],latest[@"nextUID"])]) {
                [self cancelWork];return;
            }
            if (previousStyle && [reply[@"priorStyleIntact"] boolValue]) {
                self->_pending=NO;
                SGRecordMixEvent(latest,@"styleChange",@"kept",reply[@"reason"],plan);
                return;
            }
            BOOL waitingForFade=[reply[@"reason"]isEqual:@"autoplay-incoming-baseline-pending"];
            if((waitingForFade||[reply[@"reason"]isEqual:@"autoplay-handoff-already-in-flight"])&&
               [reply[@"invoked"]isEqual:@NO]&&[reply[@"retryAllowed"]isEqual:@YES]&&
               ![reply[@"acceptanceUnknown"]boolValue]&&self->_autoplayPreAdmissionRetries<3){
                const double delay=(waitingForFade?.5:.2)*(1u<<self->_autoplayPreAdmissionRetries++);
                self->_autoplayNativeReceipt=@{@"state":@"not-admitted",@"occurrence":occurrence,
                    @"reason":waitingForFade?reply[@"reason"]:@"waiting-for-prior-native-flight",
                    @"preAdmissionWaitCount":@(self->_autoplayPreAdmissionRetries)};
                [self note:@"waiting" detail:waitingForFade?@"Waiting for the incoming recommendation fade to load":
                    @"Waiting for the prior native operation before checking this pair again"];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(delay*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                    typeof(self) owner=weak;
                    if(owner&&owner->_pending&&owner->_generation==generation)
                        [owner publish:plan pair:pair generation:generation];
                });
                return;
            }
            NSDictionary *failureEvidence=[reply[@"failureEvidence"] isKindOfClass:NSDictionary.class]?
                reply[@"failureEvidence"]:@{};
            BOOL sourceMismatchBeforeAdmission=[reply[@"available"]isEqual:@NO]&&
                [reply[@"reason"]isEqual:@"source-record-mismatch"]&&
                [reply[@"acceptanceUnknown"]isEqual:@NO]&&
                [failureEvidence[@"preAdmissionNoWork"]isEqual:@YES]&&
                [failureEvidence[@"heldCoreWorkAdmitted"]isEqual:@NO]&&
                [failureEvidence[@"operationInvoked"]isEqual:@NO]&&
                [failureEvidence[@"sourceRecordDiagnostic"][ @"lookupFound"]isEqual:@NO]&&
                [failureEvidence[@"sourceRecordDiagnostic"][ @"requestedURIMatches"]isEqual:@NO]&&
                [failureEvidence[@"sourceRecordDiagnostic"][ @"requestedUIDMatches"]isEqual:@NO]&&
                ![reply[@"heldCoreWorkAdmitted"]isEqual:@YES]&&
                ![reply[@"heldCoreWork"] isKindOfClass:NSDictionary.class]&&
                [reply[@"outgoingRetention"][ @"reads"] count]==0;
            if(sourceMismatchBeforeAdmission){
                SGStageNativeMenuFallback(latest,plan,reply);
                self->_pending=NO;self->_suppressedPair=pair;
                self->_autoplayNativeReceipt=@{@"state":@"not-admitted",@"reason":@"source-record-mismatch",
                    @"occurrence":occurrence,@"submittedAt":@(submissionAt),
                    @"submissionQueueEvidence":submissionQueueEvidence,
                    @"recipe":plan[@"recipe"]?:NSNull.null,
                    @"recipeSHA256":plan[@"recipeSHA256"]?:NSNull.null,
                    @"preAdmissionNoWork":@YES,@"heldCoreWorkAdmitted":@NO,
                    @"operationInvoked":@NO,@"mutationAttempted":@NO,
                    @"acceptanceUnknown":@NO,@"retryAllowed":@NO,
                    @"failureEvidence":failureEvidence};
                SGRecordMixEvent(latest,@"publication",@"not-admitted",@"source-record-mismatch",plan);
                [self note:@"waiting-recommendation-proof" detail:@"Source record was unavailable before held work; waiting for a new exact ordered witness"];
                return;
            }
            if(requestLocalEcho&&[plan[@"nativeRecipeConservativeOriginalFallback"]isEqual:@YES]&&
               [nativeVariant isEqual:@"native-original"]&&
               [reply[@"reason"]isEqual:@"autoplay-native-original-skipped-base-proof-refused"]&&
               [reply[@"acceptanceUnknown"]isEqual:@NO]&&[reply[@"retryAllowed"]isEqual:@NO]&&
               [reply[@"mutationAttempted"]isEqual:@NO]&&[reply[@"nativeOverlayWritten"]isEqual:@NO]&&
               [reply[@"spotifyBaseModified"]isEqual:@NO]&&[reply[@"exactOccurrenceVerified"]isEqual:@YES]&&
               [reply[@"baseEffectProof"][@"exactRouteVerified"]isEqual:@YES]&&
               [reply[@"baseEffectProof"][@"completeOutgoingEffectMetadata"]isEqual:@YES]&&
               (![reply[@"baseEffectProof"][@"baseTimingMatchesCandidate"]isEqual:@YES]||
                [reply[@"baseEffectProof"][@"echoFamilyMetadataPresent"]isEqual:@YES])){
                self->_pending=NO;self->_suppressedPair=pair;
                self->_autoplayNativeReceipt=@{@"state":@"skipped",@"reason":reply[@"reason"],
                    @"occurrence":occurrence,@"technique":nativeTechnique?:@"",
                    @"effectVariant":nativeVariant,@"localEchoRequested":@YES,@"localEchoArmed":@NO,
                    @"nativeOverlayWritten":@NO,@"spotifyBaseModified":@NO,
                    @"mutationAttempted":@NO,@"retryAllowed":@NO,
                    @"startAms":plan[@"startAms"],@"durationMs":plan[@"durationMs"],
                    @"playbackPresentationDurationSeconds":latest[@"duration"]?:NSNull.null,
                    @"baseEffectProof":reply[@"baseEffectProof"]?:@{},@"reply":reply?:@{}};
                SGRecordMixEvent(latest,@"publication",@"skipped",reply[@"reason"],plan);
                [self note:@"autoplay-native-skipped" detail:@"Clean-base proof rejected the conservative native-original fallback before mutation"];
                return;
            }
            if(requestLocalEcho&&[reply[@"reason"]isEqual:@"autoplay-native-echo-substituted-local-before-write"]&&
               [reply[@"nativeOverlayWritten"]isEqual:@NO]&&[reply[@"spotifyBaseModified"]isEqual:@NO]&&
               [reply[@"exactOccurrenceVerified"]isEqual:@YES]&&
               [reply[@"baseEffectProof"][@"exactRouteVerified"]isEqual:@YES]&&
               [reply[@"baseEffectProof"][@"completeOutgoingEffectMetadata"]isEqual:@YES]&&
               [reply[@"baseEffectProof"][@"noEchoFamilyMetadata"]isEqual:@YES]&&
               [reply[@"baseEffectProof"][@"baseTimingMatchesCandidate"]isEqual:@YES]){
                self->_pending=NO;self->_suppressedPair=pair;
                id nativeVariant=plan[@"nativeRecipeEffectVariant"]?:plan[@"effectVariant"]?:@"";
                NSMutableDictionary *localPlan=[plan mutableCopy];
                localPlan[@"localEchoSubstitution"]=@YES;
                localPlan[@"localEchoSubstitutionRequested"]=@YES;
                localPlan[@"nativeRecipeEffectVariant"]=nativeVariant;
                localPlan[@"selectedNativeEffectVariant"]=nativeVariant;
                localPlan[@"nativeOverlayWritten"]=@NO;
                localPlan[@"localEchoBaseProof"]=reply[@"baseEffectProof"]?:@{};
                localPlan[@"localEchoBaseProofKind"]=reply[@"baseEffectProof"][@"proofKind"]?:@"";
                [self stageLiveOutgoingEchoForPlan:[localPlan copy] analyzedSnapshot:latest];
                NSDictionary *echoStatus=SGAutoDJLiveOutgoingEchoStatus();
                NSString *localState=[echoStatus[@"active"]isEqual:@YES]?@"local-echo-substitution-armed":
                    (self->_liveEchoPendingPresentationPlan?@"local-echo-substitution-pending-clock":@"local-echo-substitution-not-armed");
                self->_autoplayNativeReceipt=@{@"state":localState,@"occurrence":occurrence,
                    @"technique":plan[@"technique"]?:@"",@"effectVariant":@"local-wet-echo-out",
                    @"selectedNativeEffectVariant":nativeVariant,@"localEchoRequested":@YES,
                    @"baseEffectProof":reply[@"baseEffectProof"],
                    @"baselineOutgoingTiming":reply[@"baselineOutgoingTiming"]?:@{},
                    @"baselineIncomingTiming":reply[@"baselineIncomingTiming"]?:@{},
                    @"nativeOverlayWritten":@NO,@"spotifyBaseModified":@NO,
                    @"nativeCueAlignmentVerified":@NO,@"rendererVerified":@NO,@"effectRenderVerified":@NO,
                    @"localEchoStatus":echoStatus,@"reply":reply};
                self->_liveEchoAnalysisStatus=@{@"state":localState,
                    @"reason":localState,@"pairOccurrence":occurrence,
                    @"selectionProvenance":@"exact-active-trackinfo-complete-no-echo-before-native-write",
                    @"renderProvenance":@"live-outgoing-pcm-local-wet-echo",
                    @"nativeOverlayWritten":@NO,@"spotifyBaseModified":@NO,
                    @"nativeCueAlignmentVerified":@NO,@"effectRenderVerified":@NO};
                SGRecordMixEvent(latest,@"publication",localState,nil,plan);
                [self note:@"local-echo-substitution" detail:localState];
                return;
            }
            SGStageNativeMenuFallback(latest,plan,reply);
            const BOOL unknown=[reply[@"acceptanceUnknown"]isEqual:@YES];
            BOOL accepted=!unknown && [reply[@"outgoingTrackInfo"][@"trackInfoMatches"] isEqual:@YES] &&
                [reply[@"outgoingTrackInfo"][@"attacherMatches"] isEqual:@YES] &&
                [reply[@"pendingProviderTiming"][@"armed"] isEqual:@YES] &&
                [reply[@"outgoingRetention"][@"retained"] isEqual:@YES];
            self->_pending=NO;
            self->_suppressedPair=pair;
            if (previousStyle) SGRecordMixEvent(latest,@"styleChange",accepted?@"accepted":@"unverified",reply[@"reason"],plan);
            self->_autoplayNativeReceipt=@{@"state":accepted?@"applied":unknown?@"unknown":@"refused",
                @"occurrence":occurrence,@"technique":nativeTechnique?:@"",
                @"localEchoRequested":@(requestLocalEcho),@"localEchoArmed":@NO,
                @"recipeSHA256":plan[@"recipeSHA256"]?:NSNull.null,
                @"effectVariant":nativeVariant?:NSNull.null,
                @"dj":plan[@"dj"] ?: @{}, @"mixBeatSeconds":plan[@"mixBeatSeconds"] ?: @0, @"transitionStyle":plan[@"transitionStyle"] ?: @"Automatic", @"tempoBridge":plan[@"tempoBridge"] ?: @{}, @"nativeRateA":plan[@"speedA"] ?: @1,
                @"nativeRateB":plan[@"speedB"] ?: @1, @"isBeatmatched":plan[@"isBeatmatched"] ?: @NO,
                @"styleAudition":plan[@"styleAudition"]?:NSNull.null,
                @"secondaryArrangement":plan[@"secondaryArrangement"]?:NSNull.null,
                @"playbackPresentationDurationSeconds": plan[@"presentationDurationSeconds"] ?: NSNull.null,
                @"outgoingSourceSeconds":plan[@"outgoingSourceSeconds"] ?: NSNull.null,
                @"incomingSourceSeconds":plan[@"incomingSourceSeconds"] ?: NSNull.null,
                @"durationBars":plan[@"durationBars"]?:NSNull.null,
                @"nativeResponseSHA256":plan[@"nativeResponseSHA256"]?:NSNull.null,
                @"expectedNativeResponseSHA256":plan[@"expectedNativeResponseSHA256"]?:NSNull.null,
                @"auditionOnly":plan[@"auditionOnly"]?:@NO,
                @"audibleTechniqueClaim":plan[@"audibleTechniqueClaim"]?:@NO,
                @"startAms":plan[@"startAms"],@"startBms":plan[@"startBms"],@"durationMs":plan[@"durationMs"],
                @"incomingEndSourceSeconds":plan[@"incomingEndSourceSeconds"]?:NSNull.null,@"reply":reply?:@{}};
            self->_sourceClock.pending=nil;
            if (accepted && ![plan[@"auditionOnly"] boolValue] && [plan[@"outgoingSourceSeconds"] isKindOfClass:NSNumber.class]) {
                NSDictionary *after=reply[@"outgoingTrackInfo"][@"after"];
                if ([after isKindOfClass:NSDictionary.class] &&
                    [after[@"outStartMs"] isEqual:plan[@"startAms"]] && [after[@"outDurationMs"] isEqual:plan[@"durationMs"]]) {
                    self->_renderSourceWindow=SGDJRememberSourceWindow(self->_renderSourceWindow,SGOccurrence(latest),
                        [plan[@"startAms"] doubleValue],[plan[@"durationMs"] doubleValue],[plan[@"outgoingSourceSeconds"] doubleValue]);
                    if (clockEpoch==self->_sourceClock.epoch)
                        SGDJArmSourceClock(&self->_sourceClock,self->_autoplayNativeReceipt,plannedEnvelope,
                            latest,self->_clock(),clockRecommendation);
                }
            }
            if(accepted && [reply[@"outgoingRetention"][@"retentionMode"] isEqual:@"exact-timing-without-native-echo"]){
                NSMutableDictionary *local=[plan mutableCopy];
                local[@"localEchoSubstitution"]=@YES;
                local[@"localEchoSubstitutionRequested"]=@YES;
                local[@"nativeRecipeEffectVariant"]=nativeVariant;
                local[@"selectedNativeEffectVariant"]=nativeVariant;
                local[@"nativeOverlayWritten"]=@YES;
                local[@"localEchoBaseProofKind"]=@"exact-retained-outgoing-timing-without-echo";
                local[@"localEchoBaseProof"]=@{@"exactRouteVerified":@YES,@"completeOutgoingEffectMetadata":@YES,
                    @"noEchoFamilyMetadata":@YES,@"baseTimingMatchesCandidate":@YES};
                [self stageLiveOutgoingEchoForPlan:local analyzedSnapshot:latest];
            }
            SGRecordMixEvent(latest,@"publication",accepted?@"native-applied":unknown?@"unknown":@"refused",reply[@"reason"],self->_autoplayNativeReceipt);
            [self note:accepted?@"autoplay-native-applied":unknown?@"autoplay-native-unknown":@"native-fallback"
                detail:accepted?@"Spotify accepted the exact recommendation transition":reply[@"reason"]?:@"Recommendation handoff refused"];
        });
        return;
    }
    if(_autoDraining){[self cancelWork];return;}
    BOOL firstPairStaged=[self firstPairCanStagePlan:plan snapshot:fresh now:_clock()];
    if (SGStagedPublication(fresh)) {
        // Bound both operations by the earlier of the native cue and the
        // ordinary fade derived from the player's actual crossfade settings.
        id raw=fresh[@"searchFallbackStart"] ?: fresh[@"diagnosticVerifiedFallbackStart"];
        double fallback=[raw isKindOfClass:NSNumber.class]?[raw doubleValue]:NAN;
        // Search fade comes from the presentation clock. Preserve its fade length
        // against the earlier source end when the two durations disagree.
        if (fresh[@"searchFallbackStart"] && isfinite(presentationDuration) &&
            presentationDuration>0 && isfinite(fallback) && fallback>0 && fallback<=presentationDuration &&
            isfinite(outgoingDuration) && outgoingDuration>0) {
            fallback=fmin(presentationDuration,outgoingDuration)-(presentationDuration-fallback);
        }
        double cutoff=fmin([plan[@"startAms"] doubleValue]/1000,fallback)-2;
        if (!isfinite(fallback) || fallback<=0 || fallback>outgoingDuration ||
            !isfinite(cutoff) || cutoff-[fresh[@"position"] doubleValue]<16) {
            [self cancelWork];
            if (fresh[@"searchFallbackStart"]) {
                _suppressedPair=SGPair(fresh);
                BOOL leadOnly = isfinite(fallback) && fallback>0 && fallback<=outgoingDuration && isfinite(cutoff);
                _suppressedForInsufficientLead = leadOnly;
                _suppressedLeadCutoff = leadOnly ? cutoff : 0;
            }
            [self note:@"fallback" detail:[NSString stringWithFormat:@"Staged transition blocked: %@ cue=%.3f pos=%.3f fadeStart=%.3f source=%.3f player=%.3f lead=%.3f",
                (!isfinite(fallback)||fallback<=0||fallback>outgoingDuration) ? @"invalid fade bound" : @"insufficient lead",
                [plan[@"startAms"] doubleValue]/1000,[fresh[@"position"] doubleValue],fallback,outgoingDuration,presentationDuration,cutoff-[fresh[@"position"] doubleValue]]];
            return;
        }
        if (SGCanonicalWriteBlock(fresh,fresh[@"nextURI"],fresh[@"nextUID"],_clock())) {
            [self cancelWork];
            _retryAt=_clock()+1;
            [self note:@"waiting-incoming" detail:@"Waiting for a fresh next track before publication"];
            return;
        }
        _stagedWaitingIncoming=YES;
        _stagedCutoff=cutoff; // immutable for this publication; native duration may change afterward
    } else if (firstPairStaged) {
        // Core refresh is required before acquiring B's mode. An already
        // authoritative catalogue B is retained without another mode write.
        _firstPairStaging=YES;
    } else if ([self firstPairScopeMatches:fresh now:_clock()]||
               [_modes readinessForTrack:SGLeaseTrack(fresh,YES)] != SGAutoDJModeLeaseReady) {
        double waitNow=_clock();
        if([self firstPairScopeMatches:fresh now:waitNow]){
            [self note:@"awaiting-first-pair-proof" detail:@"Waiting for the fresh exact incoming mode before the staged first recipe"];
            __weak typeof(self) weak=self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(.2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                typeof(self) self=weak;if(self&&self->_pending&&generation==self->_generation)[self publish:plan pair:pair generation:generation];
            });return;
        }
        [self cancelWork]; [self note:@"waiting-incoming" detail:@"Incoming native mode changed before publication"]; return;
    }
    NSDictionary *current = [fresh[@"metadata"] isKindOfClass:NSDictionary.class] ? fresh[@"metadata"] : @{};
    if (!_ownedRecipe || ![SGOccurrence(fresh) isEqual:_ownedOccurrence]) {
        _ownedOccurrence = SGOccurrence(fresh);
        id priorMode=[_modes priorModeForOwnedTrack:SGLeaseTrack(fresh,NO)];
        if(!priorMode && !current[SGModeKey])for(NSDictionary *record in SGLeaseRecords(fresh)){
            if([record isKindOfClass:NSDictionary.class] && [record[@"uri"] isEqual:fresh[@"uri"]] &&
               [record[@"uid"] isEqual:fresh[@"uid"]] && [record[@"canonicalMode"] isEqual:@"auto"]){priorMode=@"auto";break;}
        }
        id priorRecipe=[_recipes priorRecipeForOwnedTrack:SGLeaseTrack(fresh,NO)];
        _priorValues = @{SGRecipeKey:priorRecipe ?: current[SGRecipeKey] ?: NSNull.null, SGModeKey:priorMode ?: current[SGModeKey] ?: NSNull.null};
        _restoreValues=nil;
    }
    NSMutableDictionary *metadata = [current mutableCopy];
    metadata[SGRecipeKey] = plan[@"recipe"]; metadata[SGModeKey] = @"auto";
    NSString *error;
    _outgoingModeToken=[_modes registerOutgoingModeWhenRecipeSubmitted:SGLeaseTrack(fresh,NO) error:&error];
    if(error){_pending=NO;_retryAt=_clock()+15;[self note:@"fallback" detail:error];return;}
    _outgoingRecipeToken=[_recipes registerOutgoingRecipe:SGLeaseTrack(fresh,NO) desiredRecipe:plan[@"recipe"] error:&error];
    if(error){
        if(_outgoingModeToken)[_modes completeOperationID:_outgoingModeToken outcome:SGAutoDJModeLeaseRejected];
        _outgoingModeToken=nil;_pending=NO;_retryAt=_clock()+15;[self note:@"fallback" detail:error];return;
    }
    NSDictionary *prepared=[self prepareMetadata:metadata snapshot:fresh uri:fresh[@"uri"] uid:fresh[@"uid"] kind:@"recipe" error:&error];
    NSData *request = prepared ? SGAutoDJContextTrackUpdateRequest(fresh[@"sessionID"], fresh[@"uri"], fresh[@"uid"], prepared, &error) : nil;
    if (request && fresh[@"searchFallbackStart"] && self.encodeSearchUpdate) {
        request=self.encodeSearchUpdate(request,fresh,prepared);
        if (!request) error=@"Native player could not verify the Search track update";
    }
#if SG_DRIVER
    if(request&&selector){
        NSDictionary *latest=_snapshot();
        if(![selector isEqual:SGDiagnosticRecipeConfiguration(latest)]||
           (pinned&&[plan[@"startAms"]doubleValue]/1000.<[latest[@"position"]doubleValue]+2)){
            request=nil;error=@"incomparable: diagnostic selector or cue changed while preparing metadata";
            _diagnosticRecipeComparison=@{@"state":@"incomparable",@"reason":error};
        }
    }
#endif
    if(request&&entryOrderedProof){
        NSDictionary *latest=_snapshot();double latestNow=_clock();
        // Preparing our own transaction intentionally invalidates auxiliary
        // reads. Retain the just-admitted receipt (never a source pointer), but
        // recheck its full binding and one-second age against the new snapshot.
        // A new available receipt takes precedence over the captured one.
        NSDictionary *proof=latest[@"orderedQueueWitness"]?:searchQueueProof;
        if(generation!=_generation||!SGSamePair(latest,pair)||![self eligible:latest]||![self modeReady:latest]||latestNow>=_deadline||
           [plan[@"startAms"]doubleValue]/1000.<[latest[@"position"]doubleValue]+2||
           ![SGAutoDJOrderedCurrentPairAdmission(proof,latest,latestNow)[@"allowed"]isEqual:@YES]){
            request=nil;error=@"Search pair/order/proof changed before recipe publication";
        }
    }
    if (!request) {
        if(_outgoingModeToken)[_modes completeOperationID:_outgoingModeToken outcome:SGAutoDJModeLeaseRejected];
        if(_outgoingRecipeToken)[_recipes completeOperationID:_outgoingRecipeToken outcome:SGAutoDJRecipeLeaseRejected];
        _outgoingRecipeToken=nil;[self finishMetadataTransaction];
        _outgoingModeToken=nil; _pending = NO; _retryAt = _clock() + 15;
        [self note:[error hasPrefix:@"incomparable:"]?@"incomparable":@"fallback" detail:error]; return;
    }
    _publicationValues=@{SGRecipeKey:current[SGRecipeKey] ?: NSNull.null, SGModeKey:current[SGModeKey] ?: NSNull.null};
    _plan = plan; _pending = YES; _deadline = _clock() + 8;
    if (self.observeSelection) self.observeSelection(plan);
#if SG_DRIVER
    _diagnosticRecipeComparison=@{@"state":@"submitted",@"configuration":selector?:@{},
        @"pairOccurrence":plan[@"pairOccurrence"]?:@{},@"recipeSHA256":plan[@"recipeSHA256"]?:NSNull.null,
        @"nativeConsumptionVerified":@NO};
#endif
    NSUInteger requestID = ++_requestID; _responseReceived = NO;
    NSString *previousRecipe = _ownedRecipe;
    _ownedRecipe = plan[@"recipe"]; _acknowledged = _observed = NO;
    _ownedObserved = _restoreNeeded = _restoreAcknowledged = _ownedModeConsumed = NO;
    _finalReadRequested = _stagedRebindAttempted = _stagedRebindPending = NO;
    _stagedPostAckEmptyReads = _stagedLastEmptyGen = 0;
    NSDictionary *preWriteWitness = [fresh[@"orderedQueueWitness"] isKindOfClass:NSDictionary.class] ? fresh[@"orderedQueueWitness"] : nil;
    _outgoingAckGeneration = [preWriteWitness[@"acceptedGeneration"] unsignedIntegerValue];
    [self note:@"submitting" detail:@"Sending the selected two-track recipe to Spotify"];
    __weak typeof(self) weak = self;
#if SG_DRIVER
    NSDictionary *contextPublication=nil;
    NSDictionary *publicationOccurrence=SGPlanOccurrence(fresh,fresh[@"uri"],fresh[@"uid"],fresh[@"nextURI"],fresh[@"nextUID"]);
    if([plan[@"auditionOnly"] isEqual:@YES]&&[plan[@"technique"] isEqual:@"loop"]&&
       [plan[@"effectVariant"] isEqual:@"native-loop-four-beat"]&&
       [plan[@"pairOccurrence"] isEqual:publicationOccurrence])
        contextPublication=SGDiagnosticContextTrackRecipeEvidence(publicationOccurrence,
            plan[@"recipe"],plan[@"recipeSHA256"],request);
#endif
    void (^handlePublication)(NSData *)=^(NSData *data) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weak;
            if (!self || generation != self->_generation || requestID != self->_requestID ||
                !self->_pending || self->_responseReceived) return;
            if (self->_clock() >= self->_deadline) { [self tick]; return; }
            self->_responseReceived = YES;
            self->_lifetime = nil;
            NSString *failure = nil;
            BOOL ok = [data isKindOfClass:NSData.class] && SGAutoDJContextUpdateSucceeded(data, &failure);
            if (!ok) {
                if (![data isKindOfClass:NSData.class]) failure = @"Search track update was skipped or received no transport reply";
                self->_pending = NO;
                self->_stagedWaitingIncoming = NO;
                self->_stagedCutoff = 0;
                if(self->_outgoingModeToken)[self->_modes completeOperationID:self->_outgoingModeToken outcome:SGAutoDJModeLeaseRejected];
                if(self->_outgoingRecipeToken)[self->_recipes completeOperationID:self->_outgoingRecipeToken outcome:SGAutoDJRecipeLeaseRejected];
                self->_outgoingRecipeToken=nil;
                self->_outgoingModeToken=nil;
                self->_ownedRecipe = previousRecipe;
                if (!previousRecipe) [self clearOwnership];
                self->_retryAt = self->_clock() + ([data isKindOfClass:NSData.class] ? 10 : 1);
                SGRecordMixEvent(fresh,@"publication",@"rejected",failure,plan);
                [self note:@"fallback" detail:failure];
                return;
            }
            NSDictionary *preAckSnapshot = self->_snapshot();
            NSDictionary *preAckWitness = [preAckSnapshot[@"orderedQueueWitness"] isKindOfClass:NSDictionary.class] ? preAckSnapshot[@"orderedQueueWitness"] : nil;
            NSUInteger preAckGen = [preAckWitness[@"acceptedGeneration"] unsignedIntegerValue];
            if (preAckGen > self->_outgoingAckGeneration) self->_outgoingAckGeneration = preAckGen;
            if (self.invalidateQueueAfterWrite) self.invalidateQueueAfterWrite(NO);
            NSDictionary *now = self->_snapshot();
            if (![self eligible:now] || ![self modeReady:now] || !SGSamePair(now, pair)) { [self invalidate]; return; }
#if SG_DRIVER
            NSDictionary *acknowledgedOccurrence=SGPlanOccurrence(now,now[@"uri"],now[@"uid"],now[@"nextURI"],now[@"nextUID"]);
            if(self->_diagnosticPublishedRecipeEvidence&&
               [self->_diagnosticPublishedRecipeEvidence[@"occurrence"] isEqual:acknowledgedOccurrence]){
                NSMutableDictionary *evidence=[self->_diagnosticPublishedRecipeEvidence mutableCopy];
                evidence[@"serverAcknowledged"]=@YES;
                evidence[@"acknowledgementObservedAtUptime"]=@(self->_clock());
                self->_diagnosticPublishedRecipeEvidence=[evidence copy];
            }
            double ackAt=self->_clock();
            [self recordFirstRefreshMapEvidence:@"publish-ack-snapshot" snapshot:now now:ackAt
                map:SGFreshOrderedCurrentMap(now,ackAt)];
#endif
            if(self->_outgoingModeToken)[self->_modes completeOperationID:self->_outgoingModeToken outcome:SGAutoDJModeLeaseAcknowledged];
            if(self->_outgoingRecipeToken)[self->_recipes completeOperationID:self->_outgoingRecipeToken outcome:SGAutoDJRecipeLeaseAcknowledged];
            [self rememberBadgeForPlan:plan binding:pair];
            SGRecordMixEvent(now,@"publication",@"recipe-acknowledged",nil,plan);
            self->_acknowledged = YES; ++self->_commits;
            [self reconcileOwnership:now];
            [self note:@"awaiting-state" detail:@"Spotify acknowledged the recipe; waiting for the outgoing track's metadata echo"];
        });
    };
    id clientLifetime=nil;
    BOOL submittedDirectly=fresh[@"searchFallbackStart"] && self.submitSearchUpdate &&
        self.submitSearchUpdate(request,handlePublication,&clientLifetime);
    id<SGAutoDJNativeLifetime> submittedLifetime=clientLifetime;
    if (!submittedDirectly)
        submittedLifetime=[self callPlayerMethod:@"UpdateContextTrack" payload:request response:handlePublication];
#if SG_DRIVER
    if(submittedLifetime&&contextPublication){
        NSMutableDictionary *evidence=[contextPublication mutableCopy];
        evidence[@"requestTransportSubmitted"]=@YES;
        evidence[@"submittedAtUptime"]=@(_clock());
        _diagnosticPublishedRecipeEvidence=[evidence copy];
    }
#endif
    _lifetime=submittedLifetime;
}

- (NSDictionary *)inheritedManualPromotionProofForSnapshot:(NSDictionary *)s now:(double)now {
    NSDictionary *parent=SGInheritedParentContextProof(s);
    NSDictionary *prior=_futureManualPriorSnapshot,*queue=nil;
    NSDictionary *observation=_futureManualLastOutgoingSnapshot,*promoted=_futureManualPromotionSnapshot;
    double observedAt=_futureManualPromotionAt;
    NSDictionary *recipeEcho=_futureManualRecipeEcho;
    if(!parent||!prior||!observation||!promoted||!_futureManualPriorQueueWitness||
       !_futureManualPriorAdmission||!recipeEcho||!isfinite(now)||
       _futureManualPriorAdmissionAt<=0||_futureManualPriorGeneration.unsignedIntegerValue!=_generation||
       ![_futureManualPriorPair isEqual:SGPair(prior)]||
       ![parent[@"owner"]isEqual:_futureManualRecipeProof[@"owner"]]||
       ![parent[@"parentContextMetadata"]isEqual:_futureManualRecipeProof[@"parentContextMetadata"]]||
       ![s[@"enabled"]isEqual:@YES]||![self eligible:s]||![s[@"playing"]isEqual:@YES]||
       ![s[@"paused"]isEqual:@NO]||!SGText(s[@"playbackID"]).length||
       [s[@"playbackID"]isEqual:prior[@"playbackID"]]||
       ![s[@"sessionID"]isEqual:prior[@"sessionID"]]||![s[@"contextURI"]isEqual:prior[@"contextURI"]]||
       ![s[@"controlRevision"]isEqual:prior[@"controlRevision"]]||
       ![prior[@"nextURI"]isEqual:s[@"uri"]]||![prior[@"nextUID"]isEqual:s[@"uid"]]||
       ![promoted[@"playbackID"]isEqual:s[@"playbackID"]]||
       ![promoted[@"uri"]isEqual:s[@"uri"]]||![promoted[@"uid"]isEqual:s[@"uid"]]||
       ![observation[@"uri"]isEqual:prior[@"uri"]]||![observation[@"uid"]isEqual:prior[@"uid"]]||
       ![observation[@"nextURI"]isEqual:prior[@"nextURI"]]||![observation[@"nextUID"]isEqual:prior[@"nextUID"]]||
       ![observation[@"sessionID"]isEqual:prior[@"sessionID"]]||![observation[@"contextURI"]isEqual:prior[@"contextURI"]]||
       ![observation[@"playbackID"]isEqual:prior[@"playbackID"]]||
       ![observation[@"controlRevision"]isEqual:prior[@"controlRevision"]]||
       ![recipeEcho[@"echoed"]isEqual:@YES]||![recipeEcho[@"targetOpaqueFieldsVerified"]isEqual:@YES]||
       ![recipeEcho[@"targetRole"]isEqual:@"next"]||![recipeEcho[@"targetRawIndex"]isEqual:@0]||
       ![recipeEcho[@"targetIdentity"]isEqual:@[prior[@"nextURI"],prior[@"nextUID"]]]||
       ![recipeEcho[@"priorRevision"]isEqual:_futureManualPriorQueueWitness[@"queueRevision"]]||
       !SGUnsignedDecimalString(recipeEcho[@"priorRevision"])||
       !SGUnsignedDecimalString(recipeEcho[@"queueRevision"])||
       !isfinite(observedAt)||observedAt<_futureManualLastOutgoingAt||
       now-observedAt>3.0)return nil;
    queue=[s[@"orderedQueueWitness"]isKindOfClass:NSDictionary.class]?s[@"orderedQueueWitness"]:_autoQueue;
    double received=[queue[@"receivedAt"]doubleValue];
    NSArray *binding=[self futureNativeBinding:s];
    if(!queue||!binding||![queue[@"boundIdentity"]isEqual:binding]||
       !isfinite(received)||received>now||now-received>1.0||received<observedAt||
       ![queue[@"currentProvider"]isEqual:@"queue"]||
       ![queue[@"currentStructurallyComplete"]isEqual:@YES]||
       ![queue[@"currentURI"]isEqual:s[@"uri"]]||![queue[@"currentUID"]isEqual:s[@"uid"]])return nil;
    NSNumber *verifiedIncomingCue=observation[@"manualCatalogueObservedIncomingCue"];
    if(verifiedIncomingCue){
        // The player position and renderer source cue need not share an origin.
        // For this catalogue return, the promoted row must itself confirm both
        // its rendered entry projection and the exact recipe queued for B/C.
        NSDictionary *map=[queue[@"currentMetadata"]isKindOfClass:NSDictionary.class]?queue[@"currentMetadata"]:nil;
        NSString *cue=map[@"audio.fade_in_start_time"];
        if(!SGUnsignedDecimalString(cue)||![cue isEqual:verifiedIncomingCue.stringValue]||
           ![queue[@"currentCanonicalMode"]isEqual:@"auto"]||
           ![_futureManualRecipeExpected isEqual:map[SGRecipeKey]])return nil;
    }
    NSDictionary *nativePromotion=@{@"kind":@"natural-next-to-current-v1",
        @"observedAt":@(observedAt),@"fromPlaybackID":prior[@"playbackID"],@"toPlaybackID":s[@"playbackID"],
        @"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"controlRevision":s[@"controlRevision"],
        @"outgoingURI":prior[@"uri"],@"outgoingUID":prior[@"uid"],
        @"promotedURI":s[@"uri"],@"promotedUID":s[@"uid"]};
    NSDictionary *provenance=@{@"priorQueueWitness":_futureManualPriorQueueWitness,
        @"priorSnapshot":prior,@"priorPairAdmission":_futureManualPriorAdmission,
        @"priorAdmissionAt":@(_futureManualPriorAdmissionAt),@"naturalPromotion":nativePromotion};
    NSDictionary *admission=SGAutoDJOrderedPromotedManualPairAdmission(queue,s,now,provenance);
    if(![admission[@"allowed"]isEqual:@YES]||![admission[@"rendererVerified"]isEqual:@NO])return nil;
    NSUInteger coordinatorGeneration=_futurePair?[_futurePair.status[@"generation"]unsignedIntegerValue]:1;
    if(!coordinatorGeneration)coordinatorGeneration=1;
    NSDictionary *naturalProof=@{@"schema":@"vitrine.autodj.manual-queue-natural-promotion.v1",
        @"observed":@YES,@"typedControlInvalidated":@NO,
        @"evidenceSource":@"runtime-sequential-playback-observation",
        @"rendererVerified":@NO,@"nativeConsumptionVerified":@NO,
        @"futurePairGeneration":@(coordinatorGeneration),@"priorRecipeEcho":recipeEcho,
        @"parentContextOwner":parent[@"owner"],
        @"parentContextMetadata":parent[@"parentContextMetadata"],
        @"recipeWriteRevision":recipeEcho[@"priorRevision"],
        @"recipeTargetIdentity":recipeEcho[@"targetIdentity"],
        @"pairAdmission":admission,@"naturalPromotion":nativePromotion,
        @"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],
        @"controlRevision":s[@"controlRevision"],@"fromPlaybackID":prior[@"playbackID"],
        @"toPlaybackID":s[@"playbackID"],@"outgoingIdentity":@[prior[@"uri"],prior[@"uid"]],
        @"incomingIdentity":@[s[@"uri"],s[@"uid"]],@"nextIdentity":@[s[@"nextURI"],s[@"nextUID"]]};
    NSDictionary *proof=@{@"queueWitness":queue,@"snapshot":s,@"provenance":provenance,
        @"admission":admission,@"naturalPromotionProof":naturalProof,
        @"inheritedParentContextProof":parent,@"parentContextOwner":parent[@"owner"],
        @"parentContextMetadata":parent[@"parentContextMetadata"]};
    if(![_futureManualPriorPair isEqual:SGPair(s)]){
        // The newly promoted manual CURRENT becomes the immutable predecessor
        // for the next natural handoff. This does not assert renderer use.
        _futureManualPriorPair=[SGPair(s) copy];_futureManualPriorQueueWitness=[queue copy];
        _futureManualPriorSnapshot=[s copy];_futureManualPriorAdmission=[admission copy];
        _futureManualPriorAdmissionAt=now;_futureManualPriorGeneration=@(_generation);
        _futureManualLastOutgoingSnapshot=nil;_futureManualPromotionSnapshot=nil;
        _futureManualLastOutgoingAt=0;_futureManualPromotionAt=0;_futureManualRecipeEcho=nil;
        _futureManualRecipeProof=[parent copy];
    }
    _futureManualCurrentProof=proof;
    return proof;
}
- (void)observeInheritedManualTransition:(NSDictionary *)s now:(double)now {
    if(!_autoActive||!isfinite(now)||!SGInheritedParentContextProof(s)||
       ![s[@"enabled"]isEqual:@YES]||![self eligible:s]||![s[@"playing"]isEqual:@YES]||
       ![s[@"paused"]isEqual:@NO])return;
    if(_futureManualPriorSnapshot&&_futureManualPriorGeneration.unsignedIntegerValue==_generation&&
       [_futureManualPriorPair isEqual:SGPair(_futureManualPriorSnapshot)]&&
       [s[@"sessionID"]isEqual:_futureManualPriorSnapshot[@"sessionID"]]&&
       [s[@"contextURI"]isEqual:_futureManualPriorSnapshot[@"contextURI"]]&&
       [s[@"controlRevision"]isEqual:_futureManualPriorSnapshot[@"controlRevision"]]&&
       [s[@"uri"]isEqual:_futureManualPriorSnapshot[@"uri"]]&&[s[@"uid"]isEqual:_futureManualPriorSnapshot[@"uid"]]&&
       [s[@"nextURI"]isEqual:_futureManualPriorSnapshot[@"nextURI"]]&&[s[@"nextUID"]isEqual:_futureManualPriorSnapshot[@"nextUID"]]){
        NSDictionary *plan=nil;
        for(NSDictionary *candidate in @[_futurePlan?:@{},_autoCurrent[@"plan"]?:@{},_plan?:@{}]){
            NSDictionary *occurrence=[candidate[@"pairOccurrence"]isKindOfClass:NSDictionary.class]?candidate[@"pairOccurrence"]:nil;
            if([occurrence[@"sessionID"]isEqual:s[@"sessionID"]]&&
               [occurrence[@"contextURI"]isEqual:s[@"contextURI"]]&&
               [occurrence[@"playbackID"]isEqual:s[@"playbackID"]]&&
               [occurrence[@"controlRevision"]isEqual:s[@"controlRevision"]]&&
               [occurrence[@"outgoingURI"]isEqual:s[@"uri"]]&&[occurrence[@"outgoingUID"]isEqual:s[@"uid"]]&&
               [occurrence[@"incomingURI"]isEqual:s[@"nextURI"]]&&[occurrence[@"incomingUID"]isEqual:s[@"nextUID"]]){plan=candidate;break;}
        }
        NSDictionary *admittedBounds=SGVerifiedNativeSourceBounds(_futureManualPriorSnapshot,_futureManualPriorAdmissionAt);
        NSDictionary *liveBounds=SGVerifiedNativeSourceBounds(s,now);
        BOOL unchangedBounds=admittedBounds&&[plan[@"sourceDurationToken"]isEqual:admittedBounds[@"token"]]&&
            (!liveBounds||([liveBounds[@"outgoingSeconds"]isEqual:admittedBounds[@"outgoingSeconds"]]&&
                           [liveBounds[@"incomingSeconds"]isEqual:admittedBounds[@"incomingSeconds"]]));
        if([_autoCurrent[@"inheritedManualQueuePromotion"]isEqual:@YES]&&
           [plan isEqual:_autoCurrent[@"plan"]]){
            // Future analysis has catalogue lengths instead of the current
            // pair's duration token. After exact promotion, verify those same
            // lengths against a typed witness bound to the new playback.
            NSDictionary *lengths=plan[@"sourceDurationsMs"];
            double outgoingSeconds=[lengths[s[@"uri"]]doubleValue]/1000.;
            double incomingSeconds=[lengths[s[@"nextURI"]]doubleValue]/1000.;
            NSDictionary *witness=admittedBounds?:liveBounds;
            unchangedBounds=outgoingSeconds>0&&incomingSeconds>0&&
                [witness[@"outgoingSeconds"]doubleValue]==outgoingSeconds&&
                [witness[@"incomingSeconds"]doubleValue]==incomingSeconds&&
                (!liveBounds||([liveBounds[@"outgoingSeconds"]doubleValue]==outgoingSeconds&&
                               [liveBounds[@"incomingSeconds"]doubleValue]==incomingSeconds));
        }
        double cue=[plan[@"startAms"]doubleValue]/1000.,windowEnd=cue+[plan[@"durationMs"]doubleValue]/1000.;
        double position=[s[@"position"]doubleValue];
        double projectedEnd=[s[@"duration"]doubleValue];
        BOOL nativeLeadIn=isfinite(projectedEnd)&&projectedEnd>0&&
            fabs(cue-projectedEnd-3.0)<=.05&&position>=projectedEnd;
        NSDictionary *replay=_firstRefreshResult[@"inheritedQueueReplay"];
        NSString *catalogueIteration=_futureManualPriorAdmission[@"manualCatalogueReturnIteration"];
        NSNumber *incomingCue=SGCanonicalEpoch(plan,@"startBms");
        BOOL cataloguePrepared=catalogueIteration||[_futureManualPriorAdmission[@"twoExplicitManualRows"]isEqual:@YES]||
            [_futureManualPriorAdmission[@"manualStationReturn"]isEqual:@YES];
        BOOL exactCatalogueReplay=cataloguePrepared&&incomingCue&&
            [_firstRefreshState isEqual:@"first-A-B-inherited-queue-mode"]&&
            SGCurrentRefreshIdentityMatches(_firstRefreshReceipt,s)&&
            [replay[@"plannedTimingEchoVerified"]isEqual:@YES]&&[replay[@"semanticQueuePreserved"]isEqual:@YES]&&
            [_futureManualRecipeEcho[@"echoed"]isEqual:@YES];
        // With a zero entry the incoming position alone cannot distinguish a
        // skip. The observed source/presentation offset and the native replay
        // must place the outgoing sample inside its verified final overlap.
        NSDictionary *nativeTiming=replay[@"semanticComparison"][@"timingAfter"];
        NSNumber *span=SGCanonicalEpoch(plan,@"durationMs");
        BOOL measuredReplay=exactCatalogueReplay&&[replay[@"pairBinding"]isEqual:SGPair(s)]&&
            [nativeTiming[@"startAms"]isEqual:plan[@"startAms"]]&&[nativeTiming[@"startBms"]isEqual:incomingCue]&&
            [nativeTiming[@"durationMs"]isEqual:span]&&[nativeTiming[@"overlapMs"]isEqual:span];
        // An adopted manual B/C plan has no A receipt of its own. For the
        // following manual promotion compare the fresh native B/C envelopes
        // and the current B recipe against the plan actually adopted on B.
        BOOL measuredAdopted=NO;
        if(cataloguePrepared&&unchangedBounds&&[_autoCurrent[@"inheritedManualQueuePromotion"]isEqual:@YES]&&
           [_autoCurrent[@"plan"]isEqual:plan]&&[_futureManualRecipeEcho[@"echoed"]isEqual:@YES]&&
           [_futureManualRecipeEcho[@"targetOpaqueFieldsVerified"]isEqual:@YES]&&[_futureManualRecipeEcho[@"targetRole"]isEqual:@"next"]&&
           [_futureManualRecipeEcho[@"targetRawIndex"]isEqual:@0]&&[_futureManualRecipeEcho[@"targetIdentity"]isEqual:@[s[@"nextURI"]?:@"",s[@"nextUID"]?:@""]]&&
           [SGFreshOrderedCurrentMap(s,now)[SGRecipeKey]isEqual:plan[@"recipe"]]){
            NSDictionary *witness=liveBounds?:admittedBounds;
            NSDictionary *envelope=SGActivePromotionEnvelope(s,now,[witness[@"outgoingSeconds"]doubleValue],
                [witness[@"incomingSeconds"]doubleValue]);
            measuredAdopted=[envelope[@"fadeOutStartMs"]isEqual:plan[@"startAms"]]&&
                [envelope[@"fadeInStartMs"]isEqual:incomingCue]&&[envelope[@"fadeOutDurationMs"]isEqual:span]&&
                [envelope[@"overlapMs"]isEqual:span];
        }
        BOOL zeroEntryWindow=(measuredReplay||measuredAdopted)&&incomingCue.unsignedLongLongValue==0&&span.unsignedLongLongValue>0&&
            isfinite(projectedEnd)&&projectedEnd>0&&fabs(cue-projectedEnd-3.0)<=.05&&
            position>=projectedEnd-fmin(span.doubleValue/1000.,3.0)&&position<=projectedEnd;
        BOOL catalogueEntryProjected=((exactCatalogueReplay||measuredAdopted)&&incomingCue.unsignedLongLongValue>0)||zeroEntryWindow;
        // The promoted source must match this entry and echo both plans.
        if(unchangedBounds&&isfinite(cue)&&isfinite(windowEnd)&&isfinite(position)&&position>=0&&
           (position>=cue||nativeLeadIn||catalogueEntryProjected)&&position<=windowEnd){
            NSMutableDictionary *observed=[s mutableCopy];
            if(catalogueEntryProjected)observed[@"manualCatalogueObservedIncomingCue"]=incomingCue;
            _futureManualLastOutgoingSnapshot=[observed copy];_futureManualLastOutgoingAt=now;
        }
        return;
    }
    if(_futureManualPriorSnapshot&&_futureManualPriorGeneration.unsignedIntegerValue==_generation&&
       ![s[@"playbackID"]isEqual:_futureManualPriorSnapshot[@"playbackID"]]&&
       [s[@"sessionID"]isEqual:_futureManualPriorSnapshot[@"sessionID"]]&&
       [s[@"contextURI"]isEqual:_futureManualPriorSnapshot[@"contextURI"]]&&
       [s[@"controlRevision"]isEqual:_futureManualPriorSnapshot[@"controlRevision"]]&&
       [s[@"uri"]isEqual:_futureManualPriorSnapshot[@"nextURI"]]&&
       [s[@"uid"]isEqual:_futureManualPriorSnapshot[@"nextUID"]]&&
       isfinite(_futureManualLastOutgoingAt)&&now>=_futureManualLastOutgoingAt&&
       now-_futureManualLastOutgoingAt<=3.0){
        NSNumber *incomingCue=_futureManualLastOutgoingSnapshot[@"manualCatalogueObservedIncomingCue"];
        double entrySeconds=incomingCue.doubleValue/1000.;
        double position=[s[@"position"]doubleValue];
        double elapsed=now-_futureManualLastOutgoingAt;
        // State refresh has a one-second timer in addition to player callbacks.
        // Permit one missed sampling boundary, with the incoming zero-entry
        // position bounded by the measured elapsed time and one timer period.
        BOOL boundedEntry=!incomingCue||(isfinite(position)&&position>=entrySeconds-.25&&position<=entrySeconds+3.0);
        if(incomingCue&&incomingCue.unsignedLongLongValue==0)
            boundedEntry=isfinite(position)&&position>=0&&elapsed<=2.0&&position<=elapsed+1.0;
        if(boundedEntry&&!_futureManualPromotionSnapshot){
            _futureManualPromotionSnapshot=[s copy];_futureManualPromotionAt=now;
        }
    }
}
- (NSDictionary *)futureSupervisor:(NSDictionary *)s {
    NSMutableDictionary *v=[s mutableCopy]?:[NSMutableDictionary dictionary];
    v[@"local"]=@([s[@"localOutput"] boolValue]);
    v[@"playing"]=@([self eligible:s] && ![s[@"preserveUpcomingGapless"] boolValue]);
    v[@"contextOptedIn"]=@([self modeReady:s]);
    v[@"nextTrack"]=@{@"uri":SGText(s[@"nextURI"]),@"uid":SGText(s[@"nextUID"])};
    NSDictionary *inheritedProof=SGInheritedParentContextProof(s);
    if(inheritedProof)v[@"inheritedParentContextProof"]=inheritedProof;
    else [v removeObjectForKey:@"inheritedParentContextProof"];
    NSDictionary *promotion=[self inheritedManualPromotionProofForSnapshot:s now:_clock()];
    if(!promotion){
        NSDictionary *saved=_futureManualCurrentProof;
        NSDictionary *natural=saved[@"naturalPromotionProof"];
        NSArray *incoming=natural[@"incomingIdentity"],*next=natural[@"nextIdentity"];
        NSDictionary *savedParent=saved[@"inheritedParentContextProof"];
        if([natural[@"toPlaybackID"]isEqual:s[@"playbackID"]]&&incoming.count==2&&next.count==2&&
           [incoming[0]isEqual:s[@"uri"]]&&[incoming[1]isEqual:s[@"uid"]]&&
           [next[0]isEqual:s[@"nextURI"]]&&[next[1]isEqual:s[@"nextUID"]]&&
           [savedParent[@"owner"]isEqual:inheritedProof[@"owner"]]&&
           [savedParent[@"parentContextMetadata"]isEqual:inheritedProof[@"parentContextMetadata"]])promotion=saved;
    }
    if(promotion){v[@"promotedManualCurrentProof"]=promotion;
        v[@"naturalPromotionProof"]=promotion[@"naturalPromotionProof"]?:NSNull.null;}
    else{[v removeObjectForKey:@"promotedManualCurrentProof"];[v removeObjectForKey:@"naturalPromotionProof"];}
    // The verified source end is only a conservative outer bound. If the
    // current A/B plan is known, stop before its incoming cue because B may
    // already be consuming the native overlap. Neither bound proves renderer
    // preload freshness.
    double now=_clock();NSDictionary *bounds=SGVerifiedNativeSourceBounds(s,now);
    if(bounds){
        double deadline=[bounds[@"outgoingSeconds"]doubleValue];
        NSDictionary *currentPlan=[_plan isKindOfClass:NSDictionary.class]?_plan:nil;
        double cue=[currentPlan[@"startAms"]doubleValue]/1000.;
        if(currentPlan&&[_pair isEqual:SGPair(s)]&&isfinite(cue)&&cue>=0&&cue<deadline)deadline=cue;
        NSNumber *control=SGCanonicalEpoch(s,@"controlRevision");
        NSArray *binding=@[SGText(s[@"sessionID"]),SGText(s[@"contextURI"]),SGText(s[@"playbackID"]),
            SGText(s[@"uri"]),SGText(s[@"uid"]),control?[control description]:@""];
        if(isfinite(deadline)&&deadline>0){v[@"sourceDeadlineSeconds"]=@(deadline);v[@"sourceDeadlineBinding"]=binding;}
        else{[v removeObjectForKey:@"sourceDeadlineSeconds"];[v removeObjectForKey:@"sourceDeadlineBinding"];}
    }else{[v removeObjectForKey:@"sourceDeadlineSeconds"];[v removeObjectForKey:@"sourceDeadlineBinding"];}
    if(_autoCurrent){
        NSArray *out=_autoCurrent[@"out"],*in=_autoCurrent[@"in"];
        BOOL sameScope=out.count==2&&in.count==2&&[out[0] isEqual:SGText(s[@"uri"])]&&[out[1] isEqual:SGText(s[@"uid"])]&&[SGText(_autoCurrent[@"sessionID"]) isEqual:SGText(s[@"sessionID"])]&&[SGText(_autoCurrent[@"contextURI"]) isEqual:SGText(s[@"contextURI"])] ;
        BOOL same=sameScope&&[in[0] isEqual:SGText(s[@"nextURI"])]&&[in[1] isEqual:SGText(s[@"nextUID"])];
        if(same){
            if(_autoEntryConstraint)v[@"entryConstraint"]=_autoEntryConstraint;
            else if([_autoCurrent[@"plan"] isKindOfClass:NSDictionary.class])v[@"entryConstraintInvalid"]=@YES;
        }else if(sameScope&&[_autoCurrent[@"plan"] isKindOfClass:NSDictionary.class])v[@"entryConstraintInvalid"]=@YES;
    }
    return [v copy];
}
- (void)refreshEntryConstraintForSnapshot:(NSDictionary *)s {
    _autoEntryConstraint=nil;
    if(!_autoCurrent||![_autoCurrent[@"plan"] isKindOfClass:NSDictionary.class])return;
    _autoEntryConstraint=[[SGAutoDJEntryConstraint alloc] initWithPlan:_autoCurrent[@"plan"] pairID:SGText(_autoCurrent[@"pairID"]) sessionID:SGText(s[@"sessionID"]) contextURI:SGText(s[@"contextURI"]) controlRevision:[s[@"controlRevision"] unsignedLongLongValue] outgoingIdentity:_autoCurrent[@"out"] incomingIdentity:_autoCurrent[@"in"]];
}
- (void)setFuturePairDurationRequestBuilder:(NSData *(^)(NSArray<NSString *> *))builder {
    if(_futureExclusive)[self stopFuturePair];_futureDurationRequest=[builder copy];
}
- (BOOL)armFuturePairWithError:(NSString **)error {
    if(error)*error=nil;
    if(!NSThread.isMainThread||_autoActive||_futureExclusive||_pending||_ownedRecipe||_restoreNeeded||!_transport||!_prepareMetadata||!_futureDurationRequest||
       [[_modes status][@"owned"]unsignedIntegerValue]||[[_modes status][@"operations"]unsignedIntegerValue]||
       [[_recipes status][@"owned"]unsignedIntegerValue]||[[_recipes status][@"operations"]unsignedIntegerValue]){
        if(error)*error=@"Future experiment requires Main, native bridge, idle arbiter and no owned metadata";return NO;
    }
    SGAutoDJFuturePair *candidate=[SGAutoDJFuturePair new];NSDictionary *s=_snapshot();
    if(![candidate beginWithSupervisor:[self futureSupervisor:s] exclusiveAdmission:YES now:_clock() error:error])return NO;
    [self cancelWork];_pair=nil;_plan=nil;_futurePair=candidate;_futureExclusive=YES;_futureCleaning=NO;_futurePollAt=0;
    _futureLeaseSID=[s[@"sessionID"]copy];_futureLeaseContext=[s[@"contextURI"]copy];_futurePlan=nil;_futureOriginalScope=nil;_futureOriginalControl=[s[@"controlRevision"]copy];_futureOriginalBlend=[s[@"blendSeconds"]copy];_futureEvidenceAt=0;_futureEvidenceScope=nil;[self note:@"future-preparing" detail:@"Preparing the real future B/C pair while current A continues"];
    return YES;
}
- (void)futureCancelTokens {
    if(_futureModeToken)[_modes completeOperationID:_futureModeToken outcome:SGAutoDJModeLeaseUnknownOutcome];
    if(_futureRecipeToken)[_recipes completeOperationID:_futureRecipeToken outcome:SGAutoDJRecipeLeaseUnknownOutcome];
    if(_futureCleanup){if([_futureCleanup[@"leaseKind"]isEqual:@"recipe"])[_recipes completeOperationID:_futureCleanup[@"operationID"] outcome:SGAutoDJRecipeLeaseUnknownOutcome];
        else [_modes completeOperationID:_futureCleanup[@"operationID"] outcome:SGAutoDJModeLeaseUnknownOutcome];}
    _futureModeToken=_futureRecipeToken=nil;_futureCleanup=nil;_futureCleanupAck=NO;_futureAction=nil;_futureWrite=nil;
    _futureMutationBaselineQueue=nil;
}
- (void)stopFuturePair {
    if(_autoActive){[self automaticStopForControl:@"Explicit future stop"];return;}
    if(!_futureExclusive)return;
    [_futurePair stop];[self futureCancelTokens];[self cancelWork];_futureCleaning=YES;_futurePollAt=0;_futureEvidenceAt=0;_futureEvidenceScope=nil;
    [self note:@"future-cleanup" detail:@"Future admission stopped; retaining baselines until native metadata restoration is observed"];
}
#if SG_DRIVER
- (NSDictionary *)diagnosticBoundForwardPlan {
    NSDictionary *s=_snapshot();
    NSArray *forward=s[@"futureIdentities"];
    if(![s[@"enabled"] boolValue] || ![s[@"localOutput"] boolValue] || [s[@"paused"] boolValue] ||
       forward.count<2 || ![_futurePlan[@"recipe"] length]) return nil;
    NSDictionary *first=forward[0], *second=forward[1];
    if(![first[@"uri"] isEqual:s[@"nextURI"]] || ![first[@"uid"] isEqual:s[@"nextUID"]] ||
       [first[@"uid"] isEqual:second[@"uid"]] ||
       ![_futurePlan[@"pairOccurrence"] isEqual:SGPlanOccurrence(s,first[@"uri"],first[@"uid"],second[@"uri"],second[@"uid"])])
        return nil;
    return @{@"plan":_futurePlan, @"currentURI":s[@"uri"], @"currentUID":s[@"uid"]};
}
#endif

- (NSDictionary *)futurePairStatus {
    NSMutableDictionary *s=[[_futurePair status]mutableCopy]?:[NSMutableDictionary dictionary];
    s[@"exclusiveAdmission"]=@(_futureExclusive);s[@"cleaning"]=@(_futureCleaning);
    if(_futurePlan){NSMutableDictionary*safe=[_futurePlan mutableCopy];[safe removeObjectForKey:@"recipe"];s[@"plan"]=safe;}
    s[@"modeLeases"]=[_modes status];s[@"recipeLeases"]=[_recipes status];return [s copy];
}
- (NSArray *)futureLeaseRecords:(NSDictionary *)q snapshot:(NSDictionary *)s {
    NSMutableArray *records=[NSMutableArray array];NSMutableSet *uids=[NSMutableSet set];
    NSDictionary *current=SGLeaseTrack(s,NO);
    if(_autoDraining){NSDictionary*m=q[@"currentMetadata"];current=[q[@"currentComplete"]isEqual:@YES]&&[m isKindOfClass:NSDictionary.class]?@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"uri":s[@"uri"],@"uid":s[@"uid"],@"metadata":m,@"canonicalMode":q[@"canonicalCurrentMode"]?:@"unknown"}:nil;}
#if SG_DRIVER
    if(_autoDraining&&[q[@"currentProvider"]isEqual:@"queue"]&&
       [q[@"currentStructurallyComplete"]isEqual:@YES]){
        NSDictionary *identity=SGLeaseTrack(s,NO);
        if([_modes priorModeForOwnedTrack:identity])
            current=@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"uri":s[@"uri"],
                @"uid":s[@"uid"],@"metadata":q[@"currentMetadata"],@"canonicalMode":q[@"currentCanonicalMode"]?:@"unknown"};
    }
#endif
    NSDictionary *inheritedProof=SGInheritedParentContextProof(s);
    if(inheritedProof&&[q[@"currentProvider"]isEqual:@"queue"]&&
       [q[@"currentStructurallyComplete"]isEqual:@YES]){
        NSDictionary *identity=SGLeaseTrack(s,NO);
        if([_recipes priorRecipeForOwnedTrack:identity])
            current=@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"uri":s[@"uri"],
                @"uid":s[@"uid"],@"metadata":q[@"currentMetadata"],@"canonicalMode":q[@"currentCanonicalMode"]?:@"unknown"};
    }
    if(_autoDraining&&current&&!q[@"canonicalCurrentMode"]){
        // Whole current and PREVIOUS maps remain separate. An exact fresh
        // canonical scalar can prove mode restoration without changing the
        // current-source metadata projection or authorizing recipe settlement.
        for(NSDictionary*row in q[@"previousTracks"]){if(![row[@"initialSegment"]isEqual:@YES])break;if([row[@"complete"]isEqual:@YES]&&[row[@"uri"]isEqual:s[@"uri"]]&&[row[@"uid"]isEqual:s[@"uid"]]){NSMutableDictionary*c=[current mutableCopy];c[@"canonicalMode"]=row[@"canonicalMode"]?:@"unknown";current=c;break;}}
    }
    if(current){if(q[@"canonicalCurrentMode"]){NSMutableDictionary*c=[current mutableCopy];c[@"canonicalMode"]=q[@"canonicalCurrentMode"];current=c;}[records addObject:current];[uids addObject:current[@"uid"]];}
    for(NSDictionary *row in q[@"nextTracks"]){
        if(![row[@"initialSegment"]isEqual:@YES])break;
        BOOL manualRecipeRow=SGInheritedParentContextProof(s)&&[row[@"provider"]isEqual:@"queue"]&&[row[@"structurallyComplete"]isEqual:@YES];
        if(!([row[@"complete"]isEqual:@YES]||manualRecipeRow)||![row[@"metadata"]isKindOfClass:NSDictionary.class]||[uids containsObject:row[@"uid"]])continue;
        if(records.count>=256)return nil;[uids addObject:row[@"uid"]];
        [records addObject:@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"uri":row[@"uri"],@"uid":row[@"uid"],@"metadata":row[@"metadata"],@"canonicalMode":row[@"canonicalMode"]?:@"unknown"}];
    }
    if(_autoDraining){
        for(NSDictionary*row in q[@"previousTracks"]){
            if(![row[@"initialSegment"]isEqual:@YES])break;
            BOOL complete=[row[@"complete"]isEqual:@YES]||[row[@"cleanupComplete"]isEqual:@YES];
            if([row[@"provider"]isEqual:@"queue"]&&[row[@"structurallyComplete"]isEqual:@YES])
                complete=[_modes priorModeForOwnedTrack:@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],
                    @"uri":row[@"uri"],@"uid":row[@"uid"]}]!=nil||
                    [_recipes priorRecipeForOwnedTrack:@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],
                    @"uri":row[@"uri"],@"uid":row[@"uid"]}]!=nil;
            if(!complete||![row[@"metadata"]isKindOfClass:NSDictionary.class]||[uids containsObject:row[@"uid"]])continue;
            if(records.count>=256)return nil;[uids addObject:row[@"uid"]];
            [records addObject:@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"uri":row[@"uri"],@"uid":row[@"uid"],@"metadata":row[@"metadata"],@"canonicalMode":row[@"canonicalMode"]?:@"unknown"}];
        }
    }
    return [records copy];
}
- (BOOL)automaticAdmitRecipeOnlyFutureAction:(NSDictionary *)action snapshot:(NSDictionary *)s error:(NSString **)error {
    if(!_autoActive)return YES;
    NSDictionary *proof=SGInheritedParentContextProof(s);
    if(!proof||![action[@"inheritedParentContextProof"]isEqual:proof]||
       ![action[@"purpose"]isEqual:@"publishFutureRecipe"]||![action[@"kind"]isEqual:@"queueRecipe"]||
       ![action[@"role"]isEqual:@"next"]||![action[@"rawIndex"]isEqual:@0]||
       ![action[@"outgoingIdentity"]isEqual:@[action[@"uri"],action[@"uid"]]]||
       ![action[@"incomingIdentity"]isEqual:@[action[@"adjacentURI"],action[@"adjacentUID"]]]){
        if(error)*error=@"Inherited manual recipe action is not exact or owner-bound";return NO;
    }
    if(_autoCandidateID){
        NSDictionary *claims=[_autoClaims protectionSnapshot];
        BOOL bound=NO;for(NSDictionary *r in claims[@"recipeTracks"]){
            if([r[@"uri"]isEqual:action[@"uri"]]&&[r[@"uid"]isEqual:action[@"uid"]])bound=YES;
        }
        if(!bound){if(error)*error=@"Manual B recipe lacks its exact future protection claim";return NO;}
        return YES;
    }
    NSString *pairID=NSUUID.UUID.UUIDString;
    NSDictionary *out=[self automaticTrack:action[@"outgoingIdentity"] snapshot:s];
    NSDictionary *in=[self automaticTrack:action[@"incomingIdentity"] snapshot:s];
    SGAutoDJPairClaimProposal *proposal=[_autoClaims proposalForFuturePairID:pairID outgoingTrack:out incomingTrack:in error:error];
    if(![self automaticCommitProposal:proposal error:error])return NO;
    _autoCandidateID=pairID;return YES;
}
- (BOOL)futureReconcile:(NSDictionary *)q snapshot:(NSDictionary *)s enabled:(BOOL)enabled {
    NSArray *records=[self futureLeaseRecords:q snapshot:s];NSString *error=nil;NSDictionary*consumed=_autoActive&&!_autoDraining?SGConsumedTrack(s,[SGOccurrence(s)isEqual:_ownedOccurrence]?_ownedRecipe:nil):nil;
    return records&&[_modes reconcileEnabled:enabled sessionID:s[@"sessionID"] contextURI:s[@"contextURI"] records:records consumedOutgoingTrack:consumed expectedRecipe:consumed?_ownedRecipe:nil error:&error]&&
        [_recipes reconcileEnabled:enabled sessionID:s[@"sessionID"] contextURI:s[@"contextURI"] records:records error:&error];
}
- (void)futureAbort:(NSString *)reason {
    if(_autoActive){[self automaticFailCandidate:reason];return;}
    [self stopFuturePair];_retryAt=_clock()+10;[self note:@"future-cleanup" detail:reason?:@"Future operation outcome unknown; preserving owned metadata"];
}
- (NSArray *)futureNativeBinding:(NSDictionary *)s {
    NSNumber*revision=SGCanonicalEpoch(s,@"controlRevision");if(!revision)return nil;
    NSArray*occurrence=SGOccurrence(s);for(NSString*part in occurrence)if(!part.length)return nil;
    return @[occurrence[2],occurrence[4],occurrence[3],occurrence[0],occurrence[1],revision];
}
- (uint64_t)futureSeed:(NSArray *)uris {
    return SGPairSeedForURIs(uris);
}
- (void)retainManualRecipeOwnership:(NSDictionary *)identity recipe:(NSString *)recipe proof:(NSDictionary *)proof {
    if(!_futureManualRecipeOwnership)_futureManualRecipeOwnership=[NSMutableDictionary dictionary];
    for(NSArray *key in [_futureManualRecipeOwnership.allKeys copy]){
        NSDictionary *entry=_futureManualRecipeOwnership[key];
        if(![_recipes priorRecipeForOwnedTrack:entry[@"identity"]])
            [_futureManualRecipeOwnership removeObjectForKey:key];
    }
    NSArray *key=@[identity[@"sessionID"],identity[@"contextURI"],identity[@"uri"],identity[@"uid"]];
    _futureManualRecipeOwnership[key]=@{@"identity":identity,@"recipe":recipe,@"parentProof":proof};
}
- (void)futureDispatch:(NSDictionary *)action snapshot:(NSDictionary *)s {
    double dispatchedAt=_clock();NSUInteger admission=_generation;NSArray*dispatchScope=[self futureNativeBinding:s];if(!dispatchScope){[self futureAbort:@"Future supervisor binding is unknown"];return;}
    NSString *kind=action[@"kind"],*error=nil;NSString *service=SGPlayerService,*method=nil;NSData *payload=nil;
#if SG_DRIVER
    if([kind isEqual:@"update"]&&!_futureCleaning&&_futurePlan[@"diagnosticSelectorConfiguration"]&&
       ![_futurePlan[@"diagnosticSelectorConfiguration"]isEqual:SGDiagnosticRecipeConfiguration(s)]){
        _diagnosticRecipeComparison=@{@"state":@"incomparable",@"reason":@"Diagnostic selector changed before future publication"};
        [self futureAbort:@"incomparable: diagnostic selector changed before future publication"];return;
    }
#endif
    NSArray *uris=@[action[@"outgoingIdentity"][0]?:@"",action[@"incomingIdentity"][0]?:@""];
    if([kind isEqual:@"queue"]){method=@"GetQueue";payload=NSData.data;}
    else if([kind isEqual:@"mixability"]){service=@"spotify.mdata_esperanto.proto.MetadataService";method=@"Fetch";payload=SGAutoDJMixabilityFetchRequest(uris,&error);}
    else if([kind isEqual:@"durations"]){service=@"spotify.mdata_esperanto.proto.MetadataService";method=@"Fetch";payload=_futureDurationRequest(uris);}
    else if([kind isEqual:@"analysis"]){service=SGAutomixService;method=@"GetComputedTransitions";payload=SGAutoDJComputedTransitionsRequest(uris[0],uris[1],1,1,&error);}
    else if([kind isEqual:@"queueRecipe"]){
        NSDictionary *proof=SGInheritedParentContextProof(s);
        NSDictionary *manualSupervisor=[self futureSupervisor:s];
        NSDictionary *promoted=[manualSupervisor[@"promotedManualCurrentProof"]isKindOfClass:NSDictionary.class]?
            manualSupervisor[@"promotedManualCurrentProof"]:nil;
        NSDictionary *queue=_autoActive?_autoQueue:_futureSourceQueue;
        NSArray *rows=[queue[@"nextTracks"]isKindOfClass:NSArray.class]?queue[@"nextTracks"]:nil;
        NSDictionary *b=rows.count?rows[0]:nil,*c=rows.count>1?rows[1]:nil;
        NSNumber *generation=SGCanonicalEpoch(queue,@"acceptedGeneration");
        double received=[queue[@"receivedAt"]doubleValue],now=_clock();
        NSData *wire=[queue[@"setQueueSourceWire"]isKindOfClass:NSData.class]?queue[@"setQueueSourceWire"]:nil;
        BOOL contextCurrent=[queue[@"currentProvider"]isEqual:@"context"]&&
            [queue[@"currentComplete"]isEqual:@YES]&&[queue[@"currentStructurallyComplete"]isEqual:@YES];
        NSDictionary *promotedAdmission=promoted[@"admission"];
        BOOL promotedQueueCurrent=[queue[@"currentProvider"]isEqual:@"queue"]&&
            [queue[@"currentStructurallyComplete"]isEqual:@YES]&&
            [queue[@"currentCanonicalMode"]isEqual:@"auto"]&&
            [promotedAdmission[@"allowed"]isEqual:@YES]&&
            [promotedAdmission[@"providerPolicy"]isEqual:@"manual-next-to-current-promotion-v1"]&&
            [promotedAdmission[@"boundIdentity"]isEqual:dispatchScope]&&
            [promotedAdmission[@"outgoingIdentity"]isEqual:@[s[@"uri"],s[@"uid"]]]&&
            [promotedAdmission[@"incomingIdentity"]isEqual:@[s[@"nextURI"],s[@"nextUID"]]]&&
            [promoted[@"snapshot"][@"playbackID"]isEqual:s[@"playbackID"]]&&
            [promoted[@"snapshot"][@"uri"]isEqual:s[@"uri"]]&&
            [promoted[@"snapshot"][@"uid"]isEqual:s[@"uid"]]&&
            [promoted[@"parentContextOwner"]isEqual:proof[@"owner"]]&&
            [promoted[@"parentContextMetadata"]isEqual:proof[@"parentContextMetadata"]];
        BOOL autoplayCurrent=NO;
#if SG_DRIVER
        autoplayCurrent=[action[@"autoplaySetQueue"]isEqual:@YES]&&
            [s[@"diagnosticAutoplaySetQueue"]isEqual:@YES]&&
            [queue[@"currentProvider"]isEqual:@"autoplay"]&&[queue[@"currentComplete"]isEqual:@YES]&&
            [b[@"complete"]isEqual:@YES]&&[c[@"complete"]isEqual:@YES]&&
            (!self->_futureManualRecipeIdentity||
             ![self->_recipes priorRecipeForOwnedTrack:self->_futureManualRecipeIdentity]);
#endif
        BOOL twoManualInserts=SGAutoDJOrderedHasTwoExplicitManualRows(queue,s[@"contextURI"]);
        BOOL stationReturn=[action[@"manualStationReturn"]isEqual:@YES]&&SGAutoDJOrderedManualStationReturn(queue,s[@"contextURI"],1);
        BOOL recommendationManualCurrent=[queue[@"currentProvider"]isEqual:@"autoplay"]&&(twoManualInserts||stationReturn);
        NSString *futureProvider=autoplayCurrent?@"autoplay":@"queue";
        NSString *seedReturnIteration=action[@"manualSeedReturnIteration"];
        BOOL seedReturn=seedReturnIteration&&promotedQueueCurrent&&
            [seedReturnIteration isEqual:SGAutoDJOrderedManualSeedReturnIteration(queue,s[@"contextURI"],1)];
        NSString *catalogueIteration=action[@"manualCatalogueReturnIteration"];
        BOOL catalogueReturn=catalogueIteration&&(contextCurrent||promotedQueueCurrent)&&
            [catalogueIteration isEqual:SGAutoDJOrderedManualCatalogueReturnIteration(queue,s[@"contextURI"],1)];
        BOOL exactQueue=(!action[@"manualStationReturn"]||stationReturn)&&(!seedReturnIteration||seedReturn)&&(!catalogueIteration||catalogueReturn)&&wire&&wire.length<=4*1024*1024&&generation&&generation.unsignedLongLongValue>0&&
            [queue[@"boundIdentity"]isEqual:dispatchScope]&&(contextCurrent||promotedQueueCurrent||autoplayCurrent||recommendationManualCurrent)&&
            [queue[@"currentURI"]isEqual:s[@"uri"]]&&[queue[@"currentUID"]isEqual:s[@"uid"]]&&
            rows.count>=2&&[b[@"initialSegment"]isEqual:@YES]&&[c[@"initialSegment"]isEqual:@YES]&&
            [b[@"provider"]isEqual:futureProvider]&&(seedReturn||catalogueReturn||stationReturn||[c[@"provider"]isEqual:futureProvider])&&
            [b[@"structurallyComplete"]isEqual:@YES]&&[c[@"structurallyComplete"]isEqual:@YES]&&
            [b[@"uri"]isEqual:action[@"uri"]]&&[b[@"uid"]isEqual:action[@"uid"]]&&
            [c[@"uri"]isEqual:action[@"adjacentURI"]]&&[c[@"uid"]isEqual:action[@"adjacentUID"]]&&
            [b[@"metadata"]isEqual:action[@"expectedMetadata"]]&&
            [b[@"canonicalMode"]isEqual:@"absent"]&&!b[@"metadata"][SGModeKey]&&
            (seedReturn||catalogueReturn||stationReturn||([c[@"canonicalMode"]isEqual:@"absent"]&&!c[@"metadata"][SGModeKey]))&&
            !b[@"metadata"][SGTransactionKey]&&!c[@"metadata"][SGTransactionKey]&&
            isfinite(now)&&isfinite(received)&&received<=now&&now-received<=1&&
            [action[@"queueRevision"]isEqual:queue[@"queueRevision"]]&&
            [action[@"inheritedParentContextProof"]isEqual:proof]&&proof&&
            [action[@"replacementMetadata"][SGRecipeKey]isKindOfClass:NSString.class]&&
            !action[@"expectedMetadata"][SGRecipeKey]&&
            [SGInheritedParentContextProof(s)isEqual:proof];
        if(!exactQueue){error=@"Inherited recipe SetQueue needs the exact fresh owner-bound B/C queue";}
        if(!error&&(contextCurrent||recommendationManualCurrent)){
            NSDictionary *admission=SGAutoDJOrderedEntryPreviewAdmission(queue,s,now);
            if(![admission[@"allowed"]isEqual:@YES]||![admission[@"providerPolicy"]isEqual:@"manual-queue-preview"])
                error=@"Inherited recipe SetQueue lacks a fresh manual A/B/C preview admission";
            else{
                _futureManualPriorPair=[SGPair(s) copy];_futureManualPriorQueueWitness=[queue copy];
                NSMutableDictionary *boundAdmission=[admission mutableCopy];
                if(catalogueReturn)boundAdmission[@"manualCatalogueReturnIteration"]=catalogueIteration;
                if(twoManualInserts)boundAdmission[@"twoExplicitManualRows"]=@YES;
                if(stationReturn)boundAdmission[@"manualStationReturn"]=@YES;
                _futureManualPriorSnapshot=[s copy];_futureManualPriorAdmission=[boundAdmission copy];
                _futureManualPriorAdmissionAt=now;_futureManualPriorGeneration=@(_generation);
                _futureManualLastOutgoingSnapshot=nil;_futureManualPromotionSnapshot=nil;
                _futureManualLastOutgoingAt=0;_futureManualPromotionAt=0;_futureManualRecipeEcho=nil;
                _futureManualRecipeProof=[proof copy];
            }
        }
        if(!error&&promotedQueueCurrent&&(catalogueReturn||stationReturn||twoManualInserts)&&[_futureManualPriorPair isEqual:SGPair(s)]){
            NSMutableDictionary *boundAdmission=[_futureManualPriorAdmission mutableCopy];
            if(catalogueReturn)boundAdmission[@"manualCatalogueReturnIteration"]=catalogueIteration;
            if(stationReturn)boundAdmission[@"manualStationReturn"]=@YES;
            if(twoManualInserts)boundAdmission[@"twoExplicitManualRows"]=@YES;
            _futureManualPriorAdmission=[boundAdmission copy];
        }
        if(!error&&_autoActive&&![self automaticAdmitRecipeOnlyFutureAction:action snapshot:s error:&error]){}
        if(!error){
            NSMutableDictionary *target=[@{@"role":@"next",@"rawIndex":action[@"rawIndex"],@"uri":action[@"uri"],@"uid":action[@"uid"],
                @"adjacentURI":action[@"adjacentURI"],@"adjacentUID":action[@"adjacentUID"],
                @"expectedMetadata":action[@"expectedMetadata"],@"replacementMetadata":action[@"replacementMetadata"]} mutableCopy];
            if(seedReturn||catalogueReturn)target[@"adjacentIteration"]=seedReturn?seedReturnIteration:catalogueIteration;
            payload=SGAutoDJOrderedQueueMutationRequest(wire,nil,s[@"uri"],s[@"uid"],queue[@"queueRevision"],
                SGAutoDJQueuePublishFutureRecipe,target,nil,&error);
        }
        if(payload&&!error){
            NSDictionary *track=@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],
                @"uri":action[@"uri"],@"uid":action[@"uid"],@"metadata":action[@"expectedMetadata"],@"canonicalMode":@"absent"};
            _futureRecipeToken=[_recipes registerOutgoingRecipe:track desiredRecipe:action[@"replacementMetadata"][SGRecipeKey] error:&error];
            if(!_futureRecipeToken&&!error)error=@"Recipe registry did not reserve exact manual B baseline";
            if(_futureRecipeToken){_futureManualRecipeExpected=[action[@"replacementMetadata"][SGRecipeKey]copy];
                _futureManualRecipeIdentity=@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"uri":action[@"uri"],@"uid":action[@"uid"],@"provider":futureProvider};
                _futureManualRecipeProof=[proof copy];
                [self retainManualRecipeOwnership:_futureManualRecipeIdentity recipe:_futureManualRecipeExpected proof:proof];}
        }
        if(payload&&!error){
            method=@"SetQueue";_futureWrite=[action copy];_futureMutationBaselineQueue=[queue copy];
#if SG_DRIVER
            // Coordinator request numbers repeat when a later pair starts.
            _futureRecipeEchoCaptureRequest=nil;
#endif
        }
    }else if([kind isEqual:@"update"]){
        if(_autoActive&&!_futureCleaning&&![self automaticAdmitWrite:action snapshot:s error:&error]){[self futureAbort:error];return;}
        if(!_futureCleaning){
            NSDictionary *track=@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"uri":action[@"uri"],@"uid":action[@"uid"],@"metadata":action[@"priorMetadata"],@"canonicalMode":action[@"priorMetadata"][SGModeKey]?@"auto":@"absent"};
            if([action[@"role"]isEqual:@"outgoing-recipe"]){
                NSDictionary*op=nil;
                BOOL projection=[action[@"preserveIncomingModeAbsence"]isEqual:@YES];
                if(_autoActive&&_autoCurrent){
                    if(!projection&&[_modes readinessForTrack:track]!=SGAutoDJModeLeaseReady)error=@"Shared incoming mode lost readiness";
                }else if(projection)error=@"Shared incoming projection requires an active automatic pair";
                else op=[_modes nextOperationForIncomingTrack:track error:&error];
                // B is the REAL immediate incoming occurrence under A, as well
                // as the future recipe owner. One baseline serves both roles.
                if(op){NSMutableDictionary*expected=[action[@"priorMetadata"]mutableCopy];expected[SGModeKey]=@"auto";
                    if(![op[@"kind"]isEqual:@"set"]||![op[@"uri"]isEqual:action[@"uri"]]||![op[@"uid"]isEqual:action[@"uid"]]||![op[@"metadata"]isEqual:expected])error=@"B incoming lease reservation changed";
                    _futureModeToken=op[@"operationID"];
                }else if(!error&&!projection&&[_modes readinessForTrack:track]!=SGAutoDJModeLeaseReady)error=@"B native mode not ready";
                if(!error)_futureRecipeToken=[_recipes registerOutgoingRecipe:track desiredRecipe:action[@"metadata"][SGRecipeKey] error:&error];
            }else{
                NSDictionary *op=[_modes nextOperationForIncomingTrack:track error:&error];
                if(!op||![op[@"kind"]isEqual:@"set"]||![op[@"uri"]isEqual:action[@"uri"]]||![op[@"uid"]isEqual:action[@"uid"]]||![op[@"metadata"]isEqual:action[@"metadata"]])error=@"Incoming future lease action changed";
                _futureModeToken=op[@"operationID"];
            }
        }
        method=@"UpdateContextTrack";
#if SG_DRIVER
        if(_futureCleaning&&[action[@"leaseKind"]isEqual:@"mode"]){
            NSDictionary *cleanupQueue=_autoActive?_autoQueue:_futureSourceQueue;
            NSArray *rows=[(cleanupQueue[@"nextTracks"]?:@[]) arrayByAddingObjectsFromArray:cleanupQueue[@"previousTracks"]?:@[]];
            for(NSDictionary *row in rows){
                if(![row[@"provider"]isEqual:@"queue"]||![row[@"uri"]isEqual:action[@"uri"]]||
                   ![row[@"uid"]isEqual:action[@"uid"]])continue;
                method=@"SetQueue";
                payload=SGAutoDJOrderedQueueModeRequest(_autoQueue[@"setQueueSourceWire"],s[@"uri"],s[@"uid"],
                    _autoQueue[@"queueRevision"],action[@"uri"],action[@"uid"],row[@"metadata"],action[@"metadata"],&error);
                break;
            }
        }
#endif
        NSArray *manualKey=@[dispatchScope[0],dispatchScope[1],action[@"uri"]?:@"",action[@"uid"]?:@""];
        NSDictionary *manual=_futureManualRecipeOwnership[manualKey];
        if(_futureCleaning&&[action[@"leaseKind"]isEqual:@"recipe"]&&manual){
            NSDictionary *identity=manual[@"identity"],*parent=manual[@"parentProof"];
            NSString *expectedRecipe=manual[@"recipe"];
            method=@"SetQueue";NSDictionary *cleanupQueue=_autoActive?_autoQueue:_futureSourceQueue;
            NSDictionary *proof=SGInheritedParentContextProof(s);
            BOOL sameOwner=[proof[@"owner"]isEqual:parent[@"owner"]]&&
                [proof[@"parentContextMetadata"]isEqual:parent[@"parentContextMetadata"]];
            NSArray *roles=@[@[@"next",cleanupQueue[@"nextTracks"]?:@[]],@[@"previous",cleanupQueue[@"previousTracks"]?:@[]]];
            NSData *wire=[cleanupQueue[@"setQueueSourceWire"]isKindOfClass:NSData.class]?cleanupQueue[@"setQueueSourceWire"]:nil;
            NSString *revision=SGText(cleanupQueue[@"queueRevision"]);NSDictionary *targetRow=nil;NSString *role=nil;NSUInteger index=0;
            for(NSArray *side in roles){NSArray *rows=side[1];for(NSUInteger i=0;i<rows.count;++i){NSDictionary *row=rows[i];
                if([row[@"provider"]isEqual:identity[@"provider"]?:@"queue"]&&[row[@"structurallyComplete"]isEqual:@YES]&&
                   [row[@"uri"]isEqual:action[@"uri"]]&&[row[@"uid"]isEqual:action[@"uid"]]){targetRow=row;role=side[0];index=i;break;}}
                if(targetRow)break;
            }
            id baseline=[_recipes priorRecipeForOwnedTrack:@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],
                @"uri":action[@"uri"],@"uid":action[@"uid"]}];
            BOOL targetReady=sameOwner&&proof&&targetRow&&wire&&wire.length<=4*1024*1024&&revision.length&&
                [cleanupQueue[@"boundIdentity"]isEqual:dispatchScope]&&
                [targetRow[@"metadata"][SGRecipeKey]isEqual:expectedRecipe]&&
                ((baseline==NSNull.null&&!action[@"metadata"][SGRecipeKey])||
                 (baseline&&baseline!=NSNull.null&&[baseline isEqual:action[@"metadata"][SGRecipeKey]]));
            if(!targetReady)error=@"Manual recipe cleanup requires exact owned B in NEXT/PREVIOUS; CURRENT is never rewritten";
            else{
                NSDictionary *target=@{@"role":role,@"rawIndex":@(index),@"uri":action[@"uri"],@"uid":action[@"uid"],
                    @"expectedMetadata":targetRow[@"metadata"],@"replacementMetadata":action[@"metadata"]};
                NSDictionary *owned=@{SGRecipeKey:expectedRecipe?:@""};
                payload=SGAutoDJOrderedQueueMutationRequest(wire,nil,s[@"uri"],s[@"uid"],revision,
                    SGAutoDJQueueRestoreOwnedFields,target,owned,&error);
                if(payload){NSMutableDictionary *bound=[action mutableCopy];bound[@"queueMutation"]=@YES;
                    bound[@"targetRole"]=role;bound[@"targetRawIndex"]=@(index);bound[@"queueRevision"]=revision;
                    bound[@"expectedMetadata"]=targetRow[@"metadata"];bound[@"replacementMetadata"]=action[@"metadata"];
                    _futureWrite=[bound copy];_futureMutationBaselineQueue=[cleanupQueue copy];}
            }
        }
        if([method isEqual:@"UpdateContextTrack"]){
            NSDictionary *prepared=!error?[self prepareMetadata:action[@"metadata"] snapshot:s
                uri:action[@"uri"] uid:action[@"uid"] kind:@"future" error:&error]:nil;
            payload=prepared?SGAutoDJContextTrackUpdateRequest(s[@"sessionID"],action[@"uri"],action[@"uid"],prepared,&error):nil;
        }
        if(![_futureWrite[@"queueMutation"]isEqual:@YES])_futureWrite=action;
    }
    if(admission!=_generation||!_futureExclusive)return;
    if([kind isEqual:@"update"]||[kind isEqual:@"queueRecipe"]){
        NSDictionary *latest=_snapshot();
        BOOL same=[dispatchScope isEqual:[self futureNativeBinding:latest]];
        if(!_futureCleaning){
            same=same&&[s[@"futureIdentities"]isEqual:latest[@"futureIdentities"]]&&[s[@"blendSeconds"]isEqual:latest[@"blendSeconds"]]&&[self eligible:latest];
            if([kind isEqual:@"queueRecipe"]){
                NSDictionary *latestQueue=self->_autoActive?self->_autoQueue:self->_futureSourceQueue;
                same=same&&[action[@"inheritedParentContextProof"]isEqual:SGInheritedParentContextProof(latest)]&&
                    [action[@"queueRevision"]isEqual:latestQueue[@"queueRevision"]];
            }
#if SG_DRIVER
            if(_futurePlan[@"diagnosticSelectorConfiguration"]&&
               ![_futurePlan[@"diagnosticSelectorConfiguration"]isEqual:SGDiagnosticRecipeConfiguration(latest)]){
                same=NO;_diagnosticRecipeComparison=@{@"state":@"incomparable",@"reason":@"Diagnostic selector changed while preparing future metadata"};
            }
#endif
        }else if(_autoActive){
            BOOL targetFuture=NO;for(NSDictionary *i in latest[@"futureIdentities"])if([i[@"uri"]isEqual:action[@"uri"]]&&[i[@"uid"]isEqual:action[@"uid"]])targetFuture=YES;
            same=same&&(_autoDraining||(targetFuture&&[self eligible:latest]));
        }
        if(admission!=_generation||!_futureExclusive)return;
        if(!same){error=@"Future target changed while native metadata was prepared";payload=nil;}
    }
    if(!payload||!method){
        if(_futureModeToken)[_modes completeOperationID:_futureModeToken outcome:SGAutoDJModeLeaseRejected];
        if(_futureRecipeToken)[_recipes completeOperationID:_futureRecipeToken outcome:SGAutoDJRecipeLeaseRejected];
        if(_futureCleanup){if([_futureCleanup[@"leaseKind"]isEqual:@"recipe"])[_recipes completeOperationID:_futureCleanup[@"operationID"] outcome:SGAutoDJRecipeLeaseRejected];else [_modes completeOperationID:_futureCleanup[@"operationID"] outcome:SGAutoDJModeLeaseRejected];_futureCleanup=nil;_futureCleanupAck=NO;}
        _futureModeToken=_futureRecipeToken=nil;[self finishMetadataTransaction];[self futureAbort:error?:@"Future request could not be prepared"];return;
    }
    _futureAction=action;_pending=YES;if(_autoActive)_autoPending=YES;_responseReceived=NO;_deadline=[action[@"deadline"]doubleValue];
    NSUInteger request=++_requestID,generation=_generation;++_requests;
    if([kind isEqual:@"update"] && _futureCleaning)
        [self bindMetadataRestoration:_futureCleanup leaseKind:_futureCleanup[@"leaseKind"] metadataKind:@"future"];
    __weak typeof(self) weak=self;
    void (^onResponse)(NSData *)=^(NSData *data){
        NSUInteger cap=([kind isEqual:@"update"]||[kind isEqual:@"queueRecipe"])?65536:4*1024*1024;
        NSData *stable=[data isKindOfClass:NSData.class]&&data.length<=cap?[data copy]:nil;
        dispatch_async(dispatch_get_main_queue(),^{
            typeof(self) self=weak;if(!self||!self->_futureExclusive||!self->_pending||self->_requestID!=request||self->_generation!=generation||self->_responseReceived)return;
            double now=self->_clock();NSDictionary *fresh=self->_snapshot();
            if(!self->_futureExclusive||!self->_pending||self->_requestID!=request||self->_generation!=generation||self->_responseReceived)return;
            if(![[self futureNativeBinding:fresh]isEqual:dispatchScope]){[self futureAbort:@"Native reply supervisor scope changed"];return;}
            if(!isfinite(now)||now<dispatchedAt||now>=self->_deadline){++self->_timeouts;[self futureAbort:@"Future action or clean echo expired"];return;}
            self->_responseReceived=YES;self->_pending=NO;if(self->_autoActive)self->_autoPending=NO;self->_lifetime=nil;self->_futureAction=nil;
            NSString *failure=nil;NSDictionary *result=nil;
            if([kind isEqual:@"queue"]){
                NSDictionary *decoded=SGAutoDJOrderedQueueDecode(stable,fresh[@"uri"],fresh[@"uid"],&failure);
                if(decoded){NSMutableDictionary*q=[decoded mutableCopy];
                    q[@"setQueueSourceWire"]=stable;
                    NSDictionary*canonical=SGAutoDJQueueWitnessDecode(stable,fresh[@"uri"],fresh[@"uid"],NULL);for(NSDictionary*row in canonical[@"nextModes"])if([row[@"uri"]isEqual:fresh[@"uri"]]&&[row[@"uid"]isEqual:fresh[@"uid"]]){q[@"canonicalCurrentMode"]=row[@"canonicalMode"];break;}q[@"acceptedGeneration"]=@(++self->_futureQueueEpoch);q[@"receivedAt"]=@(now);q[@"boundIdentity"]=[self futureNativeBinding:fresh];result=q;}
            }
            BOOL recipeEchoStage=[self->_futurePair.status[@"phase"]isEqual:@"echo-b"]&&
                [self->_futureWrite[@"kind"]isEqual:@"queueRecipe"];
            BOOL restorationEchoStage=[self->_futureWrite[@"queueMutation"]isEqual:@YES];
#if SG_DRIVER
            NSNumber *writeRequest=self->_futureWrite[@"requestID"];
            if([kind isEqual:@"queue"]&&recipeEchoStage&&writeRequest&&
               ![self->_futureRecipeEchoCaptureRequest isEqual:writeRequest]){
                self->_futureRecipeEchoCaptureRequest=writeRequest;
                NSData *baseline=self->_futureMutationBaselineQueue[@"setQueueSourceWire"];
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
                    SGCaptureInheritedReplayWire(@"future-before",baseline);
                    SGCaptureInheritedReplayWire(@"future-after",stable);
                });
            }
#endif
            if([kind isEqual:@"queue"]&&result&&(recipeEchoStage||restorationEchoStage)){
                NSDictionary *write=self->_futureWrite,*prior=self->_futureMutationBaselineQueue;
                BOOL filterProjection=recipeEchoStage&&!restorationEchoStage&&
                    [self->_futurePlan[@"filterStyleID"] isEqual:@6]&&
                    [self->_futurePlan[@"effectVariant"] isEqual:@"native-filter-out"];
                NSMutableDictionary *target=[@{@"role":write[@"targetRole"]?:@"next",
                    @"rawIndex":write[@"targetRawIndex"]?:write[@"rawIndex"]?:@0,
                    @"uri":write[@"uri"],@"uid":write[@"uid"],
                    @"expectedMetadata":write[@"expectedMetadata"],@"replacementMetadata":write[@"replacementMetadata"],
                    @"verifyNativeOutgoingFilterProjection":@(filterProjection)} mutableCopy];
                if(filterProjection&&[write[@"manualSeedReturnIteration"] isEqual:@"1"]&&
                   [self->_futurePlan[@"volumeStyleID"] isEqual:@6]&&[self->_futurePlan[@"eqStyleID"] isEqual:@4]){
                    target[@"seedReturnFilterProjection"]=@{@"iteration":write[@"manualSeedReturnIteration"],
                        @"start":[self->_futurePlan[@"startAms"] stringValue],@"duration":[self->_futurePlan[@"durationMs"] stringValue]};
                }
                NSString *echoError=nil;NSDictionary *echo=prior?SGAutoDJOrderedQueueMutationEcho(prior[@"setQueueSourceWire"],stable,
                    fresh[@"uri"],fresh[@"uid"],target,write[@"queueRevision"],&echoError):nil;
                NSMutableDictionary *withEcho=[result mutableCopy];withEcho[@"mutationEcho"]=echo?:@{};
                withEcho[@"mutationEchoError"]=echoError?:@"baseline queue unavailable";result=[withEcho copy];
                BOOL exactMutationEcho=[echo[@"echoed"]isEqual:@YES]&&
                    [echo[@"targetOpaqueFieldsVerified"]isEqual:@YES]&&
                    [echo[@"priorRevision"]isEqual:write[@"queueRevision"]]&&
                    [echo[@"targetRole"]isEqual:(write[@"targetRole"]?:@"next")]&&
                    [echo[@"targetIdentity"]isEqual:@[write[@"uri"]?:@"",write[@"uid"]?:@""]]&&
                    [echo[@"targetRawIndex"]isEqual:(write[@"targetRawIndex"]?:write[@"rawIndex"]?:@0)];
                if(recipeEchoStage&&exactMutationEcho&&[write[@"kind"]isEqual:@"queueRecipe"])
                    self->_futureManualRecipeEcho=[echo copy];
                if(exactMutationEcho)
                    self->_futureMutationBaselineQueue=nil;
            }
            if([kind isEqual:@"queue"]&&result)self->_futureSourceQueue=result;
            if([kind isEqual:@"mixability"]){SGAutoDJMixabilityReadiness ready=SGAutoDJMixabilityFetchReadiness(stable,uris,&failure);if(ready==SGAutoDJMixabilityReady)result=@{@"readiness":@2};}
            else if([kind isEqual:@"durations"])result=SGAutoDJTrackDurationDecode(stable,uris,&failure);
            else if([kind isEqual:@"analysis"]){NSDictionary*b=action[@"sourceDurationsMs"];
#if SG_DRIVER
                NSString*audition=s[@"diagnosticStyleAudition"];
                BOOL pinEnabled=[s[@"diagnosticRecipeSelectorEnabled"] isEqual:@YES];
                id pin=s[@"diagnosticRecipeSelectorSHA256"];
                if(![SGDiagnosticRecipeConfiguration(s)isEqual:SGDiagnosticRecipeConfiguration(fresh)])failure=@"incomparable: diagnostic selector changed during native analysis";
                else if(pinEnabled&&!SGDiagnosticRecipeHashValid(pin))failure=@"incomparable: diagnostic recipe SHA256 is missing or invalid";
                else if(pinEnabled){
                    NSNumber *earliest=action[@"earliestAllowedExitSourceSeconds"];
                    id expectedResponse=s[@"diagnosticExpectedNativeResponseSHA256"];
                    if(expectedResponse&&(!SGDiagnosticRecipeHashValid(expectedResponse)||
                       ![SGDiagnosticNativeResponseSHA256(stable)isEqual:[expectedResponse lowercaseString]])){
                        failure=@"Native response SHA256 changed since A/B candidate discovery";
                    }else{
                        result=SGDiagnosticPinnedStreamingPlan(stable,uris[0],uris[1],
                            [b[uris[0]]doubleValue]/1000,[b[uris[1]]doubleValue]/1000,0,
                            [action[@"blendSeconds"]doubleValue],[self futureSeed:uris],earliest.doubleValue,audition,pin,&failure);
                    }
                    if(result){NSMutableDictionary *bound=[result mutableCopy];
                        bound[@"diagnosticSelectorBinding"]=@{@"sessionID":SGText(s[@"sessionID"]),@"contextURI":SGText(s[@"contextURI"]),
                            @"playbackID":SGText(s[@"playbackID"]),@"controlRevision":s[@"controlRevision"]?:@0,
                            @"outgoingURI":uris[0],@"outgoingUID":action[@"outgoingIdentity"][1]?:@"",
                            @"incomingURI":uris[1],@"incomingUID":action[@"incomingIdentity"][1]?:@"",
                            @"sourceDurationsMs":[b copy],@"earliestAllowedExitSourceSeconds":earliest?:@0,
                            @"requestedRecipeSHA256":pin};
                        if(expectedResponse)bound[@"expectedNativeResponseSHA256"]=[expectedResponse lowercaseString];
                        bound[@"diagnosticComparisonStatus"]=@"comparable";result=[bound copy];}
                    else failure=[@"incomparable: " stringByAppendingString:failure?:@"pinned recipe is not an eligible native candidate"];
                }
                else if(audition.length&&![audition isEqual:@"geometry-linear-8s"])
                    result=SGAutoDJStreamingStyleAuditionPlan(stable,uris[0],uris[1],[b[uris[0]]doubleValue]/1000,[b[uris[1]]doubleValue]/1000,0,[action[@"blendSeconds"]doubleValue],[self futureSeed:uris],audition,&failure);
                else {
#endif
                NSNumber *earliest=action[@"earliestAllowedExitSourceSeconds"];
                if(earliest)result=SGAutoDJStreamingDJPlanWithEarliestExit(stable,uris[0],uris[1],[b[uris[0]]doubleValue]/1000,[b[uris[1]]doubleValue]/1000,0,[action[@"blendSeconds"]doubleValue],[self futureSeed:uris],earliest.doubleValue,&failure);
                else result=SGAutoDJStreamingDJPlan(stable,uris[0],uris[1],[b[uris[0]]doubleValue]/1000,[b[uris[1]]doubleValue]/1000,0,[action[@"blendSeconds"]doubleValue],[self futureSeed:uris],&failure);
#if SG_DRIVER
                }
#endif
                if(result){NSMutableDictionary *bound=[result mutableCopy];
                    bound[@"pairOccurrence"]=SGPlanOccurrence(s,uris[0],action[@"outgoingIdentity"][1],uris[1],action[@"incomingIdentity"][1]);
                    bound[@"sourceDurationsMs"]=[b copy];
                    bound[@"outgoingSourceSeconds"]=@([b[uris[0]] doubleValue]/1000.0);
#if SG_DRIVER
                    bound[@"diagnosticSelectorConfiguration"]=SGDiagnosticRecipeConfiguration(s);
#endif
                    result=[bound copy];self->_futurePlan=result;}
#if SG_DRIVER
                NSDictionary *pairOccurrence=SGPlanOccurrence(s,uris[0],action[@"outgoingIdentity"][1],uris[1],action[@"incomingIdentity"][1]);
                if([failure hasPrefix:@"incomparable:"])self->_diagnosticRecipeComparison=@{@"state":@"incomparable",
                    @"path":@"future",@"pairOccurrence":pairOccurrence,@"reason":failure};
                else if(result)self->_diagnosticRecipeComparison=@{@"state":@"candidate-selected",
                    @"path":@"future",@"pairOccurrence":pairOccurrence,@"nativeConsumptionVerified":@NO};
#endif
            }
            else if([kind isEqual:@"update"]){
                BOOL ack=SGAutoDJContextUpdateSucceeded(stable,&failure);
                if(self->_futureCleaning){if([self->_futureCleanup[@"leaseKind"]isEqual:@"recipe"])[self->_recipes completeOperationID:self->_futureCleanup[@"operationID"] outcome:ack?SGAutoDJRecipeLeaseAcknowledged:([self->_futureWrite[@"queueMutation"]isEqual:@YES]?SGAutoDJRecipeLeaseUnknownOutcome:SGAutoDJRecipeLeaseRejected)];else [self->_modes completeOperationID:self->_futureCleanup[@"operationID"] outcome:ack?SGAutoDJModeLeaseAcknowledged:SGAutoDJModeLeaseRejected];self->_futureCleanupAck=ack;if(ack)self->_futureRestoreAckEpoch=self->_futureQueueEpoch;}
                else {if(self->_futureModeToken)[self->_modes completeOperationID:self->_futureModeToken outcome:ack?SGAutoDJModeLeaseAcknowledged:SGAutoDJModeLeaseRejected];if(self->_futureRecipeToken)[self->_recipes completeOperationID:self->_futureRecipeToken outcome:ack?SGAutoDJRecipeLeaseAcknowledged:SGAutoDJRecipeLeaseRejected];}
                if(ack)result=@{@"acknowledged":@YES};
                if(ack && self->_futureCleaning){self->_futurePollAt=now;if([self finishRestoredMetadataTransaction])return;}
            }
            else if([kind isEqual:@"queueRecipe"]){
                BOOL ack=SGAutoDJContextUpdateSucceeded(stable,&failure);
                if(self->_futureRecipeToken)[self->_recipes completeOperationID:self->_futureRecipeToken
                    outcome:ack?SGAutoDJRecipeLeaseAcknowledged:SGAutoDJRecipeLeaseUnknownOutcome];
                if(ack){self->_futureRecipeToken=nil;result=@{@"acknowledged":@YES};}
                else {self->_futureRecipeToken=nil;failure=failure?:@"SetQueue outcome is unknown; retaining manual recipe ownership";}
            }
#if SG_DRIVER
            if([kind isEqual:@"queue"]&&result){
                self->_diagnosticRecipeQueue=result;
                NSDictionary *evidence=SGDiagnosticPairQueueEvidence(result,self->_futurePlan,now);
                if([evidence[@"available"]isEqual:@YES])self->_diagnosticFutureRecipeEvidence=evidence;
            }
#endif
            if(self->_autoActive){[self automaticCompleteAction:action result:result snapshot:fresh now:now error:failure];return;}
            if(self->_autoDraining&&self->_firstRefreshCleanupDebt&&[kind isEqual:@"queue"]){
                // Native receipt debt can outlive the automatic scheduler.
                // Retain fresh read-only retry evidence even in that state.
                if(result){[self automaticRecordQueue:result snapshot:fresh now:now];self->_futurePollAt=now+.2;}
                else{self->_autoDetail=failure?:@"Native cleanup retry evidence unavailable";self->_autoRetryAt=now+10;}
                [self tick];return;
            }
            if(self->_futureCleaning){
                if(!result){[self futureAbort:failure];return;}
                if([kind isEqual:@"queue"]){
                    if([self->_futureWrite[@"queueMutation"]isEqual:@YES]&&
                       (![result[@"mutationEcho"][ @"echoed"]isEqual:@YES]||
                        ![result[@"mutationEcho"][ @"targetOpaqueFieldsVerified"]isEqual:@YES])){
                        if(self->_autoActive)self->_autoDetail=@"Manual recipe restoration lacks exact ordered SetQueue echo; retaining recipe lease";
                        else [self note:@"future-cleanup" detail:@"Manual recipe restoration lacks exact ordered SetQueue echo; retaining recipe lease"];
                        self->_futurePollAt=now+10;return;
                    }
                    if(![self futureReconcile:result snapshot:fresh enabled:NO]){[self futureAbort:@"Future cleanup maps unavailable"];return;}
                    self->_futureEvidenceAt=now;self->_futureEvidenceScope=SGOccurrence(fresh);
                    if(self->_futureCleanupAck&&[self->_futureCleanup[@"leaseKind"]isEqual:@"mode"]&&self->_futureQueueEpoch>self->_futureRestoreAckEpoch&&[self->_futureCleanup[@"uri"]isEqual:fresh[@"uri"]]&&[self->_futureCleanup[@"uid"]isEqual:fresh[@"uid"]]&&[result[@"canonicalCurrentMode"]isEqual:@"absent"]){
                        for(NSDictionary*record in [self futureLeaseRecords:result snapshot:fresh])if([record[@"uri"]isEqual:fresh[@"uri"]]&&[record[@"uid"]isEqual:fresh[@"uid"]]){[self->_modes confirmCanonicalRestorationForOperationID:self->_futureCleanup[@"operationID"] currentTrack:record];break;}
                    }
                    if(self->_futureCleanup&&![self->_futureCleanup[@"sessionID"]isEqual:fresh[@"sessionID"]]){if(self->_metadataToken&&self->_cancelMetadata)self->_cancelMetadata(self->_metadataToken);self->_metadataToken=nil;self->_metadataKind=nil;self->_metadataRestorationBinding=nil;self->_metadataRestorationLease=nil;self->_futureCleanup=nil;self->_futureCleanupAck=NO;self->_futureWrite=nil;}
                    self->_futurePollAt=now+.2;
                    if([self finishRestoredMetadataTransaction])return;
                }else self->_futurePollAt=now;
            }else{
                if(![self->_futurePair completeAction:action result:result supervisor:[self futureSupervisor:fresh] now:now error:&failure]){[self futureAbort:failure];return;}
                if([kind isEqual:@"queue"]){
                    self->_futureEvidenceAt=now;self->_futureEvidenceScope=SGOccurrence(fresh);
                    if(![self futureReconcile:result snapshot:fresh enabled:YES]){[self futureAbort:@"Future lease evidence invalid"];return;}
                    NSString *stage=[self->_futurePair status][@"phase"];
                    if(self->_futureWrite&&([stage isEqual:@"write-c"]||[stage isEqual:@"catalogue-ready"])){
                        [self finishMetadataTransaction];self->_futureModeToken=self->_futureRecipeToken=nil;self->_futureWrite=nil;
                    }
                }
                if([kind isEqual:@"update"]){self->_futurePollAt=now;}
            }
            [self tick];
        });
    };
    id returned=[service isEqual:SGPlayerService] ? [self callPlayerMethod:method payload:payload response:onResponse]
        : [kind isEqual:@"analysis"] ? [self readCandidates:payload response:onResponse]
        : [_transport callSingle:service method:method payload:payload onResponse:onResponse];
    if(_pending&&request==_requestID&&generation==_generation)_lifetime=returned;
    else if([returned respondsToSelector:@selector(cancel)]){if([returned respondsToSelector:@selector(acquire)])[(id<SGAutoDJNativeLifetime>)returned acquire];[(id<SGAutoDJNativeLifetime>)returned cancel];}
}
- (BOOL)tickFuturePair:(NSDictionary *)s now:(double)now {
    if(!_futureExclusive)return NO;
    if(SGText(s[@"sessionID"]).length&&SGText(s[@"contextURI"]).length&&(![_futureLeaseSID isEqual:s[@"sessionID"]]||![_futureLeaseContext isEqual:s[@"contextURI"]])){
        [self stopFuturePair];[_modes endContext];[_recipes endContext];_futureExclusive=_futureCleaning=NO;
        [self note:@"future-context-ended" detail:@"Original future context ended; ownership ended without a restoration claim"];return YES;
    }
    if(!isfinite(now)){if(_pending)[self futureAbort:@"Unknown future clock; retaining ownership"];return YES;}
    if(_pending){
        if(!isfinite(now)||now>=_deadline){++_timeouts;[self futureAbort:@"Future request deadline expired"];return YES;}
        if(!_futureCleaning){[_futurePair nextActionWithSupervisor:[self futureSupervisor:s] now:now];if([[_futurePair status][@"phase"]isEqual:@"failed"])[self futureAbort:[_futurePair status][@"detail"]];}
        return YES;
    }
    if(_futureCleaning){
        // An explicit exclusive future cancellation changes ownership intent, NOT
        // the real player enabled flag. No unrelated leases were admitted.
        if(now<_retryAt||now<_futurePollAt)return YES;
        if(!_futureCleanup&&[_futureEvidenceScope isEqual:SGOccurrence(s)]&&isfinite(now-_futureEvidenceAt)&&now>=_futureEvidenceAt&&now-_futureEvidenceAt<=1){
            NSString *error=nil;NSDictionary*op=[_recipes nextCleanupOperationWithError:&error];NSString*lease=@"recipe";
            if(!op){op=[_modes nextOperationForIncomingTrack:nil error:&error];lease=@"mode";}
            if(op){NSMutableDictionary*c=[op mutableCopy];c[@"leaseKind"]=lease;_futureCleanup=[c copy];_futureCleanupAck=NO;}
        }
        if(_futureCleanup&&!_futureCleanupAck&&[_futureEvidenceScope isEqual:SGOccurrence(s)]&&now>=_futureEvidenceAt&&now-_futureEvidenceAt<=1){NSMutableDictionary*a=[_futureCleanup mutableCopy];a[@"kind"]=@"update";a[@"deadline"]=@(now+8);[self futureDispatch:a snapshot:s];return YES;}
        if(!_futureCleanup&&[[_recipes status][@"owned"]unsignedIntegerValue]==0&&[[_modes status][@"owned"]unsignedIntegerValue]==0){_futureExclusive=NO;_pair=nil;_plan=nil;[self note:@"waiting" detail:@"Future metadata ownership settled; foreign edits preserved"];return YES;}
        double deadline=_futureCleanupAck?_deadline:now+8;
        if(_futureCleanupAck&&now>=deadline){[self futureAbort:@"Future restoration echo expired"];return YES;}
        NSDictionary*a=@{@"kind":@"queue",@"deadline":@(deadline)};[self futureDispatch:a snapshot:s];return YES;
    }
    NSDictionary *supervisor=[self futureSupervisor:s];
    if([[_futurePair status][@"catalogueReady"]boolValue]){
        NSDictionary*adopt=[_futurePair adoptPromotionWithSupervisor:supervisor now:now];
        if(adopt){
            _futureExclusive=NO;_plan=adopt[@"plan"];_pair=SGPair(s);_ownedOccurrence=SGOccurrence(s);_ownedRecipe=_plan[@"recipe"];
            [self rememberBadgeForPlan:_plan binding:_pair];
            id priorRecipe=[_recipes priorRecipeForOwnedTrack:SGLeaseTrack(s,NO)],priorMode=[_modes priorModeForOwnedTrack:SGLeaseTrack(s,NO)];
            _priorValues=@{SGRecipeKey:priorRecipe?:NSNull.null,SGModeKey:priorMode?:s[@"metadata"][SGModeKey]?:NSNull.null};
            _acknowledged=YES;_ownedObserved=_observed=NO;_restoreNeeded=NO;[self note:@"awaiting-state" detail:@"Future recipe adopted on actual B promotion; waiting for real current state"];return YES;
        }
        // An accepted pair may wait through witness TTL, but not a foreign control
        // change or arbitrary A replacement. Coordinator exposes no fake clock.
        if(![_futurePair isWaitingUnderSupervisor:supervisor]){[self futureAbort:@"Future accepted pair changed before exact promotion"];return YES;}
        [self note:@"future-catalogue-ready" detail:@"Future B/C metadata is clean in native catalogue; source consumption is unverified"];return YES;
    }
    if(now<_futurePollAt)return YES;
    NSDictionary *action=[_futurePair nextActionWithSupervisor:supervisor now:now];
    if(action){if(!_futureOriginalScope)_futureOriginalScope=SGOccurrence(s);[self futureDispatch:action snapshot:s];}
    else if([[ _futurePair status][@"phase"]isEqual:@"failed"]){[self futureAbort:[_futurePair status][@"detail"]];}
    return YES;
}

#if SG_DRIVER
- (NSDictionary *)diagnosticCurrentRecipeRefreshCandidateWithError:(NSString **)error {
    NSAssert(NSThread.isMainThread,@"Main only");if(error)*error=nil;
    NSUInteger generation=_generation,requestID=_requestID;NSDictionary *s=_snapshot();double now=_clock();
    NSString *failure=@"Current recipe refresh hold is not qualified";
    NSDictionary *identity=SGRefreshCurrentIdentity(s), *metadata=SGRefreshMap(s[@"metadata"]), *incoming=SGRefreshMap(s[@"nextMetadata"]);
    NSDictionary *bounds=SGAutoDJDiagnosticSourceBounds(s,now);double a=0,b=0;
    NSData *recipe=SGRefreshText(_ownedRecipe,65536)?[_ownedRecipe dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO]:nil;
    double admissionExpiresAt=fmin([bounds[@"expiresAt"] doubleValue],fmin(now+2,
        fmin(now+fmax(0,15-[s[@"position"] doubleValue]),now+fmax(0,_stagedCutoff-[s[@"position"] doubleValue]-8))));
    double duration=[_plan[@"durationMs"] doubleValue]/1000, aEnd=[_plan[@"startAms"] doubleValue]/1000+duration;
    double bEnd=[_plan[@"startBms"] doubleValue]/1000+duration;
    if([_plan[@"isBeatmatched"] boolValue])bEnd=[_plan[@"startBms"] doubleValue]/1000+duration*[_plan[@"speedB"] doubleValue]/[_plan[@"speedA"] doubleValue];
    BOOL qualified=isfinite(now) && now>=0 && isfinite(admissionExpiresAt) && admissionExpiresAt>now && generation==_generation && requestID==_requestID && identity && metadata && incoming &&
        [s[@"diagnosticHoldIncomingRecipeRefresh"] isEqual:@YES] && SGStagedPublication(s) && SGSourceProbe(s) &&
        [s[@"enabled"] isEqual:@YES] && [self eligible:s] && ![s[@"loading"] boolValue] && [self modeReady:s] &&
        [_pair isEqual:SGPair(s)] && [_ownedOccurrence isEqual:SGOccurrence(s)] &&
        !_pending && !_restoring && !_restoreNeeded && !_modeOperation && !_recipeCleanupOperation &&
        _acknowledged && _observed && _ownedObserved && _stagedWaitingIncoming &&
        [_ownedRecipe isEqual:_plan[@"recipe"]] && [_ownedRecipe isEqual:metadata[SGRecipeKey]] &&
        SGRefreshText(_ownedRecipe,65536) && recipe.length && recipe.length<=65536 &&
        !metadata[SGTransactionKey] && !incoming[SGTransactionKey] && SGRefreshModesClear(metadata) && SGRefreshModesClear(incoming) &&
        [_modes readinessForTrack:SGLeaseTrack(s,YES)]!=SGAutoDJModeLeaseReady &&
        [_modes readinessForTrack:SGLeaseTrack(s,NO)]!=SGAutoDJModeLeaseVeto &&
        [_modes readinessForTrack:SGLeaseTrack(s,YES)]!=SGAutoDJModeLeaseVeto &&
        bounds && SGPlanDurations(s,now,&a,&b) && isfinite(a) && isfinite(b) && a>0 && b>0 &&
        isfinite(aEnd) && isfinite(bEnd) && aEnd<=a && bEnd<=b &&
        [s[@"position"] doubleValue]<=15 && isfinite(_stagedCutoff) && _stagedCutoff>0 &&
        _stagedCutoff-[s[@"position"] doubleValue]>=8;
    if(!qualified){if(error)*error=failure;return nil;}
    // Copy only trusted app evidence. No supplied/native owner booleans or pointers.
    NSMutableDictionary *candidate=[identity mutableCopy];candidate[@"enabled"]=@YES;
    candidate[@"nextURI"]=[s[@"nextURI"] copy];candidate[@"nextUID"]=[s[@"nextUID"] copy];
    NSMutableArray *pairCopy=[NSMutableArray new];
    for(id value in _pair){if([value isKindOfClass:NSArray.class]){NSMutableArray *nested=[NSMutableArray new];for(id text in value)[nested addObject:[text copy]];[pairCopy addObject:[nested copy]];}else [pairCopy addObject:value==NSNull.null?value:[value copy]];}
    candidate[@"exactPairIdentity"]=[pairCopy copy];candidate[@"runtimeGeneration"]=@(generation);candidate[@"requestID"]=@(requestID);
    candidate[@"recipe"]=[_ownedRecipe copy];candidate[@"recipeUTF8"]=[recipe copy];
    NSMutableDictionary *boundIdentity=[identity mutableCopy];boundIdentity[@"nextURI"]=[s[@"nextURI"] copy];boundIdentity[@"nextUID"]=[s[@"nextUID"] copy];
    NSMutableDictionary *boundCopy=[NSMutableDictionary new];boundCopy[@"identity"]=[boundIdentity copy];
    for(NSString *key in @[@"proof",@"token",@"generation",@"issuedAt",@"expiresAt",@"outgoingSeconds",@"incomingSeconds"])boundCopy[key]=[bounds[key] copy];
    candidate[@"metadata"]=metadata;candidate[@"nextMetadata"]=incoming;
    candidate[@"sourceBounds"]=[boundCopy copy];candidate[@"outgoingSourceSeconds"]=@(a);candidate[@"incomingSourceSeconds"]=@(b);
    candidate[@"position"]=[s[@"position"] copy];candidate[@"stagedCutoff"]=@(_stagedCutoff);
    candidate[@"capturedAt"]=@(now);candidate[@"admissionExpiresAt"]=@(admissionExpiresAt);
    NSDictionary *frozen=[candidate copy];double freshNow=_clock();
    if(!isfinite(freshNow) || freshNow<now || freshNow>=admissionExpiresAt ||
       generation!=_generation || requestID!=_requestID || _pending || ![_pair isEqual:SGPair(s)] ||
       ![_ownedOccurrence isEqual:SGOccurrence(s)]){if(error)*error=@"Refresh candidate changed or expired while copying";return nil;}
    return frozen;
}
- (NSDictionary *)diagnosticCurrentRecipeRestorationCandidateWithError:(NSString **)error {
    NSAssert(NSThread.isMainThread,@"Main only");if(error)*error=nil;
    NSUInteger generation=_generation,requestID=_requestID;NSDictionary *s=_snapshot();double now=_clock(),admissionExpiresAt=now+2;
    NSDictionary *identity=SGRefreshCurrentIdentity(s),*metadata=SGRefreshMap(s[@"metadata"]);
    NSDictionary *modes=[_modes status],*recipes=[_recipes status];
    if(!isfinite(now) || now<0 || !isfinite(admissionExpiresAt) || admissionExpiresAt<=now ||
       generation!=_generation || requestID!=_requestID || !identity || !metadata || ![s[@"enabled"] isEqual:@NO] ||
       _pending || _restoring || _ownedRecipe || _modeOperation || _recipeCleanupOperation || _metadataToken ||
       _outgoingModeToken || _outgoingRecipeToken || _currentRestoreRecipeToken || metadata[SGTransactionKey] ||
       [modes[@"owned"] unsignedIntegerValue] || [modes[@"operations"] unsignedIntegerValue] ||
       [recipes[@"owned"] unsignedIntegerValue] || [recipes[@"operations"] unsignedIntegerValue]){
        if(error)*error=@"Master must be off with all owned metadata operations clean";return nil;
    }
    NSMutableDictionary *candidate=[identity mutableCopy];candidate[@"enabled"]=@NO;candidate[@"metadata"]=metadata;
    if(SGRefreshText(s[@"nextURI"],1024))candidate[@"nextURI"]=[s[@"nextURI"] copy];
    if(SGRefreshText(s[@"nextUID"],1024))candidate[@"nextUID"]=[s[@"nextUID"] copy];
    NSDictionary *next=SGRefreshMap(s[@"nextMetadata"]);if(next)candidate[@"nextMetadata"]=next;
    candidate[@"runtimeGeneration"]=@(generation);candidate[@"requestID"]=@(requestID);
    candidate[@"capturedAt"]=@(now);candidate[@"admissionExpiresAt"]=@(admissionExpiresAt);
    NSDictionary *frozen=[candidate copy];double freshNow=_clock();
    if(!isfinite(freshNow) || freshNow<now || freshNow>=admissionExpiresAt || generation!=_generation || requestID!=_requestID || _pending){if(error)*error=@"Restoration scope changed or expired while copying";return nil;}
    return frozen;
}
#endif

- (BOOL)automaticWanted:(NSDictionary *)s {
    // A manual edge excludes speculative B/C writes. It still needs the
    // current A/B refresh, or the player can acknowledge a 20 s recipe
    // while its renderer retains the original five-second fade.
    return [s[@"automaticFuturePairScheduling"] isEqual:@YES] ||
        (_currentRecipeRefreshSubmitter && [s[@"currentPairOnly"] isEqual:@YES] &&
         [s[@"manualPairOnly"] isEqual:@YES] && [s[@"enabled"] isEqual:@YES]);
}
- (void)stageLiveOutgoingEchoForPlan:(NSDictionary *)plan analyzedSnapshot:(NSDictionary *)analyzedSnapshot {
    NSAssert(NSThread.isMainThread,@"Main only");
#if SG_DRIVER
    if([plan[@"mixBusFilterAuditionRequested"]isEqual:@YES]){
        [self stageLiveMixBusFilterForPlan:plan analyzedSnapshot:analyzedSnapshot];return;
    }
#endif
    NSDictionary *baseProof=[plan[@"localEchoBaseProof"]isKindOfClass:NSDictionary.class]?plan[@"localEchoBaseProof"]:nil;
    id nativeRecipeEffectVariant=plan[@"nativeRecipeEffectVariant"]?:plan[@"effectVariant"];
    const BOOL noViableNativeOverlap=[plan[@"djMixCandidate"]isEqual:@NO];
    const BOOL verifiedEchoSubstitution=[plan[@"localEchoSubstitution"]isEqual:@YES]&&
        [plan[@"localEchoSubstitutionRequested"]isEqual:@YES]&&
        SGAutoDJLiveEchoMatchesSelectedVariant(plan[@"selectedNativeEffectVariant"],nativeRecipeEffectVariant,
            plan[@"nativeRecipeConservativeOriginalFallback"])&&
        (([plan[@"localEchoBaseProofKind"]isEqual:@"exact-active-trackinfo-complete-outgoing-metadata"] &&
          [plan[@"nativeOverlayWritten"]isEqual:@NO]) ||
         ([plan[@"localEchoBaseProofKind"]isEqual:@"exact-retained-outgoing-timing-without-echo"] &&
          [plan[@"nativeOverlayWritten"]isEqual:@YES]))&&
        [baseProof[@"exactRouteVerified"]isEqual:@YES]&&
        [baseProof[@"completeOutgoingEffectMetadata"]isEqual:@YES]&&
        [baseProof[@"noEchoFamilyMetadata"]isEqual:@YES]&&
        [baseProof[@"baseTimingMatchesCandidate"]isEqual:@YES];
    if(_liveOutgoingEchoBinding||!plan||(!noViableNativeOverlap&&!verifiedEchoSubstitution)||
       ![analyzedSnapshot[@"automaticFuturePairScheduling"]isEqual:@YES])return;
    NSDictionary *s=_snapshot();double now=_clock();
    NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(s[@"orderedQueueWitness"],s,now);
    NSDictionary *nextRow=SGFreshOrderedNextRow(s,now);
    NSDictionary *source=SGVerifiedNativeSourceBounds(s,now);
    NSDictionary *presentationClock=[self observeLiveEchoPresentationClock:s now:now];
    _liveEchoTimingStatus=presentationClock;
    NSNumber *bpm=plan[@"bpmA"];
    id nativeCueValue=plan[@"startAms"];
    const double nativeCueStart=[nativeCueValue isKindOfClass:NSNumber.class]?
        [nativeCueValue doubleValue]/1000.0:NAN;
    NSDictionary *occurrence=SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"]);
    if([_liveOutgoingEchoAttemptedOccurrence isEqual:occurrence])return;
    BOOL exact=occurrence.count>=8&&[plan[@"pairOccurrence"] isEqual:occurrence]&&
        [admission[@"allowed"]isEqual:@YES]&&
        [admission[@"providerPolicy"]isEqual:@"same-provider-autoplay-prefix-v1"]&&
        [admission[@"currentProvider"]isEqual:@"autoplay"]&&[nextRow[@"provider"]isEqual:@"autoplay"]&&
        [nextRow[@"uri"]isEqual:s[@"nextURI"]]&&[nextRow[@"uid"]isEqual:s[@"nextUID"]];
    BOOL liveExceptClock=[s[@"enabled"]isEqual:@YES]&&[self automaticWanted:s]&&[self eligible:s]&&[self modeReady:s]&&
        [s[@"localOutput"]isEqual:@YES]&&[s[@"playing"]isEqual:@YES]&&[s[@"paused"]isEqual:@NO]&&
        [s[@"loading"]isEqual:@NO]&&isfinite([s[@"speed"]doubleValue])&&fabs([s[@"speed"]doubleValue]-1.0)<.001&&
        !_pending&&!_restoring&&!_ownedRecipe&&!_metadataToken&&!_modeOperation&&!_recipeCleanupOperation&&
        !_firstRefreshCleanupDebt&&source&&[source[@"token"]isEqual:plan[@"sourceDurationToken"]]&&
        isfinite(nativeCueStart)&&nativeCueStart>0&&nativeCueStart<=[source[@"outgoingSeconds"]doubleValue]&&
        [plan[@"outgoingSourceSeconds"] isKindOfClass:NSNumber.class]&&[bpm isKindOfClass:NSNumber.class]&&
        isfinite(bpm.doubleValue)&&bpm.doubleValue>=40&&bpm.doubleValue<=240&&SGPlayerMusicOutput()!=NULL;
    NSArray *clockOccurrence=@[s[@"sessionID"]?:@"",s[@"contextURI"]?:@"",s[@"playbackID"]?:@"",
        s[@"uri"]?:@"",s[@"uid"]?:@"",s[@"controlRevision"]?:@""];
    BOOL clockBound=[presentationClock[@"occurrence"]isEqual:clockOccurrence];
    if(!exact||!liveExceptClock||!clockBound)return;
    _liveEchoCachedFallbackPlan=[plan copy];_liveEchoCachedPairKey=SGLiveEchoReadPairKey(s);
    _liveEchoCachedOutgoingSeconds=[source[@"outgoingSeconds"]doubleValue];
    _liveEchoCachedIncomingSeconds=[source[@"incomingSeconds"]doubleValue];
    _liveEchoCachedExpiresAt=now+600.0;
    if(![presentationClock[@"valid"]isEqual:@YES]){
        _liveEchoPendingPresentationPlan=nil;
        _liveEchoAnalysisStatus=@{@"state":@"presentation-clock-rejected",@"reason":presentationClock[@"reason"]?:@"invalid-clock",
            @"pairOccurrence":occurrence,@"nativeCueAlignmentVerified":@NO,@"presentationClock":presentationClock};return;
    }
    if(![presentationClock[@"stable"]isEqual:@YES]){
        _liveEchoPendingPresentationPlan=@{@"plan":[plan copy],@"pairOccurrence":occurrence,
            @"presentationClockOccurrence":clockOccurrence,@"expiresAt":@(now+5),
            @"capturedPositionSeconds":s[@"position"]?:NSNull.null};
        _liveEchoAnalysisStatus=@{@"state":@"presentation-clock-plan-held",@"reason":@"waiting-for-second-continuous-sample",
            @"pairOccurrence":occurrence,@"nativeCueAlignmentVerified":@NO,@"presentationClock":presentationClock,
            @"sourceBoundsRevalidation":plan[@"readOnlySourceBoundsValidation"]?:@{}};return;
    }
    _liveEchoPendingPresentationPlan=nil;
    NSMutableDictionary *binding=[NSMutableDictionary dictionary];
    for(NSString *key in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"nextURI",@"nextUID"])
        binding[key]=[s[key] copy];
    binding[@"controlRevision"]=s[@"controlRevision"];
    binding[@"automaticOptIn"]=@YES;binding[@"exactRecommendationPair"]=@YES;
    binding[@"nativeNoViableOverlap"]=@(noViableNativeOverlap);
    binding[@"nativeEchoSubstitutionVerified"]=@(verifiedEchoSubstitution);
    if(verifiedEchoSubstitution){
        binding[@"nativeEchoBaseProof"]=baseProof;
        binding[@"nativeEchoBaseProofKind"]=plan[@"localEchoBaseProofKind"]?:@"";
        binding[@"nativeSelectedEffectVariant"]=plan[@"selectedNativeEffectVariant"]?:@"";
        binding[@"nativeRecipeEffectVariant"]=plan[@"nativeRecipeEffectVariant"]?:plan[@"effectVariant"]?:@"";
        binding[@"nativeEchoSubstitutionRequested"]=plan[@"localEchoSubstitutionRequested"]?:@NO;
        binding[@"nativeRecipeConservativeOriginalFallback"]=plan[@"nativeRecipeConservativeOriginalFallback"]?:@NO;
        binding[@"nativeOverlayWritten"]=plan[@"nativeOverlayWritten"]?:@YES;
    }
    binding[@"routeVerified"]=@YES;
    binding[@"sourceDurationProofFresh"]=@YES;binding[@"sourceDurationToken"]=source[@"token"];
    binding[@"outgoingSourceSeconds"]=source[@"outgoingSeconds"]?:plan[@"outgoingSourceSeconds"];
    binding[@"incomingSourceSeconds"]=source[@"incomingSeconds"]?:plan[@"incomingSourceSeconds"];
    binding[@"outgoingCueStartSeconds"]=@(nativeCueStart);
    binding[@"timingBasis"]=@"exact-occurrence-presented-playback-duration";
    binding[@"nativeCueAlignmentVerified"]=@NO;
    binding[@"presentationClockOccurrence"]=presentationClock[@"occurrence"];
    if([plan[@"durationMs"] isKindOfClass:NSNumber.class]&&isfinite([plan[@"durationMs"]doubleValue])&&
       [plan[@"durationMs"]doubleValue]>0)
        binding[@"nativeCandidateDurationSeconds"]=@([plan[@"durationMs"]doubleValue]/1000.0);
    binding[@"bpmA"]=bpm;binding[@"pairOccurrence"]=occurrence;
    NSString *error=nil;NSDictionary *result=SGAutoDJLiveOutgoingEchoArm(binding,&error);
    if(![result[@"accepted"]isEqual:@YES]){
        _liveEchoAnalysisStatus=@{@"state":@"waiting-for-audio-arm",
            @"reason":error?:@"live-echo-arm-not-accepted",@"pairOccurrence":occurrence,
            @"nativeCueAlignmentVerified":@NO};return;
    }
    NSMutableDictionary *stored=[binding mutableCopy];
    stored[@"routeToken"]=result[@"routeToken"];stored[@"epoch"]=result[@"epoch"];
    stored[@"outputToken"]=@((uint64_t)(uintptr_t)SGPlayerMusicOutput());
    stored[@"sourceDurationSeconds"]=binding[@"outgoingSourceSeconds"];
    stored[@"incomingSourceDurationSeconds"]=binding[@"incomingSourceSeconds"];
    _liveOutgoingEchoBinding=[stored copy];
}

#if SG_DRIVER
- (void)stageLiveMixBusFilterForPlan:(NSDictionary *)plan analyzedSnapshot:(NSDictionary *)s {
    NSAssert(NSThread.isMainThread,@"Main only");
    const BOOL underwater=[plan[@"mixBusFilterStyle"]isEqual:@"underwater-low-pass"];
    if(_liveMixBusFilterPending||_liveMixBusFilterBinding||
       [_liveMixBusFilterAttemptedOccurrence isEqual:plan[@"pairOccurrence"]]||
       ![plan[@"djMixCandidate"]isEqual:@NO]||![plan[@"mixBusFilterAuditionRequested"]isEqual:@YES]||
       ![plan[@"auditionOnly"]isEqual:@YES]||![plan[@"nativeOverlayWritten"]isEqual:@NO]||
        ![s[@"automaticFuturePairScheduling"]isEqual:@YES])return;
    if(![s[@"diagnosticMixBusFilterAudition"]isEqual:@YES]&&
       !(underwater&&[s[@"diagnosticUnderwaterFilterAudition"]isEqual:@YES]))return;
    if(underwater&&(![s[@"diagnosticUnderwaterFilterAudition"]isEqual:@YES]||
       ![plan[@"candidateNativeEffectVariant"]isEqual:@"native-lowpass-out-underwater"]||
       ![plan[@"requestedEffectVariant"]isEqual:@"mixbus-underwater-low-pass"]||
       ![plan[@"outgoingOnlyIntervalProof"]isKindOfClass:NSDictionary.class])){
        _liveEchoAnalysisStatus=@{@"state":@"mixbus-filter-rejected",@"reason":@"underwater-style-or-outgoing-only-proof-missing",
            @"pairOccurrence":plan[@"pairOccurrence"]?:@{},@"mixBusScope":@"mixBus",
            @"filterStyle":@"underwater-low-pass",@"effectRenderVerified":@NO};return;
    }
    NSDictionary *base=plan[@"mixBusBaseProof"];
    if(![base[@"available"]isEqual:@YES]||![base[@"exactRouteVerified"]isEqual:@YES]||
       ![base[@"completeOutgoingEffectMetadata"]isEqual:@YES]||
       ![base[@"noNativeFilterFamilyMetadata"]isEqual:@YES]||
       ![base[@"noEchoFamilyMetadata"]isEqual:@YES]||![base[@"noReverbFamilyMetadata"]isEqual:@YES]){
        _liveEchoAnalysisStatus=@{@"state":@"mixbus-filter-rejected",@"reason":@"exact-clean-base-proof-missing",
            @"pairOccurrence":plan[@"pairOccurrence"]?:@{},@"mixBusScope":@"mixBus",@"mixBusBaseProof":base?:@{}};return;
    }
    NSDictionary *source=SGVerifiedNativeSourceBounds(s,_clock());
    NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(s[@"orderedQueueWitness"],s,_clock());
    NSDictionary *next=SGFreshOrderedNextRow(s,_clock());
    NSDictionary *occurrence=SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"]);
    const BOOL exact=occurrence.count>=8&&[occurrence isEqual:plan[@"pairOccurrence"]]&&
        [admission[@"allowed"]isEqual:@YES]&&[admission[@"providerPolicy"]isEqual:@"same-provider-autoplay-prefix-v1"]&&
        [admission[@"currentProvider"]isEqual:@"autoplay"]&&[next[@"provider"]isEqual:@"autoplay"]&&
        [next[@"uri"]isEqual:s[@"nextURI"]]&&[next[@"uid"]isEqual:s[@"nextUID"]];
    const BOOL stable=[s[@"enabled"]isEqual:@YES]&&[self automaticWanted:s]&&[self eligible:s]&&[self modeReady:s]&&
       [s[@"localOutput"]isEqual:@YES]&&[s[@"playing"]isEqual:@YES]&&[s[@"paused"]isEqual:@NO]&&
        [s[@"loading"]isEqual:@NO]&&! [s[@"repeatingTrack"]isEqual:@YES]&&
        isfinite([s[@"speed"]doubleValue])&&fabs([s[@"speed"]doubleValue]-1.0)<.001&&source&&
       [source[@"token"]isEqual:plan[@"sourceDurationToken"]]&&
       !_pending&&!_restoring&&!_ownedRecipe&&
        !_metadataToken&&!_modeOperation&&!_recipeCleanupOperation&&!_firstRefreshCleanupDebt;
    if(SGAudioEffectsIsRunning()){
        _liveEchoAnalysisStatus=@{@"state":@"mixbus-filter-rejected",@"reason":@"upstream-vitrine-dsp-already-active",
            @"pairOccurrence":occurrence,@"mixBusScope":@"mixBus",@"effectRenderVerified":@NO};return;
    }
    if(!exact||!stable||!SGPlayerMusicOutput()){
        _liveEchoAnalysisStatus=@{@"state":@"mixbus-filter-rejected",@"reason":!exact?@"exact-autoplay-pair-proof-missing":
            @"playback-or-source-bound-proof-missing",@"pairOccurrence":occurrence?:@{},@"mixBusScope":@"mixBus"};return;
    }
    NSNumber *bpm=plan[@"bpmA"],*bpmB=plan[@"bpmB"];
    if(![bpm isKindOfClass:NSNumber.class]||!isfinite(bpm.doubleValue)||bpm.doubleValue<40||bpm.doubleValue>240||
       ![bpmB isKindOfClass:NSNumber.class]||!isfinite(bpmB.doubleValue)||bpmB.doubleValue<40||bpmB.doubleValue>240){
        _liveEchoAnalysisStatus=@{@"state":@"mixbus-filter-rejected",@"reason":@"usable-pair-tempos-required",
            @"pairOccurrence":occurrence,@"mixBusScope":@"mixBus"};return;
    }
    double relationship=0;double ratios[]={.5,1,2};
    double best=DBL_MAX;for(NSUInteger i=0;i<3;i++)best=fmin(best,fabs(log((bpmB.doubleValue/bpm.doubleValue)/ratios[i])));
    relationship=best;
    if(!isfinite(relationship)||relationship>log(1.04)){
        _liveEchoAnalysisStatus=@{@"state":@"mixbus-filter-rejected",@"reason":@"pair-tempo-drift-exceeds-four-percent",
            @"pairOccurrence":occurrence,@"mixBusScope":@"mixBus",@"bpmA":bpm,@"bpmB":bpmB,
            @"nearestTempoRelationLogError":@(relationship)};return;
    }
    _liveMixBusFilterPending=@{@"plan":[plan copy],@"occurrence":occurrence,@"baseProof":[base copy],
        @"mixBusFilterStyle":underwater?@"underwater-low-pass":@"open-sweep",
        @"outgoingOnlyIntervalProof":plan[@"outgoingOnlyIntervalProof"]?:@{},
        @"outgoingSeconds":source[@"outgoingSeconds"],@"incomingSeconds":source[@"incomingSeconds"],
        @"presentedDurationSeconds":s[@"duration"]?:@0,
        @"startedAt":@(_clock()),@"lastClock":@{},@"lastPosition":NSNull.null};
    _liveEchoAnalysisStatus=@{@"state":@"mixbus-filter-waiting-for-clock-map",
        @"reason":@"need-continuous-presented-clock-and-postrender-frame-samples",
        @"pairOccurrence":occurrence,@"mixBusScope":@"mixBus",
        @"filterStyle":underwater?@"underwater-low-pass":@"open-sweep",@"nativeOverlayWritten":@NO,
        @"timingBasis":@"presented-clock-to-postrender-frame-counter"};
}

- (void)updateLiveMixBusFilterForSnapshot:(NSDictionary *)s now:(double)now {
    if(!_liveMixBusFilterPending&&!_liveMixBusFilterBinding)return;
    NSDictionary *owner=_liveMixBusFilterBinding?:_liveMixBusFilterPending;
    NSDictionary *occurrence=owner[@"occurrence"];
    if(_liveMixBusFilterPending&&now-[owner[@"startedAt"]doubleValue]>10.0){
        _liveMixBusFilterPending=nil;_liveMixBusFilterAttemptedOccurrence=[occurrence copy];
        SGAutoDJLiveMixBusFilterCancel(@"mixbus-clock-map-timeout");
        _liveEchoAnalysisStatus=@{@"state":@"terminal",@"reason":@"mixbus-clock-map-timeout",
            @"pairOccurrence":occurrence?:@{},@"mixBusScope":@"mixBus",@"nativeOverlayWritten":@NO};return;
    }
    NSDictionary *current=SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"]);
    const BOOL identity=[occurrence isEqual:current];
    NSDictionary *source=SGVerifiedNativeSourceBounds(s,now);
    NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(s[@"orderedQueueWitness"],s,now);
    NSDictionary *next=SGFreshOrderedNextRow(s,now);
    const BOOL ordered=[admission[@"allowed"]isEqual:@YES]&&
        [admission[@"providerPolicy"]isEqual:@"same-provider-autoplay-prefix-v1"]&&
        [admission[@"currentProvider"]isEqual:@"autoplay"]&&[next[@"provider"]isEqual:@"autoplay"]&&
        [next[@"uri"]isEqual:s[@"nextURI"]]&&[next[@"uid"]isEqual:s[@"nextUID"]];
    NSDictionary *controller=SGAutoDJLiveMixBusFilterStatus();
    NSString *failure=nil;
    if(!identity)failure=@"mixbus-pair-or-control-changed";
    else if(!ordered)failure=@"mixbus-ordered-queue-proof-changed";
    else if(![s[@"enabled"]isEqual:@YES]||![self automaticWanted:s]||![self eligible:s]||
        ![self modeReady:s]||![s[@"playing"]isEqual:@YES]||![s[@"paused"]isEqual:@NO]||
        ![s[@"localOutput"]isEqual:@YES]||fabs([s[@"speed"]doubleValue]-1.0)>.001)
        failure=@"mixbus-playback-policy-changed";
    else if(SGAudioEffectsIsRunning())failure=@"upstream-vitrine-dsp-became-active";
    else if(!source||SGLiveEchoSourceDurationMilliseconds(source[@"outgoingSeconds"])!=
        SGLiveEchoSourceDurationMilliseconds(owner[@"outgoingSeconds"])||
        SGLiveEchoSourceDurationMilliseconds(source[@"incomingSeconds"])!=
        SGLiveEchoSourceDurationMilliseconds(owner[@"incomingSeconds"]))failure=@"mixbus-source-bounds-changed";
    else if(!isfinite([s[@"duration"]doubleValue])||
        fabs([s[@"duration"]doubleValue]-[owner[@"presentedDurationSeconds"]doubleValue])>.5)
        failure=@"mixbus-presented-duration-changed";
    NSDictionary *clock=SGAutoDJLiveMixBusFilterClock();
    const BOOL underwater=[owner[@"mixBusFilterStyle"]isEqual:@"underwater-low-pass"];
    NSDictionary *outgoingOnly=owner[@"outgoingOnlyIntervalProof"];
    if(!failure&&underwater){
        const uint64_t nowHost=[clock[@"hostTicks"]unsignedLongLongValue];
        const uint64_t verifiedHost=[outgoingOnly[@"verifiedAtHostTicks"]unsignedLongLongValue];
        const uint64_t expiresHost=[outgoingOnly[@"expiresAtHostTicks"]unsignedLongLongValue];
        mach_timebase_info_data_t proofTB={0,0};mach_timebase_info(&proofTB);
        const double proofAge=proofTB.denom&&nowHost>=verifiedHost
            ?(double)(nowHost-verifiedHost)*(double)proofTB.numer/(double)proofTB.denom/1e9:INFINITY;
        const double proofLifetime=proofTB.denom&&expiresHost>=verifiedHost
            ?(double)(expiresHost-verifiedHost)*(double)proofTB.numer/(double)proofTB.denom/1e9:INFINITY;
        if(![s[@"diagnosticUnderwaterFilterAudition"]isEqual:@YES]||
           ![outgoingOnly[@"verified"]isEqual:@YES]||
           ![outgoingOnly[@"verificationMethod"]isEqual:@"same-occurrence-native-usb-frame-map"]||
           ![outgoingOnly[@"pairOccurrence"]isEqual:occurrence]||
           ![outgoingOnly[@"outgoingURI"]isEqual:s[@"uri"]]||![outgoingOnly[@"outgoingUID"]isEqual:s[@"uid"]]||
           ![outgoingOnly[@"incomingURI"]isEqual:s[@"nextURI"]]||![outgoingOnly[@"incomingUID"]isEqual:s[@"nextUID"]]||
           [outgoingOnly[@"epoch"]unsignedLongLongValue]!=[clock[@"epoch"]unsignedLongLongValue]||
           [outgoingOnly[@"routeToken"]unsignedLongLongValue]!=[clock[@"routeToken"]unsignedLongLongValue]||
           [outgoingOnly[@"outputToken"]unsignedLongLongValue]!=[clock[@"outputToken"]unsignedLongLongValue]||
           ![outgoingOnly[@"verifiedAtHostTicks"]isKindOfClass:NSNumber.class]||
           ![outgoingOnly[@"expiresAtHostTicks"]isKindOfClass:NSNumber.class]||
           verifiedHost>nowHost||expiresHost<=nowHost||proofAge<0||proofAge>.75||
           proofLifetime<=0||proofLifetime>1.0||
           ![outgoingOnly[@"outgoingOnlyBoundaryFrame"]isKindOfClass:NSNumber.class]||
           ![outgoingOnly[@"incomingEarliestFrame"]isKindOfClass:NSNumber.class]||
           [outgoingOnly[@"outgoingOnlyBoundaryFrame"]unsignedLongLongValue]>[outgoingOnly[@"incomingEarliestFrame"]unsignedLongLongValue])
            failure=@"underwater-outgoing-only-frame-proof-stale-or-mismatched";
    }
    if(!failure&&(![clock[@"routeStable"]isEqual:@YES]||
       (SGAutoDJLiveOutgoingEchoCurrentRouteToken()!=[owner[@"routeToken"]unsignedLongLongValue]&&_liveMixBusFilterBinding)))
        failure=@"mixbus-route-changed";
    if(_liveMixBusFilterBinding&&!failure&&
       ([clock[@"epoch"]unsignedLongLongValue]!=[owner[@"epoch"]unsignedLongLongValue]||
        [clock[@"outputToken"]unsignedLongLongValue]!=[owner[@"outputToken"]unsignedLongLongValue]))
        failure=@"mixbus-output-or-epoch-changed";
    if(failure){
        SGAutoDJLiveMixBusFilterCancel(failure);_liveMixBusFilterAttemptedOccurrence=[occurrence copy];
        _liveEchoAnalysisStatus=@{@"state":@"terminal",@"reason":failure,@"pairOccurrence":occurrence?:@{},
            @"mixBusScope":@"mixBus",@"nativeOverlayWritten":@NO,
            @"localMixBusFilterStatus":controller?:@{},@"effectRenderVerified":@NO};
        _autoplayNativeReceipt=@{@"state":@"mixBus-filter-cancelled",@"reason":failure,
            @"scope":@"mixBus",@"pairOccurrence":occurrence?:@{},@"nativeOverlayWritten":@NO,
            @"effectRenderVerified":@NO};_liveMixBusFilterPending=nil;_liveMixBusFilterBinding=nil;return;
    }
    if(_liveMixBusFilterBinding){
        if(![controller[@"active"]isEqual:@YES]){
            const BOOL completed=[controller[@"reason"]isEqual:@"mixbus-filter-complete"];
            _liveMixBusFilterAttemptedOccurrence=[occurrence copy];
            _liveEchoAnalysisStatus=@{@"state":completed?@"mixBus-filter-completed":@"terminal",
                @"reason":controller[@"reason"]?:@"mixbus-filter-ended",@"pairOccurrence":occurrence,
                @"mixBusScope":@"mixBus",@"timingBasis":@"presented-clock-to-postrender-frame-counter",
                @"renderedFrames":controller[@"renderedFrames"]?:@0,@"nativeOverlayWritten":@NO,
                @"effectRenderVerified":@NO};
            _autoplayNativeReceipt=@{@"state":completed?@"mixBus-filter-completed":@"mixBus-filter-cancelled",
                @"reason":controller[@"reason"]?:@"mixbus-filter-ended",@"scope":@"mixBus",
                @"pairOccurrence":occurrence,@"renderedFrames":controller[@"renderedFrames"]?:@0,
                @"nativeOverlayWritten":@NO,@"effectRenderVerified":@NO};
            SGAutoDJLiveMixBusFilterCancel(@"mixbus-terminal");_liveMixBusFilterBinding=nil;return;
        }
        NSDictionary *last=owner[@"lastClock"];
        double lastPosition=[owner[@"lastPosition"]doubleValue];
        if([last[@"valid"]isEqual:@YES]&&[clock[@"valid"]isEqual:@YES]){
            double df=[clock[@"frame"]doubleValue]-[last[@"frame"]doubleValue];
            double rate=[clock[@"sampleRate"]doubleValue],dp=[s[@"position"]doubleValue]-lastPosition;
            double hs=0;uint64_t ticks=[clock[@"hostTicks"]unsignedLongLongValue]-[last[@"hostTicks"]unsignedLongLongValue];
            mach_timebase_info_data_t tb={0,0};mach_timebase_info(&tb);
            if(tb.denom)hs=(double)ticks*(double)tb.numer/(double)tb.denom/1e9;
            if(df<=0||dp<=0||fabs(dp-df/rate)>.025||fabs(hs-df/rate)>.050){
                SGAutoDJLiveMixBusFilterCancel(@"mixbus-frame-position-clock-drift");
                _liveMixBusFilterAttemptedOccurrence=[occurrence copy];_liveMixBusFilterBinding=nil;
                _liveEchoAnalysisStatus=@{@"state":@"terminal",@"reason":@"mixbus-frame-position-clock-drift",
                    @"pairOccurrence":occurrence,@"mixBusScope":@"mixBus",@"effectRenderVerified":@NO};return;
            }
        }
        NSMutableDictionary *updated=[owner mutableCopy];updated[@"lastClock"]=clock;
        updated[@"lastPosition"]=s[@"position"]?:@0;_liveMixBusFilterBinding=[updated copy];
        return;
    }
    if(![clock[@"valid"]isEqual:@YES])return;
    NSDictionary *last=owner[@"lastClock"];
    if(![last[@"valid"]isEqual:@YES]){
        NSMutableDictionary *updated=[owner mutableCopy];updated[@"lastClock"]=clock;
        updated[@"lastPosition"]=s[@"position"]?:@0;_liveMixBusFilterPending=[updated copy];return;
    }
    if([clock[@"epoch"]unsignedLongLongValue]!=[last[@"epoch"]unsignedLongLongValue]||
       [clock[@"routeToken"]unsignedLongLongValue]!=[last[@"routeToken"]unsignedLongLongValue]||
       [clock[@"outputToken"]unsignedLongLongValue]!=[last[@"outputToken"]unsignedLongLongValue]||
       fabs([clock[@"sampleRate"]doubleValue]-[last[@"sampleRate"]doubleValue])>.5){
        _liveMixBusFilterPending=nil;_liveMixBusFilterAttemptedOccurrence=[occurrence copy];
        _liveEchoAnalysisStatus=@{@"state":@"terminal",@"reason":@"mixbus-output-clock-identity-changed",
            @"pairOccurrence":occurrence,@"mixBusScope":@"mixBus",@"effectRenderVerified":@NO};return;
    }
    double df=[clock[@"frame"]doubleValue]-[last[@"frame"]doubleValue];
    double rate=[clock[@"sampleRate"]doubleValue],dp=[s[@"position"]doubleValue]-[owner[@"lastPosition"]doubleValue];
    uint64_t tickDelta=[clock[@"hostTicks"]unsignedLongLongValue]-[last[@"hostTicks"]unsignedLongLongValue];
    mach_timebase_info_data_t tb={0,0};mach_timebase_info(&tb);
    double hostSeconds=tb.denom?(double)tickDelta*(double)tb.numer/(double)tb.denom/1e9:0;
    const double frameSeconds=df/rate;
    if(df<=0||dp<=0||!isfinite(frameSeconds)||fabs(dp-frameSeconds)>.025||fabs(hostSeconds-frameSeconds)>.050){
        _liveMixBusFilterPending=nil;_liveMixBusFilterAttemptedOccurrence=[occurrence copy];
        _liveEchoAnalysisStatus=@{@"state":@"terminal",@"reason":@"mixbus-clock-map-not-stable",
            @"pairOccurrence":occurrence,@"mixBusScope":@"mixBus",
            @"presentedDeltaSeconds":@(dp),@"renderedDeltaSeconds":@(frameSeconds),
            @"hostDeltaSeconds":@(hostSeconds)};
        return;
    }
    NSDictionary *presentation=[self observeLiveEchoPresentationClock:s now:now];
    if(![presentation[@"valid"]isEqual:@YES]||![presentation[@"stable"]isEqual:@YES])return;
    NSDictionary *plan=owner[@"plan"];double bpm=[plan[@"bpmA"]doubleValue];
    double duration=[s[@"duration"]doubleValue],position=[s[@"position"]doubleValue];
    const double configuredBlend=[s[@"blendSeconds"]doubleValue];
    const double handoffLead=fmax(2.5,(isfinite(configuredBlend)&&configuredBlend>=0?configuredBlend:5.0)+1.0);
    const double gesture=2.0*60.0/bpm;
    const uint64_t currentFrame=[clock[@"frame"]unsignedLongLongValue];
    const double frameRate=[clock[@"sampleRate"]doubleValue];
    uint64_t startFrame=0,endFrame=0;double start=0,end=0;
    if(underwater){
        endFrame=[outgoingOnly[@"outgoingOnlyBoundaryFrame"]unsignedLongLongValue];
        const uint64_t incomingEarliest=[outgoingOnly[@"incomingEarliestFrame"]unsignedLongLongValue];
        const uint64_t gestureFrames=(uint64_t)llround(gesture*frameRate);
        if(!gestureFrames||endFrame<=gestureFrames||endFrame>incomingEarliest||endFrame<=currentFrame+rate||
           endFrame-gestureFrames<currentFrame+rate){
            _liveMixBusFilterPending=nil;_liveMixBusFilterAttemptedOccurrence=[occurrence copy];
            _liveEchoAnalysisStatus=@{@"state":@"terminal",@"reason":@"underwater-verified-window-not-future-or-short",
                @"pairOccurrence":occurrence,@"mixBusScope":@"mixBus",@"filterStyle":@"underwater-low-pass",
                @"currentFrame":@(currentFrame),@"startFrame":@(endFrame>gestureFrames?endFrame-gestureFrames:0),
                @"outgoingOnlyBoundaryFrame":@(endFrame),@"incomingEarliestFrame":@(incomingEarliest)};return;
        }
        startFrame=endFrame-gestureFrames;
        start=position+(double)(startFrame-currentFrame)/frameRate;
        end=position+(double)(endFrame-currentFrame)/frameRate;
    }else{
        end=duration-handoffLead;start=end-gesture;
        if(!isfinite(duration)||duration<=0||!isfinite(start)||start<position+1.0||end<=start){
            _liveMixBusFilterPending=nil;_liveMixBusFilterAttemptedOccurrence=[occurrence copy];
            _liveEchoAnalysisStatus=@{@"state":@"terminal",@"reason":@"mixbus-presented-window-too-late",
                @"pairOccurrence":occurrence,@"mixBusScope":@"mixBus",@"presentationPosition":@(position),
                @"gestureStartPosition":@(start),@"gestureEndPosition":@(end)};return;
        }
        startFrame=currentFrame+(uint64_t)llround((start-position)*frameRate);
        endFrame=currentFrame+(uint64_t)llround((end-position)*frameRate);
    }
    if(!isfinite(bpm)||bpm<40||bpm>240||!isfinite(start)||!isfinite(end)||
       start<position+1.0||end<=start){
        _liveMixBusFilterPending=nil;_liveMixBusFilterAttemptedOccurrence=[occurrence copy];
        _liveEchoAnalysisStatus=@{@"state":@"terminal",@"reason":@"mixbus-presented-window-too-late",
            @"pairOccurrence":occurrence,@"mixBusScope":@"mixBus",@"presentationPosition":@(position),
            @"gestureStartPosition":@(start),@"gestureEndPosition":@(end)};return;
    }
    NSMutableDictionary *arm=[NSMutableDictionary dictionary];
    for(NSString *key in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"nextURI",@"nextUID"])
        arm[key]=s[key]?:@"";
    arm[@"controlRevision"]=s[@"controlRevision"]?:@0;arm[@"driverOptIn"]=@YES;
    arm[@"wholeMixScope"]=@YES;arm[@"exactPair"]=@YES;arm[@"presentedClockStable"]=@YES;
    arm[@"routeVerified"]=@YES;arm[@"incomingNotYetExpected"]=@YES;arm[@"noNativeFilterApplied"]=@YES;
    arm[@"filterStyle"]=underwater?@"underwater-low-pass":@"open-sweep";
    if(underwater)arm[@"outgoingOnlyIntervalProof"]=outgoingOnly;
    arm[@"nativeOverlayWritten"]=@NO;arm[@"tempoDriftVerified"]=@YES;
    arm[@"sampleRate"]=@(rate);arm[@"bpm"]=@(bpm);arm[@"tempoDriftBeats"]=@0;
    arm[@"startFrame"]=@(startFrame);arm[@"endFrame"]=@(endFrame);
    arm[@"epoch"]=clock[@"epoch"];arm[@"routeToken"]=clock[@"routeToken"];arm[@"outputToken"]=clock[@"outputToken"];
    NSString *error=nil;NSDictionary *armed=SGAutoDJLiveMixBusFilterArm(arm,&error);
    if(![armed[@"accepted"]isEqual:@YES]){
        _liveMixBusFilterPending=nil;_liveMixBusFilterAttemptedOccurrence=[occurrence copy];
        _liveEchoAnalysisStatus=@{@"state":@"terminal",@"reason":error?:@"mixbus-arm-rejected",
            @"pairOccurrence":occurrence,@"mixBusScope":@"mixBus"};return;
    }
    arm[@"lastClock"]=clock;arm[@"lastPosition"]=s[@"position"]?:@0;
    _liveMixBusFilterBinding=[arm copy];_liveMixBusFilterPending=nil;
    NSDictionary *receipt=@{@"state":@"mixBus-filter-armed",@"scope":@"mixBus",
        @"pairOccurrence":occurrence,@"selectedNativeEffectVariant":@"unchanged-spotify-base",
        @"nativeCueClass":@"source-bounded-native-nonbeat-cue-no-viable-dj-overlap",
        @"requestedEffectVariant":underwater?@"mixbus-underwater-low-pass":@"mixbus-lowpass-sweep",
        @"filterStyle":underwater?@"underwater-low-pass":@"open-sweep",
        @"timingBasis":underwater?@"same-occurrence-verified-outgoing-only-output-frame-boundary":@"presented-clock-to-postrender-frame-counter",
        @"startPositionSeconds":@(start),@"endPositionSeconds":@(end),@"gestureBeats":@2,
        @"gestureDurationBasis":@"two-beat-duration-from-outgoing-bpm-no-bar-phase-claim",
        @"handoffLeadSeconds":@(handoffLead),@"configuredBlendSeconds":@(configuredBlend),
        @"expectedIncomingEarliestPositionSeconds":@(duration-fmax(0.0,configuredBlend)),@"barPhaseVerified":@NO,
        @"bpm":@(bpm),@"startFrame":@(startFrame),@"endFrame":@(endFrame),
        @"nativeOverlayWritten":@NO,@"spotifyBaseModified":@NO,
        @"outgoingOnlyIntervalVerified":underwater?@YES:@NO,@"incomingContributionVerified":@NO,
        @"rendererVerified":@NO,@"effectRenderVerified":@NO,@"mixBusBaseProof":owner[@"baseProof"]?:@{}};
    _autoplayNativeReceipt=receipt;_liveEchoAnalysisStatus=receipt;
}
#endif

- (void)updateLiveOutgoingEchoForSnapshot:(NSDictionary *)s now:(double)now {
    if(!_liveOutgoingEchoBinding)return;
    NSDictionary *clock=_liveEchoTimingStatus;
    NSDictionary *b=_liveOutgoingEchoBinding;
    BOOL identity=YES;
    for(NSString *key in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"nextURI",@"nextUID"])
        identity=identity&&[b[key] isEqual:s[key]];
    identity=identity&&[b[@"controlRevision"]isEqual:s[@"controlRevision"]];
    NSDictionary *source=SGVerifiedNativeSourceBounds(s,now);
    NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(s[@"orderedQueueWitness"],s,now);
    NSDictionary *nextRow=SGFreshOrderedNextRow(s,now);
    BOOL orderedProofFresh=[admission[@"allowed"]isEqual:@YES]&&
        [admission[@"providerPolicy"]isEqual:@"same-provider-autoplay-prefix-v1"]&&
        [admission[@"currentProvider"]isEqual:@"autoplay"]&&[nextRow[@"provider"]isEqual:@"autoplay"]&&
        [nextRow[@"uri"]isEqual:s[@"nextURI"]]&&[nextRow[@"uid"]isEqual:s[@"nextUID"]];
    long long expectedOutgoingMs=SGLiveEchoSourceDurationMilliseconds(b[@"sourceDurationSeconds"]);
    long long expectedIncomingMs=SGLiveEchoSourceDurationMilliseconds(b[@"incomingSourceDurationSeconds"]);
    long long observedOutgoingMs=source?SGLiveEchoSourceDurationMilliseconds(source[@"outgoingSeconds"]):-1;
    long long observedIncomingMs=source?SGLiveEchoSourceDurationMilliseconds(source[@"incomingSeconds"]):-1;
    const BOOL sameSourceLength=source&&expectedOutgoingMs>0&&expectedIncomingMs>0&&
        observedOutgoingMs==expectedOutgoingMs&&observedIncomingMs==expectedIncomingMs;
    const BOOL userPlaybackStable=[s[@"enabled"]isEqual:@YES]&&[self automaticWanted:s]&&
        [s[@"localOutput"]isEqual:@YES]&&[s[@"playing"]isEqual:@YES]&&
        [s[@"paused"]isEqual:@NO]&&[s[@"loading"]isEqual:@NO]&&
        ![s[@"repeatingTrack"]isEqual:@YES]&&isfinite([s[@"speed"]doubleValue])&&
        fabs([s[@"speed"]doubleValue]-1.0)<.001;
    NSDictionary *contextMetadata=[s[@"contextMetadata"]isKindOfClass:NSDictionary.class]?s[@"contextMetadata"]:@{};
    id stateModeOnTracks=contextMetadata[@"automix.mode_on_tracks"];
    id stateMode=contextMetadata[@"automix.mode"];
    const BOOL explicitStateOptOut=(stateModeOnTracks&&! [stateModeOnTracks isEqual:@"true"])||
        (stateMode&&! [stateMode isEqual:@"auto"]);
    NSDictionary *nativeFlags=[s[@"cachedContextFlags"]isKindOfClass:NSDictionary.class]?s[@"cachedContextFlags"]:@{};
    NSDictionary *nativePolicy=[s[@"nativeContextPolicy"]isKindOfClass:NSDictionary.class]?s[@"nativeContextPolicy"]:@{};
    double nativePolicyAge=[nativePolicy[@"ageSeconds"]doubleValue];
    BOOL nativeFlagsBound=isfinite(nativePolicyAge)&&nativePolicyAge>=0&&nativePolicyAge<1.0&&
        [nativeFlags[@"available"]isEqual:@YES]&&[nativeFlags[@"contextURIMatches"]isEqual:@YES]&&
        [nativeFlags[@"localMode"]isEqual:@YES]&&[nativeFlags[@"sourceRecordMatches"]isEqual:@YES]&&
        [nativeFlags[@"sessionID"]isEqual:s[@"sessionID"]]&&[nativeFlags[@"contextURI"]isEqual:s[@"contextURI"]]&&
        [nativeFlags[@"trackURI"]isEqual:s[@"uri"]]&&[nativeFlags[@"trackUID"]isEqual:s[@"uid"]]&&
        [nativeFlags[@"controlEpoch"]isEqual:s[@"controlRevision"]];
    BOOL explicitNativeOptOut=nativeFlagsBound&&
        (([nativeFlags[@"modeOnTracksPresent"]isEqual:@YES]&&![nativeFlags[@"modeOnTracksTrue"]isEqual:@YES])||
         [nativeFlags[@"modeOnTracksValueValid"]isEqual:@NO]||[nativeFlags[@"modeNone"]isEqual:@YES]||
         [nativeFlags[@"modeMixed"]isEqual:@YES]||[nativeFlags[@"modeValueValid"]isEqual:@NO]);
    const BOOL explicitOptOut=explicitStateOptOut||explicitNativeOptOut;
    const BOOL routeStable=SGAutoDJLiveOutgoingEchoCurrentRouteToken()==[b[@"routeToken"]unsignedLongLongValue];
    const BOOL outputStable=(uint64_t)(uintptr_t)SGPlayerMusicOutput()==[b[@"outputToken"]unsignedLongLongValue];
    const BOOL epochStable=SGPlayerSourceEpoch()==[b[@"epoch"]unsignedLongLongValue];
    const BOOL metadataComplete=[s[@"metadata"]isKindOfClass:NSDictionary.class]&&
        [s[@"nextMetadata"]isKindOfClass:NSDictionary.class];
    double position=[s[@"position"]doubleValue],duration=[s[@"duration"]doubleValue];
    double bpm=[b[@"bpmA"]doubleValue];
    const double gestureWindow=8.0*60.0/bpm;
    const BOOL presentedFinalWindow=[clock[@"valid"]isEqual:@YES]&&[clock[@"stable"]isEqual:@YES]&&
        isfinite(position)&&isfinite(duration)&&duration>0&&isfinite(gestureWindow)&&gestureWindow>0&&
        position>=duration-gestureWindow&&position<duration;
    NSDictionary *controller=SGAutoDJLiveOutgoingEchoStatus();
    if([controller[@"finished"]isEqual:@YES]||![controller[@"active"]isEqual:@YES]){
        // A successfully armed one-shot is terminal for this exact occurrence,
        // even if the renderer never found an eligible transient. This prevents
        // repeated analysis ticks from hot re-arming a failed attempt.
        _liveOutgoingEchoAttemptedOccurrence=[b[@"pairOccurrence"] copy];
        NSString *reason=SGText(controller[@"reason"]).length?controller[@"reason"]:@"controller-finished";
        _liveEchoAnalysisStatus=@{ @"state":[controller[@"completed"]isEqual:@YES]?@"completed":@"terminal",
            @"reason":reason,@"pairOccurrence":b[@"pairOccurrence"]?:@{},
            @"renderedTapFrames":controller[@"renderedTapFrames"]?:@0,
            @"nativeCueAlignmentVerified":@NO };
        SGAutoDJLiveOutgoingEchoCancel(reason);
        _liveOutgoingEchoBinding=nil;return;
    }
    NSString *hardFailure=nil;
    if(!identity)hardFailure=@"pair-or-control-identity-changed";
    else if(!userPlaybackStable)hardFailure=@"user-playback-policy-changed";
    else if(explicitOptOut)hardFailure=@"explicit-autodj-opt-out";
    else if(!routeStable)hardFailure=@"audio-route-changed";
    else if(!outputStable)hardFailure=@"music-output-changed";
    else if(!epochStable)hardFailure=@"source-epoch-changed";
    if(hardFailure){
        const BOOL finalWindow=[controller[@"finalWindow"]isEqual:@YES]||presentedFinalWindow;
        _liveOutgoingEchoAttemptedOccurrence=[b[@"pairOccurrence"] copy];
        _liveEchoAnalysisStatus=@{@"state":@"terminal",@"reason":hardFailure,
            @"pairOccurrence":b[@"pairOccurrence"]?:@{},@"renderedTapFrames":controller[@"renderedTapFrames"]?:@0,
            @"failClosedInFinalWindow":@(finalWindow),@"routeStable":@(routeStable),
            @"outputStable":@(outputStable),@"epochStable":@(epochStable),@"nativeCueAlignmentVerified":@NO};
        SGAutoDJLiveOutgoingEchoCancel(hardFailure);_liveOutgoingEchoBinding=nil;return;
    }
    if(source&&!sameSourceLength){
        const BOOL finalWindow=[controller[@"finalWindow"]isEqual:@YES]||presentedFinalWindow;
        if(finalWindow){
            _liveOutgoingEchoAttemptedOccurrence=[b[@"pairOccurrence"] copy];
            _liveEchoAnalysisStatus=@{@"state":@"terminal",@"reason":@"final-window-source-duration-changed",
                @"pairOccurrence":b[@"pairOccurrence"]?:@{},@"failClosedInFinalWindow":@YES,
                @"expectedOutgoingDurationMs":@(expectedOutgoingMs),@"observedOutgoingDurationMs":@(observedOutgoingMs),
                @"expectedIncomingDurationMs":@(expectedIncomingMs),@"observedIncomingDurationMs":@(observedIncomingMs),
                @"nativeCueAlignmentVerified":@NO};
            SGAutoDJLiveOutgoingEchoCancel(@"final-window-source-duration-changed");
        }else{
            SGAutoDJLiveOutgoingEchoCancel(@"source-duration-changed-replan-required");
            _liveOutgoingEchoBinding=nil;_liveEchoCachedFallbackPlan=nil;
            _liveEchoAnalysisPair=nil;_liveEchoAnalysisAttemptKey=nil;
            _liveEchoAnalysisStatus=@{@"state":@"waiting-for-fresh-native-plan",
                @"reason":@"source-duration-changed-replan-required",
                @"expectedOutgoingDurationMs":@(expectedOutgoingMs),@"observedOutgoingDurationMs":@(observedOutgoingMs),
                @"expectedIncomingDurationMs":@(expectedIncomingMs),@"observedIncomingDurationMs":@(observedIncomingMs),
                @"pairOccurrence":b[@"pairOccurrence"]?:@{},@"nativeCueAlignmentVerified":@NO};
        }
        if(finalWindow)_liveOutgoingEchoBinding=nil;
        return;
    }
    NSString *refreshFailure=nil;
    if(!orderedProofFresh)refreshFailure=[NSString stringWithFormat:@"ordered-next-proof-refresh-required:%@",
        admission[@"reason"]?:@"row-unavailable"];
    else if(!source)refreshFailure=@"source-bounds-refresh-required";
    else if(!metadataComplete||![self eligible:s])refreshFailure=@"playback-snapshot-refresh-required";
    else if(![self modeReady:s])refreshFailure=@"native-mode-proof-refresh-required";
    if(refreshFailure){
        const BOOL finalWindow=[controller[@"finalWindow"]isEqual:@YES]||presentedFinalWindow;
        if(finalWindow){
            NSString *reason=[refreshFailure hasPrefix:@"ordered-next"]?@"final-window-ordered-proof-unavailable":
                ([refreshFailure hasPrefix:@"source-bounds"]?@"final-window-source-proof-unavailable":
                 ([refreshFailure hasPrefix:@"native-mode"]?@"final-window-mode-proof-unavailable":
                  @"final-window-playback-snapshot-unavailable"));
            _liveOutgoingEchoAttemptedOccurrence=[b[@"pairOccurrence"] copy];
            _liveEchoAnalysisStatus=@{@"state":@"terminal",@"reason":reason,
                @"pairOccurrence":b[@"pairOccurrence"]?:@{},@"failClosedInFinalWindow":@YES,
                @"proofRefreshReason":refreshFailure,@"nativeCueAlignmentVerified":@NO};
            SGAutoDJLiveOutgoingEchoCancel(reason);_liveOutgoingEchoBinding=nil;return;
        }
        // Queue, TRACK_V4, and native mode receipts are periodically refreshed.
        // Keep the exact pair armed but dry while one is stale; a fresh current
        // snapshot must re-establish every proof before the wet window opens.
        SGAutoDJLiveOutgoingEchoSetFinalWindow(NO);
        NSMutableDictionary *timing=[clock mutableCopy];timing[@"finalWindow"]=@NO;
        timing[@"scheduleState"]=@"waiting-for-exact-proof-refresh";_liveEchoTimingStatus=[timing copy];
        _liveEchoAnalysisStatus=@{@"state":@"waiting-for-proof-refresh",@"reason":refreshFailure,
            @"pairOccurrence":b[@"pairOccurrence"]?:@{},@"orderedProofFresh":@(orderedProofFresh),
            @"sourceBoundsFresh":@(source!=nil),@"metadataComplete":@(metadataComplete),
            @"eligible":@([self eligible:s]),@"modeReady":@([self modeReady:s]),
            @"sourceDurationToken":source[@"token"]?:NSNull.null,@"nativeCueAlignmentVerified":@NO};
        return;
    }
    if([_liveEchoAnalysisStatus[@"state"]isEqual:@"waiting-for-proof-refresh"]&&
       [_liveEchoAnalysisStatus[@"pairOccurrence"]isEqual:b[@"pairOccurrence"]])
        _liveEchoAnalysisStatus=@{@"state":@"local-echo-substitution-armed",
            @"reason":@"exact-pair-proofs-refreshed",@"pairOccurrence":b[@"pairOccurrence"]?:@{},
            @"nativeCueAlignmentVerified":@NO};
    // The wet local gesture is scheduled on the exact occurrence's presented
    // countdown. Native startA/source duration are retained as candidate
    // evidence only; they are not assumed to share the player-position origin.
    if(![clock[@"valid"]isEqual:@YES]||![clock[@"occurrence"]isEqual:b[@"presentationClockOccurrence"]]){
        NSString *reason=SGText(clock[@"reason"]).length?clock[@"reason"]:@"presentation-clock-invalid";
        _liveOutgoingEchoAttemptedOccurrence=[b[@"pairOccurrence"] copy];
        _liveEchoAnalysisStatus=@{@"state":@"terminal",@"reason":reason,
            @"pairOccurrence":b[@"pairOccurrence"]?:@{},@"renderedTapFrames":controller[@"renderedTapFrames"]?:@0,
            @"nativeCueAlignmentVerified":@NO};
        SGAutoDJLiveOutgoingEchoCancel(reason);
        _liveOutgoingEchoBinding=nil;return;
    }
    if(![clock[@"stable"]isEqual:@YES]){
        NSMutableDictionary *replanning=[clock mutableCopy];
        replanning[@"timingBasis"]=@"exact-occurrence-presented-playback-duration";
        replanning[@"nativeCueAlignmentVerified"]=@NO;replanning[@"finalWindow"]=@NO;
        replanning[@"scheduleState"]=@"replanning-after-presentation-duration-change";
        _liveEchoTimingStatus=[replanning copy];SGAutoDJLiveOutgoingEchoSetFinalWindow(NO);return;
    }
    if(isfinite(position)&&isfinite(duration)&&duration>0&&position>=duration){
        _liveOutgoingEchoAttemptedOccurrence=[b[@"pairOccurrence"] copy];
        _liveEchoAnalysisStatus=@{@"state":@"terminal",@"reason":@"outgoing-source-window-passed",
            @"pairOccurrence":b[@"pairOccurrence"]?:@{},@"renderedTapFrames":controller[@"renderedTapFrames"]?:@0,
            @"nativeCueAlignmentVerified":@NO};
        SGAutoDJLiveOutgoingEchoCancel(@"outgoing-source-window-passed");
        _liveOutgoingEchoBinding=nil;
        return;
    }
    BOOL finalWindow=isfinite(position)&&isfinite(duration)&&duration>0&&
        isfinite(gestureWindow)&&gestureWindow>0&&position>=duration-gestureWindow&&position<duration;
    const double detectorWarmupLead=.500;
    BOOL detectorWarmup=finalWindow||(isfinite(position)&&isfinite(duration)&&duration>0&&
        isfinite(gestureWindow)&&gestureWindow>0&&position>=duration-gestureWindow-detectorWarmupLead&&position<duration);
    NSMutableDictionary *timing=[clock mutableCopy];
    timing[@"timingBasis"]=@"exact-occurrence-presented-playback-duration";
    timing[@"nativeCueAlignmentVerified"]=@NO;timing[@"nativeCueSeconds"]=b[@"outgoingCueStartSeconds"]?:NSNull.null;
    timing[@"nativeCueAfterPresentedEndSeconds"]=@([b[@"outgoingCueStartSeconds"]doubleValue]-duration);
    timing[@"twoBarWindowSeconds"]=@(gestureWindow);timing[@"finalWindow"]=@(finalWindow);
    timing[@"detectorWarmupLeadSeconds"]=@(detectorWarmupLead);timing[@"detectorWarmupWindow"]=@(detectorWarmup);
    timing[@"scheduleState"]=finalWindow?@"armed-within-presented-two-bar-window":@"waiting-for-presented-two-bar-window";
    _liveEchoTimingStatus=[timing copy];
    SGAutoDJLiveOutgoingEchoSetWindows(detectorWarmup,finalWindow);
}

- (BOOL)firstPairScopeMatches:(NSDictionary *)s now:(double)now {
    return !_firstRefreshCleanupDebt&&!_firstRefreshReceipt&&!_firstRefreshUnknown&&
        _currentRecipeRefreshSubmitter&&[_firstRefreshState isEqual:@"preparing-first-A-B"]&&
        _firstPairDeadline>0&&isfinite(now)&&now<_firstPairDeadline&&[_firstRefreshBinding isEqual:SGPair(s)]&&
        [self automaticWanted:s]&&[s[@"enabled"]isEqual:@YES]&&[self eligible:s]&&[self modeReady:s];
}
- (BOOL)firstPairHoldIncomingMode:(NSDictionary *)s now:(double)now {
    NSArray *pair=SGPair(s);
    NSDictionary *parent=SGInheritedParentContextProof(s);
    NSDictionary *manualRow=SGFreshInheritedQueueNextRow(s,now);
#if SG_DRIVER
    BOOL preferDiagnosticInheritedMode=_diagnosticInheritedQueueModeRequested&&
        [s[@"diagnosticInheritedQueueMode"]isEqual:@YES];
#else
    BOOL preferDiagnosticInheritedMode=NO;
#endif
    if(_inheritedManualModeHoldPair&&[_inheritedManualModeHoldPair isEqual:pair]){
        // Publishing A's recipe invalidates GetQueue before the ordered echo arrives.
        // Keep B held through that gap. Refresh admission still requires a new
        // exact row, and the existing first-pair deadline bounds the wait.
        NSDictionary *queueEvidence=SGCurrentRefreshCleanupQueueEvidence(s[@"orderedQueueWitness"],s,now);
        BOOL freshRead=queueEvidence&&now-[queueEvidence[@"receivedAt"]doubleValue]<=1.0;
        if(![parent isEqual:_inheritedManualModeHoldProof]||(freshRead&&!manualRow)){
            _firstPairStageFailed=YES;
            _firstRefreshState=@"first-A-B-fallback";
            _firstRefreshResult=@{@"fallback":@YES,@"reason":@"first-pair-inherited-queue-proof-changed"};
        }
        return YES;
    }
    if(_inheritedManualModeHoldPair&&![_inheritedManualModeHoldPair isEqual:pair]){
        _inheritedManualModeHoldPair=nil;_inheritedManualModeHoldProof=nil;
    }
    if(!preferDiagnosticInheritedMode&&parent&&manualRow&&[self firstPairScopeMatches:s now:now]&&
       ![_modes priorModeForOwnedTrack:SGLeaseTrack(s,YES)]&&
       [_modes readinessForTrack:SGLeaseTrack(s,YES)]!=SGAutoDJModeLeaseReady&&
       [_modes readinessForTrack:SGLeaseTrack(s,YES)]!=SGAutoDJModeLeaseVeto){
        _inheritedManualModeHoldPair=[pair copy];_inheritedManualModeHoldProof=[parent copy];
        _firstPairStaging=YES;return YES;
    }
#if SG_DRIVER
    if(_diagnosticInheritedQueueModeIdentity){
        NSDictionary *identity=SGInheritedQueueModeIdentity(s);
        if(![identity isEqual:_diagnosticInheritedQueueModeIdentity]){
            _diagnosticInheritedQueueModeRequested=_diagnosticInheritedQueueModeAdmitted=_diagnosticInheritedQueueModeBlocked=NO;
            _diagnosticInheritedQueueModeRequestPair=_diagnosticInheritedQueueModePair=nil;
            _diagnosticInheritedQueueModeIdentity=nil;
        }else if(_diagnosticInheritedQueueModeAdmitted||_diagnosticInheritedQueueModeBlocked||
                 (_diagnosticInheritedQueueModeRequested&&!_firstRefreshPending&&!_firstPairModeReleasePending)){
            NSDictionary *row=SGFreshOrderedNextRow(s,now),*map=row[@"metadata"];
            BOOL stillBound=[_diagnosticInheritedQueueModePair isEqual:SGPair(s)]&&
                [s[@"diagnosticInheritedQueueMode"]isEqual:@YES]&&SGInheritedQueueModeContextIsOwned(s)&&
                [row[@"provider"]isEqual:@"queue"]&&
                [row[@"providerPolicy"]isEqual:@"manual-current-pair-experiment"]&&
                [row[@"uri"]isEqual:s[@"nextURI"]]&&[row[@"uid"]isEqual:s[@"nextUID"]]&&
                [row[@"complete"]isEqual:@YES]&&[row[@"canonicalMode"]isEqual:@"absent"]&&
                !map[SGModeKey]&&!map[SGTransactionKey];
            if(_diagnosticInheritedQueueModeAdmitted&&!stillBound){
                _diagnosticInheritedQueueModeAdmitted=NO;_diagnosticInheritedQueueModeBlocked=YES;
                _firstPairStageFailed=YES;_firstRefreshState=@"first-A-B-fallback";
                NSMutableDictionary *result=[_firstRefreshResult mutableCopy]?:[NSMutableDictionary dictionary];
                result[@"inheritedQueueModeExperiment"]=@{@"admitted":@NO,@"reason":@"admitted-pair-or-pref-changed",
                    @"incomingModeWriteSuppressed":@YES,@"incomingModeLeaseReady":@NO};
                _firstRefreshResult=[result copy];
            }
            if(_diagnosticInheritedQueueModeRequested&&!_diagnosticInheritedQueueModeAdmitted&&
               !_diagnosticInheritedQueueModeBlocked){
                _diagnosticInheritedQueueModeBlocked=YES;_diagnosticInheritedQueueModePair=[_diagnosticInheritedQueueModeRequestPair copy];
                _firstPairStageFailed=YES;_firstRefreshState=@"first-A-B-fallback";
            }
            return YES;
        }
    }
#endif
    BOOL samePair=_firstRefreshBinding&&[_firstRefreshBinding isEqual:SGPair(s)];
    if((_firstPairStageFailed||_firstPairStaging||_firstPairModeReleasePending)&&!samePair){
        _firstPairStaging=NO;_firstPairModeReleasePending=NO;_firstPairStageFailed=NO;
    }
    if(_firstPairStageFailed&&samePair)return YES;
    if(!_firstPairStaging&&![self firstPairScopeMatches:s now:now])return NO;
    if(_firstPairStaging&&samePair)return YES;
    if([_modes readinessForTrack:SGLeaseTrack(s,YES)]==SGAutoDJModeLeaseReady){
        NSDictionary *row=SGFreshOrderedNextRow(s,now);
        if(row&&!SGIncomingAlreadyAuto(row,s,now)){
            _firstRefreshState=@"first-A-B-fallback";
            _firstRefreshResult=@{@"fallback":@YES,@"reason":@"incoming-mode-already-authoritative-before-staging"};
            return NO;
        }
    }
    // Reserve this initial pair for the no-mode native recipe path. Missing or
    // stale proof waits only to the existing first-pair deadline; it never races
    // an ordinary B mode SET ahead of the exact ordered witness.
    return YES;
}
- (BOOL)firstPairCanStagePlan:(NSDictionary *)plan snapshot:(NSDictionary *)s now:(double)now {
    if(![self firstPairScopeMatches:s now:now]||_firstPairStageFailed)return NO;
    NSDictionary *row=SGFreshOrderedNextRow(s,now),*map=row[@"metadata"];
    BOOL inheritedManualRow=NO;
    if(!row){row=SGFreshInheritedQueueNextRow(s,now);map=row[@"metadata"];inheritedManualRow=row!=nil;}
    NSDictionary *bounds=SGVerifiedNativeSourceBounds(s,now);
    double start=[plan[@"startAms"]doubleValue]/1000.;
    SGAutoDJModeLeaseReadiness readiness=[_modes readinessForTrack:SGLeaseTrack(s,YES)];
    BOOL absent=[row[@"canonicalMode"]isEqual:@"absent"]&&!map[SGModeKey]&&!map[SGTransactionKey]&&
        readiness!=SGAutoDJModeLeaseReady&&(!inheritedManualRow||![self modeReady:SGLeaseTrack(s,YES)]);
    return row&&(absent||(!inheritedManualRow&&SGIncomingAlreadyAuto(row,s,now)))&&
        bounds&&[plan[@"sourceDurationToken"]isEqual:bounds[@"token"]]&&isfinite(start)&&
        start>=[s[@"position"]doubleValue]+10;
}
- (BOOL)automaticMasks:(NSString **)error {
    NSDictionary *p=[_autoClaims protectionSnapshot];
    return [_modes setRestorationProtectedTracks:p[@"modeTracks"]?:@[] error:error]&&[_recipes setRestorationProtectedTracks:p[@"recipeTracks"]?:@[] error:error];
}
- (BOOL)automaticCommitProposal:(SGAutoDJPairClaimProposal *)proposal error:(NSString **)error {
    if(!proposal)return NO;
    NSDictionary *p=proposal.protectionSnapshot;
    BOOL good=[_modes setRestorationProtectedTracks:p[@"modeTracks"] error:error]&&[_recipes setRestorationProtectedTracks:p[@"recipeTracks"] error:error]&&[_autoClaims commitProposal:proposal error:error];
    if(!good){NSString *rollback=nil;if(![self automaticMasks:&rollback]){_autoFault=YES;if(error)*error=rollback?:@"Lease protection rollback unavailable";}}
    return good;
}
- (NSDictionary *)automaticTrack:(NSArray *)identity snapshot:(NSDictionary *)s {
    return @{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],@"uri":identity[0],@"uid":identity[1]};
}
- (void)automaticRecordQueue:(NSDictionary *)q snapshot:(NSDictionary *)s now:(double)now {
    _autoQueue=q;_autoQueueScope=[self futureNativeBinding:s];_autoQueueAt=now;
    _futureSourceQueue=q;
    NSDictionary *parent=SGInheritedParentContextProof(s);
    if(parent&&[q[@"currentProvider"]isEqual:@"context"]&&
       [q[@"currentURI"]isEqual:s[@"uri"]]&&[q[@"currentUID"]isEqual:s[@"uid"]]){
        NSDictionary *admission=SGAutoDJOrderedEntryPreviewAdmission(q,s,now);
        NSArray *pair=SGPair(s);
        if([admission[@"allowed"]isEqual:@YES]&&[admission[@"providerPolicy"]isEqual:@"manual-queue-preview"]&&
           (!_futureManualPriorPair||![_futureManualPriorPair isEqual:pair])){
            _futureManualPriorPair=[pair copy];_futureManualPriorQueueWitness=[q copy];
            _futureManualPriorSnapshot=[s copy];_futureManualPriorAdmission=[admission copy];
            _futureManualPriorAdmissionAt=now;_futureManualPriorGeneration=@(_generation);
            _futureManualLastOutgoingSnapshot=nil;_futureManualPromotionSnapshot=nil;
            _futureManualLastOutgoingAt=0;_futureManualPromotionAt=0;_futureManualRecipeEcho=nil;
            _futureManualCurrentProof=nil;_futureManualRecipeIdentity=nil;_futureManualRecipeProof=[parent copy];
        }
    }
}
- (NSArray *)automaticRecords:(NSDictionary *)s now:(double)now {
    // Future/retired SPT projections may lag a clean native publication. Only
    // fresh ordered native full records may override those protected keys. The
    // real current record retains its independent source-consumption semantics.
    NSMutableArray *all=[NSMutableArray array];NSMutableDictionary *known=[NSMutableDictionary dictionary];
    BOOL fresh=_autoActive&&_autoQueue&&now>=_autoQueueAt&&now-_autoQueueAt<=1&&[_autoQueueScope isEqual:[self futureNativeBinding:s]];
    if(fresh){NSArray*prefix=[self futureLeaseRecords:_autoQueue snapshot:s];if(!prefix)return @[(id)NSNull.null];for(NSDictionary*t in prefix){[all addObject:t];known[t[@"uid"]]=t[@"uri"];}}
    NSMutableSet *protected=[NSMutableSet set];NSDictionary*masks=[_autoClaims protectionSnapshot];
    for(NSDictionary*t in masks[@"modeTracks"])[protected addObject:t[@"uid"]];for(NSDictionary*t in masks[@"recipeTracks"])[protected addObject:t[@"uid"]];
    for(NSDictionary*t in s[@"futureIdentities"])[protected addObject:t[@"uid"]];
    for(id raw in SGLeaseRecords(s)){
        if(![raw isKindOfClass:NSDictionary.class])return @[(id)NSNull.null];
        NSString*uid=raw[@"uid"],*uri=raw[@"uri"];if(known[uid]){if(![known[uid]isEqual:uri])return @[(id)NSNull.null];continue;}
        BOOL current=[uid isEqual:s[@"uid"]]&&[uri isEqual:s[@"uri"]];
        if(!current&&[protected containsObject:uid])continue;
        if(all.count==256)return @[(id)NSNull.null];[all addObject:raw];known[uid]=uri;
    }
    return [all copy];
}
- (void)automaticStopForControl:(NSString *)reason {
    if(!_autoActive)return;
    if(_firstRefreshPending)[self markFirstRefreshUnknownAt:_clock() reason:@"automatic-control-stopped-after-refresh-admission"];
    if(_autoDraining)return;
    _autoCancelling=YES;[_futurePair stop];[self futureCancelTokens];[self cancelWork];_autoCancelling=NO;
    [_autoClaims stopForMasterOff];NSString *error=nil;
    _autoFault=![self automaticMasks:&error];
    // Claims may outlive their lease scope. Only the registries can identify
    // writes still owned after cancellation, including unknown write outcomes.
    NSArray *mode=[_modes ownedTrackIdentities],*recipe=[_recipes ownedTrackIdentities];
    _autoDrainDebt=@{@"modeTracks":mode,@"recipeTracks":recipe};
    BOOL modeReady=[_modes requestRestorationForTracks:mode error:&error];
    NSString *modeError=error;
    BOOL recipeReady=[_recipes requestRestorationForTracks:recipe error:&error];
    if(!modeReady||!recipeReady){_autoFault=YES;reason=modeError?:error?:reason;}
    NSNumber *revision=[_autoClaims status][@"revision"];NSMutableArray*targets=[NSMutableArray array];
    for(NSDictionary*t in recipe)[targets addObject:@{@"track":t,@"leaseKind":@"recipe",@"revision":revision}];
    for(NSDictionary*t in mode)[targets addObject:@{@"track":t,@"leaseKind":@"mode",@"revision":revision}];
    _autoOrphans=targets;_autoDraining=YES;_autoPending=NO;_futureExclusive=YES;_futureCleaning=YES;_autoRetryAt=0;_futurePollAt=0;
    _autoCandidateID=nil;_autoQueue=nil;_autoCurrent=nil;_autoDetail=reason?:@"Automatic work cancelled; native metadata cleanup remains owned";
}
- (NSArray *)automaticCleanupKey:(NSDictionary *)target {
    NSDictionary *track=target[@"track"];
    if(![track isKindOfClass:NSDictionary.class])return nil;
    for(NSString *field in @[@"sessionID",@"contextURI",@"uri",@"uid"])if(![track[field] isKindOfClass:NSString.class])return nil;
    return @[track[@"sessionID"],track[@"contextURI"],track[@"uri"],track[@"uid"],target[@"leaseKind"]?:@""];
}
- (BOOL)automaticCleanupTargetIsAtOrBehindHead:(NSDictionary *)target snapshot:(NSDictionary *)s {
    NSDictionary *track=target[@"track"];
    if(![track[@"sessionID"]isEqual:s[@"sessionID"]]||![track[@"contextURI"]isEqual:s[@"contextURI"]]||
       ![_autoQueue[@"currentURI"]isEqual:s[@"uri"]]||![_autoQueue[@"currentUID"]isEqual:s[@"uid"]])return NO;
    NSString *uid=track[@"uid"],*uri=track[@"uri"];
    for(NSDictionary *row in _autoQueue[@"nextTracks"])
        if([row[@"uid"]isEqual:uid])return NO;
    if([uid isEqual:s[@"uid"]])return [uri isEqual:s[@"uri"]];
    for(NSDictionary *row in _autoQueue[@"previousTracks"])
        if([row[@"uid"]isEqual:uid])return [row[@"uri"]isEqual:uri];
    // GetQueue can drop older history rows. Keep the earlier proof scoped to
    // this occurrence, and check every fresh NEXT read for reappearance.
    return [target[@"seenAtOrBehindHead"]isEqual:@YES];
}
- (void)automaticFailCandidate:(NSString *)reason {
    if(!_autoActive)return;
    _autoCancelling=YES;[_futurePair stop];[self futureCancelTokens];[self cancelWork];_autoCancelling=NO;
    if(_autoCandidateID){NSDictionary *released=[_autoClaims releaseFuturePairID:_autoCandidateID error:NULL];if(released){
        NSMutableArray *targets=[_autoOrphans mutableCopy]?:[NSMutableArray array];
        NSMutableSet *seen=[NSMutableSet set];
        for(NSDictionary *target in targets)[seen addObject:[self automaticCleanupKey:target]];
        for(NSString *kind in @[@"recipe",@"mode"]){
            for(NSDictionary *track in released[[kind stringByAppendingString:@"Targets"]]){
                NSDictionary *target=@{@"track":track,@"leaseKind":kind,@"revision":released[@"revision"]};
                NSArray *key=[self automaticCleanupKey:target];
                if(![seen containsObject:key]){[targets addObject:target];[seen addObject:key];}
            }
        }
        _autoOrphans=[targets copy];
        NSString *error=nil;if(![self automaticMasks:&error])_autoFault=YES;
    }}
    _autoCandidateID=nil;_autoPending=NO;_futureExclusive=NO;_futureCleaning=NO;_autoQueue=nil;_autoDetail=reason?:@"Future candidate failed";_autoRetryAt=_clock()+10;
}
// Re-score the actual A/B menu away from the main thread. A changed preference
// can supersede a pending ranking but never a write already sent to the player.
- (void)replanReadyPair:(NSDictionary *)ready style:(NSString *)style
    stillReady:(BOOL (^)(void))stillReady report:(void (^)(NSString *, NSString *))reply {
    // Only a cue which we actually submit can produce a new recipe receipt.
    void (^report)(NSString *)=^(NSString *message){ reply(message,nil); };
    NSUInteger serial=++_styleSerial;
    NSDictionary *s=_snapshot();
    if (!stillReady() || !SGDJCanReplaceCurrent(ready,s,0)) { report(@"next transition"); return; }
    double pos=[s[@"position"] doubleValue];
    double remaining=[ready[@"durationMs"] doubleValue]/1000./MAX(.01,[ready[@"nativeRateA"] doubleValue]);
    double beat=SGDJAccentPeriod(ready);
    BOOL tailEdit=[s[@"currentPairOnly"] boolValue] && SGDJTailEdit(ready,style);
    if (!tailEdit && [style isEqual:@"Long Blend"] && SGDJAlreadyLongBlend(ready)) {
        report(@"current · long blend ready"); return;
    }
    if (!tailEdit && SGDJFitsAccent(SGDJKind(style),beat,remaining)) {
        report(SGDJTimedManual(SGDJKind(style),beat,remaining) ? @"current · timed effect (no beat grid)" : @"current · live effect selected");
        return;
    }
    if (!tailEdit && SGDJPlayableArrangement(ready,@{@"style":style}) &&
        ([ready[@"transitionStyle"] isEqual:style] || ![style isEqual:@"Extended Mashup"]) &&
        (![style isEqual:@"Vocal Handoff"] ||
         ([ready[@"transitionStyle"] isEqual:style] && [ready[@"dj"][@"vocalRelay"] boolValue]))) {
        report(@"current · live stereo arrangement");
        return;
    }
    NSDictionary *occurrence=SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"]);
    NSData *menu=[_styleOccurrence isEqual:occurrence] ? _styleMenu : nil;
    BOOL fromPlayer=[ready[@"playerMenu"] boolValue];
    if (fromPlayer) {
        @synchronized(NSProcessInfo.class) {
            NSDictionary *m=nativeMenuSelectedOccurrence;
            menu=[m[@"identity"] isEqual:nativeMenuIdentity(s)] && [m[@"sessionID"] isEqual:s[@"sessionID"]] &&
                [m[@"contextURI"] isEqual:s[@"contextURI"]] && [m[@"revision"] isEqual:s[@"controlRevision"]] &&
                [m[@"plan"][@"recipeSHA256"] isEqual:ready[@"recipeIdentity"]] ? m[@"plan"][@"styleMenu"] : nil;
        }
    }
    double a=0,b=0;
    if (!menu.length || !SGPlanDurations(s,_clock(),&a,&b)) {
        report(@"current menu unavailable · this song only"); return;
    }
    if (_pending || _restoring || _restoreNeeded || _autoActive || _autoDraining || _futureExclusive ||
        _modeOperation || _recipeCleanupOperation || _metadataToken || _firstRefreshPending ||
        _liveOutgoingEchoBinding || ![self eligible:s] || ![self modeReady:s]) {
        report(@"player busy · this song only"); return;
    }
    BOOL native=[_autoplayNativeReceipt[@"state"] isEqual:@"applied"] &&
        [_autoplayNativeReceipt[@"occurrence"] isEqual:occurrence] &&
        [_autoplayNativeReceipt[@"recipeSHA256"] isEqual:ready[@"recipeIdentity"]];
    BOOL owned=_ownedRecipe && [_plan[@"recipe"] isEqual:_ownedRecipe] &&
        [_ownedOccurrence isEqual:SGOccurrence(s)] && _ownedObserved && _acknowledged && _observed;
    if (!native && !owned && !fromPlayer) { report(@"player controls this transition"); return; }
    double lead=(native || fromPlayer) ? 12. : 18.;
    if (!SGDJCanReplaceCurrent(ready,s,lead)) { report(@"too close to cue · this song only"); return; }
    double shown=[s[@"duration"] doubleValue], bound=shown>0 ? MIN(shown,a) : a;
    BOOL preferLong=SGAutoDJPrefersLongOverlap();
    BOOL canArrange=[s[@"currentPairOnly"] boolValue] && !fromPlayer && shown>0;
    NSDictionary *promotion=canArrange ? SGActivePromotionEnvelope(s,_clock(),a,b) : nil;
    double sourceLimit=SGDJBoundSourceWindow(_renderSourceWindow,SGOccurrence(s),a,SGPerformanceLimit(promotion,a,bound));
    double earlierSeconds=native && canArrange ? SGDJSourceClockProjection(&_sourceClock,s,a) : 0.;
    if (earlierSeconds && !SGHasExactAutoplayRecommendationPair(s,_clock())) earlierSeconds=0.;
    report(@"checking current pair");
    __weak typeof(self) weak=self;
    SGRankMusicalEvidence(^dispatch_block_t {
        NSDictionary *choice=canArrange ? SGAutoDJPerformancePlanForSourceClock(menu,s[@"uri"],s[@"nextURI"],
            a,b,sourceLimit,pos,preferLong,promotion[@"preparedEntryMs"],earlierSeconds) : nil;
        if (![choice[@"matchedPreference"] isEqual:style])
            choice=SGAutoDJSpotifyMenuPlan(menu,s[@"uri"],s[@"nextURI"],bound,b,pos,preferLong);
        if (!choice && [s[@"manualPairOnly"] boolValue])
            choice=SGAutoDJQueuedMenuPlan(menu,s[@"uri"],s[@"nextURI"],bound,b,pos);
        return [^{
            typeof(self) self=weak;
            if (!self || serial!=self->_styleSerial || ![style isEqual:SGDJProfile()[@"style"]]) return;
            if (!stillReady()) { report(@"transition changed"); return; }
            if (![choice[@"matchedPreference"] isEqual:style]) { report(@"no compatible cue · current mix kept"); return; }
            if (tailEdit && !SGDJTailEditMatches(ready,style,choice)) { report(@"phrase changed · current mix kept"); return; }
            if ([choice[@"recipeSHA256"] isEqual:ready[@"recipeIdentity"]]) { report(@"current cue already fits"); return; }
            NSDictionary *fresh=self->_snapshot();
            double aa=0,bb=0;
            if (self->_pending || self->_restoring || self->_restoreNeeded || self->_autoActive || self->_autoDraining ||
                self->_futureExclusive || self->_modeOperation || self->_recipeCleanupOperation || self->_metadataToken ||
                self->_firstRefreshPending || self->_liveOutgoingEchoBinding ||
                !SGDJCanReplaceCurrent(ready,fresh,lead) || ![self eligible:fresh] || ![self modeReady:fresh] ||
                !SGPlanDurations(fresh,self->_clock(),&aa,&bb) || fabs(a-aa)>.001 || fabs(b-bb)>.001 ||
                fabs(shown-[fresh[@"duration"] doubleValue])>.25 ||
                [choice[@"startAms"] doubleValue]/1000.-[fresh[@"position"] doubleValue]<=lead ||
                ![[self playerMixReadyPair][@"recipeIdentity"] isEqual:ready[@"recipeIdentity"]]) {
                report(@"current cue locked · this song only"); return;
            }
            NSMutableDictionary *updated=[choice mutableCopy];
            updated[@"pairOccurrence"]=occurrence;
            updated[@"presentationDurationSeconds"]=@(shown);
            if (promotion && [choice[@"nativeRecipeTimingPolicy"] hasPrefix:@"phrase-"])
                updated[@"activePromotionEnvelope"]=promotion;
            updated[@"outgoingSourceSeconds"]=@(aa);updated[@"incomingSourceSeconds"]=@(bb);
            if (SGNeedsPairBounds(fresh)) {
                NSDictionary *proof=SGVerifiedNativeSourceBounds(fresh,self->_clock());
                if (!proof[@"token"]) { report(@"timing unavailable"); return; }
                updated[@"sourceDurationToken"]=proof[@"token"];
                updated[@"sourceDurationProof"]=proof[@"proof"];
            }
            if (native || fromPlayer || [fresh[@"manualPairOnly"] boolValue]) updated[@"requiresRecommendationQueueProof"]=@YES;
            if ([fresh[@"manualPairOnly"] boolValue]) updated[@"manualPairBound"]=@YES;
            if (native || fromPlayer) {
                NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(fresh[@"orderedQueueWitness"],fresh,self->_clock());
                if (!self->_autoplayRecipeSubmitter || !SGRecommendationPublicationAdmitted(admission) ||
                    !SGNativeRecommendationContextReady(fresh) ||
                    ![SGFreshOrderedNextRow(fresh,self->_clock())[@"provider"] isEqual:@"autoplay"]) {
                    report(@"queue changed · current mix kept"); return;
                }
                // A menu response can be consumed only once. Use the normal
                // verified publisher when available, never replay its callback.
                if (native) updated[@"replaceStyleReceipt"]=ready[@"recipeIdentity"];
                else if (self->_suppressedPair || self->_ownedRecipe) {
                    report(@"player controls this transition"); return;
                }
            }
            if (![SGPair(fresh) isEqual:self->_pair] && !fromPlayer) {
                report(@"pair changed · this song only"); return;
            }
            NSString *expected=SGText(updated[@"recipeSHA256"]);
            if (!expected.length) { report(@"missing cue identity"); return; }
            self->_deadline=self->_clock()+8; self->_pending=YES;
            reply(@"submitting new cue",expected);
            [self publish:[updated copy] pair:SGPair(fresh) generation:self->_generation];
        } copy];
    },nil);
}

- (void)replanFuturePairForStyleChange {
    // The middle track can still carry the playing pair's lease.
    if (!_autoActive || _autoDraining || _autoFault || _futureCleaning || !_futureExclusive || !_futurePair) return;
    [self automaticFailCandidate:@"Transition style changed"];
    _autoRetryAt = 0;
}
- (BOOL)submitNaturalSourceEndProofIfIdle:(NSDictionary *)s now:(double)now allowDrainOwnedExclusive:(BOOL)allowDrainOwnedExclusive {
    BOOL drainOwnedExclusive=allowDrainOwnedExclusive&&_autoDraining&&_futureCleaning;
    if(!_firstRefreshCleanupDebt||_firstRefreshCleanupUnknown||_firstRefreshUnknown||_firstRefreshCleanupPending||
       _pending||_restoring||_lifetime||_autoPending||_futureAction||_futureCleanupAck||_metadataToken||
       _modeOperation||_recipeCleanupOperation||_currentRestoreRecipeToken||
       (!drainOwnedExclusive&&(_futureExclusive||_autoOrphans.count))||
       (drainOwnedExclusive&&(!_futureExclusive||!_autoDraining||!_futureCleaning))||
       !_currentRecipeRefreshSubmitter)return NO;
    NSString *cleanupError=nil;NSDictionary *candidate=[self currentRecipeRefreshRestorationCandidateWithError:&cleanupError];
    if(![candidate[@"sourceEndProofOnly"]isEqual:@YES])return NO;
    NSDictionary *immutable=[candidate copy];NSUInteger token=++_firstRefreshGeneration;
    _firstRefreshCleanupAttemptEvidence=[immutable[@"cleanupAttemptEvidence"]copy];
    _firstRefreshCleanupPending=YES;_firstRefreshCleanupBlockedReason=nil;_firstRefreshState=@"native-refresh-cleanup-pending";
    __weak typeof(self) weak=self;
    _currentRecipeRefreshSubmitter(immutable,^(NSDictionary *result){dispatch_async(dispatch_get_main_queue(),^{
        typeof(self) self=weak;if(!self||token!=self->_firstRefreshGeneration)return;
        [self completeFirstRefreshCleanup:result candidate:immutable];[self tick];
    });});
    return YES;
}
// Track-context recommendations use the renderer's bound current-pair
// handoff. The catalogue lookahead writes cannot prepare that same native
// provider queue and must not take its transport on the next promotion.
- (BOOL)nativeAutoplayOwnsCurrentPlanning:(NSDictionary *)s now:(double)now {
    if(!_autoplayRecipeSubmitter||!SGNativeRecommendationContextReady(s))return NO;
    NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(s[@"orderedQueueWitness"],s,now);
    if([admission[@"allowed"]isEqual:@YES])
        return SGRecommendationPublicationAdmitted(admission);
    NSDictionary *previous=_autoplayNativeReceipt[@"occurrence"];
    return [previous[@"sessionID"]isEqual:s[@"sessionID"]]&&[previous[@"contextURI"]isEqual:s[@"contextURI"]]&&
        [previous[@"controlRevision"]isEqual:s[@"controlRevision"]];
}
- (void)scheduleLiveEchoReadRetryForPair:(NSArray *)pair occurrence:(NSDictionary *)occurrence
    failureCheck:(NSDictionary *)failureCheck {
    if(!pair.count||!occurrence.count||![_liveEchoAnalysisPair isEqual:pair])return;
    if(![_liveEchoAnalysisRetryPair isEqual:pair]){_liveEchoAnalysisRetryPair=[pair copy];_liveEchoAnalysisRetryCount=0;}
    if(_liveEchoAnalysisRetryCount>=2)return;
    ++_liveEchoAnalysisRetryCount;_liveEchoAnalysisRetryAfter=_clock()+1.0;
    const NSUInteger retryNumber=_liveEchoAnalysisRetryCount;
    _liveEchoAnalysisStatus=@{ @"state":@"retry-scheduled",@"reason":@"read-only-inputs-revalidated-after-refresh",
        @"pairOccurrence":occurrence,@"retryCount":@(retryNumber),@"retryDelaySeconds":@1.0,
        @"triggeringBindingFailure":failureCheck?:@{} };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.0*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        if(![self->_liveEchoAnalysisRetryPair isEqual:pair]||self->_liveEchoAnalysisRetryCount!=retryNumber||
           self->_liveEchoAnalysisPending||!isfinite(self->_clock())||self->_clock()<self->_liveEchoAnalysisRetryAfter)return;
        NSDictionary *fresh=self->_snapshot();double now=self->_clock();
        NSDictionary *bounds=SGVerifiedNativeSourceBounds(fresh,now);
        NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(fresh[@"orderedQueueWitness"],fresh,now);
        if(![SGPlanOccurrence(fresh,fresh[@"uri"],fresh[@"uid"],fresh[@"nextURI"],fresh[@"nextUID"])isEqual:occurrence]||
           !bounds||![admission[@"allowed"]isEqual:@YES]||
           ![admission[@"providerPolicy"]isEqual:@"same-provider-autoplay-prefix-v1"]){
            self->_liveEchoAnalysisRetryAfter=0;
            self->_liveEchoAnalysisStatus=@{ @"state":@"retry-not-admitted",@"reason":@"exact-occurrence-or-ordered-next-not-revalidated",
                @"pairOccurrence":occurrence,@"retryCount":@(retryNumber) };return;
        }
        self->_liveEchoAnalysisRetryAfter=0;
        // Permit one fresh Fetch + planner transaction. The next transaction
        // captures this new exact TRACK_V4 token and source millisecond pair.
        self->_liveEchoAnalysisPair=nil;self->_liveEchoAnalysisAttemptKey=nil;
        self->_liveEchoAnalysisSourceToken=nil;self->_liveEchoAnalysisQueueRevision=nil;
        [self startNativeAutoplayFallbackAnalysis:fresh now:now];
    });
}
- (void)startNativeAutoplayFallbackAnalysis:(NSDictionary *)s now:(double)now {
    // Spotify's track-context autoplay path bypasses the ordinary planner. This
    // bounded read-only probe gives only the no-DJ-candidate case the existing
    // local echo fallback; it never publishes or changes Spotify queue metadata.
    if(!_autoplayRecipeSubmitter||_liveOutgoingEchoBinding||_liveEchoAnalysisPending||
       ![self automaticWanted:s]||![s[@"enabled"]isEqual:@YES]||![self eligible:s]||![self modeReady:s]||
       !SGNativeRecommendationContextReady(s)||
       ![s[@"localOutput"]isEqual:@YES]||![s[@"playing"]isEqual:@YES]||![s[@"paused"]isEqual:@NO]||
       ![s[@"loading"]isEqual:@NO]||!isfinite([s[@"speed"]doubleValue])||fabs([s[@"speed"]doubleValue]-1.0)>=.001||
       !_transport||SGPlayerMusicOutput()==NULL)return;
    if(_liveEchoAnalysisRetryPair&&[_liveEchoAnalysisRetryPair isEqual:SGLiveEchoReadPairKey(s)]&&
       isfinite(_liveEchoAnalysisRetryAfter)&&now<_liveEchoAnalysisRetryAfter)return;
    NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(s[@"orderedQueueWitness"],s,now);
    NSDictionary *bounds=SGVerifiedNativeSourceBounds(s,now);
    if(![admission[@"allowed"]isEqual:@YES]||
       ![admission[@"providerPolicy"]isEqual:@"same-provider-autoplay-prefix-v1"]||!bounds)return;
    NSArray *pair=SGLiveEchoReadPairKey(s);NSString *token=[bounds[@"token"]copy],*revision=[s[@"orderedQueueWitness"][@"queueRevision"]copy];
    if(!token.length||!revision.length)return;
    const double outgoing=[bounds[@"outgoingSeconds"]doubleValue],incoming=[bounds[@"incomingSeconds"]doubleValue];
    NSDictionary *currentOccurrence=SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"]);
    NSDictionary *priorStatus=[_liveEchoAnalysisStatus isKindOfClass:NSDictionary.class]?_liveEchoAnalysisStatus:@{};
    NSString *priorState=SGText(priorStatus[@"state"]);
    // A positive read-only result yields the slot to the ordinary native writer.
    // Only local DSP scheduling requires a continuous presentation clock. A
    // transient clock reset must not turn a completed native lookup into a
    // pending read that the exact-pair deduplicator can never issue again.
    if([priorState isEqual:@"native-candidate-preserved"]&&
       [priorStatus[@"pairOccurrence"]isEqual:currentOccurrence]&&
       [_liveEchoAnalysisPair isEqual:pair]&&
       fabs(outgoing-_liveEchoAnalysisOutgoingSeconds)<=.0005&&
       fabs(incoming-_liveEchoAnalysisIncomingSeconds)<=.0005)return;
    BOOL continuation=[priorStatus[@"pairOccurrence"]isEqual:currentOccurrence]&&
        ([priorState isEqual:@"waiting-for-presentation-clock"]||[priorState isEqual:@"waiting-for-native-read-slot"]);
    NSMutableArray<NSString *> *readSlotBlockers=[NSMutableArray array];
    if(_pending)[readSlotBlockers addObject:@"pending"];
    if(_lifetime)[readSlotBlockers addObject:@"lifetime"];
    if(_restoring)[readSlotBlockers addObject:@"restoring"];
    if(_ownedRecipe)[readSlotBlockers addObject:@"ownedRecipe"];
    if(_metadataToken)[readSlotBlockers addObject:@"metadataToken"];
    if(_modeOperation)[readSlotBlockers addObject:@"modeOperation"];
    if(_recipeCleanupOperation)[readSlotBlockers addObject:@"recipeCleanupOperation"];
    if(_firstRefreshCleanupDebt)[readSlotBlockers addObject:@"firstRefreshCleanupDebt"];
    if(_queueChangePending)[readSlotBlockers addObject:@"queueChangePending"];
    if(_autoPending)[readSlotBlockers addObject:@"autoPending"];
    if(_futureAction)[readSlotBlockers addObject:@"futureAction"];
    if(_futureExclusive)[readSlotBlockers addObject:@"futureExclusive"];
    if(_futureCleaning)[readSlotBlockers addObject:@"futureCleaning"];
    if(_futureCleanupAck)[readSlotBlockers addObject:@"futureCleanupAck"];
    if(_autoDraining)[readSlotBlockers addObject:@"autoDraining"];
    if(_autoFault)[readSlotBlockers addObject:@"autoFault"];
    BOOL readSlotBusy=readSlotBlockers.count>0;
    if(readSlotBusy){
        if(continuation){NSMutableDictionary *held=[priorStatus mutableCopy];
            held[@"state"]=@"waiting-for-native-read-slot";
            held[@"reason"]=_pending?@"native-operation-pending":(_lifetime?@"native-transport-lifetime-active":
                (_queueChangePending?@"queue-change-pending":@"runtime-read-slot-busy"));
            held[@"readSlotBlockers"]=[readSlotBlockers copy];
            held[@"outgoingDurationMs"]=@(SGLiveEchoSourceDurationMilliseconds(bounds[@"outgoingSeconds"]));
            held[@"incomingDurationMs"]=@(SGLiveEchoSourceDurationMilliseconds(bounds[@"incomingSeconds"]));
            _liveEchoAnalysisStatus=[held copy];
        }
        return;
    }
    if(![_liveEchoTimingStatus[@"valid"]isEqual:@YES]||![_liveEchoTimingStatus[@"stable"]isEqual:@YES]){
        _liveEchoAnalysisStatus=@{ @"state":@"waiting-for-presentation-clock",
            @"reason":_liveEchoTimingStatus[@"reason"]?:@"presentation-clock-not-observed",
            @"pairOccurrence":SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"]),
            @"outgoingDurationMs":@(SGLiveEchoSourceDurationMilliseconds(bounds[@"outgoingSeconds"])),
            @"incomingDurationMs":@(SGLiveEchoSourceDurationMilliseconds(bounds[@"incomingSeconds"])),
            @"presentationClock":_liveEchoTimingStatus?:@{},@"nativeCueAlignmentVerified":@NO };
        return;
    }
    if(_liveEchoCachedFallbackPlan&&[_liveEchoCachedPairKey isEqual:pair]&&isfinite(_liveEchoCachedExpiresAt)&&
       now<_liveEchoCachedExpiresAt&&fabs(outgoing-_liveEchoCachedOutgoingSeconds)<=.0005&&
       fabs(incoming-_liveEchoCachedIncomingSeconds)<=.0005){
        NSMutableDictionary *cached=[_liveEchoCachedFallbackPlan mutableCopy];
        cached[@"sourceDurationToken"]=token;cached[@"sourceDurationProof"]=bounds[@"proof"];
        cached[@"outgoingSourceSeconds"]=@(outgoing);cached[@"incomingSourceSeconds"]=@(incoming);
        cached[@"pairOccurrence"]=SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"]);
        [self stageLiveOutgoingEchoForPlan:[cached copy] analyzedSnapshot:s];
        NSDictionary *currentOccurrence=SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"]);
        NSString *echoState=SGText(_liveEchoAnalysisStatus[@"state"]);
        BOOL preserveSpecificStatus=[_liveEchoAnalysisStatus[@"pairOccurrence"]isEqual:currentOccurrence]&&
            ([echoState isEqual:@"terminal"]||[echoState isEqual:@"completed"]||[echoState hasPrefix:@"waiting-for-"]);
        if(!_liveEchoPendingPresentationPlan&&!_liveOutgoingEchoBinding&&!preserveSpecificStatus)
            _liveEchoAnalysisStatus=@{@"state":@"cached-fallback-not-armed",@"reason":@"exact-pair-plan-revalidated-without-native-reread",
                @"pairOccurrence":currentOccurrence,
                @"nativeCueAlignmentVerified":@NO,@"timingBasis":@"exact-occurrence-presented-playback-duration"};
        return;
    }
    BOOL sameAttempt=[_liveEchoAnalysisPair isEqual:pair]&&isfinite(outgoing)&&isfinite(incoming)&&
        fabs(outgoing-_liveEchoAnalysisOutgoingSeconds)<=.0005&&
        fabs(incoming-_liveEchoAnalysisIncomingSeconds)<=.0005;
    if(sameAttempt)return;
    NSString *attempt=[NSString stringWithFormat:@"%@|%@|%.3f|%.3f",pair,revision,outgoing,incoming];
    NSString *error=nil;NSData *fetch=SGAutoDJMixabilityFetchRequest(@[s[@"uri"],s[@"nextURI"]],&error);
    if(!fetch)return;
    _liveEchoAnalysisAttemptKey=attempt;_liveEchoAnalysisPair=pair;
    _liveEchoAnalysisSourceToken=token;_liveEchoAnalysisQueueRevision=revision;
    _liveEchoAnalysisOutgoingSeconds=outgoing;_liveEchoAnalysisIncomingSeconds=incoming;_liveEchoAnalysisDeadline=now+8;
    _liveEchoAnalysisPending=YES;NSUInteger generation=++_liveEchoAnalysisGeneration;
    NSDictionary *identity=[SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"])copy];
    _liveEchoAnalysisStatus=@{@"state":@"mixability-pending",@"pairOccurrence":identity,@"sourceToken":token};
    __weak typeof(self)weak=self;NSArray *uris=@[s[@"uri"],s[@"nextURI"]];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(8*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        typeof(self)owner=weak;
        if(owner&&generation==owner->_liveEchoAnalysisGeneration&&owner->_liveEchoAnalysisPending)
            [owner cancelLiveEchoAnalysis:@"native-analysis-timeout"];
    });
    id<SGAutoDJNativeLifetime> life=[_transport callSingle:@"spotify.mdata_esperanto.proto.MetadataService" method:@"Fetch" payload:fetch onResponse:^(NSData *data){
        NSData *stable=[data isKindOfClass:NSData.class]&&data.length<=65536?[data copy]:nil;
        dispatch_async(dispatch_get_main_queue(),^{typeof(self)self=weak;
            if(!self||generation!=self->_liveEchoAnalysisGeneration||!self->_liveEchoAnalysisPending)return;
            if(self->_clock()>=self->_liveEchoAnalysisDeadline){[self cancelLiveEchoAnalysis:@"native-analysis-timeout"];return;}
            self->_liveEchoAnalysisLifetime=nil;NSDictionary *fresh=self->_snapshot();double received=self->_clock();
            NSDictionary *bindingCheck=SGLiveEchoReadOnlyBindingCheck(fresh,pair,identity,outgoing,incoming,token,received);
            BOOL bound=[self eligible:fresh]&&[self modeReady:fresh]&&[bindingCheck[@"valid"]isEqual:@YES];
            NSString *why=nil;SGAutoDJMixabilityReadiness readiness=stable?SGAutoDJMixabilityFetchReadiness(stable,uris,&why):SGAutoDJMixabilityMalformed;
            if(!bound||readiness!=SGAutoDJMixabilityReady){
                SGRecordMixEvent(s,@"analysis",@"metadata-read-rejected",!bound?(bindingCheck[@"reason"]?:@"read-only-binding-failed"):(why?:@"mixability-unavailable"),nil);
                self->_liveEchoAnalysisPending=NO;
                if(!bound){self->_liveEchoAnalysisStatus=@{@"state":@"rejected",@"reason":bindingCheck[@"reason"]?:@"read-only-binding-failed",
                    @"pairOccurrence":identity,@"bindingCheck":bindingCheck};
                    if([bindingCheck[@"reason"]isEqual:@"fresh-source-bounds-unavailable-or-unbound"]||
                       [bindingCheck[@"reason"]isEqual:@"source-duration-milliseconds-changed"]||
                       [bindingCheck[@"reason"]isEqual:@"ordered-next-proof-changed"])
                        [self scheduleLiveEchoReadRetryForPair:pair occurrence:identity failureCheck:bindingCheck];
                }else {
                    self->_liveEchoAnalysisStatus=@{@"state":@"rejected",@"reason":why?:@"mixability-unavailable",@"pairOccurrence":identity};
                    if(!stable)[self scheduleLiveEchoReadRetryForPair:pair occurrence:identity failureCheck:self->_liveEchoAnalysisStatus];
                }
                return;
            }
            NSString *requestError=nil;NSData *request=SGAutoDJComputedTransitionsRequest(fresh[@"uri"],fresh[@"nextURI"],1,1,&requestError);
            if(!request){self->_liveEchoAnalysisPending=NO;self->_liveEchoAnalysisStatus=@{@"state":@"rejected",@"reason":requestError?:@"native-request-unavailable",@"pairOccurrence":identity};return;}
            self->_liveEchoAnalysisStatus=@{@"state":@"native-analysis-pending",@"pairOccurrence":identity,@"sourceToken":token};
            id<SGAutoDJNativeLifetime> analysisLife=[self readCandidates:request response:^(NSData *nativeData){
                NSData *response=[nativeData isKindOfClass:NSData.class]&&nativeData.length<=4*1024*1024?[nativeData copy]:nil;
                dispatch_async(dispatch_get_main_queue(),^{typeof(self)owner=weak;
                    if(!owner||generation!=owner->_liveEchoAnalysisGeneration||!owner->_liveEchoAnalysisPending)return;
                    if(owner->_clock()>=owner->_liveEchoAnalysisDeadline){[owner cancelLiveEchoAnalysis:@"native-analysis-timeout"];return;}
                    owner->_liveEchoAnalysisLifetime=nil;NSDictionary *latest=owner->_snapshot();double completed=owner->_clock();
                    NSDictionary *latestCheck=SGLiveEchoReadOnlyBindingCheck(latest,pair,identity,outgoing,incoming,token,completed);
                    NSDictionary *latestBounds=SGVerifiedNativeSourceBounds(latest,completed);
                    BOOL stillBound=response&&[owner eligible:latest]&&[owner modeReady:latest]&&[latestCheck[@"valid"]isEqual:@YES];
                    if(!stillBound){owner->_liveEchoAnalysisPending=NO;
                        owner->_liveEchoAnalysisStatus=@{@"state":@"rejected",@"reason":response?(latestCheck[@"reason"]?:@"read-only-binding-failed"):@"native-response-unavailable",
                            @"pairOccurrence":identity,@"bindingCheck":latestCheck};
                        SGRecordMixEvent(s,@"analysis",@"native-read-rejected",owner->_liveEchoAnalysisStatus[@"reason"],nil);
                        if(!response||([latestCheck[@"reason"]isEqual:@"fresh-source-bounds-unavailable-or-unbound"]||
                           [latestCheck[@"reason"]isEqual:@"source-duration-milliseconds-changed"]||
                           [latestCheck[@"reason"]isEqual:@"ordered-next-proof-changed"]))
                            [owner scheduleLiveEchoReadRetryForPair:pair occurrence:identity failureCheck:latestCheck];
                        return;}
                    NSDictionary *planningSnapshot=[latest copy];double out=[latestBounds[@"outgoingSeconds"]doubleValue],in=[latestBounds[@"incomingSeconds"]doubleValue];
                    double position=[latest[@"position"]doubleValue],blend=[latest[@"blendSeconds"]doubleValue];uint64_t seed=SGPairSeed(latest);
                    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
                        NSString *plannerError=nil;
#if SG_DRIVER
                        NSDictionary *candidateAudit=nil;
                        NSDictionary *fallback=SGAutoDJStreamingAutoplayDJPlanWithCandidateAudit(response,
                            planningSnapshot[@"uri"],planningSnapshot[@"nextURI"],out,in,position,blend,seed,0,&candidateAudit,&plannerError);
#else
                        NSDictionary *fallback=SGAutoDJStreamingAutoplayDJPlan(response,
                            planningSnapshot[@"uri"],planningSnapshot[@"nextURI"],out,in,position,blend,seed,&plannerError);
#endif
                        dispatch_async(dispatch_get_main_queue(),^{typeof(self)final=weak;
                            if(!final||generation!=final->_liveEchoAnalysisGeneration||!final->_liveEchoAnalysisPending)return;
                            if(final->_clock()>=final->_liveEchoAnalysisDeadline){[final cancelLiveEchoAnalysis:@"native-analysis-timeout"];return;}
                            final->_liveEchoAnalysisPending=NO;NSDictionary *after=final->_snapshot();double afterNow=final->_clock();
                            NSDictionary *finalCheck=SGLiveEchoReadOnlyBindingCheck(after,pair,identity,outgoing,incoming,token,afterNow);
                            NSDictionary *afterBounds=SGVerifiedNativeSourceBounds(after,afterNow);
                            BOOL finalBound=[final eligible:after]&&[final modeReady:after]&&[finalCheck[@"valid"]isEqual:@YES];
                            SGRecordMixEvent(s,@"analysis",!finalBound?@"binding-rejected":fallback?@"plan-decoded":@"plan-rejected",!finalBound?finalCheck[@"reason"]:plannerError,nil);
                            if(!finalBound){final->_liveEchoAnalysisStatus=@{@"state":@"rejected",@"reason":finalCheck[@"reason"]?:@"read-only-binding-failed",
                                @"pairOccurrence":identity,@"bindingCheck":finalCheck};
                                if([finalCheck[@"reason"]isEqual:@"fresh-source-bounds-unavailable-or-unbound"]||
                                   [finalCheck[@"reason"]isEqual:@"source-duration-milliseconds-changed"]||
                                   [finalCheck[@"reason"]isEqual:@"ordered-next-proof-changed"])
                                    [final scheduleLiveEchoReadRetryForPair:pair occurrence:identity failureCheck:finalCheck];
                                return;}
#if SG_DRIVER
                            NSMutableDictionary *archiveAudit=[candidateAudit mutableCopy];
                            if(archiveAudit){archiveAudit[@"plannerStatus"]=fallback?@"read-only-autoplay-plan-decoded":@"read-only-autoplay-plan-rejected";
                                archiveAudit[@"plannerFailureReason"]=fallback?NSNull.null:(plannerError?:@"No eligible native autoplay candidate");}
                            NSDictionary *archiveTiming=@{@"requestKind":@"read-only-local-echo-analysis",@"requestStatus":@"completed",
                                @"requestID":@(generation),@"queueRevision":revision,
                                @"sourceDurationToken":token,@"outgoingSourceSeconds":@(out),@"incomingSourceSeconds":@(in),
                                @"responseCompletedAt":@(afterNow),@"responseLagSeconds":@(afterNow-completed)};
                            SGArchiveNativePlanResponse(response,SGPlanOccurrence(after,after[@"uri"],after[@"uid"],after[@"nextURI"],after[@"nextUID"]),
                                @"read-only-local-echo-analysis",fallback?nil:(plannerError?:@"No eligible native autoplay candidate"),archiveAudit,archiveTiming);
#endif
                    if(fallback&&[fallback[@"djMixCandidate"]isEqual:@YES]){
                        BOOL requestsLocalEcho=[fallback[@"localEchoSubstitutionRequested"]isEqual:@YES];
                        final->_liveEchoAnalysisStatus=@{
                            @"state":@"native-candidate-preserved",
                            @"localEchoAwaitingHandoffProof":@(requestsLocalEcho),
                            @"reason":requestsLocalEcho?@"planner-requested-local-echo-substitution":@"native-DJ-candidate-remains-authoritative",
                            @"pairOccurrence":identity,
                            @"nativeRecipeTechnique":fallback[@"nativeRecipeTechnique"]?:fallback[@"technique"]?:@"unknown",
                            @"sourceBoundsRevalidation":finalCheck};return;
                    }
                    NSString *cueError=nil;
                    NSDictionary *cue=SGAutoDJStreamingEchoFallbackCue(response,after[@"uri"],after[@"nextURI"],
                                [afterBounds[@"outgoingSeconds"]doubleValue],[afterBounds[@"incomingSeconds"]doubleValue],
                                [after[@"position"]doubleValue],&cueError);
                            if(!cue){final->_liveEchoAnalysisStatus=@{@"state":@"no-native-fallback-candidate",
                                @"reason":cueError?:plannerError?:@"source-bounded-native-echo-cue-unavailable",@"pairOccurrence":identity};return;}
                            NSMutableDictionary *boundPlan=[cue mutableCopy];boundPlan[@"sourceDurationToken"]=token;
                            boundPlan[@"sourceDurationProof"]=afterBounds[@"proof"];
                            boundPlan[@"readOnlySourceBoundsValidation"]=finalCheck;
                            boundPlan[@"outgoingSourceSeconds"]=afterBounds[@"outgoingSeconds"];
                            boundPlan[@"incomingSourceSeconds"]=afterBounds[@"incomingSeconds"];
                            boundPlan[@"pairOccurrence"]=identity;
#if SG_DRIVER
                            const BOOL underwaterOptIn=[after[@"diagnosticUnderwaterFilterAudition"]isEqual:@YES];
                            if([after[@"diagnosticMixBusFilterAudition"]isEqual:@YES]||underwaterOptIn){
                                NSDictionary *base=SGAutoDJOutgoingTransitionInspectMixBusBase(
                                    [after[@"controlRevision"]unsignedLongLongValue],
                                    [SGText(after[@"uri"]) UTF8String],[SGText(after[@"uid"]) UTF8String]);
                                const BOOL clean=[base[@"available"]isEqual:@YES]&&
                                    [base[@"readOnly"]isEqual:@YES]&&[base[@"exactRouteVerified"]isEqual:@YES]&&
                                    [base[@"completeOutgoingEffectMetadata"]isEqual:@YES]&&
                                    [base[@"noNativeFilterFamilyMetadata"]isEqual:@YES]&&
                                    [base[@"noEchoFamilyMetadata"]isEqual:@YES]&&
                                    [base[@"noReverbFamilyMetadata"]isEqual:@YES];
                                if(clean){
                                    boundPlan[@"mixBusFilterAuditionRequested"]=@YES;
                                    boundPlan[@"mixBusBaseProof"]=base;
                                    boundPlan[@"mixBusScope"]=@"mixBus";
                                    boundPlan[@"nativeOverlayWritten"]=@NO;
                                    boundPlan[@"auditionOnly"]=@YES;
                                    boundPlan[@"candidateNativeEffectVariant"]=boundPlan[@"effectVariant"]?:@"unknown";
                                    if(underwaterOptIn){
                                        if(![boundPlan[@"effectVariant"]isEqual:@"native-lowpass-out-underwater"]){
                                            final->_liveEchoAnalysisStatus=@{@"state":@"mixbus-filter-rejected",
                                                @"reason":@"native-underwater-candidate-not-selected",
                                                @"pairOccurrence":identity,@"candidateNativeEffectVariant":boundPlan[@"effectVariant"]?:@"unknown",
                                                @"mixBusBaseProof":base,@"mixBusScope":@"mixBus",@"nativeOverlayWritten":@NO};return;
                                        }
                                        boundPlan[@"mixBusFilterStyle"]=@"underwater-low-pass";
                                        boundPlan[@"requestedEffectVariant"]=@"mixbus-underwater-low-pass";
                                    }
                                }else{
                                    final->_liveEchoAnalysisStatus=@{@"state":@"mixbus-filter-rejected",
                                        @"reason":@"current-base-effect-families-not-proven-clean",
                                        @"pairOccurrence":identity,@"mixBusBaseProof":base?:@{},
                                        @"mixBusScope":@"mixBus",@"nativeOverlayWritten":@NO};return;
                                }
                            }
#endif
                            [final stageLiveOutgoingEchoForPlan:[boundPlan copy] analyzedSnapshot:after];
#if SG_DRIVER
                            if([boundPlan[@"mixBusFilterAuditionRequested"]isEqual:@YES]){
                                if(final->_liveMixBusFilterPending||final->_liveMixBusFilterBinding){
                                    final->_liveEchoAnalysisStatus=@{ @"state":@"mixbus-filter-waiting-for-clock-map",
                                        @"reason":@"exact-clean-base-proved-awaiting-render-clock",
                                        @"pairOccurrence":identity,@"mixBusScope":@"mixBus",
                                        @"nativeOverlayWritten":@NO,@"timingBasis":@"presented-clock-to-postrender-frame-counter" };
                                }
                                return;
                            }
#endif
                            BOOL armed=[SGAutoDJLiveOutgoingEchoStatus()[@"active"]isEqual:@YES];
                            if(!final->_liveEchoPendingPresentationPlan)
                                final->_liveEchoAnalysisStatus=@{@"state":armed?@"armed":@"fallback-not-armed",
                                    @"reason":armed?@"native-planner-selected-conservative-fallback":@"strict-runtime-arm-guard-rejected",
                                    @"pairOccurrence":identity,@"sourceToken":token,@"djMixCandidate":@NO,
                                    @"timingBasis":@"exact-occurrence-presented-playback-duration",
                                    @"nativeCueAlignmentVerified":@NO,@"nativeCueSeconds":cue[@"startAms"]?:NSNull.null,
                                    @"presentationClock":final->_liveEchoTimingStatus?:@{},
                                    @"sourceBoundsRevalidation":finalCheck};
                        });
                    });
                });
            }];
            if(self->_liveEchoAnalysisPending)self->_liveEchoAnalysisLifetime=analysisLife;
        });
    }];
    if(_liveEchoAnalysisPending)_liveEchoAnalysisLifetime=life;
}
- (void)cancelLiveEchoAnalysis:(NSString *)reason {
    if(!_liveEchoAnalysisPending)return;
    _liveEchoAnalysisPending=NO;++_liveEchoAnalysisGeneration;
    id<SGAutoDJNativeLifetime> life=_liveEchoAnalysisLifetime;_liveEchoAnalysisLifetime=nil;
    if([life respondsToSelector:@selector(cancel)]){
        if([life respondsToSelector:@selector(acquire)])[life acquire];[life cancel];
    }
    NSDictionary *occurrence=_liveEchoAnalysisStatus[@"pairOccurrence"];
    BOOL timedOut=[reason isEqual:@"native-analysis-timeout"];
    NSDictionary *eventPair=@{@"uri":occurrence[@"outgoingURI"]?:@"",@"nextURI":occurrence[@"incomingURI"]?:@"",
        @"uid":occurrence[@"outgoingUID"]?:@"",@"nextUID":occurrence[@"incomingUID"]?:@"",
        @"playbackID":occurrence[@"playbackID"]?:@"",@"controlRevision":occurrence[@"controlRevision"]?:@0};
    SGRecordMixEvent(eventPair,@"analysis",timedOut?@"timed-out":@"cancelled",reason,nil);
    _liveEchoAnalysisStatus=@{@"state":timedOut?@"timed-out":@"cancelled",
        @"reason":reason?:@"cancelled",@"pairOccurrence":occurrence?:@{}};
    if(timedOut)[self scheduleLiveEchoReadRetryForPair:_liveEchoAnalysisPair occurrence:occurrence failureCheck:_liveEchoAnalysisStatus];
}
- (BOOL)nativeAutoplayPreviousOverlapActive:(NSDictionary *)s {
    // The last song on a release is prepared through current refresh, not
    // autoplay. Its verified fade still owns the incoming slot until it ends.
    // Do not let B -> C replace a running A -> B (or reset B's source clock).
    for (NSDictionary *receipt in @[_autoplayNativeReceipt ?: @{}, _catalogueIncomingFade ?: @{}]) {
        NSDictionary *previous=receipt[@"occurrence"];
        NSNumber *end=receipt[@"incomingEndSourceSeconds"];
        if (![receipt[@"state"] isEqual:@"applied"] || ![end isKindOfClass:NSNumber.class] ||
            ![previous[@"sessionID"] isEqual:s[@"sessionID"]] || ![previous[@"contextURI"] isEqual:s[@"contextURI"]] ||
            ![previous[@"controlRevision"] isEqual:s[@"controlRevision"]] || [previous[@"playbackID"] isEqual:s[@"playbackID"]] ||
            ![previous[@"incomingUID"] isEqual:s[@"uid"]] || ![previous[@"incomingURI"] isEqual:s[@"uri"]]) continue;
        const double position=[s[@"position"] doubleValue];
        if (isfinite(position) && position>=0 && isfinite(end.doubleValue) && position<end.doubleValue+1) return YES;
    }
    return NO;
}
- (void)automaticPreflight:(NSDictionary *)s now:(double)now {
    BOOL wanted=[self automaticWanted:s];
    if(_autoActive&&(![SGText(s[@"sessionID"])isEqual:_autoScope[0]]||![SGText(s[@"contextURI"])isEqual:_autoScope[1]])){
        if(_firstRefreshPending)[self markFirstRefreshUnknownAt:now reason:@"context-changed-after-refresh-admission"];
        _autoCancelling=YES;[self futureCancelTokens];[self cancelWork];_autoCancelling=NO;[_futurePair stop];[_autoClaims endContext];[_modes endContext];[_recipes endContext];[self clearOwnership];
        _autoDrainRecommendationScope=nil;
        _autoActive=_autoDraining=_futureExclusive=_futureCleaning=NO;_autoOrphans=@[];_autoDrainDebt=nil;_autoQueue=nil;[_autoCleanupAttempts removeAllObjects];
        _firstRefreshScope=nil;_firstRefreshBinding=nil;_firstPairDeadline=_firstRefreshDeadline=_firstPairReleaseDeadline=0;
        _firstPairStaging=_firstPairModeReleasePending=_firstPairStageFailed=NO;
        if(_firstRefreshCleanupDebt){_autoDraining=_futureExclusive=_futureCleaning=YES;_autoRetryAt=0;_futurePollAt=0;}
        else {_firstRefreshPending=_firstRefreshUnknown=NO;_firstRefreshState=@"waiting-first-pair";}
        return;
    }
    // Metadata lease scope can end before the native cache receipt is settled.
    // Keep that receipt in its original epoch and drain against a fresh actual
    // OFF observation; a new run may not replace it with another publication.
    if(!_autoActive&&_firstRefreshCleanupDebt){_autoDraining=_futureExclusive=_futureCleaning=YES;return;}
    if(_autoActive&&!_autoDraining&&(!wanted||![s[@"enabled"]boolValue])){[self automaticStopForControl:@"Master policy disabled automatic lookahead"];return;}
    if([self nativeAutoplayOwnsCurrentPlanning:s now:now]){
        if(_autoActive&&!_autoDraining)[self automaticStopForControl:@"Native recommendation handoff owns current-pair planning"];
        [self startNativeAutoplayFallbackAnalysis:s now:now];
        return;
    }
    // Lookahead cannot stage every provider change. If B actually becomes
    // current without a staged B/C recipe, prepare the bound pair from B.
    if (_autoActive && !_autoDraining && wanted && !_autoCurrent && !_autoCandidateID &&
        !_futureAction && !_autoPending && !_firstRefreshPending && !_firstRefreshReceipt &&
        !_firstRefreshCleanupDebt && !_firstRefreshUnknown && !_pending &&
        _firstRefreshBinding.count == 5 && [_firstRefreshBinding[4] isEqual:s[@"controlRevision"]] &&
        [_firstRefreshBinding[0][2] isEqual:s[@"sessionID"]] && [_firstRefreshBinding[0][4] isEqual:s[@"contextURI"]] &&
        ![_firstRefreshBinding[0][3] isEqual:s[@"playbackID"]]) {
        NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(s[@"orderedQueueWitness"],s,now);
        BOOL promotedManual=[admission[@"manualCurrentVerified"] isEqual:@YES] &&
            [_firstRefreshBinding[1] isEqual:s[@"uri"]] && [_firstRefreshBinding[2] isEqual:s[@"uid"]];
        // The last track can be many songs beyond the first A/B binding.
        // Its fresh ordered receipt identifies the catalogue boundary directly.
        BOOL promotedCatalogue=[s[@"currentPairOnly"] isEqual:@YES] &&
            [admission[@"allowed"] isEqual:@YES] && [admission[@"providerPolicy"] isEqual:@"context-prefix"] &&
            SGAutoDJContextIsCatalogue(SGAutoDJContextKindForURI(s[@"contextURI"])) &&
            [_firstRefreshBinding[1] isEqual:s[@"uri"]] && [_firstRefreshBinding[2] isEqual:s[@"uid"]] &&
            [self eligible:s] && [self modeReady:s];
        if (promotedManual || promotedCatalogue ||
            [admission[@"providerPolicy"] isEqual:@"catalogue-autoplay-next-zero-v1"]) {
            [self automaticStopForControl:@"Preparing the promoted track's verified next transition"];
            return;
        }
    }
    if(_autoActive&&!_autoDraining&&!_autoCurrent&&!_ownedRecipe&&wanted&&
       [_firstRefreshState isEqual:@"first-A-B-fallback"]&&
       _firstRefreshBinding.count>=3&&[_firstRefreshBinding.firstObject isEqual:SGOccurrence(s)]&&
       (![_firstRefreshBinding[1]isEqual:s[@"nextURI"]]||![_firstRefreshBinding[2]isEqual:s[@"nextUID"]])&&
       [self eligible:s]&&[self modeReady:s]&&
       [SGAutoDJOrderedCurrentPairAdmission(s[@"orderedQueueWitness"],s,now)[@"allowed"]isEqual:@YES]){
        // Lookahead inherited the previous pair's terminal decision. Retire
        // its claims through the existing cancellation/drain path so the
        // newly verified NEXT can start a fresh current-pair lifetime.
        [self automaticStopForControl:@"The confirmed next occurrence changed after a fallback"];
        return;
    }
    double position=[s[@"position"] doubleValue];
    BOOL futurePairExposed=isfinite(position)&&position>=0&&
        SGAutoDJContextKindForURI(s[@"contextURI"])!=SGAutoDJContextUnsupported&&SGHasAdjacentFuturePair(s);
    if(!_autoActive&&wanted&&futurePairExposed&&[self eligible:s]&&[self modeReady:s]&&
       _firstPairDeadline>0&&now>=_firstPairDeadline&&
       [_firstRefreshState isEqual:@"preparing-first-A-B"]&&[_firstRefreshBinding isEqual:SGPair(s)]&&
       _pending&&!_ownedRecipe&&!_metadataToken&&!_modeOperation&&!_recipeCleanupOperation&&
       !_outgoingRecipeToken&&!_outgoingModeToken&&!_currentRestoreRecipeToken&&
       !_firstRefreshPending&&!_firstRefreshReceipt&&!_firstRefreshUnknown&&!_restoring&&!_restoreNeeded&&
       (_fetching||[_phase isEqual:@"analyzing"])){
        // A read-only request can be cancelled and its callback invalidated.
        // In-flight metadata publication or native refresh must settle normally.
        [self cancelWork];
    }
    // A fully drained control ends the old claims. Resume/seek may then admit
    // fresh FUTURE work for the same occurrence; current-song publication stays
    // disabled and the coordinator still enforces its early exposure window.
    // The portable transport can publish the current recipe, but cannot
    // refresh a staged future controller. Keep the current-pair path in
    // charge, including its source bounds, queue proof and cleanup.
    if (!_autoActive && [s[@"currentPairOnly"] isEqual:@YES] && !_currentRecipeRefreshSubmitter) return;
    if(!_autoActive&&wanted&&isfinite(now)&&[self eligible:s]&&[self modeReady:s]&&!_pending&&!_restoring&&!_restoreNeeded&&!_futureExclusive){
        NSArray *pairScope=SGPair(s);
        BOOL newPair=![_firstRefreshScope isEqual:pairScope];
        if(!_firstPairDeadline||newPair){
            _firstRefreshDeadline=0;_firstRefreshBinding=SGPair(s);_firstPairDeadlineSourceBound=NO;_firstPairDeadlineBoundsSeen=NO;
            _firstRefreshScope=pairScope;
            _firstRefreshState=@"preparing-first-A-B";_firstRefreshResult=nil;_firstRefreshPending=NO;_firstRefreshUnknown=NO;
            _firstPairStaging=_firstPairModeReleasePending=_firstPairStageFailed=NO;
#if SG_DRIVER
            _diagnosticInheritedQueueModeRequested=_diagnosticInheritedQueueModeAdmitted=_diagnosticInheritedQueueModeBlocked=NO;
            _diagnosticInheritedQueueModeRequestPair=_diagnosticInheritedQueueModePair=nil;_diagnosticInheritedQueueModeIdentity=nil;
#endif
            _diagnosticInheritedQueueReplayRequested=_diagnosticInheritedQueueReplayAttempted=_diagnosticInheritedQueueReplayPending=NO;
            _diagnosticInheritedQueueReplayPair=nil;_diagnosticInheritedQueueReplayTarget=nil;_diagnosticInheritedQueueReplayBeforeWire=nil;
            _diagnosticInheritedQueueReplayBeforeWireEvidence=nil;
            _diagnosticInheritedQueueReplayRevision=nil;_diagnosticInheritedQueueReplayState=@"not-requested";
            _diagnosticInheritedQueueReplayGeneration=0;_diagnosticInheritedQueueReplayReceivedAt=0;
#if SG_DRIVER
            _diagnosticConsumedModeAttempted=NO;_diagnosticConsumedModeBinding=nil;
#endif
        }
        NSDictionary *bounds=SGVerifiedNativeSourceBounds(s,now);
        BOOL boundsArrived=bounds&&!_firstPairDeadlineBoundsSeen;
        if(bounds)_firstPairDeadlineBoundsSeen=YES;
        NSDictionary *currentPlan=[_plan isKindOfClass:NSDictionary.class]?_plan:nil;
        double cue=[currentPlan[@"startAms"]doubleValue]/1000.;
        double cueLead=isfinite(cue)&&isfinite(position)?cue-position:NAN;
        if(!_firstPairDeadlineSourceBound&&bounds&&currentPlan&&[_pair isEqual:SGPair(s)]&&
           isfinite(cueLead)&&cueLead>=10.0&&cue<=[bounds[@"outgoingSeconds"]doubleValue]){
            // Once the real plan exists, replace the bounded analysis window
            // with this pair's source cue only when staging still has its required
            // 10s lead. A nearer cue cannot stage and must not consume the bounded
            // analysis window before the explicit fallback can report why.
            _firstPairDeadline=now+cueLead;_firstPairDeadlineSourceBound=YES;
        }else if(newPair){
            // An exposed B/C pair needs the last five seconds of the early
            // queue window. Limit only provisional reads, never a verified cue.
            double budget=futurePairExposed && position<=5.0 ? 10.0-position : 18.0;
            _firstPairDeadline=bounds&&_pending&&isfinite(_deadline)&&_deadline>now?
                fmin(_deadline,now+budget):now+budget;
        }else if(boundsArrived&&!_firstPairDeadlineSourceBound){
            // A late source proof must not restart the early read budget.
            double target=bounds&&_pending&&isfinite(_deadline)&&_deadline>now?_deadline:now+18.0;
            _firstPairDeadline=futurePairExposed && _firstPairDeadline>0?
                fmin(_firstPairDeadline,target):target;
        }
        BOOL firstReady=_ownedRecipe&&_acknowledged&&_ownedObserved&&[_ownedOccurrence isEqual:SGOccurrence(s)];
        // Once a failed current attempt has settled, use the remaining source
        // time to prepare the following pair. A submitted recipe must finish
        // conditional restoration before lookahead takes the transport.
        BOOL terminalFirstFailure=_firstPairStageFailed&&
            [_firstRefreshState isEqual:@"first-A-B-fallback"]&&
            !_firstRefreshPending&&!_firstRefreshUnknown&&!_firstRefreshCleanupUnknown&&
            !_firstRefreshCleanupDebt&&!_firstRefreshCleanupPending&&!_firstRefreshReceipt&&
            !_firstPairStaging&&!_firstPairModeReleasePending&&!_pending&&!_lifetime&&
            !_ownedRecipe&&!_metadataToken&&!_outgoingRecipeToken&&!_outgoingModeToken&&
            ![[_recipes status][@"owned"]unsignedIntegerValue]&&![[_modes status][@"owned"]unsignedIntegerValue];
        if(!firstReady&&_currentRecipeRefreshSubmitter&&now<_firstPairDeadline&&!terminalFirstFailure)return;
        if(!firstReady){
            if(!terminalFirstFailure||!_firstRefreshResult){
                _firstRefreshState=@"first-A-B-fallback";
                NSMutableDictionary *result=[@{@"fallback":@YES,@"reason":_pending?@"first-plan-pending-native-response":@"first-A-B-plan-unavailable-or-deadline"} mutableCopy];
                if(currentPlan&&bounds&&[_pair isEqual:SGPair(s)]&&isfinite(cueLead)&&cueLead>0&&cueLead<10.0){
                    result[@"reason"]=@"first-A-B-cue-too-near-for-stage";
                    result[@"cueDiagnostic"]=@{@"cueSeconds":@(cue),@"positionSeconds":@(position),
                        @"leadSeconds":@(cueLead),@"deadlineSeconds":@(_firstPairDeadline),
                        @"requiredLeadSeconds":@10.0};
                }
                _firstRefreshResult=[result copy];
            }
            if(_firstPairStaging){_firstPairStaging=NO;_firstPairModeReleasePending=NO;_firstPairStageFailed=YES;}
        }
        _autoClaims=[SGAutoDJPairClaims new];NSString *error=nil;
        if(![_autoClaims reconcileEnabled:YES sessionID:s[@"sessionID"] contextURI:s[@"contextURI"] error:&error])return;
        _autoActive=YES;_autoFault=NO;_autoDetail=@"";_autoScope=@[s[@"sessionID"],s[@"contextURI"]];_autoOrphans=@[];_autoRetryAt=0;_autoQueue=nil;
        if(_ownedRecipe){NSString*pid=NSUUID.UUID.UUIDString;SGAutoDJPairClaimProposal*p=[_autoClaims proposalForCurrentPairID:pid outgoingTrack:SGLeaseTrack(s,NO) incomingTrack:SGLeaseTrack(s,YES) error:&error];if(![self automaticCommitProposal:p error:&error]){[self automaticStopForControl:error];return;}_autoCurrent=@{@"pairID":pid,@"out":@[s[@"uri"],s[@"uid"]],@"in":@[s[@"nextURI"],s[@"nextUID"]],@"plan":_plan?:@{},@"sessionID":SGText(s[@"sessionID"]),@"contextURI":SGText(s[@"contextURI"])};[self refreshEntryConstraintForSnapshot:s];}
    }
    if(!_autoActive)return;
    if(_autoPending){
        if(!isfinite(now)||now>=_deadline){++_timeouts;[self automaticFailCandidate:@"Future action/echo deadline expired"];return;}
        if(!_futureCleaning){[_futurePair nextActionWithSupervisor:[self futureSupervisor:s] now:now];if([[_futurePair status][@"phase"]isEqual:@"failed"])[self automaticFailCandidate:[_futurePair status][@"detail"]];}
    }
}
- (BOOL)automaticAdmitWrite:(NSDictionary *)action snapshot:(NSDictionary *)s error:(NSString **)error {
    if(_autoFault){if(error)*error=@"Lease masks require repair";return NO;}
    if([action[@"role"]isEqual:@"outgoing-recipe"]&&!_autoCandidateID){
        NSDictionary *a=[self automaticTrack:action[@"outgoingIdentity"] snapshot:s],*b=[self automaticTrack:action[@"incomingIdentity"] snapshot:s];
        if(_autoCurrent){
            NSDictionary *before=action[@"priorMetadata"];
            if([action[@"preserveIncomingModeAbsence"]isEqual:@YES]){
                NSArray *rows=_autoQueue[@"nextTracks"];
                NSDictionary *next=rows.firstObject;
                NSDictionary *after=action[@"metadata"];
                NSMutableDictionary *expected=[before mutableCopy];
                expected[SGRecipeKey]=_futurePlan[@"recipe"];
                double age=_clock()-_autoQueueAt;
                BOOL exact=[_autoQueueScope isEqual:[self futureNativeBinding:s]]&&age>=0&&age<=1&&
                    [next[@"complete"]isEqual:@YES]&&[next[@"canonicalMode"]isEqual:@"absent"]&&
                    [next[@"uri"]isEqual:a[@"uri"]]&&[next[@"uid"]isEqual:a[@"uid"]]&&
                    [next[@"metadata"]isEqual:before]&&
                    [_autoEntryConstraint.incomingIdentity isEqual:action[@"outgoingIdentity"]]&&
                    [_autoEntryConstraint matchesIncomingProjection:before]&&
                    expected[SGRecipeKey]&&[after isEqual:expected];
                if(!exact){if(error)*error=@"Shared incoming projection no longer matches the accepted pair";return NO;}
            }else if([_modes readinessForTrack:a]!=SGAutoDJModeLeaseReady){
                if(error)*error=@"Shared incoming mode is not already ready";return NO;
            }
        }
        NSString *pid=NSUUID.UUID.UUIDString;SGAutoDJPairClaimProposal*p=[_autoClaims proposalForFuturePairID:pid outgoingTrack:a incomingTrack:b error:error];
        if(![self automaticCommitProposal:p error:error])return NO;_autoCandidateID=pid;
    }
    _autoQueue=nil;return YES;
}
- (void)automaticCompleteAction:(NSDictionary *)action result:(NSDictionary *)result snapshot:(NSDictionary *)s now:(double)now error:(NSString *)failure {
    NSString *kind=action[@"kind"],*error=failure;
    if(!result||([kind isEqual:@"update"]&&![result[@"acknowledged"]isEqual:@YES])){[self automaticFailCandidate:error?:@"Native cleanup/update rejected; retaining bounded retry ownership"];return;}
    if(_futureCleaning){
        if([kind isEqual:@"queue"]){
            if([_futureWrite[@"queueMutation"]isEqual:@YES]){
                NSDictionary *echo=result[@"mutationEcho"];
                NSString *role=_futureWrite[@"targetRole"]?:@"next";
                id rawIndex=_futureWrite[@"targetRawIndex"]?:@0;
                BOOL exactEcho=[echo[@"echoed"]isEqual:@YES]&&
                    [echo[@"targetOpaqueFieldsVerified"]isEqual:@YES]&&
                    [echo[@"priorRevision"]isEqual:_futureWrite[@"queueRevision"]]&&
                    [echo[@"targetRole"]isEqual:role]&&
                    [echo[@"targetIdentity"]isEqual:@[_futureWrite[@"uri"]?:@"",_futureWrite[@"uid"]?:@""]]&&
                    [echo[@"targetRawIndex"]isEqual:rawIndex]&&
                    [echo[@"queueRevision"]isEqual:result[@"queueRevision"]];
                if(!exactEcho){
                _autoDetail=@"Manual recipe restoration lacks an exact SetQueue echo; retaining ownership";
                _futurePollAt=now+10;return;
                }
            }
            [self automaticRecordQueue:result snapshot:s now:now];if(![self futureReconcile:result snapshot:s enabled:(_autoDraining?[s[@"enabled"]boolValue]:YES)]){[self automaticFailCandidate:@"Orphan cleanup needs fresh complete records"];return;}
            if(_futureCleanupAck&&[_futureCleanup[@"leaseKind"]isEqual:@"mode"]&&_futureQueueEpoch>_futureRestoreAckEpoch&&[_futureCleanup[@"uri"]isEqual:s[@"uri"]]&&[_futureCleanup[@"uid"]isEqual:s[@"uid"]]){
                for(NSDictionary*record in [self futureLeaseRecords:result snapshot:s])if([record[@"uri"]isEqual:s[@"uri"]]&&[record[@"uid"]isEqual:s[@"uid"]]&&[record[@"canonicalMode"]isEqual:@"absent"]){[_modes confirmCanonicalRestorationForOperationID:_futureCleanup[@"operationID"] currentTrack:record];break;}
            }
            _futurePollAt=now+.2;
            if([self finishRestoredMetadataTransaction])return;
        }else _futurePollAt=now;
    }else{
        if(![_futurePair completeAction:action result:result supervisor:[self futureSupervisor:s] now:now error:&error]){[self automaticFailCandidate:error];return;}
        if([kind isEqual:@"queue"]){
            [self automaticRecordQueue:result snapshot:s now:now];if(![self futureReconcile:result snapshot:s enabled:YES]){[self automaticFailCandidate:@"Future lease observations invalid"];return;}
            NSDictionary *futureStatus=[_futurePair status];
            NSString *stage=futureStatus[@"phase"];
            if(_futureWrite&&([stage isEqual:@"write-c"]||[stage isEqual:@"catalogue-ready"])){[self finishMetadataTransaction];_futureModeToken=_futureRecipeToken=nil;_futureWrite=nil;}
            // A staged manual pair now needs a fresh ordered read for
            // promotion, so it cannot hold the otherwise idle transport.
            if([stage isEqual:@"catalogue-ready"]&&[futureStatus[@"inheritedManualQueuePair"]isEqual:@YES])_futureExclusive=NO;
        }
    }
    [self tick];
}

#if SG_DRIVER
static NSDictionary *SGCaptureInheritedReplayWire(NSString *prefix, NSData *wire) {
    NSMutableDictionary *result=[NSMutableDictionary dictionary];NSUInteger length=wire.length;
    result[[prefix stringByAppendingString:@"WireLength"]]=@(length);
    NSString *name=nil;
    if([prefix isEqual:@"before"])name=@"native-queue-replay-before.pb";
    else if([prefix isEqual:@"after"])name=@"native-queue-replay-after.pb";
    else if([prefix isEqual:@"future-before"])name=@"native-future-recipe-before.pb";
    else if([prefix isEqual:@"future-after"])name=@"native-future-recipe-after.pb";
    else return @{};
    NSString *directory=[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/spotifyglass-driver"];
    NSString *path=[directory stringByAppendingPathComponent:name];
    result[[prefix stringByAppendingString:@"WireFile"]]=path;
    if(!wire||!length){result[[prefix stringByAppendingString:@"WireCaptureState"]]=wire?@"empty":@"unavailable";return result;}
    // Queue metadata can be large and user-specific. Keep only one bounded
    // before/after pair in the driver cache; never put raw queue bytes in the
    // repeatedly-polled status JSON or in a release build.
    if(length>256*1024){result[[prefix stringByAppendingString:@"WireCaptureState"]]=@"over-256-kib-cap";return result;}
    NSError *error=nil;
    if(![NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:&error]||
       ![wire writeToFile:path options:NSDataWritingAtomic error:&error]){
        result[[prefix stringByAppendingString:@"WireCaptureState"]]=@"write-failed";
        result[[prefix stringByAppendingString:@"WireCaptureError"]]=error.localizedDescription?:@"cache write failed";
        return result;
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];CC_SHA256(wire.bytes,(CC_LONG)wire.length,digest);
    NSMutableString *hex=[NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH*2];
    for(NSUInteger i=0;i<CC_SHA256_DIGEST_LENGTH;++i)[hex appendFormat:@"%02x",digest[i]];
    result[[prefix stringByAppendingString:@"WireSHA256"]]=hex;
    result[[prefix stringByAppendingString:@"WireCaptureState"]]=@"captured";
    return result;
}
static void SGClearInheritedReplayWireEvidence(void) {
    NSString *directory=[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/spotifyglass-driver"];
    for(NSString *name in @[@"native-queue-replay-before.pb",@"native-queue-replay-after.pb"])
        [NSFileManager.defaultManager removeItemAtPath:[directory stringByAppendingPathComponent:name] error:NULL];
}

#endif

- (void)recordInheritedQueueReplayState:(NSString *)state evidence:(NSDictionary *)evidence {
    _diagnosticInheritedQueueReplayState=[state copy];
    NSMutableDictionary *record=[@{@"state":state?:@"unknown",@"attempted":@(_diagnosticInheritedQueueReplayAttempted),
        @"rendererVerified":@NO,@"incomingModeLeaseReady":@NO} mutableCopy];
    if(evidence)[record addEntriesFromDictionary:evidence];
    NSMutableDictionary *result=[_firstRefreshResult mutableCopy]?:[NSMutableDictionary dictionary];
    result[@"inheritedQueueReplay"]=[record copy];_firstRefreshResult=[result copy];
}

- (BOOL)inheritedReplayScopeAllowed:(NSDictionary *)s {
    if([_firstRefreshState isEqual:@"first-A-B-inherited-queue-mode"])
        return [_inheritedManualModeHoldPair isEqual:SGPair(s)] &&
            [_inheritedManualModeHoldProof isEqual:SGInheritedParentContextProof(s)];
#if SG_DRIVER
    return [_firstRefreshState isEqual:@"first-A-B-inherited-mode-experiment"] &&
        [s[@"diagnosticInheritedQueueReplay"]isEqual:@YES] && [s[@"diagnosticInheritedQueueMode"]isEqual:@YES] &&
        _diagnosticInheritedQueueModeAdmitted && [_diagnosticInheritedQueueModePair isEqual:SGPair(s)];
#else
    return NO;
#endif
}

- (BOOL)beginInheritedQueueReplay:(NSDictionary *)s now:(double)now {
    if(!_diagnosticInheritedQueueReplayRequested||_diagnosticInheritedQueueReplayAttempted)return NO;
    _diagnosticInheritedQueueReplayAttempted=YES;_diagnosticInheritedQueueReplayPair=[SGPair(s)copy];
#if SG_DRIVER
    SGClearInheritedReplayWireEvidence();
#endif
    NSDictionary *freshAdmission=_snapshot();double freshNow=_clock();
    if(![SGPair(freshAdmission)isEqual:SGPair(s)]||!isfinite(freshNow)||freshNow<now||freshNow-now>1||
       ![freshAdmission[@"enabled"]isEqual:@YES]||![self automaticWanted:freshAdmission]||![self eligible:freshAdmission]||
       ![self modeReady:freshAdmission]||!SGInheritedQueueModeContextIsOwned(freshAdmission)||
       !SGCurrentRefreshIdentityMatches(_firstRefreshReceipt,freshAdmission)||
       ![self inheritedReplayScopeAllowed:freshAdmission]||
       _firstPairDeadline<=0||!isfinite(_firstPairDeadline)||freshNow>=_firstPairDeadline||
       _firstRefreshUnknown||_firstRefreshCleanupUnknown||_firstRefreshCleanupPending){
        [self recordInheritedQueueReplayState:@"source-witness-rejected" evidence:@{@"reason":@"pair-context-or-deadline-changed"}];return NO;
    }
    s=freshAdmission;now=freshNow;
    BOOL automatic=[_firstRefreshState isEqual:@"first-A-B-inherited-queue-mode"];
    NSDictionary *queue=s[@"orderedQueueWitness"],*row=automatic?SGFreshInheritedQueueNextRow(s,now):SGFreshOrderedNextRow(s,now);
    NSData *wire=[queue[@"setQueueSourceWire"]isKindOfClass:NSData.class]?queue[@"setQueueSourceWire"]:nil;
    NSString *revision=SGText(queue[@"queueRevision"]);NSNumber *accepted=SGCanonicalEpoch(queue,@"acceptedGeneration");
    NSNumber *received=queue[@"receivedAt"];double receivedAt=[received doubleValue];NSDictionary *map=row[@"metadata"];
    NSArray *binding=@[SGText(s[@"sessionID"]),SGText(s[@"contextURI"]),SGText(s[@"playbackID"]),SGText(s[@"uri"]),
        SGText(s[@"uid"]),SGCanonicalEpoch(s,@"controlRevision")?:NSNull.null];
    BOOL valid=[self inheritedReplayScopeAllowed:s]&&
        SGInheritedQueueModeContextIsOwned(s)&&wire&&wire.length<=4*1024*1024&&revision.length&&accepted&&
        accepted.unsignedLongLongValue>0&&[received isKindOfClass:NSNumber.class]&&isfinite(receivedAt)&&
        receivedAt>=0&&receivedAt<=now&&now-receivedAt<=1&&[queue[@"boundIdentity"]isEqual:binding]&&
        [row[@"provider"]isEqual:@"queue"]&&(automatic||[row[@"providerPolicy"]isEqual:@"manual-current-pair-experiment"])&&
        [row[@"uri"]isEqual:s[@"nextURI"]]&&[row[@"uid"]isEqual:s[@"nextUID"]]&&
        [row[automatic?@"structurallyComplete":@"complete"]isEqual:@YES]&&[row[@"canonicalMode"]isEqual:@"absent"]&&
        !map[SGModeKey]&&!map[SGTransactionKey]&&!_pending&&!_lifetime&&!_futureExclusive&&!_autoPending&&
        !_modeOperation&&!_metadataToken&&_transport;
    if(!valid){[self recordInheritedQueueReplayState:@"source-witness-rejected" evidence:@{@"reason":@"no-fresh-exact-manual-queue-source"}];return NO;}
    NSDictionary *target=@{@"role":@"next",@"rawIndex":row[@"rawIndex"],@"uri":row[@"uri"],@"uid":row[@"uid"],
        @"expectedMetadata":map,@"replacementMetadata":map};
    NSString *error=nil;NSData *request=SGAutoDJOrderedQueueReplayRequest(wire,s[@"uri"],s[@"uid"],revision,&error);
    if(!request){[self recordInheritedQueueReplayState:@"request-rejected" evidence:@{@"reason":error?:@"projection-rejected"}];return NO;}
    _diagnosticInheritedQueueReplayBeforeWire=[wire copy];_diagnosticInheritedQueueReplayRevision=[revision copy];
    _diagnosticInheritedQueueReplayTarget=[target copy];_diagnosticInheritedQueueReplayBeforeAcceptedGeneration=accepted;
    _diagnosticInheritedQueueReplayReceivedAt=receivedAt;_diagnosticInheritedQueueReplayGeneration++;
    NSNumber *captureID=@(_diagnosticInheritedQueueReplayGeneration);
    NSMutableDictionary *beforeEvidence=[@{@"beforeAcceptedGeneration":accepted,
        @"beforeReceivedAt":@(receivedAt),@"revisionBefore":revision,
        @"captureID":captureID,@"pairBinding":_diagnosticInheritedQueueReplayPair?:@[]} mutableCopy];
#if SG_DRIVER
    [beforeEvidence addEntriesFromDictionary:SGCaptureInheritedReplayWire(@"before",_diagnosticInheritedQueueReplayBeforeWire)];
#endif
    _diagnosticInheritedQueueReplayBeforeWireEvidence=[beforeEvidence copy];
    double afterCaptureNow=_clock();NSDictionary *afterCaptureSnapshot=_snapshot();
    NSDictionary *afterCaptureQueue=afterCaptureSnapshot[@"orderedQueueWitness"];
    BOOL captureStillBound=isfinite(afterCaptureNow)&&afterCaptureNow>=now&&afterCaptureNow-now<=1&&
        afterCaptureNow<_firstPairDeadline&&[SGPair(afterCaptureSnapshot)isEqual:_diagnosticInheritedQueueReplayPair]&&
        [afterCaptureSnapshot[@"enabled"]isEqual:@YES]&&[self automaticWanted:afterCaptureSnapshot]&&
        [self eligible:afterCaptureSnapshot]&&[self modeReady:afterCaptureSnapshot]&&
        SGInheritedQueueModeContextIsOwned(afterCaptureSnapshot)&&
        SGCurrentRefreshIdentityMatches(_firstRefreshReceipt,afterCaptureSnapshot)&&
        [self inheritedReplayScopeAllowed:afterCaptureSnapshot]&&
        [afterCaptureQueue[@"boundIdentity"]isEqual:binding]&&[afterCaptureQueue[@"queueRevision"]isEqual:revision]&&
        [SGCanonicalEpoch(afterCaptureQueue,@"acceptedGeneration")isEqual:accepted]&&
        [afterCaptureQueue[@"setQueueSourceWire"]isKindOfClass:NSData.class]&&
        [afterCaptureQueue[@"setQueueSourceWire"]isEqual:wire];
    if(!captureStillBound){
        [self recordInheritedQueueReplayState:@"capture-boundary-rejected" evidence:beforeEvidence];return NO;
    }
    now=afterCaptureNow;
    _diagnosticInheritedQueueReplayPending=YES;
    [self recordInheritedQueueReplayState:@"setqueue-pending" evidence:beforeEvidence];
    _pending=YES;_responseReceived=NO;_deadline=now+8;
    NSUInteger generation=_generation,requestID=++_requestID;++_requests;__weak typeof(self)weak=self;
    id<SGAutoDJNativeLifetime> life=[_transport callSingle:SGPlayerService method:@"SetQueue" payload:request onResponse:^(NSData *data){
        NSData *stable=[data isKindOfClass:NSData.class]&&data.length<=65536?[data copy]:nil;
        dispatch_async(dispatch_get_main_queue(),^{typeof(self)self=weak;
            if(!self||generation!=self->_generation||requestID!=self->_requestID||!self->_diagnosticInheritedQueueReplayPending)return;
            self->_lifetime=nil;NSString *failure=nil;double ackAt=self->_clock();
            if(!isfinite(ackAt)||ackAt<now||ackAt>=self->_deadline||!stable||!SGAutoDJContextUpdateSucceeded(stable,&failure)){
                self->_diagnosticInheritedQueueReplayPending=NO;self->_pending=NO;self->_responseReceived=YES;
                [self recordInheritedQueueReplayState:@"setqueue-outcome-unknown" evidence:@{@"reason":failure?:@"ack-missing-or-expired"}];return;
            }
            NSDictionary *afterSnapshot=self->_snapshot();
            if(![SGPair(afterSnapshot)isEqual:self->_diagnosticInheritedQueueReplayPair]||
               ![afterSnapshot[@"enabled"]isEqual:@YES]||![self automaticWanted:afterSnapshot]||
               ![self eligible:afterSnapshot]||!SGInheritedQueueModeContextIsOwned(afterSnapshot)||
               ![self inheritedReplayScopeAllowed:afterSnapshot]){
                self->_diagnosticInheritedQueueReplayPending=NO;self->_pending=NO;self->_responseReceived=YES;
                [self recordInheritedQueueReplayState:@"post-ack-binding-changed" evidence:@{@"reason":@"pair-control-or-context-changed"}];return;
            }
            [self readbackInheritedQueueReplayAfterAckAt:ackAt generation:generation];
        });
    }];
    if(generation==_generation&&requestID==_requestID&&_diagnosticInheritedQueueReplayPending)_lifetime=life;
    return YES;
}

- (void)setManualQueueOutgoingSubmitter:(SGAutoDJCurrentRefreshSubmitter)submitter {
    _manualQueueOutgoingSubmitter=[submitter copy];
}

- (BOOL)retainOutgoingAfterManualReplay:(NSDictionary *)s queue:(NSDictionary *)queue
    evidence:(NSDictionary *)evidence state:(NSString *)state now:(double)now {
    if(!_manualQueueOutgoingSubmitter||![_firstRefreshState isEqual:@"first-A-B-inherited-queue-mode"]||
       ![evidence[@"plannedTimingEchoVerified"] isEqual:@YES])return NO;
    NSDictionary *comparison=evidence[@"semanticComparison"],*before=comparison[@"timingBefore"],*after=comparison[@"timingAfter"];
    NSNumber *position=s[@"position"];
    const double deadline=fmin(_firstPairDeadline,now+.85);
    // Leave room for the held reader and Spotify's natural prepare path.
    if(![position isKindOfClass:NSNumber.class]||!isfinite(position.doubleValue)||
       position.doubleValue<0||!isfinite(_firstPairDeadline)||deadline<=now||[before[@"startAms"]doubleValue]<=(position.doubleValue+8)*1000||
       [after[@"startAms"]doubleValue]<=(position.doubleValue+8)*1000||
       ![comparison[@"changedCurrentKeys"] count])return NO;
    NSDictionary *baseline=SGAutoDJOrderedQueueDecode(_diagnosticInheritedQueueReplayBeforeWire,s[@"uri"],s[@"uid"],NULL);
    if(!baseline[@"currentMetadata"]||!queue[@"currentMetadata"])return NO;
    NSDictionary *candidate=@{@"sessionID":s[@"sessionID"],@"contextURI":s[@"contextURI"],
        @"uri":s[@"uri"],@"uid":s[@"uid"],@"nextURI":s[@"nextURI"],@"nextUID":s[@"nextUID"],
        @"controlRevision":s[@"controlRevision"],@"deadline":@(deadline),
        @"baselineMetadata":baseline[@"currentMetadata"],@"currentMetadata":queue[@"currentMetadata"],
        @"timingBefore":before,@"timingAfter":after};
    NSArray *pair=[SGPair(s) copy];
    const NSUInteger generation=_generation,requestID=++_requestID;
    _pending=YES;_responseReceived=NO;_deadline=deadline;
    __weak typeof(self) weak=self;
    _manualQueueOutgoingSubmitter(candidate,^(NSDictionary *result){
        dispatch_async(dispatch_get_main_queue(),^{typeof(self) self=weak;
            if(!self||generation!=self->_generation||requestID!=self->_requestID)return;
            self->_pending=NO;self->_responseReceived=YES;
            NSDictionary *fresh=self->_snapshot();
            if([SGPair(fresh) isEqual:pair]&&SGCurrentRefreshIdentityMatches(self->_firstRefreshReceipt,fresh)){
                NSMutableDictionary *reported=[evidence mutableCopy];
                reported[@"outgoingTrackInfo"]=result?:@{@"reason":@"manual-queue-outgoing-result-unavailable"};
                [self recordInheritedQueueReplayState:state evidence:reported];
            }
            [self tick];
        });
    });
    return YES;
}

- (void)readbackInheritedQueueReplayAfterAckAt:(double)ackAt generation:(NSUInteger)generation {
    NSUInteger readID=++_requestID;_diagnosticInheritedQueueReplayState=@"readback-pending";
    _responseReceived=NO;_deadline=ackAt+8;__weak typeof(self)weak=self;
    id<SGAutoDJNativeLifetime>life=[_transport callSingle:SGPlayerService method:@"GetQueue" payload:NSData.data onResponse:^(NSData *data){
        NSData *raw=[data isKindOfClass:NSData.class]&&data.length<=4*1024*1024?[data copy]:nil;
        dispatch_async(dispatch_get_main_queue(),^{typeof(self)self=weak;
            if(!self||generation!=self->_generation||readID!=self->_requestID||!self->_diagnosticInheritedQueueReplayPending)return;
            self->_lifetime=nil;double readAt=self->_clock();NSDictionary *fresh=self->_snapshot();
            NSString *decodeError=nil;NSDictionary *decoded=raw?SGAutoDJOrderedQueueDecode(raw,SGText(fresh[@"uri"]),SGText(fresh[@"uid"]),&decodeError):nil;
            NSDictionary *next=[decoded[@"nextTracks"]isKindOfClass:NSArray.class]&&[decoded[@"nextTracks"]count]?decoded[@"nextTracks"][0]:nil;
            NSDictionary *target=self->_diagnosticInheritedQueueReplayTarget;
            BOOL samePair=[SGPair(fresh)isEqual:self->_diagnosticInheritedQueueReplayPair]&&
                [self inheritedReplayScopeAllowed:fresh];
            BOOL receiptBound=SGCurrentRefreshIdentityMatches(self->_firstRefreshReceipt,fresh);
            BOOL derivedScopeBound=samePair&&receiptBound&&[fresh[@"enabled"]isEqual:@YES]&&
                [self automaticWanted:fresh]&&[self eligible:fresh]&&[self modeReady:fresh]&&
                SGInheritedQueueModeContextIsOwned(fresh);
            BOOL sameMap=[next[@"uri"]isEqual:target[@"uri"]]&&[next[@"uid"]isEqual:target[@"uid"]]&&
                [next[@"provider"]isEqual:@"queue"]&&[next[@"metadata"]isEqual:target[@"expectedMetadata"]]&&
                [next[@"canonicalMode"]isEqual:@"absent"]&&!next[@"metadata"][SGModeKey]&&!next[@"metadata"][SGTransactionKey];
            NSDictionary *echo=nil;NSString *echoError=nil;
            BOOL timelyRead=raw&&decoded&&isfinite(readAt)&&readAt>=ackAt&&readAt<self->_deadline;
            BOOL freshRead=timelyRead&&samePair&&sameMap;
            BOOL revisionChanged=freshRead&&![decoded[@"queueRevision"]isEqual:self->_diagnosticInheritedQueueReplayRevision];
            if(freshRead)echo=SGAutoDJOrderedQueueMutationEcho(self->_diagnosticInheritedQueueReplayBeforeWire,raw,
                SGText(fresh[@"uri"]),SGText(fresh[@"uid"]),target,self->_diagnosticInheritedQueueReplayRevision,&echoError);
            BOOL exactEcho=[echo[@"echoed"]isEqual:@YES];
            NSString *derivedError=nil;NSDictionary *derivedComparison=nil;
            if(timelyRead&&derivedScopeBound&&!exactEcho)
                derivedComparison=SGAutoDJOrderedQueueDerivedReplayComparison(self->_diagnosticInheritedQueueReplayBeforeWire,raw,
                    SGText(fresh[@"uri"]),SGText(fresh[@"uid"]),SGText(target[@"uri"]),SGText(target[@"uid"]),
                    self->_diagnosticInheritedQueueReplayRevision,self->_plan,&derivedError);
            self->_diagnosticInheritedQueueReplayPending=NO;self->_pending=NO;self->_responseReceived=YES;
            NSMutableDictionary *proof=[@{@"beforeAcceptedGeneration":self->_diagnosticInheritedQueueReplayBeforeAcceptedGeneration?:@0,
                @"beforeReceivedAt":@(self->_diagnosticInheritedQueueReplayReceivedAt),@"readGeneration":@(readID),@"readReceivedAt":@(readAt),
                @"captureID":@(self->_diagnosticInheritedQueueReplayGeneration),@"pairBinding":self->_diagnosticInheritedQueueReplayPair?:@[],
                @"revisionBefore":self->_diagnosticInheritedQueueReplayRevision?:@"",@"revisionAfter":decoded[@"queueRevision"]?:@"",
                @"exactPair":@(samePair&&receiptBound),@"incomingMapUnchanged":@(sameMap),@"exactUnchangedQueue":@(exactEcho),
                @"currentUnchanged":@(exactEcho),@"currentOccurrenceUnchanged":@(exactEcho||derivedComparison!=nil),
                @"semanticQueuePreserved":@([derivedComparison[@"compared"]isEqual:@YES]),
                @"derivedChangedCurrentKeys":derivedComparison[@"changedCurrentKeys"]?:@[],
                @"derivedChangedNextKeys":derivedComparison[@"changedNextKeys"]?:@[],
                @"derivedChangedFieldCount":derivedComparison[@"changedFieldCount"]?:@0,
                @"opaqueRowsAndOrderVerified":@([echo[@"targetOpaqueFieldsVerified"]isEqual:@YES]||
                    ([derivedComparison[@"opaqueFieldsPreserved"]isEqual:@YES]&&[derivedComparison[@"rowOrderPreserved"]isEqual:@YES])),
                @"semanticComparison":derivedComparison?:@{},
                @"rendererVerified":@NO,@"incomingModeLeaseReady":@NO} mutableCopy];
            proof[@"plannedTimingEchoVerified"]=@([derivedComparison[@"plannedTimingEchoVerified"]isEqual:@YES]);
            [proof addEntriesFromDictionary:self->_diagnosticInheritedQueueReplayBeforeWireEvidence?:@{}];
#if SG_DRIVER
            [proof addEntriesFromDictionary:SGCaptureInheritedReplayWire(@"after",raw)];
#endif
            NSString *state=@"no-op-replay-unknown";
            if(!raw)proof[@"reason"]=@"readback-unavailable";
            else if(!timelyRead)proof[@"reason"]=decodeError?:@"readback-stale-or-expired";
            else if(!samePair||!receiptBound)proof[@"reason"]=@"pair-or-receipt-changed";
            else if(derivedComparison){
                state=[derivedComparison[@"changedFieldCount"]unsignedIntegerValue]?
                    @"no-op-replay-derived-fields-preserved":@"no-op-replay-semantically-preserved";
                proof[@"reason"]=[derivedComparison[@"changedFieldCount"]unsignedIntegerValue]?
                    @"only-exact-captured-derived-fields-changed":@"metadata-entry-order-only";
            }
            else if(!sameMap||![echo[@"echoed"]isEqual:@YES])proof[@"reason"]=derivedScopeBound?(derivedError?:echoError?:@"derived-comparison-rejected"): @"control-context-or-ownership-changed";
            else if(!echo)proof[@"reason"]=echoError?:decodeError?:@"echo-mismatch";
            else if(!revisionChanged){state=@"no-op-deduplicated";proof[@"reason"]=@"queue-revision-unchanged";}
            else state=@"no-op-replay-echoed";
            [self recordInheritedQueueReplayState:state evidence:proof];
            if(![self retainOutgoingAfterManualReplay:fresh queue:decoded evidence:proof state:state now:readAt])
                [self tick];
        });
    }];
    if(generation==_generation&&readID==_requestID&&_diagnosticInheritedQueueReplayPending)_lifetime=life;
}

- (NSDictionary *)automaticStatus {
    NSMutableDictionary *current=[_autoCurrent mutableCopy]?:[NSMutableDictionary dictionary];[current removeObjectForKey:@"entryConstraint"];if(current[@"plan"]){NSMutableDictionary*p=[current[@"plan"]mutableCopy];[p removeObjectForKey:@"recipe"];current[@"plan"]=p;}
    if(_autoEntryConstraint){current[@"earliestExitSourceSeconds"]=@(_autoEntryConstraint.earliestExitSourceSeconds);current[@"incomingEndSourceSeconds"]=@(_autoEntryConstraint.incomingEndSourceSeconds);current[@"minimumSoloSeconds"]=@(_autoEntryConstraint.minimumSoloSeconds);}
    NSMutableDictionary *candidate=[[_futurePair status]mutableCopy]?:[NSMutableDictionary dictionary];[candidate removeObjectForKey:@"entryConstraint"];if(_futurePlan){NSMutableDictionary*p=[_futurePlan mutableCopy];[p removeObjectForKey:@"recipe"];candidate[@"plan"]=p;}
    return @{@"active":@(_autoActive),@"draining":@(_autoDraining),@"recommendationsWhileDraining":@(_autoDrainRecommendationScope!=nil),@"pending":@(_autoPending),@"current":current,@"candidate":candidate,@"claims":[_autoClaims status]?:@{},@"orphanKeys":@(_autoOrphans.count),@"protectionFault":@(_autoFault),@"detail":_autoDetail?:@"",@"sourceConsumptionVerified":@NO
#if SG_DRIVER
        ,@"queueEditDrainEvidence":_queueEditDrainEvidence?:@{}
#endif
    };
}
- (void)automaticTick:(NSDictionary *)s now:(double)now {
    if(!_autoActive)return;
    [self observeInheritedManualTransition:s now:now];
    if(_restoreNeeded&&_ownedRecipe){[self automaticStopForControl:@"Current transition cancellation requires cleanup"];[self restoreIfOwned:s];return;}
    if(_firstRefreshCleanupPending)return;
    if(_diagnosticInheritedQueueReplayPending){
        if(!isfinite(now)||now>=_deadline){++_timeouts;[self cancelWork];}
        return;
    }
    // Natural promotion can end the original native receipt while AutoDJ stays
    // ON. Retire only that immutable receipt through the proof-only Core path,
    // and only at an idle transport boundary; lease ledgers remain independent.
    if([self submitNaturalSourceEndProofIfIdle:s now:now allowDrainOwnedExclusive:NO])return;
    if(_autoPending)return;
    if(_autoFault){_autoDetail=@"Protection masks require repair; native fallback preserved";return;}
    if((_firstPairStaging||_firstPairModeReleasePending||_firstPairStageFailed)&&![_firstRefreshBinding isEqual:SGPair(s)]){
        _firstPairStaging=NO;_firstPairModeReleasePending=NO;_firstPairStageFailed=NO;
    }
    // automaticPreflight may already have promoted this A/B occurrence into
    // lookahead while `_observed` still reflects the pre-ACK player projection.
    // In that state the first-refresh branch below returns until observation,
    // so refresh the latch from the exact clean native current map before that
    // branch. Never use a merged/player-only map to satisfy this first echo.
    if([_firstRefreshState isEqual:@"preparing-first-A-B"] &&
       [_firstRefreshBinding isEqual:SGPair(s)] && [_ownedOccurrence isEqual:SGOccurrence(s)] &&
       _autoCurrent && [_autoCurrent[@"out"][0] isEqual:s[@"uri"]] &&
       [_autoCurrent[@"out"][1] isEqual:s[@"uid"]] &&
       [_autoCurrent[@"in"][0] isEqual:s[@"nextURI"]] &&
       [_autoCurrent[@"in"][1] isEqual:s[@"nextUID"]]) {
        if(!_firstRefreshDeadline)_firstRefreshDeadline=fmin(_firstPairDeadline>0?_firstPairDeadline:now+8.0,now+8.0);
        NSDictionary *nativeCurrent=SGFreshOrderedCurrentMap(s,now);
#if SG_DRIVER
        if(_acknowledged&&_ownedRecipe)
            [self recordFirstRefreshMapEvidence:@"post-ack-ordered-read" snapshot:s now:now map:nativeCurrent];
#endif
        _observed=_acknowledged&&_ownedRecipe&&_ownedObserved&&nativeCurrent&&
            [nativeCurrent[SGRecipeKey] isEqual:_ownedRecipe]&&!nativeCurrent[SGTransactionKey];
    }
    if(_firstPairModeReleasePending){
        BOOL awaitingModeEcho=[_firstRefreshState isEqual:@"first-A-B-releasing-mode"];
        if((![_firstRefreshState isEqual:@"native-refresh-completed"]&&!awaitingModeEcho)||
           !_firstRefreshReceipt||_firstRefreshUnknown||_firstRefreshCleanupUnknown||
           !SGCurrentRefreshIdentityMatches(_firstRefreshReceipt,s)||
           ![_firstRefreshBinding isEqual:SGPair(s)]||![_ownedOccurrence isEqual:SGOccurrence(s)]){
            _firstPairModeReleasePending=NO;_firstPairStageFailed=YES;_firstRefreshState=@"first-A-B-fallback";
            _firstRefreshResult=@{@"fallback":@YES,@"reason":@"first-pair-release-precondition-changed"};return;
        }
        // C0 can invalidate the ordered queue row after applying its receipt.
        // Never fall back to the player projection here: hold B's mode until a
        // new exact A/B queue witness proves A still owns this recipe and B is
        // still the original absent-mode occurrence. The priority window lets
        // the adapter reacquire that read without admitting another mutation.
        NSDictionary *currentMap=SGFreshOrderedCurrentMap(s,now);
        NSDictionary *nextRow=SGFreshOrderedNextRow(s,now);
        BOOL inheritedModeHold=_inheritedManualModeHoldPair&&[_inheritedManualModeHoldPair isEqual:_firstRefreshBinding];
        if(!nextRow&&inheritedModeHold)nextRow=SGFreshInheritedQueueNextRow(s,now);
        NSDictionary *nextMap=nextRow[@"metadata"];
        if(!currentMap||!nextRow){
            if(!_firstPairReleaseDeadline)_firstPairReleaseDeadline=now+3.0;
            if(awaitingModeEcho&&_deadline>now)_firstPairReleaseDeadline=fmax(_firstPairReleaseDeadline,_deadline+3.0);
            if(now>=_firstPairReleaseDeadline){
                _firstPairModeReleasePending=NO;_firstPairStageFailed=YES;_firstRefreshState=@"first-A-B-fallback";
                _firstRefreshResult=@{@"fallback":@YES,@"reason":@"first-pair-release-proof-deadline"};return;
            }
            _autoDetail=@"Waiting for fresh same-pair queue proof before releasing incoming mode";return;
        }
        BOOL exactIncoming=[nextRow[@"uri"]isEqual:s[@"nextURI"]]&&[nextRow[@"uid"]isEqual:s[@"nextUID"]];
        BOOL absentIncoming=[nextRow[@"canonicalMode"]isEqual:@"absent"]&&!nextMap[SGModeKey]&&!nextMap[SGTransactionKey];
        BOOL cleanAutoIncoming=[nextRow[@"canonicalMode"]isEqual:@"auto"]&&[nextMap[SGModeKey]isEqual:@"auto"]&&!nextMap[SGTransactionKey];
        NSString *queuedNonce=[nextMap[SGTransactionKey] isKindOfClass:NSString.class]?nextMap[SGTransactionKey]:nil;
        BOOL ownModeTransaction=awaitingModeEcho&&_modeOperation&&
            [_modeOperation[@"kind"]isEqual:@"set"]&&
            [_modeOperation[@"sessionID"]isEqual:s[@"sessionID"]]&&[_modeOperation[@"contextURI"]isEqual:s[@"contextURI"]]&&
            [_modeOperation[@"uri"]isEqual:s[@"nextURI"]]&&[_modeOperation[@"uid"]isEqual:s[@"nextUID"]]&&
            [_metadataKind isEqual:@"mode-set"]&&[_metadataToken isKindOfClass:NSString.class]&&_metadataToken.length&&
            [queuedNonce isEqual:_metadataToken]&&[nextMap[SGModeKey]isEqual:@"auto"];
        if(![_ownedRecipe isEqual:currentMap[SGRecipeKey]]||currentMap[SGTransactionKey]||!exactIncoming||
           (!awaitingModeEcho&&(_firstPairIncomingWasAuto?!SGIncomingAlreadyAuto(nextRow,s,now):!absentIncoming))||
           (awaitingModeEcho&&nextMap[SGModeKey]&&!cleanAutoIncoming&&!ownModeTransaction)||
           (awaitingModeEcho&&nextMap[SGTransactionKey]&&!ownModeTransaction)){
            _firstPairModeReleasePending=NO;_firstPairStageFailed=YES;_firstRefreshState=@"first-A-B-fallback";
            _firstRefreshResult=@{@"fallback":@YES,@"reason":@"first-pair-release-precondition-changed"};return;
        }
        SGAutoDJModeLeaseReadiness readiness=[_modes readinessForTrack:SGLeaseTrack(s,YES)];
        if(inheritedModeHold){
            NSDictionary *before=_firstRefreshResult[@"cachedControllerBeforeRefresh"];
            NSDictionary *after=_firstRefreshResult[@"cachedControllerAfterRefresh"];
            NSDictionary *receipt=SGCurrentRefreshReceipt(_firstRefreshReceipt);
            NSDictionary *parent=SGInheritedParentContextProof(s);
            BOOL receiptFlags=receipt&&[_firstRefreshResult[@"nativeReceipt"]isEqual:_firstRefreshReceipt]&&
                SGCurrentRefreshIdentityMatches(_firstRefreshResult,s)&&
                SGInheritedQueueModeControllerFlag(before,s)&&SGInheritedQueueModeControllerFlag(after,s);
            BOOL holdValid=parent&&[_inheritedManualModeHoldProof isEqual:parent]&&
                [_inheritedManualModeHoldPair isEqual:SGPair(s)]&&receiptFlags&&
                [currentMap[SGModeKey]isEqual:@"auto"]&&[nextRow[@"provider"]isEqual:@"queue"]&&
                [nextRow[@"structurallyComplete"]isEqual:@YES]&&[nextRow[@"initialSegment"]isEqual:@YES]&&
                [nextRow[@"uri"]isEqual:s[@"nextURI"]]&&[nextRow[@"uid"]isEqual:s[@"nextUID"]]&&
                [nextRow[@"canonicalMode"]isEqual:@"absent"]&&![nextMap[SGModeKey]isEqual:@"auto"]&&
                !nextMap[SGModeKey]&&!nextMap[SGTransactionKey]&&!_modeOperation&&!_metadataToken&&
                ![_modes priorModeForOwnedTrack:SGLeaseTrack(s,YES)]&&
                readiness!=SGAutoDJModeLeaseReady&&readiness!=SGAutoDJModeLeaseVeto;
            if(!holdValid){
                _firstPairModeReleasePending=NO;_firstPairStaging=NO;_firstPairStageFailed=YES;
                _firstRefreshState=@"first-A-B-fallback";
                _firstRefreshResult=@{@"fallback":@YES,@"reason":@"inherited-context-owner-or-controller-proof-changed"};
                _autoDetail=@"Inherited queue owner proof changed; no incoming mode write was sent";return;
            }
            _firstPairModeReleasePending=NO;_firstPairStaging=NO;
            _firstRefreshState=@"first-A-B-inherited-queue-mode";
            _firstRefreshResult=@{@"inheritedQueueModeExperiment":@{@"admitted":@YES,@"samePair":@YES,
                @"incomingModeWriteSuppressed":@YES,@"incomingModeLeaseReady":@NO,
                @"rawQueueFlagKnownBefore":before[@"rawQueueAdmissionFlagKnown"],
                @"rawQueueFlagBefore":before[@"rawQueueAdmissionFlag"],
                @"rawQueueFlagKnownAfter":after[@"rawQueueAdmissionFlagKnown"],
                @"rawQueueFlagAfter":after[@"rawQueueAdmissionFlag"]}};
            _diagnosticInheritedQueueReplayRequested=YES;
            _autoDetail=@"First A/B recipe retained inherited parent AutoDJ; no incoming mode lease was created";
            [self beginInheritedQueueReplay:s now:now];
            return;
        }
#if SG_DRIVER
        BOOL inheritedModeRequested=_diagnosticInheritedQueueModeRequested&&
            [_diagnosticInheritedQueueModeRequestPair isEqual:_firstRefreshBinding];
        if(inheritedModeRequested){
            NSDictionary *identity=SGInheritedQueueModeIdentity(s);
            NSDictionary *before=_firstRefreshResult[@"cachedControllerBeforeRefresh"];
            NSDictionary *after=_firstRefreshResult[@"cachedControllerAfterRefresh"];
            NSDictionary *receipt=SGCurrentRefreshReceipt(_firstRefreshReceipt);
            BOOL receiptFlags=receipt&&[_firstRefreshResult[@"nativeReceipt"]isEqual:_firstRefreshReceipt]&&
                SGCurrentRefreshIdentityMatches(_firstRefreshResult,s)&&
                SGInheritedQueueModeControllerFlag(before,s)&&SGInheritedQueueModeControllerFlag(after,s);
            BOOL inheritedGate=[s[@"diagnosticInheritedQueueMode"]isEqual:@YES]&&
                [identity isEqual:_diagnosticInheritedQueueModeIdentity]&&
                [_firstRefreshBinding isEqual:SGPair(s)]&&SGInheritedQueueModeContextIsOwned(s)&&
                receiptFlags&&[currentMap[SGModeKey]isEqual:@"auto"]&&
                [nextRow[@"provider"]isEqual:@"queue"]&&
                [nextRow[@"providerPolicy"]isEqual:@"manual-current-pair-experiment"]&&
                [nextRow[@"complete"]isEqual:@YES]&&[nextRow[@"canonicalMode"]isEqual:@"absent"]&&
                !nextMap[SGModeKey]&&!nextMap[SGTransactionKey]&&
                !_modeOperation&&!_metadataToken&&
                ![_modes priorModeForOwnedTrack:SGLeaseTrack(s,YES)]&&
                readiness!=SGAutoDJModeLeaseReady&&readiness!=SGAutoDJModeLeaseVeto;
            if(!inheritedGate){
                _diagnosticInheritedQueueModeBlocked=YES;_diagnosticInheritedQueueModePair=[_firstRefreshBinding copy];
                _firstPairModeReleasePending=NO;_firstPairStaging=NO;_firstPairStageFailed=YES;
                _firstRefreshState=@"first-A-B-fallback";
                NSMutableDictionary *result=[_firstRefreshResult mutableCopy]?:[NSMutableDictionary dictionary];
                result[@"inheritedQueueModeExperiment"]=@{@"admitted":@NO,@"reason":@"inherited-queue-mode-gates-changed",
                    @"incomingModeWriteSuppressed":@YES,@"incomingModeLeaseReady":@NO};
                _firstRefreshResult=[result copy];
                _autoDetail=@"Inherited queue mode experiment failed closed; no incoming mode write was sent";
                return;
            }
            _diagnosticInheritedQueueModeAdmitted=YES;_diagnosticInheritedQueueModePair=[_firstRefreshBinding copy];
            _firstPairModeReleasePending=NO;_firstPairStaging=NO;
            _firstRefreshState=@"first-A-B-inherited-mode-experiment";
            NSMutableDictionary *result=[_firstRefreshResult mutableCopy]?:[NSMutableDictionary dictionary];
            result[@"inheritedQueueModeExperiment"]=@{@"admitted":@YES,@"samePair":@YES,
                @"incomingModeWriteSuppressed":@YES,@"incomingModeLeaseReady":@NO,
                @"rawQueueFlagKnownBefore":before[@"rawQueueAdmissionFlagKnown"],
                @"rawQueueFlagBefore":before[@"rawQueueAdmissionFlag"],
                @"rawQueueFlagKnownAfter":after[@"rawQueueAdmissionFlagKnown"],
                @"rawQueueFlagAfter":after[@"rawQueueAdmissionFlag"]};
            _firstRefreshResult=[result copy];
            _autoDetail=@"A-only recipe admitted with exact inherited queue mode; no B mode lease was created";
            if(_diagnosticInheritedQueueReplayRequested&&[s[@"diagnosticInheritedQueueReplay"]isEqual:@YES])
                [self beginInheritedQueueReplay:s now:now];
            return;
        }
#endif
        if(awaitingModeEcho){
            if(cleanAutoIncoming&&readiness==SGAutoDJModeLeaseReady){_firstPairModeReleasePending=NO;_firstPairStaging=NO;_firstRefreshState=@"first-A-B-mode-ready";}
            else if(ownModeTransaction){_autoDetail=@"Waiting for the owned incoming mode transaction to settle";return;}
            else{_autoDetail=@"Waiting for the receipt-bound incoming mode echo";return;}
        }else if(_firstPairIncomingWasAuto){
            // An already authoritative B needs no mode mutation. The fresh
            // ordered row above proves it is still the same clean auto row.
            _firstPairModeReleasePending=NO;_firstPairStaging=NO;_firstRefreshState=@"first-A-B-mode-ready";
        }else if(readiness==SGAutoDJModeLeaseVeto){
            _firstPairModeReleasePending=NO;_firstPairStageFailed=YES;_firstRefreshState=@"first-A-B-fallback";
            _firstRefreshResult=@{@"fallback":@YES,@"reason":@"first-pair-release-precondition-changed"};return;
        }
        else if(readiness==SGAutoDJModeLeaseReady){_firstPairModeReleasePending=NO;_firstPairStaging=NO;_firstRefreshState=@"first-A-B-mode-ready";}
        else if(!_pending){
            NSString *releaseError=nil;NSDictionary *operation=[_modes nextOperationForIncomingTrack:SGLeaseTrack(s,YES) error:&releaseError];
            if(operation){_firstRefreshState=@"first-A-B-releasing-mode";if(![self beginModeOperation:operation snapshot:s]){_firstPairModeReleasePending=NO;_firstPairStageFailed=YES;_firstRefreshState=@"first-A-B-fallback";}
                else _firstPairReleaseDeadline=_deadline+3.0;
                return;}
            _autoDetail=releaseError?:@"Waiting for the receipt-bound incoming mode release";return;
        }else return;
    }
    if([_firstRefreshState isEqual:@"acceptance-unknown"]&&_firstRefreshUnknownAt>0&&now-_firstRefreshUnknownAt>=2.0){
        _firstRefreshState=@"unknown-cleanup-debt";_firstRefreshResult=@{@"acceptanceUnknown":@YES,@"retryAllowed":@NO,@"reason":@"bounded-first-refresh-cleanup-debt-retained"};
    }
    if(_firstRefreshUnknown||_firstRefreshCleanupUnknown){
        _autoDetail=@"Native refresh outcome is unknown; retaining receipt ownership without new automatic mutations";return;
    }
    if([_firstRefreshState isEqual:@"preparing-first-A-B"]||[_firstRefreshState isEqual:@"first-refresh-pending"]||[_firstRefreshState isEqual:@"acceptance-unknown"]){
        BOOL same=_firstRefreshBinding&&[_firstRefreshBinding isEqual:SGPair(s)]&&
            _autoCurrent&&[_autoCurrent[@"out"][0]isEqual:s[@"uri"]]&&[_autoCurrent[@"out"][1]isEqual:s[@"uid"]];
        if(!same){
            if(_firstRefreshPending)[self markFirstRefreshUnknownAt:now reason:@"first-A-B-binding-changed-after-admission"];
            _firstRefreshState=_firstRefreshUnknown?@"acceptance-unknown":@"first-A-B-fallback";
            _firstRefreshResult=@{@"fallback":@(!_firstRefreshUnknown),@"acceptanceUnknown":@(_firstRefreshUnknown),@"reason":@"first-A-B-binding-changed"};
            if(_firstRefreshUnknown)return;
        }else if(_firstRefreshUnknown){
            // An admitted native callback has no retryable receipt. Hold future
            // writes until its owner/cleanup is resolved; playback remains native.
            _autoDetail=@"First current refresh outcome is unknown; preserving native fallback and cleanup ownership";return;
        }else if(_firstRefreshPending){
            if(now>=_firstRefreshDeadline){[self markFirstRefreshUnknownAt:now reason:@"first-refresh-callback-deadline"];return;}
            return;
        }else if([_firstRefreshState isEqual:@"preparing-first-A-B"]){
            NSDictionary *currentMap=SGRecipeCurrentMap(s,now);
            BOOL observed=_ownedRecipe&&_acknowledged&&_observed&&_ownedObserved&&
                [_ownedRecipe isEqual:currentMap[SGRecipeKey]]&&!currentMap[SGTransactionKey];
            if(observed){
                if(!_firstRefreshDeadline)_firstRefreshDeadline=fmin(_firstPairDeadline>0?_firstPairDeadline:now+8.0,now+8.0);
                NSString *candidateError=nil;
                NSDictionary *candidate=[self currentRecipeRefreshCandidateWithError:&candidateError];
                NSDictionary *bounds=candidate[@"sourceBounds"],*queue=candidate[@"orderedQueueWitness"];
                NSDictionary *boundIdentity=bounds[@"identity"];
                NSArray *queueRows=queue[@"nextTracks"];
                NSDictionary *firstRow=queueRows.count&&[queueRows[0]isKindOfClass:NSDictionary.class]?queueRows[0]:nil;
                NSArray *queueBinding=@[s[@"sessionID"]?:NSNull.null,s[@"contextURI"]?:NSNull.null,
                    s[@"playbackID"]?:NSNull.null,s[@"uri"]?:NSNull.null,s[@"uid"]?:NSNull.null,
                    s[@"controlRevision"]?:NSNull.null];
                double queueAt=[queue[@"receivedAt"]doubleValue],expires=fmin([candidate[@"admissionExpiresAt"]doubleValue],
                    fmin([bounds[@"expiresAt"]doubleValue],queueAt+1.0));
                NSDictionary *plan=_plan;
                double startA=[plan[@"startAms"]doubleValue]/1000.,startB=[plan[@"startBms"]doubleValue]/1000.;
                double span=[plan[@"durationMs"]doubleValue]/1000.;
                if([plan[@"isBeatmatched"]boolValue])span*=[plan[@"speedB"]doubleValue]/[plan[@"speedA"]doubleValue];
                BOOL planProof=[plan[@"recipe"]isEqual:_ownedRecipe]&&[plan[@"sourceDurationToken"]isEqual:bounds[@"token"]]&&
                    isfinite(startA)&&isfinite(startB)&&isfinite(span)&&span>0&&startA>=[s[@"position"]doubleValue]+2&&
                    startA+[plan[@"durationMs"]doubleValue]/1000. <=[bounds[@"outgoingSeconds"]doubleValue]&&
                    startB+span<=[bounds[@"incomingSeconds"]doubleValue];
                NSDictionary *inheritedManualRow=SGFreshInheritedQueueNextRow(s,now);
                BOOL exactInheritedManualRow=inheritedManualRow&&[inheritedManualRow isEqual:firstRow]&&
                    [candidate[@"inheritedParentContextProof"] isEqual:SGInheritedParentContextProof(s)];
                BOOL proof=[bounds[@"token"] isKindOfClass:NSString.class]&&[bounds[@"token"]length]&&
                    [bounds[@"expiresAt"] isKindOfClass:NSNumber.class]&&[bounds[@"expiresAt"]doubleValue]>now&&
                    [bounds[@"issuedAt"] isKindOfClass:NSNumber.class]&&[bounds[@"issuedAt"]doubleValue]<=now&&
                    [bounds[@"outgoingSeconds"] doubleValue]>0&&[bounds[@"incomingSeconds"] doubleValue]>0&&
                    [boundIdentity[@"sessionID"]isEqual:s[@"sessionID"]]&&[boundIdentity[@"contextURI"]isEqual:s[@"contextURI"]]&&
                    [boundIdentity[@"playbackID"]isEqual:s[@"playbackID"]]&&[boundIdentity[@"uri"]isEqual:s[@"uri"]]&&
                    [boundIdentity[@"uid"]isEqual:s[@"uid"]]&&[boundIdentity[@"nextURI"]isEqual:s[@"nextURI"]]&&
                    [boundIdentity[@"nextUID"]isEqual:s[@"nextUID"]]&&[boundIdentity[@"controlRevision"]isEqual:s[@"controlRevision"]]&&
                    [queue[@"boundIdentity"]isEqual:queueBinding]&&[queue[@"acceptedGeneration"]unsignedLongLongValue]>0&&
                    isfinite(queueAt)&&queueAt<=now&&now-queueAt<=1.0&&isfinite(expires)&&expires>now&&
                    planProof&&[candidate[@"recipe"]isEqual:_ownedRecipe]&&[candidate[@"metadata"]isEqual:SGFreshOrderedCurrentMap(s,now)]&&
                    [firstRow[@"uri"]isEqual:s[@"nextURI"]]&&[firstRow[@"uid"]isEqual:s[@"nextUID"]]&&
                    [firstRow[@"initialSegment"]isEqual:@YES]&&
                    ([firstRow[@"complete"]isEqual:@YES]||exactInheritedManualRow||[SGFreshOrderedNextRow(s,now) isEqual:firstRow]);
                if(candidate&&proof&&_currentRecipeRefreshSubmitter&&now<_firstRefreshDeadline){
#if SG_DRIVER
                    if([candidate[@"consumedModeExperiment"] isEqual:@YES]){
                        if(_diagnosticConsumedModeAttempted&&[_diagnosticConsumedModeBinding isEqual:_firstRefreshBinding]){
                            _firstPairStageFailed=YES;_firstPairStaging=NO;_firstPairModeReleasePending=NO;
                            _firstRefreshState=@"first-A-B-fallback";
                            _firstRefreshResult=@{@"fallback":@YES,@"reason":@"consumed-mode-experiment-already-attempted"};return;
                        }
                        _diagnosticConsumedModeAttempted=YES;_diagnosticConsumedModeBinding=[_firstRefreshBinding copy];
                    }
#endif
                    NSMutableDictionary *input=[candidate mutableCopy];
                    input[@"runtimeBinding"]=_firstRefreshBinding;
                    input[@"runtimeGeneration"]=@(_generation);
                    input[@"capturedAt"]=@(now);
                    input[@"admissionExpiresAt"]=@(fmin(expires,fmin(now+.8,_firstRefreshDeadline)));
                    input[@"plan"]=plan;
                    NSDictionary *immutable=[input copy];NSArray *binding=[_firstRefreshBinding copy];NSUInteger token=++_firstRefreshGeneration;
#if SG_DRIVER
                    if([immutable[@"diagnosticInheritedQueueMode"]isEqual:@YES]){
                        _diagnosticInheritedQueueModeRequested=YES;
                        _diagnosticInheritedQueueModeRequestPair=[binding copy];
                        _diagnosticInheritedQueueModeIdentity=SGInheritedQueueModeIdentity(s);
                    }
                    if([immutable[@"diagnosticInheritedQueueReplay"]isEqual:@YES])
                        _diagnosticInheritedQueueReplayRequested=YES;
#endif
                    _firstRefreshOwnedRecipe=[candidate[@"recipe"] copy];
                    id priorRecipe=_priorValues[SGRecipeKey];_firstRefreshPriorRecipe=priorRecipe?[priorRecipe copy]:NSNull.null;
                    _firstRefreshPending=YES;_firstRefreshState=@"first-refresh-pending";
                    __weak typeof(self) weak=self;
                    _currentRecipeRefreshSubmitter(immutable,^(NSDictionary *result){
                        dispatch_async(dispatch_get_main_queue(),^{
                        typeof(self) self=weak;if(!self||token!=self->_firstRefreshGeneration)return;
                        self->_firstRefreshPending=NO;NSDictionary *fresh=self->_snapshot();double completed=self->_clock();
                        NSNumber *control=SGCanonicalEpoch(fresh,@"controlRevision");
                        if([immutable[@"restoration"]isEqual:@YES]){
                            [self completeFirstRefreshCleanup:result candidate:immutable];[self tick];return;
                        }
                        NSDictionary *answer=[result isKindOfClass:NSDictionary.class]?result:@{};
                        double captured=[immutable[@"capturedAt"]doubleValue],admissionExpires=[immutable[@"admissionExpiresAt"]doubleValue];
                        NSDictionary *freshCurrent=SGFreshOrderedCurrentMap(fresh,completed);
                        BOOL exact=[binding isEqual:SGPair(fresh)]&&[self->_ownedRecipe isEqual:immutable[@"recipe"]]&&
                            [self->_ownedOccurrence isEqual:SGOccurrence(fresh)]&&
                            freshCurrent&&[self->_ownedRecipe isEqual:freshCurrent[SGRecipeKey]]&&!freshCurrent[SGTransactionKey]&&
                            self->_generation==[immutable[@"runtimeGeneration"]unsignedIntegerValue]&&control&&
                            [control isEqual:immutable[@"controlRevision"]]&&[fresh[@"enabled"]isEqual:@YES]&&
                            ![answer[@"heldCoreEvidenceStale"]isEqual:@YES]&&
                            [immutable[@"capturedAt"]isKindOfClass:NSNumber.class]&&[immutable[@"admissionExpiresAt"]isKindOfClass:NSNumber.class]&&
                            isfinite(completed)&&isfinite(captured)&&isfinite(admissionExpires)&&captured>=0&&
                            completed>=captured&&completed<admissionExpires;
                        BOOL invoked=[answer[@"invoked"]isEqual:@YES]||[answer[@"nativeCallInvoked"]isEqual:@YES];
                        BOOL nativeCompleted=[answer[@"originalNativeRefreshCompleted"]isEqual:@YES]||[answer[@"nativeReturnCompleted"]isEqual:@YES];
                        BOOL unknown=[answer[@"acceptanceUnknown"]isEqual:@YES]||(invoked&&!nativeCompleted);
                        BOOL stagedReceipt=[answer[@"receiptApplied"]isEqual:@YES];
                        BOOL echoed=SGCurrentRefreshIdentityMatches(answer,immutable);
                        NSDictionary *receipt=SGCurrentRefreshReceipt(answer[@"nativeReceipt"]);
                        BOOL boundReceipt=receipt&&echoed&&SGCurrentRefreshIdentityMatches(receipt,immutable)&&
                            [answer[@"receiptIdentityVerified"]isEqual:@YES]&&
                            (!self->_firstRefreshReceipt||[self->_firstRefreshReceipt isEqual:receipt]);
                        BOOL applied=invoked&&nativeCompleted&&!unknown&&stagedReceipt&&boundReceipt;
                        SGRecordMixEvent(immutable,@"activation",unknown?@"unknown":(applied&&exact)?@"applied":
                            applied?@"applied-after-playback-changed":@"unconfirmed",answer[@"reason"],immutable[@"plan"]);
                        // Native ownership follows the submitted origin, not the
                        // current Main snapshot. A late applied receipt still
                        // needs cleanup even when its A/B activation is stale.
                        if(boundReceipt&&(applied||unknown))self->_firstRefreshReceipt=receipt;
                        if(applied){self->_firstRefreshCleanupDebt=YES;self->_firstRefreshCleanupUnknown=NO;
                            self->_firstRefreshUnknown=NO;self->_firstRefreshCleanupBlockedReason=nil;
                            self->_firstRefreshCleanupAttemptEvidence=nil;self->_firstRefreshCleanupRetryAt=0;}
                        self->_firstRefreshResult=[answer copy];
#if SG_DRIVER
                        NSMutableDictionary *guardEvidence=[NSMutableDictionary dictionary];
                        for(NSString *key in @[@"reason",@"trustedCurrentModePresent",@"trustedCurrentModeAuto",@"guardPassed",@"guardControlMatches",@"invoked",@"originalNativeRefreshCompleted",@"receiptApplied",@"heldCoreCurrentMapObservation"])
                            if(answer[key])guardEvidence[key]=answer[key];
                        NSMutableDictionary *all=[self->_firstRefreshEvidence mutableCopy]?:[NSMutableDictionary dictionary];
                        all[@"core-admission-result"]=[guardEvidence copy];self->_firstRefreshEvidence=[all copy];
#endif
                        BOOL rejectedReadOnly=!invoked&&!stagedReceipt&&[answer[@"invoked"]isEqual:@NO]&&
                            [answer[@"acceptanceUnknown"]isEqual:@NO]&&[answer[@"retryAllowed"]isEqual:@YES]&&echoed;
                        if(unknown||(!applied&&!rejectedReadOnly)){
                            NSDictionary *diagnostic=self->_firstRefreshResult;
                            [self markFirstRefreshUnknownAt:completed reason:unknown?@"native-refresh-outcome-unknown":@"native-refresh-receipt-unverified"];
                            self->_firstRefreshResult=@{@"acceptanceUnknown":@YES,@"retryAllowed":@NO,
                                @"result":diagnostic?:@{},@"reason":unknown?@"native-refresh-outcome-unknown":@"native-refresh-receipt-unverified"};
                            self->_firstPairStageFailed=YES;self->_firstPairStaging=NO;self->_firstPairModeReleasePending=NO;
                        }else if(applied&&exact){
                            self->_firstRefreshState=@"native-refresh-completed";
                            [self rememberBadgeForPlan:immutable[@"plan"] binding:binding];
                            if (self->_preparedBadge && [self->_preparedBadge[@"recipe"] isEqual:immutable[@"recipe"]]) {
                                NSMutableDictionary *verified=[self->_preparedBadge mutableCopy];
                                verified[@"receipt"]=receipt;
                                verified[@"appliedPlan"]=[immutable[@"plan"] copy];
                                verified[@"generation"]=@(self->_generation);
                                verified[@"requestID"]=@(self->_requestID);
                                self->_preparedBadge=[verified copy];
                            }
                            if(self->_firstPairStaging){
                                self->_firstPairIncomingWasAuto=[immutable[@"incomingModeAlreadyAuto"]isEqual:@YES];
                                self->_firstPairModeReleasePending=YES;self->_firstPairReleaseDeadline=completed+3.0;
                            }
                        }else{
                            if(rejectedReadOnly&&!self->_firstRefreshReceipt){
                                // A late, positively non-invoked result can settle
                                // the provisional unknown hold from invalidation.
                                self->_firstRefreshCleanupDebt=NO;self->_firstRefreshCleanupUnknown=NO;self->_firstRefreshUnknown=NO;
                                self->_firstRefreshCleanupBlockedReason=nil;self->_firstRefreshCleanupAttemptEvidence=nil;
                            }
                            self->_firstRefreshState=@"first-A-B-fallback";self->_firstPairStageFailed=YES;
                            self->_firstPairStaging=NO;self->_firstPairModeReleasePending=NO;
                            self->_firstRefreshResult=@{@"fallback":@YES,@"reason":applied?
                                @"first-A-B-changed-before-refresh-receipt":(answer[@"reason"]?:@"native-refresh-not-applied"),
                                @"result":self->_firstRefreshResult?:@{}};
                        }
                        [self tick];
                        });
                    });
                    return;
                }
            }
            if(_firstRefreshDeadline&&now>=_firstRefreshDeadline){
                NSString *reason=@"native-refresh-adapter-unavailable";
                if(_currentRecipeRefreshSubmitter){
                    BOOL modeConsumed=_ownedModeConsumed&&(!currentMap||!currentMap[SGModeKey]);
                    reason=modeConsumed?@"first-current-outgoing-mode-consumed":@"first-current-proof-unavailable";
                }
                _firstRefreshState=@"first-A-B-fallback";_firstRefreshResult=@{@"fallback":@YES,@"reason":reason};
                if(_firstPairStaging){_firstPairStaging=NO;_firstPairModeReleasePending=NO;_firstPairStageFailed=YES;}
            }else return;
        }
    }
    NSDictionary *supervisor=[self futureSupervisor:s];
    // Promotion is independent from candidate transport; current B/C proof remains
    // in normal Runtime fields while future C/D work owns the one pending slot.
    if([[_futurePair status][@"catalogueReady"]boolValue]){
        NSDictionary *adopt=[_futurePair adoptPromotionWithSupervisor:supervisor now:now];
        if(adopt){NSString*error=nil;
            if(![_autoClaims promoteFuturePairID:_autoCandidateID currentTrack:SGLeaseTrack(s,NO) nextTrack:SGLeaseTrack(s,YES) error:&error]||![self automaticMasks:&error]){[self automaticFailCandidate:error];return;}
            BOOL manualPromotion=[adopt[@"manualInheritedQueuePromotion"]isEqual:@YES];
            NSDictionary *promotedPlan=adopt[@"plan"];
            if(manualPromotion){
                NSMutableDictionary *bound=[promotedPlan mutableCopy];
                bound[@"pairOccurrence"]=SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"]);
                promotedPlan=[bound copy];
            }
            _autoCurrent=@{@"pairID":_autoCandidateID,@"out":adopt[@"outgoingIdentity"],@"in":adopt[@"incomingIdentity"],
                @"plan":promotedPlan,@"inheritedManualQueuePromotion":@(manualPromotion),
                @"sessionID":SGText(s[@"sessionID"]),@"contextURI":SGText(s[@"contextURI"])};
            [self refreshEntryConstraintForSnapshot:s];
            SGRecordMixEvent(s,@"publication",@"future-recipe-adopted",nil,promotedPlan);
            _plan=promotedPlan;_pair=SGPair(s);_ownedOccurrence=SGOccurrence(s);_ownedRecipe=_plan[@"recipe"];
            [self rememberBadgeForPlan:_plan binding:_pair];
            id priorRecipe=[_recipes priorRecipeForOwnedTrack:SGLeaseTrack(s,NO)],priorMode=[_modes priorModeForOwnedTrack:SGLeaseTrack(s,NO)];_priorValues=@{SGRecipeKey:priorRecipe?:NSNull.null,SGModeKey:priorMode?:s[@"metadata"][SGModeKey]?:NSNull.null};
            _acknowledged=YES;_ownedObserved=_observed=NO;_restoreNeeded=NO;_autoCandidateID=nil;_futurePair=nil;_futurePlan=nil;_futureExclusive=NO;_futureCleaning=NO;_autoQueue=nil;
            // The pre-promotion supervisor described A/B. Rebuild it for B/C
            // before admitting the next candidate so its constraint is current.
            supervisor=[self futureSupervisor:s];
        }else if(![_futurePair isWaitingUnderSupervisor:supervisor]){
            BOOL awaitingPromotedQueue=_futureManualPromotionSnapshot&&
                [_futureManualPromotionSnapshot[@"playbackID"]isEqual:s[@"playbackID"]]&&
                [_futureManualPromotionSnapshot[@"controlRevision"]isEqual:s[@"controlRevision"]]&&
                [SGPair(_futureManualPromotionSnapshot)isEqual:SGPair(s)]&&
                isfinite(now)&&now>=_futureManualPromotionAt&&now-_futureManualPromotionAt<=3.0;
            if(awaitingPromotedQueue)return;
            [self automaticFailCandidate:@"Accepted future pair moved without exact promotion"];return;
        }
    }
    // C may retain a different native entry while B is still playing. If
    // C/D was never published, restart ordinary current-pair planning only
    // after the exact catalogue C is CURRENT with a fresh adjacent D.
    if([_autoCurrent[@"inheritedManualQueuePromotion"]isEqual:@YES]&&!_autoCandidateID&&!_futureAction&&
       !_firstRefreshReceipt&&!_firstRefreshCleanupDebt&&!_firstRefreshUnknown&&
       [s[@"position"]doubleValue]>=0&&[s[@"position"]doubleValue]<=10.0&&[self eligible:s]){
        NSDictionary *predecessor=_autoCurrent[@"plan"][@"pairOccurrence"];
        BOOL exactSuccessor=SGAutoDJContextIsCatalogue(SGAutoDJContextKindForURI(s[@"contextURI"]))&&
            [predecessor[@"sessionID"]isEqual:s[@"sessionID"]]&&[predecessor[@"contextURI"]isEqual:s[@"contextURI"]]&&
            [predecessor[@"controlRevision"]isEqual:s[@"controlRevision"]]&&![predecessor[@"playbackID"]isEqual:s[@"playbackID"]]&&
            [predecessor[@"incomingURI"]isEqual:s[@"uri"]]&&[predecessor[@"incomingUID"]isEqual:s[@"uid"]];
        if(exactSuccessor){
            NSDictionary *queue=s[@"orderedQueueWitness"];
            NSDictionary *map=SGFreshOrderedCurrentMap(s,now);
            if(!map)return; // The promoted occurrence can arrive before its queue.
            NSDictionary *next=SGFreshOrderedNextRow(s,now);
            if([queue[@"currentProvider"]isEqual:@"context"]&&[next[@"provider"]isEqual:@"context"]&&
               SGAutoDJRowOriginMatchesContext(map[@"context_uri"],s[@"contextURI"])&&
               SGAutoDJRowOriginMatchesContext(next[@"metadata"][@"context_uri"],s[@"contextURI"])&&
               [SGAutoDJOrderedCurrentPairAdmission(queue,s,now)[@"allowed"]isEqual:@YES]){
                [self automaticStopForControl:@"Preparing a current transition after the catalogue return"];
                return;
            }
        }
    }
    if(_autoCurrent&&!([_autoCurrent[@"out"][0]isEqual:s[@"uri"]]&&[_autoCurrent[@"out"][1]isEqual:s[@"uid"]])){
        [_autoClaims retireCurrentPairID:_autoCurrent[@"pairID"] error:NULL];NSString*error=nil;if(![self automaticMasks:&error])_autoFault=YES;_autoCurrent=nil;_autoEntryConstraint=nil;_plan=nil;_acknowledged=_observed=NO;
    }
    NSDictionary *currentRecipeMap=SGRecipeCurrentMap(s,now);
    _observed=_acknowledged&&_ownedRecipe&&!currentRecipeMap[SGTransactionKey]&&[currentRecipeMap[SGRecipeKey]isEqual:_ownedRecipe];
    if ([_autoplayNativeReceipt[@"state"] isEqual:@"applied"] &&
        [_autoplayNativeReceipt[@"occurrence"] isEqual:SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"])])
        [self note:@"autoplay-native-applied" detail:@"The current recommendation pair has a native handoff receipt"];
    else
    if(_firstPairStageFailed&&[_firstRefreshBinding isEqual:SGPair(s)])
        [self note:@"native-fallback" detail:_firstRefreshResult[@"reason"]?:@"First transition fell back; preparing future transitions"];
    else if(_ownedRecipe&&_observed)[self note:@"scheduled" detail:@"Current native transition is observed; future work is independent"];
    else if(!_ownedRecipe)[self note:@"native-fallback" detail:@"Preparing future transitions; current transition uses native fallback"];
    if(_autoOrphans.count&&(!_futureExclusive||_futureCleaning)){
        if(now<_autoRetryAt||now<_futurePollAt)return;
        _futureExclusive=YES;_futureCleaning=YES;
        if(_futureCleanupAck){if(now>=_deadline){++_timeouts;[self automaticFailCandidate:@"Orphan restoration echo expired"];return;}[self futureDispatch:@{@"kind":@"queue",@"deadline":@(_deadline)} snapshot:s];return;}
        BOOL fresh=_autoQueue&&[_autoQueueScope isEqual:[self futureNativeBinding:s]]&&now>=_autoQueueAt&&now-_autoQueueAt<=1;
        if(!fresh){[self futureDispatch:@{@"kind":@"queue",@"deadline":@(now+8)} snapshot:s];return;}
        NSMutableArray *remaining=[NSMutableArray array];
        NSDictionary *target=nil;
        for(NSDictionary *orphan in _autoOrphans){
            NSDictionary *track=orphan[@"track"];
            BOOL recipe=[orphan[@"leaseKind"]isEqual:@"recipe"];
            id baseline=recipe?[_recipes priorRecipeForOwnedTrack:track]:[_modes priorModeForOwnedTrack:track];
            if(!baseline)continue;
            BOOL defer=[self automaticCleanupTargetIsAtOrBehindHead:orphan snapshot:s];
            if(defer&&![orphan[@"seenAtOrBehindHead"]isEqual:@YES]){
                NSMutableDictionary *observed=[orphan mutableCopy];
                observed[@"seenAtOrBehindHead"]=@YES;
                [remaining addObject:[observed copy]];
            }else [remaining addObject:orphan];
            if(!target&&!defer)target=orphan;
        }
        _autoOrphans=[remaining copy];
        if(target){
            NSDictionary *track=target[@"track"];BOOL recipe=[target[@"leaseKind"]isEqual:@"recipe"];
            uint64_t revision=[[_autoClaims status][@"revision"]unsignedLongLongValue];
            // A failed candidate may never clean an already-current/retired overlap.
            NSDictionary *future=nil;for(NSDictionary *row in _autoQueue[@"nextTracks"]){if(![row[@"initialSegment"]isEqual:@YES])break;if([row[@"uri"]isEqual:track[@"uri"]]&&[row[@"uid"]isEqual:track[@"uid"]]&&[row[@"complete"]isEqual:@YES]){NSMutableDictionary*t=[track mutableCopy];t[@"metadata"]=row[@"metadata"];t[@"canonicalMode"]=row[@"canonicalMode"];future=t;break;}}
            if([track[@"uid"]isEqual:s[@"uid"]]||!future||![_autoClaims permitsRestorationOfTrack:track keyKind:recipe?SGAutoDJClaimRecipe:SGAutoDJClaimMode revision:revision]){_autoDetail=@"Orphan cleanup unavailable; current keys preserved";_autoRetryAt=now+10;return;}
            NSString *error=nil;NSDictionary*op=recipe?[_recipes restorationOperationForTrack:future error:&error]:[_modes restorationOperationForTrack:future error:&error];
            if(!op){_autoDetail=error?:@"Orphan cleanup awaiting native record";_autoRetryAt=now+10;return;}
            NSMutableDictionary*cleanup=[op mutableCopy];cleanup[@"leaseKind"]=target[@"leaseKind"];_futureCleanup=[cleanup copy];_futureCleanupAck=NO;
            // Only the transport action is an update. The lease retains its restore receipt.
            NSMutableDictionary*action=[_futureCleanup mutableCopy];action[@"kind"]=@"update";action[@"deadline"]=@(now+8);[self futureDispatch:action snapshot:s];return;
        }
        if(_autoOrphans.count)_autoDetail=@"Retaining earlier occurrence cleanup while preparing the next pair";
    }
    if(_futureCleaning){_futureCleaning=NO;_futureExclusive=NO;_futureCleanup=nil;_autoQueue=nil;}
    if(now<_autoRetryAt||_pending||_restoring)return;
    if([_suppressedPair isEqual:SGPair(s)])return;
    // Let a manual pair settle, retire and clean up through the same
    // paths above. Never reserve the next slot on its behalf.
    if ([s[@"manualPairOnly"] isEqual:@YES] && [s[@"currentPairOnly"] isEqual:@YES] &&
        !_autoCandidateID && !_futureAction && !_futureCleaning && !_autoPending && !_autoOrphans.count) return;
    // An outgoing-first current-pair receipt may wait for the player to
    // materialize B's fade. A speculative B/C read in that interval would
    // release the shared B slot and cancel A/B's generation. Leave existing
    // operations and cleanup alone. Keep the decision bound to this pair.
    if ([s[@"currentPairOnly"] isEqual:@YES] && !_autoCandidateID && !_futureAction &&
        !_futureCleaning && !_autoPending && !_autoOrphans.count && _ownedRecipe &&
        [_preparedBadge[@"binding"] isEqual:SGPair(s)] &&
        [_preparedBadge[@"receipt"] isEqual:_firstRefreshReceipt] &&
        [_preparedBadge[@"recipe"] isEqual:_ownedRecipe] &&
        [_preparedBadge[@"generation"] isEqual:@(_generation)] &&
        (_stagedWaitingIncoming || [_preparedBadge[@"verifiedFades"] boolValue])) return;
    if(!_futurePair||[[_futurePair status][@"phase"]isEqual:@"stopped"]||[[_futurePair status][@"phase"]isEqual:@"failed"]){
        SGAutoDJFuturePair *candidate=[SGAutoDJFuturePair new];NSString*error=nil;if(![candidate beginWithSupervisor:supervisor exclusiveAdmission:YES now:now error:&error]){_autoDetail=error;return;}
        _futurePair=candidate;_futurePlan=nil;_futureExclusive=YES;_futureCleaning=NO;_futurePollAt=0;
    }
    NSDictionary*action=[_futurePair nextActionWithSupervisor:supervisor now:now];
    if(action)[self futureDispatch:action snapshot:s];else if([[_futurePair status][@"phase"]isEqual:@"failed"])[self automaticFailCandidate:[_futurePair status][@"detail"]];
}

// A drained catalogue recipe can remain owned after Spotify omits the
// retired row. Lend the idle transport to the separate recommendation
// backend only while the same scope has no overlapping restoration target.
- (BOOL)drainQueueAllowsRecommendation:(NSDictionary *)queue snapshot:(NSDictionary *)s now:(double)now {
    if(![queue[@"nextProjectionComplete"]isEqual:@YES])return NO;
    NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(queue,s,now);
    if(![admission[@"allowed"]isEqual:@YES]||
       ![admission[@"providerPolicy"]isEqual:@"same-provider-autoplay-prefix-v1"])return NO;
    NSArray *next=queue[@"nextTracks"],*previous=queue[@"previousTracks"];
    if(![next isKindOfClass:NSArray.class]||![previous isKindOfClass:NSArray.class]||
       next.count!=[queue[@"rawNextTrackCount"]unsignedIntegerValue])return NO;
    NSMutableSet *visibleUIDs=[NSMutableSet setWithObject:queue[@"currentUID"]];
    for(NSDictionary *row in next)if([row[@"uid"] length])[visibleUIDs addObject:row[@"uid"]];
    for(NSDictionary *row in previous)if([row[@"uid"] length])[visibleUIDs addObject:row[@"uid"]];
    for(NSDictionary *target in _autoOrphans)if([visibleUIDs containsObject:target[@"track"][@"uid"]])return NO;
    return YES;
}

- (BOOL)automaticDrainYieldsToRecommendation:(NSDictionary *)s now:(double)now {
    NSArray *bound=[self futureNativeBinding:s];
    NSArray *scope=bound?@[bound[0],bound[1],bound[5]]:nil;
    BOOL continuing=[_autoDrainRecommendationScope isEqual:scope];
    if(!_autoActive||_autoFault||!_autoplayRecipeSubmitter||!scope||
       ![self automaticWanted:s]||![s[@"enabled"]isEqual:@YES]||![self eligible:s]||
       _autoPending||_futureAction||_futureCleanup||_metadataToken||_restoring||
       (_ownedRecipe&&[_ownedOccurrence isEqual:SGOccurrence(s)])||
       _firstRefreshPending||_firstRefreshUnknown||_firstRefreshCleanupDebt||
       _firstRefreshCleanupPending||_firstRefreshCleanupUnknown||
       [[_recipes status][@"operations"]unsignedIntegerValue]||[[_modes status][@"operations"]unsignedIntegerValue]||
       !_autoOrphans.count||
       [_recipes ownedTrackIdentities].count+[_modes ownedTrackIdentities].count!=_autoOrphans.count)return NO;

    // Preserve transport serialization until a recommendation already in
    // flight completes or times out. No new action is authorized by this flag.
    if(_pending)return continuing;
    for(NSDictionary *target in _autoOrphans){
        NSDictionary *track=target[@"track"];
        BOOL confirmed=([target[@"leaseKind"]isEqual:@"recipe"]&&[_recipes hasConfirmedPublicationForOwnedTrack:track])||
                       ([target[@"leaseKind"]isEqual:@"mode"]&&[_modes hasConfirmedPublicationForOwnedTrack:track]);
        // A timed-out restore on a disappeared occurrence can remain outstanding.
        // Retain its ledger entry and retry evidence. The queue proof below and
        // again at publication excludes that occurrence from this handoff.
        NSArray *cleanupKey=[self automaticCleanupKey:target];
        BOOL deferredRecipe=cleanupKey && [target[@"leaseKind"]isEqual:@"recipe"] &&
            _autoCleanupAttempts[cleanupKey] && [_recipes priorRecipeForOwnedTrack:track];
        if((!confirmed&&!deferredRecipe)||
           ![track[@"sessionID"]isEqual:s[@"sessionID"]]||![track[@"contextURI"]isEqual:s[@"contextURI"]]||
           [track[@"uid"]isEqual:s[@"uid"]]||[track[@"uid"]isEqual:s[@"nextUID"]])return NO;
    }

    NSDictionary *queue=s[@"orderedQueueWitness"];
    NSDictionary *evidence=SGCurrentRefreshCleanupQueueEvidence(queue,s,now);
    if(!evidence||now-[evidence[@"receivedAt"]doubleValue]>1.0){
        queue=_autoQueue;
        evidence=SGCurrentRefreshCleanupQueueEvidence(queue,s,now);
    }
    // After advancing to another occurrence, only reacquire read evidence.
    // The ordinary recommendation publisher still needs a fresh exact pair.
    if(!evidence||now-[evidence[@"receivedAt"]doubleValue]>1.0)return continuing;
    if(![self drainQueueAllowsRecommendation:queue snapshot:s now:now])return NO;

    _autoDrainRecommendationScope=[scope copy];
    _futureExclusive=_futureCleaning=NO;
    _autoDetail=@"Retaining absent track cleanup while planning native recommendations";
    return YES;
}

- (BOOL)retireRemovedQueueHeadLease:(NSDictionary *)target snapshot:(NSDictionary *)s {
    BOOL recipe=[target[@"leaseKind"]isEqual:@"recipe"];
    id payload=nil;BOOL observedRemoval=NO;
    if ([self typedControlCleanupAuthorizedForSnapshot:s]) {
        payload=_typedControlCleanupAuthorization[@"removedQueueHead"];
        observedRemoval=[payload isKindOfClass:NSDictionary.class];
        if(!observedRemoval)payload=_typedControlCleanupAuthorization[@"previousQueueHead"];
    }
    // An independently confirmed incoming mode can outlive the renderer receipt.
    // Retire it only after the same-current replacement omits that UID everywhere.
    if (![payload isKindOfClass:NSDictionary.class] && [s[@"enabled"] isEqual:@YES] &&
        [_queueEditModeHead[@"controlRevision"] isEqual:SGCanonicalEpoch(s,@"controlRevision")]) {
        payload=_queueEditModeHead;
        observedRemoval=[payload[@"omissionObserved"] boolValue];
    }
    if(![payload isKindOfClass:NSDictionary.class])return NO;
    NSDictionary *removal=payload,*track=target[@"track"],*removed=removal[@"track"];
    NSArray *next=@[SGText(s[@"nextURI"]),SGText(s[@"nextUID"])];
    NSString *revision=SGText(_autoQueue[@"queueRevision"]);
    // More edits can land between the removal witness and the cleanup read.
    // Validate the final head against the player and prove the original UID
    // absent from that same complete queue below.
    NSDictionary *head=[_autoQueue[@"nextTracks"] firstObject];
    BOOL currentNextMatches=head?([head[@"structurallyComplete"]isEqual:@YES]&&
        [head[@"uri"]isEqual:next[0]]&&[head[@"uid"]isEqual:next[1]]):[next isEqual:@[@"",@""]];
    if(!revision.length||!currentNextMatches)return NO;
    if(!observedRemoval&&[removal[@"revision"]isEqual:revision])return NO;
    NSArray *key=[self automaticCleanupKey:target];
    if(!key||_autoCleanupAttempts[key]||![removal[@"occurrence"]isEqual:SGOccurrence(s)]||
       ![_autoQueue[@"boundIdentity"]isEqual:[self futureNativeBinding:s]]||
       ![_autoQueue[@"currentUID"]isEqual:s[@"uid"]]||![_autoQueue[@"currentURI"]isEqual:s[@"uri"]]||
       ![_autoQueue[@"currentComplete"]isEqual:@YES])return NO;
    for(NSString *field in @[@"sessionID",@"contextURI",@"uri",@"uid"])
        if(![removed[field]isEqual:track[field]])return NO;
    if(!SGOrderedQueueOmitsUID(_autoQueue,track[@"uid"])||
       ![_autoClaims permitsRestorationOfTrack:track keyKind:recipe?SGAutoDJClaimRecipe:SGAutoDJClaimMode revision:[target[@"revision"]unsignedLongLongValue]]||
       !(recipe?[_recipes retireRemovedTrack:track]:[_modes retireRemovedTrack:track]))return NO;
    if(recipe)[_futureManualRecipeOwnership removeObjectForKey:[key subarrayWithRange:NSMakeRange(0,4)]];
    return YES;
}

- (void)automaticDrainTick:(NSDictionary *)s now:(double)now {
    // Recommendation handoff can return from preflight before its ordinary
    // deadline check. A lost callback must not hold the serialized slot forever.
    if (_autoActive && _autoDraining && _autoPending && _pending && _futureAction &&
        (!isfinite(now) || !isfinite(_deadline) || now>=_deadline)) {
        BOOL readOnly=[_futureAction[@"kind"] isEqual:@"queue"] && !_futureCleanupAck &&
            !_futureCleanup && !_futureModeToken && !_futureRecipeToken && !_metadataToken;
        ++_timeouts;
        [self automaticFailCandidate:readOnly ? @"drain-queue-read-expired" : @"drain-write-or-echo-expired"];
        // Only a pure read can be reissued quickly. Writes retain the normal
        // unknown-outcome cleanup, ownership checks and backoff.
        if (readOnly && isfinite(now)) _autoRetryAt=now+1.;
        return;
    }
    if(!_autoActive&&_autoDraining&&_firstRefreshCleanupDebt&&_pending&&[_futureAction[@"kind"]isEqual:@"queue"]){
        if(!isfinite(now)||now>=_deadline){
            ++_timeouts;_autoRetryAt=isfinite(now)?now+10:DBL_MAX;
            _autoDetail=@"Native cleanup retry evidence timed out; original receipt retained";
            _futureAction=nil;[self cancelWork];
        }
        return;
    }
    if(_autoPending||_autoFault||!isfinite(now)||now<_autoRetryAt||now<_futurePollAt)return;
    if(_firstRefreshCleanupPending)return;
    // A drain may own an otherwise idle exclusive slot while waiting for a
    // protected manual row to leave CURRENT. The source-end proof is read-only,
    // so retire only the old native receipt before revisiting that orphan.
    if([self submitNaturalSourceEndProofIfIdle:s now:now allowDrainOwnedExclusive:YES])return;
    _futureExclusive=YES;_futureCleaning=YES;
    if(_futureCleanupAck){if(now>=_deadline){++_timeouts;[self automaticFailCandidate:@"Cleanup echo expired; native ownership retained"];return;}[self futureDispatch:@{@"kind":@"queue",@"deadline":@(_deadline)} snapshot:s];return;}
    if(!_autoOrphans.count){
        if([[_modes status][@"owned"]unsignedIntegerValue]||[[_recipes status][@"owned"]unsignedIntegerValue]){_autoDetail=@"Owned metadata remains unavailable for cleanup";_autoRetryAt=now+10;return;}
        if(_firstRefreshCleanupDebt){
            NSString *cleanupError=nil;NSDictionary *cleanup=[self currentRecipeRefreshRestorationCandidateWithError:&cleanupError];
            if(!cleanup||!_currentRecipeRefreshSubmitter){
                _autoDetail=cleanupError?:@"native-cleanup-adapter-unavailable";
                [self recordMixGate:_autoDetail snapshot:s];
                if(_currentRecipeRefreshSubmitter&&([cleanupError isEqual:@"native-cleanup-awaiting-fresh-evidence"]||
                   ([cleanupError isEqual:@"native-cleanup-awaiting-restored-current-map"]&&
                    [self typedControlCleanupAuthorizedForSnapshot:s]))){
                    // The drain owns the transport, so auxiliary readers cannot
                    // supply evidence. Perform one existing bound GetQueue read
                    // after backoff; a timer tick alone never resubmits C0.
                    [self futureDispatch:@{@"kind":@"queue",@"deadline":@(now+8)} snapshot:s];
                }
                return;
            }
            NSDictionary *immutable=[cleanup copy];NSUInteger token=++_firstRefreshGeneration;
            _firstRefreshCleanupAttemptEvidence=[immutable[@"cleanupAttemptEvidence"]copy];
            _firstRefreshCleanupPending=YES;_firstRefreshCleanupBlockedReason=nil;_firstRefreshState=@"native-refresh-cleanup-pending";
            __weak typeof(self) weak=self;
            _currentRecipeRefreshSubmitter(immutable,^(NSDictionary *result){dispatch_async(dispatch_get_main_queue(),^{
                typeof(self) self=weak;if(!self||token!=self->_firstRefreshGeneration)return;
                [self completeFirstRefreshCleanup:result candidate:immutable];[self tick];
            });});
            return;
        }
        _autoActive=_autoDraining=_futureExclusive=_futureCleaning=NO;_autoDrainDebt=nil;_autoQueue=nil;[_autoCleanupAttempts removeAllObjects];[self clearOwnership];_pair=nil;_plan=nil;_acknowledged=_observed=NO;
        // A fully settled control drain ends the previous first-pair lifetime.
        // Resume may admit the same source occurrence as a fresh pair.
        _firstRefreshScope=nil;_firstRefreshBinding=nil;_firstPairDeadline=0;_firstPairDeadlineSourceBound=NO;_firstPairDeadlineBoundsSeen=NO;
        [self note:[s[@"enabled"]boolValue]?@"native-fallback":@"off" detail:@"Cancelled automatic metadata restored from fresh native records"];return;
    }
    BOOL fresh=_autoQueue&&[_autoQueueScope isEqual:[self futureNativeBinding:s]]&&now>=_autoQueueAt&&now-_autoQueueAt<=1;
    if(!fresh){[self futureDispatch:@{@"kind":@"queue",@"deadline":@(now+8)} snapshot:s];return;}
#if SG_DRIVER
    NSMutableArray *targets=[NSMutableArray array];
    for(NSDictionary *orphan in _autoOrphans){
        NSDictionary *track=orphan[@"track"];
        [targets addObject:@{@"uri":SGText(track[@"uri"]),@"uid":SGText(track[@"uid"]),
            @"kind":orphan[@"leaseKind"]?:@"",
            @"confirmedRecipe":@([_recipes hasConfirmedPublicationForOwnedTrack:track]),
            @"queueOmitsUID":@(SGOrderedQueueOmitsUID(_autoQueue,track[@"uid"]))}];
    }
    NSDictionary *authorization=_typedControlCleanupAuthorization;
    id previousHead=authorization[@"previousQueueHead"], removedHead=authorization[@"removedQueueHead"];
    _queueEditDrainEvidence=@{@"targets":targets,@"revision":_autoQueue[@"queueRevision"]?:@"",
        @"currentUID":_autoQueue[@"currentUID"]?:@"",@"projectedNextUID":s[@"nextUID"]?:@"",
        @"queueNextUID":[_autoQueue[@"nextTracks"] firstObject][@"uid"]?:@"",
        @"authorization":authorization[@"kind"]?:@"",
        @"previousHead":[previousHead isKindOfClass:NSDictionary.class]?previousHead:@{},
        @"removedHead":[removedHead isKindOfClass:NSDictionary.class]?removedHead:@{}};
#endif
    NSArray*records=[self futureLeaseRecords:_autoQueue snapshot:s];
    NSMutableArray*remaining=[NSMutableArray array];NSDictionary*selected=nil,*selectedRecord=nil;BOOL awaitingEvidence=NO;
    NSMutableArray *cleanupTargets=[NSMutableArray array];
    for(NSDictionary*o in _autoOrphans){NSDictionary*t=o[@"track"];BOOL recipe=[o[@"leaseKind"]isEqual:@"recipe"];id baseline=recipe?[_recipes priorRecipeForOwnedTrack:t]:[_modes priorModeForOwnedTrack:t];if(!baseline||[self retireRemovedQueueHeadLease:o snapshot:s])continue;[remaining addObject:o];
        if(selected)continue;
        NSDictionary *prior=_autoCleanupAttempts[[self automaticCleanupKey:o]];
        NSString *evidence=@"row-unavailable";
        for(NSDictionary*r in records)if([r[@"uri"]isEqual:t[@"uri"]]&&[r[@"uid"]isEqual:t[@"uid"]]){
            // A cancelled or timed-out update may still apply. Repeating the
            // identical restore cannot add proof, but does allocate a new native
            // alias. Wait for a changed exact native record before retrying.
            if(prior&&SGCleanupSameObservedContent(prior[@"metadata"],r[@"metadata"])&&[prior[@"canonicalMode"]isEqual:r[@"canonicalMode"]]){
                awaitingEvidence=YES;evidence=@"unchanged";break;
            }
            selected=o;selectedRecord=r;break;
        }
        if(!selected){
            NSString *role=@"other";
            if([t[@"uri"]isEqual:s[@"uri"]]&&[t[@"uid"]isEqual:s[@"uid"]])role=@"current";
            else if([t[@"uri"]isEqual:s[@"nextURI"]]&&[t[@"uid"]isEqual:s[@"nextUID"]])role=@"next";
            NSDictionary *classification=@{@"role":role,@"lease":recipe?@"recipe":@"mode",
                @"restore":prior?@"pending-confirmation":@"awaiting-row",@"record":evidence};
            if(![cleanupTargets containsObject:classification])[cleanupTargets addObject:classification];
        }
    }
    _autoOrphans=remaining;if(!_autoOrphans.count){[self automaticDrainTick:s now:now];return;}
    if(!selected){_autoDetail=awaitingEvidence?@"Awaiting changed native cleanup evidence; retaining owned aliases":@"Owned cancelled metadata unavailable in fresh native queue; retaining cleanup debt";
        [self recordMixGate:awaitingEvidence?@"queue-edit-awaiting-cleanup-echo":@"queue-edit-owned-row-unavailable" snapshot:s cleanupTargets:[cleanupTargets copy]];
        _autoQueue=nil;
        // Retry short-lived stale queue projections quickly after an actual head edit.
        BOOL verifyingEdit=now<_queueEditVerifyUntil &&
            [_queueEditModeHead[@"occurrence"] isEqual:SGOccurrence(s)] &&
            [_queueEditModeHead[@"controlRevision"] isEqual:SGCanonicalEpoch(s,@"controlRevision")];
        _autoRetryAt=now+(verifyingEdit?.2:10);return;}
    BOOL recipe=[selected[@"leaseKind"]isEqual:@"recipe"];if(![_autoClaims permitsRestorationOfTrack:selected[@"track"] keyKind:recipe?SGAutoDJClaimRecipe:SGAutoDJClaimMode revision:[selected[@"revision"]unsignedLongLongValue]]){_autoFault=YES;_autoDetail=@"Cleanup claim revision changed";return;}
#if SG_DRIVER
    if(!recipe&&[_autoQueue[@"currentProvider"]isEqual:@"queue"]&&[selectedRecord[@"uid"]isEqual:s[@"uid"]]&&
       [selectedRecord[@"uri"]isEqual:s[@"uri"]]){
        _autoDetail=@"Waiting for the owned manual queue track to leave CURRENT before restoring its mode";
        _autoQueue=nil;_autoRetryAt=now+2;return;
    }
#endif
    NSString*error=nil;NSDictionary*op=recipe?[_recipes restorationOperationForTrack:selectedRecord error:&error]:[_modes restorationOperationForTrack:selectedRecord error:&error];
    if(!op){_autoDetail=error?:@"Waiting for conditional cleanup eligibility";_autoQueue=nil;_autoRetryAt=now+10;return;}
    NSMutableDictionary*cleanup=[op mutableCopy];cleanup[@"leaseKind"]=selected[@"leaseKind"];
    NSDictionary*reserved=[cleanup copy];_futureCleanup=reserved;_futureCleanupAck=NO;
    NSMutableDictionary*action=[reserved mutableCopy];action[@"kind"]=@"update";action[@"deadline"]=@(now+8);[self futureDispatch:action snapshot:s];
    if(_autoPending&&_futureCleanup==reserved){NSArray*key=[self automaticCleanupKey:selected];if(key){if(!_autoCleanupAttempts)_autoCleanupAttempts=[NSMutableDictionary dictionary];_autoCleanupAttempts[key]=selectedRecord;}}
}

- (BOOL)firstPairPrerequisitePriority {
    if(!NSThread.isMainThread)return NO;
    NSDictionary*s=_snapshot();double now=_clock();
    BOOL preparing=[_firstRefreshState isEqual:@"preparing-first-A-B"];
    BOOL refreshing=preparing&&_autoActive&&_firstRefreshDeadline>0&&isfinite(now)&&now<_firstRefreshDeadline&&
        [_firstRefreshBinding isEqual:SGPair(s)]&&[_ownedOccurrence isEqual:SGOccurrence(s)]&&
        _ownedRecipe&&_acknowledged&&_ownedObserved&&!_restoreNeeded&&!_restoring&&
        !_firstRefreshReceipt&&!_firstRefreshUnknown&&!_firstRefreshCleanupDebt;
    BOOL reacquiring=_firstPairModeReleasePending&&([_firstRefreshState isEqual:@"native-refresh-completed"]||[_firstRefreshState isEqual:@"first-A-B-releasing-mode"])&&
        _firstPairReleaseDeadline>0&&isfinite(now)&&now<_firstPairReleaseDeadline;
    return _currentRecipeRefreshSubmitter&&(preparing||reacquiring)&&
        (reacquiring||refreshing||(_firstPairDeadline>0&&isfinite(now)&&now<_firstPairDeadline))&&
        [self automaticWanted:s]&&[s[@"enabled"]boolValue]&&[self eligible:s]&&[self modeReady:s]&&
        (!_autoActive||reacquiring||refreshing)&&!_autoDraining&&!_futureExclusive&&!_firstRefreshPending&&
        !_lifetime&&!(_pending&&!_responseReceived);
}
- (BOOL)reservesNativeTransport {
    if(!NSThread.isMainThread || _clubInFlight)return YES;
    if([self firstPairPrerequisitePriority])return NO;
    // AutoDJ ownership persists between transitions, but it does not occupy
    // Spotify's unary transport while the coordinator is idle. A requested
    // restoration can be blocked before submission by unknown canonical mode;
    // that debt must leave the slot open so GetQueue can resolve the baseline.
    // Reserve only after a cleanup/native operation actually starts, or for an
    // outstanding queue edit, exclusive drain, or unknown outcome.
    BOOL waitingForRead=_publicationWaitingForQueue&&_responseReceived&&!_restoring&&!_metadataToken;
    return _entryPending||_liveEchoAnalysisPending||_lifetime!=nil||(_pending&&!waitingForRead)||_autoPending||_futureAction||
        _futureExclusive||_futureCleaning||_futureCleanupAck||(_autoDraining&&!_autoDrainRecommendationScope)||_autoFault||
        _firstRefreshPending||_firstRefreshCleanupPending||_firstRefreshCleanupUnknown||
        _firstRefreshUnknown||_restoring;
}

// A seek before the preparation deadline does not change either occurrence.
// Preserve only a live, acknowledged write with enough time for both echoes.
// Called on main before the seek invalidates the current queue receipt.
- (BOOL)settleAbsentWriteBeforeSeek {
    if (!NSThread.isMainThread || !_pending || !_acknowledged || !_ownedRecipe || _observed ||
        _ownedObserved || _restoring || _restoreNeeded || _stagedRebindPending || _queueChangePending ||
        _modeOperation || !_outgoingModeToken || _stagedPostAckEmptyReads<2) return NO;
    NSDictionary *s=_snapshot();
    NSDictionary *map=SGFreshOrderedCurrentMap(s,_clock());
    if (!s[@"searchFallbackStart"] || !SGSamePair(s,_pair) || ![SGOccurrence(s) isEqual:_ownedOccurrence] ||
        !map || map[SGModeKey] || map[SGRecipeKey] || map[SGTransactionKey] ||
        s[@"metadata"][SGModeKey] || s[@"metadata"][SGRecipeKey] || s[@"metadata"][SGTransactionKey] ||
        ![s[@"orderedQueueWitness"][@"currentCanonicalMode"] isEqual:@"absent"] ||
        [s[@"orderedQueueWitness"][@"acceptedGeneration"] unsignedIntegerValue]<_stagedLastEmptyGen) return NO;
    NSDictionary *track=SGLeaseTrack(s,NO);
    if (![_recipes canReleaseUnappliedOutgoing:track] || ![_modes canReleaseUnappliedOutgoing:track operation:_outgoingModeToken]) return NO;
    if (![_recipes releaseUnappliedOutgoing:track]) return NO;
    if (![_modes releaseUnappliedOutgoing:track operation:_outgoingModeToken]) return NO;
    [self cancelWork]; [self clearOwnership];
    _plan=nil; _acknowledged=_observed=_stagedWaitingIncoming=NO; _stagedCutoff=0;
    return YES;
}

// A completed native refresh needs no more writes. An ordered read can
// trail the player until its next seek, especially after an album handoff.
// Keep the immutable publication cutoff for all writes. Only the read-only
// confirmation of that exact, already applied plan gets the last two seconds.
- (BOOL)awaitingAppliedFadesAt:(double)position snapshot:(NSDictionary *)s {
    if (!_stagedWaitingIncoming || !_autoActive || _autoDraining || _autoFault ||
        !_acknowledged || !_observed || !_ownedObserved || !_ownedRecipe ||
        _pending || _autoPending || _restoring || _restoreNeeded || _queueChangePending ||
        _firstRefreshPending || _firstRefreshUnknown || _firstRefreshCleanupPending ||
        _firstRefreshCleanupUnknown || _firstPairStageFailed || _futureCleaning ||
        ![s[@"currentPairOnly"] isEqual:@YES] || !isfinite(position) || position<0 ||
        !isfinite(_stagedCutoff) || _stagedCutoff<=0) return NO;
    NSDictionary *badge=_preparedBadge, *plan=badge[@"appliedPlan"];
    double cue=[plan[@"startAms"] doubleValue]/1000.;
    return isfinite(cue) && position<cue && fabs(cue-_stagedCutoff-2.)<.001 &&
        [plan[@"startAms"] isEqual:badge[@"start"]] && [plan[@"durationMs"] isEqual:badge[@"span"]] &&
        [plan[@"recipe"] isEqual:_ownedRecipe] && [badge[@"recipe"] isEqual:_ownedRecipe] &&
        [badge[@"receipt"] isEqual:_firstRefreshReceipt] && [badge[@"generation"] isEqual:@(_generation)] &&
        [_ownedOccurrence isEqual:SGOccurrence(s)] && [badge[@"binding"] isEqual:SGPair(s)] &&
        ![s[@"sing"] boolValue] && !s[@"metadata"][SGTransactionKey] && ![s[@"metadata"][SGModeKey] isEqual:@"off"] &&
        (!SGText(s[@"metadata"][SGRecipeKey]).length || [s[@"metadata"][SGRecipeKey] isEqual:_ownedRecipe]);
}

// First-track refresh can release its lease before playerMixReadyPair
// returns a renderer pair. Preserve that exact receipt for an early seek
// only when the player already reports the same recipe or fade geometry.
- (BOOL)canKeepPreparedPairForSeek:(double)position {
    if (!NSThread.isMainThread || !_preparedBadge || _queueChangePending || _pending ||
        _autoPending || _firstRefreshPending || _firstRefreshCleanupPending ||
        !isfinite(position) || position<0 || ![self hasAcknowledgedMixBadge]) return NO;
    NSDictionary *s=_snapshot();
    double cue=[_preparedBadge[@"start"] doubleValue], span=[_preparedBadge[@"span"] doubleValue];
    if (!SGSamePair(s,_preparedBadge[@"binding"]) || ![self eligible:s] || [s[@"loading"] boolValue] ||
        [s[@"sing"] boolValue] || position*1000.+2000.>cue || [s[@"position"] doubleValue]*1000.>=cue) return NO;
    NSDictionary *m=s[@"metadata"];
    if (m[SGTransactionKey] || [m[SGModeKey] isEqual:@"off"]) return NO;
    if (_stagedWaitingIncoming) {
        // Before the write deadline a staged pair needs six spare seconds.
        // A completed refresh only needs the exact readback after the seek.
        // Neither path grants renderer ownership from the badge alone.
        return [s[@"currentPairOnly"] isEqual:@YES] && !_restoring && !_restoreNeeded &&
            !_firstRefreshUnknown && !_firstRefreshCleanupUnknown && !_autoDraining && !_autoFault &&
            _acknowledged && _observed && _ownedObserved && _ownedRecipe &&
            [_preparedBadge[@"generation"] isEqual:@(_generation)] &&
            [_preparedBadge[@"receipt"] isEqual:_firstRefreshReceipt] &&
            [_preparedBadge[@"recipe"] isEqual:_ownedRecipe] && [_ownedOccurrence isEqual:SGOccurrence(s)] &&
            (!SGText(m[SGRecipeKey]).length || [m[SGRecipeKey] isEqual:_ownedRecipe]) &&
            [self modeReady:s] && (position+6.<_stagedCutoff || [self awaitingAppliedFadesAt:position snapshot:s]);
    }
    if (SGText(m[SGRecipeKey]).length) return [m[SGRecipeKey] isEqual:_preparedBadge[@"recipe"]];
    if ([self verifiedRefreshPair:s]) return YES;
    return SGQueueMilliseconds(m[@"audio.fade_out_start_time"])==cue &&
        SGQueueMilliseconds(m[@"audio.fade_out_duration"])==span;
}

- (BOOL)canKeepSearchWriteForSeek:(double)position {
    if (!isfinite(position) || position<0 || ![self awaitingPortableQueueEcho] ||
        !_stagedWaitingIncoming || !_ownedRecipe || !_acknowledged || _restoreNeeded ||
        !isfinite(_stagedCutoff) || position+16>=_stagedCutoff) return NO;
    NSDictionary *live=_snapshot();
    return live[@"searchFallbackStart"] && SGSamePair(live,_pair) &&
        [SGOccurrence(live) isEqual:_ownedOccurrence] && ![live[@"loading"] boolValue] &&
        ![live[@"paused"] boolValue] && !_queueChangePending;
}

- (BOOL)awaitingPortableQueueEcho {
    if (!NSThread.isMainThread || !_pending || !_responseReceived || _lifetime ||
        _restoring || _metadataToken || _autoPending || _futureExclusive || _fetching ||
        _firstRefreshPending || _firstRefreshUnknown || _clock() >= _deadline) return NO;
    BOOL incoming = _modeAcknowledged && [_modeOperation[@"kind"] isEqual:@"set"];
    BOOL outgoing = !_modeOperation && _acknowledged && _ownedRecipe && !_ownedObserved;
    if (!incoming && !outgoing) return NO;
    NSDictionary *state = _snapshot();
    return [state[@"currentPairOnly"] isEqual:@YES] && SGSamePair(state, _pair) &&
        [self eligible:state] && [self modeReady:state];
}

- (BOOL)allowsPrerequisiteReadDuringAcknowledgedCleanupEcho {
    if(!NSThread.isMainThread||!_pending||!_responseReceived||!_restoring||_lifetime||_autoPending||
       _futureExclusive||_futureCleaning||_futureCleanupAck||_autoDraining||_autoFault||
       _firstRefreshPending||_firstRefreshCleanupPending||_firstRefreshCleanupUnknown||_firstRefreshUnknown)
        return NO;
    // Only an acknowledged restoration can wait here. Ordinary writes and
    // unacknowledged calls keep excluding every auxiliary request.
    return _restoreAcknowledged||_modeAcknowledged||_recipeCleanupAcknowledged;
}

- (BOOL)hasOwnedRecipeOrModeLease {
    // May be queried by the snapshot provider. Do not call -status or _snapshot
    // here: both would re-enter the adapter's snapshot construction.
    NSDictionary *recipes=[_recipes status],*modes=[_modes status];
    return [recipes[@"owned"] unsignedIntegerValue]>0 || [modes[@"owned"] unsignedIntegerValue]>0 ||
        [recipes[@"operations"] unsignedIntegerValue]>0 || [modes[@"operations"] unsignedIntegerValue]>0 ||
        _autoDraining || _autoDrainDebt!=nil || _firstRefreshPending || _firstRefreshUnknown ||
        _firstRefreshCleanupDebt || _firstRefreshCleanupPending;
}

// The catalogue supervisor and the staged current-track path can both
// observe the last album item. Spotify may materialize the two fades while
// NEXT[0] (its station) never gains an explicit per-track mode. The supervisor
// returns before the regular staged branch, so waiting for that mode alone
// would cancel a valid fade at the cutoff. Reconcile only the original exact
// refresh receipt against a new ordered read. This never writes queue rows,
// changes modes, or qualifies as audio evidence.
- (void)settleMaterializedFades:(NSDictionary *)s now:(double)now {
    NSDictionary *badge=_preparedBadge, *plan=badge[@"appliedPlan"];
    if (!plan || [badge[@"verifiedFades"] boolValue] || ![s[@"currentPairOnly"] boolValue] ||
        !_autoActive || _autoDraining || !_acknowledged || !_ownedObserved || !_observed ||
        _pending || _restoring || _restoreNeeded || _firstRefreshPending || _firstRefreshCleanupPending ||
        _firstRefreshUnknown || _firstRefreshCleanupUnknown || _firstPairStageFailed ||
        _futureCleaning || _autoFault || _queueChangePending ||
        ![badge[@"receipt"] isEqual:_firstRefreshReceipt] || ![badge[@"generation"] isEqual:@(_generation)] ||
        ![badge[@"binding"] isEqual:SGPair(s)] || ![badge[@"recipe"] isEqual:_ownedRecipe] ||
        ![_ownedOccurrence isEqual:SGOccurrence(s)] || ![_ownedRecipe isEqual:plan[@"recipe"]] ||
        ![self eligible:s] || ![self modeReady:s] || [s[@"loading"] boolValue] ||
        [s[@"sing"] boolValue] || (_stagedWaitingIncoming && [s[@"position"] doubleValue]>=_stagedCutoff &&
            ![self awaitingAppliedFadesAt:[s[@"position"] doubleValue] snapshot:s])) return;
    NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(s[@"orderedQueueWitness"],s,now);
    if (![admission[@"allowed"] isEqual:@YES]) return;
    NSDictionary *a=SGFreshOrderedCurrentMap(s,now),*next=SGFreshOrderedNextRow(s,now),*b=next[@"metadata"];
    if (!a || !b || ![next[@"rawIndex"] isEqual:@0] || ![next[@"initialSegment"] isEqual:@YES] ||
        !([next[@"complete"] isEqual:@YES] || [next[@"structurallyComplete"] isEqual:@YES]) ||
        a[SGTransactionKey] || b[SGTransactionKey] ||
        ![a[SGModeKey] isEqual:@"auto"] || [next[@"canonicalMode"] isEqual:@"conflict"] ||
        [s[@"orderedQueueWitness"][@"currentCanonicalMode"] isEqual:@"conflict"] ||
        (b[SGModeKey] && ![b[SGModeKey] isEqual:@"auto"]) ||
        (a[SGRecipeKey] && ![a[SGRecipeKey] isEqual:_ownedRecipe]) ||
        ![a[@"automix.transition_uri"] isEqual:@"spotify:core-auto-transition"] ||
        ![b[@"automix.transition_uri"] isEqual:@"spotify:core-auto-transition"]) return;
    BOOL catalogue=[admission[@"providerPolicy"] isEqual:@"context-prefix"] &&
        [admission[@"currentProvider"] isEqual:@"context"] && [next[@"provider"] isEqual:@"context"] &&
        SGAutoDJContextIsCatalogue(SGAutoDJContextKindForURI(s[@"contextURI"])) &&
        SGAutoDJRowOriginMatchesContext(a[@"context_uri"],s[@"contextURI"]) &&
        SGAutoDJRowOriginMatchesContext(b[@"context_uri"],s[@"contextURI"]);
    BOOL station=[admission[@"providerPolicy"] isEqual:@"catalogue-autoplay-next-zero-v1"] &&
        [next[@"provider"] isEqual:@"autoplay"];
    // A queued track may inherit the parent mode without owning a
    // per-track mode. Require both the bound native receipt and a fresh,
    // explicitly queued NEXT[0]. A changed queue never inherits this proof.
    BOOL manual=[s[@"manualPairOnly"] isEqual:@YES] && SGManualQueueNextAdmission(next,s,now);
    BOOL inherited=manual && !b[SGModeKey] && [_firstRefreshState isEqual:@"first-A-B-inherited-queue-mode"] &&
        [_firstRefreshResult[@"inheritedQueueModeExperiment"][@"admitted"] isEqual:@YES] &&
        [_firstRefreshResult[@"inheritedQueueModeExperiment"][@"samePair"] isEqual:@YES] &&
        !_diagnosticInheritedQueueReplayPending && [self inheritedReplayScopeAllowed:s] &&
        [SGFreshInheritedQueueNextRow(s,now) isEqual:next];
    if (![b[SGModeKey] isEqual:@"auto"] && !inherited &&
        (!(catalogue || station) || !SGNativeRecommendationContextReady(s))) return;
    double span=[plan[@"durationMs"] doubleValue];
    double rate=[plan[@"isBeatmatched"] boolValue] ? [plan[@"speedA"] doubleValue] : 1.;
    double rateB=[plan[@"isBeatmatched"] boolValue] ? [plan[@"speedB"] doubleValue] : 1.;
    if (!SGAutoDJFadeClocksMatch(span,rate,rateB,
            SGQueueMilliseconds(b[@"audio.fade_in_duration"]),SGQueueMilliseconds(b[@"audio.fade_overlap"]),
            (catalogue || station || manual) && [plan[@"isBeatmatched"] boolValue]) ||
        !SGQueueMilliseconds(a[@"audio.fade_out_start_time"]) ||
        SGQueueMilliseconds(a[@"audio.fade_out_start_time"])!=[plan[@"startAms"] unsignedIntegerValue] ||
        SGQueueMilliseconds(a[@"audio.fade_out_duration"])!=span ||
        (b[@"audio.fade_in_start_time"] && !SGUnsignedDecimalString(b[@"audio.fade_in_start_time"])) ||
        SGQueueMilliseconds(b[@"audio.fade_in_start_time"])!=[plan[@"startBms"] unsignedIntegerValue]) return;
    NSMutableDictionary *confirmed=[badge mutableCopy];
    if (catalogue || station || manual) {
        NSDictionary *occurrence=SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"]);
        double end=([plan[@"startBms"] doubleValue]+span*rateB/rate)/1000.;
        _catalogueIncomingFade=@{@"state":@"applied",@"occurrence":occurrence,@"incomingEndSourceSeconds":@(end)};
    }
    NSDictionary *envelope=SGDJIncomingEnvelope(plan,b);
    if (envelope) confirmed[@"incomingEnvelope"]=envelope;
    if ([plan[@"outgoingSourceSeconds"] isKindOfClass:NSNumber.class])
        _renderSourceWindow=SGDJRememberSourceWindow(_renderSourceWindow,SGOccurrence(s),
            [plan[@"startAms"] doubleValue],span,[plan[@"outgoingSourceSeconds"] doubleValue]);
    confirmed[@"verifiedFades"]=@YES;
    _preparedBadge=[confirmed copy];
    _stagedWaitingIncoming=NO;
    _stagedCutoff=0;
}
- (void)tick {
    NSDictionary *s = _snapshot();
    double now = _clock();
    SGDJObserveSourceClock(&_sourceClock,s,_autoplayNativeReceipt,now);
    if ([self awaitingClubOrderEcho]) return;
    if (_clubProposal) [self clubProposalReady:s at:now];
    [self prepareUpcomingCandidates:s now:now];
    [self prepareClubOrder:s now:now];
    if ([s[@"enabled"] boolValue] && [s[@"playing"] boolValue] && SGHasIdentity(s)) {
        if (!SGSamePair(s,_historyGatePair)) {
            _historyGatePair=SGPair(s);
            _historyObservedFields=0;
            _historyGateReasons=[NSMutableSet set];
            _lastCleanupGate=nil;
        }
        // At most the original observation and two late titles per pair.
        // The player can report each name in a different callback.
        unsigned fields=1u | (SGAutoDJHistoryTitle(s[@"trackTitle"]) ? 2u : 0u) |
            (SGAutoDJHistoryTitle(s[@"nextTitle"]) ? 4u : 0u);
        if (fields & ~_historyObservedFields) {
            _historyObservedFields |= fields;
            SGRecordMixEvent(s,@"observation",@"current-and-next-visible",nil,nil);
        }
    }
    if([self canHoldReadyPairWhilePaused:s]){
        _mixingPresentation=_mixingStatus=nil;
        [self note:@"paused-ready-pair" detail:@"Holding the exact pre-overlap pair until playback resumes"];
        return;
    }
    _liveEchoTimingStatus=[self observeLiveEchoPresentationClock:s now:now];
    if(_liveEchoAnalysisPending&&isfinite(now)&&now>=_liveEchoAnalysisDeadline)
        [self cancelLiveEchoAnalysis:@"native-analysis-timeout"];
    if(_queueChangePending){[self recordMixGate:@"waiting-for-queue-edit" snapshot:s];return;}
    if(_entryPending){
        if([self entryPreparationStillBound:s now:_clock()])return;
        [self cancelEntryPreparation:@"entry-read-invalidated-before-runtime"];
    }
    if(_entryPlan && (! [SGPair(s)isEqual:_entryBinding] || [s[@"position"]doubleValue]+8>[_entryPlan[@"startAms"]doubleValue]/1000.)){
        [self cancelEntryPreparation:@"entry-preview-occurrence-ended"];_entryAttempt=nil;
    }
#if SG_DRIVER
    NSDictionary *recipeEvidence=SGDiagnosticPairQueueEvidence(s[@"orderedQueueWitness"],_plan,_clock());
    if([recipeEvidence[@"available"]isEqual:@YES])_diagnosticCurrentRecipeEvidence=recipeEvidence;
#endif
    [self updateMixingPresentation:s];
    [self updateLiveOutgoingEchoForSnapshot:s now:now];
#if SG_DRIVER
    [self updateLiveMixBusFilterForSnapshot:s now:now];
#endif
    if(_liveEchoPendingPresentationPlan){
        NSDictionary *pending=_liveEchoPendingPresentationPlan;
        NSDictionary *currentOccurrence=SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"]);
        BOOL samePair=[pending[@"pairOccurrence"]isEqual:currentOccurrence]&&
            [pending[@"presentationClockOccurrence"]isEqual:_liveEchoTimingStatus[@"occurrence"]];
        if(!samePair||!isfinite(now)||now>=[pending[@"expiresAt"]doubleValue]||
           ![_liveEchoTimingStatus[@"valid"]isEqual:@YES]){
            _liveEchoPendingPresentationPlan=nil;
            _liveEchoAnalysisStatus=@{@"state":@"presentation-clock-plan-expired-or-invalidated",
                @"reason":!samePair?@"pair-or-control-changed":(_liveEchoTimingStatus[@"reason"]?:@"clock-invalid"),
                @"pairOccurrence":pending[@"pairOccurrence"],@"nativeCueAlignmentVerified":@NO};
        }else if([_liveEchoTimingStatus[@"stable"]isEqual:@YES]){
            NSMutableDictionary *pendingPlan=[pending[@"plan"]mutableCopy];
            NSDictionary *freshBounds=SGVerifiedNativeSourceBounds(s,now);
            if(freshBounds&&fabs([freshBounds[@"outgoingSeconds"]doubleValue]-[pendingPlan[@"outgoingSourceSeconds"]doubleValue])<=.0005&&
               fabs([freshBounds[@"incomingSeconds"]doubleValue]-[pendingPlan[@"incomingSourceSeconds"]doubleValue])<=.0005){
                pendingPlan[@"sourceDurationToken"]=freshBounds[@"token"];
                pendingPlan[@"sourceDurationProof"]=freshBounds[@"proof"];
            }
            _liveEchoPendingPresentationPlan=nil;
            [self stageLiveOutgoingEchoForPlan:[pendingPlan copy] analyzedSnapshot:s];
            if(_liveOutgoingEchoBinding)return;
        }else{
            NSMutableDictionary *held=[_liveEchoTimingStatus mutableCopy];
            held[@"scheduleState"]=@"waiting-for-continuous-presentation-clock";
            _liveEchoTimingStatus=[held copy];return;
        }
    }
    // A queue snapshot may disappear for a few ticks during playback.
    // Never interpret that as permission to restart catalogue planning
    // on the incoming deck. Allow a real cancellation or cleanup to drain.
    if (!_autoActive && !_autoDraining && !_firstRefreshCleanupDebt && !_pending &&
        !_restoring && !_restoreNeeded && !_autoFault && !_futureCleaning &&
        [s[@"enabled"] boolValue] && [s[@"playing"] boolValue] && [s[@"localOutput"] boolValue] &&
        [self nativeAutoplayPreviousOverlapActive:s]) {
        [self note:@"waiting-recommendation-overlap" detail:@"Keeping the current incoming fade through a queue refresh"];
        return;
    }
    [self automaticPreflight:s now:now];
    // A first near-start clock sample is intentionally insufficient for local
    // timing. Resume the exact held pair once ordinary ticks have established
    // continuity, even when the main coordinator remains in its previous
    // recommendation-overlap wait state. The read path repeats every admission
    // and source-bound check before issuing any request.
    NSDictionary *clockHeld=[_liveEchoAnalysisStatus isKindOfClass:NSDictionary.class]?
        _liveEchoAnalysisStatus:nil;
    NSDictionary *clockPair=SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"]);
    if(([clockHeld[@"state"]isEqual:@"waiting-for-presentation-clock"]||
        [clockHeld[@"state"]isEqual:@"waiting-for-native-read-slot"])&&
       [clockHeld[@"pairOccurrence"]isEqual:clockPair]&&
       [_liveEchoTimingStatus[@"valid"]isEqual:@YES]&&[_liveEchoTimingStatus[@"stable"]isEqual:@YES]&&
       !_liveEchoAnalysisPending&&!_liveOutgoingEchoBinding)
        [self startNativeAutoplayFallbackAnalysis:s now:now];
    if(_liveEchoAnalysisPending||_liveOutgoingEchoBinding){
        [self recordMixGate:_liveEchoAnalysisPending?@"awaiting-native-transition-analysis":@"outgoing-echo-armed" snapshot:s];return;
    }
    // The read-only echo probe deduplicates its own requests. A completed
    // probe with no echo candidate must still let the ordinary mixer tick.
    BOOL recommendationDuringDrain=NO;
    if(_autoDraining){
        recommendationDuringDrain=[self automaticDrainYieldsToRecommendation:s now:now];
        if(!recommendationDuringDrain){
            // A transient empty queue can withdraw eligibility while the
            // independent planner still owns the transport.
            if(_autoDrainRecommendationScope&&_pending){
                if(isfinite(now)&&now<_deadline)return;
                [self cancelWork];
            }
            _autoDrainRecommendationScope=nil;
            [self automaticDrainTick:s now:now];
            if (_autoDraining) [self recordMixGate:_autoDetail.length ? _autoDetail : @"prior-pair-cleanup-pending" snapshot:s];
            return;
        }
    }
    if(!_autoActive&&[self tickFuturePair:s now:now]){
        [self recordMixGate:@"future-pair-transport-busy" snapshot:s];return;
    }
    // Snapshot admission BEFORE any lease reconciliation can settle an ACKed
    // operation from this tick's first clean echo. A late echo retains ownership
    // for cleanup; it cannot erase the deadline or authorize incoming readiness.
    [self settleMaterializedFades:s now:now];
    BOOL stagedDeadline=SGStagedPublication(s) && _pending && now>=_deadline;
    BOOL stagedCutoff=SGStagedPublication(s) && _stagedWaitingIncoming && _ownedRecipe &&
        !_restoreNeeded && !_restoring && _stagedCutoff>0 &&
        isfinite([s[@"position"] doubleValue]) && [s[@"position"] doubleValue]>=_stagedCutoff &&
        ![self awaitingAppliedFadesAt:[s[@"position"] doubleValue] snapshot:s];
    if(stagedDeadline || stagedCutoff){
        BOOL missingRecipe=stagedDeadline && _acknowledged && !_observed && _ownedRecipe;
        BOOL missingMode=stagedDeadline && _modeAcknowledged && _modeOperation;
        BOOL unappliedBaselineVerified = missingRecipe && !_ownedObserved && _stagedPostAckEmptyReads > 0;
        if(_ownedRecipe && !unappliedBaselineVerified)_restoreNeeded=YES;
        if(_fetching && _fetchAttempts>=2)_mixabilityStopped=YES;
        if (unappliedBaselineVerified) {
            // Only retire never-observed outgoing writes with repeated clean absence.
            NSDictionary *m=SGFreshOrderedCurrentMap(s,now);
            if (!m && !_finalReadRequested && _stagedPostAckEmptyReads>=2 && SGSamePair(s,_pair) &&
                self.invalidateQueueAfterWrite && !_stagedRebindPending && !stagedCutoff) {
                _finalReadRequested=YES;
                _deadline=now+.75;
                self.invalidateQueueAfterWrite(NO);
                return;
            }
            if (self.observeSettlement) self.observeSettlement([NSString stringWithFormat:@"reads=%lu fresh=%d pair=%d mode=%@ token=%d",
                (unsigned long)_stagedPostAckEmptyReads, m!=nil, SGSamePair(s,_pair),s[@"orderedQueueWitness"][@"currentCanonicalMode"],_outgoingModeToken!=nil]);
            if (_stagedPostAckEmptyReads>=2 && SGSamePair(s,_pair) && m &&
                !m[SGRecipeKey] && !m[SGModeKey] && !m[SGTransactionKey] &&
                !s[@"metadata"][SGModeKey] && !s[@"metadata"][SGRecipeKey] &&
                [s[@"orderedQueueWitness"][@"currentCanonicalMode"] isEqual:@"absent"]) {
                NSDictionary *track=SGLeaseTrack(s,NO);
                BOOL r=[_recipes releaseUnappliedOutgoing:track];
                BOOL t=[_modes releaseUnappliedOutgoing:track operation:_outgoingModeToken];
                if (self.observeSettlement) self.observeSettlement([NSString stringWithFormat:@"recipe=%d mode=%d",r,t]);
            }
        }
        [self cancelWork];
        if (unappliedBaselineVerified) {
            [self clearOwnership];
            _plan = nil; _acknowledged = _observed = NO;
            _stagedWaitingIncoming = NO; _stagedCutoff = 0;
            _suppressedPair = SGPair(s); _suppressedForInsufficientLead = NO; _suppressedLeadCutoff = 0;
            ++_timeouts; _retryAt = now + 2;
            [self note:@"fallback" detail:@"Outgoing recipe acknowledged without player confirmation; baseline unchanged"];
        } else {
            if(stagedDeadline){++_timeouts;_retryAt=now+10;}
            NSString *reason=missingRecipe ? @"Outgoing recipe acknowledged without player confirmation" :
                missingMode ? @"Incoming mode acknowledged without player confirmation" :
                stagedCutoff ? @"Transition activation window expired" : @"Transition preparation timed out";
            [self note:@"cleanup-pending" detail:reason];
        }
    }
    NSArray *observationRecords=SGLeaseRecords(s);
    if(_autoActive)observationRecords=[self automaticRecords:s now:now];
    NSString *modeError;
    NSDictionary *consumed=SGConsumedTrack(s,[SGOccurrence(s) isEqual:_ownedOccurrence] ? _ownedRecipe : nil);
    NSString *consumedRecipe=consumed ? _ownedRecipe : nil;
    if(!consumed){
        NSDictionary *newPromotion=SGPromotedTrack(s,_pair);
        NSDictionary *promoted=newPromotion ?: SGPromotedTrack(s,_pendingPromotionPair);
        if([_modes priorModeForOwnedTrack:promoted]){
            if(newPromotion)_pendingPromotionPair=_pair;
            for(id raw in SGLeaseRecords(s)){
                if(![raw isKindOfClass:NSDictionary.class])continue;
                NSDictionary *record=raw;
                if([record[@"uri"] isEqual:s[@"uri"]] && [record[@"uid"] isEqual:s[@"uid"]] &&
                   [record[@"canonicalMode"] isEqual:@"auto"]){consumed=promoted;break;}
            }
        }else _pendingPromotionPair=nil;
    }
    BOOL modesValid=[_modes reconcileEnabled:[s[@"enabled"] boolValue] sessionID:SGText(s[@"sessionID"]) contextURI:SGText(s[@"contextURI"]) records:SGModeLeaseRecords(s,observationRecords,now) consumedOutgoingTrack:consumed expectedRecipe:consumedRecipe error:&modeError];
    NSString *recipeError;
    BOOL recipesValid=[_recipes reconcileEnabled:[s[@"enabled"] boolValue] sessionID:SGText(s[@"sessionID"]) contextURI:SGText(s[@"contextURI"]) records:SGRecipeLeaseRecords(s,observationRecords,now) error:&recipeError];
    NSUInteger settlementGeneration=_generation,settlementRequest=_requestID;
    if([self finishRestoredMetadataTransaction]){
        if(settlementGeneration==_generation && settlementRequest==_requestID)[self tick];
        return;
    }

    // A canonical witness must be freshly fetched AFTER this operation's ACK.
    // It may settle a stale current auto projection, never SET readiness or a
    // foreign/current nonce. Metadata maps remain independently intact.
    NSNumber *canonicalEpoch=SGCanonicalEpoch(s,@"canonicalWitnessAcceptedGeneration");
    NSNumber *requestEpoch=SGCanonicalEpoch(s,@"canonicalWitnessGeneration");
    if(_modeOperation && _modeAcknowledged && _modeRestoreAckEpoch && canonicalEpoch && requestEpoch &&
       isfinite(now) && now>=_deadline-8 && now<_deadline &&
       ![s[@"enabled"] boolValue] && [s[@"canonicalWitnessActive"] boolValue] &&
       [s[@"canonicalWitnessAvailable"] boolValue] &&
       [canonicalEpoch unsignedLongLongValue]>[_modeRestoreAckEpoch unsignedLongLongValue] &&
       [canonicalEpoch unsignedLongLongValue]<=[requestEpoch unsignedLongLongValue] &&
       [_modeOperation[@"kind"] isEqual:@"restore"] &&
       [_modeOperation[@"sessionID"] isEqual:s[@"sessionID"]] &&
       [_modeOperation[@"contextURI"] isEqual:s[@"contextURI"]] &&
       [_modeOperation[@"uri"] isEqual:s[@"uri"]] && [_modeOperation[@"uid"] isEqual:s[@"uid"]]) {
        for(NSDictionary *record in observationRecords) {
            if(![record isKindOfClass:NSDictionary.class] || ![record[@"uri"] isEqual:s[@"uri"]] ||
               ![record[@"uid"] isEqual:s[@"uid"]] || ![record[@"metadata"] isEqual:s[@"metadata"]])continue;
            [_modes confirmCanonicalRestorationForOperationID:_modeOperation[@"operationID"] currentTrack:record];break;
        }
    }
    settlementGeneration=_generation;settlementRequest=_requestID;
    if([self finishRestoredMetadataTransaction]){
        if(settlementGeneration==_generation && settlementRequest==_requestID)[self tick];
        return;
    }
    // SET readiness is separate from restoration and does not retire a cleanup
    // token from an aggregate operation count.
    if([_modeOperation[@"kind"] isEqual:@"set"] && _modeAcknowledged && [[_modes status][@"operations"] unsignedIntegerValue]==0) {
        _portableIncomingAck=nil;
        _modeOperation=nil; _modeAcknowledged=NO; _modeRestoreAckEpoch=nil; _pending=_restoring=NO;
        NSUInteger completionGeneration=_generation,completionRequest=_requestID;
        [self finishMetadataTransaction];
        if(completionGeneration!=_generation || completionRequest!=_requestID)return;
    }
    NSUInteger ownershipGeneration=_generation,ownershipRequest=_requestID;
    [self reconcileOwnership:s];
    if(ownershipGeneration!=_generation || ownershipRequest!=_requestID)return;
    [self updateMixingPresentation:s];
    if (_pending && _restoring && now<_deadline)
        [self recordMixGate:_responseReceived ? @"cleanup-awaiting-queue-echo" : @"cleanup-awaiting-response" snapshot:s];
    if (_pending && now >= _deadline) {
        if (SGSamePair(s,_pair) && !_restoring && (_fetching || [_phase isEqual:@"analyzing"] || [_phase isEqual:@"submitting"])) {
            BOOL publishing=[_phase isEqual:@"submitting"];
            SGRecordMixEvent(s,publishing?@"publication":@"analysis",@"timed-out",_phase,publishing?_plan:nil);
        }
        _lastNativeDeadline=@{@"reason":@"native-operation-deadline",
            @"firstState":_firstRefreshState?:@"",@"metadataKind":_metadataKind?:@"",
            @"responseReceived":@(_responseReceived),@"transportLifetimeActive":@(_lifetime!=nil),
            @"modeAcknowledged":@(_modeAcknowledged),@"modeOperationID":_modeOperation[@"operationID"]?:@0,
            @"automaticWanted":@([self automaticWanted:s]),@"eligible":@([self eligible:s]),
            @"modeReady":@([self modeReady:s]),@"autoDraining":@(_autoDraining),
            @"futureExclusive":@(_futureExclusive),@"refreshPending":@(_firstRefreshPending),
            @"firstPriority":@([self firstPairPrerequisitePriority]),
            @"releasePending":@(_firstPairModeReleasePending),
            @"releaseDeadline":@(_firstPairReleaseDeadline),@"capturedAt":@(now)};
        BOOL missingFirstRecipeEcho=_firstPairStaging&&_acknowledged&&_ownedRecipe&&!_ownedObserved&&
            [_metadataKind isEqual:@"recipe"]&&[_firstRefreshState isEqual:@"preparing-first-A-B"]&&
            [_firstRefreshBinding isEqual:SGPair(s)]&&[_ownedOccurrence isEqual:SGOccurrence(s)];
        if(missingFirstRecipeEcho){
            _firstPairStaging=NO;
            _firstPairStageFailed=YES;
            _firstRefreshState=@"first-A-B-fallback";
            _firstRefreshResult=@{@"fallback":@YES,@"reason":@"first-recipe-ack-without-ordered-echo"};
        }
        if([_firstRefreshState isEqual:@"first-A-B-releasing-mode"]){_firstPairModeReleasePending=NO;_firstPairStageFailed=YES;_firstRefreshState=@"first-A-B-fallback";}
        if (_ownedRecipe) _restoreNeeded = YES;
        if (_fetching && _fetchAttempts >= 2) _mixabilityStopped = YES;
        BOOL waitingForEcho=_responseReceived && (_modeAcknowledged || _acknowledged);
        [self cancelWork]; _restoring = NO; ++_timeouts; _retryAt = now + 10;
        // Ownership remains until restored or superseded, even after a timeout.
        [self note:@"fallback" detail:waitingForEcho ? @"Player acknowledged the write but did not confirm metadata" : @"Native request timed out; Spotify keeps playback ownership"];
    }
    if (![s[@"enabled"] boolValue]) {
        if (_pending && !_restoring) [self cancelWork];
        _pair = nil; _plan = nil; _acknowledged = _observed = NO;
        if (_ownedRecipe) _restoreNeeded = YES;
        // A live recipe owns this occurrence until its clean echo. Removing
        // its mode first makes the following recipe restore put auto back.
        // Departed occurrences can still drain their exact mode independently.
        if(!_pending && !_ownedRecipe && modesValid && now>=_retryAt &&
           [[_modes status][@"owned"] unsignedIntegerValue]>0) {
            NSDictionary *cleanup=[_modes nextOperationForIncomingTrack:nil error:&modeError];
            if(cleanup)[self beginModeOperation:cleanup snapshot:s];
        }
        [self restoreIfOwned:s];
        if(!_pending && !_ownedRecipe && recipesValid && now>=_retryAt){
            NSDictionary *cleanup=[_recipes nextCleanupOperationWithError:&recipeError];
            if(cleanup)[self beginRecipeCleanup:cleanup snapshot:s];
        }
        if(!_pending && !_ownedRecipe && modesValid && [[_recipes status][@"owned"] unsignedIntegerValue]==0 && now>=_retryAt) {
            NSDictionary *cleanup=[_modes nextOperationForIncomingTrack:nil error:&modeError];
            if(cleanup)[self beginModeOperation:cleanup snapshot:s];
        }
        if (!_pending && !_ownedRecipe) {
            BOOL cleanup=[[_modes status][@"owned"] unsignedIntegerValue]>0 || [[_recipes status][@"owned"] unsignedIntegerValue]>0;
            NSString *why=SGText(s[@"disabledReason"]);
            [self note:cleanup ? @"cleanup-pending" : @"off"
                detail:cleanup ? @"Waiting for owned records to restore their modes" : (why.length ? why : @"AutoDJ is off")];
        }
        return;
    }
    if (![self eligible:s]) {
        if ([s[@"airPlay"] boolValue] && ![s[@"localOutput"] boolValue]) {
            BOOL canOfferNativeMenu=[s[@"airPlayMenuEligible"] boolValue] && [s[@"playing"] boolValue] &&
                ![s[@"paused"] boolValue] && ![s[@"loading"] boolValue] && ![s[@"repeatingTrack"] boolValue] &&
                ![s[@"sing"] boolValue] && ![s[@"sleepTimerActive"] boolValue] &&
                fabs([s[@"speed"] doubleValue]-1.)<.001 && SGHasIdentity(s);
            SGSetNativeMenuQueueGate(s,canOfferNativeMenu ? @"airplay-local-audio-unavailable" : nil);
            [self recordMixGate:@"airplay-local-audio-unavailable" snapshot:s];
        }
        if ((_pending && !_restoring) || _pair) [self invalidate];
        [self restoreIfOwned:s];
        [self note:@"waiting" detail:SGText(s[@"reason"]).length ? s[@"reason"] : @"Waiting for a local streaming track and its next track"];
        return;
    }
    if (![self modeReady:s]) {
        if ((_pending && !_restoring) || _pair) [self invalidate];
        [self restoreIfOwned:s];
        [self prepareEntryWithoutNativeMode:s now:now];
        [self recordMixGate:@"native-mode-not-ready" snapshot:s];
        [self note:@"waiting-context" detail:@"Playback observed; waiting for verified native opt-in and reversible publication path"];
        return;
    }
    // An analyzed plan can yield the slot to fresh witnesses. The serialized
    // caller reaches this tick only after all prerequisite reads have drained.
    if(_publicationWaitingForQueue){
        NSDictionary *publication=_publicationWaitingForQueue;
        [self publish:publication[@"plan"] pair:publication[@"pair"] generation:_generation];
        return;
    }
    if ([s[@"currentPairOnly"] isEqual:@YES] && SGNativeMenuAlreadySelected(s) &&
        [self canUsePlayerMenuForSnapshot:s]) return;
    // Let the actual player request its menu before a SetQueue transaction
    // makes this pair ineligible. Never delay an end seek or an owned write.
    if ([s[@"currentPairOnly"] isEqual:@YES] && [s[@"contextURI"] isEqual:s[@"uri"]] &&
        [s[@"position"] doubleValue]<3 && [s[@"duration"] doubleValue]>45 &&
        !recommendationDuringDrain && [self canUsePlayerMenuForSnapshot:s]) {
        NSArray *identity=nativeMenuIdentity(s);
        if (identity && ![_menuWindowPair isEqual:identity]) {
            _menuWindowPair=[identity copy]; _menuWindowEnd=now+3;
        }
        if (identity && now<_menuWindowEnd) {
            [self note:@"player-menu" detail:@"Waiting for Spotify's current Search transition"];
            return;
        }
    }
    BOOL nativeRecommendation=recommendationDuringDrain||[self nativeAutoplayOwnsCurrentPlanning:s now:now];
    if((SGEntryRequiresOrderedProof(s)||nativeRecommendation) &&
       (!_autoActive||recommendationDuringDrain) && !_ownedRecipe && !_pending && !_restoring && !_restoreNeeded &&
       !_modeOperation && !_recipeCleanupOperation){
        if (SGNativeMenuAlreadySelected(s)) return;
        NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(s[@"orderedQueueWitness"],s,now);
        SGSetNativeMenuQueueGate(s,[admission[@"allowed"] isEqual:@YES] ? nil : admission[@"reason"]);
        if(![admission[@"allowed"]isEqual:@YES]){
            [self recordMixGate:admission[@"reason"]?:@"queue-pair-unconfirmed" snapshot:s];
            [self note:@"waiting-recommendation-proof" detail:admission[@"reason"]];return;
        }
    }
    if(_autoActive&&!recommendationDuringDrain){
        [self automaticTick:s now:now];
        if (_autoActive && !_plan && ![_firstRefreshBinding isEqual:SGPair(s)]) {
            NSString *gate=_autoPending ? @"automatic-transport-pending" :
                _firstRefreshCleanupPending ? @"prior-refresh-cleanup-pending" :
                _autoFault ? @"automatic-supervisor-fault" : @"automatic-awaiting-current-plan";
            [self recordMixGate:gate snapshot:s];
        }
        return;
    }
    if([self automaticWanted:s]&&_autoActive&&!recommendationDuringDrain){
        [self restoreIfOwned:s];
        if(!_ownedRecipe)[self note:@"native-fallback" detail:@"Automatic lookahead awaits a fresh admissible supervisor; no late current recipe is submitted"];
        return;
    }
    NSArray *pair = SGPair(s);
    if (![_pair isEqual:pair]) {
        if (!_restoring) {
            NSArray *loan=recommendationDuringDrain?_autoDrainRecommendationScope:nil;
            [self invalidatePlanning];
            // Representation of a new natural pair clears the old planner.
            // Keep the drain loan only if cancellation did not change playback.
            if(loan){
                if(!SGSamePair(_snapshot(),pair))return;
                _autoDrainRecommendationScope=loan;
            }
        }
        _pair = pair;
        if (![SGOccurrence(s) isEqual:_ownedOccurrence]) {
            [self clearOwnership];
        }
    }
    if (_suppressedPair) {
        if ([pair isEqual:_suppressedPair]) {
            if (_suppressedForInsufficientLead && isfinite(_suppressedLeadCutoff) &&
                isfinite([s[@"position"] doubleValue]) &&
                _suppressedLeadCutoff - [s[@"position"] doubleValue] >= 18) {
                _suppressedPair = nil;
                _suppressedForInsufficientLead = NO;
                _suppressedLeadCutoff = 0;
            } else {
                // A source-record miss is known to precede held-core admission.
                // Retry it once only after a newer fresh ordered witness proves the
                // same exact autoplay pair and the original cue still has lead time.
                if(SGAutoplaySourceMismatchRetryReady(_autoplayNativeReceipt,s,_plan,now,
                                                      _autoplayFreshEvidenceRetryUsed)){
                    _autoplayFreshEvidenceRetryUsed=YES;
                    _suppressedPair=nil;_pending=YES;_deadline=now+12;
                    [self publish:_plan pair:pair generation:_generation];
                }
                return;
            }
        } else {
            _suppressedPair = nil;
            _suppressedForInsufficientLead = NO;
            _suppressedLeadCutoff = 0;
        }
    }
    if (_restoreNeeded && _ownedRecipe) {
        [self recordMixGate:@"awaiting-owned-recipe-restore" snapshot:s];
        [self restoreIfOwned:s]; return;
    }
    if(!modesValid || !recipesValid || [_modes readinessForTrack:SGLeaseTrack(s,NO)]==SGAutoDJModeLeaseVeto ||
        [_modes readinessForTrack:SGLeaseTrack(s,YES)]==SGAutoDJModeLeaseVeto) {
        if(_pending)[self cancelWork];
        if(SGStagedPublication(s) && _ownedRecipe){_restoreNeeded=YES;[self restoreIfOwned:s];}
        [self note:@"fallback" detail:modeError ?: recipeError ?: @"Preserving explicit native track transition modes"]; return;
    }
    // A cancelled set may surface again after this UID is revisited. Recover only
    // the current record; a departed recipe can still be rendering its overlap.
    if(!_pending && !_ownedRecipe && now>=_retryAt &&
        [_recipes priorRecipeForOwnedTrack:SGLeaseTrack(s,NO)] &&
        [_recipes readinessForTrack:SGLeaseTrack(s,NO)]==SGAutoDJRecipeLeaseWaiting){
        NSDictionary *recovery=[_recipes restorationOperationForTrack:SGLeaseTrack(s,NO) error:&recipeError];
        if(recovery){[self beginRecipeCleanup:recovery snapshot:s];return;}
        [self note:@"cleanup-pending" detail:recipeError ?: @"Waiting to recover this song's earlier recipe"];return;
    }
    if(!_pending && now>=_retryAt&&!recommendationDuringDrain){
        NSDictionary *cleanup=[_recipes nextCleanupOperationWithError:&recipeError];
        if(cleanup){[self beginRecipeCleanup:cleanup snapshot:s];return;}
    }
    BOOL staged=SGStagedPublication(s);
    if(staged){
        NSDictionary *recipeMap=SGRecipeCurrentMap(s,now);
        _observed = _acknowledged && !recipeMap[SGTransactionKey] && [recipeMap[SGRecipeKey] isEqual:_ownedRecipe];
        // Track genuinely fresh post-ACK GetQueue reads where the outgoing recipe is still absent.
        // Only after observing a post-ACK absent readback may the runtime invoke a single bounded
        // supported-interface context rebind (e.g. updateWithContext:), never on an arbitrary timer.
        if (_acknowledged && _ownedRecipe && !_observed && !_ownedObserved && !_restoring && !_restoreNeeded &&
            [s[@"orderedQueueWitness"] isKindOfClass:NSDictionary.class]) {
            NSDictionary *w = s[@"orderedQueueWitness"];
            NSUInteger gen = [w[@"acceptedGeneration"] unsignedIntegerValue];
            NSDictionary *qMap = SGFreshOrderedCurrentMap(s, now);
            if (qMap && gen > _outgoingAckGeneration && gen != _stagedLastEmptyGen &&
                !qMap[SGTransactionKey] && !qMap[SGRecipeKey]) {
                _stagedLastEmptyGen = gen;
                ++_stagedPostAckEmptyReads;
                if (!_stagedRebindAttempted && !_stagedRebindPending && self.rebindSearchUpdate &&
                    isfinite(_stagedCutoff) && _stagedCutoff - [s[@"position"] doubleValue] >= 12) {
                    _stagedRebindAttempted = YES;
                    _stagedRebindPending = YES;
                    NSUInteger rebindGen = _generation;
                    NSUInteger rebindReq = _requestID;
                    __weak typeof(self) weak = self;
                    BOOL started = self.rebindSearchUpdate(s, _ownedRecipe, ^(BOOL submitted, BOOL accepted) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            typeof(self) self = weak;
                            if (!self || rebindGen != self->_generation || rebindReq != self->_requestID) return;
                            self->_stagedRebindPending = NO;
                            if (submitted && accepted) {
                                self->_outgoingAckGeneration = MAX(self->_outgoingAckGeneration, self->_stagedLastEmptyGen);
                                // Pre-refresh absence cannot establish the post-refresh baseline.
                                self->_stagedPostAckEmptyReads = 0;
                                if (self.invalidateQueueAfterWrite) self.invalidateQueueAfterWrite(NO);
                                double cap = isfinite(self->_stagedCutoff) ? fmax(self->_deadline, self->_clock() + 5) : self->_deadline;
                                self->_deadline = cap;
                                [self note:@"awaiting-state" detail:@"Context rebind submitted; waiting for fresh outgoing metadata echo"];
                            }
                        });
                    });
                    if (!started) _stagedRebindPending = NO;
                }
            }
        }
    }
    // A nil target performs only prior-ownership cleanup/confirmation. It cannot
    // acquire C simply because B just became current and its candidate is unplanned.
    BOOL holdFirstIncomingMode=nativeRecommendation||[self firstPairHoldIncomingMode:s now:now];
    if(!_pending && now>=_retryAt&&!holdFirstIncomingMode) {
        NSDictionary *target=(staged || (SGSourceProbe(s)&&![self automaticWanted:s]) || SGFutureReserved(s)) ? nil : SGLeaseTrack(s,YES);
        NSDictionary *operation=[_modes nextOperationForIncomingTrack:target error:&modeError];
        if (!operation && target && !modeError && _portableIncomingAck)
            operation=[self retryInterruptedPortableMode:s now:now];
        if(operation){[self beginModeOperation:operation snapshot:s];return;}
    }
#if SG_DRIVER
    if([s[@"diagnosticFuturePairExclusive"]isEqual:@YES]&&!_ownedRecipe){
        [self note:@"future-awaiting-arm" detail:@"Diagnostic future owner reserves new acquisition; normal cleanup remains active"];return;
    }
#endif
    // Deny NEW diagnostic work only after ordinary prior-ownership cleanup.
    // Unavailable evidence must never stall cleanup or silently use UI bounds.
    double sourceA=0,sourceB=0;
    if(SGSourceProbe(s) && ![self automaticWanted:s] && (!staged ||
       (!_ownedRecipe && (!SGPlanDurations(s,now,&sourceA,&sourceB) || [s[@"position"] doubleValue]>15)))) {
        if(_ownedRecipe)_restoreNeeded=YES;
        if(_pending && !_restoring)[self cancelWork];
        [self restoreIfOwned:s];
        if(_restoring)return;
        [self note:_ownedRecipe ? @"cleanup-pending" : @"waiting-source-bounds"
            detail:@"Source-bound diagnostic requires fresh exact-pair evidence and an early presentation window"];
        return;
    }
    if(staged && _observed && _ownedObserved && !_pending &&
       [_modes readinessForTrack:SGLeaseTrack(s,YES)]!=SGAutoDJModeLeaseReady) {
        // Catalogue freshness/early exposure is required for B admission too.
        // Expiry cannot retract an already accepted, fully observed A/B pair.
        double sourceA=0,sourceB=0;
        if(SGSourceProbe(s) && ![self automaticWanted:s] && (!SGPlanDurations(s,now,&sourceA,&sourceB) || [s[@"position"] doubleValue]>15)) {
            _restoreNeeded=YES;[self cancelWork];[self restoreIfOwned:s];
            [self note:@"cleanup-pending" detail:@"Source-bound diagnostic B activation window ended; restoring owned recipe"];return;
        }
        if (_stagedCutoff-[s[@"position"] doubleValue]<8 &&
            [self awaitingAppliedFadesAt:[s[@"position"] doubleValue] snapshot:s]) {
            [self note:@"awaiting-state" detail:@"Waiting for the already applied native fade pair"];
            return;
        }
        // One full 8s mode/echo deadline must fit before the immutable safe cutoff.
        if(_stagedCutoff-[s[@"position"] doubleValue]<8) {
            _restoreNeeded=YES;[self cancelWork];[self restoreIfOwned:s];
            [self note:@"cleanup-pending" detail:@"Staged incoming activation window expired; restoring owned recipe"];return;
        }
#if SG_DRIVER
        if([s[@"diagnosticHoldIncomingRecipeRefresh"] isEqual:@YES]) {
            [self note:@"waiting-native-refresh" detail:@"Diagnostic holds incoming activation for the app-owned current recipe refresh check"];return;
        }
#endif
        if(now>=_retryAt){
            NSDictionary *operation=[_modes nextOperationForIncomingTrack:SGLeaseTrack(s,YES) error:&modeError];
            if(operation){[self beginModeOperation:operation snapshot:s];return;}
        }
    }
    if((!staged || _acknowledged) && [_modes readinessForTrack:SGLeaseTrack(s,YES)]!=SGAutoDJModeLeaseReady &&
       !holdFirstIncomingMode) {
        if (!_pending && [s[@"currentPairOnly"] isEqual:@YES] &&
            [_modes incomingRetryExhaustedForTrack:SGLeaseTrack(s,YES)]) {
            [self note:@"fallback" detail:@"Player did not apply the incoming mode after one retry"];
            return;
        }
        if(!_pending)[self note:@"waiting-incoming" detail:modeError ?: @"Waiting for the incoming song's authoritative AutoDJ mode"];
        return;
    }
    NSDictionary *recipeMap=SGRecipeCurrentMap(s,now);
    _observed = _acknowledged && !recipeMap[SGTransactionKey] && [recipeMap[SGRecipeKey] isEqual:_ownedRecipe];
    if(staged && _observed && [_modes readinessForTrack:SGLeaseTrack(s,YES)]==SGAutoDJModeLeaseReady)_stagedWaitingIncoming=NO;
    if (_observed && ([_phase isEqual:@"awaiting-state"] || (staged && [_phase isEqual:@"awaiting-incoming"]))) {
        [self note:@"scheduled" detail:[NSString stringWithFormat:@"%@ / %@, %@ bars, outgoing %.2f s → incoming %.2f s",
            _plan[@"strategy"] ?: @"Native", _plan[@"effectVariant"] ?: @"original", _plan[@"durationBars"],
            [_plan[@"startAms"] doubleValue] / 1000, [_plan[@"startBms"] doubleValue] / 1000]];
    }
    if (_pending || _acknowledged || now < _retryAt) return;
    // The promoted player can still reapply the previous incoming metadata
    // during its overlap. Keep the next recipe off that unsettled slot.
    if(nativeRecommendation&&[self nativeAutoplayPreviousOverlapActive:s]){
        [self note:@"waiting-recommendation-overlap" detail:@"Waiting for the previous recommendation overlap to finish"];
        return;
    }
    id<SGAutoDJNativeTransport> transport = _transport;
    if (!transport) { [self note:@"waiting" detail:@"Waiting for Spotify's native transport"]; return; }
    if (_mixabilityStopped) return;
    if (s[@"searchFallbackStart"] && !_ownedRecipe) {
        NSDictionary *outgoing=SGLeaseTrack(s,NO);
        if ([_modes priorModeForOwnedTrack:outgoing] &&
            [_modes readinessForTrack:outgoing]==SGAutoDJModeLeaseWaiting) {
            [self note:@"waiting-outgoing" detail:@"Waiting for the prior outgoing mode to settle"];
            return;
        }
    }
    if (_mixabilityReady) { [self analyze:s]; return; }
    if (_fetchAttempts >= 2) { _mixabilityStopped = YES; return; }
    NSString *error;
    NSArray *uris = @[s[@"uri"], s[@"nextURI"]];
    NSData *request = SGAutoDJMixabilityFetchRequest(uris, &error);
    if (!request) { _mixabilityStopped = YES; [self note:@"fallback" detail:error]; return; }
    ++_fetchAttempts; ++_requests;
    _fetching = _pending = YES; _deadline = now + 8;
    NSUInteger generation = _generation, requestID = ++_requestID; _responseReceived = NO;
    [self note:@"prefetching" detail:@"Resolving native mixability for the current and next track"];
    __weak typeof(self) weak = self;
    _lifetime = [transport callSingle:@"spotify.mdata_esperanto.proto.MetadataService" method:@"Fetch"
        payload:request onResponse:^(NSData *data) {
        NSData *bytes = [data isKindOfClass:NSData.class] && data.length <= 65536 ? [data copy] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weak;
            if (!self || generation != self->_generation || requestID != self->_requestID ||
                !self->_pending || self->_responseReceived) return;
            if (self->_clock() >= self->_deadline) { [self tick]; return; }
            self->_responseReceived = YES;
            self->_pending = self->_fetching = NO; self->_lifetime = nil;
            NSDictionary *fresh = self->_snapshot();
            [self reconcileOwnership:fresh];
            if (generation != self->_generation || ![self eligible:fresh] || ![self modeReady:fresh] ||
                !SGSamePair(fresh, pair) || self->_restoreNeeded || [SGPair(fresh) isEqual:self->_suppressedPair]) {
                [self invalidate]; return;
            }
            NSString *failure;
            SGAutoDJMixabilityReadiness readiness = bytes ? SGAutoDJMixabilityFetchReadiness(bytes, uris, &failure) : SGAutoDJMixabilityMalformed;
            if (readiness == SGAutoDJMixabilityReady) {
                self->_mixabilityReady = YES;
                [self analyze:fresh];
            } else {
                self->_mixabilityStopped = readiness != SGAutoDJMixabilityUnknown || self->_fetchAttempts >= 2;
                SGRecordMixEvent(fresh,@"analysis",@"mixability-unavailable",failure,nil);
                self->_retryAt = self->_clock() + 10;
                [self note:@"fallback" detail:failure ?: (readiness == SGAutoDJMixabilityUnavailable ?
                    @"Native mixability is unavailable for this pair" : readiness == SGAutoDJMixabilityMalformed ?
                    @"Native mixability response was malformed" : @"Native mixability is unresolved for this pair")];
            }
        });
    }];
}

- (BOOL)beginQueueChange {
    if(!NSThread.isMainThread||_queueChangePending)return NO;
    NSDictionary *s=_snapshot();double now=_clock();
    BOOL receiptDebtKnown=!_firstRefreshCleanupDebt||
        (_firstRefreshReceipt&&!_firstRefreshCleanupUnknown&&!_firstRefreshUnknown&&
         !_firstRefreshCleanupPending&&SGCurrentRefreshIdentityMatches(_firstRefreshReceipt,s));
    if(!isfinite(now)||_pending||_lifetime||_metadataToken||_modeOperation||_recipeCleanupOperation||
       _currentRestoreRecipeToken||_firstRefreshPending||_firstRefreshUnknown||!receiptDebtKnown||
       _firstRefreshCleanupPending||_firstRefreshCleanupUnknown||_autoPending||_futureExclusive||
       !_ownedRecipe||!_acknowledged||!_observed||!_ownedObserved||_restoreNeeded||_restoring||
       ![_pair isEqual:SGPair(s)]||![_ownedOccurrence isEqual:SGOccurrence(s)])return NO;
    NSDictionary *current=SGFreshOrderedCurrentMap(s,now),*next=SGFreshOrderedNextRow(s,now);
    NSDictionary *w=[s[@"orderedQueueWitness"]isKindOfClass:NSDictionary.class]?s[@"orderedQueueWitness"]:nil;
    NSString *revision=SGText(w[@"queueRevision"]);
    if(!current||![current[SGRecipeKey]isEqual:_ownedRecipe]||current[SGTransactionKey]||
       !revision.length||next[@"metadata"][SGTransactionKey]||
       ![next[@"uri"]isEqual:s[@"nextURI"]]||![next[@"uid"]isEqual:s[@"nextUID"]])return NO;
    SGDJClearSourceClock(&_sourceClock);
    _queueChangePair=[SGPair(s)copy];_queueChangeRevision=[revision copy];
    _queueChangeCurrentMap=[current copy];_queueChangeNextMap=[next copy];_queueChangePending=YES;
    [self cancelEntryPreparation:@"queue-change-admission"];
    return YES;
}

- (BOOL)finishQueueChangeAfterFreshQueueRead {
    if(!NSThread.isMainThread||!_queueChangePending)return NO;
    NSDictionary *s=_snapshot();double now=_clock();NSArray *expected=_queueChangePair;
    NSDictionary *oldCurrent=_queueChangeCurrentMap,*oldNext=_queueChangeNextMap;
    NSString *oldRevision=_queueChangeRevision;_queueChangePending=NO;_queueChangePair=nil;_queueChangeRevision=nil;_queueChangeCurrentMap=nil;_queueChangeNextMap=nil;
    NSDictionary *current=SGFreshOrderedCurrentMap(s,now),*next=SGFreshOrderedNextRow(s,now);
    NSDictionary *w=[s[@"orderedQueueWitness"]isKindOfClass:NSDictionary.class]?s[@"orderedQueueWitness"]:nil;
    NSString *revision=SGText(w[@"queueRevision"]);
    BOOL preserved=isfinite(now)&&[SGPair(s)isEqual:expected]&&[_pair isEqual:expected]&&
        [_ownedOccurrence isEqual:SGOccurrence(s)]&&current&&[current isEqual:oldCurrent]&&[next isEqual:oldNext]&&
        [current[SGRecipeKey]isEqual:_ownedRecipe]&&
        !current[SGTransactionKey]&&revision.length&&![revision isEqual:oldRevision]&&
        [next[@"uri"]isEqual:s[@"nextURI"]]&&[next[@"uid"]isEqual:s[@"nextUID"]];
    return preserved;
}

- (void)musicalEvidenceAvailableForURI:(NSString *)uri kind:(NSString *)kind {
    NSDictionary *s=_snapshot();
    if (![s[@"enabled"] boolValue] || !SGHasIdentity(s) || (![uri isEqual:s[@"uri"]] && ![uri isEqual:s[@"nextURI"]])) return;
    if (_acknowledged || _ownedRecipe || _metadataToken || _restoring || _queueChangePending) return;
    NSArray *pair=SGPair(s);
    if (![_musicalEvidencePair isEqual:pair]) {
        _musicalEvidencePair=pair;
        _musicalEvidenceSources=[NSMutableSet set];
    }
    NSArray *source=@[uri,kind];
    if ([_musicalEvidenceSources containsObject:source]) return;
    [_musicalEvidenceSources addObject:source];
    ++_musicalRevision;
}
// Called only after both exact requested tracks resolved true in this generation.
- (void)analyze:(NSDictionary *)s {
    NSArray *pair = SGPair(s);
    double now = _clock();
    double outgoingDuration=0,incomingDuration=0;
    if (!SGPlanDurations(s,now,&outgoingDuration,&incomingDuration)) {
        [self recordMixGate:@"fresh-source-lengths-missing" snapshot:s];
        [self cancelWork]; [self note:@"waiting-source-bounds" detail:@"Waiting for source lengths for the current and next tracks"]; return;
    }
    if (SGSourceProbe(s) && ![self automaticWanted:s] && [s[@"position"] doubleValue]>15) {
        [self recordMixGate:@"diagnostic-early-window-ended" snapshot:s];
        [self cancelWork]; [self note:@"waiting-source-bounds" detail:@"The early diagnostic window ended"]; return;
    }
    if([self automaticWanted:s]&&[_firstRefreshState isEqual:@"preparing-first-A-B"]&&
       SGAutoDJContextKindForURI(s[@"contextURI"])==SGAutoDJContextPlaylist&&!SGFreshOrderedCurrentMap(s,now)){
        [self note:@"waiting-playlist-source" detail:@"Waiting for the resolved playlist occurrence before choosing source timing"];
        return;
    }
    NSDictionary *sourceProof=SGNeedsPairBounds(s)?SGVerifiedNativeSourceBounds(s,now):nil;
#if SG_DRIVER
    if(!sourceProof&&SGSourceProbe(s))sourceProof=SGAutoDJDiagnosticSourceBounds(s,now);
#endif
    NSString *sourceToken=[sourceProof[@"token"] copy];
    NSString *error;
    NSData *request = SGAutoDJComputedTransitionsRequest(s[@"uri"], s[@"nextURI"], 1, 1, &error);
    if (!request) { _retryAt = now + 30; [self note:@"fallback" detail:error]; return; }
    _pending = YES; _deadline = now + 8; NSUInteger generation = _generation; ++_requests;
    NSUInteger requestID = ++_requestID; _responseReceived = NO;
#if SG_DRIVER
    const double requestStartedAt=now;
#endif
    [self note:@"analyzing" detail:@"Preparing the next pair's analyzed beat and phrase candidates"];
    __weak typeof(self) weak = self;
    _lifetime = [self readCandidates:request response:^(NSData *data) {
        if (![data isKindOfClass:NSData.class] || data.length > 4 * 1024 * 1024) return;
        NSData *bytes = [data copy];
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weak;
            if (!self || generation != self->_generation || requestID != self->_requestID ||
                !self->_pending || self->_responseReceived) return;
            self->_responseReceived = YES;
#if SG_DRIVER
            const double responseReceivedAt=self->_clock();
#endif
            self->_styleMenu=bytes;
            self->_styleOccurrence=SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"]);
            NSUInteger musicRevision=self->_musicalRevision;
            NSDictionary *renderWindow=self->_renderSourceWindow;
            BOOL haveDirectWriter=self->_autoplayRecipeSubmitter!=nil;
            double earlierSeconds=haveDirectWriter ? SGDJSourceClockProjection(&self->_sourceClock,s,outgoingDuration) : 0.;
            double rankStarted=self->_clock();
            SGRankMusicalEvidence(^dispatch_block_t {
            NSString *failure;
            NSDictionary *plan=nil;
            NSDictionary *outgoingEchoFallbackPlan=nil;
            BOOL incomparable=NO;
#if SG_DRIVER
            NSDictionary *candidateAudit=nil;
            BOOL pinEnabled=[s[@"diagnosticRecipeSelectorEnabled"] isEqual:@YES];
            NSString *audition=SGText(s[@"diagnosticStyleAudition"]);
            if(![audition isEqual:@"geometry-linear-8s"])_geometryTrialSpent=NO;
            id pin=s[@"diagnosticRecipeSelectorSHA256"];
            id expectedResponse=s[@"diagnosticExpectedNativeResponseSHA256"];
            if((pinEnabled||audition.length)&&!sourceToken){failure=@"incomparable: verified source-duration bounds are unavailable";incomparable=YES;}
            else if(pinEnabled&&!SGDiagnosticRecipeHashValid(pin)){failure=@"incomparable: diagnostic recipe SHA256 is missing or invalid";incomparable=YES;}
            else if(pinEnabled&&expectedResponse&&(!SGDiagnosticRecipeHashValid(expectedResponse)||
                ![SGDiagnosticNativeResponseSHA256(bytes)isEqualToString:[expectedResponse lowercaseString]])){
                failure=@"incomparable: native response SHA256 changed since A/B candidate discovery";incomparable=YES;
            }
            else if(pinEnabled){
                plan=SGDiagnosticPinnedStreamingPlan(bytes,s[@"uri"],s[@"nextURI"],outgoingDuration,
                    incomingDuration,[s[@"position"] doubleValue],[s[@"blendSeconds"] doubleValue],SGPairSeed(s),0,
                    audition,pin,&failure);
                if(plan){NSMutableDictionary *bound=[plan mutableCopy];
                    bound[@"diagnosticSelectorBinding"]=SGDiagnosticRecipeBinding(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"],sourceToken,pin);
                    if(expectedResponse)bound[@"expectedNativeResponseSHA256"]=[expectedResponse lowercaseString];
                    bound[@"diagnosticComparisonStatus"]=@"comparable";plan=[bound copy];}
                else {failure=[@"incomparable: " stringByAppendingString:failure?:@"pinned recipe is not an eligible native candidate"];incomparable=YES;}
            }else if(audition.length){
                NSDictionary *ordered=s[@"orderedQueueWitness"];
                NSDictionary *firstNext=[ordered[@"nextTracks"] isKindOfClass:NSArray.class]&&[ordered[@"nextTracks"] count]?
                    ordered[@"nextTracks"][0]:nil;
                if([audition isEqual:@"geometry-linear-8s"]){
                    NSDictionary *regularPlan=SGAutoDJStreamingDJPlanWithCandidateAudit(bytes,s[@"uri"],s[@"nextURI"],
                        outgoingDuration,incomingDuration,[s[@"position"]doubleValue],[s[@"blendSeconds"]doubleValue],
                        SGPairSeed(s),0,&candidateAudit,&failure);
                    BOOL exactAutoplayPair=[ordered[@"currentProvider"]isEqual:@"autoplay"]&&
                        [firstNext[@"provider"]isEqual:@"autoplay"];
                    NSDictionary *geometryAdmission=SGAutoDJStreamingGeometryTrialEligibility(regularPlan);
                    if(_geometryTrialSpent||!exactAutoplayPair||![geometryAdmission[@"eligible"]isEqual:@YES])
                        plan=regularPlan;
                    else{
                        NSString *geometryFailure=nil;
                        plan=SGAutoDJStreamingGeometryAuditionPlanMatchingRecipeSHA256(bytes,s[@"uri"],s[@"nextURI"],
                            outgoingDuration,incomingDuration,[s[@"position"]doubleValue],[s[@"blendSeconds"]doubleValue],
                            SGPairSeed(s),regularPlan[@"recipeSHA256"],&geometryFailure);
                        if(!plan){plan=regularPlan;failure=nil;}
                    }
                }else
                plan=SGAutoDJStreamingStyleAuditionPlan(bytes,s[@"uri"],s[@"nextURI"],outgoingDuration,
                    incomingDuration,[s[@"position"] doubleValue],[s[@"blendSeconds"] doubleValue],SGPairSeed(s),audition,&failure);
                incomparable=plan==nil;
            }else
#endif
            {
                // Classify the captured queue when this request began. Publication
                // independently requires the same pair and a fresh queue receipt.
                BOOL exactAutoplay = SGHasExactAutoplayRecommendationPair(s, now);
                NSDictionary *admission = SGAutoDJOrderedCurrentPairAdmission(s[@"orderedQueueWitness"], s, now);
                BOOL manualNext = [admission[@"allowed"] boolValue] && [admission[@"nextProvider"] isEqual:@"queue"];
                NSDictionary *liveAudit = nil;
                double shownDuration = [s[@"duration"] doubleValue];
                NSDictionary *promotion = sourceToken.length ? SGActivePromotionEnvelope(s, now, outgoingDuration, incomingDuration) : nil;
                if ([s[@"currentPairOnly"] isEqual:@YES]) {
                    plan=SGAutoDJSpotifyMenuPlan(bytes,s[@"uri"],s[@"nextURI"],
                        shownDuration>0 ? MIN(shownDuration,outgoingDuration) : outgoingDuration,
                        incomingDuration,[s[@"position"] doubleValue],SGAutoDJPrefersLongOverlap());
                    BOOL preserve=plan && [plan[@"renderDurationSeconds"] doubleValue]>=20. &&
                        [plan[@"renderDurationSeconds"] doubleValue]<=32.01 &&
                        fabs([plan[@"speedA"] doubleValue]-1.)<=.035 &&
                        ([plan[@"matchedPreference"] length] || [plan[@"nativeOriginal"] boolValue]) &&
                        ![plan[@"dj"][@"unsafe"] boolValue];
                    // A verified manual -> station return has a renderer
                    // handoff and can use the same phrase window as Search.
                    // A queue-only metadata write cannot extend a short fade.
                    BOOL canExtend=![admission[@"manualCurrentVerified"] boolValue] ||
                        ([admission[@"manualTrackStationReturn"] isEqual:@YES] &&
                         SGRecommendationPublicationAdmitted(admission) && promotion!=nil);
                    if (!preserve && sourceToken.length && shownDuration>0 && canExtend) {
                        double limit=SGDJBoundSourceWindow(renderWindow,SGOccurrence(s),outgoingDuration,
                            SGPerformanceLimit(promotion,outgoingDuration,shownDuration));
                        BOOL direct=haveDirectWriter && SGRecommendationPublicationAdmitted(admission) &&
                            [SGFreshOrderedNextRow(s,now)[@"provider"] isEqual:@"autoplay"] &&
                            SGNativeRecommendationContextReady(s);
                        double searchFloor=SGDJWindowSearchFloor([s[@"position"] doubleValue],SGStagedPublication(s),direct);
                        NSDictionary *window=SGAutoDJPerformancePlanForPlayback(bytes,s[@"uri"],s[@"nextURI"],
                            outgoingDuration,incomingDuration,limit,searchFloor,SGAutoDJPrefersLongOverlap(),
                            promotion[@"preparedEntryMs"],direct && exactAutoplay ? earlierSeconds : 0.,
                            manualNext && [s[@"manualPairOnly"] boolValue]);
                        if (window) {
                            NSMutableDictionary *chosen=[window mutableCopy];
                            chosen[@"presentationDurationSeconds"]=@(shownDuration);
                            if (promotion) chosen[@"activePromotionEnvelope"]=promotion;
                            plan=[chosen copy];
                        }
                    }
                    if (plan && ![plan[@"nativeRecipeTimingPolicy"] hasPrefix:@"phrase-"] && SGAutoDJPrefersLongOverlap() && [plan[@"renderDurationSeconds"] doubleValue]<16. &&
                        (!plan[@"matchedPreference"] || [plan[@"matchedPreference"] isEqual:@"Automatic"])) {
                        NSDictionary *longPlan=SGAutoDJStreamingStagedDJPlanForQueue(bytes,s[@"uri"],s[@"nextURI"],
                            outgoingDuration,incomingDuration,shownDuration,[s[@"position"] doubleValue],
                            [s[@"blendSeconds"] doubleValue],SGPairSeed(s),exactAutoplay,manualNext,NULL,NULL);
                        double length=[longPlan[@"renderDurationSeconds"] doubleValue];
                        double limit=shownDuration>0 ? MIN(shownDuration,outgoingDuration) : outgoingDuration;
                        if ([longPlan[@"djMixCandidate"] boolValue] && length>[plan[@"renderDurationSeconds"] doubleValue]+.5 &&
                            [longPlan[@"startAms"] doubleValue]+MAX(length*1000.,[longPlan[@"durationMs"] doubleValue])<=limit*1000.+.5 &&
                            [longPlan[@"incomingEndSourceSeconds"] doubleValue]<=incomingDuration+.001) {
                            NSMutableDictionary *chosen=[longPlan mutableCopy];
                            chosen[@"menuCount"]=plan[@"menuCount"]; chosen[@"menuMax"]=plan[@"menuMax"];
                            plan=[chosen copy];
                        }
                    }
                }
                // With both playback clocks verified, score the full source first.
                // The bounded fallback below still applies when that proof is absent.
                if (promotion && !plan) {
                    NSDictionary *native = SGAutoDJStreamingCurrentDJPlanForQueue(bytes, s[@"uri"], s[@"nextURI"], outgoingDuration,
                        incomingDuration, outgoingDuration, [s[@"position"] doubleValue],
                        [s[@"blendSeconds"] doubleValue], SGPairSeed(s), exactAutoplay, manualNext, &liveAudit, &failure);
                    // The extended DJ variant may move the entire overlap ahead
                    // of promotion. Prefer a fitting unshifted phrase in that case.
                    if ([native[@"startAms"] doubleValue]+[native[@"durationMs"] doubleValue]<=shownDuration*1000.) {
                        NSDictionary *phrase=SGAutoDJSpotifyMenuPlan(bytes,s[@"uri"],s[@"nextURI"],
                            outgoingDuration,incomingDuration,[s[@"position"] doubleValue],SGAutoDJPrefersLongOverlap());
                        double phraseEnd=[phrase[@"startAms"] doubleValue]+[phrase[@"durationMs"] doubleValue];
                        if (phraseEnd>shownDuration*1000. && phraseEnd<=outgoingDuration*1000.+.5 &&
                            [phrase[@"durationMs"] doubleValue]<=32000.) native=phrase;
                    }
                    double endMs = [native[@"startAms"] doubleValue] + fmax([native[@"durationMs"] doubleValue],
                        [native[@"renderDurationSeconds"] doubleValue] * 1000.);
                    if ([native[@"djMixCandidate"] isEqual:@YES] && isfinite(endMs) && endMs <= outgoingDuration * 1000. + .5) {
                        NSMutableDictionary *sourceBound = [native mutableCopy];
                        sourceBound[@"activePromotionEnvelope"] = promotion;
                        sourceBound[@"presentationDurationSeconds"] = @(shownDuration);
                        sourceBound[@"requiresRecommendationQueueProof"] = @YES;
                        plan = [sourceBound copy];
                    }
                }
                if (!plan) plan = SGAutoDJStreamingCurrentDJPlanForQueue(bytes, s[@"uri"], s[@"nextURI"], outgoingDuration,
                    incomingDuration, shownDuration, [s[@"position"] doubleValue],
                    [s[@"blendSeconds"] doubleValue], SGPairSeed(s), exactAutoplay, manualNext, &liveAudit, &failure);
#if SG_DRIVER
                candidateAudit = liveAudit;
#endif
                BOOL manualReturn=[admission[@"allowed"] isEqual:@YES] &&
                    [admission[@"manualCurrentVerified"] isEqual:@YES] &&
                    [admission[@"providerPolicy"] isEqual:@"manual-current-to-autoplay-next-zero-v1"];
                if (![plan[@"djMixCandidate"] boolValue] && sourceToken.length &&
                    [s[@"currentPairOnly"] boolValue] && shownDuration>0 &&
                    (manualReturn || (manualNext && SGManualQueueNextAdmission(SGFreshOrderedNextRow(s,now),s,now)))) {
                    NSDictionary *shorter=SGAutoDJQueuedMenuPlan(bytes,s[@"uri"],s[@"nextURI"],
                        MIN(shownDuration,outgoingDuration),incomingDuration,[s[@"position"] doubleValue]);
                    if (shorter) { plan=shorter; failure=nil; }
                }
                const double presentationDuration = [s[@"duration"] doubleValue];
                if (![plan[@"djMixCandidate"] isEqual:@YES] && sourceToken.length &&
                    presentationDuration > 0 && presentationDuration < outgoingDuration &&
                    [admission[@"allowed"] isEqual:@YES] && SGHasIdentity(s)) {
                    NSString *recoveryFailure=nil;NSDictionary *recoveryAudit=nil;
                    NSDictionary *recovered=SGAutoDJStreamingCurrentRetimedPlan(bytes,s[@"uri"],s[@"nextURI"],
                        outgoingDuration,incomingDuration,[s[@"position"]doubleValue],[s[@"blendSeconds"]doubleValue],
                        presentationDuration,SGPairSeed(s),exactAutoplay,&recoveryAudit,&recoveryFailure);
                    BOOL postVocalTail=[recovered[@"postVocalTailHandoff"]isEqual:@YES];
                    BOOL fitting=recovered&&[recovered[@"djMixCandidate"]isEqual:@YES]&&
                        (postVocalTail||[recovered[@"presentationRetimedByWholeBars"]isEqual:@YES])&&
                        isfinite([recovered[@"startAms"]doubleValue])&&
                        [recovered[@"startAms"]doubleValue]+fmax([recovered[@"durationMs"]doubleValue],
                            [recovered[@"renderDurationSeconds"]doubleValue]*1000.)<=presentationDuration*1000.+.5&&
                        isfinite([recovered[@"startBms"]doubleValue])&&
                        [recovered[@"startBms"]doubleValue]>=0;
                    if(fitting){
                        NSMutableDictionary *marked=[recovered mutableCopy];
                        marked[@"validatedAnalysisPolicyFallback"]=@YES;
                        marked[@"analysisPolicyFallback"]=postVocalTail ? @"same-response-post-vocal-tail" : @"same-response-current-pair-whole-bar-outgoing-retime";
                        marked[@"requiresRecommendationQueueProof"]=@YES;
                        plan=[marked copy];failure=nil;
                    }else if(recoveryFailure.length){
                        failure=[NSString stringWithFormat:@"%@; bounded native retiming unavailable: %@",
                            failure?:@"Current planner rejected all candidates",recoveryFailure];
                    }
#if SG_DRIVER
                    if(recoveryAudit){
                        NSMutableDictionary *combined=[candidateAudit mutableCopy]?:[NSMutableDictionary dictionary];
                        combined[@"validatedAnalysisPolicyFallback"]=@YES;
                        combined[@"analysisPolicyFallbackStatus"]=fitting?@"accepted-retimed-native-candidate":@"rejected";
                        combined[@"analysisPolicyFallbackAudit"]=recoveryAudit;
                        candidateAudit=[combined copy];
                    }
#endif
                }
                if([s[@"orderedQueueWitness"][@"currentProvider"]isEqual:@"autoplay"]&&
                   [plan[@"djMixCandidate"]isEqual:@NO]){
                    outgoingEchoFallbackPlan=plan;
                    failure=plan[@"fallbackReason"]?:@"No suitable DJ technique for the recommendations";
                    plan=nil;
                }
            }
            if((SGSourceProbe(s)||SGNeedsPairBounds(s)) && plan) {
                double aEnd=([plan[@"startAms"] doubleValue]+[plan[@"durationMs"] doubleValue])/1000.;
                double span=[plan[@"durationMs"] doubleValue]/1000.;
                if([plan[@"isBeatmatched"] boolValue])span*=[plan[@"speedB"] doubleValue]/[plan[@"speedA"] doubleValue];
                double bEnd=[plan[@"startBms"] doubleValue]/1000.+span;
                // Typed catalogue milliseconds need none of the presentation
                // rounding allowance used by the general planner.
                if(!isfinite(aEnd)||!isfinite(bEnd)||aEnd>outgoingDuration||bEnd>incomingDuration) {
                    plan=nil;failure=@"Selected recipe exceeds an exact catalogue source bound";
#if SG_DRIVER
                    if(pinEnabled){incomparable=YES;failure=[@"incomparable: " stringByAppendingString:failure];}
#endif
                }
            }
            if(plan&&sourceToken){NSMutableDictionary*boundPlan=[plan mutableCopy];boundPlan[@"sourceDurationToken"]=sourceToken;
                if ([s[@"manualPairOnly"] boolValue]) {
                    boundPlan[@"manualPairBound"]=@YES;
                    boundPlan[@"requiresRecommendationQueueProof"]=@YES;
                    boundPlan[@"presentationDurationSeconds"]=s[@"duration"];
                }
                boundPlan[@"sourceDurationProof"]=sourceProof[@"proof"];
                boundPlan[@"outgoingSourceSeconds"]=@(outgoingDuration);boundPlan[@"incomingSourceSeconds"]=@(incomingDuration);plan=[boundPlan copy];}
            if(outgoingEchoFallbackPlan&&sourceToken){NSMutableDictionary *fallback=[outgoingEchoFallbackPlan mutableCopy];
                fallback[@"sourceDurationToken"]=sourceToken;fallback[@"sourceDurationProof"]=sourceProof[@"proof"];
                fallback[@"outgoingSourceSeconds"]=@(outgoingDuration);fallback[@"incomingSourceSeconds"]=@(incomingDuration);
                fallback[@"pairOccurrence"]=SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"]);
#if SG_DRIVER
                if([s[@"diagnosticMixBusFilterAudition"]isEqual:@YES]){
                    NSDictionary *base=SGAutoDJOutgoingTransitionInspectMixBusBase(
                        [s[@"controlRevision"]unsignedLongLongValue],
                        [SGText(s[@"uri"]) UTF8String],[SGText(s[@"uid"]) UTF8String]);
                    const BOOL clean=[base[@"available"]isEqual:@YES]&&[base[@"readOnly"]isEqual:@YES]&&
                        [base[@"exactRouteVerified"]isEqual:@YES]&&[base[@"completeOutgoingEffectMetadata"]isEqual:@YES]&&
                        [base[@"noNativeFilterFamilyMetadata"]isEqual:@YES]&&[base[@"noEchoFamilyMetadata"]isEqual:@YES]&&
                        [base[@"noReverbFamilyMetadata"]isEqual:@YES];
                    if(clean){fallback[@"mixBusFilterAuditionRequested"]=@YES;fallback[@"mixBusBaseProof"]=base;
                        fallback[@"mixBusScope"]=@"mixBus";fallback[@"nativeOverlayWritten"]=@NO;
                        fallback[@"auditionOnly"]=@YES;fallback[@"candidateNativeEffectVariant"]=fallback[@"effectVariant"]?:@"unknown";}
                    else {fallback[@"mixBusFilterAuditionRejected"]=@YES;fallback[@"mixBusBaseProof"]=base?:@{};}
                }
#endif
                outgoingEchoFallbackPlan=[fallback copy];}
            if(plan){NSMutableDictionary *bound=[plan mutableCopy];
                bound[@"pairOccurrence"]=SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"]);
                if([s[@"orderedQueueWitness"][@"currentProvider"]isEqual:@"autoplay"])
                    bound[@"requiresRecommendationQueueProof"]=@YES;
#if SG_DRIVER
                bound[@"diagnosticSelectorConfiguration"]=SGDiagnosticRecipeConfiguration(s);
#endif
                plan=[bound copy];}
#if SG_DRIVER
            if(candidateAudit){NSMutableDictionary *auditStatus=[candidateAudit mutableCopy];
                auditStatus[@"plannerStatus"]=plan?@"accepted-native-plan":@"rejected-native-plan";
                if (plan) {
                    NSArray *selectionKeys = @[@"technique", @"effectVariant", @"recipeSHA256",
                        @"startAms", @"startBms", @"durationMs", @"isBeatmatched",
                        @"presentationShiftMilliseconds"];
                    NSMutableDictionary *selection = [NSMutableDictionary dictionary];
                    for (NSString *key in selectionKeys) {
                        if (plan[key]) selection[key] = plan[key];
                    }
                    auditStatus[@"selectedTransition"] = [selection copy];
                }
                auditStatus[@"plannerFailureReason"]=plan?NSNull.null:(failure?:@"Native response produced no eligible plan");
                candidateAudit=[auditStatus copy];}
            double decodeFinishedAt=NSProcessInfo.processInfo.systemUptime;
            NSDictionary *timing=@{@"requestStartedAt":@(requestStartedAt),@"responseReceivedAt":@(responseReceivedAt),
                @"responseLagSeconds":@(responseReceivedAt-requestStartedAt),@"decodeFinishedAtSystemUptime":@(decodeFinishedAt),
                @"requestStatus":@"analyzing",@"requestKind":@"production-planner",
                @"presentationDurationSeconds":s[@"duration"]?:NSNull.null,
                @"outgoingPositionSeconds":s[@"position"]?:NSNull.null,
                @"outgoingDurationSeconds":@(outgoingDuration),@"incomingDurationSeconds":@(incomingDuration),@"requestID":@(requestID)};
            SGArchiveNativePlanResponse(bytes,SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"]),
                @"production-planner",plan?nil:(failure?:@"Native response produced no eligible plan"),candidateAudit,timing);
#endif
            return [^{
                typeof(self) self = weak;
                if (!self || generation != self->_generation || requestID != self->_requestID || !self->_pending) return;
                if (self->_clock() >= self->_deadline) { [self tick]; return; }
                self->_lifetime = nil;
                SGRecordMixEvent(s,@"analysis",plan?@"planned":@"rejected",plan?nil:failure,
                    plan ?: @{@"presentationDurationSeconds":s[@"duration"]?:@0,@"outgoingSourceSeconds":@(outgoingDuration)});
                if (!plan) {
                    self->_pending = NO; self->_retryAt = self->_clock() + 15;
                    if([s[@"diagnosticMixBusFilterAudition"]isEqual:@YES]){
                        if([outgoingEchoFallbackPlan[@"mixBusFilterAuditionRequested"]isEqual:@YES])
                            [self stageLiveOutgoingEchoForPlan:outgoingEchoFallbackPlan analyzedSnapshot:s];
                        else self->_liveEchoAnalysisStatus=@{@"state":@"mixbus-filter-rejected",
                            @"reason":@"current-base-effect-families-not-proven-clean",
                            @"pairOccurrence":outgoingEchoFallbackPlan[@"pairOccurrence"]?:@{},
                            @"mixBusBaseProof":outgoingEchoFallbackPlan[@"mixBusBaseProof"]?:@{},
                            @"mixBusScope":@"mixBus",@"nativeOverlayWritten":@NO};
                    }else [self stageLiveOutgoingEchoForPlan:outgoingEchoFallbackPlan analyzedSnapshot:s];
                    BOOL terminalFirstAnalysis=self->_currentRecipeRefreshSubmitter&&
                        [self->_firstRefreshState isEqual:@"preparing-first-A-B"]&&
                        [self->_firstRefreshBinding isEqual:SGPair(s)]&&
                        !self->_firstRefreshPending&&!self->_firstRefreshUnknown&&
                        !self->_firstRefreshCleanupUnknown&&!self->_firstRefreshCleanupDebt&&
                        !self->_firstRefreshCleanupPending&&!self->_firstRefreshReceipt&&
                        !self->_ownedRecipe&&!self->_acknowledged&&!self->_ownedObserved&&
                        !self->_modeOperation&&!self->_recipeCleanupOperation&&
                        !self->_outgoingModeToken&&!self->_outgoingRecipeToken&&!self->_metadataToken;
                    if(terminalFirstAnalysis){
                        self->_firstPairStageFailed=YES;self->_firstPairStaging=NO;self->_firstPairModeReleasePending=NO;
                        self->_firstRefreshState=@"first-A-B-fallback";
                        self->_firstRefreshResult=@{@"fallback":@YES,@"reason":failure?:@"first-current-analysis-no-plan"};
                    }
#if SG_DRIVER
                    if(incomparable)self->_diagnosticRecipeComparison=@{@"state":@"incomparable",
                        @"path":@"current",@"pairOccurrence":SGPlanOccurrence(s,s[@"uri"],s[@"uid"],s[@"nextURI"],s[@"nextUID"]),
                        @"reason":failure?:@"Unavailable recipe"};
#endif
                    [self note:incomparable?@"incomparable":@"fallback" detail:failure ?: @"No suitable analyzed transition; Spotify keeps its fallback"];
                    return;
                }
                [self publish:plan pair:pair generation:generation];
            } copy];
            }, ^BOOL{
                typeof(self) self=weak;
                if (!self || self->_musicalRevision==musicRevision || generation!=self->_generation ||
                    requestID!=self->_requestID || !self->_pending || self->_acknowledged || self->_ownedRecipe ||
                    ![self->_musicalEvidencePair isEqual:pair]) return NO;
                double finished=self->_clock();
                return finished+fmax(.5,finished-rankStarted+.25)<self->_deadline;
            });
        });
    }];
}

- (void)updateMixingPresentation:(NSDictionary *)s {
    NSDictionary *receipt=_mixingPresentation;BOOL same=receipt!=nil;
    for(NSString *key in @[@"uri",@"uid",@"sessionID",@"contextURI",@"playbackID",@"controlRevision"])
        same=same&&[s[key]isEqual:receipt[key]];
    double start=[receipt[@"startMilliseconds"]doubleValue]/1000.,duration=[receipt[@"durationMilliseconds"]doubleValue]/1000.,position=[s[@"position"]doubleValue];
    BOOL active=same&&[self eligible:s]&&[self modeReady:s]&&isfinite(start)&&start>=0&&isfinite(duration)&&duration>0&&
        isfinite(position)&&position>=start&&position<start+duration;
    _mixingStatus=@{@"active":@(active),@"progress":@(active?(position-start)/duration:0),@"plannedWindow":@YES,@"audioRenderVerified":@NO};
}
- (void)reconcileAppliedControlRevision:(NSDictionary *)snapshot occurrence:(NSDictionary *)occurrence {
    NSDictionary *receipt = _autoplayNativeReceipt;
    NSDictionary *prior = receipt[@"occurrence"];
    if (![receipt[@"state"] isEqual:@"applied"] || !prior ||
        [prior[@"controlRevision"] isEqual:occurrence[@"controlRevision"]]) return;
    NSMutableDictionary *identity = [prior mutableCopy];
    identity[@"controlRevision"] = occurrence[@"controlRevision"];
    if (![identity isEqual:occurrence] || ![self eligible:snapshot] || ![self modeReady:snapshot]) return;
    double now = _clock();
    NSDictionary *admission = SGAutoDJOrderedCurrentPairAdmission(snapshot[@"orderedQueueWitness"],snapshot,now);
    if (!SGRecommendationPublicationAdmitted(admission)) return;
    NSDictionary *map = SGRecipeCurrentMap(snapshot,now);
    NSString *encoded = SGText(map[SGRecipeKey]);
    NSData *bytes = encoded.length && encoded.length <= 65536 ?
        [[NSData alloc] initWithBase64EncodedString:encoded options:0] : nil;
    BOOL matches = bytes.length && [SGRecipeSHA256(bytes) isEqual:receipt[@"recipeSHA256"]];
    if (!encoded.length) {
        NSDictionary *expected = receipt[@"reply"][@"outgoingTrackInfo"][@"expectedOutgoingFields"];
        matches = [expected[@"audio.fade_out_start_time"] length] &&
            [expected[@"audio.fade_out_duration"] length] &&
            [map[@"audio.fade_out_start_time"] isEqual:expected[@"audio.fade_out_start_time"]] &&
            [map[@"audio.fade_out_duration"] isEqual:expected[@"audio.fade_out_duration"]];
    }
    if (!matches) return;
    NSMutableDictionary *updated = [receipt mutableCopy];
    updated[@"occurrence"] = occurrence;
    _autoplayNativeReceipt = [updated copy];
}
- (NSDictionary *)playerAppliedAutoplayPair:(NSDictionary *)snapshot {
    [self reconcileAppliedControlRevision:snapshot occurrence:SGPlanOccurrence(snapshot,snapshot[@"uri"],snapshot[@"uid"],snapshot[@"nextURI"],snapshot[@"nextUID"])];
    NSDictionary *receipt=_autoplayNativeReceipt;
    NSString *technique=SGText(receipt[@"technique"]);
    if (![receipt[@"state"]isEqual:@"applied"] || [receipt[@"auditionOnly"]isEqual:@YES] ||
        !technique.length || [technique isEqual:@"conservative-fallback"] || [technique isEqual:@"crossfade"])
        return nil;
    NSDictionary *occurrence=SGPlanOccurrence(snapshot,snapshot[@"uri"],snapshot[@"uid"],
        snapshot[@"nextURI"],snapshot[@"nextUID"]);
    if (!occurrence || ![receipt[@"occurrence"]isEqual:occurrence] ||
        ![self eligible:snapshot] || ![self modeReady:snapshot]) return nil;
    NSDictionary *admission=SGAutoDJOrderedCurrentPairAdmission(snapshot[@"orderedQueueWitness"],snapshot,_clock());
    if (!SGRecommendationPublicationAdmitted(admission)) return nil;
    NSDictionary *reply=receipt[@"reply"];
    double start=[receipt[@"startAms"]doubleValue],duration=[receipt[@"durationMs"]doubleValue];
    NSDictionary *outgoingInfo=[reply[@"outgoingTrackInfo"] isKindOfClass:NSDictionary.class]?
        reply[@"outgoingTrackInfo"]:@{};
    NSDictionary *expectedOutgoing=[outgoingInfo[@"expectedOutgoingFields"] isKindOfClass:NSDictionary.class]?
        outgoingInfo[@"expectedOutgoingFields"]:@{};
    NSDictionary *after=[outgoingInfo[@"after"] isKindOfClass:NSDictionary.class]?outgoingInfo[@"after"]:@{};
    BOOL installedCue=[outgoingInfo[@"trackInfoMatches"]isEqual:@YES] &&
        [outgoingInfo[@"attacherMatches"]isEqual:@YES] &&
        [expectedOutgoing[@"audio.fade_out_start_time"] isEqual:@(llround(start)).stringValue] &&
        [expectedOutgoing[@"audio.fade_out_duration"] isEqual:@(llround(duration)).stringValue] &&
        [after[@"outStartMs"] isEqual:@(llround(start))] &&
        [after[@"outDurationMs"] isEqual:@(llround(duration))];
    if (![outgoingInfo[@"attacherMatches"]isEqual:@YES] ||
        ![reply[@"pendingProviderTiming"][@"armed"]isEqual:@YES] ||
        ![reply[@"outgoingRetention"][@"retained"]isEqual:@YES] ||
        !isfinite(start) || start<=0 || !isfinite(duration) || duration<=0) return nil;
    return @{@"uri":occurrence[@"outgoingURI"], @"uid":occurrence[@"outgoingUID"],
        @"sessionID":occurrence[@"sessionID"], @"playbackID":occurrence[@"playbackID"],
        @"contextURI":occurrence[@"contextURI"], @"nextURI":occurrence[@"incomingURI"],
        @"nextUID":occurrence[@"incomingUID"], @"controlRevision":occurrence[@"controlRevision"],
        @"startAms":receipt[@"startAms"], @"durationMs":receipt[@"durationMs"],
        @"nativeOutgoingCueReadback":@(installedCue),
        @"dj":receipt[@"dj"] ?: @{}, @"mixBeatSeconds":receipt[@"mixBeatSeconds"] ?: @0, @"transitionStyle":receipt[@"transitionStyle"] ?: @"Automatic", @"tempoBridge":receipt[@"tempoBridge"] ?: @{}, @"nativeRateA":receipt[@"nativeRateA"] ?: @1,
        @"nativeRateB":receipt[@"nativeRateB"] ?: @1, @"isBeatmatched":receipt[@"isBeatmatched"] ?: @NO,
        @"startBms":receipt[@"startBms"] ?: @0,
        @"runtimeGeneration":@(_generation),
        @"planGeneration":receipt[@"requestID"] ?: @(_requestID),
        @"recipeIdentity":receipt[@"recipeSHA256"] ?: @"",
        @"outgoingSourceSeconds":[receipt[@"outgoingSourceSeconds"] isKindOfClass:NSNumber.class] ? receipt[@"outgoingSourceSeconds"] : @0,
        @"incomingSourceSeconds":[receipt[@"incomingSourceSeconds"] isKindOfClass:NSNumber.class] ? receipt[@"incomingSourceSeconds"] : @0,
        @"presentationDurationSeconds": [receipt[@"playbackPresentationDurationSeconds"] isKindOfClass:NSNumber.class] ?
            receipt[@"playbackPresentationDurationSeconds"] : @0,
        @"incomingEndSeconds":[receipt[@"incomingEndSourceSeconds"] isKindOfClass:NSNumber.class] ?
            receipt[@"incomingEndSourceSeconds"] : @0,
        @"incomingEndMeasured":@([receipt[@"incomingEndSourceSeconds"] isKindOfClass:NSNumber.class] &&
            [receipt[@"incomingEndSourceSeconds"] doubleValue] > 0)};
}

// UI only. A native ACK can precede the metadata echo or survive its absence.
// Never use this signal to drive tempo, held artwork or a Mixing indication.
- (void)rememberBadgeForPlan:(NSDictionary *)plan binding:(NSArray *)binding {
    _preparedBadge=nil;
    if (!binding || ![plan[@"djMixCandidate"] isEqual:@YES] || !SGText(plan[@"recipe"]).length ||
        [plan[@"fallback"] boolValue] || [plan[@"nativeFallback"] boolValue] ||
        [plan[@"nativeRecipeConservativeOriginalFallback"] boolValue]) return;
    _preparedBadge=@{@"binding":[binding copy],@"start":plan[@"startAms"]?:@0,
                     @"span":plan[@"durationMs"]?:@0,@"recipe":plan[@"recipe"]};
}

// A paused local player may release its audio unit. Only the display can
// reuse the acknowledged receipt; renderer admission still requires playback.
- (BOOL)eligibleForBadge:(NSDictionary *)s {
    if ([self eligible:s]) return YES;
    BOOL retained = [s[@"pauseResumeReadyPair"] isKindOfClass:NSDictionary.class];
    BOOL paused = [s[@"paused"] boolValue];
    return (paused || (retained && [s[@"playing"] boolValue])) && [s[@"enabled"] boolValue] &&
        ![s[@"repeatingTrack"] boolValue] && ![s[@"sing"] boolValue] &&
        ([s[@"localOutput"] boolValue] || retained) &&
        fabs([s[@"speed"] doubleValue] - 1) < .001;
}

- (BOOL)hasAcknowledgedMixBadge {
    if (!NSThread.isMainThread) return NO;
    if (_preparedBadge && !_restoring && !_restoreNeeded && !_autoFault && !_futureCleaning &&
        !((_firstPairStageFailed || _firstRefreshUnknown) && [_firstRefreshBinding isEqual:_preparedBadge[@"binding"]])) {
        NSDictionary *now=_snapshot();
        NSDictionary *map=[now[@"metadata"] isKindOfClass:NSDictionary.class] ? now[@"metadata"] : nil;
        NSString *recipe=SGText(map[SGRecipeKey]);
        double pos=[now[@"position"] doubleValue]*1000., cue=[_preparedBadge[@"start"] doubleValue],
            span=[_preparedBadge[@"span"] doubleValue];
        if (SGHasIdentity(now) && SGSamePair(now,_preparedBadge[@"binding"]) && [self eligibleForBadge:now] &&
            (!recipe.length || [recipe isEqual:_preparedBadge[@"recipe"]]) &&
            isfinite(pos) && pos>=0 && isfinite(cue) && cue>=0 && isfinite(span) && span>0 && pos<cue+span)
            return YES;
    }
    if (!_acknowledged || !_ownedRecipe.length || !_pair ||
        _restoring || _restoreNeeded || _stagedWaitingIncoming || _futureCleaning || _autoFault ||
        ![_ownedRecipe isEqual:_plan[@"recipe"]] || ![_plan[@"djMixCandidate"] isEqual:@YES] ||
        [_plan[@"nativeRecipeConservativeOriginalFallback"] boolValue] ||
        [_plan[@"fallback"] boolValue] || [_plan[@"nativeFallback"] boolValue]) return NO;
    NSDictionary *s = _snapshot();
    if (!SGHasIdentity(s) || !SGSamePair(s,_pair) || ![_ownedOccurrence isEqual:SGOccurrence(s)] ||
        (_firstPairStageFailed && [_firstRefreshBinding isEqual:_pair]) || ![self eligibleForBadge:s]) return NO;
    NSDictionary *metadata = [s[@"metadata"] isKindOfClass:NSDictionary.class] ? s[@"metadata"] : nil;
    if (SGText(metadata[SGRecipeKey]).length && ![_ownedRecipe isEqual:metadata[SGRecipeKey]]) return NO;
    double start = [_plan[@"startAms"] doubleValue], span = [_plan[@"durationMs"] doubleValue];
    double position = [s[@"position"] doubleValue]*1000.;
    return isfinite(start) && start>=0 && isfinite(span) && span>0 &&
        isfinite(position) && position>=0 && position<start+span;
}

- (NSDictionary *)presentationForPlan:(NSDictionary *)plan binding:(NSArray *)binding requestID:(NSNumber *)requestID {
    NSArray *outgoing=binding[0];
    return @{@"uri":outgoing[0], @"uid":outgoing[1], @"sessionID":outgoing[2],
        @"playbackID":outgoing[3], @"contextURI":outgoing[4], @"nextURI":binding[1],
        @"nextUID":binding[2], @"controlRevision":binding[4], @"startAms":plan[@"startAms"]?:@0,
        @"durationMs":plan[@"durationMs"]?:@0,
        @"startBms":plan[@"startBms"]?:@0,
        @"runtimeGeneration":@(_generation),
        @"planGeneration":requestID,
        @"dj":plan[@"dj"] ?: @{}, @"mixBeatSeconds":plan[@"mixBeatSeconds"] ?: @0, @"transitionStyle":plan[@"transitionStyle"] ?: @"Automatic", @"tempoBridge":plan[@"tempoBridge"] ?: @{}, @"nativeRateA":plan[@"speedA"] ?: @1,
        @"nativeRateB":plan[@"speedB"] ?: @1, @"isBeatmatched":plan[@"isBeatmatched"] ?: @NO,
        @"recipeIdentity":plan[@"recipeSHA256"] ?: plan[@"recipe"] ?: @"",
        @"presentationDurationSeconds": plan[@"presentationDurationSeconds"] ?: @0,
        @"presentationRetimedByWholeBars": plan[@"presentationRetimedByWholeBars"] ?: @NO,
        @"presentationShiftMilliseconds": plan[@"presentationShiftMilliseconds"] ?: @0,
        @"outgoingSourceSeconds": plan[@"outgoingSourceSeconds"] ?: @0,
        @"incomingSourceSeconds": [plan[@"incomingSourceSeconds"] isKindOfClass:NSNumber.class] ? plan[@"incomingSourceSeconds"] : @0,
        @"incomingEndSeconds":@(([plan[@"startBms"] doubleValue] + [plan[@"durationMs"] doubleValue] *
            ([plan[@"isBeatmatched"] boolValue] && [plan[@"speedA"] doubleValue] > 0 ?
                [plan[@"speedB"] doubleValue] / [plan[@"speedA"] doubleValue] : 1.)) / 1000.),
        @"incomingEndMeasured":@NO};
}

// A completed native refresh already verified the ordered current recipe.
// Use it only while that exact receipt still owns this playback occurrence.
- (NSDictionary *)verifiedRefreshPair:(NSDictionary *)live {
    NSDictionary *badge=_preparedBadge, *plan=badge[@"appliedPlan"];
    if (!plan || !live || _queueChangePending || _firstRefreshPending || _firstRefreshCleanupPending ||
        _firstRefreshUnknown || _firstRefreshCleanupUnknown || _firstPairStageFailed ||
        _restoring || _restoreNeeded || _autoFault || _futureCleaning || _stagedWaitingIncoming ||
        ![badge[@"generation"] isEqual:@(_generation)] ||
        ![badge[@"receipt"] isEqual:_firstRefreshReceipt] ||
        ![badge[@"binding"] isEqual:SGPair(live)] || ![self eligible:live] ||
        ![self modeReady:live] || [live[@"loading"] boolValue] || [live[@"sing"] boolValue]) return nil;
    NSDictionary *metadata=live[@"metadata"];
    NSDictionary *ordered=SGFreshOrderedCurrentMap(live,_clock());
    for (NSDictionary *map in @[metadata ?: @{},ordered ?: @{}]) {
        if (map[SGTransactionKey] || [map[SGModeKey] isEqual:@"off"] ||
            (SGText(map[SGRecipeKey]).length && ![map[SGRecipeKey] isEqual:badge[@"recipe"]])) return nil;
    }
    double pos=[live[@"position"] doubleValue]*1000., cue=[badge[@"start"] doubleValue], span=[badge[@"span"] doubleValue];
    if (!isfinite(pos) || pos<0 || !isfinite(cue) || cue<=0 || !isfinite(span) || span<=0 || pos>=cue+span) return nil;
    NSDictionary *pair=[self presentationForPlan:plan binding:badge[@"binding"] requestID:badge[@"requestID"]];
    if (![badge[@"verifiedFades"] boolValue]) return pair;
    NSMutableDictionary *materialized=[pair mutableCopy];
    materialized[@"nativeOutgoingCueReadback"]=@YES;
    materialized[@"incomingEndMeasured"]=@YES;
    if (badge[@"incomingEnvelope"]) materialized[@"incomingEnvelope"]=badge[@"incomingEnvelope"];
    return [materialized copy];
}

- (NSDictionary *)playerMixReadyPair {
    if (!NSThread.isMainThread) return nil;
    NSDictionary *fresh = _snapshot();
    NSDictionary *autoplay = [self playerAppliedAutoplayPair:fresh];
    if (autoplay) return autoplay;
    // A narrowed Spotify menu prepares the badge. Mixing still requires the
    // independent two-source audio witness in StreamingAutoDJ.
    NSDictionary *menu;
    @synchronized(NSProcessInfo.class) { menu=nativeMenuSelectedOccurrence; }
    NSDictionary *selection=menu[@"plan"];
    if (selection && [menu[@"identity"] isEqual:nativeMenuIdentity(fresh)] &&
        [menu[@"revision"] isEqual:fresh[@"controlRevision"]] &&
        [menu[@"sessionID"] isEqual:fresh[@"sessionID"]] && [menu[@"contextURI"] isEqual:fresh[@"contextURI"]] &&
        [self canUsePlayerMenuForSnapshot:fresh] &&
        [fresh[@"position"] doubleValue]*1000 < [selection[@"startAms"] doubleValue]+[selection[@"durationMs"] doubleValue]) {
        NSMutableDictionary *ready=[[fresh dictionaryWithValuesForKeys:@[@"uri",@"uid",@"sessionID",@"playbackID",
            @"contextURI",@"nextURI",@"nextUID",@"controlRevision"]] mutableCopy];
        [ready addEntriesFromDictionary:@{@"startAms":selection[@"startAms"],@"startBms":selection[@"startBms"]?:@0,
            @"durationMs":selection[@"durationMs"],@"incomingEndSeconds":selection[@"incomingEndSourceSeconds"]?:@0,
            @"incomingEndMeasured":@NO,@"runtimeGeneration":@(_generation),@"planGeneration":menu[@"revision"],
            @"nativeRateA":selection[@"speedA"]?:@1, @"nativeRateB":selection[@"speedB"]?:@1,
            @"isBeatmatched":selection[@"isBeatmatched"]?:@NO,@"dj":selection[@"dj"] ?: @{}, @"mixBeatSeconds":selection[@"mixBeatSeconds"] ?: @0, @"transitionStyle":selection[@"transitionStyle"] ?: @"Automatic", @"tempoBridge":@{},
            @"recipeIdentity":selection[@"recipeSHA256"]?:selection[@"recipe"],@"playerMenu":@YES}];
        return [ready copy];
    }
    NSDictionary *verified=[self verifiedRefreshPair:fresh];
    if (verified) return verified;
    if (!_pair || !_plan || !_ownedRecipe.length) return nil;
    NSString *technique=SGText(_plan[@"nativeRecipeTechnique"]).length?
        SGText(_plan[@"nativeRecipeTechnique"]):SGText(_plan[@"technique"]);
    // The suitability family describes overlap geometry. A short nonbeat
    // filter can still be an admitted DJ technique on crossfade geometry.
    BOOL admittedTechnique = technique.length && ![technique isEqual:@"conservative-fallback"] &&
        ![technique isEqual:@"crossfade"] &&
        ([_plan[@"djMixCandidate"] isEqual:@YES] ||
         (![_plan[@"djMixCandidate"] isEqual:@NO] && ![SGText(_plan[@"suitability"]) isEqual:@"crossfade"]));
    BOOL pendingCurrent=_pending;
    if(_pending&&_autoActive&&_autoPending&&_futureAction&&!_autoDraining&&!_futureCleaning&&!_autoFault&&
       !_firstRefreshPending&&!_firstRefreshCleanupPending&&!_firstRefreshUnknown&&!_firstRefreshCleanupUnknown){
        NSArray *following=[fresh[@"futureIdentities"]isKindOfClass:NSArray.class]?fresh[@"futureIdentities"]:nil;
        if(following.count>=2&&[following[0]isKindOfClass:NSDictionary.class]&&[following[1]isKindOfClass:NSDictionary.class]){
            NSArray *head=@[SGText(following[0][@"uri"]),SGText(following[0][@"uid"])];
            NSArray *next=@[SGText(following[1][@"uri"]),SGText(following[1][@"uid"])];
            NSDictionary *current=SGFreshOrderedCurrentMap(fresh,_clock());
            BOOL currentUncontested=[current[SGRecipeKey]isEqual:_ownedRecipe];
            pendingCurrent=!(currentUncontested&&[_autoCurrent[@"out"]isEqual:@[SGText(fresh[@"uri"]),SGText(fresh[@"uid"])]]&&
                [_autoCurrent[@"in"]isEqual:head]&&[head isEqual:@[SGText(fresh[@"nextURI"]),SGText(fresh[@"nextUID"])]]&&
                [_futureAction[@"outgoingIdentity"]isEqual:head]&&[_futureAction[@"incomingIdentity"]isEqual:next]);
        }
    }
    if (!admittedTechnique || !_ownedObserved ||
        !_acknowledged || !_observed || pendingCurrent || _restoring || _stagedWaitingIncoming || _restoreNeeded ||
        ![_ownedRecipe isEqual:SGText(_plan[@"recipe"])] || [_plan[@"nativeRecipeConservativeOriginalFallback"] isEqual:@YES] ||
        [_plan[@"fallback"] isEqual:@YES] || [_plan[@"nativeFallback"] isEqual:@YES]) return nil;
    if (!fresh || ![_ownedOccurrence isEqual:SGOccurrence(fresh)] || !SGSamePair(fresh, _pair) ||
        (_firstPairStageFailed && [_firstRefreshBinding isEqual:SGPair(fresh)]) ||
        ![self eligible:fresh] || ![self modeReady:fresh]) return nil;
    return [self presentationForPlan:_plan binding:_pair requestID:@(_requestID)];
}

- (NSInteger)playerMixPresentationState {
    return [self playerMixReadyPair] != nil;
}

- (NSDictionary *)status {
    NSDictionary *statusSnapshot=_snapshot();double statusNow=_clock();
    NSDictionary *currentMap=SGFreshOrderedCurrentMap(statusSnapshot,statusNow);
    BOOL orderedRecipeMatch=currentMap&&_ownedRecipe.length&&
        [currentMap[SGRecipeKey] isEqual:_ownedRecipe]&&!currentMap[SGTransactionKey];
    NSMutableDictionary *result = [@{@"phase":_phase ?: @"waiting", @"detail":_detail ?: @"",
        @"rendererBackend":@"spotify-native-two-track", @"recipeAcknowledged":@(_acknowledged),
        @"recipeObserved":@(_observed), @"rendererAttached":@(_acknowledged && _observed && !_stagedWaitingIncoming &&
            !(_firstPairStageFailed&&[_firstRefreshBinding isEqual:SGPair(statusSnapshot)])),
        @"audioRenderVerified":@NO, @"nativeOutgoingModeConsumed":@(_ownedModeConsumed),
        @"lastOwnershipMismatch":_lastOwnershipMismatch ?: @{},
        @"lastNativeDeadline":_lastNativeDeadline ?: @{},
        @"pending":@(_pending), @"requests":@(_requests), @"commits":@(_commits),
        @"timeouts":@(_timeouts), @"cancellations":@(_cancellations),
        @"orderedCurrentRecipeMatch":@(orderedRecipeMatch),
        @"orderedCurrentMapFresh":@(currentMap!=nil),
        @"mixabilityReady":@(_mixabilityReady), @"mixabilityAttempts":@(_fetchAttempts),
        @"mixabilityStopped":@(_mixabilityStopped)} mutableCopy];
    result[@"clubOrder"]=_clubStatus ?: @"idle";
    result[@"firstTransition"] = @{@"state":_firstRefreshState?:@"waiting-first-pair",
        @"binding":_firstRefreshBinding?:@[],@"deadline":@(_firstPairDeadline),
        @"refreshDeadline":@(_firstRefreshDeadline),@"pending":@(_firstRefreshPending),
        @"acceptanceUnknown":@(_firstRefreshUnknown||_firstRefreshCleanupUnknown),@"result":_firstRefreshResult?:@{},
        @"nativeReceipt":_firstRefreshReceipt?:@{},@"cleanupDebt":@(_firstRefreshCleanupDebt),
        @"cleanupPending":@(_firstRefreshCleanupPending),@"cleanupResult":_firstRefreshCleanupResult?:@{},
        @"cleanupRetryAt":@(_firstRefreshCleanupRetryAt),
        @"cleanupLastAttemptAt":_firstRefreshCleanupAttemptEvidence[@"capturedAt"]?:@0,
        @"cleanupBlockedReason":[self firstRefreshCleanupBlockForSnapshot:statusSnapshot now:statusNow]?:
            ((_firstRefreshCleanupDebt&&!_currentRecipeRefreshSubmitter)?@"native-cleanup-adapter-unavailable":@"")};
    if (_plan) {
        NSMutableDictionary *plan = [_plan mutableCopy]; [plan removeObjectForKey:@"recipe"];
        result[@"plan"] = plan;
    }
    result[@"entryFlow"]=[self entryFlowStatus:statusSnapshot now:statusNow];
    if(SGEntryRequiresOrderedProof(statusSnapshot))
        result[@"searchQueueAdmission"]=SGAutoDJOrderedCurrentPairAdmission(statusSnapshot[@"orderedQueueWitness"],statusSnapshot,statusNow);
    result[@"mixingWindow"]=_mixingStatus?:@{@"active":@NO};
    result[@"outgoingEchoHandoff"]=SGAutoDJLiveOutgoingEchoStatus();
    result[@"nativeAutoplayEchoAnalysis"]=_liveEchoAnalysisStatus?:@{@"state":@"idle"};
    result[@"nativeAutoplayEchoTiming"]=_liveEchoTimingStatus?:@{@"state":@"unobserved",
        @"reason":@"no-exact-occurrence-presentation-clock-samples",@"nativeCueAlignmentVerified":@NO};
    if (_autoplayNativeReceipt) result[@"autoplayNativeHandoff"]=_autoplayNativeReceipt;
    if(_futurePair)result[@"futurePair"]=[self futurePairStatus];
    if(_autoClaims)result[@"lookahead"]=[self automaticStatus];
    result[@"recipeOwnership"]=[_recipes status];
    result[@"modeOwnership"]=[_modes status];
#if SG_DRIVER
    // Keep mode-cleanup diagnosis separate from its ownership ledger. The ledger
    // says what remains owned; these bounded fields tell us whether OFF has
    // actually submitted a restore and whether the exact current queue witness
    // is still fresh enough to prove its result.
    NSDictionary *modeQueue=[statusSnapshot[@"orderedQueueWitness"] isKindOfClass:NSDictionary.class]?
        statusSnapshot[@"orderedQueueWitness"]:nil;
    NSNumber *modeQueueGeneration=SGCanonicalEpoch(modeQueue,@"acceptedGeneration");
    double modeQueueReceived=[modeQueue[@"receivedAt"] doubleValue];
    NSArray *modeQueueBinding=[self futureNativeBinding:statusSnapshot];
    BOOL modeQueueFresh=modeQueue&&modeQueueGeneration&&modeQueueGeneration.unsignedLongLongValue>0&&
        [modeQueue[@"currentComplete"] isEqual:@YES]&&
        [modeQueue[@"boundIdentity"] isEqual:modeQueueBinding]&&isfinite(modeQueueReceived)&&
        modeQueueReceived>=0&&modeQueueReceived<=statusNow&&statusNow-modeQueueReceived<=1;
    NSUInteger exactCurrentRows=0;
    for(id raw in [statusSnapshot[@"trackRecords"] isKindOfClass:NSArray.class]?statusSnapshot[@"trackRecords"]:@[]){
        if(![raw isKindOfClass:NSDictionary.class])continue;
        if([raw[@"sessionID"] isEqual:statusSnapshot[@"sessionID"]]&&
           [raw[@"contextURI"] isEqual:statusSnapshot[@"contextURI"]]&&
           [raw[@"uri"] isEqual:statusSnapshot[@"uri"]]&&[raw[@"uid"] isEqual:statusSnapshot[@"uid"]])++exactCurrentRows;
    }
    result[@"diagnosticModeCleanup"]=@{
        @"operationKind":_modeOperation[@"kind"]?:@"",
        @"operationID":_modeOperation[@"operationID"]?:@0,
        @"acknowledged":@(_modeAcknowledged),@"pending":@(_pending),@"restoring":@(_restoring),
        @"owned":([_modes status][@"owned"]?:@0),
        @"exactCurrentPlayerRows":@(exactCurrentRows),
        @"queueWitnessFreshBoundComplete":@(modeQueueFresh),
        @"queueWitnessGeneration":modeQueueGeneration?:@0,
        @"queueWitnessAge":@(modeQueueFresh?statusNow-modeQueueReceived:-1),
        @"queueCanonicalMode":modeQueueFresh?(modeQueue[@"currentCanonicalMode"]?:@"unknown"): @"unknown",
        @"queueCurrentHasMode":@(modeQueueFresh&&[modeQueue[@"currentMetadata"] isKindOfClass:NSDictionary.class]&&
            modeQueue[@"currentMetadata"][SGModeKey]!=nil),
        @"queueCurrentHasTransaction":@(modeQueueFresh&&[modeQueue[@"currentMetadata"] isKindOfClass:NSDictionary.class]&&
            modeQueue[@"currentMetadata"][SGTransactionKey]!=nil)
    };
    if(_diagnosticInheritedQueueReplayState)
        result[@"inheritedQueueReplay"]=@{@"state":_diagnosticInheritedQueueReplayState,
            @"attempted":@(_diagnosticInheritedQueueReplayAttempted),@"rendererVerified":@NO,
            @"incomingModeLeaseReady":@NO,@"attemptGeneration":@(_diagnosticInheritedQueueReplayGeneration)};
    if(_firstRefreshEvidence)result[@"firstRefreshEvidence"]=_firstRefreshEvidence;
    result[@"diagnosticRecipeComparison"]=_diagnosticRecipeComparison?:@{};
    if(_diagnosticPublishedRecipeEvidence)result[@"publishedRecipeEvidence"]=_diagnosticPublishedRecipeEvidence;
    if(_plan[@"pairOccurrence"]){
        NSDictionary *evidence=SGDiagnosticPairQueueEvidence(statusSnapshot[@"orderedQueueWitness"],_plan,statusNow);
        result[@"currentPairRecipeEvidence"]=evidence;
        if([evidence[@"available"]isEqual:@YES])_diagnosticCurrentRecipeEvidence=evidence;
    }
    if(_futurePlan[@"pairOccurrence"]){
        result[@"futurePairRecipeEvidence"]=SGDiagnosticPairQueueEvidence(_diagnosticRecipeQueue,_futurePlan,statusNow);
    }
    if(_diagnosticCurrentRecipeEvidence)result[@"lastCurrentPairRecipeEvidence"]=_diagnosticCurrentRecipeEvidence;
    if(_diagnosticFutureRecipeEvidence)result[@"lastFuturePairRecipeEvidence"]=_diagnosticFutureRecipeEvidence;
#endif
    return result;
}
@end
