#!/usr/bin/env python3
"""XVF3800 UDP audio protocol v1 parser and deterministic reconstruction."""

from __future__ import annotations

import dataclasses
import struct
from collections.abc import Iterable

MAGIC = b"XVF1"
VERSION = 1
HEADER_BYTES = 40
SAMPLE_RATE_HZ = 16_000
SAMPLES_PER_PACKET = 320
PAYLOAD_BYTES = 640
SAMPLE_FORMAT_PCM_S16LE = 1
CHANNELS = 1
PACKET_BYTES = HEADER_BYTES + PAYLOAD_BYTES

FLAG_DISCONTINUITY = 1 << 0
FLAG_I2S_OVERFLOW = 1 << 1
FLAG_QUEUE_DROP = 1 << 2
FLAG_STREAM_START = 1 << 3
FLAG_MUTED = 1 << 4
KNOWN_FLAGS = (
    FLAG_DISCONTINUITY
    | FLAG_I2S_OVERFLOW
    | FLAG_QUEUE_DROP
    | FLAG_STREAM_START
    | FLAG_MUTED
)

HEADER_STRUCT = struct.Struct(">4sBBHQIIQHHHBB")
assert HEADER_STRUCT.size == HEADER_BYTES


class PacketError(ValueError):
    """Raised when a datagram violates the frozen UDP v1 contract."""


@dataclasses.dataclass(frozen=True)
class Packet:
    flags: int
    device_id: int
    boot_id: int
    sequence: int
    first_sample_index: int
    payload: bytes


@dataclasses.dataclass(frozen=True)
class Reconstruction:
    pcm_s16le: bytes
    first_sample_index: int
    last_sample_index_exclusive: int
    unique_packets: int
    duplicate_packets: int
    out_of_order_packets: int
    sequence_gaps: int
    sample_gap_samples: int
    discontinuity_packets: int
    i2s_overflow_packets: int
    queue_drop_packets: int
    stream_start_packets: int


def parse_packet(datagram: bytes) -> Packet:
    if len(datagram) < HEADER_BYTES:
        raise PacketError(
            f"datagram too short: {len(datagram)} < {HEADER_BYTES}"
        )
    (
        magic,
        version,
        header_bytes,
        flags,
        device_id,
        boot_id,
        sequence,
        first_sample_index,
        sample_rate_hz,
        samples_per_packet,
        payload_bytes,
        sample_format,
        channels,
    ) = HEADER_STRUCT.unpack_from(datagram)

    if magic != MAGIC:
        raise PacketError(f"bad magic: {magic!r}")
    if version != VERSION:
        raise PacketError(f"unsupported version: {version}")
    if header_bytes != HEADER_BYTES:
        raise PacketError(f"unsupported header size: {header_bytes}")
    if flags & ~KNOWN_FLAGS:
        raise PacketError(f"unknown flags set: 0x{flags:04x}")
    if sample_rate_hz != SAMPLE_RATE_HZ:
        raise PacketError(f"unexpected sample rate: {sample_rate_hz}")
    if samples_per_packet != SAMPLES_PER_PACKET:
        raise PacketError(
            f"unexpected samples per packet: {samples_per_packet}"
        )
    if payload_bytes != PAYLOAD_BYTES:
        raise PacketError(f"unexpected payload size: {payload_bytes}")
    if sample_format != SAMPLE_FORMAT_PCM_S16LE:
        raise PacketError(f"unexpected sample format: {sample_format}")
    if channels != CHANNELS:
        raise PacketError(f"unexpected channels: {channels}")
    if len(datagram) != header_bytes + payload_bytes:
        raise PacketError(
            f"datagram length {len(datagram)} != "
            f"{header_bytes + payload_bytes}"
        )
    if first_sample_index % SAMPLES_PER_PACKET != 0:
        raise PacketError(
            f"unaligned first_sample_index: {first_sample_index}"
        )

    return Packet(
        flags=flags,
        device_id=device_id,
        boot_id=boot_id,
        sequence=sequence,
        first_sample_index=first_sample_index,
        payload=datagram[header_bytes:],
    )


