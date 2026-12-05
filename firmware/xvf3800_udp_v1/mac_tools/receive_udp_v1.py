#!/usr/bin/env python3
"""Receive XVF3800 UDP v1, validate continuity, and write a diagnostic WAV."""

from __future__ import annotations

import argparse
import json
import math
import socket
import statistics
import sys
import time
import wave
from datetime import datetime, timezone
from pathlib import Path

from udp_v1 import (
    FLAG_DISCONTINUITY,
    FLAG_I2S_OVERFLOW,
    FLAG_QUEUE_DROP,
    FLAG_STREAM_START,
    PACKET_BYTES,
    SAMPLE_RATE_HZ,
    SAMPLES_PER_PACKET,
    Packet,
    PacketError,
    parse_packet,
    reconstruct_packets,
)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--bind", default="0.0.0.0")
    parser.add_argument("--port", type=int, default=12345)
    parser.add_argument("--duration", type=float, required=True)
    parser.add_argument("--output-wav", type=Path, required=True)
    parser.add_argument("--metadata", type=Path)
    parser.add_argument("--sender-ip")
    parser.add_argument("--device-id")
    parser.add_argument(
        "--wait-for-stream-start",
        action="store_true",
        help="Ignore the current stream until a packet sets STREAM_START.",
    )
    parser.add_argument("--first-packet-timeout", type=float, default=30)
    parser.add_argument("--inter-packet-timeout", type=float, default=5)
    return parser.parse_args()


