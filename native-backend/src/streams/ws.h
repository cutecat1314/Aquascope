#ifndef AQUASCOPE_STREAMS_WS_H
#define AQUASCOPE_STREAMS_WS_H

#include <cstdint>
#include <string>
#include <vector>

#include "../http1/parser.h"

namespace aquascope::streams {

enum class WsOpcode : uint8_t {
  kContinuation = 0,
  kText = 1,
  kBinary = 2,
  kClose = 8,
  kPing = 9,
  kPong = 10,
};

struct WsFrame {
  bool fin = false;
  WsOpcode opcode = WsOpcode::kText;
  bool masked = false;
  uint64_t payload_size = 0;
  std::string payload;
  std::string raw;
  int64_t timestamp_ms = 0;
};

enum class WsParseStatus { kOk = 0, kNeedMore = 1, kInvalid = 2 };

struct WsHandshakeResult {
  bool ok = false;
  std::string accept_key;
  std::string error;
};

WsHandshakeResult WsHandshake(const std::vector<aquascope::http1::Header>& headers);
std::string WsHandshakeResponse(const std::string& accept_key);

class WsParser {
 public:
  WsParseStatus Feed(const std::string& bytes, std::vector<WsFrame>* frames,
                     std::string* error);
  void SetClientMode(bool client_mode) { client_mode_ = client_mode; }

 private:
  std::string buffer_;
  bool client_mode_ = false;
};

struct WsMessage {
  WsOpcode opcode = WsOpcode::kText;
  std::string payload;
  int64_t first_timestamp_ms = 0;
  int64_t last_timestamp_ms = 0;
  std::size_t fragments = 0;
};

class WsMessageAssembler {
 public:
  bool Add(const WsFrame& frame, WsMessage* message, std::string* error);
  void Reset();

 private:
  bool active_ = false;
  WsOpcode opcode_ = WsOpcode::kText;
  std::string payload_;
  int64_t first_ms_ = 0;
  int64_t last_ms_ = 0;
  std::size_t fragments_ = 0;
};

}  // namespace aquascope::streams

#endif