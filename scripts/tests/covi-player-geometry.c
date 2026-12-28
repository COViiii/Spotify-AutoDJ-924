#include <assert.h>
#include <math.h>
#include <stdio.h>
#include "../../tweak/Sources/Redesigned/Player/CoviPlayerMetrics.h"

int main(void) {
    // Width, height and target centers measured from the supplied framed
    // screenshot, with the bezel excluded. Allow one point for rounding.
    const double refs[][6] = {
        {375, 812, 516, 598, 739, 102},
        {402, 874, 555, 644, 795, 109},
        {440, 956, 607, 704, 870, 120}
    };
    for (int i = 0; i < 3; ++i) {
        const double *r = refs[i];
        double progress = r[1] - 234, play = r[1] - 166;
        CoviRowGaps gaps = CoviGaps(r[1], progress, play, 200);
        assert(fabs(progress - gaps.above - gaps.below - r[2]) <= 1);
        assert(fabs(play - gaps.below - r[3]) <= 1);
        assert(fabs(CoviFooterCenter(r[1], 34) - r[4]) <= 1);
        assert(fabs(CoviTransportReach(r[0], r[0]-64) - r[5]) <= 1);
        double volume = CoviVolumeCenter(r[1], play - gaps.below + 32, CoviFooterCenter(r[1], 34) - 14);
        assert(fabs(volume - .84 * r[1]) <= 1);
        for (int room = -4; room <= 210; ++room) {
            CoviRowGaps a = CoviGaps(r[1], progress, play, room);
            assert(a.above >= 0 && a.below >= 0 && a.above + a.below <= fmax(room, 0));
            CoviRowGaps b = CoviGaps(r[1], (progress-a.above-a.below)+a.above+a.below,
                                         (play-a.below)+a.below,room);
            assert(a.above == b.above && a.below == b.below);
        }
    }
    puts("PASS portrait geometry: compact, standard, Max and constrained cover space");
}
