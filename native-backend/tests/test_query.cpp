#include "body_store.h"
#include "capture_index.h"
#include "event_bridge.h"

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

using aquascope::capture::BodyStore;
using aquascope::query::CaptureIndex;
using aquascope::query::QueryPage;
using aquascope::query::QueryStatus;
using aquascope::query::RecordSummary;

RecordSummary MakeSummary(uint64_t id, uint64_t request_body = 0,
                          uint64_t response_body = 0) {
  RecordSummary summary;
  summary.record_id = id;
  summary.request_body_id = request_body;
  summary.response_body_id = response_body;
  summary.method = "GET";
  summary.url = "https://example.test/" + std::to_string(id);
  summary.status = 200;
  summary.request_bytes = 12;
  summary.response_bytes = 34;
  summary.epoch = 1;
  summary.sequence = static_cast<uint32_t>(id);
  summary.applied_version = 5;
  summary.started_ms = 1767225600000 + static_cast<int64_t>(id);
  return summary;
}

void TestSummaryWindow() {
  ResetRoot();
  CaptureIndex index;
  for (uint64_t id = 1; id <= 1000; ++id) {
    Check(index.Add(MakeSummary(id)) == QueryStatus::kOk, "add record");
  }
  QueryPage page;
  Check(index.Summary(0, &page) == QueryStatus::kOk, "summary page");
  Check(page.total == 1000, "summary total counts all records");
  Check(page.items.size() == 200, "summary window capped at 200");
  Check(page.has_more, "summary reports more data");
  Check(page.items.front().record_id == 1000, "summary newest first");
  Check(page.items.back().record_id == 801, "summary window tail");

  Check(index.Summary(10, &page) == QueryStatus::kOk &&
            page.items.size() == 10 && page.next_offset == 10,
        "summary limit respected");

  Check(index.Add(MakeSummary(1)) == QueryStatus::kDuplicate,
        "duplicate record id rejected");
}

void TestOutsideWindowQuery() {
  ResetRoot();
  CaptureIndex index;
  for (uint64_t id = 1; id <= 1000; ++id) {
    index.Add(MakeSummary(id));
  }
  RecordSummary summary;
  Check(index.Find(1, &summary) == QueryStatus::kOk &&
            summary.record_id == 1,
        "stable id outside summary window found");
  Check(index.Find(500, &summary) == QueryStatus::kOk, "middle id found");

  QueryPage page;
  Check(index.Query(900, 100, &page) == QueryStatus::kOk,
        "full query beyond summary window");
  Check(page.items.size() == 100, "query page size");
  Check(page.items.front().record_id == 100, "query page ordering");
  Check(!page.has_more, "query last page has no more");
  Check(index.Query(1001, 10, &page) == QueryStatus::kInvalidOffset,
        "invalid offset rejected");
}

void TestHeaderPaging() {
  ResetRoot();
  CaptureIndex index;
  for (uint64_t id = 1; id <= 40; ++id) {
    index.Add(MakeSummary(id));
  }
  QueryPage page;
  Check(index.Query(0, 0, &page) == QueryStatus::kOk, "default header page");
  Check(page.items.size() == 32, "header page defaults to 32");
  Check(page.next_offset == 32 && page.has_more, "header page cursor");
  Check(index.Query(32, 0, &page) == QueryStatus::kOk &&
            page.items.size() == 8 && !page.has_more,
        "header tail page");
}

