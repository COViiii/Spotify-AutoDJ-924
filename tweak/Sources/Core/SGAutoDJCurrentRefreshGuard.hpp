#pragma once
#include "SGAutoDJImageProfile.hpp"
#include "SGAutoDJLiveCurrentRecipe.hpp"
namespace sg_current_refresh_draft {
using Read=gate_occurrence_draft::Read;
using ControlRead=gate_occurrence_draft::ControlRead;
// Exact ORIGINAL102200B14 ABI only; no hidden result. This draft NEVER invokes it.
// Root must independently verify UUID/prologue/immutable target, invoke on held
// Core scope, catch native exceptions as unknown, then revalidate and observe.
using OriginalC0=uint64_t(*)(void*controller,const void*,const void*,const void*actualSource);
struct Text { bool present=false;const char*bytes=nullptr;size_t count=0; };
struct OwnerProof {
 uintptr_t session=0,controller=0;
 bool nativeImageVerified=false,originalC0Verified=false,onCore=false,ownerHeld=false;
 const char*sid=nullptr,*contextURI=nullptr,*currentURI=nullptr,*currentUID=nullptr;
 size_t sidBytes=0,contextBytes=0,currentURIBytes=0,currentUIDBytes=0;
 uint64_t controlRevision=0;
};
struct Expected {
 Text liveRecipe,liveMode,liveSpeed;
 // Observation only. This is the lease's pre-publication value, never write authority.
 Text baselineRecipe;
 // Cleanup only: exact prior app-owned primary cached recipe, never foreign.
 bool priorOwnedAttemptRecorded=false,conditionalMetadataCleanupComplete=false;
#if SG_DRIVER
 bool consumedModeProof=false;
#endif
 const char*priorOwnedRecipe=nullptr;size_t priorOwnedRecipeBytes=0;
};
enum class Action { Publish, Cleanup, Observe
#if SG_DRIVER
 ,ConsumedDiagnostic
#endif
};
enum class CachedRecipeState { Unread, Unreadable, Empty, Selected, Baseline, Other };
struct Evidence {
 bool observationOwnerQualified=false;
 bool ownerQualified=false,currentMatches=false,cachedURIMatches=false,flagsCompatible=false;
 bool removedEmpty=false,backendFalse=false,nonceAbsent=false,liveFieldsMatch=false;
 bool cachedRecipesMatch=false,defaultSpeedChecked=false,defaultSpeedCompatible=false,controlMatches=false;
 CachedRecipeState primaryRecipe=CachedRecipeState::Unread,alternateRecipe=CachedRecipeState::Unread;
 bool proposedCallGuardPassed=false; // ephemeral same-Core diagnostic result, NOT a lease
 bool cleanupDeferredPastTrack=false;
#if SG_DRIVER
 bool consumedModeProof=false;
#endif
 bool invoked=false,restored=false,rendererVerified=false;
 uintptr_t actualSource=0;size_t bytesRead=0;
};
namespace detail {
using Reader=sg_live_recipe_draft::detail::Reader;
inline bool inputText(const Text&t,size_t cap)noexcept {
 return !t.present?(!t.bytes&&!t.count):(t.count<=cap&&(!t.count||(t.bytes&&!std::memchr(t.bytes,0,t.count))));
}
inline bool matches(Reader&r,uintptr_t object,const char*expected,size_t n)noexcept {
 sg_live_recipe_draft::detail::Text text;if(!sg_live_recipe_draft::detail::text(r,object,4096,text)||text.size!=n)return false;
 for(size_t i=0;i<n;){char buf[36];size_t m=n-i;if(m>36)m=36;if(!r.get(text.data+i,buf,m)||std::memcmp(buf,expected+i,m))return false;i+=m;}return true;
}
inline CachedRecipeState recipeState(Reader&r,uintptr_t object,const Expected&expected)noexcept {
 sg_live_recipe_draft::detail::Text text;
 if(!sg_live_recipe_draft::detail::text(r,object,4096,text))return CachedRecipeState::Unreadable;
 if(!text.size)return CachedRecipeState::Empty;
 if(expected.liveRecipe.present&&text.size==expected.liveRecipe.count&&matches(r,object,expected.liveRecipe.bytes,text.size))
  return CachedRecipeState::Selected;
 if(expected.baselineRecipe.present&&text.size==expected.baselineRecipe.count&&matches(r,object,expected.baselineRecipe.bytes,text.size))
  return CachedRecipeState::Baseline;
 return CachedRecipeState::Other;
}
inline bool field(Reader&r,uintptr_t begin,uint64_t count,const char*key,size_t n,const Text&expected)noexcept {
 uintptr_t row=0;if(!sg_live_recipe_draft::detail::find(r,begin,count,key,n,row))return false;
 return expected.present?(row&&matches(r,row+24,expected.bytes,expected.count)):row==0;
}
}
inline Evidence Capture(const OwnerProof&p,const Expected&expected,Action action,Read read,ControlRead control)noexcept {
 Evidence out;detail::Reader r{read};const uint64_t before=control?control():0;
 auto done=[&]()noexcept{out.bytesRead+=r.bytes;const uint64_t after=control?control():0;out.controlMatches=before&&before==p.controlRevision&&after==before;
  bool mutatingAction=action==Action::Publish||action==Action::Cleanup;
#if SG_DRIVER
  mutatingAction=mutatingAction||action==Action::ConsumedDiagnostic;
  const bool consumedProofOK=action!=Action::ConsumedDiagnostic||out.consumedModeProof;
#else
  const bool consumedProofOK=true;
#endif
  out.proposedCallGuardPassed=mutatingAction&&out.ownerQualified&&out.currentMatches&&out.cachedURIMatches&&out.flagsCompatible&&out.removedEmpty&&out.backendFalse&&out.nonceAbsent&&out.liveFieldsMatch&&out.cachedRecipesMatch&&out.defaultSpeedCompatible&&out.controlMatches&&consumedProofOK;
  out.observationOwnerQualified=action==Action::Observe&&out.currentMatches&&out.cachedURIMatches&&out.controlMatches;
  if(!out.proposedCallGuardPassed&& !out.observationOwnerQualified)out.actualSource=0;return out;};
 const auto layout = sg_autodj_profile::processSessionLayout();
 if((action!=Action::Publish&&action!=Action::Cleanup&&action!=Action::Observe
#if SG_DRIVER
    &&action!=Action::ConsumedDiagnostic
#endif
    )||!read||!before||before!=p.controlRevision||!p.nativeImageVerified||(action!=Action::Observe&&!p.originalC0Verified)||!p.onCore||!p.ownerHeld||!p.session||p.session%8||p.session>UINTPTR_MAX-(layout.sessionIDOffset+0x18)||!p.controller||p.controller%8||p.controller>UINTPTR_MAX-0x79C||!p.sid||!p.contextURI||!p.currentURI||!p.currentUID||!p.sidBytes||p.sidBytes>1024||!p.contextBytes||p.contextBytes>1024||p.currentURIBytes!=36||!p.currentUIDBytes||p.currentUIDBytes>1024||!detail::inputText(expected.liveRecipe,4096)||!detail::inputText(expected.liveMode,128)||!detail::inputText(expected.liveSpeed,128))return done();
 if(std::memcmp(p.currentURI,"spotify:track:",14))return done();for(size_t i=14;i<36;++i){char c=p.currentURI[i];if(!((c>='a'&&c<='z')||(c>='A'&&c<='Z')||(c>='0'&&c<='9')))return done();}
 if(action==Action::Publish && (!expected.liveRecipe.present||!expected.liveRecipe.count||!expected.liveMode.present||expected.liveMode.count!=4||std::memcmp(expected.liveMode.bytes,"auto",4)))return done();
#if SG_DRIVER
 if(action==Action::ConsumedDiagnostic){out.consumedModeProof=expected.consumedModeProof&&!expected.liveMode.present&&expected.liveRecipe.present&&expected.liveRecipe.count>0;if(!out.consumedModeProof)return done();}
#endif
 if(expected.liveMode.present && !((expected.liveMode.count==4&&!std::memcmp(expected.liveMode.bytes,"auto",4))||(expected.liveMode.count==4&&!std::memcmp(expected.liveMode.bytes,"none",4))||(expected.liveMode.count==5&&!std::memcmp(expected.liveMode.bytes,"mixed",5))))return done();
 if(expected.liveSpeed.present&&expected.liveSpeed.count)return done();
 if(action==Action::Cleanup&&(!expected.priorOwnedAttemptRecorded||!expected.conditionalMetadataCleanupComplete||!expected.priorOwnedRecipe||!expected.priorOwnedRecipeBytes||expected.priorOwnedRecipeBytes>4096||std::memchr(expected.priorOwnedRecipe,0,expected.priorOwnedRecipeBytes)))return done();
 out.ownerQualified=true;uint8_t present=0;
 if(!r.get(p.session+layout.currentPresentOffset,&present,1)||present!=1)return done();
 const uintptr_t source=p.session+layout.currentSourceOffset;
 if(!detail::matches(r,p.session+layout.sessionIDOffset,p.sid,p.sidBytes)||!detail::matches(r,p.session+layout.contextOffset,p.contextURI,p.contextBytes)||!detail::matches(r,source,p.currentURI,36)||!detail::matches(r,source+24,p.currentUID,p.currentUIDBytes))return done();
 out.currentMatches=true;out.actualSource=source;
 out.cachedURIMatches=detail::matches(r,p.controller+0x480,p.currentURI,36);if(!out.cachedURIMatches)return done();
 // Observe is strictly read-only. Once the exact held owner, control epoch,
 // current source identity, and controller binding are established, return
 // the borrowed source address for same-Core full-map copying. It never
 // relaxes Publish/Cleanup and does not imply any renderer action.
 if(action==Action::Observe)return done();
 uint8_t a=0,b=0,backend=0;uint32_t overrideValue=0;uint64_t removed=0;
 if(!r.get(p.controller+0x6A8,&a,1)||!r.get(p.controller+0x6A9,&b,1)||!r.get(p.controller+0x670,&backend,1)||!r.get(p.controller+0x798,&overrideValue,4))return done();
 out.cleanupDeferredPastTrack=action==Action::Cleanup&&a==0;
 out.flagsCompatible=a==1&&b==0&&backend==0&&overrideValue==0;if(!out.flagsCompatible)return done();
 if(!r.get(source+0x70,&removed,8)||removed)return done();out.removedEmpty=true;
 uint64_t map[2]={};if(!r.get(source+0x30,map,16))return done();uintptr_t begin=map[0];uint64_t count=map[1];if(count>4096||(count&&(!begin||begin%8||count>(UINTPTR_MAX-begin)/48)))return done();
 uintptr_t row=0;constexpr char backendKey[]="is_backend_transition";
 if(!sg_live_recipe_draft::detail::find(r,begin,count,backendKey,sizeof(backendKey)-1,row))return done();
 out.backendFalse=!row||detail::matches(r,row+24,"false",5);if(!out.backendFalse)return done();
 if(!sg_live_recipe_draft::detail::find(r,begin,count,sg_live_recipe_draft::kTransactionKey,sizeof(sg_live_recipe_draft::kTransactionKey)-1,row))return done();out.nonceAbsent=!row;if(!out.nonceAbsent)return done();
 constexpr char alternateKey[]="automix.backend_auto_transition";
 static_assert(sizeof(alternateKey)-1==31,"verified native alternate recipe key");
 if(!sg_live_recipe_draft::detail::find(r,begin,count,alternateKey,sizeof(alternateKey)-1,row))return done();
 if(row&&!detail::matches(r,row+24,"",0))return done();
 constexpr char modeKey[]="automix.mode",speedKey[]="item.speed";
 out.liveFieldsMatch=detail::field(r,begin,count,sg_live_recipe_draft::kRecipeKey,sizeof(sg_live_recipe_draft::kRecipeKey)-1,expected.liveRecipe)&&detail::field(r,begin,count,modeKey,sizeof(modeKey)-1,expected.liveMode)&&detail::field(r,begin,count,speedKey,sizeof(speedKey)-1,expected.liveSpeed);
 if(!out.liveFieldsMatch)return done();
 bool publishing=action==Action::Publish;
#if SG_DRIVER
 publishing=publishing||action==Action::ConsumedDiagnostic;
#endif
 out.cachedRecipesMatch=publishing?(detail::matches(r,p.controller+0x678,"",0)&&detail::matches(r,p.controller+0x690,"",0)):((detail::matches(r,p.controller+0x678,expected.priorOwnedRecipe,expected.priorOwnedRecipeBytes)||detail::matches(r,p.controller+0x678,"",0))&&detail::matches(r,p.controller+0x690,"",0));
 if(!out.cachedRecipesMatch){
  if(publishing&&detail::inputText(expected.baselineRecipe,4096)){
   out.primaryRecipe=detail::recipeState(r,p.controller+0x678,expected);
   out.alternateRecipe=detail::recipeState(r,p.controller+0x690,expected);
  }
  return done();
 }
 out.defaultSpeedChecked=true;
 const sg_default_speed::Preconditions qualified{true,true,true,true};const auto speed=sg_default_speed::Capture(qualified,source,p.controller,read);out.defaultSpeedCompatible=speed.compatibleAbsent;out.bytesRead=speed.bytesRead;
 return done();
}
} // namespace
