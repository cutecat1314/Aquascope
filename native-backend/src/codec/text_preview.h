#ifndef AQUASCOPE_CODEC_TEXT_PREVIEW_H
#define AQUASCOPE_CODEC_TEXT_PREVIEW_H

#include <cstddef>
#include <string>

namespace aquascope::codec {

constexpr std::size_t kFormatPreviewLimit = 64 * 1024;
constexpr std::size_t kJsonTreeLimit = 512 * 1024;

struct PreviewResult {
  bool ok = false;
  bool limit_hit = false;
  bool hex_fallback = false;
  std::string text;
  std::string error;
};

PreviewResult PreviewText(const std::string& raw,
                          std::size_t limit = kFormatPreviewLimit);
PreviewResult PreviewJsonTree(const std::string& raw,
                              std::size_t limit = kJsonTreeLimit);
bool IsValidUtf8(const std::string& raw);
std::string HexPreview(const std::string& raw);

}  // namespace aquascope::codec

#endif