#import "SGAutoDJLiveAccent.h"
#include <stdatomic.h>
#include "SGAutoDJMixBalance.h"
#include "SGAutoDJAccentPhase.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

// Render writes one aggregate every 10 ms. Tempo estimation is off render.
// At most once per eligible fill, align to that known tempo in a fixed window.
enum { pulseBins=500 };
static _Atomic(float) pulse[pulseBins];
static _Atomic(unsigned) pulseVersion,pulseCount,pulseReset,pulseGaps,pulseSilent;
static _Atomic(unsigned) pulseRemainder,pulseRate;
static _Atomic(double) pulseEnd;
static _Atomic(uint64_t) pulseEpoch,pulseControl;
static atomic_flag pulseWriter=ATOMIC_FLAG_INIT;
static _Atomic(uint64_t) balanceCommand;
void SGDJBalanceBegin(double elapsed,double span) {
    static _Atomic(unsigned) serial;
    atomic_store(&balanceCommand,SGDJBalanceCommand(atomic_fetch_add(&serial,1)+1,elapsed,span));
}
void SGDJBalanceEnd(void) { atomic_store(&balanceCommand,0); }
void SGDJResetBeatWindow(void) { SGDJBalanceEnd(); atomic_fetch_add(&pulseReset,1); }
static _Atomic(unsigned) pulseSeen;
void SGDJObserveBeat(uint64_t epoch,uint64_t control,double rate,double time,
    unsigned frames,unsigned flags,unsigned channels,unsigned bytes,AudioUnitRenderActionFlags action,AudioBufferList *data) {
    static double expected,previousRate;
    static unsigned used;
    static float energy,prev;
    static SGDJMixBalance balance;
    bool split=(flags&kAudioFormatFlagIsNonInterleaved)!=0;
    unsigned stride=split?1:2;
    if (!epoch || !control || !frames || frames>32768 || !isfinite(time) || (rate!=44100 && rate!=48000) ||
        channels!=2 || bytes!=4 || !(flags&kAudioFormatFlagIsFloat) || (flags&kAudioFormatFlagIsBigEndian) ||
        !data || data->mNumberBuffers!=(split?2u:1u)) return;
    for (unsigned i=0;i<data->mNumberBuffers;i++) if (!data->mBuffers[i].mData ||
        data->mBuffers[i].mNumberChannels!=stride || data->mBuffers[i].mDataByteSize<frames*stride*sizeof(float)) return;
    if (atomic_flag_test_and_set_explicit(&pulseWriter,memory_order_acquire)) return;
    atomic_fetch_add(&pulseVersion,1);
    unsigned gen=atomic_load(&pulseReset);
    // A normal promotion changes the source epoch on an uninterrupted
    // output. Carry only its pre-mix average into the *next* command. Never
    // carry an old gain, beat phase or envelope across a source change.
    bool continuousPromotion=epoch!=pulseEpoch && gen==pulseSeen && control==pulseControl &&
        previousRate==rate && isfinite(expected) && fabs(time-expected)<=.5;
    bool fresh=gen!=pulseSeen || epoch!=pulseEpoch || control!=pulseControl || rate!=previousRate;
    bool gap=!fresh && (fabs(time-expected)>.5 || (action&kAudioUnitRenderAction_PostRenderError));
    if (fresh || gap) {
        if (fresh) { pulseSilent=0; pulseGaps=0; } else ++pulseGaps;
        pulseCount=0; used=0; energy=prev=0;
        pulseSeen=gen; pulseEpoch=epoch; pulseControl=control; previousRate=rate;
    }
    expected=time+frames;
    bool silence=(action&(kAudioUnitRenderAction_PostRenderError|kAudioUnitRenderAction_OutputIsSilence))!=0;
    if (silence) ++pulseSilent;
    float *l=data->mBuffers[0].mData,*r=split?data->mBuffers[1].mData:l+1;
    uint64_t command=atomic_load(&balanceCommand);
    if (fresh || gap || silence) {
        bool retain=continuousPromotion && !silence && !gap && !command && !balance.reference;
        balance=(SGDJMixBalance){.seen=command,.gain=1.,
            .history=retain ? balance.history : 0.,.average=retain ? balance.average : 0.};
    }
    double power=0.; unsigned measured=0;
    unsigned size=(unsigned)(rate/100);
    for (unsigned i=0;i<frames;i++) {
        if (!silence && !(used&3)) {
            float a=l[i*stride],b=r[i*stride];
            energy+=fabsf(a)+fabsf(b);
            power+=a*a+b*b;
            ++measured;
        }
        if (++used==size) {
            float level=isfinite(energy)?energy/size:0.f;
            unsigned index=pulseCount;
            atomic_store_explicit(&pulse[index%pulseBins],fmaxf(0.f,level-prev),memory_order_relaxed);
            prev=level; pulseCount=index+1; used=0; energy=0;
        }
    }
    if (measured && !silence) {
        double before=balance.gain;
        double after=SGDJBalanceStep(&balance,command,power/(2.*measured),frames/rate);
        if (isfinite(power) && (before>1. || after>1.)) {
            float delta=(float)((after-before)/frames),extra=(float)(before-1.);
            for (unsigned i=0;i<frames;i++) {
                unsigned j=i*stride;
                extra+=delta;
                float scale=SGDJBalanceScale(l[j],r[j],extra);
                l[j]*=scale; r[j]*=scale;
            }
        }
    }
    pulseRemainder=used;
    pulseEnd=expected;
    pulseRate=(unsigned)rate;
    atomic_fetch_add(&pulseVersion,1);
    atomic_flag_clear_explicit(&pulseWriter,memory_order_release);
}
SGDJBeatEstimate SGDJReadBeat(uint64_t epoch,uint64_t control) {
    SGDJBeatEstimate none={0};
    unsigned version=pulseVersion;
    if ((version&1) || pulseReset!=pulseSeen || epoch!=pulseEpoch || control!=pulseControl) return none;
    unsigned count=pulseCount,n=count>pulseBins?pulseBins:count;
    float x[pulseBins];
    for (unsigned i=0;i<n;i++) x[i]=atomic_load_explicit(&pulse[(count-n+i)%pulseBins],memory_order_relaxed);
    SGDJBeatEstimate result={0,0,0,pulseGaps,pulseSilent,n};
    if (version!=pulseVersion || pulseReset!=pulseSeen) return none;
    if (n<250) return result;
    double top=0; unsigned lag=0;
    for (unsigned k=30;k<=94 && k*4<=n;k++) {
        double xx=0,yy=0,xy=0;
        for (unsigned i=k;i<n;i++) {
            double a=x[i],b=x[i-k]; xx+=a*a; yy+=b*b; xy+=a*b;
        }
        if (xx<.00001 || yy<.00001) continue;
        double score=xy/sqrt(xx*yy);
        if (score>top+.008) { top=score; lag=k; }
    }
    if (!lag || top<.42) return result;
    double peak=0,total=0; unsigned phase=0;
    for (unsigned i=0;i<lag;i++) {
        double sum=0;
        for (unsigned j=i;j<n;j+=lag) sum+=x[j];
        total+=sum;
        if (sum>peak) { peak=sum; phase=i; }
    }
    if (peak*lag<3.5*total) return result;
    result.period=lag*.01; result.next=((phase+lag-n%lag)%lag)*.01; result.confidence=top;
    return result;
}

