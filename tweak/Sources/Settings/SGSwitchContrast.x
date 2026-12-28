// UISwitch uses a white thumb in both positions. Remember the original tint
// only on switches that actually acquire a white on-track, and give it back
// when the switch is turned off, reused or recolored. No new gestures.
#import "Core/SGCore.h"
#import "Core/SGSwitchContrast.h"
#import <objc/runtime.h>

static char kPreviousThumb;

static void syncThumb(UISwitch *toggle) {
    UIColor *on = toggle.onTintColor;
    id previous = objc_getAssociatedObject(toggle, &kPreviousThumb);
    BOOL dark = toggle.isOn && on && SGSwitchNeedsDarkThumb([on resolvedColorWithTraitCollection:toggle.traitCollection]);
    if (!dark && !previous) return;
    if (dark && !previous) {
        objc_setAssociatedObject(toggle, &kPreviousThumb, toggle.thumbTintColor ?: NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIColor *wanted = dark ? SGSwitchDarkThumb() : previous == NSNull.null ? nil : previous;
    if (toggle.thumbTintColor != wanted && ![toggle.thumbTintColor isEqual:wanted]) toggle.thumbTintColor = wanted;
    if (!dark) objc_setAssociatedObject(toggle, &kPreviousThumb, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

%hook UISwitch
- (void)layoutSubviews {
    %orig;
    syncThumb((UISwitch *)self);
}
- (void)setOn:(BOOL)on animated:(BOOL)animated {
    %orig;
    syncThumb((UISwitch *)self);
}
- (void)setOnTintColor:(UIColor *)color {
    %orig;
    syncThumb((UISwitch *)self);
}
%end

%ctor {
    // The older glass switch draws its own knob in SGGlassThumb.m.
    if (SGUseLegacyGlass()) return;
    %init;
}
