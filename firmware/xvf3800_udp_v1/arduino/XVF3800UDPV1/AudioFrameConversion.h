#pragma once

#include <stddef.h>
#include <stdint.h>

#include "PcmConversion.h"

namespace xvf3800 {

constexpr uint8_t kInputChannels = 2;
#ifndef XVF_SELECTED_I2S_CHANNEL
#define XVF_SELECTED_I2S_CHANNEL 0
#endif
constexpr uint8_t kSelectedBufferIndex = XVF_SELECTED_I2S_CHANNEL;
static_assert(kSelectedBufferIndex < kInputChannels,
              "XVF_SELECTED_I2S_CHANNEL must be 0 or 1");

inline void encodeS16LE(int16_t sample, uint8_t output[2]) {
  const uint16_t bits = static_cast<uint16_t>(sample);
  output[0] = static_cast<uint8_t>(bits);
  output[1] = static_cast<uint8_t>(bits >> 8);
}

inline void convertSelectedChannel(const int32_t *interleaved,
                                   size_t sampleCount, uint8_t *output) {
  for (size_t sample = 0; sample < sampleCount; ++sample) {
    const int32_t selected =
        interleaved[sample * kInputChannels + kSelectedBufferIndex];
    const int16_t converted =
        pcm32ToS16(selected, kPCM32ToS16Shift);
    encodeS16LE(converted, output + sample * 2);
  }
}

}  // namespace xvf3800
