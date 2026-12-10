#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>

// Driver-invoked live transient recognizer and bounded wet-only echo transfer.
// The caller supplies a normalized, track-specific 64-bin reference and owns
// occurrence, output, route, and epoch authorization. This class sees only
// verified planar Float32 spans and their output-local frame counter.
namespace sg_autodj_wet_echo {

static constexpr uint32_t kRecognizerBins = 64;
static constexpr uint32_t kRecognizerMaxFrames = 46080; // 120 ms at 384 kHz.
static constexpr uint32_t kRecognizerPrefixFrames = kRecognizerMaxFrames + 1;
static constexpr uint32_t kRecognizerMaxCall = 8192;
static constexpr double kRecognizerMinRate = 8000.0;
static constexpr double kRecognizerMaxRate = 384000.0;
static constexpr float kRecognizerWetCeiling = 0.89125094f;
static constexpr uint32_t kRecognizerMaxRepeats = 5;
static constexpr double kRecognizerMaxTailSeconds = 2.5;

inline uint32_t repeatCountForBPM(double bpm, double rate, uint32_t captureFrames) noexcept {
    if(!std::isfinite(bpm)||bpm<40.0||bpm>240.0||!std::isfinite(rate)||
       rate<kRecognizerMinRate||rate>kRecognizerMaxRate||!captureFrames)return 0;
    const uint64_t delay=static_cast<uint64_t>(std::llround(rate*60.0/bpm));
    const uint64_t budget=static_cast<uint64_t>(std::floor(rate*kRecognizerMaxTailSeconds));
    if(!delay||captureFrames>=budget)return 0;
    const uint64_t count=(budget-captureFrames)/delay;
    return static_cast<uint32_t>(std::min<uint64_t>(kRecognizerMaxRepeats,count));
}

enum class RecognizerState : int { idle = 0, searching = 1, tail = 2, complete = 3, cancelled = 4 };

class LiveRecognizer final {
public:
    LiveRecognizer() = default;
    LiveRecognizer(const LiveRecognizer&) = delete;
    LiveRecognizer& operator=(const LiveRecognizer&) = delete;

    // Called only after off-render exact-pair admission and while process() is
    // quiescent. Search frames refer to the START of the 120 ms feature.
    bool arm(const float* referenceBins, double rate, uint64_t firstSearchFrame,
             uint64_t lastSearchFrame, double bpm, float threshold, bool wet) noexcept {
        reset();
        if (!referenceBins || !std::isfinite(rate) || rate < kRecognizerMinRate ||
            rate > kRecognizerMaxRate || !std::isfinite(bpm) || bpm < 40.0 || bpm > 240.0 ||
            !std::isfinite(threshold) || threshold <= 0.0f || threshold >= 1.0f ||
            lastSearchFrame < firstSearchFrame) {
            state_ = RecognizerState::cancelled;
            return false;
        }
        double norm = 0.0;
        for (uint32_t i = 0; i < kRecognizerBins; ++i) {
            if (!std::isfinite(referenceBins[i])) {
                state_ = RecognizerState::cancelled;
                return false;
            }
            norm += static_cast<double>(referenceBins[i]) * referenceBins[i];
        }
        if (norm < 1e-8) {
            state_ = RecognizerState::cancelled;
            return false;
        }
        norm = std::sqrt(norm);
        for (uint32_t i = 0; i < kRecognizerBins; ++i) reference_[i] = referenceBins[i] / static_cast<float>(norm);

        rate_ = rate;
        captureFrames_ = static_cast<uint32_t>(std::llround(rate * 0.120));
        delayFrames_ = static_cast<uint32_t>(std::llround(rate * 60.0 / bpm));
        firstSearchFrame_ = firstSearchFrame;
        lastSearchFrame_ = lastSearchFrame;
        threshold_ = threshold;
        wetEnabled_ = wet;
        // Candidate phase error is bounded by one quarter millisecond. The
        // rolling prefix-energy ring below keeps this dense scan inexpensive.
        strideFrames_ = std::max<uint32_t>(1, static_cast<uint32_t>(std::llround(rate * 0.00025)));
        tailEndFrame_ = 0;
        matchFrame_ = 0;
        wetFrames_ = 0;
        bestScore_ = 0.0f;
        ringWrite_ = ringCount_ = 0;
        nextCandidateFrame_ = firstSearchFrame;
        haveExpectedFrame_ = false;
        repeatCount_ = repeatCountForBPM(bpm, rate, captureFrames_);
        const uint64_t fullTailFrames = static_cast<uint64_t>(delayFrames_) * repeatCount_ + captureFrames_;
        if (!captureFrames_ || captureFrames_ > kRecognizerMaxFrames || delayFrames_ < captureFrames_ ||
            !repeatCount_ || fullTailFrames > rate * kRecognizerMaxTailSeconds ||
            lastSearchFrame_ > UINT64_MAX - fullTailFrames) {
            state_ = RecognizerState::cancelled;
            return false;
        }
        initHighPass(rate);
        state_ = RecognizerState::searching;
        return true;
    }

