#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
if [ "${1:-}" = "--release" ]; then
  [ "$#" -eq 1 ] || { echo "Usage: $0 --release" >&2; exit 2; }
  exec "$SCRIPT_DIR/build_release.sh"
fi
PHASE1_ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
WORKSPACE_ROOT=$(CDPATH= cd -- "$PHASE1_ROOT/../.." && pwd)
PHASE0_ROOT="$WORKSPACE_ROOT/firmware/xvf3800_phase0"
SKETCH="$PHASE1_ROOT/arduino/XVF3800UDPV1"
BUILD_DIR="$PHASE1_ROOT/.build/XVF3800UDPV1"
DEPS_DIR="$PHASE0_ROOT/.deps"
FQBN="esp32:esp32:XIAO_ESP32S3:PSRAM=opi"

if [ ! -d "$DEPS_DIR/audio-tools" ]; then
  "$PHASE0_ROOT/scripts/setup_dependencies.sh"
fi

arduino-cli compile \
  --fqbn "$FQBN" \
  --libraries "$DEPS_DIR" \
  --build-path "$BUILD_DIR" \
  "$SKETCH"
