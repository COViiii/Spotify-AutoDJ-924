// Compact portrait geometry from the supplied Music screenshots. Playback controls,
// scrubbing, volume and menu actions remain their existing implementations.
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/ContextMenu/ContextMenu.h"
#import "Shared/Player/SGLastTrack.h"
#import "Player.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Navigation/Links.h"
#import "Shared/AutoMix/StreamingAutoDJ.h"
#import <objc/message.h>

static __weak UIView *refRoot, *refInfo, *refDuration, *refControls, *refFooter, *refHeader;
static char kPanelKey, kGrabberKey, kSaveKey, kMoreKey, kSliderKey, kPlayKey;
static BOOL applying;
static __weak UIView *refArtwork;
static char kArtworkTargetKey;

@interface SGRReferencePanel : UIView
@property (nonatomic, copy) NSString *displayedTrackURI;
@property (nonatomic, copy) NSString *heldArtistURI, *heldAlbumURI;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *artistLabel;
@property (nonatomic, strong) UIButton *star;
@property (nonatomic, weak) UIControl *more;
@property (nonatomic, weak) UIButton *source;
@property (nonatomic) BOOL saved;
@property (nonatomic) CGFloat starSize;
@property (nonatomic, strong) UITapGestureRecognizer *titleTap, *artistTap;
@end
@implementation SGRReferencePanel
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _titleLabel = [UILabel new];
    _titleLabel.textColor = SGRPrimary();
    _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _artistLabel = [UILabel new];
    _artistLabel.textColor = [UIColor colorWithWhite:1 alpha:1];
    _artistLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _titleLabel.userInteractionEnabled = _artistLabel.userInteractionEnabled = YES;
    _titleLabel.accessibilityTraits = _artistLabel.accessibilityTraits = UIAccessibilityTraitButton;
    _titleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(openAlbum)];
    _artistTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(openArtist)];
    [_titleLabel addGestureRecognizer:_titleTap];
    [_artistLabel addGestureRecognizer:_artistTap];
    _star = [UIButton buttonWithType:UIButtonTypeCustom];
    _star.accessibilityIdentifier = @"vitrine.player.save-star";
    [_star addTarget:self action:@selector(savePressed) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_titleLabel]; [self addSubview:_artistLabel]; [self addSubview:_star];
    return self;
}
- (void)openDestination:(BOOL)artist {
    SPTPlayerTrack *track = SGPlayerState().track;
    NSString *uri = nil;
    NSString *heldURI = SGAutoDJPlayerHeldOutgoingURI();
    if (heldURI.length && [heldURI isEqualToString:self.displayedTrackURI]) {
        uri = artist ? self.heldArtistURI : self.heldAlbumURI;
    } else {
        if (artist) uri = SGURIString(track.artistURI) ?: track.metadata[@"artist_uri"];
        else {
            SEL selector = NSSelectorFromString(@"albumURI");
            if ([track respondsToSelector:selector]) uri = SGURIString(((id (*)(id, SEL))objc_msgSend)(track, selector));
            uri = uri ?: track.metadata[@"album_uri"];
            NSString *context = SGURIString(SGPlayerState().contextURI);
            if (!uri.length && [context hasPrefix:@"spotify:album:"]) uri = context;
        }
    }
    if (![uri hasPrefix:artist ? @"spotify:artist:" : @"spotify:album:"]) return;
    NSURL *destination = [NSURL URLWithString:uri];
    UIViewController *controller = [refRoot.nextResponder isKindOfClass:UIViewController.class] ? (UIViewController *)refRoot.nextResponder : nil;
    while (controller.parentViewController) controller = controller.parentViewController;
    void (^open)(void) = ^{ SGOpenSpotifyURI(destination); };
    if (controller.presentingViewController) [controller dismissViewControllerAnimated:YES completion:open];
    else open();
}
- (void)openAlbum { [self openDestination:NO]; }
- (void)openArtist { [self openDestination:YES]; }
- (void)savePressed {
    if (!SGAutoDJPlayerHeldOutgoingURI().length) SGRActivate(self.source);
}
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return hit == self ? nil : hit;
}
@end

