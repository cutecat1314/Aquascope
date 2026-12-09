#include "atomic_file.h"

#include <atomic>
#include <cstdio>
#include <filesystem>
#include <system_error>

#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#include <windows.h>
#else
#include <fcntl.h>
#include <unistd.h>
#endif

namespace aquascope::storage {

bool ReplaceFileAtomic(const std::string& from, const std::string& to) {
#ifdef _WIN32
  return MoveFileExA(from.c_str(), to.c_str(),
                     MOVEFILE_REPLACE_EXISTING | MOVEFILE_COPY_ALLOWED) != 0;
#else
  return std::rename(from.c_str(), to.c_str()) == 0;
#endif
}

namespace {

std::atomic<uint64_t> g_sequence{0};

std::string TemporaryPath(const std::string& path) {
  const uint64_t sequence = g_sequence.fetch_add(1) + 1;
  return path + ".tmp." + std::to_string(sequence);
}

std::string BackupPath(const std::string& path) { return path + ".bak"; }

AtomicResult Fail(AtomicStatus status, const char* error) {
  AtomicResult result;
  result.status = status;
  result.error = error;
  return result;
}

bool SyncHandle(std::FILE* file) {
  if (std::fflush(file) != 0) {
    return false;
  }
#ifdef _WIN32
  return _commit(_fileno(file)) == 0;
#else
  return fsync(fileno(file)) == 0;
#endif
}


bool CopyFileBytes(const std::string& from, const std::string& to) {
  std::string content;
  if (!ReadFileBytes(from, &content)) {
    return false;
  }
  std::FILE* file = std::fopen(to.c_str(), "wb");
  if (file == nullptr) {
    return false;
  }
  const bool written =
      std::fwrite(content.data(), 1, content.size(), file) == content.size() &&
      SyncHandle(file);
  std::fclose(file);
  return written;
}

}  // namespace

AtomicResult AtomicWriteFile(const std::string& path, const std::string& content,
                             bool keep_backup) {
  if (path.empty()) {
    return Fail(AtomicStatus::kInvalidArgument, "empty_path");
  }
  const std::filesystem::path target(path);
  std::error_code error;
  if (std::filesystem::is_directory(target, error)) {
    return Fail(AtomicStatus::kInvalidArgument, "target_is_directory");
  }
  if (target.has_parent_path()) {
    std::filesystem::create_directories(target.parent_path(), error);
    if (error) {
      return Fail(AtomicStatus::kWriteFailed, "parent_create_failed");
    }
  }

  const std::string temporary = TemporaryPath(path);
  std::FILE* file = std::fopen(temporary.c_str(), "wb");
  if (file == nullptr) {
    return Fail(AtomicStatus::kWriteFailed, "staging_open_failed");
  }
  const bool wrote =
      (content.empty() ||
       std::fwrite(content.data(), 1, content.size(), file) == content.size());
  const bool synced = wrote && SyncHandle(file);
  std::fclose(file);
  if (!synced) {
    std::filesystem::remove(temporary, error);
    return Fail(wrote ? AtomicStatus::kSyncFailed : AtomicStatus::kWriteFailed,
                wrote ? "sync_failed" : "write_failed");
  }

  if (keep_backup && std::filesystem::exists(target, error) &&
      std::filesystem::is_regular_file(target, error)) {
    if (!CopyFileBytes(path, BackupPath(path))) {
      std::filesystem::remove(temporary, error);
      return Fail(AtomicStatus::kWriteFailed, "backup_failed");
    }
  }

  if (!ReplaceFileAtomic(temporary, path)) {
    std::filesystem::remove(temporary, error);
    return Fail(AtomicStatus::kReplaceFailed, "replace_failed");
  }
  return AtomicResult{};
}

bool ReadFileBytes(const std::string& path, std::string* out) {
  if (out == nullptr) {
    return false;
  }
  std::FILE* file = std::fopen(path.c_str(), "rb");
  if (file == nullptr) {
    return false;
  }
  std::string content;
  char buffer[8192];
  std::size_t read = 0;
  while ((read = std::fread(buffer, 1, sizeof(buffer), file)) > 0) {
    content.append(buffer, read);
  }
  std::fclose(file);
  *out = std::move(content);
  return true;
}

AtomicResult EnsureDirectory(const std::string& path) {
  if (path.empty()) {
    return Fail(AtomicStatus::kInvalidArgument, "empty_path");
  }
  std::error_code error;
  std::filesystem::create_directories(path, error);
  if (error) {
    return Fail(AtomicStatus::kWriteFailed, "mkdir_failed");
  }
  return AtomicResult{};
}

const char* AtomicStatusString(AtomicStatus status) {
  switch (status) {
    case AtomicStatus::kOk:
      return "ok";
    case AtomicStatus::kInvalidArgument:
      return "invalid_argument";
    case AtomicStatus::kWriteFailed:
      return "write_failed";
    case AtomicStatus::kSyncFailed:
      return "sync_failed";
    case AtomicStatus::kReplaceFailed:
      return "replace_failed";
    case AtomicStatus::kReadFailed:
      return "read_failed";
    default:
      return "unknown_status";
  }
}

}  // namespace aquascope::storage