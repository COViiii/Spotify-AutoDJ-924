#import "Core/SGGlass.h"
#import "Core/SGLanguage.h"
#import "SGRMixPanel.h"

@implementation SGRMixPanel {
    NSMutableArray<NSArray *> *_details, *_options, *_history, *_reset;
    NSArray<NSArray *> *_sections;
}
- (instancetype)init {
    if ((self=[super initWithStyle:UITableViewStyleInsetGrouped])) {
        _details=[NSMutableArray new]; _options=[NSMutableArray new];
        _history=[NSMutableArray new]; _reset=[NSMutableArray new];
        self.title=@"AutoDJ";
    }
    return self;
}
- (void)detail:(NSString *)title value:(NSString *)value icon:(NSString *)icon {
    [_details addObject:@[title ?: @"", value ?: @"", icon]];
}
static NSString *mixTime(double seconds) {
    long t=lround(seconds);
    return [NSString stringWithFormat:@"%ld:%02ld",t/60,t%60];
}

- (void)timing:(NSDictionary *)pair {
    NSString *a=pair[@"trackTitle"], *b=pair[@"nextTitle"];
    NSNumber *cue=pair[@"startAms"], *entry=pair[@"startBms"];
    double start=cue.doubleValue/1000., intro=entry.doubleValue/1000.;
    double end=[pair[@"incomingEndSeconds"] doubleValue];
    double limit=[pair[@"incomingSourceSeconds"] doubleValue];
    if ([cue isKindOfClass:NSNumber.class] && isfinite(start) && start>=0)
        [self detail:a.length ? a : @"Current song" value:[NSString stringWithFormat:@"Starts at %@",mixTime(start)] icon:@"play.fill"];
    if (isfinite(end) && end>MAX(0.,intro) && (!(limit>0.) || end<=limit+.1)) {
        [self detail:b.length ? b : @"Next song" value:[NSString stringWithFormat:@"Ends at %@",mixTime(end)] icon:@"forward.end.fill"];
    } else if (b.length) [self detail:b value:@"Next song" icon:@"forward.end.fill"];
    if ([entry isKindOfClass:NSNumber.class] && isfinite(intro) && intro>=0) {
        NSString *section=pair[@"dj"][@"section"];
        [self detail:@"Entry" value:section.length ? [NSString stringWithFormat:@"%@ · %@",section,mixTime(intro)] : mixTime(intro) icon:@"arrow.right.to.line"];
    }
}

