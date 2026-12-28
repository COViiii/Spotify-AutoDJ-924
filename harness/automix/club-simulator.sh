#!/bin/sh
# Standalone executables only. Never launch a client, sign in or start playback.
# Use an explicitly selected, already booted simulator. Test input is synthetic
# and the small set of planner fixtures checked into this directory.
set -eu
: "${AUTOMIX_SIMULATOR_UDID:?Select the booted test simulator by UDID}"
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
src="$here/../../tweak/Sources"
mix="$src/Shared/AutoMix"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
temp=$(mktemp -d "${TMPDIR:-/tmp}/club-simulator.XXXXXX")
trap 'rm -rf "$temp"' EXIT HUP INT TERM
build() {
    name=$1
    shift
    xcrun --sdk iphonesimulator clang -target arm64-apple-ios17.0-simulator \
        -fobjc-arc -Wall -Wextra -Werror -O1 -I"$src" -I"$mix" -I"$temp" \
        -framework Foundation "$here/$name.m" "$@" -o "$temp/$name"
}
run() {
    name=$1
    shift
    xcrun simctl spawn "$AUTOMIX_SIMULATOR_UDID" "$temp/$name" "$@"
}
build live-accent -DSG_DRIVER=0 -framework AudioToolbox "$mix/SGAutoDJLiveAccent.m"
run live-accent
python3 "$here/multi-style-edits.py" --simulator "$AUTOMIX_SIMULATOR_UDID"
build club-queue -DSG_DRIVER=0 "$src/Shared/AdBlock/Protobuf.m" \
    "$mix/SGAutoDJOrderedQueue.m" "$mix/SGAutoDJQueueMutation.m"
run club-queue
set -- "$src/Shared/AdBlock/Protobuf.m" "$mix/SGAutoDJStreamingPlan.m" \
    "$mix/SGAutoDJNativeStyles.m" "$mix/SGAutoDJStylePolicy.m" "$mix/SGAutoDJPlanner.m"
build club-scoring -DSG_DRIVER=0 "$here/player-audio-contract-stub.m" "$@"
run club-scoring
sed -n '/^static NSData \*selectedMenu(/,/^}/p' "$mix/SGAutoDJMenu926.x" > "$temp/selected-menu.inc"
build streaming-dj -DSG_DRIVER=1 "$@"
run streaming-dj "$here"
sh "$here/club-runtime.sh"
