#include "json_value.h"

#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <limits>

namespace aquascope::json {
namespace {

constexpr int kMaxDepth = 64;

class Parser {
 public:
  Parser(const std::string& input) : input_(input) {}

  ParseResult Run(Value* out) {
    ParseResult result;
    SkipWhitespace();
    if (!ParseValue(out, 0)) {
      result.ok = false;
      result.offset = index_;
      result.error = error_.empty() ? "invalid_json" : error_;
      return result;
    }
    SkipWhitespace();
    if (index_ != input_.size()) {
      result.ok = false;
      result.offset = index_;
      result.error = "trailing_characters";
      return result;
    }
    result.ok = true;
    result.offset = index_;
    return result;
  }

 private:
  void SkipWhitespace() {
    while (index_ < input_.size()) {
      const char ch = input_[index_];
      if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') {
        ++index_;
      } else {
        break;
      }
    }
  }

  bool Fail(const char* message) {
    if (error_.empty()) {
      error_ = message;
    }
    return false;
  }

  bool ParseValue(Value* out, int depth) {
    if (depth > kMaxDepth) {
      return Fail("depth_limit");
    }
    SkipWhitespace();
    if (index_ >= input_.size()) {
      return Fail("unexpected_end");
    }
    switch (input_[index_]) {
      case '{':
        return ParseObject(out, depth);
      case '[':
        return ParseArray(out, depth);
      case '"': {
        std::string text;
        if (!ParseString(&text)) {
          return false;
        }
        *out = Value::String(std::move(text));
        return true;
      }
      case 't':
        return ParseLiteral("true", Value::Bool(true), out);
      case 'f':
        return ParseLiteral("false", Value::Bool(false), out);
      case 'n':
        return ParseLiteral("null", Value::Null(), out);
      default:
        return ParseNumber(out);
    }
  }

  bool ParseLiteral(const char* literal, Value value, Value* out) {
    const std::size_t length = std::char_traits<char>::length(literal);
    if (input_.compare(index_, length, literal) != 0) {
      return Fail("invalid_literal");
    }
    index_ += length;
    *out = std::move(value);
    return true;
  }

  bool ParseObject(Value* out, int depth) {
    ++index_;
    Value object = Value::Object();
    SkipWhitespace();
    if (index_ < input_.size() && input_[index_] == '}') {
      ++index_;
      *out = std::move(object);
      return true;
    }
    while (index_ < input_.size()) {
      SkipWhitespace();
      std::string key;
      if (index_ >= input_.size() || input_[index_] != '"') {
        return Fail("object_key_expected");
      }
      if (!ParseString(&key)) {
        return false;
      }
      SkipWhitespace();
      if (index_ >= input_.size() || input_[index_] != ':') {
        return Fail("colon_expected");
      }
      ++index_;
      Value value;
      if (!ParseValue(&value, depth + 1)) {
        return false;
      }
      object.object.emplace_back(std::move(key), std::move(value));
      SkipWhitespace();
      if (index_ < input_.size() && input_[index_] == ',') {
        ++index_;
        continue;
      }
      if (index_ < input_.size() && input_[index_] == '}') {
        ++index_;
        *out = std::move(object);
        return true;
      }
      return Fail("object_end_expected");
    }
    return Fail("unexpected_end");
  }

  bool ParseArray(Value* out, int depth) {
    ++index_;
    Value array = Value::Array();
    SkipWhitespace();
    if (index_ < input_.size() && input_[index_] == ']') {
      ++index_;
      *out = std::move(array);
      return true;
    }
    while (index_ < input_.size()) {
      Value value;
      if (!ParseValue(&value, depth + 1)) {
        return false;
      }
      array.array.push_back(std::move(value));
      SkipWhitespace();
      if (index_ < input_.size() && input_[index_] == ',') {
        ++index_;
        continue;
      }
      if (index_ < input_.size() && input_[index_] == ']') {
        ++index_;
        *out = std::move(array);
        return true;
      }
      return Fail("array_end_expected");
    }
    return Fail("unexpected_end");
  }

  bool ParseHex4(uint32_t* out) {
    if (index_ + 4 > input_.size()) {
      return Fail("unicode_escape_truncated");
    }
    uint32_t value = 0;
    for (int digit = 0; digit < 4; ++digit) {
      const char ch = input_[index_++];
      value <<= 4;
      if (ch >= '0' && ch <= '9') {
        value |= static_cast<uint32_t>(ch - '0');
      } else if (ch >= 'a' && ch <= 'f') {
        value |= static_cast<uint32_t>(ch - 'a' + 10);
      } else if (ch >= 'A' && ch <= 'F') {
        value |= static_cast<uint32_t>(ch - 'A' + 10);
      } else {
        return Fail("invalid_unicode_escape");
      }
    }
    *out = value;
    return true;
  }

