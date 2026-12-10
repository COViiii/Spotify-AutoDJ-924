#pragma once
#import <Foundation/Foundation.h>
#if SG_DRIVER
// Explicit start/stop/status. Start requires uriA/uriB exact Spotify track URIs.
// This observes a URI pair, never UID/session ownership or native return success.
// Main-thread install for the occurrence recorder. Leaves a running URI probe armed.
FOUNDATION_EXPORT BOOL SGNativeRecipeGateInstallObservation(void);
FOUNDATION_EXPORT NSDictionary *SGNativeRecipeGateProbeCommand(NSDictionary *params,NSString **error);
#endif
