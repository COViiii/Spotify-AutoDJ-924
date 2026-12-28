#import "../../Core/SGAutoDJCatalogueRecommendation.h"
#import "SGAutoDJOrderedQueue.h"
#import "Shared/AutoMix/SGAutoDJStreamingRuntime.h"
#include <stdint.h>
#include <string.h>
#include <math.h>
#if SG_DRIVER
#include <CommonCrypto/CommonDigest.h>
#endif
typedef struct {const uint8_t *bytes;NSUInteger length,cursor,*budget;BOOL bad;} OQReader;
typedef struct {uint32_t number;unsigned wire;uint64_t integer;const uint8_t *bytes;NSUInteger length;} OQField;
static BOOL OQVarint(OQReader *r,uint64_t *value){*value=0;for(unsigned i=0;i<10;++i){if(r->cursor==r->length){r->bad=YES;return NO;}uint8_t b=r->bytes[r->cursor++];if(i==9&&b>1){r->bad=YES;return NO;}*value|=(uint64_t)(b&127)<<(7*i);if(!(b&128))return YES;}r->bad=YES;return NO;}
static BOOL OQNext(OQReader *r,OQField *f){
 if(r->bad||r->cursor==r->length)return NO;uint64_t key,n=0;
 if(!*r->budget||!OQVarint(r,&key)||!(key>>3)||(key>>3)>0x1fffffff){r->bad=YES;return NO;}--*r->budget;
 *f=(OQField){.number=(uint32_t)(key>>3),.wire=key&7};
 switch(f->wire){case 0:return OQVarint(r,&f->integer);case 1:n=8;break;case 2:if(!OQVarint(r,&n))return NO;break;case 5:n=4;break;default:r->bad=YES;return NO;}
 if(n>r->length-r->cursor){r->bad=YES;return NO;}f->bytes=r->bytes+r->cursor;f->length=(NSUInteger)n;r->cursor+=f->length;return YES;
}
static BOOL OQOnce(OQField f,unsigned wire,uint64_t *seen){uint64_t bit=UINT64_C(1)<<f.number;if(f.wire!=wire||(*seen&bit))return NO;*seen|=bit;return YES;}
static NSString *OQString(OQField f,NSUInteger cap){if(f.wire!=2||f.length>cap||(f.length&&memchr(f.bytes,0,f.length)))return nil;return [[NSString alloc]initWithBytes:f.bytes length:f.length encoding:NSUTF8StringEncoding];}
typedef struct {NSUInteger fields,strings;} OQBudget;
static BOOL OQSpend(NSString *value,OQBudget *budget){NSUInteger n=[value lengthOfBytesUsingEncoding:NSUTF8StringEncoding];if(n>budget->strings)return NO;budget->strings-=n;return YES;}
static BOOL OQText(id value,NSUInteger cap){if(![value isKindOfClass:NSString.class]||![value length]||[value length]>cap)return NO;NSData*d=[value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];return d&&d.length<=cap&&!memchr(d.bytes,0,d.length);}
static BOOL OQTrackURI(id uri){if(![uri isKindOfClass:NSString.class]||[uri length]!=36||![uri hasPrefix:@"spotify:track:"])return NO;for(NSUInteger i=14;i<36;++i){unichar c=[uri characterAtIndex:i];if(!((c>='a'&&c<='z')||(c>='A'&&c<='Z')||(c>='0'&&c<='9')))return NO;}return YES;}
static BOOL OQUnsignedInteger(id value,uint64_t *out);
static NSString *OQManualQueueMarker(id value){
 if(!value)return @"missing";
 if(![value isKindOfClass:NSString.class])return @"invalid";
 if([value isEqual:@"true"])return @"true";
 if([value isEqual:@"false"])return @"false";
 return @"invalid";
}
static NSString *OQMode(NSDictionary *map){
 id mode=map[@"automix.mode"];BOOL conflict=mode&&![mode isEqual:@"auto"];
 for(NSString*k in map)if(([k hasPrefix:@"automix.mode"]&&![k isEqual:@"automix.mode"])||[k isEqual:@"fade_in_mode"]||[k isEqual:@"fade_out_mode"]||[k hasSuffix:@".fade_in_mode"]||[k hasSuffix:@".fade_out_mode"])conflict=YES;
 if(conflict)return @"conflict";if(map[@"vitrine.autodj.transaction"])return @"unknown";return mode?@"auto":@"absent";
}
static BOOL OQEntry(OQField message,OQBudget *budget,NSMutableDictionary *map,BOOL *complete){
 OQReader r={message.bytes,message.length,0,&budget->fields,NO};OQField f;uint64_t seen=0;NSString*key=@"",*value=@"";
 while(OQNext(&r,&f)){if(f.number==1){if(!OQOnce(f,2,&seen)||(key=OQString(f,1024))==nil)return NO;}else if(f.number==2){if(!OQOnce(f,2,&seen)||(value=OQString(f,65536))==nil)return NO;}else *complete=NO;}
 if(r.bad||map[key]||!OQSpend(key,budget)||!OQSpend(value,budget))return NO;map[key]=value;return YES;
}
static NSDictionary *OQTrack(OQField message,OQBudget *budget){
 OQReader r={message.bytes,message.length,0,&budget->fields,NO};OQField f;uint64_t seen=0;NSString*uri=@"",*uid=@"";NSMutableDictionary*map=[NSMutableDictionary new];BOOL complete=YES;
 while(OQNext(&r,&f)){
  if(f.number==1){if(!OQOnce(f,2,&seen)||(uri=OQString(f,1024))==nil)return nil;}
  else if(f.number==2){if(!OQOnce(f,2,&seen)||(uid=OQString(f,1024))==nil)return nil;}
  else if(f.number==3){if(f.wire!=2||map.count==4096||!OQEntry(f,budget,map,&complete))return nil;}
  else complete=NO;
 }
 if(r.bad||!OQSpend(uri,budget)||!OQSpend(uid,budget))return nil;
 return @{@"uri":uri,@"uid":uid,@"metadata":[map copy],@"canonicalMode":OQMode(map),@"knownTrackFields":@(complete)};
}
// A hidden Autoplay pagination marker ends the usable prefix. It is
// retained in the projection at its raw index and never becomes a track.
static BOOL OQAutoplayPage(NSString *uri,NSString *uid,NSString *provider,NSDictionary *metadata){
 NSString *prefix=@"spotify:meta:page:";
 if(![provider isEqual:@"autoplay"]||![uri hasPrefix:prefix]||![metadata[@"hidden"]isEqual:@"true"])return NO;
 NSString *index=[uri substringFromIndex:prefix.length];
 if(!index.length||index.length>9)return NO;
 for(NSUInteger i=0;i<index.length;++i){unichar c=[index characterAtIndex:i];if(c<'0'||c>'9')return NO;}
 return [uid isEqual:[NSString stringWithFormat:@"page%@_0",index]];
}
static NSDictionary *OQProvided(OQField message,OQBudget*budget){
 OQReader r={message.bytes,message.length,0,&budget->fields,NO};OQField f;uint64_t seen=0;NSDictionary*track=nil;NSString*provider=@"";NSMutableArray*removed=[NSMutableArray new],*blocked=[NSMutableArray new];BOOL known=YES;
 while(OQNext(&r,&f)){
  if(f.number==1){if(!OQOnce(f,2,&seen)||(track=OQTrack(f,budget))==nil)return nil;}
  else if(f.number==2||f.number==3){NSString*v=OQString(f,4096);if(!v||!OQSpend(v,budget)||removed.count+blocked.count>=4096)return nil;[(f.number==2?removed:blocked)addObject:v];}
  else if(f.number==4){if(!OQOnce(f,2,&seen)||(provider=OQString(f,1024))==nil)return nil;}
  else known=NO;
 }
 if(r.bad||!OQSpend(provider,budget))return nil;
 if(!track)track=@{@"uri":@"",@"uid":@"",@"metadata":@{},@"canonicalMode":@"unknown",@"knownTrackFields":@NO};
 NSMutableDictionary*row=[track mutableCopy];NSString*kind=OQTrackURI(row[@"uri"])?@"track":(([row[@"uri"]isEqual:@"spotify:delimiter"]||[row[@"uri"]isEqual:@"spotify:meta:delimiter"])?@"delimiter":@"unknown");
 if(known&&[track[@"knownTrackFields"]boolValue]&&!removed.count&&!blocked.count&&
    OQAutoplayPage(row[@"uri"],row[@"uid"],provider,row[@"metadata"]))kind=@"delimiter";
 row[@"kind"]=kind;row[@"provider"]=provider;row[@"removed"]=[removed copy];row[@"blocked"]=[blocked copy];
 BOOL structural=known&&[track[@"knownTrackFields"]boolValue]&&[kind isEqual:@"track"]&&OQText(track[@"uid"],1024)&&(!track[@"metadata"][@"hidden"]||[track[@"metadata"][@"hidden"]isEqual:@"false"])&&!removed.count&&!blocked.count;
 // A standalone row never grants autoplay permission. The decoder below binds
 // the narrowly supported autoplay prefix to CURRENT; native materialization
 // and ownership still have to admit any actual write independently.
 row[@"structurallyComplete"]=@(structural);
 row[@"complete"]=@(structural&&[provider isEqual:@"context"]);
 row[@"publicationBlockReason"]=[kind isEqual:@"delimiter"]?@"delimiter-boundary-unverified":
     ![provider isEqual:@"context"]?@"provider-unverified":!structural?@"incomplete-native-row":@"";
 [row removeObjectForKey:@"knownTrackFields"];return [row copy];
}
// GetQueue can append a second history projection during autoplay. Its
// decoration and skip-action fields can lag even when the occurrence and
// all playback metadata agree. Compare the full rows outside these fields.
static BOOL OQEquivalentAutoplayHistory(NSDictionary *first,NSDictionary *second,NSString *station){
 if(![station hasPrefix:@"spotify:station:track:"]||
    ![first[@"provider"]isEqual:@"autoplay"]||![second[@"provider"]isEqual:@"autoplay"]||
    ![first[@"structurallyComplete"]boolValue]||![second[@"structurallyComplete"]boolValue])return NO;
 NSDictionary *firstMap=first[@"metadata"],*secondMap=second[@"metadata"];
 if(![firstMap[@"context_uri"]isEqual:station]||![secondMap[@"context_uri"]isEqual:station]||
    ![firstMap[@"autoplay.is_autoplay"]isEqual:@"true"]||![secondMap[@"autoplay.is_autoplay"]isEqual:@"true"])return NO;
 NSArray *projectionFields=@[@"image_large_url",@"image_xlarge_url",
     @"actions.skipping_next_past_track",@"actions.skipping_prev_past_track"];
 NSMutableDictionary *leftMap=[firstMap mutableCopy],*rightMap=[secondMap mutableCopy];
 [leftMap removeObjectsForKeys:projectionFields];
 [rightMap removeObjectsForKeys:projectionFields];
 if(![leftMap isEqual:rightMap])return NO;
 NSMutableDictionary *left=[first mutableCopy],*right=[second mutableCopy];
 [left removeObjectForKey:@"metadata"];
 [right removeObjectForKey:@"metadata"];
 return [left isEqual:right];
}
// Spotify can return the same standalone track twice in PREVIOUS after a
// manually queued successor replaces the current row. Artwork and skip-action
// decorations may differ between those projections; playback identity and all
// other metadata must still agree. This never relaxes NEXT ordering/admission.
static BOOL OQEquivalentContextSeedHistory(NSDictionary *first,NSDictionary *second){
 if(![first[@"provider"]isEqual:@"context"]||![second[@"provider"]isEqual:@"context"]||
    ![first[@"structurallyComplete"]isEqual:@YES]||![second[@"structurallyComplete"]isEqual:@YES]||
    ![first[@"kind"]isEqual:@"track"]||![second[@"kind"]isEqual:@"track"]||
    ![first[@"uri"]isEqual:second[@"uri"]]||![first[@"uid"]isEqual:second[@"uid"]])return NO;
 NSDictionary *firstMap=first[@"metadata"],*secondMap=second[@"metadata"];
 NSString *uri=first[@"uri"],*iteration=firstMap[@"iteration"];
 if(![firstMap[@"context_uri"]isEqual:uri]||![secondMap[@"context_uri"]isEqual:uri]||
    ![iteration isKindOfClass:NSString.class]||![iteration isEqual:secondMap[@"iteration"]])return NO;
 NSArray *presentationFields=@[@"image_large_url",@"image_xlarge_url",
     @"actions.skipping_next_past_track",@"actions.skipping_prev_past_track"];
 NSMutableDictionary *leftMap=[firstMap mutableCopy],*rightMap=[secondMap mutableCopy];
 [leftMap removeObjectsForKeys:presentationFields];[rightMap removeObjectsForKeys:presentationFields];
 if(![leftMap isEqual:rightMap])return NO;
 NSMutableDictionary *left=[first mutableCopy],*right=[second mutableCopy];
 [left removeObjectForKey:@"metadata"];[right removeObjectForKey:@"metadata"];
 return [left isEqual:right];
}
// Autoplay can retain both visits to the Search seed after a manual queue.
// They share a UID, so neither history row can identify a cleanup target.
static BOOL OQRepeatedSearchSeedHistory(NSDictionary *first, NSDictionary *second, NSDictionary *current) {
 NSDictionary *initialMap=first[@"metadata"], *repeatMap=second[@"metadata"], *currentMap=current[@"metadata"];
 NSString *uri=first[@"uri"];
 if(![current[@"provider"]isEqual:@"autoplay"]||
    ![currentMap[@"autoplay.is_autoplay"]isEqual:@"true"]||
    ![first[@"provider"]isEqual:@"context"]||![second[@"provider"]isEqual:@"context"]||
    ![first[@"structurallyComplete"]boolValue]||![second[@"structurallyComplete"]boolValue]||
    ![uri isEqual:second[@"uri"]]||![first[@"uid"]isEqual:second[@"uid"]]||
    ![initialMap[@"context_uri"]isEqual:uri]||
    ![currentMap[@"context_uri"]isEqual:[@"spotify:station:" stringByAppendingString:[uri substringFromIndex:8]]]||
    ![initialMap[@"iteration"]isEqual:@"0"]||![repeatMap[@"iteration"]isEqual:@"1"])return NO;
 NSMutableDictionary *expectedMap=[initialMap mutableCopy];
 expectedMap[@"iteration"]=@"1";
 return [expectedMap isEqual:repeatMap];
}
static NSString *const OQCurrentIdentityMismatch = @"Ordered GetQueue current identity mismatch";
NSDictionary *SGAutoDJOrderedQueueDecode(NSData*response,NSString*currentURI,NSString*currentUID,NSString**error){
 if(error)*error=nil;
 if(![response isKindOfClass:NSData.class]||!response.length||response.length>4*1024*1024||!OQTrackURI(currentURI)||!OQText(currentUID,1024)){if(error)*error=@"Invalid bounded ordered queue input/current identity";return nil;}
 OQBudget budget={200000,2*1024*1024};OQReader r={response.bytes,response.length,0,&budget.fields,NO};OQField f;uint64_t seen=0,revision=0;NSUInteger tracks=0;NSDictionary*current=nil;NSMutableArray*next=[NSMutableArray new],*previous=[NSMutableArray new];
 while(OQNext(&r,&f)){
  if(f.number==1){if(!OQOnce(f,0,&seen))goto malformed;revision=f.integer;}
  else if(f.number>=2&&f.number<=4){if(f.wire!=2||++tracks>512)goto malformed;NSDictionary*row=OQProvided(f,&budget);if(!row)goto malformed;
   if(f.number==2){if(!OQOnce(f,2,&seen))goto malformed;current=row;}else if(f.number==3)[next addObject:row];else [previous addObject:row];
  }
 }
 if(r.bad)goto malformed;
 if(!OQTrackURI(current[@"uri"])||!OQText(current[@"uid"],1024)){if(error)*error=@"Ordered GetQueue current identity unavailable";return nil;}
 if(![current[@"uri"]isEqual:currentURI]||![current[@"uid"]isEqual:currentUID]){if(error)*error=OQCurrentIdentityMismatch;return nil;}
 {
  NSMutableDictionary*byIdentity=[NSMutableDictionary new],*uriByUID=[NSMutableDictionary new];NSMutableArray*ordered=[NSMutableArray new];
  NSString*iteration=current[@"metadata"][@"iteration"];
  uriByUID[currentUID]=currentURI;BOOL initial=YES;NSUInteger segment=0,prefixCount=0,index=0;
  BOOL manualPrefix=[current[@"metadata"][@"context_uri"] isEqual:currentURI];
  for(NSDictionary*row in next){NSString*uid=row[@"uid"],*uri=row[@"uri"];
   if(uid.length){if(uriByUID[uid]&&![uriByUID[uid]isEqual:uri])goto ambiguous;uriByUID[uid]=uri;}
   BOOL delimiter=[row[@"kind"]isEqual:@"delimiter"];
   // A single-track seed can reappear after the explicit queue with a
   // new iteration before the first delimiter. Keep it out of the prefix
   // only when the preceding rows are complete, distinct manual entries.
   BOOL repeatedSeedAfterManualQueue=initial&&index>0&&manualPrefix&&
       [current[@"provider"]isEqual:@"context"]&&[row[@"provider"]isEqual:@"context"]&&
       [uri isEqual:currentURI]&&[uid isEqual:currentUID]&&
       iteration&&row[@"metadata"][@"iteration"]&&
       ![iteration isEqual:row[@"metadata"][@"iteration"]];
   if(repeatedSeedAfterManualQueue){initial=NO;++segment;}
   if(![row[@"provider"]isEqual:@"queue"]||![row[@"structurallyComplete"]boolValue]||
       [uid isEqual:currentUID]||byIdentity[@[uri,uid]])manualPrefix=NO;
   if(initial&&!delimiter){
    ++prefixCount;NSString*rowIteration=row[@"metadata"][@"iteration"];if(iteration&&rowIteration&&![iteration isEqual:rowIteration])goto ambiguous;if(!iteration&&rowIteration)iteration=rowIteration;
    if([row[@"kind"]isEqual:@"track"]&&uid.length){NSArray*identity=@[uri,uid];NSDictionary*prior=byIdentity[identity];if(prior&&![prior isEqual:row])goto ambiguous;byIdentity[identity]=row;}
   }
   NSMutableDictionary*annotated=[row mutableCopy];annotated[@"initialSegment"]=@(initial&&!delimiter);annotated[@"projectionSegment"]=@(segment);annotated[@"rawIndex"]=@(index++);[ordered addObject:[annotated copy]];
   if(delimiter){initial=NO;++segment;}
  }
  // PREVIOUS remains a separate typed projection. It can supply cleanup
  // evidence but never extends NEXT's publication prefix or merges whole maps.
  NSMutableArray*orderedPrevious=[NSMutableArray array];NSMutableDictionary*priorRows=[NSMutableDictionary dictionary];BOOL previousInitial=YES,repeatedSearchSeed=NO;NSUInteger previousSegment=0,previousIndex=0;
  for(NSDictionary*row in previous){NSString*uid=row[@"uid"],*uri=row[@"uri"];
   if(uid.length){if(uriByUID[uid]&&![uriByUID[uid]isEqual:uri])goto ambiguous;uriByUID[uid]=uri;}
   BOOL delimiter=[row[@"kind"]isEqual:@"delimiter"];
   if(previousInitial&&!delimiter&&uid.length){
    NSDictionary *prior=priorRows[uid];
    if(prior&&OQEquivalentContextSeedHistory(prior,row))prior=nil;
    if(previousIndex==1)repeatedSearchSeed=OQRepeatedSearchSeedHistory(prior,row,current);
    if(prior&&![prior isEqual:row]&&!(previousIndex==1&&repeatedSearchSeed)&&
       (![current[@"provider"]isEqual:@"autoplay"]||
        ![current[@"metadata"][@"autoplay.is_autoplay"]isEqual:@"true"]||
        !OQEquivalentAutoplayHistory(prior,row,current[@"metadata"][@"context_uri"])))goto ambiguous;
    if(!prior)priorRows[uid]=row;
   }
   NSMutableDictionary*a=[row mutableCopy];a[@"initialSegment"]=@(previousInitial&&!delimiter);a[@"projectionSegment"]=@(previousSegment);a[@"rawIndex"]=@(previousIndex++);a[@"queueRole"]=@"previous";[orderedPrevious addObject:a];
   if(delimiter){previousInitial=NO;++previousSegment;}
  }
#if SG_DRIVER
  // Physical q1/q2/q3 evidence identifies the explicit queue prefix. Only
  // the first row can join the seed for this current-pair experiment.
  if([current[@"provider"]isEqual:@"context"]&&
     [current[@"metadata"][@"context_uri"]isEqual:currentURI]&&ordered.count){
   NSMutableDictionary *first=[ordered[0]mutableCopy];
   if([first[@"provider"]isEqual:@"queue"]&&[first[@"initialSegment"]isEqual:@YES]&&
      [first[@"structurallyComplete"]isEqual:@YES]&&
      [first[@"metadata"][@"manually_queued"]isEqual:@"true"]&&![first[@"uid"]isEqual:currentUID]){
    first[@"complete"]=@YES;first[@"publicationBlockReason"]=@"";
    first[@"providerPolicy"]=@"manual-current-pair-experiment";
    ordered[0]=first;
   }
  }
#endif
  // Reported 16 Pro observation: after the seed finishes, NEXT is a contiguous
  // autoplay segment. This narrow rule admits only WITHIN that segment when
  // CURRENT independently carries the same provider. A context -> autoplay
  // edge, delimiter, incomplete/unknown row, or provider switch never opens it.
  // This is structural admission; native materialization/refresh guards and
  // device audio acceptance remain independent and may still reject the pair.
  BOOL autoplay=[current[@"provider"] isEqual:@"autoplay"] && [current[@"structurallyComplete"] isEqual:@YES];
  BOOL autoplayPrefix=autoplay;
  for (NSUInteger i=0; i<ordered.count && autoplay; ++i) {
   NSMutableDictionary *row=[ordered[i] mutableCopy];
   autoplayPrefix=autoplayPrefix && [row[@"initialSegment"] isEqual:@YES] &&
       [row[@"structurallyComplete"] isEqual:@YES] && [row[@"provider"] isEqual:@"autoplay"];
   row[@"complete"]=@(autoplayPrefix);
   row[@"publicationBlockReason"]=autoplayPrefix?@"":
       ([row[@"kind"] isEqual:@"delimiter"]||![row[@"initialSegment"] isEqual:@YES])?
           @"delimiter-boundary-unverified":@"autoplay-segment-boundary-unverified";
   row[@"providerPolicy"]=@"same-provider-autoplay-prefix-v1";
   ordered[i]=[row copy];
  }
  if(autoplay){BOOL cleanupPrefix=YES,startsWithSearchSeed=NO;
   NSString *station=current[@"metadata"][@"context_uri"];
   for(NSUInteger i=0;i<orderedPrevious.count;++i){
    NSMutableDictionary *row=[orderedPrevious[i]mutableCopy];
    BOOL complete=[row[@"initialSegment"]isEqual:@YES]&&[row[@"structurallyComplete"]isEqual:@YES];
    // Search history can start with the original seed, before the same
    // station's recommendations. This exception only admits PREVIOUS reads.
    if(i==0&&complete&&[row[@"provider"]isEqual:@"context"]&&
       [row[@"metadata"][@"context_uri"]isEqual:row[@"uri"]]&&
       [current[@"metadata"][@"autoplay.is_autoplay"]isEqual:@"true"]){
     NSString *seedStation=[@"spotify:station:" stringByAppendingString:[row[@"uri"] substringFromIndex:8]];
     startsWithSearchSeed=[station isEqual:seedStation];
    }
    BOOL sameStation=!startsWithSearchSeed||
       ([row[@"metadata"][@"context_uri"]isEqual:station]&&[row[@"metadata"][@"autoplay.is_autoplay"]isEqual:@"true"]);
    BOOL seedHistory=repeatedSearchSeed&&i<2;
    if(seedHistory)row[@"complete"]=@NO;
    BOOL recommendation=complete&&[row[@"provider"]isEqual:@"autoplay"]&&sameStation;
    row[@"cleanupComplete"]=@(cleanupPrefix&&recommendation);
    cleanupPrefix=cleanupPrefix&&(recommendation||seedHistory||(i==0&&startsWithSearchSeed));
    orderedPrevious[i]=[row copy];
   }
  }
  return @{@"currentURI":currentURI,@"currentUID":currentUID,@"currentMetadata":current[@"metadata"],@"currentComplete":@([current[@"complete"] boolValue]||autoplay),@"currentStructurallyComplete":current[@"structurallyComplete"],@"currentCanonicalMode":current[@"canonicalMode"],@"currentProvider":current[@"provider"],@"currentPublicationBlockReason":autoplay?@"":current[@"publicationBlockReason"],@"queueRevision":[NSNumber numberWithUnsignedLongLong:revision].stringValue,@"rawNextTrackCount":@(next.count),@"nextTrackCount":@(ordered.count),@"nextProjectionComplete":@YES,@"initialSegmentCount":@(prefixCount),@"nextTracks":[ordered copy],@"rawPreviousTrackCount":@(previous.count),@"previousTracks":[orderedPrevious copy]};
 }
ambiguous:if(error)*error=@"Conflicting ordered queue identity/projection metadata";return nil;
malformed:if(error)*error=@"Malformed, duplicate or over-budget ordered queue data";return nil;
}
static NSArray *OQBinding(NSDictionary*s){
 if(![s isKindOfClass:NSDictionary.class])return nil;NSMutableArray*a=[NSMutableArray new];
 for(NSString*k in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid"]){if(!OQText(s[k],1024))return nil;[a addObject:[s[k] copy]];}
 if(!OQTrackURI(s[@"uri"]))return nil;id revision=s[@"controlRevision"];
 if(![revision isKindOfClass:NSNumber.class]||CFGetTypeID((__bridge CFTypeRef)revision)==CFBooleanGetTypeID()||!strchr("cCsSiIlLqQ",[revision objCType][0])||(strchr("csilq",[revision objCType][0])&&[revision longLongValue]<0))return nil;
 [a addObject:[revision copy]];return [a copy];
}
// A user-inserted row carries its own provider and marker. Its context_uri
// can name the screen the song was added from, independently of playback.
static BOOL OQExplicitlyQueued(NSDictionary *metadata) {
 return [metadata isKindOfClass:NSDictionary.class] && [metadata[@"manually_queued"] isEqual:@"true"] &&
        (!metadata[@"is_queued"] || [metadata[@"is_queued"] isEqual:@"true"]);
}
static BOOL OQReturnsToAutoplay(NSDictionary *incoming, NSString *contextURI) {
 return [incoming[@"autoplay.is_autoplay"] isEqual:@"true"] &&
        SGAutoDJRecommendationOriginMatchesSource(incoming[@"context_uri"], contextURI);
}
// PREVIOUS is chronological in GetQueue. Walk back through the same station
// and explicit manual inserts to the catalogue track that actually seeded it.
static NSString *OQCatalogueStationSeed(NSDictionary *queue,NSString *context,NSString *station) {
 if (![station hasPrefix:@"spotify:station:track:"] || !SGAutoDJContextIsCatalogue(SGAutoDJContextKindForURI(context))) return nil;
 for (NSDictionary *row in [queue[@"previousTracks"] reverseObjectEnumerator]) {
  NSDictionary *map=row[@"metadata"];
  if (![row[@"initialSegment"] isEqual:@YES] || ![row[@"structurallyComplete"] isEqual:@YES] ||
      map[@"vitrine.autodj.transaction"]) return nil;
  NSString *provider=row[@"provider"];
  if ([provider isEqual:@"autoplay"] && [map[@"autoplay.is_autoplay"] isEqual:@"true"] && [map[@"context_uri"] isEqual:station]) continue;
  if ([provider isEqual:@"queue"] && OQExplicitlyQueued(map)) continue;
  if ([provider isEqual:@"context"] && SGAutoDJRowOriginMatchesContext(map[@"context_uri"],context) &&
      SGAutoDJAutoplayStationMatchesContext(station,row[@"uri"])) return row[@"uri"];
  return nil;
 }
 return nil;
}
NSDictionary *SGAutoDJOrderedCatalogueRecommendationRoute(NSDictionary *queue,NSString *context,NSDictionary *next) {
 NSDictionary *current=queue[@"currentMetadata"],*incoming=next[@"metadata"];
 NSString *source=current[@"context_uri"], *dest=incoming[@"context_uri"], *seed=nil;
 if (![queue[@"currentProvider"] isEqual:@"autoplay"] || ![next[@"provider"] isEqual:@"autoplay"] ||
     ![queue[@"currentStructurallyComplete"] isEqual:@YES] || ![next[@"structurallyComplete"] isEqual:@YES] ||
     ![next[@"initialSegment"] isEqual:@YES] || ![current[@"autoplay.is_autoplay"] isEqual:@"true"] ||
     ![incoming[@"autoplay.is_autoplay"] isEqual:@"true"]) return nil;
 if (!SGAutoDJRecommendationContinuationMatches(context,source,dest,nil)) {
  seed=OQCatalogueStationSeed(queue,context,source) ?: OQCatalogueStationSeed(queue,context,dest);
  if (!SGAutoDJRecommendationContinuationMatches(context,source,dest,seed)) return nil;
 }
 NSMutableDictionary *route=[@{@"recommendationCurrentOrigin":source,@"recommendationNextOrigin":dest} mutableCopy];
 if (seed) route[@"recommendationSeedTrack"]=seed;
 return route;
}
static BOOL OQManualReturnToRecommendation(NSDictionary *queue,NSString *context,NSDictionary *map) {
 if (OQReturnsToAutoplay(map,context)) return YES;
 if (![map[@"autoplay.is_autoplay"] isEqual:@"true"]) return NO;
 NSString *station=map[@"context_uri"];
 if ([queue[@"currentProvider"] isEqual:@"context"]) {
  return SGAutoDJCatalogueRecommendationMatches(context,queue[@"currentURI"],queue[@"currentMetadata"][@"context_uri"],station);
 }
 return OQCatalogueStationSeed(queue,context,station)!=nil;
}
static BOOL OQQueueHasUniqueOccurrence(NSDictionary *queue, NSString *uri, NSString *uid);

// This is a read-only decision over a typed ordered queue receipt. No scan past
// NEXT[0], no provider name guess, and no projection merging can authorize it.
static NSDictionary *OQCurrentPairAdmission(NSDictionary *queue,NSDictionary *s,double now,BOOL readOnly) {
 NSMutableDictionary *answer=[@{@"allowed":@NO,@"reason":@"queue-witness-unavailable",
     @"rendererVerified":@NO,@"recommendationProviderContractVerified":@NO} mutableCopy];
 if(![queue isKindOfClass:NSDictionary.class]||![s isKindOfClass:NSDictionary.class]||!isfinite(now)||now<0)return answer;
 NSArray *expected=OQBinding(s);
 if(!expected||![queue[@"boundIdentity"]isEqual:expected]||
    ![queue[@"currentURI"]isEqual:s[@"uri"]]||![queue[@"currentUID"]isEqual:s[@"uid"]]||
    !OQTrackURI(s[@"nextURI"])||!OQText(s[@"nextUID"],1024)||[s[@"uid"]isEqual:s[@"nextUID"]]){
  answer[@"reason"]=@"queue-occurrence-binding-mismatch";return answer;
 }
 id generation=queue[@"acceptedGeneration"],received=queue[@"receivedAt"];
 if(![generation isKindOfClass:NSNumber.class]||CFGetTypeID((__bridge CFTypeRef)generation)==CFBooleanGetTypeID()||
    !strchr("cCsSiIlLqQ",[generation objCType][0])||[generation unsignedLongLongValue]==0||
    (strchr("csilq",[generation objCType][0])&&[generation longLongValue]<0)||
    ![received isKindOfClass:NSNumber.class]||CFGetTypeID((__bridge CFTypeRef)received)==CFBooleanGetTypeID()||
    !isfinite([received doubleValue])||[received doubleValue]<0||[received doubleValue]>now||now-[received doubleValue]>1.0){
  answer[@"reason"]=@"queue-witness-stale-or-unaccepted";return answer;
 }
 answer[@"acceptedGeneration"]=generation;answer[@"queueRevision"]=queue[@"queueRevision"]?:NSNull.null;
 answer[@"boundIdentity"]=expected;
 answer[@"queueReceivedAt"]=received;
 answer[@"currentProvider"]=queue[@"currentProvider"]?:NSNull.null;
 BOOL autoplay=[queue[@"currentProvider"]isEqual:@"autoplay"];
 BOOL explicitCurrent=[queue[@"currentProvider"]isEqual:@"queue"]&&
     [queue[@"currentStructurallyComplete"]isEqual:@YES]&&OQExplicitlyQueued(queue[@"currentMetadata"]);
 if(!explicitCurrent&&((![queue[@"currentProvider"]isEqual:@"context"]&&!autoplay)||![queue[@"currentComplete"]isEqual:@YES])){
  answer[@"reason"]=@"current-provider-or-row-unverified";return answer;
 }
 NSArray *rows=[queue[@"nextTracks"]isKindOfClass:NSArray.class]?queue[@"nextTracks"]:nil;
 NSDictionary *first=rows.count&&[rows[0]isKindOfClass:NSDictionary.class]?rows[0]:nil;
 if(!first){answer[@"reason"]=@"recommendation-not-exposed";return answer;}
 answer[@"nextProvider"]=first[@"provider"]?:NSNull.null;
 answer[@"nextKind"]=first[@"kind"]?:NSNull.null;
 answer[@"nextRawIndex"]=first[@"rawIndex"]?:NSNull.null;
 NSDictionary *firstMetadata=[first[@"metadata"]isKindOfClass:NSDictionary.class]?first[@"metadata"]:@{};
 id firstRawIndex=first[@"rawIndex"];
 BOOL firstIndex=OQUnsignedInteger(firstRawIndex,NULL)&&[firstRawIndex unsignedLongLongValue]==0;
 BOOL firstURI=[first[@"uri"]isEqual:s[@"nextURI"]];
 BOOL firstUID=[first[@"uid"]isEqual:s[@"nextUID"]];
 // Bounded, privacy-safe witness for the exact fresh NEXT[0] row. It exposes
 // only the queue provider and validated shape/marker fields, never metadata.
 // This is diagnostic evidence only; provider/admission guards below remain
 // unchanged and continue to reject an unverified context→queue edge.
 answer[@"firstNextRowEvidence"]=@{
   @"freshOccurrenceBound":@YES,@"rawIndex":firstRawIndex?:NSNull.null,
   @"provider":first[@"provider"]?:NSNull.null,
   @"uriMatchesSnapshot":@(firstURI),@"uidMatchesSnapshot":@(firstUID),
   @"initialSegment":@([first[@"initialSegment"]isEqual:@YES]),
   @"structurallyComplete":@([first[@"structurallyComplete"]isEqual:@YES]),
   @"metadataFieldCount":@(firstMetadata.count),
   @"manuallyQueuedValue":OQManualQueueMarker(firstMetadata[@"manually_queued"]),
   @"isNextZero":@(firstIndex)
 };
 if(![first[@"initialSegment"]isEqual:@YES]||[first[@"kind"]isEqual:@"delimiter"]){
  answer[@"reason"]=@"delimiter-boundary-unverified";return answer;
 }
 BOOL manualContextTrack=[queue[@"currentProvider"]isEqual:@"context"]&&
     SGAutoDJContextKindForURI(s[@"contextURI"])==SGAutoDJContextTrack&&
     [queue[@"currentMetadata"][@"context_uri"]isEqual:s[@"uri"]];
 BOOL manualQueueRow=[first[@"provider"]isEqual:@"queue"]&&
     OQExplicitlyQueued(firstMetadata)&&
     [first[@"structurallyComplete"]isEqual:@YES]&&[first[@"kind"]isEqual:@"track"];
 SGAutoDJContextKind kind=SGAutoDJContextKindForURI(s[@"contextURI"]);
 if(kind==SGAutoDJContextVitrineDJ){
  NSDictionary *currentMap=queue[@"currentMetadata"];
  if(![s[@"vitrineDJPair"]isEqual:@YES]||![s[@"currentPairOnly"]isEqual:@YES]||
     !SGAutoDJVitrineOccurrence(s[@"contextURI"],s[@"uid"])||
     !SGAutoDJVitrineOccurrence(s[@"contextURI"],s[@"nextUID"])||
     ![queue[@"currentProvider"]isEqual:@"context"]||![first[@"provider"]isEqual:@"context"]||
     ![currentMap isKindOfClass:NSDictionary.class]||
     (currentMap[@"context_uri"]&&![currentMap[@"context_uri"]isEqual:s[@"contextURI"]])||
     (firstMetadata[@"context_uri"]&&![firstMetadata[@"context_uri"]isEqual:s[@"contextURI"]])||
     OQExplicitlyQueued(currentMap)||OQExplicitlyQueued(firstMetadata)||
     !OQQueueHasUniqueOccurrence(queue,s[@"uri"],s[@"uid"])||
     !OQQueueHasUniqueOccurrence(queue,s[@"nextURI"],s[@"nextUID"])){
   answer[@"reason"]=@"vitrine-dj-set-or-occurrence-unverified";return answer;
  }
 }
 BOOL catalogueSource=[queue[@"currentProvider"]isEqual:@"context"]&&
     SGAutoDJContextIsCatalogue(kind)&&
     [queue[@"currentStructurallyComplete"]isEqual:@YES]&&
     SGAutoDJRowOriginMatchesContext(queue[@"currentMetadata"][@"context_uri"],s[@"contextURI"]);
 BOOL manualCatalogueEdge=catalogueSource&&manualQueueRow;
 BOOL manualQueueEdge=(manualContextTrack&&manualQueueRow)||manualCatalogueEdge;
 // A fresh explicit CURRENT can be mixed even when the app started observing
 // after it was inserted. Unmarked rows still need natural promotion evidence.
 BOOL manualReturnContext=explicitCurrent&&[first[@"provider"]isEqual:@"context"]&&
     SGAutoDJRowOriginMatchesContext(firstMetadata[@"context_uri"],s[@"contextURI"])&&
     (SGAutoDJContextIsCatalogue(kind)||(kind==SGAutoDJContextTrack&&[first[@"uri"]isEqual:s[@"contextURI"]]));
 BOOL manualReturnAutoplay=explicitCurrent&&[first[@"provider"]isEqual:@"autoplay"]&&
     OQManualReturnToRecommendation(queue,s[@"contextURI"],firstMetadata);
 BOOL manualCurrentEdge=explicitCurrent&&(manualQueueRow||manualReturnContext||manualReturnAutoplay);
 if(explicitCurrent&&(!manualCurrentEdge||![first[@"kind"]isEqual:@"track"]||
    !OQQueueHasUniqueOccurrence(queue,s[@"uri"],s[@"uid"])||
    !OQQueueHasUniqueOccurrence(queue,s[@"nextURI"],s[@"nextUID"]))) {
  answer[@"reason"]=@"manual-current-or-return-source-unverified";return answer;
 }
 // An ordered receipt binds CURRENT and the first recommendation to the
 // live occurrence independently of the station's origin string. On 9.2.4
 // Spotify can omit that string or use an opaque station identifier.
 NSString *origin=firstMetadata[@"context_uri"];
 NSString *seedURI=s[@"uri"];
 BOOL isTrackSeed=kind==SGAutoDJContextTrack && OQTrackURI(seedURI) &&
     [s[@"contextURI"]isEqual:seedURI];
 NSString *seedStation=isTrackSeed?[@"spotify:station:" stringByAppendingString:[seedURI substringFromIndex:8]]:nil;
 BOOL exactStation=[origin isEqual:seedStation];
 NSDictionary *following=rows.count>1&&[rows[1] isKindOfClass:NSDictionary.class]?rows[1]:nil;
 NSDictionary *followingMap=following[@"metadata"];
 BOOL sameRecommendationSegment=[following[@"provider"]isEqual:@"autoplay"] &&
     [following[@"kind"]isEqual:@"track"] && [following[@"initialSegment"]isEqual:@YES] &&
     [following[@"structurallyComplete"]isEqual:@YES] &&
     [followingMap[@"autoplay.is_autoplay"]isEqual:@"true"] &&
     ((!origin&&!followingMap[@"context_uri"]) ||
      ([origin hasPrefix:@"spotify:station:"] && ![origin hasPrefix:@"spotify:station:track:"] &&
       [followingMap[@"context_uri"]isEqual:origin]));
 BOOL portableSeed=[s[@"currentPairOnly"] isEqual:@YES] &&
     [queue[@"currentProvider"] isEqual:@"context"] && isTrackSeed &&
     (!queue[@"currentMetadata"][@"context_uri"] || manualContextTrack) &&
     OQQueueHasUniqueOccurrence(queue,seedURI,s[@"uid"]) &&
     OQQueueHasUniqueOccurrence(queue,s[@"nextURI"],s[@"nextUID"]) &&
     (exactStation || [origin isEqual:seedURI] || sameRecommendationSegment);
 BOOL seedAutoplayEdge=isTrackSeed &&
     ((manualContextTrack && exactStation) || portableSeed) &&
     [queue[@"currentStructurallyComplete"]isEqual:@YES] &&
     ![seedURI isEqual:s[@"nextURI"]] &&
     [first[@"provider"]isEqual:@"autoplay"] &&
     [firstMetadata[@"autoplay.is_autoplay"]isEqual:@"true"];

 // A one-song release and the last song of a longer catalogue share the
 // same boundary: Spotify supplies its first station track as the actual NEXT.
 BOOL catalogueAutoplayEdge=[queue[@"currentProvider"] isEqual:@"context"] && [first[@"provider"] isEqual:@"autoplay"] &&
     [firstMetadata[@"autoplay.is_autoplay"] isEqual:@"true"] && [first[@"kind"] isEqual:@"track"] &&
     ![s[@"uri"] isEqual:s[@"nextURI"]] && SGAutoDJCatalogueRecommendationMatches(s[@"contextURI"],s[@"uri"],
         queue[@"currentMetadata"][@"context_uri"],firstMetadata[@"context_uri"]);
 BOOL firstRecommendation=seedAutoplayEdge||catalogueAutoplayEdge;

 // Spotify can expose a user-added NEXT[0] immediately after the current
 // Autoplay item. Permit only that explicit boundary: the exact fresh queue
 // receipt is already bound to this current occurrence, and downstream checks
 // still require NEXT[0], exact URI/UID, complete rows, iteration match, and no
 // delimiter/transaction. Never infer a queue boundary from provider changes.
 BOOL manualAutoplayQueueEdge=autoplay&&manualQueueRow;
 BOOL manualPreview=readOnly &&
     ((manualContextTrack&&[first[@"provider"]isEqual:@"queue"])||manualCatalogueEdge||manualAutoplayQueueEdge);
#if SG_DRIVER
 manualPreview=manualPreview||([first[@"providerPolicy"]isEqual:@"manual-current-pair-experiment"]&&manualQueueEdge);
#endif
 BOOL manualQueueWrite=!readOnly&&(manualQueueEdge||manualAutoplayQueueEdge);
 if(!manualCurrentEdge&&!manualPreview&&!manualQueueWrite&&!firstRecommendation&&![first[@"provider"]isEqual:(autoplay?@"autoplay":@"context")]){
  answer[@"reason"]=autoplay?@"autoplay-segment-boundary-unverified":@"provider-unverified";return answer;
 }
 if(autoplay&&(![queue[@"currentStructurallyComplete"]isEqual:@YES]||
    ![first[@"structurallyComplete"]isEqual:@YES])){
  answer[@"reason"]=@"incomplete-native-row";return answer;
 }
 id rawIndex=first[@"rawIndex"];
 if(![rawIndex isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)rawIndex)==CFBooleanGetTypeID() ||
    !strchr("cCsSiIlLqQ",[rawIndex objCType][0]) || [rawIndex unsignedLongLongValue]!=0){
  answer[@"reason"]=@"first-native-row-index-unverified";return answer;
 }
 if(![first[(manualCurrentEdge||manualPreview||manualQueueWrite||firstRecommendation)?@"structurallyComplete":@"complete"]isEqual:@YES]){answer[@"reason"]=@"incomplete-native-row";return answer;}
 if(![first[@"uri"]isEqual:s[@"nextURI"]]||![first[@"uid"]isEqual:s[@"nextUID"]]){
  answer[@"reason"]=@"next-occurrence-not-adjacent";return answer;
 }
 NSDictionary *current=queue[@"currentMetadata"],*incoming=first[@"metadata"];
 if(![current isKindOfClass:NSDictionary.class]||![incoming isKindOfClass:NSDictionary.class]||
    current[@"vitrine.autodj.transaction"]||incoming[@"vitrine.autodj.transaction"]){
  answer[@"reason"]=@"queue-transaction-or-map-unsettled";return answer;
 }
 id currentIteration=current[@"iteration"],nextIteration=incoming[@"iteration"];
 if((currentIteration&&!OQText(currentIteration,32))||(nextIteration&&!OQText(nextIteration,32))||
    (currentIteration&&nextIteration&&![currentIteration isEqual:nextIteration])){
  answer[@"reason"]=@"queue-iteration-mismatch";return answer;
 }
 if (autoplay && [first[@"provider"] isEqual:@"autoplay"] && SGAutoDJContextIsCatalogue(kind)) {
  NSDictionary *route=SGAutoDJOrderedCatalogueRecommendationRoute(queue,s[@"contextURI"],first);
  if (!route) { answer[@"reason"]=@"autoplay-source-unverified";return answer; }
  [answer addEntriesFromDictionary:route];
 }
 if (manualReturnAutoplay && !OQReturnsToAutoplay(firstMetadata,s[@"contextURI"])) {
  answer[@"recommendationSeedTrack"]=OQCatalogueStationSeed(queue,s[@"contextURI"],firstMetadata[@"context_uri"]);
 }
 answer[@"allowed"]=@YES;
 answer[@"reason"]=autoplay?@"exact-autoplay-provider-adjacent-pair":@"exact-context-provider-adjacent-pair";
 answer[@"providerPolicy"]=autoplay?@"same-provider-autoplay-prefix-v1":@"context-prefix";
 answer[@"deviceAudioVerified"]=@NO;
 if(manualCurrentEdge){
  answer[@"manualCurrentVerified"]=@YES;
  if (manualReturnAutoplay && kind==SGAutoDJContextTrack && ![s[@"uri"] isEqual:s[@"nextURI"]] &&
      [s[@"currentPairOnly"] isEqual:@YES] && [s[@"manualPairOnly"] isEqual:@YES] &&
      OQReturnsToAutoplay(firstMetadata,s[@"contextURI"])) {
   answer[@"manualTrackStationReturn"]=@YES;
   answer[@"recommendationNextOrigin"]=firstMetadata[@"context_uri"];
  }
  answer[@"reason"]=@"explicit-queued-current-and-exact-next";
  answer[@"providerPolicy"]=manualReturnAutoplay?@"manual-current-to-autoplay-next-zero-v1":
      manualReturnContext?@"manual-current-to-context-next-zero-v1":@"manual-current-to-queue-next-zero-v1";
 }else if(catalogueAutoplayEdge){
  answer[@"reason"]=@"exact-catalogue-to-first-autoplay-recommendation";
  answer[@"providerPolicy"]=@"catalogue-autoplay-next-zero-v1";
 }else if(seedAutoplayEdge){
  answer[@"reason"]=@"exact-track-seed-to-first-autoplay-recommendation";
  answer[@"providerPolicy"]=@"track-seed-autoplay-next-zero-v1";
 }else if(manualAutoplayQueueEdge&&manualQueueWrite){
  answer[@"reason"]=@"exact-autoplay-to-manually-queued-next-track";
  answer[@"providerPolicy"]=@"exact-autoplay-manual-queue-next-zero-v1";
 }else if(manualCatalogueEdge&&manualQueueWrite){
  answer[@"reason"]=@"exact-catalogue-to-manually-queued-next-track";
  answer[@"providerPolicy"]=@"exact-catalogue-manual-queue-next-zero-v1";
 }else if(manualQueueWrite){
  answer[@"reason"]=@"exact-manually-queued-context-track-adjacent-pair";
  answer[@"providerPolicy"]=@"exact-manually-queued-context-track-v1";
 }else if(manualPreview){
  answer[@"reason"]=@"exact-manual-queue-adjacent-pair-read-only";
  answer[@"providerPolicy"]=@"manual-queue-preview";
 }
 answer[@"outgoingIdentity"]=@[s[@"uri"],s[@"uid"]];answer[@"incomingIdentity"]=@[s[@"nextURI"],s[@"nextUID"]];
 answer[@"outgoingIteration"]=currentIteration?:NSNull.null;
 answer[@"incomingIteration"]=nextIteration?:NSNull.null;
 return [answer copy];
}

