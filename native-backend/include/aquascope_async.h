#ifndef AQUASCOPE_ASYNC_H
#define AQUASCOPE_ASYNC_H

#include <cstddef>
#include <cstdint>

namespace aquascope {

constexpr std::size_t kMessageLimitBytes = 4u * 1024u * 1024u;

enum class Encoding : uint32_t {
  kBinary = 0,
  kUtf8 = 1,
  kBase64 = 2,
};

inline std::size_t EncodedSize(std::size_t raw_bytes, Encoding encoding) {
  switch (encoding) {
    case Encoding::kBase64:
      return ((raw_bytes + 2u) / 3u) * 4u;
    case Encoding::kUtf8:
    case Encoding::kBinary:
    default:
      return raw_bytes;
  }
}

inline bool FitsMessageLimit(std::size_t raw_bytes, Encoding encoding) {
  return EncodedSize(raw_bytes, encoding) <= kMessageLimitBytes;
}

}  // namespace aquascope

#endif