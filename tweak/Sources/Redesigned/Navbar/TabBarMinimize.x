// What minimizes the glass bar and what brings it back (TabBar.x draws it): a page scrolled down by a
// finger or the fling after it, and scrolled back up or to its top (MinimizeStep.h). After the bar changes some
// other way (a tap on its circle, a tab, the player), only a new touch minimizes it again: the fling still
// running would otherwise undo the tap at once; another tab (TabBar.x);
// and the full screen player opening or closing, which takes Spotify's pictures of the bars to move with it
// and would have moved the card from the tab bar's row back up to its place above the bar (unless SGRTabBarKeepsMinimized).
//
// On a phone on its side (Kit/SGRSideways.h) the bar and the card on two rows would take a third of the screen, so there it is
// minimized as the app turns (TabBar.x), whatever the setting, and only a tap on its circle brings it back until
// the next scroll down.
//
// Only a page's own scroll views count: those inside Spotify's tab bar container. The player and the now
// playing bar are outside it, and a shelf scrolling sideways has nothing to scroll down.
#import <UIKit/UIGestureRecognizerSubclass.h>
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRSideways.h"
#import "Redesigned/Kit/SGRTokens.h"
#import "Navbar.h"
#import "MinimizeStep.h"
#import "Shared/Player/PlayerEvents.h"

static Class sg_containerClass;
static __weak UIScrollView *sg_page;
// Protect a return through touch-up and the following deceleration. A
// reloaded row or the old fling can move the offset forward in that interval.
static __weak UIScrollView *sg_returnPage;
static SGRMinimizeTrack sg_track;
static BOOL sg_waitForTouch;
// Set while answering a scroll so re-entrant -setContentOffset: callbacks from safe-area/transform updates
// do not re-enter scrolled().
static BOOL sg_answering;
static void attachPanWatcher(UIScrollView *scrollView);

static BOOL inContainer(UIView *view) {
    for (UIResponder *r = view.nextResponder; r; r = r.nextResponder) if ([r isKindOfClass:sg_containerClass]) return YES;
    return NO;
}

static BOOL expandsOnReturn(void) {
    return !SGRLegacyTabBarOn() || SGEnabled(SGRKeyNavbarExpandOnScrollUp);
}

static void scrolled(UIScrollView *scrollView, CGFloat before) {
    if (SGRLegacySearchTransitionBlocksMinimize() && !SGRTabBarMinimized()) {
        if (!SGRLegacyTabBarOn() && SGHidden(SGRKeyNavbarScrollSquish)) {
            sg_answering = YES;
            SGRSetTabBarScrollSquish(0, !SGRReduceMotion());
            sg_answering = NO;
        }
        sg_page = nil;
        sg_waitForTouch = YES;
        return;
    }
    if (!scrollView.isTracking && !scrollView.isDecelerating) {
        // A status bar tap or a second tap on Home can return to the top without a drag.
        // Only count a page that moved from below its top to the top itself:
        // any scroll view of the container laid out again at its own top (a shelf, a page of another tab) is not.
        if (!SGRTabBarMinimized() || SGRSideways(scrollView.window)) return;
        UIEdgeInsets inset = scrollView.adjustedContentInset;
        CGFloat top = -inset.top, bottom = scrollView.contentSize.height + inset.bottom - scrollView.bounds.size.height;
        if (before > top + 1 && scrollView.contentOffset.y <= top + 1 && bottom - top >= kSGRMinimizeRange && inContainer(scrollView)) {
            sg_answering = YES;
            SGRSetTabBarMinimized(NO, YES);
            sg_answering = NO;
        }
        return;
    }

    CGFloat offset = scrollView.contentOffset.y;
    BOOL squishAllowed = !SGRLegacyTabBarOn() && SGEnabled(SGRKeyNavbarMinimize) && SGHidden(SGRKeyNavbarScrollSquish);
    BOOL squishSwitch = squishAllowed && !SGRReduceMotion();
    BOOL currentMinimized = SGRTabBarMinimizedTarget();
    if (scrollView != sg_page) {
        if (!inContainer(scrollView)) return;
        // A shelf or a short list has no way to go, and would take the count over from the page it is on.
        UIEdgeInsets inset = scrollView.adjustedContentInset;
        if (scrollView.contentSize.height + inset.top + inset.bottom - scrollView.bounds.size.height < kSGRMinimizeRange) return;
        sg_page = scrollView;
        sg_track = (SGRMinimizeTrack){before, currentMinimized};
    }
    if (squishSwitch) attachPanWatcher(scrollView);
    // The bar changed some other way (a tab, the player): the scroll counts from here.
    if (sg_track.minimized != currentMinimized) {
        sg_track = (SGRMinimizeTrack){before, currentMinimized};
        sg_waitForTouch = YES;
    }
    if (scrollView == sg_returnPage && !currentMinimized && !SGRSideways(scrollView.window)) {
        sg_track = (SGRMinimizeTrack){offset, false};
        return;
    }
    if (scrollView.isTracking) sg_waitForTouch = NO;
    UIEdgeInsets inset = scrollView.adjustedContentInset;
    CGFloat top = -inset.top, bottom = scrollView.contentSize.height + inset.bottom - scrollView.bounds.size.height;
    BOOL sideways = SGRSideways(scrollView.window);
    BOOL allowMinimize = (SGEnabled(SGRKeyNavbarMinimize) || sideways) && !sg_waitForTouch;
    BOOL expandsOnUp = expandsOnReturn();
    BOOL squishOn = allowMinimize && squishSwitch;
    CGFloat progress = (squishOn && scrollView.isTracking) ? SGRMinimizeProgress(&sg_track, offset, top, bottom) : 0;
    BOOL minimized = SGRMinimizeStepEx(&sg_track, offset, top, bottom, expandsOnUp);
    if (minimized == currentMinimized || (minimized ? !allowMinimize : sideways)) {
        sg_track.minimized = currentMinimized;
        if (squishSwitch) {
            if (SGRTabBarMinimized() == SGRTabBarMinimizedTarget()) {
                sg_answering = YES;
                SGRSetTabBarScrollSquish((squishOn && !minimized) ? progress : 0, !scrollView.isTracking);
                sg_answering = NO;
            }
        } else if (squishAllowed && SGRReduceMotion()) {
            sg_answering = YES;
            SGRSetTabBarScrollSquish(0, NO);
            sg_answering = NO;
        }
        return;
    }
    // While the mini player is held with one finger, a second finger can
    // scroll the page. An animation inherited from the held interaction can
    // retain the tab bar's old snapshot until that first finger lifts. Move
    // the fallback bar and its mini player *now*, independently of the held
    // interaction, rather than exposing a suddenly changed bar on release.
    BOOL interactiveHold = SGRLegacyTabBarOn() && SGRLegacyNowPlayingHeld();
    sg_answering = YES;
    SGRSetTabBarMinimized(minimized, !interactiveHold);
    sg_answering = NO;
}

