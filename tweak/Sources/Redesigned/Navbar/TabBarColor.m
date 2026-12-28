#import <objc/message.h>
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Core/SGGlass.h"
#import "Settings/SGModPage.h"
#import "Redesigned/Kit/SGRAccent.h"
#import "Redesigned/Kit/SGRAccentSwatches.h"
#import "Core/SGBackdropLuma.h"
#import "Redesigned/Kit/SGRGlass.h"
#import "Redesigned/Kit/SGRTokens.h"
#import "Redesigned/Theme/AppLook.h"
#import "TabBarColor.h"
#import "TabBarInk.h"

static NSInteger colorRGB(void) {
    NSInteger stored = SGInt(SGRKeyTabBarColor, SGRGlassColorNone);
    if (stored == SGRGlassColorAccent) stored = SGRAccentRGB();
    return stored < 0 || stored > 0xFFFFFF || SGBelowiOS26() || SGRLookNow() ? SGRGlassColorNone : stored;
}

// The same object for the same color, so the bar's passes can tell that nothing changed.
UIColor *SGRTabBarColor(void) {
    static NSInteger madeFor = SGRGlassColorNone;
    static UIColor *made;
    NSInteger rgb = colorRGB();
    if (rgb < 0) return nil;
    if (!made || rgb != madeFor) made = SGColorRGB(rgb);
    madeFor = rgb;
    return made;
}

UIColor *SGRTabBarInk(void) {
    NSInteger rgb = colorRGB();
    if (rgb < 0) return nil;
    return SGRBlackReadsBetter(rgb) ? UIColor.blackColor : UIColor.whiteColor;
}

UIUserInterfaceStyle SGRTabBarStyle(void) {
    return SGRTabBarInk() == UIColor.blackColor ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
}

void SGRInkTabBar(UITabBar *bar) {
    UIColor *ink = SGRTabBarInk();
    UIColor *wanted = ink ?: SGRAccent();
    if (![bar.tintColor isEqual:wanted]) bar.tintColor = wanted;
    UIUserInterfaceStyle style = SGRTabBarStyle();
    if (bar.overrideUserInterfaceStyle != style) bar.overrideUserInterfaceStyle = style;
}

// Sampling each pane separately can switch the bar between black and gray even at
// rest. The search field, mini player and tabs keep one shade through every scroll.
static const CGFloat kBarShade = 0.64;

UIColor *SGRBarTint(void) {
    static UIColor *tint;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!SGBelowiOS26() && !SGRLookNow())
            tint = [SGGlassDimmedTint() colorWithAlphaComponent:kBarShade];
    });
    return tint;
}

void SGRTintBarGlass(UIView *pane) {
    static char kTintedKey;
    UIColor *tint = SGRBarTint();
    if (!tint || ![pane isKindOfClass:UIVisualEffectView.class]) return;
    // SGRShowGlass temporarily removes the effect, then restores this same tinted material.
    UIVisualEffectView *glass = (UIVisualEffectView *)pane;
    if (objc_getAssociatedObject(pane, &kTintedKey) || !glass.effect) return;
    UIVisualEffect *effect = SGGlassEffect();
    if (![effect respondsToSelector:@selector(setTintColor:)]) return;
    [effect setValue:tint forKey:@"tintColor"];
    objc_setAssociatedObject(pane, &kTintedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [UIView performWithoutAnimation:^{ glass.effect = effect; }];
}

UIColor *SGRTabBarGlassTint(__unused UIView *platter) {
    UIColor *picked = SGRTabBarColor();
    if (picked || !SGRBarTint()) return picked;
    static UIColor *dark;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ dark = [UIColor colorWithWhite:0 alpha:kBarShade]; });
    return dark;
}

UIView *SGRTabBarPlatter(UIView *bar) {
    if (!bar) return nil;
    return SGFirstView(bar, ^BOOL(UIView *v) {
        return !v.hidden && v.alpha >= 0.01 && SGClassNamed(v.class, @"PlatterView");
    });
}

void SGRTintTabBarPlatter(UIView *platter) {
    static char kTintKey;
    if (!platter) return;
    UIColor *color = SGRTabBarGlassTint(platter);
    if ((!color && !objc_getAssociatedObject(platter, &kTintKey))) return;
    // -[UIView _background] is the _UIViewGlass UIKit draws the platter with (UIKitCore, iOS 27.0).
    SEL get = NSSelectorFromString(@"_background"), set = NSSelectorFromString(@"_setBackground:");
    id glass = [platter respondsToSelector:get] ? ((id (*)(id, SEL))objc_msgSend)(platter, get) : nil;
    if (![glass respondsToSelector:@selector(setTintColor:)] || ![platter respondsToSelector:set]) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{ SGLog(@"tab bar: no glass to tint on %@ (%@)", platter.class, [glass class]); });
        return;
    }
    UIColor *now = ((UIColor *(*)(id, SEL))objc_msgSend)(glass, @selector(tintColor));
    if (now == color || [now isEqual:color]) return;
    ((void (*)(id, SEL, id))objc_msgSend)(glass, @selector(setTintColor:), color);
    ((void (*)(id, SEL, id))objc_msgSend)(platter, set, glass);
    objc_setAssociatedObject(platter, &kTintKey, color, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
