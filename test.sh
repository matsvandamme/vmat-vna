#!/bin/sh
# Runs the tests in Tests/. They need no device: the driver tests talk to a
# stand-in on a pseudo-terminal (Tests/fake_device.py).
#
#   ./test.sh               run every test
#   ./test.sh calibration   run Tests/test_calibration.py only
set -e
cd "$(dirname "$0")"
exec python3 -m unittest discover -s Tests -p "test_*${1}*.py"