NSDictionary *SGAutoDJOrderedCurrentPairAdmission(NSDictionary *queue, NSDictionary *snapshot, double now) {
 return OQCurrentPairAdmission(queue,snapshot,now,NO);
}

NSDictionary *SGAutoDJOrderedEntryPreviewAdmission(NSDictionary *queue, NSDictionary *snapshot, double now) {
 return OQCurrentPairAdmission(queue,snapshot,now,YES);
}

static BOOL OQUnsignedInteger(id value, uint64_t *out) {
 if (![value isKindOfClass:NSNumber.class] ||
     CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID() ||
     !strchr("cCsSiIlLqQ",[value objCType][0])) return NO;
 if ((strchr("csilq",[value objCType][0]) && [value longLongValue]<0)) return NO;
 if (out) *out=[value unsignedLongLongValue];
 return YES;
}

static BOOL OQFiniteTime(id value, double *out) {
 if (![value isKindOfClass:NSNumber.class] ||
     CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID() ||
     !isfinite([value doubleValue]) || [value doubleValue]<0) return NO;
 if (out) *out=[value doubleValue];
 return YES;
}

static BOOL OQModeIsSettled(id mode) {
 return [mode isEqual:@"auto"] || [mode isEqual:@"absent"];
}

static BOOL OQQueueHasUniqueOccurrence(NSDictionary *queue, NSString *uri, NSString *uid) {
 NSUInteger matches=0;
 NSDictionary *current=@{ @"uri":queue[@"currentURI"]?:@"", @"uid":queue[@"currentUID"]?:@"" };
 if ([current[@"uri"] isEqual:uri] && [current[@"uid"] isEqual:uid]) ++matches;
 for (NSString *key in @[@"nextTracks",@"previousTracks"]) {
  NSArray *rows=[queue[key] isKindOfClass:NSArray.class]?queue[key]:@[];
  for (NSDictionary *row in rows) {
   if (![row isKindOfClass:NSDictionary.class]) continue;
   if ([row[@"uri"] isEqual:uri] && [row[@"uid"] isEqual:uid]) ++matches;
  }
 }
 return matches==1;
}

