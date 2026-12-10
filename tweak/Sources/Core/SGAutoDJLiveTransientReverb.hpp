#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>

// A one-shot, outgoing-mix transient send for a driver-controlled audition.
// It captures one short high-passed live feature, feeds it once through a small
// fixed-memory Schroeder network, and returns only the wet decay to the mix.
// It neither repeats the source nor isolates a Spotify deck.
namespace sg_autodj_live_transient_reverb {

static constexpr uint32_t kMaxRate = 96000;
static constexpr uint32_t kMaxFramesPerCall = 8192;
static constexpr uint32_t kCaptureMaxFrames = 11520;
static constexpr uint32_t kMaxDelayFrames = 6400;
static constexpr uint32_t kCombCount = 4;
static constexpr uint32_t kDiffuserCount = 2;
static constexpr double kCaptureSeconds = .120;
static constexpr double kMaxDeferredSeconds = 8.0;
static constexpr double kTailMaxSeconds = 1.60;
static constexpr float kPeakCeiling = .89125094f; // -1 dBFS.

struct Occurrence { uint64_t session, pair; };
struct Proof {
    Occurrence occurrence;
    uint64_t outputToken, routeToken, epoch;
    bool exactPair, routeStable, audioActive, planarFloatStereo, outgoingOccurrence, finalWindow;
};
struct Config {
    Occurrence occurrence;
    uint64_t outputToken, routeToken, epoch;
    uint64_t triggerStartFrame, endFrameExclusive;
    double sampleRate, decaySeconds, wetGain;
    bool driverOptIn, exactRecommendationPair, routeVerified, oneShotTransientOnly;
    // Optional absolute frame in the same output/epoch timeline. Zero keeps
    // the legacy immediate-after-capture behavior. A nonzero frame holds the
    // filtered 120 ms attack and starts its diffuse send at this frame.
    uint64_t scheduledWetStartFrame = 0;
};
enum class State : uint8_t { idle, armed, capturing, feeding, tail, complete, noTransient, cancelled };

class Processor final {
public:
    Processor() = default;
    Processor(const Processor&) = delete;
    Processor& operator=(const Processor&) = delete;

    // Control-thread only. Caller must quiesce the audio callback before arm/reset.
    bool arm(const Config& c) noexcept {
        reset();
        if (!c.driverOptIn || !c.exactRecommendationPair || !c.routeVerified || !c.oneShotTransientOnly ||
            !c.occurrence.session || !c.occurrence.pair || !c.outputToken || !c.routeToken || !c.epoch ||
            !c.endFrameExclusive || c.endFrameExclusive<=c.triggerStartFrame ||
            !std::isfinite(c.sampleRate) || c.sampleRate < 32000 || c.sampleRate > kMaxRate ||
            !std::isfinite(c.decaySeconds) || c.decaySeconds < .45 || c.decaySeconds > 1.20 ||
            !std::isfinite(c.wetGain) || c.wetGain < .04 || c.wetGain > .20) {
            state_ = State::cancelled; return false;
        }
        config_ = c;
        captureFrames_ = static_cast<uint32_t>(std::llround(c.sampleRate * kCaptureSeconds));
        blockFrames_ = std::max<uint32_t>(1, static_cast<uint32_t>(std::llround(c.sampleRate * .010)));
        tailFrames_ = static_cast<uint32_t>(std::llround(c.sampleRate * c.decaySeconds));
        if (!captureFrames_ || captureFrames_ > kCaptureMaxFrames || tailFrames_ < 2) {
            state_ = State::cancelled; return false;
        }
        if (c.scheduledWetStartFrame) {
            const uint64_t deferred = c.scheduledWetStartFrame > c.triggerStartFrame
                ? c.scheduledWetStartFrame-c.triggerStartFrame : UINT64_MAX;
            const uint64_t maxDeferred=static_cast<uint64_t>(std::llround(c.sampleRate*kMaxDeferredSeconds));
            if (deferred==UINT64_MAX || deferred>maxDeferred ||
                c.scheduledWetStartFrame>=c.endFrameExclusive ||
                c.endFrameExclusive-c.scheduledWetStartFrame<tailFrames_) {
                state_=State::cancelled;return false;
            }
        }
        if (c.endFrameExclusive-c.triggerStartFrame<static_cast<uint64_t>(captureFrames_)+tailFrames_) {
            state_=State::cancelled;return false;
        }
        for (uint32_t i=0;i<kCombCount;i++) {
            const double seconds[]={.0297,.0371,.0411,.0533};
            combLength_[i]=static_cast<uint32_t>(std::llround(c.sampleRate*seconds[i]));
            if(!combLength_[i]||combLength_[i]>=kMaxDelayFrames){state_=State::cancelled;return false;}
            combIndex_[i]=0;combDamp_[0][i]=combDamp_[1][i]=0;
            combFeedback_[i]=static_cast<float>(std::pow(10.0,-3.0*seconds[i]/c.decaySeconds));
        }
        for(uint32_t i=0;i<kDiffuserCount;i++){
            const double seconds[]={.0053,.0017};
            diffuserLength_[i]=static_cast<uint32_t>(std::llround(c.sampleRate*seconds[i]));
            if(!diffuserLength_[i]||diffuserLength_[i]>=kMaxDelayFrames){state_=State::cancelled;return false;}
            diffuserIndex_[i][0]=diffuserIndex_[i][1]=0;
        }
        hpA_=static_cast<float>(std::exp(-2.0*3.141592653589793*500.0/c.sampleRate));
        lpA_=static_cast<float>(1.0-std::exp(-2.0*3.141592653589793*7000.0/c.sampleRate));
        dampA_=static_cast<float>(1.0-std::exp(-2.0*3.141592653589793*6200.0/c.sampleRate));
        expectedFrameSet_=false;state_=State::armed;return true;
    }