// A single bounded phrase on the final stereo bus. Never feed processed
// samples back into the capture or change the duration of the source.
SGDJAccentPlan SGDJAccentSchedule(SGDJAccent kind, double beat, double elapsed, double span) {
    SGDJAccentPlan dry={0};
    if (!isfinite(elapsed) || !isfinite(span) || elapsed<0 || span>60 || span-elapsed<.8) return dry;
    bool grid=isfinite(beat) && beat>=.30 && beat<=.94;
    double left=span-elapsed-.08;
    if (kind>SGDJAccentCount && kind<SGDJRenderModeCount) {
        double period=grid ? beat : .46;
        unsigned count=kind==SGDJLayerLong ? 17 : kind==SGDJLayer ? 9 :
            kind==SGDJTwinDrop || kind==SGDJBridge ? 7 : 5;
        while (count>4 && count*period>left) --count;
        if (count*period>left) return dry;
        double at=fmax(elapsed,fmin(span-.08-count*period,span*.5-.5*(count+1)*period));
        if (grid && ceil(at/period)*period+count*period<=span-.08) at=ceil(at/period)*period;
        return (SGDJAccentPlan){kind,at-elapsed,period,count};
    }
    if (kind>=SGDJRoll && kind<SGDJAccentCount) {
        bool rhythmic=kind==SGDJRoll || kind==SGDJFake || kind==SGDJGate ||
            kind==SGDJReverse || kind==SGDJPanning;
        if (!grid && rhythmic) return dry;
        double period=grid ? beat : .42;
        unsigned count=(kind==SGDJTape || kind==SGDJSpin || kind==SGDJReverse) ? 3 : 5;
        double first=grid ? ceil(elapsed/period)*period : elapsed;
        double center=grid ? round(span/(8.*period))*4.*period : span*.5;
        while (count>3 && first+count*period>span-.08) --count;
        if (first+count*period>span-.08) return dry;
        double last=grid ? floor((span-.08)/period)*period : span-.08;
        double at=fmax(first,fmin(center,last)-count*period);
        return (SGDJAccentPlan){kind,fmax(0.,at-elapsed),period,count};
    }
    if (kind==SGDJDrop && grid) {
        // Land the break on a downbeat close to the crossover. Reserve one
        // complete capture beat and three beats of progressively shorter cuts.
        double end=floor((span-.08)/(4*beat))*4*beat;
        double target=fmax(ceil((elapsed+4*beat)/(4*beat)),round(span/(8*beat)))*4*beat;
        end=fmin(end,target);
        if (end>=elapsed+4*beat) return (SGDJAccentPlan){kind,fmax(0.,end-4*beat-elapsed),beat,4};
        // A short blend can fit a full roll even when its last bar ends at solo.
        double start=ceil(elapsed/beat)*beat;
        if (start+4*beat<=span-.08) return (SGDJAccentPlan){kind,start-elapsed,beat,4};
    }
    if (kind==SGDJEcho) {
        double delay=grid ? beat*.75 : .34;
        double wait=grid ? fmax(0.,ceil(elapsed/beat)*beat-elapsed) : 0.;
        if (left-wait<3*delay) return dry;
        unsigned cycles=(unsigned)fmin(6.,floor((left-wait)/delay));
        if (cycles>=3)
            return (SGDJAccentPlan){kind,wait,delay,cycles};
    }
    return dry;
}

