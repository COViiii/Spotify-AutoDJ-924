#pragma once
#include "SGAutoDJGateOccurrence.hpp"
namespace sg_live_recipe_draft {
// Diagnostic comparator only. No x5 write, native getter or mutation authority.
// Expected bytes must be the immutable already-validated app-owned candidate,
// not a value learned by this helper from arbitrary live catalogue metadata.
constexpr size_t kRecipeCap=4096, kReadBudget=8192;
constexpr char kRecipeKey[]="automix.auto_transition_recipe";
constexpr char kTransactionKey[]="vitrine.autodj.transaction";
static_assert(sizeof(kRecipeKey)-1==30 && sizeof(kTransactionKey)-1==26,"verified native/app keys");
using Read=gate_occurrence_draft::Read;
struct Result {
 bool qualified=false, recipeKnown=false, recipeNonempty=false, exactCandidateBytes=false;
 bool nonceKnown=false, nonceAbsent=false, controlMatches=false;
 bool borrowLifetimeProved=false, overrideAuthorized=false;
 uintptr_t transientNativeString=0; // same-call evidence ONLY; never serialize/retain
 size_t recipeBytes=0, bytesRead=0, probes=0;
};
namespace detail {
struct Reader {
 Read fn;size_t bytes=0,probes=0;
 bool get(uintptr_t p,void*out,size_t n)noexcept {
  if(!p||!out||!n||n>36||p>UINTPTR_MAX-n||n>kReadBudget-bytes)return false;
  bytes+=n;return fn&&fn(p,out,n);
 }
};
struct Text{uint8_t header[24]={};uintptr_t data=0;uint64_t size=0;};
inline bool text(Reader&r,uintptr_t object,size_t cap,Text&out)noexcept {
 if(object%8||!r.get(object,out.header,24))return false;
 out.data=object;out.size=out.header[23];
 if(out.header[23]&0x80){std::memcpy(&out.data,out.header,8);std::memcpy(&out.size,out.header+8,8);}
 else if(out.size>22)return false;
 return out.size<=cap&&(!out.size||(out.data&&out.data<=UINTPTR_MAX-out.size));
}
inline bool compare(Reader&r,uintptr_t row,const char*key,size_t n,int&cmp)noexcept {
 Text t;if(!text(r,row,1024,t))return false;
 const size_t length=t.size<n?static_cast<size_t>(t.size):n;
 char prefix[36]={};if(length>sizeof(prefix))return false;
 if(t.header[23]&0x80){if(length&&!r.get(t.data,prefix,length))return false;}
 else if(length)std::memcpy(prefix,t.header,length);
 cmp=length?std::memcmp(prefix,key,length):0;
 if(!cmp&&t.size!=n)cmp=t.size<n?-1:1;
 return true;
}
inline bool find(Reader&r,uintptr_t begin,uint64_t count,const char*key,size_t n,uintptr_t&row)noexcept {
 uint64_t lo=0,hi=count;size_t steps=0;
 while(lo<hi){if(++steps>13)return false;++r.probes;uint64_t mid=lo+(hi-lo)/2;int cmp=0;if(!compare(r,begin+mid*48,key,n,cmp))return false;if(cmp<0)lo=mid+1;else hi=mid;}
 row=0;if(lo==count)return true;int cmp=0;if(!compare(r,begin+lo*48,key,n,cmp))return false;
 if(cmp)return true;
 // Native ordered unique-map invariant is required; reject an adjacent duplicate.
 if(lo+1<count){if(!compare(r,begin+(lo+1)*48,key,n,cmp)||cmp==0)return false;}
 row=begin+lo*48;return true;
}
inline Result compareMap(uintptr_t actualRecord,const char*expected,size_t n,Read read)noexcept {
 Result out;Reader r{read};auto done=[&]()noexcept{out.bytesRead=r.bytes;out.probes=r.probes;return out;};
 if(!read||!actualRecord||actualRecord%8||actualRecord>UINTPTR_MAX-0x40||!expected||!n||n>kRecipeCap||std::memchr(expected,0,n))return done();
 uint64_t header[2]={};if(!r.get(actualRecord+0x30,header,16))return done();uintptr_t begin=header[0];uint64_t count=header[1];
 if(count>4096||(count&&(!begin||begin%8||count>(UINTPTR_MAX-begin)/48)))return done();
 uintptr_t row=0;if(!find(r,begin,count,kTransactionKey,sizeof(kTransactionKey)-1,row))return done();out.nonceKnown=true;out.nonceAbsent=row==0;if(!out.nonceAbsent)return done();
 if(!find(r,begin,count,kRecipeKey,sizeof(kRecipeKey)-1,row))return done();out.recipeKnown=true;if(!row)return done();
 Text value;if(!text(r,row+24,kRecipeCap,value)){out.recipeKnown=false;return done();}
 out.recipeBytes=static_cast<size_t>(value.size);out.recipeNonempty=value.size!=0;
 if(!out.recipeNonempty||value.size!=n)return done();
 bool equal=true;for(size_t offset=0;offset<n;){char bytes[36];size_t m=n-offset;if(m>36)m=36;if(!r.get(value.data+offset,bytes,m)){out.recipeKnown=false;return done();}if(std::memcmp(bytes,expected+offset,m))equal=false;offset+=m;}
 out.exactCandidateBytes=equal;if(equal)out.transientNativeString=row+24;
 return done();
}
} // namespace detail
// Re-run the existing exact per-call gate qualification; never accept a saved
// Event or arbitrary caller boolean as current eligibility. Current record is
// reread from the incoming view, never obtained by blindly dereferencing saved SID.
inline Result Capture(const gate_occurrence_draft::Binding&binding,const gate_occurrence_draft::Entry&entry,
 const char*expected,size_t n,Read read,gate_occurrence_draft::ControlRead control)noexcept {
 Result out;const auto event=gate_occurrence_draft::capture(binding,entry,read,control);
 if(!event.observedPairMatchesExpected||!event.controlMatches||!event.speedKnown||!event.defaultCompatible||!event.recipesKnown||!event.bothCachedEmpty)return out;
 const uint64_t before=control?control():0;if(!before||before!=binding.controlRevision)return out;
 uintptr_t state=0;detail::Reader r{read};
 if(!r.get(entry.x19,&state,8)||state!=binding.session+0x18||state>UINTPTR_MAX-0x500)return out;
 out=detail::compareMap(state+0x4C0,expected,n,read);out.qualified=true;out.bytesRead+=r.bytes;
 const uint64_t after=control?control():0;out.controlMatches=after==before&&after==binding.controlRevision;
 if(!out.controlMatches){out.exactCandidateBytes=false;out.transientNativeString=0;}
 return out;
}
} // namespace
