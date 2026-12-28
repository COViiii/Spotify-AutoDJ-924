#import <Foundation/Foundation.h>
#import "SGAutoDJOrderedQueue.h"
#import "Core/SGAutoDJCatalogueRecommendation.h"
#import "Shared/AutoMix/SGAutoDJStreamingRuntime.h"
#include <stdatomic.h>
static unsigned checks,failures;
#define CHECK(...) do{++checks;if(!(__VA_ARGS__)){++failures;fprintf(stderr,"FAIL %d %s\n",__LINE__,#__VA_ARGS__);}}while(0)
static NSString*A=@"spotify:track:5aX9ocVkS6HqK5orEbsOoe",*B=@"spotify:track:0QezBrYzFFT0f68zK6EvZI",*C=@"spotify:track:1Vrj9Vcbb0lOG94pQbYvzv";
static void v(NSMutableData*d,uint64_t n){while(n>=128){uint8_t b=(n&127)|128;[d appendBytes:&b length:1];n>>=7;}uint8_t b=n;[d appendBytes:&b length:1];}
static void num(NSMutableData*d,unsigned f,uint64_t n){v(d,f*8);v(d,n);}
static void bytes(NSMutableData*d,unsigned f,NSData*b){v(d,f*8+2);v(d,b.length);[d appendData:b];}
static void str(NSMutableData*d,unsigned f,NSString*s){bytes(d,f,[s dataUsingEncoding:NSUTF8StringEncoding]);}
static NSData*entry(NSString*k,NSString*value){NSMutableData*d=[NSMutableData new];str(d,1,k);str(d,2,value);return d;}
#if SG_DRIVER
static NSData*entryWithOpaque(NSString*k,NSString*value,BOOL opaqueBeforeValue){NSMutableData*d=[NSMutableData new];str(d,1,k);if(opaqueBeforeValue)num(d,99,7);str(d,2,value);if(!opaqueBeforeValue)num(d,99,7);return d;}
static NSData*track(NSString*uri,NSString*uid,NSDictionary*map){NSMutableData*d=[NSMutableData new];str(d,1,uri);str(d,2,uid);for(NSString*k in [[map allKeys]sortedArrayUsingSelector:@selector(compare:)])bytes(d,3,entry(k,map[k]));return d;}
static NSData*trackWithEntries(NSString*uri,NSString*uid,NSArray*entries){NSMutableData*d=[NSMutableData new];str(d,1,uri);str(d,2,uid);for(NSData*e in entries)bytes(d,3,e);return d;}
static NSData*trackOrdered(NSString*uri,NSString*uid,NSDictionary*map,NSArray*keys,NSNumber*opaque){NSMutableData*d=[NSMutableData new];str(d,1,uri);str(d,2,uid);for(NSString*k in keys)bytes(d,3,entry(k,map[k]));if(opaque)num(d,99,opaque.unsignedLongLongValue);return d;}
#else
static NSData*track(NSString*uri,NSString*uid,NSDictionary*map){NSMutableData*d=[NSMutableData new];str(d,1,uri);str(d,2,uid);for(NSString*k in [[map allKeys]sortedArrayUsingSelector:@selector(compare:)])bytes(d,3,entry(k,map[k]));return d;}
#endif
static NSData*provided(NSData*t,NSString*provider,NSArray*removed,NSArray*blocked){NSMutableData*d=[NSMutableData new];if(t)bytes(d,1,t);for(NSString*r in removed)str(d,2,r);for(NSString*b in blocked)str(d,3,b);if(provider)str(d,4,provider);return d;}
static NSData*row(NSString*u,NSString*uid,NSDictionary*m){return provided(track(u,uid,m),@"context",@[],@[]);}
#if SG_DRIVER
static NSData*queue(NSArray*next,NSData*current){NSMutableData*d=[NSMutableData new];num(d,1,UINT64_MAX);bytes(d,2,current?:row(A,@"a",@{}));for(NSData*t in next)bytes(d,3,t);return d;}
static NSData*queueAtRevision(uint64_t revision,NSArray*next,NSData*current,NSData*previous){NSMutableData*d=[NSMutableData new];num(d,1,revision);bytes(d,2,current);for(NSData*t in next)bytes(d,3,t);if(previous)bytes(d,4,previous);return d;}
#else
static NSData*queue(NSArray*next,NSData*current){NSMutableData*d=[NSMutableData new];num(d,1,UINT64_MAX);bytes(d,2,current?:row(A,@"a",@{}));for(NSData*t in next)bytes(d,3,t);return d;}
#endif
static NSDictionary*decode(NSData*d){return SGAutoDJOrderedQueueDecode(d,A,@"a",NULL);}
static void testTrackSeedAutoplayAdmission(void) {
 NSDictionary *snapshot = @{@"sessionID":@"sid", @"contextURI":A, @"playbackID":@"playing-A",
     @"uri":A, @"uid":@"a", @"controlRevision":@7, @"nextURI":B, @"nextUID":@"b"};
 NSData *current = row(A, @"a", @{@"context_uri":A, @"iteration":@"0"});
 NSString *station = [@"spotify:station:" stringByAppendingString:[A substringFromIndex:8]];
 for (NSString *candidateStation in @[station, @"spotify:station:track:another-seed"]) {
  NSData *incoming = provided(track(B, @"b", @{@"context_uri":candidateStation,
       @"autoplay.is_autoplay":@"true", @"iteration":@"0"}), @"autoplay", @[], @[]);
  NSMutableDictionary *witness = [decode(queue(@[incoming], current)) mutableCopy];
  witness[@"acceptedGeneration"] = @1;
  witness[@"receivedAt"] = @10;
  witness[@"boundIdentity"] = @[@"sid", A, @"playing-A", A, @"a", @7];
  NSDictionary *admission = SGAutoDJOrderedCurrentPairAdmission(witness, snapshot, 10);
  BOOL exactSeed = [candidateStation isEqual:station];
  NSMutableDictionary *portable=[snapshot mutableCopy];
  portable[@"currentPairOnly"]=@YES;
  NSMutableDictionary *missing=[witness mutableCopy];
  missing[@"currentMetadata"]=@{@"iteration":@"0"};
  CHECK([SGAutoDJOrderedCurrentPairAdmission(missing,portable,10)[@"allowed"] boolValue]==exactSeed);
  CHECK(![SGAutoDJOrderedCurrentPairAdmission(missing,snapshot,10)[@"allowed"] boolValue]);
  missing[@"currentMetadata"]=@{@"context_uri":B};
  CHECK(![SGAutoDJOrderedCurrentPairAdmission(missing,portable,10)[@"allowed"] boolValue]);
  for (id candidate in @[NSNull.null, A, @"spotify:station:opaque-9.2.4", @"spotify:station:track:other"]) {
   NSMutableDictionary *map=[@{@"autoplay.is_autoplay":@"true",@"iteration":@"0"} mutableCopy];
   if(candidate!=NSNull.null) map[@"context_uri"]=candidate;
   for(NSNumber *matches in @[@NO,@YES]){
    BOOL adjacent=matches.boolValue;
    NSMutableDictionary *nextMap=[map mutableCopy];
    if(!adjacent) nextMap[@"context_uri"]=@"spotify:station:unrelated";
    NSData *next=provided(track(B,@"b",map),@"autoplay",@[],@[]);
    NSData *following=provided(track(C,@"c",nextMap),@"autoplay",@[],@[]);
    NSMutableDictionary *variant=[decode(queue(@[next,following],current)) mutableCopy];
    variant[@"acceptedGeneration"]=@1; variant[@"receivedAt"]=@10;
    variant[@"boundIdentity"]=witness[@"boundIdentity"];
    BOOL allowed=[candidate isEqual:A] || (adjacent && (candidate==NSNull.null || [candidate isEqual:@"spotify:station:opaque-9.2.4"]));
    CHECK([SGAutoDJOrderedCurrentPairAdmission(variant,portable,10)[@"allowed"] boolValue]==allowed);
    CHECK(![SGAutoDJOrderedCurrentPairAdmission(variant,snapshot,10)[@"allowed"] boolValue]);
   }
  }
  CHECK([admission[@"allowed"] boolValue] == exactSeed);
  if (exactSeed) CHECK([admission[@"providerPolicy"] isEqual:@"track-seed-autoplay-next-zero-v1"]);
  CHECK(![SGAutoDJOrderedCurrentPairAdmission(witness, snapshot, 12)[@"allowed"] boolValue]);
 }
}

