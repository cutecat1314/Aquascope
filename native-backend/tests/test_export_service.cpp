#include "body_store.h"
#include "capture_index.h"
#include "job.h"
#include "redaction.h"
#include "zip.h"
#include "zip_export.h"

#include <chrono>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <string>
#include <thread>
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

std::string Payload(std::size_t size, unsigned seed = 7) {
  std::string data;
  data.reserve(size);
  unsigned state = seed;
  for (std::size_t index = 0; index < size; ++index) {
    state = state * 1103515245u + 12345u;
    data.push_back(static_cast<char>((state >> 16) & 0xff));
  }
  return data;
}

std::string ReadFile(const std::string& path) {
  std::ifstream stream(path, std::ios::binary);
  std::ostringstream buffer;
  buffer << stream.rdbuf();
  return buffer.str();
}

uint16_t Read16(const std::string& data, std::size_t offset) {
  return static_cast<uint16_t>(
      static_cast<unsigned char>(data[offset]) |
      (static_cast<unsigned char>(data[offset + 1]) << 8));
}

uint32_t Read32(const std::string& data, std::size_t offset) {
  return static_cast<uint32_t>(
      static_cast<unsigned char>(data[offset]) |
      (static_cast<unsigned char>(data[offset + 1]) << 8) |
      (static_cast<unsigned char>(data[offset + 2]) << 16) |
      (static_cast<unsigned char>(data[offset + 3]) << 24));
}

std::vector<std::string> ZipNames(const std::string& data) {
  std::vector<std::string> names;
  std::size_t position = 0;
  while (true) {
    const std::size_t signature = data.find("PK\x03\x04", position);
    if (signature == std::string::npos) {
      break;
    }
    const uint16_t name_length = Read16(data, signature + 26);
    names.push_back(data.substr(signature + 30, name_length));
    position = signature + 30 + name_length;
  }
  return names;
}

void TestZipFormats() {
  ResetRoot();
  const std::string path = g_root + "/bundle.zip";
  aquascope::exporting::ZipWriter writer(path);
  std::string error;
  Check(writer.Open(&error), "zip opens");
  const std::string small = "{\"hello\":\"world\"}";
  const std::string large = Payload(5 * 1024 * 1024);
  Check(writer.AddEntry("request.json", small, nullptr, &error),
        "zip adds request entry");
  Check(writer.AddEntry("response.bin", large, nullptr, &error),
        "zip adds large entry");
  Check(writer.Close(&error), "zip closes");
  Check(writer.entries().size() == 2, "zip entry stats");
  Check(writer.entries()[0].bytes == small.size(), "zip small size");
  Check(writer.entries()[1].bytes == large.size(), "zip large size not truncated");

  const std::string data = ReadFile(path);
  const auto names = ZipNames(data);
  Check(names.size() == 2, "zip central names present");
  Check(names[0] == "request.json" && names[1] == "response.bin",
        "zip entry names");
  Check(data.find("PK\x05\x06") != std::string::npos, "zip has eocd");
  Check(data.size() > large.size(), "zip contains full large payload");

  aquascope::capture::BodyStore store(g_root + "/bodies", 1024 * 1024);
  uint64_t body_id = 0;
  store.Create(1, 1, 0, &body_id);
  for (std::size_t offset = 0; offset < large.size(); offset += 64 * 1024) {
    const std::size_t length = std::min<std::size_t>(64 * 1024, large.size() - offset);
    store.Append(body_id, reinterpret_cast<const uint8_t*>(large.data() + offset),
                 length, true);
  }
  store.Flush(body_id);
  const std::string body_zip = g_root + "/body.zip";
  aquascope::exporting::ZipWriter body_writer(body_zip);
  Check(body_writer.Open(&error), "body zip opens");
  Check(body_writer.AddBodyEntry(&store, "content.bin", body_id, nullptr, &error),
        "body zip streams body");
  Check(body_writer.Close(&error), "body zip closes");
  Check(body_writer.entries()[0].bytes == large.size(),
        "body zip keeps full size");
}

