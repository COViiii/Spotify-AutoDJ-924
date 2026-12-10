// A quiet AutoDJ status below the elapsed/remaining time row. The shared bridge supplies only the
// presentation state; this view never reads the larger diagnostics snapshot or touches playback.
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Shared/AutoMix/StreamingAutoDJ.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/SGPresentationClock.h"
#import "Shared/Sing/Sing.h"
#import <stdatomic.h>
#import <os/lock.h>

@interface SPTPlayerTrack (SGClockIdentity)
@property (nonatomic, readonly) id UID;
@end
@interface SPTPlayerState (SGClockIdentity)
@property (nonatomic, readonly) id playbackId;
@end

@interface SGRPlayerMixingView : UIView
- (void)placeInHost:(UIView *)host;
#if SG_DRIVER
- (NSDictionary *)displayDiagnostics;
#endif
@end

#if SG_DRIVER
static __weak SGRPlayerMixingView *sg_lastPlayerMixingView;
#endif

// Spotify may replace the duration view at the native track promotion.
static NSString *sg_outgoingClockOccurrence;
static NSString *sg_outgoingClockURI;
static SGPresentationClock sg_outgoingClock;
static NSString *sg_incomingClockOccurrence;
static NSString *sg_incomingClockURI;
static SGPresentationClock sg_incomingClock;
static os_unfair_lock sg_clockSeekLock = OS_UNFAIR_LOCK_INIT;
static double sg_clockSeekTarget = NAN;
static CFTimeInterval sg_clockSeekExpiresAt;
static NSString *sg_clockSeekOccurrence, *sg_clockLiveOccurrence;

static NSString *sg_clockOccurrenceForState(SPTPlayerState *state) {
    NSString *uri = SGURIString(state.track.URI) ?: @"";
    NSString *uid = [state.track.UID isKindOfClass:NSString.class] ? state.track.UID : @"";
    NSString *playbackID = [state.playbackId isKindOfClass:NSString.class] ? state.playbackId : @"";
    return [NSString stringWithFormat:@"%@|%@|%@", uri, uid, playbackID];
}

static double sg_clockSeekTargetForOccurrence(NSString *occurrence, CFTimeInterval now) {
    os_unfair_lock_lock(&sg_clockSeekLock);
    double target = NAN;
    if (sg_clockSeekTarget >= 0 && now < sg_clockSeekExpiresAt &&
        [sg_clockSeekOccurrence isEqualToString:occurrence]) target = sg_clockSeekTarget;
    else if (sg_clockSeekTarget >= 0) { sg_clockSeekTarget = NAN; sg_clockSeekOccurrence = nil; }
    os_unfair_lock_unlock(&sg_clockSeekLock);
    return target;
}

static void sg_clockClearSeekTarget(double target, NSString *occurrence) {
    os_unfair_lock_lock(&sg_clockSeekLock);
    if (sg_clockSeekTarget == target && [sg_clockSeekOccurrence isEqualToString:occurrence]) {
        sg_clockSeekTarget = NAN; sg_clockSeekOccurrence = nil;
    }
    os_unfair_lock_unlock(&sg_clockSeekLock);
}

@implementation SGRPlayerMixingView {
    UILabel *_label;
    NSTimer *_timer;
    __weak UIView *_durationHost;
    NSInteger _state;
    NSString *_clockURI, *_clockOccurrence;
    SGPresentationClock _clock;
    UIView *_clockView, *_clockBar, *_clockFill;
    UILabel *_elapsed, *_remaining;
    CALayer *_clockMask, *_previousMask;
    __weak CALayer *_pulseLayer;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        self.isAccessibilityElement = YES;
        self.accessibilityIdentifier = @"vitrine.player.mixing";
        self.accessibilityLabel = @"Auto mix";
        self.accessibilityElementsHidden = YES;
        self.alpha = 0;
        _label = [UILabel new];
        _label.text = @"Auto mix";
        _label.font = SGRFont(UIFontTextStyleCaption2, UIFontWeightSemibold, UIContentSizeCategoryLarge);
        _label.textColor = SGRSecondary();
        _label.isAccessibilityElement = NO;
        [self addSubview:_label];
    }
    return self;
}

