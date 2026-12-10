#include "SGAutoDJQuiet.h"
#include <math.h>
#include <string.h>

SGAutoDJQuietObservation SGAutoDJQuietAnalyze(uint64_t epoch, uint64_t generation,
    double sourceFrame, double sampleRate, double hostSeconds, uint32_t frames,
    uint32_t flags, uint32_t channels, uint32_t bytesPerFrame,
    const SGAutoDJQuietBuffer *buffers, uint32_t bufferCount, bool nativeError, bool nativeSilence) {
    SGAutoDJQuietObservation result = {.epoch=epoch, .generation=generation, .sourceFrame=sourceFrame,
        .sampleRate=sampleRate, .hostSeconds=hostSeconds, .frames=frames};
    bool planar = (flags & SGAutoDJQuietNonInterleaved) != 0;
    if (!epoch || !generation || nativeError || nativeSilence || !buffers || !frames ||
        frames > SGAutoDJQuietMaxFrames || !channels || channels > SGAutoDJQuietMaxChannels ||
        !(flags & SGAutoDJQuietFloat) || !(flags & SGAutoDJQuietPacked) ||
        (flags & (SGAutoDJQuietBigEndian | SGAutoDJQuietSignedInteger | SGAutoDJQuietAlignedHigh)) ||
        !isfinite(sourceFrame) || sourceFrame < 0 || !isfinite(sampleRate) || sampleRate <= 0 ||
        !isfinite(hostSeconds) || hostSeconds < 0 || !isfinite(sourceFrame + frames) ||
        !bufferCount || bufferCount > SGAutoDJQuietMaxBuffers ||
        (planar ? bufferCount != channels || bytesPerFrame != sizeof(float) :
                  bufferCount != 1 || bytesPerFrame != channels * sizeof(float))) return result;
    for (uint32_t b = 0; b < bufferCount; ++b) {
        uint32_t inBuffer = planar ? 1 : channels;
        if (!buffers[b].data || buffers[b].channels != inBuffer ||
            buffers[b].byteCount < (size_t)frames * inBuffer * sizeof(float) ||
            (uintptr_t)buffers[b].data % _Alignof(float)) return result;
    }
    for (uint32_t i = 0; i < frames; ++i) {
        bool quiet = true;
        for (uint32_t channel = 0; channel < channels; ++channel) {
            const float *samples = buffers[planar ? channel : 0].data;
            float value = samples[planar ? i : (size_t)i * channels + channel];
            if (!isfinite(value)) return result;
            if (fabsf(value) >= 1e-4f) quiet = false;
        }
        if (quiet) ++result.trailingQuietFrames;
        else { ++result.audibleFrames; result.trailingQuietFrames = 0; }
    }
    result.valid = true;
    return result;
}

void SGAutoDJQuietReset(SGAutoDJQuietMeter *meter) { if (meter) memset(meter, 0, sizeof(*meter)); }
void SGAutoDJQuietConsume(SGAutoDJQuietMeter *m, const SGAutoDJQuietObservation *o) {
    if (!m || !o) return;
    if (!o->valid || !o->epoch || !o->generation || !o->frames || o->frames > SGAutoDJQuietMaxFrames ||
        o->audibleFrames > o->frames || o->trailingQuietFrames > o->frames - o->audibleFrames ||
        (!o->audibleFrames && o->trailingQuietFrames != o->frames) ||
        !isfinite(o->sourceFrame) || o->sourceFrame < 0 || !isfinite(o->sourceFrame + o->frames) ||
        !isfinite(o->sampleRate) || o->sampleRate <= 0 || !isfinite(o->hostSeconds) || o->hostSeconds < 0) {
        SGAutoDJQuietReset(m); return;
    }
    if (!m->known || m->epoch != o->epoch || m->generation != o->generation || m->sampleRate != o->sampleRate ||
        fabs(m->expectedSourceFrame - o->sourceFrame) > .5 || o->hostSeconds < m->lastHostSeconds ||
        o->hostSeconds - m->lastHostSeconds > .3) SGAutoDJQuietReset(m);
    m->epoch = o->epoch; m->generation = o->generation; m->sampleRate = o->sampleRate;
    m->expectedSourceFrame = o->sourceFrame + o->frames; m->lastHostSeconds = o->hostSeconds;
    if (m->heardFrames > UINT64_MAX - o->audibleFrames ||
        (!o->audibleFrames && m->quietFrames > UINT64_MAX - o->frames)) { SGAutoDJQuietReset(m); return; }
    m->heardFrames += o->audibleFrames;
    if (!o->audibleFrames) m->quietFrames += o->frames;
    else m->quietFrames = o->trailingQuietFrames;
    m->heardSeconds = m->heardFrames / o->sampleRate; m->quietSeconds = m->quietFrames / o->sampleRate;
    m->known = isfinite(m->heardSeconds) && isfinite(m->quietSeconds);
    if (!m->known) SGAutoDJQuietReset(m);
}
SGAutoDJQuietEvidence SGAutoDJQuietRead(const SGAutoDJQuietMeter *m,
    uint64_t epoch, uint64_t generation, double nowSeconds) {
    SGAutoDJQuietEvidence e = {.epoch=epoch, .generation=generation, .lastAgeSeconds=-1};
    if (!m || !m->known || m->epoch != epoch || m->generation != generation ||
        !isfinite(nowSeconds) || nowSeconds < m->lastHostSeconds) return e;
    e.lastAgeSeconds = nowSeconds - m->lastHostSeconds;
    if (e.lastAgeSeconds > .3) return e;
    e.known = true; e.quietSeconds = m->quietSeconds; e.heardSeconds = m->heardSeconds; return e;
}
bool SGAutoDJQuietTerminalEligible(SGAutoDJQuietEvidence e, SGAutoDJQuietContext c) {
    return e.known && e.epoch && e.generation && isfinite(e.quietSeconds) && e.quietSeconds >= 1.2 &&
        isfinite(e.heardSeconds) && e.heardSeconds >= 3 && isfinite(e.lastAgeSeconds) &&
        e.lastAgeSeconds >= 0 && e.lastAgeSeconds <= .3 && e.epoch == c.epoch && e.generation == c.generation &&
        c.enabled && c.localPlaying && c.normalSpeed && !c.repeating && !c.sing && !c.lossless &&
        c.nextKnown && !c.loading && c.progressAdvancing && c.sameOccurrence && !c.alreadyTrimmed &&
        c.verifiedRemainingTailQuiet &&
        isfinite(c.positionSeconds) && c.positionSeconds >= 0 && isfinite(c.durationSeconds) &&
        c.durationSeconds > c.positionSeconds && c.durationSeconds - c.positionSeconds <= 4;
}
