#!/bin/sh
# Standard run uses Foundation on the Mac. Optionally repeat in a booted iOS simulator.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
src="$here/../../tweak/Sources"
out=$(mktemp -d "${TMPDIR:-/tmp}/covi-autoplay.XXXXXX")
trap 'rm -rf "$out"' EXIT HUP INT TERM
set -- -fobjc-arc -O1 -Wall -Wextra -Werror -I"$src" -framework Foundation "$here/recovery.m" \
    "$src/Shared/Player/SGAutoplayRecovery.m" "$src/Shared/Player/SGAutoplayContext.m" "$src/Shared/AdBlock/Protobuf.m"
xcrun --sdk macosx clang "$@" -o "$out/recovery"
"$out/recovery"
if [ -n "${AUTOPLAY_SIMULATOR_UDID:-}" ]; then
    xcrun --sdk iphonesimulator clang -target arm64-apple-ios17.0-simulator "$@" -o "$out/mobile"
    xcrun simctl spawn "$AUTOPLAY_SIMULATOR_UDID" "$out/mobile"
fi