def percentile(values: list[float], quantile: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    index = round((len(ordered) - 1) * quantile)
    return ordered[index]


def write_wav(path: Path, pcm_s16le: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(path), "wb") as output:
        output.setnchannels(1)
        output.setsampwidth(2)
        output.setframerate(SAMPLE_RATE_HZ)
        output.writeframes(pcm_s16le)


def main() -> int:
    args = parse_args()
    if not math.isfinite(args.duration) or args.duration <= 0:
        print("--duration must be a positive finite number", file=sys.stderr)
        return 2
    expected_samples = round(args.duration * SAMPLE_RATE_HZ)
    expected_samples -= expected_samples % SAMPLES_PER_PACKET
    if expected_samples <= 0:
        print("--duration is shorter than one 20 ms packet", file=sys.stderr)
        return 2

    requested_device_id = (
        int(args.device_id, 16) if args.device_id is not None else None
    )
    metadata_path = args.metadata or args.output_wav.with_suffix(".json")
    packets: list[Packet] = []
    arrival_times: list[float] = []
    source_ports: set[int] = set()
    invalid_datagrams = 0
    unexpected_sender_datagrams = 0
    prestart_ignored_datagrams = 0
    selected_sender_ip: str | None = args.sender_ip
    selected_device_id: int | None = requested_device_id
    selected_boot_id: int | None = None
    first_sample_index: int | None = None
    capture_started_utc = datetime.now(timezone.utc)
    failure: str | None = None

    udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    udp.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4 * 1024 * 1024)
    udp.bind((args.bind, args.port))
    udp.settimeout(args.first_packet_timeout)
    print(
        f"Listening on {args.bind}:{args.port} for "
        f"{expected_samples // SAMPLES_PER_PACKET} UDP v1 packets "
        f"({expected_samples / SAMPLE_RATE_HZ:.3f} s)...",
        flush=True,
    )

    try:
        while True:
            try:
                datagram, source = udp.recvfrom(PACKET_BYTES + 1)
            except socket.timeout:
                failure = (
                    "first packet timeout"
                    if not packets
                    else "inter-packet timeout"
                )
                break

            received_at = time.monotonic()
            source_ip, source_port = source
            if selected_sender_ip is not None and source_ip != selected_sender_ip:
                unexpected_sender_datagrams += 1
                continue
            try:
                packet = parse_packet(datagram)
            except PacketError:
                invalid_datagrams += 1
                continue
            if (
                args.wait_for_stream_start
                and not packets
                and not (packet.flags & FLAG_STREAM_START)
            ):
                prestart_ignored_datagrams += 1
                continue
            if (
                selected_device_id is not None
                and packet.device_id != selected_device_id
            ):
                unexpected_sender_datagrams += 1
                continue

            if selected_sender_ip is None:
                selected_sender_ip = source_ip
            if selected_device_id is None:
                selected_device_id = packet.device_id
            if selected_boot_id is None:
                selected_boot_id = packet.boot_id
                first_sample_index = packet.first_sample_index
                udp.settimeout(args.inter_packet_timeout)
            elif packet.boot_id != selected_boot_id:
                failure = (
                    f"device restarted during capture: "
                    f"{selected_boot_id:08x} -> {packet.boot_id:08x}"
                )
                break

            packets.append(packet)
            arrival_times.append(received_at)
            source_ports.add(source_port)
            assert first_sample_index is not None
            captured_span = (
                packet.first_sample_index
                + SAMPLES_PER_PACKET
                - first_sample_index
            )
            if len(packets) % 500 == 0:
                print(
                    f"Received {len(packets)} packets; "
                    f"audio span {captured_span / SAMPLE_RATE_HZ:.1f} s",
                    flush=True,
                )
            if captured_span >= expected_samples:
                break
    except KeyboardInterrupt:
        failure = "interrupted"
    finally:
        udp.close()

    if not packets:
        print(f"Capture failed: {failure or 'no valid packets'}", file=sys.stderr)
        return 1

    try:
        reconstruction = reconstruct_packets(packets)
    except PacketError as error:
        print(f"Capture reconstruction failed: {error}", file=sys.stderr)
        return 1

    pcm = reconstruction.pcm_s16le[: expected_samples * 2]
    completed = len(pcm) == expected_samples * 2 and failure is None
    write_wav(args.output_wav, pcm)

    intervals_ms = [
        (later - earlier) * 1000
        for earlier, later in zip(arrival_times, arrival_times[1:])
    ]
    deviations_ms = [abs(interval - 20.0) for interval in intervals_ms]
    sequence_expected = (
        reconstruction.unique_packets + reconstruction.sequence_gaps
    )
    loss_rate = (
        reconstruction.sequence_gaps / sequence_expected
        if sequence_expected
        else 0.0
    )
    summary = {
        "schema": "xvf3800-udp-v1-capture-v1",
        "started_at_utc": capture_started_utc.isoformat(),
        "completed": completed,
        "failure": failure,
        "sender_ip": selected_sender_ip,
        "source_ports": sorted(source_ports),
        "device_id": (
            f"{selected_device_id:012x}"
            if selected_device_id is not None
            else None
        ),
        "boot_id": (
            f"{selected_boot_id:08x}"
            if selected_boot_id is not None
            else None
        ),
        "sample_rate_hz": SAMPLE_RATE_HZ,
        "requested_duration_seconds": expected_samples / SAMPLE_RATE_HZ,
        "written_duration_seconds": len(pcm) / 2 / SAMPLE_RATE_HZ,
        "valid_arrival_packets": len(packets),
        "unique_packets": reconstruction.unique_packets,
        "duplicate_packets": reconstruction.duplicate_packets,
        "out_of_order_packets": reconstruction.out_of_order_packets,
        "sequence_gaps": reconstruction.sequence_gaps,
        "sequence_loss_rate": loss_rate,
        "sample_gap_samples": reconstruction.sample_gap_samples,
        "sample_gap_seconds": (
            reconstruction.sample_gap_samples / SAMPLE_RATE_HZ
        ),
        "discontinuity_packets": reconstruction.discontinuity_packets,
        "i2s_overflow_packets": reconstruction.i2s_overflow_packets,
        "queue_drop_packets": reconstruction.queue_drop_packets,
        "stream_start_packets": reconstruction.stream_start_packets,
        "invalid_datagrams": invalid_datagrams,
        "unexpected_sender_datagrams": unexpected_sender_datagrams,
        "prestart_ignored_datagrams": prestart_ignored_datagrams,
        "interarrival_ms": {
            "mean": statistics.fmean(intervals_ms) if intervals_ms else 0.0,
            "stdev": statistics.pstdev(intervals_ms)
            if len(intervals_ms) > 1
            else 0.0,
            "p95_absolute_deviation_from_20ms": percentile(
                deviations_ms, 0.95
            ),
            "max": max(intervals_ms, default=0.0),
        },
        "flag_counts_from_arrivals": {
            "discontinuity": sum(
                bool(packet.flags & FLAG_DISCONTINUITY)
                for packet in packets
            ),
            "i2s_overflow": sum(
                bool(packet.flags & FLAG_I2S_OVERFLOW) for packet in packets
            ),
            "queue_drop": sum(
                bool(packet.flags & FLAG_QUEUE_DROP) for packet in packets
            ),
            "stream_start": sum(
                bool(packet.flags & FLAG_STREAM_START) for packet in packets
            ),
        },
        "wav": str(args.output_wav),
    }
    metadata_path.parent.mkdir(parents=True, exist_ok=True)
    metadata_path.write_text(
        json.dumps(summary, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    print(
        f"Wrote {summary['written_duration_seconds']:.3f} s to "
        f"{args.output_wav}",
        flush=True,
    )
    print(
        f"packets={reconstruction.unique_packets} "
        f"loss={loss_rate:.6%} "
        f"out_of_order={reconstruction.out_of_order_packets} "
        f"sample_gap={reconstruction.sample_gap_samples} "
        f"queue_drop_flags={reconstruction.queue_drop_packets}",
        flush=True,
    )
    print(f"Metadata: {metadata_path}", flush=True)
    return 0 if completed else 1


if __name__ == "__main__":
    raise SystemExit(main())
