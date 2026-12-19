#include "surge.h"

#include <algorithm>
#include <cctype>
#include <cstring>
#include <sstream>

#include "../common/match.h"
#include "../http1/parser.h"
#include "../storage/atomic_file.h"

namespace aquascope::interceptors {
namespace {

constexpr std::size_t kMaxRules = 4096;
constexpr std::size_t kMaxPlugins = 64;
constexpr std::size_t kMaxModuleBytes = 512u * 1024u;
constexpr std::size_t kMaxPluginFiles = 1024u * 1024u;

std::string Trim(const std::string& text) {
  std::size_t first = 0;
  while (first < text.size() &&
         std::isspace(static_cast<unsigned char>(text[first]))) {
    ++first;
  }
  std::size_t last = text.size();
  while (last > first &&
         std::isspace(static_cast<unsigned char>(text[last - 1]))) {
    --last;
  }
  return text.substr(first, last - first);
}

std::string Lower(std::string text) {
  for (char& ch : text) {
    ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
  }
  return text;
}

std::string Upper(std::string text) {
  for (char& ch : text) {
    ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));
  }
  return text;
}

std::vector<std::string> Split(const std::string& text, char delimiter) {
  std::vector<std::string> parts;
  std::size_t start = 0;
  while (true) {
    const std::size_t position = text.find(delimiter, start);
    if (position == std::string::npos) {
      parts.push_back(text.substr(start));
      break;
    }
    parts.push_back(text.substr(start, position - start));
    start = position + 1;
  }
  return parts;
}

std::vector<std::string> SplitWhitespace(const std::string& text) {
  std::vector<std::string> parts;
  std::istringstream stream(text);
  std::string token;
  while (stream >> token) {
    parts.push_back(token);
  }
  return parts;
}

bool StartsWith(const std::string& text, const std::string& prefix) {
  return text.size() >= prefix.size() &&
         text.compare(0, prefix.size(), prefix) == 0;
}

bool EndsWith(const std::string& text, const std::string& suffix) {
  return text.size() >= suffix.size() &&
         text.compare(text.size() - suffix.size(), suffix.size(), suffix) == 0;
}

bool SafeRelativePath(const std::string& path) {
  if (path.empty() || path[0] == '/' || path[0] == '\\' ||
      path.find('\\') != std::string::npos) {
    return false;
  }
  if (path.size() > 1 && path[1] == ':') {
    return false;
  }
  for (const std::string& part : Split(path, '/')) {
    if (part.empty() || part == "." || part == "..") {
      return false;
    }
  }
  return true;
}

std::string NormalizeHost(const std::string& host) {
  std::string lowered = Lower(Trim(host));
  if (lowered.size() >= 2 && lowered.front() == '[' &&
      lowered.back() == ']') {
    lowered = lowered.substr(1, lowered.size() - 2);
  }
  if (!lowered.empty() && lowered.back() == '.') {
    lowered.pop_back();
  }
  return lowered;
}

bool ParseUrlParts(const std::string& url, std::string* host, int* port,
                   std::string* scheme) {
  const std::size_t mark = url.find("://");
  if (mark == std::string::npos) {
    return false;
  }
  const std::string scheme_text = Lower(url.substr(0, mark));
  std::size_t start = mark + 3;
  std::size_t end = url.find_first_of("/?#", start);
  if (end == std::string::npos) {
    end = url.size();
  }
  std::string authority = url.substr(start, end - start);
  const std::size_t at = authority.rfind('@');
  if (at != std::string::npos) {
    authority = authority.substr(at + 1);
  }
  std::string host_text;
  int port_number = -1;
  if (!authority.empty() && authority[0] == '[') {
    const std::size_t close = authority.find(']');
    if (close == std::string::npos) {
      return false;
    }
    host_text = authority.substr(1, close - 1);
    if (close + 1 < authority.size() && authority[close + 1] == ':') {
      const std::string port_text = authority.substr(close + 2);
      if (!port_text.empty()) {
        try {
          std::size_t used = 0;
          port_number = std::stoi(port_text, &used);
          if (used != port_text.size() || port_number < 0 ||
              port_number > 65535) {
            return false;
          }
        } catch (...) {
          return false;
        }
      }
    }
  } else {
    const std::size_t colon = authority.rfind(':');
    if (colon != std::string::npos &&
        authority.find(':') == colon) {
      host_text = authority.substr(0, colon);
      const std::string port_text = authority.substr(colon + 1);
      if (!port_text.empty()) {
        try {
          std::size_t used = 0;
          port_number = std::stoi(port_text, &used);
          if (used != port_text.size() || port_number < 0 ||
              port_number > 65535) {
            return false;
          }
        } catch (...) {
          return false;
        }
      }
    } else {
      host_text = authority;
    }
  }
  host_text = NormalizeHost(host_text);
  if (host_text.empty()) {
    return false;
  }
  if (port_number < 0) {
    if (scheme_text == "https") port_number = 443;
    else if (scheme_text == "http") port_number = 80;
  }
  if (host) *host = host_text;
  if (port) *port = port_number;
  if (scheme) *scheme = scheme_text;
  return true;
}

bool ParseIpv4(const std::string& text, unsigned char out[4]) {
  const std::vector<std::string> parts = Split(text, '.');
  if (parts.size() != 4) return false;
  for (std::size_t index = 0; index < 4; ++index) {
    if (parts[index].empty() || parts[index].size() > 3) return false;
    int value = 0;
    for (const char ch : parts[index]) {
      if (ch < '0' || ch > '9') return false;
      value = value * 10 + (ch - '0');
    }
    if (value > 255) return false;
    out[index] = static_cast<unsigned char>(value);
  }
  return true;
}

bool ParseIpv6(const std::string& text, unsigned char out[16]) {
  if (text.empty() || text.find('%') != std::string::npos) return false;
  std::memset(out, 0, 16);
  const std::size_t compression = text.find("::");
  if (compression != std::string::npos &&
      text.find("::", compression + 2) != std::string::npos) {
    return false;
  }
  const std::string left = compression == std::string::npos
                               ? text
                               : text.substr(0, compression);
  const std::string right = compression == std::string::npos
                                ? std::string()
                                : text.substr(compression + 2);
  auto parse_groups = [](const std::string& part, std::vector<int>* groups,
                         bool allow_ipv4_tail) {
    if (part.empty()) return true;
    const std::vector<std::string> pieces = Split(part, ':');
    for (std::size_t index = 0; index < pieces.size(); ++index) {
      const std::string& piece = pieces[index];
      if (piece.empty() || piece.size() > 4) return false;
      if (piece.find('.') != std::string::npos) {
        if (!allow_ipv4_tail || index + 1 != pieces.size()) return false;
        unsigned char ipv4[4] = {};
        if (!ParseIpv4(piece, ipv4)) return false;
        groups->push_back((static_cast<int>(ipv4[0]) << 8) | ipv4[1]);
        groups->push_back((static_cast<int>(ipv4[2]) << 8) | ipv4[3]);
        continue;
      }
      int value = 0;
      for (const char ch : piece) {
        if (!std::isxdigit(static_cast<unsigned char>(ch))) return false;
        value = value * 16 + (std::isdigit(static_cast<unsigned char>(ch))
                                  ? ch - '0'
                                  : Lower(std::string(1, ch))[0] - 'a' + 10);
      }
      groups->push_back(value);
    }
    return true;
  };
  std::vector<int> left_groups, right_groups;
  if (!parse_groups(left, &left_groups, compression == std::string::npos) ||
      !parse_groups(right, &right_groups, true)) {
    return false;
  }
  if (compression == std::string::npos) {
    if (left_groups.size() != 8) return false;
  } else if (left_groups.size() + right_groups.size() > 7) {
    return false;
  }
  std::vector<int> groups = left_groups;
  const std::size_t zeros = compression == std::string::npos
                                ? 0
                                : 8 - left_groups.size() - right_groups.size();
  groups.insert(groups.end(), zeros, 0);
  groups.insert(groups.end(), right_groups.begin(), right_groups.end());
  if (groups.size() != 8) return false;
  for (std::size_t index = 0; index < 8; ++index) {
    out[index * 2] = static_cast<unsigned char>((groups[index] >> 8) & 0xff);
    out[index * 2 + 1] = static_cast<unsigned char>(groups[index] & 0xff);
  }
  return true;
}