static BOOL usable(void) {
    return refRoot.window && refRoot.bounds.size.height > 600 && refRoot.bounds.size.width < 600
        && refRoot.bounds.size.height > refRoot.bounds.size.width;
}

// Reference positions are measured on a375x812 Music player. Wider/taller phones
// retain the same proportions; landscape and tablet layout keep their existing behavior.
static CGFloat ry(CGFloat value) { return value * refRoot.bounds.size.height / 812.0; }
static CGFloat rx(CGFloat value) { return value * refRoot.bounds.size.width / 375.0; }

static void alignPoint(UIView *view, CGPoint local, CGFloat targetY, CGFloat scaleX) {
    if (!view.superview) return;
    CGPoint center = [view.superview convertPoint:view.center toView:refRoot];
    CGFloat offset = local.y - CGRectGetMidY(view.bounds);
    CGAffineTransform transform = CGAffineTransformMake(scaleX, 0, 0, 1, 0, round(targetY - center.y - offset));
    if (!CGAffineTransformEqualToTransform(view.transform, transform)) view.transform = transform;
}

BOOL SGRPlayerReferenceFooter(UIView *player, CGFloat *middle) {
    if (!usable() || ![player isDescendantOfView:refRoot]) return NO;
    *middle = [player convertPoint:CGPointMake(refRoot.bounds.size.width / 2, ry(750)) fromView:refRoot].y;
    return YES;
}

BOOL SGRPlayerReferenceVolume(UIView *stack, CGFloat *middle) {
    if (!usable() || ![stack isDescendantOfView:refRoot]) return NO;
    *middle = [stack convertPoint:CGPointMake(refRoot.bounds.size.width / 2, ry(698)) fromView:refRoot].y;
    return YES;
}

