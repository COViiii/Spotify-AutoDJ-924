#import "Shared/Sing/SGSingVocalActivity.h"
// AutoDJ shares the row between the times with the quality and chorus controls.
// A long press opens live options bound to this pair of tracks.
#import "Core/SGCore.h"
#import "Shared/AutoMix/AutoMix.h"
#import "Core/SGGlass.h"
#import "Shared/AutoMix/SGAutoDJTaste.h"
#import "Shared/AutoMix/SGAutoDJClubOrder.h"
#import "Player.h"
#import "PlayerChip.h"
#import "SGRMixNowGesture.h"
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

@interface SGRPlayerMixingView : UIControl <UIDocumentInteractionControllerDelegate>
@property(nonatomic,strong) UIDocumentInteractionController *mixPreview;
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
static BOOL sg_incomingWasLoading;
static NSString *sg_durationOccurrence;
static double sg_incomingSourceDuration;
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
    CALayer *_pulseLayer, *_pulseClip;
    CFTimeInterval _lastPlacedAt;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        UILongPressGestureRecognizer *press=[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(openMixMenu:)];
        press.minimumPressDuration=.42;
        [self addGestureRecognizer:press];
        self.isAccessibilityElement = YES;
        self.accessibilityIdentifier = @"vitrine.player.mixing";
        self.accessibilityTraits = UIAccessibilityTraitButton;
        self.accessibilityHint = SGL(@"AutoDJ");
        self.accessibilityLabel = SGL(@"Auto mix");
        self.accessibilityElementsHidden = YES;
        self.alpha = 0;
        _label = [UILabel new];
        _label.text = SGL(@"Auto mix");
        _label.font = SGRFont(UIFontTextStyleCaption2, UIFontWeightSemibold, UIContentSizeCategoryLarge);
        _label.textColor = SGRSecondary();
        SGRChipStyle(self);
        _label.isAccessibilityElement = NO;
        [self addSubview:_label];
    }
    return self;
}

