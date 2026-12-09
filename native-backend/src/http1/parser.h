#ifndef AQUASCOPE_HTTP1_PARSER_H
#define AQUASCOPE_HTTP1_PARSER_H

#include <cstddef>
#include <cstdint>
#include <string>
#include <string_view>
#include <vector>

namespace aquascope::http1 {

struct Header {
  std::string name;
  std::string value;
};

struct RequestHead {
  std::string method;
  std::string target;
  std::string version;
  std::vector<Header> headers;
};

struct ResponseHead {
  std::string version;
  int status = 0;
  std::string reason;
  std::vector<Header> headers;
};

enum class ParseStatus { kOk = 0, kNeedMore = 1, kInvalid = 2 };

ParseStatus ParseRequestHead(std::string_view buffer, std::size_t* consumed,
                             RequestHead* out, std::string* error);

ParseStatus ParseResponseHead(std::string_view buffer, std::size_t* consumed,
                              ResponseHead* out, std::string* error);

std::vector<std::string> HeaderValues(const std::vector<Header>& headers,
                                      const std::string& name);

bool HasHeader(const std::vector<Header>& headers, const std::string& name);

std::string SerializeRequestHead(const RequestHead& head);
std::string SerializeResponseHead(const ResponseHead& head);

enum class BodyKind { kNone = 0, kContentLength = 1, kChunked = 2, kUntilClose = 3 };

struct BodyFraming {
  BodyKind kind = BodyKind::kNone;
  uint64_t length = 0;
};

BodyFraming FramingFromHeaders(const std::vector<Header>& headers,
                               bool is_response);

bool RequestKeepAlive(const RequestHead& head);
bool ResponseKeepAlive(const ResponseHead& head);

struct ChunkedResult {
  ParseStatus status = ParseStatus::kNeedMore;
  std::size_t consumed = 0;
  uint64_t payload_bytes = 0;
  std::string raw;
  std::vector<Header> trailers;
  std::string error;
};

ChunkedResult DecodeChunked(std::string_view buffer);

}  // namespace aquascope::http1

#endif