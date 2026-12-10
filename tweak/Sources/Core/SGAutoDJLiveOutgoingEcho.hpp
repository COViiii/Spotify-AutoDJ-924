#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>

// A bounded, live-only outgoing echo gesture. It learns its source from the
// actual A PCM immediately before the natural handoff; no catalog frame map,
// B-source RMS prediction, track-specific fingerprint, queue write, or seek is
// involved. The caller owns the exact occurrence, route, and final-window gate
// and must cancel on promotion or any user/route mutation.
namespace sg_autodj_live_outgoing_echo {

static constexpr uint32_t kMaxRate = 96000;
static constexpr uint32_t kMaxFramesPerCall = 8192;
static constexpr uint32_t kCaptureMaxFrames = 11520; // 120 ms at 96 kHz.
static constexpr uint32_t kMaxDetectorWindowFrames = kMaxRate / 100; // 10 ms at 96 kHz.
static constexpr uint32_t kRepeatMax = 3;
static constexpr double kTailMaxSeconds = 2.5;
static constexpr float kWetCeiling = 0.89125094f;

struct Occurrence { uint64_t session, pair; };
struct Proof {
    Occurrence occurrence;
    uint64_t outputToken;
    uint64_t routeToken;
    uint64_t epoch;
    bool exactPair;
    bool routeStable;
    bool audioActive;
    bool planarFloatStereo;
    bool outgoingOccurrence;
    // Detector pre-roll may update its rolling sample ring and RMS baseline
    // while capture is still ineligible. Only finalWindow permits a trigger.
    bool detectorWarmup;
    bool finalWindow;
};
struct Config {
    Occurrence occurrence;
    uint64_t outputToken;
    uint64_t routeToken;
    uint64_t epoch;
    double sampleRate;
    double bpm;
    bool automaticOptIn;
    bool exactRecommendationPair;
    bool localEchoAuthorized;
    bool routeVerified;
};
enum class State : uint8_t { idle, armed, capturing, captured, tail, complete, cancelled };
enum class CallbackWindow : uint8_t { inactive, dormant, warmup, process, expired };

// The callback must remain dormant before the final presentation window even
// though no freshness deadline exists yet. This policy is shared by the native
// callback and host regression so pre-window audio pulls cannot consume a one-shot.
static inline CallbackWindow callbackWindow(bool active, bool detectorWarmup, bool finalWindow,
                                             uint64_t freshUntil, uint64_t now) noexcept {
    if (!active) return CallbackWindow::inactive;
    if (!detectorWarmup && !finalWindow) return CallbackWindow::dormant;
    if (!freshUntil || now > freshUntil) return CallbackWindow::expired;
    return finalWindow ? CallbackWindow::process : CallbackWindow::warmup;
}

class Processor final {
public:
    Processor() = default;
    Processor(const Processor&) = delete;
    Processor& operator=(const Processor&) = delete;

    // Control-thread only. Caller must quiesce the wet callback before arm/reset.
    bool arm(const Config& c) noexcept {
        reset();
        if (!c.automaticOptIn || !c.exactRecommendationPair || !c.localEchoAuthorized ||
            !c.routeVerified || !c.occurrence.session || !c.occurrence.pair || !c.outputToken ||
            !c.routeToken || !c.epoch || !std::isfinite(c.sampleRate) ||
            c.sampleRate < 32000 || c.sampleRate > kMaxRate || !std::isfinite(c.bpm) ||
            c.bpm < 40 || c.bpm > 240) {
            state_ = State::cancelled;
            return false;
        }
        config_ = c;
        captureFrames_ = static_cast<uint32_t>(std::llround(c.sampleRate * .120));
        blockFrames_ = std::max<uint32_t>(1, static_cast<uint32_t>(std::llround(c.sampleRate * .010)));
        detectorRingSlots_=blockFrames_*2;
        delayFrames_ = static_cast<uint32_t>(std::llround(c.sampleRate * 60.0 / c.bpm));
        repeatCount_ = static_cast<uint32_t>(std::min<double>(kRepeatMax,
            std::floor((c.sampleRate * kTailMaxSeconds - captureFrames_) / delayFrames_)));
        if (!captureFrames_ || captureFrames_ > kCaptureMaxFrames || delayFrames_ < captureFrames_ ||
            !repeatCount_ || (static_cast<uint64_t>(repeatCount_) * delayFrames_ + captureFrames_) >
                c.sampleRate * kTailMaxSeconds) {
            state_ = State::cancelled;
            return false;
        }
        hpA_ = static_cast<float>(std::exp(-2.0 * 3.141592653589793 * 250.0 / c.sampleRate));
        lpA_ = static_cast<float>(1.0 - std::exp(-2.0 * 3.141592653589793 * 7000.0 / c.sampleRate));
        expectedFrameSet_ = false;
        wetFrames_ = 0;
        state_ = State::armed;
        return true;
    }

