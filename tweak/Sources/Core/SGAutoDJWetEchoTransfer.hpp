#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>

// A bounded, wet-only copy of a short pre-overlap excerpt. This primitive has
// no default recipe and is inert until an exact occurrence and rendered-frame
// trigger are supplied by a caller. It does not own or change Spotify's queue.
//
// Call arm() off render while no process() call is admitted. process() is
// render-safe: fixed storage, no allocation, locks, Objective-C, or logging.
// The caller must keep the exact occurrence/timeline proof current on every
// process() call. An output-local frame is never treated as track position.
namespace sg_autodj_wet_echo {

static constexpr double kMinRate = 8000.0;
static constexpr double kMaxRate = 384000.0;
static constexpr double kMaxCaptureSeconds = 0.120;
static constexpr double kMaxTailSeconds = 2.5;
static constexpr uint32_t kMaxFramesPerCall = 8192;
static constexpr uint32_t kMaxCaptureFrames = 46080; // 120 ms at the maximum accepted rate.
static constexpr uint32_t kRepeatCount = 5;
static constexpr float kWetCeiling = 0.89125094f; // -1 dBFS.

struct Occurrence {
    uint64_t sessionToken;
    uint64_t pairToken; // Unique to the exact outgoing/incoming playback occurrences.
};

struct RenderProof {
    Occurrence current;
    uint64_t outputToken;
    uint64_t epoch;
    bool occurrenceVerified;
    bool timelineVerified;
    bool audioActive;
    bool formatSupported; // Stereo, planar Float32 at the configured rate.
    bool authorizedEpochRollover; // Exact one-shot A->B marker/capture witness.
};

struct Config {
    Occurrence occurrence;
    uint64_t outputToken;
    uint64_t captureEpoch;
    uint64_t captureStartFrame;
    uint64_t captureEndFrame;
    uint64_t triggerEpoch;
    uint64_t firstWetFrame; // Output-local frame in triggerEpoch, from a verified audio marker.
    double sampleRate;
    uint32_t captureFrames; // Caller selects a value <= 120 ms.
    uint32_t delayFrames;
    float highPassHz; // Offline audition reference: approximately 700 Hz.
    float repeatGain[kRepeatCount]; // Offline audition reference: .50, .32, .20, .125, .08.
    bool occurrenceVerified;
    bool timelineVerified;
    bool oneShotEpochRolloverVerified;
};

enum class State : uint8_t { inert, capturing, tail, complete, cancelled };

class Transfer final {
public:
    Transfer() = default;
    Transfer(const Transfer&) = delete;
    Transfer& operator=(const Transfer&) = delete;

    // Control thread only; caller guarantees process() is quiescent.
    bool arm(const Config& config, uint64_t firstCaptureFrame) noexcept {
        state_ = State::inert;
        clearMetadata();
        if (!valid(config) || !config.occurrenceVerified || !config.timelineVerified ||
            !config.occurrence.sessionToken || !config.occurrence.pairToken || !config.outputToken ||
            !config.captureEpoch || !config.triggerEpoch ||
            (config.captureEpoch != config.triggerEpoch && !config.oneShotEpochRolloverVerified) ||
            firstCaptureFrame > config.captureStartFrame ||
            (config.captureEpoch == config.triggerEpoch && config.captureEndFrame > config.firstWetFrame)) {
            state_ = State::cancelled;
            return false;
        }
        config_ = config;
        firstFrame_ = firstCaptureFrame;
        expectedFrame_ = firstCaptureFrame;
        writeIndex_ = 0;
        captured_ = 0;
        rolloverAccepted_ = false;
        hpX_[0] = hpX_[1] = hpY_[0] = hpY_[1] = 0.0f;
        edgeFrames_ = std::min<uint32_t>(static_cast<uint32_t>(std::llround(config.sampleRate * 0.005)),
                                         config.captureFrames / 2);
        hpAlpha_ = static_cast<float>(std::exp(-2.0 * M_PI * config.highPassHz / config.sampleRate));
        state_ = State::capturing;
        return true;
    }

