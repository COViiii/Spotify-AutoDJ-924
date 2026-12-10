#import <Foundation/Foundation.h>
#import <math.h>

#define SGAutoDJStretchPreference @"spotifyglass.automix.maxStretchPercent"

static inline NSInteger SGAutoDJStretchPercent(void) {
    id value = [NSUserDefaults.standardUserDefaults objectForKey:SGAutoDJStretchPreference];
    if (![value isKindOfClass:NSNumber.class] || !isfinite([value doubleValue])) return 0;
    return MAX(1, MIN(25, [value integerValue]));
}

#define SGAutoDJOverlapPreference @"spotifyglass.automix.longOverlap"

static inline BOOL SGAutoDJPrefersLongOverlap(void) {
    id stored = [NSUserDefaults.standardUserDefaults objectForKey:SGAutoDJOverlapPreference];
    return ![stored isKindOfClass:NSNumber.class] || [stored boolValue];
}
