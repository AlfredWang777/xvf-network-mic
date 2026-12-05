"""Exercise the deployed Arduino sender with a deterministic UDP socket and queue."""
from pathlib import Path
import subprocess
import tempfile
import unittest


class SenderTests(unittest.TestCase):
    def test_thirteen_sender_scenarios(self):
        tests = Path(__file__).resolve().parent
        sketch = tests.parent / "arduino" / "XVF3800UDPV1"
        source = (sketch / "XVF3800UDPV1.ino").read_text()
        start = source.index("bool sendDatagram(")
        end = source.index("bool sendMetadataRecord(", start)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)
            (path / "sender_under_test.inc").write_text(source[start:end])
            exe = path / "sender_test"
            subprocess.run([
                "c++", "-std=c++17", "-Wall", "-Wextra", "-Werror",
                "-I", str(sketch), "-I", tmp, str(tests / "audio_sender_test.cpp"),
                "-o", str(exe),
            ], check=True)
            subprocess.run([str(exe)], check=True)
