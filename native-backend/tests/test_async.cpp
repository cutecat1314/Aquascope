#include "environment_lifetime.h"
#include "event_bridge.h"
#include "aquascope_async.h"

#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

using aquascope::Encoding;
using aquascope::FitsMessageLimit;
using aquascope::kMessageLimitBytes;
using aquascope::binding::BridgeEvent;
using aquascope::binding::BridgeLimits;
using aquascope::binding::BridgeStats;
using aquascope::binding::CloseReport;
using aquascope::binding::Environment;
using aquascope::binding::EventBridge;
using aquascope::binding::EventKind;
using aquascope::binding::GapInfo;
using aquascope::binding::JobRunner;
using aquascope::binding::JobSnapshot;
using aquascope::binding::JobState;
using aquascope::binding::PushStatus;

BridgeEvent MakeEvent(EventKind kind, uint64_t request_id, std::string payload) {
  BridgeEvent event;
  event.epoch = 1;
  event.kind = kind;
  event.request_id = request_id;
  event.applied_version = 3;
  event.payload = std::move(payload);
  return event;
}

void TestEncodingLimit() {
  Check(kMessageLimitBytes == 4u * 1024u * 1024u, "message limit is 4 MiB");
  Check(FitsMessageLimit(kMessageLimitBytes, Encoding::kBinary),
        "binary at limit fits");
  Check(!FitsMessageLimit(kMessageLimitBytes + 1u, Encoding::kBinary),
        "binary over limit is rejected");
  Check(aquascope::EncodedSize(kMessageLimitBytes, Encoding::kBase64) >
            kMessageLimitBytes,
        "base64 expansion counted");
  const std::size_t raw_that_hits_limit = (kMessageLimitBytes / 4u) * 3u;
  Check(aquascope::EncodedSize(raw_that_hits_limit, Encoding::kBase64) ==
            kMessageLimitBytes,
        "base64 boundary encodes to exactly 4 MiB");
  Check(!FitsMessageLimit(raw_that_hits_limit + 1u, Encoding::kBase64),
        "one extra raw byte exceeds base64 limit");
  Check(FitsMessageLimit(1024u * 1024u, Encoding::kUtf8),
        "utf8 measured in transport bytes");
}

void TestSnapshotMerge() {
  BridgeLimits limits{10, 4096};
  EventBridge bridge(limits, nullptr);
  Check(bridge.Push(MakeEvent(EventKind::kSnapshot, 7, "aaa")) ==
            PushStatus::kAccepted,
        "first snapshot accepted");
  Check(bridge.Push(MakeEvent(EventKind::kSnapshot, 7, "bbbb")) ==
            PushStatus::kMerged,
        "second snapshot merged");
  BridgeStats stats = bridge.Stats();
  Check(stats.items == 1, "merged snapshot keeps one item");
  Check(stats.merged == 1, "merge counted");
  BridgeEvent out;
  Check(bridge.Pop(&out), "merged snapshot popped");
  Check(out.payload == "bbbb", "merged payload is newest");
  Check(out.sequence == 2, "merged snapshot keeps newest sequence");
  Check(!bridge.Pop(&out), "queue drained");
}

void TestNonMergeableBackpressure() {
  BridgeLimits limits{4, 4096};
  std::vector<GapInfo> gaps;
  EventBridge bridge(limits, [&gaps](const GapInfo& gap) { gaps.push_back(gap); });
  for (int i = 0; i < 4; ++i) {
    Check(bridge.Push(MakeEvent(EventKind::kCaptureState, 0, "s")) ==
              PushStatus::kAccepted,
          "state event accepted until budget");
  }
  Check(bridge.Push(MakeEvent(EventKind::kError, 0, "boom")) ==
            PushStatus::kRejectedOverBudget,
        "non-mergeable event is rejected instead of silently dropped");
  Check(gaps.size() == 1, "rejection records gap");
  BridgeStats stats = bridge.Stats();
  Check(stats.rejected == 1, "rejected counter");
  BridgeEvent out;
  Check(bridge.Pop(&out) && out.kind == EventKind::kCaptureState,
        "state events survive rejection");
}

