#if SG_DRIVER
#import "SGNativeRecipeGateProbe.h"
#include "SGNativeRecipeGateOccurrence.h"
#include <memory>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#if SG_DRIVER
#include <atomic>
#include <cstddef>
#include <cstdint>

// Scratch only. The integrating owner must validate the actual main Mach-O UUID,
// exact slot/prologue and immutable tail target before installing/arming anything.
// This core never installs hooks or calls Spotify getters. Pair correlation has
// no UID/session authority. Read must be a bounded nonthrowing VM-copy function.
namespace recipe_gate_draft {
using Read = bool (*)(uintptr_t, void *, size_t); // Required nonthrowing by integration contract (C++14).
using Entry=gate_occurrence_draft::Entry;
static_assert(sizeof(Entry)==288,"ASM spill size including read-only native selection registers");
static_assert(offsetof(Entry,q)==96 && offsetof(Entry,entrySP)==248,"ASM frame offsets");
struct ImageProof {
    uintptr_t base=0;
    uint8_t uuid[16]={};
    bool exactSlotAndCodeVerified=false;
};
struct Event {
    bool closureVerified=false, uriAReadable=false, uriBReadable=false;
    bool uriAMatches=false, uriBMatches=false, pairMatches=false;
    bool analysisPointersRead=false, analysisAReadable=false, analysisBReadable=false;
    bool analysisAPresenceCanonical=false, analysisBPresenceCanonical=false;
    bool analysisAPresent=false, analysisBPresent=false;
    bool mixabilityAKnown=false, mixabilityBKnown=false, mixabilityABit0=false, mixabilityBBit0=false;
    bool mixabilityGatePasses=false, durationInspected=false, durationAReadable=false, durationBReadable=false;
    bool durationAPresenceCanonical=false, durationBPresenceCanonical=false;
    bool durationAPresent=false, durationBPresent=false, durationGatePasses=false;
    bool recipeLengthKnown=false, recipePresent=false;
    uint64_t recipeBytes=0;
};
struct Record {
    uint64_t sequence=0;
    Event value;
};
class Recorder {
public:
    bool arm(const ImageProof &,const char *uriA,size_t aBytes,const char *uriB,size_t bBytes,Read) noexcept;
    void stop() noexcept;
    bool isArmed() const noexcept {return active.load(std::memory_order_acquire);}
    void observe(const Entry &) noexcept;
    size_t copy(Record *out,size_t capacity,uint64_t &dropped,bool *available=nullptr) noexcept;
private:
    std::atomic_flag lock=ATOMIC_FLAG_INIT;
    std::atomic<bool> active{false};
    std::atomic<uint64_t> lost{0};
    uintptr_t table=0,target=0;
    Read read=nullptr;
    char expectedA[36]={},expectedB[36]={};
    size_t count=0;
    Record records[64]={};
    bool copyAt(uintptr_t,size_t,void *,size_t) const noexcept;
    bool uriMatches(uintptr_t,const char *,bool &) const noexcept;
    bool stringHeader(uintptr_t,uintptr_t &,uint64_t &) const noexcept;
    Event capture(const Entry &) const noexcept;
};
} // namespace

#endif

