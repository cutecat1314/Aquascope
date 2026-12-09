#include "breakpoint.h"

#include <atomic>
#include <cstdio>
#include <filesystem>
#include <string>
#include <thread>

namespace {

int g_failures = 0;
std::string g_root;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

using aquascope::interceptors::BodyEdit;
using aquascope::interceptors::BodyEditKind;
using aquascope::interceptors::BreakpointQueue;
using aquascope::interceptors::Decision;
using aquascope::interceptors::DecisionKind;
using aquascope::interceptors::PauseEntry;
using aquascope::interceptors::PauseKey;
using aquascope::interceptors::PausePhase;
using aquascope::interceptors::PauseStatus;

PauseKey Key(uint64_t request_id, PausePhase phase, uint32_t pause_id = 1) {
  PauseKey key;
  key.request_id = request_id;
  key.phase = phase;
  key.epoch = 1;
  key.pause_id = pause_id;
  return key;
}

PauseEntry Entry(const PauseKey& key, const std::string& body,
                 const std::string& encoding) {
  PauseEntry entry;
  entry.key = key;
  entry.request_head = "GET / HTTP/1.1\r\nHost: a.test\r\n\r\n";
  entry.response_head = "HTTP/1.1 200 OK\r\n\r\n";
  entry.original_body = body;
  entry.content_encoding = encoding;
  return entry;
}

void TestRawBodyAndPhases() {
  BreakpointQueue queue;
  const std::string gzip_body = "\x1f\x8b\x08\x00\x00\x00\x00\x00\xff\x01";
  const PauseKey request_key = Key(1, PausePhase::kRequest);
  const PauseKey response_key = Key(1, PausePhase::kResponse);
  Check(queue.Pause(Entry(request_key, gzip_body, "gzip")) == PauseStatus::kOk,
        "request pause enqueued");
  Check(queue.Pause(Entry(response_key, gzip_body, "gzip")) ==
            PauseStatus::kOk,
        "response pause enqueued");

  Decision decision;
  decision.kind = DecisionKind::kResume;
  decision.preserve_original_body = true;
  decision.body.kind = BodyEditKind::kOriginal;
  Check(queue.Decide(request_key, decision, nullptr) == PauseStatus::kOk,
        "request resume accepted");
  Decision waited;
  Check(queue.Wait(request_key, 100, &waited) == PauseStatus::kOk &&
            waited.preserve_original_body,
        "request decision delivered");

  PauseEntry inspected;
  Check(queue.Inspect(request_key, &inspected) == PauseStatus::kOk &&
            inspected.original_body == gzip_body &&
            inspected.content_encoding == "gzip",
        "original gzip bytes and encoding preserved");
}

void TestEdits() {
  BreakpointQueue queue;
  const PauseKey key = Key(2, PausePhase::kResponse);

  queue.Pause(Entry(key, "old", "gzip"));
  Decision decision;
  decision.kind = DecisionKind::kResume;
  decision.method = "POST";
  decision.uri = "/edited";
  decision.protocol = "HTTP/2";
  decision.status = 201;
  decision.reason = "Created";
  decision.headers = {{"X-Test", "one"}, {"X-Test", "two"}};
  decision.body.kind = BodyEditKind::kText;
  decision.body.value = "new-body";

  Check(queue.Decide(key, decision, nullptr) == PauseStatus::kOk,
        "edited decision accepted");
  Decision out;
  queue.Wait(key, 100, &out);
  Check(out.method == "POST" && out.uri == "/edited" && out.status == 201 &&
            out.reason == "Created" && out.headers.size() == 2 &&
            out.body.value == "new-body",
        "edited fields delivered");

  const PauseKey bad = Key(3, PausePhase::kRequest);

  queue.Pause(Entry(bad, "body", ""));
  Decision invalid;
  invalid.kind = DecisionKind::kResume;
  invalid.status = 999;

  Check(queue.Decide(bad, invalid, nullptr) == PauseStatus::kInvalidEdit,
        "invalid status rejected");
  invalid.status = 200;
  invalid.body.kind = BodyEditKind::kBase64;
  invalid.body.value = "***";

  Check(queue.Decide(bad, invalid, nullptr) == PauseStatus::kInvalidEdit,
        "invalid base64 rejected");
}

void TestDrop() {
  BreakpointQueue queue;
  const PauseKey key = Key(4, PausePhase::kRequest);
  queue.Pause(Entry(key, "", ""));
  Decision decision;
  decision.kind = DecisionKind::kDrop;
  Check(queue.Decide(key, decision, nullptr) == PauseStatus::kOk, "drop accepted");
  Decision out;
  Check(queue.Wait(key, 100, &out) == PauseStatus::kOk &&
            out.kind == DecisionKind::kDrop,
        "drop delivered without upstream");
}

void TestTimeoutAndDuplicates() {
  BreakpointQueue queue(200, 4 * 1024 * 1024, 50);
  const PauseKey key = Key(5, PausePhase::kRequest);
  queue.Pause(Entry(key, "body", ""));
  Decision first;
  first.kind = DecisionKind::kResume;
  Check(queue.Decide(key, first, nullptr) == PauseStatus::kOk, "first decision");
  Check(queue.Decide(key, first, nullptr) == PauseStatus::kAlreadyDecided,
        "duplicate decision rejected");

  const PauseKey slow = Key(6, PausePhase::kRequest);
  queue.Pause(Entry(slow, "body", ""));
  Decision out;
  Check(queue.Wait(slow, 10, &out) == PauseStatus::kExpired &&
            out.kind == DecisionKind::kTimeout,
        "wait timeout expires pause");
  Check(queue.Decide(slow, first, nullptr) == PauseStatus::kExpired,
        "late decision reports expired");

  const PauseKey missing = Key(999, PausePhase::kRequest);
  Check(queue.Decide(missing, first, nullptr) == PauseStatus::kNotFound,
        "unknown pause reports not found");
}

void TestQueueLimitsAndToggle() {
  BreakpointQueue queue(1, 1024 * 1024, 5000);
  Check(queue.Pause(Entry(Key(7, PausePhase::kRequest), "one", "")) ==
            PauseStatus::kOk,
        "first pause accepted");
  Check(queue.Pause(Entry(Key(8, PausePhase::kRequest), "two", "")) ==
            PauseStatus::kQueueFull,
        "queue limit enforced");
  queue.SetEnabled(false);
  Check(queue.Pause(Entry(Key(9, PausePhase::kRequest), "three", "")) ==
            PauseStatus::kDisabled,
        "disabled queue rejects new pauses");
  Check(queue.Count() == 1, "disabled queue keeps existing entries");
  queue.StopCapture();
  Check(queue.Count() == 0 && queue.Bytes() == 0, "stop clears queue");
}

void TestFileRefAndPreserveGuard() {
  BreakpointQueue queue;
  const std::string file_path = g_root + "/body.bin";
  std::FILE* file = std::fopen(file_path.c_str(), "wb");
  if (file != nullptr) {
    std::fwrite("file-body", 1, 9, file);
    std::fclose(file);
  }
  const PauseKey key = Key(10, PausePhase::kResponse);
  queue.Pause(Entry(key, "original", ""));
  Decision decision;
  decision.kind = DecisionKind::kResume;
  decision.body.kind = BodyEditKind::kFileRef;
  decision.body.value = file_path;
  decision.preserve_original_body = true;
  Check(queue.Decide(key, decision, nullptr) == PauseStatus::kInvalidEdit,
        "preserve without original encoding rejected");

  decision.preserve_original_body = false;
  Check(queue.Decide(key, decision, nullptr) == PauseStatus::kOk,
        "file ref accepted without embedding body");

  const PauseKey bad = Key(11, PausePhase::kResponse);
  queue.Pause(Entry(bad, "original", ""));
  decision.body.value = g_root + "/missing.bin";
  Check(queue.Decide(bad, decision, nullptr) == PauseStatus::kInvalidEdit,
        "missing file ref rejected");
}

void TestStopReleasesWaiters() {
  BreakpointQueue queue;
  const PauseKey key = Key(12, PausePhase::kRequest);
  queue.Pause(Entry(key, "body", ""));
  std::atomic<bool> stopped{false};
  std::thread waiter([&queue, &key, &stopped] {
    Decision out;
    const PauseStatus status = queue.Wait(key, 2000, &out);
    stopped = status == PauseStatus::kStopped ||
              status == PauseStatus::kNotFound;
  });
  std::this_thread::sleep_for(std::chrono::milliseconds(20));
  queue.StopCapture();
  waiter.join();
  Check(stopped.load(), "stop releases waiting connection");
}

}  // namespace

int main() {
  g_root = (std::filesystem::temp_directory_path() / "aquascope_breakpoint").string();
  std::error_code error;
  std::filesystem::remove_all(g_root, error);
  std::filesystem::create_directories(g_root, error);

  TestRawBodyAndPhases();

  TestEdits();

  TestDrop();

  TestTimeoutAndDuplicates();

  TestQueueLimitsAndToggle();

  TestFileRefAndPreserveGuard();

  TestStopReleasesWaiters();

  std::filesystem::remove_all(g_root, error);
  if (g_failures != 0) {
    std::fprintf(stderr, "%d breakpoint check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Breakpoint checks passed\n");
  return 0;
}