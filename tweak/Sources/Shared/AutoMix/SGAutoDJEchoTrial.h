#if SG_DRIVER
#import <Foundation/Foundation.h>
// Driver-only, main-thread command. It is an opt-in bounded sound trial; no
// production runtime registers or invokes it.
NSDictionary *SGAutoDJEchoTrialCommand(NSDictionary *params, NSString **error);
#endif
