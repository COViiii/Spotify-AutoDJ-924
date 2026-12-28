#if __has_include("selected-menu.inc")
#import "Shared/AdBlock/Protobuf.h"
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-parameter"
#import "selected-menu.inc"
#pragma clang diagnostic pop
#endif
#define main baseline_streaming_main
#import "streaming.m"
#undef main
#import "Shared/AutoMix/SGAutoDJStylePolicy.h"
#import "Shared/AutoMix/SGAutoDJTaste.h"
#import "Shared/AutoMix/SGAutoDJIncomingEnvelope.h"
#import "Shared/AutoMix/SGAutoDJSourceWindow.h"
#import "Shared/AutoMix/SGAutoDJPlanner.h"
#import "Shared/AutoMix/SGAutoDJNativeStyles.h"
#import "Shared/Lyrics/SGKaraokePlannerSnapshot.h"
static NSDictionary*dj(NSData*r,double incoming){return SGAutoDJStreamingDJPlan(r,@"a",@"b",200,incoming,100,5,1,NULL);}
static NSDictionary<NSString *,NSArray<NSDictionary *> *> *testLyrics;
NSArray<NSDictionary<NSString *,NSNumber *> *> *SGKaraokeVocalPhrasesSnapshotForTrack(NSString *trackID) { return testLyrics[trackID]; }
static NSDictionary<NSString *,NSArray<NSDictionary *> *> *testModelActivity;
NSArray<NSDictionary *> *SGSingVocalActivityForTrack(NSString *uri, double duration) {
    return duration > 0 ? testModelActivity[uri] : nil;
}
static NSDictionary *testMusicMaps;
NSDictionary *SGAutoDJMusicMapForTrack(NSString *uri, double duration) {
    NSDictionary *map = testMusicMaps[uri];
    return fabs([map[@"sourceEnd"] doubleValue]-duration) < .01 ? map : nil;
}
static NSDictionary *musicRange(double start, double end, double value) {
    return @{@"start":@(start),@"end":@(end),@"value":@(value)};
}
static NSDictionary *keyRange(double start, double end, int tonic, BOOL minor) {
    return @{@"start":@(start),@"end":@(end),@"tonic":@(tonic),@"minor":@(minor)};
}
static void checkMusicalContrast(NSString *a, NSString *b) {
    NSDictionary *base=@{@3:@180000,@4:@0,@5:@16000,@8:@8,@16:@120,@17:@120,@10:a,@11:b};
    NSMutableDictionary *alternate=[base mutableCopy]; alternate[@4]=@24000;
    NSData *first=transition(overlap(base),@[computedPreset(preset(2,3),1)],1);
    NSData *second=transition(overlap(alternate),@[computedPreset(preset(2,3),1)],1);
    NSData *menu=response(@[first,second]);
    NSDictionary *early=@{@"keyRanges":@[keyRange(0,20,6,NO),keyRange(20,100,9,YES)],
        @"paceRanges":@[musicRange(0,20,100),musicRange(20,100,21)],
        @"shortTermLoudness":@[@{@"time":@4,@"value":@-31},@{@"time":@12,@"value":@-31},
                              @{@"time":@28,@"value":@-14},@{@"time":@36,@"value":@-14}]};
    NSDictionary *out=@{@"sourceEnd":@200,@"keyRanges":@[keyRange(0,200,0,NO)],
        @"paceRanges":@[musicRange(0,200,20)],@"shortTermLoudness":@[@{@"time":@184,@"value":@-14},@{@"time":@192,@"value":@-14}]};
    for (NSString *dimension in @[@"keyRanges",@"paceRanges",@"shortTermLoudness"]) {
        NSUInteger improved=0;
        for (unsigned k=1;k<=48;++k) {
            uint64_t seed=k*57371u+12345u;
            testMusicMaps=nil;
            NSDictionary *regular=SGAutoDJStreamingDJPlan(menu,a,b,200,120,100,5,seed,NULL);
            testMusicMaps=@{a:out,b:@{@"sourceEnd":@120,dimension:early[dimension]}};
            NSDictionary *matched=SGAutoDJStreamingDJPlan(menu,a,b,200,120,100,5,seed,NULL);
            if ([regular[@"startBms"] isEqual:@0] && [matched[@"startBms"] isEqual:@24000]) improved++;
        }
        check(improved>0,[[NSString stringWithFormat:@"%@ changes an actual native cue selection when the alternate passage matches",dimension] UTF8String]);
    }
    testMusicMaps=nil;
    NSDictionary *regular=SGAutoDJStreamingDJPlan(menu,a,b,200,120,100,5,1,NULL);
    testMusicMaps=@{a:out};
    NSDictionary *oneSide=SGAutoDJStreamingDJPlan(menu,a,b,200,120,100,5,1,NULL);
    check([regular[@"selectionScore"] isEqual:oneSide[@"selectionScore"]] &&
          [regular[@"recipeSHA256"] isEqual:oneSide[@"recipeSHA256"]],"one-sided key, pace and level data retain the native choice");
    testMusicMaps=@{a:out,b:@{@"sourceEnd":@120,@"keyRanges":@[keyRange(0,120,9,YES)],
        @"shortTermLoudness":@[@{@"time":@60,@"value":@-35}]}};
    NSDictionary *relative=SGAutoDJStreamingDJPlan(menu,a,b,200,120,100,5,1,NULL);
    check([regular[@"selectionScore"] isEqual:relative[@"selectionScore"]] && !relative[@"loudnessMismatchPenalty"],
          "relative major/minor keys and loudness samples far outside both cues carry no penalty");
    testMusicMaps=@{a:out,b:@{@"sourceEnd":@120,@"keyRanges":early[@"keyRanges"]}};
    NSDictionary *distant=SGAutoDJStreamingDJPlan(response(@[first]),a,b,200,120,100,5,1,NULL);
    check([distant[@"djMixCandidate"] boolValue] && [distant[@"tonalBlendPenalty"] doubleValue]>0 &&
          [distant[@"startBms"] isEqual:@0],"a distant key remains playable when this is the only eligible native mix");
    NSDictionary *incompatible=testMusicMaps;
    NSMutableDictionary *effectBase=[base mutableCopy];
    effectBase[@5]=@8000; effectBase[@8]=@4;
    NSData *effectMenu=response(@[transition(overlap(effectBase),@[computedPreset(preset(1,3),1)],1)]);
    testMusicMaps=nil;
    uint64_t equalCueSeed=57371u+12345u;
    NSDictionary *before=SGAutoDJStreamingDJPlan(effectMenu,a,b,200,120,100,5,equalCueSeed,NULL);
    testMusicMaps=incompatible;
    NSDictionary *after=SGAutoDJStreamingDJPlan(effectMenu,a,b,200,120,100,5,equalCueSeed,NULL);
    check([before[@"technique"] isEqual:@"reverb"] && [after[@"technique"] isEqual:@"filter"] &&
          [before[@"startAms"] isEqual:after[@"startAms"]] && [before[@"startBms"] isEqual:after[@"startBms"]],
          "distant keys favor the native outgoing filter over reverb on the same pair of four-bar cues");
    testMusicMaps=nil;
}
static NSArray *sampledValues(int start, int end, double value) {
    NSMutableArray *samples = [NSMutableArray array];
    for (int second=start; second<=end; ++second) [samples addObject:@{@"time":@(second),@"value":@(value)}];
    return samples;
}
static void checkEnergyHandoffs(NSString *a, NSString *b) {
    NSDictionary *longCue=@{@3:@180000,@5:@16000,@8:@8,@16:@120,@17:@120,@10:a,@11:b};
    NSDictionary *shortCue=@{@3:@192000,@5:@4000,@8:@2,@16:@120,@17:@120,@10:a,@11:b};
    NSData *longPhrase=transition(overlap(longCue),@[computedPreset(preset(2,3),1)],1);
    NSData *twoBars=transition(overlap(shortCue),@[computedPreset(preset(1,3),1)],.8);
    NSData *menu=response(@[longPhrase,twoBars]);
    NSMutableDictionary *grooveCue=[longCue mutableCopy]; grooveCue[@4]=@12000;
    NSData *grooveMenu=response(@[transition(overlap(grooveCue),@[computedPreset(preset(2,3),1)],1)]);
    double previousScore=-INFINITY;
    for (NSNumber *contrast in @[@0,@.25,@.5,@.75,@1]) {
        double factor=contrast.doubleValue;
        testMusicMaps=@{b:@{@"sourceEnd":@120,
            @"drumActivity":[sampledValues(0,11,.1) arrayByAddingObjectsFromArray:sampledValues(12,18,.1+.25*factor)],
            @"shortTermLoudness":[sampledValues(0,11,-24) arrayByAddingObjectsFromArray:sampledValues(12,18,-24+8*factor)]}};
        NSDictionary *graded=SGAutoDJStreamingDJPlan(grooveMenu,a,b,200,120,100,5,19,NULL);
        NSNumber *score=graded[@"musicUnderstandingBoundaryScore"];
        check(score && score.doubleValue>previousScore,"increasing cue contrast strictly increases the measured groove score");
        previousScore=score.doubleValue;
    }
    for (unsigned reverse=0; reverse<2; ++reverse) {
        NSDictionary *out=@{@"sourceEnd":@200,@"drumActivity":sampledValues(180,196,reverse?.9:.1),
            @"shortTermLoudness":sampledValues(180,196,reverse?-14:-24)};
        NSDictionary *in=@{@"sourceEnd":@120,@"drumActivity":sampledValues(0,16,reverse?.1:.9),
            @"shortTermLoudness":sampledValues(0,16,reverse?-24:-14)};
        testMusicMaps=@{a:out,b:in};
        NSMutableDictionary *fourBars=[longCue mutableCopy]; fourBars[@3]=@188000; fourBars[@5]=@8000; fourBars[@8]=@4;
        NSData *singleCue=response(@[transition(overlap(fourBars),@[computedPreset(preset(1,3),1)],1)]);
        NSDictionary *dry=SGAutoDJStreamingDJPlan(singleCue,a,b,200,120,100,5,57371u+12345u,NULL);
        check([dry[@"technique"] isEqual:@"filter"],"a genuine filter sibling clears a contrasting passage without carrying a wet tail onto the next track");
        for (unsigned seed=1; seed<=6; ++seed) {
            NSDictionary *plan=SGAutoDJStreamingDJPlan(menu,a,b,200,120,100,5,seed,NULL);
            check([plan[@"durationBars"] isEqual:@2] && [plan[@"startAms"] isEqual:@192000] &&
                [plan[@"energyDirection"] isEqual:reverse?@"release":@"lift"] && [plan[@"energyContrast"] doubleValue] > .9,
                "identical BPM with corroborated sustained energy step selects two-bar handoff at same outgoing phrase end");
        }
        NSMutableDictionary *plain=[shortCue mutableCopy]; plain[@9]=@NO; plain[@8]=@0;
        NSDictionary *restrained=SGAutoDJStreamingDJPlan(response(@[longPhrase,
            transition(overlap(plain),@[computedPreset(preset(2,1),1)],.8)]),a,b,200,120,100,5,19,NULL);
        check([restrained[@"durationMs"] isEqual:@4000] && [restrained[@"effectVariant"] isEqual:@"native-original"] &&
            ![restrained[@"djMixCandidate"] boolValue] && [restrained[@"fallbackReason"] containsString:@"energy"],
            "a clean native handoff across an energy jump keeps its genuine effect provenance");
        NSMutableArray *attack=[sampledValues(0,16,reverse?.9:.1) mutableCopy];
        attack[4]=@{@"time":@4,@"value":reverse?@.1:@.9};
        testMusicMaps=@{a:out,b:@{@"sourceEnd":@120,@"shortTermLoudness":in[@"shortTermLoudness"],
            @"drumActivity":attack}};
        NSDictionary *transient=SGAutoDJStreamingDJPlan(menu,a,b,200,120,100,5,19,NULL);
        check([transient[@"durationBars"] isEqual:@8] && !transient[@"energyDirection"],
            "one drum attack on a louder incoming master never displaces a sustained phrase");
        testMusicMaps=@{a:out,b:@{@"sourceEnd":@120,@"shortTermLoudness":in[@"shortTermLoudness"]}};
        NSDictionary *oneSignal=SGAutoDJStreamingDJPlan(menu,a,b,200,120,100,5,19,NULL);
        check([oneSignal[@"durationBars"] isEqual:@8] && !oneSignal[@"energyContrast"],
            "a change in mastering volume with no second energy observation keeps the longer phrase");
        testMusicMaps=@{a:out,b:@{@"sourceEnd":@120,@"drumActivity":in[@"drumActivity"],
            @"shortTermLoudness":out[@"shortTermLoudness"]}};
        NSDictionary *missing=SGAutoDJStreamingDJPlan(menu,a,b,200,120,100,5,19,NULL);
        check([missing[@"durationBars"] isEqual:@8] && !missing[@"energyContrast"],
            "out-of-window loudness samples cannot corroborate a percussive change");
        NSMutableDictionary *similar=[in mutableCopy];
        similar[@"drumActivity"]=[in[@"drumActivity"] arrayByAddingObjectsFromArray:sampledValues(24,40,reverse?.9:.1)];
        similar[@"shortTermLoudness"]=[in[@"shortTermLoudness"] arrayByAddingObjectsFromArray:sampledValues(24,40,reverse?-14:-24)];
        NSMutableDictionary *alt=[longCue mutableCopy]; alt[@4]=@24000;
        testMusicMaps=@{a:out,b:similar};
        NSDictionary *matched=SGAutoDJStreamingDJPlan(response(@[longPhrase,twoBars,
            transition(overlap(alt),@[computedPreset(preset(2,3),1)],.8)]),a,b,200,120,100,5,12,NULL);
        check([matched[@"durationBars"] isEqual:@8] && [matched[@"startBms"] isEqual:@24000],
            "a better-matched full phrase keeps the sustained blend across technique tiers");
        NSMutableDictionary *withVocal=[similar mutableCopy];
        withVocal[@"vocals"]=@[@{@"start":@9,@"end":@13,@"weight":@1}];
        testMusicMaps=@{a:out,b:withVocal};
        NSDictionary *preserveVocal=SGAutoDJStreamingDJPlan(response(@[longPhrase,twoBars,
            transition(overlap(alt),@[computedPreset(preset(2,3),1)],.8)]),a,b,200,120,100,5,12,NULL);
        check([preserveVocal[@"startBms"] isEqual:@0] && [preserveVocal[@"durationBars"] isEqual:@2],
            "an energy-matched late passage may not skip a confirmed opening vocal phrase");
        testMusicMaps=@{a:out,b:similar};
        alt=[shortCue mutableCopy]; alt[@3]=@176000;
        NSDictionary *premature=SGAutoDJStreamingDJPlan(response(@[longPhrase,
            transition(overlap(alt),@[computedPreset(preset(1,3),1)],.8)]),a,b,200,120,100,5,12,NULL);
        check([premature[@"durationBars"] isEqual:@8],"a shorter blend cannot earn preference by discarding sixteen seconds of the outro");
    }
    testMusicMaps=nil;
}
static void checkEchoAtVocalHandoff(NSString *a, NSString *b) {
    NSDictionary *cue=@{@3:@192000,@4:@0,@5:@4000,@8:@0,@9:@NO,@16:@92,@17:@125,@10:a,@11:b};
    NSData *menu=response(@[transition(overlap(cue),@[computedPreset(preset(2,1),1)],1)]);
    testMusicMaps=nil;
    NSDictionary *fallback=SGAutoDJStreamingAutoplayDJPlan(menu,a,b,200,120,100,5,1,NULL);
    check([fallback[@"localEchoSubstitutionRequested"] boolValue], "baseline clean incompatible autoplay pair may request the bounded outgoing echo");
    testMusicMaps=@{a:@{@"sourceEnd":@200,@"vocals":@[@{@"start":@194,@"end":@196,@"weight":@1}]},
        b:@{@"sourceEnd":@120,@"vocals":@[@{@"start":@4,@"end":@6,@"weight":@1}]}};
    NSDictionary *dry=SGAutoDJStreamingAutoplayDJPlan(menu,a,b,200,120,100,5,1,NULL);
    check(dry && !dry[@"localEchoSubstitutionRequested"] && [dry[@"recipeSHA256"] isEqual:fallback[@"recipeSHA256"]],
          "a sung tail handing off to a new vocal keeps the clean Spotify recipe dry");
    testMusicMaps=nil;
}
static void checkTempoBridge(NSString *a, NSString *b) {
    NSDictionary *geometry=@{@3:@192000,@4:@0,@5:@4000,@8:@0,@9:@NO,@16:@89.0118,@17:@94.154,@10:a,@11:b};
    NSData *presetBytes=computedPreset(preset(1,1),1);
    NSData *single=response(@[transition(overlap(geometry),@[presetBytes,presetBytes],1)]);
    testMusicMaps=nil;
    NSDictionary *unconfirmed=SGAutoDJStreamingDJPlan(single,a,b,200,120,100,5,31,NULL);
    check(unconfirmed && !unconfirmed[@"tempoBridge"],"two presets on one native nonbeat geometry cannot authorize tempo transport");
    // Captured Apple music-understanding bar times for the two decoded excerpts.
    // A's excerpt is offset to the end of the synthetic full-track fixture.
    NSDictionary *out=@{@"sourceEnd":@200,@"bpm":@89.0117569,
        @"barStarts":@[@186.6062585,@189.3198413,@192.0235374,@194.7038322,@197.3980726]};
    NSDictionary *in=@{@"sourceEnd":@120,@"bpm":@94.154007,
        @"barStarts":@[@.4383673,@2.9920635,@5.5423583,@8.0774376,@10.6322676]};
    testMusicMaps=@{a:out,b:in};
    NSDictionary *local=SGAutoDJStreamingDJPlan(single,a,b,200,120,100,5,31,NULL);
    check([local[@"tempoBridge"][@"tempoEvidence"] isEqual:@"local-bar-grids"] &&
        fabs([local[@"tempoBridge"][@"outgoingBPM"] doubleValue]-89)<.4 &&
        fabs([local[@"tempoBridge"][@"incomingBPM"] doubleValue]-94)<.4 &&
        [local[@"recipeSHA256"] isEqual:unconfirmed[@"recipeSHA256"]],
        "source-clock bars near both captured cues authorize a bounded tempo recovery independently of native recipe bytes");
    NSMutableDictionary *alt=[geometry mutableCopy]; alt[@3]=@191500; alt[@4]=@500;
    testMusicMaps=nil;
    NSDictionary *native=SGAutoDJStreamingDJPlan(response(@[transition(overlap(geometry),@[presetBytes],1),
        transition(overlap(alt),@[presetBytes],1)]),a,b,200,120,100,5,31,NULL);
    check([native[@"tempoBridge"][@"tempoEvidence"] isEqual:@"native-cues"],"consistent tempos across distinct native streaming cues can qualify without a local file");
    alt[@17]=@128;
    NSDictionary *uncertain=SGAutoDJStreamingDJPlan(response(@[transition(overlap(geometry),@[presetBytes],1),
        transition(overlap(alt),@[presetBytes],1)]),a,b,200,120,100,5,31,NULL);
    check(uncertain && !uncertain[@"tempoBridge"],"conflicting native tempo estimates decline the bridge");
    alt=[geometry mutableCopy]; alt[@17]=@(94.154*2);
    testMusicMaps=@{a:out,b:in};
    NSDictionary *doubled=SGAutoDJStreamingDJPlan(response(@[transition(overlap(alt),@[presetBytes],1)]),a,b,200,120,100,5,31,NULL);
    check(fabs([doubled[@"tempoBridge"][@"incomingBPM"] doubleValue]-94)<.4,"half/double native tempo labels retain the measured source pulse");
    alt[@17]=@128;
    NSDictionary *wrong=SGAutoDJStreamingDJPlan(response(@[transition(overlap(alt),@[presetBytes],1)]),a,b,200,120,100,5,31,NULL);
    check(wrong && !wrong[@"tempoBridge"],"native BPM contradicting the local cue declines tempo transport");
    testMusicMaps=nil;
    NSMutableDictionary *falling=[geometry mutableCopy]; falling[@16]=@94.154; falling[@17]=@89.0118;
    NSMutableDictionary *alternate=[falling mutableCopy]; alternate[@3]=@191500;
    NSDictionary *reverse=SGAutoDJStreamingDJPlan(response(@[transition(overlap(falling),@[presetBytes],1),
        transition(overlap(alternate),@[presetBytes],1)]),a,b,200,120,100,5,31,NULL);
    check(reverse && !reverse[@"tempoBridge"],"a falling confirmed source tempo retains the native handoff without a rising DSP ramp");
    NSMutableDictionary *wrongPair=[geometry mutableCopy]; wrongPair[@3]=@191500; wrongPair[@11]=@"foreign";
    NSDictionary *foreign=SGAutoDJStreamingDJPlan(response(@[transition(overlap(geometry),@[presetBytes],1),
        transition(overlap(wrongPair),@[presetBytes],1)]),a,b,200,120,100,5,31,NULL);
    check(foreign && !foreign[@"tempoBridge"],"a foreign pair cannot corroborate the selected tempo");
}
static NSArray *automationPoints(NSData *curve) {
    NSMutableArray *points = [NSMutableArray array];
    for (NSArray *field in fields(curve)) {
        if ([field[1] intValue] == 1) {
            uint64_t bits;
            [field[2] getBytes:&bits length:sizeof(bits)];
            bits = CFSwapInt64LittleToHost(bits);
            double value;
            memcpy(&value, &bits, sizeof(value));
            [points addObject:@[field[0], @(value)]];
        } else if ([field[0] intValue] == 1 && [field[1] intValue] == 2) {
            [points addObject:automationPoints(field[2])];
        }
    }
    return points;
}
static double replayFloat(NSData *bytes) {
    uint32_t bits=0;memcpy(&bits,bytes.bytes,sizeof(bits));float value;memcpy(&value,&bits,sizeof(value));return value;
}
// Only the two playback rates may change. Check the actual wire fields,
 // including unknowns, and require identical source spans in either direction.
static BOOL anchoredCue(NSData *actual, NSData *source) {
    NSArray *a=fields(actual), *b=fields(source);
    if (!a.count || a.count!=b.count) return NO;
    double oldA=1,oldB=1,newA=1,newB=1;
    for (NSUInteger i=0;i<a.count;i++) {
        NSArray *x=a[i],*y=b[i];
        if (![x[0] isEqual:y[0]] || ![x[1] isEqual:y[1]]) return NO;
        int n=[x[0] intValue];
        if (n==6) { oldA=replayFloat(y[2]); newA=replayFloat(x[2]); }
        else if (n==7) { oldB=replayFloat(y[2]); newB=replayFloat(x[2]); }
        else if (![x isEqual:y]) return NO;
    }
    return newB==1 && fabs(newA-oldA/oldB)<1e-6;
}

static NSData *realDENativeTransition(NSData *nativeResponse,NSInteger mutation) {
    for(NSArray *top in fields(nativeResponse)){
        if([top[0]unsignedIntValue]!=1||[top[1]unsignedIntValue]!=2)continue;
        for(NSArray *row in fields(top[2])){
            if([row[0]unsignedIntValue]!=1||[row[1]unsignedIntValue]!=2)continue;
            NSArray *transitionFields=fields(row[2]);NSMutableDictionary *values=[NSMutableDictionary dictionary];
            NSArray *overlapFields=nil;NSMutableArray *presets=[NSMutableArray array];double transitionScore=0;
            for(NSArray *tf in transitionFields){
                if([tf[0]unsignedIntValue]==1&&[tf[1]unsignedIntValue]==2){
                    overlapFields=fields(tf[2]);
                    for(NSArray *of in overlapFields){
                        unsigned number=[of[0]unsignedIntValue],wire=[of[1]unsignedIntValue];id value=of[2];
                        if(wire==5&&(number==6||number==7||number==16||number==17))value=@(replayFloat(value));
                        else if(wire==1&&value!=nil){uint64_t bits=0;memcpy(&bits,[value bytes],sizeof(bits));double d;memcpy(&d,&bits,sizeof(d));value=@(d);}
                        else if(wire==2&&number>=10&&number<=15)value=[[NSString alloc]initWithData:value encoding:NSUTF8StringEncoding];
                        values[@(number)]=value;
                    }
                }else if([tf[0]unsignedIntValue]==2&&[tf[1]unsignedIntValue]==5)transitionScore=replayFloat(tf[2]);
                else if([tf[0]unsignedIntValue]==3&&[tf[1]unsignedIntValue]==2){
                    NSData *presetBytes=nil;double presetScore=0;
                    for(NSArray *pf in fields(tf[2])){
                        if([pf[0]unsignedIntValue]==1&&[pf[1]unsignedIntValue]==2)presetBytes=pf[2];
                        else if([pf[0]unsignedIntValue]==2&&[pf[1]unsignedIntValue]==5)presetScore=replayFloat(pf[2]);
                    }
                    if(presetBytes)[presets addObject:computedPreset(presetBytes,presetScore)];
                }
            }
            if(!overlapFields)continue;
                if([values[@3]unsignedIntValue]!=197720||[values[@4]unsignedIntValue]!=10420||
                   [values[@5]unsignedIntValue]!=19600||[values[@8]unsignedIntValue]!=8||
                   [values[@9]unsignedIntValue]!=1)continue;
                if(mutation==1)values[@5]=@([values[@5]unsignedIntValue]-120);
                else if(mutation==2){values[@5]=@19700;values[@7]=@1.0449;values[@16]=@97.96;}
                else if(mutation==3){values[@7]=@1.043827;values[@16]=@97.37755;}
                return response(@[transition(overlap(values),presets,transitionScore)]);
        }
    }
    return nil;
}
static void checkLongOverlap(void) {
    NSUserDefaults *prefs=NSUserDefaults.standardUserDefaults;
    NSString *key=@"spotifyglass.automix.longOverlap";
    [prefs setVolatileDomain:@{key:@YES} forName:NSArgumentDomain];
    NSString *a=@"a",*b=@"b";
    NSData *longCue=overlap(@{@3:@180000,@5:@16000,@8:@8,@16:@120,@17:@120,@10:a,@11:b});
    NSData *shortCue=overlap(@{@3:@192000,@5:@4000,@8:@2,@16:@120,@17:@120,@10:a,@11:b});
    NSData *menu=response(@[transition(longCue,@[computedPreset(preset(2,3),1)],1),
        transition(shortCue,@[computedPreset(preset(1,3),1)],.8)]);
    NSDictionary *plan=SGAutoDJStreamingCurrentDJPlanForQueue(menu,a,b,200,120,200,100,5,19,NO,YES,NULL,NULL);
    check([plan[@"durationMs"] isEqual:@16000],"long overlap keeps the 16-second phrase after a manual queue edit");
    NSData *compact=overlap(@{@3:@72493,@4:@0,@5:@5000,@8:@0,@9:@NO,@6:@1,@7:@1,@16:@105,@17:@140});
    NSData *compactMenu=response(@[transition(compact,@[computedPreset(preset(1,1),1)],1)]);
    NSDictionary *compactPlan=SGAutoDJStreamingDJPlan(compactMenu,a,b,81.003,85,5,5,19,NULL);
    check([compactPlan[@"startAms"] isEqual:@72493] && [compactPlan[@"durationMs"] isEqual:@5000] &&
        [compactPlan[@"startBms"] isEqual:@0],"81-second song without timed vocals keeps the five-second fade and original intro");
    NSData *nonbeat=overlap(@{@3:@150000,@4:@1000,@5:@4000,@6:@1,@7:@1,@8:@0,@9:@NO,@16:@120,@17:@120});
    menu=response(@[transition(nonbeat,@[computedPreset(preset(1,1),1)],1)]);
    plan=SGAutoDJStreamingDJPlan(menu,a,b,200,120,100,5,19,NULL);
    check([plan[@"durationMs"] isEqual:@20000] && [plan[@"startAms"] isEqual:@134000] &&
        [plan[@"startBms"] isEqual:@9000] && [plan[@"speedA"] doubleValue]==1 && [plan[@"speedB"] doubleValue]==1,
        "unity-rate long overlap moves only outgoing start earlier and retains its native endpoint");
    NSArray *wire=recipeFieldsFor(plan);
    unsigned checked=0;
    for (NSArray *f in fields(wire[1][2])) {
        NSInteger n=[f[0] integerValue]; if(n!=6 && n!=7)continue;
        NSArray *segment=fields(f[2])[0];
        NSMutableArray *levels=[NSMutableArray array];
        for(NSArray *point in fields(segment[2])) {
            if([point[0] intValue]!=1)continue;
            for(NSArray *coord in fields(point[2])) if([coord[0] intValue]==2) {
                double value=0;[coord[2] getBytes:&value length:sizeof(value)];
                [levels addObject:@(value)];
            }
        }
        check(levels.count==5 && [levels[1] doubleValue]>=.38 && [levels[2] doubleValue]==.5 &&
            [levels[3] doubleValue]>=.38,"both channels stay present through the central 70 percent of their volume envelopes");
        ++checked;
    }
    check(checked==2,"exactly one explicit volume envelope per deck");
    plan=SGAutoDJStreamingDJPlan(menu,a,b,200,5,100,5,19,NULL);
    check([plan[@"durationMs"] isEqual:@4000],"short incoming source is not overrun");
    plan=SGAutoDJStreamingDJPlan(menu,a,b,200,120,147,5,19,NULL);
    check([plan[@"durationMs"] isEqual:@4000],"late request cannot move the cue behind the live playhead");
    for (int reverse=0; reverse<2; reverse++) {
        double aBPM=reverse?126.:120., bBPM=reverse?120.:126.;
        int span=(int)llround(32000.*60./aBPM);
        NSData *native=overlap(@{@3:@142000,@4:@1000,@5:@(span),@8:@8,
            @6:@1,@7:@1,@16:@(aBPM),@17:@(bBPM),@10:a,@11:b});
        NSData *choices=response(@[transition(nonbeat,@[computedPreset(preset(1,1),1)],1),
            transition(native,@[computedPreset(preset(2,3),1)],.8)]);
        NSDictionary *mix=SGAutoDJStreamingDJPlan(choices,a,b,200,120,100,5,19,NULL);
        double rateA=[mix[@"speedA"] doubleValue],rateB=[mix[@"speedB"] doubleValue];
        check([mix[@"isBeatmatched"] boolValue] && [mix[@"durationBars"] intValue]==8 &&
              fabs(aBPM*rateA-bBPM*rateB)<.001 && rateB==1. &&
              (reverse ? rateA<1. : rateA>1.),
              "only the outgoing deck changes speed in either direction");
        unsigned speeds=0;
        for (NSArray *f in fields(recipeFieldsFor(mix)[0][2])) {
            int n=[f[0] intValue];
            if(n==6 || n==7) {
                check(fabs(replayFloat(f[2])-(n==6?rateA:rateB))<.000001,
                      "native preset carries the planned rate on the correct deck");
                ++speeds;
            }
        }
        check(speeds==2,"both encoded deck rates are present exactly once");
    }
    NSMutableArray *markersA=[NSMutableArray array],*markersB=[NSMutableArray array];
    for (int j=0;j<100;j++) {
        [markersA addObject:@(2.*j)]; [markersB addObject:@(1.+j*240./126.)];
    }
    testMusicMaps=@{a:@{@"bpm":@120,@"barStarts":markersA,@"sourceEnd":@200},
                    b:@{@"bpm":@126,@"barStarts":markersB,@"sourceEnd":@120}};
    plan=SGAutoDJStreamingDJPlan(menu,a,b,200,120,100,5,19,NULL);
    check([plan[@"isBeatmatched"] boolValue] && [plan[@"durationBars"] intValue]==8 &&
          fabs(120.*[plan[@"speedA"] doubleValue]-126.*[plan[@"speedB"] doubleValue])<.001,
          "two measured cue grids can convert a plain fade into an eight-bar tempo match");
    for (NSNumber *tempo in @[@60,@240]) {
        NSMutableArray *grid=[NSMutableArray array];
        for (int j=0;j<100;j++) [grid addObject:@(1+j*240./tempo.doubleValue+(j==3?.06:0))];
        testMusicMaps=@{a:@{@"bpm":@120,@"barStarts":markersA,@"sourceEnd":@200},
                        b:@{@"bpm":tempo,@"barStarts":grid,@"sourceEnd":@120}};
        NSDictionary *octave=SGAutoDJStreamingDJPlan(menu,a,b,200,120,100,5,19,NULL);
        check([octave[@"isBeatmatched"] boolValue] && [octave[@"durationBars"] intValue]==8,
            "aligned half/double time permits one interior 60ms bar deviation");
    }
    testMusicMaps=nil;
    NSData *unknown=overlap(@{@3:@150000,@4:@1000,@5:@4000,@6:@1,@7:@1,@8:@0,@9:@NO,@16:NSNull.null,@17:NSNull.null});
    NSData *unknownMenu=response(@[transition(unknown,@[computedPreset(preset(1,1),1)],1)]);
    plan=SGAutoDJStreamingDJPlan(unknownMenu,a,b,200,120,100,5,19,NULL);
    check(![plan[@"isBeatmatched"] boolValue] && [plan[@"durationMs"] isEqual:@20000],
        "unknown grids allow a long layered fade");
    testMusicMaps=nil;
    NSString *vocalTrack=@"spotify:track:0000000000000000000001";
    NSData *late=overlap(@{@3:@192000,@4:@0,@5:@4000,@8:@0,@9:@NO,@6:@1,@7:@1,@10:vocalTrack,@11:b});
    NSData *lateMenu=response(@[transition(late,@[computedPreset(preset(1,1),1)],1)]);
    NSDictionary *early=SGAutoDJStreamingDJPlan(lateMenu,vocalTrack,b,200,120,90,5,19,NULL);
    check([early[@"startAms"] isEqual:@144000] && [early[@"durationMs"] isEqual:@20000],
          "a late native fade starts at 144 seconds on a 200-second song");
    testLyrics=@{[vocalTrack substringFromIndex:14]:@[@{@"start":@188,@"end":@194,@"weight":@1}]};
    NSDictionary *singing=SGAutoDJStreamingDJPlan(lateMenu,vocalTrack,b,200,120,90,5,19,NULL);
    check([singing[@"startAms"] isEqual:@192000],"a known sung outro keeps the native cue");
    testLyrics=nil;
    NSString *incoming=@"spotify:track:0000000000000000000002";
    testLyrics=@{[incoming substringFromIndex:14]:@[@{@"start":@30,@"end":@34,@"weight":@1}]};
    NSData *entryMenu=response(@[transition(overlap(@{@3:@192000,@4:@0,@5:@4000,@8:@0,@9:@NO,@6:@1,@7:@1,@10:a,@11:incoming}),@[computedPreset(preset(1,1),1)],1)]);
    NSDictionary *vocalEntry=SGAutoDJStreamingDJPlan(entryMenu,a,incoming,200,120,90,5,19,NULL);
    check([vocalEntry[@"startBms"] isEqual:@26000] && [vocalEntry[@"durationMs"] isEqual:@20000],
          "the next vocal enters four seconds into the sustained blend");
    testLyrics=nil;
    [prefs setVolatileDomain:@{key:@NO} forName:NSArgumentDomain];
}
// Check the serialized gain and EQ segments independently of the planner's
// timestamps. Each band may change hands once with no discontinuity.
static void checkClubCurves(NSDictionary *plan) {
    NSDictionary *dj=plan[@"dj"];
    double span=[plan[@"renderDurationSeconds"] doubleValue], release=[dj[@"clubRelease"] doubleValue];
    double bass=[dj[@"clubBass"] doubleValue], pickup=[dj[@"clubPickup"] doubleValue];
    unsigned curves=0;
    for (NSArray *channel in fields(recipeFieldsFor(plan)[1][2])) {
        int key=[channel[0] intValue];
        if (key<6 || key>9) continue;
        BOOL outgoing=key==6 || key==8;
        NSArray *bands=key<=7 ? @[@[@0,@2,channel[2]]] : fields(channel[2]);
        for (NSArray *band in bands) {
            int k=[band[0] intValue];
            double t=0., last=-1.;
            unsigned ramps=0;
            NSArray *parts=fields(band[2]);
            if (parts.count!=(k==0 ? 7u : k==1 ? 4u : 3u)) {
                check(NO,"each deck has segmented gain, bass, lead and treble");
                continue;
            }
            for (NSArray *part in parts) {
                NSArray *p=automationPoints(part[2]);
                double x=[p[2][1] doubleValue], y=[p[3][1] doubleValue];
                double from=[p[0][1][1] doubleValue], to=[p[1][1][1] doubleValue];
                check(x==t && y>x && y<=1. && (last<0. || from==last) &&
                      from>=0. && from<=1. && to>=0. && to<=1. && (outgoing ? from>=to : from<=to),
                      "club curves are bounded, monotone and continuous through every seam");
                if (from!=to) ++ramps;
                if (!k && !x) check(from==(outgoing ? 1. : 0.),"gain starts on A alone");
                if (!k && fabs(y*span-release)<.001)
                    check(outgoing ? to>.82 : to>.37,"the complete last word remains above an audible incoming bed");
                if (k==1 && from!=to)
                    check(x*span>release && y*span<pickup && y*span-x*span<.18 &&
                        (fabs(x*span-bass)<.001 || fabs(y*span-bass)<.001),
                        "both kick ramps share one pivot strictly between the two lyrics");
                if (k>=2 && from!=to)
                    check(outgoing ? from==.5 && fabs(x*span-release)<.001 && y*span<bass && to<.20 :
                        to==.5 && fabs(x*span-bass)<.001 && y*span<=pickup-.04,
                        "only A owns the lead through its release, B is open before the first syllable");
                t=y; last=to;
            }
            check(t==1. && ramps==(k ? (k==1 ? 2u : 1u) : 7u) &&
                  (k ? (outgoing ? last<.20 : last==.5) : last==(outgoing ? 0. : 1.)),
                  "the old lead and bass cannot return under the new verse");
            ++curves;
        }
    }
    check(curves==8,"both native gain curves and all six EQ bands are present");
}

