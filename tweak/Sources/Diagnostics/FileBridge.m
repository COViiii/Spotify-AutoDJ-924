// Explicit SG_DRIVER builds only. CoreDevice's app-container service requires a trusted paired host.
// One request at a time, UUID replay protection, bounded JSON and atomic replies. No LAN exposure.
#if SG_DRIVER
#import "Diagnostics.h"

void SGDriverStartFileBridge(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/spotifyglass-driver"];
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
        NSString *request = [dir stringByAppendingPathComponent:@"request.json"];
        NSString *reply = [dir stringByAppendingPathComponent:@"response.json"];
        // Never replay a command left by an earlier process.
        [NSFileManager.defaultManager removeItemAtPath:request error:NULL];
        NSData *ready = [NSJSONSerialization dataWithJSONObject:@{@"ready":@YES,
            @"processID":@(NSProcessInfo.processInfo.processIdentifier),
            @"readyAt":@(NSDate.date.timeIntervalSince1970),
            @"protocol":@1, @"build":@"smart-autodj-device-probe-67"} options:0 error:NULL];
        [ready writeToFile:[dir stringByAppendingPathComponent:@"ready.json"] options:NSDataWritingAtomic error:NULL];
        static dispatch_source_t timer;
        __block NSString *lastID = nil;
        timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
            dispatch_queue_create("vitrine.driver.files", DISPATCH_QUEUE_SERIAL));
        // Diagnostic queue witnesses expire after one second. A one-second
        // polling period makes a read-then-admit round trip systematically stale.
        dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 10, NSEC_PER_SEC / 100);
        dispatch_source_set_event_handler(timer, ^{
            @autoreleasepool {
                NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:request error:NULL];
                if (!attrs || [attrs fileSize] > 65536) return;
                NSData *raw = [NSData dataWithContentsOfFile:request];
                if (!raw || raw.length > 65536) return;
                id object = [NSJSONSerialization JSONObjectWithData:raw options:0 error:NULL];
                if (![object isKindOfClass:NSDictionary.class]) return;
                NSString *identifier = object[@"id"], *command = object[@"command"];
                NSDictionary *params = object[@"params"] ?: @{};
                if (![identifier isKindOfClass:NSString.class] || ![[NSUUID alloc] initWithUUIDString:identifier] ||
                    [identifier isEqual:lastID] || ![command isKindOfClass:NSString.class] ||
                    !SGDriverHandles(command) || ![params isKindOfClass:NSDictionary.class]) return;
                for (id key in params) if (![key isKindOfClass:NSString.class] ||
                    ![params[key] isKindOfClass:NSString.class]) return;
                lastID = identifier;
                NSData *result = SGDriverRun(command, params);
                id answer = result ? [NSJSONSerialization JSONObjectWithData:result options:0 error:NULL] : nil;
                NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"id":identifier,
                    @"result":answer ?: @{@"ok":@NO, @"error":@"No driver reply"}} options:0 error:NULL];
                [data writeToFile:reply options:NSDataWritingAtomic error:NULL];
            }
        });
        dispatch_resume(timer);
    });
}
#endif
