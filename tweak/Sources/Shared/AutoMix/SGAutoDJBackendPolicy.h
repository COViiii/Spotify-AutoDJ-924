#import <Foundation/Foundation.h>

BOOL SGAutoDJBackendPolicyEnabled(BOOL autoMixOn, NSInteger style, NSString *spotifyVersion);

// Select the version-verified classic Spotify list backend in a decoded UCS
// configuration while Smart AutoDJ is active. When disabled, return the server
// bytes untouched so Spotify's configured backend is restored on its next fetch.
NSData *SGAutoDJBackendPolicyPatchConfiguration(NSData *configuration, BOOL smartAutoDJ);

// Patch only core-list-player.enable_list_player=false inside Spotify Core's
// persisted properties.bin cache while Smart AutoDJ is active. Never touches
// account attributes, Premium state, or any other property.
NSData *SGAutoDJBackendPolicyPatchCachedProperties(NSData *propertiesBin, BOOL smartAutoDJ);

// Patch only core-list-player.enable_list_player=false inside a bootstrap,
// v1/customize, or remote-config-resolver/v3/configuration response.
NSData *SGAutoDJBackendPolicyPatchResponse(NSURL *url, NSData *body, BOOL smartAutoDJ);
