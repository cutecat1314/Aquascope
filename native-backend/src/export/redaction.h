#ifndef AQUASCOPE_EXPORT_REDACTION_H
#define AQUASCOPE_EXPORT_REDACTION_H

#include <string>
#include <vector>

#include "../storage/json_value.h"

namespace aquascope::exporting {

struct RedactionConfig {
  bool enabled = true;
  std::string replacement = "***";
  std::vector<std::string> header_names;
  std::vector<std::string> body_literals;
};

std::string RedactText(const std::string& text, const RedactionConfig& config);
json::Value RedactHarEntry(const json::Value& entry,
                           const RedactionConfig& config);

bool ExportCertificateJson(const json::Value& certificate,
                           const std::string& target_path,
                           std::string* error);

}  // namespace aquascope::exporting

#endif