static _Atomic(uint64_t) request, counter, outputKey, epochKey, controlKey;
static _Atomic(unsigned) mode, cycles, wet, changed, bassFrames;
static _Atomic(double) delay, waitTime, phaseTolerance, rollBassTime;
static _Atomic(uint64_t) rollConfirmation, rollCapturedSerial;
static _Atomic(double) confirmedRollSeconds;
static _Atomic(float) depth, centerProtection;
static atomic_flag owner=ATOMIC_FLAG_INIT;
typedef struct {
    double b, a1, a2, z1, z2;
} RollFilter;
typedef struct {
    RollFilter high, low[2], inputHigh[2], inputLow[2];
    double captured, live, signal;
    unsigned frames, at, release, processed, quiet;
    float gain, pole;
} RollBass;
// Render-thread state only. A fresh serial overwrites the entire slice before reading it.
typedef struct {
    uint64_t serial;
    double rate, next, tolerance;
    SGDJAccent kind;
    unsigned at, start, period, end, edge, differences;
    float depth, memory[2], hp, lp, low[2], high[2], sample[2][48000];
    float protect, deltaBass, deltaMid;
    RollBass bass;
    // Four disjoint delay lines per channel occupy the end of the
    // existing dry beat. A new capture overwrites every cell before use.
    unsigned roomHead[2][4], roomOffset[2][5];
    float roomLow[2][4];
} AccentState;
static AccentState fx;
void SGDJAccentStop(void) { atomic_store(&request,0); }
bool SGDJAccentArmed(void) { return atomic_load_explicit(&request,memory_order_relaxed)!=0; }
uint64_t SGDJAccentRequestID(void) { return atomic_load(&request); }
bool SGDJAccentCancelIfStillDry(uint64_t expectedID) {
    // Avoid contending with render for stale requests or an audible effect.
    if (!expectedID || atomic_load(&request)!=expectedID || atomic_load(&mode)==SGDJAccentCount ||
        atomic_load(&wet) || atomic_load(&changed)) return false;
    if (atomic_flag_test_and_set_explicit(&owner,memory_order_acquire)) return false;
    // A render may have finished between the fast checks and ownership.
    // It publishes both counters before releasing owner. Never wait for it.
    bool cancelled=atomic_load(&mode)!=SGDJAccentCount && !atomic_load(&wet) &&
        !atomic_load(&changed) && atomic_compare_exchange_strong(&request,&expectedID,0);
    atomic_flag_clear_explicit(&owner,memory_order_release);
    return cancelled;
}
unsigned SGDJAccentChangedFrames(void) { return atomic_load(&changed); }
unsigned SGDJAccentWetFrames(void) { return atomic_load(&wet); }
unsigned SGDJAccentRollBassFrames(void) { return atomic_load(&bassFrames); }
static double boundedRollBass(double seconds, double period) {
    return period>=.30 && isfinite(seconds) && seconds>=.15 ? fmin(1.,fmin(2.*period,seconds)) : 0.;
}
bool SGDJAccentConfirmRollBass(uint64_t expectedID,AudioUnit unit,uint64_t epoch,uint64_t control,
                              double tailSeconds) {
    // Single control-thread publisher. Never take the render lock and never
    // cancel, restart or move an existing effect to accommodate late evidence.
    if (!expectedID || atomic_load(&request)!=expectedID || atomic_load(&rollConfirmation)==expectedID ||
        atomic_load(&rollCapturedSerial)==expectedID ||
        (uintptr_t)unit!=atomic_load(&outputKey) || epoch!=atomic_load(&epochKey) ||
        control!=atomic_load(&controlKey) || atomic_load(&mode)!=SGDJRoll || atomic_load(&cycles)!=5 ||
        atomic_load(&phaseTolerance)!=0. || atomic_load(&rollBassTime)>0. || atomic_load(&wet)) return false;
    double seconds=boundedRollBass(tailSeconds,atomic_load(&delay));
    if (!seconds) return false;
    atomic_store(&confirmedRollSeconds,seconds);
    atomic_store_explicit(&rollConfirmation,expectedID,memory_order_release);
    return atomic_load(&request)==expectedID;
}
void SGDJAccentStart(AudioUnit unit, uint64_t epoch, uint64_t control, SGDJAccentPlan p) {
    SGDJAccentStartIntensity(unit,epoch,control,p,1.f);
}
static bool validPlan(SGDJAccentPlan p) {
    return p.period>=.20 && p.period<=.94 && p.wait>=0 && p.wait<=60 &&
        ((p.kind==SGDJDrop && p.cycles==4) || (p.kind==SGDJEcho && p.cycles>=3 && p.cycles<=6) ||
        (p.kind>=SGDJRoll && p.kind<SGDJAccentCount && p.cycles>=3 && p.cycles<=5) ||
        (p.kind>SGDJAccentCount && p.kind<SGDJRenderModeCount && p.cycles>=4 && p.cycles<=17));
}
void SGDJAccentStartIntensity(AudioUnit unit,uint64_t epoch,uint64_t control,SGDJAccentPlan p,float intensity) {
    SGDJAccentStartProtected(unit,epoch,control,p,intensity,0.f);
}
void SGDJAccentStartProtected(AudioUnit unit,uint64_t epoch,uint64_t control,SGDJAccentPlan p,
                            float intensity,float protection) {
    SGDJAccentStartOnPulse(unit,epoch,control,p,intensity,protection,0.);
}
void SGDJAccentStartOnPulse(AudioUnit unit,uint64_t epoch,uint64_t control,SGDJAccentPlan p,
                            float intensity,float protection,double tolerance) {
    SGDJAccentStartOnPulseWithRollBass(unit,epoch,control,p,intensity,protection,tolerance,0.);
}
void SGDJAccentStartOnPulseWithRollBass(AudioUnit unit,uint64_t epoch,uint64_t control,SGDJAccentPlan p,
                                       float intensity,float protection,double tolerance,double tailSeconds) {
    SGDJAccentStop();
    atomic_store(&wet,0); atomic_store(&changed,0); atomic_store(&bassFrames,0);
    if (!unit || !epoch || !control || !validPlan(p) || !(intensity>0 && intensity<=1) ||
        !(protection>=0 && protection<=1)) return;
    atomic_store(&depth,intensity);
    atomic_store(&centerProtection,protection);
    bool fullRoll=p.kind==SGDJRoll && p.cycles==5 && p.period>=.30 && tolerance==0.;
    atomic_store(&rollBassTime,fullRoll ? boundedRollBass(tailSeconds,p.period) : 0.);
    bool rhythmic=p.kind==SGDJRoll || p.kind==SGDJDrop || p.kind==SGDJGate || p.kind==SGDJReverse ||
        p.kind==SGDJPanning || p.kind==SGDJDub || p.kind==SGDJFake;
    atomic_store(&phaseTolerance,rhythmic && p.wait>=3. && tolerance>0 && tolerance<=.18 ? tolerance : 0.);
    atomic_store(&outputKey,(uintptr_t)unit);
    atomic_store(&epochKey,epoch);
    atomic_store(&controlKey,control);
    atomic_store(&mode,p.kind);
    atomic_store(&cycles,p.cycles);
    atomic_store(&delay,p.period);
    atomic_store(&waitTime,p.wait);
    atomic_store(&request,atomic_fetch_add(&counter,1)+1);
}