static BOOL OQExplicitManualSource(NSDictionary *queue, NSString *contextURI) {
 if(![queue isKindOfClass:NSDictionary.class]||SGAutoDJContextKindForURI(contextURI)==SGAutoDJContextUnsupported)return NO;
 NSDictionary *current=queue[@"currentMetadata"];
 if(![current isKindOfClass:NSDictionary.class]||current[@"vitrine.autodj.transaction"])return NO;
 if([queue[@"currentProvider"]isEqual:@"context"])return [queue[@"currentComplete"]isEqual:@YES]&&
     SGAutoDJRowOriginMatchesContext(current[@"context_uri"],contextURI);
 if([queue[@"currentProvider"]isEqual:@"autoplay"])return [queue[@"currentComplete"]isEqual:@YES]&&
     OQManualReturnToRecommendation(queue,contextURI,current);
 return [queue[@"currentProvider"]isEqual:@"queue"]&&[queue[@"currentStructurallyComplete"]isEqual:@YES]&&
     [queue[@"currentCanonicalMode"]isEqual:@"auto"]&&OQExplicitlyQueued(current);
}

BOOL SGAutoDJOrderedManualStationReturn(NSDictionary *queue, NSString *contextURI, NSUInteger stationIndex) {
 if(stationIndex>1||!OQExplicitManualSource(queue,contextURI))return NO;
 NSArray *rows=queue[@"nextTracks"];
 if(![rows isKindOfClass:NSArray.class]||rows.count<=stationIndex)return NO;
 if(stationIndex==0&&![queue[@"currentProvider"]isEqual:@"queue"])return NO;
 for(NSUInteger i=0;i<=stationIndex;++i){
  NSDictionary *row=rows[i];if(![row isKindOfClass:NSDictionary.class])return NO;
  NSDictionary *map=row[@"metadata"];
  if(![row[@"rawIndex"]isEqual:@(i)]||![row[@"initialSegment"]isEqual:@YES]||![row[@"structurallyComplete"]isEqual:@YES]||
     ![row[@"kind"]isEqual:@"track"]||![map isKindOfClass:NSDictionary.class]||map[@"vitrine.autodj.transaction"]||
     !OQQueueHasUniqueOccurrence(queue,row[@"uri"],row[@"uid"]))return NO;
  if(i==stationIndex){
   if(![row[@"provider"]isEqual:@"autoplay"]||!OQManualReturnToRecommendation(queue,contextURI,map))return NO;
  }else if(![row[@"provider"]isEqual:@"queue"]||!OQExplicitlyQueued(map))return NO;
 }
 return YES;
}

