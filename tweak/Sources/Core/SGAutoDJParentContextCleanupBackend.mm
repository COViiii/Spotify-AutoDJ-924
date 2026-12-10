#import "SGAutoDJParentContextCleanupBackend.h"
#import "SGAutoDJCachedContextReader.h"
#import "SGAutoDJControlEpoch.h"
#import "SGAutoDJCurrentRefreshBackend.h"
#include "SGAutoDJGateOccurrence.hpp"
#include "SGAutoDJMachOImageRange.hpp"
#include "SGAutoDJParentContextCleanupABI.hpp"
#include "SGAutoDJParentContextCleanupPolicy.hpp"
#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <objc/runtime.h>
#include <algorithm>
#include <cstring>
#include <map>
#include <memory>
#include <string>

@protocol SGParentCleanupCoreScheduler
- (BOOL)isOnSameThread;
@end
@protocol SGParentCleanupCoreScope
- (id<SGParentCleanupCoreScheduler>)scheduler;
@end

namespace {
constexpr uintptr_t kBase=0x100000000;
constexpr uintptr_t kSessionTable=0x10CA518E0;
constexpr uintptr_t kSessionID=0x104034A34;
constexpr uintptr_t kSessionContextUpdate=0x1022AC70C;
constexpr uintptr_t kSessionContextGetter=0x100E5AA7C;
constexpr uintptr_t kContextCopy=0x102E0DFBC;
constexpr uintptr_t kContextDestroy=0x101571B84;
constexpr uintptr_t kMetadataErase=0x10366E484;
constexpr uintptr_t kContextUpdateResultDestroy=0x100BC2D64;
constexpr uintptr_t kContextOptionsCopy=0x102FD2108;
constexpr uintptr_t kContextOptionsDestroy=0x10033F7E8;
constexpr uintptr_t kSchedulerGetter=0x104F7A748;
constexpr uintptr_t kSameThread=0x103781C20;
constexpr uintptr_t kWrapperPrimary=0x10CA39558;
constexpr uintptr_t kWrapperSecondary=0x10CA39690;
constexpr uint8_t kUUID[16]={0xFB,0xCE,0x22,0xC1,0x7E,0x1B,0x3E,0x0D,0x9B,0xE8,0x66,0xFF,0x92,0x91,0x94,0x3E};
constexpr uint32_t kContextCopyWords[2]={0xA9BE4FF4,0xA9017BFD};
constexpr uint32_t kContextUpdaterWords[2]={0xD10303FF,0xA9085FF8};
constexpr uint32_t kContextGetterWords[3]={0x52821108,0x8B080000,0xD65F03C0};
constexpr uint32_t kMetadataEraseWords[4]={0xD10143FF,0xA90257F6,0xA9034FF4,0xA9047BFD};
constexpr uint32_t kResultDestroyWords[3]={0xA9BE4FF4,0xA9017BFD,0x910043FD};
constexpr uint32_t kOptionsCopyWords[5]={0xA9BE4FF4,0xA9017BFD,0x910043FD,0x95AD0C1E,0x95AD0C12};
constexpr uint32_t kOptionsDestroyWords[5]={0xA9BE4FF4,0xA9017BFD,0x910043FD,0xAA0003F3,0x91022000};
constexpr size_t kContextBytes=0x418;
constexpr size_t kContextOptionsBytes=0xA0;
constexpr size_t kPendingContextOptions=0x22B8;
constexpr size_t kActiveContextOptions=0x2358;

struct Image {
    uintptr_t base=0;
    const mach_header_64 *header=nullptr;
    bool valid=false;
    uintptr_t address(uintptr_t preferred) const { return base+preferred-kBase; }
    bool contains(uintptr_t p,size_t n,bool executable=false) const {
        if(!valid||!header||!n||p>UINTPTR_MAX-n)return false;
        const uint8_t *b=reinterpret_cast<const uint8_t *>(header+1);
        size_t remaining=header->sizeofcmds;
        for(uint32_t i=0;i<header->ncmds;++i){
            if(remaining<sizeof(load_command))return false;
            const auto *cmd=reinterpret_cast<const load_command *>(b);
            if(cmd->cmdsize<sizeof(load_command)||cmd->cmdsize>remaining)return false;
            if(cmd->cmd==LC_SEGMENT_64){
                if(cmd->cmdsize<sizeof(segment_command_64))return false;
                const auto *seg=reinterpret_cast<const segment_command_64 *>(b);
                if(seg->vmaddr<kBase){
                    if(!sg_autodj_macho_range::isPageZero(seg->vmaddr,seg->segname,seg->initprot))return false;
                } else if(sg_autodj_macho_range::contains(base,kBase,seg->vmaddr,seg->vmsize,
                    seg->initprot,p,n,executable)) return true;
            }
            b+=cmd->cmdsize;remaining-=cmd->cmdsize;
        }
        return false;
    }
};

Image currentImage(){
    Image out;const auto *h=_dyld_get_image_header(0);
    if(!h||h->magic!=MH_MAGIC_64||h->ncmds>512||h->sizeofcmds>65536)return out;
    out.header=reinterpret_cast<const mach_header_64 *>(h);out.base=reinterpret_cast<uintptr_t>(h);
    bool uuid=false,text=false;const uint8_t *p=reinterpret_cast<const uint8_t *>(out.header+1);size_t rem=h->sizeofcmds;
    for(uint32_t i=0;i<h->ncmds;++i){
        if(rem<sizeof(load_command))return Image{};const auto *cmd=reinterpret_cast<const load_command *>(p);
        if(cmd->cmdsize<sizeof(load_command)||cmd->cmdsize>rem)return Image{};
        if(cmd->cmd==LC_UUID){if(cmd->cmdsize<sizeof(uuid_command))return Image{};uuid=!std::memcmp(reinterpret_cast<const uuid_command *>(p)->uuid,kUUID,16);}
        if(cmd->cmd==LC_SEGMENT_64){
            if(cmd->cmdsize<sizeof(segment_command_64))return Image{};
            const auto *seg=reinterpret_cast<const segment_command_64 *>(p);
            if(!std::strncmp(seg->segname,"__TEXT",16)){if(seg->vmaddr!=kBase)return Image{};text=true;}
        }
        p+=cmd->cmdsize;rem-=cmd->cmdsize;
    }
    out.valid=uuid&&text;return out;
}

bool code(const Image &image,uintptr_t preferred,const uint32_t *words,size_t count){
    const uintptr_t at=image.address(preferred);const size_t bytes=count*sizeof(uint32_t);
    return image.contains(at,bytes,true)&&!std::memcmp(reinterpret_cast<const void *>(at),words,bytes);
}
bool readMemory(uintptr_t address,void *output,size_t bytes) noexcept {
    if(!address||!output||!bytes||bytes>2*1024*1024||address>UINTPTR_MAX-bytes)return false;
    vm_size_t copied=0;return vm_read_overwrite(mach_task_self(),static_cast<vm_address_t>(address),
        static_cast<vm_size_t>(bytes),reinterpret_cast<vm_address_t>(output),&copied)==KERN_SUCCESS&&copied==bytes;
}

bool nativeOptionsAreDefault(uintptr_t address){
    uint8_t bytes[kContextOptionsBytes]={};
    if(!readMemory(address,bytes,sizeof(bytes)))return false;
    // Spotify's initializer 0x109A68D34 / 0x109A69340 clears the
    // presence bytes and the owned members below. Ignore only the padding
    // and optional payload slots left uninitialized by that exact path.
    for(size_t presence:{size_t(0),size_t(8),size_t(0x10),size_t(0x18)})
        if(bytes[presence])return false;
    for(size_t offset=0x20;offset<=0x98;++offset){
        if(offset>0x81&&offset<0x88)continue;
        if(bytes[offset])return false;
    }
    return true;
}

struct BoundedReader {
    size_t bytes=0,reads=0;
    bool read(uintptr_t address,void *output,size_t count){
        constexpr size_t cap=2*1024*1024+512*1024;
        if(!count||count>cap-bytes||reads>=20000)return false;
        if(!readMemory(address,output,count))return false;bytes+=count;++reads;return true;
    }
    bool string(uintptr_t address,size_t cap,std::string &out,bool allowEmpty=false){
        out.clear();if(!address||address%8||address>UINTPTR_MAX-24)return false;
        uint8_t object[24]={};if(!read(address,object,sizeof(object)))return false;
        uint64_t length=object[23];uintptr_t data=address;
        if(object[23]&0x80){std::memcpy(&data,object,8);std::memcpy(&length,object+8,8);}
        else if(length>22)return false;
        if(length>cap||(!allowEmpty&&!length)||(length&&(!data||data>UINTPTR_MAX-length)))return false;
        out.resize(static_cast<size_t>(length));
        for(size_t offset=0;offset<length;){size_t chunk=std::min<size_t>(36,static_cast<size_t>(length)-offset);
            if(!read(data+offset,&out[offset],chunk)){out.clear();return false;}offset+=chunk;}
        return out.find('\0')==std::string::npos;
    }
};

using Metadata=sg_parent_context_cleanup::Metadata;
bool copyMetadata(BoundedReader &reader,uintptr_t mapAddress,Metadata &out){
    out.clear();if(!mapAddress||mapAddress%8||mapAddress>UINTPTR_MAX-16)return false;
    uint64_t header[2]={};if(!reader.read(mapAddress,header,sizeof(header))||header[1]>4096)return false;
    const uintptr_t begin=static_cast<uintptr_t>(header[0]);const uint64_t count=header[1];
    if(count&&(!begin||begin%8||count>(UINTPTR_MAX-begin)/0x30))return false;
    Metadata copy;std::string prior;size_t total=0;
    for(size_t i=0;i<count;++i){
        const uintptr_t row=begin+i*0x30;std::string key,value;
        if(!reader.string(row,1024,key)||key.empty()||!reader.string(row+0x18,65536,value,true)||
           (i&&!(prior<key))||key.size()+value.size()>2*1024*1024-total)return false;
        total+=key.size()+value.size();prior=key;
        if(!copy.emplace(key,value).second)return false;
    }
    out=std::move(copy);return true;
}

bool copyRequestText(id raw,size_t cap,std::string &out,bool allowEmpty=false){
    if(![raw isKindOfClass:NSString.class]||[raw length]>cap||(!allowEmpty&&![raw length]))return false;
    NSData *data=[raw dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
    if(!data||data.length>cap||(data.length&&std::memchr(data.bytes,0,data.length)))return false;
    out.assign(static_cast<const char *>(data.bytes),data.length);return allowEmpty||!out.empty();
}
bool boolean(id raw,bool expected){
    return [raw isKindOfClass:NSNumber.class]&&CFGetTypeID((__bridge CFTypeRef)raw)==CFBooleanGetTypeID()&&
        [raw isEqual:(expected?@YES:@NO)];
}
bool unsignedNumber(id raw,uint64_t &out){
    if(![raw isKindOfClass:NSNumber.class]||CFGetTypeID((__bridge CFTypeRef)raw)==CFBooleanGetTypeID())return false;
    const char *type=[raw objCType];if(!type||!std::strchr("CSILQcsilq",type[0])||type[1])return false;
    if(std::strchr("csilq",type[0])&&[raw longLongValue]<0)return false;
    out=[raw unsignedLongLongValue];return out>0;
}
bool requestMetadata(id raw,Metadata &out){
    if(![raw isKindOfClass:NSDictionary.class]||[raw count]>4096)return false;
    Metadata copy;size_t total=0;
    for(id key in raw){std::string k,v;
        if(!copyRequestText(key,1024,k)||!copyRequestText(raw[key],65536,v,true)||
           k.size()+v.size()>2*1024*1024-total)return false;
        total+=k.size()+v.size();if(!copy.emplace(std::move(k),std::move(v)).second)return false;
    }
    out=std::move(copy);return true;
}
bool requestBaselines(id raw,std::vector<sg_parent_context_cleanup::Baseline> &out){
    if(![raw isKindOfClass:NSArray.class]||[raw count]!=5)return false;
    std::vector<sg_parent_context_cleanup::Baseline> copy;copy.reserve(5);
    for(id row in raw){
        if(![row isKindOfClass:NSDictionary.class]||[row count]!=4)return false;
        sg_parent_context_cleanup::Baseline b;
        id presence=row[@"present"];
        if(!copyRequestText(row[@"key"],128,b.key)||(!boolean(presence,YES)&&!boolean(presence,NO))||
           !copyRequestText(row[@"ownedValue"],1024,b.ownedValue))return false;
        b.present=[presence boolValue];
        id baselineValue=row[@"value"];
        if(b.present){if(!copyRequestText(baselineValue,65536,b.value,true))return false;}
        else if(baselineValue!=NSNull.null)return false;
        copy.push_back(std::move(b));
    }
    for(size_t i=0;i<copy.size();++i)for(size_t j=i+1;j<copy.size();++j)
        if(copy[i].key==copy[j].key)return false;
    out=std::move(copy);return true;
}

NSString *parseRequestFailure(NSDictionary *raw,sg_parent_context_cleanup::Request &out){
    if(![raw isKindOfClass:NSDictionary.class]||[raw count]!=11)return @"parent-cleanup-envelope-invalid";
    static NSSet *keys;
    static dispatch_once_t once;dispatch_once(&once,^{keys=[NSSet setWithArray:@[@"version",@"action",@"controlOff",@"controlRevision",@"sessionID",@"contextURI",@"currentURI",@"currentUID",@"owner",@"expectedParentMetadata",@"baselines"]];});
    if(![[NSSet setWithArray:[raw allKeys]]isEqual:keys]||![raw[@"version"]isEqual:@1]||!boolean(raw[@"controlOff"],YES))return @"parent-cleanup-envelope-invalid";
    if(![raw[@"action"]isEqual:@"invoke"])return @"parent-cleanup-action-invalid";
    if(!unsignedNumber(raw[@"controlRevision"],out.controlRevision))return @"parent-cleanup-control-revision-invalid";
    if(!copyRequestText(raw[@"sessionID"],1024,out.sessionID)||
       !copyRequestText(raw[@"contextURI"],1024,out.contextURI)||
       !copyRequestText(raw[@"currentURI"],1024,out.currentURI)||
       !copyRequestText(raw[@"currentUID"],1024,out.currentUID)||
       !copyRequestText(raw[@"owner"],1024,out.owner))return @"parent-cleanup-identity-invalid";
    if(!requestMetadata(raw[@"expectedParentMetadata"],out.expectedParentMetadata))return @"parent-cleanup-live-metadata-invalid";
    if(!requestBaselines(raw[@"baselines"],out.baselines))return @"parent-cleanup-baselines-invalid";
    return sg_parent_context_cleanup::validRequestShape(out)?nil:@"parent-cleanup-policy-rejected";
}

struct ContextSnapshot { uintptr_t context=0;std::string contextURI;Metadata metadata; };
struct NativeReaderScope { const Image *image=nullptr;uintptr_t session=0,controller=0; };
bool identityRead(uintptr_t address,void *output,size_t bytes) noexcept {
    return readMemory(address,output,bytes);
}
bool coreThreadVerified(const Image &image){
    id scope=SGAutoDJCachedContextReaderCachedScope();if(!scope)return false;
    SEL schedulerSel=sel_registerName("scheduler"),sameSel=sel_registerName("isOnSameThread");
    if(reinterpret_cast<uintptr_t>(class_getMethodImplementation(object_getClass(scope),schedulerSel))!=image.address(kSchedulerGetter))return false;
    id scheduler=[scope scheduler];if(!scheduler||reinterpret_cast<uintptr_t>(class_getMethodImplementation(object_getClass(scheduler),sameSel))!=image.address(kSameThread))return false;
    return [scheduler isOnSameThread];
}
bool validatedSession(const Image &image,uintptr_t wrapper,uintptr_t session){
    if(!wrapper||wrapper%8||wrapper>UINTPTR_MAX-16||!session||session%8||session>UINTPTR_MAX-0xC48)return false;
    uintptr_t primary=0,secondary=0,table=0,slots[3]={};
    if(!readMemory(wrapper,&primary,8)||!readMemory(wrapper+8,&secondary,8)||
       primary!=image.address(kWrapperPrimary)||secondary!=image.address(kWrapperSecondary)||
       !readMemory(session,&table,8)||table!=image.address(kSessionTable)||!image.contains(table,0xC8,false))return false;
    if(!readMemory(table,&slots[0],8)||!readMemory(table+0x30,&slots[1],8)||!readMemory(table+0xC0,&slots[2],8))return false;
    if(slots[0]!=image.address(kSessionID)||slots[1]!=image.address(kSessionContextUpdate)||
       slots[2]!=image.address(kSessionContextGetter))return false;
    if(!image.contains(image.address(kSessionContextUpdate),sizeof(kContextUpdaterWords),true)||
       !code(image,kSessionContextUpdate,kContextUpdaterWords,2)||
       !image.contains(image.address(kSessionContextGetter),sizeof(kContextGetterWords),true)||
       !code(image,kSessionContextGetter,kContextGetterWords,3))return false;
    return true;
}
bool captureContext(const Image &image,uintptr_t session,uintptr_t controller,
    const sg_parent_context_cleanup::Request &request,bool requireExpectedMap,ContextSnapshot &out,
    NSString **failure){
    if(failure)*failure=nil;
    const uint64_t before=SGAutoDJControlEpochRead();
    if(!before||before!=request.controlRevision){if(failure)*failure=@"control-epoch-mismatch";return false;}
    using ContextGetter=const void *(*)(const void *);
    const auto getter=reinterpret_cast<ContextGetter>(image.address(kSessionContextGetter));
    const void *context=getter(reinterpret_cast<const void *>(session));
    const uintptr_t contextAddress=reinterpret_cast<uintptr_t>(context);
    if(!context||contextAddress%8||contextAddress!=session+0x1088||contextAddress>UINTPTR_MAX-kContextBytes){if(failure)*failure=@"cached-context-pointer-mismatch";return false;}
    BoundedReader reader;
    if(!reader.string(contextAddress,1024,out.contextURI)||out.contextURI!=request.contextURI){if(failure)*failure=@"cached-context-uri-mismatch";return false;}
    if(!copyMetadata(reader,contextAddress+0x30,out.metadata)){if(failure)*failure=@"cached-context-metadata-unreadable";return false;}
    if(requireExpectedMap&&out.metadata!=request.expectedParentMetadata){if(failure)*failure=@"cached-context-parent-map-changed";return false;}
    uint64_t restrictions=UINT64_MAX;
    if(!readMemory(session+0xC40,&restrictions,8)||restrictions!=0){
        if(failure)*failure=@"context-update-restrictions-nonempty-or-unreadable";return false;
    }
    gate_occurrence_draft::CurrentIdentityBinding binding;
    binding.session=session;binding.controller=controller;
    binding.sessionID=request.sessionID.data();binding.sessionIDBytes=request.sessionID.size();
    binding.expectedContextURI=request.contextURI.data();binding.expectedContextURIBytes=request.contextURI.size();
    binding.uri=request.currentURI.data();binding.uid=request.currentUID.data();binding.uidBytes=request.currentUID.size();
    binding.controlRevision=request.controlRevision;
    const auto proof=gate_occurrence_draft::proveCurrentIdentity(binding,identityRead,SGAutoDJControlEpochRead);
    if(!proof.exact()){if(failure)*failure=@"current-occurrence-or-control-proof-mismatch";return false;}
    if(SGAutoDJControlEpochRead()!=before||before!=request.controlRevision){if(failure)*failure=@"control-epoch-changed-during-proof";return false;}
    out.context=contextAddress;return true;
}

using OpaqueContextUpdateResult=sg_parent_context_cleanup_abi::OpaqueResult;
using NativeContextUpdate=sg_parent_context_cleanup_abi::ContextUpdate;
using NativeDestroy=void(*)(void *);
using NativeCopy=void(*)(void *,const void *);
using NativeErase=void(*)(void *,const std::string *);

template<size_t Size> struct NativeClone {
    alignas(16) uint8_t bytes[Size]{};bool live=false;NativeDestroy destroy=nullptr;
    ~NativeClone() noexcept { if(live&&destroy){try{destroy(bytes);}catch(...){}} }
};
struct ResultGuard {
    OpaqueContextUpdateResult *value=nullptr;NativeDestroy destroy=nullptr;bool active=false,destroyed=false;
    bool finish() noexcept {if(!active||!destroy)return false;try{destroy(value);active=false;destroyed=true;return true;}catch(...){active=false;return false;}}
    ~ResultGuard() noexcept {if(active)(void)finish();}
};

id jsonString(const std::string &value){return [[NSString alloc]initWithBytes:value.data() length:value.size() encoding:NSUTF8StringEncoding]?:@"";}
NSDictionary *flagSnapshot(const Metadata &metadata){
    NSMutableDictionary *flags=[NSMutableDictionary dictionary];
    for(const char *name:{"automix.mode","automix.mode_on_tracks","automix.queue","automix.autoplay","vitrine.autodj.initial-mode-owner"}){
        const auto it=metadata.find(name);
        flags[@(name)]=it==metadata.end()?@{@"present":@NO}:@{@"present":@YES,@"value":jsonString(it->second)};
    }
    return [flags copy];
}
NSArray *stringArray(const std::vector<std::string> &values){
    NSMutableArray *array=[NSMutableArray arrayWithCapacity:values.size()];for(const auto &value:values)[array addObject:jsonString(value)];return [array copy];
}
NSDictionary *result(NSString *reason,BOOL available,BOOL invoked,BOOL invocationKnown,BOOL returnObserved,
    BOOL targetObserved,NSDictionary *before,NSDictionary *after,const sg_parent_context_cleanup::Plan *plan){
    NSMutableDictionary *out=[@{@"available":@(available),@"reason":reason?:@"unavailable",@"invoked":@(invoked),
        @"invocationKnown":@(invocationKnown),@"nativeReturnObserved":@(returnObserved),
        @"nativeReturnCompleted":@(returnObserved),@"freshTargetMetadataObserved":@(targetObserved),
        @"cleanupVerified":@NO,@"rendererVerified":@NO,
        @"restored":@NO,@"retryAllowed":@(!invoked),@"acceptanceUnknown":@(invoked&&!returnObserved),
        @"beforeFlags":before?:@{},@"afterFlags":after?:@{}} mutableCopy];
    if(plan){out[@"plannedEraseKeys"]=stringArray(plan->eraseKeys);out[@"preservedChangedKeys"]=stringArray(plan->preservedChangedKeys);}
    if(invoked)out[@"retryAllowed"]=@NO;
    return [out copy];
}

NSDictionary *run(uintptr_t wrapper,uintptr_t session,NSDictionary *raw,bool replay){
    sg_parent_context_cleanup::Request request;
    std::string nextURI,nextUID;
    if(replay){
        if(raw.count!=8 || ![raw[@"action"]isEqual:@"reapply-current"] ||
           !unsignedNumber(raw[@"controlRevision"],request.controlRevision) ||
           !copyRequestText(raw[@"sessionID"],1024,request.sessionID) ||
           !copyRequestText(raw[@"contextURI"],1024,request.contextURI) ||
           !copyRequestText(raw[@"currentURI"],36,request.currentURI) ||
           !copyRequestText(raw[@"currentUID"],1024,request.currentUID) ||
           !copyRequestText(raw[@"nextURI"],36,nextURI) || !copyRequestText(raw[@"nextUID"],1024,nextUID) ||
           request.contextURI.compare(0,14,"spotify:track:") || request.currentURI.size()!=36 || nextURI.size()!=36 ||
           request.currentURI.compare(0,14,"spotify:track:") || nextURI.compare(0,14,"spotify:track:"))
            return result(@"context-reapply-binding-invalid",NO,NO,YES,NO,NO,nil,nil,nullptr);
    }else if(NSString *failure=parseRequestFailure(raw,request))return result(failure,NO,NO,YES,NO,NO,nil,nil,nullptr);
    if(NSThread.isMainThread)return result(@"main-thread-refused",NO,NO,YES,NO,NO,nil,nil,nullptr);
    const Image image=currentImage();
    if(!image.valid||!validatedSession(image,wrapper,session))return result(@"image-wrapper-or-session-mismatch",NO,NO,YES,NO,NO,nil,nil,nullptr);
    if(!coreThreadVerified(image))return result(@"held-core-thread-not-verified",NO,NO,YES,NO,NO,nil,nil,nullptr);
    if((!replay&&!boolean(raw[@"controlOff"],YES))||SGAutoDJControlEpochRead()!=request.controlRevision)
        return result(@"control-not-off-or-epoch-stale",NO,NO,YES,NO,NO,nil,nil,nullptr);
    uintptr_t controller=0;
    if(!SGAutoDJCurrentRefreshDiscoverHeldController(session,&controller)||!controller)
        return result(@"publisher-controller-owner-unverified",NO,NO,YES,NO,NO,nil,nil,nullptr);
    gate_occurrence_draft::Binding pair;
    if(replay){
        pair.base=image.base;pair.session=session;pair.controller=controller;
        pair.nativeImageVerified=pair.onCore=pair.heldSessionVerified=true;
        pair.sessionID=request.sessionID.data();pair.sessionIDBytes=request.sessionID.size();
        pair.expectedContextURI=request.contextURI.data();pair.expectedContextURIBytes=request.contextURI.size();
        pair.uriA=request.currentURI.data();pair.uidA=request.currentUID.data();pair.uidABytes=request.currentUID.size();
        pair.uriB=nextURI.data();pair.uidB=nextUID.data();pair.uidBBytes=nextUID.size();
        pair.controlRevision=request.controlRevision;
        if(!gate_occurrence_draft::proveFirstForward(pair,identityRead,SGAutoDJControlEpochRead).exact())
            return result(@"context-reapply-first-forward-changed",NO,NO,YES,NO,NO,nil,nil,nullptr);
    }
    ContextSnapshot beforeSnapshot;NSString *failure=nil;
    if(!captureContext(image,session,controller,request,false,beforeSnapshot,&failure))
        return result(failure?:@"held-context-proof-failed",NO,NO,YES,NO,NO,nil,nil,nullptr);
    if(!replay&&!sg_parent_context_cleanup::ownedFieldsMatch(request,beforeSnapshot.metadata))
        return result(@"cached-context-owned-fields-changed",NO,NO,YES,NO,NO,flagSnapshot(beforeSnapshot.metadata),nil,nullptr);
    request.expectedParentMetadata=beforeSnapshot.metadata;
    sg_parent_context_cleanup::Plan plan;
    const auto planned=replay ? sg_parent_context_cleanup::PlanFailure::None :
        sg_parent_context_cleanup::buildPlan(request,beforeSnapshot.metadata,plan);
    if(planned!=sg_parent_context_cleanup::PlanFailure::None)
        return result(@"owned-parent-metadata-plan-rejected",NO,NO,YES,NO,NO,flagSnapshot(beforeSnapshot.metadata),nil,nullptr);
    if(replay)plan.targetMetadata=beforeSnapshot.metadata;

    if(!code(image,kContextCopy,kContextCopyWords,2)||!code(image,kContextDestroy,kContextCopyWords,2)||
       !code(image,kMetadataErase,kMetadataEraseWords,4)||!code(image,kContextUpdateResultDestroy,kResultDestroyWords,3))
        return result(@"native-copy-erase-or-result-dtor-prologue-mismatch",NO,NO,YES,NO,NO,flagSnapshot(beforeSnapshot.metadata),nil,&plan);
    NativeClone<kContextBytes> clone;clone.destroy=reinterpret_cast<NativeDestroy>(image.address(kContextDestroy));
    try{reinterpret_cast<NativeCopy>(image.address(kContextCopy))(clone.bytes,reinterpret_cast<const void *>(beforeSnapshot.context));clone.live=true;}
    catch(...){return result(@"native-context-copy-threw",NO,NO,YES,NO,NO,flagSnapshot(beforeSnapshot.metadata),nil,&plan);}
    ContextSnapshot clonedSnapshot;
    // The copied Context is independently read and compared before any erasure.
    clonedSnapshot.context=reinterpret_cast<uintptr_t>(clone.bytes);
    BoundedReader cloneReader;
    if(!cloneReader.string(clonedSnapshot.context,1024,clonedSnapshot.contextURI)||
       clonedSnapshot.contextURI!=request.contextURI||
       !copyMetadata(cloneReader,clonedSnapshot.context+0x30,clonedSnapshot.metadata)||
       clonedSnapshot.metadata!=beforeSnapshot.metadata)
        return result(@"fresh-context-clone-mismatch",NO,NO,YES,NO,NO,flagSnapshot(beforeSnapshot.metadata),nil,&plan);

    NSDictionary *beforeFlags=flagSnapshot(beforeSnapshot.metadata);
    if(!code(image,kSessionContextUpdate,kContextUpdaterWords,2))
        return result(@"session-context-update-prologue-mismatch",NO,NO,YES,NO,NO,beforeFlags,nil,&plan);
    if(session>UINTPTR_MAX-kActiveContextOptions-kContextOptionsBytes||
       !code(image,kContextOptionsCopy,kOptionsCopyWords,5)||
       !code(image,kContextOptionsDestroy,kOptionsDestroyWords,5)||
       !nativeOptionsAreDefault(session+kPendingContextOptions))
        return result(@"active-context-options-not-isolated",NO,NO,YES,NO,NO,beforeFlags,nil,&plan);
    NativeErase erase=reinterpret_cast<NativeErase>(image.address(kMetadataErase));
    try{
        std::vector<std::string> keys=plan.eraseKeys;
        for(const auto &key:keys)erase(clone.bytes+0x30,&key);
    }catch(...){return result(@"erase-on-clone-threw-no-native-call",NO,NO,YES,NO,NO,beforeFlags,nil,&plan);}
    Metadata cloneTarget;BoundedReader erasedReader;
    if(!copyMetadata(erasedReader,reinterpret_cast<uintptr_t>(clone.bytes)+0x30,cloneTarget)||cloneTarget!=plan.targetMetadata)
        return result(@"erased-clone-does-not-match-target",NO,NO,YES,NO,NO,beforeFlags,nil,&plan);
    // The same Spotify copy feeds a short-lived options object to the
    // publisher. Clone the active member on its owning Core thread.
    const uintptr_t optionsAddress=session+kActiveContextOptions;
    uint8_t originalOptions[kContextOptionsBytes],freshOptions[kContextOptionsBytes];
    if(!readMemory(optionsAddress,originalOptions,sizeof(originalOptions)))
        return result(@"active-context-options-unreadable",NO,NO,YES,NO,NO,beforeFlags,nil,&plan);
    NativeClone<kContextOptionsBytes> options;
    options.destroy=reinterpret_cast<NativeDestroy>(image.address(kContextOptionsDestroy));
    try{
        reinterpret_cast<NativeCopy>(image.address(kContextOptionsCopy))(
            options.bytes,reinterpret_cast<const void *>(optionsAddress));
        options.live=true;
    }catch(...){return result(@"active-context-options-copy-threw",NO,NO,YES,NO,NO,beforeFlags,nil,&plan);}
    // Revalidate the live OFF epoch, exact current occurrence, restrictions and
    // full parent map immediately before the native session method.
    ContextSnapshot finalSnapshot;
    if(SGAutoDJControlEpochRead()!=request.controlRevision||
       !captureContext(image,session,controller,request,true,finalSnapshot,&failure)||
       !nativeOptionsAreDefault(session+kPendingContextOptions)||
       !readMemory(optionsAddress,freshOptions,sizeof(freshOptions))||
       std::memcmp(originalOptions,freshOptions,sizeof(originalOptions))||
       (replay&&!gate_occurrence_draft::proveFirstForward(pair,identityRead,SGAutoDJControlEpochRead).exact())||
       SGAutoDJControlEpochRead()!=request.controlRevision)
        return result(failure?:@"control-changed-before-native-call",NO,NO,YES,NO,NO,beforeFlags,nil,&plan);

    OpaqueContextUpdateResult nativeResult{};
    bool returned=false,destroyed=false;
    try{
        const auto updater=reinterpret_cast<NativeContextUpdate>(image.address(kSessionContextUpdate));
        nativeResult=updater(reinterpret_cast<void *>(session),clone.bytes,options.bytes);
        returned=true;
    }catch(...){
        return result(@"native-context-update-threw-outcome-unknown",NO,YES,YES,NO,NO,beforeFlags,nil,&plan);
    }
    ResultGuard resultGuard{&nativeResult,reinterpret_cast<NativeDestroy>(image.address(kContextUpdateResultDestroy)),true,false};
    ContextSnapshot afterSnapshot;NSString *afterFailure=nil;bool afterRead=false,targetObserved=false;
    if(SGAutoDJControlEpochRead()==request.controlRevision&&
       captureContext(image,session,controller,request,false,afterSnapshot,&afterFailure)){
        afterRead=true;targetObserved=afterSnapshot.metadata==plan.targetMetadata;
    }
    destroyed=resultGuard.finish();
    NSDictionary *afterFlags=afterRead?flagSnapshot(afterSnapshot.metadata):nil;
    if(!destroyed)return result(@"native-result-destroy-failed-outcome-unknown",NO,YES,YES,returned,targetObserved,beforeFlags,afterFlags,&plan);
    if(!afterRead)return result(afterFailure?:@"post-call-context-read-failed-outcome-unknown",NO,YES,YES,returned,NO,beforeFlags,nil,&plan);
    return result(targetObserved?@"native-returned-target-map-observed-unverified":@"native-returned-target-map-not-observed",
        YES,YES,YES,returned,targetObserved,beforeFlags,afterFlags,&plan);
}
NSDictionary *runGuarded(uintptr_t wrapper,uintptr_t session,NSDictionary *request,bool replay){
    try{return run(wrapper,session,request,replay);}
    catch(...){return @{@"available":@NO,@"reason":@"backend-exception-before-known-result",@"invoked":@NO,
        @"invocationKnown":@NO,@"acceptanceUnknown":@YES,@"retryAllowed":@NO,@"cleanupVerified":@NO,@"rendererVerified":@NO};}
}

} // namespace
NSDictionary *SGAutoDJParentContextCleanupRunHeldCore(uintptr_t wrapper,uintptr_t session,NSDictionary *request){
    return runGuarded(wrapper,session,request,false);
}
NSDictionary *SGAutoDJParentContextReapplyRunHeldCore(uintptr_t wrapper,uintptr_t session,NSDictionary *request){
    return runGuarded(wrapper,session,request,true);
}
