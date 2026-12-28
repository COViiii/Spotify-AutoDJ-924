// When a page's scroll minimizes the glass bar and when it brings it back (TabBarMinimize.x), apart from
// UIKit so harness/tabbar/minimize-check.c runs it on the Mac.
//
// A scroll down of kSGRMinimizeTravel from where the page last turned minimizes the bar, and a scroll back up
// of kSGRExpandTravel expands it again anywhere in the list. A smaller change is a
// finger resting on the glass, not a scroll. Reaching the top always expands it. Pulling past either end is
// not counted, so the page springing back from its foot does not read as a scroll up, and a page with less
// than kSGRMinimizeRange to scroll leaves the bar as it is.
#include <CoreGraphics/CGBase.h>
#include <math.h>
#include <stdbool.h>

static const CGFloat kSGRMinimizeTravel = 24;
static const CGFloat kSGRExpandTravel = 12;
static const CGFloat kSGRMinimizeRange = 120;

// A list can rebase its offset as rows load or its insets change. Follow the
// finger independently so a short return drag can still restore the bar.
// Translation increases downward. A sideways shelf and inertial bounce do
// not count as a return drag.
typedef struct {
    CGFloat x, y;
} SGRMinimizeDrag;

static inline bool SGRReturnDrag(SGRMinimizeDrag *turn, CGFloat x, CGFloat y) {
    if (y <= turn->y) *turn = (SGRMinimizeDrag){x, y};
    CGFloat dy = y - turn->y;
    return dy >= kSGRExpandTravel && dy > fabs(x - turn->x);
}

typedef struct {
    CGFloat turn;     // where the scroll last turned: its lowest offset while expanded, its highest while minimized
    bool minimized;
} SGRMinimizeTrack;

// One step of a scroll: `offset` the content offset, `top` and `bottom` the least and most it rests at.
// The legacy capsule can opt out of expanding on a return drag.
static inline bool SGRMinimizeStepEx(SGRMinimizeTrack *track, CGFloat offset, CGFloat top, CGFloat bottom, bool expandsOnUp) {
    if (bottom - top < kSGRMinimizeRange) return track->minimized;
    offset = fmin(fmax(offset, top), bottom);
    // Content that got shorter pulls the page up with it: that is no scroll up.
    track->turn = fmin(fmax(track->turn, top), bottom);
    if (offset <= top + 1) {
        track->minimized = false;
        track->turn = offset;
    } else if (!expandsOnUp && track->minimized) {
        if (offset > track->turn) track->turn = offset;
    } else if (track->minimized ? offset > track->turn : offset < track->turn) {
        track->turn = offset;
    } else if (fabs(offset - track->turn) >= (track->minimized ? kSGRExpandTravel : kSGRMinimizeTravel)) {
        track->minimized = !track->minimized;
        track->turn = offset;
    }
    return track->minimized;
}

static inline bool SGRMinimizeStep(SGRMinimizeTrack *track, CGFloat offset, CGFloat top, CGFloat bottom) {
    return SGRMinimizeStepEx(track, offset, top, bottom, true);
}

// Interactive pre-minimize scroll progress (0 at rest, up to 1 right before SGRMinimizeStep flips to minimized)
// while expanded and scrolling down.
static inline CGFloat SGRMinimizeProgress(const SGRMinimizeTrack *track, CGFloat offset, CGFloat top, CGFloat bottom) {
    if (track->minimized || bottom - top < kSGRMinimizeRange) return 0;
    offset = fmin(fmax(offset, top), bottom);
    CGFloat turn = fmax(track->turn, top);
    if (offset <= top + 1 || offset <= turn) return 0;
    return fmin(1, fmax(0, (offset - turn) / kSGRMinimizeTravel));
}