static void releaseSquishIfIdle(UIScrollView *scrollView) {
    if (!scrollView || scrollView != sg_page || SGRLegacyTabBarOn() || !SGHidden(SGRKeyNavbarScrollSquish)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (sg_page == scrollView && !sg_page.isTracking && !SGRTabBarIsTransitioning() &&
            !SGRTabBarMinimizedTarget() && !SGRTabBarMinimized()) {
            if (!sg_page.isDecelerating) sg_track.turn = sg_page.contentOffset.y;
            SGRSetTabBarScrollSquish(0, !SGRReduceMotion());
        }
    });
}

void SGRExpandInWideWindow(UIView *stockBar) {
    if (!SGRTabBarMinimized() || stockBar.traitCollection.horizontalSizeClass != UIUserInterfaceSizeClassRegular) return;
    // A large phone on its side is as wide, and minimized there.
    if (!SGRSideways(stockBar.window)) SGRSetTabBarMinimized(NO, NO);
}

@interface SGRScrollPanWatcher : NSObject
@property (nonatomic, weak) UIScrollView *scrollView;
- (void)panChanged:(UIPanGestureRecognizer *)pan;
@end

@implementation SGRScrollPanWatcher
- (void)panChanged:(UIPanGestureRecognizer *)pan {
    UIGestureRecognizerState state = pan.state;
    if (state == UIGestureRecognizerStateEnded ||
        state == UIGestureRecognizerStateCancelled ||
        state == UIGestureRecognizerStateFailed) {
        releaseSquishIfIdle(self.scrollView);
    }
}
@end

static char kPanWatcherKey;
static void attachPanWatcher(UIScrollView *scrollView) {
    UIPanGestureRecognizer *pan = scrollView.panGestureRecognizer;
    if (!pan || objc_getAssociatedObject(pan, &kPanWatcherKey)) return;
    SGRScrollPanWatcher *watcher = [SGRScrollPanWatcher new];
    watcher.scrollView = scrollView;
    [pan addTarget:watcher action:@selector(panChanged:)];
    objc_setAssociatedObject(pan, &kPanWatcherKey, watcher, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// One passive observer per tab container. It never recognizes, delays
// touches, or competes with the page's gestures. Starting at touch-down
// covers flings interrupted at the bottom, nested lists and panes that
// rebase their pan translation while Spotify updates the content.
@interface SGRPageDragObserver : UIGestureRecognizer
@end

@implementation SGRPageDragObserver {
    __weak UIScrollView *_page;
    SGRMinimizeDrag _drag;
}

- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)other { return NO; }
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)other { return NO; }

