#include "aquascope_path.h"

#include <cctype>
#include <cstring>
#include <string>
#include <vector>

#include "path_rules.generated.h"

namespace {

enum class RelativeStatus { kOk, kTraversal, kEmpty };

std::string TrimTrailingSeparators(const std::string& value) {
  std::string result = value;
  while (result.size() > 1 &&
         (result.back() == '/' || result.back() == '\\')) {
    result.pop_back();
  }
  return result;
}

RelativeStatus NormalizeRelative(const std::string& input, bool strip_leading,
                                 std::string* out) {
  std::string value = input;
  if (strip_leading) {
    while (!value.empty() && (value.front() == '/' || value.front() == '\\')) {
      value.erase(value.begin());
    }
  }
  std::vector<std::string> parts;
  std::size_t start = 0;
  while (start <= value.size()) {
    std::size_t end = value.find_first_of("/\\", start);
    const std::string part =
        value.substr(start, end == std::string::npos ? std::string::npos : end - start);
    if (part == "..") {
      return RelativeStatus::kTraversal;
    }
    if (!part.empty() && part != ".") {
      parts.push_back(part);
    }
    if (end == std::string::npos) {
      break;
    }
    start = end + 1;
  }
  if (parts.empty()) {
    return RelativeStatus::kEmpty;
  }
  std::string joined;
  for (std::size_t index = 0; index < parts.size(); ++index) {
    if (index != 0) {
      joined.push_back('/');
    }
    joined += parts[index];
  }
  *out = joined;
  return RelativeStatus::kOk;
}

bool ValidRoot(const char* root) {
  if (root == nullptr) {
    return false;
  }
  const std::size_t length = std::strlen(root);
  return length > 0 && length < 4096;
}

bool IsDriveOrUnc(const std::string& value) {
  if (value.rfind("//", 0) == 0 || value.rfind("\\\\", 0) == 0) {
    return true;
  }
  return value.size() >= 2 && std::isalpha(static_cast<unsigned char>(value[0])) &&
         value[1] == ':';
}

bool InsideRoot(const std::string& path, const std::string& root,
                std::string* relative) {
  if (path == root) {
    *relative = "";
    return true;
  }
  if (path.size() > root.size() && path.compare(0, root.size(), root) == 0) {
    const char separator = path[root.size()];
    if (separator == '/' || separator == '\\') {
      *relative = path.substr(root.size());
      return true;
    }
  }
  return false;
}

bool ValidPlaceholder(const std::string& placeholder) {
  if (placeholder.empty() || placeholder.size() > 128 || placeholder == "." ||
      placeholder == "..") {
    return false;
  }
  for (const char ch : placeholder) {
    const unsigned char uch = static_cast<unsigned char>(ch);
    if (!(std::isalnum(uch) || ch == '.' || ch == '_' || ch == '-')) {
      return false;
    }
  }
  return true;
}

pp_path_status WriteOut(const std::string& value, char* out, std::size_t cap) {
  if (out == nullptr || cap == 0 || value.size() + 1 > cap) {
    return PP_PATH_BUFFER_TOO_SMALL;
  }
  std::memcpy(out, value.c_str(), value.size() + 1);
  return PP_PATH_OK;
}

pp_path_status ResolveRelative(const std::string& root, const std::string& relative,
                               char* out, std::size_t cap) {
  std::string normalized;
  const RelativeStatus status = NormalizeRelative(relative, true, &normalized);
  if (status == RelativeStatus::kTraversal) {
    return PP_PATH_TRAVERSAL;
  }
  if (status != RelativeStatus::kOk) {
    return PP_PATH_INVALID_PATH;
  }
  return WriteOut(TrimTrailingSeparators(root) + "/" + normalized, out, cap);
}

}  // namespace