#if SG_DRIVER
static void gainCoordinate(NSMutableData *d,unsigned k,double x){
 v(d,(k<<3)|1);[d appendBytes:&x length:sizeof(x)];
}
static void testPhraseReplay(void) {
 // Application generated stereo envelope as written to a native recipe.
 NSMutableData *line=[NSMutableData data], *curve=[NSMutableData data];
 for (unsigned i=0;i<2;++i) {
  NSMutableData *point=[NSMutableData data];
  gainCoordinate(point,1,i);gainCoordinate(point,2,.5);
  bytes(line,1,point);
 }
 gainCoordinate(line,2,0.);gainCoordinate(line,3,1.);bytes(curve,1,line);
 NSMutableData *eq=[NSMutableData data], *preset=[NSMutableData data], *recipe=[NSMutableData data];
 for (unsigned i=1;i<=3;++i) bytes(eq,i,curve);
 for (unsigned i=6;i<=9;++i) bytes(preset,i,i<8 ? curve : eq);
 bytes(recipe,2,preset);
 NSString *encoded=[recipe base64EncodedStringWithOptions:0];
 NSString *flat=@"[{\"start_point\":0,\"end_point\":1,\"fade_curve\":[{\"x\":0,\"y\":0.5},{\"x\":1,\"y\":0.5}]}]";
 NSString *fall=@"[{\"start_point\":0,\"end_point\":0.5,\"fade_curve\":[{\"x\":0,\"y\":0.5},{\"x\":1,\"y\":0.5}]},{\"start_point\":0.5,\"end_point\":1,\"fade_curve\":[{\"x\":0,\"y\":0.5},{\"x\":0,\"y\":0.5},{\"x\":1,\"y\":0},{\"x\":1,\"y\":0}]}]";
 NSMutableDictionary *out=[@{@"context_uri":A,@"automix.auto_transition_recipe":encoded,
  @"audio.fade_out_start_time":@"55220",@"audio.fade_out_duration":@"5500",
  @"audio.fade_out_curves":@"prior",@"audio.fade_out_eq_low_gain_curves":@"prior",
  @"audio.fade_out_filter_cutoff_curves":fall,@"audio.fade_out_filter_resonance_curves":flat,
  @"unrelated":@"untouched"} mutableCopy];
 NSMutableDictionary *in=[@{@"audio.fade_in_start_time":@"8000",@"audio.fade_in_duration":@"5333",
  @"audio.fade_overlap":@"5500",@"audio.fade_in_curves":@"prior",@"audio.fade_in_eq_low_gain_curves":@"prior"}mutableCopy];
 NSData *(^payload)(void)=^NSData *{return queue(@[provided(track(B,@"q",in),@"queue",@[],@[]),
  row(C,@"c",@{@"opaque":@"third"})],row(A,@"a",out));};
 NSData *before=payload();
 [out removeObjectsForKeys:@[@"audio.fade_out_filter_cutoff_curves",@"audio.fade_out_filter_resonance_curves"]];
 out[@"audio.fade_out_start_time"]=@"32608";out[@"audio.fade_out_duration"]=@"24000";
 in[@"audio.fade_in_start_time"]=@"0";in[@"audio.fade_overlap"]=in[@"audio.fade_in_duration"]=@"24000";
 for (NSString *suffix in @[@"curves",@"eq_low_gain_curves",@"eq_mid_gain_curves",@"eq_high_gain_curves"])
  out[[@"audio.fade_out_" stringByAppendingString:suffix]]=in[[@"audio.fade_in_" stringByAppendingString:suffix]]=flat;
 NSMutableDictionary *plan=[@{@"startAms":@32608,@"startBms":@0,@"durationMs":@24000,@"recipe":encoded,
  @"dj":@{@"smoothEQ":@YES,@"gainPolicy":@"phrase-power"}} mutableCopy];
 NSDictionary *(^compare)(void)=^NSDictionary *{return SGAutoDJOrderedQueueDerivedReplayComparison(before,payload(),
  A,@"a",B,@"q",@"18446744073709551615",plan,NULL);};
 NSDictionary *verified=compare();
 CHECK([verified[@"plannedTimingEchoVerified"] isEqual:@YES] &&
       [verified[@"changedCurrentKeys"] containsObject:@"audio.fade_out_eq_mid_gain_curves"] &&
       [verified[@"changedCurrentKeys"] containsObject:@"audio.fade_out_filter_resonance_curves"] &&
       [verified[@"changedNextKeys"] containsObject:@"audio.fade_in_eq_high_gain_curves"] &&
       [verified[@"rendererVerified"] isEqual:@NO]);
 for(NSString *wrong in @[@"[]",@"invalid",[flat stringByReplacingOccurrencesOfString:@"0.5" withString:@"0.49"],
   [flat stringByReplacingOccurrencesOfString:@"0.5" withString:@"true"]]) {
  in[@"audio.fade_in_eq_mid_gain_curves"]=wrong;
  CHECK(!compare());
 }
 in[@"audio.fade_in_eq_mid_gain_curves"]=flat;
 in[@"audio.fade_in_filter_cutoff_curves"]=flat;
 CHECK(!compare());
 in[@"audio.fade_in_filter_resonance_curves"]=flat;
 CHECK([compare()[@"changedNextKeys"] containsObject:@"audio.fade_in_filter_cutoff_curves"]);
 in[@"audio.fade_in_filter_resonance_curves"]=fall;CHECK(!compare());
 [in removeObjectsForKeys:@[@"audio.fade_in_filter_cutoff_curves",@"audio.fade_in_filter_resonance_curves"]];
 out[@"unrelated"]=@"changed";CHECK(!compare());out[@"unrelated"]=@"untouched";
 plan[@"recipe"]=@"AAAA";CHECK(!compare());plan[@"recipe"]=encoded;
 in[@"audio.fade_in_eq_overdrive"]=flat;CHECK(!compare());[in removeObjectForKey:@"audio.fade_in_eq_overdrive"];
 plan[@"durationMs"]=@23999;CHECK(!compare());plan[@"durationMs"]=@24000;
 CHECK(compare()!=nil);
}
static void testDerivedReplayComparator(void){
 NSString *revision=@"18446744073709551615";
 NSMutableDictionary *cb=[@{@"context_uri":A,@"audio.fade_out_start_time":@"100950",@"audio.fade_out_duration":@"3050",@"audio.fade_out_curves":@"out-old",@"audio.fade_out_eq_low_gain_curves":@"eq-old",@"audio.fade_out_filter_cutoff_curves":@"filter-old",@"user.note":@"keep"}mutableCopy];
 NSMutableDictionary *ca=[cb mutableCopy];ca[@"audio.fade_out_start_time"]=@"99430";ca[@"audio.fade_out_duration"]=@"6110";ca[@"audio.fade_out_curves"]=@"out-new";ca[@"audio.fade_out_eq_low_gain_curves"]=@"eq-new";ca[@"audio.fade_out_filter_cutoff_curves"]=@"filter-new";
 NSMutableDictionary *bb=[@{@"audio.fade_in_duration":@"3200",@"audio.fade_overlap":@"3050",@"audio.fade_in_curves":@"in-old",@"audio.fade_in_eq_low_gain_curves":@"eq-in-old",@"audio.fade_in_filter_cutoff_curves":@"filter-in-old",@"audio.speed_automation":@"speed-old",@"audio.fade_in_start_time":@"150",@"audio.automix_mode":@"auto",@"manually_queued":@"true"}mutableCopy];
 NSMutableDictionary *ba=[bb mutableCopy];ba[@"audio.fade_in_duration"]=@"6400";ba[@"audio.fade_overlap"]=@"6110";ba[@"audio.fade_in_curves"]=@"in-new";ba[@"audio.fade_in_eq_low_gain_curves"]=@"eq-in-new";ba[@"audio.fade_in_filter_cutoff_curves"]=@"filter-in-new";ba[@"audio.speed_automation"]=@"speed-new";
 NSArray *ck=[[cb allKeys]sortedArrayUsingSelector:@selector(compare:)],*bk=[[bb allKeys]sortedArrayUsingSelector:@selector(compare:)];
 NSData *curB=provided(trackOrdered(A,@"a",cb,ck,nil),@"context",@[],@[]),*curA=provided(trackOrdered(A,@"a",ca,[[ck reverseObjectEnumerator]allObjects],nil),@"context",@[],@[]);
 NSData *nextB=provided(trackOrdered(B,@"q11",bb,bk,nil),@"queue",@[],@[]),*nextA=provided(trackOrdered(B,@"q11",ba,[[bk reverseObjectEnumerator]allObjects],nil),@"queue",@[],@[]);
 NSData *other=provided(track(C,@"q12",@{@"user.field":@"unchanged"}),@"queue",@[],@[]),*previous=provided(track(C,@"previous-q",@{@"previous":@"unchanged"}),@"context",@[],@[]);
 NSData *before=queueAtRevision(UINT64_MAX,@[nextB,other],curB,previous),*after=queueAtRevision(UINT64_MAX,@[nextA,other],curA,previous);
 NSString *error=nil;NSDictionary *proof=SGAutoDJOrderedQueueDerivedReplayComparison(before,after,A,@"a",B,@"q11",revision,nil,&error);
 NSSet *eck=[NSSet setWithArray:@[@"audio.fade_out_start_time",@"audio.fade_out_duration",@"audio.fade_out_curves",@"audio.fade_out_eq_low_gain_curves",@"audio.fade_out_filter_cutoff_curves"]];
 NSSet *ebk=[NSSet setWithArray:@[@"audio.fade_in_duration",@"audio.fade_overlap",@"audio.fade_in_curves",@"audio.fade_in_eq_low_gain_curves",@"audio.fade_in_filter_cutoff_curves",@"audio.speed_automation"]];
 CHECK([proof[@"compared"]isEqual:@YES]&&[proof[@"rendererVerified"]isEqual:@NO]&&[[NSSet setWithArray:proof[@"changedCurrentKeys"]]isEqual:eck]&&[[NSSet setWithArray:proof[@"changedNextKeys"]]isEqual:ebk]&&[proof[@"changedFieldCount"]isEqual:@11]&&[proof[@"opaqueFieldsPreserved"]isEqual:@YES]&&[proof[@"rowOrderPreserved"]isEqual:@YES]&&[proof[@"metadataEntryOrderTolerated"]isEqual:@YES]);

 CHECK([proof[@"timingBefore"] isEqual:@{@"startAms":@100950,@"durationMs":@3050,@"startBms":@150,@"overlapMs":@3050,@"incomingFadeMs":@3200}]);
 CHECK([proof[@"timingAfter"] isEqual:@{@"startAms":@99430,@"durationMs":@6110,@"startBms":@150,@"overlapMs":@6110,@"incomingFadeMs":@6400}]);

 // The phone replay changed the incoming source cue with the other three plan timings.
 NSMutableDictionary *movedEntry=[ba mutableCopy];movedEntry[@"audio.fade_in_start_time"]=@"1280";
 NSData *movedNext=provided(track(B,@"q11",movedEntry),@"queue",@[],@[]);
 NSData *movedQueue=queueAtRevision(UINT64_MAX,@[movedNext,other],curA,previous);
 NSDictionary *plan=@{@"startAms":@99430,@"startBms":@1280,@"durationMs":@6110};
 proof=SGAutoDJOrderedQueueDerivedReplayComparison(before,movedQueue,A,@"a",B,@"q11",revision,plan,&error);
 CHECK([proof[@"plannedTimingEchoVerified"]isEqual:@YES]&&
       [proof[@"changedNextKeys"]containsObject:@"audio.fade_in_start_time"]&&
       [proof[@"rendererVerified"]isEqual:@NO]);
 CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(before,movedQueue,A,@"a",B,@"q11",revision,nil,NULL));

 NSMutableDictionary *outWithFilter=[ca mutableCopy],*inWithFilter=[movedEntry mutableCopy];
 NSMutableDictionary *outWithoutFilter=[cb mutableCopy],*inWithoutFilter=[bb mutableCopy];
 NSString *outCutoff=@"audio.fade_out_filter_cutoff_curves",*outResonance=@"audio.fade_out_filter_resonance_curves";
 NSString *inCutoff=@"audio.fade_in_filter_cutoff_curves",*inResonance=@"audio.fade_in_filter_resonance_curves";
 NSString *flatFilter=@"[{\"start_point\":0,\"end_point\":1,\"fade_curve\":[{\"x\":0,\"y\":0.5},{\"x\":1,\"y\":0.5}]}]";
 [outWithoutFilter removeObjectForKey:outCutoff];[inWithoutFilter removeObjectForKey:inCutoff];
 outWithFilter[outCutoff]=@"[{\"start_point\":0,\"end_point\":0.5,\"fade_curve\":[{\"x\":0,\"y\":0.5},{\"x\":1,\"y\":0.5}]},{\"start_point\":0.5,\"end_point\":1,\"fade_curve\":[{\"x\":0,\"y\":0.5},{\"x\":0,\"y\":0.5},{\"x\":1,\"y\":1},{\"x\":1,\"y\":1}]}]";
 outWithFilter[outResonance]=flatFilter;inWithFilter[inCutoff]=flatFilter;inWithFilter[inResonance]=flatFilter;
 NSData *filterBefore=queueAtRevision(UINT64_MAX,
     @[provided(track(B,@"q11",inWithoutFilter),@"queue",@[],@[]),other],row(A,@"a",outWithoutFilter),previous);
 NSData *filterAfter=queueAtRevision(UINT64_MAX,
     @[provided(track(B,@"q11",inWithFilter),@"queue",@[],@[]),other],row(A,@"a",outWithFilter),previous);
 proof=SGAutoDJOrderedQueueDerivedReplayComparison(filterBefore,filterAfter,A,@"a",B,@"q11",revision,plan,&error);
 CHECK([proof[@"plannedTimingEchoVerified"]isEqual:@YES]&&
       [proof[@"changedCurrentKeys"]containsObject:outResonance]&&[proof[@"changedNextKeys"]containsObject:inCutoff]);
 CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(filterBefore,filterAfter,A,@"a",B,@"q11",revision,nil,NULL));
 inWithFilter[inResonance]=@"foreign-curve";
 filterAfter=queueAtRevision(UINT64_MAX,@[provided(track(B,@"q11",inWithFilter),@"queue",@[],@[]),other],
     row(A,@"a",outWithFilter),previous);
 CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(filterBefore,filterAfter,A,@"a",B,@"q11",revision,plan,NULL));

 for(NSString *key in plan){
   NSMutableDictionary *wrong=[plan mutableCopy];wrong[key]=@1;
   CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(before,movedQueue,A,@"a",B,@"q11",revision,wrong,NULL));
 }
 movedEntry[@"audio.fade_overlap"]=@"6109";
 movedNext=provided(track(B,@"q11",movedEntry),@"queue",@[],@[]);
 CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(before,queueAtRevision(UINT64_MAX,@[movedNext,other],curA,previous),A,@"a",B,@"q11",revision,plan,NULL));
 movedEntry[@"audio.fade_overlap"]=@"6110";movedEntry[@"audio.fade_in_duration"]=@"32001";
 movedNext=provided(track(B,@"q11",movedEntry),@"queue",@[],@[]);
 CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(before,queueAtRevision(UINT64_MAX,@[movedNext,other],curA,previous),A,@"a",B,@"q11",revision,plan,NULL));

 NSMutableData *dupTrack=[track(B,@"q11",bb)mutableCopy];bytes(dupTrack,3,entry(@"audio.fade_in_duration",@"3200"));
 CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(queueAtRevision(UINT64_MAX,@[provided(dupTrack,@"queue",@[],@[]),other],curB,previous),after,A,@"a",B,@"q11",revision,nil,NULL));
 NSMutableDictionary *userChange=[ca mutableCopy];userChange[@"user.note"]=@"changed";
 CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(before,queueAtRevision(UINT64_MAX,@[nextA,other],provided(trackOrdered(A,@"a",userChange,ck,@42),@"context",@[],@[]),previous),A,@"a",B,@"q11",revision,nil,NULL));
 NSData *otherAudio=provided(track(C,@"q12",@{@"audio.fade_in_duration":@"changed"}),@"queue",@[],@[]);
 CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(before,queueAtRevision(UINT64_MAX,@[nextA,otherAudio],curA,previous),A,@"a",B,@"q11",revision,nil,NULL));
 NSMutableDictionary *added=[ba mutableCopy];added[@"audio.new_field"]=@"new";
 NSMutableDictionary *removed=[ba mutableCopy];[removed removeObjectForKey:@"manually_queued"];
 CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(before,queueAtRevision(UINT64_MAX,@[provided(track(B,@"q11",added),@"queue",@[],@[]),other],curA,previous),A,@"a",B,@"q11",revision,nil,NULL));
 CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(before,queueAtRevision(UINT64_MAX,@[provided(track(B,@"q11",removed),@"queue",@[],@[]),other],curA,previous),A,@"a",B,@"q11",revision,nil,NULL));
 CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(before,queueAtRevision(UINT64_MAX-1,@[nextA,other],curA,previous),A,@"a",B,@"q11",revision,nil,NULL));
 CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(before,after,A,@"wrong-a",B,@"q11",revision,nil,NULL));
 CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(before,after,A,@"a",B,@"wrong-b",revision,nil,NULL));
 CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(before,queueAtRevision(UINT64_MAX,@[provided(trackOrdered(B,@"q11",ba,bk,nil),@"context",@[],@[]),other],curA,previous),A,@"a",B,@"q11",revision,nil,NULL));
 CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(before,queueAtRevision(UINT64_MAX,@[other,nextA],curA,previous),A,@"a",B,@"q11",revision,nil,NULL));

 NSMutableData *unknownBefore=[before mutableCopy],*unknownAfter=[after mutableCopy];num(unknownBefore,99,321);num(unknownAfter,99,321);
 proof=SGAutoDJOrderedQueueDerivedReplayComparison(unknownBefore,unknownAfter,A,@"a",B,@"q11",revision,nil,&error);
 CHECK([proof[@"compared"]isEqual:@YES]&&[proof[@"opaqueFieldsPreserved"]isEqual:@YES]);
 NSMutableData *unknownChanged=[after mutableCopy];num(unknownChanged,99,322);
 CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(unknownBefore,unknownChanged,A,@"a",B,@"q11",revision,nil,NULL));
 NSData *opaqueTrack=provided(trackOrdered(A,@"a",ca,[[ck reverseObjectEnumerator]allObjects],@43),@"context",@[],@[]);
 CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(before,queueAtRevision(UINT64_MAX,@[nextA,other],opaqueTrack,previous),A,@"a",B,@"q11",revision,nil,NULL));
 NSData *unknownCurrentProvider=provided(track(A,@"a",cb),@"queue",@[],@[]);
 NSData *unknownCurrentQueue=queueAtRevision(UINT64_MAX,@[nextB,other],unknownCurrentProvider,previous);
 CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(unknownCurrentQueue,unknownCurrentQueue,A,@"a",B,@"q11",revision,nil,NULL));
 NSData *oldEntry=entryWithOpaque(@"audio.fade_out_duration",@"3050",YES),*newEntry=entryWithOpaque(@"audio.fade_out_duration",@"6110",NO);
 NSData *oldCurrent=provided(trackWithEntries(A,@"a",@[oldEntry]),@"context",@[],@[]),*newCurrent=provided(trackWithEntries(A,@"a",@[newEntry]),@"context",@[],@[]);
 NSData *simpleNext=provided(track(B,@"q11",@{}),@"queue",@[],@[]);
 CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(queueAtRevision(7,@[simpleNext],oldCurrent,nil),queueAtRevision(7,@[simpleNext],newCurrent,nil),A,@"a",B,@"q11",@"7",nil,NULL));
 NSMutableData *overlongRevision=[NSMutableData dataWithBytes:(uint8_t[]){0x08,0x87,0x00} length:3];bytes(overlongRevision,2,oldCurrent);bytes(overlongRevision,3,simpleNext);
 CHECK(!SGAutoDJOrderedQueueDerivedReplayComparison(queueAtRevision(7,@[simpleNext],oldCurrent,nil),overlongRevision,A,@"a",B,@"q11",@"7",nil,NULL));
}
#endif
@interface Life:NSObject<SGAutoDJNativeLifetime>
@property unsigned acquired,canceled;
@end
@implementation Life
-(void)acquire{++_acquired;}-(void)cancel{++_canceled;}
@end
@interface Transport:NSObject<SGAutoDJNativeTransport>
@property NSMutableArray*replies,*lives;@property(copy)dispatch_block_t during;@property unsigned calls;
@end
@implementation Transport
-(instancetype)init{if((self=[super init])){_replies=[NSMutableArray new];_lives=[NSMutableArray new];}return self;}
-(id)callSingle:(NSString*)service method:(NSString*)method payload:(NSData*)payload onResponse:(void(^)(NSData*))reply{CHECK([service isEqual:@"spotify.player.esperanto.proto.ContextPlayer"]);CHECK([method isEqual:@"GetQueue"]);CHECK(payload.length==0);++_calls;Life*life=Life.new;[_lives addObject:life];[_replies addObject:[reply copy]];if(_during)_during();return life;}
@end
static void pump(void){for(unsigned i=0;i<3;++i)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.001]];}
static void answer(Transport*t,NSUInteger n,NSData*data){void(^reply)(NSData*)=t.replies[n];reply(data);pump();}
static NSDictionary*scope(void){return @{@"sessionID":@"sid",@"contextURI":@"spotify:album:65YAjLCn7Jp33nJpOxIPMe",@"playbackID":@"playing-A",@"uri":A,@"uid":@"a",@"controlRevision":@7};}
#include "promoted-manual-tests.inc"
#if SG_DRIVER
static void testManualRemoveDuplicateHistory(void){
 NSDictionary *first=@{@"context_uri":A,@"iteration":@"0",@"preserve":@"same"};
 NSMutableDictionary *second=[first mutableCopy];
 second[@"image_large_url"]=@"spotify:image:fixture";second[@"image_xlarge_url"]=@"spotify:image:fixture";
 second[@"actions.skipping_next_past_track"]=@"resume";second[@"actions.skipping_prev_past_track"]=@"resume";
 NSData *pastA=row(A,@"seed-uid",first),*pastB=row(A,@"seed-uid",second);
 NSData *current=provided(track(A,@"queued-current",@{@"manually_queued":@"true"}),@"queue",@[],@[]);
 NSMutableData *wire=[queueAtRevision(7,@[row(@"spotify:delimiter",@"delimiter0",@{})],current,pastA)mutableCopy];bytes(wire,4,pastB);
 NSString *error=nil;NSDictionary *decoded=SGAutoDJOrderedQueueDecode(wire,A,@"queued-current",&error);
 CHECK(decoded&&[decoded[@"previousTracks"]count]==2&&error==nil);
 CHECK([decoded[@"previousTracks"][0][@"uri"]isEqual:decoded[@"previousTracks"][1][@"uri"]]&&
       [decoded[@"previousTracks"][0][@"uid"]isEqual:decoded[@"previousTracks"][1][@"uid"]]);
 CHECK([decoded[@"nextTracks"][0][@"kind"]isEqual:@"delimiter"]&&[decoded[@"initialSegmentCount"]isEqual:@0]);
 NSMutableDictionary *conflict=[second mutableCopy];conflict[@"audio.fade_in_duration"]=@"2510";
 NSMutableData *bad=[queueAtRevision(7,@[row(@"spotify:delimiter",@"delimiter0",@{})],current,pastA)mutableCopy];
 bytes(bad,4,row(A,@"seed-uid",conflict));CHECK(!SGAutoDJOrderedQueueDecode(bad,A,@"queued-current",NULL));
 NSMutableData *differentURI=[queueAtRevision(7,@[row(@"spotify:delimiter",@"delimiter0",@{})],current,pastA)mutableCopy];
 bytes(differentURI,4,row(B,@"seed-uid",first));CHECK(!SGAutoDJOrderedQueueDecode(differentURI,A,@"queued-current",NULL));
 NSString *path=NSProcessInfo.processInfo.environment[@"AUTODJ_QUEUE_POSTREMOVE"];
 if(path.length){
  NSData *raw=[NSData dataWithContentsOfFile:path];NSString *actualError=nil;
  NSDictionary *actual=raw?SGAutoDJOrderedQueueDecode(raw,@"spotify:track:0U0ldCRmgCqhVvD6ksG63j",@"q4",&actualError):nil;
  CHECK(actual&&actualError==nil&&[actual[@"currentProvider"]isEqual:@"queue"]&&
        [actual[@"previousTracks"]count]==2&&[actual[@"nextTracks"][0][@"kind"]isEqual:@"delimiter"]&&
        [actual[@"initialSegmentCount"]isEqual:@0]);
 }
}
#endif
int main(void){@autoreleasepool{
 {
    NSString *album=@"spotify:album:65YAjLCn7Jp33nJpOxIPMe";
    NSString *station=[@"spotify:station:" stringByAppendingString:[A substringFromIndex:8]];
    CHECK(SGAutoDJReplayOriginMatches(A,nil));
    CHECK(!SGAutoDJReplayOriginMatches(album,nil));
    CHECK(SGAutoDJReplayOriginMatches(album,@{@"current":album,@"next":album}));
    CHECK(SGAutoDJReplayOriginMatches(album,@{@"current":album,@"next":station,@"seed":A}));
    CHECK(!SGAutoDJReplayOriginMatches(album,@{@"current":album,@"next":station,@"seed":B}));
    CHECK(!SGAutoDJReplayOriginMatches(album,@{@"current":album,@"next":station}));
    CHECK(!SGAutoDJReplayOriginMatches(album,@{@"current":A,@"next":album}));
    CHECK(!SGAutoDJReplayOriginMatches(album,@{@"current":album,@"next":album,@"extra":@1}));
    CHECK(!SGAutoDJReplayOriginMatches(album,@{@"current":album,@"next":NSNull.null}));
    CHECK(!SGAutoDJReplayOriginMatches(A,@{@"current":A,@"next":A}));
 }

 testTrackSeedAutoplayAdmission();
 testPromotedManualCurrentAdmission();
#if SG_DRIVER
 testManualRemoveDuplicateHistory();
 testDerivedReplayComparator();
 testPhraseReplay();
 // Compatibility tests for the earlier driver-only projection codec.
 // raw projection survive exactly, including delimiters and unknown row fields.
 {NSDictionary *original=@{@"title":@"B",@"preserve":@"untouched"};
  NSMutableDictionary *autoMap=[original mutableCopy];autoMap[@"automix.mode"]=@"auto";
  NSData *manual=provided(track(B,@"q7",original),@"queue",@[],@[]);
  NSMutableData *currentRaw=[row(A,@"a",@{@"current-opaque":@"preserve"})mutableCopy];num(currentRaw,99,818);
  NSMutableData *other=[row(C,@"c",@{@"keep":@"all"})mutableCopy];num(other,99,1234);
  NSData *delimiter=row(@"spotify:delimiter",@"d",@{}),*previous=row(C,@"previous-c",@{@"previous":@"yes"});
  NSMutableData *wire=[queue(@[manual,delimiter,other],currentRaw)mutableCopy];bytes(wire,4,previous);
  NSString *error=nil;NSData *request=SGAutoDJOrderedQueueModeRequest(wire,A,@"a",@"18446744073709551615",B,@"q7",original,autoMap,&error);
  NSMutableData *changedTrack=[track(B,@"q7",original)mutableCopy];bytes(changedTrack,3,entry(@"automix.mode",@"auto"));
  NSMutableData *wanted=[NSMutableData data];num(wanted,3,UINT64_MAX);
  bytes(wanted,1,provided(changedTrack,@"queue",@[],@[]));bytes(wanted,1,delimiter);bytes(wanted,1,other);bytes(wanted,2,previous);
  CHECK(request&&[request isEqual:wanted]&&!error);
  NSData *replay=SGAutoDJOrderedQueueReplayRequest(wire,A,@"a",@"18446744073709551615",&error);
  NSMutableData *replayProjection=[NSMutableData new];num(replayProjection,3,UINT64_MAX);
  bytes(replayProjection,1,manual);bytes(replayProjection,1,delimiter);bytes(replayProjection,1,other);bytes(replayProjection,2,previous);
  CHECK(replay&&[replay isEqual:replayProjection]);
  NSMutableData *afterReplay=[NSMutableData new];num(afterReplay,1,17);bytes(afterReplay,2,currentRaw);
  bytes(afterReplay,3,manual);bytes(afterReplay,3,delimiter);bytes(afterReplay,3,other);bytes(afterReplay,4,previous);
  NSDictionary *sameMapTarget=@{@"role":@"next",@"rawIndex":@0,@"uri":B,@"uid":@"q7",
      @"expectedMetadata":original,@"replacementMetadata":original};
  NSDictionary *replayEcho=SGAutoDJOrderedQueueMutationEcho(wire,afterReplay,A,@"a",sameMapTarget,
      @"18446744073709551615",&error);
  CHECK([replayEcho[@"echoed"]isEqual:@YES]&&[replayEcho[@"targetOpaqueFieldsVerified"]isEqual:@YES],
        "fresh revision replay echo proves unchanged CURRENT, map, order and opaque row bytes");
  CHECK(!SGAutoDJOrderedQueueReplayRequest(wire,A,@"wrong-current",@"18446744073709551615",NULL));
  CHECK(!SGAutoDJOrderedQueueModeRequest(wire,A,@"a",@"1",B,@"q7",original,autoMap,NULL));
  CHECK(!SGAutoDJOrderedQueueModeRequest(wire,A,@"a",@"18446744073709551615",B,@"wrong",original,autoMap,NULL));
  NSMutableDictionary *foreign=[autoMap mutableCopy];foreign[@"title"]=@"changed";
  CHECK(!SGAutoDJOrderedQueueModeRequest(wire,A,@"a",@"18446744073709551615",B,@"q7",original,foreign,NULL));
  CHECK(!SGAutoDJOrderedQueueModeRequest(wire,A,@"a",@"18446744073709551615",B,@"q7",original,original,NULL));
  NSData *changed=queue(@[provided(track(B,@"q7",autoMap),@"queue",@[],@[])],nil);
  CHECK(SGAutoDJOrderedQueueModeRequest(changed,A,@"a",@"18446744073709551615",B,@"q7",autoMap,original,NULL));
  CHECK(!SGAutoDJOrderedQueueModeRequest(queue(@[manual,delimiter,manual],nil),A,@"a",@"18446744073709551615",B,@"q7",original,autoMap,NULL));
  // Once the owned occurrence is in PREVIOUS, restore its mode in place.
  NSData *ownedPrevious=provided(track(B,@"q7",autoMap),@"queue",@[],@[]);
  NSMutableData *promoted=[queue(@[other],nil)mutableCopy];
  bytes(promoted,4,ownedPrevious);bytes(promoted,4,previous);
  NSMutableData *restored=[NSMutableData data];num(restored,3,UINT64_MAX);
  bytes(restored,1,other);bytes(restored,2,manual);bytes(restored,2,previous);
  CHECK([SGAutoDJOrderedQueueModeRequest(promoted,A,@"a",@"18446744073709551615",B,@"q7",autoMap,original,NULL)isEqual:restored]);
  CHECK(!SGAutoDJOrderedQueueModeRequest(promoted,A,@"a",@"18446744073709551615",B,@"q7",original,autoMap,NULL));
  NSData *currentlyPlaying=queue(@[other],ownedPrevious);
  CHECK(!SGAutoDJOrderedQueueModeRequest(currentlyPlaying,B,@"q7",@"18446744073709551615",B,@"q7",autoMap,original,NULL));
  NSMutableData *unknownTop=[wire mutableCopy];num(unknownTop,99,1);
  CHECK(!SGAutoDJOrderedQueueModeRequest(unknownTop,A,@"a",@"18446744073709551615",B,@"q7",original,autoMap,NULL));
 }
#endif
 // Production pure codec tests run in both driver and release builds.
 {NSDictionary *base=@{@"title":@"B"};NSMutableDictionary *mode=[base mutableCopy];mode[@"automix.mode"]=@"auto";
  NSMutableData *rawB=[provided(track(B,@"q20",base),@"queue",@[],@[]) mutableCopy];num(rawB,99,456);
  NSData *b=rawB,*c=provided(track(C,@"q21",@{}),@"queue",@[],@[]);
  NSData *before=queue(@[b,c],nil);NSDictionary *target=@{@"role":@"next",@"rawIndex":@0,@"uri":B,@"uid":@"q20",@"expectedMetadata":base,@"replacementMetadata":mode};
  NSString *error=nil;NSData *projection=SGAutoDJOrderedQueueMutationRequest(before,nil,A,@"a",@"18446744073709551615",SGAutoDJQueuePublishIncomingMode,target,nil,&error);
  NSMutableData *changedTrack=[track(B,@"q20",base) mutableCopy];bytes(changedTrack,3,entry(@"automix.mode",@"auto"));
  NSMutableData *changedProvided=[provided(changedTrack,@"queue",@[],@[]) mutableCopy];num(changedProvided,99,456);
  NSMutableData *expected=[NSMutableData new];num(expected,3,UINT64_MAX);bytes(expected,1,changedProvided);bytes(expected,1,c);
  CHECK(projection&&[projection isEqual:expected]);
  NSMutableData *template=[NSMutableData new];bytes(template,4,[NSData dataWithBytes:"opaque-options" length:14]);num(template,3,7);bytes(template,5,[NSData dataWithBytes:"opaque-log" length:10]);num(template,99,123);
  NSData *enveloped=SGAutoDJOrderedQueueMutationRequest(before,template,A,@"a",@"18446744073709551615",SGAutoDJQueuePublishIncomingMode,target,nil,&error);
  CHECK(enveloped&&[enveloped rangeOfData:[NSData dataWithBytes:"opaque-options" length:14] options:0 range:NSMakeRange(0,enveloped.length)].location!=NSNotFound);
  CHECK(enveloped&&[enveloped rangeOfData:[NSData dataWithBytes:"opaque-log" length:10] options:0 range:NSMakeRange(0,enveloped.length)].location!=NSNotFound);
  NSData *after=queue(@[changedProvided,c],nil);
  CHECK(decode(before)!=nil);CHECK(decode(after)!=nil);
  NSDictionary *echoTarget=@{@"role":@"next",@"rawIndex":@0,@"uri":B,@"uid":@"q20",@"expectedMetadata":base,@"replacementMetadata":mode};
  NSDictionary *echo=SGAutoDJOrderedQueueMutationEcho(before,after,A,@"a",echoTarget,@"18446744073709551615",&error);CHECK(echo[@"echoed"]);CHECK([echo[@"targetOpaqueFieldsVerified"]isEqual:@YES]);
  NSData *badEcho=queue(@[b,provided(track(C,@"q21",@{@"unexpected":@"change"}),@"queue",@[],@[])],nil);
  CHECK(!SGAutoDJOrderedQueueMutationEcho(before,badEcho,A,@"a",echoTarget,@"18446744073709551615",NULL));
  NSDictionary *recipeBase=@{@"title":@"B"};NSMutableDictionary *recipe=[recipeBase mutableCopy];recipe[@"automix.auto_transition_recipe"]=@"opaque-recipe";
  NSDictionary *future=@{@"role":@"next",@"rawIndex":@0,@"uri":B,@"uid":@"q20",@"adjacentURI":C,@"adjacentUID":@"q21",@"expectedMetadata":recipeBase,@"replacementMetadata":recipe};
  CHECK(SGAutoDJOrderedQueueMutationRequest(before,nil,A,@"a",@"18446744073709551615",SGAutoDJQueuePublishFutureRecipe,future,nil,NULL));
  NSDictionary *previous=@{@"role":@"previous",@"rawIndex":@0,@"uri":B,@"uid":@"q20",@"expectedMetadata":mode,@"replacementMetadata":base};
  CHECK(!SGAutoDJOrderedQueueMutationRequest(before,nil,A,@"a",@"18446744073709551615",SGAutoDJQueueRestoreOwnedFields,previous,@{@"automix.mode":@"auto"},NULL));
  NSData *movedRow=provided(track(B,@"q20",mode),@"queue",@[],@[]),*priorC=provided(track(A,@"prior-c",@{}),@"queue",@[],@[]);
  NSMutableData *moved=[queue(@[c],nil) mutableCopy];bytes(moved,4,priorC);bytes(moved,4,movedRow);
  NSDictionary *restore=@{@"role":@"previous",@"rawIndex":@1,@"uri":B,@"uid":@"q20",@"expectedMetadata":mode,@"replacementMetadata":base};
  NSData *restoreRequest=SGAutoDJOrderedQueueMutationRequest(moved,nil,A,@"a",@"18446744073709551615",SGAutoDJQueueRestoreOwnedFields,restore,@{@"automix.mode":@"auto"},NULL);
  CHECK(restoreRequest!=nil);
  NSData *delimiter=row(@"spotify:delimiter",@"d",@{});NSMutableData *movedNext=[queue(@[delimiter,movedRow],nil) mutableCopy];
  NSDictionary *restoreNext=@{@"role":@"next",@"rawIndex":@1,@"uri":B,@"uid":@"q20",@"expectedMetadata":mode,@"replacementMetadata":base};
  CHECK(SGAutoDJOrderedQueueMutationRequest(movedNext,nil,A,@"a",@"18446744073709551615",SGAutoDJQueueRestoreOwnedFields,restoreNext,@{@"automix.mode":@"auto"},NULL)!=nil);
  CHECK(!SGAutoDJOrderedQueueMutationRequest(moved,nil,A,@"a",@"1",SGAutoDJQueueRestoreOwnedFields,restore,@{@"automix.mode":@"auto"},NULL));
  NSMutableData *duplicate=[moved mutableCopy];bytes(duplicate,3,movedRow);
  CHECK(!SGAutoDJOrderedQueueMutationRequest(duplicate,nil,A,@"a",@"18446744073709551615",SGAutoDJQueueRestoreOwnedFields,restore,@{@"automix.mode":@"auto"},NULL));
  NSDictionary *badPurpose=@{@"role":@"next",@"rawIndex":@0,@"uri":B,@"uid":@"q20",@"expectedMetadata":base,@"replacementMetadata":@{@"automix.mode":@"auto",@"title":@"overwritten"}};
  CHECK(!SGAutoDJOrderedQueueMutationRequest(before,nil,A,@"a",@"18446744073709551615",SGAutoDJQueuePublishIncomingMode,badPurpose,nil,NULL));
 }
 NSData*b=row(B,@"b",@{@"automix.mode":@"auto",@"preserve":@"all"}),*c=row(C,@"c",@{}),*del=row(@"spotify:delimiter",@"delimiter0",@{}),*good=queue(@[b,c,del,b],nil);
 NSDictionary*d=decode(good);CHECK(d);CHECK([d[@"queueRevision"]isEqual:@"18446744073709551615"]);CHECK([d[@"rawNextTrackCount"]isEqual:@4]);CHECK([d[@"nextTracks"]count]==4);CHECK([d[@"nextTracks"][0][@"metadata"]isEqual:@{@"automix.mode":@"auto",@"preserve":@"all"}]);CHECK([d[@"nextTracks"][0][@"complete"]boolValue]);CHECK([d[@"nextTracks"][1][@"canonicalMode"]isEqual:@"absent"]);CHECK([d[@"nextTracks"][2][@"kind"]isEqual:@"delimiter"]);CHECK(![d[@"nextTracks"][2][@"complete"]boolValue]);
 {
  NSString *station=[@"spotify:station:" stringByAppendingString:[B substringFromIndex:8]];
  NSDictionary *same=@{@"context_uri":station,@"autoplay.is_autoplay":@"true",@"iteration":@"0"};
  NSData *current=provided(track(A,@"a",same),@"autoplay",@[],@[]);
  NSData *recent=provided(track(C,@"recent",same),@"autoplay",@[],@[]);
  NSData *other=provided(track(C,@"other",@{@"context_uri":@"spotify:station:track:other",@"autoplay.is_autoplay":@"true"}),@"autoplay",@[],@[]);
  NSData *seed=row(B,@"seed",@{@"context_uri":B});
  for(NSArray *history in @[@[seed,recent],@[row(B,@"seed",@{}),recent],@[seed,del,recent],@[seed,other,recent]]){
   NSMutableData *wire=[queue(@[],current) mutableCopy];
   for(NSData *past in history)bytes(wire,4,past);
   NSArray *rows=decode(wire)[@"previousTracks"];
   CHECK(rows.count==history.count);
   CHECK(![rows[0][@"cleanupComplete"] boolValue]);
   CHECK([rows.lastObject[@"cleanupComplete"] boolValue]==[history isEqual:@[seed,recent]]);
   CHECK(![rows.lastObject[@"complete"] boolValue]);
  }
  NSData *initialSeed=row(B,@"seed",@{@"context_uri":B,@"iteration":@"0"});
  NSData *repeatedSeed=row(B,@"seed",@{@"context_uri":B,@"iteration":@"1"});
  NSData *next=provided(track(C,@"next-recommendation",same),@"autoplay",@[],@[]);
  NSMutableData *repeated=[queue(@[next],current) mutableCopy];
  for(NSData *past in @[initialSeed,repeatedSeed,recent])bytes(repeated,4,past);
  NSDictionary *afterManualQueue=decode(repeated);
  CHECK([afterManualQueue[@"nextTracks"][0][@"complete"]boolValue]);
  CHECK([afterManualQueue[@"previousTracks"]count]==3);
  CHECK(![afterManualQueue[@"previousTracks"][0][@"complete"]boolValue]);
  CHECK(![afterManualQueue[@"previousTracks"][1][@"complete"]boolValue]);
  CHECK([afterManualQueue[@"previousTracks"][2][@"cleanupComplete"]boolValue]);
  for(NSData *conflict in @[row(B,@"seed",@{@"context_uri":B,@"iteration":@"2"}),
                           row(B,@"seed",@{@"context_uri":B,@"iteration":@"1",@"automix.mode":@"auto"})]){
   NSMutableData *wire=[queue(@[next],current) mutableCopy];
   bytes(wire,4,initialSeed);bytes(wire,4,conflict);
   CHECK(!decode(wire));
  }
  NSMutableDictionary *projected=[same mutableCopy];
  projected[@"image_large_url"]=@"alternate-cover";
  projected[@"actions.skipping_next_past_track"]=@"false";
  NSData *alternate=provided(track(C,@"recent",projected),@"autoplay",@[],@[]);
  NSMutableData *duplicated=[queue(@[provided(track(B,@"upcoming",same),@"autoplay",@[],@[])],current) mutableCopy];
  for(NSData *past in @[seed,recent,seed,alternate])bytes(duplicated,4,past);
  NSDictionary *projection=decode(duplicated);
  CHECK([projection[@"nextTracks"][0][@"complete"]boolValue]);
  CHECK([projection[@"previousTracks"]count]==4);
  CHECK([projection[@"previousTracks"][1][@"cleanupComplete"]boolValue]);
  CHECK([projection[@"previousTracks"][3][@"metadata"]isEqual:projected]);
  projected[@"automix.mode"]=@"auto";
  bytes(duplicated,4,provided(track(C,@"recent",projected),@"autoplay",@[],@[]));
  CHECK(!decode(duplicated));
 }
 CHECK([d[@"initialSegmentCount"]isEqual:@2]);CHECK([d[@"nextTracks"][0][@"initialSegment"]boolValue]);CHECK(![d[@"nextTracks"][2][@"initialSegment"]boolValue]);CHECK(![d[@"nextTracks"][3][@"initialSegment"]boolValue]);CHECK([d[@"nextTracks"][3][@"rawIndex"]isEqual:@3]);
 CHECK(decode(queue(@[b,c,del,row(B,@"b",@{@"different-later-iteration":@"preserved"})],nil)));
 CHECK(!decode(queue(@[b,c,del,row(C,@"b",@{})],nil)));
 CHECK([decode(queue(@[del,b,c],nil))[@"initialSegmentCount"]isEqual:@0]);
 CHECK([decode(queue(@[b,b,c],nil))[@"nextTracks"]count]==3);
 CHECK(!decode(queue(@[b,row(B,@"b",@{@"preserve":@"changed"})],nil)));CHECK(!decode(queue(@[b,row(C,@"b",@{})],nil)));
 CHECK(!decode(queue(@[b,provided(track(B,@"b",@{@"automix.mode":@"auto",@"preserve":@"all"}),@"autoplay",@[],@[])],nil)));
 CHECK(!decode(queue(@[b,provided(track(B,@"b",@{@"automix.mode":@"auto",@"preserve":@"all"}),@"context",@[@"x"],@[])],nil)));
 CHECK(decode(queue(@[row(A,@"a",@{@"automix.mode":@"auto"}),b],row(A,@"a",@{}))));
 for(NSString*key in @[@"automix.mode",@"automix.mode_unknown",@"fade_in_mode",@"automix.fade_out_mode"]){NSDictionary*x=decode(queue(@[row(B,@"b",@{key:@""}),c],nil));CHECK([x[@"nextTracks"][0][@"canonicalMode"]isEqual:@"conflict"]);}
 CHECK([decode(queue(@[row(B,@"b",@{@"vitrine.autodj.transaction":@"owned-or-foreign"}),c],nil))[@"nextTracks"][0][@"canonicalMode"]isEqual:@"unknown"]);
 for(NSData*invalid in @[provided(nil,@"context",@[],@[]),row(@"spotify:episode:0123456789ABCDEFGHIJKL",@"b",@{}),row(B,@"",@{}),provided(track(B,@"b",@{}),@"queue",@[],@[]),provided(track(B,@"b",@{}),@"context",@[@""],@[]),provided(track(B,@"b",@{}),@"context",@[],@[@"blocked"])]){
  NSDictionary*x=decode(queue(@[invalid,c],nil));CHECK(x);CHECK(![x[@"nextTracks"][0][@"complete"]boolValue]);CHECK([x[@"nextTracks"]count]==2);
 }
 for(NSString*hidden in @[@"true",@"1",@"",@"unknown"]){NSDictionary*x=decode(queue(@[row(B,@"b",@{@"hidden":hidden}),c],nil));CHECK(![x[@"nextTracks"][0][@"complete"]boolValue]);}
 CHECK([decode(queue(@[row(B,@"b",@{@"hidden":@"false",@"iteration":@"7"}),c],nil))[@"nextTracks"][0][@"complete"]boolValue]);
 CHECK([decode(queue(@[b,c,row(@"spotify:meta:delimiter",@"delimiter0",@{}),b],nil))[@"initialSegmentCount"]isEqual:@2]);
 CHECK(!decode(queue(@[row(B,@"b",@{@"iteration":@"1"}),row(C,@"c",@{@"iteration":@"2"})],nil)));
 CHECK(!decode(queue(@[row(B,@"b",@{@"iteration":@"2"}),c],row(A,@"a",@{@"iteration":@"1"}))));
 CHECK(decode(queue(@[row(B,@"b",@{@"iteration":@"7"}),row(C,@"c",@{@"iteration":@"7"}),del,row(B,@"b",@{@"iteration":@"8"})],row(A,@"a",@{@"iteration":@"7"}))));
 CHECK(!decode(queue(@[b,c],row(A,@"wrong",@{}))));
 NSMutableData*t=[track(B,@"b",@{})mutableCopy];str(t,1,B);CHECK(!decode(queue(@[provided(t,@"context",@[],@[])],nil)));
 t=[track(B,@"b",@{})mutableCopy];bytes(t,3,entry(@"duplicate",@"x"));bytes(t,3,entry(@"duplicate",@"x"));CHECK(!decode(queue(@[provided(t,@"context",@[],@[])],nil)));
 t=[track(B,@"b",@{})mutableCopy];num(t,8,1);CHECK(![decode(queue(@[provided(t,@"context",@[],@[]),c],nil))[@"nextTracks"][0][@"complete"]boolValue]);
 t=[b mutableCopy];str(t,4,@"context");CHECK(!decode(queue(@[t,c],nil)));
 t=[good mutableCopy];num(t,1,3);CHECK(!decode(t));t=[good mutableCopy];bytes(t,2,row(A,@"a",@{}));CHECK(!decode(t));
 for(NSData*bad in @[[NSData dataWithBytes:(uint8_t[]){0x12,0x80}length:2],[NSData dataWithBytes:(uint8_t[]){0x0b}length:1],[NSMutableData dataWithLength:4*1024*1024+1]])CHECK(!decode(bad));
 NSMutableArray*many=[NSMutableArray new];for(unsigned i=0;i<512;++i)[many addObject:b];CHECK(!decode(queue(many,nil)));[many removeLastObject];CHECK(decode(queue(many,nil)));
 NSMutableDictionary*large=[NSMutableDictionary new];NSString*value=[@"" stringByPaddingToLength:65536 withString:@"x" startingAtIndex:0];for(unsigned i=0;i<33;++i)large[[NSString stringWithFormat:@"k%u",i]]=value;CHECK(!decode(queue(@[row(B,@"b",large),c],nil)));
 // Explicit RPC/receipt epochs, ordinary completion lifetime is release-only.
 __block NSDictionary*s=scope();__block double now=10;__block unsigned updates=0;Transport*transport=Transport.new;
 SGAutoDJOrderedQueue*q=[[SGAutoDJOrderedQueue alloc]initWithSnapshot:^{return s;}clock:^{return now;}];[q setTransport:transport];__weak SGAutoDJOrderedQueue*weak=q;q.didUpdate=^{++updates;CHECK([weak witness]!=nil);[weak tick];};
 for(unsigned i=0;i<4;++i)[q tick];CHECK(transport.calls==0);NSString*error=nil;CHECK([q requestRefresh:&error]);CHECK(![q requestRefresh:&error]);CHECK(transport.calls==1);CHECK(![q witness]);
 answer(transport,0,good);NSDictionary*w=[q witness];CHECK(w&&updates==1);CHECK([w[@"boundIdentity"]isEqual:@[@"sid",s[@"contextURI"],@"playing-A",A,@"a",@7]]);CHECK([w[@"acceptedGeneration"]unsignedIntegerValue]>0);CHECK(CFGetTypeID((__bridge CFTypeRef)w[@"acceptedGeneration"])!=CFBooleanGetTypeID());CHECK([w[@"receivedAt"]isEqual:@10]);Life*l=transport.lives[0];CHECK(l.canceled==0&&l.acquired==0);
 answer(transport,0,good);CHECK(updates==1);now=11;CHECK([q witness]);now=11.001;CHECK(![q witness]);now=9;CHECK(![q witness]);now=12;
 CHECK([q requestRefresh:&error]);CHECK(![q witness]);[q invalidate];answer(transport,1,good);CHECK(![q witness]&&updates==1);l=transport.lives[1];CHECK(l.canceled==1&&l.acquired==1);
 CHECK([q requestRefresh:&error]);answer(transport,2,good);NSUInteger prior=[[q witness][@"acceptedGeneration"]unsignedIntegerValue];CHECK(prior>[w[@"acceptedGeneration"]unsignedIntegerValue]);
 CHECK([q requestRefresh:&error]);now=20;answer(transport,3,good);CHECK(![q witness]);CHECK([[q status][@"timeouts"]isEqual:@1]);CHECK(![q requestRefresh:&error]);[q invalidate];now=29.999;CHECK(![q requestRefresh:&error]);now=30;CHECK([q requestRefresh:&error]);answer(transport,4,good);CHECK([q witness]);
 for(NSString*k in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"controlRevision"]){
  s=scope();CHECK([q requestRefresh:&error]);NSUInteger i=transport.replies.count-1;NSMutableDictionary*m=[s mutableCopy];m[k]=[k isEqual:@"controlRevision"]?@8:@"changed";s=m;answer(transport,i,good);CHECK(![q witness]);CHECK(![[q status][@"pending"]boolValue]);
 }
 s=scope();CHECK([q requestRefresh:&error]);NSUInteger i=transport.replies.count-1;answer(transport,i,[NSData dataWithBytes:(uint8_t[]){0x12,0xff}length:2]);CHECK(![q witness]);CHECK([[q status][@"rejections"]unsignedIntegerValue]==1);CHECK(![q requestRefresh:&error]);now+=10;
 NSData *previousCurrent=queue(@[b,c],row(A,@"previous-occurrence",@{}));
 CHECK([q requestRefresh:&error]);answer(transport,transport.replies.count-1,previousCurrent);
 CHECK(![q witness]);now+=.249;CHECK(![q requestRefresh:&error]);
 now+=.001;CHECK([q requestRefresh:&error]);answer(transport,transport.replies.count-1,good);
 CHECK([q witness]);CHECK([q requestRefresh:&error]);answer(transport,transport.replies.count-1,previousCurrent);
 CHECK(![q witness]);now+=.25;CHECK(![q requestRefresh:&error]);now+=9.75;
 for(id revision in @[@YES,@(-1),@1.5]){NSMutableDictionary*m=[scope()mutableCopy];m[@"controlRevision"]=revision;s=m;CHECK(![q requestRefresh:&error]);}s=scope();
 // Returned old lifetime must not replace a newer one during call reentry.
 Transport*reentrant=Transport.new;[q setTransport:reentrant];__weak Transport*weakTransport=reentrant;reentrant.during=^{if(weakTransport.calls==1){[weak invalidate];CHECK([weak requestRefresh:NULL]);}};
 CHECK([q requestRefresh:&error]);CHECK(reentrant.calls==2);Life*old=reentrant.lives[0],*new=reentrant.lives[1];CHECK(old.canceled==1&&new.canceled==0);[q invalidate];CHECK(new.canceled==1);reentrant.during=nil;
 // Accepted callback stores state before didUpdate can invalidate/reenter.
 [q setTransport:transport];q.didUpdate=^{++updates;CHECK([weak witness]);[weak invalidate];};CHECK([q requestRefresh:NULL]);answer(transport,transport.replies.count-1,good);CHECK(![q witness]);
 // Old callback snapshot reentry must not clear a newer same-binding read.
 __block BOOL rearmOnSnapshot=NO;__block SGAutoDJOrderedQueue*holder=nil;Transport*rt=Transport.new;
 SGAutoDJOrderedQueue*rq=[[SGAutoDJOrderedQueue alloc]initWithSnapshot:^{if(rearmOnSnapshot){rearmOnSnapshot=NO;[holder invalidate];CHECK([holder requestRefresh:NULL]);}return scope();}clock:^{return now;}];holder=rq;[rq setTransport:rt];CHECK([rq requestRefresh:NULL]);rearmOnSnapshot=YES;answer(rt,0,good);CHECK(rt.calls==2);CHECK([[rq status][@"pending"]boolValue]);CHECK(![rq witness]);Life*rl=rt.lives[1];CHECK(rl.canceled==0);answer(rt,1,good);CHECK([rq witness]);CHECK(![[rq status][@"pending"]boolValue]);holder=nil;
 // Both complete native wire fixtures retain all80 raw NEXT records and full maps.
 if(NSProcessInfo.processInfo.environment[@"AUTODJ_QUEUE_56D"]&&NSProcessInfo.processInfo.environment[@"AUTODJ_QUEUE_47"])
 for(NSDictionary*fixture in @[@{@"path":NSProcessInfo.processInfo.environment[@"AUTODJ_QUEUE_56D"],@"bytes":@143487,@"revision":@"12236767250223148975",@"prefix":@2,@"Bcount":@59,@"Ccount":@51},@{@"path":NSProcessInfo.processInfo.environment[@"AUTODJ_QUEUE_47"],@"bytes":@136290,@"revision":@"8432468918065460447",@"prefix":@7,@"Bcount":@44,@"Ccount":@44}]){
  NSData*actual=[NSData dataWithContentsOfFile:fixture[@"path"]];CHECK(actual.length==[fixture[@"bytes"]unsignedIntegerValue]);NSString*actualError=nil;NSDictionary*real=SGAutoDJOrderedQueueDecode(actual,A,@"59a72c4edb72c071df34",&actualError);CHECK(real);CHECK(actualError==nil);if(!real)continue;
  CHECK([real[@"queueRevision"]isEqual:fixture[@"revision"]]);CHECK([real[@"rawNextTrackCount"]isEqual:@80]);CHECK([real[@"nextTracks"]count]==80);CHECK([real[@"initialSegmentCount"]isEqual:fixture[@"prefix"]]);
  CHECK([real[@"nextTracks"][0][@"uri"]isEqual:B]);CHECK([real[@"nextTracks"][1][@"uri"]isEqual:C]);CHECK([real[@"nextTracks"][0][@"complete"]boolValue]&&[real[@"nextTracks"][1][@"complete"]boolValue]);
  CHECK([real[@"nextTracks"][0][@"metadata"]count]==[fixture[@"Bcount"]unsignedIntegerValue]);CHECK([real[@"nextTracks"][1][@"metadata"]count]==[fixture[@"Ccount"]unsignedIntegerValue]);
  NSUInteger boundary=[fixture[@"prefix"]unsignedIntegerValue];CHECK([real[@"nextTracks"][boundary][@"kind"]isEqual:@"delimiter"]);CHECK(![real[@"nextTracks"][boundary][@"initialSegment"]boolValue]);CHECK(![real[@"nextTracks"][boundary+1][@"initialSegment"]boolValue]);
  NSData*j=[NSJSONSerialization dataWithJSONObject:real options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:NULL];NSString*out=[fixture[@"prefix"]isEqual:@2]?@"actual-56d-decoded.json":@"actual-47-decoded.json";CHECK([j writeToFile:[NSProcessInfo.processInfo.environment[@"AUTODJ_QUEUE_DECODE_OUT"] stringByAppendingPathComponent:out] atomically:YES]);
 }
 printf("ordered-queue:%u checks,%u failures\n",checks,failures);return failures?1:0;
}}
