#define SG_AUTOMATIC_RUNTIME_ENTRY automaticRuntimeOriginalMain
#import "automatic-runtime.m"
#undef SG_AUTOMATIC_RUNTIME_ENTRY

static NSData *capturedProductionResponse(void) {
    return [NSData dataWithContentsOfFile:@"fixtures/production-fallback-transition.pb"];
}

static NSDictionary *autoplayWitnessWithAudio(Fixture *f, NSDictionary *outAudio, NSDictionary *inAudio) {
    NSDictionary *metadata = @{ @"context_uri":f.state[@"contextURI"],
        @"autoplay.is_autoplay":@"true", ModeKey:@"auto" };
    NSMutableDictionary *out = [metadata mutableCopy], *in = [metadata mutableCopy];
    [out addEntriesFromDictionary:outAudio];
    [in addEntriesFromDictionary:inAudio];
    NSMutableData *wire = [NSMutableData data];
    integer(wire, 1, 7);
    bytes(wire, 2, automaticProvidedBy(f.state[@"uri"], f.state[@"uid"], out, @"autoplay"));
    bytes(wire, 3, automaticProvidedBy(f.state[@"nextURI"], f.state[@"nextUID"], in, @"autoplay"));
    NSDictionary *decoded = SGAutoDJOrderedQueueDecode(wire, f.state[@"uri"], f.state[@"uid"], NULL);
    if (!decoded) return nil;
    NSMutableDictionary *witness = [decoded mutableCopy];
    witness[@"setQueueSourceWire"] = wire;
    witness[@"acceptedGeneration"] = @7;
    witness[@"receivedAt"] = @(f.now);
    witness[@"boundIdentity"] = @[f.state[@"sessionID"], f.state[@"contextURI"], f.state[@"playbackID"],
        f.state[@"uri"], f.state[@"uid"], f.state[@"controlRevision"]];
    return [witness copy];
}

static NSDictionary *capturedAutoplayWitness(Fixture *f) {
    return autoplayWitnessWithAudio(f, @{}, @{});
}

static void configureCapturedPair(Fixture *f) {
    f.state[@"sessionID"] = @"2BMtJi6lrlaNiYtCe2Oxgf";
    f.state[@"contextURI"] = @"spotify:track:0cGSVOwXOlDrPpjV2lJthP";
    f.state[@"playbackID"] = @"abb3d414605ebe4d2cdb980e38626ec8";
    f.state[@"controlRevision"] = @10;
    f.state[@"uri"] = @"spotify:track:1lhHWyCA45QNJO7HznfppW";
    f.state[@"uid"] = @"9332b0b5eee86c00";
    f.state[@"nextURI"] = @"spotify:track:2CLzpljGsOPW7GyWyPRRP9";
    f.state[@"nextUID"] = @"ca03a26e8b450841";
    f.state[@"position"] = @0.680;
    f.state[@"duration"] = @196.0;
    f.state[@"incomingDuration"] = @192.130;
    f.state[@"blendSeconds"] = @5.0;
    f.state[@"metadata"] = @{ ModeKey:@"auto", @"A-only":@"preserve" };
    f.state[@"nextMetadata"] = @{};
    NSDictionary *identity = @{ @"sessionID":f.state[@"sessionID"], @"contextURI":f.state[@"contextURI"],
        @"playbackID":f.state[@"playbackID"], @"uri":f.state[@"uri"], @"uid":f.state[@"uid"],
        @"nextURI":f.state[@"nextURI"], @"nextUID":f.state[@"nextUID"],
        @"controlRevision":f.state[@"controlRevision"] };
    f.state[@"nativeSourceBounds"] = @{ @"proof":@"TRACK_V4=10.duration7.sint32-ms",
        @"token":@"50D45D8D-45B2-40EF-84AC-83CD3860BC28", @"issuedAt":@(f.now - .1),
        @"expiresAt":@(f.now + 20), @"outgoingSeconds":@203.863, @"incomingSeconds":@192.130,
        @"identity":identity };
    f.state[@"orderedQueueWitness"] = capturedAutoplayWitness(f);
}