BOOL SGAutoDJOrderedHasTwoExplicitManualRows(NSDictionary *queue, NSString *contextURI) {
 if(!OQExplicitManualSource(queue,contextURI))return NO;
 NSArray *rows=queue[@"nextTracks"];
 if(![rows isKindOfClass:NSArray.class]||rows.count<2)return NO;
 for(NSUInteger i=0;i<2;++i){
  NSDictionary *row=rows[i];
  if(![row isKindOfClass:NSDictionary.class]||![row[@"rawIndex"]isEqual:@(i)]||
     ![row[@"initialSegment"]isEqual:@YES]||![row[@"kind"]isEqual:@"track"]||![row[@"provider"]isEqual:@"queue"]||
     ![row[@"structurallyComplete"]isEqual:@YES]||!OQExplicitlyQueued(row[@"metadata"])||
     row[@"metadata"][@"vitrine.autodj.transaction"]||row[@"metadata"][@"iteration"]||
     !OQQueueHasUniqueOccurrence(queue,row[@"uri"],row[@"uid"]))return NO;
 }
 return YES;
}

NSString *SGAutoDJOrderedManualCatalogueReturnIteration(NSDictionary *queue,
    NSString *contextURI, NSUInteger catalogueIndex) {
 SGAutoDJContextKind kind=SGAutoDJContextKindForURI(contextURI);
 if(!SGAutoDJContextIsCatalogue(kind)||catalogueIndex>1||
    ![queue[@"nextProjectionComplete"]isEqual:@YES])return nil;
 NSArray *rows=[queue[@"nextTracks"]isKindOfClass:NSArray.class]?queue[@"nextTracks"]:nil;
 if(rows.count<=catalogueIndex||![queue[@"rawNextTrackCount"]isEqual:@(rows.count)])return nil;
 NSDictionary *catalogue=[rows[catalogueIndex]isKindOfClass:NSDictionary.class]?rows[catalogueIndex]:nil;
 NSDictionary *catalogueMap=[catalogue[@"metadata"]isKindOfClass:NSDictionary.class]?catalogue[@"metadata"]:nil;
 NSString *iteration=catalogueMap[@"iteration"];
 if(![catalogue[@"provider"]isEqual:@"context"]||![catalogue[@"complete"]isEqual:@YES]||
    ![catalogue[@"initialSegment"]isEqual:@YES]||![catalogue[@"rawIndex"]isEqual:@(catalogueIndex)]||
    !OQTrackURI(catalogue[@"uri"])||!OQText(catalogue[@"uid"],1024)||
    !SGAutoDJRowOriginMatchesContext(catalogueMap[@"context_uri"],contextURI)||!OQText(iteration,32)||
    catalogueMap[@"vitrine.autodj.transaction"]||!OQModeIsSettled(catalogue[@"canonicalMode"]))return nil;
 // Catalogue repeats can reuse the native track UID after a delimiter.
 // The active prefix must still have exactly one occurrence in its iteration.
 for(NSString *side in @[@"nextTracks",@"previousTracks"]){
  NSArray *entries=[queue[side]isKindOfClass:NSArray.class]?queue[side]:nil;
  if(!entries)return nil;
  for(NSUInteger i=0;i<entries.count;i++){
   NSDictionary *row=[entries[i]isKindOfClass:NSDictionary.class]?entries[i]:nil;
   if(!row)return nil;
   if([side isEqual:@"nextTracks"]&&i==catalogueIndex)continue;
   if(![row[@"uid"]isEqual:catalogue[@"uid"]])continue;
   NSDictionary *map=[row[@"metadata"]isKindOfClass:NSDictionary.class]?row[@"metadata"]:nil;
   if(![row[@"uri"]isEqual:catalogue[@"uri"]]||![row[@"provider"]isEqual:@"context"]||
      !SGAutoDJRowOriginMatchesContext(map[@"context_uri"],contextURI)||!OQText(map[@"iteration"],32)||
      [map[@"iteration"]isEqual:iteration]||
      ([side isEqual:@"nextTracks"]&&(![row[@"initialSegment"]isEqual:@NO]||
        ![map[@"hidden"]isEqual:@"true"]||![row[@"projectionSegment"]unsignedIntegerValue])))return nil;
  }
 }

 NSDictionary *current=[queue[@"currentMetadata"]isKindOfClass:NSDictionary.class]?queue[@"currentMetadata"]:nil;
 NSDictionary *manual=current;
 if(catalogueIndex==1){
  NSDictionary *first=[rows[0]isKindOfClass:NSDictionary.class]?rows[0]:nil;
  BOOL source=[queue[@"currentProvider"]isEqual:@"context"]&&[queue[@"currentComplete"]isEqual:@YES]&&
      SGAutoDJRowOriginMatchesContext(current[@"context_uri"],contextURI)&&[current[@"iteration"]isEqual:iteration];
  BOOL inserted=[queue[@"currentProvider"]isEqual:@"queue"]&&[queue[@"currentStructurallyComplete"]isEqual:@YES]&&
      [queue[@"currentCanonicalMode"]isEqual:@"auto"]&&OQExplicitlyQueued(current)&&!current[@"iteration"];
  if((!source&&!inserted)||current[@"vitrine.autodj.transaction"]||![first[@"provider"]isEqual:@"queue"]||
     ![first[@"structurallyComplete"]isEqual:@YES]||![first[@"initialSegment"]isEqual:@YES]||
     ![first[@"rawIndex"]isEqual:@0]||![first[@"canonicalMode"]isEqual:@"absent"]||
     !OQTrackURI(first[@"uri"])||!OQText(first[@"uid"],1024)||
     !OQQueueHasUniqueOccurrence(queue,first[@"uri"],first[@"uid"]))return nil;
  manual=[first[@"metadata"]isKindOfClass:NSDictionary.class]?first[@"metadata"]:nil;
 }else if(![queue[@"currentProvider"]isEqual:@"queue"]||![queue[@"currentStructurallyComplete"]isEqual:@YES]||
           ![queue[@"currentCanonicalMode"]isEqual:@"auto"])return nil;
 if(!OQExplicitlyQueued(manual)||manual[@"iteration"]||manual[@"vitrine.autodj.transaction"])return nil;
 return iteration;
}

