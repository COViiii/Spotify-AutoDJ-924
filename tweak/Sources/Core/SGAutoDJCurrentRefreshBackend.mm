#import "SGAutoDJCurrentRefreshBackend.h"
#include "SGAutoDJImageProfile.hpp"
#include "SGAutoDJMachOImageRange.hpp"
#include "SGAutoDJControllerWitness.hpp"
#include "SGAutoDJCurrentRefreshReceipt.hpp"
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <cstring>
#include <limits>
#include <initializer_list>
#include <map>
#include <set>
#include <memory>
#include <atomic>
#include <mach/mach.h>
#include "SGAutoDJControlEpoch.h"
#include "SGAutoDJCatalogueRecommendation.h"
#include "SGAutoDJCurrentRecipeRefreshJob.hpp"
#include "SGAutoDJCurrentRefreshGuard.hpp"
#include "SGAutoDJLiveCurrentRecipe.hpp"
#include "SGAutoDJNativeDefaultSpeedWitness.hpp"
#if SG_DRIVER
#include "../Diagnostics/SGNativeCalculationScopeInstall.h"
#endif


namespace {
constexpr uintptr_t kBase=0x100000000;
struct RefreshAddresses {
 uintptr_t publisher, controller, sessionTable;
 uintptr_t controllerUpdate38, controllerSourceC0, controllerConfig88;
 uintptr_t sessionSlotB8, sessionSlotC0;
 uint32_t sessionSlotC0Code[3];
 uintptr_t metadataGetter, publisherUpdate38, publisherViewAndCall;
 uintptr_t parseAudio, destroyAudio, buildOrCopySource, destroySource;
 uintptr_t metadataCreate, metadataMove, metadataDestroy;
 uint32_t publisherViewWords[13];
};
constexpr RefreshAddresses kRefresh9190 = {
 0x10CA899F8, 0x10CA41820, 0x10CA518E0,
 0x103AEFD7C, 0x102200B14, 0x10697FC20,
 0x1082FFD3C, 0x100E5AA7C,
 {0x52821108, 0x8B080000, 0xD65F03C0},
 0x10715ECE4, 0x102C019FC, 0x102C01AA0,
 0x10354FB34, 0x1040235D4, 0x107D8471C, 0x1046954FC,
 0, 0, 0,
 {0xF94003E8,0x9136E109,0x9113010A,0xA902ABE9,0xB9003BF9,0x9137A108,0xA9042BE8,0xB90053FF,0x95BB8C0A,0xF9401D08,0x910003E1,0xD63F0100,0x910042C0}
};
constexpr RefreshAddresses kRefresh924 = {
 0x10DDB49A8, 0x10DD4ECC8, 0x10DD5CE58,
 0x1080E4768, 0x107534E94, 0x1059594A4,
 0x109019D04, 0x10908E7AC,
 {0x52822A08, 0x8B080000, 0xD65F03C0},
 0x1007ACF44, 0x106BC4B44, 0x106BC4BE8,
 0x10807B700, 0x10585C820, 0x106AE9D74, 0x1007D82B4,
 0x105D7AE44, 0x108D0E204, 0x1059AF5E8,
 {0xF94003E8,0x913A0109,0x9113010A,0xA902ABE9,0xB9003BF9,0x913AC108,0xA9042BE8,0xB90053FF,0x94FB2B79,0xF9401D08,0x910003E1,0xD63F0100,0x910042C0}
};
bool canonicalTrackURI(const std::string&uri){if(uri.size()!=36||uri.compare(0,14,"spotify:track:"))return false;for(size_t i=14;i<36;++i){const unsigned char c=uri[i];if(!((c>='0'&&c<='9')||(c>='A'&&c<='Z')||(c>='a'&&c<='z')))return false;}return true;}
uintptr_t unwrapCalculator(uintptr_t table,uintptr_t entry){
#if SG_DRIVER
 return SGNativeCalculationScopeUnwrapCalculator(table,entry);
#else
 (void)table;
 return entry;
#endif
}
struct Image {
 uintptr_t base=0;const mach_header_64*header=nullptr;bool valid=false,verified=false,is924=false;
 uint8_t uuid[16]={};
 const RefreshAddresses &addr()const{return is924 ? kRefresh924 : kRefresh9190;}
 sg_autodj_profile::SessionLayout layout()const{return sg_autodj_profile::sessionLayout(is924);}
 uintptr_t address(uintptr_t preferred)const{return base+preferred-kBase;}
 bool contains(uintptr_t p,size_t n,bool executable=false)const{
  if(!valid||!header||!n||p>UINTPTR_MAX-n)return false;
  const uint8_t*b=reinterpret_cast<const uint8_t*>(header+1);size_t rem=header->sizeofcmds;
  for(uint32_t i=0;i<header->ncmds;++i){if(rem<sizeof(load_command))return false;auto*c=reinterpret_cast<const load_command*>(b);
   if(c->cmdsize<sizeof(load_command)||c->cmdsize>rem)return false;
   if(c->cmd==LC_SEGMENT_64){if(c->cmdsize<sizeof(segment_command_64))return false;auto*s=reinterpret_cast<const segment_command_64*>(b);
    if(s->vmaddr<kBase){if(!sg_autodj_macho_range::isPageZero(s->vmaddr,s->segname,s->initprot))return false;}
    else if(sg_autodj_macho_range::contains(base,kBase,s->vmaddr,s->vmsize,s->initprot,p,n,executable))return true;}
   b+=c->cmdsize;rem-=c->cmdsize;
  }return false;
 }
};
Image currentImage(){Image out;auto*h=_dyld_get_image_header(0);if(!h||h->magic!=MH_MAGIC_64||h->ncmds>512||h->sizeofcmds>65536)return out;
 out.header=reinterpret_cast<const mach_header_64*>(h);out.base=reinterpret_cast<uintptr_t>(h);
 const uint8_t*p=reinterpret_cast<const uint8_t*>(out.header+1);size_t rem=h->sizeofcmds;sg_autodj_profile::Kind kind=sg_autodj_profile::Kind::Unknown;bool text=false;
 for(uint32_t i=0;i<h->ncmds;++i){if(rem<sizeof(load_command))return Image{};auto*c=reinterpret_cast<const load_command*>(p);
  if(c->cmdsize<sizeof(load_command)||c->cmdsize>rem)return Image{};
  if(c->cmd==LC_UUID){if(c->cmdsize<sizeof(uuid_command))return Image{};const auto*u=reinterpret_cast<const uuid_command*>(p)->uuid;kind=sg_autodj_profile::kindForUUID(u);if(kind!=sg_autodj_profile::Kind::Unknown)std::memcpy(out.uuid,u,16);}
  if(c->cmd==LC_SEGMENT_64){if(c->cmdsize<sizeof(segment_command_64))return Image{};auto*s=reinterpret_cast<const segment_command_64*>(p);
   if(!std::strncmp(s->segname,"__TEXT",16)){if(s->vmaddr!=kBase)return Image{};text=true;}}
  p+=c->cmdsize;rem-=c->cmdsize;
 }out.is924=(kind==sg_autodj_profile::Kind::Spotify924);out.valid=(kind!=sg_autodj_profile::Kind::Unknown)&&text;out.verified=out.valid;return out;
}
struct ControllerReadScope{const Image*image;uintptr_t controller;};
bool controllerRead(uintptr_t address,void*output,size_t count,void*opaque)noexcept{
 if(!opaque||!output||!count||count>8)return false;const auto&s=*static_cast<const ControllerReadScope*>(opaque);
 if(!s.image||!s.image->valid||!s.controller||address>UINTPTR_MAX-count)return false;
 const auto &ad=s.image->addr();
 const uintptr_t offsets[]={0,0x478,0x508,0x570,0x5D8,0x68F,0x680,0x6A7,0x698,0x6AB,0x6AC};
 const size_t sizes[]={8,1,4,4,4,1,8,1,8,1,1};bool allowed=false;
 if(s.controller<=UINTPTR_MAX-0x6A8)for(size_t i=0;i<sizeof(offsets)/sizeof(offsets[0]);++i)
  if(address==s.controller+offsets[i]&&count==sizes[i])allowed=true;
 const uintptr_t table=s.image->address(ad.controller);
 for(uintptr_t offset:{uintptr_t(0x38),uintptr_t(0xC0),uintptr_t(0x88)})
  if(address==table+offset&&count==8&&s.image->contains(address,count,false))allowed=true;
 for(uintptr_t entry:{ad.controllerUpdate38,ad.controllerSourceC0,ad.controllerConfig88})
  if(address==s.image->address(entry)&&count==8&&s.image->contains(address,count,true))allowed=true;
 if(!allowed)return false;std::memcpy(output,reinterpret_cast<const void*>(address),count);
 // Same known diagnostic-wrapper normalization as the existing provenance
 // reader and refreshLayout. Arbitrary replacement entries still fail proof.
 if(count==8&&(address==table+0x38||address==table+0xC0)){
  uintptr_t entry=0;std::memcpy(&entry,output,8);entry=unwrapCalculator(table,entry);std::memcpy(output,&entry,8);
 }
 return true;
}
bool controllerUsable(const Image&i,uintptr_t controller){
 sg_controller_witness::Proof p;p.imageBase=i.base;std::memcpy(p.uuid,i.uuid,sizeof(i.uuid));p.coreOwnerHeld=true;p.expectedSessionMatches=true;
 ControllerReadScope scope{&i,controller};return sg_controller_witness::capture(p,controller,controllerRead,&scope).identityVerified;
}
bool nativeChild(uintptr_t child,const Image&i,uintptr_t&table){
 if(!child||child%alignof(uintptr_t)||child>UINTPTR_MAX-8)return false;
 std::memcpy(&table,reinterpret_cast<const void*>(child),8);
 if(table%alignof(uintptr_t)||!i.contains(table,0xA8,false))return false;
 uintptr_t name=0,reconcile=0,update=0;
 std::memcpy(&name,reinterpret_cast<const void*>(table+0x10),8);
 std::memcpy(&reconcile,reinterpret_cast<const void*>(table+0x20),8);
 std::memcpy(&update,reinterpret_cast<const void*>(table+0xA0),8);
 return !(name%4)&&!(reconcile%4)&&!(update%4)&&i.contains(name,4,true)&&i.contains(reconcile,4,true)&&i.contains(update,4,true);
}

// The caller has already entered the reader's exact held-owner Core callback.
// The existing independent guard re-reads session/source/controller state and
// current/next ordered maps immediately before the unchanged native C0 call.
#include "SGAutoDJCurrentRefreshTypes.inc"
struct ProbeInput { std::shared_ptr<CurrentRefreshJob> currentRefreshJob; };
#include "SGAutoDJCurrentRefreshCore.inc"

bool backendText(id value,size_t cap,std::string&out,bool allowEmpty=false){
 if(![value isKindOfClass:NSString.class]||[value length]>cap||(!allowEmpty&&![value length]))return false;
 NSData*d=[value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];if(!d||d.length>cap||(d.length&&std::memchr(d.bytes,0,d.length)))return false;
 if(d.length)out.assign((const char*)d.bytes,d.length);else out.clear();return true;
}
bool backendMap(id value,RefreshMap&out){
 if(![value isKindOfClass:NSDictionary.class]||[value count]>4096)return false;size_t total=0;
 for(id key in value){std::string k,v;if(!backendText(key,1024,k)||!backendText(value[key],65536,v,true)||k.size()+v.size()>2*1024*1024-total)return false;
  total+=k.size()+v.size();if(!out.emplace(std::move(k),std::move(v)).second)return false;}return true;
}
bool backendDurationProof(NSDictionary*c,double now){
 NSDictionary*b=c[@"sourceBounds"];NSDictionary*i=b[@"identity"];
 const bool resolvedPlaylist=[b[@"proof"] isEqual:@"TRACK_V4+resolved-ordered-current-duration"];
 if(![b isKindOfClass:NSDictionary.class]||![i isKindOfClass:NSDictionary.class]||
    (!resolvedPlaylist&&![b[@"proof"] isEqual:@"TRACK_V4=10.duration7.sint32-ms"])||
    ![b[@"token"] isKindOfClass:NSString.class]||![[[NSUUID alloc]initWithUUIDString:b[@"token"]].UUIDString isEqual:b[@"token"]])return false;
 for(NSString*k in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"nextURI",@"nextUID",@"controlRevision"])
  if(![i[k] isEqual:c[k]])return false;
 NSNumber*issued=b[@"issuedAt"],*expires=b[@"expiresAt"],*a=b[@"outgoingSeconds"],*z=b[@"incomingSeconds"];
 if(![issued isKindOfClass:NSNumber.class]||![expires isKindOfClass:NSNumber.class]||![a isKindOfClass:NSNumber.class]||![z isKindOfClass:NSNumber.class])return false;
 if(resolvedPlaylist){
  uint64_t duration=0;
  NSString *wire=c[@"metadata"][@"duration"];
  NSNumber *catalogue=b[@"catalogueOutgoingSeconds"];
  if(SGAutoDJContextKindForURI(c[@"contextURI"])!=SGAutoDJContextPlaylist||
     ![wire isKindOfClass:NSString.class]||wire.length==0||wire.length>8||
     ![catalogue isKindOfClass:NSNumber.class]||!std::isfinite(catalogue.doubleValue)||
     catalogue.doubleValue<1||catalogue.doubleValue>=a.doubleValue)return false;
  for(NSUInteger index=0;index<wire.length;++index){
   const unichar digit=[wire characterAtIndex:index];
   if(digit<'0'||digit>'9')return false;
   duration=duration*10+(digit-'0');
  }
  if(!duration||duration/1000.!=a.doubleValue)return false;
 }
 return std::isfinite(now)&&std::isfinite(issued.doubleValue)&&std::isfinite(expires.doubleValue)&&std::isfinite(a.doubleValue)&&std::isfinite(z.doubleValue)&&
  now>=issued.doubleValue&&now<expires.doubleValue&&expires.doubleValue-issued.doubleValue<=30&&a.doubleValue>=1&&a.doubleValue<=86400&&z.doubleValue>=1&&z.doubleValue<=86400;
}
std::shared_ptr<const CurrentRefreshCandidate> backendCandidate(NSDictionary*raw){
 if(![raw isKindOfClass:NSDictionary.class])return nullptr;
 double now=NSProcessInfo.processInfo.systemUptime,captured=[raw[@"capturedAt"]doubleValue],expires=[raw[@"admissionExpiresAt"]doubleValue];
 if(!sg_current_refresh_job::windowOpen(now,captured,expires))return nullptr;
 id restorationValue=raw[@"restoration"],enabled=raw[@"enabled"],controlChangeValue=raw[@"controlChangeCleanup"],sourceEndValue=raw[@"sourceEndProofOnly"];
 if(![restorationValue isKindOfClass:NSNumber.class]||CFGetTypeID((__bridge CFTypeRef)restorationValue)!=CFBooleanGetTypeID()||
    ![enabled isKindOfClass:NSNumber.class]||CFGetTypeID((__bridge CFTypeRef)enabled)!=CFBooleanGetTypeID())return nullptr;
 const bool restoration=[restorationValue boolValue],masterEnabled=[enabled boolValue];
 bool controlChangeCleanup=false;
 if(controlChangeValue){if(![controlChangeValue isKindOfClass:NSNumber.class]||
    CFGetTypeID((__bridge CFTypeRef)controlChangeValue)!=CFBooleanGetTypeID())return nullptr;
  controlChangeCleanup=[controlChangeValue boolValue];}
 bool sourceEndProofOnly=false;
 if(sourceEndValue){if(![sourceEndValue isKindOfClass:NSNumber.class]||
    CFGetTypeID((__bridge CFTypeRef)sourceEndValue)!=CFBooleanGetTypeID())return nullptr;
  sourceEndProofOnly=[sourceEndValue boolValue];}
 if(!restoration&& (controlChangeValue||sourceEndValue))return nullptr;
 auto c=std::make_shared<CurrentRefreshCandidate>();c->capturedAt=captured;c->admissionExpiresAt=expires;
 c->restoration=restoration;c->enabled=masterEnabled;c->controlChangeCleanup=controlChangeCleanup;c->sourceEndProofOnly=sourceEndProofOnly;
#if SG_DRIVER
 id consumedValue=raw[@"consumedModeExperiment"];
 if(consumedValue){if(![consumedValue isKindOfClass:NSNumber.class]||CFGetTypeID((__bridge CFTypeRef)consumedValue)!=CFBooleanGetTypeID())return nullptr;
  c->consumedModeExperiment=[consumedValue boolValue];}
#else
 if(raw[@"consumedModeExperiment"])return nullptr;
#endif
 id revision=raw[@"controlRevision"];
 if(![revision isKindOfClass:NSNumber.class]||CFGetTypeID((__bridge CFTypeRef)revision)==CFBooleanGetTypeID())return nullptr;
 const char*revisionType=[revision objCType];
 if(!revisionType||!std::strchr("QILqil",revisionType[0])||revisionType[1]||
    (std::strchr("qil",revisionType[0])&&[revision longLongValue]<0))return nullptr;
 c->control=[revision unsignedLongLongValue];
 if(!c->control||!backendText(raw[@"sessionID"],1024,c->sid)||!backendText(raw[@"contextURI"],1024,c->context)||
    !backendText(raw[@"playbackID"],1024,c->playback)||!backendText(raw[@"uri"],1024,c->uri)||!canonicalTrackURI(c->uri)||
    !backendText(raw[@"uid"],1024,c->uid)||!backendMap(raw[@"metadata"],c->metadata)||c->metadata.count("vitrine.autodj.transaction"))return nullptr;
 if(restoration){
  if(!refreshReceiptIdentityFromDictionary(raw[@"nativeReceipt"],c->nativeReceipt)||
     !currentRefreshAdmissionShape(true,c->enabled,c->controlChangeCleanup,c->sourceEndProofOnly,c->nativeReceipt.controlRevision,c->control)||
     !SGAutoDJControlEpochRead()||SGAutoDJControlEpochRead()!=c->control)return nullptr;
  return c;
 }
 if(!currentRefreshAdmissionShape(false,c->enabled,false,false,0,c->control))return nullptr;
 // Optional evidence for classifying a read-only refusal. Never gate a
 // publication on whether this observation operand was supplied.
 backendText(raw[@"observedBaselineRecipe"],4096,c->baselineRecipe);
 if(raw[@"nativeReceipt"])return nullptr; // New receipts originate on held Core.
 if(!backendDurationProof(raw,now))return nullptr;
 NSNumber*qgen=raw[@"canonicalIncomingQueueGeneration"],*qtime=raw[@"canonicalIncomingQueueReceivedAt"];
 if(![qgen isKindOfClass:NSNumber.class]||qgen.unsignedLongLongValue==0||![qtime isKindOfClass:NSNumber.class]||
    !std::isfinite(qtime.doubleValue)||now<qtime.doubleValue||now-qtime.doubleValue>1)return nullptr;
 c->canonicalIncomingQueueGeneration=qgen.unsignedLongLongValue;c->canonicalIncomingQueueReceivedAt=qtime.doubleValue;
 c->admissionExpiresAt=std::min(expires,qtime.doubleValue+1);
 if(!backendText(raw[@"nextURI"],1024,c->nextURI)||!canonicalTrackURI(c->nextURI)||
    !backendText(raw[@"nextUID"],1024,c->nextUID)||!backendMap(raw[@"nextMetadata"],c->nextMetadata)||
    !backendText(raw[@"recipe"],4096,c->recipe)||c->nextMetadata.count("vitrine.autodj.transaction"))return nullptr;
 const auto nextMode=c->nextMetadata.find("automix.mode");
 id catalogueAuto=raw[@"catalogueIncomingAlreadyAuto"], manualAuto=raw[@"manualIncomingAlreadyAuto"];
 id manualReturn=raw[@"manualReturnIncomingAlreadyAuto"], recommendation=raw[@"catalogueRecommendationIncomingAlreadyAuto"];
 if(raw[@"recommendationSeedTrack"]&&
    (!manualReturn||!backendText(raw[@"recommendationSeedTrack"],36,c->recommendationSeedTrack)||
     !canonicalTrackURI(c->recommendationSeedTrack)))return nullptr;
 if(catalogueAuto||manualAuto||manualReturn||recommendation){
  if(((catalogueAuto!=nil)+(manualAuto!=nil)+(manualReturn!=nil)+(recommendation!=nil))!=1||
     ![(catalogueAuto?:manualAuto?:manualReturn?:recommendation) isEqual:@YES]||
     nextMode==c->nextMetadata.end()||nextMode->second!="auto")return nullptr;
  auto kind=SGAutoDJContextKindBytes(c->context.data(),c->context.size());
  if(recommendation){
   if(!refreshCatalogueRecommendationMatches(*c,c->nextMetadata))return nullptr;
   c->catalogueRecommendationIncomingAlreadyAuto=true;
  }else if(manualReturn){
   if(kind==SGAutoDJContextUnsupported||!refreshManualReturnMatches(*c,c->nextMetadata))return nullptr;
   c->manualReturnIncomingAlreadyAuto=true;
  }else if(manualAuto){
   if(kind==SGAutoDJContextUnsupported||!refreshExplicitManualMarker(c->nextMetadata))return nullptr;
   c->manualIncomingAlreadyAuto=true;
  }else{
   if(!SGAutoDJContextIsCatalogue(kind))return nullptr;
   c->catalogueIncomingAlreadyAuto=true;
  }
 }else if(nextMode!=c->nextMetadata.end())return nullptr;
 auto recipe=c->metadata.find("automix.auto_transition_recipe");id bytes=raw[@"recipeUTF8"];
 if(recipe==c->metadata.end()||recipe->second!=c->recipe||![bytes isKindOfClass:NSData.class]||[bytes length]!=c->recipe.size()||std::memcmp([bytes bytes],c->recipe.data(),c->recipe.size()))return nullptr;
#if SG_DRIVER
 auto mode=c->metadata.find("automix.mode");
 if(c->consumedModeExperiment&&(mode!=c->metadata.end()||c->metadata.count("vitrine.autodj.transaction")))return nullptr;
#endif
 return c;
}
#if SG_DRIVER
NSDictionary *observeHeldCurrentMap(const Image&image,uintptr_t session,uintptr_t controller,
                                    const CurrentRefreshCandidate&c){
 using namespace sg_current_refresh_draft;
 OwnerProof p;p.session=session;p.controller=controller;p.nativeImageVerified=image.verified;
 p.originalC0Verified=false;p.onCore=true;p.ownerHeld=true;p.sid=c.sid.data();p.sidBytes=c.sid.size();
 p.contextURI=c.context.data();p.contextBytes=c.context.size();p.currentURI=c.uri.data();p.currentURIBytes=c.uri.size();
 p.currentUID=c.uid.data();p.currentUIDBytes=c.uid.size();p.controlRevision=c.control;
 Expected expected;expected.liveRecipe=refreshField(c.metadata,"automix.auto_transition_recipe");
 expected.liveMode=refreshField(c.metadata,"automix.mode");expected.liveSpeed=refreshField(c.metadata,"item.speed");
 const Evidence e=Capture(p,expected,Action::Observe,refreshVM,SGAutoDJControlEpochRead);
 NSMutableDictionary*d=[@{@"readOnly":@YES,@"ownerIdentityQualified":@(e.observationOwnerQualified),
     @"sessionCurrentMatches":@(e.currentMatches),@"cachedControllerURIMatches":@(e.cachedURIMatches),
     @"controlMatches":@(e.controlMatches),@"nativeCallInvoked":@NO,@"nativeReceiptApplied":@NO,
     @"nativeAttempts":@0,@"nativeCompletions":@0,@"nativeMapReadable":@NO,
     @"sessionID":[NSString stringWithUTF8String:c.sid.c_str()]?:@"",
     @"contextURI":[NSString stringWithUTF8String:c.context.c_str()]?:@"",
     @"playbackID":[NSString stringWithUTF8String:c.playback.c_str()]?:@"",
     @"uri":[NSString stringWithUTF8String:c.uri.c_str()]?:@"",
     @"uid":[NSString stringWithUTF8String:c.uid.c_str()]?:@"",
     @"nextURI":[NSString stringWithUTF8String:c.nextURI.c_str()]?:@"",
     @"nextUID":[NSString stringWithUTF8String:c.nextUID.c_str()]?:@"",
     @"controlRevision":@(c.control),@"orderedQueueGeneration":@(c.canonicalIncomingQueueGeneration),
     @"orderedQueueReceivedAt":@(c.canonicalIncomingQueueReceivedAt)} mutableCopy];
 if(!e.observationOwnerQualified)return [d copy];
 RefreshMap native;if(!refreshCopyNativeMap(e.actualSource,native))return [d copy];
 auto mode=native.find("automix.mode"),recipe=native.find("automix.auto_transition_recipe");
 d[@"nativeMapReadable"]=@YES;d[@"modePresent"]=@(mode!=native.end());
 if(mode!=native.end()&&mode->second.size()<=128)
  d[@"modeValue"]=[[NSString alloc]initWithBytes:mode->second.data() length:mode->second.size() encoding:NSUTF8StringEncoding]?:@"(invalid-utf8)";
 d[@"recipePresent"]=@(recipe!=native.end());
 d[@"recipeMatchesCandidate"]=@(recipe!=native.end()&&recipe->second==c.recipe);
 d[@"noncePresent"]=@(native.count("vitrine.autodj.transaction")!=0);
 d[@"metadataFieldCount"]=@(native.size());return [d copy];
}
#endif
NSDictionary *backendResult(NSDictionary*answer){
 NSMutableDictionary*r=[answer mutableCopy];r[@"diagnosticOnly"]=@NO;
 r[@"rendererVerified"]=@NO;r[@"observedNativeSelectedUIDBound"]=@NO;
 if(r[@"cleanupOutcome"]){
  // In particular, endedAndNoLongerOwned is read-only and terminal. Do not
  // convert it to retryAllowed:YES merely because C0 was not invoked.
  r[@"invocationKnown"]=@YES;return [r copy];
 }
 if([r[@"acceptanceUnknown"]isEqual:@YES]){r[@"retryAllowed"]=@NO;}
 else if(![r[@"invoked"]boolValue]){r[@"invocationKnown"]=@NO;r[@"acceptanceUnknown"]=@NO;r[@"retryAllowed"]=@YES;}
 else if(![r[@"originalNativeRefreshCompleted"]boolValue]){r[@"invocationKnown"]=@YES;r[@"acceptanceUnknown"]=@YES;r[@"retryAllowed"]=@NO;}
 else{r[@"invocationKnown"]=@YES;r[@"acceptanceUnknown"]=@NO;r[@"retryAllowed"]=@NO;}
 return [r copy];
}
}

