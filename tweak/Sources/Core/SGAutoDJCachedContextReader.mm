#import "SGAutoDJContextPolicy.h"
#import "SGAutoDJCachedContextReader.h"
#import "SGAutoDJCachedContextReader.hpp"
#import "SGAutoDJControlEpoch.h"
#import "SGAutoDJCurrentRefreshBackend.h"
#include "SGAutoDJGateOccurrence.hpp"
#include "SGAutoDJMachOImageRange.hpp"
#import <objc/runtime.h>
#import <os/lock.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <memory>
#include <string>
#include <map>
#include <atomic>
#include <cstring>
#include <cmath>
#include <limits>
#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach.h>

namespace spotify { namespace connect { class LocalPlaybackView; } }
@interface SPTLocalPlaybackViewImpl : NSObject
- (std::weak_ptr<spotify::connect::LocalPlaybackView>)localPlaybackView;
@end
@protocol SGAutoDJCoreScheduler
- (BOOL)isOnSameThread;
- (void)postBlock:(void (^)(void))block;
@end
@protocol SGAutoDJCoreScope
- (id<SGAutoDJCoreScheduler>)scheduler;
@end

namespace {
constexpr uintptr_t kBase=0x100000000;
constexpr uint8_t kUUID[16]={0xFB,0xCE,0x22,0xC1,0x7E,0x1B,0x3E,0x0D,0x9B,0xE8,0x66,0xFF,0x92,0x91,0x94,0x3E};
constexpr uintptr_t kScopeGetter=0x100765738, kWeakGetter=0x10186DC64, kSchedulerGetter=0x104F7A748;
constexpr uintptr_t kPostBlock=0x105128350, kSameThread=0x103781C20;
constexpr uintptr_t kPrimary=0x10CA39558, kSecondary=0x10CA39690, kDelegate=0x10CA40C60;
constexpr uintptr_t kIntentDelegate=0x10CA6BA38, kDelegateBEE8=0x10CA6BEE8, kDelegateUpdate=0x103D135A4, kDelegateBEE8Update=0x1097E4948;
constexpr uintptr_t kPlatform=0x10CA3EDF8, kPlatformUpdate=0x1040C3814, kEngine=0x10CA51778, kEngineUpdate=0x1059B6A48;
constexpr uintptr_t kSession=0x10CA518E0, kSessionID=0x104034A34, kSessionUpdate=0x101E4A698, kCatalog=0x106A1BDEC;
constexpr uintptr_t kMetadataGetter=0x10715ECE4;
constexpr uint8_t kMetadataPrologue[16]={0xFF,0xC3,0x00,0xD1,0xF4,0x4F,0x01,0xA9,0xFD,0x7B,0x02,0xA9,0xFD,0x83,0x00,0x91};
constexpr uint32_t kDelegateForwarder[4]={0xF9400400,0xF9400008,0xF9405104,0xD61F0080};
constexpr uint32_t kSessionUpdateCode[2]={0xA9BC6FFC,0xA90157F6};
struct Image {uintptr_t base=0;const mach_header_64 *header=nullptr;bool valid=false;
 uintptr_t address(uintptr_t p)const{return base+p-kBase;}
 bool contains(uintptr_t p,size_t n,bool executable=false)const {
  if(!valid||!header||!n||p>UINTPTR_MAX-n)return false;const uint8_t*b=reinterpret_cast<const uint8_t*>(header+1);size_t rem=header->sizeofcmds;
  for(uint32_t i=0;i<header->ncmds;++i){if(rem<sizeof(load_command))return false;auto*c=reinterpret_cast<const load_command*>(b);if(c->cmdsize<sizeof(load_command)||c->cmdsize>rem)return false;
   if(c->cmd==LC_SEGMENT_64){if(c->cmdsize<sizeof(segment_command_64))return false;auto*s=reinterpret_cast<const segment_command_64*>(b);
    if(s->vmaddr<kBase){if(!sg_autodj_macho_range::isPageZero(s->vmaddr,s->segname,s->initprot))return false;}
    else if(sg_autodj_macho_range::contains(base,kBase,s->vmaddr,s->vmsize,s->initprot,p,n,executable))return true;}
   b+=c->cmdsize;rem-=c->cmdsize;}return false;
 }
};
Image image(){Image out;auto*h=_dyld_get_image_header(0);if(!h||h->magic!=MH_MAGIC_64||h->ncmds>512||h->sizeofcmds>65536)return out;
 out.header=reinterpret_cast<const mach_header_64*>(h);out.base=reinterpret_cast<uintptr_t>(h);const uint8_t*p=reinterpret_cast<const uint8_t*>(out.header+1);size_t rem=h->sizeofcmds;bool uuid=false,text=false;
 for(uint32_t i=0;i<h->ncmds;++i){if(rem<sizeof(load_command))return Image{};auto*c=reinterpret_cast<const load_command*>(p);if(c->cmdsize<sizeof(load_command)||c->cmdsize>rem)return Image{};
  if(c->cmd==LC_UUID){if(c->cmdsize<sizeof(uuid_command))return Image{};uuid=!std::memcmp(reinterpret_cast<const uuid_command*>(p)->uuid,kUUID,16);}
  if(c->cmd==LC_SEGMENT_64){if(c->cmdsize<sizeof(segment_command_64))return Image{};auto*s=reinterpret_cast<const segment_command_64*>(p);if(!std::strncmp(s->segname,"__TEXT",16)){if(s->vmaddr!=kBase)return Image{};text=true;}}
  p+=c->cmdsize;rem-=c->cmdsize;}out.valid=uuid&&text;return out;}
bool method(id object,SEL selector,uintptr_t expected,const Image&i){return object&&i.valid&&reinterpret_cast<uintptr_t>(class_getMethodImplementation(object_getClass(object),selector))==i.address(expected);}
using ScopeIMP=id(*)(id,SEL); ScopeIMP originalScopeGetter=nullptr;
os_unfair_lock cacheLock=OS_UNFAIR_LOCK_INIT;__weak id cachedScope;__weak SPTLocalPlaybackViewImpl*cachedAdapter;bool hooked=false;
id captureScope(id scope,SEL selector){id adapter=originalScopeGetter(scope,selector);if(object_getClass(adapter)==objc_getClass("SPTLocalPlaybackViewImpl")){os_unfair_lock_lock(&cacheLock);cachedScope=scope;cachedAdapter=adapter;os_unfair_lock_unlock(&cacheLock);}return adapter;}
bool install(const Image&i){@synchronized([NSProcessInfo class]){if(hooked)return true;if(!i.valid)return false;Class cls=objc_getClass("SPTCoreFullAuthenticatedScope");Method m=class_getInstanceMethod(cls,sel_registerName("localPlaybackView"));if(!m||std::strcmp(method_getTypeEncoding(m),"@16@0:8"))return false;IMP current=method_getImplementation(m);if(current==reinterpret_cast<IMP>(captureScope)){hooked=true;return true;}if(reinterpret_cast<uintptr_t>(current)!=i.address(kScopeGetter))return false;originalScopeGetter=reinterpret_cast<ScopeIMP>(current);method_setImplementation(m,reinterpret_cast<IMP>(captureScope));hooked=method_getImplementation(m)==reinterpret_cast<IMP>(captureScope);return hooked;}}
NSDictionary *unavailable(NSDictionary*r,NSString*why){NSMutableDictionary*d=[r mutableCopy];d[@"available"]=@NO;d[@"reason"]=why;return [d copy];}
#if SG_DRIVER
NSDictionary *delegateSpanDiagnostics(const Image&i,uintptr_t table,uintptr_t expected,NSString*family){
 NSMutableDictionary*d=[@{@"observedTableAddress":[NSString stringWithFormat:@"0x%llx",(unsigned long long)table],
  @"expectedUnslidAddress":[NSString stringWithFormat:@"0x%llx",(unsigned long long)(expected-i.base+kBase)],
  @"expectedFamily":family?:@"unknown",@"requestedSpan":@"0xA8",@"imageUUID":@"FBCE22C1-7E1B-3E0D-9BE8-66FF9291943E"} mutableCopy];
 if(!i.valid||!i.header)return [d copy];
 const uint8_t*p=reinterpret_cast<const uint8_t*>(i.header+1);size_t rem=i.header->sizeofcmds;uint64_t nearest=UINT64_MAX;
 NSString*nearestName=@"(none)";uintptr_t nearestStart=0,nearestEnd=0;uint32_t nearestProtection=0;
 for(uint32_t n=0;n<i.header->ncmds;++n){if(rem<sizeof(load_command))break;auto*c=reinterpret_cast<const load_command*>(p);if(c->cmdsize<sizeof(load_command)||c->cmdsize>rem)break;
  if(c->cmd==LC_SEGMENT_64&&c->cmdsize>=sizeof(segment_command_64)){
   auto*s=reinterpret_cast<const segment_command_64*>(p);if(s->vmaddr<kBase||s->vmaddr-kBase>UINTPTR_MAX-i.base){p+=c->cmdsize;rem-=c->cmdsize;continue;}uintptr_t start=i.address(s->vmaddr);if(s->vmsize<=UINTPTR_MAX-start){uintptr_t end=start+s->vmsize;
    uint64_t distance=table<start?(uint64_t)(start-table):table>=end?(uint64_t)(table-end):0;
    if(distance<nearest){nearest=distance;size_t nameLength=strnlen(s->segname,sizeof(s->segname));nearestName=[[NSString alloc]initWithBytes:s->segname length:nameLength encoding:NSUTF8StringEncoding]?:@"(invalid)";nearestStart=start;nearestEnd=end;nearestProtection=s->initprot;}
   }
  }
  p+=c->cmdsize;rem-=c->cmdsize;
 }
 if(nearest!=UINT64_MAX){d[@"nearestSegmentName"]=nearestName;d[@"nearestSegmentStart"]=[NSString stringWithFormat:@"0x%llx",(unsigned long long)nearestStart];d[@"nearestSegmentEnd"]=[NSString stringWithFormat:@"0x%llx",(unsigned long long)nearestEnd];d[@"nearestSegmentInitProt"]=@(nearestProtection);d[@"tableStartInsideNearestSegment"]=@(table>=nearestStart&&table<nearestEnd);d[@"spanFitsNearestSegment"]=@(table>=nearestStart&&table<nearestEnd&&0xA8<=nearestEnd-table);}
 return [d copy];
}
#endif
NSDictionary *echo(const NSDictionary*r){NSMutableDictionary*d=[NSMutableDictionary dictionary];for(NSString*k in @[@"sessionID",@"contextURI",@"trackURI",@"trackUID",@"controlEpoch",@"generation"])if(r[k])d[k]=r[k];return d;}
bool validNumber(id value){return [value isKindOfClass:NSNumber.class]&&CFGetTypeID((__bridge CFTypeRef)value)!=CFBooleanGetTypeID();}
bool validString(id value){if(![value isKindOfClass:NSString.class])return false;NSData*d=[value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];return d.length>0&&d.length<=1024&&!std::memchr(d.bytes,0,d.length);}
bool validInteger(id value,uint64_t&result){if(!validNumber(value))return false;double d=[value doubleValue];if(!std::isfinite(d)||d<1||d>=static_cast<double>(UINT64_MAX)||std::floor(d)!=d)return false;result=[value unsignedLongLongValue];return result>0;}
bool validRequest(NSDictionary*r,uint64_t&epoch,uint64_t&generation,double&deadline){
 if(![r isKindOfClass:NSDictionary.class]||!validString(r[@"sessionID"])||!validString(r[@"contextURI"])||!validString(r[@"trackURI"])||!validString(r[@"trackUID"]))return false;
 NSData*ctx=[r[@"contextURI"]dataUsingEncoding:NSUTF8StringEncoding],*uri=[r[@"trackURI"]dataUsingEncoding:NSUTF8StringEncoding];if(SGAutoDJContextKindBytes(static_cast<const char*>(ctx.bytes),ctx.length)==SGAutoDJContextUnsupported||uri.length!=36||std::memcmp(uri.bytes,"spotify:track:",14))return false;
 if(!validInteger(r[@"controlEpoch"],epoch)||epoch!=SGAutoDJControlEpochRead()||!validInteger(r[@"generation"],generation)||!validNumber(r[@"deadlineUptime"]))return false;
 deadline=[r[@"deadlineUptime"]doubleValue];double now=NSProcessInfo.processInfo.systemUptime;return std::isfinite(deadline)&&deadline>now&&deadline-now<=1.0;
}
bool cleanupFallbackRequested(NSDictionary*r){
 id value=r[@"cleanupCurrentIdentityFallback"];
 return value&&[value isKindOfClass:NSNumber.class]&&CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID()&&[value isEqual:@YES];
}
bool currentControllerFallbackRequested(NSDictionary*r){
 id value=r[@"currentControllerIdentityFallback"];
 return value&&[value isKindOfClass:NSNumber.class]&&CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID()&&[value isEqual:@YES];
}
bool heldCurrentRead(uintptr_t address,void*out,size_t bytes)noexcept{
 if(!address||!out||!bytes||address>UINTPTR_MAX-bytes)return false;
 vm_size_t copied=0;return vm_read_overwrite(mach_task_self(),static_cast<vm_address_t>(address),
  static_cast<vm_size_t>(bytes),reinterpret_cast<vm_address_t>(out),&copied)==KERN_SUCCESS&&copied==bytes;
}
struct Track {std::string uri,uid;std::map<std::string,std::string> metadata;};
static_assert(sizeof(std::string)==0x18&&sizeof(std::map<std::string,std::string>)==0x18,"native libc++ layout");
using IDGetter=std::string(*)(const void*);using MetadataGetter=const std::string*(*)(const void*,const std::string*);using Lookup=const Track*(*)(const void*,const Track*);
NSDictionary *readOnCore(const void*wrapper,const Image&i,const NSDictionary*r,uintptr_t *sessionOut=nullptr,bool cleanupFallback=false,bool currentControllerFallback=false,bool hasHeldWork=false){
 uintptr_t localAddr=reinterpret_cast<uintptr_t>(wrapper);if(!wrapper||localAddr%8||localAddr>UINTPTR_MAX-0x428)return unavailable(echo(r),@"wrapper-shape");
 uint8_t local=static_cast<const uint8_t*>(wrapper)[0x3C8];if(local!=1)return unavailable(echo(r),@"inactive-local-delegate");
 uintptr_t delegate=0;std::memcpy(&delegate,static_cast<const uint8_t*>(wrapper)+0x420,8);if(!delegate||delegate%8||delegate>UINTPTR_MAX-0x18)return unavailable(echo(r),@"delegate-shape");
 uintptr_t platform=0,owner=delegate,visited[9]={};bool found=false;
 // Diagnostics accepts eight verified wrappers and still inspects the
 // resulting platform owner. The extra iteration is for that platform check;
 // a ninth known wrapper is rejected below before following another child.
 for(size_t depth=0;depth<=8;++depth){visited[depth]=owner;uintptr_t table=0;std::memcpy(&table,reinterpret_cast<const void*>(owner),8);
  uintptr_t expected=table==i.address(kDelegate)||table==i.address(kIntentDelegate)?i.address(kDelegateUpdate):table==i.address(kDelegateBEE8)?i.address(kDelegateBEE8Update):0;
  if(!expected){
   platform=owner;uintptr_t pt=table;
   if(pt!=i.address(kPlatform)||!i.contains(pt,0xA8,false)){
    NSDictionary *failure=unavailable(echo(r),@"unsupported-concrete-platform");
#if SG_DRIVER
    // Distinguish an unrecognized delegate from a recognized platform whose
    // table is outside the verified image range. Never dispatch on either.
    NSMutableDictionary *detail=[failure mutableCopy];
    detail[@"delegateDepth"]=@(depth);
    detail[@"expectedPlatformIdentityMatched"]=@(pt==i.address(kPlatform));
    const bool inImage=i.contains(pt,0xA8,false);
    detail[@"platformTableSpanInImage"]=@(inImage);
    // A build-relative identifier lets separate cold starts be compared without
    // dispatching through or traversing an unrecognized platform object.
    if(inImage && pt>=i.base)detail[@"platformTableImageOffset"]=@(pt-i.base);
    failure=[detail copy];
#endif
    return failure;
   }
   uintptr_t update=0;std::memcpy(&update,reinterpret_cast<const void*>(pt+0xA0),8);if(update!=i.address(kPlatformUpdate))return unavailable(echo(r),@"platform-update-mismatch");found=true;break;}
  if(depth==8)return unavailable(echo(r),@"delegate-chain-depth-limit");
  if(!i.contains(table,0xA8,false)){
   NSDictionary*failure=unavailable(echo(r),@"delegate-vtable-outside-image");
#if SG_DRIVER
   NSString*family=table==i.address(kDelegate)?@"delegate":table==i.address(kIntentDelegate)?@"intent-delegate":@"delegate-bee8";
   NSMutableDictionary*diagnosed=[failure mutableCopy];diagnosed[@"delegateVTableDiagnostics"]=delegateSpanDiagnostics(i,table,i.address(table==i.address(kDelegate)?kDelegate:table==i.address(kIntentDelegate)?kIntentDelegate:kDelegateBEE8),family);failure=[diagnosed copy];
#endif
   return failure;
  }uintptr_t update=0;std::memcpy(&update,reinterpret_cast<const void*>(table+0xA0),8);
  if(update!=expected||!i.contains(update,sizeof(kDelegateForwarder),true)||std::memcmp(reinterpret_cast<const void*>(update),kDelegateForwarder,sizeof(kDelegateForwarder)))return unavailable(echo(r),@"delegate-forwarder-mismatch");
  uintptr_t child=0;std::memcpy(&child,reinterpret_cast<const void*>(owner+8),8);if(!child||child%8||child>UINTPTR_MAX-0x18)return unavailable(echo(r),@"child-owner-shape");for(size_t x=0;x<=depth;++x)if(child==visited[x])return unavailable(echo(r),@"delegate-chain-cycle");owner=child;
 }
 if(!found||!platform)return unavailable(echo(r),@"delegate-chain-depth-limit");
 uintptr_t engine=0;std::memcpy(&engine,reinterpret_cast<const uint8_t*>(platform)+0x250,8);if(!engine||engine%8||engine>UINTPTR_MAX-0x1E8)return unavailable(echo(r),@"engine-shape");
 uintptr_t et=0,eu=0;std::memcpy(&et,reinterpret_cast<const void*>(engine),8);if(et!=i.address(kEngine))return unavailable(echo(r),@"engine-vtable-mismatch");std::memcpy(&eu,reinterpret_cast<const void*>(et+0xA8),8);if(eu!=i.address(kEngineUpdate))return unavailable(echo(r),@"engine-update-mismatch");
 uintptr_t storage=0,session=0;std::memcpy(&storage,reinterpret_cast<const uint8_t*>(engine)+0x1E0,8);if(!storage||storage%8||storage>UINTPTR_MAX-0x38)return unavailable(echo(r),@"session-storage-shape");std::memcpy(&session,reinterpret_cast<const uint8_t*>(storage)+0x30,8);if(!session||session%8||session>UINTPTR_MAX-0x10D0)return unavailable(echo(r),@"session-shape");
 uintptr_t st=0,sid=0,supdate=0;std::memcpy(&st,reinterpret_cast<const void*>(session),8);if(st!=i.address(kSession)||!i.contains(st,0x48,false))return unavailable(echo(r),@"session-vtable-mismatch");std::memcpy(&sid,reinterpret_cast<const void*>(st),8);std::memcpy(&supdate,reinterpret_cast<const void*>(st+0x40),8);if(sid!=i.address(kSessionID)||supdate!=i.address(kSessionUpdate)||!i.contains(sid,4,true)||!i.contains(supdate,sizeof(kSessionUpdateCode),true)||std::memcmp(reinterpret_cast<const void*>(supdate),kSessionUpdateCode,sizeof(kSessionUpdateCode)))return unavailable(echo(r),@"session-method-mismatch");
 std::string actual=reinterpret_cast<IDGetter>(sid)(reinterpret_cast<const void*>(session));NSData*actualData=[NSData dataWithBytes:actual.data() length:actual.size()];NSData*expectedData=[r[@"sessionID"] dataUsingEncoding:NSUTF8StringEncoding];if(!expectedData||![actualData isEqual:expectedData])return unavailable(echo(r),@"session-mismatch");
 uintptr_t ctx=reinterpret_cast<uintptr_t>(session)+0x1088;const auto&ctxURI=*reinterpret_cast<const std::string*>(ctx);NSData*ctxData=[NSData dataWithBytes:ctxURI.data() length:ctxURI.size()];NSData*wantCtx=[r[@"contextURI"] dataUsingEncoding:NSUTF8StringEncoding];if(!wantCtx||![ctxData isEqual:wantCtx])return unavailable(echo(r),@"context-mismatch");
 uintptr_t getter=i.address(kMetadataGetter);if(!i.contains(getter,sizeof(kMetadataPrologue),true)||std::memcmp(reinterpret_cast<const void*>(getter),kMetadataPrologue,sizeof(kMetadataPrologue)))return unavailable(echo(r),@"metadata-getter-mismatch");
 uintptr_t catalog=i.address(kCatalog);if(!i.contains(catalog,4,true))return unavailable(echo(r),@"catalog-lookup-mismatch");Track key;NSData*uri=[r[@"trackURI"] dataUsingEncoding:NSUTF8StringEncoding],*uid=[r[@"trackUID"] dataUsingEncoding:NSUTF8StringEncoding];if(!uri||!uid||uri.length>1024||uid.length>1024)return unavailable(echo(r),@"track-identity-invalid");key.uri.assign(static_cast<const char*>(uri.bytes),uri.length);key.uid.assign(static_cast<const char*>(uid.bytes),uid.length);
 const void*context=reinterpret_cast<const void*>(ctx);const Track*record=reinterpret_cast<Lookup>(catalog)(context,&key);
 if(record&&(record->uri!=key.uri||record->uid!=key.uid)){
  NSDictionary*evidence=@{@"lookupFound":@YES,@"requestedURIMatches":@(record->uri==key.uri),
   @"requestedUIDMatches":@(record->uid==key.uid),
   @"currentControllerFallback":SGAutoDJCurrentControllerFallbackEvidence(
    currentControllerFallback,hasHeldWork,cleanupFallback,false,gate_occurrence_draft::CurrentIdentityProof{})};
  NSMutableDictionary*failure=[unavailable(echo(r),@"source-record-mismatch")mutableCopy];
  failure[@"sourceRecordDiagnostic"]=evidence;return [failure copy];
 }
 NSDictionary *currentFallbackEvidence=nil;
 if(!record){
  if(currentControllerFallback&&hasHeldWork){
   uintptr_t controller=0;bool controllerDiscovered=SGAutoDJCurrentRefreshDiscoverHeldController(session,&controller)&&controller;
   gate_occurrence_draft::CurrentIdentityProof proof{};
   if(controllerDiscovered){
    const std::string sid(static_cast<const char*>(expectedData.bytes),expectedData.length);
    const std::string ctxText(static_cast<const char*>(wantCtx.bytes),wantCtx.length);
    const std::string currentURI(key.uri),currentUID(key.uid);
    gate_occurrence_draft::CurrentIdentityBinding binding;binding.session=session;binding.controller=controller;
    binding.sessionID=sid.data();binding.sessionIDBytes=sid.size();binding.expectedContextURI=ctxText.data();binding.expectedContextURIBytes=ctxText.size();
    binding.uri=currentURI.data();binding.uid=currentUID.data();binding.uidBytes=currentUID.size();binding.controlRevision=[r[@"controlEpoch"]unsignedLongLongValue];
    proof=gate_occurrence_draft::proveCurrentIdentity(binding,heldCurrentRead,SGAutoDJControlEpochRead);
   }
   NSDictionary *fallback=SGAutoDJCurrentControllerFallbackEvidence(currentControllerFallback,hasHeldWork,
       cleanupFallback,controllerDiscovered,proof);
   currentFallbackEvidence=fallback;
   NSDictionary *sourceDiagnostic=@{@"lookupFound":@NO,@"requestedURIMatches":@NO,
       @"requestedUIDMatches":@NO,@"currentControllerFallback":fallback};
   if([fallback[@"fallbackEligible"]isEqual:@YES]){
    NSMutableDictionary*out=[echo(r)mutableCopy];out[@"available"]=@YES;out[@"sourceRecordMatches"]=@NO;
    out[@"currentControllerIdentityMatches"]=@YES;out[@"sourceRecordDiagnostic"]=sourceDiagnostic;
    out[@"currentControllerIdentityProof"]=fallback[@"proof"];
    out[@"nativeReadUptime"]=@(NSProcessInfo.processInfo.systemUptime);if(sessionOut)*sessionOut=session;return [out copy];
   }
  }
  if(!cleanupFallback||!gate_occurrence_draft::cleanupCurrentFallbackEligible(cleanupFallback,true,false,false)){
   NSMutableDictionary*failure=[unavailable(echo(r),@"source-record-mismatch")mutableCopy];
   NSMutableDictionary *diagnostic=[@{@"lookupFound":@NO,@"requestedURIMatches":@NO,
       @"requestedUIDMatches":@NO} mutableCopy];
   if(currentControllerFallback||r[@"currentControllerIdentityFallback"])
    diagnostic[@"currentControllerFallback"]=currentFallbackEvidence?:SGAutoDJCurrentControllerFallbackEvidence(
        currentControllerFallback,hasHeldWork,cleanupFallback,false,gate_occurrence_draft::CurrentIdentityProof{});
   failure[@"sourceRecordDiagnostic"]=[diagnostic copy];
   // This branch returns before workState->admit() and before the caller's
   // held-core block. Make that boundary explicit for one evidence-gated retry.
   failure[@"preAdmissionNoWork"]=@YES;
   failure[@"heldCoreWorkAdmitted"]=@NO;
   failure[@"operationInvoked"]=@NO;
   return [failure copy];
  }
  uintptr_t controller=0;if(!SGAutoDJCurrentRefreshDiscoverHeldController(session,&controller)||!controller)
   return unavailable(echo(r),@"cleanup-current-controller-unavailable");
  const std::string sid(static_cast<const char*>(expectedData.bytes),expectedData.length);
  const std::string ctxText(static_cast<const char*>(wantCtx.bytes),wantCtx.length);
  const std::string currentURI(key.uri),currentUID(key.uid);
  gate_occurrence_draft::CurrentIdentityBinding binding;binding.session=session;binding.controller=controller;
  binding.sessionID=sid.data();binding.sessionIDBytes=sid.size();binding.expectedContextURI=ctxText.data();binding.expectedContextURIBytes=ctxText.size();
  binding.uri=currentURI.data();binding.uid=currentUID.data();binding.uidBytes=currentUID.size();binding.controlRevision=[r[@"controlEpoch"]unsignedLongLongValue];
  const auto proof=gate_occurrence_draft::proveCurrentIdentity(binding,heldCurrentRead,SGAutoDJControlEpochRead);
  if(!proof.exact()){
   NSMutableDictionary*failure=[unavailable(echo(r),@"cleanup-current-identity-proof-mismatch")mutableCopy];
   failure[@"cleanupCurrentIdentityProof"]=@{@"controlStable":@(proof.controlStable),@"sessionIDKnown":@(proof.sessionIDKnown),
    @"sessionIDMatches":@(proof.sessionIDMatches),@"contextURIKnown":@(proof.contextURIKnown),@"contextURIMatches":@(proof.contextURIMatches),
    @"currentPresenceKnown":@(proof.currentPresenceKnown),@"currentPresent":@(proof.currentPresent),@"currentURIKnown":@(proof.currentURIKnown),
    @"currentURIMatches":@(proof.currentURIMatches),@"currentUIDKnown":@(proof.currentUIDKnown),@"currentUIDMatches":@(proof.currentUIDMatches),
    @"controllerURIKnown":@(proof.controllerURIKnown),@"controllerURIMatches":@(proof.controllerURIMatches),@"reads":@(proof.reads)};
   return [failure copy];
  }
  NSMutableDictionary*out=[echo(r)mutableCopy];out[@"available"]=@YES;out[@"contextURIMatches"]=@YES;out[@"sourceRecordMatches"]=@NO;
  out[@"cleanupCurrentIdentityFallback"]=@YES;out[@"cleanupCurrentIdentityProof"]=@{@"controlStable":@YES,@"sessionIDMatches":@YES,
   @"contextURIMatches":@YES,@"currentPresenceKnown":@YES,@"currentPresent":@YES,@"currentURIMatches":@YES,
   @"currentUIDMatches":@YES,@"controllerURIMatches":@YES,@"reads":@(proof.reads)};
  if(sessionOut)*sessionOut=session;out[@"nativeReadUptime"]=@(NSProcessInfo.processInfo.systemUptime);return [out copy];
 }
 NSDictionary *flags=SGAutoDJCachedContextReaderFlagsOnHeldContext(context,r[@"contextURI"] ? std::string(static_cast<const char*>(wantCtx.bytes),wantCtx.length) : std::string(),reinterpret_cast<SGAutoDJCachedContextMetadataGetter>(getter),true);
 if(![flags[@"available"]boolValue])return unavailable(echo(r),flags[@"reason"]?:@"cached-context-flags-unavailable");
 NSMutableDictionary*out=[echo(r) mutableCopy];[out addEntriesFromDictionary:flags];out[@"localMode"]=@YES;
 if(sessionOut)*sessionOut=session;
 out[@"nativeReadUptime"]=@(NSProcessInfo.processInfo.systemUptime);return [out copy];
}
}