bool PrefixMatch(const unsigned char* address, const unsigned char* network,
                 int prefix, int bits) {
  if (prefix < 0 || prefix > bits) return false;
  const int full_bytes = prefix / 8;
  const int remaining = prefix % 8;
  for (int index = 0; index < full_bytes; ++index) {
    if (address[index] != network[index]) return false;
  }
  if (remaining > 0) {
    const unsigned char mask =
        static_cast<unsigned char>(0xff << (8 - remaining));
    if ((address[full_bytes] & mask) != (network[full_bytes] & mask)) {
      return false;
    }
  }
  return true;
}

bool ParseCidr(const std::string& text, bool ipv6, unsigned char network[16],
               int* prefix) {
  const std::size_t slash = text.find('/');
  const std::string address = slash == std::string::npos
                                  ? text
                                  : text.substr(0, slash);
  int parsed_prefix = ipv6 ? 128 : 32;
  if (slash != std::string::npos) {
    const std::string prefix_text = text.substr(slash + 1);
    if (prefix_text.empty() || prefix_text.size() > 3) return false;
    parsed_prefix = 0;
    for (const char ch : prefix_text) {
      if (ch < '0' || ch > '9') return false;
      parsed_prefix = parsed_prefix * 10 + (ch - '0');
    }
  }
  if (ipv6) {
    if (parsed_prefix < 0 || parsed_prefix > 128) return false;
    if (!ParseIpv6(address, network)) return false;
  } else {
    if (parsed_prefix < 0 || parsed_prefix > 32) return false;
    std::memset(network, 0, 16);
    if (!ParseIpv4(address, network)) return false;
  }
  *prefix = parsed_prefix;
  return true;
}

bool ParsePortRange(const std::string& text, int* low, int* high) {
  const std::size_t dash = text.find('-');
  const std::string first = dash == std::string::npos ? text : text.substr(0, dash);
  const std::string second = dash == std::string::npos ? text : text.substr(dash + 1);
  auto parse_port = [](const std::string& value, int* out) {
    if (value.empty() || value.size() > 5) return false;
    int parsed = 0;
    for (const char ch : value) {
      if (ch < '0' || ch > '9') return false;
      parsed = parsed * 10 + (ch - '0');
    }
    if (parsed < 0 || parsed > 65535) return false;
    *out = parsed;
    return true;
  };
  int first_port = 0, second_port = 0;
  if (!parse_port(first, &first_port)) return false;
  if (!parse_port(second, &second_port)) return false;
  if (second_port < first_port) return false;
  *low = first_port;
  *high = second_port;
  return true;
}

bool ParseRuleType(const std::string& text, SurgeMatchType* type) {
  std::string key = Lower(Trim(text));
  std::replace(key.begin(), key.end(), '_', '-');
  if (key == "domain") *type = SurgeMatchType::kDomain;
  else if (key == "domain-suffix") *type = SurgeMatchType::kDomainSuffix;
  else if (key == "domain-keyword") *type = SurgeMatchType::kDomainKeyword;
  else if (key == "ip-cidr") *type = SurgeMatchType::kIpCidr;
  else if (key == "ip-cidr6") *type = SurgeMatchType::kIpCidr6;
  else if (key == "url-regex") *type = SurgeMatchType::kUrlRegex;
  else if (key == "user-agent") *type = SurgeMatchType::kUserAgent;
  else if (key == "dest-port") *type = SurgeMatchType::kDestPort;
  else if (key == "final") *type = SurgeMatchType::kFinal;
  else return false;
  return true;
}

std::string TypeName(SurgeMatchType type) {
  switch (type) {
    case SurgeMatchType::kDomain: return "DOMAIN";
    case SurgeMatchType::kDomainSuffix: return "DOMAIN-SUFFIX";
    case SurgeMatchType::kDomainKeyword: return "DOMAIN-KEYWORD";
    case SurgeMatchType::kIpCidr: return "IP-CIDR";
    case SurgeMatchType::kIpCidr6: return "IP-CIDR6";
    case SurgeMatchType::kUrlRegex: return "URL-REGEX";
    case SurgeMatchType::kUserAgent: return "USER-AGENT";
    case SurgeMatchType::kDestPort: return "DEST-PORT";
    case SurgeMatchType::kFinal: return "FINAL";
  }
  return "DOMAIN";
}

bool ParsePolicy(const std::string& text, std::string* name, SurgePolicy* policy) {
  const std::string cleaned = Trim(text);
  if (cleaned.empty()) return false;
  const std::string upper = Upper(cleaned);
  *name = upper;
  if (upper == "DIRECT") *policy = SurgePolicy::kDirect;
  else if (upper == "PROXY") *policy = SurgePolicy::kProxy;
  else if (upper == "REJECT") *policy = SurgePolicy::kReject;
  else if (upper == "REJECT-DROP") *policy = SurgePolicy::kRejectDrop;
  else if (upper == "REJECT-TINYGIF") *policy = SurgePolicy::kReject;
  else *policy = SurgePolicy::kProxy;  // Named proxy group: pass through.
  return true;
}

bool CompileRegex(const std::string& pattern,
                  std::shared_ptr<std::regex>* out) {
  if (pattern.empty() || pattern.size() > 4096) return false;
  try {
    *out = std::make_shared<std::regex>(
        pattern, std::regex::ECMAScript | std::regex::icase);
  } catch (const std::regex_error&) {
    return false;
  }
  return true;
}

std::string HeaderValue(const std::vector<aquascope::http1::Header>& headers,
                        const std::string& name) {
  const std::string wanted = Lower(name);
  for (const auto& header : headers) {
    if (Lower(header.name) == wanted) return header.value;
  }
  return std::string();
}

