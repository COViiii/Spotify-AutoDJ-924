#import <AVFoundation/AVFoundation.h>
#import <AVKit/AVKit.h>
#import <QuartzCore/QuartzCore.h>
#import "Core/SGCore.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Player/PlayerState.h"
#import "SGAirPlayCalibration.h"

static double median(NSArray<NSNumber *> *values) {
    NSArray *sorted = [values sortedArrayUsingSelector:@selector(compare:)];
    NSUInteger n = sorted.count;
    return n % 2 ? [sorted[n/2] doubleValue] : ([sorted[n/2-1] doubleValue] + [sorted[n/2] doubleValue]) / 2;
}
static NSData *clickWave(void) {
    const uint32_t rate = 44100, frames = 2205, bytes = frames * 2;
    NSMutableData *data = [NSMutableData data];
    uint32_t size = 36 + bytes, fmtSize = 16, byteRate = rate * 2; uint16_t pcm = 1, channels = 1, align = 2, bits = 16;
    [data appendBytes:"RIFF" length:4]; [data appendBytes:&size length:4]; [data appendBytes:"WAVEfmt " length:8];
    [data appendBytes:&fmtSize length:4]; [data appendBytes:&pcm length:2]; [data appendBytes:&channels length:2];
    [data appendBytes:&rate length:4]; [data appendBytes:&byteRate length:4]; [data appendBytes:&align length:2]; [data appendBytes:&bits length:2];
    [data appendBytes:"data" length:4]; [data appendBytes:&bytes length:4];
    for (uint32_t i = 0; i < frames; ++i) { int16_t sample = (int16_t)(9000 * sin(2*M_PI*1000*i/rate) * sin(M_PI*i/frames)); [data appendBytes:&sample length:2]; }
    return data;
}
@interface SGAirPlayTapTest : UIViewController
@end
@implementation SGAirPlayTapTest {
    UILabel *_message; UIButton *_start, *_tap, *_save;
    AVAudioPlayer *_player; NSMutableArray<NSNumber *> *_samples;
    NSString *_route, *_resultRoute; double _sent, _baseline, _estimate;
    BOOL _running, _waiting, _haveBaseline;
    NSUInteger _generation; id _routeObserver, _backgroundObserver, _interruptObserver;
}
- (void)viewDidLoad {
    [super viewDidLoad]; self.view.backgroundColor = UIColor.blackColor;
    self.title = @"Tap to calibrate";
    _message = [UILabel new]; _message.textColor = UIColor.whiteColor; _message.numberOfLines = 0;
    _message.font = [UIFont systemFontOfSize:17];
    _message.text = @"1. Pause Spotify. Select iPhone Speaker below.\n2. Start and tap as soon as each click is heard (8 clicks).\n3. Select AirPlay and repeat. The difference estimates speaker delay, including your reaction variability. Keep volume comfortable.";
    _start = [UIButton buttonWithType:UIButtonTypeSystem]; [_start setTitle:@"Start test" forState:0]; [_start addTarget:self action:@selector(start) forControlEvents:UIControlEventTouchUpInside];
    _tap = [UIButton buttonWithType:UIButtonTypeSystem]; [_tap setTitle:@"I heard the click" forState:0]; _tap.titleLabel.font = [UIFont boldSystemFontOfSize:25]; [_tap addTarget:self action:@selector(tapped) forControlEvents:UIControlEventTouchDown];
    _save = [UIButton buttonWithType:UIButtonTypeSystem]; [_save setTitle:@"Save estimate for this AirPlay device" forState:0]; [_save addTarget:self action:@selector(save) forControlEvents:UIControlEventTouchUpInside]; _save.enabled = NO;
    AVRoutePickerView *picker = [AVRoutePickerView new]; picker.prioritizesVideoDevices = NO; picker.tintColor = UIColor.whiteColor;
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_message,picker,_start,_tap,_save]];
    stack.axis = UILayoutConstraintAxisVertical; stack.spacing = 24; stack.translatesAutoresizingMaskIntoConstraints = NO; [self.view addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[[stack.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor constant:24],[stack.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-24],[stack.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:24],[picker.heightAnchor constraintEqualToConstant:44],[_tap.heightAnchor constraintEqualToConstant:100]]];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(close)];
    __weak typeof(self) weak = self;
    _routeObserver = [NSNotificationCenter.defaultCenter addObserverForName:AVAudioSessionRouteChangeNotification object:nil queue:nil usingBlock:^(NSNotification *n) { dispatch_async(dispatch_get_main_queue(), ^{ [weak cancel:@"Route changed. Start a new test on the selected output."]; }); }];
    _backgroundObserver = [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *n) { dispatch_async(dispatch_get_main_queue(), ^{ [weak cancel:@"Test stopped while app was in background."]; }); }];
    _interruptObserver = [NSNotificationCenter.defaultCenter addObserverForName:AVAudioSessionInterruptionNotification object:nil queue:nil usingBlock:^(NSNotification *n) { dispatch_async(dispatch_get_main_queue(), ^{ [weak cancel:@"Audio interrupted. Start again."]; }); }];
}
- (void)cancel:(NSString *)reason { _generation++; _running = _waiting = NO; [_player stop]; _save.enabled = NO; _start.enabled = YES; _message.text = reason; }
- (void)close { [self cancel:@""]; [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)viewDidDisappear:(BOOL)animated { [super viewDidDisappear:animated]; [self cancel:@"Test stopped."]; }
- (void)dealloc { for (id token in @[_routeObserver ?: NSNull.null,_backgroundObserver ?: NSNull.null,_interruptObserver ?: NSNull.null]) if (token != NSNull.null) [NSNotificationCenter.defaultCenter removeObserver:token]; }
- (void)start {
    if (SGPlayerState().isPlaying && !SGPlayerState().isPaused) { _message.text = @"Pause Spotify first, then start the test."; return; }
    _route = [SGAirPlayProfileKey() copy];
    BOOL speaker = NO;
    for (AVAudioSessionPortDescription *p in AVAudioSession.sharedInstance.currentRoute.outputs) speaker |= [p.portType isEqual:AVAudioSessionPortBuiltInSpeaker];
    if (!_route && !speaker) { _message.text = @"Use iPhone Speaker for the baseline, then an AirPlay speaker. Bluetooth and Spotify Connect are not this test."; return; }
    if (_route && !_haveBaseline) { _message.text = @"First select iPhone Speaker and measure your baseline, then select AirPlay."; return; }
    [self cancel:@"Listen and tap when you hear each click. No visual timing cue is shown."];
    _player = [[AVAudioPlayer alloc] initWithData:clickWave() error:nil]; _player.volume = 0.65;
    if (!_player || ![_player prepareToPlay]) { _message.text = @"Could not prepare test audio on this route."; return; }
    _samples = [NSMutableArray array]; _running = YES; _start.enabled = NO; [self schedule];
}
- (void)schedule {
    if (!_running) return;
    if (SGPlayerState().isPlaying && !SGPlayerState().isPaused) { [self cancel:@"Spotify resumed. Pause it and restart the test."]; return; }
    // One outstanding click, separated by an unpredictable quiet interval.
    double ahead = 1.0 + arc4random_uniform(1500)/1000.0;
    _sent = CACurrentMediaTime() + ahead;
    if (![_player playAtTime:_player.deviceCurrentTime + ahead]) { [self cancel:@"Audio could not start on this output."]; return; }
    _waiting = YES; NSUInteger generation = _generation;
    __weak typeof(self) weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((ahead+12)*NSEC_PER_SEC)),dispatch_get_main_queue(), ^{ typeof(self) self = weak; if (self && self->_generation == generation && self->_waiting) [self cancel:@"No response received. Start again when ready."]; });
}
- (void)tapped {
    if (!_running || !_waiting) return;
    double delay = CACurrentMediaTime() - _sent;
    if (delay < 0.08) return;
    _waiting = NO; _generation++; [_player stop];
    if (delay > 12) { [self cancel:@"Response too late. Start again."]; return; }
    [_samples addObject:@(delay)];
    _message.text = [NSString stringWithFormat:@"Recorded %lu of 8. Listen for the next click.",(unsigned long)_samples.count];
    if (_samples.count < 8) { _player.currentTime = 0; [self schedule]; return; }
    _running = NO; _start.enabled = YES;
    double middle = median(_samples); NSMutableArray *deviations = [NSMutableArray array];
    for (NSNumber *v in _samples) [deviations addObject:@(fabs(v.doubleValue-middle))];
    if (median(deviations) > 0.20) { _message.text = @"Responses varied too much (over 200 ms). Repeat the test; nothing was saved."; return; }
    if (!_route) { _baseline = middle; _haveBaseline = YES; _message.text = @"Phone baseline measured. Now select your AirPlay speaker below and start again."; }
    else { _estimate = (middle-_baseline)*1000; if (_estimate < 0 || _estimate > 10000) { _message.text = @"Estimate outside the supported range. Repeat both measurements."; return; } _resultRoute = [_route copy]; _save.enabled = YES; _message.text = [NSString stringWithFormat:@"Estimated additional AirPlay delay: %.0f ms. This is a tap-based estimate, not an exact audio measurement. Save, then fine-tune against song lyrics.",_estimate]; }
}
- (void)save {
    if (!_save.enabled || ![_resultRoute isEqual:SGAirPlayProfileKey()]) return;
    SGSetInt([_resultRoute stringByAppendingString:@".delay"], lround(_estimate/25)*25);
    _save.enabled = NO; _message.text = @"Delay saved for this AirPlay device. Enable Experimental Karaoke separately to test vocal processing.";
}
@end
void SGShowAirPlayTapTest(void) {
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[SGAirPlayTapTest new]];
    nav.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [SGTopController() presentViewController:nav animated:YES completion:nil];
}
