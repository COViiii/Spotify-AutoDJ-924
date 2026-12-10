#import <Foundation/Foundation.h>

BOOL SGAutoDJBackendPolicyEnabled(BOOL autoMixOn, NSInteger style, NSString *spotifyVersion);

// Select the version-verified classic Spotify list backend in a decoded UCS
// configuration while Smart AutoDJ is active. When disabled, return the server
// bytes untouched so Spotify's configured backend is restored on its next fetch.
NSData *SGAutoDJBackendPolicyPatchConfiguration(NSData *configuration, BOOL smartAutoDJ);
