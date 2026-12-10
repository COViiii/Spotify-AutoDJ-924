#if SG_DRIVER
#include "SGNativeCalculationScopeInstall.h"
#include <atomic>
#include <cstring>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach/mach.h>
#include <mach/vm_region.h>
extern "C" {extern uintptr_t SGNativeCalculationScopeOriginalTarget;void SGNativeCalculationScopeForwarder(void);extern uintptr_t SGNativeAdvanceScopeOriginalTarget;void SGNativeAdvanceScopeForwarder(void);}
#if SG_NCI_TESTING
extern bool SGCalculationInstallReadVM(uintptr_t,void*,size_t) noexcept;
#else
static bool SGCalculationInstallReadVM(uintptr_t address,void*output,size_t bytes) noexcept {
 vm_size_t copied=0;return vm_read_overwrite(mach_task_self(),address,bytes,reinterpret_cast<vm_address_t>(output),&copied)==KERN_SUCCESS&&copied==bytes;
}
#endif
namespace {
constexpr uintptr_t kBase=0x100000000,kTable=0x10CA41820,kWrapper=0x103AEFD7C,kCallee=0x109A472E0,kFactory=0x109704AF0,kSource=0x102200B14,kConfig=0x10697FC20;
constexpr uint8_t kUUID[16]={0xFB,0xCE,0x22,0xC1,0x7E,0x1B,0x3E,0x0D,0x9B,0xE8,0x66,0xFF,0x92,0x91,0x94,0x3E};
constexpr uint32_t kWrapperCode[2]={0xA9BA6FFC,0xA90167FA},kCalleeCode[2]={0xAA0103F3,0xAA0003F4},kFactoryCode[2]={0xD10643FF,0xA9136FFC};
constexpr uint32_t kSourceCode[2]={0xD102C3FF,0xA9075FF8},kConfigCode[2]={0xAA0203E1,0x1741C28D};
struct Image {
    uintptr_t base=0,slot=0,target=0;
    bool valid=false;
    uintptr_t address(uintptr_t va)const noexcept{return base+va-kBase;}
};
struct Region {uintptr_t start=0;size_t bytes=0;vm_prot_t protection=0;};
struct SlotState { std::atomic<bool> installedEver{false},protectionFailure{false};Image image; };
SlotState slotStates[2];
std::atomic<const char *> lastReason{"not-started"};

#if SG_NCI_TESTING
const mach_header_64 *testHeader() noexcept;
bool testRegion(uintptr_t,Region &) noexcept;
bool testProtect(uintptr_t,size_t,vm_prot_t) noexcept;
bool testCAS(uintptr_t,uintptr_t,uintptr_t) noexcept;
#endif
bool copyVM(uintptr_t p,void *out,size_t bytes) noexcept {
    if(!p || !out || p>UINTPTR_MAX-bytes)return false;
    auto dst=static_cast<uint8_t *>(out);
    for(size_t offset=0;offset<bytes;){size_t n=bytes-offset;if(n>36)n=36;
        if(!SGCalculationInstallReadVM(p+offset,dst+offset,n))return false;offset+=n;}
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
#if SG_NCI_TESTING
    const auto header=testHeader();
#else
    const auto header=reinterpret_cast<const mach_header_64 *>(_dyld_get_image_header(0));
#endif
    mach_header_64 h={};image.base=reinterpret_cast<uintptr_t>(header);
    if(!copyVM(image.base,&h,sizeof(h)) || h.magic!=MH_MAGIC_64 || h.cputype!=CPU_TYPE_ARM64 || h.filetype!=MH_EXECUTE ||
       !h.ncmds || h.ncmds>512 || h.sizeofcmds>65536 || h.sizeofcmds<sizeof(load_command) ||
       image.base>UINTPTR_MAX-sizeof(h)-h.sizeofcmds || image.base>UINTPTR_MAX-(kTable+0xC8-kBase))return Image{};
    image.slot=image.address(kTable+0x38);image.target=image.address(kWrapper);
    uintptr_t command=image.base+sizeof(h);size_t left=h.sizeofcmds;
    bool uuid=false,text=false,table=false,wrapper=false,callee=false,factory=false,source=false,config=false;
    for(uint32_t i=0;i<h.ncmds;++i){
        load_command lc={};if(left<sizeof(lc)||!copyVM(command,&lc,sizeof(lc))||lc.cmdsize<sizeof(lc)||lc.cmdsize>left||lc.cmdsize%8)return Image{};
        if(lc.cmd==LC_UUID){uuid_command u={};if(uuid||lc.cmdsize<sizeof(u)||!copyVM(command,&u,sizeof(u))||std::memcmp(u.uuid,kUUID,16))return Image{};uuid=true;}
        if(lc.cmd==LC_SEGMENT_64){
            segment_command_64 s={};if(lc.cmdsize<sizeof(s)||!copyVM(command,&s,sizeof(s))||s.nsects>4096||
               static_cast<uint64_t>(s.nsects)*sizeof(section_64)>lc.cmdsize-sizeof(s))return Image{};
            if(!std::strncmp(s.segname,"__TEXT",16))text=s.vmaddr==kBase;
            table=table||inSegment(image,s,image.address(kTable),0xC8,false);
            wrapper=wrapper||inSegment(image,s,image.target,sizeof(kWrapperCode),true);
            callee=callee||inSegment(image,s,image.address(kCallee),sizeof(kCalleeCode),true);
            factory=factory||inSegment(image,s,image.address(kFactory),sizeof(kFactoryCode),true);
            source=source||inSegment(image,s,image.address(kSource),sizeof(kSourceCode),true);config=config||inSegment(image,s,image.address(kConfig),sizeof(kConfigCode),true);
        }
        command+=lc.cmdsize;left-=lc.cmdsize;
    }
    if(left||!uuid||!text||!table||!wrapper||!callee||!factory||!source||!config)return Image{};
    uint32_t w[2],c[2],f[2],sourceWords[2],configWords[2];uintptr_t sourceEntry=0,configEntry=0;
    if(!copyVM(image.target,w,sizeof(w))||std::memcmp(w,kWrapperCode,sizeof(w))||
       !copyVM(image.address(kCallee),c,sizeof(c))||std::memcmp(c,kCalleeCode,sizeof(c))||
       !copyVM(image.address(kFactory),f,sizeof(f))||std::memcmp(f,kFactoryCode,sizeof(f))||
       !copyVM(image.address(kSource),sourceWords,8)||std::memcmp(sourceWords,kSourceCode,8)||
       !copyVM(image.address(kConfig),configWords,8)||std::memcmp(configWords,kConfigCode,8)||
       !copyVM(image.address(kTable+0xC0),&sourceEntry,8)||SGNativeCalculationScopeUnwrapCalculator(image.address(kTable),sourceEntry)!=image.address(kSource)||
       !copyVM(image.address(kTable+0x88),&configEntry,8)||configEntry!=image.address(kConfig))return Image{};
    image.valid=true;return image;
}
bool regionAt(uintptr_t address,Region &result) noexcept {
#if SG_NCI_TESTING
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
#if SG_NCI_TESTING
    return testProtect(page,bytes,flags);
#else
    return vm_protect(mach_task_self(),page,bytes,FALSE,flags)==KERN_SUCCESS;
#endif
}
bool replace(uintptr_t slot,uintptr_t expected,uintptr_t value) noexcept {
#if SG_NCI_TESTING
    return testCAS(slot,expected,value);
#else
    return __atomic_compare_exchange_n(reinterpret_cast<uintptr_t *>(slot),&expected,value,false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE);
#endif
}
uintptr_t forwarder(unsigned slot) noexcept{return slot?reinterpret_cast<uintptr_t>(&SGNativeAdvanceScopeForwarder):reinterpret_cast<uintptr_t>(&SGNativeCalculationScopeForwarder);}
uintptr_t *originalStorage(unsigned slot) noexcept{return slot?&SGNativeAdvanceScopeOriginalTarget:&SGNativeCalculationScopeOriginalTarget;}
bool ownsSlot(unsigned index) noexcept {
 const auto&state=slotStates[index];if(!state.installedEver.load(std::memory_order_acquire))return false;
 uintptr_t current=0;return state.image.valid&&copyVM(state.image.slot,&current,8)&&current==forwarder(index)&&__atomic_load_n(originalStorage(index),__ATOMIC_ACQUIRE)==state.image.target;
}
bool install(const Image &image,unsigned index) noexcept {
 auto&state=slotStates[index];
 if(!image.valid){lastReason="native-image-or-code-mismatch";return false;}
 if(state.protectionFailure.load()){lastReason="prior-protection-restore-failed";return false;}
 uintptr_t current=0;if(image.slot%8||!copyVM(image.slot,&current,8)){lastReason="unreadable-or-unaligned-slot";return false;}
 uintptr_t ours=forwarder(index);
 if(current==ours){bool valid=state.installedEver.load(std::memory_order_acquire)&&state.image.base==image.base&&ownsSlot(index);lastReason=valid?"installed":"unowned-observer-slot";return valid;}
 if(current!=image.target){lastReason="foreign-slot";return false;}
 Region r;if(!regionAt(image.slot,r)||!(r.protection&VM_PROT_READ)||(r.protection&VM_PROT_EXECUTE)||image.slot<r.start||r.bytes<8||image.slot-r.start>r.bytes-8){lastReason="slot-region-unverified";return false;}
 if(!vm_page_size){lastReason="slot-page-unverified";return false;}
 const uintptr_t page=image.slot-(image.slot%vm_page_size);
 if(page>UINTPTR_MAX-vm_page_size||page<r.start||page-r.start>r.bytes||vm_page_size>r.bytes-(page-r.start)){lastReason="slot-page-unverified";return false;}
 uintptr_t original=__atomic_load_n(originalStorage(index),__ATOMIC_ACQUIRE);
 if(original&&original!=image.target){lastReason="immutable-original-mismatch";return false;}
 if(!original)__atomic_store_n(originalStorage(index),image.target,__ATOMIC_RELEASE);
 bool change=!(r.protection&VM_PROT_WRITE);
 if(change&&!protect(page,vm_page_size,r.protection|VM_PROT_WRITE|VM_PROT_COPY)){lastReason="slot-write-protection-refused";return false;}
 bool swapped=replace(image.slot,image.target,ours);
 bool restored=!change||protect(page,vm_page_size,r.protection);if(!restored)state.protectionFailure.store(true);
 uintptr_t actual=0;bool copied=copyVM(image.slot,&actual,8);
 if(swapped&&copied&&actual==ours&&!state.installedEver.load()){state.image=image;state.installedEver.store(true,std::memory_order_release);}
 if(!restored){lastReason="slot-protection-restore-failed";return false;}
 if(!swapped){lastReason="slot-cas-refused";return false;}
 if(!copied||actual!=ours){lastReason="slot-readback-mismatch";return false;}
 lastReason="installed";return true;
}
}
extern "C" bool SGNativeCalculationScopeInstallOnCore(uintptr_t base,uintptr_t controller,bool held,bool sessionMatches) noexcept {
 if(!held||!sessionMatches||!controller||controller%8){lastReason="held-owner-session-controller-required";return false;}
 Image image=nativeImage();uintptr_t table=0;
 if(!image.valid||image.base!=base||!copyVM(controller,&table,8)||table!=image.address(kTable)){lastReason="native-image-controller-mismatch";return false;}
 if(!install(image,0))return false;
 image.slot=image.address(kTable+0xC0);image.target=image.address(kSource);return install(image,1);
}
extern "C" uintptr_t SGNativeCalculationScopeUnwrapCalculator(uintptr_t table,uintptr_t entry) noexcept {
 for(unsigned i=0;i<2;++i){const auto&state=slotStates[i];if(state.installedEver.load(std::memory_order_acquire)&&table==state.image.address(kTable)&&entry==forwarder(i)&&ownsSlot(i))return state.image.target;}
 return entry;
}
extern "C" uint32_t SGNativeCalculationScopeInstallerOwnedSlots(void) noexcept {uint32_t mask=0;for(unsigned i=0;i<2;++i)if(ownsSlot(i))mask|=1u<<i;return mask;}
extern "C" bool SGNativeCalculationScopeInstallerOwnsSlot(void) noexcept{return SGNativeCalculationScopeInstallerOwnedSlots()==3;}
extern "C" const char* SGNativeCalculationScopeInstallerReason(void) noexcept{return lastReason.load();}
#endif