- (UIViewController *)documentInteractionControllerViewControllerForPreview:(UIDocumentInteractionController *)controller {
    UIViewController *owner=self.window.rootViewController;
    while (owner.presentedViewController) owner=owner.presentedViewController;
    return owner;
}
- (void)documentInteractionControllerDidEndPreview:(UIDocumentInteractionController *)controller {
    if (controller.URL) [NSFileManager.defaultManager removeItemAtURL:controller.URL error:NULL];
    if (self.mixPreview==controller) self.mixPreview=nil;
}
- (void)showMixOptions:(NSArray<NSString *> *)options title:(NSString *)title detail:(NSString *)detail
        selected:(NSString *)selected owner:(UIViewController *)owner apply:(void (^)(NSString *))apply {
    if (!self.window || !owner.view.window) return;
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:SGL(title) message:detail
        preferredStyle:UIAlertControllerStyleActionSheet];
    sheet.popoverPresentationController.sourceView=self;
    sheet.popoverPresentationController.sourceRect=self.bounds;
    for (NSString *option in options) {
        NSString *label=[option isEqual:selected] ? [@"✓  " stringByAppendingString:SGL(option)] : SGL(option);
        [sheet addAction:[UIAlertAction actionWithTitle:label style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) {
            apply(option);
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:SGL(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    SGPresentDark(sheet);
    [owner presentViewController:sheet animated:YES completion:nil];
}

- (BOOL)accessibilityActivate {
    if (!_state || !self.window) return NO;
    [self openMixMenu:nil];
    return YES;
}

- (void)openMixMenu:(UILongPressGestureRecognizer *)press {
    if ((press && press.state!=UIGestureRecognizerStateBegan) || !_state || !self.window) return;
    UIViewController *owner=self.window.rootViewController;
    while (owner.presentedViewController) owner=owner.presentedViewController;
    if (!owner || owner.isBeingDismissed || [owner isKindOfClass:UIAlertController.class]) return;
    NSUserDefaults *prefs=NSUserDefaults.standardUserDefaults;
    SPTPlayerState *active=SGPlayerState();
    SGDJExpireOccurrence(SGURIString(active.track.URI),[active.track.UID isKindOfClass:NSString.class] ? active.track.UID : nil,
        [active.playbackId isKindOfClass:NSString.class] ? active.playbackId : nil);
    NSString *selection=SGDJProfile()[@"style"];
    NSDictionary *pair=SGAutoDJReplayCandidate();
    NSString *quality=[prefs stringForKey:@"spotifyglass.autodj.lastQuality"];
    NSDictionary *next=SGAutoDJNextTransition(), *m=next[@"dj"];
    NSString *status=SGAutoDJTransitionStyleStatus();
    NSMutableString *message=[NSMutableString string];
    if ([next[@"observationOnly"] boolValue]) {
        [message appendString:SGAutoDJPlayerMixPresentationState()==2 ? SGL(@"Mixing") : SGL(@"Waiting for a confirmed mix.")];
    } else if (next) {
        double duration=[next[@"durationMs"] doubleValue]/1000./([next[@"nativeRateA"] doubleValue] ?: 1.);
        NSString *chosen=next[@"chosen"];
        if ([chosen isEqual:@"Automatic"]) chosen=SGL(@"Native blend");
        BOOL mixing=SGAutoDJPlayerMixPresentationState()==2;
        BOOL pending=mixing && ![next[@"effectRendered"] boolValue] &&
            (SGDJKind(chosen) || SGDJBusArrangement(chosen));
        [message appendFormat:@"%@ · %@ · %.1f s",pending ? SGL(@"Mixing · planned") :
            mixing ? SGL(@"Mixing") : SGL(@"Next transition"),chosen,duration];
        if ([m[@"bpmA"] doubleValue]>0 && [m[@"bpmB"] doubleValue]>0)
            [message appendFormat:@"\n%.0f → %.0f BPM",[m[@"bpmA"] doubleValue],[m[@"bpmB"] doubleValue]];
        if ([m[@"hasEnergy"] boolValue]) {
            double energy=[m[@"energy"] doubleValue];
            [message appendFormat:@"\nEnergy · %@",energy>.14 ? SGL(@"Rising") : energy<-.14 ? SGL(@"Falling") : SGL(@"Steady")];
        }
        [message appendFormat:@"\nIncoming · %@ at %.1f s",m[@"section"] ?: SGL(@"Native cue"),[next[@"startBms"] doubleValue]/1000.];
        if (next[@"stemStatus"]) [message appendFormat:@"\n%@",next[@"stemStatus"]];
    } else [message appendString:SGL(@"Waiting for a compatible pair.")];
    if (status.length) [message appendFormat:@"\n%@",status];
    if (quality.length) [message appendFormat:@"\n\nLast mix · %@",quality];
    UIAlertController *menu=[UIAlertController alertControllerWithTitle:@"AutoDJ" message:message
        preferredStyle:UIAlertControllerStyleActionSheet];
    menu.popoverPresentationController.sourceView=self;
    menu.popoverPresentationController.sourceRect=self.bounds;
    if (pair) [menu addAction:[UIAlertAction actionWithTitle:SGL(@"Mix Again") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        if (!SGAutoDJReplay(pair)) SGAutoDJReportStage(@"mixAgain",@"pair-expired");
    }]];
    __weak UIAlertController *weakSheet=menu;
    NSArray *groups=@[
        @[@"Native blends",@[@"Long Blend",@"Bass Swap",@"Vocal Handoff"]],
        @[@"Drops & rhythm",@[@"Drop Mix",@"Beat Roll",@"Fake Drop",@"Gate Chop",@"Reverse Slice"]],
        @[@"Space & filters",@[@"Echo Out",@"Reverb Out",@"Dub Delay",@"High Pass Sweep",@"Low Pass Sweep",@"Flanger",@"Pan Bounce"]],
        @[@"Turntable",@[@"Tape Stop",@"Spin Back"]],
        @[@"Vocals & layers",@[@"Mashup",@"Double Drop",@"Hook Swap",@"Acapella Bridge",@"Extended Mashup"]]
    ];
    // Both submenu levels can outlive the occurrence on which they opened.
    // Never reinterpret a delayed tap as a request for the next song.
    NSDictionary *opened=@{@"uri":SGURIString(active.track.URI) ?: @"",
        @"uid":[active.track.UID isKindOfClass:NSString.class] ? [active.track.UID copy] : @"",
        @"playback":[active.playbackId isKindOfClass:NSString.class] ? [active.playbackId copy] : @""};
    void (^applyToSong)(NSString *)=^(NSString *style) {
        SPTPlayerState *live=SGPlayerState();
        NSString *uid=[live.track.UID isKindOfClass:NSString.class] ? live.track.UID : nil;
        NSString *playback=[live.playbackId isKindOfClass:NSString.class] ? live.playbackId : nil;
        if (SGDJMatchesOccurrence(opened,SGURIString(live.track.URI),uid,playback))
            SGAutoDJSelectTransitionStyle(style);
        else SGAutoDJReportStage(@"styleChange",@"picker expired on track change");
    };
    NSString *styleTitle=[NSString stringWithFormat:@"%@ · %@", SGL(@"Style"), SGL(selection)];
    if (SGAutoDJPlayerMixPresentationState()!=2) [menu addAction:[UIAlertAction actionWithTitle:styleTitle style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [weakSheet dismissViewControllerAnimated:YES completion:^{
            NSMutableArray *titles=[NSMutableArray arrayWithObject:@"Automatic"];
            NSString *groupSelection=@"Automatic";
            for (NSArray *group in groups) {
                [titles addObject:group[0]];
                if ([group[1] containsObject:selection]) groupSelection=group[0];
            }
            [self showMixOptions:titles title:SGL(@"Transition style") detail:SGL(@"Your choice applies to this song only. The next song returns to Automatic.")
                selected:groupSelection owner:owner apply:^(NSString *category) {
                if ([category isEqual:@"Automatic"]) { applyToSong(category); return; }
                NSArray *group=groups[[titles indexOfObject:category]-1];
                NSString *details=[category isEqual:@"Vocals & layers"] ?
                    SGL(@"Uses separated vocals and backing when available. Otherwise, a live stereo mix highlights the vocal or rhythm.") :
                    SGL(@"A mix already playing will finish unchanged.");
                void (^present)(void)=^{
                    [self showMixOptions:group[1] title:category detail:details selected:selection owner:owner
                        apply:applyToSong];
                };
                if (owner.presentedViewController) [owner dismissViewControllerAnimated:YES completion:present];
                else present();
            }];
        }];
    }]];
    NSString *order=SGDJClubOrderEnabled() ? @"Club" : @"Spotify";
    [menu addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"%@ · %@",SGL(@"Autoplay order"),order]
        style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [weakSheet dismissViewControllerAnimated:YES completion:^{
            [self showMixOptions:@[@"Club",@"Spotify"] title:SGL(@"Autoplay order")
                detail:SGL(@"Club looks for a closer rhythm among upcoming Spotify recommendations. Your current mix, queue additions, albums and playlists keep their order.")
                selected:order owner:owner apply:^(NSString *value) {
                    BOOL enableClub=[value isEqual:@"Club"];
                    if (SGDJClubOrderEnabled()!=enableClub)
                        [NSUserDefaults.standardUserDefaults setBool:!enableClub forKey:SGDJClubOrderOff];
                }];
        }];
    }]];
    int intensity=(int)round(100*[(next[@"intensity"] ?: SGDJProfile()[@"intensity"]) doubleValue]);
    NSString *percent=[NSString stringWithFormat:@"%d%%",intensity];
    [menu addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"%@ · %@",SGL(@"Mix intensity"),percent] style:UIAlertActionStyleDefault
        handler:^(__unused UIAlertAction *a) {
        [weakSheet dismissViewControllerAnimated:YES completion:^{
            [self showMixOptions:@[@"25%",@"50%",@"75%",@"100%"] title:SGL(@"Mix intensity")
                detail:SGL(@"Controls added effects and vocal layers. Native fades keep their original levels.")
                selected:percent owner:owner apply:^(NSString *value){SGAutoDJSetDepth(value.floatValue/100.f);}];
        }];
    }]];
    if (next && SGAutoDJPlayerMixPresentationState()!=2) {
        [menu addAction:[UIAlertAction actionWithTitle:SGL(@"Regenerate this transition") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) {
            SGAutoDJRegenerate();
        }]];
        if ([next[@"recipeIdentity"] isKindOfClass:NSString.class] && [next[@"recipeIdentity"] length]) {
            BOOL favorite=SGDJFavorite(next[@"uri"],next[@"nextURI"])!=nil;
            [menu addAction:[UIAlertAction actionWithTitle:favorite ? SGL(@"Forget favorite") : SGL(@"Save favorite for these songs")
                style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) { SGAutoDJToggleFavorite(next); }]];
        }
    }
    NSDictionary *preview=next ?: pair;
    if (preview) [menu addAction:[UIAlertAction actionWithTitle:SGL(@"Preview with local recordings")
        style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [weakSheet dismissViewControllerAnimated:YES completion:^{
            UIAlertController *progress=[UIAlertController alertControllerWithTitle:SGL(@"Preparing preview")
                message:SGL(@"Using matching local files. Native volume and EQ curves are approximated.") preferredStyle:UIAlertControllerStyleAlert];
            __block BOOL cancelled=NO;
            [progress addAction:[UIAlertAction actionWithTitle:SGL(@"Dismiss") style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *a) { cancelled=YES; }]];
            SGPresentDark(progress);
            [owner presentViewController:progress animated:YES completion:^{
                SGSingPreviewDJ(preview,preview[@"chosen"] ?: preview[@"transitionStyle"],intensity/100.f,^(NSURL *url,NSString *reason) {
                    if (cancelled || !progress.presentingViewController) {
                        if (url) [NSFileManager.defaultManager removeItemAtURL:url error:NULL];
                        return;
                    }
                    [progress dismissViewControllerAnimated:YES completion:^{
                        if (!url) {
                            UIAlertController *error=[UIAlertController alertControllerWithTitle:SGL(@"Preview unavailable")
                                message:reason preferredStyle:UIAlertControllerStyleAlert];
                            [error addAction:[UIAlertAction actionWithTitle:SGL(@"OK") style:UIAlertActionStyleCancel handler:nil]];
                            SGPresentDark(error);
                            [owner presentViewController:error animated:YES completion:nil];
                            return;
                        }
                        self.mixPreview=[UIDocumentInteractionController interactionControllerWithURL:url];
                        self.mixPreview.delegate=self;
                        if ([self.mixPreview presentPreviewAnimated:YES]) return;
                        self.mixPreview=nil;
                        UIActivityViewController *share=[[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
                        share.popoverPresentationController.sourceView=owner.view;
                        share.popoverPresentationController.sourceRect=CGRectMake(CGRectGetMidX(owner.view.bounds),CGRectGetMidY(owner.view.bounds),1,1);
                        share.completionWithItemsHandler=^(__unused UIActivityType type,__unused BOOL completed,__unused NSArray *items,__unused NSError *error) {
                            [NSFileManager.defaultManager removeItemAtURL:url error:NULL];
                        };
                        SGPresentDark(share);
                        [owner presentViewController:share animated:YES completion:nil];
                    }];
                });
            }];
        }];
    }]];
    BOOL disabled=[prefs boolForKey:SGDJLearningOff];
    [menu addAction:[UIAlertAction actionWithTitle:disabled ? SGL(@"Enable local learning") : SGL(@"Pause local learning")
        style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            [prefs setBool:!disabled forKey:SGDJLearningOff];
        }]];
    if ([prefs dictionaryForKey:SGDJTasteKey].count)
        [menu addAction:[UIAlertAction actionWithTitle:SGL(@"Reset style history") style:UIAlertActionStyleDestructive
            handler:^(__unused UIAlertAction *action) {
                for (NSString *key in @[SGDJTasteKey,SGDJRecentKey,SGDJLengthKey]) [prefs removeObjectForKey:key];
            }]];
    [menu addAction:[UIAlertAction actionWithTitle:SGL(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    SGPresentDark(menu);
    [owner presentViewController:menu animated:YES completion:nil];
}

- (void)restoreClock {
    if (_clockMask && _durationHost.layer.mask == _clockMask) _durationHost.layer.mask = _previousMask;
    _previousMask = nil;
    [_clockView removeFromSuperview];
}

- (void)dealloc { [_pulseClip removeFromSuperlayer]; [self restoreClock]; [_timer invalidate]; }

- (void)refreshClock {
    SPTPlayerState *state = SGPlayerState();
    NSString *uri = SGURIString(state.track.URI), *held = SGAutoDJPlayerHeldOutgoingURI();
    CFTimeInterval now = CACurrentMediaTime();
    double preMixDuration = SGAutoDJPlayerOutgoingPresentationDuration();
    BOOL holdingOutgoing = held.length > 0;
    NSInteger presentationState = SGAutoDJPlayerMixPresentationState();
    NSString *occurrence = sg_clockOccurrenceForState(state);
    // Spotify can publish B minus its overlap, then replace that value
    // when it prepares B -> C. Carry the measured duration through that
    // gap, keyed by URI, UID and playback ID (a repeat is a new clock).
    double fullIncoming = SGAutoDJPlayerIncomingSourceDuration();
    if (fullIncoming > 0 && uri.length && [state.playbackId length] && !state.isLoading) {
        sg_durationOccurrence = occurrence;
        sg_incomingSourceDuration = fullIncoming;
    } else if ([sg_durationOccurrence isEqualToString:occurrence]) {
        fullIncoming = sg_incomingSourceDuration;
    } else if (!state.isLoading) {
        sg_durationOccurrence = nil;
        sg_incomingSourceDuration = 0.;
    }
    double incomingDuration = fullIncoming > 0 ? fullIncoming : state.duration;
    if (!holdingOutgoing && fullIncoming > 0 && preMixDuration <= 0 &&
        state.duration + .25 < fullIncoming) preMixDuration = fullIncoming;
    // The seek hook can run off-main. Give it an immutable identity without
    // consulting the main-thread player state or invoking Spotify under a lock.
    os_unfair_lock_lock(&sg_clockSeekLock);
    sg_clockLiveOccurrence = occurrence;
    os_unfair_lock_unlock(&sg_clockSeekLock);
    if (holdingOutgoing && state.isLoading) sg_incomingWasLoading=YES;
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
            SGPresentationClockObserveLoadingCue(&sg_incomingClock, incomingDuration, state.position,
                now, state.isPlaying && !state.isPaused, YES);
    } else if (holdingOutgoing && uri.length && state.duration > 0 && !state.isLoading) {
        // A long buffer wait is not elapsed playback. Seed B from its first
        // fresh position before the coordinated switch releases A.
        if (sg_incomingWasLoading || ![occurrence isEqualToString:sg_incomingClockOccurrence]) {
            sg_incomingWasLoading=NO;
            SGPresentationClockReset(&sg_incomingClock);
            sg_incomingClockOccurrence = occurrence;
            sg_incomingClockURI = [uri copy];
        }
        if (sg_incomingClock.valid && fullIncoming > sg_incomingClock.duration)
            sg_incomingClock.duration = fullIncoming;
        SGPresentationClockObserve(&sg_incomingClock, incomingDuration, state.position, now,
            state.playbackSpeed, state.isPaused || !state.isPlaying, false);
    }
    if (holdingOutgoing && ![held isEqualToString:_clockURI] &&
        [held isEqualToString:sg_outgoingClockURI] && sg_outgoingClock.valid &&
        now - sg_outgoingClock.sampledAt < 65.) {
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
        // A promoted plan can supply the full span after the native clock
        // was seeded with the shorter pre-handoff duration.
        if (_clock.valid && [_clockOccurrence isEqualToString:occurrence] &&
            isfinite(preMixDuration) && preMixDuration > _clock.duration)
            _clock.duration = preMixDuration;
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
    if (![a isKindOfClass:UILabel.class] || ![b isKindOfClass:UILabel.class] || !slider) {
        if (holdingOutgoing && _clockView.superview==parent) return;
        [self restoreClock];
        return;
    }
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
    if (holdingOutgoing && remaining == 0 && _clock.duration > 0)
        SGAutoDJPlayerOutgoingClockEnded(_clockOccurrence);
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
    [NSNotificationCenter.defaultCenter removeObserver:self name:UIApplicationDidBecomeActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self name:UIApplicationWillResignActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self name:SGAutoDJPlayerMixPresentationDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self name:SGRPlayerLyricsAloneDidChange object:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self name:SGRMixNowChanged object:nil];
    if (self.window) {
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(presentationChanged:)
            name:SGRMixNowChanged object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(presentationChanged:)
            name:SGRPlayerLyricsAloneDidChange object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(presentationChanged:)
            name:SGAutoDJPlayerMixPresentationDidChangeNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(presentationChanged:)
            name:UIApplicationDidBecomeActiveNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(suspendTimer:)
            name:UIApplicationWillResignActiveNotification object:nil];
        [self refresh];
    } else {
        [self restoreClock];
        [self showState:0];
    }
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

- (BOOL)isOnscreen {
    if (!self.window || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return NO;
    for (UIView *v = self.superview; v; v = v.superview) if (v.hidden || v.alpha < .01) return NO;
    return CGRectIntersectsRect([self convertRect:self.bounds toView:self.window], self.window.bounds);
}

- (void)refresh {
    if (!SGFlag(SGKeyAutoMix, NO)) {
        [self suspendTimer:nil];
        [self restoreClock];
        [self showState:0];
        return;
    }
    [self updateTimer];
    // This is a sibling of the timeline. Its own timer may otherwise restore
    // opacity after the lyrics view has faded the native controls.
    self.hidden = SGRPlayerLyricsAlone();
    if (self.hidden) {
        [self restoreClock];
        [self showState:0];
        return;
    }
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
        NSInteger badge=SGAutoDJPlayerBadgeState();
        // Spotify rebuilds the time labels when B becomes current. Keep
        // the last good frame only in the same visible timeline container.
        // Pausing can rebuild both time labels as well. Keep the last good
        // position only while the same confirmed badge is still visible.
        BOOL replacingRow=_state!=0 && badge==_state && self.superview==_durationHost.superview &&
            [self isOnscreen] && SGShownUnder(_durationHost,nil) && CACurrentMediaTime()-_lastPlacedAt<.65;
        if (replacingRow || (SGAutoDJPlayerHeldOutgoingURI().length && _clockView.superview)) {
            [self showState:badge];
            return;
        }
        [self restoreClock];
        [self showState:0];
        return;
    }
    if (![self isOnscreen]) { [self restoreClock]; [self showState:0]; return; }
    _lastPlacedAt=CACurrentMediaTime();
    BOOL releasingClock = _clockView.superview && !SGAutoDJPlayerHeldOutgoingURI().length &&
        ![SGURIString(SGPlayerState().track.URI) isEqualToString:_clockURI];
    UIView *outgoingClock = releasingClock && !SGRReduceMotion() ? [_clockView snapshotViewAfterScreenUpdates:NO] : nil;
    if (outgoingClock) {
        outgoingClock.frame = _clockView.frame;
        outgoingClock.userInteractionEnabled = NO;
        [_clockView.superview insertSubview:outgoingClock aboveSubview:_clockView];
    }
    [self refreshClock];
    if (outgoingClock) {
        // Animate just the two timelines, never the sibling Mixing label.
        UIView *incoming=_clockView.superview ? _clockView : _durationHost;
        CABasicAnimation *fade=[CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue=@0;
        fade.toValue=@(incoming.layer.opacity);
        fade.duration=SGRCrossfade;
        fade.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [incoming.layer addAnimation:fade forKey:@"covi-incoming-clock"];
        [UIView animateWithDuration:SGRCrossfade delay:0
            options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionAllowUserInteraction
            animations:^{ outgoingClock.alpha=0; }
            completion:^(__unused BOOL finished) { [outgoingClock removeFromSuperview]; }];
    }
#if SG_DRIVER
    sg_lastPlayerMixingView=self;
#endif
    NSInteger state = SGAutoDJPlayerBadgeState();
    [self showState:state];
    if (state && self.window && !self.hidden && (self.layer.presentationLayer ?: self.layer).opacity >= .8 &&
        SGAutoDJPortableHost()) SGAutoDJReportStage(@"badge",_label.text);
    if (state == 2 && (self.layer.presentationLayer ?: self.layer).opacity >= .8)
        SGAutoDJPlayerMixingPresentationObserved();
    [self updatePulse];
}

- (void)updatePulse {
    // Keep the same animation phase when the outgoing clock yields to
    // Spotify's slider. A separate layer leaves progress and touches intact.
    UIView *host = nil;
    CGRect bar = CGRectZero;
    if (_state == 2 && self.window && !SGRReduceMotion()) {
        if (_clockView.superview) {
            host = _clockView;
            bar = [_clockFill convertRect:_clockFill.bounds toView:host];
            bar = CGRectIntersection(bar, _clockBar.frame);
        } else {
            static char sliderKey;
            UIView *slider = SGRFindByIdentifier(_durationHost, @"SPTNowPlayingSliderV2", &sliderKey);
            if ([slider isKindOfClass:UISlider.class] && !((UISlider *)slider).isTracking) {
                host = slider;
                UISlider *timeline = (UISlider *)slider;
                CGFloat range = timeline.maximumValue - timeline.minimumValue;
                CGFloat fraction = range > 0 ? (timeline.value - timeline.minimumValue) / range : 0;
                if (isfinite(fraction) && fraction > 0) {
                    bar = [timeline trackRectForBounds:timeline.bounds];
                    CGFloat width = CGRectGetWidth(bar) * MIN(fraction, 1);
                    if (timeline.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft)
                        bar.origin.x = CGRectGetMaxX(bar) - width;
                    bar.size.width = width;
                }
            }
        }
    }
    if (!host || CGRectIsEmpty(bar)) {
        [_pulseLayer removeAnimationForKey:@"coviMixPulse"];
        [_pulseClip removeFromSuperlayer];
        _pulseClip = nil;
        _pulseLayer = nil;
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!_pulseLayer) {
        _pulseLayer = [CALayer layer];
        // Both clock owners use a white pulse, even while Canvas changes hue.
        _pulseLayer.backgroundColor = UIColor.whiteColor.CGColor;
        _pulseLayer.shadowColor = UIColor.whiteColor.CGColor;
        _pulseLayer.shadowOffset = CGSizeZero;
        _pulseLayer.shadowRadius = 5;
        _pulseLayer.shadowOpacity = .9;
        _pulseLayer.opacity = 0;
        // The shadow extends past its layer's bounds. Keep the vertical
        // halo while clipping the pulse exactly at the played edge.
        _pulseClip = [CALayer layer];
        _pulseClip.masksToBounds = YES;
        _pulseClip.zPosition = 1;
        [_pulseClip addSublayer:_pulseLayer];
    }
    if (_pulseClip.superlayer != host.layer) [host.layer addSublayer:_pulseClip];
    CGFloat pad = ceil(3 * _pulseLayer.shadowRadius);
    CGRect frame = CGRectInset(bar, 0, -pad);
    if (!CGRectEqualToRect(_pulseClip.frame, frame)) {
        _pulseClip.frame = frame;
        _pulseLayer.frame = CGRectMake(0, pad, CGRectGetWidth(bar), CGRectGetHeight(bar));
        _pulseLayer.cornerRadius = CGRectGetHeight(bar) / 2;
        _pulseLayer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:_pulseLayer.bounds
            cornerRadius:_pulseLayer.cornerRadius].CGPath;
    }
    if (![_pulseLayer animationForKey:@"coviMixPulse"]) {
        CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
        pulse.fromValue = @0;
        pulse.toValue = @0.85;
        pulse.duration = .6;
        pulse.autoreverses = YES;
        pulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        pulse.repeatCount = HUGE_VALF;
        [_pulseLayer addAnimation:pulse forKey:@"coviMixPulse"];
    }
    [CATransaction commit];
}

- (void)showState:(NSInteger)state {
    if (state < 0 || state > 2) state = 0;
    if (state) {
        NSString *caption=state==2 ? SGL(@"Mixing") : SGRMixNowArmed() ? SGL(@"Mix now") : SGL(@"Auto mix");
        if (![_label.text isEqualToString:caption]) {
            _label.text=caption;
            self.accessibilityLabel=caption;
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
    BOOL wasVisible = _state != 0;
    _state = state;
    self.userInteractionEnabled = state!=0;
    if (wasVisible != (state != 0)) SGRChipShowMix(_durationHost, self, state != 0);
    [self updatePulse];
    BOOL visible = state != 0;
    _label.textColor = state == 2 ? SGRPrimary() : SGRSecondary();
    self.accessibilityLabel = _label.text;
    self.accessibilityElementsHidden = !visible;
    self.isAccessibilityElement = visible;
    if (!visible || SGRReduceMotion()) {
        [self.layer removeAnimationForKey:@"opacity"];
        self.alpha = visible ? 1 : 0;
        return;
    }
    [UIView animateWithDuration:visible ? .18 : .15 delay:0
        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
        animations:^{ self.alpha = visible ? 1 : 0; } completion:nil];
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if (!_state || self.hidden || !self.userInteractionEnabled) return NO;
    // Extend downward toward the empty space above Play, keeping the slider free.
    CGRect target = CGRectInset(self.bounds, -4, 0);
    target.origin.y -= 3;
    target.size.height = MAX(44, target.size.height + 6);
    return CGRectContainsPoint(target, point);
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
    static char sliderKey;
    UIView *slider = SGRFindByIdentifier(host, @"SPTNowPlayingSliderV2", &sliderKey);
    CGRect timeline = slider ? [slider convertRect:slider.bounds toView:window] : CGRectZero;
    if (CGRectIsEmpty(timeline)) timeline = CGRectUnion(a, b);
    CGFloat width = 0;
    for (NSString *caption in @[SGL(@"Auto mix"),SGL(@"Mixing"),SGL(@"Mix now")])
        width = MAX(width, ceil([caption sizeWithAttributes:@{NSFontAttributeName:_label.font}].width) + 12);
    CGFloat height = ceil(_label.font.lineHeight) + 2 * SGRChipInsetY;
    CGFloat rowMiddle = (CGRectGetMidY(a) + CGRectGetMidY(b)) / 2;
    CGFloat top = round(rowMiddle - height / 2);
    // The slider's midpoint stays put as either time value changes width.
    CGRect frame = CGRectMake(round(CGRectGetMidX(timeline) - width / 2), top, width, height);
    if (CGRectIntersectsRect(frame, a) || CGRectIntersectsRect(frame, b)) return NO;
    if (!CGRectContainsRect(window.bounds,frame)) return NO;
    frame = [container convertRect:frame fromView:window];
    if (container.clipsToBounds && !CGRectContainsRect(container.bounds,frame)) return NO;
    if (self.superview != container) [container addSubview:self];
    else if ([container.subviews indexOfObjectIdenticalTo:self] < [container.subviews indexOfObjectIdenticalTo:host])
        [container insertSubview:self aboveSubview:host];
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
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    UIView *host = ((UIViewController *)self).viewIfLoaded;
    if (host) [host setNeedsLayout];
}
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *host = ((UIViewController *)self).viewIfLoaded;
    if (!host) return;
    SGRPlayerMixingView *view = objc_getAssociatedObject(host, &mixingViewKey);
    if (!view && !SGFlag(SGKeyAutoMix, NO)) return;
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
    if (!SGFlag(SGKeyAutoMix, NO)) return %orig;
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