    // Add the copied outgoing tail to the current stream. `left` and `right`
    // are planar Float32. This never edits the dry input except to add a wet
    // contribution that fits below -1 dBFS when the dry input has headroom.
    bool process(const RenderProof& proof, uint64_t sourceFrame, double sampleRate,
                 uint32_t frames, float* left, float* right) noexcept {
        if (state_ != State::capturing && state_ != State::tail) return false;
        if (!proofMatches(proof) || !left || !right || !frames || frames > kMaxFramesPerCall ||
            !std::isfinite(sampleRate) || sampleRate != config_.sampleRate ||
            !std::isfinite(static_cast<double>(sourceFrame)) ||
            sourceFrame > UINT64_MAX - frames) {
            cancel();
            return false;
        }

        uint64_t endFrame = sourceFrame + frames;
        if (state_ == State::capturing) {
            if (proof.epoch == config_.captureEpoch) {
                if (sourceFrame != expectedFrame_ || sourceFrame < firstFrame_) {
                    cancel();
                    return false;
                }
                uint64_t captureFrom = std::max(sourceFrame, config_.captureStartFrame);
                uint64_t captureTo = std::min(endFrame, config_.captureEndFrame);
                if (captureTo > captureFrom) {
                    uint32_t offset = static_cast<uint32_t>(captureFrom - sourceFrame);
                    capture(left + offset, right + offset, static_cast<uint32_t>(captureTo - captureFrom));
                }
                if (config_.captureEpoch != config_.triggerEpoch) {
                    expectedFrame_ = endFrame;
                    return true;
                }
                if (sourceFrame > config_.firstWetFrame) {
                    cancel();
                    return false;
                }
                if (endFrame <= config_.firstWetFrame) {
                    expectedFrame_ = endFrame;
                    return true;
                }
                uint32_t triggerOffset = static_cast<uint32_t>(config_.firstWetFrame - sourceFrame);
                if (!beginTail()) {
                    cancel();
                    return false;
                }
                mixTail(proof, config_.firstWetFrame, frames - triggerOffset,
                        left + triggerOffset, right + triggerOffset);
                expectedFrame_ = endFrame;
                triggerEpochSeen_ = true;
                return true;
            }
            // Crossing into the explicitly authorized target epoch preserves
            // the excerpt, but does not infer a shared frame origin.
            if (proof.epoch != config_.triggerEpoch ||
                (!rolloverAccepted_ && (!proof.authorizedEpochRollover || !config_.oneShotEpochRolloverVerified)) ||
                sourceFrame > config_.firstWetFrame ||
                (triggerEpochSeen_ && sourceFrame != expectedFrame_)) {
                cancel();
                return false;
            }
            if (endFrame <= config_.firstWetFrame) {
                rolloverAccepted_ = true;
                expectedFrame_ = endFrame;
                triggerEpochSeen_ = true;
                return true;
            }
            if (!beginTail(true)) {
                cancel();
                return false;
            }
            uint32_t offset = static_cast<uint32_t>(config_.firstWetFrame - sourceFrame);
            mixTail(proof, config_.firstWetFrame, frames - offset, left + offset, right + offset);
            rolloverAccepted_ = true;
            expectedFrame_ = endFrame;
            triggerEpochSeen_ = true;
            return true;
        }

        if (proof.epoch != config_.triggerEpoch || (triggerEpochSeen_ && sourceFrame != expectedFrame_)) {
            cancel();
            return false;
        }
        mixTail(proof, sourceFrame, frames, left, right);
        expectedFrame_ = endFrame;
        triggerEpochSeen_ = true;
        return true;
    }

    // Render-thread safe logical cancellation. Stale samples remain unreachable
    // in fixed storage and are overwritten on the next arm/capture.
    void cancel() noexcept {
        state_ = State::cancelled;
        clearMetadata();
    }

    State state() const noexcept { return state_; }
    uint32_t capturedFrames() const noexcept { return captured_; }
    uint64_t tailEndFrame() const noexcept { return tailEndFrame_; }

private:
    static bool valid(const Config& c) noexcept {
        if (!std::isfinite(c.sampleRate) || c.sampleRate < kMinRate || c.sampleRate > kMaxRate ||
            !std::isfinite(c.highPassHz) || c.highPassHz <= 0 || c.highPassHz >= c.sampleRate * 0.5 ||
            !c.captureFrames || c.captureFrames > kMaxCaptureFrames ||
            c.captureFrames > c.sampleRate * kMaxCaptureSeconds ||
            c.captureEndFrame <= c.captureStartFrame ||
            c.captureEndFrame - c.captureStartFrame != c.captureFrames ||
            !c.delayFrames || c.delayFrames < c.captureFrames) return false;
        uint64_t tail = static_cast<uint64_t>(c.delayFrames) * (kRepeatCount - 1) + c.captureFrames;
        if (tail > c.sampleRate * kMaxTailSeconds || c.firstWetFrame > UINT64_MAX - tail) return false;
        float previous = 1.0f;
        for (uint32_t i = 0; i < kRepeatCount; ++i) {
            if (!std::isfinite(c.repeatGain[i]) || c.repeatGain[i] < 0.0f || c.repeatGain[i] > 0.5f ||
                (i && c.repeatGain[i] > previous)) return false;
            previous = c.repeatGain[i];
        }
        return true;
    }

