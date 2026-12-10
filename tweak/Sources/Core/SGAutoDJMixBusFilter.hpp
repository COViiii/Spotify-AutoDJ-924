#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>

// Driver-only audition primitive for an explicitly whole-mix low-pass gesture.
// It has no per-deck isolation semantics: every sample in the music output mix
// during [startFrame,endFrame) is processed.
namespace sg_autodj_mix_bus_filter {

static constexpr uint32_t kMaxFramesPerCall = 8192;
static constexpr double kMinRate = 32000.0;
static constexpr double kMaxRate = 96000.0;
static constexpr double kMinBPM = 40.0;
static constexpr double kMaxBPM = 240.0;

struct ClockSample {
    uint64_t frame;
    uint64_t hostTicks;
    uint64_t epoch;
    uint64_t route;
    uint64_t occurrence;
    double rate;
    double position;
    double speed;
    bool playing;
};

struct ClockFit {
    bool valid;
    bool stable;
    const char* reason;
    uint64_t frame;
    uint64_t epoch;
    uint64_t route;
    uint64_t occurrence;
    double rate;
    double position;
    double secondsPerFrame;
    double residualSeconds;
};

enum class Style : uint8_t { openSweep, underwaterLowPass };

// Uses two adjacent observations to bind Spotify's presented clock to the
// post-render output frame counter. A new occurrence/route/epoch starts over.
class ClockMapper final {
public:
    ClockFit observe(const ClockSample& s) noexcept {
        if (!s.frame || !s.hostTicks || !s.epoch || !s.route || !s.occurrence ||
            !std::isfinite(s.rate) || s.rate < kMinRate || s.rate > kMaxRate ||
            !std::isfinite(s.position) || s.position < 0 || !std::isfinite(s.speed) ||
            std::fabs(s.speed - 1.0) > 0.001 || !s.playing) {
            previousSet_ = false;
            return {false,false,"invalid-or-not-one-x",s.frame,s.epoch,s.route,s.occurrence,
                    s.rate,s.position,0,0};
        }
        if (!previousSet_ || s.epoch != previous_.epoch || s.route != previous_.route ||
            s.occurrence != previous_.occurrence || s.rate != previous_.rate ||
            s.frame <= previous_.frame || s.hostTicks <= previous_.hostTicks ||
            s.position <= previous_.position) {
            previous_ = s; previousSet_ = true;
            return {true,false,"waiting-for-continuous-presented-clock-and-render-frames",
                    s.frame,s.epoch,s.route,s.occurrence,s.rate,s.position,0,0};
        }
        const uint64_t frameDelta = s.frame - previous_.frame;
        const double frameSeconds = static_cast<double>(frameDelta) / s.rate;
        const double presentedSeconds = s.position - previous_.position;
        const double hostSeconds = static_cast<double>(s.hostTicks - previous_.hostTicks) * hostToSeconds_;
        const double frameResidual = std::fabs(presentedSeconds - frameSeconds);
        const double hostResidual = std::fabs(frameSeconds - hostSeconds);
        const double tolerance = std::max(0.025, frameSeconds * 0.015);
        const bool stable = frameSeconds > 0 && presentedSeconds > 0 && hostSeconds > 0 &&
            frameResidual <= tolerance && hostResidual <= std::max(0.050, frameSeconds * 0.03);
        previous_ = s;
        return {true,stable,stable?"stable-presented-clock-to-mixbus-frame-map":"clock-rate-residual-too-large",
                s.frame,s.epoch,s.route,s.occurrence,s.rate,s.position,
                presentedSeconds / static_cast<double>(frameDelta),frameResidual};
    }

