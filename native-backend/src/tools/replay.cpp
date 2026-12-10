#include "replay.h"
#include <algorithm>

namespace aquascope::tools {

uint64_t ReplayManager::Add(std::string name, HttpSpec spec) {
  std::lock_guard<std::mutex> guard(mutex_);
  ReplayEntry entry;
  entry.id = next_id_++;
  entry.name = std::move(name);
  entry.spec = std::move(spec);
  entries_.push_back(std::move(entry));
  return entries_.back().id;
}

bool ReplayManager::Update(uint64_t id, std::string name, HttpSpec spec) {
  std::lock_guard<std::mutex> lock(mutex_);
  for(auto& entry:entries_)if(entry.id==id){entry.name=std::move(name);entry.spec=std::move(spec);return true;}return false;
}
void ReplayManager::Restore(std::vector<ReplayEntry> entries) {
  std::lock_guard<std::mutex> lock(mutex_);entries_=std::move(entries);next_id_=1;
  for(const auto& entry:entries_)next_id_=std::max(next_id_,entry.id+1);
}
bool ReplayManager::Remove(uint64_t id) {
  std::lock_guard<std::mutex> guard(mutex_);
  for (auto position = entries_.begin(); position != entries_.end(); ++position) {
    if (position->id == id) {
      entries_.erase(position);
      return true;
    }
  }
  return false;
}

bool ReplayManager::Rename(uint64_t id, const std::string& name) {
  std::lock_guard<std::mutex> guard(mutex_);
  for (auto& entry : entries_) {
    if (entry.id == id) {
      entry.name = name;
      return true;
    }
  }
  return false;
}

bool ReplayManager::Find(uint64_t id, ReplayEntry* out) const {
  std::lock_guard<std::mutex> guard(mutex_);
  for (const auto& entry : entries_) {
    if (entry.id == id) {
      if (out != nullptr) {
        *out = entry;
      }
      return true;
    }
  }
  return false;
}

std::vector<ReplayEntry> ReplayManager::List() const {
  std::lock_guard<std::mutex> guard(mutex_);
  return entries_;
}

std::size_t ReplayManager::Size() const {
  std::lock_guard<std::mutex> guard(mutex_);
  return entries_.size();
}

HttpOutcome ReplayManager::Execute(uint64_t id) const {
  ReplayEntry entry;
  if (!Find(id, &entry)) {
    HttpOutcome outcome;
    outcome.error = "replay_not_found";
    return outcome;
  }
#ifdef AQUASCOPE_NO_HTTP_CLIENT
  HttpOutcome outcome;
  outcome.error = "replay_unavailable";
  return outcome;
#else
  // Replay is user-initiated and may target a host on the local network; the
  // stored entry does not persist a scope.
  entry.spec.scope = OutboundScope::kLocalNetwork;
  return ExecuteHttp(entry.spec);
#endif
}

}  // namespace aquascope::tools