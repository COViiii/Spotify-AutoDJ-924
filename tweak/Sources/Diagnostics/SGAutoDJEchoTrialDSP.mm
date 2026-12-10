#if SG_DRIVER
#include "Core/SGAutoDJWetEchoRecognizer.hpp"
#include "Shared/AutoMix/SGAutoDJEchoTrialDSP.h"
#include <atomic>
#include <cstdint>

using sg_autodj_wet_echo::LiveRecognizer;

namespace {
LiveRecognizer gTrialDSP;
// Bit 31 is the exclusive lease. Render takes it with one CAS and skips when
// another render or an off-render arm/reset is in flight.
std::atomic<uint32_t> gLease{0};
std::atomic<int> gState{0};
std::atomic<float> gBestScore{0.0f};
std::atomic<uint64_t> gMatchFrame{0}, gWetFrames{0};
static constexpr uint32_t kWriter = 0x80000000u;
void publish() {
    gState.store(static_cast<int>(gTrialDSP.state()), std::memory_order_relaxed);
    gBestScore.store(gTrialDSP.bestScore(), std::memory_order_relaxed);
    gMatchFrame.store(gTrialDSP.matchFrame(), std::memory_order_relaxed);
    gWetFrames.store(gTrialDSP.wetFrames(), std::memory_order_release);
}
}

extern "C" bool SGTrialDSPReset(void) {
    uint32_t expected = 0;
    if (!gLease.compare_exchange_strong(expected, kWriter, std::memory_order_acquire,
                                         std::memory_order_relaxed)) return false;
    gTrialDSP.reset();
    publish();
    gLease.store(0, std::memory_order_release);
    return true;
}

extern "C" bool SGTrialDSPArm(const float *bins64, double rate, uint64_t firstFrame,
                                uint64_t lastSearchFrame, double bpm, float threshold, bool wet) {
    uint32_t expected = 0;
    if (!gLease.compare_exchange_strong(expected, kWriter, std::memory_order_acquire,
                                         std::memory_order_relaxed)) return false;
    bool result = gTrialDSP.arm(bins64, rate, firstFrame, lastSearchFrame, bpm, threshold, wet);
    publish();
    gLease.store(0, std::memory_order_release);
    return result;
}

extern "C" bool SGTrialDSPTryArmAndProcess(const float *bins64, double rate,
    uint64_t firstFrame, uint64_t lastSearchFrame, double bpm, float threshold, bool wet,
    uint64_t frame, uint32_t frames, float *left, float *right) {
    uint32_t expected = 0;
    if (!gLease.compare_exchange_strong(expected, kWriter, std::memory_order_acquire,
                                        std::memory_order_relaxed)) return false;
    bool armed = gTrialDSP.arm(bins64, rate, firstFrame, lastSearchFrame, bpm, threshold, wet);
    if (armed) gTrialDSP.process(frame, frames, left, right);
    publish();
    gLease.store(0, std::memory_order_release);
    return armed;
}

extern "C" bool SGTrialDSPProcess(uint64_t frame, uint32_t frames, float *left, float *right) {
    uint32_t expected = 0;
    if (!gLease.compare_exchange_strong(expected, kWriter, std::memory_order_acquire,
                                        std::memory_order_relaxed)) return false;
    gTrialDSP.process(frame, frames, left, right);
    publish();
    gLease.store(0, std::memory_order_release);
    return true;
}

extern "C" int SGTrialDSPState(void) { return gState.load(std::memory_order_acquire); }
extern "C" float SGTrialDSPBestScore(void) { return gBestScore.load(std::memory_order_acquire); }
extern "C" uint64_t SGTrialDSPMatchFrame(void) { return gMatchFrame.load(std::memory_order_acquire); }
extern "C" uint64_t SGTrialDSPWetFrames(void) { return gWetFrames.load(std::memory_order_acquire); }
#endif
