#!/bin/sh
# Exercise the production top result label picker with small macOS view doubles.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
src="$here/../../tweak/Sources"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/covi-result.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
{
    sed -n '/^void SGForEachView(/,/^}/p; /^BOOL SGShownUnder(/,/^}/p' "$src/Core/SGViewTree.m"
    sed -n '/^static BOOL isClockLabel(/,/^}/p; /^static UIView \*textBranch(/,/^}/p; /^static NSArray<UILabel \*> \*trackLabels(/,/^}/p' "$src/Redesigned/Search/SearchTopCard.x"
} > "$tmp/impl.inc"
xcrun --sdk macosx clang -Wall -Werror -fobjc-arc -I"$tmp" -framework Foundation -framework CoreGraphics "$here/top-track.m" -o "$tmp/test"
"$tmp/test"
