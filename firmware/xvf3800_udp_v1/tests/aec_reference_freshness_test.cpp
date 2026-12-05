#include <assert.h>
#include <stdint.h>

#include <iostream>

#include "AECReferenceFreshness.h"

namespace {

// Mirrors the call the metadata record builder makes: now, the timestamp of the
// last successful reference write and the running count of successful writes.
bool fresh(uint32_t nowMs, uint32_t lastSuccessfulReferenceWriteMs,
           uint64_t successfulReferenceWrites) {
  return xvf3800::isAECReferenceFresh(nowMs, lastSuccessfulReferenceWriteMs,
                                      successfulReferenceWrites);
}

// No successful write has happened yet, so the reference feed must never be
// advertised as fresh no matter how recent the timestamps look.
void testNoSuccessfulWriteIsNeverFresh() {
  assert(!fresh(1000, 1000, 0));
  assert(!fresh(1000, 900, 0));
  assert(!fresh(0, 0, 0));
  assert(!fresh(1000, 0, 0));
  // A stale timestamp cannot turn "never wrote" into "fresh".
  assert(!fresh(100000, 0, 0));
}

// Padding silence synthesised because no frame was available must not be
// counted, so a device that only ever produced padding reports not fresh.
void testPaddingSilenceIsNotASuccessfulWrite() {
  const uint64_t paddingSilenceWrites = 0;
  assert(!fresh(5000, 5000, paddingSilenceWrites));
}

// A real datagram whose payload happens to be all zeroes is still a live
// reference feed once it has been written successfully.
void testSilentFrameFromARealDatagramCounts() {
  const uint64_t oneSuccessfulWrite = 1;
  assert(fresh(5000, 5000, oneSuccessfulWrite));
  assert(fresh(5010, 5000, oneSuccessfulWrite));
}

void testWriteAtTheSameMillisecondIsFresh() {
  assert(fresh(7000, 7000, 1));
}

void testIntervalJustInsideWindowIsFresh() {
  const uint32_t interval = 249;
  assert(fresh(2000 + interval, 2000, 1));
}

void testIntervalAtWindowEdgeIsFresh() {
  const uint32_t interval = xvf3800::kAECReferenceFreshnessWindowMs;
  assert(interval == 250);
  assert(fresh(2000 + interval, 2000, 1));
}

void testIntervalJustOutsideWindowIsStale() {
  const uint32_t interval = 251;
  assert(!fresh(2000 + interval, 2000, 1));
}

void testLongStalledFeedIsStale() {
  assert(!fresh(100000, 1000, 1));
  // A large successful-write count alone does not keep the feed fresh.
  assert(!fresh(100000, 1000, 1000));
}

// A zero timestamp is not a "never written" sentinel: the write counter is, and
// a successful write at millis() == 0 leaves an interval of zero.
void testZeroTimestamps() {
  assert(fresh(0, 0, 1));
  assert(!fresh(0, 0, 0));
}

void testZeroNowAfterRollover() {
  // The write happened 256 ms before the 32-bit millis() rollover.
  const uint32_t lastWrite = 0xFFFFFF00u;
  assert(!fresh(0x00000000u, lastWrite, 1));
  assert(!fresh(0x000000F0u, lastWrite, 1));
  assert(!fresh(0x00000100u, lastWrite, 1));
}

// The interval is unsigned wrap-around arithmetic, so the boundary itself
// behaves exactly like any other interval.
void testIntervalsAcrossUint32Rollover() {
  const uint32_t lastWrite = 0xFFFFFFFFu;
  assert(fresh(0x00000000u, lastWrite, 1));  // interval 1
  assert(fresh(0x000000F8u, lastWrite, 1));  // interval 249
  assert(fresh(0x000000F9u, lastWrite, 1));  // interval 250
  assert(!fresh(0x000000FAu, lastWrite, 1));  // interval 251
  assert(!fresh(0x00000100u, lastWrite, 1));  // interval 257
}

// A write timestamp that lies in the future wraps to a huge interval, so a
// corrupt or stale timestamp reports not fresh instead of accidentally fresh.
// Note that a timestamp only a few counts below now is genuinely "a few
// milliseconds ago" once the rollover is taken into account.
void testWriteTimestampInTheFutureIsStale() {
  assert(!fresh(100, 200, 5));
  assert(!fresh(0x00000000u, 0x00000100u, 5));
  assert(!fresh(0x00000000u, 0xFFFFFC17u, 5));
}

// The counter is 64-bit, so a device that has been running for a long time
// keeps reporting fresh once the counter has passed the 32-bit range.
void testSuccessfulWriteCountBeyondUint32() {
  const uint64_t writes = 5000000000ull;
  assert(fresh(3000, 2900, writes));
  assert(!fresh(3000, 2500, writes));  // interval 500 ms
}


void testActualWriteTransitions() {
  xvf3800::AECReferenceWriteState state;
  assert(!xvf3800::isAECReferenceFresh(10, state));
  xvf3800::recordAECReferenceWrite(state, false, true, 10);
  assert(!xvf3800::isAECReferenceFresh(10, state));
  xvf3800::recordAECReferenceWrite(state, true, true, 20);
  assert(xvf3800::isAECReferenceFresh(20, state));
  assert(!xvf3800::isAECReferenceFresh(271, state));
  xvf3800::recordAECReferenceWrite(state, true, false, 30);
  assert(!xvf3800::isAECReferenceFresh(30, state));
  xvf3800::recordAECReferenceWrite(state, true, true, 40);
  assert(xvf3800::isAECReferenceFresh(40, state));
  xvf3800::recordAECReferenceWrite(state, false, true, 50);
  assert(!xvf3800::isAECReferenceFresh(50, state));
}

}  // namespace

int main() {
  static_assert(xvf3800::kAECReferenceFreshnessWindowMs == 250,
                "AEC reference freshness window changed");
  static_assert(
      sizeof(xvf3800::isAECReferenceFresh(0, 0, 0)) == sizeof(bool),
      "isAECReferenceFresh must return bool");

  testActualWriteTransitions();
  testNoSuccessfulWriteIsNeverFresh();
  testPaddingSilenceIsNotASuccessfulWrite();
  testSilentFrameFromARealDatagramCounts();
  testWriteAtTheSameMillisecondIsFresh();
  testIntervalJustInsideWindowIsFresh();
  testIntervalAtWindowEdgeIsFresh();
  testIntervalJustOutsideWindowIsStale();
  testLongStalledFeedIsStale();
  testZeroTimestamps();
  testZeroNowAfterRollover();
  testIntervalsAcrossUint32Rollover();
  testWriteTimestampInTheFutureIsStale();
  testSuccessfulWriteCountBeyondUint32();

  std::cout << "AEC reference freshness checks passed.\n";
  return 0;
}
