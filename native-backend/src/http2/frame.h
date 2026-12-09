#ifndef AQUASCOPE_HTTP2_FRAME_H
#define AQUASCOPE_HTTP2_FRAME_H

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace aquascope::http2 {

enum class FrameType : uint8_t {
  kData = 0,
  kHeaders = 1,
  kPriority = 2,
  kRstStream = 3,
  kSettings = 4,
  kPushPromise = 5,
  kPing = 6,
  kGoAway = 7,
  kWindowUpdate = 8,
  kContinuation = 9,
};

enum FrameFlags : uint8_t {
  kFlagEndStream = 0x1,
  kFlagAck = 0x1,
  kFlagEndHeaders = 0x4,
  kFlagPadded = 0x8,
  kFlagPriority = 0x20,
};

struct FrameHeader {
  uint32_t length = 0;
  FrameType type = FrameType::kData;
  uint8_t flags = 0;
  uint32_t stream_id = 0;
};

struct Frame {
  FrameHeader header;
  std::string payload;
};

enum class FrameParseStatus { kOk = 0, kNeedMore = 1, kInvalid = 2 };

FrameParseStatus ParseFrame(const std::string& buffer, std::size_t* consumed,
                            Frame* out, std::string* error);
std::string SerializeFrame(const Frame& frame);

struct Setting {
  uint16_t id = 0;
  uint32_t value = 0;
};

std::vector<Setting> ParseSettings(const std::string& payload);
std::string SerializeSettings(const std::vector<Setting>& settings, bool ack);

uint32_t ParseWindowUpdate(const std::string& payload, bool* ok);
std::string SerializeWindowUpdate(uint32_t increment);

struct GoAway {
  uint32_t last_stream_id = 0;
  uint32_t error_code = 0;
  std::string debug_data;
};

GoAway ParseGoAway(const std::string& payload);
std::string SerializeGoAway(const GoAway& goaway);

}  // namespace aquascope::http2

#endif