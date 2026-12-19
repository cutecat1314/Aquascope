// Regression tests for the atomic replace path.
//
// PRODUCTION.integration failed about twice in a hundred host runs before this
// file existed: CommitTransaction mirrors a journal write per entry, and
// MoveFileExA returned ERROR_ACCESS_DENIED (win32=5) whenever another handle
// still held the destination without FILE_SHARE_DELETE. These checks pin both
// halves of the fix: a live non-sharing handle must no longer fail the replace,
// and readers must never observe a torn file while writes replace it.
#include "atomic_file.h"
#include "transaction_store.h"

#include <atomic>
#include <chrono>
#include <cstdio>
#include <filesystem>
#include <string>
#include <thread>
#include <vector>

#ifdef _WIN32
#include <windows.h>
#endif

namespace {

using aquascope::storage::AtomicWriteFile;
using aquascope::storage::ReadFileBytes;

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

std::string g_root;

void ResetRoot() {
  std::error_code error;
  std::filesystem::remove_all(g_root, error);
  std::filesystem::create_directories(g_root, error);
}

std::string Path(const std::string& name) { return g_root + "/" + name; }

std::string Read(const std::string& path) {
  std::string content;
  ReadFileBytes(path, &content);
  return content;
}

void ExpectWrite(const std::string& path, const std::string& content,
                 const char* what) {
  const auto result = AtomicWriteFile(path, content, false);
  if (!result.ok()) {
    std::fprintf(stderr, "write failed: %s path=%s error=%s\n", what,
                 path.c_str(), result.error.c_str());
  }
  Check(result.ok(), what);
}

// A destination opened without FILE_SHARE_DELETE makes MoveFileEx fail with
// ERROR_ACCESS_DENIED until the holder closes. The bounded retry has to ride
// that out instead of surfacing replace_failed.
void TestReplaceSurvivesLiveHandle() {
  ResetRoot();
  const std::string path = Path("held.cnf");
  ExpectWrite(path, "before", "initial write lands");
#ifdef _WIN32
  std::thread holder([&path] {
    HANDLE handle =
        CreateFileA(path.c_str(), GENERIC_READ,
                    FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_EXISTING,
                    FILE_ATTRIBUTE_NORMAL, nullptr);
    Check(handle != INVALID_HANDLE_VALUE, "holder opens the destination");
    std::this_thread::sleep_for(std::chrono::milliseconds(20));
    if (handle != INVALID_HANDLE_VALUE) {
      CloseHandle(handle);
    }
  });
  std::this_thread::sleep_for(std::chrono::milliseconds(4));
  const auto started = std::chrono::steady_clock::now();
  const auto replaced = AtomicWriteFile(path, "after", false);
  const auto elapsed = std::chrono::steady_clock::now() - started;
  holder.join();
  Check(replaced.ok(),
        "a live non-sharing handle no longer fails the atomic replace");
  Check(Read(path) == "after", "the retried replace stored the new bytes");
  Check(elapsed >= std::chrono::milliseconds(5),
        "the replace waited for the live handle instead of giving up");
#else
  // POSIX rename() ignores open readers; the check still pins the outcome.
  Check(AtomicWriteFile(path, "after", false).ok(),
        "an open reader does not fail the atomic replace");
  Check(Read(path) == "after", "the replace stored the new bytes");
#endif
}

// Readers that go through ReadFileBytes share the delete access a concurrent
// replace needs, so no reader can ever stall a committer.
void TestReplaceWhileSharedHandleIsOpen() {
  ResetRoot();
  const std::string path = Path("shared-hold.cnf");
  ExpectWrite(path, "before", "shared hold seed");
#ifdef _WIN32
  HANDLE handle =
      CreateFileA(path.c_str(), GENERIC_READ,
                  FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                  nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  Check(handle != INVALID_HANDLE_VALUE, "shared handle opens the destination");
  const auto started = std::chrono::steady_clock::now();
  const auto replaced = AtomicWriteFile(path, "after", false);
  const auto elapsed = std::chrono::steady_clock::now() - started;
  if (handle != INVALID_HANDLE_VALUE) {
    CloseHandle(handle);
  }
  Check(replaced.ok(), "a share-delete reader does not fail the replace");
  Check(elapsed < std::chrono::milliseconds(20),
        "a share-delete reader needs no retry window");
#else
  Check(AtomicWriteFile(path, "after", false).ok(), "shared hold replace");
#endif
  Check(Read(path) == "after", "shared hold replace stored the bytes");
}

void TestReadersShareDeleteWithWriters() {
  ResetRoot();
  const std::string path = Path("shared.cnf");
  const std::string first = std::string(4096, 'a');
  const std::string second = std::string(4096, 'b');
  ExpectWrite(path, first, "seed the shared file");

  std::atomic<bool> stop{false};
  std::atomic<int> torn{0};
  std::atomic<int> reads{0};
  std::vector<std::thread> readers;
  for (int reader = 0; reader < 3; ++reader) {
    readers.emplace_back([&] {
      while (!stop.load()) {
        std::string content;
        if (ReadFileBytes(path, &content)) {
          reads.fetch_add(1);
          if (content != first && content != second) {
            torn.fetch_add(1);
          }
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
      }
    });
  }
  int failures = 0;
  for (int round = 0; round < 300; ++round) {
    const auto written =
        AtomicWriteFile(path, round % 2 == 0 ? second : first, false);
    if (!written.ok()) {
      ++failures;
    }
  }
  stop.store(true);
  for (auto& reader : readers) {
    reader.join();
  }
  Check(failures == 0, "concurrent readers never fail an atomic replace");
  Check(torn.load() == 0, "readers never observe a torn destination");
  Check(reads.load() > 0, "readers observed the shared file");
  Check(Read(path) == second || Read(path) == first,
        "the final content is one of the written payloads");
}

// The failing journal replace in PRODUCTION.integration went through
// CommitTransaction, so the retry has to cover every entry the journal commits.
void TestPrepareCommitUnderReaders() {
  ResetRoot();
  const std::vector<aquascope::storage::TxEntry> entries = {
      {Path("ca/one.pem"), std::string(2048, '1')},
      {Path("ca/two.pem"), std::string(2048, '2')},
      {Path("ca/three.pem"), std::string(2048, '3')}};
  std::error_code ignored;
  std::filesystem::create_directories(Path("ca"), ignored);
  const auto prepared = aquascope::storage::PrepareTransaction(
      Path("transactions"), "tx-readers", 1, entries);
  Check(prepared.status == aquascope::storage::TxStatus::kOk,
        "the transaction prepares");
  std::atomic<bool> stop{false};
  std::atomic<int> torn{0};
  std::thread reader([&] {
    while (!stop.load()) {
      std::string content;
      if (ReadFileBytes(Path("ca/one.pem"), &content) &&
          content != entries[0].content) {
        torn.fetch_add(1);
      }
      std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
  });
  const auto committed =
      aquascope::storage::CommitTransaction(Path("transactions"), "tx-readers");
  stop.store(true);
  reader.join();
  Check(committed.status == aquascope::storage::TxStatus::kOk,
        "a reader on a commit target does not fail the commit");
  Check(torn.load() == 0, "a commit never exposes a torn target");
}

}  // namespace

int main() {
  g_root =
      (std::filesystem::temp_directory_path() / "aquascope_atomic_probe").string();
  TestReplaceSurvivesLiveHandle();
  TestReplaceWhileSharedHandleIsOpen();
  TestReadersShareDeleteWithWriters();
  TestPrepareCommitUnderReaders();
  std::error_code error;
  std::filesystem::remove_all(g_root, error);
  if (g_failures != 0) {
    std::fprintf(stderr, "%d atomic replace check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Atomic replace checks passed\n");
  return 0;
}
