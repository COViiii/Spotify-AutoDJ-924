// When a page's scroll minimizes the tab bar and brings it back (SGRMinimizeStep). `make check` runs it.
#include <assert.h>
#include <stdio.h>
#include "MinimizeStep.h"

// A page from -100 (its top, under a 100 pt header inset) to 2000.
static bool step(SGRMinimizeTrack *t, CGFloat offset) { return SGRMinimizeStep(t, offset, -100, 2000); }

int main(void) {
    SGRMinimizeTrack t = {-100, false};
    SGRMinimizeTrack bounce = {-140, false};
    assert(SGRMinimizeProgress(&bounce, -94, -100, 2000) == 0.25); // clamps pre-overscroll turn to top
    assert(SGRMinimizeProgress(&t, -88, -100, 2000) == 0.5); // half way to the 24pt threshold: 50% pre-minimize squish
    assert(!step(&t, -90));          // a little way down: a finger resting
    assert(!step(&t, -77));
    assert(step(&t, -76));           // 24 down from the top: minimized
    assert(SGRMinimizeProgress(&t, -76, -100, 2000) == 0);   // once minimized, squish resets to 0
    assert(step(&t, 600));           // further down
    assert(step(&t, 591));           // a jitter back up is not a scroll up
    assert(!step(&t, 590));          // 10 back up from the lowest point, mid-list: expanded
    assert(!step(&t, 576));
    assert(!step(&t, 560));
    assert(step(&t, 584));           // down again from where it turned
    assert(step(&t, 2000));          // the foot
    assert(step(&t, 2080));          // pulled past it
    assert(step(&t, 2000));          // springing back is not a scroll up
    assert(!step(&t, -100));         // the top always expands
    assert(!step(&t, -140));         // pulled past the top

    // The page got shorter under a minimized bar and was pulled up with it: no scroll up. One after that is.
    SGRMinimizeTrack c = {0, false};
    assert(SGRMinimizeStep(&c, 1000, 0, 1000));
    assert(SGRMinimizeStep(&c, 960, 0, 960));
    assert(!SGRMinimizeStep(&c, 936, 0, 960));

    SGRMinimizeTrack s = {0, false}; // a page with almost nothing to scroll
    assert(!SGRMinimizeStep(&s, 80, 0, 100));
    s.minimized = true;              // and one that cannot scroll leaves a minimized bar minimized
    assert(SGRMinimizeStep(&s, 0, 0, 100));
    // A return drag starts reopening immediately even on a rebased list.
    SGRMinimizeDrag turn = {190, 620, SGRUndecided};
    assert(SGRDragStep(&turn, 190, 615) == SGRUndecided);
    assert(SGRDragStep(&turn, 192, 405) == SGRForward);
    assert(SGRDragStep(&turn, 192, 414) == SGRForward);
    assert(SGRDragStep(&turn, 192, 415) == SGRReturning);
    assert(SGRDragStep(&turn, 190, 540) == SGRReturning);
    assert(SGRDragStep(&turn, 190, 531) == SGRReturning);
    assert(SGRDragStep(&turn, 190, 530) == SGRForward);
    assert(SGRDragStep(&turn, 190, 542) == SGRReturning);
    turn = (SGRMinimizeDrag){0};
    assert(SGRDragStep(&turn, 70, 20) == SGRHorizontal);
    assert(SGRDragStep(&turn, 90, 120) == SGRHorizontal);
    turn = (SGRMinimizeDrag){0};
    assert(SGRDragStep(&turn, 1, 9) == SGRUndecided);
    assert(SGRDragStep(&turn, 2, 10) == SGRReturning);
    SGRMinimizeTrack footer = {2000, true};
    assert(step(&footer, 2017));
    assert(step(&footer, 2000));
    assert(step(&footer, 1991));
    assert(!step(&footer, 1990));
    assert(!step(&footer, 2010)); // bottom bounce after expanding is only 10 pt

    // The legacy capsule still honors an explicit opt-out.
    SGRMinimizeTrack h = {-100, false};
    assert(SGRMinimizeStepEx(&h, -70, -100, 2000, false));   // minimized going down
    assert(SGRMinimizeStepEx(&h, 800, -100, 2000, false));
    assert(SGRMinimizeStepEx(&h, 700, -100, 2000, false));   // up 100: still minimized
    assert(SGRMinimizeStepEx(&h, 300, -100, 2000, false));
    assert(SGRMinimizeStepEx(&h, -60, -100, 2000, false));   // near the top, not at it
    assert(!SGRMinimizeStepEx(&h, -100, -100, 2000, false)); // the top
    assert(SGRMinimizeStepEx(&h, -60, -100, 2000, false));   // and down again minimizes
    puts("minimize-check: ok");
    return 0;
}
