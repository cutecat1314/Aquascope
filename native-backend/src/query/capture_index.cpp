#include "capture_index.h"

#include "../storage/json_value.h"

#include <algorithm>

namespace aquascope::query {
namespace {

void CopySummary(const RecordSummary& source, RecordSummary* out) {
  *out = source;
}

}  // namespace

CaptureIndex::CaptureIndex(capture::BodyStore* body_store)
    : body_store_(body_store) {}

QueryStatus CaptureIndex::Add(RecordSummary summary) {
  if (summary.record_id == 0) {
    return QueryStatus::kInvalidArgument;
  }
  std::lock_guard<std::mutex> guard(mutex_);
  if (records_.count(summary.record_id) != 0) {
    return QueryStatus::kDuplicate;
  }
  order_.push_back(summary.record_id);
  records_[summary.record_id] = std::move(summary);
  return QueryStatus::kOk;
}

QueryStatus CaptureIndex::Update(uint64_t record_id, int status,
                                 uint64_t request_bytes,
                                 uint64_t response_bytes) {
  std::lock_guard<std::mutex> guard(mutex_);
  auto it = records_.find(record_id);
  if (it == records_.end()) {
    return QueryStatus::kNotFound;
  }
  if (it->second.released) {
    return QueryStatus::kReleased;
  }
  it->second.status = status;
  it->second.request_bytes = request_bytes;
  it->second.response_bytes = response_bytes;
  return QueryStatus::kOk;
}

QueryStatus CaptureIndex::UpdateIdentity(uint64_t id,const std::string& method,const std::string& url,const std::string& protocol){
  std::lock_guard<std::mutex> lock(mutex_);auto it=records_.find(id);if(it==records_.end())return QueryStatus::kNotFound;
  it->second.method=method;it->second.url=url;it->second.protocol=protocol;return QueryStatus::kOk;
}
QueryStatus CaptureIndex::UpdateDetails(uint64_t id, const std::string& reason,
    const std::vector<http1::Header>& request, const std::vector<http1::Header>& response) {
  std::lock_guard<std::mutex> guard(mutex_);
  auto it=records_.find(id); if(it==records_.end()) return QueryStatus::kNotFound;
  it->second.reason=reason;it->second.request_headers=request;it->second.response_headers=response;
  return QueryStatus::kOk;
}

QueryStatus CaptureIndex::Find(uint64_t record_id, RecordSummary* out) const {
  if (out == nullptr) {
    return QueryStatus::kInvalidArgument;
  }
  std::lock_guard<std::mutex> guard(mutex_);
  auto it = records_.find(record_id);
  if (it == records_.end()) {
    return QueryStatus::kNotFound;
  }
  if (it->second.released) {
    return QueryStatus::kReleased;
  }
  CopySummary(it->second, out);
  return QueryStatus::kOk;
}

QueryStatus CaptureIndex::Summary(uint32_t limit, QueryPage* out) const {
  if (out == nullptr) {
    return QueryStatus::kInvalidArgument;
  }
  std::lock_guard<std::mutex> guard(mutex_);
  out->items.clear();
  out->total = static_cast<uint32_t>(order_.size());
  const std::size_t wanted =
      std::min<std::size_t>(limit == 0 ? kSummaryWindow : limit,
                            std::min<std::size_t>(kSummaryWindow, order_.size()));
  for (std::size_t index = 0; index < wanted; ++index) {
    const uint64_t id = order_[order_.size() - 1 - index];
    auto it = records_.find(id);
    if (it != records_.end()) {
      out->items.push_back(it->second);
    }
  }
  out->next_offset = static_cast<uint32_t>(out->items.size());
  out->has_more = order_.size() > out->items.size();
  return QueryStatus::kOk;
}

QueryStatus CaptureIndex::Query(uint32_t offset, uint32_t limit,
                                QueryPage* out) const {
  if (out == nullptr) {
    return QueryStatus::kInvalidArgument;
  }
  std::lock_guard<std::mutex> guard(mutex_);
  out->items.clear();
  out->total = static_cast<uint32_t>(order_.size());
  if (offset > order_.size()) {
    return QueryStatus::kInvalidOffset;
  }
  const std::size_t wanted = std::min<std::size_t>(
      limit == 0 ? kHeaderPageSize : limit, order_.size() - offset);
  for (std::size_t index = 0; index < wanted; ++index) {
    const uint64_t id = order_[order_.size() - 1 - offset - index];
    auto it = records_.find(id);
    if (it != records_.end()) {
      out->items.push_back(it->second);
    }
  }
  out->next_offset = offset + static_cast<uint32_t>(out->items.size());
  out->has_more = out->next_offset < out->total;
  return QueryStatus::kOk;
}

QueryStatus CaptureIndex::Release(uint64_t record_id) {
  std::lock_guard<std::mutex> guard(mutex_);
  auto it = records_.find(record_id);
  if (it == records_.end()) {
    return QueryStatus::kNotFound;
  }
  it->second.released = true;
  frames_.erase(record_id);
  return QueryStatus::kOk;
}

void CaptureIndex::Clear() {
  std::lock_guard<std::mutex> guard(mutex_);
  order_.clear();
  records_.clear();
  frames_.clear();
}

QueryStatus CaptureIndex::AppendFrame(uint64_t record_id,
                                      const std::string& frame) {
  std::lock_guard<std::mutex> guard(mutex_);
  auto it = records_.find(record_id);
  if (it == records_.end()) {
    return QueryStatus::kNotFound;
  }
  if (it->second.released) {
    return QueryStatus::kReleased;
  }
  frames_[record_id].push_back(frame);
  return QueryStatus::kOk;
}

QueryStatus CaptureIndex::FramePage(uint64_t record_id, uint32_t start,
                                    uint32_t count,
                                    std::vector<std::string>* frames) const {
  if (frames == nullptr) {
    return QueryStatus::kInvalidArgument;
  }
  std::lock_guard<std::mutex> guard(mutex_);
  auto record = records_.find(record_id);
  if (record == records_.end()) {
    return QueryStatus::kNotFound;
  }
  if (record->second.released) {
    return QueryStatus::kReleased;
  }
  auto it = frames_.find(record_id);
  if (it == frames_.end()) {
    frames->clear();
    return QueryStatus::kOk;
  }
  if (start >= it->second.size()) {
    return QueryStatus::kInvalidOffset;
  }
  const std::size_t wanted = std::min<std::size_t>(
      count == 0 ? kFramePageSize : count, it->second.size() - start);
  frames->assign(it->second.begin() + start,
                 it->second.begin() + start + static_cast<std::ptrdiff_t>(wanted));
  return QueryStatus::kOk;
}

QueryStatus CaptureIndex::FrameCount(uint64_t record_id, uint32_t* out) const {
  std::lock_guard<std::mutex> guard(mutex_);
  auto found = records_.find(record_id);
  if (found == records_.end()) {
    return QueryStatus::kNotFound;
  }
  if (found->second.released) {
    return QueryStatus::kReleased;
  }
  if (out != nullptr) {
    *out = static_cast<uint32_t>(frames_.count(record_id) == 0
                                     ? 0
                                     : frames_.at(record_id).size());
  }
  return QueryStatus::kOk;
}

QueryStatus CaptureIndex::BodyPage(uint64_t record_id, uint32_t direction,
                                   uint64_t offset, uint32_t length,
                                   std::string* data) const {
  if (data == nullptr || body_store_ == nullptr) {
    return QueryStatus::kInvalidArgument;
  }
  std::lock_guard<std::mutex> guard(mutex_);
  auto it = records_.find(record_id);
  if (it == records_.end()) {
    return QueryStatus::kNotFound;
  }
  if (it->second.released) {
    return QueryStatus::kReleased;
  }
  const uint64_t body_id =
      direction == 0 ? it->second.request_body_id : it->second.response_body_id;
  if (body_id == 0) {
    return QueryStatus::kNotFound;
  }
  if (length > 4u * 1024u * 1024u) {
    return QueryStatus::kInvalidOffset;
  }
  capture::BodyMeta meta;
  if (body_store_->Meta(body_id, &meta) != capture::BodyStatus::kOk) {
    return QueryStatus::kNotFound;
  }
  if (offset > meta.total_bytes) {
    return QueryStatus::kInvalidOffset;
  }
  uint64_t wanted = length == 0 ? kBodyPageBytes : length;
  const uint64_t remaining = meta.total_bytes - offset;
  if (wanted > remaining) {
    wanted = remaining;
  }
  if (wanted == 0) {
    data->clear();
    return QueryStatus::kOk;
  }
  const capture::BodyStatus status =
      body_store_->Read(body_id, offset, static_cast<std::size_t>(wanted), data);
  if (status == capture::BodyStatus::kRangeError) {
    return QueryStatus::kInvalidOffset;
  }
  return status == capture::BodyStatus::kOk ? QueryStatus::kOk
                                            : QueryStatus::kNotFound;
}

std::string CaptureIndex::SummaryJson(const RecordSummary& summary) const {
  json::Value root = json::Value::Object();
  root.Set("requestId",
           json::Value::Integer(static_cast<int64_t>(summary.record_id)));
  root.Set("method", json::Value::String(summary.method));
  root.Set("url", json::Value::String(summary.url));
  root.Set("status",
           json::Value::Integer(static_cast<int64_t>(summary.status)));
  root.Set("requestBytes", json::Value::Integer(
                               static_cast<int64_t>(summary.request_bytes)));
  root.Set("responseBytes", json::Value::Integer(
                                static_cast<int64_t>(summary.response_bytes)));
  root.Set("epoch",
           json::Value::Integer(static_cast<int64_t>(summary.epoch)));
  root.Set("sequence",
           json::Value::Integer(static_cast<int64_t>(summary.sequence)));
  root.Set("appliedVersion",
           json::Value::Integer(
               static_cast<int64_t>(summary.applied_version)));
  return json::Serialize(root);
}

binding::BridgeEvent CaptureIndex::SnapshotEvent(uint64_t record_id) const {
  binding::BridgeEvent event;
  event.kind = binding::EventKind::kSnapshot;
  event.request_id = record_id;
  RecordSummary summary;
  if (Find(record_id, &summary) == QueryStatus::kOk) {
    event.epoch = summary.epoch;
    event.applied_version = summary.applied_version;
    event.payload = SummaryJson(summary);
  }
  return event;
}

std::size_t CaptureIndex::Total() const {
  std::lock_guard<std::mutex> guard(mutex_);
  return records_.size();
}

const char* QueryStatusString(QueryStatus status) {
  switch (status) {
    case QueryStatus::kOk:
      return "ok";
    case QueryStatus::kNotFound:
      return "not_found";
    case QueryStatus::kReleased:
      return "released";
    case QueryStatus::kInvalidOffset:
      return "invalid_offset";
    case QueryStatus::kDuplicate:
      return "duplicate";
    case QueryStatus::kInvalidArgument:
      return "invalid_argument";
    default:
      return "unknown";
  }
}

}  // namespace aquascope::query
