#import <Foundation/Foundation.h>
@protocol SGAutoDJNativeTransport;
// Strict, bounded GetQueue decoder. NEXT_TRACKS alone supplies canonical evidence.
// Maps are validated completely and discarded. Output contains identity/mode only;
// queueRevision is a lossless decimal uint64 string, never used for ordering.
FOUNDATION_EXPORT NSDictionary *SGAutoDJQueueWitnessDecode(NSData *response, NSString *currentURI,
    NSString *currentUID, NSString **error);
// All observer methods and properties are main-thread only; transport replies may arrive anywhere.
@interface SGAutoDJQueueWitness : NSObject
- (instancetype)initWithSnapshot:(NSDictionary *(^)(void))snapshot clock:(double (^)(void))clock;
@property(nonatomic,copy) dispatch_block_t didUpdate; // Main, accepted fresh witness only; reentry safe.
- (void)setTransport:(id<SGAutoDJNativeTransport>)transport;
// MUST run before every write/cancel: generation advances even in unchanged scope,
// old read is canceled, and an old callback cannot repopulate the cache.
- (void)invalidate;
- (void)tick;
// Main-thread only. Copies ONLY existing trackRecords canonicalMode fields.
// Never creates records, replaces metadata, or treats no matching UID as absence.
- (NSDictionary *)augmentSnapshot:(NSDictionary *)snapshot;
- (NSDictionary *)status;
@end
