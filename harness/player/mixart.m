// Simulate native queue promotion and AutoDJ's later presentation handoff.
// Only the timeline is scripted. Both clips go through the real store, poster
// decoder, motion follower, player views and carousel mask. Supply any local
// playable MP4 through HARNESS_CANVAS_FILE as for the motion scenario.
#import <AVFoundation/AVFoundation.h>
#import <unistd.h>
#import "Shared/AutoMix/StreamingAutoDJ.h"
#import "Shared/AnimatedArtwork/AnimatedArtwork.h"
#import "Redesigned/Kit/SGRBridges.h"
#import "Redesigned/Kit/SGRField.h"
#import "Redesigned/Kit/SGRRestyle.h"
#import "Redesigned/Kit/SGRTokens.h"
#import "Redesigned/Player/Player.h"

extern void SGRHarnessSetTrack(NSString *uri, NSString *imageURI, BOOL paused);
extern void SGRHarnessMixState(NSInteger state, NSString *held, NSString *nativeTrack, NSString *image);

// Only the hosts are synthetic. The method under test comes from PlayerMixing.x.
@interface SGRHarnessPulse : UIView
- (void)checkPulse:(void (^)(BOOL, NSString *))check;
@end

@implementation SGRHarnessPulse {
    NSInteger _state;
    __weak UIView *_durationHost;
    UIView *_clockView, *_clockBar, *_clockFill;
    CALayer *_pulseLayer, *_pulseClip;
}
#include "mix-pulse.inc"

- (void)checkPulse:(void (^)(BOOL, NSString *))check {
    _durationHost = self;
    UISlider *slider = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 240, 44)];
    slider.value = 0.5;
    slider.tintColor = UIColor.greenColor;
    slider.accessibilityIdentifier = @"SPTNowPlayingSliderV2";
    [self addSubview:slider];
    _clockView = [[UIView alloc] initWithFrame:slider.frame];
    _clockBar = [[UIView alloc] initWithFrame:CGRectMake(0, 16, 240, 6)];
    _clockFill = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 160, 6)];
    [self addSubview:_clockView];
    [_clockView addSubview:_clockBar];
    [_clockBar addSubview:_clockFill];
    _state = 1;
    [self updatePulse];
    check(!_pulseClip && !_pulseLayer, @"a prepared mix does not glow");
    _state = 2;
    [self updatePulse];
    CALayer *glow = _pulseLayer;
    check(glow && _pulseClip.superlayer == _clockView.layer && [glow animationForKey:@"coviMixPulse"] &&
          CGColorEqualToColor(glow.shadowColor, UIColor.whiteColor.CGColor) &&
          CGColorEqualToColor(glow.backgroundColor, UIColor.whiteColor.CGColor) &&
          _pulseClip.bounds.size.width == 160, @"white fill and halo on the outgoing clock");
    [_clockView removeFromSuperview];
    [self updatePulse];
    CGFloat width = [slider trackRectForBounds:slider.bounds].size.width * slider.value;
    check(_pulseLayer == glow && _pulseClip.superlayer == slider.layer &&
          fabs(_pulseClip.bounds.size.width - width) < .01 && glow.shadowOpacity > 0 &&
          CGColorEqualToColor(glow.shadowColor, UIColor.whiteColor.CGColor),
          @"same white glow on the incoming slider up to its played edge");
    _state = 0;
    [self updatePulse];
    check(!_pulseLayer && !_pulseClip && ![glow animationForKey:@"coviMixPulse"], @"glow retired when the mix ends");
}
@end

static void after(NSTimeInterval seconds, dispatch_block_t block) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}

static UIImageView *overlayOn(UIView *covers) {
    for (UIView *view in covers.superview.subviews)
        if ([view isKindOfClass:UIImageView.class]) return (UIImageView *)view;
    return nil;
}

static UIView *clipView(void) {
    for (UIView *view in SGRPlayerField().subviews.reverseObjectEnumerator)
        if ([view isKindOfClass:NSClassFromString(@"SGRPlayerMotionView")]) return view;
    return nil;
}