void SetHeader(std::vector<aquascope::http1::Header>* headers,
               const std::string& name, const std::string& value) {
  const std::string wanted = Lower(name);
  headers->erase(
      std::remove_if(headers->begin(), headers->end(),
                     [&](const aquascope::http1::Header& header) {
                       return Lower(header.name) == wanted;
                     }),
      headers->end());
  headers->push_back({name, value});
}

void AddHeader(std::vector<aquascope::http1::Header>* headers,
               const std::string& name, const std::string& value) {
  headers->push_back({name, value});
}

void DeleteHeader(std::vector<aquascope::http1::Header>* headers,
                  const std::string& name) {
  const std::string wanted = Lower(name);
  headers->erase(
      std::remove_if(headers->begin(), headers->end(),
                     [&](const aquascope::http1::Header& header) {
                       return Lower(header.name) == wanted;
                     }),
      headers->end());
}

json::Value HeadersToJson(
    const std::vector<aquascope::http1::Header>& headers) {
  auto object = json::Value::Object();
  for (const auto& header : headers) {
    object.Set(header.name, json::Value::String(header.value));
  }
  return object;
}

bool HeadersFromJson(const json::Value& value,
                     std::vector<aquascope::http1::Header>* headers) {
  if (!value.IsObject()) return false;
  headers->clear();
  for (const auto& entry : value.object) {
    if (!entry.second.IsString()) return false;
    headers->push_back({entry.first, entry.second.string_value});
  }
  return true;
}

std::string ContentTypeFor(const std::string& path) {
  const std::size_t dot = path.rfind('.');
  const std::string extension =
      dot == std::string::npos ? std::string() : Lower(path.substr(dot));
  if (extension == ".json") return "application/json";
  if (extension == ".html" || extension == ".htm") return "text/html; charset=utf-8";
  if (extension == ".js") return "application/javascript; charset=utf-8";
  if (extension == ".css") return "text/css; charset=utf-8";
  if (extension == ".xml") return "application/xml";
  if (extension == ".txt") return "text/plain; charset=utf-8";
  if (extension == ".png") return "image/png";
  if (extension == ".jpg" || extension == ".jpeg") return "image/jpeg";
  if (extension == ".gif") return "image/gif";
  if (extension == ".svg") return "image/svg+xml";
  if (extension == ".webp") return "image/webp";
  return "application/octet-stream";
}

// Synthetic responses are written into the capture and the UI, so they need
// the same reason phrase a real origin would send. Unknown codes keep an empty
// reason rather than the misleading "OK".
std::string ReasonForStatus(int status) {
  switch (status) {
    case 200: return "OK";
    case 201: return "Created";
    case 202: return "Accepted";
    case 204: return "No Content";
    case 301: return "Moved Permanently";
    case 302: return "Found";
    case 303: return "See Other";
    case 304: return "Not Modified";
    case 307: return "Temporary Redirect";
    case 308: return "Permanent Redirect";
    case 400: return "Bad Request";
    case 401: return "Unauthorized";
    case 403: return "Forbidden";
    case 404: return "Not Found";
    case 405: return "Method Not Allowed";
    case 429: return "Too Many Requests";
    case 500: return "Internal Server Error";
    case 502: return "Bad Gateway";
    case 503: return "Service Unavailable";
    default: return std::string();
  }
}

// A script with `requires-body=true` must not run on a request/response whose
// body was declared but is not actually buffered. Aquascope always buffers the
// whole message before the hook runs, so this guard only fires on the degraded
// path (for example a body that was dropped before interception); the flag is
// therefore an availability check, not a streaming delay.
bool DeclaresBody(const std::vector<aquascope::http1::Header>& headers) {
  for (const auto& header : headers) {
    const std::string name = Lower(header.name);
    if (name == "transfer-encoding") {
      if (Lower(Trim(header.value)) != "identity") return true;
    } else if (name == "content-length") {
      try {
        std::size_t used = 0;
        const long long length = std::stoll(Trim(header.value), &used);
        if (used == Trim(header.value).size() && length > 0) return true;
      } catch (...) {
        // A malformed length is not proof of a body; let the script run.
      }
    }
  }
  return false;
}

bool DeclaresResponseBody(const Exchange& exchange) {
  // One predicate for every status that cannot carry a payload, so the
  // script gate and the protocol framing never disagree about 205.
  if (aquascope::http1::StatusForbidsBody(exchange.status))
    return false;
  return DeclaresBody(exchange.response_headers);
}

const char* kSurgePrelude = R"JS(
var $request = __request.request || __request;
var $response = __request.response;
var $argument = __request.argument || "";
function $done(value) {
  var result = (value === undefined || value === null) ? {} : value;
  var text = JSON.stringify(result);
  globalThis.__scriptResult = text === undefined ? '{}' : text;
}
var $persistentStore = {
  read: function(key) {
    try {
      var file = File('surge_store.json');
      if (!file.existsSync()) return null;
      var all = JSON.parse(file.readAsStringSync() || '{}');
      if (!all || typeof all !== 'object') return null;
      return Object.prototype.hasOwnProperty.call(all, String(key)) ? all[String(key)] : null;
    } catch (error) {
      return null;
    }
  },
  write: function(value, key) {
    try {
      var file = File('surge_store.json');
      var all = {};
      if (file.existsSync()) {
        try { all = JSON.parse(file.readAsStringSync() || '{}'); } catch (error) { all = {}; }
      }
      if (!all || typeof all !== 'object') all = {};
      all[String(key)] = String(value);
      file.writeAsStringSync(JSON.stringify(all));
      return true;
    } catch (error) {
      return false;
    }
  }
};
var $notification = {
  post: function(title, subtitle, body) {
    console.log('[notification]', title || '', subtitle || '', body || '');
  }
};
function __surgeFetch(method, options, callback) {
  try {
    var url = typeof options === 'string' ? options : options.url;
    var init = { method: method };
    if (options && typeof options === 'object') {
      if (options.headers) init.headers = options.headers;
      if (options.body !== undefined && options.body !== null) {
        init.body = typeof options.body === 'string' ? options.body : JSON.stringify(options.body);
      }
    }
    var response = fetch(url, init);
    if (typeof callback === 'function') {
      callback(null, { status: response.statusCode, statusCode: response.statusCode, headers: response.headers }, response.body);
    }
  } catch (error) {
    if (typeof callback === 'function') {
      callback(String(error && error.message ? error.message : error), null, null);
    }
  }
}
var $httpClient = {
  get: function(options, callback) { __surgeFetch('GET', options, callback); },
  post: function(options, callback) { __surgeFetch('POST', options, callback); },
  put: function(options, callback) { __surgeFetch('PUT', options, callback); },
  delete: function(options, callback) { __surgeFetch('DELETE', options, callback); }
};
)JS";

