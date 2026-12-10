#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <numeric>

// Offline/source-analysis candidate selector for the bounded wet echo trial.
// It operates on supplied real PCM and trusted timing evidence. It neither
// owns playback nor claims to separate stems or identify vocals conclusively.
namespace sg_autodj_wet_echo_candidate {

static constexpr uint32_t kBins = 64;
static constexpr uint32_t kFeatureFramesMax = 11520; // 120 ms at 96 kHz.
static constexpr uint32_t kMaxEchoRepeats = 5;
static constexpr double kMaxEchoTailSeconds = 2.5;
static constexpr double kEchoFeatureSeconds = 0.120;
static constexpr double kEchoTailSafetySeconds = 0.001;

inline uint32_t echoRepeatCount(double bpm) noexcept {
    if(!std::isfinite(bpm)||bpm<40.0||bpm>240.0)return 0;
    const double beat=60.0/bpm;
    const double available=kMaxEchoTailSeconds-kEchoFeatureSeconds-kEchoTailSafetySeconds;
    const double count=std::floor(available/beat);
    if(!std::isfinite(count)||count<1.0)return 0;
    return static_cast<uint32_t>(std::min<double>(kMaxEchoRepeats,count));
}

inline double echoTailSeconds(double bpm) noexcept {
    const uint32_t repeats=echoRepeatCount(bpm);
    return repeats?repeats*(60.0/bpm)+kEchoFeatureSeconds:0.0;
}

struct AudioSpan {
    const float* left;
    const float* right;
    uint64_t frameCount;
    double sampleRate;
    double trackSourceStartSeconds; // Source position corresponding to frame 0.
};

struct BeatGrid {
    double bpm;
    double beatZeroSeconds; // Source-time anchor corresponding to beat index 0.
    double confidence;
    double phaseJitterBeats;
    // 1 means beat-only anchor (no phrase/bar claim); 3/4 require bar phase.
    uint32_t beatsPerBar;
    bool verified; // Caller proves the tempo, phase and source-time mapping for this exact occurrence.
};

struct Request {
    double searchStartSeconds;
    double searchEndSeconds;
    double incomingRMS; // RMS from the outgoing feature through the computed final echo in mapped incoming PCM.
    bool incomingRMSVerified; // Caller proves exact source mapping and continuous sample coverage of that window.
    bool vocalEvidenceVerified; // Independent evidence; this mixed-PCM proxy cannot prove vocal absence.
};

enum class RejectReason : uint8_t {
    none,
    invalidAudio,
    untrustedBeatGrid,
    incomingNotEmpty,
    vocalEvidenceUnknown,
    noAlignedTransient,
    transientTooWeak,
    vocalLikeSustain,
};

struct Candidate {
    bool valid;
    RejectReason rejectReason;
    double sourceSeconds;
    int64_t beatIndex;
    float fingerprintBins[kBins];
    float transientStrength;
    // Conservative heuristic for persistent harmonic material in mixed PCM;
    // this is not vocal detection and never implies a separated stem.
    float vocalLikelihood;
    bool vocalEvidenceVerified;
    bool barAligned;
    float incomingRMS;
    float beatGridConfidence;
    float bpm;
    float echoTailSeconds; // Feature onset through final bounded repeat; incoming RMS must cover this window.
};

struct FeatureEvidence {
    bool valid;
    double sourceSeconds;
    float transientStrength;
    float vocalLikelihood;
    float spectralFlux;
    float highFrequencyRatio;
    float fingerprintBins[kBins];
};

namespace detail {
struct Biquad { double b0,b1,b2,a1,a2; };
struct State { double x1=0,x2=0,y1=0,y2=0; };
inline bool finiteWindow(const AudioSpan& a,uint64_t begin,uint64_t count) noexcept {
    if(begin>a.frameCount||count>a.frameCount-begin)return false;
    for(uint64_t i=begin;i<begin+count;i++)
        if(!std::isfinite(a.left[i])||!std::isfinite(a.right[i])||
           std::fabs(a.left[i])>8.0f||std::fabs(a.right[i])>8.0f)return false;
    return true;
}
inline bool finiteAudio(const AudioSpan& a) noexcept { return finiteWindow(a,0,a.frameCount); }

inline Candidate rejected(RejectReason why, const BeatGrid& g, const Request& r) noexcept {
    Candidate c{}; c.rejectReason=why; c.incomingRMS=static_cast<float>(r.incomingRMS);
    c.beatGridConfidence=static_cast<float>(g.confidence); c.bpm=static_cast<float>(g.bpm);
    c.vocalEvidenceVerified=r.vocalEvidenceVerified;
    c.echoTailSeconds=static_cast<float>(echoTailSeconds(g.bpm));
    return c;
}
inline Biquad highpass(double rate, double q) noexcept {
    const double w=2.0*3.14159265358979323846*700.0/rate, cs=std::cos(w), sn=std::sin(w);
    const double alpha=sn/(2.0*q), a0=1.0+alpha;
    return {(1.0+cs)*0.5/a0,-(1.0+cs)/a0,(1.0+cs)*0.5/a0,-2.0*cs/a0,(1.0-alpha)/a0};
}
inline double filter(const Biquad& b, State& s, double x) noexcept {
    const double y=b.b0*x+b.b1*s.x1+b.b2*s.x2-b.a1*s.y1-b.a2*s.y2;
    s.x2=s.x1;s.x1=x;s.y2=s.y1;s.y1=y;return y;
}
inline double rms(const AudioSpan& a, int64_t begin, uint32_t n) noexcept {
    if(begin<0 || static_cast<uint64_t>(begin)+n>a.frameCount || !n)return 0.0;
    double e=0;
    for(uint32_t i=0;i<n;i++){
        const double l=a.left[begin+i],r=a.right[begin+i];
        e+=l*l+r*r;
    }
    return std::sqrt(e/(2.0*n));
}
struct OnsetEvidence { float strength=0,flux=0,highFrequency=0; };
inline OnsetEvidence transient(const AudioSpan& a, int64_t start, uint32_t n, double rate) noexcept {
    const uint32_t window=std::max<uint32_t>(1,static_cast<uint32_t>(std::llround(rate*.020)));
    if(start<static_cast<int64_t>(window)||start<0||static_cast<uint64_t>(start)+n>a.frameCount||n<window)return {};
    static constexpr double frequencies[10]={700,950,1300,1800,2500,3500,4900,6800,9500,13200};
    double previous[10]{},current[10]{},sumPrev=0,sumCur=0,flux=0,high=0;
    for(unsigned b=0;b<10;b++){
        const double w=2.0*3.14159265358979323846*frequencies[b]/rate;
        for(unsigned side=0;side<2;side++){
            double re=0,im=0;
            const int64_t base=start-(side==0?window:0);
            for(uint32_t i=0;i<window;i++){
                const double x=.5*(a.left[base+i]+a.right[base+i]);
                const double taper=.5-.5*std::cos(2.0*3.14159265358979323846*i/(window-1.0));
                re+=x*taper*std::cos(w*i);im-=x*taper*std::sin(w*i);
            }
            const double power=re*re+im*im;
            if(side==0){previous[b]=power;sumPrev+=power;}else{current[b]=power;sumCur+=power;}
        }
    }
    if(sumCur<=1e-16)return {};
    if(sumPrev<=1e-16){
        OnsetEvidence out;out.flux=1.0f;out.highFrequency=1.0f;out.strength=1.0f;return out;
    }
    for(unsigned b=0;b<10;b++){
        const double p=previous[b]/sumPrev,c=current[b]/sumCur;
        flux+=std::max(0.0,c-p);
        if(b>=6)high+=current[b];
    }
    const double hpRatio=std::sqrt(sumCur/sumPrev);
    const double rise=std::max(0.0,std::min(1.0,(hpRatio-1.0)/1.5));
    OnsetEvidence out;
    out.flux=static_cast<float>(std::max(0.0,std::min(1.0,flux)));
    out.highFrequency=static_cast<float>(high/sumCur);
    out.strength=static_cast<float>(std::max(0.0,std::min(1.0,.75*out.flux+.25*rise)));
    return out;
}

// Returns a 0..1 harmonic-persistence proxy. It is deliberately conservative:
// sustained, spectrally stable content trends upward; broadband decays trend
// downward. It cannot distinguish a voice from another sustained instrument.
inline float vocalProxy(const AudioSpan& a, int64_t start, uint32_t n) noexcept {
    if(start<0 || static_cast<uint64_t>(start)+n>a.frameCount || n<16)return 1.0f;
    double frameEnergy[8]{};
    double hfEnergy[8]{};
    double corrSum=0.0;
    const uint32_t sub=n/8;
    for(unsigned k=0;k<8;k++){
        double e=0,h=0;
        const uint32_t begin=static_cast<uint32_t>(start)+k*sub;
        for(uint32_t i=0;i<sub;i++){
            const double x=.5*(a.left[begin+i]+a.right[begin+i]);
            e+=x*x;
            if(i){const double prev=.5*(a.left[begin+i-1]+a.right[begin+i-1]);const double d=x-prev;h+=d*d;}
        }
        frameEnergy[k]=e/sub;hfEnergy[k]=e>1e-14?h/e:0;
        const uint32_t minLag=static_cast<uint32_t>(std::max(2.0,std::round(a.sampleRate/400.0)));
        const uint32_t maxLag=static_cast<uint32_t>(std::min<double>(sub/2,std::round(a.sampleRate/80.0)));
        double best=0;
        for(uint32_t lagFrames=minLag;lagFrames<=maxLag;lagFrames+=std::max<uint32_t>(1,(maxLag-minLag)/48)){
            double cross=0,xEnergy=0,yEnergy=0;
            for(uint32_t i=lagFrames;i<sub;i++){
                const double x=.5*(a.left[begin+i]+a.right[begin+i]);
                const double y=.5*(a.left[begin+i-lagFrames]+a.right[begin+i-lagFrames]);
                cross+=x*y;xEnergy+=x*x;yEnergy+=y*y;
            }
            const double corr=cross/std::sqrt(xEnergy*yEnergy+1e-20);
            best=std::max(best,corr);
        }
        corrSum+=std::min(1.0,best);
    }
    const double mean=std::accumulate(frameEnergy,frameEnergy+8,0.0)/8.0;
    if(mean<1e-10)return 1.0f;
    double var=0,high=0,active=0;
    for(unsigned i=0;i<8;i++){double d=frameEnergy[i]-mean;var+=d*d;high+=hfEnergy[i];if(frameEnergy[i]>.25*mean)active++;}
    const double stable=1.0-std::min(1.0,std::sqrt(var/8.0)/(mean+1e-10));
    const double harmonic=std::min(1.0,corrSum/8.0);
    const double persistent=active/8.0;
    const double hf=high/8.0;
    return static_cast<float>(std::max(0.0,std::min(1.0,harmonic*stable*persistent*(1.0-.5*hf))));
}

inline bool fingerprint(const AudioSpan& a,int64_t start,uint32_t n,double rate,float out[kBins]) noexcept {
    const Biquad hp[2]={highpass(rate,.541196100146197),highpass(rate,1.306562964876377)};
    State state[2][2]{}; double energy[kBins]{}; double mean=0;
    for(uint32_t i=0;i<n;i++){
        double v[2]={a.left[start+i],a.right[start+i]};
        for(unsigned c=0;c<2;c++)for(unsigned s=0;s<2;s++)v[c]=filter(hp[s],state[c][s],v[c]);
        const uint32_t b=std::min<uint32_t>(kBins-1,static_cast<uint32_t>((static_cast<uint64_t>(i)*kBins)/n));
        energy[b]+=v[0]*v[0]+v[1]*v[1];
    }
    double norm=0;
    for(uint32_t b=0;b<kBins;b++){
        const uint32_t from=static_cast<uint32_t>((static_cast<uint64_t>(b)*n)/kBins);
        const uint32_t to=static_cast<uint32_t>((static_cast<uint64_t>(b+1)*n)/kBins);
        out[b]=static_cast<float>(std::log(std::sqrt(energy[b]/(2.0*std::max<uint32_t>(1,to-from))+1e-20)));
        mean+=out[b];
    }
    mean/=kBins;
    for(uint32_t b=0;b<kBins;b++){out[b]=static_cast<float>(out[b]-mean);norm+=static_cast<double>(out[b])*out[b];}
    if(norm<=1e-12)return false;
    const float inv=static_cast<float>(1.0/std::sqrt(norm));for(uint32_t b=0;b<kBins;b++)out[b]*=inv;
    return true;
}
} // namespace detail

inline Candidate select(const AudioSpan& audio,const BeatGrid& grid,const Request& request) noexcept {
    if(!audio.left||!audio.right||audio.frameCount<1||!std::isfinite(audio.sampleRate)||
       audio.sampleRate<32000||audio.sampleRate>96000||!std::isfinite(audio.trackSourceStartSeconds)||
       !std::isfinite(request.searchStartSeconds)||!std::isfinite(request.searchEndSeconds)||
       request.searchStartSeconds<0||request.searchEndSeconds<=request.searchStartSeconds||
       request.searchStartSeconds<audio.trackSourceStartSeconds||
       request.searchEndSeconds>audio.trackSourceStartSeconds+audio.frameCount/audio.sampleRate||
       !detail::finiteAudio(audio))
        return detail::rejected(RejectReason::invalidAudio,grid,request);
    if(!grid.verified||!std::isfinite(grid.bpm)||grid.bpm<40||grid.bpm>240||
       !std::isfinite(grid.beatZeroSeconds)||!std::isfinite(grid.confidence)||grid.confidence<.90||
       !std::isfinite(grid.phaseJitterBeats)||grid.phaseJitterBeats>.05||
       (grid.beatsPerBar!=1&&grid.beatsPerBar!=3&&grid.beatsPerBar!=4))
        return detail::rejected(RejectReason::untrustedBeatGrid,grid,request);
    if(!echoRepeatCount(grid.bpm))
        return detail::rejected(RejectReason::invalidAudio,grid,request);
    if(!request.incomingRMSVerified||!std::isfinite(request.incomingRMS)||request.incomingRMS<0||request.incomingRMS>.01)
        return detail::rejected(RejectReason::incomingNotEmpty,grid,request);
    if(!request.vocalEvidenceVerified)
        return detail::rejected(RejectReason::vocalEvidenceUnknown,grid,request);

    const double beat=60.0/grid.bpm;
    const uint32_t n=static_cast<uint32_t>(std::llround(audio.sampleRate*.120));
    if(!n||n>kFeatureFramesMax)return detail::rejected(RejectReason::invalidAudio,grid,request);
    const int64_t firstBeat=static_cast<int64_t>(std::ceil((request.searchStartSeconds-grid.beatZeroSeconds)/beat));
    const int64_t lastBeat=static_cast<int64_t>(std::floor((request.searchEndSeconds-grid.beatZeroSeconds)/beat));
    Candidate best=detail::rejected(RejectReason::noAlignedTransient,grid,request);
    double bestScore=-1;
    bool anyPhrase=false, anyTransient=false, anyVocalLike=false;
    const int64_t searchStep=std::max<int64_t>(1,static_cast<int64_t>(std::llround(audio.sampleRate*.005)));
    for(int64_t beatIndex=firstBeat;beatIndex<=lastBeat;beatIndex++){
        if(beatIndex<0||beatIndex%static_cast<int64_t>(grid.beatsPerBar)!=0)continue;
        anyPhrase=true;
        const double nominal=grid.beatZeroSeconds+beatIndex*beat;
        const int64_t nominalFrame=static_cast<int64_t>(std::llround((nominal-audio.trackSourceStartSeconds)*audio.sampleRate));
        const int64_t tolerance=static_cast<int64_t>(std::llround(beat*.08*audio.sampleRate));
        for(int64_t frame=nominalFrame-tolerance;frame<=nominalFrame+tolerance;frame+=searchStep){
            if(frame<0||static_cast<uint64_t>(frame)+n>audio.frameCount||frame<static_cast<int64_t>(std::llround((request.searchStartSeconds-audio.trackSourceStartSeconds)*audio.sampleRate))||
               frame>static_cast<int64_t>(std::llround((request.searchEndSeconds-audio.trackSourceStartSeconds)*audio.sampleRate)))continue;
            const detail::OnsetEvidence onset=detail::transient(audio,frame,n,audio.sampleRate);
            const float tr=onset.strength;
            if(tr<.70f)continue;
            anyTransient=true;
            const float vocal=detail::vocalProxy(audio,frame,n);
            if(vocal>.15f){anyVocalLike=true;continue;}
            const double sourceSeconds=audio.trackSourceStartSeconds+frame/audio.sampleRate;
            const double phaseError=std::fabs(sourceSeconds-nominal)/beat;
            const double score=tr*(1.0-vocal)*(1.0-phaseError/.08);
            if(score<=bestScore)continue;
            float bins[kBins];
            if(!detail::fingerprint(audio,frame,n,audio.sampleRate,bins))continue;
            bestScore=score;best.valid=true;best.rejectReason=RejectReason::none;best.sourceSeconds=sourceSeconds;
            best.beatIndex=beatIndex;best.transientStrength=tr;best.vocalLikelihood=vocal;
            best.vocalEvidenceVerified=request.vocalEvidenceVerified;
            best.barAligned=grid.beatsPerBar>1;
            best.echoTailSeconds=static_cast<float>(echoTailSeconds(grid.bpm));
            std::memcpy(best.fingerprintBins,bins,sizeof(bins));
        }
    }
    if(!best.valid){
        best.rejectReason=!anyPhrase?RejectReason::noAlignedTransient:
          (!anyTransient?RejectReason::transientTooWeak:(anyVocalLike?RejectReason::vocalLikeSustain:RejectReason::noAlignedTransient));
    }
    return best;
}

// Diagnostic measurement for offline fixtures. This does not bypass the
// trusted-grid, phrase, or incoming-empty gates in select().
inline FeatureEvidence measureWindow(const AudioSpan& audio,double sourceSeconds) noexcept {
    FeatureEvidence e{};
    if(!audio.left||!audio.right||!std::isfinite(audio.sampleRate)||audio.sampleRate<32000||audio.sampleRate>96000||
       !std::isfinite(sourceSeconds)||!std::isfinite(audio.trackSourceStartSeconds))return e;
    const uint32_t n=static_cast<uint32_t>(std::llround(audio.sampleRate*.120));
    const double frameValue=(sourceSeconds-audio.trackSourceStartSeconds)*audio.sampleRate;
    if(!n||n>kFeatureFramesMax||frameValue<0||frameValue>static_cast<double>(audio.frameCount)||
       frameValue+n>static_cast<double>(audio.frameCount))return e;
    const int64_t frame=static_cast<int64_t>(std::llround(frameValue));
    if(!detail::finiteWindow(audio,static_cast<uint64_t>(frame),n))return e;
    e.valid=true;e.sourceSeconds=sourceSeconds;
    const detail::OnsetEvidence onset=detail::transient(audio,frame,n,audio.sampleRate);
    e.transientStrength=onset.strength;e.spectralFlux=onset.flux;e.highFrequencyRatio=onset.highFrequency;
    e.vocalLikelihood=detail::vocalProxy(audio,frame,n);
    if(!detail::fingerprint(audio,frame,n,audio.sampleRate,e.fingerprintBins))return FeatureEvidence{};
    return e;
}

} // namespace sg_autodj_wet_echo_candidate