    // Render-thread only: fixed storage, bounded work, no allocation or locks.
    // Echo is enabled only while A remains the exact current occurrence and
    // the caller's fresh playback position says the native source end is near.
    bool process(const Proof& p, uint64_t frame, uint32_t frames, float* left, float* right) noexcept {
        if (state_ != State::armed && state_ != State::capturing && state_ != State::captured && state_ != State::tail) return false;
        if (!p.finalWindow && state_ != State::armed) { cancel(); return false; }
        if (!p.exactPair || !p.routeStable || !p.audioActive || !p.planarFloatStereo ||
            !p.outgoingOccurrence || p.occurrence.session != config_.occurrence.session ||
            p.occurrence.pair != config_.occurrence.pair || p.outputToken != config_.outputToken ||
            p.routeToken != config_.routeToken || p.epoch != config_.epoch ||
            !left || !right || !frames || frames > kMaxFramesPerCall ||
            frame > UINT64_MAX - frames || (expectedFrameSet_ && frame != expectedFrame_)) {
            cancel();
            return false;
        }
        if (!p.detectorWarmup && !p.finalWindow) {
            if (state_ != State::armed) { cancel(); return false; }
            expectedFrameSet_ = true;
            expectedFrame_ = frame + frames;
            return true;
        }
        if (!expectedFrameSet_) { expectedFrame_ = frame; expectedFrameSet_ = true; }
        if(p.finalWindow&&!eligibleStartFrameSet_){eligibleStartFrame_=frame;eligibleStartFrameSet_=true;}
        for (uint32_t i = 0; i < frames; ++i) {
            const float inL = left[i], inR = right[i];
            if (!std::isfinite(inL) || !std::isfinite(inR) || std::fabs(inL) > 8 || std::fabs(inR) > 8) {
                cancel(); return false;
            }
            const float bandL = bandpass(inL, 0), bandR = bandpass(inR, 1);
            if (state_ == State::armed || state_ == State::capturing) {
                ringL_[ringWrite_] = bandL; ringR_[ringWrite_] = bandR;
                ringWrite_ = (ringWrite_ + 1) % captureFrames_;
                if (ringCount_ < captureFrames_) ++ringCount_;
            }
            const double deltaL = inL - previousL_, deltaR = inR - previousR_;
            const double transientEdge = std::fabs(deltaL) + std::fabs(deltaR);
            const double sampleEnergy=(static_cast<double>(inL)*inL+static_cast<double>(inR)*inR)*.5;
            const double sampleHigh=(deltaL*deltaL+deltaR*deltaR)*.5;
            previousL_ = inL; previousR_ = inR;
            const uint32_t slot=detectorWrite_;
            const uint32_t leavingCurrent=(slot+detectorRingSlots_-blockFrames_)%detectorRingSlots_;
            const double leavingPrevious=detectorEnergyRing_[slot],leavingCurrentEnergy=detectorEnergyRing_[leavingCurrent];
            const double leavingCurrentHigh=detectorHighRing_[leavingCurrent];
            previousWindowEnergy_=std::max(0.0,previousWindowEnergy_-leavingPrevious+leavingCurrentEnergy);
            currentWindowEnergy_=std::max(0.0,currentWindowEnergy_-leavingCurrentEnergy+sampleEnergy);
            currentWindowHigh_=std::max(0.0,currentWindowHigh_-leavingCurrentHigh+sampleHigh);
            detectorEnergyRing_[slot]=sampleEnergy;detectorHighRing_[slot]=sampleHigh;
            detectorWrite_=(slot+1)%detectorRingSlots_;++detectorSamplesSeen_;

            const uint64_t sampleFrame=frame+i;
            while(detectorDequeCount_&&sampleFrame>=detectorEdgeFrames_[detectorDequeHead_]&&
                  sampleFrame-detectorEdgeFrames_[detectorDequeHead_]>=blockFrames_){
                detectorDequeHead_=(detectorDequeHead_+1)%kMaxDetectorWindowFrames;--detectorDequeCount_;
            }
            while(detectorDequeCount_){
                const uint32_t last=(detectorDequeHead_+detectorDequeCount_-1)%kMaxDetectorWindowFrames;
                if(detectorEdgeValues_[last]>transientEdge)break;
                --detectorDequeCount_;
            }
            const uint32_t push=(detectorDequeHead_+detectorDequeCount_)%kMaxDetectorWindowFrames;
            detectorEdgeFrames_[push]=sampleFrame;detectorEdgeValues_[push]=transientEdge;++detectorDequeCount_;

            const uint64_t attackFrame=detectorDequeCount_?detectorEdgeFrames_[detectorDequeHead_]:sampleFrame;
            if(p.finalWindow&&state_==State::armed&&detectorSamplesSeen_>=2ull*blockFrames_&&
               eligibleStartFrameSet_&&attackFrame>=eligibleStartFrame_&&ringCount_==captureFrames_&&
               currentWindowEnergy_>=.0001*blockFrames_&&previousWindowEnergy_>1e-8*blockFrames_&&
               currentWindowEnergy_>=previousWindowEnergy_*5.76&&currentWindowHigh_>=currentWindowEnergy_*.08){
                const uint32_t edge=std::max<uint32_t>(1,static_cast<uint32_t>(std::llround(config_.sampleRate*.005)));
                if(attackFrame<edge||attackFrame-edge>UINT64_MAX-delayFrames_*repeatCount_-captureFrames_){cancel();return false;}
                captureStartFrame_=attackFrame-edge;
                firstWetFrame_=captureStartFrame_+delayFrames_;
                tailEndFrame_=firstWetFrame_+static_cast<uint64_t>(delayFrames_)*(repeatCount_-1)+captureFrames_;
                state_=State::capturing;
            }
            if (state_ == State::capturing && frame + i + 1 >= captureStartFrame_ + captureFrames_) {
                saveRing();
                state_ = State::captured;
            }
            if (state_ == State::captured && frame + i + 1 >= firstWetFrame_) state_ = State::tail;
            if (state_ == State::tail) mix(frame + i, left + i, right + i);
        }
        expectedFrame_ = frame + frames;
        if (state_ == State::tail && expectedFrame_ >= tailEndFrame_) state_ = State::complete;
        return true;
    }

