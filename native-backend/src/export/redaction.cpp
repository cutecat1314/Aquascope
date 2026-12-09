#include "redaction.h"

#include <cctype>
#include <fstream>

namespace aquascope::exporting {
namespace {

std::string Lower(std::string value) {
  for (char& ch : value) {
    ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
  }
  return value;
}

bool IsSensitiveHeader(const std::string& name,
                       const RedactionConfig& config) {
  const std::string lowered = Lower(name);
  for (const auto& candidate : config.header_names) {
    if (Lower(candidate) == lowered) {
      return true;
    }
  }
  return false;
}

void RedactHeaders(json::Value* message, const RedactionConfig& config) {
  if (message == nullptr || !message->IsObject()) {
    return;
  }
  json::Value* headers = message->Find("headers");
  if (headers == nullptr || !headers->IsArray()) {
    return;
  }
  for (json::Value& header : headers->array) {
    if (!header.IsObject()) {
      continue;
    }
    const json::Value* name = header.Find("name");
    if (name == nullptr || !IsSensitiveHeader(name->AsString(""), config)) {
      continue;
    }
    header.Set("value", json::Value::String(config.replacement));
  }
}

void RedactBodyField(json::Value* message, const char* field,
                     const RedactionConfig& config) {
  if (message == nullptr || !message->IsObject()) {
    return;
  }
  json::Value* post_data = message->Find(field);
  if (post_data == nullptr || !post_data->IsObject()) {
    return;
  }
  json::Value* text = post_data->Find("text");
  if (text != nullptr && text->IsString()) {
    text->string_value = RedactText(text->string_value, config);
  }
}

}  // namespace

std::string RedactText(const std::string& text,
                       const RedactionConfig& config) {
  if (!config.enabled || text.empty()) {
    return text;
  }
  std::string output = text;
  for (const auto& literal : config.body_literals) {
    if (literal.empty()) {
      continue;
    }
    std::size_t position = 0;
    while ((position = output.find(literal, position)) != std::string::npos) {
      output.replace(position, literal.size(), config.replacement);
      position += config.replacement.size();
    }
  }
  return output;
}

json::Value RedactHarEntry(const json::Value& entry,
                           const RedactionConfig& config) {
  if (!config.enabled || !entry.IsObject()) {
    return entry;
  }
  json::Value copy = entry;
  json::Value* request = copy.Find("request");
  if (request != nullptr) {
    RedactHeaders(request, config);
    RedactBodyField(request, "postData", config);
  }
  json::Value* response = copy.Find("response");
  if (response != nullptr && response->IsObject()) {
    RedactHeaders(response, config);
    RedactBodyField(response, "content", config);
  }
  return copy;
}

bool ExportCertificateJson(const json::Value& certificate,
                           const std::string& target_path,
                           std::string* error) {
  if (target_path.empty()) {
    if (error != nullptr) {
      *error = "invalid_target";
    }
    return false;
  }
  std::ofstream stream(target_path, std::ios::binary | std::ios::trunc);
  if (!stream) {
    if (error != nullptr) {
      *error = "open_failed";
    }
    return false;
  }
  const std::string content = json::Serialize(certificate);
  stream.write(content.data(), static_cast<std::streamsize>(content.size()));
  stream.flush();
  if (!stream) {
    if (error != nullptr) {
      *error = "write_failed";
    }
    return false;
  }
  return true;
}

}  // namespace aquascope::exporting