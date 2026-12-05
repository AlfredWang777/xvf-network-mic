#pragma once

#include <stddef.h>
#include <stdint.h>

#include "MetadataProtocolV1.h"

namespace xvf3800::aec_reference_v1 {

constexpr uint8_t kVersion = 1;
constexpr size_t kHeaderBytes = 20;
constexpr uint32_t kSampleRateHz = 16000;
constexpr uint16_t kSamplesPerPacket = 160;
constexpr size_t kPayloadBytes = kSamplesPerPacket * sizeof(int16_t);
constexpr size_t kPacketBytes = kHeaderBytes + kPayloadBytes + sizeof(uint32_t);
constexpr uint16_t kPort = 12347;

struct Frame {
  uint32_t sequence;
  int16_t samples[kSamplesPerPacket];
};

inline uint16_t readBE16(const uint8_t *bytes) {
  return static_cast<uint16_t>(static_cast<uint16_t>(bytes[0]) << 8) |
         static_cast<uint16_t>(bytes[1]);
}

inline uint32_t readBE32(const uint8_t *bytes) {
  return (static_cast<uint32_t>(bytes[0]) << 24) |
         (static_cast<uint32_t>(bytes[1]) << 16) |
         (static_cast<uint32_t>(bytes[2]) << 8) |
         static_cast<uint32_t>(bytes[3]);
}

inline bool decode(const uint8_t *bytes, size_t count, Frame &output) {
  if (bytes == nullptr || count != kPacketBytes || bytes[0] != 'A' ||
      bytes[1] != 'E' || bytes[2] != 'R' || bytes[3] != '1' ||
      bytes[4] != kVersion || bytes[5] != kHeaderBytes ||
      readBE16(bytes + 6) != 0 ||
      readBE32(bytes + 12) != kSampleRateHz ||
      readBE16(bytes + 16) != kSamplesPerPacket || bytes[18] != 1 ||
      bytes[19] != 16) {
    return false;
  }
  const uint32_t expected = readBE32(bytes + kPacketBytes - 4);
  if (expected != metadata_v1::crc32c(bytes, kPacketBytes - 4)) {
    return false;
  }
  output.sequence = readBE32(bytes + 8);
  for (size_t index = 0; index < kSamplesPerPacket; ++index) {
    const size_t offset = kHeaderBytes + index * 2;
    const uint16_t raw = static_cast<uint16_t>(bytes[offset]) |
                         static_cast<uint16_t>(bytes[offset + 1] << 8);
    output.samples[index] = static_cast<int16_t>(raw);
  }
  return true;
}

}  // namespace xvf3800::aec_reference_v1