BOOL SGAutoDJCurrentRefreshDiscoverHeldController(uintptr_t session,uintptr_t*outController){
 if(outController)*outController=0;
 const Image image=currentImage();if(!image.valid)return NO;
 const auto &ad=image.addr();const auto layout=image.layout();
 if(!session||session%8||session>UINTPTR_MAX-(layout.publisherOffset+8))return NO;
 uintptr_t sessionTable=0;std::memcpy(&sessionTable,reinterpret_cast<const void*>(session),8);
 if(sessionTable!=image.address(ad.sessionTable))return NO;
 uintptr_t publisher=0;std::memcpy(&publisher,reinterpret_cast<const void*>(session+layout.publisherOffset),8);
 if(!publisher||publisher%8||publisher>UINTPTR_MAX-0x238)return NO;
 uintptr_t publisherTable=0;std::memcpy(&publisherTable,reinterpret_cast<const void*>(publisher),8);
 if(publisherTable!=image.address(ad.publisher)||!image.contains(publisherTable,0xA8,false))return NO;
 uintptr_t slots[3]={};std::memcpy(&slots[0],reinterpret_cast<const void*>(publisherTable+0x80),8);
 std::memcpy(&slots[1],reinterpret_cast<const void*>(publisherTable+0x88),8);std::memcpy(&slots[2],reinterpret_cast<const void*>(publisherTable+0xA0),8);
 for(uintptr_t entry:slots)if(entry%4||!image.contains(entry,4,true))return NO;
 uintptr_t begin=0,end=0;std::memcpy(&begin,reinterpret_cast<const void*>(publisher+0x228),8);
 std::memcpy(&end,reinterpret_cast<const void*>(publisher+0x230),8);
 if((begin==0)!=(end==0)||begin%8||end%8||end<begin||(end-begin)%0x10||(end-begin)/0x10>64)return NO;
 const size_t count=(end-begin)/0x10;uintptr_t found=0;
 for(size_t i=0;i<count;++i){uintptr_t child=0,table=0;std::memcpy(&child,reinterpret_cast<const void*>(begin+i*0x10),8);
  if(!nativeChild(child,image,table))return NO;
  if(table==image.address(ad.controller)){if(found)return NO;found=child;}
 }
 if(!found||!controllerUsable(image,found))return NO;
 if(outController)*outController=found;return YES;
}