// The reference is the user's local outgoing recording. Never replace the
// output unless independent windows correlate to the same recording clock.
enum { probeSize=6144, maxStemFrames=44100*35 };
static struct {
    float stereo[2*maxStemFrames], probe[probeSize];
    unsigned frames, filled;
    uint64_t token, serial;
    double elapsed, rate, offset;
    float level;
    bool ready;
    unsigned fadeStart;
} stem;
uint64_t SGDJStemStage(const float *stereo,unsigned frames) {
    if (!stereo || frames>maxStemFrames || frames<44100 || atomic_flag_test_and_set_explicit(&owner,memory_order_acquire)) return 0;
    uint64_t token=0;
    if (!atomic_load(&request)) {
        memcpy(stem.stereo,stereo,frames*2*sizeof(float));
        stem.token=token=atomic_fetch_add(&counter,1)+1;
        stem.frames=frames;
    }
    atomic_flag_clear_explicit(&owner,memory_order_release);
    return token;
}
bool SGDJStemStart(uint64_t token,AudioUnit unit,uint64_t epoch,uint64_t control,double elapsed) {
    if (!token || !unit || !epoch || !control || !(elapsed>=0 && elapsed<2.) ||
        atomic_flag_test_and_set_explicit(&owner,memory_order_acquire)) return false;
    bool ok=stem.token==token && !atomic_load(&request);
    if (ok) {
        stem.filled=0; stem.ready=false; stem.elapsed=elapsed;
        stem.serial=atomic_fetch_add(&counter,1)+1;
        atomic_store(&wet,0); atomic_store(&changed,0); atomic_store(&bassFrames,0);
        atomic_store(&outputKey,(uintptr_t)unit);
        atomic_store(&epochKey,epoch);
        atomic_store(&controlKey,control);
        atomic_store(&mode,SGDJAccentCount);
        atomic_store(&request,stem.serial);
    }
    atomic_flag_clear_explicit(&owner,memory_order_release);
    return ok;
}
static double similarity(const float *a,const float *b,int start,int end,int step,double *gain) {
    double xy=0,xx=0,yy=0;
    for (int j=start;j<end;j+=step) {
        xy+=a[j]*b[j]; xx+=a[j]*a[j]; yy+=b[j]*b[j];
    }
    if (!(xx>.00001 && yy>.00001)) return -1;
    *gain=sqrt(xx/yy);
    return xy/sqrt(xx*yy);
}
int SGDJStemAlign(uint64_t token,const float *ref,unsigned frames) {
    if (!token || !ref || frames<probeSize) return -1;
    if (atomic_flag_test_and_set_explicit(&owner,memory_order_acquire)) return 0;
    bool valid=stem.token==token && stem.serial==atomic_load(&request) && stem.frames==frames;
    bool full=valid && stem.filled==probeSize;
    float probe[probeSize], mono[probeSize];
    double rate=stem.rate,elapsed=stem.elapsed;
    uint64_t serial=stem.serial;
    if (full) memcpy(probe,stem.probe,sizeof(probe));
    atomic_flag_clear_explicit(&owner,memory_order_release);
    if (!full) return valid ? 0 : -1;
    int count=(int)((probeSize-2)*44100./rate);
    for (int j=0;j<count;j++) {
        double at=j*rate/44100.; int k=(int)at;
        mono[j]=probe[k]+(probe[k+1]-probe[k])*(at-k);
    }
    int from=(int)fmax(0.,(elapsed-.4)*44100.),to=(int)fmin(frames-count,(elapsed+.4)*44100.);
    double top=.4,gain=0;
    int best=-1;
    for (int i=from;i<=to;i+=2) {
        double score=similarity(mono,ref+i,0,count/2,15,&gain);
        if (score>top) { top=score; best=i; }
    }
    if (best<0) return -1;
    int candidate=best;
    for (int j=candidate-2;j<=candidate+2;j++) if (j>=from && j<=to) {
        double score=similarity(mono,ref+j,0,count/2,2,&gain);
        if (score>top) { top=score; best=j; }
    }
    if (top<.72 || similarity(mono,ref+best,count/2,count,1,&gain)<.68 || !(gain>.32 && gain<2.5)) return -1;
    if (atomic_flag_test_and_set_explicit(&owner,memory_order_acquire)) return 0;
    bool commit=stem.token==token && serial==atomic_load(&request) && fx.at<rate;
    if (commit) {
        stem.offset=best; stem.level=(float)gain; stem.fadeStart=fx.at; stem.ready=true;
    }
    atomic_flag_clear_explicit(&owner,memory_order_release);
    return commit ? 1 : -1;
}

