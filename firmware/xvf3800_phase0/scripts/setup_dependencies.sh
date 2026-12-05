#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PHASE0_ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
DEPS_DIR="$PHASE0_ROOT/.deps"
AUDIO_TOOLS_DIR="$DEPS_DIR/audio-tools"
AUDIO_TOOLS_URL="https://github.com/pschatzmann/arduino-audio-tools.git"
AUDIO_TOOLS_COMMIT="2731bb7ee25e2a8e75269d04b9e088542357608e"

mkdir -p "$DEPS_DIR"

if [ ! -d "$AUDIO_TOOLS_DIR/.git" ]; then
  git clone --filter=blob:none "$AUDIO_TOOLS_URL" "$AUDIO_TOOLS_DIR"
fi

git -C "$AUDIO_TOOLS_DIR" fetch --depth 1 origin "$AUDIO_TOOLS_COMMIT"
git -C "$AUDIO_TOOLS_DIR" checkout --detach "$AUDIO_TOOLS_COMMIT"

ACTUAL_COMMIT=$(git -C "$AUDIO_TOOLS_DIR" rev-parse HEAD)
if [ "$ACTUAL_COMMIT" != "$AUDIO_TOOLS_COMMIT" ]; then
  echo "Audio Tools commit mismatch: $ACTUAL_COMMIT" >&2
  exit 1
fi

echo "Audio Tools ready at $ACTUAL_COMMIT"
