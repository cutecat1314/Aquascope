#include "sse.h"

namespace aquascope::streams {
namespace {

void TrimCr(std::string* line) {
  if (!line->empty() && line->back() == '\r') {
    line->pop_back();
  }
}

}  // namespace

bool SseParser::Feed(const std::string& bytes, std::vector<SseEvent>* events,
                     std::string* error) {
  if (events == nullptr) {
    if (error != nullptr) *error = "sse_invalid_argument";
    return false;
  }
  if (failed_) {
    if (error != nullptr) *error = "sse_event_too_large";
    return false;
  }
  buffer_ += bytes;
  std::size_t start = 0;
  while (true) {
    const std::size_t end = buffer_.find_first_of("\r\n", start);
    if (end == std::string::npos) {
      break;
    }
    if (end - start > kMaxEventBytes) {
      failed_ = true;
      if (error != nullptr) *error = "sse_event_too_large";
      return false;
    }
    if (buffer_[end] == '\r' && end + 1 >= buffer_.size()) {
      break;
    }
    std::string line = buffer_.substr(start, end - start);
    TrimCr(&line);
    std::size_t consumed = end + 1;
    if (buffer_[end] == '\r' && buffer_[end + 1] == '\n') {
      consumed += 1;
    }
    start = consumed;
    if (line.empty()) {
      Dispatch(&pending_, events);
      continue;
    }
    if (!ProcessLine(line, &pending_)) {
      failed_ = true;
      if (error != nullptr) *error = "sse_event_too_large";
      return false;
    }
  }
  buffer_ = buffer_.substr(start);
  if (buffer_.size() > kMaxEventBytes) {
    failed_ = true;
    if (error != nullptr) *error = "sse_event_too_large";
    return false;
  }
  return true;
}

bool SseParser::ProcessLine(const std::string& line, SseEvent* event) {
  if (line.empty() || line[0] == ':') {
    return true;
  }
  const std::size_t colon = line.find(':');
  std::string field = colon == std::string::npos ? line : line.substr(0, colon);
  std::string value =
      colon == std::string::npos ? std::string() : line.substr(colon + 1);
  if (!value.empty() && value[0] == ' ') {
    value.erase(value.begin());
  }
  if (field == "data") {
    const std::size_t added = value.size() + (event->data.empty() ? 0 : 1);
    if (added > kMaxEventBytes ||
        event->data.size() > kMaxEventBytes - added) {
      return false;
    }
    if (!event->data.empty()) {
      event->data.push_back('\n');
    }
    event->data += value;
    has_pending_ = true;
  } else if (field == "event") {
    event->event = value;
    has_pending_ = true;
  } else if (field == "id") {
    event->id = value;
    has_pending_ = true;
  } else if (field == "retry") {
    try {
      event->retry_ms = std::stoi(value);
      event->has_retry = true;
      has_pending_ = true;
    } catch (...) {
    }
  }
  return true;
}

void SseParser::Dispatch(SseEvent* event, std::vector<SseEvent>* events) {
  if (has_pending_ || !event->data.empty() || !event->event.empty() ||
      !event->id.empty()) {
    events->push_back(*event);
  }
  *event = SseEvent();
  has_pending_ = false;
}

}  // namespace aquascope::streams