#include "translate.h"

#include <algorithm>
#include <cctype>

namespace aquascope::http2 {
namespace {

std::string Lower(std::string value) {
  std::transform(value.begin(), value.end(), value.begin(),
                 [](unsigned char ch) { return static_cast<char>(std::tolower(ch)); });
  return value;
}

bool ForbiddenRequestHeader(const std::string& name) {
  return name == "connection" || name == "keep-alive" || name == "proxy-connection" ||
         name == "transfer-encoding" || name == "upgrade" || name == "te";
}

bool ForbiddenResponseHeader(const std::string& name) {
  return name == "connection" || name == "keep-alive" || name == "proxy-connection" ||
         name == "transfer-encoding" || name == "upgrade";
}

}  // namespace

bool FromH2Request(const std::vector<HpackHeader>& headers,
                   http1::RequestHead* out, std::string* error) {
  if (out == nullptr) {
    return false;
  }
  std::string method;
  std::string scheme;
  std::string authority;
  std::string path;
  for (const HpackHeader& header : headers) {
    if (!header.name.empty() && header.name[0] == ':') {
      if (header.name == ":method") {
        method = header.value;
      } else if (header.name == ":scheme") {
        scheme = header.value;
      } else if (header.name == ":authority") {
        authority = header.value;
      } else if (header.name == ":path") {
        path = header.value;
      }
      continue;
    }
    if (ForbiddenRequestHeader(header.name)) {
      continue;
    }
    out->headers.push_back({header.name, header.value});
  }
  if (method.empty() || path.empty()) {
    *error = "missing_pseudo_headers";
    return false;
  }
  out->method = method;
  out->version = "HTTP/2";
  out->target = path;
  out->headers.insert(out->headers.begin(), {"Host", authority});
  (void)scheme;
  return true;
}

std::vector<HpackHeader> FromH1Request(const http1::RequestHead& head,
                                       const std::string& scheme,
                                       const std::string& authority) {
  std::vector<HpackHeader> headers;
  headers.push_back({":method", head.method});
  headers.push_back({":scheme", scheme.empty() ? "http" : scheme});
  headers.push_back({":authority", authority});
  headers.push_back({":path", head.target});
  for (const http1::Header& header : head.headers) {
    const std::string name = Lower(header.name);
    if (name == "host" || name == "connection" || name == "keep-alive" ||
        name == "proxy-connection" || name == "transfer-encoding" ||
        name == "upgrade" || name == "te" || name.empty() || name[0] == ':') {
      continue;
    }
    headers.push_back({name, header.value});
  }
  return headers;
}

bool FromH2Response(const std::vector<HpackHeader>& headers,
                    http1::ResponseHead* out, std::string* error) {
  if (out == nullptr) {
    return false;
  }
  int status = 0;
  for (const HpackHeader& header : headers) {
    if (header.name == ":status") {
      status = std::atoi(header.value.c_str());
      continue;
    }
    if (ForbiddenResponseHeader(header.name)) {
      continue;
    }
    out->headers.push_back({header.name, header.value});
  }
  if (status < 100 || status > 999) {
    *error = "invalid_status";
    return false;
  }
  out->version = "HTTP/2";
  out->status = status;
  out->reason = "";
  return true;
}

std::vector<HpackHeader> FromH1Response(const http1::ResponseHead& head) {
  std::vector<HpackHeader> headers;
  headers.push_back({":status", std::to_string(head.status)});
  for (const http1::Header& header : head.headers) {
    const std::string name = Lower(header.name);
    if (name == "connection" || name == "keep-alive" ||
        name == "proxy-connection" || name == "transfer-encoding" ||
        name == "upgrade" || name.empty() || name[0] == ':') {
      continue;
    }
    headers.push_back({name, header.value});
  }
  return headers;
}

}  // namespace aquascope::http2