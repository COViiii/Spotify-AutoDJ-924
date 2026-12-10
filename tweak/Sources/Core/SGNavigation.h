// Spotify URI navigation through its own link dispatcher (defined by Shared/Navigation/Links.x).
#import <Foundation/Foundation.h>

// NO before the dispatcher is set up, or for a nil URI.
BOOL SGOpenSpotifyURI(NSURL *uri);
id SGLinkDispatcher(void);

// Whether Spotify's dispatcher has a handler for the URI (including its fallback remap).
typedef NS_ENUM(NSInteger, SGLinkRoute) {
    SGLinkRouteUnknown = -1, // dispatcher or registry is not ready to ask
    SGLinkRouteNone = 0,
    SGLinkRouteOpens = 1,
};
// `via` names the handler that accepted the URI, or the remapped URI and handler.
SGLinkRoute SGSpotifyURIRoute(NSURL *uri, NSString **via);
// Converts pasted Spotify or open.spotify.com URLs to a Spotify URI.
NSURL *SGSpotifyURIFromText(NSString *text);
