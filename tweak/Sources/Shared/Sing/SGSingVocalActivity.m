#import "SGSingVocalActivity.h"
#import "SGSingSeparator.h"
#import "SGSingLoader.h"
#import "Sing.h"
#import "Core/SGPrefs.h"
#import <AudioToolbox/AudioToolbox.h>
#import <CoreML/CoreML.h>
#import <UIKit/UIKit.h>

static NSString *const cacheKey = @"spotifyglass.sing.matchedVocalPhrases.v2";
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
        ![phrases isKindOfClass:NSArray.class] || phrases.count > 288) return nil;
    double last = 0;
    for (NSDictionary *phrase in phrases) {
        if (![phrase isKindOfClass:NSDictionary.class] || ![phrase[@"start"] isKindOfClass:NSNumber.class] ||
            ![phrase[@"end"] isKindOfClass:NSNumber.class] || ![phrase[@"weight"] isEqual:@.5] ||
            ![phrase[@"prominence"] isKindOfClass:NSNumber.class] ||
            !([phrase[@"prominence"] doubleValue]>=0 && [phrase[@"prominence"] doubleValue]<=1)) return nil;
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
        for (int block = 0; block < 8; ++block) {
            const int n = kSGSingRate / 4, begin = block * n;
            double voice = 0, backing = 0;
            for (int i = begin; i < begin+n; ++i) {
                double v = voiceL[i], w = voiceR[i], a = left[i]-v, b = right[i]-w;
                voice += v*v + w*w; backing += a*a + b*b;
            }
            // Positive, prominent vocal estimates only: -36 dBFS RMS and no more
            // than 10 dB below the estimated accompaniment. This is not a speech label.
            if (!isfinite(voice) || !isfinite(backing) || voice < 2*n*.00025119 || voice < .1*backing) continue;
            double start = fmax(0, sec + .25*block + offset), end = sec + .25*(block+1) + offset;
            // A continuous level estimate, never a claim about emotion or genre.
            double rms=sqrt(voice/(2.*n));
            double prominence=.55*fmin(1.,rms/.14)+.45*voice/(voice+backing);
            NSDictionary *previous = phrases.lastObject;
            if (previous && fabs([previous[@"end"] doubleValue]-start) < .001 &&
                fabs([previous[@"prominence"] doubleValue]-prominence)<.12) {
                prominence=fmax(prominence,[previous[@"prominence"] doubleValue]);
                start = [previous[@"start"] doubleValue]; [phrases removeLastObject];
            }
            if (end > start) [phrases addObject:@{@"start":@(start),@"end":@(end),@"weight":@.5,@"prominence":@(prominence)}];
        }
    }}
    ExtAudioFileDispose(file);
    return status || !keepGoing() ? nil : @{@"sourceEnd":@(duration + offset), @"phrases":phrases};
}

