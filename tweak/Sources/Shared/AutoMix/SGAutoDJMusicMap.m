#import "SGAutoDJMusicMap.h"
#import <AVFoundation/AVFoundation.h>
#import "Shared/Sing/SGSingVocalActivity.h"

@interface SGMusicUnderstanding : NSObject
+ (BOOL)available;
+ (void)analyzeURL:(NSURL *)url sourceOffset:(double)offset duration:(double)duration
        completion:(void (^)(NSDictionary *map))completion;
@end

NSNotificationName const SGAutoDJMusicMapDidChangeNotification = @"spotifyglass.autodj.musicMapChanged";
static const NSInteger musicMapVersion = 4;

BOOL SGAutoDJMusicMapAvailable(void) { return [SGMusicUnderstanding available]; }

static BOOL validURI(NSString *uri) {
    if (![uri hasPrefix:@"spotify:track:"] || uri.length != 36) return NO;
    for (NSUInteger i=14; i<36; ++i) {
        unichar c=[uri characterAtIndex:i];
        if (!(c>='0' && c<='9') && !(c>='A' && c<='Z') && !(c>='a' && c<='z')) return NO;
    }
    return YES;
}

static NSURL *mapDirectory(void) {
    NSURL *cache = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    return [cache URLByAppendingPathComponent:@"CoviMusicUnderstanding-v1" isDirectory:YES];
}

static NSURL *mapURL(NSString *uri) {
    return [mapDirectory() URLByAppendingPathComponent:[[uri substringFromIndex:14] stringByAppendingPathExtension:@"plist"]];
}

