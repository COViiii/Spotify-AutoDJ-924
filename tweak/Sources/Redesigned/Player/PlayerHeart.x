// A heart presentation over Spotify's own save control in the full player.
// The original button retains its action, enabled state, and accessibility label.
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Player.h"

static char kHeartKey, kSaveKey, kSavedStateKey;

static void showHeart(UIButton *button) {
    UIImageView *heart = objc_getAssociatedObject(button, &kHeartKey);
    if (!heart) return;
    BOOL saved = button.isSelected;
    NSNumber *shown = objc_getAssociatedObject(heart, &kSavedStateKey);
    if (!shown || shown.boolValue != saved) {
        UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:25 weight:UIImageSymbolWeightRegular];
        heart.image = [UIImage systemImageNamed:saved ? @"star.fill" : @"star" withConfiguration:config];
        heart.tintColor = SGRPrimary();
        objc_setAssociatedObject(heart, &kSavedStateKey, @(saved), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (!CGRectEqualToRect(heart.frame, button.bounds)) heart.frame = button.bounds;
    for (UIView *child in button.subviews) {
        if (child == heart) continue;
        if (child.alpha != 0) child.alpha = 0;
        child.accessibilityElementsHidden = YES;
    }
    if (button.subviews.lastObject != heart) [button bringSubviewToFront:heart];
}

static void heartIn(UIViewController *unit) {
    UIView *view = SGRFindByIdentifier(unit.viewIfLoaded, @"Components.UI.AddToButton", &kSaveKey);
    if (![view isKindOfClass:UIButton.class]) return;
    UIButton *button = (UIButton *)view;
    UIImageView *heart = objc_getAssociatedObject(button, &kHeartKey);
    if (!heart) {
        heart = [UIImageView new];
        heart.contentMode = UIViewContentModeCenter;
        heart.userInteractionEnabled = NO;
        heart.isAccessibilityElement = NO;
        heart.accessibilityIdentifier = @"vitrine.player.save-heart";
        heart.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        objc_setAssociatedObject(button, &kHeartKey, heart, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [button addSubview:heart];
    }
    showHeart(button);
    SGRPlayerReferenceRefresh();
}

%hook _TtC20NowPlaying_ModesImpl23InformationElementsUnit
- (void)viewDidLayoutSubviews {
    %orig;
    heartIn((UIViewController *)self);
}
%end

%hook UIButton
- (void)layoutSubviews {
    %orig;
    if (objc_getAssociatedObject(self, &kHeartKey)) { showHeart(self); SGRPlayerReferenceRefresh(); }
}
- (void)setSelected:(BOOL)selected {
    %orig;
    if (objc_getAssociatedObject(self, &kHeartKey)) { showHeart(self); SGRPlayerReferenceRefresh(); }
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    SGRequireClasses(@[@"_TtC20NowPlaying_ModesImpl23InformationElementsUnit"]);
}