void TestBodyAndFramePaging() {
  ResetRoot();
  BodyStore store(g_root + "/bodies", 1024 * 1024);
  CaptureIndex index(&store);
  uint64_t body_id = 0;
  store.Create(1, 0, 0, &body_id);
  std::string payload;
  for (int index_char = 0; index_char < 10000; ++index_char) {
    payload.push_back(static_cast<char>(index_char % 251));
  }
  store.Append(body_id, reinterpret_cast<const uint8_t*>(payload.data()),
               payload.size(), true);

  index.Add(MakeSummary(1, body_id, 0));
  std::string page;
  Check(index.BodyPage(1, 0, 0, 0, &page) == QueryStatus::kOk,
        "default body page");
  Check(page.size() == 4096, "body page defaults to 4096 bytes");
  Check(page == payload.substr(0, 4096), "body page bytes correct");

  Check(index.BodyPage(1, 0, 8192, 0, &page) == QueryStatus::kOk,
        "later body page");
  Check(page.size() == 1808 && page == payload.substr(8192),
        "tail body page bytes correct");
  Check(index.BodyPage(1, 0, 10001, 10, &page) == QueryStatus::kInvalidOffset,
        "body offset beyond length rejected");
  Check(index.BodyPage(1, 0, 0, 4 * 1024 * 1024 + 1, &page) ==
            QueryStatus::kInvalidOffset,
        "oversized body page rejected");

  for (int frame = 0; frame < 201; ++frame) {
    Check(index.AppendFrame(1, "frame-" + std::to_string(frame)) ==
              QueryStatus::kOk,
          "append frame");
  }
  std::vector<std::string> frames;
  Check(index.FramePage(1, 0, 0, &frames) == QueryStatus::kOk &&
            frames.size() == 50 && frames.front() == "frame-0",
        "frame page defaults to 50");
  Check(index.FramePage(1, 200, 0, &frames) == QueryStatus::kOk &&
            frames.size() == 1 && frames.front() == "frame-200",
        "frame tail page");
  Check(index.FramePage(1, 201, 0, &frames) == QueryStatus::kInvalidOffset,
        "frame offset beyond count rejected");
}

void TestRelease() {
  ResetRoot();
  CaptureIndex index;
  index.Add(MakeSummary(7));
  Check(index.Release(7) == QueryStatus::kOk, "release record");
  RecordSummary summary;
  Check(index.Find(7, &summary) == QueryStatus::kReleased,
        "released record reports missing");
  std::vector<std::string> frames;
  Check(index.FramePage(7, 0, 0, &frames) == QueryStatus::kReleased,
        "released frames report missing");
  Check(index.Release(999) == QueryStatus::kNotFound,
        "releasing unknown record reports not found");
}

void TestEventGapRebuild() {
  ResetRoot();
  CaptureIndex index;
  for (uint64_t id = 1; id <= 300; ++id) {
    index.Add(MakeSummary(id));
  }
  int gaps = 0;
  aquascope::binding::BridgeLimits limits;
  limits.max_items = 200;
  limits.max_bytes = 4 * 1024 * 1024;
  aquascope::binding::EventBridge bridge(limits, [&gaps](const auto&) { ++gaps; });

  for (uint64_t id = 1; id <= 300; ++id) {
    const auto event = index.SnapshotEvent(id);
    Check(!event.payload.empty(), "snapshot event carries payload");
    bridge.Push(event);
  }
  Check(gaps > 0 || bridge.Stats().dropped > 0,
        "slow consumer produces gap for summary events");

  QueryPage page;
  Check(index.Summary(0, &page) == QueryStatus::kOk && page.total == 300,
        "snapshot rebuild uses authoritative total after gap");
  Check(page.items.size() == 200, "rebuilt summary window still bounded");
  Check(bridge.Stats().items <= 200, "bridge stays bounded after gap");
}

}  // namespace

int main() {
  g_root = (std::filesystem::temp_directory_path() / "aquascope_query_probe").string();
  TestSummaryWindow();
  TestOutsideWindowQuery();
  TestHeaderPaging();
  TestBodyAndFramePaging();
  TestRelease();
  TestEventGapRebuild();
  std::error_code error;
  std::filesystem::remove_all(g_root, error);
  if (g_failures != 0) {
    std::fprintf(stderr, "%d query check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Query index checks passed\n");
  return 0;
}