#if SG_DRIVER
NSDictionary *SGAutoDJCachedContextReaderTestDelegateChain(const void *wrapper,
    const void *machHeader, uintptr_t imageBase) {
    Image testImage;
    testImage.base=imageBase;
    testImage.header=static_cast<const mach_header_64 *>(machHeader);
    testImage.valid=machHeader!=nullptr&&imageBase!=0;
    NSDictionary *result=readOnCore(wrapper,testImage,@{});
    return @{ @"available":result[@"available"]?:@NO,
              @"reason":result[@"reason"]?:@"accepted" };
}
#endif

NSDictionary *SGAutoDJCachedContextReaderFlagsOnHeldContext(const void *context,
    const std::string &expectedContextURI, SGAutoDJCachedContextMetadataGetter getter,
    bool exactSourceRecord) {
    NSMutableDictionary *flags=[@{@"available":@NO,@"contextURIMatches":@NO,
        @"sourceRecordMatches":@(exactSourceRecord)} mutableCopy];
    uintptr_t address=reinterpret_cast<uintptr_t>(context);
    if(!context||address%alignof(std::string)||address>UINTPTR_MAX-0x50||expectedContextURI.empty()||expectedContextURI.size()>1024)
        {flags[@"reason"]=@"cached-context-shape";return [flags copy];}
    const auto &uri=*reinterpret_cast<const std::string*>(context);
    if(uri.size()>1024||uri!=expectedContextURI){flags[@"reason"]=@"context-uri-mismatch";return [flags copy];}
    flags[@"contextURIMatches"]=@YES;
    if(!getter){flags[@"reason"]=@"metadata-getter-mismatch";return [flags copy];}
#if !SG_NUP_INTEGRATION_TESTING
    Image i=image();uintptr_t expectedGetter=i.address(kMetadataGetter);
    if(!i.valid||reinterpret_cast<uintptr_t>(getter)!=expectedGetter||!i.contains(expectedGetter,sizeof(kMetadataPrologue),true)||
       std::memcmp(reinterpret_cast<const void*>(expectedGetter),kMetadataPrologue,sizeof(kMetadataPrologue))){flags[@"reason"]=@"metadata-getter-mismatch";return [flags copy];}
#endif
    if(!exactSourceRecord){flags[@"reason"]=@"source-record-mismatch";return [flags copy];}
    const void *metadata=reinterpret_cast<const uint8_t*>(context)+0x30;
    const std::string onKey="automix.mode_on_tracks",modeKey="automix.mode",autoplayKey="automix.autoplay";
    const std::string *on=getter(metadata,&onKey),*mode=getter(metadata,&modeKey);
    flags[@"available"]=@YES;flags[@"modeOnTracksPresent"]=@(on!=nullptr);flags[@"modeOnTracksTrue"]=@(on&&*on=="true");
    flags[@"modeOnTracksFalse"]=@(on&&*on=="false");flags[@"modeOnTracksValueValid"]=@(!on||*on=="true"||*on=="false");
    flags[@"modePresent"]=@(mode!=nullptr);flags[@"modeAuto"]=@(mode&&*mode=="auto");flags[@"modeNone"]=@(mode&&*mode=="none");
    const auto *autoplay=getter(metadata,&autoplayKey);
    flags[@"autoplayTrue"]=@(autoplay&&*autoplay=="true");
    flags[@"modeMixed"]=@(mode&&*mode=="mixed");flags[@"modeValueValid"]=@(!mode||*mode=="auto"||*mode=="none"||*mode=="mixed");
    return [flags copy];
}

