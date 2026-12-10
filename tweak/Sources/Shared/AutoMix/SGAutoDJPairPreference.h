#import <Foundation/Foundation.h>

// One defaults key per directed pair avoids read/modify/write races across pairs.
static inline NSString *SGAutoDJPairPreferenceKey(NSString *from, NSString *to) {
    for (id uri in @[from ?: NSNull.null, to ?: NSNull.null]) {
        if (![uri isKindOfClass:NSString.class] || [uri length] != 36 ||
            ![uri hasPrefix:@"spotify:track:"]) return nil;
    }
    return [NSString stringWithFormat:@"Vitrine.AutoDJ.Pair.%@.%@", [from substringFromIndex:14],
            [to substringFromIndex:14]];
}

static inline NSString *SGAutoDJPairPreference(NSString *key) {
    NSString *value=key ? [NSUserDefaults.standardUserDefaults stringForKey:key] : nil;
    return [value isEqual:@"filtered-crossfade"] ? @"filter" : value;
}
