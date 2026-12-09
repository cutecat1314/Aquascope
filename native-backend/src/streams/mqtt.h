#ifndef AQUASCOPE_STREAMS_MQTT_H
#define AQUASCOPE_STREAMS_MQTT_H

#include <cstdint>
#include <string>
#include <vector>

namespace aquascope::streams {

enum class MqttType : uint8_t {
  kConnect = 1,
  kConnAck = 2,
  kPublish = 3,
  kPubAck = 4,
  kPubRec = 5,
  kPubRel = 6,
  kPubComp = 7,
  kSubscribe = 8,
  kSubAck = 9,
  kUnsubscribe = 10,
  kUnsubAck = 11,
  kPingReq = 12,
  kPingResp = 13,
  kDisconnect = 14,
};

struct MqttPacket {
  MqttType type = MqttType::kPublish;
  uint8_t flags = 0;
  uint32_t remaining_length = 0;
  std::string payload;
  std::string raw;
};

enum class MqttParseStatus { kOk = 0, kNeedMore = 1, kInvalid = 2 };

struct MqttPublish {
  std::string topic;
  std::string payload;
  uint8_t qos = 0;
  bool dup = false;
  bool retain = false;
};

bool MqttParsePublish(const MqttPacket& packet, MqttPublish* publish,
                      std::string* error);

class MqttParser {
 public:
  MqttParseStatus Feed(const std::string& bytes,
                       std::vector<MqttPacket>* packets, std::string* error);

 private:
  std::string buffer_;
};

}  // namespace aquascope::streams

#endif