static inline float unitRange(float x) { return fminf(1.f,fmaxf(0.f,x)); }
static inline float smoothEdge(float v) {
    float x=unitRange(v);
    return x*x*(3.f-2.f*x);
}
static inline float limit(float x) { return fminf(1.f,fmaxf(-1.f,x)); }
static inline float tap(const float *buffer, unsigned pos, unsigned delayFrames, unsigned size) {
    return buffer[(pos+size-delayFrames)%size];
}
static inline float readSlice(const float *buffer, float phase, unsigned size) {
    float at=unitRange(phase)*(size-1);
    unsigned j=(unsigned)at;
    return buffer[j]+(buffer[j+(j<size-1)]-buffer[j])*(at-j);
}
static inline float rollSample(const float *ring,unsigned period,unsigned cycle,unsigned pos,unsigned edge) {
    unsigned div=cycle>4 ? 8 : 1u<<(cycle-1);
    unsigned index=((pos*div)%period)/div;
    float sample=ring[index];
    if (cycle==1 || index>=edge) return sample;

    // Crossfade the two captured slices without reopening the live input.
    // Use the actual preceding length: fractional subdivisions can differ
    // by one frame, and the previous beat used half as many slices.
    unsigned boundary=pos-index;
    unsigned length=boundary ? 1+(((boundary-1)*div)%period)/div : period/(cycle>4 ? div : div/2);
    // Only the first repeat used the entire beat. Reflect its last 5 ms
    // instead of reaching beyond the captured audio into the next line.
    float tail=ring[length==period ? period-1-index : length+index];
    return tail+smoothEdge((float)index/edge)*(sample-tail);
}
// Two-pole Butterworth sections. Double precision keeps the low cutoffs
// stable at either output rate. The coefficients are set once per request.
static RollFilter rollFilter(double rate,double hz,double damping,bool high) {
    double k=tan(M_PI*hz/rate),norm=1./(1.+damping*k+k*k);
    return (RollFilter){.b=(high ? 1. : k*k)*norm,.a1=2.*(k*k-1.)*norm,.a2=(1.-damping*k+k*k)*norm};
}
static inline double rollFilterStep(RollFilter *f,double x,double sign) {
    double v=x*f->b,y=v+f->z1;
    f->z1=sign*v-f->a1*y+f->z2;
    f->z2=v-f->a2*y;
    return y;
}
static void prepareRollBass(AccentState *s,double seconds) {
    RollBass *b=&s->bass;
    *b=(RollBass){.frames=(unsigned)floor(seconds*s->rate),.pole=1.f/(3*s->edge)};
    b->high=rollFilter(s->rate,32.,M_SQRT2,true);
    b->low[0]=rollFilter(s->rate,86.,1.847759065,false);
    b->low[1]=rollFilter(s->rate,86.,.765366865,false);
    for (unsigned c=0;c<2;c++) {
        b->inputHigh[c]=b->high;
        b->inputLow[c]=rollFilter(s->rate,142.,M_SQRT2,false);
    }
}
// Continue the last eighth-beat subdivision on its exact sample clock.
// Only the mono 32–86 Hz component is allowed to leave this path.
static inline float rollBassTone(AccentState *s,unsigned pos) {
    RollBass *b=&s->bass;
    double mid=.5*(rollSample(s->sample[0],s->period,5,pos,s->edge)+
                   rollSample(s->sample[1],s->period,5,pos,s->edge));
    double v=rollFilterStep(&b->high,mid,-2.);
    return (float)rollFilterStep(&b->low[1],rollFilterStep(&b->low[0],v,2.),2.);
}
static bool continueRollBass(AccentState *s,float *l,float *r,unsigned frames,unsigned stride) {
    RollBass *b=&s->bass;
    unsigned probe=6*s->edge;
    for (unsigned i=0;i<frames && b->at<b->frames;i++,b->at++,l+=stride,r+=stride) {
        float a=*l,v=*r;
        if (!isfinite(a) || !isfinite(v)) return false;
        // A silent buffer or a silent part of one ends the carry. Distinguish
        // a short run of digital silence from an ordinary zero crossing.
        if (fabsf(a)+fabsf(v)<.001f) {
            unsigned j=1;
            while (j<8 && i+j<frames && fabsf(l[j*stride])+fabsf(r[j*stride])<.001f) ++j;
            if (j+b->quiet>=8 || (j==frames && a==0.f && v==0.f)) return false;
            ++b->quiet;
        } else b->quiet=0;
        double x=rollFilterStep(&b->inputLow[0],rollFilterStep(&b->inputHigh[0],a,-2.),2.);
        double y=rollFilterStep(&b->inputLow[1],rollFilterStep(&b->inputHigh[1],v,-2.),2.);
        b->live+=b->pole*(.5*(x*x+y*y)-b->live);
        b->signal+=b->pole*(.5*(a*a+v*v)-b->signal);
        float tone=rollBassTone(s,b->at%s->period);
        if (b->at<probe) continue;
        if (b->at==probe) {
            // Admit once, never chase the level up and down or recover
            // after a real bass attack. Require music and a useful capture.
            double ref=sqrt(b->captured/s->period);
            if (!(isfinite(ref) && ref>.040 && b->signal>.00010 && b->live<.0014 && b->live<.42*ref*ref))
                return false;
            b->gain=s->depth*fmin(.74,fmin(.058,.85*sqrt(b->signal))/ref);
        }
        if (!b->release && (b->live>.0032 || fabs(x)>.125 || fabs(y)>.125 || b->signal<.00005))
            b->release=b->at+s->edge;
        unsigned until=b->frames-b->at-1;
        float gain=b->gain*(1.f-.12f*b->at/b->frames)*smoothEdge((float)(b->at-probe)/(4*s->edge))*
            smoothEdge((float)until/(16*s->edge));
        if (b->release) {
            if (b->at>=b->release) return false;
            gain*=smoothEdge((float)(b->release-b->at)/s->edge);
        }
        float add=tone*gain;
        float room=fmaxf(0.f,.985f-fmaxf(fabsf(a),fabsf(v)));
        add=fmaxf(-room,fminf(room,add));
        *l=a+add; *r=v+add;
        ++b->processed;
    }
    return b->at<b->frames;
}
// These arrangements work on the stereo bus and never claim to have
// isolated stems. One beat is captured into the existing fixed buffer.
// A, B and their EQ envelopes continue on Spotify's own source clocks.
static inline float arrangementSample(AccentState *s, unsigned c, float in, float center,
    unsigned pos, unsigned cycle, float u, float beat, float edge) {
    float low=s->low[c], body=in-low;
    float side=in-center;
    float mid=.5f*(s->high[0]+s->high[1]);
    float seam=smoothEdge(fminf(pos,s->period-1-pos)*edge*.45f);
    float captured=s->sample[c][pos]*seam;
    float lift=smoothEdge(u*5.f)*smoothEdge((1.f-u)*5.f);
    switch (s->kind) {
        case SGDJBassExchange: {
            // Empty the sub band progressively, then return it on one beat.
            float amount=smoothEdge(u*2.05f)*(1.f-smoothEdge((u-.49f)*40.f));
            float bump=smoothEdge((u-.50f)*18.f)*(1.f-smoothEdge((u-.57f)*5.f));
            return body+low*(1.f-.96f*amount+.18f*bump);
        }
        case SGDJPhraseLift: {
            float answer=(cycle==2 ? .23f : cycle==3 ? .12f : 0.f)*captured;
            return in+lift*(.20f*mid-.48f*low-.30f*side+answer);
        }
        case SGDJLayer:
        case SGDJLayerLong: {
            // A subdued repeating backing under the moving vocal band.
            float groove=(cycle&1) ? .68f : .45f;
            if (s->kind==SGDJLayerLong) groove*=.78f+.22f*smoothEdge(beat*3.f);
            return in+lift*(groove*captured-.42f*low-.17f*side+.075f*mid);
        }
        case SGDJTwinDrop: {
            // Split two impacts with a short bass break. Never mute the words.
            float pump=smoothEdge(beat*46.f)*(1.f-smoothEdge((beat-.16f)*2.8f));
            float hit=(cycle==3 || cycle==5) ? pump : 0.f;
            float before=(cycle==2 || cycle==4) ?
                smoothEdge(beat*2.8f)*smoothEdge((1.f-beat)*40.f) : 0.f;
            float roll=smoothEdge(beat*22.f)*smoothEdge((1.f-beat)*22.f);
            // Two short pickups from the captured downbeat lead into
            // separate bass returns. Edges stay dry at the slice boundary.
            unsigned tick=pos%(s->period/2);
            float cut=smoothEdge(fminf(tick,(s->period/2-1)-tick)*edge);
            float pickup=before*roll*cut*s->sample[c][tick];
            return in+lift*(hit*(1.03f*captured+.32f*low)+.45f*pickup-before*(.96f*low+.39f*body));
        }
        case SGDJHookAnswer: {
            float reply=(cycle==2 || cycle==4) ? .56f : .10f;
            return in+lift*reply*(captured-.48f*mid*seam);
        }
        case SGDJBridge:
            // Center focus is deliberately not labelled as isolated vocals.
            return in+lift*(.84f*mid-.80f*in+.12f*body);
        default: return in;
    }
}
// An average of four delay taps loses most of its energy on every
// pass. Reflect the four lines about their mean instead, then apply
// a controlled decay. Short, unequal delays diffuse a held note rather
// than repeating an intelligible word over the incoming singer.
static inline float roomSample(AccentState *s,unsigned c,float in,float u) {
    float *ring=s->sample[c], *low=s->roomLow[c];
    unsigned *head=s->roomHead[c], *offset=s->roomOffset[c];
    float total=0.;
    for (unsigned i=0;i<4;i++) {
        low[i]+=.74f*(ring[head[i]]-low[i]);
        total+=low[i];
    }
    float send=(in-s->low[c])*.25f*(1.f-smoothEdge(2.8f*u));
    float half=.5f*total;
    for (unsigned i=0;i<4;i++) {
        ring[head[i]]=limit(.915f*(half-low[i])+((i&1) ? -send : send));
        if (++head[i]==offset[i+1]) head[i]=offset[i];
    }
    float room=.5f*(low[0]-low[1]+low[2]-low[3]);
    float behind=smoothEdge((1.f-u)*3.5f);
    return in*(1.f-.27f*behind)+.94f*room*behind;
}

