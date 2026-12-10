#import <Foundation/Foundation.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
// Main-thread transaction registration. Returns metadata + operationToken;
// native admission is one-shot and requires the exact nonce/context/source.
NSDictionary *SGAutoDJNativeContextRegisterTransaction(NSString *sessionID, NSString *albumContextURI,
    NSString *targetURI, NSString *targetUID, NSDictionary *desiredFullMetadata, NSString **error);
void SGAutoDJNativeContextCancelTransaction(NSString *operationToken);
// Retire only after authoritative state echoes the edit without the private nonce.
void SGAutoDJNativeContextCompleteTransaction(NSString *operationToken);
void SGAutoDJNativeContextAcknowledgeTransaction(NSString *operationToken);
// Runtime calls after exact restoration ACK and clean echo, with both track
// leases settled. Unacknowledged older writes remain owned.
BOOL SGAutoDJNativeContextCompleteRestoredScope(NSString *operationToken, NSDictionary *receipt);
void SGAutoDJNativeContextStop(void);
NSDictionary *SGAutoDJNativeContextStatus(void);
BOOL SGAutoDJNativeContextRecognizesImage(void);
BOOL SGAutoDJNativeContextInstall(NSString **error);
uintptr_t SGAutoDJNativeContextUnwrapUpdater(uintptr_t table, uintptr_t entry);
#ifdef __cplusplus
}
#endif
