// Enter the already accepted native A/B transition via the same absolute
// seek as the slider. Nothing here writes the queue or announces an overlap.
static double sg_mixNowLastSeek;
static NSString *sg_mixNowLastPlayback;

static double mixNowTarget(NSDictionary *pair, double position, double duration) {
    double cue=[pair[@"startAms"] doubleValue]/1000.;
    double span=[pair[@"durationMs"] doubleValue]/1000.;
    if (!isfinite(duration) || duration<=0 || !isfinite(position) || position<0 ||
        !isfinite(cue) || cue<=0 || !isfinite(span) || span<=0 ||
        position>=cue) return NAN;
    // Leave time for decoder priming, an outgoing-only witness and the
    // tempo bridge. Jump by whole beats when an outgoing BPM is available.
    double lead=span<9 ? 6.25 : 3.25;
    double bpm=[pair[@"tempoBridge"][@"outgoingBPM"] doubleValue];
    // Spotify can end the displayed timeline at promotion, 3 s before
    // the source fade. Seek within the visible slider, never past it.
    if (cue>duration+.1) {
        double source=[pair[@"outgoingSourceSeconds"] doubleValue];
        if (!isfinite(source) || source+.001<cue+span || cue-duration>lead) return NAN;
    }
    double delta=fmin(cue-lead,duration-.5)-position;
    if (isfinite(bpm) && bpm>=45 && bpm<=240) {
        double beat=60./bpm;
        delta=floor(delta/beat)*beat;
    }
    return delta>=.75 ? position+delta : NAN;
}

static BOOL mixNowMatchesLive(SPTPlayerState *live) {
    return mixPresentationScopeMatches(live) && mixPresentationOutgoingOccurrenceMatches(live) &&
        mixPresentationFutureMatchesPair(live) && live.playbackSpeed>0 &&
        isfinite(mixNowTarget(sg_presentedPair,SGSingSourcePosition(live),live.duration));
}

NSDictionary *SGAutoDJMixNowGestureIdentity(void) {
    if (!NSThread.isMainThread || sg_queueEditPending || !sg_supported || !sg_streaming) return nil;
    NSDictionary *s=rawSnapshot();
    if (![s[@"playbackID"] length] || ![s[@"uid"] length] || ![s[@"nextUID"] length]) return nil;
    return [s dictionaryWithValuesForKeys:@[@"uri",@"uid",@"sessionID",@"playbackID",@"contextURI",
                                         @"nextURI",@"nextUID",@"controlRevision"]];
}

NSDictionary *SGAutoDJMixNowCandidate(void) {
    if (!NSThread.isMainThread || !sg_supported || !sg_streaming || sg_queueEditPending ||
        !sg_presentedPair || [sg_presentedPair[@"observationOnly"] boolValue] ||
        sg_promotedAt || sg_mixBeganAt || sg_nativeMixBeganAt || sg_incomingRevealed ||
        SGAutoDJPlayerMixPresentationState()!=1 || SGAutoDJPlayerBadgeState()!=1 ||
        !text(sg_presentedPair[@"playbackID"]).length || !text(sg_presentedPair[@"uid"]).length ||
        !text(sg_presentedPair[@"nextUID"]).length ||
        [sg_presentedPair[@"uri"] isEqual:sg_presentedPair[@"nextURI"]] ||
        ![SGPlayer() respondsToSelector:@selector(seekTo:)]) return nil;
    double now=NSProcessInfo.processInfo.systemUptime;
    if (now<sg_readySeekUntil || ([sg_mixNowLastPlayback isEqual:sg_presentedPair[@"playbackID"]] &&
        now-sg_mixNowLastSeek<4.)) return nil;
    SPTPlayerState *live=SGPlayerState();
    if (!mixNowMatchesLive(live)) {
        SGAutoDJReportStage(@"mixNowBlocked", !mixPresentationOutgoingOccurrenceMatches(live) ? @"outgoing-changed" :
            !mixPresentationFutureMatchesPair(live) ? @"next-changed" : @"outside-seek-window");
        return nil;
    }
    return sg_presentedPair;
}

static BOOL mixNowCommitAttempt(NSDictionary *candidate, BOOL retry) {
    if (!candidate || !NSThread.isMainThread) return NO;
    NSDictionary *current=SGAutoDJMixNowCandidate();
    if (!current || !mixPresentationPairsEquivalent(candidate,current)) return NO;
    // Re-read the renderer's prepared pair. UI grace and ACK-only badges
    // are intentionally insufficient to move the playhead.
    NSDictionary *ready=[sg_streaming playerMixReadyPair];
    if (!ready && retry && sg_refreshQueue) {
        // Ordered receipts expire after one second. Ask once, then recheck
        // the exact pair and all playback conditions before moving the clock.
        if (![[sg_refreshQueue status][@"pending"] boolValue] &&
            ![sg_refreshQueue requestRefresh:NULL]) return NO;
        SGAutoDJReportStage(@"mixNowCommit",@"refreshing");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,350*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            if (UIApplication.sharedApplication.applicationState==UIApplicationStateActive)
                mixNowCommitAttempt(candidate,NO);
        });
        return NO;
    }
    if (!ready || !mixPresentationPairsEquivalent(current,ready)) {
        SGAutoDJReportStage(@"mixNowCommit",ready ? @"pair-changed" : @"receipt-expired");
        return NO;
    }
    id<SPTPlayer> player=SGPlayer();
    SPTPlayerState *live=SGPlayerState();
    if (![player respondsToSelector:@selector(seekTo:)] || !mixNowMatchesLive(live)) return NO;
    double target=mixNowTarget(current,SGSingSourcePosition(live),live.duration);
    if (!isfinite(target)) return NO;
    sg_mixNowLastPlayback=[text(live.playbackId) copy];
    sg_mixNowLastSeek=NSProcessInfo.processInfo.systemUptime;
    [player seekTo:target];
    SGAutoDJReportStage(@"mixNowCommit",@"requested");
    SGAutoDJReportStage(@"mixNow",@"requested");
    return YES;
}

BOOL SGAutoDJMixNowCommit(NSDictionary *candidate) {
    return mixNowCommitAttempt(candidate,YES);
}

NSString *SGAutoDJRestartOccurrence(void) {
    if (!NSThread.isMainThread || !sg_restartPlayback.length || !sg_restartUID.length ||
        NSProcessInfo.processInfo.systemUptime>sg_restartUntil || sg_queueEditPending ||
        !SGFlag(SGKeyAutoMix,NO) || SGAutoDJPlayerHeldOutgoingURI().length) return nil;
    SPTPlayerState *state=SGPlayerState();
    if (state.isLoading || !(state.isPlaying || state.isPaused) ||
        ![sg_restartPlayback isEqual:state.playbackId] || ![sg_restartUID isEqual:state.track.UID] ||
        ![sg_restartURI isEqual:SGURIString(state.track.URI)] ||
        ![sg_restartRoute isEqual:mixOutputRouteIdentity()] ||
        !(SGPlayerMusicOutput() || portableLocalRoute(state)) ||
        !(SGSingSourcePosition(state) >= 1.) || ![SGPlayer() respondsToSelector:@selector(seekTo:)]) return nil;
    return sg_restartPlayback;
}

BOOL SGAutoDJRestartIncoming(NSString *occurrence) {
    if (![occurrence isEqual:SGAutoDJRestartOccurrence()]) return NO;
    sg_restartUntil=0;
    [SGPlayer() seekTo:0.];
    SGAutoDJReportStage(@"restart",@"incoming-start-requested");
    return YES;
}
