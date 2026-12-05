// Boundary/format tests for the AER1 AEC reference stream decoder.
//
// aec_reference_v1_test.cpp already covers the happy path plus a couple of
// corruption cases. This file pins the remaining decoder contract of
// xvf3800::aec_reference_v1::decode() without touching the protocol:
//
//   * a nullptr buffer is rejected,
//   * any length other than exactly kPacketBytes is rejected (short and long),
//   * every header field is validated on its own: magic, version, header byte
//     length, the two reserved bytes, sample rate, samples per packet, channel
//     count and bits per sample. Each of those cases is re-sealed with a fresh
//     CRC so the rejection can only come from the field itself,
//   * a stale CRC (field mutated without re-sealing) is rejected too,
//   * payload corruption and CRC-field corruption are rejected,
//   * signed PCM samples and the 32-bit big-endian sequence round-trip,
//     including the int16_t extremes.
//
// The decoder is treated as a black box: only its accept/reject decision and
// the decoded values are asserted.

#include <stdint.h>

#include <array>
#include <iostream>

#include "AECReferenceProtocolV1.h"

namespace {

using xvf3800::aec_reference_v1::Frame;
using xvf3800::aec_reference_v1::kHeaderBytes;
using xvf3800::aec_reference_v1::kPacketBytes;
using xvf3800::aec_reference_v1::kPayloadBytes;
using xvf3800::aec_reference_v1::kSampleRateHz;
using xvf3800::aec_reference_v1::kSamplesPerPacket;
using xvf3800::aec_reference_v1::kVersion;
using xvf3800::metadata_v1::crc32c;
using xvf3800::metadata_v1::writeBE16;
using xvf3800::metadata_v1::writeBE32;

using Packet = std::array<uint8_t, kPacketBytes>;

int g_checks = 0;

void check(bool condition, const char *expression, int line) {
  ++g_checks;
  if (!condition) {
    std::cerr << "FAILED: " << expression << " (line " << line << ")\n";
    std::exit(1);
  }
}

#define CHECK(condition) check((condition), #condition, __LINE__)

// Samples are little-endian on the wire; the header is big-endian.
void writeSampleLE16(uint8_t *output, int16_t value) {
  const uint16_t raw = static_cast<uint16_t>(value);
  output[0] = static_cast<uint8_t>(raw & 0xFFu);
  output[1] = static_cast<uint8_t>((raw >> 8) & 0xFFu);
}

void seal(Packet &packet) {
  writeBE32(packet.data() + kPacketBytes - 4,
            crc32c(packet.data(), kPacketBytes - 4));
}

// Deterministic payload: fixed extremes at interesting indices plus a ramp so
// every byte of the payload takes part in the round trip.
int16_t expectedSample(size_t index) {
  switch (index) {
    case 0:
      return 0;
    case 1:
      return 1;
    case 2:
      return -1;
    case 3:
      return 32767;  // INT16_MAX
    case 4:
      return static_cast<int16_t>(-32768);  // INT16_MIN
    case 5:
      return 12345;
    case 6:
      return -12345;
    case 7:
      return 256;
    case 8:
      return -256;
    case 9:
      return 16384;
    case 10:
      return -16384;
    case kSamplesPerPacket - 1:
      return static_cast<int16_t>(-32768);  // INT16_MIN, last sample
    default:
      break;
  }
  const int32_t ramp = (static_cast<int32_t>(index) * 2971) % 65536 - 32768;
  return static_cast<int16_t>(ramp);
}

Packet makeValidPacket(uint32_t sequence) {
  Packet packet{};
  packet[0] = 'A';
  packet[1] = 'E';
  packet[2] = 'R';
  packet[3] = '1';
  packet[4] = kVersion;
  packet[5] = static_cast<uint8_t>(kHeaderBytes);
  writeBE16(packet.data() + 6, 0);  // reserved
  writeBE32(packet.data() + 8, sequence);
  writeBE32(packet.data() + 12, kSampleRateHz);
  writeBE16(packet.data() + 16, kSamplesPerPacket);
  packet[18] = 1;   // mono
  packet[19] = 16;  // bits per sample
  for (size_t index = 0; index < kSamplesPerPacket; ++index) {
    writeSampleLE16(packet.data() + kHeaderBytes + index * 2,
                    expectedSample(index));
  }
  seal(packet);
  return packet;
}

bool decodes(const Packet &packet, Frame &frame) {
  return xvf3800::aec_reference_v1::decode(packet.data(), packet.size(),
                                           frame);
}

// Keeps the old CRC and asserts the decoder refuses the packet.
void expectRejectedWithStaleCrc(const Packet &packet) {
  Frame frame{};
  CHECK(!decodes(packet, frame));
}

void checkGoldenFormatConstants() {
  CHECK(kHeaderBytes == 20);
  CHECK(kPayloadBytes == 320);
  CHECK(kPacketBytes == 344);
  CHECK(kSamplesPerPacket == 160);
  CHECK(kSampleRateHz == 16000);
  CHECK(kVersion == 1);
}

void checkValidPacketRoundTrip() {
  const Packet packet = makeValidPacket(0x10203040u);
  Frame frame{};
  CHECK(decodes(packet, frame));
  CHECK(frame.sequence == 0x10203040u);
  for (size_t index = 0; index < kSamplesPerPacket; ++index) {
    CHECK(frame.samples[index] == expectedSample(index));
  }
  // Little-endian payload byte order is observable through the decoded value.
  CHECK(packet[kHeaderBytes + 3 * 2] == 0xFF);  // 32767 -> FF 7F
  CHECK(packet[kHeaderBytes + 3 * 2 + 1] == 0x7F);
  CHECK(packet[kHeaderBytes + 4 * 2] == 0x00);  // -32768 -> 00 80
  CHECK(packet[kHeaderBytes + 4 * 2 + 1] == 0x80);
}

void checkSequenceRoundTrip() {
  const uint32_t sequences[] = {0x00000000u, 0x00000001u, 0x80000000u,
                                0xFFFFFFFEu, 0xFFFFFFFFu, 0x10203040u};
  for (uint32_t sequence : sequences) {
    const Packet packet = makeValidPacket(sequence);
    Frame frame{};
    CHECK(decodes(packet, frame));
    CHECK(frame.sequence == sequence);
  }
  // The sequence lives in the header, so the CRC must cover it.
  Packet packet = makeValidPacket(0x01020304u);
  writeBE32(packet.data() + 8, 0x0A0B0C0Du);  // no re-seal
  expectRejectedWithStaleCrc(packet);
}

void checkSignedPcmRoundTrip() {
  Packet packet = makeValidPacket(7u);
  const int16_t signedValues[] = {-32768, -32767, -256, -2, -1,
                                  0,      1,      2,   256, 32766,
                                  32767};
  const size_t valueCount = sizeof(signedValues) / sizeof(signedValues[0]);
  for (size_t slot = 0; slot < valueCount; ++slot) {
    writeSampleLE16(packet.data() + kHeaderBytes + slot * 2,
                    signedValues[slot]);
  }
  seal(packet);
  Frame frame{};
  CHECK(decodes(packet, frame));
  for (size_t slot = 0; slot < valueCount; ++slot) {
    CHECK(frame.samples[slot] == signedValues[slot]);
  }
  // A mixed positive/negative pair in the middle of the payload.
  writeSampleLE16(packet.data() + kHeaderBytes + 40 * 2, -12345);
  writeSampleLE16(packet.data() + kHeaderBytes + 41 * 2, 12345);
  seal(packet);
  Frame mixed{};
  CHECK(decodes(packet, mixed));
  CHECK(mixed.samples[40] == -12345);
  CHECK(mixed.samples[41] == 12345);
}

void checkNullPointer() {
  Frame frame{};
  frame.sequence = 0xDEADBEEFu;
  CHECK(!xvf3800::aec_reference_v1::decode(nullptr, kPacketBytes, frame));
  CHECK(!xvf3800::aec_reference_v1::decode(nullptr, 0, frame));
  CHECK(!xvf3800::aec_reference_v1::decode(nullptr, kPacketBytes - 1, frame));
}

void checkLengthBoundaries() {
  const Packet packet = makeValidPacket(0x01020304u);
  Frame frame{};

  CHECK(decodes(packet, frame));  // exact length is the only accepted one
  CHECK(!xvf3800::aec_reference_v1::decode(packet.data(), 0, frame));
  CHECK(!xvf3800::aec_reference_v1::decode(packet.data(), 1, frame));
  CHECK(!xvf3800::aec_reference_v1::decode(packet.data(), kHeaderBytes,
                                           frame));
  CHECK(!xvf3800::aec_reference_v1::decode(packet.data(), kPacketBytes - 1,
                                           frame));

  // Over-long buffers: the valid packet plus trailing bytes.
  std::array<uint8_t, kPacketBytes + 1> longer{};
  for (size_t index = 0; index < kPacketBytes; ++index) {
    longer[index] = packet[index];
  }
  CHECK(!xvf3800::aec_reference_v1::decode(longer.data(), longer.size(),
                                           frame));
  std::array<uint8_t, kPacketBytes + 64> muchLonger{};
  for (size_t index = 0; index < kPacketBytes; ++index) {
    muchLonger[index] = packet[index];
  }
  muchLonger[kPacketBytes + 63] = 0xFF;
  CHECK(!xvf3800::aec_reference_v1::decode(muchLonger.data(),
                                           muchLonger.size(), frame));
}

void checkMagicRejected() {
  const Packet valid = makeValidPacket(0x11223344u);
  // Exhaustive: every magic byte must equal the original character, otherwise
  // the packet is refused even with a freshly computed CRC.
  for (size_t offset = 0; offset < 4; ++offset) {
    for (uint32_t value = 0; value < 256; ++value) {
      if (static_cast<uint8_t>(value) == valid[offset]) {
        continue;  // no-op mutation, still the valid packet
      }
      Packet packet = valid;
      packet[offset] = static_cast<uint8_t>(value);
      seal(packet);
      Frame frame{};
      CHECK(!decodes(packet, frame));
    }
  }
  // Near-miss magics with a fresh CRC must not pass either.
  const char *const nearMiss[] = {"AER0", "aer1", "AXR1", "AER2", "AER "};
  for (const char *magic : nearMiss) {
    Packet packet = valid;
    for (size_t offset = 0; offset < 4; ++offset) {
      packet[offset] = static_cast<uint8_t>(magic[offset]);
    }
    seal(packet);
    Frame frame{};
    CHECK(!decodes(packet, frame));
  }
  // Mutating the magic without re-sealing is rejected as well.
  Packet stale = valid;
  stale[0] = 'B';
  expectRejectedWithStaleCrc(stale);
}

void checkHeaderFieldRejected() {
  const Packet valid = makeValidPacket(0x55667788u);

  struct FieldCase {
    size_t offset;
    uint8_t value;
    const char *description;
  };
  const FieldCase cases[] = {
      {4, 0, "version 0"},
      {4, 2, "version 2"},
      {4, 0xFF, "version 255"},
      {5, 19, "header bytes 19"},
      {5, 21, "header bytes 21"},
      {5, 0, "header bytes 0"},
      {5, 0xFF, "header bytes 255"},
      {18, 0, "channel count 0"},
      {18, 2, "channel count 2"},
      {18, 0xFF, "channel count 255"},
      {19, 8, "bits per sample 8"},
      {19, 24, "bits per sample 24"},
      {19, 32, "bits per sample 32"},
      {19, 0, "bits per sample 0"},
  };
  for (const FieldCase &fieldCase : cases) {
    Packet packet = valid;
    packet[fieldCase.offset] = fieldCase.value;
    seal(packet);  // CRC is valid: only the field can cause the rejection.
    Frame frame{};
    if (decodes(packet, frame)) {
      std::cerr << "FAILED: header field accepted: " << fieldCase.description
                << "\n";
      std::exit(1);
    }
    ++g_checks;
  }

  // Reserved bytes (big-endian 16 bit at offset 6) must stay zero.
  const uint8_t reservedValues[] = {0x01, 0x02, 0x80, 0xFF};
  for (uint8_t value : reservedValues) {
    for (size_t offset = 6; offset < 8; ++offset) {
      Packet packet = valid;
      packet[offset] = value;
      seal(packet);
      Frame frame{};
      CHECK(!decodes(packet, frame));
    }
  }
  Packet bothReserved = valid;
  bothReserved[6] = 0x12;
  bothReserved[7] = 0x34;
  seal(bothReserved);
  Frame frame{};
  CHECK(!decodes(bothReserved, frame));

  // Stale CRC after a header mutation is rejected as well.
  Packet stale = valid;
  stale[4] = 9;
  expectRejectedWithStaleCrc(stale);
}

void checkSampleRateRejected() {
  const Packet valid = makeValidPacket(0x0BADF00Du);
  const uint32_t rates[] = {0u,       1u,       7999u,    8000u,
                            8001u,    22050u,   44100u,   48000u,
                            0xFFFFFFFFu};
  for (uint32_t rate : rates) {
    Packet packet = valid;
    writeBE32(packet.data() + 12, rate);
    seal(packet);
    Frame frame{};
    CHECK(!decodes(packet, frame));
  }
  // Single-byte corruption inside the rate field, CRC left stale.
  Packet stale = valid;
  stale[14] ^= 0x01;
  expectRejectedWithStaleCrc(stale);
}

void checkSamplesPerPacketRejected() {
  const Packet valid = makeValidPacket(0x0BADF00Du);
  const uint16_t counts[] = {0u, 1u, 159u, 161u, 320u, 0xFFFFu};
  for (uint16_t count : counts) {
    Packet packet = valid;
    writeBE16(packet.data() + 16, count);
    seal(packet);
    Frame frame{};
    CHECK(!decodes(packet, frame));
  }
}

void checkPayloadCorruptionRejected() {
  const Packet valid = makeValidPacket(0xCAFEBABEu);
  const size_t probeOffsets[] = {
      kHeaderBytes,                       // first payload byte
      kHeaderBytes + 1,                   // low byte of sample 0
      kHeaderBytes + 2,                   // high byte of sample 0
      kHeaderBytes + 2 * 159,             // low byte of the last sample
      kHeaderBytes + 2 * 159 + 1,         // high byte of the last sample
      kHeaderBytes + kPayloadBytes / 2,   // middle of the payload
      kHeaderBytes + kPayloadBytes - 1,   // last payload byte
  };
  for (size_t offset : probeOffsets) {
    const uint8_t masks[] = {0x01, 0x80, 0xFF};
    for (uint8_t mask : masks) {
      Packet packet = valid;
      packet[offset] ^= mask;
      Frame frame{};
      CHECK(!decodes(packet, frame));
    }
  }
  // A wiped payload with a recomputed CRC still decodes: the decoder does not
  // constrain payload content beyond the CRC.
  Packet zeroed = valid;
  for (size_t index = 0; index < kPayloadBytes; ++index) {
    zeroed[kHeaderBytes + index] = 0;
  }
  seal(zeroed);
  Frame frame{};
  CHECK(decodes(zeroed, frame));
  CHECK(frame.sequence == 0xCAFEBABEu);
  for (size_t index = 0; index < kSamplesPerPacket; ++index) {
    CHECK(frame.samples[index] == 0);
  }
}

void checkCrcFieldCorruptionRejected() {
  const Packet valid = makeValidPacket(0xFEEDFACEu);
  for (size_t offset = kPacketBytes - 4; offset < kPacketBytes; ++offset) {
    const uint8_t masks[] = {0x01, 0x80, 0xFF};
    for (uint8_t mask : masks) {
      Packet packet = valid;
      packet[offset] ^= mask;
      Frame frame{};
      CHECK(!decodes(packet, frame));
    }
  }

  Packet wrongCrc = valid;
  Frame frame{};
  writeBE32(wrongCrc.data() + kPacketBytes - 4, 0);
  CHECK(!decodes(wrongCrc, frame));

  writeBE32(wrongCrc.data() + kPacketBytes - 4, 0xFFFFFFFFu);
  CHECK(!decodes(wrongCrc, frame));

  // CRC computed over the wrong span (whole packet, header only, payload only).
  writeBE32(wrongCrc.data() + kPacketBytes - 4,
            crc32c(wrongCrc.data(), kPacketBytes));
  CHECK(!decodes(wrongCrc, frame));
  writeBE32(wrongCrc.data() + kPacketBytes - 4,
            crc32c(wrongCrc.data(), kHeaderBytes));
  CHECK(!decodes(wrongCrc, frame));
  writeBE32(wrongCrc.data() + kPacketBytes - 4,
            crc32c(wrongCrc.data() + kHeaderBytes, kPayloadBytes));
  CHECK(!decodes(wrongCrc, frame));

  // Byte-swapped CRC of the correct span.
  const uint32_t crc = crc32c(valid.data(), kPacketBytes - 4);
  writeBE32(wrongCrc.data() + kPacketBytes - 4,
            ((crc & 0x000000FFu) << 24) | ((crc & 0x0000FF00u) << 8) |
                ((crc & 0x00FF0000u) >> 8) | ((crc & 0xFF000000u) >> 24));
  CHECK(!decodes(wrongCrc, frame));
}

}  // namespace

int main() {
  checkGoldenFormatConstants();
  checkValidPacketRoundTrip();
  checkSequenceRoundTrip();
  checkSignedPcmRoundTrip();
  checkNullPointer();
  checkLengthBoundaries();
  checkMagicRejected();
  checkHeaderFieldRejected();
  checkSampleRateRejected();
  checkSamplesPerPacketRejected();
  checkPayloadCorruptionRejected();
  checkCrcFieldCorruptionRejected();
  std::cout << "AEC reference v1 boundary checks passed (" << g_checks
            << " assertions).\n";
  return 0;
}
