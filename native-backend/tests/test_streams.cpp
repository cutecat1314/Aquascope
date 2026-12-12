#include "mqtt.h"
#include "recorder.h"
#include "sha1.h"
#include "sse.h"
#include "ws.h"

#include <cstdio>
#include <string>
#include <vector>

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

using namespace aquascope::streams;

std::string BuildMaskedFrame(uint8_t opcode, bool fin, const std::string& payload) {
  std::string out;
  out.push_back(static_cast<char>((fin ? 0x80 : 0x00) | opcode));
  out.push_back(static_cast<char>(0x80 | payload.size()));
  const unsigned char mask[4] = {0x01, 0x02, 0x03, 0x04};
  for (const unsigned char byte : mask) {
    out.push_back(static_cast<char>(byte));
  }
  for (std::size_t index = 0; index < payload.size(); ++index) {
    out.push_back(static_cast<char>(static_cast<uint8_t>(payload[index]) ^
                                    mask[index % 4]));
  }
  return out;
}

void TestSha1() {
  Check(Sha1Hex("abc") == "a9993e364706816aba3e25717850c26c9cd0d89d",
        "sha1 vector abc");
  Check(Sha1Hex("") == "da39a3ee5e6b4b0d3255bfef95601890afd80709",
        "sha1 vector empty");
}

void TestWsHandshake() {
  std::vector<aquascope::http1::Header> headers = {
      {"Host", "example.test"},
      {"Upgrade", "websocket"},
      {"Connection", "Upgrade"},
      {"Sec-WebSocket-Key", "dGhlIHNhbXBsZSBub25jZQ=="},
      {"Sec-WebSocket-Version", "13"},
  };
  const auto result = WsHandshake(headers);
  Check(result.ok, "ws handshake accepted");
  Check(result.accept_key == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=",
        "ws accept key matches rfc vector");
  const std::string response = WsHandshakeResponse(result.accept_key);
  Check(response.find("101 Switching Protocols") != std::string::npos &&
            response.find(result.accept_key) != std::string::npos,
        "ws handshake response");

  headers.pop_back();
  Check(!WsHandshake(headers).ok, "ws handshake requires version header");
}

void TestWsFrames() {
  WsParser parser;
  std::vector<WsFrame> frames;
  std::string error;
  const std::string masked = BuildMaskedFrame(1, true, "hello");
  Check(parser.Feed(masked.substr(0, 4), &frames, &error) == WsParseStatus::kOk &&
            frames.empty(),
        "ws partial frame buffered");
  Check(parser.Feed(masked.substr(4), &frames, &error) == WsParseStatus::kOk &&
            frames.size() == 1,
        "ws masked frame completes");
  Check(frames[0].opcode == WsOpcode::kText && frames[0].payload == "hello" &&
            frames[0].fin,
        "ws payload unmasked correctly");

  WsParser glued;
  frames.clear();
  const std::string two = BuildMaskedFrame(1, true, "a") +
                          BuildMaskedFrame(2, true, "bb");
  Check(glued.Feed(two, &frames, &error) == WsParseStatus::kOk &&
            frames.size() == 2 && frames[0].payload == "a" &&
            frames[1].payload == "bb",
        "ws glued frames parsed");

  WsMessageAssembler assembler;
  WsMessage message;
  Check(!assembler.Add(WsFrame{false, WsOpcode::kText, false, 1, "a", "", 1},
                       &message, &error) &&
            message.payload.empty(),
        "ws fragmented start buffered");
  Check(assembler.Add(WsFrame{true, WsOpcode::kContinuation, false, 1, "b", "", 2},
                      &message, &error) &&
            message.payload == "ab" && message.fragments == 2,
        "ws continuation completes message");

  WsParser invalid;
  frames.clear();
  std::string ping;
  ping.push_back(static_cast<char>(0x89));
  ping.push_back(0x00);
  Check(invalid.Feed(ping, &frames, &error) == WsParseStatus::kOk &&
            frames.size() == 1 && frames[0].opcode == WsOpcode::kPing,
        "ws control ping parsed");
  frames.clear();
  std::string fragmented_ping;
  fragmented_ping.push_back(static_cast<char>(0x09));
  fragmented_ping.push_back(0x01);
  fragmented_ping.push_back('x');
  Check(invalid.Feed(fragmented_ping, &frames, &error) ==
            WsParseStatus::kInvalid,
        "ws fragmented control frame rejected");

  frames.clear();
  std::string reserved;
  reserved.push_back(static_cast<char>(0x83));
  reserved.push_back(0x00);
  Check(invalid.Feed(reserved, &frames, &error) == WsParseStatus::kInvalid,
        "ws reserved opcode rejected");
}

