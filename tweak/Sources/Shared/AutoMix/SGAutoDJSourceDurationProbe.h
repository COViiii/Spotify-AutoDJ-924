#import <Foundation/Foundation.h>
@protocol SGAutoDJNativeTransport;
// Verified Spotify TRACK_V4 source lengths. Presentation duration/position stay
// untouched; this does not infer a source-position transform or trim permission.
FOUNDATION_EXPORT NSDictionary *SGAutoDJVerifiedSourceBounds(NSDictionary *snapshot,double now);
FOUNDATION_EXPORT NSDictionary *SGAutoDJDiagnosticSourceBounds(NSDictionary *snapshot,double now);
@interface SGAutoDJSourceDurationProbe : NSObject
- (instancetype)initWithSnapshot:(NSDictionary *(^)(void))snapshot clock:(double (^)(void))clock
                      request:(NSData *(^)(NSArray<NSString *> *uris))request;
@property(nonatomic,copy) dispatch_block_t didUpdate;
- (void)setTransport:(id<SGAutoDJNativeTransport>)transport;
// Main only. Explicit arm binds exactly the CURRENT full pair. It never follows
// promotion or retries a changed identity. Any failure remains requested-but-
// unavailable until explicit rearm/stop, so runtime cannot silently use UI bounds.
- (BOOL)armCurrentPair:(NSString **)error;
// Automatically bind/fetch the exact live pair early during playback.
- (void)observeAutomatically;
- (void)invalidate;
- (void)stop;
- (void)tick;
- (NSDictionary *)augmentSnapshot:(NSDictionary *)snapshot;
- (NSDictionary *)status;
@end
