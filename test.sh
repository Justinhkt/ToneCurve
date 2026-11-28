#!/bin/sh
set -eu
cd "$(dirname "$0")"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
xcrun clang -std=gnu17 -Wall -Wextra -Werror -I . DSP.c Tests/DSPTests.c \
    -framework Accelerate -framework AudioToolbox -o "$scratch/dsp-tests"
"$scratch/dsp-tests"
