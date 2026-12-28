#import "Shared/AutoMix/SGAutoDJLiveAccent.h"
#import "Shared/AutoMix/SGAutoDJTaste.h"
#include <assert.h>
#include "Shared/AutoMix/SGAutoDJAccentPhase.h"
#include "Shared/AutoMix/SGAutoDJAccentClock.h"

static AudioUnit unit=(AudioUnit)0x1234;
static void run(SGDJAccent kind, unsigned rate, bool split) {
    SGDJAccentPlan plan=SGDJAccentSchedule(kind,.5,0,4.2);
    assert(plan.kind==kind);
    SGDJAccentStart(unit,8,9,plan);
    assert(SGDJAccentArmed() && !SGDJAccentWetFrames());
    float inter[514], l[257], r[257];
    struct { UInt32 count; AudioBuffer b[2]; } buffers={split?2u:1u,
        {{split?1u:2u,split?sizeof(l):sizeof(inter),split?l:inter},{1,sizeof(r),r}}};
    unsigned period=llround(plan.period*rate), start=llround(plan.wait*rate);
    unsigned end=start+period*plan.cycles;
    double energy[18][2]={0}, dip=0, base=0, delta=0;
    for (unsigned i=0;i<end+4096;i+=257) {
        float dry[257];
        for (unsigned j=0;j<257;j++) {
            dry[j]=kind==SGDJEcho ? (i+j==start+1000 ? .8 : 0.) :
                .45*sin(2*M_PI*70*(i+j)/rate)+.18*sin(2*M_PI*841*(i+j)/rate);
            inter[2*j]=inter[2*j+1]=l[j]=r[j]=dry[j];
        }
        SGDJAccentRender(unit,8,9,rate,i,257,kAudioFormatFlagIsFloat|(split?kAudioFormatFlagIsNonInterleaved:0),
            2,4,0,(AudioBufferList *)&buffers);
        for (unsigned j=0;j<257;j++) {
            float a=split?l[j]:inter[2*j], b=split?r[j]:inter[2*j+1];
            assert(isfinite(a) && isfinite(b) && fabs(a)<=1 && fabs(b)<=1);
            if (i+j<start+period || i+j>=end) { assert(a==dry[j] && b==dry[j]); continue; }
            unsigned c=(i+j-start)/period;
            delta+=(a-dry[j])*(a-dry[j])+(b-dry[j])*(b-dry[j]);
            energy[c][0]+=a*a; energy[c][1]+=b*b;
            if (i+j>end-rate/12 && i+j<end-rate/60) { dip+=a*a; base+=dry[j]*dry[j]; }
        }
    }
    assert(!SGDJAccentArmed() && SGDJAccentWetFrames()==period*(plan.cycles-1));
    assert(SGDJAccentChangedFrames()>0);
    if (kind==SGDJEcho) {
        assert(energy[1][0]>.001 && energy[1][0]>4*energy[1][1] && energy[2][1]>4*energy[2][0]);
        assert(energy[1][0]>energy[2][1] && energy[2][1]>energy[3][0]);
    } else if (kind==SGDJDrop) assert(base>0 && dip<base*.1);
    else { assert(delta>1.); return; }
    printf("PASS %s %u %s, wet=%u, final dip %.1f dB\n",kind==SGDJDrop?"drop":"echo",rate,
        split?"split":"interleaved",SGDJAccentWetFrames(),base?10*log10(dip/base):0.);
}
static float reference(double sample) {
    return .28*sin(sample*.034+.00000026*sample*sample)+.12*cos(sample*.0056)+.09*sin(sample*.15);
}
static void testStemClock(unsigned rate) {
    unsigned n=44100*3;
    float *ref=calloc(n,sizeof(float)),*stereo=calloc(2*n,sizeof(float));
    for (unsigned i=0;i<n;i++) {
        ref[i]=reference(i); stereo[i*2]=stereo[i*2+1]=.12;
    }
    for (int wrong=0;wrong<2;wrong++) {
        uint64_t token=SGDJStemStage(stereo,n);
        assert(token && !SGDJStemStart(token+1,unit,3,4,.2) && SGDJStemStart(token,unit,3,4,.2));
        float pcm[1024]; AudioBufferList buffer={1,{{2,sizeof(pcm),pcm}}};
        for (unsigned i=0;i<rate*2;i+=512) {
            for (unsigned j=0;j<512;j++) {
                float x=wrong ? .26*cos((i+j)*.37) : reference(9797+(i+j)*44100./rate);
                pcm[j*2]=pcm[j*2+1]=x;
            }
            SGDJAccentRender(unit,3,4,rate,i,512,kAudioFormatFlagIsFloat,2,4,0,&buffer);
            if (i==6144) assert(SGDJStemAlign(token,ref,n)==(wrong?-1:1));
            if (i>rate) {
                if (wrong) assert(!SGDJAccentWetFrames() && !SGDJAccentArmed());
                else assert(SGDJAccentWetFrames()>0 && fabs(pcm[0]-.12f)<.005);
            }
        }
        SGDJAccentStop();
    }
    free(stereo); free(ref);
    printf("PASS stem sync %u, rejected wrong recording and stale token\n",rate);
}
static void testLayers(void) {
    unsigned n=44100*7;
    float *a=calloc(n*4,sizeof(float)),*b=calloc(n*4,sizeof(float)),*stereo=calloc(n*2,sizeof(float));
    for (int c=0;c<2;c++) for (unsigned i=0;i<n;i++) {
        unsigned k=c*n+i;
        a[k+2*n]=.2f*sin(.025*i);
        b[k+2*n]=.18f*cos(.041*i);
        a[k]=a[k+2*n]+.24f*sin(.064*i);
        b[k]=b[k+2*n]+.21f*cos(.083*i);
    }
    for (int mode=SGStemDoubleDrop;mode<=SGStemMashup;mode++) {
        assert(SGStemRender(a,b,n,n,.5,4,(SGStemMode)mode,1,stereo));
        for (unsigned j=0;j<n*2;j++) assert(isfinite(stereo[j]) && fabs(stereo[j])<1.);
        if (mode==SGStemExtended || mode==SGStemMashup) {
            for (unsigned i=44100;i<3*44100;i++) {
                float expected=1.08f*a[2*n+i]+b[i]-b[2*n+i];
                assert(fabsf(stereo[i*2]-expected)<.00001f);
            }
        }
    }
    assert(!SGStemRender(a,b,n-1,n,.5,4,SGStemHookSwap,1,stereo));
    assert(!SGStemRender(a,b,n,n,NAN,4,SGStemHookSwap,1,stereo));
    memset(a+2*n,0,n*2*sizeof(float));
    assert(!SGStemRender(a,b,n,n,.5,4,SGStemBridge,1,stereo));
    free(a); free(b); free(stereo);
    puts("PASS separated sources: one lead over the other backing, empty vocals and invalid clocks rejected");
}
static void checkPulse(unsigned rate,unsigned beatBins) {
    SGDJResetBeatWindow();
    float pcm[2*480];
    AudioBufferList data={1,{{2,sizeof(pcm),pcm}}};
    unsigned size=rate/100;
    for (unsigned i=0;i<600;i++) {
        for (unsigned j=0;j<2*size;j++) pcm[j]=(i%beatBins==0) ? .7f : .05f;
        SGDJObserveBeat(8,9,rate,i*size,size,kAudioFormatFlagIsFloat,2,4,0,&data);
    }
    SGDJBeatEstimate p=SGDJReadBeat(8,9);
    assert(fabs(p.period-beatBins*.01)<.001 && p.confidence>.95 && p.jumps==0 && p.silentBuffers==0);
    assert(!SGDJReadBeat(7,9).period && !SGDJReadBeat(8,10).period);
    SGDJObserveBeat(8,9,rate,601*size,size,kAudioFormatFlagIsFloat,2,4,kAudioUnitRenderAction_OutputIsSilence,&data);
    p=SGDJReadBeat(8,9);
    assert(!p.period && p.jumps==1 && p.silentBuffers==1);
    SGDJResetBeatWindow();
    assert(!SGDJReadBeat(8,9).bins);
    for (unsigned i=0;i<500;i++) SGDJObserveBeat(8,9,rate,i*size,size,kAudioFormatFlagIsFloat,2,4,0,&data);
    assert(!SGDJReadBeat(8,9).period);
    printf("PASS pulse %u Hz %.2f s, discontinuity, silence and stale transport\n",rate,beatBins*.01);
}
// The balance stage must never hide an intentional rhythmic cut, create
// sound from silence, or bleed into a new input/output after transport changes.
static void balanceRun(unsigned rate,bool split) {
    unsigned size=rate/100;
    float stereo[960],right[480];
    struct { UInt32 count; AudioBuffer b[2]; } buffers={split?2u:1u,
        {{split?1u:2u,split?sizeof(right):sizeof(stereo),stereo},{1,sizeof(right),right}}};
    AudioBufferList *data=(AudioBufferList*)&buffers;
    unsigned flags=kAudioFormatFlagIsFloat|(split?kAudioFormatFlagIsNonInterleaved:0);
    SGDJResetBeatWindow();
    double most=1.;
    for(unsigned k=0;k<1800;k++){
        if(k==150) SGDJBalanceBegin(.2,15.);
        bool dip=k>=475 && k<1290;
        float v=dip?.05f:.16f;
        for (unsigned i=0;i<size;i++) {
            stereo[(split?1:2)*i]=v;
            if (split) right[i]=-.5f*v; else stereo[i*2+1]=-.5f*v;
        }
        if (k==850) stereo[0]=.96f;
        if (k==960) stereo[0]=0;
        SGDJObserveBeat(k<130?7:8,9,rate,k*size,size,flags,2,4,0,data);
        float a=stereo[split?2:4],b=split?right[2]:stereo[5];
        assert(fabsf(a+2*b)<.00001f&&a>=v-.00001f && a<=v*1.6201f);
        if (k==850) assert(stereo[0]>=.96f && stereo[0]<.981f);
        if (k==960) assert(stereo[0]==0.f);
        if (k<475 || k>1500) assert(a==v);
        if (dip) most=fmax(most,a/v);
    }
    assert(most>1.52);
    SGDJBalanceEnd();
    for(unsigned k=0;k<550;k++){
        if (k==10) SGDJBalanceBegin(.2,10.);
        float v=k>50?.045f:.16f;
        for(unsigned i=0;i<size;i++) { stereo[2*i]=stereo[2*i+1]=v;right[i]=v; }
        SGDJObserveBeat(k>=380?11:8,9,rate,(k+1800)*size,size,flags,2,4,0,data);
        if(k==370) assert(stereo[0]>v*1.3f);
        if(k>=380) assert(stereo[0]==v);
    }
    SGDJBalanceEnd();
}
static void panEdges(unsigned rate) {
    SGDJAccentPlan plan=SGDJAccentSchedule(SGDJPanning,.493,0,8.);
    unsigned frames=rate*8;
    float *pcm=malloc(sizeof(float)*frames*2);
    assert(pcm && plan.kind==SGDJPanning);
    for (unsigned i=0;i<frames*2;i++) pcm[i]=.25f;
    assert(SGDJAccentPreview(pcm,frames,rate,plan,1.f));
    float left=0.f,right=0.f;
    for (unsigned i=1;i<frames;i++) {
        float l=pcm[2*i], r=pcm[2*i+1];
        left=fmaxf(left,l-r);right=fmaxf(right,r-l);
        assert(fabsf(l-pcm[2*i-2])<.0002f && fabsf(r-pcm[2*i-1])<.0002f);
        assert(fabsf(l*l+r*r-.125f)<.0001f);
    }
    assert(left>.2f && right>.2f && pcm[frames*2-1]==.25f);
    free(pcm);
}
// A ramp exposes clicks and shifted attacks. The other channel contains a
// constant capture and a distinct live input so a dry gap cannot hide.
static void rollSeams(unsigned rate,double beat,unsigned cycles) {
    SGDJAccentPlan p={SGDJRoll,.013,beat,cycles};
    unsigned start=llround(rate*p.wait), period=llround(rate*beat);
    unsigned first=start+period,end=start+cycles*period,frames=end+317;
    unsigned edge=llround(rate*.005);
    float *pcm=calloc(frames*2,sizeof(float));
    assert(pcm);
    for (unsigned j=start;j<first;j++) {
        pcm[2*j]=.65f-1.3f*(j-start)/period;
        pcm[2*j+1]=-.5f;
    }
    for (unsigned j=first;j<frames;j++) pcm[2*j+1]=.5f;
    SGDJAccentStart(unit,8,9,p);
    for (unsigned off=0;off<frames;) {
        unsigned count=MIN(frames-off,257u);
        AudioBufferList data={1,{{2,count*2*sizeof(float),pcm+off*2}}};
        SGDJAccentRender(unit,8,9,rate,off,count,kAudioFormatFlagIsFloat,2,4,0,&data);
        off+=count;
    }
    assert(!SGDJAccentArmed() && SGDJAccentWetFrames()==end-first);
    assert(pcm[2*first]==0.f && pcm[2*first+1]==.5f);
    assert(pcm[2*end-2]==0.f && pcm[2*end-1]==.5f && pcm[2*end+1]==.5f);
    for (unsigned j=first+4*edge;j<end-4*edge;j++) {
        assert(fabsf(pcm[2*j+1]-(.5f-.74f))<.00001f);
        assert(fabsf(pcm[2*j]-pcm[2*j-2])<.015f);
    }
    for (unsigned c=2;c<cycles;c++) {
        unsigned div=1u<<(c-1);
        for (unsigned k=0;k<div;k++) {
            unsigned seam=start+c*period+(period*k+div-1)/div;
            // The old slice is still present at the seam. Within 5 ms
            // the new one is playing at its exact original sample index.
            assert(fabsf(pcm[2*seam]-pcm[2*seam-2])<.001f);
            // At the minimum period the release can overlap by a few frames.
            float mix=.5f-pcm[2*(seam+edge)+1];
            assert(mix>.7399f && fabsf(pcm[2*(seam+edge)]-mix*pcm[2*(start+edge)])<.00001f);
        }
    }
    free(pcm);
}
static void rollInterrupt(unsigned rate) {
    SGDJAccentPlan plan={SGDJRoll,0.,.3,3};
    unsigned period=llround(rate*plan.period),stop=2*period+rate/400;
    for (unsigned stale=0;stale<2;stale++) {
        SGDJAccentStart(unit,8,9,plan);
        uint64_t idNow=SGDJAccentRequestID();
        float pcm[512];
        AudioBufferList b={1,{{2,sizeof(pcm),pcm}}};
        for (unsigned at=0;at<stop;) {
            unsigned count=MIN(256u,stop-at);
            for (unsigned j=0;j<count;j++) pcm[2*j]=pcm[2*j+1]=at+j<period ? -.5f : .5f;
            SGDJAccentRender(unit,8,9,rate,at,count,kAudioFormatFlagIsFloat,2,4,0,&b);
            at+=count;
        }
        assert(SGDJAccentWetFrames()==stop-period && !SGDJAccentCancelIfStillDry(idNow));
        if (!stale) SGDJAccentStop();
        for (unsigned j=0;j<512;j++) pcm[j]=.125f;
        SGDJAccentRender(unit,8,9+stale,rate,stop,256,kAudioFormatFlagIsFloat,2,4,0,&b);
        assert(!SGDJAccentArmed());
        for (unsigned j=0;j<512;j++) assert(pcm[j]==.125f);
    }
}
enum RollCase {
    Gap, BassPresent, OppositeBass, NoCaptureBass, SilentGap, BriefRoll, NormalRelease,
    TooLate, StaleProof, DelayedProof, LimitedOverlap,
    BassReturns, DigitalSilence, NoiseFloor, Paused, Skipped, NewSource, NewControl, NewOutput, SilentFlag, Peak
};
static void rollBass(unsigned rate,enum RollCase scenario,bool split) {
    bool awaiting=scenario>=TooLate && scenario<=DelayedProof, tried=false;
    SGDJAccentPlan p={SGDJRoll,awaiting ? .24 : .013,.5,scenario==BriefRoll ? 3u : 5u};
    unsigned start=llround(rate*p.wait),period=rate/2,end=start+p.cycles*period;
    unsigned cut=end+rate/4,limit=end+rate+512;
    double budget=scenario==NormalRelease ? 0. : scenario==LimitedOverlap ? .35 : 1.8;
    SGDJAccentStartOnPulseWithRollBass(unit,8,9,p,1.f,.30f,0.,awaiting ? 0. : budget);
    uint64_t serial=SGDJAccentRequestID();
    assert(SGDJAccentArmed() && !SGDJAccentRollBassFrames());
    float stereo[514],right[257],original[514],last=0.f;
    double energy=0.;
    unsigned count=0,final=0;
    for (unsigned at=0;at<limit;) {
        unsigned n=MIN(257u,limit-at);
        if (at<cut && at+n>cut) n=cut-at;
        if (awaiting && !tried && at>=(scenario==TooLate ? start+rate/8 : rate/9)) {
            tried=true;
            assert(!SGDJAccentConfirmRollBass(serial+1,unit,8,9,budget));
            assert(!SGDJAccentConfirmRollBass(serial,(AudioUnit)0x5678,8,9,budget));
            assert(!SGDJAccentConfirmRollBass(serial,unit,9,9,budget));
            assert(!SGDJAccentConfirmRollBass(serial,unit,8,10,budget));
            assert(!SGDJAccentConfirmRollBass(serial,unit,8,9,NAN));
            if (scenario!=StaleProof) {
                assert(SGDJAccentConfirmRollBass(serial,unit,8,9,budget)==(scenario==DelayedProof));
                assert(!SGDJAccentConfirmRollBass(serial,unit,8,9,budget));
            }
            assert(SGDJAccentRequestID()==serial);
        }
        if (at==cut && scenario==DigitalSilence) n=1;
        if (at==cut && scenario==Paused) SGDJAccentStop();
        for (unsigned i=0;i<n;i++) {
            unsigned j=at+i;
            double t=((double)j-start)/rate;
            float low=.13f*sin(2.*M_PI*64.*t),mid=.12f*cos(2.*M_PI*725.*t);
            if ((j<end && scenario==NoCaptureBass) || (j>=end && scenario!=BassPresent && scenario!=OppositeBass &&
                !(scenario==BassReturns && j>=cut))) low=0.f;
            float a=mid+low,b=.8f*mid+low;
            if (j>=end && scenario==OppositeBass) b-=2*low;
            if ((j>=end && scenario==SilentGap) || (j>=cut && scenario==DigitalSilence)) a=b=0.f;
            if (j>=cut && scenario==NoiseFloor) a=b=.00015f;
            if (scenario==Peak && j>=cut && j%71u==0) { a=.995f; b=-.995f; }
            original[2*i]=a; original[2*i+1]=b;
            if (split) { stereo[i]=a; right[i]=b; }
            else { stereo[2*i]=a; stereo[2*i+1]=b; }
        }
        struct { UInt32 count; AudioBuffer b[2]; } buffers={split ? 2u : 1u,
            {{split ? 1u : 2u,sizeof(stereo),stereo},{1,sizeof(right),right}}};
        AudioUnit output=at>=cut && scenario==NewOutput ? (AudioUnit)0x5678 : unit;
        SGDJAccentRender(output,8+(at>=cut && scenario==NewSource),9+(at>=cut && scenario==NewControl),rate,
            at+(at>=cut && scenario==Skipped ? 960 : 0),n,kAudioFormatFlagIsFloat|(split?kAudioFormatFlagIsNonInterleaved:0),
            2,4,at==cut && scenario==SilentFlag ? kAudioUnitRenderAction_OutputIsSilence : 0,(AudioBufferList*)&buffers);
        for (unsigned i=0;i<n;i++) {
            unsigned j=at+i;
            if (j<end) continue;
            float a=stereo[split?i:2*i],b=split?right[i]:stereo[2*i+1];
            float delta=a-original[2*i],side=b-original[2*i+1];
            assert(fabsf(a)<=1.f && fabsf(b)<=1.f && fabsf(delta-side)<.000001f);
            if (j<end+rate/40 || (scenario>=BassPresent && scenario<=StaleProof) ||
                (j>=cut && scenario>=DigitalSilence && scenario<=SilentFlag) ||
                (scenario==LimitedOverlap && j>=end+llround(.35*rate)) ||
                (scenario==BassReturns && j>=cut+rate/40) || j>=end+rate)
                assert(delta==0.f && side==0.f);
            if (j>=end+rate/12 && j<cut) { energy+=delta*delta; ++count; }
            if (fabsf(delta)>.000001f) final=j;
            if (scenario==Gap || scenario==LimitedOverlap || scenario==BassReturns)
                assert(fabsf(delta-last)<.003f);
            last=delta;
        }
        at+=n;
    }
    assert(!SGDJAccentArmed() && SGDJAccentWetFrames()==period*(p.cycles-1));
    assert(!awaiting || tried);
    if (scenario>=BassPresent && scenario<=StaleProof) {
        assert(!final && !SGDJAccentRollBassFrames());
    } else {
        assert(SGDJAccentRollBassFrames()>rate/6 && sqrt(energy/count)>.030 && sqrt(energy/count)<.064);
        if (scenario==Gap) assert(final>end+rate*.99 && final<end+rate);
        if (scenario==BassReturns) assert(final>=cut && final<cut+rate/40);
    }
}
static void protectLead(unsigned rate, SGDJAccent kind) {
    // A centered pitched line plus a separate side signal. Compare the same
    // edit with and without the center correction, using the live block API.
    SGDJAccentPlan p=SGDJAccentSchedule(kind,.5,0,4.2);
    unsigned end=(unsigned)llround(rate*p.wait)+(unsigned)llround(rate*p.period)*p.cycles;
    unsigned frames=end+2048;
    float *dry=calloc(frames*2,sizeof(float)), *edit=calloc(frames*2,sizeof(float));
    assert(dry && edit);
    for (unsigned i=0;i<frames;i++) {
        double t=(double)i/rate;
        float lead=.18*sin(2*M_PI*(480*t+37*t*t));
        float side=.055*sin(2*M_PI*(155*t+13*t*t));
        dry[2*i]=edit[2*i]=lead+side;
        dry[2*i+1]=edit[2*i+1]=lead-side;
    }
    assert(SGDJAccentPreview(edit,frames,rate,p,.7f));
    SGDJAccentStartProtected(unit,8,9,p,.7f,NAN);
    assert(!SGDJAccentArmed());
    SGDJAccentStartProtected(unit,8,9,p,.7f,.6f);
    double before=0,after=0,sideEnergy=0;
    for (unsigned off=0;off<frames;off+=257) {
        unsigned n=MIN(257,frames-off);
        float pcm[514];
        memcpy(pcm,dry+2*off,n*2*sizeof(float));
        AudioBufferList b={1,{{2,n*2*sizeof(float),pcm}}};
        SGDJAccentRender(unit,8,9,rate,off,n,kAudioFormatFlagIsFloat,2,4,0,&b);
        for (unsigned i=0;i<n;i++) {
            unsigned j=2*(off+i);
            float l=pcm[2*i],r=pcm[2*i+1],center=dry[j]+dry[j+1];
            assert(isfinite(l) && isfinite(r) && fabs(l)<=1. && fabs(r)<=1.);
            assert(fabs((l-r)-(edit[j]-edit[j+1]))<.000001);
            sideEnergy+=pow((l-r)-(dry[j]-dry[j+1]),2);
            before+=pow(edit[j]+edit[j+1]-center,2);
            after+=pow(l+r-center,2);
            if (off+i>=end) assert(l==dry[j] && r==dry[j+1]);
        }
    }
    assert(!SGDJAccentArmed() && before>1. && after>0. && after<before*.5 && sideEnergy>.01);
    free(dry); free(edit);
}
static void clockCorrection(unsigned rate) {
    SGDJAccentPlan plan={SGDJDub,1.,.42,5};
    float stereo[1024];
    AudioBufferList data={1,{{2,sizeof(stereo),stereo}}};
    const unsigned jump=(unsigned)llround(3208.*rate/48000.);
    for (unsigned test=0;test<8;test++) {
        SGDJAccentStart(unit,85,21,plan);
        unsigned skip=0;
        for (unsigned at=0;at<4*rate;at+=512) {
            if (at==512 && test!=5)
                skip=test==1 ? rate/5 : test==2 ? 0 : test==4 ? rate : jump;
            if (test==5 && at>rate && !skip) skip=jump;
            for (unsigned j=0;j<512;j++)
                stereo[2*j]=stereo[2*j+1]=.42*sin(2*M_PI*693.*(at+j)/rate);
            double clock=(test==2 && at) ? at-100. : at+skip;
            if (test==7 && at) clock+=.25;
            SGDJAccentRender(unit,85+(test==3 && at),21+(test==6 && at),
                rate,clock,512,kAudioFormatFlagIsFloat,2,4,0,&data);
            if (!SGDJAccentArmed()) break;
        }
        assert(!SGDJAccentArmed());
        if (!test) {
            assert(SGDJAccentChangedFrames()>rate/2);
            assert(SGDJAccentWetFrames()==4*llround(.42*rate));
        } else assert(!SGDJAccentChangedFrames() && !SGDJAccentWetFrames());
    }
}

