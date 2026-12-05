#pragma once

#include <stddef.h>
#include <stdint.h>

namespace xvf3800::udp_v1 {

constexpr uint8_t kVersion = 1;
constexpr size_t kHeaderBytes = 40;
constexpr uint16_t kSampleRateHz = 16000;
constexpr uint16_t kSamplesPerPacket = 320;
constexpr uint16_t kPayloadBytes = 640;
constexpr uint8_t kSampleFormatPCM16LE = 1;
constexpr uint8_t kChannels = 1;
constexpr size_t kPacketBytes = kHeaderBytes + kPayloadBytes;

enum Flags : uint16_t {
  kDiscontinuity = 1u << 0,
  kI2SOverflow = 1u << 1,
  kQueueDrop = 1u << 2,
  kStreamStart = 1u << 3,
  kMuted = 1u << 4,
};

struct HeaderFields {
  uint16_t flags;
  uint64_t deviceId;
  uint32_t bootId;
  uint32_t sequence;
  uint64_t firstSampleIndex;
};

inline void writeBE16(uint8_t *output, uint16_t value) {
  output[0] = static_cast<uint8_t>(value >> 8);
  output[1] = static_cast<uint8_t>(value);
}

inline void writeBE32(uint8_t *output, uint32_t value) {
  output[0] = static_cast<uint8_t>(value >> 24);
  output[1] = static_cast<uint8_t>(value >> 16);
  output[2] = static_cast<uint8_t>(value >> 8);
  output[3] = static_cast<uint8_t>(value);
}

inline void writeBE64(uint8_t *output, uint64_t value) {
  for (size_t index = 0; index < 8; ++index) {
    output[index] =
        static_cast<uint8_t>(value >> static_cast<uint8_t>(56 - index * 8));
  }
}

// Arduino ESP.getEfuseMac() exposes the canonical MAC bytes least-significant
// first when viewed as an integer. Normalize them to the familiar
// 00005e005301 form before writing the 64-bit device_id field.
inline uint64_t canonicalDeviceIdFromEfuseMac(uint64_t rawEfuseMac) {
  uint64_t canonical = 0;
  for (size_t index = 0; index < 6; ++index) {
    canonical =
        (canonical << 8) | ((rawEfuseMac >> (index * 8)) & 0xFFu);
  }
  return canonical;
}

inline void encodeHeader(uint8_t output[kHeaderBytes],
                         const HeaderFields &fields) {
  output[0] = 'X';
  output[1] = 'V';
  output[2] = 'F';
  output[3] = '1';
  output[4] = kVersion;
  output[5] = static_cast<uint8_t>(kHeaderBytes);
  writeBE16(output + 6, fields.flags);
  writeBE64(output + 8, fields.deviceId);
  writeBE32(output + 16, fields.bootId);
  writeBE32(output + 20, fields.sequence);
  writeBE64(output + 24, fields.firstSampleIndex);
  writeBE16(output + 32, kSampleRateHz);
  writeBE16(output + 34, kSamplesPerPacket);
  writeBE16(output + 36, kPayloadBytes);
  output[38] = kSampleFormatPCM16LE;
  output[39] = kChannels;
}

static_assert(kPacketBytes == 680, "UDP v1 packet size changed");

}  // namespace xvf3800::udp_v1
