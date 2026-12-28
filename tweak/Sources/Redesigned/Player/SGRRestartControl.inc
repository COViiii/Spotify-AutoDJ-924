// The native previous button may still be disabled during the handoff.
// Match its transformed visual bounds on demand, without moving the row.
#import <objc/runtime.h>
#import "Shared/AutoMix/AutoMix.h"
@interface SGRRestartControl : UIControl
@property(nonatomic,weak) UIView *previous;
@property(nonatomic,copy) NSString *occurrence;
@end
@implementation SGRRestartControl
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if (!SGFlag(SGKeyAutoMix, NO)) return NO;
    UIView *button=self.previous;
    if (!button.window || button.window!=self.window || ![button isDescendantOfView:self.superview]) return NO;
    for (UIView *v=button; v && v!=self.superview; v=v.superview)
        if (v.hidden || v.alpha<.01) return NO;
    if (!CGRectContainsPoint(button.bounds,[button convertPoint:point fromView:self])) return NO;
    return SGAutoDJRestartOccurrence()!=nil;
}
- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    self.occurrence=SGAutoDJRestartOccurrence();
    return self.occurrence && [super beginTrackingWithTouch:touch withEvent:event];
}
- (void)restart {
    if (SGAutoDJRestartIncoming(self.occurrence)) SGPlayFeedback(SGFeedbackRelease);
    self.occurrence=nil;
}
@end
static void SGRInstallRestart(UIView *host,UIView *button) {
    static char key;
    SGRRestartControl *control=objc_getAssociatedObject(host,&key);
    if (!control && button) {
        control=[[SGRRestartControl alloc] initWithFrame:host.bounds];
        control.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        control.isAccessibilityElement=NO;
        [control addTarget:control action:@selector(restart) forControlEvents:UIControlEventTouchUpInside];
        [host addSubview:control];
        objc_setAssociatedObject(host,&key,control,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    control.previous=button;
    if (control && host.subviews.lastObject!=control) [host bringSubviewToFront:control];
}
