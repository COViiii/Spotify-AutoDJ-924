#import "SGAutoDJOutgoingTransitionBackend.h"
#import "SGAutoDJControlEpoch.h"
#include "SGAutoDJImageProfile.hpp"
#include "SGAutoDJOutgoingRetentionPolicy.hpp"
#include "SGAutoDJNativeReverbBaseAudition.hpp"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <memory>
#include <mutex>
#include <pthread.h>
#include <string>
#include <type_traits>
#include <utility>
#include <vector>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>

namespace {
static_assert(sizeof(vm_address_t)==sizeof(uintptr_t), "64-bit native VM API");
constexpr uintptr_t base=0x100000000;
struct OutgoingProfile {
    uintptr_t outerTable,engineTable,playerTable,attacherTable;
    uintptr_t routingFactoryTable,routingFactoryGetter;
    uint32_t routingFactoryCode[3];
    uintptr_t routingPlayerTable,routingMetadataUpdate;
    uintptr_t audioMetadataApply,currentTrackInfoUpdate;
    uintptr_t metadataCreate,metadataMove,metadataDestroy;
    uintptr_t copyAudio,destroyAudio,copySource,destroySource,parseMetadata;
    uint32_t copySourceCode[5],destroySourceCode[5];
    uintptr_t sourceWholeTable,sourceWholeEntry,sourceSizedTable,sourceSizedEntry;
    size_t outerActiveOffset,outerOverlayOffset,sourceBytes;
};
constexpr OutgoingProfile kProfile9190={
    0x10CA554F0,0x10CA2A038,0x10CA2A8C8,0x10CA2A330,
    0x10CA554B0,0x1001B43EC,
    {0x91004001,0xAA0803E0,0x15EB11CD},
    0x10CA55910,0x1085163C0,
    0x102210484,0x103558044,
    0x102D72658,0x104631358,0x10211535C,
    0x1056A2ED8,0x1040235D4,0x106D92BBC,0x1046954FC,0x10354FB34,
    {0xA9BE4FF4,0xA9017BFD,0x910043FD,0xAA0103F4,0x94B60E40},
    {0xA9BE4FF4,0xA9017BFD,0x910043FD,0xAA0003F3,0x91030000},
    0x10CA7AED8,0x101526500,0x10CA7AEE8,0x101C58128,
    0x790,0xEC0,0x470
};
constexpr OutgoingProfile kProfile924={
    0x10DD60950,0x10DD28C90,0x10DD29510,0x10DD28F88,
    0x10DD60910,0x10644F658,
    {0x91004001,0xAA0803E0,0x14A8D82D},
    0x10DD60D58,0x102647894,
    0x10729BC6C,0x107351A64,
    0x105D7AE44,0x108D0E204,0x1059AF5E8,
    0x1019F7338,0x10585C820,0x106AE9D74,0x1007D82B4,0x10807B700,
    {0xA9BE4FF4,0xA9017BFD,0x910043FD,0x94FA2A91,0x94FF32BA},
    {0xA9BE4FF4,0xA9017BFD,0x910043FD,0xAA0003F3,0x91052000},
    0x10DD887C8,0x10645F600,0x10DD887D8,0x102EEE870,
    0x818,0xFD0,0x4F8
};
constexpr size_t routingFactorySlot=0x28;
constexpr size_t routingMetadataSlot=0x58;
constexpr uint32_t routingMetadataCode[]={0xF940B000,0xF9400008,0xF9402D02,0xD61F0040};
constexpr size_t audioMetadataApplySlot=0xE8;
constexpr uint32_t audioMetadataApplyCode[]={0xA9BD6FFC,0xA9014FF4};
constexpr uint32_t currentTrackInfoUpdateCode[]={0xA9BC6FFC,0xA90157F6,0xA9024FF4,0xA9037BFD};
constexpr uint32_t createCode[]={0xD10083FF,0xA9017BFD,0x910043FD,0xF9400029,0xF9400048};
constexpr uint32_t moveCode[]={0xA9BE4FF4,0xA9017BFD,0x910043FD,0xAA0003F3};
constexpr uint32_t destroyCode[]={0xA9BE4FF4,0xA9017BFD,0x910043FD,0xAA0003F3,0xA9400801};
constexpr uint32_t copyAudioCode[]={0xA9BE4FF4,0xA9017BFD,0x910043FD};
constexpr uint32_t destroyAudioCode[]={0xA9BE4FF4,0xA9017BFD};
constexpr uint32_t sourceWholeCode[]={0xD100C3FF,0xA9014FF4,0xA9027BFD};
constexpr uint32_t sourceSizedCode[]={0xD10183FF,0xA9025FF8,0xA90357F6};

struct Image {
    uintptr_t base=0;
    const mach_header_64 *header=nullptr;
    const OutgoingProfile *profile=&kProfile9190;
    bool verified=false;
    uintptr_t address(uintptr_t va) const { return base+va-::base; }
    bool contains(uintptr_t p,size_t n,bool code) const {
        if(!verified||!n||p>UINTPTR_MAX-n)return false;
        const auto *command=reinterpret_cast<const uint8_t *>(header+1);
        for(uint32_t i=0;i<header->ncmds;++i){
            const auto *lc=reinterpret_cast<const load_command *>(command);
            if(lc->cmd==LC_SEGMENT_64){
                const auto *segment=reinterpret_cast<const segment_command_64 *>(lc);
                const uintptr_t start=address(segment->vmaddr);
                const bool permission=(segment->initprot&VM_PROT_READ)&&
                    (code?(segment->initprot&VM_PROT_EXECUTE):!(segment->initprot&VM_PROT_EXECUTE));
                if(permission&&p>=start&&p-start<segment->vmsize&&n<=segment->vmsize-(p-start))return true;
            }
            command+=lc->cmdsize;
        }
        return false;
    }
} image;

Image nativeImage(){
    Image result;auto *header=reinterpret_cast<const mach_header_64 *>(_dyld_get_image_header(0));
    if(!header||header->magic!=MH_MAGIC_64||header->filetype!=MH_EXECUTE||header->ncmds>4096||header->sizeofcmds>1024*1024)return result;
    const uint8_t *p=reinterpret_cast<const uint8_t *>(header+1);size_t left=header->sizeofcmds;sg_autodj_profile::Kind kind=sg_autodj_profile::Kind::Unknown;bool text=false;
    for(uint32_t i=0;i<header->ncmds;++i){
        if(left<sizeof(load_command))return Image{};const auto *command=reinterpret_cast<const load_command *>(p);
        if(command->cmdsize<sizeof(load_command)||command->cmdsize>left)return Image{};
        if(command->cmd==LC_UUID){if(command->cmdsize<sizeof(uuid_command))return Image{};kind=sg_autodj_profile::kindForUUID(reinterpret_cast<const uuid_command *>(p)->uuid);}
        if(command->cmd==LC_SEGMENT_64){if(command->cmdsize<sizeof(segment_command_64))return Image{};const auto *segment=reinterpret_cast<const segment_command_64 *>(p);if(!std::strncmp(segment->segname,"__TEXT",16))text=segment->vmaddr==::base;}
        p+=command->cmdsize;left-=command->cmdsize;
    }
    if(kind==sg_autodj_profile::Kind::Spotify9190)result.profile=&kProfile9190;
    else if(kind==sg_autodj_profile::Kind::Spotify924)result.profile=&kProfile924;
    result.header=header;result.base=reinterpret_cast<uintptr_t>(header);result.verified=kind!=sg_autodj_profile::Kind::Unknown&&text;return result;
}
template<class T> bool readAt(uintptr_t p,size_t offset,T &out){
    if(!p||p>UINTPTR_MAX-offset||p+offset>UINTPTR_MAX-sizeof(T))return false;
    vm_size_t copied=0;return vm_read_overwrite(mach_task_self(),p+offset,sizeof(T),reinterpret_cast<vm_address_t>(&out),&copied)==KERN_SUCCESS&&copied==sizeof(T);
}
bool hasTable(uintptr_t object,uintptr_t table){uintptr_t value=0;return readAt(object,0,value)&&value==image.address(table);}
template<size_t N> bool verifiedCode(uintptr_t va,const uint32_t(&words)[N]){
    const uintptr_t target=image.address(va);return image.contains(target,sizeof(words),true)&&!std::memcmp(reinterpret_cast<const void *>(target),words,sizeof(words));
}
bool replaceSlot(uintptr_t address,uintptr_t expected,uintptr_t replacement){
    vm_address_t region=address;vm_size_t size=0;vm_region_basic_info_data_64_t info={};
    mach_msg_type_number_t count=VM_REGION_BASIC_INFO_COUNT_64;mach_port_t object=MACH_PORT_NULL;
    const kern_return_t kr=vm_region_64(mach_task_self(),&region,&size,VM_REGION_BASIC_INFO_64,reinterpret_cast<vm_region_info_t>(&info),&count,&object);
    if(object)mach_port_deallocate(mach_task_self(),object);
    if(kr!=KERN_SUCCESS||size<sizeof(uintptr_t)||address<region||address-region>size-sizeof(uintptr_t)||(info.protection&VM_PROT_EXECUTE)||!(info.protection&VM_PROT_READ))return false;
    const vm_address_t page=address&~(static_cast<vm_address_t>(vm_page_size)-1);
    if(vm_protect(mach_task_self(),page,vm_page_size,FALSE,info.protection|VM_PROT_WRITE|VM_PROT_COPY)!=KERN_SUCCESS)return false;
    const uintptr_t original=expected;const bool changed=__atomic_compare_exchange_n(reinterpret_cast<uintptr_t *>(address),&expected,replacement,false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE);
    const bool restored=vm_protect(mach_task_self(),page,vm_page_size,FALSE,info.protection)==KERN_SUCCESS;
    if(!restored&&changed){uintptr_t ours=replacement;__atomic_compare_exchange_n(reinterpret_cast<uintptr_t *>(address),&ours,original,false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE);vm_protect(mach_task_self(),page,vm_page_size,FALSE,info.protection);}
    return changed&&restored;
}
template<class Entry,size_t N> bool installOptionalObserver(uintptr_t table,size_t offset,uintptr_t entry,const uint32_t(&code)[N],Entry observer,std::atomic<Entry>&original){
    const uintptr_t slot=image.address(table)+offset,target=image.address(entry);uintptr_t actual=0;uint32_t words[N]={};
    if(!image.contains(slot,8,false)||!image.contains(target,sizeof(code),true)||!readAt(slot,0,actual)||!readAt(target,0,words)||std::memcmp(words,code,sizeof(code)))return false;
    const uintptr_t forwarding=reinterpret_cast<uintptr_t>(observer);
    if(actual==forwarding)return original.load(std::memory_order_acquire)==reinterpret_cast<Entry>(target);
    if(actual!=target)return false;
    original.store(reinterpret_cast<Entry>(target),std::memory_order_release);return replaceSlot(slot,target,forwarding);
}

using MetadataRow=std::pair<std::string,std::string>;
struct MetadataHeader{uintptr_t begin=0;size_t count=0,capacity=0;};
static_assert(sizeof(MetadataRow)==0x30,"native metadata string row");
static_assert(sizeof(MetadataHeader)==0x18,"native metadata header");
bool readString(uintptr_t address,size_t limit,std::string &out){
    uint8_t value[24]={};if(!readAt(address,0,value))return false;uintptr_t data=address;size_t length=value[23];
    if(length&0x80){std::memcpy(&data,value,8);std::memcpy(&length,value+8,8);}else if(length>22)return false;
    if(length>limit||(length&&(!data||data>UINTPTR_MAX-length)))return false;out.resize(length);if(!length)return true;
    vm_size_t copied=0;return vm_read_overwrite(mach_task_self(),data,length,reinterpret_cast<vm_address_t>(out.data()),&copied)==KERN_SUCCESS&&copied==length&&out.find('\0')==std::string::npos;
}
bool readMetadata(uintptr_t map,std::vector<MetadataRow>&rows){
    MetadataHeader header;if(!readAt(map,0,header)||header.count>256||(header.count&&(!header.begin||header.begin%8||header.count>(UINTPTR_MAX-header.begin)/sizeof(MetadataRow))))return false;
    rows.reserve(header.count);for(size_t i=0,total=0;i<header.count;++i){const uintptr_t row=header.begin+i*sizeof(MetadataRow);std::string key,value;
        if(!readString(row,512,key)||!readString(row+0x18,65536,value)||key.empty()||(!rows.empty()&&rows.back().first>=key)||key.size()+value.size()>512*1024-total)return false;
        total+=key.size()+value.size();rows.emplace_back(std::move(key),std::move(value));}return true;
}
struct Snapshot {
    bool playerVerified = false, attemptedKnown = false, attacherVerified = false;
    bool fadeMetadataKnown = false;
    uint64_t attempted = 0;
    int32_t incoming = 0, outgoing = 0;
    uint8_t outgoingPresent = 0;
    int32_t inStart = 0, outStart = 0, inDuration = 0, outDuration = 0;
    uint8_t inStartPresent = 0, outStartPresent = 0, inDurationPresent = 0, outDurationPresent = 0;
    bool nativeRendererSettingsKnown = false, nativeRendererSettingsSamplesMatch = false;
    uint8_t nativeGapless = 0, nativeCrossfade = 0;
    int64_t nativeCrossfadeDurationMs = 0;
    uintptr_t pendingProviderTableOffset = 0;
    uintptr_t pendingProviderEntryOffset = 0;
    uintptr_t advanceProviderTableOffset = 0;
    uintptr_t advanceProviderEntryOffset = 0;
    int64_t timelinePrepareOffsetMs = 0, timelineTriggerOffsetMs = 0;
    bool timelinePrepareOffsetKnown = false, timelineTriggerOffsetKnown = false;
#if SG_DRIVER
    struct CutoffRange { double start, end; };
    bool outgoingCutoffKnown = false, outgoingCutoffRangesKnown = false;
    size_t outgoingCutoffSegmentCount = 0;
    CutoffRange outgoingCutoffRanges[8]{};
    struct CompiledCutoffPoint { int64_t numerator, denominator; float value; int32_t interpolation; };
    bool compiledCutoffKnown = false, compiledCutoffPointsKnown = false;
    size_t compiledCutoffPointCount = 0;
    CompiledCutoffPoint compiledCutoffPoints[24]{};
#endif
};
static_assert(__atomic_always_lock_free(sizeof(uint8_t),nullptr),"native byte loads must be lock-free");
static_assert(__atomic_always_lock_free(sizeof(int64_t),nullptr),"native duration loads must be lock-free");
void snapshotFadeMetadata(uintptr_t metadata, Snapshot &s) {
    // Parser105763400..488 uses int32 values plus separate presence bytes.
    // Read values only when present; absent and explicit zero stay distinct.
    struct OptionalField { size_t valueOffset, presenceOffset; int32_t *value; uint8_t *presence; };
    OptionalField fields[] = {
        {0x0C,0x10,&s.inStart,&s.inStartPresent},
        {0x1C,0x20,&s.outStart,&s.outStartPresent},
        {0x24,0x28,&s.inDuration,&s.inDurationPresent},
        {0x2C,0x30,&s.outDuration,&s.outDurationPresent}};
    for (const auto &f : fields) {
        if (!readAt(metadata,f.presenceOffset,*f.presence) || *f.presence > 1 ||
            (*f.presence && !readAt(metadata,f.valueOffset,*f.value))) return;
    }
    s.fadeMetadataKnown = true;
}
void snapshotTimelineOffsets(uintptr_t attacher, Snapshot &s) {
    // 100408098 compares native progress with these separate time values.
    // 109674734 copies explicit options as a numerator with denominator 1000.
    // A different denominator can describe a default or a different time base.
    struct Offset { int64_t value; int64_t denominator; };
    Offset offsets[2]{};
    if (!readAt(attacher,0xCD8,offsets)) return;
    constexpr int64_t maxMs=86400000;
    if (offsets[0].denominator==1000 && offsets[0].value>=-maxMs && offsets[0].value<=maxMs) {
        s.timelinePrepareOffsetMs=offsets[0].value;
        s.timelinePrepareOffsetKnown=true;
    }
    if (offsets[1].denominator==1000 && offsets[1].value>=-maxMs && offsets[1].value<=maxMs) {
        s.timelineTriggerOffsetMs=offsets[1].value;
        s.timelineTriggerOffsetKnown=true;
    }
}
#if SG_DRIVER
struct NativeVector { uintptr_t begin, end, capacity; };
bool readCurveVector(uintptr_t object, size_t offset, size_t stride, NativeVector &vector, size_t &count) {
    if (!readAt(object, offset, vector) || vector.begin > vector.end || vector.end > vector.capacity ||
        (vector.begin % alignof(double)) || (vector.capacity - vector.begin) % stride ||
        (vector.end - vector.begin) % stride || (vector.end - vector.begin) / stride > 256) return false;
    count = (vector.end - vector.begin) / stride;
    return true;
}
bool curveVectorUnchanged(uintptr_t object, size_t offset, const NativeVector &vector) {
    NativeVector check{};
    return readAt(object, offset, check) && check.begin == vector.begin &&
        check.end == vector.end && check.capacity == vector.capacity;
}
void snapshotOutgoingCutoff(uintptr_t metadata, Snapshot &s) {
    // The AudioMetadata parser at 10576407c moves the outgoing filter group
    // into +0x220. The serializer at 109964adc reads its first vector as
    // cutoff, with 32-byte records and doubles at +0 and +8 (109964678).
    uint8_t present = 0;
    if (!readAt(metadata, 0x258, present) || present > 1) return;
    if (!present) {
        s.outgoingCutoffKnown = true;
        return;
    }
    constexpr size_t stride = 0x20;
    NativeVector vector{};
    size_t count = 0;
    if (!readCurveVector(metadata, 0x220, stride, vector, count)) return;
    const bool readRanges = count > 0 && count <= sizeof(s.outgoingCutoffRanges) / sizeof(s.outgoingCutoffRanges[0]);
    if (readRanges) {
        for (size_t i = 0; i < count; ++i) {
            auto &range = s.outgoingCutoffRanges[i];
            if (!readAt(vector.begin, i * stride, range) || !std::isfinite(range.start) ||
                !std::isfinite(range.end) || range.start > range.end) return;
        }
    }
    if (!curveVectorUnchanged(metadata, 0x220, vector) ||
        !readAt(metadata, 0x258, present) || present != 1) return;
    s.outgoingCutoffKnown = true;
    s.outgoingCutoffSegmentCount = count;
    s.outgoingCutoffRangesKnown = readRanges;
}
void snapshotCompiledCutoff(uintptr_t attacher, Snapshot &s) {
    // 10564EEE4 copies the filter cutoff envelope into this attacher vector.
    // The comparison at 1096750F0 steps 0x18 bytes. 102EE4044 compares
    // the rational time, float value and interpolation in each point.
    constexpr size_t stride = 0x18, offset = 0x868;
    static_assert(sizeof(Snapshot::CompiledCutoffPoint) == stride, "compiled filter point ABI");
    uintptr_t renderOwner = 0;
    NativeVector vector{};
    size_t count = 0;
    if (!readAt(attacher, 0x838, renderOwner) || !renderOwner ||
        !readCurveVector(attacher, offset, stride, vector, count)) return;
    const bool readPoints = count > 0 && count <= sizeof(s.compiledCutoffPoints) / sizeof(s.compiledCutoffPoints[0]);
    if (readPoints) {
        const vm_size_t bytes = count * stride;
        vm_size_t copied = 0;
        if (vm_read_overwrite(mach_task_self(), vector.begin, bytes,
                reinterpret_cast<vm_address_t>(s.compiledCutoffPoints), &copied) != KERN_SUCCESS ||
            copied != bytes) return;
    }
    uintptr_t checkOwner = 0;
    if (!curveVectorUnchanged(attacher, offset, vector) ||
        !readAt(attacher, 0x838, checkOwner) || checkOwner != renderOwner) return;
    s.compiledCutoffKnown = true;
    s.compiledCutoffPointCount = count;
    s.compiledCutoffPointsKnown = readPoints;
}
#endif
Snapshot snapshotPlayer(uintptr_t player, uintptr_t expectedContext = 0, uintptr_t expectedAttacher = 0) {
    Snapshot s;
    const auto &prof=*image.profile;
    if (!hasTable(player, prof.playerTable)) return s;
    s.playerVerified = true;
    s.attemptedKnown = readAt(player,0x1390,s.attempted);
    uintptr_t context = 0, attacher = 0;
    if (!readAt(player,0xE28,context) || (expectedContext && context!=expectedContext) ||
        !readAt(context,0x10,attacher) || (expectedAttacher && attacher!=expectedAttacher) ||
        !hasTable(attacher,prof.attacherTable)) return s;
    if (!readAt(attacher,0x850,s.incoming) || !readAt(attacher,0x858,s.outgoingPresent) || s.outgoingPresent > 1) return s;
    if (s.outgoingPresent && !readAt(attacher,0x854,s.outgoing)) return s;
    s.attacherVerified = true;
    snapshotTimelineOffsets(attacher,s);
    if (attacher <= UINTPTR_MAX - 0x68) {
        snapshotFadeMetadata(attacher+0x68,s);
#if SG_DRIVER
        snapshotOutgoingCutoff(attacher+0x68,s);
        snapshotCompiledCutoff(attacher,s);
#endif
    }
    return s;
}

NSDictionary *snapshotDictionary(const Snapshot &s) {
    NSMutableDictionary *d = [@{@"timing":@"before-original-call", @"coherentAtomicSnapshot":@NO, @"playerVerified":@(s.playerVerified),
        @"attemptedKnown":@(s.attemptedKnown), @"attacherVerified":@(s.attacherVerified),
        @"fadeMetadataKnown":@(s.fadeMetadataKnown), @"nativeRendererSettingsKnown":@(s.nativeRendererSettingsKnown),
        @"nativeRendererSettingsSamplesMatch":@(s.nativeRendererSettingsSamplesMatch)} mutableCopy];
#if SG_DRIVER
    d[@"outgoingCutoffKnown"] = @(s.outgoingCutoffKnown);
    if (s.outgoingCutoffKnown) d[@"outgoingCutoffSegmentCount"] = @(s.outgoingCutoffSegmentCount);
    if (s.outgoingCutoffRangesKnown) {
        auto *ranges = [NSMutableArray arrayWithCapacity:s.outgoingCutoffSegmentCount];
        for (size_t i = 0; i < s.outgoingCutoffSegmentCount; ++i) {
            const auto &range = s.outgoingCutoffRanges[i];
            [ranges addObject:@[@(range.start), @(range.end)]];
        }
        d[@"outgoingCutoffRanges"] = ranges;
    }
    d[@"compiledCutoffKnown"] = @(s.compiledCutoffKnown);
    if (s.compiledCutoffKnown) d[@"compiledCutoffPointCount"] = @(s.compiledCutoffPointCount);
    if (s.compiledCutoffPointsKnown) {
        auto *points = [NSMutableArray arrayWithCapacity:s.compiledCutoffPointCount];
        for (size_t i = 0; i < s.compiledCutoffPointCount; ++i) {
            const auto &point = s.compiledCutoffPoints[i];
            id time = point.denominator > 0 ? @((double)point.numerator / point.denominator) : NSNull.null;
            id value = std::isfinite(point.value) ? @(point.value) : NSNull.null;
            [points addObject:@{@"seconds": time, @"value": value, @"interpolation": @(point.interpolation),
                                @"timeNumerator": @(point.numerator), @"timeDenominator": @(point.denominator)}];
        }
        d[@"compiledCutoffPoints"] = points;
    }
#endif
    if (s.nativeRendererSettingsKnown) {
        d[@"nativeRendererGapless"] = @(s.nativeGapless != 0);
        d[@"nativeRendererCrossfade"] = @(s.nativeCrossfade != 0);
        d[@"nativeRendererCrossfadeDurationMs"] = @(s.nativeCrossfadeDurationMs);
    }
    if (s.pendingProviderTableOffset) d[@"pendingProviderTableOffset"] = @(s.pendingProviderTableOffset);
    if (s.pendingProviderEntryOffset) d[@"pendingProviderEntryOffset"] = @(s.pendingProviderEntryOffset);
    if (s.advanceProviderTableOffset) d[@"advanceProviderTableOffset"] = @(s.advanceProviderTableOffset);
    if (s.advanceProviderEntryOffset) d[@"advanceProviderEntryOffset"] = @(s.advanceProviderEntryOffset);
    if (s.timelinePrepareOffsetKnown) d[@"timelinePrepareOffsetMs"] = @(s.timelinePrepareOffsetMs);
    if (s.timelineTriggerOffsetKnown) d[@"timelineTriggerOffsetMs"] = @(s.timelineTriggerOffsetMs);
    if (s.attemptedKnown) d[@"attemptedModeBits"] = @(s.attempted);
    if (s.attacherVerified) {
        d[@"incomingMode"] = @(s.incoming); d[@"outgoingModePresent"] = @(s.outgoingPresent == 1);
        if (s.outgoingPresent) d[@"outgoingMode"] = @(s.outgoing);
    }
    if (s.fadeMetadataKnown) {
        d[@"inStartPresent"] = @(s.inStartPresent == 1);
        d[@"outStartPresent"] = @(s.outStartPresent == 1);
        d[@"inDurationPresent"] = @(s.inDurationPresent == 1);
        d[@"outDurationPresent"] = @(s.outDurationPresent == 1);
        if (s.inStartPresent) d[@"inStartMs"] = @(s.inStart);
        if (s.outStartPresent) d[@"outStartMs"] = @(s.outStart);
        if (s.inDurationPresent) d[@"inDurationMs"] = @(s.inDuration);
        if (s.outDurationPresent) d[@"outDurationMs"] = @(s.outDuration);
    }
    return d;
}

struct RoutingHandles{std::shared_ptr<void> router,auxiliary;};
static_assert(sizeof(RoutingHandles)==0x20,"native routing factory result");
using RoutingFactoryRead=RoutingHandles(*)(const void *);using RoutingMetadataApply=void(*)(void *,const void *);
using AudioMetadataApply=void(*)(void *,const void *);
// The native owning pointer uses an indirect x8 result. Keep this result
// nontrivial so the compiler preserves that ABI at the forwarding boundary.
struct SourcePCMResult { uintptr_t packet; ~SourcePCMResult() {} };
static_assert(sizeof(SourcePCMResult)==sizeof(uintptr_t),"native source result layout");
using SourceWholeRead=SourcePCMResult(*)(void *);
using SourceSizedRead=SourcePCMResult(*)(void *,size_t);
std::atomic<RoutingFactoryRead> originalRoutingFactoryRead{nullptr};std::atomic<RoutingMetadataApply> originalRoutingMetadataApply{nullptr};
std::atomic<AudioMetadataApply> originalAudioMetadataApply{nullptr};
std::atomic<SourceWholeRead> originalSourceWholeRead{nullptr};
std::atomic<SourceSizedRead> originalSourceSizedRead{nullptr};
std::atomic<SGAutoDJSourcePCMObserver> sourcePCMObserver{nullptr};
std::atomic<BOOL (*)(void)> sourcePCMIsActive{nullptr};
std::atomic<bool> routingFactoryInstalled{false},routingMetadataInstalled{false};
std::atomic<bool> audioMetadataApplyInstalled{false};
uintptr_t recognizedAudioMetadataBridge=0; // routingInstallLock protects bridge registration.
std::atomic<uint64_t> routingFactoryReads{0},routingMetadataCalls{0},outgoingRefreshesProjected{0},outgoingAudioTimingProjected{0};
std::mutex routingInstallLock;
// The two verified readers return ownership of this packet to their caller.
// The packet and its PCM remain readable until that caller disposes of it.
void observeSourcePCMResult(uintptr_t source,const SourcePCMResult &result) {
    const auto observer=sourcePCMObserver.load(std::memory_order_acquire);
    const auto active=sourcePCMIsActive.load(std::memory_order_relaxed);
    if (!observer || !active || !active() || !source || !result.packet) return;
    const auto *packet=reinterpret_cast<const uintptr_t *>(result.packet);
    const uintptr_t address=packet[3];
    const size_t scalarCount=packet[4];
    if (!address || address%alignof(float) || !scalarCount || scalarCount>16384 || scalarCount%2 ||
        address>UINTPTR_MAX-scalarCount*sizeof(float)) return;
    observer(source,reinterpret_cast<const float *>(address),scalarCount/2,mach_absolute_time());
}
SourcePCMResult observeSourceWholeRead(void *source){
    SourcePCMResult result=originalSourceWholeRead.load(std::memory_order_acquire)(source);
    observeSourcePCMResult(reinterpret_cast<uintptr_t>(source),result);
    return result;
}
SourcePCMResult observeSourceSizedRead(void *source,size_t requested){
    SourcePCMResult result=originalSourceSizedRead.load(std::memory_order_acquire)(source,requested);
    observeSourcePCMResult(reinterpret_cast<uintptr_t>(source),result);
    return result;
}
static_assert(std::is_same<decltype(&observeSourceWholeRead), SourceWholeRead>::value, "whole source ABI");
static_assert(std::is_same<decltype(&observeSourceSizedRead), SourceSizedRead>::value, "sized source ABI");
struct RoutingObservation{std::mutex lock;std::weak_ptr<void>owner;uint64_t updateThread=0;bool multipleThreads=false;};
RoutingObservation&routingObservation(){static RoutingObservation value;return value;}
uint64_t currentThreadID(){uint64_t value=0;return pthread_threadid_np(nullptr,&value)==0?value:0;}
RoutingHandles observeRoutingFactoryRead(const void*self){
    RoutingHandles handles=originalRoutingFactoryRead.load(std::memory_order_acquire)(self);
    const auto &prof=*image.profile;
    if(hasTable(reinterpret_cast<uintptr_t>(self),prof.routingFactoryTable)&&hasTable(reinterpret_cast<uintptr_t>(handles.router.get()),prof.routingPlayerTable)){
        auto&o=routingObservation();std::unique_lock<std::mutex>lock(o.lock,std::try_to_lock);if(lock.owns_lock()){
            if(o.owner.owner_before(handles.router)||handles.router.owner_before(o.owner)||o.owner.lock().get()!=handles.router.get()){o.owner=handles.router;o.updateThread=0;o.multipleThreads=false;}
            routingFactoryReads.fetch_add(1,std::memory_order_relaxed);}}
    return handles;
}
struct OutgoingRoute{std::shared_ptr<void>owner;uintptr_t outer=0,update=0;std::string uri,uid;};
bool readOutgoingRoute(OutgoingRoute&route,NSMutableDictionary*report){
    const auto &prof=*image.profile;
    uint64_t observedThread=0;{auto&o=routingObservation();std::unique_lock<std::mutex>lock(o.lock,std::try_to_lock);if(!lock.owns_lock())return false;
        route.owner=o.owner.lock();report[@"multipleMetadataUpdateThreads"]=@(o.multipleThreads);if(!o.multipleThreads)observedThread=o.updateThread;}
    report[@"liveRoutingOwner"]=@(route.owner!=nullptr);report[@"updateThreadObserved"]=@(observedThread!=0);
    const bool sameThread=observedThread&&observedThread==currentThreadID();report[@"onMetadataUpdateThread"]=@(sameThread);if(!route.owner||!sameThread)return false;
    const auto router=reinterpret_cast<uintptr_t>(route.owner.get());uint8_t active=0;
    if(!hasTable(router,prof.routingPlayerTable)||!readAt(router,0x160,route.outer)||!hasTable(route.outer,prof.outerTable)||
       !readAt(image.address(prof.outerTable),0x58,route.update)||route.update!=image.address(prof.currentTrackInfoUpdate)||
       !verifiedCode(prof.currentTrackInfoUpdate,currentTrackInfoUpdateCode)||!readAt(route.outer,prof.outerActiveOffset,active)||active!=1)return false;
    report[@"activeTrackInfoSlotVerified"]=@YES;
    return route.outer<=UINTPTR_MAX-(prof.outerOverlayOffset+0x30)&&readString(route.outer+0x200,36,route.uri)&&readString(route.outer+0x218,256,route.uid);
}
Snapshot outgoingSnapshot(const OutgoingRoute&route){const auto &prof=*image.profile;uintptr_t engine=0,player=0;if(!readAt(route.outer,0x10,engine)||!hasTable(engine,prof.engineTable)||!readAt(engine,0x778,player))return{};return snapshotPlayer(player);}
bool outgoingKey(const std::string&key){return key.compare(0,sizeof("audio.fade_out_")-1,"audio.fade_out_")==0;}
std::vector<MetadataRow>outgoingFields(const std::vector<MetadataRow>&rows){std::vector<MetadataRow>fields;for(const auto&row:rows)if(outgoingKey(row.first))fields.push_back(row);return fields;}
NSDictionary *outgoingFieldsDictionary(const std::vector<MetadataRow>&rows){
    auto *result=[NSMutableDictionary dictionary];
    for(const auto&row:rows){
        if(!outgoingKey(row.first))continue;
        NSString *key=[[NSString alloc]initWithBytes:row.first.data() length:row.first.size() encoding:NSUTF8StringEncoding];
        NSString *value=[[NSString alloc]initWithBytes:row.second.data() length:row.second.size() encoding:NSUTF8StringEncoding];
        if(!key||!value)return nil;
        result[key]=value;
    }
    return [result copy];
}
#if SG_DRIVER
NSDictionary *determineSourceReadback(const OutgoingRoute &route, NSDictionary *expected) {
    // The outer player's determine routine at 1025AF9D0 parses its source
    // map at +0x1C0, separately from the live TrackInfo map at +0x230.
    std::vector<MetadataRow> source;
    if (!readMetadata(route.outer + 0x1C0, source)) return @{@"known": @NO};
    NSDictionary *fields = outgoingFieldsDictionary(source);
    if (!fields) return @{@"known": @NO};
    const NSArray<NSString *> *keys = @[@"audio.fade_out_start_time", @"audio.fade_out_duration",
        @"audio.fade_out_filter_cutoff_curves"];
    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    for (NSString *key in keys) {
        if (fields[key]) values[key] = fields[key];
    }
    return @{@"known": @YES, @"outgoingFields": values,
        @"matchesSelectedOutgoingFields": @([fields isEqualToDictionary:expected])};
}
enum class EarlyFilterProjection { native, projected, unverified };
EarlyFilterProjection applyEarlyFilterAudition(std::vector<MetadataRow>&fields) {
    // The held Core recipe can contain the early sweep while the native
    // TrackInfo materializer emits catalogue filter 6. Only replace that
    // observed curve. The existing lease owns and restores the exact row.
    constexpr auto stock = R"([{"start_point":0,"end_point":0.5,"fade_curve":[{"x":0,"y":0.5},{"x":1,"y":0.5}]},{"start_point":0.5,"end_point":1,"fade_curve":[{"x":0,"y":0.5},{"x":0,"y":0.5},{"x":1,"y":1},{"x":1,"y":1}]}])";
    constexpr auto sweep = R"([{"start_point":0,"end_point":0.1,"fade_curve":[{"x":0,"y":0.5},{"x":1,"y":0.5}]},{"start_point":0.1,"end_point":0.53,"fade_curve":[{"x":0,"y":0.5},{"x":1,"y":1}]},{"start_point":0.53,"end_point":1,"fade_curve":[{"x":0,"y":1},{"x":1,"y":1}]}])";
    auto cutoff = std::find_if(fields.begin(), fields.end(), [](const MetadataRow &row) {
        return row.first == "audio.fade_out_filter_cutoff_curves";
    });
    if (cutoff == fields.end()) return EarlyFilterProjection::unverified;
    if (cutoff->second == sweep) return EarlyFilterProjection::native;
    if (cutoff->second != stock) return EarlyFilterProjection::unverified;
    cutoff->second = sweep;
    return EarlyFilterProjection::projected;
}
#endif
NSDictionary *reconcileUnchangedOutgoing(const OutgoingRoute&route,NSDictionary*receipt,const Snapshot&active,bool timingRetained){
    // No lease was created for an already matching native plan. Prove its
    // recipe map again independently: protected timing can outlive the map.
    std::vector<MetadataRow>live,overlay;NSDictionary *expected=receipt[@"expectedOutgoingFields"];
    const bool mapRetained=[expected isKindOfClass:NSDictionary.class]&&expected.count>0&&
        readMetadata(route.outer+0x230,live)&&readMetadata(route.outer+image.profile->outerOverlayOffset,overlay)&&outgoingFields(overlay).empty()&&
        [outgoingFieldsDictionary(live)isEqualToDictionary:expected];
    return @{@"retained":@(mapRetained&&timingRetained),@"timingRetained":@(timingRetained),
        @"recipeMetadataRetained":@(mapRetained),@"effectRenderVerified":@NO,@"active":snapshotDictionary(active)};
}
struct OutgoingLease{
    std::weak_ptr<void>owner;uintptr_t outer=0;uint64_t revision=0;std::string uri,uid;
    std::vector<MetadataRow>baseline,written;bool rollbackRequested=false;Snapshot baselineTiming,projectedTiming;
#if SG_DRIVER
    bool auditionDetermine=false;
#endif
};
OutgoingLease&outgoingLease(){static OutgoingLease lease;return lease;}
std::atomic<bool>outgoingOwned{false};std::atomic<const char*>outgoingResult{"idle"};std::mutex outgoingLeaseLock;
struct OutgoingTimingLease{std::weak_ptr<void>owner;uintptr_t outer=0;uint64_t revision=0;std::string uri,uid;Snapshot baselineTiming,projectedTiming;};
std::shared_ptr<const OutgoingTimingLease>outgoingTimingLease;
void replaceOutgoingFields(std::vector<MetadataRow>&rows,const std::vector<MetadataRow>&replacement){
    rows.erase(std::remove_if(rows.begin(),rows.end(),[](const MetadataRow&row){return outgoingKey(row.first);}),rows.end());
    rows.insert(rows.end(),replacement.begin(),replacement.end());std::sort(rows.begin(),rows.end());
}
// The routing callback borrows a Source. The active slot also starts with
// a Source, but only the active TrackInfo has a suffix beyond its first Source
// bytes (0x470 on 9.1.90, 0x4F8 on 9.2.4). The native update copies the Source into its active TrackInfo.
template<class Forward>bool dispatchTrackSource(const void*source,const std::vector<MetadataRow>&rows,uint64_t revision,Forward forward){
    const auto &prof=*image.profile;
    if(!verifiedCode(prof.copySource,prof.copySourceCode)||!verifiedCode(prof.destroySource,prof.destroySourceCode)||!verifiedCode(prof.metadataCreate,createCode)||!verifiedCode(prof.metadataMove,moveCode)||!verifiedCode(prof.metadataDestroy,destroyCode))return false;
    using Copy=void(*)(void*,const void*);using Create=void(*)(void*,const MetadataRow*const*,const MetadataRow*const*);using Move=void(*)(void*,void*);using Destroy=void(*)(void*);
    struct NativeObject{void*bytes;Destroy destroy;bool live=false;~NativeObject()noexcept{if(live)destroy(bytes);}};
    alignas(16)uint8_t track[0x4F8]{};MetadataHeader map;NativeObject clone{track,reinterpret_cast<Destroy>(image.address(prof.destroySource))};
    NativeObject replacement{&map,reinterpret_cast<Destroy>(image.address(prof.metadataDestroy))};reinterpret_cast<Copy>(image.address(prof.copySource))(track,source);clone.live=true;
    const MetadataRow*begin=rows.data(),*end=begin+rows.size();reinterpret_cast<Create>(image.address(prof.metadataCreate))(&map,&begin,&end);replacement.live=true;
    reinterpret_cast<Move>(image.address(prof.metadataMove))(track+0x30,&map);std::vector<MetadataRow>copied;
    if(!readMetadata(reinterpret_cast<uintptr_t>(track)+0x30,copied)||copied!=rows||revision!=SGAutoDJControlEpochRead())return false;
    forward(track);return true;
}
bool dispatchActiveTrackInfo(const OutgoingRoute&route,const std::vector<MetadataRow>&rows,uint64_t revision){
    return dispatchTrackSource(reinterpret_cast<const void*>(route.outer+0x200),rows,revision,[&](const void*track){reinterpret_cast<RoutingMetadataApply>(route.update)(reinterpret_cast<void*>(route.outer),track);});
}
bool forwardOwnedOutgoingTrackInfo(void*self,const void*trackInfo,RoutingMetadataApply original);
bool forwardOwnedAudioTiming(void*self,const void*metadata,AudioMetadataApply original){
    const auto &prof=*image.profile;
    if(!outgoingOwned.load(std::memory_order_acquire)||!self||!metadata||!original||!hasTable(reinterpret_cast<uintptr_t>(self),prof.playerTable))return false;
    std::unique_lock<std::mutex>leaseLock(outgoingLeaseLock,std::try_to_lock);if(!leaseLock.owns_lock()||outgoingLease().rollbackRequested)return false;
    const auto timing=std::atomic_load_explicit(&outgoingTimingLease,std::memory_order_acquire);
    if(!timing||!outgoingOwned.load(std::memory_order_acquire))return false;const auto&lease=*timing;
    const uint64_t revision=SGAutoDJControlEpochRead();const auto owner=lease.owner.lock();if(!owner||revision!=lease.revision)return false;
    {auto&o=routingObservation();std::unique_lock<std::mutex>ownerLock(o.lock,std::try_to_lock);if(!ownerLock.owns_lock()||o.owner.lock()!=owner)return false;}
    uintptr_t engine=0,player=0,context=0;uint8_t dispatch=0;std::string uri,uid;
    if(!hasTable(lease.outer,prof.outerTable)||!readAt(lease.outer,0x10,engine)||!hasTable(engine,prof.engineTable)||!readAt(engine,0x778,player)||
       player!=reinterpret_cast<uintptr_t>(self)||!hasTable(player,prof.playerTable)||!readAt(player,0x2A2,dispatch)||!(dispatch&1)||
       !readAt(player,0xE28,context)||!context||!readString(lease.outer+0x200,36,uri)||!readString(lease.outer+0x218,256,uid)||uri!=lease.uri||uid!=lease.uid)return false;
    Snapshot incoming;snapshotFadeMetadata(reinterpret_cast<uintptr_t>(metadata),incoming);const auto&baseline=lease.baselineTiming;const auto&selected=lease.projectedTiming;
    if(!incoming.fadeMetadataKnown||!baseline.fadeMetadataKnown||!selected.fadeMetadataKnown||!incoming.outStartPresent||!incoming.outDurationPresent||
       !baseline.outStartPresent||!baseline.outDurationPresent||!selected.outStartPresent||!selected.outDurationPresent||
       incoming.outStart!=baseline.outStart||incoming.outDuration!=baseline.outDuration||(incoming.outStart==selected.outStart&&incoming.outDuration==selected.outDuration))return false;
    if(!verifiedCode(prof.copyAudio,copyAudioCode)||!verifiedCode(prof.destroyAudio,destroyAudioCode))return false;
    using Copy=void(*)(void*,const void*);using Destroy=void(*)(void*);alignas(16)uint8_t projected[0x738]{};
    struct Cleanup{void*value;Destroy destroy;bool live=false;~Cleanup()noexcept{if(live)destroy(value);}}cleanup{projected,reinterpret_cast<Destroy>(image.address(prof.destroyAudio))};
    reinterpret_cast<Copy>(image.address(prof.copyAudio))(projected,metadata);cleanup.live=true;
    std::memcpy(projected+0x1C,&selected.outStart,sizeof(selected.outStart));std::memcpy(projected+0x2C,&selected.outDuration,sizeof(selected.outDuration));
    if(SGAutoDJControlEpochRead()!=revision||!outgoingOwned.load(std::memory_order_acquire)||std::atomic_load_explicit(&outgoingTimingLease,std::memory_order_acquire)!=timing)return false;
    original(self,projected);outgoingAudioTimingProjected.fetch_add(1,std::memory_order_relaxed);return true;
}
void observeRoutingMetadataApply(void*self,const void*trackInfo){
    const auto &prof=*image.profile;
    if(hasTable(reinterpret_cast<uintptr_t>(self),prof.routingPlayerTable)){auto&o=routingObservation();std::unique_lock<std::mutex>lock(o.lock,std::try_to_lock);if(lock.owns_lock()){
        const auto owner=o.owner.lock();if(owner.get()==self){const uint64_t thread=currentThreadID();if(thread){if(o.updateThread&&o.updateThread!=thread)o.multipleThreads=true;o.updateThread=thread;}routingMetadataCalls.fetch_add(1,std::memory_order_relaxed);}}}
    const auto original=originalRoutingMetadataApply.load(std::memory_order_acquire);if(!forwardOwnedOutgoingTrackInfo(self,trackInfo,original))original(self,trackInfo);
}
bool forwardOwnedOutgoingTrackInfo(void*self,const void*trackInfo,RoutingMetadataApply original){
    if(!outgoingOwned.load(std::memory_order_acquire)||!self||!trackInfo)return false;
    std::unique_lock<std::mutex>lock(outgoingLeaseLock,std::try_to_lock);if(!lock.owns_lock()||!outgoingOwned.load())return false;
    const auto&lease=outgoingLease();if(lease.rollbackRequested||lease.revision!=SGAutoDJControlEpochRead()||lease.owner.lock().get()!=self)return false;
    const auto address=reinterpret_cast<uintptr_t>(trackInfo);bool invoked=false;
    try{@autoreleasepool{OutgoingRoute route;auto*witness=[NSMutableDictionary dictionary];std::string uri,uid;std::vector<MetadataRow>incoming,overlay;
        if(!readOutgoingRoute(route,witness)||route.outer!=lease.outer||route.uri!=lease.uri||route.uid!=lease.uid||address>UINTPTR_MAX-0x30||
           !readString(address,36,uri)||!readString(address+0x18,256,uid)||uri!=lease.uri||uid!=lease.uid||!readMetadata(address+0x30,incoming)||
           outgoingFields(incoming)!=lease.baseline||!readMetadata(route.outer+image.profile->outerOverlayOffset,overlay)||!outgoingFields(overlay).empty())return false;
        replaceOutgoingFields(incoming,lease.written);const bool forwarded=dispatchTrackSource(trackInfo,incoming,lease.revision,[&](const void*projected){invoked=true;original(self,projected);});
        if(forwarded)outgoingRefreshesProjected.fetch_add(1,std::memory_order_relaxed);return forwarded;}}
    catch(...){if(invoked)throw;return false;}
}
RoutingHandles observeRoutingFactoryReadAdapter(const void*self){return observeRoutingFactoryRead(self);}
void observeRoutingMetadataApplyAdapter(void*self,const void*info){observeRoutingMetadataApply(self,info);}
void applyActiveAudioMetadata(void*self,const void*metadata){
    const auto original=originalAudioMetadataApply.load(std::memory_order_acquire);
    if(!original)return;
    if(!forwardOwnedAudioTiming(self,metadata,original))original(self,metadata);
}

static_assert(std::is_same<decltype(&applyActiveAudioMetadata),AudioMetadataApply>::value,"active player AudioMetadata ABI");
bool installActiveAudioMetadata(){
    const auto &prof=*image.profile;
    const uintptr_t slot=image.address(prof.playerTable)+audioMetadataApplySlot,target=image.address(prof.audioMetadataApply);
    const uintptr_t hook=reinterpret_cast<uintptr_t>(&applyActiveAudioMetadata);uintptr_t actual=0;
    if(!image.contains(slot,sizeof(uintptr_t),false)||!verifiedCode(prof.audioMetadataApply,audioMetadataApplyCode)||!readAt(slot,0,actual))return false;
    if(actual==hook||(recognizedAudioMetadataBridge&&actual==recognizedAudioMetadataBridge))
        return originalAudioMetadataApply.load(std::memory_order_acquire)==reinterpret_cast<AudioMetadataApply>(target);
    if(actual!=target)return false;
    originalAudioMetadataApply.store(reinterpret_cast<AudioMetadataApply>(target),std::memory_order_release);
    return replaceSlot(slot,target,hook);
}
bool installRouting(){
    std::lock_guard<std::mutex> lock(routingInstallLock);
    if(!image.verified){const Image candidate=nativeImage();if(!candidate.verified)return false;image=candidate;}
    const auto &prof=*image.profile;
    const bool factory=installOptionalObserver(prof.routingFactoryTable,routingFactorySlot,prof.routingFactoryGetter,prof.routingFactoryCode,&observeRoutingFactoryReadAdapter,originalRoutingFactoryRead);
    routingFactoryInstalled.store(factory,std::memory_order_release);
    const bool metadata=installOptionalObserver(prof.routingPlayerTable,routingMetadataSlot,prof.routingMetadataUpdate,routingMetadataCode,&observeRoutingMetadataApplyAdapter,originalRoutingMetadataApply);
    routingMetadataInstalled.store(metadata,std::memory_order_release);
    const bool activeMetadata=installActiveAudioMetadata();
    audioMetadataApplyInstalled.store(activeMetadata,std::memory_order_release);
    return factory&&metadata&&activeMetadata;
}
Snapshot outgoingSnapshotForRoute(const OutgoingRoute&route){return outgoingSnapshot(route);}
}

