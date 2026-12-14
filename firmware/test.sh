#!/bin/sh
# Host tests of the open firmware: the parts that don't need the analyser, compiled for this Mac.
#
#   test_units      ADF4350 settings, number output, the detector, sweep frequencies
#   si5351          the Si5351 plans against an independent reference, decoded back to frequencies
#   hann_vs_stock   the generated detector window against the stock firmware's table (skipped
#                   when the SYSJOINT images aren't on this Mac)
#   cal_vs_vnacal   the calibration maths against vnacal.py on random analysers and devices
#   check_sources   only src/target/flash.c has the flash keys and names the flash registers
#   test_storage    image 4's flash window refuses the bootloader, firmware and settings; slots
#                   saved and recalled in a simulated flash, damaged and cut-off saves refused
#   app_vs_image3   VMAT VNA's own device code makes and uses a calibration in images 3 and 4
#   test_shell      the firmware's shell on a pseudo-terminal, and vna.py's driver against it
#   images          the five images build, and pass the checks in tools/check_image.py
#   test_check_image  those checks refuse images with flash keys outside the writer, option-byte
#                   keys, bad vectors, or too large
#   qemu_smoke      each image starts in QEMU behind the bootloader's hand-over and gets through
#                   board_init (skipped without qemu-system-arm)
#   NanoVNA-H (docs/h-firmware.md):
#   si5351_h        the H's Si5351 plans decoded back to stimulus, LO, IF and the codec's clock
#   test_h_shell    the H firmware's shell (images 1 to 5) on a pseudo-terminal with a simulated H,
#                   its status screen, and vna.py's driver against it
#   app_vs_h        VMAT VNA's own NanoVNA-H code against the H firmware's image 3
#   h images        the five H images build and pass tools/check_image.py --board h
#   qemu_h_boot     the H image's start in QEMU: the ways back to the DFU loader, failed starts, a
#                   fault recorded (skipped without qemu-system-arm)
set -e
cd "$(dirname "$0")"
OUT=../build/firmware/host
mkdir -p "$OUT"
CC=${CC:-cc}
CFLAGS="-O2 -Wall -Wextra -Wno-unused-parameter -DIMAGE=2"
COMMON="src/common/out.c src/common/shell.c src/common/commands.c src/common/detector.c src/common/adf4350.c src/common/calibration.c src/common/sweep.c src/common/storage.c src/common/plot.c src/common/ui.c src/common/drive.c src/common/files.c src/common/font8x8.c"
status=0

python3 tools/check_sources.py src || status=1
python3 tests/test_check_sources.py || status=1

$CC $CFLAGS -UIMAGE -DIMAGE=5 -o "$OUT/test_storage" tests/test_storage.c $COMMON tests/stub_engine.c -lm
"$OUT/test_storage" || status=1

$CC $CFLAGS -o "$OUT/test_units" tests/test_units.c $COMMON tests/stub_engine.c -lm
"$OUT/test_units" || status=1

$CC $CFLAGS -o "$OUT/si5351_dump" tests/si5351_dump.c src/common/si5351.c
python3 tests/si5351_ref.py "$OUT/si5351_dump" || status=1

$CC $CFLAGS -o "$OUT/cal_dump" tests/cal_dump.c src/common/calibration.c -lm
python3 tests/cal_vs_vnacal.py "$OUT/cal_dump" || status=1

$CC $CFLAGS -o "$OUT/hann_dump" tests/hann_dump.c src/common/detector.c -lm
python3 tests/hann_vs_stock.py "$OUT/hann_dump" || status=1

$CC $CFLAGS -o "$OUT/host_shell" tests/host_shell.c $COMMON tests/stub_engine.c -lm
$CC $CFLAGS -UIMAGE -DIMAGE=1 -o "$OUT/host_shell_1" tests/host_shell.c $COMMON tests/stub_engine.c -lm
$CC $CFLAGS -UIMAGE -DIMAGE=3 -o "$OUT/host_shell_3" tests/host_shell.c $COMMON tests/stub_engine.c -lm
$CC $CFLAGS -UIMAGE -DIMAGE=4 -o "$OUT/host_shell_4" tests/host_shell.c $COMMON tests/stub_engine.c -lm
$CC $CFLAGS -UIMAGE -DIMAGE=5 -o "$OUT/host_shell_5" tests/host_shell.c $COMMON tests/stub_engine.c -lm
# Its unittest report goes to a file; on a failure, what failed is shown (a build log, on GitHub
# say, has nothing else to go by).
if ! python3 tests/test_shell.py "$OUT/host_shell" "$OUT/host_shell_1" "$OUT/host_shell_3" "$OUT/host_shell_4" "$OUT/host_shell_5" \
    "$OUT/screen5.png" 2>"$OUT/test_shell.log"; then
    status=1
    grep -A 30 -E "^(FAIL|ERROR):" "$OUT/test_shell.log" | head -80
fi

