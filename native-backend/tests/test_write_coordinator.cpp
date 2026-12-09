#include "write_coordinator.h"
#include "atomic_file.h"

#include <atomic>
#include <chrono>
#include <cstdio>
#include <filesystem>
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

using aquascope::runtime::ResourceGroup;
using aquascope::runtime::WriteCoordinator;

void TestSingleWriter() {
  ResetRoot();
  WriteCoordinator a(g_root);
  const auto first = a.Acquire(ResourceGroup::kConfig, 1);
  Check(first.ok, "first acquire succeeds");
  const auto again = a.Acquire(ResourceGroup::kConfig, 2);
  Check(!again.ok && again.error == "busy", "same coordinator reports busy");

  WriteCoordinator b(g_root);
  const auto conflict = b.Acquire(ResourceGroup::kConfig, 2);
  Check(!conflict.ok && conflict.error == "write_conflict",
        "cross instance conflict reported");

  a.Release(first);
  const auto after = b.Acquire(ResourceGroup::kConfig, 2);
  Check(after.ok, "second writer succeeds after release");
  b.Release(after);

  const auto rules = a.Acquire(ResourceGroup::kRules, 1);
  const auto certs = a.Acquire(ResourceGroup::kCerts, 1);
  Check(rules.ok && certs.ok, "different groups are independent");
  a.Release(rules);
  a.Release(certs);
}

void TestEpoch() {
  ResetRoot();
  WriteCoordinator a(g_root);
  const auto lease = a.Acquire(ResourceGroup::kPrefs, 5);
  Check(lease.ok, "epoch 5 acquired");
  Check(a.CurrentEpoch(ResourceGroup::kPrefs) == 5, "epoch advanced to 5");
  a.Release(lease);

  const auto stale = a.Acquire(ResourceGroup::kPrefs, 3);
  Check(!stale.ok && stale.error == "stale_epoch", "old epoch rejected");
  const auto next = a.Acquire(ResourceGroup::kPrefs, 6);
  Check(next.ok, "newer epoch accepted");
  a.Release(next);

  Check(!a.ValidateEpoch(ResourceGroup::kPrefs, 5), "stale epoch fails validation");
  Check(a.ValidateEpoch(ResourceGroup::kPrefs, 6), "current epoch passes validation");
}

void TestLoadOnce() {
  ResetRoot();
  WriteCoordinator a(g_root);
  std::atomic<int> calls{0};
  std::vector<std::thread> threads;
  std::vector<std::string> values(8);
  for (int index = 0; index < 8; ++index) {
    threads.emplace_back([&a, &calls, &values, index] {
      values[index] = a.LoadOnce(ResourceGroup::kHistory, [&calls] {
        calls.fetch_add(1);
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
        return std::string("loaded");
      });
    });
  }
  for (auto& thread : threads) {
    thread.join();
  }
  Check(calls.load() == 1, "concurrent first load runs loader once");
  for (const std::string& value : values) {
    Check(value == "loaded", "all concurrent reads share the same value");
  }
}

void TestPreloadDiscard() {
  ResetRoot();
  WriteCoordinator a(g_root);
  Check(a.BeginPreload(ResourceGroup::kFavorites, 10), "preload begun");
  const auto user_write = a.Acquire(ResourceGroup::kFavorites, 11);
  Check(user_write.ok, "user save advances epoch");
  a.Release(user_write);
  Check(!a.CompletePreload(ResourceGroup::kFavorites, 10, "stale"),
        "stale preload is discarded");
  const std::string value =
      a.LoadOnce(ResourceGroup::kFavorites, [] { return std::string("fresh"); });
  Check(value == "fresh", "fresh load wins over stale preload");

  a.BeginPreload(ResourceGroup::kConfig, 20);
  const auto current = a.Acquire(ResourceGroup::kConfig, 20);
  a.Release(current);
  Check(a.CompletePreload(ResourceGroup::kConfig, 20, "preloaded"),
        "current preload accepted");
  Check(a.LoadOnce(ResourceGroup::kConfig, nullptr) == "preloaded",
        "accepted preload is cached");
}

void TestOwnerMarkerIsNotLock() {
  ResetRoot();
  WriteCoordinator a(g_root);
  aquascope::json::Value owner = aquascope::json::Value::Object();
  owner.Set("pid", aquascope::json::Value::Integer(999999));
  Check(a.WriteOwnerMarker(owner), "owner marker written");
  const auto lease = a.Acquire(ResourceGroup::kRemote, 1);
  Check(lease.ok, "owner marker does not block writes");
  if (lease.ok) {
    a.Release(lease);
  }

  aquascope::json::Value lock = aquascope::json::Value::Object();
  lock.Set("pid", aquascope::json::Value::Integer(999999));
  lock.Set("epoch", aquascope::json::Value::Integer(1));
  aquascope::storage::AtomicWriteFile(g_root + "/remote.lock",
                                     aquascope::json::Serialize(lock), false);
  WriteCoordinator b(g_root);
  const auto blocked = b.Acquire(ResourceGroup::kRemote, 2);
  Check(!blocked.ok && blocked.error == "write_conflict",
        "residual lock file blocks writers");

  const int removed = b.RecoverStaleLocks();
  Check(removed == 1, "owner marker identifies stale lock for recovery");
  const auto recovered = b.Acquire(ResourceGroup::kRemote, 2);
  Check(recovered.ok, "acquire succeeds after stale lock recovery");
  b.Release(recovered);
}

}  // namespace

int main() {
  g_root = (std::filesystem::temp_directory_path() / "aquascope_lease_probe").string();
  TestSingleWriter();
  TestEpoch();
  TestLoadOnce();
  TestPreloadDiscard();
  TestOwnerMarkerIsNotLock();
  std::error_code error;
  std::filesystem::remove_all(g_root, error);
  if (g_failures != 0) {
    std::fprintf(stderr, "%d write coordinator check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Write coordinator checks passed\n");
  return 0;
}