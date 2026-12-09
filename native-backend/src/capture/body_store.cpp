#include "body_store.h"

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <cstdio>
#include <filesystem>
#include <limits>
#include <system_error>

#include "../storage/atomic_file.h"
#include "../storage/json_value.h"

#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#include <sys/stat.h>
#else
#include <fcntl.h>
#include <unistd.h>
#endif

namespace aquascope::capture {
namespace {

int64_t NowMillis() {
  return static_cast<int64_t>(
      std::chrono::duration_cast<std::chrono::milliseconds>(
          std::chrono::system_clock::now().time_since_epoch())
          .count());
}

// Reserve a new inode before publishing an id, including empty/orphan bodies.
int ReserveBlob(const std::string& path) {
#ifdef _WIN32
  int fd = _open(path.c_str(), _O_CREAT | _O_EXCL | _O_WRONLY | _O_BINARY,
                 _S_IREAD | _S_IWRITE);
  if (fd < 0) return errno == EEXIST ? 1 : -1;
  _close(fd);
#else
  int fd = ::open(path.c_str(), O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0600);
  if (fd < 0) return errno == EEXIST ? 1 : -1;
  ::close(fd);
#endif
  return 0;
}

bool AppendToFile(const std::string& path, const std::string& data) {
  std::FILE* file = std::fopen(path.c_str(), "ab");
  if (file == nullptr) {
    return false;
  }
  const bool ok = (data.empty() || std::fwrite(data.data(), 1, data.size(),
                                               file) == data.size());
  std::fflush(file);
#ifdef _WIN32
  _commit(_fileno(file));
#else
  fsync(fileno(file));
#endif
  std::fclose(file);
  return ok;
}

bool ReadFileRange(const std::string& path, uint64_t offset, std::size_t length,
                   std::string* out) {
  std::FILE* file = std::fopen(path.c_str(), "rb");
  if (file == nullptr) {
    return false;
  }
#ifdef _WIN32
  const bool seek_ok =
      _fseeki64(file, static_cast<long long>(offset), SEEK_SET) == 0;
#else
  const bool seek_ok = fseeko(file, static_cast<off_t>(offset), SEEK_SET) == 0;
#endif
  std::string buffer(length, '\0');
  const std::size_t read =
      seek_ok ? std::fread(buffer.data(), 1, length, file) : 0;
  std::fclose(file);
  if (!seek_ok || read != length) {
    return false;
  }
  *out = std::move(buffer);
  return true;
}

bool FileSize(const std::string& path, uint64_t* size) {
  std::error_code error;
  const auto length = std::filesystem::file_size(path, error);
  if (error) {
    return false;
  }
  *size = length;
  return true;
}

bool TruncateFile(const std::string& path, uint64_t size) {
  std::FILE* file = std::fopen(path.c_str(), "rb+");
  if (file == nullptr) {
    return false;
  }
#ifdef _WIN32
  const bool ok = _chsize_s(_fileno(file), static_cast<long long>(size)) == 0;
#else
  const bool ok = ftruncate(fileno(file), static_cast<off_t>(size)) == 0;
#endif
  std::fclose(file);
  return ok;
}

}  // namespace

BodyStore::BodyStore(std::string spool_dir, std::size_t memory_budget_bytes)
    : spool_dir_(std::move(spool_dir)), budget_(memory_budget_bytes) {
  directory_ok_ = storage::EnsureDirectory(spool_dir_).ok();
}

BodyStatus BodyStore::Create(uint64_t record_id, uint32_t direction,
                             uint32_t encoding, uint64_t* body_id) {
  if (body_id == nullptr || !directory_ok_) {
    return directory_ok_ ? BodyStatus::kInvalid : BodyStatus::kDiskError;
  }
  std::lock_guard<std::mutex> guard(mutex_);
  Body body;
  for (;;) {
    if (next_id_ == std::numeric_limits<uint64_t>::max())
      return BodyStatus::kDiskError;
    body.meta.id = next_id_++;
    body.spool_path = spool_dir_ + "/" + std::to_string(body.meta.id) + ".blob";
    std::error_code error;
    if (bodies_.count(body.meta.id) ||
        std::filesystem::exists(
            spool_dir_ + "/" + std::to_string(body.meta.id) + ".meta.json",
            error))
      continue;
    int reserved = ReserveBlob(body.spool_path);
    if (reserved == 1) continue;
    if (reserved < 0) return BodyStatus::kDiskError;
    break;
  }
  body.meta.record_id = record_id;
  body.meta.direction = direction;
  body.meta.encoding = encoding;
  body.meta.created_ms = NowMillis();
  body.spool_path = spool_dir_ + "/" + std::to_string(body.meta.id) + ".blob";
  const uint64_t id = body.meta.id;
  bodies_[id] = std::move(body);
  lru_.push_back(id);
  *body_id = id;
  return BodyStatus::kOk;
}

BodyStatus BodyStore::Spill(Body* body) {
  std::string data = std::move(body->memory);
  body->memory.clear();
  const std::size_t size = data.size();
  memory_bytes_ -= std::min(memory_bytes_, size);
  if (!AppendToFile(body->spool_path, data)) {
    body->memory = std::move(data);
    memory_bytes_ += size;
    return BodyStatus::kDiskError;
  }
  body->persisted = true;
  body->spool_bytes += size;
  spool_bytes_ += size;
  body->meta.persisted_bytes = body->meta.total_bytes;
  return BodyStatus::kOk;
}

void BodyStore::SpillOldest(uint64_t except_id) {
  for (const uint64_t id : lru_) {
    if (id == except_id) {
      continue;
    }
    auto it = bodies_.find(id);
    if (it == bodies_.end() || it->second.persisted) {
      continue;
    }
    if (Spill(&it->second) == BodyStatus::kOk) {
      return;
    }
    return;
  }
}

BodyStatus BodyStore::Append(uint64_t body_id, const uint8_t* data,
                             std::size_t length, bool forwarded) {
  if (data == nullptr && length != 0) {
    return BodyStatus::kInvalid;
  }
  std::lock_guard<std::mutex> guard(mutex_);
  auto it = bodies_.find(body_id);
  if (it == bodies_.end()) {
    return BodyStatus::kNotFound;
  }
  Body& body = it->second;
  if (length != 0) {
    body.hasher.Update(data, length);
  }
  body.meta.total_bytes += length;
  body.meta.received_bytes += length;
  if (forwarded) {
    body.meta.forwarded_bytes += length;
  }

  if (body.persisted) {
    if (!AppendToFile(
            body.spool_path,
            std::string(reinterpret_cast<const char*>(data), length))) {
      return BodyStatus::kDiskError;
    }
    body.spool_bytes += length;
    spool_bytes_ += length;
    body.meta.persisted_bytes = body.meta.total_bytes;
  } else {
    body.memory.append(reinterpret_cast<const char*>(data), length);
    memory_bytes_ += length;
    if (memory_bytes_ > budget_) {
      SpillOldest(body_id);
    }
    if (memory_bytes_ > budget_) {
      const BodyStatus status = Spill(&body);
      if (status != BodyStatus::kOk) {
        return status;
      }
    }
  }
  return BodyStatus::kOk;
}

BodyStatus BodyStore::Meta(uint64_t body_id, BodyMeta* out) const {
  if (out == nullptr) {
    return BodyStatus::kInvalid;
  }
  std::lock_guard<std::mutex> guard(mutex_);
  auto it = bodies_.find(body_id);
  if (it == bodies_.end()) {
    return BodyStatus::kNotFound;
  }
  *out = it->second.meta;
  crypto::Sha256 copy = it->second.hasher;
  out->sha256 = copy.FinalHex();
  return BodyStatus::kOk;
}

BodyStatus BodyStore::Read(uint64_t body_id, uint64_t offset,
                           std::size_t length, std::string* out) const {
  if (out == nullptr) {
    return BodyStatus::kInvalid;
  }
  std::lock_guard<std::mutex> guard(mutex_);
  auto it = bodies_.find(body_id);
  if (it == bodies_.end()) {
    return BodyStatus::kNotFound;
  }
  const Body& body = it->second;
  if (offset > body.meta.total_bytes ||
      length > body.meta.total_bytes - offset) {
    return BodyStatus::kRangeError;
  }
  out->clear();
  if (length == 0) {
    return BodyStatus::kOk;
  }

  const uint64_t memory_start = body.spool_bytes;
  if (offset < memory_start) {
    const uint64_t available = memory_start - offset;
    const std::size_t from_spool =
        static_cast<std::size_t>(std::min<uint64_t>(available, length));
    std::string chunk;
    if (!ReadFileRange(body.spool_path, offset, from_spool, &chunk)) {
      return BodyStatus::kDiskError;
    }
    out->append(chunk);
    if (out->size() == length) {
      return BodyStatus::kOk;
    }
  }
  const std::size_t memory_offset = static_cast<std::size_t>(
      std::max<uint64_t>(offset, memory_start) - memory_start);
  const std::size_t remaining = length - out->size();
  if (memory_offset + remaining > body.memory.size()) {
    return BodyStatus::kRangeError;
  }
  out->append(body.memory.data() + memory_offset, remaining);
  return BodyStatus::kOk;
}

bool BodyStore::WriteMetaFile(const Body& body) const {
  json::Value root = json::Value::Object();
  root.Set("id", json::Value::Integer(static_cast<int64_t>(body.meta.id)));
  root.Set("recordId",
           json::Value::Integer(static_cast<int64_t>(body.meta.record_id)));
  root.Set("direction",
           json::Value::Integer(static_cast<int64_t>(body.meta.direction)));
  root.Set("encoding",
           json::Value::Integer(static_cast<int64_t>(body.meta.encoding)));
  root.Set(
      "recordVersion",
      json::Value::Integer(static_cast<int64_t>(body.meta.record_version)));
  root.Set("totalBytes",
           json::Value::Integer(static_cast<int64_t>(body.meta.total_bytes)));
  root.Set(
      "receivedBytes",
      json::Value::Integer(static_cast<int64_t>(body.meta.received_bytes)));
  root.Set(
      "forwardedBytes",
      json::Value::Integer(static_cast<int64_t>(body.meta.forwarded_bytes)));
  root.Set(
      "persistedBytes",
      json::Value::Integer(static_cast<int64_t>(body.meta.persisted_bytes)));
  root.Set("createdMs",
           json::Value::Integer(static_cast<int64_t>(body.meta.created_ms)));
  root.Set("checkpointBytes",
           json::Value::Integer(static_cast<int64_t>(body.spool_bytes)));
  crypto::Sha256 copy = body.hasher;
  root.Set("sha256", json::Value::String(copy.FinalHex()));
  const std::string path =
      spool_dir_ + "/" + std::to_string(body.meta.id) + ".meta.json";
  return storage::AtomicWriteFile(path, json::Serialize(root), false).ok();
}

BodyStatus BodyStore::Flush(uint64_t body_id) {
  std::lock_guard<std::mutex> guard(mutex_);
  auto it = bodies_.find(body_id);
  if (it == bodies_.end()) {
    return BodyStatus::kNotFound;
  }
  Body& body = it->second;
  if (!body.persisted && !body.memory.empty()) {
    const BodyStatus status = Spill(&body);
    if (status != BodyStatus::kOk) {
      return status;
    }
  }
  body.meta.persisted_bytes = body.meta.total_bytes;
  if (!WriteMetaFile(body)) {
    return BodyStatus::kDiskError;
  }
  return BodyStatus::kOk;
}

RecoverReport BodyStore::Recover() {
  std::lock_guard<std::mutex> guard(mutex_);
  RecoverReport report;
  if (!directory_ok_) {
    report.ok = false;
    report.error = "spool_directory_unavailable";
    return report;
  }
  std::error_code error;
  for (const auto& entry :
       std::filesystem::directory_iterator(spool_dir_, error)) {
    if (error) {
      report.ok = false;
      report.error = "iterate_failed";
      return report;
    }
    const std::string name = entry.path().filename().string();
    const auto dot = name.find('.');
    if (dot != std::string::npos) {
      try {
        std::size_t used;
        const auto id = std::stoull(name.substr(0, dot), &used);
        if (used == dot && id < std::numeric_limits<uint64_t>::max())
          next_id_ = std::max(next_id_, static_cast<uint64_t>(id + 1));
      } catch (...) {
      }
    }
    if (name.size() < 11 || name.rfind(".meta.json") == std::string::npos) {
      continue;
    }
    std::string text;
    if (!storage::ReadFileBytes(entry.path().string(), &text)) {
      ++report.corrupted;
      continue;
    }
    json::Value meta;
    if (!json::Parse(text, &meta).ok || !meta.IsObject()) {
      ++report.corrupted;
      continue;
    }
    Body body;
    const auto integer = [&meta](const char* key) -> int64_t {
      const json::Value* value = meta.Find(key);
      return value != nullptr ? value->AsInt(0) : 0;
    };
    body.meta.id = static_cast<uint64_t>(integer("id"));
    body.meta.record_id = static_cast<uint64_t>(integer("recordId"));
    body.meta.direction = static_cast<uint32_t>(integer("direction"));
    body.meta.encoding = static_cast<uint32_t>(integer("encoding"));
    body.meta.record_version = static_cast<uint32_t>(integer("recordVersion"));
    body.meta.total_bytes = static_cast<uint64_t>(integer("totalBytes"));
    body.meta.received_bytes = static_cast<uint64_t>(integer("receivedBytes"));
    body.meta.forwarded_bytes =
        static_cast<uint64_t>(integer("forwardedBytes"));
    body.meta.persisted_bytes =
        static_cast<uint64_t>(integer("persistedBytes"));
    body.meta.created_ms = integer("createdMs");
    const uint64_t checkpoint =
        static_cast<uint64_t>(integer("checkpointBytes"));
    body.spool_bytes = checkpoint;
    body.spool_path = spool_dir_ + "/" + std::to_string(body.meta.id) + ".blob";

    uint64_t actual = 0;
    if (!FileSize(body.spool_path, &actual)) {
      if (checkpoint != 0 || body.meta.total_bytes != 0 ||
          ReserveBlob(body.spool_path) < 0) {
        ++report.corrupted;
        continue;
      }
      actual = 0;
    }
    if (actual < checkpoint || body.meta.total_bytes != checkpoint) {
      ++report.corrupted;
      continue;
    }
    bool readable = true;
    for (uint64_t offset = 0; offset < checkpoint;) {
      std::string chunk;
      auto count = static_cast<std::size_t>(
          std::min<uint64_t>(65536, checkpoint - offset));
      if (!ReadFileRange(body.spool_path, offset, count, &chunk) ||
          chunk.size() != count) {
        readable = false;
        break;
      }
      body.hasher.Update(chunk);
      offset += count;
    }
    const auto* expected = meta.Find("sha256");
    auto hash = body.hasher;
    if (!readable ||
        (expected && expected->IsString() && !expected->string_value.empty() &&
         hash.FinalHex() != expected->string_value)) {
      ++report.corrupted;
      continue;
    }
    if (actual > checkpoint) {
      if (!TruncateFile(body.spool_path, checkpoint)) {
        ++report.corrupted;
        continue;
      }
      ++report.truncated;
      actual = checkpoint;
    }
    if (actual < checkpoint) {
      ++report.corrupted;
      continue;
    }

    body.persisted = true;
    body.spool_bytes = actual;
    spool_bytes_ += static_cast<std::size_t>(actual);
    const auto id = body.meta.id;
    bodies_[id] = std::move(body);
    lru_.push_back(id);
    ++report.recovered;
  }
  return report;
}

std::size_t BodyStore::MemoryBytes() const {
  std::lock_guard<std::mutex> guard(mutex_);
  return memory_bytes_;
}

std::size_t BodyStore::SpoolBytes() const {
  std::lock_guard<std::mutex> guard(mutex_);
  return spool_bytes_;
}

std::size_t BodyStore::BodyCount() const {
  std::lock_guard<std::mutex> guard(mutex_);
  return bodies_.size();
}

}  // namespace aquascope::capture