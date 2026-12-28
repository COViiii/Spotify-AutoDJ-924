#pragma once
#include <cstddef>
#include <cstdint>
#include <cstring>
#include "SGAutoDJImageProfile.hpp"
#include "SGAutoDJNativeDefaultSpeedWitness.hpp"
namespace gate_occurrence_draft {
using Read=bool(*)(uintptr_t,void*,size_t); // integration MUST NOT throw
using ControlRead=uint64_t(*)(void); // canonical atomic Core getter; MUST NOT throw
struct alignas(16) Entry {
 uint64_t x[10],fp,lr;unsigned char q[128];uint64_t fpcr,fpsr,nzcv,entrySP;
 uint64_t x19,x20,x22,resultToken;
};
static_assert(sizeof(Entry)==288,"extended opaque spill frame");
static_assert(offsetof(Entry,q)==96&&offsetof(Entry,entrySP)==248&&offsetof(Entry,x19)==256&&offsetof(Entry,x20)==264&&offsetof(Entry,x22)==272,"extended ASM offsets");
struct Binding {
 uintptr_t base=0,session=0,controller=0;
 bool nativeImageVerified=false,onCore=false,heldSessionVerified=false;
 const char *sessionID=nullptr,*expectedContextURI=nullptr,*uriA=nullptr,*uidA=nullptr,*uriB=nullptr,*uidB=nullptr;
 const char *uriC=nullptr,*uidC=nullptr,*uriD=nullptr,*uidD=nullptr;
 size_t uidCBytes=0,uidDBytes=0;
 size_t sessionIDBytes=0,expectedContextURIBytes=0,uidABytes=0,uidBBytes=0;uint64_t controlRevision=0;
};
struct Event {
 bool loadedCurrentCall=false,forwardPairCall=false,closureVerified=false,controllerMatches=false;
 bool forwardPairRowsMatch=false,forwardPairEmptyCandidate=false,forwardPairOverrideReady=false;
 bool forwardPairCurrentMatches=false;
 uint64_t forwardSecondIndex=0;
 bool controlKnown=false,controlMatches=false;
 bool sessionIDKnown=false,sessionIDMatches=false,contextURIKnown=false,contextURIMatches=false;
 bool viewStateMatches=false,viewContextMatches=false,currentPresenceKnown=false,currentPresent=false;
 bool currentURIKnown=false,currentURIMatches=false,currentUIDKnown=false,currentUIDMatches=false;
 bool cachedURIKnown=false,cachedURIMatches=false,gateURIAMatches=false,gateURIBMatches=false;
 bool nextViewMatches=false,forwardDirection=false,indexInBounds=false,selectedRecordReadable=false;
 bool selectedURIKnown=false,selectedURIMatches=false,selectedUIDKnown=false,selectedUIDMatches=false;
 bool observedPairMatchesExpected=false;
 bool speedKnown=false,defaultCompatible=false,recipesKnown=false,bothCachedEmpty=false;
 bool nativeInputsKnown=false,nativeOutgoingDurationReady=false,nativeIncomingDurationReady=false,nativePairMixabilityReady=false;
 bool nativeRecipeComparisonKnown=false,nativeRecipeMatchesExpected=false;
 bool nativeResultKnown=false,nativeResultPresent=false;
 uint32_t nativeResultVariant=0;
 bool nativeOutgoingTimingKnown=false;
 uint64_t nativeOutgoingCueMs=0,nativeOutgoingDurationMs=0;
 bool nativeIncomingTimingKnown=false;
 uint64_t nativeIncomingEntryMs=0,nativeIncomingDurationMs=0;
 size_t speedReadBytes=0,speedProbes=0;
 // Read-only observations never prove cached-source occurrence/initial factory ownership.
 bool cachedUIDAuthority=false,overrideAuthorized=false,recipeArgumentReplaced=false;
 uint64_t selectedIndex=0,dequeCount=0,callerImageOffset=0,parentCallerImageOffset=0;unsigned reads=0;
};
struct Reader {
 Read fn;unsigned count=0;
 bool get(uintptr_t p,size_t off,void*out,size_t n)noexcept {
  if(!fn||!p||!out||!n||n>36||count>=256||p>UINTPTR_MAX-off||p+off>UINTPTR_MAX-n)return false;
  ++count;return fn(p+off,out,n);
 }
 bool string(uintptr_t p,const char*expected,size_t n,bool&known,size_t limit=1024)noexcept {
  known=false;if(p%8||!expected||!n||n>limit)return false;
  uint8_t h[24]={};if(!get(p,0,h,24))return false;uintptr_t data=p;uint64_t bytes=h[23];
  if(h[23]&0x80){std::memcpy(&data,h,8);std::memcpy(&bytes,h+8,8);if(bytes&&!data)return false;}
  else if(bytes>22)return false;
  if(bytes>limit)return false;known=true;if(bytes!=n)return false;
  bool equal=true;for(size_t i=0;i<n;){char b[36];size_t m=n-i;if(m>36)m=36;if(!get(data,i,b,m)){known=false;return false;}if(std::memcmp(b,expected+i,m))equal=false;i+=m;}return equal;
 }
};
inline void captureLoadedResult(Event &event, const Entry &entry, Read read) noexcept {
 // The loaded-current caller moves this optional into its working result.
 // Its next branch tests presence at +0x460 and the variant index at +0x45c.
 Reader reader{read};
 uint8_t present=0;
 uint32_t variant=0;
 if(entry.entrySP>UINTPTR_MAX-0xAE0 || entry.x[8]!=entry.entrySP+0xAE0 ||
    !reader.get(entry.x[8],0x460,&present,sizeof(present)) || present>1 ||
    (present && !reader.get(entry.x[8],0x45C,&variant,sizeof(variant))))return;
 event.nativeResultKnown=true;
 event.nativeResultPresent=present==1;
 event.nativeResultVariant=variant;
 // The caller moves this value into its second optional at working+0x468.
 // 0x102813408 uses its first two u64s for the outgoing fields.
 // 0x105C9F7A0 uses +0x208/+0x210 for the next entry and fade duration.
 // The caller can also apply a separate optional to the same next row.
 if(!present || variant!=0)return;
 uint64_t outgoing[2]={},incoming[2]={};
 if(reader.get(entry.x[8],0,outgoing,sizeof(outgoing)) &&
    outgoing[0]<=86400000 && outgoing[1]<=86400000){
  event.nativeOutgoingTimingKnown=true;
  event.nativeOutgoingCueMs=outgoing[0];
  event.nativeOutgoingDurationMs=outgoing[1];
 }
 if(reader.get(entry.x[8],0x208,incoming,sizeof(incoming)) &&
    incoming[0]<=86400000 && incoming[1]<=86400000){
  event.nativeIncomingTimingKnown=true;
  event.nativeIncomingEntryMs=incoming[0];
  event.nativeIncomingDurationMs=incoming[1];
 }
}
// A read-only admission proof for an incoming occurrence when the held Context
// catalogue does not contain a manually queued track. This binds the supplied
// identity to the actual first forward row under the same held session,
// context, current occurrence and control epoch. The supplied IDs are only
// comparison operands; they are never treated as evidence by themselves.
struct FirstForwardProof {
 bool controlStable=false,sessionIDKnown=false,sessionIDMatches=false;
 bool contextURIKnown=false,contextURIMatches=false;
 bool currentPresenceKnown=false,currentPresent=false,currentURIKnown=false,currentURIMatches=false;
 bool currentUIDKnown=false,currentUIDMatches=false,controllerURIKnown=false,controllerURIMatches=false;
 bool incomingURIKnown=false,incomingURIMatches=false,incomingUIDKnown=false,incomingUIDMatches=false;
 bool incomingRemovedKnown=false,incomingRemoved=false,incomingBlockedKnown=false,incomingBlocked=false;
 uint64_t dequeCount=0;unsigned reads=0;
 bool exactHeldQueue()const noexcept {
  return controlStable&&sessionIDKnown&&sessionIDMatches&&contextURIKnown&&contextURIMatches&&
   currentPresenceKnown&&currentPresent&&currentURIKnown&&currentURIMatches&&currentUIDKnown&&currentUIDMatches&&
   incomingURIKnown&&incomingURIMatches&&incomingUIDKnown&&incomingUIDMatches&&
   incomingRemovedKnown&&!incomingRemoved&&incomingBlockedKnown&&!incomingBlocked;
 }
 bool exact()const noexcept { return exactHeldQueue()&&controllerURIKnown&&controllerURIMatches; }
};
struct CurrentIdentityBinding {
 uintptr_t session=0,controller=0;
 const char *sessionID=nullptr,*expectedContextURI=nullptr,*uri=nullptr,*uid=nullptr;
 size_t sessionIDBytes=0,expectedContextURIBytes=0,uidBytes=0;uint64_t controlRevision=0;
};
struct CurrentIdentityProof {
 bool controlStable=false,sessionIDKnown=false,sessionIDMatches=false;
 bool contextURIKnown=false,contextURIMatches=false,currentPresenceKnown=false,currentPresent=false;
 bool currentURIKnown=false,currentURIMatches=false,currentUIDKnown=false,currentUIDMatches=false;
 bool controllerURIKnown=false,controllerURIMatches=false;unsigned reads=0;
 bool exact()const noexcept{return controlStable&&sessionIDKnown&&sessionIDMatches&&contextURIKnown&&contextURIMatches&&
  currentPresenceKnown&&currentPresent&&currentURIKnown&&currentURIMatches&&currentUIDKnown&&currentUIDMatches&&
  controllerURIKnown&&controllerURIMatches;}
};
inline CurrentIdentityProof proveCurrentIdentity(const CurrentIdentityBinding&b,Read read,ControlRead control)noexcept{
 const auto layout = sg_autodj_profile::processSessionLayout();
 CurrentIdentityProof out;Reader r{read};const uint64_t before=control?control():0;
 if(!before||before!=b.controlRevision||!b.session||b.session%8||b.session>UINTPTR_MAX-layout.sessionIDOffset||
    !b.controller||b.controller%8||b.controller>UINTPTR_MAX-0x498||!b.sessionID||!b.sessionIDBytes||b.sessionIDBytes>1024||
    !b.expectedContextURI||!b.expectedContextURIBytes||b.expectedContextURIBytes>1024||!b.uri||!b.uid||!b.uidBytes||b.uidBytes>1024)return out;
 auto finish=[&]()noexcept{out.reads=r.count;const uint64_t after=control?control():0;out.controlStable=before==b.controlRevision&&after==before;return out;};
 out.sessionIDMatches=r.string(b.session+layout.sessionIDOffset,b.sessionID,b.sessionIDBytes,out.sessionIDKnown);
 if(!out.sessionIDKnown||!out.sessionIDMatches)return finish();
 out.contextURIMatches=r.string(b.session+layout.contextOffset,b.expectedContextURI,b.expectedContextURIBytes,out.contextURIKnown);
 if(!out.contextURIKnown||!out.contextURIMatches)return finish();
 uint8_t present=0;if(!r.get(b.session+layout.currentPresentOffset,0,&present,1)||present>1)return finish();
 out.currentPresenceKnown=true;out.currentPresent=present==1;if(!out.currentPresent)return finish();
 out.currentURIMatches=r.string(b.session+layout.currentSourceOffset,b.uri,36,out.currentURIKnown);
 out.currentUIDMatches=r.string(b.session+layout.currentSourceOffset+0x18,b.uid,b.uidBytes,out.currentUIDKnown);
 if(!out.currentURIKnown||!out.currentURIMatches||!out.currentUIDKnown||!out.currentUIDMatches)return finish();
 out.controllerURIMatches=r.string(b.controller+0x480,b.uri,36,out.controllerURIKnown);
 return finish();
}
inline bool cleanupCurrentFallbackEligible(bool cleanup,bool hasHeldCoreWork,bool recordExists,bool exactRecord)noexcept{
 return cleanup&&hasHeldCoreWork&&!recordExists&&!exactRecord;
}
inline FirstForwardProof proveFirstForward(const Binding&b,Read read,ControlRead control,uintptr_t*matchedSource=nullptr,
                                          bool inspectQueueWhenCacheUnbound=false)noexcept {
 if(matchedSource)*matchedSource=0;
 const auto layout = sg_autodj_profile::processSessionLayout();
 FirstForwardProof out;Reader r{read};const uint64_t before=control?control():0;
 if(!before||before!=b.controlRevision||!b.nativeImageVerified||!b.onCore||!b.heldSessionVerified||
    !b.session||b.session%8||b.session>UINTPTR_MAX-(layout.sessionIDOffset+0x18)||!b.controller||b.controller%8||b.controller>UINTPTR_MAX-0x498||
    !b.sessionID||!b.sessionIDBytes||b.sessionIDBytes>1024||!b.expectedContextURI||!b.expectedContextURIBytes||
    b.expectedContextURIBytes>1024||!b.uriA||!b.uidA||!b.uidABytes||b.uidABytes>1024||!b.uriB||!b.uidB||
    !b.uidBBytes||b.uidBBytes>1024)return out;
 auto finish=[&]()noexcept{out.reads=r.count;const uint64_t after=control?control():0;
  out.controlStable=before==b.controlRevision&&after==before;return out;};
 const uintptr_t state=b.session+0x18;
 out.sessionIDMatches=r.string(b.session+layout.sessionIDOffset,b.sessionID,b.sessionIDBytes,out.sessionIDKnown);
 if(!out.sessionIDKnown||!out.sessionIDMatches)return finish();
 out.contextURIMatches=r.string(b.session+layout.contextOffset,b.expectedContextURI,b.expectedContextURIBytes,out.contextURIKnown);
 if(!out.contextURIKnown||!out.contextURIMatches)return finish();
 uint8_t present=0;if(!r.get(state,layout.currentPresentInState,&present,1)||present>1)return finish();
 out.currentPresenceKnown=true;out.currentPresent=present==1;if(!out.currentPresent)return finish();
 out.currentURIMatches=r.string(state+0x4C0,b.uriA,36,out.currentURIKnown);
 out.currentUIDMatches=r.string(state+0x4D8,b.uidA,b.uidABytes,out.currentUIDKnown);
 if(!out.currentURIKnown||!out.currentURIMatches||!out.currentUIDKnown||!out.currentUIDMatches)return finish();
 out.controllerURIMatches=r.string(b.controller+0x480,b.uriA,36,out.controllerURIKnown);
 if((!out.controllerURIKnown||!out.controllerURIMatches)&&!inspectQueueWhenCacheUnbound)return finish();
 // The same occurrence cannot be both current A and incoming B.
 if(b.uidABytes==b.uidBBytes&&!std::memcmp(b.uidA,b.uidB,b.uidABytes)&&!std::memcmp(b.uriA,b.uriB,36))return finish();
 const uintptr_t deque=state+layout.forwardDequeInState;uintptr_t map=0,block=0;uint64_t count=0,start=0;
 if(!r.get(deque,0x28,&count,8)||!r.get(deque,0x20,&start,8)||!r.get(deque,8,&map,8)||
    !count||count>256||start>65535||!map||map%8)return finish();
 out.dequeCount=count;
 const uint64_t slot=start>>4;if(slot>UINTPTR_MAX/8||map>UINTPTR_MAX-slot*8)return finish();
 if(!r.get(map,static_cast<size_t>(slot*8),&block,8)||!block||block%8)return finish();
 const size_t row=static_cast<size_t>((start&15)*layout.sourceStride);
 if(block>UINTPTR_MAX-row-0x90)return finish();const uintptr_t source=block+row;
 out.incomingURIMatches=r.string(source,b.uriB,36,out.incomingURIKnown);
 out.incomingUIDMatches=r.string(source+0x18,b.uidB,b.uidBBytes,out.incomingUIDKnown);
 uint64_t removed=0,blocked=0;
 if(r.get(source,0x70,&removed,8)){out.incomingRemovedKnown=true;out.incomingRemoved=removed!=0;}
 if(r.get(source,0x88,&blocked,8)){out.incomingBlockedKnown=true;out.incomingBlocked=blocked!=0;}
 finish();
 if(matchedSource&&out.exact())*matchedSource=source;
 return out;
}
inline Event capture(const Binding&b,const Entry&e,Read read,ControlRead control)noexcept {
 Event out;Reader r{read};
 const uint64_t before=control?control():0;out.controlKnown=before!=0;out.controlMatches=out.controlKnown&&before==b.controlRevision;
 auto done=[&]()noexcept{out.reads=r.count;const uint64_t after=control?control():0;out.controlKnown=out.controlKnown&&after!=0;out.controlMatches=out.controlMatches&&after==before&&after==b.controlRevision;if(!out.controlMatches){out.observedPairMatchesExpected=false;out.defaultCompatible=false;out.bothCachedEmpty=false;out.forwardPairOverrideReady=false;}return out;};
 if(!out.controlMatches)return done();
 if(!b.nativeImageVerified||!b.onCore||!b.heldSessionVerified||!b.base||b.base%4096||b.base>UINTPTR_MAX-0xCA418E0||
    !b.session||b.session%8||b.session>UINTPTR_MAX-0x16A0||!b.controller||b.controller%8||b.controller>UINTPTR_MAX-0x498||!b.uriA||!b.uriB||!b.sessionID||!b.sessionIDBytes||b.sessionIDBytes>1024||
    !b.expectedContextURI||!b.expectedContextURIBytes||b.expectedContextURIBytes>1024||!b.uidA||!b.uidB||!b.uidABytes||!b.uidBBytes||b.uidABytes>1024||b.uidBBytes>1024)return done();
 // Preserve a bounded caller offset for unmatched calls, without reading
 // stack frames or interpreting any arguments from an unrecognized caller.
 if(e.lr>=b.base+0x24000&&e.lr<b.base+0x9B70000&&e.lr%4==0)
  out.callerImageOffset=e.lr-b.base;
 // No frame walking: ONE exact shared-helper frame and exact loaded-current return.
 uintptr_t savedLR=0;
 if(e.lr!=b.base+0x640FFA4||e.entrySP%16||e.entrySP>UINTPTR_MAX-0x68||e.fp!=e.entrySP+0x60||
    !r.get(e.fp,8,&savedLR,8))return done();
 if(savedLR>=b.base+0x24000&&savedLR<b.base+0x9B70000&&savedLR%4==0)
  out.parentCallerImageOffset=savedLR-b.base;
 if((savedLR==b.base+0x286838C||savedLR==b.base+0x28678A4)&&e.x[6]&&e.x[7]&&
    e.x[6]%8==0&&e.x[7]%8==0){
  // The 0x1096F659C thunk shifts x6/x7 to x5/x6 and forwards these
  // two stack operands to the checks at 0x1019EF3B8–0x1019EF408.
  uintptr_t mixability[2]={};
  uint8_t duration[2]={},mixableFlags[2]={},mixableKnown[2]={};
  if(r.get(e.entrySP,0x10,mixability,sizeof(mixability))&&mixability[0]%8==0&&mixability[1]%8==0&&
     r.get(e.x[6],8,&duration[0],1)&&r.get(e.x[7],8,&duration[1],1)&&
     r.get(mixability[0],0xA0,&mixableFlags[0],1)&&r.get(mixability[1],0xA0,&mixableFlags[1],1)&&
     r.get(mixability[0],0xB0,&mixableKnown[0],1)&&r.get(mixability[1],0xB0,&mixableKnown[1],1)){
   out.nativeInputsKnown=true;
   out.nativeOutgoingDurationReady=duration[0]==1;
   out.nativeIncomingDurationReady=(duration[1]&1)!=0;
   out.nativePairMixabilityReady=mixableKnown[0]==1&&mixableKnown[1]==1&&(mixableFlags[0]&1)&&(mixableFlags[1]&1);
  }
 }
 if(savedLR==b.base+0x286838C){
  // Alternate consumer branch uses two selected rows, with the deque view
  // at parent SP+0xC8 and its second index at parent SP+0xA8.
  out.forwardPairCall=true;
  out.forwardPairEmptyCandidate=e.x[5]==b.base+0xA3832D8;
  uintptr_t view=0,deque=0;
  uint32_t reverse=0;
  if(e.x22!=b.controller||e.x19>UINTPTR_MAX-0x54||
     !r.get(e.fp,0xD8,&view,8)||view!=e.x19+0x40||
     !r.get(view,0,&deque,8)||deque!=b.session+0xE00||
     !r.get(view,0x10,&reverse,4)||reverse!=0||
     !r.get(e.fp,0xB8,&out.forwardSecondIndex,8))return done();
  out.selectedIndex=e.x20;
  uint64_t start=0,count=0;
  uintptr_t map=0;
  if(!r.get(deque,0x28,&count,8)||!r.get(deque,0x20,&start,8)||
     !r.get(deque,8,&map,8)||!map||map%8||count>256||
     start>65535||out.selectedIndex>=out.forwardSecondIndex||out.forwardSecondIndex>=count||
     out.forwardSecondIndex>65535-start)return done();
  out.dequeCount=count;
  const auto rowAt=[&](uint64_t index)noexcept -> uintptr_t{
   const uint64_t absolute=start+index;
   uintptr_t block=0;
   const size_t row=static_cast<size_t>((absolute&15)*0x470);
   if(!r.get(map,static_cast<size_t>((absolute>>4)*8),&block,8)||
      !block||block%8||block>UINTPTR_MAX-row)return 0;
   return block+row;
  };
  const uintptr_t first=rowAt(out.selectedIndex),second=rowAt(out.forwardSecondIndex);
  out.forwardPairRowsMatch=first&&second&&e.x[1]==first&&e.x[2]==second;
  if(out.forwardPairRowsMatch&&second<=UINTPTR_MAX-0x90&&first<=UINTPTR_MAX-0x90&&
     out.forwardPairEmptyCandidate&&out.selectedIndex==0&&
     out.forwardSecondIndex==1&&b.uriC&&b.uidC&&b.uidCBytes){
   // The native advance can have promoted B before the closure executes,
   // while Main still reports A. A promoted binding explicitly names D as
   // well, and requires the held controller and current source to be B.
   const bool promoted=b.uriD&&b.uidD&&b.uidDBytes;
   const CurrentIdentityBinding current{b.session,b.controller,b.sessionID,b.expectedContextURI,
       promoted?b.uriB:b.uriA,promoted?b.uidB:b.uidA,b.sessionIDBytes,b.expectedContextURIBytes,
       promoted?b.uidBBytes:b.uidABytes,b.controlRevision};
   out.forwardPairCurrentMatches=proveCurrentIdentity(current,read,control).exact();
   bool known=false;
   uint64_t firstRemoved=0,firstBlocked=0,secondRemoved=0,secondBlocked=0;
   out.forwardPairOverrideReady=out.forwardPairCurrentMatches&&
       r.string(first,promoted?b.uriC:b.uriB,36,known)&&
       r.string(first+0x18,promoted?b.uidC:b.uidB,promoted?b.uidCBytes:b.uidBBytes,known)&&
       r.string(second,promoted?b.uriD:b.uriC,36,known)&&
       r.string(second+0x18,promoted?b.uidD:b.uidC,promoted?b.uidDBytes:b.uidCBytes,known)&&
       r.get(first,0x70,&firstRemoved,8)&&!firstRemoved&&r.get(first,0x88,&firstBlocked,8)&&!firstBlocked&&
       r.get(second,0x70,&secondRemoved,8)&&!secondRemoved&&r.get(second,0x88,&secondBlocked,8)&&!secondBlocked;
  }
  return done();
 }
 if(savedLR!=b.base+0x28678A4)return done();
 out.loadedCurrentCall=true;
 uintptr_t table=0,fn=0;
 if(e.x[0]%8||!r.get(e.x[0],0,&table,8)||table!=b.base+0xCA3E370||!r.get(e.x[0],8,&fn,8)||fn!=b.base+0x19EF384)return done();
 out.closureVerified=true;out.controllerMatches=e.x22==b.controller;if(!out.controllerMatches)return done();
 // Match the real incoming controller and strict native table entries. The reader
 // may normalize ONLY independently owned +38/C0 slots to immutable originals.
 uintptr_t vt=0,m38=0,mC0=0;uint32_t code[2]={};
 if(!r.get(e.x22,0,&vt,8)||vt!=b.base+0xCA41820||!r.get(vt,0x38,&m38,8)||m38!=b.base+0x3AEFD7C||
    !r.get(m38,0,code,8)||code[0]!=0xA9BA6FFC||code[1]!=0xA90167FA||!r.get(vt,0xC0,&mC0,8)||mC0!=b.base+0x2200B14||
    !r.get(mC0,0,code,8)||code[0]!=0xD102C3FF||code[1]!=0xA9075FF8)return done();
 uintptr_t state=0,context=0;
 if(e.x19%8||!r.get(e.x19,0,&state,8)||!r.get(e.x19,8,&context,8))return done();
 out.viewStateMatches=state==b.session+0x18;out.viewContextMatches=context==b.session+0x1088;
 if(!out.viewStateMatches||!out.viewContextMatches)return done();
 //104034A34->109A69710 copies exact session+1688. The proven incoming state
 //embedding identifies this live session; no saved native address is dereferenced.
 out.sessionIDMatches=r.string(state-0x18+0x1688,b.sessionID,b.sessionIDBytes,out.sessionIDKnown);
 if(!out.sessionIDKnown||!out.sessionIDMatches)return done();
 out.contextURIMatches=r.string(context,b.expectedContextURI,b.expectedContextURIBytes,out.contextURIKnown);
 if(!out.contextURIKnown||!out.contextURIMatches)return done();
 uint8_t present=0;if(!r.get(state,0x930,&present,1)||present>1)return done();out.currentPresenceKnown=true;out.currentPresent=present==1;if(!out.currentPresent)return done();
 out.currentURIMatches=r.string(state+0x4C0,b.uriA,36,out.currentURIKnown);
 out.currentUIDMatches=r.string(state+0x4D8,b.uidA,b.uidABytes,out.currentUIDKnown);
 out.cachedURIMatches=r.string(e.x22+0x480,b.uriA,36,out.cachedURIKnown);
 bool known=false;out.gateURIAMatches=r.string(e.x[1],b.uriA,36,known)&&known;
 if(!out.currentURIKnown||!out.currentURIMatches||!out.currentUIDKnown||!out.currentUIDMatches||!out.cachedURIKnown||!out.cachedURIMatches||!out.gateURIAMatches)return done();
 uintptr_t deque=0,current=0;uint32_t reverse=0;
 if(!r.get(e.x19,0x40,&deque,8)||!r.get(e.x19,0x48,&current,8)||!r.get(e.x19,0x50,&reverse,4))return done();
 out.nextViewMatches=deque==state+0xDE8&&current==state+0x4C0;out.forwardDirection=reverse==0;
 if(!out.nextViewMatches||!out.forwardDirection)return done();
 uint64_t count=0,start=0;uintptr_t map=0;
 if(!r.get(deque,0x28,&count,8)||!r.get(deque,0x20,&start,8)||!r.get(deque,8,&map,8)||!map||map%8)return done();
 out.selectedIndex=e.x20;out.dequeCount=count;
 // Deliberate diagnostic exposure cap, not an inferred allocation/map-end bound.
 if(!count||count>256||e.x20>=count||start>UINT64_MAX-e.x20||start+e.x20>65535)return done();
 out.indexInBounds=true;uint64_t absolute=start+e.x20,slot=absolute>>4;uintptr_t block=0;
 if(!r.get(map,static_cast<size_t>(slot*8),&block,8)||!block||block%8)return done();
 const size_t row=static_cast<size_t>((absolute&15)*0x470);
 if(block>UINTPTR_MAX-row||block+row>UINTPTR_MAX-0x30)return done();uintptr_t selected=block+row;
 out.selectedURIMatches=r.string(selected,b.uriB,36,out.selectedURIKnown);
 out.selectedUIDMatches=r.string(selected+0x18,b.uidB,b.uidBBytes,out.selectedUIDKnown);
 out.selectedRecordReadable=out.selectedURIKnown&&out.selectedUIDKnown;
 out.gateURIBMatches=r.string(e.x[2],b.uriB,36,known)&&known;
 out.observedPairMatchesExpected=out.selectedRecordReadable&&out.selectedURIMatches&&out.selectedUIDMatches&&out.gateURIBMatches;
 if(out.observedPairMatchesExpected) {
  // Derived solely from this invocation's qualified native image, Core owner,
  // exact live current/selected records and held native ordered-map invariant.
  const sg_default_speed::Preconditions qualified{true,true,true,true};
  const auto speed=sg_default_speed::Capture(qualified,state+0x4C0,e.x22,read);
  out.speedKnown=speed.actualSpeedKnown&&speed.cachedRawKnown&&speed.cachedPresenceKnown;
  out.defaultCompatible=speed.compatibleAbsent;
  out.speedReadBytes=speed.bytesRead;out.speedProbes=speed.lowerBoundSteps;
  const auto recipes=sg_default_speed::CaptureCachedRecipePrecedence(e.x22,read);
  out.recipesKnown=recipes.firstKnown&&recipes.secondKnown;
  out.bothCachedEmpty=recipes.knownBothEmpty;
 }
 return done();
}
} // namespace