    // No allocation, locking, logging, or file work. `left`/`right` contain
    // actual current Spotify mixer PCM; only this captured live excerpt can
    // become the wet repeats. A frame gap cancels the one-shot trial.
    bool process(uint64_t frame, uint32_t frames, float* left, float* right) noexcept {
        if (state_ != RecognizerState::searching && state_ != RecognizerState::tail) return false;
        if (!left || !right || !frames || frames > kRecognizerMaxCall || frame > UINT64_MAX - frames ||
            (haveExpectedFrame_ && frame != expectedFrame_)) {
            cancel();
            return false;
        }
        if (!haveExpectedFrame_) {
            haveExpectedFrame_ = true;
            expectedFrame_ = frame;
        }

        if (state_ == RecognizerState::searching) {
            for (uint32_t i = 0; i < frames; ++i) {
                if (samplesSeen_ == UINT64_MAX) {
                    cancel();
                    break;
                }
                const float filteredL = filter(left[i], 0);
                const float filteredR = filter(right[i], 1);
                ringL_[ringWrite_] = filteredL;
                ringR_[ringWrite_] = filteredR;
                ringWrite_ = (ringWrite_ + 1) % captureFrames_;
                if (ringCount_ < captureFrames_) ++ringCount_;
                cumulativeEnergy_ += static_cast<double>(filteredL) * filteredL +
                    static_cast<double>(filteredR) * filteredR;
                ++samplesSeen_;
                prefix_[samplesSeen_ % kRecognizerPrefixFrames] = cumulativeEnergy_;
                if (ringCount_ != captureFrames_) continue;

                const uint64_t windowStart = frame + i + 1 - captureFrames_;
                if (windowStart > lastSearchFrame_) {
                    cancel();
                    break;
                }
                if (windowStart < firstSearchFrame_ || windowStart < nextCandidateFrame_) continue;
                float score = scoreCurrentWindow(samplesSeen_ - captureFrames_);
                if (score > bestScore_) bestScore_ = score;
                nextCandidateFrame_ = windowStart + strideFrames_;
                if (score >= threshold_) {
                    matchFrame_ = windowStart;
                    firstWetFrame_ = matchFrame_ + delayFrames_;
                    tailEndFrame_ = firstWetFrame_ + static_cast<uint64_t>(delayFrames_) * (repeatCount_ - 1) + captureFrames_;
                    copyRingToExcerpt();
                    state_ = RecognizerState::tail;
                    break;
                }
            }
        }

        if (state_ == RecognizerState::tail && wetEnabled_) mix(frame, frames, left, right);
        expectedFrame_ = frame + frames;
        if (state_ == RecognizerState::tail && expectedFrame_ >= tailEndFrame_) state_ = RecognizerState::complete;
        return true;
    }