json::Value BuildScriptInput(const Exchange& exchange, bool response,
                             const std::string& argument) {
  auto input = json::Value::Object();
  auto request = json::Value::Object();
  request.Set("url", json::Value::String(exchange.url));
  request.Set("method", json::Value::String(exchange.method));
  request.Set("headers", HeadersToJson(exchange.request_headers));
  request.Set("body", json::Value::String(exchange.request_body));
  input.Set("request", request);
  if (response) {
    auto resp = json::Value::Object();
    resp.Set("status", json::Value::Integer(exchange.status));
    resp.Set("statusCode", json::Value::Integer(exchange.status));
    resp.Set("headers", HeadersToJson(exchange.response_headers));
    resp.Set("body", json::Value::String(exchange.response_body));
    input.Set("response", resp);
  }
  input.Set("argument", json::Value::String(argument));
  return input;
}

bool ApplyScriptResult(const json::Value& changed, bool response,
                       bool body_available, Exchange* exchange) {
  if (!changed.IsObject()) return false;
  const json::Value* body = &changed;
  if (const json::Value* inner = changed.Find("response");
      inner != nullptr && inner->IsObject()) {
    body = inner;
  }
  if (!response) {
    const json::Value* method = body->Find("method");
    const json::Value* url = body->Find("url");
    const json::Value* headers = body->Find("headers");
    const json::Value* content = body->Find("body");
    if (method != nullptr && method->IsString() && !method->string_value.empty()) {
      exchange->method = method->string_value;
    }
    if (url != nullptr && url->IsString() && !url->string_value.empty()) {
      exchange->url = url->string_value;
    }
    if (headers != nullptr && headers->IsObject()) {
      std::vector<aquascope::http1::Header> parsed;
      if (HeadersFromJson(*headers, &parsed)) {
        exchange->request_headers = std::move(parsed);
      }
    }
    if (content != nullptr && content->IsString()) {
      // A header-phase script runs before the client body is read. Its body is
      // recorded as a replacement: the transport still drains the client bytes
      // to keep the connection usable, then forwards only this body and
      // rewrites Content-Length to match.
      exchange->request_body = content->string_value;
      if (!body_available) exchange->request_body_replaced = true;
    }
    return false;
  }
  const json::Value* status = body->Find("status");
  if (status == nullptr) status = body->Find("statusCode");
  if (status != nullptr && status->IsNumber()) {
    const int64_t code = status->AsInt(exchange->status);
    if (code >= 100 && code <= 599) {
      exchange->status = static_cast<int>(code);
    }
  }
  if (const json::Value* headers = body->Find("headers");
      headers != nullptr && headers->IsObject()) {
    std::vector<aquascope::http1::Header> parsed;
    if (HeadersFromJson(*headers, &parsed)) {
      exchange->response_headers = std::move(parsed);
    }
  }
  if (const json::Value* content = body->Find("body");
      content != nullptr && content->IsString()) {
    exchange->response_body = content->string_value;
  }
  return false;
}

bool ApplySyntheticResponse(const json::Value& changed, Exchange* exchange) {
  if (!changed.IsObject()) return false;
  const json::Value* inner = changed.Find("response");
  if (inner == nullptr || !inner->IsObject()) return false;
  const json::Value* status = inner->Find("status");
  if (status == nullptr) status = inner->Find("statusCode");
  int code = 200;
  if (status != nullptr && status->IsNumber()) {
    const int64_t parsed = status->AsInt(200);
    if (parsed >= 100 && parsed <= 599) code = static_cast<int>(parsed);
  }
  exchange->status = code;
  exchange->response_reason = ReasonForStatus(code);
  exchange->response_headers.clear();
  if (const json::Value* headers = inner->Find("headers");
      headers != nullptr && headers->IsObject()) {
    std::vector<aquascope::http1::Header> parsed;
    if (HeadersFromJson(*headers, &parsed)) {
      exchange->response_headers = std::move(parsed);
    }
  }
  if (const json::Value* body = inner->Find("body");
      body != nullptr && body->IsString()) {
    exchange->response_body = body->string_value;
  } else if (body != nullptr && body->IsObject()) {
    exchange->response_body = json::Serialize(*body);
    if (HeaderValue(exchange->response_headers, "Content-Type").empty()) {
      exchange->response_headers.push_back(
          {"Content-Type", "application/json"});
    }
  } else {
    exchange->response_body.clear();
  }
  exchange->synthetic_response = true;
  return true;
}

bool RunSurgeScript(const SurgeTable& table, const SurgeScript& script,
                    const Exchange& exchange, bool response,
                    const script::FetchHandler& fetch,
                    const script::RequestFetchHandler& request_fetch,
                    std::string* output) {
  if (script.source.empty()) return false;
  std::string source = kSurgePrelude;
  source += "\n";
  source += script.source;
  source += "\n";
  script::ScriptHost host(table.support_root(), {}, fetch);
  if (request_fetch) host.SetRequestFetchHandler(request_fetch);
  const json::Value input =
      BuildScriptInput(exchange, response, script.argument);
  auto result = host.Run(source, json::Serialize(input), exchange.cancelled);
  if (!result.ok || result.output.empty()) return false;
  *output = result.output;
  return true;
}

}  // namespace

bool ParseSurgeRuleLine(const std::string& line, SurgeRule* out,
                        std::string* error) {
  if (out == nullptr) return false;
  const std::string cleaned = Trim(line);
  if (cleaned.empty() || cleaned[0] == '#' || cleaned[0] == ';') return false;
  const std::vector<std::string> raw_parts = Split(cleaned, ',');
  std::vector<std::string> parts;
  for (const auto& part : raw_parts) parts.push_back(Trim(part));
  if (parts.size() < 2) {
    if (error) *error = "invalid_argument";
    return false;
  }
  SurgeRule rule;
  if (!ParseRuleType(parts[0], &rule.type)) {
    if (error) *error = "invalid_argument";
    return false;
  }
  std::size_t policy_index = 2;
  if (rule.type == SurgeMatchType::kFinal) {
    rule.value.clear();
    policy_index = 1;
  } else {
    rule.value = parts[1];
    if (rule.value.empty()) {
      if (error) *error = "invalid_argument";
      return false;
    }
  }
  if (policy_index >= parts.size() ||
      !ParsePolicy(parts[policy_index], &rule.policy_name, &rule.policy)) {
    if (error) *error = "invalid_argument";
    return false;
  }
  for (std::size_t index = policy_index + 1; index < parts.size(); ++index) {
    const std::string option = Lower(parts[index]);
    if (option == "no-resolve") rule.no_resolve = true;
  }
  if (rule.type == SurgeMatchType::kIpCidr) {
    unsigned char network[16] = {};
    if (!ParseCidr(rule.value, false, network, &rule.prefix)) {
      if (error) *error = "invalid_argument";
      return false;
    }
    std::memcpy(rule.network, network, 4);
  } else if (rule.type == SurgeMatchType::kIpCidr6) {
    unsigned char network[16] = {};
    if (!ParseCidr(rule.value, true, network, &rule.prefix)) {
      if (error) *error = "invalid_argument";
      return false;
    }
    std::memcpy(rule.network, network, 16);
  } else if (rule.type == SurgeMatchType::kUrlRegex) {
    if (!CompileRegex(rule.value, &rule.url_regex)) {
      if (error) *error = "invalid_argument";
      return false;
    }
  } else if (rule.type == SurgeMatchType::kDestPort) {
    if (!ParsePortRange(rule.value, &rule.port_low, &rule.port_high)) {
      if (error) *error = "invalid_argument";
      return false;
    }
  } else if (rule.type == SurgeMatchType::kDomain ||
             rule.type == SurgeMatchType::kDomainSuffix ||
             rule.type == SurgeMatchType::kDomainKeyword) {
    rule.value = Lower(rule.value);
    if (rule.type == SurgeMatchType::kDomainSuffix && !rule.value.empty() &&
        rule.value.front() == '.') {
      rule.value.erase(0, 1);
    }
  }
  rule.name = TypeName(rule.type);
  if (rule.type != SurgeMatchType::kFinal) {
    rule.name += "," + rule.value;
  }
  *out = std::move(rule);
  return true;
}

