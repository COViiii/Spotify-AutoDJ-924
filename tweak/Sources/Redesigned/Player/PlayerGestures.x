// The redesigned player's hookup of the gestures (Shared/Gestures): the double tap goes on the player's artwork list.
//
// Tree (trees/now-playing.txt): the artwork sits in AccessibleCollectionView, a full screen list of
// the queue scrolled sideways, so the recognizer goes on that and the grid is the screen. Spotify's
// controls are sibling units rather than children of it, so a tap on a button never reaches it.
#import "Core/SGCore.h"
#import "Shared/Gestures/Gestures.h"
#import "Shared/Player/PlayerSettings.h"

// Block the native action at its dispatch point even if Spotify puts a
// larger tap target behind the artwork or re-enables its recognizer.
%hook _TtC35CreativeWorkCommons_CoverArtTiltKit16CoverArtTiltView
- (void)handleTap {
    Class coverCell = NSClassFromString(@"_TtC28NowPlaying_ContentLayersImpl16CoverArtCellImpl");
    for (UIView *view = ((UIView *)self).superview; view; view = view.superview) {
        if ([view isKindOfClass:coverCell]) return;
    }
    if (SGFlag(SGKeyGestures, NO) || SGHidden(SGKeyHideFullScreenCover)) return;
    %orig;
}
%end

// Spotify's screenshot-sharing service listens for the UIKit screenshot
// notification. Keep the system screenshot and other notifications intact.
%hook NSNotificationCenter
- (id)addObserverForName:(NSNotificationName)name object:(id)object
                  queue:(NSOperationQueue *)queue usingBlock:(void (^)(NSNotification *))block {
    if (![name isEqualToString:UIApplicationUserDidTakeScreenshotNotification]) return %orig;
    return %orig(name, object, queue, ^(__unused NSNotification *notification) {});
}
- (void)addObserver:(id)observer selector:(SEL)selector name:(NSNotificationName)name object:(id)object {
    if ([name isEqualToString:UIApplicationUserDidTakeScreenshotNotification]) return;
    %orig;
}
%end

%hook _TtC35NowPlaying_ContentLayerPlatformImpl24AccessibleCollectionView
- (void)layoutSubviews {
    %orig;
    SGGestureAttach((UIView *)self);
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    SGRequireClasses(@[
        @"_TtC35NowPlaying_ContentLayerPlatformImpl24AccessibleCollectionView",
        @"_TtC35CreativeWorkCommons_CoverArtTiltKit16CoverArtTiltView",
    ]);
}
