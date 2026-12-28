// Keep the native white knob for saturated accents, including bright greens.
// Only a near-white neutral track needs a contrasting knob.
#import <UIKit/UIKit.h>

static inline BOOL SGSwitchNeedsDarkThumb(UIColor *track) {
    CGFloat r, g, b, a;
    if (![track getRed:&r green:&g blue:&b alpha:&a]) return NO;
    return a >= 0.8 && MIN(r, MIN(g, b)) >= 0.88;
}

static inline UIColor *SGSwitchDarkThumb(void) {
    return [UIColor colorWithWhite:0.115 alpha:1];
}
