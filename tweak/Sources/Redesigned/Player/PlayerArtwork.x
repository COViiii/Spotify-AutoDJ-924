// Player redesign: the cover sits on the field with continuous corners and a soft shadow, and shrinks
// back while playback is paused, the way the Music app's does. Spotify's lyric preview under it, and the cover's size
// beside it, are Spotify's unless Music appearance is selected, which gives that space back to the cover.
//
// Tree (trees/clean/player/01.txt:36-43): CoverArtCellImpl > ... > CoverArtTiltView 354x354 > an
// ElementView the same size > ImageViewProxy > Encore.ImageView (clips) > UIImageView, with
// Lyrics_NPVContainerKit.LyricsContainerView under the tilt view. The ElementView is what gets the
// corners and the scale: the tilt view's own transform is left to the tilt Spotify gives it when the
// cover is inspected. The image clips, so the shadow is a plate of the Kit's behind it.
//
// A paused cover keeps its shrink while the player opens and closes: the morph flies the bar's cover to
// the frame the cover is drawn at, transform included (SGRPlayerCoverFrameIn), so it lands at the size it
// stays at. Holding it at full size through the transition made it land large and spring down after, or
// grow before a close.
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Shared/Haptics/Haptics.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/SpeedPitch.h"
#import "Shared/AutoMix/StreamingAutoDJ.h"
#import "Player.h"

static const CGFloat kPausedScale = 0.73;
// The bar's 40pt cover lives in a tilt view of its own; the player's is 354.
static const CGFloat kCoverMinWidth = 200;

static char kPlateKey, kTapShieldKey;
static NSHashTable<UIView *> *sg_tilts;
static BOOL musicArtwork(void);
static BOOL fillMusicArtworkRoom(UIView *tilt, CGRect *targetInSuperview);
// The cover of each tilt view once found. A frame Spotify sets on a scaled view becomes its scaled
// size, leaving bounds that no longer match the tilt view's, so the cover is not looked for by size again.
static NSMapTable<UIView *, UIView *> *sg_covers;
// AutoDJ may keep the outgoing cover visible after Spotify starts replacing its image.
static NSMutableDictionary<NSString *, UIImage *> *sg_artworkByURI;
static char kAutoDJHoldOverlayKey;
static char kVerifiedArtworkOverlayKey;
static NSString *sg_guardedIncomingArtworkURI;