BOOL SGRPlayerReferenceArtwork(UIView *tilt, CGRect *targetInSuperview, BOOL requestLayoutIfChanged) {
    if (!usable() || ![tilt isDescendantOfView:refRoot] || !tilt.superview) return NO;
    refArtwork = tilt;
    CGFloat top = ry(86);
    CGFloat side = MIN(refRoot.bounds.size.width - 2 * rx(24), ry(460) - ry(40) - top);
    if (!isfinite(side) || side <= 0) return NO;
    CGRect target = CGRectMake((refRoot.bounds.size.width - side) / 2, top, side, side);
    target = [tilt.superview convertRect:target fromView:refRoot];
    // An incoming cell is laid out while still a page offscreen. Keep horizontal
    // geometry local so its cover lands centered when the carousel settles.
    target.origin.x = CGRectGetMidX(tilt.superview.bounds) - target.size.width / 2;
    if (!isfinite(target.origin.x) || !isfinite(target.origin.y) || !isfinite(target.size.width) || !isfinite(target.size.height)
        || target.size.width <= 0 || target.size.height <= 0) return NO;
    NSValue *previousValue = objc_getAssociatedObject(tilt, &kArtworkTargetKey);
    if (previousValue) {
        CGRect previous = previousValue.CGRectValue;
        BOOL changed = fabs(previous.origin.x - target.origin.x) > 0.5 || fabs(previous.origin.y - target.origin.y) > 0.5
            || fabs(previous.size.width - target.size.width) > 0.5 || fabs(previous.size.height - target.size.height) > 0.5;
        if (changed && requestLayoutIfChanged) [tilt setNeedsLayout];
    }
    objc_setAssociatedObject(tilt, &kArtworkTargetKey, [NSValue valueWithCGRect:target], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (targetInSuperview) *targetInSuperview = target;
    for (UIView *view = tilt.superview; view && view != refRoot; view = view.superview) {
        if ([view isKindOfClass:UIScrollView.class]) break;
        view.clipsToBounds = NO;
        if ([NSStringFromClass(view.class) containsString:@"CoverArtCellImpl"]) break;
    }
    return YES;
}

// Keep the lyric header and its viewport on the same grid as the compact player.
BOOL SGRPlayerReferenceLyrics(UIView *host, CGRect *thumb, CGRect *stage) {
    if (!usable() || ![host isDescendantOfView:refRoot]) return NO;
    *thumb = [host convertRect:CGRectMake(rx(32), ry(86), rx(72), rx(72)) fromView:refRoot];
    *stage = [host convertRect:CGRectMake(rx(8), ry(164), refRoot.bounds.size.width - rx(16), ry(351)) fromView:refRoot];
    return YES;
}

static void placeSkip(NSString *identifier, CGFloat x) {
    __block UIView *button = nil;
    SGForEachView(refControls, ^(UIView *v) { if (!button && [v.accessibilityIdentifier isEqualToString:identifier]) button = v; });
    if (!button.superview) return;
    CGPoint current = [button.superview convertPoint:button.center toView:refRoot];
    CGFloat parentScale = refControls.transform.a;
    CGFloat dx = fabs(parentScale) > 0.01 ? (rx(x) - current.x) / parentScale : 0;
    CGAffineTransform t = button.transform;
    t.tx = round(dx);
    if (!CGAffineTransformEqualToTransform(button.transform, t)) button.transform = t;
}

static void fadeTrackLabel(UIView *label) {
    if (!label.window || !SGShownUnder(label, nil) || SGRReduceMotion()) return;
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(label.layer.opacity * 0.55);
    fade.toValue = @(label.layer.opacity);
    fade.duration = 0.22;
    fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [label.layer addAnimation:fade forKey:@"covi-track-fade"];
}

static char handoffLabelKey;
static void dissolveTrackLabel(UILabel *label, NSString *outgoing, NSString *incoming) {
    if (!label || [outgoing isEqualToString:incoming]) return;
    UIView *parent = label.superview;
    if (!parent || !label.window || !SGShownUnder(label, nil) || SGRReduceMotion()) {
        label.text = incoming;
        return;
    }

    UILabel *prior = objc_getAssociatedObject(label, &handoffLabelKey);
    [prior removeFromSuperview];
    UILabel *old = [[UILabel alloc] initWithFrame:label.frame];
    old.font = label.font;
    old.textColor = label.textColor;
    old.textAlignment = label.textAlignment;
    old.lineBreakMode = label.lineBreakMode;
    old.numberOfLines = label.numberOfLines;
    old.text = outgoing;
    old.isAccessibilityElement = NO;
    old.userInteractionEnabled = NO;
    [parent insertSubview:old aboveSubview:label];
    objc_setAssociatedObject(label, &handoffLabelKey, old, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    const CGFloat visibleAlpha = label.alpha;
    label.alpha = 0;
    label.text = incoming;
    [UIView animateWithDuration:SGRCrossfade delay:0
        options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionAllowUserInteraction
        animations:^{
            old.alpha = 0;
            label.alpha = visibleAlpha;
        } completion:^(__unused BOOL finished) {
            [old removeFromSuperview];
            if (objc_getAssociatedObject(label, &handoffLabelKey) == old)
                objc_setAssociatedObject(label, &handoffLabelKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }];
}

static NSMutableDictionary<NSString *, NSDictionary *> *referenceTrackSnapshots;
static NSString *referenceRevealedIncomingURI;

static void refreshTrackLabels(SGRReferencePanel *panel) {
    if (!panel) return;
    NSString *heldURI = SGAutoDJPlayerHeldOutgoingURI();
    if (heldURI.length) {
        NSDictionary *held = referenceTrackSnapshots[heldURI];
        if ([held[@"title"] length]) {
            panel.titleLabel.text = held[@"title"];
            panel.artistLabel.text = held[@"artist"];
            panel.displayedTrackURI = heldURI;
            panel.heldAlbumURI = held[@"albumURI"];
            panel.heldArtistURI = held[@"artistURI"];
        }
        return;
    }
    SGShownTrack *track = SGShownTrackNow();
    if (referenceRevealedIncomingURI.length) {
        NSString *liveURI = SGURIString(SGPlayerState().track.URI);
        if ([referenceRevealedIncomingURI isEqualToString:liveURI] &&
            (![track.uri isEqualToString:liveURI] || !track.title.length)) return;
        referenceRevealedIncomingURI = nil;
    }
    // An incoming occurrence can be published before its text metadata arrives.
    if (track.current && track.uri.length && !track.title.length && panel.displayedTrackURI.length) return;
    NSString *title = track.title ?: @"Not Playing";
    NSString *artist = track.artist ?: @"";
    NSString *uri = track.title.length ? track.uri : nil;
    BOOL changed = uri.length && panel.displayedTrackURI.length && ![panel.displayedTrackURI isEqualToString:uri];
    if (uri.length) panel.displayedTrackURI = uri;
    if (![panel.titleLabel.text isEqualToString:title]) {
        if (changed && !SGRReduceMotion()) [UIView transitionWithView:panel.titleLabel duration:SGRCrossfade options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowAnimatedContent animations:^{ panel.titleLabel.text = title; } completion:nil];
        else panel.titleLabel.text = title;
    }
    if (![panel.artistLabel.text isEqualToString:artist]) {
        if (changed && !SGRReduceMotion()) [UIView transitionWithView:panel.artistLabel duration:SGRCrossfade options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowAnimatedContent animations:^{ panel.artistLabel.text = artist; } completion:nil];
        else panel.artistLabel.text = artist;
    }
}

static NSDictionary *referenceSnapshot(SPTPlayerTrack *track) {
    NSString *uri = SGURIString(track.URI);
    if (!uri.length) return nil;
    NSDictionary *metadata = [track.metadata isKindOfClass:NSDictionary.class] ? track.metadata : @{};
    SEL albumSelector = NSSelectorFromString(@"albumURI");
    NSString *albumURI = [track respondsToSelector:albumSelector] ? SGURIString(((id (*)(id, SEL))objc_msgSend)(track, albumSelector)) : nil;
    NSString *artistURI = SGURIString(track.artistURI) ?: metadata[@"artist_uri"];
    if (!albumURI.length) albumURI = metadata[@"album_uri"];
    NSString *title = track.trackTitle ?: @"";
    NSString *artist = track.artistName ?: @"";
    return @{ @"uri":uri, @"title":title, @"artist":artist,
        @"artistURI":artistURI ?: @"", @"albumURI":albumURI ?: @"" };
}
static void applyHeldNativeLabels(NSDictionary *snapshot) {
    if (!snapshot) return;
    static char titleKey, artistKey;
    UIView *title = SGRFindByIdentifier(refInfo, @"now-playing-title-label", &titleKey);
    UIView *artist = SGRFindByIdentifier(refInfo, @"now-playing-subtitle-label", &artistKey);
    if ([title isKindOfClass:UILabel.class]) ((UILabel *)title).text = snapshot[@"title"];
    if ([artist isKindOfClass:UILabel.class]) ((UILabel *)artist).text = snapshot[@"artist"];
}
static NSString *lastNotifiedHeldURI;
static NSString *lastObservedNativeURI;
static void mixPresentationChanged(void) {
    NSString *heldURI = SGAutoDJPlayerHeldOutgoingURI();
    SGRReferencePanel *panel = usable() ? objc_getAssociatedObject(refRoot, &kPanelKey) : nil;
    NSDictionary *snapshot = heldURI.length ? referenceTrackSnapshots[heldURI] : nil;
    if (heldURI.length && !panel) applyHeldNativeLabels(snapshot);
    if (!heldURI.length && lastNotifiedHeldURI.length) {
        static char titleKey, artistKey;
        UIView *title = panel.titleLabel ?: SGRFindByIdentifier(refInfo, @"now-playing-title-label", &titleKey);
        UIView *artist = panel.artistLabel ?: SGRFindByIdentifier(refInfo, @"now-playing-subtitle-label", &artistKey);
        NSDictionary *outgoing = referenceTrackSnapshots[lastNotifiedHeldURI];
        NSDictionary *current = referenceSnapshot(SGPlayerState().track);
        if ([outgoing[@"title"] length] && [current[@"title"] length] && ![lastNotifiedHeldURI isEqualToString:current[@"uri"]]) {
            if ([title isKindOfClass:UILabel.class]) dissolveTrackLabel((UILabel *)title, outgoing[@"title"], current[@"title"]);
            if ([artist isKindOfClass:UILabel.class]) dissolveTrackLabel((UILabel *)artist, outgoing[@"artist"], current[@"artist"]);
            if (panel) {
                panel.displayedTrackURI = current[@"uri"];
                referenceRevealedIncomingURI = current[@"uri"];
            }
            lastObservedNativeURI = current[@"uri"];
        }
    }
    lastNotifiedHeldURI = [heldURI copy];
    if (panel) SGRPlayerReferenceRefresh();
}

#if SG_DRIVER
NSDictionary *SGRPlayerMixUIDiagnostics(void) {
    NSString *uri = SGURIString(SGPlayerState().track.URI) ?: @"";
    SGRReferencePanel *panel = usable() ? objc_getAssociatedObject(refRoot, &kPanelKey) : nil;
    static char diagnosticTitleKey, diagnosticArtistKey;
    UIView *title = panel.titleLabel ?: SGRFindByIdentifier(refInfo, @"now-playing-title-label", &diagnosticTitleKey);
    UIView *artist = panel.artistLabel ?: SGRFindByIdentifier(refInfo, @"now-playing-subtitle-label", &diagnosticArtistKey);
    BOOL visible = title.window && SGShownUnder(title, nil);
    CGRect frame = visible ? [title convertRect:title.bounds toView:title.window] : CGRectZero;
    visible = visible && !CGRectIsEmpty(frame) && CGRectIntersectsRect(frame, title.window.bounds);
    if (!visible) return @{@"visible":@NO, @"trackURI":uri, @"reduceMotion":@(SGRReduceMotion())};
    NSString *titleText = [title isKindOfClass:UILabel.class] ? ((UILabel *)title).text : title.accessibilityLabel;
    NSString *artistText = [artist isKindOfClass:UILabel.class] ? ((UILabel *)artist).text : artist.accessibilityLabel;
    NSString *heldURI = SGAutoDJPlayerHeldOutgoingURI();
    NSString *visibleURI = panel.displayedTrackURI ?: ([heldURI isEqualToString:lastObservedNativeURI] ? heldURI : uri);
    return @{@"visible":@YES, @"trackURI":uri, @"title":titleText ?: @"", @"artist":artistText ?: @"",
        @"reduceMotion":@(SGRReduceMotion()),
        @"referenceLabels":@(panel.window != nil),
        @"mixBadgeState":@(SGAutoDJPlayerMixPresentationState()),
        @"visibleTrackURI":(visibleURI ?: @""),
        @"heldOutgoingURI":(heldURI ?: @""),
        @"titleFade":@(objc_getAssociatedObject(title, &handoffLabelKey) != nil ||
            [title.layer animationForKey:@"covi-track-fade"] != nil)};
}
#endif

void SGRPlayerReferenceRefresh(void) {
    if (applying || !usable()) return;
    applying = YES;
    BOOL lyrics = SGRPlayerLyricsOpen();
    SGRReferencePanel *panel = objc_getAssociatedObject(refRoot, &kPanelKey);
    if (!panel) {
        panel = [SGRReferencePanel new];
        objc_setAssociatedObject(refRoot, &kPanelKey, panel, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [refRoot addSubview:panel];
    }
    UIView *grabber = objc_getAssociatedObject(refRoot, &kGrabberKey);
    if (!grabber) {
        grabber = [UIView new];
        grabber.userInteractionEnabled = NO;
        grabber.backgroundColor = [UIColor colorWithWhite:1 alpha:0.28];
        grabber.layer.cornerRadius = 2;
        objc_setAssociatedObject(refRoot, &kGrabberKey, grabber, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [refRoot addSubview:grabber];
    }
    CGRect grabberFrame = CGRectMake(rx(157.5), ry(60), rx(60), 4);
    if (!CGRectEqualToRect(grabber.frame, grabberFrame)) grabber.frame = grabberFrame;
    CGFloat left = lyrics ? rx(116) : rx(32), top = lyrics ? ry(104) : ry(460);
    CGRect panelFrame = CGRectMake(left, top, refRoot.bounds.size.width - left - rx(24), 60);
    if (!CGRectEqualToRect(panel.frame, panelFrame)) panel.frame = panelFrame;
    // Metadata taps win over the underlying artwork/wake tap. Pans stay intact.
    for (UIView *ancestor = panel.superview; ancestor; ancestor = ancestor.superview) {
        for (UIGestureRecognizer *gesture in ancestor.gestureRecognizers) {
            if ([gesture isKindOfClass:UITapGestureRecognizer.class]) {
                [gesture requireGestureRecognizerToFail:panel.titleTap];
                [gesture requireGestureRecognizerToFail:panel.artistTap];
            }
        }
    }
    refreshTrackLabels(panel);
    UIFont *titleFont = SGRFont(UIFontTextStyleTitle2, UIFontWeightSemibold, UIContentSizeCategoryExtraLarge);
    UIFont *artistFont = SGRFont(UIFontTextStyleTitle2, UIFontWeightRegular, UIContentSizeCategoryExtraLarge);
    if (lyrics) {
        titleFont = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleHeadline] scaledFontForFont:[UIFont systemFontOfSize:17 weight:UIFontWeightSemibold] maximumPointSize:24];
        artistFont = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline] scaledFontForFont:[UIFont systemFontOfSize:15 weight:UIFontWeightRegular] maximumPointSize:22];
    }
    if (![panel.titleLabel.font isEqual:titleFont]) panel.titleLabel.font = titleFont;
    if (![panel.artistLabel.font isEqual:artistFont]) panel.artistLabel.font = artistFont;
    CGFloat textWidth = MAX(0, rx(258) - left);
    CGRect titleFrame = CGRectMake(0, 0, textWidth, 25), artistFrame = CGRectMake(0, 25, textWidth, 25);
    if (lyrics) {
        titleFrame.size.height = titleFont.lineHeight;
        artistFrame.origin.y = titleFont.lineHeight + 1;
        artistFrame.size.height = artistFont.lineHeight;
    }
    if (!CGRectEqualToRect(panel.titleLabel.frame, titleFrame)) panel.titleLabel.frame = titleFrame;
    if (!CGRectEqualToRect(panel.artistLabel.frame, artistFrame)) panel.artistLabel.frame = artistFrame;
    UIButton *source = (UIButton *)SGRFindByIdentifier(refInfo, @"Components.UI.AddToButton", &kSaveKey);
    if (![source isKindOfClass:UIButton.class]) source = nil;
    const BOOL holdingTrack = SGAutoDJPlayerHeldOutgoingURI().length != 0;
    panel.star.enabled = !holdingTrack && source.enabled;
    if (!holdingTrack) {
        panel.source = source;
        panel.star.hidden = source == nil;
        CGFloat starSize = lyrics ? 22 : 25;
        if (!panel.star.currentImage || panel.saved != source.isSelected || panel.starSize != starSize) {
            panel.starSize = starSize;
            panel.saved = source.isSelected;
            UIImageSymbolConfiguration *configuration = [UIImageSymbolConfiguration configurationWithPointSize:starSize weight:UIImageSymbolWeightRegular];
            [panel.star setImage:[UIImage systemImageNamed:source.isSelected ? @"star.fill" : @"star" withConfiguration:configuration] forState:UIControlStateNormal];
        }
        panel.star.accessibilityLabel = source.accessibilityLabel ?: @"Save song";
        panel.star.accessibilityValue = source.isSelected ? @"Saved" : @"Not saved";
    }
    panel.star.tintColor = SGRPrimary();
    CGRect starFrame = CGRectMake(rx(278.5) - left - 22, 0, 44, 44);
    if (!CGRectEqualToRect(panel.star.frame, starFrame)) panel.star.frame = starFrame;
    if (refInfo) {
        if (refInfo.alpha != 0) refInfo.alpha = 0;
        refInfo.userInteractionEnabled = NO;
        refInfo.accessibilityElementsHidden = YES;
    }
    if (refHeader) {
        if (refHeader.alpha != 0) refHeader.alpha = 0;
        refHeader.accessibilityElementsHidden = YES;
    }
    UIView *more = SGRFindByIdentifier(refHeader, @"Context menu", &kMoreKey);
    if (more) {
        SGRPlayerMenuWatch(more);
        UIControl *front = SGRSystemMenuFront(more);
        if (front && front != panel.more) {
            [panel.more removeFromSuperview];
            panel.more = front;
        }
        SGRSystemMenuPlaceFront(more, refRoot, CGRectMake(rx(327.5) - 22, top, 44, 44));
    }
    if (refDuration) {
        UIView *slider = SGRFindByIdentifier(refDuration, @"SPTNowPlayingSliderV2", &kSliderKey);
        CGPoint point = slider ? [slider convertPoint:CGPointMake(CGRectGetMidX(slider.bounds), CGRectGetMidY(slider.bounds)) toView:refDuration]
            : CGPointMake(CGRectGetMidX(refDuration.bounds), CGRectGetMidY(refDuration.bounds));
        alignPoint(refDuration, point, ry(540), 0.95);
    }
    UIView *play = SGRFindByIdentifier(refControls, @"SPTNowPlayingPlayButton", &kPlayKey);
    if (refControls && play) {
        CGPoint center = [play convertPoint:CGPointMake(CGRectGetMidX(play.bounds), CGRectGetMidY(play.bounds)) toView:refControls];
        alignPoint(refControls, center, ry(619), 1);
        placeSkip(@"SPTNowPlayingPreviousTrackButton", 80);
        placeSkip(@"SPTNowPlayingNextTrackButton", 295);
    }
    if (refFooter) {
        alignPoint(refFooter, CGPointMake(CGRectGetMidX(refFooter.bounds), CGRectGetMidY(refFooter.bounds)), ry(750), 1);
    }
    panel.alpha = lyrics && refControls ? refControls.alpha : 1;
    panel.more.alpha = panel.alpha;
    applying = NO;
}

%group SGRReferenceRootHitTesting
%hook SGRReferenceRootView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *root = (UIView *)self;
    UIView *hit = %orig;
    if (!hit || root != refRoot || ![refDuration isDescendantOfView:root]) return hit;
    UISlider *slider = (UISlider *)SGRFindByIdentifier(refDuration, @"SPTNowPlayingSliderV2", &kSliderKey);
    if (![slider isKindOfClass:UISlider.class] || !slider.enabled || !slider.userInteractionEnabled ||
        !SGShownUnder(slider, root)) return hit;
    CGPoint location = [slider convertPoint:point fromView:root];
    return [slider pointInside:location withEvent:event] ? slider : hit;
}
%end
%end

