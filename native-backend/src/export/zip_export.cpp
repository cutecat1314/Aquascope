#include "zip_export.h"

#include <algorithm>
#include <cstdio>
#include <utility>

#include "../storage/json_value.h"
#include "redaction.h"
#include "zip.h"

namespace aquascope::exporting {
namespace {

ExportReport Failure(ExportStatus status, const std::string& error) {
  ExportReport report;
  report.status = status;
  report.error = error;
  return report;
}

bool IsCancelled(const CancelToken* cancel) {
  return cancel != nullptr && cancel->IsCancelled();
}

std::string BodyEntryName(uint64_t record_id, bool request) {
  return std::string("bodies/") + std::to_string(record_id) +
         (request ? "-request.bin" : "-response.bin");
}

// A record without a body store entry (tunnels, dropped streams) simply has no
// file in the bundle; the HAR keeps the null body text.
bool HasBody(capture::BodyStore* store, uint64_t body_id) {
  if (body_id == 0) {
    return false;
  }
  capture::BodyMeta meta;
  return store->Meta(body_id, &meta) == capture::BodyStatus::kOk;
}

// The queue surfaces JobSnapshot.error through the UI error map, so failures
// reuse stable contract codes instead of internal exporter identifiers.
const char* JobErrorCode(ExportStatus status) {
  switch (status) {
    case ExportStatus::kCancelled:
      return "operation_cancelled";
    case ExportStatus::kNotFound:
      return "request_expired";
    case ExportStatus::kDiskError:
      return "disk_error";
    case ExportStatus::kInvalidArgument:
      return "invalid_detail_arguments";
    default:
      return "disk_error";
  }
}

}  // namespace

ExportReport ExportHarZip(query::CaptureIndex* index, capture::BodyStore* store,
                          const std::vector<uint64_t>& record_ids,
                          const std::string& target_path,
                          const CancelToken* cancel,
                          const std::function<void(uint64_t, uint64_t)>& progress) {
  if (index == nullptr || store == nullptr || target_path.empty()) {
    return Failure(ExportStatus::kInvalidArgument, "invalid_arguments");
  }
  if (record_ids.empty()) {
    return Failure(ExportStatus::kInvalidArgument, "empty_selection");
  }
  const uint64_t initial_clear_generation = index->clear_generation();
  const uint64_t total = static_cast<uint64_t>(record_ids.size()) * 2;
  uint64_t processed = 0;
  const auto report_progress = [&] {
    if (progress) {
      progress(std::min<uint64_t>(processed, total), total);
    }
  };

  ZipWriter writer(target_path);
  std::string error;
  if (!writer.Open(&error)) {
    return Failure(ExportStatus::kDiskError,
                   error.empty() ? "zip_open_failed" : error);
  }
  const auto cancelled = [cancel] { return IsCancelled(cancel); };
  std::string har;
  har.reserve(record_ids.size() * 1024u + 16u);
  json::Value manifest_records = json::Value::Array();

  for (const uint64_t record_id : record_ids) {
    if (cancelled()) {
      writer.Abort();
      return Failure(ExportStatus::kCancelled, "cancelled");
    }
    if (index->clear_generation() != initial_clear_generation) {
      writer.Abort();
      return Failure(ExportStatus::kNotFound, "query_window_changed");
    }
    query::RecordSummary summary;
    if (index->Find(record_id, &summary, true) != query::QueryStatus::kOk) {
      writer.Abort();
      return Failure(ExportStatus::kNotFound, "request_expired");
    }

    const bool request_body = HasBody(store, summary.request_body_id);
    const bool response_body = HasBody(store, summary.response_body_id);
    json::Value entry = BuildHarEntry(summary);
    if (request_body) {
      json::Value* request = entry.Find("request");
      if (request != nullptr) {
        json::Value post = json::Value::Object();
        post.Set("mimeType", json::Value::String("application/octet-stream"));
        post.Set("text", json::Value::Null());
        post.Set("_aquascopeBodyFile",
                 json::Value::String(BodyEntryName(record_id, true)));
        request->Set("postData", post);
      }
    }
    if (response_body) {
      json::Value* response = entry.Find("response");
      json::Value* content =
          response != nullptr ? response->Find("content") : nullptr;
      if (content != nullptr) {
        content->Set("_aquascopeBodyFile",
                     json::Value::String(BodyEntryName(record_id, false)));
      }
    }
    entry = RedactHarEntry(entry, HarRedactionConfig());
    har += json::Serialize(entry);
    har += ",\n";
    processed += 1;
    report_progress();

    if (request_body &&
        !writer.AddBodyEntry(store, BodyEntryName(record_id, true),
                             summary.request_body_id, cancelled, &error)) {
      writer.Abort();
      return Failure(cancelled() ? ExportStatus::kCancelled
                                 : ExportStatus::kDiskError,
                     error.empty() ? "zip_write_failed" : error);
    }
    if (response_body &&
        !writer.AddBodyEntry(store, BodyEntryName(record_id, false),
                             summary.response_body_id, cancelled, &error)) {
      writer.Abort();
      return Failure(cancelled() ? ExportStatus::kCancelled
                                 : ExportStatus::kDiskError,
                     error.empty() ? "zip_write_failed" : error);
    }
    processed += 1;
    report_progress();

    json::Value record = json::Value::Object();
    record.Set("id", json::Value::Integer(static_cast<int64_t>(record_id)));
    record.Set("method", json::Value::String(summary.method));
    const json::Value* redacted_request = entry.Find("request");
    const json::Value* redacted_url =
        redacted_request != nullptr ? redacted_request->Find("url") : nullptr;
    record.Set("url", json::Value::String(
                          redacted_url != nullptr ? redacted_url->AsString("") : ""));
    record.Set("status",
               json::Value::Integer(static_cast<int64_t>(summary.status)));
    record.Set("requestBody",
               json::Value::String(request_body
                                       ? BodyEntryName(record_id, true)
                                       : std::string()));
    record.Set("responseBody",
               json::Value::String(response_body
                                       ? BodyEntryName(record_id, false)
                                       : std::string()));
    manifest_records.Push(record);
  }

  if (cancelled()) {
    writer.Abort();
    return Failure(ExportStatus::kCancelled, "cancelled");
  }
  json::Value manifest = json::Value::Object();
  manifest.Set("version", json::Value::Integer(1));
  manifest.Set("creator", json::Value::String("Aquascope"));
  manifest.Set("har", json::Value::String("capture.har"));
  manifest.Set("records", manifest_records);
  if (!writer.AddEntry("capture.har", har, cancelled, &error) ||
      !writer.AddEntry("manifest.json", json::Serialize(manifest), cancelled,
                       &error)) {
    writer.Abort();
    return Failure(cancelled() ? ExportStatus::kCancelled
                               : ExportStatus::kDiskError,
                   error.empty() ? "zip_write_failed" : error);
  }
  if (!writer.Close(&error)) {
    std::remove(target_path.c_str());
    return Failure(ExportStatus::kDiskError,
                   error.empty() ? "zip_close_failed" : error);
  }

  ExportReport report;
  for (const ZipEntryStats& entry : writer.entries()) {
    report.bytes_written += entry.bytes;
  }
  return report;
}

ZipExportQueue::ZipExportQueue(query::CaptureIndex* index,
                               capture::BodyStore* store)
    : index_(index), store_(store) {
  worker_ = std::thread([this] { Loop(); });
}

ZipExportQueue::~ZipExportQueue() { Stop(); }

uint64_t ZipExportQueue::Submit(const std::vector<uint64_t>& record_ids,
                                const std::string& target_path) {
  if (index_ == nullptr || store_ == nullptr || target_path.empty() ||
      record_ids.empty()) {
    return 0;
  }
  std::lock_guard<std::mutex> guard(mutex_);
  if (stopping_) {
    return 0;
  }
  const uint64_t job_id =
      jobs_.Start("zip", static_cast<uint64_t>(record_ids.size()) * 2);
  Task task;
  task.job_id = job_id;
  task.record_ids = record_ids;
  task.target_path = target_path;
  task.cancelled = std::make_shared<std::atomic<bool>>(false);
  cancels_[job_id] = task.cancelled;
  queue_.push_back(std::move(task));
  cv_.notify_one();
  return job_id;
}

bool ZipExportQueue::Cancel(uint64_t job_id) {
  std::lock_guard<std::mutex> guard(mutex_);
  auto found = cancels_.find(job_id);
  if (found == cancels_.end()) {
    return false;
  }
  found->second->store(true, std::memory_order_release);
  bool applied = jobs_.Cancel(job_id);
  for (auto item = queue_.begin(); item != queue_.end(); ++item) {
    if (item->job_id == job_id) {
      queue_.erase(item);
      applied = true;
      break;
    }
  }
  return applied;
}

bool ZipExportQueue::Snapshot(uint64_t job_id, JobSnapshot* out) const {
  return jobs_.Snapshot(job_id, out);
}

bool ZipExportQueue::Release(uint64_t job_id) {
  std::lock_guard<std::mutex> guard(mutex_);
  JobSnapshot snapshot;
  if (!jobs_.Snapshot(job_id, &snapshot) ||
      snapshot.state == JobState::kRunning) {
    return false;
  }
  cancels_.erase(job_id);
  return jobs_.Remove(job_id);
}

void ZipExportQueue::Stop() {
  {
    std::lock_guard<std::mutex> guard(mutex_);
    stopping_ = true;
    for (auto& entry : cancels_) {
      entry.second->store(true, std::memory_order_release);
    }
    for (const Task& task : queue_) {
      jobs_.Cancel(task.job_id);
    }
    queue_.clear();
  }
  cv_.notify_all();
  if (worker_.joinable()) {
    worker_.join();
  }
}

void ZipExportQueue::Loop() {
  std::unique_lock<std::mutex> lock(mutex_);
  while (true) {
    cv_.wait(lock, [this] { return stopping_ || !queue_.empty(); });
    if (stopping_) {
      for (const Task& task : queue_) {
        jobs_.Cancel(task.job_id);
      }
      queue_.clear();
      return;
    }
    Task task = std::move(queue_.front());
    queue_.pop_front();
    const bool cancelled_before_start =
        task.cancelled->load(std::memory_order_acquire);
    lock.unlock();
    if (cancelled_before_start) {
      jobs_.Cancel(task.job_id);
    } else {
      CancelToken token;
      token.watch = [flag = task.cancelled] {
        return flag->load(std::memory_order_acquire);
      };
      const uint64_t job_id = task.job_id;
      const ExportReport report = ExportHarZip(
          index_, store_, task.record_ids, task.target_path, &token,
          [this, job_id](uint64_t processed, uint64_t) {
            jobs_.Progress(job_id, processed);
          });
      lock.lock();
      if (task.cancelled->load(std::memory_order_acquire)) {
        jobs_.Cancel(job_id);
      } else if (report.ok()) {
        jobs_.Complete(job_id, task.target_path);
      } else {
        jobs_.Fail(job_id, std::string(JobErrorCode(report.status)) + ":" +
                               report.error);
      }
      continue;
    }
    lock.lock();
  }
}

}  // namespace aquascope::exporting
