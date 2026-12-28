#import "SGAutoDJIncomingTransitionBackend.h"
#import "SGAutoDJControlEpoch.h"
#include "SGAutoDJImageProfile.hpp"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <string>
#include <utility>
#include <vector>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>

namespace {
static_assert(sizeof(vm_address_t)==sizeof(uintptr_t), "64-bit native VM API");
constexpr uintptr_t preferredBase=0x100000000;
struct IncomingProfile {
    uintptr_t outerTable;
    uintptr_t pendingTable,pendingEntry,pendingReadReturn;
    uintptr_t advanceTable,advanceEntry,advanceReadReturn;
    uintptr_t advanceLoadCurrent,advanceProviderCall,advanceProviderThunk;
    uintptr_t metadataCreate,metadataMove,metadataDestroy;
    uint32_t pendingCode[6],advanceEntryCode[6],advanceLoadCurrentCode[8];
    uint32_t advanceProviderCode[7],advanceWrapperCode[6];
    size_t outerActiveOffset,pendingStride,pendingBeginOffset,pendingEndOffset,destinationOverlayOffset;
};
constexpr IncomingProfile kProfile9190={
    0x10CA554F0,
    0x10CA55AC8,0x10975C234,0x100C0FD5C,
    0x10CA55B10,0x10975C3E4,0x105150280,
    0x107005B2C,0x10563E7CC,0x10975AAC0,
    0x102D72658,0x104631358,0x10211535C,
    {0xA9BD6FFC,0xA9014FF4,0xA9027BFD,0x910083FD,0xD136C3FF,0xAA0803F3},
    {0xA9BB6FFC,0xA9015FF8,0xA90257F6,0xA9034FF4,0xA9047BFD,0x910103FD},
    {0xA9BC5FF8,0xA90157F6,0xA9024FF4,0xA9037BFD,0x9100C3FD,0xD13443FF,0xAA0003F3,0x3955C028},
    {0x910003E8,0x91034020,0xAA0203E1,0xAA0303E2,0xAA0403E3,0xAA0503E4,0x97EC46A1},
    {0xD10083FF,0xA9017BFD,0x910043FD,0xB81FC3A3,0xD10013A3,0x95182A11},
    0x790,0x570,0x578,0x580,0xA8
};
constexpr IncomingProfile kProfile924={
    0x10DD60950,
    0x10DD60F10,0x1034C29EC,0x108079C54,
    0x10DD60F58,0x10156CC7C,0x1069FBDA4,
    0x101363360,0x101363384,0x10079AD38,
    0x105D7AE44,0x108D0E204,0x1059AF5E8,
    {0xA9BD6FFC,0xA9014FF4,0xA9027BFD,0x910083FD,0xD13F43FF,0xAA0803F3},
    {0xA9BB67FA,0xA9015FF8,0xA90257F6,0xA9034FF4,0xA9047BFD,0x910103FD},
    {0xA9BD57F6,0xA9014FF4,0xA9027BFD,0x910083FD,0xD11F83FF,0xAA0003F3,0x397E2428,0x36000328},
    {0x910003E8,0x91034020,0xAA0203E1,0xAA0303E2,0xAA0403E3,0xAA0503E4,0x955A627C},
    {0xD10083FF,0xA9017BFD,0x910043FD,0xB81FC3A3,0xD10013A3,0x96767BE6},
    0x818,0x5F8,0x600,0x608,0x130
};
constexpr uint32_t createCode[]={0xD10083FF,0xA9017BFD,0x910043FD,0xF9400029,0xF9400048};
constexpr uint32_t moveCode[]={0xA9BE4FF4,0xA9017BFD,0x910043FD,0xAA0003F3};
constexpr uint32_t destroyCode[]={0xA9BE4FF4,0xA9017BFD,0x910043FD,0xAA0003F3,0xA9400801};
constexpr uint32_t advanceThunkCode[]={0xF9400C00,0xB4000080,0xF9400009,0xF9401925,0xD61F00A0};

struct Image {
    uintptr_t base=0;
    const mach_header_64 *header=nullptr;
    const IncomingProfile *profile=&kProfile9190;
    bool verified=false;
    uintptr_t address(uintptr_t va) const { return base+va-preferredBase; }
    bool contains(uintptr_t address,size_t bytes,bool code) const {
        if(!verified||!header||!bytes||address>UINTPTR_MAX-bytes)return false;
        auto *command=reinterpret_cast<const uint8_t *>(header+1);
        for(uint32_t i=0;i<header->ncmds;++i){
            const auto *lc=reinterpret_cast<const load_command *>(command);
            if(lc->cmd==LC_SEGMENT_64){
                const auto *segment=reinterpret_cast<const segment_command_64 *>(lc);
                const uintptr_t start=this->address(segment->vmaddr);
                const bool permission=(segment->initprot&VM_PROT_READ)&&
                    (code?(segment->initprot&VM_PROT_EXECUTE):!(segment->initprot&VM_PROT_EXECUTE));
                if(permission&&address>=start&&address-start<segment->vmsize&&bytes<=segment->vmsize-(address-start))return true;
            }
            command+=lc->cmdsize;
        }
        return false;
    }
} image;

Image nativeImage(){
    Image result;auto *header=reinterpret_cast<const mach_header_64 *>(_dyld_get_image_header(0));
    if(!header||header->magic!=MH_MAGIC_64||header->filetype!=MH_EXECUTE||header->ncmds>4096||header->sizeofcmds>1024*1024)return result;
    const uint8_t *p=reinterpret_cast<const uint8_t *>(header+1);size_t left=header->sizeofcmds;sg_autodj_profile::Kind kind=sg_autodj_profile::Kind::Unknown;bool text=false;
    for(uint32_t i=0;i<header->ncmds;++i){
        if(left<sizeof(load_command))return Image{};const auto *command=reinterpret_cast<const load_command *>(p);
        if(command->cmdsize<sizeof(load_command)||command->cmdsize>left)return Image{};
        if(command->cmd==LC_UUID){if(command->cmdsize<sizeof(uuid_command))return Image{};kind=sg_autodj_profile::kindForUUID(reinterpret_cast<const uuid_command *>(p)->uuid);}
        if(command->cmd==LC_SEGMENT_64){if(command->cmdsize<sizeof(segment_command_64))return Image{};const auto *segment=reinterpret_cast<const segment_command_64 *>(p);if(!std::strncmp(segment->segname,"__TEXT",16))text=segment->vmaddr==preferredBase;}
        p+=command->cmdsize;left-=command->cmdsize;
    }
    if(kind==sg_autodj_profile::Kind::Spotify9190)result.profile=&kProfile9190;
    else if(kind==sg_autodj_profile::Kind::Spotify924)result.profile=&kProfile924;
    result.header=header;result.base=reinterpret_cast<uintptr_t>(header);result.verified=kind!=sg_autodj_profile::Kind::Unknown&&text;return result;
}
template<class T> bool readAt(uintptr_t address,size_t offset,T&out){
    if(!address||address>UINTPTR_MAX-offset||address+offset>UINTPTR_MAX-sizeof(T))return false;
    vm_size_t copied=0;return vm_read_overwrite(mach_task_self(),address+offset,sizeof(T),reinterpret_cast<vm_address_t>(&out),&copied)==KERN_SUCCESS&&copied==sizeof(T);
}
bool hasTable(uintptr_t object,uintptr_t table){uintptr_t value=0;return readAt(object,0,value)&&value==image.address(table);}
bool replaceSlot(uintptr_t address,uintptr_t expected,uintptr_t replacement){
    vm_address_t region=address;vm_size_t size=0;vm_region_basic_info_data_64_t info={};
    mach_msg_type_number_t count=VM_REGION_BASIC_INFO_COUNT_64;mach_port_t object=MACH_PORT_NULL;
    const kern_return_t kr=vm_region_64(mach_task_self(),&region,&size,VM_REGION_BASIC_INFO_64,reinterpret_cast<vm_region_info_t>(&info),&count,&object);
    if(object)mach_port_deallocate(mach_task_self(),object);
    if(kr!=KERN_SUCCESS||size<sizeof(uintptr_t)||address<region||address-region>size-sizeof(uintptr_t)||(info.protection&VM_PROT_EXECUTE)||!(info.protection&VM_PROT_READ))return false;
    const vm_address_t page=address&~(static_cast<vm_address_t>(vm_page_size)-1);
    if(vm_protect(mach_task_self(),page,vm_page_size,FALSE,info.protection|VM_PROT_WRITE|VM_PROT_COPY)!=KERN_SUCCESS)return false;
    const uintptr_t original=expected;const bool changed=__atomic_compare_exchange_n(reinterpret_cast<uintptr_t *>(address),&expected,replacement,false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE);
    const bool restored=vm_protect(mach_task_self(),page,vm_page_size,FALSE,info.protection)==KERN_SUCCESS;
    if(!restored&&changed){uintptr_t ours=replacement;__atomic_compare_exchange_n(reinterpret_cast<uintptr_t *>(address),&ours,original,false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE);vm_protect(mach_task_self(),page,vm_page_size,FALSE,info.protection);}
    return changed&&restored;
}
template<size_t N> bool verifiedCode(uintptr_t va,const uint32_t(&words)[N]){
    const uintptr_t target=image.address(va);return image.contains(target,sizeof(words),true)&&!std::memcmp(reinterpret_cast<const void *>(target),words,sizeof(words));
}
using MetadataRow=std::pair<std::string,std::string>;
struct MetadataHeader{uintptr_t begin=0;size_t count=0,capacity=0;};
static_assert(sizeof(MetadataRow)==0x30,"native metadata string row");
static_assert(sizeof(MetadataHeader)==0x18,"native metadata header");
bool readString(uintptr_t address,size_t limit,std::string&out){
    uint8_t value[24]={};if(!readAt(address,0,value))return false;uintptr_t data=address;size_t length=value[23];
    if(length&0x80){std::memcpy(&data,value,8);std::memcpy(&length,value+8,8);}else if(length>22)return false;
    if(length>limit||(length&&(!data||data>UINTPTR_MAX-length)))return false;out.resize(length);if(!length)return true;
    vm_size_t copied=0;return vm_read_overwrite(mach_task_self(),data,length,reinterpret_cast<vm_address_t>(out.data()),&copied)==KERN_SUCCESS&&copied==length&&out.find('\0')==std::string::npos;
}
bool readMetadata(uintptr_t map,std::vector<MetadataRow>&rows){
    MetadataHeader header;if(!readAt(map,0,header)||header.count>256||(header.count&&(!header.begin||header.begin%8||header.count>(UINTPTR_MAX-header.begin)/sizeof(MetadataRow))))return false;
    rows.reserve(header.count);for(size_t i=0,total=0;i<header.count;++i){const uintptr_t row=header.begin+i*sizeof(MetadataRow);std::string key,value;
        if(!readString(row,512,key)||!readString(row+0x18,65536,value)||key.empty()||(!rows.empty()&&rows.back().first>=key)||key.size()+value.size()>512*1024-total)return false;
        total+=key.size()+value.size();rows.emplace_back(std::move(key),std::move(value));}return true;
}
// Spotify schedules the second deck from fade_overlap, independently
// of the fade-in envelope. Transfer the two together on this exact pair.
bool incomingFadeKey(const std::string&key){
    // The prior recipe's speed ramp can outlive the old fade. Carry the
    // speed key (including its absence) with the exact incoming envelope.
    return key=="audio.speed_automation" || key=="audio.fade_overlap" || key.compare(0,sizeof("audio.fade_in_")-1,"audio.fade_in_")==0;
}
bool readIncomingFadeSnapshot(NSDictionary<NSString*,NSData*>*dictionary,std::vector<MetadataRow>&rows){
    if(!dictionary.count||dictionary.count>64)return false;size_t total=0;
    for(NSString*name in dictionary){const char*key=name.UTF8String;NSData*value=dictionary[name];
        if(!key||!incomingFadeKey(key)||value.length>65536||value.length>512*1024-total)return false;total+=value.length;
        std::string bytes;if(value.length)bytes.assign(static_cast<const char*>(value.bytes),value.length);rows.emplace_back(key,std::move(bytes));}
    std::sort(rows.begin(),rows.end());return true;
}

struct PendingPlan{std::string currentURI,currentUID,nextURI,nextUID;uint64_t revision=0,planID=0,expiresAt=0;std::vector<MetadataRow>baseline,projected;};
PendingPlan pendingPlan;
struct ProviderEvent{uint64_t planID=0,revision=0,hostTimeNs=0,projectedMapHash=0;bool advance=false,mapReadbackVerified=false;
    char currentURI[37]={},currentUID[257]={},nextURI[37]={},nextUID[257]={};};
ProviderEvent lastProviderEvent;
std::atomic<uint64_t>nextPlanID{1};
std::atomic_flag pendingLock=ATOMIC_FLAG_INIT;
std::atomic<uintptr_t>pendingOriginal{0},advanceOriginal{0};
std::atomic<bool>pendingArmed{false};
std::atomic<uint64_t>pendingCalls{0},pendingApplied{0},advanceCalls{0},advanceApplied{0};
std::atomic<bool>pendingReturnedMapVerified{false},advanceReturnedMapVerified{false};
std::atomic<bool>advanceReaderVerified{false};
std::atomic<const char*>advanceDetail{"idle"},pendingDetail{"idle"};
uint64_t projectedMapFingerprint(const std::vector<MetadataRow>&rows){
    uint64_t hash=1469598103934665603ULL;auto add=[&](const void*bytes,size_t length){const auto*p=static_cast<const uint8_t*>(bytes);
        for(size_t i=0;i<length;++i){hash^=p[i];hash*=1099511628211ULL;}};
    for(const auto&row:rows){add(row.first.data(),row.first.size());const uint8_t separator=0xff;add(&separator,1);add(row.second.data(),row.second.size());add(&separator,1);}
    return hash;
}
void recordProviderEvent(bool advance){
    ProviderEvent event;event.planID=pendingPlan.planID;event.revision=pendingPlan.revision;event.hostTimeNs=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    event.projectedMapHash=projectedMapFingerprint(pendingPlan.projected);event.advance=advance;event.mapReadbackVerified=true;
    std::memcpy(event.currentURI,pendingPlan.currentURI.c_str(),std::min(pendingPlan.currentURI.size(),sizeof(event.currentURI)-1));
    std::memcpy(event.currentUID,pendingPlan.currentUID.c_str(),std::min(pendingPlan.currentUID.size(),sizeof(event.currentUID)-1));
    std::memcpy(event.nextURI,pendingPlan.nextURI.c_str(),std::min(pendingPlan.nextURI.size(),sizeof(event.nextURI)-1));
    std::memcpy(event.nextUID,pendingPlan.nextUID.c_str(),std::min(pendingPlan.nextUID.size(),sizeof(event.nextUID)-1));lastProviderEvent=event;
}
extern "C" void SGAutoDJIncomingTransitionPendingForwarder(void);
extern "C" void SGAutoDJIncomingTransitionPendingInvoke(uintptr_t entry,void*owner,void*result);
extern "C" void SGAutoDJIncomingTransitionAdvanceForwarder(void);
extern "C" void SGAutoDJIncomingTransitionAdvanceInvoke(uintptr_t entry,void*owner,const void*arg1,const void*arg2,const void*arg3,const void*arg4,void*result);
extern "C" void SGAutoDJIncomingTransitionPendingBridge(void*owner,void*result,uintptr_t outer,uintptr_t returnPC);
extern "C" void SGAutoDJIncomingTransitionAdvanceBridge(void*owner,const void*arg1,const void*arg2,const void*arg3,const void*arg4,void*result,uintptr_t outer,uintptr_t returnPC);

bool installProviderSlot(uintptr_t table,uintptr_t entry,uintptr_t forward,std::atomic<uintptr_t>&original){
    const uintptr_t slot=image.address(table)+0x30,target=image.address(entry);uintptr_t actual=0;
    if(!image.contains(slot,8,false)||!readAt(slot,0,actual))return false;
    if(actual==forward)return original.load(std::memory_order_acquire)==target;
    if(actual!=target)return false;original.store(target,std::memory_order_release);return replaceSlot(slot,target,forward);
}
bool installPendingProjection(){
    const auto &prof=*image.profile;
    if(!image.verified||!verifiedCode(prof.pendingEntry,prof.pendingCode)||!verifiedCode(prof.metadataCreate,createCode)||!verifiedCode(prof.metadataMove,moveCode)||!verifiedCode(prof.metadataDestroy,destroyCode))return false;
    if(!installProviderSlot(prof.pendingTable,prof.pendingEntry,reinterpret_cast<uintptr_t>(&SGAutoDJIncomingTransitionPendingForwarder),pendingOriginal))return false;
    const bool advanceReady=verifiedCode(prof.advanceEntry,prof.advanceEntryCode)&&verifiedCode(prof.advanceLoadCurrent,prof.advanceLoadCurrentCode)&&
        verifiedCode(prof.advanceProviderCall,prof.advanceProviderCode)&&verifiedCode(prof.advanceReadReturn-sizeof(prof.advanceWrapperCode),prof.advanceWrapperCode)&&
        verifiedCode(prof.advanceProviderThunk,advanceThunkCode)&&installProviderSlot(prof.advanceTable,prof.advanceEntry,
            reinterpret_cast<uintptr_t>(&SGAutoDJIncomingTransitionAdvanceForwarder),advanceOriginal);
    advanceReaderVerified.store(advanceReady,std::memory_order_release);return true;
}
const char*projectPending(void*owner,uintptr_t outer,uintptr_t result,bool advance){
    const auto &prof=*image.profile;
    const size_t providerOffset=advance?0xE8:0x108;const uintptr_t providerTable=advance?prof.advanceTable:prof.pendingTable;uintptr_t provider=0;uint8_t active=0;
    if(!hasTable(outer,prof.outerTable)||!hasTable(reinterpret_cast<uintptr_t>(owner),providerTable)||!readAt(outer,providerOffset,provider)||
       provider!=reinterpret_cast<uintptr_t>(owner)||!readAt(outer,prof.outerActiveOffset,active)||active!=1||outer>UINTPTR_MAX-0x230)return "current-owner-unverified";
    if(pendingPlan.revision!=SGAutoDJControlEpochRead()||clock_gettime_nsec_np(CLOCK_UPTIME_RAW)>=pendingPlan.expiresAt){pendingArmed.store(false,std::memory_order_release);return "control-stale";}
    std::string uri,uid;if(!readString(outer+0x200,36,uri)||!readString(outer+0x218,256,uid))return "current-occurrence-unreadable";
    if(uri==pendingPlan.nextURI&&uid==pendingPlan.nextUID){pendingArmed.store(false,std::memory_order_release);return "incoming-occurrence-promoted";}
    if(uri!=pendingPlan.currentURI||uid!=pendingPlan.currentUID)return "current-occurrence-mismatch";
    uintptr_t destination=0;
    if(advance){uint8_t currentPresent=0;if(!readAt(result,prof.pendingStride,currentPresent)||currentPresent!=1)return "advance-current-row-unavailable";destination=result;}
    else{uintptr_t end=0;const size_t stride=prof.pendingStride;
        if(!readAt(result,prof.pendingBeginOffset,destination)||!readAt(result,prof.pendingEndOffset,end)||!destination||destination%8||end<destination||end-destination<stride||(end-destination)%stride||(end-destination)/stride>256)return "pending-vector-unverified";}
    if(!destination||destination>UINTPTR_MAX-prof.pendingStride||!readString(destination,36,uri)||!readString(destination+0x18,256,uid)||uri!=pendingPlan.nextURI||uid!=pendingPlan.nextUID)
        return advance?"advance-occurrence-mismatch":"first-forward-occurrence-mismatch";
    std::vector<MetadataRow>metadata,overlay;if(!readMetadata(destination+0x30,metadata)||!readMetadata(destination+prof.destinationOverlayOffset,overlay))return "pending-map-unreadable";
    if(std::any_of(overlay.begin(),overlay.end(),[](const MetadataRow&row){return incomingFadeKey(row.first);}))return "pending-overlay-has-fade";
    std::vector<MetadataRow>baseline;for(const auto&row:metadata)if(incomingFadeKey(row.first))baseline.push_back(row);
    if(baseline!=pendingPlan.baseline)return "pending-incoming-fade-baseline-mismatch";
    if(baseline==pendingPlan.projected)return advance?"advance-incoming-already-matches":"incoming-already-matches";
    metadata.erase(std::remove_if(metadata.begin(),metadata.end(),[](const MetadataRow&row){return incomingFadeKey(row.first);}),metadata.end());
    metadata.insert(metadata.end(),pendingPlan.projected.begin(),pendingPlan.projected.end());std::sort(metadata.begin(),metadata.end());
    using Create=void(*)(void*,const MetadataRow*const*,const MetadataRow*const*);using Move=void(*)(void*,void*);using Destroy=void(*)(void*);
    struct NativeMap{MetadataHeader bytes;Destroy destroy;bool live=false;~NativeMap()noexcept{if(live)destroy(&bytes);}}projected{{},reinterpret_cast<Destroy>(image.address(prof.metadataDestroy))};
    const MetadataRow*begin=metadata.data(),*finish=begin+metadata.size();reinterpret_cast<Create>(image.address(prof.metadataCreate))(&projected.bytes,&begin,&finish);projected.live=true;
    std::vector<MetadataRow>copied;if(!readMetadata(reinterpret_cast<uintptr_t>(&projected.bytes),copied)||copied!=metadata)return "pending-copy-mismatch";
    if(!pendingArmed.load(std::memory_order_acquire)||pendingPlan.revision!=SGAutoDJControlEpochRead())return "control-stale";
    reinterpret_cast<Move>(image.address(prof.metadataMove))(reinterpret_cast<void*>(destination+0x30),&projected.bytes);
    std::vector<MetadataRow>returned;
    if(!readMetadata(destination+0x30,returned)||returned!=metadata)return advance?"advance-returned-map-readback-mismatch":"pending-returned-map-readback-mismatch";
    recordProviderEvent(advance);
    (advance?advanceReturnedMapVerified:pendingReturnedMapVerified).store(true,std::memory_order_release);
    (advance?advanceApplied:pendingApplied).fetch_add(1,std::memory_order_relaxed);
    return advance?"advance-incoming-fade-projected":"incoming-fade-projected";
}
void projectProviderResult(void*owner,void*result,uintptr_t outer,uintptr_t returnPC,bool advance){
    const auto &prof=*image.profile;
    if(!pendingArmed.load(std::memory_order_acquire)||returnPC!=image.address(advance?prof.advanceReadReturn:prof.pendingReadReturn)||
       (advance&&!advanceReaderVerified.load(std::memory_order_acquire)))return;
    if(pendingLock.test_and_set(std::memory_order_acquire))return;
    if(pendingArmed.load(std::memory_order_relaxed)){(advance?advanceCalls:pendingCalls).fetch_add(1,std::memory_order_relaxed);
        const char*detail="pending-projection-exception";try{detail=projectPending(owner,outer,reinterpret_cast<uintptr_t>(result),advance);}catch(...){}
        (advance?advanceDetail:pendingDetail).store(detail,std::memory_order_release);}
    pendingLock.clear(std::memory_order_release);
}
}

