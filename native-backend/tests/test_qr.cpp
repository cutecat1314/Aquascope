#include "qr.h"
#include "json_value.h"

#include <cstdio>
#include <fstream>
#include <sstream>
#include <string>

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

std::string ReadAll(const std::string& path) {
  std::ifstream stream(path, std::ios::binary);
  std::ostringstream buffer;
  buffer << stream.rdbuf();
  return buffer.str();
}

}  // namespace

int main() {
  const std::string path = std::string(AQUASCOPE_SOURCE_DIR) +
                           "/test/fixtures/ohos_native_qr_compat/expected/qr.json";
  aquascope::json::Value fixture;
  const auto parsed = aquascope::json::Parse(ReadAll(path), &fixture);
  if (!parsed.ok) {
    std::fprintf(stderr, "qr fixture parse failed: %s\n", parsed.error.c_str());
    return 1;
  }
  const auto* cases = fixture.Find("cases");
  Check(cases != nullptr && cases->IsArray(), "qr fixture cases");
  if (cases != nullptr && cases->IsArray()) {
    for (const auto& item : cases->array) {
      const std::string text = item.Find("text")->AsString("");
      const int expected_size = static_cast<int>(item.Find("size")->AsInt(0));
      const auto* expected_rows = item.Find("rows");
      const auto matrix = aquascope::tools::GenerateQr(text, 'L');
      Check(matrix.ok, "qr generates");
      if (!matrix.ok) {
        std::fprintf(stderr, "qr error: %s\n", matrix.error.c_str());
        continue;
      }
      Check(matrix.size == expected_size, "qr size matches legacy");
      Check(expected_rows != nullptr &&
                static_cast<int>(expected_rows->array.size()) == matrix.size,
            "qr row count");
      if (expected_rows != nullptr) {
        for (std::size_t row = 0;
             row < matrix.rows.size() && row < expected_rows->array.size();
             ++row) {
          if (matrix.rows[row] != expected_rows->array[row].AsString("")) {
            std::fprintf(stderr, "qr row mismatch at %zu\n", row);
            ++g_failures;
            break;
          }
        }
      }
    }
  }
  const auto empty = aquascope::tools::GenerateQr("", 'L');
  Check(!empty.ok && empty.error == "empty_text", "qr empty text rejected");
  const auto medium = aquascope::tools::GenerateQr("hello", 'M');
  Check(medium.ok && medium.size > 0, "qr medium ecc");
  if (g_failures != 0) {
    std::fprintf(stderr, "%d qr check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("QR checks passed\n");
  return 0;
}