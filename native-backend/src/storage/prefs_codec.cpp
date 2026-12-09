#include "aquascope_prefs.h"

#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

#include "prefs_rules.generated.h"

namespace {

constexpr const char* kBigIntegerPrefix =
    "VGhpcyBpcyB0aGUgcHJlZml4IGZvciBCaWdJbnRlZ2Vy";

const char* kBase64Alphabet =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

bool IsBase64Char(char ch) {
  return (ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') ||
         (ch >= '0' && ch <= '9') || ch == '+' || ch == '/';
}

int Base64Value(char ch) {
  if (ch >= 'A' && ch <= 'Z') return ch - 'A';
  if (ch >= 'a' && ch <= 'z') return ch - 'a' + 26;
  if (ch >= '0' && ch <= '9') return ch - '0' + 52;
  if (ch == '+') return 62;
  if (ch == '/') return 63;
  return -1;
}

std::string EncodeBase64(const std::string& input) {
  std::string out;
  out.reserve(((input.size() + 2) / 3) * 4);
  std::size_t index = 0;
  while (index + 2 < input.size()) {
    const uint32_t chunk =
        (static_cast<uint8_t>(input[index]) << 16) |
        (static_cast<uint8_t>(input[index + 1]) << 8) |
        static_cast<uint8_t>(input[index + 2]);
    out.push_back(kBase64Alphabet[(chunk >> 18) & 0x3f]);
    out.push_back(kBase64Alphabet[(chunk >> 12) & 0x3f]);
    out.push_back(kBase64Alphabet[(chunk >> 6) & 0x3f]);
    out.push_back(kBase64Alphabet[chunk & 0x3f]);
    index += 3;
  }
  const std::size_t remaining = input.size() - index;
  if (remaining == 1) {
    const uint32_t chunk = static_cast<uint8_t>(input[index]) << 16;
    out.push_back(kBase64Alphabet[(chunk >> 18) & 0x3f]);
    out.push_back(kBase64Alphabet[(chunk >> 12) & 0x3f]);
    out += "==";
  } else if (remaining == 2) {
    const uint32_t chunk = (static_cast<uint8_t>(input[index]) << 16) |
                           (static_cast<uint8_t>(input[index + 1]) << 8);
    out.push_back(kBase64Alphabet[(chunk >> 18) & 0x3f]);
    out.push_back(kBase64Alphabet[(chunk >> 12) & 0x3f]);
    out.push_back(kBase64Alphabet[(chunk >> 6) & 0x3f]);
    out.push_back('=');
  }
  return out;
}

bool DecodeBase64(const std::string& input, std::string* out) {
  std::string data;
  int accumulator = 0;
  int bits = 0;
  for (const char ch : input) {
    if (ch == '=') {
      break;
    }
    if (ch == '\n' || ch == '\r') {
      continue;
    }
    if (!IsBase64Char(ch)) {
      return false;
    }
    accumulator = (accumulator << 6) | Base64Value(ch);
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      data.push_back(static_cast<char>((accumulator >> bits) & 0xff));
    }
  }
  *out = std::move(data);
  return true;
}

void AppendUtf8(uint32_t code_point, std::string* out) {
  if (code_point <= 0x7f) {
    out->push_back(static_cast<char>(code_point));
  } else if (code_point <= 0x7ff) {
    out->push_back(static_cast<char>(0xc0 | (code_point >> 6)));
    out->push_back(static_cast<char>(0x80 | (code_point & 0x3f)));
  } else if (code_point <= 0xffff) {
    out->push_back(static_cast<char>(0xe0 | (code_point >> 12)));
    out->push_back(static_cast<char>(0x80 | ((code_point >> 6) & 0x3f)));
    out->push_back(static_cast<char>(0x80 | (code_point & 0x3f)));
  } else {
    out->push_back(static_cast<char>(0xf0 | (code_point >> 18)));
    out->push_back(static_cast<char>(0x80 | ((code_point >> 12) & 0x3f)));
    out->push_back(static_cast<char>(0x80 | ((code_point >> 6) & 0x3f)));
    out->push_back(static_cast<char>(0x80 | (code_point & 0x3f)));
  }
}

void AppendJsonString(const std::string& value, std::string* out) {
  out->push_back('"');
  for (const char ch : value) {
    const unsigned char byte = static_cast<unsigned char>(ch);
    switch (ch) {
      case '"':
        out->append("\\\"");
        break;
      case '\\':
        out->append("\\\\");
        break;
      case '\b':
        out->append("\\b");
        break;
      case '\f':
        out->append("\\f");
        break;
      case '\n':
        out->append("\\n");
        break;
      case '\r':
        out->append("\\r");
        break;
      case '\t':
        out->append("\\t");
        break;
      default:
        if (byte < 0x20) {
          static const char* kHex = "0123456789abcdef";
          out->append("\\u00");
          out->push_back(kHex[(byte >> 4) & 0xf]);
          out->push_back(kHex[byte & 0xf]);
        } else {
          out->push_back(ch);
        }
        break;
    }
  }
  out->push_back('"');
}

bool ParseJsonStringArray(const std::string& json,
                          std::vector<std::string>* items) {
  std::size_t index = 0;
  const auto skip_space = [&json, &index] {
    while (index < json.size() && (json[index] == ' ' || json[index] == '\t' ||
                                   json[index] == '\n' || json[index] == '\r')) {
      ++index;
    }
  };
  skip_space();
  if (index >= json.size() || json[index] != '[') {
    return false;
  }
  ++index;
  skip_space();
  if (index < json.size() && json[index] == ']') {
    ++index;
    skip_space();
    return index == json.size();
  }
  while (index < json.size()) {
    skip_space();
    if (json[index] != '"') {
      return false;
    }
    ++index;
    std::string item;
    while (index < json.size() && json[index] != '"') {
      const char ch = json[index++];
      if (ch != '\\') {
        item.push_back(ch);
        continue;
      }
      if (index >= json.size()) {
        return false;
      }
      const char escape = json[index++];
      switch (escape) {
        case '"':
          item.push_back('"');
          break;
        case '\\':
          item.push_back('\\');
          break;
        case '/':
          item.push_back('/');
          break;
        case 'b':
          item.push_back('\b');
          break;
        case 'f':
          item.push_back('\f');
          break;
        case 'n':
          item.push_back('\n');
          break;
        case 'r':
          item.push_back('\r');
          break;
        case 't':
          item.push_back('\t');
          break;
        case 'u': {
          if (index + 4 > json.size()) {
            return false;
          }
          uint32_t code = 0;
          for (int digit = 0; digit < 4; ++digit) {
            const char hex = json[index++];
            code <<= 4;
            if (hex >= '0' && hex <= '9') {
              code |= static_cast<uint32_t>(hex - '0');
            } else if (hex >= 'a' && hex <= 'f') {
              code |= static_cast<uint32_t>(hex - 'a' + 10);
            } else if (hex >= 'A' && hex <= 'F') {
              code |= static_cast<uint32_t>(hex - 'A' + 10);
            } else {
              return false;
            }
          }
          if (code >= 0xd800 && code <= 0xdbff && index + 6 <= json.size() &&
              json[index] == '\\' && json[index + 1] == 'u') {
            index += 2;
            uint32_t low = 0;
            for (int digit = 0; digit < 4; ++digit) {
              const char hex = json[index++];
              low <<= 4;
              if (hex >= '0' && hex <= '9') {
                low |= static_cast<uint32_t>(hex - '0');
              } else if (hex >= 'a' && hex <= 'f') {
                low |= static_cast<uint32_t>(hex - 'a' + 10);
              } else if (hex >= 'A' && hex <= 'F') {
                low |= static_cast<uint32_t>(hex - 'A' + 10);
              } else {
                return false;
              }
            }
            code = 0x10000 + ((code - 0xd800) << 10) + (low - 0xdc00);
          }
          AppendUtf8(code, &item);
          break;
        }
        default:
          return false;
      }
    }
    if (index >= json.size()) {
      return false;
    }
    ++index;
    items->push_back(std::move(item));
    skip_space();
    if (index < json.size() && json[index] == ',') {
      ++index;
      continue;
    }
    if (index < json.size() && json[index] == ']') {
      ++index;
      skip_space();
      return index == json.size();
    }
    return false;
  }
  return false;
}

pp_prefs_status WriteOut(const std::string& value, char* out, std::size_t cap) {
  if (out == nullptr || cap == 0 || value.size() + 1 > cap) {
    return PP_PREFS_BUFFER_TOO_SMALL;
  }
  std::memcpy(out, value.c_str(), value.size() + 1);
  return PP_PREFS_OK;
}

bool ValidKey(const std::string& key) {
  return !key.empty() && key.size() <= 128 &&
         key.find('\0') == std::string::npos;
}

}  // namespace

