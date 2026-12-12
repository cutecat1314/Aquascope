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
  bool ratio_hit = false;
  std::string data;
  std::string error;
};

// Both ceilings are checked while streaming output, so an expanding payload
// is stopped before the full result is appended. max_expansion_ratio is a
// multiple of the compressed input size; 0 disables only the ratio check.
// The ratio applies only after kRatioFloorBytes so tiny payloads with large
// headers are not rejected. The output-byte ceiling is always enforced.
constexpr std::size_t kDefaultMaxExpansionRatio = 512;
constexpr std::size_t kRatioFloorBytes = 1024u * 1024u;

DecompressResult DecompressPreview(
    CompressionKind kind, const std::string& input, std::size_t output_limit,
    std::size_t max_expansion_ratio = kDefaultMaxExpansionRatio);

bool CompressionFromName(const std::string& name, CompressionKind* kind);
const char* CompressionName(CompressionKind kind);

}  // namespace aquascope::codec

#endif