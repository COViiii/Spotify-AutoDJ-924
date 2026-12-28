// Standalone Foundation wire/streaming planner checks. No Spotify runtime or network.
#import <Foundation/Foundation.h>
#import "Shared/AutoMix/SGAutoDJStreamingPlan.h"
#include <math.h>
#include <string.h>

static unsigned checks, failures;
static void check(BOOL ok, const char *name) {
    ++checks; if (!ok) { ++failures; fprintf(stderr, "FAIL %s\n", name); }
}
// Fixture encoder is independent of production helpers; a literal known protobuf vector below
// also checks both encoders against wire bytes that were not produced by either implementation.
static void v(NSMutableData *d, uint64_t x) {
    while (x >= 128) { uint8_t b = (x & 127) | 128; [d appendBytes:&b length:1]; x >>= 7; }
    uint8_t b = (uint8_t)x; [d appendBytes:&b length:1];
}
static void n(NSMutableData *d, unsigned f, int64_t x) { v(d, (uint64_t)f * 8); v(d, (uint64_t)x); }
static void b(NSMutableData *d, unsigned f, NSData *x) { v(d, (uint64_t)f * 8 + 2); v(d, x.length); [d appendData:x]; }
static void s(NSMutableData *d, unsigned f, NSString *x) { b(d, f, [x dataUsingEncoding:NSUTF8StringEncoding]); }
static void fl(NSMutableData *d, unsigned f, double x) {
    v(d, (uint64_t)f * 8 + 5); float a = (float)x; uint32_t u; memcpy(&u, &a, 4);
    uint8_t bytes[] = {(uint8_t)u, (uint8_t)(u >> 8), (uint8_t)(u >> 16), (uint8_t)(u >> 24)};
    [d appendBytes:bytes length:4];
}
static void dbl(NSMutableData *d, unsigned f, double x) {
    v(d, (uint64_t)f * 8 + 1); uint64_t u; memcpy(&u, &x, 8);
    uint8_t bytes[8]; for (unsigned i = 0; i < 8; ++i) bytes[i] = u >> (8 * i);
    [d appendBytes:bytes length:8];
}
static NSData *hex(NSString *text) {
    NSMutableData *d = [NSMutableData data];
    for (NSUInteger i = 0; i + 1 < text.length; i += 2) {
        unsigned value = 0; [[NSScanner scannerWithString:[text substringWithRange:NSMakeRange(i, 2)]] scanHexInt:&value];
        uint8_t a = value; [d appendBytes:&a length:1];
    }
    return d;
}
static NSDictionary *defaults(void) {
    return @{@3:@180000, @4:@0, @5:@8000, @6:@1, @7:@1, @8:@16, @9:@YES,
             @10:@"a", @11:@"b", @16:@120, @17:@120};
}
static NSData *overlap(NSDictionary *changes) {
    NSMutableDictionary *fields = [defaults() mutableCopy]; [fields addEntriesFromDictionary:changes];
    NSMutableData *d = [NSMutableData data];
    for (NSNumber *key in [[fields allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
        id value = fields[key]; unsigned field = key.unsignedIntValue;
        if (value == NSNull.null) continue;
        if (field == 6 || field == 7 || field == 16 || field == 17) fl(d, field, [value doubleValue]);
        else if (field == 18 || field == 19) dbl(d, field, [value doubleValue]);
        else if (field >= 10 && field <= 15) s(d, field, value);
        else n(d, field, [value longLongValue]);
    }
    return d;
}
static NSData *preset(int32_t identifier, int type) {
    NSMutableData *d = [NSMutableData data]; n(d, 1, identifier); n(d, 2, type); return d;
}
static NSData *computedPreset(NSData *p, double score) {
    NSMutableData *d = [NSMutableData data]; if (p) b(d, 1, p); fl(d, 2, score); return d;
}
static NSData *transition(NSData *o, NSArray<NSData *> *presets, double score) {
    NSMutableData *d = [NSMutableData data]; if (o) b(d, 1, o); fl(d, 2, score);
    for (NSData *p in presets) b(d, 3, p); return d;
}
static NSData *response(NSArray<NSData *> *transitions) {
    NSMutableData *inner = [NSMutableData data], *outer = [NSMutableData data];
    for (NSData *t in transitions) b(inner, 1, t); n(inner, 2, 1); b(outer, 1, inner); return outer;
}
static NSData *fixture(NSDictionary *changes) {
    return response(@[transition(overlap(changes), @[computedPreset(preset(7, 3), .8)], .9)]);
}
static NSDictionary *planAt(NSData *data, double outDuration, double inDuration, double pos, double blend, uint64_t seed) {
    NSString *error = @"previous error";
    NSDictionary *p = SGAutoDJStreamingPlan(data, @"a", @"b", outDuration, inDuration, pos, blend, seed, &error);
    check(p ? !error : error.length > 0, "error cleared on success/set on failure"); return p;
}
static NSDictionary *plan(NSData *data) { return planAt(data, 200, 100, 100, 8, 0); }
static void rejects(NSData *data, const char *name) { check(!plan(data), name); }

// Independent small fixture reader to inspect exported messages, not production parser internals.
static uint64_t takeVar(NSData *d, NSUInteger *i) {
    const uint8_t *p = d.bytes; uint64_t x = 0;
    for (unsigned shift = 0; shift < 64 && *i < d.length; shift += 7) {
        uint8_t a = p[(*i)++]; x |= (uint64_t)(a & 127) << shift; if (!(a & 128)) break;
    }
    return x;
}
static NSArray *fields(NSData *d) {
    NSMutableArray *a = [NSMutableArray array]; NSUInteger i = 0;
    while (i < d.length) {
        uint64_t key = takeVar(d, &i); unsigned wire = key & 7; id value;
        if (wire == 0) value = @(takeVar(d, &i));
        else {
            NSUInteger count = wire == 2 ? (NSUInteger)takeVar(d, &i) : wire == 1 ? 8 : 4;
            if (count > d.length - i) break;
            value = [d subdataWithRange:NSMakeRange(i, count)]; i += count;
        }
        [a addObject:@[@(key >> 3), @(wire), value]];
    }
    return a;
}
static NSArray *recipeFieldsFor(NSDictionary *p) {
    NSString *encoded = p[@"recipe"];
    return encoded ? fields([[NSData alloc] initWithBase64EncodedString:encoded options:0]) : @[];
}

int main(void) { @autoreleasepool {
    NSString *error = nil;
    for (NSString *vector in @[@"", @"0800", @"12026f6b", @"0800a00101", @"a20103010203"])
        check(SGAutoDJContextUpdateSucceeded(hex(vector), &error) && !error,
              "native context result empty/default/explicit OK and unknown-field vectors");
    NSArray *names = @[@"FORBIDDEN", @"NOT_FOUND", @"CONFLICT"];
    for (NSUInteger i = 0; i < names.count; ++i) {
        NSData *vector = hex([NSString stringWithFormat:@"080%lu120664656e696564", (unsigned long)i + 1]);
        check(!SGAutoDJContextUpdateSucceeded(vector, &error) && [error containsString:names[i]] && [error containsString:@"denied"],
              "native nonzero context errors with reason are failures despite transport success");
        check(!SGAutoDJContextUpdateSucceeded(hex([NSString stringWithFormat:@"080%lu", (unsigned long)i + 1]), &error) && [error containsString:names[i]],
              "native context errors without reason retain enum name");
    }
    for (NSString *vector in @[@"0804", @"08ffffffffffffffffff01", @"08000800", @"12001200", @"0a00", @"1000",
        @"08", @"1203ff", @"1201ff", @"00", @"0b", @"0880808080808080808002", @"a20104ff"])
        check(!SGAutoDJContextUpdateSucceeded(hex(vector), &error) && error.length,
              "context result rejects enum/type/duplicate/UTF8/truncation/overflow errors");
    check(!SGAutoDJContextUpdateSucceeded(nil, &error) && error.length, "nil context result is not proto3 empty bytes");
    check(!SGAutoDJContextUpdateSucceeded([NSMutableData dataWithLength:64 * 1024 + 1], &error), "context result 64 KiB cap");
    NSMutableData *longFailure = [NSMutableData data]; n(longFailure, 1, 1);
    s(longFailure, 2, [@"x\n" stringByPaddingToLength:64000 withString:@"x\n" startingAtIndex:0]);
    check(!SGAutoDJContextUpdateSucceeded(longFailure, &error) && error.length < 600 && ![error containsString:@"\n"],
          "native reason is bounded and control characters sanitized");
    NSData *request = SGAutoDJComputedTransitionsRequest(@"a", @"b", 1, 2, &error);
    check([request isEqual:hex(@"0a180a016112016219000000000000f03f210000000000000040")] && !error,
        "independent request wire vector, one pair, little-endian doubles");
    NSMutableData *reordered=[NSMutableData data], *envelope=[NSMutableData data];
    dbl(reordered,4,1); s(reordered,2,@"b"); dbl(reordered,3,1); s(reordered,1,@"a");
    b(envelope,1,reordered);
    check(SGAutoDJMatchesUnityTransitionRequest(envelope,@"a",@"b"),"native request accepts reordered fields");
    check(!SGAutoDJMatchesUnityTransitionRequest(envelope,@"b",@"a"),"native request rejects a reversed track pair");
    check(!SGAutoDJMatchesUnityTransitionRequest(request,@"a",@"b"),"native request rejects non-unity speed");
    s(reordered,1,@"a"); [envelope setLength:0]; b(envelope,1,reordered);
    check(!SGAutoDJMatchesUnityTransitionRequest(envelope,@"a",@"b"),"native request rejects duplicate fields");
    for (NSNumber *speed in @[@0, @0.49, @2.01, @(NAN), @(INFINITY)])
        check(!SGAutoDJComputedTransitionsRequest(@"a", @"b", speed.doubleValue, 1, &error) && error.length,
              "request speed bounds");
    check(SGAutoDJComputedTransitionsRequest(@"a", @"b", .5, 2, &error) != nil, "inclusive speed endpoints");
    check(!SGAutoDJComputedTransitionsRequest(@"", @"b", 1, 1, &error), "request nonempty URI");
    unichar nul[] = {'a', 0, 'b'};
    check(!SGAutoDJComputedTransitionsRequest([NSString stringWithCharacters:nul length:3], @"b", 1, 1, &error), "URI NUL");

    NSDictionary *p = plan(fixture(@{}));
    check(p && [p[@"startAms"] intValue] == 180000 && [p[@"durationMs"] intValue] == 8000 &&
        [p[@"presetID"] intValue] == 7 && [p[@"algorithm"] intValue] == 0 && [p[@"isBeatmatched"] boolValue],
        "valid beatmatched fixture");
    // Literal independently specified proto: overlap startA=10s, B=0, length=4s, speed1/1,
    // 8 bars, beatmatched, URI a/b; preset ID7 type3. No scores (default rank remains usable).
    NSData *knownOverlap = hex(@"18904e200028a01f350000803f3d0000803f400848015201615a0162");
    NSData *knownResponse = hex(@"0a280a260a1c18904e200028a01f350000803f3d0000803f400848015201615a01621a060a0408071003");
    p = planAt(knownResponse, 20, 20, 0, 8, 0);
    check(p && [p[@"startAms"] intValue] == 10000 && [p[@"nativeTransitionScore"] isEqual:NSNull.null],
        "independent response vector with absent scores");
    NSArray *recipeFields = recipeFieldsFor(p);
    check(recipeFields.count == 3 && [recipeFields[0][2] isEqual:knownOverlap] &&
        [recipeFields[1][2] isEqual:hex(@"08071003")] && [recipeFields[2][2] intValue] == 2,
        "known vector recipe and ON preference");

    NSMutableData *o = [overlap(@{}) mutableCopy], *pr = [preset(-7, 3) mutableCopy];
    n(o, 100, 123); b(o, 101, hex(@"deadbeef")); n(pr, 102, -9); b(pr, 6, hex(@"0a00"));
    NSData *opaque = response(@[transition(o, @[computedPreset(pr, -100)], 0)]);
    rejects(opaque,"opaque unsupported signed preset is not scheduled as clean");
    // Known simple/EQ preset with valid volume-curve wrapper; unknown overlap fields remain opaque
    // and intact because they cannot change preset effect classification.
    pr = [preset(7,3) mutableCopy]; b(pr,6,hex(@"0a00"));
    NSData *wire = response(@[transition(o, @[computedPreset(pr, -100)], 0)]);
    p = plan(wire); recipeFields = recipeFieldsFor(p);
    check(p && [p[@"presetID"] intValue] == 7 && [recipeFields[0][2] isEqual:o] && [recipeFields[1][2] isEqual:pr],
        "known preset volume automation and unknown overlap fields preserved verbatim");
    check([p[@"nativeTransitionScore"] doubleValue] == 0 && [p[@"nativePresetScore"] doubleValue] == -100 &&
        [p[@"selectionScore"] doubleValue] > 0, "known preset zero and negative native scores remain usable");
    rejects(response(@[transition(overlap(@{}),@[computedPreset(preset(20,3),1)],1)]),
        "opaque composite preset falls back instead of pretending clean");
    p = plan(response(@[transition(overlap(@{@9:@NO, @8:@0}), @[computedPreset(preset(9, 1), NAN)], INFINITY)]));
    check(p && [p[@"nativeTransitionScore"] isEqual:NSNull.null] && [p[@"nativePresetScore"] isEqual:NSNull.null],
        "nonfinite optional scores ignored and diagnosed");
    for (int type = 1; type <= 4; ++type) {
        BOOL matched = type >= 3, cut = type == 2 || type == 4;
        NSDictionary *geometry = @{@9:@(matched), @8:@(matched ? 4 : 0), @5:@(cut ? 2000 : 6000)};
        check(plan(response(@[transition(overlap(geometry), @[computedPreset(preset(cut ? 11 : 1, type), 1)], 1)])) != nil,
              "all four real preset enum values supported with coherent native geometry");
    }
    for (NSNumber *type in @[@0, @5, @(-1)])
        rejects(response(@[transition(overlap(@{}), @[computedPreset(preset(1, type.intValue), 1)], 1)]), "unknown/none preset type");
    rejects(response(@[transition(overlap(@{}), @[], 1)]), "candidate requires preset");
    rejects(response(@[transition(nil, @[computedPreset(preset(1, 1), 1)], 1)]), "candidate requires overlap");

    for (NSDictionary *change in @[@{@3:@(-1)}, @{@4:@(-1)}, @{@5:@1999}, @{@5:@45001},
        @{@6:@0.49}, @{@6:@2.01}, @{@7:@(NAN)}, @{@6:@(INFINITY)}, @{@10:@"wrong"}, @{@11:@"wrong"},
        @{@3:@101999}, @{@3:@195000}, @{@8:@0}, @{@8:@3}, @{@8:@6}, @{@16:@0}, @{@17:@(NAN)}, @{@17:@160}])
        rejects(fixture(change), "semantic cue/speed/URI/bar/tempo bounds");
    check(plan(fixture(@{@3:@102000})) != nil, "two-second commit deadline inclusive");
    check(!planAt(fixture(@{@3:@102000}), 200, 100, 100.001, 8, 0), "candidate becomes stale as playback advances");
    check(plan(fixture(@{@3:@192250})) != nil, "outgoing endpoint quarter-second allowance inclusive");
    rejects(fixture(@{@3:@192251}), "outgoing endpoint exceeds quarter-second allowance");
    check(planAt(fixture(@{@4:@92000}), 200, 100, 100, 8, 0) != nil, "incoming endpoint exact bound");
    check(!planAt(fixture(@{@4:@92001}), 200, 100, 100, 8, 0), "incoming endpoint strict bound");
    check(planAt(fixture(@{@4:@200000}), 200, 0, 100, 8, 0) != nil, "unknown incoming duration allowed");
    check(!planAt(fixture(@{@4:@80000, @6:@.5, @7:@2}), 200, 100, 100, 8, 0), "native B span uses speedB/speedA");
    check(!planAt(fixture(@{@4:@80000, @6:@.5, @7:@2, @9:@NO}), 200, 100, 100, 8, 0),
        "nonbeat native speed manipulation remains unsafe");
    check(plan(fixture(@{@16:@60, @17:@120})) != nil, "half/double BPM compatibility");
    check(plan(fixture(@{@16:NSNull.null, @17:NSNull.null})) != nil, "missing BPM retains native-grid candidate");
    check(plan(fixture(@{@18:@.5, @19:@2})) != nil, "native item-speed double fields accepted");
    rejects(fixture(@{@18:@(NAN)}), "nonfinite item speed rejected");
    rejects(fixture(@{@19:@2.01}), "item speed bound rejected");
    for (NSNumber *bar in @[@4, @8, @12, @16, @32])
        check(plan(fixture(@{@8:bar})) != nil, "four-bar grid or stronger phrase allowed");

    // Device catalogue: preset3 includes filter/underwater processing; preset1
    // is the native fade fallback, retaining its resolved EQ composition.
    NSData *simple = transition(overlap(@{@9:@NO, @8:@0}), @[computedPreset(preset(1, 1), 1)], 1);
    NSData *weak = transition(overlap(@{@8:@4}), @[computedPreset(preset(4, 3), 1)], 1);
    NSData *strong = transition(overlap(@{@8:@16}), @[computedPreset(preset(16, 3), 1)], 1);
    p = plan(response(@[simple, weak, strong]));
    check([p[@"presetID"] intValue] == 16 && [p[@"preferredCount"] intValue] >= 1 && [p[@"candidateCount"] intValue] >= 2,
          "near-best quality chooses stronger phrase without requiring legacy exact cohort counts");
    NSDictionary *strongP = plan(response(@[strong])), *weakP = plan(response(@[weak]));
    check([strongP[@"selectionScore"] doubleValue] > [weakP[@"selectionScore"] doubleValue], "8/16 phrase preference weight");
    p = plan(response(@[transition(overlap(@{@8:@3}), @[computedPreset(preset(9, 3), 1)], 1), simple]));
    recipeFields = recipeFieldsFor(p);
    check([p[@"algorithm"] intValue] == 4 && [p[@"presetID"] intValue] == 1 && [recipeFields[2][2] intValue] == 1,
        "invalid beatmatched grid falls back to native simple recipe, preference OFF");
    p = planAt(fixture(@{}), 200, 100, 100, 2, UINT64_MAX);
    check([p[@"durationMs"] intValue] == 8000, "requested blend is preference, never truncates native cue");
    NSData *many = response(@[weak, strong]);
    NSDictionary *one = planAt(many, 200, 100, 100, 8, UINT64_MAX);
    check([one isEqual:planAt(many, 200, 100, 100, 8, UINT64_MAX)], "seeded selection deterministic");
    NSMutableSet *selected = [NSMutableSet set];
    for (uint64_t seed = 0; seed < 10000; seed += 127) [selected addObject:planAt(many, 200, 100, 100, 8, seed)[@"presetID"]];
    check(selected.count == 1 && [selected containsObject:@16], "near-best cohort never rescues materially weaker grid");
    p = plan(response(@[transition(overlap(@{}), @[computedPreset(preset(8, 3), 0), computedPreset(preset(9, 3), -1)], 0)]));
    check(p && [p[@"candidateCount"] intValue] == 2 && [p[@"nativePresetRank"] intValue] == 0, "preset ranks retained and usable");

    // Character comes from native transition geometry, never an inferred song genre.
    for (NSArray *example in @[@[@16,@12000,@3,@"dance"], @[@4,@2000,@4,@"hip-hop"], @[@4,@6000,@3,@"pop"]]) {
        int type = [example[2] intValue];
        NSData *wireStyle = response(@[transition(overlap(@{@8:example[0],@5:example[1]}),
            @[computedPreset(preset(type == 4 ? 11 : 1,type),1)],1)]);
        NSDictionary *result = planAt(wireStyle,200,100,100,8,1);
        check([result[@"strategy"] isEqual:example[3]] && [result[@"effectVariant"] isEqual:@"native-original"],
              "end-to-end distinct character and sparse noncreative original");
    }
    p = planAt(response(@[transition(overlap(@{@16:NSNull.null,@17:NSNull.null}),
        @[computedPreset(preset(1,3),1)],1)]),200,100,100,8,1);
    check([p[@"strategy"] isEqual:@"beat-blend"] && [p[@"strategyQuality"] doubleValue] <= 66,
          "unknown BPM stays generic and does not imply a genre");
    for (NSDictionary *rates in @[@{@16:@126,@17:@120,@6:@(120./126),@7:@1},
                                  @{@16:@114,@17:@120,@6:@(120./114),@7:@1},
                                  @{@16:@120,@17:@126,@6:@1,@7:@(120./126)},
                                  @{@16:@120,@17:@114,@6:@1,@7:@(120./114)}]) {
        p=planAt(response(@[transition(overlap(rates),@[computedPreset(preset(1,3),1)],1)]),200,100,100,8,1);
        check(p && ![p[@"speedChange"] isEqual:@"none"],"native effective BPM supports either deck speed up or down");
    }
    rejects(fixture(@{@16:@120,@17:@126}),"unadjusted effective BPM mismatch rejected despite broad raw tempo similarity");
    p=planAt(response(@[transition(overlap(@{@9:@NO,@8:@0,@5:@0}),@[computedPreset(preset(11,2),1)],1)]),200,100,100,8,1);
    check(p && [p[@"strategy"] isEqual:@"clean-cut"] && [p[@"durationMs"] intValue]==0,
          "zero duration nonbeat clean cut remains valid");
    NSMutableSet *seenVariants=[NSMutableSet set];
    NSData *creativeWire=response(@[transition(overlap(@{@8:@4,@5:@2000}),@[computedPreset(preset(11,4),1)],1)]);
    for(uint64_t seed=0;seed<4000;seed+=4) {
        NSDictionary *result=planAt(creativeWire,200,100,100,2,(seed * UINT64_C(11400714819323198485)) & ~UINT64_C(3));
        check(result!=nil,"creative seed retains eligible native cut");
        if(!result)continue;
        NSString *variant=result[@"effectVariant"];[seenVariants addObject:variant];
        NSArray *exported=recipeFieldsFor(result);NSData *rawPreset=exported.count>1?exported[1][2]:nil;
        unsigned wantedField=0,wantedID=0;
        if([variant isEqual:@"native-reverb-out"]){wantedField=12;wantedID=2;}
        else if([variant isEqual:@"native-echo-out"]){wantedField=12;wantedID=4;}
        else if([variant isEqual:@"native-filter-out"]){wantedField=5;wantedID=6;}
        else if([variant isEqual:@"native-lowpass-out-underwater"]){wantedField=5;wantedID=10;}
        else if([variant isEqual:@"native-loop-two-beat"]){wantedField=16;wantedID=1;}
        else if([variant isEqual:@"native-loop-four-beat"]){wantedField=16;wantedID=2;}
        else if([variant isEqual:@"native-loop-one-beat-stutter"]){wantedField=16;wantedID=8;}
        else if([variant isEqual:@"native-loop-halving-end-stutter"]){wantedField=16;wantedID=5;}
        if(wantedField) {
            BOOL found=NO;
            for(NSArray *field in fields(rawPreset))if([field[0] unsignedIntValue]==wantedField) {
                NSArray *nested=fields(field[2]);found=nested.count==1&&[nested[0][0] unsignedIntValue]==1&&[nested[0][2] unsignedIntValue]==wantedID;
            }
            check(found,"selected native FX variant encodes verified override wire ID");
        } else check([rawPreset isEqual:preset(11,4)],"native original preset bytes unchanged");
    }
    check([seenVariants containsObject:@"native-echo-out"]&&[seenVariants containsObject:@"native-lowpass-out-underwater"]&&
          ![seenVariants containsObject:@"native-loop-one-beat-stutter"]&&[seenVariants containsObject:@"native-reverb-out"]&&
          ![seenVariants containsObject:@"native-loop-four-beat"]&&![seenVariants containsObject:@"native-loop-two-beat"]&&
          ![seenVariants containsObject:@"native-loop-halving-end-stutter"],
          "creative cuts retain outgoing tails and lowpass but never audition-only repetitions");

    rejects(NSData.data, "empty root");
    rejects(hex(@"0a00"), "empty computed transitions");
    rejects(hex(@"0a000a00"), "root must contain exactly one pair result");
    for (NSString *bad in @[@"00", @"0a02ff", @"0a80", @"0800", @"0b", @"0c", @"0e", @"0f",
        @"0a80808080808080808002", @"ffffffffffffffffff02", @"80808080808080808080", @"ffffffff0f00"])
        rejects(hex(bad), "malformed/truncated/tag/group/varint overflow");
    NSMutableData *bad = [overlap(@{}) mutableCopy]; n(bad, 6, 1);
    rejects(response(@[transition(bad, @[computedPreset(preset(1, 1), 1)], 1)]), "known wire type mismatch/duplicate");
    bad = [overlap(@{}) mutableCopy]; n(bad, 3, 180000);
    rejects(response(@[transition(bad, @[computedPreset(preset(1, 1), 1)], 1)]), "duplicate singular cue");
    bad = [preset(1, 1) mutableCopy]; [bad appendData:hex(@"1a03ff")];
    rejects(response(@[transition(overlap(@{}), @[computedPreset(bad, 1)], 1)]), "truncated preset automation framing");
    bad = [overlap(@{@3:NSNull.null}) mutableCopy]; v(bad, 3 * 8); v(bad, UINT64_C(0x100000000));
    rejects(response(@[transition(bad, @[computedPreset(preset(1, 1), 1)], 1)]), "int32 payload overflow");
    rejects(fixture(@{@9:@2}), "boolean payload must be zero or one");
    // Captured Spotify 9.1.90 Danza Kuduro -> Que Calor response shape: twenty
    // overlaps, each with a 23-preset menu. A proto3 empty/default preset is valid
    // wire data but must not become an executable choice or poison its siblings.
    NSMutableArray *nativeMenu = [NSMutableArray arrayWithObject:computedPreset([NSData data], .5)];
    for (int i = 1; i <= 22; ++i)
        [nativeMenu addObject:computedPreset(preset(i, i >= 11 && i <= 15 ? 4 : 3), .5)];
    NSMutableArray *nativeTransitions = [NSMutableArray array];
    for (unsigned i = 0; i < 20; ++i)
        [nativeTransitions addObject:transition(overlap(@{}), nativeMenu, 3.9)];
    NSDictionary *oneNativeMenu = planAt(response(@[nativeTransitions[0]]), 200, 100, 100, 8, 1);
    p = planAt(response(nativeTransitions), 200, 100, 100, 8, 1);
    check(p && [p[@"candidateCount"] unsignedIntegerValue] ==
        20 * [oneNativeMenu[@"candidateCount"] unsignedIntegerValue] &&
        [p[@"rejectedCount"] unsignedIntegerValue] >= 20 && [p[@"presetID"] intValue] != 0 &&
        [p[@"nativePresetRank"] unsignedIntegerValue] > 0,
        "native 20 by 23 preset menu accepts safe siblings beyond 256 wire choices");
    NSMutableArray *tooMany = [NSMutableArray array];
    for (unsigned i = 0; i < 1025; ++i) [tooMany addObject:computedPreset(preset(7, 3), 1)];
    rejects(response(@[transition(overlap(@{}), tooMany, 1)]), "1024 total wire-preset cap");
    [tooMany removeLastObject];
    p = plan(response(@[transition(overlap(@{}), tooMany, 1)]));
    check(p != nil && [p[@"candidateCount"] unsignedIntegerValue] <= 256 * 9,
        "1024 wire presets inclusive with bounded expanded selection storage");
    [tooMany removeAllObjects];
    for (unsigned i = 0; i < 257; ++i) [tooMany addObject:transition(nil, @[], 0)];
    rejects(response(tooMany), "transition count cap even with no presets");
    rejects([NSMutableData dataWithLength:4 * 1024 * 1024 + 1], "response byte cap");
    for (NSUInteger i = 0; i < wire.length; ++i) {
        // Any prefix that happens to end on a valid field boundary may itself be a valid proto;
        // otherwise errors must be reported safely. The full fixture is checked separately.
        NSData *prefix = [wire subdataWithRange:NSMakeRange(0, i)];
        NSString *e = nil; NSDictionary *r = SGAutoDJStreamingPlan(prefix, @"a", @"b", 200, 100, 100, 8, 0, &e);
        check(r || e.length > 0, "every truncated prefix handles bounds safely");
    }
    for (unsigned k = 0; k < 300; ++k) {
        uint8_t bytes[64]; uint32_t state = k + 1;
        for (unsigned j = 0; j < sizeof bytes; ++j) { state = state * 1664525 + 1013904223; bytes[j] = state >> 24; }
        NSString *e = nil; NSDictionary *r = SGAutoDJStreamingPlan([NSData dataWithBytes:bytes length:k % 64], @"a", @"b", 200, 100, 100, 8, k, &e);
        check(r || e.length > 0, "bounded random malformed wire");
    }
    for (NSNumber *invalid in @[@0, @(-1), @(NAN), @(INFINITY)])
        check(!planAt(fixture(@{}), invalid.doubleValue, 100, 100, 8, 0), "known finite outgoing duration required");
    check(!planAt(fixture(@{}), 200, NAN, 100, 8, 0), "nonfinite incoming duration");
    check(!planAt(fixture(@{}), 200, 100, -1, 8, 0), "negative playback position");
    check(!planAt(fixture(@{}), 200, 100, 100, NAN, 0), "nonfinite blend preference");

    NSString *uri = @"spotify:track:0123456789ABCDEFGHIJKL";
    check([SGAutoDJContextTrackUpdateRequest(@"s", uri, @"u", @{}, &error)
        isEqual:hex(@"0a017312290a2473706f746966793a747261636b3a303132333435363738394142434445464748494a4b4c120175")],
        "independent context-update wire vector");
    NSDictionary *metadata = @{@"z":@"last", @"a":@"first", @"":@"", @"é":@"世界"};
    NSData *update = SGAutoDJContextTrackUpdateRequest(@"session", uri, @"uid", metadata, &error);
    check(update && !error, "context track request with all string metadata");
    NSArray *updateFields = fields(update), *trackFields = fields(updateFields[1][2]);
    check(updateFields.count == 2 && [updateFields[0][2] isEqual:[@"session" dataUsingEncoding:NSUTF8StringEncoding]] &&
        [trackFields[0][2] isEqual:[uri dataUsingEncoding:NSUTF8StringEncoding]] &&
        [trackFields[1][2] isEqual:[@"uid" dataUsingEncoding:NSUTF8StringEncoding]] && trackFields.count == 6,
        "update exact session/contextTrack fields; optional logging omitted");
    NSMutableDictionary *decodedMetadata = [NSMutableDictionary dictionary];
    NSMutableArray *encodedKeys = [NSMutableArray array];
    for (NSUInteger i = 2; i < trackFields.count; ++i) {
        NSArray *entry = fields(trackFields[i][2]);
        NSString *key = [[NSString alloc] initWithData:entry[0][2] encoding:NSUTF8StringEncoding];
        NSString *value = [[NSString alloc] initWithData:entry[1][2] encoding:NSUTF8StringEncoding];
        decodedMetadata[key] = value; [encodedKeys addObject:key];
    }
    check([decodedMetadata isEqual:metadata] && [encodedKeys isEqual:@[@"", @"a", @"z", @"é"]], "all map entries preserved with deterministic key order");
    check([update isEqual:SGAutoDJContextTrackUpdateRequest(@"session", uri, @"uid", @{@"é":@"世界", @"a":@"first", @"":@"", @"z":@"last"}, &error)],
          "dictionary insertion order does not affect request");
    NSString *withNUL = [NSString stringWithCharacters:nul length:3];
    check(SGAutoDJContextTrackUpdateRequest(@"s", uri, @"u", @{withNUL:withNUL}, &error) != nil,
        "valid string metadata preserves embedded NUL");
    for (NSString *invalid in @[@"", @"spotify:album:0123456789ABCDEFGHIJKL", @"spotify:track:short", @"spotify:track:0123456789ABCDEFGHIJK!"])
        check(!SGAutoDJContextTrackUpdateRequest(@"s", invalid, @"u", @{}, &error) && error.length, "update Spotify track URI bounds");
    check(!SGAutoDJContextTrackUpdateRequest(@"", uri, @"u", @{}, &error), "update requires session");
    check(!SGAutoDJContextTrackUpdateRequest(@"s", uri, @"", @{}, &error), "update requires uid");
    check(!SGAutoDJContextTrackUpdateRequest(@"s", uri, @"u", (id)@{@1:@"v"}, &error), "update non-string map key");
    check(!SGAutoDJContextTrackUpdateRequest(@"s", uri, @"u", (id)@{@"k":@1}, &error), "update non-string map value");
    NSString *large = [@"x" stringByPaddingToLength:65537 withString:@"x" startingAtIndex:0];
    check(!SGAutoDJContextTrackUpdateRequest(@"s", uri, @"u", @{@"k":large}, &error), "metadata value cap");
    NSMutableDictionary *largeMap = [NSMutableDictionary dictionary];
    NSString *value = [large substringToIndex:65536];
    for (unsigned i = 0; i < 17; ++i) largeMap[[NSString stringWithFormat:@"%u", i]] = value;
    check(!SGAutoDJContextTrackUpdateRequest(@"s", uri, @"u", largeMap, &error), "update total 1 MiB cap");
    printf("streaming checks=%u failures=%u\n", checks, failures);
    return failures ? 1 : 0;
} }
