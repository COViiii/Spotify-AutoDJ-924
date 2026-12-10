#if SG_DRIVER
#import "SGNativeTransitionProbe.h"
#if !SG_NTP_TESTING
#import "Core/SGMixAudioWitness.h"
#endif
#import "Core/SGAutoDJOutgoingTransitionBackend.h"
#import "Core/SGAutoDJIncomingTransitionBackend.h"
#include "SGNativeOutgoingRetentionPolicy.hpp"
#include <algorithm>
#include <atomic>
#include <memory>
#include <mutex>
#include <pthread.h>
#include <string>
#include <vector>
#if !SG_NTP_TESTING
#import "Core/SGAutoDJControlEpoch.h"
#endif
#include <cstring>
#include <cstdint>
#include <cmath>
#include <type_traits>
#include <utility>
#include <time.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>

namespace {
static_assert(sizeof(vm_address_t) == sizeof(uintptr_t),"64-bit native VM API");
constexpr uintptr_t preferredBase = 0x100000000;
constexpr uintptr_t resolveTable = 0x10CA2AAD0, determineTable = 0x10CA555F0;
constexpr uintptr_t playerTable = 0x10CA2A8C8, outerTable = 0x10CA554F0;
constexpr uintptr_t engineTable = 0x10CA2A038, attacherTable = 0x10CA2A330;
constexpr uintptr_t resolveTarget = 0x105988014, determineTarget = 0x104BC9384;
#if !SG_NTP_TESTING
constexpr uintptr_t engineTransitionTarget = 0x101CC031C, engineTransitionReturn = 0x1025AFA18;
constexpr size_t engineTransitionSlot = 0xB0;
constexpr uint32_t engineTransitionCode[] = {0x159D0571}; // Tail thunk to 1084018E0.
constexpr uintptr_t attacherProgressTarget = 0x100408098;
constexpr size_t attacherProgressSlot = 0x20;
constexpr uint32_t attacherProgressCode[] = {0xD10203FF, 0xA90557F6};
using EngineTransition = int32_t (*)(void *, const void *, const void *, const void *, const void *);
using AttacherProgress = void (*)(void *, const void *);
std::atomic<EngineTransition> originalEngineTransition{nullptr};
std::atomic<AttacherProgress> originalAttacherProgress{nullptr};
thread_local uintptr_t auditionOuter=0;
struct ProgressObservation {
    uintptr_t attacher = 0, payload = 0, player = 0;
    uint64_t epoch = 0;
};
thread_local ProgressObservation *progressObservation=nullptr;
bool engineObserverInstalled=false, progressObserverInstalled=false;
#endif
#if SG_NTP_TESTING
constexpr uintptr_t applyMetadataTarget = 0x102210484;
constexpr size_t applyMetadataSlot = 0xE8;
#endif
constexpr uintptr_t stageTrackTarget = 0x107BF9FEC;
constexpr size_t stageTrackSlot = 0x90;
constexpr uintptr_t prepareTrackTarget = 0x10110A8E4;
constexpr size_t prepareTrackSlot = 0xB8;
constexpr uint8_t expectedUUID[16] = {0xFB,0xCE,0x22,0xC1,0x7E,0x1B,0x3E,0x0D,
    0x9B,0xE8,0x66,0xFF,0x92,0x91,0x94,0x3E};
constexpr uint32_t resolveCode[2] = {0xD1010000,0x17E508E2};
constexpr uint32_t determineCode[2] = {0xD1002000,0x17679969};
#if SG_NTP_TESTING
constexpr uint32_t applyMetadataCode[2] = {0xA9BD6FFC,0xA9014FF4};
#endif
constexpr uint32_t stageTrackCode[2] = {0xD10183FF,0xA90167FA};
constexpr uint32_t prepareTrackCode[2] = {0xAA1E03E8,0x95ADD5EC};
using Resolve = int32_t (*)(void *, int32_t);
using Determine = void (*)(void *, const void *, int32_t, int32_t *);
using ApplyMetadata = void (*)(void *, const void *);
using StageTrack = void (*)(void *, const void *, const void *);
// The call at 1025AFD64 passes speed in d0, then three overflow
// integer-class arguments at sp+0, sp+8 and sp+0x10. Keep the latter
// metadata separate from the track request used by the stage observer.
using PrepareTrack = void (*)(void *, const void *, uint64_t, uint64_t, const void *,
    uint64_t, int64_t, uint64_t, const void *, uint32_t, const void *, double);
std::atomic<PrepareTrack> originalPrepareTrack{nullptr};
static_assert(std::is_same<decltype(resolveCode[0]), const uint32_t &>::value, "literal instruction words");
std::atomic<Resolve> originalResolve{nullptr};
std::atomic<Determine> originalDetermine{nullptr};
std::atomic<ApplyMetadata> originalApplyMetadata{nullptr};
std::atomic<StageTrack> originalStageTrack{nullptr};
static_assert(ATOMIC_POINTER_LOCK_FREE == 2,"native observers require lock-free forwarding pointers");
std::atomic_flag ringLock = ATOMIC_FLAG_INIT;
std::atomic<bool> armed{false};
std::atomic<uint64_t> dropped{0};
std::atomic<uint64_t> epoch{0};
bool installed = false;
bool metadataObserverInstalled = false;
bool stageObserverInstalled = false;
bool prepareObserverInstalled = false;
const char *installReason = "not-installed";
struct Parent { uint64_t epoch = 0, sequence = 0; };
thread_local Parent parentResolve;

struct Image {
    uintptr_t base = 0;
    const mach_header_64 *header = nullptr;
    bool verified = false;
    uintptr_t address(uintptr_t va) const {
#if SG_NTP_TESTING
        extern uintptr_t testAddress(uintptr_t);
        return testAddress(va);
#else
        return base + va - preferredBase;
#endif
    }
    bool contains(uintptr_t p, size_t n, bool code) const {
        if (!verified || !n || p > UINTPTR_MAX - n) return false;
#if SG_NTP_TESTING
        (void)code;
        return p != 0;
#else
        auto command = reinterpret_cast<const uint8_t *>(header + 1);
        for (uint32_t i = 0; i < header->ncmds; ++i) {
            auto lc = reinterpret_cast<const load_command *>(command);
            if (lc->cmd == LC_SEGMENT_64) {
                auto s = reinterpret_cast<const segment_command_64 *>(lc);
                uintptr_t start = address(s->vmaddr);
                bool permission = (s->initprot & VM_PROT_READ) &&
                    (code ? (s->initprot & VM_PROT_EXECUTE) : !(s->initprot & VM_PROT_EXECUTE));
                if (permission && p >= start && p - start < s->vmsize && n <= s->vmsize - (p-start)) return true;
            }
            command += lc->cmdsize;
        }
        return false;
#endif
    }
};
Image image;

template<class T> bool readAt(uintptr_t p, size_t offset, T &out) {
    if (!p || p > UINTPTR_MAX - offset || p + offset > UINTPTR_MAX - sizeof(T)) return false;
    vm_size_t copied = 0;
    return vm_read_overwrite(mach_task_self(), p + offset, sizeof(T),
        reinterpret_cast<vm_address_t>(&out), &copied) == KERN_SUCCESS && copied == sizeof(T);
}
bool hasTable(uintptr_t object, uintptr_t table) {
    uintptr_t value = 0;
    return readAt(object, 0, value) && value == image.address(table);
}
Image nativeImage() {
#if SG_NTP_TESTING
    Image result; result.verified = true; return result;
#else
    Image result;
    auto h = reinterpret_cast<const mach_header_64 *>(_dyld_get_image_header(0));
    if (!h || h->magic != MH_MAGIC_64 || h->filetype != MH_EXECUTE ||
        h->ncmds > 4096 || h->sizeofcmds > 1024 * 1024) return result;
    const uint8_t *p = reinterpret_cast<const uint8_t *>(h+1);
    size_t left = h->sizeofcmds;
    bool uuid = false, text = false;
    for (uint32_t i = 0; i < h->ncmds; ++i) {
        if (left < sizeof(load_command)) return Image{};
        auto c = reinterpret_cast<const load_command *>(p);
        if (c->cmdsize < sizeof(load_command) || c->cmdsize > left) return Image{};
        if (c->cmd == LC_UUID) {
            if (c->cmdsize < sizeof(uuid_command)) return Image{};
            uuid = !std::memcmp(reinterpret_cast<const uuid_command *>(p)->uuid, expectedUUID, 16);
        }
        if (c->cmd == LC_SEGMENT_64) {
            if (c->cmdsize < sizeof(segment_command_64)) return Image{};
            auto s = reinterpret_cast<const segment_command_64 *>(p);
            if (!std::strncmp(s->segname,"__TEXT",16)) text = s->vmaddr == preferredBase;
        }
        p += c->cmdsize; left -= c->cmdsize;
    }
    result.header = h; result.base = reinterpret_cast<uintptr_t>(h);
    result.verified = uuid && text;
    return result;
#endif
}

struct TimelineTime {
    int64_t numerator = 0, denominator = 0;
};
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
    TimelineTime progressTime, timelineBaseC18, timelineBaseC28, timelineBaseC38;
    bool compiledCutoffKnown = false;
    uint32_t compiledCutoffPointCount = 0;
    uint64_t compiledCutoffSignature = 0;
};
static_assert(__atomic_always_lock_free(sizeof(uint8_t),nullptr),"native byte loads must be lock-free");
static_assert(__atomic_always_lock_free(sizeof(int64_t),nullptr),"native duration loads must be lock-free");
void snapshotProvider(uintptr_t outer, size_t offset, uintptr_t &tableOffset, uintptr_t &entryOffset) {
    uintptr_t provider=0,table=0,entry=0;
    if (!readAt(outer,offset,provider) || !readAt(provider,0,table) ||
        !image.contains(table,0x38,false) || table<image.base) return;
    tableOffset=table-image.base;
    if (readAt(table,0x30,entry) && image.contains(entry,4,true) && entry>image.base)
        entryOffset=entry-image.base;
}
void snapshotPendingProviders(uintptr_t outer, Snapshot &s) {
    // The wrappers at +F0 and +D0 both dispatch the provider's +30 slot.
    // Capture image-relative values only. An installed hook may hide the entry.
    snapshotProvider(outer,0x108,s.pendingProviderTableOffset,s.pendingProviderEntryOffset);
    snapshotProvider(outer,0xE8,s.advanceProviderTableOffset,s.advanceProviderEntryOffset);
}
void snapshotRendererSettings(uintptr_t engine, Snapshot &s) {
    //109672D44 stores the Setup116-owned settings pointer;108401944 supplies it
    // to getAudioTransition10672EA9C. This is the incoming native AudioPlayer,
    // not the distinct track player or ContextPlayer engine.
    if (!hasTable(engine,engineTable)) return;
    uintptr_t settings = 0;
    if (!readAt(engine,0x980,settings) || !settings || (settings & 7) ||
        settings > UINTPTR_MAX-0x18) return;
    // Fail closed on unreadable storage before direct acquire loads. Native
    // callback ownership keeps the legitimate settings allocation alive here;
    // no pointer is retained or later dereferenced by the recorder.
    uint8_t readable[0x10];
    if (!readAt(settings,8,readable)) return;
    const auto gapless = reinterpret_cast<const uint8_t *>(settings+8);
    const auto crossfade = reinterpret_cast<const uint8_t *>(settings+9);
    const auto duration = reinterpret_cast<const int64_t *>(settings+0x10);
    const uint8_t ga = __atomic_load_n(gapless,__ATOMIC_ACQUIRE);
    const uint8_t ca = __atomic_load_n(crossfade,__ATOMIC_ACQUIRE);
    const int64_t da = __atomic_load_n(duration,__ATOMIC_ACQUIRE);
#if SG_NTP_TESTING
    extern void testBetweenRendererSettingsSamples();
    testBetweenRendererSettingsSamples();
#endif
    const uint8_t gb = __atomic_load_n(gapless,__ATOMIC_ACQUIRE);
    const uint8_t cb = __atomic_load_n(crossfade,__ATOMIC_ACQUIRE);
    const int64_t db = __atomic_load_n(duration,__ATOMIC_ACQUIRE);
    // Unequal samples detect an intervening change; equal samples do not form an
    // atomic transaction across independent fields (nor exclude an ABA change).
    if (ga != gb || ca != cb || da != db) return;
    s.nativeRendererSettingsSamplesMatch = true;
    if (ga > 1 || ca > 1 || da < 0 || da > 12000) return;
    s.nativeGapless = ga; s.nativeCrossfade = ca; s.nativeCrossfadeDurationMs = da;
    s.nativeRendererSettingsKnown = true;
}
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
TimelineTime readTimelineTime(uintptr_t address, size_t offset) {
    TimelineTime time;
    if (!readAt(address,offset,time) || time.denominator <= 0) return {};
    return time;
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
Snapshot snapshotPlayer(uintptr_t player, uintptr_t expectedContext = 0,
                        uintptr_t expectedAttacher = 0, uintptr_t progress = 0) {
    Snapshot s;
    if (!hasTable(player, playerTable)) return s;
    s.playerVerified = true;
    s.attemptedKnown = readAt(player,0x1390,s.attempted);
    uintptr_t context = 0, attacher = 0;
    if (!readAt(player,0xE28,context) || (expectedContext && context!=expectedContext) ||
        !readAt(context,0x10,attacher) || (expectedAttacher && attacher!=expectedAttacher) ||
        !hasTable(attacher,attacherTable)) return s;
    if (!readAt(attacher,0x850,s.incoming) || !readAt(attacher,0x858,s.outgoingPresent) || s.outgoingPresent > 1) return s;
    if (s.outgoingPresent && !readAt(attacher,0x854,s.outgoing)) return s;
    s.attacherVerified = true;
    snapshotTimelineOffsets(attacher,s);
    if (progress && expectedAttacher) {
        // 100408098 compares progress+20 to C18, then to thresholds
        // derived separately from C28 and the optional C38 at flag C48.
        // Preserve the native rationals. Their source-time mapping is open.
        s.progressTime = readTimelineTime(progress,0x20);
        s.timelineBaseC18 = readTimelineTime(attacher,0xC18);
        s.timelineBaseC28 = readTimelineTime(attacher,0xC28);
        uint8_t optionalPresent = 0;
        if (readAt(attacher,0xC48,optionalPresent) && optionalPresent == 1)
            s.timelineBaseC38 = readTimelineTime(attacher,0xC38);
    }
    if (attacher <= UINTPTR_MAX - 0x68) snapshotFadeMetadata(attacher+0x68,s);
#if !SG_NTP_TESTING
    s.compiledCutoffKnown = SGAutoDJOutgoingTransitionCompiledCutoff(
        attacher, &s.compiledCutoffPointCount, &s.compiledCutoffSignature);
#endif
    return s;
}
struct Event {
    uint64_t sequence = 0, epoch = 0, parent = 0, objectID = 0, uptimeNanos = 0, outputHostTicks = 0;
    uint8_t kind = 0;
    int32_t requested = 0, returned = 0;
    bool complete = false, outputKnown = false;
    Snapshot pre, activeReadback;
};
Event ring[64];
uintptr_t objects[64]; // Used only for per-arming IDs; never dereferenced later.
size_t count = 0, objectCount = 0;
struct Ticket { uint64_t epoch = 0, sequence = 0; };
Ticket begin(uint8_t kind, uintptr_t self, int32_t requested, const Snapshot &pre, uint64_t enteredEpoch) {
    if (!armed.load(std::memory_order_acquire)) return {};
    if (ringLock.test_and_set(std::memory_order_acquire)) { dropped.fetch_add(1); return {}; }
    Ticket t;
    if (armed.load(std::memory_order_relaxed) && enteredEpoch == epoch.load() && count < 64) {
        size_t id = 0;
        while (id < objectCount && objects[id] != self) ++id;
        if (id == objectCount && objectCount < 64) objects[objectCount++] = self;
        Event e; e.epoch = epoch; e.sequence = count+1; e.objectID = id+1;
        e.parent = parentResolve.epoch == epoch ? parentResolve.sequence : 0;
        e.kind = kind; e.requested = requested; e.pre = pre;
        e.uptimeNanos = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        e.outputHostTicks = mach_absolute_time();
        ring[count++] = e; t = {e.epoch,e.sequence};
        if (count == 64) armed.store(false,std::memory_order_release);
    }
    ringLock.clear(std::memory_order_release);
    return t;
}
void finish(Ticket t, bool known, int32_t value, const Snapshot *activeReadback = nullptr) {
    if (!t.sequence) return;
    if (ringLock.test_and_set(std::memory_order_acquire)) { dropped.fetch_add(1); return; }
    if (t.epoch == epoch && t.sequence <= count) {
        Event &e = ring[t.sequence-1];
        e.complete = true; e.outputKnown = known; e.returned = value;
        if (activeReadback) e.activeReadback = *activeReadback;
    }
    ringLock.clear(std::memory_order_release);
}
struct Nesting {
    Parent saved;
    explicit Nesting(Ticket value) : saved(parentResolve) { parentResolve = {value.epoch,value.sequence}; }
    ~Nesting() { parentResolve = saved; }
};
int32_t observeResolve(void *self, int32_t requested) {
    Ticket t;
    uint64_t enteredEpoch = epoch.load(std::memory_order_acquire);
    uintptr_t p = reinterpret_cast<uintptr_t>(self);
    if (armed.load(std::memory_order_acquire) && p >= 0x40 && hasTable(p,resolveTable)) {
        Snapshot pre;
#if !SG_NTP_TESTING
        if (progressObservation) {
            pre = snapshotPlayer(p-0x40, 0, progressObservation->attacher, progressObservation->payload);
        }
#endif
        if (!pre.attacherVerified) pre = snapshotPlayer(p-0x40);
        t = begin(1,p,requested,pre,enteredEpoch);
    }
    Nesting nesting(t);
    int32_t result = originalResolve.load(std::memory_order_acquire)(self,requested);
#if !SG_NTP_TESTING
    if (progressObservation && t.sequence && requested==2 && result==2) {
        progressObservation->player = p-0x40;
        progressObservation->epoch = t.epoch;
    }
#endif
    finish(t,true,result);
    return result;
}
void observeDetermine(void *self, const void *time, int32_t requested, int32_t *output) {
    Ticket t;
    uint64_t enteredEpoch = epoch.load(std::memory_order_acquire);
    uintptr_t p = reinterpret_cast<uintptr_t>(self);
    if (armed.load(std::memory_order_acquire) && p >= 8 && hasTable(p,determineTable) && hasTable(p-8,outerTable)) {
        uintptr_t engine = 0, player = 0;
        Snapshot pre;
        if (readAt(p-8,0x10,engine) && hasTable(engine,engineTable)) {
            if (readAt(engine,0x778,player)) pre = snapshotPlayer(player);
            snapshotRendererSettings(engine,pre);
        }
        snapshotPendingProviders(p-8,pre);
        t = begin(2,p,requested,pre,enteredEpoch);
    }
#if !SG_NTP_TESTING
    struct AuditionScope {
        const uintptr_t previous;
        explicit AuditionScope(uintptr_t outer) : previous(std::exchange(auditionOuter, outer)) {}
        ~AuditionScope() { auditionOuter = previous; }
    } scope(t.sequence && p >= 8 ? p - 8 : 0);
#endif
    originalDetermine.load(std::memory_order_acquire)(self,time,requested,output);
    int32_t value = 0;
    bool known = t.sequence && readAt(reinterpret_cast<uintptr_t>(output),0,value);
    finish(t,known,value);
}
#if !SG_NTP_TESTING
int32_t observeEngineTransition(void *engine, const void *outTrack, const void *outgoing,
                               const void *inTrack, const void *incoming) {
    const auto original = originalEngineTransition.load(std::memory_order_acquire);
    const auto caller = reinterpret_cast<uintptr_t>(__builtin_return_address(0));
    __block int32_t selected = 0;
    if (auditionOuter && caller == image.address(engineTransitionReturn) &&
        SGAutoDJOutgoingTransitionAuditionDetermine(auditionOuter, reinterpret_cast<uintptr_t>(engine), outgoing,
            ^(const void *metadata) { selected = original(engine, outTrack, metadata, inTrack, incoming); })) {
        return selected;
    }
    return original(engine, outTrack, outgoing, inTrack, incoming);
}
static_assert(std::is_same<decltype(&observeEngineTransition),EngineTransition>::value,"engine transition ABI");
void observeAttacherProgress(void *self, const void *progress) {
    const auto original = originalAttacherProgress.load(std::memory_order_acquire);
    if (!armed.load(std::memory_order_acquire)) return original(self, progress);
    // The native progress call sets the outgoing mode and rebuilds the
    // envelope after a successful resolve. Read only when it performed
    // that resolve, with the same attacher still held by the player.
    ProgressObservation observation{reinterpret_cast<uintptr_t>(self), reinterpret_cast<uintptr_t>(progress)};
    struct ProgressScope {
        ProgressObservation *previous;
        explicit ProgressScope(ProgressObservation &current)
            : previous(std::exchange(progressObservation, &current)) {}
        ~ProgressScope() { progressObservation=previous; }
    } scope(observation);
    original(self, progress);
    if (!observation.player) return;
    const auto attacher = reinterpret_cast<uintptr_t>(self);
    const Snapshot after = snapshotPlayer(observation.player, 0, attacher);
    if (!after.attacherVerified) return;
    finish(begin(6, observation.player+0x40, 0, after, observation.epoch), false, 0);
}
static_assert(std::is_same<decltype(&observeAttacherProgress),AttacherProgress>::value,"attacher progress ABI");
#endif
void observeApplyMetadata(void *self, const void *metadata) {
    Ticket t;
    const uint64_t enteredEpoch = epoch.load(std::memory_order_acquire);
    const uintptr_t player = reinterpret_cast<uintptr_t>(self);
    uintptr_t context = 0, attacher = 0;
    if (armed.load(std::memory_order_acquire) && player <= UINTPTR_MAX - 0x40 && hasTable(player,playerTable)) {
        Snapshot incoming;
        incoming.playerVerified = true;
        snapshotFadeMetadata(reinterpret_cast<uintptr_t>(metadata),incoming);
        // The original uses bit 0 at +2A2 to select the dispatch branch.
        // The inactive branch stores a pending AudioMetadata at +15B0.
        uint8_t dispatch = 0;
        int32_t route = -1;
        if (readAt(player,0x2A2,dispatch)) {
            if (!(dispatch&1)) route = 0;
            else if (readAt(player,0xE28,context)) route = context ? 1 : 2;
        }
        if (route==1) readAt(context,0x10,attacher);
        t = begin(3,player+0x40,route,incoming,enteredEpoch);
    }
    const auto original=originalApplyMetadata.load(std::memory_order_acquire);
    original(self,metadata);
    Snapshot readback;
    // Inspect only the same currently bound context. A completed call can
    // still have queued the update and need a later native read to confirm it.
    if (t.sequence && attacher) readback = snapshotPlayer(player,context,attacher);
    finish(t,false,0,readback.attacherVerified ? &readback : nullptr);
}
void observeStageTrack(void *self, const void *loadRequest, const void *callbacks) {
    Ticket ticket;
    const uint64_t enteredEpoch = epoch.load(std::memory_order_acquire);
    const uintptr_t player = reinterpret_cast<uintptr_t>(self);
    if (armed.load(std::memory_order_acquire) && player <= UINTPTR_MAX - 0x40 && hasTable(player,playerTable)) {
        Snapshot incoming;
        incoming.playerVerified = true;
        uint8_t alternatePath = 0;
        uintptr_t stagedTrack = 0;
        // The normal branch at 107BFA104 copies request.track+160 into player+648.
        // Only treat it as the constructor input when that branch is selected.
        if (readAt(player,0x2A8,alternatePath) && alternatePath != 1 &&
            readAt(reinterpret_cast<uintptr_t>(loadRequest),0,stagedTrack) &&
            stagedTrack && stagedTrack <= UINTPTR_MAX-0x160) {
            snapshotFadeMetadata(stagedTrack+0x160,incoming);
        }
        ticket = begin(4,player+0x40,0,incoming,enteredEpoch);
    }
    originalStageTrack.load(std::memory_order_acquire)(self,loadRequest,callbacks);
    finish(ticket,false,0);
}
void observePrepareTrack(void *self, const void *track, uint64_t arg2, uint64_t arg3,
                         const void *options, uint64_t flag, int64_t startPosition, uint64_t flags,
                         const void *configuration, uint32_t mode, const void *audioMetadata, double speed) {
    Ticket ticket;
    const uint64_t enteredEpoch = epoch.load(std::memory_order_acquire);
    const uintptr_t engine = reinterpret_cast<uintptr_t>(self);
    if (armed.load(std::memory_order_acquire) && hasTable(engine,engineTable)) {
        Snapshot incoming;
        snapshotFadeMetadata(reinterpret_cast<uintptr_t>(audioMetadata),incoming);
        ticket = begin(5,engine,0,incoming,enteredEpoch);
    }
    originalPrepareTrack.load(std::memory_order_acquire)(self,track,arg2,arg3,options,flag,
        startPosition,flags,configuration,mode,audioMetadata,speed);
    finish(ticket,false,0);
}
static_assert(std::is_same<decltype(&observePrepareTrack),PrepareTrack>::value,"prebuffer forwarding ABI");
static_assert(std::is_same<decltype(&observeResolve),Resolve>::value,"resolve ABI");
static_assert(std::is_same<decltype(&observeDetermine),Determine>::value,"determine ABI");
static_assert(std::is_same<decltype(&observeApplyMetadata),ApplyMetadata>::value,"audio metadata forwarding ABI");
static_assert(std::is_same<decltype(&observeStageTrack),StageTrack>::value,"track staging forwarding ABI");

// Never touch an executable page. Restore the actual region protection, not an
// assumed READ-only permission. Pointer replacement is conditional on our own
// validated expected value; a foreign observer is never overwritten.
bool replaceSlot(uintptr_t address, uintptr_t expected, uintptr_t replacement) {
#if SG_NTP_TESTING
    extern bool testReplace(uintptr_t,uintptr_t,uintptr_t);
    return testReplace(address,expected,replacement);
#else
    vm_address_t region = address;
    vm_size_t size = 0;
    vm_region_basic_info_data_64_t info = {};
    mach_msg_type_number_t n = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    kern_return_t kr = vm_region_64(mach_task_self(),&region,&size,VM_REGION_BASIC_INFO_64,
        reinterpret_cast<vm_region_info_t>(&info),&n,&object);
    if (object) mach_port_deallocate(mach_task_self(),object);
    if (kr != KERN_SUCCESS || size < sizeof(uintptr_t) || address < region || address-region > size-sizeof(uintptr_t) ||
        (info.protection & VM_PROT_EXECUTE) || !(info.protection & VM_PROT_READ)) return false;
    vm_address_t page = address & ~(static_cast<vm_address_t>(vm_page_size)-1);
    if (vm_protect(mach_task_self(),page,vm_page_size,FALSE,
            info.protection | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS) return false;
    bool changed = __atomic_compare_exchange_n(reinterpret_cast<uintptr_t *>(address),&expected,replacement,
        false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE);
    bool restored = vm_protect(mach_task_self(),page,vm_page_size,FALSE,info.protection) == KERN_SUCCESS;
    if (!restored && changed) {
        uintptr_t ours = replacement;
        __atomic_compare_exchange_n(reinterpret_cast<uintptr_t *>(address),&ours,expected,false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE);
        vm_protect(mach_task_self(),page,vm_page_size,FALSE,info.protection);
    }
    return changed && restored;
#endif
}
template <typename Entry, size_t N>
bool installOptionalObserver(uintptr_t table, size_t offset, uintptr_t targetAddress, const uint32_t (&code)[N],
                                   Entry observer, std::atomic<Entry> &original) {
    const uintptr_t slot = image.address(table)+offset;
    const uintptr_t target = image.address(targetAddress);
    uintptr_t actual = 0;
    uint32_t words[N] = {};
    if (!image.contains(slot,8,false) || !image.contains(target,sizeof(code),true) ||
        !readAt(slot,0,actual) || actual != target || !readAt(target,0,words) ||
        std::memcmp(words,code,sizeof(code))) return false;
    original.store(reinterpret_cast<Entry>(target),std::memory_order_release);
    return replaceSlot(slot,target,reinterpret_cast<uintptr_t>(observer));
}
#if !SG_NTP_TESTING
// Diagnostic only. The lifecycle event does not establish audible PCM.
using ClipLifecycle = void (*)(void *, const void *);
struct ClipLifecycleSample { uintptr_t clip; uint64_t hostTicks; unsigned kind; };
std::atomic<ClipLifecycle> clipOriginals[3];
std::atomic_flag clipLock = ATOMIC_FLAG_INIT;
std::atomic<bool> clipArmed{false};
std::atomic<uint64_t> clipDropped{0};
ClipLifecycleSample clipSamples[128];
size_t clipSampleCount = 0;
NSUInteger clipSlotsInstalled = 0;
// This ARM64 entry writes buffer, scalar count and status to the x8 return
// slot. Observe returned counts only, without inspecting or copying PCM.
struct ClipPCMReadResult { uintptr_t buffer; uint64_t scalarCount; uint8_t status; uint8_t padding[7]; };
static_assert(sizeof(ClipPCMReadResult) == 24,"PCM read indirect result");
using ClipPCMRead = ClipPCMReadResult (*)(void *, void *, uint64_t);
std::atomic<ClipPCMRead> clipReadOriginal{nullptr};
using ClipPCMSpanRead = ClipPCMReadResult (*)(void *, const void *);
std::atomic<ClipPCMSpanRead> clipSpanReadOriginal{nullptr};
std::atomic<uint64_t> clipPCMPullCalls{0}, clipPCMSpanCalls{0};
struct ClipReaderStats { uintptr_t reader; uint64_t firstHostTicks,lastHostTicks,reads,scalarCount; };
ClipReaderStats clipReaders[16];
struct ClipReaderCaller {
    uintptr_t reader, caller, packetSource, packetCaller, sinkTable, sinkEntry;
    uint64_t firstHostTicks, lastHostTicks, reads;
};
ClipReaderCaller clipReaderCallers[32];
using ClipPacketHandler = void (*)(void *, void *);
std::atomic<ClipPacketHandler> clipPacketOriginal{nullptr};
struct ClipPacketContext { uintptr_t source = 0, caller = 0, sinkTable = 0, sinkEntry = 0; };
thread_local ClipPacketContext clipPacketContext;
bool clipPacketInstalled = false;
bool clipReaderInstalled = false, clipSpanReaderInstalled = false;
using ClipGain = float (*)(void *, const float *, size_t, float *, size_t, float, float);
std::atomic<ClipGain> clipGainOriginals[2];
bool clipGainInstalled[2] = {};
struct ClipGainStats {
    uintptr_t processor, caller;
    uint64_t calls, firstHostTicks, lastHostTicks, rampCalls, signalCalls;
    float lastFirstGain, lastEndGain, lastPeak;
    unsigned channels;
};
ClipGainStats clipGains[32];
struct ClipDeliveryStats {
    uintptr_t source, sink;
    uint64_t packets, signalPackets, firstHostTicks, lastHostTicks;
    float lastPeak;
};
ClipDeliveryStats clipDeliveries[16];
std::atomic<ClipPacketHandler> clipDeliveryOriginal{nullptr};
bool clipDeliveryInstalled = false;
// Spotify returns its single-pointer owning packet through x8. This ABI
// wrapper deliberately does no disposal: the original caller keeps ownership.
struct ClipQueuePopResult {
    const uintptr_t *packet;
    ~ClipQueuePopResult() {}
};
static_assert(sizeof(ClipQueuePopResult) == sizeof(uintptr_t),"queue result layout");
using ClipQueuePop = ClipQueuePopResult (*)(void *);
std::atomic<ClipQueuePop> clipQueuePopOriginal{nullptr};
std::atomic<ClipPacketHandler> clipQueuePushOriginal{nullptr};
bool clipQueuePopInstalled = false, clipQueuePushInstalled = false;
struct ClipQueueStats {
    uintptr_t queue, source, consumer;
    uint64_t pushes, pops, nonemptyPops, firstPopTicks, lastPopTicks;
};
ClipQueueStats clipQueues[16];
struct ClipSourcePCM {
    uintptr_t sink;
    uint64_t packets, firstTicks, lastTicks;
    // Preserve the decimator phase across native packets of differing sizes.
    float pcmCarry;
    unsigned pcmCarryScalars;
};
ClipSourcePCM clipPCMSources[16];
bool clipSourceInstalled = false;

// Opt-in comparison against the independently recorded USB output. Keep
// short, fixed-size PCM evidence with the proven native consumer. The
// playback callback never allocates, archives, writes or exposes pointers.
constexpr size_t clipPCMFramesPerPoint = 8;
constexpr size_t clipPCMPoints = 128;
struct ClipPCMBlock {
    uint64_t hostTicks;
    uint32_t sourceID;
    uint32_t points;
    int16_t samples[clipPCMPoints];
};
static_assert(sizeof(ClipPCMBlock) == 272,"exported block layout");
ClipPCMBlock clipPCMBlocks[4096];
size_t clipPCMBlockCount = 0;
size_t clipPCMUnsupported = 0;
bool clipPCMFull = false;
std::atomic<bool> clipPCMArmed{false};

void noteSourcePCM(const float *pcm, size_t scalarCount, ClipSourcePCM &stats, uint64_t ticks) {
    if (clipPCMBlockCount == sizeof(clipPCMBlocks) / sizeof(clipPCMBlocks[0])) {
        clipPCMFull = true;
        return;
    }
    if (!pcm || !scalarCount || scalarCount > 16384 || scalarCount % 2 != 0) {
        ++clipPCMUnsupported;
        return;
    }
    ClipPCMBlock *block = nullptr;
    for (size_t i = 0; i < scalarCount; ++i) {
        const float sample = pcm[i];
        if (std::isfinite(sample)) stats.pcmCarry += std::max(-4.f,std::min(sample,4.f));
        if (++stats.pcmCarryScalars != 2 * clipPCMFramesPerPoint) continue;
        const float average = stats.pcmCarry / (2 * clipPCMFramesPerPoint);
        stats.pcmCarry = 0;
        stats.pcmCarryScalars = 0;
        if (!block || block->points == clipPCMPoints) {
            if (clipPCMBlockCount == sizeof(clipPCMBlocks) / sizeof(clipPCMBlocks[0])) {
                clipPCMFull = true;
                return;
            }
            block = &clipPCMBlocks[clipPCMBlockCount++];
            *block = {};
            block->hostTicks = ticks;
            block->sourceID = static_cast<uint32_t>(&stats - clipPCMSources + 1);
        }
        block->samples[block->points++] = static_cast<int16_t>(average * 8191.f);
    }
}

BOOL wantsFinishedSourcePCM(void) {
    return clipPCMArmed.load(std::memory_order_relaxed) || SGMixAudioWitnessIsArmed();
}

void observeFinishedSourcePCM(uintptr_t key, const float *pcm, size_t frames, uint64_t now) {
    SGMixAudioWitnessSource(key, pcm, frames, now);
    if (!clipPCMArmed.load(std::memory_order_relaxed)) return;
    if (clipLock.test_and_set(std::memory_order_acquire)) {
        clipDropped.fetch_add(1,std::memory_order_relaxed);
        return;
    }
    if (clipPCMArmed.load(std::memory_order_relaxed)) {
        for (auto &stats : clipPCMSources) {
            if (stats.sink && stats.sink != key) continue;
            if (!stats.sink) {
                stats.sink = key;
                stats.firstTicks = now;
            }
            ++stats.packets;
            stats.lastTicks = now;
            noteSourcePCM(pcm,frames*2,stats,now);
            break;
        }
    }
    clipLock.clear(std::memory_order_release);
}

void observeClipQueuePush(void *queue, void *reference) {
    const auto original = clipQueuePushOriginal.load(std::memory_order_acquire);
    if (clipArmed.load(std::memory_order_relaxed) && clipPacketContext.source && queue && reference &&
        *static_cast<const uintptr_t *const *>(reference)) {
        if (clipLock.test_and_set(std::memory_order_acquire)) {
            clipDropped.fetch_add(1,std::memory_order_relaxed);
        } else {
            if (clipArmed.load(std::memory_order_relaxed)) {
                const uintptr_t key = reinterpret_cast<uintptr_t>(queue);
                for (auto &stats : clipQueues) {
                    if (stats.queue && stats.queue != key) continue;
                    if (stats.source && stats.source != clipPacketContext.source) stats = {};
                    stats.queue = key;
                    stats.source = clipPacketContext.source;
                    ++stats.pushes;
                    break;
                }
            }
            clipLock.clear(std::memory_order_release);
        }
    }
    original(queue,reference);
}

ClipQueuePopResult observeClipQueuePop(void *queue) {
    auto result = clipQueuePopOriginal.load(std::memory_order_acquire)(queue);
    if (!clipArmed.load(std::memory_order_relaxed) || !queue) return result;
    if (clipLock.test_and_set(std::memory_order_acquire)) {
        clipDropped.fetch_add(1,std::memory_order_relaxed);
        return result;
    }
    if (clipArmed.load(std::memory_order_relaxed)) {
        const uintptr_t key = reinterpret_cast<uintptr_t>(queue);
        for (auto &stats : clipQueues) {
            if (stats.queue && stats.queue != key) continue;
            stats.queue = key;
            ++stats.pops;
            if (result.packet) {
                const uint64_t now = mach_absolute_time();
                if (!stats.firstPopTicks) stats.firstPopTicks = now;
                stats.lastPopTicks = now;
                ++stats.nonemptyPops;
                stats.consumer = reinterpret_cast<uintptr_t>(__builtin_return_address(0));
            }
            break;
        }
    }
    clipLock.clear(std::memory_order_release);
    return result;
}

void observeClipDelivery(void *sink, void *reference) {
    const auto original = clipDeliveryOriginal.load(std::memory_order_acquire);
    if (clipArmed.load(std::memory_order_relaxed) && clipPacketContext.source && reference && sink &&
            *static_cast<const uintptr_t *>(sink) == image.address(0x10ca7ada0)) {
        // 9.1.90 takes the packet sample pointer at +0x18 and its scalar count
        // at +0x20. The predecessor sends this span to its float multiplier.
        // Read before forwarding because the native entry consumes ownership.
        auto packet = *static_cast<const uintptr_t *const *>(reference);
        if (packet && packet[3] && packet[4] >= 2 && packet[4] <= (1ULL << 20)) {
            const auto *samples = reinterpret_cast<const float *>(packet[3]);
            const size_t count = packet[4];
            float peak = 0;
            for (size_t i = 0; i < 16; ++i) {
                const float sample = std::fabs(samples[i * (count - 1) / 15]);
                if (std::isfinite(sample)) peak = std::max(peak,sample);
            }
            if (clipLock.test_and_set(std::memory_order_acquire)) {
                clipDropped.fetch_add(1,std::memory_order_relaxed);
            } else {
                if (clipArmed.load(std::memory_order_relaxed)) {
                    const uintptr_t key = reinterpret_cast<uintptr_t>(sink);
                    const uint64_t now = mach_absolute_time();
                    for (auto &stats : clipDeliveries) {
                        if (stats.source && (stats.source != clipPacketContext.source || stats.sink != key)) continue;
                        if (!stats.source) stats = {clipPacketContext.source,key,0,0,now,now,0};
                        ++stats.packets;
                        stats.signalPackets += peak > 0.0001f;
                        stats.lastHostTicks = now;
                        stats.lastPeak = peak;
                        break;
                    }
                }
                clipLock.clear(std::memory_order_release);
            }
        }
    }
    original(sink,reference);
}

template <unsigned Channels>
float observeClipGain(void *processor, const float *input, size_t inputCount, float *output, size_t outputCount,
                      float initialGain, float step) {
    const float endGain = clipGainOriginals[Channels-1].load(std::memory_order_acquire)(
        processor,input,inputCount,output,outputCount,initialGain,step);
    const size_t count = std::min(inputCount,outputCount);
    if (!clipArmed.load(std::memory_order_relaxed) || !processor || !output || count < Channels ||
        count > (1ULL << 20) || !std::isfinite(initialGain) || !std::isfinite(endGain)) return endGain;
    const uintptr_t key = reinterpret_cast<uintptr_t>(processor);
    const uintptr_t caller = reinterpret_cast<uintptr_t>(__builtin_return_address(0));
    const size_t frames = count / Channels;
    float peak = 0;
    for (size_t i = 0; i < 16; ++i) {
        const size_t offset = (i * (frames - 1) / 15) * Channels;
        for (unsigned channel = 0; channel < Channels; ++channel) {
            const float sample = std::fabs(output[offset + channel]);
            if (std::isfinite(sample)) peak = std::max(peak,sample);
        }
    }
    if (clipLock.test_and_set(std::memory_order_acquire)) {
        clipDropped.fetch_add(1,std::memory_order_relaxed);
        return endGain;
    }
    if (clipArmed.load(std::memory_order_relaxed)) {
        const uint64_t now = mach_absolute_time();
        for (auto &stats : clipGains) {
            if (stats.processor && (stats.processor != key || stats.caller != caller || stats.channels != Channels)) continue;
            if (!stats.processor) {
                stats.processor = key;
                stats.caller = caller;
                stats.channels = Channels;
                stats.firstHostTicks = now;
            }
            ++stats.calls;
            stats.rampCalls += initialGain != endGain;
            stats.signalCalls += peak > 0.0001f;
            stats.lastHostTicks = now;
            stats.lastFirstGain = initialGain;
            stats.lastEndGain = endGain;
            stats.lastPeak = peak;
            break;
        }
    }
    clipLock.clear(std::memory_order_release);
    return endGain;
}

void noteClipReaderActivity(void *reader, const ClipPCMReadResult &result, uintptr_t caller) {
    if (!reader || !result.buffer || !result.scalarCount || result.scalarCount > (1ULL << 24)) return;
    if (clipLock.test_and_set(std::memory_order_acquire)) {
        clipDropped.fetch_add(1,std::memory_order_relaxed);
        return;
    }
    if (clipArmed.load(std::memory_order_relaxed)) {
        uintptr_t key = reinterpret_cast<uintptr_t>(reader);
        uint64_t now = mach_absolute_time();
        for (auto &stats : clipReaders) {
            if (stats.reader && stats.reader != key) continue;
            if (!stats.reader) { stats.reader = key; stats.firstHostTicks = now; }
            stats.lastHostTicks = now; ++stats.reads; stats.scalarCount += result.scalarCount;
            break;
        }
        for (auto &path : clipReaderCallers) {
            if (path.reader && (path.reader != key || path.caller != caller ||
                    path.packetSource != clipPacketContext.source || path.packetCaller != clipPacketContext.caller ||
                    path.sinkTable != clipPacketContext.sinkTable || path.sinkEntry != clipPacketContext.sinkEntry)) continue;
            if (!path.reader) path = {key, caller, clipPacketContext.source, clipPacketContext.caller,
                clipPacketContext.sinkTable, clipPacketContext.sinkEntry, now, now, 0};
            path.lastHostTicks = now;
            ++path.reads;
            break;
        }
    }
    clipLock.clear(std::memory_order_release);
}

void observeClipPacket(void *source, void *packet) {
    const auto original = clipPacketOriginal.load(std::memory_order_acquire);
    if (!clipArmed.load(std::memory_order_relaxed)) {
        original(source,packet);
        return;
    }
    struct RestoreContext {
        ClipPacketContext previous;
        ~RestoreContext() { clipPacketContext = previous; }
    } restore{clipPacketContext};
    clipPacketContext = {reinterpret_cast<uintptr_t>(source),
        reinterpret_cast<uintptr_t>(__builtin_return_address(0))};
    // This verified packet handler loads its immutable downstream interface at
    // self+8 and dispatches slot +0x28 on that interface during this same call.
    // Sample the target identity only. The pointer is never used after return.
    if (source && *static_cast<const uintptr_t *>(source) == image.address(0x10ca978e0)) {
        auto downstream = static_cast<const uintptr_t *>(source)[1];
        if (downstream) {
            const auto table = *reinterpret_cast<const uintptr_t *>(downstream);
            if (image.contains(table,0x30,false)) {
                clipPacketContext.sinkTable = table;
                clipPacketContext.sinkEntry = reinterpret_cast<const uintptr_t *>(table)[5];
            }
        }
    }
    original(source,packet);
}

ClipPCMReadResult observeClipPCMRead(void *reader, void *output, uint64_t requested) {
    ClipPCMReadResult result = clipReadOriginal.load(std::memory_order_acquire)(reader,output,requested);
    if (clipArmed.load(std::memory_order_relaxed)) {
        clipPCMPullCalls.fetch_add(1,std::memory_order_relaxed);
        if (result.scalarCount <= requested) noteClipReaderActivity(reader,result,
            reinterpret_cast<uintptr_t>(__builtin_return_address(0)));
    }
    return result;
}

ClipPCMReadResult observeClipPCMSpanRead(void *reader, const void *span) {
    ClipPCMReadResult result = clipSpanReadOriginal.load(std::memory_order_acquire)(reader,span);
    if (clipArmed.load(std::memory_order_relaxed)) {
        clipPCMSpanCalls.fetch_add(1,std::memory_order_relaxed);
        noteClipReaderActivity(reader,result,reinterpret_cast<uintptr_t>(__builtin_return_address(0)));
    }
    return result;
}

template<unsigned Kind> void observeClipLifecycle(void *clip, const void *record) {
    if (clipArmed.load(std::memory_order_relaxed)) {
        if (clipLock.test_and_set(std::memory_order_acquire)) {
            clipDropped.fetch_add(1,std::memory_order_relaxed);
        } else {
            if (clipSampleCount < 128) clipSamples[clipSampleCount++] =
                {reinterpret_cast<uintptr_t>(clip), mach_absolute_time(), Kind};
            else clipDropped.fetch_add(1,std::memory_order_relaxed);
            clipLock.clear(std::memory_order_release);
        }
    }
    clipOriginals[Kind].load(std::memory_order_acquire)(clip,record);
}

NSUInteger installClipLifecycleObservers() {
    constexpr uintptr_t slots[] = {0x10ca79360,0x10ca79558,0x10ca79710,0x10ca79b60,0x10ca79d50,0x10ca79f08};
    constexpr uint32_t startCode[] = {0xd100c3ff,0xa9014ff4,0xa9027bfd};
    constexpr uint32_t renderCode[] = {0xd10783ff,0xa91a6ffc,0xa91b57f6};
    NSUInteger installedCount = 0;
    for (uintptr_t slot : slots) {
        installedCount += installOptionalObserver(slot,0,0x1098d383c,startCode,&observeClipLifecycle<0>,clipOriginals[0]);
        installedCount += installOptionalObserver(slot,8,0x1098d38b8,startCode,&observeClipLifecycle<1>,clipOriginals[1]);
        installedCount += installOptionalObserver(slot,24,0x1098d3908,renderCode,&observeClipLifecycle<2>,clipOriginals[2]);
    }
    return installedCount;
}

NSDictionary *clipLifecycleStatus(NSString *action) {
    if ([action isEqual:@"clip-start"] && !clipSlotsInstalled) {
        clipSlotsInstalled = installClipLifecycleObservers();
        constexpr uint32_t readerCode[] = {0xd10303ff,0x6d0523e9};
        // Read the exact entry words from static 9.1.90 evidence before installation.
        clipReaderInstalled = installOptionalObserver(0x10ca1a130,0,0x105dd1ea0,readerCode,
            &observeClipPCMRead,clipReadOriginal);
        constexpr uint32_t spanCode[] = {0xd105c3ff,0x6d1023e9};
        clipSpanReaderInstalled = installOptionalObserver(0x10ca1a128,0,0x1072082c0,spanCode,
            &observeClipPCMSpanRead,clipSpanReadOriginal);
        constexpr uint32_t packetCode[] = {0xd10443ff,0xa90d5ff8,0xa90e57f6};
        clipPacketInstalled = installOptionalObserver(0x10ca97908,0,0x1048adc78,packetCode,
            &observeClipPacket,clipPacketOriginal);
        constexpr uint32_t deliveryCode[] = {0xd10203ff,0xa90557f6,0xa9064ff4};
        clipDeliveryInstalled = installOptionalObserver(0x10ca7ada0,0x28,0x107524cdc,deliveryCode,
            &observeClipDelivery,clipDeliveryOriginal);
        constexpr uint32_t queuePushCode[] = {0xd100c3ff,0xa9014ff4,0xa9027bfd};
        constexpr uint32_t queuePopCode[] = {0xa9bd57f6,0xa9014ff4,0xa9027bfd};
        clipQueuePushInstalled = installOptionalObserver(0x10ca7af90,0x18,0x1027b29e0,queuePushCode,
            &observeClipQueuePush,clipQueuePushOriginal);
        clipQueuePopInstalled = installOptionalObserver(0x10ca7af90,0x30,0x107ada99c,queuePopCode,
            &observeClipQueuePop,clipQueuePopOriginal);
        clipSourceInstalled = SGAutoDJInstallSourcePCMObserver(observeFinishedSourcePCM, wantsFinishedSourcePCM);
        constexpr uint32_t gainCode[] = {0xd10083ff,0xa9017bfd,0x910043fd};
        clipGainInstalled[0] = installOptionalObserver(0x10ca2bfc8,0,0x1075864cc,gainCode,
            &observeClipGain<1>,clipGainOriginals[0]);
        clipGainInstalled[1] = installOptionalObserver(0x10ca2bfd0,0,0x103d51740,gainCode,
            &observeClipGain<2>,clipGainOriginals[1]);
    }
    if ([action isEqual:@"clip-stop"]) clipArmed.store(false,std::memory_order_release);
    const bool witnessStart = [action isEqual:@"clip-pcm-start"];
    const bool pcmStart = witnessStart || [action isEqual:@"clip-pcm-record-start"];
    const bool witnessStop = [action isEqual:@"clip-pcm-stop"];
    const bool pcmStop = witnessStop || [action isEqual:@"clip-pcm-record-stop"];
    if (pcmStop || [action isEqual:@"clip-stop"]) clipPCMArmed.store(false,std::memory_order_release);
    if (witnessStop || [action isEqual:@"clip-stop"] || [action isEqual:@"clip-start"]) SGMixAudioWitnessStop();
    if ([action isEqual:@"clip-start"]) SGMixAudioWitnessResetTrace();
    ClipLifecycleSample samples[128];
    ClipReaderStats readers[16] = {};
    ClipReaderCaller callers[32] = {};
    ClipGainStats gains[32] = {};
    ClipDeliveryStats deliveries[16] = {};
    ClipQueueStats queues[16] = {};
    ClipSourcePCM sourcePCM[16] = {};
    size_t length = 0;
    size_t pcmLength = 0, pcmUnsupported = 0;
    bool pcmFull = false;
    BOOL busy = clipLock.test_and_set(std::memory_order_acquire);
    if (!busy) {
        if ([action isEqual:@"clip-start"]) {
            clipPCMArmed.store(false,std::memory_order_release);
            clipSampleCount = 0;
            std::memset(clipReaders,0,sizeof clipReaders);
            std::memset(clipReaderCallers,0,sizeof clipReaderCallers);
            std::memset(clipGains,0,sizeof clipGains);
            std::memset(clipDeliveries,0,sizeof clipDeliveries);
            std::memset(clipQueues,0,sizeof clipQueues);
            clipDropped.store(0);
            clipPCMPullCalls.store(0);
            clipPCMSpanCalls.store(0);
            clipArmed.store(clipSlotsInstalled > 0 || clipReaderInstalled || clipSpanReaderInstalled ||
                clipPacketInstalled || clipGainInstalled[0] || clipGainInstalled[1],std::memory_order_release);
        }
        if (pcmStart && clipSourceInstalled && clipArmed.load(std::memory_order_relaxed)) {
            clipPCMBlockCount = 0;
            clipPCMUnsupported = 0;
            clipPCMFull = false;
            std::memset(clipPCMSources,0,sizeof clipPCMSources);
            clipPCMArmed.store(true,std::memory_order_release);
        }
        pcmLength = clipPCMBlockCount;
        pcmUnsupported = clipPCMUnsupported;
        pcmFull = clipPCMFull;
        length = clipSampleCount;
        std::memcpy(samples,clipSamples,length * sizeof *samples);
        std::memcpy(readers,clipReaders,sizeof readers);
        std::memcpy(callers,clipReaderCallers,sizeof callers);
        std::memcpy(gains,clipGains,sizeof gains);
        std::memcpy(deliveries,clipDeliveries,sizeof deliveries);
        std::memcpy(queues,clipQueues,sizeof queues);
        std::memcpy(sourcePCM,clipPCMSources,sizeof sourcePCM);
        clipLock.clear(std::memory_order_release);
    }
    if (witnessStart && !busy && clipPCMArmed.load(std::memory_order_relaxed)) SGMixAudioWitnessStart();
    // The driver serializes commands. With PCM capture off and the callback
    // lock acquired at least once above, this memory has no writer.
    NSDictionary *pcmExport = pcmStop && !busy ? @{
        @"encoding":@"le-u64-u32-u32-i16x128",
        @"framesPerPoint":@(clipPCMFramesPerPoint), @"scale":@8191, @"stage":@"assembled-source-packet",
        @"blocks":@(pcmLength), @"unsupported":@(pcmUnsupported), @"full":@(pcmFull),
        @"pcm":[[NSData dataWithBytes:clipPCMBlocks length:pcmLength * sizeof(ClipPCMBlock)] base64EncodedStringWithOptions:0]
    } : @{};
    const uint64_t clockBefore = mach_absolute_time();
    struct timespec wall = {};
    const bool wallRead = clock_gettime(CLOCK_REALTIME,&wall) == 0;
    const uint64_t clockAfter = mach_absolute_time();
    mach_timebase_info_data_t timebase = {};
    mach_timebase_info(&timebase);
    NSMutableArray *events = [NSMutableArray arrayWithCapacity:length];
    NSMutableDictionary *identifiers = [NSMutableDictionary dictionary];
    for (size_t i = 0; i < length; ++i) {
        const auto &sample = samples[i];
        NSNumber *key = @(sample.clip);
        if (!identifiers[key]) identifiers[key] = @(identifiers.count + 1);
        [events addObject:@{@"kind":@[@"mixingStarted",@"mixingEnded",@"renderingStarted"][sample.kind],
            @"clipID":identifiers[key], @"hostTicks":[NSString stringWithFormat:@"%llu",(unsigned long long)sample.hostTicks]}];
    }
    NSMutableArray *readerStats = [NSMutableArray array];
    NSMutableDictionary *packetSources = [NSMutableDictionary dictionary];
    for (const auto &path : callers) {
        if (!path.packetSource) continue;
        NSNumber *key = @(path.packetSource);
        if (!packetSources[key]) packetSources[key] = @(packetSources.count + 1);
    }
    for (const auto &stats : readers) {
        if (!stats.reader) continue;
        NSMutableArray *paths = [NSMutableArray array];
        for (const auto &path : callers) {
            if (path.reader != stats.reader || !image.contains(path.caller,4,true)) continue;
            const uintptr_t returnAddress = preferredBase + (path.caller - image.base);
            NSMutableDictionary *entry = [@{@"returnAddress":[NSString stringWithFormat:@"0x%llx",(unsigned long long)returnAddress],
                @"reads":@(path.reads), @"firstHostTicks":[NSString stringWithFormat:@"%llu",(unsigned long long)path.firstHostTicks],
                @"lastHostTicks":[NSString stringWithFormat:@"%llu",(unsigned long long)path.lastHostTicks]} mutableCopy];
            if (path.packetSource) {
                entry[@"packetSourceID"] = packetSources[@(path.packetSource)];
            }
            if (image.contains(path.packetCaller,4,true)) {
                const uintptr_t packetReturn = preferredBase + (path.packetCaller - image.base);
                entry[@"packetReturnAddress"] = [NSString stringWithFormat:@"0x%llx",(unsigned long long)packetReturn];
            }
            if (image.contains(path.sinkTable,0x30,false) && image.contains(path.sinkEntry,4,true)) {
                const auto table = preferredBase + (path.sinkTable - image.base);
                const auto target = preferredBase + (path.sinkEntry - image.base);
                entry[@"sinkTable"] = [NSString stringWithFormat:@"0x%llx",(unsigned long long)table];
                entry[@"sinkEntry"] = [NSString stringWithFormat:@"0x%llx",(unsigned long long)target];
            }
            [paths addObject:entry];
        }
        [readerStats addObject:@{@"readerID":@(readerStats.count + 1),@"reads":@(stats.reads),
            @"scalarCount":@(stats.scalarCount), @"callers":paths,
            @"firstHostTicks":[NSString stringWithFormat:@"%llu",(unsigned long long)stats.firstHostTicks],
            @"lastHostTicks":[NSString stringWithFormat:@"%llu",(unsigned long long)stats.lastHostTicks]}];
    }
    NSDictionary *clock = wallRead ? @{
        @"wallSeconds":@(wall.tv_sec), @"wallNanoseconds":@(wall.tv_nsec),
        @"hostTicksBefore":[NSString stringWithFormat:@"%llu",(unsigned long long)clockBefore],
        @"hostTicksAfter":[NSString stringWithFormat:@"%llu",(unsigned long long)clockAfter],
        @"timebaseNumerator":@(timebase.numer), @"timebaseDenominator":@(timebase.denom)
    } : @{};
    NSMutableArray *gainStats = [NSMutableArray array];
    for (const auto &stats : gains) {
        if (!stats.processor) continue;
        NSString *caller = @"outside-image";
        if (image.contains(stats.caller,4,true)) {
            const uintptr_t address = preferredBase + (stats.caller - image.base);
            caller = [NSString stringWithFormat:@"0x%llx",(unsigned long long)address];
        }
        [gainStats addObject:@{@"entryID":@(gainStats.count + 1), @"caller":caller,
            @"channels":@(stats.channels), @"calls":@(stats.calls), @"rampCalls":@(stats.rampCalls),
            @"signalCalls":@(stats.signalCalls), @"lastInitialGain":@(stats.lastFirstGain),
            @"lastEndGain":@(stats.lastEndGain), @"lastPeak":@(stats.lastPeak),
            @"firstHostTicks":[NSString stringWithFormat:@"%llu",(unsigned long long)stats.firstHostTicks],
            @"lastHostTicks":[NSString stringWithFormat:@"%llu",(unsigned long long)stats.lastHostTicks]}];
    }
    NSMutableArray *deliveryStats = [NSMutableArray array];
    for (const auto &stats : deliveries) {
        if (!stats.source) continue;
        NSMutableDictionary *delivery = [@{@"entryID":@(deliveryStats.count + 1),
            @"packetSourceID":packetSources[@(stats.source)] ?: @0, @"packets":@(stats.packets),
            @"signalPackets":@(stats.signalPackets), @"lastPeak":@(stats.lastPeak),
            @"firstHostTicks":[NSString stringWithFormat:@"%llu",(unsigned long long)stats.firstHostTicks],
            @"lastHostTicks":[NSString stringWithFormat:@"%llu",(unsigned long long)stats.lastHostTicks]} mutableCopy];
        uintptr_t queue = 0, queueAgain = 0, queueTable = 0, queueEntry = 0;
        if (hasTable(stats.sink,0x10ca7ada0) && readAt(stats.sink,0x1a0,queue) &&
            readAt(queue,0,queueTable) && image.contains(queueTable,0x20,false) &&
            readAt(queueTable,0x18,queueEntry) && image.contains(queueEntry,4,true) &&
            readAt(stats.sink,0x1a0,queueAgain) && queue == queueAgain && hasTable(stats.sink,0x10ca7ada0)) {
            const auto table = preferredBase + (queueTable - image.base);
            const auto target = preferredBase + (queueEntry - image.base);
            delivery[@"queueTable"] = [NSString stringWithFormat:@"0x%llx",(unsigned long long)table];
            delivery[@"queueEntry"] = [NSString stringWithFormat:@"0x%llx",(unsigned long long)target];
        }
        [deliveryStats addObject:delivery];
    }
    NSMutableArray *queueStats = [NSMutableArray array];
    for (const auto &stats : queues) {
        if (!stats.queue) continue;
        NSString *consumer = @"unresolved";
        if (image.contains(stats.consumer,4,true)) {
            const auto address = preferredBase + (stats.consumer - image.base);
            consumer = [NSString stringWithFormat:@"0x%llx",(unsigned long long)address];
        }
        [queueStats addObject:@{@"queueID":@(queueStats.count + 1), @"consumer":consumer,
            @"packetSourceID":packetSources[@(stats.source)] ?: @0, @"pushes":@(stats.pushes),
            @"pops":@(stats.pops), @"nonemptyPops":@(stats.nonemptyPops),
            @"firstPopTicks":[NSString stringWithFormat:@"%llu",(unsigned long long)stats.firstPopTicks],
            @"lastPopTicks":[NSString stringWithFormat:@"%llu",(unsigned long long)stats.lastPopTicks]}];
    }
    NSMutableArray *pcmSourceStats = [NSMutableArray array];
    for (const auto &stats : sourcePCM) {
        if (!stats.sink) continue;
        NSNumber *sourceID = @0;
        for (const auto &delivery : deliveries) {
            if (delivery.sink != stats.sink) continue;
            sourceID = packetSources[@(delivery.source)] ?: @0;
            break;
        }
        [pcmSourceStats addObject:@{@"sourceID":@(&stats-sourcePCM+1), @"packetSourceID":sourceID,
            @"packets":@(stats.packets), @"firstHostTicks":[NSString stringWithFormat:@"%llu",(unsigned long long)stats.firstTicks],
            @"lastHostTicks":[NSString stringWithFormat:@"%llu",(unsigned long long)stats.lastTicks]}];
    }
    return @{@"installedSlots":@(clipSlotsInstalled), @"pcmReaderInstalled":@(clipReaderInstalled),
        @"pcmSpanReaderInstalled":@(clipSpanReaderInstalled), @"pcmPacketInstalled":@(clipPacketInstalled),
        @"pcmGainInstalled":@[@(clipGainInstalled[0]),@(clipGainInstalled[1])], @"pcmGainActivity":gainStats,
        @"pcmDeliveryInstalled":@(clipDeliveryInstalled), @"pcmDeliveryActivity":deliveryStats,
        @"pcmQueueInstalled":@[@(clipQueuePushInstalled),@(clipQueuePopInstalled)], @"pcmQueueActivity":queueStats,
        @"pcmPullCalls":@(clipPCMPullCalls.load()),
        @"pcmSpanCalls":@(clipPCMSpanCalls.load()), @"pcmReaderActivity":readerStats, @"armed":@(clipArmed.load()),
        @"busy":@(busy), @"dropped":@(clipDropped.load()), @"events":events, @"clock":clock,
        @"pcmArmed":@(clipPCMArmed.load()), @"pcmExport":pcmExport, @"pcmSourceActivity":pcmSourceStats,
        @"liveAudioWitness":SGMixAudioWitnessStatus(),
        @"pcmSourceReadsInstalled":@[@(clipSourceInstalled),@(clipSourceInstalled)],
        @"trackIdentityVerified":@NO, @"audioRenderVerified":@NO};
}
#endif

bool install() {
    if (installed) return true;
#if !SG_NTP_TESTING
    if (!SGAutoDJOutgoingTransitionPrepareRouting()) { installReason="audio-metadata-core-hook-unavailable"; return false; }
#endif
    image = nativeImage();
    if (!image.verified) { installReason = "native-uuid-mismatch"; return false; }
    uintptr_t slots[2] = {image.address(resolveTable)+0x20,image.address(determineTable)+0x20};
    uintptr_t targets[2] = {image.address(resolveTarget),image.address(determineTarget)};
    const uint32_t *code[2] = {resolveCode,determineCode};
    for (size_t i = 0; i < 2; ++i) {
        uintptr_t actual = 0; uint32_t words[2] = {};
        if (!image.contains(slots[i],8,false) || !image.contains(targets[i],8,true) ||
            !readAt(slots[i],0,actual) || actual != targets[i] || !readAt(targets[i],0,words) ||
            std::memcmp(words,code[i],8)) { installReason = "native-slot-or-entry-mismatch"; return false; }
    }
    originalResolve = reinterpret_cast<Resolve>(targets[0]);
    originalDetermine = reinterpret_cast<Determine>(targets[1]);
    if (!replaceSlot(slots[0],targets[0],reinterpret_cast<uintptr_t>(&observeResolve))) {
        installReason = "resolve-slot-write-failed"; return false;
    }
    if (!replaceSlot(slots[1],targets[1],reinterpret_cast<uintptr_t>(&observeDetermine))) {
        replaceSlot(slots[0],reinterpret_cast<uintptr_t>(&observeResolve),targets[0]);
        installReason = "determine-slot-write-failed"; return false;
    }
#if SG_NTP_TESTING
    metadataObserverInstalled = installOptionalObserver(playerTable,applyMetadataSlot,applyMetadataTarget,applyMetadataCode,
        &observeApplyMetadata,originalApplyMetadata);
#else
    // Core owns projection. The event observer wraps its adapter and forwards
    // through it once; Core explicitly recognizes this bridge on later init.
    const uintptr_t coreApply=SGAutoDJOutgoingTransitionAudioMetadataApplyHook();
    originalApplyMetadata.store(reinterpret_cast<ApplyMetadata>(coreApply),std::memory_order_release);
    metadataObserverInstalled=SGAutoDJOutgoingTransitionRegisterAudioMetadataBridge(
        reinterpret_cast<uintptr_t>(&observeApplyMetadata),coreApply);
#endif
    stageObserverInstalled = installOptionalObserver(playerTable,stageTrackSlot,stageTrackTarget,stageTrackCode,
        &observeStageTrack,originalStageTrack);
    prepareObserverInstalled = installOptionalObserver(engineTable,prepareTrackSlot,prepareTrackTarget,prepareTrackCode,
        &observePrepareTrack,originalPrepareTrack);
#if !SG_NTP_TESTING
    engineObserverInstalled = installOptionalObserver(engineTable,engineTransitionSlot,engineTransitionTarget,
        engineTransitionCode,&observeEngineTransition,originalEngineTransition);
    progressObserverInstalled = installOptionalObserver(attacherTable,attacherProgressSlot,attacherProgressTarget,
        attacherProgressCode,&observeAttacherProgress,originalAttacherProgress);
#endif
    installed = true; installReason = "verified-two-slot-observers";
    return true;
}
NSDictionary *snapshotDictionary(const Snapshot &s) {
    NSMutableDictionary *d = [@{@"timing":@"before-original-call", @"coherentAtomicSnapshot":@NO, @"playerVerified":@(s.playerVerified),
        @"attemptedKnown":@(s.attemptedKnown), @"attacherVerified":@(s.attacherVerified),
        @"fadeMetadataKnown":@(s.fadeMetadataKnown), @"nativeRendererSettingsKnown":@(s.nativeRendererSettingsKnown),
        @"nativeRendererSettingsSamplesMatch":@(s.nativeRendererSettingsSamplesMatch)} mutableCopy];
    // This probe observes native metadata, attacher/controller state, and a
    // small global renderer-settings record. It has no supported per-deck
    // rate/curve getter and no event-time URI/UID/session/playback binding.
    // Keep those limits next to every snapshot so downstream reports cannot
    // mistake a matching TrackInfo window for renderer or occurrence proof.
    NSMutableDictionary *evidence = [@{
        @"level":s.attacherVerified?@"native-attacher-state-readback":
            (s.playerVerified?@"native-player-state-readback":@"unverified-native-snapshot"),
        @"occurrenceBindingAvailable":@NO,
        @"occurrenceBindingLimit":@"event has probe epoch/object/parent sequence only; no event-time URI, UID, session, or playback ID",
        @"perDeckRateReadbackAvailable":@NO,
        @"perDeckRateReadbackLimit":@"no supported per-deck renderer rate field is read by this probe",
        @"fullPerDeckCurveReadbackAvailable":@NO,
        @"renderedAudioVerified":@NO
    } mutableCopy];
    if (s.fadeMetadataKnown) {
        evidence[@"fadeTiming"] = @{
            @"available":@YES,
            @"source":@"native-fade-metadata",
            @"unit":@"milliseconds",
            @"presentationClockAligned":@NO,
            @"meaning":@"native cue/duration values; source-to-presentation mapping is not established"
        };
    } else {
        evidence[@"fadeTiming"] = @{@"available":@NO,@"source":@"native-fade-metadata"};
    }
    if (s.progressTime.denominator > 0) {
        evidence[@"nativeTimelineClock"] = @{
            @"available":@YES,
            @"representation":@"exact-native-rational-clock-values",
            @"mapsToTrackSourceTime":@NO,
            @"meaning":@"progress and attacher thresholds are preserved as rationals; their media-time mapping is unknown"
        };
    } else {
        evidence[@"nativeTimelineClock"] = @{@"available":@NO};
    }
    if (s.compiledCutoffKnown) {
        evidence[@"compiledOutgoingCutoff"] = @{
            @"available":@YES,
            @"pointCount":@(s.compiledCutoffPointCount),
            @"signature": [NSString stringWithFormat:@"%016llx",(unsigned long long)s.compiledCutoffSignature],
            @"fullCurveSamplesAvailable":@NO,
            @"meaning":@"compiled outgoing cutoff summary only; not full curve or audible-render proof"
        };
    } else {
        evidence[@"compiledOutgoingCutoff"] = @{@"available":@NO};
    }
    if (s.nativeRendererSettingsKnown) {
        evidence[@"globalRendererSettings"] = @{
            @"available":@YES,
            @"doubleReadStable":@(s.nativeRendererSettingsSamplesMatch),
            @"perDeck":@NO,
            @"meaning":@"global gapless/crossfade settings; not a transition-specific rate or curve readback"
        };
    } else {
        evidence[@"globalRendererSettings"] = @{@"available":@NO};
    }
    d[@"rendererEvidenceLimits"] = evidence;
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
    if (s.progressTime.denominator > 0) {
        NSMutableDictionary *clock = [NSMutableDictionary dictionary];
        const auto record = [&](NSString *key, TimelineTime time) {
            if (time.denominator > 0) clock[key] = @{@"numerator":@(time.numerator), @"denominator":@(time.denominator)};
        };
        record(@"progress", s.progressTime);
        record(@"baseC18", s.timelineBaseC18);
        record(@"baseC28", s.timelineBaseC28);
        record(@"baseC38", s.timelineBaseC38);
        d[@"nativeTimelineClock"] = clock;
    }
    if (s.compiledCutoffKnown) {
        d[@"compiledCutoffPointCount"] = @(s.compiledCutoffPointCount);
        d[@"compiledCutoffSignature"] = [NSString stringWithFormat:@"%016llx",
            (unsigned long long)s.compiledCutoffSignature];
    }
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
}

#if !SG_NTP_TESTING
NSDictionary *SGNativeOutgoingRoutingWitness(const char *currentURI,const char *currentUID) {
    return SGAutoDJOutgoingTransitionWitness(currentURI,currentUID);
}
NSDictionary *SGNativeApplyOutgoingTrackInfo(uint64_t revision,const char *uri,const char *uid,
    uintptr_t projectedSource,int32_t cue,int32_t duration) {
    return SGAutoDJOutgoingTransitionApply(revision,uri,uid,projectedSource,cue,duration);
}
NSDictionary *SGNativeReconcileOutgoingTrackInfo(uint64_t revision,const char *uri,const char *uid,
    NSDictionary *receipt,BOOL permitReapply) {
    return SGAutoDJOutgoingTransitionReconcile(revision,uri,uid,receipt,permitReapply);
}
void SGNativeCancelOutgoingTrackInfo(uint64_t revision,const char *uri,const char *uid) {
    SGAutoDJOutgoingTransitionCancel(revision,uri,uid);
}
BOOL SGNativeOutgoingTrackInfoNeedsCleanup(uint64_t revision,const char *uri,const char *uid) {
    return SGAutoDJOutgoingTransitionNeedsCleanup(revision,uri,uid);
}
NSDictionary *SGNativeRestoreOutgoingTrackInfo(uint64_t revision,const char *uri,const char *uid) {
    return SGAutoDJOutgoingTransitionRestore(revision,uri,uid);
}
#endif

#if !SG_NTP_TESTING
NSDictionary<NSString *, NSData *> *SGNativePendingIncomingFadeSnapshot(uintptr_t row) {
    return SGAutoDJIncomingTransitionFadeSnapshot(row);
}
NSString *SGNativePendingProviderArm(uint64_t revision, const char *currentURI,
    const char *currentUID, const char *nextURI, const char *nextUID,
    NSDictionary<NSString *, NSData *> *baseline, NSDictionary<NSString *, NSData *> *projected) {
    return SGAutoDJIncomingTransitionArm(revision,currentURI,currentUID,nextURI,nextUID,240,baseline,projected);
}
void SGNativePendingProviderStop(void) {
    SGAutoDJIncomingTransitionStop();
}
#endif

BOOL SGNativeTransitionPrepareRouting(void) {
    @synchronized (NSProcessInfo.processInfo) {
#if SG_NTP_TESTING
        if (!installed && !install()) return NO;
        return YES;
#else
        if (!SGAutoDJOutgoingTransitionPrepareRouting()) return NO;
        if (!installed && !install()) return NO;
        return YES;
#endif
    }
}

BOOL SGNativeInstallMixSourceWitness(void) {
#if !SG_NTP_TESTING
    return SGAutoDJInstallSourcePCMObserver(observeFinishedSourcePCM, wantsFinishedSourcePCM);
#else
    return NO;
#endif
}

NSDictionary *SGNativeTransitionProbeCommand(NSDictionary *params, NSString **error) {
    if (error) *error = nil;
    id value = params[@"action"] ?: @"status";
#if !SG_NTP_TESTING
    if ([value isEqual:@"clip-start"] || [value isEqual:@"clip-stop"] || [value isEqual:@"clip-status"] ||
        [value isEqual:@"clip-pcm-start"] || [value isEqual:@"clip-pcm-stop"] ||
        [value isEqual:@"clip-pcm-record-start"] || [value isEqual:@"clip-pcm-record-stop"]) {
        @synchronized (NSProcessInfo.processInfo) { return clipLifecycleStatus(value); }
    }
#endif
    if (![value isKindOfClass:NSString.class] || ![@[@"status",@"start",@"stop"] containsObject:value]) {
        if (error) *error = @"action must be status, start, or stop"; return nil;
    }
    // Starting or stopping the observation ring must leave the production
    // incoming provider projection armed for the current occurrence.
    @synchronized (NSProcessInfo.processInfo) {
        if (!installed) install();
        if ([value isEqual:@"start"] && !installed) {
            if (error) *error = @"Native transition observer ABI is unavailable";
            return nil;
        }
        if (ringLock.test_and_set(std::memory_order_acquire)) {
            if (error) *error = @"Transition observation ring is busy; retry status"; return nil;
        }
        if ([value isEqual:@"start"]) {
            armed.store(false,std::memory_order_release); ++epoch;
            count = objectCount = 0; std::memset(ring,0,sizeof(ring)); std::memset(objects,0,sizeof(objects));
            dropped.store(0); armed.store(true,std::memory_order_release);
        } else if ([value isEqual:@"stop"]) armed.store(false,std::memory_order_release);
        Event copy[64]; size_t length = count;
        std::memcpy(copy,ring,sizeof(copy));
        uint64_t currentEpoch = epoch;
        ringLock.clear(std::memory_order_release);
        NSMutableArray *events = [NSMutableArray arrayWithCapacity:length];
        for (size_t i = 0; i < length; ++i) {
            const Event &e = copy[i];
            NSMutableDictionary *d = [@{@"sequence":@(e.sequence), @"epoch":@(e.epoch),
                @"kind":e.kind == 1 ? @"resolve" : e.kind == 2 ? @"determine" :
                    e.kind == 3 ? @"apply-audio-metadata" : e.kind == 4 ? @"stage-track" :
                    e.kind == 5 ? @"prepare-track" : @"after-attacher-progress",
                @"objectID":@(e.objectID), @"uptimeNanos":@(e.uptimeNanos),
                @"outputHostTicks":@(e.outputHostTicks),
                @"parentResolveSequence":@(e.parent), @"requestedMode":@(e.requested),
                @"completionObserved":@(e.complete), @"resultKnown":@(e.outputKnown),
                @"pre":snapshotDictionary(e.pre)} mutableCopy];
            if (e.outputKnown) d[@"returnedMode"] = @(e.returned);
            if (e.kind==3) {
                [d removeObjectForKey:@"requestedMode"];
                if (e.activeReadback.attacherVerified) {
                    NSMutableDictionary *readback = [snapshotDictionary(e.activeReadback) mutableCopy];
                    readback[@"timing"] = @"after-track-player-dispatch";
                    d[@"activeReadback"] = readback;
                }
                d[@"dispatchBranch"] = e.requested==0 ? @"pending" : e.requested==1 ? @"active" :
                    e.requested==2 ? @"active-without-context" : @"unknown";
            }
            if (e.kind>=4) [d removeObjectForKey:@"requestedMode"];
            if (e.kind==6) {
                NSMutableDictionary *readback=[snapshotDictionary(e.pre) mutableCopy];
                readback[@"timing"]=@"after-native-progress";
                d[@"pre"]=readback;
            }
            [events addObject:d];
        }
        BOOL projected=NO, projectionArmed=NO;
#if !SG_NTP_TESTING
        NSDictionary *pendingStatus=SGAutoDJIncomingTransitionStatus();
        NSDictionary *outgoingStatus=SGNativeOutgoingRoutingWitness(nullptr,nullptr);
        projected=[pendingStatus[@"applied"] unsignedLongLongValue]!=0 ||
            [pendingStatus[@"advanceApplied"] unsignedLongLongValue]!=0 ||
            [outgoingStatus[@"determineAuditions"] unsignedLongLongValue]!=0;
        projectionArmed=[pendingStatus[@"armed"] boolValue];
#endif
        return @{
#if !SG_NTP_TESTING
            @"outgoingRouting":outgoingStatus,
            @"pendingProjection":pendingStatus,
            @"engineObserverInstalled":@(engineObserverInstalled),
            @"progressObserverInstalled":@(progressObserverInstalled),
#endif
            @"installed":@(installed), @"metadataObserverInstalled":@(metadataObserverInstalled),
            @"stageObserverInstalled":@(stageObserverInstalled), @"prepareObserverInstalled":@(prepareObserverInstalled),
            @"armed":@(armed.load()), @"observationOnly":@(!projectionArmed&&!projected),
            @"playbackUnmodified":@(!projected), @"renderVerified":@NO,
            @"reason":[NSString stringWithUTF8String:installReason], @"epoch":@(currentEpoch),
            @"capacity":@64, @"count":@(length), @"full":@(length == 64),
            @"dropped":@(dropped.load()), @"events":events,
            @"completionLimit":@"false means in-flight, native unwind, or dropped completion; it does not prove a throw",
            @"armBeforeNativeSelection":@YES, @"outgoingModeTiming":@"pre-call; acceptance is stored after resolve returns"};
    }
}

#if !SG_NTP_TESTING
__attribute__((constructor)) static void SGNativeTransitionProbeInstall(void) {
    @autoreleasepool { install(); } // Forwarding installed early; logging stays off.
}
#endif
#endif