void TestEvictSnapshotForState() {
  BridgeLimits limits{4, 4096};
  std::vector<GapInfo> gaps;
  EventBridge bridge(limits, [&gaps](const GapInfo& gap) { gaps.push_back(gap); });
  Check(bridge.Push(MakeEvent(EventKind::kSnapshot, 1, "snap")) ==
            PushStatus::kAccepted,
        "snapshot accepted");
  for (int i = 0; i < 3; ++i) {
    Check(bridge.Push(MakeEvent(EventKind::kCaptureState, 0, "s")) ==
              PushStatus::kAccepted,
          "state accepted");
  }
  Check(bridge.Push(MakeEvent(EventKind::kPaused, 0, "pause")) ==
            PushStatus::kAccepted,
        "state evicts stale snapshot rather than being dropped");
  Check(gaps.size() == 1, "eviction of snapshot records gap");
  Check(bridge.Stats().items == 4, "queue stays within item budget");
}

void TestSlowConsumerAndRebuild() {
  BridgeLimits limits{8, 1024};
  std::vector<GapInfo> gaps;
  EventBridge bridge(limits, [&gaps](const GapInfo& gap) { gaps.push_back(gap); });
  PushStatus last = PushStatus::kAccepted;
  for (uint64_t i = 1; i <= 6; ++i) {
    last = bridge.Push(MakeEvent(EventKind::kSnapshot, i, std::string(512, 'x')));
  }
  Check(last == PushStatus::kDropped || last == PushStatus::kAccepted,
        "snapshots either fit or are dropped with gap");
  Check(!gaps.empty(), "slow consumer produces gap notification");
  Check(bridge.Push(MakeEvent(EventKind::kSnapshot, 99, "fresh")) ==
            PushStatus::kAccepted,
        "snapshot rebuild after gap accepted");
  BridgeEvent out;
  Check(bridge.Pop(&out) && !out.payload.empty(), "rebuilt snapshot readable");
}

void TestStopAccepting() {
  BridgeLimits limits{10, 4096};
  EventBridge bridge(limits, nullptr);
  bridge.Push(MakeEvent(EventKind::kSnapshot, 1, "a"));
  bridge.StopAccepting();
  Check(bridge.Push(MakeEvent(EventKind::kSnapshot, 2, "b")) ==
            PushStatus::kClosed,
        "push after stop is closed");
  bridge.ReleaseQueued();
  Check(bridge.Stats().items == 0 && bridge.QueuedBytes() == 0,
        "release clears queued payloads");
}

void TestJobRunnerIdentity() {
  JobRunner runner;
  std::atomic<int> done{0};
  std::vector<uint64_t> ids;
  for (int i = 0; i < 100; ++i) {
    ids.push_back(runner.Submit("job", [&done](const std::string& input,
                                               const aquascope::binding::JobControl&) {
      if (input == "job") {
        done.fetch_add(1);
      }
      return 0;
    }, 0));
  }
  runner.Join();
  Check(done.load() == 100, "all jobs executed");
  for (uint64_t id : ids) {
    Check(runner.Status(id).state == JobState::kDone, "job done after join");
  }
}

void TestJobTimeout() {
  JobRunner runner;
  const uint64_t id = runner.Submit("slow", [](const std::string&,
                                               const aquascope::binding::JobControl&) {
    std::this_thread::sleep_for(std::chrono::milliseconds(40));
    return 0;
  }, 1);
  runner.Join();
  Check(runner.Status(id).state == JobState::kTimedOut,
        "deadline exceeded marks timeout");
}