static BOOL working;
void SGSingAnalyzeMatchedRecording(NSString *uri, NSString *path, NSDictionary *identity, double offset) {
    // The acoustic matcher completes on the main queue. Only one background job may own a model.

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

#import "Shared/AutoMix/SGAutoDJMusicMap.h"
#import "Shared/AutoMix/SGAutoDJTaste.h"
#import "Shared/AutoMix/SGAutoDJLiveAccent.h"
#import <AVFoundation/AVFoundation.h>

// Overlap-add model windows off the audio thread. Pad only the last partial
// model window, never assume the recording extends beyond the verified read.
static NSMutableData *previewDeck(NSDictionary *match, double at, SGSingSeparator *separator,
                                   BOOL (^available)(void), UInt32 previewFrames) {
    NSURL *url=match[@"file"];
    if (!url || ![match[@"identity"] isEqual:SGSingRecordingFileIdentity(url.path)]) return nil;
    double start=at-[match[@"offset"] doubleValue];
    if (!isfinite(start) || start<0 || start>900) return nil;
    ExtAudioFileRef file=NULL;
    if (ExtAudioFileOpenURL((__bridge CFURLRef)url,&file)) return nil;
    AudioStreamBasicDescription src={0}, dst={44100,kAudioFormatLinearPCM,
        kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,4,1,4,2,32,0};
    UInt32 size=sizeof(src), n=previewFrames;
    NSMutableData *data=[NSMutableData dataWithLength:n*4*sizeof(float)];
    float *raw=data.mutableBytes, *voice=raw+2*n;
    struct { UInt32 count; AudioBuffer buffers[2]; } buffers={2,{{1,n*4,raw},{1,n*4,raw+n}}};
    BOOL ok=!ExtAudioFileGetProperty(file,kExtAudioFileProperty_FileDataFormat,&size,&src) &&
        src.mChannelsPerFrame==2 && src.mSampleRate>0 &&
        !ExtAudioFileSetProperty(file,kExtAudioFileProperty_ClientDataFormat,sizeof(dst),&dst) &&
        !ExtAudioFileSeek(file,llround(start*src.mSampleRate)) &&
        !ExtAudioFileRead(file,&n,(AudioBufferList *)&buffers) && n==previewFrames;
    ExtAudioFileDispose(file);
    if (!ok) return nil;
    if (!separator) return data;
    NSMutableData *scratch=[NSMutableData dataWithLength:4*kSGSingWindowFrames*sizeof(float)];
    float *v=scratch.mutableBytes, *input=v+2*kSGSingWindowFrames;
    for (int j=0;j==0 || (UInt32)(j*66150+22050)<n;j++) { @autoreleasepool {
        int pos=j*66150;
        int count=MIN(kSGSingWindowFrames,(int)n-pos);
        memset(input,0,2*kSGSingWindowFrames*sizeof(float));
        for (int c=0;c<2;c++) memcpy(input+c*kSGSingWindowFrames,raw+c*n+pos,count*sizeof(float));
        if (!available() || ![separator separateLeft:input right:input+kSGSingWindowFrames vocalsLeft:v
                vocalsRight:v+kSGSingWindowFrames error:NULL]) return nil;
        for (int c=0;c<2;c++) for (int i=0;i<count;i++) {
            int k=c*n+pos+i;
            double w=j && i<22050 ? i/22050. : 1.;
            voice[k]=(1-w)*voice[k]+w*v[c*kSGSingWindowFrames+i];
        }
    }}
    return data;
}
static NSDictionary *renderPair(NSDictionary *pair, NSString *style, float depth, NSURL *modelURL, BOOL (^available)(void)) {
    NSDictionary *a=SGDJMatchedFile(pair[@"uri"]), *b=SGDJMatchedFile(pair[@"nextURI"]);
    if (!a || !b || !available()) return nil;
    SGStemMode mode=SGDJStemKind(style);
    SGSingSeparator *separator=nil;
    if (mode) {
        MLModelConfiguration *config=[MLModelConfiguration new];
        config.computeUnits=MLComputeUnitsCPUAndNeuralEngine;
        MLModel *model=[MLModel modelWithContentsOfURL:modelURL configuration:config error:NULL];
        if (!model || !available()) return nil;
        separator=[[SGSingSeparator alloc] initWithModel:model];
        if (!separator) return nil;
    }
    double beat=[pair[@"mixBeatSeconds"] doubleValue];
    double span=fmin(35.,[pair[@"durationMs"] doubleValue]/1000.);
    if (!(span>=1.5 && span<=35)) return nil;
    UInt32 n=(UInt32)llround(44100*span);
    NSMutableData *first=previewDeck(a,[pair[@"startAms"] doubleValue]/1000.,separator,available,n);
    if (!first || !available()) return nil;
    NSMutableData *second=previewDeck(b,[pair[@"startBms"] doubleValue]/1000.,separator,available,n);
    if (!second || !available()) return nil;
    float *x=first.mutableBytes, *y=second.mutableBytes;
    NSMutableData *output=[NSMutableData dataWithLength:2*n*sizeof(float)];
    NSMutableData *mono=[NSMutableData dataWithLength:n*sizeof(float)];
    float *mix=output.mutableBytes,*ref=mono.mutableBytes;
    for (UInt32 i=0;i<n;i++) ref[i]=.5f*(x[i]+x[n+i]);
    double pivot=[pair[@"dj"][@"pivot"] doubleValue];
    if (!(pivot>beat && pivot<span-beat)) pivot=span*.5;
    if (mode==SGStemExtended || mode==SGStemMashup)
        pivot=floor((span-2*beat)/(4*beat))*4*beat;
    if (mode) {
        if (!SGStemRender(x,y,n,n,beat,pivot,mode,depth,mix)) return nil;
    } else {
        // Audition an approximate equal-power handoff. Spotify keeps ownership
        // of the original curves and any native EQ during actual playback.
        for (UInt32 i=0;i<n;i++) {
            double u=(i+.5)/n*M_PI_2;
            for (int c=0;c<2;c++) {
                int k=i+c*n;
                mix[2*i+c]=tanh(.86*(x[k]*cos(u)+y[k]*sin(u)));
            }
        }
        SGDJAccent kind=SGDJKind(style);
        if (SGDJTimedManual(kind,beat,span)) beat=fmin(.46,(span-.10)/4.);
        SGDJAccentPlan plan=SGDJAccentSchedule(kind,beat,0,span);
        if (kind!=SGDJEcho && pivot>=plan.period*plan.cycles && pivot<span-.08)
            plan.wait=pivot-plan.period*plan.cycles;
        if (kind && !SGDJAccentPreview(mix,n,44100,plan,depth)) return nil;
    }
    return @{@"pcm":output,@"ref":mono,@"frames":@(n)};
}
static NSURL *exportPair(NSDictionary *render) {
    UInt32 n=[render[@"frames"] unsignedIntValue];
    if (!n) return nil;
    const float *mix=[render[@"pcm"] bytes];
    AVAudioFormat *format=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:44100 channels:2];
    AVAudioPCMBuffer *output=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:n];
    if (!output.floatChannelData) return nil;
    output.frameLength=n;
    for (int c=0;c<2;c++) for (UInt32 i=0;i<n;i++) {
        double fade=fmin(1.,fmin(i,n-1-i)/4410.);
        output.floatChannelData[c][i]=fade*mix[2*i+c];
    }
    NSURL *dir=[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES];
    NSURL *url=[dir URLByAppendingPathComponent:[NSString stringWithFormat:@"AutoDJ-%@.wav",NSUUID.UUID.UUIDString]];
    AVAudioFile *file=[[AVAudioFile alloc] initForWriting:url settings:format.settings error:NULL];
    if (![file writeFromBuffer:output error:NULL]) {
        [NSFileManager.defaultManager removeItemAtURL:url error:NULL]; return nil;
    }
    return url;
}
static void prepare(NSDictionary *pair,NSString *style,float depth,BOOL preview,BOOL (^current)(void),
                    void (^completion)(NSDictionary *, NSString *)) {
    if (!NSThread.isMainThread || !completion) return;
    SGStemMode mode=SGDJStemKind(style);
    NSURL *model=mode ? SGSingModelURL() : nil;
    if ((mode && !model) || working || SGSingOn() || SGSingLoaderCurrentState()!=SGSingLoaderIdle ||
        !SGSingLoaderHasRoom() || NSProcessInfo.processInfo.thermalState>=NSProcessInfoThermalStateSerious) {
        completion(nil,@"Needs an idle player separator, free memory and the Karaoke model for vocals."); return;
    }
    double beat=[pair[@"mixBeatSeconds"] doubleValue];
    if ((mode && (!(beat>=.3 && beat<=.94) || ![pair[@"isBeatmatched"] boolValue])) ||
        [pair[@"durationMs"] doubleValue]<(mode==SGStemExtended ? 20000 : mode ? 6500 : 1500) ||
        fabs([pair[@"nativeRateA"] doubleValue]-1.)>.0001 || fabs([pair[@"nativeRateB"] doubleValue]-1.)>.0001) {
        completion(nil,@"Needs a compatible cue at the original speed on both tracks."); return;
    }
    working=YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{ @autoreleasepool {
        BOOL (^available)(void)=^BOOL{
            __block BOOL ok;
            dispatch_sync(dispatch_get_main_queue(),^{
                ok=(!current || current()) && !SGSingOn() && SGSingLoaderCurrentState()==SGSingLoaderIdle &&
                    SGSingLoaderHasRoom() && UIApplication.sharedApplication.applicationState==UIApplicationStateActive &&
                    NSProcessInfo.processInfo.thermalState<NSProcessInfoThermalStateSerious;
            });
            return ok;
        };
        NSDictionary *render=renderPair(pair,style,depth,model,available);
        NSDictionary *result=nil;
        if (render && available()) {
            if (preview) {
                NSURL *url=exportPair(render);
                if (url) result=@{@"url":url};
            } else {
                unsigned n=[render[@"frames"] unsignedIntValue];
                uint64_t token=SGDJStemStage([render[@"pcm"] bytes],n);
                if (token) result=@{@"token":@(token),@"ref":render[@"ref"],@"style":style};
            }
        }
        dispatch_async(dispatch_get_main_queue(),^{
            working=NO;
            completion(result,result ? nil : @"Both tracks need matching local Lossless files and a usable cue. Keep the app open during preparation.");
        });
    }});
}
void SGSingPrepareDJ(NSDictionary *pair,NSString *style,float depth,BOOL (^current)(void),void (^done)(NSDictionary *,NSString *)) {
    prepare(pair,style,depth,NO,current,done);
}
void SGSingPreviewDJ(NSDictionary *pair,NSString *style,float depth,void (^done)(NSURL *,NSString *)) {
    prepare(pair,style,depth,YES,nil,^(NSDictionary *result,NSString *reason){done(result[@"url"],reason);});
}
void SGSingPreviewMashup(NSDictionary *pair,void (^done)(NSURL *,NSString *)) {
    SGSingPreviewDJ(pair,@"Mashup",1,done);
}
