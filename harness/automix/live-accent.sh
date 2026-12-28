#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p build
src=../../tweak/Sources
xcrun clang -O2 -Wall -Wextra -Werror -fobjc-arc -fsanitize=address,undefined -I"$src" \
    live-accent.m "$src/Shared/AutoMix/SGAutoDJLiveAccent.m" \
    -framework AudioToolbox -framework Foundation -o build/live-accent
build/live-accent
xcrun clang -O2 -Wall -Wextra -Werror -fobjc-arc -I"$src" taste.m -framework Foundation -o build/taste
build/taste