- (void)reset {
    if (sg_returnPage && sg_returnPage == _page) {
        // Ignore residual inertia, but let the next scroll take ownership
        // even if it comes from a trackpad or another input device.
        sg_waitForTouch = YES;
        sg_returnPage = nil;
    }
    _page = nil;
    [super reset];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_page || touches.count != 1 || SGRUIKitTabBarOn() || !expandsOnReturn() ||
        (!SGEnabled(SGRKeyNavbarMinimize) && !SGRTabBarMinimizedTarget()) || SGRSideways(self.view.window)) {
        self.state = UIGestureRecognizerStateFailed;
        return;
    }
    UITouch *touch = touches.anyObject;
    for (UIView *v = touch.view; v && v != self.view; v = v.superview) {
        if (![v isKindOfClass:UIScrollView.class]) continue;
        UIScrollView *list = (UIScrollView *)v;
        if (!list.scrollEnabled || !list.panGestureRecognizer.enabled) continue;
        UIEdgeInsets insets = list.adjustedContentInset;
        CGFloat range = list.contentSize.height + insets.top + insets.bottom - list.bounds.size.height;
        if (range <= 1 && !list.alwaysBounceVertical) continue;
        _page = list;
        if (range >= kSGRMinimizeRange) break;
    }
    if (!_page) {
        self.state = UIGestureRecognizerStateFailed;
        return;
    }
    sg_returnPage = nil;
    CGPoint start = [touch locationInView:nil];
    _drag = (SGRMinimizeDrag){start.x, start.y, SGRUndecided};
}

- (void)observeTouch:(UITouch *)touch {
    UIScrollView *page = _page;
    if (!page.window || !touch) return;
    CGPoint point = [touch locationInView:nil];
    SGRDragDirection prior = _drag.direction;
    SGRDragDirection direction = SGRDragStep(&_drag, point.x, point.y);
    if (direction == SGRHorizontal) {
        self.state = UIGestureRecognizerStateFailed;
        return;
    }
    if (direction == SGRForward && prior != SGRForward) sg_returnPage = nil;
    if (direction != SGRReturning || sg_answering || SGRSideways(page.window)) return;
    if (sg_returnPage == page && !SGRTabBarMinimizedTarget()) return;
    sg_returnPage = page;
    sg_page = page;
    sg_track = (SGRMinimizeTrack){page.contentOffset.y, false};
    // Cancel even a deferred collapse. The old motion must not be able
    // to put the mini player back into its circle after the reversal.
    sg_answering = YES;
    if (SGRTabBarMinimizedTarget() || SGRTabBarMinimized())
        SGRSetTabBarMinimized(NO, !(SGRLegacyTabBarOn() && SGRLegacyNowPlayingHeld()));
    else if (SGHidden(SGRKeyNavbarScrollSquish)) SGRSetTabBarScrollSquish(0, !SGRReduceMotion());
    sg_answering = NO;
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self observeTouch:touches.anyObject];
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self observeTouch:touches.anyObject];
    if (self.state == UIGestureRecognizerStatePossible) self.state = UIGestureRecognizerStateFailed;
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    self.state = UIGestureRecognizerStateFailed;
}
@end

%hook _TtC23NavigationUI_TabBarImpl19TabBarContainerImpl
- (void)viewDidLoad {
    %orig;
    SGRPageDragObserver *observer = [[SGRPageDragObserver alloc] initWithTarget:nil action:nil];
    observer.cancelsTouchesInView = NO;
    observer.delaysTouchesBegan = NO;
    observer.delaysTouchesEnded = NO;
    [((UIViewController *)self).view addGestureRecognizer:observer];
}
%end

%hook UIScrollView
- (void)setContentOffset:(CGPoint)offset {
    CGFloat before = self.contentOffset.y;
    %orig;
    if (sg_answering || SGRUIKitTabBarOn()) return;   // UIKit does it there
    // Off, only a phone on its side minimizes the bar. The count starts afresh once a scroll matters again.
    if (!SGEnabled(SGRKeyNavbarMinimize) && !SGRTabBarMinimized() && !SGRSideways(self.window)) {
        if (self == sg_page) sg_page = nil;
        return;
    }
    if (!SGRLegacyTabBarOn() && SGHidden(SGRKeyNavbarScrollSquish) && !SGRReduceMotion() && SGRTabBarIsTransitioning()) return;
    scrolled(self, before);
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    %orig;
    if (self == sg_page && !SGRLegacyTabBarOn() && SGEnabled(SGRKeyNavbarMinimize) && SGHidden(SGRKeyNavbarScrollSquish)) {
        releaseSquishIfIdle((UIScrollView *)self);
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    %orig;
    if (self == sg_page && !SGRLegacyTabBarOn() && SGEnabled(SGRKeyNavbarMinimize) && SGHidden(SGRKeyNavbarScrollSquish)) {
        releaseSquishIfIdle((UIScrollView *)self);
    }
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    sg_containerClass = NSClassFromString(@"_TtC23NavigationUI_TabBarImpl19TabBarContainerImpl");
    if (!sg_containerClass) return;
    %init;
    [NSNotificationCenter.defaultCenter addObserverForName:SGPlayerTransitionNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *note) {
        // The capsule bar (iOS < 26) stays as it is: Spotify's pictures of the bars are of the minimized row, and
        // growing the real bar back under them drew a full bar beneath the circles (two bars in the swipe that
        // opens the player from the minimized bar). On iOS 26 it stays minimized unless that is switched off or Reduce Motion is on.
        if (SGRUIKitTabBarOn()) return;
        if (SGRLegacyTabBarOn() || SGRTabBarKeepsMinimized()) {
            if (!SGRLegacyTabBarOn()) SGRSetTabBarScrollSquish(0, NO);
            return;
        }
        SGRSetTabBarMinimized(NO, NO);
    }];
}