// The field and the cover must show one picture identity. Until Spotify's recycled cell catches up,
// put the bridge's metadata-verified image over it; a cell bitmap is never used to establish identity.
static void updateVerifiedArtwork(UIImageView *imageView) {
    if (!imageView) return;
    UIImageView *overlay = objc_getAssociatedObject(imageView, &kVerifiedArtworkOverlayKey);
    NSString *uri = SGURIString(SGPlayerState().track.URI);
    NSString *heldURI = SGAutoDJPlayerHeldOutgoingURI();
    UIImage *image = heldURI.length ? sg_artworkByURI[heldURI] : SGRVerifiedArtworkForTrack(uri);
    if (image) {
        if (!overlay) {
            overlay = [[UIImageView alloc] initWithFrame:imageView.bounds];
            overlay.contentMode = imageView.contentMode;
            overlay.clipsToBounds = YES;
            overlay.userInteractionEnabled = NO;
            overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            objc_setAssociatedObject(imageView, &kVerifiedArtworkOverlayKey, overlay, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (overlay.superview == imageView && overlay.image && overlay.image != image && !SGRReduceMotion()) {
            [UIView transitionWithView:overlay duration:SGRCrossfade
                options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionBeginFromCurrentState
                animations:^{ overlay.image = image; } completion:nil];
        } else {
            overlay.image = image;
        }
        overlay.alpha = 1;
        if (overlay.superview != imageView) [imageView addSubview:overlay];
        else [imageView bringSubviewToFront:overlay];
    } else if (overlay.superview == imageView) {
        [overlay removeFromSuperview];
    }
}

#if SG_DRIVER
static UIImage *displayedArtwork(UIImageView *imageView) {
    UIImageView *overlay = objc_getAssociatedObject(imageView, &kAutoDJHoldOverlayKey);
    if (overlay && overlay.superview == imageView && overlay.alpha > 0) return overlay.image;
    UIImageView *verified = objc_getAssociatedObject(imageView, &kVerifiedArtworkOverlayKey);
    return verified && verified.superview == imageView ? verified.image : imageView.image;
}

#endif

static void updateAutoDJHeldArtwork(UIImageView *imageView) {
    if (!imageView) return;
    UIImageView *overlay = objc_getAssociatedObject(imageView, &kAutoDJHoldOverlayKey);
    NSString *heldURI = SGAutoDJPlayerHeldOutgoingURI();
    UIImage *held = heldURI.length ? sg_artworkByURI[heldURI] : nil;
    if (held && held != imageView.image) {
        if (!overlay) {
            overlay = [[UIImageView alloc] initWithFrame:imageView.bounds];
            overlay.contentMode = imageView.contentMode;
            overlay.clipsToBounds = YES;
            overlay.userInteractionEnabled = NO;
            overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            objc_setAssociatedObject(imageView, &kAutoDJHoldOverlayKey, overlay, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        [overlay.layer removeAllAnimations];
        overlay.image = held;
        overlay.alpha = 1;
        if (overlay.superview != imageView) [imageView addSubview:overlay];
        else [imageView bringSubviewToFront:overlay];
        return;
    }
    if (overlay.superview != imageView || overlay.alpha == 0) return;
    if (SGRReduceMotion()) [overlay removeFromSuperview];
    else [UIView animateWithDuration:SGRCrossfade delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut animations:^{
        overlay.alpha = 0;
    } completion:^(BOOL finished) {
        if (finished && overlay.alpha == 0) [overlay removeFromSuperview];
    }];
}

static void cacheArtwork(NSString *uri, UIImage *image, BOOL replace) {
    if (!uri.length || !image || !sg_artworkByURI) return;
    if (!replace && sg_artworkByURI[uri]) return;
    sg_artworkByURI[uri] = image;
    if (sg_artworkByURI.count <= 3) return;
    NSString *heldURI = SGAutoDJPlayerHeldOutgoingURI();
    for (NSString *key in sg_artworkByURI.allKeys) {
        if ([key isEqualToString:uri] || [key isEqualToString:heldURI]) continue;
        [sg_artworkByURI removeObjectForKey:key];
        break;
    }
}

static CGFloat currentScale(void) {
    SPTPlayerState *state = SGPlayerState();
    if (!state.isPaused) return 1;
    return SGRReduceMotion() ? 1 : kPausedScale;
}

// The child of the tilt view the size of the cover.
static UIView *coverIn(UIView *tilt) {
    UIView *cover = [sg_covers objectForKey:tilt];
    if (cover.superview == tilt) return cover;
    for (UIView *sub in tilt.subviews) {
        if (![sub isKindOfClass:SGRShadowPlate.class] && CGSizeEqualToSize(sub.bounds.size, tilt.bounds.size)) {
            [sg_covers setObject:sub forKey:tilt];
            return sub;
        }
    }
    return nil;
}

static BOOL inCoverCell(UIView *tilt) {
    static Class cell;
    if (!cell) cell = NSClassFromString(@"_TtC28NowPlaying_ContentLayersImpl16CoverArtCellImpl");
    for (UIView *v = tilt.superview; v; v = v.superview) {
        if ([v isKindOfClass:cell]) return YES;
    }
    return NO;
}

static void scaleCover(UIView *tilt, CGFloat scale, CGRect targetInSuperview) {
    UIView *cover = coverIn(tilt);
    if (!cover) return;
    SGRShadowPlate *plate = SGRShadowPlateIn(tilt, &kPlateKey);
    CGAffineTransform transform;
    if (!CGRectIsNull(targetInSuperview) && tilt.superview
        && isfinite(targetInSuperview.origin.x) && isfinite(targetInSuperview.origin.y)
        && isfinite(targetInSuperview.size.width) && isfinite(targetInSuperview.size.height)
        && targetInSuperview.size.width > 0 && targetInSuperview.size.height > 0
        && cover.bounds.size.width > 0 && cover.bounds.size.height > 0) {
        CGRect target = [tilt convertRect:targetInSuperview fromView:tilt.superview];
        CGFloat sx = target.size.width / cover.bounds.size.width * scale;
        CGFloat sy = target.size.height / cover.bounds.size.height * scale;
        CGPoint targetCenter = CGPointMake(CGRectGetMidX(target), CGRectGetMidY(target));
        CGFloat tx = targetCenter.x - cover.center.x, ty = targetCenter.y - cover.center.y;
        if (isfinite(sx) && isfinite(sy) && isfinite(tx) && isfinite(ty) && sx > 0 && sy > 0)
            transform = CGAffineTransformMake(sx, 0, 0, sy, tx, ty);
        else
            transform = CGAffineTransformMakeScale(scale, scale);
    } else {
        transform = CGAffineTransformMakeScale(scale, scale);
    }
    if (!CGAffineTransformEqualToTransform(cover.transform, transform)) cover.transform = transform;
    if (!CGAffineTransformEqualToTransform(plate.transform, transform)) plate.transform = transform;
}

#pragma mark - where the cover is

// The tilt view of the cover on screen: the queue is a cover per cell and the cells out of view are
// kept hidden (player/02.txt:521), so the one showing is the one in a window with nothing hidden over it. On the first
// open the cells off to the side are not hidden yet, so it must also sit across the screen, not a page off it.
static UIView *showingTilt(void) {
    for (UIView *tilt in sg_tilts) {
        UIWindow *window = tilt.window;
        if (!window) continue;
        if (!SGShownUnder(tilt, nil)) continue;
        CGFloat middle = CGRectGetMidX([tilt convertRect:tilt.bounds toView:nil]);
        if (middle >= 0 && middle <= CGRectGetWidth(window.bounds)) return tilt;
    }
    return nil;
}

static UIImageView *coverImageView(UIView *cover) {
    static char coverImageKey;
    return (UIImageView *)SGFindRemembered(cover, &coverImageKey, ^BOOL(UIView *view) {
        return [view isKindOfClass:UIImageView.class] && ((UIImageView *)view).image != nil;
    });
}

static void updateShowingVerifiedArtwork(void) {
    UIView *visible = showingTilt();
    for (UIView *tilt in sg_tilts.allObjects) {
        UIImageView *imageView = coverImageView(coverIn(tilt));
        if (!imageView) continue;
        if (tilt == visible) {
            updateVerifiedArtwork(imageView);
        } else {
            UIImageView *overlay = objc_getAssociatedObject(imageView, &kVerifiedArtworkOverlayKey);
            if (overlay.superview == imageView) [overlay removeFromSuperview];
        }
    }
}

// Anchor the outgoing picture outside the recycled cells. Native scrolling and
// early preload of B can then proceed underneath one stationary copy of A.
static UIImageView *sg_stationaryCover;
#if SG_DRIVER
static __weak UIImageView *sg_fadingOutgoingCover;
#endif
static NSString *sg_stationaryURI;
static __weak UIView *sg_hiddenCover, *sg_hiddenPlate;
static __weak UIView *sg_identityGuardHiddenCover, *sg_identityGuardHiddenPlate;
static NSString *sg_lastStableCoverURI;
static UIImage *sg_lastStableCoverImage;
static __weak UIView *sg_lastStableCoverHost;
static CGRect sg_lastStableCoverFrame;
static __weak UIView *sg_hiddenCoverList;
static CALayer *sg_coverListMask, *sg_previousCoverListMask;
static void revealCoverList(void) {
    if (sg_hiddenCoverList.layer.mask == sg_coverListMask)
        sg_hiddenCoverList.layer.mask = sg_previousCoverListMask;
    sg_hiddenCoverList = nil;
    sg_previousCoverListMask = nil;
}
static void hideUnverifiedGuardCover(UIView *cover) {
    if (!cover || cover == sg_hiddenCover) return;
    if (sg_identityGuardHiddenCover && sg_identityGuardHiddenCover != cover)
        sg_identityGuardHiddenCover.alpha = SGRReduceMotion() && SGPlayerState().isPaused ? 0.75 : 1;
    sg_identityGuardHiddenCover = cover;
    sg_identityGuardHiddenPlate = SGRShadowPlateIn(cover.superview, &kPlateKey);
    cover.alpha = 0;
    sg_identityGuardHiddenPlate.alpha = 0;
}
static void revealUnverifiedGuardCover(void) {
    if (sg_identityGuardHiddenCover && sg_identityGuardHiddenCover != sg_hiddenCover)
        sg_identityGuardHiddenCover.alpha = SGRReduceMotion() && SGPlayerState().isPaused ? 0.75 : 1;
    if (sg_identityGuardHiddenPlate) sg_identityGuardHiddenPlate.alpha = 1;
    sg_identityGuardHiddenCover = sg_identityGuardHiddenPlate = nil;
}
static void updateStationaryCover(void) {
    NSString *held = SGAutoDJPlayerHeldOutgoingURI();
    // Anchor A before Spotify starts painting its upcoming B artwork into the
    // outgoing cell. The read-only bridge requires the exact accepted pair in
    // its final cue window; after promotion, HeldOutgoingURI owns the handoff.
    NSString *lateCue = SGAutoDJPlayerLateCueOutgoingURI();
    NSString *guardURI = held.length ? held : lateCue;
    NSString *currentURI = SGURIString(SGPlayerState().track.URI);
    if (held.length && currentURI.length && ![held isEqualToString:currentURI]) {
        sg_guardedIncomingArtworkURI = currentURI;
    } else if (![sg_guardedIncomingArtworkURI isEqualToString:currentURI]) {
        sg_guardedIncomingArtworkURI = nil;
    }
    UIView *tilt = showingTilt(), *cover = coverIn(tilt);
    UIView *list = SGRPlayerCoverList(), *host = list.superview;
    // The moving clip is the outgoing artwork during an AutoDJ handoff. A stationary
    // album-cover snapshot here would obscure it before the synchronized transition.
    if (!host.window || SGRPlayerLyricsOpen() || SGRPlayerMotionShowing()) {
        revealUnverifiedGuardCover();
        revealCoverList();
        [sg_stationaryCover removeFromSuperview];
        sg_stationaryCover = nil; sg_stationaryURI = nil;
        return;
    }
    if (guardURI.length) {
        if ([sg_stationaryURI isEqualToString:guardURI] && sg_stationaryCover.superview == host) {
            revealUnverifiedGuardCover();
            return;
        }
        UIImage *image = [sg_lastStableCoverURI isEqualToString:guardURI] ? sg_lastStableCoverImage : nil;
        if (!image) image = sg_artworkByURI[guardURI];
        if ((!image || sg_lastStableCoverHost.window != host.window) &&
            [SGURIString(SGPlayerState().track.URI) isEqualToString:guardURI] && cover.window) {
            if (!image) image = SGRVerifiedArtworkForTrack(guardURI);
            sg_lastStableCoverHost = host;
            sg_lastStableCoverFrame = [cover convertRect:cover.bounds toView:host];
        }
        if (!image || !host.window) {
            if (sg_stationaryCover) {
                [sg_stationaryCover removeFromSuperview];
                sg_stationaryCover = nil;
                sg_stationaryURI = nil;
                revealCoverList();
            }
            hideUnverifiedGuardCover(cover);
            return;
        }
        [sg_stationaryCover removeFromSuperview];
        CGRect bounds = sg_lastStableCoverHost.window == host.window
            ? [sg_lastStableCoverHost convertRect:sg_lastStableCoverFrame toView:host]
            : [cover convertRect:cover.bounds toView:host];
        sg_stationaryCover = [[UIImageView alloc] initWithFrame:bounds];
        sg_stationaryCover.clipsToBounds = YES;
        sg_stationaryCover.layer.cornerRadius = SGRRadiusArtwork;
        sg_stationaryCover.layer.cornerCurve = kCACornerCurveContinuous;
        sg_stationaryCover.contentMode = UIViewContentModeScaleAspectFill;
        sg_stationaryCover.image = image;
        sg_stationaryURI = [guardURI copy];
        [host insertSubview:sg_stationaryCover aboveSubview:list];
        revealCoverList();
        sg_hiddenCoverList = list;
        sg_previousCoverListMask = list.layer.mask;
        sg_coverListMask = [CALayer layer];
        list.layer.mask = sg_coverListMask;
        revealUnverifiedGuardCover();
    } else {
        // Release A in the same transaction as the title and field, including
        // when the incoming cell still contains an old or empty bitmap.
        if (sg_guardedIncomingArtworkURI && !SGRVerifiedArtworkForTrack(currentURI)) {
            hideUnverifiedGuardCover(cover);
        } else {
            sg_guardedIncomingArtworkURI = nil;
            revealUnverifiedGuardCover();
        }
        if (!sg_stationaryCover) return;
        revealCoverList();
        UIImageView *outgoing = sg_stationaryCover;
#if SG_DRIVER
        sg_fadingOutgoingCover = outgoing;
#endif
        sg_stationaryCover = nil; sg_stationaryURI = nil;
        [UIView animateWithDuration:SGRReduceMotion() ? 0 : SGRCrossfade delay:0
            options:UIViewAnimationOptionCurveEaseInOut animations:^{ outgoing.alpha = 0; }
            completion:^(__unused BOOL finished) { [outgoing removeFromSuperview]; }];
    }
}

void SGRPlayerArtworkMotionChanged(void) {
    // Motion state is main-thread-owned. Update synchronously so the AutoDJ
    // snapshot's cover-list mask is removed before PlayerMotion installs its mask.
    if (NSThread.isMainThread) updateStationaryCover();
    else dispatch_async(dispatch_get_main_queue(), ^{ updateStationaryCover(); });
}

static void observeCoverImage(UIView *tilt, UIView *cover) {
    static char observedKey;
    UIImageView *imageView = coverImageView(cover);
    if (!imageView || objc_getAssociatedObject(imageView, &observedKey)) return;
    objc_setAssociatedObject(imageView, &observedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIView *weakTilt = tilt;
    __block NSString *imageTrack = [SGURIString(SGPlayerState().track.URI) copy];
    __block UIImage *lastImage = imageView.image;
    SGRObserveImage(imageView, ^(UIImageView *updated) {
        UIImage *image = updated.image;
        if (!image || image == lastImage) return;
        NSString *uri = SGURIString(SGPlayerState().track.URI);
        BOOL changed = uri.length && imageTrack.length && ![uri isEqualToString:imageTrack];
        lastImage = image;
        if (uri.length) imageTrack = [uri copy];
        UIView *owningTilt = weakTilt;
        if (owningTilt && showingTilt() == owningTilt) {
            updateAutoDJHeldArtwork(updated);
            updateVerifiedArtwork(updated);
            updateStationaryCover();
        }
        if (!changed || SGAutoDJPlayerHeldOutgoingURI().length || !owningTilt || !updated.window ||
            showingTilt() != owningTilt || SGRReduceMotion()) return;
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @(updated.layer.opacity * 0.58);
        fade.toValue = @(updated.layer.opacity);
        fade.duration = 0.30;
        fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [updated.layer addAnimation:fade forKey:@"covi-cover-fade"];
    });
}

#if SG_DRIVER
NSDictionary *SGRPlayerMixCoverDiagnostics(void) {
    UIView *cover = coverIn(showingTilt());
    if (!cover.window) return @{@"coverVisible":@NO};
    UIImageView *imageView = coverImageView(cover);
    static __weak UIImage *previousImage;
    static NSUInteger imageRevision;
    UIImage *image = sg_stationaryCover.superview ? sg_stationaryCover.image : displayedArtwork(imageView);
    if (image && image != previousImage) {
        previousImage = image;
        ++imageRevision;
    }
    UIImageView *overlay = objc_getAssociatedObject(imageView, &kAutoDJHoldOverlayKey);
    BOOL coverFade = (sg_fadingOutgoingCover.window && sg_fadingOutgoingCover.layer.animationKeys.count > 0) ||
        [imageView.layer animationForKey:@"covi-cover-fade"] != nil ||
        (overlay.superview == imageView && overlay.alpha == 0 && overlay.layer.animationKeys.count != 0);
    return @{@"coverVisible":@YES, @"coverRevision":@(image ? imageRevision : 0),
        @"coverIdentity":(image ? [NSString stringWithFormat:@"%p", (__bridge void *)image] : @""),
        @"coverHeld":@(sg_stationaryCover.superview != nil || (overlay.superview == imageView && overlay.alpha > 0)), @"coverFade":@(coverFade)};
}
#endif

UIView *SGRPlayerCoverList(void) {
    for (UIView *v = showingTilt(); v; v = v.superview) {
        if ([v isKindOfClass:UICollectionView.class]) return v;
    }
    return nil;
}

CGRect SGRPlayerCoverFrameIn(UIView *host) {
    UIView *tilt = showingTilt();
    UIView *cover = coverIn(tilt);
    // The cover's own transform is the paused shrink, which is what the eye sees it at.
    return cover && host ? [host convertRect:cover.bounds fromView:cover] : CGRectNull;
}

CGFloat SGRPlayerCoverScale(void) {
    return currentScale();
}

CGRect SGRPlayerArtworkAreaIn(UIView *host) {
    UIView *tilt = showingTilt();
    if (!tilt || !host) return CGRectNull;
    // The band is the first view over the cover as wide as the player: the cover sits inset inside it
    // (01.txt:33-36, CoverArtCellImpl > UIView {0, 110, 402, 466.67} > UIView {24, 8, ...} > the tilt view).
    for (UIView *v = tilt.superview; v; v = v.superview) {
        if (v == host) break;
        if (v.bounds.size.width >= host.bounds.size.width - 1) return [host convertRect:v.bounds fromView:v];
    }
    return CGRectNull;
}

// The cover hidden for a stand-in, so the same one comes back if the list moved on meanwhile.
// Asked for while no cover was laid out yet (the first open): the cover is hidden in the layout pass that makes it,
// so its first frame on screen is already hidden.
static BOOL sg_coverKeptHidden;

void SGRPlayerSetCoverHidden(BOOL hidden) {
    sg_hiddenCover.alpha = SGRReduceMotion() && SGPlayerState().isPaused ? 0.75 : 1;
    sg_hiddenPlate.alpha = 1;
    sg_hiddenCover = sg_hiddenPlate = nil;
    sg_coverKeptHidden = hidden;
    if (!hidden) return;
    UIView *tilt = showingTilt();
    UIView *cover = coverIn(tilt);
    if (!cover) return;
    UIView *plate = SGRShadowPlateIn(tilt, &kPlateKey);
    cover.alpha = 0;
    plate.alpha = 0;
    sg_hiddenCover = cover;
    sg_hiddenPlate = plate;
}

#pragma mark - the paused shrink

static void scaleEveryCover(BOOL animated) {
    CGFloat scale = currentScale();
    NSArray<UIView *> *tilts = sg_tilts.allObjects;
    void (^apply)(void) = ^{
        for (UIView *tilt in tilts) {
            CGRect target = CGRectNull;
            BOOL referenceArtwork = SGRPlayerReferenceArtwork(tilt, &target, NO);
            if (!referenceArtwork && musicArtwork()) referenceArtwork = fillMusicArtworkRoom(tilt, &target);
            scaleCover(tilt, scale, referenceArtwork ? target : CGRectNull);
            UIView *cover = coverIn(tilt);
            if (cover != sg_hiddenCover) cover.alpha = SGRReduceMotion() && SGPlayerState().isPaused ? 0.75 : 1;
        }
    };
    if (animated) SGRAnimate(SGRReduceMotion() ? SGRMotionRespond : SGRMotionLayout, apply, nil);
    else apply();
}

#pragma mark - hold to play faster

// Holding either side of the cover plays at kHoldSpeed until the finger lifts, and the speed set before
// comes back. The middle third is left alone, and a hold that starts to move is a swipe to the next track.
// It is a speed like the menu's, so with Pitch follows speed on (until switched off) it also plays an
// octave higher, the way a record does. The native look's copy is in Native/Player/PlayerGestures.x.
static const double kHoldSpeed = 2;
static char kHoldKey, kBadgeGlassKey;

@interface SGRCoverHold : UILongPressGestureRecognizer
@end

@implementation SGRCoverHold {
    double _before;
    UIView *_badge;
    UILabel *_badgeLabel;
    BOOL _badgeShown;
}

- (void)sgr_held {
    UIView *cover = self.view;
    if (self.state == UIGestureRecognizerStateBegan) {
        CGFloat x = [self locationInView:cover].x, third = cover.bounds.size.width / 3;
        if ((x > third && x < 2 * third) || !SGPlayerSpeedAllowed()) {
            self.enabled = NO;
            self.enabled = YES;   // cancels this hold
            return;
        }
        _before = SGPlayerSpeed();
        SGSetPlayerSpeed(kHoldSpeed);
        SGPlayFeedback(SGFeedbackGrab);
        [self showBadge:YES on:cover];
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, @"Playing at 2 times speed");
    } else if (self.state == UIGestureRecognizerStateEnded || self.state == UIGestureRecognizerStateCancelled
               || self.state == UIGestureRecognizerStateFailed) {
        if (_before > 0) SGSetPlayerSpeed(_before);
        _before = 0;
        [self showBadge:NO on:cover];
    }
}

// "2×" and a forward glyph on the Kit's glass capsule at the top of the cover while it is held. What fades
// is the glass's effect (SGRShowGlass), never an alpha over it; the capsule grows in from 0.9 with the Kit's
// press spring and goes with its exit, quicker than it came: the finger is already off the cover.
- (void)showBadge:(BOOL)shown on:(UIView *)cover {
    if (shown && !_badge) {
        _badgeLabel = [UILabel new];
        UIFont *font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        NSTextAttachment *arrows = [NSTextAttachment textAttachmentWithImage:[[UIImage systemImageNamed:@"forward.fill"
            withConfiguration:[UIImageSymbolConfiguration configurationWithFont:font]] imageWithTintColor:UIColor.whiteColor
            renderingMode:UIImageRenderingModeAlwaysOriginal]];
        NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:@"2×  "
            attributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.whiteColor}];
        [text appendAttributedString:[NSAttributedString attributedStringWithAttachment:arrows]];
        _badgeLabel.attributedText = text;
        _badgeLabel.textAlignment = NSTextAlignmentCenter;
        _badge = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 92, 34)];
        _badge.userInteractionEnabled = NO;
        _badgeLabel.frame = _badge.bounds;
        _badgeLabel.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [_badge addSubview:_badgeLabel];
    }
    if (!_badge) return;
    _badgeShown = shown;
    UIView *badge = _badge, *label = _badgeLabel;
    // Made again by the Kit if Reduce Transparency changed: then it is a solid fill, which fades by alpha.
    UIView *shape = SGRGlassCapsuleInside(badge, &kBadgeGlassKey, badge.bounds.size, NO);
    void (^state)(BOOL) = ^(BOOL on) {
        SGRShowGlass(shape, on);
        label.alpha = on ? 1 : 0;
    };
    if (shown) {
        if (badge.superview != cover) {
            badge.center = CGPointMake(CGRectGetMidX(cover.bounds), 30);
            state(NO);
            badge.transform = SGRReduceMotion() ? CGAffineTransformIdentity : CGAffineTransformMakeScale(0.9, 0.9);
            [cover addSubview:badge];
        }
        // A fade alone under Reduce Motion, where the Kit's spring would be no animation at all.
        SGRAnimate(SGRReduceMotion() ? SGRMotionFade : SGRMotionPress, ^{
            state(YES);
            badge.transform = CGAffineTransformIdentity;
        }, nil);
    } else {
        SGRAnimate(SGRMotionExit, ^{ state(NO); }, ^(BOOL finished) {
            if (finished && !self->_badgeShown) [badge removeFromSuperview];
        });
    }
}

