// Read-only Autoplay request / response handling. Nothing here edits a queue.
#import <Foundation/Foundation.h>

BOOL SGCoviTrackURI(NSString *uri);
BOOL SGCoviMusicContext(NSString *uri);
// The current track is last. The caller supplies earlier tracks nearest first.
NSData *SGCoviAutoplayBody(NSString *context, NSString *current, NSArray<NSString *> *previous);
// Only playable music candidates in the original response order. Exclude
// duplicates, recently played songs and the seed. Never follow a page URL.
NSArray<NSString *> *SGCoviAutoplaySongs(id json, NSSet<NSString *> *exclude);
// Only explicit artist URIs from the returned row, for local block checks.
NSArray<NSString *> *SGCoviAutoplayArtists(id json, NSString *song);
