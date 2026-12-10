#import "../../Core/SGAutoDJContextPolicy.h"
#import "SGAutoDJInitialModePolicy.h"
#include <string.h>
#import <CoreFoundation/CoreFoundation.h>

static NSArray<NSString *> *SGInitialProviderFlagKeys(void) {
    return @[@"automix.queue", @"automix.autoplay"];
}
static NSString *const SGInitialModeOwnerKey = @"vitrine.autodj.initial-mode-owner";

static NSDictionary *SGInitialModeBaseline(id value) {
    if (value && ![value isKindOfClass:NSString.class]) return nil;
    return @{@"present": [NSNumber numberWithBool:(value != nil)], @"value": value ?: NSNull.null};
}

static BOOL SGInitialModeBaselineIsValid(id baseline) {
    if (![baseline isKindOfClass:NSDictionary.class] || [baseline count] != 2 ||
        !baseline[@"present"] || !baseline[@"value"]) return NO;
    id present = baseline[@"present"], value = baseline[@"value"];
    if (![present isKindOfClass:NSNumber.class] ||
        CFGetTypeID((__bridge CFTypeRef)present) != CFBooleanGetTypeID()) return NO;
    return [present isEqual:@YES] ? [value isKindOfClass:NSString.class] : value == NSNull.null;
}

NSDictionary *SGAutoDJInitialModePreparedMetadata(NSDictionary *metadata,
    NSString *owner, NSDictionary **tracksBaseline, NSDictionary **providerFlagsBaseline) {
    metadata = SGAutoDJInitialModeNormalizedMetadata(metadata);
    if (!metadata || ![owner isKindOfClass:NSString.class] || !owner.length || owner.length > 1024 ||
        !tracksBaseline || !providerFlagsBaseline || metadata[@"automix.mode"] != nil ||
        metadata[@"vitrine.autodj.initial-mode-owner"] != nil ||
        (metadata[@"automix.mode_on_tracks"] && ![metadata[@"automix.mode_on_tracks"] isEqual:@"true"])) return nil;

    NSDictionary *tracks = SGInitialModeBaseline(metadata[@"automix.mode_on_tracks"]);
    NSMutableDictionary *flags = [NSMutableDictionary dictionary];
    NSMutableDictionary *result = [metadata mutableCopy];
    for (NSString *key in SGInitialProviderFlagKeys()) {
        NSDictionary *baseline = SGInitialModeBaseline(metadata[key]);
        if (!baseline) return nil;
        flags[key] = baseline;
        if (!metadata[key]) result[key] = @"true";
    }
    if (!tracks) return nil;
    // Existing true is accepted as a provider opt-in, but is not claimed as ours.
    if (!metadata[@"automix.mode_on_tracks"]) result[@"automix.mode_on_tracks"] = @"true";
    result[@"automix.mode"] = @"auto";
    result[@"vitrine.autodj.initial-mode-owner"] = [owner copy];
    *tracksBaseline = tracks;
    *providerFlagsBaseline = [flags copy];
    return [result copy];
}

static BOOL SGInitialModeValidSpotifyURI(NSString *value, NSString *kind) {
    if (![value isKindOfClass:NSString.class]) return NO;
    NSString *prefix = [NSString stringWithFormat:@"spotify:%@:", kind];
    if (![value hasPrefix:prefix] || value.length != prefix.length + 22) return NO;
    // Spotify entity IDs are exactly 22 ASCII base62 characters.
    for (NSUInteger index = prefix.length; index < value.length; ++index) {
        unichar c = [value characterAtIndex:index];
        BOOL digit = c >= '0' && c <= '9';
        BOOL upper = c >= 'A' && c <= 'Z';
        BOOL lower = c >= 'a' && c <= 'z';
        if (!digit && !upper && !lower) return NO;
    }
    return YES;
}

