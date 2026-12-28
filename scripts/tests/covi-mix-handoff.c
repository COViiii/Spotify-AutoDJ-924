#include <assert.h>
#include <stdio.h>
#include "../../tweak/Sources/Shared/Player/SGPresentationClock.h"
#include "../../tweak/Sources/Shared/AutoMix/SGAutoDJPresentationGrace.h"

static int checks;
#define CHECK(x) do { ++checks; assert(x); } while (0)

int main(void) {
    // Last sample and source length of a 20 s recipe that instead played to the end.
    SGAutoDJOutgoingTail end=SGAutoDJObserveTail(300.,195.59,195.666,1.);
    CHECK(SGAutoDJOutgoingSpent(end,300.08,300.24,0));
    CHECK(!SGAutoDJOutgoingSpent(end,300.08,300.24,1));
    CHECK(!SGAutoDJOutgoingSpent(end,302.1,303.,0));
    CHECK(!SGAutoDJOutgoingSpent(end,299.,300.,0));
    CHECK(!SGAutoDJOutgoingSpent(end,300.08,300.,0));
    CHECK(!SGAutoDJOutgoingSpent(end,300.08,NAN,0));
    CHECK(!SGAutoDJOutgoingSpent((SGAutoDJOutgoingTail){0},300.08,300.24,0));
    CHECK(!SGAutoDJOutgoingSpent(SGAutoDJObserveTail(300.,NAN,195.,1.),300.1,301.,0));
    CHECK(!SGAutoDJOutgoingSpent(SGAutoDJObserveTail(300.,195.,195.,0.),300.1,301.,0));
    CHECK(!SGAutoDJOutgoingSpent(SGAutoDJObserveTail(300.,195.,0.,1.),300.1,301.,0));
    CHECK(!SGAutoDJOutgoingSpent(SGAutoDJObserveTail(300.,210.,195.,1.),300.1,301.,0));
    CHECK(!SGAutoDJOutgoingSpent(SGAutoDJObserveTail(300.,0.,195.,1.),300.1,600.,0));
    // Freeze, load, then move. No cover change from a clock tick alone.
    SGAutoDJIncomingClock b={0};
    CHECK(!SGAutoDJIncomingMoving(&b,300.08,0.,0));
    CHECK(!SGAutoDJIncomingMoving(&b,300.18,0.,1));
    CHECK(!SGAutoDJIncomingMoving(&b,300.28,0.,1));
    CHECK(!SGAutoDJRevealAtCrossover(0,1,0,0.,0.,20.,20.,.20,.5));
    int moving=SGAutoDJIncomingMoving(&b,300.39,.11,1);
    CHECK(moving);
    CHECK(SGAutoDJRevealAtCrossover(moving,SGAutoDJOutgoingSpent(end,300.08,300.39,0),
        0,.11,0.,20.,20.,.31,.50));
    // An early promotion or a measured overlap keeps the musical crossover.
    SGAutoDJOutgoingTail full=SGAutoDJObserveTail(300.,175.55,195.666,1.);
    CHECK(!SGAutoDJOutgoingSpent(full,300.08,309.95,0));
    CHECK(!SGAutoDJRevealAtCrossover(1,0,0,9.99,0.,20.,20.,9.99,.50));
    CHECK(SGAutoDJRevealAtCrossover(1,0,0,10.01,0.,20.,20.,10.01,.50));
    CHECK(!SGAutoDJRevealAtCrossover(1,0,0,14.99,5.,25.,20.,9.99,.50));
    CHECK(SGAutoDJRevealAtCrossover(1,0,0,15.01,5.,25.,20.,10.01,.50));
    CHECK(!SGAutoDJRevealAtCrossover(1,0,-1,13.,0.,20.,20.,13.,.50));
    CHECK(!SGAutoDJOutgoingSpent(SGAutoDJObserveTail(300.,193.,195.,.5),300.1,303.,0));
    CHECK(SGAutoDJOutgoingSpent(SGAutoDJObserveTail(300.,193.,195.,2.),300.1,301.1,0));
    // The player's own clock may have more information than the receipt.
    SGPresentationClock display={0};
    SGPresentationClockObserve(&display,207.93,207.80,300.,1.,false,false);
    CHECK(ceil(display.duration-SGPresentationClockPosition(&display,300.05))==1.);
    CHECK(ceil(display.duration-SGPresentationClockPosition(&display,300.18))==0.);
    SGPresentationClockReset(&display);
    SGPresentationClockObserve(&display,207.93,187.90,300.,1.,false,false);
    SGPresentationClockObserve(&display,188.,187.98,300.08,1.,false,false);
    CHECK(display.duration==207.93);
    CHECK(SGPresentationClockPosition(&display,310.0)<display.duration);
    SGPresentationClockPause(&display,310.0);
    CHECK(SGPresentationClockPosition(&display,330.0)<display.duration);
    printf("%d handoff checks passed\n", checks);
}