// Work from the render clock across irregular buffer boundaries. Only a
// repeating onset on the same output epoch may adjust the whole capture.
static void phaseRender(unsigned rate,int offset,int mode) {
    SGDJResetBeatWindow();
    SGDJAccentPlan plan={SGDJGate,5.,.5,5};
    SGDJAccentStartOnPulse(unit,8,9,plan,.8f,.28f,mode==1?0.:.18);
    unsigned first=0,step=rate/100;
    for (unsigned at=0;at<rate*8;at+=257) {
        float buf[514];
        for (unsigned i=0;i<257;i++) {
            int bin=(int)((at+i)/step);
            bool hit=(bin+50-offset)%50==0 || (mode==3 && (bin+75-offset)%50==0);
            buf[2*i]=buf[2*i+1]=hit?.65f:.1f;
        }
        AudioBufferList b={1,{{2,sizeof(buf),buf}}};
        SGDJObserveBeat(mode==2?7:8,9,rate,at,257,kAudioFormatFlagIsFloat,2,4,0,&b);
        SGDJAccentRender(unit,8,9,rate,at,257,kAudioFormatFlagIsFloat,2,4,0,&b);
        unsigned wet=SGDJAccentWetFrames();
        if (!first && wet) first=at+257-wet;
    }
    int shift=(int)first-(int)(rate*5.5);
    assert(first && SGDJAccentWetFrames()==rate*2 && !SGDJAccentArmed());
    if (mode || abs(offset)>18) assert(shift==0);
    else assert(abs(shift-offset*(int)step)<=(int)step);
}
static void phaseBins(void) {
    float x[500]={0};
    assert(SGDJPhaseBins(x,500,.50,.28,.18)==0);
    x[385]=1.f;
    assert(SGDJPhaseBins(x,500,.50,.28,.18)==0);
    for(int i=0;i<500;i++) x[i]=i%50==15?.35f:.01f;
    assert(SGDJPhaseBins(x,500,.50,.28,.18)==-13);
    assert(SGDJPhaseBins(x,500,.50,.28,.12)==0);
    assert(SGDJPhaseBins(x,500,.50,.28,NAN)==0);
    assert(SGDJPhaseBins(x,500,.50,NAN,.18)==0);
    assert(SGDJPhaseBins(x,500,.95,.28,.18)==0);
    assert(SGDJPhaseBins(x,501,.50,.28,.18)==0);
    for(int i=0;i<500;i++) x[i]=i%25==15?.35f:.01f;
    assert(SGDJPhaseBins(x,500,.50,.28,.18)==0);
    for(int i=0;i<500;i++) x[i]=.005f;
    assert(SGDJPhaseBins(x,500,.50,.28,.18)==0);
}
static void accentClock(void) {
    SGDJAccentClock c={0};
    assert(!SGDJAccentClockLead(&c,9,136.258,100.,100.33,.51));
    for(int i=0;i<=10;++i) {
        double t=98.9+.1*i;
        SGDJObserveAccentClock(&c,9,136.258,136.258-(100.82-t),t);
        if (i<3) assert(!SGDJAccentClockLead(&c,9,136.258,t,t+.4,.4));
    }
    // A has 820 ms remaining when B is published. The first 330 ms
    // of wall time already have 510 ms on B's clock.
    assert(fabs(SGDJAccentClockLead(&c,9,136.258,100.,100.33,.51)-1.)<.0001);
    assert(!SGDJAccentClockLead(&c,8,136.258,100.,100.33,.51));
    assert(!SGDJAccentClockLead(&c,9,135.,100.,100.33,.51));
    assert(!SGDJAccentClockLead(&c,9,136.258,100.,100.33,1.6));
    assert(!SGDJAccentClockLead(&c,9,136.258,100.,103.,2.45));
    assert(!SGDJAccentClockLead(&c,9,136.258,101.,101.01,.4));
    assert(!SGDJAccentClockLead(&c,9,136.258,100.,100.32,NAN));
    assert(!SGDJAccentClockLead(&c,9,136.258,100.,101.2,.38));
    SGDJObserveAccentClock(&c,9,136.258,134.,100.);
    assert(!SGDJAccentClockLead(&c,9,136.258,100.,100.33,.51));
    for(int i=0;i<10;++i)SGDJObserveAccentClock(&c,9,136.258,135.5,100.+i*.1);
    assert(!SGDJAccentClockLead(&c,9,136.258,101.,101.33,.51));
    SGDJObserveAccentClock(&c,9,136.258,NAN,101.);
    assert(!c.last);
    SGDJObserveAccentClock(&c,8,136.258,135.3,101.1);
    SGDJObserveAccentClock(&c,8,136.258,135.3,102.);
    assert(c.first==102.);
    SGDJObserveAccentClock(&c,8,136.258,135.3,101.5);
    assert(c.first==101.5);
    for (int i=0;i<=20;i++) SGDJObserveAccentClock(&c,4,180.,177.+i*.1,201.+i*.1);
    assert(fabs(SGDJAccentClockLead(&c,4,180.,203.64,204.05,1.03)-.98)<.0001);
    assert(!SGDJAccentClockLead(&c,4,180.,203.8,204.05,1.03));
    const double a=87./90., beat=60./87.;
    assert(fabs(SGDJSourcePulseScale(.95,a,1.,beat,1)*beat-60./90.)<1e-7);
    assert(SGDJSourcePulseScale(0.,a,1.,beat,1)==1.);
    assert(SGDJSourcePulseScale(.95,a,1.,beat,0)==1.);
    assert(SGDJSourcePulseScale(.95,a,.996,beat,1)==1.);
    assert(SGDJSourcePulseScale(.95,1.030,1.,.94,1)==1.);
    assert(SGDJSourcePulseScale(.95,NAN,1.,beat,1)==1.);
    assert(SGDJSourcePulseScale(.95,.95,1.,beat,1)==1.);
    assert(SGDJSourcePulseScale(.95,1.01,1.,beat,1)==1.01);
}

