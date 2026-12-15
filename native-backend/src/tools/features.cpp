#include "features.h"

#include <cctype>
#include <cstdio>
#include <regex>
#include <sstream>

#include "../storage/sha256.h"

namespace aquascope::tools {
namespace {

const std::vector<FeatureInfo> kFeatures = {
    {"http", "editor", "P5-FEATURE-01"},
    {"websocket", "editor", "P5-FEATURE-02"},
    {"javascript", "editor", "P5-FEATURE-03"},
    {"replay", "editor", "P5-FEATURE-04"},
    {"qr", "editor", "P5-FEATURE-05"},
    {"xml", "editor", "P5-FEATURE-06"},
    {"compare", "editor", "P5-FEATURE-07"},
    {"text", "editor", "P5-FEATURE-08"},
    {"unicode", "editor", "P5-FEATURE-09"},
    {"aes", "editor", "P5-FEATURE-10"},
    {"regexp", "editor", "P5-FEATURE-11"},
    {"certificateHash", "editor", "P5-FEATURE-12"},
    {"block", "editor", "P5-FEATURE-13"},
    {"breakpoint", "editor", "P5-FEATURE-14"},
    {"crypto", "editor", "P5-FEATURE-15"},
    {"rewrite", "editor", "P5-FEATURE-16"},
    {"map", "editor", "P5-FEATURE-17"},
    {"scripts", "editor", "P5-FEATURE-18"},
    {"hosts", "editor", "P5-FEATURE-19"},
    {"environment", "editor", "P5-FEATURE-20"},
    {"media", "library", "P5-FEATURE-21"},
    {"features", "library", "P5-FEATURE-22"},
    {"history", "library", "P5-FEATURE-23"},
    {"favorites", "library", "P5-FEATURE-24"},
    {"records", "library", "P5-FEATURE-25"},
    {"capture", "library", "P5-FEATURE-26"},
    {"requestActions", "library", "P5-FEATURE-27"},
    {"paused", "library", "P5-FEATURE-28"},
    {"remote", "library", "P5-FEATURE-29"},
    {"highlight", "library", "P5-FEATURE-30"},
    {"settings", "settings", "P5-FEATURE-31"},
    {"network", "settings", "P5-FEATURE-32"},
    {"preferences", "settings", "P5-FEATURE-33"},
    {"domains", "settings", "P5-FEATURE-34"},
    {"apps", "settings", "P5-FEATURE-35"},
    {"certificates", "settings", "P5-FEATURE-36"},
    {"clientCertificates", "settings", "P5-FEATURE-37"},
    {"weakNetwork", "settings", "P5-FEATURE-38"},
    {"reports", "settings", "P5-FEATURE-39"},
    {"mcp", "settings", "P5-FEATURE-40"},
    {"about", "settings", "P5-FEATURE-41"},
    {"jsonTree", "structure", "P5-FEATURE-42"},
    {"surge", "editor", "P5-FEATURE-43"},
    {"plugin", "editor", "P5-FEATURE-44"},
};

bool IsRule(const std::string& feature) {
  return feature == "block" || feature == "breakpoint" ||
         feature == "crypto" || feature == "rewrite" || feature == "map" ||
         feature == "scripts" || feature == "hosts" ||
         feature == "environment" || feature == "surge" ||
         feature == "plugin";
}

std::string EscapeXml(const std::string& text) {
  std::string output;
  for (const char ch : text) {
    switch (ch) {
      case '&':
        output.append("&amp;");
        break;
      case '<':
        output.append("&lt;");
        break;
      case '>':
        output.append("&gt;");
        break;
      default:
        output.push_back(ch);
        break;
    }
  }
  return output;
}

}  // namespace

const std::vector<FeatureInfo>& Features() { return kFeatures; }

const FeatureInfo* FindFeature(const std::string& name) {
  for (const auto& feature : kFeatures) {
    if (feature.name == name) {
      return &feature;
    }
  }
  return nullptr;
}

std::string RouteFor(const std::string& name) {
  const FeatureInfo* feature = FindFeature(name);
  if (feature == nullptr) {
    return {};
  }
  if (name == "jsonTree") {
    return "structure";
  }
  return feature->route;
}

FeatureValidation ValidateAction(const std::string& feature,
                                 std::size_t field_count,
                                 std::size_t action_count,
                                 std::size_t item_count,
                                 std::size_t output_bytes,
                                 std::size_t token_chars,
                                 const FeatureLimits& limits) {
  FeatureValidation validation;
  if (FindFeature(feature) == nullptr) {
    validation.error = "unknown_feature";
    return validation;
  }
  if (field_count > limits.fields) {
    validation.error = "feature_fields_limit";
    return validation;
  }
  if (action_count > limits.actions) {
    validation.error = "feature_actions_limit";
    return validation;
  }
  if (item_count > limits.items) {
    validation.error = "feature_items_limit";
    return validation;
  }
  if (output_bytes > limits.output_bytes) {
    validation.error = "feature_output_limit";
    return validation;
  }
  if (token_chars > limits.token_chars) {
    validation.error = "feature_token_limit";
    return validation;
  }
  validation.ok = true;
  return validation;
}

bool IsRuleFeature(const std::string& feature) { return IsRule(feature); }

RuleGetResult PrepareRuleGet(const std::string& feature,
                             const std::string& request_url) {
  RuleGetResult result;
  if (!IsRule(feature)) {
    result.error = "not_rule_feature";
    return result;
  }
  if (request_url.empty()) {
    result.error = "seed_url_missing";
    return result;
  }
  result.ok = true;
  result.operation = "new";
  result.seed_url = request_url;
  return result;
}

std::string CompareText(const std::string& left, const std::string& right) {
  std::vector<std::string> left_lines;
  std::vector<std::string> right_lines;
  std::istringstream left_stream(left);
  std::istringstream right_stream(right);
  std::string line;
  while (std::getline(left_stream, line)) {
    left_lines.push_back(line);
  }
  while (std::getline(right_stream, line)) {
    right_lines.push_back(line);
  }
  std::string output;
  const std::size_t size = std::max(left_lines.size(), right_lines.size());
  for (std::size_t index = 0; index < size; ++index) {
    const std::string left_line =
        index < left_lines.size() ? left_lines[index] : std::string();
    const std::string right_line =
        index < right_lines.size() ? right_lines[index] : std::string();
    if (left_line == right_line) {
      output.append("  ").append(left_line).push_back('\n');
    } else {
      output.append("- ").append(left_line).push_back('\n');
      output.append("+ ").append(right_line).push_back('\n');
    }
  }
  return output;
}

std::string UnicodeEscape(const std::string& text) {
  std::string output;
  std::size_t index = 0;
  while (index < text.size()) {
    const unsigned char first = static_cast<unsigned char>(text[index]);
    std::size_t length = 0;
    uint32_t code = 0;
    if (first < 0x80) {
      length = 1;
      code = first;
    } else if ((first & 0xe0) == 0xc0) {
      length = 2;
      code = first & 0x1f;
    } else if ((first & 0xf0) == 0xe0) {
      length = 3;
      code = first & 0x0f;
    } else if ((first & 0xf8) == 0xf0) {
      length = 4;
      code = first & 0x07;
    } else {
      output.push_back(text[index]);
      ++index;
      continue;
    }
    if (index + length > text.size()) {
      output.push_back(text[index]);
      ++index;
      continue;
    }
    for (std::size_t offset = 1; offset < length; ++offset) {
      code = (code << 6) |
             (static_cast<unsigned char>(text[index + offset]) & 0x3f);
    }
    char buffer[16];
    if (code <= 0xffff) {
      std::snprintf(buffer, sizeof(buffer), "\\u%04X", code);
      output.append(buffer);
    } else {
      const uint32_t value = code - 0x10000;
      const uint32_t high = 0xd800 + (value >> 10);
      const uint32_t low = 0xdc00 + (value & 0x3ff);
      std::snprintf(buffer, sizeof(buffer), "\\u%04X\\u%04X", high, low);
      output.append(buffer);
    }
    index += length;
  }
  return output;
}

std::string UnicodeUnescape(const std::string& text) {
  std::string output;
  for (std::size_t index = 0; index < text.size(); ++index) {
    if (text[index] != '\\' || index + 5 >= text.size() ||
        (text[index + 1] != 'u' && text[index + 1] != 'U')) {
      output.push_back(text[index]);
      continue;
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
    int code = 0;
    bool valid = true;
    for (std::size_t offset = 2; offset < 6; ++offset) {
      const int digit = hex(text[index + offset]);
      if (digit < 0) {
        valid = false;
        break;
      }
      code = code * 16 + digit;
    }
    if (!valid) {
      output.push_back(text[index]);
      continue;
    }
    if (code >= 0xd800 && code <= 0xdbff && index + 11 < text.size() &&
        text[index + 6] == '\\' &&
        (text[index + 7] == 'u' || text[index + 7] == 'U')) {
      int low = 0;
      bool low_valid = true;
      for (std::size_t offset = 8; offset < 12; ++offset) {
        const int digit = hex(text[index + offset]);
        if (digit < 0) {
          low_valid = false;
          break;
        }
        low = low * 16 + digit;
      }
      if (low_valid && low >= 0xdc00 && low <= 0xdfff) {
        const uint32_t combined =
            0x10000 + ((static_cast<uint32_t>(code) - 0xd800) << 10) +
            (static_cast<uint32_t>(low) - 0xdc00);
        output.push_back(static_cast<char>(0xf0 | (combined >> 18)));
        output.push_back(static_cast<char>(0x80 | ((combined >> 12) & 0x3f)));
        output.push_back(static_cast<char>(0x80 | ((combined >> 6) & 0x3f)));
        output.push_back(static_cast<char>(0x80 | (combined & 0x3f)));
        index += 11;
        continue;
      }
    }
    if (code < 0x80) {
      output.push_back(static_cast<char>(code));
    } else if (code < 0x800) {
      output.push_back(static_cast<char>(0xc0 | (code >> 6)));
      output.push_back(static_cast<char>(0x80 | (code & 0x3f)));
    } else {
      output.push_back(static_cast<char>(0xe0 | (code >> 12)));
      output.push_back(static_cast<char>(0x80 | ((code >> 6) & 0x3f)));
      output.push_back(static_cast<char>(0x80 | (code & 0x3f)));
    }
    index += 5;
  }
  return output;
}

bool RegexpMatch(const std::string& pattern, const std::string& text,
                 bool case_sensitive, bool* matched, std::string* error) {
  try {
    const std::regex expression(
        pattern, std::regex::ECMAScript |
                     (case_sensitive ? std::regex::flag_type{}
                                     : std::regex::flag_type(std::regex::icase)));
    if (matched != nullptr) {
      *matched = std::regex_search(text, expression);
    }
    return true;
  } catch (const std::regex_error& exception) {
    if (error != nullptr) {
      *error = std::string("invalid_regexp:") + exception.what();
    }
    return false;
  }
}

std::string RegexpReplace(const std::string& pattern, const std::string& text,
                          const std::string& replacement, bool case_sensitive,
                          std::string* error) {
  try {
    const std::regex expression(
        pattern, std::regex::ECMAScript |
                     (case_sensitive ? std::regex::flag_type{}
                                     : std::regex::flag_type(std::regex::icase)));
    return std::regex_replace(text, expression, replacement);
  } catch (const std::regex_error& exception) {
    if (error != nullptr) {
      *error = std::string("invalid_regexp:") + exception.what();
    }
    return text;
  }
}

std::string XmlFormat(const std::string& text, std::string* error) {
  std::string output;
  int depth = 0;
  std::size_t position = 0;
  while (position < text.size()) {
    const std::size_t open = text.find('<', position);
    if (open == std::string::npos) {
      const std::string tail = text.substr(position);
      if (tail.find_first_not_of(" \t\r\n") != std::string::npos) {
        output.append(std::string(static_cast<std::size_t>(depth) * 2, ' '));
        output.append(EscapeXml(tail));
        output.push_back('\n');
      }
      break;
    }
    if (open > position) {
      const std::string segment = text.substr(position, open - position);
      if (segment.find_first_not_of(" \t\r\n") != std::string::npos) {
        output.append(std::string(static_cast<std::size_t>(depth) * 2, ' '));
        output.append(EscapeXml(segment));
        output.push_back('\n');
      }
    }
    const std::size_t close = text.find('>', open);
    if (close == std::string::npos) {
      if (error != nullptr) {
        *error = "invalid_xml";
      }
      return text;
    }
    const std::string tag = text.substr(open, close - open + 1);
    const bool ending = tag.size() > 2 && tag[1] == '/';
    const bool self_closing = tag.size() > 2 && tag[tag.size() - 2] == '/';
    if (ending) {
      depth = depth > 0 ? depth - 1 : 0;
    }
    output.append(std::string(static_cast<std::size_t>(depth) * 2, ' '));
    output.append(tag);
    output.push_back('\n');
    if (!ending && !self_closing) {
      ++depth;
    }
    position = close + 1;
  }
  return output;
}

std::string CertificateSha256(const std::string& certificate) {
  return crypto::Sha256Hex(certificate);
}

}  // namespace aquascope::tools