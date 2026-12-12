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
  std::string hashed;
  Check(aquascope::storage::ReadFileBytes(target, &hashed) &&
            report.sha256 == aquascope::crypto::Sha256Hex(hashed) &&
            report.bytes_written == hashed.size(),
        "incremental HAR hash and byte count match final content");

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

  auto tunnel = Summary(4, 200, 0, 0);
  tunnel.method = "CONNECT";
  tunnel.url = "tcp://h2c.test:8080";
  tunnel.protocol = "TCP tunnel";
  store.Create(4, 0, 0, &tunnel.request_body_id);
  store.Create(4, 1, 0, &tunnel.response_body_id);
  index.Add(tunnel);
  const std::string tunnel_target = g_root + "/tunnel.har";
  Check(aquascope::exporting::ExportHar(&index, &store, tunnel_target).ok(),
        "tunnel har export succeeds");
  std::string tunnel_text;
  Check(aquascope::storage::ReadFileBytes(tunnel_target, &tunnel_text),
        "tunnel har readable");
  Check(tunnel_text.find("\"_aquascopeOpaqueTunnel\":true") !=
            std::string::npos &&
        tunnel_text.find(
            "\"_aquascopeTunnelProtocol\":\"TCP tunnel\"") !=
            std::string::npos,
        "opaque tunnel is explicitly marked in HAR metadata");
}

void TestPagedHarOrderAndEmptyHash() {
  ResetRoot();
  aquascope::capture::BodyStore store(g_root + "/bodies", 1024 * 1024);
  aquascope::query::CaptureIndex index(&store);
  constexpr uint64_t kRecords = 257;
  for (uint64_t id = 1; id <= kRecords; ++id) {
    auto summary = Summary(id, 200, 0, 0);
    store.Create(id, 0, 0, &summary.request_body_id);
    store.Create(id, 1, 0, &summary.response_body_id);
    Check(index.Add(summary) == aquascope::query::QueryStatus::kOk,
          "paged HAR fixture add");
  }
  const std::string target = g_root + "/paged.har";
  const auto report = aquascope::exporting::ExportHar(&index, &store, target);
  Check(report.ok(), "large HAR export succeeds with fixed ID window");
  std::string content;
  Check(aquascope::storage::ReadFileBytes(target, &content),
        "paged HAR output readable");
  uint64_t expected = kRecords;
  std::size_t offset = 0;
  std::size_t rows = 0;
  while (offset < content.size()) {
    const std::size_t end = content.find('\n', offset);
    const std::string line = content.substr(
        offset, end == std::string::npos ? std::string::npos : end - offset);
    if (!line.empty()) {
      aquascope::json::Value entry;
      auto parsed = aquascope::json::Parse(line.substr(0, line.size() - 1), &entry);
      const auto* id_value = entry.Find("_id");
      Check(parsed.ok && id_value != nullptr && id_value->IsNumber() &&
                static_cast<uint64_t>(id_value->AsInt(0)) == expected,
            "large HAR preserves newest-first order and unique ids");
      --expected;
      ++rows;
    }
    if (end == std::string::npos) break;
    offset = end + 1;
  }
  Check(rows == kRecords && expected == 0,
        "large HAR emits every record once");
  Check(report.sha256 == aquascope::crypto::Sha256Hex(content),
        "paged HAR incremental hash equals whole-file hash");

  aquascope::query::CaptureIndex empty;
  const std::string empty_target = g_root + "/empty.har";
  const auto empty_report = aquascope::exporting::ExportHar(&empty, nullptr, empty_target);
  Check(empty_report.ok() && empty_report.bytes_written == 0 &&
            empty_report.sha256 == aquascope::crypto::Sha256Hex(""),
        "empty HAR retains empty-content SHA-256");
  aquascope::exporting::CancelToken cancelled;
  cancelled.Cancel();
  const std::string cancelled_empty = g_root + "/cancelled-empty.har";
  const auto cancelled_report = aquascope::exporting::ExportHar(
      &empty, nullptr, cancelled_empty, &cancelled);
  Check(cancelled_report.status == aquascope::exporting::ExportStatus::kCancelled &&
            !std::filesystem::exists(cancelled_empty),
        "pre-cancelled empty HAR removes its empty output file");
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
  TestPagedHarOrderAndEmptyHash();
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