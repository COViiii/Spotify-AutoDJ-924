#pragma once
#include <math.h>
#include <stdbool.h>
#include <stddef.h>

typedef enum { SGStemNone, SGStemDoubleDrop, SGStemHookSwap, SGStemBridge, SGStemExtended, SGStemMashup } SGStemMode;
static inline float SGStemRamp(double t,double a,double b) {
    float x=fmin(1.,fmax(0.,(t-a)/(b-a)));
    return x*x*(3-2*x);
}
// Both sources have four planar channels: mix L/R then the separated vocal L/R.
// Offline only. Return interleaved stereo with one lead and a single sub bass.
static inline bool SGStemRender(const float *a,const float *b,size_t stride,size_t n,
    double beat,double pivot,SGStemMode mode,float depth,float *out) {
    if (!a || !b || !out || !n || n>stride || !(beat>=.30 && beat<=.94) ||
        !(pivot>=beat && pivot<n/44100.-beat) || !(depth>0 && depth<=1) ||
        mode<SGStemDoubleDrop || mode>SGStemMashup) return false;
    double duration=n/44100.,leadPower=0,bedPower=0,replyPower=0;
    float bassA[2]={0},bassB[2]={0};
    for (size_t i=0;i<n;i++) {
        double t=i/44100.;
        float x=SGStemRamp(t,pivot-.08,pivot+.015);
        float swap=SGStemRamp(t,pivot-.035,pivot+.02);
        float fade=SGStemRamp(t,.08*duration,.9*duration);
        float va=1-x,vb=x,ma=1-fade,mb=fade;
        switch (mode) {
            case SGStemDoubleDrop:
                ma=1-.32f*x-.68f*SGStemRamp(t,pivot+2*beat,pivot+6*beat);
                mb=.73f*SGStemRamp(t,pivot-.08,pivot+.018)+.27f*SGStemRamp(t,pivot+2*beat,pivot+6*beat);
                break;
            case SGStemHookSwap:
                ma=1-SGStemRamp(t,pivot-4*beat,pivot+2*beat);
                mb=1-ma;
                va=1-SGStemRamp(t,pivot-.14,pivot-.04);
                vb=SGStemRamp(t,pivot-.035,pivot+.02);
                break;
            case SGStemBridge:
                ma=1-SGStemRamp(t,pivot-6*beat,pivot-3*beat);
                mb=SGStemRamp(t,pivot-beat,pivot+.02);
                swap=mb; va*=1.06f;
                break;
            case SGStemMashup: case SGStemExtended: {
                double entry=fmax(.25,fmin(pivot-2*beat,2*beat));
                mb=SGStemRamp(t,.02,entry); ma=1-mb; swap=mb;
                va=1.08f*(1-SGStemRamp(t,pivot-.18,pivot-.04));
                vb=SGStemRamp(t,pivot-.03,pivot+.04);
                break;
            }
            default: return false;
        }
        for (int c=0;c<2;c++) {
            size_t k=i+c*stride;
            float v=a[k+2*stride],w=b[k+2*stride],u=a[k]-v,z=b[k]-w;
            if (!isfinite(v+w+u+z)) return false;
            bassA[c]+=.01975f*(u-bassA[c]); bassB[c]+=.01975f*(z-bassB[c]);
            float upper=ma*(u-bassA[c])+mb*(z-bassB[c]);
            float bass=mode==SGStemBridge ? ma*bassA[c]+mb*bassB[c] : (1-swap)*bassA[c]+swap*bassB[c];
            float rendered=upper+bass+va*v+vb*w;
            float plain=(1-fade)*a[k]+fade*b[k];
            float mixed=plain+depth*(rendered-plain);
            // Preserve low-level detail and round only peaks above -2 dBFS.
            out[2*i+c]=fabsf(mixed)<.8f ? mixed : copysignf(.8f+.19f*tanhf((fabsf(mixed)-.8f)/.19f),mixed);
            leadPower+=va*va*v*v; bedPower+=mb*mb*z*z; replyPower+=vb*vb*w*w;
        }
    }
    return bedPower>n*.00001 && (mode==SGStemDoubleDrop ||
        (leadPower>n*.00001 && (mode!=SGStemHookSwap || replyPower>n*.00001)));
}