def build_packet(packet: Packet) -> bytes:
    """Build deterministic fixtures; production ESP encoding is tested in C++."""
    if len(packet.payload) != PAYLOAD_BYTES:
        raise PacketError(f"payload must be exactly {PAYLOAD_BYTES} bytes")
    if packet.flags & ~KNOWN_FLAGS:
        raise PacketError(f"unknown flags set: 0x{packet.flags:04x}")
    if packet.first_sample_index % SAMPLES_PER_PACKET != 0:
        raise PacketError("first_sample_index must align to 320 samples")
    return HEADER_STRUCT.pack(
        MAGIC,
        VERSION,
        HEADER_BYTES,
        packet.flags,
        packet.device_id,
        packet.boot_id,
        packet.sequence,
        packet.first_sample_index,
        SAMPLE_RATE_HZ,
        SAMPLES_PER_PACKET,
        PAYLOAD_BYTES,
        SAMPLE_FORMAT_PCM_S16LE,
        CHANNELS,
    ) + packet.payload


def reconstruct_packets(packets: Iterable[Packet]) -> Reconstruction:
    arrivals = list(packets)
    if not arrivals:
        raise PacketError("cannot reconstruct an empty capture")

    device_ids = {packet.device_id for packet in arrivals}
    boot_ids = {packet.boot_id for packet in arrivals}
    if len(device_ids) != 1:
        raise PacketError(f"capture contains multiple devices: {device_ids}")
    if len(boot_ids) != 1:
        raise PacketError(f"capture contains multiple boots: {boot_ids}")

    unique_by_sequence: dict[int, Packet] = {}
    duplicate_packets = 0
    out_of_order_packets = 0
    highest_arrival_sequence: int | None = None
    for packet in arrivals:
        if (
            highest_arrival_sequence is not None
            and packet.sequence < highest_arrival_sequence
        ):
            out_of_order_packets += 1
        highest_arrival_sequence = max(
            packet.sequence,
            highest_arrival_sequence
            if highest_arrival_sequence is not None
            else packet.sequence,
        )

        existing = unique_by_sequence.get(packet.sequence)
        if existing is not None:
            duplicate_packets += 1
            if existing != packet:
                raise PacketError(
                    f"conflicting duplicate sequence: {packet.sequence}"
                )
            continue
        unique_by_sequence[packet.sequence] = packet

    ordered = sorted(
        unique_by_sequence.values(),
        key=lambda packet: (packet.first_sample_index, packet.sequence),
    )
    sequences = sorted(unique_by_sequence)
    sequence_gaps = (sequences[-1] - sequences[0] + 1) - len(sequences)

    pcm = bytearray()
    cursor = ordered[0].first_sample_index
    first_sample_index = cursor
    sample_gap_samples = 0
    for packet in ordered:
        if packet.first_sample_index < cursor:
            raise PacketError(
                "overlapping sample ranges: "
                f"{packet.first_sample_index} < {cursor}"
            )
        if packet.first_sample_index > cursor:
            gap = packet.first_sample_index - cursor
            sample_gap_samples += gap
            pcm.extend(b"\x00\x00" * gap)
            cursor += gap
        pcm.extend(packet.payload)
        cursor += SAMPLES_PER_PACKET

    return Reconstruction(
        pcm_s16le=bytes(pcm),
        first_sample_index=first_sample_index,
        last_sample_index_exclusive=cursor,
        unique_packets=len(unique_by_sequence),
        duplicate_packets=duplicate_packets,
        out_of_order_packets=out_of_order_packets,
        sequence_gaps=sequence_gaps,
        sample_gap_samples=sample_gap_samples,
        discontinuity_packets=sum(
            bool(packet.flags & FLAG_DISCONTINUITY) for packet in ordered
        ),
        i2s_overflow_packets=sum(
            bool(packet.flags & FLAG_I2S_OVERFLOW) for packet in ordered
        ),
        queue_drop_packets=sum(
            bool(packet.flags & FLAG_QUEUE_DROP) for packet in ordered
        ),
        stream_start_packets=sum(
            bool(packet.flags & FLAG_STREAM_START) for packet in ordered
        ),
    )