static void process(AccentState *state,float *l,float *r,unsigned frames,unsigned stride) {
    // The dry wait has no filter or capture history. Skip it in one step,
    // including only the prefix when the capture starts inside this buffer.
    if (state->at<state->start) {
        unsigned wait=state->start-state->at;
        if (wait>=frames) { state->at+=frames; return; }
        state->at+=wait;
        l+=wait*stride; r+=wait*stride;
        frames-=wait;
    }
    const unsigned period=state->period;
    const float hp=state->hp, lp=state->lp;
    const float edge=1.f/state->edge;
    for (unsigned i=0; i<frames && state->at<state->end; ++i,++state->at,l+=stride,r+=stride) {
        unsigned n=state->at-state->start;
        float dry[2]={*l,*r};
        for (unsigned c=0;c<2;++c) {
            state->low[c]+=hp*(dry[c]-state->low[c]);
            if (n<period || state->kind>SGDJAccentCount)
                state->high[c]+=lp*(dry[c]-state->low[c]-state->high[c]);
            if (n<period) {
                state->sample[c][n]=state->kind==SGDJEcho ? state->high[c] :
                    (state->kind==SGDJDrop || state->kind==SGDJReverb) ? dry[c]-state->low[c] : dry[c];
            }
        }
        if (n<period) {
            if (state->kind>SGDJAccentCount) {
                float mid=.5f*(state->high[0]+state->high[1]);
                for (unsigned c=0;c<2;c++) {
                    float side=.5f*(dry[c]-dry[1-c]);
                    state->sample[c][n]=state->kind==SGDJHookAnswer || state->kind==SGDJPhraseLift ?
                        mid : state->low[c]+.42f*side;
                }
            }
            continue;
        }
        unsigned cycle=n/period, pos=n%period;
        if (state->bass.frames && cycle==4) {
            float tone=rollBassTone(state,pos);
            state->bass.captured+=tone*tone;
        }
        if (state->kind==SGDJEcho) {
            static const float taps[]={0,.63f,.43f,.285f,.175f,.09f};
            float taper=unitRange(fminf(pos,period-1-pos)*edge);
            float echo=(state->sample[0][pos]+state->sample[1][pos])*.5f*taps[cycle]*taper;
            float keep=1.f-.32f*taps[cycle]*taper;
            *l=limit(*l*keep+echo*(cycle&1 ? 1.f : .42f));
            *r=limit(*r*keep+echo*(cycle&1 ? .42f : 1.f));
        } else if (state->kind==SGDJDrop) {
            unsigned subdivision=1u<<(cycle-1);
            unsigned part=(pos*subdivision)%period;
            float taper=unitRange(fminf(part,period-1-part)*edge/subdivision);
            unsigned index=part/subdivision;
            float rise=(float)(n-period)/(3*period);
            float release=unitRange((state->end-1-state->at)*edge*.5f);
            float duck=unitRange((rise-.86f)*22.f)*.84f;
            float mix=(.35f+.43f*rise)*taper;
            float cut=unitRange(rise*2.f);
            for (unsigned c=0;c<2;++c) {
                float filtered=dry[c]-cut*state->low[c];
                float roll=(filtered*(1.f-mix)+mix*state->sample[c][index])*(1.f-duck);
                float out=dry[c]+release*(roll-dry[c]);
                *(c?r:l)=limit(out);
            }
        } else {
            float beat=(float)pos/period;
            float u=(float)(n-period)/(state->end-state->start-period);
            float fade=smoothEdge(fminf(n-period,state->end-1-state->at)*edge*.25f);
            for (unsigned c=0;c<2;++c) {
                float *ring=state->sample[c], in=dry[c], out=in;
                if (state->kind>SGDJAccentCount)
                    out=arrangementSample(state,c,in,.5f*(dry[0]+dry[1]),pos,cycle,u,beat,edge);
                else switch (state->kind) {
                    case SGDJRoll: {
                        float slice=rollSample(ring,period,cycle,pos,state->edge);
                        out=in+.74f*(slice-in);
                        break;
                    }
                    case SGDJTape: case SGDJSpin: {
                        // A single pass through the capture. The read head decelerates
                        // forward (tape) or accelerates in reverse (backspin).
                        float phase=state->kind==SGDJTape ? u*(2.f-u) : 1.f-u*u;
                        float brake=unitRange(6.f*u);
                        out=in*(1.f-brake)+readSlice(ring,phase,period)*brake*unitRange(4.f*(1.f-u));
                        break;
                    }
                    case SGDJReverse:
                        out=in+.78f*(ring[period-1-pos]-in)*smoothEdge(fminf(pos,period-1-pos)*edge*.55f);
                        break;
                    case SGDJFake: {
                        float cut=unitRange((u-.52f)*13.f);
                        out=(in-.95f*unitRange(3.f*u)*state->low[c])*(1.f-.96f*cut);
                        break;
                    }
                    case SGDJHighPass: case SGDJLowPass: {
                        float a=state->kind==SGDJHighPass ? .004f+.28f*u*u : .009f+.73f*(1.f-u)*(1.f-u);
                        state->memory[c]+=a*(in-state->memory[c]);
                        out=state->kind==SGDJHighPass ? (in-state->memory[c])*1.12f : state->memory[c];
                        break;
                    }
                    case SGDJGate: {
                        float phase=beat*(cycle<=2?2.f:4.f);
                        phase-=floorf(phase);
                        float gate=smoothEdge(phase*9.f)*smoothEdge((.65f-phase)*9.f);
                        out=in*(.32f+.68f*gate);
                        break;
                    }
                    case SGDJPanning: {
                        // Center at both ends of every beat. Flipping a
                        // nonzero pan at the seam produced a full-scale step
                        // in opposite directions on the two channels.
                        float pan=smoothEdge(2.f*fminf(beat,1.f-beat));
                        if (cycle&1) pan=-pan;
                        out=in*sqrtf(1.f+(c?-.86f:.86f)*pan);
                        break;
                    }
                    case SGDJDub: {
                        float e=tap(ring,pos,(period*(c?3:2))/4,period);
                        state->memory[c]+=.3f*(e-state->memory[c]);
                        ring[pos]=limit(.78f*(in-state->low[c])+.58f*state->memory[c]);
                        out=.62f*in+.82f*state->memory[c];
                        break;
                    }
                    case SGDJReverb:
                        out=roomSample(state,c,in,u);
                        break;
                    case SGDJFlange: {
                        float sweep=1.f-fabsf(u*2.f-1.f);
                        float lag=6.f+(c?194.f:157.f)*sweep*sweep;
                        unsigned k=(unsigned)lag;
                        float a=tap(ring,pos,k,period), b=tap(ring,pos,k+1,period);
                        float shifted=a+(lag-k)*(b-a);
                        ring[pos]=limit(.75f*in+.4f*shifted);
                        out=.58f*in+.6f*shifted;
                        break;
                    }
                    default: break;
                }
                *(c?r:l)=limit(in+fade*(out-in));
            }
        }
        *l=dry[0]+state->depth*(*l-dry[0]);
        *r=dry[1]+state->depth*(*r-dry[1]);
        if (state->protect>0.f) {
            // Return a fraction of only the center-band difference. The
            // stereo sides, sub-bass and attack keep the rhythmic edit.
            // Never assume that a centered sound is an isolated singer.
            float change=.5f*((dry[0]-*l)+(dry[1]-*r));
            state->deltaBass+=hp*(change-state->deltaBass);
            state->deltaMid+=lp*(change-state->deltaBass-state->deltaMid);
            float taper=smoothEdge(fminf(n-period,state->end-state->at-1)*edge);
            float restore=state->deltaMid*state->protect*taper;
            float ceiling=fmaxf(.985f,fmaxf(fabsf(*l),fabsf(*r)));
            restore=fmaxf(-ceiling-fminf(*l,*r),fminf(ceiling-fmaxf(*l,*r),restore));
            *l+=restore; *r+=restore;
        }
        if (fabsf(*l-dry[0])+fabsf(*r-dry[1])>.002f) ++state->differences;
    }
}

