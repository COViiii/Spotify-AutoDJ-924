#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Version-independent capability bitmask probed via Objective-C runtime signatures
// at startup. Allows future Spotify versions (9.2.x, 9.3.x+) to negotiate supported
// interfaces cleanly without scattering version-specific conditionals through runtime.
typedef NS_OPTIONS(NSUInteger, SGAutoDJAdapterCapabilities) {
    SGAutoDJAdapterCapabilityNone                = 0,
    SGAutoDJAdapterCapabilityDirectCore          = 1 << 0, // Verified native binary Core bridge
    SGAutoDJAdapterCapabilityTypedStateClient    = 1 << 1, // ESPContextPlayerClientImpl getState/updateContextTrack
    SGAutoDJAdapterCapabilityUpdateContextTrack  = 1 << 2, // Unary UpdateContextTrack RPC
    SGAutoDJAdapterCapabilityUpdateContextRebind = 1 << 3, // SPTEsperantoPlayer updateWithContext: / UpdateContext
    SGAutoDJAdapterCapabilitySetQueue            = 1 << 4, // Revision-guarded SetQueue RPC
    SGAutoDJAdapterCapabilityOrderedGetQueue     = 1 << 5, // Independent GetQueue witness readback
    SGAutoDJAdapterCapabilityLogicalPlaybackID   = 1 << 6, // SPTEsperantoPlayer logicalPlaybackIdentifier
    SGAutoDJAdapterCapabilityPlayerQueueObserver = 1 << 7, // Native player queue observer callback
};

// Explicit separation between transport receipt (ACK) and authoritative player confirmation.
// A 0-byte proto3 ESPResponseWithReasons{error=0} is AcknowledgedUnapplied, NEVER AppliedConfirmed.
typedef NS_ENUM(NSInteger, SGAutoDJWriteReceiptState) {
    SGAutoDJWriteReceiptNotSubmitted = 0,          // Stale identity skipped before RPC or unavailable client
    SGAutoDJWriteReceiptTransportRejected = 1,     // Non-zero ESPResponseWithReasons error, nil reply, or exception
    SGAutoDJWriteReceiptAcknowledgedUnapplied = 2, // Transport returned proto3 OK; waiting for fresh readback
    SGAutoDJWriteReceiptAppliedConfirmed = 3,      // Fresh post-ACK GetQueue / state readback matched exact payload
};

@interface SGAutoDJAdapterWriteReceipt : NSObject
@property(nonatomic, readonly) SGAutoDJWriteReceiptState state;
@property(nonatomic, readonly) NSUInteger rawReplyLength;
@property(nonatomic, readonly, copy, nullable) NSString *reason;
+ (instancetype)receiptWithState:(SGAutoDJWriteReceiptState)state
                  rawReplyLength:(NSUInteger)rawReplyLength
                          reason:(nullable NSString *)reason;
@end

// Supported-interface adapter contract between Spotify's player APIs and
// SGAutoDJStreamingRuntime. Implementations must never patch process memory,
// alter account/entitlement checks, or fabricate AppliedConfirmed receipts.
@protocol SGAutoDJPlayerAdapter <NSObject>
@property(nonatomic, readonly) SGAutoDJAdapterCapabilities capabilities;
@property(nonatomic, readonly, copy) NSString *adapterRevision;

// Submit a verified outgoing track metadata update via supported player interfaces.
// Must always invoke completion (never silently drop stale/missing replies).
- (BOOL)submitOutgoingTrackUpdate:(NSData *)request
                         snapshot:(NSDictionary *)snapshot
                       completion:(void (^)(NSData * _Nullable replyData, SGAutoDJAdapterWriteReceipt *receipt))completion
                         lifetime:(id _Nullable __autoreleasing * _Nullable)lifetime;

// Optional bounded single fallback when UpdateContextTrack returned proto3 OK
// (AcknowledgedUnapplied) and a fresh post-ACK GetQueue readback confirmed both-absent.
// Uses only supported player interfaces (e.g. SPTEsperantoPlayer.updateWithContext:).
@optional
- (BOOL)rebindUnappliedOutgoingContextForSnapshot:(NSDictionary *)snapshot
                                           recipe:(NSString *)recipe
                                       completion:(void (^)(BOOL submitted, BOOL accepted))completion;
- (void)invalidateReadCachesAfterWrite:(BOOL)incoming;
@end

NS_ASSUME_NONNULL_END
