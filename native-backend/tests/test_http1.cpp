#include "parser.h"

#include <cstdio>
#include <string>

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

using namespace aquascope::http1;

void TestRequestHead() {
  const std::string raw =
      "GET /a?b=1 HTTP/1.1\r\n"
      "Host: example.test\r\n"
      "Set-Cookie: a=1\r\n"
      "set-cookie: b=2\r\n"
      "X-Test:  value  \r\n\r\nBODY";
  RequestHead head;
  std::size_t consumed = 0;
  std::string error;
  const ParseStatus status = ParseRequestHead(raw, &consumed, &head, &error);
  Check(status == ParseStatus::kOk, "request head parses");
  Check(consumed == raw.find("\r\n\r\n") + 4, "consumed covers head only");
  Check(head.method == "GET" && head.target == "/a?b=1" &&
            head.version == "HTTP/1.1",
        "request line fields");
  Check(head.headers.size() == 4, "all headers kept");
  const auto cookies = HeaderValues(head.headers, "set-cookie");
  Check(cookies.size() == 2 && cookies[0] == "a=1" && cookies[1] == "b=2",
        "multi-value header order preserved");
  Check(head.headers[2].name == "set-cookie", "header name case preserved");
  Check(head.headers[3].value == "value", "header value trimmed");
}

void TestResponseHead() {
  const std::string raw =
      "HTTP/1.1 204 No Content\r\n"
      "Content-Length: 0\r\n\r\n";
  ResponseHead head;
  std::size_t consumed = 0;
  std::string error;
  Check(ParseResponseHead(raw, &consumed, &head, &error) == ParseStatus::kOk,
        "response head parses");
  Check(head.status == 204 && head.reason == "No Content",
        "status line fields");
  Check(head.headers.size() == 1, "response headers parsed");

  RequestHead request;
  Check(ParseRequestHead("GET / HTTP/1.1\r\nHost: x\r\n", &consumed, &request,
                         &error) == ParseStatus::kNeedMore,
        "incomplete head needs more bytes");
}

void TestFraming() {
  Check(FramingFromHeaders({{"Content-Length", "5"}}, false).kind ==
                BodyKind::kContentLength &&
            FramingFromHeaders({{"Content-Length", "5"}}, false).length == 5,
        "content-length framing");
  Check(FramingFromHeaders({{"Transfer-Encoding", "chunked"}}, false).kind ==
            BodyKind::kChunked,
        "chunked framing");
  Check(FramingFromHeaders({}, true).kind == BodyKind::kUntilClose,
        "response without length is close-delimited");
  Check(FramingFromHeaders({}, false).kind == BodyKind::kNone,
        "request without length has no body");
  Check(FramingFromHeaders({{"Content-Length", "5"},
                            {"Transfer-Encoding", "chunked"}},
                           false)
            .kind == BodyKind::kChunked,
        "chunked wins over content-length");
}

void TestChunked() {
  const std::string raw =
      "4\r\nWiki\r\n5\r\npedia\r\n0\r\nX-Trailer: v\r\n\r\n";
  const ChunkedResult full = DecodeChunked(raw);
  Check(full.status == ParseStatus::kOk, "chunked body completes");
  Check(full.consumed == raw.size(), "chunked consumes all bytes");
  Check(full.payload_bytes == 9, "chunked payload bytes");
  Check(full.raw == raw, "chunked raw bytes preserved for forwarding");
  Check(full.trailers.size() == 1 && full.trailers[0].name == "X-Trailer",
        "chunked trailer parsed");

  const ChunkedResult partial = DecodeChunked(raw.substr(0, raw.size() - 3));
  Check(partial.status == ParseStatus::kNeedMore, "partial chunk needs more");

  const ChunkedResult invalid = DecodeChunked("ZZ\r\nbad\r\n");
  Check(invalid.status == ParseStatus::kInvalid, "invalid chunk size rejected");

  const ChunkedResult extension = DecodeChunked("3;ext=1\r\nabc\r\n0\r\n\r\n");
  Check(extension.status == ParseStatus::kOk && extension.payload_bytes == 3,
        "chunk extension accepted");
}

void TestKeepAlive() {
  RequestHead head;
  head.version = "HTTP/1.1";
  Check(RequestKeepAlive(head), "http1.1 defaults keep-alive");
  head.headers = {{"Connection", "close"}};
  Check(!RequestKeepAlive(head), "connection close disables keep-alive");
  head.version = "HTTP/1.0";
  head.headers.clear();
  Check(!RequestKeepAlive(head), "http1.0 defaults close");
  head.headers = {{"Connection", "keep-alive"}};
  Check(RequestKeepAlive(head), "http1.0 keep-alive honored");

  ResponseHead response;
  response.version = "HTTP/1.1";
  response.headers = {{"Connection", "close"}};
  Check(!ResponseKeepAlive(response), "response close honored");
  response.headers.clear();
  Check(ResponseKeepAlive(response), "response keep-alive default");
}

void TestSerialize() {
  RequestHead head;
  head.method = "POST";
  head.target = "/upload";
  head.version = "HTTP/1.1";
  head.headers = {{"Host", "example.test"},
                  {"Set-Cookie", "a=1"},
                  {"Set-Cookie", "b=2"},
                  {"Content-Length", "3"}};
  const std::string expected =
      "POST /upload HTTP/1.1\r\n"
      "Host: example.test\r\n"
      "Set-Cookie: a=1\r\n"
      "Set-Cookie: b=2\r\n"
      "Content-Length: 3\r\n\r\n";
  Check(SerializeRequestHead(head) == expected,
        "request head serialized byte-identical");

  ResponseHead response;
  response.version = "HTTP/1.1";
  response.status = 200;
  response.reason = "OK";
  response.headers = {{"Content-Type", "text/plain"},
                      {"Content-Length", "2"}};
  Check(SerializeResponseHead(response) ==
            "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n"
            "Content-Length: 2\r\n\r\n",
        "response head serialized byte-identical");
}

}  // namespace

int main() {
  TestRequestHead();
  TestResponseHead();
  TestFraming();
  TestChunked();
  TestKeepAlive();
  TestSerialize();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d http1 check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("HTTP/1 parser checks passed\n");
  return 0;
}