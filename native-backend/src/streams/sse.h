#ifndef AQUASCOPE_STREAMS_SSE_H
#define AQUASCOPE_STREAMS_SSE_H

#include <cstdint>
#include <string>
#include <vector>

namespace aquascope::streams {

struct SseEvent {
  std::string id;
  std::string event;
  std::string data;
  int retry_ms = 0;
  bool has_retry = false;
};

class SseParser {
 public:
  static constexpr std::size_t kMaxEventBytes = 1024 * 1024;

  // False means the bounded event/line ceiling was exceeded. Already emitted
  // events remain valid; the caller must stop feeding this stream.
  bool Feed(const std::string& bytes, std::vector<SseEvent>* events,
            std::string* error = nullptr);

 private:
  bool ProcessLine(const std::string& line, SseEvent* event);
  void Dispatch(SseEvent* event, std::vector<SseEvent>* events);

  std::string buffer_;
  SseEvent pending_;
  bool has_pending_ = false;
  bool failed_ = false;
};

}  // namespace aquascope::streams

#endif