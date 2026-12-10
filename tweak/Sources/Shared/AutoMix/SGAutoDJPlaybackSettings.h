#import <Foundation/Foundation.h>

// Pure Spotify 9.1.90 PlaybackSettings protobuf codec. No transport, singleton, preferences,
// Core dependency, Spotify imports, or implicit setting changes.
FOUNDATION_EXPORT NSData *SGAutoDJPlaybackSettingsGetRequest(void);
// Partial SetSettings request: exactly crossfade(ID10) and duration(ID11). All unrelated
// settings, including gapless, are preserved by omission. Duration must be 0..12000 ms.
FOUNDATION_EXPORT NSData *SGAutoDJPlaybackSettingsSetRequest(BOOL crossfade, NSInteger durationMs, NSString **error);
// Explicit diagnostic option: nil preserves the exact two-field request above. A supplied
// integral NSNumber 0/1 adds only gapless(ID9), using FieldValue.bool_value(field2).
FOUNDATION_EXPORT NSData *SGAutoDJPlaybackSettingsSetRequestWithGapless(BOOL crossfade, NSInteger durationMs, NSNumber *gapless, NSString **error);
// Returns userSettingsPresent(BOOL), gapless/crossfade/crossfadeDurationMs(NSNumber or
// NSNull when absent), and complete(BOOL: all three requested values explicitly present).
// Empty bytes are valid proto3 absence, never a settings readback or a successful-set claim.
// Repeated user_settings messages merge; later present scalars win, absent fields do not
// erase prior values. <=64KiB and 4096 wire fields; strict known types and0..12000ms.
FOUNDATION_EXPORT NSDictionary *SGAutoDJPlaybackSettingsDecodeResponse(NSData *response, NSString **error);
