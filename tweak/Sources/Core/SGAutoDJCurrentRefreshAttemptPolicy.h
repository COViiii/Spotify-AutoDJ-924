#import <Foundation/Foundation.h>
#include <math.h>

// A single extra Core admission is allowed only after the first, read-only
// native-next-map capture. This gate is shared with the adapter regression
// harness so timeouts and unknown outcomes can never become retries.
static inline BOOL SGAutoDJCurrentRefreshMayConsumeCapturedNextWitness(
    NSDictionary *result, BOOL restoration, NSUInteger attempt, double now, double deadline) {
    return !restoration && attempt == 1 && [result isKindOfClass:NSDictionary.class] &&
        [result[@"reason"] isEqual:@"native-next-witness-captured-retry-required"] &&
        ![result[@"invoked"] isEqual:@YES] && ![result[@"acceptanceUnknown"] isEqual:@YES] &&
        isfinite(now) && isfinite(deadline) && now < deadline;
}