- (void)restoreClock {
    if (_clockMask && _durationHost.layer.mask == _clockMask) _durationHost.layer.mask = _previousMask;
    _previousMask = nil;
    [_clockView removeFromSuperview];
}

- (void)dealloc { [self restoreClock]; [_timer invalidate]; }

- (void)refreshClock {
    SPTPlayerState *state = SGPlayerState();
    NSString *uri = SGURIString(state.track.URI), *held = SGAutoDJPlayerHeldOutgoingURI();
    CFTimeInterval now = CACurrentMediaTime();
    double preMixDuration = SGAutoDJPlayerOutgoingPresentationDuration();
    BOOL holdingOutgoing = held.length > 0;
    NSInteger presentationState = SGAutoDJPlayerMixPresentationState();
    NSString *occurrence = sg_clockOccurrenceForState(state);
    // The seek hook can run off-main. Give it an immutable identity without
    // consulting the main-thread player state or invoking Spotify under a lock.
    os_unfair_lock_lock(&sg_clockSeekLock);
    sg_clockLiveOccurrence = occurrence;
    os_unfair_lock_unlock(&sg_clockSeekLock);
    if (holdingOutgoing && uri.length && state.duration > 0 && state.isLoading &&
        presentationState == 2 && state.position > 0) {
        // Spotify can expose B's real positive cue while its loading snapshot
        // reports speed zero. Only an authenticated overlap may seed this
        // clock, and the helper latches it once so later loading-zero samples
        // cannot roll the displayed progress back.
        if (![occurrence isEqualToString:sg_incomingClockOccurrence]) {
            SGPresentationClockReset(&sg_incomingClock);
            sg_incomingClockOccurrence = occurrence;
            sg_incomingClockURI = [uri copy];
        }
        if (!sg_incomingClock.valid)
            SGPresentationClockObserveLoadingCue(&sg_incomingClock, state.duration, state.position,
                now, state.isPlaying && !state.isPaused, YES);
    } else if (holdingOutgoing && uri.length && state.duration > 0 && !state.isLoading) {
        if (![occurrence isEqualToString:sg_incomingClockOccurrence]) {
            SGPresentationClockReset(&sg_incomingClock);
            sg_incomingClockOccurrence = occurrence;
            sg_incomingClockURI = [uri copy];
        }
        SGPresentationClockObserve(&sg_incomingClock, state.duration, state.position, now,
            state.playbackSpeed, state.isPaused || !state.isPlaying, false);
    }
    if (holdingOutgoing && ![held isEqualToString:_clockURI] &&
        [held isEqualToString:sg_outgoingClockURI] && sg_outgoingClock.valid &&
        now - sg_outgoingClock.sampledAt < 15.) {
        _clockURI = held;
        _clockOccurrence = sg_outgoingClockOccurrence;
        _clock = sg_outgoingClock;
    }
    BOOL incomingSampleAvailable = !holdingOutgoing &&
        [occurrence isEqualToString:sg_incomingClockOccurrence] &&
        [uri isEqualToString:sg_incomingClockURI] && sg_incomingClock.valid &&
        (sg_incomingClock.position > 0 || SGPresentationClockHasProgressed(&sg_incomingClock)) &&
        now - sg_incomingClock.sampledAt < 15.;
    if (!holdingOutgoing && ![_clockOccurrence isEqualToString:occurrence] &&
        (incomingSampleAvailable || !state.isLoading)) {
        _clockOccurrence = occurrence;
        _clockURI = [uri copy];
        if (incomingSampleAvailable) _clock = sg_incomingClock;
        else SGPresentationClockReset(&_clock);
    }
    if (!holdingOutgoing && uri.length && state.duration > 0 && !state.isLoading) {
        // OutgoingPresentationDuration is the recipe's measured source span
        // when present. Otherwise latch the first early player duration for
        // this exact playback occurrence; later native duration revisions
        // must not alter the countdown origin.
        double measuredDuration = preMixDuration > 0 ? preMixDuration : state.duration;
        double position = state.position;
        double seekTarget = sg_clockSeekTargetForOccurrence(occurrence, now);
        BOOL explicitSeek = isfinite(seekTarget) && fabs(position-seekTarget) <= 1.5;
        if (explicitSeek) sg_clockClearSeekTarget(seekTarget, occurrence);
        SGPresentationClockObserve(&_clock, measuredDuration, position, now,
            state.playbackSpeed, state.isPaused || !state.isPlaying, explicitSeek);
        if (_clock.valid && state.isPlaying) {
            sg_outgoingClockOccurrence = [_clockOccurrence copy];
            sg_outgoingClockURI = [_clockURI copy];
            sg_outgoingClock = _clock;
        }
    } else if (!holdingOutgoing && state.isLoading) {
        BOOL incomingClock = incomingSampleAvailable && [_clockOccurrence isEqualToString:occurrence];
        if (incomingClock) {
            if (state.isPaused || !state.isPlaying) SGPresentationClockPause(&_clock, now);
            // A playing transition snapshot may carry a transient zero speed;
            // retain the last authenticated cue's bounded 1x projection.
        } else {
            SGPresentationClockStall(&_clock, now);
        }
    }
    // Spotify shortens its published duration once it installs the recipe.
    // Keep the pre-recipe countdown on the same song up to the visual handoff.
    BOOL bridgingIncoming = incomingSampleAvailable && [_clockOccurrence isEqualToString:occurrence];
    if (bridgingIncoming && !state.isLoading && isfinite(state.position)) {
        double expected = SGPresentationClockExpectedPosition(&_clock, now);
        if (fabs(state.position - expected) <= .25) bridgingIncoming = NO;
    }
    if (!holdingOutgoing && !(preMixDuration > 0 && _clock.valid) && !bridgingIncoming) {
        [self restoreClock];
        return;
    }
    UIView *host = _durationHost, *parent = host.superview;
    NSString *outgoingURI = holdingOutgoing ? held : uri;
    if (!parent || ![outgoingURI isEqualToString:_clockURI] || !_clock.valid) { [self restoreClock]; return; }
    static char takenKey, remainingKey, sliderKey;
    UILabel *a = (UILabel *)SGRFindByIdentifier(host, @"now-playing-time-take-label-internal", &takenKey);
    UILabel *b = (UILabel *)SGRFindByIdentifier(host, @"now-playing-time-remaning-label-internal", &remainingKey);
    UIView *slider = SGRFindByIdentifier(host, @"SPTNowPlayingSliderV2", &sliderKey);
    if (![a isKindOfClass:UILabel.class] || ![b isKindOfClass:UILabel.class] || !slider) { [self restoreClock]; return; }
    UISlider *nativeSlider = [slider isKindOfClass:UISlider.class] ? (UISlider *)slider : nil;
    if (nativeSlider.isTracking) { [self restoreClock]; return; }
    if (!_clockView) {
        _clockView = [UIView new]; _clockView.userInteractionEnabled = NO;
        _clockBar = [UIView new]; _clockFill = [UIView new]; _elapsed = [UILabel new]; _remaining = [UILabel new];
        [_clockView addSubview:_clockBar]; [_clockBar addSubview:_clockFill];
        [_clockView addSubview:_elapsed]; [_clockView addSubview:_remaining];
        _clockMask = [CALayer layer];
    }
    if (_clockView.superview != parent) [parent insertSubview:_clockView aboveSubview:host];
    _clockView.frame = [host convertRect:host.bounds toView:parent];
    _elapsed.frame = [a convertRect:a.bounds toView:_clockView]; _remaining.frame = [b convertRect:b.bounds toView:_clockView];
    _elapsed.font = a.font; _remaining.font = b.font;
    _elapsed.textColor = a.textColor; _remaining.textColor = b.textColor;
    _elapsed.textAlignment = a.textAlignment; _remaining.textAlignment = b.textAlignment;
    double position = SGPresentationClockPosition(&_clock, now);
    NSInteger elapsed = (NSInteger)position, remaining = (NSInteger)ceil(_clock.duration-position);
    _elapsed.text = [NSString stringWithFormat:@"%ld:%02ld",(long)(elapsed/60),(long)(elapsed%60)];
    _remaining.text = [NSString stringWithFormat:@"-%ld:%02ld",(long)(remaining/60),(long)(remaining%60)];
    CGRect elapsedFrame = _elapsed.frame, remainingFrame = _remaining.frame;
    elapsedFrame.size.width = MAX(elapsedFrame.size.width, ceil([_elapsed sizeThatFits:CGSizeMake(CGFLOAT_MAX, elapsedFrame.size.height)].width) + 2);
    CGFloat remainingWidth = MAX(remainingFrame.size.width, ceil([_remaining sizeThatFits:CGSizeMake(CGFLOAT_MAX, remainingFrame.size.height)].width) + 2);
    remainingFrame.origin.x = CGRectGetMaxX(remainingFrame) - remainingWidth;
    remainingFrame.size.width = remainingWidth;
    _elapsed.frame = elapsedFrame;
    _remaining.frame = remainingFrame;
    CGRect track = nativeSlider ? [nativeSlider trackRectForBounds:slider.bounds] :
        CGRectMake(0, CGRectGetMidY(slider.bounds)-3.5, CGRectGetWidth(slider.bounds), 7);
    CGRect bar = [slider convertRect:track toView:_clockView];
    _clockBar.frame = bar; _clockBar.backgroundColor = nativeSlider.maximumTrackTintColor ?: [UIColor colorWithWhite:1 alpha:.3];
    _clockBar.layer.cornerRadius = bar.size.height/2; _clockBar.clipsToBounds = YES;
    _clockFill.backgroundColor = nativeSlider.minimumTrackTintColor ?: UIColor.whiteColor;
    _clockFill.frame = CGRectMake(0,0,bar.size.width*position/_clock.duration,bar.size.height);
    if (host.layer.mask != _clockMask) { _previousMask = host.layer.mask; host.layer.mask = _clockMask; }
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    _label.font = SGRFont(UIFontTextStyleCaption2, UIFontWeightSemibold, UIContentSizeCategoryLarge);
    _label.textColor = _state == 2 ? SGRPrimary() : SGRSecondary();
    if (_durationHost) [self placeInHost:_durationHost];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [_timer invalidate]; _timer = nil;
    [NSNotificationCenter.defaultCenter removeObserver:self name:SGAutoDJPlayerMixPresentationDidChangeNotification object:nil];
    if (self.window) {
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(presentationChanged:)
            name:SGAutoDJPlayerMixPresentationDidChangeNotification object:nil];
        __weak typeof(self) weak = self;
        _timer = [NSTimer scheduledTimerWithTimeInterval:.2 repeats:YES block:^(NSTimer *timer) {
            (void)timer; [weak refresh];
        }];
        _timer.tolerance = .04;
    } else {
        [self restoreClock];
        [self showState:0];
    }
}

