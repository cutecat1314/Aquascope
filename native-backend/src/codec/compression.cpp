#include "compression.h"

#include <brotli/decode.h>
#include <zlib.h>
#include <zstd.h>

#include <algorithm>
#include <cctype>
#include <vector>

namespace aquascope::codec {
namespace {

DecompressResult LimitResult() {
  DecompressResult result;
  result.limit_hit = true;
  result.error = "preview_limit";
  return result;
}

DecompressResult RatioLimitResult() {
  DecompressResult result;
  result.ratio_hit = true;
  result.error = "compression_ratio_limit";
  return result;
}

bool ExceedsRatio(std::size_t produced, std::size_t input_size,
                  std::size_t max_ratio) {
  if (max_ratio == 0 || input_size == 0 || produced < kRatioFloorBytes) {
    return false;
  }
  // produced > input_size * max_ratio without overflowing the product:
  // (produced - 1) / max_ratio >= input_size is exactly that condition.
  return (produced - 1) / max_ratio >= input_size;
}

// Returns true when either ceiling was hit. The caller must stop decoding and
// destroy its decoder before returning the matching result.
bool ExceedsLimits(std::size_t produced, std::size_t input_size,
                   std::size_t output_limit, std::size_t max_ratio,
                   DecompressResult* result) {
  if (produced > output_limit) {
    *result = LimitResult();
    return true;
  }
  if (ExceedsRatio(produced, input_size, max_ratio)) {
    *result = RatioLimitResult();
    return true;
  }
  return false;
}

DecompressResult ErrorResult(const char* error) {
  DecompressResult result;
  result.error = error;
  return result;
}

DecompressResult Inflate(const std::string& input, std::size_t limit,
                         bool gzip, std::size_t max_ratio) {
  z_stream stream{};
  if (inflateInit2(&stream, gzip ? 15 + 32 : 15) != Z_OK) {
    return ErrorResult("inflate_init_failed");
  }
  stream.next_in = reinterpret_cast<Bytef*>(const_cast<char*>(input.data()));
  stream.avail_in = static_cast<uInt>(input.size());
  DecompressResult result;
  uint8_t buffer[16384];
  while (true) {
    stream.next_out = buffer;
    stream.avail_out = sizeof(buffer);
    const int rc = inflate(&stream, Z_NO_FLUSH);
    const std::size_t produced = sizeof(buffer) - stream.avail_out;
    if (ExceedsLimits(result.data.size() + produced, input.size(), limit,
                     max_ratio, &result)) {
      inflateEnd(&stream);
      return result;
    }
    result.data.append(reinterpret_cast<const char*>(buffer), produced);
    if (rc == Z_STREAM_END) {
      result.ok = true;
      break;
    }
    if (rc != Z_OK && rc != Z_BUF_ERROR) {
      result.error = "decompress_error";
      break;
    }
    if (stream.avail_in == 0 && produced == 0) {
      result.error = "truncated_input";
      break;
    }
  }
  inflateEnd(&stream);
  return result;
}

DecompressResult InflateZstd(const std::string& input, std::size_t limit,
                             std::size_t max_ratio) {
  ZSTD_DStream* stream = ZSTD_createDStream();
  if (stream == nullptr) {
    return ErrorResult("zstd_init_failed");
  }
  ZSTD_initDStream(stream);
  ZSTD_inBuffer in{input.data(), input.size(), 0};
  std::vector<char> buffer(16384);
  DecompressResult result;
  bool completed = false;
  while (in.pos < in.size) {
    ZSTD_outBuffer out{buffer.data(), buffer.size(), 0};
    const std::size_t rc = ZSTD_decompressStream(stream, &out, &in);
    if (ZSTD_isError(rc)) {
      result.error = "zstd_error";
      break;
    }
    if (ExceedsLimits(result.data.size() + out.pos, input.size(), limit,
                     max_ratio, &result)) {
      ZSTD_freeDStream(stream);
      return result;
    }
    result.data.append(buffer.data(), out.pos);
    if (rc == 0) {
      completed = true;
      break;
    }
    if (out.pos == 0 && in.pos == in.size) {
      result.error = "truncated_input";
      break;
    }
  }
  ZSTD_freeDStream(stream);
  if (result.error.empty()) {
    result.ok = completed;
    if (!completed && in.pos == in.size) {
      result.error = "truncated_input";
    }
  }
  return result;
}

DecompressResult InflateBrotli(const std::string& input, std::size_t limit,
                               std::size_t max_ratio) {
  BrotliDecoderState* state =
      BrotliDecoderCreateInstance(nullptr, nullptr, nullptr);
  if (state == nullptr) {
    return ErrorResult("brotli_init_failed");
  }
  const uint8_t* next_in = reinterpret_cast<const uint8_t*>(input.data());
  std::size_t available_in = input.size();
  uint8_t buffer[16384];
  DecompressResult result;
  while (true) {
    std::size_t available_out = sizeof(buffer);
    uint8_t* next_out = buffer;
    const BrotliDecoderResult rc = BrotliDecoderDecompressStream(
        state, &available_in, &next_in, &available_out, &next_out, nullptr);
    const std::size_t produced = sizeof(buffer) - available_out;
    if (ExceedsLimits(result.data.size() + produced, input.size(), limit,
                     max_ratio, &result)) {
      BrotliDecoderDestroyInstance(state);
      return result;
    }
    result.data.append(reinterpret_cast<const char*>(buffer), produced);
    if (rc == BROTLI_DECODER_RESULT_SUCCESS) {
      result.ok = true;
      break;
    }
    if (rc == BROTLI_DECODER_RESULT_ERROR) {
      result.error = "brotli_error";
      break;
    }
    if (rc == BROTLI_DECODER_RESULT_NEEDS_MORE_INPUT && available_in == 0) {
      result.error = "truncated_input";
      break;
    }
  }
  BrotliDecoderDestroyInstance(state);
  return result;
}

}  // namespace

DecompressResult DecompressPreview(CompressionKind kind,
                                   const std::string& input,
                                   std::size_t output_limit,
                                   std::size_t max_expansion_ratio) {
  if (output_limit == 0) {
    return ErrorResult("invalid_limit");
  }
  switch (kind) {
    case CompressionKind::kGzip:
      return Inflate(input, output_limit, true, max_expansion_ratio);
    case CompressionKind::kDeflate:
      return Inflate(input, output_limit, false, max_expansion_ratio);
    case CompressionKind::kZstd:
      return InflateZstd(input, output_limit, max_expansion_ratio);
    case CompressionKind::kBrotli:
      return InflateBrotli(input, output_limit, max_expansion_ratio);
  }
  return ErrorResult("unknown_kind");
}

bool CompressionFromName(const std::string& name, CompressionKind* kind) {
  if (kind == nullptr) {
    return false;
  }
  std::string lower;
  for (const char ch : name) {
    lower.push_back(static_cast<char>(std::tolower(static_cast<unsigned char>(ch))));
  }
  if (lower == "gzip") {
    *kind = CompressionKind::kGzip;
    return true;
  }
  if (lower == "deflate") {
    *kind = CompressionKind::kDeflate;
    return true;
  }
  if (lower == "zstd") {
    *kind = CompressionKind::kZstd;
    return true;
  }
  if (lower == "br" || lower == "brotli") {
    *kind = CompressionKind::kBrotli;
    return true;
  }
  return false;
}

const char* CompressionName(CompressionKind kind) {
  switch (kind) {
    case CompressionKind::kGzip:
      return "gzip";
    case CompressionKind::kDeflate:
      return "deflate";
    case CompressionKind::kZstd:
      return "zstd";
    case CompressionKind::kBrotli:
      return "br";
    default:
      return "identity";
  }
}

}  // namespace aquascope::codec