void TestZipCancelCleansUp() {
  ResetRoot();
  const std::string path = g_root + "/cancelled.zip";
  aquascope::exporting::ZipWriter writer(path);
  std::string error;
  writer.Open(&error);
  const std::string large = Payload(2 * 1024 * 1024);
  int calls = 0;
  const auto cancelled = [&calls] {
    ++calls;
    return calls > 2;
  };
  Check(!writer.AddEntry("big.bin", large, cancelled, &error),
        "zip cancel stops entry");
  Check(error == "cancelled", "zip cancel error");
  writer.Abort();
  Check(!std::filesystem::exists(path), "zip cancel removes partial file");
}

void TestJobLifecycle() {
  aquascope::exporting::JobManager manager;
  const uint64_t job_id = manager.Start("har", 10);
  aquascope::exporting::JobSnapshot snapshot;
  Check(manager.Snapshot(job_id, &snapshot), "job snapshot running");
  Check(snapshot.state == aquascope::exporting::JobState::kRunning,
        "job starts running");
  Check(manager.Progress(job_id, 5), "job progress updates");
  manager.Snapshot(job_id, &snapshot);
  Check(snapshot.processed == 5, "job processed count");
  Check(snapshot.progress > 0.49 && snapshot.progress < 0.51,
        "job progress ratio");
  Check(manager.Progress(job_id, 100), "job clamps progress");
  manager.Snapshot(job_id, &snapshot);
  Check(snapshot.processed == 10, "job progress clamped to total");

  Check(manager.Cancel(job_id), "job cancels");
  Check(!manager.Complete(job_id, g_root + "/ignored.har"),
        "cancelled job cannot complete");
  manager.Snapshot(job_id, &snapshot);
  Check(snapshot.state == aquascope::exporting::JobState::kCancelled,
        "job remains cancelled");
  Check(snapshot.result_path.empty(), "cancelled job has no result");

  const uint64_t done_id = manager.Start("zip", 2);
  Check(manager.Complete(done_id, g_root + "/ok.zip"), "job completes");
  manager.Snapshot(done_id, &snapshot);
  Check(snapshot.state == aquascope::exporting::JobState::kCompleted,
        "job completed state");
  Check(snapshot.result_path == g_root + "/ok.zip", "job result path");
  Check(manager.Remove(done_id), "job removes");
  Check(!manager.Snapshot(done_id, &snapshot), "removed job missing");
}

void TestRedaction() {
  aquascope::exporting::RedactionConfig config;
  config.header_names = {"authorization", "cookie"};
  config.body_literals = {"secret=abc"};

  aquascope::json::Value entry = aquascope::json::Value::Object();
  aquascope::json::Value request = aquascope::json::Value::Object();
  aquascope::json::Value headers = aquascope::json::Value::Array();
  aquascope::json::Value header = aquascope::json::Value::Object();
  header.Set("name", aquascope::json::Value::String("Authorization"));
  header.Set("value", aquascope::json::Value::String("Bearer token"));
  headers.Push(header);
  request.Set("headers", headers);
  aquascope::json::Value post = aquascope::json::Value::Object();
  post.Set("text", aquascope::json::Value::String("user=x&secret=abc"));
  request.Set("postData", post);
  entry.Set("request", request);
  aquascope::json::Value response = aquascope::json::Value::Object();
  response.Set("headers", aquascope::json::Value::Array());
  aquascope::json::Value content = aquascope::json::Value::Object();
  content.Set("text", aquascope::json::Value::String("secret=abc in response"));
  response.Set("content", content);
  entry.Set("response", response);

  const aquascope::json::Value redacted =
      aquascope::exporting::RedactHarEntry(entry, config);
  Check(redacted.Find("request")
            ->Find("headers")
            ->array[0]
            .Find("value")
            ->AsString("") == "***",
        "redaction replaces sensitive header");
  Check(redacted.Find("request")
            ->Find("postData")
            ->Find("text")
            ->AsString("") == "user=x&***",
        "redaction replaces request body literal");
  Check(redacted.Find("response")
            ->Find("content")
            ->Find("text")
            ->AsString("") == "*** in response",
        "redaction replaces response body literal");

  aquascope::json::Value certificate = aquascope::json::Value::Object();
  certificate.Set("privateKey",
                  aquascope::json::Value::String("-----BEGIN PRIVATE KEY-----"));
  const std::string cert_path = g_root + "/cert.json";
  std::string error;
  Check(aquascope::exporting::ExportCertificateJson(certificate, cert_path,
                                                   &error),
        "certificate export succeeds");
  const std::string content_text = ReadFile(cert_path);
  Check(content_text.find("PRIVATE KEY") != std::string::npos,
        "certificate export bypasses redaction");
  Check(content_text.find("***") == std::string::npos,
        "certificate export does not redact");
}

