#if SG_DRIVER
#import "SGNativePlaybackProvenance.h"
#include "../Core/SGAutoDJControllerWitness.hpp"
#include "../Core/SGAutoDJCurrentRefreshReceipt.hpp"
#import "../Core/SGAutoDJCurrentRefreshBackend.h"
#import "../Core/SGAutoDJParentContextCleanupBackend.h"
#import "SGNativeUpdateProbe.h"
#import "SGNativeTransitionProbe.h"
#import "SGNativeMaterializedUpdate.h"
#include "SGNativeCalculationScopeProbe.h"
#include "SGNativeCalculationScopeInstall.h"
#include "SGNativeCalculationScopeArmEvidence.hpp"
#include "Core/SGAutoDJControlEpoch.h"
#import "Core/SGAutoDJCachedContextReader.h"
#include "Core/SGAutoDJCachedContextReader.hpp"
#include "SGNativeRecipeGateOccurrence.h"
#import "SGNativeRecipeGateProbe.h"
#include "Core/SGAutoDJCatalogueRecommendation.h"
#include "Core/SGAutoDJCurrentRecipeRefresh.h"
#include "../Core/SGAutoDJCurrentRecipeRefreshJob.hpp"
#include "../Core/SGAutoDJCurrentRefreshGuard.hpp"
// Implemented by the Shared native adapter; diagnostics only normalize its verified slot.
extern "C" uintptr_t SGAutoDJNativeContextUnwrapUpdater(uintptr_t table, uintptr_t entry);
#if !SG_NUP_INTEGRATION_TESTING
#import "Diagnostics.h"
#import "Headers/SPTPlayer.h"
@interface SPTPlayerState (SGNativeUpdateGuard)
@property (nonatomic, readonly) id sessionID;
@end
@interface SPTPlayerTrack (SGNativeUpdateGuard)
@property (nonatomic, readonly) id UID;
@end
#endif
#import <objc/runtime.h>
#import <os/lock.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <memory>
#include <atomic>
#include <cstring>
#include <string>
#include <map>
#include <set>
#include <mutex>
#include <mach/mach.h>
#include <mach/vm_region.h>
#include <cstddef>
#include <type_traits>
#include <algorithm>
#include <vector>

namespace spotify { namespace connect { class LocalPlaybackView; } }
// Shipped ivar encoding and getter10186DC64 prove this nontrivial C++ return.
// A normal Objective-C++ message supplies the required indirect-result ABI.
@interface SPTLocalPlaybackViewImpl : NSObject
- (std::weak_ptr<spotify::connect::LocalPlaybackView>)localPlaybackView;
@end
@protocol SGProvenanceScheduler
- (BOOL)isOnSameThread;
- (void)postBlock:(void (^)(void))block;
@end
@protocol SGProvenanceScope
- (id<SGProvenanceScheduler>)scheduler;
@end

