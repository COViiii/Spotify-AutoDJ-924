#!/usr/bin/env python3
"""Offline test of repeated menu edits, the actual schedulers and the live bus.

Run from the project root, copy to harness/automix, or supply --sources PATH.
Requires macOS and xcrun clang. Does not run an app, player, or simulator.
"""
import argparse
from pathlib import Path
import subprocess
import tempfile


def locate_sources(explicit):
    roots = (Path(__file__).resolve().parent, Path.cwd())
    candidates = [explicit] if explicit else [
        parent / source
        for root in roots
        for parent in (root, *root.parents)
        for source in ("tweak/Sources", "Beta22/tweak/Sources")
    ]
    for item in candidates:
        if (item / "Shared/AutoMix/StreamingAutoDJ.x").is_file():
            return item.resolve()
    raise SystemExit("Cannot locate StreamingAutoDJ.x. Pass --sources path/to/tweak/Sources")


def functions(source):
    """Extract whole production definitions ending in a top-level brace."""
    names = (
        "static BOOL mixPairsSharePlaybackIdentity(",
        "static BOOL mixPresentationPairsEquivalent(",
        "static NSDictionary *activeProfile(",
        "static NSString *heardMixStyle(",
        "static void startProtectedAccent(",
        "static double mixFillEnd(",
        "static void scheduleOutgoingAccent(",
        "static void startMixAccent(",
        "static void confirmPendingRollBass(",
        "static BOOL styleEffectHeard(",
        "static BOOL styleMixStarted(",
        "NSDictionary *SGAutoDJNextTransition(",
        "NSString *SGAutoDJTransitionStyleStatus(",
        "static void verifyStyleReceipt(",
        "void SGAutoDJSelectTransitionStyle(",
    )
    extracted = []
    for name in names:
        start = source.index("\n" + name) + 1
        if source[start:source.index("\n", start)].endswith(";"):
            start = source.index("\n" + name, start) + 1
        extracted.append(source[start:source.index("\n}", start) + 2])
    return "\n".join(extracted)


