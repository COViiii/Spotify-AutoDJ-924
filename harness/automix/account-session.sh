#!/bin/sh
# Exercise the actual account state and play admission helpers with synthetic session events.
# No app login, playback, subscription metadata or network access.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
src="$here/../../tweak/Sources"
mix="$src/Shared/AutoMix"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/covi-session.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
{
    echo '#define SGLog(...) ((void)0)'
    sed -e '/^%hook /,$d' -e '/^#import "Core\/SGCore.h"/d' "$src/Shared/Player/SGAccount.x"
    cat <<'OBJC'
#import "SGAutoDJInitialModePolicy.h"
#include <assert.h>
static BOOL admitted(BOOL enabled, BOOL supported) {
    return SGAutoDJInitialModePolicyAdmits(enabled, supported && SGAccountSignedIn(),
        @"spotify:track:0123456789abcdefghijAB", @"spotify:track:0123456789abcdefghijAB",
        @{}, SGAutoDJInitialPlayDefaultTrack);
}
int main(void) {
    @autoreleasepool {
        assert(!SGAccountSignedIn() && !admitted(YES,YES));
        signedIn(@"");
        dispatch_async(dispatch_get_main_queue(), ^{
            assert(!admitted(YES,YES));
            signedIn(@"first-listener");
            dispatch_async(dispatch_get_main_queue(), ^{
                assert(admitted(YES,YES));
                assert(!admitted(NO,YES) && !admitted(YES,NO));
                NSString *before = SGAccount();
                take(nil);
                dispatch_async(dispatch_get_main_queue(), ^{
                    assert(!SGAccount() && !admitted(YES,YES));
                    signedIn(@"another-listener");
                    dispatch_async(dispatch_get_main_queue(), ^{
                        assert(admitted(YES,YES) && ![SGAccount() isEqual:before]);
                        puts("PASS session-only eligibility, disabled switch, unsupported build, logout and account change");
                        exit(0);
                    });
                });
            });
        });
        dispatch_main();
    }
}
OBJC
} > "$tmp/session.m"
xcrun --sdk macosx clang -fobjc-arc -Wall -Werror -I"$src" -I"$src/Shared/Player" -I"$mix" \
    "$tmp/session.m" "$mix/SGAutoDJInitialModePolicy.m" -framework Foundation -o "$tmp/test"
"$tmp/test"
