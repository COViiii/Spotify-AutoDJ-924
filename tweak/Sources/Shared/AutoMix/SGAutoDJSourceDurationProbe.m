#import "../../Core/SGAutoDJContextPolicy.h"
#import "SGAutoDJSourceDurationProbe.h"
#import "SGAutoDJStreamingRuntime.h"
#import "SGAutoDJTrackDuration.h"
#include <math.h>
#include <float.h>
#include <string.h>
static BOOL DText(id value){if(![value isKindOfClass:NSString.class]||![value length]||[value length]>1024)return NO;NSData*d=[value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];return d&&d.length<=1024&&!memchr(d.bytes,0,d.length);}
static BOOL DURI(id value,NSString*prefix){if(!DText(value)||[value length]!=36||![value hasPrefix:prefix])return NO;for(NSUInteger i=14;i<36;++i){unichar c=[value characterAtIndex:i];if(!((c>='a'&&c<='z')||(c>='A'&&c<='Z')||(c>='0'&&c<='9')))return NO;}return YES;}
static BOOL DUnsigned(id value,BOOL positive){
 if(![value isKindOfClass:NSNumber.class]||CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID()||!strchr("cCsSiIlLqQ",[value objCType][0]))return NO;
 if(strchr("csilq",[value objCType][0])&&[value longLongValue]<0)return NO;return !positive||[value unsignedLongLongValue]>0;
}
static NSDictionary*DIdentity(NSDictionary*s){
 if(![s isKindOfClass:NSDictionary.class])return nil;NSMutableDictionary*d=[NSMutableDictionary new];
 for(NSString*k in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"nextURI",@"nextUID"]){if(!DText(s[k]))return nil;d[k]=[s[k] copy];}
 if(!DURI(s[@"uri"],@"spotify:track:")||!DURI(s[@"nextURI"],@"spotify:track:")||SGAutoDJContextKindForURI(s[@"contextURI"])==SGAutoDJContextUnsupported)return nil;
 id revision=s[@"controlRevision"];if(!DUnsigned(revision,NO))return nil;d[@"controlRevision"]=[revision copy];return [d copy];
}
static BOOL DNumber(id n,double lo,double hi){return [n isKindOfClass:NSNumber.class]&&CFGetTypeID((__bridge CFTypeRef)n)!=CFBooleanGetTypeID()&&isfinite([n doubleValue])&&[n doubleValue]>=lo&&[n doubleValue]<=hi;}
NSDictionary*SGAutoDJVerifiedSourceBounds(NSDictionary*s,double now){
 if(!isfinite(now))return nil;
 NSDictionary*b=s[@"sourceDurationBounds"];if(![b isKindOfClass:NSDictionary.class]||![b[@"identity"]isEqual:DIdentity(s)]||![b[@"proof"]isEqual:@"TRACK_V4=10.duration7.sint32-ms"]||!DText(b[@"token"])||![b[@"token"]isEqual:s[@"sourceDurationToken"]]||![[[NSUUID alloc]initWithUUIDString:b[@"token"]]UUIDString]||!DUnsigned(b[@"generation"],YES))return nil;
 if(!DNumber(b[@"issuedAt"],0,DBL_MAX)||!DNumber(b[@"expiresAt"],0,DBL_MAX)||[b[@"expiresAt"]doubleValue]-[b[@"issuedAt"]doubleValue]!=30||now<[b[@"issuedAt"]doubleValue]||now>=[b[@"expiresAt"]doubleValue]||!DNumber(b[@"outgoingSeconds"],.001,86400)||!DNumber(b[@"incomingSeconds"],.001,86400))return nil;
 return b;
}
NSDictionary*SGAutoDJDiagnosticSourceBounds(NSDictionary*s,double now){
 if(![s[@"diagnosticCatalogueDurationProbe"]isEqual:@YES]||!isfinite(now))return nil;
 NSDictionary*b=s[@"diagnosticCatalogueBounds"];
 if(![b isKindOfClass:NSDictionary.class]||![b[@"identity"]isEqual:DIdentity(s)]||![b[@"proof"]isEqual:@"TRACK_V4=10.duration7.sint32-ms"]||
    !DText(b[@"token"])||![b[@"token"]isEqual:s[@"diagnosticCatalogueDurationToken"]]||![[[NSUUID alloc]initWithUUIDString:b[@"token"]]UUIDString]||
    !DUnsigned(b[@"generation"],YES)||!DNumber(b[@"issuedAt"],0,DBL_MAX)||!DNumber(b[@"expiresAt"],0,DBL_MAX)||
    [b[@"expiresAt"]doubleValue]-[b[@"issuedAt"]doubleValue]!=30||now<[b[@"issuedAt"]doubleValue]||now>=[b[@"expiresAt"]doubleValue]||
    !DNumber(b[@"outgoingSeconds"],.001,86400)||!DNumber(b[@"incomingSeconds"],.001,86400))return nil;
 return b;
}
static BOOL DPlayable(NSDictionary*s,BOOL diagnostic){return [s[@"enabled"]boolValue]&&[s[@"localOutput"]boolValue]&&[s[@"playing"]boolValue]&&![s[@"paused"]boolValue]&&![s[@"loading"]boolValue]&&![s[@"repeatingTrack"]boolValue]&&DNumber(s[@"position"],0,diagnostic?15:86400)&&(diagnostic?DNumber(s[@"speed"],.999,1.001):DNumber(s[@"speed"],.25,4.));}
static NSString *DAutomaticUnavailableReason(NSDictionary*s){
 if(![s[@"enabled"]boolValue])return @"automatic-window-disabled";
 if(![s[@"localOutput"]boolValue])return @"automatic-window-nonlocal-output";
 if(![s[@"playing"]boolValue])return @"automatic-window-not-playing";
 if([s[@"paused"]boolValue])return @"automatic-window-paused";
 if([s[@"loading"]boolValue])return @"automatic-window-loading";
 if([s[@"repeatingTrack"]boolValue])return @"automatic-window-repeating";
 if(!DNumber(s[@"position"],0,86400))return @"automatic-window-invalid-position";
 if(!DNumber(s[@"speed"],.25,4.))return @"automatic-window-non-normal-speed";
 return @"automatic-window-unavailable";
}
@interface SGAutoDJSourceDurationProbe ()
- (BOOL)startCurrentPairDiagnostic:(BOOL)diagnostic error:(NSString **)error;
@end
@implementation SGAutoDJSourceDurationProbe {
 NSDictionary*(^_snapshot)(void);double(^_clock)(void);NSData*(^_request)(NSArray*);__weak id<SGAutoDJNativeTransport>_transport;id<SGAutoDJNativeLifetime>_lifetime;
 NSDictionary*_identity,*_bounds,*_rejectedIdentity;NSString*_armToken;BOOL _requested,_diagnosticRequested,_active,_pending;NSUInteger _generation,_requests,_timeouts,_rejections,_cancellations;double _deadline,_retryAfterRejection;NSString*_reason;
}
- (instancetype)initWithSnapshot:(NSDictionary*(^)(void))snapshot clock:(double(^)(void))clock request:(NSData*(^)(NSArray<NSString*>*))request{if((self=[super init])){_snapshot=[snapshot copy];_clock=[clock copy];_request=[request copy];_reason=@"not-armed";}return self;}
- (void)invalidate{
 NSAssert(NSThread.isMainThread,@"Main only");++_generation;_active=_pending=NO;_identity=_bounds=nil;_armToken=nil;_reason=@"invalidated";id<SGAutoDJNativeLifetime>life=_lifetime;_lifetime=nil;
 if([life respondsToSelector:@selector(cancel)]){++_cancellations;if([life respondsToSelector:@selector(acquire)])[life acquire];[life cancel];}
}
- (void)stop{[self invalidate];_requested=NO;_diagnosticRequested=NO;_reason=@"stopped";}
- (void)setTransport:(id<SGAutoDJNativeTransport>)transport{NSAssert(NSThread.isMainThread,@"Main only");if(_transport==transport)return;[self invalidate];_rejectedIdentity=nil;_transport=transport;}
- (BOOL)armCurrentPair:(NSString**)error{
 return [self startCurrentPairDiagnostic:YES error:error];
}
- (BOOL)startCurrentPairDiagnostic:(BOOL)diagnostic error:(NSString**)error{
 NSAssert(NSThread.isMainThread,@"Main only");[self invalidate];_requested=YES;_diagnosticRequested=diagnostic;NSDictionary*s=_snapshot?_snapshot():nil;NSDictionary*identity=DIdentity(s);double now=_clock?_clock():NAN;
 if(!identity||!DPlayable(s,diagnostic)||!isfinite(now)||now<0||!_transport||!_request){_reason=@"early-bound-pair-required";if(error)*error=_reason;return NO;}
 _active=YES;_identity=identity;_armToken=NSUUID.UUID.UUIDString;_reason=@"awaiting-catalogue";[self tick];if(!_active){if(error)*error=_reason;return NO;}return YES;
}
- (void)observeAutomatically{
 NSAssert(NSThread.isMainThread,@"Main only");NSDictionary*s=_snapshot?_snapshot():nil;NSDictionary*identity=DIdentity(s);double now=_clock?_clock():NAN;
 if(!identity||!DPlayable(s,NO)||!isfinite(now)||!_transport||!_request){if(_active||_pending)[self invalidate];_requested=NO;_diagnosticRequested=NO;
  _reason=!identity?@"no-current-pair":!isfinite(now)?@"automatic-window-clock-unavailable":!_transport?@"automatic-transport-unavailable":!_request?@"automatic-request-unavailable":DAutomaticUnavailableReason(s);return;}
 if([identity isEqual:_rejectedIdentity]&&now<_retryAfterRejection)return;
 if([identity isEqual:_identity]&&_diagnosticRequested&&_requested)return;
 if([identity isEqual:_identity]&&_active){
  if(!_bounds||SGAutoDJVerifiedSourceBounds([self augmentSnapshot:s],now))return;
  // Expired evidence can be replaced in this same idle arbitration slot.
 }
 [self startCurrentPairDiagnostic:NO error:NULL];
}
- (void)tick{
 NSAssert(NSThread.isMainThread,@"Main only");if(!_active)return;NSUInteger entered=_generation;double now=_clock();NSDictionary*s=_snapshot();if(!_active||entered!=_generation)return;
 if(!isfinite(now)||now<0||![DIdentity(s)isEqual:_identity]){[self invalidate];_reason=@"identity-changed";return;}
 if(_bounds){if(!SGAutoDJVerifiedSourceBounds([self augmentSnapshot:s],now)){_bounds=nil;_active=NO;_reason=@"expired";}return;}
 if(_pending){if(now>=_deadline||now<_deadline-8){[self invalidate];++_timeouts;_reason=@"fetch-deadline";}return;}
 if(!DPlayable(s,_diagnosticRequested)){[self invalidate];_reason=@"early-window-ended";return;}
 _pending=YES;_deadline=now+8;NSUInteger generation=++_generation;++_requests;NSDictionary*identity=_identity;NSArray*uris=@[identity[@"uri"],identity[@"nextURI"]];__weak typeof(self)weak=self;
 NSData*request=_request(uris);if(!request||request.length>8192){[self invalidate];_reason=@"request-or-transport-ABI-unverified";return;}
 if(!_pending||generation!=_generation)return;
 id<SGAutoDJNativeLifetime>returned=[_transport callSingle:@"spotify.mdata_esperanto.proto.MetadataService" method:@"Fetch" payload:request onResponse:^(NSData*data){
  NSData*stable=[data isKindOfClass:NSData.class]&&data.length<=4*1024*1024?[data copy]:nil;
  dispatch_async(dispatch_get_main_queue(),^{typeof(self)self=weak;if(!self||!self->_pending||generation!=self->_generation)return;double received=self->_clock();NSDictionary*fresh=self->_snapshot();
   if(!self->_pending||generation!=self->_generation)return;
   if(!isfinite(received)||received>=self->_deadline||received<self->_deadline-8){[self tick];return;}
   if(![DIdentity(fresh)isEqual:identity]||!DPlayable(fresh,self->_diagnosticRequested)){[self invalidate];self->_reason=@"identity-or-early-window-changed";return;}
   self->_pending=NO;__attribute__((objc_precise_lifetime)) id finishedLifetime=self->_lifetime;self->_lifetime=nil;(void)finishedLifetime;NSString*failure=nil;NSDictionary*durations=SGAutoDJTrackDurationDecode(stable,uris,&failure);NSNumber*a=durations[uris[0]],*b=durations[uris[1]];
   if(!DNumber(a,1,86400000)||!DNumber(b,1,86400000)){[self invalidate];self->_rejectedIdentity=identity;self->_retryAfterRejection=received+10;++self->_rejections;self->_reason=failure?:@"catalogue-duration-rejected";return;}
   self->_bounds=@{@"identity":identity,@"proof":@"TRACK_V4=10.duration7.sint32-ms",@"token":self->_armToken,@"generation":@(generation),@"issuedAt":@(received),@"expiresAt":@(received+30),@"outgoingSeconds":@([a doubleValue]/1000.),@"incomingSeconds":@([b doubleValue]/1000.)};self->_reason=@"fresh";
   dispatch_block_t update=self.didUpdate;if(update)update();
  });
 }];
 if(_pending&&generation==_generation)_lifetime=returned;
 else if([returned respondsToSelector:@selector(cancel)]){++_cancellations;if([returned respondsToSelector:@selector(acquire)])[returned acquire];[returned cancel];}
}
- (NSDictionary*)augmentSnapshot:(NSDictionary*)snapshot{
 NSAssert(NSThread.isMainThread,@"Main only");if(!_requested)return snapshot;NSMutableDictionary*s=[snapshot mutableCopy];
 if(_armToken)s[@"sourceDurationToken"]=_armToken;else s[@"sourceDurationToken"]=nil;
 [s removeObjectForKey:@"sourceDurationBounds"];
 if(_diagnosticRequested){
  if(_armToken)s[@"diagnosticCatalogueDurationToken"]=_armToken;else s[@"diagnosticCatalogueDurationToken"]=nil;
  s[@"diagnosticCatalogueDurationProbe"]=@YES;[s removeObjectForKey:@"diagnosticCatalogueBounds"];
 }else{
  [s removeObjectForKey:@"diagnosticCatalogueDurationProbe"];
  [s removeObjectForKey:@"diagnosticCatalogueDurationToken"];
  [s removeObjectForKey:@"diagnosticCatalogueBounds"];
 }
 if(_active&&_bounds&&[DIdentity(snapshot)isEqual:_identity]){
  s[@"sourceDurationBounds"]=_bounds;
  if(!SGAutoDJVerifiedSourceBounds(s,_clock()))[s removeObjectForKey:@"sourceDurationBounds"];
  if(_diagnosticRequested){s[@"diagnosticCatalogueBounds"]=_bounds;if(!SGAutoDJDiagnosticSourceBounds(s,_clock()))[s removeObjectForKey:@"diagnosticCatalogueBounds"];}
 }
 return [s copy];
}
- (NSDictionary*)status{NSAssert(NSThread.isMainThread,@"Main only");BOOL fresh=_active&&_bounds&&SGAutoDJVerifiedSourceBounds([self augmentSnapshot:_snapshot()],_clock())!=nil;return @{@"requested":@(_requested),@"active":@(_active),@"pending":@(_pending),@"fresh":@(fresh),@"generation":@(_generation),@"requests":@(_requests),@"timeouts":@(_timeouts),@"rejections":@(_rejections),@"cancellations":@(_cancellations),@"reason":_reason?:@"",@"bounds":fresh?_bounds:@{}};}
@end
