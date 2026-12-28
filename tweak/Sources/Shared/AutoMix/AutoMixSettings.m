#import "SGAutoDJGaplessPolicy.h"
#import "SGAutoDJMixHistory.h"
#import "Shared/Sing/SGSingVocalActivity.h"
#import "Shared/Sing/Sing.h"
#import "Shared/VitrineDJ/VitrineDJ.h"
#import "Shared/Player/PlayerState.h"
// The AutoMix page (App/ModSettings.x links it from the root, under either look): the switch, then the style and
// the blend length, which is only relevant to the ordinary Crossfade style.
// Smart AutoDJ selects a launch-bound playback backend; its remote-config setting changes on a fresh response.
#import "Core/SGCore.h"
#import "Settings/SGModPage.h"
#import "AutoMix.h"
#import "SGAutoDJClubOrder.h"
#import "Settings/SGPageStyle.h"
#import "SGAutoDJTransitionPreview.h"
#import "StreamingAutoDJ.h"
#import "SGAutoDJStreamingPlan.h"
#import "SGAutoDJPairPreference.h"
#import "SGAutoDJTempoPreference.h"

// Spotify's own crossfade slider (Settings > Playback) runs from 0, which is off and is the switch here, to 12 s.
static const double kShortest = 1, kLongest = 12;

static NSString *mixHistoryString(id value) {
    return [value isKindOfClass:NSString.class] ? value : nil;
}

static NSDictionary *mixStage(NSDictionary *pair, NSString *key) {
    NSDictionary *entry=pair[key];
    if (![entry isKindOfClass:NSDictionary.class]) return nil;
    id details=entry[@"details"];
    return [details isKindOfClass:NSDictionary.class] ? details : nil;
}

