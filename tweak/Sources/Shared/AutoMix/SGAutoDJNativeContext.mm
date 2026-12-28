#import "../../Core/SGAutoDJContextPolicy.h"
#include "../../Core/SGAutoDJImageProfile.hpp"
#import "SGAutoDJNativeContext.h"
#include <atomic>
#include <cmath>
#include <cstring>
#include <string>
#include <mach-o/dyld.h>
#include <mach/mach.h>
extern "C" {
uintptr_t SGAutoDJNativeContextOriginalTarget __attribute__((visibility("hidden"))) = 0;
void SGAutoDJNativeContextForwarder(void);
void SGAutoDJNativeContextInvoke(uintptr_t,void*,const void*,const void*,const void*,void*);
}
namespace {
constexpr uintptr_t preferred=0x100000000;
struct NativeContextAddresses {
 uintptr_t ownerTable, ownerGetter, ownerDelegate, updater, ctor, dtor, erase, callableTable, callableInvoke;
 uint32_t updateWords[2];
 bool checkCallable;
};
constexpr NativeContextAddresses kAddr9190 = {
 0x10CA489A0, 0x10104192C, 0x106CDA434, 0x10317BAD8, 0x102E0DFBC, 0x101571B84, 0x10366E484,
 0x10CAB0930, 0x1099B0188, {0xA9BA6FFC, 0xA90167FA}, true
};
constexpr NativeContextAddresses kAddr924 = {
 0x10DD52AA8, 0x101CD5920, 0x1010498EC, 0x10176DDBC, 0x102A9A110, 0x104C7A790, 0x106784FAC,
 0, 0, {0xAA1E03E4, 0x959647B6}, false
};
constexpr size_t identityBytes=1024,contextBytes=0x418;
const std::string nonceKey="vitrine.autodj.transaction";
static_assert(sizeof(std::string)==0x18&&alignof(std::string)==8,"verified native libc++ string ABI");
struct Text {char bytes[identityBytes]={};size_t size=0;};
// Session scopes the main-owned ledger; native SID validation stays in the
// ordinary UpdateContextTrack service. The unique nonce binds this request;
// native internal key is only shape-checked, never confused with external SID.
struct Binding {Text session,context,uri,uid,nonce,mode;char recipe[65536]={};size_t recipeSize=0;bool hasRecipe=false,hasMode=false;uint64_t diagnosticOrdinal=0;char oldNonces[1024][36]={};size_t oldNonceCount=0;};
struct Range {uintptr_t begin=0,end=0;bool executable=false;};
struct Image {uintptr_t base=0;Range ranges[32]={};size_t count=0;bool is924=false;
 const NativeContextAddresses &addr()const{return is924 ? kAddr924 : kAddr9190;}
 uintptr_t address(uintptr_t p)const{return base+p-preferred;}
 bool contains(uintptr_t p,size_t n,bool code)const{if(!p||!n||p>UINTPTR_MAX-n)return false;for(size_t i=0;i<count;++i)if((!code||ranges[i].executable)&&p>=ranges[i].begin&&p+n<=ranges[i].end)return true;return false;}
};
Image image;
std::atomic_flag lock=ATOMIC_FLAG_INIT;
std::atomic<bool> installed{false},pending{false};
std::atomic<uint64_t> entered{0},accepted{0},copied{0},nonceErased{0},returned{0},rejected{0},busy{0},failures{0};
std::atomic<unsigned> installError{0};
Binding binding;
NSString *latestToken; // Main-thread only; never read by the native bridge.
NSMutableSet<NSString*> *acknowledgedNonces;
NSMutableSet<NSString*> *ownedNonces; // At most128 track slots x8 unresolved aliases, main only.
NSMutableArray<NSMutableDictionary*> *ownershipSlots;
NSMutableDictionary<NSString*,NSDictionary*> *diagnosticTransactions; // SG_DRIVER-only status provenance; no native reader access.
#if SG_DRIVER
uint64_t diagnosticSequence=0;
#endif
NSString *ledgerSession,*ledgerContext;
std::atomic<uint64_t> ownedCount{0},completedCount{0},endedCount{0},retryAliasCount{0},slotCount{0},ownershipRefusals{0};
using Copy=void(*)(void*,const void*);using Destroy=void(*)(void*);using Erase=void(*)(void*,const std::string*);
Copy copyContext=nullptr;Destroy destroyContext=nullptr;Erase eraseKey=nullptr;
bool shaped(const void*p,size_t n){uintptr_t v=reinterpret_cast<uintptr_t>(p);return v&&!(v%8)&&v<=UINTPTR_MAX-n;}
bool eq(const std::string&s,const Text&t){return s.size()==t.size&&!std::memcmp(s.data(),t.bytes,t.size);}
bool literal(const std::string&s,const char*p){size_t n=std::strlen(p);return s.size()==n&&!std::memcmp(s.data(),p,n);}
bool text(NSString*s,Text&t){if(![s isKindOfClass:NSString.class])return false;NSData*d=[s dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];if(!d.length||d.length>identityBytes||std::memchr(d.bytes,0,d.length))return false;std::memcpy(t.bytes,d.bytes,d.length);t.size=d.length;return true;}
bool supportedContextURI(const Text&t){return SGAutoDJContextKindBytes(t.bytes,t.size)!=SGAutoDJContextUnsupported;}
bool span(uintptr_t b,uintptr_t e,size_t stride,size_t limit,size_t&n){if(e<b||b%8||e%8||(e-b)%stride||(e!=b&&!b))return false;n=(e-b)/stride;return n<=limit;}
bool spend(size_t n,size_t&remaining){if(n>remaining)return false;remaining-=n;return true;}
bool knownOldNonce(const std::string&value,const Binding&b){if(value.size()!=36)return false;size_t lo=0,hi=b.oldNonceCount;while(lo<hi){size_t mid=lo+(hi-lo)/2;int c=std::memcmp(value.data(),b.oldNonces[mid],36);if(!c)return true;if(c<0)hi=mid;else lo=mid+1;}return false;}
bool metadata(const uint8_t*map,const Binding&b,bool source,bool expectNonce,size_t&entries,size_t&bytes){
 uintptr_t begin=0;uint64_t n=0;std::memcpy(&begin,map,8);std::memcpy(&n,map+8,8);
 if(n>4096||n>entries||(n&&!begin)||begin%8||n>(UINTPTR_MAX-begin)/0x30)return false;entries-=n;
 bool foundNonce=false,foundRecipe=false,foundMode=false;const std::string*previous=nullptr;
 for(size_t i=0;i<n;++i){auto p=reinterpret_cast<const uint8_t*>(begin+i*0x30);auto&k=*reinterpret_cast<const std::string*>(p);auto&v=*reinterpret_cast<const std::string*>(p+0x18);
  if(k.size()>identityBytes||v.size()>65536||!spend(k.size(),bytes)||!spend(v.size(),bytes)||(previous&&previous->compare(k)>=0))return false;previous=&k;
  if(literal(k,"vitrine.autodj.transaction")){if(source){if(!expectNonce||!eq(v,b.nonce))return false;foundNonce=true;}else if(eq(v,b.nonce)||!knownOldNonce(v,b))return false;}
  if(source&&literal(k,"automix.auto_transition_recipe")){if(!b.hasRecipe||v.size()!=b.recipeSize||std::memcmp(v.data(),b.recipe,b.recipeSize))return false;foundRecipe=true;}
  if(source&&literal(k,"automix.mode")){if(!b.hasMode||!eq(v,b.mode))return false;foundMode=true;}
 }
 return !source||(foundNonce==expectNonce&&foundRecipe==b.hasRecipe&&foundMode==b.hasMode);
}
bool eligible(const void*raw,const Binding&b,bool expectNonce,uint8_t**source=nullptr){
 if(source)*source=nullptr;if(!shaped(raw,contextBytes))return false;auto c=static_cast<const uint8_t*>(raw);
 if(!eq(*reinterpret_cast<const std::string*>(c),b.context)||c[0x60]!=1)return false;
 size_t bytes=2*1024*1024,entries=32768,pages=0,total=0,matches=0;uintptr_t pb=0,pe=0;auto&url=*reinterpret_cast<const std::string*>(c+0x18);
 if(url.size()>4096||!spend(b.context.size,bytes)||!spend(url.size(),bytes)||!metadata(c+0x30,b,false,expectNonce,entries,bytes))return false;
 std::memcpy(&pb,c+0x48,8);std::memcpy(&pe,c+0x50,8);if(!span(pb,pe,0x68,256,pages)||!pages)return false;
 uint8_t*matched=nullptr;
 for(size_t p=0;p<pages;++p){auto page=reinterpret_cast<const uint8_t*>(pb+p*0x68);auto&url0=*reinterpret_cast<const std::string*>(page);
  if(url0.size()>4096||!spend(url0.size(),bytes)||!reinterpret_cast<const std::string*>(page+0x18)->empty()||page[0x48]!=1||!metadata(page+0x50,b,false,expectNonce,entries,bytes))return false;
  uintptr_t tb=0,te=0;size_t tracks=0;std::memcpy(&tb,page+0x30,8);std::memcpy(&te,page+0x38,8);
  if(!span(tb,te,0x48,8192,tracks)||!tracks||tracks>8192-total)return false;total+=tracks;
  for(size_t t=0;t<tracks;++t){auto track=reinterpret_cast<const uint8_t*>(tb+t*0x48);auto&uri=*reinterpret_cast<const std::string*>(track);auto&uid=*reinterpret_cast<const std::string*>(track+0x18);
   if(uri.empty()||uri.size()>identityBytes||uid.empty()||uid.size()>identityBytes||!spend(uri.size(),bytes)||!spend(uid.size(),bytes))return false;
   bool u=eq(uri,b.uri),d=eq(uid,b.uid);if(u!=d)return false;if(u){++matches;matched=const_cast<uint8_t*>(track);}
   if(!metadata(track+0x30,b,u,expectNonce,entries,bytes))return false;
  }
 }
 if(matches!=1)return false;if(source)*source=matched;return true;
}
bool nativeOwner(const void*owner){
 const auto &ad = image.addr();
 if(!shaped(owner,0x58))return false;uintptr_t table=0,target=0,vt=0,a=0,b=0,c=0,invoke=0;std::memcpy(&table,owner,8);
 if(table!=image.address(ad.ownerTable)||!image.contains(table,0x1D0,false))return false;
 std::memcpy(&a,reinterpret_cast<void*>(table+0x30),8);std::memcpy(&b,reinterpret_cast<void*>(table+0xB8),8);std::memcpy(&c,reinterpret_cast<void*>(table+0x1C8),8);
 if(a!=image.address(ad.ownerGetter)||c!=image.address(ad.ownerDelegate)||b!=reinterpret_cast<uintptr_t>(&SGAutoDJNativeContextForwarder))return false;
 if(!ad.checkCallable){
  uintptr_t delegatePtr=0;std::memcpy(&delegatePtr,static_cast<const uint8_t*>(owner)+0x20,8);
  return delegatePtr!=0 && !(delegatePtr%8);
 }
 std::memcpy(&target,static_cast<const uint8_t*>(owner)+0x50,8);if(target!=reinterpret_cast<uintptr_t>(owner)+0x38)return false;
 std::memcpy(&vt,reinterpret_cast<void*>(target),8);if(vt!=image.address(ad.callableTable)||!image.contains(vt,0x38,false))return false;
 std::memcpy(&invoke,reinterpret_cast<void*>(vt+0x30),8);return invoke==image.address(ad.callableInvoke)&&image.contains(invoke,4,true);
}
// The packaged main image has149 load commands (clean146); retain the byte
// bound and accommodate validated injected dylib load commands without assuming
// a small system-image command count. Harness parses the same real headers.
bool discoverHeader(const mach_header_64*h,Image&out){
 if(!h||h->magic!=MH_MAGIC_64||h->ncmds>512||h->sizeofcmds>65536)return false;
 out.base=reinterpret_cast<uintptr_t>(h);const uint8_t*p=reinterpret_cast<const uint8_t*>(h+1),*end=p+h->sizeofcmds;
 sg_autodj_profile::Kind kind=sg_autodj_profile::Kind::Unknown;
 for(uint32_t i=0;i<h->ncmds;++i){if(size_t(end-p)<sizeof(load_command))return false;auto c=reinterpret_cast<const load_command*>(p);if(c->cmdsize<sizeof(load_command)||c->cmdsize>size_t(end-p))return false;
  if(c->cmd==LC_UUID){if(c->cmdsize<sizeof(uuid_command))return false;kind=sg_autodj_profile::kindForUUID(reinterpret_cast<const uuid_command*>(p)->uuid);}
  if(c->cmd==LC_SEGMENT_64){if(c->cmdsize<sizeof(segment_command_64))return false;auto s=reinterpret_cast<const segment_command_64*>(p);if((s->initprot&VM_PROT_READ)&&s->vmsize){if(out.count==32||s->vmaddr<preferred||s->vmaddr-preferred>UINTPTR_MAX-out.base||s->vmsize>UINTPTR_MAX-(out.base+s->vmaddr-preferred))return false;out.ranges[out.count++]={out.base+s->vmaddr-preferred,out.base+s->vmaddr-preferred+s->vmsize,bool(s->initprot&VM_PROT_EXECUTE)};}}
  p+=c->cmdsize;
 }
 out.is924=(kind==sg_autodj_profile::Kind::Spotify924);
 return kind!=sg_autodj_profile::Kind::Unknown;
}
bool discover(Image&out){return discoverHeader(reinterpret_cast<const mach_header_64*>(_dyld_get_image_header(0)),out);}
bool code(const Image&i,uintptr_t p,const uint32_t*words,size_t bytes){uintptr_t at=i.address(p);return i.contains(at,bytes,true)&&!std::memcmp(reinterpret_cast<void*>(at),words,bytes);}
bool replaceSlot(uintptr_t address,uintptr_t expected,uintptr_t replacement){
 vm_address_t region=address;vm_size_t size=0;vm_region_basic_info_data_64_t info={};mach_msg_type_number_t count=VM_REGION_BASIC_INFO_COUNT_64;mach_port_t object=MACH_PORT_NULL;
 kern_return_t kr=vm_region_64(mach_task_self(),&region,&size,VM_REGION_BASIC_INFO_64,reinterpret_cast<vm_region_info_t>(&info),&count,&object);if(object)mach_port_deallocate(mach_task_self(),object);
 if(kr!=KERN_SUCCESS||size<8||address<region||address-region>size-8||(info.protection&VM_PROT_EXECUTE)||!(info.protection&VM_PROT_READ))return false;
 vm_address_t page=address&~(static_cast<vm_address_t>(vm_page_size)-1);
 if(address-page>vm_page_size-8||vm_protect(mach_task_self(),page,vm_page_size,FALSE,info.protection|VM_PROT_WRITE|VM_PROT_COPY)!=KERN_SUCCESS)return false;
 const uintptr_t native=expected;bool changed=__atomic_compare_exchange_n(reinterpret_cast<uintptr_t*>(address),&expected,replacement,false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE);
 bool restored=vm_protect(mach_task_self(),page,vm_page_size,FALSE,info.protection)==KERN_SUCCESS;
 if(!restored&&changed){uintptr_t ours=replacement;__atomic_compare_exchange_n(reinterpret_cast<uintptr_t*>(address),&ours,native,false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE);vm_protect(mach_task_self(),page,vm_page_size,FALSE,info.protection);}
 return changed&&restored;
}
bool installImage(const Image&candidate){
 const auto &ad = candidate.addr();
 const uint32_t copyWords[2]={0xA9BE4FF4,0xA9017BFD},eraseWords[4]={0xD10143FF,0xA90257F6,0xA9034FF4,0xA9047BFD};
 const uint32_t getterWords[2]={0xD100C3FF,0xA9014FF4},delegateWords[2]={0xF9401409,0x3DC00800},invokeWords[2]={0xA9BB6FFC,0xA9015FF8};
 if(!code(candidate,ad.ownerGetter,getterWords,8)||!code(candidate,ad.ownerDelegate,delegateWords,8)||
    (ad.checkCallable && !code(candidate,ad.callableInvoke,invokeWords,8))||
    !code(candidate,ad.ctor,copyWords,8)||!code(candidate,ad.dtor,copyWords,8)||
    !code(candidate,ad.updater,ad.updateWords,8)||!code(candidate,ad.erase,eraseWords,16)){installError.store(2);return false;}
 uintptr_t table=candidate.address(ad.ownerTable),entry=0,original=candidate.address(ad.updater);if(!candidate.contains(table,0x1D0,false)){installError.store(3);return false;}
 uintptr_t getter=0,delegate=0,invoke=0;std::memcpy(&getter,reinterpret_cast<void*>(table+0x30),8);std::memcpy(&delegate,reinterpret_cast<void*>(table+0x1C8),8);
 if(ad.checkCallable){
  uintptr_t callable=candidate.address(ad.callableTable);if(!candidate.contains(callable,0x38,false)){installError.store(3);return false;}std::memcpy(&invoke,reinterpret_cast<void*>(callable+0x30),8);
 }
 if(getter!=candidate.address(ad.ownerGetter)||delegate!=candidate.address(ad.ownerDelegate)||(ad.checkCallable&&invoke!=candidate.address(ad.callableInvoke))){installError.store(3);return false;}
 std::memcpy(&entry,reinterpret_cast<void*>(table+0xB8),8);uintptr_t ours=reinterpret_cast<uintptr_t>(&SGAutoDJNativeContextForwarder),published=__atomic_load_n(&SGAutoDJNativeContextOriginalTarget,__ATOMIC_ACQUIRE);
 if(entry==ours)return installed.load()&&published==original&&image.base==candidate.base;
 if(entry!=original||(published&&published!=original)){installError.store(4);return false;}
 image=candidate;copyContext=reinterpret_cast<Copy>(candidate.address(ad.ctor));destroyContext=reinterpret_cast<Destroy>(candidate.address(ad.dtor));eraseKey=reinterpret_cast<Erase>(candidate.address(ad.erase));
 // Immutable before publication: even a concurrent unarmed entry has an original.
 if(!published)__atomic_store_n(&SGAutoDJNativeContextOriginalTarget,original,__ATOMIC_RELEASE);
 if(!replaceSlot(table+0xB8,original,ours)){installError.store(5);return false;}
 installed.store(true,std::memory_order_release);installError.store(0);return true;
}
struct Clone {alignas(8)uint8_t storage[contextBytes];bool live=false;~Clone(){if(live)destroyContext(storage);}};
}
extern "C" BOOL SGAutoDJNativeContextRecognizesImage(void) {
 Image candidate{}; return discover(candidate);
}
extern "C" BOOL SGAutoDJNativeContextInstall(NSString**error){
 if(!NSThread.isMainThread){if(error)*error=@"native-context-main-thread-required";return NO;}
 if(installed.load()){const auto &ad=image.addr();uintptr_t current=0;std::memcpy(&current,reinterpret_cast<void*>(image.address(ad.ownerTable)+0xB8),8);if(current==reinterpret_cast<uintptr_t>(&SGAutoDJNativeContextForwarder)&&__atomic_load_n(&SGAutoDJNativeContextOriginalTarget,__ATOMIC_ACQUIRE)==image.address(ad.updater))return YES;if(error)*error=@"native-context-slot-changed";return NO;}Image candidate;if(!discover(candidate)){installError.store(1);if(error)*error=@"native-context-image-unsupported";return NO;}
 if(!installImage(candidate)){if(error)*error=@"native-context-install-refused";return NO;}return YES;
}
extern "C" NSDictionary *SGAutoDJNativeContextRegisterTransaction(NSString*session,NSString*context,NSString*uri,NSString*uid,NSDictionary*metadata,NSString**error){
 if(!NSThread.isMainThread){if(error)*error=@"native-context-main-thread-required";return nil;}
 if(![metadata isKindOfClass:NSDictionary.class]||metadata.count>4096){if(error)*error=@"native-context-metadata-invalid";return nil;}
 Binding next;bool good=text(session,next.session)&&text(context,next.context)&&text(uri,next.uri)&&text(uid,next.uid)&&supportedContextURI(next.context);
 NSMutableDictionary *stable=[NSMutableDictionary dictionaryWithCapacity:metadata.count];
 size_t bytes=0;for(id k in metadata){id v=metadata[k];if(![k isKindOfClass:NSString.class]||![v isKindOfClass:NSString.class]){good=false;break;}NSData*kd=[k dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];NSData*vd=[v dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];if(!kd||!vd||kd.length>identityBytes||vd.length>65536||kd.length+vd.length>2*1024*1024-bytes){good=false;break;}bytes+=kd.length+vd.length;stable[[k copy]]=[v copy];}
 if(!good){if(error)*error=@"native-context-metadata-invalid";return nil;}
 id recipe=stable[@"automix.auto_transition_recipe"],mode=stable[@"automix.mode"];
 if(recipe){NSData*d=[recipe dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];if(d.length>sizeof(next.recipe))good=false;else{next.hasRecipe=true;next.recipeSize=d.length;if(d.length)std::memcpy(next.recipe,d.bytes,d.length);}}
 if(mode){next.hasMode=true;NSData*d=[mode dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];if(!d||d.length>identityBytes)good=false;else{next.mode.size=d.length;if(d.length)std::memcpy(next.mode.bytes,d.bytes,d.length);}}
 if(!good){if(error)*error=@"native-context-binding-invalid";return nil;}
 NSString *oldNonce=stable[@"vitrine.autodj.transaction"];
 if(!ownedNonces){ownedNonces=[NSMutableSet setWithCapacity:1024];ownershipSlots=[NSMutableArray arrayWithCapacity:128];}
 if(![ledgerSession isEqualToString:session]||![ledgerContext isEqualToString:context]){
  pending.store(false,std::memory_order_release);endedCount.fetch_add(ownedNonces.count);[ownedNonces removeAllObjects];[acknowledgedNonces removeAllObjects];[ownershipSlots removeAllObjects];[diagnosticTransactions removeAllObjects];ownedCount.store(0);slotCount.store(0);latestToken=nil;ledgerSession=[session copy];ledgerContext=[context copy];
 }
 if(stable.count==4096&&!oldNonce){if(error)*error=@"native-context-metadata-full";return nil;}
 NSMutableDictionary *slot=nil;
 for(NSMutableDictionary *candidate in ownershipSlots)if([candidate[@"uri"] isEqualToString:uri]&&[candidate[@"uid"] isEqualToString:uid]){slot=candidate;break;}
 NSMutableSet *aliases=slot[@"aliases"];
 bool ownsOld=oldNonce&&[aliases containsObject:oldNonce];
 if(oldNonce&&!ownsOld){if(error)*error=@"native-context-nonce-unowned";return nil;}
 if((!slot&&ownershipSlots.count==128)||(slot&&aliases.count==8)){ownershipRefusals.fetch_add(1);if(error)*error=@"native-context-ownership-limit";return nil;}
 [stable removeObjectForKey:@"vitrine.autodj.transaction"];
 if(!SGAutoDJNativeContextInstall(error))return nil;
 NSString*token=NSUUID.UUID.UUIDString;if(!text(token,next.nonce))return nil;
#if SG_DRIVER
 next.diagnosticOrdinal=++diagnosticSequence;
#endif
 if(lock.test_and_set(std::memory_order_acquire)){if(error)*error=@"native-context-busy";return nil;}
 if(pending.load()){lock.clear(std::memory_order_release);if(error)*error=@"native-context-transaction-pending";return nil;}
 // The immutable native snapshot recognizes only known old aliases, and uses
 // binary search; no native callback reads the Foundation ledger.
 for(NSString *known in [[ownedNonces allObjects] sortedArrayUsingSelector:@selector(compare:)]){if(known.length!=36||next.oldNonceCount==1024){lock.clear(std::memory_order_release);if(error)*error=@"native-context-nonce-snapshot-invalid";return nil;}const char *uuid=known.UTF8String;if(!uuid){lock.clear(std::memory_order_release);return nil;}std::memcpy(next.oldNonces[next.oldNonceCount++],uuid,36);}
 if(!slot){aliases=[NSMutableSet setWithCapacity:8];slot=[@{@"uri":[uri copy],@"uid":[uid copy],@"aliases":aliases} mutableCopy];[ownershipSlots addObject:slot];}
 else retryAliasCount.fetch_add(1);
 [aliases addObject:token];[ownedNonces addObject:token];
#if SG_DRIVER
 if(!diagnosticTransactions)diagnosticTransactions=[NSMutableDictionary dictionaryWithCapacity:128];
 NSString *writeKind=next.hasRecipe?(next.hasMode?@"recipe+mode":@"recipe-only"):(next.hasMode?@"mode-only":@"metadata-only");
 diagnosticTransactions[token]=@{@"ordinal":@(next.diagnosticOrdinal),@"sessionID":[session copy],@"contextURI":[context copy],@"uri":[uri copy],@"uid":[uid copy],@"hasRecipe":@(next.hasRecipe),@"hasMode":@(next.hasMode),@"modeValue":next.hasMode?([stable[@"automix.mode"] isKindOfClass:NSString.class]?stable[@"automix.mode"]:@""):@"(absent)",@"writeKind":writeKind,@"registeredAt":@(NSProcessInfo.processInfo.systemUptime)};
#endif
 ownedCount.store(ownedNonces.count);slotCount.store(ownershipSlots.count);
 binding=next;latestToken=[token copy];pending.store(true,std::memory_order_release);lock.clear(std::memory_order_release);
 NSMutableDictionary*copy=[stable mutableCopy];copy[@"vitrine.autodj.transaction"]=token;return @{@"metadata":[copy copy],@"operationToken":token};
}
// Registration/cancellation live on main. A stale token cannot cancel a newer
// request, and cancellation never waits for the Core bridge's bounded scan.
extern "C" void SGAutoDJNativeContextCancelTransaction(NSString*token){if(NSThread.isMainThread&&[latestToken isEqualToString:token])pending.store(false,std::memory_order_release);}
extern "C" void SGAutoDJNativeContextCompleteTransaction(NSString*token){
 if(!NSThread.isMainThread||![token isKindOfClass:NSString.class])return;SGAutoDJNativeContextCancelTransaction(token);
 if(![ownedNonces containsObject:token])return;
 [ownedNonces removeObject:token];[acknowledgedNonces removeObject:token];ownedCount.store(ownedNonces.count);completedCount.fetch_add(1);
#if SG_DRIVER
 [diagnosticTransactions removeObjectForKey:token];
#endif
 for(size_t i=0;i<ownershipSlots.count;++i){NSMutableSet *aliases=ownershipSlots[i][@"aliases"];if([aliases containsObject:token]){[aliases removeObject:token];if(!aliases.count)[ownershipSlots removeObjectAtIndex:i];break;}}
 slotCount.store(ownershipSlots.count);
}
extern "C" void SGAutoDJNativeContextAcknowledgeTransaction(NSString *token) {
 if(!NSThread.isMainThread||!token.length||![ownedNonces containsObject:token])return;
 if(!acknowledgedNonces)acknowledgedNonces=[NSMutableSet setWithCapacity:128];
 [acknowledgedNonces addObject:token];
}
extern "C" BOOL SGAutoDJNativeContextCompleteRestoredScope(NSString *token, NSDictionary *receipt) {
 if(!NSThread.isMainThread||![latestToken isEqualToString:token]||![acknowledgedNonces containsObject:token]||
    ![receipt[@"outcome"] isEqual:@"restored"]||![receipt[@"kind"] isEqual:@"restore"]||
    ![ledgerSession isEqual:receipt[@"sessionID"]]||![ledgerContext isEqual:receipt[@"contextURI"]])return NO;
 NSSet *finished=nil;
 for(NSDictionary *slot in ownershipSlots){
  NSSet *aliases=slot[@"aliases"];
  if([aliases containsObject:token]&&[slot[@"uri"] isEqual:receipt[@"uri"]]&&
     [slot[@"uid"] isEqual:receipt[@"uid"]]){finished=[aliases copy];break;}
 }
 if(!finished)return NO;
 for(NSString *alias in finished)
  if([acknowledgedNonces containsObject:alias])SGAutoDJNativeContextCompleteTransaction(alias);
 return YES;
}
extern "C" void SGAutoDJNativeContextStop(void){pending.store(false,std::memory_order_release);}
extern "C" NSDictionary *SGAutoDJNativeContextStatus(void){
 NSMutableDictionary *result=[@{@"installed":@(installed.load()),@"pending":@(pending.load()),@"installError":@(installError.load()),@"ownedNonces":@(ownedCount.load()),@"completedNonces":@(completedCount.load()),@"endedNonces":@(endedCount.load()),@"retryAliases":@(retryAliasCount.load()),@"ownedTrackSlots":@(slotCount.load()),@"unresolvedNonces":@(ownedCount.load()),@"ownershipRefusals":@(ownershipRefusals.load()),@"entered":@(entered.load()),@"accepted":@(accepted.load()),@"copied":@(copied.load()),@"nonceErased":@(nonceErased.load()),@"returned":@(returned.load()),@"rejected":@(rejected.load()),@"busy":@(busy.load()),@"failures":@(failures.load())} mutableCopy];
#if SG_DRIVER
 NSMutableArray *scopes=[NSMutableArray arrayWithCapacity:MIN(ownershipSlots.count,(NSUInteger)128)];double now=NSProcessInfo.processInfo.systemUptime;
 for(NSDictionary *slot in ownershipSlots){NSSet *aliases=slot[@"aliases"];if(![aliases isKindOfClass:NSSet.class]||!aliases.count)continue;NSMutableArray *transactions=[NSMutableArray arrayWithCapacity:MIN(aliases.count,(NSUInteger)8)];
  for(NSString *token in aliases){NSDictionary *detail=diagnosticTransactions[token];if(!detail)continue;double registered=[detail[@"registeredAt"]doubleValue];
   [transactions addObject:@{@"ordinal":detail[@"ordinal"]?:@0,@"sessionID":detail[@"sessionID"]?:@"",@"contextURI":detail[@"contextURI"]?:@"",@"uri":detail[@"uri"]?:@"",@"uid":detail[@"uid"]?:@"",@"hasRecipe":detail[@"hasRecipe"]?:@NO,@"hasMode":detail[@"hasMode"]?:@NO,@"modeValue":detail[@"modeValue"]?:@"",@"writeKind":detail[@"writeKind"]?:@"unknown",@"ageSeconds":@(isfinite(registered)&&registered>0&&now>=registered?now-registered:-1),@"acknowledged":@([acknowledgedNonces containsObject:token]), @"latestArmed":@([token isEqualToString:latestToken]&&pending.load(std::memory_order_acquire))}];
  }
  if(transactions.count)[scopes addObject:@{@"uri":slot[@"uri"]?:@"",@"uid":slot[@"uid"]?:@"",@"unresolvedAliasCount":@(aliases.count),@"transactions":transactions}];
 }
 result[@"unresolvedScopes"]=scopes;
#endif
 return [result copy];
}
extern "C" uintptr_t SGAutoDJNativeContextUnwrapUpdater(uintptr_t table,uintptr_t entry){const auto &ad=image.addr();if(installed.load()&&table==image.address(ad.ownerTable)&&entry==reinterpret_cast<uintptr_t>(&SGAutoDJNativeContextForwarder)&&__atomic_load_n(&SGAutoDJNativeContextOriginalTarget,__ATOMIC_ACQUIRE)==image.address(ad.updater))return image.address(ad.updater);return entry;}
__attribute__((noinline)) static void performNativeContext(void*owner,const void*context,const void*key,const void*options,void*sret){
 bool use=false;Binding current;
 if(pending.load(std::memory_order_acquire)){
  if(lock.test_and_set(std::memory_order_acquire))busy.fetch_add(1);
  else{if(pending.load()&&nativeOwner(owner)&&shaped(key,0x18)&&!static_cast<const std::string*>(key)->empty()&&static_cast<const std::string*>(key)->size()<=identityBytes&&eligible(context,binding,true)){current=binding;use=pending.exchange(false,std::memory_order_acq_rel);}else rejected.fetch_add(1);lock.clear(std::memory_order_release);}
 }
 uintptr_t original=__atomic_load_n(&SGAutoDJNativeContextOriginalTarget,__ATOMIC_ACQUIRE);
 if(!use){SGAutoDJNativeContextInvoke(original,owner,context,key,options,sret);return;}
 accepted.fetch_add(1);Clone clone;bool prepared=false;
 try{
  copyContext(clone.storage,context);clone.live=true;copied.fetch_add(1);uint8_t*source=nullptr;
  if(eligible(clone.storage,current,true,&source)){
   eraseKey(source+0x30,&nonceKey);
   reinterpret_cast<std::string*>(clone.storage+0x18)->clear();
   prepared=eligible(clone.storage,current,false);if(prepared)nonceErased.fetch_add(1);
  }
 }catch(...){prepared=false;}
 if(!prepared){failures.fetch_add(1);SGAutoDJNativeContextInvoke(original,owner,context,key,options,sret);return;}

 try{SGAutoDJNativeContextInvoke(original,owner,clone.storage,key,options,sret);returned.fetch_add(1);}catch(...){failures.fetch_add(1);throw;}
}

// Keep the process-lifetime unarmed path free of the large transaction snapshot
// and native clone frame. No opaque result is interpreted on either path.
extern "C" void SGAutoDJNativeContextBridge(void*owner,const void*context,const void*key,const void*options,void*sret){
 entered.fetch_add(1);
 if(!pending.load(std::memory_order_acquire)){SGAutoDJNativeContextInvoke(__atomic_load_n(&SGAutoDJNativeContextOriginalTarget,__ATOMIC_ACQUIRE),owner,context,key,options,sret);return;}
 performNativeContext(owner,context,key,options,sret);
}