static void checkClubTempoSource(void) {
    NSString *a=@"spotify:track:aaaaaaaaaaaaaaaaaaaaaa", *b=@"spotify:track:bbbbbbbbbbbbbbbbbbbbbb";
    NSDictionary *raw=@{@10:a,@11:b,@16:@100,@17:@190,@19:@1.,@7:@(200./190.)};
    NSData *(^row)(NSDictionary *)=^NSData *(NSDictionary *extra) {
        NSMutableDictionary *entry=[raw mutableCopy]; [entry addEntriesFromDictionary:extra];
        return transition(overlap(entry),@[computedPreset(preset(2,1),1)],1);
    };
    NSData *measured=response(@[row(@{})]);
    NSDictionary *source=SGAutoDJClubSourceProfile(measured,a,b,200);
    NSDictionary *successor=SGAutoDJClubSuccessorProfile(measured,a,b,150);
    check([source[@"bpm"] doubleValue]==100. && [successor[@"bpm"] doubleValue]==190. &&
          [source[@"uri"] isEqual:a] && [successor[@"uri"] isEqual:b],
          "an independently verified double-time grid never replaces the original track tempo");
    check(!SGAutoDJClubSuccessorProfile(measured,b,a,150) &&
          !SGAutoDJClubSourceProfile(measured,a,a,200) &&
          !SGAutoDJClubSourceProfile(measured,a,b,70),"the grid belongs to this exact pair and source clock");
    for (NSDictionary *change in @[@{@19:NSNull.null},@{@7:@1.01},@{@19:@1.005},@{@6:@1.03},
        @{@18:@.97},@{@9:@NO},@{@8:@1},@{@16:NSNull.null},@{@17:NSNull.null},@{@4:@170000}])
        check(!SGAutoDJClubSuccessorProfile(response(@[row(change)]),a,b,150),
              "an ambiguous or shifted grid cannot reorder a future track");
    check(!SGAutoDJClubSuccessorProfile(response(@[row(@{}),row(@{@7:@1.,@17:@186})]),a,b,150),
          "a contradictory second tempo invalidates the candidate");
    check([SGAutoDJClubSuccessorProfile(response(@[row(@{@7:@1.,@19:NSNull.null})]),a,b,150)[@"bpm"] doubleValue]==190.,
          "native speed still works when a transition contains no item-rate field");
    NSString *keyA=[a substringFromIndex:14];
    NSDictionary *line1=@{@"start":@181.,@"end":@184.,@"density":@.6,@"weight":@.5};
    NSDictionary *line2=@{@"start":@186.,@"end":@189.,@"density":@.8,@"weight":@.5};
    testLyrics=@{keyA:@[line1,line2]};
    source=SGAutoDJClubSourceProfile(measured,a,b,200);
    check(fabs([source[@"deliveryOut"] doubleValue]-.7)<.0001 && !source[@"deliveryIn"] &&
          !source[@"rhythmOut"],"cached delivery works without a local recording and describes only its own side");
    testLyrics=@{keyA:@[line1]};
    NSArray *bass=@[@{@"time":@186,@"value":@.8},@{@"time":@190,@"value":@.02},@{@"time":@194,@"value":@.7}];
    testMusicMaps=@{a:@{@"sourceEnd":@200,@"bassActivity":bass,@"drumActivity":sampledValues(186,194,.9)}};
    source=SGAutoDJClubSourceProfile(measured,a,b,200);
    check(!source[@"deliveryOut"] && !source[@"rhythmIn"] && fabs([source[@"rhythmOut"] doubleValue]-.82)<.0001,
          "a single tag and a passing bass dropout cannot characterize the whole track");
    testMusicMaps=@{a:@{@"sourceEnd":@200,@"bassActivity":bass,@"drumActivity":sampledValues(186,191,.9)}};
    check(!SGAutoDJClubSourceProfile(measured,a,b,200)[@"rhythmOut"],
          "missing activity near the last cue does not imply a quiet outro");
    testLyrics=nil; testMusicMaps=nil;
}

static void checkClubBass(NSDictionary *plan, BOOL support) {
    NSDictionary *d=plan[@"dj"];
    double center=[d[@"clubBass"] doubleValue], width=[d[@"clubBassWindow"] doubleValue];
    double duration=[plan[@"renderDurationSeconds"] doubleValue];
    check([d[@"clubBassSwap"] boolValue] && [d[@"clubBassSupport"] boolValue]==support &&
          width>.20 && width<=.54 && center>0 && fabs(center-[d[@"verseExchange"] doubleValue])<.001,
          "the measured verse seam drives the single bass exchange");
    unsigned decks=0;
    for (NSArray *ch in fields(recipeFieldsFor(plan)[1][2])) {
        int band=[ch[0] intValue];
        if (band!=8 && band!=9) continue;
        BOOL outgoing=band==8;
        for (NSArray *part in fields(ch[2])) if ([part[0] intValue]==1) {
            NSArray *segments=fields(part[2]);
            check(segments.count==4,"bass ownership has four explicit intervals");
            if (segments.count!=4) continue;
            double lastTime=0.,lastValue=-1.;
            for (int i=0;i<4;i++) {
                NSArray *p=automationPoints(segments[i][2]);
                if (p.count!=4) { check(NO,"two local endpoints and two interval times"); break; }
                double t0=[p[2][1] doubleValue], t1=[p[3][1] doubleValue];
                double x=[p[0][1][1] doubleValue], y=[p[1][1][1] doubleValue];
                check(t0==lastTime && t1>t0 && t1<=1 && (i==0 || x==lastValue) &&
                      x>=0. && x<=.5 && y>=0. && y<=.5 && (outgoing ? y<=x : y>=x),
                      "no gap, jump or second bass entry in the serialized EQ");
                if (i==0) check(fabs(t1*duration-center+.5*width)<.001,"both decks start the exchange together");
                if (i==1) check(fabs(t1*duration-center)<.001,"both decks cross at the word boundary");
                if (i==2) check(outgoing && support ? t1*duration-center>.55 && t1*duration-center<=1.401 :
                                fabs(t1*duration-center-.5*width)<.001,
                                "a soft intro can extend only the outgoing support");
                lastTime=t1; lastValue=y;
            }
            check(lastTime==1. && (outgoing ? lastValue<.3 : lastValue==.5),"the new deck finishes at neutral");
            decks++;
        }
    }
    check(decks==2,"both bass curves were serialized");
}

static void checkClubTiming(void) {
    NSString *a=@"spotify:track:aaaaaaaaaaaaaaaaaaaaaa", *b=@"spotify:track:bbbbbbbbbbbbbbbbbbbbbb";
    NSString *keyA=[a substringFromIndex:14], *keyB=[b substringFromIndex:14];
    NSData *(^menu)(double,double)=^NSData *(double one,double two) {
        NSData *cue=overlap(@{@3:@180000,@4:@0,@5:@3000,@8:@0,@9:@NO,
            @10:a,@11:b,@16:@(one),@17:@(two)});
        return response(@[transition(cue,@[computedPreset(preset(2,1),1)],1)]);
    };
    NSArray *out=@[@{@"start":@169.04,@"end":@174.69,@"weight":@.5,@"density":@.07},
        @{@"start":@174.69,@"end":@177.59,@"weight":@.5,@"density":@.14},
        @{@"start":@177.59,@"end":@179.15,@"weight":@.5,@"density":@.26}];
    NSArray *in=@[@{@"start":@8.9,@"end":@12.65,@"weight":@.5,@"density":@.32},
        @{@"start":@12.65,@"end":@15.22,@"weight":@.5,@"density":@.31}];
    NSData *choices=menu(100.,190.);
    testLyrics=@{keyA:out,keyB:in};
    SGDJChooseOccurrence(@"Automatic",a,@"one",@"A");
    NSDictionary *plan=SGAutoDJPerformancePlan(choices,a,b,187.2,228.4,187.2,5.,YES);
    NSDictionary *detail=plan[@"dj"];
    check([detail[@"clubBridge"] boolValue] && !detail[@"clubContinuousVocals"] &&
          fabs([detail[@"clubRelease"] doubleValue]-8.45)<.001 &&
          fabs([detail[@"clubPickup"] doubleValue]-8.9)<.001 &&
          fabs([detail[@"clubBass"] doubleValue]-8.675)<.001 &&
          [plan[@"startAms"] intValue]==170700 && [plan[@"durationMs"] intValue]==16498 &&
          [plan[@"startBms"] intValue]==0 && [plan[@"speedA"] doubleValue]==1. &&
          [plan[@"speedB"] doubleValue]==1. && ![plan[@"isBeatmatched"] boolValue],
          "folded 100 to 190 BPM keeps the exact A exit and B intro while separating both vocal phrases");
    if (detail[@"clubBridge"]) checkClubCurves(plan);
    for (NSString *style in SGDJStyles()) {
        if ([style isEqual:@"Automatic"]) continue;
        SGDJChooseOccurrence(style,a,@"one",@"A");
        NSDictionary *manual=SGAutoDJPerformancePlan(choices,a,b,187.2,228.4,187.2,5.,YES);
        check(manual && !manual[@"dj"][@"clubBridge"] && !manual[@"dj"][@"clubContinuousVocals"],
              "a manual style keeps its own arrangement on the same two recordings");
    }
    SGDJChooseOccurrence(@"Automatic",a,@"one",@"A");
    for (NSData *matching in @[menu(100.,100.),menu(100.,200.),menu(100.,198.)]) {
        NSDictionary *v=SGAutoDJPerformancePlan(matching,a,b,187.2,228.4,187.2,5.,YES);
        check(v && !v[@"dj"][@"clubBridge"] && !v[@"dj"][@"clubContinuousVocals"],
            "matching and near-matching half-time tempos retain the ordinary blend");
    }
    NSMutableDictionary *weak=[in[0] mutableCopy]; weak[@"weight"]=@.1;
    for (NSArray *wrong in @[@[out,@[]],@[@[],in],@[out,@[in[0]]],@[out,@[weak,in[1]]],
        @[out,[in arrayByAddingObject:in[0]]],@[[out arrayByAddingObject:out.lastObject],in]]) {
        testLyrics=@{keyA:wrong[0],keyB:wrong[1]};
        NSDictionary *v=SGAutoDJPerformancePlan(choices,a,b,187.2,228.4,187.2,5.,YES);
        check(v && !v[@"dj"][@"clubBridge"] && !v[@"dj"][@"clubContinuousVocals"],
            "missing, weak, reversed or duplicated phrases never establish a club exchange");
    }
    // The same source can arrive on a shifted presentation clock after a
    // previous prepared intro. Here the following A row has no pause at all.
    NSArray *continuous=@[@{@"start":@189.05,@"end":@194.30,@"weight":@.5,@"density":@.19},
        @{@"start":@194.30,@"end":@199.63,@"weight":@.5,@"density":@.19},
        @{@"start":@199.63,@"end":@205.74,@"weight":@.5,@"density":@.13},
        @{@"start":@205.74,@"end":@210.86,@"weight":@.5,@"density":@.08},
        @{@"start":@210.86,@"end":@212.49,@"weight":@.5,@"density":@.25}];
    NSArray *answer=@[@{@"start":@14.755,@"end":@17.915,@"weight":@1,@"density":@.51},
        @{@"start":@17.936,@"end":@19.375,@"weight":@1,@"density":@.83},
        @{@"start":@20.535,@"end":@23.346,@"weight":@1,@"density":@.57},
        @{@"start":@23.456,@"end":@25.715,@"weight":@1,@"density":@.53},
        @{@"start":@25.835,@"end":@28.006,@"weight":@1,@"density":@.83},
        @{@"start":@28.995,@"end":@30.445,@"weight":@1,@"density":@.83},
        @{@"start":@30.715,@"end":@33.537,@"weight":@1,@"density":@.78}];
    testLyrics=@{keyA:continuous,keyB:answer};
    NSDictionary *joined=SGAutoDJPerformancePlanForPlayback(menu(190.,174.),a,b,228.4,217.952,
        214.746,22.68,YES,@11033,7.592,YES);
    NSDictionary *d=joined[@"dj"];
    check([d[@"clubContinuousVocals"] boolValue] && !d[@"clubBridge"] &&
        fabs([joined[@"startAms"] doubleValue]*.001+[d[@"clubRelease"] doubleValue]-7.592-199.63)<.001 &&
        fabs([d[@"clubPickup"] doubleValue]-14.755)<.001 && [joined[@"startBms"] intValue]==0,
        "a contiguous projected boundary keeps the complete outgoing phrase and never claims a gap");
    if (d[@"clubContinuousVocals"]) checkClubCurves(joined);
    // A new A verse resumes a little after the handoff. Leave its native
    // clock and exit intact, with the old lead closed for the whole return.
    NSArray *verse=@[@{@"start":@182.656,@"end":@184.876,@"weight":@1,@"density":@.54},
        @{@"start":@185.216,@"end":@188.037,@"weight":@1,@"density":@.78},
        @{@"start":@189.716,@"end":@190.956,@"weight":@1,@"density":@.97},
        @{@"start":@191.395,@"end":@195.136,@"weight":@1,@"density":@.43},
        @{@"start":@195.156,@"end":@198.962,@"weight":@1,@"density":@1},
        @{@"start":@200.016,@"end":@202.036,@"weight":@1,@"density":@.99}];
    NSArray *early=@[@{@"start":@5.08,@"end":@7.282,@"weight":@.5,@"density":@.54},
        @{@"start":@8.75,@"end":@10.675,@"weight":@.5,@"density":@.52},
        @{@"start":@11.69,@"end":@13.315,@"weight":@.5,@"density":@.62},
        @{@"start":@14.39,@"end":@16.24,@"weight":@.5,@"density":@.43},
        @{@"start":@17.43,@"end":@18.905,@"weight":@.5,@"density":@.54}];
    testLyrics=@{keyA:verse,keyB:early};
    NSDictionary *returning=SGAutoDJPerformancePlanForPlayback(menu(174.,130.),a,b,217.952,177.052,
        212.442,22.69,YES,nil,11.033,YES);
    NSDictionary *bridge=returning[@"dj"];
    double origin=[returning[@"startAms"] doubleValue]*.001-11.033;
    check([bridge[@"clubBridge"] boolValue] && !bridge[@"clubContinuousVocals"] &&
        fabs(origin+[bridge[@"clubRelease"] doubleValue]-188.037)<.001 &&
        fabs([bridge[@"clubPickup"] doubleValue]-5.08)<.001 && origin+5.08<189.716 &&
        [returning[@"startAms"] intValue]+[returning[@"durationMs"] intValue]==210000,
        "a later A return stays beyond the incoming pickup and the original exit is still exact");
    if (bridge[@"clubBridge"]) checkClubCurves(returning);
    testLyrics=nil;
    SGDJChooseOccurrence(nil,nil,nil,nil);
}

