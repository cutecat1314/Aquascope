#include "crypto_body.h"

#include <openssl/evp.h>

#include <cctype>
#include <cstring>
#include <regex>

namespace aquascope::codec {
namespace {

const char* kBase64Alphabet =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

std::string Base64Decode(const std::string& input) {
  int table[256];
  std::memset(table, -1, sizeof(table));
  for (int index = 0; index < 64; ++index) {
    table[static_cast<unsigned char>(kBase64Alphabet[index])] = index;
  }
  std::string output;
  output.reserve(input.size() * 3 / 4);
  int buffer = 0;
  int bits = 0;
  for (const char ch : input) {
    const int value = table[static_cast<unsigned char>(ch)];
    if (value < 0) {
      continue;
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

bool MaybeBase64(const std::string& value) {
  if (value.size() % 4 != 0) {
    return false;
  }
  for (const char ch : value) {
    if (!std::isalnum(static_cast<unsigned char>(ch)) && ch != '+' &&
        ch != '/' && ch != '=' && ch != '\r' && ch != '\n') {
      return false;
    }
  }
  return true;
}

bool FromBase64Text(const std::string& body, std::string* out) {
  std::size_t begin = 0;
  std::size_t end = body.size();
  while (begin < end && std::isspace(static_cast<unsigned char>(body[begin]))) {
    ++begin;
  }
  while (end > begin && std::isspace(static_cast<unsigned char>(body[end - 1]))) {
    --end;
  }
  const std::string trimmed = body.substr(begin, end - begin);
  if (trimmed.empty() || !MaybeBase64(trimmed)) {
    return false;
  }
  std::string decoded = Base64Decode(trimmed);
  if (decoded.empty()) {
    return false;
  }
  *out = std::move(decoded);
  return true;
}

std::vector<unsigned char> KeyBytes(const std::string& value,
                                    std::size_t length) {
  std::string source = value;
  if (source.rfind("base64:", 0) == 0) {
    const std::string decoded = Base64Decode(source.substr(7));
    if (!decoded.empty()) {
      source = decoded;
    }
  }
  std::vector<unsigned char> bytes(length, 0);
  for (std::size_t index = 0;
       index < length && index < source.size(); ++index) {
    bytes[index] = static_cast<unsigned char>(source[index]);
  }
  return bytes;
}

const EVP_CIPHER* CipherFor(const std::string& mode, int key_length) {
  const bool cbc = mode == "CBC";
  switch (key_length) {
    case 192:
      return cbc ? EVP_aes_192_cbc() : EVP_aes_192_ecb();
    case 256:
      return cbc ? EVP_aes_256_cbc() : EVP_aes_256_ecb();
    default:
      return cbc ? EVP_aes_128_cbc() : EVP_aes_128_ecb();
  }
}

bool AesDecrypt(const std::string& input, const CryptoKeyConfig& config,
                const std::string& iv_text, std::string* out) {
  if (input.empty() || input.size() % 16 != 0) {
    return false;
  }
  const std::size_t key_length =
      config.key_length == 192 || config.key_length == 256
          ? static_cast<std::size_t>(config.key_length / 8)
          : 16;
  const std::vector<unsigned char> key = KeyBytes(config.key, key_length);
  std::vector<unsigned char> iv(16, 0);
  if (config.mode == "CBC") {
    const std::vector<unsigned char> provided = KeyBytes(iv_text, 16);
    for (std::size_t index = 0; index < 16; ++index) {
      iv[index] = index < provided.size() ? provided[index] : 0;
    }
  }
  const EVP_CIPHER* cipher = CipherFor(config.mode, config.key_length);
  if (cipher == nullptr) {
    return false;
  }
  EVP_CIPHER_CTX* context = EVP_CIPHER_CTX_new();
  if (context == nullptr) {
    return false;
  }
  bool ok = EVP_DecryptInit_ex(context, cipher, nullptr, key.data(),
                               config.mode == "CBC" ? iv.data() : nullptr) == 1;
  if (ok) {
    ok = EVP_CIPHER_CTX_set_padding(context, 0) == 1;
  }
  std::string output(input.size() + 16, '\0');
  int written = 0;
  if (ok) {
    ok = EVP_DecryptUpdate(context, reinterpret_cast<unsigned char*>(&output[0]),
                           &written,
                           reinterpret_cast<const unsigned char*>(input.data()),
                           static_cast<int>(input.size())) == 1;
  }
  int final_written = 0;
  if (ok) {
    ok = EVP_DecryptFinal_ex(
             context,
             reinterpret_cast<unsigned char*>(&output[0]) + written,
             &final_written) == 1;
  }
  EVP_CIPHER_CTX_free(context);
  if (!ok) {
    return false;
  }
  output.resize(static_cast<std::size_t>(written + final_written));

  if (config.padding == "PKCS7") {
    if (output.empty()) {
      return false;
    }
    const unsigned char pad = static_cast<unsigned char>(output.back());
    if (pad == 0 || pad > 16 || pad > output.size()) {
      return false;
    }
    for (std::size_t index = output.size() - pad; index < output.size(); ++index) {
      if (static_cast<unsigned char>(output[index]) != pad) {
        return false;
      }
    }
    output.resize(output.size() - pad);
  } else if (config.padding == "ZeroPadding") {
    while (!output.empty() && output.back() == '\0') {
      output.pop_back();
    }
  }
  *out = std::move(output);
  return true;
}

std::string BytesToText(const std::string& bytes, const std::string& charset) {
  std::string lower = charset;
  for (char& ch : lower) {
    ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
  }
  if (lower.empty() || lower.find("utf") != std::string::npos) {
    return bytes;
  }
  std::string text;
  text.reserve(bytes.size());
  for (const char ch : bytes) {
    text.push_back(static_cast<char>(static_cast<unsigned char>(ch)));
  }
  return text;
}

CryptoDecodeResult TryCandidate(const std::string& candidate,
                                const CryptoKeyConfig& config,
                                const std::string& charset) {
  CryptoDecodeResult result;
  if (!config.IsReady()) {
    return result;
  }
  std::string decrypted;
  if (config.mode == "CBC" && config.iv_source == "prefix") {
    const std::size_t prefix = static_cast<std::size_t>(config.iv_prefix_length);
    if (candidate.size() <= prefix) {
      return result;
    }
    if (config.padding != "PKCS7" && (candidate.size() - prefix) % 16 != 0) {
      return result;
    }
    const std::string iv = candidate.substr(0, prefix);
    if (!AesDecrypt(candidate.substr(prefix), config, iv, &decrypted)) {
      return result;
    }
  } else {
    if (config.padding != "PKCS7" && candidate.size() % 16 != 0) {
      return result;
    }
    if (!AesDecrypt(candidate, config, config.iv, &decrypted)) {
      return result;
    }
  }
  result.ok = true;
  result.bytes = decrypted;
  result.text = BytesToText(decrypted, charset);
  std::size_t begin = 0;
  std::size_t end = result.text.size();
  while (begin < end && std::isspace(static_cast<unsigned char>(result.text[begin]))) {
    ++begin;
  }
  while (end > begin && std::isspace(static_cast<unsigned char>(result.text[end - 1]))) {
    --end;
  }
  result.has_text = end > begin;
  return result;
}

const json::Value* ExtractField(const json::Value& document,
                                const std::string& path) {
  const json::Value* current = &document;
  std::size_t position = 0;
  while (position <= path.size()) {
    const std::size_t dot = path.find('.', position);
    std::string part =
        path.substr(position, dot == std::string::npos ? std::string::npos
                                                       : dot - position);
    std::string index_text;
    const std::size_t bracket = part.find('[');
    if (bracket != std::string::npos) {
      const std::size_t close = part.find(']', bracket);
      if (close == std::string::npos) {
        return nullptr;
      }
      index_text = part.substr(bracket + 1, close - bracket - 1);
      part = part.substr(0, bracket);
    }
    if (current == nullptr) {
      return nullptr;
    }
    if (!part.empty()) {
      if (current->IsObject()) {
        current = current->Find(part);
      } else if (current->IsArray()) {
        int index = 0;
        for (const char ch : part) {
          if (ch < '0' || ch > '9') {
            return nullptr;
          }
          index = index * 10 + (ch - '0');
        }
        current = index >= 0 && static_cast<std::size_t>(index) < current->array.size()
                      ? &current->array[static_cast<std::size_t>(index)]
                      : nullptr;
      } else {
        return nullptr;
      }
    }
    if (!index_text.empty() && current != nullptr) {
      if (!current->IsArray()) {
        return nullptr;
      }
      int index = 0;
      for (const char ch : index_text) {
        if (ch < '0' || ch > '9') {
          return nullptr;
        }
        index = index * 10 + (ch - '0');
      }
      current = index >= 0 && static_cast<std::size_t>(index) < current->array.size()
                    ? &current->array[static_cast<std::size_t>(index)]
                    : nullptr;
    }
    if (dot == std::string::npos) {
      break;
    }
    position = dot + 1;
  }
  return current;
}

}  // namespace

bool CryptoKeyConfig::IsReady() const {
  if (key.find_first_not_of(" \t\r\n") == std::string::npos) {
    return false;
  }
  if (mode != "CBC") {
    return true;
  }
  if (iv_source == "prefix") {
    return true;
  }
  return iv.find_first_not_of(" \t\r\n") != std::string::npos;
}

bool CryptoRule::Matches(const std::string& url) const {
  if (!enabled || url_pattern.empty()) {
    return false;
  }
  try {
    const std::regex expression(url_pattern);
    if (std::regex_search(url, expression)) {
      return true;
    }
  } catch (const std::regex_error&) {
    return url.find(url_pattern) != std::string::npos;
  }
  return false;
}

bool CryptoTable::Load(const json::Value& document, std::string* error) {
  if (!document.IsObject()) {
    if (error != nullptr) {
      *error = "invalid_crypto_document";
    }
    return false;
  }
  CryptoTable table;
  const json::Value* enabled = document.Find("enabled");
  table.enabled_ = enabled != nullptr && enabled->AsBool(false);
  const json::Value* rules = document.Find("rules");
  if (rules != nullptr && rules->IsArray()) {
    for (const json::Value& element : rules->array) {
      if (!element.IsObject()) {
        continue;
      }
      CryptoRule rule;
      const json::Value* name = element.Find("name");
      const json::Value* pattern = element.Find("urlPattern");
      const json::Value* field = element.Find("field");
      const json::Value* rule_enabled = element.Find("enabled");
      rule.name = name != nullptr ? name->AsString("") : "";
      rule.url_pattern = pattern != nullptr ? pattern->AsString("") : "";
      rule.field = field != nullptr ? field->AsString("") : "";
      rule.enabled = rule_enabled == nullptr || rule_enabled->AsBool(true);
      const json::Value* config = element.Find("config");
      if (config != nullptr && config->IsObject()) {
        const auto text = [config](const std::string& key,
                                   const std::string& fallback) {
          const json::Value* value = config->Find(key);
          return value != nullptr ? value->AsString(fallback) : fallback;
        };
        rule.config.key = text("key", "");
        rule.config.iv = text("iv", "");
        rule.config.iv_source = text("ivSource", "manual");
        rule.config.mode = text("mode", "ECB");
        rule.config.padding = text("padding", "PKCS7");
        const json::Value* prefix = config->Find("ivPrefixLength");
        rule.config.iv_prefix_length =
            prefix != nullptr ? static_cast<int>(prefix->AsInt(16)) : 16;
        const json::Value* length = config->Find("keyLength");
        rule.config.key_length =
            length != nullptr ? static_cast<int>(length->AsInt(128)) : 128;
      }
      table.rules_.push_back(std::move(rule));
    }
  }
  *this = std::move(table);
  return true;
}

const CryptoRule* CryptoTable::Find(const std::string& url) const {
  if (!enabled_ || url.empty()) {
    return nullptr;
  }
  for (const CryptoRule& rule : rules_) {
    if (rule.Matches(url)) {
      return &rule;
    }
  }
  return nullptr;
}

CryptoDecodeResult DecodeWithConfig(const std::string& body,
                                    const CryptoKeyConfig& config,
                                    const std::string& charset) {
  std::string candidate;
  if (!FromBase64Text(body, &candidate)) {
    return {};
  }
  return TryCandidate(candidate, config, charset);
}

CryptoDecodeResult Decode(const std::string& body, const CryptoRule& rule,
                          const std::string& charset) {
  if (!rule.config.IsReady() || body.empty()) {
    return {};
  }
  if (!rule.field.empty()) {
    json::Value document;
    if (!json::Parse(body, &document).ok) {
      return {};
    }
    const json::Value* field = ExtractField(document, rule.field);
    if (field == nullptr) {
      return {};
    }
    const std::string text = field->IsString()
                                 ? field->string_value
                                 : field->IsNumber() ? field->number_text
                                                     : std::string();
    if (text.empty() || !MaybeBase64(text)) {
      return {};
    }
    return TryCandidate(Base64Decode(text), rule.config, charset);
  }
  return DecodeWithConfig(body, rule.config, charset);
}

}  // namespace aquascope::codec