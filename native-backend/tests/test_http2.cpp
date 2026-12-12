#include <cstdio>
#include <string>
#include <vector>

#include "connection.h"
#include "frame.h"
#include "hpack.h"
#include "huffman.h"
#include "translate.h"

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

using namespace aquascope::http2;

void TestFrames() {
  const std::string settings = SerializeSettings({{5, 65535}}, false);
  std::size_t consumed = 0;
  std::string error;
  Frame frame;
  Check(
      ParseFrame(settings, &consumed, &frame, &error) == FrameParseStatus::kOk,
      "settings frame parses");
  Check(
      frame.header.type == FrameType::kSettings && frame.header.stream_id == 0,
      "settings frame type/stream");
  const auto parsed = ParseSettings(frame.payload);
  Check(parsed.size() == 1 && parsed[0].id == 5 && parsed[0].value == 65535,
        "settings entries parsed");

  const std::string window = SerializeWindowUpdate(100);
  Check(ParseFrame(window, &consumed, &frame, &error) == FrameParseStatus::kOk,
        "window update parses");
  bool ok = false;
  Check(ParseWindowUpdate(frame.payload, &ok) == 100 && ok,
        "window increment parsed");

  GoAway goaway;
  goaway.last_stream_id = 7;
  goaway.error_code = 8;
  goaway.debug_data = "bye";
  const std::string goaway_bytes = SerializeGoAway(goaway);
  Check(ParseFrame(goaway_bytes, &consumed, &frame, &error) ==
            FrameParseStatus::kOk,
        "goaway parses");
  const GoAway parsed_goaway = ParseGoAway(frame.payload);
  Check(parsed_goaway.last_stream_id == 7 && parsed_goaway.error_code == 8 &&
            parsed_goaway.debug_data == "bye",
        "goaway fields");

  Check(ParseFrame(settings.substr(0, 5), &consumed, &frame, &error) ==
            FrameParseStatus::kNeedMore,
        "partial frame needs more");
  std::string unknown(9, '\0');
  unknown[3] = static_cast<char>(0xff);
  Check(ParseFrame(unknown, &consumed, &frame, &error) ==
            FrameParseStatus::kInvalid,
        "unknown frame type rejected");

  Frame data;
  data.header.type = FrameType::kData;
  data.header.stream_id = 0;
  const std::string data_bytes = SerializeFrame(data);
  Check(ParseFrame(data_bytes, &consumed, &frame, &error) ==
            FrameParseStatus::kInvalid,
        "data on stream 0 rejected");
}