NSDictionary *SGAutoDJCurrentRefreshControllerStateHeldCore(uintptr_t session){
 const Image image=currentImage();uintptr_t controller=0;
 if(!image.verified||!SGAutoDJCurrentRefreshDiscoverHeldController(session,&controller))return @{@"available":@NO};
 sg_controller_witness::Proof proof;proof.imageBase=image.base;std::memcpy(proof.uuid,image.uuid,16);
 proof.coreOwnerHeld=true;proof.expectedSessionMatches=true;ControllerReadScope scope{&image,controller};
 const auto state=sg_controller_witness::capture(proof,controller,controllerRead,&scope);
 return @{@"available":@(state.identityVerified),@"automixSetting":@(state.automixSettingKnown&&state.automixSetting),
   @"autoplayAdmission":@(state.rawAutoplayAdmissionFlag.known&&state.rawAutoplayAdmissionFlag.value),
   @"generalUnset":@(state.general.known&&state.general.tag==0),
   @"generalAuto":@(state.general.known&&state.general.tag==15),
   @"fadeInUnset":@(state.fadeIn.known&&state.fadeIn.tag==0),
   @"fadeOutUnset":@(state.fadeOut.known&&state.fadeOut.tag==0),
   @"autoRecipeKnown":@(state.autoRecipe.known),@"autoRecipeNonempty":@(state.autoRecipe.nonempty),
   @"backendRecipeKnown":@(state.backendAutoTransition.known),@"backendRecipeNonempty":@(state.backendAutoTransition.nonempty)};
}

