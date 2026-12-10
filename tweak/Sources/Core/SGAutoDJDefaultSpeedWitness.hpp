#ifndef SG_AUTODJ_DEFAULT_SPEED_WITNESS_HPP
#define SG_AUTODJ_DEFAULT_SPEED_WITNESS_HPP
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <limits>
namespace sg_default_speed {
using Read = bool (*)(uintptr_t, void *, size_t);
struct Preconditions {
    bool nativeImageVerified=false, currentSourceBound=false, coreOwnerHeld=false, stableNativeOrderedMap=false;
};
enum class Reason : uint8_t { CompatibleAbsent, PreconditionsMissing, InvalidAddress, ReadFailed, BudgetExceeded, InvalidMap, InvalidString, SearchLimit, ActualNonempty, CachedNonempty, CachedPresent };
struct Result {
    bool actualSpeedKnown=false, actualSpeedMissing=false, actualSpeedEmpty=false;
    bool cachedRawKnown=false, cachedRawEmpty=false, cachedPresenceKnown=false, cachedPresenceAbsent=false;
    bool compatibleAbsent=false;
    Reason reason=Reason::PreconditionsMissing;
    size_t bytesRead=0, lowerBoundSteps=0;
};
namespace detail {
inline bool add(uintptr_t p,size_t n,uintptr_t &out) noexcept {
    if (n>std::numeric_limits<uintptr_t>::max()-p) return false;
    out=p+n; return true;
}
struct Reader {
    Read read; size_t bytes=0; Reason error=Reason::ReadFailed;
    bool copy(uintptr_t p,void *out,size_t n) noexcept {
        uintptr_t end=0;
        if (!p || !n || n>36 || !add(p,n,end)) { error=Reason::InvalidAddress; return false; }
        if (n>1024-bytes) { error=Reason::BudgetExceeded; return false; }
        bytes+=n;
        if (!read || !read(p,out,n)) { error=Reason::ReadFailed; return false; }
        return true;
    }
};
inline uint64_t u64(const uint8_t *p) noexcept { uint64_t v; std::memcpy(&v,p,8); return v; }
struct String { uint8_t object[24]={}; uint64_t length=0; uintptr_t data=0; bool longForm=false; };
inline bool string(Reader &r,uintptr_t address,uint64_t cap,String &s) noexcept {
    if (!r.copy(address,s.object,24)) return false;
    s.longForm=(s.object[23]&0x80)!=0;
    if (!s.longForm) { s.length=s.object[23]; if(s.length>22) {r.error=Reason::InvalidString;return false;} }
    else { s.length=u64(s.object+8); s.data=static_cast<uintptr_t>(u64(s.object)); }
    if(s.length>cap) {r.error=Reason::InvalidString;return false;}
    // No payload pointer is needed for a zero-length native long string.
    if(s.longForm && s.length) { uintptr_t end=0; if(!s.data || !add(s.data,static_cast<size_t>(s.length),end)) {r.error=Reason::InvalidString;return false;} }
    return true;
}
inline bool compare(Reader &r,uintptr_t row,int &comparison) noexcept {
    String s; if(!string(r,row,1024,s)) return false;
    const uint8_t target[10]={'i','t','e','m','.','s','p','e','e','d'};
    uint8_t prefix[10]={}; size_t n=s.length<10?static_cast<size_t>(s.length):10;
    if(s.longForm) {if(n && !r.copy(s.data,prefix,n)) return false;}
    else if(n) std::memcpy(prefix,s.object,n);
    comparison=0;
    for(size_t i=0;i<n;++i) if(prefix[i]!=target[i]) {comparison=prefix[i]<target[i]?-1:1;return true;}
    if(s.length!=10) comparison=s.length<10?-1:1;
    return true;
}
inline bool eligible(const Preconditions &p) noexcept {return p.nativeImageVerified&&p.currentSourceBound&&p.coreOwnerHeld&&p.stableNativeOrderedMap;}
}
inline Result Capture(const Preconditions &p,uintptr_t actualCurrentRecord,uintptr_t controller,Read read) noexcept {
    Result out; if(!detail::eligible(p)) return out;
    detail::Reader r{read};
    auto finish=[&](Reason reason) noexcept {out.reason=reason;out.bytesRead=r.bytes;return out;};
    uintptr_t map=0; if(!detail::add(actualCurrentRecord,0x30,map)||!actualCurrentRecord||!controller) return finish(Reason::InvalidAddress);
    uint8_t header[16]; if(!r.copy(map,header,16)) return finish(r.error);
    uintptr_t begin=static_cast<uintptr_t>(detail::u64(header)); uint64_t count=detail::u64(header+8);
    if(count>4096 || (count && (!begin || (begin&7) || count>(std::numeric_limits<uintptr_t>::max()-begin)/0x30))) return finish(Reason::InvalidMap);
    uint64_t lo=0,hi=count;
    while(lo<hi) {
        if(out.lowerBoundSteps>=13) return finish(Reason::SearchLimit);
        ++out.lowerBoundSteps; const uint64_t mid=lo+(hi-lo)/2;
        int cmp=0; if(!detail::compare(r,begin+static_cast<uintptr_t>(mid*0x30),cmp)) return finish(r.error);
        if(cmp<0) lo=mid+1; else hi=mid;
    }
    bool found=false;
    if(lo<count) {int cmp=0;if(!detail::compare(r,begin+static_cast<uintptr_t>(lo*0x30),cmp))return finish(r.error);found=cmp==0;}
    out.actualSpeedKnown=true;out.actualSpeedMissing=!found;
    if(found) {
        detail::String s; if(!detail::string(r,begin+static_cast<uintptr_t>(lo*0x30)+0x18,65536,s)) {out.actualSpeedKnown=false;return finish(r.error);}
        out.actualSpeedEmpty=s.length==0;
        if(!out.actualSpeedEmpty) return finish(Reason::ActualNonempty);
    }
    uintptr_t raw=0,presence=0;
    if(!detail::add(controller,0x780,raw)||!detail::add(controller,0x778,presence)) return finish(Reason::InvalidAddress);
    detail::String cached; if(!detail::string(r,raw,65536,cached)) return finish(r.error);
    out.cachedRawKnown=true;out.cachedRawEmpty=cached.length==0;
    if(!out.cachedRawEmpty) return finish(Reason::CachedNonempty);
    uint8_t present=0;if(!r.copy(presence,&present,1))return finish(r.error);
    out.cachedPresenceKnown=true;out.cachedPresenceAbsent=present==0;
    if(present) return finish(Reason::CachedPresent);
    out.compatibleAbsent=true;return finish(Reason::CompatibleAbsent);
}
struct RecipePrecedence {
    bool firstKnown=false,secondKnown=false,firstEmpty=false,secondEmpty=false,knownBothEmpty=false;
    Reason reason=Reason::ReadFailed; size_t bytesRead=0;
};
inline RecipePrecedence CaptureCachedRecipePrecedence(uintptr_t controller,Read read) noexcept {
    RecipePrecedence out;detail::Reader r{read};uintptr_t a=0,b=0;
    if(!controller||!detail::add(controller,0x678,a)||!detail::add(controller,0x690,b)){out.reason=Reason::InvalidAddress;return out;}
    detail::String first,second;
    if(detail::string(r,a,65536,first)) {out.firstKnown=true;out.firstEmpty=first.length==0;
        if(detail::string(r,b,65536,second)){out.secondKnown=true;out.secondEmpty=second.length==0;}}
    out.bytesRead=r.bytes;out.knownBothEmpty=out.firstKnown&&out.secondKnown&&out.firstEmpty&&out.secondEmpty;
    out.reason=out.firstKnown&&out.secondKnown?(out.knownBothEmpty?Reason::CompatibleAbsent:Reason::ActualNonempty):r.error;
    return out;
}
}
#endif // SG_AUTODJ_DEFAULT_SPEED_WITNESS_HPP
