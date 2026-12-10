#import "SGSingVocalActivity.h"
#import "SGSingSeparator.h"
#import "SGSingLoader.h"
#import "Sing.h"
#import "Core/SGPrefs.h"
#import <AudioToolbox/AudioToolbox.h>
#import <CoreML/CoreML.h>
#import <UIKit/UIKit.h>

static NSString *const cacheKey = @"spotifyglass.sing.matchedVocalPhrases.v1";
static const double maxClockOffset = .5;

NSDictionary *SGSingRecordingFileIdentity(NSString *path) {
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL];
    if (![attrs[NSFileType] isEqual:NSFileTypeRegular] || !attrs[NSFileSystemFileNumber] ||
        !attrs[NSFileModificationDate] || !attrs[NSFileSize]) return nil;
    return @{@"inode":attrs[NSFileSystemFileNumber], @"mtime":attrs[NSFileModificationDate], @"size":attrs[NSFileSize]};
}

static BOOL validTrack(NSString *uri) {
    if (![uri hasPrefix:@"spotify:track:"] || uri.length != 36) return NO;
    NSString *identifier = [uri substringFromIndex:14];
    return [identifier rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"].invertedSet].location == NSNotFound;
}

NSArray<NSDictionary *> *SGSingVocalActivityForTrack(NSString *uri, double sourceDuration) {
    if (!SGFlag(SGKeySingMixVocalActivity, NO) || !validTrack(uri) || !isfinite(sourceDuration) || sourceDuration <= 0) return nil;
    NSDictionary *entry = [NSUserDefaults.standardUserDefaults dictionaryForKey:cacheKey][uri];
    if (![entry isKindOfClass:NSDictionary.class] || ![entry[@"sourceEnd"] isKindOfClass:NSNumber.class]) return nil;
    double endOfSource = [entry[@"sourceEnd"] doubleValue];
    NSArray *phrases = entry[@"phrases"];
    if (!isfinite(endOfSource) || fabs(endOfSource-sourceDuration) > maxClockOffset ||
        ![phrases isKindOfClass:NSArray.class] || phrases.count > 144) return nil;
    double last = 0;
    for (NSDictionary *phrase in phrases) {
        if (![phrase isKindOfClass:NSDictionary.class] || ![phrase[@"start"] isKindOfClass:NSNumber.class] ||
            ![phrase[@"end"] isKindOfClass:NSNumber.class] || ![phrase[@"weight"] isEqual:@.5]) return nil;
        double start = [phrase[@"start"] doubleValue], end = [phrase[@"end"] doubleValue];
        if (!isfinite(start) || !isfinite(end) || start < last || end <= start || end > endOfSource + .001) return nil;
        last = end;
    }
    return phrases;
}

NSDictionary *SGSingAnalyzeSourceFile(NSURL *url, SGSingSeparator *separator, double offset, BOOL (^keepGoing)(void)) {
    if (!separator || !url.isFileURL || !isfinite(offset) || fabs(offset) > maxClockOffset || !keepGoing || !keepGoing()) return nil;
    ExtAudioFileRef file = NULL;
    if (ExtAudioFileOpenURL((__bridge CFURLRef)url, &file) != noErr) return nil;
    AudioStreamBasicDescription original = {0};
    UInt32 size = sizeof(original);
    SInt64 frames = 0;
    OSStatus status = ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &size, &original);
    size = sizeof(frames);
    if (!status) status = ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileLengthFrames, &size, &frames);
    double duration = original.mSampleRate > 0 ? frames / original.mSampleRate : 0;
    AudioStreamBasicDescription client = {kSGSingRate, kAudioFormatLinearPCM,
        kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved, 4, 1, 4, 2, 32, 0};
    if (!status) status = ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, sizeof(client), &client);
    if (status || !isfinite(duration) || duration < 2 || duration > 3600 || original.mChannelsPerFrame != 2 ||
        (original.mFormatID != kAudioFormatFLAC && original.mFormatID != kAudioFormatAppleLossless)) {
        ExtAudioFileDispose(file);
        return nil;
    }
    NSMutableData *scratch = [NSMutableData dataWithLength:kSGSingWindowFrames * 4 * sizeof(float)];
    float *left = scratch.mutableBytes, *right = left + kSGSingWindowFrames;
    float *voiceL = right + kSGSingWindowFrames, *voiceR = voiceL + kSGSingWindowFrames;
    struct { UInt32 count; AudioBuffer buffers[2]; } buffers = {2, {{1,0,left},{1,0,right}}};
    NSMutableArray *phrases = [NSMutableArray array];
    // Skip the middle of long tracks. A missing region never supplies evidence of silence.
    for (int sec = 0; sec + 2 <= duration; sec += 2) { @autoreleasepool {
        if (sec >= 36 && sec + 2 <= duration - 36) continue;
        if (!keepGoing() || ExtAudioFileSeek(file, llround(sec * original.mSampleRate)) != noErr) { status = -1; break; }
        UInt32 count = kSGSingWindowFrames;
        buffers.buffers[0].mDataByteSize = buffers.buffers[1].mDataByteSize = count * sizeof(float);
        status = ExtAudioFileRead(file, &count, (AudioBufferList *)&buffers);
        if (status || count != kSGSingWindowFrames || ![separator separateLeft:left right:right
            vocalsLeft:voiceL vocalsRight:voiceR error:NULL]) { status = -1; break; }
        for (int half = 0; half < 4; ++half) {
            const int n = kSGSingRate / 2, begin = half * n;
            double voice = 0, backing = 0;
            for (int i = begin; i < begin+n; ++i) {
                double v = voiceL[i], w = voiceR[i], a = left[i]-v, b = right[i]-w;
                voice += v*v + w*w; backing += a*a + b*b;
            }
            // Positive, prominent vocal estimates only: -36 dBFS RMS and no more
            // than 10 dB below the estimated accompaniment. This is not a speech label.
            if (!isfinite(voice) || !isfinite(backing) || voice < 2*n*.00025119 || voice < .1*backing) continue;
            double start = fmax(0, sec + .5*half + offset), end = sec + .5*(half+1) + offset;
            NSDictionary *previous = phrases.lastObject;
            if (previous && fabs([previous[@"end"] doubleValue]-start) < .001) {
                start = [previous[@"start"] doubleValue]; [phrases removeLastObject];
            }
            if (end > start) [phrases addObject:@{@"start":@(start),@"end":@(end),@"weight":@.5}];
        }
    }}
    ExtAudioFileDispose(file);
    return status || !keepGoing() ? nil : @{@"sourceEnd":@(duration + offset), @"phrases":phrases};
}

