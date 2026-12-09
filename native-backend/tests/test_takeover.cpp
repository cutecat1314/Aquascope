#include "core_runtime.h"

#include "favorites.h"
#include "materialize.h"
#include "listener.h"
#include "write_coordinator.h"

#include <chrono>
#include <cstdio>
#include <filesystem>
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

std::string TempRoot(const std::string& name) {
  const auto stamp = std::chrono::steady_clock::now().time_since_epoch().count();
  const std::string root =
      (std::filesystem::temp_directory_path() /
       (name + std::to_string(stamp)))
          .string();
  std::filesystem::create_directories(root);
  return root;
}

struct Harness {
  std::vector<std::string> calls;
  bool fail_stop = false;
  bool fail_drain = false;
  bool fail_close = false;
  bool fail_lease = false;
  bool fail_load = false;
  bool fail_start = false;
  bool fail_confirm = false;
  bool old_core = false;
  bool old_writer = false;
  bool rollback_ok = true;
  int rollback_count = 0;

  std::function<bool(std::string*)> Hook(const std::string& name,
                                         bool fail) {
    return [this, name, fail](std::string* error) {
      calls.push_back(name);
      if (fail) {
        *error = name + "_failed";
        return false;
      }
      return true;
    };
  }

  aquascope::runtime::TakeoverHooks Hooks() {
    aquascope::runtime::TakeoverHooks hooks;
    hooks.stop_accepting = Hook("stop_accepting", fail_stop);
    hooks.drain = Hook("drain", fail_drain);
    hooks.close_writers = Hook("close_writers", fail_close);
    hooks.acquire_lease = [this](uint64_t epoch, std::string* error) {
      calls.push_back("acquire_lease:" + std::to_string(epoch));
      if (fail_lease) {
        *error = "write_conflict";
        return false;
      }
      return true;
    };
    hooks.load_data = Hook("load_data", fail_load);
    hooks.start_core = Hook("start_core", fail_start);
    hooks.confirm = Hook("confirm", fail_confirm);
    hooks.rollback = [this] {
      ++rollback_count;
      calls.push_back("rollback");
      return rollback_ok;
    };
    hooks.old_core_active = [this] { return old_core; };
    hooks.old_writer_active = [this] { return old_writer; };
    hooks.now_ms = [] { return int64_t{0}; };
    return hooks;
  }
};

void TestHappyPath() {
  Harness harness;
  aquascope::runtime::CoreRuntimeTakeover takeover(harness.Hooks());
  const auto result = takeover.Run(1, 1);
  Check(result.state == aquascope::runtime::TakeoverState::kRunning,
        "takeover happy state");
  Check(result.running && !result.busy, "takeover running flags");
  Check(result.steps.size() == 7, "takeover seven steps");
  Check(result.applied_version == 2, "takeover applied version");
  Check(result.steps.front().step == "stop_accepting", "takeover first step");
  Check(result.steps.back().step == "confirm", "takeover last step");
  Check(!result.dual_traffic && !result.dual_write, "takeover no dual access");
  Check(harness.rollback_count == 0, "takeover no rollback on success");
}

void TestStepFailures() {
  const struct {
    const char* name;
    bool Harness::*field;
  } cases[] = {{"stop_accepting", &Harness::fail_stop},
               {"drain", &Harness::fail_drain},
               {"close_writers", &Harness::fail_close},
               {"acquire_lease", &Harness::fail_lease},
               {"load_data", &Harness::fail_load},
               {"start_core", &Harness::fail_start},
               {"confirm", &Harness::fail_confirm}};
  for (const auto& item : cases) {
    Harness harness;
    harness.*item.field = true;
    aquascope::runtime::CoreRuntimeTakeover takeover(harness.Hooks());
    const auto result = takeover.Run(1, 1);
    Check(result.state == aquascope::runtime::TakeoverState::kRolledBack,
          "takeover failed rolled back");
    Check(!result.running && !result.busy, "takeover failed flags");
    Check(harness.rollback_count == 1, "takeover failure rollback once");
    const bool error_matches = std::string(item.name) == "acquire_lease"
                                   ? result.error == "write_conflict"
                                   : result.error.find(item.name) != std::string::npos;
    Check(error_matches, "takeover failure retains step error");
  }
}

void TestConfigConflict() {
  Harness harness;
  aquascope::runtime::CoreRuntimeTakeover takeover(harness.Hooks());
  const auto result = takeover.Run(1, 2);
  Check(result.state == aquascope::runtime::TakeoverState::kRolledBack,
        "takeover config conflict rolled back");
  Check(result.error == "config_conflict", "takeover config conflict error");
  Check(result.steps.empty(), "takeover conflict before steps");
}

void TestDualAccess() {
  {
    Harness harness;
    harness.Hooks();  // keep signature visible
    aquascope::runtime::TakeoverHooks hooks = harness.Hooks();
    hooks.close_writers = [&harness](std::string*) {
      harness.calls.push_back("close_writers");
      harness.old_writer = true;
      return true;
    };
    aquascope::runtime::CoreRuntimeTakeover takeover(hooks);
    const auto result = takeover.Run(1, 1);
    Check(result.dual_write, "takeover detects dual writer");
    Check(result.state == aquascope::runtime::TakeoverState::kRolledBack,
          "takeover dual writer rolled back");
  }
  {
    Harness harness;
    aquascope::runtime::TakeoverHooks hooks = harness.Hooks();
    hooks.start_core = [&harness](std::string*) {
      harness.calls.push_back("start_core");
      harness.old_core = true;
      return true;
    };
    aquascope::runtime::CoreRuntimeTakeover takeover(hooks);
    const auto result = takeover.Run(1, 1);
    Check(result.dual_traffic, "takeover detects dual traffic");
    Check(result.state == aquascope::runtime::TakeoverState::kRolledBack,
          "takeover dual traffic rolled back");
  }
}

