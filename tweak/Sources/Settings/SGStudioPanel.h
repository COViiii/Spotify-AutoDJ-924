#import <UIKit/UIKit.h>

@interface SGStudioPanel : UIView
- (instancetype)initWithPage:(NSString *)page note:(UIView *)note;
- (CGFloat)heightForWidth:(CGFloat)width;
- (void)updateScroll:(CGFloat)offset;
@end