@end

static void watchHold(UIView *tilt) {
    if (objc_getAssociatedObject(tilt, &kHoldKey)) return;
    SGRCoverHold *hold = [[SGRCoverHold alloc] initWithTarget:nil action:nil];
    [hold addTarget:hold action:@selector(sgr_held)];
    hold.minimumPressDuration = 0.35;
    [tilt addGestureRecognizer:hold];
    objc_setAssociatedObject(tilt, &kHoldKey, hold, OBJC_ASSOCIATION_ASSIGN);
}

// Music uses its full-screen lyrics view rather than an inline preview under the cover.
// Keep a separate redesigned implementation, using the already observed native preview class.
static BOOL musicArtwork(void) { return SGHidden(@"spotifyglass.redesign.musicAppearance"); }

%hook _TtC22Lyrics_NPVContainerKit19LyricsContainerView
- (void)setHidden:(BOOL)hidden {
    %orig(SGEnabled(SGHideLyricsInline) ? YES : hidden);
}
- (void)didMoveToWindow {
    %orig;
    if (SGEnabled(SGHideLyricsInline)) ((UIView *)self).hidden = YES;
}
- (CGSize)intrinsicContentSize {
    return SGEnabled(SGHideLyricsInline) ? CGSizeZero : %orig;
}
- (CGSize)sizeThatFits:(CGSize)size {
    return SGEnabled(SGHideLyricsInline) ? CGSizeZero : %orig;
}
- (void)setFrame:(CGRect)frame {
    if (SGEnabled(SGHideLyricsInline)) frame.size = CGSizeZero;
    %orig(frame);
}
%end

