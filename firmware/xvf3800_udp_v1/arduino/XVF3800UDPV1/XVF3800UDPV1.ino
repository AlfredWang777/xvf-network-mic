#include <AudioTools.h>
#include <WiFi.h>
#include <WiFiUdp.h>
#include <Wire.h>
#include <esp_system.h>
#include <freertos/FreeRTOS.h>
#include <freertos/queue.h>
#include <inttypes.h>
#include <math.h>
#include <string.h>

#include "AECReferenceProtocolV1.h"
#include "AECReferenceFreshness.h"
#include "AudioFrameConversion.h"
#include "MetadataProtocolV1.h"
#include "SpeechPresence.h"
#include "UdpProtocolV1.h"
#include "XVFCommandRetryPolicy.h"

#if __has_include("secrets.h")
#include "secrets.h"
#else
#include "secrets.example.h"
#endif

#ifndef XVF_UDP_PC_IP
#define XVF_UDP_PC_IP ""
#endif

namespace {

constexpr uint32_t kSampleRate = 16000;
constexpr uint8_t kBitsPerSample = 32;
constexpr size_t kBytesPerStereoFrame = 8;
constexpr size_t kStereoBytesPerPacket =
    xvf3800::udp_v1::kSamplesPerPacket * kBytesPerStereoFrame;
constexpr size_t kQueueFrames = 25;
constexpr size_t kAECReferenceQueueFrames = 8;
constexpr size_t kAECReferencePrebufferFrames = 2;
constexpr size_t kI2SFramesPerReference =
    xvf3800::aec_reference_v1::kSamplesPerPacket;
constexpr size_t kI2SBytesPerReference =
    kI2SFramesPerReference * kBytesPerStereoFrame;
constexpr uint32_t kSerialWaitMs = 3000;
constexpr uint32_t kInitialWiFiWaitMs = 15000;
constexpr uint32_t kReconnectIntervalMs = 2000;
constexpr uint32_t kMetricsIntervalMs = 5000;
constexpr uint8_t kXVFI2CAddress = 0x2C;
constexpr uint8_t kVersionResourceID = 48;
constexpr uint8_t kVersionCommandID = 0;
constexpr uint8_t kVersionBytes = 3;
constexpr uint8_t kAECResourceID = 33;
constexpr uint8_t kAECAzimuthValuesCommandID = 75;
constexpr uint8_t kAECSpeechEnergyValuesCommandID = 80;
constexpr uint8_t kAudioManagerResourceID = 35;
constexpr uint8_t kSelectedAzimuthsCommandID = 11;
constexpr uint8_t kFourFloatBytes = 16;
constexpr uint32_t kMetadataIntervalMs = 100;
constexpr float kRadiansToDegrees = 57.295779513082320876f;
// The probe is a serial-only diagnostic used to validate the ordinary I2S
// 1.0.4 firmware. It must never make unvalidated speech state visible in XVM1.
#ifndef XVF_PROCESSED_DOA_PRESENCE_PROBE
#define XVF_PROCESSED_DOA_PRESENCE_PROBE 0
#endif
#ifndef XVF_PROCESSED_DOA_PRESENCE_VALIDATED
#define XVF_PROCESSED_DOA_PRESENCE_VALIDATED 0
#endif
static_assert(XVF_PROCESSED_DOA_PRESENCE_PROBE == 0 ||
                  XVF_PROCESSED_DOA_PRESENCE_PROBE == 1,
              "XVF_PROCESSED_DOA_PRESENCE_PROBE must be 0 or 1");
static_assert(XVF_PROCESSED_DOA_PRESENCE_VALIDATED == 0 ||
                  XVF_PROCESSED_DOA_PRESENCE_VALIDATED == 1,
              "XVF_PROCESSED_DOA_PRESENCE_VALIDATED must be 0 or 1");
static_assert(!(XVF_PROCESSED_DOA_PRESENCE_PROBE &&
                XVF_PROCESSED_DOA_PRESENCE_VALIDATED),
              "Probe and validated processed-DoA modes are mutually exclusive");
constexpr bool kProcessedDoAPresenceValidated =
    XVF_PROCESSED_DOA_PRESENCE_VALIDATED == 1;
#if XVF_PROCESSED_DOA_PRESENCE_PROBE
constexpr uint32_t kProcessedDoAProbeLogIntervalMs = 5000;
#endif
constexpr uint32_t kTelemetryCapabilities =
    xvf3800::metadata_v1::kFirmwareVersion |
    xvf3800::metadata_v1::kFourBeamDoA |
    xvf3800::metadata_v1::kFourBeamSpeechEnergy |
    xvf3800::metadata_v1::kXMOSStatusAndI2CCounters |
    xvf3800::metadata_v1::kAECReferenceInput |
    (kProcessedDoAPresenceValidated
         ? xvf3800::metadata_v1::kProcessedDoAPresence
         : 0u);
constexpr uint32_t kAdvertisedProductFeatures =
    xvf3800::metadata_v1::kAEC | xvf3800::metadata_v1::kAGC |
    xvf3800::metadata_v1::kDoA | xvf3800::metadata_v1::kBeamforming |
    xvf3800::metadata_v1::kVAD |
    xvf3800::metadata_v1::kNoiseSuppression |
    xvf3800::metadata_v1::kDeReverberation |
    xvf3800::metadata_v1::kCapture360Degrees |
    xvf3800::metadata_v1::kDualUSBAndI2SMode |
    xvf3800::metadata_v1::kFourMicrophoneArray;

static_assert(xvf3800::kSelectedBufferIndex < xvf3800::kInputChannels,
              "Selected I2S buffer index is invalid");
static_assert(kStereoBytesPerPacket == 2560,
              "20 ms I2S input size changed");
static_assert(kI2SBytesPerReference > 0 &&
                  kStereoBytesPerPacket % kI2SBytesPerReference == 0,
              "AEC reference frame must divide the capture buffer");

struct AudioFrame {
  uint64_t firstSampleIndex;
  uint16_t flags;
  uint8_t payload[xvf3800::udp_v1::kPayloadBytes];
};

struct Metrics {
  uint64_t i2sReadCalls = 0;
  uint64_t i2sReadFailures = 0;
  uint64_t rawSamples = 0;
  uint64_t queueDrops = 0;
  uint64_t networkDiscardedFrames = 0;
  uint64_t udpPacketsSent = 0;
  uint64_t udpSendFailures = 0;
  uint32_t audioRejected[3] = {};  // first local send failure, Mac / hub / PC
  uint32_t audioRecovered[3] = {};  // accepted locally on the idle opportunity
  uint64_t metadataPacketsSent = 0;
  uint64_t metadataSendFailures = 0;
  uint64_t aecReferencePacketsReceived = 0;
  uint64_t aecReferenceInvalidPackets = 0;
  uint64_t aecReferenceUnexpectedSenders = 0;
  uint64_t aecReferenceQueueDrops = 0;
  uint64_t aecReferenceSequenceGaps = 0;
  uint64_t aecReferenceI2SWrites = 0;
  uint64_t aecReferenceI2SWriteFailures = 0;
  uint32_t lastAECReferencePacketMs = 0;
  xvf3800::AECReferenceWriteState aecReferenceWriteState;
  uint64_t i2cTransactions = 0;
  uint64_t i2cFailures = 0;
  uint64_t i2cRetry64Responses = 0;
  uint64_t i2cRetryExhausted = 0;
  uint64_t i2cTransportFailures = 0;
  uint64_t i2cShortReads = 0;
  uint64_t i2cTerminalStatusFailures = 0;
  uint64_t wifiReconnects = 0;
  uint32_t queuePeak = 0;
  uint32_t lastSequence = 0;
  uint64_t lastSampleIndex = 0;
};

audio_tools::AudioInfo audioInfo(kSampleRate, xvf3800::kInputChannels,
                                 kBitsPerSample);
audio_tools::I2SStream i2sInput;
audio_tools::I2SConfig i2sConfig;
WiFiUDP udp;
WiFiUDP metadataUdp;
WiFiUDP aecReferenceUdp;
IPAddress targetAddress;
IPAddress hubAddress;  // 第二路目的地（homelab hub），仅复制发送
IPAddress pcAddress;
bool pcEnabled = false;
QueueHandle_t audioQueue = nullptr;
QueueHandle_t aecReferenceQueue = nullptr;
TaskHandle_t i2sTaskHandle = nullptr;
TaskHandle_t udpTaskHandle = nullptr;
TaskHandle_t metadataTaskHandle = nullptr;
TaskHandle_t aecReferenceReceiverTaskHandle = nullptr;
uint64_t deviceId = 0;
uint32_t bootId = 0;
Metrics metrics;
portMUX_TYPE metricsMux = portMUX_INITIALIZER_UNLOCKED;

void haltWithMessage(const char *message) {
  Serial.println(message);
  Serial.println("UDP v1 stopped safely; reset after correcting the problem.");
  while (true) {
    delay(1000);
  }
}

bool configurationIsValid() {
  if (strlen(XVF_WIFI_SSID) == 0 || strlen(XVF_UDP_TARGET_IP) == 0) {
    return false;
  }
  if (!targetAddress.fromString(XVF_UDP_TARGET_IP)) {
    return false;
  }
  if (!hubAddress.fromString(XVF_UDP_HUB_IP)) {
    return false;
  }
  if (XVF_UDP_PC_IP[0] != '\0') {
    pcEnabled = pcAddress.fromString(XVF_UDP_PC_IP) && pcAddress.type() == IPv4;
    if (!pcEnabled) {
      Serial.println("Invalid PC IPv4 address; continuing with Mac and hub.");
    }
  }
  return true;
}

bool startI2S() {
  i2sConfig = i2sInput.defaultConfig(RXTX_MODE);
  i2sConfig.copyFrom(audioInfo);
  i2sConfig.pin_bck = 8;
  i2sConfig.pin_ws = 7;
  i2sConfig.pin_data = 44;
  i2sConfig.pin_data_rx = 43;
  i2sConfig.is_master = true;
  return i2sInput.begin(i2sConfig);
}

void beginWiFi() {
  WiFi.mode(WIFI_STA);
  WiFi.setSleep(false);
  WiFi.begin(XVF_WIFI_SSID, XVF_WIFI_PASSWORD);
  const uint32_t startedAt = millis();
  while (WiFi.status() != WL_CONNECTED &&
         millis() - startedAt < kInitialWiFiWaitMs) {
    delay(250);
  }
}

void incrementMetric(uint64_t Metrics::*field, uint64_t amount = 1) {
  portENTER_CRITICAL(&metricsMux);
  metrics.*field += amount;
  portEXIT_CRITICAL(&metricsMux);
}

void updateQueuePeak(uint32_t depth) {
  portENTER_CRITICAL(&metricsMux);
  if (depth > metrics.queuePeak) {
    metrics.queuePeak = depth;
  }
  portEXIT_CRITICAL(&metricsMux);
}

void updateLastSent(uint32_t sequence, uint64_t firstSampleIndex) {
  portENTER_CRITICAL(&metricsMux);
  metrics.lastSequence = sequence;
  metrics.lastSampleIndex = firstSampleIndex;
  portEXIT_CRITICAL(&metricsMux);
}

void updateLastAECReferencePacket(uint32_t receivedAtMs) {
  portENTER_CRITICAL(&metricsMux);
  metrics.lastAECReferencePacketMs = receivedAtMs;
  portEXIT_CRITICAL(&metricsMux);
}

void recordAECReferenceWrite(bool haveReference, bool writeSucceeded,
                             uint32_t nowMs) {
  portENTER_CRITICAL(&metricsMux);
  xvf3800::recordAECReferenceWrite(metrics.aecReferenceWriteState,
                                  haveReference, writeSucceeded, nowMs);
  portEXIT_CRITICAL(&metricsMux);
}

Metrics snapshotMetrics() {
  portENTER_CRITICAL(&metricsMux);
  const Metrics snapshot = metrics;
  portEXIT_CRITICAL(&metricsMux);
  return snapshot;
}

bool readXVFCommand(uint8_t resourceId, uint8_t commandId, uint8_t *payload,
                    uint8_t payloadBytes, uint8_t &lastStatus,
                    bool &hasStatus, bool accountInTelemetry = true) {
  hasStatus = false;
  lastStatus = 0;

  const xvf3800::command_retry::Result result =
      xvf3800::command_retry::runFullGetWithRetry(
          [&]() -> xvf3800::command_retry::AttemptResponse {
            if (accountInTelemetry) {
              incrementMetric(&Metrics::i2cTransactions);
            }

            // Each callback invocation resends the complete GET request.
            Wire.beginTransmission(kXVFI2CAddress);
            Wire.write(resourceId);
            Wire.write(commandId | 0x80);
            Wire.write(payloadBytes + 1);
            if (Wire.endTransmission() != 0) {
              return {
                  xvf3800::command_retry::TransportResult::kWriteFailure, 0};
            }

            const uint8_t wanted = payloadBytes + 1;
            const uint8_t received =
                Wire.requestFrom(kXVFI2CAddress, wanted);
            if (received < wanted || Wire.available() < wanted) {
              while (Wire.available() > 0) {
                Wire.read();
              }
              return {xvf3800::command_retry::TransportResult::kShortRead,
                      0};
            }

            lastStatus = Wire.read();
            hasStatus = true;
            for (uint8_t index = 0; index < payloadBytes; ++index) {
              payload[index] = Wire.read();
            }
            return {xvf3800::command_retry::TransportResult::kComplete,
                    lastStatus};
          },
          [](uint32_t delayMs) {
            vTaskDelay(pdMS_TO_TICKS(delayMs));
          });

  if (result.retry64Responses > 0) {
    incrementMetric(&Metrics::i2cRetry64Responses,
                    result.retry64Responses);
  }
  switch (result.outcome) {
    case xvf3800::command_retry::Outcome::kSuccess:
      break;
    case xvf3800::command_retry::Outcome::kRetryExhausted:
      incrementMetric(&Metrics::i2cRetryExhausted);
      break;
    case xvf3800::command_retry::Outcome::kTransportFailure:
      incrementMetric(&Metrics::i2cTransportFailures);
      if (result.terminalTransport ==
          xvf3800::command_retry::TransportResult::kShortRead) {
        incrementMetric(&Metrics::i2cShortReads);
      }
      break;
    case xvf3800::command_retry::Outcome::kTerminalStatus:
      incrementMetric(&Metrics::i2cTerminalStatusFailures);
      break;
  }

  if (!result.succeeded() && accountInTelemetry) {
    incrementMetric(&Metrics::i2cFailures);
  }
  return result.succeeded();
}

float decodeFloatLE(const uint8_t bytes[4]) {
  uint32_t bits = static_cast<uint32_t>(bytes[0]) |
                  (static_cast<uint32_t>(bytes[1]) << 8) |
                  (static_cast<uint32_t>(bytes[2]) << 16) |
                  (static_cast<uint32_t>(bytes[3]) << 24);
  float value = 0.0f;
  memcpy(&value, &bits, sizeof(value));
  return value;
}

bool readXVFFloats(uint8_t resourceId, uint8_t commandId, float *values,
                   uint8_t valueCount, uint8_t &lastStatus, bool &hasStatus,
                   bool accountInTelemetry = true) {
  const uint8_t payloadBytes = valueCount * sizeof(float);
  uint8_t payload[kFourFloatBytes] = {};
  if (payloadBytes > sizeof(payload) ||
      !readXVFCommand(resourceId, commandId, payload, payloadBytes, lastStatus,
                      hasStatus, accountInTelemetry)) {
    return false;
  }
  for (uint8_t index = 0; index < valueCount; ++index) {
    values[index] = decodeFloatLE(payload + index * sizeof(float));
  }
  return true;
}

bool radiansToCentidegrees(float radians, uint16_t &centidegrees) {
  if (!isfinite(radians)) {
    return false;
  }
  float degrees = fmodf(radians * kRadiansToDegrees, 360.0f);
  if (degrees < 0.0f) {
    degrees += 360.0f;
  }
  uint32_t rounded = static_cast<uint32_t>(degrees * 100.0f + 0.5f);
  if (rounded >= 36000) {
    rounded = 0;
  }
  centidegrees = static_cast<uint16_t>(rounded);
  return true;
}

bool speechEnergyToUInt32(float energy, uint32_t &converted) {
  if (!isfinite(energy) || energy < 0.0f) {
    return false;
  }
  const double widened = static_cast<double>(energy);
  if (widened >= static_cast<double>(UINT32_MAX)) {
    converted = UINT32_MAX;
  } else {
    converted = static_cast<uint32_t>(widened + 0.5);
  }
  return true;
}

void updateLastXMOSStatus(uint8_t status, bool hasStatus,
                          uint8_t &lastXMOSStatus, bool &sawXMOSStatus) {
  if (hasStatus) {
    lastXMOSStatus = status;
    sawXMOSStatus = true;
  }
}

bool readExactI2S(uint8_t *output, size_t wanted, uint16_t &pendingFlags) {
  size_t totalRead = 0;
  while (totalRead < wanted) {
    const size_t bytesRead = i2sInput.readBytes(output + totalRead,
                                                wanted - totalRead);
    incrementMetric(&Metrics::i2sReadCalls);
    if (bytesRead == 0) {
      incrementMetric(&Metrics::i2sReadFailures);
      pendingFlags |= xvf3800::udp_v1::kDiscontinuity |
                      xvf3800::udp_v1::kI2SOverflow;
      taskYIELD();
      continue;
    }
    totalRead += bytesRead;
  }
  return totalRead == wanted;
}

bool writeExactI2S(const uint8_t *bytes, size_t wanted) {
  size_t totalWritten = 0;
  while (totalWritten < wanted) {
    const size_t written =
        i2sInput.write(bytes + totalWritten, wanted - totalWritten);
    if (written == 0) {
      incrementMetric(&Metrics::aecReferenceI2SWriteFailures);
      taskYIELD();
      return false;
    }
    totalWritten += written;
  }
  incrementMetric(&Metrics::aecReferenceI2SWrites);
  return true;
}

void aecReferenceReceiverTask(void *) {
  uint8_t datagram[xvf3800::aec_reference_v1::kPacketBytes];
  bool bound = false;

  while (true) {
    const bool connected = WiFi.status() == WL_CONNECTED;
    if (connected && !bound) {
      bound = aecReferenceUdp.begin(xvf3800::aec_reference_v1::kPort) == 1;
    } else if (!connected && bound) {
      aecReferenceUdp.stop();
      bound = false;
    }
    if (!bound) {
      vTaskDelay(pdMS_TO_TICKS(20));
      continue;
    }

    const int packetBytes = aecReferenceUdp.parsePacket();
    if (packetBytes <= 0) {
      vTaskDelay(pdMS_TO_TICKS(1));
      continue;
    }
    if (aecReferenceUdp.remoteIP() != targetAddress) {
      aecReferenceUdp.flush();
      incrementMetric(&Metrics::aecReferenceUnexpectedSenders);
      continue;
    }
    if (packetBytes != static_cast<int>(sizeof(datagram)) ||
        aecReferenceUdp.read(datagram, sizeof(datagram)) !=
            static_cast<int>(sizeof(datagram))) {
      aecReferenceUdp.flush();
      incrementMetric(&Metrics::aecReferenceInvalidPackets);
      continue;
    }

    xvf3800::aec_reference_v1::Frame frame{};
    if (!xvf3800::aec_reference_v1::decode(datagram, sizeof(datagram),
                                           frame)) {
      incrementMetric(&Metrics::aecReferenceInvalidPackets);
      continue;
    }
    incrementMetric(&Metrics::aecReferencePacketsReceived);
    updateLastAECReferencePacket(millis());
    if (xQueueSend(aecReferenceQueue, &frame, 0) != pdTRUE) {
      xvf3800::aec_reference_v1::Frame discarded{};
      if (xQueueReceive(aecReferenceQueue, &discarded, 0) == pdTRUE) {
        incrementMetric(&Metrics::aecReferenceQueueDrops);
      }
      if (xQueueSend(aecReferenceQueue, &frame, 0) != pdTRUE) {
        incrementMetric(&Metrics::aecReferenceQueueDrops);
      }
    }
  }
}

void i2sDuplexTask(void *) {
  alignas(4) uint8_t stereoBytes[kStereoBytesPerPacket];
  int32_t referenceStereo[kI2SFramesPerReference * 2] = {};
  uint64_t nextSampleIndex = 0;
  uint16_t pendingFlags = 0;
  size_t captureOffset = 0;
  bool referenceStreaming = false;
  bool haveReferenceSequence = false;
  uint32_t previousReferenceSequence = 0;
  AudioFrame frame{};

  while (true) {
    if (!referenceStreaming &&
        uxQueueMessagesWaiting(aecReferenceQueue) >=
            kAECReferencePrebufferFrames) {
      referenceStreaming = true;
    }
    xvf3800::aec_reference_v1::Frame reference{};
    const bool haveReference =
        referenceStreaming &&
        xQueueReceive(aecReferenceQueue, &reference, 0) == pdTRUE;
    if (!haveReference) {
      referenceStreaming = false;
      memset(referenceStereo, 0, sizeof(referenceStereo));
    } else {
      if (haveReferenceSequence &&
          reference.sequence != previousReferenceSequence + 1) {
        incrementMetric(&Metrics::aecReferenceSequenceGaps);
      }
      previousReferenceSequence = reference.sequence;
      haveReferenceSequence = true;
      for (size_t index = 0; index < kI2SFramesPerReference; ++index) {
        const int32_t sample =
            static_cast<int32_t>(reference.samples[index]) * 65536;
        referenceStereo[index * 2] = sample;
        referenceStereo[index * 2 + 1] = sample;
      }
    }
    const bool referenceWriteSucceeded = writeExactI2S(
        reinterpret_cast<const uint8_t *>(referenceStereo),
        sizeof(referenceStereo));
    recordAECReferenceWrite(haveReference, referenceWriteSucceeded, millis());

    if (captureOffset == 0) {
      frame = {};
      frame.firstSampleIndex = nextSampleIndex;
    }
    if (!readExactI2S(stereoBytes + captureOffset,
                      kI2SBytesPerReference, pendingFlags)) {
      continue;
    }
    const int32_t *captured = reinterpret_cast<const int32_t *>(
        stereoBytes + captureOffset);
    const size_t payloadOffset =
        captureOffset / kBytesPerStereoFrame * sizeof(int16_t);
    xvf3800::convertSelectedChannel(
        captured, kI2SFramesPerReference, frame.payload + payloadOffset);
    captureOffset += kI2SBytesPerReference;
    if (captureOffset < sizeof(stereoBytes)) {
      continue;
    }

    captureOffset = 0;
    frame.flags = pendingFlags;
    pendingFlags = 0;
    nextSampleIndex += xvf3800::udp_v1::kSamplesPerPacket;
    incrementMetric(&Metrics::rawSamples,
                    xvf3800::udp_v1::kSamplesPerPacket);
    if (xQueueSend(audioQueue, &frame, 0) != pdTRUE) {
      AudioFrame discarded{};
      if (xQueueReceive(audioQueue, &discarded, 0) == pdTRUE) {
        incrementMetric(&Metrics::queueDrops);
      }
      if (xQueueSend(audioQueue, &frame, 0) != pdTRUE) {
        incrementMetric(&Metrics::queueDrops);
      }
    }
    updateQueuePeak(uxQueueMessagesWaiting(audioQueue));
  }
}

bool sendDatagram(WiFiUDP &socket, const IPAddress &address, uint16_t port,
                  const uint8_t *packet, size_t size) {
  if (!socket.beginPacket(address, port) || socket.write(packet, size) != size) {
    return false;
  }
  return socket.endPacket() == 1;
}

bool sendToTargets(WiFiUDP &socket, uint16_t macPort, uint16_t hubPort,
                   const uint8_t *packet, size_t size) {
  const bool macSent = sendDatagram(socket, targetAddress, macPort, packet, size);
  // Preserve the original primary-send gate in the two-destination build.
  if (macSent || pcEnabled) {
    sendDatagram(socket, hubAddress, hubPort, packet, size);
  }
  if (pcEnabled) {
    sendDatagram(socket, pcAddress, macPort, packet, size);
  }
  // Existing metrics and discontinuity flags track the primary destination.
  return macSent;
}

void encodeAudioFrame(uint8_t *packet, const AudioFrame &frame,
                      uint16_t flags, uint32_t sequence) {
  xvf3800::udp_v1::HeaderFields fields{
      flags,
      deviceId,
      bootId,
      sequence,
      frame.firstSampleIndex,
  };
  xvf3800::udp_v1::encodeHeader(packet, fields);
  memcpy(packet + xvf3800::udp_v1::kHeaderBytes, frame.payload, sizeof(frame.payload));
}

// A bit is set only for a datagram that the local API rejected.
// Already accepted targets never receive a second copy.
uint8_t sendAudioTargets(const uint8_t *packet, uint8_t mask, bool repair,
                         uint32_t firstAttemptMs) {
  const IPAddress *targets[] = {&targetAddress, &hubAddress, &pcAddress};
  const uint16_t ports[] = {XVF_UDP_TARGET_PORT, XVF_UDP_HUB_PORT, XVF_UDP_TARGET_PORT};
  uint8_t failed = mask;
  for (unsigned i = 0; i < 3; ++i) {
    const uint8_t bit = 1u << i;
    if (!(mask & bit)) continue;
    if (repair && (uxQueueMessagesWaiting(audioQueue) != 0 ||
                   millis() - firstAttemptMs >= 20)) break;
    if (sendDatagram(udp, *targets[i], ports[i], packet, xvf3800::udp_v1::kPacketBytes)) {
      failed &= ~bit;
      if (!repair) continue;
      portENTER_CRITICAL(&metricsMux);
      ++metrics.audioRecovered[i];
      portEXIT_CRITICAL(&metricsMux);
    } else if (!repair) {
      portENTER_CRITICAL(&metricsMux);
      ++metrics.audioRejected[i];
      portEXIT_CRITICAL(&metricsMux);
    }
  }
  return failed;
}

void udpSenderTask(void *) {
  uint32_t nextSequence = 0;
  uint32_t lastReconnectAttemptAt = 0;
  bool streamStartPending = true;
  bool discontinuityPending = false;
  bool wasConnected = WiFi.status() == WL_CONNECTED;
  bool everConnected = wasConnected;
  bool haveLastSuccessfulSample = false;
  uint64_t lastSuccessfulSampleIndex = 0;
  uint64_t acknowledgedQueueDrops = 0;
  uint8_t packet[xvf3800::udp_v1::kPacketBytes];
  uint8_t pending = 0;
  uint32_t firstAttemptMs = 0, packetSequence = 0;
  uint64_t packetSample = 0, packetDrops = 0;
  uint16_t packetFlags = 0;
  auto finishPrimary = [&](bool sent) {
    if (!sent) {
      incrementMetric(&Metrics::udpSendFailures);
      discontinuityPending = true;
      return;
    }
    incrementMetric(&Metrics::udpPacketsSent);
    updateLastSent(packetSequence, packetSample);
    haveLastSuccessfulSample = true;
    lastSuccessfulSampleIndex = packetSample;
    if (packetFlags & xvf3800::udp_v1::kQueueDrop) acknowledgedQueueDrops = packetDrops;
    discontinuityPending = false;
    streamStartPending = false;
  };

  while (true) {
    const bool connected = WiFi.status() == WL_CONNECTED;
    if (connected != wasConnected) {
      if (connected) {
        if (everConnected) {
          incrementMetric(&Metrics::wifiReconnects);
        }
        everConnected = true;
        streamStartPending = true;
        discontinuityPending = true;
      } else {
        udp.stop();
        discontinuityPending = true;
      }
      wasConnected = connected;
    }

    if (!connected && millis() - lastReconnectAttemptAt >=
                          kReconnectIntervalMs) {
      lastReconnectAttemptAt = millis();
      WiFi.reconnect();
    }

    AudioFrame frame{};
    // The ordinary queue wait wakes immediately for a fresh frame. Only a
    // timeout can service the previous packet, once, within its frame period.
    const TickType_t wait = pending ? max((TickType_t)1, pdMS_TO_TICKS(2)) : pdMS_TO_TICKS(100);
    const bool gotFrame = xQueueReceive(audioQueue, &frame, wait) == pdTRUE;
    if (pending) {
      const bool primaryPending = (pending & 1) != 0;
      if (!gotFrame && connected && WiFi.status() == WL_CONNECTED)
        pending = sendAudioTargets(packet, pending, true, firstAttemptMs);
      if (primaryPending) finishPrimary((pending & 1) == 0);
      pending = 0;
    }
    if (!gotFrame) continue;

    if (WiFi.status() != WL_CONNECTED) {
      incrementMetric(&Metrics::networkDiscardedFrames);
      discontinuityPending = true;
      continue;
    }

    uint16_t flags = frame.flags;
    if (discontinuityPending) {
      flags |= xvf3800::udp_v1::kDiscontinuity;
    }
    if (streamStartPending) {
      flags |= xvf3800::udp_v1::kStreamStart;
    }
    const Metrics beforeSend = snapshotMetrics();
    if (haveLastSuccessfulSample &&
        frame.firstSampleIndex !=
            lastSuccessfulSampleIndex +
                xvf3800::udp_v1::kSamplesPerPacket) {
      flags |= xvf3800::udp_v1::kDiscontinuity;
      if (beforeSend.queueDrops > acknowledgedQueueDrops) {
        flags |= xvf3800::udp_v1::kQueueDrop;
      }
    } else if (!haveLastSuccessfulSample &&
               beforeSend.queueDrops > acknowledgedQueueDrops) {
      flags |= xvf3800::udp_v1::kDiscontinuity |
               xvf3800::udp_v1::kQueueDrop;
    }

    packetSequence = nextSequence++;
    packetSample = frame.firstSampleIndex;
    packetFlags = flags;
    packetDrops = beforeSend.queueDrops;
    encodeAudioFrame(packet, frame, flags, packetSequence);
    if (pcEnabled) {
      firstAttemptMs = millis();
      pending = sendAudioTargets(packet, 7, false, firstAttemptMs);
      if (!(pending & 1)) finishPrimary(true);
    } else {
      finishPrimary(sendToTargets(udp, XVF_UDP_TARGET_PORT, XVF_UDP_HUB_PORT,
                                  packet, sizeof(packet)));
    }
  }
}

bool sendMetadataRecord(
    const xvf3800::metadata_v1::RecordFields &fields) {
  uint8_t record[xvf3800::metadata_v1::kRecordBytes];
  xvf3800::metadata_v1::encodeRecord(record, fields);
  return sendToTargets(metadataUdp, xvf3800::metadata_v1::kTargetPort,
                       xvf3800::metadata_v1::kTargetPort, record, sizeof(record));
}

void preventMetadataCatchUpBurst(TickType_t &scheduledWake) {
  const TickType_t now = xTaskGetTickCount();
  if (now - scheduledWake >= pdMS_TO_TICKS(kMetadataIntervalMs)) {
    // An I2C timeout must not cause several immediate low-priority polls while
    // FreeRTOS tries to catch up with an old vTaskDelayUntil schedule.
    scheduledWake = now;
  }
}

#if XVF_PROCESSED_DOA_PRESENCE_PROBE
struct ProcessedDoAProbeStats {
  uint32_t windowStartedAtMs = 0;
  uint32_t polls = 0;
  uint32_t successes = 0;
  uint32_t failures = 0;
  uint32_t statusReports = 0;
  uint32_t processedFinite = 0;
  uint32_t processedNaN = 0;
  uint32_t processedOther = 0;
  uint32_t autoFinite = 0;
  uint32_t autoNaN = 0;
  uint32_t autoOther = 0;
  uint8_t lastStatus = 0;
};

void classifyProbeFloat(float value, uint32_t &finiteCount,
                        uint32_t &nanCount, uint32_t &otherCount) {
  if (isfinite(value)) {
    ++finiteCount;
  } else if (isnan(value)) {
    ++nanCount;
  } else {
    ++otherCount;
  }
}

void observeProcessedDoAProbe(ProcessedDoAProbeStats &stats, bool succeeded,
                              const float selectedAzimuths[2], uint8_t status,
                              bool hasStatus) {
  ++stats.polls;
  if (hasStatus) {
    ++stats.statusReports;
    stats.lastStatus = status;
  }
  if (!succeeded) {
    ++stats.failures;
    return;
  }

  ++stats.successes;
  classifyProbeFloat(selectedAzimuths[0], stats.processedFinite,
                     stats.processedNaN, stats.processedOther);
  classifyProbeFloat(selectedAzimuths[1], stats.autoFinite, stats.autoNaN,
                     stats.autoOther);
}

void maybeLogProcessedDoAProbe(ProcessedDoAProbeStats &stats, uint32_t nowMs) {
  const uint32_t elapsedMs = nowMs - stats.windowStartedAtMs;
  if (elapsedMs < kProcessedDoAProbeLogIntervalMs) {
    return;
  }

  if (Serial) {
    Serial.printf(
        "XVF_PROBE_SELECTED_AZIMUTHS boot=%08" PRIx32
        " uptime_ms=%" PRIu32 " window_ms=%" PRIu32
        " polls=%" PRIu32 " ok=%" PRIu32 " fail=%" PRIu32
        " processed_finite=%" PRIu32 " processed_nan=%" PRIu32
        " processed_other=%" PRIu32 " auto_finite=%" PRIu32
        " auto_nan=%" PRIu32 " auto_other=%" PRIu32
        " status_seen=%" PRIu32 " last_status=0x%02X\n",
        bootId, nowMs, elapsedMs, stats.polls, stats.successes, stats.failures,
        stats.processedFinite, stats.processedNaN, stats.processedOther,
        stats.autoFinite, stats.autoNaN, stats.autoOther, stats.statusReports,
        stats.lastStatus);
  }

  stats = {};
  stats.windowStartedAtMs = nowMs;
}
#endif

void metadataSenderTask(void *) {
  const bool wireReady = Wire.begin();
  bool firmwareVersionValid = false;
  uint8_t firmwareVersion[kVersionBytes] = {};
  uint32_t nextSequence = 0;
  uint64_t previousSampleEnd = 0;
  bool streamStartPending = true;
  bool discontinuityPending = false;
  bool wasConnected = WiFi.status() == WL_CONNECTED;
  uint64_t lastMetadataSendFailures = 0;
  TickType_t nextWake = xTaskGetTickCount();
#if XVF_PROCESSED_DOA_PRESENCE_PROBE
  ProcessedDoAProbeStats processedDoAProbeStats{};
  processedDoAProbeStats.windowStartedAtMs = millis();
#endif

  if (!wireReady) {
    Serial.println(
        "XVF_METADATA_I2C_UNAVAILABLE; audio streaming continues.");
  }

  while (true) {
    vTaskDelayUntil(&nextWake, pdMS_TO_TICKS(kMetadataIntervalMs));

    const bool connected = WiFi.status() == WL_CONNECTED;
    if (connected != wasConnected) {
      if (connected) {
        streamStartPending = true;
        discontinuityPending = true;
      } else {
        metadataUdp.stop();
        discontinuityPending = true;
      }
      wasConnected = connected;
    }

    bool i2cPartial = !wireReady;
    bool sawXMOSStatus = false;
    uint8_t lastXMOSStatus = 0;
    bool fourBeamDoAValid = false;
    bool fourBeamSpeechEnergyValid = false;
    bool speechStateValid = false;
    uint16_t doaCentidegrees[4] = {};
    uint32_t speechEnergy[4] = {};
    uint8_t speechState = xvf3800::metadata_v1::kSpeechUnknown;
    uint16_t vadActiveRatioQ15 = 0;
    uint16_t vadPollCount = 0;
    uint16_t vadActivePollCount = 0;

    if (wireReady && !firmwareVersionValid) {
      uint8_t status = 0;
      bool hasStatus = false;
      uint8_t version[kVersionBytes] = {};
      if (readXVFCommand(kVersionResourceID, kVersionCommandID, version,
                         sizeof(version), status, hasStatus)) {
        memcpy(firmwareVersion, version, sizeof(firmwareVersion));
        firmwareVersionValid = true;
      } else {
        i2cPartial = true;
      }
      updateLastXMOSStatus(status, hasStatus, lastXMOSStatus, sawXMOSStatus);
    }

    if (wireReady) {
      uint8_t status = 0;
      bool hasStatus = false;
      float radians[4] = {};
      if (readXVFFloats(kAECResourceID, kAECAzimuthValuesCommandID, radians, 4,
                        status, hasStatus)) {
        bool convertedAll = true;
        for (uint8_t beam = 0; beam < 4; ++beam) {
          if (!radiansToCentidegrees(radians[beam],
                                     doaCentidegrees[beam])) {
            convertedAll = false;
          }
        }
        fourBeamDoAValid = convertedAll;
        i2cPartial = i2cPartial || !convertedAll;
      } else {
        i2cPartial = true;
      }
      updateLastXMOSStatus(status, hasStatus, lastXMOSStatus, sawXMOSStatus);

      status = 0;
      hasStatus = false;
      float energies[4] = {};
      if (readXVFFloats(kAECResourceID, kAECSpeechEnergyValuesCommandID,
                        energies, 4, status, hasStatus)) {
        bool convertedAll = true;
        for (uint8_t beam = 0; beam < 4; ++beam) {
          if (!speechEnergyToUInt32(energies[beam], speechEnergy[beam])) {
            convertedAll = false;
          }
        }
        fourBeamSpeechEnergyValid = convertedAll;
        i2cPartial = i2cPartial || !convertedAll;
      } else {
        i2cPartial = true;
      }
      updateLastXMOSStatus(status, hasStatus, lastXMOSStatus, sawXMOSStatus);

#if XVF_PROCESSED_DOA_PRESENCE_PROBE
      status = 0;
      hasStatus = false;
      float selectedAzimuths[2] = {};
      const bool selectedAzimuthsValid = readXVFFloats(
          kAudioManagerResourceID, kSelectedAzimuthsCommandID,
          selectedAzimuths, 2, status, hasStatus,
          /*accountInTelemetry=*/false);
      observeProcessedDoAProbe(processedDoAProbeStats, selectedAzimuthsValid,
                               selectedAzimuths, status, hasStatus);
#endif

      if (kProcessedDoAPresenceValidated) {
        status = 0;
        hasStatus = false;
        float selectedAzimuths[2] = {};
        const bool selectedAzimuthsValid = readXVFFloats(
            kAudioManagerResourceID, kSelectedAzimuthsCommandID,
            selectedAzimuths, 2, status, hasStatus);
        switch (xvf3800::classifySpeechPresence(selectedAzimuthsValid,
                                               selectedAzimuths[0])) {
          case xvf3800::SpeechPresence::active:
            speechState = xvf3800::metadata_v1::kSpeechActive;
            vadActiveRatioQ15 = 32768;
            vadPollCount = 1;
            vadActivePollCount = 1;
            speechStateValid = true;
            break;
          case xvf3800::SpeechPresence::inactive:
            speechState = xvf3800::metadata_v1::kSpeechInactive;
            vadPollCount = 1;
            speechStateValid = true;
            break;
          case xvf3800::SpeechPresence::unknown:
            i2cPartial = true;
            break;
        }
        updateLastXMOSStatus(status, hasStatus, lastXMOSStatus,
                             sawXMOSStatus);
      }
    }

#if XVF_PROCESSED_DOA_PRESENCE_PROBE
    maybeLogProcessedDoAProbe(processedDoAProbeStats, millis());
#endif

    const Metrics current = snapshotMetrics();
    const uint64_t sampleEnd =
        current.rawSamples -
        current.rawSamples % xvf3800::metadata_v1::kAudioFrameSamples;
    if (sampleEnd == 0 || sampleEnd == previousSampleEnd) {
      preventMetadataCatchUpBurst(nextWake);
      continue;
    }

    bool sampleRangeDiscontinuity = false;
    uint64_t sampleStart = previousSampleEnd;
    if (sampleStart == 0) {
      const uint64_t initialSpan =
          sampleEnd >= xvf3800::metadata_v1::kNominalPeriodSamples
              ? xvf3800::metadata_v1::kNominalPeriodSamples
              : xvf3800::metadata_v1::kAudioFrameSamples;
      sampleStart = sampleEnd - initialSpan;
    } else if (sampleStart >= sampleEnd ||
               sampleStart %
                       xvf3800::metadata_v1::kAudioFrameSamples !=
                   0) {
      sampleStart =
          sampleEnd - xvf3800::metadata_v1::kAudioFrameSamples;
      sampleRangeDiscontinuity = true;
    }
    previousSampleEnd = sampleEnd;

    xvf3800::metadata_v1::RecordFields fields{};
    if (streamStartPending) {
      fields.flags |= xvf3800::metadata_v1::kStreamStart;
    }
    if (discontinuityPending || sampleRangeDiscontinuity) {
      fields.flags |= xvf3800::metadata_v1::kDiscontinuity;
    }
    if (i2cPartial) {
      fields.flags |= xvf3800::metadata_v1::kI2CPartial;
    }
    const bool aecReferenceFresh = xvf3800::isAECReferenceFresh(
        millis(), current.aecReferenceWriteState);
    if (aecReferenceFresh) {
      fields.flags |= xvf3800::metadata_v1::kAECReferenceFresh;
    }
    fields.metadataSequence = nextSequence++;
    fields.deviceId = deviceId;
    fields.bootId = bootId;
    fields.producerUptimeMs = millis();
    fields.firstSampleIndexStart = sampleStart;
    fields.firstSampleIndexEndExclusive = sampleEnd;
    fields.telemetryCapabilityBits = kTelemetryCapabilities;
    fields.validFields = xvf3800::metadata_v1::kI2CCountersValid |
                         xvf3800::metadata_v1::kAECReferenceStateValid;
    fields.advertisedProductFeatureBits = kAdvertisedProductFeatures;

    if (firmwareVersionValid) {
      fields.validFields |= xvf3800::metadata_v1::kFirmwareVersionValid;
      fields.firmwareMajor = firmwareVersion[0];
      fields.firmwareMinor = firmwareVersion[1];
      fields.firmwarePatch = firmwareVersion[2];
    }
    if (fourBeamDoAValid) {
      fields.validFields |= xvf3800::metadata_v1::kFourBeamDoAValid;
      memcpy(fields.doaCentidegrees, doaCentidegrees,
             sizeof(fields.doaCentidegrees));
    }
    if (fourBeamSpeechEnergyValid) {
      fields.validFields |=
          xvf3800::metadata_v1::kFourBeamSpeechEnergyValid;
      memcpy(fields.speechEnergy, speechEnergy, sizeof(fields.speechEnergy));
    }
    if (speechStateValid) {
      fields.validFields |= xvf3800::metadata_v1::kSpeechStateValid |
                            xvf3800::metadata_v1::kVADCountsAndRatioValid;
      fields.speechState = speechState;
      fields.speechMethod =
          xvf3800::metadata_v1::kProcessedDoAPresenceMethod;
      fields.selectedBeam = xvf3800::metadata_v1::kSelectedBeamUnknown;
      fields.vadActiveRatioQ15 = vadActiveRatioQ15;
      fields.vadPollCount = vadPollCount;
      fields.vadActivePollCount = vadActivePollCount;
    } else {
      // Spec sentinel for "no speech selection": receivers built before the
      // zero-init concession (Mac HardwareTelemetryProtocolV1) only accept
      // kSelectedBeamUnknown when the speech bit is unset.
      fields.selectedBeam = xvf3800::metadata_v1::kSelectedBeamUnknown;
    }
    if (sawXMOSStatus) {
      fields.validFields |= xvf3800::metadata_v1::kXMOSStatusValid;
      fields.lastXMOSStatus = lastXMOSStatus;
    }
    fields.i2cTransactions =
        static_cast<uint32_t>(current.i2cTransactions);
    fields.i2cFailures = static_cast<uint32_t>(current.i2cFailures);

    if (connected) {
      const int32_t rssi = WiFi.RSSI();
      if (rssi < 0 && rssi >= -128) {
        fields.wifiRssiDbm = static_cast<int8_t>(rssi);
      }
      const int32_t channel = WiFi.channel();
      if (channel > 0 && channel <= 196) {
        fields.wifiChannel = static_cast<uint8_t>(channel);
      }
      const uint64_t failureDelta =
          metrics.metadataSendFailures - lastMetadataSendFailures;
      fields.wifiSendFailureDelta = failureDelta > 255
                                        ? 255
                                        : static_cast<uint8_t>(failureDelta);
      fields.validFields |= xvf3800::metadata_v1::kWifiLinkValid;
    }
    lastMetadataSendFailures = metrics.metadataSendFailures;

    if (connected && sendMetadataRecord(fields)) {
      incrementMetric(&Metrics::metadataPacketsSent);
      streamStartPending = false;
      discontinuityPending = false;
    } else {
      incrementMetric(&Metrics::metadataSendFailures);
      discontinuityPending = true;
    }
    preventMetadataCatchUpBurst(nextWake);
  }
}

}  // namespace

