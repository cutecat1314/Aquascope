#include "ws.h"

#include "sha1.h"

#include <algorithm>
#include <cctype>
#include <chrono>

namespace aquascope::streams {
namespace {

std::string Lower(std::string value) {
  std::transform(value.begin(), value.end(), value.begin(),
                 [](unsigned char ch) { return static_cast<char>(std::tolower(ch)); });
  return value;
}

bool Contains(const std::string& value, const std::string& needle) {
  return Lower(value).find(Lower(needle)) != std::string::npos;
}

std::string Base64Encode(const std::string& input) {
  static const char* kAlphabet =
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string out;
  std::size_t index = 0;
  while (index + 2 < input.size()) {
    const uint32_t chunk =
        (static_cast<uint8_t>(input[index]) << 16) |
        (static_cast<uint8_t>(input[index + 1]) << 8) |
        static_cast<uint8_t>(input[index + 2]);
    out.push_back(kAlphabet[(chunk >> 18) & 0x3f]);
    out.push_back(kAlphabet[(chunk >> 12) & 0x3f]);
    out.push_back(kAlphabet[(chunk >> 6) & 0x3f]);
    out.push_back(kAlphabet[chunk & 0x3f]);
    index += 3;
  }
  const std::size_t remaining = input.size() - index;
  if (remaining == 1) {
    const uint32_t chunk = static_cast<uint8_t>(input[index]) << 16;
    out.push_back(kAlphabet[(chunk >> 18) & 0x3f]);
    out.push_back(kAlphabet[(chunk >> 12) & 0x3f]);
    out += "==";
  } else if (remaining == 2) {
    const uint32_t chunk = (static_cast<uint8_t>(input[index]) << 16) |
                           (static_cast<uint8_t>(input[index + 1]) << 8);
    out.push_back(kAlphabet[(chunk >> 18) & 0x3f]);
    out.push_back(kAlphabet[(chunk >> 12) & 0x3f]);
    out.push_back(kAlphabet[(chunk >> 6) & 0x3f]);
    out.push_back('=');
  }
  return out;
}

int64_t NowMillis() {
  return static_cast<int64_t>(
      std::chrono::duration_cast<std::chrono::milliseconds>(
          std::chrono::system_clock::now().time_since_epoch())
          .count());
}

}  // namespace

WsHandshakeResult WsHandshake(
    const std::vector<aquascope::http1::Header>& headers) {
  WsHandshakeResult result;
  std::string key;
  std::string version;
  bool upgrade = false;
  bool connection = false;
  for (const auto& header : headers) {
    const std::string name = Lower(header.name);
    if (name == "upgrade") {
      upgrade = Contains(header.value, "websocket");
    } else if (name == "connection") {
      connection = Contains(header.value, "upgrade");
    } else if (name == "sec-websocket-key") {
      key = header.value;
    } else if (name == "sec-websocket-version") {
      version = header.value;
    }
  }
  if (!upgrade || !connection) {
    result.error = "missing_upgrade";
    return result;
  }
  if (key.empty()) {
    result.error = "missing_key";
    return result;
  }
  if (version != "13") {
    result.error = "unsupported_version";
    return result;
  }
  const std::string guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
  result.accept_key = Base64Encode(Sha1Raw(key + guid));
  result.ok = true;
  return result;
}

std::string WsHandshakeResponse(const std::string& accept_key) {
  return "HTTP/1.1 101 Switching Protocols\r\n"
         "Upgrade: websocket\r\n"
         "Connection: Upgrade\r\n"
         "Sec-WebSocket-Accept: " +
         accept_key + "\r\n\r\n";
}

WsParseStatus WsParser::Feed(const std::string& bytes,
                             std::vector<WsFrame>* frames,
                             std::string* error) {
  if (frames == nullptr) {
    return WsParseStatus::kInvalid;
  }
  buffer_ += bytes;
  std::size_t offset = 0;
  while (true) {
    if (buffer_.size() - offset < 2) {
      break;
    }
    const uint8_t first = static_cast<uint8_t>(buffer_[offset]);
    const uint8_t second = static_cast<uint8_t>(buffer_[offset + 1]);
    const bool fin = (first & 0x80) != 0;
    const uint8_t opcode_value = first & 0x0f;
    const bool masked = (second & 0x80) != 0;
    uint64_t length = second & 0x7f;
    std::size_t header_size = 2;
    if (length == 126) {
      if (buffer_.size() - offset < 4) {
        break;
      }
      length = (static_cast<uint8_t>(buffer_[offset + 2]) << 8) |
               static_cast<uint8_t>(buffer_[offset + 3]);
      header_size = 4;
    } else if (length == 127) {
      if (buffer_.size() - offset < 10) {
        break;
      }
      length = 0;
      for (int index = 0; index < 8; ++index) {
        length = (length << 8) |
                 static_cast<uint8_t>(buffer_[offset + 2 + index]);
      }
      header_size = 10;
    }
    if (length > (1ull << 31)) {
      *error = "ws_frame_too_large";
      return WsParseStatus::kInvalid;
    }
    if (opcode_value > 2 && opcode_value < 8) {
      *error = "ws_reserved_opcode";
      return WsParseStatus::kInvalid;
    }
    if (opcode_value >= 8) {
      if (!fin || length > 125) {
        *error = "ws_invalid_control_frame";
        return WsParseStatus::kInvalid;
      }
    }
    const std::size_t mask_size = masked ? 4 : 0;
    const std::size_t total = header_size + mask_size +
                              static_cast<std::size_t>(length);
    if (buffer_.size() - offset < total) {
      break;
    }
    WsFrame frame;
    frame.fin = fin;
    frame.opcode = static_cast<WsOpcode>(opcode_value);
    frame.masked = masked;
    frame.payload_size = length;
    frame.timestamp_ms = NowMillis();
    frame.raw = buffer_.substr(offset, total);
    std::string payload = buffer_.substr(offset + header_size + mask_size,
                                          static_cast<std::size_t>(length));
    if (masked) {
      const char* mask = buffer_.data() + offset + header_size;
      for (std::size_t index = 0; index < payload.size(); ++index) {
        payload[index] = static_cast<char>(
            static_cast<uint8_t>(payload[index]) ^
            static_cast<uint8_t>(mask[index % 4]));
      }
    }
    frame.payload = std::move(payload);
    frames->push_back(std::move(frame));
    offset += total;
  }
  buffer_ = buffer_.substr(offset);
  return WsParseStatus::kOk;
}

void WsMessageAssembler::Reset() {
  active_ = false;
  payload_.clear();
  fragments_ = 0;
  first_ms_ = 0;
  last_ms_ = 0;
}

bool WsMessageAssembler::Add(const WsFrame& frame, WsMessage* message,
                             std::string* error) {
  if ((static_cast<uint8_t>(frame.opcode) >= 8) || message == nullptr) {
    return false;
  }
  if (frame.opcode == WsOpcode::kContinuation) {
    if (!active_) {
      *error = "unexpected_continuation";
      return false;
    }
    payload_ += frame.payload;
    ++fragments_;
    last_ms_ = frame.timestamp_ms;
  } else {
    if (active_) {
      *error = "message_already_open";
      return false;
    }
    active_ = true;
    opcode_ = frame.opcode;
    payload_ = frame.payload;
    fragments_ = 1;
    first_ms_ = frame.timestamp_ms;
    last_ms_ = frame.timestamp_ms;
  }
  if (!frame.fin) {
    return false;
  }
  message->opcode = opcode_;
  message->payload = payload_;
  message->first_timestamp_ms = first_ms_;
  message->last_timestamp_ms = last_ms_;
  message->fragments = fragments_;
  Reset();
  return true;
}

}  // namespace aquascope::streams