%hook _TtC19NowPlaying_ViewImpl24NowPlayingViewController
- (void)viewDidLoad {
    %orig;
    UIView *root = ((UIViewController *)self).viewIfLoaded;
    if (root) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{ %init(SGRReferenceRootHitTesting, SGRReferenceRootView = root.class); });
    }
    if (root != refRoot) {
        refInfo = nil; refDuration = nil; refControls = nil; refFooter = nil; refHeader = nil; refArtwork = nil;
        refRoot = root;
    }
}
- (void)viewDidLayoutSubviews {
    %orig;
    refRoot = ((UIViewController *)self).viewIfLoaded;
    if (refArtwork && [refArtwork isDescendantOfView:refRoot]) SGRPlayerReferenceArtwork(refArtwork, NULL, YES);
    SGRPlayerReferenceRefresh();
}
%end
%hook _TtC20NowPlaying_ModesImpl23InformationElementsUnit
- (void)viewDidLayoutSubviews {
    %orig;
    refInfo = ((UIViewController *)self).viewIfLoaded; SGRPlayerReferenceRefresh();
}
%end
%hook _TtC20NowPlaying_ModesImpl18HeaderElementsUnit
- (void)viewDidLayoutSubviews {
    %orig;
    refHeader = ((UIViewController *)self).viewIfLoaded; SGRPlayerReferenceRefresh();
}
%end
%hook _TtC20NowPlaying_ModesImpl19DurationElementUnit
- (void)viewDidLayoutSubviews {
    %orig;
    refDuration = ((UIViewController *)self).viewIfLoaded; SGRPlayerReferenceRefresh();
}
%end
%hook _TtC20NowPlaying_ModesImpl28PlaybackControlsElementsUnit
- (void)viewDidLayoutSubviews {
    %orig;
    refControls = ((UIViewController *)self).viewIfLoaded; SGRPlayerReferenceRefresh();
}
%end
%hook _TtC20NowPlaying_ModesImpl18FooterElementsUnit
- (void)viewDidLayoutSubviews {
    %orig;
    refFooter = ((UIViewController *)self).viewIfLoaded; SGRPlayerReferenceRefresh();
}
%end

