#import <Foundation/Foundation.h>
@class SPTPlayerTrack;

// Main-thread preference reconciliation, also safe to call from another thread.
void SGAutoDJStreamingRefresh(void);
void SGAutoDJStreamingStyleChanged(void);
// Any thread: invalidate pending analysis before forwarding a native control command.
void SGAutoDJStreamingCancel(void);
// Read-only diagnostics. Marshals to main when necessary.
NSDictionary *SGAutoDJStreamingStatus(void);
// The player observes these states on main. 0 hidden, 1 ready, 2 audible overlap.
extern NSNotificationName const SGAutoDJPlayerMixPresentationDidChangeNotification;
NSInteger SGAutoDJPlayerMixPresentationState(void);
NSString *SGAutoDJPlayerHeldOutgoingURI(void);
// Called by the visible player badge after it has drawn the outgoing overlap state.
void SGAutoDJPlayerMixingPresentationObserved(void);
SPTPlayerTrack *SGAutoDJPlayerPreparedIncomingTrack(void);
// Outgoing occurrence from 12 seconds before through 12 seconds after its cue,
// while its exact playback identity remains active. Presentation-only; this
// never indicates that the incoming audio is audible.
NSString *SGAutoDJPlayerLateCueOutgoingURI(void);
double SGAutoDJPlayerOutgoingPresentationDuration(void);

void SGAutoDJMenuReady(BOOL ready);
BOOL SGAutoDJPortableHost(void);
BOOL SGAutoDJUsesPlayerRuntime(void);
void SGAutoDJReportStage(NSString *stage, NSString *value);
void SGAutoDJObserveConnectRoute(id aggregator);
