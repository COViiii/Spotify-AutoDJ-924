#!/bin/sh
# Keep the Vitrine version and this fork's update number separate.
set -eu
base=$(cat "$(dirname "$0")/../version.txt")
case "$base" in
    1.0.0-beta.30) printf '%s.10\n' "$base" ;;
    *) printf '%s\n' "$base" ;;
esac
