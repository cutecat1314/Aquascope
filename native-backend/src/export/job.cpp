#include "job.h"

namespace aquascope::exporting {

const char* JobStateString(JobState state) {
  switch (state) {
    case JobState::kRunning:
      return "running";
    case JobState::kCompleted:
      return "completed";
    case JobState::kCancelled:
      return "cancelled";
    case JobState::kFailed:
      return "failed";
    default:
      return "unknown";
  }
}

uint64_t JobManager::Start(const std::string& kind, uint64_t total) {
  std::lock_guard<std::mutex> guard(mutex_);
  const uint64_t job_id = next_id_++;
  Job job;
  job.snapshot.job_id = job_id;
  job.snapshot.kind = kind;
  job.snapshot.total = total;
  jobs_[job_id] = job;
  return job_id;
}

bool JobManager::Progress(uint64_t job_id, uint64_t processed) {
  std::lock_guard<std::mutex> guard(mutex_);
  auto found = jobs_.find(job_id);
  if (found == jobs_.end() || found->second.snapshot.state != JobState::kRunning) {
    return false;
  }
  JobSnapshot& snapshot = found->second.snapshot;
  if (processed > snapshot.total) {
    snapshot.processed = snapshot.total;
  } else {
    snapshot.processed = processed;
  }
  snapshot.progress = snapshot.total == 0
                          ? 1.0
                          : static_cast<double>(snapshot.processed) /
                                static_cast<double>(snapshot.total);
  return true;
}

bool JobManager::Cancel(uint64_t job_id) {
  std::lock_guard<std::mutex> guard(mutex_);
  auto found = jobs_.find(job_id);
  if (found == jobs_.end() || found->second.snapshot.state != JobState::kRunning) {
    return false;
  }
  found->second.snapshot.state = JobState::kCancelled;
  return true;
}

bool JobManager::Complete(uint64_t job_id, const std::string& result_path) {
  std::lock_guard<std::mutex> guard(mutex_);
  auto found = jobs_.find(job_id);
  if (found == jobs_.end() || found->second.snapshot.state != JobState::kRunning) {
    return false;
  }
  JobSnapshot& snapshot = found->second.snapshot;
  snapshot.state = JobState::kCompleted;
  snapshot.result_path = result_path;
  snapshot.processed = snapshot.total;
  snapshot.progress = 1.0;
  return true;
}

bool JobManager::Fail(uint64_t job_id, const std::string& error) {
  std::lock_guard<std::mutex> guard(mutex_);
  auto found = jobs_.find(job_id);
  if (found == jobs_.end() || found->second.snapshot.state != JobState::kRunning) {
    return false;
  }
  found->second.snapshot.state = JobState::kFailed;
  found->second.snapshot.error = error;
  return true;
}

bool JobManager::Snapshot(uint64_t job_id, JobSnapshot* out) const {
  std::lock_guard<std::mutex> guard(mutex_);
  auto found = jobs_.find(job_id);
  if (found == jobs_.end()) {
    return false;
  }
  if (out != nullptr) {
    *out = found->second.snapshot;
  }
  return true;
}

bool JobManager::Remove(uint64_t job_id) {
  std::lock_guard<std::mutex> guard(mutex_);
  return jobs_.erase(job_id) > 0;
}

}  // namespace aquascope::exporting