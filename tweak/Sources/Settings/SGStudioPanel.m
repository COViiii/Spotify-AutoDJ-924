#import "SGStudioPanel.h"
#import "SGPageStyle.h"
#import "Core/SGCore.h"

static UIColor *metal(CGFloat brightness) { return [UIColor colorWithWhite:brightness alpha:1]; }
static void plate(CGRect rect, CGFloat radius, UIColor *top, UIColor *bottom) {
    CGContextRef c = UIGraphicsGetCurrentContext();
    CGContextSaveGState(c);
    [[UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:radius] addClip];
    NSArray *colors = @[(id)top.CGColor, (id)bottom.CGColor];
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGGradientRef gradient = CGGradientCreateWithColors(space, (__bridge CFArrayRef)colors, NULL);
    CGContextDrawLinearGradient(c, gradient, CGPointMake(CGRectGetMidX(rect), CGRectGetMinY(rect)),
                                CGPointMake(CGRectGetMidX(rect), CGRectGetMaxY(rect)), 0);
    CGGradientRelease(gradient);
    CGColorSpaceRelease(space);
    CGContextRestoreGState(c);
}
static void mark(CGRect rect, UIColor *color) {
    [color setFill];
    UIRectFill(rect);
}

@implementation SGStudioPanel {
    NSString *_page;
    UIView *_note;
    NSInteger _light;
}
- (instancetype)initWithPage:(NSString *)page note:(UIView *)note {
    if ((self = [super initWithFrame:CGRectZero])) {
        _page = [page copy];
        _note = note;
        if (note) [self addSubview:note];
        self.backgroundColor = UIColor.clearColor;
        self.contentMode = UIViewContentModeRedraw;
        self.userInteractionEnabled = NO;
    }
    return self;
}
- (CGFloat)heightForWidth:(CGFloat)width {
    UILabel *label = _note.subviews.firstObject;
    label.font = SGSubtitleFont();
    return 127 + (label ? ceil([label sizeThatFits:CGSizeMake(MAX(1,width-48), CGFLOAT_MAX)].height) + 12 : 0);
}
- (void)layoutSubviews {
    [super layoutSubviews];
    _note.frame = CGRectMake(24,127,MAX(1,self.bounds.size.width-48),MAX(0,self.bounds.size.height-127));
    _note.subviews.firstObject.frame = _note.bounds;
}
- (void)updateScroll:(CGFloat)offset {
    NSInteger next = UIAccessibilityIsReduceMotionEnabled() ? 0 : lround(MIN(12,MAX(-12,offset/6)));
    if (_light != next) { _light = next; [self setNeedsDisplay]; }
}
- (void)drawRect:(CGRect)rect {
    CGFloat w = self.bounds.size.width;
    if (w < 150) return;
    CGRect body = CGRectMake(18,10,w-36,104);
    plate(CGRectOffset(body,0,3),15,metal(.13),metal(.035));
    plate(body,15,metal(.25 + _light*.002),metal(.105));
    CGFloat left = 34, right = w-34;
    UIColor *amber = SGStudioAmber();
    if ([_page isEqualToString:@"AutoMix"]) {
        CGRect display = CGRectMake(left,25,right-left,74);
        plate(display,8,metal(.052),metal(.095));
        for (int i=0;i<60;i++) {
            CGFloat t=i/59., x=left+9+(right-left-18)*t;
            CGFloat wave=7+17*fabs(sin(i*1.8)*cos(i*.41));
            CGFloat a=wave*MAX(0,MIN(1,(.72-t)*3));
            CGFloat b=wave*MAX(0,MIN(1,(t-.28)*3));
            mark(CGRectMake(x,63-a,2,a),metal(.78));
            mark(CGRectMake(x,64,2,b),amber);
        }
    } else if ([_page isEqualToString:@"Appearance"] || [_page isEqualToString:@"Player"]) {
        plate(CGRectMake(left,24,right-left,76),9,metal(.065),metal(.12));
        plate(CGRectMake(left+13,34,54,54),7,SGGreen(),metal(.16));
        [[UIImage systemImageNamed:@"music.note"] drawInRect:CGRectMake(left+28,47,24,28)];
        mark(CGRectMake(left+81,48,(right-left-96)*.7,4),metal(.82));
        mark(CGRectMake(left+81,60,(right-left-96)*.45,3),metal(.45));
        mark(CGRectMake(left+81,78,right-left-96,2),metal(.28));
        mark(CGRectMake(left+81,78,(right-left-96)*.36,2),amber);
    } else {
        for (int i=0;i<4;i++) {
            CGFloat x=left+12+(right-left-92)*i/4., y=37+(i*17)%40;
            for(int j=0;j<9;j++) mark(CGRectMake(x-10,30+j*8,j%2 ? 3 : 6,1),metal(.45));
            plate(CGRectMake(x,28,5,68),2,metal(.035),metal(.12));
            plate(CGRectMake(x-9,y+2,23,16),4,metal(.19),metal(.055));
            plate(CGRectMake(x-9,y,23,15),4,metal(.72),metal(.31));
            mark(CGRectMake(x-6,y+7,17,2),metal(.09));
        }
        CGRect dial=CGRectMake(right-61,31,59,59);
        plate(CGRectInset(dial,-3,-3),34,metal(.06),metal(.4));
        plate(dial,30,metal(.61+_light*.006),metal(.19));
        mark(CGRectMake(right-32,35,3,14),amber);
    }
}
@end