static BOOL hidesLyricsInPlayer(UIView *view) {
    if (!SGEnabled(SGHideLyricsInline)) return NO;
    for (UIView *ancestor = view.superview; ancestor; ancestor = ancestor.superview) {
        if (SGClassNamed(ancestor.class, @"SPTNowPlayingView") ||
            SGClassNamed(ancestor.class, @"CoverArtCellImpl")) return YES;
    }
    return NO;
}

%hook _TtC25Lyrics_NPVElementsKitImpl24LyricsElementWrapperView
- (void)setHidden:(BOOL)hidden {
    %orig(hidden || hidesLyricsInPlayer((UIView *)self));
}
- (void)didMoveToSuperview {
    %orig;
    UIView *view = (UIView *)self;
    if (hidesLyricsInPlayer(view)) view.hidden = YES;
}
- (void)layoutSubviews {
    %orig;
    UIView *view = (UIView *)self;
    if (!view.hidden && hidesLyricsInPlayer(view)) view.hidden = YES;
}
%end

static BOOL fillMusicArtworkRoom(UIView *tilt, CGRect *targetInSuperview) {
    if (!tilt.superview) return NO;
    CGRect room = tilt.superview.bounds;
    CGFloat side = MIN(room.size.width, room.size.height);
    if (side < kCoverMinWidth) return NO;
    if (targetInSuperview) *targetInSuperview = CGRectMake(CGRectGetMidX(room) - side / 2, CGRectGetMidY(room) - side / 2, side, side);
    return YES;
}

