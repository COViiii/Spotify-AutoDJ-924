#!/bin/sh
set -eu
D=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
S="$D/../../tweak/Sources"
A="$S/Shared/AutoMix"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
T=$(mktemp -d "${TMPDIR:-/tmp}/vitrine-dj-target.XXXXXX")
trap 'rm -rf "$T"' EXIT HUP INT TERM
# Exercise the same Foundation-only menu transformation compiled into the iOS hook.
sed -n '/^static NSData \*selectedMenu(/,/^}/p' "$A/SGAutoDJMenu926.x" > "$T/selected-menu.inc"
xcrun clang -I"$T" "$S/Shared/AdBlock/Protobuf.m" -DSG_DRIVER=1 -fobjc-arc -Wall -Wextra -Werror -O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer -framework Foundation -I"$S" "$D/streaming-dj.m" "$A/SGAutoDJStreamingPlan.m" "$A/SGAutoDJNativeStyles.m" "$A/SGAutoDJStylePolicy.m" "$A/SGAutoDJPlanner.m" -o "$T/test"
(cd "$D" && "$T/test")
for MODE in 0 1; do
 xcrun --sdk iphoneos clang -target arm64-apple-ios16.1 -DSG_DRIVER=$MODE -fobjc-arc -Wall -Wextra -Werror -I"$S" -fsyntax-only "$A/SGAutoDJStreamingPlan.m" "$A/SGAutoDJNativeStyles.m"
done
