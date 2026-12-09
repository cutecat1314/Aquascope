#ifndef AQUASCOPE_TOOLS_REPLAY_H
#define AQUASCOPE_TOOLS_REPLAY_H

#include <cstdint>
#include <mutex>
#include <string>
#include <vector>

#include "http_client.h"

namespace aquascope::tools {

struct ReplayEntry {
  uint64_t id = 0;
  std::string name;
  HttpSpec spec;
};

class ReplayManager {
 public:
  uint64_t Add(std::string name, HttpSpec spec);
  bool Remove(uint64_t id);
  bool Update(uint64_t id, std::string name, HttpSpec spec);
  void Restore(std::vector<ReplayEntry> entries);
  bool Rename(uint64_t id, const std::string& name);
  bool Find(uint64_t id, ReplayEntry* out) const;
  std::vector<ReplayEntry> List() const;
  std::size_t Size() const;

  HttpOutcome Execute(uint64_t id) const;

 private:
  mutable std::mutex mutex_;
  uint64_t next_id_ = 1;
  std::vector<ReplayEntry> entries_;
};

}  // namespace aquascope::tools

#endif