#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
// Source-clock seconds. A missing feature supplies no musical evidence.
// The planner can read while a different recording is being analyzed.
NSDictionary *_Nullable SGAutoDJMusicMapForTrack(NSString *uri, double sourceDuration);
void SGAutoDJPrecomputeMatchedEdges(NSString *uri, double duration);
BOOL SGAutoDJMusicMapAvailable(void);
BOOL SGAutoDJMusicMapMatchesFile(NSString *uri, NSString *path);
typedef NS_ENUM(NSInteger, SGAutoDJMusicMapRequest) {
    SGMusicMapDeferred, SGMusicMapStarted, SGMusicMapPending, SGMusicMapCached
};
SGAutoDJMusicMapRequest SGAutoDJAnalyzeMatchedMusic(NSString *uri, NSString *path, NSDictionary *fileIdentity,
                                 double sourceMinusFileSeconds, double sourceDuration);
extern NSNotificationName const SGAutoDJMusicMapDidChangeNotification;
NSDictionary *_Nullable SGDJMatchedFile(NSString *uri);
NS_ASSUME_NONNULL_END
