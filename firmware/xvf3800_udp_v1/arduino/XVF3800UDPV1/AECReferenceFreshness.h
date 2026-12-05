#pragma once

#include <stdint.h>

namespace xvf3800 {

// Longest gap between "now" and the last successful AEC reference write that
// still counts as fresh. A reference frame is 10 ms of audio, so 250 ms leaves
// room for a few dropped datagrams before the reference stops being trusted.
constexpr uint32_t kAECReferenceFreshnessWindowMs = 250;

// Decides whether the reference the XVF3800 is currently being fed is fresh,
// i.e. whether the kAECReferenceFresh metadata flag should be published.
//
// Pure function: it reads only its arguments so the caller keeps every side
// effect (millis(), the I2S write, the metrics counters) and the decision stays
// testable on the host.
//
// successfulReferenceWrites is the only signal for "a real reference frame has
// ever reached the device": when it is zero nothing has been written yet, so
// the answer is false regardless of the timestamps. The timestamp is not used
// as a "never written" sentinel, because a successful write can legitimately
// happen at millis() == 0.
//
// The interval is computed with unsigned wrap-around subtraction so the
// millis() rollover after ~49.7 days needs no special case. A timestamp that
// lies in the future (a stale or corrupt value) therefore produces a huge
// interval and reports not fresh.
//
// Caller contract for the counter: increment it once per successful write of a
// frame that came from a real received datagram, even when every sample of that
// frame is zero - a silent sender is still a live reference. Never increment it
// for padding silence that the device synthesised because no frame was
// available, because that must not look like a working reference feed.
inline bool isAECReferenceFresh(uint32_t nowMs,
                                uint32_t lastSuccessfulReferenceWriteMs,
                                uint64_t successfulReferenceWrites) {
  if (successfulReferenceWrites == 0) {
    return false;
  }
  const uint32_t intervalMs = nowMs - lastSuccessfulReferenceWriteMs;
  return intervalMs <= kAECReferenceFreshnessWindowMs;
}


// Updated and read under the firmware metrics lock.
struct AECReferenceWriteState {
  uint32_t lastSuccessfulWriteMs = 0;
  uint64_t successfulWrites = 0;
  bool latestWriteWasRealReference = false;
};

inline void recordAECReferenceWrite(AECReferenceWriteState &state,
                                    bool haveReference, bool writeSucceeded,
                                    uint32_t nowMs) {
  state.latestWriteWasRealReference = haveReference && writeSucceeded;
  if (state.latestWriteWasRealReference) {
    state.lastSuccessfulWriteMs = nowMs;
    ++state.successfulWrites;
  }
}

inline bool isAECReferenceFresh(uint32_t nowMs,
                                const AECReferenceWriteState &state) {
  return state.latestWriteWasRealReference &&
         isAECReferenceFresh(nowMs, state.lastSuccessfulWriteMs,
                             state.successfulWrites);
}

}  // namespace xvf3800
