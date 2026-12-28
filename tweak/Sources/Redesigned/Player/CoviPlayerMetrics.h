// Portrait Now Playing. The supplied reference has about 287 x 619 visible
// pixels inside its bezel. Fit the artwork and controls independently of the
// five-slot Spotify transport row. Never scale a whole control or its hit area.
#pragma once
#include <math.h>

static inline double CoviTransportReach(double screen, double row) {
    double wanted = screen >= 350 && screen <= 460 ? round(screen * .272) : 106;
    return fmax(row / 4, fmin(wanted, row / 3));
}

static inline double CoviFooterCenter(double h, double safeBottom) {
    return h - fmax(safeBottom + 20, round(h * .09));
}

static inline double CoviVolumeCenter(double h, double above, double below) {
    // Maintain at least a 44 pt band between the two sets of controls.
    if (below - above < 44) return (above + below) / 2;
    return fmin(below - 22, fmax(above + 22, round(h * .84)));
}

typedef struct { double above, below; } CoviRowGaps;

// Measure unspaced anchors so another layout pass converges on the same gaps.
// Spend the available height only once, protecting album art on short screens.
static inline CoviRowGaps CoviGaps(double h, double progress, double play, double space) {
    double total = fmax(0, fmin(round(space), round(progress - h * .635)));
    double below = fmin(total, fmax(0, round(play - h * .736)));
    return (CoviRowGaps){total - below, below};
}

#ifdef __OBJC__
#import <UIKit/UIKit.h>
static inline CGFloat CoviPortraitWidth(UIView *view) {
    CGRect frame = view.window ? view.window.bounds : UIScreen.mainScreen.bounds;
    CGFloat w = CGRectGetWidth(frame);
    return w >= 350 && w <= 460 && CGRectGetHeight(frame) >= 2 * w ? w : 0;
}
#endif
