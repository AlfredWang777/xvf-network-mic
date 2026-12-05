#include <assert.h>
#include <math.h>

#include <iostream>
#include <limits>

#include "SpeechPresence.h"

// assert() compiles away under NDEBUG, which would silently turn every check
// below into a no-op and still exit 0. Fail the build instead.
#ifdef NDEBUG
#error "speech_presence_test.cpp must be compiled without NDEBUG"
#endif

namespace {

using xvf3800::SpeechPresence;

const char *toName(SpeechPresence presence) {
  switch (presence) {
    case SpeechPresence::unknown:
      return "unknown";
    case SpeechPresence::inactive:
      return "inactive";
    case SpeechPresence::active:
      return "active";
  }
  return "unreachable";
}

struct Case {
  bool readSucceeded;
  float azimuth;
  SpeechPresence expected;
};

// Prints the inputs before asserting so a regression is diagnosable from the
// bare assert() line.
void require(const Case &testCase) {
  const SpeechPresence actual = xvf3800::classifySpeechPresence(
      testCase.readSucceeded, testCase.azimuth);
  if (actual != testCase.expected) {
    std::cerr << "classifySpeechPresence(readSucceeded="
              << (testCase.readSucceeded ? "true" : "false")
              << ", azimuth=" << testCase.azimuth << ") returned "
              << toName(actual) << ", expected " << toName(testCase.expected)
              << '\n';
  }
  assert(actual == testCase.expected);
}

void requireAll(const Case *cases, size_t count) {
  for (size_t index = 0; index < count; ++index) {
    require(cases[index]);
  }
}

const float kQuietNaN = std::numeric_limits<float>::quiet_NaN();
const float kSignalingNaN = std::numeric_limits<float>::signaling_NaN();
const float kNegativeNaN = -std::numeric_limits<float>::quiet_NaN();
const float kDenormalMin = std::numeric_limits<float>::denorm_min();
const float kFloatMax = std::numeric_limits<float>::max();

}  // namespace

int main() {
  // The three states must stay distinguishable for the XVM1 consumer.
  assert(SpeechPresence::unknown != SpeechPresence::inactive);
  assert(SpeechPresence::unknown != SpeechPresence::active);
  assert(SpeechPresence::inactive != SpeechPresence::active);

  // A failed read dominates every azimuth encoding, including NaN and both
  // infinities: no unvalidated speech state may become visible.
  const Case failedReads[] = {
      {false, 0.0f, SpeechPresence::unknown},
      {false, -0.0f, SpeechPresence::unknown},
      {false, 1.5f, SpeechPresence::unknown},
      {false, -135.5f, SpeechPresence::unknown},
      {false, 359.99f, SpeechPresence::unknown},
      {false, kDenormalMin, SpeechPresence::unknown},
      {false, kFloatMax, SpeechPresence::unknown},
      {false, -kFloatMax, SpeechPresence::unknown},
      {false, kQuietNaN, SpeechPresence::unknown},
      {false, kSignalingNaN, SpeechPresence::unknown},
      {false, kNegativeNaN, SpeechPresence::unknown},
      {false, NAN, SpeechPresence::unknown},
      {false, INFINITY, SpeechPresence::unknown},
      {false, -INFINITY, SpeechPresence::unknown},
      {false, HUGE_VALF, SpeechPresence::unknown},
      {false, -HUGE_VALF, SpeechPresence::unknown},
  };
  requireAll(failedReads, sizeof(failedReads) / sizeof(failedReads[0]));

  // The card calls out failure + NaN explicitly: the firmware answers NaN when
  // it has no direction, so a failed read carrying NaN must stay unknown
  // rather than being reported as "no speech".
  assert(xvf3800::classifySpeechPresence(false, kQuietNaN) ==
         SpeechPresence::unknown);
  assert(xvf3800::classifySpeechPresence(false, NAN) ==
         SpeechPresence::unknown);
  assert(xvf3800::classifySpeechPresence(false, kNegativeNaN) ==
         SpeechPresence::unknown);
  assert(xvf3800::classifySpeechPresence(false, INFINITY) ==
         SpeechPresence::unknown);
  assert(xvf3800::classifySpeechPresence(false, -INFINITY) ==
         SpeechPresence::unknown);

  // A successful read with a finite azimuth is a real direction, i.e. speech.
  // Sign and magnitude of the angle do not matter.
  const Case finiteAzimuths[] = {
      {true, 0.0f, SpeechPresence::active},
      {true, -0.0f, SpeechPresence::active},
      {true, 1.5f, SpeechPresence::active},
      {true, -1.5f, SpeechPresence::active},
      {true, 45.0f, SpeechPresence::active},
      {true, -135.5f, SpeechPresence::active},
      {true, 359.99f, SpeechPresence::active},
      {true, -359.99f, SpeechPresence::active},
      {true, 1000000.0f, SpeechPresence::active},
      {true, -1000000.0f, SpeechPresence::active},
      {true, kDenormalMin, SpeechPresence::active},
      {true, -kDenormalMin, SpeechPresence::active},
      {true, kFloatMax, SpeechPresence::active},
      {true, -kFloatMax, SpeechPresence::active},
  };
  requireAll(finiteAzimuths, sizeof(finiteAzimuths) / sizeof(finiteAzimuths[0]));

  // A successful read with NaN means the device reported no direction.
  const Case nanAzimuths[] = {
      {true, kQuietNaN, SpeechPresence::inactive},
      {true, kSignalingNaN, SpeechPresence::inactive},
      {true, kNegativeNaN, SpeechPresence::inactive},
      {true, NAN, SpeechPresence::inactive},
  };
  requireAll(nanAzimuths, sizeof(nanAzimuths) / sizeof(nanAzimuths[0]));

  // A successful read with an infinity is a firmware encoding we do not
  // understand yet, so it must never be guessed into a speech decision.
  const Case infiniteAzimuths[] = {
      {true, INFINITY, SpeechPresence::unknown},
      {true, -INFINITY, SpeechPresence::unknown},
      {true, HUGE_VALF, SpeechPresence::unknown},
      {true, -HUGE_VALF, SpeechPresence::unknown},
  };
  requireAll(infiniteAzimuths,
             sizeof(infiniteAzimuths) / sizeof(infiniteAzimuths[0]));

  // The classification must be a pure function: same inputs, same answer.
  const float probeValues[] = {0.0f, 45.0f, -135.5f, kQuietNaN, INFINITY,
                               -INFINITY};
  for (size_t index = 0; index < sizeof(probeValues) / sizeof(probeValues[0]);
       ++index) {
    const float value = probeValues[index];
    assert(xvf3800::classifySpeechPresence(true, value) ==
           xvf3800::classifySpeechPresence(true, value));
    assert(xvf3800::classifySpeechPresence(false, value) ==
           xvf3800::classifySpeechPresence(false, value));
  }

  std::cout << "Speech presence checks passed.\n";
  return 0;
}
