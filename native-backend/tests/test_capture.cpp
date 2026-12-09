#include "body_store.h"
#include "atomic_file.h"
#include "sha256.h"

#include <cstdio>
#include <filesystem>
#include <string>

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

using aquascope::capture::BodyMeta;
using aquascope::capture::BodyStatus;
using aquascope::capture::BodyStore;

void AppendAll(BodyStore* store, uint64_t id, const std::string& data,
               std::size_t chunk) {
  for (std::size_t offset = 0; offset < data.size(); offset += chunk) {
    const std::size_t length = std::min(chunk, data.size() - offset);
    const BodyStatus status = store->Append(
        id, reinterpret_cast<const uint8_t*>(data.data() + offset), length, true);
    Check(status == BodyStatus::kOk, "append chunk");
  }
}

void TestLargeBody() {
  ResetRoot();
  BodyStore store(g_root, 1024 * 1024);
  uint64_t id = 0;
  Check(store.Create(42, 1, 2, &id) == BodyStatus::kOk, "large body created");
  const std::string data = Payload(4 * 1024 * 1024 + 1);
  AppendAll(&store, id, data, 64 * 1024);

  BodyMeta meta;
  Check(store.Meta(id, &meta) == BodyStatus::kOk, "large body meta");
  Check(meta.total_bytes == data.size(), "large body total bytes");
  Check(meta.received_bytes == data.size(), "large body receive progress");
  Check(meta.forwarded_bytes == data.size(), "large body forward progress");
  Check(meta.direction == 1 && meta.encoding == 2, "large body direction/encoding");
  Check(meta.sha256 == aquascope::crypto::Sha256Hex(data),
        "large body hash matches original");
  Check(store.SpoolBytes() > 0, "large body spilled to spool");

  std::string restored;
  Check(store.Read(id, 0, data.size(), &restored) == BodyStatus::kOk,
        "large body read");
  Check(restored == data, "large body bytes identical after spill");
}

void TestStreamingProgress() {
  ResetRoot();
  BodyStore store(g_root, 4 * 1024 * 1024);
  uint64_t id = 0;
  store.Create(7, 0, 0, &id);
  std::string expected;
  for (int index = 0; index < 1000; ++index) {
    const std::string chunk = Payload(1024, static_cast<unsigned>(index + 1));
    expected += chunk;
    Check(store.Append(id, reinterpret_cast<const uint8_t*>(chunk.data()),
                       chunk.size(), index % 2 == 0) == BodyStatus::kOk,
          "streaming append");
    if (index % 100 == 0) {
      BodyMeta meta;
      store.Meta(id, &meta);
      Check(meta.received_bytes == expected.size(), "streaming receive progress");
    }
  }
  BodyMeta meta;
  store.Meta(id, &meta);
  Check(meta.total_bytes == expected.size(), "streaming total bytes");
  Check(meta.forwarded_bytes == 1000 / 2 * 1024, "streaming forwarded progress");

  std::string first;
  Check(store.Read(id, 0, 1024, &first) == BodyStatus::kOk,
        "streaming incremental read");
  Check(first == expected.substr(0, 1024), "streaming first chunk identical");

  Check(store.Flush(id) == BodyStatus::kOk, "streaming flush");
  store.Meta(id, &meta);
  Check(meta.persisted_bytes == meta.total_bytes, "flush persists all bytes");
  Check(store.SpoolBytes() == meta.total_bytes, "spool holds full body");

  std::string all;
  Check(store.Read(id, 0, meta.total_bytes, &all) == BodyStatus::kOk,
        "streaming full read");
  Check(all == expected, "streaming full bytes identical");
}

void TestBudgetAndLru() {
  ResetRoot();
  BodyStore store(g_root, 256 * 1024);
  uint64_t first = 0;
  uint64_t second = 0;
  store.Create(1, 0, 0, &first);
  const std::string first_data = Payload(200 * 1024, 3);
  AppendAll(&store, first, first_data, 32 * 1024);

  store.Create(2, 1, 0, &second);
  const std::string second_data = Payload(200 * 1024, 5);
  AppendAll(&store, second, second_data, 32 * 1024);

  Check(store.MemoryBytes() <= 256 * 1024, "memory budget respected");
  Check(store.SpoolBytes() > 0, "oldest body spilled under budget pressure");

  std::string first_restored;
  Check(store.Read(first, 0, first_data.size(), &first_restored) ==
            BodyStatus::kOk,
        "evicted body readable");
  Check(first_restored == first_data, "evicted body rebuilt from spool");
}

