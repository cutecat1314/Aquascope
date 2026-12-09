#include "recorder.h"

namespace aquascope::streams {

bool StreamRecorder::Append(uint64_t record_id, uint32_t direction,
                            int64_t timestamp_ms, const std::string& payload) {
  if (record_id == 0 || direction > 1) {
    return false;
  }
  StreamFrameRecord record;
  record.record_id = record_id;
  record.direction = direction;
  record.timestamp_ms = timestamp_ms;
  auto it = last_timestamp_.find(record_id);
  if (it != last_timestamp_.end() && record.timestamp_ms <= it->second) {
    record.timestamp_ms = it->second + 1;
  }
  last_timestamp_[record_id] = record.timestamp_ms;
  record.payload = payload;
  frames_[record_id].push_back(std::move(record));
  return true;
}

std::vector<StreamFrameRecord> StreamRecorder::Frames(
    uint64_t record_id) const {
  auto it = frames_.find(record_id);
  if (it == frames_.end()) {
    return {};
  }
  return it->second;
}

std::size_t StreamRecorder::Count(uint64_t record_id) const {
  auto it = frames_.find(record_id);
  return it == frames_.end() ? 0 : it->second.size();
}

uint64_t StreamRecorder::TotalBytes(uint64_t record_id) const {
  auto it = frames_.find(record_id);
  if (it == frames_.end()) {
    return 0;
  }
  uint64_t total = 0;
  for (const auto& frame : it->second) {
    total += frame.payload.size();
  }
  return total;
}

}  // namespace aquascope::streams