NSString *SGAutoDJOrderedManualSeedReturnIteration(NSDictionary *queue, NSString *contextURI,
    NSUInteger seedIndex) {
 if(!OQTrackURI(contextURI)||seedIndex>1||![queue[@"nextProjectionComplete"]isEqual:@YES]||
    ![queue[@"currentProvider"]isEqual:@"queue"]||![queue[@"currentStructurallyComplete"]isEqual:@YES]||
    ![queue[@"currentCanonicalMode"]isEqual:@"auto"])return nil;
 NSDictionary *current=queue[@"currentMetadata"];
 if(![current[@"manually_queued"]isEqual:@"true"]||![current[@"is_queued"]isEqual:@"true"]||
    current[@"iteration"]||current[@"vitrine.autodj.transaction"])return nil;
 NSArray *next=queue[@"nextTracks"],*previous=queue[@"previousTracks"];
 if(![next isKindOfClass:NSArray.class]||![previous isKindOfClass:NSArray.class]||
    next.count<=seedIndex+1||![queue[@"rawNextTrackCount"]isEqual:@(next.count)]||
    ![queue[@"initialSegmentCount"]isEqual:@(seedIndex+1)])return nil;
 if(seedIndex==1){
  NSDictionary *manual=next[0],*map=manual[@"metadata"];
  if(![manual[@"provider"]isEqual:@"queue"]||![manual[@"structurallyComplete"]isEqual:@YES]||
     ![manual[@"initialSegment"]isEqual:@YES]||![manual[@"rawIndex"]isEqual:@0]||
     ![manual[@"canonicalMode"]isEqual:@"absent"]||![map[@"manually_queued"]isEqual:@"true"]||
     ![map[@"is_queued"]isEqual:@"true"]||map[@"iteration"]||map[@"vitrine.autodj.transaction"])return nil;
 }
 NSDictionary *seed=next[seedIndex],*map=seed[@"metadata"],*delimiter=next[seedIndex+1];
 NSString *uid=seed[@"uid"],*iteration=map[@"iteration"];
 if(![seed[@"provider"]isEqual:@"context"]||![seed[@"structurallyComplete"]isEqual:@YES]||
    ![seed[@"initialSegment"]isEqual:@YES]||![seed[@"rawIndex"]isEqual:@(seedIndex)]||
    ![seed[@"uri"]isEqual:contextURI]||![map[@"context_uri"]isEqual:contextURI]||
    !OQText(uid,1024)||![iteration isEqual:@"1"]||![seed[@"canonicalMode"]isEqual:@"auto"]||
    map[@"vitrine.autodj.transaction"]||![delimiter[@"kind"]isEqual:@"delimiter"]||
    ![delimiter[@"provider"]isEqual:@"context"])return nil;
 NSUInteger originalCount=0;
 for(NSDictionary *row in previous){
  if(![row[@"uid"]isEqual:uid])continue;
  if(![row[@"provider"]isEqual:@"context"]||![row[@"structurallyComplete"]isEqual:@YES]||
     ![row[@"uri"]isEqual:contextURI]||![row[@"metadata"][@"context_uri"]isEqual:contextURI]||
     ![row[@"metadata"][@"iteration"]isEqual:@"0"])return nil;
  ++originalCount;
 }
 return originalCount==1?iteration:nil;
}

