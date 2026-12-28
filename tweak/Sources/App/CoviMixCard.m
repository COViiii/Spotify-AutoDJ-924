#import "CoviMixCard.h"

// Decorative overlap, never a meter or a representation of the current song.
@interface CoviWave : UIView
@end
@implementation CoviWave
- (void)drawRect:(CGRect)rect {
    CGFloat w = CGRectGetWidth(self.bounds), h = CGRectGetHeight(self.bounds);
    if (w < 20 || h < 2) return;
    NSInteger count = MAX(2, (NSInteger)(w / 4));
    BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    for (int deck=0; deck<2; ++deck) {
        UIColor *tint = deck ? [UIColor colorWithRed:.69 green:.59 blue:1 alpha:1]
                              : [UIColor colorWithRed:.40 green:1 blue:.81 alpha:1];
        for (NSInteger i=0;i<count;i++) {
            CGFloat t = (i + .5) / count, v = deck ? 1-t : t;
            CGFloat gain = MIN(1, MAX(0, (0.74-v)/.45));
            if (gain <= 0) continue;
            CGFloat energy = .2 + .8*fabs(sin(i*.92+deck)*cos(i*.29+1.8*deck));
            CGFloat height = 2 + (h*.72-2)*gain*energy;
            CGFloat x = w*(rtl ? 1-t : t), y = h*(deck ? .635 : .365);
            [[tint colorWithAlphaComponent:.36+.64*gain] setFill];
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(x-1.2,y-height*.5,2.4,height) cornerRadius:1.2] fill];
        }
    }
}
@end

@interface CoviDeckCell : UITableViewCell
@property (nonatomic, strong) UILabel *statusText, *caption;
@end

static UILabel *mixText(UIFontTextStyle style, CGFloat size, UIFontWeight weight, UIColor *color) {
    UILabel *label = [UILabel new];
    label.font = [[UIFontMetrics metricsForTextStyle:style] scaledFontForFont:[UIFont systemFontOfSize:size weight:weight] maximumPointSize:(size == 34 ? 54 : 56)];
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = color;
    label.numberOfLines = 0;
    return label;
}

@implementation CoviDeckCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier {
    if (!(self = [super initWithStyle:style reuseIdentifier:identifier])) return nil;
    self.backgroundColor = [UIColor colorWithRed:.065 green:.09 blue:.12 alpha:1];
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    UIColor *mint = [UIColor colorWithRed:.48 green:1 blue:.82 alpha:1];
    UILabel *title = mixText(UIFontTextStyleLargeTitle, 34, UIFontWeightHeavy, UIColor.whiteColor);
    title.text = @"AutoDJ";
    self.statusText = mixText(UIFontTextStyleSubheadline, 14, UIFontWeightSemibold, mint);
    self.statusText.textAlignment = NSTextAlignmentNatural;
    UIImageView *arrow = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.forward" withConfiguration:
        [UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightBold]]];
    arrow.tintColor = mint;
    arrow.contentMode = UIViewContentModeScaleAspectFit;
    [arrow setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [title setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[title,self.statusText]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 2;
    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[text,arrow]];
    top.alignment = UIStackViewAlignmentCenter;
    top.spacing = 8;
    CoviWave *wave = [CoviWave new];
    wave.contentMode = UIViewContentModeRedraw;
    wave.backgroundColor = UIColor.clearColor;
    self.caption = mixText(UIFontTextStyleSubheadline,15,UIFontWeightRegular,[UIColor colorWithWhite:.92 alpha:1]);
    UIStackView *body = [[UIStackView alloc] initWithArrangedSubviews:@[top,wave,self.caption]];
    body.axis = UILayoutConstraintAxisVertical;
    body.spacing = 12;
    body.userInteractionEnabled = NO;
    body.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:body];
    [NSLayoutConstraint activateConstraints:@[
        [wave.heightAnchor constraintEqualToConstant:54],
        [body.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:20],
        [body.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-20],
        [body.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:16],
        [body.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-18],
    ]];
    return self;
}
@end

UITableViewCell *CoviMixCard(UITableView *table, NSString *state, NSString *detail) {
    CoviDeckCell *cell = [table dequeueReusableCellWithIdentifier:@"covi.deck"] ?:
        [[CoviDeckCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"covi.deck"];
    cell.statusText.text = state;
    cell.caption.text = detail;
    cell.accessibilityLabel = @"AutoDJ";
    cell.accessibilityValue = state;
    cell.accessibilityHint = detail;
    return cell;
}
