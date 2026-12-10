#import <Foundation/Foundation.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
extern uintptr_t SGNativeMaterializedUpdateOriginalTarget;
void SGNativeMaterializedUpdateForwarder(void);
BOOL SGNativeMaterializedUpdateConfigureOnCore(uintptr_t imageBase, uintptr_t textEnd, BOOL imageAndPrologueValidated, NSString **error);
BOOL SGNativeMaterializedUpdateArmOnCore(const void *expectedMiddle, NSString *contextURI, NSString *trackURI, NSString *trackUID, NSString *sessionKey, NSString *markerValue, BOOL validated, NSString **error);
void SGNativeMaterializedUpdateStop(void);
NSDictionary *SGNativeMaterializedUpdateStatus(void);
#ifdef __cplusplus
}
#endif
