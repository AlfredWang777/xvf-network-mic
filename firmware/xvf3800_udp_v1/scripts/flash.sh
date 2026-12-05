#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PHASE1_ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
SKETCH="$PHASE1_ROOT/arduino/XVF3800UDPV1"
BUILD_DIR="$PHASE1_ROOT/.build/XVF3800UDPV1"
FQBN="esp32:esp32:XIAO_ESP32S3:PSRAM=opi"

"$SCRIPT_DIR/build.sh"

if [ -n "${PORT:-}" ]; then
  SELECTED_PORT=$PORT
else
  set -- /dev/cu.usbmodem*
  if [ "$#" -ne 1 ] || [ ! -c "$1" ]; then
    echo "Expected exactly one /dev/cu.usbmodem* device." >&2
    echo "Reconnect XIAO or run PORT=/dev/cu.usbmodemXXXXX $0" >&2
    exit 1
  fi
  SELECTED_PORT=$1
fi

if [ ! -c "$SELECTED_PORT" ]; then
  echo "Serial port is not a character device: $SELECTED_PORT" >&2
  exit 1
fi

echo "Uploading UDP v1 only to XIAO ESP32-S3 at $SELECTED_PORT"
arduino-cli upload \
  --fqbn "$FQBN" \
  --port "$SELECTED_PORT" \
  --input-dir "$BUILD_DIR" \
  "$SKETCH"

echo "Serial monitor:"
echo "arduino-cli monitor --port $SELECTED_PORT --config baudrate=115200"
