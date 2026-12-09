#include "text_preview.h"

#include <cstdint>
#include <cstdio>

namespace aquascope::codec {

bool IsValidUtf8(const std::string& raw) {
  std::size_t index = 0;
  while (index < raw.size()) {
    const unsigned char byte = static_cast<unsigned char>(raw[index]);
    if (byte < 0x80) {
      ++index;
      continue;
    }
    int continuation = 0;
    uint32_t code_point = 0;
    if ((byte & 0xe0) == 0xc0) {
      continuation = 1;
      code_point = byte & 0x1f;
    } else if ((byte & 0xf0) == 0xe0) {
      continuation = 2;
      code_point = byte & 0x0f;
    } else if ((byte & 0xf8) == 0xf0) {
      continuation = 3;
      code_point = byte & 0x07;
    } else {
      return false;
    }
    if (index + static_cast<std::size_t>(continuation) >= raw.size()) {
      return false;
    }
    for (int offset = 1; offset <= continuation; ++offset) {
      const unsigned char next = static_cast<unsigned char>(raw[index + offset]);
      if ((next & 0xc0) != 0x80) {
        return false;
      }
      code_point = (code_point << 6) | (next & 0x3f);
    }
    if ((continuation == 1 && code_point < 0x80) ||
        (continuation == 2 && code_point < 0x800) ||
        (continuation == 3 && code_point < 0x10000) ||
        code_point > 0x10ffff ||
        (code_point >= 0xd800 && code_point <= 0xdfff)) {
      return false;
    }
    index += static_cast<std::size_t>(continuation) + 1;
  }
  return true;
}

std::string HexPreview(const std::string& raw) {
  std::string out;
  out.reserve(raw.size() * 3);
  for (const unsigned char byte : raw) {
    char buffer[4];
    std::snprintf(buffer, sizeof(buffer), "%02X", byte);
    if (!out.empty()) {
      out.push_back(' ');
    }
    out += buffer;
  }
  return out;
}

PreviewResult PreviewText(const std::string& raw, std::size_t limit) {
  PreviewResult result;
  if (raw.size() > limit) {
    result.limit_hit = true;
    result.error = "preview_limit";
    return result;
  }
  if (IsValidUtf8(raw)) {
    result.text = raw;
  } else {
    result.hex_fallback = true;
    result.text = HexPreview(raw);
  }
  result.ok = true;
  return result;
}

PreviewResult PreviewJsonTree(const std::string& raw, std::size_t limit) {
  return PreviewText(raw, limit);
}

}  // namespace aquascope::codec