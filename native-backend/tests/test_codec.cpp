#include "compression.h"
#include "text_preview.h"

#include <brotli/encode.h>
#include <zlib.h>
#include <zstd.h>

#include <cstdio>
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

using aquascope::codec::CompressionKind;
using aquascope::codec::DecompressPreview;
using aquascope::codec::PreviewJsonTree;
using aquascope::codec::PreviewText;

std::string Payload(std::size_t size) {
  std::string data;
  for (std::size_t index = 0; index < size; ++index) {
    data.push_back(static_cast<char>('a' + (index % 26)));
  }
  return data;
}

std::string GzipCompress(const std::string& input) {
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
  return std::string(reinterpret_cast<const char*>(out.data()), out.size());
}

std::string DeflateCompress(const std::string& input) {
  z_stream stream{};
  deflateInit2(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15, 8,
               Z_DEFAULT_STRATEGY);
  std::vector<uint8_t> out(deflateBound(&stream, input.size()));
  stream.next_in = reinterpret_cast<Bytef*>(const_cast<char*>(input.data()));
  stream.avail_in = static_cast<uInt>(input.size());
  stream.next_out = out.data();
  stream.avail_out = static_cast<uInt>(out.size());
  deflate(&stream, Z_FINISH);
  out.resize(stream.total_out);
  deflateEnd(&stream);
  return std::string(reinterpret_cast<const char*>(out.data()), out.size());
}

std::string ZstdCompress(const std::string& input) {
  std::vector<uint8_t> out(ZSTD_compressBound(input.size()));
  const std::size_t written = ZSTD_compress(out.data(), out.size(),
                                            input.data(), input.size(), 3);
  out.resize(written);
  return std::string(reinterpret_cast<const char*>(out.data()), out.size());
}

std::string BrotliCompress(const std::string& input) {
  std::size_t size = BrotliEncoderMaxCompressedSize(input.size());
  std::vector<uint8_t> out(size);
  BrotliEncoderCompress(5, 22, BROTLI_MODE_GENERIC, input.size(),
                        reinterpret_cast<const uint8_t*>(input.data()), &size,
                        out.data());
  out.resize(size);
  return std::string(reinterpret_cast<const char*>(out.data()), out.size());
}

void TestRoundTrips() {
  const std::string data = Payload(64 * 1024);
  const struct {
    CompressionKind kind;
    std::string compressed;
  } cases[] = {
      {CompressionKind::kGzip, GzipCompress(data)},
      {CompressionKind::kDeflate, DeflateCompress(data)},
      {CompressionKind::kZstd, ZstdCompress(data)},
      {CompressionKind::kBrotli, BrotliCompress(data)},
  };
  for (const auto& item : cases) {
    const auto result = DecompressPreview(item.kind, item.compressed,
                                          data.size() + 1024);
    Check(result.ok && result.data == data, "compression round-trip");
  }

  const auto limited = DecompressPreview(CompressionKind::kGzip,
                                         GzipCompress(data), 1024);
  Check(limited.limit_hit && limited.error == "preview_limit",
        "decompress preview limit reported");

  // A highly repetitive payload expands beyond the default 512x ceiling;
  // its final size stays under the byte ceiling so the ratio check is what
  // stops decoding.
  const std::string repetitive(16u * 1024u * 1024u, '\0');
  const std::string bomb = GzipCompress(repetitive);
  const auto ratio_limited =
      DecompressPreview(CompressionKind::kGzip, bomb, 32u * 1024u * 1024u);
  Check(ratio_limited.ratio_hit &&
            ratio_limited.error == "compression_ratio_limit" &&
            ratio_limited.data.size() < repetitive.size(),
        "gzip expansion ratio rejected before full output");
  const auto ratio_disabled =
      DecompressPreview(CompressionKind::kGzip, bomb, 32u * 1024u * 1024u, 0);
  Check(ratio_disabled.ok && ratio_disabled.data == repetitive,
        "ratio opt-out preserves explicit full-preview behavior");
  const auto ratio_generous = DecompressPreview(
      CompressionKind::kGzip, GzipCompress(data), data.size() + 1024, 4096);
  Check(ratio_generous.ok, "ordinary compression stays under ratio ceiling");

  std::string truncated = GzipCompress(data);
  truncated.resize(truncated.size() / 2);
  const auto broken = DecompressPreview(CompressionKind::kGzip, truncated,
                                        data.size() + 1024);
  Check(!broken.ok, "truncated compression rejected");
}

void TestTextPreview() {
  const auto utf8 = PreviewText("中文abc", 1024);
  Check(utf8.ok && !utf8.hex_fallback && utf8.text == "中文abc",
        "utf8 preview text");

  std::string binary;
  binary.push_back(static_cast<char>(0xff));
  binary.push_back(static_cast<char>(0xfe));
  const auto hex = PreviewText(binary, 1024);
  Check(hex.ok && hex.hex_fallback && hex.text == "FF FE",
        "invalid utf8 falls back to hex");
  Check(aquascope::codec::IsValidUtf8("中文"), "utf8 validator accepts text");
  Check(!aquascope::codec::IsValidUtf8(binary), "utf8 validator rejects binary");

  const auto exact = PreviewText(Payload(64 * 1024), 64 * 1024);
  Check(exact.ok, "preview accepts exact limit");
  const auto over = PreviewText(Payload(64 * 1024 + 1), 64 * 1024);
  Check(over.limit_hit && over.error == "preview_limit",
        "preview rejects oversize");

  const auto json_tree = PreviewJsonTree(Payload(512 * 1024), 512 * 1024);
  Check(json_tree.ok, "json tree accepts 512 KiB");
  const auto json_over = PreviewJsonTree(Payload(512 * 1024 + 1), 512 * 1024);
  Check(json_over.limit_hit, "json tree rejects oversize");
}

void TestNames() {
  CompressionKind kind = CompressionKind::kGzip;
  Check(aquascope::codec::CompressionFromName("gzip", &kind) &&
            kind == CompressionKind::kGzip,
        "gzip name");
  Check(aquascope::codec::CompressionFromName("BR", &kind) &&
            kind == CompressionKind::kBrotli,
        "brotli name alias");
  Check(!aquascope::codec::CompressionFromName("identity", &kind),
        "unknown compression name rejected");
  Check(std::string(aquascope::codec::CompressionName(CompressionKind::kZstd)) ==
            "zstd",
        "compression name stable");
}

}  // namespace

int main() {
  TestRoundTrips();
  TestTextPreview();
  TestNames();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d codec check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Codec checks passed\n");
  return 0;
}