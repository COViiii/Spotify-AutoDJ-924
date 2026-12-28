#import "SGAutoDJTaste.h"
#import "SGAutoDJPairPreference.h"
#import "SGAutoDJStreamingPlan.h"
#import "SGAutoDJNativeStyles.h"
#import "SGAutoDJMusicMap.h"
#import "SGAutoDJTempoPreference.h"
#import "Shared/Lyrics/SGKaraokePlannerSnapshot.h"
#include "SGAutoDJStylePolicy.h"
#include "SGAutoDJPlanner.h"
#include <CommonCrypto/CommonDigest.h>
#include <TargetConditionals.h>
#include <math.h>
#include <string.h>

// Optional in the standalone planner targets. The shipped app links Sing's matched-file activity cache.
__attribute__((weak,noinline)) NSArray<NSDictionary *> *SGSingVocalActivityForTrack(NSString *uri, double duration) {
    (void)uri; (void)duration; return nil;
}

// Isolated host/simulator planner targets omit the optional analyzer.
#if TARGET_OS_OSX || TARGET_OS_SIMULATOR
__attribute__((weak,noinline)) NSDictionary *SGAutoDJMusicMapForTrack(NSString *uri, double duration) {
    (void)uri; (void)duration; return nil;
}
#endif

// Standalone Mac harnesses have no Lyrics.x. The lyric-ranking harness overrides this.
#if TARGET_OS_OSX
__attribute__((weak)) NSArray<NSDictionary<NSString *, NSNumber *> *> *
SGKaraokeVocalPhrasesSnapshotForTrack(NSString *trackID) {
    (void)trackID;
    return nil;
}
#endif

static const NSUInteger SGStreamByteLimit = 4 * 1024 * 1024;
static const NSUInteger SGStreamCandidateLimit = 256;
// Spotify returns a preset menu for every overlap: a captured 9.1.90 response has
// 20 overlaps with 23 presets each (460 wire choices, including the empty default).
// Bound parsing separately from transition count and expanded selection storage.
static const NSUInteger SGStreamPresetLimit = 1024;
typedef struct { const uint8_t *bytes; NSUInteger length, cursor; BOOL bad; } SGWire;
typedef struct {
    uint32_t number; unsigned wire;
    uint64_t integer;
    const uint8_t *bytes; NSUInteger length;
} SGField;

static BOOL SGStreamError(NSString **error, NSString *message) {
    if (error) *error = message;
    return NO;
}
static SGWire SGReader(NSData *data) { return (SGWire){data.bytes, data.length, 0, NO}; }
static BOOL SGVarint(SGWire *r, uint64_t *value) {
    uint64_t v = 0;
    for (unsigned i = 0; i < 10; ++i) {
        if (r->cursor == r->length) { r->bad = YES; return NO; }
        uint8_t b = r->bytes[r->cursor++];
        if (i == 9 && b > 1) { r->bad = YES; return NO; }
        v |= (uint64_t)(b & 127) << (7 * i);
        if (!(b & 128)) { *value = v; return YES; }
    }
    r->bad = YES; return NO;
}
static BOOL SGNext(SGWire *r, SGField *f) {
    if (r->bad || r->cursor == r->length) return NO;
    uint64_t key, length = 0;
    if (!SGVarint(r, &key) || !(key >> 3) || (key >> 3) > 0x1fffffff) {
        r->bad = YES; return NO;
    }
    *f = (SGField){.number = (uint32_t)(key >> 3), .wire = key & 7};
    switch (f->wire) {
        case 0: return SGVarint(r, &f->integer);
        case 1: length = 8; break;
        case 2: if (!SGVarint(r, &length)) return NO; break;
        case 5: length = 4; break;
        default: r->bad = YES; return NO;
    }
    if (length > r->length - r->cursor) { r->bad = YES; return NO; }
    f->bytes = r->bytes + r->cursor; f->length = (NSUInteger)length;
    r->cursor += f->length;
    return YES;
}
static BOOL SGKnown(SGWire *r, SGField f, unsigned wire, uint64_t *seen) {
    uint64_t bit = UINT64_C(1) << f.number; // callers use known fields <=19
    if (f.wire != wire || (*seen & bit)) { r->bad = YES; return NO; }
    *seen |= bit; return YES;
}
static NSData *SGBytes(SGField f) { return [NSData dataWithBytes:f.bytes length:f.length]; }
static uint32_t SGFixed32(SGField f) {
    return (uint32_t)f.bytes[0] | (uint32_t)f.bytes[1] << 8 |
        (uint32_t)f.bytes[2] << 16 | (uint32_t)f.bytes[3] << 24;
}
static double SGFloat(SGField f) { uint32_t u = SGFixed32(f); float v; memcpy(&v, &u, 4); return v; }
static double SGDouble(SGField f) {
    uint64_t u = 0; for (unsigned i = 0; i < 8; ++i) u |= (uint64_t)f.bytes[i] << (8 * i);
    double v; memcpy(&v, &u, 8); return v;
}
static BOOL SGInt32(uint64_t u, int32_t *value) {
    if (u > UINT32_MAX && u < UINT64_C(0xffffffff80000000)) return NO;
    uint32_t low = (uint32_t)u; memcpy(value, &low, 4); return YES;
}
static void SGPutVarint(NSMutableData *data, uint64_t value) {
    uint8_t bytes[10]; unsigned n = 0;
    do { bytes[n] = (uint8_t)(value & 127); value >>= 7; if (value) bytes[n] |= 128; ++n; } while (value);
    [data appendBytes:bytes length:n];
}
static void SGPutMessage(NSMutableData *data, unsigned field, NSData *value);
static NSData *SGRewriteVarintGeometry(NSData *raw, int32_t startA, int32_t startB, int32_t duration) {
    if(!raw||startA<0||startB<0||duration<=0)return nil;
    SGWire reader=SGReader(raw);SGField field;NSMutableData *rewritten=[NSMutableData data];uint8_t seen=0;NSUInteger start=0;
    while(SGNext(&reader,&field)){
        if(field.number>=3&&field.number<=5){
            if(field.wire!=0||(seen&(1u<<field.number)))return nil;
            seen|=(uint8_t)(1u<<field.number);
            uint64_t value=field.number==3?(uint32_t)startA:field.number==4?(uint32_t)startB:(uint32_t)duration;
            SGPutVarint(rewritten,((uint64_t)field.number<<3)|0);SGPutVarint(rewritten,value);
        }else [rewritten appendBytes:reader.bytes+start length:reader.cursor-start];
        start=reader.cursor;
    }
    if(reader.bad||(seen&(1u<<3))==0||(seen&(1u<<5))==0)return nil;
    if(!(seen&(1u<<4))){SGPutVarint(rewritten,((uint64_t)4<<3)|0);SGPutVarint(rewritten,(uint32_t)startB);}
    return rewritten;
}
#if SG_DRIVER
static NSData *SGPresetWithVolumeStyle(NSData *raw,uint32_t style) {
    if(!raw||style>13)return nil;
    SGWire reader=SGReader(raw);SGField field;BOOL seen=NO;NSMutableData *rewritten=[NSMutableData data];NSUInteger start=0;
    while(SGNext(&reader,&field)){
        if(field.number==3){if(field.wire!=2||seen)return nil;seen=YES;start=reader.cursor;continue;}
        [rewritten appendBytes:reader.bytes+start length:reader.cursor-start];
        start=reader.cursor;
    }
    if(reader.bad)return nil;
    const uint8_t idBytes[]={8,(uint8_t)style};
    SGPutMessage(rewritten,3,[NSData dataWithBytes:idBytes length:sizeof(idBytes)]);
    return rewritten;
}
#endif
static void SGPutMessage(NSMutableData *data, unsigned field, NSData *value) {
    SGPutVarint(data, ((uint64_t)field << 3) | 2); SGPutVarint(data, value.length); [data appendData:value];
}
static void SGPutDouble(NSMutableData *data, unsigned field, double value) {
    SGPutVarint(data, ((uint64_t)field << 3) | 1);
    uint64_t u; memcpy(&u, &value, 8); uint8_t bytes[8];
    for (unsigned i = 0; i < 8; ++i) bytes[i] = (uint8_t)(u >> (8 * i));
    [data appendBytes:bytes length:8];
}
static BOOL SGURI(NSString *uri) {
    if (![uri isKindOfClass:NSString.class] || !uri.length || uri.length > 4096) return NO;
    for (NSUInteger i = 0; i < uri.length; ++i) if ([uri characterAtIndex:i] == 0) return NO;
    return [uri dataUsingEncoding:NSUTF8StringEncoding] != nil;
}
static BOOL SGSpeed(double speed) { return isfinite(speed) && speed >= .5 && speed <= 2; }

BOOL SGAutoDJContextUpdateSucceeded(NSData *response, NSString **error) {
    if (error) *error = nil;
    if (![response isKindOfClass:NSData.class] || response.length > 64 * 1024)
        return SGStreamError(error, @"Invalid context update response size or type");
    SGWire r = SGReader(response); SGField f; uint64_t seen = 0, code = 0;
    NSString *reason = nil;
    while (SGNext(&r, &f)) {
        if (f.number == 1) {
            if (!SGKnown(&r, f, 0, &seen) || f.integer > 3) { r.bad = YES; break; }
            code = f.integer;
        } else if (f.number == 2) {
            if (!SGKnown(&r, f, 2, &seen)) break;
            reason = [[NSString alloc] initWithBytes:f.bytes length:f.length encoding:NSUTF8StringEncoding];
            if (!reason) { r.bad = YES; break; }
        }
    }
    if (r.bad) return SGStreamError(error, @"Malformed context update result or unknown native error code");
    if (!code) return YES;
    if (reason.length > 512) {
        NSUInteger length = 512;
        unichar last = [reason characterAtIndex:length - 1];
        if (last >= 0xd800 && last <= 0xdbff) --length;
        reason = [reason substringToIndex:length];
    }
    reason = [[[reason componentsSeparatedByCharactersInSet:NSCharacterSet.controlCharacterSet]
        componentsJoinedByString:@" "] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *name = @[@"OK", @"FORBIDDEN", @"NOT_FOUND", @"CONFLICT"][(NSUInteger)code];
    return SGStreamError(error, reason.length ?
        [NSString stringWithFormat:@"Spotify rejected context update (%@): %@", name, reason] :
        [NSString stringWithFormat:@"Spotify rejected context update (%@)", name]);
}

NSData *SGAutoDJComputedTransitionsRequest(NSString *outURI, NSString *inURI,
    double itemSpeedA, double itemSpeedB, NSString **error) {
    if (error) *error = nil;
    if (!SGURI(outURI) || !SGURI(inURI) || !SGSpeed(itemSpeedA) || !SGSpeed(itemSpeedB)) {
        SGStreamError(error, @"Invalid track URI or item speed"); return nil;
    }
    NSMutableData *pair = [NSMutableData data], *request = [NSMutableData data];
    SGPutMessage(pair, 1, [outURI dataUsingEncoding:NSUTF8StringEncoding]);
    SGPutMessage(pair, 2, [inURI dataUsingEncoding:NSUTF8StringEncoding]);
    SGPutDouble(pair, 3, itemSpeedA); SGPutDouble(pair, 4, itemSpeedB);
    SGPutMessage(request, 1, pair); return request;
}

// Compare the request's known fields instead of depending on protobuf field order.
BOOL SGAutoDJMatchesUnityTransitionRequest(NSData *request, NSString *outURI, NSString *inURI) {
    if (![request isKindOfClass:NSData.class] || request.length>1024 || !SGURI(outURI) || !SGURI(inURI)) return NO;
    SGWire envelope=SGReader(request); SGField pair, extra;
    if (!SGNext(&envelope,&pair) || pair.number!=1 || pair.wire!=2 ||
        SGNext(&envelope,&extra) || envelope.bad) return NO;
    SGWire fields=(SGWire){pair.bytes, pair.length, 0, NO}; SGField field; uint64_t seen=0;
    while (SGNext(&fields,&field)) {
        if (field.number<1 || field.number>4 ||
            !SGKnown(&fields,field,field.number<=2 ? 2 : 1,&seen)) return NO;
        if (field.number<=2) {
            NSData *expected=[(field.number==1 ? outURI : inURI) dataUsingEncoding:NSUTF8StringEncoding];
            if (![SGBytes(field) isEqualToData:expected]) return NO;
        } else if (SGDouble(field)!=1.) return NO;
    }
    return !fields.bad && seen==0x1e;
}

static NSData *SGBoundedText(id text, NSUInteger byteLimit, BOOL allowEmpty) {
    if (![text isKindOfClass:NSString.class] || (!allowEmpty && ![text length]) || [text length] > byteLimit) return nil;
    if (!allowEmpty)
        for (NSUInteger i = 0; i < [text length]; ++i) if ([text characterAtIndex:i] == 0) return nil;
    NSData *encoded = [text dataUsingEncoding:NSUTF8StringEncoding];
    return encoded.length <= byteLimit ? encoded : nil;
}
static BOOL SGSpotifyTrackURI(NSString *uri) {
    if (![uri isKindOfClass:NSString.class] || uri.length != 36 || ![uri hasPrefix:@"spotify:track:"]) return NO;
    for (NSUInteger i = 14; i < uri.length; ++i) {
        unichar c = [uri characterAtIndex:i];
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9'))) return NO;
    }
    return YES;
}
static NSUInteger SGMessageWireLength(NSUInteger payloadLength) {
    NSUInteger length = 2 + payloadLength;
    while (payloadLength >= 128) { ++length; payloadLength >>= 7; }
    return length;
}
NSData *SGAutoDJContextTrackUpdateRequest(NSString *sessionID, NSString *uri, NSString *uid,
    NSDictionary<NSString *, NSString *> *metadata, NSString **error) {
    if (error) *error = nil;
    NSData *session = SGBoundedText(sessionID, 4096, NO), *trackUID = SGBoundedText(uid, 4096, NO);
    if (!session || !trackUID || !SGSpotifyTrackURI(uri) ||
        ![metadata isKindOfClass:NSDictionary.class] || metadata.count > 4096) {
        SGStreamError(error, @"Invalid context-track identity or metadata"); return nil;
    }
    // Validate all keys before asking NSString to compare them; NSDictionary may come from an
    // untyped caller. Byte bounds are checked before each bounded append.
    NSUInteger textBytes = 0;
    for (id key in metadata) {
        NSData *keyBytes = SGBoundedText(key, 4096, YES), *valueBytes = SGBoundedText(metadata[key], 65536, YES);
        if (!keyBytes || !valueBytes) {
            SGStreamError(error, @"Context metadata requires bounded UTF-8 string keys and values"); return nil;
        }
        textBytes += keyBytes.length + valueBytes.length;
        if (textBytes > 1024 * 1024) { SGStreamError(error, @"Context-track update exceeds 1 MiB"); return nil; }
    }
    NSArray<NSString *> *keys = [[metadata allKeys] sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return [a compare:b options:NSLiteralSearch];
    }];
    NSMutableData *track = [NSMutableData data];
    SGPutMessage(track, 1, [uri dataUsingEncoding:NSUTF8StringEncoding]); SGPutMessage(track, 2, trackUID);
    for (NSString *key in keys) {
        NSMutableData *entry = [NSMutableData data];
        SGPutMessage(entry, 1, [key dataUsingEncoding:NSUTF8StringEncoding]);
        SGPutMessage(entry, 2, [metadata[key] dataUsingEncoding:NSUTF8StringEncoding]);
        NSUInteger nextTrackLength = track.length + SGMessageWireLength(entry.length);
        if (SGMessageWireLength(session.length) + SGMessageWireLength(nextTrackLength) > 1024 * 1024) {
            SGStreamError(error, @"Context-track update exceeds 1 MiB"); return nil;
        }
        SGPutMessage(track, 3, entry);
    }
    NSMutableData *request = [NSMutableData data]; SGPutMessage(request, 1, session); SGPutMessage(request, 2, track);
    if (request.length > 1024 * 1024) { SGStreamError(error, @"Context-track update exceeds 1 MiB"); return nil; }
    return request;
}

typedef struct {
    double tonal, loudness, pace;
    double energyStep; // signed: positive when the incoming passage gains energy
    BOOL hasEnergy;
} SGDeckContrast;

@interface SGStreamOverlap : NSObject
@property(nonatomic, strong) NSData *raw;
@property(nonatomic, strong) NSString *outURI, *inURI;
@property(nonatomic) int32_t startA, startB, duration, bars;
@property(nonatomic) int32_t presentationShiftMs, incomingShiftMs;
@property(nonatomic) BOOL postVocalTail, shortenedForVocals;
@property(nonatomic) double speedA, speedB, bpmA, bpmB, itemSpeedA, itemSpeedB;
@property(nonatomic) double verseExchange, verseAnticipation, preparedPickupDelay, echoLeadRelease;
@property(nonatomic) BOOL requiresGridReply, delayedRelay;
@property(nonatomic) BOOL beatmatched, hasBpmA, hasBpmB, hasItemA, hasItemB;
@property(nonatomic) BOOL measuredContrast;
@property(nonatomic) SGDeckContrast contrast;
@end
@implementation SGStreamOverlap @end
@interface SGStreamPreset : NSObject
@property(nonatomic, strong) NSData *raw;
@property(nonatomic) int32_t presetID, type;
@end
@implementation SGStreamPreset @end
@interface SGStreamChoice : NSObject
@property(nonatomic, strong) SGStreamOverlap *overlap;
@property(nonatomic, strong) SGStreamPreset *preset;
@property(nonatomic) NSUInteger transitionRank, presetRank;
@property(nonatomic) double transitionScore, presetScore, score, vocalPenalty, structureScore, tonalPenalty;
@property(nonatomic) NSInteger techniqueTier;
@property(nonatomic) BOOL mismatchEchoBridge;
@property(nonatomic, strong) NSDictionary *variant;
@property(nonatomic) SGAutoDJStyleResult strategy;
@end
@implementation SGStreamChoice @end

static NSData *SGEncodedRecipe(SGStreamChoice *choice) {
    if (!choice || !choice.overlap.raw || ![choice.variant[@"preset"] isKindOfClass:NSData.class]) return nil;
    NSMutableData *recipe = [NSMutableData data];
    SGPutMessage(recipe, 1, choice.overlap.raw);
    SGPutMessage(recipe, 2, choice.variant[@"preset"]);
    SGPutVarint(recipe, 5 << 3);
    SGPutVarint(recipe, choice.overlap.beatmatched ? 2 : 1);
    return recipe;
}
#if SG_DRIVER
static NSData *SGFullGainFilterPreset(NSData *nativePreset) {
    NSMutableData *preset = [NSMutableData data];
    SGWire reader = SGReader(nativePreset);
    SGField field;
    NSUInteger start = 0;
    while (SGNext(&reader, &field)) {
        if (field.number != 3) {
            [preset appendBytes:reader.bytes + start length:reader.cursor - start];
        }
        start = reader.cursor;
    }
    if (reader.bad) return nil;
    // Preset volume style 7 is the native full-overlap curve.
    const uint8_t volumeStyle[] = {8, 7};
    SGPutMessage(preset, 3, [NSData dataWithBytes:volumeStyle length:sizeof(volumeStyle)]);
    return preset;
}

static NSData *SGEarlyOutgoingFilterPreset(NSData *nativePreset) {
    // Spotify 9.1.90 Preset.filter_out_curve_overrides (10) contains cutoff
    // (1). Preserve filter 6, its resonance, and the native gain and EQ.
    const double knots[] = {0, .10, .53, 1};
    const double cutoffs[] = {.5, .5, 1, 1};
    NSMutableData *cutoff = [NSMutableData data];
    for (NSUInteger i = 0; i + 1 < sizeof(knots) / sizeof(knots[0]); ++i) {
        NSMutableData *segment = [NSMutableData data];
        for (NSUInteger j = 0; j < 2; ++j) {
            NSMutableData *point = [NSMutableData data];
            SGPutDouble(point, 1, j);
            SGPutDouble(point, 2, cutoffs[i + j]);
            SGPutMessage(segment, 1, point);
        }
        SGPutDouble(segment, 2, knots[i]);
        SGPutDouble(segment, 3, knots[i + 1]);
        SGPutMessage(cutoff, 1, segment);
    }
    NSMutableData *override = [NSMutableData data];
    SGPutMessage(override, 1, cutoff);
    NSMutableData *preset = [nativePreset mutableCopy];
    SGPutMessage(preset, 10, override);
    return preset;
}
#endif

NSString *SGRecipeSHA256(NSData *recipe) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(recipe.bytes, (CC_LONG)recipe.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; ++i) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

static SGStreamOverlap *SGParseOverlap(NSData *raw) {
    SGStreamOverlap *o = [SGStreamOverlap new]; o.raw = raw;
    SGWire r = SGReader(raw); SGField f; uint64_t seen = 0;
    while (SGNext(&r, &f)) {
        unsigned expected;
        if (f.number <= 2 || (f.number >= 10 && f.number <= 15)) expected = 2;
        else if (f.number >= 3 && f.number <= 9) expected = f.number == 6 || f.number == 7 ? 5 : 0;
        else if (f.number == 16 || f.number == 17) expected = 5;
        else if (f.number == 18 || f.number == 19) expected = 1;
        else continue;
        if (!SGKnown(&r, f, expected, &seen)) break;
        int32_t integer = 0;
        if (expected == 0 && f.number != 9 && !SGInt32(f.integer, &integer)) { r.bad = YES; break; }
        switch (f.number) {
            case 3: o.startA = integer; break;
            case 4: o.startB = integer; break;
            case 5: o.duration = integer; break;
            case 6: o.speedA = SGFloat(f); break;
            case 7: o.speedB = SGFloat(f); break;
            case 8: o.bars = integer; break;
            case 9: if (f.integer > 1) r.bad = YES; o.beatmatched = f.integer != 0; break;
            case 10: case 11: {
                NSString *uri = [[NSString alloc] initWithBytes:f.bytes length:f.length encoding:NSUTF8StringEncoding];
                if (!uri) { r.bad = YES; break; }
                if (f.number == 10) o.outURI = uri; else o.inURI = uri;
                break;
            }
            case 16: o.bpmA = SGFloat(f); o.hasBpmA = YES; break;
            case 17: o.bpmB = SGFloat(f); o.hasBpmB = YES; break;
            case 18: o.itemSpeedA = SGDouble(f); o.hasItemA = YES; break;
            case 19: o.itemSpeedB = SGDouble(f); o.hasItemB = YES; break;
        }
        if (r.bad) break;
    }
    return r.bad ? nil : o;
}
static SGStreamPreset *SGParsePreset(NSData *raw) {
    SGStreamPreset *p = [SGStreamPreset new]; p.raw = raw;
    SGWire r = SGReader(raw); SGField f; uint64_t seen = 0;
    while (SGNext(&r, &f)) {
        if (f.number <= 2) {
            int32_t value;
            if (!SGKnown(&r, f, 0, &seen) || !SGInt32(f.integer, &value)) { r.bad = YES; break; }
            if (f.number == 1) p.presetID = value; else p.type = value;
        } else if (f.number <= 17 && !SGKnown(&r, f, 2, &seen)) break;
    }
    return r.bad ? nil : p;
}
static SGStreamChoice *SGParseComputedPreset(NSData *raw) {
    SGStreamChoice *choice = [SGStreamChoice new]; choice.presetScore = NAN;
    SGWire r = SGReader(raw); SGField f; uint64_t seen = 0;
    while (SGNext(&r, &f)) {
        if (f.number == 1) {
            if (!SGKnown(&r, f, 2, &seen)) break;
            choice.preset = SGParsePreset(SGBytes(f)); if (!choice.preset) { r.bad = YES; break; }
        } else if (f.number == 2) {
            if (!SGKnown(&r, f, 5, &seen)) break;
            choice.presetScore = SGFloat(f);
        }
    }
    return r.bad ? nil : choice;
}
static BOOL SGParseTransition(NSData *raw, NSUInteger rank, NSMutableArray<SGStreamChoice *> *choices,
                              NSUInteger *presetCount) {
    SGWire r = SGReader(raw); SGField f; uint64_t seen = 0;
    SGStreamOverlap *overlap = nil; double score = NAN;
    NSMutableArray<SGStreamChoice *> *presets = [NSMutableArray array];
    while (SGNext(&r, &f)) {
        if (f.number == 1) {
            if (!SGKnown(&r, f, 2, &seen)) break;
            overlap = SGParseOverlap(SGBytes(f)); if (!overlap) { r.bad = YES; break; }
        } else if (f.number == 2) {
            if (!SGKnown(&r, f, 5, &seen)) break;
            score = SGFloat(f);
        } else if (f.number == 3) {
            if (f.wire != 2 || ++*presetCount > SGStreamPresetLimit) { r.bad = YES; break; }
            SGStreamChoice *choice = SGParseComputedPreset(SGBytes(f));
            if (!choice) { r.bad = YES; break; }
            choice.presetRank = presets.count; [presets addObject:choice];
        }
    }
    if (r.bad) return NO;
    for (SGStreamChoice *choice in presets) {
        choice.overlap = overlap; choice.transitionScore = score; choice.transitionRank = rank;
        [choices addObject:choice];
    }
    return YES;
}
static BOOL SGParseTransitions(NSData *raw, NSMutableArray<SGStreamChoice *> *choices) {
    SGWire r = SGReader(raw); SGField f; NSUInteger transitionCount = 0, presetCount = 0;
    uint64_t seen = 0;
    while (SGNext(&r, &f)) {
        if (f.number == 1) {
            if (f.wire != 2 || transitionCount >= SGStreamCandidateLimit ||
                !SGParseTransition(SGBytes(f), transitionCount++, choices, &presetCount)) { r.bad = YES; break; }
        } else if (f.number == 2) {
            if (!SGKnown(&r, f, 0, &seen) || f.integer > 1) { r.bad = YES; break; }
        }
    }
    return !r.bad;
}
static NSMutableArray<SGStreamChoice *> *SGParseResponse(NSData *raw) {
    SGWire r = SGReader(raw); SGField f; NSUInteger count = 0;
    NSMutableArray<SGStreamChoice *> *choices = [NSMutableArray array];
    while (SGNext(&r, &f)) {
        if (f.number == 1 && (f.wire != 2 || ++count != 1 || !SGParseTransitions(SGBytes(f), choices))) {
            r.bad = YES; break;
        }
    }
    return r.bad || count != 1 ? nil : choices;
}

// Some native menus report the incoming BPM after applying the proposed
// rate. Require independent agreement from the incoming cue grid before
// treating it as such. Keep the Spotify recipe bytes untouched.
static double SGIncomingSourceGridBPM(NSArray<SGStreamChoice *> *choices,
    NSString *outURI, NSString *inURI) {
    NSMutableIndexSet *cues = [NSMutableIndexSet indexSet];
    SGStreamOverlap *first = nil;
    for (SGStreamChoice *choice in choices) {
        SGStreamOverlap *o = choice.overlap;
        if (!o.beatmatched) continue;
        if (![o.outURI isEqual:outURI] || ![o.inURI isEqual:inURI] || o.startB < 0 ||
            !o.hasBpmA || !o.hasBpmB || !isfinite(o.bpmA) || !isfinite(o.bpmB) ||
            o.bpmA <= 0 || o.bpmB <= 0 || !SGSpeed(o.speedA) || fabs(o.speedA - 1) > .001 ||
            !SGSpeed(o.speedB) || fabs(log(o.speedB)) < log(1.05) ||
            fabs(log(o.speedB)) > log(1.10) ||
            fabs(log(o.bpmA / o.bpmB)) > log(1.005)) return 0;
        if (first && fabs(log(o.bpmB / first.bpmB)) > log(1.005)) return 0;
        if (!first) first = o;
        [cues addIndex:(NSUInteger)o.startB];
    }
    if (cues.count < 3) return 0;
    NSUInteger origin = cues.firstIndex;
    double gap = [cues indexGreaterThanIndex:origin] - origin;
    double predictedBPM = first.bpmB / first.speedB;
    double bars = round(gap * predictedBPM / 240000.);
    if (bars < 1) return 0;
    double sourceBPM = bars * 240000. / gap;
    BOOL reportedGridContradicted = NO;
    for (NSUInteger cue = [cues indexGreaterThanIndex:origin]; cue != NSNotFound;
         cue = [cues indexGreaterThanIndex:cue]) {
        double span = cue - origin;
        double sourceBars = span * sourceBPM / 240000.;
        if (fabs(sourceBars - round(sourceBars)) > .025) return 0;
        double reportedBars = span * first.bpmB / 240000.;
        if (fabs(reportedBars - round(reportedBars)) > .10) reportedGridContradicted = YES;
    }
    if (!reportedGridContradicted) return 0;
    for (SGStreamChoice *choice in choices) {
        SGStreamOverlap *o = choice.overlap;
        if (o.beatmatched && fabs(log(sourceBPM * o.speedB / o.bpmB)) > log(1.011)) return 0;
    }
    return sourceBPM;
}

static BOOL SGOverlapUsable(SGStreamOverlap *o, NSString *outURI, NSString *inURI,
                            double outDuration, double inDuration, double position, BOOL cut,
                            BOOL strictSourceEnd) {
    if (!o || o.startA < 0 || o.startB < 0 || o.duration < 0 || o.duration > 45000 ||
        (!cut && o.duration < 2000) ||
        !SGSpeed(o.speedA) || !SGSpeed(o.speedB) ||
        (o.outURI && ![o.outURI isEqualToString:outURI]) ||
        (o.inURI && ![o.inURI isEqualToString:inURI]) ||
        (o.hasItemA && !SGSpeed(o.itemSpeedA)) || (o.hasItemB && !SGSpeed(o.itemSpeedB))) return NO;
    double startA = o.startA / 1000.0, startB = o.startB / 1000.0, duration = o.duration / 1000.0;
    double incomingSpan = o.beatmatched ? duration * (o.speedB / o.speedA) : duration;
    // The automatic publisher requires the full recipe to fit its typed
    // source bounds. Reject unusable rows before ranking their alternatives.
    const double outgoingEnd = ((double)o.startA + o.duration) / 1000.0;
    if (startA < position + 2 || outgoingEnd > outDuration + (strictSourceEnd ? 0 : .25) ||
        (inDuration > 0 && startB + incomingSpan > inDuration)) return NO;
    if (o.beatmatched) {
        if ((o.bars < 4 || o.bars % 4) && !(strictSourceEnd && o.bars == 2 && !cut)) return NO;
        if (o.hasBpmA && o.hasBpmB) {
            SGAutoDJTempoMatch match;
            if (!SGAutoDJCompareTempos((SGAutoDJTempo){o.bpmA, SGAutoDJBeatsPerMinute},
                (SGAutoDJTempo){o.bpmB, SGAutoDJBeatsPerMinute},
                SG_AUTO_DJ_BEAT_MATCHED_TEMPO_TOLERANCE, &match) ||
                match.relationship == SGAutoDJTempoIncompatible) return NO;
        } else if ((o.hasBpmA && (!isfinite(o.bpmA) || o.bpmA <= 0)) ||
                   (o.hasBpmB && (!isfinite(o.bpmB) || o.bpmB <= 0))) return NO;
    }
    return YES;
}
// Finite native scores have unknown units/sign semantics. Their strictly positive bounded
// monotone contribution refines rank preference without treating zero/negative as rejection.
static double SGNativeScoreFactor(double score) {
    return isfinite(score) ? .875 + .25 * (.5 + atan(score) / M_PI) : 1;
}
static double SGEstimatedBeatDrift(SGStreamOverlap *o);
static SGAutoDJAlgorithm SGStrategyAlgorithm(SGAutoDJStyleFamily family) {
    switch (family) {
        case SGAutoDJStyleDance: return SGAutoDJDance;
        case SGAutoDJStyleHipHop: return SGAutoDJHipHop;
        case SGAutoDJStylePop: return SGAutoDJPop;
        case SGAutoDJStyleBeatBlend: return SGAutoDJBeatMatchedCrossfade;
        case SGAutoDJStyleCrossfade: return SGAutoDJSmartCrossfade;
        case SGAutoDJStyleSilenceRemoval: return SGAutoDJDeadAirRemoval;
        case SGAutoDJStyleCleanCut: return SGAutoDJSoftSkip;
    }
    return SGAutoDJFallbackCrossfade;
}
static double SGChoiceScore(SGStreamChoice *c, double duration, double blend, BOOL creativePair, BOOL automaticDJ) {
    SGStreamOverlap *o = c.overlap;
    // Strategy quality dominates the score. Native rank/score refine it; blend length never
    // shortens a native phrase. Bounded original-score units are not treated as probabilities.
    double rank = fmin(10, 1.1 * c.transitionRank + .6 * c.presetRank);
    // Keep the existing short nonbeat fallback weights independent of the
    // manual preference. Beatmatched DJ phrases have no target length here.
    double fit = automaticDJ && o.beatmatched ? 0 :
        fmin(4, fabs(o.duration / 1000. - (automaticDJ ? 5.0 : blend)) * .2);
    double earlyEnd = fmin(6, fmax(0, duration - (o.startA + (double)o.duration) / 1000.) * .1);
    // Keep candidates inside the compatibility ceiling, but rank the closer
    // native cue alignment ahead of a merely tolerated near-quarter-beat slip.
    double drift = SGEstimatedBeatDrift(o);
    double alignment = isfinite(drift) ? 12 * drift : 0;
    double native = (SGNativeScoreFactor(c.transitionScore) + SGNativeScoreFactor(c.presetScore) - 2) * 2;
    double character = creativePair && [c.variant[@"knownPreset"] boolValue] &&
        [c.variant[@"effects"] unsignedIntValue] ? 1 : 0;
    return fmax(.001, c.strategy.qualityScore - rank - fit - earlyEnd - alignment + native + character);
}

static BOOL SGHasFullOverlapArrangement(SGStreamChoice *c) {
    SGStreamOverlap *o=c.overlap;NSDictionary *v=c.variant;
    return o.beatmatched&&o.hasBpmA&&o.hasBpmB&&c.preset.type==3&&
        fabs(log(o.speedA))<=log(1.08)&&fabs(log(o.speedB))<=log(1.08)&&
        [v[@"catalogueShapeOnly"]boolValue]&&[v[@"volumeStyleID"]intValue]==7&&
        ([v[@"eqStyleID"]intValue]==1||[v[@"eqStyleID"]intValue]==4)&&
        ([v[@"effects"]unsignedIntValue]&~(SGAutoDJEffectEQ|SGAutoDJEffectFilter))==0;
}
static BOOL SGHasSustainedPhraseSpan(SGStreamOverlap *o) {
    if((o.bars!=8&&o.bars!=16)||o.duration>32000)return NO;
    if(o.duration>=16000)return YES;
    if(o.bars!=8||o.duration<6000||!o.beatmatched||!o.hasBpmA||!o.hasBpmB||
       !SGSpeed(o.speedA)||!SGSpeed(o.speedB))return NO;
    // Faster music reaches the eighth bar sooner. Require each deck to
    // cover the same complete phrase at its native rate.
    double beatsA=o.duration*o.bpmA/60000.;
    double beatsB=o.duration*o.bpmB*o.speedB/(60000.*o.speedA);
    return fabs(beatsA-32)<=.20&&fabs(beatsB-32)<=.20&&fabs(beatsA-beatsB)<=.25;
}
static BOOL SGIsSustainedDJChoice(SGStreamChoice *c) {
    return SGHasFullOverlapArrangement(c)&&SGHasSustainedPhraseSpan(c.overlap);
}
static BOOL SGIsFourBarTempoChoice(SGStreamChoice *c, double maximumRate) {
    SGStreamOverlap *o=c.overlap;
    if (o.bars!=4 || o.duration<4000 || o.duration>12000 ||
        ![c.variant[@"variant"] isEqual:@"native-original"] ||
        [c.variant[@"effects"] unsignedIntValue]!=SGAutoDJEffectEQ ||
        !SGHasFullOverlapArrangement(c) ||
        fabs(log(o.speedA))>log(maximumRate) || fabs(log(o.speedB))>log(maximumRate)) return NO;
    const double ratio=(o.bpmA*o.speedA)/(o.bpmB*o.speedB);
    return isfinite(ratio)&&fabs(log(ratio))<=log(1.005);
}
static SGAutoDJTechnique SGChoiceTechnique(SGStreamChoice *c) {
    uint32_t effects=[c.variant[@"effects"]unsignedIntValue];
    if(effects&SGAutoDJEffectStutter)return SGAutoDJTechniqueStutter;
    if(effects&SGAutoDJEffectLoop)return SGAutoDJTechniqueLoop;
    if(effects&SGAutoDJEffectUnderwater)return SGAutoDJTechniqueUnderwater;
    if(effects&SGAutoDJEffectEcho)return SGAutoDJTechniqueEcho;
    if(effects&SGAutoDJEffectReverb)return SGAutoDJTechniqueReverb;
    if(effects&SGAutoDJEffectFilter)return SGAutoDJTechniqueFilter;
    if((SGIsSustainedDJChoice(c)||SGIsFourBarTempoChoice(c,1.04))&&
       (fabs(c.overlap.speedA-1)>=.01||fabs(c.overlap.speedB-1)>=.01))
        return SGAutoDJTechniqueTempo;
    return SGAutoDJTechniqueFallback;
}
// Tempo-incompatible tracks can use an existing outgoing filter and bass handoff
// without a beat grid. Keep the native cue, speed, and short overlap intact.
static BOOL SGNonbeatFilterWithMinimum(SGStreamChoice *c, double minimumMs) {
    SGStreamOverlap *o=c.overlap;
    NSDictionary *v=c.variant;
    return !o.beatmatched&&c.preset.presetID==1&&c.preset.type==1&&
        o.duration>=minimumMs&&o.duration<=6000&&
        fabs(o.speedA-1)<.000001&&fabs(o.speedB-1)<.000001&&
        [v[@"knownPreset"]boolValue]&&[v[@"catalogueShapeOnly"]boolValue]&&
        [v[@"variant"]isEqual:@"native-filter-out"]&&[v[@"volumeStyleID"]intValue]==6&&
        ([v[@"eqStyleID"]intValue]==1||[v[@"eqStyleID"]intValue]==4)&&
        [v[@"filterStyleID"]intValue]==6&&
        [v[@"effects"]unsignedIntValue]==(SGAutoDJEffectEQ|SGAutoDJEffectFilter)&&
        [v[@"outgoingOnlyEffects"]unsignedIntValue]==SGAutoDJEffectFilter;
}
static BOOL SGShortNonbeatFilter(SGStreamChoice *choice) {
    return SGNonbeatFilterWithMinimum(choice, 3000);
}
// A local outgoing echo is a deterministic alternative only when every decoded
// native geometry for this exact response is already a short, nonbeat, 1x
// handoff. This keeps longer or naturally aligned Spotify choices untouched.
static BOOL SGAllNativeGeometriesShortNonbeat1x(NSArray<SGStreamChoice *> *choices) {
    if(!choices.count)return NO;
    for(SGStreamChoice *choice in choices){
        SGStreamOverlap *o=choice.overlap;
        if(!o||o.beatmatched||o.duration<2000||o.duration>5000||
           !isfinite(o.speedA)||!isfinite(o.speedB)||fabs(o.speedA-1.)>=.000001||
           fabs(o.speedB-1.)>=.000001)return NO;
    }
    return YES;
}
static NSDictionary *SGIncompatibleNativeTempoEvidence(NSArray<SGStreamChoice *> *choices,SGStreamOverlap *o) {
    if(!o||!o.hasBpmA||!o.hasBpmB||!isfinite(o.bpmA)||!isfinite(o.bpmB)||
       o.bpmA<40||o.bpmA>240||o.bpmB<40||o.bpmB>240||
       !isfinite(o.speedA)||!isfinite(o.speedB)||fabs(o.speedA-1.)>=.000001||
       fabs(o.speedB-1.)>=.000001)return nil;
    SGAutoDJTempoMatch match;
    if(!SGAutoDJCompareTempos((SGAutoDJTempo){o.bpmA,SGAutoDJBeatsPerMinute},
        (SGAutoDJTempo){o.bpmB,SGAutoDJBeatsPerMinute},log(1.04),&match)||
       match.relationship!=SGAutoDJTempoIncompatible)return nil;
    // Treat the pair tempo as trustworthy only if every returned geometry
    // carries the same bounded BPM evidence and remains incompatible after
    // checking direct, half-time and double-time relationships.
    for(SGStreamChoice *choice in choices){
        SGStreamOverlap *other=choice.overlap;
        if(!other||!other.hasBpmA||!other.hasBpmB||!isfinite(other.bpmA)||!isfinite(other.bpmB)||
           other.bpmA<40||other.bpmA>240||other.bpmB<40||other.bpmB>240||
           !isfinite(other.speedA)||!isfinite(other.speedB)||
           fabs(other.speedA-1.)>=.000001||fabs(other.speedB-1.)>=.000001||
           fabs(log(other.bpmA/o.bpmA))>log(1.01)||fabs(log(other.bpmB/o.bpmB))>log(1.01))return nil;
        SGAutoDJTempoMatch otherMatch;
        if(!SGAutoDJCompareTempos((SGAutoDJTempo){other.bpmA,SGAutoDJBeatsPerMinute},
            (SGAutoDJTempo){other.bpmB,SGAutoDJBeatsPerMinute},log(1.04),&otherMatch)||
           otherMatch.relationship!=SGAutoDJTempoIncompatible)return nil;
    }
    return @{ @"outgoingBPM":@(o.bpmA), @"incomingBPM":@(o.bpmB),
        @"nearestHalfDoubleFactor":@(match.secondTempoScale),
        @"nearestTempoDistanceLog":@(match.logarithmicDistance),
        @"compatibilityToleranceLog":@(log(1.04)),
        @"tempoRelationship":@"incompatible" };
}
static double SGEstimatedBeatDrift(SGStreamOverlap *o);
static NSDictionary *SGPhraseSourceSpanEvidence(SGStreamOverlap *o) {
    if(!o.beatmatched||!o.hasBpmA||!o.hasBpmB||!isfinite(o.bpmA)||!isfinite(o.bpmB)||
       o.bpmA<=0||o.bpmB<=0||!SGSpeed(o.speedA)||!SGSpeed(o.speedB)||o.bars<=0)return nil;
    double expected=o.bars*4.;
    double spanA=o.duration/1000.;
    double spanB=spanA*o.speedB/o.speedA;
    double beatsA=spanA*o.bpmA/60.;
    double beatsB=spanB*o.bpmB/60.;
    double drift=SGEstimatedBeatDrift(o);
    if(!isfinite(expected)||!isfinite(spanB)||!isfinite(beatsA)||!isfinite(beatsB))return nil;
    return @{@"expectedBeatsPerDeck":@(expected),@"outgoingSourceSpanSeconds":@(spanA),
        @"incomingSourceSpanSeconds":@(spanB),@"outgoingSourceBeats":@(beatsA),
        @"incomingSourceBeats":@(beatsB),@"outgoingBeatError":@(fabs(beatsA-expected)),
        @"incomingBeatError":@(fabs(beatsB-expected)),@"interDeckDriftBeats":isfinite(drift)?@(drift):NSNull.null};
}
// Preserve Spotify's tighter original BPM-A window for ordinary candidates.
// Allow reconstructed source spans for sustained phrases and the short
// outgoing filter handoff. Both decks must independently land within 0.20
// beat of the labeled span, with no more than 0.25 beat of drift.
static NSString *SGPhraseSpanQualification(SGStreamChoice *c,SGAutoDJTechnique technique) {
    SGStreamOverlap *o=c.overlap;
    if(!o.beatmatched||!o.hasBpmA||!o.hasBpmB||o.bpmA<=0||o.bpmB<=0||o.bars<=0)return nil;
    double phraseMs=o.bars*240000./o.bpmA;
    if(isfinite(phraseMs)&&fabs(o.duration-phraseMs)<=fmax(25,phraseMs*.005))
        return @"strict-native-bpm-a-span";
    BOOL sustained=SGHasSustainedPhraseSpan(o);
    BOOL shortFilter=o.bars==2 && o.duration>=3000 && o.duration<=6000 &&
        technique==SGAutoDJTechniqueFilter;
    BOOL nonrepeatingTechnique=technique==SGAutoDJTechniqueFilter||technique==SGAutoDJTechniqueTempo||
        technique==SGAutoDJTechniqueReverb||technique==SGAutoDJTechniqueEcho||
        technique==SGAutoDJTechniqueUnderwater;
    if((!sustained&&!shortFilter)||!nonrepeatingTechnique||c.preset.type!=3)return nil;
    NSDictionary *evidence=SGPhraseSourceSpanEvidence(o);
    if(!evidence||[evidence[@"outgoingBeatError"]doubleValue]>.20||
       [evidence[@"incomingBeatError"]doubleValue]>.20||
       ![evidence[@"interDeckDriftBeats"]isKindOfClass:NSNumber.class]||
       [evidence[@"interDeckDriftBeats"]doubleValue]>.25)return nil;
    return @"two-deck-source-span-0.20beat-drift-0.25beat";
}
static BOOL SGTechniqueArrangement(SGStreamChoice *c,SGAutoDJTechnique technique,BOOL individualAudition,BOOL nonbeatFilterAudition) {
    if(technique==SGAutoDJTechniqueFallback)return NO;
    if(nonbeatFilterAudition)return SGShortNonbeatFilter(c);
    SGStreamOverlap *o=c.overlap;
    // Native109926ff4..109927038 derives BPM as bars*240/A-source-span.
    // Require that same four-beat-bar relationship; a bar label and a nearby
    // tempo alone cannot qualify a musical phrase. Cue phase still needs audio.
    if(!o.beatmatched||!o.hasBpmA||!o.hasBpmB||o.bpmA<=0||o.bpmB<=0||o.bars<=0)return NO;
    NSString *phraseQualification=SGPhraseSpanQualification(c,technique);
    if(!phraseQualification)return NO;
    if(o.bars==2) {
        return technique==SGAutoDJTechniqueFilter && c.preset.type==3 &&
            [c.variant[@"catalogueShapeOnly"]boolValue] &&
            [c.variant[@"filterStyleID"]intValue]==6 &&
            ([c.variant[@"eqStyleID"]intValue]==1||[c.variant[@"eqStyleID"]intValue]==4);
    }
    // The native response supplies no verified vocal-safe phrase signal. The
    // rejected vocal loop demonstrates why geometry alone cannot authorize an
    // automatic repeat. Controlled auditions can characterize the renderer;
    // normal selection must retain the unknown rather than claim instrumental.
    if(technique==SGAutoDJTechniqueLoop&&!individualAudition)return NO;
    // Keep short stutters intentional and bounded. Other techniques need an
    // actual overlap and a known native bass/EQ stage. All still pass the same
    // source, effective-tempo, outgoing-side and active-window safety policy.
    if(technique==SGAutoDJTechniqueStutter){
        if(!individualAudition&&[c.variant[@"rhythmWindowRenderVerified"]isEqual:@NO])return NO;
        double active=c.overlap.duration/1000./c.overlap.speedA*[c.variant[@"rhythmEffectSpanFraction"]doubleValue];
        return active>0&&active<=2&&([c.variant[@"volumeStyleID"]intValue]==7||c.overlap.duration<=2000);
    }
    return c.overlap.duration>=3000&&c.preset.type==3&&
        ([c.variant[@"eqStyleID"]intValue]==1||[c.variant[@"eqStyleID"]intValue]==4);
}
// Admission precedes every automatic ranking path, including conservative and
// legacy selection. Renaming a rejected technique cannot remove its native DSP.
// There is currently no production source-region content proof for repetitions.
// Explicit diagnostic auditions may characterize them under the usual geometry,
// side and duration checks, but never grant automatic permission.
static NSString *SGAutomaticEffectRejection(SGStreamChoice *choice) {
    uint32_t effects=[choice.variant[@"effects"]unsignedIntValue];
    if((effects&SGAutoDJEffectStutter)&&
       ![choice.variant[@"rhythmWindowRenderVerified"]isEqual:@YES])
        return @"stutter-active-window-unverified";
    if(effects&(SGAutoDJEffectLoop|SGAutoDJEffectStutter))
        return @"repeated-phrase-content-unknown";
    return nil;
}
// Prefer an intact native phrase, never extend its bytes or infer vocal safety.
static double SGEstimatedBeatDrift(SGStreamOverlap *o);
static uint32_t SGTechniqueOutgoingEffect(SGAutoDJTechnique technique) {
    switch (technique) {
        case SGAutoDJTechniqueReverb: return SGAutoDJEffectReverb;
        case SGAutoDJTechniqueEcho: return SGAutoDJEffectEcho;
        case SGAutoDJTechniqueFilter: return SGAutoDJEffectFilter;
        case SGAutoDJTechniqueUnderwater: return SGAutoDJEffectUnderwater;
        default: return 0;
    }
}
static BOOL SGHasCleanSiblingOnSameGeometry(SGStreamChoice *choice,
    NSArray<SGStreamChoice *> *choices, uint32_t effect) {
    if (!effect || [choice.variant[@"variant"] isEqual:@"native-original"]) return NO;
    for (SGStreamChoice *sibling in choices) {
        if (sibling == choice || sibling.preset.presetID != choice.preset.presetID ||
            ![sibling.overlap.raw isEqual:choice.overlap.raw] ||
            ![sibling.variant[@"variant"] isEqual:@"native-original"]) continue;
        if (([sibling.variant[@"outgoingOnlyEffects"] unsignedIntValue] & effect) == 0)
            return YES;
    }
    return NO;
}
static BOOL SGEarlyLongMix(SGStreamChoice *c, double sourceDuration) {
    SGStreamOverlap *o=c.overlap;
    if (!SGIsSustainedDJChoice(c) ||
        !SGTechniqueArrangement(c, SGChoiceTechnique(c), NO, NO)) return NO;
    double ratio=(o.bpmA*o.speedA)/(o.bpmB*o.speedB);
    // Long overlap magnifies even small residual tempo errors. Half/double-time
    // relationships stay available to the short policy, not this preference.
    if (!isfinite(ratio) || fabs(log(ratio)) > log(1.005)) return NO;
    double drift=SGEstimatedBeatDrift(o);
    if(!isfinite(drift)||drift>.25)return NO;
    double remaining=sourceDuration-o.startA/1000.;
    double tail=remaining-o.duration/1000.;
    // A qualified native phrase can hand over earlier in the song.
    return remaining>=16 && tail>=-.25;
}
// Native style admission allows up to four percent effective tempo difference.
// Use the resulting slip over the actual overlap to rank compatible choices.
static double SGEstimatedBeatDrift(SGStreamOverlap *o) {
    if(!o.beatmatched||!o.hasBpmA||!o.hasBpmB)return NAN;
    double outgoingBpm=o.bpmA*o.speedA,incomingBpm=o.bpmB*o.speedB;
    SGAutoDJTempoMatch match;
    if(!SGAutoDJCompareTempos((SGAutoDJTempo){outgoingBpm,SGAutoDJBeatsPerMinute},
        (SGAutoDJTempo){incomingBpm,SGAutoDJBeatsPerMinute},log(1.04),&match)||
       match.relationship==SGAutoDJTempoIncompatible)return NAN;
    return fabs(outgoingBpm-incomingBpm*match.secondTempoScale)*(o.duration/1000./o.speedA)/60.;
}
static double SGOverlapPlaybackSeconds(SGStreamOverlap *o) {
    return o.duration / 1000.0 / (o.beatmatched ? o.speedA : 1.0);
}

// Anchor every live transition to the incoming recording. A/B is unchanged,
// so the same region of each song is heard. Never carry a time-stretcher
// into the new solo, even when the outgoing gain reaches zero early.
static SGStreamOverlap *SGSourceSpeedIncoming(SGStreamOverlap *o) {
    if (!o || !SGSpeed(o.speedA) || !SGSpeed(o.speedB) ||
        (o.hasItemB && (!isfinite(o.itemSpeedB) || o.itemSpeedB != 1.))) return nil;
    if (o.speedB == 1.) return o;
    float rate = o.beatmatched ? (float)(o.speedA / o.speedB) : 1.f;
    if (!SGSpeed(rate)) return nil;
    SGWire r=SGReader(o.raw);
    SGField f;
    NSUInteger start=0;
    NSMutableData *raw=[NSMutableData data];
    while (SGNext(&r,&f)) {
        if (f.number==6 || f.number==7) {
            float value=f.number==6 ? rate : 1.f;
            uint32_t bits;
            memcpy(&bits,&value,sizeof(bits));
            bits=CFSwapInt32HostToLittle(bits);
            SGPutVarint(raw,(f.number<<3)|5);
            [raw appendBytes:&bits length:sizeof(bits)];
        } else [raw appendBytes:r.bytes+start length:r.cursor-start];
        start=r.cursor;
    }
    return r.bad ? nil : SGParseOverlap(raw);
}

// Preserve source cues, preset and unknown fields when changing deck rates.
static SGStreamOverlap *SGVocalRetime(SGStreamOverlap *,int32_t,int32_t,int32_t,int,BOOL);
static NSArray *SGVocalIntervals(NSString *);
static NSArray *SGVocalEvidence(NSArray *, NSArray *);
static double SGVocalPhrasePenalty(SGStreamOverlap *, NSArray *, NSArray *);
static SGDeckContrast SGMeasureContrast(SGStreamOverlap *, NSDictionary *, NSDictionary *);
static double SGStructureScore(SGStreamOverlap *, NSDictionary *, NSDictionary *);

// Some catalogue pairs have, for example, 186 and 95 BPM over a common
// 95 BPM bar grid. Accept that spelling only when BOTH measured source
// spans agree with the written bar count, one at half/double the other.
static double SGDJAlternateMeter(SGStreamOverlap *o) {
    if (!o.beatmatched || !o.hasBpmA || !o.hasBpmB || o.bars<2 || o.bars>64 ||
        !SGSpeed(o.speedA) || !SGSpeed(o.speedB) || o.duration<=0) return 0.;
    double expected=o.bars*4., a=(o.duration/1000.)*o.bpmA/60.;
    double b=SGOverlapPlaybackSeconds(o)*o.speedB*o.bpmB/60.;
    if (!isfinite(a) || !isfinite(b) || fabs(b-expected)>.20 ||
        (fabs(a*.5-expected)>.20 && fabs(a*2.-expected)>.20)) return 0.;
    double beat=SGOverlapPlaybackSeconds(o)/expected;
    return beat>=.30 && beat<=.94 ? beat : 0.;
}

// A drop needs a measured beat. A native bar count supplies a grid when
// the menu omits per-track BPM. Never infer one from the song genre.
static double SGDJMixBeat(SGStreamOverlap *o) {
    if (!o.beatmatched) return 0;
    double drift=SGEstimatedBeatDrift(o);
    if (o.hasBpmA && o.hasBpmB && (!isfinite(drift) || drift>.20)) return 0;
    double alternate=SGDJAlternateMeter(o);
    if (alternate>0.) return alternate;
    double bpm=o.hasBpmA ? o.bpmA*o.speedA : o.hasBpmB ? o.bpmB*o.speedB : 0.;
    double beat=bpm>0 ? 60./bpm : o.bars>0 ? SGOverlapPlaybackSeconds(o)/(4.*o.bars) : 0.;
    if (beat>.94 && beat<=1.5) beat*=.5;
    return beat>=.30 && beat<=.94 ? beat : 0;
}

static double SGNearbySample(NSArray *,double);
static double SGDeckBoundary(NSDictionary *,double,double,BOOL);
static BOOL SGDJAttack(NSDictionary *map,double t) {
    double before=SGNearbySample(map[@"drumActivity"],t-.65);
    double after=SGNearbySample(map[@"drumActivity"],t+.65);
    double rise=SGNearbySample(map[@"shortTermLoudness"],t+.75)-SGNearbySample(map[@"shortTermLoudness"],t-.75);
    double bass=SGNearbySample(map[@"bassActivity"],t+.65)-SGNearbySample(map[@"bassActivity"],t-.65);
    return after>.45 && after-before>.19 && (rise>2.5 || bass>.2);
}
// Only treat a ratio near 2:1 as a possible half-time match. Rounding
// 130 -> 80 BPM to 130 -> 160 would reverse the direction of the handoff.
// This comparison never authorizes a deck speed or a beat grid.
static double SGDJTempoStep(SGStreamOverlap *o) {
    if (!o.hasBpmA || !o.hasBpmB || !isfinite(o.bpmA) || !isfinite(o.bpmB) ||
        o.bpmA<40 || o.bpmB<40 || o.bpmA>240 || o.bpmB>240) return 0.;
    double ratio=o.bpmB/o.bpmA;
    while (ratio>1.72) ratio*=.5;
    while (ratio<1./1.72) ratio*=2.;
    return log2(ratio);
}
static double SGDJSourcePulse(SGStreamOverlap *o) {
    double bpm=o.bpmA*(o.beatmatched ? o.speedA : 1.);
    if (!o.hasBpmA || !isfinite(bpm)) return 0.;
    if (bpm>160 && bpm<=220) bpm*=.5;
    if (bpm>=40 && bpm<64) bpm*=2.;
    return bpm>=64 && bpm<=200 ? 60./bpm : 0.;
}

// Each candidate asks thousands of questions about the same two
// timelines. Read the numeric fields once per ranking operation. This
// immutable, local view still supports the regular NSArray operations
// used for selecting individual phrases. No global or per-track cache.
typedef struct {
    double start, end, weight, density, prominence;
    BOOL hasDensity;
} SGDJVoiceInterval;
static SGDJVoiceInterval SGDJReadInterval(NSDictionary *row) {
    return (SGDJVoiceInterval){[row[@"start"] doubleValue],[row[@"end"] doubleValue],
        [row[@"weight"] doubleValue],[row[@"density"] doubleValue],
        [row[@"prominence"] doubleValue],row[@"density"]!=nil};
}
@interface SGDJVoiceTimeline : NSArray<NSDictionary *> {
@public
    const SGDJVoiceInterval *intervals;
    NSUInteger length;
@private
    NSArray *_rows;
    NSData *_storage;
}
- (instancetype)initWithRows:(NSArray *)rows;
@end
@implementation SGDJVoiceTimeline
- (instancetype)initWithRows:(NSArray *)rows {
    if (!(self=[super init])) return nil;
    _rows=[rows copy];
    length=_rows.count;
    NSMutableData *bytes=[NSMutableData dataWithLength:length*sizeof(SGDJVoiceInterval)];
    SGDJVoiceInterval *raw=bytes.mutableBytes;
    NSUInteger i=0;
    for (NSDictionary *line in _rows) raw[i++]=SGDJReadInterval(line);
    _storage=bytes;
    intervals=_storage.bytes;
    return self;
}
- (NSUInteger)count { return length; }
- (id)objectAtIndex:(NSUInteger)index { return _rows[index]; }
- (NSUInteger)countByEnumeratingWithState:(NSFastEnumerationState *)state
    objects:(id __unsafe_unretained [])objects count:(NSUInteger)count {
    return [_rows countByEnumeratingWithState:state objects:objects count:count];
}
@end
static NSArray *SGDJIndexVoices(NSArray *lines) {
    if (!lines.count || lines.count>12000 || [lines isKindOfClass:SGDJVoiceTimeline.class]) return lines;
    return [[SGDJVoiceTimeline alloc] initWithRows:lines] ?: lines;
}

// Confidence is separate from delivery. A short gap between words remains
// usable, and a strong vocal adds cost only where it overlaps the effect.
static inline const SGDJVoiceInterval *SGDJIntervals(NSArray *lines) {
    return [lines isKindOfClass:SGDJVoiceTimeline.class] ? ((SGDJVoiceTimeline *)lines)->intervals : NULL;
}
static double SGDJIntervalWeight(SGDJVoiceInterval r,double begin,double end) {
    // A line-only provider may stretch a short line over an interlude.
    // Keep its endpoints protected. Never dilute measured prominence.
    double length=r.end-r.start;
    if (r.weight==.5 && r.hasDensity && length>10. && r.density<.12 && !r.prominence) {
        double at=.5*(begin+end)-r.start;
        double head=fmax(6.,2.+length*r.density*3.);
        if (at>head) r.weight*=fmax(.38,1.-(at-head)*.24);
    }
    return r.weight*(1.+.45*r.density+.7*r.prominence);
}
static double SGDJLineVoiceWeight(NSDictionary *row,double begin,double end) {
    return SGDJIntervalWeight(SGDJReadInterval(row),begin,end);
}
static double SGDJVoiceCost(NSArray *lines,double from,double to) {
    if (!(to>from)) return 0.;
    double cost=0;
    const SGDJVoiceInterval *indexed=SGDJIntervals(lines);
    for (NSUInteger i=0,n=lines.count;i<n;i++) {
        SGDJVoiceInterval r=indexed ? indexed[i] : SGDJReadInterval(lines[i]);
        double begin=fmax(from,r.start), end=fmin(to,r.end);
        if (end<=begin) continue;
        cost+=(end-begin)*SGDJIntervalWeight(r,begin,end);
    }
    return fmin(2.,cost/(to-from));
}
// Estimate the change in vocal delivery from several lines, not genre,
// artist or BPM. Missing observations are not evidence of a gentle vocal.
static double SGDJDelivery(NSArray *lines,double left,double right) {
    double evidence=0.,weighted=0.;
    unsigned count=0;
    for (NSDictionary *line in lines) {
        double lo=[line[@"start"] doubleValue],hi=[line[@"end"] doubleValue];
        double span=fmin(right,hi)-fmax(left,lo);
        if (span<.12 || hi-lo>10. || [line[@"weight"] doubleValue]<=.25) continue;
        double density=[line[@"density"] doubleValue], lead=[line[@"prominence"] doubleValue];
        if (!(density>0 || lead>0)) continue;
        double weight=fmin(4.,span)*[line[@"weight"] doubleValue];
        weighted+=weight*fmin(1.,lead>0. && density>0. ? .55*lead+.45*density : fmax(lead,density));
        evidence+=weight;
        ++count;
    }
    return count>=2 && evidence>=1. ? weighted/evidence : NAN;
}
// Echo captures the end of a sung phrase. The other rhythmic fills seek
// a gap, which may contain only a hi-hat or a rest when used as a delay tap.
// All offsets here are in real seconds relative to the overlap's first frame.
static double SGDJEchoCapture(NSArray *outLines,NSArray *inLines,double start,double entry,
                             double rateA,double rateB,double span,double pulse,double release) {
    if (span<8. || !outLines.count || rateA<=0. || rateB<=0.) return 0.;
    double delay=pulse>0. ? .75*pulse : .34;
    double best=-INFINITY, capture=0.;
    for (NSDictionary *line in outLines) {
        double end=([line[@"end"] doubleValue]-start)/rateA;
        // A planned release silences later lines. Never choose one of
        // those lines just because it scores nearer the middle of the fade.
        if (release>0. && fabs(end-release)>.002) continue;
        double at=end-.90*delay;
        if (at<fmax(.8,.14*span) || at>.59*span || at+6.*delay>span-.15 ||
            [line[@"weight"] doubleValue]<.4 || [line[@"start"] doubleValue]>start+(end-.16)*rateA) continue;
        double tail=SGDJVoiceCost(outLines,start+at*rateA,start+end*rateA);
        double rest=SGDJVoiceCost(outLines,start+(end+.04)*rateA,start+(end+.75)*rateA);
        double pickup=SGDJVoiceCost(inLines,entry+(at-.1)*rateB,entry+(end+2.5*delay)*rateB);
        double score=tail-.85*rest-1.6*pickup-2.25*fabs(end/span-.43);
        if (tail>.15 && score>best) { best=score; capture=at; }
    }
    return capture;
}
// The live roll and the incoming EQ must agree on the same phrase.
// Both current lines have to contain the entire shorter figure.
static double SGDJRollReply(NSDictionary *detail,SGStreamOverlap *o,NSArray *lines,NSArray *incomingLines,
                            double target,double pulse) {
    double span=SGOverlapPlaybackSeconds(o);
    if (!(!o.beatmatched && o.bpmA>160. && o.bpmA<=220. && pulse>=.54 && pulse<.75 &&
          lines.count>=2 && incomingLines.count>=2 && span>=16. && span<=32.01 &&
          ![detail[@"measuredVoice"] boolValue] && ![detail[@"gapInBoth"] boolValue] &&
          ![detail[@"shortFillEnd"] doubleValue] && [detail[@"fillVoice"] doubleValue]>.5)) return 0.;
    double a=o.startA*.001, b=o.startB*.001;
    for (NSUInteger i=1;i<incomingLines.count;i++) {
        SGDJVoiceInterval prev=SGDJReadInterval(incomingLines[i-1]), next=SGDJReadInterval(incomingLines[i]);
        double answer=next.start-b, end=SGDJVocalRollBoundary(answer,pulse), begin=end-2.*pulse;
        if (!(fabs(answer-target)<=pulse*.75 && next.start>=prev.end-.05 && next.start<=prev.end+.16 &&
              prev.start<=b+begin-.15 && prev.end>=b+end+.15 && prev.end-prev.start<=9. &&
              next.end-next.start>=1. && next.end-next.start<=9. &&
              prev.weight>=.4 && next.weight>=.4 && prev.density>=.14 && next.density>=.14)) continue;
        for (NSDictionary *row in lines) {
            SGDJVoiceInterval line=SGDJReadInterval(row);
            if (line.start<=a+begin-.15 && line.end>=a+end+.15 && line.end-line.start<=9. &&
                line.weight>=.4 && line.density>=.14) {
                return answer;
            }
        }
    }
    return 0.;
}

// Scan aligned bar lines inside the actual source overlap, not the whole track.
// A phrase with vocals on both sides is a hook candidate, not a verified chorus.
// Stereo focus and short backing layers should frame a sung line, not
// the empty interval selected for a drum fill. Evaluate both *source*
// clocks once for the final cue. A single timed side can locate a voice,
// but cannot certify that the opposite deck is an instrumental.
static void SGDJFrameLead(NSMutableDictionary *detail, SGStreamOverlap *o,
                          NSArray *lines, NSArray *incomingLines) {
    double span=SGOverlapPlaybackSeconds(o);
    if ((!lines.count && !incomingLines.count) || !isfinite(span) || span<9. || span>45.) return;
    double beat=SGDJMixBeat(o) ?: SGDJSourcePulse(o);
    if (!(beat>=.30 && beat<=.94)) beat=.46;
    double sa=o.beatmatched ? o.speedA : 1., sb=o.beatmatched ? o.speedB : 1.;
    double a=o.startA*.001, b=o.startB*.001;
    double ratio=[detail[@"gainHandoff"] doubleValue] ?: .5;
    double target=span*fmin(.63,fmax(.37,ratio));
    double best=0., at=0.;
    // The first beat is a capture. The next six beats are the body of
    // Acapella Bridge. Do not move the hook, gain curves or bass change.
    for (int i=4;i<=112;i++) {
        double t=i*beat;
        if (t>span*.73 || t+3.*beat>span-.1) break;
        if (t<span*.27 || t-4.*beat<.55) continue;
        double x=SGDJVoiceCost(lines,a+(t-3.*beat)*sa,a+(t+3.*beat)*sa);
        double y=SGDJVoiceCost(incomingLines,b+(t-3.*beat)*sb,b+(t+3.*beat)*sb);
        if (fmax(x,y)<.24 || fmin(x,y)>.22) continue;
        // A phrase on the quieter deck may already be deliberately ducked.
        if ((x>y && t>target+beat) || (y>x && t<target-beat)) continue;
        double center=x>y ? SGDJVoiceCost(lines,a+(t-beat)*sa,a+(t+beat)*sa) :
            SGDJVoiceCost(incomingLines,b+(t-beat)*sb,b+(t+beat)*sb);
        if (center<.25) continue;
        double score=fmin(1.,fmax(x,y))+.4*fmin(1.,center)-2.*fmin(x,y)-fabs(t-target)/span;
        if (score>best) { at=t; best=score; }
    }
    if (at>0.) detail[@"leadPivot"]=@(at);
    // The first beat of a roll is captured before the four audible
    // beats. A clean gate can still contain a sung word in that earlier
    // capture. A stereo sweep needs no dry slice, but it does need a
    // little clear space on the incoming lead. Score the final overlap
    // once, using the two independent source clocks.
    double pulse=SGDJMixBeat(o) ?: SGDJSourcePulse(o);
    double fill=[detail[@"fillPivot"] doubleValue];
    // At a folded source tempo a full roll can replay the first syllable of
    // a new line. Mark an answer only if both current phrases contain the
    // entire shorter figure. This is vocal material, never a clean rest.
    if (![detail[@"sparsePickup"] doubleValue] && [detail[@"competingVoices"] doubleValue]>.3 &&
        [detail[@"gainPolicy"] isEqual:@"phrase-power"] && [detail[@"gainHandoff"] doubleValue]>0.) {
        double answer=SGDJRollReply(detail,o,lines,incomingLines,target,pulse);
        if (answer>0.) {
            detail[@"rollAnswer"]=@(answer);
            detail[@"rollAnswerPulse"]=@(pulse);
        }
    }
    // A gate passes the capture beat through. A roll repeats it. Search
    // close to the gate, on the same grid, for room for all five beats.
    // Require both an actual release and a pickup close to that space.
    if (o.beatmatched && lines.count>=2 && incomingLines.count>=2 && span>=14. &&
        pulse>=.30 && pulse<=.94 && [detail[@"gapInBoth"] boolValue] &&
        ![detail[@"measuredVoice"] boolValue] && ![detail[@"unsafe"] boolValue] &&
        ![detail[@"sparsePickup"] doubleValue] && fill>0.) {
        for (int k=0;k<=6;k++) {
            int delta=(k%2) ? (k+1)/2 : -k/2;
            double end=fill+delta*pulse;
            if (end<.30*span || end>.80*span || end-5.*pulse<.6) continue;
            double from=end-5.*pulse-.21, to=end+.21;
            if (SGDJVoiceCost(lines,a+from*sa,a+to*sa)>0. ||
                SGDJVoiceCost(incomingLines,b+from*sb,b+to*sb)>0. ||
                SGDJVoiceCost(lines,a+(from-4.)*sa,a+from*sa)<.08 ||
                SGDJVoiceCost(incomingLines,b+to*sb,b+(to+4.)*sb)<.08) continue;
            detail[@"rollEnd"]=@(end);
            detail[@"rollPulse"]=@(pulse);
            break;
        }
    }
    // With timestamps on one source, find a short space right before
    // a known pickup or just after a release. This is NOT evidence of
    // instrumental music. Only non-repeating motion with a protected
    // center may use it. Do not infer a gap from an empty track map.
    if ((lines.count>0)!=(incomingLines.count>0) && pulse>=.30 && pulse<=.94 &&
        span>=18. && span<=32.01 && [detail[@"smoothEQ"] boolValue] &&
        ![detail[@"unsafe"] boolValue] && [detail[@"partialPhrases"] boolValue]) {
        BOOL beforePickup=incomingLines.count>0;
        NSArray *known=beforePickup ? incomingLines : lines;
        double rate=beforePickup ? sb : sa, origin=beforePickup ? b : a;
        double best=INFINITY, picked=0.;
        if (known.count>=3) for (NSDictionary *line in known) {
            double x=[line[@"start"] doubleValue], y=[line[@"end"] doubleValue];
            if (!(y-x>=.65 && y-x<=9. && [line[@"weight"] doubleValue]>=.4 &&
                  ([line[@"density"] doubleValue]>=.14 || [line[@"prominence"] doubleValue]>=.3))) continue;
            double edge=((beforePickup ? x : y)-origin)/rate;
            if (edge<.15*span || edge>.88*span) continue;
            double end=beforePickup ? floor((edge-.19)/pulse)*pulse :
                (ceil((edge+.19)/pulse)+4.)*pulse;
            if (end<.35*span || end>.84*span || end-5.*pulse<.62) continue;
            if (SGDJVoiceCost(known,origin+(end-4.*pulse-.15)*rate,origin+(end+.15)*rate)>.005) continue;
            double cost=fabs(end-target-.5*pulse);
            if (cost<best) { best=cost; picked=end; }
        }
        if (picked>0.) {
            detail[@"motionEnd"]=@(picked);
            detail[@"motionPulse"]=@(pulse);
            detail[@"beforePickup"]=@(beforePickup);
        }
    }
    if (lines.count>=2 && incomingLines.count>=2 && span>=12. && pulse>=.30 && pulse<=.94 &&
        fill>=5.*pulse+.10 && fill<=span-.12 && fabs(remainder(fill,pulse))<=.002) {
        double begin=fill-5.*pulse-.10, open=fill-4.*pulse, after=fill+.12;
        double captured=fmax(SGDJVoiceCost(lines,a+begin*sa,a+(open+.10)*sa),
                             SGDJVoiceCost(incomingLines,b+begin*sb,b+(open+.10)*sb));
        detail[@"captureVoice"]=@(captured);
        // A reverse fill records one beat and plays the same beat backwards
        // twice. The five-beat roll window can still contain a lyric when
        // these three beats fit exactly between the release and the pickup.
        if (!o.beatmatched && [detail[@"gapInBoth"] boolValue] &&
            [detail[@"openIntro"] boolValue] && ![detail[@"partialPhrases"] boolValue] &&
            ![detail[@"hasEnergy"] boolValue] && ![detail[@"measuredVoice"] boolValue] &&
            ![detail[@"unsafe"] boolValue] && [detail[@"tempoStep"] doubleValue]<-.24) {
            double capture=fill-3.*pulse;
            SGDJVoiceInterval first=SGDJReadInterval(incomingLines.firstObject);
            double room=first.start-b-fill;
            if (first.weight>=.4 && first.end-first.start>=.65 && room>=.22 && room<=1.5*pulse &&
                SGDJVoiceCost(lines,a+capture-.22,a+fill+.22)==0. &&
                SGDJVoiceCost(incomingLines,b+capture-.22,b+fill+.22)==0.) {
                for (NSDictionary *row in lines) {
                    SGDJVoiceInterval line=SGDJReadInterval(row);
                    double rest=a+capture-line.end;
                    if (line.weight>=.4 && line.end-line.start>=.65 && rest>=.22 && rest<=1.5*pulse) {
                        detail[@"reversePulse"]=@(pulse);
                        detail[@"reverseEnd"]=@(fill);
                        break;
                    }
                }
            }
        }
        double tailA=SGDJVoiceCost(lines,a+(open-.10)*sa,a+after*sa);
        double leadB=SGDJVoiceCost(incomingLines,b+begin*sb,b+(after+.25)*sb);
        double before=SGDJVoiceCost(lines,a+fmax(-3.,open-12.)*sa,a+open*sa);
        double response=SGDJVoiceCost(incomingLines,b+after*sb,b+(after+13.)*sb);
        if (leadB<.02 && before>.035 && response>.035) {
            // Wide spaces, including intros whose next line is more
            // than eight seconds away, can carry gentle movement. Do
            // not infer silence, an isolated stem or a drop from them.
            if (tailA<.025) detail[@"sweepRoom"]=@YES;
            else if (tailA>.23 &&
                SGDJVoiceCost(lines,a+after*sa,a+(after+1.2)*sa)<.06 &&
                SGDJVoiceCost(incomingLines,b+after*sb,b+(after+1.2)*sb)<.06)
                detail[@"releaseRoom"]=@YES;
        }
    }
}

static NSDictionary *SGDJDescribe(SGStreamOverlap *o,SGDJFeatures f,NSDictionary *a,NSDictionary *b,NSArray *lines,NSArray *incomingLines) {
    double beat=SGDJMixBeat(o), span=f.span;
    double start=o.startA/1000., entry=o.startB/1000.;
    double speedA=o.beatmatched ? o.speedA : 1.,speedB=o.beatmatched ? o.speedB : 1.;
    double deliveryA=SGDJDelivery(lines,start-5.,start+span*speedA);
    double deliveryB=SGDJDelivery(incomingLines,entry,entry+span*speedB+8.);
    BOOL delivery=isfinite(deliveryA) && isfinite(deliveryB);
    double pivot=span*.5, top=-INFINITY;
    BOOL drop=NO,both=NO,phrase=NO,hook=NO;
    if (beat>0) for (double t=4*beat;t<span-beat && t<=35;t+=4*beat) {
        double x=start+t*speedA,y=entry+t*speedB;
        BOOL d=SGDJAttack(b,y), dd=d && SGDJAttack(a,x);
        BOOL boundary=SGDeckBoundary(b,y,o.bpmB,YES)>=2;
        BOOL h=boundary && SGDeckBoundary(a,x,o.bpmA,YES)>=2 &&
            SGNearbySample(a[@"vocalActivity"],x-.5)>.32 && SGNearbySample(b[@"vocalActivity"],y+.5)>.32;
        double outgoing=SGDJVoiceCost(lines,x-2*beat*speedA,x);
        double incoming=SGDJVoiceCost(incomingLines,y-2*beat*speedB,y);
        double score=5*dd+3*h+2*d+boundary-fabs(t/span-.5)
            -1.2*(outgoing+incoming)-3.*fmin(outgoing,incoming);
        if (score>top) { top=score; pivot=t; drop=d; both=dd; phrase=boundary; hook=h; }
    }
    // A bus fill should finish at a musical boundary with space for it.
    // Keep one beat of dry capture, then protect the following 2–4 beats
    // on BOTH source clocks. A source tempo is useful for subdivision
    // even when there is no common grid.
    double pulse=beat ?: SGDJSourcePulse(o);
    double echoCapture=SGDJEchoCapture(lines,incomingLines,start,entry,speedA,speedB,span,pulse,o.echoLeadRelease);
    double echoDelay=pulse>0. ? .75*pulse : .34;
    BOOL echoRoom=echoCapture>0. && incomingLines.count &&
        SGDJVoiceCost(incomingLines,entry+echoCapture*speedB,entry+(echoCapture+4.*echoDelay)*speedB)<.06 &&
        SGDJVoiceCost(lines,start+(echoCapture+echoDelay)*speedA,start+(echoCapture+2.5*echoDelay)*speedA)<.22;
    double fillRisk=0.,fillPivot=pivot;
    if (span>=6. && (lines.count || incomingLines.count)) {
        double step=pulse>0 ? pulse : .25;
        double ideal=pivot, bestFill=-INFINITY;
        for (int i=1; i<=128; ++i) {
            double at=i*step;
            if (at>span*.80 || at>span-.12) break;
            if (at<fmax(span*.27,5.*step+.5)) continue;
            double pre=4.*(pulse>0 ? pulse : .42);
            double voiceA=SGDJVoiceCost(lines,start+(at-pre)*speedA,start+(at+.10)*speedA);
            double voiceB=SGDJVoiceCost(incomingLines,entry+(at-pre)*speedB,entry+(at+.10)*speedB);
            double risk=fmax(voiceA,voiceB)+.35*fmin(voiceA,voiceB);
            // A fill affects the stereo bus. With a verse running right
            // through the fade, prefer the beat where the *louder* deck
            // has an instrumental. Keep the unweighted risk for the dry
            // center and automatic eligibility. Missing lyrics never prove
            // the other deck is an instrumental.
            double exposed=risk;
            if (lines.count && incomingLines.count && span>=12.) {
                double phase=fmin(1.,fmax(0.,(at-.5*pre)/span));
                double wa=.35+.65*cos(phase*M_PI_2);
                double wb=.35+.65*sin(phase*M_PI_2);
                exposed=fmax(wa*voiceA,wb*voiceB)+.35*fmin(wa*voiceA,wb*voiceB);
            }
            double score=-4.*exposed-1.50*fabs(at-ideal)/span+((pulse>0 && i%4==0) ? .22 : 0.);
            if (score>bestFill) { bestFill=score; fillPivot=at; fillRisk=risk; }
        }
    }
    // For short transitions examine the last few usable outgoing beats.
    // Without a grid we can still avoid cutting through a known lyric.
    double step=beat>0 ? beat : .125, lead=0., bestCost=INFINITY;
    if (span<9.) for (double l=ceil(1.35/step)*step;l<=2.25;l+=step) {
        double end=start-l*speedA, begin=end-(beat>0 ? 2*beat : .92)*speedA;
        if (begin<0.) continue;
        double cost=SGDJVoiceCost(lines,begin,end)+.18*(l-1.35);
        if (cost<bestCost) { bestCost=cost; lead=l; }
    }
    double t=start+fillPivot*speedA;
    // A gap in word timing can host a short fill. It does not prove
    // silence or identify an instrumental, especially with unsynced text.
    BOOL lyricGap=NO;
    if (lines.count && incomingLines.count && fillRisk<.035 && pulse>0) {
        double in=entry+fillPivot*speedB;
        double pre=4.*pulse;
        BOOL nearbyA=SGDJVoiceCost(lines,t-(pre+8.)*speedA,t+8.*speedA)>.02;
        BOOL nearbyB=SGDJVoiceCost(incomingLines,in-(pre+8.)*speedB,in+8.*speedB)>.02;
        lyricGap=nearbyA && nearbyB;
    }
    // A full four-beat fill often reaches into the preceding line. Search
    // separately for two clean audible beats plus a phase margin on
    // both sides. The roll additionally replays its preceding dry beat;
    // the gate merely passes it through. Neither changes the track cues.
    double shortFill=0., shortScore=-INFINITY;
    BOOL cleanCapture=NO;
    if (!lyricGap && pulse>=.30 && pulse<=.94 && span>=12. && lines.count && incomingLines.count) {
        for (int i=5;i<=128;i++) {
            double at=i*pulse;
            if (at>span*.76) break;
            if (at<span*.30 || at-3.*pulse<.5) continue;
            double from=at-2.*pulse-.21, to=at+.21;
            double x=start+from*speedA, y=entry+from*speedB;
            if (SGDJVoiceCost(lines,x,start+to*speedA)>.005 ||
                SGDJVoiceCost(incomingLines,y,entry+to*speedB)>.005 ||
                SGDJVoiceCost(lines,x-7.*speedA,start+(to+7.)*speedA)<.022 ||
                SGDJVoiceCost(incomingLines,y-7.*speedB,entry+(to+7.)*speedB)<.022) continue;
            BOOL dry=SGDJVoiceCost(lines,x-pulse*speedA,x)<.005 &&
                SGDJVoiceCost(incomingLines,y-pulse*speedB,y)<.005;
            double quality=.22*dry+.09*(i%4==0)-fabs(at-pivot)/span;
            if (quality>shortScore) { shortScore=quality; shortFill=at; cleanCapture=dry; }
        }
    }
    // On slower, already locked beats the final space between two lines
    // may only fit one beat. Use two eighth notes there. This is a gate
    // on the current signal, never a license to repeat a sung pickup.
    BOOL divided=NO;
    if (!shortFill && !lyricGap && beat>=.60 && beat<=.94 && span>=14. &&
        lines.count && incomingLines.count && fillRisk>.12) {
        double unit=.5*beat;
        for (int i=6;i<=160;i++) {
            double at=i*unit;
            if (at>fmin(.93*span,span-1.4)) break;
            if (at<.31*span) continue;
            double from=at-beat-.10, to=at+.10;
            double ax=start+from*speedA, ay=start+to*speedA;
            double bx=entry+from*speedB, by=entry+to*speedB;
            if (SGDJVoiceCost(lines,ax,ay)>0. || SGDJVoiceCost(incomingLines,bx,by)>0. ||
                SGDJVoiceCost(lines,ax-2.5*speedA,ax)<.08 ||
                SGDJVoiceCost(incomingLines,by,by+2.5*speedB)<.08) continue;
            double quality=.05*(i%2==0)-fabs(at-pivot)/span;
            if (quality>shortScore) { shortScore=quality; shortFill=at; divided=YES; }
        }
    }
    double vocal=SGNearbySample(a[@"vocalActivity"],t-.65);
    BOOL measured=isfinite(vocal);
    // A roll or brake acts on both tracks. Check the whole affected interval
    // before treating it as instrumental, including any incoming pickup.
    double pre=beat>0 ? 4.*beat : 1.7;
    BOOL backing=SGDJBacking(a[@"vocalActivity"],fmax(start,t-fmax(3.,pre)),t) &&
        SGDJBacking(b[@"vocalActivity"],entry+fmax(0.,fillPivot*speedB-fmax(3.,pre)),entry+fillPivot*speedB);
    if (!measured) vocal=0;
    for (NSDictionary *row in lines) if ([row[@"start"] doubleValue]<t &&
        [row[@"end"] doubleValue]>t-pre) vocal=fmax(vocal,[row[@"weight"] doubleValue]);
    double drums=SGNearbySample(a[@"drumActivity"],t-.65),bass=SGNearbySample(a[@"bassActivity"],t-.65);
    return @{@"bpmA":@(o.hasBpmA && isfinite(o.bpmA) ? o.bpmA : 0.),@"bpmB":@(o.hasBpmB && isfinite(o.bpmB) ? o.bpmB : 0.),
        @"tempoStep":@(SGDJTempoStep(o)),@"echoCapture":@(echoCapture),@"echoRoom":@(echoRoom),
        @"shortFillEnd":@(shortFill),@"shortFillPulse":@(shortFill ? pulse : 0.),@"gateHalfBeat":@(divided),@"cleanCapture":@(cleanCapture),
        @"gapInBoth":@(lyricGap),@"voiceRowsA":@(lines.count),@"voiceRowsB":@(incomingLines.count),
        @"energy":@(f.hasEnergy && isfinite(f.energy) ? f.energy : 0.),@"hasEnergy":@(f.hasEnergy),
        @"deliveryDelta":@(delivery ? deliveryB-deliveryA : 0.),@"hasDelivery":@(delivery),
        @"phrase":@(phrase),@"pivot":@(pivot),@"fillPivot":@(fillPivot),@"fillVoice":@(fillRisk),@"fillLead":@(lead),@"drop":@(drop),@"doubleDrop":@(both),@"hook":@(hook),
        @"voice":@(vocal),@"measuredVoice":@(measured && (vocal>=.2 || backing)),@"drums":@(isfinite(drums)?drums:0.),
        @"bass":@(isfinite(bass)?bass:0.),@"unsafe":@(f.tonal>=3 || f.clash>=2 || f.stretch>.06),
        @"section":hook ? @"Hook candidate" : drop ? @"Drop" : phrase ? @"Phrase" : entry<4 ? @"Intro" : @"Native cue"};
}
static SGDJFeatures SGDJFeaturesForChoice(SGStreamChoice *c, NSArray *outLines, NSArray *inLines, NSDictionary *mapB) {
    SGStreamOverlap *o=c.overlap;
    double drift=SGEstimatedBeatDrift(o), span=SGOverlapPlaybackSeconds(o);
    double end=-INFINITY, start=INFINITY;
    double rateA=o.beatmatched ? o.speedA : 1., rateB=o.beatmatched ? o.speedB : 1.;
    for (NSDictionary *line in outLines) {
        double t=([line[@"end"] doubleValue]-o.startA/1000.)/rateA;
        if (t>=0 && t<=span && (!o.echoLeadRelease || t<=o.echoLeadRelease+.075) &&
            [line[@"weight"] doubleValue]>.25) end=fmax(end,t);
    }
    for (NSDictionary *line in inLines) {
        double t=([line[@"start"] doubleValue]-o.startB/1000.)/rateB;
        if (t>=0 && t<=span+1 && [line[@"weight"] doubleValue]>.25) start=fmin(start,t);
    }
    // Layer an existing vocal phrase over a measured instrumental section
    // on B. The native mixer still owns the two source tracks.
    double from=.25*span, through=.65*span;
    BOOL overlay=NO;
    if (span>=10 && span<=35 && start>=through && c.vocalPenalty<1. &&
        SGDJBacking(mapB[@"vocalActivity"],o.startB/1000.+from*rateB,o.startB/1000.+through*rateB)) {
        for (NSDictionary *line in outLines) {
            double left=([line[@"start"] doubleValue]-o.startA/1000.)/rateA;
            double right=([line[@"end"] doubleValue]-o.startA/1000.)/rateA;
            if (fmin(through,right)-fmax(from,left)>=1.5 && [line[@"weight"] doubleValue]>=.5) {
                overlay=YES; break;
            }
        }
    }
    int eq=[c.variant[@"eqStyleID"] intValue];
    return (SGDJFeatures){span,drift,o.contrast.energyStep,c.vocalPenalty,c.tonalPenalty,
        fmax(fabs(rateA-1),fabs(rateB-1)),o.beatmatched && isfinite(drift) && drift<=.20,
        o.contrast.hasEnergy,(eq==1 || eq==4) && ([c.variant[@"effects"] unsignedIntValue]&SGAutoDJEffectEQ),
        ([c.variant[@"outgoingOnlyEffects"] unsignedIntValue]&SGAutoDJEffectEcho)!=0,
        isfinite(start) && isfinite(end) && start>=end && start-end<=.55,overlay};
}

// A computed menu often gives a single 2–5 s, unmetered outro even with
// compatible material on both sides. Work on one copy of each distinct cue
// (several dozen presets can share one), on the planner queue. Keep the same
// pair, preset bytes, source clock and, for grid mixes, native beat phase.
static BOOL SGInsidePhrase(NSArray *lines, double t) {
    const SGDJVoiceInterval *indexed=SGDJIntervals(lines);
    for (NSUInteger i=0,n=lines.count;i<n;i++) {
        SGDJVoiceInterval r=indexed ? indexed[i] : SGDJReadInterval(lines[i]);
        if (r.weight>=.4 && r.start<t-.035 && r.end>t+.035) return YES;
    }
    return NO;
}

// Some line-only providers extend the last few syllables all the way
// to the file end, even beyond the player's existing fade. Only accept
// that same native endpoint. This does not authorize trimming a word,
// advancing an earlier exit, or discarding a measured vocal interval.
static BOOL SGNativeSparseTail(NSArray *lines, double nativeEnd, double limit) {
    if (!isfinite(nativeEnd) || fabs(limit-nativeEnd)>.0005) return NO;
    BOOL terminal=NO;
    for (NSDictionary *r in lines) {
        double start=[r[@"start"] doubleValue], end=[r[@"end"] doubleValue];
        if (end<=limit-.05) continue;
        double density=[r[@"density"] doubleValue];
        if (terminal || [r[@"weight"] doubleValue]!=.5 || [r[@"prominence"] doubleValue]!=0. ||
            !(density>0. && density<.08 && end-start>=10. && limit-start>=8. &&
              end>=limit+.035 && end<=limit+2.5)) return NO;
        terminal=YES;
    }
    return terminal;
}

// On an explicit Vocal Handoff, bring just the instrumental lead-in of B
// forward. Keep the first sung pickup, a generous run-up and (when grid
// locked) whole incoming bars. A missing cue never authorizes a jump.
static double SGFirstPickup(NSArray *lines) {
    double first=INFINITY;
    for (NSDictionary *line in lines) {
        double t=[line[@"start"] doubleValue];
        if (t<0 || !isfinite(t) || [line[@"weight"] doubleValue]<=.25) continue;
        first=fmin(first,t);
    }
    return first;
}
// A marked verse after a long instrumental can still answer a late final
// line. A free-running handoff needs two sustained rows corroborating
// that pickup. An earlier tag, even a weak one, vetoes it.
static BOOL SGDelayedVocalIntro(NSArray *lines, double first) {
    if (!(first>36. && first<=45.)) return NO;
    double firstEnd=-INFINITY, nextStart=INFINITY;
    for (NSDictionary *r in lines) {
        double start=[r[@"start"] doubleValue], end=[r[@"end"] doubleValue];
        if (!isfinite(start) || !isfinite(end) || start<first || end<=start) return NO;
        if (!([r[@"weight"] doubleValue]>=.4) || end-start<.85) continue;
        if (start==first) firstEnd=fmax(firstEnd,end);
        else nextStart=fmin(nextStart,start);
    }
    return isfinite(firstEnd) && nextStart>=firstEnd-.035 && nextStart<first+9.;
}
static double SGRelayEntry(NSArray *outLines,double start,double rate,double span,
                           double first,double base,double bar,BOOL delayed,double *reward) {
    if (!isfinite(first) || first<.32*span || (first>36. && !delayed) || base>first) return base;
    double selected=base;
    for (NSDictionary *row in outLines) {
        if ([row[@"weight"] doubleValue]<=.25) continue;
        double end=[row[@"end"] doubleValue], t=(end-start)/rate;
        if (t<.34*span || t>(delayed ? .89 : .78)*span || end-[row[@"start"] doubleValue]<.16) continue;
        if (delayed && (span<23.99 || span-t<2.55 || [row[@"weight"] doubleValue]<.4 ||
            SGDJVoiceCost(outLines,end+.03*rate,start+span*rate)>.001 ||
            SGDJVoiceCost(outLines,end-1.*rate,end-.05*rate)<.32)) continue;
        if (SGDJVoiceCost(outLines,end+.03*rate,end+.55*rate)>.12) continue;
        double target=first-t-.18;
        double entry=bar>0 ? base+nearbyint((target-base)/bar)*bar : target;
        entry=fmax(base,entry);
        double gap=first-entry-t;
        if (gap<.03 || gap>.85 || entry>24. || first-entry<4.) continue;
        double bonus=5.-fabs(gap-.18)*3.-fabs(t/span-.5)*5.-.03*(entry-base);
        if (bonus>*reward) { *reward=bonus; selected=entry; }
    }
    return selected;
}
// Sparse, long groupings can date a consonant of the next line
// slightly late. Reserve less than one syllable there. Keep fast,
// closely timed flows intact.
static double SGDJLeadGuard(NSDictionary *line) {
    double density=[line[@"density"] doubleValue];
    if ([line[@"end"] doubleValue]-[line[@"start"] doubleValue]<2.8 ||
        !(density>=.32 && density<.47) || [line[@"weight"] doubleValue]>.55) return 0.;
    return fmin(.245,(.47-density)*1.82);
}

// With two continuous verses there may be no rest in either one. Match an
// outgoing line ending to an incoming line *start*, rather than choosing the
// least bad point in the middle of a word. Keep B's pickup and A's final
// sample. Only a free-running bridge may change its start to do this.
static SGStreamOverlap *SGVerseExchange(SGStreamOverlap *o, NSArray *aLines, NSArray *bLines,
                                        double limit, double incoming, double position, double heldPickup) {
    if (!o || !aLines.count || !bLines.count) return o;
    double span=SGOverlapPlaybackSeconds(o), rate=o.beatmatched ? o.speedA : 1.;
    if (span<14. || !isfinite(span) || !SGSpeed(rate)) return o;
    double a=o.startA*.001, b=o.startB*.001, best=INFINITY, exchange=0.;
    int extension=0, anticipation=0;
    double first=SGFirstPickup(bLines);
    for (NSDictionary *x in aLines) {
        double end=[x[@"end"] doubleValue], t=(end-a)/rate;
        double xDensity=[x[@"density"] doubleValue];
        if (!isfinite(t) || t<span*.25 || t>span*.65 || [x[@"weight"] doubleValue]<.4 ||
            xDensity<.18 || end-[x[@"start"] doubleValue]<.65 || SGInsidePhrase(aLines,end)) continue;
        BOOL breathing=!o.beatmatched && span>=18. && t>=span*.37 && xDensity>=.32 &&
            SGDJVoiceCost(aLines,end+.035,end+.25)<.035 &&
            SGDJVoiceCost(aLines,end+.48,end+1.35)>.42 &&
            SGDJVoiceCost(aLines,end-.85,end-.04)>.42;
        if (!breathing && SGDJVoiceCost(aLines,end+.04*rate,end+.65*rate)<.35) continue;
        for (NSDictionary *y in bLines) {
            double pickup=[y[@"start"] doubleValue], u=pickup-b, gap=u-t;
            double yDensity=[y[@"density"] doubleValue];
            double replyLength=[y[@"end"] doubleValue]-pickup;
            if (!isfinite(u) || [y[@"weight"] doubleValue]<.4 || replyLength<.65) continue;
            // An isolated one- or two-word hook can be the first answer
            // after a long instrumental. Do not encourage A to start one
            // more line just because that answer has low text density.
            BOOL shortHook=!o.beatmatched && fabs(pickup-first)<.035 && span>=18. &&
                u>=8. && u<=14. && gap>1.56 && gap<=fmin(4.5,span*.24) &&
                replyLength>=.85 && replyLength<=1.85 && yDensity>=.12 && yDensity<.32 &&
                end-[x[@"start"] doubleValue]<=5. && xDensity>=.18 &&
                SGDJVoiceCost(bLines,pickup+replyLength+.04,pickup+replyLength+3.)<.02 &&
                SGDJVoiceCost(aLines,end+.1,end+1.2)>.44;
            // After a partial pickup has been muted, both songs may go
            // straight into another verse. A line of sustained notes can
            // have fewer syllables than the previous one. Let the beat
            // bed start earlier, preserving B's clock and both line ends.
            // A long, sustained refrain can have few syllables while it
            // carries straight through the middle of the blend. Only
            // admit it when the next complete phrase is close and the
            // previous and following sides both have timed coverage.
            BOOL heldNote=xDensity>=.18 && end-[x[@"start"] doubleValue]>=5. &&
                gap<=1.1 && yDensity>=.30 && replyLength>=2. &&
                SGDJVoiceCost(aLines,end-2.4,end-.85)>.4;
            // Adjacent, sustained refrains often have sparse line timing.
            // Require continuous evidence around BOTH boundaries before
            // extending the accompaniment to meet the next whole line.
            BOOL sustained=heldPickup<=0. && xDensity>=.18 && yDensity>=.17 &&
                end-[x[@"start"] doubleValue]>=4.3 && replyLength>=4.3 &&
                t>=span*.4 && u<=span*.69 && SGDJVoiceCost(aLines,end-2.4,end-.85)>.4 &&
                SGDJVoiceCost(bLines,pickup+.85,pickup+2.4)>.4;
            BOOL heldAnswer=!o.beatmatched && span>=18. &&
                gap>=.14 && gap<=fmin(3.,span*.16) && t>=span*.35 &&
                u-heldPickup>=6. && (sustained || (heldPickup>0. && replyLength>=1.65 &&
                (xDensity>=.32 || heldNote) && yDensity>=.22)) &&
                SGDJVoiceCost(aLines,end-.82,end-.045)>.40 &&
                SGDJVoiceCost(aLines,end+.045,end+.82)>.40 &&
                SGDJVoiceCost(bLines,pickup-.85,pickup-.045)>.37 &&
                SGDJVoiceCost(bLines,pickup+.045,pickup+.85)>.37;
            if (!shortHook && !heldAnswer && (xDensity<.30 || yDensity<(gap<-.025 ? .30 : .32))) continue;
            // On a free-running pair, a clear first answer may be a bar
            // later than the previous complete line. Bring its intro in
            // earlier rather than covering the next line with the answer.
            BOOL runIn=!o.beatmatched && fabs(pickup-first)<.04 && span>=16. &&
                gap>1.56 && gap<=fmin(4.5,span*.24) && [y[@"end"] doubleValue]-pickup>=.9 &&
                SGDJVoiceCost(bLines,pickup+.04,pickup+1.)>.40 &&
                SGDJVoiceCost(aLines,end-.85,end-.04)>.4;
            // A short, isolated first response can finish before the
            // preceding line does. Land it just after that line instead.
            // Do not move an ongoing verse, a later word or a grid.
            BOOL firstReply=!o.beatmatched && gap<-.025 && gap>=-2.1 && t>=span*.34 &&
                fabs(pickup-first)<.035 && replyLength>=.85 && replyLength<=1.85 &&
                SGDJVoiceCost(bLines,pickup+replyLength+.04,pickup+replyLength+1.05)<.06 &&
                SGDJVoiceCost(bLines,pickup+.055,pickup+replyLength-.05)>.4 &&
                SGDJVoiceCost(aLines,end-.84,end-.04)>.4;
            // A singer taking a breath is a useful exit. A fast reply
            // may be just past the regular 1.56 s window. Only extend
            // when both adjacent incoming lines are positively timed.
            BOOL afterBreath=breathing && gap>=.06 && gap<=2.35 && yDensity>=.32 &&
                SGDJVoiceCost(bLines,pickup-.85,pickup-.04)>.4 &&
                SGDJVoiceCost(bLines,pickup+.04,pickup+.85)>.4;
            if (!afterBreath && !runIn && !firstReply && !heldAnswer &&
                (t<span*.32 || [x[@"density"] doubleValue]<.32 || gap>1.56)) continue;
            // A small negative gap is a real collision in two dense verses.
            // Start the blend slightly later, keeping all of B and A's end.
            // Keep a minimum of twenty seconds and never move a locked beat.
            BOOL late=gap<-.025;
            if (late && (o.beatmatched || span+gap-.05<20. ||
                (!firstReply && (gap<-.38 || SGDJVoiceCost(bLines,pickup-.85,pickup-.04)<.35 ||
                SGDJVoiceCost(bLines,pickup+.04,pickup+.85)<.40 ||
                SGDJVoiceCost(aLines,end-.85,end-.04)<.40)))) continue;
            int extra=(gap>.14 || late) ? (int)llround((gap-.05)*1000.) : 0;
            if (extra && (o.beatmatched || a-extra*.001<position+2.1)) continue;
            double duration=span+extra*.001, at=.5*(t+extra*.001+u);
            if (duration>31.99 || b+duration>incoming-2. || at<duration*.40 || at>duration*.65 ||
                SGInsidePhrase(bLines,pickup)) continue;
            double cost=fabs(at-.52*duration)+.6*fabs(extra*.001);
            if (cost<best) {
                best=cost; exchange=at; extension=extra; anticipation=0;
                // Let B's first consonant cover the pickup of the next
                // A line. Move only an unmetered, freely timed run-in,
                // keeping A's final sample and all of B's introduction.
                double guard=SGDJLeadGuard(x);
                if (!o.beatmatched && !firstReply && guard>.12 && fabs(u-(SGFirstPickup(bLines)-b))<.04 &&
                    a-extra*.001-guard>=position+2.1 && at>=(duration+guard)*.40 &&
                    duration+guard<=31.99 && b+duration+guard<=incoming-2. &&
                    SGDJVoiceCost(aLines,end+.04,end+1.1)>.42 &&
                    SGDJVoiceCost(bLines,pickup+.04,pickup+1.1)>.42)
                    anticipation=(int)llround(guard*1000.);
            }
        }
    }
    extension+=anticipation;
    if (extension) {
        SGStreamOverlap *longer=SGVocalRetime(o,o.startA-extension,o.startB,o.duration+extension,0,NO);
        if (!longer || !SGOverlapUsable(longer,o.outURI,o.inURI,limit,incoming,position,NO,YES)) return o;
        o=longer;
    }
    o.verseExchange=exchange;
    o.verseAnticipation=anticipation*.001;
    return o;
}

// A sequence of brief tags can be timed like complete lines. Keep that
// backing audible before the sustained entrance. Density is a hint about
// delivery only, never a measurement of amplitude or proof of silence.
static double SGDJSparseIntro(NSArray *lines,double b,double span) {
    if (span<18. || lines.count<5) return 0.;
    unsigned tags=0;
    for (NSDictionary *row in lines) {
        double start=[row[@"start"] doubleValue],len=[row[@"end"] doubleValue]-start;
        double t=start-b,density=[row[@"density"] doubleValue];
        if (t<-.08 || [row[@"weight"] doubleValue]<=.25) continue;
        if (t>span*.68 || !(density>0.) || len<.15 || [row[@"prominence"] doubleValue]>.4) break;
        if (t<3.5 && !tags && density>.34) break;
        if (density<=.34 && len<=4.) { ++tags; continue; }
        if (tags>=3 && t>=fmax(span*.32,6.) && density>=.44 && len>=1.25 &&
            SGDJDelivery(lines,b,start-.02)<=.32 && SGDJDelivery(lines,start,start+5.5)>=.43)
            return t;
        break;
    }
    return 0.;
}

// A sustained entrance is different from a single pickup or producer tag.
// With only B timed, allow an earlier bed but never declare A instrumental.
static BOOL SGDJStartsWithLead(NSArray *voices, double cue) {
    double first=SGFirstPickup(voices)-cue;
    if (!isfinite(first) || first<0. || first>3.5) return NO;
    for (NSDictionary *row in voices) {
        double start=[row[@"start"] doubleValue];
        if (start<cue || start>cue+3.5 || [row[@"weight"] doubleValue]<.4 ||
            [row[@"density"] doubleValue]<.36 || [row[@"end"] doubleValue]-start<1.45) continue;
        if (SGDJVoiceCost(voices,start+.06,start+4.65)>.44) return YES;
    }
    return NO;
}

// When a prepared recommendation lands inside an uninterrupted verse,
// rewinding to zero can advance the *following* transition by that entire
// distance. A short, explicitly silent incoming lead-in keeps that source
// clock. Only allow it if the next complete line can be identified. A
// pickup after an intro or rest is never expendable.
static double SGPreparedPickupDelay(NSArray *lines, double prepared) {
    if (prepared<9. || prepared>35. || lines.count<5 || SGFirstPickup(lines)>.95 ||
        !SGInsidePhrase(lines,prepared)) return 0.;
    double end=0.,cursor=0.;
    unsigned complete=0;
    for (NSDictionary *r in lines) {
        if ([r[@"weight"] doubleValue]<.4) continue;
        double x=[r[@"start"] doubleValue], y=[r[@"end"] doubleValue];
        if (!isfinite(x) || !isfinite(y) || x<0. || y<=x || x>cursor+.95) return 0.;
        if (x>prepared+.035) break;
        if (y<=prepared && y-x>=.65) ++complete;
        if (x<prepared-.035 && y>prepared+.035) end=fmax(end,y);
        cursor=fmax(cursor,y);
    }
    double wait=end-prepared;
    if (complete<3 || wait<.15 || wait>3.35 || SGInsidePhrase(lines,end)) return 0.;
    for (NSDictionary *r in lines) {
        double x=[r[@"start"] doubleValue];
        if (x>=end-.025 && x<=end+.48 && [r[@"end"] doubleValue]-x>=.85 &&
            [r[@"density"] doubleValue]>=.18 && [r[@"weight"] doubleValue]>=.4 &&
            !SGInsidePhrase(lines,x)) return wait;
    }
    return 0.;
}

// On an established beat grid the decks must not move to align
// words. Two dense singers can still hand off their lead bands at
// separate adjoining line boundaries, up to a beat apart.
static double SGGridLeadReply(NSArray *aLines,NSArray *bLines,double a,double b,
                              double rate,double span,double beat,double *outgoing) {
    if (!(beat>0. && span>=16.) || !aLines.count || !bLines.count) return 0.;
    double gridAnswer=0.,verse=0.;
    double loss=INFINITY;
    for (NSDictionary *x in aLines) {
        double end=[x[@"end"] doubleValue], t=(end-a)/rate;
        if (!(t>=span*.34 && t<=span*.68 && [x[@"density"] doubleValue]>=.30 &&
              [x[@"weight"] doubleValue]>=.4 && end-[x[@"start"] doubleValue]>=.7) ||
            SGInsidePhrase(aLines,end) || SGDJVoiceCost(aLines,end+.04*rate,end+1.1*rate)<.42) continue;
        for (NSDictionary *y in bLines) {
            double pickup=[y[@"start"] doubleValue], u=pickup-b, gap=u-t;
            // On a locked grid, a held answer can begin a few frames
            // before the previous sustained line ends. Do not move either
            // deck or open the new lead over the preceding word.
            BOOL joined=gap<.03 && gap>=-.105 && [y[@"density"] doubleValue]>=.22 &&
                [y[@"end"] doubleValue]-pickup>=2. &&
                SGDJVoiceCost(aLines,end-.75*rate,end-.045*rate)>.40;
            if (!(u<=span*.70 && (joined || (gap>=.03 && gap<=fmin(.58,beat*1.12) &&
                  [y[@"density"] doubleValue]>=.30)) && [y[@"weight"] doubleValue]>=.4 &&
                  [y[@"end"] doubleValue]-pickup>=.7) || SGInsidePhrase(bLines,pickup) ||
                SGDJVoiceCost(bLines,pickup+.05,pickup+1.)<.42 ||
                SGDJVoiceCost(bLines,pickup-1.,pickup-.06)<.3) continue;
            double cost=fabs(.5*(t+u)-span*.5)+1.25*fabs(gap);
            if (cost<loss) { loss=cost; verse=t; gridAnswer=u; }
        }
    }
    if (gridAnswer && outgoing) *outgoing=verse;
    return gridAnswer;
}

static SGStreamOverlap *SGPhraseWindow(SGStreamOverlap *o, double limit, double incoming, double position,
    NSDictionary *profile, NSDictionary *mapA, NSDictionary *mapB, NSArray *voicesA, NSArray *voicesB,
    int preparedBms) {
    if (!o || !isfinite(limit) || !isfinite(incoming) || limit<35 || incoming<35 || limit>43200 ||
        incoming>43200 || o.duration<1000 || o.duration>45000 || o.startA<0 || o.startB<0 ||
        o.startA/1000.>limit+45. || o.startB/1000.>=incoming ||
        !SGSpeed(o.speedA) || o.speedB!=1. ||
        (o.hasItemA && fabs(o.itemSpeedA-1.)>.001) || (o.hasItemB && fabs(o.itemSpeedB-1.)>.001)) return nil;
    BOOL grid=o.beatmatched;
    // On a half/double-time grid the native player can keep A at its
    // original rate while B follows the projected clock. Over eight bars
    // that can miss a whole beat. When that drift reaches one beat,
    // use A's own pulse for fills, and a source-rate blend for both decks.
    BOOL octaveDrift=grid && fabs(o.speedA-1.)*32.>=1. && SGDJAlternateMeter(o)>0.;
    if (grid && (octaveDrift || fabs(o.speedA-1.)>.035 ||
        (o.hasBpmA && o.hasBpmB && !SGDJMixBeat(o)))) {
        o=SGVocalRetime(o,o.startA,0,o.duration,0,YES);
        if (!o || o.beatmatched || o.speedA!=1. || o.speedB!=1.) return nil;
        grid=NO;
    }
    if (!grid && o.speedA!=1.) return nil;
    if (grid && (o.bars<2 || o.bars>64 || (o.bars!=2 && o.bars%4) || !SGDJMixBeat(o))) return nil;
    double bar=grid ? o.duration/(1000.*o.bars) : 0.;
    BOOL alternate=grid && SGDJAlternateMeter(o)>0.;
    if (grid && (!(bar>=.95 && bar<=5.5) ||
        (o.hasBpmA && fabs(bar*o.bpmA/240.-1.)>.035 && !alternate))) return nil;
    double rate=grid ? o.speedA : 1.;
    NSString *style=profile[@"style"];
    BOOL longRequest=[style isEqual:@"Long Blend"] || [style isEqual:@"Extended Mashup"];
    BOOL vocal=[style isEqual:@"Vocal Handoff"];
    // A queued pair may already be playing its prepared intro when the
    // picker opens. Prepare the natural answer up front if the intro
    // outlasts an entire blend. Keep ordinary automatic windows unchanged.
    BOOL considerIntro=!grid && [style isEqual:@"Automatic"] && voicesA.count>=2;
    double firstPickup=(vocal || considerIntro) ? SGFirstPickup(voicesB) : INFINITY;
    BOOL delayed=!grid && (vocal || considerIntro) && SGDelayedVocalIntro(voicesB,firstPickup);
    BOOL compatible=grid && SGDJMixBeat(o)>0;
    // Treat half-time as a possible pulse relation, never as proof of a
    // downbeat. No pitch change on an unmetered transition.
    double step=SGDJTempoStep(o);
    double ratio=exp2(step);
    double desired=longRequest ? 27. : compatible ? 26. : vocal ? (isfinite(firstPickup) ? 18. : 24.) :
        fabs(ratio-1.)>.15 ? 20. : 22.;
    // Leave enough accompaniment on both sides of a short opening
    // response. The normal relay search may still shorten the window.
    if (vocal && !grid && firstPickup>=7.5 && firstPickup<=14.5 && voicesA.count) {
        for (NSDictionary *line in voicesB) {
            double stop=[line[@"end"] doubleValue];
            if (fabs([line[@"start"] doubleValue]-firstPickup)<.035 &&
                [line[@"weight"] doubleValue]>=.4 && stop-firstPickup>=.85 &&
                stop-firstPickup<=1.85 && SGDJVoiceCost(voicesB,stop+.04,stop+1.05)<.06) {
                desired=24.; break;
            }
        }
    }
    // Start under the preceding phrase rather than waiting for a possibly
    // very quiet outro. Leave large tempo changes and grid anchors alone.
    if (!grid && !vocal && !voicesA.count && fabs(ratio-1.)<=.15 &&
        (SGDJStartsWithLead(voicesB,o.startB/1000.) ||
         SGDJSparseIntro(voicesB,o.startB/1000.,27.)>0.)) desired=27.;
    double observed=[profile[@"seconds"] doubleValue];
    if (!longRequest && compatible && observed>20 && observed<=32) desired=.7*desired+.3*observed;
    double best=-INFINITY;
    SGStreamOverlap *result=nil;
    BOOL hasRelay=NO;
    // Preserve the incoming pickup. A measured lyric starting before a
    // suggested cue can move that cue *back*, never into the middle of a word.
    double entry=o.startB/1000.;
    if (!grid && SGInsidePhrase(voicesB,entry)) entry=0.;
    if (grid && SGInsidePhrase(voicesB,entry)) {
        double inBar=bar/rate;
        for (unsigned j=0;j<8 && entry>=inBar && SGInsidePhrase(voicesB,entry);++j) entry-=inBar;
    }
    BOOL blockedPickup=SGInsidePhrase(voicesB,entry);
    if (blockedPickup && !grid) return nil;
    // A preset that only contained a short crossfade may skip an intro.
    // In a full-length blend consider putting that intro back, especially
    // when arriving from a dance track or when both verses start early.
    // Never invent a new grid anchor or move the entry later into a line.
    double entries[]={entry,0.,0.,0.,0.};
    unsigned entryCount=blockedPickup ? 0 : (!grid && entry>.5 && (voicesB.count || fabs(step)>.12)) ? 2 : 1;
    if (grid && entryCount && voicesA.count && voicesB.count && entry>.5 &&
        SGDJVoiceCost(voicesB,entry,entry+16.)>.08) {
        // A short preset may have jumped straight to B's verse. Walk
        // back by full four-bar phrases to try a cleaner instrumental
        // bed without moving the downbeat or cutting into a sung line.
        for (int back=4;back<=8;back+=4) {
            double earlier=entry-back*bar/rate;
            if (earlier<-.0005) break;
            earlier=fmax(0.,earlier);
            if (!SGInsidePhrase(voicesB,earlier)) entries[entryCount++]=earlier;
        }
    }
    // The native recommendation may already have a playback window for
    // B. Moving its entrance can also advance the end of B on the *next*
    // transition. Keep that entrance among the candidates when it is
    // musically compatible. Never jump over a known vocal or change phase.
    double prepared=preparedBms*.001;
    BOOL hasPrepared=preparedBms>=0 && prepared<=35. && prepared+12.<=incoming-2.;
    if (hasPrepared && !blockedPickup && !SGInsidePhrase(voicesB,prepared) &&
        (prepared<=entry || (voicesB.count && SGDJVoiceCost(voicesB,entry,prepared)==0.)) &&
        (!grid || fabs(remainder(prepared-entry,bar/rate))<=.035)) {
        BOOL duplicate=NO;
        for (unsigned j=0;j<entryCount;j++) if (fabs(entries[j]-prepared)<.003) duplicate=YES;
        if (!duplicate && entryCount<sizeof(entries)/sizeof(*entries)) entries[entryCount++]=prepared;
    }
    // Prefer the native clock only if it has bar parity and leaves a
    // proper blend after the protected fragment. A missing timestamp or
    // a single silent tag cannot authorize this path.
    double hold=hasPrepared && !vocal && voicesA.count &&
        (!grid || fabs(remainder(prepared-entry,bar/rate))<=.035) ?
        SGPreparedPickupDelay(voicesB,prepared) : 0.;
    unsigned heldIndex=entryCount;
    if (hold>0. && entryCount<sizeof(entries)/sizeof(*entries)) entries[entryCount++]=prepared;
    BOOL nativeTail=!grid && hasPrepared && voicesB.count &&
        SGNativeSparseTail(voicesA,(o.startA+o.duration)*.001,limit);
    // A multiple of four bars preserves the musical phase. On a tempo
    // change, use a shorter two-source bridge and leave both decks at 1x.
    for (unsigned candidate=0;candidate<entryCount;candidate++) {
      entry=entries[candidate];
      for (int n=0;n<6;n++) {
        int bars=grid ? 4*(n+1) : 0;
        double span=grid ? bar*bars/rate : (double[]){desired,24.,20.,16.,14.,12.}[n];
        if (span<11.95 || span>32. || (longRequest && span<19.999) ||
            entry+span>incoming-2. || span*rate>31.99) continue;
        if (candidate==heldIndex && span-hold<(longRequest ? 20. : 18.)) continue;
        double length=span*rate;
        double latest=limit-fmax(span,length)-(nativeTail ? 0. : .002);
        if (latest<position+2.1) continue;
        double first=grid ? o.startA/1000.+floor((latest-o.startA/1000.)/bar)*bar : latest;
        double end=first+length;
        // Try the nearest clean exit and one earlier phrase boundary. Never
        // force a 20 s blend by discarding a whole final chorus.
        for (unsigned attempt=0; attempt<3; attempt++) {
            double a=first;
            if (attempt && grid) a-=attempt*bar;
            if (attempt && !grid) {
                double exit=-1;
                for (NSDictionary *r in voicesA) {
                    // Adjacent lines can share a boundary. Do not advance
                    // into the next syllable just to leave room for a tail.
                    double e=[r[@"end"] doubleValue]+.005;
                    if (e<end-.04 && e>end-5.5 && e>exit) exit=e;
                }
                if (exit<0) break;
                a=exit-length;
                end=exit;
            }
            if (a<position+2.05 || a<0 || limit-(a+length)>6. ||
                (SGInsidePhrase(voicesA,a+length) && !(nativeTail && !attempt))) continue;
            double reward=0.;
            double cue=(vocal || delayed) ? SGRelayEntry(voicesA,a,rate,span,firstPickup,entry,bar/rate,delayed,&reward) : entry;
            if (cue+span>incoming-2. || (cue!=entry && SGInsidePhrase(voicesB,cue))) {
                cue=entry;
                reward=0.;
            }
            SGStreamOverlap *q=SGVocalRetime(o,(int32_t)llround(a*1000.),(int32_t)llround(cue*1000.),
                (int32_t)llround(length*1000.),bars,NO);
            if (!q || (grid && !SGDJMixBeat(q)) || (alternate && !SGDJAlternateMeter(q)) ||
                !SGOverlapUsable(q,o.outURI,o.inURI,limit,incoming,position,NO,YES) ||
                q.startA/1000.+SGOverlapPlaybackSeconds(q)>limit+.0005) continue;
            q.delayedRelay=delayed && reward>0.;
            SGDeckContrast contrast=SGMeasureContrast(q,mapA,mapB);
            double clash=SGVocalPhrasePenalty(q,voicesA,voicesB);
            double middle=a+.5*length, incomingMiddle=cue+.5*span;
            double x=SGDJVoiceCost(voicesA,middle-1.2,middle+1.2);
            double y=SGDJVoiceCost(voicesB,incomingMiddle-1.2,incomingMiddle+1.2);
            // Compare a proven late answer on par with the preloaded intro.
            // Ordinary gaps keep their original continuity preference.
            if (delayed && reward>0. && hasPrepared && fabs(cue-prepared)>=.003) reward+=3.4;
            double target=delayed && reward>0. ? 24. : desired;
            if (!longRequest && contrast.hasEnergy && fabs(contrast.energyStep)>.32)
                target=contrast.energyStep<0 ? 18. : 20.;
            // The voice with a fast delivery or a strong measured lead
            // needs more room. Sample both sides of the crossover as well
            // as the midpoint to catch a pickup on the following line.
            double collision=0.;
            if (voicesA.count && voicesB.count) for (int i=2;i<=8;i++) {
                double u=a+.1*i*length,v=cue+.1*i*span;
                double va=SGDJVoiceCost(voicesA,u-.6,u+.6);
                double vb=SGDJVoiceCost(voicesB,v-.6,v+.6);
                collision+=fmin(va,vb)*(1.+.45*fabs(va-vb));
            }
            double intro=candidate ? (grid ? -.35*candidate : step<-.14 ? 1.55 : step>.14 ? .95 : -.18) : 0.;
            // A prepared pickup is a continuity preference, never a
            // substitute for the word boundaries and tempo checks above.
            if (hasPrepared && fabs(cue-prepared)<.003) {
                intro=fmax(0.,intro);
                // Do not pay for a more precise clock by introducing a
                // simultaneous lead at the end of an otherwise clean verse.
                double tail=0.;
                if (voicesA.count && voicesB.count)
                    for (double u=span*.65;u<span;u+=.5)
                        tail+=fmin(SGDJVoiceCost(voicesA,a+u*rate,a+(u+.5)*rate),
                                   SGDJVoiceCost(voicesB,cue+u,cue+u+.5))*.5;
                intro+=fmax(0.,3.4-4.*tail);
                // Keeping both clocks aligned matters most after a long
                // unbroken opening. It cannot override a lost A ending.
                if (candidate==heldIndex) intro+=fmin(5.,.31*prepared)-.32*hold;
            }
            // A prepared grid can have two continuous verses. Counting
            // all of both lead lines at full level would always lose to
            // an earlier intro, even if that intro moves B's clock and
            // lands its first word inside A's next line. Discount only
            // the lead conflict that the envelope can actually separate.
            double voiceScale=1.;
            if (hasPrepared && grid && !vocal && span>=18. && span<=30. &&
                fabs(cue-prepared)<.003 && candidate!=heldIndex && x>.40 && y>.40 &&
                SGFirstPickup(voicesB)-cue>=4. && SGFirstPickup(voicesB)-cue<span*.38 &&
                !SGInsidePhrase(voicesB,cue)) {
                double release=0.;
                double answer=SGGridLeadReply(voicesA,voicesB,q.startA*.001,q.startB*.001,
                                              rate,SGOverlapPlaybackSeconds(q),SGDJMixBeat(q),&release);
                if (answer && answer-release>=.03 && answer-release<=.34 && fabs(release-.5*span)<span*.09 &&
                    SGDJVoiceCost(voicesA,a+(release-.85)*rate,a+(release-.04)*rate)>.4 &&
                    SGDJVoiceCost(voicesB,cue+release+.12,cue+release+1.38)>.42) {
                    voiceScale=.25;
                    q.requiresGridReply=YES;
                    intro=fmax(intro,1.4);
                }
            }
            double floorSpan=vocal ? 18. : 20.;
            double shortfall=position+floorSpan+3.<limit ? (vocal ? 1.45 : 1.)*fmax(0.,floorSpan-span) : 0.;
            double voiceLoss=6.*clash/span+(vocal ? 9. : 4.)*fmin(x,y)+1.55*collision;
            double score=-.68*fabs(target-span)-1.15*(limit-a-length)-voiceScale*voiceLoss-
                contrast.tonal-contrast.loudness-contrast.pace+intro-shortfall+reward;
            if (!isfinite(score) || score<=best) continue;
            best=score;
            result=q;
            hasRelay=reward>0.;
        }
      }
    }
    // A continuous verse can leave no phrase ending on a bar line before
    // the player retires A. Keep its word boundary at source rate instead
    // of falling back to a tiny cut. Never carry grid or speed flags over.
    if (!result && grid && (voicesA.count || blockedPickup) && limit-position>14.) {
        SGStreamOverlap *bridge=SGVocalRetime(o,o.startA,o.startB,o.duration,0,YES);
        if (bridge && !bridge.beatmatched && bridge.speedA==1. && bridge.speedB==1.)
            return SGPhraseWindow(bridge,limit,incoming,position,profile,mapA,mapB,voicesA,voicesB,preparedBms);
    }
    // With no timed text for A, a fixed 24-second window can land the
    // first full line after a run of tags halfway through a rap bar.
    // Prefer A's measured boundaries. With only a tempo estimate, try
    // the nearest four-pulse cadence, never claiming a verified grid.
    // Keep both clocks, the pickup itself and the end of A unchanged.
    if (result && !grid && !voicesA.count && !vocal && !hasRelay && result.duration>=20000) {
        double b=result.startB*.001, span=result.duration*.001;
        double pickup=SGDJSparseIntro(voicesB,b,span);
        double pulse=SGDJSourcePulse(result);
        if (pickup && pulse>0.) {
            double at=result.startA*.001+pickup, delta=INFINITY;
            for (NSString *key in @[@"phraseStarts",@"barStarts"]) {
                for (NSNumber *marker in mapA[key]) {
                    double d=marker.doubleValue-at;
                    if (isfinite(d) && fabs(d)<fabs(delta)) delta=d;
                }
                if (fabs(delta)<=2.*pulse) break;
            }
            if (!isfinite(delta) && result.hasBpmB && fabs(SGDJTempoStep(result))<.12)
                delta=nearbyint(at/(4.*pulse))*(4.*pulse)-at;
            if (fabs(delta)>.06 && fabs(delta)<=fmin(1.5,2.*pulse)) {
                int offset=(int)llround(delta*1000.);
                double proposed=(result.duration-offset)*.001;
                if (proposed>=20. && proposed<=31.99 && b+proposed<=incoming-2. &&
                    (result.startA+offset)*.001>=position+2.10 &&
                    SGDJSparseIntro(voicesB,b,proposed)==pickup) {
                    SGStreamOverlap *adjusted=SGVocalRetime(result,result.startA+offset,result.startB,
                        result.duration-offset,0,NO);
                    if (adjusted && SGOverlapUsable(adjusted,o.outURI,o.inURI,limit,incoming,position,NO,YES)) result=adjusted;
                }
            }
        }
    }
    if (!hasRelay) result=SGVerseExchange(result,voicesA,voicesB,limit,incoming,position,
        (result && result.startB==preparedBms) ? hold : 0.);
    if (hold>0. && result && result.startB==preparedBms) {
        if (SGOverlapPlaybackSeconds(result)-hold<(longRequest ? 20. : 18.)) return nil;
        result.preparedPickupDelay=hold;
    }
    return result;
}

static NSData *SGShapeCurve(const double *,const double *,NSUInteger);
static NSData *SGDJLeadCurve(const double *t,const double *v);
static NSData *SGDJSegments(const double *t,const double *v,const int *edge,int count);

// A point at zero on a single smoothed curve does not guarantee silence.
// Use two intervals sharing the same value at the seam. Rebase only the
// rising part so the original crossover and the rest of the mix stay put.
static NSData *SGHeldGainCurve(const double *times,const double *levels,NSUInteger count,
                               double until,double center) {
    if (!(until>0. && until<center && center<1.) || count<3 || count>9) return nil;
    NSMutableData *curves=[NSMutableData data];
    for (int pass=0; pass<2; ++pass) {
        NSMutableData *segment=[NSMutableData data];
        double previous=-1.;
        for (NSUInteger j=0;j<(pass ? count : 2);++j) {
            double t=times[j];
            double absolute=t<center ? until+t*(center-until)/center : t;
            double local=pass ? (absolute-until)/(1.-until) : (double)j;
            if (!(local>previous && local>=0. && local<=1.)) return nil;
            NSMutableData *point=[NSMutableData data];
            SGPutDouble(point,1,local);
            SGPutDouble(point,2,levels[pass ? j : 0]);
            SGPutMessage(segment,1,point);
            previous=local;
        }
        SGPutDouble(segment,2,pass ? until : 0.);
        SGPutDouble(segment,3,pass ? 1. : until);
        SGPutMessage(curves,1,segment);
    }
    return curves;
}

// Use the intersection of the actual line intervals. Two singers answering
// on adjacent beats can occupy the same analysis window without overlapping.
static double SGEdgeClash(NSArray *aLines,NSArray *bLines,double a,double b,double rate,double span) {
    double strongest=0.;
    for (NSDictionary *x in aLines) {
        double from=fmax(0.,([x[@"start"] doubleValue]-a)/rate);
        double to=fmin(span,([x[@"end"] doubleValue]-a)/rate);
        if (to-from<.15) continue;
        for (NSDictionary *y in bLines) {
            double begin=fmax(from,[y[@"start"] doubleValue]-b);
            double end=fmin(to,[y[@"end"] doubleValue]-b);
            if (end-begin<.15) continue;
            double outgoing=SGDJLineVoiceWeight(x,a+begin*rate,a+end*rate);
            double incoming=SGDJLineVoiceWeight(y,b+begin,b+end);
            strongest=fmax(strongest,fmin(outgoing,incoming)*fmin(1.,(end-begin)/.80));
        }
    }
    return strongest;
}

// Look for a *second* outgoing line, not an arbitrary time before solo.
// A delay can repeat a line ending over a measured breath and B's answer.
// A reverb can bridge a short last tag to a later, well-timed B entrance.
// Never infer either from one line, missing lyrics, a beat grid or a hold.
static NSString *SGDJTailCue(SGStreamOverlap *o,NSArray *out,NSArray *in,double *release) {
    double span=SGOverlapPlaybackSeconds(o), pulse=SGDJSourcePulse(o);
    if (!(span>=16. && span<=32.01 && pulse>=.30 && pulse<=.94) || o.beatmatched ||
        o.preparedPickupDelay || o.delayedRelay || out.count<2 || in.count<2) return nil;
    // Ambiguous or reversed lyric intervals cannot establish a boundary.
    for (NSArray *side in @[out,in]) {
        double previous=0.;
        for (NSDictionary *row in side) {
            double start=[row[@"start"] doubleValue], stop=[row[@"end"] doubleValue];
            if (!row[@"start"] || !(start>=previous && isfinite(stop) && stop>start)) return nil;
            previous=stop;
        }
    }
    double a=o.startA*.001,b=o.startB*.001;
    double first=SGFirstPickup(in)-b;
    BOOL late=first>=.58*span && first<=.80*span;
    double capture=late ? 0. : SGDJEchoCapture(out,in,a,b,1.,1.,span,pulse,o.echoLeadRelease);
    if (!late && !(capture>0. && first>0. && first<capture)) return nil;
    for (NSUInteger i=1;i<out.count;++i) {
        NSDictionary *left=out[i-1], *right=out[i];
        double end=[left[@"end"] doubleValue], next=[right[@"start"] doubleValue];
        double t=end-a, gap=next-end, last=[right[@"end"] doubleValue];
        if (!(t>=(late ? .34*span : span/3.) && t<=.69*span && [left[@"weight"] doubleValue]>=.4 &&
            [right[@"weight"] doubleValue]>=.4 && end-[left[@"start"] doubleValue]>=1.2 &&
            last-next>=.85 && gap>=0. && !SGInsidePhrase(out,end) && !SGInsidePhrase(out,next))) continue;
        if (late) {
            if (gap>.30 || last-next>2.15 || first-(last-a)<.08 || first-(last-a)>.60 ||
                SGDJVoiceCost(out,last+.02,a+span)>.01 || SGDJVoiceCost(in,b,b+first-.02)>.01) continue;
        } else if (fabs(t-capture-.675*pulse)>.005 || gap<.18 || gap>.78 ||
                   SGDJVoiceCost(out,end+.02,next-.02)>.01) continue;
        for (NSUInteger j=1;j<in.count;++j) {
            NSDictionary *one=in[j-1], *two=in[j];
            double begin=[one[@"start"] doubleValue]-b, stop=[one[@"end"] doubleValue]-b;
            double answer=[two[@"start"] doubleValue]-b;
            if (!([one[@"weight"] doubleValue]>=.4 && [two[@"weight"] doubleValue]>=.4 &&
                stop-begin>=.8 && answer>=stop && answer-stop<=.45 &&
                [two[@"end"] doubleValue]-b-answer>=.8 && answer<span-.4)) continue;
            if (late ? fabs(begin-first)>.01 : (fabs(stop-t)>.16 || fabs(answer-t)>.22)) continue;
            *release=t;
            return late ? @"Reverb Out" : @"Echo Out";
        }
    }
    return nil;
}

// A different preparation deadline may put the next verse of A over
// the first words of B. Give a sustained note a little more lead-in
// when its release can land exactly on the first answer. Keep the end
// of A, the start of B and both clocks. Recheck the actual echo tap.
static SGStreamOverlap *SGDJEchoLead(SGStreamOverlap *o,NSArray *out,NSArray *in,
                                     double limit,double incoming,double position) {
    if (o.beatmatched || o.delayedRelay || o.preparedPickupDelay || o.verseExchange ||
        o.requiresGridReply || o.postVocalTail || o.startB || o.speedA!=1. || o.speedB!=1. ||
        o.duration<20000 || o.duration>26000 || out.count<3 || in.count<3) return o;
    double a=o.startA*.001, first=SGFirstPickup(in), span=o.duration*.001;
    if (!(first>=5. && first<=10.)) return o;
    SGDJVoiceInterval call=SGDJReadInterval(in[0]), answer=SGDJReadInterval(in[1]);
    if (!(fabs(first-call.start)<.01 && call.end-first>=.8 && call.end-first<=2.8 &&
        answer.start>=call.end && answer.start-call.end<=.16 && answer.end-answer.start>=.85 &&
        call.weight>=.4 && answer.weight>=.4)) return o;
    for (NSUInteger i=1;i<out.count;i++) {
        SGDJVoiceInterval note=SGDJReadInterval(out[i-1]), next=SGDJReadInterval(out[i]);
        double t=note.end-a, more=call.end-t;
        if (!(note.weight>=.4 && next.weight>=.4 && note.end-note.start>=3. &&
              note.end-note.start<=8. && t>=span*.17 && t<=span*.40 &&
              next.start-note.end>=.18 && next.start-note.end<=.78 && next.end-next.start>=.85 &&
              more>=.25 && more<=4. && a-more>=position+2.1 && note.start>=a-more+.25)) continue;
        double release=0.;
        if (SGDJTailCue(o,out,in,&release)) return o;
        int extra=(int)llround(more*1000.);
        SGStreamOverlap *q=SGVocalRetime(o,o.startA-extra,0,o.duration+extra,0,NO);
        q.echoLeadRelease=call.end;
        if (SGOverlapUsable(q,o.outURI,o.inURI,limit,incoming,position,NO,YES) &&
            [SGDJTailCue(q,out,in,&release) isEqual:@"Echo Out"] && fabs(release-call.end)<.002) {
            q.presentationShiftMs+=o.presentationShiftMs;
            q.incomingShiftMs=o.incomingShiftMs;
            return q;
        }
        return o;
    }
    return o;
}

// Keep both sources audible through the body of a long fade. Only add gain
// curves to a known catalogue preset that has no explicit curves of its own.
// The original cue and the unmodified menu stay available for re-selection.
static NSDictionary *SGPhraseEnvelope(SGStreamChoice *choice,NSArray *aLines,NSArray *bLines,
    NSString *style,BOOL prepareRelease,NSDictionary *detail,NSDictionary *incomingMap) {
    SGStreamOverlap *o=choice.overlap;
    double span=SGOverlapPlaybackSeconds(o);
    if (!choice || ![choice.variant[@"knownPreset"] boolValue] ||
        ![choice.variant[@"catalogueShapeOnly"] boolValue] ||
        [choice.variant[@"volumeStyleID"] intValue]!=7 || !isfinite(span) || span<8. || span>32.01) return nil;
    double rate=o.beatmatched ? o.speedA : 1.;
    double a=o.startA/1000.,b=o.startB/1000.;
    double shift=o.contrast.hasEnergy ? fmin(1.,fmax(-1.,o.contrast.energyStep)) :
        fmin(.65,fmax(-.65,SGDJTempoStep(o)*1.6));
    // Find the clearest handoff within the middle third. Prefer a final
    // consonant on A just before a pickup on B, especially on dense lines.
    double aim=.5+.065*shift, best=-INFINITY, center=aim;
    double beat=SGDJMixBeat(o);
    BOOL handoff=[style isEqual:@"Vocal Handoff"];
    double step=beat>0 ? beat : .125;
    for (int n=1;n<=256;n++) {
        double t=n*step, fraction=t/span;
        if (fraction>.68) break;
        if (fraction<.32) continue;
        double out=a+t*rate,in=b+t;
        double dangerA=SGDJVoiceCost(aLines,out-.12,out+.58);
        double dangerB=SGDJVoiceCost(bLines,in-.58,in+.12);
        double voiceA=SGDJVoiceCost(aLines,out-1.35,out-.14);
        double voiceB=SGDJVoiceCost(bLines,in+.14,in+1.35);
        double score=-(dangerA+dangerB)*(handoff ? 2.4 : 1.45)-
            fabs(fraction-aim)*3.+(beat>0 && n%4==0 ? .28 : 0.)+
            fmin(voiceA,voiceB)*(handoff ? 1.2 : .35);
        if (score>best) { best=score; center=fraction; }
    }
    // With two untimed songs, prefer an approximate bar boundary to
    // an arbitrary fraction of the fade. Prefer a shared cadence if
    // available. This only shapes gain and EQ; a tempo estimate cannot
    // move the audio, assert a beat grid or enable an instrumental fill.
    BOOL unscripted=!aLines.count && !bLines.count && !o.contrast.hasEnergy && !handoff && span>=14.;
    if (unscripted && !o.beatmatched) {
        double pulse=SGDJSourcePulse(o);
        if (pulse>0.) {
            double bpm=o.hasBpmB ? o.bpmB : 0.;
            if (bpm>160 && bpm<=220) bpm*=.5;
            if (bpm>=40 && bpm<64) bpm*=2.;
            double next=bpm>=64 && bpm<=200 ? 240./bpm : 0., bar=4.*pulse;
            double loss=INFINITY;
            for (int i=-1; i<=1; i++) {
                double t=(nearbyint((a+aim*span)/bar)+i)*bar-a;
                if (t<span*.37 || t>span*.63) continue;
                double cost=fabs(t/span-aim);
                if (next>0.) cost+=.42*fabs(remainder(b+t,next))/next;
                if (cost<loss) { loss=cost; center=t/span; }
            }
        }
    }
    // Compare simultaneous phrases in small bins. Two singers taking turns
    // in the same eight seconds should not be treated as a collision.
    // If a singer answers after a real phrase ending, move the live
    // midrange exchange and its accent together to that breath. A very
    // late answer also needs a confirmed end to the last outgoing line.
    double relay=0.;
    if (handoff) {
        double pickup=SGFirstPickup(bLines)-b;
        BOOL late=o.delayedRelay;
        for (NSDictionary *line in aLines) {
            double x=[line[@"end"] doubleValue], t=(x-a)/rate;
            if ([line[@"weight"] doubleValue]<=.25 || t<span*.34 || t>span*(late ? .89 : .78) ||
                pickup-t<.025 || pickup-t>.86 || SGDJVoiceCost(aLines,x+.03*rate,x+.55*rate)>.12) continue;
            if (!relay || t>relay) relay=t;
        }
        if (relay>0.) center=fmin(late ? .90 : .79,.5*(relay+pickup)/span);
    }
    double verse=relay ? 0. : o.verseExchange;
    double beatCenter=center;
    if (verse) center=verse/span;
    double collision=0., weight=0., edgeCollision=0.;
    if (aLines.count && bLines.count) {
        double half=fmin(4.,span*.235);
        for (int i=-8;i<=8;i++) {
            double t=center*span+i*half/8.;
            double radius=half/16.;
            double x=SGDJVoiceCost(aLines,a+(t-radius)*rate,a+(t+radius)*rate);
            double y=SGDJVoiceCost(bLines,b+t-radius,b+t+radius);
            double w=1.-.65*fabs(i/8.);
            collision+=w*fmin(x,y);
            weight+=w;
        }
        collision/=weight;
        // Catch the last bar of A over B's first line even if the
        // middle of the overlap was instrumental. Require a sustained
        // collision so isolated backing syllables do not hollow the mix.
        edgeCollision=SGEdgeClash(aLines,bLines,a,b,rate,span);
        collision=fmin(collision,edgeCollision);
    }
    double gridAnswer=(!relay && !verse && collision>.35) ?
        SGGridLeadReply(aLines,bLines,a,b,rate,span,beat,&verse) : 0.;
    if (gridAnswer) center=verse/span;
    double protect=fmin(1.,fmax(0.,(fmax(collision,.76*edgeCollision)-.07)/.34));
    // If only one source has timing, no clash can be *measured*. Use a
    // moderate midrange exchange when the known source carries a voice
    // across the crossover. Do not classify the unknown source as silent.
    BOOL partial=(aLines.count!=0)!=(bLines.count!=0);
    double knownPickup=0., knownReturn=0.;
    if (partial) {
        double around=span*center;
        double active=aLines.count ?
            SGDJVoiceCost(aLines,a+(around-1.6)*rate,a+(around+1.6)*rate) :
            SGDJVoiceCost(bLines,b+around-1.6,b+around+1.6);
        // A late first pickup in B deserves its own space even when
        // we cannot tell whether the outgoing deck is instrumental.
        double first=SGFirstPickup(bLines)-b;
        if (bLines.count && first>around+.20 && first<fmin(.76*span,around+3.) &&
            SGDJVoiceCost(bLines,b+first+.05,b+first+.85)>.2) {
            knownPickup=first;
            active=fmax(active,.65);
        }
        // A short ad-lib can precede the actual entrance by several bars.
        // Recognize the first sustained line after that gap, even if a
        // single earlier syllable made firstPickup unusable.
        if (!knownPickup && span>=14. && bLines.count && first<around-2.) {
            for (NSDictionary *line in bLines) {
                double x=[line[@"start"] doubleValue], t=x-b;
                if (t<around-.85 || t>around+2.4 || t<.38*span || t>.71*span ||
                    [line[@"weight"] doubleValue]<=.25 || [line[@"density"] doubleValue]<.48 ||
                    [line[@"end"] doubleValue]-x<1.25 || SGDJVoiceCost(bLines,x-.55,x-.035)>.085 ||
                    SGDJVoiceCost(bLines,x-3.2,x-.55)>.34 || SGDJVoiceCost(bLines,x+.12,x+3.2)<.4) continue;
                if (!knownPickup || t<knownPickup) knownPickup=t;
            }
        }
        // If we only know A, a long rest between its lines near the
        // crossover is a better place to give B the lead than the middle
        // of the next line. No assumption about B's lyrics is necessary.
        if (span>=14. && aLines.count) {
            for (NSDictionary *line in aLines) {
                double x=[line[@"start"] doubleValue], t=(x-a)/rate;
                if (t<around-.85 || t>around+3.2 || t<.38*span || t>.73*span ||
                    [line[@"weight"] doubleValue]<=.25 || [line[@"density"] doubleValue]<.22 ||
                    [line[@"end"] doubleValue]-x<.9 || SGDJVoiceCost(aLines,x-1.15*rate,x-.03*rate)>.055 ||
                    SGDJVoiceCost(aLines,x-5.15*rate,x-1.15*rate)<.15) continue;
                if (!knownReturn || t<knownReturn) knownReturn=t;
            }
        }
        protect=fmax(protect,knownPickup || knownReturn ? .85 : fmin(.74,1.2*active));
    }
    // A fast verse returning after a break is especially distracting
    // under a quieter second vocalist. Identify its actual onset. This is
    // only a cue for EQ, never a reason to retire the first deck early.
    double returnAt=0.;
    if (span>=14. && !relay && !verse && aLines.count && bLines.count) {
        for (NSDictionary *row in aLines) {
            double x=[row[@"start"] doubleValue], t=(x-a)/rate;
            if (t<center*span+.48 || t>fmin(center*span+3.75,.77*span) ||
                [row[@"weight"] doubleValue]<=.25 || [row[@"density"] doubleValue]<.5 ||
                SGDJVoiceCost(aLines,x-.65*rate,x-.04*rate)>.1 ||
                SGDJVoiceCost(aLines,x+.04*rate,x+.78*rate)<.3 ||
                SGDJVoiceCost(bLines,b+t-.55,b+t+.85)<.23) continue;
            if (!returnAt || t<returnAt) returnAt=t;
        }
    }
    // Leave room for an intro with sparse tags. Keep B's first sustained
    // line clear without cutting the tail of A or advancing the in-point.
    double sparse=!aLines.count && !handoff && !knownPickup ?
        SGDJSparseIntro(bLines,b,span) : 0.;
    if (sparse>0.) {
        center=fmin(.62,fmax(.39,(sparse-.14)/span));
        protect=fmax(protect,.78);
    }
    // Keep drums and the stereo bed audible throughout a long transition.
    // Exchange only the competing lead band quickly near the selected breath.
    double knee=handoff ? .15 : .29-.105*protect;
    // Reserve space for the last EQ knot when the answer is very late.
    if (o.delayedRelay) knee=fmin(knee,1.-center-.035);
    double times[]={0.,.5*(center-knee),center-knee,center,center+knee,(1.+center+knee)*.5,1.};
    // Use close-to-equal power with headroom at the crossover. Compress
    // the center only when voices compete; keep a long musical bed.
    double levels[]={0.,.135,.275,.50,.725,.865,1.};
    // A long opening without a timed lead can get buried twice, first by
    // the gain fade and then by the vocal EQ. Keep more of the incoming
    // accompaniment under A. Require an actual later pickup on B.
    double entry=SGFirstPickup(bLines)-b;
    BOOL openIntro=isfinite(entry) && entry>=span*.55 && entry<=span*1.15 &&
        !verse && SGDJVoiceCost(bLines,b,b+entry-.15)<.05;
    // A sustained final line over a long instrumental opening can otherwise
    // disappear and return under the new hook. Require a real pair of later
    // B phrases and a continuous closing vocal, not just a blank lyrics map.
    BOOL closingLine=NO, incompleteOutro=NO;
    if (!beat && !handoff && !verse && !returnAt && !partial && span>=16. &&
        b<.25 && entry>span*1.15 && entry<=fmin(2.*span,span+16.) &&
        SGDJVoiceCost(bLines,b,b+entry-.12)<.01 &&
        SGDJVoiceCost(bLines,b+entry,b+entry+7.)>.23) {
        unsigned later=0;
        for (NSDictionary *r in bLines) {
            double start=[r[@"start"] doubleValue];
            if (start>=b+entry-.01 && start<b+entry+10. && [r[@"weight"] doubleValue]>.25 &&
                [r[@"end"] doubleValue]-start>=.85) ++later;
        }
        // A lyric sheet can stop a whole chorus before the fade. A long
        // unmarked tail is not a detected vocal or a confirmed rest. With
        // two distinct, late B lines, ease only the last part of A's fade.
        if (later>=2 && !o.beatmatched && !o.contrast.hasEnergy && !o.preparedPickupDelay &&
            ([style isEqual:@"Automatic"] || [style isEqual:@"Long Blend"]) && aLines.count>=8) {
            double latest=0., earliest=INFINITY, firstEnd=0.;
            unsigned timed=0;
            BOOL second=NO, early=NO;
            for (NSDictionary *r in aLines) {
                SGDJVoiceInterval v=SGDJReadInterval(r);
                latest=fmax(latest,v.end);
                if (v.weight>=.4 && v.hasDensity && v.density>=.10 && v.end-v.start>=.85 && v.end-v.start<=10.) {
                    earliest=fmin(earliest,v.start);
                    ++timed;
                }
            }
            for (NSDictionary *r in bLines) {
                SGDJVoiceInterval v=SGDJReadInterval(r);
                double t=v.start-b;
                if (t<entry-.01) early=YES;
                if (!(v.weight>=.4 && v.end-v.start>=.85 && v.end-v.start<=10. && t<entry+10.)) continue;
                if (fabs(t-entry)<=.01) firstEnd=v.end-b;
                else if (firstEnd>0. && t>=firstEnd-.10) second=YES;
            }
            incompleteOutro=second && !early && timed>=8 && latest-earliest>=40. &&
                latest>=.45*a && a-latest>=fmax(32.,1.5*span);
        }
        if (later>=2 && SGDJVoiceCost(aLines,a+span*.56*rate,a+span*.9*rate)>.32) for (NSDictionary *r in aLines) {
            double x=([r[@"start"] doubleValue]-a)/rate,y=([r[@"end"] doubleValue]-a)/rate;
            // A last chorus can end a few beats before the backing
            // resolves. Keep that measured release above the fading bed
            // only if A really ends there and B has two later phrases.
            BOOL earlyRelease=aLines.count>=3 && r==aLines.lastObject && x>=span*.55 && x<span*.70 &&
                y>=span*.75 && y<span*.89 && y-x>=2.1 && [r[@"weight"] doubleValue]>=.4 &&
                SGDJVoiceCost(aLines,a+(y-1.)*rate,a+(y-.045)*rate)>.36 &&
                SGDJVoiceCost(aLines,a+y*rate,a+span*rate)==0.;
            if ((earlyRelease || (x>span*.58 && x<span*.87 && y-x>=1.5 && y>=span*.89 && y<=span+.25)) &&
                [r[@"weight"] doubleValue]>.25 && SGDJVoiceCost(aLines,a+(x-.95)*rate,a+(x-.05)*rate)>.22) {
                closingLine=YES; break;
            }
        }
    }
    // Two voices can continue *after* the exchange while the whole lead-in
    // of B has no timed voice. Keep that bed open instead of applying the
    // verse duck to a pad or a drum intro for eight or more seconds.
    BOOL clearRunIn=verse>0. && isfinite(entry) && entry>=6. && fabs(verse-entry)<.16 &&
        SGDJVoiceCost(bLines,b,b+entry-.15)<.05;
    // A long instrumental run-in can be over ten dB quieter than
    // the lead that follows it. Lift the early *share* of that side
    // on the same power curve; never raise either source above unity.
    if (openIntro) { levels[1]=.255; levels[2]=.405; }
    if (closingLine) {
        // Exchange the bed earlier and let A finish over it. The original
        // downbeat, gain midpoint and zero-gain endpoints stay fixed.
        levels[1]=.205; levels[2]=.335; levels[4]=.612; levels[5]=.785;
    } else if (incompleteOutro) {
        // Use a smaller correction than for a known closing line. The
        // shared power curve keeps the same midpoint, EQ and endpoints.
        levels[4]=.65; levels[5]=.82;
    }
    // A change from a fast last chorus to a slower opening can leave
    // the entire introduction under an EQ cut as well as a gain fade.
    // Admit more accompaniment while the last known A line is present.
    // Unknown B words still rule out a drum fill or a mid-song seek.
    double tempoStep=SGDJTempoStep(o);
    BOOL tempoIntro=!beat && !handoff && !knownReturn && span>=16. && b<.25 &&
        aLines.count && !bLines.count && !o.contrast.hasEnergy &&
        (tempoStep<-.32 || tempoStep>.25) && SGDJVoiceCost(aLines,a+.28*span*rate,a+.62*span*rate)>.20;
    BOOL slowerIntro=tempoIntro && tempoStep<0., risingIntro=tempoIntro && tempoStep>0.;
    if (slowerIntro) { levels[1]=.20; levels[2]=.342; }
    // A quicker pulse can also be buried under a long final line. Keep
    // its lead lower than a slow pickup until its timing is known.
    if (risingIntro) { levels[1]=.185; levels[2]=.317; }
    BOOL earlyLead=span>=18. && !aLines.count && !handoff && !knownPickup &&
        SGDJStartsWithLead(bLines,b);
    if (sparse) {
        levels[1]=.225; levels[2]=.375;
    }
    if (earlyLead) {
        levels[1]=.19;
        levels[2]=.326;
    }
    // A late entrance after a rest can coincide with the *next* line
    // of A. Complete the previous line, then duck the new one before
    // it can start a second sentence under B. Leave the bass, downbeat,
    // source rates and total phrase duration alone.
    double answerAt=0.;
    if (!relay && !verse && span>=14. && edgeCollision>.12) {
        for (NSDictionary *line in bLines) {
            double pickup=[line[@"start"] doubleValue], at=pickup-b;
            if (at<span*.55 || at>span*.88 || at<span*center+1.1 ||
                [line[@"weight"] doubleValue]<=.25 || [line[@"end"] doubleValue]-pickup<.35 ||
                SGDJVoiceCost(bLines,pickup-.75,pickup-.035)>.10) continue;
            for (NSDictionary *last in aLines) {
                double end=[last[@"end"] doubleValue], t=(end-a)/rate;
                if (at-t<.035 || at-t>.78 || t<center*span+1. ||
                    [last[@"weight"] doubleValue]<=.25 || end-[last[@"start"] doubleValue]<.55 ||
                    SGInsidePhrase(aLines,end) || SGDJVoiceCost(aLines,end+.08*rate,end+.9*rate)<.2) continue;
                if (!answerAt || t<answerAt) answerAt=t;
            }
        }
    }
    // When the first strong incoming line follows a continuous closing
    // phrase, an early gain fade and an early mid cut can lose its last
    // word twice. Leave enough backing for the line, then duck only its
    // lead at the known endpoint. Do not hold a competing voice.
    BOOL finishWord=answerAt>0. && openIntro && !returnAt && !knownReturn &&
        entry-answerAt>=.09 && entry-answerAt<=.78 && SGDJVoiceCost(aLines,
        a+(answerAt-1.)*rate,a+(answerAt-.05)*rate)>.36;
    if (answerAt>0.) {
        double finish=(answerAt+.045)/span;
        times[4]=center+.56*(finish-center);
        times[5]=finish;
        levels[4]=finishWord ? .654 : .747;
        levels[5]=finishWord ? .869 : .993;
    }
    // Moving the mid EQ alone still lets a loud rapper re-enter through
    // the upper band. Bring the bed in earlier and finish the gain change
    // across the measured rest, leaving a low instrumental tail. Never
    // use this on a continuing line or extrapolate a rest from missing text.
    if (!answerAt && (returnAt || knownReturn)) {
        double by=((returnAt ?: knownReturn)-.045)/span;
        times[3]=fmin(center,by-.8/span);
        times[4]=fmin(center+knee,by);
        times[5]=.5*(1.+times[4]);
        levels[1]=.18; levels[2]=.315;
        levels[4]=returnAt ? .90 : .84;
        levels[5]=returnAt ? .963 : .936;
    }
    // Both rappers can start another line at the same instant. EQ alone
    // leaves the consonants of the previous voice audible for several
    // seconds. Only steepen the middle of the power curve where we know
    // the line boundary on both sides. Keep both beds and the full span.
    BOOL dense=verse>0. && span>=16. &&
        SGDJVoiceCost(aLines,a+(verse+.12)*rate,a+(verse+1.38)*rate)>.42 &&
        SGDJVoiceCost(bLines,b+verse+.12,b+verse+1.38)>.42;
    // With two continuous verses, keep the groove underneath the
    // syllables. The lead EQ still changes hands on the same word.
    // Only relax the low end when there is no shared bass downbeat.
    BOOL rhythmBed=dense && !clearRunIn && span>=18. && collision>=.22 && edgeCollision>=.35;
    int eq=[choice.variant[@"eqStyleID"] intValue];
    double release=0.;
    NSString *candidate=(eq==1 || eq==4) ? SGDJTailCue(o,aLines,bLines,&release) : nil;
    // A manually queued pair can be locked while the next track is
    // being staged. When both vocal boundaries agree, prepare the dry
    // exchange up front. No echo or reverb runs until a style requests it.
    BOOL reserved=prepareRelease && candidate.length;
    BOOL tail=reserved || [candidate isEqual:style];
    // An outgoing hook can restart under a softer first line, then come
    // back into focus when B takes a breath. Protect A's preceding word.
    // Only exchange its lead band immediately before the NEXT A line.
    double chorusReturn=0.;
    if ((eq==1 || eq==4) && !candidate && !answerAt && !o.beatmatched && !beat &&
        !handoff && !relay && !returnAt && !partial && openIntro && span>=16. &&
        entry<=.8*span && b<.25 && edgeCollision>=.30 && !o.preparedPickupDelay &&
        !o.contrast.hasEnergy && bLines.count>=2) {
        SGDJVoiceInterval first=SGDJReadInterval(bLines.firstObject);
        SGDJVoiceInterval next=SGDJReadInterval(bLines[1]);
        if (first.hasDensity && first.weight>=.4 && next.weight>=.4 && first.end-first.start>=1.2 &&
            fabs(first.start-b-entry)<.02 && next.start>=first.end-.01 && next.start-first.end<=.55 &&
            next.end-next.start>=.85) {
            for (NSUInteger i=1;i<aLines.count;++i) {
                SGDJVoiceInterval left=SGDJReadInterval(aLines[i-1]), right=SGDJReadInterval(aLines[i]);
                double t=right.start-a;
                if (!(left.weight>=.4 && right.weight>=.4 && left.hasDensity &&
                      left.density>=first.density+.15 && left.start-a<=entry-.55 &&
                      left.end-a>=entry+.30 && right.start>=left.end-.01 && right.start-left.end<=.38 &&
                      t>=entry+.5 && t<=entry+1.8 && t>=center*span+1. &&
                      t<=span-.85 && right.end-right.start>=1.05 && right.end-a>=first.end-b-.15) ||
                    SGInsidePhrase(aLines,right.start)) continue;
                chorusReturn=t; break;
            }
        }
    }
    BOOL echoBed=tail && o.echoLeadRelease>0. && [candidate isEqual:@"Echo Out"];
    // On a held answer, suppressing B's mids and treble all the way
    // to the lyric boundary can bury a piano intro under the first voice.
    // Automatic may commit the dry bed before a live roll is selected.
    // Require the same supported vocal answer in both paths. Do not add FX.
    BOOL rollBed=([style isEqual:@"Beat Roll"] || (prepareRelease && [style isEqual:@"Automatic"])) &&
        rhythmBed && !candidate && !gridAnswer && !sparse && !o.preparedPickupDelay &&
        !o.contrast.hasEnergy && (eq==1 || eq==4) && b<.25 && entry>=.5 && entry<=3.5 &&
        verse>=.52*span && verse<=.63*span && collision>.30 && fabs(times[3]*span-verse)<.002 &&
        SGDJVoiceCost(bLines,b+entry+.12,b+verse-.12)>.4 &&
        SGDJRollReply(detail,o,aLines,bLines,verse,SGDJSourcePulse(o))>0.;
    double volumeTimes[9],first[9],second[9];
    NSUInteger knots=0;
    double leadGuard=0.;
    if (dense) {
        for (NSDictionary *r in aLines) {
            double end=[r[@"end"] doubleValue];
            if (fabs((end-a)/rate-verse-o.verseAnticipation)<=.09)
                leadGuard=fmax(leadGuard,SGDJLeadGuard(r));
        }
        // Avoid attenuating the incoming bed twice (overall volume and
        // the vocal duck). Keep a separate coherent low end under A,
        // and a little more of A's percussion after the lead changes.
        levels[1]=(clearRunIn || rhythmBed) ? .215 : .19;
        levels[2]=rhythmBed ? .333 : (clearRunIn ? .325 : .29);
        levels[4]=rhythmBed ? .672 : .72;
        levels[5]=rhythmBed ? .799 : .825;
    }
    if (tail) {
        beatCenter=(release-.55)/span;
        // Exchange the backing underneath the last phrase. Retain a
        // quiet A bed after the consonant, never accelerate either deck.
        times[1]=.25*release/span; times[2]=.62*release/span;
        times[3]=(release-.55)/span; times[4]=(release+.06)/span;
        times[5]=.5*(1.+times[4]);
        // A corroborated late entrance gives the instrumental pickup
        // time to play under the singer. Avoid an extra dip in the
        // piano band before the final phrase. Preserve the end points.
        BOOL room=[candidate isEqual:@"Reverb Out"];
        levels[1]=room ? .295 : (echoBed ? .285 : .19);
        levels[2]=room ? .418 : (echoBed ? .406 : .34);
        levels[4]=.875; levels[5]=.925;
    }
    for (int i=0;i<7;i++) {
        int radius=(dense && !tail && i==3) ? 1 : 0;
        for (int k=-radius;k<=radius;k++) {
            double width=rhythmBed ? .135 : ((clearRunIn && k<0) ? .15 : .18);
            double p=levels[i]+width*k;
            double trim=1.-.045*sin(p*M_PI);
            volumeTimes[knots]=times[i]+k*.91/span;
            first[knots]=cos(p*M_PI_2)*trim;
            second[knots]=sin(p*M_PI_2)*trim;
            ++knots;
        }
    }
    first[knots-1]=0.;
    NSMutableData *preset=[choice.variant[@"preset"] mutableCopy];
    if (!preset.length) return nil;
    double hold=o.preparedPickupDelay/span;
    if (tail) {
        // A single smoothed polygon can overshoot the vocal release.
        // Preserve the power knots as continuous, bounded sections.
        const int edge[]={0,1,2,3,4,5,6};
        SGPutMessage(preset,6,SGDJSegments(volumeTimes,first,edge,6));
        SGPutMessage(preset,7,SGDJSegments(volumeTimes,second,edge,6));
    } else if (hold>0.) {
        NSData *out=SGHeldGainCurve(volumeTimes,first,knots,hold,times[3]);
        NSData *in=SGHeldGainCurve(volumeTimes,second,knots,hold,times[3]);
        if (!out || !in) return nil;
        SGPutMessage(preset,6,out);
        SGPutMessage(preset,7,in);
    } else {
        SGPutMessage(preset,6,SGShapeCurve(volumeTimes,first,knots));
        SGPutMessage(preset,7,SGShapeCurve(volumeTimes,second,knots));
    }
    // The default EQ cuts the incoming midrange and most of its treble
    // until exactly halfway through the fade. That turns a long gain ramp
    // into a near-cut. Keep the vocal band present on both sides, ducking
    // just the backing voice where two lines actually coincide.
    // Untimed tracks are not necessarily instrumental. Exchange the
    // lead band over a few beats around the normal musical pivot, rather
    // than layering two potentially full-level voices for the entire fade.
    // This is not a vocal detection and cannot authorize a vocal effect.
    BOOL untimed=(eq==1 || eq==4) && unscripted;
    // A vocal seam is a timing anchor even when the two rhythms cannot
    // share a grid. Only use it for a dry Automatic arrangement. Preserve
    // any selected style, measured reply, reserved tail or roll pickup.
    double pulse=SGDJSourcePulse(o);
    BOOL clubBass=(eq==1 || eq==4) && [style isEqual:@"Automatic"] && dense &&
        !beat && !o.beatmatched && o.speedA==1. && o.speedB==1. &&
        !candidate && !rollBed && !gridAnswer && !o.preparedPickupDelay &&
        ![choice.variant[@"filterStyleID"] intValue] && ![choice.variant[@"fxStyleID"] intValue] &&
        ![choice.variant[@"loopStyleID"] intValue] && ![detail[@"gapInBoth"] boolValue] &&
        pulse>=.30 && pulse<=.94 && fabs(tempoStep)>=log2(1.09) &&
        verse>.30*span && verse<.72*span && fabs(verse-times[3]*span)<.002 && edgeCollision>=.30;
    BOOL support=NO;
    double bassWidth=0.;
    if (eq==1 || eq==4) {
        double down=(handoff ? .34 : .475)-(handoff ? .19 : .30)*protect;
        double widthMid=fmin(knee,(handoff ? .60 : 1.20-.42*protect)/span+.16*(1.-protect));
        double midTimes[]={0.,center-knee-.015,center-widthMid,center,center+widthMid,center+knee+.015,1.};
        double midA[]={.5,.5,.5,.49,down,down,down};
        double midB[]={down,down,down,.49,.5,.5,.5};
        double highA[]={.5,.5,.5,.49,.47,.46,.43};
        double highB[]={.43,.46,.47,.49,.5,.5,.5};
        if (untimed) {
            double halfWindow=beat>0. ? fmin(.88,fmax(.47,1.2*beat)) : .54;
            midTimes[2]=center-halfWindow/span;
            midTimes[4]=center+halfWindow/span;
            midA[3]=midB[3]=.445;
            for (int i=0;i<3;i++) {
                midA[6-i]=midB[i]=.10;
                highA[6-i]=highB[i]=.30;
            }
        }
        if (earlyLead) {
            // Retain some separation from the unknown voice and avoid
            // burying B under the native low-pass and the gain ramp together.
            for (int i=0;i<3;i++) midB[i]=fmax(midB[i],.36);
        }
        if (tempoIntro) {
            for (int i=0;i<3;i++) {
                midB[i]=fmax(midB[i],risingIntro ? .32 : .375);
                highB[i]=fmax(highB[i],risingIntro ? .46 : .47);
            }
        }
        if (openIntro || sparse || closingLine) {
            for (int i=0;i<3;i++) {
                midB[i]=fmax(midB[i],sparse ? .405 : (closingLine ? .46 : .49));
                highB[i]=.48;
            }
        }
        if (verse) {
            // Narrow the lead exchange only. The bass still changes on the
            // original beat and the rest of the fade remains continuous.
            midTimes[2]=center-.38/span;
            midTimes[4]=center+.38/span;
            for (int i=0;i<3;i++) {
                midB[i]=midA[6-i]=dense ? .055 : .075;
                highB[i]=highA[6-i]=dense ? .30 : .36;
                // Sibilants can outlast the midrange exchange by several
                // beats on a single smooth treble curve. Follow the same
                // phrase without suppressing the new lead or either bass.
                if (dense) highA[i]=highB[6-i]=.5;
            }
        }
        if (clearRunIn) {
            for (int i=0;i<3;i++) { midB[i]=.47; highB[i]=.48; }
        }
        if (sparse>0.) {
            // Exchange the lead over the final tag. Avoid a second, loud
            // lead over the start of the verse even if A has no lyrics.
            midTimes[2]=(sparse-1.08)/span;
            midTimes[3]=(sparse-.53)/span;
            midTimes[4]=(sparse+.02)/span;
            for (int i=4;i<7;i++) { midA[i]=.155; highA[i]=.395; }
        }
        if (knownPickup || knownReturn) {
            // Keep the bass on its original beat. Only exchange the vocal
            // band across the rest. A late cue may precede the gain midpoint.
            double by=fmin(center+widthMid,((knownPickup ?: knownReturn)-.06)/span);
            midTimes[4]=by;
            midTimes[3]=fmin(center,by-.43/span);
            midTimes[2]=fmin(midTimes[2],midTimes[3]-.43/span);
            for (int i=4;i<7;i++) {
                midA[i]=fmin(midA[i],knownReturn ? .07 : .105);
                highA[i]=fmin(highA[i],.355);
            }
        }
        if (returnAt>0.) {
            // Tuck the returning lead behind B over the preceding rest.
            // Never gate the whole mix or move the shared bass exchange.
            double by=fmin(center+widthMid,(returnAt-.06)/span);
            midTimes[4]=by;
            for (int i=4;i<7;i++) {
                midA[i]=fmin(midA[i],.055);
                highA[i]=fmin(highA[i],.32);
            }
        }
        // Keep the original shared downbeat for aligned tracks.
        double width=beat>0 ? fmin(.09,beat/span) : .095;
        double bassTimes[]={0.,beatCenter-width,beatCenter,beatCenter+width,1.};
        double lowA[]={.5,.48,.39,.26,.22};
        double lowB[]={.22,.26,.39,.48,.5};
        if ((dense || untimed) && !beat) {
            lowB[0]=rhythmBed ? .345 : .27;
            lowB[1]=rhythmBed ? .385 : .33;
            lowA[3]=rhythmBed ? .38 : .30;
            lowA[4]=rhythmBed ? .335 : .25;
        }
        // At a measured reply a gap between two protected lead bands
        // can leave only the drums. Keep their shared beat audible.
        if (dense && gridAnswer && rhythmBed) {
            lowB[1]=lowA[3]=.33;
            lowB[2]=lowA[2]=.455;
        }
        if (openIntro || echoBed) { lowB[0]=.33; lowB[1]=.385; }
        else if (sparse || clearRunIn || tempoIntro || closingLine) { lowB[0]=.28; lowB[1]=.345; }
        NSMutableData *aEQ=[NSMutableData data], *bEQ=[NSMutableData data];
        if (clubBass) {
            // Don't pull out the only kick under a quiet incoming pickup.
            // A missing measurement is not a detected break. For a slower
            // entrance after a long unvoiced intro, ease A's release while
            // keeping its gain and lead on the original descending curves.
            double firstBass=SGNearbySample(incomingMap[@"bassActivity"],b+verse+.25);
            double nextBass=SGNearbySample(incomingMap[@"bassActivity"],b+verse+1.25);
            BOOL quiet=firstBass>=0. && firstBass<.16 && nextBass>=0. && nextBass<.16;
            BOOL kick=firstBass>=.35 || nextBass>=.35;
            support=quiet || (clearRunIn && tempoStep<0. && !kick);
            double half=fmin(.27,.38*pulse);
            double after=support ? fmin(1.4,2.*pulse) : half;
            double t[]={0.,(verse-half)/span,verse/span,(verse+after)/span,1.};
            double loA[]={.50,.50,support ? .455 : .425,support ? .33 : .14,support ? .27 : .12};
            double loB[]={.14,.17,.425,.50,.50};
            const int edges[]={0,1,2,3,4};
            SGPutMessage(aEQ,1,SGDJSegments(t,loA,edges,4));
            // B must open on the same short clock even when A releases
            // more slowly. Neither deck's bass is allowed to rise again.
            t[3]=(verse+half)/span;
            SGPutMessage(bEQ,1,SGDJSegments(t,loB,edges,4));
            bassWidth=2.*half;
        } else {
            SGPutMessage(aEQ,1,SGShapeCurve(bassTimes,lowA,5));
            SGPutMessage(bEQ,1,SGShapeCurve(bassTimes,lowB,5));
        }
        // On contiguous lines a symmetric ramp lets the first syllable of
        // the next A line escape over B. Finish A's consonants at the seam.
        // The incoming clock, gain and the bass exchange are independent.
        double outgoingTimes[7];
        memcpy(outgoingTimes,midTimes,sizeof(outgoingTimes));
        if (dense && SGDJVoiceCost(aLines,a+(verse+.02)*rate,a+(verse+.19)*rate)>.27) {
            double rest=fmax(0.,leadGuard-o.verseAnticipation);
            outgoingTimes[2]-=rest/span;
            outgoingTimes[3]=center-(.185+rest)/span;
            outgoingTimes[4]=center+(.025-rest)/span;
            // A leading S or Š sits above the vocal mid band. Do not
            // leave it at almost full strength during the guarded beat.
            if (leadGuard>.12) {
                double caution=fmin(1.,(leadGuard-.12)/.10);
                outgoingTimes[4]-=.08*caution/span;
                midA[3]=highA[3]=.49-.135*caution;
                for (int j=4;j<7;j++) highA[j]=.30-.18*caution;
            }
        }
        if (finishWord) {
            outgoingTimes[2]=(answerAt-.58)/span;
            outgoingTimes[3]=(answerAt-.14)/span;
            outgoingTimes[4]=(answerAt+.045)/span;
            outgoingTimes[5]=.5*(1.+outgoingTimes[4]);
            midA[3]=.419;
            highA[3]=.465;
            for (int j=4;j<7;j++) { midA[j]=.055; highA[j]=.24; }
        }
        if (tail) {
            // Explicit outgoing-only intervals. A smoothed seven-point
            // polygon can leak the next consonant past the line boundary.
            outgoingTimes[2]=(release-.46)/span;
            outgoingTimes[3]=(release-.14)/span;
            outgoingTimes[4]=(release+([candidate isEqual:@"Echo Out"] ? .075 : 0.))/span;
            outgoingTimes[5]=.5*(1.+outgoingTimes[4]);
            for (int i=0;i<3;i++) {
                midA[i]=highA[i]=.5;
                midA[6-i]=.035; highA[6-i]=.145;
            }
            midA[3]=.425; highA[3]=.455;
            // B may otherwise remain ducked until a later verse boundary.
            midTimes[2]=(release-.68)/span;
            midTimes[3]=(release-.21)/span;
            midTimes[4]=release/span;
            for (int i=0;i<3;i++) {
                midB[i]=[candidate isEqual:@"Echo Out"] ? .20 : .5;
                highB[i]=[candidate isEqual:@"Echo Out"] ? .45 : .5;
                midB[6-i]=highB[6-i]=.5;
            }
            midB[3]=[candidate isEqual:@"Echo Out"] ? .46 : .5;
            highB[3]=[candidate isEqual:@"Echo Out"] ? .49 : .5;
        }
        if (dense && gridAnswer) {
            // Release A at its own line ending. Open B over the pickup
            // while the accompaniment and the bass stay on the beat.
            double rise=gridAnswer-(gridAnswer-verse<.03 ? .20 : .48);
            // When there is a measured breath before B, open its lead
            // after the previous syllable. Keep a smooth rise and leave
            // the original envelope alone without a reliable line end.
            for (NSDictionary *line in bLines) {
                double end=[line[@"end"] doubleValue]-b;
                if ([line[@"weight"] doubleValue]>=.4 && end>rise && end<=gridAnswer-.20 &&
                    SGDJVoiceCost(bLines,b+end+.02,b+gridAnswer-.03)<.04) rise=end+.01;
            }
            midTimes[2]=rise/span;
            midTimes[3]=(gridAnswer-.045)/span;
            midTimes[4]=(gridAnswer+.28)/span;
        }
        if (chorusReturn) {
            // Keep the gradual lead exchange before the last syllable.
            // A flat lead up to the boundary masks the incoming pickup,
            // even if the release itself lands on the correct frame.
            const double t[]={0.,center,(chorusReturn-.50)/span,
                (chorusReturn-.26)/span,(chorusReturn-.02)/span,1.};
            // Reserve a little more of the midrange for B's opening
            // consonant while the two lines are still touching. Keep
            // the upper harmonics and the following release intact.
            double pickup=fmax(.305,fmin(.365,.49-.58*(.49-down)));
            const double mid[]={.5,.475,pickup,.235,.080,.080};
            const double high[]={.5,.49,.455,.335,.210,.210};
            const int edges[]={0,1,2,3,4,5};
            SGPutMessage(aEQ,2,SGDJSegments(t,mid,edges,5));
            SGPutMessage(aEQ,3,SGDJSegments(t,high,edges,5));
        } else {
            SGPutMessage(aEQ,2,(tail || finishWord || dense || sparse>0. || untimed) ? SGDJLeadCurve(outgoingTimes,midA) : SGShapeCurve(midTimes,midA,7));
            SGPutMessage(aEQ,3,(tail || finishWord || dense || untimed) ? SGDJLeadCurve(outgoingTimes,highA) : SGShapeCurve(times,highA,7));
        }
        if (echoBed) {
            // Let the rhythm in before the answer. Narrow the vocal band
            // over B's first call, then release it on the complete reply.
            // The verified lead has a first word at least 5 s into B,
            // with at least 0.8 s before the reply. No later gain change.
            double call=SGFirstPickup(bLines)-b;
            const double time[]={0.,.50*call/span,(call-.52)/span,(release-.17)/span,
                (release-.055)/span,release/span,1.};
            const double mid[]={.265,.395,.155,.155,.335,.50,.50};
            const double high[]={.41,.49,.355,.355,.435,.50,.50};
            const int edge[]={0,1,2,3,4,5,6};
            SGPutMessage(bEQ,2,SGDJSegments(time,mid,edge,6));
            SGPutMessage(bEQ,3,SGDJSegments(time,high,edge,6));
        } else if (rollBed) {
            // Open the upper accompaniment before the vocal band.
            // Leave A, bass, overall gain, crossover and end times intact.
            const int edges[]={0,1,2,3,4,6};
            midTimes[1]=.55*center;
            midB[1]=.345; midB[2]=.38;
            highB[1]=.45; highB[2]=.47;
            SGPutMessage(bEQ,2,SGDJSegments(midTimes,midB,edges,5));
            SGPutMessage(bEQ,3,SGDJSegments(midTimes,highB,edges,5));
        } else {
            SGPutMessage(bEQ,2,(tail || dense || sparse>0. || untimed) ? SGDJLeadCurve(midTimes,midB) : SGShapeCurve(midTimes,midB,7));
            SGPutMessage(bEQ,3,(tail || dense || untimed) ? SGDJLeadCurve(midTimes,highB) : SGShapeCurve(times,highB,7));
        }
        SGPutMessage(preset,8,aEQ); SGPutMessage(preset,9,bEQ);
    }
    NSDictionary *verified=SGAutoDJNativePresetVariants(preset,o.beatmatched,o.bars,NULL).firstObject;
    if (![verified[@"knownPreset"] boolValue] || ![verified[@"preset"] isEqual:preset] ||
        [verified[@"catalogueShapeOnly"] boolValue]) return nil;
    choice.variant=verified;
    NSDictionary *shape=@{@"gainHandoff":@(times[3]),@"untimedExchange":@(untimed),@"competingVoices":@(collision),@"edgeCollision":@(edgeCollision),
        @"vocalRelay":@(relay>0.),@"phraseRelease":@(answerAt),@"finishWord":@(finishWord),@"vocalReturn":@(returnAt),@"partialPhrases":@(partial),@"isolatedPickup":@(knownPickup),@"outgoingReturn":@(knownReturn),
        @"verseExchange":@(verse),@"gridAnswer":@(gridAnswer),@"denseExchange":@(dense),@"leadGuard":@(leadGuard),@"verseAnticipation":@(o.verseAnticipation),@"clearRunIn":@(clearRunIn),@"slowerIntro":@(slowerIntro),
        @"chorusReturn":@(chorusReturn),@"preparedPickupDelay":@(o.preparedPickupDelay),@"rhythmBed":@(rhythmBed),@"risingIntro":@(risingIntro),@"closingLine":@(closingLine),@"openIntro":@(openIntro),@"earlyLead":@(earlyLead),@"sparsePickup":@(sparse),
        @"gainPolicy":@"phrase-power",@"smoothEQ":@(eq==1 || eq==4)};
    if (!candidate && !incompleteOutro && !rollBed && !clubBass) return shape;
    NSMutableDictionary *marked=[shape mutableCopy];
    if (clubBass) {
        marked[@"clubBassSwap"]=@YES;
        marked[@"clubBass"]=@(verse);
        marked[@"clubBassWindow"]=@(bassWidth);
        marked[@"clubBassSupport"]=@(support);
    }
    if (rollBed) marked[@"rollBed"]=@YES;
    if (incompleteOutro) marked[@"incompleteOutro"]=@YES;
    if (!candidate) return marked;
    if (echoBed) {
        // Capture the body of the held note, before its outgoing EQ
        // starts to fade. The second tap falls just after the reply.
        double delay=.75*SGDJSourcePulse(o);
        marked[@"echoCapture"]=@(release-1.48*delay);
        marked[@"echoBed"]=@YES;
        marked[@"echoRoom"]=@NO;
    }
    marked[@"tailCandidate"]=candidate;
    marked[@"tailRelease"]=@(release);
    marked[@"tailApplied"]=@(tail);
    if (reserved) {
        marked[@"queuedRelease"]=@YES;
        // Record the first confirmed incoming syllable, in playback time.
        // The room must finish before that syllable, even on a late pickup.
        if ([candidate isEqual:@"Reverb Out"])
            marked[@"roomPickup"]=@(SGFirstPickup(bLines)-b);
    }
    return marked;
}

// A long free-running blend can put two different kicks under two lead
// lines. Only replace the ordinary, unprotected fade. Preserve A's exit,
// B's entire intro and both source rates. All times below are in playback
// seconds, after projection of the preceding queue entry.
static NSDictionary *SGDJClubExchange(SGStreamChoice *choice, NSDictionary *shape, NSDictionary *detail,
    NSArray *out, NSArray *in, double limit, double incoming, double position) {
    SGStreamOverlap *o=choice.overlap;
    double pulse=SGDJSourcePulse(o), span=SGOverlapPlaybackSeconds(o);
    if (!(span>=20. && span<=32. && pulse>0. && fabs(SGDJTempoStep(o))>=log2(1.04) &&
          !o.beatmatched && o.speedA==1. && o.speedB==1. && !o.startB &&
          !o.verseExchange && !o.preparedPickupDelay && !o.delayedRelay && !o.echoLeadRelease &&
          ![choice.variant[@"filterStyleID"] intValue] && ![choice.variant[@"fxStyleID"] intValue] &&
          ![choice.variant[@"loopStyleID"] intValue] && [shape[@"smoothEQ"] boolValue] &&
          !shape[@"tailCandidate"] && ![shape[@"chorusReturn"] doubleValue] &&
          ![shape[@"phraseRelease"] doubleValue] &&
          ![detail[@"gapInBoth"] boolValue] && ![detail[@"hasEnergy"] boolValue] &&
          [shape[@"edgeCollision"] doubleValue]>=.30 && choice.vocalPenalty>=2. &&
          out.count>=2 && in.count>=2)) return nil;
    // A weak tag before the apparent intro or overlapping, unordered rows
    // cannot establish either a first pickup or a complete line ending.
    for (NSArray *rows in @[out,in]) {
        double previous=0.;
        for (NSDictionary *row in rows) {
            SGDJVoiceInterval v=SGDJReadInterval(row);
            if (!row[@"start"] || !(v.start>=previous && v.end>v.start && isfinite(v.end))) return nil;
            previous=v.end;
        }
    }
    SGDJVoiceInterval first=SGDJReadInterval(in[0]), second=SGDJReadInterval(in[1]);
    double pickup=first.start;
    if (!(pickup>=4. && pickup<.85*span && first.weight>=.4 && second.weight>=.4 &&
          first.hasDensity && first.density>=.15 && first.end-pickup>=.85 && first.end-pickup<=8. &&
          second.start-first.end<=2. && second.end-second.start>=.8)) return nil;
    double a=o.startA*.001, gap=fmin(.56,fmax(.38,.75*pulse)), best=INFINITY, release=0.;
    double returning=[shape[@"vocalReturn"] doubleValue];
    int offset=0;
    BOOL continuous=NO;
    for (NSUInteger i=1;i<out.count;++i) {
        SGDJVoiceInterval prev=SGDJReadInterval(out[i-1]), line=SGDJReadInterval(out[i]);
        double t=line.end-a, rest=i+1<out.count ? SGDJReadInterval(out[i+1]).start-line.end : INFINITY;
        if (!(prev.weight>=.4 && line.weight>=.4 && line.hasDensity && line.density>=.10 &&
              line.start-prev.end<=2. && line.end-line.start>=.85 && line.end-line.start<=8. &&
              t>=2. && t<span-1. && (rest>=gap+.10 || rest<=.025))) continue;
        // Prefer an actual rest. Joined lyric lines can still exchange at
        // their common boundary, but never claim a rest or authorize a fill.
        if (returning && fabs(t+rest-returning)>.005) continue;
        BOOL joined=rest<=.025;
        if (joined && !([out[i+1][@"weight"] doubleValue]>=.4 &&
                        [out[i+1][@"end"] doubleValue]-line.end>=.85)) continue;
        int shift=(int)llround((t+gap-pickup)*1000.);
        double moved=shift*.001, duration=span-moved;
        if (!(fabs(moved)<=5. && duration>=15. && duration<=31.99 && duration<=incoming-2. &&
              a+moved>=position+2.1 && pickup<=duration-1. && pickup>=.25*duration)) continue;
        double cost=(joined ? 12. : 0.)+fabs(moved)+.35*(span-t);
        if (cost>=best) continue;
        best=cost; offset=shift; release=t-moved; continuous=joined;
    }
    if (!(release>0.)) return nil;
    SGStreamOverlap *q=SGVocalRetime(o,o.startA+offset,o.startB,o.duration-offset,0,NO);
    if (!SGOverlapUsable(q,o.outURI,o.inURI,limit,incoming,position,NO,YES)) return nil;
    span=SGOverlapPlaybackSeconds(q);
    double bass=.5*(release+pickup), width=.30*(pickup-release);
    // Serialize explicit intervals so native smoothing cannot drag the
    // incoming kick forward or start fading a consonant before release.
    double times[]={0.,.32*release/span,.72*release/span,release/span,bass/span,
                    pickup/span,.5*(1.+pickup/span),1.};
    const double levels[]={0.,.13,.22,.29,.5,.76,.87,1.};
    const int edges[]={0,1,2,3,4,5,6,7};
    double gainA[8],gainB[8];
    for (int i=0;i<8;i++) {
        double trim=1.-.045*sin(levels[i]*M_PI);
        gainA[i]=cos(levels[i]*M_PI_2)*trim;
        gainB[i]=sin(levels[i]*M_PI_2)*trim;
    }
    gainA[7]=0.;
    NSMutableData *preset=[choice.preset.raw mutableCopy];
    SGPutMessage(preset,6,SGDJSegments(times,gainA,edges,7));
    SGPutMessage(preset,7,SGDJSegments(times,gainB,edges,7));
    double lowT[]={0.,(bass-width)/span,bass/span,(bass+width)/span,1.};
    double lowA[]={.5,.5,.36,.08,.08}, lowB[]={.08,.08,.36,.5,.5};
    double outT[]={0.,release/span,(release+(continuous ? .055 : width))/span,1.};
    double inT[]={0.,bass/span,(pickup-.045)/span,1.};
    double midA[]={.5,.5,.035,.035}, highA[]={.5,.5,.18,.18};
    double midB[]={.38,.38,.5,.5}, highB[]={.41,.41,.5,.5};
    NSMutableData *eqA=[NSMutableData data], *eqB=[NSMutableData data];
    SGPutMessage(eqA,1,SGDJSegments(lowT,lowA,edges,4));
    SGPutMessage(eqB,1,SGDJSegments(lowT,lowB,edges,4));
    SGPutMessage(eqA,2,SGDJSegments(outT,midA,edges,3));
    SGPutMessage(eqB,2,SGDJSegments(inT,midB,edges,3));
    SGPutMessage(eqA,3,SGDJSegments(outT,highA,edges,3));
    SGPutMessage(eqB,3,SGDJSegments(inT,highB,edges,3));
    SGPutMessage(preset,8,eqA); SGPutMessage(preset,9,eqB);
    NSDictionary *verified=SGAutoDJNativePresetVariants(preset,NO,0,NULL).firstObject;
    if (![verified[@"knownPreset"] boolValue] || ![verified[@"preset"] isEqual:preset] ||
        [verified[@"catalogueShapeOnly"] boolValue]) return nil;
    q.presentationShiftMs+=o.presentationShiftMs;
    q.incomingShiftMs=o.incomingShiftMs;
    choice.variant=verified;
    choice.overlap=q;
    return @{(continuous ? @"clubContinuousVocals" : @"clubBridge"):@YES,
        @"clubRelease":@(release),@"clubPickup":@(pickup),@"clubBass":@(bass),
        @"gainPolicy":@"phrase-power",@"gainHandoff":@(bass/span),@"smoothEQ":@YES,
        @"edgeCollision":@(SGEdgeClash(out,in,q.startA*.001,0.,1.,span))};
}

// On some chained recommendations the source is still timed from the
// player's original B entry. Audio from s seconds earlier on A then
// coincides with recipe time t. Project only private planning snapshots
// into that clock. Never edit cached analysis, seek the player, subtract
// the offset from the end cap, or apply it to the incoming song.
static NSArray *SGDJProjectedRows(NSArray *rows,double seconds) {
    if (!rows.count) return rows;
    NSMutableArray *copy=[NSMutableArray arrayWithCapacity:rows.count];
    for (id row in rows) {
        if ([row isKindOfClass:NSNumber.class]) {
            [copy addObject:@([row doubleValue]+seconds)];
        } else if ([row isKindOfClass:NSDictionary.class]) {
            NSMutableDictionary *shifted=[row mutableCopy];
            for (NSString *field in @[@"start",@"end",@"time"]) {
                NSNumber *t=shifted[field];
                if ([t isKindOfClass:NSNumber.class]) shifted[field]=@(t.doubleValue+seconds);
            }
            [copy addObject:shifted];
        }
    }
    return copy;
}
static NSDictionary *SGDJProjectedAnalysis(NSDictionary *map,double seconds) {
    if (!map.count) return map;
    NSMutableDictionary *copy=[map mutableCopy];
    for (NSString *key in @[@"barStarts",@"phraseStarts",@"sectionStarts",@"keyRanges",
             @"paceRanges",@"shortTermLoudness",@"vocalActivity",@"drumActivity",@"bassActivity"]) {
        NSArray *rows=map[key];
        if ([rows isKindOfClass:NSArray.class] && rows.count)
            copy[key]=SGDJProjectedRows(rows,seconds);
    }
    return copy;
}
static NSDictionary *SGMenuPlan(NSData *response, NSString *outURI, NSString *inURI,
    double outgoingSeconds, double incomingSeconds, double position, BOOL preferLong, BOOL fitQueue, double phraseLimit, int preparedBms, double earlierSeconds, BOOL prepareRelease) {
    if (![response isKindOfClass:NSData.class] || !response.length || response.length > 4*1024*1024 ||
        !SGAutoDJPairPreferenceKey(outURI,inURI) || [outURI isEqual:inURI] ||
        !isfinite(outgoingSeconds) || !isfinite(incomingSeconds) || !isfinite(position) ||
        outgoingSeconds<=0 || incomingSeconds<=0 || position<0 || position>=outgoingSeconds) return nil;
    SGStreamChoice *best=nil;
    NSData *sourceCue=nil;
    double top=-INFINITY;
    NSDictionary *profile=SGDJPairProfile(outURI,inURI);
    NSDictionary *mapA=SGAutoDJMusicMapForTrack(outURI,outgoingSeconds), *mapB=SGAutoDJMusicMapForTrack(inURI,incomingSeconds);
    NSArray *voicesA=SGVocalEvidence(SGVocalEvidence(SGVocalIntervals(outURI),mapA[@"vocals"]),SGSingVocalActivityForTrack(outURI,outgoingSeconds));
    NSArray *voicesB=SGVocalEvidence(SGVocalEvidence(SGVocalIntervals(inURI),mapB[@"vocals"]),SGSingVocalActivityForTrack(inURI,incomingSeconds));
    if (earlierSeconds>0.) {
        voicesA=SGDJProjectedRows(voicesA,earlierSeconds);
        mapA=SGDJProjectedAnalysis(mapA,earlierSeconds);
    }
    voicesA=SGDJIndexVoices(voicesA);
    voicesB=SGDJIndexVoices(voicesB);
    NSInteger maxStretch=SGAutoDJStretchPercent();
    BOOL adaptive=profile[@"recipe"] || voicesA.count || voicesB.count || (mapA.count && mapB.count) ||
        ![profile[@"style"] isEqual:@"Automatic"] || [profile[@"votes"] count];
    BOOL arrange=phraseLimit>0 && phraseLimit<=outgoingSeconds && !profile[@"recipe"];
    if (arrange) adaptive=YES;
    NSMutableDictionary *windows=arrange ? [NSMutableDictionary dictionary] : nil;
    BOOL allowEcho=arrange && ([profile[@"style"] isEqual:@"Echo Out"] ||
        (prepareRelease && [profile[@"style"] isEqual:@"Automatic"]));
    NSMutableDictionary *echoWindows=allowEcho ? [NSMutableDictionary dictionary] : nil;
    BOOL bestMatches=NO;
    int menuCount=0,menuMax=0;
    for (SGStreamChoice *c in SGParseResponse(response)) {
        if ([c.overlap.outURI isEqual:outURI] && [c.overlap.inURI isEqual:inURI]) {
            menuCount++; menuMax=MAX(menuMax,c.overlap.duration);
        }
        SGStreamOverlap *o=SGSourceSpeedIncoming(c.overlap);
        if (!o) continue;
        BOOL cut=c.preset.type==2 || c.preset.type==4;
        if (arrange) {
            if (cut || ![o.outURI isEqual:outURI] || ![o.inURI isEqual:inURI] ||
                !c.preset.raw.length || c.preset.presetID<=0 || (c.preset.type!=1 && c.preset.type!=3)) continue;
            id cached=windows[c.overlap.raw];
            if (!cached) {
                if (windows.count>=32) continue;
                cached=SGPhraseWindow(o,phraseLimit,incomingSeconds,position,profile,mapA,mapB,voicesA,voicesB,preparedBms) ?: NSNull.null;
                windows[c.overlap.raw]=cached;
            }
            if (cached==NSNull.null) continue;
            o=cached;
        }
        if (fitQueue) {
            // Preserve both source entry points. Only shorten an overlong
            // native blend, in complete four-bar phrases when synchronized.
            if (cut || o.duration<=2000 || o.duration>45000 || o.startA<0 || o.startB<0 ||
                o.startA/1000.<position+2. || !SGSpeed(o.speedA) || !SGSpeed(o.speedB)) continue;
            double rate=o.beatmatched ? o.speedA : 1.;
            double available=fmin((outgoingSeconds*1000.-o.startA)*fmin(1.,rate),
                (incomingSeconds*1000.-o.startB)*rate);
            if (!(available>=2000 && available<o.duration)) continue;
            int bars=0, span=(int)floor(available);
            if (o.beatmatched) {
                if (o.bars<8 || o.bars>128 || o.bars%4) continue;
                bars=4*(int)floor(available*o.bars/(4.*o.duration));
                if (bars<4) continue;
                span=(int)llround((double)o.duration*bars/o.bars);
            }
            if (span<2000 || span>available) continue;
            o=SGVocalRetime(o,o.startA,o.startB,span,bars,NO);
            if (!o) continue;
        }
        if (!c.preset.raw.length || c.preset.presetID<=0 || c.preset.type<1 || c.preset.type>4 ||
            ![o.outURI isEqual:outURI] || ![o.inURI isEqual:inURI] ||
            !SGOverlapUsable(o,outURI,inURI,outgoingSeconds,incomingSeconds,position,cut,YES) ||
            o.duration<2000 || (o.hasItemA && fabs(o.itemSpeedA-1.)>.001) ||
            (o.hasItemB && fabs(o.itemSpeedB-1.)>.001) ||
            (maxStretch && MAX(fabs(o.speedA-1.),fabs(o.speedB-1.))*100.>maxStretch+.001)) continue;
        int candidate=preferLong && !cut && o.beatmatched ? (o.bars>=16 ? 2 : o.bars>=8 ? 1 : 0) : 0;
        NSDictionary *native=SGAutoDJNativePresetVariants(c.preset.raw,o.beatmatched,o.bars,NULL).firstObject;
        if (![native[@"preset"] isEqual:c.preset.raw] || ![native[@"variant"] isEqual:@"native-original"]) continue;
        if (arrange && ![native[@"knownPreset"] boolValue]) continue;
        if (allowEcho && [native[@"catalogueShapeOnly"] boolValue] &&
            [native[@"volumeStyleID"] intValue]==7 &&
            ([native[@"eqStyleID"] intValue]==1 || [native[@"eqStyleID"] intValue]==4)) {
            SGStreamOverlap *echo=echoWindows[c.overlap.raw];
            if (!echo) {
                echo=SGDJEchoLead(o,voicesA,voicesB,phraseLimit,incomingSeconds,position);
                echoWindows[c.overlap.raw]=echo;
            }
            o=echo;
        }
        NSData *originalCue=c.overlap.raw;
        BOOL gridToBridge=arrange && c.overlap.beatmatched && !o.beatmatched;
        c.overlap=o;
        c.variant=native;
        o.contrast=SGMeasureContrast(o,mapA,mapB);
        c.tonalPenalty=o.contrast.tonal;
        c.vocalPenalty=SGVocalPhrasePenalty(o,voicesA,voicesB);
        SGDJFeatures f=SGDJFeaturesForChoice(c,voicesA,voicesB,mapB);
        double score=2.*candidate + SGDJAdjustment(f,profile,preferLong) +
            (preferLong && !cut ? .10*fmin(30.,f.span) : 0.) +
            SGStructureScore(o,mapA,mapB)-c.vocalPenalty-c.tonalPenalty-o.contrast.loudness-
            o.contrast.pace-20.*f.stretch-(isfinite(f.drift)?12.*f.drift:0.)-
            .15*fmin(30.,fmax(0.,outgoingSeconds-(o.startA+(double)o.duration)/1000.));
        if (arrange) {
            // The full overlap curve keeps both sources audible. A filtered
            // exchange separates a tempo change; preserve bass on a steady grid.
            BOOL steady=f.aligned && f.drift<=.15;
            int eq=[native[@"eqStyleID"] intValue],volume=[native[@"volumeStyleID"] intValue];
            if (gridToBridge) score-=5.;
            score+=volume==7 ? 3. : 0.;
            score+=eq==1 ? (steady ? 2. : 1.) : 0.;
            if ([native[@"filterStyleID"] intValue]) score-=2.5;
            if (steady && [profile[@"style"] isEqual:@"Bass Swap"] && eq==1) score+=4.;
            if ([native[@"fxStyleID"] intValue] && ![profile[@"style"] isEqual:@"Echo Out"]) score-=1.5;
            if (o.startB>12000 && !voicesB.count) score-=2.;
            if (o.startB<5000 && !voicesB.count) score+=.6;
        }
        // With no analysis or preference, keep Spotify's original tie order.
        if (!adaptive) score=preferLong && !cut ? 100.*candidate+f.span : 0.;
        if (!adaptive && best && (cut || !preferLong)) continue;
        BOOL matches=SGDJMatchesRequestedStyle(profile[@"style"],f,SGDJMixBeat(o));
        if (arrange && [profile[@"style"] isEqual:@"Long Blend"] && f.span>=19.999 && f.span<=32.001)
            matches=YES; // both word boundaries and the rendered span have already been checked
        if (matches && SGDJStemKind(profile[@"style"]) && ![profile[@"style"] isEqual:@"Mashup"]) {
            NSDictionary *analysis=SGDJDescribe(o,f,mapA,mapB,voicesA,voicesB);
            if ([profile[@"style"] isEqual:@"Double Drop"]) matches=[analysis[@"doubleDrop"] boolValue];
            else if ([profile[@"style"] isEqual:@"Hook Swap"]) matches=[analysis[@"hook"] boolValue];
            else matches=[analysis[@"voice"] doubleValue]>.25;
        }
        if (arrange && SGDJBusArrangement(profile[@"style"]) && f.span>=12. &&
            (![profile[@"style"] isEqual:@"Extended Mashup"] || f.span>=20.))
            matches=YES;
        if ([profile[@"recipe"] length] && [profile[@"recipe"] isEqual:SGRecipeSHA256(SGEncodedRecipe(c))]) {
            score+=10000.; matches=YES;
        }
        if (!isfinite(score) || (bestMatches && !matches) || (matches==bestMatches && score<=top)) continue;
        bestMatches=matches;
        top=score;
        sourceCue=originalCue;
        best=c;
    }
    if (!best) return nil;
    NSString *envelopeStyle=profile[@"style"];
    SGDJFeatures beforeEnvelope=SGDJFeaturesForChoice(best,voicesA,voicesB,mapB);
    NSMutableDictionary *detail=[SGDJDescribe(best.overlap,beforeEnvelope,mapA,mapB,voicesA,voicesB) mutableCopy];
    if (arrange && [envelopeStyle isEqual:@"Automatic"] &&
        (best.overlap.delayedRelay || [SGDJClassify(beforeEnvelope) isEqual:@"Vocal Handoff"])) envelopeStyle=@"Vocal Handoff";
    NSDictionary *shape=arrange ? SGPhraseEnvelope(best,voicesA,voicesB,envelopeStyle,
        prepareRelease && [profile[@"style"] isEqual:@"Automatic"],detail,mapB) : nil;
    if (shape && [envelopeStyle isEqual:@"Automatic"]) {
        NSDictionary *club=SGDJClubExchange(best,shape,detail,voicesA,voicesB,phraseLimit,incomingSeconds,position);
        if (club) {
            shape=club;
            best.overlap.contrast=SGMeasureContrast(best.overlap,mapA,mapB);
            best.tonalPenalty=best.overlap.contrast.tonal;
            best.vocalPenalty=SGVocalPhrasePenalty(best.overlap,voicesA,voicesB);
            SGDJFeatures final=SGDJFeaturesForChoice(best,voicesA,voicesB,mapB);
            detail=[SGDJDescribe(best.overlap,final,mapA,mapB,voicesA,voicesB) mutableCopy];
        }
    }
    // An entry in a partial word needs both gain segments. A grid
    // reply needs the independently timed EQ on both leads. Replan
    // without the preferred anchor if the exact preset cannot do it.
    if (best.overlap.echoLeadRelease && (![shape[@"tailApplied"] boolValue] ||
        ![shape[@"tailCandidate"] isEqual:@"Echo Out"] ||
        fabs([shape[@"tailRelease"] doubleValue]-best.overlap.echoLeadRelease)>.002)) return nil;
    if (best.overlap.delayedRelay && ![shape[@"vocalRelay"] boolValue]) return nil;
    BOOL missedReply=best.overlap.requiresGridReply &&
        (![shape[@"gridAnswer"] doubleValue] || ![shape[@"denseExchange"] boolValue] ||
         ![shape[@"smoothEQ"] boolValue]);
    if (preparedBms>=0 && (missedReply || (best.overlap.preparedPickupDelay>0. &&
        ![shape[@"preparedPickupDelay"] doubleValue])))
        return SGMenuPlan(response,outURI,inURI,outgoingSeconds,incomingSeconds,position,
                          preferLong,fitQueue,phraseLimit,-1,earlierSeconds,prepareRelease);
    NSData *recipe=SGEncodedRecipe(best);
    if (!recipe.length) return nil;
    SGStreamOverlap *o=best.overlap;
    double playback=SGOverlapPlaybackSeconds(o);
    SGAutoDJTechnique technique=SGChoiceTechnique(best);
    NSString *name=technique!=SGAutoDJTechniqueFallback ? @(SGAutoDJTechniqueName(technique)) :
        o.beatmatched ? @"native-beatmatch" : @"native-preset";
    NSMutableDictionary *plan=[@{@"recipe":[recipe base64EncodedStringWithOptions:0],
        @"technique":name,@"nativeRecipeTechnique":name,@"sourceCue":sourceCue,@"nativeRecipeTimingPolicy":sourceCue==o.raw ? @"spotify-original" : @"incoming-source-speed",
        @"recipeSHA256":SGRecipeSHA256(recipe),@"nativeResponseSHA256":SGRecipeSHA256(response),
        @"nativeTransitionRank":@(best.transitionRank),@"nativePresetRank":@(best.presetRank),
        @"menuCount":@(menuCount),@"menuMax":@(menuMax),@"nativeOriginal":@(sourceCue==o.raw),@"djMixCandidate":@YES,@"strategy":@"spotify-playlist",
        @"startAms":@(o.startA),@"startBms":@(o.startB),@"durationMs":@(o.duration),
        @"durationBars":@(o.bars),@"isBeatmatched":@(o.beatmatched),
        @"renderDurationSeconds":@(playback),@"incomingEndSourceSeconds":@(o.startB/1000.+playback*(o.beatmatched?o.speedB:1.)),
        @"speedA":@(o.speedA),@"speedB":@(o.speedB),@"presetID":@(best.preset.presetID),
        @"presetType":@(best.preset.type),@"effectVariant":@"native-original"} mutableCopy];
    if (bestMatches) plan[@"matchedPreference"]=profile[@"recipe"] ? @"Automatic" : profile[@"style"];
    plan[@"mixBeatSeconds"]=@(SGDJMixBeat(o));
    SGDJFeatures features=SGDJFeaturesForChoice(best,voicesA,voicesB,mapB);
    if (shape) {
        [detail addEntriesFromDictionary:shape];
        plan[@"effectVariant"]=@"phrase-power";
    }
    SGDJFrameLead(detail,o,voicesA,voicesB);
    if (earlierSeconds>0.) detail[@"earlierSourceSeconds"]=@(earlierSeconds);
    plan[@"dj"]=[detail copy];
    NSString *kind=o.delayedRelay ? @"Vocal Handoff" : SGDJClassify(features);
    NSString *requested=profile[@"style"];
    // A bus or separated-source effect is credited only after it actually runs.
    if (bestMatches && ![requested isEqual:@"Automatic"] && !SGDJKind(requested) &&
        (!arrange || !SGDJBusArrangement(requested) || SGDJMatchesRequestedStyle(requested,features,SGDJMixBeat(o))) &&
        (!SGDJStemKind(requested) || ([requested isEqual:@"Mashup"] && features.overlay))) kind=requested;
    plan[@"transitionStyle"]=kind;
    plan[@"selectionScore"]=@(top);
    if (o.hasBpmA && isfinite(o.bpmA)) plan[@"bpmA"]=@(o.bpmA);
    if (o.hasBpmB && isfinite(o.bpmB)) plan[@"bpmB"]=@(o.bpmB);
    for (NSString *key in @[@"effects",@"volumeStyleID",@"eqStyleID",@"filterStyleID",@"fxStyleID",@"loopStyleID",@"knownPreset"])
        if (best.variant[key]) plan[key]=best.variant[key];
    if (arrange) {
        plan[@"nativeRecipeTimingPolicy"]=o.beatmatched ? @"phrase-grid" : @"phrase-bridge";
        plan[@"requiresRecommendationQueueProof"]=@YES;
    }
    if (fitQueue) {
        plan[@"nativeRecipeTimingPolicy"]=@"queue-bounded-native-blend";
        plan[@"requiresRecommendationQueueProof"]=@YES;
    }
    return [plan copy];
}
NSDictionary *SGAutoDJSpotifyMenuPlan(NSData *response, NSString *outURI, NSString *inURI,
    double outgoingSeconds, double incomingSeconds, double position, BOOL preferLong) {
    return SGMenuPlan(response,outURI,inURI,outgoingSeconds,incomingSeconds,position,preferLong,NO,0.,-1,0.,NO);
}
NSDictionary *SGAutoDJPerformancePlan(NSData *response, NSString *outURI, NSString *inURI,
    double outgoingSeconds, double incomingSeconds, double presentationLimit, double position, BOOL preferLong) {
    return SGAutoDJPerformancePlanForPreparedEntry(response,outURI,inURI,outgoingSeconds,incomingSeconds,
        presentationLimit,position,preferLong,nil);
}
NSDictionary *SGAutoDJPerformancePlanForPreparedEntry(NSData *response, NSString *outURI, NSString *inURI,
    double outgoingSeconds, double incomingSeconds, double presentationLimit, double position, BOOL preferLong,
    NSNumber *preparedEntryMs) {
    return SGAutoDJPerformancePlanForSourceClock(response,outURI,inURI,outgoingSeconds,incomingSeconds,
        presentationLimit,position,preferLong,preparedEntryMs,0.);
}
NSDictionary *SGAutoDJPerformancePlanForSourceClock(NSData *response, NSString *outURI, NSString *inURI,
    double outgoingSeconds, double incomingSeconds, double presentationLimit, double position, BOOL preferLong,
    NSNumber *preparedEntryMs, double earlierSeconds) {
    return SGAutoDJPerformancePlanForPlayback(response,outURI,inURI,outgoingSeconds,incomingSeconds,
        presentationLimit,position,preferLong,preparedEntryMs,earlierSeconds,NO);
}
NSDictionary *SGAutoDJPerformancePlanForPlayback(NSData *response, NSString *outURI, NSString *inURI,
    double outgoingSeconds, double incomingSeconds, double presentationLimit, double position, BOOL preferLong,
    NSNumber *preparedEntryMs, double earlierSeconds, BOOL prepareRelease) {
    if (!isfinite(presentationLimit) || presentationLimit<=0 || presentationLimit>outgoingSeconds) return nil;
    double prepared=[preparedEntryMs isKindOfClass:NSNumber.class] ? preparedEntryMs.doubleValue : -1.;
    int preparedMs=isfinite(prepared) && prepared>=0. && prepared<=35000. &&
        prepared==floor(prepared) && prepared*.001+14.<=incomingSeconds ? (int)prepared : -1;
    NSDictionary *profile=SGDJPairProfile(outURI,inURI);
    if (profile[@"recipe"] || (!preferLong && [profile[@"style"] isEqual:@"Automatic"])) return nil;
    // The writer needs the same amount of headroom even when a player
    // promotes early. Never make a late cue eligible by shifting its floor.
    if (!(isfinite(earlierSeconds) && earlierSeconds>=2. && earlierSeconds<=30. &&
          presentationLimit-earlierSeconds>=35. && position>=0.)) earlierSeconds=0.;
    return SGMenuPlan(response,outURI,inURI,outgoingSeconds,incomingSeconds,position+earlierSeconds,
        preferLong,NO,presentationLimit,preparedMs,earlierSeconds,prepareRelease);
}
NSDictionary *SGAutoDJQueuedMenuPlan(NSData *response, NSString *outURI, NSString *inURI,
    double outgoingSeconds, double incomingSeconds, double position) {
    return SGMenuPlan(response,outURI,inURI,outgoingSeconds,incomingSeconds,position,YES,YES,0.,-1,0.,NO);
}

static NSString *SGTrackIDFromURI(NSString *uri) {
    if (![uri isKindOfClass:NSString.class]) return nil;
    NSString *prefix = @"spotify:track:";
    if ([uri hasPrefix:prefix]) return [uri substringFromIndex:prefix.length];
    return nil;
}
// Timed lyric lines are evidence that a sung phrase occupies a source interval. Word-timed
// intervals are explicit; line-timed intervals use estimated word placement, so they count at
// half weight. Static/untimed lyrics never become vocal evidence.
static NSArray<NSDictionary *> *SGVocalIntervals(NSString *uri) {
    NSString *trackID = SGTrackIDFromURI(uri);
    return trackID ? SGKaraokeVocalPhrasesSnapshotForTrack(trackID) ?: @[] : @[];
}
static NSArray *SGVocalEvidence(NSArray *lyrics, NSArray *model) {
    if (!model.count) return lyrics;
    if (!lyrics.count) return model;
    NSMutableArray *lines = [lyrics mutableCopy];
    for (NSDictionary *activity in model) {
        double start = [activity[@"start"] doubleValue], end = [activity[@"end"] doubleValue];
        // Subtract timed lines from the estimate. Keep additional model coverage
        // around them without scoring a sung phrase twice.
        NSMutableArray *gaps = [NSMutableArray arrayWithObject:@[@(start), @(end)]];
        NSUInteger lineIndex=0;
        for (NSDictionary *line in lyrics) {
            NSUInteger index=lineIndex++;
            double a = [line[@"start"] doubleValue], b = [line[@"end"] doubleValue];
            if (a >= end || b <= start) continue;
            if ([activity[@"prominence"] doubleValue]>[lines[index][@"prominence"] doubleValue]) {
                NSMutableDictionary *strong=[lines[index] mutableCopy];
                strong[@"prominence"]=activity[@"prominence"];
                lines[index]=strong;
            }
            NSMutableArray *remaining = [NSMutableArray array];
            for (NSArray *gap in gaps) {
                double lo = [gap[0] doubleValue], hi = [gap[1] doubleValue];
                if (b <= lo || a >= hi) { [remaining addObject:gap]; continue; }
                if (a > lo) [remaining addObject:@[@(lo),@(a)]];
                if (b < hi) [remaining addObject:@[@(b),@(hi)]];
            }
            gaps = remaining;
            if (!gaps.count) break;
        }
        for (NSArray *gap in gaps) {
            NSMutableDictionary *extra=[activity mutableCopy];
            extra[@"start"]=gap[0]; extra[@"end"]=gap[1];
            [lines addObject:extra];
        }
    }
    return lines;
}
// The map holds one source-clock bin per measured second. Split at weak bins
// or missing coverage, and never extend the estimate beyond either recording.
static NSArray *SGSampledVocalIntervals(NSArray *samples, double duration) {
    NSMutableArray *lines=[NSMutableArray array];
    for (NSDictionary *sample in samples) {
        NSNumber *level=sample[@"value"], *time=sample[@"time"];
        if (![level isKindOfClass:NSNumber.class] || ![time isKindOfClass:NSNumber.class] ||
            !isfinite(time.doubleValue) || time.doubleValue<0 || time.doubleValue>=duration ||
            !(level.doubleValue>=.30 && level.doubleValue<=1.)) continue;
        double start=floor(time.doubleValue), end=fmin(duration,start+1.);
        NSDictionary *last=lines.lastObject;
        // Keep the weight continuous through quieter syllables; only merge
        // equal-confidence bins so a single loud note cannot inflate a phrase.
        double weight=level.doubleValue*.85;
        if (last && [last[@"end"] doubleValue]==start && fabs([last[@"weight"] doubleValue]-weight)<.015)
            lines[lines.count-1]=@{@"start":last[@"start"],@"end":@(end),@"weight":last[@"weight"]};
        else [lines addObject:@{@"start":@(start),@"end":@(end),@"weight":@(weight)}];
    }
    return lines;
}
static double SGVocalPhrasePenalty(SGStreamOverlap *o, NSArray<NSDictionary *> *outLines,
                                   NSArray<NSDictionary *> *inLines) {
    const double endA = (o.startA + (double)o.duration) / 1000.0;
    const double startB = o.startB / 1000.0;
    double penalty=0.;
    const SGDJVoiceInterval *out=SGDJIntervals(outLines), *in=SGDJIntervals(inLines);
    NSUInteger n=outLines.count, m=inLines.count;
    for (NSUInteger i=0;i<n;++i) {
        SGDJVoiceInterval x=out ? out[i] : SGDJReadInterval(outLines[i]);
        if (x.start<endA && x.end>endA)
            penalty+=(8+3*x.prominence+2*x.density)*x.weight;
    }
    for (NSUInteger j=0;j<m;++j) {
        SGDJVoiceInterval x=in ? in[j] : SGDJReadInterval(inLines[j]);
        if (x.start<startB && x.end>startB)
            penalty+=(8+3*x.prominence+2*x.density)*x.weight;
    }
    // Compare the audible portions in elapsed mix time; source clocks can advance
    // at different speeds. Ignore lyric intervals outside either deck's overlap.
    const double speedA = o.beatmatched ? o.speedA : 1.0;
    const double speedB = o.beatmatched ? o.speedB : 1.0;
    const double startA = o.startA / 1000.0;
    const double duration = SGOverlapPlaybackSeconds(o);
    // When a sustained note is followed by a verified echo release,
    // the lead band of A is already closed for its later phrases. Keep
    // the source edge penalties, but score only the actual lead overlap.
    const double leadEnd=o.echoLeadRelease>0. ? fmin(duration,o.echoLeadRelease+.075) : duration;
    double clashSeconds = 0;
    for (NSUInteger i=0;i<n;++i) {
        SGDJVoiceInterval x=out ? out[i] : SGDJReadInterval(outLines[i]);
        double low=fmax(0.,(x.start-startA)/speedA);
        double high=fmin(leadEnd,(x.end-startA)/speedA);
        if (high<=low) continue;
        for (NSUInteger j=0;j<m;++j) {
            SGDJVoiceInterval y=in ? in[j] : SGDJReadInterval(inLines[j]);
            double begin=fmax(low,(y.start-startB)/speedB);
            double end=fmin(high,(y.end-startB)/speedB);
            if (end<=begin) continue;
            double intensity=1.+.35*(x.prominence+y.prominence)+.2*(x.density+y.density);
            clashSeconds+=(end-begin)*intensity*fmin(x.weight,y.weight);
        }
    }
    penalty += 4 * fmin(duration, clashSeconds);
    return penalty;
}

// Markers are sorted source seconds from the matched track. Look up the nearest
// native downbeat, phrase or section landmark without changing the recipe bytes.
static double SGNearLandmark(NSArray<NSNumber *> *seconds, double cue, double tolerance) {
    NSUInteger lo = 0, hi = seconds.count;
    while (lo < hi) {
        NSUInteger mid = lo + (hi-lo)/2;
        if (seconds[mid].doubleValue < cue) lo = mid+1; else hi = mid;
    }
    double distance = INFINITY;
    if (lo < seconds.count) distance = fabs(seconds[lo].doubleValue-cue);
    if (lo) distance = fmin(distance, fabs(seconds[lo-1].doubleValue-cue));
    return fmax(0., 1.-distance/tolerance);
}
static double SGDeckBoundary(NSDictionary *map, double t, double bpm, BOOL beatmatched) {
    if (!map) return 0;
    double tolerance = bpm >= 40 && bpm <= 240 ? fmin(.22, fmax(.09, 18./bpm)) : .15;
    double phrase = SGNearLandmark(map[@"phraseStarts"],t,tolerance);
    double section = SGNearLandmark(map[@"sectionStarts"],t,tolerance);
    double bar = beatmatched ? SGNearLandmark(map[@"barStarts"],t,tolerance) : 0;
    return fmax(4.*section, fmax(3.*phrase, bar));
}
static double SGStructureScore(SGStreamOverlap *o, NSDictionary *outMap, NSDictionary *inMap) {
    if (!outMap && !inMap) return 0;
    double a = o.startA/1000., b = o.startB/1000.;
    double aEnd = a+o.duration/1000.;
    double bEnd = b+SGOverlapPlaybackSeconds(o)*(o.beatmatched ? o.speedB : 1.);
    // Either begin laying in B on the boundary or let B take over at the
    // next boundary. Compare both decks at the SAME elapsed instant.
    double outStart = SGDeckBoundary(outMap,a,o.bpmA,o.beatmatched);
    double inStart = SGDeckBoundary(inMap,b,o.bpmB,o.beatmatched);
    double outEnd = SGDeckBoundary(outMap,aEnd,o.bpmA,o.beatmatched);
    double inEnd = SGDeckBoundary(inMap,bEnd,o.bpmB,o.beatmatched);
    double entry = 1.5*fmin(outStart,inStart) + .5*fmax(outStart,inStart);
    double handoff = 1.5*fmin(outEnd,inEnd) + .5*fmax(outEnd,inEnd);
    return fmax(entry,handoff);
}
// Return the first row strictly after a source-clock time in a sorted series.
static NSUInteger SGAfterTime(NSArray *rows, NSString *key, double time) {
    NSUInteger lo = 0, hi = rows.count;
    while (lo < hi) {
        NSUInteger mid = lo+(hi-lo)/2;
        if ([rows[mid][key] doubleValue] <= time) lo=mid+1; else hi=mid;
    }
    return lo;
}
static const double SGStrongEnergyStep = .72;

// Corroborate a file's global tempo with the two bars nearest the actual
// source cue. Bar duration alone would assume a meter (or an octave).
static double SGLocalGridBPM(NSDictionary *map, double time) {
    double nominal = [map[@"bpm"] doubleValue];
    NSArray<NSNumber *> *bars = map[@"barStarts"];
    if (!(nominal >= 40 && nominal <= 240) || bars.count < 3) return NAN;
    NSUInteger lo = 0, hi = bars.count;
    while (lo < hi) {
        NSUInteger mid = lo+(hi-lo)/2;
        if (bars[mid].doubleValue < time) lo=mid+1; else hi=mid;
    }
    NSUInteger center = MIN(MAX(lo,1u),bars.count-2);
    double t0 = bars[center-1].doubleValue, t1 = bars[center].doubleValue, t2 = bars[center+1].doubleValue;
    if (time < t0-(t1-t0) || time > t2+(t2-t1) || t1 <= t0 || t2 <= t1 ||
        fabs(log((t2-t1)/(t1-t0))) > log(1.04)) return NAN;
    double local = 480./(t2-t0);
    // Meter need not be four: 3/4 or changing meter won't masquerade as a
    // 4/4 reading. Half/double detector interpretations use the same pulse.
    SGAutoDJTempoMatch comparison;
    if (!SGAutoDJCompareTempos((SGAutoDJTempo){nominal,SGAutoDJBeatsPerMinute},
        (SGAutoDJTempo){local,SGAutoDJBeatsPerMinute},log(1.04),&comparison) ||
        comparison.relationship == SGAutoDJTempoIncompatible) return NAN;
    return local*comparison.secondTempoScale;
}

// Keep the native pair identity and source cues. Speeds 6/7 are the individual
// deck rates during overlap. Item playback speeds 18/19 remain untouched.
static SGStreamOverlap *SGSharedPulse(SGStreamOverlap *o, double bpmA, double bpmB, NSInteger cap,
                                     int bars, NSData *geometry) {
    SGAutoDJTempoMatch match;
    double limit=1.+(cap ? cap : 5)/100.;
    if (!geometry || bpmA<40 || bpmA>240 || bpmB<40 || bpmB>240 ||
        !SGAutoDJCompareTempos((SGAutoDJTempo){bpmA,SGAutoDJBeatsPerMinute},
            (SGAutoDJTempo){bpmB,SGAutoDJBeatsPerMinute},2.*log(limit),&match) ||
        match.relationship==SGAutoDJTempoIncompatible) return nil;
    double normalizedB=bpmB*match.secondTempoScale;
    double rates[]={normalizedB/bpmA,1.};
    if (rates[0] > limit+1e-6 || rates[0] < 1./limit-1e-6) return nil;
    // A provider beat grid is necessary for native cues. A locally constructed
    // grid below supplies independently measured downbeats on both recordings.
    if (o.beatmatched && fabs(o.duration*bpmA/60000.-4.*bars)>.20) return nil;
    SGWire reader=SGReader(geometry); SGField f; NSUInteger start=0;
    NSMutableData *raw=[NSMutableData data];
    while (SGNext(&reader,&f)) {
        if (!(f.number>=6 && f.number<=9) && f.number!=16 && f.number!=17)
            [raw appendBytes:reader.bytes+start length:reader.cursor-start];
        start=reader.cursor;
    }
    if (reader.bad) return nil;
    unsigned numbers[]={6,7,16,17};
    float values[]={(float)rates[0],(float)rates[1],(float)bpmA,(float)bpmB};
    for (unsigned i=0;i<4;i++) {
        uint32_t bits; memcpy(&bits,&values[i],sizeof(bits)); bits=CFSwapInt32HostToLittle(bits);
        SGPutVarint(raw,(numbers[i]<<3)|5); [raw appendBytes:&bits length:sizeof(bits)];
    }
    SGPutVarint(raw,8<<3); SGPutVarint(raw,bars);
    SGPutVarint(raw,9<<3); SGPutVarint(raw,1);
    return SGParseOverlap(raw);
}

static double SGNearestBar(NSArray<NSNumber *> *markers, double target, double tolerance) {
    double best=NAN,distance=tolerance;
    for (NSNumber *n in markers) {
        double t=n.doubleValue;
        if (t>target+tolerance) break;
        if (t>=0 && fabs(t-target)<=distance) { best=t; distance=fabs(t-target); }
    }
    return best;
}

static BOOL SGMeasuredBarsAlign(NSArray *markers, double start, double period, int bars) {
    double squaredError=0;
    for (int j=0;j<=bars;j++) {
        double target=start+j*period;
        double limit=(j==0 || j==bars) ? .045 : .075;
        double measured=SGNearestBar(markers,target,limit+1e-9);
        if (!isfinite(measured)) return NO;
        double error=measured-target;
        squaredError+=error*error;
    }
    return squaredError/(bars+1)<=.045*.045+1e-12;
}

// When Spotify offers only a plain fade, derive one extra mix from the exact
// local recordings if both beat grids span the whole phrase. The native
// alternative stays available to the normal source/queue validation below.
static SGStreamChoice *SGMappedPhrase(SGStreamChoice *c, NSDictionary *mapA, NSDictionary *mapB,
                                     NSInteger cap, double earliest, double durationB) {
    SGStreamOverlap *o=c.overlap;
    if (o.beatmatched || c.preset.type!=1 || c.preset.presetID!=1 || o.duration<2000 ||
        fabs(o.speedA-1.)>.001 || fabs(o.speedB-1.)>.001 || !mapA || !mapB) return nil;
    NSArray *barsA=mapA[@"barStarts"], *barsB=mapB[@"barStarts"];
    double end=SGNearestBar(barsA,(o.startA+(double)o.duration)/1000.,1.);
    double beginB=SGNearestBar(barsB,o.startB/1000.,1.);
    if (!isfinite(end)||!isfinite(beginB)) return nil;
    double a=SGLocalGridBPM(mapA,end), b=SGLocalGridBPM(mapB,beginB);
    if (!isfinite(a)||!isfinite(b)) return nil;
    for (int bars=8;bars>=4;bars/=2) {
        double length=bars*240./a, start=end-length;
        SGAutoDJTempoMatch direct;
        if (!SGAutoDJCompareTempos((SGAutoDJTempo){a,SGAutoDJBeatsPerMinute},
                (SGAutoDJTempo){b,SGAutoDJBeatsPerMinute},2.*log(1.+(cap ? cap : 5)/100.),&direct) ||
            direct.relationship==SGAutoDJTempoIncompatible) continue;
        int incomingBars=(int)llround(bars/direct.secondTempoScale);
        if (start<earliest || beginB+incomingBars*240./b>durationB || end>INT32_MAX/1000. ||
            beginB>INT32_MAX/1000. || length>32.) continue;
        if (!SGMeasuredBarsAlign(barsA,start,240./a,bars) ||
            !SGMeasuredBarsAlign(barsB,beginB,240./b,incomingBars)) continue;
        NSData *geometry=SGRewriteVarintGeometry(o.raw,(int32_t)llround(start*1000.),
            (int32_t)llround(beginB*1000.),(int32_t)llround(length*1000.));
        SGStreamOverlap *overlap=SGSharedPulse(o,a,b,cap,bars,geometry);
        if (!overlap) continue;
        // Native catalogue preset 2, type 3 is the full-overlap beat blend.
        const uint8_t fullBlend[]={8,2,16,3};
        SGStreamChoice *result=[SGStreamChoice new];
        result.overlap=overlap;
        result.preset=SGParsePreset([NSData dataWithBytes:fullBlend length:sizeof(fullBlend)]);
        result.transitionRank=c.transitionRank; result.presetRank=c.presetRank;
        result.transitionScore=c.transitionScore; result.presetScore=c.presetScore;
        return result;
    }
    return nil;
}

static BOOL SGCueTempoAgrees(double local, double native) {
    SGAutoDJTempoMatch match;
    return SGAutoDJCompareTempos((SGAutoDJTempo){local,SGAutoDJBeatsPerMinute},
        (SGAutoDJTempo){native,SGAutoDJBeatsPerMinute},log(1.04),&match) && match.relationship != SGAutoDJTempoIncompatible;
}
static NSDictionary *SGTempoBridge(SGStreamOverlap *o, NSArray<SGStreamChoice *> *native,
                                    NSDictionary *outMap, NSDictionary *inMap) {
    if (fabs(o.contrast.energyStep) >= SGStrongEnergyStep && SGOverlapPlaybackSeconds(o) > 8.) return nil;
    double a = SGLocalGridBPM(outMap,o.startA/1000.), b = SGLocalGridBPM(inMap,o.startB/1000.);
    BOOL localA = isfinite(a), localB = isfinite(b);
    if (!localA || !localB) {
        if (!o.hasBpmA || !o.hasBpmB || !(o.bpmA >= 40 && o.bpmA <= 240 && o.bpmB >= 40 && o.bpmB <= 240)) return nil;
        NSDictionary *span = SGPhraseSourceSpanEvidence(o);
        BOOL supported = span && [span[@"outgoingBeatError"] doubleValue] <= .2 &&
            [span[@"incomingBeatError"] doubleValue] <= .2 && SGEstimatedBeatDrift(o) <= .25;
        for (SGStreamChoice *c in native) {
            SGStreamOverlap *other = c.overlap;
            if (!other.hasBpmA || !other.hasBpmB || !(other.bpmA > 0 && other.bpmB > 0) ||
                fabs(log(other.bpmA/o.bpmA)) > log(1.01) || fabs(log(other.bpmB/o.bpmB)) > log(1.01)) return nil;
            // An alternate preset on the same geometry adds no tempo evidence.
            if (other.startA != o.startA || other.startB != o.startB || other.duration != o.duration) supported = YES;
        }
        if (!supported) return nil;
        if (!localA) a = o.bpmA;
        if (!localB) b = o.bpmB;
    }
    // Never override a native cue whose stated tempo contradicts the local
    // bar measurements; these may be different recordings or variable tempo.
    if ((localA && o.hasBpmA && !SGCueTempoAgrees(a,o.bpmA)) ||
        (localB && o.hasBpmB && !SGCueTempoAgrees(b,o.bpmB))) return nil;
    SGAutoDJTempoMatch comparison;
    if (!SGAutoDJCompareTempos((SGAutoDJTempo){a,SGAutoDJBeatsPerMinute},
        (SGAutoDJTempo){b,SGAutoDJBeatsPerMinute},log(1.16),&comparison)) return nil;
    b *= comparison.secondTempoScale;
    if (b/a < 1.015 || b/a > 1.16) return nil;
    return @{@"outgoingBPM":@(a),@"incomingBPM":@(b),
        @"tempoEvidence":localA && localB ? @"local-bar-grids" : (localA || localB ? @"local-and-native-grids" : @"native-cues")};
}
static NSDictionary *SGRangeAt(NSArray *rows, double time) {
    NSUInteger i = SGAfterTime(rows,@"start",time);
    NSDictionary *row = i ? rows[i-1] : nil;
    return row && time < [row[@"end"] doubleValue] ? row : nil;
}
static double SGNearbySample(NSArray *rows, double t) {
    NSUInteger i = SGAfterTime(rows,@"time",t);
    NSDictionary *before = i ? rows[i-1] : nil, *after = i < rows.count ? rows[i] : nil;
    NSDictionary *nearest = !before || (after && [after[@"time"] doubleValue]-t < t-[before[@"time"] doubleValue]) ? after : before;
    NSNumber *value = nearest[@"value"];
    // A ~1 Hz snapshot can support a nearby point, never an unmeasured gap.
    return value && fabs([nearest[@"time"] doubleValue]-t) <= .8 ? [value doubleValue] : NAN;
}
static double SGLoudnessAt(NSArray *rows, double time) {
    double lufs = SGNearbySample(rows,time);
    return lufs > -60 && lufs <= 6 ? lufs : NAN;
}
static double SGMeasuredGrooveScore(NSDictionary *map,double cue,BOOL intro,double duration) {
    if (!map) return 0;
    double edgeSpan=intro ? cue : duration-cue;
    if (edgeSpan<6 || edgeSpan>32 || !isfinite(edgeSpan)) return 0;
    NSArray *loud=map[@"shortTermLoudness"], *drums=map[@"drumActivity"];
    double score=0;
    for (int i=0;i<3;i++) {
        double groove=cue+(intro?1:-1)*(.5+i);
        double sparse=intro ? cue*(i+.5)/3 : cue+edgeSpan*(i+.5)/3;
        double a=SGLoudnessAt(loud,groove), q=SGLoudnessAt(loud,sparse);
        double d=SGNearbySample(drums,groove), sparseDrums=SGNearbySample(drums,sparse);
        if (!isfinite(a)||!isfinite(q)||!isfinite(d)||!isfinite(sparseDrums)) return 0;
        double drumContrast=fmax(0.,fmin(1.,(d-sparseDrums)/.25));
        double loudnessContrast=fmax(0.,fmin(1.,(a-q)/8.));
        score+=drumContrast*loudnessContrast;
    }
    return score;
}
// Encode one normalized segment of the native AutomationCurves message.
static NSData *SGShapeCurve(const double *times,const double *levels,NSUInteger count) {
    NSMutableData *segment=[NSMutableData data], *curves=[NSMutableData data];
    for (NSUInteger i=0;i<count;i++) {
        NSMutableData *point=[NSMutableData data];
        SGPutDouble(point,1,times[i]); SGPutDouble(point,2,levels[i]);
        SGPutMessage(segment,1,point);
    }
    SGPutDouble(segment,2,0); SGPutDouble(segment,3,1);
    SGPutMessage(curves,1,segment);
    return curves;
}

// A single smoothed control polygon can bleed both rappers into the
// next line even when its control points sit 380 ms apart. Split only
// the competing midrange into explicit continuous intervals. Gain,
// treble, bass and the full source windows keep their original clocks.
static NSData *SGDJLeadCurve(const double *t,const double *v) {
    if (!(t[2]>0. && t[2]<t[3] && t[3]<t[4] && t[4]<1.) ||
        v[0]!=v[1] || v[1]!=v[2] || v[4]!=v[5] || v[5]!=v[6]) return SGShapeCurve(t,v,7);
    const int edge[]={0,2,3,4,6};
    return SGDJSegments(t,v,edge,4);
}

static NSData *SGDJSegments(const double *t,const double *v,const int *edge,int count) {
    NSMutableData *curves=[NSMutableData data];
    for (int i=0;i<count;i++) {
        NSMutableData *segment=[NSMutableData data];
        int from=edge[i],to=edge[i+1];
        for (int j=0;j<2;j++) {
            NSMutableData *point=[NSMutableData data];
            SGPutDouble(point,1,j);
            SGPutDouble(point,2,v[j?to:from]);
            SGPutMessage(segment,1,point);
        }
        SGPutDouble(segment,2,t[from]); SGPutDouble(segment,3,t[to]);
        SGPutMessage(curves,1,segment);
    }
    return curves;
}

// FilterCurveOverrides in transition.proto has cutoff at 1 and resonance at 2.
static NSData *SGGentleFilter(double center, BOOL outgoing) {
    double t[]={0,center*.65,center,center+(1-center)*.65,1};
    double cutoffOut[]={.5,.5,.60,.70,.74}, cutoffIn[]={.63,.60,.54,.5,.5};
    double resonance[]={.5,.5,.54,.51,.5};
    NSMutableData *filter=[NSMutableData data];
    SGPutMessage(filter,1,SGShapeCurve(t,outgoing?cutoffOut:cutoffIn,5));
    SGPutMessage(filter,2,SGShapeCurve(t,resonance,5));
    return filter;
}

// Both recordings must identify the same downbeat on their own source clocks.
// Preserve any explicit Spotify override by admitting only catalogue-only presets.
static NSDictionary *SGShapeSelectedHandoff(SGStreamChoice *choice,NSDictionary *outMap,NSDictionary *inMap, NSArray *outVocals, NSArray *inVocals) {
    SGStreamOverlap *o=choice.overlap;
    if (choice.mismatchEchoBridge && ![choice.variant[@"filterStyleID"] unsignedIntValue]) {
        // The echo variant may explicitly set filter style NONE. Replace that
        // single field and retain the source's echo preset and 1x geometry.
        NSData *source=choice.variant[@"preset"];
        SGWire reader=SGReader(source); SGField field; NSUInteger start=0;
        NSMutableData *preset=[NSMutableData data];
        while (SGNext(&reader,&field)) {
            if (field.number!=5) [preset appendBytes:reader.bytes+start length:reader.cursor-start];
            start=reader.cursor;
        }
        if (reader.bad) return nil;
        const uint8_t filterOutStyle[]={8,6};
        SGPutMessage(preset,5,[NSData dataWithBytes:filterOutStyle length:sizeof(filterOutStyle)]);
        SGPutMessage(preset,10,SGGentleFilter(.62,YES));
        NSMutableDictionary *variant=[choice.variant mutableCopy];
        variant[@"preset"]=preset; variant[@"filterStyleID"]=@6;
        for (NSString *key in @[@"effects",@"outgoingOnlyEffects"])
            variant[key]=@([variant[key] unsignedIntValue]|SGAutoDJEffectFilter);
        choice.variant=variant;
        return @{@"outgoingEchoFilterBridge":@YES};
    }
    if (!o.beatmatched || o.bars<4 || ![choice.variant[@"catalogueShapeOnly"] boolValue] ||
        ![choice.variant[@"knownPreset"] boolValue] || !([choice.variant[@"effects"] unsignedIntValue]&SGAutoDJEffectEQ)) return nil;
    NSDictionary *span=SGPhraseSourceSpanEvidence(o);
    if (!span || ![span[@"interDeckDriftBeats"] isKindOfClass:NSNumber.class] ||
        [span[@"interDeckDriftBeats"] doubleValue]>.25 || [span[@"outgoingBeatError"] doubleValue]>.2 ||
        [span[@"incomingBeatError"] doubleValue]>.2) return nil;
    const double a=o.startA/1000., b=o.startB/1000., length=o.duration/1000.;
    const double incomingLength=length*o.speedB/o.speedA;
    if (!(length>0 && incomingLength>0)) return nil;
    double target=.5-.12*fmax(-1.,fmin(1.,o.contrast.energyStep));
    double handoff=NAN;
    for (NSNumber *marker in outMap[@"barStarts"]) {
        double f=(marker.doubleValue-a)/length;
        if (f>.75) break;
        if (f<.25 || (isfinite(handoff) && fabs(f-target)>=fabs(handoff-target))) continue;
        if (SGNearLandmark(inMap[@"barStarts"],b+f*incomingLength,.04)>0) handoff=f;
    }
    double vocalOnset=NAN;
    for (NSDictionary *line in inVocals) {
        double fraction=([line[@"start"] doubleValue]-b)/incomingLength;
        if (fraction<=0 || fraction>=.95 || [line[@"weight"] doubleValue]<=0) continue;
        double outTime=a+fraction*length;
        for (NSDictionary *outLine in outVocals) {
            if ([outLine[@"weight"] doubleValue]>0 && [outLine[@"start"] doubleValue]<outTime+.5 &&
                [outLine[@"end"] doubleValue]>outTime) {
                if (!isfinite(vocalOnset) || fraction<vocalOnset) vocalOnset=fraction;
                break;
            }
        }
    }
    if (!isfinite(handoff) && !isfinite(vocalOnset)) return nil;
    BOOL measuredHandoff=isfinite(handoff);
    if (!measuredHandoff) handoff=.5;
    double width=fmin(.16,60./o.bpmA/length);
    double times[]={0,handoff-width,handoff,handoff+width,1};
    double lowA[]={.5,.5,0,0,0}, lowB[]={0,0,0,.5,.5};
    NSMutableData *outEQ=[NSMutableData data],*inEQ=[NSMutableData data];
    SGPutMessage(outEQ,1,SGShapeCurve(times,lowA,5)); SGPutMessage(inEQ,1,SGShapeCurve(times,lowB,5));
    NSMutableData *preset=[choice.variant[@"preset"] mutableCopy];
    if (measuredHandoff) { SGPutMessage(preset,8,outEQ); SGPutMessage(preset,9,inEQ); }
    // Keep endpoints at unity on the solo deck. At overlap midpoint attenuate
    // only the louder deck, by at most 3 dB with agreement at two samples.
    double correction=0;
    double delta[2];
    for (int j=0;j<2;j++) {
        double f=handoff+(j ? width : -width);
        delta[j]=SGLoudnessAt(outMap[@"shortTermLoudness"],a+f*length)-
                 SGLoudnessAt(inMap[@"shortTermLoudness"],b+f*incomingLength);
    }
    if (isfinite(delta[0]) && isfinite(delta[1]) && delta[0]*delta[1]>0) {
        correction=copysign(fmin(3.,fmin(fabs(delta[0]),fabs(delta[1]))),delta[0]);
    }
    const double direction=o.contrast.hasEnergy ? fmax(-1.,fmin(1.,o.contrast.energyStep)) : 0.;
    double gain=pow(10.,-fabs(correction)/20.);
    // Five equal-power knots. A rising B arrives later and decisively. A
    // cooler B enters underneath A early, with more of A remaining at the swap.
    double phases[]={0,.22-.10*direction,.5-.08*direction,.78+.07*direction,1};
    double volA[5],volB[5], volumeTimes[]={0,handoff*.5,handoff,(1+handoff)*.5,1};
    for (int i=0;i<5;i++) {
        double taper=sin(M_PI*phases[i]);
        volA[i]=cos(phases[i]*M_PI_2)*(correction>0 ? 1.-taper*(1.-gain) : 1.);
        volB[i]=sin(phases[i]*M_PI_2)*(correction<0 ? 1.-taper*(1.-gain) : 1.);
    }
    volA[4]=0;
    SGPutMessage(preset,6,SGShapeCurve(volumeTimes,volA,5)); SGPutMessage(preset,7,SGShapeCurve(volumeTimes,volB,5));
    NSMutableDictionary *shaping=[@{@"outgoingRelativeLevelDB":@(correction),
        @"gainCurveEnergyDirection":@(direction)} mutableCopy];
    if (measuredHandoff) shaping[@"bassSwapFraction"]=@(handoff);
    if (isfinite(vocalOnset)) {
        double start=fmax(0.,vocalOnset-120./o.bpmA/length);
        double filterTimes[]={0,start,vocalOnset,1};
        double highCut[]={.5,.5,.40,.37};
        NSMutableData *filter=[NSMutableData data];
        NSUInteger firstKnot=start>0 ? 0 : 1;
        SGPutMessage(filter,1,SGShapeCurve(filterTimes+firstKnot,highCut+firstKnot,4-firstKnot));
        SGPutMessage(preset,10,filter);
        shaping[@"outgoingVocalDuckFraction"]=@(start);
    }
    if ([choice.variant[@"filterStyleID"] intValue]==6) {
        if (!isfinite(vocalOnset)) SGPutMessage(preset,10,SGGentleFilter(handoff,YES));
        SGPutMessage(preset,11,SGGentleFilter(handoff,NO));
    }
    NSMutableDictionary *variant=[choice.variant mutableCopy]; variant[@"preset"]=preset; choice.variant=variant;
    return shaping;
}
static double SGActivityStep(NSArray *outRows, NSArray *inRows, double a, double b) {
    double out = SGNearbySample(outRows,a), in = SGNearbySample(inRows,b);
    return out >= 0 && out <= 1 && in >= 0 && in <= 1 ? in-out : NAN;
}
// A louder master, a doubled perceived pulse or an isolated drum entrance
// alone cannot establish a change in energy. Require two independent cues.
static double SGEnergyStep(double level, double pace, double drums, double bass) {
    double activity = isfinite(drums) && isfinite(bass) ? (drums+bass)*.5 : (isfinite(drums) ? drums : bass);
    const double axes[] = {level/8., pace/.75, activity/.55};
    double lift = 0, release = 0;
    BOOL covered = NO;
    for (unsigned i=0; i<3; ++i) for (unsigned j=i+1; j<3; ++j) {
        if (!isfinite(axes[i]) || !isfinite(axes[j])) continue;
        lift = fmax(lift,fmin(axes[i],axes[j]));
        release = fmax(release,fmin(-axes[i],-axes[j]));
        covered = YES;
    }
    return covered ? fmin(1.,lift)-fmin(1.,release) : NAN;
}
// C major is 8B, A minor is 8A. Each ascending fifth advances one place.
static int SGCamelotNumber(NSDictionary *key) {
    NSNumber *pitch=key[@"tonic"], *minor=key[@"minor"];
    if (![pitch isKindOfClass:NSNumber.class] || ![minor isKindOfClass:NSNumber.class] ||
        pitch.intValue < 0 || pitch.intValue > 11) return 0;
    int major = (pitch.intValue + (minor.boolValue ? 3 : 0)) % 12;
    return (7 + 7 * major) % 12 + 1;
}
static NSString *SGCamelotLabel(NSDictionary *key) {
    int number = SGCamelotNumber(key);
    return number ? [NSString stringWithFormat:@"%d%@", number, [key[@"minor"] boolValue] ? @"A" : @"B"] : nil;
}
static double SGTonalDistance(NSDictionary *a, NSDictionary *b) {
    int na = SGCamelotNumber(a), nb = SGCamelotNumber(b);
    if (!na || !nb) return 0;
    int steps = abs(na-nb);
    steps = MIN(steps, 12-steps);
    BOOL modeChange = [a[@"minor"] boolValue] != [b[@"minor"] boolValue];
    // Same key, relative major/minor, and adjacent numbers in one mode mix harmonically.
    return fmin(1.,fmax(0.,(steps + (modeChange ? 1 : 0) - 1.) / 5.));
}
static SGDeckContrast SGMeasureContrast(SGStreamOverlap *o, NSDictionary *outMap, NSDictionary *inMap) {
    SGDeckContrast contrast = {0};
    if (!outMap || !inMap) return contrast;
    double duration = SGOverlapPlaybackSeconds(o);
    double sustained = fmin(1., fmax(0.,(duration-4.)/8.));
    double tonal = 1., loudness = 1., pace = 1., energy[2];
    // Require corroboration at two points in the blend. A transient peak,
    // missing second deck or uncovered passage carries no penalty.
    for (unsigned index=0; index<2; ++index) {
        double fraction = index ? .75 : .25;
        double a = (o.startA+o.duration*fraction)/1000.;
        double b = o.startB/1000.+duration*fraction*(o.beatmatched ? o.speedB : 1.);
        tonal = fmin(tonal,SGTonalDistance(SGRangeAt(outMap[@"keyRanges"],a),SGRangeAt(inMap[@"keyRanges"],b)));
        double la = SGLoudnessAt(outMap[@"shortTermLoudness"],a), lb = SGLoudnessAt(inMap[@"shortTermLoudness"],b);
        loudness = fmin(loudness,isfinite(la) && isfinite(lb) ? fmax(0.,(fabs(la-lb)-6.)/8.) : 0.);
        double pa = [SGRangeAt(outMap[@"paceRanges"],a)[@"value"] doubleValue];
        double pb = [SGRangeAt(inMap[@"paceRanges"],b)[@"value"] doubleValue];
        // Pace is perceived events/minute, not BPM. Never use it for deck speed.
        if (o.beatmatched) { pa *= o.speedA; pb *= o.speedB; }
        double ratio = pa > 0 && pb > 0 ? fmax(pa/pb,pb/pa) : 1.;
        pace = fmin(pace,fmax(0.,(ratio-1.75)/2.));
        energy[index] = SGEnergyStep(lb-la, pa > 0 && pb > 0 ? log2(pb/pa) : NAN,
            SGActivityStep(outMap[@"drumActivity"],inMap[@"drumActivity"],a,b),
            SGActivityStep(outMap[@"bassActivity"],inMap[@"bassActivity"],a,b));
    }
    // Large rate changes make the source-key comparison less trustworthy.
    if (fabs(o.speedA-1.) <= .025 && fabs(o.speedB-1.) <= .025) contrast.tonal = 4.*sustained*tonal;
    // The two sample neighborhoods must be disjoint on both source clocks.
    // A lone frame between them is one observation even on a very short mix.
    double shortestSpan = fmin(o.duration/1000.,duration*(o.beatmatched ? o.speedB : 1.));
    if (shortestSpan*.5 > 1.6 && isfinite(energy[0]) && isfinite(energy[1])) {
        contrast.hasEnergy = YES;
        if (energy[0]*energy[1] > 0)
            contrast.energyStep = copysign(fmin(fabs(energy[0]),fabs(energy[1])),energy[0]);
    }
    contrast.loudness = 3.*loudness;
    contrast.pace = 2.5*pace*sustained;
    return contrast;
}
static double SGVoiceNear(NSArray<NSDictionary *> *lines, double start, double end) {
    double weight = 0;
    for (NSDictionary *line in lines) {
        if ([line[@"start"] doubleValue] < end && [line[@"end"] doubleValue] > start)
            weight = fmax(weight,[line[@"weight"] doubleValue]);
    }
    return weight;
}
// Echo/reverb can carry outgoing words into the next sung line. Prefer a
// clean/filter sibling on that cue when both source-time windows contain vocals.
static double SGSungTailOverlap(SGStreamOverlap *o, NSArray *outLines, NSArray *inLines) {
    if (!outLines.count || !inLines.count) return 0;
    double aEnd = (o.startA+(double)o.duration)/1000.;
    double speedA = o.beatmatched ? o.speedA : 1., speedB = o.beatmatched ? o.speedB : 1.;
    double bEnd = o.startB/1000.+SGOverlapPlaybackSeconds(o)*speedB;
    return fmin(SGVoiceNear(outLines,aEnd-.75*speedA,aEnd),
                SGVoiceNear(inLines,bEnd-.2*speedB,bEnd+.75*speedB));
}
static double SGEffectVocalPenalty(SGStreamChoice *c, NSArray *outLines, NSArray *inLines) {
    uint32_t effects = [c.variant[@"outgoingOnlyEffects"] unsignedIntValue];
    return (effects & (SGAutoDJEffectEcho|SGAutoDJEffectReverb)) ?
        8.*SGSungTailOverlap(c.overlap,outLines,inLines) : 0.;
}

static double SGPresentationSpanMilliseconds(SGStreamOverlap *o) {
    return fmax(o.duration, SGOverlapPlaybackSeconds(o) * 1000.);
}

// Change only the two source cues, span, and native number of bars. A
// post-vocal tail is explicitly a 1x nonbeat filter on its own short geometry.
static SGStreamOverlap *SGVocalRetime(SGStreamOverlap *o, int32_t a, int32_t b,
                                      int32_t duration, int bars, BOOL tail) {
    NSData *geometry=SGRewriteVarintGeometry(o.raw,a,b,duration);
    if (!geometry) return nil;
    NSMutableData *raw=[NSMutableData data];
    SGWire rd=SGReader(geometry); SGField f; NSUInteger offset=0;
    while (SGNext(&rd,&f)) {
        BOOL reset=tail && ((f.number>=6 && f.number<=9) || f.number==18 || f.number==19);
        if (!reset && f.number!=8) [raw appendBytes:rd.bytes+offset length:rd.cursor-offset];
        offset=rd.cursor;
    }
    if (rd.bad) return nil;
    SGPutVarint(raw,8<<3); SGPutVarint(raw,bars);
    if (tail) {
        uint32_t one=CFSwapInt32HostToLittle(0x3f800000);
        for (int i=6;i<=7;i++) { SGPutVarint(raw,(i<<3)|5); [raw appendBytes:&one length:sizeof(one)]; }
    }
    SGStreamOverlap *changed=SGParseOverlap(raw);
    changed.bpmB=o.bpmB;
    changed.presentationShiftMs=o.startA-a;
    changed.incomingShiftMs=o.startB-b;
    changed.shortenedForVocals=!tail && bars!=o.bars;
    changed.postVocalTail=tail;
    return changed;
}

static SGStreamOverlap *SGRecoverVocalHandoff(SGStreamOverlap *o,double deadlineMs,double earliestStart,
    int maxBars,NSArray *outVocals,NSArray *inVocals,NSDictionary *inMap,double maxPenalty,BOOL allowTail) {
    double barMs=240000./o.bpmA;
    if (o.beatmatched && o.bars>=4 && inVocals.count && o.hasBpmB && o.bpmB>=40 && o.bpmB<=240) {
        double incomingBar=240000./o.bpmB;
        // Keep the longest safe phrase first, then try its shorter musical divisions.
        int passes = o.bars == 16 ? 3 : o.bars == 8 ? 2 : 1;
        for (int pass=0; pass<passes; ++pass) {
            int bars=o.bars >> pass;
            int32_t duration=(int32_t)llround((double)o.duration*bars/o.bars);
            double span=duration*fmax(1.,1./o.speedA);
            int first=MAX(1,(int)ceil((o.startA+span-deadlineMs-.5)/barMs));
            for (int aBars=first;aBars<=maxBars;aBars++) {
                int32_t a=(int32_t)llround(o.startA-aBars*barMs);
                if (a<earliestStart*1000.) break;
                if (a+span>deadlineMs+.5) continue;
                if (pass && SGVoiceNear(outVocals,(a+duration-150.)/1000.,(a+duration+150.)/1000.)>0) continue;
                for (int bBars=pass?0:1;bBars<=4;bBars++) {
                    double b=o.startB-bBars*incomingBar;
                    if (b<-.5) break;
                    if (bBars) {
                        double mapped=SGNearestBar(inMap[@"barStarts"],b/1000.,.075);
                        if (!isfinite(mapped)) continue;
                        b=mapped*1000.;
                    }
                    // The start must precede B's next line. No skipped line on B
                    // and a measured change in overlap are required.
                    if (SGVoiceNear(inVocals,b/1000.,(b+fmin(incomingBar,duration*o.speedB/o.speedA))/1000.)>0) continue;
                    SGStreamOverlap *shift=SGVocalRetime(o,a,(int32_t)llround(b),duration,bars,NO);
                    if (shift && SGVocalPhrasePenalty(shift,outVocals,inVocals)<=maxPenalty &&
                        SGVoiceNear(inVocals,fmax(0.,(b+duration*o.speedB/o.speedA-150.)/1000.),
                                              (b+duration*o.speedB/o.speedA)/1000.)==0.) return shift;
                }
            }
        }
    }
    if (!allowTail || !outVocals.count) return nil;
    double lastEnd=0;
    for (NSDictionary *line in outVocals)
        if ([line[@"weight"] doubleValue]>0) lastEnd=fmax(lastEnd,[line[@"end"] doubleValue]);
    if (lastEnd<=0) return nil;
    double beatMs=barMs*.25;
    double earliest=fmax(fmax(earliestStart*1000.,(lastEnd+.15)*1000.),o.startA-maxBars*barMs);
    // Round forward so the final word and its 150 ms release are preserved.
    double a=o.startA+ceil((earliest-o.startA)/beatMs)*beatMs;
    for (int bars=2;bars>=1;bars--) {
        int32_t duration=(int32_t)llround(bars*barMs);
        if (duration<2000 || duration>4500 || ceil(a)+duration>deadlineMs+.5) continue;
        SGStreamOverlap *tail=SGVocalRetime(o,(int32_t)ceil(a),o.startB,duration,0,YES);
        if (tail && SGVocalPhrasePenalty(tail,outVocals,inVocals)==0.) return tail;
    }
    return nil;
}

// A shortened player window can end inside a later line. Finish in the
// preceding gap without dropping a complete line or starting B mid-phrase.
static SGStreamOverlap *SGDeadlineGapFilter(SGStreamOverlap *o, double deadlineMs,
    double earliestStart, NSArray *outLines, NSArray *inLines) {
    if (!outLines.count || !inLines.count || !o.hasBpmA || !isfinite(o.bpmA) ||
        o.bpmA < 40 || o.bpmA > 240 || o.duration < 2000) return nil;
    double deadline=deadlineMs/1000., boundary=deadline, lastEnd=0, intro=INFINITY;
    for (NSDictionary *line in outLines) {
        if ([line[@"weight"] doubleValue]<=0) continue;
        double start=[line[@"start"] doubleValue], end=[line[@"end"] doubleValue];
        if (start<deadline && end>deadline) boundary=fmin(boundary,start);
        else if (end<=deadline) lastEnd=fmax(lastEnd,end);
    }
    if (boundary==deadline || deadline-boundary>3. || lastEnd<=0 || lastEnd+.3>boundary) return nil;
    for (NSDictionary *line in inLines)
        if ([line[@"weight"] doubleValue]>0) intro=fmin(intro,[line[@"start"] doubleValue]);
    if (!isfinite(intro) || intro<2.15) return nil;
    // Use B's instrumental opening at normal speed. Stay inside the same
    // outgoing shift budget as the beat-aligned planner.
    double bar=240000./o.bpmA;
    double earliest=fmax(earliestStart*1000.,o.startA-(SGAutoDJPrefersLongOverlap()?16:8)*bar);
    int32_t endMs=(int32_t)floor(boundary*1000.-150.);
    double cap=fmin(fmin(4500.,o.duration),fmin((intro-.15)*1000.,endMs-earliest));
    if (cap<2000 || endMs-cap>=o.startA) return nil;
    int32_t span=(int32_t)floor(cap);
    SGStreamOverlap *gap=SGVocalRetime(o,endMs-span,0,span,0,YES);
    if (!gap || SGVocalPhrasePenalty(gap,outLines,inLines)>0 ||
        SGVoiceNear(outLines,(endMs-150.)/1000.,boundary)>0) return nil;
    return gap;
}

static SGStreamOverlap *SGPresentationRetimedOverlap(SGStreamOverlap *o, double deadlineMs,
    double earliestStart, NSArray<NSDictionary *> *outVocals, NSArray<NSDictionary *> *inVocals,
    NSDictionary *outMap, NSDictionary *inMap, BOOL *vocalConflict) {
    *vocalConflict = NO;
    if (o.duration <= 0 || !o.hasBpmA || !isfinite(o.bpmA) || o.bpmA < 40 || o.bpmA > 240) return nil;
    const double spanMs = SGPresentationSpanMilliseconds(o);
    const double barMs = 240000. / o.bpmA;
    const double firstBars = ceil((o.startA + spanMs - deadlineMs - .5) / barMs);
    const int maxBars = SGAutoDJPrefersLongOverlap() ? 16 : 8;
    if (firstBars < 1 || firstBars > maxBars) return nil;
    const double nativePenalty = SGVocalPhrasePenalty(o, outVocals, inVocals);
    SGStreamOverlap *latest = nil;
    double latestPenalty = 0;
    int latestBar = 0;
    // Multiple native cues can all land on the same sung word at the latest
    // downbeat. Try the next earlier bar on this cue's own grid, within the
    // original eight-bar limit, keeping the incoming cue and both deck rates.
    for (int bars = (int)firstBars; bars <= maxBars; ++bars) {
        const int32_t startA = (int32_t)llround(o.startA - bars * barMs);
        if (startA < 0 || startA < earliestStart * 1000. || (latest && bars > latestBar+2)) break;
        if (startA + spanMs > deadlineMs + .5) continue;
        NSData *raw = SGRewriteVarintGeometry(o.raw, startA, o.startB, o.duration);
        SGStreamOverlap *shifted = raw ? SGParseOverlap(raw) : nil;
        if (!shifted) return nil;
        shifted.bpmB = o.bpmB; // Keep the pair's independently corroborated incoming grid.
        double penalty = SGVocalPhrasePenalty(shifted,outVocals,inVocals);
        if ((outVocals.count || inVocals.count) && penalty > nativePenalty + .5) {
            *vocalConflict = YES;
            continue;
        }
        shifted.presentationShiftMs = o.startA - startA;
        if (!outMap || !inMap || !o.beatmatched || o.bars < 4) {
            latest=shifted; latestPenalty=penalty; break;
        }
        if (!latest) {
            latest = shifted;
            latestPenalty = penalty;
            latestBar = bars;
            continue;
        }
        double end = (shifted.startA+(double)shifted.duration)/1000.;
        double latestEnd = (latest.startA+(double)latest.duration)/1000.;
        double structure = SGStructureScore(shifted,outMap,inMap);
        if (structure >= 5. && structure >= SGStructureScore(latest,outMap,inMap)+3. &&
            penalty <= latestPenalty && SGVoiceNear(outVocals,end,latestEnd) == 0.) {
            *vocalConflict = NO;
            return shifted;
        }
    }
    if ((!latest && *vocalConflict) || (latest && latestPenalty>.5 && inVocals.count)) {
        double limit=latest ? latestPenalty-.5 : fmin(.5,nativePenalty+.5);
        SGStreamOverlap *recovery=SGRecoverVocalHandoff(o,deadlineMs,earliestStart,maxBars,
            outVocals,inVocals,inMap,limit,!latest);
        if (recovery) latest=recovery;
    }
    if (latest) *vocalConflict = NO;
    return latest;
}

static const NSInteger SGCleanHandoffTier = 5;

static BOOL SGCleanNativeHandoff(SGStreamChoice *c) {
    SGStreamOverlap *o = c.overlap;
    return !o.beatmatched && o.duration >= 2000 && o.duration <= 6000 &&
        fabs(o.speedA-1.) < .000001 && fabs(o.speedB-1.) < .000001 &&
        [c.variant[@"variant"] isEqual:@"native-original"] &&
        [c.variant[@"catalogueShapeOnly"] boolValue] &&
        ([c.variant[@"effects"] unsignedIntValue] & ~SGAutoDJEffectEQ) == 0;
}
// Compare all usable cues before preferring a long phrase. Otherwise an earlier
// tier can hide the only cue that preserves a vocal line or the song's outro.
static NSArray<SGStreamChoice *> *SGMusicalChoices(NSArray<SGStreamChoice *> *choices,
    double deadline, BOOL allowShortFilter, BOOL manualNext, BOOL longOverlap, NSArray *outVocals, NSArray *inVocals, NSDictionary *outMap, NSDictionary *inMap) {
    NSMutableArray *stable = [NSMutableArray array], *drifting = [NSMutableArray array];
    NSMutableArray *cleanHandoffs = [NSMutableArray array];
    BOOL sustainedEnergyClash = NO;
    for (SGStreamChoice *c in choices) {
        SGStreamOverlap *o = c.overlap;
        double a=o.startA/1000., b=o.startB/1000.;
        BOOL incompatibleKey=SGTonalDistance(SGRangeAt(outMap[@"keyRanges"],a),SGRangeAt(inMap[@"keyRanges"],b))>=.6;
        SGAutoDJTempoMatch tempo;
        BOOL incompatibleTempo=o.hasBpmA && o.hasBpmB &&
            SGAutoDJCompareTempos((SGAutoDJTempo){o.bpmA,SGAutoDJBeatsPerMinute},
                (SGAutoDJTempo){o.bpmB,SGAutoDJBeatsPerMinute},log(1.04),&tempo) && tempo.relationship==SGAutoDJTempoIncompatible;
        BOOL mismatch=incompatibleKey || incompatibleTempo;
        BOOL echoBridge=mismatch && !o.beatmatched && fabs(o.speedA-1.)<.000001 && fabs(o.speedB-1.)<.000001 &&
            o.duration>=2000 && o.duration<=6000 && [c.variant[@"knownPreset"] boolValue] &&
            [c.variant[@"catalogueShapeOnly"] boolValue] && [c.variant[@"variant"] isEqual:@"native-echo-out"] &&
            [c.variant[@"outgoingOnlyEffects"] unsignedIntValue]==SGAutoDJEffectEcho;
        c.mismatchEchoBridge = echoBridge;
        if ((o.postVocalTail && SGNonbeatFilterWithMinimum(c,2000)) || echoBridge || (mismatch && SGShortNonbeatFilter(c))) {
            c.techniqueTier=0;
            [stable addObject:c];
        } else if (SGTechniqueArrangement(c, SGChoiceTechnique(c), NO, NO)) {
            c.techniqueTier = SGEarlyLongMix(c, deadline) ? 0 : (o.bars == 2 ? 2 : 1);
            [(SGEstimatedBeatDrift(o) <= .25 ? stable : drifting) addObject:c];
        } else if (SGShortNonbeatFilter(c) || (allowShortFilter && SGNonbeatFilterWithMinimum(c, 2500))) {
            c.techniqueTier = SGShortNonbeatFilter(c) ? 3 : 4;
            [stable addObject:c];
        } else if (longOverlap && !o.beatmatched && c.preset.type==1 && o.duration>=6000 &&
                   fabs(o.speedA-1.)<.000001 && fabs(o.speedB-1.)<.000001 &&
                   [c.variant[@"catalogueShapeOnly"] boolValue] &&
                   ([c.variant[@"effects"] unsignedIntValue] & ~(SGAutoDJEffectEQ|SGAutoDJEffectFilter))==0) {
            c.techniqueTier=SGCleanHandoffTier;
            [stable addObject:c];
        } else if (SGCleanNativeHandoff(c)) {
            c.techniqueTier = SGCleanHandoffTier;
            [cleanHandoffs addObject:c];
            continue;
        } else {
            continue;
        }
        if (!o.measuredContrast) {
            o.contrast = SGMeasureContrast(o,outMap,inMap);
            o.measuredContrast = YES;
        }
        if (fabs(o.contrast.energyStep) >= SGStrongEnergyStep && SGOverlapPlaybackSeconds(o) > 8)
            sustainedEnergyClash = YES;
    }
    NSArray *pool = stable.count ? stable : drifting;
    if (sustainedEnergyClash && cleanHandoffs.count) pool = [pool arrayByAddingObjectsFromArray:cleanHandoffs];
    // Compare only with outro audio that another usable cue would actually play.
    // A clear handoff can still throw away the next entire sung line.
    double reachableEnd = 0, earliestEntry = INFINITY;
    for (SGStreamChoice *c in pool) {
        reachableEnd = fmax(reachableEnd, (c.overlap.startA + (double)c.overlap.duration) / 1000.);
        earliestEntry = fmin(earliestEntry, c.overlap.startB/1000.);
    }
    NSMapTable *penalties = [NSMapTable strongToStrongObjectsMapTable];
    double leastVocalPenalty = INFINITY;
    for (SGStreamChoice *c in pool) {
        if (outVocals.count || inVocals.count) {
            SGStreamOverlap *o = c.overlap;
            NSNumber *penalty = [penalties objectForKey:o];
            if (!penalty) {
                double end = (o.startA + (double)o.duration) / 1000.;
                double skippedPhraseSeconds = 0;
                for (NSDictionary *line in outVocals) {
                    double start = [line[@"start"] doubleValue];
                    if (start < end || start >= reachableEnd) continue;
                    // Use the strongest lost phrase so simultaneous or duplicated
                    // lyric lines cannot multiply the cost of the same omission.
                    double seconds = fmin(reachableEnd, [line[@"end"] doubleValue]) - start;
                    skippedPhraseSeconds = fmax(skippedPhraseSeconds, seconds * [line[@"weight"] doubleValue]);
                }
                // A gentler instrumental passage in B can be an entire verse
                // later. Preserve a known sung opening that another cue plays.
                if (sustainedEnergyClash) {
                    for (NSDictionary *line in inVocals) {
                        double start = fmax(earliestEntry,[line[@"start"] doubleValue]);
                        double finish = [line[@"end"] doubleValue];
                        if (finish > o.startB/1000. || finish <= start) continue;
                        skippedPhraseSeconds = fmax(skippedPhraseSeconds,(finish-start)*[line[@"weight"] doubleValue]);
                    }
                }
                penalty = @(SGVocalPhrasePenalty(o, outVocals, inVocals) + 4 * fmin(3., skippedPhraseSeconds));
                [penalties setObject:penalty forKey:o];
            }
            c.vocalPenalty = penalty.doubleValue + SGEffectVocalPenalty(c,outVocals,inVocals);
        }
        SGStreamOverlap *o = c.overlap;
        if (!o.measuredContrast) {
            o.contrast = SGMeasureContrast(o,outMap,inMap);
            o.measuredContrast = YES;
        }
        // An admitted outgoing filter reduces the importance of two opposing
        // keys sharing the full spectrum. It never makes a rejected cue eligible.
        BOOL outgoingFilter = SGChoiceTechnique(c)==SGAutoDJTechniqueFilter &&
            ([c.variant[@"outgoingOnlyEffects"] unsignedIntValue] & SGAutoDJEffectFilter);
        c.tonalPenalty = o.contrast.tonal * (outgoingFilter ? .55 : 1.);
        c.structureScore = SGStructureScore(o,outMap,inMap) +
            SGMeasuredGrooveScore(inMap,o.startB/1000.,YES,0) +
            SGMeasuredGrooveScore(outMap,(o.startA+(double)o.duration)/1000.,NO,deadline);
        leastVocalPenalty = fmin(leastVocalPenalty, c.vocalPenalty);
    }
    // Four points is one second of confirmed vocal overlap, or one cut
    // through a line with estimated word timing.
    double latestEnd = 0;
    for (SGStreamChoice *c in pool) {
        if (c.vocalPenalty < leastVocalPenalty + 4)
            latestEnd = fmax(latestEnd, (c.overlap.startA + (double)c.overlap.duration) / 1000.);
    }
    NSMutableArray *musicalExits = [NSMutableArray array];
    double bestStructure = 0;
    for (SGStreamChoice *c in pool) {
        double end = (c.overlap.startA + (double)c.overlap.duration) / 1000.;
        if (c.vocalPenalty >= leastVocalPenalty+4 || end < latestEnd-24.) continue;
        [musicalExits addObject:c];
        bestStructure = fmax(bestStructure,c.structureScore);
    }
    // A single mapped deck or two isolated downbeats cannot rule out an
    // otherwise good cue. A matched phrase on both decks can.
    double structureFloor = bestStructure >= 5. ? bestStructure-3. : 0.;
    BOOL hasTightPhrase = NO;
    for (SGStreamChoice *c in musicalExits) {
        if (c.structureScore >= structureFloor && c.overlap.bars >= 4 &&
            SGEstimatedBeatDrift(c.overlap) <= 1./16.) { hasTightPhrase = YES; break; }
    }
    NSMutableArray<SGStreamChoice *> *qualified = [NSMutableArray array];
    double lowestExposure = INFINITY, worstExposure = 0.;
    for (SGStreamChoice *c in musicalExits) {
        if (c.structureScore < structureFloor ||
            (hasTightPhrase && c.overlap.bars >= 4 && SGEstimatedBeatDrift(c.overlap) > 3./16.)) continue;
        [qualified addObject:c];
        SGStreamOverlap *o = c.overlap;
        double seconds = SGOverlapPlaybackSeconds(o);
        double end = (o.startA+(double)o.duration)/1000.;
        // A shorter blend is only an improvement if A can still finish its
        // phrase. Never buy a shorter overlap by discarding a long outro.
        double bar = o.hasBpmA ? 240./o.bpmA : 2.;
        if (end >= latestEnd-bar && (o.contrast.hasEnergy || seconds <= 8.)) {
            double exposure = seconds * (o.contrast.hasEnergy ? fabs(o.contrast.energyStep) : 1.);
            lowestExposure = fmin(lowestExposure,exposure);
        }
        if (fabs(o.contrast.energyStep) >= SGStrongEnergyStep && seconds > 8.)
            worstExposure = fmax(worstExposure,seconds*fabs(o.contrast.energyStep));
    }
    // Compare duration and intensity together, before the normal preference
    // for eight/sixteen bars. An unmapped short handoff gets the worst-case
    // intensity, never an invented claim that both passages match.
    // Once cue and drift checks pass, give audible overlap priority over an
    // early cut for a queue edit. Beyond 24 seconds, musical ranking decides.
    double longest = 0.;
    BOOL matchedPhrase = NO;
    if (longOverlap) {
        for (SGStreamChoice *c in qualified)
            if (c.overlap.beatmatched && SGEstimatedBeatDrift(c.overlap)<=.25 &&
                SGOverlapPlaybackSeconds(c.overlap)>=4.) { matchedPhrase=YES; break; }
    }
    if (longOverlap) {
        for (SGStreamChoice *c in qualified)
            if (!matchedPhrase || (c.overlap.beatmatched && SGEstimatedBeatDrift(c.overlap)<=.25))
                longest = fmax(longest, fmin(24., SGOverlapPlaybackSeconds(c.overlap)));
    }
    BOOL favorLength = longest >= 8.;
    BOOL reduceClash = !matchedPhrase && !favorLength && worstExposure > lowestExposure+4.;
    NSMutableArray *selected = [NSMutableArray array];
    NSInteger bestTier = NSIntegerMax;
    BOOL foundManualHandoff = NO;
    for (SGStreamChoice *c in qualified) {
        SGStreamOverlap *o = c.overlap;
        if (reduceClash) {
            double exposure = SGOverlapPlaybackSeconds(o)*(o.contrast.hasEnergy ? fabs(o.contrast.energyStep) : 1.);
            double end = (o.startA+(double)o.duration)/1000.;
            double bar = o.hasBpmA ? 240./o.bpmA : 2.;
            if (exposure > lowestExposure+4. || end < latestEnd-bar) continue;
        }
        if (matchedPhrase && !(o.beatmatched && SGEstimatedBeatDrift(o)<=.25)) continue;
        if (favorLength && SGOverlapPlaybackSeconds(o) < longest-1.) continue;
        if (manualNext && !longOverlap) {
            double end = (o.startA+(double)o.duration)/1000.;
            double bar = o.hasBpmA ? 240./o.bpmA : 2.;
            BOOL shortHandoff = end >= latestEnd-bar && (o.beatmatched ?
                o.bars >= 2 && o.bars <= 4 : SGOverlapPlaybackSeconds(o) <= 6.);
            if (foundManualHandoff && !shortHandoff) continue;
            if (shortHandoff && !foundManualHandoff) {
                foundManualHandoff = YES;
                bestTier = NSIntegerMax;
            }
        }
        if (c.techniqueTier > bestTier) continue;
        if (c.techniqueTier < bestTier) {
            [selected removeAllObjects];
            bestTier = c.techniqueTier;
        }
        [selected addObject:c];
    }
    return selected;
}

static double SGTechniqueScore(SGStreamChoice *c, SGAutoDJTechnique technique,
    double outgoingDuration, NSArray<SGStreamChoice *> *choices) {
    SGStreamOverlap *o = c.overlap;
    double duration = SGOverlapPlaybackSeconds(o);
    if (technique == SGAutoDJTechniqueStutter) duration *= [c.variant[@"rhythmEffectSpanFraction"] doubleValue];
    const double drift = SGEstimatedBeatDrift(o);
    const BOOL aligned = o.beatmatched && isfinite(drift) && drift <= .25;
    const double alignmentPenalty = isfinite(drift) ? 12 * drift : 0;
    // A long resonant tail can carry a contrasting arrangement past the
    // handoff. Prefer a dry or filtered sibling even on a single native cue.
    double tailPenalty = (technique == SGAutoDJTechniqueEcho || technique == SGAutoDJTechniqueReverb) &&
        fabs(o.contrast.energyStep) >= SGStrongEnergyStep ? 5.*fabs(o.contrast.energyStep) : 0.;
    const double remainingAtCue = outgoingDuration - o.startA / 1000.;
    double target = technique == SGAutoDJTechniqueTempo ? 16 : technique == SGAutoDJTechniqueStutter ? 1 : 6;
    double preference = 0;
    if (aligned) {
        // Prefer a mix that can develop over a phrase. Saturate the start
        // preference so an even earlier cue does not win just by cutting more.
        const BOOL sustained = o.bars >= 4 && technique != SGAutoDJTechniqueStutter;
        if (sustained) target = 28;
        double earlySeconds = fmin(20., fmax(0., remainingAtCue - 4.));
        // An early overlap is useful when both songs keep playing. Penalize
        // discarding the rest of A when we have no vocal-safe exit evidence.
        double omittedTail = fmax(0., remainingAtCue - o.duration / 1000.);
        preference = .2 * earlySeconds - .18 * fmin(30., omittedTail);
        // Reward actual aligned playing time independently of the effect window.
        if (sustained) preference += .35 * fmin(24., fmax(0., duration - 8.));
        if (o.bars >= 4 && [c.variant[@"volumeStyleID"] intValue] == 7) preference += 1.5;
        // Give a full 16-bar native arrangement an edge over a shorter near-tie
        // when both decks stay on grid and A plays through its outro.
        if (o.bars == 16 && duration >= 16 && SGHasFullOverlapArrangement(c) &&
            technique != SGAutoDJTechniqueStutter && technique != SGAutoDJTechniqueLoop)
            preference += 3. * fmax(0., 1. - drift / .25) * fmax(0., 1. - omittedTail / 8.);
        // Prefer only already-admitted native bass/EQ handoffs with the recognized volume and EQ
        // catalogue IDs. This is a ranking preference, not a claim about audible bass isolation.
        if (o.bars >= 4 && c.preset.type == 3 && [c.variant[@"knownPreset"] boolValue] &&
            [c.variant[@"catalogueShapeOnly"] boolValue] &&
            [c.variant[@"volumeStyleID"] intValue] == 7 &&
            ([c.variant[@"eqStyleID"] intValue] == 1 || [c.variant[@"eqStyleID"] intValue] == 4) &&
            ([c.variant[@"effects"] unsignedIntValue] & SGAutoDJEffectEQ)) preference += 2.0;
        const uint32_t techniqueEffect=SGTechniqueOutgoingEffect(technique);
        if (techniqueEffect&&([c.variant[@"outgoingOnlyEffects"]unsignedIntValue]&techniqueEffect))
            preference += 4.5;
    }
    // A beat grid is unavailable on short nonbeat handoffs, but a localized
    // outgoing effect can still make the selected transition audible. Prefer
    // it only against the clean sibling that preserves the exact native cue.
    const uint32_t techniqueEffect=SGTechniqueOutgoingEffect(technique);
    if(!aligned&&techniqueEffect&&
       ([c.variant[@"outgoingOnlyEffects"]unsignedIntValue]&techniqueEffect)&&
       SGHasCleanSiblingOnSameGeometry(c,choices,techniqueEffect))
        preference+=4.5;
    // Only already-admitted arrangements participate. Native rank and rate
    // cost still distinguish musically plausible alternatives in each tier.
    return 90 - .8*c.transitionRank - .25*c.presetRank - alignmentPenalty -
        .25*fabs(duration-target) -
        40*fmax(fabs(log(o.speedA)),fabs(log(o.speedB))) +
        .03*c.strategy.qualityScore + preference + c.structureScore - c.vocalPenalty - tailPenalty -
        fmin(5.,c.tonalPenalty + o.contrast.loudness + o.contrast.pace);
}

#if SG_DRIVER
static void SGAuditReason(NSMutableDictionary<NSString *,NSNumber *> *counts,NSString *reason) {
    if(reason.length)counts[reason]=@([counts[reason]unsignedIntegerValue]+1);
}
static NSDictionary *SGAuditChoice(SGStreamChoice *native,NSDictionary *variant,NSString *status,NSString *reason) {
    SGStreamOverlap *o=native.overlap;SGStreamPreset *p=native.preset;
    NSMutableDictionary *row=[@{@"transitionRank":@(native.transitionRank),@"presetRank":@(native.presetRank),
        @"presetID":p?@(p.presetID):NSNull.null,@"presetType":p?@(p.type):NSNull.null,
        @"startOutgoingSeconds":@(o.startA/1000.),@"startIncomingSeconds":@(o.startB/1000.),
        @"durationSeconds":@(o.duration/1000.),@"bars":@(o.bars),@"beatmatched":@(o.beatmatched),
        @"speedOutgoing":@(o.speedA),@"speedIncoming":@(o.speedB),@"status":status?:@"rejected",
        @"reason":reason?:@"",@"variant":variant[@"variant"]?:@"native"}mutableCopy];
    for(NSString *key in @[@"effects",@"outgoingOnlyEffects",@"volumeStyleID",@"eqStyleID",@"filterStyleID",@"fxStyleID",@"loopStyleID",@"knownPreset"])
        if(variant[key])row[key]=variant[key];
    if([variant isKindOfClass:NSDictionary.class]){
        SGStreamChoice *exact=[SGStreamChoice new];exact.overlap=native.overlap;exact.preset=native.preset;exact.variant=variant;
        NSString *recipeSHA=SGRecipeSHA256(SGEncodedRecipe(exact));
        if(recipeSHA)row[@"recipeSHA256"]=recipeSHA;
    }
    if(o.hasBpmA)row[@"bpmOutgoing"]=@(o.bpmA);if(o.hasBpmB)row[@"bpmIncoming"]=@(o.bpmB);
    if(p){row[@"nativeTransitionScore"]=isfinite(native.transitionScore)?@(native.transitionScore):NSNull.null;
        row[@"nativePresetScore"]=isfinite(native.presetScore)?@(native.presetScore):NSNull.null;}
    return [row copy];
}
static void SGAuditKeepLongest(NSMutableArray<NSDictionary *> *rows,NSDictionary *candidate) {
    const NSUInteger cap=12;[rows addObject:candidate];
    [rows sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){
        double ad=[a[@"durationSeconds"]doubleValue],bd=[b[@"durationSeconds"]doubleValue];
        if(ad>bd)return NSOrderedAscending;if(ad<bd)return NSOrderedDescending;
        return [a[@"transitionRank"]compare:b[@"transitionRank"]];
    }];if(rows.count>cap)[rows removeObjectsInRange:NSMakeRange(cap,rows.count-cap)];
}
#endif

// Auditions expose real native capabilities for listening tests. They do not
// relax eligibility, add effects to opaque presets, or silently substitute a fade.
static BOOL SGAuditionFamily(NSString *name,SGAutoDJStyleFamily *family) {
    for(int f=SGAutoDJStyleDance;f<=SGAutoDJStyleSilenceRemoval;++f)
        if([name isEqual:@(SGAutoDJStyleFamilyName((SGAutoDJStyleFamily)f))]){
            if(family)*family=(SGAutoDJStyleFamily)f;return YES;
        }
    return NO;
}
static SGAutoDJTechnique SGAuditionTechnique(NSString *name) {
    if([@[@"tempo",@"slow-down-speed-up",@"slow-down",@"speed-up"]containsObject:name])return SGAutoDJTechniqueTempo;
    if([name isEqual:@"reverb"]||[name isEqual:@"native-reverb-over-base"])return SGAutoDJTechniqueReverb;
    if([@[@"echo",@"echo-delay"]containsObject:name])return SGAutoDJTechniqueEcho;
    if([@[@"filter",@"filter-nonbeat-audition"]containsObject:name])return SGAutoDJTechniqueFilter;
    if([@[@"underwater",@"underwater-low-pass"]containsObject:name])return SGAutoDJTechniqueUnderwater;
    if([name isEqual:@"loop"]||[name hasPrefix:@"loop-"])return SGAutoDJTechniqueLoop;
    if([name isEqual:@"stutter"]||[name hasPrefix:@"stutter-"])return SGAutoDJTechniqueStutter;
    return SGAutoDJTechniqueFallback;
}
static SGAutoDJTechnique SGAuditionChoiceTechnique(SGStreamChoice *choice, NSString *style) {
    SGAutoDJTechnique technique=SGChoiceTechnique(choice);
    if(technique!=SGAutoDJTechniqueFallback||!style.length||
       SGAuditionTechnique(style)!=SGAutoDJTechniqueTempo)return technique;
    SGStreamOverlap *o=choice.overlap;
    // A four-bar full-volume overlap is a separate listening trial. Keep the
    // original native arrangement and require matching effective tempos.
    if(!SGIsFourBarTempoChoice(choice,1.08)||
       (fabs(o.speedA-1)<.01&&fabs(o.speedB-1)<.01))return technique;
    return SGAutoDJTechniqueTempo;
}
static BOOL SGAuditionVariant(NSString *style,NSDictionary *variant,SGStreamOverlap *o) {
    if(!style.length)return YES;
    if([style isEqual:@"phrase-aligned-eq"])
        return o.beatmatched&&(o.bars==8||o.bars==16)&&
            [variant[@"variant"]isEqual:@"native-original"]&&
            [variant[@"knownPreset"]isEqual:@YES]&&[variant[@"catalogueShapeOnly"]isEqual:@YES]&&
            [variant[@"volumeStyleID"]intValue]==7&&
            ([variant[@"eqStyleID"]intValue]==1||[variant[@"eqStyleID"]intValue]==4)&&
            [variant[@"effects"]unsignedIntValue]==SGAutoDJEffectEQ&&
            [variant[@"outgoingOnlyEffects"]unsignedIntValue]==0;
    if([style isEqual:@"geometry-linear-8s"]){
        if(o.beatmatched||fabs(o.speedA-1)>=.000001||fabs(o.speedB-1)>=.000001)return NO;
        uint32_t effects=[variant[@"effects"]unsignedIntValue],outgoing=[variant[@"outgoingOnlyEffects"]unsignedIntValue];
        if([variant[@"variant"]isEqual:@"native-original"])
            return (effects&~SGAutoDJEffectEQ)==0&&outgoing==0;
        return [variant[@"variant"]isEqual:@"native-filter-out"]&&
            effects==(SGAutoDJEffectEQ|SGAutoDJEffectFilter)&&outgoing==SGAutoDJEffectFilter&&
            [variant[@"knownPreset"]isEqual:@YES]&&[variant[@"filterStyleID"]unsignedIntValue]>0;
    }
    if(SGAuditionFamily(style,NULL))return [variant[@"variant"]isEqual:@"native-original"];
    uint32_t effects=[variant[@"effects"]unsignedIntValue];
    if([style isEqual:@"loop"])return (effects&SGAutoDJEffectLoop)&&!(effects&SGAutoDJEffectStutter);
    if([style isEqual:@"stutter"])return (effects&SGAutoDJEffectStutter)!=0;
    if([@[@"tempo",@"slow-down-speed-up"]containsObject:style])return [variant[@"variant"]isEqual:@"native-original"]&&
        o.beatmatched&&(fabs(o.speedA-1)>=.01||fabs(o.speedB-1)>=.01);
    NSDictionary *names=@{@"loop-two-beat":@"native-loop-two-beat",@"loop-four-beat":@"native-loop-four-beat",
        @"stutter-one-beat":@"native-loop-one-beat-stutter",@"stutter-halving-end":@"native-loop-halving-end-stutter",
        @"stutter-phrase-end":@"native-stutter-last-bar",
        @"reverb":@"native-reverb-out",@"native-reverb-over-base":@"native-reverb-out",
        @"echo":@"native-echo-out",@"filter":@"native-filter-out",
        @"filter-nonbeat-audition":@"native-filter-out",
        @"underwater":@"native-lowpass-out-underwater",@"underwater-low-pass":@"native-lowpass-out-underwater",
        @"echo-delay":@"native-echo-out"};
    if(names[style]){
        if(![variant[@"variant"]isEqual:names[style]])return NO;
        if([style isEqual:@"native-reverb-over-base"])
            return [variant[@"knownPreset"]isEqual:@YES]&&
                [variant[@"effects"]unsignedIntValue]==(SGAutoDJEffectEQ|SGAutoDJEffectReverb)&&
                [variant[@"outgoingOnlyEffects"]unsignedIntValue]==SGAutoDJEffectReverb&&
                ([variant[@"eqStyleID"]intValue]==1||[variant[@"eqStyleID"]intValue]==4)&&
                isfinite(o.speedA)&&isfinite(o.speedB)&&o.speedA>0&&o.speedB>0;
        if([style isEqual:@"filter-nonbeat-audition"])
            return !o.beatmatched&&[variant[@"knownPreset"]boolValue]&&
                [variant[@"catalogueShapeOnly"]boolValue]&&[variant[@"filterStyleID"]intValue]==6&&
                [variant[@"volumeStyleID"]intValue]==6&&
                ([variant[@"eqStyleID"]intValue]==1||[variant[@"eqStyleID"]intValue]==4)&&
                [variant[@"effects"]unsignedIntValue]==(SGAutoDJEffectEQ|SGAutoDJEffectFilter)&&
                [variant[@"outgoingOnlyEffects"]unsignedIntValue]==SGAutoDJEffectFilter;
        // An overlap demonstration must also carry a native bass/EQ handover.
        // simpleCut has no EQ stage and cannot demonstrate that arrangement.
        if(![style hasPrefix:@"stutter-"])return o.beatmatched&&
            ([variant[@"eqStyleID"]intValue]==1||[variant[@"eqStyleID"]intValue]==4);
        return YES;
    }
    if([style isEqual:@"slow-down"])return [variant[@"variant"]isEqual:@"native-original"]&&
        o.beatmatched&&(o.speedA<.995||o.speedB<.995);
    if([style isEqual:@"speed-up"])return [variant[@"variant"]isEqual:@"native-original"]&&
        o.beatmatched&&(o.speedA>1.005||o.speedB>1.005);
    return NO;
}
#if SG_DRIVER
static BOOL SGNativeReverbOverBaseAuditionCandidate(SGStreamChoice *choice) {
    if(!choice||!choice.preset||!choice.variant)return NO;
    SGStreamOverlap *o=choice.overlap;NSDictionary *v=choice.variant;
    return [v[@"knownPreset"]isEqual:@YES]&&[v[@"variant"]isEqual:@"native-reverb-out"]&&
        [v[@"effects"]unsignedIntValue]==(SGAutoDJEffectEQ|SGAutoDJEffectReverb)&&
        [v[@"outgoingOnlyEffects"]unsignedIntValue]==SGAutoDJEffectReverb&&
        ([v[@"eqStyleID"]intValue]==1||[v[@"eqStyleID"]intValue]==4)&&
        isfinite(o.speedA)&&isfinite(o.speedB)&&o.speedA>0&&o.speedB>0;
}
#endif
enum { SGRecoverWithFilter = 2 };
static NSDictionary *SGStreamingPlan(NSData *response, NSString *outURI, NSString *inURI,
    double outgoingDuration, double incomingDuration, double outgoingPosition,
    double blendSeconds, uint64_t seed, BOOL audibleDJ, BOOL autoplayEchoEligible, NSString *audition,
    double earliestAllowedExitSourceSeconds, NSString *matchingRecipeSHA256, NSDictionary **candidateAuditOut, double presentationDuration, int retimeForPresentation, BOOL manualNext, NSString **error) {
    if (error) *error = nil;
    NSString *pairPreference = audibleDJ && !audition.length ?
        SGAutoDJPairPreference(SGAutoDJPairPreferenceKey(outURI, inURI)) : nil;
    if (!pairPreference.length && audibleDJ && !audition.length && !matchingRecipeSHA256.length) {
        pairPreference = [NSUserDefaults.standardUserDefaults stringForKey:SGAutoDJPreferredStyleKey];
    }
    if ([pairPreference isEqual:@"blocked"]) {
        if (candidateAuditOut) *candidateAuditOut = nil;
        SGStreamError(error, @"Smart AutoDJ was blocked for this ordered track pair");
        return nil;
    }
#if SG_DRIVER
    if(candidateAuditOut)*candidateAuditOut=nil;
#else
    (void)candidateAuditOut;
#endif
#if SG_DRIVER
    BOOL earlyFilterAudition = [audition isEqual:@"filter-early-sweep"];
    BOOL geometryLinearAudition = [audition isEqual:@"geometry-linear-8s"];
    BOOL phraseEQAudition = [audition isEqual:@"phrase-aligned-eq"];
    BOOL nativeReverbOverBaseAudition = [audition isEqual:@"native-reverb-over-base"];
    if (earlyFilterAudition) audition = @"filter-nonbeat-audition";
    const BOOL fullGainFilterAudition = [audition isEqual:@"filter-full-gain"];
    if (fullGainFilterAudition) audition = nil;
    if (matchingRecipeSHA256) {
        if (![matchingRecipeSHA256 isKindOfClass:NSString.class] || matchingRecipeSHA256.length != 64) {
            SGStreamError(error, @"Diagnostic recipe selector requires a 64-character SHA256"); return nil;
        }
        NSCharacterSet *hex = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"];
        if ([matchingRecipeSHA256 rangeOfCharacterFromSet:hex.invertedSet].location != NSNotFound) {
            SGStreamError(error, @"Diagnostic recipe selector is not a SHA256 hex digest"); return nil;
        }
        matchingRecipeSHA256 = matchingRecipeSHA256.lowercaseString;
    }
#else
    const BOOL phraseEQAudition=NO;
    if (matchingRecipeSHA256) { SGStreamError(error, @"Diagnostic recipe selection is unavailable"); return nil; }
#endif
    if (![response isKindOfClass:NSData.class] || response.length > SGStreamByteLimit ||
        !SGURI(outURI) || !SGURI(inURI) || !isfinite(outgoingDuration) || outgoingDuration <= 0 ||
        !isfinite(incomingDuration) || !isfinite(outgoingPosition) || outgoingPosition < 0 ||
        outgoingPosition >= outgoingDuration || !isfinite(blendSeconds) || blendSeconds <= 0 ||
        !isfinite(earliestAllowedExitSourceSeconds) || earliestAllowedExitSourceSeconds < 0) {
        SGStreamError(error, @"Invalid response size, track URI, duration or playback position"); return nil;
    }
    NSMutableArray<SGStreamChoice *> *parsed = SGParseResponse(response);
    if (!parsed) { SGStreamError(error, @"Malformed computed transitions protobuf or candidate limit exceeded"); return nil; }
#if SG_DRIVER
    NSDictionary *candidateAudit=nil;
#endif
    double incomingGridBPM = audibleDJ ? SGIncomingSourceGridBPM(parsed, outURI, inURI) : 0;
    if (incomingGridBPM > 0) {
        for (SGStreamChoice *choice in parsed) {
            if (choice.overlap.beatmatched) choice.overlap.bpmB = incomingGridBPM;
        }
    }
    NSMutableArray<SGStreamChoice *> *usable = [NSMutableArray array];
    NSArray *outLyrics = audibleDJ && !audition.length ? SGVocalIntervals(outURI) : @[];
    NSArray *inLyrics = audibleDJ && !audition.length ? SGVocalIntervals(inURI) : @[];
    BOOL preferFilter = [pairPreference isEqual:@"filter"];
    SGAutoDJStyleFamily preferredFamily = SGAutoDJStyleCrossfade;
    BOOL hasPreferredFamily = SGAuditionFamily(pairPreference, &preferredFamily);
    BOOL useModelEvidence = audibleDJ && !audition.length;
    NSArray *outModel = useModelEvidence ? SGSingVocalActivityForTrack(outURI,outgoingDuration) : nil;
    NSArray *inModel = useModelEvidence ? SGSingVocalActivityForTrack(inURI,incomingDuration) : nil;
    NSDictionary *outMap = useModelEvidence ? SGAutoDJMusicMapForTrack(outURI,outgoingDuration) : nil;
    NSDictionary *inMap = useModelEvidence ? SGAutoDJMusicMapForTrack(inURI,incomingDuration) : nil;
    NSArray *outVocalLines = SGVocalEvidence(SGVocalEvidence(outLyrics,outMap[@"vocals"]),outModel);
    NSArray *inActivity = inLyrics.count ? nil : SGSampledVocalIntervals(inMap[@"vocalActivity"],incomingDuration);
    NSArray *inVocalLines = SGVocalEvidence(SGVocalEvidence(SGVocalEvidence(inLyrics,inMap[@"vocals"]),inModel),inActivity);
    outVocalLines=SGDJIndexVoices(outVocalLines);
    inVocalLines=SGDJIndexVoices(inVocalLines);
    const BOOL shortenedPresentation = presentationDuration > 0 && presentationDuration < outgoingDuration;
    const double deadlineMs = presentationDuration * 1000.;
    BOOL hasNativeBeatmatchedOverlap=NO;
    // Presets of the same transition share one overlap and arrive together.
    SGStreamOverlap *lastRetimeInput = nil, *lastRetimedOverlap = nil;
    BOOL lastRetimeVocalConflict = NO, hasRetimeVocalConflict = NO;
    NSMutableDictionary<NSString *,NSNumber *> *effectRejections=[NSMutableDictionary dictionary];
#if SG_DRIVER
    NSMutableDictionary<NSString *,NSNumber *> *auditReasons=[NSMutableDictionary dictionary];
    NSMutableArray<NSDictionary *> *auditLongest=[NSMutableArray array];
    NSUInteger auditVariantDecisions=0,auditAdmitted=0;
#endif
    // Sparsity is stable per URI-pair seed. Most pairs retain the native arrangement; effects
    // are considered for one in four pairs and must still pass the same musical-quality floor.
    NSInteger stretchPercent = SGAutoDJStretchPercent();
    BOOL longOverlap = audibleDJ && !audition.length && !matchingRecipeSHA256.length && SGAutoDJPrefersLongOverlap();
    if (longOverlap) {
        SGStreamChoice *mapped=nil;
        for (SGStreamChoice *c in parsed) {
            SGStreamOverlap *o=c.overlap;
            if ((o.outURI && ![o.outURI isEqual:outURI]) || (o.inURI && ![o.inURI isEqual:inURI])) continue;
            if (o.beatmatched && o.hasBpmA && o.hasBpmB && c.preset.type==3 && o.bars>=4 &&
                fabs(log(o.bpmA/o.bpmB))>.002) {
                SGStreamOverlap *balanced=SGSharedPulse(o,o.bpmA,o.bpmB,stretchPercent,o.bars,o.raw);
                if (balanced) c.overlap=balanced;
            } else if (!mapped && parsed.count<SGStreamCandidateLimit) {
                mapped=SGMappedPhrase(c,outMap,inMap,stretchPercent,fmax(earliestAllowedExitSourceSeconds,outgoingPosition+3.),incomingDuration);
            }
        }
        if (mapped) [parsed addObject:mapped];
    }
    BOOL creativePair = seed % 4 == 0;
    const NSUInteger capacity = SGStreamCandidateLimit * 9;
    double bestScore = -INFINITY; NSUInteger considered = 0, rejected = 0;
    for (SGStreamChoice *native in parsed) {
        if (audibleDJ && !audition.length && !matchingRecipeSHA256.length) {
            SGStreamOverlap *anchored=SGSourceSpeedIncoming(native.overlap);
            if (!anchored) { ++rejected; continue; }
            if (stretchPercent && fabs(log(anchored.speedA)) > log(1.+stretchPercent/100.)+1e-6) {
                ++rejected; continue;
            }
        }
        hasNativeBeatmatchedOverlap |= native.overlap.beatmatched;
        if (stretchPercent > 0 && audibleDJ && !audition.length && native.overlap.beatmatched) {
            double maxRatio = 1. + stretchPercent / 100.;
            double a = native.overlap.speedA, b = native.overlap.speedB;
            if (a < 1./maxRatio-1e-6 || a > maxRatio+1e-6 || b < 1./maxRatio-1e-6 || b > maxRatio+1e-6) {
#if SG_DRIVER
                SGAuditReason(auditReasons,@"deck-stretch-limit");
#endif
                ++rejected;
                continue;
            }
        }
        if (!native.preset || native.preset.type < 1 || native.preset.type > 4 ||
            !native.preset.presetID ||
            !SGOverlapUsable(native.overlap, outURI, inURI, outgoingDuration, incomingDuration, outgoingPosition,
                native.preset.type == 2 || native.preset.type == 4, audibleDJ && !audition.length)) {
#if SG_DRIVER
            SGAuditReason(auditReasons,@"invalid-preset-or-source-geometry");
            SGAuditKeepLongest(auditLongest,SGAuditChoice(native,nil,@"rejected",@"invalid-preset-or-source-geometry"));
#endif
            ++rejected; continue; }
        if (native.overlap.startA / 1000. < earliestAllowedExitSourceSeconds) {
#if SG_DRIVER
            SGAuditReason(auditReasons,@"before-earliest-exit");
            SGAuditKeepLongest(auditLongest,SGAuditChoice(native,nil,@"rejected",@"before-earliest-exit"));
#endif
            ++rejected; continue; }
        SGStreamOverlap *o = native.overlap;
        BOOL fitsPresentation = o.startA + SGPresentationSpanMilliseconds(o) <= deadlineMs + .5;
        BOOL vocalConflict = NO;
        if (shortenedPresentation && !fitsPresentation && retimeForPresentation) {
            if (lastRetimeInput != o) {
                lastRetimeInput = o;
                lastRetimedOverlap = SGPresentationRetimedOverlap(o, deadlineMs,
                    fmax(outgoingPosition + 2., earliestAllowedExitSourceSeconds), outVocalLines, inVocalLines, outMap, inMap,
                    &lastRetimeVocalConflict);
            }
            if (!lastRetimedOverlap && lastRetimeVocalConflict && retimeForPresentation==SGRecoverWithFilter)
                lastRetimedOverlap=SGDeadlineGapFilter(o,deadlineMs,fmax(outgoingPosition+2.,earliestAllowedExitSourceSeconds),
                    outVocalLines,inVocalLines);
            o = lastRetimedOverlap;
            vocalConflict = lastRetimeVocalConflict;
        }
        if ((retimeForPresentation || (shortenedPresentation && !fitsPresentation)) && !o.presentationShiftMs && !o.postVocalTail) {
            hasRetimeVocalConflict |= vocalConflict;
#if SG_DRIVER
            NSString *reason = vocalConflict ? @"presentation-retime-vocal-conflict" : @"outside-current-presentation-window";
            SGAuditReason(auditReasons,reason);
            SGAuditKeepLongest(auditLongest,SGAuditChoice(native,nil,@"rejected",reason));
#endif
            ++rejected; continue;
        }
        // Only retry after the ordinary whole-bar planner found no DJ technique.
        // Keep the same cue and rates. Revalidate the filter through normal admission.
        BOOL filterRetry = retimeForPresentation == SGRecoverWithFilter;
        if (filterRetry && (!o.presentationShiftMs || o.beatmatched || o.duration < 2000 ||
            o.duration > 6000 || fabs(o.speedA-1.)>.000001 || fabs(o.speedB-1.)>.000001 ||
            SGVocalPhrasePenalty(o,outVocalLines,inVocalLines) > .5 ||
            (!o.postVocalTail && SGVoiceNear(outVocalLines,(o.startA+o.duration-150.)/1000.,deadlineMs/1000.)>0) ||
            !SGOverlapUsable(o,outURI,inURI,outgoingDuration,incomingDuration,outgoingPosition,NO,YES))) continue;
        if (o.postVocalTail && !SGOverlapUsable(o,outURI,inURI,outgoingDuration,incomingDuration,outgoingPosition,NO,YES)) continue;
        SGStreamPreset *activePreset=native.preset;
        if (o.postVocalTail || filterRetry) {
            const uint8_t simpleFade[]={8,1,16,1};
            activePreset=SGParsePreset([NSData dataWithBytes:simpleFade length:sizeof(simpleFade)]);
        }
        NSArray *variants = audibleDJ?SGAutoDJAudibleNativePresetVariants(activePreset.raw,o.beatmatched,o.bars,NULL):
            SGAutoDJNativePresetVariants(activePreset.raw, o.beatmatched, o.bars, NULL);
        for (NSDictionary *variant in variants) {
            if ((o.postVocalTail || filterRetry) && ![variant[@"variant"] isEqual:@"native-filter-out"]) continue;
            // Opaque effects are not evidence of a clean candidate. Spotify keeps its own
            // fallback when this version cannot establish a preset's bounded capabilities.
            if (![variant[@"knownPreset"] boolValue]) {
#if SG_DRIVER
                auditVariantDecisions++;SGAuditReason(auditReasons,@"unknown-native-preset");
                SGAuditKeepLongest(auditLongest,SGAuditChoice(native,variant,@"rejected",@"unknown-native-preset"));
#endif
                ++rejected; continue; }
            if (!audibleDJ && !audition.length && !creativePair && ![variant[@"variant"] isEqual:@"native-original"]) {
#if SG_DRIVER
                auditVariantDecisions++;SGAuditReason(auditReasons,@"creative-variant-sparsity-policy");
                SGAuditKeepLongest(auditLongest,SGAuditChoice(native,variant,@"rejected",@"creative-variant-sparsity-policy"));
#endif
                continue; }
            if(!SGAuditionVariant(audition,variant,native.overlap)){
#if SG_DRIVER
                auditVariantDecisions++;SGAuditReason(auditReasons,@"not-requested-technique");
                SGAuditKeepLongest(auditLongest,SGAuditChoice(native,variant,@"rejected",@"not-requested-technique"));
#endif
                continue;}
            if (++considered > capacity) break;
#if SG_DRIVER
            auditVariantDecisions++;
#endif
            SGAutoDJStyleInput input = {.beatmatched=o.beatmatched, .presetType=activePreset.type,
                .bars=o.bars, .durationSeconds=o.duration / 1000., .speedA=o.speedA, .speedB=o.speedB,
                .hasBpmA=o.hasBpmA, .hasBpmB=o.hasBpmB, .bpmA=o.bpmA, .bpmB=o.bpmB,
                .startASeconds=o.startA / 1000., .startBSeconds=o.startB / 1000.,
                .outDurationSeconds=outgoingDuration, .positionSeconds=outgoingPosition,
                .hasSilenceEvidence=outMap[@"trailingSilenceSeconds"] && inMap[@"leadingSilenceSeconds"],
                .leadingSilenceSeconds=[inMap[@"leadingSilenceSeconds"] doubleValue],
                .trailingSilenceSeconds=[outMap[@"trailingSilenceSeconds"] doubleValue],
                .effects=[variant[@"effects"] unsignedIntValue],
                .outgoingOnlyEffects=[variant[@"outgoingOnlyEffects"] unsignedIntValue],
                .rhythmEffectSeconds=o.duration/1000./o.speedA*[variant[@"rhythmEffectSpanFraction"]doubleValue]};
            SGAutoDJStyleFamily auditionFamily;
            SGAutoDJStyleResult strategy;
#if SG_DRIVER
            if(geometryLinearAudition){
                uint32_t allowed=SGAutoDJEffectEQ;
                if([variant[@"variant"]isEqual:@"native-filter-out"]&&
                   [variant[@"effects"]unsignedIntValue]==(SGAutoDJEffectEQ|SGAutoDJEffectFilter)&&
                   [variant[@"outgoingOnlyEffects"]unsignedIntValue]==SGAutoDJEffectFilter)
                    allowed|=SGAutoDJEffectFilter;
                strategy=(SGAutoDJStyleResult){.eligible=true,.qualityScore=0,
                    .effectsAllowed=allowed,.reasons=0,.family=SGAutoDJStyleCrossfade};
            }else
#endif
                strategy=audition.length&&SGAuditionFamily(audition,&auditionFamily)?
                    SGAutoDJStyleEvaluate(&input,auditionFamily):
                    hasPreferredFamily ? SGAutoDJStyleEvaluate(&input,preferredFamily) : SGAutoDJStyleBest(&input);
#if SG_DRIVER
            if(nativeReverbOverBaseAudition){
                if(input.effects!=(SGAutoDJEffectEQ|SGAutoDJEffectReverb)||
                   input.outgoingOnlyEffects!=SGAutoDJEffectReverb||
                   ![variant[@"variant"]isEqual:@"native-reverb-out"]){
                    strategy=(SGAutoDJStyleResult){.eligible=false};
                }else{
                    SGAutoDJStyleInput nativeBase=input;
                    nativeBase.effects&=~SGAutoDJEffectReverb;
                    nativeBase.outgoingOnlyEffects&=~SGAutoDJEffectReverb;
                    strategy=SGAutoDJStyleBest(&nativeBase);
                    if(strategy.eligible)strategy.effectsAllowed|=SGAutoDJEffectReverb;
                }
            }
#endif
            if (!strategy.eligible || (input.effects&~strategy.effectsAllowed)) {
#if SG_DRIVER
                SGAuditReason(auditReasons,@"technique-policy-ineligible");
                SGAuditKeepLongest(auditLongest,SGAuditChoice(native,variant,@"rejected",@"technique-policy-ineligible"));
#endif
                ++rejected; continue; }
            SGStreamChoice *choice = [SGStreamChoice new];
            choice.overlap=o; choice.preset=activePreset; choice.transitionRank=native.transitionRank;
            choice.presetRank=native.presetRank; choice.transitionScore=native.transitionScore;
            choice.presetScore=native.presetScore; choice.variant=variant; choice.strategy=strategy;
            if(phraseEQAudition){
                NSDictionary *span=SGPhraseSourceSpanEvidence(o);
                if(!SGHasFullOverlapArrangement(choice)||!SGHasSustainedPhraseSpan(o)||!span||
                   [span[@"outgoingBeatError"]doubleValue]>.20||[span[@"incomingBeatError"]doubleValue]>.20||
                   ![span[@"interDeckDriftBeats"]isKindOfClass:NSNumber.class]||
                   [span[@"interDeckDriftBeats"]doubleValue]>.25||SGEstimatedBeatDrift(o)>.25){
#if SG_DRIVER
                    SGAuditReason(auditReasons,@"phrase-aligned-eq-audition-evidence-missing");
                    SGAuditKeepLongest(auditLongest,SGAuditChoice(native,variant,@"rejected",@"phrase-aligned-eq-audition-evidence-missing"));
#endif
                    ++rejected;continue;
                }
            }
            if(o.beatmatched&&o.bars==2&&!SGTechniqueArrangement(choice,SGChoiceTechnique(choice),NO,NO)){
#if SG_DRIVER
                SGAuditReason(auditReasons,@"two-bar-arrangement-ineligible");
                SGAuditKeepLongest(auditLongest,SGAuditChoice(native,variant,@"rejected",@"two-bar-arrangement-ineligible"));
#endif
                ++rejected;continue;}
            NSString *admissionFailure=audition.length?nil:SGAutomaticEffectRejection(choice);
            if(!audition.length&&activePreset.presetID==2&&[variant[@"variant"]isEqual:@"native-filter-out"]&&
               (fabs(o.speedA-1.)>.001||fabs(o.speedB-1.)>.001||!(SGEstimatedBeatDrift(o)<=.25)||
                !SGTechniqueArrangement(choice,SGAutoDJTechniqueFilter,NO,NO)))
                admissionFailure=@"full-overlap-filter-needs-aligned-unity-rate-phrase";
            if(admissionFailure){
                effectRejections[admissionFailure]=@([effectRejections[admissionFailure]unsignedIntegerValue]+1);
#if SG_DRIVER
                SGAuditReason(auditReasons,admissionFailure);
                SGAuditKeepLongest(auditLongest,SGAuditChoice(native,variant,@"rejected",admissionFailure));
#endif
                ++rejected;continue;
            }
            SGAutoDJTechnique requested=audition.length?SGAuditionTechnique(audition):SGAutoDJTechniqueFallback;
            BOOL requestedArrangement=SGTechniqueArrangement(choice,requested,YES,[audition isEqual:@"filter-nonbeat-audition"]);
#if SG_DRIVER
            if(nativeReverbOverBaseAudition)requestedArrangement=SGNativeReverbOverBaseAuditionCandidate(choice);
#endif
            if(requested!=SGAutoDJTechniqueFallback&&(SGAuditionChoiceTechnique(choice,audition)!=requested||!requestedArrangement)){
#if SG_DRIVER
                SGAuditReason(auditReasons,@"requested-technique-ineligible");
                SGAuditKeepLongest(auditLongest,SGAuditChoice(native,variant,@"rejected",@"requested-technique-ineligible"));
#endif
                ++rejected;continue;}
            if (preferFilter &&
                (SGChoiceTechnique(choice) != SGAutoDJTechniqueFilter ||
                 !SGTechniqueArrangement(choice, SGAutoDJTechniqueFilter, NO, NO))) {
                ++rejected;
                continue;
            }
            choice.score=SGChoiceScore(choice, outgoingDuration, blendSeconds, creativePair, audibleDJ);
            bestScore=fmax(bestScore,choice.score); [usable addObject:choice];
#if SG_DRIVER
            auditAdmitted++;SGAuditReason(auditReasons,@"admitted-before-ranking");
            SGAuditKeepLongest(auditLongest,SGAuditChoice(choice,variant,@"admitted-before-ranking",@""));
#endif
        }
    }
#if SG_DRIVER
    if(parsed.count==0)SGAuditReason(auditReasons,@"native-candidate-count-zero");
    candidateAudit=@{@"version":@1,@"status":usable.count?@"decoded-candidates":@"no-admissible-candidates",
        @"responseBytes":@(response.length),@"responseSHA256":SGRecipeSHA256(response)?:NSNull.null,
        @"outgoingURI":outURI,@"incomingURI":inURI,@"outgoingDurationSeconds":@(outgoingDuration),
        @"incomingDurationSeconds":@(incomingDuration),@"outgoingPositionSeconds":@(outgoingPosition),
        @"earliestAllowedExitSourceSeconds":@(earliestAllowedExitSourceSeconds),@"decodedChoiceCount":@(parsed.count),
        @"variantDecisionCount":@(auditVariantDecisions),@"admittedBeforeRankingCount":@(auditAdmitted),
        @"plannerRejectedCount":@(rejected),@"reasonCounts":[auditReasons copy],
        @"longestCandidates":[auditLongest copy],@"candidateDetailCap":@12};
    if(candidateAuditOut)*candidateAuditOut=candidateAudit;
#endif
    if (!usable.count) {
        if (hasRetimeVocalConflict && retimeForPresentation==1) {
            NSDictionary *retryAudit=nil;
            NSDictionary *retry=SGStreamingPlan(response,outURI,inURI,outgoingDuration,incomingDuration,
                outgoingPosition,blendSeconds,seed,audibleDJ,autoplayEchoEligible,audition,earliestAllowedExitSourceSeconds,
                matchingRecipeSHA256,candidateAuditOut?&retryAudit:NULL,presentationDuration,SGRecoverWithFilter,manualNext,NULL);
            if ([retry[@"djMixCandidate"] boolValue]) {
                if (candidateAuditOut) *candidateAuditOut=retryAudit;
                return retry;
            }
        }
        if (hasRetimeVocalConflict) effectRejections[@"presentation-retime-vocal-conflict"] = @YES;
        SGStreamError(error,audition.length?
        [NSString stringWithFormat:@"No eligible native candidate for style audition %@; no fallback substituted",audition]:
        effectRejections.count?[NSString stringWithFormat:@"No admissible automatic candidate: %@",
            [[[effectRejections allKeys]sortedArrayUsingSelector:@selector(compare:)]componentsJoinedByString:@", "]]:
        @"No valid native streaming overlap/preset remains"); return nil; }
    if(audition.length&&SGAuditionTechnique(audition)==SGAutoDJTechniqueLoop){
        NSMutableArray *full=[NSMutableArray array];
        for(SGStreamChoice *c in usable)if([c.variant[@"volumeStyleID"]intValue]==7)[full addObject:c];
        if(full.count){usable=full;bestScore=-INFINITY;for(SGStreamChoice*c in usable)bestScore=fmax(bestScore,c.score);}
    }
    NSArray<SGStreamChoice *> *admittedCues = usable;
    BOOL hasTechnique=NO, selectedCleanEnergyHandoff=NO;
    if(audibleDJ&&!audition.length){
        double cueDeadline = presentationDuration > 0 ? fmin(presentationDuration, outgoingDuration) : outgoingDuration;
        // With only short 1x handoffs and consistent, incompatible native tempos,
        // the same bounded outgoing filter also fits ordered artist and queue pairs.
        BOOL allowShortFilter = autoplayEchoEligible || (SGAllNativeGeometriesShortNonbeat1x(parsed) &&
            SGIncompatibleNativeTempoEvidence(parsed, parsed.firstObject.overlap) != nil);
        NSArray *techniques = SGMusicalChoices(usable, cueDeadline, allowShortFilter, manualNext, longOverlap, outVocalLines, inVocalLines, outMap, inMap);
        if (techniques.count) {
            usable = [techniques mutableCopy];
            selectedCleanEnergyHandoff = ((SGStreamChoice *)techniques.firstObject).techniqueTier == SGCleanHandoffTier;
            hasTechnique = !selectedCleanEnergyHandoff;
            bestScore = -INFINITY;
            for (SGStreamChoice *c in usable) {
                if (hasTechnique) c.score = SGTechniqueScore(c, SGChoiceTechnique(c), cueDeadline, usable);
                bestScore = fmax(bestScore, c.score);
            }
        }
    }
    if (hasTechnique && usable.count>1 && !matchingRecipeSHA256.length && !audition.length) {
        NSDictionary *profile=SGDJPairProfile(outURI,inURI);
        // Relative penalties preserve the calibrated score of an only cue
        // and cannot promote a rejected preset back into the musical pool.
        double peak=-INFINITY;
        NSMutableArray *deltas=[NSMutableArray arrayWithCapacity:usable.count];
        for (SGStreamChoice *c in usable) {
            SGDJFeatures features=SGDJFeaturesForChoice(c,outVocalLines,inVocalLines,inMap);
            double delta=SGDJAdjustment(features,profile,longOverlap);
            if (![profile[@"style"] isEqual:@"Automatic"] &&
                SGDJMatchesRequestedStyle(profile[@"style"],features,SGDJMixBeat(c.overlap))) delta+=2.;
            if ([profile[@"recipe"] length] && [profile[@"recipe"] isEqual:SGRecipeSHA256(SGEncodedRecipe(c))]) delta+=5.;
            [deltas addObject:@(delta)];
            peak=fmax(peak,delta);
        }
        bestScore=-INFINITY;
        NSUInteger i=0;
        for (SGStreamChoice *c in usable) {
            c.score+=fmax(-5.,[deltas[i++] doubleValue]-peak);
            bestScore=fmax(bestScore,c.score);
        }
    }
    // The user chose a style for this occurrence. Constrain the reducer to
    // matching, already admissible cues before tie-breaking across presets.
    if (audibleDJ && !audition.length && !matchingRecipeSHA256.length && usable.count>1) {
        NSString *requested=SGDJPairProfile(outURI,inURI)[@"style"];
        if (requested.length && ![requested isEqual:@"Automatic"]) {
            NSMutableArray *matching=[NSMutableArray array];
            double bestMatch=-INFINITY;
            for (SGStreamChoice *c in usable) {
                if (!isfinite(c.score) || c.score<bestScore-2.) continue;
                SGDJFeatures f=SGDJFeaturesForChoice(c,outVocalLines,inVocalLines,inMap);
                if (!SGDJMatchesRequestedStyle(requested,f,SGDJMixBeat(c.overlap))) continue;
                if (SGDJStemKind(requested) && ![requested isEqual:@"Mashup"]) {
                    NSDictionary *analysis=SGDJDescribe(c.overlap,f,outMap,inMap,outVocalLines,inVocalLines);
                    if ([requested isEqual:@"Double Drop"] && ![analysis[@"doubleDrop"] boolValue]) continue;
                    if ([requested isEqual:@"Hook Swap"] && ![analysis[@"hook"] boolValue]) continue;
                    if (([requested isEqual:@"Acapella Bridge"] || [requested isEqual:@"Extended Mashup"]) &&
                        [analysis[@"voice"] doubleValue]<=.25) continue;
                }
                [matching addObject:c]; bestMatch=fmax(bestMatch,c.score);
            }
            if (matching.count) { usable=matching; bestScore=bestMatch; }
        }
    }
    // Variation never rescues a materially weaker transition. Select only the near-best
    // cohort, then use the recovered deterministic reducer for safe ties and musical variety.
    NSMutableArray<SGStreamChoice *> *finalists = [NSMutableArray array];
    NSMutableData *candidateBytes = [NSMutableData dataWithLength:capacity * sizeof(SGAutoDJCandidate)];
    NSMutableData *scratchBytes = [NSMutableData dataWithLength:capacity * sizeof(SGAutoDJSelectionEntry)];
    SGAutoDJCandidate *candidates = candidateBytes.mutableBytes;
    for (SGStreamChoice *choice in usable) {
        BOOL exactRecipeMatch=matchingRecipeSHA256&&
            [SGRecipeSHA256(SGEncodedRecipe(choice)) isEqual:matchingRecipeSHA256];
        BOOL exactDiagnosticPin=phraseEQAudition&&exactRecipeMatch;
        if ((choice.score >= bestScore - 2 || exactDiagnosticPin) &&
            (!matchingRecipeSHA256 || exactRecipeMatch)) {
        // The legacy reducer's genre-family priority is retained for its public
        // legacy entry. Primary-technique planning uses one common tier.
        candidates[finalists.count]=(SGAutoDJCandidate){audibleDJ&&!audition.length?SGAutoDJBeatMatchedCrossfade:SGStrategyAlgorithm(choice.strategy.family), choice.preset.presetID, choice.score};
        [finalists addObject:choice];
        }
    }
    if (!finalists.count) {
        SGStreamError(error, matchingRecipeSHA256 ?
            @"Pinned recipe is not an admissible candidate in this native response" :
            @"No candidate remains in the quality cohort");
        return nil;
    }
    SGAutoDJSelection selection;
    if (SGAutoDJSelect(candidates, finalists.count, seed, scratchBytes.mutableBytes, capacity, &selection) != SGAutoDJOK) {
        SGStreamError(error, @"Streaming transition selection failed"); return nil;
    }
    SGStreamChoice *choice = finalists[selection.candidateIndex]; SGStreamOverlap *o = choice.overlap;
    // Rank original proposals (including their grid evidence and diagnostic hashes).
    // Update the selected wire data and rate metadata together before any retiming.
    if (audibleDJ && !audition.length && !matchingRecipeSHA256.length) {
        SGStreamOverlap *anchored=SGSourceSpeedIncoming(o);
        if (!anchored) return nil;
        o.raw=anchored.raw;
        o.speedA=anchored.speedA;
        o.speedB=anchored.speedB;
    }
    if (audibleDJ && !audition.length && !o.measuredContrast) {
        o.contrast = SGMeasureContrast(o,outMap,inMap);
        o.measuredContrast = YES;
    }
    // Moving a short track's fade to 82% and padding it to 20 s can
    // consume a quarter of the song. Keep the native cue on both decks
    // when neither a beat match nor vocal timing on both sides supports it.
    BOOL keepShortNative=!o.beatmatched && outgoingDuration>0 && outgoingDuration<100. &&
        (!outVocalLines.count || !inVocalLines.count);
    BOOL extendedOverlap=NO;
    if (longOverlap && !keepShortNative && !retimeForPresentation && !o.presentationShiftMs &&
        (choice.preset.type==1 || choice.preset.type==3) && o.duration>=2000 && incomingDuration>0) {
        double originalEnd=(double)o.startA+o.duration;
        double earliest=ceil(1000.*fmax(earliestAllowedExitSourceSeconds,outgoingPosition+3.));
        double end=fmin(originalEnd, outgoingDuration*820.);
        BOOL plain=!o.beatmatched && choice.preset.type==1 &&
            fabs(o.speedA-1.)<.000001 && fabs(o.speedB-1.)<.000001;
        double length=o.duration;
        if (plain) {
            double available=fmin(originalEnd-earliest,incomingDuration*1000.-o.startB);
            length=fmax(length,fmin(20000.,floor(available)));
        }
        double start=fmax(earliest,end-length);
        if (o.beatmatched && o.hasBpmA && o.bpmA>0) {
            double bar=240000./o.bpmA;
            start=o.startA-floor(fmax(0.,o.startA-start)/bar)*bar;
        }
        if (start<o.startA && SGVoiceNear(outVocalLines,start/1000.,originalEnd/1000.)>0) {
            // Preserve the sung outro and its original fade envelope.
            start=o.startA; length=o.duration;
        }
        if (start<=o.startA && start+length<=originalEnd+.01 && start<=INT32_MAX &&
            (start<o.startA-500 || length>o.duration+500)) {
            SGStreamOverlap *early=SGParseOverlap(SGRewriteVarintGeometry(o.raw,(int32_t)llround(start),o.startB,(int32_t)length));
            if (early && SGOverlapUsable(early,outURI,inURI,outgoingDuration,incomingDuration,outgoingPosition,NO,YES)) {
                early.bpmB=o.bpmB;
                early.contrast=SGMeasureContrast(early,outMap,inMap);
                early.measuredContrast=YES;
                extendedOverlap=length>o.duration;
                choice.overlap=o=early;
            }
        }
    }
    if (longOverlap && !keepShortNative && !retimeForPresentation && !o.presentationShiftMs &&
        (choice.preset.type==1 || choice.preset.type==3) && incomingDuration>=45 && o.duration>=2000) {
        double span=SGOverlapPlaybackSeconds(o)*(o.beatmatched?o.speedB:1.);
        double latest=fmin(75.,fmin(incomingDuration*.45,incomingDuration-span-3.));
        double original=o.startB/1000., cue=NAN, best=-INFINITY;
        double bar=o.hasBpmB && o.bpmB>=40 && o.bpmB<=240 ? 240./o.bpmB : 0.;
        // Let B's voice arrive after its gain has come up. Prefer a sung
        // section entrance over a line in the middle of an existing verse.
        for (NSDictionary *line in inVocalLines) {
            double voice=[line[@"start"] doubleValue];
            if (!(voice>=4. && voice<=latest) || [line[@"weight"] doubleValue]<=0) continue;
            double lead=fmin(4.,span*.22);
            double start=fmax(0.,voice-lead);
            if (o.beatmatched) {
                if (!bar) continue;
                start=original+floor((start-original)/bar)*bar;
            }
            if (start<2. || start>latest) continue;
            double score=4.*SGNearLandmark(inMap[@"sectionStarts"],voice,1.5) +
                (SGVoiceNear(inVocalLines,voice-2.,voice-.15)==0 ? 2. : 0.) -
                .012*voice;
            if (score>best) { best=score; cue=start; }
        }
        if (!isfinite(cue) && original<2.) {
            for (NSNumber *marker in inMap[@"sectionStarts"]) {
                double start=marker.doubleValue;
                if (start>=4. && start<=latest) { cue=start; break; }
            }
            if (!isfinite(cue)) cue=original+(bar?4.*bar:8.);
            if (o.beatmatched) cue=bar?original+round((cue-original)/bar)*bar:NAN;
        }
        if (isfinite(cue) && cue>=2. && cue<=latest && fabs(original-cue)>.1) {
            SGStreamOverlap *entry=SGParseOverlap(SGRewriteVarintGeometry(o.raw,o.startA,(int32_t)llround(cue*1000.),o.duration));
            if (entry && SGOverlapUsable(entry,outURI,inURI,outgoingDuration,incomingDuration,outgoingPosition,NO,YES)) {
                entry.bpmB=o.bpmB;
                entry.contrast=SGMeasureContrast(entry,outMap,inMap);
                entry.measuredContrast=YES;
                choice.overlap=o=entry;
            }
        }
    }
    NSDictionary *localEchoTempoEvidence=nil;
    const BOOL localEchoShortMismatchedClass=!extendedOverlap&&audibleDJ&&autoplayEchoEligible&&!audition.length&&!retimeForPresentation&&
        fabs(o.contrast.energyStep) < SGStrongEnergyStep && SGSungTailOverlap(o,outVocalLines,inVocalLines) <= 0 &&
        SGAllNativeGeometriesShortNonbeat1x(parsed)&&
        (localEchoTempoEvidence=SGIncompatibleNativeTempoEvidence(parsed,o))!=nil;
#if SG_DRIVER
    NSString *baselineFilterSHA256 = nil;
    if (fullGainFilterAudition) {
        NSDictionary *variant = choice.variant;
        if (!hasTechnique || !o.beatmatched ||
            ![variant[@"variant"] isEqual:@"native-filter-out"] ||
            ![variant[@"catalogueShapeOnly"] boolValue] ||
            [variant[@"volumeStyleID"] intValue] != 6 ||
            [variant[@"filterStyleID"] intValue] != 6 ||
            [variant[@"effects"] unsignedIntValue] != (SGAutoDJEffectEQ | SGAutoDJEffectFilter) ||
            !(SGEstimatedBeatDrift(o) <= .25)) {
            SGStreamError(error, @"Full-overlap gain audition needs a matched automatic filter with native volume style 6");
            return nil;
        }
        baselineFilterSHA256 = SGRecipeSHA256(SGEncodedRecipe(choice));
        NSData *preset = SGFullGainFilterPreset(variant[@"preset"]);
        if (!preset) {
            SGStreamError(error, @"Could not replace native volume style for the audition");
            return nil;
        }
        NSMutableDictionary *withFullGain = [variant mutableCopy];
        withFullGain[@"preset"] = preset;
        withFullGain[@"volumeStyleID"] = @7;
        choice.variant = withFullGain;
    }
    if (earlyFilterAudition) {
        // Only this diagnostic uses the override, after the regular nonbeat
        // audition admits a known catalogue preset without explicit curves.
        NSMutableDictionary *variant = [choice.variant mutableCopy];
        variant[@"preset"] = SGEarlyOutgoingFilterPreset(variant[@"preset"]);
        choice.variant = variant;
    }
    if(geometryLinearAudition){
        const int32_t targetDuration=8000;
        const int64_t endA=(int64_t)o.startA+o.duration;
        const int64_t startA=endA-targetDuration;
        const uint32_t selectedEffects=[choice.variant[@"effects"]unsignedIntValue];
        const uint32_t selectedOutgoingEffects=[choice.variant[@"outgoingOnlyEffects"]unsignedIntValue];
        const BOOL nativeOriginal=[choice.variant[@"variant"]isEqual:@"native-original"]&&
            (selectedEffects&~SGAutoDJEffectEQ)==0&&selectedOutgoingEffects==0;
        const BOOL nativeFilter=[choice.variant[@"variant"]isEqual:@"native-filter-out"]&&
            selectedEffects==(SGAutoDJEffectEQ|SGAutoDJEffectFilter)&&selectedOutgoingEffects==SGAutoDJEffectFilter&&
            [choice.variant[@"knownPreset"]isEqual:@YES]&&[choice.variant[@"filterStyleID"]unsignedIntValue]>0;
        if(o.beatmatched||fabs(o.speedA-1)>=.000001||fabs(o.speedB-1)>=.000001||
           (!nativeOriginal&&!nativeFilter)||startA<=0||startA>INT32_MAX||
           endA>outgoingDuration*1000.||startA<=(outgoingPosition+12.)*1000.||
           incomingDuration<=0||
           ((int64_t)o.startB+targetDuration)>incomingDuration*1000.){
            SGStreamError(error,@"Linear geometry audition needs an exact nonbeat native pair with 8 seconds of source on both decks and a safe outgoing lead");return nil;
        }
        NSData *overlap=SGRewriteVarintGeometry(o.raw,(int32_t)startA,o.startB,targetDuration);
        NSData *preset=SGPresetWithVolumeStyle(choice.variant[@"preset"],1);
        if(!overlap||!preset){SGStreamError(error,!overlap?@"Could not encode bounded overlap geometry audition":@"Could not encode linear volume preset");return nil;}
        o.raw=overlap;o.startA=(int32_t)startA;o.duration=targetDuration;
        NSMutableDictionary *variant=[choice.variant mutableCopy];variant[@"preset"]=preset;variant[@"volumeStyleID"]=@1;
        choice.variant=variant;
    }
#endif
    NSDictionary *shaping=audibleDJ && !audition.length && !matchingRecipeSHA256.length && hasTechnique ?
        SGShapeSelectedHandoff(choice,outMap,inMap,outVocalLines,inVocalLines) : nil;
    NSString *liveStyle=audibleDJ && !audition.length && !matchingRecipeSHA256.length ?
        SGDJClassify(SGDJFeaturesForChoice(choice,outVocalLines,inVocalLines,inMap)) : nil;
    BOOL layeredGain=longOverlap && o.duration>=2000 && (choice.preset.type==1 || choice.preset.type==3) &&
        [choice.variant[@"catalogueShapeOnly"] boolValue] &&
        ([choice.variant[@"effects"] unsignedIntValue] & ~(SGAutoDJEffectEQ|SGAutoDJEffectFilter))==0;
    if (layeredGain) {
        NSData *source=choice.variant[@"preset"];
        SGWire reader=SGReader(source); SGField field; NSUInteger offset=0;
        NSMutableData *preset=[NSMutableData data];
        while (SGNext(&reader,&field)) {
            if (field.number!=6 && field.number!=7)
                [preset appendBytes:reader.bytes+offset length:reader.cursor-offset];
            offset=reader.cursor;
        }
        if (!reader.bad) {
            double at[]={0,.15,.5,.85,1};
            double outgoing[]={1,.62,.50,.38,0}, incoming[]={0,.38,.50,.62,1};
            if ([liveStyle isEqual:@"Mashup"]) {
                at[1]=.25; at[2]=.50; at[3]=.65;
                outgoing[1]=.73; outgoing[2]=.61; outgoing[3]=.56;
                incoming[1]=.27; incoming[2]=.39; incoming[3]=.44;
            } else if ([liveStyle isEqual:@"Drop Mix"] && o.bars>=4 && o.bars%2==0) {
                // Concentrate the energy switch around the middle downbeat.
                at[1]=.455; at[3]=.545;
                outgoing[1]=.91; outgoing[3]=.09;
                incoming[1]=.09; incoming[3]=.91;
            }
            double delta=[shaping[@"outgoingRelativeLevelDB"] doubleValue];
            for (NSUInteger i=1;i<4;i++) {
                if (delta>0) outgoing[i]*=pow(10.,-delta/20.);
                if (delta<0) incoming[i]*=pow(10.,delta/20.);
            }
            SGPutMessage(preset,6,SGShapeCurve(at,outgoing,5));
            SGPutMessage(preset,7,SGShapeCurve(at,incoming,5));
            NSMutableDictionary *variant=[choice.variant mutableCopy];
            variant[@"preset"]=preset;
            choice.variant=variant;
        } else layeredGain=NO;
    }
    NSData *recipe = SGEncodedRecipe(choice);
    NSMutableDictionary *result=[@{ @"recipe": [recipe base64EncodedStringWithOptions:0],
        @"recipeSHA256": SGRecipeSHA256(recipe) ?: NSNull.null,
        @"nativeResponseSHA256": SGRecipeSHA256(response) ?: NSNull.null,
        @"selectionSeed": [NSString stringWithFormat:@"%llu",(unsigned long long)seed],
        @"startAms": @(o.startA), @"startBms": @(o.startB), @"durationMs": @(o.duration),
        @"bpmA": o.hasBpmA ? @(o.bpmA) : NSNull.null,
        @"bpmB": o.hasBpmB ? @(o.bpmB) : NSNull.null,
        @"incomingEndSourceSeconds": @(o.beatmatched ? o.startB/1000. + (o.duration/1000.)*o.speedB/o.speedA : o.startB/1000. + o.duration/1000.),
        @"renderDurationSeconds": @(SGOverlapPlaybackSeconds(o)),
        @"earliestAllowedExitSourceSeconds": @(earliestAllowedExitSourceSeconds),
        @"speedA": @(o.speedA), @"speedB": @(o.speedB), @"durationBars": @(o.bars),
        @"isBeatmatched": @(o.beatmatched), @"presetID": @(choice.preset.presetID), @"presetType": @(choice.preset.type),
        @"algorithm": @(candidates[selection.candidateIndex].algorithm), @"selectionScore": @(choice.score),
        @"strategy": @(SGAutoDJStyleFamilyName(choice.strategy.family)), @"strategyQuality": @(choice.strategy.qualityScore),
        @"effectVariant": choice.variant[@"variant"], @"effects": choice.variant[@"effects"],
        @"volumeStyleID":choice.variant[@"volumeStyleID"],@"eqStyleID":choice.variant[@"eqStyleID"],
        @"filterStyleID":choice.variant[@"filterStyleID"],@"fxStyleID":choice.variant[@"fxStyleID"],
        @"loopStyleID":choice.variant[@"loopStyleID"],
        @"rhythmEffectSpanFraction":choice.variant[@"rhythmEffectSpanFraction"],
        @"rhythmEffectMaxSeconds":@(o.duration/1000./o.speedA*[choice.variant[@"rhythmEffectSpanFraction"]doubleValue]),
        @"rhythmWindowRenderVerified":choice.variant[@"rhythmWindowRenderVerified"]?:NSNull.null,
        @"outgoingOnlyEffects": choice.variant[@"outgoingOnlyEffects"], @"knownPreset": choice.variant[@"knownPreset"],
        @"speedChange": (o.speedA < .999 || o.speedB < .999) && (o.speedA > 1.001 || o.speedB > 1.001) ? @"slows-and-speeds" :
            (o.speedA < .999 || o.speedB < .999) ? @"slows-down" : (o.speedA > 1.001 || o.speedB > 1.001) ? @"speeds-up" : @"none",
        @"creativePair": @(creativePair), @"qualityFloor": @(bestScore - 2),
        @"nativeTransitionRank": @(choice.transitionRank), @"nativePresetRank": @(choice.presetRank),
        @"nativeTransitionScore": isfinite(choice.transitionScore) ? @(choice.transitionScore) : NSNull.null,
        @"nativePresetScore": isfinite(choice.presetScore) ? @(choice.presetScore) : NSNull.null,
        @"candidateCount": @(usable.count), @"preferredCount": @(selection.preferredCount),
        @"automaticEffectRejections": [effectRejections copy],
        @"finalistCount": @(finalists.count), @"consideredCount": @(considered), @"rejectedCount": @(rejected),
        @"selectionDraw": @(selection.draw), @"totalWeight": @(selection.totalWeight) } mutableCopy];
    if (shaping) [result addEntriesFromDictionary:shaping];
    if (inActivity.count) result[@"incomingVocalActivitySamplesUsed"]=@YES;
    if (o.postVocalTail) result[@"postVocalTailHandoff"]=@YES;
    if (o.shortenedForVocals) result[@"shortenedForVocals"]=@YES;
    if (o.incomingShiftMs) result[@"incomingRetimeShiftMilliseconds"]=@(o.incomingShiftMs);
    if (layeredGain) result[@"sustainedTwoDeckGain"]=@YES;
    if (extendedOverlap) result[@"extendedUnityRateOverlap"]=@YES;
    result[@"mixBeatSeconds"]=@(SGDJMixBeat(o));
    if (liveStyle) {
        SGDJFeatures finalFeatures=SGDJFeaturesForChoice(choice,outVocalLines,inVocalLines,inMap);
        NSString *requested=SGDJPairProfile(outURI,inURI)[@"style"];
        // One blend can qualify for several styles. Describe the selected
        // technique only if the final, possibly retimed geometry still fits.
        if (requested.length && ![requested isEqual:@"Automatic"] && !SGDJKind(requested) &&
            (!SGDJStemKind(requested) || [requested isEqual:@"Mashup"]) &&
            SGDJMatchesRequestedStyle(requested,finalFeatures,SGDJMixBeat(o))) liveStyle=requested;
        result[@"transitionStyle"]=liveStyle;
        NSMutableDictionary *detail=[SGDJDescribe(o,finalFeatures,outMap,inMap,outVocalLines,inVocalLines) mutableCopy];
        SGDJFrameLead(detail,o,outVocalLines,inVocalLines);
        result[@"dj"]=[detail copy];
    }
    if (manualNext) result[@"manualNext"] = @YES;
    if(o.presentationShiftMs){result[@"presentationRetimedByWholeBars"]=@(!o.postVocalTail);
        result[@"presentationShiftMilliseconds"]=@(o.presentationShiftMs);}
#if SG_DRIVER
    if(candidateAudit)result[@"nativeCandidateAudit"]=candidateAudit;
    if (matchingRecipeSHA256) {
        result[@"requestedRecipeSHA256"] = matchingRecipeSHA256;
        result[@"diagnosticComparisonStatus"] = @"comparable";
    }
#endif
    if (presentationDuration > 0) result[@"presentationDurationSeconds"] = @(presentationDuration);
    if(o.beatmatched){
        NSDictionary *phraseEvidence=SGPhraseSourceSpanEvidence(o);
        NSString *phraseQualification=SGPhraseSpanQualification(choice,SGChoiceTechnique(choice));
        if(phraseEvidence)result[@"phraseSourceSpanEvidence"]=phraseEvidence;
        if(phraseQualification)result[@"phraseSpanQualification"]=phraseQualification;
    }
    if (incomingGridBPM > 0 && o.beatmatched) result[@"incomingTempoBasis"] = @"native-cue-grid";
    if(audibleDJ){result[@"soundTarget"]=@"audible-dj";
        result[@"volumeStyleID"]=choice.variant[@"volumeStyleID"];result[@"eqStyleID"]=choice.variant[@"eqStyleID"];
        result[@"listeningVerified"]=@NO;
        result[@"earlyLongMixCandidate"]=@(SGEarlyLongMix(choice,outgoingDuration));
        result[@"sourceSecondsBeforeEnd"]=@(outgoingDuration-o.startA/1000.);
        result[@"overlapPlaybackSeconds"]=@(o.duration/1000./o.speedA);
        double drift=SGEstimatedBeatDrift(o);
        if(isfinite(drift))result[@"estimatedBeatDriftBeats"]=@(drift);
        result[@"vocalSuitability"]=@"unknown";
        if (!audition.length) {
            NSDictionary *bridge = SGTempoBridge(o,admittedCues,outMap,inMap);
            if (bridge) result[@"tempoBridge"] = bridge;
            result[@"timedLyricCoverage"] = outLyrics.count ?
                (inLyrics.count ? @"both-tracks" : @"outgoing-only") :
                (inLyrics.count ? @"incoming-only" : @"unavailable");
            if (outMap || inMap) {
                NSString *outKey = SGCamelotLabel(SGRangeAt(outMap[@"keyRanges"],o.startA/1000.));
                NSString *inKey = SGCamelotLabel(SGRangeAt(inMap[@"keyRanges"],o.startB/1000.));
                if (outKey && inKey) result[@"camelotAtCues"] = [NSString stringWithFormat:@"%@ → %@",outKey,inKey];
                result[@"musicUnderstandingCoverage"] = outMap ? (inMap ? @"both-tracks" : @"outgoing-only") : @"incoming-only";
                if (o.contrast.hasEnergy) {
                    result[@"energyContrast"] = @(fabs(o.contrast.energyStep));
                    if (fabs(o.contrast.energyStep) >= SGStrongEnergyStep)
                        result[@"energyDirection"] = o.contrast.energyStep > 0 ? @"lift" : @"release";
                }
                if (hasTechnique) {
                    result[@"musicUnderstandingBoundaryScore"] = @(choice.structureScore);
                    if (choice.tonalPenalty > 0) result[@"tonalBlendPenalty"] = @(choice.tonalPenalty);
                    if (o.contrast.loudness > 0) result[@"loudnessMismatchPenalty"] = @(o.contrast.loudness);
                    if (o.contrast.pace > 0) result[@"paceMismatchPenalty"] = @(o.contrast.pace);
                }
            }
            if (outModel.count || inModel.count)
                result[@"separatedVocalActivity"] = outModel.count ? (inModel.count ? @"both-tracks" : @"outgoing-only") : @"incoming-only";
            if (hasTechnique && (outVocalLines.count || inVocalLines.count))
                result[@"vocalEvidencePenalty"] = @(choice.vocalPenalty);
        }
        SGAutoDJTechnique technique=SGAuditionChoiceTechnique(choice,audition);
        if(audition.length)hasTechnique=SGTechniqueArrangement(choice,technique,YES,[audition isEqual:@"filter-nonbeat-audition"]);
#if SG_DRIVER
        if(nativeReverbOverBaseAudition)hasTechnique=SGNativeReverbOverBaseAuditionCandidate(choice);
#endif
        if(!hasTechnique)technique=SGAutoDJTechniqueFallback;
        NSString *timingPolicy=@"native-fallback";
        if(hasTechnique){
            if([audition isEqual:@"filter-nonbeat-audition"])timingPolicy=@"native-nonbeat-filter-diagnostic-3000-6000ms";
            else if(o.beatmatched&&o.bars==2)timingPolicy=@"native-two-bar-filter-handoff";
            else if(o.postVocalTail)timingPolicy=@"post-vocal-tail-filter";
            else if(SGShortNonbeatFilter(choice))timingPolicy=@"native-nonbeat-filter-handoff-3000-6000ms";
            else if(SGNonbeatFilterWithMinimum(choice, 2500))
                timingPolicy=autoplayEchoEligible ? @"native-autoplay-short-filter-handoff-2500-2999ms" :
                    @"native-nonbeat-filter-handoff-2500-2999ms";
            else if([result[@"phraseSpanQualification"]isEqual:@"two-deck-source-span-0.20beat-drift-0.25beat"])
                timingPolicy=@"native-two-deck-bounded-phrase";
            else if(audition.length&&technique==SGAutoDJTechniqueTempo&&o.bars==4)
                timingPolicy=@"native-four-bar-full-overlap-tempo-audition";
            else if(technique==SGAutoDJTechniqueTempo&&SGIsFourBarTempoChoice(choice,1.04))
                timingPolicy=@"native-four-bar-full-overlap-tempo";
            else if([result[@"earlyLongMixCandidate"] boolValue])timingPolicy=@"native-phrase-8-16-bars-16-32s";
            else timingPolicy=@"native-beatmatched-phrase";
        }
        if (extendedOverlap) timingPolicy=@"extended-unity-rate-overlap";
        result[@"timingPolicy"]=timingPolicy;
        result[@"djMixCandidate"]=@(hasTechnique);
        result[@"technique"]=@(SGAutoDJTechniqueName(technique));
        result[@"suitability"]=@(SGAutoDJStyleFamilyName(choice.strategy.family));
        result[@"automaticLoopAvailable"]=@NO;
        result[@"automaticLoopUnavailableReason"]=@"Native analysis does not establish an instrumental loop phrase; vocal suitability is unknown";
        result[@"stutterRollAvailability"]=@"Individual audition only until partial-window native consumption and listening are verified";
        if(!audition.length)result[@"strategy"]=result[@"technique"];
        if (!hasTechnique && !audition.length) {
            result[@"fallbackReason"]=selectedCleanEnergyHandoff
                ? @"A shorter native handoff preserves the outro across a measured change in energy"
                : hasNativeBeatmatchedOverlap
                ? @"Spotify supplied a beatmatched overlap, but none passed the automatic DJ technique checks"
                : @"Spotify supplied no beatmatched overlap for this pair";
        }
        // Preserve an admitted native DJ recipe. Local echo is a fallback
        // for pairs whose native choices did not supply a viable technique.
        if(localEchoShortMismatchedClass && !hasTechnique){
            // Keep the exact native recipe bytes and cue geometry. The existing
            // autoplay pre-write gate treats this selected variant as a request
            // for local outgoing echo only when exact clean-base proof succeeds;
            // it never writes a native echo overlay from this planner decision.
            result[@"nativeRecipeEffectVariant"]=choice.variant[@"variant"]?:@"native-original";
            result[@"nativeRecipeTechnique"]=result[@"technique"]?:@"conservative-fallback";
            result[@"nativeRecipeTimingPolicy"]=result[@"timingPolicy"]?:@"native-fallback";
            result[@"nativeRecipeConservativeOriginalFallback"]=@(!hasTechnique&&
                [choice.variant[@"variant"]isEqual:@"native-original"]&&
                [result[@"timingPolicy"]isEqual:@"native-fallback"]);
            result[@"effectVariant"]=@"native-echo-out";
            result[@"technique"]=@"echo";
            result[@"strategy"]=@"echo";
            result[@"timingPolicy"]=@"native-short-nonbeat-1x-tempo-incompatible-local-echo";
            result[@"djMixCandidate"]=@YES;
            result[@"localEchoSubstitutionRequested"]=@YES;
            result[@"localEchoProvenance"]=@"all-native-geometries-short-nonbeat-1x-and-source-bounded;tempo-pair-incompatible-including-half-double-check";
            result[@"localEchoTempoEvidence"]=localEchoTempoEvidence;
            result[@"nativeOverlayWritten"]=@NO;
            result[@"nativeEffectRenderVerified"]=@NO;
            result[@"localEchoWetPolicy"]=@"live-outgoing-transient-gated;zero-wet-without-accepted-attack";
        }
    }
    if(audition.length){result[@"styleAudition"]=audition;result[@"auditionOnly"]=@YES;
        result[@"listeningVerified"]=@NO;}
#if SG_DRIVER
    if(geometryLinearAudition){
        result[@"styleAudition"]=@"geometry-linear-8s";
        result[@"auditionOnly"]=@YES;
        result[@"dualDeckGeometryExperiment"]=@YES;
        result[@"audibleTechniqueClaim"]=@NO;
        result[@"timingPolicy"]=@"driver-only-8s-linear-volume-style-1-geometry-experiment";
        result[@"linearGainCurveRenderVerified"]=@NO;
        result[@"nativeGeometryWasExtended"]=@YES;
    }
    if (fullGainFilterAudition) {
        result[@"baselineFilterSHA256"] = baselineFilterSHA256;
        result[@"styleAudition"] = @"filter-full-gain";
        result[@"effectVariant"] = @"native-filter-out-full-gain";
        result[@"auditionOnly"] = @YES;
        result[@"listeningVerified"] = @NO;
    }
    if (earlyFilterAudition) {
        result[@"styleAudition"] = @"filter-early-sweep";
        result[@"effectVariant"] = @"native-filter-out-early-sweep";
        result[@"timingPolicy"] = @"native-nonbeat-early-filter-diagnostic";
    }
    if(phraseEQAudition){
        result[@"styleAudition"]=@"phrase-aligned-eq";
        result[@"secondaryArrangement"]=@"native-phrase-aligned-bass-eq";
        result[@"phraseEQArrangementAudition"]=@YES;
        // This explicitly requested driver audition can enter the same native
        // publication path as other qualified choices. It remains secondary
        // arrangement evidence, not a new primary technique or auto-ranking rule.
        result[@"djMixCandidate"]=@YES;
        result[@"phraseSourceSpanEvidence"]=SGPhraseSourceSpanEvidence(o)?:NSNull.null;
        result[@"phraseSpanQualification"]=@"two-deck-source-span-0.20beat-drift-0.25beat";
        result[@"estimatedBeatDriftBeats"]=@(SGEstimatedBeatDrift(o));
        result[@"auditionOnly"]=@YES;
        result[@"audibleTechniqueClaim"]=@NO;
        result[@"independentDeckEQCurvesVerified"]=@NO;
        result[@"overlapEnergyGateVerified"]=@NO;
        result[@"productionLongerPhrasePreferenceAuthorized"]=@NO;
        result[@"listeningVerified"]=@NO;
    }
    if(nativeReverbOverBaseAudition&&!matchingRecipeSHA256){
        // Read-only discovery is allowed so an operator can identify a fresh
        // eligible native candidate, but this marker is never publishable.
        result[@"diagnosticDiscoveryOnly"]=@YES;
        result[@"readOnlyComparison"]=@YES;
        result[@"nativeRecipeApplied"]=@NO;
        result[@"audibleTechniqueClaim"]=@NO;
    }
#endif
    return result;
}

NSDictionary *SGAutoDJStreamingCurrentDJPlan(NSData *response, NSString *outURI, NSString *inURI,
    double outgoingDuration, double incomingDuration, double presentationDuration, double outgoingPosition,
    double blendSeconds, uint64_t seed, BOOL autoplay, NSDictionary **audit, NSString **error) {
    return SGAutoDJStreamingCurrentDJPlanForQueue(response, outURI, inURI, outgoingDuration, incomingDuration,
        presentationDuration, outgoingPosition, blendSeconds, seed, autoplay, NO, audit, error);
}

NSDictionary *SGAutoDJStreamingCurrentDJPlanForQueue(NSData *response, NSString *outURI, NSString *inURI,
    double outgoingDuration, double incomingDuration, double presentationDuration, double outgoingPosition,
    double blendSeconds, uint64_t seed, BOOL autoplay, BOOL manualNext, NSDictionary **audit, NSString **error) {
    if (!isfinite(presentationDuration) || presentationDuration < 0 || presentationDuration > 86400) {
        SGStreamError(error, @"Invalid outgoing player duration");
        return nil;
    }
    return SGStreamingPlan(response, outURI, inURI, outgoingDuration, incomingDuration, outgoingPosition,
        blendSeconds, seed, YES, autoplay, nil, 0, nil, audit, presentationDuration, NO, manualNext, error);
}

// Reserve 16 seconds for the two writes, 2 for cutoff and 2 for planning.
NSDictionary *SGAutoDJStreamingStagedDJPlanForQueue(NSData *response, NSString *outURI, NSString *inURI,
    double outgoingDuration, double incomingDuration, double presentationDuration, double outgoingPosition,
    double blendSeconds, uint64_t seed, BOOL autoplay, BOOL manualNext, NSDictionary **audit, NSString **error) {
    if (!isfinite(presentationDuration) || presentationDuration < 0 || presentationDuration > 86400) {
        SGStreamError(error, @"Invalid outgoing player duration");
        return nil;
    }
    return SGStreamingPlan(response, outURI, inURI, outgoingDuration, incomingDuration, outgoingPosition,
        blendSeconds, seed, YES, autoplay, nil, outgoingPosition+20., nil, audit, presentationDuration, NO, manualNext, error);
}

NSDictionary *SGAutoDJStreamingPlan(NSData *r,NSString *a,NSString *b,double ad,double bd,double p,double blend,uint64_t seed,NSString **error){return SGStreamingPlan(r,a,b,ad,bd,p,blend,seed,NO,NO,nil,0,nil,NULL,0,NO,NO,error);}
NSDictionary *SGAutoDJStreamingDJPlan(NSData *r,NSString *a,NSString *b,double ad,double bd,double p,double blend,uint64_t seed,NSString **error){return SGAutoDJStreamingDJPlanWithEarliestExit(r,a,b,ad,bd,p,blend,seed,0,error);}
NSDictionary *SGAutoDJStreamingDJPlanWithEarliestExit(NSData *r,NSString *a,NSString *b,double ad,double bd,double p,double blend,uint64_t seed,double earliest,NSString **error){return SGStreamingPlan(r,a,b,ad,bd,p,blend,seed,YES,NO,nil,earliest,nil,NULL,0,NO,NO,error);}
NSDictionary *SGAutoDJStreamingAutoplayDJPlan(NSData *r,NSString *a,NSString *b,double ad,double bd,double p,double blend,uint64_t seed,NSString **error){return SGStreamingPlan(r,a,b,ad,bd,p,blend,seed,YES,YES,nil,0,nil,NULL,0,NO,NO,error);}
NSDictionary *SGAutoDJStreamingCurrentRetimedPlan(NSData *response, NSString *outURI, NSString *inURI,
    double outgoingDuration, double incomingDuration, double outgoingPosition, double blendSeconds,
    double presentationDuration, uint64_t seed, BOOL autoplay, NSDictionary **audit, NSString **error) {
    if (!isfinite(presentationDuration) || presentationDuration <= 0 || presentationDuration > 86400) {
        SGStreamError(error, @"A bounded current presentation duration is required for recovery");
        return nil;
    }
    NSDictionary *plan = SGStreamingPlan(response, outURI, inURI, outgoingDuration, incomingDuration,
        outgoingPosition, blendSeconds, seed, YES, autoplay, nil, 0, nil, audit, presentationDuration, YES, NO, error);
    if (plan && ![plan[@"djMixCandidate"] isEqual:@YES]) {
        NSDictionary *filtered = SGStreamingPlan(response, outURI, inURI, outgoingDuration, incomingDuration,
            outgoingPosition, blendSeconds, seed, YES, autoplay, nil, 0, nil, audit, presentationDuration,
            SGRecoverWithFilter, NO, error);
        if ([filtered[@"djMixCandidate"] isEqual:@YES]) return filtered;
        SGStreamError(error, @"No safe retimed DJ phrase or bounded outgoing filter");
        return nil;
    }
    return plan;
}
NSDictionary *SGAutoDJStreamingAutoplayRetimedPlan(NSData *r,NSString *a,NSString *b,double ad,double bd,double p,double blend,double presentation,uint64_t seed,NSDictionary **audit,NSString **error){
    return SGAutoDJStreamingCurrentRetimedPlan(r,a,b,ad,bd,p,blend,presentation,seed,YES,audit,error);
}
NSDictionary *SGAutoDJStreamingEchoFallbackCue(NSData *response,NSString *outURI,NSString *inURI,
    double outgoingDuration,double incomingDuration,double outgoingPosition,NSString **error){
    if(error)*error=nil;
    if(![response isKindOfClass:NSData.class]||response.length>SGStreamByteLimit||!SGURI(outURI)||!SGURI(inURI)||
       !isfinite(outgoingDuration)||outgoingDuration<=0||!isfinite(incomingDuration)||incomingDuration<=0||
       !isfinite(outgoingPosition)||outgoingPosition<0){
        SGStreamError(error,@"Echo fallback needs exact track identities, source bounds and a finite presentation position");return nil;
    }
    NSArray<SGStreamChoice *> *choices=SGParseResponse(response);
    if(!choices){SGStreamError(error,@"Malformed native response for echo cue extraction");return nil;}
    for(SGStreamChoice *choice in choices){
        SGStreamOverlap *o=choice.overlap;SGStreamPreset *preset=choice.preset;
        if(!o||!preset||preset.type<1||preset.type>4||!preset.presetID||o.beatmatched||
           (o.outURI&&![o.outURI isEqualToString:outURI])||(o.inURI&&![o.inURI isEqualToString:inURI])||
           !o.hasBpmA||!isfinite(o.bpmA)||o.bpmA<40||o.bpmA>240||
           !SGSpeed(o.speedA)||!SGSpeed(o.speedB)||fabs(o.speedA-1.0)>.001||fabs(o.speedB-1.0)>.001||
           o.startA<0||o.startB<0||o.duration<1||o.duration>4500)continue;
        const double startB=(double)o.startB/1000.0,duration=(double)o.duration/1000.0;
        const double endA=((double)o.startA+(double)o.duration)/1000.0;
        if(endA>outgoingDuration+1e-6||startB+duration>incomingDuration+1e-6)continue;
        return @{@"djMixCandidate":@NO,@"technique":@"conservative-fallback",
            @"fallbackReason":@"native-short-nonbeat-cue-for-live-outgoing-echo",
            @"nativeCueEvidence":@"exact-native-nonbeat-overlap-source-bounded",
            @"timingBasis":@"exact-occurrence-presented-playback-duration",
            @"nativeCueAlignmentVerified":@NO,
            @"startAms":@(o.startA),@"startBms":@(o.startB),@"durationMs":@(o.duration),
            @"bpmA":@(o.bpmA),@"bpmB":@(o.hasBpmB?o.bpmB:0),@"speedA":@(o.speedA),@"speedB":@(o.speedB),
            @"isBeatmatched":@NO,@"presetID":@(preset.presetID),@"presetType":@(preset.type)};
    }
    SGStreamError(error,@"No source-bounded 1x native short nonbeat cue remains for live echo");return nil;
}
#if SG_DRIVER
NSDictionary *SGAutoDJStreamingDJPlanWithCandidateAudit(NSData *r,NSString *a,NSString *b,double ad,double bd,double p,double blend,uint64_t seed,double earliest,NSDictionary **audit,NSString **error){return SGStreamingPlan(r,a,b,ad,bd,p,blend,seed,YES,NO,nil,earliest,nil,audit,0,NO,NO,error);}
NSDictionary *SGAutoDJStreamingAutoplayDJPlanWithCandidateAudit(NSData *r,NSString *a,NSString *b,double ad,double bd,double p,double blend,uint64_t seed,double earliest,NSDictionary **audit,NSString **error){return SGStreamingPlan(r,a,b,ad,bd,p,blend,seed,YES,YES,nil,earliest,nil,audit,0,NO,NO,error);}
NSDictionary *SGAutoDJStreamingStyleAuditionPlan(NSData *r,NSString *a,NSString *b,double ad,double bd,double p,double blend,uint64_t seed,NSString *style,NSString **error){
    if(![style isKindOfClass:NSString.class]||!style.length||style.length>64){SGStreamError(error,@"A bounded explicit audition style is required");return nil;}
    return SGStreamingPlan(r,a,b,ad,bd,p,blend,seed,YES,NO,style,0,nil,NULL,0,NO,NO,error);
}
NSDictionary *SGAutoDJStreamingStyleAuditionPlanMatchingRecipeSHA256(NSData *r,NSString *a,NSString *b,
    double ad,double bd,double p,double blend,uint64_t seed,NSString *style,NSString *hash,NSString **error){
    if(![style isKindOfClass:NSString.class]||!style.length||style.length>64||!hash){
        SGStreamError(error,@"Exact style audition requires a bounded style and recipe SHA256");return nil;}
    return SGStreamingPlan(r,a,b,ad,bd,p,blend,seed,YES,NO,style,0,hash,NULL,0,NO,NO,error);
}
NSDictionary *SGAutoDJStreamingNativeReverbOverBasePlan(NSData *r,NSString *a,NSString *b,
    double ad,double bd,double p,double blend,uint64_t seed,NSString *hash,NSString **error) {
    NSDictionary *selected=nil;
    if(hash.length)selected=SGAutoDJStreamingStyleAuditionPlanMatchingRecipeSHA256(
        r,a,b,ad,bd,p,blend,seed,@"native-reverb-over-base",hash,error);
    else {
        NSDictionary *audit=nil;
        selected=SGStreamingPlan(r,a,b,ad,bd,p,blend,seed,YES,NO,
            @"native-reverb-over-base",0,nil,&audit,0,NO,NO,error);
        if(selected&&audit) {
            NSMutableDictionary *withAudit=[selected mutableCopy];
            withAudit[@"candidateAudit"]=audit;
            selected=[withAudit copy];
        }
    }
    if(!selected)return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];CC_SHA256(r.bytes,(CC_LONG)r.length,digest);
    NSMutableString *responseHash=[NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH*2];
    for(NSUInteger i=0;i<CC_SHA256_DIGEST_LENGTH;++i)[responseHash appendFormat:@"%02x",digest[i]];
    NSMutableDictionary *result=[selected mutableCopy];
    result[@"nativeResponseSHA256"]=responseHash;
    result[@"nativeResponseBytes"]=@(r.length);
    result[@"readOnlyComparison"]=@YES;
    result[@"nativeRecipeApplied"]=@NO;
    result[@"audibleTechniqueClaim"]=@NO;
    return [result copy];
}
NSDictionary *SGAutoDJStreamingGeometryTrialEligibility(NSDictionary *plan){
    if(![plan isKindOfClass:NSDictionary.class])return @{@"eligible":@NO,@"reason":@"regular-plan-unavailable"};
    NSNumber *duration=plan[@"durationMs"],*speedA=plan[@"speedA"],*speedB=plan[@"speedB"];
    NSNumber *effectsValue=plan[@"effects"],*outgoingValue=plan[@"outgoingOnlyEffects"];
    NSNumber *startA=plan[@"startAms"],*startB=plan[@"startBms"];
    NSString *recipeHash=[plan[@"recipeSHA256"]isKindOfClass:NSString.class]?plan[@"recipeSHA256"]:@"";
    NSCharacterSet *hex=[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"];
    if(![startA isKindOfClass:NSNumber.class]||!isfinite(startA.doubleValue)||startA.doubleValue<0||startA.doubleValue!=startA.longLongValue||
       ![startB isKindOfClass:NSNumber.class]||!isfinite(startB.doubleValue)||startB.doubleValue<0||startB.doubleValue!=startB.longLongValue||
       recipeHash.length!=64||[recipeHash rangeOfCharacterFromSet:hex.invertedSet].location!=NSNotFound||
       ![plan[@"knownPreset"]isEqual:@YES])
        return @{@"eligible":@NO,@"reason":@"missing-native-recipe-or-source-cues"};
    if(![duration isKindOfClass:NSNumber.class]||!isfinite(duration.doubleValue)||duration.doubleValue<250||duration.doubleValue>5000||
       duration.doubleValue!=duration.longLongValue)return @{@"eligible":@NO,@"reason":@"handoff-not-bounded-250-5000ms"};
    if(![plan[@"isBeatmatched"]isEqual:@NO]||![speedA isKindOfClass:NSNumber.class]||![speedB isKindOfClass:NSNumber.class]||
       !isfinite(speedA.doubleValue)||!isfinite(speedB.doubleValue)||
       fabs(speedA.doubleValue-1)>=.000001||fabs(speedB.doubleValue-1)>=.000001)
        return @{@"eligible":@NO,@"reason":@"beatmatched-or-nonunit-speed"};
    if(![effectsValue isKindOfClass:NSNumber.class]||![@[@64,@80] containsObject:effectsValue]||
       ![outgoingValue isKindOfClass:NSNumber.class]||![@[@0,@16] containsObject:outgoingValue])
        return @{@"eligible":@NO,@"reason":@"missing-or-unknown-effect-map"};
    if(![plan[@"effectVariant"] isKindOfClass:NSString.class]||![plan[@"technique"]isKindOfClass:NSString.class])
        return @{@"eligible":@NO,@"reason":@"missing-technique-or-variant"};
    NSString *variant=plan[@"effectVariant"];
    uint32_t effects=effectsValue.unsignedIntValue,outgoing=outgoingValue.unsignedIntValue;
    const BOOL filterMap=[variant isEqual:@"native-filter-out"]&&
        effects==(SGAutoDJEffectEQ|SGAutoDJEffectFilter)&&outgoing==SGAutoDJEffectFilter&&
        [plan[@"filterStyleID"]isKindOfClass:NSNumber.class]&&[plan[@"filterStyleID"]unsignedIntValue]>0;
    if([plan[@"djMixCandidate"]isEqual:@NO]&&[plan[@"technique"]isEqual:@"conservative-fallback"]){
        if([variant isEqual:@"native-original"]&&effects==SGAutoDJEffectEQ&&outgoing==0)
            return @{@"eligible":@YES,@"branch":@"short-native-fallback",@"reason":@"bounded-native-original-fallback"};
        if(filterMap)
            return @{@"eligible":@YES,@"branch":@"short-native-filter-fallback",@"reason":@"bounded-native-filter-fallback"};
    }
    if([plan[@"djMixCandidate"]isEqual:@YES]&&[plan[@"technique"]isEqual:@"filter"]&&filterMap)
        return @{@"eligible":@YES,@"branch":@"short-native-filter",@"reason":@"bounded-native-filter-fallback-comparator"};
    return @{@"eligible":@NO,@"reason":@"plan-is-not-native-fallback-or-short-native-filter"};
}
NSDictionary *SGAutoDJStreamingGeometryAuditionPlanMatchingRecipeSHA256(NSData *r,NSString *a,NSString *b,
    double ad,double bd,double p,double blend,uint64_t seed,NSString *hash,NSString **error){
    if(!hash||hash.length!=64){SGStreamError(error,@"Geometry experiment requires the selected ordinary recipe SHA256");return nil;}
    return SGStreamingPlan(r,a,b,ad,bd,p,blend,seed,YES,NO,@"geometry-linear-8s",0,hash,NULL,0,NO,NO,error);
}
NSDictionary *SGAutoDJStreamingDJPlanMatchingRecipeSHA256(NSData *r,NSString *a,NSString *b,double ad,double bd,double p,double blend,uint64_t seed,double earliest,NSString *hash,NSString **error){
    if(!hash){SGStreamError(error,@"Diagnostic recipe selector hash is absent");return nil;}
    return SGStreamingPlan(r,a,b,ad,bd,p,blend,seed,YES,NO,nil,earliest,hash,NULL,0,NO,NO,error);
}
NSDictionary *SGAutoDJStreamingPhraseAlignedEQAuditionPlanMatchingRecipeSHA256(NSData *r,NSString *a,NSString *b,
    double ad,double bd,double p,double blend,uint64_t seed,double earliest,NSString *hash,NSString **error){
    if(!hash){SGStreamError(error,@"Phrase-aligned EQ audition requires the exact native recipe SHA256");return nil;}
    return SGStreamingPlan(r,a,b,ad,bd,p,blend,seed,YES,NO,@"phrase-aligned-eq",earliest,hash,NULL,0,NO,NO,error);
}
#endif

// Prefer an independent outgoing reading for every candidate. At the last
// untouched row, a stretched *transition* can still carry the original BPM.
// Require a normal-speed item and corroborate its raw BPM against the
// effective beat grid. Never store or back-calculate a stretched BPM.
static BOOL SGClubVerifiedGrid(SGStreamOverlap *o) {
    if (!o.beatmatched || !o.hasItemB || !o.hasBpmA || !o.hasBpmB ||
        !(fabs(o.itemSpeedB-1.)<.001) || !(fabs(o.speedA-1.)<.001) ||
        (o.hasItemA && !(fabs(o.itemSpeedA-1.)<.001)) ||
        !(o.bpmA>=40. && o.bpmA<=240.) || !(o.speedB>=.88 && o.speedB<=1.12) ||
        o.duration<2000 || o.duration>45000 || o.bars<2) return NO;
    SGAutoDJTempoMatch match;
    return SGAutoDJCompareTempos((SGAutoDJTempo){o.bpmA*o.speedA,SGAutoDJBeatsPerMinute},
        (SGAutoDJTempo){o.bpmB*o.speedB,SGAutoDJBeatsPerMinute},log(1.005),&match) &&
        match.relationship!=SGAutoDJTempoIncompatible;
}

// Use the already available source-aligned snapshots. The first and last
// couple of seconds frequently contain silence; a single kick, vocal tag or
// uncovered bin is not evidence of the character of a whole entrance.
static double SGClubActivity(NSArray *rows, double start) {
    double a=SGNearbySample(rows,start), b=SGNearbySample(rows,start+4.), c=SGNearbySample(rows,start+8.);
    if (!(a>=0. && a<=1. && b>=0. && b<=1. && c>=0. && c<=1.)) return NAN;
    return a+b+c-fmin(a,fmin(b,c))-fmax(a,fmax(b,c));
}

static NSDictionary *SGClubTrackProfile(NSData *response, NSString *outURI,
                                         NSString *inURI, double duration, BOOL successor) {
    if (![response isKindOfClass:NSData.class] || !response.length || response.length>SGStreamByteLimit ||
        !SGURI(outURI) || !SGURI(inURI) || [outURI isEqual:inURI] ||
        !isfinite(duration) || duration<45. || duration>1800.) return nil;
    double bpm=0.;
    for (SGStreamChoice *choice in SGParseResponse(response)) {
        SGStreamOverlap *o=choice.overlap;
        double measured=successor ? o.bpmB : o.bpmA;
        double speed=successor ? o.speedB : o.speedA;
        double itemSpeed=successor ? o.itemSpeedB : o.itemSpeedA;
        int start=successor ? o.startB : o.startA;
        if (![o.outURI isEqual:outURI] || ![o.inURI isEqual:inURI] ||
            !(successor ? o.hasBpmB : o.hasBpmA) || !(measured>=40. && measured<=240.) ||
            (!(fabs(speed-1.)<.001) && !(successor && SGClubVerifiedGrid(o))) ||
            ((successor ? o.hasItemB : o.hasItemA) && !(fabs(itemSpeed-1.)<.001)) ||
            start<0 || start>1000.*(duration+1.) ||
            (bpm && fabs(log(measured/bpm))>log(1.01))) return nil;
        if (!bpm) bpm=measured;
    }
    if (!bpm) return nil;
    NSString *uri=successor ? inURI : outURI;
    NSMutableDictionary *profile=[@{@"uri":uri,@"bpm":@(bpm)} mutableCopy];
    NSDictionary *map=SGAutoDJMusicMapForTrack(uri,duration);
    NSArray *phrases=SGVocalIntervals(uri);
    for (NSString *side in @[@"In",@"Out"]) {
        BOOL intro=[side isEqual:@"In"];
        double t0=intro ? 6. : duration-14., t1=t0+8.;
        // Word/line density is a delivery cue, not vocal loudness. An
        // instrumental opening with no timed lines remains unknown.
        double delivery=SGDJDelivery(phrases,intro ? 0. : duration-22.,intro ? 22. : duration);
        if (delivery>0. && delivery<=1.)
            profile[[@"delivery" stringByAppendingString:side]]=@(delivery);
        if (!map) continue;
        double drums=SGClubActivity(map[@"drumActivity"],t0);
        double bass=SGClubActivity(map[@"bassActivity"],t0);
        if (isfinite(drums) && isfinite(bass))
            profile[[@"rhythm" stringByAppendingString:side]]=@(.6*drums+.4*bass);
        NSDictionary *k0=SGRangeAt(map[@"keyRanges"],t0), *k1=SGRangeAt(map[@"keyRanges"],t1);
        int key=SGCamelotNumber(k0);
        if (key && key==SGCamelotNumber(k1) && [k0[@"minor"] boolValue]==[k1[@"minor"] boolValue]) {
            profile[[@"key" stringByAppendingString:side]]=@(key);
            profile[[@"minor" stringByAppendingString:side]]=@([k0[@"minor"] boolValue]);
        }
        double l0=SGLoudnessAt(map[@"shortTermLoudness"],t0), l1=SGLoudnessAt(map[@"shortTermLoudness"],t1);
        if (isfinite(l0) && isfinite(l1) && fabs(l0-l1)<6.)
            profile[[@"level" stringByAppendingString:side]]=@(.5*(l0+l1));
        double p0=[SGRangeAt(map[@"paceRanges"],t0)[@"value"] doubleValue];
        double p1=[SGRangeAt(map[@"paceRanges"],t1)[@"value"] doubleValue];
        if (p0>0. && p1>0. && isfinite(p0+p1) && fabs(log2(p0/p1))<.25)
            profile[[@"pace" stringByAppendingString:side]]=@(.5*(p0+p1));
    }
    return [profile copy];
}

NSDictionary *SGAutoDJClubSourceProfile(NSData *response, NSString *outURI, NSString *inURI, double duration) {
    return SGClubTrackProfile(response,outURI,inURI,duration,NO);
}
NSDictionary *SGAutoDJClubSuccessorProfile(NSData *response, NSString *outURI, NSString *inURI, double duration) {
    return SGClubTrackProfile(response,outURI,inURI,duration,YES);
}