namespace {
constexpr uintptr_t kPreferredBase = 0x100000000;
constexpr uintptr_t kWeakGetter = 0x10186DC64;
constexpr uintptr_t kSchedulerGetter = 0x104F7A748;
constexpr uintptr_t kPostBlock = 0x105128350;
constexpr uintptr_t kSameThread = 0x103781C20;
constexpr uintptr_t kPrimary = 0x10CA39558;
constexpr uintptr_t kSecondary = 0x10CA39690;
constexpr uintptr_t kDelegate = 0x10CA40C60;
//1097E2214 ->10603224C retains the same shared owner at+8, then installs
// LocalPlaybackIntentContextPlayer10CA6BA38. Its+A0 is the exact base thunk.
constexpr uintptr_t kIntentDelegate = 0x10CA6BA38;
//1097E3558 moves child shared_ptr to+8;1097E1D3C destroys that pair.
constexpr uintptr_t kDelegateBEE8 = 0x10CA6BEE8;
constexpr uintptr_t kDelegateBEE8Update = 0x1097E4948;
constexpr uintptr_t kDelegateUpdate = 0x103D135A4;
constexpr uintptr_t kPlatform = 0x10CA3EDF8;
constexpr uintptr_t kPlatformUpdate = 0x1040C3814;
constexpr uintptr_t kEngine = 0x10CA51778;
constexpr uintptr_t kEngineUpdate = 0x1059B6A48;
constexpr uintptr_t kSession = 0x10CA518E0;
constexpr uintptr_t kSessionID = 0x104034A34;
constexpr uintptr_t kSessionUpdate = 0x101E4A698;
constexpr uint32_t kSessionUpdateCode[2] = {0xA9BC6FFC, 0xA90157F6};
std::mutex updateControlLock;
uint64_t updateControlEpoch = 0;
std::atomic<bool> updateObserverInstalled{false};
std::atomic<bool> publisherObserverInstalled{false};
std::atomic<bool> contextUpdateObserverInstalled{false};
std::atomic<bool> authorityUpdateObserverInstalled{false};
std::atomic<bool> nodeRulesUpdateObserverInstalled{false};
std::atomic<bool> materializedUpdateInstalled{false};
constexpr uintptr_t kSessionContextUpdate = 0x1022AC70C;
constexpr uint32_t kSessionContextUpdateCode[2] = {0xD10303FF, 0xA9085FF8};
constexpr uintptr_t kCatalogLookup = 0x106A1BDEC;
constexpr uintptr_t kPublisherPipeline = 0x10CA899F8;
constexpr uintptr_t kNodeRules = 0x10CA45790;
constexpr uintptr_t kNodeRulesReconcile = 0x107212068;
constexpr uintptr_t kNodeRulesUpdate = 0x102C98FC8;
constexpr uint32_t kNodeRulesUpdateCode[2] = {0xD10183FF, 0xA9025FF8};
constexpr uintptr_t kAuthorityProvider = 0x10CA49658;
constexpr uint32_t kAuthorityUpdateCode[2] = {0xAA1E03E4, 0x94EB1E63};
constexpr uintptr_t kAuthorityGetter = 0x10104192C;
constexpr uintptr_t kAuthorityUpdater = 0x105F9B8A8;
constexpr uintptr_t kAuthorityDelegateGetter = 0x100A69128;
constexpr uintptr_t kAuthorityVariantProvider = 0x10CA50888;
constexpr uintptr_t kAuthorityVariantDelegateGetter = 0x105760204;
constexpr uintptr_t kAuthoritySecondVariantProvider = 0x10CA4C568;
constexpr uintptr_t kAuthoritySecondVariantDelegateGetter = 0x101ED4C94;
constexpr uintptr_t kAuthorityThirdVariantProvider = 0x10CA4D650;
constexpr uintptr_t kAuthorityThirdVariantDelegateGetter = 0x108211370;
constexpr uintptr_t kTransformingAuthorityProvider = 0x10CA4BFF0;
constexpr uintptr_t kTransformingAuthorityUpdater = 0x1076A0F8C;
constexpr uintptr_t kTransformingAuthorityDelegateGetter = 0x10022B8D4;
struct AuthorityGetterShape { uintptr_t table, delegateGetter, updater; };
// Exact clean-9.1.90 catalogue, independently verified against all three vtable
// slots, each40-byte getter and its strong-retain helper. This describes GETTER
// ownership only; distinct update implementations remain semantically distinct.
constexpr AuthorityGetterShape kAuthorityGetterShapes[] = {
    {0x10CA47008, 0x107893014, kAuthorityUpdater},
    {0x10CA47298, 0x107893014, kAuthorityUpdater},
    {0x10CA47580, 0x105127810, kAuthorityUpdater},
    {0x10CA477C8, 0x105127810, kAuthorityUpdater},
    {0x10CA47A50, 0x10515BA84, kAuthorityUpdater},
    {0x10CA47C98, 0x10515BA84, kAuthorityUpdater},
    {0x10CA47F20, 0x1026767DC, kAuthorityUpdater},
    {0x10CA48168, 0x1026767DC, kAuthorityUpdater},
    {0x10CA48428, 0x101AE3CCC, kAuthorityUpdater},
    {0x10CA486A8, 0x101AE3CCC, kAuthorityUpdater},
    {0x10CA489A0, 0x106CDA434, 0x10317BAD8},
    {0x10CA48BE0, 0x106CDA434, kAuthorityUpdater},
    {0x10CA49188, 0x102BF0D58, kAuthorityUpdater},
    {kAuthorityProvider, kAuthorityDelegateGetter, kAuthorityUpdater},
    {0x10CA498D8, kAuthorityDelegateGetter, kAuthorityUpdater},
    {0x10CA49B28, 0x106DC0A74, kAuthorityUpdater},
    {0x10CA49D80, 0x106DC0A74, kAuthorityUpdater},
    {0x10CA4A520, 0x101486368, kAuthorityUpdater},
    {0x10CA4A760, 0x101486368, kAuthorityUpdater},
    {0x10CA4A9E8, 0x10801B4E0, kAuthorityUpdater},
    {0x10CA4AC28, 0x10801B4E0, kAuthorityUpdater},
    {0x10CA4AEB0, 0x1038B8788, kAuthorityUpdater},
    {0x10CA4B128, 0x1038B8788, kAuthorityUpdater},
    {0x10CA4B3B0, 0x10674ED8C, kAuthorityUpdater},
    {0x10CA4B630, 0x10674ED8C, kAuthorityUpdater},
    {0x10CA4BA08, 0x1005DE4CC, kAuthorityUpdater},
    {0x10CA4BC88, 0x1005DE4CC, kAuthorityUpdater},
    {kTransformingAuthorityProvider, kTransformingAuthorityDelegateGetter, kTransformingAuthorityUpdater},
    {0x10CA4C270, kTransformingAuthorityDelegateGetter, kAuthorityUpdater},
    {kAuthoritySecondVariantProvider, kAuthoritySecondVariantDelegateGetter, kAuthorityUpdater},
    {0x10CA4C7B0, kAuthoritySecondVariantDelegateGetter, kAuthorityUpdater},
    {0x10CA4CC60, 0x103CE6910, kAuthorityUpdater},
    {0x10CA4CEA0, 0x103CE6910, kAuthorityUpdater},
    {0x10CA4D128, 0x10499CD9C, kAuthorityUpdater},
    {0x10CA4D390, 0x10499CD9C, kAuthorityUpdater},
    {kAuthorityThirdVariantProvider, kAuthorityThirdVariantDelegateGetter, kAuthorityUpdater},
    {0x10CA4D890, kAuthorityThirdVariantDelegateGetter, kAuthorityUpdater},
    {0x10CA4DB18, 0x103BAC0E4, kAuthorityUpdater},
    {0x10CA4DD58, 0x103BAC0E4, kAuthorityUpdater},
    {0x10CA4E018, 0x100ADC7B8, kAuthorityUpdater},
    {0x10CA4E268, 0x100ADC7B8, kAuthorityUpdater},
    {0x10CA4E588, 0x103A5DD90, kAuthorityUpdater},
    {0x10CA4E7D0, 0x103A5DD90, kAuthorityUpdater},
    {0x10CA4ECD0, 0x102BC93AC, kAuthorityUpdater},
    {0x10CA4EFD0, 0x1077650F0, kAuthorityUpdater},
    {0x10CA4F210, 0x1077650F0, kAuthorityUpdater},
    {0x10CA4F498, 0x1042E22A0, kAuthorityUpdater},
    {0x10CA4F6F0, 0x1042E22A0, kAuthorityUpdater},
    {0x10CA4FA58, 0x100EB0554, kAuthorityUpdater},
    {0x10CA4FCB0, 0x100EB0554, kAuthorityUpdater},
    {0x10CA4FF28, 0x1021DD908, kAuthorityUpdater},
    {0x10CA50168, 0x1021DD908, kAuthorityUpdater},
    {kAuthorityVariantProvider, kAuthorityVariantDelegateGetter, kAuthorityUpdater},
    {0x10CA50AD0, kAuthorityVariantDelegateGetter, kAuthorityUpdater},
};
constexpr uintptr_t kPublisherUpdate = 0x101158048;
constexpr uint32_t kPublisherUpdateCode[2] = {0xAA1E03E4, 0x95ACD253};
constexpr uintptr_t kMetadataGetter = 0x10715ECE4;
constexpr uint8_t kMetadataGetterPrologue[16] = {
    0xFF,0xC3,0x00,0xD1,0xF4,0x4F,0x01,0xA9,0xFD,0x7B,0x02,0xA9,0xFD,0x83,0x00,0x91};
// ContextTrack stride/fields are proved by1076DADB4,106507484 and105BFDB48.
// Keep a complete owned key object even though the readonly predicate uses only
// URI and UID. No native object is constructed, assigned, or destroyed here.
// The metadata member below is unused owned lookup-key storage only. Native+30
// is an opaque flat container, never dereferenced as std::map.
struct NativeContextTrack {
    std::string uri;
    std::string uid;
    std::map<std::string, std::string> metadata;
};
static_assert(sizeof(std::string) == 0x18 && sizeof(std::map<std::string, std::string>) == 0x18, "native libc++ field sizes");
static_assert(std::is_standard_layout<NativeContextTrack>::value, "native context track standard layout");
static_assert(offsetof(NativeContextTrack, uri) == 0 && offsetof(NativeContextTrack, uid) == 0x18, "native context track identity offsets");
static_assert(offsetof(NativeContextTrack, metadata) == 0x30 && sizeof(NativeContextTrack) == 0x48, "native context track map offset and stride");
using SessionIDGetter = std::string (*)(const void *);
using CatalogLookup = const NativeContextTrack *(*)(const void *, const NativeContextTrack *);
//10715ECE4 is a nullable borrowed string-pointer lookup, with no indirect x8 result.
using MetadataGetter = const std::string *(*)(const void *, const std::string *);

#include "CurrentRecipeRefreshTypes.inc"
struct ProbeInput {
    std::shared_ptr<CurrentRefreshJob> currentRefreshJob;
    bool startCalculationScope = false;
    bool inspectFirstForward = false;
    bool observeUnboundControllerCache = false;
    bool refreshPublisher = false;
    bool projectCurrentMode = false;
    bool projectCurrentRecipe = false;
    bool reapplyCurrentContext = false;
    bool parseHeldAudioMetadata = false;
    bool projectPendingProviderTiming = false;
    bool applyOutgoingTrackInfo = false;
    std::string expectedAutoplayPlaybackID;
    double outgoingPositionSeconds = -1;
    uint64_t outgoingSourceDurationMs = 0;
    double publisherRefreshDeadline = 0;
    std::string experimentalGateRecipe;
    uint64_t calculationScopeEpoch = 0;
    bool hasObservationURI = false, hasObservationUID = false;
    NativeContextTrack observationTrack;
    bool hasIncomingObservationURI = false, hasIncomingObservationUID = false;
    NativeContextTrack incomingObservationTrack, forwardObservationTrack, promotedForwardTrack;
    // Captured once when a calculation-scope command is admitted. Never rebind
    // observer evidence to a later playback-control epoch.
    uint64_t calculationControlRevision = 0;
    bool hasExpectedControlRevision = false;
    uint64_t expectedControlRevision = 0;
    bool contextFlags = false, controllerFlags = false, controllerCurrentMatches = false, hasExpectedContext = false;
    std::string expectedContextURI;
    bool hasSession = false;
    bool hasTrack = false;
    bool startUpdateObserver = false;
    bool materialized = false;
    std::string contextURI, markerValue;
    uint64_t controlEpoch = 0;
    std::string expectedSession;
    NativeContextTrack track;
};

std::atomic<uint64_t> calculationScopeEpoch{0};
std::atomic<uint64_t> calculationScopeRecordedEpoch{0};
std::atomic<uint64_t> gateOccurrenceRecordedEpoch{0};
// 0=none, 1=exact held-context catalogue row, 2=exact held first-forward deque row.
std::atomic<uint8_t> gateOccurrenceIdentitySource{0};
std::atomic<uintptr_t> calculationScopeImageBase{0};

bool calculationScopeRead(uintptr_t address, void *output, size_t bytes) noexcept {
    if (!address || !output || !bytes || bytes > 36 || address > UINTPTR_MAX - bytes) return false;
    vm_size_t copied = 0;
    if (vm_read_overwrite(mach_task_self(), address, bytes, reinterpret_cast<vm_address_t>(output), &copied) != KERN_SUCCESS || copied != bytes) return false;
    const uintptr_t base = calculationScopeImageBase.load(std::memory_order_acquire);
    if (base && base <= UINTPTR_MAX - 0xCA418E0 && bytes == sizeof(uintptr_t)) {
        const uintptr_t table = base + 0xCA41820;
        if (address == table + 0x38 || address == table + 0xC0) {
            uintptr_t value = 0; std::memcpy(&value, output, sizeof(value));
            value = SGNativeCalculationScopeUnwrapCalculator(table, value);
            std::memcpy(output, &value, sizeof(value));
        }
    }
    return true;
}

NSNumber *heldFadeMilliseconds(MetadataGetter get, uintptr_t row, const char *field) {
    const std::string key=field;
    const auto *value=get(reinterpret_cast<const void *>(row+0x30),&key);
    if(!value)return nil;
    sg_default_speed::detail::Reader read{calculationScopeRead};
    sg_default_speed::detail::String string;
    if(!sg_default_speed::detail::string(read,reinterpret_cast<uintptr_t>(value),10,string) || !string.length)return nil;
    char bytes[10];
    if(string.longForm){
        if(!read.copy(string.data,bytes,string.length))return nil;
    }else std::memcpy(bytes,string.object,string.length);
    uint64_t milliseconds=0;
    for(size_t i=0;i<string.length;++i){
        if(bytes[i]<'0'||bytes[i]>'9')return nil;
        milliseconds=milliseconds*10+static_cast<unsigned>(bytes[i]-'0');
    }
    return @(milliseconds);
}

template<typename NativeImage>
NSDictionary *parseHeldAudioMetadata(const NativeImage &image, uintptr_t row) {
    constexpr uintptr_t parseVA = 0x10354FB34, destroyVA = 0x1040235D4;
    const auto parse = image.address(parseVA);
    const auto destroy = image.address(destroyVA);
    const uint32_t parseWords[] = {0xD10143FF,0xA90257F6};
    const uint32_t destroyWords[] = {0xA9BE4FF4,0xA9017BFD};
    if (!image.verified || !image.contains(parse,sizeof(parseWords),true) ||
        !image.contains(destroy,sizeof(destroyWords),true) ||
        std::memcmp(reinterpret_cast<const void *>(parse),parseWords,sizeof(parseWords)) ||
        std::memcmp(reinterpret_cast<const void *>(destroy),destroyWords,sizeof(destroyWords)))
        return @{@"parsed":@NO,@"reason":@"audio-metadata-parser-unverified"};

    // The native parser takes two flat metadata maps. Its first argument
    // after the result is the borrowed ordered key/value span; the second
    // is copied before any merges. Provide an empty second span here.
    struct FlatMap { uintptr_t begin; size_t count; uintptr_t capacity; };
    static_assert(sizeof(FlatMap)==0x18,"native flat metadata ABI");
    constexpr size_t entryStride = 0x30;
    FlatMap native{}, empty{};
    if (row > UINTPTR_MAX-0x30 || !calculationScopeRead(row+0x30,&native,sizeof(native)) ||
        !native.count || native.count > 1024 || !native.begin || native.begin % alignof(uintptr_t) ||
        native.count > (UINTPTR_MAX-native.begin)/entryStride)
        return @{@"parsed":@NO,@"reason":@"held-audio-map-unavailable"};
    using Parser = void *(*)(void *,const FlatMap *,const FlatMap *);
    using Destructor = void (*)(void *);
    struct AudioMetadata {
        alignas(16) uint8_t bytes[0x738]{};
        Destructor dispose;
        bool live = false;
        ~AudioMetadata() noexcept { if (live) dispose(bytes); }
    } value{{},reinterpret_cast<Destructor>(destroy),false};
    try {
        void *result = reinterpret_cast<Parser>(parse)(value.bytes,&native,&empty);
        value.live = true;
        if (result != value.bytes) return @{@"parsed":@NO,@"reason":@"unexpected-native-parser-result"};
        const struct { __unsafe_unretained NSString *key; size_t numberOffset, flagOffset; } fields[] = {
            {@"incomingEntryMs",0xC,0x10}, {@"outgoingCueMs",0x1C,0x20},
            {@"incomingDurationMs",0x24,0x28}, {@"outgoingDurationMs",0x2C,0x30},
        };
        NSMutableDictionary *out = [@{@"parsed":@YES} mutableCopy];
        for (const auto &field : fields) {
            uint8_t flag = value.bytes[field.flagOffset];
            if (flag > 1) return @{@"parsed":@NO,@"reason":@"native-fade-presence-invalid"};
            if (!flag) continue;
            int32_t milliseconds = 0;
            std::memcpy(&milliseconds,value.bytes+field.numberOffset,sizeof(milliseconds));
            if (milliseconds < 0 || milliseconds > 86400000)
                return @{@"parsed":@NO,@"reason":@"native-fade-timing-invalid"};
            out[field.key] = @(milliseconds);
        }
        return [out copy];
    } catch (...) {
        return @{@"parsed":@NO,@"reason":@"native-audio-parser-exception"};
    }
}

// The native builder consumes a borrowed 0x60-byte track view and a provider
// string, then constructs its own 0x470-byte Source. The two flat metadata
// vectors are copied by the builder. Only the first vector is projected here.
struct PublisherSourceProjection {
    using Destroy = void(*)(void *);
    alignas(16) uint8_t source[0x470]{};
    Destroy destroy=nullptr;
    bool live=false;
    ~PublisherSourceProjection() noexcept { if(live)destroy(source); }
};

template<typename NativeImage>
NSString *buildPublisherSourceProjection(const NativeImage &image,uintptr_t source,MetadataGetter getter,
                                          bool enableTrackMode,const std::string &recipe,PublisherSourceProjection &out) {
    constexpr uint32_t builderWords[]={0xA9BD57F6,0xA9014FF4,0xA9027BFD};
    constexpr uint32_t destroyWords[]={0xA9BE4FF4,0xA9017BFD,0x910043FD};
    const uintptr_t builder=image.address(0x107D8471C),destroy=image.address(0x1046954FC);
    if(!getter||!image.contains(builder,sizeof(builderWords),true)||!image.contains(destroy,sizeof(destroyWords),true)||
       std::memcmp(reinterpret_cast<const void *>(builder),builderWords,sizeof(builderWords))||
       std::memcmp(reinterpret_cast<const void *>(destroy),destroyWords,sizeof(destroyWords)))
        return @"publisher-current-mode-native-builder-unverified";
    auto *original=reinterpret_cast<const uint8_t *>(source);
    gate_occurrence_draft::Reader reader{calculationScopeRead};
    bool providerKnown=false;
    uint64_t optional[2]={};
    if(!reader.string(source+0x90,"autoplay",8,providerKnown)||!providerKnown)
        return @"publisher-current-mode-source-provider-unverified";
    if(!calculationScopeRead(source+0x70,&optional[0],8)||optional[0]||
       !calculationScopeRead(source+0x88,&optional[1],8)||optional[1])
        return @"publisher-current-mode-source-has-restrictions";
    const std::string modeKey="automix.mode",fadeInKey="automix.fade_in_mode",fadeOutKey="automix.fade_out_mode";
    const std::string recipeKey="automix.auto_transition_recipe",transactionKey="vitrine.autodj.transaction";
    const auto *originalMode=getter(original+0x30,&modeKey);
    if(originalMode&&*originalMode!="auto")return @"publisher-current-mode-source-explicit-mode";
    for(const auto *key:{&fadeInKey,&fadeOutKey,&recipeKey,&transactionKey})
        if(getter(original+0x30,key))
            return [NSString stringWithFormat:@"publisher-current-mode-source-already-has-%s",key->c_str()];
    struct FlatHeader { uintptr_t start; uint64_t count; uint64_t capacity; };
    static_assert(sizeof(FlatHeader)==0x18,"native flat map header");
    FlatHeader header{};
    if(!calculationScopeRead(source+0x30,&header,sizeof(header))||header.count>256||
       (header.count&&(!header.start||header.start%8||header.start>UINTPTR_MAX-header.count*48)))
        return @"publisher-current-mode-source-map-header-unverified";
    using Row=std::pair<std::string,std::string>;
    static_assert(sizeof(Row)==48,"native flat map row");
    std::vector<Row> metadata;
    metadata.reserve(header.count+2);
    size_t metadataBytes=0;
    for(uint64_t i=0;i<header.count;++i){
        const uintptr_t row=header.start+i*48;
        sg_default_speed::detail::Reader bytes{calculationScopeRead};
        sg_default_speed::detail::String key,value;
        if(!sg_default_speed::detail::string(bytes,row,1024,key)||!key.length||
           !sg_default_speed::detail::string(bytes,row+24,65536,value))
            return @"publisher-current-mode-source-map-entry-unreadable";
        if(key.length+value.length>2*1024*1024-metadataBytes)
            return @"publisher-current-mode-source-map-too-large";
        metadataBytes+=key.length+value.length;
        const auto *native=reinterpret_cast<const Row *>(row);
        if((!metadata.empty()&&metadata.back().first>=native->first)||
           getter(original+0x30,&native->first)!=&native->second)
            return @"publisher-current-mode-source-map-lookup-mismatch";
        metadata.emplace_back(native->first,native->second);
    }
    const auto insertion=std::lower_bound(metadata.begin(),metadata.end(),modeKey,
        [](const Row &row,const std::string &key){return row.first<key;});
    const bool hasMode=insertion!=metadata.end()&&insertion->first==modeKey;
    if(enableTrackMode&&!hasMode)metadata.insert(insertion,{modeKey,"auto"});
    if(!enableTrackMode&&hasMode)metadata.erase(insertion);
    if(!recipe.empty()){
        const auto recipeInsertion=std::lower_bound(metadata.begin(),metadata.end(),recipeKey,
            [](const Row &row,const std::string &key){return row.first<key;});
        metadata.insert(recipeInsertion,{recipeKey,recipe});
    }
    alignas(8) uint8_t track[0x60]{};
    for(size_t offset=0;offset<sizeof(track);offset+=24)
        if(!calculationScopeRead(source+offset,track+offset,24))
            return @"publisher-current-mode-track-header-unreadable";
    const FlatHeader projected{reinterpret_cast<uintptr_t>(metadata.data()),metadata.size(),metadata.size()};
    std::memcpy(track+0x30,&projected,sizeof(projected));
    out.destroy=reinterpret_cast<PublisherSourceProjection::Destroy>(destroy);
    using Build=void(*)(void *,const void *,const void *);
    reinterpret_cast<Build>(builder)(out.source,track,original+0x90);
    out.live=true;
    const auto *mode=getter(out.source+0x30,&modeKey);
    const auto *recipeReadback=getter(out.source+0x30,&recipeKey);
    const bool matches=enableTrackMode?(mode&&*mode=="auto"):!mode;
    const bool recipeMatches=recipe.empty()?!recipeReadback:(recipeReadback&&*recipeReadback==recipe);
    return matches&&recipeMatches ? nil : @"publisher-current-mode-clone-readback-mismatch";
}

bool publisherCachedRecipeMatches(uintptr_t controller,const std::string &expected) noexcept {
    if(!controller||controller>UINTPTR_MAX-0x678)return false;
    bool known=false;
    gate_occurrence_draft::Reader reader{calculationScopeRead};
    return reader.string(controller+0x678,expected.data(),expected.size(),known,4096);
}

void stopCalculationRecorders(void) {
    SGNativeCalculationScopeStop();
    SGNativeRecipeGateOccurrenceStop();
}

bool canonicalTrackURI(const std::string &uri) {
    if(uri.size()!=36 || uri.compare(0,14,"spotify:track:"))return false;
    for(size_t i=14;i<36;++i){const unsigned char c=uri[i];
        if(!((c>='0'&&c<='9')||(c>='A'&&c<='Z')||(c>='a'&&c<='z')))return false;}
    return true;
}

NSDictionary *gateOccurrenceStatus(void) {
    gate_occurrence_draft::Event records[64];uint64_t dropped=0;bool available=false;
    const uint64_t epoch=gateOccurrenceRecordedEpoch.load(std::memory_order_acquire);
    size_t count=SGNativeRecipeGateOccurrenceCopy(records,64,dropped,&available);
    if(!epoch || epoch!=gateOccurrenceRecordedEpoch.load(std::memory_order_acquire)){available=false;count=0;}
    NSMutableArray *events=[NSMutableArray arrayWithCapacity:count];
    BOOL substituted=NO;
    for(size_t i=0;i<count;++i){const auto &e=records[i];
        substituted|=e.recipeArgumentReplaced;
        [events addObject:@{@"recipeArgumentReplaced":@(e.recipeArgumentReplaced),@"callerImageOffset":@(e.callerImageOffset),@"parentCallerImageOffset":@(e.parentCallerImageOffset),@"loadedCurrentCall":@(e.loadedCurrentCall),@"closureVerified":@(e.closureVerified),@"controllerMatches":@(e.controllerMatches),
          @"nativeInputsKnown":@(e.nativeInputsKnown),@"nativeOutgoingDurationReady":@(e.nativeOutgoingDurationReady),
          @"nativeIncomingDurationReady":@(e.nativeIncomingDurationReady),@"nativePairMixabilityReady":@(e.nativePairMixabilityReady),
          @"nativeRecipeComparisonKnown":@(e.nativeRecipeComparisonKnown),@"nativeRecipeMatchesExpected":@(e.nativeRecipeMatchesExpected),
          @"nativeResultKnown":@(e.nativeResultKnown),@"nativeResultPresent":@(e.nativeResultPresent),
          @"nativeResultVariant":e.nativeResultPresent?@(e.nativeResultVariant):NSNull.null,
          @"nativeOutgoingCueMs":e.nativeOutgoingTimingKnown?@(e.nativeOutgoingCueMs):NSNull.null,
          @"nativeOutgoingDurationMs":e.nativeOutgoingTimingKnown?@(e.nativeOutgoingDurationMs):NSNull.null,
          @"nativeIncomingEntryMs":e.nativeIncomingTimingKnown?@(e.nativeIncomingEntryMs):NSNull.null,
          @"nativeIncomingDurationMs":e.nativeIncomingTimingKnown?@(e.nativeIncomingDurationMs):NSNull.null,
            @"forwardPairCall":@(e.forwardPairCall),@"forwardPairRowsMatch":@(e.forwardPairRowsMatch),
            @"forwardPairOverrideReady":@(e.forwardPairOverrideReady),@"forwardPairCurrentMatches":@(e.forwardPairCurrentMatches),@"forwardSecondIndex":@(e.forwardSecondIndex),@"forwardPairEmptyCandidate":@(e.forwardPairEmptyCandidate),
            @"controlKnown":@(e.controlKnown),@"controlMatches":@(e.controlMatches),@"sessionIDKnown":@(e.sessionIDKnown),@"sessionIDMatches":@(e.sessionIDMatches),
            @"contextURIKnown":@(e.contextURIKnown),@"contextURIMatches":@(e.contextURIMatches),
            @"viewStateMatches":@(e.viewStateMatches),@"viewContextMatches":@(e.viewContextMatches),
            @"currentPresenceKnown":@(e.currentPresenceKnown),@"currentPresent":@(e.currentPresent),
            @"currentURIKnown":@(e.currentURIKnown),@"currentURIMatches":@(e.currentURIMatches),@"currentUIDKnown":@(e.currentUIDKnown),@"currentUIDMatches":@(e.currentUIDMatches),
            @"cachedURIKnown":@(e.cachedURIKnown),@"cachedURIMatches":@(e.cachedURIMatches),@"gateURIAMatches":@(e.gateURIAMatches),@"gateURIBMatches":@(e.gateURIBMatches),
            @"nextViewMatches":@(e.nextViewMatches),@"forwardDirection":@(e.forwardDirection),@"indexInBounds":@(e.indexInBounds),@"selectedRecordReadable":@(e.selectedRecordReadable),
            @"selectedURIKnown":@(e.selectedURIKnown),@"selectedURIMatches":@(e.selectedURIMatches),@"selectedUIDKnown":@(e.selectedUIDKnown),@"selectedUIDMatches":@(e.selectedUIDMatches),
            @"observedPairMatchesExpected":@(e.observedPairMatchesExpected),@"selectedIndex":@(e.selectedIndex),@"dequeCount":@(e.dequeCount),@"identityReads":@(e.reads),
            @"speedKnown":@(e.speedKnown),@"defaultSpeedCompatible":@(e.defaultCompatible),@"speedReadBytes":@(e.speedReadBytes),@"speedProbes":@(e.speedProbes),
            @"recipesKnown":@(e.recipesKnown),@"bothCachedRecipesEmpty":@(e.bothCachedEmpty),@"cachedUIDAuthority":@(e.cachedUIDAuthority),@"overrideAuthorized":@(e.overrideAuthorized)}];
    }
    const uint8_t identitySource=gateOccurrenceIdentitySource.load(std::memory_order_acquire);
    NSString *source=identitySource==1?@"held-context-catalogue":identitySource==2?@"held-first-forward-deque":@"none";
    return @{@"observationOnly":@(!substituted),@"nativeArgumentsChanged":@(substituted),@"overrideAuthorized":@(substituted),@"rendererVerified":@NO,
        @"incomingIdentitySource":source,
        @"armed":@(SGNativeRecipeGateOccurrenceIsArmed()),@"snapshotAvailable":@(available),
        @"eventGeneration":available?@(epoch):(id)NSNull.null,@"count":@(count),@"capacity":@64,@"dropped":@(dropped),@"events":events};
}

NSDictionary *calculationScopeStatus(void) {
    sg_calculation_scope::Event records[64]; uint64_t dropped=0; bool available=false;
    const uint64_t eventEpoch=calculationScopeRecordedEpoch.load(std::memory_order_acquire);
    size_t count=SGNativeCalculationScopeCopy(records,64,dropped,&available);
    if(!eventEpoch || eventEpoch!=calculationScopeRecordedEpoch.load(std::memory_order_acquire)){
        available=false;count=0;
    }
    NSMutableArray *events=[NSMutableArray arrayWithCapacity:count];
    for(size_t i=0;i<count;++i){const auto &e=records[i];
        [events addObject:@{@"sequence":@(e.sequence),@"advanceSequence":@(e.advanceSequence),
            @"outerCallback":@(e.outerCallback),@"sameArmThread":@(e.sameArmThread),
            @"callerImageOffset":@(e.callerImageOffset),
            @"automixSettingKnown":@(e.automixSettingKnown),@"automixSetting":@(e.automixSetting),
            @"controllerMatches":@(e.controllerMatches),@"controllerIdentityVerified":@(e.controllerIdentityVerified),
            @"stateReadable":@(e.stateReadable),@"stateMatches":@(e.stateMatches),
            @"contextReadable":@(e.contextReadable),@"contextMatches":@(e.contextMatches),
            @"sourceURIKnown":@(e.sourceURIKnown),@"sourceURIMatches":@(e.sourceURIMatches),
            @"sourceUIDKnown":@(e.sourceUIDKnown),@"sourceUIDMatches":@(e.sourceUIDMatches),
            @"latestAdvanceMatchesExpected":@(e.latestAdvanceMatchesExpected),
            @"currentPresenceReadable":@(e.currentPresenceReadable),@"currentPresenceCanonical":@(e.currentPresenceCanonical),@"currentPresent":@(e.currentPresent),
            @"currentURIKnown":@(e.currentURIKnown),@"currentURIMatches":@(e.currentURIMatches),
            @"currentUIDKnown":@(e.currentUIDKnown),@"currentUIDMatches":@(e.currentUIDMatches),
            @"currentRecordMatchesExpected":@(e.currentRecordMatchesExpected),
            @"controllerURIKnown":@(e.controllerURIKnown),@"controllerURIMatches":@(e.controllerURIMatches),
            @"selectedUIDBound":@(e.selectedUIDBound),@"currentUIDBound":@(e.currentUIDBound)}];
    }
    return @{@"readOnly":@YES,@"observationOnly":@YES,@"nativeResultInterpreted":@NO,
        @"selectedUIDBound":@NO,@"currentUIDBound":@NO,@"calculatorInvokedProved":@NO,
        @"armed":@(SGNativeCalculationScopeIsArmed()),@"snapshotAvailable":@(available),
        @"installedSlots":@(SGNativeCalculationScopeInstallerOwnedSlots()),
        @"installed":@(SGNativeCalculationScopeInstallerOwnsSlot()),
        @"installerReason":@(SGNativeCalculationScopeInstallerReason()),
        @"commandGeneration":@(calculationScopeEpoch.load(std::memory_order_acquire)),
        @"eventGeneration":available?@(eventEpoch):(id)NSNull.null,
        @"capacity":@64,@"count":@(count),@"dropped":@(dropped),@"events":events,
        @"gateOccurrence":gateOccurrenceStatus()};
}

void cancelCalculationScope(uint64_t expected) {
    if(expected==UINT64_MAX)return;
    if(calculationScopeEpoch.compare_exchange_strong(expected,expected+1,std::memory_order_acq_rel))
        stopCalculationRecorders();
}

bool boundedString(NSDictionary *params, NSString *key, bool *present, std::string *output, bool allowEmpty = false) {
    id value = params[key];
    *present = value != nil;
    if (!value) return true;
    if (![value isKindOfClass:NSString.class] || [value length] > 1024) return false;
    NSData *bytes = [value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
    if (!bytes || (!allowEmpty && bytes.length == 0) || bytes.length > 1024 ||
        (bytes.length && std::memchr(bytes.bytes, 0, bytes.length))) return false;
    if (bytes.length) output->assign(static_cast<const char *>(bytes.bytes), bytes.length);
    else output->clear();
    return true;
}
bool boundedRevisionString(NSDictionary *params,NSString *key,bool *present,uint64_t *output){
    id value=params[key];*present=value!=nil;if(!value)return true;
    if(![value isKindOfClass:NSString.class]||![value length]||[value length]>20)return false;
    NSData *bytes=[value dataUsingEncoding:NSASCIIStringEncoding allowLossyConversion:NO];
    if(!bytes||!bytes.length||bytes.length>20)return false;
    uint64_t parsed=0;const auto *digits=static_cast<const unsigned char *>(bytes.bytes);
    for(NSUInteger i=0;i<bytes.length;++i){if(digits[i]<'0'||digits[i]>'9')return false;
        const uint64_t digit=digits[i]-'0';if(parsed>(UINT64_MAX-digit)/10)return false;parsed=parsed*10+digit;}
    if(!parsed)return false;*output=parsed;return true;
}
bool parseInput(NSDictionary *params, ProbeInput *input) {
    bool hasUID = false;
    if(params && ![params isKindOfClass:NSDictionary.class])return false;
    id flags=params[@"contextFlags"];
    if(flags && (![flags isKindOfClass:NSString.class] || ![flags isEqual:@"1"]))return false;
    input->contextFlags=flags!=nil;
    id controllerFlags=params[@"controllerFlags"];
    if(controllerFlags && (![controllerFlags isKindOfClass:NSString.class] || ![controllerFlags isEqual:@"1"]))return false;
    input->controllerFlags=controllerFlags!=nil;
    if(input->controllerFlags && !input->contextFlags)return false;
    return (!params || [params isKindOfClass:NSDictionary.class]) &&
        boundedString(params, @"expectedSessionID", &input->hasSession, &input->expectedSession) &&
        boundedString(params, @"expectedContextURI", &input->hasExpectedContext, &input->expectedContextURI) &&
        (!input->contextFlags || (input->hasSession && input->hasExpectedContext)) &&
        (!input->hasExpectedContext || input->contextFlags) &&
        boundedString(params, @"trackURI", &input->hasTrack, &input->track.uri) &&
        boundedString(params, @"trackUID", &hasUID, &input->track.uid, true) &&
        boundedString(params, @"observationURI", &input->hasObservationURI, &input->observationTrack.uri) &&
        boundedString(params, @"observationUID", &input->hasObservationUID, &input->observationTrack.uid) &&
        (input->hasObservationURI == input->hasObservationUID) &&
        boundedString(params, @"incomingObservationURI", &input->hasIncomingObservationURI, &input->incomingObservationTrack.uri) &&
        boundedString(params, @"incomingObservationUID", &input->hasIncomingObservationUID, &input->incomingObservationTrack.uid) &&
        boundedRevisionString(params,@"expectedControlRevision",&input->hasExpectedControlRevision,&input->expectedControlRevision) &&
        (input->hasIncomingObservationURI == input->hasIncomingObservationUID) &&
        (!hasUID || input->hasTrack) && (!input->hasTrack || input->hasSession) &&
        (!input->contextFlags || (input->hasTrack && !input->track.uid.empty()));
}

// Diagnostic witness only. Caller has already verified the native image/session,
// exact metadata getter prologue, Core scheduler and shared owner lifetime. Context
// URI+0 and flatmetadata+30 are established by102E0DFBC/107E64628; no guessed map
// container operations, retained native pointers, writes or new function ABI.
void appendCachedContextFlags(NSMutableDictionary *answer,const void *session,
                              const ProbeInput &input,MetadataGetter getMetadata) {
    if(!input.contextFlags)return;
    const void *context=reinterpret_cast<const uint8_t *>(session)+0x1088;
    NSMutableDictionary *flags=[SGAutoDJCachedContextReaderFlagsOnHeldContext(context,input.expectedContextURI,getMetadata,true) mutableCopy];
    if([flags[@"available"]boolValue]){
        // Compare bounded semantic states. This is held Context metadata, not
        // proof that the controller's native admission method consumed it.
        const void *metadata=reinterpret_cast<const uint8_t *>(context)+0x30;
        const std::string queueKey="automix.queue",autoplayKey="automix.autoplay";
        const std::string *queue=getMetadata(metadata,&queueKey),*autoplay=getMetadata(metadata,&autoplayKey);
        flags[@"queueAdmissionMetadataState"]=!queue?@"absent":(*queue=="true"?@"true":@"other");
        flags[@"autoplayAdmissionMetadataState"]=!autoplay?@"absent":(*autoplay=="true"?@"true":@"other");
    }
    answer[@"cachedContextFlags"]=[flags copy];
}

// Called only after the exact session identity check, on Core, while the outer
// shared owner is held. Parameters and returned strings are owned libc++ values.
void appendCatalogProbe(NSMutableDictionary *answer, const void *session,
                        const ProbeInput &input, SessionIDGetter getID, CatalogLookup lookup, MetadataGetter getMetadata = nullptr, bool *exactSource = nullptr) {
    if (exactSource) *exactSource = false;
    if (!input.hasSession) return;
    //104034A34 ->109A69710 copies this+1688 into the caller's x8 result.
    const std::string actual = getID(session);
    answer[@"sessionIDBytes"] = @(actual.size());
    const bool matches = actual == input.expectedSession;
    answer[@"sessionMatches"] = @(matches);
    if (!input.hasTrack || !matches) return;
    const void *context = static_cast<const uint8_t *>(session) + 0x1088;
    //106A1BDEC ->1076DADB4 returns a raw ContextTrack* in x0, never x8.
    //1039B3778 tests that pointer before its SEPARATE mutating105BFDB48 call.
    // Lookup only reads cached pages/tracks and compares URI/UID strings. An optional
    // guarded metadata getter uses a borrowed record solely on Core; it never escapes.
    // Never invoke the mutating caller.
    const NativeContextTrack *uidRecord = nullptr;
    if (!input.track.uid.empty()) {
        uidRecord = lookup(context, &input.track);
        answer[@"catalogMatchByUID"] = @(uidRecord != nullptr);
    }
    NativeContextTrack uriKey;
    uriKey.uri = input.track.uri;
    answer[@"catalogMatchByURI"] = @(lookup(context, &uriKey) != nullptr);
    // UID lookup matches by UID alone. Require BOTH strings on that same record;
    // a separate URI lookup may have matched a different occurrence.
    const bool sameRecord = uidRecord && !input.track.uid.empty() &&
        uidRecord->uri == input.track.uri && uidRecord->uid == input.track.uid;
    if (exactSource) *exactSource = sameRecord;
    if(input.contextFlags){
        if(sameRecord){
            appendCachedContextFlags(answer,session,input,getMetadata);
            NSMutableDictionary *flags=[answer[@"cachedContextFlags"] mutableCopy];
            flags[@"sourceRecordMatches"]=@YES;
            answer[@"cachedContextFlags"]=[flags copy];
        }else answer[@"cachedContextFlags"]=@{@"available":@NO,@"sourceRecordMatches":@NO};
    }
    if (getMetadata && sameRecord) {
        const std::string recipeKey = "automix.auto_transition_recipe", modeKey = "automix.mode";
        const void *metadata = reinterpret_cast<const uint8_t *>(uidRecord) + 0x30;
        const std::string *recipe = getMetadata(metadata, &recipeKey);
        const std::string *mode = getMetadata(metadata, &modeKey);
        answer[@"cachedRecipePresent"] = @(recipe && !recipe->empty());
        answer[@"cachedModeAuto"] = @(mode && *mode == "auto");
    }
}
constexpr uint8_t kUUID[16] = {0xFB,0xCE,0x22,0xC1,0x7E,0x1B,0x3E,0x0D,
                              0x9B,0xE8,0x66,0xFF,0x92,0x91,0x94,0x3E};
std::atomic<bool> commandBusy{false};

struct Image {
    uintptr_t base = 0;
    const mach_header_64 *header = nullptr;
    bool verified = false;
    uintptr_t address(uintptr_t preferred) const { return base + preferred - kPreferredBase; }
    uintptr_t executableTextEnd() const {
        if (!verified) return 0;
        const uint8_t *p = reinterpret_cast<const uint8_t *>(header + 1);
        for (uint32_t i = 0; i < header->ncmds; ++i) {
            const load_command *command = reinterpret_cast<const load_command *>(p);
            if (command->cmd == LC_SEGMENT_64) {
                const segment_command_64 *segment = reinterpret_cast<const segment_command_64 *>(p);
                if (std::strncmp(segment->segname, "__TEXT", 16) == 0 && segment->vmaddr == kPreferredBase &&
                    (segment->initprot & VM_PROT_EXECUTE) && segment->vmsize > 4 &&
                    segment->vmsize <= UINTPTR_MAX - base) return base + segment->vmsize;
            }
            p += command->cmdsize;
        }
        return 0;
    }
    // Only validate ranges in the exact UUID-verified main image's load commands.
    bool contains(uintptr_t pointer, size_t bytes, bool executable) const {
        if (!verified || bytes == 0 || pointer > UINTPTR_MAX - bytes) return false;
        const uint8_t *p = reinterpret_cast<const uint8_t *>(header + 1);
        for (uint32_t i = 0; i < header->ncmds; ++i) {
            const load_command *command = reinterpret_cast<const load_command *>(p);
            if (command->cmd == LC_SEGMENT_64) {
                const segment_command_64 *segment = reinterpret_cast<const segment_command_64 *>(p);
                uintptr_t start = address(segment->vmaddr);
                if ((segment->initprot & VM_PROT_READ) &&
                    (!executable || (segment->initprot & VM_PROT_EXECUTE)) &&
                    pointer >= start && pointer - start < segment->vmsize &&
                    bytes <= segment->vmsize - (pointer - start)) return true;
            }
            p += command->cmdsize;
        }
        return false;
    }
};

uintptr_t nativeNodeRulesUpdater(uintptr_t table, uintptr_t entry, const Image &image) {
    return table == image.address(kNodeRules) && nodeRulesUpdateObserverInstalled.load() &&
        entry == reinterpret_cast<uintptr_t>(&SGNativeNodeRulesUpdateForwarder) &&
        SGNativeNodeRulesUpdateOriginalTarget == image.address(kNodeRulesUpdate) ? SGNativeNodeRulesUpdateOriginalTarget : entry;
}

uintptr_t nativeAuthorityUpdater(uintptr_t table, uintptr_t entry, const Image &image) {
    entry = SGAutoDJNativeContextUnwrapUpdater(table, entry);
    if (table == image.address(0x10CA489A0) && materializedUpdateInstalled.load() &&
        entry == reinterpret_cast<uintptr_t>(&SGNativeMaterializedUpdateForwarder) &&
        SGNativeMaterializedUpdateOriginalTarget == image.address(0x10317BAD8)) return SGNativeMaterializedUpdateOriginalTarget;
    return table == image.address(kAuthorityProvider) && authorityUpdateObserverInstalled.load() &&
        entry == reinterpret_cast<uintptr_t>(&SGNativeAuthorityUpdateForwarder) &&
        SGNativeAuthorityUpdateOriginalTarget == image.address(kAuthorityUpdater) ? SGNativeAuthorityUpdateOriginalTarget : entry;
}

// Constructor102B14740/copy10970E5F0/destructor10970FFAC prove owned
// erased callable at38 and target at50 for this exact middle provider only.
void appendMiddleContextTransform(NSMutableDictionary *row, uintptr_t provider, const Image &image) {
    NSMutableDictionary *transform = [@{@"targetPresent": @NO, @"shapeValid": @NO} mutableCopy];
    row[@"contextTransform"] = transform;
    if (!image.verified || provider % alignof(uintptr_t) || provider > UINTPTR_MAX - 0x58) return;
    uintptr_t target = 0, table = 0, invoke = 0;
    std::memcpy(&target, reinterpret_cast<const void *>(provider + 0x50), sizeof(target));
    transform[@"targetPresent"] = @(target != 0);
    if (!target || target % alignof(uintptr_t) || target > UINTPTR_MAX - sizeof(uintptr_t)) return;
    std::memcpy(&table, reinterpret_cast<const void *>(target), sizeof(table));
    if (table % alignof(uintptr_t) || !image.contains(table, 0x38, false)) return;
    std::memcpy(&invoke, reinterpret_cast<const void *>(table + 0x30), sizeof(invoke));
    if (invoke % 4 || !image.contains(invoke, 4, true)) return;
    transform[@"shapeValid"] = @YES;
    transform[@"targetStorage"] = target == provider + 0x38 ? @"inline" : @"owned-erased-target";
    transform[@"vtable"] = [NSString stringWithFormat:@"0x%llx", (unsigned long long)(table - image.base + kPreferredBase)];
    transform[@"invoke30"] = [NSString stringWithFormat:@"0x%llx", (unsigned long long)(invoke - image.base + kPreferredBase)];
}

//10104192C forwards the Context GETTER through virtual1C8. Each literal
// catalogue tuple independently proves an owned shared getter delegate at20/28.
// Following it is read-only inventory; update forwarding is labeled separately.
// All observations stay under the caller's held Core ownership.
void appendAuthorityDelegateChain(NSMutableDictionary *authority, uintptr_t provider, const Image &image, uintptr_t *materializedMiddle = nullptr) {
    if (materializedMiddle) *materializedMiddle = 0;
    bool middleAmbiguous = false;
    constexpr size_t limit = 64;
    uintptr_t visited[limit] = {};
    NSMutableArray *chain = [NSMutableArray arrayWithCapacity:limit];
    NSString *stop = @"depth-limit";
    BOOL complete = NO;
    for (size_t depth = 0; depth < limit; ++depth) {
        if (!image.verified) { stop = @"native-image-unverified"; break; }
        if (!provider) { stop = @"delegate-missing"; break; }
        if (provider % alignof(uintptr_t) || provider > UINTPTR_MAX - sizeof(uintptr_t)) {
            stop = @"delegate-owner-invalid"; break;
        }
        bool cycle = false;
        for (size_t prior = 0; prior < depth; ++prior) cycle |= visited[prior] == provider;
        if (cycle) { stop = @"delegate-cycle"; break; }
        visited[depth] = provider;
        uintptr_t table = 0, getter = 0, updater = 0;
        std::memcpy(&table, reinterpret_cast<const void *>(provider), sizeof(table));
        if (table % alignof(uintptr_t) || !image.contains(table, 0xC0, false)) {
            stop = @"delegate-vtable-not-native"; break;
        }
        std::memcpy(&getter, reinterpret_cast<const void *>(table + 0x30), sizeof(getter));
        std::memcpy(&updater, reinterpret_cast<const void *>(table + 0xB8), sizeof(updater));
        updater = nativeAuthorityUpdater(table, updater, image);
        if (getter % 4 || updater % 4 || !image.contains(getter, 4, true) || !image.contains(updater, 4, true)) {
            stop = @"delegate-method-not-native"; break;
        }
        NSMutableDictionary *row = [@{@"depth": @(depth),
            @"vtable": [NSString stringWithFormat:@"0x%llx", (unsigned long long)(table - image.base + kPreferredBase)],
            @"contextGetter30": [NSString stringWithFormat:@"0x%llx", (unsigned long long)(getter - image.base + kPreferredBase)],
            @"contextUpdateB8": [NSString stringWithFormat:@"0x%llx", (unsigned long long)(updater - image.base + kPreferredBase)],
            @"forwarder": @NO, @"role": @"unresolved-provider", @"readOnlyDelegateFollowed": @NO} mutableCopy];
        [chain addObject:row];
        if (getter != image.address(kAuthorityGetter)) {
            stop = @"unresolved-provider"; complete = YES; break;
        }
        if (!image.contains(table, 0x1D0, false)) { stop = @"getter-proxy-vtable-incomplete"; break; }
        uintptr_t delegateGetter = 0;
        std::memcpy(&delegateGetter, reinterpret_cast<const void *>(table + 0x1C8), sizeof(delegateGetter));
        if (delegateGetter % 4 || !image.contains(delegateGetter, 4, true)) {
            stop = @"delegate-getter-not-native"; break;
        }
        row[@"delegateGetter1C8"] = [NSString stringWithFormat:@"0x%llx", (unsigned long long)(delegateGetter - image.base + kPreferredBase)];
        bool knownDelegate = false;
        for (const auto &shape : kAuthorityGetterShapes)
            knownDelegate |= table == image.address(shape.table) && delegateGetter == image.address(shape.delegateGetter) && updater == image.address(shape.updater);
        if (!knownDelegate) { stop = @"unverified-getter-proxy"; break; }
        if (table == image.address(0x10CA489A0) && getter == image.address(kAuthorityGetter) &&
            updater == image.address(0x10317BAD8) && delegateGetter == image.address(0x106CDA434)) {
            appendMiddleContextTransform(row, provider, image);
            NSDictionary *transform = row[@"contextTransform"];
            if (materializedMiddle && [transform[@"shapeValid"] boolValue] &&
                [transform[@"vtable"] isEqual:@"0x10cab0930"] && [transform[@"invoke30"] isEqual:@"0x1099b0188"]) {
                if (*materializedMiddle) middleAmbiguous = true;
                *materializedMiddle = provider;
            }
        }
        const bool transparent = updater == image.address(kAuthorityUpdater);
        const bool transforming = table == image.address(kTransformingAuthorityProvider) && updater == image.address(kTransformingAuthorityUpdater);
        row[@"role"] = transparent ? @"forwarding-provider" : transforming ? @"transforming-provider" : @"context-getter-proxy";
        row[@"updateBehavior"] = transparent ? @"context-forwarding-proved" : transforming ? @"transforms-context" : @"unresolved";
        row[@"forwarder"] = @(transparent);
        if (provider > UINTPTR_MAX - 0x30) { stop = @"forwarder-owner-range-invalid"; break; }
        row[@"readOnlyDelegateFollowed"] = @YES;
        std::memcpy(&provider, reinterpret_cast<const void *>(provider + 0x20), sizeof(provider));
    }
    if (materializedMiddle && (middleAmbiguous || !complete)) *materializedMiddle = 0;
    authority[@"delegateChain"] = chain;
    authority[@"delegateChainStop"] = stop;
    authority[@"delegateChainComplete"] = @(complete);
    authority[@"delegateChainLimit"] = @(limit);
    authority[@"delegateChainScope"] = @"context-getter delegate identities; outbound update forwarding only where independently proved";
    authority[@"delegateChainCompleteMeaning"] = @"traversal boundary reached; not proof of final storage or end-to-end updates";
}

// Callback reader admits only exact known image slots/code and the scalar fields
// of ONE currently held controller. No pointer escape, getter or native call.
struct ControllerReadScope { const Image *image; uintptr_t controller; };
bool controllerWitnessRead(uintptr_t address, void *output, size_t count, void *opaque) noexcept {
    if(!opaque || !output || !count || count>8)return false;
    const auto &scope=*static_cast<const ControllerReadScope *>(opaque);
    if(!scope.image || !scope.image->verified || !scope.controller || address>UINTPTR_MAX-count)return false;
    bool allowed=false;
    if(scope.controller<=UINTPTR_MAX-0x6AC)
        if(address>=scope.controller&&sg_controller_witness::scalarReadAllowed(address-scope.controller,count))allowed=true;
    const uintptr_t table=scope.image->address(0x10CA41820);
    for(uintptr_t offset : {uintptr_t(0x38),uintptr_t(0xC0),uintptr_t(0x88)})
        if(address==table+offset && count==8 && scope.image->contains(address,count,false))allowed=true;
    for(uintptr_t entry : {uintptr_t(0x103AEFD7C),uintptr_t(0x102200B14),uintptr_t(0x10697FC20)})
        if(address==scope.image->address(entry) && count==8 && scope.image->contains(address,count,true))allowed=true;
    if(!allowed)return false;
    std::memcpy(output,reinterpret_cast<const void *>(address),count);
    if(count==8 && (address==table+0x38 || address==table+0xC0)){
        uintptr_t value=0;std::memcpy(&value,output,8);
        value=SGNativeCalculationScopeUnwrapCalculator(table,value);
        std::memcpy(output,&value,8);
    }
    return true;
}
void appendControllerFlags(NSMutableDictionary *answer, uintptr_t controller, const Image &image) {
    sg_controller_witness::Proof proof;proof.imageBase=image.base;
    std::memcpy(proof.uuid,kUUID,sizeof(kUUID));proof.coreOwnerHeld=true;proof.expectedSessionMatches=true;
    ControllerReadScope scope{&image,controller};
    const auto value=sg_controller_witness::capture(proof,controller,controllerWitnessRead,&scope);
    NSMutableDictionary *result=[@{@"readOnly":@YES,@"available":@(value.identityVerified),
        @"binding":@"same-session controller; current catalog record and Context URI verified; Core owner held",
        @"controllerSourceOccurrenceBound":@NO}mutableCopy];
    answer[@"cachedControllerFlags"]=result;
    if(!value.identityVerified){result[@"reason"]=@"controller-identity-or-code-mismatch";return;}
    result[@"automixSettingKnown"]=@(value.automixSettingKnown);
    if(value.automixSettingKnown)result[@"automixSetting"]=@(value.automixSetting);
    result[@"rawQueueAdmissionFlagKnown"]=@(value.rawQueueAdmissionFlag.known);
    if(value.rawQueueAdmissionFlag.known)result[@"rawQueueAdmissionFlag"]=@(value.rawQueueAdmissionFlag.value);
    result[@"rawAutoplayAdmissionFlagKnown"]=@(value.rawAutoplayAdmissionFlag.known);
    if(value.rawAutoplayAdmissionFlag.known)result[@"rawAutoplayAdmissionFlag"]=@(value.rawAutoplayAdmissionFlag.value);
    result[@"admissionFlagSemantics"]=@"Static binary evidence: the controller derives these flags from Context automix.queue/autoplay string values equal to true. Read-only bytes do not prove the method ran for this occurrence.";
    const sg_controller_witness::Mode modes[]={value.general,value.fadeIn,value.fadeOut};
    NSArray *names=@[@"generalMode",@"fadeInMode",@"fadeOutMode"];
    for(size_t i=0;i<3;++i){NSMutableDictionary *mode=[@{@"known":@(modes[i].known)}mutableCopy];
        if(modes[i].known){mode[@"tag"]=@(modes[i].tag);mode[@"unset"]=@(modes[i].tag==0);mode[@"auto"]=@(modes[i].tag==15);}
        result[names[i]]=mode;}
    result[@"autoRecipeKnown"]=@(value.autoRecipe.known);
    if(value.autoRecipe.known)result[@"autoRecipeNonempty"]=@(value.autoRecipe.nonempty);
    result[@"backendAutoTransitionKnown"]=@(value.backendAutoTransition.known);
    if(value.backendAutoTransition.known)result[@"backendAutoTransitionNonempty"]=@(value.backendAutoTransition.nonempty);
}

// Exact pipeline101158048/104771BCC iterates owned shared_ptr records at+228/+230,
// stride16. Core ownership keeps this vector and its children stable for these reads.
void appendPublisherChildren(NSMutableDictionary *answer, uintptr_t publisher,
                             uintptr_t table, const Image &image, uintptr_t *authorityOwner = nullptr, uintptr_t *nodeRulesOwner = nullptr, uintptr_t *observedAuthorityOwner = nullptr, bool controllerFlags = false, uintptr_t *controllerOwner = nullptr) {
    if (controllerOwner) *controllerOwner = 0;
    if (authorityOwner) *authorityOwner = 0;
    if (nodeRulesOwner) *nodeRulesOwner = 0;
    if (observedAuthorityOwner) *observedAuthorityOwner = 0;
    uintptr_t boundAuthority = 0, boundNodeRules = 0, observedAuthority = 0; bool authorityAmbiguous = false;
    uintptr_t controller=0;bool controllerAmbiguous=false;
    answer[@"publisherChildrenAvailable"] = @NO;
    if (table != image.address(kPublisherPipeline)) {
        answer[@"publisherChildrenReason"] = @"publisher-pipeline-vtable-mismatch"; return;
    }
    if (publisher > UINTPTR_MAX - 0x238) {
        answer[@"publisherChildrenReason"] = @"publisher-children-range-invalid"; return;
    }
    uintptr_t begin = 0, end = 0;
    std::memcpy(&begin, reinterpret_cast<const void *>(publisher + 0x228), sizeof(begin));
    std::memcpy(&end, reinterpret_cast<const void *>(publisher + 0x230), sizeof(end));
    if ((begin == 0) != (end == 0) || begin % alignof(uintptr_t) || end % alignof(uintptr_t) ||
        end < begin || (end - begin) % 0x10 || (end - begin) / 0x10 > 64) {
        answer[@"publisherChildrenReason"] = @"publisher-children-range-invalid"; return;
    }
    const size_t count = (end - begin) / 0x10;
    NSMutableArray *children = [NSMutableArray arrayWithCapacity:count];
    for (size_t index = 0; index < count; ++index) {
        // Monotonic bounded range guarantees this addition and each record read cannot wrap.
        uintptr_t child = 0, childTable = 0, nameEntry = 0, updateEntry = 0, reconcileEntry = 0;
        std::memcpy(&child, reinterpret_cast<const void *>(begin + index * 0x10), sizeof(child));
        if (!child || child % alignof(uintptr_t)) {
            answer[@"publisherChildrenReason"] = @"publisher-child-owner-invalid"; return;
        }
        std::memcpy(&childTable, reinterpret_cast<const void *>(child), sizeof(childTable));
        if (childTable % alignof(uintptr_t) || !image.contains(childTable, 0xA0 + sizeof(uintptr_t), false)) {
            answer[@"publisherChildrenReason"] = @"publisher-child-vtable-not-native"; return;
        }
        std::memcpy(&nameEntry, reinterpret_cast<const void *>(childTable + 0x10), sizeof(nameEntry));
        std::memcpy(&reconcileEntry, reinterpret_cast<const void *>(childTable + 0x20), sizeof(reconcileEntry));
        std::memcpy(&updateEntry, reinterpret_cast<const void *>(childTable + 0xA0), sizeof(updateEntry));
        updateEntry = nativeNodeRulesUpdater(childTable, updateEntry, image);
        if (nameEntry % 4 || updateEntry % 4 || reconcileEntry % 4 || !image.contains(reconcileEntry, 4, true) || !image.contains(nameEntry, 4, true) ||
            !image.contains(updateEntry, 4, true)) {
            answer[@"publisherChildrenReason"] = @"publisher-child-method-not-native"; return;
        }
        NSMutableDictionary *entry = [@{@"index": @(index),
            @"vtable": [NSString stringWithFormat:@"0x%llx", (unsigned long long)(childTable - image.base + kPreferredBase)],
            @"nameEntryAddress": [NSString stringWithFormat:@"0x%llx", (unsigned long long)(nameEntry - image.base + kPreferredBase)],
            @"20address": [NSString stringWithFormat:@"0x%llx", (unsigned long long)(reconcileEntry - image.base + kPreferredBase)],
            @"A0address": [NSString stringWithFormat:@"0x%llx", (unsigned long long)(updateEntry - image.base + kPreferredBase)]} mutableCopy];
        //107212068 reads provider atnode_rules+9B8 and calls getter+30.
        //1084825BC→109A5033C→1074AAB28→109A529E4 independently binds
        // the update job's provider to the SAME child+9B8 and virtual+B8.
        // Read addresses only; no unknown getter/updater is invoked.
        if (childTable == image.address(kNodeRules) && reconcileEntry == image.address(kNodeRulesReconcile) &&
            updateEntry == image.address(kNodeRulesUpdate) && child <= UINTPTR_MAX - 0x9C0) {
            if (boundNodeRules) authorityAmbiguous = true;
            else boundNodeRules = child;
            uintptr_t provider = 0, providerTable = 0, getter30 = 0, updateB8 = 0;
            std::memcpy(&provider, reinterpret_cast<const void *>(child + 0x9B8), sizeof(provider));
            if (provider && provider % alignof(uintptr_t) == 0 && provider <= UINTPTR_MAX - 0x30) {
                std::memcpy(&providerTable, reinterpret_cast<const void *>(provider), sizeof(providerTable));
                if (providerTable % alignof(uintptr_t) == 0 && image.contains(providerTable, 0xC0, false)) {
                    std::memcpy(&getter30, reinterpret_cast<const void *>(providerTable + 0x30), sizeof(getter30));
                    std::memcpy(&updateB8, reinterpret_cast<const void *>(providerTable + 0xB8), sizeof(updateB8));
                    updateB8 = nativeAuthorityUpdater(providerTable, updateB8, image);
                    if (getter30 % 4 == 0 && updateB8 % 4 == 0 && image.contains(getter30, 4, true) && image.contains(updateB8, 4, true)) {
                        observedAuthority = provider;
                        NSMutableDictionary *authority = [@{
                            @"readOnly": @YES, @"methodsInvoked": @NO,
                            @"vtable": [NSString stringWithFormat:@"0x%llx", (unsigned long long)(providerTable - image.base + kPreferredBase)],
                            @"contextGetter30": [NSString stringWithFormat:@"0x%llx", (unsigned long long)(getter30 - image.base + kPreferredBase)],
                            @"contextUpdateB8": [NSString stringWithFormat:@"0x%llx", (unsigned long long)(updateB8 - image.base + kPreferredBase)]} mutableCopy];
                        appendAuthorityDelegateChain(authority, provider, image);
                        entry[@"authority"] = authority;
                        if (providerTable == image.address(kAuthorityProvider) && getter30 == image.address(kAuthorityGetter) &&
                            updateB8 == image.address(kAuthorityUpdater) && image.contains(providerTable, 0x1D0, false)) {
                            uintptr_t delegateGetter = 0;
                            std::memcpy(&delegateGetter, reinterpret_cast<const void *>(providerTable + 0x1C8), sizeof(delegateGetter));
                            if (delegateGetter == image.address(kAuthorityDelegateGetter) && image.contains(delegateGetter, 4, true)) {
                                if (boundAuthority) authorityAmbiguous = true;
                                else boundAuthority = provider;
                            }
                        }
                    }
                }
            }
        }
        if(controllerFlags && childTable==image.address(0x10CA41820)){
            if(controller)controllerAmbiguous=true;else controller=child;
        }
        [children addObject:entry];
    }
    // Publish no partial address list when any record fails validation.
    answer[@"publisherChildrenAvailable"] = @YES;
    answer[@"publisherChildrenCount"] = @(count);
    answer[@"publisherChildren"] = children;
    if(controllerFlags){
        if(controller && !controllerAmbiguous){
            appendControllerFlags(answer,controller,image);
            if(controllerOwner)*controllerOwner=controller;
        }
        else answer[@"cachedControllerFlags"]=@{@"readOnly":@YES,@"available":@NO,@"reason":controllerAmbiguous?@"controller-child-ambiguous":@"controller-child-not-found"};
    }
    if (!authorityAmbiguous) {
        if (authorityOwner) *authorityOwner = boundAuthority;
        if (nodeRulesOwner) *nodeRulesOwner = boundNodeRules;
        if (observedAuthorityOwner) *observedAuthorityOwner = observedAuthority;
    }
}

// Caller holds the verified concrete session on Core. No native calls or object copies.
// Unlike vtables/code, the owned publisher object is heap storage; Image guards its
// vtable and callable addresses, not the heap pointer's address range.
void appendPublisherProbe(NSMutableDictionary *answer, const void *session,
                          const Image &image, const ProbeInput &input, uintptr_t *authorityOwner = nullptr, uintptr_t *nodeRulesOwner = nullptr, uintptr_t *observedAuthorityOwner = nullptr, bool exactSource = false, uintptr_t *controllerOwner = nullptr) {
    if (controllerOwner) *controllerOwner = 0;
    if (authorityOwner) *authorityOwner = 0;
    if (nodeRulesOwner) *nodeRulesOwner = 0;
    if (observedAuthorityOwner) *observedAuthorityOwner = 0;
    if(input.controllerFlags)answer[@"cachedControllerFlags"]=@{@"readOnly":@YES,@"available":@NO,@"reason":@"controller-binding-unverified"};
    const bool controllerBound=input.controllerFlags && input.controllerCurrentMatches && input.contextFlags && input.hasSession && input.hasTrack && !input.track.uid.empty() && exactSource &&
        [answer[@"sessionMatches"]boolValue] && [answer[@"cachedContextFlags"][@"available"]boolValue] &&
        [answer[@"cachedContextFlags"][@"contextURIMatches"]boolValue] && [answer[@"cachedContextFlags"][@"sourceRecordMatches"]boolValue];
    if (!image.verified || !input.hasSession || ![answer[@"sessionMatches"] boolValue]) return;
    uint64_t restrictions = 0;
    std::memcpy(&restrictions, static_cast<const uint8_t *>(session) + 0xC40, sizeof(restrictions));
    answer[@"updateRestrictionCount"] = @(restrictions);
    uintptr_t publisher = 0, table = 0;
    std::memcpy(&publisher, static_cast<const uint8_t *>(session) + 0x2580, sizeof(publisher));
    answer[@"publisherAvailable"] = @NO;
    if (!publisher) { answer[@"publisherReason"] = @"publisher-owner-missing"; return; }
    if (publisher % alignof(uintptr_t)) { answer[@"publisherReason"] = @"publisher-owner-unaligned"; return; }
    std::memcpy(&table, reinterpret_cast<const void *>(publisher), sizeof(table));
    if (table % alignof(uintptr_t) || !image.contains(table, 0xA0 + sizeof(uintptr_t), false)) {
        answer[@"publisherReason"] = @"publisher-vtable-not-native"; return;
    }
    uintptr_t entry80 = 0, entry88 = 0, entryA0 = 0;
    std::memcpy(&entry80, reinterpret_cast<const void *>(table + 0x80), sizeof(entry80));
    std::memcpy(&entry88, reinterpret_cast<const void *>(table + 0x88), sizeof(entry88));
    std::memcpy(&entryA0, reinterpret_cast<const void *>(table + 0xA0), sizeof(entryA0));
    const bool ownPublisherSlot = publisherObserverInstalled.load() &&
        entryA0 == reinterpret_cast<uintptr_t>(&SGNativeContextPublishForwarder) &&
        SGNativeContextPublishOriginalTarget == image.address(kPublisherUpdate);
    if (ownPublisherSlot) entryA0 = SGNativeContextPublishOriginalTarget;
    if (entry80 % 4 || entry88 % 4 || entryA0 % 4 ||
        !image.contains(entry80, 4, true) || !image.contains(entry88, 4, true) ||
        !image.contains(entryA0, 4, true)) {
        answer[@"publisherReason"] = @"publisher-method-not-native"; return;
    }
    answer[@"publisherAvailable"] = @YES;
    answer[@"publisherVTable"] = [NSString stringWithFormat:@"0x%llx", (unsigned long long)(table - image.base + kPreferredBase)];
    answer[@"publisherEntry80"] = [NSString stringWithFormat:@"0x%llx", (unsigned long long)(entry80 - image.base + kPreferredBase)];
    answer[@"publisherEntry88"] = [NSString stringWithFormat:@"0x%llx", (unsigned long long)(entry88 - image.base + kPreferredBase)];
    answer[@"publisherEntryA0"] = [NSString stringWithFormat:@"0x%llx", (unsigned long long)(entryA0 - image.base + kPreferredBase)];
    appendPublisherChildren(answer, publisher, table, image, authorityOwner, nodeRulesOwner, observedAuthorityOwner, controllerBound, controllerOwner);
}

// Diagnostic identity baseline only. Never dereference saved address values or
// interpret equality as lifetime/ABA proof. Native owner reads remain on Core.
struct AuthorityIdentityBaseline {
    uintptr_t session = 0, nodeRules = 0, authority = 0;
    size_t sessionBytes = 0, uriBytes = 0, uidBytes = 0;
    char sessionID[1024] = {}, uri[1024] = {}, uid[1024] = {};
};
std::atomic<bool> authorityIdentityAvailable{false};
AuthorityIdentityBaseline authorityIdentityBaseline;
void clearAuthorityIdentityBaseline() {
    // May run off Core: invalidate only, never mutate the Core-only payload.
    authorityIdentityAvailable.store(false, std::memory_order_release);
}
void captureAuthorityIdentityBaseline(uintptr_t session, uintptr_t nodeRules, uintptr_t authority, const ProbeInput &input) {
    // Core only, under the start controller lock. Publish only complete successful arms.
    authorityIdentityAvailable.store(false, std::memory_order_release);
    // parseInput has already bounded all three strings; refuse partial configuration.
    if (!session || !nodeRules || !authority || !input.hasSession || !input.hasTrack ||
        input.expectedSession.size() > 1024 || input.track.uri.size() > 1024 || input.track.uid.empty() || input.track.uid.size() > 1024) return;
    AuthorityIdentityBaseline baseline;
    baseline.session = session; baseline.nodeRules = nodeRules; baseline.authority = authority;
    baseline.sessionBytes = input.expectedSession.size();baseline.uriBytes = input.track.uri.size();baseline.uidBytes = input.track.uid.size();
    std::memcpy(baseline.sessionID,input.expectedSession.data(),baseline.sessionBytes);
    std::memcpy(baseline.uri,input.track.uri.data(),baseline.uriBytes);std::memcpy(baseline.uid,input.track.uid.data(),baseline.uidBytes);
    authorityIdentityBaseline = baseline;
    authorityIdentityAvailable.store(true, std::memory_order_release);
}
void appendAuthorityIdentity(NSMutableDictionary *answer, uintptr_t session, uintptr_t nodeRules, uintptr_t authority, const ProbeInput &input) {
    AuthorityIdentityBaseline baseline;
    bool available = authorityIdentityAvailable.load(std::memory_order_acquire);
    // Payload access is Core-only. Stop cannot reset or race these fixed bytes.
    if (available) baseline = authorityIdentityBaseline;
    available = available && authorityIdentityAvailable.load(std::memory_order_acquire);
    const bool binding = input.hasSession && [answer[@"sessionMatches"] boolValue];
    NSMutableDictionary *identity = [@{@"baselineAvailable": @(available), @"sessionBindingAvailable": @(binding),
        @"nodeRulesChildAvailable": @(nodeRules != 0), @"authorityOwnerAvailable": @(authority != 0),
        @"readOnly": @YES, @"scope": @"address equality only; no saved owner is dereferenced or retained"} mutableCopy];
    if (available && binding) {
        identity[@"sessionIDMatchesArm"] = @(input.expectedSession.size() == baseline.sessionBytes &&
            std::memcmp(input.expectedSession.data(),baseline.sessionID,baseline.sessionBytes) == 0);
        identity[@"sessionOwnerMatchesArm"] = @(session == baseline.session);
        if (nodeRules) identity[@"nodeRulesChildMatchesArm"] = @(nodeRules == baseline.nodeRules);
        if (authority) identity[@"authorityOwnerMatchesArm"] = @(authority == baseline.authority);
        identity[@"sourceMatchesArm"] = @(input.hasTrack && input.track.uri.size() == baseline.uriBytes && input.track.uid.size() == baseline.uidBytes &&
            std::memcmp(input.track.uri.data(),baseline.uri,baseline.uriBytes) == 0 && std::memcmp(input.track.uid.data(),baseline.uid,baseline.uidBytes) == 0);
    }
    answer[@"authorityIdentity"] = identity;
}

Image mainImage() {
    Image image;
    const mach_header *header = _dyld_get_image_header(0);
    if (!header || header->magic != MH_MAGIC_64) return image;
    image.header = reinterpret_cast<const mach_header_64 *>(header);
    if (header->ncmds > 4096 || header->sizeofcmds > 1024 * 1024) return image;
    const uint8_t *p = reinterpret_cast<const uint8_t *>(image.header + 1);
    size_t remaining = header->sizeofcmds;
    bool uuid = false, text = false;
    for (uint32_t i = 0; i < header->ncmds; ++i) {
        if (remaining < sizeof(load_command)) return Image{};
        const load_command *command = reinterpret_cast<const load_command *>(p);
        if (command->cmdsize < sizeof(load_command) || command->cmdsize > remaining) return Image{};
        if (command->cmd == LC_UUID && command->cmdsize >= sizeof(uuid_command))
            uuid = std::memcmp(reinterpret_cast<const uuid_command *>(p)->uuid, kUUID, 16) == 0;
        if (command->cmd == LC_SEGMENT_64) {
            if (command->cmdsize < sizeof(segment_command_64)) return Image{};
            const segment_command_64 *segment = reinterpret_cast<const segment_command_64 *>(p);
            if (std::strncmp(segment->segname, "__TEXT", 16) == 0) {
                if (segment->vmaddr != kPreferredBase) return Image{};
                text = true;
            }
        }
        p += command->cmdsize;
        remaining -= command->cmdsize;
    }
    image.base = reinterpret_cast<uintptr_t>(header);
    image.verified = uuid && text;
    return image;
}

bool methodMatches(id object, SEL selector, uintptr_t preferred, const Image &image) {
    return object && image.verified &&
        reinterpret_cast<uintptr_t>(class_getMethodImplementation(object_getClass(object), selector)) == image.address(preferred);
}

NSDictionary *unavailable(NSString *reason) {
    return @{@"available": @NO, @"readOnly": @YES, @"reason": reason};
}

NSDictionary *schedulerGetterMismatch(id scope, const Image &image) {
    NSMutableDictionary *answer = [unavailable(@"scope-scheduler-getter-mismatch") mutableCopy];
    answer[@"scopeClass"] = scope ? NSStringFromClass(object_getClass(scope)) : @"nil";
    uintptr_t implementation = scope ? reinterpret_cast<uintptr_t>(
        class_getMethodImplementation(object_getClass(scope), @selector(scheduler))) : 0;
    // Never invoke a mismatched getter. Report only addresses inside the exact
    // UUID-verified native image, without inspecting the method's machine code.
    answer[@"schedulerGetter"] = image.contains(implementation, 4, true)
        ? [NSString stringWithFormat:@"0x%llx", (unsigned long long)(implementation - image.base + kPreferredBase)]
        : @"unverified";
    return answer;
}

id<SGProvenanceScheduler> associatedScheduler(id<SGProvenanceScope> scope, const Image &image, NSDictionary **failure) {
    if (!methodMatches(scope, @selector(scheduler), kSchedulerGetter, image)) {
        if (failure) *failure = schedulerGetterMismatch(scope, image);
        return nil;
    }
    // Native incognito callback103310D78 uses this exact associated getter and
    // postBlock: to flush the same scope's owned FullAuthenticatedScopeImpl.
    return [scope scheduler];
}

bool installHook() {
    return SGAutoDJCachedContextReaderStart();
}

// Only the verified data vtable page is writable, never executable code.
bool replaceUpdateSlot(uintptr_t address, uintptr_t expected, uintptr_t replacement) {
#if SG_NUP_INTEGRATION_TESTING
    extern bool testReplaceUpdateSlot(uintptr_t, uintptr_t, uintptr_t);
    return testReplaceUpdateSlot(address, expected, replacement);
#else
    vm_address_t region = address; vm_size_t size = 0;
    vm_region_basic_info_data_64_t info = {}; mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    kern_return_t kr = vm_region_64(mach_task_self(), &region, &size, VM_REGION_BASIC_INFO_64,
        reinterpret_cast<vm_region_info_t>(&info), &count, &object);
    if (object) mach_port_deallocate(mach_task_self(), object);
    if (kr != KERN_SUCCESS || size < sizeof(uintptr_t) || address < region ||
        address - region > size - sizeof(uintptr_t) || (info.protection & VM_PROT_EXECUTE) ||
        !(info.protection & VM_PROT_READ)) return false;
    vm_address_t page = address & ~(static_cast<vm_address_t>(vm_page_size) - 1);
    if (address - page > vm_page_size - sizeof(uintptr_t) ||
        vm_protect(mach_task_self(), page, vm_page_size, FALSE, info.protection | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS) return false;
    const uintptr_t native = expected;
    bool changed = __atomic_compare_exchange_n(reinterpret_cast<uintptr_t *>(address), &expected, replacement,
        false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
    bool restored = vm_protect(mach_task_self(), page, vm_page_size, FALSE, info.protection) == KERN_SUCCESS;
    if (!restored && changed) {
        uintptr_t ours = replacement;
        __atomic_compare_exchange_n(reinterpret_cast<uintptr_t *>(address), &ours, native, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
        vm_protect(mach_task_self(), page, vm_page_size, FALSE, info.protection);
    }
    return changed && restored;
#endif
}

// Configure validates the exact native code first. This installer publishes the
// immutable original before a replacement can receive even an unarmed call.
bool installMaterializedUpdate(const Image &image) {
    const uintptr_t slot = image.address(0x10CA489A0) + 0xB8;
    const uintptr_t original = image.address(0x10317BAD8);
    if (!image.verified || !image.contains(slot, 8, false) || !image.contains(original, 8, true)) return false;
    uintptr_t entry = 0; std::memcpy(&entry, reinterpret_cast<const void *>(slot), 8);
    const uintptr_t forwarder = reinterpret_cast<uintptr_t>(&SGNativeMaterializedUpdateForwarder);
    const uintptr_t published = __atomic_load_n(&SGNativeMaterializedUpdateOriginalTarget, __ATOMIC_ACQUIRE);
    if ((entry == forwarder && (!materializedUpdateInstalled.load() || published != original)) ||
        (entry != forwarder && entry != original) || (published && published != original)) return false;
    if (!published) __atomic_store_n(&SGNativeMaterializedUpdateOriginalTarget, original, __ATOMIC_RELEASE);
    if (entry != forwarder && !replaceUpdateSlot(slot, original, forwarder)) return false;
    materializedUpdateInstalled.store(true); return true;
}

bool installUpdateObserver(const Image &image, uintptr_t table) {
    if (!image.verified || table != image.address(kSession) ||
        !image.contains(table + 0x40, sizeof(uintptr_t), false) ||
        !image.contains(image.address(kSessionUpdate), sizeof(kSessionUpdateCode), true)) return false;
    uint32_t words[2] = {};
#if SG_NUP_INTEGRATION_TESTING
    extern bool testUpdateCodeMatches(uintptr_t, const uint32_t *, size_t);
    if (!testUpdateCodeMatches(image.address(kSessionUpdate), kSessionUpdateCode, sizeof(kSessionUpdateCode))) return false;
#else
    std::memcpy(words, reinterpret_cast<const void *>(image.address(kSessionUpdate)), sizeof(words));
    if (std::memcmp(words, kSessionUpdateCode, sizeof(words))) return false;
#endif
    (void)words;
    uintptr_t target = 0;
    std::memcpy(&target, reinterpret_cast<const void *>(table + 0x40), sizeof(target));
    const uintptr_t forwarder = reinterpret_cast<uintptr_t>(&SGNativeUpdateForwarder);
    const uintptr_t original = image.address(kSessionUpdate);
    if (target == forwarder) return updateObserverInstalled.load() && SGNativeUpdateOriginalTarget == original;
    if (target != original || (SGNativeUpdateOriginalTarget && SGNativeUpdateOriginalTarget != original)) return false;
    // Immutable once the forwarding entry is reachable. Never clear or retarget on stop/failure.
    if (!SGNativeUpdateOriginalTarget) __atomic_store_n(&SGNativeUpdateOriginalTarget, original, __ATOMIC_RELEASE);
    if (!replaceUpdateSlot(table + 0x40, original, forwarder)) return false;
    updateObserverInstalled.store(true); return true;
}

//1022AC780 assigns the cached Context before calling publisher+A0 with that
// exact Context in x2. This separate entry observes publication before fanout;
// it makes no claim about the native method's return value or later replacement.
bool installPublisherObserver(const Image &image, uintptr_t publisher) {
    if (!image.verified || !publisher || publisher % alignof(uintptr_t)) return false;
    uintptr_t table = 0, target = 0;
    std::memcpy(&table, reinterpret_cast<const void *>(publisher), sizeof(table));
    if (table != image.address(kPublisherPipeline) ||
        !image.contains(table + 0xA0, sizeof(uintptr_t), false) ||
        !image.contains(image.address(kPublisherUpdate), sizeof(kPublisherUpdateCode), true)) return false;
#if SG_NUP_INTEGRATION_TESTING
    extern bool testPublisherCodeMatches(uintptr_t, const uint32_t *, size_t);
    if (!testPublisherCodeMatches(image.address(kPublisherUpdate), kPublisherUpdateCode, sizeof(kPublisherUpdateCode))) return false;
#else
    uint32_t words[2] = {};
    std::memcpy(words, reinterpret_cast<const void *>(image.address(kPublisherUpdate)), sizeof(words));
    if (std::memcmp(words, kPublisherUpdateCode, sizeof(words))) return false;
#endif
    std::memcpy(&target, reinterpret_cast<const void *>(table + 0xA0), sizeof(target));
    const uintptr_t forwarder = reinterpret_cast<uintptr_t>(&SGNativeContextPublishForwarder);
    const uintptr_t original = image.address(kPublisherUpdate);
    if (target == forwarder)
        return publisherObserverInstalled.load() && SGNativeContextPublishOriginalTarget == original;
    if (target != original || (SGNativeContextPublishOriginalTarget && SGNativeContextPublishOriginalTarget != original)) return false;
    if (!SGNativeContextPublishOriginalTarget)
        __atomic_store_n(&SGNativeContextPublishOriginalTarget, original, __ATOMIC_RELEASE);
    if (!replaceUpdateSlot(table + 0xA0, original, forwarder)) return false;
    publisherObserverInstalled.store(true); return true;
}

bool installAuthorityUpdateObserver(const Image &image, uintptr_t authority) {
    if (!image.verified || !authority || authority % alignof(uintptr_t) || authority > UINTPTR_MAX - 0x30) return false;
    uintptr_t table = 0, target = 0;
    std::memcpy(&table, reinterpret_cast<const void *>(authority), sizeof(table));
    if (table != image.address(kAuthorityProvider) ||
        !image.contains(table + 0xB8, sizeof(uintptr_t), false) ||
        !image.contains(image.address(kAuthorityUpdater), sizeof(kAuthorityUpdateCode), true)) return false;
#if SG_NUP_INTEGRATION_TESTING
    extern bool testAuthorityCodeMatches(uintptr_t, const uint32_t *, size_t);
    if (!testAuthorityCodeMatches(image.address(kAuthorityUpdater), kAuthorityUpdateCode, sizeof(kAuthorityUpdateCode))) return false;
#else
    uint32_t words[2] = {};
    std::memcpy(words, reinterpret_cast<const void *>(image.address(kAuthorityUpdater)), sizeof(words));
    if (std::memcmp(words, kAuthorityUpdateCode, sizeof(words))) return false;
#endif
    std::memcpy(&target, reinterpret_cast<const void *>(table + 0xB8), sizeof(target));
    const uintptr_t forwarder = reinterpret_cast<uintptr_t>(&SGNativeAuthorityUpdateForwarder);
    const uintptr_t original = image.address(kAuthorityUpdater);
    if (target == forwarder)
        return authorityUpdateObserverInstalled.load() && SGNativeAuthorityUpdateOriginalTarget == original;
    if (target != original || (SGNativeAuthorityUpdateOriginalTarget && SGNativeAuthorityUpdateOriginalTarget != original)) return false;
    if (!SGNativeAuthorityUpdateOriginalTarget)
        __atomic_store_n(&SGNativeAuthorityUpdateOriginalTarget, original, __ATOMIC_RELEASE);
    if (!replaceUpdateSlot(table + 0xB8, original, forwarder)) return false;
    authorityUpdateObserverInstalled.store(true); return true;
}

bool installNodeRulesUpdateObserver(const Image &image, uintptr_t nodeRules) {
    if (!image.verified || !nodeRules || nodeRules % alignof(uintptr_t) || nodeRules > UINTPTR_MAX - 0x30) return false;
    uintptr_t table = 0, target = 0;
    std::memcpy(&table, reinterpret_cast<const void *>(nodeRules), sizeof(table));
    if (table != image.address(kNodeRules) ||
        !image.contains(table + 0xA0, sizeof(uintptr_t), false) ||
        !image.contains(image.address(kNodeRulesUpdate), sizeof(kNodeRulesUpdateCode), true)) return false;
#if SG_NUP_INTEGRATION_TESTING
    extern bool testNodeRulesCodeMatches(uintptr_t, const uint32_t *, size_t);
    if (!testNodeRulesCodeMatches(image.address(kNodeRulesUpdate), kNodeRulesUpdateCode, sizeof(kNodeRulesUpdateCode))) return false;
#else
    uint32_t words[2] = {};
    std::memcpy(words, reinterpret_cast<const void *>(image.address(kNodeRulesUpdate)), sizeof(words));
    if (std::memcmp(words, kNodeRulesUpdateCode, sizeof(words))) return false;
#endif
    std::memcpy(&target, reinterpret_cast<const void *>(table + 0xA0), sizeof(target));
    const uintptr_t forwarder = reinterpret_cast<uintptr_t>(&SGNativeNodeRulesUpdateForwarder);
    const uintptr_t original = image.address(kNodeRulesUpdate);
    if (target == forwarder)
        return nodeRulesUpdateObserverInstalled.load() && SGNativeNodeRulesUpdateOriginalTarget == original;
    if (target != original || (SGNativeNodeRulesUpdateOriginalTarget && SGNativeNodeRulesUpdateOriginalTarget != original)) return false;
    if (!SGNativeNodeRulesUpdateOriginalTarget)
        __atomic_store_n(&SGNativeNodeRulesUpdateOriginalTarget, original, __ATOMIC_RELEASE);
    if (!replaceUpdateSlot(table + 0xA0, original, forwarder)) return false;
    nodeRulesUpdateObserverInstalled.store(true); return true;
}

bool installContextUpdateObserver(const Image &image, uintptr_t table) {
    if (!image.verified || table != image.address(kSession) ||
        !image.contains(table + 0x30, sizeof(uintptr_t), false) ||
        !image.contains(image.address(kSessionContextUpdate), sizeof(kSessionContextUpdateCode), true)) return false;
#if SG_NUP_INTEGRATION_TESTING
    extern bool testContextUpdateCodeMatches(uintptr_t, const uint32_t *, size_t);
    if (!testContextUpdateCodeMatches(image.address(kSessionContextUpdate), kSessionContextUpdateCode, sizeof(kSessionContextUpdateCode))) return false;
#else
    uint32_t words[2] = {};
    std::memcpy(words, reinterpret_cast<const void *>(image.address(kSessionContextUpdate)), sizeof(words));
    if (std::memcmp(words, kSessionContextUpdateCode, sizeof(words))) return false;
#endif
    uintptr_t target = 0;
    std::memcpy(&target, reinterpret_cast<const void *>(table + 0x30), sizeof(target));
    const uintptr_t forwarder = reinterpret_cast<uintptr_t>(&SGNativeContextUpdateForwarder);
    const uintptr_t original = image.address(kSessionContextUpdate);
    if (target == forwarder)
        return contextUpdateObserverInstalled.load() && SGNativeContextUpdateOriginalTarget == original;
    if (target != original || (SGNativeContextUpdateOriginalTarget && SGNativeContextUpdateOriginalTarget != original)) return false;
    if (!SGNativeContextUpdateOriginalTarget)
        __atomic_store_n(&SGNativeContextUpdateOriginalTarget, original, __ATOMIC_RELEASE);
    if (!replaceUpdateSlot(table + 0x30, original, forwarder)) return false;
    contextUpdateObserverInstalled.store(true); return true;
}

bool mainPlaybackMatches(const ProbeInput &input) {
#if SG_NUP_INTEGRATION_TESTING
    extern bool testMainPlaybackMatches(const ProbeInput &);
    return testMainPlaybackMatches(input);
#else
    NSDictionary *identity = SGAutoDJDiagnosticPlaybackIdentity();
    if(input.refreshPublisher && (![identity[@"enabled"]boolValue]||![identity[@"localOutput"]boolValue]||
       [identity[@"paused"]boolValue]||[identity[@"loading"]boolValue]))return false;
    if (!input.expectedAutoplayPlaybackID.empty()) {
        const auto matches=[identity](NSString *key,const std::string &expected) {
            id value=identity[key];
            if (![value isKindOfClass:NSString.class]) return false;
            NSData *bytes=[value dataUsingEncoding:NSUTF8StringEncoding];
            return bytes.length==expected.size() && !std::memcmp(bytes.bytes,expected.data(),expected.size());
        };
        if (!matches(@"playbackID",input.expectedAutoplayPlaybackID) ||
            !matches(@"contextURI",input.expectedContextURI) ||
            !matches(@"nextURI",input.incomingObservationTrack.uri) ||
            !matches(@"nextUID",input.incomingObservationTrack.uid)) return false;
    }
    NSString *sid = [identity[@"sessionID"] isKindOfClass:NSString.class] ? identity[@"sessionID"] : nil;
    NSString *uid = [identity[@"uid"] isKindOfClass:NSString.class] ? identity[@"uid"] : nil;
    NSString *uri = [identity[@"uri"] isKindOfClass:NSString.class] ? identity[@"uri"] : nil;
    NSData *sidBytes = [sid dataUsingEncoding:NSUTF8StringEncoding], *uriBytes = [uri dataUsingEncoding:NSUTF8StringEncoding], *uidBytes = [uid dataUsingEncoding:NSUTF8StringEncoding];
    return sidBytes && uriBytes && uidBytes && sidBytes.length == input.expectedSession.size() &&
        uriBytes.length == input.track.uri.size() && uidBytes.length == input.track.uid.size() &&
        !std::memcmp(sidBytes.bytes, input.expectedSession.data(), sidBytes.length) &&
        !std::memcmp(uriBytes.bytes, input.track.uri.data(), uriBytes.length) &&
        !std::memcmp(uidBytes.bytes, input.track.uid.data(), uidBytes.length);
#endif
}

bool delegateForwarderCodeMatches(const Image &image,uintptr_t method) {
    constexpr uint32_t code[4]={0xF9400400,0xF9400008,0xF9405104,0xD61F0080};
    if(!image.contains(method,sizeof(code),true))return false;
#if SG_NUP_INTEGRATION_TESTING
    extern bool testDelegateForwarderCodeMatches(uintptr_t,const uint32_t *,size_t);
    return testDelegateForwarderCodeMatches(method,code,4);
#else
    return !std::memcmp(reinterpret_cast<const void *>(method),code,sizeof(code));
#endif
}
uintptr_t delegateUpdateForTable(uintptr_t table,const Image &image) {
    if(table==image.address(kDelegate) || table==image.address(kIntentDelegate))return image.address(kDelegateUpdate);
    if(table==image.address(kDelegateBEE8))return image.address(kDelegateBEE8Update);
    return 0;
}

// Report ONLY already-read static identities after image-range validation; this
// adds no method loads/calls or next-owner access on an unsupported branch.
NSDictionary *ownerMismatch(const Image &image,const char *reason,NSString *tableKey,uintptr_t table,
                            NSString *methodKey=nil,uintptr_t method=0) {
    NSMutableDictionary *answer=[unavailable(@(reason)) mutableCopy];
    answer[@"onCoreThread"]=@YES;answer[@"unsupportedConcreteOwner"]=@YES;answer[@"nextOwnerRead"]=@NO;
    if(image.contains(table,sizeof(uintptr_t),false))
        answer[tableKey]=[NSString stringWithFormat:@"0x%llx",(unsigned long long)(table-image.base+kPreferredBase)];
    if(methodKey && image.contains(method,4,true))
        answer[methodKey]=[NSString stringWithFormat:@"0x%llx",(unsigned long long)(method-image.base+kPreferredBase)];
    return answer;
}

uintptr_t unwrapCalculator(uintptr_t table,uintptr_t entry) {
    return SGNativeCalculationScopeUnwrapCalculator(table,entry);
}
#include "CurrentRecipeRefreshCore.inc"

// Preconditions: Core scheduler, held native owner, exact UUID and both vtables.
// Separate from owner acquisition so the inactive no-access rule is testable.
NSDictionary *inspectVerifiedWrapper(const uint8_t *wrapper, const Image &image, const ProbeInput &input = ProbeInput{}) {
    uint8_t local = wrapper[0x3C8];
    // Match the native branch: inactive mode never accesses delegate+420.
    if (local != 1)
        return @{@"available": @YES, @"readOnly": @YES, @"onCoreThread": @YES,
                 @"localMode": @NO, @"localModeByte": @(local),
                 @"reason": @"inactive-local-delegate"};
    // These reads stay together on Core, without messages or callbacks in
    // between. The wrapper owns the active delegate; no shared_ptr field copy.
    uintptr_t delegate = 0, table = 0, update = 0;
    std::memcpy(&delegate, wrapper + 0x420, sizeof(delegate));
    if (!delegate) return unavailable(@"native-delegate-missing");
    std::memcpy(&table, reinterpret_cast<const void *>(delegate), sizeof(table));
    if (!image.contains(table, 0xA0 + sizeof(uintptr_t), false))
        return unavailable(@"delegate-vtable-not-native");
    std::memcpy(&update, reinterpret_cast<const void *>(table + 0xA0), sizeof(update));
    if (!image.contains(update, 4, true)) return unavailable(@"delegate-method-not-native");
    if (!delegateUpdateForTable(table,image) || update != delegateUpdateForTable(table,image)) {
        // Both addresses were ALREADY validated in this exact native image above.
        // Report only static image identities; never follow an unproved owner.
        return @{@"available":@NO,@"readOnly":@YES,@"onCoreThread":@YES,@"localMode":@YES,
            @"reason":@"delegate-forwarder-mismatch",@"unsupportedConcreteDelegate":@YES,@"nextOwnerRead":@NO,
            @"nativeUUID":@"FBCE22C1-7E1B-3E0D-9BE8-66FF9291943E",
            @"delegateVTable":[NSString stringWithFormat:@"0x%llx",(unsigned long long)(table-image.base+kPreferredBase)],
            @"updateContextTrack":[NSString stringWithFormat:@"0x%llx",(unsigned long long)(update-image.base+kPreferredBase)]};
    }
    //105AB77B4/base10603224C owns platform shared_ptr atdelegate+8;
    //1096F86C8 owns engine unique_ptr atplatform+250. Their exact vtables
    // precede every additional layout read, on Core with the root owner held.
    if(!delegateForwarderCodeMatches(image,update))return unavailable(@"delegate-forwarder-code-mismatch");
    uintptr_t platform = 0, platformTable = 0, platformUpdate = 0;
    uintptr_t visited[8]={};size_t wrapperDepth=0;uintptr_t owner=delegate;
    // All three exact constructors retain/move the child shared_ptr at+8. The original
    // held owner therefore keeps the full consecutive chain alive on Core.
    // Never treat another native vtable or matching-looking thunk as a wrapper.
    for(size_t depth=0;depth<8;++depth){
        if(!owner || owner%alignof(uintptr_t) || owner>UINTPTR_MAX-0x18)return unavailable(@"delegate-chain-owner-shape");
        visited[depth]=owner;wrapperDepth=depth+1;
        uintptr_t child=0;std::memcpy(&child,reinterpret_cast<const void *>(owner+8),sizeof(child));
        if(!child)return unavailable(@"platform-owner-missing");
        if(child%alignof(uintptr_t) || child>UINTPTR_MAX-0x18)return unavailable(@"delegate-chain-child-shape");
        for(size_t i=0;i<=depth;++i)if(child==visited[i])return unavailable(@"delegate-chain-cycle");
        uintptr_t childTable=0;std::memcpy(&childTable,reinterpret_cast<const void *>(child),sizeof(childTable));
        const uintptr_t expectedUpdate=delegateUpdateForTable(childTable,image);
        if(!expectedUpdate){platform=child;platformTable=childTable;break;}
        if(depth==7)return ownerMismatch(image,"delegate-chain-depth-limit",@"delegateVTable",childTable);
        if(!image.contains(childTable,0xA0+sizeof(uintptr_t),false))return unavailable(@"delegate-chain-vtable-not-native");
        uintptr_t childUpdate=0;std::memcpy(&childUpdate,reinterpret_cast<const void *>(childTable+0xA0),sizeof(childUpdate));
        if(childUpdate!=expectedUpdate || !image.contains(childUpdate,4,true) || !delegateForwarderCodeMatches(image,childUpdate))
            return ownerMismatch(image,"delegate-chain-forwarder-mismatch",@"delegateVTable",childTable,@"updateContextTrack",childUpdate);
        owner=child;
    }
    if(!platform)return unavailable(@"delegate-chain-depth-limit");
    if (platformTable != image.address(kPlatform)) return ownerMismatch(image,"platform-vtable-mismatch",@"platformVTable",platformTable);
    std::memcpy(&platformUpdate, reinterpret_cast<const void *>(platformTable + 0xA0), sizeof(platformUpdate));
    if (platformUpdate != image.address(kPlatformUpdate)) return ownerMismatch(image,"platform-update-mismatch",@"platformVTable",platformTable,@"platformUpdateContextTrack",platformUpdate);
    uintptr_t engine = 0, engineTable = 0, engineUpdate = 0;
    std::memcpy(&engine, reinterpret_cast<const void *>(platform + 0x250), sizeof(engine));
    if (!engine) return unavailable(@"engine-owner-missing");
    std::memcpy(&engineTable, reinterpret_cast<const void *>(engine), sizeof(engineTable));
    if (engineTable != image.address(kEngine)) return ownerMismatch(image,"engine-vtable-mismatch",@"engineVTable",engineTable);
    std::memcpy(&engineUpdate, reinterpret_cast<const void *>(engineTable + 0xA8), sizeof(engineUpdate));
    if (engineUpdate != image.address(kEngineUpdate)) return ownerMismatch(image,"engine-update-mismatch",@"engineVTable",engineTable,@"engineUpdateContextTrack",engineUpdate);
    // Constructor109734024 allocates0x70-byte owned storage atengine+1E0.
    // Getter10331A100 reads the current ContextSession shared_ptr atstorage+30.
    // Verify the concrete session before its known ID getter or cached-context lookup.
    uintptr_t storage = 0, session = 0, sessionTable = 0, sessionID = 0, sessionUpdate = 0;
    std::memcpy(&storage, reinterpret_cast<const void *>(engine + 0x1E0), sizeof(storage));
    if (!storage) return unavailable(@"session-storage-missing");
    std::memcpy(&session, reinterpret_cast<const void *>(storage + 0x30), sizeof(session));
    if (!session) return unavailable(@"current-context-session-missing");
    std::memcpy(&sessionTable, reinterpret_cast<const void *>(session), sizeof(sessionTable));
    if (!image.contains(sessionTable, 0x40 + sizeof(uintptr_t), false))
        return ownerMismatch(image,"session-vtable-not-native",@"currentContextSessionVTable",sessionTable);
    std::memcpy(&sessionID, reinterpret_cast<const void *>(sessionTable), sizeof(sessionID));
    std::memcpy(&sessionUpdate, reinterpret_cast<const void *>(sessionTable + 0x40), sizeof(sessionUpdate));
    const bool ownUpdateSlot = updateObserverInstalled.load() &&
        sessionUpdate == reinterpret_cast<uintptr_t>(&SGNativeUpdateForwarder) &&
        SGNativeUpdateOriginalTarget == image.address(kSessionUpdate);
    const uintptr_t nativeSessionUpdate = ownUpdateSlot ? SGNativeUpdateOriginalTarget : sessionUpdate;
    if (!image.contains(sessionID, 4, true) || !image.contains(nativeSessionUpdate, 4, true))
        return ownerMismatch(image,"session-method-not-native",@"currentContextSessionVTable",sessionTable,@"currentContextSessionUpdateTrack",nativeSessionUpdate);
    if (sessionTable != image.address(kSession) || sessionID != image.address(kSessionID) ||
        nativeSessionUpdate != image.address(kSessionUpdate)) return ownerMismatch(image,"session-implementation-mismatch",@"currentContextSessionVTable",sessionTable,@"currentContextSessionUpdateTrack",nativeSessionUpdate);
    if (input.hasTrack && !image.contains(image.address(kCatalogLookup), 4, true))
        return unavailable(@"catalog-lookup-not-native");
    NSMutableDictionary *answer = [@{@"available": @YES, @"readOnly": @YES, @"onCoreThread": @YES,
             @"localMode": @(local == 1), @"localModeByte": @(local),
             @"nativeUUID": @"FBCE22C1-7E1B-3E0D-9BE8-66FF9291943E",
             @"delegateVTable": [NSString stringWithFormat:@"0x%llx", (unsigned long long)(table - image.base + kPreferredBase)],
             @"delegateWrapperDepth":@(wrapperDepth),
             @"updateContextTrack": [NSString stringWithFormat:@"0x%llx", (unsigned long long)(update - image.base + kPreferredBase)],
             @"platformVTable": [NSString stringWithFormat:@"0x%llx", (unsigned long long)(platformTable - image.base + kPreferredBase)],
             @"platformUpdateContextTrack": [NSString stringWithFormat:@"0x%llx", (unsigned long long)(platformUpdate - image.base + kPreferredBase)],
             @"engineVTable": [NSString stringWithFormat:@"0x%llx", (unsigned long long)(engineTable - image.base + kPreferredBase)],
             @"engineUpdateContextTrack": [NSString stringWithFormat:@"0x%llx", (unsigned long long)(engineUpdate - image.base + kPreferredBase)],
             @"currentContextSessionVTable": [NSString stringWithFormat:@"0x%llx", (unsigned long long)(sessionTable - image.base + kPreferredBase)],
             @"currentContextSessionIDGetter": [NSString stringWithFormat:@"0x%llx", (unsigned long long)(sessionID - image.base + kPreferredBase)],
             @"currentContextSessionUpdateTrack": [NSString stringWithFormat:@"0x%llx", (unsigned long long)(nativeSessionUpdate - image.base + kPreferredBase)]} mutableCopy];
    MetadataGetter metadataGetter = nullptr;
    const uintptr_t getter = image.address(kMetadataGetter);
    if (input.hasSession && (input.contextFlags || (input.hasTrack && !input.track.uid.empty())) &&
        image.contains(getter, sizeof(kMetadataGetterPrologue), true) &&
        std::memcmp(reinterpret_cast<const void *>(getter), kMetadataGetterPrologue, sizeof(kMetadataGetterPrologue)) == 0)
        metadataGetter = reinterpret_cast<MetadataGetter>(getter);
    bool exactSource = false;
    appendCatalogProbe(answer, reinterpret_cast<const void *>(session), input,
                       reinterpret_cast<SessionIDGetter>(sessionID),
                       reinterpret_cast<CatalogLookup>(image.address(kCatalogLookup)), metadataGetter, &exactSource);
    if(input.currentRefreshJob){
        uintptr_t controller=0;
        if(!exactSource || ![answer[@"sessionMatches"]boolValue] ||
           ![answer[@"cachedContextFlags"][@"contextURIMatches"]boolValue] ||
           !SGAutoDJCurrentRefreshDiscoverHeldController(session,&controller))return unavailable(@"current-refresh-owner-or-source-mismatch");
        return currentRefreshOnCore(session,sessionTable,controller,image,input);
    }
    uintptr_t authority = 0, nodeRules = 0, observedAuthority = 0, controller = 0;
    appendPublisherProbe(answer, reinterpret_cast<const void *>(session), image, input, &authority, &nodeRules, &observedAuthority, exactSource, &controller);
#if !SG_NUP_INTEGRATION_TESTING
    if (!input.startCalculationScope && input.contextFlags && input.hasTrack &&
        [answer[@"sessionMatches"] boolValue]) {
        uintptr_t heldController=0;
        gate_occurrence_draft::CurrentIdentityBinding binding;
        binding.session=session;
        binding.sessionID=input.expectedSession.data();
        binding.sessionIDBytes=input.expectedSession.size();
        binding.expectedContextURI=input.expectedContextURI.data();
        binding.expectedContextURIBytes=input.expectedContextURI.size();
        binding.uri=input.track.uri.data();
        binding.uid=input.track.uid.data();
        binding.uidBytes=input.track.uid.size();
        binding.controlRevision=SGAutoDJControlEpochRead();
        if (SGAutoDJCurrentRefreshDiscoverHeldController(session,&heldController)) {
            binding.controller=heldController;
            if (gate_occurrence_draft::proveCurrentIdentity(binding,calculationScopeRead,SGAutoDJControlEpochRead).exact())
                answer[@"outgoingRouting"]=SGNativeOutgoingRoutingWitness(input.track.uri.c_str(),input.track.uid.c_str());
        }
    }
#endif
    const bool inspectUncataloguedCalculation = input.startCalculationScope && !exactSource &&
        input.hasIncomingObservationURI && !input.hasObservationURI;
    bool exactForwardWithoutCatalogue = false;
    bool observeExactQueueWithoutControllerCache = false;
    if (input.inspectFirstForward || inspectUncataloguedCalculation || input.observeUnboundControllerCache || input.refreshPublisher) {
        if (![answer[@"sessionMatches"] boolValue] || !metadataGetter ||
            !SGAutoDJCurrentRefreshDiscoverHeldController(session, &controller))
            return unavailable(@"first-forward-owner-or-metadata-getter-unverified");
        const auto &next = input.incomingObservationTrack;
        gate_occurrence_draft::Binding binding;
        binding.base = image.base;
        binding.session = session;
        binding.controller = controller;
        binding.nativeImageVerified = binding.onCore = binding.heldSessionVerified = true;
        binding.sessionID = input.expectedSession.data();
        binding.sessionIDBytes = input.expectedSession.size();
        binding.expectedContextURI = input.expectedContextURI.data();
        binding.expectedContextURIBytes = input.expectedContextURI.size();
        binding.uriA = input.track.uri.data();
        binding.uidA = input.track.uid.data();
        binding.uidABytes = input.track.uid.size();
        binding.uriB = next.uri.data();
        binding.uidB = next.uid.data();
        binding.uidBBytes = next.uid.size();
        binding.controlRevision = input.calculationControlRevision;
        uintptr_t row = 0;
        const auto proof = gate_occurrence_draft::proveFirstForward(
            binding, calculationScopeRead, SGAutoDJControlEpochRead, &row,
            input.observeUnboundControllerCache);
        NSMutableDictionary *observation = [@{
            @"exact": @(proof.exact()), @"dequeCount": @(proof.dequeCount),
            @"heldQueueExact": @(proof.exactHeldQueue()), @"controllerURIKnown": @(proof.controllerURIKnown),
            @"currentMatches": @(proof.currentURIMatches && proof.currentUIDMatches),
            @"contextMatches": @(proof.contextURIMatches),
            @"controllerMatches": @(proof.controllerURIMatches),
            @"incomingMatches": @(proof.incomingURIMatches && proof.incomingUIDMatches),
            @"controlStable": @(proof.controlStable)
        } mutableCopy];
        if (row) {
            const auto cached = sg_default_speed::CaptureCachedRecipePrecedence(controller, calculationScopeRead);
            observation[@"controllerRecipeKnown"] = @(cached.firstKnown && cached.secondKnown);
            observation[@"controllerHasRecipe"] = @((cached.firstKnown && !cached.firstEmpty) ||
                (cached.secondKnown && !cached.secondEmpty));
            const auto lookup = reinterpret_cast<CatalogLookup>(image.address(kCatalogLookup));
            const auto *catalogue = lookup(reinterpret_cast<const void *>(session + 0x1088), &next);
            const bool exactCatalogue = catalogue && catalogue->uri == next.uri && catalogue->uid == next.uid;
            const std::string recipeKey = "automix.auto_transition_recipe";
            const auto *forwardRecipe = metadataGetter(reinterpret_cast<const void *>(row + 0x30), &recipeKey);
            const std::string modeKey = "automix.mode";
            const auto *forwardMode = metadataGetter(reinterpret_cast<const void *>(row + 0x30), &modeKey);
            const std::string playerKey = "track_player";
            const auto *forwardPlayer = metadataGetter(reinterpret_cast<const void *>(row + 0x30), &playerKey);
            const auto *catalogueRecipe = exactCatalogue ?
                metadataGetter(reinterpret_cast<const uint8_t *>(catalogue) + 0x30, &recipeKey) : nullptr;
            if (SGAutoDJControlEpochRead() != binding.controlRevision)
                return unavailable(@"first-forward-control-revision-changed");
            observation[@"catalogueOccurrenceExact"] = @(exactCatalogue);
            observation[@"forwardRecipePresent"] = @(forwardRecipe && !forwardRecipe->empty());
            observation[@"forwardModePresent"] = @(forwardMode != nullptr);
            observation[@"forwardModeAuto"] = @(forwardMode && *forwardMode == "auto");
            observation[@"forwardPlayerPresent"] = @(forwardPlayer != nullptr);
            observation[@"forwardPlayerAudio"] = @(forwardPlayer && *forwardPlayer == "audio");
            observation[@"catalogueRecipePresent"] = @(catalogueRecipe && !catalogueRecipe->empty());
            observation[@"recipeMatchesCatalogue"] = @(forwardRecipe && catalogueRecipe &&
                forwardRecipe->size() <= 65536 && *forwardRecipe == *catalogueRecipe);
        }
        answer[@"firstForward"] = observation;
        observeExactQueueWithoutControllerCache = input.observeUnboundControllerCache && proof.exactHeldQueue();
        if (inspectUncataloguedCalculation && proof.exact()) {
            // Diagnostic only. The loaded CURRENT and the upcoming first row
            // have their own exact Core identities even when catalogue lookup
            // has no current record. The publishing path still requires its
            // original independent authority and full-map checks.
            appendCachedContextFlags(answer, reinterpret_cast<const void *>(session), input, metadataGetter);
            appendControllerFlags(answer, controller, image);
            exactForwardWithoutCatalogue = true;
        }
    }
    if(input.startCalculationScope){
        if(input.calculationScopeEpoch!=calculationScopeEpoch.load(std::memory_order_acquire))return unavailable(@"calculation-scope-start-cancelled");
        const bool exactControllerScope = (exactSource || exactForwardWithoutCatalogue) &&
            [answer[@"cachedContextFlags"][@"contextURIMatches"] boolValue] &&
            [answer[@"cachedControllerFlags"][@"available"] boolValue];
        if(!controller || ![answer[@"sessionMatches"] boolValue] ||
           (!exactControllerScope && !observeExactQueueWithoutControllerCache)) {
            NSMutableDictionary *failure = [unavailable(@"calculation-scope-owner-or-source-mismatch") mutableCopy];
            if(answer[@"firstForward"]) failure[@"firstForward"] = answer[@"firstForward"];
            return failure;
        }
        if(!image.contains(sessionTable,0xC8,false))return unavailable(@"calculation-scope-session-vtable-range-mismatch");
        const uintptr_t offsets[2]={0xB8,0xC0},entries[2]={0x1082FFD3C,0x100E5AA7C};
        const uint32_t words[2][3]={{0x91006000,0xD65F03C0,0},{0x52821108,0x8B080000,0xD65F03C0}};
        const size_t sizes[2]={8,12};
        for(size_t i=0;i<2;++i){uintptr_t entry=0;std::memcpy(&entry,reinterpret_cast<const void *>(sessionTable+offsets[i]),8);
            if(entry!=image.address(entries[i]) || !image.contains(entry,sizes[i],true) ||
               std::memcmp(reinterpret_cast<const void *>(entry),words[i],sizes[i]))return unavailable(@"calculation-scope-state-layout-mismatch");}
        if(session>UINTPTR_MAX-0x1CB0)return unavailable(@"calculation-scope-session-range-mismatch");
        uint8_t currentPresence=0;std::memcpy(&currentPresence,reinterpret_cast<const void *>(session+0x948),1);
        NSMutableDictionary *live=[@{@"available":@NO,@"sourceMatchesInput":@NO} mutableCopy];
        answer[@"liveCurrentMetadata"]=live;
        // Calculator 0x102866840 reads these three boolean bytes from the
        // held PlaybackState view. This snapshot precedes the native callback.
        uint8_t flags[3]={};
        if(calculationScopeRead(session+0x18+0x9B8,flags,sizeof(flags)) &&
           flags[0]<=1 && flags[1]<=1 && flags[2]<=1){
            answer[@"calculatorPlaybackFlags"]=@{
                @"stateOffset9B8":@(flags[0]==1),
                @"stateOffset9B9":@(flags[1]==1),
                @"stateOffset9BA":@(flags[2]==1)
            };
        }
        if(exactControllerScope){
            uint8_t calculationPolicy=0;
            if(calculationScopeRead(controller+0x6A9,&calculationPolicy,1)&&calculationPolicy<=1)
                answer[@"calculatorControllerPolicy6A9"]=@(calculationPolicy==1);
        }
        if(currentPresence==1 && metadataGetter){
            const auto *current=reinterpret_cast<const NativeContextTrack *>(session+0x4D8);
            const bool matches=current->uri.size()<=1024 && current->uid.size()<=1024 &&
                current->uri==input.track.uri && current->uid==input.track.uid;
            live[@"sourceMatchesInput"]=@(matches);
            if(matches){
                const std::string recipeKey="automix.auto_transition_recipe",modeKey="automix.mode",speedKey="item.speed";
                const auto *map=reinterpret_cast<const uint8_t *>(current)+0x30;
                const std::string *recipe=metadataGetter(map,&recipeKey),*mode=metadataGetter(map,&modeKey),*speed=metadataGetter(map,&speedKey);
                const NativeContextTrack *catalogue=reinterpret_cast<CatalogLookup>(image.address(kCatalogLookup))(
                    reinterpret_cast<const void *>(session+0x1088),&input.track);
                const std::string *catalogueRecipe=(catalogue && catalogue->uri==input.track.uri && catalogue->uid==input.track.uid)?
                    metadataGetter(reinterpret_cast<const uint8_t *>(catalogue)+0x30,&recipeKey):nullptr;
                const bool recipeKnown=!recipe || recipe->size()<=65536;
                live[@"available"]=@YES;live[@"recipeKnown"]=@(recipeKnown);
                live[@"recipePresent"]=@(recipeKnown && recipe && !recipe->empty());
                live[@"recipeMatchesCatalogue"]=@(recipeKnown && recipe && catalogueRecipe && catalogueRecipe->size()<=65536 && *recipe==*catalogueRecipe);
                live[@"modeAuto"]=@(mode && *mode=="auto");live[@"modeNone"]=@(mode && *mode=="none");live[@"modeMixed"]=@(mode && *mode=="mixed");
                live[@"speedRawEmpty"]=@(!speed || speed->empty());
            }
        }
        const NativeContextTrack &observation=input.hasObservationURI?input.observationTrack:input.track;
        if(input.hasObservationURI){
            const NativeContextTrack *record=reinterpret_cast<CatalogLookup>(image.address(kCatalogLookup))(
                reinterpret_cast<const void *>(session+0x1088),&observation);
            if(!record || record->uri!=observation.uri || record->uid!=observation.uid)return unavailable(@"calculation-scope-observation-record-mismatch");
        }
        uint8_t incomingIdentitySource=0;
        NSDictionary *incomingFirstForwardProof=nil;
        gate_occurrence_draft::Binding gate;
        if(input.hasIncomingObservationURI){
            const auto &incoming=input.incomingObservationTrack;
            const NativeContextTrack *record=reinterpret_cast<CatalogLookup>(image.address(kCatalogLookup))(
                reinterpret_cast<const void *>(session+0x1088),&incoming);
            const bool exactCatalogue=record&&record->uri==incoming.uri&&record->uid==incoming.uid;
            incomingIdentitySource=exactCatalogue?1:2;
            if(!exactCatalogue){
                // The caller-supplied pair is only a target to compare. If the
                // context catalogue omits a queued occurrence, bind it to the
                // actual first forward record from this held Core session.
                gate_occurrence_draft::Binding candidate;candidate.base=image.base;candidate.session=session;candidate.controller=controller;
                candidate.nativeImageVerified=true;candidate.onCore=true;candidate.heldSessionVerified=true;
                candidate.sessionID=input.expectedSession.data();candidate.sessionIDBytes=input.expectedSession.size();
                candidate.expectedContextURI=input.expectedContextURI.data();candidate.expectedContextURIBytes=input.expectedContextURI.size();
                candidate.uriA=observation.uri.data();candidate.uidA=observation.uid.data();candidate.uidABytes=observation.uid.size();
                candidate.uriB=incoming.uri.data();candidate.uidB=incoming.uid.data();candidate.uidBBytes=incoming.uid.size();
                candidate.controlRevision=input.calculationControlRevision;
                const auto proof=gate_occurrence_draft::proveFirstForward(candidate,calculationScopeRead,SGAutoDJControlEpochRead,
                    nullptr,input.observeUnboundControllerCache);
                incomingFirstForwardProof=@{@"exact":@(proof.exact()),@"controlStable":@(proof.controlStable),
                    @"sessionIDKnown":@(proof.sessionIDKnown),@"sessionIDMatches":@(proof.sessionIDMatches),
                    @"contextURIKnown":@(proof.contextURIKnown),@"contextURIMatches":@(proof.contextURIMatches),
                    @"currentPresenceKnown":@(proof.currentPresenceKnown),@"currentPresent":@(proof.currentPresent),
                    @"currentURIKnown":@(proof.currentURIKnown),@"currentURIMatches":@(proof.currentURIMatches),
                    @"currentUIDKnown":@(proof.currentUIDKnown),@"currentUIDMatches":@(proof.currentUIDMatches),
                    @"controllerURIKnown":@(proof.controllerURIKnown),@"controllerURIMatches":@(proof.controllerURIMatches),
                    @"incomingURIKnown":@(proof.incomingURIKnown),@"incomingURIMatches":@(proof.incomingURIMatches),
                    @"incomingUIDKnown":@(proof.incomingUIDKnown),@"incomingUIDMatches":@(proof.incomingUIDMatches),
                    @"incomingRemovedKnown":@(proof.incomingRemovedKnown),@"incomingRemoved":@(proof.incomingRemoved),
                    @"incomingBlockedKnown":@(proof.incomingBlockedKnown),@"incomingBlocked":@(proof.incomingBlocked),
                    @"dequeCount":@(proof.dequeCount),@"reads":@(proof.reads)};
                if(!proof.exact()&&!(input.observeUnboundControllerCache&&proof.exactHeldQueue())){
                    NSMutableDictionary *failure=[unavailable(@"calculation-scope-incoming-first-forward-proof-mismatch") mutableCopy];
                    failure[@"incomingFirstForwardProof"]=incomingFirstForwardProof;
                    failure[@"incomingIdentitySource"]=@"held-first-forward-deque";
                    return failure;
                }
            }
        }
        uintptr_t refreshPublisherOwner=0,refreshPublisherEntry=0;
        PublisherSourceProjection modeProjection,modeRollback;
        uintptr_t originalSource=0,originalC0=0;
        uint32_t originalGeneralModeTag=0;
        if(input.refreshPublisher){
            NSDictionary *forward=answer[@"firstForward"],*contextFlags=answer[@"cachedContextFlags"];
            NSDictionary *controllerFlags=answer[@"cachedControllerFlags"];
            const bool exactForward=[forward[@"exact"]isEqual:@YES];
            const bool recipeKnown=[forward[@"controllerRecipeKnown"]isEqual:@YES];
            const bool noRecipe=[forward[@"controllerHasRecipe"]isEqual:@NO];
            const bool contextAuto=[contextFlags[@"modeAuto"]isEqual:@YES];
            const bool contextTracks=[contextFlags[@"modeOnTracksTrue"]isEqual:@YES];
            const bool contextAutoplay=[contextFlags[@"autoplayAdmissionMetadataState"]isEqual:@"true"];
            const bool automixSetting=[controllerFlags[@"automixSetting"]isEqual:@YES];
            const bool controllerAutoplay=[controllerFlags[@"rawAutoplayAdmissionFlag"]isEqual:@YES];
            if(!exactForward||!recipeKnown||!noRecipe||!contextAuto||!contextTracks||
               !contextAutoplay||!automixSetting||!controllerAutoplay){
                NSMutableDictionary *failure=[unavailable(@"publisher-refresh-exact-pair-or-native-admission-unverified") mutableCopy];
                failure[@"publisherRefreshAdmission"]=@{
                    @"exactForward":@(exactForward), @"controllerRecipeKnown":@(recipeKnown),
                    @"controllerRecipeAbsent":@(recipeKnown&&noRecipe), @"contextAuto":@(contextAuto),
                    @"contextTracks":@(contextTracks), @"contextAutoplay":@(contextAutoplay),
                    @"automixSetting":@(automixSetting), @"controllerAutoplay":@(controllerAutoplay)
                };
                return failure;
            }
            uintptr_t table=0;
            constexpr uint32_t prologue[]={0xD10503FF,0xA90F67FA,0xA9105FF8,0xA91157F6,0xA9124FF4,0xA9137BFD,0x9104C3FD};
            constexpr uint32_t viewAndCall[]={0xF94003E8,0x9136E109,0x9113010A,0xA902ABE9,0xB9003BF9,0x9137A108,0xA9042BE8,0xB90053FF,0x95BB8C0A,0xF9401D08,0x910003E1,0xD63F0100,0x910042C0};
            const uintptr_t call=image.address(0x102C01AA0);
            if(!calculationScopeRead(session+0x2580,&refreshPublisherOwner,8)||refreshPublisherOwner%8||
               !calculationScopeRead(refreshPublisherOwner,&table,8)||table!=image.address(kPublisherPipeline)||
               !image.contains(table,0x40,false)||!calculationScopeRead(table+0x38,&refreshPublisherEntry,8)||
               refreshPublisherEntry!=image.address(0x102C019FC)||!image.contains(refreshPublisherEntry,sizeof(prologue),true)||
               !image.contains(call,sizeof(viewAndCall),true)||
               std::memcmp(reinterpret_cast<const void *>(refreshPublisherEntry),prologue,sizeof(prologue))||
               std::memcmp(reinterpret_cast<const void *>(call),viewAndCall,sizeof(viewAndCall)))
                return unavailable(@"publisher-refresh-native-view-builder-unverified");
            if(input.projectCurrentMode){
                NSDictionary *generalMode=controllerFlags[@"generalMode"];
                const bool generalUnset=[generalMode[@"unset"]isEqual:@YES];
                const bool generalAuto=[generalMode[@"auto"]isEqual:@YES];
                if(input.expectedContextURI.compare(0,14,"spotify:track:")||
                   (!generalUnset&&!generalAuto)||
                   ![controllerFlags[@"fadeInMode"][@"unset"]isEqual:@YES]||
                   ![controllerFlags[@"fadeOutMode"][@"unset"]isEqual:@YES]) {
                    NSMutableDictionary *refusal=[unavailable(@"publisher-current-mode-baseline-unverified") mutableCopy];
                    refusal[@"currentModeBaseline"]=@{
                        @"trackContext":@(input.expectedContextURI.compare(0,14,"spotify:track:")==0),
                        @"general":controllerFlags[@"generalMode"]?:@{},
                        @"fadeIn":controllerFlags[@"fadeInMode"]?:@{},
                        @"fadeOut":controllerFlags[@"fadeOutMode"]?:@{}
                    };
                    return [refusal copy];
                }
                originalSource=session+0x4D8;
                originalC0=image.address(0x102200B14);
                try {
                    const std::string recipe=input.projectCurrentRecipe?input.experimentalGateRecipe:std::string();
                    const std::string modeKey="automix.mode";
                    const auto *sourceMode=metadataGetter(reinterpret_cast<const void *>(originalSource+0x30),&modeKey);
                    if(generalAuto&&(!sourceMode||*sourceMode!="auto"))
                        return unavailable(@"publisher-current-mode-auto-baseline-source-unverified");
                    originalGeneralModeTag=generalAuto?15:0;
                    if(NSString *failure=buildPublisherSourceProjection(image,originalSource,metadataGetter,true,recipe,modeProjection))
                        return unavailable(failure);
                    if(generalUnset&&sourceMode)
                        if(NSString *failure=buildPublisherSourceProjection(image,originalSource,metadataGetter,false,{},modeRollback))
                            return unavailable(failure);
                } catch (...) {return unavailable(@"publisher-current-mode-projection-failed");}
            }
        }
        if(!SGNativeCalculationScopeInstallOnCore(image.base,controller,true,true))return unavailable(@(SGNativeCalculationScopeInstallerReason()));
        if(input.calculationScopeEpoch!=calculationScopeEpoch.load(std::memory_order_acquire))return unavailable(@"calculation-scope-start-cancelled");
        if(SGAutoDJControlEpochRead()!=input.calculationControlRevision)return unavailable(@"calculation-scope-control-epoch-changed-before-arm");
        calculationScopeImageBase.store(image.base,std::memory_order_release);
        sg_calculation_scope::Proof proof;proof.base=image.base;proof.session=session;proof.controller=controller;
        std::memcpy(proof.uuid,kUUID,16);proof.nativeImageVerified=true;proof.onCore=true;proof.sessionOwnerHeld=true;
        proof.sessionIDMatches=true;proof.uniqueControllerChild=true;
        calculationScopeRecordedEpoch.store(0,std::memory_order_release);
        if(!SGNativeCalculationScopeArmOnCore(proof,observation.uri.data(),observation.uri.size(),observation.uid.data(),observation.uid.size(),calculationScopeRead))return unavailable(@"calculation-scope-arm-rejected");
        if(input.hasIncomingObservationURI){
            if(SGAutoDJControlEpochRead()!=input.calculationControlRevision){
                stopCalculationRecorders();return unavailable(@"calculation-scope-control-epoch-changed-before-gate-arm");}
            gate.base=image.base;gate.session=session;gate.controller=controller;
            gate.nativeImageVerified=true;gate.onCore=true;gate.heldSessionVerified=true;
            gate.sessionID=input.expectedSession.data();gate.sessionIDBytes=input.expectedSession.size();
            gate.expectedContextURI=input.expectedContextURI.data();gate.expectedContextURIBytes=input.expectedContextURI.size();
            gate.uriA=observation.uri.data();gate.uidA=observation.uid.data();gate.uidABytes=observation.uid.size();
            gate.uriB=input.incomingObservationTrack.uri.data();gate.uidB=input.incomingObservationTrack.uid.data();gate.uidBBytes=input.incomingObservationTrack.uid.size();
            if(!input.forwardObservationTrack.uri.empty()){
                gate.uriC=input.forwardObservationTrack.uri.data();
                gate.uidC=input.forwardObservationTrack.uid.data();
                gate.uidCBytes=input.forwardObservationTrack.uid.size();
            }
            if(!input.promotedForwardTrack.uri.empty()){
                gate.uriD=input.promotedForwardTrack.uri.data();
                gate.uidD=input.promotedForwardTrack.uid.data();
                gate.uidDBytes=input.promotedForwardTrack.uid.size();
            }
            gate.controlRevision=input.calculationControlRevision;
            if(!gate.controlRevision ||
               !SGNativeRecipeGateOccurrenceArmOnCore(gate,calculationScopeRead,SGAutoDJControlEpochRead,
                    input.experimentalGateRecipe,input.projectCurrentRecipe)){
                stopCalculationRecorders();return unavailable(@"gate-occurrence-arm-rejected");}
            gateOccurrenceIdentitySource.store(incomingIdentitySource,std::memory_order_release);
            gateOccurrenceRecordedEpoch.store(input.calculationScopeEpoch,std::memory_order_release);
        }
        calculationScopeRecordedEpoch.store(input.calculationScopeEpoch,std::memory_order_release);
        if(input.calculationScopeEpoch!=calculationScopeEpoch.load(std::memory_order_acquire)){
            stopCalculationRecorders();return unavailable(@"calculation-scope-start-cancelled");}
        if(refreshPublisherEntry){
            // This native publisher constructs the per-controller temporary
            // view itself. The verified callback takes these two borrowed
            // references and runs synchronously while the Core owner is held.
            if(SGAutoDJControlEpochRead()!=input.calculationControlRevision||
               NSProcessInfo.processInfo.systemUptime>=input.publisherRefreshDeadline){
                stopCalculationRecorders();
                return unavailable(@"publisher-refresh-control-or-deadline-changed");
            }
#if !SG_NUP_INTEGRATION_TESTING
            if (input.reapplyCurrentContext)
                answer[@"outgoingRoutingBeforeReplay"]=SGNativeOutgoingRoutingWitness(input.track.uri.c_str(),input.track.uid.c_str());
#endif
            struct BorrowedPlaybackView { const void *state; const void *context; };
            static_assert(sizeof(BorrowedPlaybackView)==0x10,"borrowed publisher view ABI");
            const BorrowedPlaybackView view{reinterpret_cast<const void *>(session+0x18),
                                           reinterpret_cast<const void *>(session+0x1088)};
            using RefreshPublisher = void(*)(void *,const BorrowedPlaybackView *);
            using SourceCache = uint64_t(*)(void *,const void *,const void *,const void *);
            auto *heldController=reinterpret_cast<void *>(controller);
            const auto cacheSource=reinterpret_cast<SourceCache>(originalC0);
            const auto heldFade=[&](NSDictionary<NSString *, NSData *> *__strong *incomingFade = nullptr) -> NSDictionary * {
                uintptr_t row=0;
                if(!gate_occurrence_draft::proveFirstForward(gate,calculationScopeRead,
                       SGAutoDJControlEpochRead,&row).exact() || !row || !originalSource)
                    return @{@"pairBound":@NO};
                NSMutableDictionary *timing=[@{@"pairBound":@YES} mutableCopy];
                timing[@"outgoingCueMs"]=heldFadeMilliseconds(metadataGetter,originalSource,"audio.fade_out_start_time");
                timing[@"incomingEntryMs"]=heldFadeMilliseconds(metadataGetter,row,"audio.fade_in_start_time");
                timing[@"incomingOverlapMs"]=heldFadeMilliseconds(metadataGetter,row,"audio.fade_overlap");
                if(input.parseHeldAudioMetadata){
                    timing[@"parsedCurrent"]=parseHeldAudioMetadata(image,originalSource);
                    timing[@"parsedIncoming"]=parseHeldAudioMetadata(image,row);
                }
#if !SG_NUP_INTEGRATION_TESTING
                if(incomingFade&&input.projectPendingProviderTiming)
                    *incomingFade=SGNativePendingIncomingFadeSnapshot(row);
#else
                (void)incomingFade;
#endif
                if(SGAutoDJControlEpochRead()!=gate.controlRevision)return @{@"pairBound":@NO};
                return [timing copy];
            };
            bool invoked=false,returned=false,cacheAttempted=false,projectedModeRead=false,cacheRestored=false;
            bool projectedRecipeRead=false;
            NSDictionary<NSString *, NSData *> *incomingFadeBefore=nil,*incomingFadeAfter=nil;
            try {
                if(input.reapplyCurrentContext)answer[@"heldFadeBeforeContextReplay"]=heldFade(&incomingFadeBefore);
                if(modeProjection.live){
                    cacheAttempted=true;
                    cacheSource(heldController,nullptr,nullptr,modeProjection.source);
                    uint32_t tag=0;
                    projectedModeRead=calculationScopeRead(controller+0x508,&tag,4)&&tag==15;
                    if(input.projectCurrentRecipe)
                        projectedRecipeRead=publisherCachedRecipeMatches(controller,input.experimentalGateRecipe);
                    uint8_t calculationPolicy=0;
                    if(calculationScopeRead(controller+0x6A9,&calculationPolicy,1)&&calculationPolicy<=1)
                        answer[@"projectedCalculatorControllerPolicy6A9"]=@(calculationPolicy==1);
                }
                if((!cacheAttempted||projectedModeRead)&&(!input.projectCurrentRecipe||projectedRecipeRead)&&
                   SGAutoDJControlEpochRead()==input.calculationControlRevision){
                    if(input.reapplyCurrentContext){
#if !SG_NUP_INTEGRATION_TESTING
                        const auto string=[](const std::string &value) {
                            return [[NSString alloc]initWithBytes:value.data() length:value.size() encoding:NSUTF8StringEncoding];
                        };
                        NSDictionary *replay=SGAutoDJParentContextReapplyRunHeldCore(reinterpret_cast<uintptr_t>(wrapper),session,
                            @{@"action":@"reapply-current",@"controlRevision":@(input.calculationControlRevision),
                              @"sessionID":string(input.expectedSession),@"contextURI":string(input.expectedContextURI),
                              @"currentURI":string(input.track.uri),@"currentUID":string(input.track.uid),
                              @"nextURI":string(input.incomingObservationTrack.uri),@"nextUID":string(input.incomingObservationTrack.uid)});
                        answer[@"contextReplay"]=replay;
                        invoked=[replay[@"invoked"]boolValue];
                        returned=[replay[@"nativeReturnObserved"]boolValue];
                        answer[@"heldFadeBeforeCacheRestoration"]=heldFade();
#endif
                    }else{
                        invoked=true;
                        reinterpret_cast<RefreshPublisher>(refreshPublisherEntry)(reinterpret_cast<void *>(refreshPublisherOwner),&view);
                        returned=true;
                    }
                }
            }
            catch (...) { }
            if(cacheAttempted){
                // Restore the original source cache only while its exact
                // native playback occurrence is still present on this Core.
                gate_occurrence_draft::CurrentIdentityBinding identityBinding;
                identityBinding.session=session;identityBinding.controller=controller;
                identityBinding.sessionID=input.expectedSession.data();identityBinding.sessionIDBytes=input.expectedSession.size();
                identityBinding.expectedContextURI=input.expectedContextURI.data();identityBinding.expectedContextURIBytes=input.expectedContextURI.size();
                identityBinding.uri=input.track.uri.data();identityBinding.uid=input.track.uid.data();identityBinding.uidBytes=input.track.uid.size();
                identityBinding.controlRevision=SGAutoDJControlEpochRead();
                if(gate_occurrence_draft::proveCurrentIdentity(identityBinding,calculationScopeRead,SGAutoDJControlEpochRead).exact()){
                    try {
                        cacheSource(heldController,nullptr,nullptr,modeRollback.live?
                                    modeRollback.source:reinterpret_cast<const void *>(originalSource));
                        uint32_t tags[3]={};
                        const auto recipes=sg_default_speed::CaptureCachedRecipePrecedence(controller,calculationScopeRead);
                        cacheRestored=calculationScopeRead(controller+0x508,&tags[0],4)&&
                            calculationScopeRead(controller+0x570,&tags[1],4)&&calculationScopeRead(controller+0x5D8,&tags[2],4)&&
                            tags[0]==originalGeneralModeTag&&tags[1]==0&&tags[2]==0&&recipes.knownBothEmpty;
                    } catch (...) { }
                }
                answer[@"projectedCurrentModeRead"]=@(projectedModeRead);
                answer[@"projectedCurrentModeRestored"]=@(cacheRestored);
                if(input.projectCurrentRecipe)answer[@"projectedCurrentRecipeRead"]=@(projectedRecipeRead);
            }
            if(input.reapplyCurrentContext)answer[@"heldFadeAfterCacheRestoration"]=heldFade(&incomingFadeAfter);
#if !SG_NUP_INTEGRATION_TESTING
            if (input.reapplyCurrentContext)
                answer[@"outgoingRoutingAfterReplay"]=SGNativeOutgoingRoutingWitness(input.track.uri.c_str(),input.track.uid.c_str());
            if(input.projectPendingProviderTiming){
                NSDictionary *before=answer[@"heldFadeBeforeContextReplay"][@"parsedIncoming"];
                NSDictionary *after=answer[@"heldFadeAfterCacheRestoration"][@"parsedIncoming"];
                NSNumber *baseline=before[@"incomingEntryMs"],*entry=after[@"incomingEntryMs"],*duration=after[@"incomingDurationMs"];
                NSString *reason=@"pending-provider-exact-incoming-fade-unverified";
                if(cacheRestored&&returned&&[answer[@"heldFadeBeforeContextReplay"][@"pairBound"] isEqual:@YES]&&
                   [answer[@"heldFadeAfterCacheRestoration"][@"pairBound"] isEqual:@YES]&&
                   [before[@"parsed"] isEqual:@YES]&&[after[@"parsed"] isEqual:@YES]&&
                   [baseline isKindOfClass:NSNumber.class]&&[entry isKindOfClass:NSNumber.class]&&
                   [duration isKindOfClass:NSNumber.class]&&entry.intValue<=1800000&&
                   duration.intValue>=250&&duration.intValue<=32000){
                    reason=SGNativePendingProviderArm(input.calculationControlRevision,input.track.uri.c_str(),
                        input.track.uid.c_str(),input.incomingObservationTrack.uri.c_str(),input.incomingObservationTrack.uid.c_str(),
                        incomingFadeBefore,incomingFadeAfter);
                }
                NSMutableSet<NSString *> *changed=[NSMutableSet setWithArray:incomingFadeBefore.allKeys?:@[]];
                [changed addObjectsFromArray:incomingFadeAfter.allKeys?:@[]];
                NSMutableArray<NSString *> *changedFields=[NSMutableArray array];
                for(NSString *key in changed)
                    if(![incomingFadeBefore[key] isEqual:incomingFadeAfter[key]])[changedFields addObject:key];
                [changedFields sortUsingSelector:@selector(compare:)];
                answer[@"pendingProviderTiming"]=@{@"armed":@(reason==nil),@"reason":reason?:@"exact-held-pair",
                    @"changedIncomingFadeFields":changedFields};
                if (input.applyOutgoingTrackInfo && !reason &&
                    NSProcessInfo.processInfo.systemUptime<input.publisherRefreshDeadline &&
                    gate_occurrence_draft::proveFirstForward(gate,calculationScopeRead,
                        SGAutoDJControlEpochRead,nullptr).exact()) {
                    NSDictionary *current=answer[@"heldFadeAfterCacheRestoration"][@"parsedCurrent"];
                    NSNumber *cue=current[@"outgoingCueMs"],*length=current[@"outgoingDurationMs"];
                    // Spotify's effective playback duration can end before
                    // the source-clock fade cue. Bounds must use the duration
                    // of the exact held source, in the same units as the cue.
                    const uint64_t sourceDuration=input.outgoingSourceDurationMs;
                    if ([current[@"parsed"] isEqual:@YES] && cue && length &&
                        input.outgoingPositionSeconds>=0 &&
                        cue.doubleValue>(input.outgoingPositionSeconds+8)*1000 &&
                        cue.unsignedLongLongValue+length.unsignedLongLongValue<=sourceDuration)
                        answer[@"outgoingTrackInfo"]=SGNativeApplyOutgoingTrackInfo(input.calculationControlRevision,
                            input.track.uri.c_str(),input.track.uid.c_str(),originalSource,cue.intValue,length.intValue);
                    else answer[@"outgoingTrackInfo"]=@{@"reason":@"outgoing-cue-outside-safe-window",
                        @"positionSeconds":@(input.outgoingPositionSeconds),@"sourceDurationMs":@(sourceDuration)};
                }
                if (input.applyOutgoingTrackInfo &&
                    (![answer[@"outgoingTrackInfo"][@"trackInfoMatches"] isEqual:@YES] ||
                     ![answer[@"outgoingTrackInfo"][@"attacherMatches"] isEqual:@YES]))
                    SGNativePendingProviderStop();
            }
#endif
            stopCalculationRecorders();
            answer[@"publisherRefreshInvoked"]=@(invoked);
            answer[@"publisherRefreshReturned"]=@(returned);
            answer[@"readOnly"]=@NO;
            answer[@"rendererVerified"]=@NO;
        }
        answer[@"calculationScope"]=calculationScopeStatus();
        answer[@"experimentalRecipeRequested"]=@(!input.experimentalGateRecipe.empty());
        answer[@"observationWithoutBoundControllerCache"]=@(observeExactQueueWithoutControllerCache&&!exactControllerScope);
        if(input.hasIncomingObservationURI){
            answer[@"incomingIdentitySource"]=incomingIdentitySource==1?@"held-context-catalogue":@"held-first-forward-deque";
            if(incomingFirstForwardProof)answer[@"incomingFirstForwardProof"]=incomingFirstForwardProof;
        }
        answer[@"observationTargetIsCurrent"]=@(!input.hasObservationURI ||
            (observation.uri==input.track.uri && observation.uid==input.track.uid));
    }
    if (input.startUpdateObserver) {
        if (!input.hasSession || !input.hasTrack || input.track.uid.empty() || ![answer[@"sessionMatches"] boolValue])
            return unavailable(@"update-probe-session-mismatch");
        if (!exactSource)
            return unavailable(@"update-probe-source-record-mismatch");
        const uintptr_t textEnd = image.executableTextEnd();
        if (!textEnd) return unavailable(@"update-probe-executable-text-range-mismatch");
        if (!authority || !nodeRules) return unavailable(@"update-probe-authority-owner-unverified");
        uintptr_t publisher = 0;
        std::memcpy(&publisher, reinterpret_cast<const void *>(session + 0x2580), sizeof(publisher));
        if (!installNodeRulesUpdateObserver(image, nodeRules)) return unavailable(@"update-probe-node-rules-slot-or-prologue-mismatch");
        if (!installAuthorityUpdateObserver(image, authority)) return unavailable(@"update-probe-authority-slot-or-prologue-mismatch");
        if (!installContextUpdateObserver(image, sessionTable)) return unavailable(@"update-probe-context-slot-or-prologue-mismatch");
        if (!installPublisherObserver(image, publisher)) return unavailable(@"update-probe-publisher-slot-or-prologue-mismatch");
        if (!installUpdateObserver(image, sessionTable)) return unavailable(@"update-probe-slot-or-prologue-mismatch");
        NSString *failure = nil;
        NSString *uri = [[NSString alloc] initWithBytes:input.track.uri.data() length:input.track.uri.size() encoding:NSUTF8StringEncoding];
        NSString *uid = [[NSString alloc] initWithBytes:input.track.uid.data() length:input.track.uid.size() encoding:NSUTF8StringEncoding];
        if (!SGNativeUpdateProbeArmWithNodeRulesOnCore(reinterpret_cast<const void *>(session),
                reinterpret_cast<const void *>(publisher), reinterpret_cast<const void *>(authority), reinterpret_cast<const void *>(nodeRules), uri, uid, image.base, textEnd, YES, &failure)) {
            SGNativeUpdateProbeStop(); return unavailable(failure ?: @"update-probe-arm-failed");
        }
        if (input.materialized) {
            // Exact state getter proves inline state+18; no pointer is loaded from that field.
            const uint32_t stateGetterCode[2] = {0x91006000, 0xD65F03C0};
            uintptr_t stateGetter = 0;
            std::memcpy(&stateGetter, reinterpret_cast<const void *>(sessionTable + 0xB8), 8);
            if (stateGetter != image.address(0x1082FFD3C) || !image.contains(stateGetter, sizeof(stateGetterCode), true) ||
                std::memcmp(reinterpret_cast<const void *>(stateGetter), stateGetterCode, sizeof(stateGetterCode)) ||
                session > UINTPTR_MAX - 0xE78) return unavailable(@"materialized-state-layout-mismatch");
            const std::string &key = *reinterpret_cast<const std::string *>(session + 0xE60);
            const std::string &contextURI = *reinterpret_cast<const std::string *>(session + 0x1088);
            if (key.empty() || key.size() > 1024 || contextURI != input.contextURI)
                return unavailable(@"materialized-context-binding-mismatch");
            uintptr_t middle = 0;
            NSMutableDictionary *inventory = [NSMutableDictionary dictionary];
            appendAuthorityDelegateChain(inventory, observedAuthority, image, &middle);
            if (!middle) return unavailable(@"materialized-middle-not-uniquely-verified");
            NSString *(^string)(const std::string &) = ^NSString *(const std::string &value) {
                return [[NSString alloc] initWithBytes:value.data() length:value.size() encoding:NSUTF8StringEncoding];
            };
            NSString *materializedFailure;
            if (!SGNativeMaterializedUpdateConfigureOnCore(image.base, textEnd, image.verified, &materializedFailure))
                return unavailable(materializedFailure ?: @"materialized-configure-failed");
            if (!installMaterializedUpdate(image)) return unavailable(@"materialized-slot-install-failed");
            if (!SGNativeMaterializedUpdateArmOnCore(reinterpret_cast<const void *>(middle), string(input.contextURI),
                string(input.track.uri), string(input.track.uid), string(key), string(input.markerValue), YES, &materializedFailure))
                return unavailable(materializedFailure ?: @"materialized-arm-failed");
            answer[@"materializedProbe"] = SGNativeMaterializedUpdateStatus();
        }
        captureAuthorityIdentityBaseline(session, nodeRules, authority, input);
        answer[@"updateProbe"] = SGNativeUpdateProbeStatus();
        answer[@"mainPlaybackCheckedSeparately"] = @YES;
        answer[@"cachedSourceBindingVerified"] = @YES;
        answer[@"publisherObserverInstalled"] = @YES;
        answer[@"contextUpdateObserverInstalled"] = @YES;
        answer[@"authorityObserverInstalled"] = @YES;
        answer[@"nodeRulesObserverInstalled"] = @YES;
    }
    appendAuthorityIdentity(answer, session, nodeRules, observedAuthority, input);
    return answer;
}

NSDictionary *inspectOnCore(SPTLocalPlaybackViewImpl *adapter, id<SGProvenanceScheduler> scheduler, const Image &image, const ProbeInput &input = ProbeInput{}) {
    if(input.startCalculationScope && input.calculationScopeEpoch!=calculationScopeEpoch.load(std::memory_order_acquire))return unavailable(@"calculation-scope-start-cancelled");
    if(input.startCalculationScope && (!input.calculationControlRevision || SGAutoDJControlEpochRead()!=input.calculationControlRevision))
        return unavailable(@"calculation-scope-control-epoch-changed-before-core-inspection");
    std::unique_lock<std::mutex> startLock(updateControlLock, std::defer_lock);
    if (input.startUpdateObserver) {
        startLock.lock();
        if (input.controlEpoch != updateControlEpoch) return unavailable(@"update-probe-start-cancelled");
    }
    if (![scheduler isOnSameThread]) return unavailable(@"not-on-core-thread");
    if (!methodMatches(adapter, @selector(localPlaybackView), kWeakGetter, image))
        return unavailable(@"weak-getter-mismatch");
    std::weak_ptr<spotify::connect::LocalPlaybackView> weak = [adapter localPlaybackView];
    auto owner = weak.lock();
    if (!owner) return unavailable(@"native-owner-expired");
    uintptr_t interface = reinterpret_cast<uintptr_t>(owner.get());
    uintptr_t secondary = 0;
    std::memcpy(&secondary, owner.get(), sizeof(secondary));
    if (secondary != image.address(kSecondary)) return unavailable(@"secondary-vtable-mismatch");
    // Constructor105EC79A0 installs this interface at wrapper+8. Exact identity
    // and a held shared owner precede every access to that verified layout.
    if (interface < 8) return unavailable(@"invalid-wrapper-owner");
    const uint8_t *wrapper = reinterpret_cast<const uint8_t *>(interface - 8);
    uintptr_t primary = 0;
    std::memcpy(&primary, wrapper, sizeof(primary));
    if (primary != image.address(kPrimary)) return unavailable(@"primary-vtable-mismatch");
    return inspectVerifiedWrapper(wrapper, image, input);
}
} // namespace

static NSDictionary *runProvenanceCommand(NSDictionary *params, BOOL startUpdateObserver, NSString **error,
                                           BOOL startCalculationScope = NO, NSString *autoplayPlaybackID = nil) {
    ProbeInput input;
    if (!parseInput(params, &input)) {
        if (error) *error = @"Probe identifiers must be UTF-8 strings of at most 1024 bytes; session and URI must be nonempty, trackURI requires expectedSessionID, and trackUID requires trackURI";
        return nil;
    }
    id recipeOverride = params[@"recipeOverride"];
    if (recipeOverride) {
        if (!startCalculationScope || !input.hasIncomingObservationURI || input.hasObservationURI ||
            !input.hasExpectedControlRevision || ![recipeOverride isKindOfClass:NSString.class] ||
            ![recipeOverride length] || [recipeOverride length]>4096)
            return unavailable(@"recipe-override-requires-exact-calculation-scope");
        NSData *recipe=[NSData.alloc initWithBase64EncodedString:recipeOverride options:0];
        if (!recipe.length || ![[recipe base64EncodedStringWithOptions:0] isEqual:recipeOverride])
            return unavailable(@"recipe-override-format-invalid");
        input.experimentalGateRecipe=[recipeOverride UTF8String];
    }
    id observeUnboundCache = params[@"observeUnboundControllerCache"];
    if (observeUnboundCache) {
        if (![observeUnboundCache isEqual:@"1"] || !startCalculationScope ||
            !input.hasIncomingObservationURI || input.hasObservationURI ||
            !input.hasExpectedControlRevision || !input.experimentalGateRecipe.empty())
            return unavailable(@"unbound-controller-cache-requires-read-only-incoming-observation");
        input.observeUnboundControllerCache = true;
    }
    if(params[@"forwardObservationURI"]||params[@"forwardObservationUID"]){
        bool hasURI=false,hasUID=false;
        if(!startCalculationScope||!input.hasIncomingObservationURI||input.hasObservationURI||
           !input.hasExpectedControlRevision||
           !boundedString(params,@"forwardObservationURI",&hasURI,&input.forwardObservationTrack.uri)||
           !boundedString(params,@"forwardObservationUID",&hasUID,&input.forwardObservationTrack.uid)||
           !hasURI||!hasUID||!canonicalTrackURI(input.forwardObservationTrack.uri)||
           input.forwardObservationTrack.uid.empty()||
           input.forwardObservationTrack.uid==input.incomingObservationTrack.uid||
           input.forwardObservationTrack.uid==input.track.uid)
            return unavailable(@"forward-pair-requires-exact-current-and-two-forward-identities");
    }
    if(params[@"promotedForwardURI"]||params[@"promotedForwardUID"]){
        bool hasURI=false,hasUID=false;
        if(input.forwardObservationTrack.uri.empty()||
           !boundedString(params,@"promotedForwardURI",&hasURI,&input.promotedForwardTrack.uri)||
           !boundedString(params,@"promotedForwardUID",&hasUID,&input.promotedForwardTrack.uid)||
           !hasURI||!hasUID||!canonicalTrackURI(input.promotedForwardTrack.uri)||
           input.promotedForwardTrack.uid.empty())
            return unavailable(@"promoted-pair-requires-third-forward-identity");
    }
    id refreshPublisher = params[@"refreshPublisher"];
    if (refreshPublisher) {
        if (![refreshPublisher isEqual:@"1"] || !startCalculationScope || input.experimentalGateRecipe.empty() ||
            input.observeUnboundControllerCache || !input.forwardObservationTrack.uri.empty())
            return unavailable(@"publisher-refresh-requires-exact-current-recipe-arm");
        input.refreshPublisher = true;
    }
    id projectCurrentMode=params[@"projectCurrentMode"];
    if(projectCurrentMode){
        if(!input.refreshPublisher||![projectCurrentMode isEqual:@"1"])
            return unavailable(@"current-mode-projection-requires-publisher-refresh");
        input.projectCurrentMode=true;
    }
    id projectCurrentRecipe=params[@"projectCurrentRecipe"];
    if(projectCurrentRecipe){
        if(!input.projectCurrentMode||![projectCurrentRecipe isEqual:@"1"])
            return unavailable(@"current-recipe-projection-requires-publisher-mode-projection");
        input.projectCurrentRecipe=true;
    }
    if(params[@"reapplyCurrentContext"]){
        if(!input.projectCurrentRecipe||![params[@"reapplyCurrentContext"]isEqual:@"1"])
            return unavailable(@"context-reapply-requires-exact-projected-recipe");
        input.reapplyCurrentContext=true;
    }
    if(params[@"parseHeldAudioMetadata"]){
        if(!input.reapplyCurrentContext||![params[@"parseHeldAudioMetadata"]isEqual:@"1"])
            return unavailable(@"audio-metadata-parse-requires-exact-context-replay");
        input.parseHeldAudioMetadata=true;
    }
    if(params[@"projectPendingProviderTiming"]){
        if(!input.parseHeldAudioMetadata||![params[@"projectPendingProviderTiming"]isEqual:@"1"])
            return unavailable(@"pending-provider-projection-requires-exact-parsed-replay");
        input.projectPendingProviderTiming=true;
    }
    if(params[@"applyOutgoingTrackInfo"]){
        if(!input.projectPendingProviderTiming||![params[@"applyOutgoingTrackInfo"]isEqual:@"1"])
            return unavailable(@"outgoing-track-info-requires-exact-projected-pair");
        input.applyOutgoingTrackInfo=true;
    }
    if (autoplayPlaybackID) {
        NSData *bytes=[autoplayPlaybackID dataUsingEncoding:NSUTF8StringEncoding];
        if (!input.applyOutgoingTrackInfo || !bytes.length || bytes.length>1024)
            return unavailable(@"autoplay-playback-identity-invalid");
        input.expectedAutoplayPlaybackID.assign(static_cast<const char *>(bytes.bytes),bytes.length);
    }
    id firstForward = params[@"firstForward"];
    if (firstForward) {
        if (startUpdateObserver || startCalculationScope || ![firstForward isEqual:@"1"] ||
            !input.controllerFlags || !input.hasExpectedControlRevision || !input.hasIncomingObservationURI ||
            input.incomingObservationTrack.uid.empty() || input.hasObservationURI ||
            !canonicalTrackURI(input.track.uri) || !canonicalTrackURI(input.incomingObservationTrack.uri))
            return unavailable(@"first-forward-requires-exact-current-and-incoming-identities");
        input.inspectFirstForward = true;
    }
    if ((input.hasObservationURI || input.hasIncomingObservationURI) && !startCalculationScope && !input.inspectFirstForward)
        return unavailable(@"observation-target-requires-calculation-scope-start");
    if (input.hasExpectedControlRevision && !startCalculationScope && !input.inspectFirstForward)
        return unavailable(@"expected-control-revision-requires-calculation-scope-start");
    if (startCalculationScope || input.inspectFirstForward) {
        // Admission revision is immutable for this complete Core observation.
        // An async caller may bind it to a previously captured candidate; never
        // resample and silently arm against a newer playback-control epoch.
        const uint64_t current=SGAutoDJControlEpochRead();
        if(input.hasExpectedControlRevision&&input.expectedControlRevision!=current)
            return unavailable(@"expected-control-revision-changed-before-admission");
        input.calculationControlRevision=input.hasExpectedControlRevision?input.expectedControlRevision:current;
        if(!input.calculationControlRevision)return unavailable(@"calculation-scope-control-epoch-unavailable");
    }
    id materialized = params[@"materialized"], marker = params[@"markerValue"], contextURI = params[@"contextURI"];
    if (materialized || marker || contextURI) {
        bool hasContext = false, hasMarker = false;
        if (!startUpdateObserver || ![materialized isKindOfClass:NSString.class] || ![materialized isEqual:@"1"] ||
            !boundedString(params, @"contextURI", &hasContext, &input.contextURI) || !hasContext ||
            !boundedString(params, @"markerValue", &hasMarker, &input.markerValue) || !hasMarker ||
            ![contextURI hasPrefix:@"spotify:album:"] || ![marker isKindOfClass:NSString.class] ||
            ![[[NSUUID alloc] initWithUUIDString:marker].UUIDString isEqual:marker]) {
            if (error) *error = @"materialized=1 requires start, album contextURI and canonical markerValue UUID"; return nil;
        }
        input.materialized = true;
    }
    if (startUpdateObserver) {
        if (!input.hasSession || !input.hasTrack || input.track.uid.empty()) {
            if (error) *error = @"start requires nonempty expectedSessionID, trackURI and trackUID"; return nil;
        }
        input.startUpdateObserver = true;
        { std::lock_guard<std::mutex> lock(updateControlLock); input.controlEpoch = ++updateControlEpoch; SGNativeUpdateProbeStop(); SGNativeMaterializedUpdateStop(); clearAuthorityIdentityBaseline(); }
    }
    if (NSThread.isMainThread) return unavailable(@"driver-must-run-off-main");
    if (commandBusy.exchange(true)) return unavailable(@"probe-busy");
    struct BusyGuard { ~BusyGuard() { commandBusy.store(false); } } guard;
    if(startCalculationScope){
        if(!input.contextFlags || !input.controllerFlags || !input.hasSession || !input.hasExpectedContext ||
           !input.hasTrack || input.track.uid.empty())return unavailable(@"calculation-scope-requires-exact-current-identifiers-and-flags");
        if(!canonicalTrackURI(input.track.uri) ||
           (input.hasObservationURI && !canonicalTrackURI(input.observationTrack.uri)) ||
           (input.hasIncomingObservationURI && !canonicalTrackURI(input.incomingObservationTrack.uri)))return unavailable(@"calculation-scope-requires-canonical-track-URIs");
        uint64_t epoch=calculationScopeEpoch.load(std::memory_order_acquire);
        do {if(epoch>=UINT64_MAX-1)return unavailable(@"calculation-scope-generation-exhausted");}
        while(!calculationScopeEpoch.compare_exchange_weak(epoch,epoch+1,std::memory_order_acq_rel));
        input.startCalculationScope=true;input.calculationScopeEpoch=epoch+1;
        stopCalculationRecorders();
        calculationScopeRecordedEpoch.store(0,std::memory_order_release);
        gateOccurrenceRecordedEpoch.store(0,std::memory_order_release);
        gateOccurrenceIdentitySource.store(0,std::memory_order_release);
    }
    if (!installHook()) return unavailable(@"native-image-or-scope-getter-unverified");
    id<SGProvenanceScope> scope;
    SPTLocalPlaybackViewImpl *adapter;
    scope = SGAutoDJCachedContextReaderCachedScope();
    adapter = SGAutoDJCachedContextReaderCachedAdapter();
    if (!scope || !adapter) return unavailable(@"awaiting-native-scope-getter");
    Image image = mainImage();
    NSDictionary *schedulerFailure;
    id<SGProvenanceScheduler> scheduler = associatedScheduler(scope, image, &schedulerFailure);
    if (schedulerFailure) return schedulerFailure;
    if (!methodMatches(scheduler, @selector(postBlock:), kPostBlock, image) ||
        !methodMatches(scheduler, @selector(isOnSameThread), kSameThread, image))
        return unavailable(@"core-scheduler-unverified");
    if ([scheduler isOnSameThread]) return unavailable(@"driver-must-not-block-core");
#if !SG_NUP_INTEGRATION_TESTING
    if (input.applyOutgoingTrackInfo) {
        NSString *uri=[[NSString alloc] initWithBytes:input.track.uri.data() length:input.track.uri.size()
                                            encoding:NSUTF8StringEncoding];
        const auto &next=input.incomingObservationTrack.uri;
        NSString *nextURI=[[NSString alloc] initWithBytes:next.data() length:next.size() encoding:NSUTF8StringEncoding];
        NSNumber *duration=SGAutoDJDiagnosticSourceDuration(uri,nextURI);
        const uint64_t milliseconds=duration.unsignedLongLongValue;
        if (input.calculationControlRevision!=SGAutoDJControlEpochRead())
            return unavailable(@"outgoing-source-duration-control-changed");
        if (!milliseconds || milliseconds>86400000)
            return unavailable(@"outgoing-source-duration-pair-read-failed");
        input.outgoingSourceDurationMs=milliseconds;
    }
#endif
    if (startUpdateObserver || input.controllerFlags) {
        dispatch_semaphore_t mainDone = dispatch_semaphore_create(0);
        __block bool currentMatches = false;
        __block bool gateReady = false;
        __block double position = -1;
        const bool needGate = startCalculationScope && input.hasIncomingObservationURI;
        dispatch_async(dispatch_get_main_queue(), ^{
            currentMatches = mainPlaybackMatches(input);
#if !SG_NUP_INTEGRATION_TESTING
            if (currentMatches && input.applyOutgoingTrackInfo) {
                NSDictionary *state=SGAutoDJDiagnosticPlaybackIdentity();
                position=[state[@"position"] isKindOfClass:NSNumber.class] ? [state[@"position"] doubleValue] : -1;
            }
#endif
            gateReady = !needGate || (currentMatches && SGNativeRecipeGateInstallObservation());
            dispatch_semaphore_signal(mainDone);
        });
        if (dispatch_semaphore_wait(mainDone, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC)))
            return unavailable(@"main-playback-check-timeout");
        if (!currentMatches) return unavailable(@"main-playback-identity-mismatch");
        if (!gateReady) return unavailable(@"recipe-gate-observation-slot-unavailable");
        if(input.controllerFlags)input.controllerCurrentMatches=true;
        input.outgoingPositionSeconds=position;
    }
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    // A late callback owns only heap-captured state; timeout cannot invalidate it.
    __block NSDictionary *result;
    __block NSString *failure;
    if(input.refreshPublisher)input.publisherRefreshDeadline=NSProcessInfo.processInfo.systemUptime+2;
    [scheduler postBlock:^{
        @autoreleasepool {
            @try {
                try { result = inspectOnCore(adapter, scheduler, image, input); }
                catch (...) { result = unavailable(@"native-owner-inspection-exception"); }
            } @catch (__unused NSException *exception) {
                failure = @"native-owner-inspection-exception";
            }
            dispatch_semaphore_signal(done);
        }
    }];
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC))) {
        if(startCalculationScope)cancelCalculationScope(input.calculationScopeEpoch);
        if (startUpdateObserver) { std::lock_guard<std::mutex> lock(updateControlLock); ++updateControlEpoch; SGNativeUpdateProbeStop(); SGNativeMaterializedUpdateStop(); clearAuthorityIdentityBaseline(); }
        return unavailable(@"core-probe-timeout");
    }
    if (failure) { if (error) *error = failure; return nil; }
#if !SG_NUP_INTEGRATION_TESTING
    NSDictionary *outgoing=result[@"outgoingTrackInfo"];
    if (!input.expectedAutoplayPlaybackID.empty() &&
        [outgoing[@"trackInfoMatches"] isEqual:@YES] && [outgoing[@"attacherMatches"] isEqual:@YES] &&
        [result[@"pendingProviderTiming"][@"armed"] isEqual:@YES]) {
        // Core's queued result can reach the active player just after the
        // synchronous receipt. Recheck after that update, with at most one
        // reapplication of our existing lease, then confirm that it sticks.
        NSMutableArray *observations=[NSMutableArray arrayWithCapacity:2];
        for (unsigned attempt=0;attempt<2;++attempt) {
            const BOOL permitReapply=attempt==0;
            dispatch_semaphore_t retained=dispatch_semaphore_create(0);
            const double retentionDeadline=std::min(input.publisherRefreshDeadline,
                NSProcessInfo.processInfo.systemUptime+.85);
            __block NSDictionary *observation;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,200*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                if (input.calculationControlRevision!=SGAutoDJControlEpochRead() || !mainPlaybackMatches(input)) {
                    observation=@{@"reason":@"outgoing-retention-playback-changed"};
                    dispatch_semaphore_signal(retained);
                    return;
                }
                [scheduler postBlock:^{
                    @try {
                        try {
                            if (NSProcessInfo.processInfo.systemUptime<retentionDeadline)
                                observation=SGNativeReconcileOutgoingTrackInfo(input.calculationControlRevision,
                                    input.track.uri.c_str(),input.track.uid.c_str(),outgoing,permitReapply);
                        } catch (...) { }
                    } @catch (__unused NSException *exception) { }
                    dispatch_semaphore_signal(retained);
                }];
            });
            if (dispatch_semaphore_wait(retained,dispatch_time(DISPATCH_TIME_NOW,900*NSEC_PER_MSEC))) {
                [observations addObject:@{@"reason":@"outgoing-retention-check-timeout"}];
                break;
            }
            [observations addObject:observation?:@{@"reason":@"outgoing-retention-deadline-or-exception"}];
            if (![observation[@"retained"] isEqual:@YES]) break;
        }
        const BOOL stable=observations.count==2 && [observations.lastObject[@"retained"] isEqual:@YES];
        NSMutableDictionary *checked=[result mutableCopy];
        checked[@"outgoingRetention"]=@{@"retained":@(stable),@"observations":[observations copy]};
        if (!stable && input.calculationControlRevision==SGAutoDJControlEpochRead()) {
            SGNativePendingProviderStop();
            SGNativeCancelOutgoingTrackInfo(input.calculationControlRevision,
                input.track.uri.c_str(),input.track.uid.c_str());
        }
        result=[checked copy];
    }
