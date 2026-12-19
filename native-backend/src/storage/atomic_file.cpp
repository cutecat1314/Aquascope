#include "atomic_file.h"

#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <filesystem>
#include <system_error>
#include <thread>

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
  // MoveFileExA(REPLACE_EXISTING) fails with ERROR_ACCESS_DENIED whenever the
  // destination is open at all - even with FILE_SHARE_DELETE, which readers use
  // on purpose. ReplaceFile swaps the two entries instead and only fails while
  // a holder that lacks FILE_SHARE_DELETE (an indexer, an antivirus scan, a
  // legacy fopen reader) is still open; commit mirrors one journal write per
  // entry, so that window shows up in practice. ReplaceFile also needs an
  // existing destination, so a brand-new file still goes through MoveFileExA.
  const std::string& source = from;
  const std::string& destination = to;
  std::error_code exists_error;
  const bool destination_exists = std::filesystem::exists(destination, exists_error);
  for (int attempt = 0; attempt < 25; ++attempt) {
    const BOOL done =
        destination_exists
            ? ReplaceFileA(destination.c_str(), source.c_str(), nullptr,
                           REPLACEFILE_IGNORE_MERGE_ERRORS, nullptr, nullptr)
            : MoveFileExA(source.c_str(), destination.c_str(),
                          MOVEFILE_REPLACE_EXISTING | MOVEFILE_COPY_ALLOWED);
    if (done != 0) {
      return true;
    }
    const DWORD code = GetLastError();
    // ERROR_ACCESS_DENIED/ERROR_SHARING_VIOLATION/ERROR_LOCK_VIOLATION: a
    // holder without FILE_SHARE_DELETE. ERROR_UNABLE_TO_REMOVE_REPLACED and
    // ERROR_UNABLE_TO_MOVE_REPLACEMENT: ReplaceFile lost the race against such
    // a holder between opening and swapping. Every one of them is transient.
    if (code != ERROR_ACCESS_DENIED && code != ERROR_SHARING_VIOLATION &&
        code != ERROR_LOCK_VIOLATION &&
        code != ERROR_UNABLE_TO_REMOVE_REPLACED &&
        code != ERROR_UNABLE_TO_MOVE_REPLACEMENT) {
      return false;
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(2));
  }
  return false;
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
#ifdef _WIN32
  // Readers must not block a concurrent atomic replace of the same file: plain
  // fopen() keeps the destination open without FILE_SHARE_DELETE, which turns
  // the writer's MoveFileEx into ERROR_ACCESS_DENIED.
  HANDLE handle =
      CreateFileA(path.c_str(), GENERIC_READ,
                  FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                  nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (handle == INVALID_HANDLE_VALUE) {
    return false;
  }
  const int descriptor =
      _open_osfhandle(reinterpret_cast<intptr_t>(handle), _O_RDONLY | _O_BINARY);
  if (descriptor == -1) {
    CloseHandle(handle);
    return false;
  }
  std::FILE* file = _fdopen(descriptor, "rb");
  if (file == nullptr) {
    _close(descriptor);
    return false;
  }
#else
  std::FILE* file = std::fopen(path.c_str(), "rb");
  if (file == nullptr) {
    return false;
  }
#endif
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