void TestHpack() {
  HpackDecoder decoder;
  std::vector<HpackHeader> headers;
  std::string error;
  Check(decoder.Decode(std::string(1, static_cast<char>(0x82)), &headers,
                       &error) &&
            headers.size() == 1 && headers[0].name == ":method" &&
            headers[0].value == "GET",
        "static indexed header decodes");

  HpackEncoder encoder;
  const std::vector<HpackHeader> input = {
      {":method", "GET"}, {":path", "/"}, {"x-custom", "value"}};
  const std::string block = encoder.Encode(input);
  Check(decoder.Decode(block, &headers, &error) && headers.size() == 3,
        "encoded block decodes");
  Check(headers[0].name == ":method" && headers[2].name == "x-custom" &&
            headers[2].value == "value",
        "encoded headers preserved");

  HpackDecoder dynamic_decoder;
  HpackEncoder dynamic_encoder;
  const std::string first = dynamic_encoder.Encode({{"x-dyn", "one"}});
  const std::string second = dynamic_encoder.Encode({{"x-dyn", "one"}});
  Check(second.size() < first.size(), "second encode uses dynamic index");
  Check(dynamic_decoder.Decode(first, &headers, &error) && headers.size() == 1,
        "dynamic first decodes");
  Check(dynamic_decoder.Decode(second, &headers, &error) &&
            headers.size() == 1 && headers[0].name == "x-dyn" &&
            headers[0].value == "one",
        "dynamic index decodes");
  Check(dynamic_decoder.DynamicEntries() >= 1, "dynamic table populated");

  const std::string rfc_huffman =
      "\xf1\xe3\xc2\xe5\xf2\x3a\x6b\xa0\xab\x90\xf4\xff";
  std::string huffman_text;
  Check(HuffmanDecode(rfc_huffman, &huffman_text, &error) &&
            huffman_text == "www.example.com",
        "rfc huffman vector decodes");
  Check(HuffmanEncode("www.example.com") == rfc_huffman,
        "huffman encoder matches rfc vector");

  HpackEncoder huffman_encoder;
  HpackDecoder huffman_decoder;
  const std::string huffman_block =
      huffman_encoder.Encode({{"x-huff", "value"}}, true);
  std::string local_roundtrip;
  const bool local_ok =
      HuffmanDecode(HuffmanEncode("x-huff"), &local_roundtrip, &error);
  if (!local_ok || local_roundtrip != "x-huff") {
    std::fprintf(stderr, "local huffman roundtrip failed: %s\n", error.c_str());
  }
  std::fprintf(stderr, "huffman block size=%zu bytes=", huffman_block.size());
  for (const unsigned char byte : huffman_block) {
    std::fprintf(stderr, "%02x", byte);
  }
  std::fprintf(stderr, "\n");
  const bool huffman_decoded =
      huffman_decoder.Decode(huffman_block, &headers, &error);
  if (!huffman_decoded) {
    std::fprintf(stderr, "huffman decode error: %s\n", error.c_str());
  }
  Check(huffman_decoded && headers.size() == 1 && headers[0].name == "x-huff" &&
            headers[0].value == "value",
        "hpack huffman literal decodes");

  // A literal field reusing an indexed name must replace the table value, not
  // append to it: ":path" is "/" in the static table and "accept-encoding" is
  // "gzip, deflate". A client that Huffman codes these literals (Node and every
  // browser do) used to arrive as "//path" and "gzip, deflategzip, deflate".
  HpackEncoder indexed_encoder;
  HpackDecoder indexed_decoder;
  const std::string indexed_block = indexed_encoder.Encode(
      {{":path", "/zz?index=0"}, {"accept-encoding", "gzip, deflate"}}, true);
  std::string indexed_error;
  std::vector<HpackHeader> indexed_headers;
  Check(indexed_decoder.Decode(indexed_block, &indexed_headers, &indexed_error) &&
            indexed_headers.size() == 2 &&
            indexed_headers[0].value == "/zz?index=0" &&
            indexed_headers[1].value == "gzip, deflate",
        "huffman literal with indexed name replaces the table value");

  // Bytes captured from a Node HTTP/2 client for ":path: /zz?index=0"; the
  // literal reuses static index 4, whose value is "/".
  const std::string node_block =
      "\x82\x04\x89\x63\xdf\xbf\xf0\xd5\x48\x5f\x30\x03";
  HpackDecoder node_decoder;
  std::string node_error;
  std::vector<HpackHeader> node_headers;
  Check(node_decoder.Decode(node_block, &node_headers, &node_error) &&
            node_headers.size() == 2 && node_headers[0].name == ":method" &&
            node_headers[0].value == "GET" &&
            node_headers[1].name == ":path" &&
            node_headers[1].value == "/zz?index=0",
        "node hpack literal decodes without a doubled leading slash");

  // 0x61 is 01xxxxxx (literal with incremental indexing) with name index 33
  // ("date"). It used to be misread as 001xxxxx dynamic table size update with
  // value 1, which evicted the table and rejected the following dynamic index.
  // Node responses include "date" as the fourth header, so this broke every
  // upstream h2 exchange.
  const std::string date_block =
      "\x3f\xe1\x1f\x61\x02\x61\x62\xbe";  // table=4096, date: ab, index 62
  HpackDecoder date_decoder;
  std::string date_error;
  std::vector<HpackHeader> date_headers;
  Check(date_decoder.Decode(date_block, &date_headers, &date_error) &&
            date_headers.size() == 2 && date_headers[0].name == "date" &&
            date_headers[0].value == "ab" && date_headers[1].name == "date" &&
            date_headers[1].value == "ab",
        "literal name index 33 is not parsed as a dynamic table size update");

  HpackDecoder empty_decoder;
  std::string empty_error;
  std::vector<HpackHeader> empty_headers;
  Check(empty_decoder.Decode(std::string(1, '\x20'), &empty_headers,
                             &empty_error) &&
            empty_headers.empty(),
        "dynamic table size update to zero stays a size update");
}