// Exercise the production menu path against a repeatable spread of tempos,
// playback bounds, timed phrases, and user choices. No player, HTTP or timers.
static void checkPerformanceWindows(void) {
    NSString *a=@"spotify:track:aaaaaaaaaaaaaaaaaaaaaa", *b=@"spotify:track:bbbbbbbbbbbbbbbbbbbbbb";
    NSString *keyA=[a substringFromIndex:14], *keyB=[b substringFromIndex:14];
    NSData *shortCue=overlap(@{@3:@197000,@4:@0,@5:@3000,@8:@0,@9:@NO,
        @10:a,@11:b,@16:@130,@17:@80});
    NSData *menu=response(@[transition(shortCue,@[computedPreset(preset(2,1),.8)],1)]);
    {
        for (NSString *style in @[@"Echo Out",@"Reverb Out"]) {
            BOOL echo=[style isEqual:@"Echo Out"];
            double limit=echo ? 193.056 : 184.91;
            NSData *cue=overlap(@{@3:@180000,@4:@0,@5:@3000,@8:@0,@9:@NO,
                                  @10:a,@11:b,@16:@100,@17:echo?@92:@140});
            NSData *choices=response(@[transition(cue,@[computedPreset(preset(2,1),1)],1)]);
            NSArray *out=echo ? @[@{@"start":@169.364,@"end":@172.894,@"weight":@.5,@"density":@.23},
                @{@"start":@173.521,@"end":@178.42,@"weight":@.5,@"density":@.12},
                @{@"start":@178.885,@"end":@181.114,@"weight":@.5,@"density":@.45},
                @{@"start":@181.369,@"end":@183.366,@"weight":@.5,@"density":@.3},
                @{@"start":@183.761,@"end":@185.781,@"weight":@.5,@"density":@.4},
                @{@"start":@185.943,@"end":@188.265,@"weight":@.5,@"density":@.26},
                @{@"start":@188.451,@"end":@190.773,@"weight":@.5,@"density":@.52},
                @{@"start":@191.145,@"end":@193.049,@"weight":@.5,@"density":@.42}]
                : @[@{@"start":@169.04,@"end":@174.69,@"weight":@.5},
                    @{@"start":@174.69,@"end":@177.59,@"weight":@.5},
                    @{@"start":@177.59,@"end":@179.15,@"weight":@.5}];
            NSArray *in=echo ? @[@{@"start":@7.08,@"end":@8.73,@"weight":@.5,@"density":@.48},
                @{@"start":@8.73,@"end":@11.49,@"weight":@.5,@"density":@.29},
                @{@"start":@11.49,@"end":@13.95,@"weight":@.5,@"density":@.49},
                @{@"start":@13.95,@"end":@15.9,@"weight":@.5,@"density":@.41},
                @{@"start":@15.9,@"end":@16.84,@"weight":@.5,@"density":@1}]
                : @[@{@"start":@14.45,@"end":@17.13,@"weight":@.5},
                    @{@"start":@17.13,@"end":@20.9,@"weight":@.5}];
            testLyrics=@{keyA:out,keyB:in};
            NSDictionary *(^planFor)(NSString *)=^NSDictionary *(NSString *name) {
                SGDJChooseOccurrence(name,a,@"one",@"A");
                return SGAutoDJPerformancePlanForPreparedEntry(choices,a,b,echo?207.586:187.2,
                    echo?205.6:247.6,limit,5,YES,echo?@19072:@0);
            };
            NSDictionary *baseline=planFor(@"Automatic"), *selected=planFor(style);
            double span=[selected[@"renderDurationSeconds"] doubleValue];
            double end=[selected[@"dj"][@"tailRelease"] doubleValue];
            double stop=end+(echo ? .075 : 0.);
            check([baseline[@"dj"][@"tailCandidate"] isEqual:style] && ![baseline[@"dj"][@"tailApplied"] boolValue] &&
                [selected[@"dj"][@"tailApplied"] boolValue] && fabs(end-(echo ? 8.746 : 12.682))<.003 &&
                ![selected[@"recipe"] isEqual:baseline[@"recipe"]] &&
                [selected[@"matchedPreference"] isEqual:style] && [selected[@"speedA"] isEqual:@1] &&
                [selected[@"speedB"] isEqual:@1],"manual tail changes only the prepared envelope, never pitch");
            check(SGDJTailEdit(baseline,style) && !SGDJTailEdit(selected,style) &&
                SGDJTailEdit(selected,@"Automatic") && !SGDJTailEdit(baseline,@"Automatic") &&
                SGDJTailEditMatches(baseline,style,selected) && !SGDJTailEditMatches(baseline,style,baseline) &&
                SGDJTailEditMatches(selected,@"Automatic",baseline),
                "a live tail pick can request the protected curve once, then return to Automatic");
            NSMutableDictionary *changed=[baseline mutableCopy]; changed[@"durationMs"]=@1;
            check(!SGDJTailEditMatches(changed,style,selected),"a stale window cannot accept the new tail");
            changed[@"observationOnly"]=@YES;
            check(!SGDJTailEdit(changed,style),"a read-only cue never requests replacement");
            NSDictionary *restored=planFor(@"Automatic");
            check([restored[@"recipe"] isEqual:baseline[@"recipe"]],"Automatic restores the original bytes");
            NSDictionary *queued=SGAutoDJPerformancePlanForPlayback(choices,a,b,echo?207.586:187.2,
                echo?205.6:247.6,limit,5,YES,echo?@19072:@0,0.,YES);
            check([queued[@"dj"][@"queuedRelease"] boolValue] && [queued[@"dj"][@"tailApplied"] boolValue] &&
                  [queued[@"recipe"] isEqual:selected[@"recipe"]] && !SGDJTailEdit(queued,style) &&
                  !SGDJTailEdit(queued,@"Automatic") && [queued[@"startBms"] isEqual:baseline[@"startBms"]] &&
                  [queued[@"durationMs"] isEqual:baseline[@"durationMs"]],
                  "staged queues keep a protected release on the same window across live effect changes");
            if (!echo) {
                NSMutableDictionary *p=[queued mutableCopy], *d=[queued[@"dj"] mutableCopy];
                p[@"nativeOutgoingCueReadback"]=@YES;
                p[@"dj"]=d;
                NSDictionary *automatic=@{@"style":@"Automatic"};
                check(fabs([d[@"roomPickup"] doubleValue]-14.45)<.002 &&
                    [SGDJPlayableStyle(p,automatic,NO) isEqual:@"Reverb Out"],
                    "an armed reverb ends just before the verified voice enters");
                check([SGDJPlayableStyle(p,@{@"style":@"Vocal Handoff"},NO) isEqual:@"Vocal Handoff"],
                    "a per-song vocal handoff still wins over the automatic room");
                for (NSString *key in @[@"queuedRelease",@"tailApplied",@"roomPickup",@"fillPivot"]) {
                    id keep=d[key];
                    [d removeObjectForKey:key];
                    check(![SGDJPlayableStyle(p,automatic,NO) isEqual:@"Reverb Out"],
                        "a missing release witness cannot promote a room");
                    if (keep) d[key]=keep;
                }
                d[@"roomPickup"]=d[@"fillPivot"] ?: @0;
                check(![SGDJPlayableStyle(p,automatic,NO) isEqual:@"Reverb Out"],
                    "a voice starting under the room disqualifies the accent");
            }
            if (echo) {
                NSDictionary *(^shifted)(double,BOOL)=^NSDictionary *(double pos,BOOL prepare) {
                    return SGAutoDJPerformancePlanForPlayback(choices,a,b,207.586,205.6,
                        195.564,pos,YES,@19072,0.,prepare);
                };
                NSDictionary *original=shifted(5,NO), *protected=shifted(5,YES);
                unsigned endMs=[original[@"startAms"] unsignedIntValue]+[original[@"durationMs"] unsignedIntValue];
                check(original && protected && [protected[@"startAms"] intValue]==169690 &&
                    [protected[@"durationMs"] intValue]>[original[@"durationMs"] intValue] &&
                    [protected[@"startAms"] unsignedIntValue]+[protected[@"durationMs"] unsignedIntValue]==endMs &&
                    [protected[@"startBms"] isEqual:original[@"startBms"]] &&
                    [protected[@"dj"][@"queuedRelease"] boolValue] &&
                    fabs([protected[@"dj"][@"echoCapture"] doubleValue]-8.064)<.002 &&
                    fabs([protected[@"dj"][@"tailRelease"] doubleValue]-8.73)<.002,
                    "long echo lead lands on the answer and preserves the last source frame");
                int openBands=0;
                for (NSArray *channel in fields(recipeFieldsFor(protected)[1][2])) if ([channel[0] intValue]==9) {
                    for (NSArray *band in fields(channel[2])) {
                        if ([band[0] intValue]!=2 && [band[0] intValue]!=3) continue;
                        NSArray *parts=fields(band[2]);
                        double prev=0.,gain=-1.;
                        for (NSArray *part in parts) {
                            NSArray *pts=automationPoints(part[2]);
                            double at=[pts[2][1] doubleValue], stop=[pts[3][1] doubleValue];
                            double lo=[pts[0][1][1] doubleValue], hi=[pts[1][1][1] doubleValue];
                            check(at==prev && stop>at && (gain<0. || gain==lo) && hi>=0. && hi<=.5,
                                  "echo accompaniment stays bounded and its segments meet");
                            prev=stop;gain=hi;
                        }
                        if (parts.count==6 && prev==1. && gain==.5 &&
                            [automationPoints(parts[0][2])[1][1][1] doubleValue]>
                            [automationPoints(parts[2][2])[1][1][1] doubleValue]) ++openBands;
                    }
                }
                check(openBands==2 && [protected[@"dj"][@"echoBed"] boolValue],
                    "early rhythm, protected call and complete reply for a held echo release");
                // A different EQ preset cannot perform this early release.
                // Do not score the muted lines of A as an additional duet.
                NSData *alternatives=response(@[transition(cue,@[
                    computedPreset(preset(3,3),1),computedPreset(preset(2,3),1)],1)]);
                for (NSString *pick in @[@"Automatic",@"Echo Out"]) {
                    SGDJChooseOccurrence(pick,a,@"one",@"A");
                    NSDictionary *winner=SGAutoDJPerformancePlanForPlayback(alternatives,
                        a,b,207.586,205.6,195.564,5,YES,@19072,0.,YES);
                    check([winner[@"startAms"] isEqual:protected[@"startAms"]] &&
                        [winner[@"dj"][@"tailApplied"] boolValue] && [winner[@"presetID"] intValue]==2,
                        "rank a real, confirmed release against a competing unfiltered verse");
                }
                SGDJChooseOccurrence(@"Automatic",a,@"one",@"A");
                check(![shifted(168.,YES)[@"dj"][@"queuedRelease"] boolValue],
                    "never move an echo lead behind the player's preparation margin");
                testLyrics=@{keyA:out,keyB:[in subarrayWithRange:NSMakeRange(0,1)]};
                check(![shifted(5.,YES)[@"dj"][@"queuedRelease"] boolValue],
                    "one upcoming line cannot prove a delayed reply");
                testLyrics=@{keyA:out,keyB:in};
            }
            unsigned gains=0,bands=0;
            for (NSArray *channel in fields(recipeFieldsFor(selected)[1][2])) {
                int key=[channel[0] intValue];
                if (key==6 || key==7) {
                    NSArray *slices=fields(channel[2]);
                    double previous=0., value=key==6 ? 1. : 0.;
                    for (NSArray *part in slices) {
                        NSArray *q=automationPoints(part[2]);
                        double x=[q[2][1] doubleValue], y=[q[3][1] doubleValue];
                        double from=[q[0][1][1] doubleValue], to=[q[1][1][1] doubleValue];
                        check(x==previous && y>x && y<=1. && from==value && to>=0. && to<=1. &&
                            (key==6 ? to<=from : to>=from),"gain automation is continuous and monotone");
                        previous=y; value=to;
                    }
                    check(slices.count==6 && previous==1. && value==(key==6?0.:1.),"gain reaches solo without an extra step");
                    if (key==7) {
                        double firstGain=[automationPoints(slices[0][2])[1][1][1] doubleValue];
                        double middleGain=[automationPoints(slices[1][2])[1][1][1] doubleValue];
                        check(echo ? (firstGain<.30 && middleGain<.51) :
                            (firstGain>.42 && firstGain<.45 && middleGain>.58 && middleGain<.62),
                            "lift the instrumental under a late reverb reply only");
                    }
                    ++gains;
                }
                if (key!=8 && key!=9) continue;
                for (NSArray *eq in fields(channel[2])) if ([eq[0] intValue]==2 || [eq[0] intValue]==3) {
                    NSArray *slices=fields(eq[2]);
                    if (slices.count!=4) { check(NO,"lead release needs explicit intervals"); continue; }
                    NSArray *mid=automationPoints(slices[1][2]), *last=automationPoints(slices[3][2]);
                    check([mid[1][1][1] doubleValue]>.40 &&
                        fabs([last[2][1] doubleValue]*span-(key==8 ? stop : end))<.002 &&
                        (key==8 ? [last[0][1][1] doubleValue]<.15 : [last[0][1][1] doubleValue]==.5),
                        "A keeps the closing syllable and only B keeps the vocal band at the next line");
                    if (!echo && key==9) {
                        for (NSArray *part in slices) {
                            NSArray *points=automationPoints(part[2]);
                            check([points[0][1][1] doubleValue]==.5 && [points[1][1][1] doubleValue]==.5,
                                "a confirmed late instrumental reply keeps both the mid and treble bands neutral");
                        }
                    }
                    ++bands;
                }
            }
            check(gains==2 && bands==4,"full gain, mid and treble curves were serialized on both decks");
            NSMutableArray *weak=[out mutableCopy];
            NSMutableDictionary *line=[weak[2] mutableCopy]; line[@"weight"]=@.2; weak[2]=line;
            for (NSArray *bad in @[@[out,@[]],@[@[],in],@[out,@[in[0]]],@[weak,in],
                 @[[out arrayByAddingObject:out.lastObject],in],@[out,[in arrayByAddingObject:in[0]]]]) {
                testLyrics=@{keyA:bad[0],keyB:bad[1]};
                NSDictionary *fallback=planFor(style);
                check(fallback && !fallback[@"dj"][@"tailCandidate"] && ![fallback[@"dj"][@"tailApplied"] boolValue],
                    "missing, weak, duplicate or unsorted phrase evidence keeps the original vocal envelope");
            }
        }
        testLyrics=nil;
        SGDJChooseOccurrence(nil,nil,nil,nil);
    }
    check(!SGAutoDJPerformancePlan(menu,a,b,200,150,194,5,NO),"long preference disabled preserves menu");
    check(!SGAutoDJPerformancePlan(menu,a,b,200,150,203,5,YES),"presentation cannot extend source");
    check(!SGAutoDJPerformancePlan(menu,a,b,200,150,194,190,YES),"a late request cannot jump backward");
    check(!SGAutoDJPerformancePlan(menu,b,a,200,150,194,5,YES),"ordered pair identity required");
    check(!SGAutoDJPerformancePlan(menu,a,a,200,150,194,5,YES),"self transition never created");
    check(!SGAutoDJPerformancePlan(menu,a,b,NAN,150,194,5,YES),"invalid duration rejected");
    NSData *cut=response(@[transition(shortCue,@[computedPreset(preset(11,2),.8)],1)]);
    check(!SGAutoDJPerformancePlan(cut,a,b,200,150,194,5,YES),"cut cannot be promoted to a full blend");
    testLyrics=@{keyA:@[@{@"start":@191,@"end":@195,@"weight":@1},
                         @{@"start":@187,@"end":@190,@"weight":@1}],
                 keyB:@[@{@"start":@0,@"end":@3,@"weight":@1}]};
    NSDictionary *exit=SGAutoDJPerformancePlan(menu,a,b,200,150,194,5,YES);
    double end=([exit[@"startAms"] doubleValue]+[exit[@"durationMs"] doubleValue])/1000.;
    check(exit && end>=190 && end<=191,"exit in the breath rather than a word");
    check([exit[@"startBms"] isEqual:@0],"a slow intro preserves its first syllable");
    check([exit[@"dj"][@"tempoStep"] doubleValue]<-.5,"130 to 80 leaves room for the slower intro");
    NSData *up=overlap(@{@3:@197000,@4:@0,@5:@3000,@8:@0,@9:@NO,
        @10:a,@11:b,@16:@80,@17:@130});
    NSDictionary *rise=SGAutoDJPerformancePlan(response(@[transition(up,@[computedPreset(preset(2,1),1)],1)]),
        a,b,200,150,194,5,YES);
    check([rise[@"dj"][@"tempoStep"] doubleValue]>.5 && [rise[@"speedB"] isEqual:@1],
          "80 to 130 retains the faster pickup without pitching the next singer");
    // A catalogue can count eight outgoing subdivisions for each four
    // beats of B. Require the native bars and both clocks to agree.
    NSData *twice=overlap(@{@3:@237580,@4:@3955,@5:@5161,@8:@2,@9:@YES,
        @6:@1,@7:@(93./95.),@10:a,@11:b,@16:@186,@17:@95});
    testLyrics=nil;
    NSDictionary *meter=SGAutoDJPerformancePlan(response(@[transition(twice,@[computedPreset(preset(2,3),1)],1)]),
        a,b,260.318,204.89,243.612,5,YES);
    check([meter[@"isBeatmatched"] boolValue] && [meter[@"renderDurationSeconds"] doubleValue]>=20. &&
        fabs([meter[@"mixBeatSeconds"] doubleValue]-60./95.)<.001 && [meter[@"speedB"] isEqual:@1],
        "186 and 95 use the written subdivision without a five-second fallback");
    // A native four-bar preset started at B's verse. For the long
    // version retain the phase and use the earlier clean intro instead.
    NSData *verse=overlap(@{@3:@184000,@4:@16000,@5:@8000,@8:@4,@9:@YES,
        @6:@1,@7:@1,@10:a,@11:b,@16:@120,@17:@120});
    NSData *verseMenu=response(@[transition(verse,@[computedPreset(preset(2,3),1)],1)]);
    testLyrics=@{keyA:@[@{@"start":@160,@"end":@178,@"weight":@1},
                         @{@"start":@179,@"end":@188,@"weight":@1}],
                 keyB:@[@{@"start":@16,@"end":@25,@"weight":@1},
                         @{@"start":@25,@"end":@36,@"weight":@1}]};
    NSDictionary *intro=SGAutoDJPerformancePlan(verseMenu,a,b,200,150,194,5,YES);
    check(intro && [intro[@"isBeatmatched"] boolValue] &&
        [intro[@"startBms"] integerValue]==0 && [intro[@"renderDurationSeconds"] doubleValue]>=19.99,
        "beat-aligned earlier intro replaces a dense verse collision");
    testLyrics=@{keyA:@[@{@"start":@160,@"end":@188,@"weight":@1}],
                 keyB:@[@{@"start":@0,@"end":@15,@"weight":@1},
                         @{@"start":@35,@"end":@43,@"weight":@1}]};
    NSDictionary *clear=SGAutoDJPerformancePlan(verseMenu,a,b,200,150,194,5,YES);
    check(clear && [clear[@"startBms"] integerValue]==16000,
        "preserve a clear native entry instead of forcing a vocal intro");
    testLyrics=nil;
    SGDJChooseOccurrence(@"Long Blend",a,@"one",@"A");
    NSData *answer=overlap(@{@3:@184000,@4:@0,@5:@8000,@8:@4,@9:@YES,
        @6:@1,@7:@1,@10:a,@11:b,@16:@120,@17:@120});
    NSData *answerMenu=response(@[transition(answer,@[computedPreset(preset(2,3),1)],1)]);
    testLyrics=@{keyA:@[@{@"start":@178,@"end":@186,@"weight":@1},
                         @{@"start":@186,@"end":@191,@"weight":@1}],
                 keyB:@[@{@"start":@18.35,@"end":@22,@"weight":@1}]};
    NSDictionary *answerPlan=SGAutoDJPerformancePlan(answerMenu,a,b,200,150,194,5,YES);
    double release=[answerPlan[@"dj"][@"phraseRelease"] doubleValue];
    check(answerPlan && release>0. && fabs([answerPlan[@"startAms"] doubleValue]*.001+release-186.)<.01,
        "the last intact line finishes before the next overlapping sentence");
    unsigned protectedBands=0;
    for (NSArray *ch in fields(recipeFieldsFor(answerPlan)[1][2])) if ([ch[0] intValue]==8) {
        for (NSArray *band in fields(ch[2])) if ([band[0] intValue]==2 || [band[0] intValue]==3) {
            NSArray *seg=fields(band[2]);
            if (seg.count!=4) continue;
            NSArray *start=automationPoints(seg[0][2]),*end=automationPoints(seg[2][2]);
            double duration=[answerPlan[@"renderDurationSeconds"] doubleValue];
            check(fabs([start[3][1] doubleValue]*duration-release+.58)<.001 &&
                  fabs([end[3][1] doubleValue]*duration-release-.045)<.001 &&
                  [start[1][1][1] doubleValue]==.5 && [end[1][1][1] doubleValue]<.26,
                  "the last word has lead support until its measured ending and clears before the pickup");
            ++protectedBands;
        }
    }
    check([answerPlan[@"dj"][@"finishWord"] boolValue] && protectedBands==2,
          "protect both outgoing lead bands under a confirmed open intro");
    testLyrics=@{keyA:@[@{@"start":@178,@"end":@191,@"weight":@1}],
                 keyB:@[@{@"start":@18.35,@"end":@22,@"weight":@1}]};
    NSDictionary *inside=SGAutoDJPerformancePlan(answerMenu,a,b,200,150,194,5,YES);
    check(inside && ![inside[@"dj"][@"phraseRelease"] doubleValue],
        "never invent a phrase ending to accommodate a new singer");
    testLyrics=@{keyA:@[@{@"start":@167,@"end":@178,@"weight":@1},
                         @{@"start":@181.5,@"end":@191,@"weight":@1,@"density":@.85}],
                 keyB:@[@{@"start":@7,@"end":@17,@"weight":@1}]};
    NSDictionary *resumed=SGAutoDJPerformancePlan(answerMenu,a,b,200,150,194,5,YES);
    double vocalReturn=[resumed[@"dj"][@"vocalReturn"] doubleValue];
    check(resumed && vocalReturn>0 && fabs([resumed[@"startAms"] doubleValue]*.001+vocalReturn-181.5)<.01 &&
          [resumed[@"dj"][@"smoothEQ"] boolValue],
          "use the rest before a fast verse returns under an active second voice");
    // Use the planner's actual A origin for the free-running preset. The
    // second gap is only long enough for two gates, never a replayed word.
    double origin=[resumed[@"startAms"] doubleValue]*.001;
    for (int pass=0;pass<3;pass++) {
        double left=pass ? 10.73 : 10.25;
        testLyrics=@{keyA:@[@{@"start":@(origin),@"end":@(origin+left),@"weight":@1},
                             @{@"start":@(origin+12.25),@"end":@(origin+24.),@"weight":@1}],
                     keyB:@[@{@"start":@0,@"end":@(left),@"weight":@1},
                             @{@"start":@(pass==2 ? 11.7 : 12.25),@"end":@24,@"weight":@1}]};
        NSDictionary *fillPlan=SGAutoDJPerformancePlan(answerMenu,a,b,200,150,194,5,YES);
        NSDictionary *detail=fillPlan[@"dj"];
        check(fillPlan && ![detail[@"gapInBoth"] boolValue] &&
            fabs([detail[@"shortFillEnd"] doubleValue]-(pass==2 ? 0. : 12.))<.001 &&
            [detail[@"cleanCapture"] boolValue]==(pass==0),
            "a compact fill must fit both phrases, including the copied beat for a roll");
    }
    testLyrics=@{keyA:@[@{@"start":@167,@"end":@191,@"weight":@1,@"density":@.85}]};
    NSDictionary *partial=SGAutoDJPerformancePlan(answerMenu,a,b,200,150,194,5,YES);
    check([partial[@"dj"][@"partialPhrases"] boolValue] && ![partial[@"dj"][@"vocalReturn"] doubleValue] &&
          ![partial[@"dj"][@"gapInBoth"] boolValue] && ![partial[@"dj"][@"shortFillEnd"] doubleValue],
          "missing B timing cannot certify an instrumental or a second vocalist");
    testLyrics=@{keyB:@[@{@"start":@1.822,@"end":@5.861,@"weight":@1,@"density":@.59},
                         @{@"start":@5.876,@"end":@9.495,@"weight":@1,@"density":@.66}]};
    NSDictionary *early=SGAutoDJPerformancePlan(answerMenu,a,b,200,150,194,5,YES);
    check([early[@"dj"][@"earlyLead"] boolValue] && ![early[@"dj"][@"openIntro"] boolValue] &&
        ![early[@"dj"][@"gapInBoth"] boolValue],"allow an early sustained B line without assuming A is empty");
    {
        NSString *k=@"audio.speed_automation", *cut=@"audio.fade_in_filter_cutoff_curves",
            *res=@"audio.fade_in_filter_resonance_curves", *dur=@"audio.fade_in_duration";
        NSDictionary *plan=@{@"djMixCandidate":@YES,@"speedB":@1,@"knownPreset":@YES,
            @"filterStyleID":@0,@"dj":@{@"gainPolicy":@"phrase-power"}};
        NSString *sweep=@"[{\"start_point\":0,\"end_point\":0.5,\"fade_curve\":[{\"x\":0,\"y\":0},{\"x\":0,\"y\":0},{\"x\":1,\"y\":0.5},{\"x\":1,\"y\":0.5}]},{\"start_point\":0.5,\"end_point\":1,\"fade_curve\":[{\"x\":0,\"y\":0.5},{\"x\":1,\"y\":0.5}]}]";
        NSString *flat=@"[{\"start_point\":0,\"end_point\":1,\"fade_curve\":[{\"x\":0,\"y\":0.5},{\"x\":1,\"y\":0.5}]}]";
        NSString *ramp=@"[{\"from_position\":0,\"speed\":0.90106},{\"from_position\":23590,\"speed\":1.0}]";
        NSDictionary *fields=@{dur:@"22000",@"audio.fade_overlap":@"22000",@"audio.fade_in_start_time":@"0",
            @"audio.fade_in_eq_mid_gain_curves":@"preserve",k:ramp,cut:sweep,res:flat,
            @"audio.fade_out_curves":@"unrelated",@"opaque":@"unchanged"};
        NSMutableDictionary *bcopy=[fields mutableCopy];
        NSDictionary *proof=SGDJIncomingEnvelope(plan,bcopy),*original=proof[@"original"],*selected=proof[@"selected"];
        check([original[k] isEqual:[ramp dataUsingEncoding:NSUTF8StringEncoding]] && [original count]==7 &&
            [selected count]==4 && !selected[k] && !selected[cut] && !selected[res] && [fields isEqual:bcopy],
            "source rate drops stale B speed and default low-pass on a copy only");
        check([selected[dur] isEqual:original[dur]] &&
            [selected[@"audio.fade_in_eq_mid_gain_curves"] isEqual:original[@"audio.fade_in_eq_mid_gain_curves"]] &&
            !original[@"opaque"] && !original[@"audio.fade_out_curves"],"bind only incoming fields including B EQ");
        [bcopy removeObjectForKey:k];
        check(SGDJIncomingEnvelope(plan,bcopy)[@"selected"][cut]==nil &&
            SGDJIncomingEnvelope(plan,bcopy)[@"original"][cut]!=nil,"stock filter without speed is independent");
        bcopy[res]=@"custom";
        check(!SGDJIncomingEnvelope(plan,bcopy),"preserve unrecognized B curves");
        bcopy[k]=ramp;
        check([SGDJIncomingEnvelope(plan,bcopy)[@"selected"][res] isEqual:[@"custom" dataUsingEncoding:NSUTF8StringEncoding]],
            "keep a chosen custom filter while restoring the planned rate");
        NSMutableDictionary *intent=[plan mutableCopy]; intent[@"filterStyleID"]=@6;
        check(SGDJIncomingEnvelope(intent,fields)[@"selected"][cut]!=nil,"intentional filter kept");
        for(NSString *key in @[@"knownPreset",@"djMixCandidate",@"speedB"]) {
            intent=[plan mutableCopy]; [intent removeObjectForKey:key];
            check(!SGDJIncomingEnvelope(intent,fields),"incomplete plan never claims a stale envelope");
        }
        intent=[plan mutableCopy]; intent[@"speedB"]=@.98;
        check(!SGDJIncomingEnvelope(intent,fields),"non-unity B plan untouched");
        bcopy[k]=@42;
        check(!SGDJIncomingEnvelope(plan,bcopy),"unexpected incoming field type rejected");
        bcopy[k]=ramp; [bcopy removeObjectForKey:@"audio.fade_overlap"];
        check(!SGDJIncomingEnvelope(plan,bcopy),"missing overlap cannot prove a full B envelope");
    }
    NSDictionary *smooth=@{@"nativeRateA":@1,@"durationMs":@22000,@"nativeOutgoingCueReadback":@YES,
        @"dj":@{@"gainPolicy":@"phrase-power"},@"transitionStyle":@"Bass Swap"};
    check([SGDJPlayableStyle(smooth,@{@"style":@"Long Blend"},NO) isEqual:@"Long Blend"],
        "a long smooth ready blend needs no destructive second replan");
    for (NSDictionary *patch in @[@{@"durationMs":@11000},@{@"nativeOutgoingCueReadback":@NO},
        @{@"observationOnly":@YES},@{@"dj":@{@"gainPolicy":@"phrase-power",@"verseExchange":@12}}]) {
        NSMutableDictionary *shorter=[smooth mutableCopy]; [shorter addEntriesFromDictionary:patch];
        check(!SGDJAlreadyLongBlend(shorter),"do not relabel an ineligible cue as a long blend");
    }
    testLyrics=@{keyB:@[@{@"start":@13.35,@"end":@17.1,@"weight":@1}]};
    NSDictionary *lateEntrance=SGAutoDJPerformancePlan(answerMenu,a,b,200,150,194,5,YES);
    check([lateEntrance[@"dj"][@"partialPhrases"] boolValue] &&
          fabs([lateEntrance[@"dj"][@"isolatedPickup"] doubleValue]-13.35)<.01,
          "leave room for a late B pickup with unknown outgoing lyrics");
    double lateLead=[lateEntrance[@"dj"][@"leadPivot"] doubleValue];
    check(lateLead>=13.35 && lateLead<17.1,
          "stereo focus follows a timed pickup instead of a lyric-free middle");
    check([partial[@"dj"][@"leadPivot"] doubleValue]>0.,
          "a known outgoing voice can receive focus without certifying an instrumental");
    check([lateEntrance[@"dj"][@"openIntro"] boolValue] && ![partial[@"dj"][@"openIntro"] boolValue],
          "only a timed later B entrance can open up the backing instrumental early");
    BOOL backingShare=NO;
    for (NSArray *ch in fields(recipeFieldsFor(lateEntrance)[1][2])) if ([ch[0] intValue]==7) {
        NSArray *pts=automationPoints(fields(ch[2])[0][2]);
        backingShare=pts.count>=7 && [pts[0][1][1] doubleValue]==0. &&
            [pts[1][1][1] doubleValue]>.35 && [pts[2][1][1] doubleValue]>.55 &&
            [pts[2][1][1] doubleValue]<[pts[3][1][1] doubleValue];
    }
    check(backingShare,"a known long intro enters audibly and continuously below the midpoint share");
    SGDJChooseOccurrence(@"Automatic",a,@"one",@"A");
    testLyrics=@{keyA:@[@{@"start":@159,@"end":@171,@"weight":@.5,@"density":@.50},
                         @{@"start":@171,@"end":@183,@"weight":@.5,@"density":@.50},
                         @{@"start":@183,@"end":@191,@"weight":@.5,@"density":@.45}]};
    for (int flip=0;flip<2;flip++) {
        NSData *change=overlap(@{@3:@184000,@4:@0,@5:@8000,@8:@4,@9:@NO,
            @6:@1,@7:@1,@10:a,@11:b,@16:flip ? @78 : @117,@17:flip ? @117 : @78});
        NSData *menu=response(@[transition(change,@[computedPreset(preset(2,3),1)],1)]);
        NSDictionary *slow=SGAutoDJPerformancePlan(menu,a,b,200,150,194,5,YES);
        check(slow && [slow[@"dj"][@"slowerIntro"] boolValue]==!flip &&
              [slow[@"dj"][@"risingIntro"] boolValue]==flip &&
              ![slow[@"dj"][@"gapInBoth"] boolValue] && [slow[@"startBms"] intValue]==0,
              "tempo changes retain the opening and distinguish rising from slower intros");
        for (NSArray *ch in fields(recipeFieldsFor(slow)[1][2])) if ([ch[0] intValue]==7) {
            NSArray *pts=automationPoints(fields(ch[2])[0][2]);
            double early=[pts[1][1][1] doubleValue];
            check(pts.count==9 && early>.26 && (flip ? early<.29 : early>.29),
                  "a quicker intro comes in earlier but below the slow intro gain");
        }
    }
    // A prepared Automatic bed can be committed before a live Beat Roll.
    // Both paths must preserve the clocks and agree on the short answer.
    {
        NSData *(^menuAt)(double)=^NSData *(double bpm){
            return response(@[transition(overlap(@{@3:@184000,@4:@0,@5:@8000,@8:@4,@9:@NO,
                @6:@1,@7:@1,@10:a,@11:b,@16:@(bpm),@17:@126}),@[computedPreset(preset(2,3),1)],1)]);
        };
        NSDictionary *(^roll)(NSString *,BOOL,double)=^NSDictionary *(NSString *style,BOOL stage,double bpm){
            SGDJChooseOccurrence(style,a,@"one",@"A");
            return SGAutoDJPerformancePlanForPlayback(menuAt(bpm),a,b,200,150,194,5,YES,@0,0.,stage);
        };
        testLyrics=nil;
        double origin=[roll(@"Beat Roll",NO,180)[@"startAms"] doubleValue]*.001;
        NSArray *(^lines)(double,NSArray *,NSArray *)=^NSArray *(double offset,NSArray *edges,NSArray *density){
            NSMutableArray *rows=[NSMutableArray array];
            for (NSUInteger i=0;i<density.count;i++)
                [rows addObject:@{@"start":@(offset+[edges[i] doubleValue]),@"end":@(offset+[edges[i+1] doubleValue]),
                                  @"weight":@.5,@"density":density[i]}];
            return rows;
        };
        NSArray *left=lines(origin,@[@(-5.58),@(-.63),@4.80,@10.53,@15.01],@[@.24,@.26,@.24,@.40]);
        NSArray *right=lines(0.,@[@1.74,@5.8,@9.48,@13.44,@17.99,@25.23],@[@.30,@.27,@.35,@.18,@.28]);
        testLyrics=@{keyA:left,keyB:right};
        NSDictionary *manual=roll(@"Beat Roll",NO,180),*queued=roll(@"Automatic",YES,180);
        NSDictionary *plain=roll(@"Automatic",NO,180);
        check([manual[@"dj"][@"rollBed"] boolValue] && [queued[@"dj"][@"rollBed"] boolValue] &&
              [manual[@"recipe"] isEqual:queued[@"recipe"]] && [queued[@"matchedPreference"] isEqual:@"Automatic"] &&
              fabs([manual[@"dj"][@"rollAnswer"] doubleValue]-13.44)<.002 &&
              fabs([manual[@"dj"][@"rollAnswerPulse"] doubleValue]-2./3.)<.001,
              "manual and staged folded rolls use the same dry bed and later vocal answer");
        check(plain && !plain[@"dj"][@"rollBed"] && ![plain[@"recipe"] isEqual:queued[@"recipe"]] &&
              [plain[@"startAms"] isEqual:queued[@"startAms"]] && [plain[@"startBms"] isEqual:queued[@"startBms"]] &&
              [plain[@"durationMs"] isEqual:queued[@"durationMs"]] &&
              [plain[@"dj"][@"gainHandoff"] isEqual:queued[@"dj"][@"gainHandoff"]],
              "unstaged Automatic retains the original EQ on the same clocks");
        int opened=0;
        for (NSArray *ch in fields(recipeFieldsFor(queued)[1][2])) if ([ch[0] intValue]==9)
            for (NSArray *band in fields(ch[2])) {
                int k=[band[0] intValue];
                if (k!=2 && k!=3) continue;
                NSArray *parts=fields(band[2]);
                if (parts.count!=5) continue;
                NSArray *first=automationPoints(parts[0][2]), *next=automationPoints(parts[1][2]);
                double target=[queued[@"dj"][@"gainHandoff"] doubleValue];
                if (first.count==4 && next.count==4 &&
                    fabs([first[3][1] doubleValue]-.55*target)<.001 &&
                    [first[1][1][1] isEqual:next[0][1][1]] &&
                    fabs([first[1][1][1] doubleValue]-(k==2?.345:.45))<.001 &&
                    fabs([next[1][1][1] doubleValue]-(k==2?.38:.47))<.001) opened++;
            }
        check(opened==2,"incoming piano and lead ramp separately into a continuous crossover");
        for (NSDictionary *other in @[roll(@"Gate Chop",NO,180),roll(@"Beat Roll",NO,128)])
            check(!other[@"dj"][@"rollBed"],"other effects and normal tempos keep the existing EQ");
        testLyrics=@{keyA:left,keyB:[right subarrayWithRange:NSMakeRange(0,3)]};
        check(!roll(@"Automatic",YES,180)[@"dj"][@"rollBed"],"never assume the incoming answer from missing timing");
        SGDJChooseOccurrence(@"Automatic",a,@"one",@"A");
        testLyrics=nil;
    }
    // The old hook starts another line under the quiet opening
    // of B. Only the following A line may be attenuated.
    SGDJChooseOccurrence(@"Automatic",a,@"one",@"A");
    testLyrics=nil;
    NSData *returnMenu=response(@[transition(overlap(@{@3:@184000,@4:@0,@5:@8000,@8:@4,@9:@NO,
        @6:@1,@7:@1,@10:a,@11:b,@16:@80,@17:@150}),@[computedPreset(preset(2,3),1)],1)]);
    double returnOrigin=174.;
    for (int mode=0; mode<6; ++mode) {
        double t=returnOrigin+11.24;
        NSArray *out=@[@{@"start":@(returnOrigin+5.3),@"end":@(returnOrigin+7.31),@"density":@.59,@"weight":@1},
            @{@"start":@(returnOrigin+7.32),@"end":@(returnOrigin+10.24),@"density":@.27,@"weight":@1},
            @{@"start":@(t),@"end":@(returnOrigin+(mode==1 ? 15. : 14.06)),@"density":@(mode==3 ? .30 : .57),@"weight":@1},
            @{@"start":@(returnOrigin+14.07),@"end":@(returnOrigin+(mode==2 ? 15.3 : 16.3)),@"density":@.36,@"weight":@1}];
        NSArray *in=@[@{@"start":@13.18,@"end":@16.28,@"density":@.26,@"weight":@.5},
            @{@"start":@16.28,@"end":@19.56,@"density":@.12,@"weight":@.5}];
        if (mode==4) in=@[in.firstObject];
        if (mode==5) in=[@[@{@"start":@1.15,@"end":@1.8,@"weight":@1}] arrayByAddingObjectsFromArray:in];
        testLyrics=@{keyA:out,keyB:in};
        NSDictionary *v=SGAutoDJPerformancePlan(returnMenu,a,b,200,150,194,5,YES);
        check(v &&
            fabs([v[@"dj"][@"chorusReturn"] doubleValue]-(mode==0 ? 14.07 : 0.))<.003,
            "returning hook needs two timed B lines, contrasting delivery, a distinct boundary and a real collision");
        if (!mode && v) {
            int guardedBands=0;
            double span=[v[@"renderDurationSeconds"] doubleValue];
            for (NSArray *channel in fields(recipeFieldsFor(v)[1][2])) {
                if ([channel[0] intValue]!=8 && [channel[0] intValue]!=9) continue;
                for (NSArray *band in fields(channel[2])) {
                    NSArray *segments=fields(band[2]);
                    if ([channel[0] intValue]!=8 || [band[0] intValue]==1) {
                        check(segments.count==1,"a late hook leaves the bass and incoming EQ in a single curve");
                        continue;
                    }
                    if (segments.count!=5) continue;
                    double prev=0.,last=-1.;
                    NSArray *entryRamp=automationPoints(segments[1][2]);
                    if ([band[0]intValue]==2)
                        check([entryRamp[1][1][1]doubleValue]>=.305 &&
                            [entryRamp[1][1][1]doubleValue]<=.365,
                            "the first pickup has space without removing the previous word");
                    check([entryRamp[1][1][1]doubleValue]<.47 &&
                        fabs([entryRamp[3][1]doubleValue]*span-13.57)<.005,
                        "the original hook yields progressively before the next singer starts");
                    for (NSArray *segment in segments) {
                        NSArray *q=automationPoints(segment[2]);
                        double start=[q[2][1]doubleValue], end=[q[3][1]doubleValue];
                        double x=[q[0][1][1]doubleValue], y=[q[1][1][1]doubleValue];
                        check(start==prev && end>start && (last<0 || x==last) && x>=y && y>=0. && x<=.5,
                            "the outgoing hook curve is continuous and never rebounds");
                        prev=end;last=y;
                    }
                    NSArray *fade=automationPoints(segments[3][2]);
                    if (fabs([fade[3][1]doubleValue]*span-14.05)<.005 && prev==1. && last<=.21) guardedBands++;
                }
            }
            check(guardedBands==2,"only A's lead and high bands duck just before its following line");
        }
    }
    // A short instrumental answer can safely fit one original beat and two
    // reversals even when a four-beat roll would repeat the singer.
    NSData *reverseMenu=response(@[transition(overlap(@{@3:@184000,@4:@450,@5:@8000,@8:@4,@9:@NO,
        @6:@1,@7:@1,@10:a,@11:b,@16:@192,@17:@120}),@[computedPreset(preset(2,3),1)],1)]);
    for (int cut=0;cut<5;++cut) {
        NSMutableArray *first=[NSMutableArray array];
        for (int n=0;n<5;n++)
            [first addObject:@{@"start":@(174.+2.5*n),@"end":@(174.+2.5*(n+1)),
                @"density":@.51,@"weight":@.55}];
        double pick=cut==2 ? 15.49 : 15.96;
        if (cut==1) [first addObject:@{@"start":@187.65,@"end":@188.80,@"weight":@.55}];
        NSArray *next=@[@{@"start":@(pick),@"end":@18.6,@"density":@.45,@"weight":@(cut==3?.15:.55)},
            @{@"start":@18.7,@"end":@22.4,@"density":@.47,@"weight":@.55}];
        testLyrics=@{keyA:first,keyB:(cut==4 ? @[] : next)};
        NSDictionary *v=SGAutoDJPerformancePlan(reverseMenu,a,b,194.022,150,194,5,YES);
        NSDictionary *info=v[@"dj"];
        check(v && (cut ? !info[@"reversePulse"] :
            (fabs([info[@"reversePulse"] doubleValue]-.625)<.001 &&
             fabs([info[@"reverseEnd"] doubleValue]-15.)<.001)),
            "reverse uses a full captured beat and both turns, with margin on each side and reliable lyrics");
    }
    // Long instrumental openings must be supported by timed later voices.
    NSData *lateBedMenu=response(@[transition(overlap(@{@3:@184000,@4:@0,@5:@8000,@8:@4,@9:@NO,
        @6:@1,@7:@1,@10:a,@11:b,@16:@130,@17:@95}),@[computedPreset(preset(2,3),1)],1)]);
    for (int scenario=0;scenario<3;scenario++) {
        NSArray *intro=@[@{@"start":@32.25,@"end":@35.1,@"weight":@.5},
                         @{@"start":@35.1,@"end":@39.1,@"weight":@.5}];
        if (scenario==1) intro=@[intro.firstObject];
        if (scenario==2) intro=[intro arrayByAddingObject:@{@"start":@9,@"end":@10,@"weight":@.5}];
        testLyrics=@{keyA:@[@{@"start":@174,@"end":@179,@"weight":@.5},
            @{@"start":@179,@"end":@184,@"weight":@.5},@{@"start":@184,@"end":@187,@"weight":@.5},
            @{@"start":@187,@"end":@191.85,@"weight":@.5}],keyB:intro};
        NSDictionary *closing=SGAutoDJPerformancePlan(lateBedMenu,a,b,200,150,194,5,YES);
        check(closing && [closing[@"dj"][@"closingLine"] boolValue]==(scenario==0),
              "open the bed under a closing line only with confirmed delayed phrases, never with an earlier ad-lib");
        if (scenario==0) {
            BOOL sustained=NO;
            for (NSArray *ch in fields(recipeFieldsFor(closing)[1][2])) if ([ch[0] intValue]==6) {
                NSArray *pts=automationPoints(fields(ch[2])[0][2]);
                sustained=pts.count>=7 && [pts[4][1][1] doubleValue]>.5 &&
                    [pts[5][1][1] doubleValue]>.25 && [pts[6][1][1] doubleValue]==0.;
            }
            check(sustained,"the final line stays above the old tail, then resolves to zero");
            double at=[closing[@"startAms"] doubleValue]*.001, length=[closing[@"renderDurationSeconds"] doubleValue];
            double start=at+.58*length, end=at+.79*length;
            NSArray *chorus=@[@{@"start":@(at),@"end":@(at+length*.32),@"weight":@.5},
                @{@"start":@(at+length*.32),@"end":@(start),@"weight":@.5},
                @{@"start":@(start),@"end":@(end),@"weight":@.5}];
            for (int reply=0;reply<2;reply++) {
                NSArray *lines=reply ? [chorus arrayByAddingObject:@{@"start":@(end+.25),@"end":@(end+.60),@"weight":@.5}] : chorus;
                testLyrics=@{keyA:lines,keyB:intro};
                NSDictionary *bed=SGAutoDJPerformancePlan(lateBedMenu,a,b,200,150,194,5,YES);
                check(bed && [bed[@"dj"][@"closingLine"] boolValue]==!reply &&
                      [bed[@"startBms"] isEqual:closing[@"startBms"]] && [bed[@"durationMs"] isEqual:closing[@"durationMs"]],
                      "hold a confirmed final chorus over the backing but protect a later interjection");
            }
        }
    }
    // Missing lyrics at the end are not proof that a singer or a rest
    // was detected. Only give the fade slightly more room with a late B.
    for (int scenario=0;scenario<8;scenario++) {
        NSMutableArray *early=[NSMutableArray array];
        for (int j=0;j<(scenario==1 ? 2 : 10);j++) {
            double t=17.+9.*j;
            [early addObject:@{@"start":@(t),@"end":@(t+4.),@"weight":@.5,@"density":@.22}];
        }
        if (scenario==2) [early addObject:@{@"start":@164,@"end":@166,@"weight":@.5}];
        if (scenario==3) [early addObject:@{@"start":@185,@"end":@186,@"weight":@.5}];
        NSArray *intro=@[@{@"start":@30.54,@"end":@32.53,@"weight":@.5},
                         @{@"start":@32.53,@"end":@36,@"weight":@.5}];
        if (scenario==4) intro=@[intro.firstObject];
        if (scenario==5) intro=@[intro.firstObject,intro.firstObject];
        if (scenario==6) intro=[intro arrayByAddingObject:@{@"start":@9,@"end":@9.2,@"weight":@.1}];
        if (scenario==7) intro=@[];
        testLyrics=@{keyA:early,keyB:intro};
        NSDictionary *bed=SGAutoDJPerformancePlan(lateBedMenu,a,b,200,150,194,5,YES);
        check(bed && [bed[@"dj"][@"incompleteOutro"] boolValue]==(scenario==0) &&
              ![bed[@"dj"][@"closingLine"] boolValue] && ![bed[@"dj"][@"gapInBoth"] boolValue],
              "an incomplete outro needs a real history and two distinct late B lines, without any pickup");
        if (!scenario) {
            BOOL gentle=NO;
            for (NSArray *ch in fields(recipeFieldsFor(bed)[1][2])) if ([ch[0] intValue]==6) {
                NSArray *pts=automationPoints(fields(ch[2])[0][2]);
                gentle=pts.count==9 && [pts[0][1][1] doubleValue]==1. &&
                    [pts[4][1][1] doubleValue]>.48 && [pts[4][1][1] doubleValue]<.52 &&
                    [pts[5][1][1] doubleValue]>.25 && [pts[6][1][1] doubleValue]==0.;
            }
            check(gentle,"a moderate lift keeps the final fade below a confirmed line and returns to zero");
        }
    }
    SGDJChooseOccurrence(@"Long Blend",a,@"one",@"A");
    testLyrics=@{keyA:@[@{@"start":@167,@"end":@178,@"weight":@.5},
                         @{@"start":@181.5,@"end":@191,@"weight":@.5,@"density":@.44}]};
    NSDictionary *returnOnly=SGAutoDJPerformancePlan(answerMenu,a,b,200,150,194,5,YES);
    check([returnOnly[@"dj"][@"partialPhrases"] boolValue] &&
          [returnOnly[@"dj"][@"outgoingReturn"] doubleValue]>0. &&
          ![returnOnly[@"dj"][@"vocalReturn"] doubleValue],
          "finish a long A rest before its next line with no B timing, without claiming two vocals");
    testLyrics=@{keyB:@[@{@"start":@2,@"end":@4,@"weight":@.5,@"density":@.17},
                         @{@"start":@12.10,@"end":@16,@"weight":@.5,@"density":@.65}]};
    NSDictionary *afterAdLib=SGAutoDJPerformancePlan(answerMenu,a,b,200,150,194,5,YES);
    check(fabs([afterAdLib[@"dj"][@"isolatedPickup"] doubleValue]-12.10)<.01,
          "an ad-lib does not hide the first sustained incoming verse");
    check(![afterAdLib[@"dj"][@"earlyLead"] boolValue] && ![afterAdLib[@"dj"][@"openIntro"] boolValue],"an early ad-lib keeps vocal protection");
    SGDJChooseOccurrence(@"Automatic",a,@"one",@"A");
    testLyrics=nil;
    NSData *wrongMeter=overlap(@{@3:@237580,@4:@3955,@5:@5361,@8:@2,@9:@YES,
        @6:@1,@7:@(93./95.),@10:a,@11:b,@16:@186,@17:@95});
    check(!SGAutoDJPerformancePlan(response(@[transition(wrongMeter,@[computedPreset(preset(2,3),1)],1)]),
        a,b,260.318,204.89,243.612,5,YES),"a similar tempo alone does not prove a common meter");
    testLyrics=@{keyA:@[@{@"start":@170,@"end":@181.3,@"weight":@1,@"density":@.9},
                         @{@"start":@181.3,@"end":@190.64,@"weight":@1},
                         @{@"start":@190.64,@"end":@193.28,@"weight":@1}],
                 keyB:@[@{@"start":@22,@"end":@28,@"weight":@1}]};
    NSData *busy=overlap(@{@3:@188867,@4:@0,@5:@8000,@8:@4,@9:@YES,@10:a,@11:b});
    NSDictionary *bridge=SGAutoDJPerformancePlan(response(@[transition(busy,@[computedPreset(preset(2,3),1)],1)]),
        a,b,209.413,199.12,191.505,5,YES);
    double stop=([bridge[@"startAms"] doubleValue]+[bridge[@"durationMs"] doubleValue])/1000.;
    check(bridge && ![bridge[@"isBeatmatched"] boolValue] && fabs(stop-190.64)<.03 &&
          [bridge[@"renderDurationSeconds"] doubleValue]>=19.99,"a contiguous verse ends at the word before the active envelope closes");
    double tap=[bridge[@"dj"][@"echoCapture"] doubleValue]+[bridge[@"startAms"] doubleValue]*.001;
    check(tap>180.85 && tap<181.3,"echo captures the phrase ending, not its following rest");
    check([bridge[@"dj"][@"smoothEQ"] boolValue] && [bridge[@"dj"][@"competingVoices"] doubleValue]<.01,
          "alternating phrases keep the musical bed open");
    testLyrics=@{keyA:@[@{@"start":@168,@"end":@193,@"weight":@1,@"density":@1}],
                 keyB:@[@{@"start":@.25,@"end":@24,@"weight":@1,@"density":@.9}]};
    NSDictionary *duet=SGAutoDJPerformancePlan(menu,a,b,200,150,194,5,YES);
    // Two singers, same tempo, staggered line boundaries. Keep grid,
    // full span, source cue and bass timing. Only move the lead bands.
    NSDictionary *previousLyrics=testLyrics;
    testLyrics=nil;
    NSDictionary *bareGrid=SGAutoDJPerformancePlan(answerMenu,a,b,200,150,194,5,YES);
    double aCue=[bareGrid[@"startAms"] doubleValue]/1000.,bCue=[bareGrid[@"startBms"] doubleValue]/1000.;
    double gridSpan=[bareGrid[@"renderDurationSeconds"] doubleValue];
    // A gate may open at a phrase end. A roll must also fit the beat
    // that it will repeat, with space on either side of both singers.
    double subdivision=[bareGrid[@"mixBeatSeconds"] doubleValue];
    double gate=round(gridSpan/(8.*subdivision))*4.*subdivision;
    for (int narrow=0;narrow<=1;narrow++) {
        double stop=gate-4.*subdivision-.12;
        double firstWord=gate+(narrow ? .32 : 2.8*subdivision);
        testLyrics=@{keyA:@[@{@"start":@(aCue+stop-6.),@"end":@(aCue+stop-3.),@"weight":@.6},
                            @{@"start":@(aCue+stop-3.),@"end":@(aCue+stop),@"weight":@.6}],
                     keyB:@[@{@"start":@(bCue+firstWord),@"end":@(bCue+firstWord+3.),@"weight":@.6},
                            @{@"start":@(bCue+firstWord+3.),@"end":@(bCue+firstWord+6.),@"weight":@.6}]};
        NSDictionary *roll=SGAutoDJPerformancePlan(answerMenu,a,b,200,150,194,5,YES);
        double end=[roll[@"dj"][@"rollEnd"] doubleValue];
        check([roll[@"startAms"] isEqual:bareGrid[@"startAms"]] &&
              [roll[@"startBms"] isEqual:bareGrid[@"startBms"]] &&
              (narrow ? end==0. : (end>gate && end-5.*subdivision>=stop+.21 &&
                 end+.21<=firstWord && fabs(remainder(end,subdivision))<.0001)),
              "move a full roll onto a clean beat without retiming either song or sampling an early answer");
    }
    double ending=aCue+.54*gridSpan,entry=bCue+.54*gridSpan;
    for (int n=0;n<2;n++) {
        double onset=entry+(n ? 1.24 : .35);
        NSMutableArray *sungA=[NSMutableArray array], *sungB=[NSMutableArray array];
        for(int j=-3;j<2;j++) {
            [sungA addObject:@{@"start":@(ending+4*j),@"end":@(ending+4*(j+1)),@"weight":@.5,@"density":@.38}];
            [sungB addObject:@{@"start":@(onset+4*j),@"end":@(onset+4*(j+1)),@"weight":@.5,@"density":@.36}];
        }
        testLyrics=@{keyA:sungA,keyB:sungB};
        NSDictionary *sing=SGAutoDJPerformancePlan(answerMenu,a,b,200,150,194,5,YES);
        double gridAt=[sing[@"dj"][@"gridAnswer"] doubleValue];
        check(sing && [sing[@"isBeatmatched"] boolValue] && [sing[@"startAms"] isEqual:bareGrid[@"startAms"]] &&
              [sing[@"durationMs"] isEqual:bareGrid[@"durationMs"]] && [sing[@"startBms"] isEqual:bareGrid[@"startBms"]] &&
              (n ? gridAt==0. : (fabs(gridAt+bCue-onset)<.01 && [sing[@"dj"][@"denseExchange"] boolValue])),
              "one beat of room for different vocal boundaries without retiming the grid");
    }
    testLyrics=previousLyrics;
    check([duet[@"dj"][@"competingVoices"] doubleValue]>1. && [duet[@"dj"][@"smoothEQ"] boolValue],
          "simultaneous dense vocals narrow the midrange crossover");
    check(![duet[@"dj"][@"verseExchange"] doubleValue],"a long line provides no internal word boundary");
    check(![duet[@"dj"][@"leadPivot"] doubleValue],
          "continuous competing voices cannot certify a clean lead");
    NSDictionary *duetLyrics=testLyrics;
    testLyrics=@{};
    NSDictionary *noText=SGAutoDJPerformancePlan(answerMenu,a,b,200,150,194,5,YES);
    check(noText && !noText[@"dj"][@"leadPivot"],"no timing data does not invent a singer");
    check([noText[@"dj"][@"untimedExchange"] boolValue] &&
          ![duet[@"dj"][@"untimedExchange"] boolValue] && ![partial[@"dj"][@"untimedExchange"] boolValue],
          "no timing gently separates the lead bands without overriding known lines");
    testLyrics=duetLyrics;
    NSArray *continuous=@[@{@"start":@181.39,@"end":@183.66,@"weight":@.5,@"density":@.53},
                          @{@"start":@183.66,@"end":@186.19,@"weight":@.5,@"density":@.55}];
    testLyrics=@{keyA:continuous,keyB:@[@{@"start":@11.136,@"end":@13.731,@"weight":@.5,@"density":@.62}]};
    NSDictionary *verses=SGAutoDJPerformancePlan(menu,a,b,200,150,194,5,YES);
    double meeting=[verses[@"dj"][@"verseExchange"] doubleValue];
    check([verses[@"dj"][@"denseExchange"] boolValue] && ![duet[@"dj"][@"denseExchange"] boolValue] &&
        ![partial[@"dj"][@"denseExchange"] boolValue],
        "only simultaneous continuing verses can narrow the gain at a real word boundary");
    check([verses[@"dj"][@"clearRunIn"] boolValue] && ![duet[@"dj"][@"clearRunIn"] boolValue],
          "preserve the measured unvoiced lead-in, never infer one under two continuing voices");
    check(meeting>0. && fabs(meeting-11.136)<.04 &&
          fabs([verses[@"startAms"] doubleValue]*.001+meeting-183.66)<.04,
          "continuous rap meets the new singer between two lines");
    check([verses[@"startBms"] intValue]==0 && [verses[@"speedB"] isEqual:@1] &&
          [verses[@"durationMs"] intValue]>20000 && [verses[@"durationMs"] intValue]<=21550 &&
          [verses[@"startAms"] intValue]+[verses[@"durationMs"] intValue]==193998,
          "extend the bed without losing the pickup, shortening the outro or shifting pitch");
    unsigned leads=0;
    for (NSArray *channel in fields(recipeFieldsFor(verses)[1][2])) {
        int eq=[channel[0] intValue];
        if (eq!=8 && eq!=9) continue;
        for (NSArray *entry in fields(channel[2])) if ([entry[0] intValue]==2 || [entry[0] intValue]==3) {
            double endTime=0.,value=0.;
            NSArray *segments=fields(entry[2]);
            check(segments.count==4,"lead-band changes use explicit intervals");
            int i=0;
            for (NSArray *segment in segments) {
                NSArray *q=automationPoints(segment[2]);
                if (q.count!=4) { check(NO,"two lead-band endpoints plus two clock bounds"); break; }
                double t0=[q[2][1] doubleValue], t1=[q[3][1] doubleValue];
                double first=[q[0][1][1] doubleValue],last=[q[1][1][1] doubleValue];
                check(t0==endTime && t1>t0 && t1<=1. && (!i || first==value) &&
                      [q[0][0][1] doubleValue]==0. && [q[1][0][1] doubleValue]==1.,
                      "continuous gain and independent local clocks at every segment boundary");
                if (i==1) check(fabs(t1*[verses[@"renderDurationSeconds"]doubleValue]-meeting+(eq==8?.185:0.))<.001,
                      "an immediate new line of A is ducked just before the B downbeat");
                if (i==2 && eq==8) check(fabs(t1*[verses[@"renderDurationSeconds"]doubleValue]-meeting-.025)<.001,
                      "A has ceded the lead by the new pickup");
                if (!i && eq==9) check(first>.44 && last>.44,"do not mute B's intro under the outgoing voice");
                endTime=t1;value=last;++i;
            }
            check(endTime==1.,"complete duration is covered");++leads;
        }
    }
    check(leads==4,"both mid and high bands on both decks follow the measured verse");
    NSDictionary *fastTimed=testLyrics;
    testLyrics=@{keyA:@[@{@"start":@175.,@"end":@181.39,@"weight":@.5,@"density":@.58},
                          continuous[0],continuous[1],@{@"start":@186.19,@"end":@191.,@"weight":@.5,@"density":@.52}],
                 keyB:@[@{@"start":@4.,@"end":@11.136,@"weight":@.5,@"density":@.53},
                        fastTimed[keyB][0],@{@"start":@13.731,@"end":@19.,@"weight":@.5,@"density":@.52}]};
    NSDictionary *bed=SGAutoDJPerformancePlan(menu,a,b,200,150,194,5,YES);
    checkClubBass(bed,NO);
    check(!duet[@"dj"][@"clubBassSwap"] && !partial[@"dj"][@"clubBassSwap"] &&
          !noText[@"dj"][@"clubBassSwap"],"no harmonic switch without a verified two-sided seam");
    for (int quiet=0; quiet<2; quiet++) {
        testMusicMaps=@{b:@{@"sourceEnd":@150,@"bassActivity":sampledValues(0,24,quiet?.02:.8)}};
        NSDictionary *sampled=SGAutoDJPerformancePlan(menu,a,b,200,150,194,5,YES);
        checkClubBass(sampled,quiet);
        check([bed[@"startAms"] isEqual:sampled[@"startAms"]] && [bed[@"startBms"] isEqual:sampled[@"startBms"]] &&
              [bed[@"durationMs"] isEqual:sampled[@"durationMs"]],"bass support changes neither timing nor duration");
    }
    testMusicMaps=nil;
    for (NSString *style in @[@"Long Blend",@"Gate Chop",@"Beat Roll"]) {
        SGDJChooseOccurrence(style,a,@"one",@"A");
        NSDictionary *manual=SGAutoDJPerformancePlan(menu,a,b,200,150,194,5,YES);
        check(manual && !manual[@"dj"][@"clubBassSwap"],"a manual edit keeps its own EQ plan");
    }
    SGDJChooseOccurrence(@"Automatic",a,@"one",@"A");
    check([bed[@"dj"][@"rhythmBed"] boolValue] && ![verses[@"dj"][@"rhythmBed"] boolValue] &&
          ![duet[@"dj"][@"rhythmBed"] boolValue] && [bed[@"durationMs"] intValue]>=18000,
          "open the rhythm beneath paired verse boundaries only with two continuing leads");
    unsigned curves=0;
    for (NSArray *ch in fields(recipeFieldsFor(bed)[1][2])) {
        int band=[ch[0] intValue];
        if (band!=6 && band!=7) continue;
        NSArray *pts=automationPoints(fields(ch[2])[0][2]);
        check(pts.count==11,"the bed and lead have independent breakpoints");
        for (int j=1;j+2<(int)pts.count;j++) {
            double delta=[pts[j][1][1] doubleValue]-[pts[j-1][1][1] doubleValue];
            check((band==7 ? delta>0 : delta<0) &&
                  [pts[j][0][1] doubleValue]>[pts[j-1][0][1] doubleValue],
                  "both beds progress continuously without a second peak");
        }
        if (pts.count==11) check([pts[band==7 ? 3 : 5][1][1] doubleValue]>.5,
              "the backing track stays audible on both sides of the midpoint");
        curves++;
    }
    check(curves==2,"both bed curves are serialized");
    testLyrics=fastTimed;
    testLyrics=@{keyA:@[@{@"start":@180,@"end":@183.66,@"weight":@.5,@"density":@.33},continuous[1]],
                 keyB:fastTimed[keyB]};
    NSDictionary *room=SGAutoDJPerformancePlan(menu,a,b,200,150,194,5,YES);
    check([room[@"dj"][@"leadGuard"] doubleValue]>.20 && [room[@"dj"][@"leadGuard"] doubleValue]<=.245 &&
          [verses[@"dj"][@"leadGuard"] doubleValue]==0. &&
          [room[@"dj"][@"verseAnticipation"] doubleValue]>.20 &&
          [room[@"startAms"] integerValue]+[room[@"durationMs"] integerValue]==193998 &&
          [room[@"startBms"] isEqual:verses[@"startBms"]] &&
          [room[@"durationMs"] integerValue]-[verses[@"durationMs"] integerValue]==245,
          "a sparse consonant guard brings in the pickup a fraction earlier without trimming either source");
    testLyrics=fastTimed;
    NSDictionary *lateRequest=SGAutoDJPerformancePlan(menu,a,b,200,150,194,171.5,YES);
    check(lateRequest && ![lateRequest[@"dj"][@"verseExchange"] doubleValue] &&
          [lateRequest[@"startAms"] doubleValue]>=173500.,"a late request must not reach behind the playhead");
    testLyrics=@{keyA:continuous,keyB:@[@{@"start":@11.136,@"end":@13.731,@"weight":@.5,@"density":@.62},
                                          @{@"start":@10,@"end":@12,@"weight":@1}]};
    NSDictionary *layered=SGAutoDJPerformancePlan(menu,a,b,200,150,194,5,YES);
    check(layered && ![layered[@"dj"][@"verseExchange"] doubleValue],
          "a concurrent backing line prevents a false phrase boundary");
    testLyrics=@{keyA:@[@{@"start":@190,@"end":@193.4,@"weight":@1}],
                 keyB:@[@{@"start":@16,@"end":@23,@"weight":@1}]};
    NSDictionary *tailClash=SGAutoDJPerformancePlan(menu,a,b,200,150,194,5,YES);
    check([tailClash[@"dj"][@"edgeCollision"] doubleValue]>.5,
          "a vocal collision on the last bars is not hidden by an instrumental midpoint");
    SGDJChooseOccurrence(@"Vocal Handoff",a,@"one",@"A");
    testLyrics=@{keyA:@[@{@"start":@181,@"end":@191,@"weight":@.5,@"density":@.63}]};
    NSDictionary *unknownEntry=SGAutoDJPerformancePlan(menu,a,b,200,150,194,5,YES);
    check([unknownEntry[@"renderDurationSeconds"] doubleValue]>=23.99 &&
          ![unknownEntry[@"dj"][@"vocalRelay"] boolValue],"offer an extended bed when the pickup cannot be timed");
    testLyrics=@{keyA:@[@{@"start":@178,@"end":@189.62,@"weight":@1}],
                 keyB:@[@{@"start":@20.84,@"end":@22.14,@"weight":@1}]};
    NSDictionary *relay=SGAutoDJPerformancePlan(menu,a,b,200,150,194,5,YES);
    double startA=[relay[@"startAms"] doubleValue]*.001, startB=[relay[@"startBms"] doubleValue]*.001;
    double gap=(20.84-startB)-(189.62-startA);
    check([relay[@"dj"][@"vocalRelay"] boolValue] && startB>0 && gap>.07 && gap<.45 &&
          [relay[@"renderDurationSeconds"] doubleValue]>=17.99,"a delayed first singer answers a complete outgoing line");
    double center=[relay[@"dj"][@"gainHandoff"] doubleValue]*[relay[@"renderDurationSeconds"] doubleValue];
    check(center>=189.62-startA && center<=20.84-startB,"the crossover falls in the actual breath");
    // A late first line should follow the last syllable inside the mix.
    NSArray *lastVerse=@[@{@"start":@185,@"end":@188,@"weight":@.5},
                         @{@"start":@188,@"end":@191.18,@"weight":@.5}];
    NSArray *longIntro=@[@{@"start":@42.39,@"end":@45.79,@"weight":@.5},
                         @{@"start":@45.79,@"end":@49.5,@"weight":@.5}];
    testLyrics=@{keyA:lastVerse,keyB:longIntro};
    NSDictionary *lateAnswer=SGAutoDJPerformancePlanForPreparedEntry(menu,a,b,200,150,194,5,YES,@0);
    double voiceEnd=191.18-[lateAnswer[@"startAms"] doubleValue]*.001;
    double reply=42.39-[lateAnswer[@"startBms"] doubleValue]*.001;
    double blend=[lateAnswer[@"renderDurationSeconds"] doubleValue];
    double pivotAt=blend*[lateAnswer[@"dj"][@"gainHandoff"] doubleValue];
    check([lateAnswer[@"dj"][@"vocalRelay"] boolValue] && fabs(reply-voiceEnd-.18)<.002 &&
          voiceEnd<pivotAt && pivotAt<reply && reply+2.<blend &&
          [lateAnswer[@"startBms"] intValue]<=24000 && [lateAnswer[@"speedB"] doubleValue]==1.,
          "a corroborated late pickup follows the outgoing phrase within the mix");
    // A queued pair can already be committed when the user opens the
    // picker. Its automatic envelope must leave the same gap for the answer.
    SGDJChooseOccurrence(nil,nil,nil,nil);
    NSDictionary *natural=SGAutoDJPerformancePlanForPreparedEntry(menu,a,b,200,150,194,5,YES,@0);
    check([natural[@"transitionStyle"] isEqual:@"Vocal Handoff"] && [natural[@"dj"][@"vocalRelay"] boolValue] &&
          [natural[@"startBms"] isEqual:lateAnswer[@"startBms"]] && [natural[@"startAms"] isEqual:lateAnswer[@"startAms"]] &&
          [natural[@"durationMs"] isEqual:lateAnswer[@"durationMs"]] && [natural[@"speedB"] doubleValue]==1.,
          "automatic queues can prepare the same confirmed response before style selection");
    SGDJChooseOccurrence(@"Vocal Handoff",a,@"one",@"A");
    for (NSArray *unreliable in @[@[longIntro[0]],
          @[longIntro[0],@{@"start":@43.4,@"end":@46,@"weight":@.5}],
          [longIntro arrayByAddingObject:@{@"start":@2,@"end":@3,@"weight":@.2}],
          [longIntro arrayByAddingObject:@{@"start":@0,@"end":@1,@"weight":@1}]]) {
        testLyrics=@{keyA:lastVerse,keyB:unreliable};
        NSDictionary *noJump=SGAutoDJPerformancePlanForPreparedEntry(menu,a,b,200,150,194,5,YES,@0);
        check(noJump && [noJump[@"startBms"] intValue]==0 && ![noJump[@"dj"][@"vocalRelay"] boolValue],
              "a single or overlapping marker or an earlier phrase blocks the late jump");
        SGDJChooseOccurrence(nil,nil,nil,nil);
        NSDictionary *autoNoJump=SGAutoDJPerformancePlanForPreparedEntry(menu,a,b,200,150,194,5,YES,@0);
        check(autoNoJump && [autoNoJump[@"startBms"] intValue]==0 && ![autoNoJump[@"dj"][@"vocalRelay"] boolValue],
              "automatic respects uncertain lyric timings and early ad-libs before the picker opens");
        SGDJChooseOccurrence(@"Vocal Handoff",a,@"one",@"A");
    }
    testLyrics=@{keyA:@[@{@"start":@178,@"end":@189.62,@"weight":@1}],
                 keyB:@[@{@"start":@0,@"end":@8,@"weight":@1},@{@"start":@20.84,@"end":@22.14,@"weight":@1}]};
    NSDictionary *pickup=SGAutoDJPerformancePlan(menu,a,b,200,150,194,5,YES);
    check(pickup && [pickup[@"startBms"] intValue]==0 && ![pickup[@"dj"][@"vocalRelay"] boolValue],
          "a singer at zero is not skipped in search of a later line");
    testLyrics=nil;
    SGDJChooseOccurrence(@"Long Blend",a,@"one",@"A");
    NSDictionary *longPlan=SGAutoDJPerformancePlan(menu,a,b,200,150,194,5,YES);
    check([longPlan[@"matchedPreference"] isEqual:@"Long Blend"] &&
          [longPlan[@"renderDurationSeconds"] doubleValue]>=20. &&
          [longPlan[@"renderDurationSeconds"] doubleValue]<=32.,"manual long blend from a short tempo change");
    check(![longPlan[@"isBeatmatched"] boolValue] && [longPlan[@"speedB"] isEqual:@1],"no fake alignment or carryover on B");
    check(SGDJExpireOccurrence(b,@"two",@"B") && [SGDJProfile()[@"style"] isEqual:@"Automatic"],"one choice expires at B");
    for (NSNumber *ratio in @[@1.034,@1.,@1.006]) {
        double tempo=180./ratio.doubleValue;
        int len=(int)llround(3840000./tempo);
        NSData *source=overlap(@{@3:@(60000-len),@4:@0,@5:@(len),@6:@1,@7:@(1./ratio.doubleValue),
            @8:@8,@9:@1,@10:a,@11:b,@16:@(tempo),@17:@90});
        NSData *choices=response(@[transition(source,@[computedPreset(preset(2,3),1)],1.)]);
        NSDictionary *clock=SGAutoDJPerformancePlan(choices,a,b,62.87,165,59.8,12,YES);
        check(clock && [clock[@"renderDurationSeconds"] doubleValue]>=19.95 &&
              [clock[@"speedB"] doubleValue]==1. &&
              (ratio.doubleValue>1.02 ? (![clock[@"isBeatmatched"] boolValue] &&
                  [clock[@"speedA"] doubleValue]==1. && ![clock[@"mixBeatSeconds"] doubleValue]) :
                  [clock[@"isBeatmatched"] boolValue]),
              "short half-time track keeps a long source-rate mix if its clocks can miss a beat");
    }
    NSMutableArray *tags=[NSMutableArray array];
    for (int j=0;j<6;j++) [tags addObject:@{@"start":@(2.5*j),@"end":@(2.5*j+2.5),
        @"density":@(j<4?.27:.54),@"weight":@.5}];
    testLyrics=@{keyB:tags};
    NSDictionary *tagsPlan=SGAutoDJPerformancePlan(answerMenu,a,b,200,150,194,5,YES);
    check([tagsPlan[@"dj"][@"sparsePickup"] doubleValue]==10. && ![tagsPlan[@"dj"][@"gapInBoth"] boolValue],
          "a sequence of short lines before a verse can be supported without declaring a vocal gap");
    NSData *tagSource=overlap(@{@3:@38000,@4:@0,@5:@22000,@6:@1,@7:@1,@8:@8,@9:@1,
        @10:a,@11:b,@16:@174.16,@17:@90});
    NSData *tagMenu=response(@[transition(tagSource,@[computedPreset(preset(2,3),1)],1.)]);
    NSDictionary *sparse=SGAutoDJPerformancePlan(tagMenu,a,b,62.87,165,60.72,12,YES);
    double barPeriod=480./174.16;
    check([sparse[@"dj"][@"sparsePickup"] doubleValue]==10. &&
        fabs([sparse[@"durationMs"] doubleValue]-27000.)<=barPeriod*500.+.5 &&
        fabs(([sparse[@"startAms"] doubleValue]+[sparse[@"durationMs"] doubleValue])*.001-60.718)<.002 &&
        [sparse[@"startBms"] integerValue]==0 && [sparse[@"dj"][@"gainHandoff"] doubleValue]<=.40,
        "sparse tags give B an early bed and a separate exchange before the sustained line");
    double pos=11.673;
    double safeFloor=SGDJWindowSearchFloor(pos,YES,NO);
    NSDictionary *tight=SGAutoDJPerformancePlan(tagMenu,a,b,62.87,165,56.61,safeFloor,YES);
    check(tight && [tight[@"startAms"] doubleValue]*.001-pos>=19.39 &&
        [tight[@"durationMs"] integerValue]>=20000 && [tight[@"durationMs"] integerValue]<27000,
        "a staged queue edit chooses a slightly shorter usable blend instead of losing a late 27-second cue");
    check(fabs(remainder([tight[@"startAms"] doubleValue]*.001+10.,barPeriod))<.002 &&
          ![tight[@"isBeatmatched"] boolValue] && [tight[@"startBms"] integerValue]==0 &&
          fabs(([tight[@"startAms"] doubleValue]+[tight[@"durationMs"] doubleValue])*.001-56.608)<.002,
          "the estimated rap cadence may align the first sustained B line, without claiming beat sync or trimming A");
    check(SGDJWindowSearchFloor(pos,YES,YES)==pos && SGDJWindowSearchFloor(pos,NO,NO)==pos,
        "a direct recommendation does not lose the first available long phrase");
    tags[2]=@{@"start":@5,@"end":@7.5,@"density":@.75,@"weight":@.5};
    NSDictionary *middleLead=SGAutoDJPerformancePlan(answerMenu,a,b,200,150,194,5,YES);
    check(middleLead && ![middleLead[@"dj"][@"sparsePickup"] doubleValue],"a full line in the intro keeps protection");
    testLyrics=nil;
    SGDJChooseOccurrence(@"Automatic",a,@"one",@"A");
    // A previously prepared recommendation can start several bars away
    // from the first cue offered in a new menu. Keep it only if it fits.
    testLyrics=@{keyB:@[@{@"start":@35,@"end":@39,@"weight":@1}]};
    NSDictionary *held=SGAutoDJPerformancePlanForPreparedEntry(menu,a,b,200,150,194,5,YES,@4450);
    check([held[@"startBms"] isEqual:@4450] && [held[@"renderDurationSeconds"] doubleValue]>=19.99,
          "a silent instrumental run-in keeps the already prepared clock");
    NSDictionary *plain=SGAutoDJPerformancePlan(menu,a,b,200,150,194,5,YES);
    for (NSNumber *bad in @[@(-50),@.5,@(NAN),@(INFINITY),@36000,@500000])
        check([SGAutoDJPerformancePlanForPreparedEntry(menu,a,b,200,150,194,5,YES,bad)[@"recipe"]
            isEqual:plain[@"recipe"]],"only integral, finite, bounded entry times may influence the plan");
    NSData *phaseCue=overlap(@{@3:@188000,@4:@0,@5:@8000,@6:@1,@7:@1,@8:@4,@9:@YES,
                               @10:a,@11:b,@16:@120,@17:@120});
    NSData *phaseMenu=response(@[transition(phaseCue,@[computedPreset(preset(2,3),1)],1)]);
    NSDictionary *locked=SGAutoDJPerformancePlanForPreparedEntry(phaseMenu,a,b,200,150,194,5,YES,@6000);
    NSDictionary *between=SGAutoDJPerformancePlanForPreparedEntry(phaseMenu,a,b,200,150,194,5,YES,@6750);
    check([locked[@"isBeatmatched"] boolValue] && [locked[@"startBms"] isEqual:@6000] &&
          [between[@"startBms"] isEqual:@0],"preserve full bars only on a beatmatched entrance");
    // A prepared downbeat can keep the next player's clock when two
    // singers finish/start adjacent lines. Running a verse or a first
    // vocal through the crossover without a reply cannot earn that credit.
    {
        NSArray *front=@[@{@"start":@161.,@"end":@171.,@"density":@.42,@"weight":@.5},
                         @{@"start":@171.,@"end":@176.,@"density":@.5,@"weight":@.5},
                         @{@"start":@176.,@"end":@180.,@"density":@.5,@"weight":@.5},
                         @{@"start":@180.,@"end":@184.,@"density":@.65,@"weight":@.5},
                         @{@"start":@184.,@"end":@188.,@"density":@.51,@"weight":@.5}];
        NSMutableArray *back=[NSMutableArray array];
        for (int j=0;j<6;j++) [back addObject:@{@"start":@(14.21+3.*j),
            @"end":@(16.95+3.*j),@"weight":@.5,@"density":@.48}];
        testLyrics=@{keyA:front,keyB:back};
        NSDictionary *reply=SGAutoDJPerformancePlanForPreparedEntry(phaseMenu,a,b,200,150,194,5,YES,@8000);
        NSDictionary *v=reply[@"dj"];
        check([reply[@"startBms"] isEqual:@8000] && [reply[@"isBeatmatched"] boolValue] &&
              [v[@"denseExchange"] boolValue] && [v[@"smoothEQ"] boolValue] &&
              fabs([v[@"verseExchange"] doubleValue]-12.)<.002 &&
              fabs([v[@"gridAnswer"] doubleValue]-12.21)<.002,
              "a prepared downbeat can carry a measured reply on two independently shaped leads");
        NSDictionary *off=SGAutoDJPerformancePlanForPreparedEntry(phaseMenu,a,b,200,150,194,5,YES,@8250);
        check(![off[@"startBms"] isEqual:@8250],"a measured reply cannot move the deck off the grid");
        [back replaceObjectAtIndex:2 withObject:@{@"start":@20.65,@"end":@22.95,@"weight":@.5,@"density":@.48}];
        NSDictionary *unrelated=SGAutoDJPerformancePlanForPreparedEntry(phaseMenu,a,b,200,150,194,5,YES,@8000);
        check(![unrelated[@"startBms"] isEqual:@8000],
              "a distant line cannot excuse a collision in the prepared pair");
    }
    // Playback has already reserved a place twelve seconds into a verse.
    // Do not play its partial word or reset the following source clock.
    NSMutableArray *rapping=[NSMutableArray array];
    for (int k=0;k<10;k++) [rapping addObject:@{@"start":@(.35+3.5*k),
        @"end":@(.35+3.5*(k+1)),@"weight":@.5,@"density":@.5}];
    NSArray *knownA=@[@{@"start":@165.,@"end":@191.4,@"weight":@.5,@"density":@.5}];
    testLyrics=@{keyA:knownA,keyB:rapping};
    NSDictionary *onGrid=SGAutoDJPerformancePlanForPreparedEntry(phaseMenu,a,b,200,150,194,5,YES,@12000);
    check([onGrid[@"startBms"] isEqual:@12000] && [onGrid[@"isBeatmatched"] boolValue] &&
          fabs([onGrid[@"dj"][@"preparedPickupDelay"] doubleValue]-2.35)<.001 &&
          [onGrid[@"renderDurationSeconds"] doubleValue]-2.35>=18.,
          "reserve the original downbeat, hide a partial phrase, keep a long musical bed");
    unsigned gainSegments=0;
    for (NSArray *ch in fields(recipeFieldsFor(onGrid)[1][2])) {
        int band=[ch[0] intValue];
        if (band!=6 && band!=7) continue;
        NSArray *segments=fields(ch[2]);
        if (segments.count!=2) { check(NO,"both decks must have two intervals"); continue; }
        NSArray *before=automationPoints(segments[0][2]),*after=automationPoints(segments[1][2]);
        double initial=band==6 ? 1. : 0.;
        check(before.count==4 && after.count>=9 && [before[0][1][1] doubleValue]==initial &&
              [before[1][1][1] doubleValue]==initial && [after[0][1][1] doubleValue]==initial &&
              [before[2][1] doubleValue]==0. && [before[3][1] isEqual:after[after.count-2][1]] &&
              fabs([before[3][1] doubleValue]*[onGrid[@"renderDurationSeconds"] doubleValue]-2.35)<.001 &&
              [after.lastObject[1] doubleValue]==1. && [after[after.count-3][1][1] doubleValue]==1.-initial,
              "A alone before the first whole line, then a continuous transition ending with B alone");
        gainSegments++;
    }
    check(gainSegments==2,"both delays are in the serialized recipe");
    NSDictionary *offGrid=SGAutoDJPerformancePlanForPreparedEntry(phaseMenu,a,b,200,150,194,5,YES,@12550);
    check(![offGrid[@"dj"][@"preparedPickupDelay"] doubleValue] && [offGrid[@"startBms"] isEqual:@0],
          "do not manufacture an off-beat delayed entrance");
    for (int skip=0;skip<4;++skip) {
        NSMutableArray *invalid=[rapping mutableCopy];
        if (skip==0) [invalid removeObjectAtIndex:1];
        if (skip==1) [invalid removeObjectAtIndex:4];
        if (skip==2) [invalid removeObjectAtIndex:0];
        if (skip==3) [invalid addObject:@{@"start":@13,@"end":@15,@"weight":@.5,@"density":@.5}];
        testLyrics=@{keyA:knownA,keyB:invalid};
        NSDictionary *reject=SGAutoDJPerformancePlanForPreparedEntry(phaseMenu,a,b,200,150,194,5,YES,@12000);
        check(![reject[@"dj"][@"preparedPickupDelay"] doubleValue] && [reject[@"startBms"] isEqual:@0],
              "keep an intro or pickup and reject rests, missing answers and overlapping layers");
    }
    // Both verses continue. The prepared source starts inside a line,
    // and a lower syllable count on a long note should not bury the reply.
    {
        NSMutableArray *front=[NSMutableArray array], *back=[NSMutableArray array];
        double ax[]={160.34,164.19,167.93,171.68,175.41,179.26,183.15,186.86,190.82,192.85};
        double ay[]={.31,.32,.43,.32,.31,.36,.43,.35,.30};
        double bx[]={.36,4.28,8.23,10.36,15.66,19.50,23.23,27.47,29.98,34.05,37.77,41.1,46.88};
        double by[]={.46,.35,.47,.30,.42,.38,.24,.40,.34,.27,.24,.42};
        for(unsigned k=0;k<sizeof(ay)/sizeof(*ay);++k)
            [front addObject:@{@"start":@(ax[k]),@"end":@(ax[k+1]),@"density":@(ay[k]),@"weight":@.5}];
        for(unsigned k=0;k<sizeof(by)/sizeof(*by);++k)
            [back addObject:@{@"start":@(bx[k]),@"end":@(bx[k+1]),@"density":@(by[k]),@"weight":@.5}];
        testLyrics=@{keyA:front,keyB:back};
        NSData *freeLine=overlap(@{@3:@192667,@4:@21167,@5:@3779,@8:@0,@9:@NO,@10:a,@11:b,@16:@127,@17:@126});
        NSData *twoVerses=response(@[transition(freeLine,@[computedPreset(preset(2,1),.8)],1)]);
        NSDictionary *turn=SGAutoDJPerformancePlanForPreparedEntry(twoVerses,a,b,200,150,194.559,5,YES,@21167);
        double at=[turn[@"dj"][@"verseExchange"] doubleValue];
        check([turn[@"startBms"] intValue]==21167 &&
              fabs([turn[@"dj"][@"preparedPickupDelay"] doubleValue]-2.063)<.001 &&
              [turn[@"dj"][@"denseExchange"] boolValue] &&
              fabs(at+21.167-34.05)<.04 && fabs([turn[@"startAms"] doubleValue]*.001+at-183.15)<.04 &&
              [turn[@"startAms"] intValue]+[turn[@"durationMs"] intValue]==194557,
              "align the sustained reply after a protected pickup without changing B's clock or cutting A");
    }
    // A held pickup can be a few frames ahead of the last consonant.
    // On a shared grid only the lead bands get independent endpoints.
    // A word clearly in progress cannot be used as that answer.
    {
        NSArray *front=@[@{@"start":@164.,@"end":@170.,@"density":@.35,@"weight":@.5},
                         @{@"start":@170.,@"end":@174.,@"density":@.36,@"weight":@.5},
                         @{@"start":@174.,@"end":@180.,@"density":@.31,@"weight":@.5},
                         @{@"start":@180.,@"end":@186.,@"density":@.35,@"weight":@.5},
                         @{@"start":@186.,@"end":@192.,@"density":@.22,@"weight":@.5}];
        for (NSNumber *boundary in @[@11.938,@11.72]) {
            NSArray *back=@[@{@"start":@6.,@"end":boundary,@"density":@.33,@"weight":@.5},
                            @{@"start":boundary,@"end":@17.,@"density":@.27,@"weight":@.5},
                            @{@"start":@17.,@"end":@22.,@"density":@.23,@"weight":@.5}];
            testLyrics=@{keyA:front,keyB:back};
            NSDictionary *turn=SGAutoDJPerformancePlanForPreparedEntry(phaseMenu,a,b,200,150,194,5,YES,@0);
            NSDictionary *d=turn[@"dj"];
            BOOL near=[boundary doubleValue]>11.9;
            check([turn[@"isBeatmatched"] boolValue] && [turn[@"startBms"] isEqual:@0] &&
                  [turn[@"startAms"] isEqual:@168000] &&
                  (near ? ([d[@"denseExchange"] boolValue] && fabs([d[@"gridAnswer"] doubleValue]-11.938)<.002 &&
                           fabs([d[@"verseExchange"] doubleValue]-12.)<.002) : ![d[@"gridAnswer"] doubleValue]),
                  "use a near-coincident sustained pickup only at confirmed adjacent phrase edges");
        }
    }
    // With no common meter, a later whole answer can be brought forward
    // by lengthening the introduction without changing either source rate.
    {
        NSData *freeLine=overlap(@{@3:@189000,@4:@0,@5:@5000,@8:@0,@9:@NO,@10:a,@11:b,@16:@180,@17:@126});
        NSData *song=response(@[transition(freeLine,@[computedPreset(preset(2,1),.8)],1)]);
        NSArray *front=@[@{@"start":@173.4,@"end":@178.8,@"density":@.26,@"weight":@.5},
                         @{@"start":@178.8,@"end":@184.53,@"density":@.244,@"weight":@.5},
                         @{@"start":@184.53,@"end":@189.,@"density":@.402,@"weight":@.5}];
        for (NSNumber *end in @[@13.44,@11.5]) {
            NSArray *back=@[@{@"start":@1.74,@"end":@5.8,@"density":@.296,@"weight":@.5},
                            @{@"start":@5.8,@"end":@9.48,@"density":@.272,@"weight":@.5},
                            @{@"start":@9.48,@"end":end,@"density":@.354,@"weight":@.5},
                            @{@"start":@13.44,@"end":@17.99,@"density":@.176,@"weight":@.5},
                            @{@"start":@17.99,@"end":@25.,@"density":@.276,@"weight":@.5}];
            testLyrics=@{keyA:front,keyB:back};
            NSDictionary *turn=SGAutoDJPerformancePlanForPreparedEntry(song,a,b,200,150,194,5,YES,@0);
            BOOL continuous=[end doubleValue]>13.;
            check([turn[@"startBms"] isEqual:@0] && ![turn[@"isBeatmatched"] boolValue] &&
                  [turn[@"startAms"] integerValue]+[turn[@"durationMs"] integerValue]==193998 &&
                  (continuous ? ([turn[@"dj"][@"denseExchange"] boolValue] &&
                    fabs([turn[@"dj"][@"verseExchange"] doubleValue]-13.415)<.01 &&
                    [turn[@"durationMs"] intValue]>22800) : ![turn[@"dj"][@"verseExchange"] doubleValue]),
                  "extend a continuous sustained reply only with reliable timing on both sides");
        }
    }
    // A sparse, line-only tail can run beyond the already committed
    // native fade. Keep that endpoint exactly and extend the bed only
    // at its leading edge. No measured word or overlapping interval
    // may be discarded to obtain a longer blend.
    {
        NSData *native=overlap(@{@3:@198530,@4:@0,@5:@5000,@8:@0,@9:@NO,@10:a,@11:b,@16:@92,@17:@120});
        NSData *song=response(@[transition(native,@[computedPreset(preset(2,1),.8)],1)]);
        NSArray *reply=@[@{@"start":@17.37,@"end":@20.13,@"density":@.435,@"weight":@.5},
                         @{@"start":@20.13,@"end":@25.67,@"density":@.144,@"weight":@.5}];
        for (unsigned sample=0; sample<8; ++sample) {
            NSMutableDictionary *ending=[@{@"start":@189.88,@"end":@204.70,@"density":@.027,@"weight":@.5} mutableCopy];
            if (sample==1) ending[@"weight"]=@1.;
            if (sample==2) ending[@"density"]=@.4;
            if (sample==3) ending[@"prominence"]=@.24;
            if (sample==4) ending[@"end"]=@208.;
            NSMutableArray *front=[@[@{@"start":@184.33,@"end":@189.88,@"density":@.144,@"weight":@.5},ending] mutableCopy];
            if (sample==5) [front addObject:@{@"start":@202.9,@"end":@204.3,@"density":@.37,@"weight":@1}];
            testLyrics=@{keyA:front,keyB:reply};
            NSDictionary *answer=SGAutoDJPerformancePlanForPreparedEntry(song,a,b,209,227,
                sample==6 ? 203.3 : 203.53,22,YES,sample==7 ? nil : @0);
            if (!sample) {
                check([answer[@"startBms"] isEqual:@0] && [answer[@"durationMs"] intValue]>=20000 &&
                      [answer[@"startAms"] intValue]+[answer[@"durationMs"] intValue]==203530,
                      "a line-only outro can keep exactly the existing end with a long run-in");
            } else check(!answer,"never reinterpret a measured or unrelated source boundary as a sparse tail");
        }
    }
    // When two verses run through the middle of the blend a short
    // breath can be a better exit than a later overlapping syllable.
    {
        NSArray *front=@[@{@"start":@188.45,@"end":@190.77,@"density":@.517,@"weight":@.5},
                         @{@"start":@191.145,@"end":@193.049,@"density":@.42,@"weight":@.5},
                         @{@"start":@193.49,@"end":@195.557,@"density":@.387,@"weight":@.5},
                         @{@"start":@195.742,@"end":@200.479,@"density":@.169,@"weight":@.5}];
        NSArray *reply=@[@{@"start":@7.08,@"end":@8.73,@"density":@.485,@"weight":@.5},
                         @{@"start":@8.73,@"end":@11.49,@"density":@.29,@"weight":@.5},
                         @{@"start":@11.49,@"end":@13.95,@"density":@.49,@"weight":@.5},
                         @{@"start":@13.95,@"end":@15.90,@"density":@.41,@"weight":@.5}];
        testLyrics=@{keyA:front,keyB:reply};
        NSData *native=overlap(@{@3:@200390,@4:@0,@5:@4800,@8:@0,@9:@NO,@10:a,@11:b,@16:@100,@17:@92});
        NSData *song=response(@[transition(native,@[computedPreset(preset(2,1),.8)],1)]);
        NSDictionary *answer=SGAutoDJPerformancePlanForPreparedEntry(song,a,b,207.586,205.6,205.19,15,YES,@19072);
        check([answer[@"startBms"] isEqual:@0] && [answer[@"dj"][@"denseExchange"] boolValue] &&
              fabs([answer[@"dj"][@"verseExchange"] doubleValue]-11.465)<.005 &&
              [answer[@"startAms"] intValue]+[answer[@"durationMs"] intValue]==205188,
              "leave the breath after the outgoing phrase before the next full answer");
    }
    // In the live recommendation chain, the next transition advanced
    // by the previous difference between prepared and audible B entry.
    // A's line now ends at 184.330 s of source, 203.402 of recipe time.
    // The previously selected B entry remains unchanged on both plans.
    {
        NSData *native=overlap(@{@3:@198530,@4:@0,@5:@5000,@8:@0,@9:@NO,@10:a,@11:b,@16:@92,@17:@120});
        NSData *song=response(@[transition(native,@[computedPreset(preset(2,1),.8)],1)]);
        NSArray *front=@[@{@"start":@159.24,@"end":@164.72,@"density":@.182,@"weight":@.5},
                         @{@"start":@164.72,@"end":@170.17,@"density":@.147,@"weight":@.5},
                         @{@"start":@170.17,@"end":@175.33,@"density":@.194,@"weight":@.5},
                         @{@"start":@175.33,@"end":@177.49,@"density":@.185,@"weight":@.5},
                         @{@"start":@177.49,@"end":@184.33,@"density":@.117,@"weight":@.5},
                         @{@"start":@184.33,@"end":@189.88,@"density":@.144,@"weight":@.5},
                         @{@"start":@189.88,@"end":@204.7,@"density":@.027,@"weight":@.5}];
        NSArray *back=@[@{@"start":@17.37,@"end":@20.13,@"density":@.435,@"weight":@.5},
                        @{@"start":@20.13,@"end":@25.67,@"density":@.144,@"weight":@.5}];
        testLyrics=@{keyA:front,keyB:back};
        NSDictionary *ordinary=SGAutoDJPerformancePlanForPreparedEntry(song,a,b,205.6,227,203.53,24,YES,@0);
        NSDictionary *projected=SGAutoDJPerformancePlanForSourceClock(song,a,b,205.6,227,203.53,24,YES,@0,19.072);
        check([ordinary[@"startBms"] isEqual:@0] && [projected[@"startBms"] isEqual:@0] &&
              [ordinary[@"startAms"] intValue]+[ordinary[@"durationMs"] intValue]==203530 &&
              [projected[@"startAms"] intValue]+[projected[@"durationMs"] intValue]==203407 &&
              [projected[@"durationMs"] intValue]>=20000 && [projected[@"dj"][@"earlierSourceSeconds"] isEqual:@19.072],
              "only project the earlier outgoing vocal edges, never subtract twice from the source");
        check([front.lastObject[@"end"] isEqual:@204.7] && [back.firstObject[@"start"] isEqual:@17.37] &&
              [ordinary[@"recipe"] isEqual:SGAutoDJPerformancePlanForPreparedEntry(song,a,b,205.6,227,203.53,24,YES,@0)[@"recipe"]],
              "a projected clock cannot mutate cached lyrics, future plans or the incoming cue");
        for (NSNumber *bad in @[@(NAN),@(INFINITY),@(-3.),@1.999,@30.1]) {
            NSDictionary *ignored=SGAutoDJPerformancePlanForSourceClock(song,a,b,205.6,227,203.53,24,YES,@0,bad.doubleValue);
            check([ordinary[@"recipe"] isEqual:ignored[@"recipe"]] && !ignored[@"dj"][@"earlierSourceSeconds"],
                  "ignore missing, negative, unconfirmed or unbounded phase estimates");
        }
        check(!SGAutoDJPerformancePlanForSourceClock(song,a,b,205.6,227,203.53,174,YES,@0,19.072),
              "an already passed transition cannot be written as if it were still ahead");
    }
    // A sustained eight-second refrain has a reliable end despite its
    // low text density. Let the following phrase answer it and leave B's
    // prepared downbeat intact, including the initial silent interval.
    {
        double ax[]={165.35,173.35,181.70,186.,191.19,194.,197.65};
        double ay[]={.30,.192,.326,.116,.356,.164};
        double bx[]={.27,3.25,8.14,12.,15.96,17.91,19.37,23.34,27.79,32.11,36.54,40.8};
        double by[]={.40,.24,.21,.15,.41,.55,.20,.315,.23,.36,.33};
        NSMutableArray *front=[NSMutableArray array], *back=[NSMutableArray array];
        for (unsigned j=0;j<sizeof(ay)/sizeof(*ay);++j)
            [front addObject:@{@"start":@(ax[j]),@"end":@(ax[j+1]),@"weight":@.5,@"density":@(ay[j])}];
        for (unsigned j=0;j<sizeof(by)/sizeof(*by);++j)
            [back addObject:@{@"start":@(bx[j]),@"end":@(bx[j+1]),@"weight":@.5,@"density":@(by[j])}];
        testLyrics=@{keyA:front,keyB:back};
        NSData *freeLine=overlap(@{@3:@189000,@4:@12830,@5:@5000,@8:@0,@9:@NO,@10:a,@11:b,@16:@120,@17:@125});
        NSData *song=response(@[transition(freeLine,@[computedPreset(preset(2,1),.8)],1)]);
        NSDictionary *hold=SGAutoDJPerformancePlanForPreparedEntry(song,a,b,200,150,194,5,YES,@12830);
        check([hold[@"startBms"] isEqual:@12830] &&
              fabs([hold[@"dj"][@"verseExchange"] doubleValue]-10.485)<.025 &&
              [hold[@"dj"][@"denseExchange"] boolValue] &&
              [hold[@"startAms"] integerValue]+[hold[@"durationMs"] integerValue]==193998 &&
              ![hold[@"isBeatmatched"] boolValue],
              "a sustained note can release after the whole line without trimming the prepared start");
    }
    testLyrics=@{keyB:@[@{@"start":@1.1,@"end":@3.7,@"weight":@1}]};
    for (NSNumber *wouldSkip in @[@2670,@4450]) {
        NSDictionary *intact=SGAutoDJPerformancePlanForPreparedEntry(menu,a,b,200,150,194,5,YES,wouldSkip);
        check([intact[@"startBms"] isEqual:@0],"never skip a known pickup or start midway through a word");
    }
    testLyrics=nil;
    check([SGAutoDJPerformancePlanForPreparedEntry(menu,a,b,200,150,194,5,YES,@4450)[@"startBms"] isEqual:@0],
          "unknown lyrics do not justify skipping arbitrary seconds");
    testLyrics=@{keyA:@[@{@"start":@177.5,@"end":@180.85,@"weight":@.5,@"density":@.55},
                        @{@"start":@180.85,@"end":@185,@"weight":@.5,@"density":@.58}],
                 keyB:@[@{@"start":@10.0,@"end":@13.0,@"weight":@.5,@"density":@.56}]};
    NSDictionary *runIn=SGAutoDJPerformancePlan(menu,a,b,200,150,194,5,YES);
    check(fabs([runIn[@"dj"][@"verseExchange"] doubleValue]-10.)<.04 &&
          [runIn[@"durationMs"] intValue]>22500 && [runIn[@"startBms"] isEqual:@0] &&
          [runIn[@"startAms"] intValue]+[runIn[@"durationMs"] intValue]==193998,
          "a long run-in aligns the first response to the end of the preceding line");
    // A short sung tag over a large tempo change can land on the last
    // syllable of an extra repeat. Keep the last complete phrase instead.
    NSData *shortTagMenu=response(@[transition(overlap(@{@3:@192000,@4:@0,@5:@8000,@8:@0,@9:@NO,
        @10:a,@11:b,@16:@90,@17:@120}),@[computedPreset(preset(2,1),.8)],1)]);
    NSArray *repeatA=@[@{@"start":@178,@"end":@182.3,@"weight":@.5,@"density":@.19},
                       @{@"start":@182.3,@"end":@186.14,@"weight":@.5,@"density":@.36}];
    NSArray *tagB=@[@{@"start":@11.54,@"end":@13,@"weight":@.5,@"density":@.14}];
    testLyrics=@{keyA:repeatA,keyB:tagB};
    NSDictionary *tagAnswer=SGAutoDJPerformancePlan(shortTagMenu,a,b,200,150,194,5,YES);
    check(fabs([tagAnswer[@"dj"][@"verseExchange"] doubleValue]-11.54)<.045 &&
          [tagAnswer[@"startBms"] intValue]==0 && [tagAnswer[@"durationMs"] intValue]>=23000 &&
          [tagAnswer[@"startAms"] intValue]+[tagAnswer[@"durationMs"] intValue]==193998,
          "an isolated short hook gets room for the whole answer without losing either endpoint");
    testLyrics=@{keyA:repeatA,keyB:[tagB arrayByAddingObject:
        @{@"start":@13.2,@"end":@15.6,@"weight":@.5,@"density":@.15}]};
    NSDictionary *tagFollow=SGAutoDJPerformancePlan(shortTagMenu,a,b,200,150,194,5,YES);
    check(![tagFollow[@"dj"][@"verseExchange"] doubleValue],
          "a continuing verse is not mistaken for an isolated tag");
    // A short answer initially lands 1.5 seconds before a line ending.
    // Start with a free 22 s blend and verify the edit stays >20 s.
    NSArray *answerA=@[@{@"start":@177.5,@"end":@183.5,@"weight":@.5,@"density":@.315},
        @{@"start":@183.5,@"end":@189.3,@"weight":@.5,@"density":@.36}];
    testLyrics=@{keyA:answerA,keyB:@[@{@"start":@10,@"end":@11.1,@"weight":@.5,@"density":@.37}]};
    NSData *replyCue=overlap(@{@3:@196000,@4:@0,@5:@4000,@8:@0,@9:@NO,@10:a,@11:b,@16:@120,@17:@120});
    NSData *replyMenu=response(@[transition(replyCue,@[computedPreset(preset(2,1),.8)],1)]);
    NSDictionary *singleReply=SGAutoDJPerformancePlan(replyMenu,a,b,200,150,194,5,YES);
    check([singleReply[@"durationMs"] intValue]>=20000 &&
          [singleReply[@"startAms"] intValue]+[singleReply[@"durationMs"] intValue]==193998 &&
          [singleReply[@"startBms"] intValue]==0 &&
          fabs([singleReply[@"dj"][@"verseExchange"] doubleValue]-10.)<.04 &&
          fabs([singleReply[@"startAms"] doubleValue]*.001+10.-183.55)<.04,
          "a short first response comes after a full A line while preserving both ends");
    testLyrics=@{keyA:answerA,keyB:@[@{@"start":@10,@"end":@11.1,@"weight":@.5,@"density":@.37},
        @{@"start":@11.1,@"end":@14.7,@"weight":@.5,@"density":@.38}]};
    NSDictionary *notReply=SGAutoDJPerformancePlan(replyMenu,a,b,200,150,194,5,YES);
    check(notReply && ![notReply[@"dj"][@"verseExchange"] doubleValue],
          "an isolated-response edit cannot cut into a continuing B verse");
    testLyrics=nil;
    uint32_t seed=412903;
    unsigned total=0;
    for (unsigned i=0;i<640;i++) @autoreleasepool {
        seed=1664525u*seed+1013904223u;
        double bpm=76+seed%100, seconds=100+((seed>>9)%201), bound=seconds-2-((seed>>18)%14);
        BOOL grid=(i%3)==0, wide=(i%3)==1;
        int duration=grid || wide ? (int)llround(960000./bpm) : 5000;
        double other=grid ? bpm : wide ? bpm*1.08 : (i%2 ? 86 : 152);
        NSData *cue=overlap(@{@3:@((int)(seconds*1000.)-duration),@4:@0,@5:@(duration),
            @6:@1,@7:@(wide ? 1.08 : 1.),@8:@(grid || wide ? 4 : 0),@9:@(grid || wide),
            @10:a,@11:b,@16:@(bpm),@17:@(other)});
        NSData *wire=response(@[transition(cue,@[computedPreset(preset(2,grid||wide ? 3 : 1),.8)],1)]);
        NSDictionary *r=SGAutoDJPerformancePlan(wire,a,b,seconds,180,bound,20,YES);
        double span=[r[@"renderDurationSeconds"] doubleValue];
        if (r) ++total;
        check(r && span>=11.9 && span<=32.01,"valid material offers an audible-length window");
        check([r[@"startAms"] doubleValue]/1000.+span<=bound+.0005 &&
            [r[@"incomingEndSourceSeconds"] doubleValue]<=180. && [r[@"startAms"] intValue]>=22000,
            "each window fits the actual position and both sources");
        check([r[@"speedB"] isEqual:@1] && fabs([r[@"speedA"] doubleValue]-1.)<=.035,
            "neither large speed changes nor residual pitch");
        check([r[@"isBeatmatched"] boolValue]==grid && (!grid || ([r[@"durationBars"] intValue]%4==0 &&
            [r[@"mixBeatSeconds"] doubleValue]>.29)),"only aligned four-bar phrases claim a grid");
    }
    fprintf(stderr,"Performance windows: %u / 640 accepted pairs\n",total);
    // All menu entries over the same generated material. Endpoints are
    // independent of the musical score; delivery and phase vary per pair.
    unsigned evaluated=0;
    for (int scenario=0;scenario<10;scenario++) @autoreleasepool {
        double bpm=78+scenario*11, tick=60./bpm;
        NSMutableArray *aRows=[NSMutableArray array], *bRows=[NSMutableArray array];
        double cadence=1.65+scenario*.171;
        for (double t=147.;t<203.;t+=cadence)
            [aRows addObject:@{@"start":@(t),@"end":@(t+cadence-(scenario%3)*.12),
                @"density":@(scenario/10.),@"weight":scenario%2 ? @.5 : @1}];
        for (double t=(scenario%4)*4.07;t<54.;t+=2.83)
            [bRows addObject:@{@"start":@(t),@"end":@(t+2.38),@"weight":@1,@"prominence":@(1.-scenario/10.)}];
        testLyrics=@{keyA:aRows,keyB:bRows};
        BOOL grid=(scenario%2)==0;
        int length=grid ? (int)llround(tick*16000.) : 5000;
        NSData *source=overlap(@{@3:@(198000-length),@4:@6200,@5:@(length),@6:@1,@7:@1,
            @8:@(grid ? 4 : 0),@9:@(grid),@10:a,@11:b,@16:@(bpm),@17:@(grid ? bpm : 240.-bpm)});
        NSData *choices=response(@[transition(source,@[computedPreset(preset(2,grid ? 3 : 1),1)],1.)]);
        for (NSString *name in SGDJStyles()) @autoreleasepool {
            SGDJChooseOccurrence(name,a,@"u1",@"live");
            NSDictionary *r=SGAutoDJPerformancePlan(choices,a,b,205,180,196.25,10,YES);
            double entry=[r[@"startBms"] doubleValue]*.001;
            double endA=([r[@"startAms"] doubleValue]+[r[@"durationMs"] doubleValue])*.001;
            double seconds=[r[@"renderDurationSeconds"] doubleValue];
            BOOL clean=YES;
            for (NSDictionary *line in aRows) if (endA>[line[@"start"] doubleValue]+.036 &&
                endA<[line[@"end"] doubleValue]-.036) clean=NO;
            for (NSDictionary *line in bRows) if (entry>[line[@"start"] doubleValue]+.036 &&
                entry<[line[@"end"] doubleValue]-.036) clean=NO;
            check(r && seconds>=11.95 && endA<=196.251 && clean,"each style respects the selected phrase endpoints");
            NSMutableDictionary *ready=[r mutableCopy];
            ready[@"nativeOutgoingCueReadback"]=@YES;
            ready[@"nativeRateA"]=r[@"speedA"];
            if (![name isEqual:@"Automatic"])
                check([SGDJPlayableStyle(ready,SGDJPairProfile(a,b),NO) isEqual:name],
                    "an explicit style is playable on the resulting confirmed pair");
            if ([name isEqual:@"Long Blend"] || [name isEqual:@"Extended Mashup"])
                check(seconds>=19.999,"long styles maintain a sustained handoff");
            SGDJExpireOccurrence(b,@"u2",@"next");
            check([SGDJProfile()[@"style"] isEqual:@"Automatic"],"all one-shot styles expire after promotion");
            if (r && clean) ++evaluated;
        }
    }
    testLyrics=nil;
    fprintf(stderr,"Timed phrase/style matrix: %u / 230 clean windows\n",evaluated);
}

