#pragma once

#include <stdint.h>

namespace xvf3800 {

constexpr int kPCM32ToS16Shift = 17;

// Symmetric rounding (half away from zero), followed by signed-16 saturation.
// Positive shift means divide by 2^shift; negative shift means multiply.
inline int16_t pcm32ToS16(int32_t sample, int shift) {
  int64_t value = static_cast<int64_t>(sample);

  if (shift > 0) {
    if (shift >= 63) {
      value = 0;
    } else {
      const int64_t magnitude = value < 0 ? -value : value;
      const int64_t rounded =
          (magnitude + (static_cast<int64_t>(1) << (shift - 1))) >> shift;
      value = value < 0 ? -rounded : rounded;
    }
  } else if (shift < 0) {
    const int left = -shift;
    if (left >= 31) {
      value = value < 0 ? INT64_MIN : (value > 0 ? INT64_MAX : 0);
    } else {
      value *= static_cast<int64_t>(1) << left;
    }
  }

  if (value > INT16_MAX) {
    return INT16_MAX;
  }
  if (value < INT16_MIN) {
    return INT16_MIN;
  }
  return static_cast<int16_t>(value);
}

}  // namespace xvf3800