void TestConnection() {
  H2Connection client(false);
  H2Connection server(true);
  std::vector<H2Event> events;
  std::string error;

  const std::string headers_frame =
      client.SendHeaders(1,
                         {{":method", "GET"},
                          {":path", "/"},
                          {":scheme", "http"},
                          {":authority", "a.test"}},
                         true);
  Check(server.Receive(headers_frame, &events, &error) && events.size() == 1,
        "server receives headers");
  Check(events[0].kind == H2EventKind::kHeaders && events[0].stream_id == 1 &&
            events[0].end_stream,
        "headers event fields");

  events.clear();
  const std::string data_frame = client.SendData(3, "hello", true);
  Check(server.Receive(data_frame.substr(0, 5), &events, &error) &&
            events.empty(),
        "partial data frame buffered");
  Check(server.Receive(data_frame.substr(5), &events, &error) &&
            events.size() == 1,
        "buffered data frame completes");
  Check(events[0].kind == H2EventKind::kData && events[0].data == "hello" &&
            events[0].stream_id == 3,
        "data event fields");

  const std::string big(70000, 'x');
  H2Connection window_client(false);
  const std::string large_frame = window_client.SendData(5, big, false);
  std::size_t consumed = 0;
  Frame parsed;
  Check(ParseFrame(large_frame, &consumed, &parsed, &error) ==
            FrameParseStatus::kOk,
        "large data frame parses");
  std::size_t total = 0, position = 0;
  bool bounded = true;
  while (position < large_frame.size()) {
    std::size_t used = 0;
    Frame frame;
    if (ParseFrame(large_frame.substr(position), &used, &frame, &error) !=
        FrameParseStatus::kOk) {
      bounded = false;
      break;
    }
    bounded = bounded && frame.payload.size() <= 16384;
    total += frame.payload.size();
    position += used;
  }
  Check(bounded && total == 65535,
        "data splits into legal frames and obeys total send window");
  Check(window_client.SendWindow(5) == 0, "window consumed");
  auto grant = window_client.SendWindowUpdate(0, 1000) +
               window_client.SendWindowUpdate(5, 1000);
  Check(window_client.SendWindow(5) == 0,
        "locally sent WINDOW_UPDATE cannot create send credit");
  std::vector<H2Event> grants;
  window_client.Receive(grant, &grants, &error);
  Check(window_client.SendWindow(5) == 1000, "window update restores capacity");

  events.clear();
  const std::string stream_one =
      client.SendHeaders(1, {{":status", "200"}}, false);
  const std::string stream_three =
      client.SendHeaders(3, {{":status", "200"}}, false);
  Check(server.Receive(stream_one + stream_three, &events, &error) &&
            events.size() == 2,
        "two streams received without crosstalk");
  Check(events[0].stream_id == 1 && events[1].stream_id == 3,
        "stream ids stay associated");

  events.clear();
  const std::string rst = client.SendRst(3, 8);
  Check(server.Receive(rst, &events, &error) && events.size() == 1 &&
            events[0].kind == H2EventKind::kRstStream &&
            events[0].stream_id == 3 && events[0].error_code == 8,
        "rst stream cancels target only");

  events.clear();
  const std::string goaway = client.SendGoAway(3, 0);
  Check(server.Receive(goaway, &events, &error) && events.size() == 1 &&
            events[0].kind == H2EventKind::kGoAway,
        "goaway received");
  Check(server.goaway(), "goaway state recorded");

  const std::string settings = SerializeSettings({}, false);
  events.clear();
  Check(server.Receive(settings, &events, &error) && events.size() == 1 &&
            events[0].kind == H2EventKind::kSettings && !events[0].ack,
        "settings event");
  const std::string ack = server.SendSettingsAck();
  Check(ParseFrame(ack, &consumed, &parsed, &error) == FrameParseStatus::kOk &&
            parsed.header.flags == kFlagAck,
        "settings ack frame");
}