// This admission is deliberately separate from ordinary current-pair
// admission. A queue-provided CURRENT row is usable only when the caller binds
// it to a previously accepted A->B NEXT occurrence and supplies an observed
// natural B promotion into a new playback ID. Long-track age is not itself a
// failure: the old witness must have been fresh when the prior pair was
// admitted, and the promotion record must causally precede this fresh B->C
// witness. Runtime callers must source that record from their held native
// transition evidence, never reconstruct it from an old row alone.
NSDictionary *SGAutoDJOrderedPromotedManualPairAdmission(NSDictionary *queue,
    NSDictionary *snapshot, double now, NSDictionary *provenance) {
 NSMutableDictionary *answer=[@{ @"allowed":@NO,
     @"reason":@"manual-current-promotion-provenance-missing",
     @"rendererVerified":@NO,
     @"recommendationProviderContractVerified":@NO } mutableCopy];
 if (![queue isKindOfClass:NSDictionary.class] ||
     ![snapshot isKindOfClass:NSDictionary.class] ||
     ![provenance isKindOfClass:NSDictionary.class] ||
     !isfinite(now) || now<0) return answer;

 NSDictionary *priorQueue=provenance[@"priorQueueWitness"];
 NSDictionary *priorSnapshot=provenance[@"priorSnapshot"];
 NSDictionary *priorPairAdmission=provenance[@"priorPairAdmission"];
 NSDictionary *promotion=provenance[@"naturalPromotion"];
 double admittedAt=0, promotionAt=0, priorReceivedAt=0, receivedAt=0;
 NSArray *priorBinding=OQBinding(priorSnapshot), *currentBinding=OQBinding(snapshot);
 uint64_t priorGeneration=0,currentGeneration=0;
 if (![priorQueue isKindOfClass:NSDictionary.class] ||
     ![priorPairAdmission isKindOfClass:NSDictionary.class] ||
     ![promotion isKindOfClass:NSDictionary.class] ||
     !priorBinding || !currentBinding ||
     !OQFiniteTime(provenance[@"priorAdmissionAt"],&admittedAt) ||
     !OQFiniteTime(promotion[@"observedAt"],&promotionAt) ||
     !OQFiniteTime(priorQueue[@"receivedAt"],&priorReceivedAt) ||
     !OQFiniteTime(queue[@"receivedAt"],&receivedAt) ||
     !OQUnsignedInteger(priorQueue[@"acceptedGeneration"],&priorGeneration) || !priorGeneration ||
     !OQUnsignedInteger(queue[@"acceptedGeneration"],&currentGeneration) || !currentGeneration ||
     ![priorQueue[@"boundIdentity"] isEqual:priorBinding] ||
     ![queue[@"boundIdentity"] isEqual:currentBinding] ||
     admittedAt<priorReceivedAt || admittedAt-priorReceivedAt>1.0 ||
     promotionAt<admittedAt || promotionAt>receivedAt ||
     receivedAt>now || now-receivedAt>1.0 ||
     currentGeneration<=priorGeneration) {
  answer[@"reason"]=@"manual-current-promotion-witness-causality-invalid";
  return answer;
 }

 NSString *priorPolicy=priorPairAdmission[@"providerPolicy"];
 BOOL priorAdmissionMatches=[priorPairAdmission[@"allowed"] isEqual:@YES] &&
     [priorPairAdmission[@"outgoingIdentity"] isEqual:@[priorSnapshot[@"uri"]?:@"",priorSnapshot[@"uid"]?:@""]] &&
     [priorPairAdmission[@"incomingIdentity"] isEqual:@[priorSnapshot[@"nextURI"]?:@"",priorSnapshot[@"nextUID"]?:@""]] &&
     [priorPairAdmission[@"acceptedGeneration"] isEqual:priorQueue[@"acceptedGeneration"]] &&
     [priorPairAdmission[@"queueRevision"] isEqual:priorQueue[@"queueRevision"]] &&
     [priorPairAdmission[@"boundIdentity"] isEqual:priorBinding] &&
     [priorPairAdmission[@"queueReceivedAt"] isEqual:priorQueue[@"receivedAt"]];
 NSArray *priorRowsForIteration=[priorQueue[@"nextTracks"] isKindOfClass:NSArray.class]?priorQueue[@"nextTracks"]:nil;
 NSDictionary *priorFirstForIteration=priorRowsForIteration.count&&[priorRowsForIteration[0] isKindOfClass:NSDictionary.class]?priorRowsForIteration[0]:nil;
 NSDictionary *priorCurrentMap=[priorQueue[@"currentMetadata"] isKindOfClass:NSDictionary.class]?priorQueue[@"currentMetadata"]:nil;
 NSDictionary *priorNextMap=[priorFirstForIteration[@"metadata"] isKindOfClass:NSDictionary.class]?priorFirstForIteration[@"metadata"]:nil;
 id priorOutgoingIteration=priorCurrentMap[@"iteration"], priorIncomingIteration=priorNextMap[@"iteration"];
 priorAdmissionMatches=priorAdmissionMatches && priorCurrentMap && priorNextMap &&
     (!priorOutgoingIteration || OQText(priorOutgoingIteration,32)) &&
     (!priorIncomingIteration || OQText(priorIncomingIteration,32)) &&
     (!priorOutgoingIteration || !priorIncomingIteration || [priorOutgoingIteration isEqual:priorIncomingIteration]) &&
     [priorPairAdmission[@"outgoingIteration"] isEqual:(priorOutgoingIteration?:NSNull.null)] &&
     [priorPairAdmission[@"incomingIteration"] isEqual:(priorIncomingIteration?:NSNull.null)];
 if ([priorPolicy isEqual:@"manual-queue-preview"]) {
  NSDictionary *checked=SGAutoDJOrderedEntryPreviewAdmission(priorQueue,priorSnapshot,admittedAt);
  priorAdmissionMatches=priorAdmissionMatches && [checked[@"allowed"] isEqual:@YES] &&
      [checked[@"providerPolicy"] isEqual:priorPolicy];
 } else if ([priorPolicy isEqual:@"manual-next-to-current-promotion-v1"]) {
  NSArray *priorRows=priorRowsForIteration;
  NSDictionary *priorFirst=priorFirstForIteration;
  NSDictionary *priorCurrentMetadata=priorCurrentMap;
  NSDictionary *priorNextMetadata=priorNextMap;
  uint64_t priorRowCount=0,priorRawCount=0;
  priorAdmissionMatches=priorAdmissionMatches &&
      [priorQueue[@"nextProjectionComplete"] isEqual:@YES] && priorRows && priorFirst &&
      OQUnsignedInteger(priorQueue[@"nextTrackCount"],&priorRowCount) && priorRowCount==priorRows.count &&
      OQUnsignedInteger(priorQueue[@"rawNextTrackCount"],&priorRawCount) && priorRawCount==priorRowCount &&
      [priorQueue[@"currentURI"] isEqual:priorSnapshot[@"uri"]] &&
      [priorQueue[@"currentUID"] isEqual:priorSnapshot[@"uid"]] &&
      [priorQueue[@"currentProvider"] isEqual:@"queue"] &&
      [priorQueue[@"currentStructurallyComplete"] isEqual:@YES] &&
      OQModeIsSettled(priorQueue[@"currentCanonicalMode"]);
  priorAdmissionMatches=priorAdmissionMatches &&
      [priorFirst[@"uri"] isEqual:priorSnapshot[@"nextURI"]] &&
      [priorFirst[@"uid"] isEqual:priorSnapshot[@"nextUID"]] &&
      [priorFirst[@"provider"] isEqual:@"queue"] &&
      [priorFirst[@"rawIndex"] isEqual:@0] &&
      [priorFirst[@"initialSegment"] isEqual:@YES] &&
      [priorFirst[@"kind"] isEqual:@"track"] &&
      [priorFirst[@"structurallyComplete"] isEqual:@YES] &&
      OQModeIsSettled(priorFirst[@"canonicalMode"]);
  priorAdmissionMatches=priorAdmissionMatches && priorCurrentMetadata && priorNextMetadata &&
      !priorCurrentMetadata[@"vitrine.autodj.transaction"] && !priorNextMetadata[@"vitrine.autodj.transaction"] &&
      OQQueueHasUniqueOccurrence(priorQueue,priorSnapshot[@"uri"],priorSnapshot[@"uid"]) &&
      OQQueueHasUniqueOccurrence(priorQueue,priorSnapshot[@"nextURI"],priorSnapshot[@"nextUID"]);
 } else priorAdmissionMatches=NO;
 if (!priorAdmissionMatches) {
  answer[@"reason"]=@"manual-current-prior-pair-not-admitted";
  return answer;
 }

 NSString *priorSession=priorSnapshot[@"sessionID"], *session=snapshot[@"sessionID"];
 NSString *priorContext=priorSnapshot[@"contextURI"], *context=snapshot[@"contextURI"];
 NSString *priorPlayback=priorSnapshot[@"playbackID"], *playback=snapshot[@"playbackID"];
 NSString *priorURI=priorSnapshot[@"uri"], *priorUID=priorSnapshot[@"uid"];
 NSString *promotedURI=priorSnapshot[@"nextURI"], *promotedUID=priorSnapshot[@"nextUID"];
 id priorControl=priorSnapshot[@"controlRevision"];
 id control=snapshot[@"controlRevision"];
 if (![priorSession isEqual:session] || ![priorContext isEqual:context] ||
     ![priorPlayback isKindOfClass:NSString.class] || ![playback isKindOfClass:NSString.class] ||
     [priorPlayback isEqual:playback] || ![priorControl isEqual:control] ||
     ![promotion[@"kind"] isEqual:@"natural-next-to-current-v1"] ||
     ![promotion[@"fromPlaybackID"] isEqual:priorPlayback] ||
     ![promotion[@"toPlaybackID"] isEqual:playback] ||
     ![promotion[@"sessionID"] isEqual:session] ||
     ![promotion[@"contextURI"] isEqual:context] ||
     ![promotion[@"controlRevision"] isEqual:control] ||
     ![promotion[@"outgoingURI"] isEqual:priorURI] ||
     ![promotion[@"outgoingUID"] isEqual:priorUID] ||
     ![promotion[@"promotedURI"] isEqual:promotedURI] ||
     ![promotion[@"promotedUID"] isEqual:promotedUID] ||
     ![snapshot[@"uri"] isEqual:promotedURI] ||
     ![snapshot[@"uid"] isEqual:promotedUID]) {
  answer[@"reason"]=@"manual-current-promotion-identity-mismatch";
  return answer;
 }

 NSArray *rows=[queue[@"nextTracks"] isKindOfClass:NSArray.class]?queue[@"nextTracks"]:nil;
 NSDictionary *first=rows.count&&[rows[0] isKindOfClass:NSDictionary.class]?rows[0]:nil;
 NSDictionary *currentMetadata=[queue[@"currentMetadata"] isKindOfClass:NSDictionary.class]?queue[@"currentMetadata"]:nil;
 NSDictionary *nextMetadata=[first[@"metadata"] isKindOfClass:NSDictionary.class]?first[@"metadata"]:nil;
 NSString *seedReturnIteration=SGAutoDJOrderedManualSeedReturnIteration(queue,snapshot[@"contextURI"],0);
 NSString *catalogueReturnIteration=SGAutoDJOrderedManualCatalogueReturnIteration(queue,context,0);
 BOOL stationReturn=SGAutoDJOrderedManualStationReturn(priorQueue,context,1)&&
     SGAutoDJOrderedManualStationReturn(queue,context,0)&&
     priorRowsForIteration.count>1&&[priorRowsForIteration[1][@"uri"]isEqual:first[@"uri"]]&&
     [priorRowsForIteration[1][@"uid"]isEqual:first[@"uid"]];
 if(catalogueReturnIteration){
  NSDictionary *priorCatalogue=priorRowsForIteration.count>1?priorRowsForIteration[1]:nil;
  if(![catalogueReturnIteration isEqual:SGAutoDJOrderedManualCatalogueReturnIteration(priorQueue,context,1)]||
     ![priorCatalogue[@"uri"]isEqual:first[@"uri"]]||![priorCatalogue[@"uid"]isEqual:first[@"uid"]])
   catalogueReturnIteration=nil;
 }
 uint64_t rawIndex=UINT64_MAX;
 uint64_t rowCount=0, rawRowCount=0;
 if (![queue[@"nextProjectionComplete"] isEqual:@YES] || !first ||
     !OQUnsignedInteger(queue[@"nextTrackCount"],&rowCount) || rowCount!=rows.count ||
     !OQUnsignedInteger(queue[@"rawNextTrackCount"],&rawRowCount) || rawRowCount!=rowCount ||
     !OQUnsignedInteger(first[@"rawIndex"],&rawIndex) || rawIndex!=0 ||
     !OQTrackURI(snapshot[@"nextURI"]) || !OQText(snapshot[@"nextUID"],1024) ||
     ![queue[@"currentURI"] isEqual:snapshot[@"uri"]] ||
     ![queue[@"currentUID"] isEqual:snapshot[@"uid"]] ||
     ![queue[@"currentProvider"] isEqual:@"queue"] ||
     ![queue[@"currentStructurallyComplete"] isEqual:@YES] ||
     ![first[@"initialSegment"] isEqual:@YES] ||
     ![first[@"kind"] isEqual:@"track"] ||
     (![first[@"provider"] isEqual:@"queue"] && !seedReturnIteration && !catalogueReturnIteration && !stationReturn) ||
     ![first[@"structurallyComplete"] isEqual:@YES] ||
     !OQTrackURI(first[@"uri"]) || !OQText(first[@"uid"],1024) ||
     ![first[@"uri"] isEqual:snapshot[@"nextURI"]] ||
     ![first[@"uid"] isEqual:snapshot[@"nextUID"]] ||
     ([first[@"uri"] isEqual:snapshot[@"uri"]] && [first[@"uid"] isEqual:snapshot[@"uid"]]) ||
     ![currentMetadata isKindOfClass:NSDictionary.class] ||
     ![nextMetadata isKindOfClass:NSDictionary.class] ||
     currentMetadata[@"vitrine.autodj.transaction"] || nextMetadata[@"vitrine.autodj.transaction"] ||
     !OQModeIsSettled(queue[@"currentCanonicalMode"]) ||
     !OQModeIsSettled(first[@"canonicalMode"])) {
  answer[@"reason"]=@"manual-current-or-next-row-unverified";
  return answer;
 }
 if (!OQQueueHasUniqueOccurrence(queue,snapshot[@"uri"],snapshot[@"uid"]) ||
     (!seedReturnIteration && !catalogueReturnIteration && !OQQueueHasUniqueOccurrence(queue,first[@"uri"],first[@"uid"]))) {
  answer[@"reason"]=@"manual-current-or-next-occurrence-ambiguous";
  return answer;
 }
 id currentIteration=currentMetadata[@"iteration"], nextIteration=nextMetadata[@"iteration"];
 if ((currentIteration&&!OQText(currentIteration,32)) ||
     (nextIteration&&!OQText(nextIteration,32)) ||
     (currentIteration&&nextIteration&&![currentIteration isEqual:nextIteration])) {
  answer[@"reason"]=@"manual-current-next-iteration-mismatch";
  return answer;
 }

 answer[@"allowed"]=@YES;
 answer[@"reason"]=@"exact-promoted-manual-current-adjacent-pair";
 answer[@"providerPolicy"]=@"manual-next-to-current-promotion-v1";
 answer[@"acceptedGeneration"]=queue[@"acceptedGeneration"];
 answer[@"queueRevision"]=queue[@"queueRevision"]?:NSNull.null;
 answer[@"boundIdentity"]=currentBinding;
 answer[@"queueReceivedAt"]=queue[@"receivedAt"];
 answer[@"outgoingIdentity"]=@[snapshot[@"uri"],snapshot[@"uid"]];
 answer[@"incomingIdentity"]=@[first[@"uri"],first[@"uid"]];
 answer[@"outgoingIteration"]=currentIteration?:NSNull.null;
 answer[@"incomingIteration"]=nextIteration?:NSNull.null;
 if(stationReturn)answer[@"manualStationReturn"]=@YES;
 if(seedReturnIteration)answer[@"manualSeedReturnIteration"]=seedReturnIteration;
 if(catalogueReturnIteration)answer[@"manualCatalogueReturnIteration"]=catalogueReturnIteration;
 answer[@"deviceAudioVerified"]=@NO;
 return [answer copy];
}


