// Display the shared prepared and audible states in Spotify’s native duration row.
#import "Core/SGCore.h"
#import "Shared/AutoMix/AutoMix.h"

#import "Shared/AutoMix/StreamingAutoDJ.h"


static UIView *nativeMixingFind(UIView *host, NSString *identifier, void *key) {
    (void)key;__block UIView *found=nil;SGForEachView(host,^(UIView *view){if(!found&&[view.accessibilityIdentifier isEqual:identifier])found=view;});return found;
}

@interface SGNativePlayerMixingView : UIView
- (void)placeInHost:(UIView *)host;
@end

@implementation SGNativePlayerMixingView {
    UILabel *_label;
    NSArray<CALayer *> *_bars;
    NSTimer *_timer;
    NSInteger _state;
    BOOL _hasRoom, _animating;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        self.isAccessibilityElement = YES;
        self.accessibilityIdentifier = @"vitrine.player.mixing";
        self.accessibilityLabel = SGL(@"Mixing");
        self.accessibilityElementsHidden = YES;
        self.alpha = 0;
        _label = [UILabel new];
        _label.text = SGL(@"Mixing");
        _label.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
        _label.textColor = UIColor.secondaryLabelColor;
        _label.isAccessibilityElement = NO;
        [self addSubview:_label];
        NSMutableArray *bars = [NSMutableArray new];
        for (NSUInteger i = 0; i < 5; ++i) {
            CALayer *bar = [CALayer layer];
            bar.cornerRadius = 1;
            bar.backgroundColor = UIColor.secondaryLabelColor.CGColor;
            [self.layer addSublayer:bar];
            [bars addObject:bar];
        }
        _bars = bars;
    }
    return self;
}

- (void)dealloc { [_timer invalidate]; }

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    _label.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    if (self.superview) [self placeInHost:self.superview];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [_timer invalidate]; _timer = nil;
    [NSNotificationCenter.defaultCenter removeObserver:self name:UIApplicationDidBecomeActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self name:UIApplicationWillResignActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self name:SGAutoDJPlayerMixPresentationDidChangeNotification object:nil];
    if (self.window) {
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(presentationChanged:)
            name:SGAutoDJPlayerMixPresentationDidChangeNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(presentationChanged:)
            name:UIApplicationDidBecomeActiveNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(suspendTimer:)
            name:UIApplicationWillResignActiveNotification object:nil];
        [self refresh];
    } else {
        [self showState:0];
    }
}