void TestTranslation() {
  aquascope::http1::RequestHead request;
  request.method = "POST";
  request.target = "/api?x=1";
  request.version = "HTTP/1.1";
  request.headers = {{"Host", "a.test"},
                     {"Connection", "keep-alive"},
                     {"X-Test", "one"},
                     {"X-Test", "two"}};

  const auto h2 = FromH1Request(request, "https", "a.test");
  Check(h2.size() >= 4 && h2[0].name == ":method" && h2[0].value == "POST",
        "h1 request maps to pseudo headers");
  Check(h2[1].name == ":scheme" && h2[1].value == "https" &&
            h2[2].name == ":authority" && h2[3].name == ":path",
        "authority/path pseudo headers");
  int x_test = 0;
  for (const auto& header : h2) {
    if (header.name == "x-test") {
      ++x_test;
    }
    Check(header.name != "connection" && header.name != "Host",
          "connection and host header filtered");
  }
  Check(x_test == 2, "duplicate headers preserved");

  aquascope::http1::RequestHead back;
  std::string error;
  Check(FromH2Request(h2, &back, &error), "h2 request translates back");
  Check(back.method == "POST" && back.target == "/api?x=1",
        "method/path preserved");
  const auto host = aquascope::http1::HeaderValues(back.headers, "host");
  Check(host.size() == 1 && host[0] == "a.test", "authority becomes host");

  aquascope::http1::ResponseHead response;
  response.version = "HTTP/2";
  response.status = 200;
  response.reason = "";
  response.headers = {{"content-type", "text/plain"}, {"x-custom", "v"}};
  const auto h2_response = FromH1Response(response);
  Check(h2_response[0].name == ":status" && h2_response[0].value == "200",
        "response status pseudo header");

  aquascope::http1::ResponseHead parsed_response;
  Check(FromH2Response(h2_response, &parsed_response, &error) &&
            parsed_response.status == 200,
        "h2 response translates back");
  Check(aquascope::http1::HeaderValues(parsed_response.headers, "content-type")
                .size() == 1,
        "response headers preserved");
}

void TestMalformedFrames() {
  const std::string valid = SerializeSettings({{5, 65535}}, false);
  for (std::size_t cut = 0; cut < 9; ++cut) {
    Frame frame;
    std::size_t consumed = 0;
    std::string error;
    Check(ParseFrame(valid.substr(0, cut), &consumed, &frame, &error) ==
              FrameParseStatus::kNeedMore,
          "short frame header needs more bytes");
  }
  for (std::size_t cut = 9; cut < valid.size() - 1; ++cut) {
    Frame frame;
    std::size_t consumed = 0;
    std::string error;
    Check(ParseFrame(valid.substr(0, cut), &consumed, &frame, &error) ==
              FrameParseStatus::kNeedMore,
          "truncated frame payload needs more bytes");
  }
  const struct {
    const char* name;
    std::vector<unsigned char> bytes;
  } invalid[] = {
      {"data stream zero", {0, 0, 0, 0, 0, 0, 0, 0, 0}},
      {"settings stream nonzero", {0, 0, 0, 4, 0, 0, 0, 0, 1}},
      {"settings ack payload", {0, 0, 1, 4, 1, 0, 0, 0, 0, 0}},
      {"ping wrong length", {0, 0, 1, 6, 0, 0, 0, 0, 0, 0}},
      {"ping stream nonzero", {0, 0, 8, 6, 0, 0, 0, 0, 1,
                               0, 0, 0, 0, 0, 0, 0, 0}},
      {"goaway stream nonzero", {0, 0, 8, 7, 0, 0, 0, 0, 1,
                                 0, 0, 0, 0, 0, 0, 0, 0}},
      {"window update wrong length", {0, 0, 3, 8, 0, 0, 0, 0, 0, 0, 0, 0}},
      {"rst stream wrong length", {0, 0, 3, 3, 0, 0, 0, 0, 1, 0, 0, 0}},
  };
  for (const auto& item : invalid) {
    Frame frame;
    std::size_t consumed = 0;
    std::string error;
    const std::string raw(item.bytes.begin(), item.bytes.end());
    const auto status = ParseFrame(raw, &consumed, &frame, &error);
    Check(status == FrameParseStatus::kInvalid, item.name);
  }
  const std::string max_header("\x10\x00\x00\x04\x00\x00\x00\x00\x00", 9);
  Frame max_frame;
  std::size_t max_consumed = 0;
  std::string max_error;
  Check(ParseFrame(max_header, &max_consumed, &max_frame, &max_error) ==
            FrameParseStatus::kNeedMore,
        "1 MiB frame declaration waits for bounded payload");
  const std::string bad_settings(7, '\0');
  Check(ParseSettings(bad_settings).empty(),
        "partial SETTINGS entry yields no settings");
  bool ok = true;
  Check(ParseWindowUpdate("", &ok) == 0 && !ok,
        "empty WINDOW_UPDATE rejected");
  ok = true;
  const std::string zero_increment = SerializeWindowUpdate(0);
  Frame parsed;
  std::size_t consumed = 0;
  std::string error;
  Check(ParseFrame(zero_increment, &consumed, &parsed, &error) ==
            FrameParseStatus::kOk,
        "zero WINDOW_UPDATE frame structure parses");
  Check(ParseWindowUpdate(parsed.payload, &ok) == 0 && !ok,
        "zero WINDOW_UPDATE increment rejected by payload parser");
}