#if SG_DRIVER
static NSDictionary *OQUnavailable(NSString *reason) {
 return @{ @"available":@NO, @"reason":reason?:@"queue-evidence-unavailable", @"rendererVerified":@NO };
}
static BOOL OQFiniteNumber(id value) {
 return [value isKindOfClass:NSNumber.class]&&CFGetTypeID((__bridge CFTypeRef)value)!=CFBooleanGetTypeID()&&isfinite([value doubleValue]);
}
static BOOL OQIteration(NSDictionary *metadata,NSString **value) {
 if(![metadata isKindOfClass:NSDictionary.class])return NO;
 id raw=metadata[@"iteration"];
 if(!raw){if(value)*value=nil;return YES;}
 if(!OQText(raw,32))return NO;
 if(value)*value=raw;return YES;
}
static BOOL OQExactRow(NSDictionary *row,NSString *uri,NSString *uid) {
 return [row isKindOfClass:NSDictionary.class]&&[row[@"uri"] isEqual:uri]&&[row[@"uid"] isEqual:uid];
}
static NSDictionary *OQRecipeForOutgoing(NSDictionary *row,NSString *role,id rawIndex) {
 if(![row isKindOfClass:NSDictionary.class]||![row[@"complete"] isEqual:@YES]||
    [row[@"initialSegment"] isEqual:@NO]||![row[@"kind"] isEqual:@"track"])
  return OQUnavailable(@"outgoing-occurrence-incomplete-or-delimited");
 NSDictionary *metadata=[row[@"metadata"] isKindOfClass:NSDictionary.class]?row[@"metadata"]:nil;
 if(!metadata)return OQUnavailable(@"outgoing-metadata-unavailable");
 if(metadata[@"hidden"]&&![metadata[@"hidden"] isEqual:@"false"])
  return OQUnavailable(@"outgoing-occurrence-hidden");
 if(metadata[@"vitrine.autodj.transaction"])
  return OQUnavailable(@"outgoing-recipe-transaction-pending");
 id recipe64=metadata[@"automix.auto_transition_recipe"];
 if(![recipe64 isKindOfClass:NSString.class]||![recipe64 length]||[recipe64 length]>131072)
  return OQUnavailable(@"outgoing-recipe-not-published-on-this-occurrence");
 NSData *bytes=[[NSData alloc]initWithBase64EncodedString:recipe64 options:0];
 if(!bytes||!bytes.length||bytes.length>65536||![[bytes base64EncodedStringWithOptions:0] isEqual:recipe64])
  return OQUnavailable(@"outgoing-recipe-base64-invalid");
 unsigned char digest[CC_SHA256_DIGEST_LENGTH];CC_SHA256(bytes.bytes,(CC_LONG)bytes.length,digest);
 NSMutableString *sha=[NSMutableString stringWithCapacity:64];
 for(NSUInteger i=0;i<CC_SHA256_DIGEST_LENGTH;++i)[sha appendFormat:@"%02x",digest[i]];
 return @{ @"available":@YES,@"reason":@"exact-outgoing-row-recipe-present",@"rendererVerified":@NO,
  @"outgoingRole":role,@"outgoingRawIndex":rawIndex?:NSNull.null,@"outgoingIdentity":@[row[@"uri"],row[@"uid"]],
  @"outgoingMetadata":[metadata copy],@"recipeBase64":recipe64,@"recipeSHA256":sha,@"recipeByteCount":@(bytes.length) };
}
NSDictionary *SGAutoDJOrderedPairRecipeEvidence(NSDictionary *queue,NSDictionary *binding,double now) {
 if(!isfinite(now)||now<0||![queue isKindOfClass:NSDictionary.class]||![binding isKindOfClass:NSDictionary.class])
  return OQUnavailable(@"invalid-now-queue-or-binding");
 NSArray *keys=@[@"sessionID",@"contextURI",@"playbackID",@"outgoingURI",@"outgoingUID",@"incomingURI",@"incomingUID"];
 for(NSString *key in keys)if(!OQText(binding[key],1024))return OQUnavailable(@"incomplete-occurrence-binding");
 id control=binding[@"controlRevision"];
 char controlType=[control isKindOfClass:NSNumber.class]?[control objCType][0]:0;
 if(![control isKindOfClass:NSNumber.class]||CFGetTypeID((__bridge CFTypeRef)control)==CFBooleanGetTypeID()||
    !strchr("cCsSiIlLqQ",controlType)||[control unsignedLongLongValue]==0||
    (strchr("csilq",controlType)&&[control longLongValue]<0))
  return OQUnavailable(@"invalid-occurrence-control-revision");
 if(!OQTrackURI(binding[@"outgoingURI"])||!OQTrackURI(binding[@"incomingURI"])||
    [binding[@"outgoingUID"] isEqual:binding[@"incomingUID"]])return OQUnavailable(@"invalid-pair-occurrence");
 NSArray *bound=queue[@"boundIdentity"];
 NSArray *expected=@[binding[@"sessionID"],binding[@"contextURI"],binding[@"playbackID"],
     queue[@"currentURI"]?:@"",queue[@"currentUID"]?:@"",control];
 if(![bound isKindOfClass:NSArray.class]||![bound isEqual:expected])return OQUnavailable(@"queue-binding-mismatch");
 id generation=queue[@"acceptedGeneration"],received=queue[@"receivedAt"];
 char generationType=[generation isKindOfClass:NSNumber.class]?[generation objCType][0]:0;
 if(!OQFiniteNumber(generation)||!strchr("cCsSiIlLqQ",generationType)||
    [generation doubleValue]<=0||!OQFiniteNumber(received)||[received doubleValue]<0||
    [received doubleValue]>now||now-[received doubleValue]>1.0)
  return OQUnavailable(@"queue-receipt-stale-or-unaccepted");
 NSString *revision=queue[@"queueRevision"];
 if(![revision isKindOfClass:NSString.class]||!revision.length||revision.length>20)
  return OQUnavailable(@"queue-revision-unavailable");
 for(NSUInteger i=0;i<revision.length;++i){unichar c=[revision characterAtIndex:i];if(c<'0'||c>'9')return OQUnavailable(@"queue-revision-invalid");}
 if(![queue[@"currentComplete"] isEqual:@YES]||!OQTrackURI(queue[@"currentURI"])||!OQText(queue[@"currentUID"],1024))
  return OQUnavailable(@"queue-current-occurrence-incomplete");
 NSArray *rows=[queue[@"nextTracks"] isKindOfClass:NSArray.class]?queue[@"nextTracks"]:nil;
 if(!rows.count)return OQUnavailable(@"next-occurrence-unavailable");
 NSDictionary *r0=[rows[0] isKindOfClass:NSDictionary.class]?rows[0]:nil;
 NSDictionary *r1=rows.count>1&&[rows[1] isKindOfClass:NSDictionary.class]?rows[1]:nil;
 if(!r0||![r0[@"initialSegment"] isEqual:@YES]||![r0[@"complete"] isEqual:@YES]||
    ![r0[@"kind"] isEqual:@"track"]||!OQFiniteNumber(r0[@"rawIndex"])||
    [r0[@"rawIndex"] unsignedIntegerValue]!=0)
  return OQUnavailable(@"adjacent-next-occurrences-incomplete-or-delimited");
 NSDictionary *current=@{@"uri":queue[@"currentURI"],@"uid":queue[@"currentUID"],
     @"metadata":queue[@"currentMetadata"]?:@{},@"complete":queue[@"currentComplete"],@"kind":@"track",@"initialSegment":@YES};
 NSDictionary *out=nil,*in=nil;NSString *role=nil;id rawIndex=nil;NSUInteger inRawIndex=0;
 if(OQExactRow(current,binding[@"outgoingURI"],binding[@"outgoingUID"])&&
    OQExactRow(r0,binding[@"incomingURI"],binding[@"incomingUID"])) {out=current;in=r0;role=@"current";rawIndex=NSNull.null;inRawIndex=[r0[@"rawIndex"]unsignedIntegerValue];}
 else if(r1&&[r1[@"initialSegment"] isEqual:@YES]&&[r1[@"complete"] isEqual:@YES]&&[r1[@"kind"] isEqual:@"track"]&&
         OQFiniteNumber(r1[@"rawIndex"])&&[r1[@"rawIndex"] unsignedIntegerValue]==1&&
         OQExactRow(r0,binding[@"outgoingURI"],binding[@"outgoingUID"])&&
         OQExactRow(r1,binding[@"incomingURI"],binding[@"incomingUID"])) {out=r0;in=r1;role=@"next";rawIndex=r0[@"rawIndex"];inRawIndex=[r1[@"rawIndex"]unsignedIntegerValue];}
 else return OQUnavailable(@"exact-adjacent-pair-not-published-in-authorized-rows");
 NSDictionary *currentMetadata=[current[@"metadata"] isKindOfClass:NSDictionary.class]?current[@"metadata"]:nil;
 NSDictionary *outMetadata=[out[@"metadata"] isKindOfClass:NSDictionary.class]?out[@"metadata"]:nil;
 NSDictionary *inMetadata=[in[@"metadata"] isKindOfClass:NSDictionary.class]?in[@"metadata"]:nil;
 NSString *currentIteration=nil,*outIteration=nil,*inIteration=nil;
 if(!OQIteration(currentMetadata,&currentIteration)||!OQIteration(outMetadata,&outIteration)||!OQIteration(inMetadata,&inIteration))
  return OQUnavailable(@"pair-iteration-metadata-invalid");
 NSString *iteration=currentIteration?:outIteration?:inIteration;
 for(NSString *candidate in @[currentIteration?:@"",outIteration?:@"",inIteration?:@""])
  if(candidate.length&&iteration.length&&![candidate isEqual:iteration])return OQUnavailable(@"pair-iteration-metadata-mismatch");
 if(out[@"metadata"][@"vitrine.autodj.transaction"]||in[@"metadata"][@"vitrine.autodj.transaction"])
  return OQUnavailable(@"pair-transaction-pending");
 NSDictionary *recipe=OQRecipeForOutgoing(out,role,rawIndex);
 if(![recipe[@"available"] isEqual:@YES])return recipe;
 id expectedHash=binding[@"recipeSHA256"];
 if(expectedHash&&(![expectedHash isKindOfClass:NSString.class]||![expectedHash isEqual:recipe[@"recipeSHA256"]]))
  return OQUnavailable(@"published-recipe-hash-does-not-match-selected-plan");
 NSMutableDictionary *result=[recipe mutableCopy];
 result[@"incomingRole"]=@"next";result[@"incomingRawIndex"]=@(inRawIndex);
 result[@"incomingIdentity"]=@[in[@"uri"],in[@"uid"]];result[@"incomingMetadata"]=[in[@"metadata"] copy]?:@{};
 result[@"pairShape"]=[role isEqual:@"current"]?@"current-next0":@"next0-next1";
 result[@"iteration"]=iteration?:NSNull.null;
 result[@"queueGeneration"]=generation;result[@"queueRevision"]=queue[@"queueRevision"]?:@"";
 result[@"queueReceivedAt"]=received;result[@"boundIdentity"]=bound;
 return [result copy];
}
#endif
@implementation SGAutoDJOrderedQueue {
 NSDictionary*(^_snapshot)(void);double(^_clock)(void);id<SGAutoDJNativeTransport>_transport;id<SGAutoDJNativeLifetime>_lifetime;
 NSArray*_binding,*_shortRetryBinding;NSDictionary*_witness;NSUInteger _generation,_acceptedGeneration,_requests,_timeouts,_rejections,_cancellations;
 NSArray *_backoffTrack; BOOL _pending;double _deadline,_receivedAt,_retryAt;NSString*_reason;
#if SG_DRIVER
 NSMutableArray *_diagnosticReadAttempts;NSMutableDictionary *_diagnosticActiveAttempt;NSUInteger _diagnosticAttemptSequence;
#endif
}
- (NSArray *)diagnosticPairIdentity:(NSDictionary *)snapshot {
#if SG_DRIVER
 if(![snapshot isKindOfClass:NSDictionary.class])return nil;
 NSMutableArray *identity=[NSMutableArray arrayWithCapacity:8];
 for(NSString *key in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"controlRevision",@"nextURI",@"nextUID"]){
  id value=snapshot[key];if(![value isKindOfClass:NSString.class]&&![value isKindOfClass:NSNumber.class])return nil;
  if([value isKindOfClass:NSString.class]&&(![value length]||[value length]>1024))return nil;
  [identity addObject:[value copy]];
 }
 return [identity copy];
#else
 (void)snapshot;return nil;
