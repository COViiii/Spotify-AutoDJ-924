#import "Shared/Player/SGAccount.h"
#import "SGAutoDJTaste.h"
#import "StreamingAutoDJ.h"
// Spotify owns the queue and asks Automix for its native candidate menu.
// Keep the native wrapper and scores while narrowing the menu to the Smart recipe.
#import "Core/SGCore.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Sing/Sing.h"
#import "Shared/AdBlock/Protobuf.h"
#import "AutoMix.h"
#import "SGAutoDJMixHistory.h"
#import "SGAutoDJStreamingPlan.h"
#import <objc/runtime.h>
#import <string.h>
#import "SGAutoDJTempoPreference.h"
#import "SGAutoDJGaplessPolicy.h"
#import "SGAutoDJPairPreference.h"
#import "SGAutoDJStreamingRuntime.h"
#import "SGAutoDJNativeContext.h"
#import "SGAutoDJMusicMap.h"
#import "SGAutoDJLiveOutgoingEcho.h"
#import "SGAutoDJTempoOutput.h"
#import "Core/SGAutoDJControlEpoch.h"
#import "Shared/Player/SpeedPitch.h"

static double durationInSeconds(id value) {
    if (![value isKindOfClass:NSString.class] && ![value isKindOfClass:NSNumber.class]) return 0;
    return [value doubleValue]/1000.;
}
// Keep a bounded timeline so events between two external polls survive.
void SGAutoDJReportStage(NSString *stage, NSString *value) {
    if (!stage.length || !value.length) return;
    static dispatch_queue_t writer;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        writer=dispatch_queue_create("covi.autodj.diagnostics",DISPATCH_QUEUE_SERIAL);
    });
    double at=NSProcessInfo.processInfo.systemUptime;
    dispatch_async(writer, ^{
        static NSMutableDictionary *report;
        static NSMutableArray *events;
        static NSUInteger sequence, attempt;
        static NSString *cache;
        if (!report) {
            report=[NSMutableDictionary dictionary];
            events=[NSMutableArray array];
            cache=NSSearchPathForDirectoriesInDomains(NSCachesDirectory,NSUserDomainMask,YES).firstObject;
            report[@"run"]=NSUUID.UUID.UUIDString;
        }
        if ([stage isEqual:@"searchWire"]) {
            ++attempt;
            NSArray *persistent=@[@"revision",@"adapter",@"stateClient",@"binding",@"run",@"player",@"connect",@"output"];
            for (NSString *key in report.allKeys)
                if (![persistent containsObject:key]) [report removeObjectForKey:key];
        }
        if ([report[stage] isEqual:value] && ![stage isEqual:@"ack"] && ![stage isEqual:@"queueCommand"]) return;
        report[stage]=value;
        report[@"attempt"]=@(attempt);
        [events addObject:@{@"sequence":@(++sequence),@"attempt":@(attempt),
            @"time":@(NSDate.date.timeIntervalSince1970),@"uptime":@(at),@"stage":stage,@"value":value}];
        if (events.count>256) [events removeObjectAtIndex:0];
        report[@"timeline"]=events;
        [report writeToFile:[cache stringByAppendingPathComponent:@"AutoDJ-status.plist"] atomically:YES];
    });
}
static char ownedCallback;
static BOOL nativeFallbackOnly;
static __weak id<SGAutoDJNativeTransport> menuTransport;
static NSMutableDictionary *ahead;
static NSMutableDictionary *menuLeases;
static NSDictionary *armedEcho;
static NSDictionary *armedTempo;
static void prepare(NSArray *pairs);
static void refreshMenuBadge(void);
@interface SGMenuObserver : NSObject <SGPlayerStateObserver>
@property(atomic,copy) NSArray *pairs;
@end
static SGMenuObserver *observer;
void SGAutoDJMenuEndSession(void) {
    observer.pairs=nil;
    @synchronized(observer) {
        [ahead removeAllObjects];
        [menuLeases removeAllObjects];
        armedEcho=nil;
        armedTempo=nil;
        menuTransport=nil;
    }
}
@implementation SGMenuObserver
- (void)playerStateDidChange:(SPTPlayerState *)state { [self playerStateDidReport:state]; }
- (void)playerStateDidReport:(SPTPlayerState *)state {
    if (!nativeFallbackOnly && [state respondsToSelector:@selector(contextMetadata)]) {
        NSDictionary *metadata=[state valueForKey:@"contextMetadata"];
        if ([metadata isKindOfClass:NSDictionary.class])
            SGAutoDJReportStage(@"mode",[NSString stringWithFormat:@"%@ / %@",metadata[@"automix.mode"] ?: @"unset",metadata[@"automix.mode_on_tracks"] ?: @"unset"]);
    }
    SGTransitionSettings settings={0};
    BOOL readable=SGTransitionSettingsKept(&settings);
    SGAutoDJReportStage(@"player",[NSString stringWithFormat:@"on=%d playing=%d paused=%d loading=%d queue=%lu settings=%d automix=%d signedIn=%d",
        SGFlag(SGKeyAutoMix,NO),state.isPlaying,state.isPaused,state.isLoading,(unsigned long)state.future.count,readable,settings.automix,SGAccountSignedIn()]);
    if (!SGFlag(SGKeyAutoMix,NO) || !state.isPlaying || !state.track ||
        SGAutoMixCurrentStyle()!=SGAutoMixBeatMatched || !readable || SGSingBlocksAutoDJ() ||
        !settings.automix || !SGAccountSignedIn() ||
        [SGURIString(state.contextURI) hasPrefix:@"spotify:internal:vitrine-dj:"]) {
        self.pairs=nil;
        if (!nativeFallbackOnly) SGAutoDJMenuReady(NO);
        @synchronized(self){ [ahead removeAllObjects]; [menuLeases removeAllObjects]; armedEcho=nil; armedTempo=nil; }
        if (!nativeFallbackOnly) {
            SGAutoDJLiveOutgoingEchoCancel(@"menu-state-inactive");
            SGAutoDJTempoOutputStop();
        }
        return;
    }
    NSMutableArray *rows=[NSMutableArray arrayWithObject:state.track], *pairs=[NSMutableArray array];
    for (id track in state.future) {
        if (![track isKindOfClass:NSClassFromString(@"SPTPlayerTrack")]) break;
        [rows addObject:track];
        if (rows.count==4) break;
    }
    NSString *context=SGURIString(state.contextURI);
    BOOL force=SGFlag(SGAutoDJForceGaplessKey,NO);
    for (NSUInteger i=1;i<rows.count;i++) {
        SPTPlayerTrack *a=rows[i-1], *b=rows[i];
        if (SGAutoDJKeepGaplessPair(context,a.provider,b.provider,a.metadata,b.metadata,
                                     state.options.shufflingContext,force)) continue;
        NSString *uri=SGURIString(a.URI), *next=SGURIString(b.URI);
        double ad=i==1?state.duration:durationInSeconds(a.metadata[@"duration"]);
        double bd=durationInSeconds(b.metadata[@"duration"]);
        if (!uri || !next || !(ad>0 && bd>0 && ad<=86400 && bd<=86400)) continue;
        NSDictionary *pair=@{@"uri":uri,@"nextURI":next,@"future":@(i>1),@"context":context?:@"",@"contextURI":context?:@"",
            @"sessionID":[state respondsToSelector:@selector(sessionID)]?[state valueForKey:@"sessionID"]?:@"":@"",
            @"duration":@(ad),@"incoming":@(bd),
            @"trackTitle":a.trackTitle?:uri,@"nextTitle":b.trackTitle?:next,
            @"controlRevision":@(SGAutoDJControlEpochRead()),@"position":@(i==1?SGSingSourcePosition(state):0),@"blend":@(MAX(1,settings.milliseconds/1000.)),
            @"uid":[a respondsToSelector:@selector(UID)]?[a valueForKey:@"UID"]?:@"":@"",
            @"nextUID":[b respondsToSelector:@selector(UID)]?[b valueForKey:@"UID"]?:@"":@"",
            @"playbackID":[state respondsToSelector:@selector(playbackId)]?[state valueForKey:@"playbackId"]?:@"":@""};
        if (i==1 && SGAutoDJPortableHost() && SGAutoDJCanUsePlayerMenu(pair)) {
            NSMutableDictionary *active=[pair mutableCopy];
            active[@"playerMenu"]=@YES;
            active[@"menuDeadline"]=@(NSProcessInfo.processInfo.systemUptime+3.);
            pair=[active copy];
        }
        [pairs addObject:pair];
    }
    SGAutoDJReportStage(@"pairs",@(pairs.count).stringValue);
    self.pairs=pairs;
    if (!nativeFallbackOnly && pairs.count && ![pairs.firstObject[@"future"] boolValue]) {
        NSDictionary *current=pairs.firstObject;
        double remaining=[current[@"duration"] doubleValue]-[current[@"position"] doubleValue];
        SGAutoDJReportStage(@"remaining10s",@(floor(remaining/10.)).stringValue);
    }
    if (nativeFallbackOnly || SGAutoDJUsesPlayerRuntime()) return;
    NSDictionary *active=pairs.firstObject, *echo=nil, *tempo=nil;
    @synchronized(self) {
        echo=armedEcho; tempo=armedTempo;
        if (active && menuLeases.count) {
            NSString *activeKey=[NSString stringWithFormat:@"%@|%@|%@|%@",
                active[@"uri"]?:@"",active[@"uid"]?:@"",active[@"nextURI"]?:@"",active[@"nextUID"]?:@""];
            for (NSString *k in menuLeases.allKeys) if (![k isEqual:activeKey]) [menuLeases removeObjectForKey:k];
        }
    }
    if (echo) {
        BOOL same=active && [active[@"uri"] isEqual:echo[@"uri"]] && [active[@"uid"] isEqual:echo[@"uid"]] &&
            [active[@"nextURI"] isEqual:echo[@"nextURI"]] && [active[@"nextUID"] isEqual:echo[@"nextUID"]];
        if (!same) {
            @synchronized(self) { armedEcho=nil; }
            SGAutoDJLiveOutgoingEchoCancel(@"menu-pair-changed");
        } else {
            double pos=SGSingSourcePosition(state), cue=[echo[@"cueStart"] doubleValue];
            SGAutoDJLiveOutgoingEchoSetWindows(pos>=cue-2.0, pos>=cue);
        }
    }
    if (tempo) {
        BOOL same=active && [active[@"uri"] isEqual:tempo[@"uri"]] && [active[@"uid"] isEqual:tempo[@"uid"]] &&
            [active[@"nextURI"] isEqual:tempo[@"nextURI"]] && [active[@"nextUID"] isEqual:tempo[@"nextUID"]];
        if (!same) {
            @synchronized(self) { armedTempo=nil; }
            SGAutoDJTempoOutputStop();
        } else if (!SGAutoDJTempoOutputArmed()) {
            double pos=SGSingSourcePosition(state), cue=[tempo[@"cueStart"] doubleValue], rem=cue-pos;
            SGAutoDJTempoCurve c=SGAutoDJTempoCurveMake([tempo[@"bpmA"] doubleValue],[tempo[@"bpmB"] doubleValue],
                [tempo[@"speedA"] doubleValue],[tempo[@"speedB"] doubleValue],[tempo[@"beatmatched"] boolValue],false);
            if (c.seconds>0 && isfinite(rem) && rem>=2.5 && rem<=c.seconds) {
                AudioUnit out=SGPlayerMusicOutput();
                uint64_t ep=SGPlayerSourceEpoch(), rev=SGAutoDJControlEpochRead();
                if (out && ep) {
                    c.seconds=rem-0.10;
                    SGAutoDJTempoOutputStart(out,ep,rev,c);
                }
            }
        }
    }
    refreshMenuBadge();
    prepare(pairs);
}
@end
static void refreshMenuBadge(void) {
    NSDictionary *p = observer.pairs.firstObject;
    BOOL ready = NO;
    if (p && ![p[@"future"] boolValue] && SGFlag(SGKeyAutoMix,NO)) {
        NSString *key = [NSString stringWithFormat:@"%@|%@|%@|%@",p[@"uri"],p[@"uid"],p[@"nextURI"],p[@"nextUID"]];
        @synchronized(observer) {
            NSDictionary *lease = menuLeases[key];
            ready = [lease[@"revision"] isEqual:p[@"controlRevision"]] &&
                [lease[@"playbackID"] isEqual:p[@"playbackID"]] &&
                [lease[@"context"] isEqual:p[@"context"]] &&
                [p[@"position"] doubleValue] < [lease[@"end"] doubleValue];
        }
    }
    SGAutoDJMenuReady(ready);
}
static NSDictionary *match(NSData *request) {
    for (NSDictionary *p in observer.pairs)
        if (SGAutoDJMatchesUnityTransitionRequest(request,p[@"uri"],p[@"nextURI"])) return p;
    return nil;
}
static NSData *selectedMenu(NSData *data, NSDictionary *plan) {
    NSData *recipe=[[NSData alloc] initWithBase64EncodedString:plan[@"recipe"] options:0];
    NSArray *fields=SGPBParse(recipe);
    NSData *overlap=SGPBFirst(fields,1).payload,*preset=SGPBFirst(fields,2).payload;
    if (!overlap || !preset) return nil;
    return SGPBEdit(data,@[@1],^NSData *(NSData *inner){
        NSMutableArray *menu=SGPBParse(inner);
        NSUInteger rank=0;
        BOOL replaced=NO;
        for (SGPBField *t in [menu copy]) {
            if (t.number!=1) continue;
            if (rank++!=[plan[@"nativeTransitionRank"] unsignedIntegerValue]) { [menu removeObject:t]; continue; }
            NSMutableArray *transition=SGPBParse(t.payload);
            SGPBField *cue=SGPBFirst(transition,1);
            if (cue.wire!=2 || !cue.payload) return nil;
            if (plan[@"sourceCue"] && ![cue.payload isEqual:plan[@"sourceCue"]]) return nil;
            if ([plan[@"nativeOriginal"] boolValue]) {
                if (![cue.payload isEqual:overlap]) return nil;
            } else cue.payload=overlap;
            NSUInteger pr=0;
            for (SGPBField *p in [transition copy]) {
                if (p.number!=3) continue;
                if (pr++!=[plan[@"nativePresetRank"] unsignedIntegerValue]) { [transition removeObject:p]; continue; }
                if (plan[@"sourceCue"] || [plan[@"nativeOriginal"] boolValue]) {
                    if (![SGPBFirst(SGPBParse(p.payload),1).payload isEqual:preset]) return nil;
                    replaced=YES;
                    continue;
                }
                NSData *updated=SGPBEdit(p.payload,@[@1],^NSData *(NSData *unused){return preset;});
                if (!updated) return nil;
                p.payload=updated;
                replaced=YES;
            }
            t.payload=SGPBSerialize(transition);
        }
        return replaced ? SGPBSerialize(menu) : nil;
    });
}
// Confirm the concrete callback has the expected one-object block ABI.
static BOOL unaryBlock(id block) {
    if (!block || ![block isKindOfClass:NSClassFromString(@"NSBlock")]) return NO;
    struct BlockLayout { void *isa; int flags,reserved; void *invoke; uintptr_t *descriptor; };
    const struct BlockLayout *layout=(__bridge const void *)block;
    if (!(layout->flags & (1<<30))) return NO;
    NSUInteger index=(layout->flags & (1<<25)) ? 4 : 2;
    const char *encoding=(const char *)layout->descriptor[index];
    if (!encoding) return NO;
    NSMethodSignature *sig=[NSMethodSignature signatureWithObjCTypes:encoding];
    return sig.numberOfArguments==2 && !strcmp(sig.methodReturnType,"v") && [sig getArgumentTypeAtIndex:1][0]=='@';
}
static NSArray *policy(NSDictionary *p) {
    NSString *key=SGAutoDJPairPreferenceKey(p[@"uri"],p[@"nextURI"]);
    return @[SGDJProfile(),p[@"context"],p[@"uri"],p[@"nextURI"],p[@"uid"],p[@"nextUID"],p[@"duration"],p[@"incoming"],p[@"blend"],
        SGAutoDJPairPreference(key)?:@"", [NSUserDefaults.standardUserDefaults stringForKey:SGAutoDJPreferredStyleKey]?:@"",@(SGAutoDJStretchPercent()), @(SGAutoDJPrefersLongOverlap())];
}
static NSDictionary *rankMenu(NSData *data, NSDictionary *p) {
    return SGAutoDJStreamingDJPlan(data,p[@"uri"],p[@"nextURI"],[p[@"duration"] doubleValue],
        [p[@"incoming"] doubleValue],[p[@"position"] doubleValue],[p[@"blend"] doubleValue],[p[@"uri"] hash],NULL);
}
static void prepare(NSArray *pairs) {
    id<SGAutoDJNativeTransport> transport=menuTransport;
    if (!transport || !observer) return;
    NSMutableSet *active=[NSMutableSet set];
    for (NSDictionary *p in pairs) [active addObject:policy(p)];
    @synchronized(observer) {
        if (!ahead) ahead=[NSMutableDictionary dictionary];
        for (NSArray *key in ahead.allKeys) if (![active containsObject:key]) [ahead removeObjectForKey:key];
    }
    double now=NSProcessInfo.processInfo.systemUptime;
    for (NSDictionary *p in pairs) {
        // Include the current pair when playback starts with an already populated queue.
        if (![p[@"future"] boolValue] && [p[@"position"] doubleValue] >= [p[@"duration"] doubleValue]-2) continue;
        NSArray *key=policy(p);
        NSObject *token=[NSObject new]; NSMutableDictionary *entry=[@{@"token":token,@"expires":@(now+60)} mutableCopy];
        @synchronized(observer) { if (ahead[key] && [ahead[key][@"expires"] doubleValue]>now) continue; ahead[key]=entry; }
        NSData *req=SGAutoDJComputedTransitionsRequest(p[@"uri"],p[@"nextURI"],1,1,NULL);
        if (!req) continue;
        SGAutoDJReportStage(@"preparation",@"requested");
        void (^callback)(NSData *)=[^(NSData *data) {
            if (![data isKindOfClass:NSData.class] || data.length>4*1024*1024) {
                SGAutoDJReportStage(@"response",@"invalid");
                return;
            }
            SGAutoDJReportStage(@"response",data.length ? @"received" : @"empty");
            NSData *stable=[data copy];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
                SGAutoDJPrecomputeMatchedEdges(p[@"uri"],[p[@"duration"] doubleValue]);
                SGAutoDJPrecomputeMatchedEdges(p[@"nextURI"],[p[@"incoming"] doubleValue]);
                NSDictionary *plan=rankMenu(stable,p);
                if (![p[@"future"] boolValue])
                    SGAutoDJReportStage(@"preparedMs",[plan[@"durationMs"] description] ?: @"no candidate");
                @synchronized(observer) {
                    if (ahead[key][@"token"]==token && plan)
                        ahead[key]=@{@"data":stable,@"plan":plan,@"expires":@(NSProcessInfo.processInfo.systemUptime+300)};
                }
            });
        } copy];
        objc_setAssociatedObject(callback,&ownedCallback,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        id life=[transport callSingle:@"spotify.automix.esperanto.proto.Automix" method:@"GetComputedTransitions" payload:req onResponse:callback];
        if (life) { @synchronized(observer) { if (ahead[key]==entry) entry[@"lifetime"]=life; } }
    }
}
static id menuCallback(id transport, NSString *service, NSString *method, NSData *request, id callback) {

    // The portable runtime can also accept a native menu for an exact
    // occurrence when the ordered queue cannot prove the provider.
    BOOL fallback = nativeFallbackOnly || (SGAutoDJPortableHost() && SGAutoDJUsesPlayerRuntime());
    if (SGAutoDJUsesPlayerRuntime() && !fallback) return callback;
    if (objc_getAssociatedObject(callback,&ownedCallback) || SGAutoDJIsAnalysisCallback(callback)) return callback;
    // The player can populate its queue without a previous Automix call.
    // Capture the shared transport before filtering by service, then warm the queue.
    BOOL playerService=[service isEqual:@"spotify.player.esperanto.proto.ContextPlayer"] ||
        [service isEqual:@"spotify.playlist_esperanto.proto.PlaylistPlayService"] ||
        [service isEqual:@"spotify.automix.esperanto.proto.Automix"];
    if (!fallback && playerService && observer) {
        @synchronized(observer) {
            Class bridge=NSClassFromString(@"SPTEsperantoTransportBridgeImpl");
            if (!menuTransport || ([transport isKindOfClass:bridge] && ![menuTransport isKindOfClass:bridge])) {
                [ahead removeAllObjects];
                menuTransport=transport;
                SGAutoDJReportStage(@"transport",@"available");
                dispatch_async(dispatch_get_main_queue(), ^{ prepare(observer.pairs); });
            }
        }
    }
    if (![service isEqual:@"spotify.automix.esperanto.proto.Automix"] ||
        ![method isEqual:@"GetComputedTransitions"] || !unaryBlock(callback)) return callback;
    NSDictionary *sent=match(request);
    BOOL portable=SGAutoDJPortableHost() && SGAutoDJUsesPlayerRuntime();
    SGAutoDJReportStage(@"request",!sent?@"unmatched":[sent[@"future"] boolValue]?@"future":@"current");
    // Spotify may request the menu before the player observer receives its queue.
    // Resolve that case on delivery, requiring an exact pair and unchanged settings.
    if (!sent && ((fallback && !portable) || !SGFlag(SGKeyAutoMix,NO))) return callback;
    double sentAt=NSProcessInfo.processInfo.systemUptime;
    if (fallback && [sent[@"future"] boolValue]) return callback;
    uint64_t revision=sent ? [sent[@"controlRevision"] unsignedLongLongValue] : SGAutoDJControlEpochRead();
    void (^original)(NSData *)=callback;
    void (^filtered)(NSData *)=^(NSData *data){
        NSDictionary *p=match(request);
        if (fallback) {
            BOOL same=sent ? ([p[@"context"] isEqual:sent[@"context"]] &&
                [p[@"sessionID"] isEqual:sent[@"sessionID"]] && [p[@"playbackID"] isEqual:sent[@"playbackID"]] &&
                [p[@"uid"] isEqual:sent[@"uid"]] && [p[@"nextUID"] isEqual:sent[@"nextUID"]]) :
                (portable && NSProcessInfo.processInfo.systemUptime-sentAt<3.);
            BOOL valid=p && same && ![p[@"future"] boolValue] && revision==SGAutoDJControlEpochRead() &&
                [p[@"controlRevision"] unsignedLongLongValue]==revision && SGFlag(SGKeyAutoMix,NO) &&
                (!portable || ([p[@"playerMenu"] boolValue] && [p[@"menuDeadline"] doubleValue]>NSProcessInfo.processInfo.systemUptime));
            NSDictionary *plan=valid?SGAutoDJTakeNativeMenuFallback(p,data,revision):nil;
            NSData *replacement=plan ? selectedMenu(data,plan) : nil;
            if (replacement && revision==SGAutoDJControlEpochRead() && [match(request) isEqual:p]) {
                original(replacement);
                if (SGAutoDJControlEpochRead()!=revision) return;
                SGAutoDJRecordNativeMenuFallback(p,plan);
                SGAutoDJReportStage(@"nativeMenuMs",[plan[@"durationMs"] stringValue]);
                SGAutoDJReportStage(@"delivery",@"original-cue-and-preset");
                if (portable) dispatch_async(dispatch_get_main_queue(), ^{ SGAutoDJStreamingRefresh(); });
            } else {
                SGAutoDJReportStage(@"delivery",!valid?@"no-current-admission":!plan?@"no-usable-cue":@"changed-before-delivery");
                original(data);
            }
            return;
        }
        NSData *menu=nil;
        BOOL samePair = !sent || ([p[@"context"] isEqual:sent[@"context"]] &&
            [p[@"uid"] isEqual:sent[@"uid"]] && [p[@"nextUID"] isEqual:sent[@"nextUID"]]);
        if (p && samePair && revision==SGAutoDJControlEpochRead() &&
            [p[@"controlRevision"] unsignedLongLongValue]==revision &&
            SGFlag(SGKeyAutoMix,NO) && [data isKindOfClass:NSData.class]) {
            NSDictionary *cached;
            @synchronized(observer) { cached=ahead[policy(p)]; }
            NSDictionary *plan=[cached[@"expires"] doubleValue]>NSProcessInfo.processInfo.systemUptime &&
                [cached[@"data"] isEqual:data] ? cached[@"plan"] : nil;
            if (!plan || [plan[@"startAms"] doubleValue]/1000. < [p[@"position"] doubleValue]+2)
                plan=rankMenu(data,p);
            if ([plan[@"djMixCandidate"] boolValue]) {
                menu=selectedMenu(data,plan);
                if (menu) {
                    SGAutoDJReportStage(@"selectedMs",[plan[@"durationMs"] description] ?: @"unknown");
                    SGAutoDJRecordMenuSelection(p,plan);
                    NSString *lk=[NSString stringWithFormat:@"%@|%@|%@|%@",
                        p[@"uri"]?:@"",p[@"uid"]?:@"",p[@"nextURI"]?:@"",p[@"nextUID"]?:@""];
                    @synchronized(observer) {
                        if (!menuLeases) menuLeases=[NSMutableDictionary dictionary];
                        menuLeases[lk]=@{@"uri":p[@"uri"]?:@"",@"nextURI":p[@"nextURI"]?:@"",@"owned":@YES,@"revision":p[@"controlRevision"],
                            @"playbackID":p[@"playbackID"],@"context":p[@"context"],
                            @"end":@(([plan[@"startAms"] doubleValue]+[plan[@"durationMs"] doubleValue])/1000.)};
                    }
                    double spd=[plan[@"speedA"] doubleValue];
                    if (![p[@"future"] boolValue] && isfinite(spd) && fabs(spd-1.0)>1e-4 && spd>=0.5 && spd<=2.0) {
                        @synchronized(observer) {
                            armedTempo=@{@"uri":p[@"uri"],@"uid":p[@"uid"],@"nextURI":p[@"nextURI"],@"nextUID":p[@"nextUID"],
                                @"cueStart":@([plan[@"startAms"] doubleValue]/1000.),
                                @"bpmA":plan[@"bpmA"]?:@0,@"bpmB":plan[@"bpmB"]?:@0,
                                @"speedA":@(spd),@"speedB":plan[@"speedB"]?:@1,@"beatmatched":plan[@"isBeatmatched"]?:@NO};
                        }
                    }
                }
                if (menu && ![p[@"future"] boolValue] && [plan[@"localEchoEligible"] boolValue] &&
                    [plan[@"bpmA"] doubleValue]>=40 && [plan[@"bpmA"] doubleValue]<=240) {
                    NSDictionary *snap=[p copy];
                    NSDictionary *snapPlan=[plan copy];
                    dispatch_async(dispatch_get_main_queue(),^{
                        NSDictionary *cur=observer.pairs.firstObject;
                        if (!cur || ![cur[@"uri"] isEqual:snap[@"uri"]] || ![cur[@"uid"] isEqual:snap[@"uid"]] ||
                            ![cur[@"nextURI"] isEqual:snap[@"nextURI"]] || ![cur[@"nextUID"] isEqual:snap[@"nextUID"]] ||
                            !SGFlag(SGKeyAutoMix,NO)) return;
                        double cue=[snapPlan[@"startAms"] doubleValue]/1000.;
                        NSDictionary *binding=@{
                            @"sessionID":snap[@"playbackID"]?:@"menu926",
                            @"contextURI":snap[@"context"]?:@"menu926",
                            @"playbackID":snap[@"playbackID"]?:@"menu926",
                            @"uri":snap[@"uri"], @"uid":snap[@"uid"],
                            @"nextURI":snap[@"nextURI"], @"nextUID":snap[@"nextUID"],
                            @"bpmA":snapPlan[@"bpmA"],
                            @"outgoingSourceSeconds":snap[@"duration"],
                            @"outgoingCueStartSeconds":@(cue),
                            @"automaticOptIn":@YES, @"exactRecommendationPair":@YES,
                            @"nativeNoViableOverlap":@YES, @"routeVerified":@YES,
                            @"sourceDurationProofFresh":@YES
                        };
                        NSString *err=nil;
                        if (SGAutoDJLiveOutgoingEchoArm(binding,&err)[@"accepted"]) {
                            @synchronized(observer) {
                                armedEcho=@{@"uri":snap[@"uri"],@"uid":snap[@"uid"],
                                    @"nextURI":snap[@"nextURI"],@"nextUID":snap[@"nextUID"],@"cueStart":@(cue)};
                            }
                        }
                    });
                }
            }
        }
        SGAutoDJReportStage(@"delivery",menu ? @"selected" : (p ? @"original" : @"pair unavailable"));
        original(menu?:data);
        if (menu) dispatch_async(dispatch_get_main_queue(), ^{ refreshMenuBadge(); });
    };
    id wrapped=[filtered copy];
    objc_setAssociatedObject(wrapped,&ownedCallback,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return wrapped;
}
#ifndef SG_MENU926_UNIT_TEST
%group SGMenu926
%hook SGMenuTransport
- (id)callSingle:(NSString *)service method:(NSString *)method payload:(NSData *)request onResponse:(id)callback {
    return %orig(service,method,request,menuCallback(self,service,method,request,callback));
}
%end
%end
%group SGMenuBridge926
%hook SGMenuBridge
- (id)callSingle:(NSString *)service method:(NSString *)method payload:(NSData *)request onResponse:(id)callback {
    return %orig(service,method,request,menuCallback(self,service,method,request,callback));
}
%end
%end
static BOOL menuSignature(Class transport) {
    Method m=class_getInstanceMethod(transport,@selector(callSingle:method:payload:onResponse:));
    if (!m || method_getNumberOfArguments(m)!=6) return NO;
    char type[32]; method_getReturnType(m,type,sizeof(type)); if (strcmp(type,"@")) return NO;
    for (unsigned i=2;i<6;i++) {
        method_getArgumentType(m,i,type,sizeof(type)); if (strcmp(type,i==5?"@?":"@")) return NO;
    }
    return YES;
}
static BOOL getterMatches(Class cls, NSString *name, const char *expected) {
    Method method=class_getInstanceMethod(cls,NSSelectorFromString(name));
    if (!method || method_getNumberOfArguments(method)!=2) return NO;
    char result[64];
    method_getReturnType(method,result,sizeof result);
    return expected[0]=='@' ? result[0]=='@' : strcmp(result,expected)==0;
}
%ctor {
    SGAutoDJReportStage(@"adapter",@"checking player");
    nativeFallbackOnly=SGAutoDJNativeContextRecognizesImage();
    Class state=NSClassFromString(@"SPTPlayerState"), track=NSClassFromString(@"SPTPlayerTrack");
    for (NSString *name in @[@"track",@"future",@"contextURI",@"options"])
        if (!getterMatches(state,name,@encode(id))) return;
    for (NSString *name in @[@"duration",@"position"])
        if (!getterMatches(state,name,@encode(double))) return;
    if (!getterMatches(state,@"isPlaying",@encode(BOOL)) ||
        !getterMatches(NSClassFromString(@"SPTPlayerOptions"),@"shufflingContext",@encode(BOOL))) return;
    for (NSString *name in @[@"URI",@"trackTitle",@"metadata",@"provider"])
        if (!getterMatches(track,name,@encode(id))) return;
    SGAutoDJReportStage(@"adapter",@"checking transport");
    Class transport=NSClassFromString(@"SPTEsperantoCosmosTransport");
    Class bridge=NSClassFromString(@"SPTEsperantoTransportBridgeImpl");
    if (!menuSignature(transport) && !menuSignature(bridge)) return;
    if (menuSignature(transport)) { %init(SGMenu926, SGMenuTransport=transport); }
    if (menuSignature(bridge)) { %init(SGMenuBridge926, SGMenuBridge=bridge); }
    dispatch_async(dispatch_get_main_queue(),^{
        SGAutoDJReportStage(@"revision",@"SearchMix-924-P31");
        SGAutoDJReportStage(@"adapter",@"ready");
        observer=[SGMenuObserver new]; SGAddPlayerStateObserver(observer);
        [observer playerStateDidReport:SGPlayerState()];
        if (!nativeFallbackOnly) {
            // Some player versions publish only track changes. Refresh timed cues
            // between events while the local player is active.
            // repeats: timed cues can change between track events; ends with the player session at process exit
            NSTimer *refresh = [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *timer) {
                if (!SGFlag(SGKeyAutoMix,NO)) return;
                SPTPlayerState *live=SGPlayerState();
                if (live.isPlaying)
                    [observer playerStateDidReport:live];
            }];
            refresh.tolerance = .2;
        }
        for (NSString *name in @[@"SGAutoDJPlanSettingsChanged",@"spotifyglass.autodj.musicMapChanged"]) {
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil
                usingBlock:^(NSNotification *note){
                    dispatch_async(dispatch_get_main_queue(), ^{
                    @synchronized(observer){ [ahead removeAllObjects]; }
                    [observer playerStateDidReport:SGPlayerState()];
                    });
                }];
        }
    });
}
#endif
