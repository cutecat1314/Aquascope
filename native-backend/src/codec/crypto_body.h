#ifndef AQUASCOPE_CODEC_CRYPTO_BODY_H
#define AQUASCOPE_CODEC_CRYPTO_BODY_H

#include <string>
#include <vector>

#include "../storage/json_value.h"

namespace aquascope::codec {

struct CryptoKeyConfig {
  std::string key;
  std::string iv;
  std::string iv_source = "manual";
  int iv_prefix_length = 16;
  std::string mode = "ECB";
  std::string padding = "PKCS7";
  int key_length = 128;
  bool IsReady() const;
};

struct CryptoRule {
  std::string name;
  std::string url_pattern;
  std::string field;
  bool enabled = true;
  CryptoKeyConfig config;
  bool Matches(const std::string& url) const;
};

class CryptoTable {
 public:
  bool Load(const json::Value& document, std::string* error);
  const CryptoRule* Find(const std::string& url) const;
  bool enabled() const { return enabled_; }
  std::size_t Size() const { return rules_.size(); }

 private:
  bool enabled_ = true;
  std::vector<CryptoRule> rules_;
};

struct CryptoDecodeResult {
  bool ok = false;
  std::string bytes;
  std::string text;
  bool has_text = false;
};

CryptoDecodeResult Decode(const std::string& body, const CryptoRule& rule,
                          const std::string& charset = "utf-8");
CryptoDecodeResult DecodeWithConfig(const std::string& body,
                                    const CryptoKeyConfig& config,
                                    const std::string& charset = "utf-8");

}  // namespace aquascope::codec

#endif