// The saved protobufs contain native candidates, not the pre-publication
// ordered maps. Supply controlled envelopes to test each clock classification.
static void checkPromotionClock(NSString *file, NSString *nextID, double shown,
                                int cue, int span, int nextStart, int nextSpan, double inSeconds) {
    double outSeconds = 238.200;
    NSData *response = [NSData dataWithContentsOfFile:[@"fixtures" stringByAppendingPathComponent:file]];
    for (NSString *scenario in @[@"matched", @"incoming-overlap-mismatch", @"clock-offset-mismatch",
                                  @"missing-envelope", @"envelope-changed-before-publication"]) {
        Fixture *f = automaticFixture();
        configureCapturedPair(f);
        f.state[@"uri"] = @"spotify:track:44jlXSyr4ZQVpY0tCvK1Sh";
        f.state[@"nextURI"] = [@"spotify:track:" stringByAppendingString:nextID];
        f.state[@"duration"] = @(shown);
        f.state[@"incomingDuration"] = @(inSeconds);
        NSMutableDictionary *bounds = [f.state[@"nativeSourceBounds"] mutableCopy];
        NSMutableDictionary *identity = [bounds[@"identity"] mutableCopy];
        identity[@"uri"] = f.state[@"uri"];
        identity[@"nextURI"] = f.state[@"nextURI"];
        bounds[@"identity"] = identity;
        bounds[@"outgoingSeconds"] = @(outSeconds);
        bounds[@"incomingSeconds"] = @(inSeconds);
        f.state[@"nativeSourceBounds"] = bounds;
        BOOL missedClock = [scenario isEqual:@"clock-offset-mismatch"];
        NSDictionary *out = @{@"automix.transition_uri":@"spotify:core-auto-transition",
            @"audio.fade_out_start_time": [@(cue + (missedClock ? 20 : 0)) stringValue],
            @"audio.fade_out_duration": [@(span) stringValue]};
        NSDictionary *in = @{@"automix.transition_uri":@"spotify:core-auto-transition",
            @"audio.fade_in_start_time":[@(nextStart) stringValue], @"audio.fade_in_duration":[@(nextSpan) stringValue],
            @"audio.fade_overlap":[@(span + ([scenario isEqual:@"incoming-overlap-mismatch"] ? 250 : 0)) stringValue]};
        f.state[@"orderedQueueWitness"] = [scenario isEqual:@"missing-envelope"] ? capturedAutoplayWitness(f) :
            autoplayWitnessWithAudio(f, out, in);
        __block NSDictionary *submitted = nil;
        [f.runtime setAutoplayRecipeSubmitter:^(NSDictionary *candidate, SGAutoDJCurrentRefreshCompletion completion) {
            (void)completion;
            submitted = candidate;
        }];
        [f.runtime tick];
        if (f.transport.fetchCalls.count) fetchReplyAt(f, 0, mixabilityForPair(1, 1, f.state[@"uri"],f.state[@"nextURI"]));
        Call *call = f.transport.calls.lastObject;
        check([call.method isEqual:@"GetComputedTransitions"], "clock fixture reaches exact-pair native analysis");
        if (![call.method isEqual:@"GetComputedTransitions"]) continue;
        if ([scenario isEqual:@"envelope-changed-before-publication"])
            f.state[@"orderedQueueWitness"] = capturedAutoplayWitness(f);
        replyAt(f, f.transport.calls.count - 1, response);
        waitFor(^BOOL { return submitted != nil || [[f.runtime status][@"detail"] containsString:@"audio timing changed"]; });
        if ([scenario isEqual:@"envelope-changed-before-publication"]) {
            check(!submitted && [[f.runtime status][@"detail"] containsString:@"audio timing changed"],
                  "withhold publication if the accepted pair no longer has the same active envelope");
            continue;
        }
        check(submitted != nil, "normal publication is reachable with or without native timing proof");
        double endMs = [submitted[@"startAms"] doubleValue] + [submitted[@"durationMs"] doubleValue];
        if ([scenario isEqual:@"matched"]) {
            check(endMs > shown * 1000 && endMs <= outSeconds * 1000,
                  "matched active audio clocks allow a full native phrase across promotion within the source");
            printf("Source-bound %s: A=%d B=%d duration=%d\n", file.UTF8String, [submitted[@"startAms"] intValue],
                   [submitted[@"startBms"] intValue], [submitted[@"durationMs"] intValue]);
        } else {
            check(endMs > 0 && endMs <= shown * 1000,
                  "missing, mismatched or merely nearby envelope retains the strict presentation deadline");
        }
    }
}