  static void AppendUtf8(uint32_t code_point, std::string* out) {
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

  bool ParseString(std::string* out) {
    ++index_;
    std::string value;
    while (index_ < input_.size()) {
      const char ch = input_[index_++];
      if (ch == '"') {
        *out = std::move(value);
        return true;
      }
      if (ch != '\\') {
        value.push_back(ch);
        continue;
      }
      if (index_ >= input_.size()) {
        return Fail("escape_truncated");
      }
      const char escape = input_[index_++];
      switch (escape) {
        case '"':
          value.push_back('"');
          break;
        case '\\':
          value.push_back('\\');
          break;
        case '/':
          value.push_back('/');
          break;
        case 'b':
          value.push_back('\b');
          break;
        case 'f':
          value.push_back('\f');
          break;
        case 'n':
          value.push_back('\n');
          break;
        case 'r':
          value.push_back('\r');
          break;
        case 't':
          value.push_back('\t');
          break;
        case 'u': {
          uint32_t code = 0;
          if (!ParseHex4(&code)) {
            return false;
          }
          if (code >= 0xd800 && code <= 0xdbff && index_ + 6 <= input_.size() &&
              input_[index_] == '\\' && input_[index_ + 1] == 'u') {
            index_ += 2;
            uint32_t low = 0;
            if (!ParseHex4(&low)) {
              return false;
            }
            code = 0x10000 + ((code - 0xd800) << 10) + (low - 0xdc00);
          }
          AppendUtf8(code, &value);
          break;
        }
        default:
          // RFC 8259 reserves a fixed escape set, but real clients emit
          // backslashes from unescaped Windows paths (`C:\Users\...`), and
          // rejecting the document turns one bad field into an unparsable
          // request. Keep both the backslash and the following character so
          // the path survives intact and Serialize re-escapes it correctly.
          value.push_back('\\');
          value.push_back(escape);
          break;
      }
    }
    return Fail("unterminated_string");
  }

  bool ParseNumber(Value* out) {
    const std::size_t start = index_;
    if (index_ < input_.size() && input_[index_] == '-') {
      ++index_;
    }
    bool digits = false;
    while (index_ < input_.size() && input_[index_] >= '0' && input_[index_] <= '9') {
      ++index_;
      digits = true;
    }
    if (!digits) {
      return Fail("invalid_number");
    }
    if (index_ < input_.size() && input_[index_] == '.') {
      ++index_;
      bool fraction = false;
      while (index_ < input_.size() && input_[index_] >= '0' &&
             input_[index_] <= '9') {
        ++index_;
        fraction = true;
      }
      if (!fraction) {
        return Fail("invalid_fraction");
      }
    }
    if (index_ < input_.size() &&
        (input_[index_] == 'e' || input_[index_] == 'E')) {
      ++index_;
      if (index_ < input_.size() &&
          (input_[index_] == '+' || input_[index_] == '-')) {
        ++index_;
      }
      bool exponent = false;
      while (index_ < input_.size() && input_[index_] >= '0' &&
             input_[index_] <= '9') {
        ++index_;
        exponent = true;
      }
      if (!exponent) {
        return Fail("invalid_exponent");
      }
    }
    *out = Value::Number(input_.substr(start, index_ - start));
    return true;
  }

  const std::string& input_;
  std::size_t index_ = 0;
  std::string error_;
};

void SerializeString(const std::string& value, std::string* out) {
  static const char* kHex = "0123456789abcdef";
  out->push_back('"');
  for (std::size_t index = 0; index < value.size();) {
    const unsigned char byte = static_cast<unsigned char>(value[index]);
    if (byte >= 0x80) {
      // A dispatch result is converted with napi_create_string_utf8 and parsed
      // by ArkTS JSON.parse, so the whole document must be valid UTF-8. Copy
      // well-formed multi-byte sequences verbatim; escape stray high bytes as
      // U+00XX instead of emitting invalid UTF-8 that breaks the entire call.
      std::size_t length = 0;
      uint32_t code_point = 0;
      if ((byte & 0xe0) == 0xc0) {
        length = 2;
        code_point = byte & 0x1f;
      } else if ((byte & 0xf0) == 0xe0) {
        length = 3;
        code_point = byte & 0x0f;
      } else if ((byte & 0xf8) == 0xf0) {
        length = 4;
        code_point = byte & 0x07;
      }
      bool valid = length != 0 && index + length <= value.size();
      if (valid) {
        for (std::size_t offset = 1; offset < length; ++offset) {
          const unsigned char next =
              static_cast<unsigned char>(value[index + offset]);
          if ((next & 0xc0) != 0x80) {
            valid = false;
            break;
          }
          code_point = (code_point << 6) | (next & 0x3f);
        }
      }
      if (valid) {
        valid = !((length == 2 && code_point < 0x80) ||
                  (length == 3 && code_point < 0x800) ||
                  (length == 4 && code_point < 0x10000)) &&
                code_point <= 0x10ffff &&
                !(code_point >= 0xd800 && code_point <= 0xdfff);
      }
      if (valid) {
        out->append(value, index, length);
        index += length;
        continue;
      }
      out->append("\\u00");
      out->push_back(kHex[(byte >> 4) & 0xf]);
      out->push_back(kHex[byte & 0xf]);
      ++index;
      continue;
    }
    const char ch = value[index];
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
          out->append("\\u00");
          out->push_back(kHex[(byte >> 4) & 0xf]);
          out->push_back(kHex[byte & 0xf]);
        } else {
          out->push_back(ch);
        }
        break;
    }
    ++index;
  }
  out->push_back('"');
}