extern "C" {

const char* pp_prefs_list_identifier(void) {
  return aquascope::kPrefsListIdentifier;
}

int pp_prefs_is_string_list(const char* encoded) {
  if (encoded == nullptr) {
    return 0;
  }
  return std::strncmp(encoded, aquascope::kPrefsListIdentifier,
                      std::strlen(aquascope::kPrefsListIdentifier)) == 0;
}

int pp_prefs_is_reserved_string(const char* value) {
  if (value == nullptr) {
    return 0;
  }
  return pp_prefs_is_string_list(value) ||
         std::strncmp(value, kBigIntegerPrefix, std::strlen(kBigIntegerPrefix)) == 0;
}

pp_prefs_status pp_prefs_encode_list(const char* const* items, size_t count,
                                     char* out, size_t cap) {
  if (items == nullptr && count != 0) {
    return PP_PREFS_INVALID;
  }
  std::string json = "[";
  for (size_t index = 0; index < count; ++index) {
    if (items[index] == nullptr) {
      return PP_PREFS_INVALID;
    }
    if (index != 0) {
      json.push_back(',');
    }
    AppendJsonString(items[index], &json);
  }
  json.push_back(']');
  return WriteOut(std::string(aquascope::kPrefsListIdentifier) + EncodeBase64(json),
                  out, cap);
}

pp_prefs_status pp_prefs_decode_list(const char* encoded, char* out_json,
                                     size_t cap) {
  if (!pp_prefs_is_string_list(encoded)) {
    return PP_PREFS_NOT_LIST;
  }
  const std::string identifier = aquascope::kPrefsListIdentifier;
  const std::string payload = std::string(encoded).substr(identifier.size());
  std::string json;
  if (!DecodeBase64(payload, &json)) {
    return PP_PREFS_INVALID;
  }
  std::vector<std::string> items;
  if (!ParseJsonStringArray(json, &items)) {
    return PP_PREFS_JSON_ERROR;
  }
  std::string normalized = "[";
  for (std::size_t index = 0; index < items.size(); ++index) {
    if (index != 0) {
      normalized.push_back(',');
    }
    AppendJsonString(items[index], &normalized);
  }
  normalized.push_back(']');
  return WriteOut(normalized, out_json, cap);
}

pp_prefs_status pp_prefs_physical_key(const char* logical, char* out,
                                      size_t cap) {
  if (logical == nullptr) {
    return PP_PREFS_INVALID;
  }
  const std::string key = logical;
  if (!ValidKey(key)) {
    return PP_PREFS_INVALID;
  }
  if (key.rfind(aquascope::kPrefsPrefix, 0) == 0) {
    return PP_PREFS_INVALID;
  }
  return WriteOut(std::string(aquascope::kPrefsPrefix) + key, out, cap);
}

pp_prefs_status pp_prefs_logical_key(const char* physical, char* out,
                                     size_t cap) {
  if (physical == nullptr) {
    return PP_PREFS_INVALID;
  }
  const std::string key = physical;
  const std::string prefix = aquascope::kPrefsPrefix;
  if (key.size() <= prefix.size() || key.rfind(prefix, 0) != 0) {
    return PP_PREFS_INVALID;
  }
  return WriteOut(key.substr(prefix.size()), out, cap);
}

int pp_prefs_rule_count(void) { return aquascope::kPrefsRuleCount; }

const char* pp_prefs_rule_name(int index) {
  if (index < 0 || index >= aquascope::kPrefsRuleCount) {
    return nullptr;
  }
  return aquascope::kPrefsRules[index].logical;
}

const char* pp_prefs_rule_physical_key(int index) {
  if (index < 0 || index >= aquascope::kPrefsRuleCount) {
    return nullptr;
  }
  return aquascope::kPrefsRules[index].physical;
}

const char* pp_prefs_status_string(pp_prefs_status status) {
  switch (status) {
    case PP_PREFS_OK:
      return "ok";
    case PP_PREFS_INVALID:
      return "invalid";
    case PP_PREFS_BUFFER_TOO_SMALL:
      return "buffer_too_small";
    case PP_PREFS_NOT_LIST:
      return "not_string_list";
    case PP_PREFS_JSON_ERROR:
      return "json_error";
    default:
      return "unknown_status";
  }
}

}  // extern "C"