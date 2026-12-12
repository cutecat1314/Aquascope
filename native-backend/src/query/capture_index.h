#ifndef AQUASCOPE_QUERY_CAPTURE_INDEX_H
#define AQUASCOPE_QUERY_CAPTURE_INDEX_H

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <functional>
#include <map>
#include <mutex>
#include <string>
#include <vector>

#include "../binding/event_bridge.h"
#include "../capture/body_store.h"
#include "../http1/parser.h"

namespace aquascope::query {

constexpr uint32_t kHeaderPageSize = 32;
constexpr uint32_t kBodyPageBytes = 4096;
constexpr uint32_t kFramePageSize = 50;
constexpr std::size_t kSummaryWindow = 200;
// Stream-frame previews are an in-memory index, not the authoritative body
// log. Bound them so a long SSE/WebSocket session cannot retain every 4 KiB
// preview forever. The body store still receives every chunk.
constexpr std::size_t kMaxRetainedFramesPerRecord = 2000;

struct RecordSummary {
  uint64_t record_id = 0;
  uint64_t request_body_id = 0;
  uint64_t response_body_id = 0;
  std::string method;
  std::string url;
  std::string protocol = "HTTP/1.1";
  std::string reason;
  std::vector<http1::Header> request_headers;
  std::vector<http1::Header> response_headers;
  int status = 0;
  int64_t started_ms = 0;
  uint64_t request_bytes = 0;
  uint64_t response_bytes = 0;
  uint32_t epoch = 0;
  uint32_t sequence = 0;
  uint64_t applied_version = 0;
  bool released = false;
};

enum class QueryStatus {
  kOk = 0,
  kNotFound = 1,
  kReleased = 2,
  kInvalidOffset = 3,
  kDuplicate = 4,
  kInvalidArgument = 5,
};

struct QueryPage {
  std::vector<RecordSummary> items;
  uint32_t total = 0;
  uint32_t next_offset = 0;
  bool has_more = false;
};

class CaptureIndex {
 public:
  explicit CaptureIndex(capture::BodyStore* body_store = nullptr);

  QueryStatus Add(RecordSummary summary);
  QueryStatus Update(uint64_t record_id, int status, uint64_t request_bytes,
                     uint64_t response_bytes);
  QueryStatus UpdateIdentity(uint64_t id, const std::string& method, const std::string& url, const std::string& protocol);
  QueryStatus UpdateDetails(uint64_t record_id, const std::string& reason,
      const std::vector<http1::Header>& request_headers,
      const std::vector<http1::Header>& response_headers);
  QueryStatus Find(uint64_t record_id, RecordSummary* out,
                   bool include_released = false) const;
  std::vector<uint64_t> SnapshotIds() const;
  QueryStatus Summary(uint32_t limit, QueryPage* out) const;
  QueryStatus Query(uint32_t offset, uint32_t limit, QueryPage* out) const;
  QueryStatus Release(uint64_t record_id);
  void Clear();

  QueryStatus AppendFrame(uint64_t record_id, const std::string& frame);
  QueryStatus FramePage(uint64_t record_id, uint32_t start, uint32_t count,
                        std::vector<std::string>* frames) const;
  QueryStatus FrameCount(uint64_t record_id, uint32_t* out) const;
  QueryStatus BodyPage(uint64_t record_id, uint32_t direction, uint64_t offset,
                       uint32_t length, std::string* data) const;

  binding::BridgeEvent SnapshotEvent(uint64_t record_id) const;
  std::size_t Total() const;
  uint64_t revision() const { return revision_.load(std::memory_order_acquire); }
  uint64_t clear_generation() const {
    return clear_generation_.load(std::memory_order_acquire);
  }
  void set_body_io_gate_for_test(std::function<void()> gate) const {
    body_io_gate_for_test_ = std::move(gate);
  }

 private:
  std::string SummaryJson(const RecordSummary& summary) const;

  mutable std::mutex mutex_;
  std::atomic<uint64_t> revision_{0};
  std::atomic<uint64_t> clear_generation_{0};
  capture::BodyStore* body_store_ = nullptr;
  mutable std::function<void()> body_io_gate_for_test_;
  std::deque<uint64_t> order_;
  std::map<uint64_t, RecordSummary> records_;
  std::map<uint64_t, std::vector<std::string>> frames_;
  std::map<uint64_t, bool> frames_capped_;
};

const char* QueryStatusString(QueryStatus status);

}  // namespace aquascope::query

#endif