#endif
}
- (void)finishDiagnosticAttempt:(NSString *)outcome reason:(NSString *)reason at:(double)at {
#if SG_DRIVER
 if(!_diagnosticActiveAttempt)return;
 _diagnosticActiveAttempt[@"outcome"]=outcome?:@"unknown";
 _diagnosticActiveAttempt[@"reason"]=reason?:@"";
 if(isfinite(at)&&at>=0)_diagnosticActiveAttempt[@"finishedAt"]=@(at);
 _diagnosticActiveAttempt=nil;
#else
 (void)outcome;(void)reason;(void)at;
#endif
}
- (void)beginDiagnosticAttemptForSnapshot:(NSDictionary *)snapshot token:(NSUInteger)token outcome:(NSString *)outcome reason:(NSString *)reason at:(double)at admitted:(BOOL)admitted {
#if SG_DRIVER
 if(!_diagnosticReadAttempts)_diagnosticReadAttempts=[NSMutableArray new];
 NSMutableDictionary *attempt=[@{@"token":@(token),@"queueGeneration":@(_generation),
   @"pairIdentity":[self diagnosticPairIdentity:snapshot]?:@[],@"startedAt":@(isfinite(at)?at:0),
   @"outcome":outcome?:@"unknown",@"reason":reason?:@"",@"admitted":@(admitted)} mutableCopy];
 if(_diagnosticReadAttempts.count>=8)[_diagnosticReadAttempts removeObjectAtIndex:0];
 [_diagnosticReadAttempts addObject:attempt];
 if(admitted)_diagnosticActiveAttempt=attempt;
#else
 (void)snapshot;(void)token;(void)outcome;(void)reason;(void)at;(void)admitted;
#endif
}
- (instancetype)initWithSnapshot:(NSDictionary*(^)(void))snapshot clock:(double(^)(void))clock{if((self=[super init])){_snapshot=[snapshot copy];_clock=[clock copy];_reason=@"idle";}return self;}
- (void)invalidate{
 NSAssert(NSThread.isMainThread,@"Main only");
#if SG_DRIVER
 if(_pending)[self finishDiagnosticAttempt:@"cancelled" reason:@"invalidated" at:_clock?_clock():NAN];
#endif
 ++_generation;_pending=NO;_witness=nil;_binding=nil;_acceptedGeneration=0;_receivedAt=0;_reason=@"invalidated";
 id<SGAutoDJNativeLifetime>life=_lifetime;_lifetime=nil;if([life respondsToSelector:@selector(cancel)]){++_cancellations;if([life respondsToSelector:@selector(acquire)])[life acquire];[life cancel];}
}
- (void)setTransport:(id<SGAutoDJNativeTransport>)transport{NSAssert(NSThread.isMainThread,@"Main only");if(_transport==transport)return;[self invalidate];_transport=transport;_retryAt=0;_shortRetryBinding=nil;}
- (void)tick{
 NSAssert(NSThread.isMainThread,@"Main only");if(!_pending)return;double now=_clock?_clock():NAN;
 if(!isfinite(now)||now<0){[self invalidate];_reason=@"invalid-clock";return;}
 NSUInteger generation=_generation;NSArray*fresh=OQBinding(_snapshot?_snapshot():nil);if(generation!=_generation||!_pending)return;
 if(![fresh isEqual:_binding]){[self invalidate];_reason=@"binding-changed";return;}
 if(now>=_deadline||now<_deadline-8){[self invalidate];++_timeouts;_retryAt=now+10;_reason=@"read-deadline";
#if SG_DRIVER
  if(_diagnosticReadAttempts.count){NSMutableDictionary *last=_diagnosticReadAttempts.lastObject;if([last[@"outcome"]isEqual:@"cancelled"]&&[last[@"reason"]isEqual:@"invalidated"]){last[@"outcome"]=@"timeout";last[@"reason"]=@"read-deadline";}}
#endif
 }
}
- (BOOL)requestRefresh:(NSString**)error{
 NSAssert(NSThread.isMainThread,@"Main only");if(error)*error=nil;[self tick];double now=_clock?_clock():NAN;NSDictionary *requestSnapshot=_snapshot?_snapshot():nil;NSUInteger admissionGeneration=_generation;NSArray*binding=OQBinding(requestSnapshot);if(admissionGeneration!=_generation){if(error)*error=@"Ordered queue admission superseded";return NO;}
 if (binding.count>=5 && !_pending) {
    NSArray *track=@[binding[0],binding[1],binding[2],binding[3],binding[4]];
    if (_backoffTrack && ![_backoffTrack isEqual:track]) {
        _retryAt=0;
        _shortRetryBinding=nil;
    }
    _backoffTrack=track;
 }
 NSString *blockedReason=_pending?@"read-pending":!_transport?@"transport-unavailable":!binding?@"identity-unavailable":!isfinite(now)||now<0?@"clock-invalid":now<_retryAt?@"read-backoff":nil;
 if(blockedReason){
#if SG_DRIVER
  NSUInteger token=++_diagnosticAttemptSequence;[self beginDiagnosticAttemptForSnapshot:requestSnapshot token:token outcome:@"not-admitted" reason:blockedReason at:now admitted:NO];
#endif
  if(error)*error=_pending?@"Ordered queue read pending":now<_retryAt?@"Ordered queue read backoff":@"Ordered queue read unavailable";return NO;}
 _witness=nil;_acceptedGeneration=0;_receivedAt=0;_binding=binding;_pending=YES;_deadline=now+8;NSUInteger generation=++_generation;++_requests;_reason=@"reading";
#if SG_DRIVER
 NSUInteger diagnosticToken=++_diagnosticAttemptSequence;[self beginDiagnosticAttemptForSnapshot:requestSnapshot token:diagnosticToken outcome:@"pending" reason:@"" at:now admitted:YES];_diagnosticActiveAttempt[@"queueGeneration"]=@(generation);
#endif
 __weak typeof(self)weak=self;__block BOOL completed=NO;
 id<SGAutoDJNativeLifetime>returned=[_transport callSingle:@"spotify.player.esperanto.proto.ContextPlayer" method:@"GetQueue" payload:NSData.data onResponse:^(NSData*data){
  NSData*stable=[data isKindOfClass:NSData.class]&&data.length<=4*1024*1024?[data copy]:nil;
  dispatch_async(dispatch_get_main_queue(),^{typeof(self)self=weak;if(!self||generation!=self->_generation||!self->_pending)return;double received=self->_clock();
   if(!isfinite(received)||received<self->_deadline-8||received>=self->_deadline){[self tick];return;}
   NSArray*fresh=OQBinding(self->_snapshot());if(generation!=self->_generation||!self->_pending)return;
   if(![fresh isEqual:binding]){[self invalidate];self->_reason=@"binding-changed";return;}
   completed=YES;self->_pending=NO;self->_lifetime=nil;NSString*decodeError=nil;NSDictionary*decoded=SGAutoDJOrderedQueueDecode(stable,binding[3],binding[4],&decodeError);
   if(!decoded){++self->_rejections;self->_reason=decodeError?:@"decode-failed";
    // CURRENT can briefly lag the playhead at a natural handoff.
    BOOL retryPromotion=[decodeError isEqual:OQCurrentIdentityMismatch]&&![self->_shortRetryBinding isEqual:binding];
    if(retryPromotion)self->_shortRetryBinding=binding;
    self->_retryAt=received+(retryPromotion?.25:10);
#if SG_DRIVER
    [self finishDiagnosticAttempt:@"rejected" reason:self->_reason at:received];
#endif
    return;}
   NSMutableDictionary *withWire=[decoded mutableCopy];
   NSDictionary *firstNext=[decoded[@"nextTracks"] firstObject];
   if([firstNext[@"kind"]isEqual:@"delimiter"]||[firstNext[@"initialSegment"]isEqual:@NO]){
    if(requestSnapshot[@"nextUID"])withWire[@"boundaryNextUID"]=requestSnapshot[@"nextUID"];
   }
   withWire[@"setQueueSourceWire"]=stable;
   decoded=[withWire copy];
   self->_witness=decoded;self->_acceptedGeneration=generation;self->_receivedAt=received;self->_reason=@"fresh";
#if SG_DRIVER
   NSMutableDictionary *attempt=self->_diagnosticActiveAttempt;
   if(attempt){NSDictionary *first=[decoded[@"nextTracks"]isKindOfClass:NSArray.class]&&[decoded[@"nextTracks"]count]?[decoded[@"nextTracks"]firstObject]:nil;
    NSDictionary *current=[decoded[@"currentMetadata"]isKindOfClass:NSDictionary.class]?decoded[@"currentMetadata"]:@{};
    attempt[@"outcome"]=@"accepted";attempt[@"reason"]=@"fresh-ordered-queue";attempt[@"finishedAt"]=@(received);
    attempt[@"acceptedGeneration"]=@(generation);attempt[@"currentRecipePresent"]=@(current[@"automix.auto_transition_recipe"]!=nil);
    attempt[@"currentURI"]=decoded[@"currentURI"]?:@"";attempt[@"currentUID"]=decoded[@"currentUID"]?:@"";
    attempt[@"nextURI"]=first[@"uri"]?:@"";attempt[@"nextUID"]=first[@"uid"]?:@"";attempt[@"firstNextComplete"]=first[@"complete"]?:@NO;
   }
   self->_diagnosticActiveAttempt=nil;
#endif
   dispatch_block_t update=self.didUpdate;if(update)update();
  });
 }];
 if(generation==_generation&&_pending)_lifetime=returned;
 else if(!completed&&[returned respondsToSelector:@selector(cancel)]){++_cancellations;if([returned respondsToSelector:@selector(acquire)])[returned acquire];[returned cancel];}
 return YES;
}
- (NSDictionary*)witness{
 NSAssert(NSThread.isMainThread,@"Main only");if(!_witness||!_clock||!_snapshot)return nil;double age=_clock()-_receivedAt;
 NSUInteger generation=_generation;NSDictionary *snapshot=_snapshot();NSArray*fresh=OQBinding(snapshot);
 if(generation!=_generation||!_witness||!isfinite(age)||age<0||age>1||![fresh isEqual:_binding])return nil;
 if(_witness[@"boundaryNextUID"]&&![_witness[@"boundaryNextUID"]isEqual:snapshot[@"nextUID"]])return nil;
 NSMutableDictionary*r=[_witness mutableCopy];r[@"acceptedGeneration"]=@(_acceptedGeneration);r[@"receivedAt"]=@(_receivedAt);r[@"boundIdentity"]=_binding;return [r copy];
}
- (NSDictionary*)status{
 NSAssert(NSThread.isMainThread,@"Main only");NSDictionary*w=[self witness];NSMutableDictionary *result=[@{@"pending":@(_pending),@"fresh":@(w!=nil),@"generation":@(_generation),@"acceptedGeneration":w?w[@"acceptedGeneration"]:@0,@"requests":@(_requests),@"timeouts":@(_timeouts),@"rejections":@(_rejections),@"cancellations":@(_cancellations),@"reason":_reason?:@"",@"retryAt":@(_retryAt)} mutableCopy];
#if SG_DRIVER
 NSMutableArray *attempts=[NSMutableArray new];for(NSDictionary *attempt in _diagnosticReadAttempts?:@[]) [attempts addObject:[attempt copy]];result[@"attempts"]=[attempts copy];
#endif
 return [result copy];
}
@end



#if SG_DRIVER
static BOOL OQLegacySetQueueResponse(NSData *response){
 if(![response isKindOfClass:NSData.class]||!response.length||response.length>4*1024*1024)return NO;
 OQBudget budget={200000,2*1024*1024};OQReader r={response.bytes,response.length,0,&budget.fields,NO};OQField f;
 while(OQNext(&r,&f)){
  if(f.number==1){if(f.wire!=0)return NO;}
  else if(f.number>=2&&f.number<=4){if(f.wire!=2)return NO;}
  else return NO;
 }
 return !r.bad;
}
NSData *SGAutoDJOrderedQueueModeRequest(NSData *response,NSString *currentURI,
 NSString *currentUID,NSString *revision,NSString *incomingURI,NSString *incomingUID,
 NSDictionary *expected,NSDictionary *replacement,NSString **error){
 if(error)*error=nil;
 if(!OQLegacySetQueueResponse(response)){if(error)*error=@"Queue response has unsupported SetQueue projection fields";return nil;}
 NSDictionary *queue=SGAutoDJOrderedQueueDecode(response,currentURI,currentUID,error);
 if(!queue)return nil;
 NSDictionary *first=[queue[@"nextTracks"]firstObject];
 NSString *role=@"next";
 NSUInteger targetIndex=0;
 // A promoted song can be restored from PREVIOUS once it stops playing.
 // Never rewrite CURRENT through SetQueue, which has no current-track field.
 if(!replacement[@"automix.mode"] &&
    (![first[@"uid"]isEqual:incomingUID]||![first[@"uri"]isEqual:incomingURI])){
  role=@"previous";first=nil;
  for(NSDictionary *row in queue[@"previousTracks"]){
   if(![row[@"initialSegment"]isEqual:@YES])break;
   if([row[@"uid"]isEqual:incomingUID]&&[row[@"uri"]isEqual:incomingURI]){
    first=row;targetIndex=[row[@"rawIndex"]unsignedIntegerValue];break;
   }
  }
 }
 if(![revision isKindOfClass:NSString.class]||![queue[@"queueRevision"]isEqual:revision]||
    ![first[@"uri"]isEqual:incomingURI]||![first[@"uid"]isEqual:incomingUID]||
    ![first[@"provider"]isEqual:@"queue"]||![first[@"initialSegment"]isEqual:@YES]||
    ![first[@"structurallyComplete"]isEqual:@YES]||
    ![expected isKindOfClass:NSDictionary.class]||![first[@"metadata"]isEqual:expected]||
    ![replacement isKindOfClass:NSDictionary.class]){
  if(error)*error=@"Manual queue revision, occurrence or original map changed";return nil;
 }
 NSMutableDictionary *before=[expected mutableCopy],*after=[replacement mutableCopy];
 id oldMode=before[@"automix.mode"],newMode=after[@"automix.mode"];
 [before removeObjectForKey:@"automix.mode"];[after removeObjectForKey:@"automix.mode"];
 if(![before isEqual:after]||expected[@"vitrine.autodj.transaction"]||
    (oldMode&&![oldMode isEqual:@"auto"])||(newMode&&![newMode isEqual:@"auto"])||
    (oldMode==newMode)||[oldMode isEqual:newMode]){
  if(error)*error=@"Only an actual absent/auto mode change is allowed";return nil;
 }
 NSDictionary *target=@{@"role":role,@"rawIndex":@(targetIndex),@"uri":incomingURI,
     @"uid":incomingUID,@"expectedMetadata":expected,@"replacementMetadata":replacement};
 BOOL publishesMode=[replacement[@"automix.mode"] isEqual:@"auto"];
 NSDictionary *owned=publishesMode?nil:@{@"automix.mode":expected[@"automix.mode"]};
 return SGAutoDJOrderedQueueMutationRequest(response,nil,currentURI,currentUID,revision,
     publishesMode?SGAutoDJQueuePublishIncomingMode:SGAutoDJQueueRestoreOwnedFields,
     target,owned,error);
}
#endif
