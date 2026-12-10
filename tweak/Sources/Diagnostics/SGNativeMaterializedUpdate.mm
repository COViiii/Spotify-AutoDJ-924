#if SG_DRIVER
#import "SGNativeMaterializedUpdate.h"
#include <atomic>
#include <cstring>
#include <string>
#include <cstdint>
extern "C" {
uintptr_t SGNativeMaterializedUpdateOriginalTarget __attribute__((visibility("hidden"))) = 0;
void SGNativeMaterializedUpdateInvoke(uintptr_t, void *, const void *, const void *, const void *, void *);
}
namespace {
constexpr uintptr_t preferred=0x100000000, updater=0x10317BAD8, ctor=0x102E0DFBC, dtor=0x101571B84;
constexpr size_t contextBytes=0x418, identityBytes=1024;
static_assert(sizeof(std::string)==0x18 && alignof(std::string)==8,"native libc++ ABI");
struct Text { char bytes[identityBytes]={}; size_t size=0; };
struct Binding { const void *middle=nullptr; Text context,uri,uid,key,marker; };
std::atomic_flag lock=ATOMIC_FLAG_INIT;
std::atomic<bool> armed{false},configured{false};
std::atomic<uint64_t> entered{0},matched{0},copied{0},returned{0},exceptions{0},rejected{0},busy{0},urlBefore{0},urlAfter{0};
Binding binding;
uintptr_t base=0,end=0;
using Copy=void(*)(void*,const void*);using Destroy=void(*)(void*);
Copy copyContext=nullptr;Destroy destroyContext=nullptr;
bool shaped(const void *p,size_t n) {uintptr_t v=reinterpret_cast<uintptr_t>(p);return v && !(v%8) && v<=UINTPTR_MAX-n;}
bool eq(const std::string &s,const Text &t){return s.size()==t.size && !std::memcmp(s.data(),t.bytes,t.size);}
bool literal(const std::string &s,const char *p){size_t n=std::strlen(p);return s.size()==n&&!std::memcmp(s.data(),p,n);}
bool text(NSString *s,Text &t){if(![s isKindOfClass:NSString.class])return false;NSData *d=[s dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];if(!d.length||d.length>identityBytes||std::memchr(d.bytes,0,d.length))return false;std::memcpy(t.bytes,d.bytes,d.length);t.size=d.length;return true;}
bool span(uintptr_t b,uintptr_t e,size_t stride,size_t max,size_t &n){if(e<b||b%8||e%8||(e-b)%stride||(e!=b&&!b))return false;n=(e-b)/stride;return n<=max;}
bool spend(size_t n,size_t &remaining){if(n>remaining)return false;remaining-=n;return true;}
bool metadata(const uint8_t *map,const Binding &b,bool source,size_t &budget,size_t &stringBytes){
 uintptr_t begin=0;uint64_t n=0;std::memcpy(&begin,map,8);std::memcpy(&n,map+8,8);
 if(n>4096||n>budget||(n&&!begin)||begin%8||n>(UINTPTR_MAX-begin)/0x30)return false;
 budget-=n;bool marker=false;const std::string *previous=nullptr;
 for(size_t i=0;i<n;++i){auto p=reinterpret_cast<const uint8_t*>(begin+i*0x30);auto &k=*reinterpret_cast<const std::string*>(p);auto &v=*reinterpret_cast<const std::string*>(p+0x18);
  if(k.size()>identityBytes||v.size()>65536||!spend(k.size(),stringBytes)||!spend(v.size(),stringBytes)||(previous&&previous->compare(k)>=0))return false;previous=&k;
  if(literal(k,"automix.auto_transition_recipe"))return false;
  if(literal(k,"vitrine.diagnostic_probe")){if(source){if(!eq(v,b.marker))return false;marker=true;}}
 }
 return !source||marker;
}
bool eligible(const void *raw,const Binding &b){
 if(!shaped(raw,contextBytes))return false;auto c=static_cast<const uint8_t*>(raw);
 if(!eq(*reinterpret_cast<const std::string*>(c),b.context)||c[0x60]!=1)return false;
 uintptr_t pb=0,pe=0;std::memcpy(&pb,c+0x48,8);std::memcpy(&pe,c+0x50,8);size_t pages=0,total=0,exact=0,budget=32768,stringBytes=2*1024*1024;
 auto &url=*reinterpret_cast<const std::string*>(c+0x18);
 if(url.size()>4096||!spend(b.context.size,stringBytes)||!spend(url.size(),stringBytes))return false;
 if(!span(pb,pe,0x68,256,pages)||!pages||!metadata(c+0x30,b,false,budget,stringBytes))return false;
 for(size_t p=0;p<pages;++p){auto page=reinterpret_cast<const uint8_t*>(pb+p*0x68);
  // Page copy1035AA808 proves strings0/18 and metadata50; reject unresolved paging.
  auto &pageURL=*reinterpret_cast<const std::string*>(page);
  if(pageURL.size()>4096||!spend(pageURL.size(),stringBytes)||!reinterpret_cast<const std::string*>(page+0x18)->empty()||page[0x48]!=1||!metadata(page+0x50,b,false,budget,stringBytes))return false;
  uintptr_t tb=0,te=0;std::memcpy(&tb,page+0x30,8);std::memcpy(&te,page+0x38,8);size_t tracks=0;
  if(!span(tb,te,0x48,8192,tracks)||!tracks||tracks>8192-total)return false;total+=tracks;
  for(size_t t=0;t<tracks;++t){auto track=reinterpret_cast<const uint8_t*>(tb+t*0x48);auto &uri=*reinterpret_cast<const std::string*>(track);auto &uid=*reinterpret_cast<const std::string*>(track+0x18);
   if(uri.empty()||uri.size()>identityBytes||uid.empty()||uid.size()>identityBytes||!spend(uri.size(),stringBytes)||!spend(uid.size(),stringBytes))return false;
   bool u=eq(uri,b.uri),d=eq(uid,b.uid);if(u!=d)return false;if(u)++exact;
   if(!metadata(track+0x30,b,u,budget,stringBytes))return false;
  }
 }
 return total&&exact==1;
}
bool ownerMatches(const void *owner){
 if(!shaped(owner,0x58))return false;uintptr_t table=0;std::memcpy(&table,owner,8);
 if(table!=base+0xCA489A0)return false;
 uintptr_t a=0,b=0,c=0;std::memcpy(&a,reinterpret_cast<void*>(table+0x30),8);std::memcpy(&b,reinterpret_cast<void*>(table+0xB8),8);std::memcpy(&c,reinterpret_cast<void*>(table+0x1C8),8);
 if(a!=base+0x104192C || c!=base+0x6CDA434 || (b!=base+updater-preferred&&b!=reinterpret_cast<uintptr_t>(&SGNativeMaterializedUpdateForwarder)))return false;
 uintptr_t target=0,vt=0,invoke=0;auto bytes=static_cast<const uint8_t*>(owner);std::memcpy(&target,bytes+0x50,8);
 // Live44 identifies exactly this inline serial wrapper; no captures inspected.
 if(target!=reinterpret_cast<uintptr_t>(owner)+0x38)return false;
 std::memcpy(&vt,reinterpret_cast<void*>(target),8);if(vt!=base+0xCAB0930)return false;
 std::memcpy(&invoke,reinterpret_cast<void*>(vt+0x30),8);return invoke==base+0x99B0188;
}
struct Clone {alignas(8) uint8_t storage[contextBytes];bool live=false;~Clone(){if(live)destroyContext(storage);}};
}
extern "C" BOOL SGNativeMaterializedUpdateConfigureOnCore(uintptr_t imageBase,uintptr_t textEnd,BOOL validated,NSString **error){
 if(configured.load()){bool same=base==imageBase&&end==textEnd&&validated;if(!same&&error)*error=@"native-image-already-configured";return same;}
 if(!validated||!imageBase||imageBase%0x1000||textEnd<=imageBase||textEnd-imageBase<=0x99B0188+4){if(error)*error=@"native-image-unverified";return NO;}
 const uint32_t copyWords[2]={0xA9BE4FF4,0xA9017BFD},updateWords[2]={0xA9BA6FFC,0xA90167FA};
 if(std::memcmp(reinterpret_cast<void*>(imageBase+ctor-preferred),copyWords,8)||std::memcmp(reinterpret_cast<void*>(imageBase+dtor-preferred),copyWords,8)||std::memcmp(reinterpret_cast<void*>(imageBase+updater-preferred),updateWords,8)){if(error)*error=@"native-prologue-mismatch";return NO;}
 base=imageBase;end=textEnd;copyContext=reinterpret_cast<Copy>(base+ctor-preferred);destroyContext=reinterpret_cast<Destroy>(base+dtor-preferred);configured.store(true,std::memory_order_release);return YES;
}
extern "C" BOOL SGNativeMaterializedUpdateArmOnCore(const void *middle,NSString *context,NSString *uri,NSString *uid,NSString *key,NSString *marker,BOOL validated,NSString **error){
 if(lock.test_and_set()){if(error)*error=@"busy";return NO;}armed.store(false);
 Binding next;bool good=validated&&configured.load()&&SGNativeMaterializedUpdateOriginalTarget==base+updater-preferred&&text(context,next.context)&&text(uri,next.uri)&&text(uid,next.uid)&&text(key,next.key)&&text(marker,next.marker)&&[context hasPrefix:@"spotify:album:"]&&context.length==36&&marker.length==36&&[[NSUUID alloc] initWithUUIDString:marker]!=nil&&[[[[NSUUID alloc] initWithUUIDString:marker] UUIDString] caseInsensitiveCompare:marker]==NSOrderedSame&&ownerMatches(middle);
 if(good){next.middle=middle;binding=next;armed.store(true,std::memory_order_release);}else if(error)*error=@"materialized-binding-invalid";
 lock.clear(std::memory_order_release);return good;
}
extern "C" void SGNativeMaterializedUpdateStop(void){armed.store(false,std::memory_order_release);}
extern "C" NSDictionary *SGNativeMaterializedUpdateStatus(void){return @{@"configured":@(configured.load()),@"armed":@(armed.load()),@"entered":@(entered.load()),@"matched":@(matched.load()),@"copied":@(copied.load()),@"returned":@(returned.load()),@"exceptions":@(exceptions.load()),@"rejected":@(rejected.load()),@"busy":@(busy.load()),@"urlBytesBefore":@(urlBefore.load()),@"urlBytesAfter":@(urlAfter.load())};}
extern "C" void SGNativeMaterializedUpdateBridge(void *owner,const void *context,const void *key,const void *options,void *sret){
 entered.fetch_add(1);bool use=false;Binding current;
 if(armed.load(std::memory_order_acquire)){
  if(lock.test_and_set(std::memory_order_acquire))busy.fetch_add(1);
  else{if(armed.load()&&owner==binding.middle&&ownerMatches(owner)&&shaped(key,0x18)&&eq(*static_cast<const std::string*>(key),binding.key)&&shaped(context,contextBytes)&&!reinterpret_cast<const std::string*>(static_cast<const uint8_t*>(context)+0x18)->empty()&&reinterpret_cast<const std::string*>(static_cast<const uint8_t*>(context)+0x18)->size()<=4096&&eligible(context,binding)){current=binding;use=true;armed.store(false);}else rejected.fetch_add(1);lock.clear(std::memory_order_release);}
 }
 if(!use){SGNativeMaterializedUpdateInvoke(SGNativeMaterializedUpdateOriginalTarget,owner,context,key,options,sret);return;}
 matched.fetch_add(1);urlBefore.store(reinterpret_cast<const std::string*>(static_cast<const uint8_t*>(context)+0x18)->size());Clone clone;
 try{copyContext(clone.storage,context);clone.live=true;copied.fetch_add(1);}catch(...){exceptions.fetch_add(1);SGNativeMaterializedUpdateInvoke(SGNativeMaterializedUpdateOriginalTarget,owner,context,key,options,sret);return;}
 // Clearing this owned native std::string cannot allocate or throw. All other
 // members retain the native copy constructor's complete queue/restrictions.
 reinterpret_cast<std::string*>(clone.storage+0x18)->clear();urlAfter.store(reinterpret_cast<std::string*>(clone.storage+0x18)->size());
 if(!eligible(clone.storage,current)){rejected.fetch_add(1);SGNativeMaterializedUpdateInvoke(SGNativeMaterializedUpdateOriginalTarget,owner,context,key,options,sret);return;}
 try{SGNativeMaterializedUpdateInvoke(SGNativeMaterializedUpdateOriginalTarget,owner,clone.storage,key,options,sret);returned.fetch_add(1);}catch(...){exceptions.fetch_add(1);throw;}
}
#endif
