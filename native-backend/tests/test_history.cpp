#include "materialize.h"
#include "json_value.h"

#include <chrono>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <string>
#include <vector>

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

std::string TempRoot() {
  const auto stamp = std::chrono::steady_clock::now().time_since_epoch().count();
  const std::filesystem::path root =
      std::filesystem::temp_directory_path() /
      ("aquascope_history_" + std::to_string(stamp));
  std::filesystem::create_directories(root);
  return root.string();
}

std::string ReadFile(const std::string& path) {
  std::ifstream stream(path, std::ios::binary);
  std::ostringstream buffer;
  buffer << stream.rdbuf();
  return buffer.str();
}

void WriteFile(const std::string& path, const std::string& content) {
  std::ofstream stream(path, std::ios::binary | std::ios::trunc);
  stream << content;
}

std::string HarLine(const std::string& id, const std::string& url) {
  return "{\"startedDateTime\":\"2026-01-01T00:00:00.000Z\",\"time\":1,"
         "\"pageref\":\"Aquascope\",\"_id\":\"" +
         id + "\",\"request\":{\"method\":\"GET\",\"url\":\"" + url +
         "\",\"httpVersion\":\"HTTP/1.1\",\"headers\":[]},"
         "\"response\":{\"status\":200,\"statusText\":\"OK\"}}";
}

std::string EscapeJsonString(const std::string& input) {
  std::string output;
  output.reserve(input.size());
  for (const char ch : input) {
    if (ch == '\\' || ch == '"') {
      output.push_back('\\');
    }
    output.push_back(ch);
  }
  return output;
}

void TestLegacyRoundTrip(const std::string& root) {
  aquascope::capture::HistoryCoordinator coordinator(
      root, (std::filesystem::path(root) / "history").string());
  const std::string archive = (std::filesystem::path(root) / "history" /
                               "1710000000000.txt")
                                  .string();
  std::filesystem::create_directories(
      std::filesystem::path(archive).parent_path());
  WriteFile(archive, HarLine("a", "https://one.test/") + ",\r\n\n" +
                         HarLine("b", "https://two.test/") + ",\n" +
                         "\"partial");
  const aquascope::capture::ArchiveReadReport report =
      coordinator.ReadArchive(archive);
  Check(report.ok(), "legacy archive reads");
  Check(report.lines.size() == 2, "legacy lines with trailing comma/crlf");
  Check(report.skipped == 1, "unterminated tail is skipped");

  WriteFile((std::filesystem::path(root) / "histories.json").string(),
            "[{\"name\":\"session\",\"path\":\"" + EscapeJsonString(archive) +
                "\",\"requestLength\":2,\"fileSize\":123,"
                "\"createTime\":1710000000000}]");
  aquascope::capture::HistoryIndex index;
  std::string error;
  Check(coordinator.LoadIndex(&index, &error), "legacy index loads");
  Check(index.entries.size() == 1, "legacy index entry count");
  Check(index.entries[0].name == "session", "legacy index name");
  Check(index.entries[0].request_length == 2, "legacy index length");
  Check(index.entries[0].file_size == 123, "legacy index size");
  Check(index.entries[0].create_time_ms == 1710000000000LL,
        "legacy index createTime");

  WriteFile((std::filesystem::path(root) / "histories.json").string(),
            "{not an array");
  Check(!coordinator.LoadIndex(&index, &error), "corrupt index is reported");
  Check(error == "index_corrupt" || error == "index_not_array",
        "corrupt index error code");
}

void TestZeroRetentionAndManualSave(const std::string& root) {
  aquascope::capture::HistoryCoordinator coordinator(
      root, (std::filesystem::path(root) / "history").string());
  aquascope::capture::HistoryIndex index;
  std::string error;
  coordinator.LoadIndex(&index, &error);

  aquascope::capture::HistoryEntry entry;
  Check(coordinator.Materialize("1710000000000.txt",
                                {HarLine("a", "https://one.test/")},
                                1710000000000LL, &entry, &error),
        "manual archive materializes");
  Check(entry.request_length == 1, "manual archive length");
  index.entries.push_back(entry);
  Check(coordinator.CommitIndex(&index, &error), "index commits");
  Check(index.generation != "1", "index generation advances");

  index.entries[0].create_time_ms = 1;
  std::vector<std::string> removed;
  Check(coordinator.ApplyRetention(0, 1767225600000LL, &index, &removed,
                                   &error) == 0,
        "historyCacheTime=0 never cleans");
  Check(index.entries.size() == 1, "zero retention keeps entry");
  Check(!coordinator.IsTombstoned(entry.path, nullptr),
        "zero retention keeps archive");

  Check(coordinator.ApplyRetention(30, 1767225600000LL, &index, &removed,
                                   &error) == 1,
        "positive retention removes overdue");
  Check(index.entries.empty(), "positive retention drops entry");
  Check(removed.size() == 1, "positive retention reports removal");
  Check(coordinator.IsTombstoned(entry.path, nullptr),
        "retention writes tombstone");
}

