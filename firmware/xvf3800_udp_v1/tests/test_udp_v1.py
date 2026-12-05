#!/usr/bin/env python3

import struct
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "mac_tools"))

from udp_v1 import (  # noqa: E402
    FLAG_DISCONTINUITY,
    FLAG_QUEUE_DROP,
    FLAG_STREAM_START,
    HEADER_BYTES,
    MAGIC,
    PACKET_BYTES,
    PAYLOAD_BYTES,
    SAMPLE_RATE_HZ,
    SAMPLES_PER_PACKET,
    Packet,
    PacketError,
    build_packet,
    parse_packet,
    reconstruct_packets,
)


def fixture(
    sequence: int,
    sample_index: int,
    *,
    byte: int,
    flags: int = 0,
) -> Packet:
    return Packet(
        flags=flags,
        device_id=0x001122334455,
        boot_id=0x89ABCDEF,
        sequence=sequence,
        first_sample_index=sample_index,
        payload=bytes([byte]) * PAYLOAD_BYTES,
    )


class HeaderTests(unittest.TestCase):
    def test_exact_frozen_header_layout(self) -> None:
        packet = fixture(
            0x10203040,
            0x0102030405060680,
            byte=0x5A,
            flags=FLAG_DISCONTINUITY | FLAG_QUEUE_DROP,
        )
        encoded = build_packet(packet)
        self.assertEqual(len(encoded), PACKET_BYTES)
        self.assertEqual(encoded[0:4], MAGIC)
        self.assertEqual(encoded[4], 1)
        self.assertEqual(encoded[5], HEADER_BYTES)
        self.assertEqual(encoded[6:8], b"\x00\x05")
        self.assertEqual(encoded[8:16], b"\x00\x00\x00\x11\x22\x33\x44\x55")
        self.assertEqual(encoded[16:20], b"\x89\xab\xcd\xef")
        self.assertEqual(encoded[20:24], b"\x10\x20\x30\x40")
        self.assertEqual(
            encoded[24:32], b"\x01\x02\x03\x04\x05\x06\x06\x80"
        )
        self.assertEqual(
            struct.unpack(">HHHBB", encoded[32:40]),
            (SAMPLE_RATE_HZ, SAMPLES_PER_PACKET, PAYLOAD_BYTES, 1, 1),
        )
        self.assertEqual(parse_packet(encoded), packet)

    def test_rejects_invalid_contract_fields(self) -> None:
        encoded = bytearray(build_packet(fixture(0, 0, byte=0)))
        mutations = [
            (0, ord("B")),
            (4, 2),
            (5, 41),
            (32, 0),
            (38, 2),
            (39, 2),
        ]
        for index, value in mutations:
            candidate = bytearray(encoded)
            candidate[index] = value
            with self.subTest(index=index):
                with self.assertRaises(PacketError):
                    parse_packet(bytes(candidate))

    def test_rejects_wrong_lengths_and_alignment(self) -> None:
        encoded = build_packet(fixture(0, 0, byte=0))
        with self.assertRaises(PacketError):
            parse_packet(encoded[:-1])
        with self.assertRaises(PacketError):
            parse_packet(encoded + b"\x00")
        with self.assertRaises(PacketError):
            build_packet(fixture(0, 1, byte=0))


class ReconstructionTests(unittest.TestCase):
    def test_reorders_without_inserting_silence(self) -> None:
        packets = [
            fixture(10, 0, byte=0x10, flags=FLAG_STREAM_START),
            fixture(12, 640, byte=0x12),
            fixture(11, 320, byte=0x11),
        ]
        result = reconstruct_packets(packets)
        self.assertEqual(result.out_of_order_packets, 1)
        self.assertEqual(result.sequence_gaps, 0)
        self.assertEqual(result.sample_gap_samples, 0)
        self.assertEqual(result.pcm_s16le[:PAYLOAD_BYTES], bytes([0x10]) * 640)
        self.assertEqual(
            result.pcm_s16le[PAYLOAD_BYTES : PAYLOAD_BYTES * 2],
            bytes([0x11]) * 640,
        )

    def test_fills_sample_gap_with_pcm16_silence(self) -> None:
        packets = [
            fixture(20, 0, byte=0x20),
            fixture(
                22,
                640,
                byte=0x22,
                flags=FLAG_DISCONTINUITY | FLAG_QUEUE_DROP,
            ),
        ]
        result = reconstruct_packets(packets)
        self.assertEqual(result.sequence_gaps, 1)
        self.assertEqual(result.sample_gap_samples, 320)
        self.assertEqual(
            result.pcm_s16le[PAYLOAD_BYTES : PAYLOAD_BYTES * 2],
            b"\x00" * PAYLOAD_BYTES,
        )
        self.assertEqual(result.discontinuity_packets, 1)
        self.assertEqual(result.queue_drop_packets, 1)

    def test_counts_identical_duplicate_and_rejects_conflict(self) -> None:
        packet = fixture(1, 0, byte=1)
        result = reconstruct_packets([packet, packet])
        self.assertEqual(result.unique_packets, 1)
        self.assertEqual(result.duplicate_packets, 1)

        with self.assertRaises(PacketError):
            reconstruct_packets([packet, fixture(1, 0, byte=2)])

    def test_rejects_multiple_boots(self) -> None:
        first = fixture(1, 0, byte=1)
        second = Packet(
            flags=0,
            device_id=first.device_id,
            boot_id=first.boot_id + 1,
            sequence=2,
            first_sample_index=320,
            payload=bytes([2]) * PAYLOAD_BYTES,
        )
        with self.assertRaises(PacketError):
            reconstruct_packets([first, second])


if __name__ == "__main__":
    unittest.main()
