#!/bin/sh
# Starts an image in QEMU (netduino2: a Cortex-M3 with flash at 0x08000000 and enough RAM) behind
# a stand-in for the bootloader's hand-over, and checks that it reaches main, points the vector
# table at 0x08010000 and gets through board_init (clocks, tick) without a fault.
#
# The emulated chip is an STM32F2, not the F1 of the analyser: its peripherals are elsewhere, so
# the display, USB and receiver set-up after board_init are not exercised. This proves the link
# address, the vectors, the hand-over and the C start-up, nothing about the hardware.
#
#   tests/qemu_smoke.sh image   (1 or 2)
set -e
cd "$(dirname "$0")/.."
IMAGE=${1:-1}
OUT=../build/firmware
TOOLCHAIN_BIN=$(ls -d "$HOME"/Applications/arm-gnu-toolchain/arm-gnu-toolchain-*/bin 2>/dev/null | head -1)
P=${TOOLCHAIN_BIN:+$TOOLCHAIN_BIN/}arm-none-eabi-
command -v qemu-system-arm >/dev/null || { echo "skip qemu_smoke: qemu-system-arm is not installed"; exit 0; }
mkdir -p "$OUT/qemu"
"${P}gcc" -mcpu=cortex-m3 -mthumb -nostdlib -T tests/qemu_boot_stub.ld -o "$OUT/qemu/stub.elf" tests/qemu_boot_stub.S
PORT=$((20000 + $$ % 10000))
qemu-system-arm -M netduino2 -nographic -monitor none -serial none -S -gdb tcp::$PORT \
    -kernel "$OUT/qemu/stub.elf" -device loader,file="$OUT/image$IMAGE/update.bin",addr=0x08010000 &
QEMU=$!
trap 'kill $QEMU 2>/dev/null' EXIT
sleep 1
"${P}gdb" -q -batch -nx "$OUT/image$IMAGE/firmware.elf" \
    -ex "target remote :$PORT" \
    -ex "break main" -ex "break blocking_handler" -ex "break hard_fault_handler" -ex "break backlight_init" \
    -ex "continue" -ex "printf \"STOP1 %s\\n\", \$_function ? \"\" : \"\"" -ex "info symbol \$pc" \
    -ex "continue" -ex "info symbol \$pc" \
    -ex "printf \"VTOR %08x\\n\", *(unsigned int *)0xE000ED08" \
    -ex "printf \"SP %08x\\n\", \$sp" > "$OUT/qemu/gdb$IMAGE.log" 2>&1 || true
log="$OUT/qemu/gdb$IMAGE.log"
stops=$(grep -E "^(main|backlight_init|blocking_handler|hard_fault_handler) in section" "$log" | awk '{print $1}' | tr '\n' ' ')
vtor=$(sed -n 's/^VTOR //p' "$log")
if [ "$stops" = "main backlight_init " ] && [ "$vtor" = "08010000" ]; then
    echo "ok   qemu_smoke image $IMAGE: handed over, reached main, VTOR 0x$vtor, board_init done without a fault"
else
    echo "FAIL qemu_smoke image $IMAGE: stopped at: $stops VTOR: $vtor (see $log)"
    exit 1
fi