void TestMillionLineFirstScreen(const std::string& root) {
  const std::string archive =
      (std::filesystem::path(root) / "history" / "million.txt").string();
  std::filesystem::create_directories(
      std::filesystem::path(archive).parent_path());
  {
    std::ofstream stream(archive, std::ios::binary | std::ios::trunc);
    for (int index = 0; index < 1000000; ++index) {
      stream << "{\"_id\":\"" << index << "\"},\n";
    }
  }
  aquascope::capture::HistoryCoordinator coordinator(
      root, (std::filesystem::path(root) / "history").string());
  const auto started = std::chrono::steady_clock::now();
  const aquascope::capture::ArchiveReadReport page =
      coordinator.ReadArchivePage(archive, 999990, 5);
  const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
                           std::chrono::steady_clock::now() - started)
                           .count();
  Check(page.ok(), "million archive page reads");
  Check(page.lines.size() == 5, "million archive page window");
  Check(page.scanned_lines == 999996,
        "million archive scans only prefix");
  Check(page.lines.front().find("\"_id\":\"999990\"") != std::string::npos,
        "million archive locator content");
  Check(elapsed < 30000, "million archive page stays bounded");
}

void TestTruncateAndTombstone(const std::string& root) {
  aquascope::capture::HistoryCoordinator coordinator(
      root, (std::filesystem::path(root) / "history").string());
  std::string error;
  aquascope::capture::HistoryEntry entry;
  Check(coordinator.Materialize("empty.txt", {}, 1, &entry, &error),
        "empty archive materializes");
  Check(std::filesystem::file_size(entry.path) == 0, "empty archive is empty");
  Check(coordinator.AppendLine(entry.path, HarLine("a", "https://one.test/"),
                               &error),
        "append line");
  Check(coordinator.Truncate(entry.path, &error), "archive truncates");
  Check(std::filesystem::file_size(entry.path) == 0, "truncated archive empty");
  Check(coordinator.ReadArchive(entry.path).lines.empty(),
        "truncated archive reads empty");

  Check(coordinator.Remove(entry.path, 1767225600000LL, &error),
        "archive removes with tombstone");
  int64_t deleted = 0;
  Check(coordinator.IsTombstoned(entry.path, &deleted),
        "tombstone persists");
  Check(deleted == 1767225600000LL, "tombstone timestamp");
  Check(!coordinator.Materialize("empty.txt", {HarLine("b", "https://b.test/")},
                                 2, &entry, &error),
        "tombstone prevents revival");
  Check(error == "archive_tombstoned", "tombstone error code");
}

void TestJournalRecoveryAndGeneration(const std::string& root) {
  const std::string journal =
      (std::filesystem::path(root) / "journal" / "session.journal").string();
  std::string error;
  Check(aquascope::capture::HistoryCoordinator::JournalAppend(
            journal, HarLine("a", "https://one.test/"), &error),
        "journal appends");
  Check(aquascope::capture::HistoryCoordinator::JournalAppend(
            journal, HarLine("b", "https://two.test/"), &error),
        "journal appends second");
  {
    std::ofstream stream(journal, std::ios::binary | std::ios::app);
    stream << "12\t{\"broken\":";
  }
  std::vector<std::string> records;
  int truncated = 0;
  Check(aquascope::capture::HistoryCoordinator::JournalRecover(
            journal, &records, &truncated, &error),
        "journal recovers");
  Check(records.size() == 2, "journal keeps complete records");
  Check(truncated == 1, "journal reports truncated tail");

  aquascope::capture::HistoryCoordinator coordinator(
      root, (std::filesystem::path(root) / "history").string());
  aquascope::capture::HistoryIndex index;
  coordinator.LoadIndex(&index, &error);
  aquascope::capture::HistoryEntry entry;
  Check(coordinator.Materialize("gen.txt", records, 1, &entry, &error),
        "journal materializes");
  index.entries.push_back(entry);
  const std::string before = coordinator.CurrentGeneration();
  Check(coordinator.CommitIndex(&index, &error), "generation commit");
  const std::string after = coordinator.CurrentGeneration();
  Check(before != after, "generation advances");

  aquascope::capture::ArchiveLocator stale;
  stale.generation = before;
  stale.line_index = 0;
  std::string line;
  Check(coordinator.ResolveLocator(entry.path, stale, &line, &error) ==
            aquascope::capture::HistoryStatus::kStaleLocator,
        "stale locator rejected");
  aquascope::capture::ArchiveLocator fresh;
  fresh.generation = after;
  fresh.line_index = 1;
  Check(coordinator.ResolveLocator(entry.path, fresh, &line, &error) ==
            aquascope::capture::HistoryStatus::kOk,
        "fresh locator resolves");
  Check(line.find("\"_id\":\"b\"") != std::string::npos,
        "locator returns requested line");
}