bool ParseSurgeModule(const std::string& text, const std::string& plugin_name,
                      SurgePlugin* out, std::string* error) {
  if (out == nullptr) return false;
  if (text.size() > kMaxModuleBytes) {
    if (error) *error = "invalid_argument";
    return false;
  }
  SurgePlugin plugin;
  plugin.name = plugin_name;
  std::string section;
  const std::vector<std::string> lines = Split(text, '\n');
  for (const std::string& raw : lines) {
    std::string line = raw;
    if (!line.empty() && line.back() == '\r') line.pop_back();
    line = Trim(line);
    if (line.empty()) continue;
    if (StartsWith(line, "#!")) {
      const std::size_t equals = line.find('=');
      if (equals != std::string::npos) {
        const std::string key = Lower(Trim(line.substr(2, equals - 2)));
        const std::string value = Trim(line.substr(equals + 1));
        if (key == "name" && plugin.name.empty()) plugin.name = value;
        if (key == "desc") plugin.description = value;
      }
      continue;
    }
    if (line[0] == '#' || line[0] == ';') continue;
    if (line.front() == '[' && line.back() == ']') {
      section = Lower(Trim(line.substr(1, line.size() - 2)));
      continue;
    }
    if (section == "rule") {
      SurgeRule rule;
      if (!ParseSurgeRuleLine(line, &rule, error)) return false;
      rule.name = plugin.name.empty() ? rule.name
                                      : plugin.name + " " + rule.name;
      plugin.rules.push_back(std::move(rule));
    } else if (section == "url rewrite") {
      const std::vector<std::string> tokens = SplitWhitespace(line);
      if (tokens.size() < 2 || tokens.size() > 3) {
        if (error) *error = "invalid_argument";
        return false;
      }
      SurgeUrlRewrite rewrite;
      if (!CompileRegex(tokens[0], &rewrite.pattern)) {
        if (error) *error = "invalid_argument";
        return false;
      }
      rewrite.target = tokens[1];
      if (!StartsWith(rewrite.target, "http://") &&
          !StartsWith(rewrite.target, "https://")) {
        if (error) *error = "invalid_argument";
        return false;
      }
      if (tokens.size() == 3) {
        try {
          std::size_t used = 0;
          rewrite.status = std::stoi(tokens[2], &used);
          if (used != tokens[2].size()) throw std::invalid_argument("status");
        } catch (...) {
          if (error) *error = "invalid_argument";
          return false;
        }
      }
      if (rewrite.status != 301 && rewrite.status != 302 &&
          rewrite.status != 303 && rewrite.status != 307 &&
          rewrite.status != 308) {
        if (error) *error = "invalid_argument";
        return false;
      }
      plugin.rewrites.push_back(std::move(rewrite));
    } else if (section == "map local") {
      const std::vector<std::string> tokens = SplitWhitespace(line);
      if (tokens.size() < 2) {
        if (error) *error = "invalid_argument";
        return false;
      }
      SurgeMapLocal mapped;
      if (!CompileRegex(tokens[0], &mapped.pattern) ||
          !SafeRelativePath(tokens[1])) {
        if (error) *error = "invalid_argument";
        return false;
      }
      mapped.path = tokens[1];
      for (std::size_t index = 2; index < tokens.size(); ++index) {
        std::string token = tokens[index];
        if (StartsWith(Lower(token), "status=")) {
          token = token.substr(7);
        } else if (Lower(token).rfind("data-type=", 0) == 0 ||
                   Lower(token).rfind("header=", 0) == 0) {
          continue;
        }
        try {
          std::size_t used = 0;
          const int status = std::stoi(token, &used);
          if (used != token.size() || status < 100 || status > 599) {
            throw std::invalid_argument("status");
          }
          mapped.status = status;
        } catch (...) {
          if (error) *error = "invalid_argument";
          return false;
        }
      }
      plugin.maps.push_back(std::move(mapped));
    } else if (section == "header rewrite") {
      const std::vector<std::string> tokens = SplitWhitespace(line);
      if (tokens.size() < 4) {
        if (error) *error = "invalid_argument";
        return false;
      }
      SurgeHeaderRewrite rewrite;
      if (!CompileRegex(tokens[0], &rewrite.pattern)) {
        if (error) *error = "invalid_argument";
        return false;
      }
      const std::string phase = Lower(tokens[1]);
      if (phase == "http-response") rewrite.response = true;
      else if (phase != "http-request") {
        if (error) *error = "invalid_argument";
        return false;
      }
      rewrite.action = Lower(tokens[2]);
      if (rewrite.action != "set-header" && rewrite.action != "add-header" &&
          rewrite.action != "del-header") {
        if (error) *error = "invalid_argument";
        return false;
      }
      rewrite.name = tokens[3];
      for (std::size_t index = 4; index < tokens.size(); ++index) {
        if (!rewrite.value.empty()) rewrite.value += " ";
        rewrite.value += tokens[index];
      }
      // An empty value stays legal for Surge (`set-header X-Empty ""`), so the
      // parser does not require one; `del-header` ignores any trailing tokens.
      plugin.header_rewrites.push_back(std::move(rewrite));
    } else if (section == "script") {
      const std::vector<std::string> tokens = SplitWhitespace(line);
      if (tokens.size() < 3) {
        if (error) *error = "invalid_argument";
        return false;
      }
      SurgeScript script;
      const std::string phase = Lower(tokens[0]);
      if (phase == "http-response") script.response = true;
      else if (phase != "http-request") {
        if (error) *error = "invalid_argument";
        return false;
      }
      if (!CompileRegex(tokens[1], &script.pattern)) {
        if (error) *error = "invalid_argument";
        return false;
      }
      std::string params;
      for (std::size_t index = 2; index < tokens.size(); ++index) {
        if (!params.empty()) params += " ";
        params += tokens[index];
      }
      for (const std::string& raw_param : Split(params, ',')) {
        const std::string param = Trim(raw_param);
        if (param.empty()) continue;
        const std::size_t equals = param.find('=');
        const std::string key =
            Lower(Trim(equals == std::string::npos ? param
                                                   : param.substr(0, equals)));
        const std::string value =
            equals == std::string::npos ? std::string()
                                        : Trim(param.substr(equals + 1));
        if (key == "script-path") {
          script.script_path = value;
        } else if (key == "argument") {
          script.argument = value;
        } else if (key == "requires-body") {
          script.requires_body = Lower(value) == "true" || value == "1";
        }
      }
      if (script.script_path.empty() || !SafeRelativePath(script.script_path)) {
        if (error) *error = "invalid_argument";
        return false;
      }
      plugin.scripts.push_back(std::move(script));
    } else if (section == "mitm") {
      const std::size_t equals = line.find('=');
      if (equals != std::string::npos) {
        const std::string key = Lower(Trim(line.substr(0, equals)));
        if (key == "hostname") {
          for (const std::string& host :
               Split(line.substr(equals + 1), ',')) {
            std::string cleaned_host = Lower(Trim(host));
            // Community modules frequently write `%APPEND%`; it is a directive,
            // not part of the pattern. A leading '-' marks a module exclusion.
            if (cleaned_host.rfind("%append%", 0) == 0) {
              cleaned_host = Trim(cleaned_host.substr(8));
            }
            if (cleaned_host.empty() || cleaned_host == "-") continue;
            plugin.mitm_hostnames.push_back(cleaned_host);
          }
        }
      }
    }
    // Other Surge sections (General, Body Rewrite, Host, Panel, ...) are
    // ignored; the supported subset is documented in the feature guide.
  }
  *out = std::move(plugin);
  return true;
}