NSDictionary *SGAutoDJInitialModeNormalizedMetadata(id raw) {
    if (!raw) return @{};
    if (![raw isKindOfClass:NSDictionary.class] || [raw count] > 4096) return nil;
    NSMutableDictionary *copy = [NSMutableDictionary dictionary]; NSUInteger total = 0;
    for (id key in raw) {
        id value = raw[key];
        if (![key isKindOfClass:NSString.class] || ![value isKindOfClass:NSString.class]) return nil;
        NSData *k = [key dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
        NSData *v = [value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
        if (!k || !v || !k.length || k.length > 4096 || v.length > 65536 ||
            memchr(k.bytes, 0, k.length) || memchr(v.bytes, 0, v.length) ||
            k.length + v.length > 1024 * 1024 - total) return nil;
        total += k.length + v.length; copy[[key copy]] = [value copy];
    }
    return [copy copy];
}

NSDictionary *SGAutoDJInitialModeInheritedQueueContextOwnershipProof(
    id owner, id ownedSessionID, id ownedContextURI,
    id liveSessionID, id liveContextURI, id playbackID, id currentURI, id currentUID,
    id liveContextMetadata, uint64_t controlRevision) {
    static NSString *const schema = @"vitrine.autodj.inherited-context-ownership.v1";
    NSString *reason = nil;
    NSArray *strings = @[owner ?: NSNull.null, ownedSessionID ?: NSNull.null,
        ownedContextURI ?: NSNull.null, liveSessionID ?: NSNull.null,
        liveContextURI ?: NSNull.null, playbackID ?: NSNull.null,
        currentURI ?: NSNull.null, currentUID ?: NSNull.null];
    for (id value in strings) {
        if (![value isKindOfClass:NSString.class] || ![value length] || [value length] > 1024) {
            reason = @"identity-incomplete"; break;
        }
        NSData *bytes = [value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
        if (!bytes || !bytes.length || bytes.length > 1024 || memchr(bytes.bytes, 0, bytes.length)) {
            reason = @"identity-malformed"; break;
        }
    }
    NSDictionary *metadata = SGAutoDJInitialModeNormalizedMetadata(liveContextMetadata);
    if (!reason && !controlRevision) reason = @"control-revision-unavailable";
    if (!reason && (![ownedSessionID isEqual:liveSessionID] || ![ownedContextURI isEqual:liveContextURI]))
        reason = @"owner-session-or-context-stale";
    if (!reason && (!metadata || ![metadata[SGInitialModeOwnerKey] isEqual:owner]))
        reason = @"live-owner-marker-mismatch";
    if (reason) return @{ @"available":@NO, @"schema":schema, @"reason":reason };

    NSDictionary *occurrence = @{
        @"playbackID":[playbackID copy], @"uri":[currentURI copy], @"uid":[currentUID copy]
    };
    return @{
        @"available":@YES, @"schema":schema, @"owner":[owner copy],
        @"ownerMarker":[metadata[SGInitialModeOwnerKey] copy],
        @"sessionID":[liveSessionID copy], @"contextURI":[liveContextURI copy],
        @"currentOccurrence":occurrence, @"controlRevision":@(controlRevision)
    };
}

NSDictionary *SGAutoDJInitialModeRestorationMetadata(NSDictionary *metadata,
    NSString *owner, NSDictionary *tracksBaseline) {
    metadata = SGAutoDJInitialModeNormalizedMetadata(metadata);
    if (!metadata || ![owner isKindOfClass:NSString.class] || !owner.length || owner.length > 1024 ||
        ![tracksBaseline isKindOfClass:NSDictionary.class] ||
        ![metadata[@"vitrine.autodj.initial-mode-owner"] isEqual:owner] ||
        ![metadata[@"automix.mode"] isEqual:@"auto"]) return nil;
    id present=tracksBaseline[@"present"], value=tracksBaseline[@"value"];
    if (![present isEqual:@YES] && ![present isEqual:@NO]) return nil;
    if ([present isEqual:@YES] && ![value isEqual:@"true"]) return nil;
    NSMutableDictionary *result=[metadata mutableCopy];
    [result removeObjectForKey:@"automix.mode"];
    [result removeObjectForKey:@"vitrine.autodj.initial-mode-owner"];
    // Restore this flag only while it still equals the value that we wrote.
    if ([result[@"automix.mode_on_tracks"] isEqual:@"true"]) {
        if ([present isEqual:@YES]) result[@"automix.mode_on_tracks"]=value;
        else [result removeObjectForKey:@"automix.mode_on_tracks"];
    }
    return [result copy];
}

NSDictionary *SGAutoDJInitialModeRestorationMetadataWithProviderFlags(
    NSDictionary *metadata, NSString *owner, NSDictionary *tracksBaseline,
    NSDictionary *providerFlagsBaseline) {
    metadata = SGAutoDJInitialModeNormalizedMetadata(metadata);
    if (!metadata || ![providerFlagsBaseline isKindOfClass:NSDictionary.class] ||
        providerFlagsBaseline.count != SGInitialProviderFlagKeys().count) return nil;
    for (NSString *key in SGInitialProviderFlagKeys())
        if (!SGInitialModeBaselineIsValid(providerFlagsBaseline[key])) return nil;
    NSDictionary *result = SGAutoDJInitialModeRestorationMetadata(metadata, owner, tracksBaseline);
    if (!result) return nil;
    NSMutableDictionary *restored = [result mutableCopy];
    for (NSString *key in SGInitialProviderFlagKeys()) {
        NSDictionary *baseline = providerFlagsBaseline[key];
        // Restore only a value we actually wrote. If another writer changed it,
        // preserve that value while still removing our owner/mode marker.
        if (![metadata[key] isEqual:@"true"] || [baseline[@"present"] isEqual:@YES]) continue;
        [restored removeObjectForKey:key];
    }
    return [restored copy];
}

BOOL SGAutoDJInitialModeRestorationEchoMatches(NSDictionary *echo, NSDictionary *target) {
    if (!echo || !target) return NO;
    echo = SGAutoDJInitialModeNormalizedMetadata(echo);
    target = SGAutoDJInitialModeNormalizedMetadata(target);
    if (!echo || !target || echo[SGInitialModeOwnerKey] || target[SGInitialModeOwnerKey] ||
        echo[@"automix.mode"] || target[@"automix.mode"]) return NO;
    for (NSString *key in @[@"automix.mode_on_tracks", @"automix.queue", @"automix.autoplay"]) {
        id expected = target[key], observed = echo[key];
        if (expected != observed && ![expected isEqual:observed]) return NO;
    }
    return YES;
}

BOOL SGAutoDJInitialModeProviderFlagsRelinquished(NSDictionary *echo,
    NSDictionary *restorationTarget, NSDictionary *providerFlagsBaseline) {
    echo = SGAutoDJInitialModeNormalizedMetadata(echo);
    restorationTarget = SGAutoDJInitialModeNormalizedMetadata(restorationTarget);
    if (!echo || !restorationTarget || ![providerFlagsBaseline isKindOfClass:NSDictionary.class]) return NO;
    for (NSString *key in SGInitialProviderFlagKeys()) {
        NSDictionary *baseline = providerFlagsBaseline[key];
        if (!SGInitialModeBaselineIsValid(baseline)) return NO;
        id target = restorationTarget[key];
        id observed = echo[key];
        if ([baseline[@"present"] isEqual:@NO] && target && ![target isEqual:@"true"] &&
            [target isEqual:observed]) return YES;
    }
    return NO;
}

BOOL SGAutoDJInitialModeMetadataAllowsPreparation(NSDictionary *contextMetadata) {
    contextMetadata = SGAutoDJInitialModeNormalizedMetadata(contextMetadata);
    if (!contextMetadata) return NO;
    id mode = contextMetadata[@"automix.mode"], onTracks = contextMetadata[@"automix.mode_on_tracks"];
    // Do not turn explicit OFF or a new/unknown representation into opt-in.
    return (!mode || [mode isEqual:@"auto"]) && (!onTracks || [onTracks isEqual:@"true"]);
}

BOOL SGAutoDJInitialModeTrackContextNeedsFreshCopy(NSString *contextURI,
    NSString *currentURI, NSArray *future, NSArray *reverse) {
    if (SGAutoDJContextKindForURI(contextURI) != SGAutoDJContextTrack) return NO;
    return ![contextURI isEqual:currentURI] ||
        ![future isKindOfClass:NSArray.class] || ![reverse isKindOfClass:NSArray.class] ||
        future.count != 0 || reverse.count != 0;
}

SGAutoDJInitialPlaySelection SGAutoDJInitialModeRowSelection(NSString *contextURI, NSString *trackURI,
    NSString *trackUID, NSNumber *trackIndex, id pageURL, NSNumber *pageIndex) {
    if (SGAutoDJContextIsCatalogue(SGAutoDJContextKindForURI(contextURI)) &&
        (([trackURI isKindOfClass:NSString.class] && trackURI.length) ||
         ([trackUID isKindOfClass:NSString.class] && trackUID.length) ||
         ([trackIndex isKindOfClass:NSNumber.class] && trackIndex.integerValue >= 0)))
        return SGAutoDJInitialPlayCatalogueRow;
    if (!trackUID && !trackIndex && !pageURL && !pageIndex) return SGAutoDJInitialPlayExplicitTrack;
    return SGAutoDJInitialPlayUnresolved;
}

BOOL SGAutoDJInitialModePolicyAdmits(BOOL enabled,
                                    BOOL supportedAndAccountPermits,
                                    NSString *contextURI,
                                    NSString *trackURI,
                                    NSDictionary *contextMetadata,
                                    SGAutoDJInitialPlaySelection selection) {
    contextMetadata = SGAutoDJInitialModeNormalizedMetadata(contextMetadata);
    if (!enabled || !supportedAndAccountPermits || !contextMetadata ||
        !SGAutoDJInitialModeMetadataAllowsPreparation(contextMetadata)) return NO;
    SGAutoDJContextKind kind = SGAutoDJContextKindForURI(contextURI);
    if (SGAutoDJContextIsCatalogue(kind)) {
        // With no skipTo, Spotify chooses the first track (including shuffle).
        // Enable only the copied context; the live source UID is bound later.
        if (selection == SGAutoDJInitialPlayDefaultContext) {
            if (trackURI != nil && ![trackURI isEqual:@""]) return NO;
        } else if (selection == SGAutoDJInitialPlayCatalogueRow) {
            if (trackURI && ![trackURI isEqual:@""] && !SGInitialModeValidSpotifyURI(trackURI, @"track")) return NO;
        } else if (selection != SGAutoDJInitialPlayExplicitTrack ||
                   !SGInitialModeValidSpotifyURI(trackURI, @"track")) return NO;
    } else if (kind == SGAutoDJContextTrack) {
        if (!SGInitialModeValidSpotifyURI(trackURI, @"track") || ![contextURI isEqual:trackURI] ||
            (selection != SGAutoDJInitialPlayDefaultTrack && selection != SGAutoDJInitialPlayExplicitTrack)) return NO;
    } else return NO;

    // Preserve every explicit mode (including auto); only absence is ours to set.
    return contextMetadata[@"automix.mode"] == nil;
}
