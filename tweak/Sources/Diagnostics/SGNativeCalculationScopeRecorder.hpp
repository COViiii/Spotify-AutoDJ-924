#pragma once
#if SG_DRIVER
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <pthread.h>

// Scratch-only read-only recorder. There is NO installer, native getter, result
// declaration, recipe replacement, or selected-occurrence authorization here.
namespace sg_calculation_scope {
using Read = bool (*)(uintptr_t, void *, size_t); // integration MUST NOT throw
struct alignas(16) Entry {
    uint64_t x[10], fp, lr;
    unsigned char q[128];
    uint64_t fpcr, fpsr, nzcv, entrySP;
};
static_assert(sizeof(Entry)==256,"transparent ASM spill frame");
static_assert(offsetof(Entry,q)==96 && offsetof(Entry,entrySP)==248,"ASM offsets");
struct Proof {
    uintptr_t base=0, session=0, controller=0;
    uint8_t uuid[16]={};
    bool nativeImageVerified=false, onCore=false, sessionOwnerHeld=false;
    bool sessionIDMatches=false, uniqueControllerChild=false;
};
struct Event {
    uint64_t sequence=0, advanceSequence=0, callerImageOffset=0;
    bool outerCallback=false, sameArmThread=false, controllerMatches=false, controllerIdentityVerified=false;
    bool stateReadable=false, stateMatches=false, contextReadable=false, contextMatches=false;
    bool automixSettingKnown=false, automixSetting=false;
    bool sourceURIKnown=false, sourceURIMatches=false, sourceUIDKnown=false, sourceUIDMatches=false;
    bool latestAdvanceMatchesExpected=false;
    bool currentPresenceReadable=false, currentPresenceCanonical=false, currentPresent=false;
    bool currentURIKnown=false, currentURIMatches=false, currentUIDKnown=false, currentUIDMatches=false;
    bool currentRecordMatchesExpected=false, controllerURIKnown=false, controllerURIMatches=false;
    // Never inferred from callback history, matching addresses, or URI strings.
    bool selectedUIDBound=false, currentUIDBound=false;
};
class Recorder {
public:
    bool arm(const Proof &p,const char *uri,size_t uriSize,const char *uid,size_t uidSize,Read r) noexcept {
        active.store(false,std::memory_order_release);
        constexpr uint8_t uuid[16]={0xFB,0xCE,0x22,0xC1,0x7E,0x1B,0x3E,0x0D,0x9B,0xE8,0x66,0xFF,0x92,0x91,0x94,0x3E};
        if(!p.nativeImageVerified||!p.onCore||!p.sessionOwnerHeld||!p.sessionIDMatches||!p.uniqueControllerChild||
           std::memcmp(p.uuid,uuid,16)||!p.base||p.base%4096||!p.session||p.session%8||
           !p.controller||p.controller%8||p.base>UINTPTR_MAX-0xCA41820||p.session>UINTPTR_MAX-0x1088||
           !r||!uri||uriSize!=36||std::memcmp(uri,"spotify:track:",14)||!uid||!uidSize||uidSize>1024||
           std::memchr(uid,0,uidSize))return false;
        for(size_t i=14;i<36;++i)if(!((uri[i]>='a'&&uri[i]<='z')||(uri[i]>='A'&&uri[i]<='Z')||(uri[i]>='0'&&uri[i]<='9')))return false;
        if(lock.test_and_set(std::memory_order_acquire))return false;
        proof=p;reader=r;armThread=pthread_self();std::memcpy(expectedURI,uri,36);std::memcpy(expectedUID,uid,uidSize);uidBytes=uidSize;
        count=0;latestAdvance=0;advanceMatches=false;lost.store(0,std::memory_order_relaxed);
        active.store(true,std::memory_order_release);lock.clear(std::memory_order_release);return true;
    }
    void stop() noexcept {active.store(false,std::memory_order_release);}
    bool isArmed() const noexcept {return active.load(std::memory_order_acquire);}
    void observeAdvance(const Entry &e) noexcept {observe(e,false);}
    void observeOuterCallback(const Entry &e) noexcept {observe(e,true);}
    size_t copy(Event *out,size_t capacity,uint64_t &dropped,bool *available=nullptr) noexcept {
        if(available)*available=false;
        if(!out||lock.test_and_set(std::memory_order_acquire))return 0;
        if(available)*available=true;
        const size_t n=count<capacity?count:capacity;std::memcpy(out,events,n*sizeof(Event));dropped=lost.load(std::memory_order_relaxed);
        lock.clear(std::memory_order_release);return n;
    }
private:
    std::atomic_flag lock=ATOMIC_FLAG_INIT;
    std::atomic<bool> active{false};
    std::atomic<uint64_t> lost{0};
    Proof proof;Read reader=nullptr;pthread_t armThread{};char expectedURI[36]={},expectedUID[1024]={};size_t uidBytes=0;
    Event events[64]={};size_t count=0;uint64_t latestAdvance=0;bool advanceMatches=false;
    bool read(uintptr_t p,size_t offset,void *out,size_t bytes)const noexcept {
        return p&&out&&bytes&&bytes<=36&&p<=UINTPTR_MAX-offset&&p+offset<=UINTPTR_MAX-bytes&&reader(p+offset,out,bytes);
    }
    bool identity(uintptr_t p)const noexcept {
        // This is the controller passed to the currently executing native method;
        // saved arm addresses are equality values and are NEVER dereferenced.
        uintptr_t vt=0,method=0;uint32_t words[2]={};
        if(p!=proof.controller||p%8||!read(p,0,&vt,8)||vt!=proof.base+0xCA41820)return false;
        if(!read(vt,0x38,&method,8)||method!=proof.base+0x3AEFD7C||!read(method,0,words,8)||words[0]!=0xA9BA6FFC||words[1]!=0xA90167FA)return false;
        if(!read(vt,0xC0,&method,8)||method!=proof.base+0x2200B14||!read(method,0,words,8)||words[0]!=0xD102C3FF||words[1]!=0xA9075FF8)return false;
        return true;
    }
    bool textMatches(uintptr_t string,const char *expected,size_t expectedBytes,bool &known)const noexcept {
        known=false;uint8_t header[24]={};if(string%8||!read(string,0,header,sizeof(header)))return false;
        uintptr_t data=string;uint64_t bytes=header[23];
        if(header[23]&0x80){std::memcpy(&data,header,8);std::memcpy(&bytes,header+8,8);if(bytes&&!data)return false;}
        else if(bytes>22)return false;
        if(bytes>1024)return false;known=true;if(bytes!=expectedBytes)return false;
        bool matches=true;for(size_t offset=0;offset<expectedBytes;){char block[36];size_t n=expectedBytes-offset;if(n>36)n=36;
            if(!read(data,offset,block,n)){known=false;return false;}if(std::memcmp(block,expected+offset,n))matches=false;offset+=n;
        }return matches;
    }
    void observe(const Entry &entry,bool calculation)noexcept {
        if(!active.load(std::memory_order_acquire))return;
        if(lock.test_and_set(std::memory_order_acquire)){lost.fetch_add(1,std::memory_order_relaxed);return;}
        if(!active.load(std::memory_order_relaxed)){lock.clear(std::memory_order_release);return;}
        // Any dropped event invalidates history correlation; it can never improve
        // binding. This is NOT native current-source/selected-UID proof.
        if(lost.load(std::memory_order_relaxed))advanceMatches=false;
        Event out;out.sequence=count+1;out.outerCallback=calculation;out.sameArmThread=pthread_equal(armThread,pthread_self())!=0;
        out.controllerMatches=entry.x[0]==proof.controller;
        if(!calculation&&out.controllerMatches){advanceMatches=false;latestAdvance=out.sequence;}
        out.controllerIdentityVerified=out.sameArmThread&&identity(entry.x[0]);
        if(out.controllerIdentityVerified){
            if(entry.lr>=proof.base+0x24000&&entry.lr<proof.base+0x9B57324&&entry.lr%4==0)
                out.callerImageOffset=entry.lr-proof.base;
            uintptr_t state=0,context=0;
            if(calculation){
                if(entry.x[1]%8==0){out.stateReadable=read(entry.x[1],0,&state,8);out.contextReadable=read(entry.x[1],8,&context,8);}
            }else{state=entry.x[1];context=entry.x[2];out.stateReadable=out.contextReadable=true;}
            out.stateMatches=out.stateReadable&&state==proof.session+0x18;
            out.contextMatches=out.contextReadable&&context==proof.session+0x1088;
            if(calculation&&out.stateMatches&&out.contextMatches){
                uint8_t setting=0;
                out.automixSettingKnown=read(entry.x[0],0x478,&setting,1)&&setting<=1;
                out.automixSetting=out.automixSettingKnown&&setting==1;
                // held-state-identity.txt: current Source exists only for presence1.
                // Use the actual incoming view state, NEVER dereference saved session.
                uint8_t present=0;out.currentPresenceReadable=read(state,0x930,&present,1);
                out.currentPresenceCanonical=out.currentPresenceReadable&&present<=1;
                out.currentPresent=out.currentPresenceCanonical&&present==1;
                if(out.currentPresent&&state<=UINTPTR_MAX-0x4D8){
                    out.currentURIMatches=textMatches(state+0x4C0,expectedURI,36,out.currentURIKnown);
                    out.currentUIDMatches=textMatches(state+0x4D8,expectedUID,uidBytes,out.currentUIDKnown);
                }
                out.currentRecordMatchesExpected=out.currentPresent&&out.currentURIKnown&&out.currentURIMatches&&out.currentUIDKnown&&out.currentUIDMatches;
                if(entry.x[0]<=UINTPTR_MAX-0x480)out.controllerURIMatches=textMatches(entry.x[0]+0x480,expectedURI,36,out.controllerURIKnown);
            }
            if(!calculation){
                advanceMatches=false;latestAdvance=out.sequence;
                if(out.stateMatches&&out.contextMatches&&entry.x[3]%8==0){
                    out.sourceURIMatches=textMatches(entry.x[3],expectedURI,36,out.sourceURIKnown);
                    if(entry.x[3]<=UINTPTR_MAX-0x18)out.sourceUIDMatches=textMatches(entry.x[3]+0x18,expectedUID,uidBytes,out.sourceUIDKnown);
                    advanceMatches=out.sourceURIKnown&&out.sourceURIMatches&&out.sourceUIDKnown&&out.sourceUIDMatches;
                }
            }
            out.advanceSequence=latestAdvance;
            out.latestAdvanceMatchesExpected=out.stateMatches&&out.contextMatches&&advanceMatches;
        }
        if(count<64)events[count++]=out;else{lost.fetch_add(1,std::memory_order_relaxed);advanceMatches=false;}
        lock.clear(std::memory_order_release);
    }
};
} // namespace

#endif
