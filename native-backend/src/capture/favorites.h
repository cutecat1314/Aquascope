#ifndef AQUASCOPE_CAPTURE_FAVORITES_H
#define AQUASCOPE_CAPTURE_FAVORITES_H

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

#include "../storage/json_value.h"

namespace aquascope::capture {

constexpr std::size_t kFavoriteMaxFrames = 200;
constexpr std::size_t kFavoriteMaxPayloadBytes = 1024u * 1024u;

struct FavoriteFrame {
  json::Value json;
  int64_t time_ms = 0;
  std::size_t payload_bytes = 0;
  bool request_side = true;
};

struct FavoriteRecord {
  std::string name;
  std::string request_id;
  json::Value request;
  json::Value response;
  bool has_response = false;
  std::vector<FavoriteFrame> request_frames;
  std::vector<FavoriteFrame> response_frames;
  uint64_t truncated_frames = 0;
  uint64_t truncated_bytes = 0;

  static FavoriteRecord FromJson(const json::Value& document);
  json::Value ToJson() const;
};

struct TrimReport {
  bool trimmed = false;
  uint64_t frames_removed = 0;
  uint64_t bytes_removed = 0;
};

TrimReport TrimFavorite(FavoriteRecord* favorite,
                        std::size_t max_frames = kFavoriteMaxFrames,
                        std::size_t max_bytes = kFavoriteMaxPayloadBytes);

struct FavoriteAddResult {
  bool ok = false;
  bool inserted = false;
  bool updated = false;
  bool trimmed = false;
  uint64_t truncated_frames = 0;
  uint64_t truncated_bytes = 0;
  std::string error;
};

struct BatchItemResult {
  std::string request_id;
  bool ok = false;
  std::string error;
};

struct BatchResult {
  std::vector<BatchItemResult> items;
  int succeeded = 0;
  int failed = 0;
};

struct FavoriteImportReport {
  bool ok = false;
  std::string error;
  int imported = 0;
  int skipped = 0;
  int invalid = 0;
};

class FavoriteStore {
 public:
  FavoriteAddResult Add(FavoriteRecord favorite, bool preserve_request_id = false);
  bool Remove(const std::string& request_id);
  bool RemoveAt(std::size_t index);
  bool Rename(std::size_t index, const std::string& name);
  bool Find(const std::string& request_id, FavoriteRecord* out) const;
  FavoriteImportReport Import(const json::Value& document);
  json::Value Export() const;
  bool Load(const std::string& path, std::string* error);
  bool Save(const std::string& path, std::string* error) const;
  BatchResult BatchAdd(const std::vector<FavoriteRecord>& favorites);
  BatchResult BatchRemove(const std::vector<std::string>& request_ids);

  static std::string DefaultName(int64_t now_ms);
  static std::string TruncationSummary(const FavoriteRecord& favorite);

  const std::vector<FavoriteRecord>& items() const { return items_; }
  std::size_t Size() const { return items_.size(); }

 private:
  std::vector<FavoriteRecord> items_;
};

}  // namespace aquascope::capture

#endif