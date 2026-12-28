// The mini player keeps Play and, above the tab bar, Next. Device selection
// stays in the full-screen player. Hide the arranged wrapper so its width
// returns to the title. Leave the device subtitle in InformationContainer alone.
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "NowPlayingBar.h"

// `marker` is a literal: SGClassNamed keeps its answers by the marker's address.
static BOOL insideClass(UIView *view, NSString *marker) {
    for (UIView *v = view; v; v = v.superview) if (SGClassNamed(v.class, marker)) return YES;
    return NO;
}

// What this file hid, so the switch going the other way shows it again. The alpha too: an item the minimized tab bar's row
// also tucked away (NowPlayingBar.x) is left faded out while it is hidden here.
static NSHashTable<UIView *> *sg_like;

static UIView *rowItem(UIView *view) {
    UIView *item = view;
    while (item.superview && ![item.superview isKindOfClass:UIStackView.class]) item = item.superview;
    return item.superview ? item : nil;
}

static void showAgain(NSHashTable<UIView *> *hidden) {
    for (UIView *item in hidden.allObjects) {
        item.hidden = NO;
        item.alpha = 1;
    }
    [hidden removeAllObjects];
}

static void hide(UIView *button, NSHashTable<UIView *> *hidden) {
    UIView *item = rowItem(button);
    if (!item) return;
    // One already hidden and not faded is Spotify's doing, and stays Spotify's.
    if (!item.hidden || item.alpha == 0) [hidden addObject:item];
    if (!item.hidden) item.hidden = YES;
}

static BOOL isOutputButton(UIView *v) {
    return SGClassNamed(v.class, @"ConnectButtonView") || SGClassNamed(v.class, @"ConnectStateView")
        || [v.accessibilityIdentifier isEqualToString:@"Components.ConnectButtonOutputSwitcher"];
}

static UIStackView *buttons(UIView *bar) {
    static char kPlayKey;
    UIView *play = SGRFindByIdentifier(bar, @"SPTNowPlayingPlayButton", &kPlayKey);
    return (UIStackView *)rowItem(play).superview;
}

static void hideOutput(UIStackView *row, UIView *bar) {
    if (row) {
        // Only inspect visible arranged buttons. A hidden wrapper needs no work
        // until Spotify shows it again or replaces it during a route change.
        for (UIView *item in row.arrangedSubviews) {
            if (item.hidden) continue;
            UIView *device = SGFirstView(item, ^BOOL(UIView *v) { return isOutputButton(v); });
            if (device && !insideClass(device, @"InformationContainer")) item.hidden = YES;
        }
        return;
    }
    // Some layouts insert Connect before Play is available.
    SGForEachView(bar, ^(UIView *v) {
        if (!isOutputButton(v) || insideClass(v, @"InformationContainer")) return;
        UIView *item = rowItem(v);
        if (item && !item.hidden) item.hidden = YES;
    });
}

void SGRBarHideButtons(UIView *bar) {
    if (!bar) return;
    hideOutput(buttons(bar), bar);
    if (!sg_like) sg_like = [NSHashTable weakObjectsHashTable];
    // A sheet's bar (inSheet in NowPlayingBar.x) keeps the Like button: it gets no Next in its place.
    if (bar != sgr_nowPlayingRoot) return;
    static char kLikeKey;
    if (!SGFlag(SGRHideBarLike, SGRBarSlim(bar.window))) showAgain(sg_like);
    else hide(SGRFindByIdentifier(bar, @"Components.UI.AddToButton", &kLikeKey), sg_like);
}

BOOL SGRBarHidesButton(UIView *item) {
    return [sg_like containsObject:item];
}

%hook _TtC18NowPlaying_BarImpl27NowPlayingBarViewController
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *bar = ((UIViewController *)self).view;
    UIStackView *row = buttons(bar);
    if (row && bar == sgr_nowPlayingRoot) SGRBarWatchButtons(row, bar);
    SGRBarHideButtons(bar);
}
%end

%ctor {
    // Turned on here, it is there: the native look's row turns the same button off by Spotify's flag.
    if (SGString(SGRHideBarLike) && !SGHidden(SGRHideBarLike)) SGRedesignForceFlags(@"mini player", @{SGRBarLikeFlag: @YES});
    if (!SGRedesignedUI()) return;
    %init;
    SGRequireClasses(@[@"_TtC18NowPlaying_BarImpl27NowPlayingBarViewController"]);
}