void TestRollbackFailure() {
  Harness harness;
  harness.fail_start = true;
  harness.rollback_ok = false;
  aquascope::runtime::CoreRuntimeTakeover takeover(harness.Hooks());
  const auto result = takeover.Run(1, 1);
  Check(result.state == aquascope::runtime::TakeoverState::kRollbackFailed,
        "takeover rollback failure state");
  Check(!result.running && !result.busy, "takeover rollback failure flags");
}

void TestLeaseExclusivity() {
  const std::string root = TempRoot("aquascope_takeover_lease_");
  aquascope::runtime::WriteCoordinator coordinator(root);
  aquascope::runtime::WriteLease held;
  bool first = true;
  Harness harness;
  aquascope::runtime::TakeoverHooks hooks = harness.Hooks();
  hooks.acquire_lease = [&coordinator, &held, &first](uint64_t epoch,
                                                     std::string* error) {
    if (first) {
      first = false;
      held = coordinator.Acquire(aquascope::runtime::ResourceGroup::kRules,
                                 epoch);
      if (!held.ok) {
        *error = held.error;
        return false;
      }
      return true;
    }
    const auto second = coordinator.Acquire(
        aquascope::runtime::ResourceGroup::kRules, epoch);
    if (!second.ok) {
      *error = second.error;
      return false;
    }
    *error = "unexpected_second_lease";
    return false;
  };
  aquascope::runtime::CoreRuntimeTakeover takeover(hooks);
  const auto result = takeover.Run(1, 1);
  Check(result.running, "takeover first lease succeeds");
  const auto second = takeover.Run(2, 2);
  Check(!second.running && second.error == "busy",
        "takeover second lease rejects");
  coordinator.Release(held);
  std::error_code code;
  std::filesystem::remove_all(root, code);
}

void TestPortConflict() {
  aquascope::net::Listener occupied;
  std::string error;
  Check(occupied.Start(0, &error), "takeover occupied listener starts");
  const int port = occupied.port();
  Harness harness;
  aquascope::runtime::TakeoverHooks hooks = harness.Hooks();
  hooks.start_core = [port](std::string* error) {
    aquascope::net::Listener attempt;
    std::string start_error;
    if (attempt.Start(port, &start_error)) {
      return false;
    }
    *error = start_error;
    return false;
  };
  aquascope::runtime::CoreRuntimeTakeover takeover(hooks);
  const auto result = takeover.Run(1, 1);
  Check(!result.running, "takeover port conflict blocks running");
  Check(result.error == "port_in_use", "takeover port conflict error");
  occupied.Stop(100);
}

void TestLegacyReadback() {
  const std::string root = TempRoot("aquascope_takeover_legacy_");
  aquascope::capture::HistoryCoordinator history(root, root + "/history");
  aquascope::capture::HistoryEntry entry;
  std::string error;
  Check(history.Materialize("1710000000000.txt", {"{\"_id\":\"legacy-1\"}"},
                            1710000000000LL, &entry, &error),
        "takeover legacy archive materializes");
  aquascope::capture::HistoryIndex index;
  index.entries.push_back(entry);
  Check(history.CommitIndex(&index, &error), "takeover legacy index commits");
  index = aquascope::capture::HistoryIndex();
  Check(history.LoadIndex(&index, &error), "takeover legacy index reloads");
  Check(index.entries.size() == 1 && index.entries[0].name == "1710000000000",
        "takeover legacy index entry");

  aquascope::capture::FavoriteStore favorites;
  aquascope::capture::FavoriteRecord record;
  record.request_id = "legacy-fav";
  record.name = "legacy-fav";
  record.request = aquascope::json::Value::Object();
  record.request.Set("_id", aquascope::json::Value::String("legacy-fav"));
  record.request.Set("uri", aquascope::json::Value::String("https://legacy.test/"));
  Check(favorites.Add(record).ok, "takeover legacy favorite add");
  const std::string file = root + "/favorites.json";
  Check(favorites.Save(file, &error), "takeover legacy favorite saves");
  aquascope::capture::FavoriteStore loaded;
  Check(loaded.Load(file, &error), "takeover legacy favorite reloads");
  aquascope::capture::FavoriteRecord found;
  Check(loaded.Find("legacy-fav", &found) &&
            found.request.Find("uri")->AsString("") == "https://legacy.test/",
        "takeover legacy favorite values");
  std::error_code code;
  std::filesystem::remove_all(root, code);
}

}  // namespace

int main() {
  TestHappyPath();
  TestStepFailures();
  TestConfigConflict();
  TestDualAccess();
  TestRollbackFailure();
  TestLeaseExclusivity();
  TestPortConflict();
  TestLegacyReadback();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d takeover check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Takeover checks passed\n");
  return 0;
}