@interface SGRReferenceState : NSObject <SGPlayerStateObserver>
@end
@implementation SGRReferenceState {
    NSString *_previousTrackURI;
}
- (void)playerStateDidChange:(SPTPlayerState *)state {
    // The native player may still be replacing its controls and artwork.
    // Update our labels here and leave geometry to the layout callbacks.
    NSString *uri = SGURIString(state.track.URI);
    if (!referenceTrackSnapshots) referenceTrackSnapshots = [NSMutableDictionary dictionary];
    NSDictionary *snapshot = referenceSnapshot(state.track);
    if ([snapshot[@"title"] length]) {
        referenceTrackSnapshots[uri] = snapshot;
        if (referenceTrackSnapshots.count > 40) [referenceTrackSnapshots removeObjectForKey:referenceTrackSnapshots.allKeys.firstObject];
    }
    NSString *heldURI = SGAutoDJPlayerHeldOutgoingURI();
    if (heldURI.length && !usable()) {
        lastObservedNativeURI = [heldURI copy];
        applyHeldNativeLabels(referenceTrackSnapshots[heldURI]);
    } else if (uri.length) lastObservedNativeURI = [uri copy];
    BOOL changed = uri.length && _previousTrackURI.length && ![_previousTrackURI isEqualToString:uri];
    if (uri.length) _previousTrackURI = [uri copy];
    SGRReferencePanel *panel = usable() ? objc_getAssociatedObject(refRoot, &kPanelKey) : nil;
    if (panel.window && SGShownUnder(panel, refRoot)) {
        refreshTrackLabels(panel);
    } else if (changed && !heldURI.length && refInfo.window && !SGRReduceMotion()) {
        // The native tablet title can be replaced in the same run-loop turn
        // that reports playback. Animate the labels that survive that update.
        dispatch_async(dispatch_get_main_queue(), ^{
            SGRReferencePanel *visiblePanel = usable() ? objc_getAssociatedObject(refRoot, &kPanelKey) : nil;
            if (SGAutoDJPlayerHeldOutgoingURI().length || (visiblePanel.window && SGShownUnder(visiblePanel, refRoot)) || SGRReduceMotion() ||
                ![uri isEqualToString:SGURIString(SGPlayerState().track.URI)]) return;
            static char titleKey, artistKey;
            UIView *title = SGRFindByIdentifier(refInfo, @"now-playing-title-label", &titleKey);
            UIView *artist = SGRFindByIdentifier(refInfo, @"now-playing-subtitle-label", &artistKey);
            fadeTrackLabel(title);
            fadeTrackLabel(artist);
        });
    }
}
@end
static SGRReferenceState *referenceState;
%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    referenceState = [SGRReferenceState new];
    SGAddPlayerStateObserver(referenceState);
    [NSNotificationCenter.defaultCenter addObserverForName:SGAutoDJPlayerMixPresentationDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
        mixPresentationChanged();
    }];
}
