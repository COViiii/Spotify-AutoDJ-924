#import "SGAutoDJQueueWitness.h"
#import "SGAutoDJStreamingRuntime.h"
#include <stdint.h>
#include <string.h>
#include <math.h>
typedef struct {const uint8_t *bytes;NSUInteger length,cursor,*budget;BOOL bad;} QReader;
typedef struct {uint32_t number;unsigned wire;uint64_t integer;const uint8_t *bytes;NSUInteger length;} QField;
static BOOL QVarint(QReader *r,uint64_t *value){*value=0;for(unsigned i=0;i<10;++i){if(r->cursor==r->length){r->bad=YES;return NO;}uint8_t b=r->bytes[r->cursor++];if(i==9&&b>1){r->bad=YES;return NO;}*value|=(uint64_t)(b&127)<<(7*i);if(!(b&128))return YES;}r->bad=YES;return NO;}
static BOOL QNext(QReader *r,QField *f){
 if(r->bad||r->cursor==r->length)return NO;uint64_t key,n=0;
 if(!*r->budget||!QVarint(r,&key)||!(key>>3)||(key>>3)>0x1fffffff){r->bad=YES;return NO;}--*r->budget;
 *f=(QField){.number=(uint32_t)(key>>3),.wire=key&7};
 switch(f->wire){case 0:return QVarint(r,&f->integer);case 1:n=8;break;case 2:if(!QVarint(r,&n))return NO;break;case 5:n=4;break;default:r->bad=YES;return NO;}
 if(n>r->length-r->cursor){r->bad=YES;return NO;}f->bytes=r->bytes+r->cursor;f->length=(NSUInteger)n;r->cursor+=f->length;return YES;
}
static BOOL QOnce(QField f,unsigned wire,uint64_t *seen){uint64_t bit=UINT64_C(1)<<f.number;if(f.wire!=wire||(*seen&bit))return NO;*seen|=bit;return YES;}
static NSString *QString(QField f,NSUInteger cap){if(f.wire!=2||f.length>cap||(f.length&&memchr(f.bytes,0,f.length)))return nil;return [[NSString alloc]initWithBytes:f.bytes length:f.length encoding:NSUTF8StringEncoding];}
static NSString *QMapMode(NSDictionary *map){
 id mode=map[@"automix.mode"];BOOL conflict=mode&&![mode isEqual:@"auto"];
 for(NSString *k in map)if(([k hasPrefix:@"automix.mode"]&&![k isEqual:@"automix.mode"])||[k isEqual:@"fade_in_mode"]||[k isEqual:@"fade_out_mode"]||[k hasSuffix:@".fade_in_mode"]||[k hasSuffix:@".fade_out_mode"])conflict=YES;
 if(conflict)return @"conflict";if(map[@"vitrine.autodj.transaction"])return @"unknown";return mode?@"auto":@"absent";
}
static BOOL QEntry(QField message,NSUInteger *budget,NSMutableDictionary *map){
 QReader r={message.bytes,message.length,0,budget,NO};QField f;uint64_t seen=0;NSString *key=@"",*value=@"";
 while(QNext(&r,&f)){if(f.number==1){if(!QOnce(f,2,&seen)||(key=QString(f,4096))==nil)return NO;}else if(f.number==2){if(!QOnce(f,2,&seen)||(value=QString(f,65536))==nil)return NO;}}
 if(r.bad||map[key])return NO;map[key]=value;return YES;
}
static NSDictionary *QTrack(QField message,NSUInteger *budget){
 QReader r={message.bytes,message.length,0,budget,NO};QField f;uint64_t seen=0;NSString *uri=@"",*uid=@"";NSMutableDictionary *map=[NSMutableDictionary dictionary];
 while(QNext(&r,&f)){
  if(f.number==1){if(!QOnce(f,2,&seen)||(uri=QString(f,1024))==nil)return nil;}
  else if(f.number==2){if(!QOnce(f,2,&seen)||(uid=QString(f,1024))==nil)return nil;}
  else if(f.number==3){if(f.wire!=2||map.count==4096||!QEntry(f,budget,map))return nil;}
 }
 return r.bad?nil:@{@"uri":uri,@"uid":uid,@"canonicalMode":QMapMode(map)};
}
static NSDictionary *QProvided(QField message,NSUInteger *budget){
 QReader r={message.bytes,message.length,0,budget,NO};QField f;uint64_t seen=0;NSDictionary *track=nil;BOOL incomplete=NO;
 while(QNext(&r,&f)){
  if(f.number==1){if(!QOnce(f,2,&seen)||(track=QTrack(f,budget))==nil)return nil;}
  else if(f.number==2||f.number==3){NSString *value=QString(f,4096);if(!value)return nil;if(value.length)incomplete=YES;}
  else if(f.number==4){if(!QOnce(f,2,&seen)||!QString(f,4096))return nil;}
 }
 if(r.bad)return nil;if(!track)return @{@"uri":@"",@"uid":@"",@"canonicalMode":@"unknown"};
 if(incomplete&&![track[@"canonicalMode"]isEqual:@"conflict"]){NSMutableDictionary *copy=[track mutableCopy];copy[@"canonicalMode"]=@"unknown";return copy;}return track;
}
static BOOL QText(id value,NSUInteger cap){if(![value isKindOfClass:NSString.class]||![value length]||[value length]>cap)return NO;NSData *d=[value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];return d&&d.length<=cap&&!memchr(d.bytes,0,d.length);}
static BOOL QTrackURI(id uri){if(![uri isKindOfClass:NSString.class]||[uri length]!=36||![uri hasPrefix:@"spotify:track:"])return NO;for(NSUInteger i=14;i<36;++i){unichar c=[uri characterAtIndex:i];if(!((c>='a'&&c<='z')||(c>='A'&&c<='Z')||(c>='0'&&c<='9')))return NO;}return YES;}
static NSString *const QCurrentIdentityMismatch = @"GetQueue current identity does not match the bound playback";
NSDictionary *SGAutoDJQueueWitnessDecode(NSData *response,NSString *currentURI,NSString *currentUID,NSString **error){
 if(error)*error=nil;
 if(![response isKindOfClass:NSData.class]||!response.length||response.length>4*1024*1024||!QTrackURI(currentURI)||!QText(currentUID,1024)){if(error)*error=@"Invalid bounded queue response or current identity";return nil;}
 NSUInteger budget=200000,tracks=0;QReader r={response.bytes,response.length,0,&budget,NO};QField f;uint64_t seen=0,revision=0;NSDictionary *current=nil;NSMutableArray *next=[NSMutableArray array];
 while(QNext(&r,&f)){
  if(f.number==1){if(!QOnce(f,0,&seen))goto malformed;revision=f.integer;}
  else if(f.number>=2&&f.number<=4){if(f.wire!=2||++tracks>512)goto malformed;NSDictionary *track=QProvided(f,&budget);if(!track)goto malformed;
   if(f.number==2){if(!QOnce(f,2,&seen))goto malformed;current=track;}
   else if(f.number==3)[next addObject:track];
  }
 }
 if(r.bad)goto malformed;
 if(!QTrackURI(current[@"uri"])||!QText(current[@"uid"],1024)){if(error)*error=@"GetQueue current identity unavailable";return nil;}
 if(![current[@"uri"]isEqual:currentURI]||![current[@"uid"]isEqual:currentUID]){if(error)*error=QCurrentIdentityMismatch;return nil;}
 {
  NSMutableDictionary *rows=[NSMutableDictionary dictionary],*uris=[NSMutableDictionary dictionary],*counts=[NSMutableDictionary dictionary];NSMutableSet *ambiguous=[NSMutableSet set];NSMutableArray *order=[NSMutableArray array];
  for(NSDictionary *track in next){NSString *uri=track[@"uri"],*uid=track[@"uid"],*mode=track[@"canonicalMode"];if(!QTrackURI(uri)||!uid.length)continue;
   if(uris[uid]&&![uris[uid]isEqual:uri])[ambiguous addObject:uid];else uris[uid]=uri;
   NSArray *key=@[uid,uri];counts[key]=@([counts[key] unsignedIntegerValue]+1);NSString *prior=rows[key];if(!prior)[order addObject:key];
   if([prior isEqual:@"conflict"]||[mode isEqual:@"conflict"])mode=@"conflict";else if(prior&&![prior isEqual:mode])mode=@"unknown";rows[key]=mode;
  }
  NSMutableArray *result=[NSMutableArray array];
  for(NSArray *key in order){NSString *mode=rows[key];if([ambiguous containsObject:key[0]]&&![mode isEqual:@"conflict"])mode=@"unknown";[result addObject:@{@"uid":key[0],@"uri":key[1],@"canonicalMode":mode,@"matchingTracks":counts[key]}];}
  return @{@"queueRevision":[NSNumber numberWithUnsignedLongLong:revision].stringValue,@"currentURI":currentURI,@"currentUID":currentUID,@"nextTrackCount":@(next.count),@"nextModes":[result copy]};
 }
malformed:if(error)*error=@"Malformed, duplicate or over-budget queue wire data";return nil;
}
static NSArray *QBinding(NSDictionary *s){
 if(![s isKindOfClass:NSDictionary.class])return nil;NSMutableArray *values=[NSMutableArray array];
 for(NSString *key in @[@"sessionID",@"contextURI",@"uri",@"uid"]){if(!QText(s[key],1024))return nil;[values addObject:[s[key] copy]];}
 if(!QTrackURI(s[@"uri"]))return nil;
 id revision=s[@"controlRevision"];if(![revision isKindOfClass:NSNumber.class]||!strchr("cCsSiIlLqQB",[revision objCType][0]))return nil;
 [values addObject:[revision copy]];return [values copy];
}
@implementation SGAutoDJQueueWitness {
 NSDictionary *(^_snapshot)(void);double(^_clock)(void);id<SGAutoDJNativeTransport> _transport;id _lifetime;
 NSArray *_binding,*_shortRetryBinding;NSDictionary *_witness;NSUInteger _generation,_acceptedGeneration,_requests,_timeouts,_rejections,_cancellations;
 BOOL _pending;double _deadline,_receivedAt,_retryAt;
}
- (instancetype)initWithSnapshot:(NSDictionary *(^)(void))snapshot clock:(double (^)(void))clock {
 if((self=[super init])){_snapshot=[snapshot copy];_clock=[clock copy];}return self;
}
- (void)invalidate {
 ++_generation;_acceptedGeneration=0;_pending=NO;_witness=nil;_binding=nil;_receivedAt=0;_retryAt=0;
 id lifetime=_lifetime;_lifetime=nil;
 if([lifetime respondsToSelector:@selector(cancel)]){++_cancellations;if([lifetime respondsToSelector:@selector(acquire)])[(id<SGAutoDJNativeLifetime>)lifetime acquire];[(id<SGAutoDJNativeLifetime>)lifetime cancel];}
}
- (void)setTransport:(id<SGAutoDJNativeTransport>)transport {if(_transport==transport)return;[self invalidate];_transport=transport;_shortRetryBinding=nil;}
- (void)tick {
 if(!_snapshot||!_clock||!_transport)return;double now=_clock();if(!isfinite(now)){[self invalidate];return;}
 NSArray *binding=QBinding(_snapshot());if(!binding){[self invalidate];return;}
 if(_binding&&![_binding isEqual:binding])[self invalidate];
 if(_witness&&(now<_receivedAt||now-_receivedAt>1))_witness=nil;
 if(_pending){if(now>=_deadline){[self invalidate];++_timeouts;_binding=binding;_retryAt=now+10;}else return;}
 if(now<_retryAt||(_witness&&now-_receivedAt<.5))return;
 _binding=binding;_pending=YES;_deadline=now+8;NSUInteger generation=++_generation;++_requests;
 __weak typeof(self) weak=self;
 id returnedLifetime=[_transport callSingle:@"spotify.player.esperanto.proto.ContextPlayer" method:@"GetQueue" payload:NSData.data onResponse:^(NSData *data){
  NSData *stable=[data isKindOfClass:NSData.class]&&data.length<=4*1024*1024?[data copy]:nil;
  dispatch_async(dispatch_get_main_queue(), ^{
   typeof(self) self=weak;if(!self||generation!=self->_generation||!self->_pending)return;
   double received=self->_clock();if(!isfinite(received)||received<self->_deadline-8||received>=self->_deadline){[self tick];return;}
   if(![QBinding(self->_snapshot())isEqual:binding]){[self invalidate];return;}
   self->_pending=NO;self->_lifetime=nil;NSString *error=nil;
   NSDictionary *decoded=SGAutoDJQueueWitnessDecode(stable,binding[2],binding[3],&error);
   if(!decoded){
    self->_witness=nil;++self->_rejections;
    BOOL retryPromotion=[error isEqual:QCurrentIdentityMismatch]&&![self->_shortRetryBinding isEqual:binding];
    if(retryPromotion)self->_shortRetryBinding=binding;
    self->_retryAt=received+(retryPromotion?.25:10);
    return;
   }
   self->_witness=decoded;self->_acceptedGeneration=generation;self->_receivedAt=received;self->_binding=binding;
   dispatch_block_t update=self.didUpdate;if(update)update();
  });
 }];
 if(_generation==generation&&_pending)_lifetime=returnedLifetime;
 else if([returnedLifetime respondsToSelector:@selector(cancel)]){++_cancellations;if([returnedLifetime respondsToSelector:@selector(acquire)])[(id<SGAutoDJNativeLifetime>)returnedLifetime acquire];[(id<SGAutoDJNativeLifetime>)returnedLifetime cancel];}
}
- (NSDictionary *)augmentSnapshot:(NSDictionary *)snapshot {
 if(!_clock||!_witness||![QBinding(snapshot)isEqual:_binding])return snapshot;
 double age=_clock()-_receivedAt;if(!isfinite(age)||age<0||age>1)return snapshot;
 id records=snapshot[@"trackRecords"];if(![records isKindOfClass:NSArray.class]||[records count]>256)return snapshot;
 NSMutableDictionary *modes=[NSMutableDictionary dictionary];for(NSDictionary *row in _witness[@"nextModes"])modes[@[row[@"uid"],row[@"uri"]]]=row[@"canonicalMode"];
 NSMutableArray *augmented=[NSMutableArray arrayWithCapacity:[records count]];
 for(id record in records){if(![record isKindOfClass:NSDictionary.class]||!QText(record[@"uri"],1024)||!QText(record[@"uid"],1024)||![record[@"sessionID"]isEqual:_binding[0]]||![record[@"contextURI"]isEqual:_binding[1]])return snapshot;
  NSMutableDictionary *copy=[record mutableCopy];NSString *mode=modes[@[record[@"uid"],record[@"uri"]]]?:@"unknown";
  if([record[@"canonicalMode"]isEqual:@"conflict"])mode=@"conflict";copy[@"canonicalMode"]=mode;[augmented addObject:[copy copy]];
 }
 NSMutableDictionary *result=[snapshot mutableCopy];result[@"trackRecords"]=[augmented copy];return [result copy];
}
- (NSDictionary *)status {
 double age=_clock&&_witness?_clock()-_receivedAt:-1;BOOL fresh=_witness&&isfinite(age)&&age>=0&&age<=1&&_snapshot&&[QBinding(_snapshot())isEqual:_binding];
 return @{@"pending":@(_pending),@"fresh":@(fresh),@"ageSeconds":@(isfinite(age)?age:-1),@"requests":@(_requests),@"timeouts":@(_timeouts),@"rejected":@(_rejections),@"cancellations":@(_cancellations),@"generation":@(_generation),@"acceptedGeneration":fresh?@(_acceptedGeneration):@0,@"queueRevision":fresh?_witness[@"queueRevision"]:@"",@"nextTrackCount":fresh?_witness[@"nextTrackCount"]:@0};
}
@end
