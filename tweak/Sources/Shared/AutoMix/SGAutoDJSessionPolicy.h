#pragma once
#import <Foundation/Foundation.h>

// The first account notification follows player bootstrap. Preserve the
// transport it found. A logout or direct A-to-B switch retires the old one.
static inline BOOL SGAutoDJSessionDeparted(NSString *previous, NSString *current) {
    return previous.length && ![previous isEqualToString:current];
}

// Generation zero is cold launch, when Spotify may provide a transport
// before reporting the first account. Later, reject signed-out callbacks.
static inline BOOL SGAutoDJSessionCanBind(uint64_t seen, uint64_t current, BOOL signedIn) {
    return seen == current && (!current || signedIn);
}
