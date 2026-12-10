#import <Foundation/Foundation.h>
#include <stdint.h>

typedef NS_ENUM(NSInteger, SGAutoDJClaimKeyKind) {
    SGAutoDJClaimMode = 1,
    SGAutoDJClaimRecipe = 2,
};
@class SGAutoDJPairClaims;
// Immutable, owner/revision-bound admission preview. Apply BOTH lease protection
// masks on Main, then commit. If either mask rejects or commit fails, restore the
// prior masks; dispatch nothing. No native calls between preview and commit.
@interface SGAutoDJPairClaimProposal : NSObject
@property(nonatomic,readonly) uint64_t baseRevision;
@property(nonatomic,readonly,copy) NSDictionary *protectionSnapshot;
@end

// Main-only transport/baseline-free role ownership. Track dictionaries need exact
// sessionID/contextURI/uri/uid; metadata is neither read nor copied. Claims do NOT
// prove native writes, leases, source creation, rendering or successful cleanup.
@interface SGAutoDJPairClaims : NSObject
// A valid new scope ends all old claims WITHOUT a restoration claim. Same scope
// preserves claims. OFF clears masks/claims; the external lease owner retains its
// baselines and conditionally restores them. Invalid input leaves state untouched.
- (BOOL)reconcileEnabled:(BOOL)enabled sessionID:(NSString *)sessionID
             contextURI:(NSString *)contextURI error:(NSString **)error;
- (void)stopForMasterOff; // disarm and clear claims even during an unknown scope gap
- (void)endContext;

// Initial migration of an already accepted current pair, or future admission.
// Current pair is optional (native fallback). Future out must equal current in;
// its in cannot reuse current out. Retained recipe owners cannot be overwritten.
// One current + one future + retained retired debt, max128 pairs/track identities.
- (SGAutoDJPairClaimProposal *)proposalForCurrentPairID:(NSString *)pairID
    outgoingTrack:(NSDictionary *)outgoing incomingTrack:(NSDictionary *)incoming error:(NSString **)error;
- (SGAutoDJPairClaimProposal *)proposalForFuturePairID:(NSString *)pairID
    outgoingTrack:(NSDictionary *)outgoing incomingTrack:(NSDictionary *)incoming error:(NSString **)error;
- (BOOL)commitProposal:(SGAutoDJPairClaimProposal *)proposal error:(NSString **)error;

// Exact real current+next identities supplied by caller after native promotion.
// Future keeps its SAME pairID. Previous current becomes retired, protected debt
// until OFF/context end; no timer or native audio completion is invented.
- (BOOL)promoteFuturePairID:(NSString *)pairID currentTrack:(NSDictionary *)current
                nextTrack:(NSDictionary *)next error:(NSString **)error;
- (BOOL)retireCurrentPairID:(NSString *)pairID error:(NSString **)error;

// Removes only that future pair. Returned modeTargets/recipeTargets are identities
// that LOST their last claim, not proof they are app-owned/applied/restored. Use
// targeted lease restore APIs and fresh full maps; never toggle all leases OFF.
- (NSDictionary *)releaseFuturePairID:(NSString *)pairID error:(NSString **)error;

// Unique identity-only modeTracks/recipeTracks, exact scopeEpoch and revision.
// Directly fits both setRestorationProtectedTracks:error: lease APIs.
- (NSDictionary *)protectionSnapshot;
// Recheck immediately before a targeted restore reservation. Any claim mutation
// invalidates old orphan lists, even when that target is currently unprotected.
- (BOOL)permitsRestorationOfTrack:(NSDictionary *)track keyKind:(SGAutoDJClaimKeyKind)kind
                       revision:(uint64_t)revision;
- (NSDictionary *)status;
@end
