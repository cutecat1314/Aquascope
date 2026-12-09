#ifndef AQUASCOPE_CAPTURE_BODY_STORE_H
#define AQUASCOPE_CAPTURE_BODY_STORE_H

#include <cstddef>
#include <cstdint>
#include <deque>
#include <map>
#include <mutex>
#include <string>

#include "../storage/sha256.h"

namespace aquascope::capture {

enum class BodyStatus {
  kOk = 0,
  kNotFound = 1,
  kInvalid = 2,
  kDiskError = 3,
  kRangeError = 4,
};

struct BodyMeta {
  uint64_t id = 0;
  uint64_t record_id = 0;
  uint32_t direction = 0;
  uint32_t encoding = 0;
  uint32_t record_version = 1;
  uint64_t total_bytes = 0;
  uint64_t received_bytes = 0;
  uint64_t forwarded_bytes = 0;
  uint64_t persisted_bytes = 0;
  int64_t created_ms = 0;
  std::string sha256;
};

struct RecoverReport {
  bool ok = true;
  int recovered = 0;
  int truncated = 0;
  int corrupted = 0;
  std::string error;
};

class BodyStore {
 public:
  explicit BodyStore(std::string spool_dir,
                     std::size_t memory_budget_bytes = 4u * 1024u * 1024u);

  BodyStatus Create(uint64_t record_id, uint32_t direction, uint32_t encoding,
                    uint64_t* body_id);
  BodyStatus Append(uint64_t body_id, const uint8_t* data, std::size_t length,
                    bool forwarded);
  BodyStatus Meta(uint64_t body_id, BodyMeta* out) const;
  BodyStatus Read(uint64_t body_id, uint64_t offset, std::size_t length,
                  std::string* out) const;
  BodyStatus Flush(uint64_t body_id);
  RecoverReport Recover();

  std::size_t MemoryBytes() const;
  std::size_t SpoolBytes() const;
  std::size_t BodyCount() const;

 private:
  struct Body {
    BodyMeta meta;
    std::string memory;
    std::string spool_path;
    crypto::Sha256 hasher;
    bool persisted = false;
    uint64_t spool_bytes = 0;
  };

  BodyStatus Spill(Body* body);
  void SpillOldest(uint64_t except_id);
  bool WriteMetaFile(const Body& body) const;

  mutable std::mutex mutex_;
  std::string spool_dir_;
  std::size_t budget_ = 0;
  bool directory_ok_ = false;
  uint64_t next_id_ = 1;
  std::map<uint64_t, Body> bodies_;
  std::deque<uint64_t> lru_;
  std::size_t memory_bytes_ = 0;
  std::size_t spool_bytes_ = 0;
};

}  // namespace aquascope::capture

#endif