extern "C" {

int pp_path_rule_count(void) { return aquascope::kPathRuleCount; }

const char* pp_path_rule_name(int index) {
  if (index < 0 || index >= aquascope::kPathRuleCount) {
    return nullptr;
  }
  return aquascope::kPathRules[index].logical;
}

const char* pp_path_status_string(pp_path_status status) {
  switch (status) {
    case PP_PATH_OK:
      return "ok";
    case PP_PATH_UNKNOWN_LOGICAL:
      return "unknown_logical";
    case PP_PATH_INVALID_ROOT:
      return "invalid_root";
    case PP_PATH_PLACEHOLDER_REQUIRED:
      return "placeholder_required";
    case PP_PATH_TRAVERSAL:
      return "traversal";
    case PP_PATH_OUTSIDE_ROOT:
      return "outside_root";
    case PP_PATH_BUFFER_TOO_SMALL:
      return "buffer_too_small";
    case PP_PATH_INVALID_PATH:
      return "invalid_path";
    default:
      return "unknown_status";
  }
}

pp_path_status pp_path_resolve(const pp_path_roots* roots, const char* logical,
                               const char* placeholder, char* out,
                               std::size_t cap) {
  if (roots == nullptr || !ValidRoot(roots->support_root) ||
      !ValidRoot(roots->proxy_config_root)) {
    return PP_PATH_INVALID_ROOT;
  }
  if (logical == nullptr) {
    return PP_PATH_UNKNOWN_LOGICAL;
  }
  const aquascope::PathRule* rule = nullptr;
  for (int index = 0; index < aquascope::kPathRuleCount; ++index) {
    if (std::strcmp(aquascope::kPathRules[index].logical, logical) == 0) {
      rule = &aquascope::kPathRules[index];
      break;
    }
  }
  if (rule == nullptr) {
    return PP_PATH_UNKNOWN_LOGICAL;
  }

  std::string relative = rule->relative;
  if (relative.find('<') != std::string::npos) {
    if (placeholder == nullptr) {
      return PP_PATH_PLACEHOLDER_REQUIRED;
    }
    const std::string value = placeholder;
    if (!ValidPlaceholder(value)) {
      return PP_PATH_INVALID_PATH;
    }
    const std::size_t open = relative.find('<');
    const std::size_t close = relative.find('>', open);
    if (open == std::string::npos || close == std::string::npos) {
      return PP_PATH_INVALID_PATH;
    }
    relative = relative.substr(0, open) + value + relative.substr(close + 1);
  } else if (placeholder != nullptr && *placeholder != '\0') {
    return PP_PATH_INVALID_PATH;
  }

  const std::string root = rule->root == static_cast<int>(aquascope::PathRootKind::kSupportRoot)
                               ? roots->support_root
                               : roots->proxy_config_root;
  return ResolveRelative(root, relative, out, cap);
}

pp_path_status pp_path_resolve_stored(const pp_path_roots* roots,
                                      pp_path_root_kind base,
                                      const char* stored, int allow_absolute,
                                      char* out, std::size_t cap) {
  if (roots == nullptr || !ValidRoot(roots->support_root) ||
      !ValidRoot(roots->proxy_config_root)) {
    return PP_PATH_INVALID_ROOT;
  }
  if (stored == nullptr || *stored == '\0') {
    return PP_PATH_INVALID_PATH;
  }
  const std::string value = stored;
  if (IsDriveOrUnc(value)) {
    return PP_PATH_OUTSIDE_ROOT;
  }

  const std::string support = TrimTrailingSeparators(roots->support_root);
  const std::string proxy = TrimTrailingSeparators(roots->proxy_config_root);
  const std::string base_root =
      base == PP_PATH_ROOT_SUPPORT ? support : proxy;

  if (allow_absolute != 0) {
    for (const std::string& root : {proxy, support}) {
      std::string relative;
      if (InsideRoot(value, root, &relative)) {
        if (relative.empty()) {
          return PP_PATH_INVALID_PATH;
        }
        return ResolveRelative(root, relative, out, cap);
      }
    }
    return PP_PATH_OUTSIDE_ROOT;
  }

  return ResolveRelative(base_root, value, out, cap);
}

pp_path_status pp_path_resolve_history(const pp_path_roots* roots,
                                       const char* stored, char* out,
                                       std::size_t cap) {
  if (roots == nullptr || !ValidRoot(roots->support_root) ||
      !ValidRoot(roots->proxy_config_root)) {
    return PP_PATH_INVALID_ROOT;
  }
  if (stored == nullptr) {
    return PP_PATH_INVALID_PATH;
  }
  const std::string value = stored;
  const std::size_t separator = value.find_last_of("/\\");
  const std::string basename =
      separator == std::string::npos ? value : value.substr(separator + 1);
  if (basename.empty() || basename == "." || basename == ".." ||
      basename.size() > 255) {
    return PP_PATH_INVALID_PATH;
  }
  if (basename.find('/') != std::string::npos ||
      basename.find('\\') != std::string::npos) {
    return PP_PATH_INVALID_PATH;
  }
  return WriteOut(TrimTrailingSeparators(roots->support_root) + "/history/" + basename,
                  out, cap);
}

}  // extern "C"