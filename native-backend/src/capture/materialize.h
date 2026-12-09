#ifndef AQUASCOPE_CAPTURE_MATERIALIZE_H
#define AQUASCOPE_CAPTURE_MATERIALIZE_H

#include <cstdint>
#include <string>
#include <vector>

namespace aquascope::capture {

enum class HistoryStatus {
  kOk = 0,
  kNotFound = 1,
  kInvalid = 2,
  kCorrupt = 3,
  kStaleLocator = 4,
  kDiskError = 5,
  kConflict = 6,
};

struct HistoryEntry {
  std::string name;
  std::string path;
  uint64_t request_length = 0;
  int64_t file_size = -1;
  int64_t create_time_ms = 0;
};

struct HistoryIndex {
  std::string generation = "1";
  std::vector<HistoryEntry> entries;
};

struct ArchiveLocator {
  std::string generation;
  uint64_t line_index = 0;
};

struct ArchiveReadReport {
  HistoryStatus status = HistoryStatus::kOk;
  std::vector<std::string> lines;
  uint64_t scanned_lines = 0;
  int skipped = 0;
  bool has_more = false;
  std::string error;
  bool ok() const { return status == HistoryStatus::kOk; }
};

class HistoryCoordinator {
 public:
  HistoryCoordinator(std::string support_root, std::string history_dir);

  bool LoadIndex(HistoryIndex* out, std::string* error) const;
  bool CommitIndex(HistoryIndex* index, std::string* error);
  std::string CurrentGeneration() const;

  static std::vector<HistoryEntry> Page(const HistoryIndex& index,
                                        uint32_t offset, uint32_t limit);
  static std::string TimeName(int64_t create_time_ms);

  static ArchiveReadReport ReadArchive(const std::string& path);
  static ArchiveReadReport ReadArchivePage(const std::string& path,
                                           uint32_t offset, uint32_t limit);
  HistoryStatus ResolveLocator(const std::string& path,
                               const ArchiveLocator& locator,
                               std::string* har_json, std::string* error) const;

  bool Materialize(const std::string& archive_name,
                   const std::vector<std::string>& har_lines,
                   int64_t create_time_ms, HistoryEntry* out,
                   std::string* error);
  bool AppendLine(const std::string& path, const std::string& har_json,
                  std::string* error);
  bool Truncate(const std::string& path, std::string* error);
  bool Remove(const std::string& path, int64_t deleted_ms, std::string* error);
  bool IsTombstoned(const std::string& path, int64_t* deleted_ms) const;

  int ApplyRetention(int cache_days, int64_t now_ms, HistoryIndex* index,
                     std::vector<std::string>* removed, std::string* error);

  static bool JournalAppend(const std::string& journal_path,
                            const std::string& har_json, std::string* error);
  static bool JournalRecover(const std::string& journal_path,
                             std::vector<std::string>* records, int* truncated,
                             std::string* error);

  static bool ImportHarDocument(const std::string& har_json,
                                std::vector<std::string>* lines,
                                std::string* error);
  static bool ImportArchive(const std::string& path,
                            std::vector<std::string>* lines,
                            std::string* error);

  const std::string& support_root() const { return support_root_; }
  const std::string& history_dir() const { return history_dir_; }

 private:
  std::string IndexPath() const;
  std::string GenerationPath() const;
  std::string TombstonePath(const std::string& path) const;
  bool WriteGeneration(const std::string& generation,
                       std::string* error) const;
  bool LoadGeneration(std::string* generation) const;

  std::string support_root_;
  std::string history_dir_;
};

const char* HistoryStatusString(HistoryStatus status);

}  // namespace aquascope::capture

#endif