    // Render-thread only; fixed arrays, constant work per frame, no allocation or lock.
    bool process(const Proof& p,uint64_t frame,uint32_t frames,float* left,float* right) noexcept {
        if(state_!=State::armed&&state_!=State::capturing&&state_!=State::feeding&&state_!=State::tail)return false;
        if(!p.exactPair||!p.routeStable||!p.audioActive||!p.planarFloatStereo||!p.outgoingOccurrence||
           p.occurrence.session!=config_.occurrence.session||p.occurrence.pair!=config_.occurrence.pair||
           p.outputToken!=config_.outputToken||p.routeToken!=config_.routeToken||p.epoch!=config_.epoch||
           !left||!right||!frames||frames>kMaxFramesPerCall||frame>UINT64_MAX-frames||
           (expectedFrameSet_&&frame!=expectedFrame_)) { cancel();return false; }
        if(!p.finalWindow){if(state_!=State::armed){cancel();return false;}
            expectedFrameSet_=true;expectedFrame_=frame+frames;return true;}
        if(!expectedFrameSet_){expectedFrame_=frame;expectedFrameSet_=true;}
        for(uint32_t i=0;i<frames;i++){
            if(state_==State::armed&&(frame+i>=config_.endFrameExclusive||
               (config_.scheduledWetStartFrame&&frame+i>=config_.scheduledWetStartFrame))){state_=State::noTransient;break;}
            const float inL=left[i],inR=right[i];
            if(!std::isfinite(inL)||!std::isfinite(inR)||std::fabs(inL)>8||std::fabs(inR)>8){cancel();return false;}
            if(state_==State::armed||state_==State::capturing){
                ringL_[ringWrite_]=bandpass(inL,0);ringR_[ringWrite_]=bandpass(inR,1);
                ringWrite_=(ringWrite_+1)%captureFrames_;if(ringCount_<captureFrames_)++ringCount_;
            }
            const double dL=static_cast<double>(inL)-previousL_,dR=static_cast<double>(inR)-previousR_;
            const double edge=std::fabs(dL)+std::fabs(dR);
            if(edge>blockPeakEdge_){blockPeakEdge_=edge;blockPeakOffset_=blockCount_;}
            blockEnergy_+=(static_cast<double>(inL)*inL+static_cast<double>(inR)*inR)*.5;
            blockHigh_+=(dL*dL+dR*dR)*.5;previousL_=inL;previousR_=inR;++blockCount_;
            if(blockCount_==blockFrames_){
                const double rms=std::sqrt(blockEnergy_/blockCount_),highRatio=blockHigh_/(blockEnergy_+1e-12);
                if(state_==State::armed&&ringCount_==captureFrames_&&rms>=.010&&previousBlockRMS_>.0001&&
                   rms>=previousBlockRMS_*2.4&&highRatio>=.08){
                    const uint64_t blockStart=frame+i+1-blockFrames_;
                    const uint32_t edgeSamples=std::max<uint32_t>(1,static_cast<uint32_t>(std::llround(config_.sampleRate*.005)));
                    const uint64_t attack=blockStart+blockPeakOffset_;
                    if(attack<edgeSamples||attack-edgeSamples>UINT64_MAX-captureFrames_-tailFrames_){cancel();return false;}
                    const uint64_t candidateStart=attack-edgeSamples;
                    const uint64_t candidateEnd=candidateStart+captureFrames_;
                    if(attack>=config_.triggerStartFrame){
                        const uint64_t firstWet=config_.scheduledWetStartFrame?config_.scheduledWetStartFrame:candidateEnd;
                        if(candidateEnd>firstWet){state_=State::noTransient;break;}
                        if(firstWet>UINT64_MAX-tailFrames_||firstWet+tailFrames_>config_.endFrameExclusive){
                            cancel();return false;}
                        captureStartFrame_=candidateStart;captureEndFrame_=candidateEnd;
                        firstWetFrame_=firstWet;tailEndFrame_=firstWetFrame_+tailFrames_;
                        state_=State::capturing;
                    }
                }
                previousBlockRMS_=rms;blockEnergy_=blockHigh_=blockPeakEdge_=0;blockPeakOffset_=blockCount_=0;
            }
            if(state_==State::capturing&&frame+i+1>=captureEndFrame_){
                // The rolling capture now contains exactly [captureStart, captureEnd).
                // ringWrite_ points at its oldest sample; anchoring at trigger time
                // would replay an earlier window and miss the feature's tail.
                excerptStart_=ringWrite_;
                state_=State::feeding;
            }
            if(state_==State::feeding||state_==State::tail)mixWet(frame+i,left+i,right+i);
        }
        expectedFrame_=frame+frames;
        if(state_==State::armed&&expectedFrame_>=config_.endFrameExclusive)state_=State::noTransient;
        if((state_==State::feeding||state_==State::tail)&&expectedFrame_>=tailEndFrame_)state_=State::complete;
        return true;
    }

