#pragma once
#include <stdint.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
bool SGTrialDSPReset(void);
bool SGTrialDSPArm(const float *bins64, double rate, uint64_t firstFrame, uint64_t lastSearchFrame, double bpm, float threshold, bool wet);
// Render-safe one-shot arm + first process. Returns false without waiting when
// a writer/render lease is already held; all work is bounded and allocation-free.
bool SGTrialDSPTryArmAndProcess(const float *bins64, double rate, uint64_t firstFrame,
    uint64_t lastSearchFrame, double bpm, float threshold, bool wet,
    uint64_t frame, uint32_t frames, float *left, float *right);
bool SGTrialDSPProcess(uint64_t frame, uint32_t frames, float *left, float *right);
int SGTrialDSPState(void);
float SGTrialDSPBestScore(void);
uint64_t SGTrialDSPMatchFrame(void);
uint64_t SGTrialDSPWetFrames(void);
#ifdef __cplusplus
}
#endif