// Silence after a 600 ms chord exposes an unnaturally short room and
// verifies that a new track immediately gets the untouched stereo signal.
static void roomRelease(unsigned rate) {
    for (int trial=0;trial<3;trial++) {
        double pulse=(double[]){.20,.60,.94}[trial];
        SGDJAccentPlan plan={SGDJReverb,.05,pulse,5};
        unsigned start=(unsigned)llround(rate*.05), step=(unsigned)llround(rate*pulse);
        unsigned tail=start+step, end=start+5*step, frames=end+rate/10;
        float *audio=calloc(2*frames,sizeof(float)), *reference=calloc(2*frames,sizeof(float));
        assert(audio && reference);
        for (unsigned j=0;j<frames;j++) {
            double t=j/(double)rate;
            if (j<tail || j>=end) {
                audio[j*2]=.16*sin(2.*M_PI*213.*t)+.10*sin(2.*M_PI*383.*t);
                audio[j*2+1]=.15*sin(2.*M_PI*225.*t)+.09*cos(2.*M_PI*453.*t);
            }
        }
        memcpy(reference,audio,2*frames*sizeof(float));
        assert(SGDJAccentPreview(audio,frames,rate,plan,1.f));
        assert(!memcmp(audio,reference,2*tail*sizeof(float)) &&
               !memcmp(audio+end*2,reference+end*2,2*(frames-end)*sizeof(float)));
        double power[4]={};
        for (unsigned j=tail;j<end;j++) {
            float l=audio[j*2],r=audio[j*2+1];
            assert(isfinite(l) && isfinite(r) && fabs(l)<1. && fabs(r)<1.);
            power[(j-tail)/step]+=l*l+r*r;
        }
        for (int i=0;i<4;i++) power[i]=sqrt(power[i]/(2.*step));
        assert(power[0]>.008 && power[1]>power[3] && power[3]<power[0]*.35);
        if (trial==1) {
            printf("Room at %u Hz, first to fourth beat RMS %.5f %.5f %.5f %.5f\n",
                   rate,power[0],power[1],power[2],power[3]);
            assert(power[1]>.003 && power[2]>.0006 && power[2]<power[1]);
        }
        free(audio); free(reference);
    }
}