static void configure(AccentState *state,double rate,SGDJAccentPlan p,float intensity) {
    state->kind=p.kind;
    state->depth=intensity;
    state->memory[0]=state->memory[1]=0;
    state->deltaBass=state->deltaMid=state->protect=0;
    state->hp=rate==44100 ? .02393f : .02201f;
    state->lp=rate==44100 ? .49534f : .46651f;
    state->start=(unsigned)llround(rate*p.wait);
    state->period=(unsigned)llround(rate*p.period);
    state->edge=(unsigned)llround(rate*.005);
    state->end=state->start+state->period*p.cycles;
    if (p.kind==SGDJReverb) {
        // Total length is below the minimum 200 ms beat at both rates.
        // Skew the stereo reflections without changing the dry path.
        static const unsigned taps[2][4]={{1423,1723,2237,2671},{1543,1867,2423,2909}};
        static const unsigned skew[4]={17,29,53,37};
        for (unsigned c=0;c<2;c++) {
            unsigned *offset=state->roomOffset[c];
            offset[4]=state->period;
            for (int i=3;i>=0;i--) {
                offset[i]=offset[i+1]-taps[rate==48000][i]-c*skew[i];
                state->roomHead[c][i]=offset[i];
                state->roomLow[c][i]=0.f;
            }
        }
    }
    state->high[0]=state->high[1]=state->low[0]=state->low[1]=0;
}
bool SGDJAccentPreview(float *stereo,unsigned frames,double rate,SGDJAccentPlan p,float intensity) {
    if (!stereo || (rate!=44100 && rate!=48000) || !validPlan(p) || !(intensity>0 && intensity<=1)) return false;
    AccentState *instance=calloc(1,sizeof(*instance));
    if (!instance) return false;
    configure(instance,rate,p,intensity);
    bool fits=frames>=instance->end;
    if (fits) process(instance,stereo,stereo+1,frames,2);
    free(instance);
    return fits;
}

