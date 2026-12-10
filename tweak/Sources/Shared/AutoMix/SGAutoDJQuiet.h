// Portable, read-only PCM evidence. No Foundation, target calls, allocation, locking or I/O.
#ifndef SG_AUTO_DJ_QUIET_H
#define SG_AUTO_DJ_QUIET_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum { SGAutoDJQuietMaxChannels = 8, SGAutoDJQuietMaxBuffers = 8, SGAutoDJQuietMaxFrames = 8192 };
// Correspond to CoreAudio LPCM flags. Float32 native-endian packed samples only.
enum { SGAutoDJQuietFloat = 1, SGAutoDJQuietBigEndian = 2, SGAutoDJQuietSignedInteger = 4,
       SGAutoDJQuietPacked = 8, SGAutoDJQuietAlignedHigh = 16, SGAutoDJQuietNonInterleaved = 32 };
typedef struct { const void *data; size_t byteCount; uint32_t channels; } SGAutoDJQuietBuffer;
typedef struct {
    uint64_t epoch, generation;
    double sourceFrame, sampleRate, hostSeconds;
    uint32_t frames, audibleFrames, trailingQuietFrames;
    bool valid;
} SGAutoDJQuietObservation;

// Called on the render thread with pre-gain/effects source PCM. Measures max(abs(channel)) per
// frame: a frame is quiet iff ALL channels are strictly below1e-4 (-80dBFS). Opposite-phase audio
// never cancels. A native error/silence flag, unsupported layout, missing/short buffer, nonfinite
// sample or oversized block invalidates the whole observation. It never changes data.
SGAutoDJQuietObservation SGAutoDJQuietAnalyze(uint64_t epoch, uint64_t generation,
    double sourceFrame, double sampleRate, double hostSeconds, uint32_t frames,
    uint32_t formatFlags, uint32_t channels, uint32_t bytesPerFrame,
    const SGAutoDJQuietBuffer *buffers, uint32_t bufferCount, bool nativeError, bool nativeSilence);

typedef struct {
    uint64_t epoch, generation;
    uint64_t quietFrames, heardFrames;
    double expectedSourceFrame, sampleRate, lastHostSeconds, quietSeconds, heardSeconds;
    bool known;
} SGAutoDJQuietMeter;
typedef struct {
    uint64_t epoch, generation;
    double quietSeconds, heardSeconds, lastAgeSeconds;
    bool known;
} SGAutoDJQuietEvidence;
// Meter operations are serialized on the control thread; observations may be delivered through a
// lock-free queue. Discontinuous frame/rate/epoch/generation or host gap>.3s clears prior evidence.
void SGAutoDJQuietReset(SGAutoDJQuietMeter *meter);
void SGAutoDJQuietConsume(SGAutoDJQuietMeter *meter, const SGAutoDJQuietObservation *observation);
SGAutoDJQuietEvidence SGAutoDJQuietRead(const SGAutoDJQuietMeter *meter,
    uint64_t epoch, uint64_t generation, double nowSeconds);

typedef struct {
    bool enabled, localPlaying, normalSpeed, repeating, sing, lossless, nextKnown, loading;
    bool progressAdvancing, sameOccurrence, alreadyTrimmed, verifiedRemainingTailQuiet;
    double positionSeconds, durationSeconds;
    uint64_t epoch, generation;
} SGAutoDJQuietContext;
// A pure predicate, never a skip: >=1.2s quiet AFTER >=3s audible evidence, age<=.3s, matching
// epoch/generation, all playback guards, and0<remaining<=4s. Past quiet alone cannot authorize a
// trim: verifiedRemainingTailQuiet requires trustworthy future peak evidence covering ALL of
// [positionSeconds,durationSeconds] for the same playable, proving that entire remainder quiet.
// Unknown units, aggregation or incomplete coverage cannot establish that proof. Caller owns the
// once-per-occurrence alreadyTrimmed latch and must recheck fresh state before its native action.
bool SGAutoDJQuietTerminalEligible(SGAutoDJQuietEvidence evidence, SGAutoDJQuietContext context);
#endif
