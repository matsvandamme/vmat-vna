#!/bin/bash
# Decompiles a raw Cortex-M image with Ghidra, headless.
#   run.sh NAME IMAGE BASE      e.g. run.sh app_060 ../../vendor/060/update.bin 0x08010000
# Output (the Ghidra project, NAME.log and the pseudocode) goes to firmware/vendor/analysis/gh,
# which git ignores: it is derived from the vendor's firmware and must not be committed.
set -e
W=$(cd "$(dirname "$0")" && pwd)
OUT=${OUT:-$W/../../vendor/analysis/gh}
mkdir -p "$OUT"
export JAVA_HOME=${JAVA_HOME:-/opt/homebrew/opt/openjdk/libexec/openjdk.jdk/Contents/Home}
G=${GHIDRA_INSTALL_DIR:-$HOME/Applications/ghidra_12.2_PUBLIC}
"$G/support/analyzeHeadless" "$OUT/proj" "$1" -import "$2" -overwrite -loader BinaryLoader -loader-baseAddr "$3" \
  -processor ARM:LE:32:Cortex -cspec default -scriptPath "$W/scripts" -preScript SeedCortexM.java \
  -postScript DumpAll.java "$OUT/$1" -analysisTimeoutPerFile 900 > "$OUT/$1.log" 2>&1
grep -E "SeedCortexM:|DumpAll:|ERROR|Exception" "$OUT/$1.log" | head -12
