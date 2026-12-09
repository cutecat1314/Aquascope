#ifndef AQUASCOPE_RUNTIME_WRITE_COORDINATOR_H
#define AQUASCOPE_RUNTIME_WRITE_COORDINATOR_H

#include <condition_variable>
#include <cstdint>
#include <functional>
#include <map>
#include <mutex>
#include <set>
#include <string>

#include "../storage/json_value.h"

namespace aquascope::runtime {

enum class ResourceGroup {
  kConfig = 0,
  kRules = 1,
  kCerts = 2,
  kPrefs = 3,
  kHistory = 4,
  kFavorites = 5,
  kRemote = 6,
  kMcp = 7,
};

const char* ResourceGroupName(ResourceGroup group);

struct WriteLease {
  bool ok = false;
  std::string error;
  ResourceGroup group = ResourceGroup::kConfig;
  uint64_t epoch = 0;
};

class WriteCoordinator {
 public:
  explicit WriteCoordinator(std::string lock_dir);
  ~WriteCoordinator();

  WriteLease Acquire(ResourceGroup group, uint64_t epoch);
  void Release(const WriteLease& lease);

  uint64_t CurrentEpoch(ResourceGroup group) const;
  bool ValidateEpoch(ResourceGroup group, uint64_t epoch) const;

  std::string LoadOnce(ResourceGroup group,
                       const std::function<std::string()>& loader);

  bool BeginPreload(ResourceGroup group, uint64_t base_epoch);
  bool CompletePreload(ResourceGroup group, uint64_t base_epoch,
                       const std::string& value);

  bool WriteOwnerMarker(const json::Value& marker);
  bool ReadOwnerMarker(json::Value* marker) const;
  int RecoverStaleLocks();

 private:
  struct LoadState {
    bool loading = false;
    bool has_value = false;
    std::string value;
    std::condition_variable ready;
  };

  std::string LockPath(ResourceGroup group) const;
  std::string EpochPath(ResourceGroup group) const;
  std::string OwnerPath() const;
  uint64_t CurrentEpochLocked(ResourceGroup group) const;
  uint64_t ReadEpoch(ResourceGroup group) const;
  void WriteEpoch(ResourceGroup group, uint64_t epoch);
  bool TryCreateLock(ResourceGroup group, uint64_t epoch);
  void RemoveLock(ResourceGroup group);

  std::string lock_dir_;
  mutable std::mutex mutex_;
  std::set<std::string> held_;
  std::map<std::string, intptr_t> handles_;
  std::map<std::string, uint64_t> epochs_;
  std::map<std::string, LoadState> loads_;
  std::map<std::string, uint64_t> preload_epochs_;
};

}  // namespace aquascope::runtime

#endif