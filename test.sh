#!/bin/sh
# Runs the tests in Tests/. None needs a device.
#
# Swift: standalone test programs (there is no Xcode, so no XCTest). Each Tests/*Tests.swift
# names the app sources it needs on its first line:
#   // sources: Sources/Format.swift Sources/Other.swift
# Python: Tests/test_*.py, for vna.py and vnacal.py; the driver tests talk to a stand-in on a
# pseudo-terminal (Tests/fake_device.py).
#
#   ./test.sh               run every test
#   ./test.sh Calibration   run the tests with that in their name (case matters)
#   ./test.sh firmware      the open firmware's host tests only (firmware/test.sh)
set -e
cd "$(dirname "$0")"
mkdir -p build/tests
status=0
for t in Tests/*Tests.swift; do
    name=$(basename "$t" .swift)
    case "$name" in *"$1"*) ;; *) continue ;; esac
    sources=$(sed -n '1s|^// sources: ||p' "$t")
    # shellcheck disable=SC2086
    if swiftc -O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos14.0" \
        $sources Tests/Support.swift "$t" -o "build/tests/$name"; then
        "build/tests/$name" || status=1
    else
        echo "FAIL $name: didn't compile"
        status=1
    fi
done
for t in Tests/test_*.py; do
    name=$(basename "$t" .py)
    case "$name" in *"$1"*) ;; *) continue ;; esac
    if python3 -m unittest -q "Tests/$name.py" 2> "build/tests/$name.log"; then
        echo "ok   $name: $(sed -n 's/^Ran \([0-9]*\) tests.*/\1/p' "build/tests/$name.log") tests"
    else
        cat "build/tests/$name.log"
        echo "FAIL $name"
        status=1
    fi
done
# The open firmware's host tests: run with no name given, or a name in "firmware".
case firmware in *"$1"*)
    if ls -d "$HOME"/Applications/arm-gnu-toolchain/arm-gnu-toolchain-*/bin >/dev/null 2>&1; then
        firmware/test.sh || status=1
    else
        echo "skip firmware: the Arm toolchain isn't in ~/Applications/arm-gnu-toolchain (see firmware/README.md)"
    fi
    ;;
esac
exit $status
