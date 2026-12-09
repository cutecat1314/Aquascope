#ifndef AQUASCOPE_TOOLS_TOOLS_H
#define AQUASCOPE_TOOLS_TOOLS_H

#include <cstddef>
#include <cstdint>
#include <string>

namespace aquascope::tools {

constexpr std::size_t kToolInputLimit = 64u * 1024u;
constexpr std::size_t kToolOutputLimit = 512u * 1024u;

struct ToolResult {
  bool ok = false;
  std::string error;
  std::string output;
};

ToolResult RunTool(const std::string& operation, const std::string& input,
                   int64_t now_ms = -1,
                   std::size_t input_limit = kToolInputLimit,
                   std::size_t output_limit = kToolOutputLimit);

std::string Md5Hex(const std::string& input);
std::string Sha256Hex(const std::string& input);

}  // namespace aquascope::tools

#endif