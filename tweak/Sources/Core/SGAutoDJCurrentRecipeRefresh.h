#import <Foundation/Foundation.h>

#if SG_DRIVER
#ifdef __cplusplus
extern "C" {
#endif
// Main-only diagnostic bridge, defined by the Shared runtime adapter. The input
// is copied from the real current pair and owned metadata receipts; the driver
// cannot supply a recipe or assert native ownership through this interface.
// Main-only live identity from the same source as the runtime; independent of UI capture.
NSDictionary *SGAutoDJDiagnosticPlaybackIdentity(void);
NSDictionary *SGAutoDJDiagnosticCurrentRecipeRefreshInput(BOOL restoration, NSString **error);
#ifdef __cplusplus
}
#endif
#endif
