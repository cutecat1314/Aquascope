#ifndef AQUASCOPE_STORAGE_ATOMIC_FILE_H
#define AQUASCOPE_STORAGE_ATOMIC_FILE_H

#include <string>

namespace aquascope::storage {

enum class AtomicStatus {
  kOk = 0,
  kInvalidArgument = 1,
  kWriteFailed = 2,
  kSyncFailed = 3,
  kReplaceFailed = 4,
  kReadFailed = 5,
};

struct AtomicResult {
  AtomicStatus status = AtomicStatus::kOk;
  std::string error;

  bool ok() const { return status == AtomicStatus::kOk; }
};

AtomicResult AtomicWriteFile(const std::string& path, const std::string& content,
                             bool keep_backup);

bool ReplaceFileAtomic(const std::string& from, const std::string& to);

bool ReadFileBytes(const std::string& path, std::string* out);

AtomicResult EnsureDirectory(const std::string& path);

const char* AtomicStatusString(AtomicStatus status);

}  // namespace aquascope::storage

#endif