    void cancel() noexcept {state_=State::cancelled;expectedFrameSet_=false;}
    void reset() noexcept {
        state_=State::idle;config_={};captureFrames_=tailFrames_=blockFrames_=ringWrite_=ringCount_=blockCount_=blockPeakOffset_=0;
        captureStartFrame_=captureEndFrame_=firstWetFrame_=tailEndFrame_=0;expectedFrameSet_=false;expectedFrame_=0;
        previousL_=previousR_=blockEnergy_=blockHigh_=previousBlockRMS_=blockPeakEdge_=0;excerptStart_=0;wetFrames_=0;
        hpX_[0]=hpX_[1]=hpY_[0]=hpY_[1]=lpY_[0]=lpY_[1]=0;
        for(uint32_t i=0;i<kCombCount;i++){
            std::memset(comb_[0][i],0,sizeof(float)*kMaxDelayFrames);
            std::memset(comb_[1][i],0,sizeof(float)*kMaxDelayFrames);
            combIndex_[i]=0;combDamp_[0][i]=combDamp_[1][i]=0;combFeedback_[i]=0;combLength_[i]=0;
        }
        for(uint32_t i=0;i<kDiffuserCount;i++){
            std::memset(diffuser_[0][i],0,sizeof(float)*kMaxDelayFrames);
            std::memset(diffuser_[1][i],0,sizeof(float)*kMaxDelayFrames);
            diffuserIndex_[i][0]=diffuserIndex_[i][1]=diffuserLength_[i]=0;
        }
        std::memset(ringL_,0,sizeof(ringL_));std::memset(ringR_,0,sizeof(ringR_));
    }
    State state()const noexcept{return state_;}
    uint64_t wetFrames()const noexcept{return wetFrames_;}
    uint64_t captureStartFrame()const noexcept{return captureStartFrame_;}
    uint64_t captureEndFrame()const noexcept{return captureEndFrame_;}
    uint64_t firstWetFrame()const noexcept{return firstWetFrame_;}
    uint64_t tailEndFrame()const noexcept{return tailEndFrame_;}
    uint64_t scheduledWetStartFrame()const noexcept{return config_.scheduledWetStartFrame;}
    uint32_t captureFrames()const noexcept{return captureFrames_;}

private:
    float bandpass(float x,unsigned ch)noexcept{
        const float hp=hpA_*(hpY_[ch]+x-hpX_[ch]);hpX_[ch]=x;hpY_[ch]=hp;
        lpY_[ch]+=lpA_*(hp-lpY_[ch]);return lpY_[ch];
    }
    float diffuse(float x,unsigned ch)noexcept{
        for(uint32_t stage=0;stage<kDiffuserCount;stage++){
            const uint32_t n=diffuserLength_[stage],at=diffuserIndex_[stage][ch];
            const float delayed=diffuser_[ch][stage][at],g=stage==0?.68f:.57f;
            const float y=delayed-g*x;diffuser_[ch][stage][at]=x+g*y;
            diffuserIndex_[stage][ch]=(at+1)%n;x=y;
        }
        return x;
    }
    float reverbSample(unsigned ch,float input)noexcept{
        float sum=0;
        for(uint32_t i=0;i<kCombCount;i++){
            const uint32_t at=combIndex_[i],n=combLength_[i];
            const float delayed=comb_[ch][i][at];
            combDamp_[ch][i]+=dampA_*(delayed-combDamp_[ch][i]);
            comb_[ch][i][at]=input+combFeedback_[i]*combDamp_[ch][i];
            sum+=delayed;
            if(ch==1)combIndex_[i]=(at+1)%n;
        }
        // Both channels share each comb index; advance once after right is evaluated.
        return diffuse(sum*.25f,ch);
    }
    void mixWet(uint64_t frame,float* left,float* right)noexcept{
        if(frame<firstWetFrame_||frame>=tailEndFrame_)return;
        const uint64_t relative=frame-firstWetFrame_;
        float inputL=0,inputR=0;
        if(relative<captureFrames_){
            const uint32_t at=(excerptStart_+static_cast<uint32_t>(relative))%captureFrames_;
            inputL=ringL_[at];inputR=ringR_[at];state_=State::feeding;
        }else state_=State::tail;
        float wetL=reverbSample(0,inputL),wetR=reverbSample(1,inputR);
        const double fadeIn=std::min(1.0,static_cast<double>(relative)/(config_.sampleRate*.025));
        const double remain=static_cast<double>(tailFrames_-relative);
        const double fadeOut=std::min(1.0,remain/(config_.sampleRate*.120));
        const float gain=static_cast<float>(config_.wetGain*std::min(fadeIn,fadeOut));
        wetL*=gain;wetR*=gain;
        const bool changedL=addHeadroom(left,wetL),changedR=addHeadroom(right,wetR);
        if(changedL||changedR)++wetFrames_;
    }
    static bool addHeadroom(float* dry,float wet)noexcept{
        if(!std::isfinite(*dry)||!std::isfinite(wet)||std::fabs(*dry)>=kPeakCeiling||wet==0)return false;
        const float headroom=kPeakCeiling-std::fabs(*dry);
        wet=std::copysign(std::min(std::fabs(wet),headroom),wet);
        const float mixed=*dry+wet;if(mixed==*dry)return false;*dry=mixed;return true;
    }
    Config config_{};State state_=State::idle;
    uint32_t captureFrames_=0,tailFrames_=0,blockFrames_=0,ringWrite_=0,ringCount_=0,blockCount_=0,blockPeakOffset_=0;
    uint64_t captureStartFrame_=0,captureEndFrame_=0,firstWetFrame_=0,tailEndFrame_=0,expectedFrame_=0,wetFrames_=0;
    bool expectedFrameSet_=false;double previousL_=0,previousR_=0,blockEnergy_=0,blockHigh_=0,previousBlockRMS_=0,blockPeakEdge_=0;
    uint32_t excerptStart_=0;float ringL_[kCaptureMaxFrames]{},ringR_[kCaptureMaxFrames]{};
    float hpA_=0,lpA_=0,dampA_=0,hpX_[2]{},hpY_[2]{},lpY_[2]{};
    float comb_[2][kCombCount][kMaxDelayFrames]{};
    uint32_t combLength_[kCombCount]{},combIndex_[kCombCount]{};
    float combDamp_[2][kCombCount]{},combFeedback_[kCombCount]{};
    float diffuser_[2][kDiffuserCount][kMaxDelayFrames]{};
    uint32_t diffuserLength_[kDiffuserCount]{},diffuserIndex_[kDiffuserCount][2]{};
};

} // namespace sg_autodj_live_transient_reverb
