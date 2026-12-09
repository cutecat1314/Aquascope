#ifndef AQUASCOPE_TOOLS_TEXT_DIFF_H
#define AQUASCOPE_TOOLS_TEXT_DIFF_H

#include <string>
#include <vector>

namespace aquascope::tools {

enum class LineDiffType { kEqual = 0, kInsert = 1, kDelete = 2 };

struct LineDiff {
  LineDiffType type = LineDiffType::kEqual;
  std::string text;
  int left_line = -1;
  int right_line = -1;
};

std::vector<LineDiff> DiffLines(const std::string& left,
                                const std::string& right);

}  // namespace aquascope::tools

#endif