#import <Foundation/Foundation.h>
@class SPTPlayerTrack;

// Main-thread preference reconciliation, also safe to call from another thread.
void SGAutoDJStreamingRefresh(void);
void SGAutoDJStreamingStyleChanged(void);
void SGAutoDJSelectTransitionStyle(NSString *style);
NSString *SGAutoDJTransitionStyleStatus(void);
NSDictionary *SGAutoDJNextTransition(void);
void SGAutoDJRegenerate(void);
void SGAutoDJSetDepth(float depth);
void SGAutoDJToggleFavorite(NSDictionary *pair);
// Any thread: invalidate pending analysis before forwarding a native control command.
void SGAutoDJStreamingCancel(void);
// Main thread, only when leaving a signed-in account. A pause or a new
// track is not a session boundary.
void SGAutoDJStreamingEndSession(void);
void SGAutoDJMenuEndSession(void);
// Read-only diagnostics. Marshals to main when necessary.
NSDictionary *SGAutoDJStreamingStatus(void);
// The player observes these states on main. 0 hidden, 1 ready, 2 audible overlap.
extern NSNotificationName const SGAutoDJPlayerMixPresentationDidChangeNotification;
NSInteger SGAutoDJPlayerMixPresentationState(void);
NSInteger SGAutoDJPlayerBadgeState(void);
NSString *SGAutoDJPlayerHeldOutgoingURI(void);
// Opaque gesture token for an already prepared local A/B pair. Revalidated on release.
NSDictionary *SGAutoDJMixNowGestureIdentity(void);
NSDictionary *SGAutoDJMixNowCandidate(void);
BOOL SGAutoDJMixNowCommit(NSDictionary *candidate);
// Main thread only. Revalidate the exact pair after the sheet is dismissed.
NSDictionary *SGAutoDJReplayCandidate(void);
BOOL SGAutoDJReplay(NSDictionary *pair);
NSString *SGAutoDJRestartOccurrence(void);
BOOL SGAutoDJRestartIncoming(NSString *occurrence);
// Called by the visible player badge after it has drawn the outgoing overlap state.
void SGAutoDJPlayerMixingPresentationObserved(void);
SPTPlayerTrack *SGAutoDJPlayerPreparedIncomingTrack(void);
// Outgoing occurrence from 12 seconds before through 12 seconds after its cue,
// while its exact playback identity remains active. Presentation-only; this
// never indicates that the incoming audio is audible.
NSString *SGAutoDJPlayerLateCueOutgoingURI(void);
double SGAutoDJPlayerOutgoingPresentationDuration(void);
// The redesigned clock reached its natural end during an exact A/B hold.
// This observation cannot establish an audio overlap or schedule an effect.
void SGAutoDJPlayerOutgoingClockEnded(NSString *occurrence);
// Full duration of the exact promoted track, including its overlap.
double SGAutoDJPlayerIncomingSourceDuration(void);

void SGAutoDJMenuReady(BOOL ready);
BOOL SGAutoDJPortableHost(void);
BOOL SGAutoDJCanUsePlayerMenu(NSDictionary *pair);
BOOL SGAutoDJUsesPlayerRuntime(void);
void SGAutoDJReportStage(NSString *stage, NSString *value);
void SGAutoDJObserveConnectRoute(id aggregator);