void TestRecover() {
  ResetRoot();
  std::string data;
  {
    BodyStore store(g_root, 1024 * 1024);
    uint64_t id = 0;
    store.Create(9, 0, 1, &id);
    data = Payload(64 * 1024, 11);
    AppendAll(&store, id, data, 8 * 1024);
    Check(store.Flush(id) == BodyStatus::kOk, "recover fixture flush");
  }

  const std::string blob = g_root + "/1.blob";
  std::FILE* file = std::fopen(blob.c_str(), "ab");
  Check(file != nullptr, "open blob for tail corruption");
  if (file != nullptr) {
    std::fwrite("garbage-tail", 1, 12, file);
    std::fclose(file);
  }

  BodyStore recovered(g_root, 1024 * 1024);
  const auto report = recovered.Recover();
  Check(report.ok, "recover reports ok");
  Check(report.recovered == 1, "recover restores one body");
  Check(report.truncated == 1, "recover truncates tail garbage");

  BodyMeta meta;
  Check(recovered.Meta(1, &meta) == BodyStatus::kOk, "recovered meta available");
  Check(meta.total_bytes == data.size(), "recovered total bytes");
  Check(meta.sha256 == aquascope::crypto::Sha256Hex(data),
        "recovered hash unchanged");
  std::string restored;
  Check(recovered.Read(1, 0, meta.total_bytes, &restored) == BodyStatus::kOk,
        "recovered body readable");
  Check(restored == data, "recovered body content unchanged");

  const std::string second_root = g_root + "/second";
  std::filesystem::create_directories(second_root);
  {
    BodyStore store(second_root, 1024 * 1024);
    uint64_t id = 0;
    store.Create(10, 0, 0, &id);
    store.Append(id, reinterpret_cast<const uint8_t*>("0123456789"), 10, true);
    store.Flush(id);
  }
  std::FILE* damaged = std::fopen((second_root + "/1.blob").c_str(), "wb");
  if (damaged != nullptr) {
    std::fwrite("012", 1, 3, damaged);
    std::fclose(damaged);
  }
  BodyStore damaged_store(second_root, 1024 * 1024);
  const auto damaged_report = damaged_store.Recover();
  Check(damaged_report.corrupted == 1, "short blob reported corrupted");
}

void TestNoFavoriteTrim() {
  ResetRoot();
  BodyStore store(g_root, 8 * 1024 * 1024);
  uint64_t id = 0;
  store.Create(11, 1, 0, &id);
  std::string frames;
  for (int index = 0; index < 201; ++index) {
    const std::string frame = "frame-" + std::to_string(index) + "-" +
                              std::string(6000, 'f');
    frames += frame;
    Check(store.Append(id, reinterpret_cast<const uint8_t*>(frame.data()),
                       frame.size(), true) == BodyStatus::kOk,
          "frame append");
  }
  BodyMeta meta;
  store.Meta(id, &meta);
  Check(meta.total_bytes == frames.size(), "active path keeps all frames");
  Check(meta.total_bytes > 1024 * 1024, "active path exceeds favorite budget");
  Check(meta.sha256 == aquascope::crypto::Sha256Hex(frames),
        "active path hash covers all frames");
}

void TestRestartAllocationAndIntegrity() {
  ResetRoot();uint64_t old_id=0,empty_id=0;
  {BodyStore first(g_root);first.Create(1,1,0,&old_id);AppendAll(&first,old_id,"old-body",8);first.Flush(old_id);first.Create(2,0,0,&empty_id);first.Flush(empty_id);}
  aquascope::storage::AtomicWriteFile(g_root+"/100.blob","orphan",false);
  aquascope::storage::AtomicWriteFile(g_root+"/101.meta.json","broken metadata",false);
  BodyStore recovered(g_root);auto report=recovered.Recover();Check(report.recovered==2,"empty and nonempty bodies recover");
  uint64_t fresh=0;Check(recovered.Create(3,1,0,&fresh)==BodyStatus::kOk&&fresh>101,"recovery reserves all persisted and orphan ids");AppendAll(&recovered,fresh,"fresh-after-restart",7);recovered.Flush(fresh);
  std::string bytes;Check(recovered.Read(old_id,0,8,&bytes)==BodyStatus::kOk&&bytes=="old-body","new appends preserve old body bytes");Check(recovered.Read(fresh,0,19,&bytes)==BodyStatus::kOk&&bytes=="fresh-after-restart","new body never reads previous spool content");
  aquascope::storage::AtomicWriteFile(g_root+"/"+std::to_string(old_id)+".blob","changed!suffix",false);
  BodyStore damaged(g_root);report=damaged.Recover();Check(report.corrupted>=2,"hash mismatch and malformed metadata are reported");
  aquascope::storage::ReadFileBytes(g_root+"/"+std::to_string(old_id)+".blob",&bytes);Check(bytes=="changed!suffix","hash mismatch preserves the original file instead of truncating it");
}

void TestDiskError() {
  ResetRoot();
  const std::string file_path = g_root + "/not-a-directory";
  std::FILE* file = std::fopen(file_path.c_str(), "wb");
  if (file != nullptr) {
    std::fwrite("x", 1, 1, file);
    std::fclose(file);
  }
  BodyStore store(file_path, 1024);
  uint64_t id = 0;
  Check(store.Create(1, 0, 0, &id) == BodyStatus::kDiskError,
        "unavailable spool directory reports disk error");
}

}  // namespace

int main() {
  g_root = (std::filesystem::temp_directory_path() / "aquascope_capture_probe").string();
  TestLargeBody();
  TestStreamingProgress();
  TestBudgetAndLru();
  TestRecover();
  TestNoFavoriteTrim();
  TestDiskError();
  TestRestartAllocationAndIntegrity();
  std::error_code error;
  std::filesystem::remove_all(g_root, error);
  if (g_failures != 0) {
    std::fprintf(stderr, "%d capture check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Capture body store checks passed\n");
  return 0;
}