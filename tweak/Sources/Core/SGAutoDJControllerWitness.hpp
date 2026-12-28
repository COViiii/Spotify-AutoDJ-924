#pragma once
#include "SGAutoDJImageProfile.hpp"
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <limits>

// Scratch only. Caller must run synchronously on Core while its owner is held
// and the expected session identity is freshly verified. No native invocation.
namespace sg_controller_witness {
using Read = bool (*)(uintptr_t, void *, size_t, void *); // Reader MUST NOT throw (C++14 contract).
struct Proof {
    uintptr_t imageBase=0;
    uint8_t uuid[16]={};
    bool coreOwnerHeld=false;
    bool expectedSessionMatches=false;
};
struct Mode { bool known=false; uint32_t tag=0; }; // tag0=unset,15=auto; NOT optional<T>.
struct StringPresence { bool known=false, nonempty=false; };
struct BooleanFlag { bool known=false, value=false; };
struct Snapshot {
    bool identityVerified=false;
    bool automixSettingKnown=false, automixSetting=false;
    BooleanFlag rawQueueAdmissionFlag, rawAutoplayAdmissionFlag;
    Mode general, fadeIn, fadeOut;
    StringPresence autoRecipe, backendAutoTransition;
};
inline bool scalarReadAllowed(uintptr_t offset,size_t count) noexcept {
    switch(offset){
    case 0:return count==8;
    case 0x478:return count==1;
    case 0x508:case 0x570:case 0x5D8:return count==4;
    case 0x68F:case 0x6A7:case 0x6AB:case 0x6AC:return count==1;
    case 0x680:case 0x698:return count==8;
    default:return false;
    }
}
inline bool add(uintptr_t p, uintptr_t n, uintptr_t &out) noexcept {
    if(p>std::numeric_limits<uintptr_t>::max()-n)return false;
    out=p+n;return true;
}
inline bool copy(Read read,void *ctx,uintptr_t p,uintptr_t n,void *out,size_t count) noexcept {
    uintptr_t a=0,end=0;
    return read&&p&&add(p,n,a)&&add(a,count,end)&&read(a,out,count,ctx);
}
inline Mode mode(Read read,void *ctx,uintptr_t object,uintptr_t offset) noexcept {
    Mode m;uint32_t tag=0;
    if(copy(read,ctx,object,offset,&tag,4)&&tag<=15){m.known=true;m.tag=tag;}
    return m;
}
inline BooleanFlag booleanFlag(Read read,void *ctx,uintptr_t object,uintptr_t offset) noexcept {
    BooleanFlag flag;uint8_t value=0;
    if(copy(read,ctx,object,offset,&value,1)&&value<=1){flag.known=true;flag.value=value!=0;}
    return flag;
}
inline StringPresence stringPresence(Read read,void *ctx,uintptr_t object,uintptr_t offset) noexcept {
    StringPresence s;uintptr_t a=0;if(!add(object,offset,a))return s;
    uint8_t discriminator=0;
    if(!copy(read,ctx,a,23,&discriminator,1))return s;
    uint64_t count=discriminator;
    if(discriminator&0x80){if(!copy(read,ctx,a,8,&count,8)||count>65536)return s;}
    else if(count>22)return s;
    s.known=true;s.nonempty=count!=0;return s;
}
inline Snapshot capture(const Proof &proof,uintptr_t controller,Read read,void *ctx) noexcept {
    Snapshot s;
    const auto kind = sg_autodj_profile::kindForUUID(proof.uuid);
    if(!proof.coreOwnerHeld||!proof.expectedSessionMatches||!proof.imageBase||proof.imageBase%4096||!controller||controller%8||kind==sg_autodj_profile::Kind::Unknown)return s;
    const bool is924 = (kind == sg_autodj_profile::Kind::Spotify924);
    uintptr_t table=0,method=0,source=0,config=0;
    const uintptr_t tableOff = is924 ? 0xDD4ECC8 : 0xCA41820;
    const uintptr_t methodOff = is924 ? 0x80E4768 : 0x3AEFD7C;
    const uintptr_t sourceOff = is924 ? 0x7534E94 : 0x2200B14;
    const uintptr_t configOff = is924 ? 0x59594A4 : 0x697FC20;
    if(!add(proof.imageBase,tableOff,table)||!add(proof.imageBase,methodOff,method)||!add(proof.imageBase,sourceOff,source)||!add(proof.imageBase,configOff,config))return s;
    uintptr_t actual=0;
    if(!copy(read,ctx,controller,0,&actual,8)||actual!=table)return s;
    const uintptr_t offsets[3]={0x38,0xC0,0x88};const uintptr_t entries[3]={method,source,config};
    const uint32_t prologues9190[3][2]={{0xA9BA6FFC,0xA90167FA},{0xD102C3FF,0xA9075FF8},{0xAA0203E1,0x1741C28D}};
    const uint32_t prologues924[3][2]={{0xAA1E03E2,0x94A444FB},{0xD102C3FF,0xA9075FF8},{0xAA0203E1,0x1491B6F4}};
    const auto &prologues = is924 ? prologues924 : prologues9190;
    for(size_t i=0;i<3;++i){uint32_t words[2]={};
        if(!copy(read,ctx,table,offsets[i],&actual,8)||actual!=entries[i]||!copy(read,ctx,actual,0,words,8)||std::memcmp(words,prologues[i],8))return s;
    }
    s.identityVerified=true;
    uint8_t value=0;if(copy(read,ctx,controller,0x478,&value,1)&&value<=1){s.automixSettingKnown=true;s.automixSetting=value!=0;}
    // Static Spotify 9.1.90 evidence: controller vtable+0x90 method
    // 0x102551F14 derives these bytes from Context metadata keys
    // automix.queue / automix.autoplay. This witness reads bytes only; it does
    // not prove that method ran for a particular occurrence.
    s.rawQueueAdmissionFlag=booleanFlag(read,ctx,controller,0x6AB);
    s.rawAutoplayAdmissionFlag=booleanFlag(read,ctx,controller,0x6AC);
    s.general=mode(read,ctx,controller,0x508);s.fadeIn=mode(read,ctx,controller,0x570);s.fadeOut=mode(read,ctx,controller,0x5D8);
    s.autoRecipe=stringPresence(read,ctx,controller,0x678);s.backendAutoTransition=stringPresence(read,ctx,controller,0x690);
    return s;
}
using ControlRead = uint64_t (*)();
struct BoundSnapshot {
    Snapshot values;
    bool occurrenceBound=false, controlMatches=false, available=false;
    uint64_t controlRevision=0;
};
// The caller supplies the actual source/URI/UID guard from the same held Core
// lifetime. A controller snapshot alone never establishes source ownership.
inline BoundSnapshot captureForOccurrence(const Proof &proof,uintptr_t controller,
    Read read,void *ctx,bool occurrenceBound,uint64_t expectedControl,ControlRead control) noexcept {
    BoundSnapshot result;
    const uint64_t before=control?control():0;
    if(!occurrenceBound||!expectedControl||before!=expectedControl)return result;
    const Snapshot observed=capture(proof,controller,read,ctx);
    const uint64_t after=control?control():0;
    result.occurrenceBound=occurrenceBound;result.controlRevision=expectedControl;
    result.controlMatches=before==after&&after==expectedControl;
    result.available=observed.identityVerified&&result.controlMatches;
    if(result.available)result.values=observed;
    return result;
}
}
