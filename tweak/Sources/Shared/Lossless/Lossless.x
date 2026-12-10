// Anchors the playing track's lossless file again whenever the anchor stops holding: a new track, a seek, a resume.
// Only at normal speed with Karaoke off; anything else leaves Spotify's own sound.
#import "Core/SGCore.h"
#import <objc/runtime.h>
#import "Shared/Player/PlayerState.h"
#import "Shared/Sing/Sing.h"
#import "Shared/Player/SpeedPitch.h"
#import "SGLossless.h"
#import "Shared/Sing/SGSingVocalActivity.h"
#import "SGLosslessStore.h"
#import "Shared/AutoMix/AutoMix.h"
#import "Shared/AutoMix/SGAutoDJMusicMap.h"
#import "Shared/AutoMix/SGAutoDJSilence.h"
#import "Shared/Player/SGPlayerAudioContract.h"
#import "LosslessQuality.h"

@interface SPTPlayerState (SGMatchedFileOccurrence)
@property(nonatomic,readonly) id playbackId;
@end
@interface SPTPlayerTrack (SGMatchedFileOccurrence)
@property(nonatomic,readonly) id UID;
@end

static const int kTries = 3;            // failed anchors in a row before waiting for the next change of source
static const double kRetrySeconds = 2;
// The store's lookups read the folder and open untagged files, so they run here, one at a time.
static dispatch_queue_t sg_storeQueue;

static BOOL musicAnalysisEnabled(void) {
    return SGFlag(SGKeyAutoMix, NO) && SGAutoMixCurrentStyle() == SGAutoMixBeatMatched &&
        SGAutoDJMusicMapAvailable() && [NSClassFromString(@"SPTPlayerState") instancesRespondToSelector:@selector(playbackId)] &&
        [NSClassFromString(@"SPTPlayerTrack") instancesRespondToSelector:@selector(UID)];
}

@interface SGLosslessCoordinator : NSObject <SGPlayerStateObserver>
@end

@implementation SGLosslessCoordinator {
    NSString *_track, *_path;
    BOOL _busy, _looked, _looking, _nextHas, _nextLooking, _matchedMap;
    NSDictionary *_provenFile;
    NSUInteger _mapAttempts;
    NSString *_next;
    NSTimer *_ticker;
    NSDate *_folderChanged;
    int _failures;
    uint64_t _gaveUpEpoch;
    double _retryAt;
}

// Position reports are not change callbacks, and a seek or resume shows only in the source's epoch: while
// Spotify plays, a tick each second catches those, and a file that arrives while the song before plays.
- (void)playerStateDidChange:(SPTPlayerState *)state {
    BOOL playing = state.isPlaying && !state.isPaused && (SGHidden(SGKeyLossless) || musicAnalysisEnabled());
    if (playing && !_ticker) {
        _ticker = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) { [self tick]; }];
    } else if (!playing) {
        [_ticker invalidate];
        _ticker = nil;
    }
    [self tick];
}

- (void)prepareUpcomingQuality:(SPTPlayerState *)state {
    // Spotify fetches a song as it starts, so its quality is set while the one before plays.
    id future = [state respondsToSelector:@selector(future)] ? state.future : nil;
    id upcoming = [future isKindOfClass:NSArray.class] ? [(NSArray *)future firstObject] : nil;
    SPTPlayerTrack *next = [upcoming isKindOfClass:objc_getClass("SPTPlayerTrack")] ? upcoming : nil;
    NSString *nextURI = SGURIString(next.URI);
    // Again when the folder changes: a file can arrive while the song before plays.
    NSDate *changed = [NSFileManager.defaultManager attributesOfItemAtPath:SGLosslessStoreDirectory() error:NULL].fileModificationDate;
    if (!_nextLooking && (![nextURI isEqualToString:_next] || ![changed isEqualToDate:_folderChanged])) {
        _next = nextURI;
        _folderChanged = changed;
        _nextHas = NO;
        if (nextURI) {
            // Spotify's quality stays as it is until the answer is in; a tick then sets it.
            _nextLooking = YES;
            NSString *title = next.trackTitle ?: @"";
            dispatch_async(sg_storeQueue, ^{
                BOOL has = SGLosslessStoreHas(nextURI, title);
                dispatch_async(dispatch_get_main_queue(), ^{
                    self->_nextLooking = NO;
                    self->_nextHas = has;
                    [self tick];
                });
            });
        }
    }
    if (!_nextLooking) SGLosslessLowerQuality(_nextHas);
}

