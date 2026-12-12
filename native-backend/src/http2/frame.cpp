#include "frame.h"

#include <algorithm>

namespace aquascope::http2 {
namespace {

constexpr uint32_t kMaxFrameLength = 16u * 1024u * 1024u;

uint32_t ReadUint24(const char* data) {
  return (static_cast<uint32_t>(static_cast<unsigned char>(data[0])) << 16) |
         (static_cast<uint32_t>(static_cast<unsigned char>(data[1])) << 8) |
         static_cast<uint32_t>(static_cast<unsigned char>(data[2]));
}

uint32_t ReadUint32(const std::string& data, std::size_t offset) {
  return (static_cast<uint32_t>(static_cast<unsigned char>(data[offset])) << 24) |
         (static_cast<uint32_t>(static_cast<unsigned char>(data[offset + 1])) << 16) |
         (static_cast<uint32_t>(static_cast<unsigned char>(data[offset + 2])) << 8) |
         static_cast<uint32_t>(static_cast<unsigned char>(data[offset + 3]));
}

void AppendUint24(uint32_t value, std::string* out) {
  out->push_back(static_cast<char>((value >> 16) & 0xff));
  out->push_back(static_cast<char>((value >> 8) & 0xff));
  out->push_back(static_cast<char>(value & 0xff));
}

void AppendUint32(uint32_t value, std::string* out) {
  out->push_back(static_cast<char>((value >> 24) & 0xff));
  out->push_back(static_cast<char>((value >> 16) & 0xff));
  out->push_back(static_cast<char>((value >> 8) & 0xff));
  out->push_back(static_cast<char>(value & 0xff));
}

bool KnownType(FrameType type) {
  return static_cast<int>(type) >= 0 && static_cast<int>(type) <= 9;
}

}  // namespace

FrameParseStatus ParseFrame(const std::string& buffer, std::size_t* consumed,
                            Frame* out, std::string* error) {
  if (consumed == nullptr || out == nullptr) {
    return FrameParseStatus::kInvalid;
  }
  if (buffer.size() < 9) {
    return FrameParseStatus::kNeedMore;
  }
  const uint32_t length = ReadUint24(buffer.data());
  if (length > kMaxFrameLength) {
    *error = "frame_too_large";
    return FrameParseStatus::kInvalid;
  }
  if (buffer.size() < 9 + length) {
    return FrameParseStatus::kNeedMore;
  }
  const auto type = static_cast<FrameType>(
      static_cast<uint8_t>(buffer[3]));
  if (!KnownType(type)) {
    *error = "unknown_frame_type";
    return FrameParseStatus::kInvalid;
  }
  const uint8_t flags = static_cast<uint8_t>(buffer[4]);
  const uint32_t stream_id = ReadUint32(buffer, 5) & 0x7fffffffu;
  if (stream_id == 0 && type != FrameType::kSettings &&
      type != FrameType::kPing && type != FrameType::kGoAway &&
      type != FrameType::kWindowUpdate) {
    *error = "stream_id_required";
    return FrameParseStatus::kInvalid;
  }
  if (type == FrameType::kSettings && stream_id != 0) {
    *error = "settings_stream_must_be_zero";
    return FrameParseStatus::kInvalid;
  }
  if (type == FrameType::kSettings && (flags & kFlagAck) != 0 && length != 0) {
    *error = "settings_ack_with_payload";
    return FrameParseStatus::kInvalid;
  }
  if ((type == FrameType::kPing || type == FrameType::kGoAway) &&
      stream_id != 0) {
    *error = "connection_frame_stream_must_be_zero";
    return FrameParseStatus::kInvalid;
  }
  if (type == FrameType::kPing && length != 8) {
    *error = "ping_payload_size";
    return FrameParseStatus::kInvalid;
  }
  if (type == FrameType::kWindowUpdate && length != 4) {
    *error = "window_update_payload_size";
    return FrameParseStatus::kInvalid;
  }
  if (type == FrameType::kRstStream && length != 4) {
    *error = "rst_stream_payload_size";
    return FrameParseStatus::kInvalid;
  }
  out->header.length = length;
  out->header.type = type;
  out->header.flags = flags;
  out->header.stream_id = stream_id;
  out->payload = buffer.substr(9, length);
  *consumed = 9 + length;
  return FrameParseStatus::kOk;
}

std::string SerializeFrame(const Frame& frame) {
  std::string out;
  out.reserve(9 + frame.payload.size());
  AppendUint24(static_cast<uint32_t>(frame.payload.size()), &out);
  out.push_back(static_cast<char>(frame.header.type));
  out.push_back(static_cast<char>(frame.header.flags));
  AppendUint32(frame.header.stream_id & 0x7fffffffu, &out);
  out += frame.payload;
  return out;
}

std::vector<Setting> ParseSettings(const std::string& payload) {
  std::vector<Setting> settings;
  if (payload.size() % 6 != 0) {
    settings.clear();
    return settings;
  }
  for (std::size_t offset = 0; offset + 6 <= payload.size(); offset += 6) {
    Setting setting;
    setting.id = static_cast<uint16_t>(
        (static_cast<uint8_t>(payload[offset]) << 8) |
        static_cast<uint8_t>(payload[offset + 1]));
    setting.value = ReadUint32(payload, offset + 2);
    settings.push_back(setting);
  }
  return settings;
}

std::string SerializeSettings(const std::vector<Setting>& settings, bool ack) {
  Frame frame;
  frame.header.type = FrameType::kSettings;
  frame.header.flags = ack ? kFlagAck : 0;
  frame.header.stream_id = 0;
  if (!ack) {
    for (const Setting& setting : settings) {
      frame.payload.push_back(static_cast<char>((setting.id >> 8) & 0xff));
      frame.payload.push_back(static_cast<char>(setting.id & 0xff));
      AppendUint32(setting.value, &frame.payload);
    }
  }
  return SerializeFrame(frame);
}

uint32_t ParseWindowUpdate(const std::string& payload, bool* ok) {
  if (payload.size() != 4) {
    *ok = false;
    return 0;
  }
  const uint32_t increment = ReadUint32(payload, 0) & 0x7fffffffu;
  *ok = increment != 0;
  return increment;
}

std::string SerializeWindowUpdate(uint32_t increment) {
  Frame frame;
  frame.header.type = FrameType::kWindowUpdate;
  frame.header.stream_id = 0;
  AppendUint32(increment & 0x7fffffffu, &frame.payload);
  return SerializeFrame(frame);
}

GoAway ParseGoAway(const std::string& payload) {
  GoAway goaway;
  if (payload.size() < 8) {
    return goaway;
  }
  goaway.last_stream_id = ReadUint32(payload, 0) & 0x7fffffffu;
  goaway.error_code = ReadUint32(payload, 4);
  goaway.debug_data = payload.substr(8);
  return goaway;
}

std::string SerializeGoAway(const GoAway& goaway) {
  Frame frame;
  frame.header.type = FrameType::kGoAway;
  frame.header.stream_id = 0;
  AppendUint32(goaway.last_stream_id & 0x7fffffffu, &frame.payload);
  AppendUint32(goaway.error_code, &frame.payload);
  frame.payload += goaway.debug_data;
  return SerializeFrame(frame);
}

}  // namespace aquascope::http2