void SGSingAnalyzeMatchedRecording(NSString *uri, NSString *path, NSDictionary *identity, double offset) {
    // The acoustic matcher completes on the main queue. Only one background job may own a model.
    static BOOL working;
    if (!NSThread.isMainThread || working || !SGFlag(SGKeySingMixVocalActivity, NO) || !validTrack(uri) ||
        !isfinite(offset) || fabs(offset) > maxClockOffset || !identity ||
        ![identity isEqual:SGSingRecordingFileIdentity(path)] || SGSingLoaderCurrentState() != SGSingLoaderIdle ||
        SGSingOn() || !SGSingLoaderHasRoom() || NSProcessInfo.processInfo.thermalState >= NSProcessInfoThermalStateSerious ||
        UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    NSURL *modelURL = SGSingModelURL();
    if (!modelURL) return;
    NSString *model = modelURL.lastPathComponent;
    NSDictionary *entry = [NSUserDefaults.standardUserDefaults dictionaryForKey:cacheKey][uri];
    if ([entry[@"identity"] isEqual:identity] && [entry[@"model"] isEqual:model] &&
        fabs([entry[@"offset"] doubleValue]-offset) <= .25) return;
    working = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{ @autoreleasepool {
        BOOL (^available)(void) = ^BOOL{
            __block BOOL active;
            dispatch_sync(dispatch_get_main_queue(), ^{
                active = SGFlag(SGKeySingMixVocalActivity, NO) && !SGSingOn() &&
                    SGSingLoaderCurrentState() == SGSingLoaderIdle &&
                    UIApplication.sharedApplication.applicationState == UIApplicationStateActive &&
                    NSProcessInfo.processInfo.thermalState < NSProcessInfoThermalStateSerious;
            });
            return active;
        };
        MLModelConfiguration *config = [MLModelConfiguration new];
        config.computeUnits = MLComputeUnitsCPUOnly;
        MLModel *ml = available() ? [MLModel modelWithContentsOfURL:modelURL configuration:config error:NULL] : nil;
        SGSingSeparator *separator = ml ? [[SGSingSeparator alloc] initWithModel:ml] : nil;
        NSDictionary *analysis = separator ? SGSingAnalyzeSourceFile([NSURL fileURLWithPath:path], separator, offset, available) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            working = NO;
            if (!analysis || !SGFlag(SGKeySingMixVocalActivity,NO) || ![identity isEqual:SGSingRecordingFileIdentity(path)]) return;
            NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
            NSMutableDictionary *cache = [[defaults dictionaryForKey:cacheKey] mutableCopy] ?: [NSMutableDictionary dictionary];
            NSMutableDictionary *saved = [analysis mutableCopy];
            [saved addEntriesFromDictionary:@{@"model":model,@"identity":identity,@"offset":@(offset),@"created":NSDate.date}];
            cache[uri] = saved;
            if (cache.count > 48) {
                NSArray *oldest = [cache keysSortedByValueUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b){
                    return [a[@"created"] compare:b[@"created"]];
                }];
                [cache removeObjectForKey:oldest.firstObject];
            }
            [defaults setObject:cache forKey:cacheKey];
        });
    }});
}