static void checkLoadedSource(void) {
    NSArray *key=@[@"A",@"slot",@"session",@"playback",@"context"];
    NSDictionary *window=SGDJRememberSourceWindow(nil,key,184275,22000,224.987);
    double cap=SGDJBoundSourceWindow(window,key,224.987,221.957);
    check(fabs(cap-206.277)<.00001,"a new queue entry cannot extend the loaded outgoing source by 15.68 s");
    check(SGDJBoundSourceWindow(window,key,224.987,195.)==195.,"retain a shorter envelope for a new next track");
    check(SGDJBoundSourceWindow(window,key,227.,221.957)==221.957,"relinked source requires fresh evidence");
    for (int n=0;n<5;n++) {
        NSMutableArray *different=[key mutableCopy];different[n]=@"different";
        check(SGDJBoundSourceWindow(window,different,224.987,221.957)==221.957,
            "a new occurrence of the same recording never inherits a loaded stop");
        different[n]=@"";
        check(!SGDJRememberSourceWindow(nil,different,184275,22000,224.987),"incomplete identities cannot cap another cue");
    }
    check(!SGDJRememberSourceWindow(nil,key,NAN,20000,224.987) &&
          !SGDJRememberSourceWindow(nil,key,220000,22000,224.987) &&
          !SGDJRememberSourceWindow(nil,key,50000,INFINITY,224.987),"invalid observations never move a cue");
    NSDictionary *shortened=SGDJRememberSourceWindow(window,key,169000,22000,224.987);
    check([shortened[@"end"] doubleValue]==191. && SGDJRememberSourceWindow(shortened,key,180000,22000,224.987)==shortened,
          "multiple queue edits keep the earliest confirmed end");
    NSDictionary *brief=SGDJRememberSourceWindow(nil,key,36608,20000,62.87);
    check(fabs(SGDJBoundSourceWindow(brief,key,62.87,60.72)-56.61)<.0001,"a short song keeps its first clock");
}

