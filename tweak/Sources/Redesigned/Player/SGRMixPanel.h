#import <UIKit/UIKit.h>

// A snapshot of the pair for which the controls were opened.
@interface SGRMixPanel : UITableViewController
@property(nonatomic,copy) NSString *phase, *note;
- (void)detail:(NSString *)title value:(NSString *)value icon:(NSString *)icon;
- (void)timing:(NSDictionary *)pair;
- (void)previous:(NSString *)quality;
- (void)option:(NSString *)title icon:(NSString *)icon run:(dispatch_block_t)run;
- (void)showFrom:(UIViewController *)owner;
@end