BOOL SGAutoDJCachedContextReaderStart(void){Image i=image();return install(i);}
id SGAutoDJCachedContextReaderCachedScope(void){os_unfair_lock_lock(&cacheLock);id value=cachedScope;os_unfair_lock_unlock(&cacheLock);return value;}
id SGAutoDJCachedContextReaderCachedAdapter(void){os_unfair_lock_lock(&cacheLock);id value=cachedAdapter;os_unfair_lock_unlock(&cacheLock);return value;}
static void SGAutoDJCachedContextReaderSubmit(NSDictionary*request,SGAutoDJCachedContextHeldCoreWork work,SGAutoDJCachedContextReadCompletion completion){
 if(!completion)return;
 NSDictionary *r=[request isKindOfClass:NSDictionary.class]?[request copy]:@{};
 NSDictionary *base=echo(r);
 if(!NSThread.isMainThread){dispatch_async(dispatch_get_main_queue(),^{SGAutoDJCachedContextReaderSubmit(r,work,completion);});return;}
 uint64_t epoch=0,generation=0;double deadline=0;
 if(!image().valid||!validRequest(r,epoch,generation,deadline)){
  completion(unavailable(base,@"request-version-epoch-or-deadline-invalid"));return;
 }
 const bool cleanupFallback=cleanupFallbackRequested(r);
 if(r[@"cleanupCurrentIdentityFallback"]&&!cleanupFallback){completion(unavailable(base,@"cleanup-fallback-flag-invalid"));return;}
 if(cleanupFallback&&!work){completion(unavailable(base,@"cleanup-fallback-requires-held-core-work"));return;}
 const bool currentControllerFallback=currentControllerFallbackRequested(r);
 if(r[@"currentControllerIdentityFallback"]&&!currentControllerFallback){completion(unavailable(base,@"current-controller-fallback-flag-invalid"));return;}
 if(currentControllerFallback&&(!work||cleanupFallback)){completion(unavailable(base,@"current-controller-fallback-requires-non-cleanup-held-work"));return;}
 // 0 queued, 1 synchronous Core consumer admitted, 2 complete, 3 timed out
 // before admission, 4 timed out after admission (native outcome is unknown).
 auto workState=std::make_shared<sg_autodj_held_core_work::State>();
 auto completionSent=std::make_shared<std::atomic_bool>(false);
 void (^deliver)(NSDictionary *)=^(NSDictionary *candidate){
  if(completionSent->exchange(true,std::memory_order_acq_rel))return;
  NSDictionary *answer=[candidate isKindOfClass:NSDictionary.class]?[candidate copy]:@{};
  dispatch_async(dispatch_get_main_queue(),^{
   uint64_t currentEpoch=0,currentGeneration=0;double currentDeadline=0;
   if(!validRequest(r,currentEpoch,currentGeneration,currentDeadline)){
    completion(SGAutoDJCachedContextReaderHandoffFailure(base,answer,@"stale-control-or-deadline"));return;
   }
   for(NSString *key in @[@"sessionID",@"contextURI",@"trackURI",@"trackUID",@"controlEpoch",@"generation"])
    if(![answer[key]isEqual:r[key]]){completion(SGAutoDJCachedContextReaderHandoffFailure(base,answer,@"identity-or-generation-mismatch"));return;}
   completion(answer);
  });
 };
 void (^finish)(NSDictionary *)=^(NSDictionary *candidate){
  if(workState->finish())deliver(candidate);
 };
 const double now=NSProcessInfo.processInfo.systemUptime;
 int64_t timeoutNanos=static_cast<int64_t>(MAX(0,deadline-now)*NSEC_PER_SEC);
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,timeoutNanos),dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
  const auto timeout=workState->timeout();
  if(timeout==sg_autodj_held_core_work::Timeout::BeforeAdmission)deliver(unavailable(base,@"core-scheduler-timeout-before-admission"));
  else if(timeout==sg_autodj_held_core_work::Timeout::AfterAdmission){
   NSMutableDictionary *unknown=[unavailable(base,@"held-core-work-timeout-outcome-unknown")mutableCopy];
   unknown[@"heldCoreWorkAdmitted"]=@YES;unknown[@"acceptanceUnknown"]=@YES;unknown[@"retryAllowed"]=@NO;deliver([unknown copy]);
  } else return;
 });
 Image i=image();
 if(!install(i)){finish(unavailable(base,@"native-image-or-scope-getter-unverified"));return;}
 id scope,adapter;os_unfair_lock_lock(&cacheLock);scope=cachedScope;adapter=cachedAdapter;os_unfair_lock_unlock(&cacheLock);
 if(!scope||!adapter){finish(unavailable(base,@"awaiting-native-scope-getter"));return;}
 if(!method(scope,@selector(scheduler),kSchedulerGetter,i)){finish(unavailable(base,@"scope-scheduler-getter-mismatch"));return;}
 id<SGAutoDJCoreScheduler>scheduler=[scope scheduler];
 if(!method(scheduler,@selector(postBlock:),kPostBlock,i)||!method(scheduler,@selector(isOnSameThread),kSameThread,i)){
  finish(unavailable(base,@"core-scheduler-unverified"));return;
 }
 @try {
  [scheduler postBlock:^{
   NSDictionary *answer=@{};
   if(![scheduler isOnSameThread])answer=unavailable(base,@"not-on-core-thread");
   else if(NSProcessInfo.processInfo.systemUptime>deadline||SGAutoDJControlEpochRead()!=epoch)answer=unavailable(base,@"stale-control-or-deadline");
   else if(!method(adapter,@selector(localPlaybackView),kWeakGetter,i))answer=unavailable(base,@"weak-getter-mismatch");
   else {
    auto weak=[adapter localPlaybackView];auto owner=weak.lock();
    if(!owner)answer=unavailable(base,@"native-owner-expired");
    else {
     const uintptr_t interface=reinterpret_cast<uintptr_t>(owner.get());
     answer=SGAutoDJCachedContextReaderWithHeldOwner(owner,[&](const void *held)->NSDictionary*{
      uintptr_t secondary=0;if(!interface||interface<8)return unavailable(base,@"invalid-wrapper-owner");
      std::memcpy(&secondary,held,8);if(secondary!=i.address(kSecondary))return unavailable(base,@"secondary-vtable-mismatch");
      const uintptr_t wrapperAddress=interface-8;uintptr_t primary=0;
      std::memcpy(&primary,reinterpret_cast<const void*>(wrapperAddress),8);
      if(primary!=i.address(kPrimary))return unavailable(base,@"primary-vtable-mismatch");
      uintptr_t session=0;NSDictionary *read=readOnCore(reinterpret_cast<const void*>(wrapperAddress),i,r,&session,cleanupFallback,currentControllerFallback,work!=nil);
      if(!work||![read[@"available"]isEqual:@YES])return read;
      // The asynchronous deadline may have fired while this task was queued.
      // Never begin consumer work after timeout, deadline, or control change.
      if(NSProcessInfo.processInfo.systemUptime>=deadline||SGAutoDJControlEpochRead()!=epoch)
       return unavailable(base,@"held-core-work-expired-before-admission");
      if(!workState->admit())
       return unavailable(base,@"held-core-work-timeout-before-admission");
      // Recheck after the admission CAS so the native consumer does not begin
      // with a control epoch that changed concurrently with admission.
      if(NSProcessInfo.processInfo.systemUptime>=deadline||SGAutoDJControlEpochRead()!=epoch){
       workState->finish();return unavailable(base,@"held-core-work-expired-after-admission-before-call");
      }
      NSDictionary *extra=nil;
      @try { try { extra=work(wrapperAddress,session); }
       catch(...){NSMutableDictionary *unknown=[unavailable(base,@"held-core-work-exception-outcome-unknown")mutableCopy];unknown[@"heldCoreWorkAdmitted"]=@YES;unknown[@"acceptanceUnknown"]=@YES;unknown[@"retryAllowed"]=@NO;return [unknown copy];}
       if(![extra isKindOfClass:NSDictionary.class]){NSMutableDictionary *unknown=[unavailable(base,@"held-core-work-returned-no-result-outcome-unknown")mutableCopy];unknown[@"heldCoreWorkAdmitted"]=@YES;unknown[@"acceptanceUnknown"]=@YES;unknown[@"retryAllowed"]=@NO;return [unknown copy];}
       NSMutableDictionary *merged=[read mutableCopy];merged[@"heldCoreWork"]=extra;return [merged copy];
      } @catch(NSException *exception){NSMutableDictionary *unknown=[unavailable(base,@"held-core-work-exception-outcome-unknown")mutableCopy];unknown[@"heldCoreWorkAdmitted"]=@YES;unknown[@"acceptanceUnknown"]=@YES;unknown[@"retryAllowed"]=@NO;return [unknown copy];}
     });
     // Finish on Core, before Main queue latency can turn a completed operation
     // into a spurious in-flight timeout. A timeout that already won remains
     // authoritative. Retain the same owner through the Main handoff either way.
     const bool completedBeforeTimeout=workState->finish();
     dispatch_async(dispatch_get_main_queue(),^{
      if(!completedBeforeTimeout)return;
      if(reinterpret_cast<uintptr_t>(owner.get())!=interface)deliver(SGAutoDJCachedContextReaderHandoffFailure(base,answer,@"held-owner-changed"));
      else deliver(answer);
     });
     return;
    }
   }
   finish(answer);
  }];
 } @catch(NSException *exception) { finish(unavailable(base,@"core-scheduler-post-exception")); }
}
void SGAutoDJCachedContextReaderRead(NSDictionary*request,SGAutoDJCachedContextReadCompletion completion){
 SGAutoDJCachedContextReaderSubmit(request,nil,completion);
}
void SGAutoDJCachedContextReaderPerform(NSDictionary*request,SGAutoDJCachedContextHeldCoreWork work,SGAutoDJCachedContextReadCompletion completion){
 if(!work){if(completion){NSDictionary *answer=unavailable(echo([request isKindOfClass:NSDictionary.class]?request:@{}),@"held-core-work-missing");dispatch_async(dispatch_get_main_queue(),^{completion(answer);});}return;}
 SGAutoDJCachedContextReaderSubmit(request,work,completion);
}
