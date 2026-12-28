#import "SGAutoDJAutoplayRecipeBackend.h"
#import "SGAutoDJCachedContextReader.h"
#include "SGAutoDJCachedContextReader.hpp"
#import "SGAutoDJParentContextCleanupBackend.h"
#import "SGAutoDJOutgoingTransitionBackend.h"
#import "SGAutoDJIncomingTransitionBackend.h"
#include "SGAutoDJGateOccurrence.hpp"
#include "SGAutoDJAutoplayEchoArbitration.hpp"
#include <CommonCrypto/CommonDigest.h>
#include <cmath>
#include <vector>
// Included by the version-bound current refresh backend; reuses its verified Image.
namespace sg_autoplay_operation {
using MetadataGetter=SGAutoDJCachedContextMetadataGetter;
bool nativeRead(uintptr_t address,void *output,size_t bytes) noexcept {
 if(!address||!output||!bytes||bytes>36||address>UINTPTR_MAX-bytes)return false;
 vm_size_t copied=0;return vm_read_overwrite(mach_task_self(),address,bytes,reinterpret_cast<vm_address_t>(output),&copied)==KERN_SUCCESS&&copied==bytes;
}
template<typename NativeImage>
NSDictionary *parseHeldAudioMetadata(const NativeImage &image, uintptr_t row) {
    const auto &ad = image.addr();
    const auto parse = image.address(ad.parseAudio);
    const auto destroy = image.address(ad.destroyAudio);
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
    if (row > UINTPTR_MAX-0x30 || !nativeRead(row+0x30,&native,sizeof(native)) ||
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

struct PublisherSourceProjection {
    using Destroy = void(*)(void *);
    alignas(16) uint8_t source[0x4F8]{};
    Destroy destroy=nullptr;
    bool live=false;
    ~PublisherSourceProjection() noexcept { if(live)destroy(source); }
};

template<typename NativeImage>
NSString *buildPublisherSourceProjection(const NativeImage &image,uintptr_t source,MetadataGetter getter,
                                          const char *expectedProvider,bool enableTrackMode,const std::string &recipe,PublisherSourceProjection &out) {
    const auto &ad = image.addr();
    constexpr uint32_t builderWords9190[]={0xA9BD57F6,0xA9014FF4,0xA9027BFD};
    constexpr uint32_t copyWords924[]={0xA9BE4FF4,0xA9017BFD,0x910043FD,0x94FA2A91,0x94FF32BA};
    constexpr uint32_t destroyWords[]={0xA9BE4FF4,0xA9017BFD,0x910043FD};
    constexpr uint32_t createWords[]={0xD10083FF,0xA9017BFD,0x910043FD,0xF9400029,0xF9400048};
    constexpr uint32_t moveWords[]={0xA9BE4FF4,0xA9017BFD,0x910043FD,0xAA0003F3};
    constexpr uint32_t mapDestroyWords[]={0xA9BE4FF4,0xA9017BFD,0x910043FD,0xAA0003F3,0xA9400801};
    const uintptr_t builder=image.address(ad.buildOrCopySource),destroy=image.address(ad.destroySource);
    const bool builderOK = image.is924
        ? (image.contains(builder,sizeof(copyWords924),true)&&!std::memcmp(reinterpret_cast<const void *>(builder),copyWords924,sizeof(copyWords924))&&
           image.contains(image.address(ad.metadataCreate),sizeof(createWords),true)&&!std::memcmp(reinterpret_cast<const void *>(image.address(ad.metadataCreate)),createWords,sizeof(createWords))&&
           image.contains(image.address(ad.metadataMove),sizeof(moveWords),true)&&!std::memcmp(reinterpret_cast<const void *>(image.address(ad.metadataMove)),moveWords,sizeof(moveWords))&&
           image.contains(image.address(ad.metadataDestroy),sizeof(mapDestroyWords),true)&&!std::memcmp(reinterpret_cast<const void *>(image.address(ad.metadataDestroy)),mapDestroyWords,sizeof(mapDestroyWords)))
        : (image.contains(builder,sizeof(builderWords9190),true)&&!std::memcmp(reinterpret_cast<const void *>(builder),builderWords9190,sizeof(builderWords9190)));
    if(!getter||!builderOK||!image.contains(destroy,sizeof(destroyWords),true)||
       std::memcmp(reinterpret_cast<const void *>(destroy),destroyWords,sizeof(destroyWords)))
        return @"publisher-current-mode-native-builder-unverified";
    auto *original=reinterpret_cast<const uint8_t *>(source);
    gate_occurrence_draft::Reader reader{nativeRead};
    bool providerKnown=false;
    uint64_t optional[2]={};
    if(!reader.string(source+0x90,expectedProvider,std::strlen(expectedProvider),providerKnown)||!providerKnown)
        return @"publisher-current-mode-source-provider-unverified";
    if(!nativeRead(source+0x70,&optional[0],8)||optional[0]||
       !nativeRead(source+0x88,&optional[1],8)||optional[1])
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
    if(!nativeRead(source+0x30,&header,sizeof(header))||header.count>256||
       (header.count&&(!header.start||header.start%8||header.start>UINTPTR_MAX-header.count*48)))
        return @"publisher-current-mode-source-map-header-unverified";
    using Row=std::pair<std::string,std::string>;
    static_assert(sizeof(Row)==48,"native flat map row");
    std::vector<Row> metadata;
    metadata.reserve(header.count+2);
    size_t metadataBytes=0;
    for(uint64_t i=0;i<header.count;++i){
        const uintptr_t row=header.start+i*48;
        sg_default_speed::detail::Reader bytes{nativeRead};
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
    out.destroy=reinterpret_cast<PublisherSourceProjection::Destroy>(destroy);
    if(image.is924){
        using CopySource=void(*)(void *,const void *);
        using MapCreate=void(*)(void *,const Row *const *,const Row *const *);
        using MapMove=void(*)(void *,void *);
        using MapDestroy=void(*)(void *);
        struct MapGuard { FlatHeader bytes{}; MapDestroy dtor=nullptr; bool live=false; ~MapGuard() noexcept { if(live&&dtor)dtor(&bytes); } } projectedMap{{},reinterpret_cast<MapDestroy>(image.address(ad.metadataDestroy)),false};
        reinterpret_cast<CopySource>(builder)(out.source,original);
        out.live=true;
        const Row *begin=metadata.data(), *end=begin+metadata.size();
        reinterpret_cast<MapCreate>(image.address(ad.metadataCreate))(&projectedMap.bytes,&begin,&end);
        projectedMap.live=true;
        reinterpret_cast<MapMove>(image.address(ad.metadataMove))(out.source+0x30,&projectedMap.bytes);
    } else {
        alignas(8) uint8_t track[0x60]{};
        for(size_t offset=0;offset<sizeof(track);offset+=24)
            if(!nativeRead(source+offset,track+offset,24))
                return @"publisher-current-mode-track-header-unreadable";
        const FlatHeader projected{reinterpret_cast<uintptr_t>(metadata.data()),metadata.size(),metadata.size()};
        std::memcpy(track+0x30,&projected,sizeof(projected));
        using Build=void(*)(void *,const void *,const void *);
        reinterpret_cast<Build>(builder)(out.source,track,original+0x90);
        out.live=true;
    }
    const auto *mode=getter(out.source+0x30,&modeKey);
    const auto *recipeReadback=getter(out.source+0x30,&recipeKey);
    const bool matches=enableTrackMode?(mode&&*mode=="auto"):!mode;
    const bool recipeMatches=recipe.empty()?!recipeReadback:(recipeReadback&&*recipeReadback==recipe);
    return matches&&recipeMatches ? nil : @"publisher-current-mode-clone-readback-mismatch";
}

bool publisherCachedRecipeMatches(uintptr_t controller,const std::string &expected) noexcept {
    if(!controller||controller>UINTPTR_MAX-0x678)return false;
    bool known=false;
    gate_occurrence_draft::Reader reader{nativeRead};
    return reader.string(controller+0x678,expected.data(),expected.size(),known,4096);
}


NSDictionary *failure(NSString *reason,BOOL invoked=NO) {
    return @{@"available":@NO,@"reason":reason,@"invoked":@(invoked),
             @"acceptanceUnknown":@(invoked),@"retryAllowed":@NO,@"rendererVerified":@NO};
}
bool text(NSDictionary *d,NSString *key,std::string &out,size_t maximum=1024) {
    id value=d[key];
    if(![value isKindOfClass:NSString.class])return false;
    NSData *bytes=[value dataUsingEncoding:NSUTF8StringEncoding];
    if(!bytes.length||bytes.length>maximum||std::memchr(bytes.bytes,0,bytes.length))return false;
    out.assign(static_cast<const char *>(bytes.bytes),bytes.length);return true;
}
bool heldRecommendationRowMatches(uintptr_t row,MetadataGetter get,const std::string &expectedOrigin) {
    gate_occurrence_draft::Reader reader{nativeRead};
    bool providerKnown=false;
    if(!reader.string(row+0x90,"autoplay",8,providerKnown)||!providerKnown)return false;
    const std::string originKey="context_uri",markerKey="autoplay.is_autoplay";
    const auto *origin=get(reinterpret_cast<const void *>(row+0x30),&originKey);
    if(!origin||*origin!=expectedOrigin)return false;
    const auto *marker=get(reinterpret_cast<const void *>(row+0x30),&markerKey);
    return marker&&*marker=="true";
}
bool identity(const gate_occurrence_draft::Binding &pair) {
    return gate_occurrence_draft::proveFirstForward(pair,nativeRead,SGAutoDJControlEpochRead).exact();
}
#if SG_DRIVER
NSDictionary *publishedRecipeEvidence(NSDictionary *candidate, NSData *decodedRecipe) {
    NSDictionary *occurrence=[candidate[@"occurrence"] isKindOfClass:NSDictionary.class]?
        candidate[@"occurrence"]:nil;
    NSString *encoded=[candidate[@"recipe"] isKindOfClass:NSString.class]?candidate[@"recipe"]:nil;
    NSString *expectedHash=[candidate[@"recipeSHA256"] isKindOfClass:NSString.class]?candidate[@"recipeSHA256"]:nil;
    if(!occurrence||!encoded.length||!decodedRecipe.length||decodedRecipe.length>3072||!expectedHash.length)return nil;
    NSData *canonicalBase64=[decodedRecipe base64EncodedDataWithOptions:0];
    NSString *canonicalString=[[NSString alloc]initWithData:canonicalBase64 encoding:NSASCIIStringEncoding];
    if(![canonicalString isEqual:encoded])return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(decodedRecipe.bytes,(CC_LONG)decodedRecipe.length,digest);
    NSMutableString *actualHash=[NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH*2];
    for(NSUInteger i=0;i<CC_SHA256_DIGEST_LENGTH;++i)[actualHash appendFormat:@"%02x",digest[i]];
    if(![actualHash isEqual:expectedHash])return nil;
    return @{@"classification":@"native-recipe-published-cache-readback",
        @"writerKind":@"autoplay-held-core-cache-projection",
        @"writerBoundary":@"exact-projected-cache-readback-and-context-replay-return",
        @"occurrence":occurrence,@"recipeBase64":encoded,
        @"recipeByteCount":@(decodedRecipe.length),@"recipeSHA256":actualHash,
        @"cacheRecipeReadbackVerified":@YES,@"contextReplayNativeReturnObserved":@YES,
        @"nativeConsumptionVerified":@NO};
}
#endif
}

NSDictionary *SGAutoDJAutoplayRecipeRunHeldCore(uintptr_t wrapper,uintptr_t session,NSDictionary *candidate) {
    using namespace sg_autoplay_operation;
    if(NSThread.isMainThread||!wrapper||!session||wrapper%8||session%8||
       ![candidate isKindOfClass:NSDictionary.class])return failure(@"autoplay-held-core-precondition");
    NSDictionary *o=candidate[@"occurrence"];
    if(![o isKindOfClass:NSDictionary.class])return failure(@"autoplay-occurrence-missing");
    std::string sid,context,a,au,b,bu,recipe;
    if(!text(o,@"sessionID",sid)||!text(o,@"contextURI",context)||
       !text(o,@"outgoingURI",a,36)||!text(o,@"outgoingUID",au,256)||
       !text(o,@"incomingURI",b,36)||!text(o,@"incomingUID",bu,256)||
       !text(candidate,@"recipe",recipe,4096)||!canonicalTrackURI(a)||!canonicalTrackURI(b)||
       au==bu)return failure(@"autoplay-candidate-invalid");
    const bool catalogue=SGAutoDJContextIsCatalogue(SGAutoDJContextKindForURI(o[@"contextURI"]));
    const bool manualReturn=[candidate[@"providerPolicy"] isEqual:@"manual-current-to-autoplay-next-zero-v1"];
    std::string currentOrigin,nextOrigin;
    if(manualReturn){
        if(catalogue||!canonicalTrackURI(context)||a==b||!text(candidate,@"recommendationNextOrigin",nextOrigin)||
           !SGAutoDJRecommendationOriginMatchesSource(candidate[@"recommendationNextOrigin"],o[@"contextURI"]))
            return failure(@"autoplay-manual-return-origin-unverified");
    }else if(catalogue){
        if(![candidate[@"providerPolicy"] isEqual:@"same-provider-autoplay-prefix-v1"]||
           a==b||!text(candidate,@"recommendationCurrentOrigin",currentOrigin)||
           !text(candidate,@"recommendationNextOrigin",nextOrigin)||
           !SGAutoDJRecommendationContinuationMatches(o[@"contextURI"],candidate[@"recommendationCurrentOrigin"],
                    candidate[@"recommendationNextOrigin"],candidate[@"recommendationSeedTrack"]))
            return failure(@"autoplay-catalogue-origin-unverified");
    }else if(!canonicalTrackURI(context))return failure(@"autoplay-candidate-invalid");
    NSNumber *revision=o[@"controlRevision"],*position=candidate[@"positionSeconds"],
        *sourceDuration=candidate[@"outgoingSourceDurationMs"],*deadline=candidate[@"deadline"];
    if(![revision isKindOfClass:NSNumber.class]||![position isKindOfClass:NSNumber.class]||
       ![sourceDuration isKindOfClass:NSNumber.class]||![deadline isKindOfClass:NSNumber.class]||
       !revision.unsignedLongLongValue||revision.unsignedLongLongValue!=SGAutoDJControlEpochRead()||
       !std::isfinite(position.doubleValue)||position.doubleValue<0||
       !std::isfinite(deadline.doubleValue)||deadline.doubleValue<=NSProcessInfo.processInfo.systemUptime||
       deadline.doubleValue>NSProcessInfo.processInfo.systemUptime+12||
       sourceDuration.doubleValue<=0||sourceDuration.doubleValue>86400000||
       sourceDuration.doubleValue!=sourceDuration.unsignedLongLongValue)
        return failure(@"autoplay-control-bounds-or-deadline");
    NSData *decoded=[[NSData alloc]initWithBase64EncodedString:candidate[@"recipe"] options:0];
    if(!decoded.length||decoded.length>3072)return failure(@"autoplay-recipe-encoding");
    NSNumber *expectedCue=candidate[@"startAms"],*expectedEntry=candidate[@"startBms"],*expectedSpan=candidate[@"durationMs"];
    for(id number in @[expectedCue?:NSNull.null,expectedEntry?:NSNull.null,expectedSpan?:NSNull.null])
        if(![number isKindOfClass:NSNumber.class]||!std::isfinite([number doubleValue])||
           [number doubleValue]!=[number longLongValue])return failure(@"autoplay-planned-geometry-invalid");
    if(expectedCue.doubleValue<=(position.doubleValue+8)*1000||expectedEntry.longLongValue<0||expectedEntry.longLongValue>1800000||
       expectedSpan.longLongValue<250||expectedSpan.longLongValue>32000||
       expectedCue.doubleValue+expectedSpan.doubleValue>sourceDuration.doubleValue)return failure(@"autoplay-planned-source-bounds-invalid");
    const Image image=currentImage();uintptr_t controller=0;
    if(!image.verified||!SGAutoDJCurrentRefreshDiscoverHeldController(session,&controller))return failure(@"autoplay-native-owner-unverified");
    gate_occurrence_draft::Binding pair;
    pair.base=image.base;pair.session=session;pair.controller=controller;
    pair.nativeImageVerified=pair.onCore=pair.heldSessionVerified=true;
    pair.sessionID=sid.data();pair.sessionIDBytes=sid.size();
    pair.expectedContextURI=context.data();pair.expectedContextURIBytes=context.size();
    pair.uriA=a.data();pair.uidA=au.data();pair.uidABytes=au.size();
    pair.uriB=b.data();pair.uidB=bu.data();pair.uidBBytes=bu.size();
    pair.controlRevision=revision.unsignedLongLongValue;
    uintptr_t incoming=0;
    if(!gate_occurrence_draft::proveFirstForward(pair,nativeRead,SGAutoDJControlEpochRead,&incoming).exact()||!incoming)
        return failure(@"autoplay-exact-first-forward-unverified");
    const auto &ad = image.addr();
    const auto layout = image.layout();
    constexpr uint8_t getterWords[]={0xFF,0xC3,0x00,0xD1,0xF4,0x4F,0x01,0xA9,0xFD,0x7B,0x02,0xA9,0xFD,0x83,0x00,0x91};
    const uintptr_t getAddress=image.address(ad.metadataGetter);
    if(!image.contains(getAddress,sizeof(getterWords),true)||std::memcmp(reinterpret_cast<const void *>(getAddress),getterWords,sizeof(getterWords)))
        return failure(@"autoplay-metadata-getter-unverified");
    const auto get=reinterpret_cast<MetadataGetter>(getAddress);
    if(catalogue&&(!heldRecommendationRowMatches(session+layout.currentSourceOffset,get,currentOrigin)||
                   !heldRecommendationRowMatches(incoming,get,nextOrigin)))
        return failure(@"autoplay-catalogue-occurrence-changed");
    NSDictionary *flags=SGAutoDJCachedContextReaderFlagsOnHeldContext(reinterpret_cast<const void *>(session+layout.contextOffset),context,get,true);
    NSDictionary *modes=SGAutoDJCurrentRefreshControllerStateHeldCore(session);
    const bool generalUnset=[modes[@"generalUnset"]boolValue];
    const bool generalAuto=[modes[@"generalAuto"]boolValue];
    if(![flags[@"available"]boolValue]||![flags[@"contextURIMatches"]boolValue]||
       ![flags[@"modeAuto"]boolValue]||![flags[@"modeOnTracksTrue"]boolValue]||![flags[@"autoplayTrue"]boolValue]||
       ![modes[@"available"]boolValue]||![modes[@"automixSetting"]boolValue]||![modes[@"autoplayAdmission"]boolValue]||
       (!generalUnset&&!generalAuto)||![modes[@"fadeInUnset"]boolValue]||![modes[@"fadeOutUnset"]boolValue]||
       ![modes[@"autoRecipeKnown"]boolValue]||[modes[@"autoRecipeNonempty"]boolValue]||
       ![modes[@"backendRecipeKnown"]boolValue]||[modes[@"backendRecipeNonempty"]boolValue])
        return failure(@"autoplay-native-admission-unverified");
    // Recertify the same native publisher used by the reviewed experiment.
    uintptr_t publisher=0,table=0,entry=0;
    constexpr uint32_t prologue[]={0xD10503FF,0xA90F67FA,0xA9105FF8,0xA91157F6,0xA9124FF4,0xA9137BFD,0x9104C3FD};
    const uintptr_t call=image.address(ad.publisherViewAndCall);
    if(!nativeRead(session+layout.publisherOffset,&publisher,8)||!publisher||publisher%8||!nativeRead(publisher,&table,8)||
       table!=image.address(ad.publisher)||!image.contains(table,0x40,false)||!nativeRead(table+0x38,&entry,8)||
       entry!=image.address(ad.publisherUpdate38)||!image.contains(entry,sizeof(prologue),true)||
       !image.contains(call,sizeof(ad.publisherViewWords),true)||std::memcmp(reinterpret_cast<const void *>(entry),prologue,sizeof(prologue))||
       std::memcmp(reinterpret_cast<const void *>(call),ad.publisherViewWords,sizeof(ad.publisherViewWords)))return failure(@"autoplay-publisher-unverified");
    NSDictionary *routing=SGAutoDJOutgoingTransitionWitness(a.c_str(),au.c_str());
    if(![routing[@"factorySlotVerified"]boolValue]||![routing[@"metadataSlotVerified"]boolValue]||
       ![routing[@"activeAudioMetadataSlotVerified"]boolValue]||![routing[@"currentOccurrenceMatches"]boolValue]||
       ![routing[@"onMetadataUpdateThread"]boolValue])return failure(@"autoplay-active-routing-unverified");
    // The post-replay guard needs the original incoming entry. Wait before
    // touching the cache when the new recommendation's fade is still absent.
    NSDictionary *before=parseHeldAudioMetadata(image,incoming);
    if(![before[@"parsed"]boolValue])return failure(@"autoplay-incoming-baseline-unreadable");
    if(!before[@"incomingEntryMs"]){
        return @{@"available":@NO,@"reason":@"autoplay-incoming-baseline-pending",
            @"invoked":@NO,@"acceptanceUnknown":@NO,@"retryAllowed":@YES,@"rendererVerified":@NO};
    }
    NSDictionary *priorFields=candidate[@"priorStyleFields"];
    if (priorFields && (![priorFields isKindOfClass:NSDictionary.class] ||
        ![priorFields[@"audio.fade_out_start_time"] isEqual:[candidate[@"priorStyleCue"] stringValue]] ||
        ![priorFields[@"audio.fade_out_duration"] isEqual:[candidate[@"priorStyleDuration"] stringValue]] ||
        [candidate[@"priorStyleCue"] doubleValue]<=(position.doubleValue+12)*1000 ||
        SGAutoDJOutgoingTransitionNeedsCleanup(revision.unsignedLongLongValue,a.c_str(),au.c_str())))
        return failure(@"autoplay-prior-style-no-longer-current");
    // Retire an ended/obsolete owned outgoing lease before touching this pair.
    // This uses only the backend's conditional restoration, never a queue write.
    if(!priorFields && [routing[@"ownsOutgoingFields"]boolValue]){
        if(!SGAutoDJOutgoingTransitionNeedsCleanup(revision.unsignedLongLongValue,a.c_str(),au.c_str()))
            return failure(@"autoplay-outgoing-lease-already-active");
        NSDictionary *retired=SGAutoDJOutgoingTransitionRestore(revision.unsignedLongLongValue,a.c_str(),au.c_str());
        if(![retired[@"terminal"]boolValue])return failure(@"autoplay-prior-outgoing-cleanup-pending");
    }
    const uintptr_t source=session+0x4D8;
    const std::string modeKey="automix.mode";
    const auto *sourceMode=get(reinterpret_cast<const void *>(source+0x30),&modeKey);
    if(generalAuto&&(!sourceMode||*sourceMode!="auto"))return failure(@"autoplay-auto-baseline-source-unverified");
    const bool seedAutoplay=[candidate[@"providerPolicy"] isEqual:@"track-seed-autoplay-next-zero-v1"];
    if(seedAutoplay){
        const std::string contextKey="context_uri";
        const auto *sourceContext=get(reinterpret_cast<const void *>(source+0x30),&contextKey);
        if(context!=a || a==b || !sourceContext || *sourceContext!=a)
            return failure(@"autoplay-track-seed-source-context-unverified");
    }
    if(manualReturn){
        const std::string markedKey="manually_queued",inQueueKey="is_queued";
        const auto *marked=get(reinterpret_cast<const void *>(source+0x30),&markedKey);
        const auto *queued=get(reinterpret_cast<const void *>(source+0x30),&inQueueKey);
        if(!marked||*marked!="true"||(queued&&*queued!="true")||
           !heldRecommendationRowMatches(incoming,get,nextOrigin))
            return failure(@"autoplay-manual-return-pair-changed");
    }
    const char *expectedSourceProvider=manualReturn?"queue":seedAutoplay?"context":"autoplay";
    PublisherSourceProjection projected,rollback;
    NSString *error=buildPublisherSourceProjection(image,source,get,expectedSourceProvider,true,recipe,projected);
    if(error)return failure(error);
    if(generalUnset&&sourceMode){
        error=buildPublisherSourceProjection(image,source,get,expectedSourceProvider,false,{},rollback);
        if(error)return failure(error);
    }
    NSDictionary *baselineOutgoing=parseHeldAudioMetadata(image,source);
    NSDictionary *baselineFade=SGAutoDJIncomingTransitionFadeSnapshot(incoming);
    NSDictionary *localEchoBaseProof=nil;
    NSString *localEchoArbitrationReason=nil;
    if([candidate[@"localEchoSubstitutionRequested"]isEqual:@YES]){
        if(!identity(pair)||NSProcessInfo.processInfo.systemUptime>=deadline.doubleValue)
            return failure(@"autoplay-pair-or-deadline-changed-before-base-echo-inspect");
        NSDictionary *baseEcho=SGAutoDJOutgoingTransitionInspectBaseEcho(revision.unsignedLongLongValue,
            a.c_str(),au.c_str(),expectedCue.intValue,expectedSpan.intValue);
        localEchoBaseProof=baseEcho;
        sg_autoplay_echo_arbitration::Evidence evidence{};
        evidence.selectedNativeEchoOut=true;
        evidence.exactOccurrence=identity(pair);
        evidence.completeBaseEffectMetadata=[baseEcho[@"completeOutgoingEffectMetadata"]isEqual:@YES];
        evidence.baseTimingMatchesSelectedPlan=[baseEcho[@"baseTimingMatchesCandidate"]isEqual:@YES];
        evidence.baseEchoFamilyPresent=[baseEcho[@"echoFamilyMetadataPresent"]isEqual:@YES];
        evidence.baseAlreadyMutatedOrUnknown=![baseEcho[@"available"]isEqual:@YES];
        evidence.exactRouteVerified=[baseEcho[@"exactRouteVerified"]isEqual:@YES];
        evidence.conservativeNativeOriginal=[candidate[@"nativeRecipeConservativeOriginalFallback"]isEqual:@YES]&&
            [candidate[@"effectVariant"]isEqual:@"native-original"];
        const auto arbitration=sg_autoplay_echo_arbitration::decide(evidence);
        if(arbitration==sg_autoplay_echo_arbitration::Action::substituteLocal&&
           identity(pair)&&NSProcessInfo.processInfo.systemUptime<deadline.doubleValue){
            return @{ @"available":@YES,@"invoked":@NO,@"acceptanceUnknown":@NO,
                @"retryAllowed":@NO,@"rendererVerified":@NO,@"effectRenderVerified":@NO,
                @"reason":@"autoplay-native-echo-substituted-local-before-write",
                @"nativeOverlayWritten":@NO,@"spotifyBaseModified":@NO,
                @"baseEffectProof":baseEcho,@"baselineOutgoingTiming":baselineOutgoing,
                @"baselineIncomingTiming":before,@"exactOccurrenceVerified":@YES };
        }
        if(arbitration==sg_autoplay_echo_arbitration::Action::skipConservativeNativeOriginal&&
           identity(pair)&&NSProcessInfo.processInfo.systemUptime<deadline.doubleValue){
            return @{ @"available":@YES,@"invoked":@NO,@"acceptanceUnknown":@NO,
                @"retryAllowed":@NO,@"rendererVerified":@NO,@"effectRenderVerified":@NO,
                @"reason":@"autoplay-native-original-skipped-base-proof-refused",
                @"nativeOverlayWritten":@NO,@"spotifyBaseModified":@NO,
                @"mutationAttempted":@NO,@"cacheProjectionAttempted":@NO,
                @"baseEffectProof":baseEcho,@"baselineOutgoingTiming":baselineOutgoing,
                @"baselineIncomingTiming":before,@"exactOccurrenceVerified":@YES,
                @"selectedNativeEffectVariant":@"native-original" };
        }
        if(![baseEcho[@"available"]isEqual:@YES])
            localEchoArbitrationReason=baseEcho[@"reason"]?:@"base-effect-inspection-unavailable";
        else if(![baseEcho[@"exactRouteVerified"]isEqual:@YES])
            localEchoArbitrationReason=@"exact-route-unverified";
        else if(![baseEcho[@"completeOutgoingEffectMetadata"]isEqual:@YES])
            localEchoArbitrationReason=@"outgoing-effect-metadata-incomplete";
        else if(![baseEcho[@"baseTimingMatchesCandidate"]isEqual:@YES])
            localEchoArbitrationReason=@"base-timing-does-not-match-selected-candidate";
        else if([baseEcho[@"echoFamilyMetadataPresent"]isEqual:@YES])
            localEchoArbitrationReason=@"base-echo-family-metadata-present";
        else
            localEchoArbitrationReason=@"pair-or-deadline-changed-after-base-inspection";
    }
    using Cache=uint64_t(*)(void *,const void *,const void *,const void *);
    const auto cache=reinterpret_cast<Cache>(image.address(ad.controllerSourceC0));
    bool cacheAttempted=false,cacheRestored=false,invoked=false;
    NSDictionary *replay=nil;
    const auto exactCurrent=[&](){
        gate_occurrence_draft::CurrentIdentityBinding q;
        q.session=session;q.controller=controller;q.sessionID=sid.data();q.sessionIDBytes=sid.size();
        q.expectedContextURI=context.data();q.expectedContextURIBytes=context.size();
        q.uri=a.data();q.uid=au.data();q.uidBytes=au.size();q.controlRevision=revision.unsignedLongLongValue;
        return gate_occurrence_draft::proveCurrentIdentity(q,nativeRead,SGAutoDJControlEpochRead).exact();
    };
    try {
        if(!identity(pair)||NSProcessInfo.processInfo.systemUptime>=deadline.doubleValue)return failure(@"autoplay-pair-or-deadline-changed");
        cacheAttempted=true;cache(reinterpret_cast<void *>(controller),nullptr,nullptr,projected.source);
        uint32_t tag=0;
        if(!nativeRead(controller+0x508,&tag,4)||tag!=15||!publisherCachedRecipeMatches(controller,recipe))
            error=@"autoplay-projected-cache-readback-failed";
        else if(identity(pair)&&NSProcessInfo.processInfo.systemUptime<deadline.doubleValue){
            NSMutableDictionary *request=[@{@"action":@"reapply-current",@"controlRevision":revision,
                @"sessionID":o[@"sessionID"],@"contextURI":o[@"contextURI"],
                @"currentURI":o[@"outgoingURI"],@"currentUID":o[@"outgoingUID"],
                @"nextURI":o[@"incomingURI"],@"nextUID":o[@"incomingUID"]} mutableCopy];
            if (catalogue) {
                // The catalogue policy, both held providers, their markers
                // and these exact origins were validated above.
                NSMutableDictionary *station=[@{@"current":candidate[@"recommendationCurrentOrigin"],
                    @"next":candidate[@"recommendationNextOrigin"]} mutableCopy];
                if (candidate[@"recommendationSeedTrack"]) station[@"seed"]=candidate[@"recommendationSeedTrack"];
                request[@"station"]=[station copy];
            }
            replay=SGAutoDJParentContextReapplyRunHeldCore(wrapper,session,[request copy]);
            invoked=[replay[@"invoked"]boolValue];
        }else error=@"autoplay-pair-or-deadline-changed-after-cache";
    }catch(...){error=@"autoplay-native-exception";}
    // Restore cache before returning, including unsuccessful native invocation.
    if(cacheAttempted&&exactCurrent()){
        try{
            cache(reinterpret_cast<void *>(controller),nullptr,nullptr,rollback.live?rollback.source:reinterpret_cast<const void *>(source));
            NSDictionary *after=SGAutoDJCurrentRefreshControllerStateHeldCore(session);
            NSString *expectedModeKey=generalAuto?@"generalAuto":@"generalUnset";
            cacheRestored=[after[@"available"]boolValue]&&[after[expectedModeKey]boolValue]&&
                [after[@"fadeInUnset"]boolValue]&&[after[@"fadeOutUnset"]boolValue]&&
                [after[@"autoRecipeKnown"]boolValue]&&![after[@"autoRecipeNonempty"]boolValue]&&
                [after[@"backendRecipeKnown"]boolValue]&&![after[@"backendRecipeNonempty"]boolValue];
        }catch(...){cacheRestored=false;}
    }
    NSMutableDictionary *result=[@{@"invoked":@(invoked),@"nativeReturnObserved":@([replay[@"nativeReturnObserved"]boolValue]),
        @"contextReplay":replay?:@{},@"cacheRestored":@(cacheRestored),
        @"rendererVerified":@NO,@"effectRenderVerified":@NO,@"retryAllowed":@NO,
        @"acceptanceUnknown":@((cacheAttempted&&!cacheRestored)||(invoked&&![replay[@"nativeReturnObserved"]boolValue]))}mutableCopy];
    if(localEchoBaseProof){
        result[@"localEchoArbitration"]=@{@"decision":@"keep-native",
            @"reason":localEchoArbitrationReason?:@"local-substitution-not-selected",
            @"baseEffectProof":localEchoBaseProof};
    }
    if(error||!cacheRestored||![replay[@"nativeReturnObserved"]boolValue]||!identity(pair)||
       NSProcessInfo.processInfo.systemUptime>=deadline.doubleValue){
        result[@"reason"]=error?:(!cacheRestored?@"autoplay-cache-restoration-unverified":@"autoplay-context-replay-unverified");return result;
    }
#if SG_DRIVER
    NSDictionary *published=publishedRecipeEvidence(candidate,decoded);
    if(published)result[@"publishedRecipeEvidence"]=published;
#endif
    // Replaying Context may replace the forward deque storage. Only the
    // original copied fade map survives replay; bind the live row again.
    uintptr_t replayedIncoming=0;
    if(!gate_occurrence_draft::proveFirstForward(pair,nativeRead,SGAutoDJControlEpochRead,&replayedIncoming).exact()||!replayedIncoming){
        result[@"reason"]=@"autoplay-incoming-row-after-replay-unverified";return result;
    }
    result[@"incomingRowReplaced"]=@(replayedIncoming!=incoming);
    NSDictionary *after=parseHeldAudioMetadata(image,replayedIncoming),*current=parseHeldAudioMetadata(image,source);
    NSDictionary *selectedFade=SGAutoDJIncomingTransitionFadeSnapshot(replayedIncoming);
    NSNumber *cue=current[@"outgoingCueMs"],*length=current[@"outgoingDurationMs"],
        *baselineEntry=before[@"incomingEntryMs"],*entryMs=after[@"incomingEntryMs"],*span=after[@"incomingDurationMs"];
    if(![before[@"parsed"]boolValue]||![after[@"parsed"]boolValue]||![current[@"parsed"]boolValue]||
       !cue||!length||!baselineEntry||!entryMs||!span||
       ![cue isEqualToNumber:expectedCue]||![entryMs isEqualToNumber:expectedEntry]||![length isEqualToNumber:expectedSpan]||entryMs.longLongValue<0||entryMs.longLongValue>1800000||
       span.intValue<250||span.intValue>32000||cue.doubleValue<=(position.doubleValue+8)*1000||
       cue.unsignedLongLongValue+length.unsignedLongLongValue>sourceDuration.unsignedLongLongValue){
        result[@"fadeReadback"]=@{@"outgoingBefore":baselineOutgoing,@"outgoingAfter":current,
            @"incomingBefore":before,@"incomingAfter":after,@"plannedOutgoingCueMs":expectedCue,
            @"plannedIncomingEntryMs":expectedEntry,@"plannedOverlapMs":expectedSpan,
            @"outgoingSourceDurationMs":sourceDuration,@"positionSeconds":position};
        result[@"reason"]=@"autoplay-native-fade-or-source-bounds-unverified";return result;
    }
    const double projectionLifetime=(cue.doubleValue+length.doubleValue)/1000-position.doubleValue+60;
    NSString *arm=SGAutoDJIncomingTransitionArm(revision.unsignedLongLongValue,a.c_str(),au.c_str(),b.c_str(),bu.c_str(),
        projectionLifetime,baselineFade,selectedFade);
    result[@"pendingProviderTiming"]=@{@"armed":@(arm==nil),@"reason":arm?:@"exact-held-pair"};
    if([candidate[@"dualDeckGeometryExperiment"]isEqual:@YES])result[@"selectedIncomingFadeSnapshot"]=selectedFade?:@{};
    if(!arm&&identity(pair)){
#if SG_DRIVER
        if ([candidate[@"styleAudition"] isEqual:@"filter-early-sweep"])
            result[@"outgoingTrackInfo"] = SGAutoDJOutgoingTransitionApplyEarlyFilterAudition(
                revision.unsignedLongLongValue,a.c_str(),au.c_str(),source,cue.intValue,length.intValue);
        else if([candidate[@"nativeReverbOverBaseAudition"]isEqual:@YES]&&
                [candidate[@"styleAudition"]isEqual:@"native-reverb-over-base"]&&
                [candidate[@"effectVariant"]isEqual:@"native-reverb-out"]&&
                [candidate[@"auditionOnly"]isEqual:@YES])
            result[@"outgoingTrackInfo"] = SGAutoDJOutgoingTransitionApplyReverbOverNativeBaseAudition(
                revision.unsignedLongLongValue,a.c_str(),au.c_str(),source,cue.intValue,length.intValue);
        else
#endif
        result[@"outgoingTrackInfo"]=priorFields ?
            SGAutoDJOutgoingTransitionReplaceStyle(revision.unsignedLongLongValue,a.c_str(),au.c_str(),source,cue.intValue,length.intValue,priorFields) :
            SGAutoDJOutgoingTransitionApply(revision.unsignedLongLongValue,a.c_str(),au.c_str(),source,cue.intValue,length.intValue);
        if(![result[@"outgoingTrackInfo"][@"trackInfoMatches"]boolValue]||
           ![result[@"outgoingTrackInfo"][@"attacherMatches"]boolValue]){
            SGAutoDJIncomingTransitionStop();
            SGAutoDJOutgoingTransitionCancel(revision.unsignedLongLongValue,a.c_str(),au.c_str());
        }
    }
    result[@"reason"]=arm?:@"autoplay-native-recipe-submitted";
    return result;
}

#if SG_DRIVER
NSDictionary *SGAutoDJAutoplayRecipeVerifyIncomingTimingHeldCore(uintptr_t wrapper,uintptr_t session,NSDictionary *candidate){
    using namespace sg_autoplay_operation;
    if(NSThread.isMainThread||!wrapper||!session||wrapper%8||session%8||
       ![candidate isKindOfClass:NSDictionary.class]||
       ![candidate[@"dualDeckGeometryExperiment"]isEqual:@YES])
        return failure(@"geometry-readback-held-core-precondition");
    NSDictionary *o=candidate[@"occurrence"];
    std::string sid,context,a,au,b,bu;
    if(![o isKindOfClass:NSDictionary.class]||!text(o,@"sessionID",sid)||!text(o,@"contextURI",context)||
       !text(o,@"outgoingURI",a,36)||!text(o,@"outgoingUID",au,256)||
       !text(o,@"incomingURI",b,36)||!text(o,@"incomingUID",bu,256)||
       !canonicalTrackURI(a)||!canonicalTrackURI(b)||!canonicalTrackURI(context)||au==bu)
        return failure(@"geometry-readback-occurrence-invalid");
    NSNumber *revision=o[@"controlRevision"],*expectedStart=candidate[@"startBms"],*expectedDuration=candidate[@"durationMs"];
    NSDictionary *expectedFade=candidate[@"expectedIncomingFadeSnapshot"];
    if(![revision isKindOfClass:NSNumber.class]||!revision.unsignedLongLongValue||
       revision.unsignedLongLongValue!=SGAutoDJControlEpochRead()||
       ![expectedStart isKindOfClass:NSNumber.class]||![expectedDuration isKindOfClass:NSNumber.class]||
       ![expectedFade isKindOfClass:NSDictionary.class]||!expectedFade.count||
       expectedStart.longLongValue<0||expectedDuration.longLongValue<250||expectedDuration.longLongValue>32000)
        return failure(@"geometry-readback-plan-invalid");
    const Image image=currentImage();uintptr_t controller=0,incoming=0;
    if(!image.verified||!SGAutoDJCurrentRefreshDiscoverHeldController(session,&controller))
        return failure(@"geometry-readback-native-owner-unverified");
    gate_occurrence_draft::Binding pair;
    pair.base=image.base;pair.session=session;pair.controller=controller;pair.nativeImageVerified=pair.onCore=pair.heldSessionVerified=true;
    pair.sessionID=sid.data();pair.sessionIDBytes=sid.size();pair.expectedContextURI=context.data();pair.expectedContextURIBytes=context.size();
    pair.uriA=a.data();pair.uidA=au.data();pair.uidABytes=au.size();pair.uriB=b.data();pair.uidB=bu.data();pair.uidBBytes=bu.size();
    pair.controlRevision=revision.unsignedLongLongValue;
    if(!gate_occurrence_draft::proveFirstForward(pair,nativeRead,SGAutoDJControlEpochRead,&incoming).exact()||!incoming)
        return failure(@"geometry-readback-exact-pair-unverified");
    NSDictionary *fade=parseHeldAudioMetadata(image,incoming);
    NSDictionary *fadeSnapshot=SGAutoDJIncomingTransitionFadeSnapshot(incoming);
    NSDictionary *providerProjection=SGAutoDJIncomingTransitionStatusForPair(revision.unsignedLongLongValue,
        a.c_str(),au.c_str(),b.c_str(),bu.c_str(),expectedFade);
    uintptr_t rechecked=0;
    if(!gate_occurrence_draft::proveFirstForward(pair,nativeRead,SGAutoDJControlEpochRead,&rechecked).exact()||rechecked!=incoming)
        return failure(@"geometry-readback-pair-changed-during-read");
    const BOOL timing=[fade[@"parsed"]isEqual:@YES]&&
        [fade[@"incomingEntryMs"]isEqual:expectedStart]&&[fade[@"incomingDurationMs"]isEqual:expectedDuration];
    const BOOL fadeMapMatches=[fadeSnapshot isEqual:expectedFade];
    const BOOL returnedCopyMatches=[providerProjection[@"available"]isEqual:@YES]&&
        [providerProjection[@"exactPairMatches"]isEqual:@YES]&&
        [providerProjection[@"exactPlanMatches"]isEqual:@YES]&&
        [providerProjection[@"returnedCopyMapVerified"]isEqual:@YES];
    return @{ @"available":@YES,@"readOnly":@YES,@"exactPairVerified":@YES,
        @"incomingTimingMatches":@(timing),@"incomingFadeMapMatches":@(fadeMapMatches),
        @"persistentQueueRowIncomingTimingMatches":@(timing),@"persistentQueueRowFadeMapMatches":@(fadeMapMatches),
        @"providerReturnedMapVerified":@(returnedCopyMatches),@"providerProjection":providerProjection?:@{},
        @"expectedStartBms":expectedStart,
        @"expectedDurationMs":expectedDuration,@"incomingFadeReadback":fade?:@{},
        @"incomingFadeKeyCount":@(fadeSnapshot.count),@"expectedIncomingFadeKeyCount":@(expectedFade.count),
        @"rendererVerified":@NO,@"effectRenderVerified":@NO,
        @"reason":!providerProjection[@"available"]||![providerProjection[@"exactPairMatches"]isEqual:@YES]?
            @"exact-pair-provider-projection-unavailable":!returnedCopyMatches?@"provider-returned-map-not-verified":
            @"exact-pair-provider-returned-map-verified" };
}
#endif

NSDictionary *SGAutoDJManualQueueRetainOutgoingHeldCore(uintptr_t wrapper,uintptr_t session,NSDictionary *candidate){
    using namespace sg_autoplay_operation;
    if(NSThread.isMainThread||!wrapper||!session||wrapper%8||session%8)
        return failure(@"manual-queue-held-core-unavailable");
    std::string sid,context,a,au,b,bu;
    if(!text(candidate,@"sessionID",sid)||!text(candidate,@"contextURI",context)||
       !text(candidate,@"uri",a,36)||!text(candidate,@"uid",au,256)||
       !text(candidate,@"nextURI",b,36)||!text(candidate,@"nextUID",bu,256)||
       !canonicalTrackURI(a)||!canonicalTrackURI(b)||
       SGAutoDJContextKindBytes(context.data(),context.size())==SGAutoDJContextUnsupported)
        return failure(@"manual-queue-occurrence-invalid");
    const uint64_t revision=[candidate[@"controlRevision"] unsignedLongLongValue];
    const double now=NSProcessInfo.processInfo.systemUptime,deadline=[candidate[@"deadline"] doubleValue];
    if(!revision||revision!=SGAutoDJControlEpochRead()||!std::isfinite(deadline)||deadline<=now||deadline>now+2)
        return failure(@"manual-queue-control-or-deadline-invalid");
    const Image image=currentImage();
    uintptr_t controller=0,incoming=0;
    if(!image.verified||!SGAutoDJCurrentRefreshDiscoverHeldController(session,&controller))
        return failure(@"manual-queue-controller-unverified");
    gate_occurrence_draft::Binding pair;
    pair.base=image.base;pair.session=session;pair.controller=controller;pair.controlRevision=revision;
    pair.nativeImageVerified=pair.onCore=pair.heldSessionVerified=true;
    pair.sessionID=sid.data();pair.sessionIDBytes=sid.size();
    pair.expectedContextURI=context.data();pair.expectedContextURIBytes=context.size();
    pair.uriA=a.data();pair.uidA=au.data();pair.uidABytes=au.size();
    pair.uriB=b.data();pair.uidB=bu.data();pair.uidBBytes=bu.size();
    if(!gate_occurrence_draft::proveFirstForward(pair,nativeRead,SGAutoDJControlEpochRead,&incoming).exact()||!incoming)
        return failure(@"manual-queue-exact-first-forward-unverified");

    const uintptr_t source=session+0x4D8;
    NSDictionary *outgoing=parseHeldAudioMetadata(image,source),*entry=parseHeldAudioMetadata(image,incoming);
    NSDictionary *selected=candidate[@"timingAfter"];
    if(![outgoing[@"outgoingCueMs"] isEqual:selected[@"startAms"]]||
       ![outgoing[@"outgoingDurationMs"] isEqual:selected[@"durationMs"]]||
       ![entry[@"incomingEntryMs"] isEqual:selected[@"startBms"]]||
       ![entry[@"incomingDurationMs"] isEqual:selected[@"incomingFadeMs"]])
        return @{@"reason":@"manual-queue-held-pair-timing-mismatch",@"outgoing":outgoing,@"incoming":entry,@"rendererVerified":@NO};
    uintptr_t recheckedIncoming=0;
    if(NSProcessInfo.processInfo.systemUptime>=deadline||
       !gate_occurrence_draft::proveFirstForward(pair,nativeRead,SGAutoDJControlEpochRead,&recheckedIncoming).exact()||
       recheckedIncoming!=incoming)
        return failure(@"manual-queue-pair-changed-before-retention");

    return SGAutoDJOutgoingTransitionApplyQueueReplay(revision,a.c_str(),au.c_str(),source,
        [selected[@"startAms"] intValue],[selected[@"durationMs"] intValue],
        candidate[@"timingBefore"],candidate[@"baselineMetadata"],candidate[@"currentMetadata"]);
}