PRELUDE = r'''
#import "Shared/AutoMix/SGAutoDJTaste.h"
#import "Shared/AutoMix/SGAutoDJLiveAccent.h"
#import "Shared/AutoMix/SGAutoDJAccentClock.h"
#include <assert.h>
#include <stdio.h>

// Test-only accessor in a separate translation unit with the production DSP.
extern SGDJAccent fixtureRequestedMode(void);
extern float fixtureProtection(void);
extern double fixtureRollTail(void);

@interface Track : NSObject
@property(nonatomic,copy) NSString *URI,*UID;
@end
@implementation Track
@end
@interface SPTPlayerState : NSObject
@property(nonatomic) double duration;
@property(nonatomic,copy) NSString *playbackId;
@property(nonatomic,strong) Track *track;
@end
@implementation SPTPlayerState
@end

// Keep the last callback so a superseded replan can complete out of order.
typedef void (^Result)(NSString *,NSString *);
static unsigned requests;
static NSString *requestedStyle;
static NSDictionary *requestedPair;
static NSMutableArray *delayed;
static double sourcePosition=100.;
static BOOL transport=YES,futureMatches=YES;
static void fixtureAfter(dispatch_time_t when,dispatch_queue_t queue,dispatch_block_t callback) {
    (void)when; (void)queue;
    [delayed addObject:[callback copy]];
}
#define dispatch_after fixtureAfter
@interface Fixture : NSObject
@property(nonatomic,copy) NSDictionary *playerMixReadyPair;
@property(nonatomic,copy) Result report;
@property(nonatomic,copy) BOOL (^stillReady)(void);
@end
@implementation Fixture
- (void)replanReadyPair:(NSDictionary *)pair style:(NSString *)style
             stillReady:(BOOL (^)(void))ready report:(Result)callback {
    ++requests;
    requestedStyle=style;
    requestedPair=pair;
    self.report=callback;
    self.stillReady=ready;
    callback(@"checking current pair",nil);
}
@end
static Fixture *sg_streaming;
static SPTPlayerState *state;
static NSDictionary *sg_presentedPair,*sg_overlapProfile,*sg_preparePair,*sg_preparedStems,*sg_onePair,*sg_stylePair;
static NSString *sg_prepareStyle,*sg_accentStyle,*sg_oneStyle,*sg_stemMessage,*sg_styleMessage;
static BOOL sg_accentAttempted,sg_queueEditPending,sg_witnessPrimed=YES,sg_scheduledAtCue;
static double sg_promotedAt,sg_mixBeganAt,sg_nativeMixBeganAt,sg_overlapCaptureAt;
static double sg_pendingRollTail;
static SGDJAccentClock sg_accentClock;
static NSUInteger sg_styleRequest;
static uint64_t sg_overlapAccentRequest;
static SGDJAccentPlan sg_overlapAccentPlan;
static uint64_t SGPlayerSourceEpoch(void){return 11;}
static uint64_t SGAutoDJControlEpochRead(void){return 7;}
static AudioUnit SGPlayerMusicOutput(void){return (AudioUnit)0x1234;}
static BOOL SGAutoDJTempoOutputArmed(void){return NO;}
static BOOL SGSingBlocksAutoDJ(void){return NO;}
static BOOL SGMixAudioWitnessIncomingSolo(uint64_t epoch){(void)epoch;return NO;}
static int witnessTicks;
static int SGMixAudioWitnessConfirmedTicks(uint64_t epoch){(void)epoch;return witnessTicks;}
static NSInteger SGAutoDJPlayerMixPresentationState(void){return 1;}
static BOOL tempoTransportAvailable(SPTPlayerState *s){(void)s;return transport;}
static BOOL mixPresentationOutgoingOccurrenceMatches(SPTPlayerState *s){
    return [s.playbackId isEqual:sg_presentedPair[@"playbackID"]] &&
        [s.track.URI isEqual:sg_presentedPair[@"uri"]] && [s.track.UID isEqual:sg_presentedPair[@"uid"]];
}
static BOOL mixPresentationFutureMatchesPair(SPTPlayerState *s){(void)s;return futureMatches;}
static BOOL incomingFixture;
static BOOL mixPresentationIncoming(SPTPlayerState *s){(void)s;return incomingFixture;}
static double SGSingSourcePosition(SPTPlayerState *s){(void)s;return sourcePosition;}
static SPTPlayerState *SGPlayerState(void){return state;}
static NSString *text(NSString *s){return s;}
static NSString *SGURIString(NSString *s){return s;}
static void alignProbe(uint64_t tok,NSData *ref,int n){(void)tok;(void)ref;(void)n;assert(0);}
static void SGAutoDJReportStage(NSString *k,NSString *msg){(void)k;(void)msg;}
static unsigned refreshes;
static void refreshMixPresentation(BOOL check){
    if (check) { ++refreshes; sg_presentedPair=sg_streaming.playerMixReadyPair; }
}
static void refreshPreparation(void){}
static void SGAutoDJStreamingRefresh(void){}
'''

