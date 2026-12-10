#import <AVFoundation/AVFoundation.h>
#import <CommonCrypto/CommonDigest.h>
#import "Core/SGCore.h"
#import "Settings/SGModPage.h"
#import "Settings/SGPageStyle.h"

#import "SGAirPlayCalibration.h"

// UID and the complete sorted route distinguish speakers and multi-speaker groups.
static NSString *profileKey(void) {
    NSMutableArray *identities = [NSMutableArray array];
    BOOL airplay = NO;
    for (AVAudioSessionPortDescription *port in AVAudioSession.sharedInstance.currentRoute.outputs) {
        airplay |= [port.portType isEqual:AVAudioSessionPortAirPlay];
        [identities addObject:[NSString stringWithFormat:@"%@:%@", port.portType, port.UID.length ? port.UID : port.portName]];
    }
    if (!airplay) return nil;
    NSData *data = [[[identities sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@"|"] dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH]; CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *key = [NSMutableString stringWithString:@"spotifyglass.sing.airplay."];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; ++i) [key appendFormat:@"%02x", digest[i]];
    NSMutableArray *names = [NSMutableArray array];
    for (AVAudioSessionPortDescription *port in AVAudioSession.sharedInstance.currentRoute.outputs) [names addObject:port.portName];
    NSString *nameKey = [key stringByAppendingString:@".name"];
    NSString *name = [names componentsJoinedByString:@", "];
    if (![NSUserDefaults.standardUserDefaults stringForKey:nameKey] || ![[NSUserDefaults.standardUserDefaults stringForKey:nameKey] isEqual:name]) {
        [NSUserDefaults.standardUserDefaults setObject:name forKey:nameKey];
        SGPrefsChanged();
    }
    return key;
}
NSString *SGAirPlayProfileKey(void) {
    static NSString *cached;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cached = profileKey();
        [NSNotificationCenter.defaultCenter addObserverForName:AVAudioSessionRouteChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            dispatch_async(dispatch_get_main_queue(), ^{ cached = profileKey(); });
        }];
    });
    return cached;
}
NSInteger SGAirPlayLyricsDelay(void) {
    NSString *key = SGAirPlayProfileKey();
    return key ? MAX(0, MIN(10000, SGInt([key stringByAppendingString:@".delay"], 0))) : 0;
}
BOOL SGAirPlayKaraokeAllowed(void) {
    NSString *key = SGAirPlayProfileKey();
    return key && SGFlag([key stringByAppendingString:@".enabled"], NO);
}
static NSString *routeName(void) {
    NSMutableArray *names = [NSMutableArray array];
    for (AVAudioSessionPortDescription *p in AVAudioSession.sharedInstance.currentRoute.outputs) [names addObject:p.portName];
    return [names componentsJoinedByString:@", "];
}
void SGShowAirPlayTapTest(void);
SGModSection *SGAirPlayCalibrationSection(void) {
    SGModRow *profiles = SGActionRow(@"Saved AirPlay profiles", @"Each speaker or group keeps its own delay and Karaoke switch", ^{
        NSDictionary *stored = NSUserDefaults.standardUserDefaults.dictionaryRepresentation;
        NSMutableArray *lines = [NSMutableArray array];
        for (NSString *nameKey in [[stored allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
            if (![nameKey hasPrefix:@"spotifyglass.sing.airplay."] || ![nameKey hasSuffix:@".name"]) continue;
            NSString *key = [nameKey substringToIndex:nameKey.length - 5];
            NSInteger delay = SGInt([key stringByAppendingString:@".delay"], 0);
            BOOL on = SGFlag([key stringByAppendingString:@".enabled"], NO);
            [lines addObject:[NSString stringWithFormat:@"%@ — %ld ms · Karaoke %@", stored[nameKey], (long)delay, on ? @"On" : @"Off"]];
        }
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Saved AirPlay profiles" message:lines.count ? [lines componentsJoinedByString:@"\n\n"] : @"Connect an AirPlay speaker to create its profile. Settings are saved automatically and restored when it reconnects." preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        [SGTopController() presentViewController:alert animated:YES completion:nil];
    });
    SGModRow *route = SGStatActionRow(@"AirPlay device", nil, ^NSString *{ return SGAirPlayProfileKey() ? routeName() : @"Connect an AirPlay speaker"; }, nil);
    SGModRow *enable = SGActionRow(@"Experimental Karaoke on this device", @"Tap to enable or disable for the connected AirPlay route", ^{
        NSString *key = SGAirPlayProfileKey(); if (!key) return;
        SGSetEnabled([key stringByAppendingString:@".enabled"], !SGAirPlayKaraokeAllowed());
    });
    enable.value = ^NSString *{ return SGAirPlayKaraokeAllowed() ? @"On" : @"Off"; };
    SGModRow *slider = SGSliderRow(@"AirPlay lyrics delay", nil, 0, 10000, 25, ^double { return SGAirPlayLyricsDelay(); }, ^(double value) {
        NSString *key = SGAirPlayProfileKey(); if (key) SGSetInt([key stringByAppendingString:@".delay"], lround(value));
    }, ^NSString *(double value) { return [NSString stringWithFormat:@"%.0f ms", value]; });
    SGModRow *input = SGActionRow(@"Enter delay in milliseconds", nil, ^{
        NSString *key = SGAirPlayProfileKey(); if (!key) return;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"AirPlay lyrics delay" message:@"Play a song with timed lyrics. Increase the delay if the words appear before you hear them. Saved for this connected device or group." preferredStyle:UIAlertControllerStyleAlert];
        [alert addTextFieldWithConfigurationHandler:^(UITextField *field) { field.keyboardType = UIKeyboardTypeNumberPad; field.text = [NSString stringWithFormat:@"%ld", (long)SGAirPlayLyricsDelay()]; }];
        [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            NSString *text = alert.textFields.firstObject.text; NSScanner *scan = [NSScanner scannerWithString:text]; NSInteger ms;
            if ([scan scanInteger:&ms] && scan.isAtEnd && ms >= 0 && ms <= 10000) SGSetInt([key stringByAppendingString:@".delay"], ms);
        }]];
        [SGTopController() presentViewController:alert animated:YES completion:nil];
    });
    SGModRow *reset = SGActionRow(@"Reset this device's delay", nil, ^{ NSString *key = SGAirPlayProfileKey(); if (key) SGSetInt([key stringByAppendingString:@".delay"], 0); });
    return SGNotedSection(@"AirPlay calibration", @[route, profiles, SGActionRow(@"Tap to calibrate", @"Measure phone reaction time, then AirPlay delay", ^{ SGShowAirPlayTapTest(); }), enable, slider, input, reset], @"Connect AirPlay, enable the experiment, then play a song and adjust until its lyrics match the speaker. Each device or group keeps its own value, added to the normal Lyrics delay. This adjusts words, not the audio. Vocal processing over AirPlay is experimental; Spotify Connect is not supported. If sound breaks up, disable the experiment.");
}
