#include <assert.h>

#include <array>
#include <iostream>

#include "AECReferenceProtocolV1.h"

int main() {
  using namespace xvf3800::aec_reference_v1;
  std::array<uint8_t, kPacketBytes> packet{};
  packet[0] = 'A'; packet[1] = 'E'; packet[2] = 'R'; packet[3] = '1';
  packet[4] = kVersion;
  packet[5] = static_cast<uint8_t>(kHeaderBytes);
  packet[8] = 0x10; packet[9] = 0x20; packet[10] = 0x30; packet[11] = 0x40;
  packet[14] = 0x3E; packet[15] = 0x80;
  packet[16] = 0; packet[17] = 0xA0;
  packet[18] = 1; packet[19] = 16;
  for (size_t index = 0; index < kPayloadBytes; ++index) {
    packet[kHeaderBytes + index] = static_cast<uint8_t>(index);
  }
  xvf3800::metadata_v1::writeBE32(
      packet.data() + kPacketBytes - 4,
      xvf3800::metadata_v1::crc32c(packet.data(), kPacketBytes - 4));

  Frame frame{};
  assert(decode(packet.data(), packet.size(), frame));
  assert(frame.sequence == 0x10203040u);
  assert(frame.samples[0] == 0x0100);
  assert(frame.samples[1] == 0x0302);
  packet[20] ^= 1;
  assert(!decode(packet.data(), packet.size(), frame));
  assert(!decode(packet.data(), packet.size() - 1, frame));
  std::cout << "AEC reference protocol checks passed.\n";
  return 0;
}