# The NanoVNA-H's firmware.
$CC $CFLAGS -o "$OUT/si5351_h_dump" tests/si5351_h_dump.c src/h/si5351_h.c
python3 tests/si5351_h_check.py "$OUT/si5351_h_dump" || status=1
H_SOURCES="tests/h_host_shell.c tests/h_stub_engine.c src/h/commands_h.c src/h/screen_h.c src/h/slots_h.c src/h/plot_h.c src/h/menu_h.c src/h/touch_h.c src/h/settings_h.c src/common/out.c src/common/shell.c src/common/calibration.c src/common/font8x8.c"
# With AddressSanitizer where the compiler has it: an overrun in the H's code fails the tests.
ASAN=""
if echo 'int main(void){return 0;}' | $CC -fsanitize=address -x c - -o "$OUT/asan_probe" 2>/dev/null; then ASAN="-fsanitize=address -fno-omit-frame-pointer"; fi
for i in 1 2 3 4 5; do
    $CC $CFLAGS $ASAN -DNANOVNA_H_BOARD -UIMAGE -DIMAGE=$i -o "$OUT/h_host_shell_$i" $H_SOURCES -lm
done
if python3 tests/test_h_shell.py "$OUT/h_host_shell_1" "$OUT/h_host_shell_2" "$OUT/h_host_shell_3" "$OUT/h_host_shell_4" "$OUT/h_host_shell_5" "$OUT/h_screen.png" 2>"$OUT/test_h_shell.log"; then
    echo "ok   test_h_shell: $(grep -Eo '^Ran [0-9]+ tests' "$OUT/test_h_shell.log" | grep -Eo '[0-9]+') tests"
else
    status=1
    echo "FAIL test_h_shell"
    grep -A 30 -E "^(FAIL|ERROR):" "$OUT/test_h_shell.log" | head -80
fi

# The app's own device code against image 3 (needs swiftc, as the app's tests do).
if command -v swiftc >/dev/null; then
    APP=../Sources
    if swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" $APP/RFMath.swift $APP/Format.swift $APP/Analysis.swift \
        $APP/Sweep.swift $APP/Calibration.swift $APP/CalibrationRun.swift $APP/Prefs.swift $APP/Simulator.swift $APP/Device.swift \
        $APP/Serial.swift ../Tests/Support.swift tests/AppAgainstImage3.swift -o "$OUT/app_vs_image3" 2>"$OUT/app_vs_image3.log"; then
        "$OUT/app_vs_image3" "$(cd "$OUT" && pwd)/host_shell_3" 3 || status=1
        "$OUT/app_vs_image3" "$(cd "$OUT" && pwd)/host_shell_4" 4 || status=1
        "$OUT/app_vs_image3" "$(cd "$OUT" && pwd)/host_shell_5" 5 || status=1
        # And its NanoVNA-H code against the H's open firmware, image 3.
        if swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" $APP/RFMath.swift $APP/Format.swift $APP/Analysis.swift \
            $APP/Sweep.swift $APP/Calibration.swift $APP/CalibrationRun.swift $APP/Prefs.swift $APP/Simulator.swift $APP/Device.swift \
            $APP/Serial.swift $APP/NanoVNAH.swift ../Tests/Support.swift tests/AppAgainstH.swift -o "$OUT/app_vs_h" 2>"$OUT/app_vs_h.log"; then
            "$OUT/app_vs_h" "$(cd "$OUT" && pwd)/h_host_shell_3" 3 || status=1
            "$OUT/app_vs_h" "$(cd "$OUT" && pwd)/h_host_shell_4" 4 || status=1
        else
            cat "$OUT/app_vs_h.log"
            echo "FAIL app_vs_h: didn't compile"
            status=1
        fi
    else
        cat "$OUT/app_vs_image3.log"
        echo "FAIL app_vs_image3: didn't compile"
        status=1
    fi
fi

TOOLCHAIN_BIN=$(ls -d "$HOME"/Applications/arm-gnu-toolchain/arm-gnu-toolchain-*/bin 2>/dev/null | head -1)
NM=${TOOLCHAIN_BIN:+$TOOLCHAIN_BIN/}arm-none-eabi-nm
if make -s all >"$OUT/make.log" 2>&1; then
    checked=0
    for i in 1 2 3 4 5; do
        if python3 tools/check_image.py ../build/firmware/image$i/update.bin ../build/firmware/image$i/firmware.elf "$NM" >/dev/null; then
            checked=$((checked + 1))
        else
            status=1
        fi
    done
    echo "$([ $checked = 5 ] && echo 'ok  ' || echo FAIL) images: $checked of 5 built and pass tools/check_image.py"
    hchecked=0
    for i in 1 2 3 4 5; do
        if python3 tools/check_image.py --board h ../build/firmware/h-image$i/firmware.bin ../build/firmware/h-image$i/firmware.elf "$NM" >/dev/null; then
            hchecked=$((hchecked + 1))
        else
            status=1
        fi
    done
    echo "$([ $hchecked = 5 ] && echo 'ok  ' || echo FAIL) h images: $hchecked of 5 built and pass tools/check_image.py --board h"
    python3 tests/test_check_image.py ../build/firmware/image1/update.bin ../build/firmware/image1/firmware.elf "$NM" \
        ../build/firmware/image4/update.bin ../build/firmware/image4/firmware.elf || status=1
    for i in 1 2 3 4 5; do tests/qemu_smoke.sh $i 2>/dev/null || status=1; done
    tests/qemu_h_boot.sh 5 2>/dev/null || status=1
else
    cat "$OUT/make.log"
    echo "FAIL images"
    status=1
fi
exit $status