#if SG_DRIVER
#include <cstring>
#include <limits>
namespace recipe_gate_draft {
namespace {
constexpr uint8_t expectedUUID[16]={0xFB,0xCE,0x22,0xC1,0x7E,0x1B,0x3E,0x0D,0x9B,0xE8,0x66,0xFF,0x92,0x91,0x94,0x3E};
constexpr uintptr_t preferred=0x100000000,tableVA=0x10CA3E370,targetVA=0x1019EF384;
bool uri(const char *p,size_t n) noexcept {
    if(!p || n!=36 || std::memcmp(p,"spotify:track:",14))return false;
    for(size_t i=14;i<n;++i)if(!((p[i]>='0'&&p[i]<='9')||(p[i]>='A'&&p[i]<='Z')||(p[i]>='a'&&p[i]<='z')))return false;
    return true;
}
}
bool Recorder::arm(const ImageProof &image,const char *a,size_t na,const char *b,size_t nb,Read reader) noexcept {
    active.store(false,std::memory_order_release);
    if(!image.exactSlotAndCodeVerified || std::memcmp(image.uuid,expectedUUID,16) || !image.base ||
       image.base>UINTPTR_MAX-(tableVA-preferred) || !reader || !uri(a,na) || !uri(b,nb))return false;
    if(lock.test_and_set(std::memory_order_acquire))return false;
    active.store(false,std::memory_order_release);
    table=image.base+tableVA-preferred;target=image.base+targetVA-preferred;read=reader;
    std::memcpy(expectedA,a,36);std::memcpy(expectedB,b,36);count=0;lost.store(0,std::memory_order_relaxed);
    active.store(true,std::memory_order_release);lock.clear(std::memory_order_release);return true;
}
void Recorder::stop() noexcept {active.store(false,std::memory_order_release);}
bool Recorder::copyAt(uintptr_t p,size_t offset,void *out,size_t n) const noexcept {
    return p && n && n<=36 && p<=UINTPTR_MAX-offset && p+offset<=UINTPTR_MAX-n && read(p+offset,out,n);
}
bool Recorder::stringHeader(uintptr_t p,uintptr_t &data,uint64_t &bytes) const noexcept {
    if(p%8)return false;
    uint8_t header[24];if(!copyAt(p,0,header,sizeof(header)))return false;
    // Verified native arm64 libc++ layout: short count at23; long pointer0/length8.
    if(header[23]&0x80){std::memcpy(&data,header,8);std::memcpy(&bytes,header+8,8);if(bytes&&!data)return false;}
    else {bytes=header[23];if(bytes>22)return false;data=p;}
    return true;
}
bool Recorder::uriMatches(uintptr_t p,const char *expected,bool &known) const noexcept {
    uintptr_t data=0;uint64_t n=0;known=stringHeader(p,data,n);
    if(!known || n!=36)return false;
    char bytes[36];known=copyAt(data,0,bytes,36);return known&&!std::memcmp(bytes,expected,36);
}
Event Recorder::capture(const Entry &entry) const noexcept {
    Event e;uintptr_t vt=0,fn=0;
    if(entry.x[0]%8 || !copyAt(entry.x[0],0,&vt,8) || vt!=table ||
       !copyAt(entry.x[0],8,&fn,8) || fn!=target)return e;
    e.closureVerified=true;
    e.uriAMatches=uriMatches(entry.x[1],expectedA,e.uriAReadable);
    e.uriBMatches=uriMatches(entry.x[2],expectedB,e.uriBReadable);
    e.pairMatches=e.uriAMatches&&e.uriBMatches;if(!e.pairMatches)return e;
    uintptr_t a=0,b=0;
    if(entry.entrySP%16 || !copyAt(entry.entrySP,0x10,&a,8) || !copyAt(entry.entrySP,0x18,&b,8) || a%8 || b%8)return e;
    e.analysisPointersRead=true;uint8_t ap=0,av=0,bp=0,bv=0;
    e.analysisAReadable=copyAt(a,0xB0,&ap,1)&&copyAt(a,0xA0,&av,1);
    e.analysisBReadable=copyAt(b,0xB0,&bp,1)&&copyAt(b,0xA0,&bv,1);
    if(e.analysisAReadable){e.analysisAPresenceCanonical=ap<=1;e.analysisAPresent=ap==1;e.mixabilityAKnown=ap==1;e.mixabilityABit0=(av&1)!=0;}
    if(e.analysisBReadable){e.analysisBPresenceCanonical=bp<=1;e.analysisBPresent=bp==1;e.mixabilityBKnown=bp==1;e.mixabilityBBit0=(bv&1)!=0;}
    e.mixabilityGatePasses=e.analysisAReadable&&e.analysisBReadable&&e.analysisAPresent&&e.analysisBPresent&&e.mixabilityABit0&&e.mixabilityBBit0;
    // Match the original early-out order: never inspect later optional/recipe
    // operands when native would already reject the Mixability gate.
    if(!e.mixabilityGatePasses)return e;
    e.durationInspected=true;uint8_t da=0,db=0;
    e.durationAReadable=copyAt(entry.x[6],8,&da,1);e.durationBReadable=copyAt(entry.x[7],8,&db,1);
    if(e.durationAReadable){e.durationAPresenceCanonical=da<=1;e.durationAPresent=da==1;}
    if(e.durationBReadable){e.durationBPresenceCanonical=db<=1;e.durationBPresent=(db&1)!=0;}
    e.durationGatePasses=e.durationAReadable&&e.durationBReadable&&e.durationAPresent&&e.durationBPresent;
    if(!e.durationGatePasses)return e;
    // Read ONLY discriminator/count and, for a long string, its size word.
    // Copying the whole24-byte object would read short-string recipe contents.
    uint8_t tag=0;uint64_t bytes=0;
    if(entry.x[5]%8 || !copyAt(entry.x[5],23,&tag,1))return e;
    if(tag&0x80)e.recipeLengthKnown=copyAt(entry.x[5],8,&bytes,8)&&bytes<=65536;
    else {bytes=tag;e.recipeLengthKnown=bytes<=22;}
    if(e.recipeLengthKnown)e.recipeBytes=bytes;
    e.recipePresent=e.recipeLengthKnown&&bytes!=0; // Recipe storage is NEVER copied/read.
    return e;
}
void Recorder::observe(const Entry &entry) noexcept {
    if(!active.load(std::memory_order_acquire))return;
    if(lock.test_and_set(std::memory_order_acquire)){lost.fetch_add(1,std::memory_order_relaxed);return;}
    if(active.load(std::memory_order_relaxed)){
        if(count<64){records[count].sequence=count+1;records[count].value=capture(entry);++count;}
        else lost.fetch_add(1,std::memory_order_relaxed);
    }
    lock.clear(std::memory_order_release);
}
size_t Recorder::copy(Record *out,size_t capacity,uint64_t &dropped,bool *available) noexcept {
    if(available)*available=false;
    if(!out || lock.test_and_set(std::memory_order_acquire))return 0;
    if(available)*available=true;
    size_t n=count<capacity?count:capacity;std::memcpy(out,records,n*sizeof(Record));
    dropped=lost.load(std::memory_order_relaxed);lock.clear(std::memory_order_release);return n;
}
} // namespace

