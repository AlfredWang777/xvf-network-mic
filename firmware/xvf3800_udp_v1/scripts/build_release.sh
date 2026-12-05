#!/bin/sh
# Build the reviewed three-target application with the deployed board profile.
set -eu
umask 077
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cli=${ARDUINO_CLI:-arduino-cli}
if ! command -v "$cli" >/dev/null 2>&1 && [ -z "${ARDUINO_CLI:-}" ]; then
  cli=/opt/homebrew/bin/arduino-cli
fi
libs="$root/.build/pinned-libraries"
sketch="$root/arduino/XVF3800UDPV1"
[ -f "$sketch/secrets.h" ] || { echo "Missing private deployment header" >&2; exit 1; }
"$cli" version | grep -Eq 'Version: 1\.5\.1([[:space:]]|$)' || { echo "Requires arduino-cli 1.5.1" >&2; exit 1; }
"$cli" core list | awk '$1=="esp32:esp32" && $2=="3.3.10"{found=1} END{exit !found}' || { echo "Requires esp32:esp32 3.3.10" >&2; exit 1; }
python3 - "$libs" <<'PY'
import hashlib
from pathlib import Path
import sys

root = Path(sys.argv[1])
tree = hashlib.sha256()
for path in sorted(root.rglob("*")):
    if path.is_file():
        tree.update(path.relative_to(root).as_posix().encode() + b"\0")
        tree.update(hashlib.sha256(path.read_bytes()).digest())
if tree.hexdigest() != "14850c3783477820be4f8b8bfccf9b4919f8389f29c321cee1432a70deb2768a":
    sys.exit("Pinned audio-tools tree missing or changed; see RELEASE-20261130.md")
PY
# The Arduino core records __DATE__/__TIME__, and the image embeds the ELF hash.
# Recreate the reviewed compiler clock and debug paths from a fresh directory.
work=$(mktemp -d "$root/.build/release-XXXXXXXX")
build="$work/build"
historical="$root/.build/stability-I1uvuJxn"
maps="-ffile-prefix-map=$work=$historical -ffile-prefix-map=$sketch=$historical/XVF3800UDPV1"
export SOURCE_DATE_EPOCH=1796067373
cd "$work"
"$cli" compile --fqbn esp32:esp32:XIAO_ESP32S3:PSRAM=opi \
  --libraries "$libs" \
  --build-property "compiler.c.extra_flags=$maps" \
  --build-property "compiler.S.extra_flags=$maps" \
  --build-property "compiler.cpp.extra_flags=-DXVF_PROCESSED_DOA_PRESENCE_VALIDATED=1 -DXVF_SELECTED_I2S_CHANNEL=0 $maps" \
  --build-path "$build" "$sketch"
expected=53129a9c1a5a1ae625135f4487ad49deb61990453881ac94f7977f6af9ebe06d
printf '%s  %s\n' "$expected" "$build/XVF3800UDPV1.ino.bin" | shasum -a 256 -c -
