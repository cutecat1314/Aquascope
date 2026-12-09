#include "tools.h"

#include <chrono>
#include <cctype>
#include <cstdio>
#include <cstring>
#include <ctime>

#include "../storage/json_value.h"
#include "../storage/sha256.h"

namespace aquascope::tools {
namespace {

const char* kBase64Alphabet =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

bool Fail(ToolResult* result, const std::string& error) {
  result->ok = false;
  result->error = error;
  return false;
}

std::string Base64Encode(const std::string& input) {
  std::string output;
  output.reserve((input.size() + 2) / 3 * 4);
  std::size_t position = 0;
  while (position < input.size()) {
    const unsigned char first =
        static_cast<unsigned char>(input[position]);
    const unsigned char second =
        position + 1 < input.size()
            ? static_cast<unsigned char>(input[position + 1])
            : 0;
    const unsigned char third =
        position + 2 < input.size()
            ? static_cast<unsigned char>(input[position + 2])
            : 0;
    output.push_back(kBase64Alphabet[first >> 2]);
    output.push_back(kBase64Alphabet[((first & 0x03) << 4) | (second >> 4)]);
    output.push_back(position + 1 < input.size()
                         ? kBase64Alphabet[((second & 0x0f) << 2) | (third >> 6)]
                         : '=');
    output.push_back(position + 2 < input.size()
                         ? kBase64Alphabet[third & 0x3f]
                         : '=');
    position += 3;
  }
  return output;
}

bool Base64Decode(const std::string& input, std::string* out) {
  int table[256];
  std::memset(table, -1, sizeof(table));
  for (int index = 0; index < 64; ++index) {
    table[static_cast<unsigned char>(kBase64Alphabet[index])] = index;
  }
  std::string output;
  int buffer = 0;
  int bits = 0;
  for (const char ch : input) {
    if (ch == '=' || ch == '\r' || ch == '\n') {
      continue;
    }
    const int value = table[static_cast<unsigned char>(ch)];
    if (value < 0) {
      return false;
    }
    buffer = (buffer << 6) | value;
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      output.push_back(static_cast<char>((buffer >> bits) & 0xff));
    }
  }
  *out = std::move(output);
  return true;
}

std::string UrlEncode(const std::string& input) {
  static const char* kHex = "0123456789ABCDEF";
  std::string output;
  output.reserve(input.size());
  for (const char ch : input) {
    const unsigned char value = static_cast<unsigned char>(ch);
    if (std::isalnum(value) || ch == '-' || ch == '_' || ch == '.' ||
        ch == '!' || ch == '~' || ch == '*' || ch == '\'' || ch == '(' ||
        ch == ')') {
      output.push_back(ch);
      continue;
    }
    output.push_back('%');
    output.push_back(kHex[value >> 4]);
    output.push_back(kHex[value & 0x0f]);
  }
  return output;
}

bool UrlDecode(const std::string& input, std::string* out) {
  std::string output;
  output.reserve(input.size());
  for (std::size_t index = 0; index < input.size(); ++index) {
    const char ch = input[index];
    if (ch != '%') {
      output.push_back(ch);
      continue;
    }
    if (index + 2 >= input.size()) {
      return false;
    }
    const auto hex = [](char value) -> int {
      if (value >= '0' && value <= '9') {
        return value - '0';
      }
      if (value >= 'a' && value <= 'f') {
        return value - 'a' + 10;
      }
      if (value >= 'A' && value <= 'F') {
        return value - 'A' + 10;
      }
      return -1;
    };
    const int high = hex(input[index + 1]);
    const int low = hex(input[index + 2]);
    if (high < 0 || low < 0) {
      return false;
    }
    output.push_back(static_cast<char>(high * 16 + low));
    index += 2;
  }
  *out = std::move(output);
  return true;
}

std::string HexEncode(const std::string& input) {
  static const char* kHex = "0123456789abcdef";
  std::string output;
  for (std::size_t index = 0; index < input.size(); ++index) {
    if (index != 0) {
      output.push_back(' ');
    }
    const unsigned char value = static_cast<unsigned char>(input[index]);
    output.push_back(kHex[value >> 4]);
    output.push_back(kHex[value & 0x0f]);
  }
  return output;
}

bool HexDecode(const std::string& input, std::string* out,
               std::string* error) {
  std::string text;
  for (const char ch : input) {
    if (!std::isspace(static_cast<unsigned char>(ch))) {
      text.push_back(ch);
    }
  }
  if (text.size() % 2 != 0) {
    *error = "invalid_hex";
    return false;
  }
  std::string output;
  output.reserve(text.size() / 2);
  for (std::size_t index = 0; index < text.size(); index += 2) {
    const auto hex = [](char value) -> int {
      if (value >= '0' && value <= '9') {
        return value - '0';
      }
      if (value >= 'a' && value <= 'f') {
        return value - 'a' + 10;
      }
      if (value >= 'A' && value <= 'F') {
        return value - 'A' + 10;
      }
      return -1;
    };
    const int high = hex(text[index]);
    const int low = hex(text[index + 1]);
    if (high < 0 || low < 0) {
      *error = "invalid_hex";
      return false;
    }
    output.push_back(static_cast<char>(high * 16 + low));
  }
  *out = std::move(output);
  return true;
}

std::string Quote(const std::string& value) {
  return json::Serialize(json::Value::String(value));
}

void PrettyPrint(const json::Value& value, int depth, std::string* out) {
  const std::string indent(static_cast<std::size_t>(depth * 2), ' ');
  const std::string child_indent(static_cast<std::size_t>((depth + 1) * 2), ' ');
  switch (value.type) {
    case json::Type::kNull:
      out->append("null");
      return;
    case json::Type::kBool:
      out->append(value.bool_value ? "true" : "false");
      return;
    case json::Type::kNumber:
      out->append(value.number_text);
      return;
    case json::Type::kString:
      out->append(Quote(value.string_value));
      return;
    case json::Type::kArray: {
      if (value.array.empty()) {
        out->append("[]");
        return;
      }
      out->append("[\n");
      for (std::size_t index = 0; index < value.array.size(); ++index) {
        out->append(child_indent);
        PrettyPrint(value.array[index], depth + 1, out);
        if (index + 1 < value.array.size()) {
          out->push_back(',');
        }
        out->push_back('\n');
      }
      out->append(indent);
      out->push_back(']');
      return;
    }
    case json::Type::kObject: {
      if (value.object.empty()) {
        out->append("{}");
        return;
      }
      out->append("{\n");
      for (std::size_t index = 0; index < value.object.size(); ++index) {
        out->append(child_indent);
        out->append(Quote(value.object[index].first));
        out->append(": ");
        PrettyPrint(value.object[index].second, depth + 1, out);
        if (index + 1 < value.object.size()) {
          out->push_back(',');
        }
        out->push_back('\n');
      }
      out->append(indent);
      out->push_back('}');
      return;
    }
  }
}

std::string IsoFromMicros(int64_t micros) {
  const std::time_t seconds = static_cast<std::time_t>(micros / 1000000);
  std::tm utc{};
#ifdef _WIN32
  gmtime_s(&utc, &seconds);
#else
  gmtime_r(&seconds, &utc);
#endif
  int64_t fraction = micros % 1000000;
  if (fraction < 0) {
    fraction += 1000000;
  }
  char buffer[40];
  if (fraction % 1000 == 0) {
    std::snprintf(buffer, sizeof(buffer),
                  "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ", utc.tm_year + 1900,
                  utc.tm_mon + 1, utc.tm_mday, utc.tm_hour, utc.tm_min,
                  utc.tm_sec, static_cast<int>(fraction / 1000));
  } else {
    std::snprintf(buffer, sizeof(buffer),
                  "%04d-%02d-%02dT%02d:%02d:%02d.%06dZ", utc.tm_year + 1900,
                  utc.tm_mon + 1, utc.tm_mday, utc.tm_hour, utc.tm_min,
                  utc.tm_sec, static_cast<int>(fraction));
  }
  return buffer;
}

std::string IsoFromMs(int64_t milliseconds) {
  return IsoFromMicros(milliseconds * 1000);
}

bool ParseInt64(const std::string& input, int64_t* out) {
  std::size_t begin = 0;
  std::size_t end = input.size();
  while (begin < end && std::isspace(static_cast<unsigned char>(input[begin]))) {
    ++begin;
  }
  while (end > begin &&
         std::isspace(static_cast<unsigned char>(input[end - 1]))) {
    --end;
  }
  if (begin == end) {
    return false;
  }
  bool negative = false;
  if (input[begin] == '+' || input[begin] == '-') {
    negative = input[begin] == '-';
    ++begin;
  }
  if (begin == end) {
    return false;
  }
  int64_t value = 0;
  for (std::size_t index = begin; index < end; ++index) {
    if (input[index] < '0' || input[index] > '9') {
      return false;
    }
    const int digit = input[index] - '0';
    if (value > (INT64_MAX - digit) / 10) {
      return false;
    }
    value = value * 10 + digit;
  }
  *out = negative ? -value : value;
  return true;
}

bool ValidUtf8(const std::string& input) {
  std::size_t index = 0;
  while (index < input.size()) {
    const unsigned char value = static_cast<unsigned char>(input[index]);
    int length = 0;
    if (value < 0x80) {
      length = 1;
    } else if ((value & 0xe0) == 0xc0) {
      length = 2;
    } else if ((value & 0xf0) == 0xe0) {
      length = 3;
    } else if ((value & 0xf8) == 0xf0) {
      length = 4;
    } else {
      return false;
    }
    if (index + length > input.size()) {
      return false;
    }
    for (int offset = 1; offset < length; ++offset) {
      if ((static_cast<unsigned char>(input[index + offset]) & 0xc0) != 0x80) {
        return false;
      }
    }
    index += length;
  }
  return true;
}

}  // namespace

