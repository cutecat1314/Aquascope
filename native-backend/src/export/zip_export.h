#ifndef AQUASCOPE_EXPORT_ZIP_EXPORT_H
#define AQUASCOPE_EXPORT_ZIP_EXPORT_H

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "../capture/body_store.h"
#include "../query/capture_index.h"
#include "exporter.h"
#include "job.h"

namespace aquascope::exporting {

// Packs the selected records into one zip: capture.har plus one file per
// captured body under bodies/. The HAR keeps the legacy line-per-entry shape
// of ExportHar but references the body files instead of inlining base64, so a
// bundle never stores the same payload twice. Entries go through the same HAR
// redaction config as the plain export.
ExportReport ExportHarZip(query::CaptureIndex* index, capture::BodyStore* store,
                          const std::vector<uint64_t>& record_ids,
                          const std::string& target_path,
                          const CancelToken* cancel = nullptr,
                          const std::function<void(uint64_t, uint64_t)>& progress =
                              nullptr);

// Runs zip exports off the dispatch thread so the UI can poll JobManager for
// progress and cancel. One worker keeps the stores' access pattern identical
// to the synchronous HAR path while the caller returns immediately.
class ZipExportQueue {
 public:
  ZipExportQueue(query::CaptureIndex* index, capture::BodyStore* store);
  ~ZipExportQueue();

  ZipExportQueue(const ZipExportQueue&) = delete;
  ZipExportQueue& operator=(const ZipExportQueue&) = delete;

  // Returns the JobManager id, or 0 when the request is invalid or the queue
  // is shutting down.
  uint64_t Submit(const std::vector<uint64_t>& record_ids,
                  const std::string& target_path);
  bool Cancel(uint64_t job_id);
  bool Snapshot(uint64_t job_id, JobSnapshot* out) const;
  bool Release(uint64_t job_id);
  // Cancels the running job, drops the queue and joins the worker. Idempotent.
  void Stop();

 private:
  struct Task {
    uint64_t job_id = 0;
    std::vector<uint64_t> record_ids;
    std::string target_path;
    std::shared_ptr<std::atomic<bool>> cancelled;
  };

  void Loop();

  query::CaptureIndex* index_ = nullptr;
  capture::BodyStore* store_ = nullptr;
  JobManager jobs_;
  mutable std::mutex mutex_;
  std::condition_variable cv_;
  std::deque<Task> queue_;
  std::map<uint64_t, std::shared_ptr<std::atomic<bool>>> cancels_;
  std::thread worker_;
  bool stopping_ = false;
};

}  // namespace aquascope::exporting

#endif
