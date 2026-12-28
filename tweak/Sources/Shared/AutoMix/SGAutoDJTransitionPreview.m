#import "Core/SGLanguage.h"
#import "SGAutoDJTransitionPreview.h"

@interface SGAutoDJPreviewController : UIViewController
@property(nonatomic,copy) NSString *outTitle, *inTitle, *technique;
@property(nonatomic) double cueA, cueB, overlap, outgoingSpan, lead, startedAt;
@property(nonatomic,strong) UILabel *clockLabel, *outLabel, *inLabel;
@property(nonatomic,strong) UISlider *slider;
@property(nonatomic,strong) UIButton *play;
@property(nonatomic,strong) CADisplayLink *display;
@end

static NSString *sourceTime(double seconds) {
    NSInteger tenths=lround(MAX(0,seconds)*10);
    return [NSString stringWithFormat:@"%ld:%02ld.%ld",(long)(tenths/600),(long)(tenths/10%60),(long)(tenths%10)];
}
static UILabel *previewLabel(UIFontTextStyle style) {
    UILabel *label=[UILabel new];
    label.font=[UIFont preferredFontForTextStyle:style];
    label.adjustsFontForContentSizeCategory=YES;
    label.numberOfLines=0;
    return label;
}
@implementation SGAutoDJPreviewController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title=SGL(@"Transition timing");
    self.view.backgroundColor=UIColor.systemBackgroundColor;
    self.lead=MIN(self.cueA,MAX(0,10-self.overlap));
    self.clockLabel=previewLabel(UIFontTextStyleTitle2);
    self.outLabel=previewLabel(UIFontTextStyleBody);
    self.inLabel=previewLabel(UIFontTextStyleBody);
    self.slider=[UISlider new];
    self.slider.accessibilityLabel=SGL(@"Transition time");
    self.slider.maximumValue=self.lead+self.overlap;
    [self.slider addTarget:self action:@selector(scrub) forControlEvents:UIControlEventValueChanged];
    self.play=[UIButton buttonWithType:UIButtonTypeSystem];
    [self.play setTitle:SGL(@"Play timing preview") forState:UIControlStateNormal];
    [self.play addTarget:self action:@selector(togglePreview) forControlEvents:UIControlEventTouchUpInside];
    UILabel *explanation=previewLabel(UIFontTextStyleFootnote);
    explanation.text=[NSString stringWithFormat:SGL(@"Silent timing preview · %.1f s overlap%@"),self.overlap,
        self.technique.length ? [@" · " stringByAppendingString:self.technique] : @""];
    UIStackView *stack=[[UIStackView alloc] initWithArrangedSubviews:@[self.clockLabel,self.outLabel,self.inLabel,
        self.slider,self.play,explanation]];
    stack.axis=UILayoutConstraintAxisVertical;
    stack.spacing=16;
    stack.translatesAutoresizingMaskIntoConstraints=NO;
    [self.view addSubview:stack];
    UILayoutGuide *m=self.view.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[[stack.leadingAnchor constraintEqualToAnchor:m.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:20]]];
    [self updateLabels];
}
- (void)updateLabels {
    double t=self.slider.value-self.lead;
    self.clockLabel.text=t<-.005 ? [NSString stringWithFormat:SGL(@"Overlap in %.1f s"),-t] :
        [NSString stringWithFormat:SGL(@"Overlap %.1f / %.1f s"),MAX(0,t),self.overlap];
    double sourceA=self.cueA+(t<0 ? t : t*self.outgoingSpan/self.overlap);
    self.outLabel.text=[NSString stringWithFormat:@"%@ · %@",self.outTitle,sourceTime(sourceA)];
    self.inLabel.text=[NSString stringWithFormat:@"%@ · %@ %@",self.inTitle,t<0?SGL(@"enters at"):SGL(@"entered at"),sourceTime(self.cueB)];
    self.slider.accessibilityValue=self.clockLabel.text;
}
- (void)pausePreview {
    [self.display invalidate]; self.display=nil;
    [self.play setTitle:SGL(@"Play timing preview") forState:UIControlStateNormal];
}
- (void)scrub { [self pausePreview]; [self updateLabels]; }
- (void)advance {
    self.slider.value=MIN(self.slider.maximumValue,CACurrentMediaTime()-self.startedAt);
    [self updateLabels];
    if (self.slider.value>=self.slider.maximumValue) [self pausePreview];
}
- (void)togglePreview {
    if (self.display) { [self pausePreview]; return; }
    if (self.slider.value>=self.slider.maximumValue) self.slider.value=0;
    self.startedAt=CACurrentMediaTime()-self.slider.value;
    // repeats: the silent preview has no player clock; ends on pause, completion or dismissal
    self.display=[CADisplayLink displayLinkWithTarget:self selector:@selector(advance)];
    self.display.preferredFramesPerSecond=10;
    [self.display addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    [self.play setTitle:SGL(@"Pause") forState:UIControlStateNormal];
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self pausePreview];
}
@end

UIViewController *SGAutoDJTransitionPreview(NSString *outTitle, NSString *inTitle,
    double startA,double startB,double outgoingSpan,double overlap, NSString *technique) {
    SGAutoDJPreviewController *vc=[SGAutoDJPreviewController new];
    vc.outTitle=outTitle; vc.inTitle=inTitle; vc.cueA=startA; vc.cueB=startB;
    vc.outgoingSpan=outgoingSpan; vc.overlap=overlap; vc.technique=technique;
    return vc;
}
