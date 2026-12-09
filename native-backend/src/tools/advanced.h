#ifndef AQUASCOPE_TOOLS_ADVANCED_H
#define AQUASCOPE_TOOLS_ADVANCED_H

#include <cstdint>
#include <string>
#include <utility>
#include <vector>

namespace aquascope::tools {

std::string XmlPretty(const std::string& xml);

struct MultipartPart {
  std::string name;
  bool is_file = false;
  std::string file_name;
  std::string value;
  std::string bytes;
  std::string content_type;
};

struct MultipartForm {
  std::vector<MultipartPart> parts;
};

std::string BuildMultipart(const MultipartForm& form, const std::string& boundary);
MultipartForm ParseMultipart(const std::string& body,
                             const std::string& content_type);

struct CurlRequest {
  std::string method;
  std::string url;
  std::vector<std::pair<std::string, std::string>> headers;
  std::string body;
};

std::string CurlExport(const CurlRequest& request);
bool CurlParse(const std::string& command, CurlRequest* out,
               std::string* error);

struct AesResult {
  bool ok = false;
  std::string bytes;
  std::string error;
};

AesResult AesEncrypt(const std::string& input, const std::string& key,
                     const std::string& iv, const std::string& mode,
                     const std::string& padding, int key_length);
AesResult AesDecrypt(const std::string& input, const std::string& key,
                     const std::string& iv, const std::string& mode,
                     const std::string& padding, int key_length);

}  // namespace aquascope::tools

#endif