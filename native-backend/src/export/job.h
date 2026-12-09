#ifndef AQUASCOPE_EXPORT_JOB_H
#define AQUASCOPE_EXPORT_JOB_H

#include <cstdint>
#include <map>
#include <mutex>
#include <string>

namespace aquascope::exporting {

enum class JobState {
  kRunning = 0,
  kCompleted = 1,
  kCancelled = 2,
  kFailed = 3,
};

struct JobSnapshot {
  uint64_t job_id = 0;
  std::string kind;
  JobState state = JobState::kRunning;
  uint64_t processed = 0;
  uint64_t total = 0;
  double progress = 0.0;
  std::string result_path;
  std::string error;
};

class JobManager {
 public:
  uint64_t Start(const std::string& kind, uint64_t total);
  bool Progress(uint64_t job_id, uint64_t processed);
  bool Cancel(uint64_t job_id);
  bool Complete(uint64_t job_id, const std::string& result_path);
  bool Fail(uint64_t job_id, const std::string& error);
  bool Snapshot(uint64_t job_id, JobSnapshot* out) const;
  bool Remove(uint64_t job_id);

 private:
  struct Job {
    JobSnapshot snapshot;
  };

  mutable std::mutex mutex_;
  uint64_t next_id_ = 1;
  std::map<uint64_t, Job> jobs_;
};

const char* JobStateString(JobState state);

}  // namespace aquascope::exporting

#endif