#endif


extern "C" bool SGRecipeGateReadVM(uintptr_t address,void *output,size_t bytes) noexcept {
    if(!address || !output || !bytes || bytes>36 || address>UINTPTR_MAX-bytes)return false;
#if SG_NRG_TESTING
    extern bool SGRecipeGateTestRead(uintptr_t,void *,size_t) noexcept;
    return SGRecipeGateTestRead(address,output,bytes);
#else
    vm_size_t copied=0;
    return vm_read_overwrite(mach_task_self(),address,bytes,reinterpret_cast<vm_address_t>(output),&copied)==KERN_SUCCESS&&copied==bytes;
#endif
}
#ifndef SG_NRG_CORE_ONLY
extern "C" {
__attribute__((visibility("hidden"))) uintptr_t SGNativeRecipeGateOriginalTarget=0;
void SGNativeRecipeGateForwarder(void);
}
namespace {
using recipe_gate_draft::Recorder;
constexpr uintptr_t kBase=0x100000000,kTable=0x10CA3E370,kWrapper=0x1096F659C,kCallee=0x1019EF384,kFactory=0x1096F233C;
constexpr uint8_t kUUID[16]={0xFB,0xCE,0x22,0xC1,0x7E,0x1B,0x3E,0x0D,0x9B,0xE8,0x66,0xFF,0x92,0x91,0x94,0x3E};
constexpr uint32_t kWrapperCode[2]={0xD10183FF,0xA9057BFD},kCalleeCode[2]={0x6DB923E9,0xA9016FFC};
constexpr uint32_t kFactoryCode[6]={0x90019A68,0x910DC108,0xB0FC17E9,0x910E1129,0xF9016BE8,0xF9016FE9};
Recorder recorder;
struct Image {
    uintptr_t base=0,slot=0,target=0;
    bool valid=false;
    uintptr_t address(uintptr_t va)const noexcept{return base+va-kBase;}
};
struct Region {uintptr_t start=0;size_t bytes=0;vm_prot_t protection=0;};
bool installedEver=false,protectionFailure=false;
const char *lastReason="not-started";
Image installedImage;
#if SG_NRG_TESTING
const mach_header_64 *testHeader() noexcept;
bool testRegion(uintptr_t,Region &) noexcept;
bool testProtect(uintptr_t,size_t,vm_prot_t) noexcept;
bool testCAS(uintptr_t,uintptr_t,uintptr_t) noexcept;
#endif
bool copyVM(uintptr_t p,void *out,size_t bytes) noexcept {
    if(!p || !out || p>UINTPTR_MAX-bytes)return false;
    auto dst=static_cast<uint8_t *>(out);
    for(size_t offset=0;offset<bytes;){size_t n=bytes-offset;if(n>36)n=36;
        if(!SGRecipeGateReadVM(p+offset,dst+offset,n))return false;offset+=n;}
    return true;
}
bool inSegment(const Image &image,const segment_command_64 &s,uintptr_t p,size_t bytes,bool code) noexcept {
    if(s.vmaddr<kBase || s.vmaddr-kBase>UINTPTR_MAX-image.base)return false;
    uintptr_t start=image.address(s.vmaddr);
    bool permissions=(s.initprot&VM_PROT_READ) && (code ? (s.initprot&VM_PROT_EXECUTE) : !(s.initprot&VM_PROT_EXECUTE));
    return permissions && p>=start && p-start<=s.vmsize && bytes<=s.vmsize-(p-start);
}
Image nativeImage() noexcept {
    Image image;
#if SG_NRG_TESTING
    const auto header=testHeader();
#else
    const auto header=reinterpret_cast<const mach_header_64 *>(_dyld_get_image_header(0));
#endif
    mach_header_64 h={};image.base=reinterpret_cast<uintptr_t>(header);
    if(!copyVM(image.base,&h,sizeof(h)) || h.magic!=MH_MAGIC_64 || h.cputype!=CPU_TYPE_ARM64 || h.filetype!=MH_EXECUTE ||
       !h.ncmds || h.ncmds>512 || h.sizeofcmds>1024*1024 || h.sizeofcmds<sizeof(load_command) ||
       image.base>UINTPTR_MAX-sizeof(h)-h.sizeofcmds || image.base>UINTPTR_MAX-(kTable+0x30-kBase))return Image{};
    image.slot=image.address(kTable+0x30);image.target=image.address(kWrapper);
    uintptr_t command=image.base+sizeof(h);size_t left=h.sizeofcmds;
    bool uuid=false,text=false,table=false,wrapper=false,callee=false,factory=false;
    for(uint32_t i=0;i<h.ncmds;++i){
        load_command lc={};if(left<sizeof(lc)||!copyVM(command,&lc,sizeof(lc))||lc.cmdsize<sizeof(lc)||lc.cmdsize>left||lc.cmdsize%8)return Image{};
        if(lc.cmd==LC_UUID){uuid_command u={};if(uuid||lc.cmdsize<sizeof(u)||!copyVM(command,&u,sizeof(u))||std::memcmp(u.uuid,kUUID,16))return Image{};uuid=true;}
        if(lc.cmd==LC_SEGMENT_64){
            segment_command_64 s={};if(lc.cmdsize<sizeof(s)||!copyVM(command,&s,sizeof(s))||s.nsects>4096||
               static_cast<uint64_t>(s.nsects)*sizeof(section_64)>lc.cmdsize-sizeof(s))return Image{};
            if(!std::strncmp(s.segname,"__TEXT",16))text=s.vmaddr==kBase;
            table=table||inSegment(image,s,image.slot,sizeof(uintptr_t),false);
            wrapper=wrapper||inSegment(image,s,image.target,sizeof(kWrapperCode),true);
            callee=callee||inSegment(image,s,image.address(kCallee),sizeof(kCalleeCode),true);
            factory=factory||inSegment(image,s,image.address(kFactory),sizeof(kFactoryCode),true);
        }
        command+=lc.cmdsize;left-=lc.cmdsize;
    }
    if(left||!uuid||!text||!table||!wrapper||!callee||!factory)return Image{};
    uint32_t w[2],c[2],f[6];
    if(!copyVM(image.target,w,sizeof(w))||std::memcmp(w,kWrapperCode,sizeof(w))||
       !copyVM(image.address(kCallee),c,sizeof(c))||std::memcmp(c,kCalleeCode,sizeof(c))||
       !copyVM(image.address(kFactory),f,sizeof(f))||std::memcmp(f,kFactoryCode,sizeof(f)))return Image{};
    image.valid=true;return image;
}
bool regionAt(uintptr_t address,Region &result) noexcept {
#if SG_NRG_TESTING
    return testRegion(address,result);
#else
    vm_address_t region=address;vm_size_t bytes=0;vm_region_basic_info_data_64_t info={};
    mach_msg_type_number_t count=VM_REGION_BASIC_INFO_COUNT_64;mach_port_t object=MACH_PORT_NULL;
    kern_return_t kr=vm_region_64(mach_task_self(),&region,&bytes,VM_REGION_BASIC_INFO_64,reinterpret_cast<vm_region_info_t>(&info),&count,&object);
    if(object)mach_port_deallocate(mach_task_self(),object);
    if(kr!=KERN_SUCCESS)return false;
    result={region,bytes,info.protection};return true;
#endif
}
bool protect(uintptr_t page,size_t bytes,vm_prot_t flags) noexcept {
#if SG_NRG_TESTING
    return testProtect(page,bytes,flags);
#else
    return vm_protect(mach_task_self(),page,bytes,FALSE,flags)==KERN_SUCCESS;
#endif
}
bool replace(uintptr_t slot,uintptr_t expected,uintptr_t value) noexcept {
#if SG_NRG_TESTING
    return testCAS(slot,expected,value);
#else
    return __atomic_compare_exchange_n(reinterpret_cast<uintptr_t *>(slot),&expected,value,false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE);
#endif
}
bool ownsSlot() noexcept {
    uintptr_t current=0;
    return installedImage.valid && copyVM(installedImage.slot,&current,sizeof(current)) &&
        current==reinterpret_cast<uintptr_t>(&SGNativeRecipeGateForwarder) &&
        __atomic_load_n(&SGNativeRecipeGateOriginalTarget,__ATOMIC_ACQUIRE)==installedImage.target;
}
bool install(const Image &image) noexcept {
    recorder.stop();
    if(!image.valid){lastReason="native-image-or-code-mismatch";return false;}
    if(protectionFailure){lastReason="prior-protection-restore-failed";return false;}
    uintptr_t current=0;if(image.slot%8||!copyVM(image.slot,&current,sizeof(current))){lastReason="unreadable-or-unaligned-slot";return false;}
    uintptr_t ours=reinterpret_cast<uintptr_t>(&SGNativeRecipeGateForwarder);
    if(current==ours){
        bool valid=installedEver && installedImage.base==image.base && ownsSlot();
        lastReason=valid?"installed":"unowned-observer-slot";return valid;
    }
    if(current!=image.target){lastReason="foreign-slot";return false;}
    Region r;if(!regionAt(image.slot,r)||!(r.protection&VM_PROT_READ)||(r.protection&VM_PROT_EXECUTE)||
        image.slot<r.start||r.bytes<8||image.slot-r.start>r.bytes-8){lastReason="slot-region-unverified";return false;}
    if(!vm_page_size){lastReason="slot-page-unverified";return false;}
    const uintptr_t page=image.slot-(image.slot%vm_page_size);
    if( page>UINTPTR_MAX-vm_page_size || page<r.start || vm_page_size>r.bytes-(page-r.start)){
        lastReason="slot-page-unverified";return false;}
    uintptr_t original=__atomic_load_n(&SGNativeRecipeGateOriginalTarget,__ATOMIC_ACQUIRE);
    if(original && original!=image.target){lastReason="immutable-original-mismatch";return false;}
    // Publish once BEFORE the vtable CAS. It is never cleared, including on error.
    if(!original)__atomic_store_n(&SGNativeRecipeGateOriginalTarget,image.target,__ATOMIC_RELEASE);
    bool change=!(r.protection&VM_PROT_WRITE);
    if(change&&!protect(page,vm_page_size,r.protection|VM_PROT_WRITE|VM_PROT_COPY)){lastReason="slot-write-protection-refused";return false;}
    bool swapped=replace(image.slot,image.target,ours);
    bool restored=!change||protect(page,vm_page_size,r.protection);
    if(!restored)protectionFailure=true;
    uintptr_t actual=0;bool copied=copyVM(image.slot,&actual,sizeof(actual));
    if(swapped && copied && actual==ours){installedEver=true;installedImage=image;}
    if(!restored){lastReason="slot-protection-restore-failed";return false;}
    if(!swapped){lastReason="slot-cas-refused";return false;}
    if(!copied||actual!=ours){lastReason="slot-readback-mismatch";return false;}
    lastReason="installed";return true;
}
NSDictionary *eventJSON(const recipe_gate_draft::Record &r){
    const auto &e=r.value;
    return @{@"sequence":@(r.sequence),@"closureVerified":@(e.closureVerified),@"pairMatches":@(e.pairMatches),
        @"uriAReadable":@(e.uriAReadable),@"uriBReadable":@(e.uriBReadable),@"uriAMatches":@(e.uriAMatches),@"uriBMatches":@(e.uriBMatches),
        @"analysisPointersRead":@(e.analysisPointersRead),@"mixabilityGatePasses":@(e.mixabilityGatePasses),
        @"analysisA":@{@"readable":@(e.analysisAReadable),@"presenceCanonical":@(e.analysisAPresenceCanonical),@"present":@(e.analysisAPresent),@"known":@(e.mixabilityAKnown),@"mixable":@(e.mixabilityABit0)},
        @"analysisB":@{@"readable":@(e.analysisBReadable),@"presenceCanonical":@(e.analysisBPresenceCanonical),@"present":@(e.analysisBPresent),@"known":@(e.mixabilityBKnown),@"mixable":@(e.mixabilityBBit0)},
        @"durationInspected":@(e.durationInspected),@"durationGatePasses":@(e.durationGatePasses),
        @"durationA":@{@"readable":@(e.durationAReadable),@"presenceCanonical":@(e.durationAPresenceCanonical),@"present":@(e.durationAPresent)},
        @"durationB":@{@"readable":@(e.durationBReadable),@"presenceCanonical":@(e.durationBPresenceCanonical),@"present":@(e.durationBPresent)},
        @"recipeLengthKnown":@(e.recipeLengthKnown),@"recipePresent":@(e.recipePresent),@"recipeBytes":e.recipeLengthKnown?@(e.recipeBytes):(id)NSNull.null};
}
NSDictionary *status(NSString **error){
    bool owned=ownsSlot();if(!owned)recorder.stop();
    recipe_gate_draft::Record records[64];uint64_t dropped=0;bool available=false;size_t count=recorder.copy(records,64,dropped,&available);
    NSMutableArray *events=[NSMutableArray arrayWithCapacity:count];for(size_t i=0;i<count;++i)[events addObject:eventJSON(records[i])];
    NSDictionary *result=@{@"installed":@(owned),@"installedEver":@(installedEver),@"armed":@(recorder.isArmed()),@"reason":@(lastReason),
        @"protectionRestoreFailed":@(protectionFailure),@"pairOnlyCorrelation":@YES,@"uidSessionVerified":@NO,
        @"observationOnly":@YES,@"recipeContentsRead":@NO,@"nativeGettersCalled":@NO,@"nativeResultInterpreted":@NO,
        @"snapshotAvailable":@(available),@"capacity":@64,@"count":@(count),@"dropped":@(dropped),@"events":events};
    NSData *bytes=[NSJSONSerialization dataWithJSONObject:result options:0 error:nil];
    if(!bytes||bytes.length>65536){if(error)*error=@"Gate snapshot exceeds its64KiB budget";return nil;}
    return result;
}
NSDictionary *commandOnMain(NSDictionary *params,NSString **error){
    NSCAssert(NSThread.isMainThread,@"Gate commands run on main");
    NSString *action=[params[@"action"] isKindOfClass:NSString.class]?params[@"action"]:@"status";
    if([action isEqual:@"stop"]){recorder.stop();lastReason="stopped";return status(error);}
    if([action isEqual:@"status"])return status(error);
    if(![action isEqual:@"start"]){if(error)*error=@"Use action start, stop or status";return nil;}
    recorder.stop();
    id a=params[@"uriA"],b=params[@"uriB"];
    NSData *ad=[a isKindOfClass:NSString.class]?[a dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO]:nil;
    NSData *bd=[b isKindOfClass:NSString.class]?[b dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO]:nil;
    if(!ad||!bd||!recipe_gate_draft::uri(static_cast<const char *>(ad.bytes),ad.length)||!recipe_gate_draft::uri(static_cast<const char *>(bd.bytes),bd.length)){if(error)*error=@"Start requires two exact Spotify track URIs";return nil;}
    Image image=nativeImage();
    if(!install(image)){if(error)*error=@(lastReason);return nil;}
    recipe_gate_draft::ImageProof proof;proof.base=image.base;std::memcpy(proof.uuid,kUUID,16);proof.exactSlotAndCodeVerified=true;
    if(!recorder.arm(proof,static_cast<const char *>(ad.bytes),ad.length,static_cast<const char *>(bd.bytes),bd.length,SGRecipeGateReadVM)){
        lastReason="invalid-pair-or-recorder-busy";if(error)*error=@(lastReason);return nil;}
    lastReason="armed-pair-only";return status(error);
}
} // anonymous namespace
extern "C" __attribute__((visibility("hidden")))
uintptr_t SGNativeRecipeGateObserve(recipe_gate_draft::Entry *entry) noexcept {
    if(entry && reinterpret_cast<uintptr_t>(entry)%16==0){
        recorder.observe(*entry);
        return SGNativeRecipeGateOccurrenceObserve(entry);
    }
    return 0;
}
BOOL SGNativeRecipeGateInstallObservation(void) {
    if (!NSThread.isMainThread || protectionFailure) return NO;
    return ownsSlot() || install(nativeImage());
}

