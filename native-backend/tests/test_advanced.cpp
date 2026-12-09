#include "advanced.h"
#include "json_value.h"
#include "text_diff.h"

#include <cstdio>
#include <fstream>
#include <sstream>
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

std::string ReadAll(const std::string& path) {
  std::ifstream stream(path, std::ios::binary);
  std::ostringstream buffer;
  buffer << stream.rdbuf();
  return buffer.str();
}

std::string Base64Decode(const std::string& input) {
  static const char* alphabet =
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  int table[256];
  for (int& value : table) {
    value = -1;
  }
  for (int index = 0; index < 64; ++index) {
    table[static_cast<unsigned char>(alphabet[index])] = index;
  }
  std::string output;
  int buffer = 0;
  int bits = 0;
  for (const char ch : input) {
    if (ch == '=' || ch == '\r' || ch == '\n') {
      continue;
    }
    const int value = table[static_cast<unsigned char>(ch)];
    if (value < 0) {
      return {};
    }
    buffer = (buffer << 6) | value;
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      output.push_back(static_cast<char>((buffer >> bits) & 0xff));
    }
  }
  return output;
}

std::string Base64Encode(const std::string& input) {
  static const char* alphabet =
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string output;
  std::size_t position = 0;
  while (position < input.size()) {
    const unsigned char first = static_cast<unsigned char>(input[position]);
    const unsigned char second = position + 1 < input.size()
                                     ? static_cast<unsigned char>(input[position + 1])
                                     : 0;
    const unsigned char third = position + 2 < input.size()
                                    ? static_cast<unsigned char>(input[position + 2])
                                    : 0;
    output.push_back(alphabet[first >> 2]);
    output.push_back(alphabet[((first & 0x03) << 4) | (second >> 4)]);
    output.push_back(position + 1 < input.size()
                         ? alphabet[((second & 0x0f) << 2) | (third >> 6)]
                         : '=');
    output.push_back(position + 2 < input.size() ? alphabet[third & 0x3f] : '=');
    position += 3;
  }
  return output;
}

std::string Text(const aquascope::json::Value& value, const std::string& key) {
  const auto* found = value.Find(key);
  return found != nullptr ? found->AsString("") : "";
}

void TestTextDiff(const aquascope::json::Value& fixture) {
  const auto* cases = fixture.Find("textDiff");
  if (cases == nullptr || !cases->IsArray()) {
    Check(false, "advanced textDiff fixture");
    return;
  }
  for (const auto& item : cases->array) {
    const auto lines = aquascope::tools::DiffLines(Text(item, "left"),
                                                  Text(item, "right"));
    const auto* expected = item.Find("diffs");
    Check(expected != nullptr && expected->IsArray(), "advanced diff expected");
    if (expected == nullptr || !expected->IsArray() ||
        lines.size() != expected->array.size()) {
      Check(false, "advanced diff size");
      continue;
    }
    for (std::size_t index = 0; index < lines.size(); ++index) {
      const auto& want = expected->array[index];
      const std::string type =
          lines[index].type == aquascope::tools::LineDiffType::kEqual
              ? "equal"
              : lines[index].type == aquascope::tools::LineDiffType::kInsert
                    ? "insert"
                    : "delete";
      Check(type == Text(want, "type"), "advanced diff type");
      Check(lines[index].text == Text(want, "text"), "advanced diff text");
      const auto* left = want.Find("leftLine");
      Check(lines[index].left_line ==
                (left != nullptr && !left->IsNull() ? static_cast<int>(left->AsInt(-1)) : -1),
            "advanced diff left line");
      const auto* right = want.Find("rightLine");
      Check(lines[index].right_line ==
                (right != nullptr && !right->IsNull() ? static_cast<int>(right->AsInt(-1)) : -1),
            "advanced diff right line");
    }
  }
}

void TestXml(const aquascope::json::Value& fixture) {
  const auto* cases = fixture.Find("xml");
  for (const auto& item : cases->array) {
    Check(aquascope::tools::XmlPretty(Text(item, "input")) ==
              Text(item, "output"),
          "advanced xml pretty");
  }
}