static UIViewController *recentTransitions(void) {
    NSString *cache=NSSearchPathForDirectoriesInDomains(NSCachesDirectory,NSUserDomainMask,YES).firstObject;
    NSData *data=[NSData dataWithContentsOfFile:[cache stringByAppendingPathComponent:@"Vitrine/AutoDJ-history.json"]];
    NSDictionary *history=data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    NSArray *pairs=[history isKindOfClass:NSDictionary.class] && [history[@"pairs"] isKindOfClass:NSArray.class] ? history[@"pairs"] : @[];
    NSMutableArray *rows=[NSMutableArray array];
    for (NSDictionary *pair in pairs.reverseObjectEnumerator) {
        if (![pair isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *observation=mixStage(pair,@"observation");
        BOOL confirmed=SGAutoDJHistoryHasOverlap(mixStage(pair,@"audio"));
        NSString *from=SGAutoDJHistoryTitle(observation[@"trackTitle"]), *to=SGAutoDJHistoryTitle(observation[@"nextTitle"]);
        BOOL named=from.length && to.length;
        if (!confirmed && !named) continue;
        // Spotify may have sent the titles after the initial queue snapshot.
        // Keep a real audio result visible without exposing either track URI.
        if (!from) from=SGL(@"Unknown track");
        if (!to) to=SGL(@"Unknown track");
        NSDictionary *analysis=mixStage(pair,@"analysis"), *publication=mixStage(pair,@"publication");
        NSString *result=nil;
        if (confirmed) result=@"Overlap detected in audio";
        else if (mixStage(pair,@"mixingSignal")) result=@"Player reported Mixing";
        else if (mixStage(pair,@"readySignal")) result=@"Prepared for playback";
        else if ([analysis[@"outcome"] isEqual:@"timed-out"] || [publication[@"outcome"] isEqual:@"timed-out"])
            result=@"Spotify did not confirm in time";
        else if ([analysis[@"outcome"] isEqual:@"rejected"] || [analysis[@"outcome"] isEqual:@"mixability-unavailable"])
            result=@"No suitable transition";
        else if ([analysis[@"outcome"] isEqual:@"selected-native-menu"]) result=@"Smart recipe selected";
        else if (publication) result=@"Playback unconfirmed";
        if (!result) continue;
        // A promotion can install a different cue. Its details belong to that plan alone.
        for (NSString *key in @[@"startAms", @"startBms", @"durationMs"]) {
            if (publication[key] && analysis[key] && ![publication[key] isEqual:analysis[key]]) {
                analysis=nil;
                break;
            }
        }
        NSString *technique=mixHistoryString(publication[@"technique"]) ?: mixHistoryString(analysis[@"technique"]);
        NSNumber *overlap=publication[@"overlapPlaybackSeconds"] ?: analysis[@"overlapPlaybackSeconds"];
        if (![overlap isKindOfClass:NSNumber.class] || !(overlap.doubleValue>0)) {
            NSNumber *duration=publication[@"durationMs"] ?: analysis[@"durationMs"];
            overlap=[duration isKindOfClass:NSNumber.class] ? @(duration.doubleValue/1000.) : nil;
        }
        NSString *subtitle=result;
        if (technique.length && overlap.doubleValue>0)
            subtitle=[NSString stringWithFormat:@"%@ · %@ · %.1f s",result,[technique stringByReplacingOccurrencesOfString:@"-" withString:@" "],overlap.doubleValue];
        NSString *title=[NSString stringWithFormat:@"%@ → %@",from,to];
        NSNumber *when=confirmed ? pair[@"audio"][@"time"] : nil;
        if (!named && [when isKindOfClass:NSNumber.class] && isfinite(when.doubleValue) && when.doubleValue>0) {
            NSString *time=[NSDateFormatter localizedStringFromDate:[NSDate dateWithTimeIntervalSince1970:when.doubleValue]
                dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle];
            title=[title stringByAppendingFormat:@" · %@",time];
        }
        SGModRow *row=SGPageRow(title,^{
            NSMutableArray *details=[NSMutableArray arrayWithObject:SGStatRow(@"Result",^{return result;})];
            if (technique.length) [details addObject:SGStatRow(@"Planned effect",^{
                return [technique stringByReplacingOccurrencesOfString:@"-" withString:@" "];
            })];
            NSNumber *bpmA=publication[@"outgoingBPM"] ?: analysis[@"outgoingBPM"];
            NSNumber *bpmB=publication[@"incomingBPM"] ?: analysis[@"incomingBPM"];
            if ([bpmA isKindOfClass:NSNumber.class] && [bpmB isKindOfClass:NSNumber.class])
                [details addObject:SGStatRow(@"Tempo at the cues",^{
                    return [NSString stringWithFormat:@"%.1f → %.1f BPM",bpmA.doubleValue,bpmB.doubleValue];
                })];
            NSString *keys = mixHistoryString(publication[@"camelotAtCues"]) ?: mixHistoryString(analysis[@"camelotAtCues"]);
            if (keys.length) [details addObject:SGStatRow(@"Camelot keys at the cues", ^{ return keys; })];
            NSString *direction=mixHistoryString(publication[@"energyDirection"]) ?: mixHistoryString(analysis[@"energyDirection"]);
            if ([direction isEqual:@"lift"] || [direction isEqual:@"release"])
                [details addObject:SGStatRow(@"Energy at the cues",^{return [direction isEqual:@"lift"] ? @"Rises" : @"Falls";})];
            NSDictionary *coverageNames = @{@"both-tracks":@"Both songs", @"outgoing-only":@"Outgoing song",
                                             @"incoming-only":@"Incoming song"};
            for (NSString *key in @[@"musicUnderstandingCoverage", @"timedLyricCoverage"]) {
                NSString *coverage = mixHistoryString(publication[key]) ?: mixHistoryString(analysis[key]);
                NSString *songs = coverage ? coverageNames[coverage] : nil;
                if (songs) {
                    NSString *label = [key isEqual:@"musicUnderstandingCoverage"] ? @"Music Understanding" : @"Timed lyrics";
                    [details addObject:SGStatRow(label, ^{ return songs; })];
                }
            }
            for (NSString *key in @[@"startAms",@"startBms"]) {
                NSNumber *ms=publication[key] ?: analysis[key];
                if (![ms isKindOfClass:NSNumber.class] || ms.doubleValue<0) continue;
                NSInteger seconds=ms.integerValue/1000;
                [details addObject:SGStatRow([key isEqual:@"startAms"] ? @"Outgoing cue" : @"Incoming cue",^{
                    return [NSString stringWithFormat:@"%ld:%02ld",(long)(seconds/60),(long)(seconds%60)];
                })];
            }
            if (overlap.doubleValue>0)
                [details addObject:SGStatRow(@"Planned overlap",^{
                    return [NSString stringWithFormat:@"%.1f s",overlap.doubleValue];
                })];
            NSNumber *cueA=publication[@"startAms"] ?: analysis[@"startAms"];
            NSNumber *cueB=publication[@"startBms"] ?: analysis[@"startBms"];
            NSNumber *sourceSpan=publication[@"durationMs"] ?: analysis[@"durationMs"];
            if ([cueA isKindOfClass:NSNumber.class] && [cueB isKindOfClass:NSNumber.class] &&
                [sourceSpan isKindOfClass:NSNumber.class] && cueA.doubleValue>=0 && cueB.doubleValue>=0 &&
                sourceSpan.doubleValue>0 && overlap.doubleValue>0) {
                [details addObject:SGPageRow(@"Preview transition timing", ^{
                    return SGAutoDJTransitionPreview(from,to,cueA.doubleValue/1000.,cueB.doubleValue/1000.,
                        sourceSpan.doubleValue/1000.,overlap.doubleValue,technique);
                })];
            }
            NSDictionary *identity = pair[@"pair"];
            NSString *key = [identity isKindOfClass:NSDictionary.class] ?
                SGAutoDJPairPreferenceKey(identity[@"uri"], identity[@"nextURI"]) : nil;
            if (key && named) {
                NSArray *labels = @[@"Automatic", @"Beat-matched dance", @"Hip-hop", @"Pop",
                                    @"Filtered crossfade", @"Smart crossfade", @"Block Smart AutoDJ"];
                NSArray *values = @[@"", @"dance", @"hip-hop", @"pop", @"filter", @"crossfade", @"blocked"];
                SGModRow *preference = SGMenuRow(@"Next time this pair plays", labels, ^NSString *{
                    NSUInteger index = [values indexOfObject:SGAutoDJPairPreference(key) ?: @""];
                    return labels[index == NSNotFound ? 0 : index];
                }, ^(NSInteger index) {
                    if (index < 0 || (NSUInteger)index >= values.count) return;
                    if (index == 0) [NSUserDefaults.standardUserDefaults removeObjectForKey:key];
                    else [NSUserDefaults.standardUserDefaults setObject:values[index] forKey:key];
                    SGAutoDJStreamingStyleChanged();
                });
                [details addObject:preference];
            }
            return [[SGModPage alloc] initWithTitle:@"Transition" intro:title sections:@[SGSection(nil,details)] footer:nil];
        });
        row.subtitle=subtitle;
        [rows addObject:row];
    }
    return [[SGModPage alloc] initWithTitle:@"Recent transitions" intro:nil
        sections:rows.count ? @[SGSection(nil,rows)] : @[]
        footer:rows.count ? nil : @"New transitions appear here as you listen with Smart AutoDJ."];
}

UIViewController *SGAutoMixSettingsPage(void) {
    SGModRow *toggle = SGOptionRow(@"Enable mixing", nil, SGKeyAutoMix);
    toggle.changed = ^(BOOL on) { SGAutoMixApply(on); SGAutoDJStreamingStyleChanged(); };

    __block __weak SGModPage *weakPage;
    NSArray<NSString *> *styles = @[@"Smart AutoDJ", @"Crossfade"];
    SGModRow *style = SGMenuRow(@"Style", styles, ^NSString *{ return styles[(NSUInteger)SGAutoMixCurrentStyle()]; },
                                ^(NSInteger index) { SGAutoMixSetStyle(index); SGAutoDJStreamingStyleChanged(); [weakPage refreshVisibility]; });
    style.waitsOn = SGKeyAutoMix;

    SGModRow *sound = SGStatRow(@"Smart AutoDJ", ^{ return @"Waiting"; });
    sound.subtitle = @"Mixing resumes when Karaoke or Stage finishes processing the audio.";
    sound.visible = ^BOOL {
        return SGFlag(SGKeyAutoMix, NO) && SGAutoMixCurrentStyle() == SGAutoMixBeatMatched && SGSingBlocksAutoDJ();
    };
    SGModRow *dj = SGStatRow(@"Vitrine DJ", ^{ return @"Waiting"; });
    dj.subtitle = @"Smart AutoDJ mixes adjacent songs in the same set and waits during announcements or skipped intros.";
    dj.visible = ^BOOL {
        return SGFlag(SGKeyAutoMix, NO) && SGAutoMixCurrentStyle() == SGAutoMixBeatMatched &&
            SGVitrineDJPlays() && !SGVitrineDJCanMix(SGPlayerState());
    };

    NSArray<NSString *> *styleNames = @[@"Automatic", @"Beat-matched dance", @"Hip-hop", @"Pop", @"Filtered crossfade", @"Smart crossfade"];
    NSArray<NSString *> *styleKeys = @[@"automatic", @"dance", @"hip-hop", @"pop", @"filter", @"crossfade"];
    SGModRow *character = SGMenuRow(@"Transition style", styleNames, ^NSString *{
        NSString *stored = [NSUserDefaults.standardUserDefaults stringForKey:SGAutoDJPreferredStyleKey];
        NSUInteger index = [styleKeys indexOfObject:stored ?: @"automatic"];
        return styleNames[index == NSNotFound ? 0 : index];
    }, ^(NSInteger index) {
        if (index < 0 || (NSUInteger)index >= styleKeys.count) return;
        [NSUserDefaults.standardUserDefaults setObject:styleKeys[index] forKey:SGAutoDJPreferredStyleKey];
        SGAutoDJStreamingStyleChanged();
    });
    character.waitsOn = SGKeyAutoMix;
    character.visible = ^BOOL { return SGAutoMixCurrentStyle() == SGAutoMixBeatMatched; };

    NSArray *overlapModes = @[@"Adaptive", @"Long overlap"];
    SGModRow *overlap = SGMenuRow(@"Overlap", overlapModes, ^NSString *{
        return overlapModes[SGAutoDJPrefersLongOverlap() ? 1 : 0];
    }, ^(NSInteger index) {
        if (index < 0 || index > 1) return;
        [NSUserDefaults.standardUserDefaults setBool:index == 1 forKey:SGAutoDJOverlapPreference];
        SGAutoDJStreamingStyleChanged();
    });
    overlap.waitsOn = SGKeyAutoMix;
    overlap.visible = ^BOOL { return SGAutoMixCurrentStyle() == SGAutoMixBeatMatched; };

    SGModRow *blend = SGSliderRow(@"Blend length", nil, kShortest, kLongest, 1,
        ^double {
            SGTransitionSettings s;
            return SGTransitionSettingsKept(&s) ? MAX(kShortest, MIN(kLongest, s.milliseconds / 1000.0)) : 5;
        },
        ^(double value) { SGAutoMixSetSeconds(lround(value)); },
        ^NSString *(double value) { return [NSString stringWithFormat:SGL(@"%ld s"), lround(value)]; });
    blend.waitsOn = SGKeyAutoMix;
    blend.visible = ^BOOL { return SGAutoMixCurrentStyle() == SGAutoMixCrossfade; };

    SGModRow *stretch = SGSliderRow(@"Maximum tempo stretch",
        @"Limits the playback speed ratio for each deck in a beatmatched transition.", 0, 25, 1,
        ^double { return SGAutoDJStretchPercent(); },
        ^(double value) {
            if (lround(value)==0) [NSUserDefaults.standardUserDefaults removeObjectForKey:SGAutoDJStretchPreference];
            else [NSUserDefaults.standardUserDefaults setInteger:lround(value) forKey:SGAutoDJStretchPreference];
            SGAutoDJStreamingStyleChanged();
        },
        ^NSString *(double value) { return lround(value)==0 ? @"Automatic" : [NSString stringWithFormat:@"%ld%%", lround(value)]; });
    stretch.waitsOn = SGKeyAutoMix;
    stretch.visible = ^BOOL { return SGAutoMixCurrentStyle() != SGAutoMixCrossfade; };

    SGModRow *forceGapless=SGOptionRow(@"Mix gapless album transitions",
        @"Override Spotify’s gapless marker when playing an album in order.", SGAutoDJForceGaplessKey);
    forceGapless.waitsOn=SGKeyAutoMix;
    forceGapless.visible=^BOOL { return SGAutoMixCurrentStyle()==SGAutoMixBeatMatched; };
    forceGapless.changed=^(BOOL on){ SGAutoDJStreamingStyleChanged(); };

    SGModRow *voice = SGOptionRow(@"Use Karaoke vocal analysis",
        @"Uses previously saved vocal analysis for matched Lossless files without loading the Karaoke model.",
        SGKeySingMixVocalActivity);
    voice.changed = ^(BOOL on) { SGAutoDJStreamingStyleChanged(); };
    voice.visible = ^BOOL { return SGAutoMixCurrentStyle() != SGAutoMixCrossfade; };

    voice.waitsOn = SGKeyAutoMix;
    NSArray *orders = @[@"Club", @"Spotify"];
    SGModRow *order = SGMenuRow(@"Autoplay order", orders, ^NSString *{
        return orders[SGDJClubOrderEnabled() ? 0 : 1];
    }, ^(NSInteger choice) {
        if ((choice == 0 || choice == 1) && SGDJClubOrderEnabled() != (choice == 0))
            [NSUserDefaults.standardUserDefaults setBool:choice == 1 forKey:SGDJClubOrderOff];
    });
    order.waitsOn = SGKeyAutoMix;
    order.visible = character.visible;
    NSString *note = @"AutoDJ is available on Free and Premium. Some tracks may play without a mix.";
    NSString *feedback = [SGRepoURL stringByAppendingString:@"/issues/new/choose"];
    SGModPage *page = [[SGModPage alloc] initWithTitle:@"AutoDJ" intro:nil sections:@[
        SGNotedSection(nil, @[toggle, style, sound, dj], note),
        SGNotedSection(@"Transitions", @[character, overlap, blend, order],
            @"Smart AutoDJ adapts to each pair. Club can reorder upcoming autoplay recommendations. Choose Spotify to keep their order."),
        SGSection(nil, @[SGWithSymbol(SGPageRow(@"Recent transitions", ^{ return recentTransitions(); }), @"clock.arrow.circlepath")]),
        SGSection(@"Advanced", @[stretch, forceGapless, voice]),
        SGSection(nil, @[SGLinkRow(@"AutoDJ feedback", @"Share a transition or suggest a collaboration", feedback)]),
    ] footer:@"Auto mix means a transition is ready. Mixing means it has started."];
    weakPage = page;
    return page;
}