std::string Md5Hex(const std::string& input) {
  static const uint32_t shifts[64] = {
      7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
      5, 9,  14, 20, 5, 9,  14, 20, 5, 9,  14, 20, 5, 9,  14, 20,
      4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
      6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21};
  static const uint32_t constants[64] = {
      0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee, 0xf57c0faf,
      0x4787c62a, 0xa8304613, 0xfd469501, 0x698098d8, 0x8b44f7af,
      0xffff5bb1, 0x895cd7be, 0x6b901122, 0xfd987193, 0xa679438e,
      0x49b40821, 0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa,
      0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8, 0x21e1cde6,
      0xc33707d6, 0xf4d50d87, 0x455a14ed, 0xa9e3e905, 0xfcefa3f8,
      0x676f02d9, 0x8d2a4c8a, 0xfffa3942, 0x8771f681, 0x6d9d6122,
      0xfde5380c, 0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
      0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05, 0xd9d4d039,
      0xe6db99e5, 0x1fa27cf8, 0xc4ac5665, 0xf4292244, 0x432aff97,
      0xab9423a7, 0xfc93a039, 0x655b59c3, 0x8f0ccc92, 0xffeff47d,
      0x85845dd1, 0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1,
      0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391};

  uint32_t a0 = 0x67452301;
  uint32_t b0 = 0xefcdab89;
  uint32_t c0 = 0x98badcfe;
  uint32_t d0 = 0x10325476;

  std::string message = input;
  const uint64_t bit_length = static_cast<uint64_t>(input.size()) * 8;
  message.push_back(static_cast<char>(0x80));
  while (message.size() % 64 != 56) {
    message.push_back('\0');
  }
  for (int index = 0; index < 8; ++index) {
    message.push_back(
        static_cast<char>((bit_length >> (8 * index)) & 0xff));
  }

  for (std::size_t chunk = 0; chunk < message.size(); chunk += 64) {
    uint32_t words[16];
    for (int index = 0; index < 16; ++index) {
      const std::size_t offset = chunk + static_cast<std::size_t>(index) * 4;
      words[index] =
          static_cast<uint32_t>(static_cast<unsigned char>(message[offset])) |
          (static_cast<uint32_t>(
               static_cast<unsigned char>(message[offset + 1]))
           << 8) |
          (static_cast<uint32_t>(
               static_cast<unsigned char>(message[offset + 2]))
           << 16) |
          (static_cast<uint32_t>(
               static_cast<unsigned char>(message[offset + 3]))
           << 24);
    }
    uint32_t a = a0;
    uint32_t b = b0;
    uint32_t c = c0;
    uint32_t d = d0;
    for (int index = 0; index < 64; ++index) {
      uint32_t f = 0;
      int g = 0;
      if (index < 16) {
        f = (b & c) | (~b & d);
        g = index;
      } else if (index < 32) {
        f = (d & b) | (~d & c);
        g = (5 * index + 1) % 16;
      } else if (index < 48) {
        f = b ^ c ^ d;
        g = (3 * index + 5) % 16;
      } else {
        f = c ^ (b | ~d);
        g = (7 * index) % 16;
      }
      const uint32_t temp = d;
      d = c;
      c = b;
      const uint32_t rotated =
          ((a + f + constants[index] + words[g]) << shifts[index]) |
          ((a + f + constants[index] + words[g]) >> (32 - shifts[index]));
      b = b + rotated;
      a = temp;
    }
    a0 += a;
    b0 += b;
    c0 += c;
    d0 += d;
  }

  const uint32_t state[4] = {a0, b0, c0, d0};
  std::string output;
  output.reserve(32);
  static const char* kHex = "0123456789abcdef";
  for (const uint32_t value : state) {
    for (int index = 0; index < 4; ++index) {
      const unsigned char byte =
          static_cast<unsigned char>((value >> (8 * index)) & 0xff);
      output.push_back(kHex[byte >> 4]);
      output.push_back(kHex[byte & 0x0f]);
    }
  }
  return output;
}

