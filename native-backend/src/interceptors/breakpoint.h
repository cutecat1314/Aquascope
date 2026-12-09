#ifndef AQUASCOPE_INTERCEPTORS_BREAKPOINT_H
#define AQUASCOPE_INTERCEPTORS_BREAKPOINT_H

#include <condition_variable>
#include <cstdint>
#include <map>
#include <mutex>
#include <string>
#include <vector>

#include "../http1/parser.h"

namespace aquascope::interceptors {

enum class PausePhase : uint32_t { kRequest = 0, kResponse = 1 };

struct PauseKey {
  uint64_t request_id = 0;
  PausePhase phase = PausePhase::kRequest;
  uint32_t epoch = 0;
  uint32_t pause_id = 0;

  std::string Serialize() const;
};

enum class DecisionKind { kResume = 0, kDrop = 1, kTimeout = 2, kClosed = 3 };

enum class BodyEditKind { kOriginal = 0, kText = 1, kBase64 = 2, kFileRef = 3 };

struct BodyEdit {
  BodyEditKind kind = BodyEditKind::kOriginal;
  std::string value;
};

struct Decision {
  DecisionKind kind = DecisionKind::kResume;
  std::string method;
  std::string uri;
  std::string protocol;
  int status = 0;
  std::string reason;
  std::vector<aquascope::http1::Header> headers;
  BodyEdit body;
  bool preserve_original_body = false;
};

enum class PauseStatus {
  kOk = 0,
  kDisabled = 1,
  kQueueFull = 2,
  kNotFound = 3,
  kAlreadyDecided = 4,
  kExpired = 5,
  kInvalidEdit = 6,
  kStopped = 7,
};

struct PauseEntry {
  PauseKey key;
  std::string request_head;
  std::string response_head;
  std::string original_body;
  std::string content_encoding;
  int64_t deadline_ms = 0;
};

class BreakpointQueue {
 public:
  BreakpointQueue(std::size_t max_items = 200,
                  std::size_t max_bytes = 4u * 1024u * 1024u,
                  uint32_t wait_budget_ms = 5000);

  void SetEnabled(bool enabled);
  bool enabled() const;

  PauseStatus Pause(PauseEntry entry);
  PauseStatus Decide(const PauseKey& key, Decision decision,
                     std::string* error);
  PauseStatus Wait(const PauseKey& key, uint32_t timeout_ms, Decision* out);
  PauseStatus Inspect(const PauseKey& key, PauseEntry* out) const;
  void StopCapture();
  void Restart();
  void Release(const PauseKey& key);
  std::vector<PauseEntry> Pending() const;

  std::size_t Count() const;
  std::size_t Bytes() const;

 private:
  struct Stored {
    PauseEntry entry;
    bool decided = false;
    bool expired = false;
    Decision decision;
  };

  mutable std::mutex mutex_;
  std::condition_variable ready_;
  std::map<std::string, Stored> entries_;
  std::size_t max_items_ = 200;
  std::size_t max_bytes_ = 4u * 1024u * 1024u;
  uint32_t wait_budget_ms_ = 5000;
  std::size_t bytes_ = 0;
  bool enabled_ = true;
  bool stopped_ = false;
};

const char* PauseStatusString(PauseStatus status);
bool ValidateDecision(const Decision& decision, PauseEntry* entry,
                      std::string* error);

}  // namespace aquascope::interceptors

#endif