    void cancel() noexcept {
        state_ = RecognizerState::cancelled;
        haveExpectedFrame_ = false;
        wetEnabled_ = false;
        ringCount_ = ringWrite_ = 0;
        samplesSeen_ = 0;
        cumulativeEnergy_ = 0.0;
        prefix_[0] = 0.0;
    }

    void reset() noexcept {
        state_ = RecognizerState::idle;
        rate_ = 0;
        captureFrames_ = delayFrames_ = strideFrames_ = repeatCount_ = 0;
        ringCount_ = ringWrite_ = 0;
        samplesSeen_ = 0;
        cumulativeEnergy_ = 0.0;
        prefix_[0] = 0.0;
        firstSearchFrame_ = lastSearchFrame_ = nextCandidateFrame_ = 0;
        matchFrame_ = firstWetFrame_ = tailEndFrame_ = expectedFrame_ = 0;
        wetFrames_ = 0;
        threshold_ = bestScore_ = 0;
        wetEnabled_ = haveExpectedFrame_ = false;
        for (unsigned ch = 0; ch < 2; ++ch)
            for (unsigned section = 0; section < 2; ++section) hpState_[ch][section] = {};
    }

    RecognizerState state() const noexcept { return state_; }
    float bestScore() const noexcept { return bestScore_; }
    uint64_t matchFrame() const noexcept { return matchFrame_; }
    uint64_t wetFrames() const noexcept { return wetFrames_; }
    uint32_t repeatCount() const noexcept { return repeatCount_; }

private:
    struct Biquad { float b0, b1, b2, a1, a2; };
    struct DelayState { float x1 = 0, x2 = 0, y1 = 0, y2 = 0; };

    void initHighPass(double rate) noexcept {
        const double omega = 2.0 * 3.14159265358979323846 * 700.0 / rate;
        const double c = std::cos(omega), s = std::sin(omega);
        const double qs[2] = {0.541196100146197, 1.306562964876377};
        for (unsigned i = 0; i < 2; ++i) {
            const double alpha = s / (2.0 * qs[i]);
            const double a0 = 1.0 + alpha;
            hp_[i] = {static_cast<float>(((1.0 + c) * 0.5) / a0),
                      static_cast<float>(-(1.0 + c) / a0),
                      static_cast<float>(((1.0 + c) * 0.5) / a0),
                      static_cast<float>(-2.0 * c / a0),
                      static_cast<float>((1.0 - alpha) / a0)};
        }
    }

    float filter(float x, unsigned channel) noexcept {
        for (unsigned i = 0; i < 2; ++i) {
            DelayState& d = hpState_[channel][i];
            const Biquad& b = hp_[i];
            float y = b.b0 * x + b.b1 * d.x1 + b.b2 * d.x2 - b.a1 * d.y1 - b.a2 * d.y2;
            d.x2 = d.x1; d.x1 = x; d.y2 = d.y1; d.y1 = y;
            x = y;
        }
        return x;
    }

    float scoreCurrentWindow(uint64_t windowStart) const noexcept {
        float bins[kRecognizerBins];
        double mean = 0.0;
        for (uint32_t b = 0; b < kRecognizerBins; ++b) {
            const uint32_t from = static_cast<uint32_t>((static_cast<uint64_t>(b) * captureFrames_) / kRecognizerBins);
            const uint32_t to = static_cast<uint32_t>((static_cast<uint64_t>(b + 1) * captureFrames_) / kRecognizerBins);
            const uint64_t fromBoundary = windowStart + from;
            const uint64_t toBoundary = windowStart + to;
            const double energy = prefix_[toBoundary % kRecognizerPrefixFrames] -
                prefix_[fromBoundary % kRecognizerPrefixFrames];
            const double rms = std::sqrt(energy / (2.0 * (to - from)) + 1e-20);
            bins[b] = static_cast<float>(std::log(rms));
            mean += bins[b];
        }
        mean /= kRecognizerBins;
        double norm = 0.0;
        for (uint32_t b = 0; b < kRecognizerBins; ++b) {
            bins[b] = static_cast<float>(bins[b] - mean);
            norm += static_cast<double>(bins[b]) * bins[b];
        }
        if (norm < 1e-12) return 0.0f;
        const float inv = static_cast<float>(1.0 / std::sqrt(norm));
        double score = 0.0;
        for (uint32_t b = 0; b < kRecognizerBins; ++b) score += bins[b] * inv * reference_[b];
        return static_cast<float>(score);
    }