- (void)presentationChanged:(__unused NSNotification *)notification { [self refresh]; }

- (BOOL)isOnscreen {
    if (!self.window || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return NO;
    for (UIView *v = self.superview; v; v = v.superview) if (v.hidden || v.alpha < .01) return NO;
    return CGRectIntersectsRect([self convertRect:self.bounds toView:self.window], self.window.bounds);
}

- (void)refresh {
    if (!_durationHost.window) {
        [self restoreClock];
        [self showState:0];
        // The first duration layout can precede attachment of the player. Stay
        // with its container so UIKit delivers didMoveToWindow on presentation.
        // A replaced duration host, on the other hand, no longer owns this row.
        if (!_durationHost || self.superview != _durationHost.superview) [self removeFromSuperview];
        return;
    }
    if (![self updatePlacement]) {
        if (SGAutoDJPlayerHeldOutgoingURI().length && _clockView.superview) {
            [self showState:SGAutoDJPlayerMixPresentationState()];
            return;
        }
        [self restoreClock];
        [self showState:0];
        return;
    }
    if (![self isOnscreen]) { [self restoreClock]; [self showState:0]; return; }
    BOOL releasingClock = _clockView.superview && !SGAutoDJPlayerHeldOutgoingURI().length &&
        ![SGURIString(SGPlayerState().track.URI) isEqualToString:_clockURI];
    UIView *outgoingClock = releasingClock && !SGRReduceMotion() ? [_clockView snapshotViewAfterScreenUpdates:NO] : nil;
    if (outgoingClock) {
        outgoingClock.frame = _clockView.frame;
        outgoingClock.userInteractionEnabled = NO;
        [_clockView.superview insertSubview:outgoingClock aboveSubview:_clockView];
    }
    [self refreshClock];
    if (outgoingClock) [UIView animateWithDuration:SGRCrossfade animations:^{
        outgoingClock.alpha = 0;
    } completion:^(__unused BOOL finished) {
        [outgoingClock removeFromSuperview];
    }];
#if SG_DRIVER
    sg_lastPlayerMixingView=self;
#endif
    NSInteger state = SGAutoDJPlayerMixPresentationState();
    [self showState:state];
    if (state && self.window && !self.hidden && (self.layer.presentationLayer ?: self.layer).opacity >= .8 &&
        SGAutoDJPortableHost()) SGAutoDJReportStage(@"badge",state==2 ? @"Mixing" : @"Auto mix");
    if (state == 2 && (self.layer.presentationLayer ?: self.layer).opacity >= .8)
        SGAutoDJPlayerMixingPresentationObserved();
    [self updatePulse];
}

- (void)updatePulse {
    static char sliderKey;
    UIView *slider = SGRFindByIdentifier(_durationHost, @"SPTNowPlayingSliderV2", &sliderKey);
    CALayer *target = _state == 2 && !SGRReduceMotion() ?
        (_clockView.superview ? _clockFill.layer : slider.layer) : nil;
    if (_pulseLayer == target) return;
    [_pulseLayer removeAnimationForKey:@"coviMixPulse"];
    _pulseLayer = target;
    if (!target) return;
    CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
    pulse.fromValue = @1;
    pulse.toValue = @0.88;
    pulse.duration = .9;
    pulse.autoreverses = YES;
    pulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    pulse.repeatCount = HUGE_VALF;
    [target addAnimation:pulse forKey:@"coviMixPulse"];
}

- (void)showState:(NSInteger)state {
    if (state < 0 || state > 2) state = 0;
    if (_state == state) return;
    _state = state;
    [self updatePulse];
    BOOL visible = state != 0;
    if (visible) _label.text = state == 2 ? @"Mixing" : @"Auto mix";
    _label.textColor = state == 2 ? SGRPrimary() : SGRSecondary();
    self.accessibilityLabel = _label.text;
    self.accessibilityElementsHidden = !visible;
    self.isAccessibilityElement = visible;
    if (SGRReduceMotion()) {
        self.alpha = visible ? 1 : 0;
        return;
    }
    [UIView animateWithDuration:visible ? .18 : .15 delay:0
        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
        animations:^{ self.alpha = visible ? 1 : 0; } completion:nil];
}

- (void)placeInHost:(UIView *)host {
    _durationHost = host;
    if (self.superview != host.superview && host.superview) [host.superview addSubview:self];
    [self refresh];
}

- (BOOL)updatePlacement {
    UIView *host = _durationHost;
    UIWindow *window = host.window;
    UIView *container = host.superview;
    if (!window || !container || !SGShownUnder(host, nil)) return NO;
    static char takeKey, remainingKey;
    UIView *taken = SGRFindByIdentifier(host, @"now-playing-time-take-label-internal", &takeKey);
    UIView *remaining = SGRFindByIdentifier(host, @"now-playing-time-remaning-label-internal", &remainingKey);
    if (!taken || !remaining || !SGShownUnder(taken, host) || !SGShownUnder(remaining, host)) return NO;
    // Reference layout moves the duration unit after native layout. Recompute
    // from the rendered positions in the window so a sibling follows that move.
    CGRect a = [taken convertRect:taken.bounds toView:window], b = [remaining convertRect:remaining.bounds toView:window];
    if (CGRectIsEmpty(a) || CGRectIsEmpty(b) || !CGRectIntersectsRect(window.bounds,a) ||
        !CGRectIntersectsRect(window.bounds,b)) return NO;
    static char sliderKey, playKey;
    UIView *slider = SGRFindByIdentifier(host, @"SPTNowPlayingSliderV2", &sliderKey);
    if (!slider) return NO;
    CGRect timeline = [slider convertRect:slider.bounds toView:window];
    CGFloat width = ceil([@"Auto mix" sizeWithAttributes:@{NSFontAttributeName:_label.font}].width) + 12;
    CGFloat height = ceil(_label.font.lineHeight);
    CGFloat rowMiddle = (CGRectGetMidY(a) + CGRectGetMidY(b)) / 2;
    CGFloat top = round(MAX(CGRectGetMaxY(a), CGRectGetMaxY(b)) + 1);
    UIView *play = SGRFindByIdentifier(container, @"SPTNowPlayingPlayButton", &playKey);
    if (play && SGShownUnder(play, container) &&
        top + height > CGRectGetMinY([play convertRect:play.bounds toView:window])) {
        top = round(rowMiddle - height / 2);
    }
    // The slider's midpoint stays put as either time value changes width.
    CGRect frame = CGRectMake(round(CGRectGetMidX(timeline) - width / 2), top, width, height);
    if (CGRectIntersectsRect(frame, a) || CGRectIntersectsRect(frame, b)) return NO;
    if (!CGRectContainsRect(window.bounds,frame)) return NO;
    frame = [container convertRect:frame fromView:window];
    if (container.clipsToBounds && !CGRectContainsRect(container.bounds,frame)) return NO;
    if (self.superview != container) [container addSubview:self];
    if (!CGRectEqualToRect(self.frame,frame)) self.frame = frame;
    return YES;
}

#if SG_DRIVER
- (NSDictionary *)displayDiagnostics {
    CALayer *displayedLayer = self.layer.presentationLayer ?: self.layer;
    BOOL visible = [self isOnscreen] && displayedLayer.opacity >= .8;
    static char remainingKey;
    UILabel *nativeRemaining = (UILabel *)SGRFindByIdentifier(_durationHost, @"now-playing-time-remaning-label-internal", &remainingKey);
    static char elapsedKey;
    UILabel *nativeElapsed = (UILabel *)SGRFindByIdentifier(_durationHost, @"now-playing-time-take-label-internal", &elapsedKey);
    NSString *elapsed = _clockView.superview ? _elapsed.text : nativeElapsed.text;
    NSString *remaining = _clockView.superview ? _remaining.text : nativeRemaining.text;
    CGRect badgeFrame = visible ? [self convertRect:self.bounds toView:self.window] : CGRectZero;
    return @{@"badgeVisible":@(visible), @"badgeText":visible ? (_label.text ?: @"") : @"",
        @"elapsedTimeText": elapsed ?: @"", @"remainingTimeText": remaining ?: @"",
        @"badgeX": @(CGRectGetMidX(badgeFrame)), @"badgeY": @(CGRectGetMidY(badgeFrame))};
}
#endif

- (void)layoutSubviews {
    [super layoutSubviews];
    _label.frame = self.bounds;
    _label.textAlignment = NSTextAlignmentCenter;
}
@end

#if SG_DRIVER
NSDictionary *SGRPlayerMixBadgeDiagnostics(void) {
    return [sg_lastPlayerMixingView displayDiagnostics] ?: @{@"badgeVisible":@NO,@"badgeText":@""};
}
#endif

static char mixingViewKey;
%hook _TtC20NowPlaying_ModesImpl19DurationElementUnit
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *host = ((UIViewController *)self).viewIfLoaded;
    if (!host) return;
    SGRPlayerMixingView *view = objc_getAssociatedObject(host, &mixingViewKey);
    if (!view) {
        view = [[SGRPlayerMixingView alloc] initWithFrame:CGRectZero];
        objc_setAssociatedObject(host, &mixingViewKey, view, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [view placeInHost:host];
}
%end

// The player state observer reports positions too late to distinguish a user
// seek from a transient loading position. Mark the command at its source and
// let the next accepted sample re-anchor the displayed clock.
%hook SPTEsperantoPlayer
- (id)seekTo:(double)position relative:(long long)relative options:(id)options creatorTimestampPositionMs:(double)creator {
    if (relative == 0 && isfinite(position) && position >= 0) {
        os_unfair_lock_lock(&sg_clockSeekLock);
        sg_clockSeekTarget = position;
        sg_clockSeekOccurrence = sg_clockLiveOccurrence;
        sg_clockSeekExpiresAt = CACurrentMediaTime() + 5.;
        os_unfair_lock_unlock(&sg_clockSeekLock);
    }
    return %orig;
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    SGRequireClasses(@[@"_TtC20NowPlaying_ModesImpl19DurationElementUnit", @"SPTEsperantoPlayer"]);
}
