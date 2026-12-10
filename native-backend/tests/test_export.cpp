#include "atomic_file.h"
#include "body_store.h"
#include "capture_index.h"
#include "exporter.h"
#include "json_value.h"
#include "sha256.h"

#include <algorithm>
#include <cstdio>
#include <filesystem>
#include <string>
#include <vector>

namespace {

int g_failures = 0;
std::string g_root;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

void ResetRoot() {
  std::error_code error;
  std::filesystem::remove_all(g_root, error);
  std::filesystem::create_directories(g_root, error);
}

std::string Payload(std::size_t size, unsigned seed = 11) {
  std::string data;
  data.reserve(size);
  unsigned state = seed;
  for (std::size_t index = 0; index < size; ++index) {
    state = state * 1103515245u + 12345u;
    data.push_back(static_cast<char>((state >> 16) & 0xff));
  }
  return data;
}

void AppendAll(aquascope::capture::BodyStore* store, uint64_t id,
               const std::string& data, std::size_t chunk) {
  for (std::size_t offset = 0; offset < data.size(); offset += chunk) {
    const std::size_t length = std::min(chunk, data.size() - offset);
    store->Append(id, reinterpret_cast<const uint8_t*>(data.data() + offset),
                  length, true);
  }
}

aquascope::query::RecordSummary Summary(uint64_t id, int status,
                                      uint64_t request_bytes,
                                      uint64_t response_bytes) {
  aquascope::query::RecordSummary summary;
  summary.record_id = id;
  summary.method = "GET";
  summary.url = "https://example.test/" + std::to_string(id);
  summary.status = status;
  summary.request_bytes = request_bytes;
  summary.response_bytes = response_bytes;
  summary.started_ms = 1767225600000 + static_cast<int64_t>(id);
  summary.epoch = 1;
  summary.sequence = static_cast<uint32_t>(id);
  summary.applied_version = 2;
  return summary;
}

void TestBodyExport() {
  ResetRoot();
  aquascope::capture::BodyStore store(g_root + "/bodies", 1024 * 1024);
  uint64_t body_id = 0;
  store.Create(1, 1, 0, &body_id);
  const std::string data = Payload(4 * 1024 * 1024 + 1);
  AppendAll(&store, body_id, data, 64 * 1024);
  store.Flush(body_id);

  const std::string target = g_root + "/body.bin";
  const auto report =
      aquascope::exporting::ExportBody(&store, body_id, target);
  Check(report.ok(), "body export succeeds");
  Check(report.bytes_written == data.size(), "body export writes all bytes");
  Check(report.sha256 == aquascope::crypto::Sha256Hex(data),
        "body export hash matches source");

  std::string written;
  Check(aquascope::storage::ReadFileBytes(target, &written),
        "exported body readable");
  Check(written == data, "exported body byte-identical");
  Check(std::filesystem::file_size(target) == data.size(),
        "4 MiB+1 body not truncated");
}

void TestHarExport() {
  ResetRoot();
  aquascope::capture::BodyStore store(g_root + "/bodies", 1024 * 1024);
  aquascope::query::CaptureIndex index(&store);
  auto add=[&](uint64_t id,int status,std::size_t request_size,std::size_t response_size){auto summary=Summary(id,status,request_size,response_size);
    store.Create(id,0,0,&summary.request_body_id);store.Create(id,1,0,&summary.response_body_id);
    auto request=Payload(request_size),response=Payload(response_size);
    store.Append(summary.request_body_id,reinterpret_cast<const uint8_t*>(request.data()),request.size(),true);store.Flush(summary.request_body_id);
    store.Append(summary.response_body_id,reinterpret_cast<const uint8_t*>(response.data()),response.size(),true);store.Flush(summary.response_body_id);
    index.Add(summary);
  };
  add(1,200,12,34);add(2,404,3,4);
  auto sensitive = Summary(3, 200, 0, 0);
  sensitive.url = "https://export-user:export-pass@example.test/private";
  store.Create(3, 0, 0, &sensitive.request_body_id);
  store.Create(3, 1, 0, &sensitive.response_body_id);
  sensitive.request_headers = {
      {"Authorization", "Bearer synthetic-secret"},
      {"X-Api-Key", "synthetic-api-key"},
      {"X-Keep", "visible"}};
  sensitive.response_headers = {
      {"Set-Cookie", "session=synthetic-secret"},
      {"Content-Type", "text/plain"}};
  index.Add(sensitive);

  const std::string target = g_root + "/records.har";
  const auto report =
      aquascope::exporting::ExportHar(&index, &store, target);
  Check(report.ok(), "har export succeeds");
  Check(report.bytes_written > 0 && !report.sha256.empty(),
        "har export reports bytes and hash");

  std::string content;
  aquascope::storage::ReadFileBytes(target, &content);
  std::vector<std::string> lines;
  std::size_t start = 0;
  while (start < content.size()) {
    const std::size_t end = content.find('\n', start);
    const std::string line =
        content.substr(start, end == std::string::npos ? std::string::npos
                                                       : end - start);
    if (!line.empty()) {
      lines.push_back(line);
    }
    if (end == std::string::npos) {
      break;
    }
    start = end + 1;
  }
  Check(lines.size() == 3, "har export writes one entry per record");
  Check(content.find("synthetic-secret") == std::string::npos &&
            content.find("synthetic-api-key") == std::string::npos &&
            content.find("export-user:export-pass") == std::string::npos,
        "real HAR export redacts authorization cookie API key and URL userinfo");
  Check(content.find("X-Keep") != std::string::npos &&
            content.find("visible") != std::string::npos &&
            content.find("Content-Type") != std::string::npos,
        "HAR redaction preserves non-sensitive headers");

  bool saw_first = false;
  bool saw_second = false;
  for (const std::string& line : lines) {
    Check(line.back() == ',', "har line keeps legacy trailing comma");
    aquascope::json::Value entry;
    const auto parsed = aquascope::json::Parse(
        line.substr(0, line.size() - 1), &entry);
    Check(parsed.ok && entry.IsObject(), "har line parses as json");
    const auto* request = entry.Find("request");
    const auto* response = entry.Find("response");
    const auto* id = entry.Find("_id");
    Check(request != nullptr && request->Find("method") != nullptr &&
              request->Find("method")->string_value == "GET",
          "har request method present");
    Check(response != nullptr && response->Find("status") != nullptr,
          "har response status present");
    Check(entry.Find("pageref") != nullptr &&
              entry.Find("pageref")->string_value == "Aquascope",
          "har pageref matches legacy");
    Check(entry.Find("timings") != nullptr &&
              entry.Find("timings")->Find("send") != nullptr,
          "har timings present");
    const int64_t record_id = id != nullptr ? id->AsInt(0) : 0;
    if (record_id == 1) {
      saw_first = true;
      Check(response->Find("status")->AsInt(0) == 200, "first status");
    } else if (record_id == 2) {
      saw_second = true;
      Check(response->Find("status")->AsInt(0) == 404, "second status");
    }
  }
  Check(saw_first && saw_second, "har export covers both records");
}

void TestCancel() {
  ResetRoot();
  aquascope::capture::BodyStore store(g_root + "/bodies", 1024 * 1024);
  uint64_t body_id = 0;
  store.Create(1, 1, 0, &body_id);
  AppendAll(&store, body_id, Payload(256 * 1024), 16 * 1024);
  store.Flush(body_id);

  aquascope::exporting::CancelToken token;
  token.Cancel();
  const std::string body_target = g_root + "/cancelled.bin";
  const auto body_report =
      aquascope::exporting::ExportBody(&store, body_id, body_target, &token);
  Check(body_report.status == aquascope::exporting::ExportStatus::kCancelled,
        "cancelled body export reports cancelled");
  Check(!std::filesystem::exists(body_target),
        "cancelled body export leaves no file");

  aquascope::query::CaptureIndex index(&store);
  index.Add(Summary(1, 200, 1, 1));
  const std::string har_target = g_root + "/cancelled.har";
  const auto har_report =
      aquascope::exporting::ExportHar(&index, &store, har_target, &token);
  Check(har_report.status == aquascope::exporting::ExportStatus::kCancelled,
        "cancelled har export reports cancelled");
  Check(!std::filesystem::exists(har_target),
        "cancelled har export leaves no file");

  const auto missing =
      aquascope::exporting::ExportBody(&store, 999, g_root + "/missing.bin");
  Check(missing.status == aquascope::exporting::ExportStatus::kNotFound,
        "missing body export reports not found");
}

}  // namespace

int main() {
  g_root = (std::filesystem::temp_directory_path() / "aquascope_export_probe").string();
  TestBodyExport();
  TestHarExport();
  TestCancel();
  std::error_code error;
  std::filesystem::remove_all(g_root, error);
  if (g_failures != 0) {
    std::fprintf(stderr, "%d export check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Export checks passed\n");
  return 0;
}