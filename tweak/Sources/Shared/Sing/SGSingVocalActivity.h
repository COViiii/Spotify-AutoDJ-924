#import <Foundation/Foundation.h>
@class SGSingSeparator;

#define SGKeySingMixVocalActivity @"spotifyglass.sing.mixVocalActivity"

// A positive-activity map at Spotify source times, made only from a single matched local recording.
NSArray<NSDictionary *> *SGSingVocalActivityForTrack(NSString *uri, double sourceDuration);
void SGSingAnalyzeMatchedRecording(NSString *uri, NSString *path, NSDictionary *fileIdentity,
                                    double sourceMinusFileSeconds);
NSDictionary *SGSingRecordingFileIdentity(NSString *path);
// Off the main thread. Only the first/last 36 s are analyzed. Gaps in the result are unknown.
NSDictionary *SGSingAnalyzeSourceFile(NSURL *file, SGSingSeparator *separator, double sourceMinusFileSeconds,
                                       BOOL (^keepGoing)(void));