bool SurgeTable::Load(const json::Value& surge_document,
                      const json::Value& plugin_document,
                      const std::string& support_root, SurgeTable* out,
                      std::string* error) {
  // Rule documents reach the engine in two shapes: the persisted form uses
  // `list`, while the MCP rule service hands over `rules`. Both must load, or a
  // successfully created surge rule/plugin would be reported as committed and
  // then silently never applied.
  auto entries = [](const json::Value& document) -> const json::Value* {
    const json::Value* list = document.Find("list");
    if (list != nullptr && list->IsArray()) return list;
    const json::Value* rules = document.Find("rules");
    return rules != nullptr && rules->IsArray() ? rules : nullptr;
  };
  if (out == nullptr || !surge_document.IsObject() ||
      !plugin_document.IsObject()) {
    if (error) *error = "invalid_argument";
    return false;
  }
  SurgeTable table;
  table.root_ = support_root;
  const json::Value* enabled = surge_document.Find("enabled");
  table.enabled_ = enabled == nullptr || enabled->AsBool(true);

  // Named rule sets declared inside the surge document. RULE-SET expands in
  // place at load time so matching stays a flat first-match-wins scan.
  std::vector<std::pair<std::string, std::vector<SurgeRule>>> rule_sets;
  if (const json::Value* sets = surge_document.Find("ruleSets");
      sets != nullptr && sets->IsObject()) {
    for (const auto& entry : sets->object) {
      std::vector<SurgeRule> parsed_set;
      std::vector<std::string> lines;
      if (entry.second.IsArray()) {
        for (const auto& line : entry.second.array) {
          if (line.IsString()) lines.push_back(line.string_value);
        }
      } else if (entry.second.IsString()) {
        lines = Split(entry.second.string_value, '\n');
      } else {
        if (error) *error = "invalid_argument";
        return false;
      }
      for (const std::string& line : lines) {
        const std::string cleaned = Trim(line);
        if (cleaned.empty() || cleaned[0] == '#' || cleaned[0] == ';') continue;
        std::vector<std::string> parts;
        for (const std::string& part : Split(cleaned, ',')) {
          parts.push_back(Trim(part));
        }
        std::string rule_line = cleaned;
        if (parts.size() == 2) rule_line += ",DIRECT";
        SurgeRule rule;
        if (!ParseSurgeRuleLine(rule_line, &rule, error)) return false;
        parsed_set.push_back(std::move(rule));
      }
      rule_sets.emplace_back(Lower(Trim(entry.first)), std::move(parsed_set));
    }
  }

  auto append_rule = [&](SurgeRule rule, const std::string& name) {
    if (!name.empty()) rule.name = name;
    if (table.rules_.size() >= kMaxRules) return false;
    table.rules_.push_back(std::move(rule));
    return true;
  };

  if (table.enabled_) {
    const json::Value* list = entries(surge_document);
    if (list != nullptr && list->IsArray()) {
      for (const json::Value& item : list->array) {
        if (!item.IsObject()) continue;
        const json::Value* item_enabled = item.Find("enabled");
        if (item_enabled != nullptr && !item_enabled->AsBool(true)) continue;
        const std::string type_text = item.Find("type") && item.Find("type")->IsString()
                                          ? item.Find("type")->string_value
                                          : std::string();
        const std::string value_text = item.Find("value") && item.Find("value")->IsString()
                                           ? item.Find("value")->string_value
                                           : std::string();
        const std::string policy_text = item.Find("policy") && item.Find("policy")->IsString()
                                            ? item.Find("policy")->string_value
                                            : std::string();
        const std::string name_text = item.Find("name") && item.Find("name")->IsString()
                                          ? item.Find("name")->string_value
                                          : std::string();
        std::string type_key = Lower(Trim(type_text));
        std::replace(type_key.begin(), type_key.end(), '_', '-');
        if (type_key == "rule-set") {
          const std::string wanted = Lower(Trim(value_text));
          const auto found = std::find_if(
              rule_sets.begin(), rule_sets.end(),
              [&](const auto& entry) { return entry.first == wanted; });
          if (found == rule_sets.end()) {
            if (error) *error = "invalid_argument";
            return false;
          }
          std::string policy_name;
          SurgePolicy policy = SurgePolicy::kDirect;
          if (!ParsePolicy(policy_text, &policy_name, &policy)) {
            if (error) *error = "invalid_argument";
            return false;
          }
          for (SurgeRule rule : found->second) {
            rule.policy_name = policy_name;
            rule.policy = policy;
            if (!append_rule(std::move(rule),
                             name_text.empty() ? std::string() : name_text)) {
              if (error) *error = "invalid_argument";
              return false;
            }
          }
          continue;
        }
        std::string line = Upper(Trim(type_text));
        if (type_key == "final") {
          line = "FINAL," + policy_text;
        } else {
          line += "," + value_text + "," + policy_text;
        }
        SurgeRule rule;
        if (!ParseSurgeRuleLine(line, &rule, error)) return false;
        if (const json::Value* no_resolve = item.Find("noResolve");
            no_resolve != nullptr && no_resolve->IsBool()) {
          rule.no_resolve = no_resolve->bool_value;
        } else if (const json::Value* no_resolve = item.Find("no_resolve");
                   no_resolve != nullptr && no_resolve->IsBool()) {
          rule.no_resolve = no_resolve->bool_value;
        }
        if (!append_rule(std::move(rule), name_text)) {
          if (error) *error = "invalid_argument";
          return false;
        }
      }
    }
  }

  const json::Value* plugins_enabled = plugin_document.Find("enabled");
  const bool plugins_on =
      plugins_enabled == nullptr || plugins_enabled->AsBool(true);
  const json::Value* plugin_list = entries(plugin_document);
  if (plugins_on && plugin_list != nullptr && plugin_list->IsArray()) {
    for (const json::Value& item : plugin_list->array) {
      if (!item.IsObject()) continue;
      const json::Value* item_enabled = item.Find("enabled");
      if (item_enabled != nullptr && !item_enabled->AsBool(true)) continue;
      if (table.plugins_.size() >= kMaxPlugins) {
        if (error) *error = "invalid_argument";
        return false;
      }
      const json::Value* module_value = item.Find("module");
      if (module_value == nullptr || !module_value->IsString() ||
          module_value->string_value.empty()) {
        if (error) *error = "invalid_argument";
        return false;
      }
      std::string fallback_name =
          item.Find("name") && item.Find("name")->IsString()
              ? item.Find("name")->string_value
              : std::string();
      SurgePlugin plugin;
      if (!ParseSurgeModule(module_value->string_value, fallback_name,
                            &plugin, error)) {
        return false;
      }
      if (item.Find("name") && item.Find("name")->IsString() &&
          !item.Find("name")->string_value.empty()) {
        plugin.name = item.Find("name")->string_value;
      }
      if (item.Find("description") && item.Find("description")->IsString() &&
          !item.Find("description")->string_value.empty()) {
        plugin.description = item.Find("description")->string_value;
      }
      plugin.id = item.Find("id") && item.Find("id")->IsString()
                      ? item.Find("id")->string_value
                      : plugin.name;
      // Resolve script sources from the plugin's embedded files map first,
      // then from the support root with a traversal-safe relative path.
      const json::Value* files = item.Find("files");
      std::size_t total_file_bytes = 0;
      if (files != nullptr) {
        if (!files->IsObject()) {
          if (error) *error = "invalid_argument";
          return false;
        }
        for (const auto& entry : files->object) {
          if (!entry.second.IsString()) {
            if (error) *error = "invalid_argument";
            return false;
          }
          total_file_bytes += entry.second.string_value.size();
        }
        if (total_file_bytes > kMaxPluginFiles) {
          if (error) *error = "invalid_argument";
          return false;
        }
      }
      for (SurgeScript& script : plugin.scripts) {
        if (files != nullptr) {
          const json::Value* content = files->Find(script.script_path);
          if (content != nullptr && content->IsString()) {
            script.source = content->string_value;
          }
        }
        if (script.source.empty()) {
          std::string content;
          if (storage::ReadFileBytes(support_root + "/" + script.script_path,
                                     &content)) {
            script.source = std::move(content);
          }
        }
      }
      // Module-embedded Map Local payloads are served from memory. Community
      // modules ship their mapped files in `files`, and writing them to the
      // support root on every apply would make rule loading a storage writer.
      if (files != nullptr) {
        for (SurgeMapLocal& mapped : plugin.maps) {
          if (!SafeRelativePath(mapped.path)) continue;
          const json::Value* content = files->Find(mapped.path);
          if (content != nullptr && content->IsString()) {
            mapped.body = content->string_value;
            mapped.embedded = true;
          }
        }
      }
      if (plugins_on) {
        for (SurgeRule& rule : plugin.rules) {
          if (table.rules_.size() >= kMaxRules) {
            if (error) *error = "invalid_argument";
            return false;
          }
          if (rule.name.empty()) {
            rule.name = plugin.name.empty() ? rule.name : plugin.name;
          }
          table.rules_.push_back(std::move(rule));
        }
      }
      table.plugins_.push_back(std::move(plugin));
    }
  }
  *out = std::move(table);
  return true;
}

