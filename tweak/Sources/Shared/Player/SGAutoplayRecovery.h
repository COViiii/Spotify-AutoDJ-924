// One conservative attempt per playback occurrence, entirely on main. The
// adapter reads Spotify's own player twice. Neither the UI nor this policy
// can move, replace, skip, or remove a track.
#import <Foundation/Foundation.h>

typedef void (^SGAutoplayRead)(void (^reply)(BOOL empty, NSString *revision));

@interface SGAutoplayRecovery : NSObject
// Required adapter methods. The observation key includes the player, session,
// context, occurrence and account. No account or track data is persisted.
@property (nonatomic, copy) BOOL (^current)(NSArray *key);
@property (nonatomic, copy) SGAutoplayRead readQueue;
@property (nonatomic, copy) void (^request)(BOOL (^valid)(void), void (^reply)(NSString *song));
@property (nonatomic, copy) void (^append)(NSString *song);
@property (nonatomic, copy) void (^after)(NSTimeInterval seconds, dispatch_block_t fire);
@property (nonatomic, readonly) BOOL waiting;
- (void)observe:(NSArray *)key playing:(BOOL)active populated:(BOOL)populated;
- (void)cancel;
@end
