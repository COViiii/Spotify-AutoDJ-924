#import "SGRMixNowGesture.h"
#import "Shared/AutoMix/AutoMix.h"
#import "Core/SGCore.h"
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <objc/runtime.h>
#import "Shared/AutoMix/StreamingAutoDJ.h"
#import "Shared/Haptics/Haptics.h"
#import "Player.h"

NSNotificationName const SGRMixNowChanged=@"SGRMixNowChanged";
static __weak UIGestureRecognizer *sg_armedGesture;
BOOL SGRMixNowArmed(void) { return sg_armedGesture!=nil; }

// Only the artwork carousel waits on this recognizer. A normal flick,
// vertical collapse, tap or long press yields to its existing recognizer.
@interface SGRMixNowGesture : UIGestureRecognizer
@end

@implementation SGRMixNowGesture {
    CGPoint _origin;
    NSTimeInterval _began;
    CGFloat _threshold;
    BOOL _tracking;
    NSDictionary *_candidate, *_identity;
    BOOL _retriedAtThreshold;
}

- (void)arm:(BOOL)armed {
    if (armed == (sg_armedGesture==self)) return;
    sg_armedGesture=armed ? self : nil;
    if (armed) SGPlayFeedback(SGFeedbackDetent);
    [NSNotificationCenter.defaultCenter postNotificationName:SGRMixNowChanged object:nil];
}

- (void)reset {
    [self arm:NO];
    _tracking=NO;
    _candidate=nil;
    _identity=nil;
    _retriedAtThreshold=NO;
    [super reset];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (!SGFlag(SGKeyAutoMix, NO)) { self.state = UIGestureRecognizerStateFailed; return; }
    UITouch *touch=touches.anyObject;
    UIScrollView *list=(UIScrollView *)self.view;
    if (_tracking || touches.count!=1 || touch.type!=UITouchTypeDirect ||
        list.decelerating || list.dragging || !list.window || list!=SGRPlayerCoverList() ||
        SGRPlayerLyricsOpen()) {
        self.state=self.state==UIGestureRecognizerStatePossible ?
            UIGestureRecognizerStateFailed : UIGestureRecognizerStateCancelled;
        return;
    }
    _identity=SGAutoDJMixNowGestureIdentity();
    _candidate=SGAutoDJMixNowCandidate();
    // While a badge is visible a deliberate slow swipe must never turn into
    // a skip, even if the receipt is pending or the mix has already started.
    if (!_candidate && SGAutoDJPlayerBadgeState()==0) {
        self.state=UIGestureRecognizerStateFailed;
        return;
    }
    _tracking=YES;
    _origin=[touch locationInView:nil];
    _began=touch.timestamp;
    _threshold=MIN(78.,MAX(46.,list.bounds.size.width*.16));
}

- (void)sample:(UITouch *)touch ending:(BOOL)ending {
    CGPoint point=[touch locationInView:nil];
    CGFloat left=_origin.x-point.x, vertical=fabs(_origin.y-point.y);
    double age=touch.timestamp-_began;
    BOOL possible=self.state==UIGestureRecognizerStatePossible;
    if (possible) {
        if (left < -7 || (vertical>10 && vertical>left*.65) ||
            (left>=36 && left>MAX(.045,age)*740.) || age>3.0 ||
            (age>=.32 && left<12)) {
            self.state=UIGestureRecognizerStateFailed;
            return;
        }
        if (left<_threshold || age<.20) {
            if (ending) self.state=UIGestureRecognizerStateFailed;
            return;
        }
        self.state=UIGestureRecognizerStateBegan;
    }
    // A renderer receipt can arrive between touch-down and release. Bind
    // retries to the original occurrence, including its control revision.
    if (!_candidate && _identity && (!_retriedAtThreshold || ending)) {
        _retriedAtThreshold=YES;
        if ([_identity isEqual:SGAutoDJMixNowGestureIdentity()]) _candidate=SGAutoDJMixNowCandidate();
    }
    if (possible) SGAutoDJReportStage(@"mixNowGesture",_candidate ? @"threshold" : @"no-ready-pair");
    // Moving back toward the start disarms without handing a partially
    // consumed drag to Spotify as an accidental skip.
    BOOL armed=_candidate && left>=_threshold*.78 && vertical<=MAX(28.,left*.55);
    [self arm:armed];
    if (!ending) return;
    BOOL commit=armed && self.view.window && self.view==SGRPlayerCoverList() &&
        !SGRPlayerLyricsOpen() && UIApplication.sharedApplication.applicationState==UIApplicationStateActive;
    NSDictionary *token=_candidate;
    [self arm:NO];
    self.state=commit ? UIGestureRecognizerStateEnded : UIGestureRecognizerStateCancelled;
    SGAutoDJReportStage(@"mixNowGesture",commit ? @"released" : @"cancelled");
    if (commit && SGAutoDJMixNowCommit(token)) SGPlayFeedback(SGFeedbackRelease);
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self sample:touches.anyObject ending:NO];
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self sample:touches.anyObject ending:YES];
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self arm:NO];
    self.state=UIGestureRecognizerStateCancelled;
}
@end

void SGRInstallMixNow(UIScrollView *list) {
    static char key;
    if (!list || objc_getAssociatedObject(list,&key)) return;
    SGRMixNowGesture *gesture=[[SGRMixNowGesture alloc] initWithTarget:nil action:nil];
    [list addGestureRecognizer:gesture];
    [list.panGestureRecognizer requireGestureRecognizerToFail:gesture];
    objc_setAssociatedObject(list,&key,gesture,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
