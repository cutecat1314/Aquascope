#ifndef AQUASCOPE_CODEC_COMPRESSION_H
#define AQUASCOPE_CODEC_COMPRESSION_H

#include <cstddef>
#include <string>

namespace aquascope::codec {

enum class CompressionKind {
  kGzip = 0,
  kDeflate = 1,
  kZstd = 2,
  kBrotli = 3,
};

struct DecompressResult {
  bool ok = false;
  bool limit_hit = false;
  std::string data;
  std::string error;
};

DecompressResult DecompressPreview(CompressionKind kind,
                                   const std::string& input,
                                   std::size_t output_limit);

bool CompressionFromName(const std::string& name, CompressionKind* kind);
const char* CompressionName(CompressionKind kind);

}  // namespace aquascope::codec

#endif