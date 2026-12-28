#pragma once
#include <math.h>
#include <stdlib.h>

// At most five seconds of positive 10 ms energy differences, oldest first.
// The onset in x[n-1] is centred half a bin before the last completed bin
// boundary. "until" measures from that boundary to the scheduled dry beat.
// Fold only the known outgoing tempo. An ambiguous half-beat, a single loud
// kick, or a peak beyond the allowed range must keep the musical cue intact.
static inline int SGDJPhaseBins(const float *x, unsigned n, double beat, double until, double limit) {
    if (!x || n<200 || n>500 || !(beat>=.30 && beat<=.94) || !(until>=0 && until<=.36) ||
        !(limit>=.01 && limit<=.18)) return 0;
    int width=(int)floor(beat*50.);
    int center[8],count=0;
    for (int k=1;k<=8;k++) {
        int i=(int)floor(n+100.*(until-k*beat));
        // Use the same set of complete beats for every candidate phase.
        if (i-width>=2 && i+width+2<(int)n) center[count++]=i;
    }
    if (count<4) return 0;
    float scores[95],sum=0,raw=0,peak=0;
    int best=0;
    for (int j=-width;j<=width;j++) {
        float total=0,outlier=0;
        for (int b=0;b<count;b++) {
            const float *p=x+center[b]+j;
            float onset=.60f*p[0]+.28f*(p[-1]+p[1])+.13f*(p[-2]+p[2]);
            total+=onset;
            outlier=fmaxf(outlier,onset);
        }
        raw+=total;
        float score=total-outlier;
        scores[j+width]=score;
        sum+=score;
        if (score>peak) { peak=score; best=j; }
    }
    int size=2*width+1;
    if (!(peak>.0005f && peak*size>2.3f*sum) || !best ||
        abs(best)>.42*beat*100. || abs(best)>limit*100.+1e-6) return 0;
    for (int j=-width;j<=width;j++) {
        int distance=j>best?j-best:best-j;
        if (distance>4 && size-distance>4 && peak<=1.32f*scores[j+width]) return 0;
    }
    float threshold=1.3f*raw/(size*count);
    int hits=0;
    for (int b=0;b<count;b++) {
        const float *p=x+center[b]+best;
        if (.60f*p[0]+.28f*(p[-1]+p[1])+.13f*(p[-2]+p[2])>threshold) hits++;
    }
    return hits>=4 ? best : 0;
}