- (BOOL)isOnscreen {
    if (!self.window || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return NO;
    for (UIView *v = self.superview; v; v = v.superview) if (v.hidden || v.alpha < .01) return NO;
    return CGRectIntersectsRect([self convertRect:self.bounds toView:self.window], self.window.bounds);
}

- (void)suspendTimer:(__unused NSNotification *)notification {
    [_timer invalidate];
    _timer = nil;
}

- (void)updateTimer {
    if (_timer || !self.window || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    __weak typeof(self) weak = self;
    // repeats: the timeline can change between player updates; ends offscreen, in the background or with AutoDJ off
    _timer = [NSTimer timerWithTimeInterval:.2 repeats:YES block:^(NSTimer *timer) {
        [weak refresh];
    }];
    _timer.tolerance = .03;
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
}

- (void)presentationChanged:(__unused NSNotification *)notification { [self refresh]; }

- (void)refresh {
    if (!SGFlag(SGKeyAutoMix, NO)) {
        [self suspendTimer:nil];
        [self showState:0];
        return;
    }
    [self updateTimer];
    if (!_hasRoom && self.superview && self.window) {
        [self placeInHost:self.superview];
        return;
    }
    [self showState:(_hasRoom && [self isOnscreen]) ? SGAutoDJPlayerBadgeState() : 0];
}

- (void)showState:(NSInteger)state {
    BOOL mixing = state == 2;
    if (mixing && _state == 2 && (self.layer.presentationLayer ?: self.layer).opacity >= .8)
        SGAutoDJPlayerMixingPresentationObserved();
    BOOL moving = mixing && !UIAccessibilityIsReduceMotionEnabled();
    if (moving != _animating) {
        _animating = moving;
        for (NSUInteger i = 0; i < _bars.count; ++i) {
            CALayer *bar = _bars[i];
            [bar removeAnimationForKey:@"mixing"];
            if (moving) {
                CAKeyframeAnimation *wave = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.y"];
                wave.values = @[@.3, @.75, @.45, @1, @.55, @.3];
                wave.keyTimes = @[@0, @.2, @.4, @.6, @.8, @1];
                wave.duration = 1.15;
                wave.beginTime = CACurrentMediaTime() - i * .16;
                wave.repeatCount = HUGE_VALF;
                wave.calculationMode = kCAAnimationCubic;
                [bar addAnimation:wave forKey:@"mixing"];
            }
        }
    }
    // Interactive dismissal can restore an old alpha without changing the pair.
    if (_state == state) {
        CGFloat expected = state ? 1 : 0;
        if (self.alpha != expected) {
            [self.layer removeAnimationForKey:@"opacity"];
            [UIView performWithoutAnimation:^{ self.alpha = expected; }];
        }
        return;
    }
    _state = state;
    BOOL visible = state != 0;
    if (visible) _label.text = mixing ? SGL(@"Mixing") : SGL(@"Auto mix");
    self.accessibilityLabel = _label.text;
    self.accessibilityElementsHidden = !visible;
    self.isAccessibilityElement = visible;
    [UIView animateWithDuration:visible ? .2 : .15 delay:0
        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
        animations:^{ self.alpha = visible ? 1 : 0; } completion:nil];
}

- (void)placeInHost:(UIView *)host {
    static char takeKey, remainingKey;
    UIView *taken = nativeMixingFind(host, @"now-playing-time-take-label-internal", &takeKey);
    UIView *remaining = nativeMixingFind(host, @"now-playing-time-remaning-label-internal", &remainingKey);
    BOOL hadRoom = _hasRoom;
    _hasRoom = NO;
    if (!taken || !remaining || !taken.bounds.size.height || !remaining.bounds.size.height) { [self showState:0]; return; }
    // Spotify owns this row's palette, including dark playback screens while
    // the system is light. Match its elapsed time on every theme/layout change.
    UIColor *ink = [taken isKindOfClass:UILabel.class] ? ((UILabel *)taken).textColor : nil;
    if (!ink && [remaining isKindOfClass:UILabel.class]) ink = ((UILabel *)remaining).textColor;
    ink = [ink ?: UIColor.whiteColor resolvedColorWithTraitCollection:host.traitCollection];
    _label.textColor = ink;
    for (CALayer *bar in _bars) bar.backgroundColor = ink.CGColor;
    CGRect a = [taken convertRect:taken.bounds toView:host], b = [remaining convertRect:remaining.bounds toView:host];
    CGRect left = CGRectGetMidX(a) < CGRectGetMidX(b) ? a : b;
    CGRect right = CGRectGetMidX(a) < CGRectGetMidX(b) ? b : a;
    CGSize text = [SGL(@"Auto mix") sizeWithAttributes:@{NSFontAttributeName:_label.font}];
    text.width = MAX(text.width, [SGL(@"Mixing") sizeWithAttributes:@{NSFontAttributeName:_label.font}].width);
    CGFloat width = ceil(text.width) + 24, height = MAX(16, ceil(text.height));
    CGFloat gap = CGRectGetMinX(right) - CGRectGetMaxX(left);
    if (gap < width + 16) { [self showState:0]; return; }
    _hasRoom = YES;
    CGRect frame = CGRectMake(round((CGRectGetMaxX(left) + CGRectGetMinX(right) - width) / 2),
        round((CGRectGetMidY(a) + CGRectGetMidY(b) - height) / 2), width, height);
    BOOL moved = !CGRectEqualToRect(self.frame, frame);
    if (moved) { self.frame = frame; [self setNeedsLayout]; }
    if (moved || !hadRoom) [self refresh];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    _label.frame = CGRectMake(rtl ? 0 : 24, 0, self.bounds.size.width - 24, self.bounds.size.height);
    CGFloat x = rtl ? self.bounds.size.width - 17 : 0;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    for (NSUInteger i = 0; i < _bars.count; ++i) {
        CALayer *bar = _bars[i];
        bar.bounds = CGRectMake(0, 0, 2, 12);
        bar.position = CGPointMake(x + i * 3.5 + 1, CGRectGetMidY(self.bounds));
        if (!_animating) bar.transform = CATransform3DMakeScale(1, .35 + .12 * (i % 3), 1);
    }
    [CATransaction commit];
}
@end

static char mixingViewKey;
%hook _TtC20NowPlaying_ModesImpl19DurationElementUnit
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    UIView *host = ((UIViewController *)self).viewIfLoaded;
    if (host) [host setNeedsLayout];
}
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *host = ((UIViewController *)self).viewIfLoaded;
    if (!host) return;
    SGNativePlayerMixingView *view = objc_getAssociatedObject(host, &mixingViewKey);
    if (!view && !SGFlag(SGKeyAutoMix, NO)) return;
    if (!view) {
        view = [[SGNativePlayerMixingView alloc] initWithFrame:CGRectZero];
        objc_setAssociatedObject(host, &mixingViewKey, view, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [host addSubview:view];
    }
    [view placeInHost:host];
}
%end

%ctor {
    if (!SGNativeUI()) return;
    %init;
    SGRequireClasses(@[@"_TtC20NowPlaying_ModesImpl19DurationElementUnit"]);
}
