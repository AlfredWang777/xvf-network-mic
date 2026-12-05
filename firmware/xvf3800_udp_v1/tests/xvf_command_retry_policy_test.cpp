#include <assert.h>
#include <stddef.h>
#include <stdint.h>

#include <array>
#include <iostream>

#include "XVFCommandRetryPolicy.h"

namespace {

using xvf3800::command_retry::AttemptResponse;
using xvf3800::command_retry::Outcome;
using xvf3800::command_retry::Result;
using xvf3800::command_retry::TransportResult;

template <size_t ResponseCount>
Result runSequence(
    const std::array<AttemptResponse, ResponseCount> &responses,
    size_t &attemptCalls, size_t &delayCalls) {
  attemptCalls = 0;
  delayCalls = 0;
  return xvf3800::command_retry::runFullGetWithRetry(
      [&]() {
        assert(attemptCalls < responses.size());
        return responses[attemptCalls++];
      },
      [&](uint32_t delayMs) {
        assert(delayMs == 10);
        ++delayCalls;
      });
}

void testImmediateSuccess() {
  const std::array<AttemptResponse, 1> responses{{
      {TransportResult::kComplete, 0},
  }};
  size_t attempts = 0;
  size_t delays = 0;
  const Result result = runSequence(responses, attempts, delays);
  assert(result.succeeded());
  assert(result.outcome == Outcome::kSuccess);
  assert(result.attempts == 1);
  assert(result.retry64Responses == 0);
  assert(attempts == 1);
  assert(delays == 0);
}

void testOneRetryThenSuccess() {
  const std::array<AttemptResponse, 2> responses{{
      {TransportResult::kComplete, 64},
      {TransportResult::kComplete, 0},
  }};
  size_t attempts = 0;
  size_t delays = 0;
  const Result result = runSequence(responses, attempts, delays);
  assert(result.succeeded());
  assert(result.attempts == 2);
  assert(result.retry64Responses == 1);
  assert(attempts == 2);
  assert(delays == 1);
}

void testTwoRetriesThenSuccess() {
  const std::array<AttemptResponse, 3> responses{{
      {TransportResult::kComplete, 64},
      {TransportResult::kComplete, 64},
      {TransportResult::kComplete, 0},
  }};
  size_t attempts = 0;
  size_t delays = 0;
  const Result result = runSequence(responses, attempts, delays);
  assert(result.succeeded());
  assert(result.attempts == 3);
  assert(result.retry64Responses == 2);
  assert(attempts == 3);
  assert(delays == 2);
}

void testRetryExhaustion() {
  const std::array<AttemptResponse, 3> responses{{
      {TransportResult::kComplete, 64},
      {TransportResult::kComplete, 64},
      {TransportResult::kComplete, 64},
  }};
  size_t attempts = 0;
  size_t delays = 0;
  const Result result = runSequence(responses, attempts, delays);
  assert(!result.succeeded());
  assert(result.outcome == Outcome::kRetryExhausted);
  assert(result.attempts == 3);
  assert(result.retry64Responses == 3);
  assert(result.terminalStatus == 64);
  assert(attempts == 3);
  assert(delays == 2);
}

void testUnknownStatusIsTerminal() {
  const std::array<AttemptResponse, 2> responses{{
      {TransportResult::kComplete, 7},
      {TransportResult::kComplete, 0},
  }};
  size_t attempts = 0;
  size_t delays = 0;
  const Result result = runSequence(responses, attempts, delays);
  assert(!result.succeeded());
  assert(result.outcome == Outcome::kTerminalStatus);
  assert(result.attempts == 1);
  assert(result.terminalStatus == 7);
  assert(attempts == 1);
  assert(delays == 0);
}

void testTransportErrorIsTerminal() {
  const std::array<AttemptResponse, 2> responses{{
      {TransportResult::kWriteFailure, 0},
      {TransportResult::kComplete, 0},
  }};
  size_t attempts = 0;
  size_t delays = 0;
  const Result result = runSequence(responses, attempts, delays);
  assert(!result.succeeded());
  assert(result.outcome == Outcome::kTransportFailure);
  assert(result.attempts == 1);
  assert(result.terminalTransport == TransportResult::kWriteFailure);
  assert(attempts == 1);
  assert(delays == 0);
}

void testShortReadIsTerminalEvenAfterRetry() {
  const std::array<AttemptResponse, 3> responses{{
      {TransportResult::kComplete, 64},
      {TransportResult::kShortRead, 0},
      {TransportResult::kComplete, 0},
  }};
  size_t attempts = 0;
  size_t delays = 0;
  const Result result = runSequence(responses, attempts, delays);
  assert(!result.succeeded());
  assert(result.outcome == Outcome::kTransportFailure);
  assert(result.attempts == 2);
  assert(result.retry64Responses == 1);
  assert(result.terminalTransport == TransportResult::kShortRead);
  assert(attempts == 2);
  assert(delays == 1);
}

}  // namespace

int main() {
  static_assert(xvf3800::command_retry::kMaximumAttempts == 3,
                "Retry attempt count changed");
  static_assert(xvf3800::command_retry::kRetryDelayMs == 10,
                "Retry backoff changed");
  static_assert(xvf3800::command_retry::kServicerCommandRetry == 64,
                "SERVICER_COMMAND_RETRY changed");

  testImmediateSuccess();
  testOneRetryThenSuccess();
  testTwoRetriesThenSuccess();
  testRetryExhaustion();
  testUnknownStatusIsTerminal();
  testTransportErrorIsTerminal();
  testShortReadIsTerminalEvenAfterRetry();

  std::cout << "XVF complete-GET retry policy checks passed.\n";
  return 0;
}
