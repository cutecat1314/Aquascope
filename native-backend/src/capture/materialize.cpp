#include "materialize.h"

#include <algorithm>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <ctime>

#include "../storage/json_value.h"

namespace aquascope::capture {
std::string HistoryCoordinator::TimeName(int64_t ms) {
  if (ms <= 0) return "";
  const auto seconds = static_cast<std::time_t>(ms / 1000);
  std::tm local{};
#ifdef _WIN32
  if (localtime_s(&local,&seconds) != 0) return "";
#else
  if (!localtime_r(&seconds,&local)) return "";
#endif
  char text[32];
  return std::strftime(text,sizeof(text),"%Y-%m-%d %H:%M:%S",&local) ? text : "";
}
namespace {

bool WriteFileAtomic(const std::string& path, const std::string& content,
                     std::string* error) {
  const std::string temporary = path + ".tmp";
  {
    std::ofstream stream(temporary, std::ios::binary | std::ios::trunc);
    if (!stream) {
      if (error != nullptr) {
        *error = "disk_write_failed";
      }
      return false;
    }
    stream.write(content.data(), static_cast<std::streamsize>(content.size()));
    stream.flush();
    if (!stream) {
      if (error != nullptr) {
        *error = "disk_write_failed";
      }
      return false;
    }
  }
  std::error_code code;
  std::filesystem::remove(path, code);
  std::filesystem::rename(temporary, path, code);
  if (code) {
    if (error != nullptr) {
      *error = "disk_rename_failed";
    }
    return false;
  }
  return true;
}

std::string ReadAll(const std::string& path) {
  std::ifstream stream(path, std::ios::binary);
  if (!stream) {
    return {};
  }
  std::ostringstream buffer;
  buffer << stream.rdbuf();
  return buffer.str();
}

bool ReadLine(std::istream& stream, std::string* line, bool* complete) {
  line->clear();
  *complete = false;
  char ch = 0;
  while (stream.get(ch)) {
    if (ch == '\n') {
      *complete = true;
      if (!line->empty() && line->back() == '\r') {
        line->pop_back();
      }
      return true;
    }
    line->push_back(ch);
  }
  *complete = false;
  return !line->empty();
}

std::string Trim(const std::string& input) {
  std::size_t begin = 0;
  std::size_t end = input.size();
  while (begin < end &&
         (input[begin] == ' ' || input[begin] == '\t' || input[begin] == '\r')) {
    ++begin;
  }
  while (end > begin && (input[end - 1] == ' ' || input[end - 1] == '\t' ||
                         input[end - 1] == '\r')) {
    --end;
  }
  return input.substr(begin, end - begin);
}

std::string StripTrailingComma(std::string line) {
  if (!line.empty() && line.back() == ',') {
    line.pop_back();
  }
  return line;
}

std::string BaseName(const std::string& path) {
  return std::filesystem::path(path).filename().string();
}

bool ParsePositiveInt(const std::string& text, uint64_t* out) {
  if (text.empty()) {
    return false;
  }
  uint64_t value = 0;
  for (const char ch : text) {
    if (ch < '0' || ch > '9') {
      return false;
    }
    value = value * 10 + static_cast<uint64_t>(ch - '0');
  }
  *out = value;
  return true;
}

}  // namespace

const char* HistoryStatusString(HistoryStatus status) {
  switch (status) {
    case HistoryStatus::kOk:
      return "ok";
    case HistoryStatus::kNotFound:
      return "not_found";
    case HistoryStatus::kInvalid:
      return "invalid";
    case HistoryStatus::kCorrupt:
      return "corrupt";
    case HistoryStatus::kStaleLocator:
      return "stale_locator";
    case HistoryStatus::kDiskError:
      return "disk_error";
    case HistoryStatus::kConflict:
      return "tombstoned";
    default:
      return "unknown";
  }
}

HistoryCoordinator::HistoryCoordinator(std::string support_root,
                                       std::string history_dir)
    : support_root_(std::move(support_root)),
      history_dir_(std::move(history_dir)) {}

std::string HistoryCoordinator::IndexPath() const {
  return (std::filesystem::path(support_root_) / "histories.json").string();
}

std::string HistoryCoordinator::GenerationPath() const {
  return (std::filesystem::path(support_root_) / "histories.generation").string();
}

std::string HistoryCoordinator::TombstonePath(const std::string& path) const {
  return (std::filesystem::path(history_dir_) /
          (BaseName(path) + ".tombstone"))
      .string();
}

bool HistoryCoordinator::LoadGeneration(std::string* generation) const {
  const std::string content = Trim(ReadAll(GenerationPath()));
  if (content.empty()) {
    *generation = "1";
    return true;
  }
  uint64_t value = 0;
  if (!ParsePositiveInt(content, &value)) {
    *generation = "1";
    return false;
  }
  *generation = std::to_string(value);
  return true;
}

bool HistoryCoordinator::WriteGeneration(const std::string& generation,
                                         std::string* error) const {
  return WriteFileAtomic(GenerationPath(), generation, error);
}

bool HistoryCoordinator::LoadIndex(HistoryIndex* out,
                                   std::string* error) const {
  if (out == nullptr) {
    if (error != nullptr) {
      *error = "null_output";
    }
    return false;
  }
  HistoryIndex index;
  std::string generation;
  if (!LoadGeneration(&generation) && error != nullptr) {
    *error = "generation_corrupt";
  }
  index.generation = generation;

  std::ifstream stream(IndexPath(), std::ios::binary);
  if (!stream) {
    *out = std::move(index);
    return true;
  }
  std::ostringstream buffer;
  buffer << stream.rdbuf();
  const std::string content = buffer.str();
  if (Trim(content).empty()) {
    *out = std::move(index);
    return true;
  }
  json::Value document;
  const json::ParseResult parsed = json::Parse(content, &document);
  if (!parsed.ok || !document.IsArray()) {
    if (error != nullptr) {
      *error = parsed.ok ? "index_not_array" : "index_corrupt";
    }
    *out = std::move(index);
    return false;
  }
  for (const json::Value& element : document.array) {
    if (!element.IsObject()) {
      continue;
    }
    HistoryEntry entry;
    const json::Value* name = element.Find("name");
    const json::Value* path = element.Find("path");
    const json::Value* length = element.Find("requestLength");
    const json::Value* size = element.Find("fileSize");
    const json::Value* created = element.Find("createTime");
    entry.name = name != nullptr ? name->AsString("") : "";
    entry.path = path != nullptr ? path->AsString("") : "";
    entry.request_length =
        length != nullptr ? static_cast<uint64_t>(length->AsInt(0)) : 0;
    entry.file_size = size != nullptr ? size->AsInt(-1) : -1;
    entry.create_time_ms = created != nullptr ? created->AsInt(0) : 0;
    index.entries.push_back(std::move(entry));
  }
  *out = std::move(index);
  return true;
}

bool HistoryCoordinator::CommitIndex(HistoryIndex* index,
                                     std::string* error) {
  if (index == nullptr) {
    if (error != nullptr) {
      *error = "null_index";
    }
    return false;
  }
  json::Value array = json::Value::Array();
  for (const HistoryEntry& entry : index->entries) {
    json::Value item = json::Value::Object();
    item.Set("name", json::Value::String(entry.name));
    item.Set("path", json::Value::String(entry.path));
    item.Set("requestLength",
             json::Value::Integer(static_cast<int64_t>(entry.request_length)));
    if (entry.file_size >= 0) {
      item.Set("fileSize", json::Value::Integer(entry.file_size));
    } else {
      item.Set("fileSize", json::Value::Null());
    }
    item.Set("createTime", json::Value::Integer(entry.create_time_ms));
    array.Push(item);
  }
  if (!WriteFileAtomic(IndexPath(), json::Serialize(array), error)) {
    return false;
  }
  uint64_t generation = 1;
  std::string current;
  if (LoadGeneration(&current)) {
    ParsePositiveInt(current, &generation);
  }
  index->generation = std::to_string(generation + 1);
  return WriteGeneration(index->generation, error);
}

std::string HistoryCoordinator::CurrentGeneration() const {
  std::string generation;
  LoadGeneration(&generation);
  return generation;
}

std::vector<HistoryEntry> HistoryCoordinator::Page(const HistoryIndex& index,
                                                   uint32_t offset,
                                                   uint32_t limit) {
  std::vector<HistoryEntry> page;
  if (offset >= index.entries.size() || limit == 0) {
    return page;
  }
  const std::size_t end =
      std::min(index.entries.size(), static_cast<std::size_t>(offset) + limit);
  page.reserve(end - offset);
  for (std::size_t position = offset; position < end; ++position) {
    page.push_back(index.entries[position]);
  }
  return page;
}

ArchiveReadReport HistoryCoordinator::ReadArchivePage(const std::string& path,
                                                      uint32_t offset,
                                                      uint32_t limit) {
  ArchiveReadReport report;
  std::ifstream stream(path, std::ios::binary);
  if (!stream) {
    report.status = HistoryStatus::kNotFound;
    report.error = "archive_not_found";
    return report;
  }
  if (limit == 0) {
    limit = UINT32_MAX;
  }
  uint64_t line_number = 0;
  std::string line;
  bool complete = false;
  while (ReadLine(stream, &line, &complete)) {
    if (!complete) {
      report.skipped += 1;
      break;
    }
    const std::string trimmed = Trim(line);
    if (trimmed.empty()) {
      continue;
    }
    ++line_number;
    ++report.scanned_lines;
    if (line_number <= offset) {
      continue;
    }
    if (report.lines.size() >= limit) {
      report.has_more = true;
      break;
    }
    report.lines.push_back(StripTrailingComma(trimmed));
  }
  return report;
}

ArchiveReadReport HistoryCoordinator::ReadArchive(
    const std::string& path) {
  return ReadArchivePage(path, 0, 0);
}

HistoryStatus HistoryCoordinator::ResolveLocator(
    const std::string& path, const ArchiveLocator& locator,
    std::string* har_json, std::string* error) const {
  if (locator.generation != CurrentGeneration()) {
    if (error != nullptr) {
      *error = "locator_generation_mismatch";
    }
    return HistoryStatus::kStaleLocator;
  }
  const ArchiveReadReport page =
      ReadArchivePage(path, static_cast<uint32_t>(locator.line_index), 1);
  if (!page.ok()) {
    if (error != nullptr) {
      *error = page.error;
    }
    return page.status;
  }
  if (page.lines.empty()) {
    if (error != nullptr) {
      *error = "locator_line_missing";
    }
    return HistoryStatus::kNotFound;
  }
  if (har_json != nullptr) {
    *har_json = page.lines.front();
  }
  return HistoryStatus::kOk;
}

bool HistoryCoordinator::Materialize(const std::string& archive_name,
                                     const std::vector<std::string>& har_lines,
                                     int64_t create_time_ms,
                                     HistoryEntry* out, std::string* error) {
  if (archive_name.empty()) {
    if (error != nullptr) {
      *error = "invalid_archive_name";
    }
    return false;
  }
  int64_t deleted = 0;
  if (IsTombstoned(archive_name, &deleted)) {
    if (error != nullptr) {
      *error = "archive_tombstoned";
    }
    return false;
  }
  std::error_code code;
  std::filesystem::create_directories(history_dir_, code);
  const std::string target =
      (std::filesystem::path(history_dir_) / archive_name).string();
  std::string content;
  for (const auto& line : har_lines) {
    content.append(line);
    content.append(",\n");
  }
  if (!WriteFileAtomic(target, content, error)) {
    return false;
  }
  if (out != nullptr) {
    out->name = std::filesystem::path(archive_name).stem().string();
    out->path = target;
    out->request_length = har_lines.size();
    out->file_size = static_cast<int64_t>(content.size());
    out->create_time_ms = create_time_ms;
  }
  return true;
}

bool HistoryCoordinator::AppendLine(const std::string& path,
                                    const std::string& har_json,
                                    std::string* error) {
  int64_t deleted = 0;
  if (IsTombstoned(path, &deleted)) {
    if (error != nullptr) {
      *error = "archive_tombstoned";
    }
    return false;
  }
  std::ofstream stream(path, std::ios::binary | std::ios::app);
  if (!stream) {
    if (error != nullptr) {
      *error = "disk_write_failed";
    }
    return false;
  }
  stream.write(har_json.data(), static_cast<std::streamsize>(har_json.size()));
  stream.write(",\n", 2);
  stream.flush();
  if (!stream) {
    if (error != nullptr) {
      *error = "disk_write_failed";
    }
    return false;
  }
  return true;
}

bool HistoryCoordinator::Truncate(const std::string& path,
                                  std::string* error) {
  std::ofstream stream(path, std::ios::binary | std::ios::trunc);
  if (!stream) {
    if (error != nullptr) {
      *error = "disk_write_failed";
    }
    return false;
  }
  stream.flush();
  return static_cast<bool>(stream);
}

bool HistoryCoordinator::Remove(const std::string& path, int64_t deleted_ms,
                                std::string* error) {
  json::Value tombstone = json::Value::Object();
  tombstone.Set("path", json::Value::String(path));
  tombstone.Set("deleted_ms", json::Value::Integer(deleted_ms));
  tombstone.Set("generation", json::Value::String(CurrentGeneration()));
  if (!WriteFileAtomic(TombstonePath(path), json::Serialize(tombstone),
                       error)) {
    return false;
  }
  std::error_code code;
  std::filesystem::remove(path, code);
  return true;
}

bool HistoryCoordinator::IsTombstoned(const std::string& path,
                                      int64_t* deleted_ms) const {
  const std::string content = ReadAll(TombstonePath(path));
  if (Trim(content).empty()) {
    return false;
  }
  json::Value document;
  if (!json::Parse(content, &document).ok || !document.IsObject()) {
    return true;
  }
  if (deleted_ms != nullptr) {
    const json::Value* deleted = document.Find("deleted_ms");
    *deleted_ms = deleted != nullptr ? deleted->AsInt(0) : 0;
  }
  return true;
}

int HistoryCoordinator::ApplyRetention(int cache_days, int64_t now_ms,
                                       HistoryIndex* index,
                                       std::vector<std::string>* removed,
                                       std::string* error) {
  if (cache_days <= 0 || index == nullptr) {
    return 0;
  }
  const int64_t cutoff =
      now_ms - static_cast<int64_t>(cache_days) * 24 * 60 * 60 * 1000;
  int deleted = 0;
  std::vector<HistoryEntry> kept;
  kept.reserve(index->entries.size());
  for (const HistoryEntry& entry : index->entries) {
    if (entry.create_time_ms != 0 && entry.create_time_ms < cutoff) {
      if (!Remove(entry.path, now_ms, error)) {
        kept.push_back(entry);
        continue;
      }
      if (removed != nullptr) {
        removed->push_back(entry.path);
      }
      ++deleted;
      continue;
    }
    kept.push_back(entry);
  }
  index->entries = std::move(kept);
  return deleted;
}

bool HistoryCoordinator::JournalAppend(const std::string& journal_path,
                                       const std::string& har_json,
                                       std::string* error) {
  std::error_code code;
  std::filesystem::create_directories(
      std::filesystem::path(journal_path).parent_path(), code);
  std::ofstream stream(journal_path, std::ios::binary | std::ios::app);
  if (!stream) {
    if (error != nullptr) {
      *error = "journal_write_failed";
    }
    return false;
  }
  stream << har_json.size() << '\t' << har_json << '\n';
  stream.flush();
  if (!stream) {
    if (error != nullptr) {
      *error = "journal_write_failed";
    }
    return false;
  }
  return true;
}

bool HistoryCoordinator::JournalRecover(const std::string& journal_path,
                                        std::vector<std::string>* records,
                                        int* truncated, std::string* error) {
  if (records == nullptr) {
    if (error != nullptr) {
      *error = "null_records";
    }
    return false;
  }
  records->clear();
  if (truncated != nullptr) {
    *truncated = 0;
  }
  std::ifstream stream(journal_path, std::ios::binary);
  if (!stream) {
    return true;
  }
  std::string line;
  bool complete = false;
  while (ReadLine(stream, &line, &complete)) {
    if (!complete) {
      if (truncated != nullptr) {
        *truncated += 1;
      }
      break;
    }
    const std::size_t tab = line.find('\t');
    if (tab == std::string::npos) {
      if (truncated != nullptr) {
        *truncated += 1;
      }
      break;
    }
    uint64_t length = 0;
    if (!ParsePositiveInt(line.substr(0, tab), &length) ||
        line.size() - tab - 1 != length) {
      if (truncated != nullptr) {
        *truncated += 1;
      }
      break;
    }
    const std::string payload = line.substr(tab + 1);
    json::Value document;
    if (!json::Parse(payload, &document).ok) {
      if (truncated != nullptr) {
        *truncated += 1;
      }
      break;
    }
    records->push_back(payload);
  }
  return true;
}

bool HistoryCoordinator::ImportHarDocument(const std::string& har_json,
                                           std::vector<std::string>* lines,
                                           std::string* error) {
  if (lines == nullptr) {
    if (error != nullptr) {
      *error = "null_lines";
    }
    return false;
  }
  json::Value document;
  const json::ParseResult parsed = json::Parse(har_json, &document);
  if (!parsed.ok || !document.IsObject()) {
    if (error != nullptr) {
      *error = "har_invalid";
    }
    return false;
  }
  const json::Value* log = document.Find("log");
  if (log == nullptr || !log->IsObject()) {
    if (error != nullptr) {
      *error = "har_log_missing";
    }
    return false;
  }
  const json::Value* entries = log->Find("entries");
  if (entries == nullptr || !entries->IsArray()) {
    if (error != nullptr) {
      *error = "har_entries_missing";
    }
    return false;
  }
  lines->clear();
  for (const json::Value& entry : entries->array) {
    lines->push_back(json::Serialize(entry));
  }
  return true;
}

bool HistoryCoordinator::ImportArchive(const std::string& path,
                                       std::vector<std::string>* lines,
                                       std::string* error) {
  if (lines == nullptr) {
    if (error != nullptr) {
      *error = "null_lines";
    }
    return false;
  }
  const ArchiveReadReport report = ReadArchive(path);
  if (!report.ok()) {
    if (error != nullptr) {
      *error = report.error;
    }
    return false;
  }
  *lines = report.lines;
  return true;
}

}  // namespace aquascope::capture
