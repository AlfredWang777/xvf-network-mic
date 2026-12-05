#!/usr/bin/env python3

import json
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import wave
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "mac_tools"))

from udp_v1 import (  # noqa: E402
    FLAG_DISCONTINUITY,
    FLAG_STREAM_START,
    PAYLOAD_BYTES,
    Packet,
    build_packet,
)


class ReceiverIntegrationTests(unittest.TestCase):
    def test_udp_to_wav_with_reorder_and_gap(self) -> None:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
            probe.bind(("127.0.0.1", 0))
            port = probe.getsockname()[1]

        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "capture.wav"
            metadata = Path(directory) / "capture.json"
            process = subprocess.Popen(
                [
                    sys.executable,
                    str(ROOT / "mac_tools" / "receive_udp_v1.py"),
                    "--bind",
                    "127.0.0.1",
                    "--port",
                    str(port),
                    "--duration",
                    "0.1",
                    "--output-wav",
                    str(output),
                    "--metadata",
                    str(metadata),
                    "--first-packet-timeout",
                    "2",
                    "--inter-packet-timeout",
                    "1",
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            time.sleep(0.2)
            packets = {
                sequence: build_packet(
                    Packet(
                        flags=(
                            FLAG_STREAM_START
                            if sequence == 0
                            else (
                                FLAG_DISCONTINUITY if sequence == 4 else 0
                            )
                        ),
                        device_id=0x001122334455,
                        boot_id=0x12345678,
                        sequence=sequence,
                        first_sample_index=sequence * 320,
                        payload=bytes([sequence]) * PAYLOAD_BYTES,
                    )
                )
                for sequence in (0, 1, 2, 4)
            }
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sender:
                for sequence in (0, 2, 1, 4):
                    sender.sendto(packets[sequence], ("127.0.0.1", port))

            stdout, stderr = process.communicate(timeout=5)
            self.assertEqual(
                process.returncode,
                0,
                msg=f"stdout={stdout}\nstderr={stderr}",
            )
            result = json.loads(metadata.read_text(encoding="utf-8"))
            self.assertTrue(result["completed"])
            self.assertEqual(result["unique_packets"], 4)
            self.assertEqual(result["sequence_gaps"], 1)
            self.assertEqual(result["out_of_order_packets"], 1)
            self.assertEqual(result["sample_gap_samples"], 320)
            with wave.open(str(output), "rb") as wav_file:
                self.assertEqual(wav_file.getframerate(), 16_000)
                self.assertEqual(wav_file.getnchannels(), 1)
                self.assertEqual(wav_file.getsampwidth(), 2)
                self.assertEqual(wav_file.getnframes(), 1_600)
                pcm = wav_file.readframes(1_600)
            self.assertEqual(
                pcm[PAYLOAD_BYTES * 3 : PAYLOAD_BYTES * 4],
                b"\x00" * PAYLOAD_BYTES,
            )


if __name__ == "__main__":
    unittest.main()