int main(int argc, const char **argv) {
 if (argc > 1 && ![NSFileManager.defaultManager changeCurrentDirectoryPath:@(argv[1])]) {
     fprintf(stderr, "Cannot open streaming fixture directory\n");
     return 2;
 }
 @autoreleasepool { checkLongOverlap(); checkClubTempoSource(); checkClubTiming(); checkPerformanceWindows(); checkLoadedSource(); }
 int rc=baseline_streaming_main();if(rc)return rc;@autoreleasepool{
 NSData *realReplay=[NSData dataWithContentsOfFile:@"fixtures/typed-search-de-native-analysis.pb"];
 check(realReplay.length==8742,"real typed-Search D-to-E GetComputedTransitions fixture loads intact");
 NSDictionary *realDENil=SGAutoDJStreamingDJPlan(realReplay,
     @"spotify:track:2kn0fLwt9QRorHuGdmk6ze",@"spotify:track:3J31Ng3dKKJ6sEHDtV9hSp",
     284.466,173.117,0,5,UINT64_C(9354465157799186620),NULL);
 NSDictionary *realDE=realDENil;
 NSData *realBCReplay=[NSData dataWithContentsOfFile:@"fixtures/typed-search-bc-readonly-replay.pb"];
 NSDictionary *bcAudit=nil;NSString *bcAuditFailure=nil;uint64_t bcSeed=0;
 NSData *bcSeedBytes=[[@[@"spotify:track:3DrkYwyu8QqZQ05r2gGqHi",@"spotify:track:03JZr55j9bIj1d2RQJ7Yq9"]componentsJoinedByString:@"\n"]dataUsingEncoding:NSUTF8StringEncoding];
 SGAutoDJSeedUTF8(bcSeedBytes.bytes,bcSeedBytes.length,&bcSeed);
 NSDictionary *bcReplayPlan=SGAutoDJStreamingDJPlanWithCandidateAudit(realBCReplay,
     @"spotify:track:3DrkYwyu8QqZQ05r2gGqHi",@"spotify:track:03JZr55j9bIj1d2RQJ7Yq9",
     147.027,163.647,34.422,5,bcSeed,0,&bcAudit,&bcAuditFailure);
 check(realBCReplay.length==577&&[bcAudit[@"responseSHA256"]isEqual:@"113b777ff9f675d8bf1fd2048b5edf0a5816aeeab8e5606bf7a70c7f0fa30bd8"],
       "read-only B-to-C native replay fixture retains its exact captured response hash");
 NSData *qualityResponse=[NSData dataWithContentsOfFile:@"../../out/heathens-handoff/quality-response.pb"];
 if (qualityResponse) {
 NSString *qualityOut=@"spotify:track:2lTm559tuIvatlT1u0JYG2";
 NSString *qualityIn=@"spotify:track:7COfe3P7KgfwDwIRB8LIDw";
 NSData *qualitySeedBytes=[[@[qualityOut,qualityIn]componentsJoinedByString:@"\n"]dataUsingEncoding:NSUTF8StringEncoding];
 uint64_t qualitySeed=0;SGAutoDJSeedUTF8(qualitySeedBytes.bytes,qualitySeedBytes.length,&qualitySeed);
 NSDictionary *qualityAudit=nil;NSString *qualityError=nil;
 NSDictionary *qualityPlan=SGAutoDJStreamingDJPlanWithCandidateAudit(qualityResponse,
     qualityOut,qualityIn,367.725,185.040,95.23017310142517,5,qualitySeed,0,&qualityAudit,&qualityError);
 BOOL qualitySiblingPair=NO;
 for(NSDictionary *row in qualityAudit[@"longestCandidates"])
     if([row[@"variant"]isEqual:@"native-original"]&&[row[@"startOutgoingSeconds"]doubleValue]==363.055)
         for(NSDictionary *other in qualityAudit[@"longestCandidates"])
             if([other[@"variant"]isEqual:@"native-filter-out"]&&
                [other[@"startOutgoingSeconds"]doubleValue]==363.055&&
                [other[@"durationSeconds"]doubleValue]==4.67)qualitySiblingPair=YES;
 NSData *qualityRecipe=[[NSData alloc]initWithBase64EncodedString:qualityPlan[@"recipe"] options:0];
 fprintf(stderr,"quality fixture seed=%llu chosen=%s recipe=%s bytes=%lu\n",
     (unsigned long long)qualitySeed,[qualityPlan[@"effectVariant"]UTF8String],
     [qualityPlan[@"recipeSHA256"]UTF8String],(unsigned long)qualityRecipe.length);
 check(qualityResponse.length==577&&
       [qualityAudit[@"responseSHA256"]isEqual:@"1c9902a5815225fe4dcf06fb544c5e460be20135240fe009edea01362e2fa568"]&&
       qualitySiblingPair&&qualityPlan&&[qualityPlan[@"effectVariant"]isEqual:@"native-filter-out"]&&
       [qualityPlan[@"technique"]isEqual:@"filter"]&&
       [qualityPlan[@"startAms"]isEqual:@363055]&&[qualityPlan[@"durationMs"]isEqual:@4670]&&
       [qualityPlan[@"outgoingOnlyEffects"]unsignedIntValue]==SGAutoDJEffectFilter&&
       [qualityPlan[@"recipeSHA256"]isEqual:@"c49dc87c9c32da3b9a366373ca60cadce57252bb6384aa52621b4aa5a53c7081"],
       "captured Heathens short pair selects its localized outgoing filter over the clean same-cue preset");
 NSDictionary *qualityRetimedAudit=nil;NSString *qualityRetimedError=nil;
 NSDictionary *qualityRetimed=SGAutoDJStreamingAutoplayRetimedPlan(qualityResponse,
     qualityOut,qualityIn,367.725,185.040,95.23017310142517,5,360.055,qualitySeed,
     &qualityRetimedAudit,&qualityRetimedError);
 NSArray *qualityBaseRecipe=recipeFieldsFor(qualityPlan),*qualityRetimedRecipe=recipeFieldsFor(qualityRetimed);
 NSData *qualityRetimedBytes=[[NSData alloc]initWithBase64EncodedString:qualityRetimed[@"recipe"] options:0];
 fprintf(stderr,"quality retimed chosen=%s recipe=%s bytes=%lu start=%d\n",
     [qualityRetimed[@"effectVariant"]UTF8String],[qualityRetimed[@"recipeSHA256"]UTF8String],
     (unsigned long)qualityRetimedBytes.length,[qualityRetimed[@"startAms"]intValue]);
 check(qualityRetimed&&[qualityRetimed[@"effectVariant"]isEqual:@"native-filter-out"]&&
       [qualityRetimed[@"outgoingOnlyEffects"]unsignedIntValue]==SGAutoDJEffectFilter&&
       [qualityRetimed[@"startAms"]isEqual:@354936]&&[qualityRetimed[@"durationMs"]isEqual:@4670]&&
       qualityBaseRecipe.count>1&&qualityRetimedRecipe.count>1&&
       [qualityBaseRecipe[1][2]isEqual:qualityRetimedRecipe[1][2]],
       "bounded presentation recovery retains the exact outgoing filter preset and native overlap duration");
 } else {
     fprintf(stderr,"Skipping archived device replay: out/heathens-handoff/quality-response.pb is unavailable\n");
 }
 NSDictionary *bcLongManualPreference=SGAutoDJStreamingDJPlan(realBCReplay,
     @"spotify:track:3DrkYwyu8QqZQ05r2gGqHi",@"spotify:track:03JZr55j9bIj1d2RQJ7Yq9",
     147.027,163.647,34.422,12,bcSeed,NULL);
 check([bcLongManualPreference[@"selectionScore"]isEqual:bcReplayPlan[@"selectionScore"]]&&
       [bcLongManualPreference[@"recipeSHA256"]isEqual:bcReplayPlan[@"recipeSHA256"]],
       "changing the hidden manual duration cannot reweight a real nonbeat fallback");
 NSData *poorTempoShortReplay=[NSData dataWithContentsOfFile:@"fixtures/native-analysis-poor-tempo-short-nonbeat-bc.pb"];
 NSDictionary *poorTempoShortPlan=SGAutoDJStreamingAutoplayDJPlan(poorTempoShortReplay,
     @"spotify:track:7BlBVFwvbWvcwNcUarQmjk",@"spotify:track:0k2GOhqsrxDTAbFFSdNJjT",
     201.040,216.320,.36756894588470457,5,UINT64_C(10514520727673188399),NULL);
 NSDictionary *poorTempoDefaultPlan=SGAutoDJStreamingDJPlan(poorTempoShortReplay,
     @"spotify:track:7BlBVFwvbWvcwNcUarQmjk",@"spotify:track:0k2GOhqsrxDTAbFFSdNJjT",
     201.040,216.320,.36756894588470457,5,UINT64_C(10514520727673188399),NULL);
 check(poorTempoShortReplay.length==577&&
       [poorTempoShortPlan[@"nativeResponseSHA256"]isEqual:@"56b5225d3d6598e2a73aff177a1da7f5a87bf4d71a99b81282138b46f85ea588"]&&
       ![poorTempoShortPlan[@"localEchoSubstitutionRequested"]isEqual:@YES]&&
       [poorTempoShortPlan[@"djMixCandidate"]isEqual:@YES]&&
       [poorTempoShortPlan[@"effectVariant"]isEqual:@"native-filter-out"]&&
       [poorTempoShortPlan[@"startAms"]isEqual:@193250]&&[poorTempoShortPlan[@"startBms"]isEqual:@0]&&
       [poorTempoShortPlan[@"durationMs"]isEqual:@5000]&&
       [poorTempoShortPlan[@"recipeSHA256"]isEqual:@"ebd07139662f4087d358f9903a57725f035f838457db2b01e6994d3adbe6fd8d"],
       "exact poor-tempo recommendation replay retains the admitted native filter and its original cue");
 check(poorTempoDefaultPlan&&![poorTempoDefaultPlan[@"localEchoSubstitutionRequested"]isEqual:@YES]&&
       ![poorTempoDefaultPlan[@"effectVariant"]isEqual:@"native-echo-out"],
       "default planner output remains unchanged for non-autoplay contexts such as albums and playlists");
 NSData *compatibleShortReplay=response(@[transition(overlap(@{@3:@10000,@4:@0,@5:@5000,@6:@1,@7:@1,@8:@0,@9:@NO,
     @10:@"spotify:track:7BlBVFwvbWvcwNcUarQmjk",@11:@"spotify:track:0k2GOhqsrxDTAbFFSdNJjT",@16:@92,@17:@94}),
     @[computedPreset(preset(1,1),.5)],.5)]);
 NSDictionary *compatibleShortPlan=SGAutoDJStreamingAutoplayDJPlan(compatibleShortReplay,
     @"spotify:track:7BlBVFwvbWvcwNcUarQmjk",@"spotify:track:0k2GOhqsrxDTAbFFSdNJjT",200,100,0,5,1,NULL);
 check(compatibleShortPlan&&![compatibleShortPlan[@"localEchoSubstitutionRequested"]isEqual:@YES],
       "nearby compatible BPMs in short nonbeat geometry retain the ordinary native choice");
 NSData *halfTimeShortReplay=response(@[transition(overlap(@{@3:@10000,@4:@0,@5:@5000,@6:@1,@7:@1,@8:@0,@9:@NO,
     @10:@"spotify:track:7BlBVFwvbWvcwNcUarQmjk",@11:@"spotify:track:0k2GOhqsrxDTAbFFSdNJjT",@16:@92,@17:@46}),
     @[computedPreset(preset(1,1),.5)],.5)]);
 NSDictionary *halfTimeShortPlan=SGAutoDJStreamingAutoplayDJPlan(halfTimeShortReplay,
     @"spotify:track:7BlBVFwvbWvcwNcUarQmjk",@"spotify:track:0k2GOhqsrxDTAbFFSdNJjT",200,100,0,5,1,NULL);
 check(halfTimeShortPlan&&![halfTimeShortPlan[@"localEchoSubstitutionRequested"]isEqual:@YES],
       "nearby half-time equivalence is treated as tempo compatible, not poor compatibility");
 NSData *unknownTempoShortReplay=response(@[transition(overlap(@{@3:@10000,@4:@0,@5:@5000,@6:@1,@7:@1,@8:@0,@9:@NO,
     @10:@"spotify:track:7BlBVFwvbWvcwNcUarQmjk",@11:@"spotify:track:0k2GOhqsrxDTAbFFSdNJjT",@16:@92,@17:NSNull.null}),
     @[computedPreset(preset(1,1),.5)],.5)]);
 NSDictionary *unknownTempoShortPlan=SGAutoDJStreamingAutoplayDJPlan(unknownTempoShortReplay,
     @"spotify:track:7BlBVFwvbWvcwNcUarQmjk",@"spotify:track:0k2GOhqsrxDTAbFFSdNJjT",200,100,0,5,1,NULL);
 check(unknownTempoShortPlan&&![unknownTempoShortPlan[@"localEchoSubstitutionRequested"]isEqual:@YES],
       "missing incoming BPM evidence cannot authorize local echo substitution");
 NSData *longMismatchedReplay=response(@[transition(overlap(@{@3:@10000,@4:@0,@5:@7000,@6:@1,@7:@1,@8:@0,@9:@NO,
     @10:@"spotify:track:7BlBVFwvbWvcwNcUarQmjk",@11:@"spotify:track:0k2GOhqsrxDTAbFFSdNJjT",@16:@92,@17:@125}),
     @[computedPreset(preset(1,1),.5)],.5)]);
 NSDictionary *longMismatchedPlan=SGAutoDJStreamingAutoplayDJPlan(longMismatchedReplay,
     @"spotify:track:7BlBVFwvbWvcwNcUarQmjk",@"spotify:track:0k2GOhqsrxDTAbFFSdNJjT",200,100,0,5,1,NULL);
 check(longMismatchedPlan&&![longMismatchedPlan[@"localEchoSubstitutionRequested"]isEqual:@YES],
       "a 7-second native geometry remains untouched even when its tempos are incompatible");
 NSData *mixedGeometryReplay=response(@[
     transition(overlap(@{@3:@10000,@4:@0,@5:@5000,@6:@1,@7:@1,@8:@0,@9:@NO,
         @10:@"spotify:track:7BlBVFwvbWvcwNcUarQmjk",@11:@"spotify:track:0k2GOhqsrxDTAbFFSdNJjT",@16:@92,@17:@125}),
         @[computedPreset(preset(1,1),.5)],.5),
     transition(overlap(@{@3:@20000,@4:@0,@5:@7000,@6:@1,@7:@1,@8:@0,@9:@NO,
         @10:@"spotify:track:7BlBVFwvbWvcwNcUarQmjk",@11:@"spotify:track:0k2GOhqsrxDTAbFFSdNJjT",@16:@92,@17:@125}),
         @[computedPreset(preset(1,1),.5)],.5)]);
 NSDictionary *mixedGeometryPlan=SGAutoDJStreamingAutoplayDJPlan(mixedGeometryReplay,
     @"spotify:track:7BlBVFwvbWvcwNcUarQmjk",@"spotify:track:0k2GOhqsrxDTAbFFSdNJjT",200,100,0,5,1,NULL);
 check(mixedGeometryPlan&&![mixedGeometryPlan[@"localEchoSubstitutionRequested"]isEqual:@YES],
       "one longer native option prevents local-echo substitution even when a short option is present");
 check([bcAudit[@"outgoingURI"]isEqual:@"spotify:track:3DrkYwyu8QqZQ05r2gGqHi"]&&
       [bcAudit[@"incomingURI"]isEqual:@"spotify:track:03JZr55j9bIj1d2RQJ7Yq9"]&&
       [bcAudit[@"decodedChoiceCount"]unsignedIntegerValue]>0,
       "decoded candidate audit is bound to the exact replayed recommendation pair");
 check([bcReplayPlan[@"djMixCandidate"]isEqual:@YES]&&[bcReplayPlan[@"technique"]isEqual:@"filter"]&&
       ![bcReplayPlan[@"localEchoSubstitutionRequested"]isEqual:@YES],
       "general planning for Mosquito-to-Jealous-Type uses the native filter without autoplay echo substitution");
 NSArray *bcLongest=bcAudit[@"longestCandidates"];
 BOOL bcSorted=bcLongest.count<=12;double priorDuration=INFINITY;
 for(NSDictionary *row in bcLongest){double duration=[row[@"durationSeconds"]doubleValue];bcSorted=bcSorted&&duration<=priorDuration;priorDuration=duration;
     bcSorted=bcSorted&&row[@"transitionRank"]&&row[@"presetRank"]&&row[@"status"]&&row[@"reason"]&&row[@"startOutgoingSeconds"]&&row[@"startIncomingSeconds"];}
 check(bcSorted,"bounded B-to-C audit preserves longest alternatives with native timing and decision details");
 NSDictionary *reverbOption=nil,*echoOption=nil;
 for(NSDictionary *row in bcLongest){if([row[@"variant"]isEqual:@"native-reverb-out"])reverbOption=row;
     if([row[@"variant"]isEqual:@"native-echo-out"])echoOption=row;}
 check([bcAudit[@"decodedChoiceCount"]unsignedIntegerValue]==23&&bcLongest.count==12&&
       fabs([[bcLongest firstObject][@"durationSeconds"]doubleValue]-2.51)<.001,
       "the longest decoded B-to-C native option is the actual 2.51-second handoff");
 check([reverbOption[@"outgoingOnlyEffects"]unsignedIntValue]==4&&
       [reverbOption[@"effects"]unsignedIntValue]==68&&[reverbOption[@"knownPreset"]boolValue]&&
       [reverbOption[@"reason"]isEqual:@"technique-policy-ineligible"]&&
       [echoOption[@"outgoingOnlyEffects"]unsignedIntValue]==8&&
       [echoOption[@"effects"]unsignedIntValue]==72&&[echoOption[@"knownPreset"]boolValue]&&
       [echoOption[@"reason"]isEqual:@"technique-policy-ineligible"],
       "captured nonbeat reverb and echo options retain exact outgoing-only effect bits and rejection reasons");
#if SG_DRIVER
 NSData *reverbDiscoveryResponse=response(@[transition(overlap(@{@3:@170000,@4:@0,@5:@16000,@6:@1,@7:@1,
     @8:@8,@9:@YES,@10:@"spotify:track:0000000000000000000001",
     @11:@"spotify:track:0000000000000000000002",@16:@120,@17:@120}),
     @[computedPreset(preset(1,3),1)],1)]);
 NSString *reverbDiscoveryError=nil;
 NSDictionary *reverbDiscovery=SGAutoDJStreamingNativeReverbOverBasePlan(reverbDiscoveryResponse,
     @"spotify:track:0000000000000000000001",@"spotify:track:0000000000000000000002",
     200,200,100,5,1,nil,&reverbDiscoveryError);
 NSString *reverbPinError=nil;
 NSDictionary *reverbPinned=reverbDiscovery?
     SGAutoDJStreamingNativeReverbOverBasePlan(reverbDiscoveryResponse,
       @"spotify:track:0000000000000000000001",@"spotify:track:0000000000000000000002",
       200,200,100,5,1,reverbDiscovery[@"recipeSHA256"],&reverbPinError):nil;
 check(reverbDiscovery&&[reverbDiscovery[@"diagnosticDiscoveryOnly"]isEqual:@YES]&&
       [reverbDiscovery[@"readOnlyComparison"]isEqual:@YES]&&
       [reverbDiscovery[@"nativeRecipeApplied"]isEqual:@NO]&&
       [reverbDiscovery[@"effectVariant"]isEqual:@"native-reverb-out"]&&
       [reverbDiscovery[@"effects"]unsignedIntValue]==68&&
       [reverbDiscovery[@"outgoingOnlyEffects"]unsignedIntValue]==4&&
       [reverbDiscovery[@"recipeSHA256"]length]==64&&
       [reverbDiscovery[@"nativeResponseSHA256"]length]==64&&!reverbDiscoveryError.length,
       "read-only public reverb discovery returns its exact response/recipe digests and native variant");
 check(reverbPinned&&![reverbPinned[@"diagnosticDiscoveryOnly"]isEqual:@YES]&&
       [reverbPinned[@"recipeSHA256"]isEqual:reverbDiscovery[@"recipeSHA256"]]&&
       [reverbPinned[@"nativeResponseSHA256"]isEqual:reverbDiscovery[@"nativeResponseSHA256"]]&&
       [reverbPinned[@"effectVariant"]isEqual:@"native-reverb-out"]&&
       !reverbPinError.length,
       "exact recipe pin reselects the discovered native reverb candidate under the same response");
#endif
 NSString *geometryError=nil;
 NSDictionary *geometry=SGAutoDJStreamingStyleAuditionPlan(realBCReplay,
     @"spotify:track:3DrkYwyu8QqZQ05r2gGqHi",@"spotify:track:03JZr55j9bIj1d2RQJ7Yq9",
     147.027,163.647,34.422,5,bcSeed,@"geometry-linear-8s",&geometryError);
 check(geometry&&[geometry[@"dualDeckGeometryExperiment"]isEqual:@YES]&&
       [geometry[@"auditionOnly"]isEqual:@YES]&&[geometry[@"audibleTechniqueClaim"]isEqual:@NO]&&
       [geometry[@"startAms"]isEqual:@139027]&&[geometry[@"startBms"]isEqual:@0]&&
       [geometry[@"durationMs"]isEqual:@8000]&&[geometry[@"volumeStyleID"]isEqual:@1]&&
       [geometry[@"linearGainCurveRenderVerified"]isEqual:@NO]&&!geometryError.length,
       "driver geometry audition extends the exact nonbeat fixture to 8 seconds and stays explicitly unverified");
 NSData *geometryOverlap=nil,*geometryPreset=nil;
 for(NSArray *field in recipeFieldsFor(geometry)){if([field[0]unsignedIntValue]==1&&[field[1]unsignedIntValue]==2)geometryOverlap=field[2];
     if([field[0]unsignedIntValue]==2&&[field[1]unsignedIntValue]==2)geometryPreset=field[2];}
 NSMutableDictionary *geometryWire=[NSMutableDictionary dictionary];
 for(NSArray *field in fields(geometryOverlap))if([field[1]unsignedIntValue]==0&&[field[0]unsignedIntValue]>=3&&[field[0]unsignedIntValue]<=5)
     geometryWire[field[0]]=field[2];
 BOOL volumeStyleOne=NO;
 for(NSArray *field in fields(geometryPreset))if([field[0]unsignedIntValue]==3&&[field[1]unsignedIntValue]==2)
     for(NSArray *styleField in fields(field[2]))if([styleField[0]unsignedIntValue]==1&&[styleField[2]unsignedIntValue]==1)volumeStyleOne=YES;
 check([geometryWire[@3]isEqual:@139027]&&[geometryWire[@4]isEqual:@0]&&
       [geometryWire[@5]isEqual:@8000]&&volumeStyleOne,
       "trial recipe carries the exact earlier A cue, B zero cue, 8-second overlap and native volume style 1");
 NSDictionary *realFallbackEligibility=SGAutoDJStreamingGeometryTrialEligibility(bcReplayPlan);
 check([realFallbackEligibility[@"eligible"]isEqual:@YES]&&
       [realFallbackEligibility[@"branch"]isEqual:@"short-native-filter"],
       "the qualified short filter preserves eligibility for the native-filter geometry audition");
 NSData *nonzeroCueReplay=fixture(@{@3:@180000,@4:@5510,@5:@2510,@6:@1,@7:@1,@8:@0,@9:@NO,
     @10:@"a",@11:@"b",@16:@120,@17:@120});
 NSDictionary *nonzeroGeometry=SGAutoDJStreamingStyleAuditionPlan(nonzeroCueReplay,
     @"a",@"b",200,13.510,100,5,1, @"geometry-linear-8s",NULL);
 NSMutableDictionary *nonzeroWire=[NSMutableDictionary dictionary];
 for(NSArray *field in recipeFieldsFor(nonzeroGeometry))if([field[0]unsignedIntValue]==1&&[field[1]unsignedIntValue]==2)
     for(NSArray *overlapField in fields(field[2]))if([overlapField[1]unsignedIntValue]==0&&
         [overlapField[0]unsignedIntValue]>=3&&[overlapField[0]unsignedIntValue]<=5)
         nonzeroWire[overlapField[0]]=overlapField[2];
 NSDictionary *shortNonzeroGeometry=SGAutoDJStreamingStyleAuditionPlan(nonzeroCueReplay,
     @"a",@"b",200,13.509,100,5,1,@"geometry-linear-8s",NULL);
 check(nonzeroGeometry&&[nonzeroGeometry[@"startAms"]isEqual:@174510]&&
       [nonzeroGeometry[@"startBms"]isEqual:@5510]&&[nonzeroGeometry[@"durationMs"]isEqual:@8000]&&
       fabs([nonzeroGeometry[@"incomingEndSourceSeconds"]doubleValue]-13.510)<.000001&&
       [nonzeroWire[@3]isEqual:@174510]&&[nonzeroWire[@4]isEqual:@5510]&&[nonzeroWire[@5]isEqual:@8000]&&
       !shortNonzeroGeometry,
       "driver geometry preserves a 5.510-second incoming cue, holds A endpoint, and rejects a one-millisecond-short B horizon");
 NSDictionary *tooLate=SGAutoDJStreamingStyleAuditionPlan(realBCReplay,
     @"spotify:track:3DrkYwyu8QqZQ05r2gGqHi",@"spotify:track:03JZr55j9bIj1d2RQJ7Yq9",
     147.027,163.647,127.1,5,bcSeed,@"geometry-linear-8s",NULL);
 NSDictionary *shortIncoming=SGAutoDJStreamingStyleAuditionPlan(realBCReplay,
     @"spotify:track:3DrkYwyu8QqZQ05r2gGqHi",@"spotify:track:03JZr55j9bIj1d2RQJ7Yq9",
     147.027,7.999,34.422,5,bcSeed,@"geometry-linear-8s",NULL);
 check(!tooLate&&!shortIncoming,
       "driver geometry audition fails closed without the 12-second lead or 8-second incoming source bound");
 NSData *shortFilterReplay=[NSData dataWithContentsOfFile:@"fixtures/native-analysis-d-e-short-filter.pb"];
 check(shortFilterReplay.length==577,
       "saved D-to-E short-filter native replay fixture loads");
 NSDictionary *shortFilterPlan=SGAutoDJStreamingDJPlan(shortFilterReplay,
     @"spotify:track:3H6xZgwRZx8McVUJzmMxWe",@"spotify:track:5hAM55vP9ItpfFCjdCLIUk",
     240,153,0,5,1,NULL);
 NSDictionary *shortFilterEligibility=SGAutoDJStreamingGeometryTrialEligibility(shortFilterPlan);
 check([shortFilterPlan[@"nativeResponseSHA256"]isEqual:@"0ab281424029cdf245be980b738388dee2df3aa34b3e02ce0c7e9817372caa2d"],
       "D-to-E eligibility test is pinned to the exact saved 0ab281 replay");
 NSDictionary *shortFilterGeometry=shortFilterPlan?
     SGAutoDJStreamingGeometryAuditionPlanMatchingRecipeSHA256(shortFilterReplay,
         @"spotify:track:3H6xZgwRZx8McVUJzmMxWe",@"spotify:track:5hAM55vP9ItpfFCjdCLIUk",
         240,153,0,5,1,shortFilterPlan[@"recipeSHA256"],NULL):nil;
 check([shortFilterPlan[@"effectVariant"]isEqual:@"native-filter-out"]&&
       ![shortFilterPlan[@"localEchoSubstitutionRequested"]isEqual:@YES]&&
       [shortFilterPlan[@"durationMs"]isEqual:@5000]&&[shortFilterPlan[@"isBeatmatched"]isEqual:@NO]&&
       [shortFilterPlan[@"speedA"]isEqual:@1]&&[shortFilterPlan[@"speedB"]isEqual:@1]&&
       [shortFilterEligibility[@"eligible"]isEqual:@YES]&&
       [shortFilterEligibility[@"branch"]isEqual:@"short-native-filter"]&&
       [shortFilterGeometry[@"effectVariant"]isEqual:@"native-filter-out"]&&
       [shortFilterGeometry[@"durationMs"]isEqual:@8000]&&[shortFilterGeometry[@"startBms"]isEqual:shortFilterPlan[@"startBms"]]&&
       [shortFilterGeometry[@"presetID"]isEqual:shortFilterPlan[@"presetID"]]&&
       [shortFilterGeometry[@"nativeTransitionRank"]isEqual:shortFilterPlan[@"nativeTransitionRank"]]&&
       [shortFilterGeometry[@"nativePresetRank"]isEqual:shortFilterPlan[@"nativePresetRank"]]&&
       [shortFilterGeometry[@"requestedRecipeSHA256"]isEqual:shortFilterPlan[@"recipeSHA256"]]&&
       [shortFilterGeometry[@"volumeStyleID"]isEqual:@1],
       "general D-to-E planning retains the native filter; its separate geometry audition preserves the same recipe and cue");
 NSMutableDictionary *fallbackEligibilityPlan=[shortFilterPlan mutableCopy];
 fallbackEligibilityPlan[@"djMixCandidate"]=@NO;fallbackEligibilityPlan[@"technique"]=@"conservative-fallback";
 fallbackEligibilityPlan[@"effectVariant"]=@"native-original";fallbackEligibilityPlan[@"effects"]=@64;
 fallbackEligibilityPlan[@"outgoingOnlyEffects"]=@0;
 check([SGAutoDJStreamingGeometryTrialEligibility(fallbackEligibilityPlan)[@"branch"]isEqual:@"short-native-fallback"],
       "short native-original fallback branch remains eligible");
 NSMutableDictionary *fallbackFilterEligibility=[shortFilterPlan mutableCopy];
 fallbackFilterEligibility[@"djMixCandidate"]=@NO;fallbackFilterEligibility[@"technique"]=@"conservative-fallback";
 fallbackFilterEligibility[@"effectVariant"]=@"native-filter-out";
 check([SGAutoDJStreamingGeometryTrialEligibility(fallbackFilterEligibility)[@"branch"]isEqual:@"short-native-filter-fallback"],
       "short fallback filter admits only the exact EQ+outgoing-filter map");
 NSMutableDictionary *fallbackFilterBad=[fallbackFilterEligibility mutableCopy];fallbackFilterBad[@"outgoingOnlyEffects"]=@0;
 check(![SGAutoDJStreamingGeometryTrialEligibility(fallbackFilterBad)[@"eligible"]isEqual:@YES],
       "fallback filter refuses a map without outgoing-only filter ownership");
 NSArray *geometryNegatives=@[
     @{ @"isBeatmatched":@YES },@{ @"speedB":@0.98 },@{ @"durationMs":@5001 },
     @{ @"effectVariant":@"native-reverb-out",@"effects":@68,@"outgoingOnlyEffects":@4 },
     @{ @"effectVariant":@"native-echo-out",@"effects":@72,@"outgoingOnlyEffects":@8 },
     @{ @"effectVariant":@"native-loop-two-beat",@"technique":@"loop",@"effects":@96,@"outgoingOnlyEffects":@32 },
     @{ @"effectVariant":@"native-original",@"technique":@"tempo",@"isBeatmatched":@YES,@"speedA":@1.03 },
     @{ @"effectVariant":@"native-filter-out",@"effects":@84,@"outgoingOnlyEffects":@20 },
     @{ @"speedA":@(NAN) },@{ @"speedB":@(INFINITY) },@{ @"effects":NSNull.null },
     @{ @"outgoingOnlyEffects":NSNull.null },@{ @"effects":@64.5 }
 ];
 BOOL rejectedGeometryVariants=YES;
 for(NSDictionary *change in geometryNegatives){NSMutableDictionary *candidate=[shortFilterPlan mutableCopy];
     [candidate addEntriesFromDictionary:change];rejectedGeometryVariants&=
         ![SGAutoDJStreamingGeometryTrialEligibility(candidate)[@"eligible"]isEqual:@YES];}
 check(rejectedGeometryVariants,
       "geometry admission refuses beatmatched, altered-speed, long, reverb, echo, loop, tempo and mixed-effect filters");
 check(bcReplayPlan==nil||[bcReplayPlan[@"nativeCandidateAudit"]isEqual:bcAudit],
       "successful B-to-C plan embeds the same request-bound diagnostic summary");
 check([realDE[@"nativeResponseSHA256"]isEqual:@"2cb8169542c7857575ddd0cb03692885c5c19640d41faaa063752a02790afdea"],
       "real replay fixture retains its captured native response SHA-256");
 check([realDE[@"djMixCandidate"]isEqual:@YES]&&[realDE[@"startAms"]isEqual:@275370]&&
       [realDE[@"durationMs"]isEqual:@4820]&&[realDE[@"durationBars"]isEqual:@2],
       "captured D-to-E keeps the aligned filter that preserves a further minute of the outgoing track");
 NSData *realTransition=realDENativeTransition(realReplay,0);
 NSData *nearMissTransition=realDENativeTransition(realReplay,1);
 check(realTransition.length&&nearMissTransition.length,"native row extraction builds exact and near-miss fixture variants");
 NSString *rowError=nil;NSDictionary *realRowPlan=SGAutoDJStreamingDJPlan(realTransition,@"spotify:track:2kn0fLwt9QRorHuGdmk6ze",@"spotify:track:3J31Ng3dKKJ6sEHDtV9hSp",284.466,173.117,0,5,UINT64_C(9354465157799186620),&rowError);
 check([realRowPlan[@"djMixCandidate"]boolValue]&&!rowError.length&&
       [realRowPlan[@"phraseSpanQualification"]isEqual:@"two-deck-source-span-0.20beat-drift-0.25beat"],
       "isolated captured native row reproduces the bounded-phrase qualification");
 NSDictionary *phraseEvidence=realRowPlan[@"phraseSourceSpanEvidence"];
 check([realRowPlan[@"phraseSpanQualification"]isEqual:@"two-deck-source-span-0.20beat-drift-0.25beat"]&&
       fabs([phraseEvidence[@"expectedBeatsPerDeck"]doubleValue]-32)<.0001&&
       fabs([phraseEvidence[@"outgoingSourceBeats"]doubleValue]-31.835)<.002&&
       fabs([phraseEvidence[@"incomingSourceBeats"]doubleValue]-32.034)<.02&&
       [phraseEvidence[@"outgoingBeatError"]doubleValue]<=.20&&
       [phraseEvidence[@"incomingBeatError"]doubleValue]<=.20&&
       [phraseEvidence[@"interDeckDriftBeats"]doubleValue]<=.25,
       "real candidate independently fits both source phrases and inter-deck drift bounds");
 NSDictionary *nearMiss=SGAutoDJStreamingDJPlan(nearMissTransition,
     @"spotify:track:2kn0fLwt9QRorHuGdmk6ze",@"spotify:track:3J31Ng3dKKJ6sEHDtV9hSp",
     284.466,173.117,0,5,UINT64_C(9354465157799186620),NULL);
 check(![nearMiss[@"djMixCandidate"]boolValue]&&
       ![nearMiss[@"phraseSpanQualification"]isEqual:@"two-deck-source-span-0.20beat-drift-0.25beat"],
       "120ms near miss exceeds outgoing deck's one-fifth-beat source bound");
 NSDictionary *incomingNearMiss=SGAutoDJStreamingDJPlan(realDENativeTransition(realReplay,2),
     @"spotify:track:2kn0fLwt9QRorHuGdmk6ze",@"spotify:track:3J31Ng3dKKJ6sEHDtV9hSp",
     284.466,173.117,0,5,UINT64_C(9354465157799186620),NULL);
 NSDictionary *incomingEvidence=incomingNearMiss[@"phraseSourceSpanEvidence"];
 check(![incomingNearMiss[@"djMixCandidate"]boolValue]&&
       [incomingEvidence[@"outgoingBeatError"]doubleValue]<=.20&&
       [incomingEvidence[@"incomingBeatError"]doubleValue]>.20&&
       [incomingEvidence[@"interDeckDriftBeats"]doubleValue]<=.25,
       "incoming source-span near miss is rejected independently when outgoing span and drift pass");
 NSDictionary *driftNearMiss=SGAutoDJStreamingDJPlan(realDENativeTransition(realReplay,3),
     @"spotify:track:2kn0fLwt9QRorHuGdmk6ze",@"spotify:track:3J31Ng3dKKJ6sEHDtV9hSp",
     284.466,173.117,0,5,UINT64_C(9354465157799186620),NULL);
 NSDictionary *driftEvidence=driftNearMiss[@"phraseSourceSpanEvidence"];
 check(![driftNearMiss[@"djMixCandidate"]boolValue]&&
       [driftEvidence[@"outgoingBeatError"]doubleValue]<=.20&&
       [driftEvidence[@"incomingBeatError"]doubleValue]<=.20&&
       [driftEvidence[@"interDeckDriftBeats"]doubleValue]>.25,
       "inter-deck drift near miss is rejected even when both source spans fit independently");
 NSDictionary *atCapturedPosition=SGAutoDJStreamingDJPlan(realReplay,
     @"spotify:track:2kn0fLwt9QRorHuGdmk6ze",@"spotify:track:3J31Ng3dKKJ6sEHDtV9hSp",
     284.466,173.117,261.8440869436264,5,UINT64_C(9354465157799186620),NULL);
 check([atCapturedPosition[@"recipeSHA256"]isEqual:realDE[@"recipeSHA256"]]&&
       [atCapturedPosition[@"timingPolicy"]isEqual:@"native-two-bar-filter-handoff"]&&
       [atCapturedPosition[@"startAms"]isEqual:@275370]&&[atCapturedPosition[@"durationMs"]isEqual:@4820],
       "late D-to-E still has enough lead for the same two-bar filter");
 NSData*shortO=overlap(@{@5:@5000,@8:@0,@9:@NO});NSMutableData *fadeWithoutEQ=[preset(1,1)mutableCopy];b(fadeWithoutEQ,4,hex(@"0800"));
 NSData*shortT=transition(shortO,@[computedPreset(fadeWithoutEQ,1)],4);
 NSData*longO=overlap(@{@3:@160000,@5:@16000,@8:@8,@7:@.98});NSData*longT=transition(longO,@[computedPreset(preset(2,3),.5)],1);
 NSDictionary*p=dj(response(@[shortT,longT]),100);check([p[@"djMixCandidate"]boolValue]&&[p[@"durationMs"]intValue]==16000&&[p[@"durationBars"]intValue]==8,"DJ target selects sustained native phrase over short fade");
 check([p[@"volumeStyleID"]intValue]==7&&[p[@"eqStyleID"]intValue]==1,"DJ full-overlap and EQ-swap composition is explicit");
 check([p[@"technique"]isEqual:@"slow-down-speed-up"]&&[p[@"strategy"]isEqual:p[@"technique"]]&&[p[@"suitability"]isEqual:@"dance"],"tempo is primary and Dance remains secondary suitability");
 check(![p[@"listeningVerified"]boolValue],"planner cannot promote selected DJ profile to a listening success");
 // Eight complete bars at 150 BPM last 12.8 seconds. A real tempo move
 // must remain selectable at that tempo with the original native cue bytes.
 NSData *fastOverlap=overlap(@{@3:@160000,@5:@12800,@8:@8,@16:@150,@17:@153.0612245,@7:@.98});
 NSData *fastPair=response(@[shortT,transition(fastOverlap,@[computedPreset(preset(2,3),1)],1)]);
 NSDictionary *fastPlan=dj(fastPair,100);
 check([fastPlan[@"technique"]isEqual:@"slow-down-speed-up"]&&[fastPlan[@"djMixCandidate"]boolValue]&&
       anchoredCue(recipeFieldsFor(fastPlan)[0][2],fastOverlap),"eight aligned bars at 150 BPM preserve native tempo transition");
 NSData *fastDrift=overlap(@{@3:@160000,@5:@12800,@8:@8,@16:@150,@17:@150,@7:@.98});
 NSDictionary *driftingFastPlan=dj(response(@[shortT,transition(fastDrift,@[computedPreset(preset(2,3),1)],1)]),100);
 check(![driftingFastPlan[@"technique"]isEqual:@"slow-down-speed-up"],
       "a tempo move spanning less than eight incoming bars cannot pass the fast phrase check");
 NSArray*wire=recipeFieldsFor(p);check(anchoredCue(wire[0][2],longO)&&[wire[1][2]isEqual:preset(2,3)],"DJ target preserves source spans and exact preset bytes");
 p=dj(response(@[shortT]),100);check(![p[@"djMixCandidate"]boolValue]&&[p[@"fallbackReason"]isEqual:@"Spotify supplied no beatmatched overlap for this pair"]&&[p[@"durationMs"]intValue]==5000,"short fallback remains classified as fallback rather than successful DJ mixing");
 p=dj(response(@[shortT,longT]),8);check(![p[@"djMixCandidate"]boolValue],"source bounds cannot be extended to meet DJ duration target");
 NSData *lateBy72ms=overlap(@{@3:@184072,@5:@16000,@8:@8,@7:@.98});
 NSData *lateTransition=transition(lateBy72ms,@[computedPreset(preset(2,3),1)],10);
 p=dj(response(@[lateTransition,longT]),100);
 check([p[@"startAms"]intValue]==160000&&[p[@"djMixCandidate"]boolValue],
       "automatic ranking skips a higher-ranked native recipe that ends outside the typed source");
 check(!dj(response(@[lateTransition]),100),"an out-of-bounds automatic recipe cannot become a fallback");
 NSData*unknown=transition(overlap(@{@3:@160000,@5:@16000,@8:@8,@16:NSNull.null,@17:NSNull.null}),@[computedPreset(preset(2,3),1)],5);
 check(![dj(response(@[shortT,unknown]),100)[@"djMixCandidate"]boolValue],"unknown BPM cannot authorize sustained beatmatched DJ target");
 NSMutableData*curves=[preset(2,3)mutableCopy];b(curves,6,NSData.data);
 check(![dj(response(@[shortT,transition(longO,@[computedPreset(curves,1)],5)]),100)[@"djMixCandidate"]boolValue],"explicit volume overrides cannot inherit catalogue full-overlap proof");
 NSData*mismatch=transition(overlap(@{@3:@160000,@5:@16000,@8:@8,@17:@130}),@[computedPreset(preset(2,3),1)],5);
 check(![dj(response(@[shortT,mismatch]),100)[@"djMixCandidate"]boolValue],"tempo mismatch cannot be hidden by a long native bar count");
 NSData*crossShape=transition(longO,@[computedPreset(preset(1,3),1)],5);
 p=dj(response(@[shortT,crossShape]),100);
 check([p[@"technique"]isEqual:@"filter"]&&[p[@"effectVariant"]isEqual:@"native-filter-out"],"long crossShape can qualify only through an actual eligible technique rather than its plain envelope");
 NSData *gainOverlap=overlap(@{@3:@188000,@5:@4000,@8:@2});
 NSData *gainMenu=response(@[shortT,transition(gainOverlap,@[computedPreset(preset(1,3),1)],1)]);
 NSDictionary *baselineGain=dj(gainMenu,100);
 NSString *gainError=nil;
 NSDictionary *gainAudition=SGAutoDJStreamingStyleAuditionPlan(gainMenu,@"a",@"b",200,100,100,5,1,@"filter-full-gain",&gainError);
 if(!gainAudition){
     fprintf(stderr,"Gain audition fixture failed: %s, base variant=%s, duration=%d, drift=%.4f\n",
         gainError.UTF8String,[baselineGain[@"effectVariant"] UTF8String],
         [baselineGain[@"durationMs"] intValue],[baselineGain[@"estimatedBeatDriftBeats"] doubleValue]);
     return 1;
 }
 check([gainAudition[@"baselineFilterSHA256"]isEqual:baselineGain[@"recipeSHA256"]]&&
       [gainAudition[@"volumeStyleID"]intValue]==7&&[gainAudition[@"auditionOnly"]boolValue]&&
       ![gainAudition[@"listeningVerified"]boolValue],"gain audition binds the production recipe and stays unverified");
 NSArray *baseGainWire=recipeFieldsFor(baselineGain),*auditionGainWire=recipeFieldsFor(gainAudition);
 check([auditionGainWire[0]isEqual:baseGainWire[0]],"gain audition preserves the exact timing and BPM bytes");
 NSMutableArray *baseGainFields=[fields(baseGainWire[1][2])mutableCopy];
 NSMutableArray *auditionGainFields=[fields(auditionGainWire[1][2])mutableCopy];
 NSPredicate *nonVolume=[NSPredicate predicateWithBlock:^BOOL(NSArray *field,NSDictionary *bindings){
     (void)bindings;
     return [field[0]intValue]!=3;
 }];
 [baseGainFields filterUsingPredicate:nonVolume];
 [auditionGainFields filterUsingPredicate:nonVolume];
 check([baseGainFields isEqual:auditionGainFields]&&
       [fields(auditionGainWire[1][2])containsObject:@[@3,@2,hex(@"0807")]],
       "gain audition changes only the native volume preset");
 check(!SGAutoDJStreamingStyleAuditionPlan(response(@[shortT]),@"a",@"b",200,100,100,5,1,@"filter-full-gain",NULL),
       "gain audition rejects a fallback instead of making it look like a DJ recipe");
 check(!SGAutoDJStreamingStyleAuditionPlan(response(@[shortT,crossShape]),@"a",@"b",200,100,100,5,1,@"filter-full-gain",NULL),
       "gain audition does not extend a drifting overlap");
 check([dj(gainMenu,100)[@"recipeSHA256"]isEqual:baselineGain[@"recipeSHA256"]],"gain audition leaves subsequent automatic selection unchanged");

 NSData*four=overlap(@{@3:@180000,@5:@6000,@8:@4,@16:@160,@17:@160});
 NSData *shortTempoOverlap=overlap(@{@3:@190000,@5:@6000,@8:@4,@16:@160,@17:@150,@7:@(160./150.)});
 NSData *shortTempoPreset=preset(2,3);
 NSData *shortTempoMenu=response(@[transition(shortTempoOverlap,@[computedPreset(shortTempoPreset,1)],1)]);
 NSDictionary *tempoAudition=SGAutoDJStreamingStyleAuditionPlan(shortTempoMenu,@"a",@"b",200,100,100,5,1,@"tempo",NULL);
 check([tempoAudition[@"timingPolicy"]isEqual:@"native-four-bar-full-overlap-tempo-audition"]&&
       [tempoAudition[@"djMixCandidate"]boolValue]&&[tempoAudition[@"auditionOnly"]boolValue],
       "a four-bar full-overlap tempo audition has its own timing policy and does not certify listening");
 NSArray *tempoBytes=recipeFieldsFor(tempoAudition);
 check([tempoBytes[0][2]isEqual:shortTempoOverlap]&&[tempoBytes[1][2]isEqual:shortTempoPreset],
       "four-bar tempo audition keeps the native overlap and both-deck volume and EQ recipe");
 check(![dj(shortTempoMenu,100)[@"djMixCandidate"]boolValue],
       "a four-bar overlap above the moderate tempo range still requires an audition");
 NSData *moderateTempoOverlap=overlap(@{@3:@190000,@5:@6000,@8:@4,@16:@160,@17:@156,@7:@(160./156.)});
 NSData *moderateTempoMenu=response(@[transition(moderateTempoOverlap,@[computedPreset(shortTempoPreset,1)],1)]);
 NSDictionary *moderateTempo=dj(moderateTempoMenu,100);
 NSArray *moderateBytes=recipeFieldsFor(moderateTempo);
 check([moderateTempo[@"technique"]isEqual:@"slow-down-speed-up"]&&
       [moderateTempo[@"timingPolicy"]isEqual:@"native-four-bar-full-overlap-tempo"]&&
       ![moderateTempo[@"auditionOnly"]boolValue]&&
       anchoredCue(moderateBytes[0][2],moderateTempoOverlap)&&[moderateBytes[1][2]isEqual:shortTempoPreset],
       "automatic selection can keep a moderate aligned four-bar tempo and bass handoff in its native form");
 NSData *driftTempo=overlap(@{@3:@190000,@5:@6000,@8:@4,@16:@160,@17:@150,@7:@1.04});
 check(!SGAutoDJStreamingStyleAuditionPlan(response(@[transition(driftTempo,@[computedPreset(shortTempoPreset,1)],1)]),
       @"a",@"b",200,100,100,5,1,@"tempo",NULL),
       "a four-bar full-overlap audition rejects a mistimed native tempo match");
 NSData*menu=response(@[shortT,longT,transition(four,@[computedPreset(preset(1,3),1)],1)]);
 NSString*error=nil;
 p=SGAutoDJStreamingStyleAuditionPlan(menu,@"a",@"b",200,100,100,5,1,@"loop-four-beat",&error);
 check(p&&!error&&[p[@"effectVariant"]isEqual:@"native-loop-four-beat"]&&[p[@"loopStyleID"]intValue]==2,"explicit loop audition survives noncreative seed and sustained DJ cohort");
 check([p[@"auditionOnly"]boolValue]&&![p[@"listeningVerified"]boolValue],"style audition remains unverified listening work");
 wire=recipeFieldsFor(p);NSArray*loopFields=fields(wire[1][2]);BOOL loopID=NO;
 for(NSArray*f in loopFields)if([f[0]intValue]==16)loopID=[fields(f[2])[0][2]intValue]==2;
 check([wire[0][2]isEqual:four]&&loopID,"loop audition preserves native musical cue and encodes actual loop style ID");
 p=SGAutoDJStreamingStyleAuditionPlan(menu,@"a",@"b",200,100,100,5,1,@"stutter-one-beat",&error);
 check(!p&&error.length,"stutter cannot borrow a six-second whole-overlap active bound");
 p=SGAutoDJStreamingStyleAuditionPlan(menu,@"a",@"b",200,100,100,5,1,@"silence-removal",&error);
 check(!p&&error.length,"silence removal audition cannot manufacture future silence evidence");
 p=SGAutoDJStreamingStyleAuditionPlan(menu,@"a",@"b",200,100,100,5,1,@"dance",&error);
 check([p[@"strategy"]isEqual:@"dance"]&&[p[@"durationMs"]intValue]==16000,"family audition evaluates requested geometry rather than relabeling another family");
 p=SGAutoDJStreamingStyleAuditionPlan(menu,@"a",@"b",200,100,100,5,1,@"echo",&error);
 check([p[@"effectVariant"]isEqual:@"native-echo-out"]&&[p[@"fxStyleID"]intValue]==5,"echo audition carries effective native FX identity");
 NSData *nonbeat=overlap(@{@3:@150000,@4:@1000,@5:@4000,@6:@1,@7:@1,@8:@0,@9:@NO,@16:NSNull.null,@17:NSNull.null});
 NSData *nonbeatTransition=transition(nonbeat,@[computedPreset(preset(1,1),1)],1);
 NSData *nonbeatMenu=response(@[nonbeatTransition]);
 p=SGAutoDJStreamingStyleAuditionPlan(nonbeatMenu,@"a",@"b",200,100,100,5,1,@"filter-nonbeat-audition",&error);
 check(p&&!error&&[p[@"technique"]isEqual:@"filter"]&&[p[@"djMixCandidate"]boolValue]&&[p[@"auditionOnly"]boolValue]&&![p[@"listeningVerified"]boolValue],"bounded nonbeat filter candidate is diagnostic only and remains unverified");
 check([p[@"timingPolicy"]isEqual:@"native-nonbeat-filter-diagnostic-3000-6000ms"]&&! [p[@"isBeatmatched"]boolValue],"nonbeat diagnostic never claims native phrase beatmatching");
 check([p[@"durationMs"]intValue]==4000&&[p[@"startAms"]intValue]==150000&&[p[@"startBms"]intValue]==1000&&fabs([p[@"speedA"]doubleValue]-1)<.000001&&fabs([p[@"speedB"]doubleValue]-1)<.000001,"nonbeat filter audition preserves native cue, overlap and neutral speeds");
 wire=recipeFieldsFor(p);NSArray *filterFields=fields(wire[1][2]);BOOL nativeFilter6=NO;
 for(NSArray *f in filterFields)if([f[0]intValue]==5)nativeFilter6=[fields(f[2])[0][2]intValue]==6;
 check([wire[0][2]isEqual:nonbeat]&&nativeFilter6,"nonbeat audition preserves the cue and adds only native filter style6");
 NSDictionary *early=SGAutoDJStreamingStyleAuditionPlan(nonbeatMenu,@"a",@"b",200,100,100,5,1,@"filter-early-sweep",&error);
 check([early[@"styleAudition"]isEqual:@"filter-early-sweep"]&&[early[@"djMixCandidate"]boolValue]&&
       [early[@"auditionOnly"]boolValue]&&![early[@"listeningVerified"]boolValue],
       "early sweep uses the bounded nonbeat audition without claiming listening");
 NSArray *earlyWire=recipeFieldsFor(early);
 NSArray *earlyPreset=fields(earlyWire[1][2]);
 check([earlyWire[0][2]isEqual:nonbeat]&&[earlyWire[2]isEqual:wire[2]]&&
       earlyPreset.count==filterFields.count+1&&
       [[earlyPreset subarrayWithRange:NSMakeRange(0,filterFields.count)]isEqual:filterFields],
       "early sweep leaves the overlap, preset gain, EQ, and modes unchanged");
 NSArray *override=earlyPreset.lastObject;
 NSArray *cutoff=fields(override[2]);
 NSArray *sweep=fields(cutoff[0][2]);
 check([override[0]intValue]==10&&cutoff.count==1&&[cutoff[0][0]intValue]==1&&sweep.count==3,
       "early sweep appends only an outgoing cutoff override");
 NSArray *expectedSweep = @[
     @[@[@[@1,@0],@[@2,@.5]], @[@[@1,@1],@[@2,@.5]], @[@2,@0], @[@3,@.10]],
     @[@[@[@1,@0],@[@2,@.5]], @[@[@1,@1],@[@2,@1]], @[@2,@.10], @[@3,@.53]],
     @[@[@[@1,@0],@[@2,@1]], @[@[@1,@1],@[@2,@1]], @[@2,@.53], @[@3,@1]]
 ];
 NSMutableArray *decodedSweep = [NSMutableArray array];
 for (NSArray *segment in sweep) [decodedSweep addObject:automationPoints(segment[2])];
 check([decodedSweep isEqual:expectedSweep],
       "outgoing cutoff reaches full sweep by 53 percent, before the unchanged 60 percent mute");
 check(!SGAutoDJStreamingStyleAuditionPlan(nonbeatMenu,@"a",@"b",200,100,149.99,5,1,@"filter-early-sweep",&error),
       "early sweep cannot bypass the existing cue deadline");
 NSDictionary *autoNonbeat=SGAutoDJStreamingDJPlan(nonbeatMenu,@"a",@"b",200,100,100,5,1,&error);
 check([autoNonbeat[@"djMixCandidate"]boolValue]&&[autoNonbeat[@"technique"]isEqual:@"filter"]&&
       ![autoNonbeat[@"isBeatmatched"]boolValue]&&!autoNonbeat[@"auditionOnly"]&&
       [autoNonbeat[@"recipeSHA256"]isEqual:p[@"recipeSHA256"]],"automatic short filter uses the same renderer-tested recipe geometry without claiming beatmatching");
 check([autoNonbeat[@"timingPolicy"]isEqual:@"native-nonbeat-filter-handoff-3000-6000ms"]&&
       ![autoNonbeat[@"listeningVerified"]boolValue],"automatic filter reports its timing policy and still requires listening");
 // The player may finish its countdown before the catalogue renderer tail.
 check(!SGAutoDJStreamingCurrentDJPlan(nonbeatMenu,@"a",@"b",200,100,149,100,5,1,YES,NULL,&error),
       "a late filter is never moved backward across an unknown vocal region");
 NSDictionary *fittingLiveFilter=SGAutoDJStreamingCurrentDJPlan(nonbeatMenu,@"a",@"b",200,100,160,100,5,1,YES,NULL,&error);
 check([fittingLiveFilter[@"recipeSHA256"] isEqual:autoNonbeat[@"recipeSHA256"]],
       "a fitting filter preserves both analyzed cues and its native envelope");
 NSData *marginal2510=overlap(@{@3:@209797,@4:@0,@5:@2510,@6:@1,@7:@1,@8:@0,@9:@NO,@16:NSNull.null,@17:NSNull.null});
 NSData *marginalTransition=transition(marginal2510,@[computedPreset(preset(1,1),1)],1);
 NSDictionary *marginalOnly=SGAutoDJStreamingDJPlan(response(@[marginalTransition]),@"a",@"b",212.307,10,1.187,5,1,&error);
 check(![marginalOnly[@"djMixCandidate"]boolValue]&&
       ![marginalOnly[@"technique"]isEqual:@"filter"]&&
       ![marginalOnly[@"effectVariant"]isEqual:@"native-filter-out"]&&
       (([marginalOnly[@"effects"]unsignedIntValue]&SGAutoDJEffectFilter)==0)&&
       [marginalOnly[@"durationMs"]unsignedIntValue]!=5000,
       "a 2510ms candidate falls back without transmitting the filter or a synthesized 5s fade");
 NSDictionary *autoplay2510=SGAutoDJStreamingAutoplayDJPlan(response(@[marginalTransition]),
     @"a",@"b",212.307,10,1.187,5,1,&error);
 check([autoplay2510[@"djMixCandidate"]isEqual:@YES]&&
       [autoplay2510[@"technique"]isEqual:@"filter"]&&
       [autoplay2510[@"durationMs"]isEqual:@2510]&&
       [autoplay2510[@"timingPolicy"]isEqual:@"native-autoplay-short-filter-handoff-2500-2999ms"],
       "autoplay retains a 2510ms native filter when longer transitions are unavailable");
 NSData *belowShortFloor=overlap(@{@3:@209797,@4:@0,@5:@2499,@6:@1,@7:@1,@8:@0,@9:@NO,
     @16:NSNull.null,@17:NSNull.null});
 NSDictionary *autoplay2499=SGAutoDJStreamingAutoplayDJPlan(
     response(@[transition(belowShortFloor,@[computedPreset(preset(1,1),1)],1)]),
     @"a",@"b",212.307,10,1.187,5,1,&error);
 check(![autoplay2499[@"djMixCandidate"] boolValue],"autoplay rejects the filter below the 2500ms floor");
 // Even when both tracks have native tempo evidence, keep the duration floor
 // and reject a short filter justified only by half-time or double-time tempo.
 for (NSArray *boundary in @[@[@2499, @144, @94], @[@2510, @144, @72]]) {
     NSData *candidate = overlap(@{@3:@209797,@4:@0,@5:boundary[0],@6:@1,@7:@1,@8:@0,@9:@NO,
         @16:boundary[1],@17:boundary[2]});
     NSDictionary *ordered = SGAutoDJStreamingDJPlan(
         response(@[transition(candidate,@[computedPreset(preset(1,1),1)],1)]),
         @"a",@"b",212.307,10,1.187,5,1,&error);
     check(ordered && ![ordered[@"djMixCandidate"] boolValue],
           "ordered short-filter policy requires at least 2500ms and incompatible direct, half and double tempos");
 }
 NSDictionary *autoplayLonger=SGAutoDJStreamingAutoplayDJPlan(response(@[marginalTransition,nonbeatTransition]),
     @"a",@"b",212.307,10,1.187,5,1,&error);
 check([autoplayLonger[@"technique"]isEqual:@"filter"]&&[autoplayLonger[@"durationMs"]isEqual:@2510],
       "autoplay uses the bounded shorter filter when the alternative discards the outro");
 NSDictionary *earlierCreative=SGAutoDJStreamingDJPlan(response(@[marginalTransition,nonbeatTransition]),@"a",@"b",212.307,10,1.187,5,1,&error);
 check([earlierCreative[@"technique"]isEqual:@"filter"]&&
       [earlierCreative[@"startAms"]unsignedIntValue]==150000&&
       [earlierCreative[@"durationMs"]unsignedIntValue]==4000,
       "a viable earlier 4s native filter remains selectable when the marginal cue is present");
 check([dj(response(@[nonbeatTransition,longT]),100)[@"timingPolicy"]isEqual:@"native-nonbeat-filter-handoff-3000-6000ms"],"short filter outranks a long blend whose beats drift apart");
 NSData *twoBar=overlap(@{@3:@193334,@4:@7339,@5:@3967,@7:@(121./133.),@8:@2,@16:@121,@17:@133});
 NSData *twoBarFilter=transition(twoBar,@[computedPreset(preset(1,3),1)],1);
 NSData *fourBarOutsideSource=overlap(@{@3:@192351,@5:@7934,@7:@(121./133.),@8:@4,@16:@121,@17:@133});
 p=dj(response(@[transition(fourBarOutsideSource,@[computedPreset(preset(1,3),1)],3),twoBarFilter,nonbeatTransition]),100);
 check([p[@"timingPolicy"]isEqual:@"native-two-bar-filter-handoff"]&&[p[@"technique"]isEqual:@"filter"]&&
       [p[@"isBeatmatched"]boolValue]&&[p[@"durationMs"]intValue]==3967&&anchoredCue(recipeFieldsFor(p)[0][2],twoBar),
       "an in-bounds two-bar native filter preserves the beat grid when the longer phrase exceeds the source");
 // The measured TKN → Mirándote pair has an exact native two-bar filter.
 // Its source spans differ slightly from the rounded BPM-A-only estimate.
 NSDictionary *shortMeasured=@{@3:@115230,@4:@2350,@5:@5020,@7:@.90836716,@8:@2,@16:@94.84690,@17:@102.7};
 NSData *shortMeasuredOverlap=overlap(shortMeasured);
 NSArray *shortMeasuredPreset=@[computedPreset(preset(1,3),.5)];
 NSDictionary *shortMeasuredPlan=SGAutoDJStreamingDJPlan(
    response(@[transition(shortMeasuredOverlap,shortMeasuredPreset,1)]),@"a",@"b",129.37,135.914,10,5,1,NULL);
 check([shortMeasuredPlan[@"timingPolicy"]isEqual:@"native-two-bar-filter-handoff"]&&
       [shortMeasuredPlan[@"effectVariant"]isEqual:@"native-filter-out"]&&
       [shortMeasuredPlan[@"durationMs"]isEqual:@5020]&&
       [shortMeasuredPlan[@"phraseSpanQualification"]isEqual:@"two-deck-source-span-0.20beat-drift-0.25beat"]&&
       anchoredCue(recipeFieldsFor(shortMeasuredPlan)[0][2],shortMeasuredOverlap),
       "qualified short slowdown retains the exact native filter and both source cues");
 NSMutableDictionary *excessSlowdown=[shortMeasured mutableCopy];
 excessSlowdown[@7]=@.895;excessSlowdown[@17]=@(94.84690/.895);
 check(!SGAutoDJStreamingDJPlan(response(@[transition(overlap(excessSlowdown),shortMeasuredPreset,1)]),
       @"a",@"b",129.37,135.914,10,5,1,NULL),
       "a slowed-down deck outside the short filter rate range is rejected even when beat drift is small");
 NSMutableDictionary *shortSourceSpan=[shortMeasured mutableCopy];
 shortSourceSpan[@17]=@102.5;
 check(!SGAutoDJStreamingDJPlan(response(@[transition(overlap(shortSourceSpan),shortMeasuredPreset,1)]),
       @"a",@"b",129.37,135.914,10,5,1,NULL),
       "short filter drift alone cannot admit a bridge with an incomplete incoming source phrase");
 NSData *lockedLong=transition(overlap(@{@3:@160000,@5:@16000,@8:@8}),@[computedPreset(preset(1,3),1)],1);
 check([dj(response(@[twoBarFilter,lockedLong]),100)[@"durationBars"]intValue]==8,"a longer qualified phrase takes precedence over the two-bar filter");
 NSData *driftingFour=overlap(@{@3:@185000,@5:@11034,@8:@4,@16:@87,@17:@92.1949,@7:@.9787919});
 NSData *alignedTwo=overlap(@{@3:@190000,@5:@5517,@8:@2,@16:@87,@17:@92.1949,@7:@.9407288});
 NSData *driftMenu=response(@[transition(driftingFour,@[computedPreset(preset(1,3),1)],1),
     transition(alignedTwo,@[computedPreset(preset(1,3),1)],.1)]);
 p=dj(driftMenu,100);
 check([p[@"durationMs"]isEqual:@5517]&&[p[@"estimatedBeatDriftBeats"]doubleValue]<.05&&
       anchoredCue(recipeFieldsFor(p)[0][2],alignedTwo),
       "a stable native filter outweighs a longer phrase that would drift by over half a beat");
 p=dj(response(@[transition(driftingFour,@[computedPreset(preset(1,3),1)],1)]),100);
 check([p[@"durationMs"]isEqual:@11034]&&[p[@"estimatedBeatDriftBeats"]doubleValue]>.5,
       "native compatibility remains available when the provider supplies no more aligned phrase");
 NSData *boundedShortDrift=overlap(@{@3:@165207,@4:@39570,@5:@3840,@7:@1.052084565,@8:@2,@16:@125.010002,@17:@116.025002});
 p=dj(response(@[transition(driftingFour,@[computedPreset(preset(1,3),1)],1),
                transition(boundedShortDrift,@[computedPreset(preset(1,3),1)],.1)]),100);
 check([p[@"durationMs"] isEqual:@3840]&&[p[@"estimatedBeatDriftBeats"] doubleValue] < .20&&
       anchoredCue(recipeFieldsFor(p)[0][2],boundedShortDrift),
       "a slightly mismatched short filter outranks a longer overlap with much greater cumulative drift");
 // Several cue intervals independently describe the unscaled 100 BPM source.
 // The provider's incoming BPM in this menu describes the 92 BPM render.
 NSArray *gridPresets = @[computedPreset(preset(1,3),1)];
 NSData *gridOne = overlap(@{@3:@175000,@4:@50,@5:@10435,@8:@4,@16:@92,@17:@92,@7:@.92});
 NSData *gridTwo = overlap(@{@3:@178000,@4:@4850,@5:@10435,@8:@4,@16:@92,@17:@92,@7:@.92});
 NSData *gridThree = overlap(@{@3:@182000,@4:@7250,@5:@10435,@8:@4,@16:@92,@17:@92,@7:@.92});
 NSData *gridOff = overlap(@{@3:@182000,@4:@7110,@5:@10435,@8:@4,@16:@92,@17:@92,@7:@.92});
 NSData *oneGridRow = transition(gridOne,gridPresets,1);
 NSData *twoGridRow = transition(gridTwo,gridPresets,1);
 NSData *nativeGridMenu = response(@[oneGridRow,twoGridRow,transition(gridThree,gridPresets,1)]);
 NSDictionary *gridChoice = dj(nativeGridMenu,100);
 check([gridChoice[@"incomingTempoBasis"]isEqual:@"native-cue-grid"] &&
       [gridChoice[@"bpmB"]isEqual:@100] &&
       [gridChoice[@"technique"]isEqual:@"filter"] &&
       [gridChoice[@"estimatedBeatDriftBeats"]doubleValue]<.001 &&
       (anchoredCue(recipeFieldsFor(gridChoice)[0][2],gridOne)||anchoredCue(recipeFieldsFor(gridChoice)[0][2],gridTwo)||anchoredCue(recipeFieldsFor(gridChoice)[0][2],gridThree)),
       "confirmed native cue spacing distinguishes the source tempo and keeps the selected source span unchanged");
 check(!dj(response(@[oneGridRow,twoGridRow]),100),
       "two distinct cue positions cannot establish a different tempo basis");
 check(!dj(response(@[oneGridRow,twoGridRow,transition(gridOff,gridPresets,1)]),100),
       "a candidate outside the common incoming grid prevents normalization");
 NSData *reportedGridTwo = overlap(@{@3:@178000,@4:@5267,@5:@10435,@8:@4,@16:@92,@17:@92,@7:@.92});
 NSData *reportedGridThree = overlap(@{@3:@182000,@4:@7876,@5:@10435,@8:@4,@16:@92,@17:@92,@7:@.92});
 check(!dj(response(@[oneGridRow,transition(reportedGridTwo,gridPresets,1),
                      transition(reportedGridThree,gridPresets,1)]),100),
       "a true rate mismatch stays rejected when the cue grid agrees with the reported source tempo");
 check(!dj(nativeGridMenu,5),
       "incoming tempo normalization cannot bypass the verified source length");
 NSData *twoBarDrift=overlap(@{@3:@193334,@4:@7339,@5:@3967,@7:@.94,@8:@2,@16:@121,@17:@133});
 check(!dj(response(@[transition(twoBarDrift,@[computedPreset(preset(1,3),1)],1)]),100),
       "a two-bar filter cannot carry more than a quarter beat of estimated drift");
 check(!dj(response(@[transition(twoBar,@[computedPreset(preset(2,3),1)],1)]),100),
       "two-bar native geometry alone does not establish an outgoing filter or bass handoff");
 NSData *nonbeatWithBars=overlap(@{@3:@150000,@5:@4000,@8:@2,@9:@NO,@16:NSNull.null,@17:NSNull.null});
 p=dj(response(@[transition(nonbeatWithBars,@[computedPreset(preset(1,1),1)],1)]),100);
 check(![p[@"isBeatmatched"]boolValue]&&[p[@"timingPolicy"]isEqual:@"native-nonbeat-filter-handoff-3000-6000ms"],
       "a reported bar count cannot relabel a nonbeat filter as beatmatched");
 NSData *fastNonbeat=overlap(@{@3:@150000,@4:@1000,@5:@4000,@6:@1.01,@7:@1,@8:@0,@9:@NO,@16:NSNull.null,@17:NSNull.null});
 NSData *fastMenu=response(@[transition(fastNonbeat,@[computedPreset(preset(1,1),1)],1)]);
 check(!SGAutoDJStreamingStyleAuditionPlan(fastMenu,@"a",@"b",200,100,100,5,1,@"filter-nonbeat-audition",&error),"nonbeat filter audition rejects any speed change");
 check(![dj(fastMenu,100)[@"djMixCandidate"]boolValue],"automatic short filter cannot authorize tempo changes");
 check(!SGAutoDJStreamingStyleAuditionPlan(response(@[transition(nonbeat,@[computedPreset(preset(1,3),1)],1)]),@"a",@"b",200,100,100,5,1,@"filter-nonbeat-audition",&error),"nonbeat filter audition rejects non-simpleFade preset type");
 NSMutableData *noEQ=[preset(1,1)mutableCopy];b(noEQ,4,hex(@"0800"));
 check(!SGAutoDJStreamingStyleAuditionPlan(response(@[transition(nonbeat,@[computedPreset(noEQ,1)],1)]),@"a",@"b",200,100,100,5,1,@"filter-nonbeat-audition",&error),"nonbeat filter audition rejects missing EQ handoff");
 for (NSNumber *duration in @[@3000,@4000]) {
     NSData *shortOverlap=overlap(@{@3:@150000,@4:@0,@5:duration,@6:@1,@7:@1,@8:@0,@9:@NO});
     NSData *menu=response(@[transition(shortOverlap,@[computedPreset(preset(1,1),1)],1)]);
     NSDictionary *audition=SGAutoDJStreamingStyleAuditionPlan(menu,@"a",@"b",200,100,100,5,1,@"filter-nonbeat-audition",&error);
     check([audition[@"durationMs"]isEqual:duration]&&[audition[@"auditionOnly"]boolValue],"three-second-plus recommendation fade is eligible for a geometry-preserving filter audition");
     check([SGAutoDJStreamingDJPlan(menu,@"a",@"b",200,100,100,5,1,&error)[@"recipeSHA256"]isEqual:audition[@"recipeSHA256"]],"short native recommendation geometry is also valid for automatic filter selection");
 }
 NSData *tooShort=overlap(@{@3:@150000,@4:@1000,@5:@2499,@6:@1,@7:@1,@8:@0,@9:@NO,@16:NSNull.null,@17:NSNull.null});
 NSData *tooShortMenu=response(@[transition(tooShort,@[computedPreset(preset(1,1),1)],1)]);
 check(!SGAutoDJStreamingStyleAuditionPlan(tooShortMenu,@"a",@"b",200,100,100,5,1,@"filter-nonbeat-audition",&error),"nonbeat filter audition rejects overlaps shorter than 3000 ms");
 check(![dj(tooShortMenu,100)[@"djMixCandidate"]boolValue],"automatic short filter preserves the minimum overlap");
 NSData *tooLong=overlap(@{@3:@150000,@4:@1000,@5:@6001,@6:@1,@7:@1,@8:@0,@9:@NO,@16:NSNull.null,@17:NSNull.null});
 NSData *tooLongMenu=response(@[transition(tooLong,@[computedPreset(preset(1,1),1)],1)]);
 check(!SGAutoDJStreamingStyleAuditionPlan(tooLongMenu,@"a",@"b",200,100,100,5,1,@"filter-nonbeat-audition",&error),"nonbeat filter audition rejects overlaps longer than six seconds");
 check(![dj(tooLongMenu,100)[@"djMixCandidate"]boolValue],"automatic short filter preserves the maximum overlap");
 check(!SGAutoDJStreamingStyleAuditionPlan(menu,@"a",@"b",200,100,100,5,1,@"invented-style",&error)&&error.length,"unknown style cannot silently become crossfade");
 check(!SGAutoDJStreamingStyleAuditionPlan(response(@[shortT,longT]),@"a",@"b",200,100,100,5,1,@"loop-four-beat",&error),"loop audition refuses pair without bounded eligible native loop geometry");
 check(!SGAutoDJStreamingStyleAuditionPlan(response(@[transition(four,@[computedPreset(preset(11,4),1)],1)]),@"a",@"b",200,100,100,5,1,@"loop-four-beat",&error),"loop arrangement cannot claim a bass handoff from an EQ-free cut");
 NSMutableSet*selectedTechniques=[NSMutableSet new];BOOL unsafeAutomaticLoop=NO;
 for(uint64_t seed=1;seed<150;seed++){
  p=SGAutoDJStreamingDJPlan(menu,@"a",@"b",200,100,100,5,seed*57371+12345,&error);
  if(p[@"technique"])[selectedTechniques addObject:p[@"technique"]];
  if([p[@"technique"]isEqual:@"loop"])unsafeAutomaticLoop=YES;
  check(![p[@"strategy"]isEqual:@"dance"]&&![p[@"strategy"]isEqual:@"hip-hop"]&&![p[@"strategy"]isEqual:@"pop"],"automatic primary category is a technique rather than genre geometry");
 }
 check(!unsafeAutomaticLoop,"native loop capability without instrumental-phrase proof cannot authorize automatic awkward vocal repeats");
 check([selectedTechniques containsObject:@"filter"]&&[selectedTechniques containsObject:@"reverb"],"eligible native techniques participate in the same selection tier");
 check(![p[@"automaticLoopAvailable"]boolValue]&&[p[@"automaticLoopUnavailableReason"]length],"unselected automatic loop has an explicit evidence limitation");
 NSData*rollO=overlap(@{@3:@170000,@5:@7680,@8:@4,@16:@125,@17:@123,@7:@(125./123.)});
 NSData*rollMenu=response(@[transition(rollO,@[computedPreset(preset(2,3),1)],1)]);
 p=SGAutoDJStreamingStyleAuditionPlan(rollMenu,@"a",@"b",200,100,100,5,1,@"stutter-phrase-end",&error);
 check(p&&[p[@"technique"]isEqual:@"stutter"]&&[p[@"volumeStyleID"]intValue]==7&&[p[@"eqStyleID"]intValue]==1,"short stutter retains native full-overlap and coordinated EQ handoff");
 check(fabs([p[@"rhythmEffectMaxSeconds"]doubleValue]-1.92)<.00001&&[p[@"durationMs"]intValue]==7680,"a short stutter window is distinct from the intact whole native phrase");
 wire=recipeFieldsFor(p);check([wire[0][2]isEqual:rollO],"stutter does not invent a source cue or change native speed mapping");
 NSArray*rollPreset=fields(wire[1][2]);NSArray*blocks=nil;BOOL halvingID=NO;
 for(NSArray*f in rollPreset){if([f[0]intValue]==16)halvingID=[fields(f[2])[0][2]intValue]==5;if([f[0]intValue]==17)blocks=fields(f[2]);}
 check(halvingID&&blocks.count==3,"stutter uses the verified halving-end style with all three expected native beat periods");
 NSArray*starts=@[hex(@"0000403f"),hex(@"0000603f"),hex(@"0000703f")],*ends=@[hex(@"0000603f"),hex(@"0000703f"),hex(@"0000803f")],*periods=@[hex(@"0000803f"),hex(@"0000003f"),hex(@"0000803e")];
 for(NSUInteger i=0;i<blocks.count;i++){NSArray*block=fields(blocks[i][2]);
  check([block[0][2]intValue]==1&&[block[1][2]isEqual:periods[i]]&&[block[2][2]isEqual:starts[i]]&&[block[3][2]isEqual:ends[i]],"native loop periods and ordered final-bar phrase fractions use exact float32 wire values");}
 NSData*slowRoll=overlap(@{@3:@170000,@5:@7680,@8:@4,@16:@125,@17:@123,@6:@.95,@7:@(125.*.95/123.)});
 check(!SGAutoDJStreamingStyleAuditionPlan(response(@[transition(slowRoll,@[computedPreset(preset(2,3),1)],1)]),@"a",@"b",200,100,100,5,1,@"stutter-phrase-end",&error),"slowed outgoing deck cannot turn a nominal1.92s stutter into more than two real seconds");
 NSData*wrongBarSpan=overlap(@{@3:@170000,@5:@6000,@8:@4,@16:@120,@17:@120});
 check(!SGAutoDJStreamingStyleAuditionPlan(response(@[transition(wrongBarSpan,@[computedPreset(preset(1,3),1)],1)]),@"a",@"b",200,100,100,5,1,@"loop-four-beat",&error),"a loop label cannot qualify a six-second span as four120BPM bars");

 // Earlier long phrase selection must win without manufacturing cue geometry.
 NSData*early32=overlap(@{@3:@160000,@5:@32000,@8:@16,@16:@120,@17:@(120./1.02),@7:@1.02});
 NSData*earlyT=transition(early32,@[computedPreset(preset(2,3),1)],1);
 NSData*late8=overlap(@{@3:@192000,@5:@8000,@8:@4,@16:@120,@17:@120});
 NSData*lateT=transition(late8,@[computedPreset(preset(1,3),1)],1);
 for(uint64_t seed=1;seed<=32;seed++){
  p=SGAutoDJStreamingDJPlan(response(@[lateT,earlyT]),@"a",@"b",200,100,100,5,seed,NULL);
  check([p[@"earlyLongMixCandidate"]boolValue]&&[p[@"durationMs"]intValue]==32000&&[p[@"startAms"]intValue]==160000,
        "safe native32s phrase starts40s before end across selection seeds");
  check(anchoredCue(recipeFieldsFor(p)[0][2],early32),"long preference preserves source cue and native phrase at incoming source speed");
 }
 NSData *earlier8=overlap(@{@3:@176000,@5:@16000,@8:@8,@16:@120,@17:@120});
 NSData *earlierFilter=transition(earlier8,@[computedPreset(preset(1,3),1)],1);
 NSData *sameLengthChoices=response(@[lateT,earlierFilter]);
 for(uint64_t seed=1;seed<=12;seed++){
   NSDictionary *selected=SGAutoDJStreamingCurrentDJPlan(sameLengthChoices,@"a",@"b",200,100,200,100,5,seed,NO,NULL,NULL);
   check([selected[@"startAms"] isEqual:@176000]&&[selected[@"durationMs"] isEqual:@16000]&&
         [selected[@"isBeatmatched"] isEqual:@YES]&&[selected[@"outgoingOnlyEffects"] unsignedIntValue]!=0&&
         [recipeFieldsFor(selected)[0][2] isEqual:earlier8],
         "aligned beatmatched effect starts 24 seconds before the end using the original native cue");
 }
 NSData *fullOverlapMenu=response(@[transition(earlier8,@[computedPreset(preset(2,3),1)],1)]);
 NSDictionary *fullOverlapFilter=SGAutoDJStreamingCurrentDJPlan(fullOverlapMenu,@"a",@"b",200,100,200,100,5,1,NO,NULL,NULL);
 check([fullOverlapFilter[@"technique"]isEqual:@"filter"]&&
       [fullOverlapFilter[@"volumeStyleID"]isEqual:@7]&&[fullOverlapFilter[@"eqStyleID"]isEqual:@1]&&
       [fullOverlapFilter[@"outgoingOnlyEffects"]unsignedIntValue]==SGAutoDJEffectFilter&&
       [recipeFieldsFor(fullOverlapFilter)[0][2]isEqual:earlier8],
       "automatic matched-tempo full overlap adds an outgoing filter and preserves the bass handoff and native cues");
 NSData *outro16=overlap(@{@3:@168000,@5:@32000,@8:@16,@16:@120,@17:@120});
 NSData *outro16Early=overlap(@{@3:@160000,@5:@32000,@8:@16,@16:@120,@17:@120});
 NSDictionary *wholeOutro=dj(response(@[transition(outro16,@[computedPreset(preset(2,3),1)],1)]),100);
 NSDictionary *omittedOutro=dj(response(@[transition(outro16Early,@[computedPreset(preset(2,3),1)],1)]),100);
 check([wholeOutro[@"durationBars"] isEqual:@16] && [wholeOutro[@"outgoingOnlyEffects"] unsignedIntValue] &&
       [wholeOutro[@"selectionScore"] doubleValue]-[omittedOutro[@"selectionScore"] doubleValue] >= 4.,
       "a 16-bar full-overlap effect that plays out the outro outranks the same effect discarding eight seconds");
 NSData *unshiftableOverlap=overlap(@{@3:@194000,@5:@8000,@8:@4,@16:@120,@17:@120});
 NSData *shiftable=overlap(@{@3:@182000,@5:@8000,@8:@4,@16:@120,@17:@120});
 NSDictionary *fit=SGAutoDJStreamingCurrentRetimedPlan(response(@[
     transition(unshiftableOverlap,@[computedPreset(preset(1,3),1)],1),
     transition(shiftable,@[computedPreset(preset(1,3),1)],1)]),@"a",@"b",210,100,100,5,181,1,NO,NULL,NULL);
 check([fit[@"startAms"]isEqual:@172000]&&[fit[@"presentationShiftMilliseconds"]isEqual:@10000]&&
       [fit[@"durationMs"]isEqual:@8000],
       "recovery ranks a shiftable filter even when the first supplied native cue needs too many bars");
 // Single -> first recommendation, with a shorter player clock than the catalogue.
 NSData *singleMenu=response(@[transition(overlap(@{@3:@58870,@4:@0,@5:@4000,@8:@0,@9:@NO,@16:@120,@17:@120}),
     @[computedPreset(preset(2,1),1)],1)]);
 NSDictionary *singleFit=SGAutoDJStreamingCurrentRetimedPlan(singleMenu,@"a",@"b",62.87,180,0,8,52.22,1,YES,NULL,NULL);
 check([singleFit[@"djMixCandidate"] boolValue] && [singleFit[@"durationMs"] doubleValue]>=2000 &&
       [singleFit[@"startAms"] doubleValue]+[singleFit[@"durationMs"] doubleValue]<=52220 &&
       [singleFit[@"startBms"] intValue]==0,"single to recommended uses bounded filter when only a clean retimed fade fits");
 check(!SGAutoDJStreamingCurrentRetimedPlan(singleMenu,@"a",@"b",62.87,180,51,8,52.22,1,YES,NULL,NULL),
       "single recovery never writes after the outgoing cue");
 NSData *alignedTempo8=overlap(@{@3:@176000,@5:@8000,@8:@4,@16:@120,@17:@(120./1.02),@7:@1.02});
 NSDictionary *cleanPhrase=dj(response(@[transition(alignedTempo8,@[computedPreset(preset(2,3),1)],1)]),100);
 NSDictionary *accentedPhrase=dj(response(@[transition(alignedTempo8,@[computedPreset(preset(1,3),1)],1)]),100);
 double cleanScore=[cleanPhrase[@"selectionScore"]doubleValue]-.03*[cleanPhrase[@"strategyQuality"]doubleValue];
 double accentedScore=[accentedPhrase[@"selectionScore"]doubleValue]-.03*[accentedPhrase[@"strategyQuality"]doubleValue];
 check([cleanPhrase[@"technique"]isEqual:@"slow-down-speed-up"]&&
       [accentedPhrase[@"outgoingOnlyEffects"]unsignedIntValue]!=0&&fabs(accentedScore-cleanScore-1.0)<.0001,
       "known native bass EQ handoff receives ranking preference over its outgoing effect sibling");
 NSString *vocalOut= @"spotify:track:2kn0fLwt9QRorHuGdmk6ze", *vocalIn=@"spotify:track:3J31Ng3dKKJ6sEHDtV9hSp";
 NSData *vocalOverlap=overlap(@{@3:@190000,@5:@6000,@8:@4,@16:@160,@17:@156,@7:@(160./156.),@10:vocalOut,@11:vocalIn});
 NSData *vocalResponse=response(@[transition(vocalOverlap,@[computedPreset(preset(2,3),1)],1)]);
 NSString *vocalError=nil; NSDictionary *unscoredVocal=SGAutoDJStreamingDJPlan(vocalResponse,vocalOut,vocalIn,240,120,100,5,1,&vocalError);
 NSDictionary *explicitOut=@{@"start":@194,@"end":@199,@"weight":@1};
 testLyrics=@{[vocalOut substringFromIndex:@"spotify:track:".length]:@[explicitOut]};
 NSDictionary *explicitVocal=SGAutoDJStreamingDJPlan(vocalResponse,vocalOut,vocalIn,240,120,100,5,1,NULL);
 NSDictionary *estimatedOut=@{@"start":@194,@"end":@199,@"weight":@.5};
 testLyrics=@{[vocalOut substringFromIndex:@"spotify:track:".length]:@[estimatedOut]};
 NSDictionary *estimatedVocal=SGAutoDJStreamingDJPlan(vocalResponse,vocalOut,vocalIn,240,120,100,5,1,NULL);
 check(unscoredVocal&&explicitVocal&&estimatedVocal&&
       [explicitVocal[@"selectionScore"]doubleValue] <= [unscoredVocal[@"selectionScore"]doubleValue]-7.9&&
       fabs(([unscoredVocal[@"selectionScore"]doubleValue]-[estimatedVocal[@"selectionScore"]doubleValue])-4.)<.001,
       "exact word-timed vocal phrases penalize an outgoing mid-phrase handoff; estimated line timing counts at half weight");
 double incomingCue=[unscoredVocal[@"startBms"] doubleValue]/1000.;
 testLyrics=@{[vocalOut substringFromIndex:14]:@[@{@"start":@191,@"end":@194,@"weight":@1}],
              [vocalIn substringFromIndex:14]:@[@{@"start":@(incomingCue+1),@"end":@(incomingCue+4),@"weight":@1}]};
 NSDictionary *clash=SGAutoDJStreamingDJPlan(vocalResponse,vocalOut,vocalIn,240,120,100,5,1,NULL);
 check(clash && [clash[@"selectionScore"] doubleValue] < [unscoredVocal[@"selectionScore"] doubleValue]-8,
       "overlapping vocals inside the mix lower its score even when both cue boundaries are clear");
 testLyrics=nil;
 NSDictionary *shiftWithoutLyrics=SGAutoDJStreamingCurrentRetimedPlan(vocalResponse,vocalOut,vocalIn,240,120,
     100,5,195,1,NO,NULL,NULL);
 testLyrics=@{[vocalOut substringFromIndex:14]:@[@{@"start":@194.25,@"end":@194.75,@"weight":@1}]};
 NSDictionary *shiftWithLyrics=SGAutoDJStreamingCurrentRetimedPlan(vocalResponse,vocalOut,vocalIn,240,120,
     100,5,195,1,NO,NULL,NULL);
 check([shiftWithoutLyrics[@"startAms"]isEqual:@188500]&&[shiftWithLyrics[@"startAms"]isEqual:@187000],
       "recovery moves one more whole bar to avoid cutting a known sung phrase");
 testLyrics=@{[vocalOut substringFromIndex:14]:@[@{@"start":@174,@"end":@192,@"weight":@1}],
              [vocalIn substringFromIndex:14]:@[@{@"start":@0,@"end":@12,@"weight":@1}]};
 NSDictionary *vocalTail=SGAutoDJStreamingCurrentRetimedPlan(vocalResponse,vocalOut,vocalIn,240,120,
     100,5,195.5,1,NO,NULL,NULL);
 check([vocalTail[@"postVocalTailHandoff"] boolValue] && [vocalTail[@"startAms"] doubleValue]>=192150 &&
       [vocalTail[@"durationMs"] doubleValue]>=2000 && [vocalTail[@"effectVariant"] isEqual:@"native-filter-out"],
       "a rejected whole-bar retime recovers as a clean post-vocal tail");
 // Mirándote → Dale Don Dale: phone timings, synthetic native response.
 NSString *gapA=@"spotify:track:0gxbA4bZN8KyNHsCUfNvyr", *gapB=@"spotify:track:1PZrHbJjt5t7dP9OGRxcD0";
 for (NSNumber *longMix in @[@NO,@YES]) {
 [NSUserDefaults.standardUserDefaults setVolatileDomain:@{@"spotifyglass.automix.longOverlap":longMix} forName:NSArgumentDomain];
 NSData *gapMenu=response(@[transition(overlap(@{@3:(longMix.boolValue ? @124000 : @110000),@5:@8000,@8:@4,@10:gapA,@11:gapB}),
     @[computedPreset(preset(2,3),1)],1)]);
 NSArray *gapLines=@[@{@"start":@90,@"end":@99.124,@"weight":@.5},
     @{@"start":@99.125,@"end":@100.375,@"weight":@.5},@{@"start":@101.542,@"end":@104.515,@"weight":@.5}];
 testLyrics=@{[gapA substringFromIndex:14]:gapLines,[gapB substringFromIndex:14]:@[@{@"start":@2.603,@"end":@3.324,@"weight":@1}]};
 for (NSNumber *mode in @[@YES,@NO]) {
     NSDictionary *g=SGAutoDJStreamingCurrentRetimedPlan(gapMenu,gapA,gapB,135.914,206,12,5,103.02,1,mode.boolValue,NULL,NULL);
     double end=[g[@"startAms"] doubleValue]+[g[@"durationMs"] doubleValue];
     check([g[@"djMixCandidate"] boolValue] && [g[@"effectVariant"] isEqual:@"native-filter-out"] &&
           [g[@"startBms"] isEqual:@0] && end>=100525 && end<=101392 && [g[@"durationMs"] doubleValue]>=2000 &&
           [g[@"durationMs"] doubleValue]<=2453,"short window ends in a vocal: finish in the previous gap over B's intro");
 }
 check(!SGAutoDJStreamingCurrentRetimedPlan(gapMenu,gapA,gapB,135.914,206,98,5,103.02,1,YES,NULL,NULL),
       "no late filter if the remaining window is shorter than the required lead and overlap");
 testLyrics=@{[gapA substringFromIndex:14]:gapLines,[gapB substringFromIndex:14]:@[@{@"start":@0,@"end":@4,@"weight":@1}]};
 check(!SGAutoDJStreamingCurrentRetimedPlan(gapMenu,gapA,gapB,135.914,206,12,5,103.02,1,YES,NULL,NULL),
       "no gap filter when incoming vocals start immediately");
 }
 [NSUserDefaults.standardUserDefaults setVolatileDomain:@{@"spotifyglass.automix.longOverlap":@NO} forName:NSArgumentDomain];
 testLyrics=nil;
 NSData *twoDeckOverlap=overlap(@{@3:@180000,@4:@8000,@5:@16000,@8:@8,@16:@120,@17:@120,@10:vocalOut,@11:vocalIn});
 NSData *twoDeckMenu=response(@[transition(twoDeckOverlap,@[computedPreset(preset(2,3),1)],1)]);
 testLyrics=@{[vocalOut substringFromIndex:14]:@[@{@"start":@165,@"end":@184,@"weight":@1}]};
 testModelActivity=@{vocalIn:@[@{@"start":@8.2,@"end":@26,@"weight":@1}]};
 testMusicMaps=@{vocalIn:@{@"sourceEnd":@120,@"barStarts":@[@0,@2,@4,@6,@8]}};
 NSDictionary *twoDeck=SGAutoDJStreamingCurrentRetimedPlan(twoDeckMenu,vocalOut,vocalIn,240,120,
     100,5,194,1,NO,NULL,NULL);
 check([twoDeck[@"startBms"] isEqual:@0] && [twoDeck[@"durationBars"] isEqual:@4] &&
       [twoDeck[@"timedLyricCoverage"] isEqual:@"outgoing-only"],
       "the incoming separated stem moves B onto its earlier instrumental grid and shortens the eight-bar blend");
 testMusicMaps=nil;testModelActivity=nil;
 testLyrics=@{[vocalOut substringFromIndex:14]:@[@{@"start":@193,@"end":@198,@"weight":@1}],
             [vocalIn substringFromIndex:14]:@[@{@"start":@4,@"end":@7,@"weight":@1}]};
 NSData *duckOverlap=overlap(@{@3:@192000,@4:@0,@5:@8000,@8:@4,@16:@120,@17:@120,@10:vocalOut,@11:vocalIn});
 NSDictionary *duck=SGAutoDJStreamingDJPlan(response(@[transition(duckOverlap,@[computedPreset(preset(2,3),1)],1)]),
     vocalOut,vocalIn,240,120,100,5,1,NULL);
 check([duck[@"outgoingVocalDuckFraction"] isKindOfClass:NSNumber.class] &&
       fabs([duck[@"outgoingVocalDuckFraction"] doubleValue]-.375)<.001,
       "a four-bar blend starts the vocal duck two beats before the incoming verse");
 testLyrics=nil;
 NSData *longVocalCue=overlap(@{@3:@160000,@5:@32000,@8:@16,@16:@120,@17:@120,@10:vocalOut,@11:vocalIn});
 NSData *shortVocalCue=overlap(@{@3:@192000,@5:@8000,@8:@4,@16:@120,@17:@120,@10:vocalOut,@11:vocalIn});
 NSData *vocalMenu=response(@[transition(longVocalCue,@[computedPreset(preset(1,3),1)],1),
     transition(shortVocalCue,@[computedPreset(preset(1,3),1)],1)]);
 NSDictionary *instrumentalPlan=SGAutoDJStreamingDJPlan(vocalMenu,vocalOut,vocalIn,200,120,100,5,1,NULL);
 testLyrics=@{[vocalOut substringFromIndex:14]:@[@{@"start":@165,@"end":@170,@"weight":@1}],
              [vocalIn substringFromIndex:14]:@[@{@"start":@5,@"end":@10,@"weight":@1}]};
 NSDictionary *clearHandoff=SGAutoDJStreamingDJPlan(vocalMenu,vocalOut,vocalIn,200,120,100,5,1,NULL);
 check([instrumentalPlan[@"startAms"]isEqual:@160000]&&[clearHandoff[@"startAms"]isEqual:@192000]&&
       [recipeFieldsFor(clearHandoff)[0][2]isEqual:shortVocalCue],
       "five seconds of overlapping vocals give the shorter clean phrase priority over the sustained mix");
 check([instrumentalPlan[@"timedLyricCoverage"] isEqual:@"unavailable"] && !instrumentalPlan[@"vocalEvidencePenalty"] &&
       [clearHandoff[@"timedLyricCoverage"] isEqual:@"both-tracks"],
       "selection reports actual lyric coverage without treating absent timing as an instrumental track");
 NSDictionary *outroLine=@{@"start":@193,@"end":@197,@"weight":@1};
 testLyrics=@{[vocalOut substringFromIndex:14]:@[outroLine]};
 NSDictionary *intactOutro=SGAutoDJStreamingDJPlan(vocalMenu,vocalOut,vocalIn,200,120,100,5,1,NULL);
 check([intactOutro[@"startAms"] isEqual:@192000] && [intactOutro[@"timedLyricCoverage"] isEqual:@"outgoing-only"] &&
       [intactOutro[@"vocalEvidencePenalty"] isEqual:@0],
       "keep a known sung outro instead of starting a 32-second overlap that would omit the line completely");
 testLyrics=@{[vocalOut substringFromIndex:14]:@[@{@"start":@201,@"end":@208,@"weight":@1}]};
 NSDictionary *unreachableOutro=SGAutoDJStreamingDJPlan(vocalMenu,vocalOut,vocalIn,200,120,100,5,1,NULL);
 check([unreachableOutro[@"startAms"] isEqual:@160000] && [unreachableOutro[@"durationMs"] isEqual:@32000],
       "prefer a complete 16-bar transition when neither playable option would reach the later lyric");
 testLyrics=nil;
 testModelActivity=@{vocalOut:@[@{@"start":@193,@"end":@197,@"weight":@.5}]};
 NSDictionary *modelOutro=SGAutoDJStreamingDJPlan(vocalMenu,vocalOut,vocalIn,200,120,100,5,1,NULL);
 check([modelOutro[@"startAms"] isEqual:@192000] && [modelOutro[@"separatedVocalActivity"] isEqual:@"outgoing-only"] &&
       [modelOutro[@"timedLyricCoverage"] isEqual:@"unavailable"],
       "matched-file vocal activity preserves the outro even with no timed lyrics on either track");
 testLyrics=@{[vocalOut substringFromIndex:14]:@[explicitOut]};
 testModelActivity=@{vocalOut:@[estimatedOut]};
 NSDictionary *coincident=SGAutoDJStreamingDJPlan(vocalResponse,vocalOut,vocalIn,240,120,100,5,1,NULL);
 check([coincident[@"vocalEvidencePenalty"] isEqual:explicitVocal[@"vocalEvidencePenalty"]],
       "separated vocal activity covering a timed lyric does not charge twice for cutting the same words");
 testModelActivity=nil; testLyrics=nil;
 NSDictionary *phraseExit=@{@"phraseStarts":@[@192],@"sourceEnd":@200};
 NSDictionary *sectionEntry=@{@"sectionStarts":@[@0],@"sourceEnd":@120};
 testMusicMaps=@{vocalOut:phraseExit,vocalIn:sectionEntry};
 NSDictionary *sectionPair=SGAutoDJStreamingDJPlan(vocalMenu,vocalOut,vocalIn,200,120,100,5,1,NULL);
 check([sectionPair[@"startAms"] isEqual:@192000] && [sectionPair[@"musicUnderstandingCoverage"] isEqual:@"both-tracks"] &&
       [sectionPair[@"musicUnderstandingBoundaryScore"] doubleValue]>=6 &&
       [recipeFieldsFor(sectionPair)[0][2] isEqual:shortVocalCue],
       "A phrase and B section aligned at the same instant prioritize the intact native cue over a longer unmatched one");
 testMusicMaps=@{vocalOut:phraseExit};
 NSDictionary *oneSide=SGAutoDJStreamingDJPlan(vocalMenu,vocalOut,vocalIn,200,120,100,5,1,NULL);
 check([oneSide[@"durationBars"] isEqual:@16] && [oneSide[@"musicUnderstandingCoverage"] isEqual:@"outgoing-only"],
       "a landmark on only one deck is not two-track alignment evidence");
 testMusicMaps=@{vocalOut:@{@"phraseStarts":@[@192],@"sourceEnd":@200,@"vocals":@[@{@"start":@192,@"end":@195,@"weight":@1}]},
     vocalIn:@{@"sectionStarts":@[@0],@"sourceEnd":@120,@"vocals":@[@{@"start":@0,@"end":@3,@"weight":@1}]}};
 NSData *completeLongCue=overlap(@{@3:@168000,@5:@32000,@8:@16,@16:@120,@17:@120,@10:vocalOut,@11:vocalIn});
 NSData *clashMenu=response(@[transition(completeLongCue,@[computedPreset(preset(1,3),1)],1),
     transition(shortVocalCue,@[computedPreset(preset(1,3),1)],1)]);
 NSDictionary *avoidMappedVocals=SGAutoDJStreamingDJPlan(clashMenu,vocalOut,vocalIn,200,120,100,5,1,NULL);
 check([avoidMappedVocals[@"startAms"] isEqual:@168000] && [avoidMappedVocals[@"timedLyricCoverage"] isEqual:@"unavailable"],
       "model vocals on both decks protect sung lines before rewarding an otherwise aligned structural handoff");
 testMusicMaps=@{vocalOut:@{@"sourceEnd":@240,@"phraseStarts":@[@187]},
     vocalIn:@{@"sourceEnd":@120,@"sectionStarts":@[@(incomingCue)]}};
 NSDictionary *mappedRecovery=SGAutoDJStreamingCurrentRetimedPlan(vocalResponse,vocalOut,vocalIn,240,120,
     100,5,195,1,NO,NULL,NULL);
 check([mappedRecovery[@"startAms"] isEqual:@187000] && [mappedRecovery[@"startBms"] isEqual:shiftWithoutLyrics[@"startBms"]] &&
       [mappedRecovery[@"durationMs"] isEqual:shiftWithoutLyrics[@"durationMs"]],
       "countdown recovery can select the preceding whole bar with aligned source phrases while preserving B and the span");
 testLyrics=@{[vocalOut substringFromIndex:14]:@[@{@"start":@193.1,@"end":@194,@"weight":@1}]};
 NSDictionary *keepRecoveryLine=SGAutoDJStreamingCurrentRetimedPlan(vocalResponse,vocalOut,vocalIn,240,120,
     100,5,195,1,NO,NULL,NULL);
 check([keepRecoveryLine[@"startAms"] isEqual:@188500],
       "a structural marker never moves the exit backward over a known sung line");
 testLyrics=nil;
 testMusicMaps=nil;
 NSData *wordAtEnd=overlap(@{@3:@180000,@4:@0,@5:@6000,@8:@4,@16:@160,@17:@160,@10:vocalOut,@11:vocalIn});
 NSData *wordMenu=response(@[transition(wordAtEnd,@[computedPreset(preset(1,3),1)],1)]);
 NSDictionary *tailLines=@{[vocalOut substringFromIndex:14]:@[@{@"start":@185.3,@"end":@185.95,@"weight":@1}],
     [vocalIn substringFromIndex:14]:@[@{@"start":@6.1,@"end":@7.5,@"weight":@1}]};
 BOOL tailWasEligible=NO, protectedWords=YES;
 for (int k=1;k<=80;k++) {
     uint64_t seed=57371u*k+12345u;
     testLyrics=nil;
     NSDictionary *plain=SGAutoDJStreamingDJPlan(wordMenu,vocalOut,vocalIn,200,120,100,5,seed,NULL);
     unsigned tails=SGAutoDJEffectEcho|SGAutoDJEffectReverb;
     tailWasEligible |= ([plain[@"outgoingOnlyEffects"] unsignedIntValue]&tails)!=0;
     testLyrics=tailLines;
     NSDictionary *vocalPlan=SGAutoDJStreamingDJPlan(wordMenu,vocalOut,vocalIn,200,120,100,5,seed,NULL);
     protectedWords &= [vocalPlan[@"djMixCandidate"] boolValue] && !([vocalPlan[@"outgoingOnlyEffects"] unsignedIntValue]&tails);
 }
 check(tailWasEligible&&protectedWords,
       "streaming lyric timing keeps a real echo/reverb tail off the next sung word while retaining the mix");
 testLyrics=nil;
 NSData *nearQuarterDrift=overlap(@{@3:@168000,@5:@32000,@8:@16,@16:@120,@17:@120.4});
 NSData *tightAtTail=overlap(@{@3:@192000,@5:@8000,@8:@4,@16:@120,@17:@120});
 NSData *longDriftMenu=response(@[transition(nearQuarterDrift,@[computedPreset(preset(1,3),1)],1),
     transition(tightAtTail,@[computedPreset(preset(1,3),1)],1)]);
 NSDictionary *tighterTiming=dj(longDriftMenu,100);
 check([tighterTiming[@"durationBars"] isEqual:@4] && [tighterTiming[@"estimatedBeatDriftBeats"] doubleValue] < .001,
       "streaming-only ranking prefers four tight bars to sixteen slipping one fifth of a beat");
 NSData *nearLimitTempo8=overlap(@{@3:@176000,@5:@8000,@8:@4,@16:@120,@17:@121.4,@7:@1});
 NSData *tightTempo8=overlap(@{@3:@176000,@5:@8000,@8:@4,@16:@120,@17:@120,@7:@1});
 for(uint64_t seed=1;seed<=24;seed++){
   NSDictionary *ranked=dj(response(@[
       transition(nearLimitTempo8,@[computedPreset(preset(2,3),1)],1),
       transition(tightTempo8,@[computedPreset(preset(2,3),1)],1)]),100);
   check([ranked[@"estimatedBeatDriftBeats"]doubleValue]<.01&&
         [recipeFieldsFor(ranked)[0][2]isEqual:tightTempo8],
         "a tightly aligned native phrase outranks a higher-ranked cue with tolerated residual drift");
 }
 check(![dj(response(@[earlyT,lateT]),20)[@"earlyLongMixCandidate"]boolValue],"incoming bounds defeat long preference");
 NSData*drift=overlap(@{@3:@160000,@5:@32000,@8:@16,@16:@120,@17:@120,@7:@1.02});
 p=dj(response(@[transition(drift,@[computedPreset(preset(2,3),1)],1),lateT]),100);
 check(![p[@"earlyLongMixCandidate"]boolValue],"two percent residual tempo drift cannot qualify long preference");
 NSData*nearThreshold16=overlap(@{@3:@160000,@5:@32000,@8:@16,@16:@120,@17:@(120./1.0045),@7:@1.0045});
 p=dj(response(@[transition(nearThreshold16,@[computedPreset(preset(2,3),1)],1),lateT]),100);
 check(![p[@"earlyLongMixCandidate"]boolValue]&&[p[@"durationBars"]intValue]==4&&
       [p[@"estimatedBeatDriftBeats"]doubleValue]<=.25,
       "16-bar candidate at 0.45 percent residual drift is excluded from long preference above quarter-beat slip");
 NSData*midTrack=overlap(@{@3:@120000,@5:@32000,@8:@16,@16:@120,@17:@(120./1.02),@7:@1.02});
 check([dj(response(@[transition(midTrack,@[computedPreset(preset(2,3),1)],1),lateT]),100)[@"startAms"]isEqual:@192000],
       "a long blend that discards 48 seconds loses to an aligned outro");
 check(![dj(response(@[earlyT]),100)[@"listeningVerified"]boolValue],"duration preference remains unverified audio");

 // A rejected technique must not survive as the only conservative fallback.
 // Inspect the encoded preset, not merely the public technique label.
 NSMutableData *onlyLoop=[preset(2,3)mutableCopy];b(onlyLoop,16,hex(@"0802"));
 NSData *loopOnly=response(@[transition(late8,@[computedPreset(onlyLoop,1)],1)]);
 check(!dj(loopOnly,100),"automatic DJ rejects an original loop without content evidence even when no alternatives exist");
 check(!planAt(loopOnly,200,100,100,5,1),"legacy automatic planner cannot bypass the same loop admission");
 NSMutableData *onlyStutter=[preset(2,3)mutableCopy];b(onlyStutter,16,hex(@"0805"));
 NSData *shortRhythm=overlap(@{@3:@190000,@5:@2000,@8:@4,@16:@480,@17:@480});
 NSData *stutterOnly=response(@[transition(shortRhythm,@[computedPreset(onlyStutter,1)],1)]);
 check(!dj(stutterOnly,100),"missing render-window proof cannot qualify an original short stutter");
 check(!planAt(stutterOnly,200,100,100,5,1),"legacy automatic planner cannot admit an unverified short stutter");
 for(uint64_t seed=0;seed<32;++seed){
  p=SGAutoDJStreamingDJPlan(rollMenu,@"a",@"b",200,100,100,5,seed,NULL);
  check(p&&([p[@"effects"]unsignedIntValue]&(SGAutoDJEffectLoop|SGAutoDJEffectStutter))==0,
        "no-qualified-techniques cohort cannot leak an audition-only rhythm effect into fallback");
  NSArray *encoded=recipeFieldsFor(p);
  check([encoded[1][2]isEqual:preset(2,3)],"safe fallback retains actual effect-free native preset bytes");
 }
 p=SGAutoDJStreamingDJPlan(response(@[transition(late8,@[computedPreset(onlyLoop,1)],1),shortT]),@"a",@"b",200,100,100,5,1,NULL);
 check(p&&([p[@"effects"]unsignedIntValue]&(SGAutoDJEffectLoop|SGAutoDJEffectStutter))==0,
       "safe shorter fallback wins over inadmissible original loop");
 NSData *laterLongO=overlap(@{@3:@175000,@5:@16000,@8:@8,@7:@.98});
 NSData *laterLongT=transition(laterLongO,@[computedPreset(preset(2,3),.5)],1);
 p=SGAutoDJStreamingDJPlanWithEarliestExit(response(@[longT,laterLongT]),@"a",@"b",200,100,100,5,1,170,NULL);
 check([p[@"startAms"]intValue]==175000&&[p[@"earliestAllowedExitSourceSeconds"]doubleValue]==170,"earliest exit excludes earlier valid choice and selects a later choice");
 check(!SGAutoDJStreamingDJPlanWithEarliestExit(response(@[longT,laterLongT]),@"a",@"b",200,100,100,5,1,180,NULL),"all candidates before earliest exit return nil");
 check(!SGAutoDJStreamingDJPlanWithEarliestExit(response(@[longT]),@"a",@"b",200,100,100,5,1,NAN,NULL),"NaN earliest exit is rejected");
 check(!SGAutoDJStreamingDJPlanWithEarliestExit(response(@[longT]),@"a",@"b",200,100,100,5,1,-1,NULL),"negative earliest exit is rejected");
 p=SGAutoDJStreamingDJPlanWithEarliestExit(response(@[longT]),@"a",@"b",200,100,100,5,1,160,NULL);
 check([p[@"startAms"]intValue]==160000,"earliest exit is independent of playback position and an exact boundary passes");
 NSData *adjustedO=overlap(@{@3:@160000,@4:@7000,@5:@16000,@6:@.98,@7:@1.02,@8:@8,@9:@YES,@16:@120,@17:@(120.*.98/1.02)});
 p=SGAutoDJStreamingPlan(response(@[transition(adjustedO,@[computedPreset(preset(2,3),.5)],1)]),@"a",@"b",200,100,100,5,1,NULL);
 check(fabs([p[@"incomingEndSourceSeconds"]doubleValue]-(7+16*1.02/.98))<.0001&&fabs([p[@"renderDurationSeconds"]doubleValue]-16/.98)<.0001&&fabs([p[@"renderDurationSeconds"]doubleValue]-[p[@"durationMs"]doubleValue]/1000.)>.1,"beatmatched incoming span and rendered duration apply outgoing and incoming speed ratios");
 check([p[@"bpmA"]isKindOfClass:NSNumber.class]&&[p[@"bpmB"]isKindOfClass:NSNumber.class],"present BPM values are emitted as numbers");
 NSDictionary *adjustedDJ=dj(response(@[transition(adjustedO,@[computedPreset(preset(2,3),.5)],1)]),100);
 // Rank-zero aligned tempo fixture: the 22s target measures elapsed audio,
 // including the 0.98x render speed, and the early-cue preference is capped.
 double durationAndRateScore=[adjustedDJ[@"selectionScore"]doubleValue]-.03*[adjustedDJ[@"strategyQuality"]doubleValue];
 const double expectedScore=90+4-.18*24+1.5+2+.35*(16/.98-8)-.25*(28-16/.98)-40*fmax(fabs(log(.98)),fabs(log(1.02)));
 check([adjustedDJ[@"technique"]isEqual:@"slow-down-speed-up"]&&fabs(durationAndRateScore-expectedScore)<.0001,
       "tempo and long-mix preferences rank using elapsed playback time");
 NSData *missingBpm=overlap(@{@3:@180000,@5:@5000,@8:@0,@9:@NO,@16:NSNull.null,@17:NSNull.null});
 p=SGAutoDJStreamingPlan(response(@[transition(missingBpm,@[computedPreset(preset(1,1),1)],1)]),@"a",@"b",200,100,100,5,1,NULL);
 check(p&&[p[@"bpmA"]isKindOfClass:NSNull.class]&&[p[@"bpmB"]isKindOfClass:NSNull.class],"missing BPM values are emitted as NSNull");
 // Replay both recorded arrangements against the same native playlist response.
 NSData *danzaFixture=[NSData dataWithContentsOfFile:@"fixtures/danza-que-playlist-native.pb"];
 NSString *danzaURI=@"spotify:track:2a1o6ZejUi8U3wzzOtCOYw", *queURI=@"spotify:track:5dSWNkk66Gez4AM1kpZPiu";
 NSDictionary *playlist=SGAutoDJSpotifyMenuPlan(danzaFixture,danzaURI,queURI,216,169.997,0,YES);
 NSDictionary *defaultMenu=SGAutoDJSpotifyMenuPlan(danzaFixture,danzaURI,queURI,216,169.997,0,NO);
 check([playlist[@"durationBars"]isEqual:@16] && [playlist[@"durationMs"]isEqual:@29538] &&
       [playlist[@"nativeTransitionRank"]isEqual:@13] && [playlist[@"startBms"]isEqual:@149] &&
       [playlist[@"presetID"]isEqual:@18] && [playlist[@"effectVariant"]isEqual:@"native-original"] &&
       [defaultMenu[@"nativeTransitionRank"]isEqual:@0] && [defaultMenu[@"durationMs"]isEqual:@3692],
       "playlist mode retains Spotify first available preset and original timing within chosen length");
 check(!SGAutoDJSpotifyMenuPlan(danzaFixture,queURI,danzaURI,216,169.997,0,YES) &&
       !SGAutoDJSpotifyMenuPlan(danzaFixture,danzaURI,queURI,216,169.997,210,YES) &&
       !SGAutoDJSpotifyMenuPlan(danzaFixture,danzaURI,queURI,216,1,0,YES) &&
       !SGAutoDJSpotifyMenuPlan([danzaFixture subdataWithRange:NSMakeRange(0,50)],danzaURI,queURI,216,169.997,0,YES),
       "playlist mode rejects wrong pair, expired cues, invalid bounds and truncated replies");
#if __has_include("selected-menu.inc")
 NSData *filtered=selectedMenu(danzaFixture,playlist);
 NSArray *before=SGPBParse(SGPBFirst(SGPBParse(danzaFixture),1).payload);
 NSArray *after=SGPBParse(SGPBFirst(SGPBParse(filtered),1).payload);
 NSArray *sourceFields=SGPBParse(((SGPBField *)before[13]).payload);
 NSArray *targetFields=SGPBParse(SGPBFirst(after,1).payload);
 check(anchoredCue(SGPBFirst(targetFields,1).payload,SGPBFirst(sourceFields,1).payload) &&
       [SGPBFirst(sourceFields,3).payload isEqual:SGPBFirst(targetFields,3).payload] &&
       [SGPBFirst(sourceFields,2).payload isEqual:SGPBFirst(targetFields,2).payload],
       "player callback preserves source spans, original preset including FX, and score");
 NSUInteger remainingRows=0,remainingPresets=0;
 for (SGPBField *item in after) if (item.number==1) remainingRows++;
 for (SGPBField *item in targetFields) if (item.number==3) remainingPresets++;
 check(remainingRows==1 && remainingPresets==1,"callback delivers only the admitted native choice");
 NSMutableDictionary *wrong=[playlist mutableCopy];
 wrong[@"nativeTransitionRank"]=@0;
 check(!selectedMenu(danzaFixture,wrong),"wrong native rank cannot swap in an unrelated cue or preset");
#endif
 NSString *danzaLong=@"659dfd7efe65ef82bc34c5ad38e0a09874dc622cfe3a461e50c7452853d08793";
 NSDictionary *danzaPinned=SGAutoDJStreamingPhraseAlignedEQAuditionPlanMatchingRecipeSHA256(
     danzaFixture,danzaURI,queURI,216,169.997,0,5,2448852477496140012ULL,0,danzaLong,NULL);
 NSDictionary *danzaAutomatic=SGAutoDJStreamingDJPlan(danzaFixture,danzaURI,queURI,
     216,169.997,0,5,2448852477496140012ULL,NULL);
 check([danzaAutomatic[@"earlyLongMixCandidate"]isEqual:@YES]&&
       (([danzaAutomatic[@"durationBars"] isEqual:@8] && [danzaAutomatic[@"durationMs"] isEqual:@14769]) ||
        ([danzaAutomatic[@"durationBars"] isEqual:@16] && [danzaAutomatic[@"durationMs"] isEqual:@29538])) &&
       [danzaPinned[@"startAms"]intValue]==186461&&[danzaPinned[@"durationMs"]intValue]==29538&&
       [danzaPinned[@"startBms"]intValue]==3958,
       "exact Danza response ranks an admitted stable native phrase ahead of its short fade while preserving the audition recipe");
 for(uint64_t seed=1;seed<=24;seed++){
   NSDictionary *plan=SGAutoDJStreamingDJPlan(danzaFixture,danzaURI,queURI,
       216,169.997,0,5,seed,NULL);
   check([plan[@"earlyLongMixCandidate"]isEqual:@YES]&&
         ([plan[@"durationBars"]intValue]==8||[plan[@"durationBars"]intValue]==16)&&
         [plan[@"estimatedBeatDriftBeats"]doubleValue]<=.25,
         "real Danza response keeps stable source-bounded phrase ranking across seeds");
 }
 NSDictionary *danzaOneSecond=SGAutoDJStreamingDJPlan(danzaFixture,danzaURI,queURI,216,1,0,5,2448852477496140012ULL,NULL);
 NSDictionary *danzaTwelveSeconds=SGAutoDJStreamingDJPlan(danzaFixture,danzaURI,queURI,216,12,0,5,2448852477496140012ULL,NULL);
 check(![danzaTwelveSeconds[@"earlyLongMixCandidate"]boolValue]&&
       [danzaTwelveSeconds[@"durationMs"]intValue]<=12000&&
       (!danzaOneSecond||![danzaOneSecond[@"earlyLongMixCandidate"]boolValue]),
       "short incoming bounds exclude the long phrase and retain only a fitting native option");
 NSData *phraseFixture=[NSData dataWithContentsOfFile:@"fixtures/phrase-ranking-native-response.pb"];
 NSString *phraseOut=@"spotify:track:0ZzHRRPxUmNVr4vWNnlDAe",*phraseIn=@"spotify:track:77jaqXz5SdIYy6mfgY2rry";
 NSData *phraseSeedBytes=[[@[phraseOut,phraseIn]componentsJoinedByString:@"\n"]dataUsingEncoding:NSUTF8StringEncoding];
 uint64_t phraseSeed=0;SGAutoDJSeedUTF8(phraseSeedBytes.bytes,phraseSeedBytes.length,&phraseSeed);
 NSDictionary *phraseAudit=nil;NSString *phraseAuditError=nil;
 NSDictionary *ordinaryPhrase=SGAutoDJStreamingDJPlanWithCandidateAudit(phraseFixture,phraseOut,phraseIn,
     141.866,136.170,.30202889919281006,5,phraseSeed,0,&phraseAudit,&phraseAuditError);
 check([ordinaryPhrase[@"tempoBridge"][@"tempoEvidence"] isEqual:@"native-cues"] &&
       fabs([ordinaryPhrase[@"tempoBridge"][@"outgoingBPM"] doubleValue]-138.72)<.01 &&
       fabs([ordinaryPhrase[@"tempoBridge"][@"incomingBPM"] doubleValue]-141.)<.01,
       "archived 27-second Spotify phrase supports rising tempo transport from the real streaming response");
 NSDictionary *longNativeCandidate=nil;
 for(NSDictionary *row in phraseAudit[@"longestCandidates"]){
   if([row[@"status"]isEqual:@"admitted-before-ranking"]&&[row[@"bars"]intValue]==16&&
      [row[@"presetRank"]intValue]==3&&[row[@"variant"]isEqual:@"native-original"]&&
      [row[@"effects"]unsignedIntValue]==64&&[row[@"volumeStyleID"]intValue]==7&&
      [row[@"eqStyleID"]intValue]==1){longNativeCandidate=row;break;}
 }
 NSString *longNativeHash=longNativeCandidate[@"recipeSHA256"];
 NSDictionary *longPhraseAudition=longNativeHash?SGAutoDJStreamingPhraseAlignedEQAuditionPlanMatchingRecipeSHA256(
     phraseFixture,phraseOut,phraseIn,141.866,136.170,.30202889919281006,5,phraseSeed,0,longNativeHash,NULL):nil;
 printf("phrase audition fixture=%lu bytes seed=%llu ordinary=%d/%d/%s exact16=%d/%d/%s\n",
     (unsigned long)phraseFixture.length,(unsigned long long)phraseSeed,
     [ordinaryPhrase[@"durationBars"]intValue],[ordinaryPhrase[@"durationMs"]intValue],[ordinaryPhrase[@"recipeSHA256"]UTF8String]?:"nil",
     [longPhraseAudition[@"durationBars"]intValue],[longPhraseAudition[@"durationMs"]intValue],[longPhraseAudition[@"recipeSHA256"]UTF8String]?:"nil");
 check(phraseFixture.length==11650&&[phraseAudit[@"responseSHA256"]isEqual:@"b6a9d5fdd7b711180d3983f77571f2affdc1fba4bca8c520c024352b025f6b1a"],
       "phrase audition uses the exact archived native response bytes and SHA");
 check(ordinaryPhrase&&[ordinaryPhrase[@"durationBars"]intValue]==16&&[ordinaryPhrase[@"durationMs"]intValue]==27682,
       "ordinary selection prefers the aligned native 16-bar phrase over the shorter 8-bar option");
 check([ordinaryPhrase[@"earlyLongMixCandidate"]isEqual:@YES]&&
       [ordinaryPhrase[@"estimatedBeatDriftBeats"]doubleValue]<=.25,
       "held-out real native response remains eligible under explicit quarter-beat drift guard");
 check(longNativeCandidate&&longPhraseAudition&&[longPhraseAudition[@"durationBars"]intValue]==16&&
       [longPhraseAudition[@"durationMs"]intValue]==27682&&[longPhraseAudition[@"recipeSHA256"]isEqual:longNativeHash]&&
       [longPhraseAudition[@"startAms"]intValue]==114184&&[longPhraseAudition[@"startBms"]intValue]==1697&&
       [longPhraseAudition[@"effects"]unsignedIntValue]==64&&[longPhraseAudition[@"auditionOnly"]isEqual:@YES]&&
       [longPhraseAudition[@"secondaryArrangement"]isEqual:@"native-phrase-aligned-bass-eq"]&&
       [longPhraseAudition[@"phraseSpanQualification"]isEqual:@"two-deck-source-span-0.20beat-drift-0.25beat"]&&
       [longPhraseAudition[@"phraseSourceSpanEvidence"][ @"expectedBeatsPerDeck"]doubleValue]==64&&
       [longPhraseAudition[@"phraseSourceSpanEvidence"][ @"outgoingBeatError"]doubleValue]<=.20&&
       [longPhraseAudition[@"phraseSourceSpanEvidence"][ @"incomingBeatError"]doubleValue]<=.20&&
       [longPhraseAudition[@"phraseSourceSpanEvidence"][ @"interDeckDriftBeats"]doubleValue]<=.25&&
       [longPhraseAudition[@"independentDeckEQCurvesVerified"]isEqual:@NO]&&
       [longPhraseAudition[@"overlapEnergyGateVerified"]isEqual:@NO]&&
       [longPhraseAudition[@"productionLongerPhrasePreferenceAuthorized"]isEqual:@NO]&&
       [longPhraseAudition[@"listeningVerified"]isEqual:@NO],
       "exact 16-bar native EQ candidate is selectable for audition only without inventing geometry or claiming verified arrangement");
 check(!SGAutoDJStreamingPhraseAlignedEQAuditionPlanMatchingRecipeSHA256(phraseFixture,phraseIn,phraseOut,
       141.866,136.170,.30202889919281006,5,phraseSeed,0,longNativeHash,NULL),
       "phrase audition rejects swapped exact track identities");
 check(!SGAutoDJStreamingPhraseAlignedEQAuditionPlanMatchingRecipeSHA256(phraseFixture,phraseOut,phraseIn,
       100,136.170,.30202889919281006,5,phraseSeed,0,longNativeHash,NULL),
       "phrase audition rejects candidate beyond the refreshed outgoing source bound");
 checkMusicalContrast(vocalOut,vocalIn);
 checkEnergyHandoffs(vocalOut,vocalIn);
 checkTempoBridge(vocalOut,vocalIn);
 checkEchoAtVocalHandoff(vocalOut,vocalIn);
 if (argc > 2) {
     // Use the timestamped JSON exported by music-understanding-simulator.sh.
     // The two replay decks share that synthetic recording but have different cues.
     NSData *mapJSON=[NSData dataWithContentsOfFile:@(argv[2])];
     NSDictionary *exported=mapJSON ? [NSJSONSerialization JSONObjectWithData:mapJSON options:0 error:NULL] : nil;
     check([exported[@"phraseStarts"] containsObject:@16.125] && [exported[@"sectionStarts"] containsObject:@.125],
           "loaded the real framework's bar/phrase/section map for the simulator recording");
     NSData *offGrid=overlap(@{@3:@16525,@4:@525,@5:@8000,@8:@4,@16:@120,@17:@120,@10:vocalOut,@11:vocalIn});
     NSData *onGrid=overlap(@{@3:@16125,@4:@125,@5:@8000,@8:@4,@16:@120,@17:@120,@10:vocalOut,@11:vocalIn});
     NSData *landmarks=response(@[transition(offGrid,@[computedPreset(preset(1,3),1)],1),
                                  transition(onGrid,@[computedPreset(preset(1,3),1)],1)]);
     testMusicMaps=exported ? @{vocalOut:exported,vocalIn:exported} : nil;
     NSDictionary *chosen=SGAutoDJStreamingDJPlan(landmarks,vocalOut,vocalIn,32.125,32.125,0,5,1,NULL);
     check([chosen[@"startAms"] isEqual:@16125] && [chosen[@"startBms"] isEqual:@125] &&
           [chosen[@"musicUnderstandingBoundaryScore"] doubleValue]>=6 &&
           [recipeFieldsFor(chosen)[0][2] isEqual:onGrid],
           "real Apple timestamps on both decks select the aligned 16.125s to 0.125s native recipe");
     testMusicMaps=nil;
 }
 printf("DJ target and legacy streaming: %u checks, %u failures\n",checks,failures);return failures?1:0;
}}
