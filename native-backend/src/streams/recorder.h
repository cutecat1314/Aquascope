#ifndef AQUASCOPE_STREAMS_RECORDER_H
#define AQUASCOPE_STREAMS_RECORDER_H

#include <cstdint>
#include <map>
#include <string>
#include <vector>

namespace aquascope::streams {

struct StreamFrameRecord {
  uint64_t record_id = 0;
  uint32_t direction = 0;
  int64_t timestamp_ms = 0;
  std::string payload;
};

class StreamRecorder {
 public:
  bool Append(uint64_t record_id, uint32_t direction, int64_t timestamp_ms,
              const std::string& payload);
  std::vector<StreamFrameRecord> Frames(uint64_t record_id) const;
  std::size_t Count(uint64_t record_id) const;
  uint64_t TotalBytes(uint64_t record_id) const;

 private:
  std::map<uint64_t, std::vector<StreamFrameRecord>> frames_;
  std::map<uint64_t, int64_t> last_timestamp_;
};

}  // namespace aquascope::streams

#endif