void SerializeValue(const Value& value, std::string* out) {
  switch (value.type) {
    case Type::kNull:
      out->append("null");
      break;
    case Type::kBool:
      out->append(value.bool_value ? "true" : "false");
      break;
    case Type::kNumber:
      out->append(value.number_text.empty() ? "0" : value.number_text);
      break;
    case Type::kString:
      SerializeString(value.string_value, out);
      break;
    case Type::kArray: {
      out->push_back('[');
      for (std::size_t index = 0; index < value.array.size(); ++index) {
        if (index != 0) {
          out->push_back(',');
        }
        SerializeValue(value.array[index], out);
      }
      out->push_back(']');
      break;
    }
    case Type::kObject: {
      out->push_back('{');
      for (std::size_t index = 0; index < value.object.size(); ++index) {
        if (index != 0) {
          out->push_back(',');
        }
        SerializeString(value.object[index].first, out);
        out->push_back(':');
        SerializeValue(value.object[index].second, out);
      }
      out->push_back('}');
      break;
    }
  }
}

}  // namespace

Value Value::Null() { return Value{}; }

Value Value::Bool(bool value) {
  Value result;
  result.type = Type::kBool;
  result.bool_value = value;
  return result;
}

Value Value::String(std::string value) {
  Value result;
  result.type = Type::kString;
  result.string_value = std::move(value);
  return result;
}

Value Value::Number(std::string text) {
  Value result;
  result.type = Type::kNumber;
  result.number_text = std::move(text);
  return result;
}

Value Value::Integer(int64_t value) {
  return Number(std::to_string(value));
}

Value Value::Array() {
  Value result;
  result.type = Type::kArray;
  return result;
}

Value Value::Object() {
  Value result;
  result.type = Type::kObject;
  return result;
}

const Value* Value::Find(const std::string& key) const {
  for (const auto& entry : object) {
    if (entry.first == key) {
      return &entry.second;
    }
  }
  return nullptr;
}

Value* Value::Find(const std::string& key) {
  for (auto& entry : object) {
    if (entry.first == key) {
      return &entry.second;
    }
  }
  return nullptr;
}

void Value::Set(const std::string& key, Value value) {
  if (Value* existing = Find(key)) {
    *existing = std::move(value);
    return;
  }
  object.emplace_back(key, std::move(value));
}

void Value::Push(Value value) {
  if (type != Type::kArray) {
    type = Type::kArray;
    array.clear();
  }
  array.push_back(std::move(value));
}

bool Value::AsBool(bool fallback) const {
  return type == Type::kBool ? bool_value : fallback;
}

int64_t Value::AsInt(int64_t fallback) const {
  if (type == Type::kNumber) {
    errno = 0;
    const long long parsed = std::strtoll(number_text.c_str(), nullptr, 10);
    if (errno == 0) {
      return parsed;
    }
    const double as_double = std::strtod(number_text.c_str(), nullptr);
    if (std::isfinite(as_double) &&
        as_double >= static_cast<double>(std::numeric_limits<int64_t>::min()) &&
        as_double <= static_cast<double>(std::numeric_limits<int64_t>::max())) {
      return static_cast<int64_t>(as_double);
    }
  }
  return fallback;
}

double Value::AsDouble(double fallback) const {
  if (type != Type::kNumber) {
    return fallback;
  }
  char* end = nullptr;
  const double parsed = std::strtod(number_text.c_str(), &end);
  return end != nullptr && *end == '\0' ? parsed : fallback;
}

std::string Value::AsString(const std::string& fallback) const {
  return type == Type::kString ? string_value : fallback;
}

bool Value::AsStringArray(std::vector<std::string>* out) const {
  if (type != Type::kArray || out == nullptr) {
    return false;
  }
  std::vector<std::string> values;
  for (const Value& item : array) {
    if (item.type != Type::kString) {
      return false;
    }
    values.push_back(item.string_value);
  }
  *out = std::move(values);
  return true;
}

ParseResult Parse(const std::string& input, Value* out) {
  if (out == nullptr) {
    ParseResult result;
    result.error = "null_output";
    return result;
  }
  Parser parser(input);
  return parser.Run(out);
}

std::string Serialize(const Value& value) {
  std::string out;
  SerializeValue(value, &out);
  return out;
}

}  // namespace aquascope::json