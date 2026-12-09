#include "favorites.h"

#include <chrono>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <regex>
#include <sstream>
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

aquascope::json::Value Frame(int64_t time_ms, std::size_t payload_bytes) {
  aquascope::json::Value frame = aquascope::json::Value::Object();
  frame.Set("fin", aquascope::json::Value::Bool(true));
  frame.Set("opcode", aquascope::json::Value::Integer(1));
  frame.Set("time", aquascope::json::Value::Integer(time_ms));
  const std::size_t encoded_length = (payload_bytes + 2) / 3 * 4;
  frame.Set("payloadData",
            aquascope::json::Value::String(std::string(encoded_length, 'A')));
  return frame;
}

aquascope::capture::FavoriteRecord Record(const std::string& id,
                                         const std::string& name,
                                         const std::string& body) {
  aquascope::capture::FavoriteRecord record;
  record.name = name;
  record.request_id = id;
  record.request = aquascope::json::Value::Object();
  record.request.Set("_id", aquascope::json::Value::String(id));
  record.request.Set("uri", aquascope::json::Value::String("https://fav.test/"));
  record.request.Set("body", aquascope::json::Value::String(body));
  record.request.Set("messages", aquascope::json::Value::Array());
  record.response = aquascope::json::Value::Object();
  record.response.Set("status", aquascope::json::Value::Integer(200));
  record.response.Set("messages", aquascope::json::Value::Array());
  record.has_response = true;
  return record;
}

void TestDedupAndUpdate() {
  aquascope::capture::FavoriteStore store;
  aquascope::capture::FavoriteRecord first = Record("a", "first", "one");
  const aquascope::capture::FavoriteAddResult inserted = store.Add(first);
  Check(inserted.ok && inserted.inserted, "favorite inserts");
  Check(store.Size() == 1, "favorite size after insert");

  aquascope::capture::FavoriteRecord second = Record("a", "second", "two");
  const aquascope::capture::FavoriteAddResult updated = store.Add(second);
  Check(updated.ok && updated.updated, "favorite updates duplicate");
  Check(store.Size() == 1, "favorite does not append duplicate");
  aquascope::capture::FavoriteRecord found;
  Check(store.Find("a", &found), "favorite finds by id");
  Check(found.name == "second", "favorite name updates");
  Check(found.request.Find("body")->AsString("") == "two",
        "favorite body updates");

  aquascope::capture::FavoriteRecord third = Record("b", "b", "three");
  store.Add(third);
  Check(store.Size() == 2, "favorite new id appends");
  Check(store.items()[0].request_id == "b", "new favorite is first");
}

void TestIndependentCopy() {
  aquascope::capture::FavoriteStore store;
  aquascope::json::Value source = Record("c", "copy", "original").request;
  aquascope::capture::FavoriteRecord record;
  record.request_id = "c";
  record.name = "copy";
  record.request = source;
  record.has_response = false;
  store.Add(record);

  source.Set("body", aquascope::json::Value::String("mutated"));
  source.Set("uri", aquascope::json::Value::String("https://changed.test/"));
  aquascope::capture::FavoriteRecord found;
  Check(store.Find("c", &found), "favorite copy exists");
  Check(found.request.Find("body")->AsString("") == "original",
        "favorite keeps independent body");
  Check(found.request.Find("uri")->AsString("") == "https://fav.test/",
        "favorite keeps independent uri");

  store.Remove("c");
  Check(!store.Find("c", &found), "source removal does not affect store");
}

void TestTrimBoundaries() {
  aquascope::capture::FavoriteStore store;
  aquascope::capture::FavoriteRecord large = Record("large", "large", "body");
  for (int index = 0; index < 201; ++index) {
    aquascope::capture::FavoriteFrame frame;
    frame.json = Frame(1000 + index, 6000);
    frame.time_ms = 1000 + index;
    frame.payload_bytes = 6000;
    frame.request_side = true;
    large.request_frames.push_back(frame);
  }
  const aquascope::capture::FavoriteAddResult added = store.Add(large);
  Check(added.trimmed, "large favorite is trimmed");
  Check(added.truncated_frames == 27, "trim removes 27 frames");
  Check(added.truncated_bytes == 27 * 6000, "trim removes 162000 bytes");
  const aquascope::capture::FavoriteRecord& kept = store.items().front();
  Check(kept.request_frames.size() == 174, "trim keeps 174 frames");
  Check(kept.request_frames.back().time_ms == 1200,
        "trim keeps newest frame");
  const std::string summary =
      aquascope::capture::FavoriteStore::TruncationSummary(kept);
  Check(summary.find("\"truncatedFrames\":27") != std::string::npos,
        "trim summary exposes frames");
  Check(summary.find("\"truncatedBytes\":162000") != std::string::npos,
        "trim summary exposes bytes");

  aquascope::capture::FavoriteRecord small = Record("small", "small", "body");
  for (int index = 0; index < 100; ++index) {
    aquascope::capture::FavoriteFrame frame;
    frame.json = Frame(index, 1000);
    frame.time_ms = index;
    frame.payload_bytes = 1000;
    frame.request_side = true;
    small.request_frames.push_back(frame);
  }
  const aquascope::capture::FavoriteAddResult small_added = store.Add(small);
  Check(!small_added.trimmed, "small favorite stays untouched");
  Check(small_added.truncated_frames == 0, "small favorite reports no trim");
}