TESTS = r'''
static void loadPair(NSDictionary *pair) {
    state.track.URI=pair[@"uri"];
    state.track.UID=pair[@"uid"];
    state.playbackId=pair[@"playbackID"];
    state.duration=100.+[pair[@"durationMs"] doubleValue]/1000.;
    sg_streaming.playerMixReadyPair=sg_presentedPair=pair;
    sg_overlapProfile=nil;
    sg_pendingRollTail=0.;
    sg_accentAttempted=sg_scheduledAtCue=NO;
    sg_accentStyle=nil;
    SGDJAccentStop();
}
// Capture the production callbacks instead of sleeping. A submitted plan may
// still have an outstanding verifier, but only the newest edit may replan.
static int checkPendingEdits(NSDictionary *pair) {
    int failures=0;
    delayed=[NSMutableArray array];
    for (NSString *scenario in @[@"recovered-nil",@"prior-accepted",@"prior-kept",@"still-missing",
        @"accepted-after-nil",@"presentation-lag",@"satisfied-lag",@"same-request-lag",@"local-effect-lag",
        @"unrelated-presentation",@"replaced-runtime",@"unknown-position",
        @"same-request",@"superseded",@"local-effect",@"new-plan-satisfies",@"wrong-recipe",
        @"late",@"paused",@"wrong-playback",@"different-next",@"queue-edit",@"started",@"new-generation",
        @"changed-choice",@"controlRevision",@"nextURI",@"nextUID",@"uid",@"sessionID",@"contextURI",@"uri"]) {
        NSMutableDictionary *initial=[pair mutableCopy];
        initial[@"playbackID"]=scenario; // unique occurrence per case
        loadPair([initial copy]);
        sg_queueEditPending=NO; sg_mixBeganAt=0;
        transport=futureMatches=YES; sourcePosition=40.;
        requests=refreshes=0;
        [delayed removeAllObjects];
        BOOL nilOnly=[scenario isEqual:@"recovered-nil"];
        if (!nilOnly) {
            SGAutoDJSelectTransitionStyle(@"Vocal Handoff");
            assert(requests==1 && [requestedStyle isEqual:@"Vocal Handoff"]);
            sg_streaming.report(@"submitting new cue",@"confirmed-prior");
        }
        if (nilOnly || [scenario isEqual:@"still-missing"] || [scenario isEqual:@"accepted-after-nil"])
            sg_streaming.playerMixReadyPair=nil;
        NSString *choice=[scenario hasPrefix:@"same-request"] ? @"Vocal Handoff" :
                         [scenario hasPrefix:@"local-effect"] ? @"Gate Chop" : @"Long Blend";
        SGAutoDJSelectTransitionStyle(choice);
        if ([scenario isEqual:@"superseded"]) SGAutoDJSelectTransitionStyle(@"Beat Roll");
        BOOL noEarlyWrite=requests==(nilOnly ? 0u : 1u);
        NSMutableDictionary *fresh=[initial mutableCopy];
        if (!nilOnly && ![scenario isEqual:@"prior-kept"]) fresh[@"recipeIdentity"]=@"confirmed-prior";
        if ([scenario isEqual:@"wrong-recipe"]) fresh[@"recipeIdentity"]=@"third-party";
        if ([scenario isEqual:@"new-generation"]) fresh[@"runtimeGeneration"]=@2;
        if ([scenario isEqual:@"new-plan-satisfies"] || [scenario isEqual:@"satisfied-lag"]) {
            fresh[@"transitionStyle"]=@"Long Blend";
            fresh[@"durationMs"]=@24000;
            fresh[@"incomingEndSeconds"]=@24;
        }
        if (initial[scenario]) fresh[scenario]=@"different";
        if ([scenario isEqual:@"replaced-runtime"]) sg_streaming=[Fixture new];
        loadPair([fresh copy]);
        if ([scenario isEqual:@"unknown-position"]) sourcePosition=NAN;
        BOOL lag=[scenario hasSuffix:@"-lag"];
        if (lag) sg_presentedPair=[initial copy];
        if ([scenario isEqual:@"unrelated-presentation"]) {
            NSMutableDictionary *unrelated=[initial mutableCopy];
            unrelated[@"recipeIdentity"]=@"other";
            sg_presentedPair=[unrelated copy];
        }
        if ([scenario isEqual:@"still-missing"]) sg_streaming.playerMixReadyPair=nil;
        if ([scenario isEqual:@"late"]) sourcePosition=88.;
        if ([scenario isEqual:@"paused"]) transport=NO;
        if ([scenario isEqual:@"wrong-playback"]) state.playbackId=@"another";
        if ([scenario isEqual:@"different-next"]) futureMatches=NO;
        if ([scenario isEqual:@"queue-edit"]) sg_queueEditPending=YES;
        if ([scenario isEqual:@"started"]) sg_mixBeganAt=1.;
        if ([scenario isEqual:@"changed-choice"]) SGDJChooseOccurrence(@"Gate Chop",state.track.URI,state.track.UID,state.playbackId);
        NSArray *batch=[delayed copy];
        [delayed removeAllObjects];
        for (dispatch_block_t task in batch) task();
        BOOL retry=nilOnly || [scenario isEqual:@"prior-accepted"] || [scenario isEqual:@"prior-kept"] ||
            [scenario isEqual:@"accepted-after-nil"] || [scenario isEqual:@"presentation-lag"];
        BOOL ok=noEarlyWrite && requests==((nilOnly ? 0u : 1u)+retry) && !delayed.count &&
            refreshes==lag && (!lag || [sg_presentedPair isEqual:fresh]) &&
            (!retry || ([requestedStyle isEqual:@"Long Blend"] && [requestedPair isEqual:fresh] && sg_streaming.stillReady()));
        printf("%s pending=%s requests=%u delayed=%lu\n",ok?"PASS":"FAIL",scenario.UTF8String,requests,
            (unsigned long)delayed.count);
        if (!ok) ++failures;
    }
    return failures;
}
static void primeBeat(void) {
    float pcm[960];
    AudioBufferList data={1,{{2,sizeof(pcm),pcm}}};
    SGDJResetBeatWindow();
    for(unsigned at=0;at<48000;at+=480){
        for(unsigned i=0;i<960;i++)pcm[i]=.24*cos((at+i/2)*.02);
        SGDJObserveBeat(11,7,48000.,at,480,kAudioFormatFlagIsFloat,2,4,0,&data);
    }
    assert(SGDJReadBeat(11,7).bins>=25);
}
// Independently compare the output with the unmodified input. A counter or
// menu label alone cannot prove the effect changed a sample in this run.
static unsigned render(double span) {
    float pcm[960],original[960];
    AudioBufferList data={1,{{2,sizeof(pcm),pcm}}};
    unsigned count=0;
    for(unsigned at=0;at<span*48000;at+=480){
        for(unsigned j=0;j<480;j++){
            double t=(at+j)/48000.;
            pcm[2*j]=.21*sin(2*M_PI*(95.+50.*t)*t)+.07*cos(2*M_PI*443.*t);
            pcm[2*j+1]=.23*sin(2*M_PI*(88.+65.*t)*t)+.08*sin(2*M_PI*591.*t);
        }
        memcpy(original,pcm,sizeof(pcm));
        SGDJAccentRender(SGPlayerMusicOutput(),11,7,48000.,at,480,kAudioFormatFlagIsFloat,2,4,0,&data);
        for(unsigned j=0;j<960;j+=2) {
            assert(isfinite(pcm[j]) && isfinite(pcm[j+1]));
            if (fabsf(pcm[j]-original[j])>.001f || fabsf(pcm[j+1]-original[j+1])>.001f) count++;
        }
    }
    return count;
}
int main(void){@autoreleasepool{
    [NSUserDefaults.standardUserDefaults setVolatileDomain:@{SGDJStyleKey:@"Automatic",SGDJLearningOff:@YES}
        forName:NSArgumentDomain];
    state=[SPTPlayerState new];
    state.track=[Track new];
    sg_streaming=[Fixture new];
    SGDJFeatures initial={.span=6.,.hasEnergy=YES,.energy=.4,.aligned=YES};
    NSString *base=SGDJClassify(initial);
    assert([base isEqual:@"Drop Mix"]);
    NSDictionary *shortPair=@{@"uri":@"test:A",@"uid":@"A",@"sessionID":@"session",@"playbackID":@"playA",
      @"contextURI":@"test:ctx",@"nextURI":@"test:B",@"nextUID":@"B",@"controlRevision":@7,
      @"startAms":@100000,@"startBms":@0,@"durationMs":@6000,@"nativeRateA":@1,@"nativeRateB":@1,
      @"mixBeatSeconds":@.4,@"nativeOutgoingCueReadback":@YES,@"transitionStyle":base,@"dj":@{},
      @"runtimeGeneration":@1,@"planGeneration":@2,@"recipeIdentity":@"native-drop",
      @"incomingEndSeconds":@6,@"incomingEndMeasured":@YES};
    NSMutableDictionary *longPair=[shortPair mutableCopy];
    [longPair addEntriesFromDictionary:@{@"durationMs":@24000,@"incomingEndSeconds":@24,
        @"transitionStyle":@"Long Blend",@"recipeIdentity":@"native-blend"}];
    NSMutableDictionary *next=[shortPair mutableCopy];
    [next addEntriesFromDictionary:@{@"uri":@"test:B",@"uid":@"B",@"playbackID":@"playB",
        @"nextURI":@"test:C",@"nextUID":@"C",@"recipeIdentity":@"B-to-C"}];
    // Deliberately independent of the production string-to-mode mapping.
    NSDictionary *modes=@{@"Long Blend":@(SGDJDry),@"Drop Mix":@(SGDJDrop),@"Echo Out":@(SGDJEcho),
       @"Beat Roll":@(SGDJRoll),@"Reverb Out":@(SGDJReverb),@"Tape Stop":@(SGDJTape),@"Fake Drop":@(SGDJFake),
       @"High Pass Sweep":@(SGDJHighPass),@"Low Pass Sweep":@(SGDJLowPass),@"Gate Chop":@(SGDJGate),
       @"Spin Back":@(SGDJSpin),@"Dub Delay":@(SGDJDub),@"Flanger":@(SGDJFlange),@"Reverse Slice":@(SGDJReverse),
       @"Pan Bounce":@(SGDJPanning),@"Bass Swap":@(SGDJBassExchange),@"Vocal Handoff":@(SGDJPhraseLift),
       @"Mashup":@(SGDJLayer),@"Double Drop":@(SGDJTwinDrop),@"Hook Swap":@(SGDJHookAnswer),
       @"Acapella Bridge":@(SGDJBridge),@"Extended Mashup":@(SGDJLayerLong)};
    assert(modes.count==22 && SGDJStyles().count==modes.count+1);
    primeBeat();
    int failures=0,checked=0;
    for (NSString *desired in SGDJStyles()) {
        if ([desired isEqual:@"Automatic"]) continue;
        assert(modes[desired]);
        SGDJAccent expected=[modes[desired] unsignedIntValue];
        BOOL native=expected==SGDJDry;
        BOOL longCue=native || expected==SGDJLayerLong;
        loadPair(longCue ? longPair : shortPair);
        SGAutoDJSelectTransitionStyle(@"Gate Chop");
        Result stale=sg_streaming.report;
        BOOL (^staleReady)(void)=sg_streaming.stillReady;
        // On a short cue the first edit can have already scheduled dry
        // capture. Replacing it should cancel its request before audio starts.
        scheduleOutgoingAccent(state,96.6,100.);
        uint64_t first=SGDJAccentRequestID();
        if (!longCue) assert(first && !SGDJAccentChangedFrames());
        SGAutoDJSelectTransitionStyle(@"Beat Roll");
        assert(!SGDJAccentArmed() && !staleReady());
        SGAutoDJSelectTransitionStyle(desired);
        NSString *latest=sg_styleMessage;
        stale(@"obsolete result",nil);
        BOOL serialSafe=latest && [sg_styleMessage isEqual:latest] && sg_streaming.stillReady();
        NSString *shown=SGAutoDJNextTransition()[@"chosen"];
        scheduleOutgoingAccent(state,96.6,100.);
        BOOL early=sg_accentAttempted;
        startMixAccent(state);
        uint64_t request=SGDJAccentRequestID();
        SGDJAccent actual=request ? fixtureRequestedMode() : SGDJDry;
        unsigned diff=render(longCue ? 24. : 6.);
        unsigned changed=request ? SGDJAccentChangedFrames() : 0;
        BOOL rendered=native ? (SGDJAlreadyLongBlend(sg_presentedPair) && !request && !diff) :
            (request && request!=first && actual==expected && changed>0 && diff>0 &&
                [sg_accentStyle isEqual:desired] && [heardMixStyle() isEqual:desired]);
        BOOL guarded=YES;
        if (early) {
            // Mirror the tick after a short fill finishes but before promotion.
            assert(!SGDJAccentArmed());
            sg_scheduledAtCue=NO;
            NSString *original=SGDJSelection()[@"style"];
            SGAutoDJSelectTransitionStyle([desired isEqual:@"Gate Chop"] ? @"Beat Roll" : @"Gate Chop");
            guarded=styleMixStarted() && [SGDJSelection()[@"style"] isEqual:original] &&
                ![SGAutoDJTransitionStyleStatus() containsString:@"checking current pair"];
        }
        BOOL reset=SGDJExpireOccurrence(@"test:B",@"B",@"playB") && [SGDJProfile()[@"style"] isEqual:@"Automatic"];
        BOOL ok=rendered && serialSafe && [shown isEqual:desired] && guarded && reset;
        printf("%s choice=%s shown=%s mode=%u stage=%s changed=%u diff=%u guard=%d reset=%d serial=%d\n",
            ok?"PASS":"FAIL",desired.UTF8String,shown.UTF8String?:"-",actual,
            native?"native-plan-only":early?"outgoing":"overlap",changed,diff,guarded,reset,serialSafe);
        checked++;
        if (!ok) failures++;
    }
    // Hold an in-flight edit on A and deliver it only after the B→C pair
    // has become current. Neither its status nor its callback may leak onto B.
    loadPair(shortPair);
    SGAutoDJSelectTransitionStyle(@"Long Blend");
    BOOL checking=[SGAutoDJTransitionStyleStatus() hasSuffix:@"checking current pair"];
    Result oldResult=sg_streaming.report;
    BOOL (^oldReady)(void)=sg_streaming.stillReady;
    loadPair(next);
    SGDJExpireOccurrence(state.track.URI,state.track.UID,state.playbackId);
    oldResult(@"checking current pair",nil);
    BOOL clear=checking && !oldReady() && !SGAutoDJTransitionStyleStatus() &&
        [activeProfile(next)[@"style"] isEqual:@"Automatic"];
    printf("%s stale-status A→B to B→C\n",clear?"PASS":"FAIL");
    if (!clear) failures++;
    // A one-sided voice map keeps the lead protected after the
    // confirmed pulse has already been retimed to the source clock.
    {
        NSMutableDictionary *motion=[shortPair mutableCopy];
        motion[@"durationMs"]=@20400;
        motion[@"nativeRateA"]=@1.02;
        motion[@"mixBeatSeconds"]=@.5;
        motion[@"isBeatmatched"]=@YES;
        motion[@"transitionStyle"]=@"Long Blend";
        motion[@"dj"]=@{@"motionEnd":@9.5,@"motionPulse":@.5,@"beforePickup":@YES,
            @"voiceRowsA":@0,@"voiceRowsB":@27,@"bpmA":@120.,@"bpmB":@155.,
            @"tempoStep":@.37,@"smoothEQ":@YES,@"gainPolicy":@"phrase-power",@"partialPhrases":@YES};
        loadPair(motion);
        NSDictionary *automatic=@{@"style":@"Automatic",@"intensity":@.8};
        SGDJAccentPlan p=SGDJAccentSchedule(SGDJPanning,.5,0.,20.);
        p.period*=1.02;
        startProtectedAccent(motion,automatic,p,0.,0.);
        assert(SGDJAccentRequestID() && fabs(fixtureProtection()-.82f)<.0001);
        for (int late=0;late<=1;++late) {
            loadPair(motion);
            sg_overlapProfile=automatic;
            sourcePosition=late ? 108.16 : 101.02;
            startMixAccent(state);
            if (late) assert(!SGDJAccentRequestID());
            else {
                assert(SGDJAccentRequestID() && fixtureRequestedMode()==SGDJPanning);
                assert(fabs(fixtureProtection()-.82f)<.0001);
                assert(fabs(sg_overlapAccentPlan.wait-6.)<.0001);
            }
        }
        sourcePosition=100.;
        loadPair(shortPair);
        puts("PASS protective motion at original, adjusted and late render times");
    }
    // The released 120→121 BPM recipe. Test the route from the actual
    // menu/planner decision through the live scheduler to the DSP request.
    {
        const double pulse=.49587498330060448;
        NSMutableDictionary *roll=[longPair mutableCopy];
        [roll addEntriesFromDictionary:@{@"isBeatmatched":@YES,@"nativeRateA":@1.0083186626434326,
            @"mixBeatSeconds":@(pulse),@"transitionStyle":@"Bass Swap",
            @"dj":@{@"bpmA":@120,@"bpmB":@121,@"tempoStep":@.01197264166607594,
                @"rollEnd":@(34*pulse),@"rollPulse":@(pulse),@"pivot":@(32*pulse),
                @"gapInBoth":@YES,@"voiceRowsA":@40,@"voiceRowsB":@41,@"openIntro":@YES,
                @"gainPolicy":@"phrase-power",@"smoothEQ":@YES}}];
        for (int known=0;known<=1;known++) {
            loadPair(roll);
            sg_overlapProfile=@{@"style":@"Automatic",@"intensity":@.8};
            sg_mixBeganAt=0.; witnessTicks=known;
            scheduleOutgoingAccent(state,99.8,100.);
            assert(!sg_scheduledAtCue && !sg_accentAttempted);
            sg_mixBeganAt=known ? 1. : 0.;
            startMixAccent(state);
            assert(SGDJAccentRequestID() && fixtureRequestedMode()==SGDJRoll);
            assert(sg_overlapAccentPlan.cycles==5 && fabs(sg_overlapAccentPlan.wait-29*pulse)<.0001);
            assert(fabs(fixtureRollTail()-(known ? 2*pulse : 0.))<.0001);
            if (!known) {
                uint64_t serial=SGDJAccentRequestID();
                witnessTicks=1; sg_mixBeganAt=1.;
                confirmPendingRollBass(state,sg_overlapCaptureAt-8.);
                assert(serial==SGDJAccentRequestID() && fabs(fixtureRollTail()-2*pulse)<.0001);
            }
        }
        // The incoming song can have been promoted well before first audio evidence.
        roll[@"startBms"]=@13838; roll[@"nativeOutgoingCueReadback"]=@YES;
        incomingFixture=YES; sg_promotedAt=NSProcessInfo.processInfo.systemUptime-1.;
        for (int proof=0;proof<3;proof++) {
            loadPair(roll);
            sg_overlapProfile=@{@"style":@"Automatic",@"intensity":@.8};
            sg_mixBeganAt=0.; witnessTicks=0; sourcePosition=14.777;
            startMixAccent(state);
            uint64_t serial=SGDJAccentRequestID();
            assert(serial && fixtureRequestedMode()==SGDJRoll && !fixtureRollTail());
            assert(sg_overlapAccentPlan.cycles==5 && sg_pendingRollTail>.99);
            sg_mixBeganAt=1.; witnessTicks=1; sg_queueEditPending=proof==2;
            confirmPendingRollBass(state,sg_overlapCaptureAt-(proof==1 ? 0. : 8.));
            assert(serial==SGDJAccentRequestID() && !sg_pendingRollTail);
            assert(proof==0 ? (fixtureRollTail()>.99 && fixtureRollTail()<=1.) : !fixtureRollTail());
            sg_queueEditPending=NO;
        }
        incomingFixture=NO; sg_promotedAt=0.;
        loadPair(roll);
        sg_overlapProfile=@{@"style":@"Automatic",@"intensity":@.8};
        sourcePosition=116.;
        startMixAccent(state);
        assert(!SGDJAccentRequestID());
        sg_mixBeganAt=0.; witnessTicks=0; sourcePosition=100.;
        for (NSString *key in @[@"clubBridge",@"clubContinuousVocals",@"clubBassSwap"]) {
            NSMutableDictionary *seam=[roll mutableCopy];
            seam[@"dj"]=@{key:@YES,@"voiceRowsA":@12,@"voiceRowsB":@8,@"bpmA":@120};
            loadPair(seam);
            sg_overlapProfile=@{@"style":@"Automatic",@"intensity":@.8};
            startMixAccent(state);
            assert(!SGDJAccentRequestID());
            loadPair(seam);
            sg_overlapProfile=@{@"style":@"Gate Chop",@"intensity":@.8};
            startMixAccent(state);
            assert(SGDJAccentRequestID() && fixtureRequestedMode()==SGDJGate);
        }
        loadPair(shortPair);
        puts("PASS verified full roll routing, late arrival, locked seams and manual overrides");
    }
    failures+=checkPendingEdits(shortPair);
    printf("checked=%d (21 live DSP modes, 1 native plan) failures=%d\n",checked,failures);
    return failures || checked!=22;
}}
'''

