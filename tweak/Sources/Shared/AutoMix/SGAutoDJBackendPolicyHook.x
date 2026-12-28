// Launch-bound Smart AutoDJ backend policy: keeps core-list-player.enable_list_player
// disabled so Spotify 9.2.4 uses ContextPlayer instead of ListPlayer (whose
// UpdateContextTrack returns error 36). Never modifies account attributes,
// Premium status, authentication, or any unrelated remote-config flag.
#import "Core/SGCore.h"
#import "AutoMix.h"
#import "SGAutoDJBackendPolicy.h"
#import <os/lock.h>

static BOOL smartAutoDJBackendPolicyActive(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    return SGAutoDJBackendPolicyEnabled(
        [defaults boolForKey:SGKeyAutoMix],
        [defaults integerForKey:SGKeyAutoMixStyle],
        [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"]);

    // State read only, no writes that spike the UI state object
}

static BOOL isPolicyURL(NSURL *url) {
    NSString *path = url.path;
    if (!path.length) return NO;
    return [path containsString:@"remote-config-resolver/v3/configuration"] ||
           [path containsString:@"/v1/customize"] ||
           [path containsString:@"/bootstrap"];
}

static os_unfair_lock sg_policyBufLock = OS_UNFAIR_LOCK_INIT;
static NSMapTable<NSURLSessionTask *, NSMutableData *> *sg_policyBuffers;
static NSHashTable<NSURLSessionTask *> *sg_policyDelivering;

static BOOL isDeliveringTask(NSURLSessionTask *task) {
    os_unfair_lock_lock(&sg_policyBufLock);
    BOOL yes = sg_policyDelivering && [sg_policyDelivering containsObject:task];
    os_unfair_lock_unlock(&sg_policyBufLock);
    return yes;
}

static void setDeliveringTask(NSURLSessionTask *task, BOOL active) {
    os_unfair_lock_lock(&sg_policyBufLock);
    if (!sg_policyDelivering) {
        sg_policyDelivering = [NSHashTable weakObjectsHashTable];
    }
    if (active) [sg_policyDelivering addObject:task];
    else [sg_policyDelivering removeObject:task];
    os_unfair_lock_unlock(&sg_policyBufLock);
}

static void appendPolicyBuffer(NSURLSessionTask *task, NSData *data) {
    os_unfair_lock_lock(&sg_policyBufLock);
    if (!sg_policyBuffers) {
        sg_policyBuffers = [NSMapTable weakToStrongObjectsMapTable];
    }
    NSMutableData *buf = [sg_policyBuffers objectForKey:task];
    if (!buf) {
        buf = [NSMutableData data];
        [sg_policyBuffers setObject:buf forKey:task];
    }
    if (data.length) [buf appendData:data];
    os_unfair_lock_unlock(&sg_policyBufLock);
}

static NSMutableData *takePolicyBuffer(NSURLSessionTask *task) {
    os_unfair_lock_lock(&sg_policyBufLock);
    NSMutableData *buf = sg_policyBuffers ? [sg_policyBuffers objectForKey:task] : nil;
    if (buf) [sg_policyBuffers removeObjectForKey:task];
    os_unfair_lock_unlock(&sg_policyBufLock);
    return buf;
}

static void deliverPatchedIfBuffered(id delegate, NSURLSession *session, NSURLSessionTask *task, NSError *error) {
    NSMutableData *buf = takePolicyBuffer(task);
    if (!buf) return;
    NSURL *url = task.currentRequest.URL ?: task.originalRequest.URL;
    NSData *deliver = buf;
    if (!error && buf.length) {
        NSData *patched = SGAutoDJBackendPolicyPatchResponse(url, buf, smartAutoDJBackendPolicyActive());
        if (patched) {
            deliver = patched;
            SGLog(@"autodj backend policy: patched enable_list_player=false in %@", url.path);
        }
    }
    if (deliver.length && [task isKindOfClass:NSURLSessionDataTask.class]) {
        setDeliveringTask(task, YES);
        @try {
            [(id<NSURLSessionDataDelegate>)delegate URLSession:session
                                                      dataTask:(NSURLSessionDataTask *)task
                                                didReceiveData:deliver];
        } @finally {
            setDeliveringTask(task, NO);
        }
    }
}

static void syncCachedPropertiesFiles(void) {
    if (!smartAutoDJBackendPolicyActive()) return;
    NSString *appSupport = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    if (!appSupport.length) return;
    NSString *usersDir = [appSupport stringByAppendingPathComponent:@"PersistentCache/Users"];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:usersDir error:NULL];
    for (NSString *entry in entries) {
        NSString *propsPath = [[usersDir stringByAppendingPathComponent:entry] stringByAppendingPathComponent:@"properties.bin"];
        NSData *raw = [NSData dataWithContentsOfFile:propsPath];
        if (!raw.length) continue;
        NSData *patched = SGAutoDJBackendPolicyPatchCachedProperties(raw, YES);
        if (patched && patched != raw && ![patched isEqualToData:raw]) {
            if ([patched writeToFile:propsPath atomically:YES]) {
                SGLog(@"autodj backend policy: disabled core-list-player.enable_list_player in cached properties.bin");
            }
        }
    }
}

%hook SPTDataLoaderService
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    if (!isDeliveringTask(task) && smartAutoDJBackendPolicyActive() &&
        isPolicyURL(task.currentRequest.URL ?: task.originalRequest.URL)) {
        appendPolicyBuffer(task, data);
        return;
    }
    %orig;
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    deliverPatchedIfBuffered(self, session, task, error);
    %orig;
}
%end

%hook _TtC26Connectivity_HttpClientKit20HttpClientURLSession
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    if (!isDeliveringTask(task) && smartAutoDJBackendPolicyActive() &&
        isPolicyURL(task.currentRequest.URL ?: task.originalRequest.URL)) {
        appendPolicyBuffer(task, data);
        return;
    }
    %orig;
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    deliverPatchedIfBuffered(self, session, task, error);
    %orig;
}
%end

%ctor {
    syncCachedPropertiesFiles();
    SGRegisterFlagForcer(NO, ^id(NSString *key) {
        if (smartAutoDJBackendPolicyActive() &&
            [key isEqualToString:@"core-list-player.enable_list_player"]) {
            return @NO;
        }
        return nil;
    }, nil);
    %init;
}
