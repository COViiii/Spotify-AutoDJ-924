#pragma once
#include <math.h>
#include <stdint.h>

// Linked stereo support for a dip *inside* a confirmed handoff. The renderer
// owns this state. No lookahead, sample buffering, resampling or gain on a
// single track. The reference is the recent programme level before promotion.
typedef struct {
    double average, reference, envelope, history, elapsed, duration, gain;
    uint64_t seen;
} SGDJMixBalance;

static inline double SGDJBalanceClamp(double x) {
    x=fmin(1.,fmax(0.,x));
    return x*x*(3.-2.*x);
}

// A single immutable word published from the transport thread. A value is
// consumed at most once. In particular a route change cannot replay it.
static inline uint64_t SGDJBalanceCommand(unsigned generation,double elapsed,double span) {
    if (!generation || !isfinite(elapsed) || !isfinite(span) || elapsed<0 || elapsed>4. ||
        span<8. || span>32.01 || elapsed>=span*.4) return 0;
    return ((uint64_t)generation<<32) | ((uint64_t)llround(span*1000.)<<16) |
           (uint64_t)llround(elapsed*1000.);
}

static inline double SGDJBalanceStep(SGDJMixBalance *s,uint64_t command,double power,double dt) {
    if (!isfinite(power) || power<0 || !isfinite(dt) || dt<=0 || dt>.100) {
        *s=(SGDJMixBalance){.seen=command,.gain=1.};
        return 1.;
    }
    if (command!=s->seen) {
        s->seen=command;
        s->reference=0.;
        // A quiet intro, a cold seek or a new output cannot supply a reference.
        if (command && s->history>=.85 && s->average>.0004 && s->average<.35) {
            s->reference=s->average;
            s->elapsed=(command&65535)*.001;
            s->duration=((command>>16)&65535)*.001;
            s->envelope=s->average;
        }
    }
    if (!s->history) { s->average=power; s->gain=1.; }
    s->history=fmin(3.,s->history+dt);
    s->average+=(power-s->average)*fmin(1.,dt/fmin(1.8,s->history));
    double wanted=1.;
    if (s->reference>0.) {
        double progress=s->elapsed/s->duration;
        // Gain returns faster than it builds, so a kick or a loud new vocal
        // regains its natural level quickly. Never chase a breakdown to zero.
        s->envelope+=(power-s->envelope)*fmin(1.,dt/(power>s->envelope ? .095 : .38));
        double window=SGDJBalanceClamp((progress-.09)/.21)*SGDJBalanceClamp((.93-progress)/.24);
        double signal=SGDJBalanceClamp((s->envelope-.000025)/.00032);
        double ratio=sqrt(s->reference/fmax(s->envelope,.000025));
        wanted+=window*signal*fmin(.62,fmax(0.,(ratio-1.15)*.56));
        s->elapsed+=dt;
        if (s->elapsed>=s->duration) s->reference=0.;
    }
    s->gain+=(wanted-s->gain)*fmin(1.,dt/(wanted>s->gain ? .26 : .055));
    if (s->gain<1.00001) s->gain=1.;
    return s->gain;
}

// Restrict the *added* level only. Preserve stereo balance and all existing
// samples at unity. An isolated peak must not clip or trigger a block jump.
static inline float SGDJBalanceScale(float l,float r,float extra) {
    float peak=fmaxf(fabsf(l),fabsf(r));
    if (peak<=.000001f || peak>=.98f || extra<=0.f) return 1.f;
    float headroom=.98f-peak;
    float added=peak*extra;
    if (added<=headroom*.5f) return 1.f+extra;
    float half=.5f*headroom;
    return 1.f+(headroom-half*half/added)/peak;
}
