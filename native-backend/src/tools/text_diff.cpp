#include "text_diff.h"

#include <algorithm>
#include <map>

namespace aquascope::tools {
namespace {

constexpr int kLookahead = 4;

struct Anchor {
  int a_index = 0;
  int b_index = 0;
};

void DiffRange(const std::vector<std::string>& a, const std::vector<std::string>& b,
               int a_lo, int a_hi, int b_lo, int b_hi,
               std::vector<LineDiff>* out);

std::vector<Anchor> FindAnchors(const std::vector<std::string>& a, int a_lo,
                                int a_hi, const std::vector<std::string>& b,
                                int b_lo, int b_hi) {
  std::map<std::string, int> a_count;
  std::map<std::string, int> a_index;
  for (int index = a_lo; index < a_hi; ++index) {
    auto found = a_count.find(a[index]);
    if (found == a_count.end()) {
      a_count[a[index]] = 1;
      a_index[a[index]] = index;
    } else {
      found->second += 1;
    }
  }
  std::map<std::string, int> b_count;
  std::map<std::string, int> b_index;
  for (int index = b_lo; index < b_hi; ++index) {
    auto found = b_count.find(b[index]);
    if (found == b_count.end()) {
      b_count[b[index]] = 1;
      b_index[b[index]] = index;
    } else {
      found->second += 1;
    }
  }
  std::vector<Anchor> candidates;
  for (const auto& entry : a_count) {
    if (entry.second != 1) {
      continue;
    }
    const auto found = b_count.find(entry.first);
    if (found == b_count.end() || found->second != 1) {
      continue;
    }
    candidates.push_back({a_index[entry.first], b_index[entry.first]});
  }
  if (candidates.empty()) {
    return {};
  }
  std::sort(candidates.begin(), candidates.end(),
            [](const Anchor& left, const Anchor& right) {
              return left.a_index < right.a_index;
            });

  const int size = static_cast<int>(candidates.size());
  std::vector<int> tail_index;
  std::vector<int> previous(size, -1);
  for (int index = 0; index < size; ++index) {
    const int value = candidates[index].b_index;
    int low = 0;
    int high = static_cast<int>(tail_index.size());
    while (low < high) {
      const int middle = (low + high) / 2;
      if (candidates[tail_index[middle]].b_index < value) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    if (low > 0) {
      previous[index] = tail_index[low - 1];
    }
    if (low == static_cast<int>(tail_index.size())) {
      tail_index.push_back(index);
    } else {
      tail_index[low] = index;
    }
  }
  std::vector<Anchor> result;
  int cursor = tail_index.back();
  while (cursor >= 0) {
    result.push_back(candidates[cursor]);
    cursor = previous[cursor];
  }
  std::reverse(result.begin(), result.end());
  return result;
}

void LookaheadDiff(const std::vector<std::string>& a,
                   const std::vector<std::string>& b, int a_lo, int a_hi,
                   int b_lo, int b_hi, std::vector<LineDiff>* out) {
  int i = a_lo;
  int j = b_lo;
  while (i < a_hi && j < b_hi) {
    if (a[i] == b[j]) {
      out->push_back({LineDiffType::kEqual, a[i], i + 1, j + 1});
      ++i;
      ++j;
      continue;
    }
    int best_di = -1;
    int best_dj = -1;
    int best_sum = 1 << 30;
    for (int sum = 1; sum <= kLookahead * 2 && sum < best_sum; ++sum) {
      for (int di = 0; di <= sum; ++di) {
        const int dj = sum - di;
        if (di > kLookahead || dj > kLookahead) {
          continue;
        }
        const int ii = i + di;
        const int jj = j + dj;
        if (ii >= a_hi || jj >= b_hi) {
          continue;
        }
        if (a[ii] == b[jj]) {
          best_di = di;
          best_dj = dj;
          best_sum = sum;
          break;
        }
      }
    }
    if (best_di >= 0) {
      for (int step = 0; step < best_di; ++step) {
        out->push_back({LineDiffType::kDelete, a[i], i + 1, -1});
        ++i;
      }
      for (int step = 0; step < best_dj; ++step) {
        out->push_back({LineDiffType::kInsert, b[j], -1, j + 1});
        ++j;
      }
    } else {
      out->push_back({LineDiffType::kDelete, a[i], i + 1, -1});
      out->push_back({LineDiffType::kInsert, b[j], -1, j + 1});
      ++i;
      ++j;
    }
  }
  while (i < a_hi) {
    out->push_back({LineDiffType::kDelete, a[i], i + 1, -1});
    ++i;
  }
  while (j < b_hi) {
    out->push_back({LineDiffType::kInsert, b[j], -1, j + 1});
    ++j;
  }
}

void DiffRange(const std::vector<std::string>& a,
               const std::vector<std::string>& b, int a_lo, int a_hi,
               int b_lo, int b_hi, std::vector<LineDiff>* out) {
  while (a_lo < a_hi && b_lo < b_hi && a[a_lo] == b[b_lo]) {
    out->push_back({LineDiffType::kEqual, a[a_lo], a_lo + 1, b_lo + 1});
    ++a_lo;
    ++b_lo;
  }
  int suffix = 0;
  while (a_lo < a_hi - suffix && b_lo < b_hi - suffix &&
         a[a_hi - 1 - suffix] == b[b_hi - 1 - suffix]) {
    ++suffix;
  }
  const int a_end = a_hi - suffix;
  const int b_end = b_hi - suffix;
  if (a_lo < a_end || b_lo < b_end) {
    const std::vector<Anchor> anchors = FindAnchors(a, a_lo, a_end, b, b_lo, b_end);
    if (anchors.empty()) {
      LookaheadDiff(a, b, a_lo, a_end, b_lo, b_end, out);
    } else {
      int previous_a = a_lo;
      int previous_b = b_lo;
      for (const Anchor& anchor : anchors) {
        DiffRange(a, b, previous_a, anchor.a_index, previous_b, anchor.b_index,
                  out);
        out->push_back({LineDiffType::kEqual, a[anchor.a_index],
                        anchor.a_index + 1, anchor.b_index + 1});
        previous_a = anchor.a_index + 1;
        previous_b = anchor.b_index + 1;
      }
      DiffRange(a, b, previous_a, a_end, previous_b, b_end, out);
    }
  }
  for (int step = 0; step < suffix; ++step) {
    out->push_back({LineDiffType::kEqual, a[a_end + step], a_end + step + 1,
                    b_end + step + 1});
  }
}

std::vector<std::string> SplitLines(const std::string& text) {
  std::vector<std::string> lines;
  std::size_t position = 0;
  while (true) {
    const std::size_t newline = text.find('\n', position);
    if (newline == std::string::npos) {
      lines.push_back(text.substr(position));
      break;
    }
    lines.push_back(text.substr(position, newline - position));
    position = newline + 1;
  }
  return lines;
}

}  // namespace

std::vector<LineDiff> DiffLines(const std::string& left,
                                const std::string& right) {
  const std::vector<std::string> a = SplitLines(left);
  const std::vector<std::string> b = SplitLines(right);
  std::vector<LineDiff> output;
  DiffRange(a, b, 0, static_cast<int>(a.size()), 0, static_cast<int>(b.size()),
            &output);
  return output;
}

}  // namespace aquascope::tools