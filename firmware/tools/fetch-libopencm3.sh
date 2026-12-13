#!/bin/sh
# Fetches libopencm3 (LGPL-3.0-or-later) at a pinned commit into firmware/third_party/, and
# builds its STM32F1 library (the F V2) and its STM32F0 one (the NanoVNA-H). Nothing of it is committed to this repository.
set -e
COMMIT=a3977e14519e4cff8d1feb96445655465797908b
DIR="$(cd "$(dirname "$0")/.." && pwd)/third_party/libopencm3"
if [ ! -d "$DIR/.git" ]; then
    mkdir -p "$(dirname "$DIR")"
    git clone --quiet https://github.com/libopencm3/libopencm3 "$DIR"
fi
git -C "$DIR" fetch --quiet origin "$COMMIT" 2>/dev/null || true
git -C "$DIR" -c advice.detachedHead=false checkout --quiet "$COMMIT"
got=$(git -C "$DIR" rev-parse HEAD)
if [ "$got" != "$COMMIT" ]; then
    echo "libopencm3 is at $got, not the pinned $COMMIT" >&2
    exit 1
fi
if [ ! -f "$DIR/lib/libopencm3_stm32f1.a" ] || [ ! -f "$DIR/lib/libopencm3_stm32f0.a" ]; then
    make -C "$DIR" TARGETS="stm32/f1 stm32/f0" PREFIX="${PREFIX:-arm-none-eabi-}" ${TOOLCHAIN_BIN:+PATH="$TOOLCHAIN_BIN:$PATH"} -j8 >/dev/null
fi
echo "libopencm3 $COMMIT ready"