void TestSse() {
  SseParser parser;
  std::vector<SseEvent> events;
  parser.Feed("data: a\n", &events);
  Check(events.empty(), "sse waits for blank line");
  parser.Feed("\n", &events);
  Check(events.size() == 1 && events[0].data == "a", "sse event dispatched");

  events.clear();
  parser.Feed("data: a\ndata: b\n\n", &events);
  Check(events.size() == 1 && events[0].data == "a\nb",
        "sse multi-line data joined");

  events.clear();
  parser.Feed("data: x\r\n\r\n", &events);
  Check(events.size() == 1 && events[0].data == "x", "sse crlf handled");

  events.clear();
  parser.Feed("event: tick\nid: 7\nretry: 100\ndata: y\n\n", &events);
  Check(events.size() == 1 && events[0].event == "tick" && events[0].id == "7" &&
            events[0].has_retry && events[0].retry_ms == 100,
        "sse metadata parsed");

  events.clear();
  parser.Feed(": comment\n\n", &events);
  Check(events.empty(), "sse comment ignored");

  SseParser bounded;
  std::string error;
  const std::string oversized(1024 * 1024 + 1, 'x');
  Check(!bounded.Feed("data: " + oversized, &events, &error) &&
            error == "sse_event_too_large",
        "sse unterminated event is bounded before unbounded growth");
  SseParser split;
  Check(split.Feed("data: a\ndata: b\n\n", &events),
        "sse ordinary multi-line event remains accepted");
  for (int index = 0; index < 1025; ++index) {
    std::vector<SseEvent> ignored;
    const std::string line = "data: " + std::string(1024, 'x') + "\n";
    if (!split.Feed(line, &ignored, &error)) {
      Check(index >= 1020, "sse cumulative event data ceiling trips");
      break;
    }
    Check(index < 1024, "sse cumulative event data ceiling eventually trips");
  }
}

std::string MqttConnectPacket() {
  std::string packet;
  packet.push_back(static_cast<char>(0x10));
  packet.push_back(0x05);
  packet += "hello";
  return packet;
}

void TestMqtt() {
  MqttParser parser;
  std::vector<MqttPacket> packets;
  std::string error;
  const std::string connect = MqttConnectPacket();
  Check(parser.Feed(connect.substr(0, 3), &packets, &error) ==
                MqttParseStatus::kOk &&
            packets.empty(),
        "mqtt half packet buffered");
  Check(parser.Feed(connect.substr(3) + connect, &packets, &error) ==
                MqttParseStatus::kOk &&
            packets.size() == 2,
        "mqtt sticky packets drained");
  Check(packets[0].type == MqttType::kConnect && packets[0].payload == "hello",
        "mqtt connect payload");

  std::string publish;
  publish.push_back(static_cast<char>(0x32));
  const std::string topic = "t/1";
  const std::string body(190, 'p');
  const uint32_t remaining = 2 + static_cast<uint32_t>(topic.size()) + 2 +
                             static_cast<uint32_t>(body.size());
  uint32_t remaining_copy = remaining;
  do {
    uint8_t byte = static_cast<uint8_t>(remaining_copy % 128);
    remaining_copy /= 128;
    if (remaining_copy != 0) {
      byte |= 0x80;
    }
    publish.push_back(static_cast<char>(byte));
  } while (remaining_copy != 0);
  publish.push_back(static_cast<char>((topic.size() >> 8) & 0xff));
  publish.push_back(static_cast<char>(topic.size() & 0xff));
  publish += topic;
  publish.push_back(0x00);
  publish.push_back(0x01);
  publish += body;
  (void)remaining;

  packets.clear();
  Check(parser.Feed(publish, &packets, &error) == MqttParseStatus::kOk &&
            packets.size() == 1,
        "mqtt multi-byte remaining length parsed");
  MqttPublish parsed_publish;
  Check(MqttParsePublish(packets[0], &parsed_publish, &error) &&
            parsed_publish.topic == topic &&
            parsed_publish.payload == body && parsed_publish.qos == 1,
        "mqtt publish fields");
}

void TestRecorder() {
  StreamRecorder recorder;
  const std::string frame(6001, 'f');
  for (int index = 0; index < 201; ++index) {
    Check(recorder.Append(9, index % 2, 1000, frame),
          "stream frame appended");
  }
  Check(recorder.Count(9) == 201, "stream keeps all frames");
  Check(recorder.TotalBytes(9) == 201ull * frame.size(),
        "stream keeps full payload bytes");
  const auto frames = recorder.Frames(9);
  Check(frames.front().timestamp_ms < frames.back().timestamp_ms,
        "stream timestamps monotonic");
  Check(frames.front().direction == 0 && frames[1].direction == 1,
        "stream directions preserved");
  Check(!recorder.Append(9, 2, 1, frame), "invalid direction rejected");
  Check(recorder.Count(10) == 0, "unknown stream empty");
}

}  // namespace

int main() {
  TestSha1();
  TestWsHandshake();
  TestWsFrames();
  TestSse();
  TestMqtt();
  TestRecorder();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d stream check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Stream checks passed\n");
  return 0;
}