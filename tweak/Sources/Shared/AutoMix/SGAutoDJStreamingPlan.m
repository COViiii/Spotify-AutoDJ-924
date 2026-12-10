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
        for (NSDictionary *line in lyrics) {
            double a = [line[@"start"] doubleValue], b = [line[@"end"] doubleValue];
            if (a >= end || b <= start) continue;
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
        for (NSArray *gap in gaps) [lines addObject:@{@"start":gap[0],@"end":gap[1],@"weight":activity[@"weight"]}];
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
    double penalty = 0;
    for (NSDictionary *line in outLines) {
        if ([line[@"start"] doubleValue] < endA && [line[@"end"] doubleValue] > endA)
            penalty += 8 * [line[@"weight"] doubleValue]; // outgoing phrase would be cut at the handoff
    }
    for (NSDictionary *line in inLines) {
        if ([line[@"start"] doubleValue] < startB && [line[@"end"] doubleValue] > startB)
            penalty += 8 * [line[@"weight"] doubleValue]; // incoming cue begins inside a sung phrase
    }
    // Compare the audible portions in elapsed mix time; source clocks can advance
    // at different speeds. Ignore lyric intervals outside either deck's overlap.
    const double speedA = o.beatmatched ? o.speedA : 1.0;
    const double speedB = o.beatmatched ? o.speedB : 1.0;
    const double startA = o.startA / 1000.0;
    const double duration = SGOverlapPlaybackSeconds(o);
    double clashSeconds = 0;
    for (NSDictionary *a in outLines) {
        const double low = fmax(0, ([a[@"start"] doubleValue] - startA) / speedA);
        const double high = fmin(duration, ([a[@"end"] doubleValue] - startA) / speedA);
        if (high <= low) continue;
        for (NSDictionary *b in inLines) {
            const double begin = fmax(low, ([b[@"start"] doubleValue] - startB) / speedB);
            const double end = fmin(high, ([b[@"end"] doubleValue] - startB) / speedB);
            clashSeconds += fmax(0, end - begin) * fmin([a[@"weight"] doubleValue], [b[@"weight"] doubleValue]);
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
    double target=sqrt(bpmA*normalizedB);
    double rates[]={target/bpmA,target/normalizedB};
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
        for (int pass=0; pass<(o.bars==8 ? 2 : 1); ++pass) {
            int bars=pass ? 4 : o.bars;
            int32_t duration=pass ? (int32_t)llround(o.duration*.5) : o.duration;
            double span=duration*fmax(1.,1./o.speedA);
            int first=MAX(1,(int)ceil((o.startA+span-deadlineMs-.5)/barMs));
            for (int aBars=first;aBars<=maxBars;aBars++) {
                int32_t a=(int32_t)llround(o.startA-aBars*barMs);
                if (a<earliestStart*1000.) break;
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
static NSDictionary *SGStreamingPlan(NSData *response, NSString *outURI, NSString *inURI,
    double outgoingDuration, double incomingDuration, double outgoingPosition,
    double blendSeconds, uint64_t seed, BOOL audibleDJ, BOOL autoplayEchoEligible, NSString *audition,
    double earliestAllowedExitSourceSeconds, NSString *matchingRecipeSHA256, NSDictionary **candidateAuditOut, double presentationDuration, BOOL retimeForPresentation, BOOL manualNext, NSString **error) {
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
        hasNativeBeatmatchedOverlap |= native.overlap.beatmatched;
        if (stretchPercent > 0 && audibleDJ && !audition.length && native.overlap.beatmatched) {
            double maxRatio = 1. + stretchPercent / 100.;
            double a = native.overlap.speedA, b = native.overlap.speedB;
            if (a < 1./maxRatio || a > maxRatio || b < 1./maxRatio || b > maxRatio) {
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
        if (o.postVocalTail && !SGOverlapUsable(o,outURI,inURI,outgoingDuration,incomingDuration,outgoingPosition,NO,YES)) continue;
        SGStreamPreset *activePreset=native.preset;
        if (o.postVocalTail) {
            const uint8_t simpleFade[]={8,1,16,1};
            activePreset=SGParsePreset([NSData dataWithBytes:simpleFade length:sizeof(simpleFade)]);
        }
        NSArray *variants = audibleDJ?SGAutoDJAudibleNativePresetVariants(activePreset.raw,o.beatmatched,o.bars,NULL):
            SGAutoDJNativePresetVariants(activePreset.raw, o.beatmatched, o.bars, NULL);
        for (NSDictionary *variant in variants) {
            if (o.postVocalTail && ![variant[@"variant"] isEqual:@"native-filter-out"]) continue;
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
    if (audibleDJ && !audition.length && !o.measuredContrast) {
        o.contrast = SGMeasureContrast(o,outMap,inMap);
        o.measuredContrast = YES;
    }
    BOOL extendedOverlap=NO;
    if (longOverlap && !retimeForPresentation && !o.presentationShiftMs &&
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
    if (longOverlap && !retimeForPresentation && !o.presentationShiftMs &&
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
        SGStreamError(error, @"Retimed recovery excludes conservative crossfade candidates");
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
