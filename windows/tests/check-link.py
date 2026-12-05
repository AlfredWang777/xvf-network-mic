"""Compare a filtered Mac Ethernet pcap of XIAO XVF1 with Windows WASAPI capture.
Supply the Windows bridge's one-shot arrival trace and the timestamped CABLE capture.
"""
import argparse
import csv
import json
from pathlib import Path
import struct

import numpy as np


def stats(values):
    if not len(values):
        return None
    return dict(zip(("p50", "p95", "p99", "max"), np.percentile(values, [50, 95, 99, 100]).round(2).tolist()))


def source_frames(path):
    data = path.read_bytes()
    endian = {b"\xd4\xc3\xb2\xa1": "<", b"\xa1\xb2\xc3\xd4": ">",
              b"\x4d\x3c\xb2\xa1": "<", b"\xa1\xb2\x3c\x4d": ">"}[data[:4]]
    if struct.unpack_from(endian + "I", data, 20)[0] != 1:
        raise ValueError("Expected Ethernet pcap")
    frames = {}
    pos = 24
    while pos < len(data):
        size = struct.unpack_from(endian + "I", data, pos + 8)[0]
        pkt = data[pos + 16:pos + 16 + size]
        pos += 16 + size
        if pkt[12:14] != b"\x08\x00" or pkt[23] != 17 or pkt[26:30] != bytes([10, 10, 10, 176]):
            continue
        udp = 14 + 4 * (pkt[14] & 15)
        port, length = struct.unpack_from(">HH", pkt, udp + 2)
        b = pkt[udp + 8:udp + length]
        if port != 12345 or len(b) != 680 or b[:6] != b"XVF1\x01\x28" or b[32:40] != bytes.fromhex("3e80014002800101"):
            continue
        frames[struct.unpack_from(">II", b, 16)] = np.frombuffer(b, "<i2", 320, 40)
    return frames


def capture(path):
    raw = path.read_bytes()
    pos = 0
    blocks, stamps, lengths, flags, positions = [], [], [], [], []
    while pos < len(raw):
        qpc, _, dev, n, flag = struct.unpack_from("<qqqii", raw, pos)
        pos += 32
        blocks.append(np.frombuffer(raw, "<f4", 2*n, pos)[::2])
        pos += 8*n
        stamps.append(qpc/1e7)
        lengths.append(n)
        flags.append(flag)
        positions.append(dev)
    edges = np.r_[0, np.cumsum(lengths)]
    bad = (np.array(flags) & 5) != 0
    bad[1:] |= np.diff(positions) != lengths[:-1]
    return np.concatenate(blocks)[::3].astype(float), np.array(stamps), edges, bad


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("pcap", "arrivals", "cable"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    frames = source_frames(args.pcap)
    with args.arrivals.open(encoding="utf-8-sig", newline="") as f:
        rows = [(int(r["boot"]), int(r["seq"]), int(r["qpc"])/int(r["frequency"])) for r in csv.DictReader(f)]
    if len({r[0] for r in rows}) != 1:
        raise ValueError("Use a single boot per measurement")
    seqs = [r[1] for r in rows]
    # Modulo arithmetic keeps the span correct across a 32-bit sequence wrap.
    offsets = [(s - seqs[0]) % 2**32 for s in seqs]
    if max(offsets) >= 2**31:
        raise ValueError("Capture started with reordering; trim initial rows")
    y, q, edges, bad = capture(args.cable)
    energies = np.r_[0, np.cumsum(y*y)]
    sums = np.r_[0, np.cumsum(y)]
    den = np.sqrt(np.maximum(energies[320:]-energies[:-320]-(sums[320:]-sums[:-320])**2/320, 1e-16))
    scored, delays, ambiguous, checked = [], [], 0, 0
    audible_checked = audible_matched = 0
    for boot, seq, t in rows:
        x = frames.get((boot, seq))
        if x is None or np.std(x) < 2 or t < q[0] or t+.65 > q[-1]:
            continue
        start = max(0, q.searchsorted(t)-1)
        end = min(len(q)-1, q.searchsorted(t+.65))
        if np.any(bad[start:end+1]):
            continue
        a, b = edges[start]//3, edges[end]//3
        h = x - np.mean(x)
        cc = np.correlate(y[a:b], h/np.linalg.norm(h), "valid") / den[a:b-319]
        best = int(cc.argmax())
        peak = float(cc[best])
        checked += 1
        scored.append(peak)
        if np.max(np.abs(x.astype(int))) >= 32:
            audible_checked += 1
            audible_matched += int(peak >= .85)
        if peak < .85:
            continue
        outside = np.r_[cc[:max(0,best-32)], cc[best+33:]]
        if len(outside) and peak-outside.max() < .03:
            ambiguous += 1
            continue
        loc = 3*(a+best)
        k = edges.searchsorted(loc, "right")-1
        delays.append(1000*(q[k]+(loc-edges[k])/48000-t))
    print(json.dumps(dict(windows_frames=len(rows), missing=max(offsets)+1-len(set(offsets)),
                          duplicate=len(rows)-len(set(offsets)), interarrival_ms=stats(1000*np.diff([r[2] for r in rows])),
                          mac_unique_frames=len(frames), checked_frames=checked, matched=sum(v>=.85 for v in scored),
                          median_correlation=round(float(np.median(scored)),4) if scored else None,
                          above_quiet_threshold_checked=audible_checked, above_quiet_threshold_matched=audible_matched,
                          ambiguous=ambiguous, timing_pairs=len(delays), udp_to_cable_ms=stats(delays)),indent=2))


if __name__ == "__main__":
    main()
