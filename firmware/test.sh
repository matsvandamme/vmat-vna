#!/bin/sh
# Host tests of the open firmware: the parts that don't need the analyser, compiled for this Mac.
#
#   test_units      ADF4350 settings, number output, the detector, sweep frequencies
#   si5351          the Si5351 plans against an independent reference, decoded back to frequencies
#   hann_vs_stock   the generated detector window against the stock firmware's table (skipped
#                   when the SYSJOINT images aren't on this Mac)
#   test_shell      the firmware's shell on a pseudo-terminal, and vna.py's driver against it
#   images          the two images build, and pass the checks in tools/check_image.py
#   test_check_image  those checks refuse images with flash keys, bad vectors, or too large
#   qemu_smoke      each image starts in QEMU behind the bootloader's hand-over and gets through
#                   board_init (skipped without qemu-system-arm)
set -e
cd "$(dirname "$0")"
OUT=../build/firmware/host
mkdir -p "$OUT"
CC=${CC:-cc}
CFLAGS="-O2 -Wall -Wextra -Wno-unused-parameter -DIMAGE=2"
COMMON="src/common/out.c src/common/shell.c src/common/commands.c src/common/detector.c src/common/adf4350.c"
status=0

$CC $CFLAGS -o "$OUT/test_units" tests/test_units.c $COMMON tests/stub_engine.c -lm
"$OUT/test_units" || status=1

$CC $CFLAGS -o "$OUT/si5351_dump" tests/si5351_dump.c src/common/si5351.c
python3 tests/si5351_ref.py "$OUT/si5351_dump" || status=1

$CC $CFLAGS -o "$OUT/hann_dump" tests/hann_dump.c src/common/detector.c -lm
python3 tests/hann_vs_stock.py "$OUT/hann_dump" || status=1

$CC $CFLAGS -o "$OUT/host_shell" tests/host_shell.c $COMMON tests/stub_engine.c -lm
$CC $CFLAGS -UIMAGE -DIMAGE=1 -o "$OUT/host_shell_1" tests/host_shell.c $COMMON tests/stub_engine.c -lm
python3 tests/test_shell.py "$OUT/host_shell" "$OUT/host_shell_1" 2>/dev/null || status=1

TOOLCHAIN_BIN=$(ls -d "$HOME"/Applications/arm-gnu-toolchain/arm-gnu-toolchain-*/bin 2>/dev/null | head -1)
NM=${TOOLCHAIN_BIN:+$TOOLCHAIN_BIN/}arm-none-eabi-nm
if make -s all >"$OUT/make.log" 2>&1; then
    checked=0
    for i in 1 2; do
        if python3 tools/check_image.py ../build/firmware/image$i/update.bin ../build/firmware/image$i/firmware.elf "$NM" >/dev/null; then
            checked=$((checked + 1))
        else
            status=1
        fi
    done
    echo "$([ $checked = 2 ] && echo 'ok  ' || echo FAIL) images: $checked of 2 built and pass tools/check_image.py"
    python3 tests/test_check_image.py ../build/firmware/image1/update.bin ../build/firmware/image1/firmware.elf "$NM" || status=1
    for i in 1 2; do tests/qemu_smoke.sh $i 2>/dev/null || status=1; done
else
    cat "$OUT/make.log"
    echo "FAIL images"
    status=1
fi
exit $status
