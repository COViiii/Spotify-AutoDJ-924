// Leave the system screenshot, manual Share and other notifications intact.
// Spotify 9.2.4 uses ScreenshotDetectionImpl for the player and entity pages.
#import <UIKit/UIKit.h>
#import <dlfcn.h>

static BOOL SGShareListener(id observer) {
    NSString *name=NSStringFromClass([observer class]);
    return [name containsString:@"ScreenshotDetectionImpl"] ||
           [name hasSuffix:@"LyricsScreenshotHandler"] ||
           [name hasSuffix:@"DaylistScreenshotHandler"];
}

%hook NSNotificationCenter
- (void)addObserver:(id)observer selector:(SEL)selector name:(NSNotificationName)name object:(id)object {
    if ([name isEqualToString:UIApplicationUserDidTakeScreenshotNotification] && SGShareListener(observer)) return;
    %orig;
}
// The 9.2.4 share service registers a block directly from the Spotify executable.
// Return a removable token as usual. Do not intercept UIKit's own observers.
- (id)addObserverForName:(NSNotificationName)name object:(id)object queue:(NSOperationQueue *)queue
              usingBlock:(void (^)(NSNotification *))block {
    if ([name isEqualToString:UIApplicationUserDidTakeScreenshotNotification] &&
        self == NSNotificationCenter.defaultCenter && !object) {
        Dl_info image={0};
        if (dladdr(__builtin_return_address(0), &image) && image.dli_fname &&
            [@(image.dli_fname).lastPathComponent isEqualToString:@"Spotify"]) {
            block = ^(__unused NSNotification *event) {};
        }
    }
    return %orig;
}
%end