NSDictionary *SGNativeRecipeGateProbeCommand(NSDictionary *params,NSString **error){
    if(error)*error=nil;
    if(![params isKindOfClass:NSDictionary.class] || params.count>3){if(error)*error=@"Expected bounded gate command parameters";return nil;}
    NSMutableDictionary *bounded=[NSMutableDictionary dictionary];
    for(id key in params){
        if(![key isKindOfClass:NSString.class]||![@[@"action",@"uriA",@"uriB"] containsObject:key]||![params[key] isKindOfClass:NSString.class]){
            if(error)*error=@"Unexpected gate command parameter or nonstring value";return nil;}
        size_t cap=[key isEqual:@"action"]?16:36;
        if([params[key] length]>cap){if(error)*error=@"Gate command string exceeds its bound";return nil;}
        NSData *v=[params[key] dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
        if(!v||v.length>cap||std::memchr(v.bytes,0,v.length)){if(error)*error=@"Gate command string exceeds its bound";return nil;}
        bounded[[key copy]]=[params[key] copy];
    }
    NSDictionary *request=[bounded copy];
    if(NSThread.isMainThread)return commandOnMain(request,error);
    struct RequestState {std::atomic<int> phase{0};}; // queued0,running1,finished2,cancelled3
    auto state=std::make_shared<RequestState>();dispatch_semaphore_t done=dispatch_semaphore_create(0);
    __block NSDictionary *result;__block NSString *failure;
    dispatch_async(dispatch_get_main_queue(),^{
        int queued=0;
        if(state->phase.compare_exchange_strong(queued,1,std::memory_order_acq_rel)){
            result=commandOnMain(request,&failure);state->phase.store(2,std::memory_order_release);
        }
        dispatch_semaphore_signal(done);
    });
    if(dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC))){
        int queued=0;bool cancelled=state->phase.compare_exchange_strong(queued,3,std::memory_order_acq_rel);
        if(error)*error=cancelled?@"Main-thread gate command cancelled before execution":@"Gate command timed out after admission; acceptance is unknown, inspect status";
        return nil;
    }
    if(error)*error=failure;return result;
}
#endif // SG_NRG_CORE_ONLY
#endif // SG_DRIVER