    void cancel() noexcept { state_ = State::cancelled; expectedFrameSet_ = false; }
    void reset() noexcept {
        state_ = State::idle; config_ = {}; captureFrames_ = delayFrames_ = repeatCount_ = 0;
        ringWrite_=ringCount_=0;detectorWrite_=detectorSamplesSeen_=detectorDequeHead_=detectorDequeCount_=0;
        currentWindowEnergy_=previousWindowEnergy_=currentWindowHigh_=0;
        eligibleStartFrame_=0;eligibleStartFrameSet_=false;
        expectedFrameSet_ = false; expectedFrame_ = captureStartFrame_ = firstWetFrame_ = tailEndFrame_ = 0;
        wetFrames_ = 0;
        hpX_[0] = hpX_[1] = hpY_[0] = hpY_[1] = lpY_[0] = lpY_[1] = previousL_ = previousR_ = 0;
        excerptStart_ = 0;
        std::memset(detectorEnergyRing_,0,sizeof(detectorEnergyRing_));
        std::memset(detectorHighRing_,0,sizeof(detectorHighRing_));
        std::memset(detectorEdgeFrames_,0,sizeof(detectorEdgeFrames_));
        std::memset(detectorEdgeValues_,0,sizeof(detectorEdgeValues_));
    }
    State state() const noexcept { return state_; }
    uint64_t firstWetFrame() const noexcept { return firstWetFrame_; }
    uint64_t captureStartFrame() const noexcept { return captureStartFrame_; }
    uint64_t tailEndFrame() const noexcept { return tailEndFrame_; }
    uint32_t repeatCount() const noexcept { return repeatCount_; }
    uint64_t wetFrames() const noexcept { return wetFrames_; }

private:
    float bandpass(float x, unsigned ch) noexcept {
        const float hp = hpA_ * (hpY_[ch] + x - hpX_[ch]);
        hpX_[ch] = x; hpY_[ch] = hp;
        lpY_[ch] += lpA_ * (hp - lpY_[ch]);
        return lpY_[ch];
    }
    void saveRing() noexcept {
        // The ring contains exactly the source window ending at this frame.
        // Freeze it in place rather than copying 120 ms in the render callback.
        excerptStart_ = ringWrite_;
    }
    void mix(uint64_t frame, float* left, float* right) noexcept {
        if (frame < firstWetFrame_ || frame >= tailEndFrame_) return;
        const uint64_t relative = frame - firstWetFrame_;
        const uint32_t repeat = static_cast<uint32_t>(relative / delayFrames_);
        if (repeat >= repeatCount_) return;
        const uint32_t offset = static_cast<uint32_t>(relative % delayFrames_);
        if (offset >= captureFrames_) return;
        static constexpr float gains[kRepeatMax] = {.38f, .23f, .14f};
        const uint32_t edge = std::max<uint32_t>(1, static_cast<uint32_t>(std::llround(config_.sampleRate * .005)));
        const float envelope = std::min(1.0f, std::min(static_cast<float>(offset + 1) / edge,
            static_cast<float>(captureFrames_ - offset) / edge));
        const float gain = gains[repeat] * envelope;
        const uint32_t capturedAt = (excerptStart_ + offset) % captureFrames_;
        const bool changedL=addWithHeadroom(left, ringL_[capturedAt] * gain);
        const bool changedR=addWithHeadroom(right, ringR_[capturedAt] * gain);
        if(changedL||changedR)++wetFrames_;
    }
    static bool addWithHeadroom(float* dry, float wet) noexcept {
        const float original = dry[0];
        if (!std::isfinite(original) || std::fabs(original) >= kWetCeiling || !std::isfinite(wet)) return false;
        if(wet==0)return false;
        float mixed = original + wet;
        if (mixed > kWetCeiling) mixed = kWetCeiling;
        else if (mixed < -kWetCeiling) mixed = -kWetCeiling;
        if(mixed==original)return false;
        dry[0] = mixed;
        return true;
    }