    bool proofMatches(const RenderProof& p) const noexcept {
        return p.occurrenceVerified && p.timelineVerified && p.audioActive && p.formatSupported &&
            p.current.sessionToken == config_.occurrence.sessionToken &&
            p.current.pairToken == config_.occurrence.pairToken && p.outputToken == config_.outputToken &&
            ((p.epoch == config_.captureEpoch) ||
             (p.epoch == config_.triggerEpoch && (state_ == State::tail || rolloverAccepted_ ||
              (config_.oneShotEpochRolloverVerified && p.authorizedEpochRollover))));
    }

    void capture(const float* left, const float* right, uint32_t frames) noexcept {
        for (uint32_t i = 0; i < frames; ++i) {
            float in[2] = {left[i], right[i]};
            for (uint32_t c = 0; c < 2; ++c) {
                float out = hpAlpha_ * (hpY_[c] + in[c] - hpX_[c]);
                hpX_[c] = in[c];
                hpY_[c] = out;
                (c ? historyR_ : historyL_)[writeIndex_] = out;
            }
            writeIndex_ = (writeIndex_ + 1) % config_.captureFrames;
            if (captured_ < config_.captureFrames) ++captured_;
        }
    }

    bool beginTail(bool authorizedRollover = false) noexcept {
        if (captured_ != config_.captureFrames ||
            (config_.captureEpoch != config_.triggerEpoch && !authorizedRollover)) return false;
        excerptStart_ = writeIndex_; // Oldest sample in the now-full circular capture.
        tailEndFrame_ = config_.firstWetFrame + static_cast<uint64_t>(config_.delayFrames) * (kRepeatCount - 1) +
            config_.captureFrames;
        state_ = State::tail;
        return true;
    }

    void mixTail(const RenderProof&, uint64_t frame, uint32_t frames, float* left, float* right) noexcept {
        for (uint32_t i = 0; i < frames; ++i) {
            uint64_t at = frame + i;
            if (at >= tailEndFrame_) {
                state_ = State::complete;
                return;
            }
            if (at < config_.firstWetFrame) continue;
            uint64_t relative = at - config_.firstWetFrame;
            float wet[2] = {0, 0};
            for (uint32_t repeat = 0; repeat < kRepeatCount; ++repeat) {
                uint64_t start = static_cast<uint64_t>(config_.delayFrames) * repeat;
                if (relative < start || relative >= start + config_.captureFrames) continue;
                uint32_t sample = static_cast<uint32_t>(relative - start);
                uint32_t index = (excerptStart_ + sample) % config_.captureFrames;
                float envelope = 1.0f;
                if (edgeFrames_ && sample < edgeFrames_) envelope = static_cast<float>(sample + 1) / edgeFrames_;
                else if (edgeFrames_ && sample >= config_.captureFrames - edgeFrames_)
                    envelope = static_cast<float>(config_.captureFrames - sample) / edgeFrames_;
                wet[0] += historyL_[index] * config_.repeatGain[repeat] * envelope;
                wet[1] += historyR_[index] * config_.repeatGain[repeat] * envelope;
            }
            left[i] = addWetWithHeadroom(left[i], wet[0]);
            right[i] = addWetWithHeadroom(right[i], wet[1]);
        }
    }

    static float addWetWithHeadroom(float dry, float wet) noexcept {
        if (!std::isfinite(dry) || !std::isfinite(wet) || std::fabs(dry) >= kWetCeiling) return dry;
        float sum = dry + wet;
        if (sum > kWetCeiling) sum = kWetCeiling;
        if (sum < -kWetCeiling) sum = -kWetCeiling;
        return sum;
    }

    void clearMetadata() noexcept {
        config_ = {};
        firstFrame_ = expectedFrame_ = tailEndFrame_ = 0;
        writeIndex_ = captured_ = excerptStart_ = edgeFrames_ = 0;
        hpAlpha_ = 0;
        hpX_[0] = hpX_[1] = hpY_[0] = hpY_[1] = 0.0f;
        triggerEpochSeen_ = false;
        rolloverAccepted_ = false;
    }

    Config config_{};
    float historyL_[kMaxCaptureFrames]{};
    float historyR_[kMaxCaptureFrames]{};
    uint64_t firstFrame_ = 0, expectedFrame_ = 0, tailEndFrame_ = 0;
    uint32_t writeIndex_ = 0, captured_ = 0, excerptStart_ = 0, edgeFrames_ = 0;
    float hpAlpha_ = 0, hpX_[2]{}, hpY_[2]{};
    bool triggerEpochSeen_ = false;
    bool rolloverAccepted_ = false;
    State state_ = State::inert;
};

} // namespace sg_autodj_wet_echo
