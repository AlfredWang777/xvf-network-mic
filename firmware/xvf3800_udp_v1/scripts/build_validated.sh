#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PHASE1_ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
WORKSPACE_ROOT=$(CDPATH= cd -- "$PHASE1_ROOT/../.." && pwd)
PHASE0_ROOT="$WORKSPACE_ROOT/firmware/xvf3800_phase0"
SKETCH="$PHASE1_ROOT/arduino/XVF3800UDPV1"
BUILD_DIR="$PHASE1_ROOT/.build/XVF3800UDPV1Validated"
DEPS_DIR="$PHASE0_ROOT/.deps"
FQBN="esp32:esp32:XIAO_ESP32S3:PSRAM=opi"

if [ ! -d "$DEPS_DIR/audio-tools" ]; then
  "$PHASE0_ROOT/scripts/setup_dependencies.sh"
fi

arduino-cli compile \
  --fqbn "$FQBN" \
  --libraries "$DEPS_DIR" \
  --build-property \
    compiler.cpp.extra_flags="-DXVF_PROCESSED_DOA_PRESENCE_VALIDATED=1" \
  --build-path "$BUILD_DIR" \
  "$SKETCH"
