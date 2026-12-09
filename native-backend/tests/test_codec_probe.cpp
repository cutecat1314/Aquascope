#include <brotli/decode.h>
#include <brotli/encode.h>
#include <zlib.h>
#include <zstd.h>

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

std::string Payload(std::size_t size) {
  std::string data;
  data.reserve(size);
  for (std::size_t i = 0; i < size; ++i) {
    data.push_back(static_cast<char>('a' + (i % 26)));
  }
  return data;
}

std::vector<uint8_t> GzipCompress(const std::string& input) {
  z_stream stream{};
  deflateInit2(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8,
               Z_DEFAULT_STRATEGY);
  std::vector<uint8_t> out(deflateBound(&stream, input.size()));
  stream.next_in = reinterpret_cast<Bytef*>(const_cast<char*>(input.data()));
  stream.avail_in = static_cast<uInt>(input.size());
  stream.next_out = out.data();
  stream.avail_out = static_cast<uInt>(out.size());
  deflate(&stream, Z_FINISH);
  out.resize(stream.total_out);
  deflateEnd(&stream);
  return out;
}

struct InflateResult {
  bool complete = false;
  bool limit_hit = false;
  bool error = false;
  std::string output;
};

InflateResult InflateWithLimit(const std::vector<uint8_t>& input,
                               std::size_t limit) {
  InflateResult result;
  z_stream stream{};
  if (inflateInit2(&stream, 15 + 32) != Z_OK) {
    result.error = true;
    return result;
  }
  stream.next_in = const_cast<Bytef*>(input.data());
  stream.avail_in = static_cast<uInt>(input.size());

  uint8_t buffer[256];
  while (true) {
    stream.next_out = buffer;
    stream.avail_out = sizeof(buffer);
    const int rc = inflate(&stream, Z_NO_FLUSH);
    const std::size_t produced = sizeof(buffer) - stream.avail_out;
    if (result.output.size() + produced > limit) {
      result.limit_hit = true;
      break;
    }
    result.output.append(reinterpret_cast<const char*>(buffer), produced);
    if (rc == Z_STREAM_END) {
      result.complete = true;
      break;
    }
    if (rc == Z_OK || rc == Z_BUF_ERROR) {
      if (stream.avail_in == 0 && produced == 0) {
        result.error = true;
        break;
      }
      continue;
    }
    result.error = true;
    break;
  }
  inflateEnd(&stream);
  return result;
}

void TestGzip() {
  const std::string source = Payload(1024 * 1024);
  const std::vector<uint8_t> compressed = GzipCompress(source);
  Check(!compressed.empty(), "gzip produces output");
  Check(compressed.size() < source.size(), "gzip compresses repetitive data");

  InflateResult full = InflateWithLimit(compressed, source.size() + 1024);
  Check(full.complete && !full.error, "gzip round-trip completes");
  Check(full.output == source, "gzip round-trip bytes are identical");

  InflateResult limited = InflateWithLimit(compressed, 4096);
  Check(limited.limit_hit, "preview limit stops inflate");
  Check(!limited.complete, "limited inflate reports incomplete");
  Check(limited.output.size() <= 4096, "limited output stays under budget");

  std::vector<uint8_t> truncated(compressed.begin(), compressed.end() - 8);
  InflateResult broken = InflateWithLimit(truncated, source.size() + 1024);
  Check(!broken.complete, "truncated gzip is not treated as complete");
}

void TestZstd() {
  const std::string source = Payload(256 * 1024);
  std::vector<uint8_t> compressed(ZSTD_compressBound(source.size()));
  const std::size_t written =
      ZSTD_compress(compressed.data(), compressed.size(), source.data(),
                    source.size(), 3);
  Check(!ZSTD_isError(written), "zstd compress succeeds");
  compressed.resize(written);

  std::vector<uint8_t> restored(source.size());
  const std::size_t restored_size =
      ZSTD_decompress(restored.data(), restored.size(), compressed.data(),
                      compressed.size());
  Check(!ZSTD_isError(restored_size) && restored_size == source.size(),
        "zstd decompress size matches");
  Check(std::memcmp(restored.data(), source.data(), source.size()) == 0,
        "zstd round-trip bytes are identical");

  std::vector<uint8_t> truncated(
      compressed.begin(),
      compressed.begin() +
          static_cast<std::ptrdiff_t>(compressed.size() / 2));
  const std::size_t failed = ZSTD_decompress(restored.data(), restored.size(),
                                              truncated.data(), truncated.size());
  Check(ZSTD_isError(failed), "truncated zstd returns explicit error");
}

void TestBrotli() {
  const std::string source = Payload(128 * 1024);
  std::size_t encoded_size = BrotliEncoderMaxCompressedSize(source.size());
  std::vector<uint8_t> encoded(encoded_size);
  const BROTLI_BOOL ok = BrotliEncoderCompress(
      5, 22, BROTLI_MODE_GENERIC, source.size(),
      reinterpret_cast<const uint8_t*>(source.data()), &encoded_size,
      encoded.data());
  Check(ok == BROTLI_TRUE, "brotli compress succeeds");
  encoded.resize(encoded_size);

  std::vector<uint8_t> decoded(source.size());
  std::size_t decoded_size = decoded.size();
  const BrotliDecoderResult rc = BrotliDecoderDecompress(
      encoded.size(), encoded.data(), &decoded_size, decoded.data());
  Check(rc == BROTLI_DECODER_RESULT_SUCCESS, "brotli decompress succeeds");
  Check(decoded_size == source.size() &&
            std::memcmp(decoded.data(), source.data(), source.size()) == 0,
        "brotli round-trip bytes are identical");

  std::vector<uint8_t> truncated(
      encoded.begin(),
      encoded.begin() + static_cast<std::ptrdiff_t>(encoded.size() / 2));
  decoded_size = decoded.size();
  const BrotliDecoderResult broken = BrotliDecoderDecompress(
      truncated.size(), truncated.data(), &decoded_size, decoded.data());
  Check(broken != BROTLI_DECODER_RESULT_SUCCESS,
        "truncated brotli reports failure");
}

void TestEmptyAndBoundary() {
  const std::string empty;
  const std::vector<uint8_t> compressed = GzipCompress(empty);
  InflateResult result = InflateWithLimit(compressed, 1);
  Check(result.complete && result.output.empty(), "empty gzip round-trip");

  const std::string exact(32, 'z');
  InflateResult edge = InflateWithLimit(GzipCompress(exact), exact.size());
  Check(edge.complete && edge.output == exact,
        "inflate fits exactly at limit");
}

}  // namespace

int main() {
  TestGzip();
  TestZstd();
  TestBrotli();
  TestEmptyAndBoundary();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d codec probe check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Codec probe checks passed (zlib %s, zstd %s, brotli %u)\n",
              zlibVersion(), ZSTD_versionString(), BrotliDecoderVersion());
  return 0;
}