static void alignDryBeat(AccentState *state,uint64_t epoch,uint64_t control,double time,unsigned frames) {
    if (!state->tolerance || state->start<=state->at || state->start-state->at>state->rate*.28+frames) return;
    double tolerance=state->tolerance;
    state->tolerance=0.;
    unsigned version=pulseVersion;
    if ((version&1) || pulseReset!=pulseSeen || epoch!=pulseEpoch || control!=pulseControl ||
        state->rate!=pulseRate || pulseEnd!=time+frames || state->start-state->at<frames) return;
    unsigned count=pulseCount,n=count>pulseBins?pulseBins:count;
    if (n<200) return;
    double until=(state->start-state->at-frames+pulseRemainder)/state->rate;
    float x[pulseBins];
    for (unsigned i=0;i<n;i++)
        x[i]=atomic_load_explicit(&pulse[(count-n+i)%pulseBins],memory_order_relaxed);
    if (version!=pulseVersion || pulseReset!=pulseSeen) return;
    int bins=SGDJPhaseBins(x,n,state->period/state->rate,until,tolerance);
    int delta=bins*(int)(state->rate/100.);
    // Shift both edges before the capture begins. The audio clock, the
    // length of each repetition and every source frame remain unchanged.
    if (delta && (int)state->start+delta>=(int)state->at) {
        state->start=(unsigned)((int)state->start+delta);
        state->end=(unsigned)((int)state->end+delta);
    }
}
void SGDJAccentRender(AudioUnit unit,uint64_t epoch,uint64_t control,double rate,double time,
    unsigned frames,unsigned flags,unsigned channels,unsigned bytes,AudioUnitRenderActionFlags action,AudioBufferList *data) {
    uint64_t idNow=atomic_load(&request);
    if (!idNow || atomic_flag_test_and_set_explicit(&owner,memory_order_acquire)) return;
    bool split=(flags&kAudioFormatFlagIsNonInterleaved)!=0;
    unsigned stride=split?1:2;
    bool ok=(uintptr_t)unit==atomic_load(&outputKey) && epoch==atomic_load(&epochKey) &&
        control==atomic_load(&controlKey) && isfinite(time) && frames && frames<=32768 &&
        (rate==44100 || rate==48000) && channels==2 && bytes==4 && (flags&kAudioFormatFlagIsFloat) &&
        !(flags&kAudioFormatFlagIsBigEndian) && !(action&(kAudioUnitRenderAction_PostRenderError|kAudioUnitRenderAction_OutputIsSilence)) &&
        data && data->mNumberBuffers==(split?2u:1u);
    for (unsigned i=0;ok && i<data->mNumberBuffers;++i) {
        AudioBuffer b=data->mBuffers[i];
        ok=b.mNumberChannels==stride && b.mData && b.mDataByteSize>=frames*stride*sizeof(float);
    }
    if (ok && fx.serial!=idNow) {
        fx.serial=idNow; fx.rate=rate; fx.next=time; fx.at=0; fx.differences=0;
        fx.bass.frames=0;
        fx.kind=atomic_load(&mode);
        SGDJAccentPlan p={fx.kind,atomic_load(&waitTime),atomic_load(&delay),atomic_load(&cycles)};
        if (fx.kind==SGDJAccentCount) {
            stem.rate=rate;
            fx.end=(unsigned)(stem.frames*rate/44100.);
        } else {
            configure(&fx,rate,p,atomic_load(&depth));
            double seconds=atomic_load(&rollBassTime);
            if (p.kind==SGDJRoll && p.cycles==5 && seconds>0.) prepareRollBass(&fx,seconds);
            fx.protect=atomic_load(&centerProtection);
            fx.tolerance=atomic_load(&phaseTolerance);
        }
    }
    // A short forward clock correction can arrive while a scheduled fill
    // is still waiting (observed +3208 frames on a 48 kHz output). Advance
    // only unused wait time. Never splice two windows into a capture, move
    // a stem reference, or reconnect across a seek, format or output change.
    if (ok && fx.rate==rate && fx.kind!=SGDJAccentCount && fx.at<fx.start) {
        double jump=time-fx.next;
        if (jump>=1. && jump<=rate*.080 && fabs(jump-round(jump))<.001 &&
            round(jump)<=fx.start-fx.at) {
            fx.at+=(unsigned)round(jump);
            fx.next=time;
        }
    }
    ok=ok && fx.rate==rate && fabs(time-fx.next)<.5;
    if (ok && atomic_load(&request)==idNow) {
        float *left=data->mBuffers[0].mData;
        float *right=split ? data->mBuffers[1].mData : left+1;
        if (fx.kind==SGDJAccentCount) {
            if (!stem.ready) {
                for (unsigned i=0;i<frames && stem.filled<probeSize;i++)
                    stem.probe[stem.filled++]=.5f*(left[i*stride]+right[i*stride]);
                fx.at+=frames;
                if (fx.at>=rate) ok=false;
            } else {
                for (unsigned i=0;i<frames;i++,fx.at++) {
                    double phase=stem.offset+fx.at*(44100./rate);
                    unsigned k=(unsigned)phase;
                    if (k+1>=stem.frames) { ok=false; break; }
                    float fade=unitRange(fmin((fx.at-stem.fadeStart)/(.2*rate),(stem.frames-k-1)/13230.));
                    for (unsigned c=0;c<2;c++) {
                        const float *x=stem.stereo+2*k+c;
                        float value=limit((x[0]+(x[2]-x[0])*(phase-k))*stem.level);
                        float *y=(c?right:left)+i*stride;
                        if (!c && fabsf(fade*(value-*y))>.001f) ++fx.differences;
                        *y+=fade*(value-*y);
                    }
                }
                atomic_store(&wet,fx.at-stem.fadeStart);
            }
        } else {
            alignDryBeat(&fx,epoch,control,time,frames);
            // The two-source witness sometimes arrives seconds after the
            // player has promoted B. Latch before recording any sample.
            if (fx.kind==SGDJRoll && !fx.bass.frames && fx.at<=fx.start && fx.start-fx.at<frames) {
                atomic_store(&rollCapturedSerial,idNow);
                if (atomic_load_explicit(&rollConfirmation,memory_order_acquire)==idNow) {
                    double seconds=atomic_load(&confirmedRollSeconds);
                    if (atomic_load(&request)==idNow) prepareRollBass(&fx,seconds);
                }
            }
            unsigned before=fx.at;
            process(&fx,left,right,frames,stride);
            if (fx.at==fx.end && fx.bass.frames) {
                unsigned consumed=fx.at-before;
                if (consumed<frames &&
                    !continueRollBass(&fx,left+consumed*stride,right+consumed*stride,frames-consumed,stride))
                    fx.bass.frames=0;
                if (atomic_load(&request)==idNow) atomic_store(&bassFrames,fx.bass.processed);
            }
            if (fx.at>fx.start+fx.period && atomic_load(&request)==idNow)
                atomic_store(&wet,fx.at-fx.start-fx.period);
        }
        if (atomic_load(&request)==idNow) atomic_store(&changed,fx.differences);
        fx.next=time+frames;
    }
    if (!ok || (fx.at>=fx.end && !fx.bass.frames)) atomic_compare_exchange_strong(&request,&idNow,0);
    atomic_flag_clear_explicit(&owner,memory_order_release);
}
