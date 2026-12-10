#import "SGAutoDJSilence.h"
#import "SGAutoDJQuiet.h"
#import "SGAutoDJCapture.h"
#import "Shared/Player/SpeedPitch.h"
#import "Shared/Lossless/SGLossless.h"
#include <mach/mach_time.h>
#include <stdatomic.h>

_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2 && ATOMIC_BOOL_LOCK_FREE == 2,
    "Raw-source monitor requires always-lock-free atomics");
enum { SGQuietQueueCapacity = 2048 };
typedef struct { atomic_uint_fast64_t sequence; SGAutoDJQuietObservation value; } SGQuietSlot;
// Bounded MPSC queue: the rare old/new music-render overlap is safe. Producers try ONCE, never
// wait or spin; contention/full invalidates the generation. One main-thread consumer owns meter.
static SGQuietSlot sg_quietSlots[SGQuietQueueCapacity];
static atomic_uint_fast64_t sg_quietHead, sg_quietGeneration = 1;
static atomic_bool sg_quietEnabled;
static uint64_t sg_quietTail;
static SGAutoDJQuietMeter sg_quietMeter;
static double sg_quietSecondsPerTick;
static BOOL sg_quietInstalled;

static void queueObservation(SGAutoDJQuietObservation observation) {
    uint_fast64_t head = atomic_load_explicit(&sg_quietHead, memory_order_relaxed);
    SGQuietSlot *slot = &sg_quietSlots[head % SGQuietQueueCapacity];
    if (atomic_load_explicit(&slot->sequence, memory_order_acquire) != head ||
        !atomic_compare_exchange_strong_explicit(&sg_quietHead, &head, head + 1,
            memory_order_relaxed, memory_order_relaxed)) {
        atomic_fetch_add_explicit(&sg_quietGeneration, 1, memory_order_relaxed); return;
    }
    slot->value = observation;
    atomic_store_explicit(&slot->sequence, head + 1, memory_order_release);
}
static void observeSource(uint64_t epoch, double sourceFrame, double rate, uint64_t host,
    UInt32 frames, UInt32 flags, UInt32 channels, UInt32 bytesPerFrame,
    OSStatus status, AudioUnitRenderActionFlags renderFlags, const AudioBufferList *data) {
#if SG_DRIVER
    SGAutoDJCaptureIngest(epoch, sourceFrame, rate, host, frames, flags, channels, bytesPerFrame,
        status, renderFlags, data);
#endif
    SGLosslessObserveMatchPCM(epoch,sourceFrame,rate,frames,flags,channels,bytesPerFrame,status,renderFlags,data);
    if (!atomic_load_explicit(&sg_quietEnabled, memory_order_relaxed)) return;
    uint64_t generation = atomic_load_explicit(&sg_quietGeneration, memory_order_relaxed);
    SGAutoDJQuietBuffer buffers[SGAutoDJQuietMaxBuffers];
    UInt32 count = data ? data->mNumberBuffers : 0;
    if (count <= SGAutoDJQuietMaxBuffers) {
        for (UInt32 b = 0; b < count; ++b) buffers[b] = (SGAutoDJQuietBuffer){
            data->mBuffers[b].mData, data->mBuffers[b].mDataByteSize, data->mBuffers[b].mNumberChannels};
    }
    SGAutoDJQuietObservation observation = SGAutoDJQuietAnalyze(epoch, generation, sourceFrame,
        rate, host * sg_quietSecondsPerTick, frames, flags, channels, bytesPerFrame, buffers, count,
        status != noErr, (renderFlags & kAudioUnitRenderAction_OutputIsSilence) != 0);
    if (!observation.valid) observation.generation =
        atomic_fetch_add_explicit(&sg_quietGeneration, 1, memory_order_relaxed) + 1;
    queueObservation(observation);
}
void SGAutoDJSilenceInstall(void) {
    if (sg_quietInstalled) return;
    mach_timebase_info_data_t timebase;
    if (mach_timebase_info(&timebase) != KERN_SUCCESS || !timebase.denom) return;
    sg_quietSecondsPerTick = (double)timebase.numer / timebase.denom / 1e9;
    for (uint64_t i = 0; i < SGQuietQueueCapacity; ++i) atomic_init(&sg_quietSlots[i].sequence, i);
    sg_quietInstalled = YES;
    SGPlayerSetSourceMonitor(observeSource);
}
void SGAutoDJSilenceReset(void) {
    atomic_fetch_add_explicit(&sg_quietGeneration, 1, memory_order_relaxed);
    SGAutoDJQuietReset(&sg_quietMeter);
}
void SGAutoDJSilenceSetEnabled(BOOL enabled) {
    if (enabled) SGAutoDJSilenceInstall();
    if (atomic_exchange_explicit(&sg_quietEnabled, enabled, memory_order_relaxed) != (bool)enabled)
        SGAutoDJSilenceReset();
}
NSDictionary *SGAutoDJSilenceSnapshot(void) {
    uint64_t generation = atomic_load_explicit(&sg_quietGeneration, memory_order_relaxed);
    uint64_t epoch = SGPlayerSourceEpoch();
    for (unsigned i = 0; sg_quietInstalled && i < SGQuietQueueCapacity; ++i) {
        SGQuietSlot *slot = &sg_quietSlots[sg_quietTail % SGQuietQueueCapacity];
        if (atomic_load_explicit(&slot->sequence, memory_order_acquire) != sg_quietTail + 1) break;
        SGAutoDJQuietObservation observation = slot->value;
        atomic_store_explicit(&slot->sequence, sg_quietTail + SGQuietQueueCapacity, memory_order_release);
        ++sg_quietTail;
        if (observation.generation == generation && observation.epoch == epoch)
            SGAutoDJQuietConsume(&sg_quietMeter, &observation);
    }
    uint64_t latestGeneration = atomic_load_explicit(&sg_quietGeneration, memory_order_relaxed);
    uint64_t latestEpoch = SGPlayerSourceEpoch();
    if (latestGeneration != generation || latestEpoch != epoch) {
        generation = latestGeneration; epoch = latestEpoch; SGAutoDJQuietReset(&sg_quietMeter);
    }
    SGAutoDJQuietEvidence evidence = SGAutoDJQuietRead(&sg_quietMeter, epoch, generation,
        mach_absolute_time() * sg_quietSecondsPerTick);
    if (!atomic_load_explicit(&sg_quietEnabled, memory_order_relaxed)) evidence = (SGAutoDJQuietEvidence){
        .epoch=epoch, .generation=generation, .lastAgeSeconds=-1};
    return @{@"known":@(evidence.known), @"quietSeconds":@(evidence.quietSeconds),
        @"heardSeconds":@(evidence.heardSeconds), @"lastAgeSeconds":@(evidence.lastAgeSeconds),
        @"epoch":@(epoch), @"generation":@(generation)};
}