DSP = r'''
#import "Shared/AutoMix/SGAutoDJLiveAccent.m"
SGDJAccent fixtureRequestedMode(void){return (SGDJAccent)atomic_load(&mode);}
float fixtureProtection(void){return atomic_load(&centerProtection);}
double fixtureRollTail(void){
    uint64_t current=SGDJAccentRequestID();
    return current && atomic_load(&rollConfirmation)==current ?
        atomic_load(&confirmedRollSeconds) : atomic_load(&rollBassTime);
}
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sources", type=Path)
    parser.add_argument("--simulator", metavar="UDID", help="Run the standalone check in a booted iOS simulator")
    args = parser.parse_args()
    src = locate_sources(args.sources)
    source = (src / "Shared/AutoMix/StreamingAutoDJ.x").read_text()
    with tempfile.TemporaryDirectory(prefix="automix-edits-") as temp:
        run = Path(temp)
        (run / "check.m").write_text(PRELUDE + functions(source) + TESTS)
        (run / "dsp.m").write_text(DSP)
        cc = (["xcrun", "--sdk", "iphonesimulator", "clang", "-target", "arm64-apple-ios17.0-simulator"]
              if args.simulator else ["xcrun", "clang"])
        subprocess.run([
            *cc, "-Wall", "-Wextra", "-Werror", "-O2", "-fobjc-arc", "-I", str(src),
            "check.m", "dsp.m", "-framework", "Foundation", "-framework", "AudioToolbox", "-o", "check",
        ], check=True, cwd=run)
        launcher = ["xcrun", "simctl", "spawn", args.simulator] if args.simulator else []
        return subprocess.run([*launcher, str(run / "check")], cwd=run).returncode


if __name__ == "__main__":
    raise SystemExit(main())