%hook _TtC35CreativeWorkCommons_CoverArtTiltKit16CoverArtTiltView
- (void)layoutSubviews {
    UIView *tilt = (UIView *)self;
    BOOL player = inCoverCell(tilt);
    %orig;
    CGRect targetArtworkRect = CGRectNull;
    BOOL referenceArtwork = player && SGRPlayerReferenceArtwork(tilt, &targetArtworkRect, NO);
    if (player && !referenceArtwork && musicArtwork()) referenceArtwork = fillMusicArtworkRoom(tilt, &targetArtworkRect);
    // The width first: the bar's and the pages' small tilt views skip the walk up to the cell.
    if (tilt.bounds.size.width < kCoverMinWidth || !inCoverCell(tilt)) return;
    UIView *cover = coverIn(tilt);
    if (!cover) return;
    [sg_tilts addObject:tilt];
    observeCoverImage(tilt, cover);
    // Kept hidden, it is whichever cover is showing: the first open can lay out a second cell in its place. Not animated,
    // though this pass may run inside Spotify's transition.
    if (sg_coverKeptHidden && cover != sg_hiddenCover && showingTilt() == tilt) {
        [UIView performWithoutAnimation:^{ SGRPlayerSetCoverHidden(YES); }];
    }
    watchHold(tilt);
    // Consume artwork taps without disabling the surrounding pan/swipe recognizers.
    // The original image/button never receives a touch-up, and native tap recognizers
    // on the cover branch cannot open the fullscreen inspector.
    UIControl *shield = objc_getAssociatedObject(cover, &kTapShieldKey);
    if (!shield) {
        shield = [UIControl new];
        shield.backgroundColor = UIColor.clearColor;
        shield.accessibilityIdentifier = @"vitrine.player.artwork-tap-shield";
        shield.isAccessibilityElement = NO;
        shield.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        objc_setAssociatedObject(cover, &kTapShieldKey, shield, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    cover.userInteractionEnabled = YES;
    if (shield.superview != cover) [cover addSubview:shield];
    else if (cover.subviews.lastObject != shield) [cover bringSubviewToFront:shield];
    if (!CGRectEqualToRect(shield.frame, cover.bounds)) shield.frame = cover.bounds;
    for (UIView *branch = cover; branch; branch = branch.superview) {
        for (UIGestureRecognizer *gesture in branch.gestureRecognizers)
            if ([gesture isKindOfClass:UITapGestureRecognizer.class]) gesture.enabled = NO;
        if ([NSStringFromClass(branch.class) containsString:@"CoverArtCellImpl"]) break;
    }
    SGRPlayerMotionCoverLaidOut();
    // The cover normally fills its native tilt bounds. Reference layouts keep native bounds and place it with a transform.
    if (!referenceArtwork) {
        CGRect bounds = tilt.bounds;
        CGPoint middle = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
        if (!CGSizeEqualToSize(cover.bounds.size, bounds.size)) cover.bounds = (CGRect){cover.bounds.origin, bounds.size};
        if (!CGPointEqualToPoint(cover.center, middle)) cover.center = middle;
    }
    // Resize the image proxy only. Reassigning bounds/center to every
    // mismatched child can keep invalidating layout on the incoming cover.
    static Class proxyClass;
    if (!proxyClass) proxyClass = NSClassFromString(@"_TtC22NowPlaying_ElementsKitP33_1D6A1393FEB35D7207F503DA17E7748E14ImageViewProxy");
    for (UIView *image in cover.subviews) {
        if ([image isKindOfClass:proxyClass] && !CGRectEqualToRect(image.frame, cover.bounds)) image.frame = cover.bounds;
    }

    cover.layer.cornerRadius = SGRRadiusArtwork;
    cover.layer.cornerCurve = kCACornerCurveContinuous;
    cover.clipsToBounds = YES;
    SGRShadowPlate *plate = SGRShadowPlateIn(tilt, &kPlateKey);
    if (!CGRectEqualToRect(plate.bounds, cover.bounds)) plate.bounds = cover.bounds;
    if (!CGPointEqualToPoint(plate.center, cover.center)) plate.center = cover.center;
    // The same value an animation in flight is heading to, so a layout pass never cuts one short.
    scaleCover(tilt, currentScale(), referenceArtwork ? targetArtworkRect : CGRectNull);
    if (player && tilt == showingTilt() && !SGAutoDJPlayerHeldOutgoingURI().length &&
        !SGRPlayerIsTransitioning() && !SGRPlayerMotionShowing() && !SGRPlayerLyricsOpen()) {
        UIView *host = SGRPlayerCoverList().superview;
        NSString *uri = SGURIString(SGPlayerState().track.URI);
        UIImage *image = uri.length ? SGRVerifiedArtworkForTrack(uri) : nil;
        if (host.window && image && uri.length && !sg_stationaryCover) {
            if (![sg_lastStableCoverURI isEqualToString:uri] || SGAutoDJPlayerMixPresentationState() == 0) {
                sg_lastStableCoverImage = image;
                sg_lastStableCoverURI = [uri copy];
            }
            sg_lastStableCoverHost = host;
            sg_lastStableCoverFrame = [cover convertRect:cover.bounds toView:host];
            cacheArtwork(uri, image, NO);
        }
    }
    if (sg_stationaryCover && !SGAutoDJPlayerHeldOutgoingURI().length)
        dispatch_async(dispatch_get_main_queue(), ^{ updateStationaryCover(); });

    static dispatch_once_t once;
    dispatch_once(&once, ^{ SGLog(@"redesign player: cover %@ rounded %.0f with a shadow plate, scale %.2f", NSStringFromClass(cover.class), SGRRadiusArtwork, currentScale()); });
}
%end

// The cover's image (ImageViewProxy > Encore.ImageView) keeps the size Spotify gave it for a cell with the preview,
// 317 in a 345 box on a track with lyrics, at the box's top left: the image sat off center with a blank band right
// and under it (issue #21). In the player's cover it fills the box the cover now is, whatever size it is given.
// Auto Layout places it through its bounds and center, a frame set by hand through its frame.
static UIView *coverOfImage(UIView *image) {
    UIView *box = image.superview;
    return box && coverIn(box.superview) == box ? box : nil;
}

%hook _TtC22NowPlaying_ElementsKitP33_1D6A1393FEB35D7207F503DA17E7748E14ImageViewProxy
- (void)setFrame:(CGRect)frame {
    UIView *box = coverOfImage((UIView *)self);
    %orig(box ? box.bounds : frame);
}
- (void)setBounds:(CGRect)bounds {
    UIView *box = coverOfImage((UIView *)self);
    %orig(box ? (CGRect){bounds.origin, box.bounds.size} : bounds);
}
- (void)setCenter:(CGPoint)center {
    UIView *box = coverOfImage((UIView *)self);
    %orig(box ? CGPointMake(CGRectGetMidX(box.bounds), CGRectGetMidY(box.bounds)) : center);
}
// What it holds keeps its own 317 unless it is laid out to this view's size again: the Encore image view here,
// and the image and placeholder in that (below).
- (void)layoutSubviews {
    %orig;
    UIView *proxy = (UIView *)self;
    if (!coverOfImage(proxy)) return;
    for (UIView *image in proxy.subviews) {
        if (!CGRectEqualToRect(image.frame, proxy.bounds)) image.frame = proxy.bounds;
    }
}
%end

%hook _TtCE15Encore_MediaKitO16EncoreFoundation6Encore9ImageView
- (void)layoutSubviews {
    %orig;
    UIView *view = (UIView *)self;
    static Class proxyClass;
    if (!proxyClass) proxyClass = NSClassFromString(@"_TtC22NowPlaying_ElementsKitP33_1D6A1393FEB35D7207F503DA17E7748E14ImageViewProxy");
    if (![view.superview isKindOfClass:proxyClass] || !coverOfImage(view.superview)) return;
    for (UIView *part in view.subviews) {
        if (!CGRectEqualToRect(part.frame, view.bounds)) part.frame = view.bounds;
    }
}
%end


@interface SGRPlayerArtworkWatcher : NSObject <SGPlayerStateObserver>
@end

@implementation SGRPlayerArtworkWatcher {
    NSInteger _paused;
    NSString *_trackURI;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _paused = -1;
    return self;
}

- (void)playerStateDidChange:(SPTPlayerState *)state {
    NSInteger paused = state.isPaused ? 1 : 0;
    NSString *uri = SGURIString(state.track.URI);
    BOOL trackChanged = uri.length && ![uri isEqualToString:_trackURI];
    if (trackChanged) _trackURI = [uri copy];
    if (paused == _paused && !trackChanged) return;
    _paused = paused;
    scaleEveryCover(!trackChanged);
    if (trackChanged) {
        for (UIView *tilt in sg_tilts.allObjects) [tilt setNeedsLayout];
        if (sg_stationaryCover) updateStationaryCover();
        updateShowingVerifiedArtwork();
    }
    static NSUInteger logged;
    if (logged++ < 3) SGLog(@"redesign player: state paused=%d loading=%d, %lu covers scaled", state.isPaused, state.isLoading, (unsigned long)sg_tilts.count);
}

@end

static SGRPlayerArtworkWatcher *sg_artworkWatcher;
static id sg_mixPresentationObserver;
static NSTimer *sg_lateCueArtworkTimer;

static void updateVisibleHeldArtwork(void) {
    static BOOL wasHoldingArtwork;
    const BOOL holdsArtwork = SGAutoDJPlayerHeldOutgoingURI().length != 0;
    if (wasHoldingArtwork && !holdsArtwork) {
        // The incoming cell can have laid out before the carousel settled.
        // Refresh its placement before revealing it under the outgoing cover.
        UIView *tilt = showingTilt();
        [tilt setNeedsLayout];
        [tilt layoutIfNeeded];
        dispatch_async(dispatch_get_main_queue(), ^{
            UIView *settledTilt = showingTilt();
            [settledTilt setNeedsLayout];
            [settledTilt layoutIfNeeded];
        });
    }
    wasHoldingArtwork = holdsArtwork;
    updateStationaryCover();
    for (UIView *tilt in sg_tilts.allObjects) {
        UIImageView *imageView = coverImageView(coverIn(tilt));
        if (imageView) {
            updateAutoDJHeldArtwork(imageView);
        }
    }
    updateShowingVerifiedArtwork();
}

static void updateLateCueArtwork(void) {
    updateVisibleHeldArtwork();
}

%hook UICollectionView
- (void)setContentOffset:(CGPoint)offset animated:(BOOL)animated {
    if (animated && SGAutoDJPlayerHeldOutgoingURI().length && self == SGRPlayerCoverList()) animated = NO;
    %orig(offset, animated);
}
- (void)scrollToItemAtIndexPath:(NSIndexPath *)indexPath atScrollPosition:(UICollectionViewScrollPosition)position animated:(BOOL)animated {
    if (animated && SGAutoDJPlayerHeldOutgoingURI().length && self == SGRPlayerCoverList()) animated = NO;
    %orig(indexPath, position, animated);
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    sg_tilts = [NSHashTable weakObjectsHashTable];
    sg_covers = [NSMapTable weakToWeakObjectsMapTable];
    sg_artworkByURI = [NSMutableDictionary dictionary];
    sg_mixPresentationObserver = [NSNotificationCenter.defaultCenter addObserverForName:SGAutoDJPlayerMixPresentationDidChangeNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
            SPTPlayerTrack *prepared = SGAutoDJPlayerPreparedIncomingTrack();
            if (prepared) SGRPrefetchArtworkForTrack(prepared);
            else if (SGAutoDJPlayerMixPresentationState() == 0) SGRPrefetchArtworkForTrack(nil);
            updateVisibleHeldArtwork();
            if (SGAutoDJPlayerMixPresentationState() != 0 || SGAutoDJPlayerHeldOutgoingURI().length) {
                if (!sg_lateCueArtworkTimer) {
                    sg_lateCueArtworkTimer = [NSTimer timerWithTimeInterval:.25 repeats:YES block:^(__unused NSTimer *timer) {
                        updateLateCueArtwork();
                        if (SGAutoDJPlayerMixPresentationState() == 0 && !SGAutoDJPlayerHeldOutgoingURI().length) {
                            [sg_lateCueArtworkTimer invalidate];
                            sg_lateCueArtworkTimer = nil;
                        }
                    }];
                    [NSRunLoop.mainRunLoop addTimer:sg_lateCueArtworkTimer forMode:NSRunLoopCommonModes];
                }
            } else {
                [sg_lateCueArtworkTimer invalidate];
                sg_lateCueArtworkTimer = nil;
            }
        }];
    sg_artworkWatcher = [SGRPlayerArtworkWatcher new];
    SGAddPlayerStateObserver(sg_artworkWatcher);
    [NSNotificationCenter.defaultCenter addObserverForName:SGRNowPlayingArtworkDidChangeNotification object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
        void (^update)(void) = ^{
            NSString *uri = SGURIString(SGPlayerState().track.URI);
            UIImage *verified = SGRVerifiedArtworkForTrack(uri);
            if (verified) cacheArtwork(uri, verified, YES);
            updateShowingVerifiedArtwork();
            if (sg_guardedIncomingArtworkURI) updateStationaryCover();
        };
        if (NSThread.isMainThread) update();
        else dispatch_async(dispatch_get_main_queue(), update);
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:SGRPreparedArtworkDidBecomeAvailableNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        void (^update)(void) = ^{
            SPTPlayerTrack *prepared = SGAutoDJPlayerPreparedIncomingTrack();
            NSString *uri = note.userInfo[@"trackURI"];
            UIImage *image = note.userInfo[@"image"];
            if (prepared && [SGURIString(prepared.URI) isEqualToString:uri] && image)
                cacheArtwork(uri, image, YES);
        };
        if (NSThread.isMainThread) update();
        else dispatch_async(dispatch_get_main_queue(), update);
    }];
    SGRequireClasses(@[
        @"_TtC35CreativeWorkCommons_CoverArtTiltKit16CoverArtTiltView",
        @"_TtC28NowPlaying_ContentLayersImpl16CoverArtCellImpl",
        @"_TtC22Lyrics_NPVContainerKit19LyricsContainerView",
    ]);
}