NSDictionary *SGAutoDJCurrentRefreshBackendRunHeldCore(uintptr_t wrapper,uintptr_t session,NSDictionary*candidate){
 auto owned=backendCandidate(candidate);
 const auto reject=[&](NSString*reason,BOOL retry)->NSDictionary*{
  if(owned&&owned->restoration)return backendResult(refreshCleanupAnswer(*owned,reason,@"deferred",false,NO,NO,NO,retry));
  NSMutableDictionary*d=[backendResult(refreshAnswer(reason))mutableCopy];d[@"retryAllowed"]=@(retry);return [d copy];};
 if(!wrapper||wrapper%8||wrapper>UINTPTR_MAX-0x430||!session||session%8||NSThread.isMainThread)
  return reject(@"held-core-owner-precondition-failed",NO);
 const Image image=currentImage();uintptr_t controller=0,sessionTable=0;
 if(!image.verified||!SGAutoDJCurrentRefreshDiscoverHeldController(session,&controller))
  return reject(@"current-refresh-owner-or-image-mismatch",YES);
 std::memcpy(&sessionTable,reinterpret_cast<const void*>(session),8);
 if(!owned||owned->control!=SGAutoDJControlEpochRead())
  return reject(@"candidate-source-bounds-or-identity-rejected",YES);
#if SG_DRIVER
 NSDictionary *heldCoreObservation=nil;auto candidateMode=owned->metadata.find("automix.mode");
 if(!owned->restoration&&(candidateMode==owned->metadata.end()||candidateMode->second!="auto"))
  heldCoreObservation=observeHeldCurrentMap(image,session,controller,*owned);
#endif
 auto job=std::make_shared<CurrentRefreshJob>();job->candidate=owned;
 ProbeInput input;input.currentRefreshJob=job;
 // Keep the immutable attempted receipt in an admitted exception result. The
 // outer reader cannot recover this Core-only identity after the callback ends.
 const auto exceptionAnswer=[&]()->NSDictionary*{
  const bool admitted=job->state.phase.load(std::memory_order_acquire)==sg_current_refresh_job::Admitted;
  if(admitted)refreshUnknownOutcomes.fetch_add(1);
  NSString*reason=admitted?@"core-refresh-exception-outcome-unknown":@"core-refresh-proof-exception-no-call";
  if(owned->restoration){const auto*r=currentRefreshReceipt?currentRefreshReceipt.get():settledRefreshReceipt.get();
   const bool matched=r&&sg_current_refresh_receipt::matches(r->identity,owned->nativeReceipt);
   return refreshCleanupAnswer(*owned,reason,admitted?@"unknown":@"deferred",matched,admitted);}
  return refreshWithModes(refreshAnswer(reason,admitted),*owned,nil,nil);
 };
 NSDictionary*answer=nil;
 @try{try{answer=currentRefreshOnCore(session,sessionTable,controller,image,input);}catch(...){answer=exceptionAnswer();}}
 @catch(__unused NSException*exception){answer=exceptionAnswer();}
 if(job->state.phase.load(std::memory_order_acquire)==sg_current_refresh_job::Admitted&&![answer[@"invoked"]boolValue]){
  NSDictionary*base=owned->restoration?refreshCleanupAnswer(*owned,@"native-admission-outcome-unknown",@"unknown",false,YES):
   refreshWithModes(refreshAnswer(@"native-admission-outcome-unknown",YES),*owned,nil,nil);
  NSMutableDictionary*unknown=[base mutableCopy];unknown[@"invocationKnown"]=@NO;
  unknown[@"acceptanceUnknown"]=@YES;unknown[@"retryAllowed"]=@NO;unknown[@"rendererVerified"]=@NO;
#if SG_DRIVER
  if(heldCoreObservation)unknown[@"heldCoreCurrentMapObservation"]=heldCoreObservation;
#endif
  return [unknown copy];
 }
 NSMutableDictionary*result=[backendResult(answer) mutableCopy];
#if SG_DRIVER
 if(heldCoreObservation)result[@"heldCoreCurrentMapObservation"]=heldCoreObservation;
#endif
 return [result copy];
}

#include "SGAutoDJAutoplayRecipeCore.inc"
