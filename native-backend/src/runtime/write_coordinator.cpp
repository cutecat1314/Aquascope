#include "write_coordinator.h"

#include <cerrno>
#include <cstdio>
#include <filesystem>
#include <system_error>
#include <utility>

#include "../storage/atomic_file.h"

#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#include <sys/stat.h>
#include <windows.h>
#else
#include <fcntl.h>
#include <signal.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

namespace aquascope::runtime {
namespace {

const char* const kGroups[] = {"config",  "rules",     "certs",  "prefs",
                               "history", "favorites", "remote", "mcp"};

intptr_t LockFile(const std::string& path) {
#ifdef _WIN32
  HANDLE handle = CreateFileA(path.c_str(), GENERIC_READ | GENERIC_WRITE,
                              FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                              OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (handle == INVALID_HANDLE_VALUE) return -1;
  OVERLAPPED range{};
  if (!LockFileEx(handle, LOCKFILE_EXCLUSIVE_LOCK | LOCKFILE_FAIL_IMMEDIATELY,
                  0, MAXDWORD, MAXDWORD, &range)) {
    CloseHandle(handle);
    return -1;
  }
  return reinterpret_cast<intptr_t>(handle);
#else
  int fd = ::open(path.c_str(), O_CREAT | O_RDWR | O_CLOEXEC, 0600);
  if (fd < 0) return -1;
  if (flock(fd, LOCK_EX | LOCK_NB) != 0) {
    ::close(fd);
    return -1;
  }
  return fd;
#endif
}
void UnlockFile(intptr_t handle) {
#ifdef _WIN32
  OVERLAPPED range{};
  UnlockFileEx(reinterpret_cast<HANDLE>(handle), 0, MAXDWORD, MAXDWORD, &range);
  CloseHandle(reinterpret_cast<HANDLE>(handle));
#else
  flock(static_cast<int>(handle), LOCK_UN);
  ::close(static_cast<int>(handle));
#endif
}
bool ReadLock(intptr_t handle, std::string* output) {
  output->clear();
  char buffer[4096];
#ifdef _WIN32
  auto file = reinterpret_cast<HANDLE>(handle);
  SetFilePointer(file, 0, nullptr, FILE_BEGIN);
  DWORD size = 0;
  if (!ReadFile(file, buffer, sizeof(buffer), &size, nullptr)) return false;
  output->assign(buffer, size);
#else
  int fd = static_cast<int>(handle);
  if (lseek(fd, 0, SEEK_SET) < 0) return false;
  auto size = ::read(fd, buffer, sizeof(buffer));
  if (size < 0) return false;
  output->assign(buffer, static_cast<std::size_t>(size));
#endif
  return true;
}
bool WriteLock(intptr_t handle, const std::string& content) {
#ifdef _WIN32
  auto file = reinterpret_cast<HANDLE>(handle);
  SetFilePointer(file, 0, nullptr, FILE_BEGIN);
  if (!SetEndOfFile(file)) return false;
  DWORD written = 0;
  return WriteFile(file, content.data(), static_cast<DWORD>(content.size()),
                   &written, nullptr) &&
         written == content.size();
#else
  int fd = static_cast<int>(handle);
  if (ftruncate(fd, 0) != 0 || lseek(fd, 0, SEEK_SET) < 0) return false;
  return ::write(fd, content.data(), content.size()) ==
         static_cast<ssize_t>(content.size());
#endif
}
bool ProcessAlive(int64_t pid) {
  if (pid <= 0) return false;
#ifdef _WIN32
  HANDLE process = OpenProcess(SYNCHRONIZE, FALSE, static_cast<DWORD>(pid));
  if (!process) return GetLastError() == ERROR_ACCESS_DENIED;
  bool alive = WaitForSingleObject(process, 0) == WAIT_TIMEOUT;
  CloseHandle(process);
  return alive;
#else
  return kill(static_cast<pid_t>(pid), 0) == 0 || errno == EPERM;
#endif
}

uint64_t ParseUint(const std::string& text, uint64_t fallback) {
  try {
    return static_cast<uint64_t>(std::stoull(text));
  } catch (...) {
    return fallback;
  }
}

}  // namespace

const char* ResourceGroupName(ResourceGroup group) {
  const int index = static_cast<int>(group);
  if (index < 0 ||
      index >= static_cast<int>(sizeof(kGroups) / sizeof(kGroups[0]))) {
    return "unknown";
  }
  return kGroups[index];
}

WriteCoordinator::WriteCoordinator(std::string lock_dir)
    : lock_dir_(std::move(lock_dir)) {
  storage::EnsureDirectory(lock_dir_);
}

WriteCoordinator::~WriteCoordinator() {
  for (const auto& item : handles_) UnlockFile(item.second);
}

std::string WriteCoordinator::LockPath(ResourceGroup group) const {
  return lock_dir_ + "/" + ResourceGroupName(group) + ".lock";
}

std::string WriteCoordinator::EpochPath(ResourceGroup group) const {
  return lock_dir_ + "/" + ResourceGroupName(group) + ".epoch";
}

std::string WriteCoordinator::OwnerPath() const {
  return lock_dir_ + "/owner.json";
}

uint64_t WriteCoordinator::ReadEpoch(ResourceGroup group) const {
  const std::string path = EpochPath(group);
  std::string text;
  if (!storage::ReadFileBytes(path, &text)) {
    return 0;
  }
  return ParseUint(text, 0);
}

void WriteCoordinator::WriteEpoch(ResourceGroup group, uint64_t epoch) {
  storage::AtomicWriteFile(EpochPath(group), std::to_string(epoch), false);
}

bool WriteCoordinator::TryCreateLock(ResourceGroup group, uint64_t epoch) {
  json::Value marker = json::Value::Object();
  marker.Set("pid", json::Value::Integer(
#ifdef _WIN32
                        static_cast<int64_t>(GetCurrentProcessId())
#else
                        static_cast<int64_t>(getpid())
#endif
                            ));
  marker.Set("epoch", json::Value::Integer(static_cast<int64_t>(epoch)));
  marker.Set("group", json::Value::String(ResourceGroupName(group)));
  auto handle = LockFile(LockPath(group));
  if (handle == -1) return false;
  std::string old;
  json::Value previous;
  if (ReadLock(handle, &old) && !old.empty() &&
      json::Parse(old, &previous).ok) {
    const auto* os_lease = previous.Find("osLease");
    if (!os_lease || !os_lease->AsBool(false)) {
      UnlockFile(handle);
      return false;
    }
  }
  marker.Set("osLease", json::Value::Bool(true));
  if (!WriteLock(handle, json::Serialize(marker))) {
    UnlockFile(handle);
    return false;
  }
  handles_[ResourceGroupName(group)] = handle;
  return true;
}

void WriteCoordinator::RemoveLock(ResourceGroup group) {
  std::error_code error;
  std::filesystem::remove(LockPath(group), error);
}

WriteLease WriteCoordinator::Acquire(ResourceGroup group, uint64_t epoch) {
  const std::string name = ResourceGroupName(group);
  std::lock_guard<std::mutex> guard(mutex_);
  WriteLease lease;
  lease.group = group;
  if (held_.count(name) != 0) {
    lease.error = "busy";
    return lease;
  }
  const uint64_t current =
      epochs_.count(name) != 0 ? epochs_[name] : ReadEpoch(group);
  if (epoch < current) {
    lease.error = "stale_epoch";
    lease.epoch = current;
    return lease;
  }
  if (!TryCreateLock(group, epoch)) {
    lease.error = "write_conflict";
    lease.epoch = current;
    return lease;
  }
  epochs_[name] = epoch;
  if (epoch > current || current == 0) {
    WriteEpoch(group, epoch);
  }
  held_.insert(name);
  lease.ok = true;
  lease.epoch = epoch;
  return lease;
}

void WriteCoordinator::Release(const WriteLease& lease) {
  const std::string name = ResourceGroupName(lease.group);
  std::lock_guard<std::mutex> guard(mutex_);
  if (held_.count(name) == 0) {
    return;
  }
  held_.erase(name);
  auto found = handles_.find(name);
  if (found != handles_.end()) {
    UnlockFile(found->second);
    handles_.erase(found);
  }
  // Keep the inode stable; unlinking a live lock permits a second owner.
}

uint64_t WriteCoordinator::CurrentEpochLocked(ResourceGroup group) const {
  const std::string name = ResourceGroupName(group);
  auto it = epochs_.find(name);
  if (it != epochs_.end()) {
    return it->second;
  }
  return ReadEpoch(group);
}

uint64_t WriteCoordinator::CurrentEpoch(ResourceGroup group) const {
  std::lock_guard<std::mutex> guard(mutex_);
  return CurrentEpochLocked(group);
}

bool WriteCoordinator::ValidateEpoch(ResourceGroup group,
                                     uint64_t epoch) const {
  return epoch >= CurrentEpoch(group) && epoch != 0;
}

std::string WriteCoordinator::LoadOnce(
    ResourceGroup group, const std::function<std::string()>& loader) {
  const std::string name = ResourceGroupName(group);
  std::unique_lock<std::mutex> lock(mutex_);
  LoadState& state = loads_[name];
  if (state.has_value) {
    return state.value;
  }
  if (state.loading) {
    state.ready.wait(lock, [&state] { return state.has_value; });
    return state.value;
  }
  state.loading = true;
  lock.unlock();
  std::string value = loader ? loader() : std::string();
  lock.lock();
  state.value = std::move(value);
  state.has_value = true;
  state.loading = false;
  state.ready.notify_all();
  return state.value;
}

bool WriteCoordinator::BeginPreload(ResourceGroup group, uint64_t base_epoch) {
  const std::string name = ResourceGroupName(group);
  std::lock_guard<std::mutex> guard(mutex_);
  preload_epochs_[name] = base_epoch;
  return true;
}

bool WriteCoordinator::CompletePreload(ResourceGroup group, uint64_t base_epoch,
                                       const std::string& value) {
  const std::string name = ResourceGroupName(group);
  std::lock_guard<std::mutex> guard(mutex_);
  auto it = preload_epochs_.find(name);
  if (it == preload_epochs_.end() || it->second != base_epoch ||
      CurrentEpochLocked(group) != base_epoch) {
    return false;
  }
  preload_epochs_.erase(it);
  LoadState& state = loads_[name];
  if (state.has_value) {
    return false;
  }
  state.value = value;
  state.has_value = true;
  return true;
}

bool WriteCoordinator::WriteOwnerMarker(const json::Value& marker) {
  return storage::AtomicWriteFile(OwnerPath(), json::Serialize(marker), false)
      .ok();
}

bool WriteCoordinator::ReadOwnerMarker(json::Value* marker) const {
  std::string text;
  if (!storage::ReadFileBytes(OwnerPath(), &text)) {
    return false;
  }
  return json::Parse(text, marker).ok;
}

int WriteCoordinator::RecoverStaleLocks() {
  // Advisory locks disappear with the process. Old marker-only files are safe
  // to reuse after acquiring the same OS lock, so no live inode is unlinked.
  int recovered = 0;
  for (const char* name : kGroups) {
    auto path = lock_dir_ + "/" + name + ".lock";
    std::string text;
    if (!storage::ReadFileBytes(path, &text) || text.empty()) continue;
    auto handle = LockFile(path);
    if (handle == -1) continue;
    json::Value marker;
    std::string current;
    if (ReadLock(handle, &current) && json::Parse(current, &marker).ok) {
      auto* pid = marker.Find("pid");
      if (pid && !ProcessAlive(pid->AsInt(0))) {
        if (WriteLock(handle, "")) ++recovered;
      }
    }
    UnlockFile(handle);
  }
  return recovered;
}

}  // namespace aquascope::runtime