    void setHostTicksToSeconds(double v) noexcept { hostToSeconds_ = v; }
    void reset() noexcept { previousSet_ = false; previous_ = {}; }

private:
    ClockSample previous_{};
    bool previousSet_ = false;
    double hostToSeconds_ = 1e-9; // Caller supplies mach timebase conversion.
};

struct ScheduleRequest {
    ClockFit clock;
    double targetStartPosition;
    double targetEndPosition;
    double bpm;
    double gestureBeats;
    double measuredTempoDriftBeats;
    bool exactOccurrence;
    bool routeStable;
    bool acceptedMixBusAudition;
    bool noNativeFilterApplied;
    bool incomingNotYetExpected;
    Style style = Style::openSweep;
    bool outgoingOnlyIntervalVerified = false;
    uint64_t outgoingOnlyProofOccurrence = 0;
    uint64_t outgoingOnlyBoundaryFrame = 0;
    uint64_t incomingEarliestFrame = 0;
};
struct Schedule {
    bool accepted;
    const char* reason;
    uint64_t startFrame;
    uint64_t endFrame;
    double startPosition;
    double endPosition;
    double gestureSeconds;
};

static inline Schedule schedule(const ScheduleRequest& r) noexcept {
    Schedule out{false,"schedule-proof-missing",0,0,0,0,0};
    if (!r.clock.valid || !r.clock.stable || !r.clock.frame || !r.clock.epoch ||
        !r.clock.route || !r.clock.occurrence || !std::isfinite(r.clock.rate) ||
        !std::isfinite(r.clock.position) || !std::isfinite(r.targetStartPosition) ||
        !std::isfinite(r.targetEndPosition) || !std::isfinite(r.bpm) ||
        !std::isfinite(r.gestureBeats) || !std::isfinite(r.measuredTempoDriftBeats)) return out;
    if (!r.exactOccurrence || !r.routeStable || !r.acceptedMixBusAudition ||
        !r.noNativeFilterApplied || !r.incomingNotYetExpected) {
        out.reason="identity-route-native-filter-or-entry-proof-missing"; return out;
    }
    if (r.bpm < kMinBPM || r.bpm > kMaxBPM ||
        (std::fabs(r.gestureBeats-2.0)>1e-9 && std::fabs(r.gestureBeats-4.0)>1e-9) ||
        std::fabs(r.measuredTempoDriftBeats) > 0.10) {
        out.reason="tempo-or-gesture-outside-bounded-policy"; return out;
    }
    const double duration = r.gestureBeats * 60.0 / r.bpm;
    const double plannedEnd = r.targetEndPosition - r.targetStartPosition;
    if (r.targetStartPosition <= r.clock.position + 1.0 ||
        r.targetEndPosition <= r.targetStartPosition ||
        std::fabs(plannedEnd-duration) > 0.025) {
        out.reason="gesture-not-future-or-not-bpm-aligned"; return out;
    }
    const double frameScale = r.clock.rate;
    const double startDelta = (r.targetStartPosition-r.clock.position)*frameScale;
    const double endDelta = (r.targetEndPosition-r.clock.position)*frameScale;
    if (!std::isfinite(startDelta) || !std::isfinite(endDelta) || startDelta < 0 ||
        endDelta <= startDelta || endDelta >= static_cast<double>(UINT64_MAX-r.clock.frame)) {
        out.reason="frame-deadline-overflow"; return out;
    }
    out.accepted=true;out.reason="scheduled-whole-mix-filter";
    out.startFrame=r.clock.frame+static_cast<uint64_t>(std::llround(startDelta));
    out.endFrame=r.clock.frame+static_cast<uint64_t>(std::llround(endDelta));
    if(r.style==Style::underwaterLowPass&&
       (!r.outgoingOnlyIntervalVerified||r.outgoingOnlyProofOccurrence!=r.clock.occurrence||
        !r.outgoingOnlyBoundaryFrame||!r.incomingEarliestFrame||
        out.endFrame>r.outgoingOnlyBoundaryFrame||out.endFrame>r.incomingEarliestFrame)){
        out.accepted=false;out.reason="underwater-outgoing-only-frame-proof-missing-or-too-short";return out;
    }
    out.startPosition=r.targetStartPosition;out.endPosition=r.targetEndPosition;out.gestureSeconds=duration;
    return out;
}

struct Config {
    uint64_t epoch, route, occurrence, output, startFrame, endFrame;
    double sampleRate, bpm;
    bool driverOptIn, wholeMixScope;
    Style style = Style::openSweep;
    bool outgoingOnlyIntervalVerified = false;
    uint64_t outgoingOnlyProofOccurrence = 0;
    uint64_t outgoingOnlyBoundaryFrame = 0;
    uint64_t incomingEarliestFrame = 0;
};
enum class State : uint8_t { idle, armed, processing, complete, cancelled };

class Processor final {
public:
    bool arm(const Config& c) noexcept {
        reset();
        if (!c.driverOptIn || !c.wholeMixScope || !c.epoch || !c.route || !c.occurrence || !c.output ||
            !c.startFrame || c.endFrame <= c.startFrame || c.endFrame-c.startFrame<2 || !std::isfinite(c.sampleRate) ||
            c.sampleRate < kMinRate || c.sampleRate > kMaxRate || !std::isfinite(c.bpm) ||
            c.bpm < kMinBPM || c.bpm > kMaxBPM) { state_=State::cancelled; return false; }
        if(c.style==Style::underwaterLowPass&&
           (!c.outgoingOnlyIntervalVerified||c.outgoingOnlyProofOccurrence!=c.occurrence||
            !c.outgoingOnlyBoundaryFrame||!c.incomingEarliestFrame||
            c.endFrame>c.outgoingOnlyBoundaryFrame||c.endFrame>c.incomingEarliestFrame)){
            state_=State::cancelled;return false;
        }
        config_=c; state_=State::armed; return true;
    }