void SGRHarnessRunMixArtwork(UIView *covers, UIView *tilt, NSString *imageB, NSString *imageC) {
    __block NSUInteger checks = 0, failures = 0;
    void (^check)(BOOL, NSString *) = ^(BOOL ok, NSString *step) {
        checks++;
        if (!ok) failures++;
        NSLog(@"[harness] mixart %@ -- %@", step, ok ? @"ok" : @"WRONG");
    };
    NSString *a = @"spotify:track:harnessA", *b = @"spotify:track:harnessB", *c = @"spotify:track:harnessC";
    NSString *urlB = [NSString stringWithFormat:@"https://canvas.harness/mix-b-%d.mp4", getpid()];
    NSString *urlC = [NSString stringWithFormat:@"https://canvas.harness/mix-c-%d.mp4", getpid()];
    __block NSURL *fileB, *fileC;
    SGMotionFile([NSURL URLWithString:urlB], NO, ^(NSURL *file) { fileB = file; });
    SGMotionFile([NSURL URLWithString:urlC], NO, ^(NSURL *file) { fileC = file; });

    after(2, ^{
        SGRHarnessPulse *pulse = [SGRHarnessPulse new];
        [covers.window addSubview:pulse];
        [pulse checkPulse:check];
        [pulse removeFromSuperview];
        NSString *uri = nil;
        UIImage *picture = SGRNowPlayingArtwork(&uri, NULL);
        check([uri isEqual:a] && picture && !SGRPlayerCoverReplaced() && fileB && fileC, @"A on a card, two cached clips");
        setenv("HARNESS_CANVAS", urlB.UTF8String, 1);
        SGRHarnessMixState(2, a, b, imageB);
        UIImageView *overlay = overlayOn(covers);
        check(overlay && overlay.image == picture && !overlay.userInteractionEnabled, @"A held over B's cell");
        tilt.hidden = YES;
        SGRHarnessMixState(2, a, nil, nil);
        check(overlay && overlayOn(covers) == overlay && overlay.window, @"held through cell reuse");
        tilt.hidden = NO;
        SGRHarnessMixState(2, a, nil, nil);
    });
    after(3, ^{
        check(!SGRPlayerMotionShowing() && overlayOn(covers) && !covers.layer.mask, @"cached B did not replace A early");
        SGRHarnessMixState(2, nil, nil, nil);
    });

    __block UIView *outgoing;
    __block CALayer *mask;
    __block NSUInteger changes = 0;
    __block BOOL seamless = NO;
    __block id token;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    after(4.5, ^{
        outgoing = clipView();
        mask = covers.layer.mask;
        AVPlayerLayer *video = [outgoing valueForKey:@"_clip"];
        check([SGRPlayerMotionClip(NULL) isEqual:fileB] && video.readyForDisplay && SGRPlayerField().covered &&
              mask && mask.opacity == 0 && !overlayOn(covers), @"B decoded, A retired");
        token = [center addObserverForName:SGRPlayerMotionDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            changes++;
            UIImage *poster = nil;
            NSURL *file = SGRPlayerMotionClip(&poster);
            UIView *oldPicture = [outgoing valueForKey:@"_picture"];
            seamless = [file isEqual:fileC] && poster.CGImage && clipView() != outgoing &&
                outgoing.window && oldPicture.alpha == 1 && SGRPlayerField().covered &&
                covers.layer.mask == mask && mask.opacity == 0;
        }];
        setenv("HARNESS_CANVAS", urlC.UTF8String, 1);
        SGRHarnessMixState(2, b, c, imageC);
    });
    after(5.5, ^{
        check(!changes && clipView() == outgoing && SGRPlayerField().covered, @"B continued playing during native promotion");
        SGRHarnessMixState(2, nil, nil, nil);
    });
    after(7, ^{
        [center removeObserver:token];
        check(changes == 1 && seamless, @"one change with C's poster over opaque B, same mask throughout");
        AVPlayerLayer *video = [clipView() valueForKey:@"_clip"];
        check(video.readyForDisplay && !outgoing.superview && [SGRPlayerMotionClip(NULL) isEqual:fileC],
              @"C decoded, B retired");
        // Begin a cached poster read, then immediately defer the following track.
        // The old read completes asynchronously after the new hold has started.
        setenv("HARNESS_CANVAS", urlB.UTF8String, 1);
        SGRHarnessMixState(0, nil, @"spotify:track:harnessD", imageB);
        unsetenv("HARNESS_CANVAS");
        SGRHarnessMixState(2, @"spotify:track:harnessD", @"spotify:track:harnessE", imageC);
    });
    after(8, ^{
        check(!SGRPlayerMotionShowing(), @"D's stale poster never started a video");
        SGRHarnessMixState(0, nil, nil, nil);
    });
    after(9, ^{
        // The first second includes the image download, its dissolve and
        // suppression of the sliding cell. No old image can still be visible.
        NSString *uri = nil;
        UIImage *current = SGRNowPlayingArtwork(&uri, NULL);
        UIImageView *card = overlayOn(covers);
        check(!clipView() && !covers.layer.mask && [uri isEqual:@"spotify:track:harnessE"] &&
              current && (!card || card.image == current), @"current still replaces video within one second");
    });
    after(9.85, ^{
        check(!clipView() && !overlayOn(covers) && !covers.layer.mask && ![covers.layer animationForKey:@"covi.mix.carousel"],
              @"ordinary card restored after overlap");
        // A plain cover must also span the automatic carousel's empty
        // placeholder and slide. Hold A until an image tagged for B arrives.
        NSString *e = @"spotify:track:harnessE";
        SGRHarnessMixState(1, e, @"spotify:track:harnessF", imageB);
        check(overlayOn(covers) && [covers.layer animationForKey:@"covi.mix.carousel"] &&
              covers.alpha == 1 && !covers.layer.mask, @"carousel hidden without touching its alpha or Canvas mask");
        SGRHarnessMixState(0, nil, nil, nil);
        check(overlayOn(covers) && [covers.layer animationForKey:@"covi.mix.carousel"],
              @"no native placeholder during the release");
        // Measure from the actual start of this handoff. Queued timers
        // from app launch can fire together when the simulator is busy.
        after(.42, ^{
            NSString *uri = nil;
            UIImage *second = SGRNowPlayingArtwork(&uri, NULL);
            check([uri isEqual:@"spotify:track:harnessF"] && second && overlayOn(covers).image == second,
                  @"fresh card crosses straight to the incoming image");
        });
        after(1.70, ^{
            check(!overlayOn(covers) && ![covers.layer animationForKey:@"covi.mix.carousel"],
                  @"carousel restored after native slide");
            SGRHarnessMixState(1, @"spotify:track:harnessF", @"spotify:track:harnessG", imageC);
            SGRHarnessMixState(0, nil, nil, nil);
            SGRHarnessMixState(0, nil, @"spotify:track:harnessH", imageB);
            check(!overlayOn(covers) && ![covers.layer animationForKey:@"covi.mix.carousel"],
                  @"a skip cancels the previous cover and its carousel mask");
        });
        after(3.30, ^{
            check(!overlayOn(covers) && ![covers.layer animationForKey:@"covi.mix.carousel"],
                  @"old timers cannot bring back a skipped card");
            SGRHarnessMixState(1, @"spotify:track:harnessH", @"spotify:track:harnessI", imageC);
            check(overlayOn(covers) && [covers.layer animationForKey:@"covi.mix.carousel"],
                  @"new hold after skip starts normally");
            SGRHarnessSetTrack(@"spotify:track:harnessI", imageC, YES);
            check(!overlayOn(covers) && ![covers.layer animationForKey:@"covi.mix.carousel"],
                  @"pause releases both the card and the carousel");
            SGRHarnessMixState(0, nil, nil, nil);
            NSLog(@"[harness] mixart checks: %lu of %lu right -- %@", (unsigned long)(checks - failures),
                  (unsigned long)checks, failures ? @"FAIL" : @"PASS");
        });
    });
}
