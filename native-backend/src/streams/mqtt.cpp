#include "mqtt.h"

namespace aquascope::streams {
namespace {

bool ValidType(uint8_t value) { return value >= 1 && value <= 14; }

}  // namespace

MqttParseStatus MqttParser::Feed(const std::string& bytes,
                                 std::vector<MqttPacket>* packets,
                                 std::string* error) {
  if (packets == nullptr) {
    return MqttParseStatus::kInvalid;
  }
  buffer_ += bytes;
  std::size_t offset = 0;
  while (true) {
    if (buffer_.size() - offset < 2) {
      break;
    }
    const uint8_t first = static_cast<uint8_t>(buffer_[offset]);
    const uint8_t type_value = first >> 4;
    if (!ValidType(type_value)) {
      *error = "mqtt_invalid_type";
      return MqttParseStatus::kInvalid;
    }
    const uint8_t flags = first & 0x0f;
    uint32_t remaining = 0;
    uint32_t multiplier = 1;
    std::size_t index = offset + 1;
    int length_bytes = 0;
    while (true) {
      if (index >= buffer_.size()) {
        return MqttParseStatus::kOk;
      }
      const uint8_t byte = static_cast<uint8_t>(buffer_[index]);
      remaining += static_cast<uint32_t>(byte & 0x7f) * multiplier;
      ++index;
      ++length_bytes;
      if ((byte & 0x80) == 0) {
        break;
      }
      if (length_bytes >= 4) {
        *error = "mqtt_length_overflow";
        return MqttParseStatus::kInvalid;
      }
      multiplier *= 128;
    }
    if (remaining > (1u << 24)) {
      *error = "mqtt_packet_too_large";
      return MqttParseStatus::kInvalid;
    }
    const std::size_t total = (index - offset) + remaining;
    if (buffer_.size() - offset < total) {
      break;
    }
    MqttPacket packet;
    packet.type = static_cast<MqttType>(type_value);
    packet.flags = flags;
    packet.remaining_length = remaining;
    packet.raw = buffer_.substr(offset, total);
    packet.payload = buffer_.substr(index, remaining);
    packets->push_back(std::move(packet));
    offset += total;
  }
  buffer_ = buffer_.substr(offset);
  return MqttParseStatus::kOk;
}

bool MqttParsePublish(const MqttPacket& packet, MqttPublish* publish,
                      std::string* error) {
  if (publish == nullptr || packet.type != MqttType::kPublish) {
    return false;
  }
  const uint8_t qos = static_cast<uint8_t>((packet.flags >> 1) & 0x03);
  if (qos == 3) {
    *error = "mqtt_invalid_qos";
    return false;
  }
  if (packet.payload.size() < 2) {
    *error = "mqtt_topic_truncated";
    return false;
  }
  const uint16_t topic_length =
      (static_cast<uint16_t>(static_cast<uint8_t>(packet.payload[0])) << 8) |
      static_cast<uint8_t>(packet.payload[1]);
  if (topic_length == 0 || packet.payload.size() < 2u + topic_length) {
    *error = "mqtt_topic_invalid";
    return false;
  }
  publish->topic = packet.payload.substr(2, topic_length);
  std::size_t body_offset = 2u + topic_length;
  if (qos > 0) {
    if (packet.payload.size() < body_offset + 2) {
      *error = "mqtt_packet_id_truncated";
      return false;
    }
    body_offset += 2;
  }
  publish->payload = packet.payload.substr(body_offset);
  publish->qos = qos;
  publish->dup = (packet.flags & 0x08) != 0;
  publish->retain = (packet.flags & 0x01) != 0;
  return true;
}

}  // namespace aquascope::streams