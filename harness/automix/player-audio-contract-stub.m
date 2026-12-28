// Runtime tests do not link the Spotify audio-hook implementation.
// Keep its narrow identity contract explicitly unavailable in these no-audio
// runs; DSP integration tests provide their own real processor bridge.
#import "../../tweak/Sources/Shared/Player/SGPlayerAudioContract.h"
#import "../../tweak/Sources/Shared/AutoMix/SGAutoDJLiveOutgoingEcho.h"

uint64_t SGPlayerSourceEpoch(void) { return 0; }
AudioUnit SGPlayerMusicOutput(void) { return NULL; }
NSDictionary *SGAutoDJLiveOutgoingEchoArm(NSDictionary *binding, NSString **error) {
    (void)binding;
    if (error) *error = @"host-audio-unavailable";
    return nil;
}
void SGAutoDJLiveOutgoingEchoSetFinalWindow(BOOL allowed) { (void)allowed; }
void SGAutoDJLiveOutgoingEchoSetWindows(BOOL detectorWarmup, BOOL captureEligible) {
    (void)detectorWarmup;
    (void)captureEligible;
}
void SGAutoDJLiveOutgoingEchoCancel(NSString *reason) { (void)reason; }
NSDictionary *SGAutoDJLiveOutgoingEchoStatus(void) { return @{ @"active": @NO, @"state": @"host-audio-unavailable" }; }
uint64_t SGAutoDJLiveOutgoingEchoCurrentRouteToken(void) { return 0; }

#if SG_DRIVER
#import "../../tweak/Sources/Shared/AutoMix/SGAutoDJLiveMixBusFilter.h"
#import "../../tweak/Sources/Core/SGAutoDJOutgoingTransitionBackend.h"

BOOL SGAudioEffectsIsRunning(void) { return NO; }
NSDictionary *SGAutoDJLiveMixBusFilterClock(void) { return @{}; }
NSDictionary *SGAutoDJLiveMixBusFilterArm(NSDictionary *binding, NSString **error) {
    (void)binding;
    if (error) *error = @"host-audio-unavailable";
    return nil;
}
void SGAutoDJLiveMixBusFilterCancel(NSString *reason) { (void)reason; }
NSDictionary *SGAutoDJLiveMixBusFilterStatus(void) {
    return @{ @"active": @NO, @"state": @"host-audio-unavailable" };
}
NSDictionary *SGAutoDJOutgoingTransitionInspectMixBusBase(
    uint64_t revision, const char *uri, const char *uid) {
    (void)revision;
    (void)uri;
    (void)uid;
    return @{ @"reason": @"host-audio-unavailable" };
}
#endif

#if TARGET_OS_SIMULATOR
// These transport fixtures have no synced lyrics from the Spotify player.
NSArray *SGKaraokeVocalPhrasesSnapshotForTrack(NSString *trackID) {
    (void)trackID;
    return nil;
}
#endif
