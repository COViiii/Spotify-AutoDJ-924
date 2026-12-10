#import "SGAutoDJTempoOutput.h"
#include <stdatomic.h>

// One publisher on main, one render owner. Read the serial on both sides of
// the payload to reject an interrupted or superseded publication. All fields
// are lock-free scalars on arm64, including the intermediate snapshots.
static _Atomic(uint64_t) requested, releaseSerial, nextSerial, outputKey, epochKey, controlKey;
static _Atomic(double) seconds, entryRate, exitRate, easeIn;
static atomic_flag rendering = ATOMIC_FLAG_INIT;
static SGAutoDJTempoDSP dsp;
static uint64_t currentSerial;
static double nextSample;

void SGAutoDJTempoOutputStop(void) { atomic_store(&requested, 0); }
void SGAutoDJTempoOutputRelease(void) { atomic_store(&releaseSerial, atomic_load(&requested)); }
bool SGAutoDJTempoOutputArmed(void) { return atomic_load_explicit(&requested, memory_order_relaxed) != 0; }

void SGAutoDJTempoOutputStart(AudioUnit output, uint64_t epoch, uint64_t control, SGAutoDJTempoCurve curve) {
    SGAutoDJTempoOutputStop();
    if (!output || !epoch || !control || !curve.seconds) return;
    atomic_store(&outputKey, (uintptr_t)output);
    atomic_store(&epochKey, epoch);
    atomic_store(&controlKey, control);
    atomic_store(&seconds, curve.seconds);
    atomic_store(&entryRate, curve.entryRate);
    atomic_store(&exitRate, curve.exitRate);
    atomic_store(&easeIn, curve.easeInSeconds);
    atomic_store(&requested, atomic_fetch_add(&nextSerial, 1) + 1);
}

void SGAutoDJTempoOutputRender(AudioUnit unit, uint64_t epoch, uint64_t control, double rate,
        double sampleTime, unsigned frames, unsigned flags, unsigned channels, unsigned bytes,
        AudioUnitRenderActionFlags actionFlags, AudioBufferList *data) {
    uint64_t serial = atomic_load(&requested);
    if (!serial || atomic_flag_test_and_set_explicit(&rendering, memory_order_acquire)) return;
    bool split = (flags & kAudioFormatFlagIsNonInterleaved) != 0;
    unsigned stride = split ? 1 : channels;
    bool valid = (uintptr_t)unit == atomic_load(&outputKey) && epoch == atomic_load(&epochKey) &&
        control == atomic_load(&controlKey) && isfinite(sampleTime) && frames && frames <= 32768 &&
        !(actionFlags & (kAudioUnitRenderAction_PostRenderError | kAudioUnitRenderAction_OutputIsSilence)) &&
        (flags & kAudioFormatFlagIsFloat) && !(flags & kAudioFormatFlagIsBigEndian) && bytes == 4 &&
        channels == 2 && data && data->mNumberBuffers == (split ? 2u : 1u);
    for (unsigned i = 0; valid && i < data->mNumberBuffers; i++) {
        valid = data->mBuffers[i].mNumberChannels == stride && data->mBuffers[i].mData &&
            data->mBuffers[i].mDataByteSize >= frames * stride * sizeof(float);
    }
    if (valid && serial != currentSerial) {
        SGAutoDJTempoCurve curve = {atomic_load(&seconds), atomic_load(&entryRate), atomic_load(&exitRate), atomic_load(&easeIn)};
        valid = SGAutoDJTempoDSPBegin(&dsp, curve, rate);
        nextSample = sampleTime;
        currentSerial = serial;
    }
    valid = valid && dsp.rate == rate && fabs(nextSample - sampleTime) < .5;
    if (valid && atomic_load(&requested) == serial) {
        if (serial == atomic_load(&releaseSerial) && !dsp.releaseLength)
            dsp.releaseLength = (int)llround(rate * .020);
        float *left = data->mBuffers[0].mData;
        float *right = split ? data->mBuffers[1].mData : left + 1;
        SGAutoDJTempoDSPProcess(&dsp, left, right, frames, stride);
        nextSample = sampleTime + frames;
    }
    // A stale callback must never cancel a subsequent occurrence's request.
    if (!valid || dsp.at >= dsp.length) atomic_compare_exchange_strong(&requested, &serial, 0);
    atomic_flag_clear_explicit(&rendering, memory_order_release);
}