std::vector<std::string> SurgeTable::MitmHostnames() const {
  std::vector<std::string> out;
  for (const SurgePlugin& plugin : plugins_) {
    for (const std::string& host : plugin.mitm_hostnames) {
      if (host.empty()) continue;
      if (std::find(out.begin(), out.end(), host) == out.end())
        out.push_back(host);
    }
  }
  return out;
}

SurgeMatch SurgeTable::Find(
    const std::string& url,
    const std::vector<aquascope::http1::Header>& headers) const {
  SurgeMatch result;
  if (!enabled_ || url.empty()) return result;
  std::string host, scheme;
  int port = -1;
  const bool parsed = ParseUrlParts(url, &host, &port, &scheme);
  const std::string user_agent = HeaderValue(headers, "User-Agent");
  for (const SurgeRule& rule : rules_) {
    if (!rule.enabled) continue;
    bool matched = false;
    switch (rule.type) {
      case SurgeMatchType::kDomain:
        matched = parsed && host == rule.value;
        break;
      case SurgeMatchType::kDomainSuffix:
        matched = parsed &&
                  (host == rule.value ||
                   EndsWith(host, "." + rule.value));
        break;
      case SurgeMatchType::kDomainKeyword:
        matched = parsed && host.find(rule.value) != std::string::npos;
        break;
      case SurgeMatchType::kIpCidr: {
        if (!parsed) break;
        unsigned char address[16] = {};
        if (ParseIpv4(host, address)) {
          matched = PrefixMatch(address, rule.network, rule.prefix, 32);
        }
        break;
      }
      case SurgeMatchType::kIpCidr6: {
        if (!parsed) break;
        unsigned char address[16] = {};
        if (ParseIpv6(host, address)) {
          matched = PrefixMatch(address, rule.network, rule.prefix, 128);
        }
        break;
      }
      case SurgeMatchType::kUrlRegex:
        matched = rule.url_regex &&
                  std::regex_search(url, *rule.url_regex);
        break;
      case SurgeMatchType::kUserAgent:
        matched = !user_agent.empty() &&
                  common::MatchHostWildcard(rule.value, user_agent,
                                            {false, 1000000})
                      .matched;
        break;
      case SurgeMatchType::kDestPort:
        matched = parsed && port >= rule.port_low && port <= rule.port_high;
        break;
      case SurgeMatchType::kFinal:
        matched = true;
        break;
    }
    if (matched) {
      result.rule = &rule;
      result.label = rule.name;
      return result;
    }
  }
  return result;
}

SurgeInterceptor::SurgeInterceptor(SurgeTable table, script::FetchHandler fetch,
                                   script::RequestFetchHandler request_fetch)
    : table_(std::move(table)),
      fetch_(std::move(fetch)),
      request_fetch_(std::move(request_fetch)) {}

bool SurgeInterceptor::ApplyRequestRules(Exchange* exchange) {
  const SurgeMatch match = table_.Find(exchange->url, exchange->request_headers);
  if (match.rule == nullptr) return false;
  exchange->trace.push_back("surge:" + match.rule->policy_name + ":" +
                            match.label);
  if (match.rule->policy == SurgePolicy::kReject ||
      match.rule->policy == SurgePolicy::kRejectDrop) {
    exchange->blocked_request = true;
    return true;
  }
  return false;
}