void TestJobCancel() {
  JobRunner runner;
  const uint64_t first = runner.Submit("long", [](const std::string&,
                                                  const aquascope::binding::JobControl& control) {
    for (int i = 0; i < 200; ++i) {
      if (control.cancelled()) {
        return 0;
      }
      std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    return 0;
  }, 0);
  const uint64_t second = runner.Submit("pending", [](const std::string&,
                                                      const aquascope::binding::JobControl&) {
    return 0;
  }, 0);
  Check(runner.Cancel(second), "pending job cancelled");
  runner.Cancel(first);
  runner.Join();
  Check(runner.Status(second).state == JobState::kCancelled,
        "pending cancellation visible");
  Check(runner.Status(first).state == JobState::kCancelled,
        "running cancellation visible");
}

void TestEnvironmentInputCopy() {
  BridgeLimits limits{10, 4096};
  Environment env(limits, nullptr);
  char* buffer = new char[6];
  std::memcpy(buffer, "hello", 5);
  buffer[5] = '\0';
  std::atomic<bool> ok{false};
  uint64_t job_id = 0;
  const bool submitted = env.Submit(reinterpret_cast<const uint8_t*>(buffer), 5, 0,
                                    [&ok](const std::string& input,
                                          const aquascope::binding::JobControl&) {
    if (input == "hello") {
      ok.store(true);
    }
    return 0;
  }, &job_id);
  delete[] buffer;
  Check(submitted && job_id != 0, "submit returns job id");
  for (int i = 0; i < 200 && env.Job(job_id).state != JobState::kDone; ++i) {
    std::this_thread::sleep_for(std::chrono::milliseconds(5));
  }
  Check(ok.load(), "input copied before caller released buffer");
  Check(!env.Submit(nullptr, 4, 0, [](const std::string&,
                                      const aquascope::binding::JobControl&) {
    return 0;
  }, nullptr), "null buffer rejected");
}

void TestConcurrentClose() {
  BridgeLimits limits{10, 4096};
  Environment env(limits, nullptr);
  std::atomic<int> performed{0};
  std::atomic<int> already{0};
  std::vector<std::thread> threads;
  for (int i = 0; i < 8; ++i) {
    threads.emplace_back([&env, &performed, &already] {
      CloseReport report = env.Close();
      if (report.performed) {
        performed.fetch_add(1);
      }
      if (report.already_closed) {
        already.fetch_add(1);
      }
    });
  }
  for (auto& thread : threads) {
    thread.join();
  }
  Check(performed.load() == 1, "exactly one close performs teardown");
  Check(already.load() == 7, "other closes observe already_closed");
  Check(env.IsClosed(), "environment closed");
  Check(!env.Submit(nullptr, 0, 0, [](const std::string&,
                                      const aquascope::binding::JobControl&) {
    return 0;
  }, nullptr), "submit after close rejected");
  Check(env.Publish(MakeEvent(EventKind::kSnapshot, 1, "x")) ==
            PushStatus::kClosed,
        "publish after close rejected");
}

void TestCloseReleasesQueued() {
  BridgeLimits limits{10, 4096};
  Environment env(limits, nullptr);
  env.Publish(MakeEvent(EventKind::kSnapshot, 1, "aaa"));
  env.Publish(MakeEvent(EventKind::kCaptureState, 0, "bbb"));
  env.Publish(MakeEvent(EventKind::kError, 0, "ccc"));
  CloseReport report = env.Close();
  Check(report.performed, "close performed");
  Check(report.released_events == 3, "queued events counted before release");
  Check(report.released_bytes >= 9, "queued bytes counted before release");
  Check(env.Stats().items == 0, "queue cleared on close");
}

}  // namespace

int main() {
  TestEncodingLimit();
  TestSnapshotMerge();
  TestNonMergeableBackpressure();
  TestEvictSnapshotForState();
  TestSlowConsumerAndRebuild();
  TestStopAccepting();
  TestJobRunnerIdentity();
  TestJobTimeout();
  TestJobCancel();
  TestEnvironmentInputCopy();
  TestConcurrentClose();
  TestCloseReleasesQueued();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d async check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("ASYNC checks passed\n");
  return 0;
}