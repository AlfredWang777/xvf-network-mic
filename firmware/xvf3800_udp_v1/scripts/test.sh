#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PHASE1_ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
BUILD_DIR="$PHASE1_ROOT/.build/tests"

mkdir -p "$BUILD_DIR"

python3 -m unittest discover \
  -s "$PHASE1_ROOT/tests" \
  -p "test_*.py" \
  -v

c++ \
  -std=c++17 \
  -Wall \
  -Wextra \
  -Werror \
  -I "$PHASE1_ROOT/arduino/XVF3800UDPV1" \
  "$PHASE1_ROOT/tests/protocol_v1_test.cpp" \
  -o "$BUILD_DIR/protocol_v1_test"

"$BUILD_DIR/protocol_v1_test"

c++ \
  -std=c++17 \
  -Wall \
  -Wextra \
  -Werror \
  -I "$PHASE1_ROOT/arduino/XVF3800UDPV1" \
  "$PHASE1_ROOT/tests/aec_reference_v1_test.cpp" \
  -o "$BUILD_DIR/aec_reference_v1_test"

"$BUILD_DIR/aec_reference_v1_test"

c++ \
  -std=c++17 \
  -Wall \
  -Wextra \
  -Werror \
  -DXVF_SELECTED_I2S_CHANNEL=1 \
  -I "$PHASE1_ROOT/arduino/XVF3800UDPV1" \
  "$PHASE1_ROOT/tests/protocol_v1_test.cpp" \
  -o "$BUILD_DIR/protocol_v1_asr_test"

"$BUILD_DIR/protocol_v1_asr_test"

c++ \
  -std=c++17 \
  -Wall \
  -Wextra \
  -Werror \
  -I "$PHASE1_ROOT/arduino/XVF3800UDPV1" \
  "$PHASE1_ROOT/tests/xvf_command_retry_policy_test.cpp" \
  -o "$BUILD_DIR/xvf_command_retry_policy_test"

"$BUILD_DIR/xvf_command_retry_policy_test"

for test_name in speech_presence_test aec_reference_freshness_test aec_reference_v1_boundary_test; do
  c++ -std=c++17 -Wall -Wextra -Werror \
    -I "$PHASE1_ROOT/arduino/XVF3800UDPV1" \
    "$PHASE1_ROOT/tests/$test_name.cpp" \
    -o "$BUILD_DIR/$test_name"
  "$BUILD_DIR/$test_name"
done