void TestImportMerge() {
  aquascope::capture::FavoriteStore store;
  store.Add(Record("one", "one", "1"));
  store.Add(Record("two", "two", "2"));
  aquascope::json::Value imported = aquascope::json::Value::Array();
  imported.Push(Record("two", "dup", "dup").ToJson());
  imported.Push(Record("three", "three", "3").ToJson());
  imported.Push(Record("four", "four", "4").ToJson());
  imported.Push(aquascope::json::Value::String("invalid"));

  const aquascope::capture::FavoriteImportReport report = store.Import(imported);
  Check(report.ok, "favorite import ok");
  Check(report.imported == 2, "favorite import count");
  Check(report.skipped == 1, "favorite import skips duplicate");
  Check(report.invalid == 1, "favorite import rejects invalid");
  Check(store.Size() == 4, "favorite import merges");
  Check(store.items()[0].request_id == "three", "imported kept in order");
  Check(store.items()[1].request_id == "four", "imported second in order");
  Check(store.items()[2].request_id == "two", "existing follows imported");

  aquascope::json::Value not_array = aquascope::json::Value::Object();
  Check(!store.Import(not_array).ok, "favorite import rejects non-array");
}

void TestBatchAndNaming() {
  aquascope::capture::FavoriteStore store;
  std::vector<aquascope::capture::FavoriteRecord> records;
  records.push_back(Record("x", "x", "x"));
  records.push_back(Record("", "missing", "missing"));
  records.push_back(Record("y", "y", "y"));
  const aquascope::capture::BatchResult added = store.BatchAdd(records);
  Check(added.succeeded == 2 && added.failed == 1, "batch add counts");
  Check(added.items.size() == 3, "batch add item results");
  Check(!added.items[1].ok && added.items[1].error == "missing_request_id",
        "batch add per-item error");
  Check(store.Size() == 2, "batch add applied");

  const aquascope::capture::BatchResult removed =
      store.BatchRemove({"x", "missing", "y"});
  Check(removed.succeeded == 2 && removed.failed == 1, "batch remove counts");
  Check(!removed.items[1].ok && removed.items[1].error == "not_found",
        "batch remove per-item error");
  Check(store.Size() == 0, "batch remove applied");

  const std::string name = aquascope::capture::FavoriteStore::DefaultName(
      1767225600000LL);
  Check(std::regex_match(name, std::regex("[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}")),
        "default favorite name format");
}

void TestJsonRoundTrip() {
  aquascope::capture::FavoriteRecord record = Record("rt", "round", "body");
  aquascope::capture::FavoriteFrame frame;
  frame.json = Frame(5, 3);
  frame.time_ms = 5;
  frame.payload_bytes = 3;
  frame.request_side = true;
  record.request_frames.push_back(frame);
  const aquascope::json::Value document = record.ToJson();
  const aquascope::capture::FavoriteRecord parsed =
      aquascope::capture::FavoriteRecord::FromJson(document);
  Check(parsed.request_id == "rt", "favorite json id round-trips");
  Check(parsed.name == "round", "favorite json name round-trips");
  Check(parsed.request_frames.size() == 1, "favorite json frames round-trip");
  Check(parsed.request.Find("messages")->array.size() == 1,
        "favorite json writes messages");
}

std::string ReadText(const std::string& path) {
  std::ifstream stream(path, std::ios::binary);
  std::ostringstream buffer;
  buffer << stream.rdbuf();
  return buffer.str();
}

std::string TempFile() {
  const auto stamp = std::chrono::steady_clock::now().time_since_epoch().count();
  return (std::filesystem::temp_directory_path() /
          ("aquascope_favorites_" + std::to_string(stamp) + ".json"))
      .string();
}

void TestSaveLoad() {
  const std::string path = TempFile();
  aquascope::capture::FavoriteStore store;
  store.Add(Record("persist", "persist", "body"));
  std::string error;
  Check(store.Save(path, &error), "favorites save");
  const std::string text = ReadText(path);
  Check(text.find("\"_id\":\"persist\"") != std::string::npos,
        "favorites file is legacy-readable");
  Check(text.find("\"messages\"") != std::string::npos,
        "favorites file writes messages");

  aquascope::capture::FavoriteStore loaded;
  Check(loaded.Load(path, &error), "favorites load");
  Check(loaded.Size() == 1, "favorites load count");
  aquascope::capture::FavoriteRecord found;
  Check(loaded.Find("persist", &found), "favorites load id");
  Check(found.name == "persist", "favorites load name");

  std::ofstream corrupt(path, std::ios::binary | std::ios::trunc);
  corrupt << "{broken";
  corrupt.close();
  aquascope::capture::FavoriteStore broken;
  Check(!broken.Load(path, &error), "favorites corrupt reported");
  Check(error == "favorites_corrupt", "favorites corrupt error");
  Check(ReadText(path) == "{broken", "favorites corrupt file preserved");

  std::ofstream empty(path, std::ios::binary | std::ios::trunc);
  empty.close();
  aquascope::capture::FavoriteStore blank;
  Check(blank.Load(path, &error), "favorites empty file loads");
  Check(blank.Size() == 0, "favorites empty file count");
  std::error_code code;
  std::filesystem::remove(path, code);
}

}  // namespace

int main() {
  TestDedupAndUpdate();
  TestIndependentCopy();
  TestTrimBoundaries();
  TestImportMerge();
  TestBatchAndNaming();
  TestJsonRoundTrip();
  TestSaveLoad();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d favorite check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Favorite store checks passed\n");
  return 0;
}