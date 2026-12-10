#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^SGAutoDJAutoplayHandoffCompletion)(NSDictionary *result);

// Main-thread handoff for one exact autoplay A→B occurrence. `snapshot` must
// return a fresh local playback snapshot whenever called. Completion is always
// delivered on main, exactly once. This adapter never claims render/effect proof.
FOUNDATION_EXPORT void SGAutoDJAutoplaySubmitRecipe(
    NSDictionary *candidate,
    NSDictionary * _Nullable (^snapshot)(void),
    SGAutoDJAutoplayHandoffCompletion completion);

NS_ASSUME_NONNULL_END