void setup() {
  Serial.begin(115200);
  const uint32_t serialStartedAt = millis();
  while (!Serial && millis() - serialStartedAt < kSerialWaitMs) {
    delay(10);
  }

  Serial.println();
  Serial.println("XVF3800 UDP audio stream v1");
#if XVF_PROCESSED_DOA_PRESENCE_VALIDATED
  Serial.println(
      "XVF_SPEECH_TELEMETRY_MODE processed_doa_presence_validated");
#elif XVF_PROCESSED_DOA_PRESENCE_PROBE
  Serial.println("XVF_SPEECH_TELEMETRY_MODE processed_doa_probe_only");
#else
  Serial.println("XVF_SPEECH_TELEMETRY_MODE disabled");
#endif
  Serial.printf(
      "Format: %lu Hz mono PCM16LE; frame=%u samples/%u bytes; "
      "I2S buffer index=%u; shift=%d\n",
      static_cast<unsigned long>(kSampleRate),
      xvf3800::udp_v1::kSamplesPerPacket,
      xvf3800::udp_v1::kPayloadBytes, xvf3800::kSelectedBufferIndex,
      xvf3800::kPCM32ToS16Shift);

  if (!configurationIsValid()) {
    haltWithMessage(
        "Missing secrets.h or invalid target IPv4. Credentials were not "
        "printed.");
  }

  audioQueue = xQueueCreate(kQueueFrames, sizeof(AudioFrame));
  if (audioQueue == nullptr) {
    haltWithMessage("Unable to allocate the 500 ms audio queue.");
  }
  aecReferenceQueue = xQueueCreate(
      kAECReferenceQueueFrames,
      sizeof(xvf3800::aec_reference_v1::Frame));
  if (aecReferenceQueue == nullptr) {
    haltWithMessage("Unable to allocate the AEC reference queue.");
  }

  deviceId =
      xvf3800::udp_v1::canonicalDeviceIdFromEfuseMac(ESP.getEfuseMac());
  do {
    bootId = esp_random();
  } while (bootId == 0);

  beginWiFi();
  if (WiFi.status() == WL_CONNECTED) {
    Serial.print("Wi-Fi connected; local IP: ");
    Serial.println(WiFi.localIP());
  } else {
    Serial.println(
        "Wi-Fi not connected yet; I2S will run while sender retries.");
  }

  audio_tools::AudioLogger::instance().begin(
      Serial, audio_tools::AudioLogger::Info);
  if (!startI2S()) {
    haltWithMessage("I2S initialization failed.");
  }

  Serial.printf("Targets: audio=%s:%u metadata=%s:%u reference=%s:%u "
                "device_id=%012" PRIx64 " boot_id=%08" PRIx32 "\n",
                targetAddress.toString().c_str(),
                static_cast<unsigned>(XVF_UDP_TARGET_PORT),
                targetAddress.toString().c_str(),
                static_cast<unsigned>(xvf3800::metadata_v1::kTargetPort),
                targetAddress.toString().c_str(),
                static_cast<unsigned>(xvf3800::aec_reference_v1::kPort),
                deviceId, bootId);

  if (xTaskCreatePinnedToCore(i2sDuplexTask, "xvf-i2s", 8192, nullptr, 4,
                             &i2sTaskHandle, 1) != pdPASS) {
    haltWithMessage("Unable to create I2S duplex task.");
  }
  if (xTaskCreatePinnedToCore(udpSenderTask, "xvf-udp", 8192, nullptr, 2,
                             &udpTaskHandle, 0) != pdPASS) {
    haltWithMessage("Unable to create UDP sender task.");
  }
  if (xTaskCreatePinnedToCore(aecReferenceReceiverTask, "xvf-aec-rx", 6144,
                             nullptr, 3,
                             &aecReferenceReceiverTaskHandle, 0) != pdPASS) {
    haltWithMessage("Unable to create AEC reference receiver task.");
  }
  if (xTaskCreatePinnedToCore(metadataSenderTask, "xvf-metadata", 8192,
                             nullptr, 1, &metadataTaskHandle, 0) != pdPASS) {
    Serial.println(
        "Unable to create metadata task; audio streaming continues.");
  }
  Serial.println("UDP_V1_STREAM_STARTED");
}