void TestMultipart(const aquascope::json::Value& fixture) {
  const auto* section = fixture.Find("multipart");
  const std::string boundary = Text(*section, "boundary");
  aquascope::tools::MultipartForm form;
  aquascope::tools::MultipartPart text;
  text.name = "field";
  text.value = "value";
  form.parts.push_back(text);
  aquascope::tools::MultipartPart file;
  file.name = "file";
  file.is_file = true;
  file.file_name = "a.txt";
  file.bytes = "file-content";
  file.content_type = "text/plain";
  form.parts.push_back(file);
  const std::string built = aquascope::tools::BuildMultipart(form, boundary);
  Check(Base64Encode(built) == Text(*section, "builtBase64"),
        "advanced multipart build");
  const aquascope::tools::MultipartForm parsed = aquascope::tools::ParseMultipart(
      built, "multipart/form-data; boundary=" + boundary);
  const auto* expected = section->Find("parsed");
  Check(expected != nullptr && parsed.parts.size() == expected->array.size(),
        "advanced multipart parse count");
  if (expected != nullptr && parsed.parts.size() == expected->array.size()) {
    for (std::size_t index = 0; index < parsed.parts.size(); ++index) {
      const auto& want = expected->array[index];
      Check(parsed.parts[index].name == Text(want, "name"),
            "advanced multipart name");
      Check(parsed.parts[index].is_file == (Text(want, "kind") == "file"),
            "advanced multipart kind");
      Check(parsed.parts[index].value == Text(want, "value"),
            "advanced multipart value");
      Check(Base64Encode(parsed.parts[index].bytes) ==
                Text(want, "contentBase64"),
            "advanced multipart bytes");
      Check(parsed.parts[index].content_type == Text(want, "contentType"),
            "advanced multipart content type");
    }
  }
}

void TestCurl(const aquascope::json::Value& fixture) {
  const auto& section = *fixture.Find("curl");
  aquascope::tools::CurlRequest request;
  request.method = "POST";
  request.url = "https://curl.test/api?a=1";
  request.headers = {{"Content-Type", "application/json"},
                     {"Authorization", "Bearer token"},
                     {"Accept-Encoding", "gzip, br"},
                     {"Content-Length", "9"}};
  request.body = "{\"a\":true}";
  const std::string exported = aquascope::tools::CurlExport(request);
  if (exported != Text(section, "export")) {
    std::fprintf(stderr, "curl actual:\n%s\n", exported.c_str());
  }
  Check(exported == Text(section, "export"), "advanced curl export");

  const auto* parsed = section.Find("parse");
  aquascope::tools::CurlRequest out;
  std::string error;
  Check(aquascope::tools::CurlParse(
            "curl -X POST 'https://curl.test/parsed' -H 'X-Test: yes' -H "
            "'Content-Type: application/json' -d '{\"k\":1}'",
            &out, &error),
        "advanced curl parse");
  Check(out.method == Text(*parsed, "method"), "advanced curl method");
  Check(out.url == Text(*parsed, "url"), "advanced curl url");
  Check(out.body == Text(*parsed, "body"), "advanced curl body");
  bool saw_header = false;
  for (const auto& header : out.headers) {
    if (header.first == "X-Test" && header.second == "yes") {
      saw_header = true;
    }
  }
  Check(saw_header, "advanced curl header");
}

void TestAes(const aquascope::json::Value& fixture) {
  const auto& section = *fixture.Find("aes");
  const std::string plain = Base64Decode(Text(section, "plainBase64"));
  const std::string cipher = Base64Decode(Text(section, "cipherBase64"));
  const std::string key = Text(section, "key");
  const std::string iv = Text(section, "iv");
  const auto encrypted = aquascope::tools::AesEncrypt(
      plain, key, iv, Text(section, "mode"), Text(section, "padding"),
      static_cast<int>(section.Find("keyLength")->AsInt(128)));
  Check(encrypted.ok, "advanced aes encrypt");
  Check(encrypted.bytes == cipher, "advanced aes cipher matches legacy");
  const auto decrypted = aquascope::tools::AesDecrypt(
      cipher, key, iv, Text(section, "mode"), Text(section, "padding"),
      static_cast<int>(section.Find("keyLength")->AsInt(128)));
  Check(decrypted.ok, "advanced aes decrypt");
  Check(decrypted.bytes == plain, "advanced aes plaintext matches legacy");
}

}  // namespace

int main() {
  const std::string path = std::string(AQUASCOPE_SOURCE_DIR) +
                           "/test/fixtures/ohos_native_advanced_compat/expected/"
                           "advanced.json";
  aquascope::json::Value fixture;
  const auto parsed = aquascope::json::Parse(ReadAll(path), &fixture);
  if (!parsed.ok) {
    std::fprintf(stderr, "advanced fixture parse failed: %s\n",
                 parsed.error.c_str());
    return 1;
  }
  TestTextDiff(fixture);
  TestXml(fixture);
  TestMultipart(fixture);
  TestCurl(fixture);
  TestAes(fixture);
  if (g_failures != 0) {
    std::fprintf(stderr, "%d advanced check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Advanced checks passed\n");
  return 0;
}