#pragma once
#include <math.h>
#include <stdint.h>

// The player can publish B and start advancing its clock before the audio
// reaches the outgoing cue. Use the last uninterrupted seconds of A as an
// independent clock for bus effects. This never advances or holds playback.
typedef struct {
    uint64_t control;
    double cue, first, last, at;
} SGDJAccentClock;

static inline void SGDJObserveAccentClock(SGDJAccentClock *c, uint64_t control,
                                          double cue, double position, double now) {
    if (!c) return;
    double left=cue-position;
    if (!(now>0. && isfinite(now) && isfinite(cue) && cue>0. && position>=0. &&
          left>=-.35 && left<=5.)) {
        *c=(SGDJAccentClock){0};
        return;
    }
    double at=now+left;
    // Position reads can repeat within a single event. A seek, a stall,
    // or an updated recipe requires fresh consecutive samples.
    if (!c->first || control!=c->control || cue!=c->cue || now<c->last ||
        now-c->last>.55 || fabs(c->at-at)>.075) {
        *c=(SGDJAccentClock){control,cue,now,now,at};
        return;
    }
    if (now-c->last<.025) return;
    c->last=now;
    c->at+=.25*(at-c->at);
}

static inline double SGDJAccentClockLead(const SGDJAccentClock *c, uint64_t control,
                                        double cue, double promoted, double now, double elapsed) {
    if (!c || !c->first || c->control!=control || c->cue!=cue || c->last-c->first<.30 ||
        !(promoted>=c->last && now>=promoted && now-promoted<=2. && elapsed>=0. && elapsed<=2.5)) return 0.;
    // The outgoing clock may vanish during the handoff. Bridge one extra
    // refresh interval only after a sustained, steady run.
    if (promoted-c->last>(c->last-c->first>=1.25 ? .72 : .60)) return 0.;
    double correction=c->at-now+elapsed;
    return correction>=.04 && correction<=1.55 ? correction : 0.;
}

// A's pre-roll clock advances in source seconds. On a small verified
// beatmatch the planner expresses its fill in B's beat units. Count A's
// beats on the output bus without changing playback speed on either deck.
static inline double SGDJSourcePulseScale(double lead, double rateA, double rateB,
                                         double pulse, int beatmatched) {
    if (!beatmatched || !(lead>0. && lead<=1.55 && rateB==1. && fabs(rateA-1.)<=.035 &&
        pulse>=.20 && pulse<=.94 && pulse*rateA>=.20 && pulse*rateA<=.94)) return 1.;
    return rateA;
}