#ifndef SG_STYLE_REPLAN_FIXTURE
int main(void) {
    @autoreleasepool {
        NSData *response = capturedProductionResponse();
        check(response.length == 577, "runtime regression loads the exact archived native response");

        Fixture *accepted = automaticFixture();
        configureCapturedPair(accepted);
        __block NSUInteger nativeSubmissions = 0;
        __block NSDictionary *submittedCandidate = nil;
        [accepted.runtime setAutoplayRecipeSubmitter:^(NSDictionary *candidate,
                SGAutoDJCurrentRefreshCompletion completion) {
            (void)completion;
            ++nativeSubmissions;
            submittedCandidate = [candidate copy];
        }];
        [accepted.runtime tick];
        check(accepted.transport.fetchCalls.count == 1,
            "normal runtime tick dispatches native mixability for the exact autoplay pair");
        fetchReplyAt(accepted, 0, mixabilityForPair(1, 1, accepted.state[@"uri"], accepted.state[@"nextURI"]));
        NSUInteger analysis = NSNotFound;
        for (NSUInteger i = 0; i < accepted.transport.calls.count; ++i)
            if ([accepted.transport.calls[i].method isEqual:@"GetComputedTransitions"]) { analysis = i; break; }
        check(analysis != NSNotFound, "normal runtime entry reaches the native transition response callback");
        accepted.now += 1.25;
        accepted.state[@"orderedQueueWitness"] = capturedAutoplayWitness(accepted);
        if (analysis != NSNotFound) replyAt(accepted, analysis, response);
        BOOL dispatched = waitFor(^BOOL { return nativeSubmissions == 1; });
        check(dispatched && nativeSubmissions == 1,
            "bounded recovery reaches the ordinary autoplay submitter after a slow reply and fresh same-pair receipt");
        check([submittedCandidate[@"occurrence"][ @"outgoingURI"] isEqual:accepted.state[@"uri"]] &&
              [submittedCandidate[@"occurrence"][ @"incomingURI"] isEqual:accepted.state[@"nextURI"]],
            "normal submitter receives a candidate bound to the exact captured pair occurrence");
        check([submittedCandidate[@"startAms"] doubleValue] +
              [submittedCandidate[@"durationMs"] doubleValue] <= 196000 &&
              [submittedCandidate[@"startBms"] isEqual:@0],
            "submitted candidate carries the bounded retimed cue and unchanged incoming cue");

        Fixture *stale = automaticFixture();
        configureCapturedPair(stale);
        __block NSUInteger staleSubmissions = 0;
        [stale.runtime setAutoplayRecipeSubmitter:^(NSDictionary *candidate,
                SGAutoDJCurrentRefreshCompletion completion) {
            (void)candidate; (void)completion; ++staleSubmissions;
        }];
        [stale.runtime tick];
        if (stale.transport.fetchCalls.count) fetchReplyAt(stale, 0,
            mixabilityForPair(1, 1, stale.state[@"uri"], stale.state[@"nextURI"]));
        NSUInteger staleAnalysis = NSNotFound;
        for (NSUInteger i = 0; i < stale.transport.calls.count; ++i)
            if ([stale.transport.calls[i].method isEqual:@"GetComputedTransitions"]) { staleAnalysis = i; break; }
        check(staleAnalysis != NSNotFound, "stale-pair fixture reaches the same production analysis callback");
        if (staleAnalysis != NSNotFound) {
            stale.state[@"playbackID"] = @"changed-playback-before-analysis-reply";
            stale.state[@"orderedQueueWitness"] = capturedAutoplayWitness(stale);
            replyAt(stale, staleAnalysis, response);
        }
        pump(.05);
        BOOL staleWrite = NO;
        for (Call *call in stale.transport.calls)
            if ([call.method isEqual:@"UpdateContextTrack"]) staleWrite = YES;
        check(!staleWrite && staleSubmissions == 0,
            "late response for the old playback identity is rejected before native submission");
        check([stale.runtime status][@"validatedAnalysisPolicyFallback"] == nil ||
              ![[stale.runtime status][@"validatedAnalysisPolicyFallback"] boolValue],
            "stale response cannot retain an accepted fallback marker");
        checkPromotionClock(@"iphone-dec04-godinama-zauvek.pb", @"4eN2f7wfk5D5sMVpc6F7HU",
                            202.160, 205160, 10787, 8304, 10323, 204.0);
        checkPromotionClock(@"iphone-dec02-short-countdown.pb", @"4UIHmdmi806MCCQ8RWZi6V",
                            229.010, 232010, 5000, 0, 5000, 276.106);
        printf("Runtime fallback regression: %d checks, %d failures\n", checks, failures);
        return failures ? 1 : 0;
    }
}

#endif
