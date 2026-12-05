#pragma once

#include <math.h>

// Pure mapping from a processed-DoA azimuth read to the XVM1 speech presence
// state. It intentionally carries no I2C, serial, or time state so the caller
// keeps every side effect and the mapping stays testable on the host.
namespace xvf3800 {

enum class SpeechPresence {
  // The read did not produce a value that can be trusted either way.
  unknown,
  // The read succeeded and reported "no direction", i.e. a NaN azimuth.
  inactive,
  // The read succeeded and reported a real direction in radians.
  active,
};

// A failed read always wins: a NaN (or infinite) azimuth that arrived together
// with a transport failure must never be published as a speech decision.
// NaN means the device answered "no azimuth available" and therefore no
// speech; an infinity is a firmware encoding we do not understand yet, so it
// stays unknown instead of being guessed.
inline SpeechPresence classifySpeechPresence(bool readSucceeded,
                                             float azimuth) {
  if (!readSucceeded) {
    return SpeechPresence::unknown;
  }
  if (isnan(azimuth)) {
    return SpeechPresence::inactive;
  }
  if (!isfinite(azimuth)) {
    // NaN is already handled above, so this is exactly +/- infinity.
    return SpeechPresence::unknown;
  }
  return SpeechPresence::active;
}

}  // namespace xvf3800
