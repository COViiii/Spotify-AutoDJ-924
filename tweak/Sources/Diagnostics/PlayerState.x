// Debug builds only: the player the driver reads its state from (Driver.m).
#import "Core/SGCore.h"
#import "Diagnostics.h"
#import "Headers/SPTPlayer.h"

static __weak id sg_player;

id SGDiagnosticsPlayer(void) {
    return sg_player;
}

%hook SPTEsperantoPlayer
- (id)state {
    id state = %orig;
    // Several screen-scoped wrappers exist. An empty wrapper must not replace the one that
    // actually reported a track, or driver state/seek/pause can target an idle player.
    if (!sg_player || ([state isKindOfClass:objc_getClass("SPTPlayerState")] &&
                      ((SPTPlayerState *)state).track.URI)) sg_player = self;
    return state;
}
%end

%ctor {
    if (!SGIsDebugBuild()) return;
    %init;
    SGRequireClasses(@[@"SPTEsperantoPlayer"]);
}