    // Process only the final music output mix. This deliberately filters both
    // decks if Spotify has already started blending them.
    bool process(uint64_t epoch,uint64_t route,uint64_t occurrence,uint64_t output,uint64_t frame,uint32_t frames,
                 double rate,bool planarStereoFloat,bool audioActive,float* left,float* right) noexcept {
        if (state_!=State::armed && state_!=State::processing) return false;
        if (epoch!=config_.epoch || route!=config_.route || occurrence!=config_.occurrence || output!=config_.output ||
            !frames || frames>kMaxFramesPerCall || !std::isfinite(rate) ||
            std::fabs(rate-config_.sampleRate)>.5 || !planarStereoFloat || !audioActive ||
            !left || !right || frame>UINT64_MAX-frames ||
            (frameSet_ && frame!=expectedFrame_)) { cancel(); return false; }
        frameSet_=true;expectedFrame_=frame+frames;
        if (frame>=config_.endFrame) { state_=State::complete;return true; }
        for (uint32_t i=0;i<frames;i++) {
            const uint64_t at=frame+i;
            if (at<config_.startFrame || at>=config_.endFrame) continue;
            if (!std::isfinite(left[i]) || !std::isfinite(right[i]) ||
                std::fabs(left[i])>8.f || std::fabs(right[i])>8.f) { cancel();return false; }
            const uint64_t duration=config_.endFrame-config_.startFrame;
            const double p=static_cast<double>(at-config_.startFrame)/static_cast<double>(duration-1);
            const double enter=smooth(std::min(1.0,(at-config_.startFrame)/(config_.sampleRate*.080)));
            const double leave=smooth(std::min(1.0,(config_.endFrame-at)/(config_.sampleRate*.100)));
            const double wet=std::min(enter,leave);
            const double cutoff=config_.style==Style::underwaterLowPass
                ? 18000.0*std::pow(700.0/18000.0,std::min(1.0,p))
                : 700.0*std::pow(18000.0/700.0,std::min(1.0,p));
            const double a=1.0-std::exp(-2.0*3.14159265358979323846*cutoff/config_.sampleRate);
            if (!initialized_) { z1_[0]=z2_[0]=left[i];z1_[1]=z2_[1]=right[i];initialized_=true; }
            const double in[2]={left[i],right[i]};
            for (unsigned ch=0;ch<2;ch++) { z1_[ch]+=a*(in[ch]-z1_[ch]);z2_[ch]+=a*(z1_[ch]-z2_[ch]); }
            left[i]=static_cast<float>(in[0]*(1-wet)+z2_[0]*wet);
            right[i]=static_cast<float>(in[1]*(1-wet)+z2_[1]*wet);
            if(wet>.001)++processedWetFrames_;
        }
        state_=frame+frames>=config_.endFrame?State::complete:State::processing;
        return true;
    }
    void cancel() noexcept { state_=State::cancelled;frameSet_=false; }
    void reset() noexcept { config_={};state_=State::idle;frameSet_=initialized_=false;expectedFrame_=processedWetFrames_=0;z1_[0]=z1_[1]=z2_[0]=z2_[1]=0; }
    State state() const noexcept{return state_;}
    uint64_t wetFrames() const noexcept{return processedWetFrames_;}
    Style style() const noexcept{return config_.style;}
private:
    static double smooth(double x) noexcept { x=std::max(0.0,std::min(1.0,x));return x*x*(3.0-2.0*x); }
    Config config_{};State state_=State::idle;bool frameSet_=false,initialized_=false;
    uint64_t expectedFrame_=0,processedWetFrames_=0;double z1_[2]{},z2_[2]{};
};

} // namespace sg_autodj_mix_bus_filter