BOOL SGAutoDJOutgoingTransitionForwardOwnedAudioTiming(void*self,const void*metadata,void(*original)(void*,const void*)){
    return forwardOwnedAudioTiming(self,metadata,original)?YES:NO;
}
uintptr_t SGAutoDJOutgoingTransitionAudioMetadataApplyHook(void){
    return reinterpret_cast<uintptr_t>(&applyActiveAudioMetadata);
}
BOOL SGAutoDJOutgoingTransitionRegisterAudioMetadataBridge(uintptr_t observer,uintptr_t forwardsTo){
    std::lock_guard<std::mutex>lock(routingInstallLock);
    const auto &prof=*image.profile;
    const uintptr_t hook=reinterpret_cast<uintptr_t>(&applyActiveAudioMetadata);
    if(!image.verified||!observer||observer==hook||observer==image.address(prof.audioMetadataApply)||forwardsTo!=hook||
       (recognizedAudioMetadataBridge&&recognizedAudioMetadataBridge!=observer)||!installActiveAudioMetadata())return NO;
    const uintptr_t slot=image.address(prof.playerTable)+audioMetadataApplySlot;uintptr_t actual=0;
    if(!readAt(slot,0,actual))return NO;
    if(actual==observer)return recognizedAudioMetadataBridge==observer?YES:NO;
    if(actual!=hook||!replaceSlot(slot,hook,observer))return NO;
    recognizedAudioMetadataBridge=observer;
    return YES;
}
BOOL SGAutoDJOutgoingTransitionPrepareRouting(void){return installRouting()?YES:NO;}
BOOL SGAutoDJInstallSourcePCMObserver(SGAutoDJSourcePCMObserver observer, BOOL (*active)(void)){
    if (!observer || !active) return NO;
    std::lock_guard<std::mutex>lock(routingInstallLock);
    if(!image.verified){const Image candidate=nativeImage();if(!candidate.verified)return NO;image=candidate;}
    const auto installed=sourcePCMObserver.load(std::memory_order_acquire);
    if (installed) return installed==observer && sourcePCMIsActive.load(std::memory_order_relaxed)==active;
    const auto &prof=*image.profile;
    const bool whole=installOptionalObserver(prof.sourceWholeTable,0,prof.sourceWholeEntry,sourceWholeCode,
        &observeSourceWholeRead,originalSourceWholeRead);
    const bool sized=installOptionalObserver(prof.sourceSizedTable,0,prof.sourceSizedEntry,sourceSizedCode,
        &observeSourceSizedRead,originalSourceSizedRead);
    if(!whole||!sized)return NO;
    sourcePCMIsActive.store(active,std::memory_order_relaxed);
    sourcePCMObserver.store(observer,std::memory_order_release);
    return YES;
}
#if SG_DRIVER
BOOL SGAutoDJOutgoingTransitionCompiledCutoff(uintptr_t attacher, uint32_t *pointCount, uint64_t *signature) {
    if (!image.verified || !pointCount || !signature || !hasTable(attacher, image.profile->attacherTable)) return NO;
    Snapshot snapshot;
    snapshotCompiledCutoff(attacher, snapshot);
    if (!snapshot.compiledCutoffKnown ||
        (snapshot.compiledCutoffPointCount && !snapshot.compiledCutoffPointsKnown)) return NO;
    uint64_t hash = UINT64_C(14695981039346656037);
    const auto *data = reinterpret_cast<const uint8_t *>(snapshot.compiledCutoffPoints);
    const size_t length = snapshot.compiledCutoffPointCount * sizeof(snapshot.compiledCutoffPoints[0]);
    for (size_t i = 0; i < length; ++i) hash = (hash ^ data[i]) * UINT64_C(1099511628211);
    *pointCount = static_cast<uint32_t>(snapshot.compiledCutoffPointCount);
    *signature = hash;
    return YES;
}
static std::atomic<uint64_t> determineAuditions{0}, determineAuditionsFreed{0};
static std::atomic<const char *> determineAuditionResult{"idle"};
BOOL SGAutoDJOutgoingTransitionAuditionDetermine(
    uintptr_t outer, uintptr_t engine, const void *nativeOutgoing,
    void (^invoke)(const void *outgoing)) {
    if (!outer || !engine || !nativeOutgoing || !invoke ||
        !outgoingOwned.load(std::memory_order_acquire)) return NO;
    bool forwarded = false;
    try {
        std::unique_lock<std::mutex> lock(outgoingLeaseLock, std::try_to_lock);
        if (!lock.owns_lock()) return NO;
        const auto &lease = outgoingLease();
        const auto revision = SGAutoDJControlEpochRead();
        if (!lease.auditionDetermine || lease.rollbackRequested ||
            lease.revision != revision || lease.outer != outer) return NO;
        OutgoingRoute route;
        uintptr_t currentEngine = 0;
        const auto &prof = *image.profile;
        constexpr uint32_t parseCode[] = {0xD10143FF, 0xA90257F6};
        if (!readOutgoingRoute(route, [NSMutableDictionary dictionary]) || route.outer != outer ||
            route.owner != lease.owner.lock() || route.uri != lease.uri || route.uid != lease.uid ||
            !readAt(outer, 0x10, currentEngine) || currentEngine != engine ||
            !verifiedCode(prof.parseMetadata, parseCode) || !verifiedCode(prof.destroyAudio, destroyAudioCode)) {
            determineAuditionResult.store("engine-or-metadata-thread-unverified");
            return NO;
        }
        Snapshot original;
        snapshotFadeMetadata(reinterpret_cast<uintptr_t>(nativeOutgoing), original);
        std::vector<MetadataRow> source, overlay;
        if (!original.fadeMetadataKnown || original.outStartPresent || original.outDurationPresent ||
            !readMetadata(outer + 0x1C0, source) || !outgoingFields(source).empty() ||
            !readMetadata(outer + prof.outerOverlayOffset, overlay) || !outgoingFields(overlay).empty()) {
            determineAuditionResult.store("native-outgoing-fields-present-or-unverified");
            return NO;
        }
        replaceOutgoingFields(source, lease.written);
        if (source.empty() || source.size() > 256) return NO;
        using Parser = void *(*)(void *, const MetadataHeader *, const MetadataHeader *);
        using Destroy = void (*)(void *);
        struct ParsedMetadata {
            alignas(16) uint8_t bytes[0x738]{};
            Destroy destroy;
            bool live = false;
            bool used = false;
            ~ParsedMetadata() {
                if (live) destroy(bytes);
                if (used) determineAuditionsFreed.fetch_add(1, std::memory_order_relaxed);
            }
        } parsed{{}, reinterpret_cast<Destroy>(image.address(prof.destroyAudio))};
        // The verified parser copies both input spans before merging them.
        const MetadataHeader sourceSpan{reinterpret_cast<uintptr_t>(source.data()), source.size(), source.size()};
        const MetadataHeader overlaySpan{reinterpret_cast<uintptr_t>(overlay.data()), overlay.size(), overlay.size()};
        auto *result = reinterpret_cast<Parser>(image.address(prof.parseMetadata))(parsed.bytes, &sourceSpan, &overlaySpan);
        parsed.live = true;
        Snapshot selected;
        const auto address = reinterpret_cast<uintptr_t>(parsed.bytes);
        snapshotFadeMetadata(address, selected);
        snapshotOutgoingCutoff(address, selected);
        if (result != parsed.bytes || !selected.fadeMetadataKnown || !selected.outStartPresent ||
            !selected.outDurationPresent || selected.outStart != lease.projectedTiming.outStart ||
            selected.outDuration != lease.projectedTiming.outDuration || !selected.outgoingCutoffRangesKnown ||
            revision != SGAutoDJControlEpochRead()) {
            determineAuditionResult.store("temporary-outgoing-metadata-mismatch");
            return NO;
        }
        lock.unlock();
        if (revision != SGAutoDJControlEpochRead()) return NO;
        parsed.used = true;
        forwarded = true;
        determineAuditions.fetch_add(1, std::memory_order_relaxed);
        determineAuditionResult.store("borrowed-temporary-outgoing-metadata");
        invoke(parsed.bytes);
        return YES;
    } catch (...) {
        if (forwarded) throw;
        return NO;
    }
}
#endif
NSDictionary *SGAutoDJOutgoingTransitionWitness(const char*currentURI,const char*currentUID){
    NSMutableDictionary*result=[@{@"factorySlotVerified":@(routingFactoryInstalled.load()),@"metadataSlotVerified":@(routingMetadataInstalled.load()),
        @"activeAudioMetadataSlotVerified":@(audioMetadataApplyInstalled.load()),
        @"factoryReads":@(routingFactoryReads.load()),@"metadataCalls":@(routingMetadataCalls.load()),@"ownsOutgoingFields":@(outgoingOwned.load()),
        @"outgoingRefreshesProjected":@(outgoingRefreshesProjected.load()),@"outgoingAudioTimingProjected":@(outgoingAudioTimingProjected.load()),
        @"outgoingResult":@(outgoingResult.load())} mutableCopy];
#if SG_DRIVER
    result[@"determineAuditions"] = @(determineAuditions.load());
    result[@"determineAuditionsFreed"] = @(determineAuditionsFreed.load());
    result[@"determineAuditionResult"] = @(determineAuditionResult.load());
#endif
    if(!currentURI||!currentUID)return result;
    OutgoingRoute route;if(!readOutgoingRoute(route,result))return result;const bool matches=route.uri==currentURI&&route.uid==currentUID;result[@"currentOccurrenceMatches"]=@(matches);
    if(matches){const Snapshot active=outgoingSnapshotForRoute(route);if(active.attacherVerified)result[@"activeTrack"]=snapshotDictionary(active);}return result;
}
NSDictionary *SGAutoDJOutgoingTransitionInspectBaseEcho(uint64_t revision,const char *uri,const char *uid,
    int32_t expectedCue,int32_t expectedDuration){
    if(!revision||revision!=SGAutoDJControlEpochRead()||!uri||!uid||expectedCue<0||expectedDuration<250||expectedDuration>32000)
        return @{@"available":@NO,@"reason":@"base-echo-inspect-invalid-request"};
    std::unique_lock<std::mutex>lock(outgoingLeaseLock,std::try_to_lock);
    if(!lock.owns_lock()||outgoingOwned.load(std::memory_order_acquire))
        return @{@"available":@NO,@"reason":@"base-echo-inspect-outgoing-lease-or-owner-busy"};
    NSMutableDictionary *routeEvidence=[NSMutableDictionary dictionary];OutgoingRoute route;
    if(!readOutgoingRoute(route,routeEvidence)||route.uri!=uri||route.uid!=uid)
        return @{@"available":@NO,@"reason":@"base-echo-inspect-exact-route-unverified",@"route":routeEvidence};
    if(revision!=SGAutoDJControlEpochRead())
        return @{@"available":@NO,@"reason":@"base-echo-inspect-control-changed"};
    std::vector<MetadataRow>live,overlay;
    if(!readMetadata(route.outer+0x230,live)||live.empty()||!readMetadata(route.outer+image.profile->outerOverlayOffset,overlay)||!outgoingFields(overlay).empty())
        return @{@"available":@NO,@"reason":@"base-echo-inspect-effect-map-incomplete"};
    const auto fields=outgoingFields(live);
    const auto valueFor=[&](const char *key)->const std::string*{
        auto it=std::lower_bound(fields.begin(),fields.end(),std::string(key),[](const MetadataRow &row,const std::string &name){return row.first<name;});
        return it!=fields.end()&&it->first==key?&it->second:nullptr;
    };
    const std::string *cue=valueFor("audio.fade_out_start_time"),*duration=valueFor("audio.fade_out_duration"),
        *curves=valueFor("audio.fade_out_curves");
    int64_t cueValue=-1,durationValue=-1;bool timingValid=cue&&duration&&curves&&!curves->empty();
    if(timingValid){try{size_t used=0;cueValue=std::stoll(*cue,&used);timingValid=used==cue->size();
        used=0;durationValue=std::stoll(*duration,&used);timingValid=timingValid&&used==duration->size();}
        catch(...){timingValid=false;}}
    timingValid=timingValid&&cueValue>=0&&durationValue>0;
    const bool baseTimingMatches=timingValid&&cueValue==expectedCue&&durationValue==expectedDuration;
    const bool echoPresent=std::any_of(fields.begin(),fields.end(),[](const MetadataRow &row){
        return row.first.find("audio.fade_out_echo_")==0;
    });
    NSMutableDictionary *reported=[NSMutableDictionary dictionary];
    reported[@"available"]=@YES;reported[@"readOnly"]=@YES;reported[@"exactRouteVerified"]=@YES;
    reported[@"completeOutgoingEffectMetadata"]=@(timingValid);reported[@"echoFamilyMetadataPresent"]=@(echoPresent);
    reported[@"noEchoFamilyMetadata"]=@(!echoPresent);reported[@"baseTimingValid"]=@(timingValid);
    reported[@"baseTimingMatchesCandidate"]=@(baseTimingMatches);
    reported[@"expectedTiming"]=@{@"startAms":@(expectedCue),@"durationMs":@(expectedDuration)};
    if(timingValid&&!baseTimingMatches){
        reported[@"timingMismatchFields"]=cueValue!=expectedCue
            ? (durationValue!=expectedDuration?@[@"startAms",@"durationMs"]:@[@"startAms"])
            : @[@"durationMs"];
    }
    reported[@"baseTiming"]=@{@"startAms":timingValid?@(cueValue):NSNull.null,
        @"durationMs":timingValid?@(durationValue):NSNull.null};
    reported[@"proofKind"]=@"exact-active-trackinfo-complete-outgoing-metadata";
    reported[@"rendererVerified"]=@NO;reported[@"effectRenderVerified"]=@NO;
    return [reported copy];
}
#if SG_DRIVER
NSDictionary *SGAutoDJOutgoingTransitionInspectMixBusBase(uint64_t revision,const char *uri,const char *uid){
    if(!revision||revision!=SGAutoDJControlEpochRead()||!uri||!uid)
        return @{@"available":@NO,@"reason":@"mixbus-base-inspect-invalid-request"};
    std::unique_lock<std::mutex>lock(outgoingLeaseLock,std::try_to_lock);
    if(!lock.owns_lock()||outgoingOwned.load(std::memory_order_acquire))
        return @{@"available":@NO,@"reason":@"mixbus-base-inspect-owner-busy"};
    NSMutableDictionary *routeEvidence=[NSMutableDictionary dictionary];OutgoingRoute route;
    if(!readOutgoingRoute(route,routeEvidence)||route.uri!=uri||route.uid!=uid)
        return @{@"available":@NO,@"reason":@"mixbus-base-inspect-exact-route-unverified",@"route":routeEvidence};
    if(revision!=SGAutoDJControlEpochRead())
        return @{@"available":@NO,@"reason":@"mixbus-base-inspect-control-changed"};
    std::vector<MetadataRow>live,overlay;
    if(!readMetadata(route.outer+0x230,live)||live.empty()||!readMetadata(route.outer+image.profile->outerOverlayOffset,overlay)||!outgoingFields(overlay).empty())
        return @{@"available":@NO,@"reason":@"mixbus-base-inspect-effect-map-incomplete"};
    const auto fields=outgoingFields(live);
    const bool filter=std::any_of(fields.begin(),fields.end(),[](const MetadataRow&r){return
        r.first=="audio.fade_out_filter_cutoff_curves"||r.first=="audio.fade_out_filter_resonance_curves";});
    const bool echo=std::any_of(fields.begin(),fields.end(),[](const MetadataRow&r){return r.first.find("audio.fade_out_echo_")==0;});
    const bool reverb=std::any_of(fields.begin(),fields.end(),[](const MetadataRow&r){return r.first.find("audio.fade_out_reverb_")==0;});
    const auto valueFor=[&](const char*key)->const std::string*{auto it=std::lower_bound(fields.begin(),fields.end(),std::string(key),
        [](const MetadataRow&r,const std::string&name){return r.first<name;});
        return it!=fields.end()&&it->first==key?&it->second:nullptr;};
    const std::string *cue=valueFor("audio.fade_out_start_time"),*duration=valueFor("audio.fade_out_duration"),*curves=valueFor("audio.fade_out_curves");
    int64_t cueValue=-1,durationValue=-1;bool timing=cue&&duration&&curves&&!curves->empty();
    if(timing){try{size_t used=0;cueValue=std::stoll(*cue,&used);timing=used==cue->size();used=0;
        durationValue=std::stoll(*duration,&used);timing=timing&&used==duration->size();}catch(...){timing=false;}}
    return @{@"available":@YES,@"readOnly":@YES,@"exactRouteVerified":@YES,
        @"completeOutgoingEffectMetadata":@(timing),@"noNativeFilterFamilyMetadata":@(!filter),
        @"filterFamilyMetadataPresent":@(filter),@"noEchoFamilyMetadata":@(!echo),
        @"echoFamilyMetadataPresent":@(echo),@"noReverbFamilyMetadata":@(!reverb),
        @"reverbFamilyMetadataPresent":@(reverb),@"baseTiming":@{@"startAms":timing?@(cueValue):NSNull.null,
            @"durationMs":timing?@(durationValue):NSNull.null},@"scope":@"spotify-current-outgoing-base",
        @"rendererVerified":@NO,@"effectRenderVerified":@NO};
}
#endif
static NSDictionary *applyOutgoingTransition(uint64_t revision,const char*uri,const char*uid,
    uintptr_t projectedSource,int32_t cue,int32_t duration,NSDictionary *baselineTiming,
    NSDictionary *baselineMetadata,NSDictionary *selectedMetadata,bool earlyFilterAudition,
    bool reverbOverNativeBaseAudition=false,NSDictionary *priorFields=nil){
    std::unique_lock<std::mutex>lock(outgoingLeaseLock,std::try_to_lock);
    if(!lock.owns_lock()||(outgoingOwned.load()&&!priorFields)||!revision||revision!=SGAutoDJControlEpochRead()||!uri||!uid||!projectedSource||projectedSource>UINTPTR_MAX-0x30||cue<10000||duration<250||duration>32000)return @{@"reason":@"outgoing-apply-guard-rejected"};
    auto*result=[NSMutableDictionary dictionary];OutgoingRoute route;if(!readOutgoingRoute(route,result)||route.uri!=uri||route.uid!=uid)return @{@"reason":@"outgoing-owner-or-occurrence-unverified",@"route":result};
    [result removeAllObjects];
    const Snapshot before=outgoingSnapshot(route);if(!before.fadeMetadataKnown)return @{@"reason":@"outgoing-attacher-unverified",@"activeTrack":snapshotDictionary(before)};
    std::vector<MetadataRow>track,projected,overlay;if(!readMetadata(route.outer+0x230,track)||!readMetadata(projectedSource+0x30,projected)||!readMetadata(route.outer+image.profile->outerOverlayOffset,overlay)||!outgoingFields(overlay).empty())return @{@"reason":@"outgoing-track-info-map-unverified"};
    auto baseline=outgoingFields(track),written=outgoingFields(projected);if(written.empty())return @{@"reason":@"outgoing-projection-missing"};
    // Compare against the entire previous fade before replacing anything. Carry
    // the initial baseline through any number of picker changes for cleanup.
    const bool replacing=priorFields && outgoingOwned.load();
    const auto &prior=outgoingLease();
    if (priorFields && (![priorFields count] || ![outgoingFieldsDictionary(baseline) isEqual:priorFields] ||
        (replacing && (prior.rollbackRequested || prior.revision!=revision || prior.uri!=uri ||
            prior.uid!=uid || prior.outer!=route.outer || prior.owner.lock()!=route.owner ||
            prior.written!=baseline))))
        return @{@"reason":@"outgoing-prior-style-changed"};

#if SG_DRIVER
    if (earlyFilterAudition) {
        const auto filter = applyEarlyFilterAudition(written);
        if (filter == EarlyFilterProjection::unverified)
            return @{@"reason":@"outgoing-early-filter-baseline-unverified"};
        result[@"earlyFilterTrackInfoProjected"] = @(filter == EarlyFilterProjection::projected);
    }
    if(reverbOverNativeBaseAudition){
        sg_native_reverb_base_audition::Rows baselineRows,selectedRows,merged;
        for(const auto&row:baseline)baselineRows.push_back(row);
        for(const auto&row:written)selectedRows.push_back(row);
        if(!sg_native_reverb_base_audition::build(baselineRows,selectedRows,cue,duration,merged))
            return @{ @"reason":@"native-reverb-base-audition-map-or-timing-unverified"};
        written.clear();for(const auto&row:merged)written.emplace_back(row.first,row.second);
        result[@"nativeReverbBaseAudition"]=@YES;
        result[@"nativeReverbBaseMapPreserved"]=@YES;
        result[@"nativeReverbMapAdded"]=@YES;
    }
#else
    (void)earlyFilterAudition;
    if(reverbOverNativeBaseAudition)return @{ @"reason":@"native-reverb-base-audition-driver-only"};
#endif
    NSDictionary *expectedOutgoingFields=outgoingFieldsDictionary(written);
    if(!expectedOutgoingFields)return @{@"reason":@"outgoing-projection-encoding-unverified"};
    if(selectedMetadata){
        auto fields=[](NSDictionary *metadata){
            NSMutableDictionary *result=[NSMutableDictionary dictionary];
            for(NSString *key in metadata)
                if([key hasPrefix:@"audio.fade_out_"])result[key]=metadata[key];
            return result;
        };
        if(![expectedOutgoingFields isEqualToDictionary:fields(selectedMetadata)])
            return @{@"reason":@"queue-replay-held-source-outgoing-map-mismatch"};
        const bool baselineMatches=[outgoingFieldsDictionary(baseline) isEqualToDictionary:fields(baselineMetadata)]&&
            before.outStartPresent&&before.outDurationPresent&&
            [baselineTiming[@"startAms"] isEqual:@(before.outStart)]&&
            [baselineTiming[@"durationMs"] isEqual:@(before.outDuration)];
        const bool alreadySelected=baseline==written&&before.outStartPresent&&before.outDurationPresent&&
            before.outStart==cue&&before.outDuration==duration;
        if(!baselineMatches&&!alreadySelected)
            return @{@"reason":@"queue-replay-active-outgoing-baseline-mismatch",@"activeTrack":snapshotDictionary(before)};
    }
#if SG_DRIVER
    result[@"determineSourceBefore"] = determineSourceReadback(route, expectedOutgoingFields);
#endif
    if(baseline==written){const bool matches=before.outStartPresent&&before.outStart==cue&&before.outDurationPresent&&before.outDuration==duration;[result addEntriesFromDictionary:@{@"reason":@"outgoing-already-matches-native-plan",@"trackInfoMatches":@YES,@"attacherMatches":@(matches),@"changed":@NO,@"expectedOutgoingFields":expectedOutgoingFields,@"before":snapshotDictionary(before),@"after":snapshotDictionary(before)}];return result;}
    replaceOutgoingFields(track,written);if(revision!=SGAutoDJControlEpochRead())return @{@"reason":@"outgoing-control-changed"};
    if (replacing) baseline=prior.baseline;
    const Snapshot originalTiming=replacing?prior.baselineTiming:before;
    outgoingLease()=OutgoingLease{route.owner,route.outer,revision,route.uri,route.uid,
        std::move(baseline),std::move(written),false,originalTiming,before};
#if SG_DRIVER
    outgoingLease().auditionDetermine = earlyFilterAudition||reverbOverNativeBaseAudition;
#endif
    outgoingLease().projectedTiming.outStart=cue;outgoingLease().projectedTiming.outDuration=duration;outgoingLease().projectedTiming.outStartPresent=1;outgoingLease().projectedTiming.outDurationPresent=1;
    auto timing=std::make_shared<OutgoingTimingLease>(OutgoingTimingLease{route.owner,route.outer,revision,route.uri,route.uid,outgoingLease().baselineTiming,outgoingLease().projectedTiming});
    std::atomic_store_explicit(&outgoingTimingLease,std::shared_ptr<const OutgoingTimingLease>(std::move(timing)),std::memory_order_release);
    outgoingResult.store("outgoing-apply-started");outgoingOwned.store(true,std::memory_order_release);
    if(!dispatchActiveTrackInfo(route,track,revision)){outgoingOwned.store(false,std::memory_order_release);outgoingResult.store("outgoing-dispatch-refused");return @{@"reason":@"outgoing-dispatch-refused"};}
    std::vector<MetadataRow>applied;const bool fieldsMatch=readMetadata(route.outer+0x230,applied)&&outgoingFields(applied)==outgoingLease().written;const Snapshot after=outgoingSnapshot(route);
    const bool actorReadback=after.fadeMetadataKnown&&after.outStartPresent&&after.outStart==cue&&after.outDurationPresent&&after.outDuration==duration;
    outgoingResult.store(fieldsMatch?"outgoing-track-info-updated":"outgoing-track-info-readback-mismatch");
    [result addEntriesFromDictionary:@{@"reason":@(outgoingResult.load()),@"trackInfoMatches":@(fieldsMatch),@"attacherMatches":@(actorReadback),@"changed":@YES,@"expectedOutgoingFields":expectedOutgoingFields,@"before":snapshotDictionary(before),@"after":snapshotDictionary(after)}];
#if SG_DRIVER
    result[@"determineSourceAfter"] = determineSourceReadback(route, expectedOutgoingFields);
#endif
    return result;
}
NSDictionary *SGAutoDJOutgoingTransitionReplaceStyle(uint64_t revision,const char*uri,const char*uid,uintptr_t source,
        int32_t cue,int32_t duration,NSDictionary *priorFields){
    if (![priorFields isKindOfClass:NSDictionary.class] || !priorFields.count) return @{@"reason":@"missing-prior-style"};
    return applyOutgoingTransition(revision,uri,uid,source,cue,duration,nil,nil,nil,false,false,priorFields);
}
NSDictionary *SGAutoDJOutgoingTransitionApply(uint64_t revision,const char*uri,const char*uid,uintptr_t projectedSource,int32_t cue,int32_t duration){
    return applyOutgoingTransition(revision,uri,uid,projectedSource,cue,duration,nil,nil,nil,false);
}
#if SG_DRIVER
NSDictionary *SGAutoDJOutgoingTransitionApplyEarlyFilterAudition(
    uint64_t revision,const char *uri,const char *uid,uintptr_t projectedSource,int32_t cue,int32_t duration) {
    return applyOutgoingTransition(revision,uri,uid,projectedSource,cue,duration,nil,nil,nil,true);
}
NSDictionary *SGAutoDJOutgoingTransitionApplyReverbOverNativeBaseAudition(
    uint64_t revision,const char *uri,const char *uid,uintptr_t projectedSource,int32_t cue,int32_t duration) {
    return applyOutgoingTransition(revision,uri,uid,projectedSource,cue,duration,nil,nil,nil,false,true);
}
#endif
NSDictionary *SGAutoDJOutgoingTransitionApplyQueueReplay(uint64_t revision,const char*uri,const char*uid,
    uintptr_t projectedSource,int32_t cue,int32_t duration,NSDictionary *baselineTiming,
    NSDictionary *baselineMetadata,NSDictionary *selectedMetadata){
    if(!baselineTiming.count||!baselineMetadata.count||!selectedMetadata.count)
        return @{@"reason":@"queue-replay-outgoing-proof-missing"};
    return applyOutgoingTransition(revision,uri,uid,projectedSource,cue,duration,baselineTiming,baselineMetadata,selectedMetadata,false);
}
NSDictionary *SGAutoDJOutgoingTransitionReconcile(uint64_t revision,const char*uri,const char*uid,NSDictionary*receipt,BOOL permitReapply){
    std::unique_lock<std::mutex>lock(outgoingLeaseLock,std::try_to_lock);if(!lock.owns_lock()||!revision||revision!=SGAutoDJControlEpochRead()||!uri||!uid)return @{@"reason":@"outgoing-retention-control-or-owner-busy"};
    auto*witness=[NSMutableDictionary dictionary];OutgoingRoute route;if(!readOutgoingRoute(route,witness)||route.uri!=uri||route.uid!=uid)return @{@"reason":@"outgoing-retention-occurrence-unverified",@"route":witness};
    NSDictionary*selected=receipt[@"after"],*original=receipt[@"before"];
    const auto matches=[](const Snapshot&actual,NSDictionary*expected){return actual.fadeMetadataKnown&&actual.outStartPresent&&actual.outDurationPresent&&
        [expected[@"outStartMs"]isKindOfClass:NSNumber.class]&&[expected[@"outDurationMs"]isKindOfClass:NSNumber.class]&&
        actual.outStart==[expected[@"outStartMs"]intValue]&&actual.outDuration==[expected[@"outDurationMs"]intValue];};
    const Snapshot active=outgoingSnapshot(route);
    if(![receipt[@"changed"]boolValue])return reconcileUnchangedOutgoing(route,receipt,active,matches(active,selected));
    const auto&lease=outgoingLease();std::vector<MetadataRow>live,overlay;
    if(!outgoingOwned.load()||lease.rollbackRequested||lease.revision!=revision||lease.uri!=uri||lease.uid!=uid||lease.owner.lock()!=route.owner||lease.outer!=route.outer||
       !readMetadata(route.outer+0x230,live)||!readMetadata(route.outer+image.profile->outerOverlayOffset,overlay)||!outgoingFields(overlay).empty())return @{@"reason":@"outgoing-retention-map-or-lease-unverified"};
    const auto fields=outgoingFields(live);const bool selectedMap=fields==lease.written,selectedTiming=matches(active,selected);
    const bool baselineReplay = fields == lease.baseline ||
        (!selectedMap && sg_outgoing_retention::matchesBaselineReplay(fields,lease.baseline,lease.written));
    NSMutableArray<NSString *> *retainedFamilies=[NSMutableArray array];
    if(!selectedMap&&baselineReplay&&selectedTiming){
        for(const char *family:{"reverb","echo","filter","eq"})
            if(sg_outgoing_retention::baselineReplayRetainsEffectFamily(fields,lease.baseline,lease.written,family)){
                [retainedFamilies addObject:[NSString stringWithUTF8String:family]];
            }
    }
    const auto echoField=[](const MetadataRow &row){return row.first.find("audio.fade_out_echo_")==0;};
    const auto echoOnlyMissing=[&](std::vector<MetadataRow> actual){
        if(std::any_of(actual.begin(),actual.end(),echoField))return false;
        auto expected=lease.written;
        auto begin=std::remove_if(expected.begin(),expected.end(),echoField);
        if(begin==expected.end())return false;
        expected.erase(begin,expected.end());
        return actual==expected;
    };
    const bool diagnosticObserveOnly=[receipt[@"diagnosticObserveOnly"]isEqual:@YES];
    const auto decision=sg_outgoing_retention::decide(baselineReplay,selectedMap,matches(active,original),
        selectedTiming,permitReapply,!diagnosticObserveOnly&&!permitReapply&&retainedFamilies.count>0);
    if(decision==sg_outgoing_retention::Action::retained)return @{@"retained":@YES,@"timingRetained":@YES,@"recipeMetadataRetained":@YES,@"effectRenderVerified":@NO,@"active":snapshotDictionary(active)};
    if(decision==sg_outgoing_retention::Action::refuse){
        NSMutableDictionary *result=[@{@"reason":@"outgoing-retention-unrecognized-or-overwritten",
            @"timingRetained":@(selectedTiming),@"recipeMetadataRetained":@(selectedMap),
            @"nativeBaselineReplayRecognized":@(baselineReplay),
            @"timingRetainedEchoOnlyMissing":@(selectedTiming&&echoOnlyMissing(fields)),
            @"selectedEffectFamilyMetadataRetained":@(retainedFamilies.count>0),
            @"selectedEffectFamilies":retainedFamilies,
            @"selectedEffectFamily":retainedFamilies.count==1?retainedFamilies.firstObject:@"",
            @"effectRenderVerified":@NO,@"active":snapshotDictionary(active)} mutableCopy];
#if SG_DRIVER
        result[@"baselineTimingRetained"]=@(matches(active,original));
        result[@"baselineOutgoingFields"]=outgoingFieldsDictionary(lease.baseline);
        result[@"liveOutgoingFields"]=outgoingFieldsDictionary(fields);
#endif
        return result;
    }
    replaceOutgoingFields(live,lease.written);if(!dispatchActiveTrackInfo(route,live,revision))return @{@"reason":@"outgoing-retention-reapply-refused"};
    std::vector<MetadataRow>readback;const Snapshot after=outgoingSnapshot(route);const bool readbackKnown=readMetadata(route.outer+0x230,readback);const bool mapRetained=readbackKnown&&outgoingFields(readback)==lease.written;
    const bool timingRetained=matches(after,selected);const bool retained=mapRetained&&timingRetained;
    return @{ @"reapplied":@YES,@"nativeReplayRepair":@(decision==sg_outgoing_retention::Action::reapplyRecognizedNativeReplay),
        @"retained":@(retained),@"timingRetained":@(timingRetained),@"recipeMetadataRetained":@(mapRetained),
        @"timingRetainedEchoOnlyMissing":@(timingRetained&&readbackKnown&&echoOnlyMissing(outgoingFields(readback))),
        @"reason":retained?@"outgoing-retention-selected-map-reverified":@"outgoing-retention-repair-readback-mismatch",
        @"effectRenderVerified":@NO,@"active":snapshotDictionary(after)};
}
void SGAutoDJOutgoingTransitionCancel(uint64_t revision,const char*uri,const char*uid){
    if(!uri||!uid||!outgoingOwned.load(std::memory_order_acquire))return;std::unique_lock<std::mutex>lock(outgoingLeaseLock,std::try_to_lock);if(!lock.owns_lock()||!outgoingOwned.load())return;
    auto&lease=outgoingLease();if(revision==lease.revision&&lease.uri==uri&&lease.uid==uid){lease.rollbackRequested=true;std::atomic_store_explicit(&outgoingTimingLease,std::shared_ptr<const OutgoingTimingLease>{},std::memory_order_release);}
}
BOOL SGAutoDJOutgoingTransitionNeedsCleanup(uint64_t revision,const char*uri,const char*uid){
    if(!outgoingOwned.load(std::memory_order_acquire)||!uri||!uid)return NO;std::unique_lock<std::mutex>lock(outgoingLeaseLock,std::try_to_lock);if(!lock.owns_lock()||!outgoingOwned.load())return NO;
    const auto&lease=outgoingLease();return lease.rollbackRequested||revision!=lease.revision||lease.uri!=uri||lease.uid!=uid;
}
NSDictionary *SGAutoDJOutgoingTransitionRestore(uint64_t revision,const char*uri,const char*uid){
    std::unique_lock<std::mutex>lock(outgoingLeaseLock,std::try_to_lock);if(!lock.owns_lock()||!revision||revision!=SGAutoDJControlEpochRead())return @{@"reason":@"outgoing-cleanup-control-or-owner-busy"};
    if(!outgoingOwned.load())return @{@"terminal":@YES,@"reason":@"outgoing-no-lease"};auto&lease=outgoingLease();
    auto finish=[&](const char*reason){outgoingResult.store(reason);outgoingOwned.store(false,std::memory_order_release);std::atomic_store_explicit(&outgoingTimingLease,std::shared_ptr<const OutgoingTimingLease>{},std::memory_order_release);lease={};return @{@"terminal":@YES,@"reason":@(reason)};};
    auto*result=[NSMutableDictionary dictionary];OutgoingRoute route;if(lease.owner.expired())return finish("outgoing-owner-ended");
    if(!uri||!uid||!readOutgoingRoute(route,result)||route.uri!=uri||route.uid!=uid)return @{@"reason":@"outgoing-cleanup-owner-or-occurrence-unverified",@"route":result};
    if(route.owner!=lease.owner.lock()||route.outer!=lease.outer)return @{@"reason":@"outgoing-cleanup-different-player"};if(route.uri!=lease.uri||route.uid!=lease.uid)return finish("outgoing-occurrence-ended");
    std::vector<MetadataRow>current;if(!readMetadata(route.outer+0x230,current))return @{@"reason":@"outgoing-cleanup-map-unverified"};const auto original=current;
    std::vector<std::string>keys;for(const auto&row:lease.written)keys.push_back(row.first);for(const auto&row:lease.baseline)keys.push_back(row.first);
    std::sort(keys.begin(),keys.end());keys.erase(std::unique(keys.begin(),keys.end()),keys.end());
    const auto find=[](auto&rows,const std::string&key){return std::lower_bound(rows.begin(),rows.end(),key,[](const MetadataRow&row,const std::string&name){return row.first<name;});};
    for(const auto&key:keys){auto live=find(current,key),owned=find(lease.written,key),baseline=find(lease.baseline,key);
        const bool livePresent=live!=current.end()&&live->first==key,ownedPresent=owned!=lease.written.end()&&owned->first==key,baselinePresent=baseline!=lease.baseline.end()&&baseline->first==key;
        if(livePresent!=ownedPresent||(ownedPresent&&live->second!=owned->second))continue;if(livePresent&&baselinePresent)live->second=baseline->second;else if(livePresent)current.erase(live);else if(baselinePresent)current.insert(live,*baseline);}
    if(original==current)return finish("outgoing-owned-values-already-absent");if(!dispatchActiveTrackInfo(route,current,revision))return @{@"reason":@"outgoing-cleanup-dispatch-refused"};
    std::vector<MetadataRow>restored;if(!readMetadata(route.outer+0x230,restored)||restored!=current)return @{@"reason":@"outgoing-cleanup-readback-mismatch"};return finish("outgoing-owned-values-restored");
}
