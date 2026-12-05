#include <assert.h>
#include <stdint.h>

#include <array>
#include <iostream>

#include "AudioFrameConversion.h"
#include "MetadataProtocolV1.h"
#include "UdpProtocolV1.h"

int main() {
  std::array<uint8_t, xvf3800::udp_v1::kHeaderBytes> header{};
  xvf3800::udp_v1::HeaderFields fields{
      static_cast<uint16_t>(xvf3800::udp_v1::kDiscontinuity |
                            xvf3800::udp_v1::kQueueDrop),
      0x001122334455ULL,
      0x89ABCDEF,
      0x10203040,
      0x0102030405060680ULL,
  };
  xvf3800::udp_v1::encodeHeader(header.data(), fields);

  const std::array<uint8_t, 40> expected{
      'X',  'V',  'F',  '1',  0x01, 0x28, 0x00, 0x05, 0x00, 0x00,
      0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x89, 0xAB, 0xCD, 0xEF,
      0x10, 0x20, 0x30, 0x40, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06,
      0x06, 0x80, 0x3E, 0x80, 0x01, 0x40, 0x02, 0x80, 0x01, 0x01,
  };
  assert(header == expected);
  assert(xvf3800::udp_v1::canonicalDeviceIdFromEfuseMac(
             0x0153005e0000ULL) == 0x00005e005301ULL);

  assert(xvf3800::kSelectedBufferIndex == XVF_SELECTED_I2S_CHANNEL);
  assert(xvf3800::kPCM32ToS16Shift == 17);
  assert(xvf3800::pcm32ToS16(0, 17) == 0);
  assert(xvf3800::pcm32ToS16(65536, 17) == 1);
  assert(xvf3800::pcm32ToS16(-65536, 17) == -1);
  assert(xvf3800::pcm32ToS16(INT32_MAX, 17) == 16384);
  assert(xvf3800::pcm32ToS16(INT32_MIN, 17) == -16384);
  assert(xvf3800::pcm32ToS16(INT32_MAX, 0) == INT16_MAX);
  assert(xvf3800::pcm32ToS16(INT32_MIN, 0) == INT16_MIN);

  const int32_t interleaved[] = {
      65536,  0x12345678,
      -65536, 0x23456789,
      196608, 0x3456789A,
  };
  std::array<uint8_t, 6> payload{};
  xvf3800::convertSelectedChannel(interleaved, 3, payload.data());
  const std::array<uint8_t, 6> expectedPayload{
#if XVF_SELECTED_I2S_CHANNEL == 0
      0x01, 0x00, 0xFF, 0xFF, 0x02, 0x00,
#else
      0x1A, 0x09, 0xA3, 0x11, 0x2B, 0x1A,
#endif
  };
  assert(payload == expectedPayload);

  const uint8_t crcVector[] = {'1', '2', '3', '4', '5',
                               '6', '7', '8', '9'};
  assert(xvf3800::metadata_v1::crc32c(crcVector, sizeof(crcVector)) ==
         0xE3069283u);

  xvf3800::metadata_v1::RecordFields metadataFields{};
  metadataFields.flags = xvf3800::metadata_v1::kStreamStart |
                         xvf3800::metadata_v1::kI2CPartial;
  metadataFields.metadataSequence = 0x10203040;
  metadataFields.deviceId = 0x001122334455ULL;
  metadataFields.bootId = 0x89ABCDEF;
  metadataFields.producerUptimeMs = 0x01020304;
  metadataFields.firstSampleIndexStart = 0x0000000100000640ULL;
  metadataFields.firstSampleIndexEndExclusive =
      0x0000000100000C80ULL;
  metadataFields.telemetryCapabilityBits =
      xvf3800::metadata_v1::kFirmwareVersion |
      xvf3800::metadata_v1::kFourBeamDoA |
      xvf3800::metadata_v1::kFourBeamSpeechEnergy |
      xvf3800::metadata_v1::kXMOSStatusAndI2CCounters |
      xvf3800::metadata_v1::kProcessedDoAPresence;
  metadataFields.validFields =
      xvf3800::metadata_v1::kFirmwareVersionValid |
      xvf3800::metadata_v1::kFourBeamDoAValid |
      xvf3800::metadata_v1::kFourBeamSpeechEnergyValid |
      xvf3800::metadata_v1::kSpeechStateValid |
      xvf3800::metadata_v1::kVADCountsAndRatioValid |
      xvf3800::metadata_v1::kXMOSStatusValid |
      xvf3800::metadata_v1::kI2CCountersValid;
  metadataFields.advertisedProductFeatureBits = 0x000003FF;
  metadataFields.speechState = xvf3800::metadata_v1::kSpeechActive;
  metadataFields.speechMethod =
      xvf3800::metadata_v1::kProcessedDoAPresenceMethod;
  metadataFields.selectedBeam =
      xvf3800::metadata_v1::kSelectedBeamUnknown;
  metadataFields.vadActiveRatioQ15 = 32768;
  metadataFields.vadPollCount = 1;
  metadataFields.vadActivePollCount = 1;
  metadataFields.doaCentidegrees[0] = 1234;
  metadataFields.doaCentidegrees[1] = 9000;
  metadataFields.doaCentidegrees[2] = 18000;
  metadataFields.doaCentidegrees[3] = 35999;
  metadataFields.speechEnergy[0] = 1;
  metadataFields.speechEnergy[1] = 0x01020304;
  metadataFields.speechEnergy[2] = 2080656;
  metadataFields.speechEnergy[3] = UINT32_MAX;
  metadataFields.firmwareMajor = 1;
  metadataFields.firmwareMinor = 0;
  metadataFields.firmwarePatch = 4;
  metadataFields.lastXMOSStatus = 0;
  metadataFields.i2cTransactions = 16;
  metadataFields.i2cFailures = 2;

  std::array<uint8_t, xvf3800::metadata_v1::kRecordBytes> metadata{};
  xvf3800::metadata_v1::encodeRecord(metadata.data(), metadataFields);
  const std::array<uint8_t, 128> expectedMetadata{
      0x58, 0x56, 0x4D, 0x31, 0x01, 0x30, 0x00, 0x80, 0x00, 0x00, 0x00,
      0x05, 0x10, 0x20, 0x30, 0x40, 0x00, 0x00, 0x00, 0x11, 0x22, 0x33,
      0x44, 0x55, 0x89, 0xAB, 0xCD, 0xEF, 0x01, 0x02, 0x03, 0x04, 0x00,
      0x00, 0x00, 0x01, 0x00, 0x00, 0x06, 0x40, 0x00, 0x00, 0x00, 0x01,
      0x00, 0x00, 0x0C, 0x80, 0x3E, 0x80, 0x06, 0x40, 0x00, 0x00, 0x01,
      0x87, 0x00, 0x00, 0x03, 0x1F, 0x00, 0x00, 0x03, 0xFF, 0x02, 0x03,
      0xFF, 0x00, 0x80, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00,
      0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0xD2, 0x23, 0x28,
      0x46, 0x50, 0x8C, 0x9F, 0x00, 0x00, 0x00, 0x01, 0x01, 0x02, 0x03,
      0x04, 0x00, 0x1F, 0xBF, 0x90, 0xFF, 0xFF, 0xFF, 0xFF, 0x01, 0x00,
      0x04, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x02, 0x00,
      0x00, 0x00, 0x00, 0x41, 0xFD, 0xAD, 0xB5,
  };
  assert(metadata == expectedMetadata);
  assert(xvf3800::metadata_v1::crc32c(metadata.data(), 124) ==
         0x41FDADB5u);

  auto corruptedMetadata = metadata;
  corruptedMetadata[84] ^= 0x01;
  assert(xvf3800::metadata_v1::crc32c(corruptedMetadata.data(), 124) !=
         0x41FDADB5u);

  std::cout << "XVF1 audio protocol/conversion and XVM1 CRC/golden encoding "
               "checks passed.\n";
  return 0;
}