void TestMalformedHpack() {
  const std::vector<std::string> malformed = {
      "\x80",                          // indexed index 0
      "\xff",                          // indexed integer overflow/truncation
      "\x40",                          // literal name+value truncated
      "\x01",                          // literal indexed name, no value
      "\x0f",                          // indexed name 15, missing value
      "\x3f",                          // dynamic size update integer truncated
      "\x20\x00",                      // size update to 0 is valid, control
      "\x82\x01",                      // valid indexed + literal missing value
  };
  for (const std::string& block : malformed) {
    HpackDecoder decoder;
    std::vector<HpackHeader> headers;
    std::string error;
    const bool decoded = decoder.Decode(block, &headers, &error);
    if (block == "\x20\x00") {
      Check(decoded, "HPACK size update to zero accepted");
    } else {
      Check(!decoded && !error.empty(), "malformed HPACK block rejected");
    }
  }
  // Every proper prefix of a valid indexed header block is replayed: it may
  // complete at a representation boundary, but must never read past input.
  const std::string valid = "\x82\x84\x86";
  for (std::size_t cut = 0; cut < valid.size(); ++cut) {
    HpackDecoder decoder;
    std::vector<HpackHeader> headers;
    std::string error;
    decoder.Decode(valid.substr(0, cut), &headers, &error);
    Check(headers.size() <= cut, "HPACK prefix cannot emit more headers than bytes");
  }
  HpackDecoder table;
  std::vector<HpackHeader> headers;
  std::string error;
  Check(table.Decode("\x3f\xe1\xff\xff\xff\xff\xff\xff\xff\xff\x01", &headers,
                     &error) == false,
        "HPACK oversized dynamic table update is rejected");

  HpackDecoder bounds;
  const std::size_t static_size = HpackStaticTable().size();
  const std::string beyond_static =
      std::string(1, static_cast<char>(0x80 | (static_size + 1)));
  Check(!bounds.Decode(beyond_static, &headers, &error),
        "HPACK indexed name beyond the static/dynamic table is rejected");
  Check(!bounds.Decode("\x80", &headers, &error) &&
            error == "hpack_invalid_index",
        "HPACK static index zero remains invalid");

  // Huffman literal with a declared four-byte string but only one byte.
  HpackDecoder truncated;
  Check(!truncated.Decode("\x4f\x84\x61", &headers, &error) &&
            error == "hpack_truncated_string",
        "HPACK Huffman length prefix cannot exceed available bytes");
  std::string huffman;
  Check(!HuffmanDecode(std::string("\xf1\xe3\xc2", 3), &huffman, &error),
        "truncated Huffman code is rejected");
}

void TestIncompleteHeaderBlocks() {
  H2Connection connection(true);
  std::vector<H2Event> events;
  std::string error;
  Frame headers;
  headers.header.type = FrameType::kHeaders;
  headers.header.stream_id = 1;
  headers.header.flags = kFlagEndStream;  // no END_HEADERS
  headers.payload = "\x82";
  const std::string first = SerializeFrame(headers);
  Check(connection.Receive(first, &events, &error) && events.empty(),
        "HEADERS without END_HEADERS waits for CONTINUATION");
  Frame data;
  data.header.type = FrameType::kData;
  data.header.stream_id = 1;
  data.payload = "x";
  Check(!connection.Receive(SerializeFrame(data), &events, &error) &&
            error == "expected_continuation",
        "non-CONTINUATION frame in a header block is rejected");

  H2Connection unexpected(true);
  Frame continuation;
  continuation.header.type = FrameType::kContinuation;
  continuation.header.flags = kFlagEndHeaders;
  continuation.header.stream_id = 3;
  continuation.payload = "\x82";
  Check(!unexpected.Receive(SerializeFrame(continuation), &events, &error) &&
            error == "unexpected_continuation",
        "CONTINUATION without an open header block is rejected");
}

}  // namespace

int main() {
  TestFrames();
  TestHpack();
  TestConnection();
  TestTranslation();
  TestMalformedFrames();
  TestMalformedHpack();
  TestIncompleteHeaderBlocks();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d http2 check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("HTTP/2 core checks passed\n");
  return 0;
}