static NSDictionary *storedMatch(NSString *uri) {
    if (!SGAutoDJMusicMapAvailable() || !validURI(uri)) return nil;
    NSDictionary *entry=[NSDictionary dictionaryWithContentsOfURL:mapURL(uri) error:NULL];
    if (![entry[@"map"] isKindOfClass:NSDictionary.class] || ![entry[@"identity"] isKindOfClass:NSDictionary.class]) return nil;
    NSString *name=entry[@"filename"];
    if (![name isKindOfClass:NSString.class] || !name.length || ![name isEqual:name.lastPathComponent]) return nil;
    NSURL *documents=[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *file=[[documents URLByAppendingPathComponent:@"Lossless" isDirectory:YES] URLByAppendingPathComponent:name];
    return [entry[@"identity"] isEqual:SGSingRecordingFileIdentity(file.path)] ? entry:nil;
}

BOOL SGAutoDJMusicMapMatchesFile(NSString *uri, NSString *path) {
    NSDictionary *entry=storedMatch(uri);
    return [entry[@"analysisVersion"] integerValue] == musicMapVersion &&
        [entry[@"identity"] isEqual:SGSingRecordingFileIdentity(path)];
}

// Reuse the recording identity and source offset previously established by
// acoustic matching. The same URI may resolve to a different local file later.
static NSCache *edgeCache(void) {
    static NSCache *cache; static dispatch_once_t once;
    dispatch_once(&once,^{cache=[NSCache new]; cache.countLimit=48;});
    return cache;
}
static NSArray *edgeKey(NSDictionary *entry, NSString *uri, double duration) {
    return @[uri,entry[@"identity"],entry[@"offset"],@(duration)];
}

NSDictionary *SGAutoDJMusicMapForTrack(NSString *uri, double duration) {
    if (!isfinite(duration) || duration <= 0) return nil;
    NSDictionary *entry=storedMatch(uri);
    NSDictionary *map=entry[@"map"];
    NSNumber *end=map[@"sourceEnd"];
    if (![end isKindOfClass:NSNumber.class] || !isfinite(end.doubleValue) || fabs(end.doubleValue-duration)>.5) return nil;
    if (map[@"leadingSilenceSeconds"] || !entry[@"offset"]) return map;
    NSDictionary *edges=[edgeCache() objectForKey:edgeKey(entry,uri,duration)];
    if (!edges.count) return map;
    NSMutableDictionary *result=[map mutableCopy]; [result addEntriesFromDictionary:edges]; return result;
}

// Analysis runs once per verified file/offset. A second song can wait behind the one using Apple's model.
static NSDictionary *activeJob;
static NSDictionary *nextJob;

// Only measure verified, source-aligned local recordings. A quiet window
// ending at the scan limit proves at least that much silence.
static NSDictionary *measuredEdges(NSString *path, double duration, double offset) {
    AVAudioFile *file=[[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:path]
        commonFormat:AVAudioPCMFormatFloat32 interleaved:NO error:NULL];
    double rate=file.processingFormat.sampleRate;
    if (!file || rate<=0 || fabs(offset)>1/rate || fabs(file.length/rate-duration)>.01) return nil;
    AVAudioFrameCount n=(AVAudioFrameCount)MIN(file.length,round(rate*4));
    if (!n) return nil;
    AVAudioPCMBuffer *buffer=[[AVAudioPCMBuffer alloc] initWithPCMFormat:file.processingFormat frameCapacity:n];
    double seconds[2]={0};
    for (int end=0;end<2;end++) {
        file.framePosition=end ? file.length-n : 0;
        if (![file readIntoBuffer:buffer frameCount:n error:NULL] || buffer.frameLength!=n || !buffer.floatChannelData) return nil;
        AVAudioFrameCount quiet=0;
        for (;quiet<n;quiet++) {
            NSUInteger k=end ? n-1-quiet : quiet;
            BOOL silent=YES;
            for (NSUInteger c=0;c<buffer.format.channelCount;c++)
                if (!(fabsf(buffer.floatChannelData[c][k])<=0.0001f)) { silent=NO; break; }
            if (!silent) break;
        }
        seconds[end]=quiet/rate;
    }
    return @{@"leadingSilenceSeconds":@(seconds[0]),@"trailingSilenceSeconds":@(seconds[1])};
}

void SGAutoDJPrecomputeMatchedEdges(NSString *uri, double duration) {
    if (!isfinite(duration) || duration<=0) return;
    NSDictionary *entry=storedMatch(uri);
    if (!entry[@"offset"] || entry[@"map"][@"leadingSilenceSeconds"] ||
        fabs([entry[@"map"][@"sourceEnd"] doubleValue]-duration)>.01) return;
    NSArray *key=edgeKey(entry,uri,duration);
    if ([edgeCache() objectForKey:key]) return;
    NSURL *docs=[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSString *path=[[docs URLByAppendingPathComponent:@"Lossless"] URLByAppendingPathComponent:entry[@"filename"]].path;
    NSDictionary *edges=measuredEdges(path,duration,[entry[@"offset"] doubleValue]);
    if ([entry[@"identity"] isEqual:SGSingRecordingFileIdentity(path)]) [edgeCache() setObject:edges?:@{} forKey:key];
}

static void startJob(NSDictionary *job) {
    activeJob=job;
    NSString *uri=job[@"uri"], *path=job[@"path"];
    [SGMusicUnderstanding analyzeURL:[NSURL fileURLWithPath:path] sourceOffset:[job[@"offset"] doubleValue]
        duration:[job[@"duration"] doubleValue] completion:^(NSDictionary *map) {
        BOOL saved=NO;
        if (map && [job[@"identity"] isEqual:SGSingRecordingFileIdentity(path)]) {
            NSURL *dir=mapDirectory();
            NSFileManager *fm=NSFileManager.defaultManager;
            [fm createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:NULL];
            NSMutableDictionary *enriched=[map mutableCopy];
            NSDictionary *edges=measuredEdges(path,[job[@"duration"] doubleValue],[job[@"offset"] doubleValue]);
            if (edges) [enriched addEntriesFromDictionary:edges];
            NSDictionary *entry=@{@"map":enriched, @"identity":job[@"identity"], @"filename":path.lastPathComponent,
                @"offset":job[@"offset"], @"analysisVersion":@(musicMapVersion)};
            // Binary plist preserves the subsecond modification time in the acoustic proof.
            NSData *bytes=[NSPropertyListSerialization dataWithPropertyList:entry format:NSPropertyListBinaryFormat_v1_0
                options:0 error:NULL];
            saved=[bytes writeToURL:mapURL(uri) options:NSDataWritingAtomic error:NULL];
            NSArray<NSURL *> *files=[fm contentsOfDirectoryAtURL:dir includingPropertiesForKeys:@[NSURLContentModificationDateKey]
                options:NSDirectoryEnumerationSkipsHiddenFiles error:NULL];
            if (files.count>48) {
                NSArray<NSURL *> *ordered=[files sortedArrayUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
                    NSDate *left=nil,*right=nil;
                    [a getResourceValue:&left forKey:NSURLContentModificationDateKey error:NULL];
                    [b getResourceValue:&right forKey:NSURLContentModificationDateKey error:NULL];
                    return [left compare:right];
                }];
                for (NSUInteger i=0; i<ordered.count-48; i++) [fm removeItemAtURL:ordered[i] error:NULL];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            activeJob=nil;
            NSDictionary *pending=nextJob; nextJob=nil;
            if (pending && [pending[@"identity"] isEqual:SGSingRecordingFileIdentity(pending[@"path"])]) startJob(pending);
            if (saved) [NSNotificationCenter.defaultCenter postNotificationName:SGAutoDJMusicMapDidChangeNotification object:uri];
        });
    }];
}

SGAutoDJMusicMapRequest SGAutoDJAnalyzeMatchedMusic(NSString *uri, NSString *path, NSDictionary *identity, double offset, double duration) {
    if (!NSThread.isMainThread || !SGAutoDJMusicMapAvailable() || !validURI(uri) || !path.length || !identity ||
        !isfinite(offset) || fabs(offset)>.5 || !isfinite(duration) || duration<4 || duration>900 ||
        NSProcessInfo.processInfo.thermalState>=NSProcessInfoThermalStateSerious ||
        ![identity isEqual:SGSingRecordingFileIdentity(path)]) return SGMusicMapDeferred;
    NSDictionary *job=@{@"uri":uri, @"path":path, @"identity":identity, @"offset":@(offset), @"duration":@(duration)};
    for (NSDictionary *pending in @[activeJob ?: @{}, nextJob ?: @{}]) {
        if ([pending[@"uri"] isEqual:uri] && [pending[@"identity"] isEqual:identity] &&
            fabs([pending[@"offset"] doubleValue]-offset)<=.25) return SGMusicMapPending;
    }
    if (activeJob && nextJob) return SGMusicMapDeferred;
    NSDictionary *stored=storedMatch(uri);
    if ([stored[@"analysisVersion"] integerValue] == musicMapVersion &&
        [stored[@"identity"] isEqual:identity] && fabs([stored[@"offset"] doubleValue]-offset)<=.25 &&
        fabs([stored[@"map"][@"sourceEnd"] doubleValue]-duration)<=.5) return SGMusicMapCached;
    if (activeJob) nextJob=job;
    else startJob(job);
    return SGMusicMapStarted;
}

NSDictionary *SGDJMatchedFile(NSString *uri) {
    NSDictionary *entry=storedMatch(uri);
    if (![entry[@"offset"] isKindOfClass:NSNumber.class] ||
        [entry[@"analysisVersion"] integerValue]!=musicMapVersion) return nil;
    NSURL *dir=[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *file=[[dir URLByAppendingPathComponent:@"Lossless"] URLByAppendingPathComponent:entry[@"filename"]];
    return @{@"file":file,@"offset":entry[@"offset"],@"identity":entry[@"identity"]};
}