void AddRecord(aquascope::capture::BodyStore* store,
               aquascope::query::CaptureIndex* index, uint64_t record_id,
               const std::string& request_body,
               const std::string& response_body,
               const std::string& url = "") {
  aquascope::query::RecordSummary summary;
  summary.record_id = record_id;
  summary.method = "POST";
  summary.url = url.empty()
                    ? "https://example.test/record/" + std::to_string(record_id)
                    : url;
  summary.status = 200;
  summary.protocol = "HTTP/1.1";
  summary.started_ms = 1700000000000 + static_cast<int64_t>(record_id);
  store->Create(record_id, 0, 0, &summary.request_body_id);
  store->Create(record_id, 1, 0, &summary.response_body_id);
  store->Append(summary.request_body_id,
                reinterpret_cast<const uint8_t*>(request_body.data()),
                request_body.size(), true);
  store->Flush(summary.request_body_id);
  store->Append(summary.response_body_id,
                reinterpret_cast<const uint8_t*>(response_body.data()),
                response_body.size(), true);
  store->Flush(summary.response_body_id);
  summary.request_bytes = request_body.size();
  summary.response_bytes = response_body.size();
  summary.request_headers = {{"Authorization", "Bearer zip-secret"},
                             {"X-Keep", "visible"}};
  index->Add(summary);
}

void TestHarZipBundle() {
  ResetRoot();
  aquascope::capture::BodyStore store(g_root + "/bodies", 1024 * 1024);
  aquascope::query::CaptureIndex index(&store);
  AddRecord(&store, &index, 7, "zip-request-payload", "zip-response-payload",
            "https://zip-user:zip-pass@example.test/api");

  const std::string target = g_root + "/selected.zip";
  uint64_t last_total = 0;
  uint64_t last_processed = 0;
  const auto report = aquascope::exporting::ExportHarZip(
      &index, &store, {7}, target, nullptr,
      [&](uint64_t processed, uint64_t total) {
        last_processed = processed;
        last_total = total;
      });
  Check(report.ok(), "selected zip export succeeds");
  Check(last_total == 2 && last_processed == 2,
        "zip progress reports both record steps");

  const std::string bundle = ReadFile(target);
  const auto names = ZipNames(bundle);
  Check(names.size() == 4, "zip bundle entry count");
  Check(names[0] == "bodies/7-request.bin" &&
            names[1] == "bodies/7-response.bin" &&
            names[2] == "capture.har" && names[3] == "manifest.json",
        "zip bundle entry names");
  Check(bundle.find("zip-secret") == std::string::npos,
        "zip HAR redacts authorization");
  Check(bundle.find("zip-user:zip-pass") == std::string::npos,
        "zip HAR redacts URL userinfo");
  Check(bundle.find("\"_aquascopeBodyFile\":\"bodies/7-response.bin\"") !=
            std::string::npos,
        "zip HAR references the stored response body");
  Check(bundle.find("zip-response-payload") != std::string::npos,
        "zip stores the raw response body");
  Check(bundle.find("\"har\":\"capture.har\"") != std::string::npos,
        "zip manifest points at the HAR");

  const std::string missing = g_root + "/missing.zip";
  Check(!aquascope::exporting::ExportHarZip(&index, &store, {999}, missing).ok(),
        "unknown record fails the zip export");
  Check(!std::filesystem::exists(missing),
        "failed zip export removes the partial file");
  Check(!aquascope::exporting::ExportHarZip(&index, &store, {}, missing).ok(),
        "empty selection fails the zip export");
}

