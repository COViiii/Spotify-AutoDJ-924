#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#include <assert.h>

@interface UIView : NSObject
@property(nonatomic, weak) UIView *superview;
@property(nonatomic, strong) NSMutableArray<UIView *> *subviews;
@property(nonatomic, copy) NSString *accessibilityIdentifier;
@property(nonatomic) CGFloat alpha;
@property(nonatomic) BOOL hidden;
@property(nonatomic) CGRect bounds;
- (BOOL)isDescendantOfView:(UIView *)parent;
- (void)addSubview:(UIView *)child;
- (CGRect)convertRect:(CGRect)r toView:(UIView *)view;
@end
@implementation UIView
- (id)init {
    if ((self = [super init])) {
        self.subviews = [NSMutableArray array];
        self.alpha = 1;
    }
    return self;
}
- (BOOL)isDescendantOfView:(UIView *)parent {
    for (UIView *v = self; v; v = v.superview) if (v == parent) return YES;
    return NO;
}
- (void)addSubview:(UIView *)child {
    [self.subviews addObject:child];
    child.superview = self;
}
- (CGRect)convertRect:(CGRect)r toView:(UIView *)view { return r; }
@end

@interface UIButton : UIView @end
@implementation UIButton @end

@interface UILabel : UIView
@property(nonatomic, copy) NSString *text;
@property(nonatomic) CGFloat pointSize;
- (UILabel *)font;
@end
@implementation UILabel
- (UILabel *)font { return self; }
@end

@interface SGRSearchTopCard : NSObject
@property(nonatomic, strong) UILabel *title, *subtitle;
@property(nonatomic, weak) UILabel *duration;
@property(nonatomic) CGFloat durationAlpha;
@end
@implementation SGRSearchTopCard @end

#include "impl.inc"

static UILabel *line(UIView *parent, NSString *name, CGFloat size, CGFloat y) {
    UILabel *v = [UILabel new];
    v.text = name;
    v.pointSize = size;
    v.bounds = CGRectMake(75, y, 112, 20);
    [parent addSubview:v];
    return v;
}

// A duration may be in another stack, on the artwork, or in the text column.
// Reverse label traversal and vary the hierarchy independently of the text.
int main(void) {
    @autoreleasepool {
        for (unsigned location = 0; location < 3; location++) {
            for (unsigned m = 0; m < 16; m++) {
                SGRSearchTopCard *card = [SGRSearchTopCard new];
                UIView *row = [UIView new], *cover = [UIView new], *column = [UIView new], *extra = [UIView new];
                [row addSubview:cover];
                if (m & 1) [row addSubview:extra];
                [row addSubview:column];
                if (!(m & 1)) [row addSubview:extra];
                UILabel *artist = line(column, @"Song • Desingerica", m & 2 ? 16 : 13, 26);
                UILabel *title = line(column, m & 4 ? @"4:44" : @"Rendalica", 16, 3);
                UIView *holder = location == 0 ? extra : location == 1 ? cover : column;
                UILabel *clock = line(holder, @"3:19", location == 2 ? 12 : 18, 26);
                clock.alpha = .7;
                UIButton *button = [UIButton new];
                [row addSubview:button];
                line(button, @"Play", 24, 0);
                card.title = line(row, @"mod's title", 22, 0);
                card.subtitle = line(row, @"mod's subtitle", 16, 3);
                line(row, @"stale", 18, 1).hidden = YES;
                if (m & 8) column.alpha = 0;
                NSArray *labels = trackLabels(card, row, cover);
                assert(labels.count == 2 && labels.firstObject == title && labels.lastObject == artist);
                assert(textBranch(labels.firstObject, cover) == column && clock.alpha == 0);
                assert([labels isEqual:trackLabels(card, row, cover)] && clock.alpha == 0);
                clock.hidden = YES;
                labels = trackLabels(card, row, cover);
                assert(labels.firstObject == title && clock.alpha == .7 && !card.duration);
            }
        }
        puts("PASS 48 search card cases (duration placement, time-shaped title, reuse and alpha restoration)");
    }
}
