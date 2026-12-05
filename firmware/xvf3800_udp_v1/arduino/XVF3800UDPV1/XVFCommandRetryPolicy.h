#pragma once

#include <stdint.h>

namespace xvf3800::command_retry {

constexpr uint8_t kControlSuccess = 0;
constexpr uint8_t kServicerCommandRetry = 64;
constexpr uint8_t kMaximumAttempts = 3;
constexpr uint32_t kRetryDelayMs = 10;

enum class TransportResult : uint8_t {
  kComplete,
  kWriteFailure,
  kShortRead,
};

struct AttemptResponse {
  TransportResult transport;
  uint8_t status;
};

enum class Outcome : uint8_t {
  kSuccess,
  kRetryExhausted,
  kTransportFailure,
  kTerminalStatus,
};

struct Result {
  Outcome outcome = Outcome::kTransportFailure;
  uint8_t attempts = 0;
  uint8_t retry64Responses = 0;
  TransportResult terminalTransport = TransportResult::kComplete;
  uint8_t terminalStatus = 0;

  bool succeeded() const { return outcome == Outcome::kSuccess; }
};

// attemptFullGet must perform one complete resource/command/length GET
// transaction. A SERVICER_COMMAND_RETRY response invokes it again from the
// beginning; only the delay callback runs between attempts.
template <typename AttemptFullGet, typename Delay>
Result runFullGetWithRetry(AttemptFullGet attemptFullGet, Delay delay) {
  Result result{};

  for (uint8_t attempt = 1; attempt <= kMaximumAttempts; ++attempt) {
    const AttemptResponse response = attemptFullGet();
    result.attempts = attempt;
    result.terminalTransport = response.transport;
    result.terminalStatus = response.status;

    if (response.transport != TransportResult::kComplete) {
      result.outcome = Outcome::kTransportFailure;
      return result;
    }

    if (response.status == kControlSuccess) {
      result.outcome = Outcome::kSuccess;
      return result;
    }

    if (response.status != kServicerCommandRetry) {
      result.outcome = Outcome::kTerminalStatus;
      return result;
    }

    ++result.retry64Responses;
    if (attempt == kMaximumAttempts) {
      result.outcome = Outcome::kRetryExhausted;
      return result;
    }

    delay(kRetryDelayMs);
  }

  return result;
}

}  // namespace xvf3800::command_retry
