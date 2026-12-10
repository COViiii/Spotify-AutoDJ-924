#import <Foundation/Foundation.h>

// Source-timed singing intervals for control-thread ranking. Exact track ID only.
// weight is 1 for source word timing, .5 for explicit line timing with estimated word placement.
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, NSNumber *> *> *
SGKaraokeVocalPhrasesSnapshotForTrack(NSString *trackID);
