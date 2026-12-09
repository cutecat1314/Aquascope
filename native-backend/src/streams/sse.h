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
  void Feed(const std::string& bytes, std::vector<SseEvent>* events);

 private:
  void ProcessLine(const std::string& line, SseEvent* event);
  void Dispatch(SseEvent* event, std::vector<SseEvent>* events);

  std::string buffer_;
  SseEvent pending_;
  bool has_pending_ = false;
};

}  // namespace aquascope::streams

#endif