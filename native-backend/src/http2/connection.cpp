#include "connection.h"

#include <algorithm>

namespace aquascope::http2 {

H2Connection::H2Connection(bool server) : server_(server) {}

bool H2Connection::Receive(const std::string& bytes,
                           std::vector<H2Event>* events, std::string* error) {
  if (events == nullptr) {
    return false;
  }
  buffer_ += bytes;
  std::size_t consumed = 0;
  while (true) {
    Frame frame;
    const FrameParseStatus status =
        ParseFrame(buffer_, &consumed, &frame, error);
    if (status == FrameParseStatus::kNeedMore) {
      break;
    }
    if (status == FrameParseStatus::kInvalid) {
      return false;
    }
    buffer_ = buffer_.substr(consumed);
    consumed = 0;

    if (!pending_headers_.empty() &&
        frame.header.type != FrameType::kContinuation) {
      *error = "expected_continuation";
      return false;
    }
    if (frame.header.type == FrameType::kContinuation &&
        !pending_headers_.count(frame.header.stream_id)) {
      *error = "unexpected_continuation";
      return false;
    }
    if (frame.header.type == FrameType::kHeaders ||
        frame.header.type == FrameType::kContinuation) {
      std::string payload = frame.payload;
      if (frame.header.type == FrameType::kHeaders) {
        pending_end_[frame.header.stream_id] =
            (frame.header.flags & kFlagEndStream) != 0;
        std::size_t prefix = 0, padding = 0;
        if (frame.header.flags & kFlagPadded) {
          if (payload.empty()) {
            *error = "invalid_padding";
            return false;
          }
          padding = static_cast<unsigned char>(payload[0]);
          prefix = 1;
        }
        if (frame.header.flags & kFlagPriority) prefix += 5;
        if (prefix + padding > payload.size()) {
          *error = "invalid_header_padding_or_priority";
          return false;
        }
        payload = payload.substr(prefix, payload.size() - prefix - padding);
      }
      auto& pending = pending_headers_[frame.header.stream_id];
      pending += payload;
      if ((frame.header.flags & kFlagEndHeaders) == 0) {
        continue;
      }
      std::vector<HpackHeader> headers;
      if (!decoder_.Decode(pending, &headers, error)) {
        return false;
      }
      pending_headers_.erase(frame.header.stream_id);
      H2Event event;
      event.kind = H2EventKind::kHeaders;
      event.stream_id = frame.header.stream_id;
      event.headers = std::move(headers);
      event.end_stream = pending_end_[frame.header.stream_id];
      pending_end_.erase(frame.header.stream_id);
      events->push_back(std::move(event));
      if (event.end_stream) {
        streams_.erase(frame.header.stream_id);
      }
      continue;
    }

    if (frame.header.type == FrameType::kData) {
      H2Event event;
      event.kind = H2EventKind::kData;
      event.stream_id = frame.header.stream_id;
      event.flow_control_bytes = static_cast<uint32_t>(frame.payload.size());
      event.data = frame.payload;
      if (frame.header.flags & kFlagPadded) {
        if (event.data.empty()) {
          *error = "invalid_data_padding";
          return false;
        }
        std::size_t padding = static_cast<unsigned char>(event.data[0]);
        if (padding + 1 > event.data.size()) {
          *error = "invalid_data_padding";
          return false;
        }
        event.data = event.data.substr(1, event.data.size() - padding - 1);
      }
      event.end_stream = (frame.header.flags & kFlagEndStream) != 0;
      events->push_back(std::move(event));
      if (event.end_stream) {
        streams_.erase(frame.header.stream_id);
      }
      continue;
    }

    if (frame.header.type == FrameType::kSettings) {
      H2Event event;
      event.kind = H2EventKind::kSettings;
      event.settings = ParseSettings(frame.payload);
      event.ack = (frame.header.flags & kFlagAck) != 0;
      if (!event.ack && !event.settings.empty()) {
        for (const Setting& setting : event.settings) {
          if (setting.id == 4) {
            if (setting.value > 0x7fffffff) {
              *error = "invalid_initial_window";
              return false;
            }
            auto delta = static_cast<int64_t>(setting.value) - initial_window_;
            for (auto& stream : streams_) stream.second += delta;
            initial_window_ = setting.value;
          } else if (setting.id == 5) {
            if (setting.value < 16384 || setting.value > 16777215) {
              *error = "invalid_max_frame_size";
              return false;
            }
            max_frame_size_ = setting.value;
          }
        }
      }
      events->push_back(std::move(event));
      continue;
    }

    if (frame.header.type == FrameType::kWindowUpdate) {
      bool ok = false;
      const uint32_t increment = ParseWindowUpdate(frame.payload, &ok);
      if (!ok) {
        *error = "invalid_window_update";
        return false;
      }
      if (frame.header.stream_id == 0) {
        connection_window_ += increment;
        if (connection_window_ > 0x7fffffff) {
          *error = "connection_window_overflow";
          return false;
        }
      } else {
        if (!streams_.count(frame.header.stream_id))
          streams_[frame.header.stream_id] = initial_window_;
        streams_[frame.header.stream_id] += increment;
        if (streams_[frame.header.stream_id] > 0x7fffffff) {
          *error = "stream_window_overflow";
          return false;
        }
      }
      H2Event event;
      event.kind = H2EventKind::kWindowUpdate;
      event.stream_id = frame.header.stream_id;
      events->push_back(std::move(event));
      continue;
    }

    if (frame.header.type == FrameType::kRstStream) {
      streams_.erase(frame.header.stream_id);
      pending_headers_.erase(frame.header.stream_id);
      H2Event event;
      event.kind = H2EventKind::kRstStream;
      event.stream_id = frame.header.stream_id;
      if (frame.payload.size() >= 4) {
        event.error_code = static_cast<uint32_t>(
            (static_cast<uint8_t>(frame.payload[0]) << 24) |
            (static_cast<uint8_t>(frame.payload[1]) << 16) |
            (static_cast<uint8_t>(frame.payload[2]) << 8) |
            static_cast<uint8_t>(frame.payload[3]));
      }
      events->push_back(std::move(event));
      continue;
    }

    if (frame.header.type == FrameType::kGoAway) {
      goaway_ = true;
      const GoAway parsed = ParseGoAway(frame.payload);
      H2Event event;
      event.kind = H2EventKind::kGoAway;
      event.stream_id = parsed.last_stream_id;
      event.error_code = parsed.error_code;
      events->push_back(std::move(event));
      continue;
    }

    if (frame.header.type == FrameType::kPing) {
      H2Event event;
      event.kind = H2EventKind::kPing;
      event.ack = (frame.header.flags & kFlagAck) != 0;
      event.data = frame.payload;
      events->push_back(std::move(event));
      continue;
    }
  }
  return true;
}

std::string H2Connection::SendHeaders(uint32_t stream_id,
                                      const std::vector<HpackHeader>& headers,
                                      bool end_stream) {
  auto encoded = encoder_.Encode(headers, false);
  if (!streams_.count(stream_id)) streams_[stream_id] = initial_window_;
  std::string wire;
  std::size_t offset = 0;
  do {
    Frame frame;
    frame.header.type =
        offset == 0 ? FrameType::kHeaders : FrameType::kContinuation;
    frame.header.stream_id = stream_id;
    frame.header.flags = offset == 0 && end_stream ? kFlagEndStream : 0;
    auto count =
        std::min<std::size_t>(max_frame_size_, encoded.size() - offset);
    if (offset + count == encoded.size()) frame.header.flags |= kFlagEndHeaders;
    frame.payload = encoded.substr(offset, count);
    wire += SerializeFrame(frame);
    offset += count;
  } while (offset < encoded.size());
  return wire;
}

std::string H2Connection::SendData(uint32_t stream_id, const std::string& data,
                                   bool end_stream) {
  auto window = SendWindow(stream_id);
  if (!window && !data.empty()) return {};
  auto count = std::min<std::size_t>(data.size(), window);
  if (!streams_.count(stream_id)) streams_[stream_id] = initial_window_;
  std::string wire;
  std::size_t offset = 0;
  do {
    Frame frame;
    frame.header.type = FrameType::kData;
    frame.header.stream_id = stream_id;
    auto size = std::min<std::size_t>(max_frame_size_, count - offset);
    frame.header.flags =
        end_stream && count == data.size() && offset + size == count
            ? kFlagEndStream
            : 0;
    frame.payload = data.substr(offset, size);
    wire += SerializeFrame(frame);
    offset += size;
  } while (offset < count);
  connection_window_ -= count;
  streams_[stream_id] -= count;
  return wire;
}

std::string H2Connection::SendSettingsAck() {
  return SerializeSettings({}, true);
}

std::string H2Connection::SendRst(uint32_t stream_id, uint32_t error_code) {
  Frame frame;
  frame.header.type = FrameType::kRstStream;
  frame.header.stream_id = stream_id;
  frame.payload.push_back(static_cast<char>((error_code >> 24) & 0xff));
  frame.payload.push_back(static_cast<char>((error_code >> 16) & 0xff));
  frame.payload.push_back(static_cast<char>((error_code >> 8) & 0xff));
  frame.payload.push_back(static_cast<char>(error_code & 0xff));
  streams_.erase(stream_id);
  return SerializeFrame(frame);
}

std::string H2Connection::SendGoAway(uint32_t last_stream_id,
                                     uint32_t error_code) {
  GoAway goaway;
  goaway.last_stream_id = last_stream_id;
  goaway.error_code = error_code;
  goaway_ = true;
  return SerializeGoAway(goaway);
}

std::string H2Connection::SendWindowUpdate(uint32_t stream_id,
                                           uint32_t increment) {
  Frame frame;
  frame.header.type = FrameType::kWindowUpdate;
  frame.header.stream_id = stream_id;
  frame.payload.push_back(static_cast<char>((increment >> 24) & 0x7f));
  frame.payload.push_back(static_cast<char>((increment >> 16) & 0xff));
  frame.payload.push_back(static_cast<char>((increment >> 8) & 0xff));
  frame.payload.push_back(static_cast<char>(increment & 0xff));
  // This grants the peer receive credit; it cannot enlarge our send credit.
  return SerializeFrame(frame);
}

uint32_t H2Connection::SendWindow(uint32_t stream_id) const {
  auto stream_window =
      streams_.count(stream_id) ? streams_.at(stream_id) : initial_window_;
  return static_cast<uint32_t>(
      std::max<int64_t>(0, std::min(connection_window_, stream_window)));
}

}  // namespace aquascope::http2
