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

NSData *SGAutoDJBackendPolicyPatchCachedProperties(NSData *propertiesBin, BOOL smartAutoDJ) {
    if (![propertiesBin isKindOfClass:NSData.class]) return nil;
    if (!smartAutoDJ) return propertiesBin;

    NSMutableArray<SGPBField *> *fields = SGPBParse(propertiesBin);
    if (!fields) return nil;
    BOOL changed = NO;
    for (SGPBField *field in fields) {
        if (field.number != 1 || field.wire != 2) continue;
        NSMutableArray<SGPBField *> *entry = SGPBParse(field.payload);
        if (!entry) continue;
        if (![SGPBText(SGPBFirst(entry, 5)) isEqualToString:@"core-list-player"] ||
            ![SGPBText(SGPBFirst(entry, 6)) isEqualToString:@"enable_list_player"]) continue;
        SGPBField *boolField = SGPBFirst(entry, 1);
        NSData *desired = SGBackendBoolValue(NO);
        if (boolField && boolField.wire == 2 && [boolField.payload isEqualToData:desired]) continue;
        if (boolField) {
            boolField.wire = 2;
            boolField.payload = desired;
        } else {
            [entry addObject:SGPBBytes(1, desired)];
        }
        field.payload = SGPBSerialize(entry);
        changed = YES;
    }
    return changed ? SGPBSerialize(fields) : propertiesBin;
}

NSData *SGAutoDJBackendPolicyPatchResponse(NSURL *url, NSData *body, BOOL smartAutoDJ) {
    if (!smartAutoDJ || !url || !body.length) return nil;
    NSString *path = url.path ?: @"";
    NSData *(^patchConfig)(NSData *) = ^NSData *(NSData *configuration) {
        return SGAutoDJBackendPolicyPatchConfiguration(configuration, YES);
    };
    if ([path containsString:@"remote-config-resolver/v3/configuration"]) {
        return SGPBEdit(body, @[@1], patchConfig);
    }
    if ([path containsString:@"/v1/customize"]) {
        return SGPBEdit(body, @[@1, @1, @1], patchConfig);
    }
    if ([path containsString:@"/bootstrap"]) {
        return SGPBEdit(body, @[@2, @1, @1, @1, @1, @1], patchConfig);
    }
    return nil;
}