// Keep the acoustic proof while analysis is running. Only a successfully persisted map
// completes this occurrence; failed or deferred inference can use the same proof again.
- (void)analyzeProvenFile {
    if (_mapAttempts>=kTries || !_provenFile || CFAbsoluteTimeGetCurrent()<_retryAt) return;
    if (![_provenFile[@"identity"] isEqual:SGSingRecordingFileIdentity(_path)]) {
        _provenFile=nil; _matchedMap=NO; _mapAttempts=0; _looked=NO; _path=nil;
        return;
    }
    SGAutoDJMusicMapRequest result=SGAutoDJAnalyzeMatchedMusic(_track,_path,_provenFile[@"identity"],
        [_provenFile[@"offset"] doubleValue],[_provenFile[@"duration"] doubleValue]);
    if (result==SGMusicMapCached) { _matchedMap=YES; return; }
    if (result==SGMusicMapStarted) ++_mapAttempts;
    _retryAt=CFAbsoluteTimeGetCurrent()+15;
}

- (void)tick {
    BOOL replace = SGHidden(SGKeyLossless);
    if (!replace && !musicAnalysisEnabled()) return;
    SPTPlayerState *state = SGPlayerState();
    NSString *track = SGURIString(state.track.URI);
    if (![track isEqualToString:_track]) {
        if (_path && replace) SGLosslessStop(YES);
        _matchedMap = NO; _provenFile=nil; _mapAttempts=0; _retryAt=0;
        _track = track;
        _path = nil;
        _looked = NO;
        _failures = 0;
        _gaveUpEpoch = 0;
    }
    // A track's first report can come before its title and length: look again until both are known.
    if (track && !_looked && !_looking) {
        _looking = YES;
        NSString *title = state.track.trackTitle ?: @"";
        double duration = state.duration;
        dispatch_async(sg_storeQueue, ^{
            NSString *path = SGLosslessStoreFile(track, title, duration);
            BOOL mapped = path && !replace && SGAutoDJMusicMapMatchesFile(track, path);
            dispatch_async(dispatch_get_main_queue(), ^{
                self->_looking = NO;
                if ([track isEqualToString:self->_track]) {
                    self->_path = path;
                    self->_matchedMap = mapped;
                    self->_looked = path || (title.length && duration > 0);
                    // Not looked yet: the next tick looks again, not this one.
                    if (!self->_looked) return;
                    SGLog(@"lossless: %@ (%.1f s): %@", track, duration, path.lastPathComponent ?: @"no file");
                }
                [self tick];
            });
        });
    }
    if (replace) [self prepareUpcomingQuality:state];

    if (!_path || _busy || SGLosslessPlaying()) return;
    if (!replace && (_matchedMap || !SGPlayerMusicOutput() || !SGPlayerSpeedAllowed() || state.isLoading ||
        state.duration < 4 || state.duration > 900 || UIApplication.sharedApplication.applicationState!=UIApplicationStateActive ||
        NSProcessInfo.processInfo.thermalState>=NSProcessInfoThermalStateSerious)) return;
    if (!state.isPlaying || state.isPaused || fabs(state.playbackSpeed - 1) > 0.001 || SGSingOn()) return;
    if (!replace && _provenFile) { [self analyzeProvenFile]; return; }
    uint64_t epoch = SGPlayerSourceEpoch();
    if (_gaveUpEpoch && _gaveUpEpoch == epoch) return;
    double now = CFAbsoluteTimeGetCurrent();
    if (now < _retryAt) return;

    _busy = YES;
    NSString *path = _path;
    double hint = SGSingSourcePosition(state);
    double observedAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) * 1e-9;
    BOOL analyzeMusic = musicAnalysisEnabled();
    NSDictionary *identity = (analyzeMusic || SGFlag(SGKeySingMixVocalActivity,NO)) ? SGSingRecordingFileIdentity(path) : nil;
    if (!replace) SGAutoDJSilenceInstall();
    id playbackID = identity && [state respondsToSelector:@selector(playbackId)] ? [state.playbackId copy] : nil;
    id uid = identity && [state.track respondsToSelector:@selector(UID)] ? [state.track.UID copy] : nil;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *error;
        NSDictionary *anchored = replace ? SGLosslessAnchor(path, hint, &error) : SGLosslessMatchRecording(path, hint, &error);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_busy = NO;
            if (![track isEqualToString:self->_track]) return;
            if (anchored) {
                if (replace) SGLosslessStoreRemember(track, path);
                SPTPlayerState *current = SGPlayerState();
                double completedAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) * 1e-9;
                double capturedAt = [anchored[@"captureUptime"] doubleValue];
                if (identity && [uid isKindOfClass:NSString.class] && [uid length] &&
                    [playbackID isKindOfClass:NSString.class] && [playbackID length] &&
                    [current respondsToSelector:@selector(playbackId)] && [current.track respondsToSelector:@selector(UID)] &&
                    epoch == SGPlayerSourceEpoch() &&
                    [uid isEqual:current.track.UID] && [playbackID isEqual:current.playbackId] &&
                    [track isEqual:SGURIString(current.track.URI)] && current.isPlaying && !current.isPaused &&
                    fabs(current.playbackSpeed-1) <= .001 && capturedAt >= observedAt && capturedAt <= completedAt &&
                    fabs(SGSingSourcePosition(current) - hint - (completedAt-observedAt)) <= .20) {
                    double sourceAtCapture = hint + (capturedAt-observedAt);
                    double offset = sourceAtCapture - [anchored[@"file_seconds"] doubleValue];
                    if (analyzeMusic && musicAnalysisEnabled() && fabs(offset)<=.5 && [identity isEqual:SGSingRecordingFileIdentity(path)]) {
                        double sourceDuration = [anchored[@"recordingSeconds"] doubleValue] + offset;
                        self->_provenFile=@{@"identity":identity,@"offset":@(offset),@"duration":@(sourceDuration)};
                        [self analyzeProvenFile];
                    }
                    if (replace) SGSingAnalyzeMatchedRecording(track, path, identity, offset);
                }
                if (replace || self->_provenFile) {
                    self->_failures = 0;
                    SGLog(@"lossless: %@ %@ at %.2f s", replace ? @"playing" : @"matched", path.lastPathComponent, [anchored[@"file_seconds"] doubleValue]);
                    return;
                }
            }
            self->_retryAt = CFAbsoluteTimeGetCurrent() + kRetrySeconds;
            if (++self->_failures >= kTries) {
                self->_failures = 0;
                self->_gaveUpEpoch = SGPlayerSourceEpoch();
                SGLog(@"lossless: gave up on %@ until the source changes: %@", path.lastPathComponent, error);
            } else {
                SGLog(@"lossless: no anchor (%@)", error);
            }
        });
    });
}
@end

%ctor {
    if (!SGHidden(SGKeyLossless) && !SGAutoDJMusicMapAvailable()) return;
    sg_storeQueue = dispatch_queue_create("spotifyglass.lossless.store", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    dispatch_async(dispatch_get_main_queue(), ^{
        static SGLosslessCoordinator *coordinator;
        coordinator = [SGLosslessCoordinator new];
        SGAddPlayerStateObserver(coordinator);
    });
}