    void copyRingToExcerpt() noexcept {
        const uint32_t edge = std::min<uint32_t>(static_cast<uint32_t>(std::llround(rate_ * 0.005)), captureFrames_ / 2);
        for (uint32_t i = 0; i < captureFrames_; ++i) {
            const uint32_t at = (ringWrite_ + i) % captureFrames_;
            float fade = 1.0f;
            if (edge && i < edge) fade = static_cast<float>(i + 1) / edge;
            else if (edge && i >= captureFrames_ - edge) fade = static_cast<float>(captureFrames_ - i) / edge;
            excerptL_[i] = ringL_[at] * fade;
            excerptR_[i] = ringR_[at] * fade;
        }
    }

    void mix(uint64_t frame, uint32_t frames, float* left, float* right) noexcept {
        for (uint32_t i = 0; i < frames; ++i) {
            const uint64_t at = frame + i;
            if (at < firstWetFrame_ || at >= tailEndFrame_) continue;
            const uint64_t rel = at - firstWetFrame_;
            float wetL = 0.0f, wetR = 0.0f;
            for (uint32_t repeat = 0; repeat < repeatCount_; ++repeat) {
                const uint64_t start = static_cast<uint64_t>(delayFrames_) * repeat;
                if (rel >= start && rel - start < captureFrames_) {
                    const uint32_t s = static_cast<uint32_t>(rel - start);
                    const float gains[5] = {0.50f, 0.32f, 0.20f, 0.125f, 0.08f};
                    wetL += excerptL_[s] * gains[repeat];
                    wetR += excerptR_[s] * gains[repeat];
                }
            }
            left[i] = addWet(left[i], wetL);
            right[i] = addWet(right[i], wetR);
            if (wetL != 0.0f || wetR != 0.0f) ++wetFrames_;
        }
    }

    static float addWet(float dry, float wet) noexcept {
        if (!std::isfinite(dry) || !std::isfinite(wet) || std::fabs(dry) >= kRecognizerWetCeiling) return dry;
        return std::max(-kRecognizerWetCeiling, std::min(kRecognizerWetCeiling, dry + wet));
    }

    float reference_[kRecognizerBins]{};
    float ringL_[kRecognizerMaxFrames]{}, ringR_[kRecognizerMaxFrames]{};
    double prefix_[kRecognizerPrefixFrames]{};
    float excerptL_[kRecognizerMaxFrames]{}, excerptR_[kRecognizerMaxFrames]{};
    Biquad hp_[2]{};
    DelayState hpState_[2][2]{};
    double rate_ = 0.0;
    uint64_t firstSearchFrame_ = 0, lastSearchFrame_ = 0, nextCandidateFrame_ = 0;
    uint64_t matchFrame_ = 0, firstWetFrame_ = 0, tailEndFrame_ = 0, expectedFrame_ = 0;
    uint32_t captureFrames_ = 0, delayFrames_ = 0, strideFrames_ = 0, repeatCount_ = 0, ringCount_ = 0, ringWrite_ = 0;
    uint64_t wetFrames_ = 0;
    uint64_t samplesSeen_ = 0;
    double cumulativeEnergy_ = 0.0;
    float threshold_ = 0.0f, bestScore_ = 0.0f;
    bool wetEnabled_ = false, haveExpectedFrame_ = false;
    RecognizerState state_ = RecognizerState::idle;
};

} // namespace sg_autodj_wet_echo
