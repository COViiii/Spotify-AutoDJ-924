#!/bin/sh
# No player or account. Optional input is a directory of saved decision-*.bin
# menus with adjacent .json files. The harness reads at most three pairs.
set -eu
D=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
S="$D/../../tweak/Sources"
A="$S/Shared/AutoMix"
if [ "$#" -gt 1 ] || { [ "$#" -eq 1 ] && [ ! -d "$1" ]; }; then
    echo "usage: club-scoring.sh [path/to/g16]" >&2
    exit 2
fi
T=$(mktemp -d "${TMPDIR:-/tmp}/vitrine-club-scoring.XXXXXX")
trap 'rm -rf "$T"' EXIT HUP INT TERM
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
for MODE in 0 1; do
    xcrun --sdk macosx clang -DSG_DRIVER="$MODE" -fobjc-arc -Wall -Wextra -Werror -O1 -g \
        -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer \
        -framework Foundation -I"$S" "$D/club-scoring.m" "$A/SGAutoDJStreamingPlan.m" \
        "$A/SGAutoDJNativeStyles.m" "$A/SGAutoDJStylePolicy.m" "$A/SGAutoDJPlanner.m" \
        "$S/Shared/AdBlock/Protobuf.m" -o "$T/test-$MODE"
    "$T/test-$MODE" "$@"
done