    Config config_{}; State state_ = State::idle;
    uint32_t captureFrames_ = 0, blockFrames_ = 0, delayFrames_ = 0, repeatCount_ = 0;
    uint32_t ringWrite_=0,ringCount_=0,excerptStart_=0;
    uint32_t detectorRingSlots_=0,detectorWrite_=0,detectorSamplesSeen_=0,detectorDequeHead_=0,detectorDequeCount_=0;
    double currentWindowEnergy_=0,previousWindowEnergy_=0,currentWindowHigh_=0;
    uint64_t eligibleStartFrame_=0;bool eligibleStartFrameSet_=false;
    double detectorEnergyRing_[2*kMaxDetectorWindowFrames]{};
    double detectorHighRing_[2*kMaxDetectorWindowFrames]{};
    uint64_t detectorEdgeFrames_[kMaxDetectorWindowFrames]{};
    double detectorEdgeValues_[kMaxDetectorWindowFrames]{};
    bool expectedFrameSet_ = false; uint64_t expectedFrame_ = 0, captureStartFrame_ = 0, firstWetFrame_ = 0, tailEndFrame_ = 0;
    uint64_t wetFrames_ = 0;
    float hpA_ = 0, lpA_ = 0, hpX_[2]{}, hpY_[2]{}, lpY_[2]{}, previousL_ = 0, previousR_ = 0;
    float ringL_[kCaptureMaxFrames]{}, ringR_[kCaptureMaxFrames]{};
};

} // namespace sg_autodj_live_outgoing_echo
