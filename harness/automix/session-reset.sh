#!/bin/sh
# Compile the app's account observer, transport binding and history writer on macOS.
# Synthetic transport objects, no app session, audio or network.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
src="$here/../../tweak/Sources"
mix="$src/Shared/AutoMix"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/covi-relogin.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
{
    sed -n '/^static void transportSeen(/,/^}/p; /^static void observeSearchClient(/,/^}/p; /^static void detachSessionTransport(/,/^}/p' "$mix/StreamingAutoDJ.x"
    sed -n '/^void SGAutoDJStreamingEndSession(/,/^    detachSessionTransport();/p' "$mix/StreamingAutoDJ.x"
    echo '}'
    sed -n '/^static void refreshAccountBlends(/,/^}/p' "$mix/AutoMix.x"
    sed -n '/^void SGAutoDJPlayerOutgoingClockEnded(/,/^}/p' "$mix/StreamingAutoDJ.x"
    echo 'static void SGAutoMixReconcile(void) { refreshAccountBlends(); }'
    echo 'static void installObserver(void) {'
    sed -n '/^    __block NSString \*previous = \[SGAccount()/,/^}/p' "$mix/AutoMix.x"
    sed -n '/^static NSString \*SGText(id value)/p; /^static void SGRecordMixEvent(/,/^}/p; /^void SGAutoDJRecordConfirmedMixOverlap(/,/^}/p; /^void SGAutoDJRecordMixPresentation(/,/^}/p' "$mix/SGAutoDJStreamingRuntime.m"
} > "$tmp/session-impl.inc"
xcrun --sdk macosx clang -fobjc-arc -Wall -Werror -DSG_DRIVER=0 -I"$src" -I"$mix" -I"$tmp" \
    "$here/session-reset.m" -framework Foundation -o "$tmp/test"
AUTODJ_HISTORY_TEST_FILE="$tmp/history.json" "$tmp/test"
