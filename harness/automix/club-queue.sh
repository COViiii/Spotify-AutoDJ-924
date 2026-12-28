#!/bin/sh
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
SRC="$HERE/../../tweak/Sources"
AUTO="$SRC/Shared/AutoMix"
if [ "$#" -gt 1 ] || { [ "$#" -eq 1 ] && [ ! -r "$1" ]; }; then
    echo "usage: club-queue.sh [path/to/drop-before.pb]" >&2
    exit 2
fi
T=$(mktemp -d "${TMPDIR:-/tmp}/vitrine-club-queue.XXXXXX")
trap 'rm -rf "$T"' EXIT HUP INT TERM
for MODE in 0 1; do
    xcrun clang -DSG_DRIVER="$MODE" -fobjc-arc -Wall -Wextra -Werror -O1 -g \
        -fsanitize=address,undefined -fno-omit-frame-pointer -framework Foundation \
        -I"$SRC" -I"$AUTO" "$HERE/club-queue.m" "$SRC/Shared/AdBlock/Protobuf.m" \
        "$AUTO/SGAutoDJOrderedQueue.m" "$AUTO/SGAutoDJQueueMutation.m" -o "$T/test-$MODE"
    "$T/test-$MODE" "$@"
done