#endif
    return result ?: unavailable(@"core-probe-no-result");
}

NSDictionary *SGNativeSubmitAutoplayRecipe(NSDictionary *candidate) {
#if !SG_NUP_INTEGRATION_TESTING
    if (!SGNativeTransitionPrepareRouting()) return unavailable(@"autoplay-routing-abi-unavailable");
#endif
    NSDictionary *occurrence=candidate[@"occurrence"];
    NSDictionary *keys=@{@"sessionID":@"expectedSessionID",@"contextURI":@"expectedContextURI",
        @"outgoingURI":@"trackURI",@"outgoingUID":@"trackUID",
        @"incomingURI":@"incomingObservationURI",@"incomingUID":@"incomingObservationUID"};
    NSMutableDictionary *request=[@{@"contextFlags":@"1",@"controllerFlags":@"1",@"refreshPublisher":@"1",
        @"projectCurrentMode":@"1",@"projectCurrentRecipe":@"1",@"reapplyCurrentContext":@"1",
        @"parseHeldAudioMetadata":@"1",@"projectPendingProviderTiming":@"1",@"applyOutgoingTrackInfo":@"1"} mutableCopy];
    for (NSString *key in keys) {
        id value=occurrence[key];
        if (![value isKindOfClass:NSString.class] || ![value length])
            return unavailable(@"autoplay-occurrence-invalid");
        request[keys[key]]=value;
    }
    NSString *playbackID=occurrence[@"playbackID"];
    NSString *recipe=candidate[@"recipe"];
    NSNumber *revision=occurrence[@"controlRevision"];
    if (![playbackID isKindOfClass:NSString.class] || !playbackID.length ||
        ![recipe isKindOfClass:NSString.class] || !recipe.length ||
        ![revision isKindOfClass:NSNumber.class] || !revision.unsignedLongLongValue)
        return unavailable(@"autoplay-recipe-binding-invalid");
    request[@"expectedControlRevision"]=revision.stringValue;
    request[@"recipeOverride"]=recipe;
    NSString *error=nil;
    return runProvenanceCommand(request,NO,&error,YES,playbackID) ?:
        unavailable(error?:@"autoplay-native-handoff-unavailable");
}
NSDictionary *SGNativePlaybackProvenanceCommand(NSDictionary *params, NSString **error) {
    return runProvenanceCommand(params, NO, error);
}
NSDictionary *SGNativeCalculationScopeProbeCommand(NSDictionary *params, NSString **error) {
    if(error)*error=nil;
    if(params && ![params isKindOfClass:NSDictionary.class]){if(error)*error=@"Expected a parameter dictionary";return nil;}
    id action=params[@"action"] ?: @"status";
    if(![action isKindOfClass:NSString.class] || ![@[@"start",@"stop",@"status"] containsObject:action]){if(error)*error=@"Use start, stop or status";return nil;}
    if([action isEqual:@"start"])return runProvenanceCommand(params,NO,error,YES);
    if([action isEqual:@"stop"]){
        uint64_t epoch=calculationScopeEpoch.load(std::memory_order_acquire);
        do {if(epoch==UINT64_MAX){stopCalculationRecorders();return calculationScopeStatus();}}
        while(!calculationScopeEpoch.compare_exchange_weak(epoch,epoch+1,std::memory_order_acq_rel));
        stopCalculationRecorders();
    }
    return calculationScopeStatus();
}
void SGNativeCalculationScopeArmIncomingAsync(NSDictionary *binding,void (^completion)(NSDictionary *)) {
    if(!completion)return;
    NSMutableDictionary *request=[NSMutableDictionary dictionary];
    NSDictionary *requestKeys=@{@"sessionID":@"expectedSessionID",@"contextURI":@"expectedContextURI",
        @"uri":@"trackURI",@"uid":@"trackUID",@"nextURI":@"incomingObservationURI",@"nextUID":@"incomingObservationUID"};
    for(NSString *key in @[@"sessionID",@"contextURI",@"uri",@"uid",@"nextURI",@"nextUID"]){
        id value=binding[key];
        if(![value isKindOfClass:NSString.class]||![value length]||[value length]>1024){
            dispatch_async(dispatch_get_main_queue(),^{completion(@{@"available":@NO,@"readOnly":@YES,@"reason":@"observer-binding-identity-invalid"});});
            return;
        }
        request[requestKeys[key]]=[value copy];
    }
    id revision=binding[@"controlRevision"];
    const char *revisionType=[revision isKindOfClass:NSNumber.class]?[(NSNumber *)revision objCType]:nullptr;
    if(!revisionType||CFGetTypeID((__bridge CFTypeRef)revision)==CFBooleanGetTypeID()||
       !std::strchr("QILqil",revisionType[0])||revisionType[1]!='\0'||
       (std::strchr("qil",revisionType[0])&&[(NSNumber *)revision longLongValue]<1)||
       [(NSNumber *)revision unsignedLongLongValue]==0){
        dispatch_async(dispatch_get_main_queue(),^{completion(@{@"available":@NO,@"readOnly":@YES,@"reason":@"observer-binding-control-revision-invalid"});});
        return;
    }
    const uint64_t expected=[(NSNumber *)revision unsignedLongLongValue];
    request[@"action"]=@"start";request[@"expectedControlRevision"]=[NSString stringWithFormat:@"%llu",(unsigned long long)expected];
    request[@"contextFlags"]=@"1";request[@"controllerFlags"]=@"1";
    NSDictionary *immutable=[request copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        NSDictionary *answer=nil;NSString *error=nil;
        if(SGAutoDJControlEpochRead()!=expected)
            answer=@{@"available":@NO,@"readOnly":@YES,@"reason":@"observer-binding-control-revision-changed-before-worker"};
        else answer=SGNativeCalculationScopeProbeCommand(immutable,&error);
        NSMutableDictionary *result=[answer isKindOfClass:NSDictionary.class]?[answer mutableCopy]:[NSMutableDictionary dictionary];
        if(error)result[@"error"]=error;
        const BOOL stable=SGAutoDJControlEpochRead()==expected;
        result[@"candidateControlRevision"]=@(expected);result[@"controlEpochStableAfterCommand"]=@(stable);
        result[@"observerArmValid"]=@(SGNativeCalculationScopeArmEvidenceValid(result,stable));
        dispatch_async(dispatch_get_main_queue(),^{completion([result copy]);});
    });
}
NSDictionary *SGNativeUpdateProbeCommand(NSDictionary *params, NSString **error) {
    if (error) *error = nil;
    if (params && ![params isKindOfClass:NSDictionary.class]) { if (error) *error = @"Expected a parameter dictionary"; return nil; }
    id action = params[@"action"] ?: @"status";
    if (![action isKindOfClass:NSString.class] || ![@[@"start", @"stop", @"status"] containsObject:action]) {
        if (error) *error = @"action must be start, stop or status"; return nil;
    }
    if ([action isEqual:@"start"]) return runProvenanceCommand(params, YES, error);
    if ([action isEqual:@"stop"]) { std::lock_guard<std::mutex> lock(updateControlLock); ++updateControlEpoch; SGNativeUpdateProbeStop(); SGNativeMaterializedUpdateStop(); clearAuthorityIdentityBaseline(); }
    NSMutableDictionary *status = [SGNativeUpdateProbeStatus() mutableCopy];
    status[@"installed"] = @(updateObserverInstalled.load());
    status[@"publisherInstalled"] = @(publisherObserverInstalled.load());
    status[@"contextUpdateInstalled"] = @(contextUpdateObserverInstalled.load());
    status[@"authorityInstalled"] = @(authorityUpdateObserverInstalled.load());
    status[@"nodeRulesInstalled"] = @(nodeRulesUpdateObserverInstalled.load());
    status[@"materializedProbe"] = SGNativeMaterializedUpdateStatus(); return status;
}

__attribute__((constructor)) static void SGInstallNativePlaybackProvenance() {
    @autoreleasepool { installHook(); }
}
#endif

#if SG_DRIVER
#include "CurrentRecipeRefreshCommand.inc"
#endif
