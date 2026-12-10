#import "SGAutoDJBackendPolicy.h"
#import "SGAutoDJNativeContext.h"
#import "Shared/AdBlock/Protobuf.h"

BOOL SGAutoDJBackendPolicyEnabled(BOOL autoMixOn, NSInteger style, NSString *spotifyVersion) {
    return autoMixOn && style == 0 && SGAutoDJNativeContextRecognizesImage();
    // SGAutoMixBeatMatched / Smart AutoDJ; this native backend was only verified on 9.1.90.
}

static NSData *SGBackendBoolValue(BOOL value) {
    // Preserve scalar presence, matching the explicit assignment used by the verified cache trial.
    return SGPBSerialize(@[SGPBVarint(1, value ? 1 : 0)]);
}

static void SGBackendSetValue(NSMutableArray<SGPBField *> *value, SGPBField *replacement) {
    [value filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(SGPBField *field, NSDictionary *bindings) {
        return field.number < 3 || field.number > 5;
    }]];
    [value addObject:replacement];
}

NSData *SGAutoDJBackendPolicyPatchConfiguration(NSData *configuration, BOOL smartAutoDJ) {
    if (![configuration isKindOfClass:NSData.class]) return nil;
    if (!smartAutoDJ) return configuration;

    NSMutableArray<SGPBField *> *fields = SGPBParse(configuration);
    if (!fields) return nil;
    BOOL found = NO;
    for (SGPBField *field in fields) {
        if (field.number != 3 || field.wire != 2) continue;
        NSMutableArray<SGPBField *> *value = SGPBParse(field.payload);
        SGPBField *identifier = SGPBFirst(value, 1);
        NSArray<SGPBField *> *parts = identifier ? SGPBParse(identifier.payload) : nil;
        if (![SGPBText(SGPBFirst(parts, 1)) isEqualToString:@"core-list-player"] ||
            ![SGPBText(SGPBFirst(parts, 2)) isEqualToString:@"enable_list_player"]) continue;
        SGBackendSetValue(value, SGPBBytes(3, SGBackendBoolValue(NO)));
        field.payload = SGPBSerialize(value);
        found = YES;
    }
    if (!found) {
        NSData *identifier = SGPBSerialize(@[
            SGPBString(1, @"core-list-player"),
            SGPBString(2, @"enable_list_player")
        ]);
        [fields addObject:SGPBBytes(3, SGPBSerialize(@[
            SGPBBytes(1, identifier),
            SGPBBytes(3, SGBackendBoolValue(NO))
        ]))];
    }
    return SGPBSerialize(fields);
}
