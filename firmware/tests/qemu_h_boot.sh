#!/bin/sh
# The NanoVNA-H image's start (src/h/target/board_h.c), run in QEMU: the ways back to ST's DFU
# loader, which on the analyser can't be reached otherwise without opening the case.
#
# QEMU has no STM32F0. The image runs on netduino2's Cortex-M3 (flash at 0x08000000, RAM at
# 0x20000000), which executes the M0's instructions; the F0's peripherals aren't there, so the
# debugger stands in for the jog switch (jog_held_at_start's answer) and nothing after main is run.
# Each case starts the image halted at its first instruction (reset_handler), with the RAM the
# case sets; a case that doesn't end in 30 s fails:
#   normal      nothing set: reset_handler reaches main
#   dfu word    0xDEADBEEF at 0x20003FF0: the jump to the loader, the word cleared, MSP 0x20002250,
#               the loader's reset vector read from 0x1FFFC804
#   jog         the switch held: the word set and a restart asked for, then the jump
#   starts      three starts on record: the fourth goes to the loader, two let the third run
#   fault       a fault in main: recorded (how, where) and a restart, and that start counted
#
#   tests/qemu_h_boot.sh [image]   (1 to 3; default 3)
set -e
cd "$(dirname "$0")/.."
IMAGE=${1:-3}
OUT=../build/firmware
ELF=$OUT/h-image$IMAGE/firmware.elf
TOOLCHAIN_BIN=$(ls -d "$HOME"/Applications/arm-gnu-toolchain/arm-gnu-toolchain-*/bin 2>/dev/null | head -1)
GDB=${TOOLCHAIN_BIN:+$TOOLCHAIN_BIN/}arm-none-eabi-gdb
command -v qemu-system-arm >/dev/null || { echo "skip qemu_h_boot: qemu-system-arm is not installed"; exit 0; }
mkdir -p "$OUT/qemu"
LOG=$OUT/qemu/h_boot$IMAGE.log
: > "$LOG"
fail=0

# One case: QEMU stopped at reset, the gdb commands given, the log searched for the expected line.
run_case() {
    name=$1; want=$2; shift 2
    PORT=$((20000 + ($$ + ${#name}) % 10000))
    qemu-system-arm -M netduino2 -nographic -monitor none -serial none -S -gdb tcp::$PORT -kernel "$ELF" &
    QEMU=$!
    sleep 1
    perl -e 'alarm shift; exec @ARGV' 30 "$GDB" -q -batch -nx "$ELF" -ex "target remote :$PORT" -ex "set confirm off" "$@" > "$OUT/qemu/case.log" 2>&1 || true
    kill $QEMU 2>/dev/null; wait $QEMU 2>/dev/null || true
    echo "=== $name" >> "$LOG"; cat "$OUT/qemu/case.log" >> "$LOG"
    if grep -q "$want" "$OUT/qemu/case.log"; then
        echo "  $name: ok" >> "$LOG"
    else
        echo "FAIL qemu_h_boot image $IMAGE: $name (expected \"$want\"; see $LOG)"
        fail=1
    fi
}

# netduino2's RAM starts as zeros: nothing kept, no DFU word.
run_case normal "RESULT main" \
    -ex "break main" -ex "break jump_to_dfu" -ex "continue" \
    -ex 'printf "RESULT %s\n", $pc == (unsigned)&main ? "main" : "elsewhere"'

run_case "dfu word" "RESULT dfu word 0 msp 20002250 vector 1fffc804" \
    -ex "set *(unsigned *)0x20003FF0 = 0xDEADBEEF" \
    -ex "break jump_to_dfu" -ex "break main" -ex "continue" \
    -ex 'printf "at jump_to_dfu: %d\n", $pc == ((unsigned)&jump_to_dfu & ~1)' \
    -ex "stepi" -ex "stepi" -ex "stepi" -ex "stepi" \
    -ex 'printf "RESULT dfu word %x msp %x vector %x\n", *(unsigned *)0x20003FF0, $msp, $r0'

# The switch: jog_held_at_start answers true; the image asks for a restart (AIRCR) with the word
# set, and after it the jump comes from the fresh start.
run_case jog "RESULT jog restart then jump, word 0" \
    -ex "break jog_held_at_start" -ex "break main" -ex "continue" \
    -ex "return 1" -ex "delete" -ex "break jump_to_dfu" -ex "break main" -ex "continue" \
    -ex 'printf "RESULT jog %s, word %x\n", $pc == ((unsigned)&jump_to_dfu & ~1) ? "restart then jump" : "no jump", *(unsigned *)0x20003FF0'

# Three starts on record (kept.starts, with its check word): the fourth goes to the loader.
run_case "fourth start" "RESULT fourth start to dfu" \
    -ex "set kept.starts_magic = 0x53545254" -ex "set kept.starts = 3" \
    -ex "set kept.starts_check = ~0x53545254u ^ (3u * 0x9E3779B9u)" \
    -ex "break jump_to_dfu" -ex "break main" -ex "continue" \
    -ex 'printf "RESULT fourth start %s\n", $pc == ((unsigned)&jump_to_dfu & ~1) ? "to dfu" : "ran"'

run_case "third start" "RESULT third start ran, starts 3" \
    -ex "set kept.starts_magic = 0x53545254" -ex "set kept.starts = 2" \
    -ex "set kept.starts_check = ~0x53545254u ^ (2u * 0x9E3779B9u)" \
    -ex "break jump_to_dfu" -ex "break main" -ex "continue" \
    -ex 'printf "RESULT third start %s, starts %d\n", $pc == (unsigned)&main ? "ran" : "to dfu", kept.starts'

# A fault: `diag fault`'s undefined instruction, run from main; the handler notes it and asks
# for a restart, and the next start finds the record and counts the start.
run_case fault "RESULT fault recorded why 2 pc set 1, starts 2" \
    -ex "break main" -ex "continue" \
    -ex "set \$pc = (unsigned)&board_diag_fault" -ex "delete" -ex "break h_fault" -ex "continue" \
    -ex "delete" -ex "break main" -ex "continue" \
    -ex 'printf "RESULT fault recorded why %d pc set %d, starts %d\n", kept.why, kept.pc == (((unsigned)&board_diag_fault) & ~1) || (kept.pc > ((unsigned)&board_diag_fault & ~1) && kept.pc < ((unsigned)&board_diag_fault & ~1) + 16), kept.starts'

if [ $fail = 0 ]; then
    echo "ok   qemu_h_boot image $IMAGE: normal start, DFU word, jog held, fourth failed start, fault recorded"
fi
exit $fail