void TestImport(const std::string& root) {
  const std::string har =
      "{\"log\":{\"entries\":[" + HarLine("x", "https://x.test/") + "," +
      HarLine("y", "https://y.test/") + "]}}";
  std::vector<std::string> lines;
  std::string error;
  Check(aquascope::capture::HistoryCoordinator::ImportHarDocument(har, &lines,
                                                                 &error),
        "HAR document imports");
  Check(lines.size() == 2, "HAR entries become lines");

  const std::string archive =
      (std::filesystem::path(root) / "history" / "old.txt").string();
  std::filesystem::create_directories(
      std::filesystem::path(archive).parent_path());
  WriteFile(archive, HarLine("p", "https://p.test/") + ",\n" +
                         HarLine("q", "https://q.test/") + ",\n");
  std::vector<std::string> imported;
  Check(aquascope::capture::HistoryCoordinator::ImportArchive(archive,
                                                             &imported, &error),
        "legacy archive imports");
  Check(imported.size() == 2, "legacy archive line count");
  Check(imported.back().find("\"_id\":\"q\"") != std::string::npos,
        "legacy archive content");
}

void TestDartFixture() {
  const std::string base = std::string(AQUASCOPE_SOURCE_DIR) +
                           "/test/fixtures/ohos_native_history_compat";
  const std::string fixture_root =
      (std::filesystem::path(base) / "inputs").string();
  aquascope::capture::HistoryCoordinator coordinator(
      fixture_root, (std::filesystem::path(fixture_root) / "history").string());
  const std::string expected_text =
      ReadFile((std::filesystem::path(base) / "expected" / "history.json")
                   .string());
  aquascope::json::Value expected;
  const aquascope::json::ParseResult parsed =
      aquascope::json::Parse(expected_text, &expected);
  Check(parsed.ok, "history fixture expected parses");
  if (!parsed.ok) {
    return;
  }

  aquascope::capture::HistoryIndex index;
  std::string error;
  Check(coordinator.LoadIndex(&index, &error), "history fixture index loads");
  const aquascope::json::Value* expected_items = expected.Find("items");
  Check(expected_items != nullptr && expected_items->IsArray(),
        "history fixture items");
  if (expected_items != nullptr && expected_items->IsArray()) {
    Check(index.entries.size() == expected_items->array.size(),
          "history fixture item count");
    for (std::size_t position = 0;
         position < index.entries.size() &&
         position < expected_items->array.size();
         ++position) {
      const aquascope::json::Value& want = expected_items->array[position];
      const aquascope::capture::HistoryEntry& item = index.entries[position];
      Check(item.name == want.Find("name")->AsString(""),
            "history fixture name");
      Check(item.path == want.Find("path")->AsString(""),
            "history fixture path");
      Check(item.request_length ==
                static_cast<uint64_t>(want.Find("requestLength")->AsInt(0)),
            "history fixture requestLength");
      Check(item.file_size == want.Find("fileSize")->AsInt(-1),
            "history fixture fileSize");
      Check(item.create_time_ms == want.Find("createTime")->AsInt(0),
            "history fixture createTime");
    }
  }

  const aquascope::capture::ArchiveReadReport archive = coordinator.ReadArchive(
      (std::filesystem::path(base) / "inputs" / "archive.txt").string());
  Check(archive.ok(), "history fixture archive reads");
  const aquascope::json::Value* expected_archive = expected.Find("archive");
  if (expected_archive != nullptr && expected_archive->IsObject()) {
    const aquascope::json::Value* ids = expected_archive->Find("ids");
    const aquascope::json::Value* methods = expected_archive->Find("methods");
    const aquascope::json::Value* statuses = expected_archive->Find("statuses");
    Check(ids != nullptr && archive.lines.size() == ids->array.size(),
          "history fixture archive count");
    for (std::size_t position = 0;
         position < archive.lines.size() && ids != nullptr &&
         position < ids->array.size();
         ++position) {
      aquascope::json::Value entry;
      const aquascope::json::ParseResult entry_parsed =
          aquascope::json::Parse(archive.lines[position], &entry);
      Check(entry_parsed.ok, "history archive line parses");
      const aquascope::json::Value* id = entry.Find("_id");
      Check(id != nullptr && id->AsString("") == ids->array[position].AsString(""),
            "history archive id matches legacy");
      const aquascope::json::Value* request = entry.Find("request");
      if (methods != nullptr && position < methods->array.size() &&
          request != nullptr) {
        const aquascope::json::Value* method = request->Find("method");
        Check(method != nullptr &&
                  method->AsString("") == methods->array[position].AsString(""),
              "history archive method matches legacy");
      }
      const aquascope::json::Value* response = entry.Find("response");
      if (statuses != nullptr && position < statuses->array.size() &&
          response != nullptr) {
        const aquascope::json::Value* status = response->Find("status");
        Check(status != nullptr &&
                  status->AsInt(-1) == statuses->array[position].AsInt(-1),
              "history archive status matches legacy");
      }
    }
  }
}

}  // namespace

int main() {
  const std::string root = TempRoot();
  TestLegacyRoundTrip(root);
  TestZeroRetentionAndManualSave(root);
  TestMillionLineFirstScreen(root);
  TestTruncateAndTombstone(root);
  TestJournalRecoveryAndGeneration(root);
  TestImport(root);
  TestDartFixture();
  std::error_code code;
  std::filesystem::remove_all(root, code);
  if (g_failures != 0) {
    std::fprintf(stderr, "%d history check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("History coordinator checks passed\n");
  return 0;
}