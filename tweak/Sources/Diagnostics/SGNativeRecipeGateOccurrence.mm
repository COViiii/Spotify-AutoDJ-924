#if SG_DRIVER
#include "SGNativeRecipeGateOccurrence.h"
#include <atomic>
#include <pthread.h>
#include <time.h>
static_assert(ATOMIC_LLONG_LOCK_FREE==2&&ATOMIC_BOOL_LOCK_FREE==2,"observer atomics must be lock-free");
namespace {
double uptime() noexcept {
 timespec now{};
 return clock_gettime(CLOCK_MONOTONIC, &now)==0 ? now.tv_sec + now.tv_nsec / 1e9 : 0;
}
// Native consumes the original argument synchronously as a const string. Keep
// the replacement alive on the owning Core thread past the tail call, even if
// Main cancels the scope concurrently. No other thread can assign it.
thread_local std::string retainedRecipe;
struct Recorder {
 std::atomic_flag lock=ATOMIC_FLAG_INIT;std::atomic<bool>active{false};std::atomic<uint64_t>epoch{1},armedEpoch{0},lost{0};
 gate_occurrence_draft::Binding binding;gate_occurrence_draft::Read read=nullptr;gate_occurrence_draft::ControlRead control=nullptr;pthread_t thread{};
 const std::string *replacement=nullptr;double replacementExpiry=0;
 const std::string *expectedRecipeArgument=nullptr;
 char sid[1024]={},context[1024]={},a[36]={},au[1024]={},b[36]={},bu[1024]={},cURI[36]={},cu[1024]={},dURI[36]={},du[1024]={};
 gate_occurrence_draft::Event events[64]={};size_t count=0;
 uint64_t stop()noexcept{active.store(false,std::memory_order_release);uint64_t old=epoch.load(std::memory_order_relaxed);for(;;){if(!old)return 0;const uint64_t next=old==UINT64_MAX?0:old+1;if(epoch.compare_exchange_weak(old,next,std::memory_order_acq_rel))return next;}}
 bool isArmed()const noexcept{return active.load(std::memory_order_acquire)&&armedEpoch.load(std::memory_order_acquire)==epoch.load(std::memory_order_acquire);}
 bool arm(const gate_occurrence_draft::Binding &v,gate_occurrence_draft::Read r,gate_occurrence_draft::ControlRead c,const std::string &recipe,bool compareOnly)noexcept {
  const uint64_t admitted=stop();
  if(!admitted||!r||!c||!v.controlRevision||c()!=v.controlRevision||!v.nativeImageVerified||!v.onCore||!v.heldSessionVerified||!v.base||!v.session||!v.controller||!v.sessionID||!v.sessionIDBytes||v.sessionIDBytes>1024||!v.expectedContextURI||!v.expectedContextURIBytes||v.expectedContextURIBytes>1024||!v.uriA||!v.uriB||!v.uidA||!v.uidB||!v.uidABytes||v.uidABytes>1024||!v.uidBBytes||v.uidBBytes>1024||std::memcmp(v.uriA,"spotify:track:",14)||std::memcmp(v.uriB,"spotify:track:",14)||std::memchr(v.sessionID,0,v.sessionIDBytes)||std::memchr(v.expectedContextURI,0,v.expectedContextURIBytes)||std::memchr(v.uidA,0,v.uidABytes)||std::memchr(v.uidB,0,v.uidBBytes))return false;
  for(size_t i=14;i<36;++i){const char*p=v.uriA;const char*q=v.uriB;auto valid=[](char x){return(x>='a'&&x<='z')||(x>='A'&&x<='Z')||(x>='0'&&x<='9');};if(!valid(p[i])||!valid(q[i]))return false;}
  if(recipe.size()>4096||(compareOnly&&recipe.empty()))return false;
  const auto validForward=[](const char *uri,const char *uid,size_t uidBytes)noexcept{
   if(!uri||!uid||!uidBytes||uidBytes>1024||std::memcmp(uri,"spotify:track:",14)||std::memchr(uid,0,uidBytes))return false;
   for(size_t i=14;i<36;++i){const unsigned char ch=uri[i];
    if(!((ch>='0'&&ch<='9')||(ch>='a'&&ch<='z')||(ch>='A'&&ch<='Z')))return false;
   }
   return true;
  };
  const bool forward=v.uriC||v.uidC||v.uidCBytes,promoted=v.uriD||v.uidD||v.uidDBytes;
  if(forward&&!validForward(v.uriC,v.uidC,v.uidCBytes))return false;
  if(promoted&&(!forward||!validForward(v.uriD,v.uidD,v.uidDBytes)))return false;
  const auto sameUID=[](const char *left,size_t leftBytes,const char *right,size_t rightBytes)noexcept{
   return leftBytes==rightBytes&&!std::memcmp(left,right,leftBytes);
  };
  if(forward&&(sameUID(v.uidC,v.uidCBytes,v.uidB,v.uidBBytes)||
               sameUID(v.uidC,v.uidCBytes,v.uidA,v.uidABytes)))return false;
  if(promoted&&(sameUID(v.uidD,v.uidDBytes,v.uidC,v.uidCBytes)||
                sameUID(v.uidD,v.uidDBytes,v.uidB,v.uidBBytes)||
                sameUID(v.uidD,v.uidDBytes,v.uidA,v.uidABytes)))return false;
  if(lock.test_and_set(std::memory_order_acquire))return false;
  replacement=nullptr;
  expectedRecipeArgument=nullptr;
  replacementExpiry=0;
  if(!recipe.empty()){
   const double now=uptime();
   if(!now){lock.clear(std::memory_order_release);return false;}
   try { retainedRecipe=recipe; } catch (...) {lock.clear(std::memory_order_release);return false;}
   if(compareOnly)expectedRecipeArgument=&retainedRecipe;
   else {replacement=&retainedRecipe;replacementExpiry=now+90;}
  }
  binding=v;read=r;control=c;thread=pthread_self();count=0;lost.store(0,std::memory_order_relaxed);
  std::memcpy(sid,v.sessionID,v.sessionIDBytes);std::memcpy(context,v.expectedContextURI,v.expectedContextURIBytes);std::memcpy(a,v.uriA,36);std::memcpy(au,v.uidA,v.uidABytes);std::memcpy(b,v.uriB,36);std::memcpy(bu,v.uidB,v.uidBBytes);
  binding.sessionID=sid;binding.expectedContextURI=context;binding.uriA=a;binding.uidA=au;binding.uriB=b;binding.uidB=bu;
  if(forward){std::memcpy(cURI,v.uriC,36);std::memcpy(cu,v.uidC,v.uidCBytes);binding.uriC=cURI;binding.uidC=cu;}
  if(promoted){std::memcpy(dURI,v.uriD,36);std::memcpy(du,v.uidD,v.uidDBytes);binding.uriD=dURI;binding.uidD=du;}
  armedEpoch.store(admitted,std::memory_order_release);bool valid=control()==v.controlRevision&&epoch.load(std::memory_order_acquire)==admitted;
  active.store(valid,std::memory_order_release);valid=valid&&epoch.load(std::memory_order_acquire)==admitted;
  lock.clear(std::memory_order_release);return valid;
 }
 uintptr_t observe(gate_occurrence_draft::Entry &e)noexcept {
  if(!isArmed())return 0;
  if(lock.test_and_set(std::memory_order_acquire)){lost.fetch_add(1,std::memory_order_relaxed);return 0;}
  const uint64_t admitted=epoch.load(std::memory_order_acquire);
  uintptr_t argument=0;
  if(isArmed()){
   auto input=binding;input.onCore=input.onCore&&pthread_equal(thread,pthread_self());
   auto event=gate_occurrence_draft::capture(input,e,read,control);
   const bool currentPair=!input.uriC&&event.observedPairMatchesExpected&&event.defaultCompatible&&
       event.bothCachedEmpty&&event.selectedIndex==0;
   const bool forwardPair=input.uriC&&event.forwardPairOverrideReady;
   if(expectedRecipeArgument&&event.observedPairMatchesExpected&&event.controlMatches){
    gate_occurrence_draft::Reader bytes{read};
    event.nativeRecipeMatchesExpected=bytes.string(e.x[5],expectedRecipeArgument->data(),
        expectedRecipeArgument->size(),event.nativeRecipeComparisonKnown,4096);
    if(control()!=input.controlRevision){
     event.controlMatches=false;
     event.observedPairMatchesExpected=false;
     event.nativeRecipeComparisonKnown=false;
     event.nativeRecipeMatchesExpected=false;
    }
   }
   if(replacement && count<64 && (currentPair||forwardPair) && event.controlMatches){
    const double now=uptime();
    sg_default_speed::detail::Reader reader{read};
    sg_default_speed::detail::String nativeRecipe;
    const bool emptyArgument=e.x[5]%8==0 &&
      sg_default_speed::detail::string(reader,e.x[5],65536,nativeRecipe) && !nativeRecipe.length;
    if(emptyArgument && now>0 && now<replacementExpiry &&
       (forwardPair||gate_occurrence_draft::proveFirstForward(input,read,control).exact()) &&
       control()==input.controlRevision && isArmed() && epoch.load(std::memory_order_acquire)==admitted){
      argument=reinterpret_cast<uintptr_t>(replacement);
      replacement=nullptr; // one original call per explicitly armed experiment
      event.recipeArgumentReplaced=true;
    }
   }
   if(isArmed()&&epoch.load(std::memory_order_acquire)==admitted){
    if(count<64){
     if(event.loadedCurrentCall && event.nativeRecipeMatchesExpected &&
        admitted<=UINT64_MAX>>7 && e.entrySP<=UINTPTR_MAX-0xAE0 && e.x[8]==e.entrySP+0xAE0)
      e.resultToken=(admitted<<7)|(count+1);
     events[count++]=event;
    }else lost.fetch_add(1,std::memory_order_relaxed);
   }else argument=0;
  }
  lock.clear(std::memory_order_release);
  return argument;
 }
 void observeResult(const gate_occurrence_draft::Entry &e)noexcept {
  if(!e.resultToken || lock.test_and_set(std::memory_order_acquire))return;
  const uint64_t index=(e.resultToken&127)-1;
  const uint64_t admitted=e.resultToken>>7;
  if(index<count && isArmed() && armedEpoch.load(std::memory_order_acquire)==admitted &&
     pthread_equal(thread,pthread_self()) && control()==binding.controlRevision){
   auto event=events[index];
   gate_occurrence_draft::captureLoadedResult(event,e,read);
   if(isArmed() && epoch.load(std::memory_order_acquire)==admitted &&
      control()==binding.controlRevision)events[index]=event;
  }
  lock.clear(std::memory_order_release);
 }
} recorder;
}
bool SGNativeRecipeGateOccurrenceArmOnCore(const gate_occurrence_draft::Binding &b,gate_occurrence_draft::Read r,gate_occurrence_draft::ControlRead c,const std::string &recipe,bool compareOnly)noexcept{return recorder.arm(b,r,c,recipe,compareOnly);}
void SGNativeRecipeGateOccurrenceStop()noexcept{recorder.stop();}
bool SGNativeRecipeGateOccurrenceIsArmed()noexcept{return recorder.isArmed();}
uintptr_t SGNativeRecipeGateOccurrenceObserve(gate_occurrence_draft::Entry *e)noexcept{return e?recorder.observe(*e):0;}
extern "C" __attribute__((visibility("hidden")))
void SGNativeRecipeGateObserveResult(const gate_occurrence_draft::Entry *e)noexcept{if(e)recorder.observeResult(*e);}
size_t SGNativeRecipeGateOccurrenceCopy(gate_occurrence_draft::Event *out,size_t cap,uint64_t&dropped,bool*available)noexcept {
 if(available)*available=false;if(!out||recorder.lock.test_and_set(std::memory_order_acquire))return 0;
 if(available)*available=true;size_t n=recorder.count<cap?recorder.count:cap;std::memcpy(out,recorder.events,n*sizeof(*out));dropped=recorder.lost.load(std::memory_order_relaxed);recorder.lock.clear(std::memory_order_release);return n;
}
#endif
