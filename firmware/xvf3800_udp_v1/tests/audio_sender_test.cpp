#include <algorithm>
#include <cassert>
#include <cstdint>
#include <cstring>
#include <vector>

#include "UdpProtocolV1.h"
#include "MetadataProtocolV1.h"

using std::max;
using IPAddress = int;
constexpr IPAddress targetAddress = 1, hubAddress = 2, pcAddress = 3;
constexpr unsigned XVF_UDP_TARGET_PORT = 12345, XVF_UDP_HUB_PORT = 12345;
constexpr uint64_t deviceId = 44;
constexpr uint32_t bootId = 17;
bool pcEnabled;

struct WiFiUDP {
  int rejectedAddress = 0, currentAddress = 0;
  std::vector<int> attempts;
  std::vector<uint8_t> current;
  std::vector<std::vector<uint8_t>> delivered;
  void stop() {}
  bool beginPacket(int address, unsigned) {
    currentAddress = address;
    attempts.push_back(address);
    return true;
  }
  size_t write(const uint8_t *data, size_t size) {
    current.assign(data, data + size);
    return size;
  }
  int endPacket() {
    if (currentAddress == rejectedAddress) return 0;
    delivered.push_back(current);
    return 1;
  }
} udp, metadataUdp;

struct AudioFrame {
  uint64_t firstSampleIndex;
  uint16_t flags;
  uint8_t payload[xvf3800::udp_v1::kPayloadBytes];
};

constexpr int WL_CONNECTED = 1, pdTRUE = 1;
using TickType_t = unsigned;
constexpr unsigned kReconnectIntervalMs = 2000;
#define pdMS_TO_TICKS(x) unsigned(x)
#define portENTER_CRITICAL(x) ((void)0)
#define portEXIT_CRITICAL(x) ((void)0)
void *audioQueue = nullptr;
struct Metrics {
  uint64_t wifiReconnects = 0, networkDiscardedFrames = 0, queueDrops = 0;
  uint64_t udpPacketsSent = 0, udpSendFailures = 0;
  unsigned audioRejected[3]{}, audioRecovered[3]{};
} metrics;
template <class T> void incrementMetric(T Metrics::*field) { ++(metrics.*field); }
Metrics snapshotMetrics() { return metrics; }
void updateLastSent(uint32_t, uint64_t) {}
struct {
  int status() { return WL_CONNECTED; }
  void reconnect() {}
} WiFi;
unsigned nowMs = 0;
unsigned millis() { return nowMs; }
struct EndOfInput {};
enum class Scenario { repaired, newFrame, expired, stillRejected };
Scenario scenario;
int reads = 0;
int uxQueueMessagesWaiting(void *) { return 0; }
int xQueueReceive(void *, AudioFrame *frame, unsigned wait) {
  ++reads;
  if (reads == 1) {
    *frame = {};
    frame->payload[0] = 17;
    return 1;
  }
  if (reads == 2 && wait != 100) {
    nowMs += scenario == Scenario::expired ? 22 : 2;
    if (scenario != Scenario::stillRejected) udp.rejectedAddress = 0;
    if (scenario != Scenario::newFrame) return 0;
  } else if (reads == 3 && scenario != Scenario::newFrame && wait == 100) {
    ++nowMs;
    udp.rejectedAddress = 0;
  } else {
    throw EndOfInput{};
  }
  *frame = {};
  frame->firstSampleIndex = 320;
  return 1;
}

#include "sender_under_test.inc"

void runSender(int rejectedAddress) {
  udp = {};
  metrics = {};
  nowMs = reads = 0;
  udp.rejectedAddress = rejectedAddress;
  try {
    udpSenderTask(nullptr);
  } catch (const EndOfInput &) {}
}

int main() {
  pcEnabled = true;
  for (int target : {1, 2, 3}) {
    for (auto test : {Scenario::repaired, Scenario::newFrame, Scenario::expired,
                      Scenario::stillRejected}) {
      scenario = test;
      runSender(target);
      std::vector<int> expected{1, 2, 3};
      if (test == Scenario::repaired || test == Scenario::stillRejected)
        expected.push_back(target);
      expected.insert(expected.end(), {1, 2, 3});
      assert(udp.attempts == expected);
      assert(metrics.audioRejected[target - 1] == 1);
      assert(metrics.audioRecovered[target - 1] == unsigned(test == Scenario::repaired));
      assert(metrics.udpSendFailures == unsigned(target == 1 && test != Scenario::repaired));
      if (test == Scenario::repaired) {
        assert(udp.delivered.size() == 6);
        for (int i : {1, 2}) assert(udp.delivered[i] == udp.delivered[0]);
        for (int i : {4, 5}) assert(udp.delivered[i] == udp.delivered[3]);
        assert((udp.delivered[3][7] & 1) == 0);
      }
    }
  }
  pcEnabled = false;
  runSender(1);
  assert(udp.attempts == std::vector<int>{1});
  assert(metrics.udpSendFailures == 1);
}
