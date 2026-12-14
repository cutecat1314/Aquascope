#ifndef AQUASCOPE_EXPORT_EXPORTER_H
#define AQUASCOPE_EXPORT_EXPORTER_H

#include <atomic>
#include <cstdio>
#include <cstdint>
#include <functional>
#include <string>

#include "../capture/body_store.h"
#include "../query/capture_index.h"
#include "../storage/sha256.h"
#include "redaction.h"

namespace aquascope::exporting {

constexpr std::size_t kExportChunkBytes = 64 * 1024;

struct CancelToken {
  std::atomic<bool> cancelled{false};
  // Background jobs are cancelled by their owner, not by the caller that
  // started the work, so the token also observes an external flag.
  std::function<bool()> watch;
  void Cancel() { cancelled.store(true, std::memory_order_release); }
  bool IsCancelled() const {
    return cancelled.load(std::memory_order_acquire) ||
           (watch && watch());
  }
};

enum class ExportStatus {
  kOk = 0,
  kCancelled = 1,
  kNotFound = 2,
  kDiskError = 3,
  kInvalidArgument = 4,
};

struct ExportReport {
  ExportStatus status = ExportStatus::kOk;
  uint64_t bytes_written = 0;
  std::string sha256;
  std::string error;
  bool ok() const { return status == ExportStatus::kOk; }
};

ExportReport WriteHarRecord(std::FILE* file, const query::RecordSummary& summary,
                             capture::BodyStore* store, const CancelToken* cancel = nullptr,
                             crypto::Sha256* hasher = nullptr);

// Shared by the plain HAR export and the zip bundle so header redaction and
// the HAR field set cannot drift apart between the two entry points.
json::Value BuildHarEntry(const query::RecordSummary& summary);
RedactionConfig HarRedactionConfig();

ExportReport ExportBody(capture::BodyStore* store, uint64_t body_id,
                        const std::string& target_path,
                        const CancelToken* cancel = nullptr);

ExportReport ExportHar(query::CaptureIndex* index, capture::BodyStore* store,
                       const std::string& target_path,
                       const CancelToken* cancel = nullptr);

const char* ExportStatusString(ExportStatus status);

}  // namespace aquascope::exporting

#endif