std::string Sha256Hex(const std::string& input) {
  return crypto::Sha256Hex(input);
}

ToolResult RunTool(const std::string& operation, const std::string& input,
                   int64_t now_ms, std::size_t input_limit,
                   std::size_t output_limit) {
  ToolResult result;
  if (input.size() > input_limit) {
    Fail(&result, "tool_input_limit");
    return result;
  }
  std::string output;
  if (operation == "json.format" || operation == "json.minify") {
    json::Value document;
    const json::ParseResult parsed = json::Parse(input, &document);
    if (!parsed.ok) {
      Fail(&result, "invalid_json:" + std::to_string(parsed.offset));
      return result;
    }
    if (operation == "json.format") {
      PrettyPrint(document, 0, &output);
    } else {
      output = json::Serialize(document);
    }
  } else if (operation == "url.encode") {
    output = UrlEncode(input);
  } else if (operation == "url.decode") {
    if (!UrlDecode(input, &output)) {
      Fail(&result, "invalid_url_encoding");
      return result;
    }
  } else if (operation == "base64.encode") {
    output = Base64Encode(input);
  } else if (operation == "base64.decode") {
    std::string trimmed = input;
    while (!trimmed.empty() &&
           std::isspace(static_cast<unsigned char>(trimmed.back()))) {
      trimmed.pop_back();
    }
    std::size_t begin = 0;
    while (begin < trimmed.size() &&
           std::isspace(static_cast<unsigned char>(trimmed[begin]))) {
      ++begin;
    }
    trimmed = trimmed.substr(begin);
    std::string decoded;
    if (!Base64Decode(trimmed, &decoded) || !ValidUtf8(decoded)) {
      Fail(&result, "invalid_base64");
      return result;
    }
    output = std::move(decoded);
  } else if (operation == "hex.encode") {
    output = HexEncode(input);
  } else if (operation == "hex.decode") {
    std::string decoded;
    std::string error;
    if (!HexDecode(input, &decoded, &error)) {
      Fail(&result, error);
      return result;
    }
    if (!ValidUtf8(decoded)) {
      Fail(&result, "invalid_utf8");
      return result;
    }
    output = std::move(decoded);
  } else if (operation == "hash.md5") {
    output = Md5Hex(input);
  } else if (operation == "hash.sha256") {
    output = Sha256Hex(input);
  } else if (operation == "time.seconds" || operation == "time.milliseconds") {
    int64_t value = 0;
    if (!ParseInt64(input, &value)) {
      Fail(&result, "invalid_timestamp");
      return result;
    }
    const int64_t factor = operation == "time.seconds" ? 1000 : 1;
    if (value > INT64_MAX / factor || value < INT64_MIN / factor) {
      Fail(&result, "invalid_timestamp");
      return result;
    }
    output = IsoFromMs(value * factor);
  } else if (operation == "time.now") {
    const int64_t micros =
        now_ms >= 0
            ? now_ms * 1000
            : std::chrono::duration_cast<std::chrono::microseconds>(
                  std::chrono::system_clock::now().time_since_epoch())
                  .count();
    output = IsoFromMicros(micros);
  } else {
    Fail(&result, "unknown_tool_operation");
    return result;
  }
  if (output.size() > output_limit) {
    Fail(&result, "tool_output_limit");
    return result;
  }
  result.ok = true;
  result.output = std::move(output);
  return result;
}

}  // namespace aquascope::tools