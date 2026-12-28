#!/bin/sh
set -eu
cd "$(dirname "$0")"
TEST_SOURCE="$PWD/club-runtime.m" sh automatic-build.sh