bool SurgeInterceptor::Run(Hook hook, Exchange* exchange, std::string* error) {
  if (exchange == nullptr) return false;
  if (hook == Hook::kOnRequestHead) {
    // The transport calls this before reading the body: rejection and
    // header-only scripts can then answer an upload without buffering it.
    if (ApplyRequestRules(exchange)) return true;
    return RunPluginRequest(exchange, error, false);
  }
  if (hook == Hook::kOnRequest) {
    if (!exchange->request_head_intercepted && ApplyRequestRules(exchange))
      return true;
    return RunPluginRequest(exchange, error, true);
  }
  if (hook == Hook::kExecute) {
    if (exchange->synthetic_response) return false;
    return RunPluginExecute(exchange, error);
  }
  if (hook == Hook::kOnResponse) {
    return RunPluginResponse(exchange, error);
  }
  return false;
}

bool SurgeInterceptor::RunPluginRequest(Exchange* exchange, std::string* error,
                                        bool body_available) {
  (void)error;
  for (const SurgePlugin& plugin : table_.plugins()) {
    // Header rewrites do not depend on the body; keep them in the buffered
    // phase so a script and a rewrite never apply twice.
    if (body_available) {
      for (const SurgeHeaderRewrite& rewrite : plugin.header_rewrites) {
        if (rewrite.response || !rewrite.pattern ||
            !std::regex_search(exchange->url, *rewrite.pattern)) {
          continue;
        }
        if (rewrite.action == "set-header") {
          SetHeader(&exchange->request_headers, rewrite.name, rewrite.value);
        } else if (rewrite.action == "add-header") {
          AddHeader(&exchange->request_headers, rewrite.name, rewrite.value);
        } else if (rewrite.action == "del-header") {
          DeleteHeader(&exchange->request_headers, rewrite.name);
        }
      }
    }
    for (const SurgeScript& script : plugin.scripts) {
      if (script.response || !script.pattern ||
          !std::regex_search(exchange->url, *script.pattern) ||
          script.source.empty()) {
        continue;
      }
      // Header phase owns `requires-body=false` scripts; the buffered phase
      // owns the rest, except when no header phase ran (HTTP/2, unit tests),
      // where every script keeps running here.
      const bool selected = body_available
                                ? (script.requires_body ||
                                   !exchange->request_head_intercepted)
                                : !script.requires_body;
      if (!selected) continue;
      if (body_available && script.requires_body &&
          exchange->request_body.empty() &&
          DeclaresBody(exchange->request_headers)) {
        exchange->trace.push_back("surge-plugin:requires-body-skip:" +
                                  plugin.name);
        continue;
      }
      std::string output;
      if (!RunSurgeScript(table_, script, *exchange, false, fetch_,
                          request_fetch_, &output)) {
        continue;
      }
      json::Value changed;
      if (!json::Parse(output, &changed).ok || !changed.IsObject()) continue;
      if (ApplySyntheticResponse(changed, exchange)) {
        exchange->trace.push_back("surge-plugin:script:" + plugin.name);
        return false;
      }
      ApplyScriptResult(changed, false, body_available, exchange);
      exchange->trace.push_back("surge-plugin:script:" + plugin.name);
    }
  }
  return false;
}

bool SurgeInterceptor::RunPluginExecute(Exchange* exchange,
                                        std::string* error) {
  (void)error;
  for (const SurgePlugin& plugin : table_.plugins()) {
    for (const SurgeUrlRewrite& rewrite : plugin.rewrites) {
      if (!rewrite.pattern ||
          !std::regex_search(exchange->url, *rewrite.pattern)) {
        continue;
      }
      const std::string target = std::regex_replace(
          exchange->url, *rewrite.pattern, rewrite.target,
          std::regex_constants::format_first_only);
      if (!StartsWith(target, "http://") && !StartsWith(target, "https://")) {
        continue;
      }
      const char* reason = "Found";
      if (rewrite.status == 301) reason = "Moved Permanently";
      else if (rewrite.status == 303) reason = "See Other";
      else if (rewrite.status == 307) reason = "Temporary Redirect";
      else if (rewrite.status == 308) reason = "Permanent Redirect";
      exchange->status = rewrite.status;
      exchange->response_reason = reason;
      exchange->response_headers.clear();
      exchange->response_headers.push_back({"Location", target});
      exchange->response_headers.push_back({"Content-Length", "0"});
      exchange->response_body.clear();
      exchange->synthetic_response = true;
      exchange->trace.push_back("surge-plugin:rewrite:" + plugin.name);
      return true;
    }
    for (const SurgeMapLocal& mapped : plugin.maps) {
      if (!mapped.pattern ||
          !std::regex_search(exchange->url, *mapped.pattern)) {
        continue;
      }
      std::string body;
      int status = mapped.status;
      const bool found =
          mapped.embedded ||
          storage::ReadFileBytes(table_.support_root() + "/" + mapped.path,
                                 &body);
      if (!found) {
        status = 404;
        body = "map_local_file_missing";
        exchange->response_headers.clear();
        exchange->response_headers.push_back({"Content-Type", "text/plain"});
      } else {
        if (mapped.embedded) body = mapped.body;
        exchange->response_headers.clear();
        exchange->response_headers.push_back(
            {"Content-Type", ContentTypeFor(mapped.path)});
      }
      exchange->status = status;
      exchange->response_reason = ReasonForStatus(status);
      exchange->response_headers.push_back(
          {"Content-Length", std::to_string(body.size())});
      exchange->response_body = std::move(body);
      exchange->synthetic_response = true;
      exchange->trace.push_back("surge-plugin:map:" + plugin.name);
      return true;
    }
  }
  return false;
}

bool SurgeInterceptor::RunPluginResponse(Exchange* exchange,
                                         std::string* error) {
  (void)error;
  for (const SurgePlugin& plugin : table_.plugins()) {
    for (const SurgeHeaderRewrite& rewrite : plugin.header_rewrites) {
      if (!rewrite.response || !rewrite.pattern ||
          !std::regex_search(exchange->url, *rewrite.pattern)) {
        continue;
      }
      if (rewrite.action == "set-header") {
        SetHeader(&exchange->response_headers, rewrite.name, rewrite.value);
      } else if (rewrite.action == "add-header") {
        AddHeader(&exchange->response_headers, rewrite.name, rewrite.value);
      } else if (rewrite.action == "del-header") {
        DeleteHeader(&exchange->response_headers, rewrite.name);
      }
    }
    for (const SurgeScript& script : plugin.scripts) {
      if (!script.response || !script.pattern ||
          !std::regex_search(exchange->url, *script.pattern) ||
          script.source.empty()) {
        continue;
      }
      if (script.requires_body && exchange->response_body.empty() &&
          DeclaresResponseBody(*exchange)) {
        exchange->trace.push_back("surge-plugin:requires-body-skip:" +
                                  plugin.name);
        continue;
      }
      std::string output;
      if (!RunSurgeScript(table_, script, *exchange, true, fetch_,
                          request_fetch_, &output)) {
        continue;
      }
      json::Value changed;
      if (!json::Parse(output, &changed).ok || !changed.IsObject()) continue;
      ApplyScriptResult(changed, true, true, exchange);
      exchange->trace.push_back("surge-plugin:script:" + plugin.name);
    }
  }
  return false;
}

}  // namespace aquascope::interceptors
