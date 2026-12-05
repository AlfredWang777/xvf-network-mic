#pragma once

#include <stddef.h>
#include <stdint.h>

namespace xvf3800::metadata_v1 {

constexpr uint8_t kVersion = 1;
constexpr size_t kHeaderBytes = 48;
constexpr size_t kRecordBytes = 128;
constexpr uint16_t kSampleRateHz = 16000;
constexpr uint16_t kNominalPeriodSamples = 1600;
constexpr uint16_t kAudioFrameSamples = 320;
constexpr uint16_t kTargetPort = 12346;

enum Flags : uint32_t {
  kStreamStart = 1u << 0,
  kDiscontinuity = 1u << 1,
  kI2CPartial = 1u << 2,
  kMetadataQueueDrop = 1u << 3,
  kHardwareMuted = 1u << 4,
  kCapabilitiesChanged = 1u << 5,
  kAECReferenceFresh = 1u << 6,
};

enum TelemetryCapabilities : uint32_t {
  kFirmwareVersion = 1u << 0,
  kFourBeamDoA = 1u << 1,
  kFourBeamSpeechEnergy = 1u << 2,
  kDedicatedVADBoolean = 1u << 3,
  kEnergyDerivedVAD = 1u << 4,
  kMuteReadback = 1u << 5,
  kConfiguredFeatureReadback = 1u << 6,
  kXMOSStatusAndI2CCounters = 1u << 7,
  // The official generic command contract describes speech presence through
  // the processed DoA: finite means speech and NaN means no speech. Keep this
  // distinct from both a dedicated VAD Boolean and an uncalibrated
  // Speech-Energy threshold, and do not advertise it until real hardware
  // validates that behavior for the installed firmware.
  kProcessedDoAPresence = 1u << 8,
  kAECReferenceInput = 1u << 9,
};

enum ValidFields : uint32_t {
  kFirmwareVersionValid = 1u << 0,
  kFourBeamDoAValid = 1u << 1,
  kFourBeamSpeechEnergyValid = 1u << 2,
  kSpeechStateValid = 1u << 3,
  kVADCountsAndRatioValid = 1u << 4,
  kVADThresholdsValid = 1u << 5,
  kMuteStateValid = 1u << 6,
  kConfiguredFeaturesValid = 1u << 7,
  kXMOSStatusValid = 1u << 8,
  kI2CCountersValid = 1u << 9,
  kAECReferenceStateValid = 1u << 10,
  // Wi-Fi link telemetry (firmware 1.0.5+): the three previously reserved
  // payload bytes carry rssiDbm / channel / sendFailureDelta and must stay
  // zero whenever this bit is unset. Receivers (hub, Mac decoder) accept the
  // bytes only together with this bit.
  kWifiLinkValid = 1u << 11,
};

enum ProductFeatures : uint32_t {
  kAEC = 1u << 0,
  kAGC = 1u << 1,
  kDoA = 1u << 2,
  kBeamforming = 1u << 3,
  kVAD = 1u << 4,
  kNoiseSuppression = 1u << 5,
  kDeReverberation = 1u << 6,
  kCapture360Degrees = 1u << 7,
  kDualUSBAndI2SMode = 1u << 8,
  kFourMicrophoneArray = 1u << 9,
};

enum SpeechState : uint8_t {
  kSpeechUnknown = 0,
  kSpeechInactive = 1,
  kSpeechActive = 2,
};

enum SpeechMethod : uint8_t {
  kSpeechMethodUnknown = 0,
  kDedicatedXVFVAD = 1,
  kAutoBeamSpeechEnergyHysteresis = 2,
  kProcessedDoAPresenceMethod = 3,
};

enum SelectedBeam : uint8_t {
  kFocusedBeam1 = 0,
  kFocusedBeam2 = 1,
  kFreeRunningBeam = 2,
  kAutoSelectedBeam = 3,
  kSelectedBeamUnknown = 255,
};

struct RecordFields {
  uint32_t flags;
  uint32_t metadataSequence;
  uint64_t deviceId;
  uint32_t bootId;
  uint32_t producerUptimeMs;
  uint64_t firstSampleIndexStart;
  uint64_t firstSampleIndexEndExclusive;
  uint32_t telemetryCapabilityBits;
  uint32_t validFields;
  uint32_t advertisedProductFeatureBits;
  uint8_t speechState;
  uint8_t speechMethod;
  uint8_t selectedBeam;
  uint16_t vadActiveRatioQ15;
  uint16_t vadPollCount;
  uint16_t vadActivePollCount;
  uint32_t vadEnterThreshold;
  uint32_t vadExitThreshold;
  uint16_t doaCentidegrees[4];
  uint32_t speechEnergy[4];
  uint8_t firmwareMajor;
  uint8_t firmwareMinor;
  uint8_t firmwarePatch;
  uint8_t lastXMOSStatus;
  uint32_t i2cTransactions;
  uint32_t i2cFailures;
  uint32_t configuredFeatureBits;
  // Wi-Fi link telemetry; only encoded when kWifiLinkValid is set. RSSI uses
  // 0 for "unknown" (it is negative dBm otherwise); channel 0 is unknown too,
  // and the send-failure delta saturates at 255 per metadata period.
  int8_t wifiRssiDbm;
  uint8_t wifiChannel;
  uint8_t wifiSendFailureDelta;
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

inline uint32_t crc32c(const uint8_t *bytes, size_t count) {
  uint32_t crc = 0xFFFFFFFFu;
  for (size_t index = 0; index < count; ++index) {
    crc ^= bytes[index];
    for (uint8_t bit = 0; bit < 8; ++bit) {
      const uint32_t reflectedPolynomial =
          (crc & 1u) != 0 ? 0x82F63B78u : 0u;
      crc = (crc >> 1) ^ reflectedPolynomial;
    }
  }
  return crc ^ 0xFFFFFFFFu;
}

inline void encodeRecord(uint8_t output[kRecordBytes],
                         const RecordFields &fields) {
  output[0] = 'X';
  output[1] = 'V';
  output[2] = 'M';
  output[3] = '1';
  output[4] = kVersion;
  output[5] = static_cast<uint8_t>(kHeaderBytes);
  writeBE16(output + 6, static_cast<uint16_t>(kRecordBytes));
  writeBE32(output + 8, fields.flags);
  writeBE32(output + 12, fields.metadataSequence);
  writeBE64(output + 16, fields.deviceId);
  writeBE32(output + 24, fields.bootId);
  writeBE32(output + 28, fields.producerUptimeMs);
  writeBE64(output + 32, fields.firstSampleIndexStart);
  writeBE64(output + 40, fields.firstSampleIndexEndExclusive);
  writeBE16(output + 48, kSampleRateHz);
  writeBE16(output + 50, kNominalPeriodSamples);
  writeBE32(output + 52, fields.telemetryCapabilityBits);
  writeBE32(output + 56, fields.validFields);
  writeBE32(output + 60, fields.advertisedProductFeatureBits);
  output[64] = fields.speechState;
  output[65] = fields.speechMethod;
  output[66] = fields.selectedBeam;
  output[67] = 0;
  writeBE16(output + 68, fields.vadActiveRatioQ15);
  writeBE16(output + 70, fields.vadPollCount);
  writeBE16(output + 72, fields.vadActivePollCount);
  writeBE16(output + 74, 0);
  writeBE32(output + 76, fields.vadEnterThreshold);
  writeBE32(output + 80, fields.vadExitThreshold);
  for (size_t beam = 0; beam < 4; ++beam) {
    writeBE16(output + 84 + beam * 2, fields.doaCentidegrees[beam]);
    writeBE32(output + 92 + beam * 4, fields.speechEnergy[beam]);
  }
  output[108] = fields.firmwareMajor;
  output[109] = fields.firmwareMinor;
  output[110] = fields.firmwarePatch;
  output[111] = fields.lastXMOSStatus;
  writeBE32(output + 112, fields.i2cTransactions);
  writeBE32(output + 116, fields.i2cFailures);
  writeBE32(output + 120, fields.configuredFeatureBits);
  output[67] = static_cast<uint8_t>(fields.wifiRssiDbm);
  output[74] = fields.wifiChannel;
  output[75] = fields.wifiSendFailureDelta;
  writeBE32(output + 124, crc32c(output, 124));
}

static_assert(kHeaderBytes == 48, "XVM1 header size changed");
static_assert(kRecordBytes == 128, "XVM1 record size changed");
static_assert(kNominalPeriodSamples % kAudioFrameSamples == 0,
              "XVM1 period must align to complete audio frames");

}  // namespace xvf3800::metadata_v1