void loop() {
  static uint32_t lastMetricsAt = 0;
  if (millis() - lastMetricsAt >= kMetricsIntervalMs) {
    lastMetricsAt = millis();
    const Metrics current = snapshotMetrics();
    const uint32_t queueDepth =
        audioQueue == nullptr ? 0 : uxQueueMessagesWaiting(audioQueue);
    const int32_t rssi =
        WiFi.status() == WL_CONNECTED ? WiFi.RSSI() : INT32_MIN;
    Serial.printf(
        "METRICS ms=%lu i2s_reads=%" PRIu64 " read_failures=%" PRIu64
        " raw_samples=%" PRIu64 " queue=%u queue_peak=%u queue_drops=%" PRIu64
        " network_discards=%" PRIu64 " udp_sent=%" PRIu64
        " udp_failures=%" PRIu64 " metadata_sent=%" PRIu64
        " metadata_failures=%" PRIu64 " i2c_transactions=%" PRIu64
        " i2c_failures=%" PRIu64 " i2c_retry64=%" PRIu64
        " i2c_retry_exhausted=%" PRIu64
        " i2c_transport_failures=%" PRIu64
        " i2c_short_reads=%" PRIu64
        " i2c_terminal_status_failures=%" PRIu64
        " reconnects=%" PRIu64
        " aec_ref_rx=%" PRIu64 " aec_ref_invalid=%" PRIu64
        " aec_ref_foreign=%" PRIu64 " aec_ref_queue_drops=%" PRIu64
        " aec_ref_sequence_gaps=%" PRIu64 " aec_ref_i2s=%" PRIu64
        " aec_ref_i2s_failures=%" PRIu64
        " audio_reject=%lu,%lu,%lu audio_recovered=%lu,%lu,%lu"
        " rssi=%ld boot=%08" PRIx32 " sequence=%" PRIu32
        " sample_index=%" PRIu64 "\n",
        static_cast<unsigned long>(millis()), current.i2sReadCalls,
        current.i2sReadFailures, current.rawSamples, queueDepth,
        current.queuePeak, current.queueDrops,
        current.networkDiscardedFrames, current.udpPacketsSent,
        current.udpSendFailures, current.metadataPacketsSent,
        current.metadataSendFailures, current.i2cTransactions,
        current.i2cFailures, current.i2cRetry64Responses,
        current.i2cRetryExhausted, current.i2cTransportFailures,
        current.i2cShortReads, current.i2cTerminalStatusFailures,
        current.wifiReconnects,
        current.aecReferencePacketsReceived,
        current.aecReferenceInvalidPackets,
        current.aecReferenceUnexpectedSenders,
        current.aecReferenceQueueDrops,
        current.aecReferenceSequenceGaps,
        current.aecReferenceI2SWrites,
        current.aecReferenceI2SWriteFailures,
        (unsigned long)current.audioRejected[0], (unsigned long)current.audioRejected[1],
        (unsigned long)current.audioRejected[2], (unsigned long)current.audioRecovered[0],
        (unsigned long)current.audioRecovered[1], (unsigned long)current.audioRecovered[2],
        static_cast<long>(rssi), bootId, current.lastSequence,
        current.lastSampleIndex);
  }
  delay(50);
}