extern "C" void SGAutoDJIncomingTransitionPendingBridge(void*owner,void*result,uintptr_t outer,uintptr_t returnPC){
    SGAutoDJIncomingTransitionPendingInvoke(pendingOriginal.load(std::memory_order_acquire),owner,result);
    projectProviderResult(owner,result,outer,returnPC,false);
}
extern "C" void SGAutoDJIncomingTransitionAdvanceBridge(void*owner,const void*arg1,const void*arg2,const void*arg3,const void*arg4,void*result,uintptr_t outer,uintptr_t returnPC){
    SGAutoDJIncomingTransitionAdvanceInvoke(advanceOriginal.load(std::memory_order_acquire),owner,arg1,arg2,arg3,arg4,result);
    projectProviderResult(owner,result,outer,returnPC,true);
}

NSDictionary<NSString*,NSData*> *SGAutoDJIncomingTransitionFadeSnapshot(uintptr_t row){
    std::vector<MetadataRow>rows;if(!row||row>UINTPTR_MAX-0x30||!readMetadata(row+0x30,rows))return nil;
    NSMutableDictionary<NSString*,NSData*>*result=[NSMutableDictionary dictionary];for(const auto&field:rows){if(!incomingFadeKey(field.first))continue;
        NSString*key=[[NSString alloc]initWithBytes:field.first.data() length:field.first.size() encoding:NSUTF8StringEncoding];if(!key)return nil;
        result[key]=[NSData dataWithBytes:field.second.data() length:field.second.size()];}return [result copy];
}
NSString *SGAutoDJIncomingTransitionArm(uint64_t revision,const char*currentURI,const char*currentUID,const char*nextURI,const char*nextUID,
    double validForSeconds,NSDictionary<NSString*,NSData*>*baseline,NSDictionary<NSString*,NSData*>*projected){
    if(!revision||revision!=SGAutoDJControlEpochRead()||!currentURI||!currentUID||!nextURI||!nextUID)return @"pending-provider-plan-invalid";
    // This lease expires at the bound transition horizon. Do not expire
    // early just because an intact track is longer than four minutes.
    if(!std::isfinite(validForSeconds)||validForSeconds<=0||validForSeconds>86460)
        return @"pending-provider-lease-window-invalid";
    const uint64_t expiresAt=clock_gettime_nsec_np(CLOCK_UPTIME_RAW)+static_cast<uint64_t>(validForSeconds*1e9);
    const uint64_t planID=nextPlanID.fetch_add(1,std::memory_order_relaxed);
    if(!planID)return @"pending-provider-plan-generation-exhausted";
    PendingPlan plan{currentURI,currentUID,nextURI,nextUID,revision,planID,expiresAt,{},{}};
    if(!readIncomingFadeSnapshot(baseline,plan.baseline)||!readIncomingFadeSnapshot(projected,plan.projected))return @"pending-provider-incoming-fade-unverified";
    if (baseline[@"audio.fade_overlap"] && !projected[@"audio.fade_overlap"])
        return @"pending-provider-missing-overlap";
    for (const auto &row : plan.projected) if (row.first=="audio.fade_overlap") {
        const auto &v=row.second;
        if (v.empty() || v.size()>5 || v.find_first_not_of("0123456789")!=std::string::npos)
            return @"pending-provider-invalid-overlap";
        int ms=0;
        for (char digit : v) ms=10*ms+(digit-'0');
        if (ms<250 || ms>32000) return @"pending-provider-overlap-out-of-range";
    }
    if(plan.currentURI.size()!=36||plan.nextURI.size()!=36||plan.currentUID.empty()||plan.nextUID.empty()||plan.currentUID.size()>256||plan.nextUID.size()>256||plan.currentUID==plan.nextUID)
        return @"pending-provider-identity-invalid";
    if(pendingLock.test_and_set(std::memory_order_acquire))return @"pending-provider-busy";pendingArmed.store(false,std::memory_order_release);
    if(!image.verified)image=nativeImage();
    const bool ready=image.verified&&installPendingProjection();
    if(ready){pendingPlan=std::move(plan);pendingCalls.store(0);pendingApplied.store(0);advanceCalls.store(0);advanceApplied.store(0);
        pendingReturnedMapVerified.store(false);advanceReturnedMapVerified.store(false);
        advanceDetail.store("idle");pendingDetail.store("armed");pendingArmed.store(true,std::memory_order_release);}
    pendingLock.clear(std::memory_order_release);return ready?nil:@"pending-provider-slot-or-map-abi-unverified";
}
void SGAutoDJIncomingTransitionStop(void){pendingArmed.store(false,std::memory_order_release);}
NSDictionary *SGAutoDJIncomingTransitionStatus(void){
    ProviderEvent event;uint64_t planID=0,revision=0;char currentURI[37]={},currentUID[257]={},nextURI[37]={},nextUID[257]={};
    if(!pendingLock.test_and_set(std::memory_order_acquire)){
        event=lastProviderEvent;planID=pendingPlan.planID;revision=pendingPlan.revision;
        std::memcpy(currentURI,pendingPlan.currentURI.c_str(),std::min(pendingPlan.currentURI.size(),sizeof(currentURI)-1));
        std::memcpy(currentUID,pendingPlan.currentUID.c_str(),std::min(pendingPlan.currentUID.size(),sizeof(currentUID)-1));
        std::memcpy(nextURI,pendingPlan.nextURI.c_str(),std::min(pendingPlan.nextURI.size(),sizeof(nextURI)-1));
        std::memcpy(nextUID,pendingPlan.nextUID.c_str(),std::min(pendingPlan.nextUID.size(),sizeof(nextUID)-1));
        pendingLock.clear(std::memory_order_release);
    }
    NSDictionary*providerEvent=event.planID?@{@"planID":@(event.planID),@"controlRevision":@(event.revision),@"hostTimeNs":@(event.hostTimeNs),
        @"provider":event.advance?@"advance":@"pending",@"outgoingURI":[NSString stringWithUTF8String:event.currentURI],
        @"outgoingUID":[NSString stringWithUTF8String:event.currentUID],@"incomingURI":[NSString stringWithUTF8String:event.nextURI],
        @"incomingUID":[NSString stringWithUTF8String:event.nextUID],@"projectedFadeFingerprintFNV64":[NSString stringWithFormat:@"%016llx",(unsigned long long)event.projectedMapHash],
        @"returnedCopyMapVerified":@(event.mapReadbackVerified),@"rendererVerified":@NO,@"effectRenderVerified":@NO}:@{};
    return @{@"snapshotAvailable":@(planID!=0),@"armed":@(pendingArmed.load()),@"calls":@(pendingCalls.load()),@"applied":@(pendingApplied.load()),@"detail":@(pendingDetail.load()),
        @"planID":@(planID),@"controlRevision":@(revision),@"outgoingURI":[NSString stringWithUTF8String:currentURI]?:@"",
        @"outgoingUID":[NSString stringWithUTF8String:currentUID]?:@"",@"incomingURI":[NSString stringWithUTF8String:nextURI]?:@"",
        @"incomingUID":[NSString stringWithUTF8String:nextUID]?:@"",@"lastProviderConsumption":providerEvent,
        @"returnedMapVerified":@(pendingReturnedMapVerified.load()),
        @"advanceReturnedMapVerified":@(advanceReturnedMapVerified.load()),
        @"advanceReaderVerified":@(advanceReaderVerified.load()),@"advanceReads":@(advanceCalls.load()),@"advanceApplied":@(advanceApplied.load()),@"advanceDetail":@(advanceDetail.load())};
}
NSDictionary *SGAutoDJIncomingTransitionStatusForPair(uint64_t revision,const char*currentURI,const char*currentUID,
    const char*nextURI,const char*nextUID,NSDictionary<NSString*,NSData*>*expectedProjectedFade){
    if(!revision||!currentURI||!currentUID||!nextURI||!nextUID||!expectedProjectedFade)
        return @{@"available":@NO,@"reason":@"pair-arguments-invalid"};
    std::vector<MetadataRow>expectedRows;
    if(!readIncomingFadeSnapshot(expectedProjectedFade,expectedRows))return @{@"available":@NO,@"reason":@"expected-fade-unverified"};
    if(pendingLock.test_and_set(std::memory_order_acquire))return @{@"available":@NO,@"reason":@"pair-status-busy"};
    const bool matches=pendingPlan.revision==revision&&pendingPlan.currentURI==currentURI&&pendingPlan.currentUID==currentUID&&
        pendingPlan.nextURI==nextURI&&pendingPlan.nextUID==nextUID;
    const bool plannedMapMatches=matches&&pendingPlan.projected==expectedRows;
    const bool armed=pendingArmed.load(std::memory_order_acquire);
    const uint64_t calls=pendingCalls.load(std::memory_order_relaxed),applied=pendingApplied.load(std::memory_order_relaxed);
    const uint64_t advanceReads=advanceCalls.load(std::memory_order_relaxed),advanceCount=advanceApplied.load(std::memory_order_relaxed);
    const bool returned=pendingReturnedMapVerified.load(std::memory_order_acquire);
    const bool advanceReturned=advanceReturnedMapVerified.load(std::memory_order_acquire);
    const ProviderEvent event=lastProviderEvent;
    const uint64_t matchedPlanID=plannedMapMatches?pendingPlan.planID:0;
    const bool providerEventMatches=plannedMapMatches&&event.planID==pendingPlan.planID&&event.mapReadbackVerified&&
        event.projectedMapHash==projectedMapFingerprint(pendingPlan.projected);
    const char*detail=pendingDetail.load(std::memory_order_acquire);
    NSString*detailString=[NSString stringWithUTF8String:detail?detail:"unknown"]?:@"unknown";
    pendingLock.clear(std::memory_order_release);
    NSDictionary*providerEvent=providerEventMatches?@{@"planID":@(event.planID),@"controlRevision":@(event.revision),
        @"hostTimeNs":@(event.hostTimeNs),@"provider":event.advance?@"advance":@"pending",
        @"outgoingURI":[NSString stringWithUTF8String:event.currentURI],@"outgoingUID":[NSString stringWithUTF8String:event.currentUID],
        @"incomingURI":[NSString stringWithUTF8String:event.nextURI],@"incomingUID":[NSString stringWithUTF8String:event.nextUID],
        @"projectedFadeFingerprintFNV64":[NSString stringWithFormat:@"%016llx",(unsigned long long)event.projectedMapHash],
        @"returnedCopyMapVerified":@YES,@"rendererVerified":@NO,@"effectRenderVerified":@NO}:@{};
    return @{@"available":@YES,@"readOnly":@YES,@"exactPairMatches":@(matches),@"exactPlanMatches":@(plannedMapMatches),
        @"armed":@(plannedMapMatches&&armed),
        @"calls":@(plannedMapMatches?calls:0),@"applied":@(plannedMapMatches?applied:0),
        @"returnedCopyMapVerified":@(plannedMapMatches&&(returned||advanceReturned)),
        @"planID":@(matchedPlanID),@"providerConsumptionEventMatches":@(providerEventMatches),
        @"providerConsumptionEvent":providerEvent,
        @"pendingReturnedCopyMapVerified":@(plannedMapMatches&&returned),
        @"advanceReturnedCopyMapVerified":@(plannedMapMatches&&advanceReturned),
        @"advanceReads":@(plannedMapMatches?advanceReads:0),@"advanceApplied":@(plannedMapMatches?advanceCount:0),
        @"detail":!matches?@"different-pair-or-revision":!plannedMapMatches?@"different-projected-map":
            returned?detailString:advanceReturned?@"advance-returned-map-verified":detailString,
        @"queueRowMutationClaimed":@NO,@"rendererVerified":@NO,@"effectRenderVerified":@NO};
}