void TestZipQueueLifecycle() {
  ResetRoot();
  aquascope::capture::BodyStore store(g_root + "/queue-bodies", 1024 * 1024);
  aquascope::query::CaptureIndex index(&store);
  AddRecord(&store, &index, 1, "queued-request", "queued-response");
  AddRecord(&store, &index, 2, "second-request", "second-response");

  aquascope::exporting::ZipExportQueue queue(&index, &store);
  Check(queue.Submit({}, g_root + "/ignored.zip") == 0,
        "queue rejects an empty selection");
  const std::string target = g_root + "/queued.zip";
  const uint64_t job_id = queue.Submit({1, 2}, target);
  Check(job_id != 0, "queue accepts a selection");

  aquascope::exporting::JobSnapshot snapshot;
  Check(queue.Snapshot(job_id, &snapshot), "queued job is visible");
  const auto deadline =
      std::chrono::steady_clock::now() + std::chrono::seconds(10);
  while (snapshot.state == aquascope::exporting::JobState::kRunning &&
         std::chrono::steady_clock::now() < deadline) {
    std::this_thread::sleep_for(std::chrono::milliseconds(5));
    queue.Snapshot(job_id, &snapshot);
  }
  Check(snapshot.state == aquascope::exporting::JobState::kCompleted,
        "queued job completes");
  Check(snapshot.progress >= 1.0, "queued job reaches full progress");
  Check(snapshot.result_path == target && std::filesystem::exists(target),
        "queued job reports its file");
  Check(queue.Release(job_id), "finished job releases");
  Check(!queue.Snapshot(job_id, &snapshot), "released job is gone");
  queue.Stop();
}

void TestExportFormats() {
  ResetRoot();
  const std::string path = g_root + "/formats.zip";
  aquascope::exporting::ZipWriter writer(path);
  std::string error;
  writer.Open(&error);
  const std::string content = "{\"sample\":true}";
  Check(writer.AddEntry("request.har", content, nullptr, &error),
        "export request format");
  Check(writer.AddEntry("response.body", content, nullptr, &error),
        "export response format");
  Check(writer.AddEntry("combined.txt", content, nullptr, &error),
        "export combined format");
  Check(writer.AddEntry("frame.json", content, nullptr, &error),
        "export frame format");
  Check(writer.AddEntry("media.bin", content, nullptr, &error),
        "export media format");
  Check(writer.AddEntry("body.bin", content, nullptr, &error),
        "export body format");
  Check(writer.Close(&error), "export formats zip closes");
  const auto names = ZipNames(ReadFile(path));
  Check(names.size() == 6, "export formats entry count");
  Check(names[0] == "request.har" && names[5] == "body.bin",
        "export formats entry names");
}

}  // namespace

int main() {
  g_root = (std::filesystem::temp_directory_path() / "aquascope_export_service")
               .string();
  ResetRoot();
  TestZipFormats();
  TestZipCancelCleansUp();
  TestExportFormats();
  TestHarZipBundle();
  TestZipQueueLifecycle();
  TestJobLifecycle();
  TestRedaction();
  std::error_code error;
  std::filesystem::remove_all(g_root, error);
  if (g_failures != 0) {
    std::fprintf(stderr, "%d export service check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Export service checks passed\n");
  return 0;
}