int main(void) { @autoreleasepool {
    for (unsigned i=0;i<2;i++) {
        unsigned rate=i ? 48000 : 44100;
        rollSeams(rate,.49317,5);
        rollSeams(rate,.20,5);
        rollSeams(rate,.94,3);
        rollInterrupt(rate);
        for (enum RollCase test=Gap;test<=Peak;test++) {
            rollBass(rate,test,false);
            rollBass(rate,test,true);
        }
    }
    puts("PASS Beat Roll bass-only carry, gap and return, silence, bounds, headroom and transport at 44.1/48 kHz");
    puts("PASS Beat Roll joins, exact subdivisions, dry endpoints and mid-join cancellation at 44.1/48 kHz");
    roomRelease(44100); roomRelease(48000);
    accentClock();
    phaseBins();
    for (int r=0;r<2;r++) {
        unsigned rate=r?44100:48000;
        phaseRender(rate,-14,0); phaseRender(rate,11,0);
        phaseRender(rate,21,0); phaseRender(rate,-14,1);
        phaseRender(rate,-14,2); phaseRender(rate,-14,3);
    }
    puts("PASS phase correction, ambiguous beats, protected cues and epoch changes at 44.1/48 kHz");
    clockCorrection(44100);clockCorrection(48000);
    puts("PASS dry wait correction, capture boundary and stale control at 44.1/48 kHz");
    for (int i=0;i<2;i++) for (int kind=SGDJDrop;kind<SGDJAccentCount;kind++) {
        if (kind==SGDJDrop || kind==SGDJRoll || kind==SGDJTape || kind==SGDJSpin ||
            kind==SGDJFake || kind==SGDJGate || kind==SGDJReverse)
            protectLead(i ? 44100 : 48000,(SGDJAccent)kind);
    }
    fprintf(stderr,"PASS protected center, stereo sides, release, 7 styles at 44.1/48 kHz\n");
    panEdges(44100);panEdges(48000);
    for (int i=0;i<4;i++) balanceRun(i<2?44100:48000,i%2);
    checkPulse(44100,50); checkPulse(48000,41);
    assert(!SGDJAccentSchedule(SGDJDrop,0,0,20).kind);
    assert(!SGDJAccentSchedule(SGDJDrop,.5,19,20).kind);
    assert(!SGDJAccentSchedule(SGDJEcho,NAN,NAN,20).kind);
    assert(SGDJAccentSchedule(SGDJEcho,0,0,1.5).kind==SGDJEcho);
    for (int i=0;i<4;i++) {
        run(SGDJDrop,i&1?44100:48000,i&2);
        run(SGDJEcho,i&1?44100:48000,i&2);
        for (int k=SGDJRoll;k<SGDJRenderModeCount;k++) if (k!=SGDJAccentCount)
            run((SGDJAccent)k,i&1?44100:48000,i&2);
    }
    for (int i=0;i<6;i++) {
        SGDJAccentStart(unit,8,9,SGDJAccentSchedule(SGDJEcho,.5,0,4));
        float data[512]={.2f}; AudioBufferList buf={1,{{2,sizeof(data),data}}};
        SGDJAccentRender(unit,8,9,48000,0,256,kAudioFormatFlagIsFloat,2,4,0,&buf);
        assert(SGDJAccentArmed());
        if (i==0) SGDJAccentStop();
        SGDJAccentRender(unit,i==1?7:8,i==2?10:9,i==3?44100:48000,i==4?500:256,256,
            kAudioFormatFlagIsFloat,2,4,i==5?kAudioUnitRenderAction_OutputIsSilence:0,&buf);
        assert(!SGDJAccentArmed() && data[0]==.2f);
    }
    assert(SGDJStyles().count==23);
    assert([SGDJPick(@{@"durationMs":@22000},@{},NO) isEqual:@"Automatic"]);
    assert(SGDJTimedManual(SGDJRoll,0,12) && SGDJFitsAccent(SGDJRoll,0,12));
    NSDictionary *noGrid=@{@"durationMs":@3800,@"nativeRateA":@1,@"transitionStyle":@"Vocal Handoff"};
    for (NSString *style in @[@"Gate Chop",@"Beat Roll",@"Reverse Slice",@"Pan Bounce",@"Fake Drop"]) {
        assert([SGDJPick(noGrid,@{@"style":style},NO) isEqual:style]);
        assert(![SGDJRanked(noGrid,@{},NO) containsObject:style]);
    }
    assert(!SGDJFitsAccent(SGDJGate,.5,1));
    NSDictionary *pair=@{@"durationMs":@20000,@"mixBeatSeconds":@.5,@"nativeRateA":@1,@"nativeRateB":@1,
        @"dj":@{@"drop":@YES,@"drums":@.75,@"energy":@.65,@"phrase":@YES}};
    assert([SGDJPick(pair,@{},NO) isEqual:@"Drop Mix"]);
    NSDictionary *drums=@{@"durationMs":@22000,@"nativeRateA":@1,@"nativeRateB":@1,@"mixBeatSeconds":@.5,
        @"dj":@{@"measuredVoice":@YES,@"drums":@.96}};
    assert([SGDJPick(drums,@{},NO) isEqual:@"Gate Chop"]);
    assert([SGDJPick(drums,@{@"style":@"Beat Roll"},NO) isEqual:@"Beat Roll"]);
    // The outgoing source is counted at half tempo. These are dense
    // vocal phrases, not a clean gap and not a new Automatic candidate.
    {
        double beat=120./180.;
        NSMutableDictionary *m=[@{@"bpmA":@180.,@"voiceRowsA":@8,@"voiceRowsB":@10,
            @"gainPolicy":@"phrase-power",@"gainHandoff":@.56,@"rollAnswer":@13.44,
            @"rollAnswerPulse":@(beat),@"unsafe":@YES,@"fillVoice":@.76} mutableCopy];
        NSMutableDictionary *r=[@{@"durationMs":@24000,@"nativeRateA":@1.,@"nativeRateB":@1.,
            @"nativeOutgoingCueReadback":@YES,@"dj":m} mutableCopy];
        assert(fabs(SGDJVocalRollEnd(r,@"Beat Roll",SGDJRoll,beat,24.)-38./3.)<.0001);
        assert(!SGDJVocalRollEnd(r,@"Automatic",SGDJRoll,beat,24.));
        assert(!SGDJVocalRollEnd(r,@"Beat Roll",SGDJGate,beat,24.));
        assert(!SGDJVocalRollEnd(r,@"Beat Roll",SGDJRoll,.62,24.));
        assert(!SGDJVocalRollEnd(r,@"Beat Roll",SGDJRoll,beat,19.));
        assert(!SGDJFullRollEnd(r,beat,24.) && !SGDJBriefFillEnd(r,SGDJRoll,beat,24.));
        for (NSDictionary *edit in @[@{@"nativeOutgoingCueReadback":@NO},@{@"observationOnly":@YES},
              @{@"isBeatmatched":@YES},@{@"mixBeatSeconds":@(beat)},@{@"nativeRateA":@1.01},@{@"nativeRateB":@.99}]) {
            NSMutableDictionary *q=[r mutableCopy]; [q addEntriesFromDictionary:edit];
            assert(!SGDJVocalRollEnd(q,@"Beat Roll",SGDJRoll,beat,24.));
        }
        for (NSDictionary *edit in @[@{@"rollAnswer":@0},@{@"rollAnswerPulse":@.61},@{@"voiceRowsB":@0},
              @{@"bpmA":@90},@{@"shortFillEnd":@12.},@{@"gapInBoth":@YES},@{@"measuredVoice":@YES},
              @{@"sparsePickup":@10.},@{@"gainHandoff":@.42}]) {
            NSMutableDictionary *q=[m mutableCopy]; [q addEntriesFromDictionary:edit]; r[@"dj"]=q;
            assert(!SGDJVocalRollEnd(r,@"Beat Roll",SGDJRoll,beat,24.));
        }
    }
    NSMutableDictionary *breaks=[@{@"voiceRowsA":@32,@"voiceRowsB":@25,@"rollPulse":@.5,
        @"fillVoice":@0,@"captureVoice":@.43,@"gapInBoth":@YES,@"rollEnd":@17.,
        @"fillPivot":@16.,@"tempoStep":@.01} mutableCopy];
    NSMutableDictionary *locked=[@{@"durationMs":@24000,@"mixBeatSeconds":@.5,@"nativeRateA":@1.,
        @"nativeOutgoingCueReadback":@YES,@"isBeatmatched":@YES,@"transitionStyle":@"Bass Swap",@"dj":breaks} mutableCopy];
    assert(SGDJFullRollEnd(locked,.5,24.)==17.);
    assert([SGDJPick(locked,@{},NO) isEqual:@"Beat Roll"]);
    assert([SGDJPick(locked,@{@"style":@"Gate Chop"},NO) isEqual:@"Gate Chop"]);
    assert(!SGDJFullRollEnd(locked,.49,24.) && !SGDJFullRollEnd(locked,.5,20.));
    breaks[@"rollEnd"]=@16.98;
    assert(!SGDJFullRollEnd(locked,.5,24.) && ![SGDJRanked(locked,@{},NO) containsObject:@"Beat Roll"]);
    breaks[@"rollEnd"]=@17.;
    for (NSString *key in @[@"unsafe",@"measuredVoice",@"sparsePickup"]) {
        breaks[key]=@YES;
        assert(!SGDJFullRollEnd(locked,.5,24.));
        [breaks removeObjectForKey:key];
    }
    locked[@"nativeOutgoingCueReadback"]=@NO;
    assert(!SGDJFullRollEnd(locked,.5,24.));
    NSMutableDictionary *gap=[@{@"voiceRowsA":@8,@"voiceRowsB":@6,@"openIntro":@YES,
        @"fillPivot":@15.,@"reverseEnd":@15.,@"reversePulse":@.625,@"bpmA":@192,
        @"smoothEQ":@YES,@"tempoStep":@(-.68),@"fillVoice":@.02,@"gapInBoth":@YES,
        @"echoRoom":@YES,@"echoCapture":@9.5,@"captureVoice":@.6} mutableCopy];
    NSMutableDictionary *slice=[@{@"durationMs":@20000,@"transitionStyle":@"Long Blend",
        @"nativeRateA":@1,@"nativeRateB":@1,@"nativeOutgoingCueReadback":@YES,@"dj":gap} mutableCopy];
    assert(SGDJReverseRoom(slice,.625,20.) && !SGDJReverseRoom(slice,.62,20.) && !SGDJReverseRoom(slice,.625,17.));
    assert([SGDJPick(slice,@{},NO) isEqual:@"Reverse Slice"]);
    assert([SGDJPick(slice,@{@"style":@"Echo Out"},NO) isEqual:@"Echo Out"]);
    assert([SGDJPick(slice,@{@"recent":@[@"Reverse Slice"]},NO) isEqual:@"Echo Out"]);
    for (NSString *key in @[@"partialPhrases",@"measuredVoice",@"unsafe",@"hasEnergy"]) {
        gap[key]=@YES;
        assert(![[SGDJRanked(slice,@{},NO) firstObject] isEqual:@"Reverse Slice"]);
        [gap removeObjectForKey:key];
    }
    gap[@"fillPivot"]=@15.625;
    assert(!SGDJReverseRoom(slice,.625,20.));
    gap[@"fillPivot"]=@15.;
    slice[@"nativeRateB"]=@1.01;
    assert(!SGDJReverseRoom(slice,.625,20.));
    slice[@"nativeRateB"]=@1.;
    slice[@"nativeOutgoingCueReadback"]=@NO;
    assert(!SGDJReverseRoom(slice,.625,20.));
    NSMutableDictionary *timed=[@{@"durationMs":@20000,@"transitionStyle":@"Long Blend",
        @"nativeRateA":@1,@"nativeOutgoingCueReadback":@YES} mutableCopy];
    NSMutableDictionary *details=[@{@"voiceRowsA":@16,@"voiceRowsB":@22,@"bpmA":@128,
        @"tempoStep":@(-.41),@"echoCapture":@7.2,@"echoRoom":@YES,@"gapInBoth":@YES,@"fillVoice":@0} mutableCopy];
    timed[@"dj"]=details;
    assert([SGDJPick(timed,@{},NO) isEqual:@"Echo Out"]);
    assert(![SGDJRanked(timed,@{},NO) containsObject:@"Gate Chop"]);
    details[@"tempoStep"]=@.36;
    assert([SGDJPick(timed,@{},NO) isEqual:@"Beat Roll"]);
    details[@"tempoStep"]=@0;details[@"bpmA"]=@95;
    assert([SGDJPick(timed,@{},NO) isEqual:@"Gate Chop"]);
    details[@"voiceRowsB"]=@0;
    assert([SGDJPick(timed,@{},NO) isEqual:@"Long Blend"]);
    details[@"voiceRowsB"]=@22;timed[@"observationOnly"]=@YES;
    assert([SGDJPick(timed,@{},NO) isEqual:@"Long Blend"]);
    timed[@"observationOnly"]=@NO;details[@"unsafe"]=@YES;
    assert([SGDJPick(timed,@{},NO) isEqual:@"Long Blend"]);
    details[@"unsafe"]=@NO;details[@"hasDelivery"]=@YES;details[@"deliveryDelta"]=@(-.50);
    assert([SGDJPick(timed,@{},NO) isEqual:@"Echo Out"]);
    details[@"deliveryDelta"]=@.50;
    assert([SGDJPick(timed,@{},NO) isEqual:@"Beat Roll"]);
    details[@"tempoStep"]=@(-.40);
    assert([SGDJPick(timed,@{},NO) isEqual:@"Echo Out"]);
    details[@"hasEnergy"]=@YES;details[@"energy"]=@.62;
    assert([SGDJPick(timed,@{},NO) isEqual:@"Beat Roll"]);
    NSMutableDictionary *brief=[@{@"voiceRowsA":@16,@"voiceRowsB":@12,@"bpmA":@120,
        @"shortFillEnd":@11.,@"shortFillPulse":@.5,@"fillVoice":@.26} mutableCopy];
    timed[@"dj"]=brief;
    assert([SGDJPick(timed,@{},NO) isEqual:@"Gate Chop"]);
    assert(!SGDJBriefFillEnd(timed,SGDJRoll,.5,20));
    assert(!SGDJBriefFillEnd(timed,SGDJGate,.46,20));
    assert(SGDJBriefFillEnd(timed,SGDJGate,.5,20)==11.);
    brief[@"cleanCapture"]=@YES;
    assert(SGDJBriefFillEnd(timed,SGDJRoll,.5,20)==11.);
    brief[@"tempoStep"]=@.17;
    assert([SGDJPick(timed,@{},NO) isEqual:@"Beat Roll"]);
    brief[@"shortFillEnd"]=@11.11;
    assert([SGDJPick(timed,@{},NO) isEqual:@"Long Blend"]);
    brief[@"shortFillEnd"]=@11.; brief[@"voiceRowsB"]=@0;
    assert(!SGDJBriefFillEnd(timed,SGDJGate,.5,20));
    NSMutableDictionary *slow=[timed mutableCopy];
    NSMutableDictionary *partial=[brief mutableCopy];
    slow[@"dj"]=partial; slow[@"isBeatmatched"]=@YES; slow[@"mixBeatSeconds"]=@.625;
    partial[@"gateHalfBeat"]=@YES; partial[@"shortFillPulse"]=@.625; partial[@"voiceRowsB"]=@12;
    partial[@"shortFillEnd"]=@18.4375; // 59 eighth notes, a late response
    assert(SGDJBriefFillEnd(slow,SGDJGate,.625,20)==18.4375);
    assert(!SGDJBriefFillEnd(slow,SGDJRoll,.625,20));
    assert(!SGDJBriefFillEnd(slow,SGDJGate,.625,19.5));
    assert(!SGDJBriefFillEnd(slow,SGDJGate,.62,20));
    slow[@"isBeatmatched"]=@NO;
    assert(!SGDJBriefFillEnd(slow,SGDJGate,.625,20));
    brief[@"voiceRowsB"]=@12; brief[@"measuredVoice"]=@YES;
    assert(!SGDJBriefFillEnd(timed,SGDJRoll,.5,20));
    timed[@"dj"]=details;
    NSDictionary *automatic=@{@"style":@"Automatic"};
    timed[@"mixBeatSeconds"]=@.5;
    details[@"measuredVoice"]=@YES;details[@"doubleDrop"]=@YES;
    NSString *live=SGDJPlayableStyle(timed,automatic,NO);
    assert([live isEqual:@"Double Drop"] && SGDJRenderChoice(timed,automatic,live)==SGDJTwinDrop);
    assert(SGDJRenderChoice(timed,automatic,@"Bass Swap")==SGDJDry);
    assert(SGDJRenderChoice(timed,automatic,@"Extended Mashup")==SGDJDry);
    assert(SGDJRenderChoice(timed,@{@"style":@"Bass Swap"},@"Bass Swap")==SGDJBassExchange);
    details[@"doubleDrop"]=@NO;details[@"hook"]=@YES;details[@"voice"]=@.6;
    assert([SGDJPlayableStyle(timed,automatic,NO) isEqual:@"Hook Swap"]);
    details[@"hook"]=@NO;details[@"energy"]=@(-.45);details[@"echoRoom"]=@NO;
    assert([SGDJPlayableStyle(timed,automatic,NO) isEqual:@"Acapella Bridge"]);
    details[@"unsafe"]=@YES;
    assert(SGDJRenderChoice(timed,automatic,@"Acapella Bridge")==SGDJDry);
    assert(![SGDJPick(pair,@{@"recent":@[@"Drop Mix",@"Drop Mix"]},NO) isEqual:@"Drop Mix"]);
    // On a native fade a confirmed clear belt of music can carry a
    // sweep. Space on one song alone is not evidence on both sources.
    {
        NSMutableDictionary *v=[@{@"voiceRowsA":@28,@"voiceRowsB":@37,@"bpmA":@120.,@"bpmB":@157.,
            @"sweepRoom":@YES,@"captureVoice":@0.,@"fillVoice":@0.,@"smoothEQ":@YES,
            @"gainPolicy":@"phrase-power",@"tempoStep":@.39} mutableCopy];
        NSMutableDictionary *p=[@{@"durationMs":@22000,@"transitionStyle":@"Long Blend",
            @"nativeRateA":@1,@"nativeOutgoingCueReadback":@YES,@"dj":v} mutableCopy];
        NSDictionary *autoChoice=@{@"style":@"Automatic"};
        assert([SGDJPick(p,autoChoice,NO) isEqual:@"High Pass Sweep"]);
        assert([SGDJPick(p,@{@"recent":@[@"High Pass Sweep"]},NO) isEqual:@"Long Blend"]);
        v[@"tempoStep"]=@(-.33);
        assert([SGDJPick(p,autoChoice,NO) isEqual:@"Low Pass Sweep"]);
        v[@"voiceRowsB"]=@0;
        assert([SGDJPick(p,autoChoice,NO) isEqual:@"Long Blend"]);
        v[@"voiceRowsB"]=@37;v[@"unsafe"]=@YES;
        assert([SGDJPick(p,autoChoice,NO) isEqual:@"Long Blend"]);
        v[@"unsafe"]=@NO;p[@"nativeOutgoingCueReadback"]=@NO;
        assert([SGDJPick(p,autoChoice,NO) isEqual:@"Long Blend"]);
        p[@"nativeOutgoingCueReadback"]=@YES;v[@"sweepRoom"]=@NO;v[@"releaseRoom"]=@YES;
        assert([SGDJPick(p,autoChoice,NO) isEqual:@"Reverb Out"]);
        v[@"releaseRoom"]=@NO;v[@"sweepRoom"]=@YES;v[@"tempoStep"]=@0.;
        p[@"mixBeatSeconds"]=@.5;
        assert([SGDJPick(p,autoChoice,NO) isEqual:@"Flanger"]);
        v[@"echoRoom"]=@YES;
        assert([SGDJPick(p,autoChoice,NO) isEqual:@"Dub Delay"]);
        v[@"openIntro"]=@YES;v[@"tempoStep"]=@.32;
        assert([SGDJPick(p,autoChoice,NO) isEqual:@"Pan Bounce"]);
        v[@"gapInBoth"]=@YES;v[@"captureVoice"]=@.52;
        assert(![SGDJRanked(p,autoChoice,NO) containsObject:@"Beat Roll"]);
        assert([SGDJPick(p,@{@"style":@"Beat Roll"},NO) isEqual:@"Beat Roll"]);
        assert([SGDJPick(p,autoChoice,NO) isEqual:@"Gate Chop"]);
        v[@"captureVoice"]=@0.;
        assert([SGDJPick(p,autoChoice,NO) isEqual:@"Beat Roll"]);
    }
    {
        NSMutableDictionary *m=[@{@"motionEnd":@9.5,@"motionPulse":@.5,@"beforePickup":@YES,
            @"voiceRowsA":@0,@"voiceRowsB":@27,@"bpmA":@120.,@"bpmB":@155.,
            @"tempoStep":@.37,@"smoothEQ":@YES,@"gainPolicy":@"phrase-power",@"partialPhrases":@YES} mutableCopy];
        NSMutableDictionary *p=[@{@"durationMs":@20000,@"transitionStyle":@"Long Blend",
            @"nativeOutgoingCueReadback":@YES,@"nativeRateA":@1,@"dj":m} mutableCopy];
        assert([SGDJPick(p,@{},NO) isEqual:@"Pan Bounce"]);
        assert(SGDJMotionEnd(p,SGDJPanning,.5,20.)==9.5);
        for (SGDJAccent k=SGDJDrop;k<SGDJRenderModeCount;++k) {
            if (k==SGDJHighPass || k==SGDJLowPass || k==SGDJPanning || k==SGDJFlange) continue;
            assert(!SGDJMotionEnd(p,k,.5,20.));
        }
        assert(!SGDJMotionEnd(p,SGDJPanning,.51,20.));
        assert(!SGDJMotionEnd(p,SGDJPanning,.5,14.));
        m[@"motionEnd"]=@9.23;
        assert([SGDJPick(p,@{},NO) isEqual:@"Long Blend"]);
        m[@"motionEnd"]=@9.5;m[@"bpmB"]=@91.;m[@"tempoStep"]=@(-.4);
        assert([SGDJPick(p,@{},NO) isEqual:@"Low Pass Sweep"]);
        m[@"beforePickup"]=@NO;
        assert([SGDJPick(p,@{},NO) isEqual:@"Long Blend"]);
        m[@"voiceRowsB"]=@0;m[@"voiceRowsA"]=@17;m[@"tempoStep"]=@.35;m[@"bpmB"]=@153.;
        assert([SGDJPick(p,@{},NO) isEqual:@"High Pass Sweep"]);
        m[@"tempoStep"]=@.6;
        assert([SGDJPick(p,@{},NO) isEqual:@"Long Blend"]);
        m[@"tempoStep"]=@.05;
        assert([SGDJPick(p,@{},NO) isEqual:@"Flanger"]);
        p[@"observationOnly"]=@YES;
        assert([SGDJPick(p,@{},NO) isEqual:@"Long Blend"]);
        p[@"observationOnly"]=@NO;m[@"voiceRowsA"]=@0;
        assert([SGDJPick(p,@{},NO) isEqual:@"Long Blend"]);
    }
    // No track identifier lottery or selection of unavailable layers.
    for (int i=0;i<100;i++) {
        NSMutableDictionary *copy=[pair mutableCopy];copy[@"nextURI"]=@(i).stringValue;
        assert([SGDJPick(copy,@{},NO) isEqual:@"Drop Mix"]);
    }
    NSMutableSet *seen=[NSMutableSet set];
    for (NSString *name in SGDJStyles()) if (SGDJKind(name)) {
        assert([SGDJPick(pair,@{@"style":name},NO) isEqual:name]);
        [seen addObject:@(SGDJKind(name))];
    }
    assert(seen.count==SGDJAccentCount-1);
    NSMutableDictionary *layers=[pair mutableCopy];
    layers[@"dj"]=@{@"voice":@.65,@"doubleDrop":@YES,@"hook":@YES};
    assert(![SGDJRanked(layers,@{},YES) containsObject:@"Extended Mashup"]);
    for (NSString *name in SGDJStyles()) if (SGDJStemKind(name)) {
        assert([SGDJPick(layers,@{@"style":name},YES) isEqual:name]);
        assert(![SGDJPick(layers,@{@"style":name},NO) isEqual:name]);
    }
    assert(!SGDJAccentSchedule(SGDJFake,NAN,0,10).kind);
    assert(!SGDJAccentSchedule(SGDJRoll,.5,9,10).kind);
    assert(SGDJAccentPeriod(@{@"dj":@{@"bpmA":@120}})==.5);
    assert(SGDJAccentPeriod(@{@"dj":@{@"bpmA":@0}})==0);
    assert(SGDJAccentPeriod(@{@"mixBeatSeconds":@.4,@"dj":@{@"bpmA":@120}})==.4);
    NSMutableSet *arrangements=[NSMutableSet set];
    for (NSString *name in SGDJStyles()) if (SGDJBusArrangement(name)) {
        NSDictionary *profile=@{@"style":name};
        assert(!SGDJPlayableArrangement(pair,profile));
        NSMutableDictionary *verified=[pair mutableCopy];
        verified[@"nativeOutgoingCueReadback"]=@YES;
        assert(SGDJPlayableArrangement(verified,profile)==SGDJBusArrangement(name));
        assert([SGDJPlayableStyle(verified,profile,NO) isEqual:name]);
        verified[@"observationOnly"]=@YES;
        assert(!SGDJPlayableArrangement(verified,profile));
        [arrangements addObject:@(SGDJBusArrangement(name))];
    }
    assert(arrangements.count==7);
    assert(!SGDJAccentSchedule(SGDJAccentCount,.5,0,16).kind);
    assert(!SGDJAccentSchedule(SGDJLayerLong,.5,15.5,16).kind);
    for (int k=1;k<SGDJRenderModeCount;k++) {
        if (k==SGDJAccentCount) continue;
        unsigned n=44100*5;
        float *a=calloc(n*2,sizeof(float)), *b=calloc(n*2,sizeof(float));
        for (unsigned j=0;j<n*2;j++) a[j]=b[j]=.32*sin(j*.007)+.13*cos(j*.111);
        SGDJAccentPlan plan=SGDJAccentSchedule((SGDJAccent)k,.47,0,4.4);
        assert(SGDJAccentPreview(a,n,44100,plan,1));
        assert(SGDJAccentPreview(b,n,44100,plan,.5));
        for (unsigned j=0;j<n*2;j++) {
            float dry=.32*sin(j*.007)+.13*cos(j*.111);
            assert(fabs(b[j]-(dry+a[j])*.5)<.00001);
        }
        free(a); free(b);
    }
    puts("PASS 14 bus effects and 7 stereo arrangements x 2 rates x 2 layouts, intensity, interruption, deterministic choice, stem eligibility");
    testStemClock(44100);testStemClock(48000);testLayers();
    return 0;
} }