- (void)previous:(NSString *)quality {
    if (!quality.length) return;
    NSArray *parts=[quality componentsSeparatedByString:@" · "];
    NSString *effect=parts.firstObject;
    if (parts.count>2) effect=[NSString stringWithFormat:@"%@ · %@",effect,parts.lastObject];
    NSString *times=parts.count>1 ? parts[1] : @"";
    times=[times stringByReplacingOccurrencesOfString:@" / " withString:@" · "];
    [_history addObject:@[effect,times,@"clock.arrow.circlepath"]];
}
- (void)option:(NSString *)title icon:(NSString *)icon run:(dispatch_block_t)run {
    NSArray *parts=[title componentsSeparatedByString:@" · "];
    NSMutableArray *group=[icon isEqual:@"trash"] ? _reset : _options;
    [group addObject:@[parts.firstObject,parts.count>1 ? parts.lastObject : @"",icon,[run copy]]];
}
- (void)closePanel { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)showFrom:(UIViewController *)owner {
    NSMutableArray *groups=[NSMutableArray new];
    for (NSArray *section in @[_details,_history,_options,_reset])
        if (section.count) [groups addObject:section];
    _sections=[groups copy];
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose
        target:self action:@selector(closePanel)];
    UINavigationController *nav=[[UINavigationController alloc] initWithRootViewController:self];
    nav.modalPresentationStyle=UIModalPresentationPageSheet;
    SGPresentDark(nav);
    nav.view.tintColor=UIColor.whiteColor;
    nav.sheetPresentationController.prefersGrabberVisible=YES;
    nav.sheetPresentationController.preferredCornerRadius=30;
    [owner presentViewController:nav animated:YES completion:nil];
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.backgroundColor=[UIColor colorWithWhite:.065 alpha:1];
    self.tableView.rowHeight=UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight=52;
    self.tableView.sectionHeaderTopPadding=0;
    self.tableView.contentInset=UIEdgeInsetsMake(0,0,24,0);
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return _sections.count; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return _sections[section].count; }
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    if (_sections[section]==_reset) return 8;
    if (UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory)) return UITableViewAutomaticDimension;
    return MAX(31, [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline].lineHeight+13);
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    NSArray *group=_sections[section];
    if (group==_details) return self.phase;
    if (group==_history) return SGL(@"Last mix");
    return group==_options ? SGL(@"Controls") : nil;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return _sections[section]==_details ? self.note : nil;
}
- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return _sections[section]==_details && self.note.length ? UITableViewAutomaticDimension : 1;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    NSArray *group=_sections[path.section], *row=group[path.row];
    BOOL primary=group==_details && !path.row, destructive=group==_reset;
    UITableViewCell *cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    BOOL stack=group==_history || [row[2] isEqual:@"play.fill"] || [row[2] isEqual:@"forward.end.fill"] || UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
    UIListContentConfiguration *content=stack ? UIListContentConfiguration.subtitleCellConfiguration : UIListContentConfiguration.valueCellConfiguration;
    content.text=row[0]; content.secondaryText=[row[1] length] ? row[1] : nil;
    content.textProperties.numberOfLines=0;
    content.secondaryTextProperties.numberOfLines=0;
    content.textProperties.font=[UIFont preferredFontForTextStyle:primary ? UIFontTextStyleTitle2 : UIFontTextStyleBody];
    content.secondaryTextProperties.font=[UIFont preferredFontForTextStyle:stack ? UIFontTextStyleSubheadline : UIFontTextStyleCallout];
    content.textProperties.color=destructive ? UIColor.systemRedColor : UIColor.whiteColor;
    content.secondaryTextProperties.color=[UIColor colorWithWhite:.8 alpha:1];
    content.image=[UIImage systemImageNamed:row[2]];
    content.imageProperties.tintColor=content.textProperties.color;
    content.imageProperties.reservedLayoutSize=CGSizeMake(24,0);
    content.directionalLayoutMargins=NSDirectionalEdgeInsetsMake(primary ? 13 : 10,16,primary ? 13 : 10,16);
    cell.contentConfiguration=content;
    cell.backgroundColor=[UIColor colorWithWhite:.125 alpha:1];
    if (row.count<4) cell.selectionStyle=UITableViewCellSelectionStyleNone;
    else {
        cell.accessibilityTraits|=UIAccessibilityTraitButton;
        if ([row[1] length]) cell.accessoryType=UITableViewCellAccessoryDisclosureIndicator;
    }
    return cell;
}
- (NSIndexPath *)tableView:(UITableView *)tableView willSelectRowAtIndexPath:(NSIndexPath *)path {
    return [_sections[path.section][path.row] count]==4 ? path : nil;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    dispatch_block_t run=_sections[path.section][path.row][3];
    if (_sections[path.section]==_reset) {
        UIAlertController *alert=[UIAlertController alertControllerWithTitle:_reset.firstObject[0]
            message:SGL(@"This will clear your local AutoDJ preferences for past mixes.") preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:SGL(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:SGL(@"Reset") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *a){
            run();
            [self closePanel];
        }]];
        [tableView deselectRowAtIndexPath:path animated:YES];
        SGPresentDark(alert);
        [self presentViewController:alert animated:YES completion:nil];
    } else {
        tableView.userInteractionEnabled=NO;
        [self dismissViewControllerAnimated:YES completion:run];
    }
}
@end
