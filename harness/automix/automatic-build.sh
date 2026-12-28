#!/bin/sh
set -eu
D=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
R="$D/../.."
SRC="$R/tweak/Sources"
AUTO="$SRC/Shared/AutoMix"
MODULE="$AUTO"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
T=$(mktemp -d "${TMPDIR:-/tmp}/automatic-runtime.XXXXXX")
trap 'rm -rf "$T"' EXIT HUP INT TERM
for HOST_DRIVER in ${HOST_MODES:-1 0}; do
if [ -n "${AUTOMIX_SIMULATOR_UDID:-}" ]; then
  set -- --sdk iphonesimulator clang -target arm64-apple-ios17.0-simulator
else
  set -- clang -fsanitize=address,undefined
fi
xcrun "$@" -DSG_DRIVER=$HOST_DRIVER -fobjc-arc -Wall -Wextra -Werror -Wno-unused-function -O1 -g -fno-omit-frame-pointer -framework Foundation -I"$D" -I"$SRC" -I"$AUTO" "${TEST_SOURCE:-$D/automatic-runtime.m}" "$D/player-audio-contract-stub.m" "$MODULE/SGAutoDJStreamingRuntime.m" "$MODULE/SGAutoDJFuturePair.m" "$MODULE/SGAutoDJOrderedQueue.m" "$MODULE/SGAutoDJStreamingPlan.m" "$MODULE/SGAutoDJMixabilityFetch.m" "$MODULE/SGAutoDJNativeStyles.m" "$MODULE/SGAutoDJStylePolicy.m" "$MODULE/SGAutoDJPlanner.m" "$MODULE/SGAutoDJQueueMutation.m" "$MODULE/SGAutoDJTrackDuration.m" "$MODULE/SGAutoDJPairClaims.m" "$MODULE/SGAutoDJModeLease.m" "$MODULE/SGAutoDJRecipeLease.m" "$AUTO/SGAutoDJQueueWitness.m" "$AUTO/SGAutoDJSourceDurationProbe.m" -o "$T/test"
if [ -n "${AUTOMIX_SIMULATOR_UDID:-}" ]; then
  xcrun simctl spawn "$AUTOMIX_SIMULATOR_UDID" "$T/test"
else
  "$T/test"
fi
done
for DRIVER in 0 1; do
 xcrun --sdk iphoneos clang -target arm64-apple-ios16.1 -DSG_DRIVER=$DRIVER -fobjc-arc -Wall -Wextra -Werror -I"$D" -I"$SRC" -I"$AUTO" -fsyntax-only "$MODULE/SGAutoDJStreamingRuntime.m" "$MODULE/SGAutoDJFuturePair.m" "$MODULE/SGAutoDJOrderedQueue.m" "$MODULE/SGAutoDJQueueMutation.m" "$MODULE/SGAutoDJTrackDuration.m" "$MODULE/SGAutoDJPairClaims.m" "$MODULE/SGAutoDJModeLease.m" "$MODULE/SGAutoDJRecipeLease.m"
done
