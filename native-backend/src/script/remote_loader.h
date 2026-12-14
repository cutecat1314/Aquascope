#ifndef AQUASCOPE_SCRIPT_REMOTE_LOADER_H
#define AQUASCOPE_SCRIPT_REMOTE_LOADER_H

#include <algorithm>
#include <chrono>
#include <cstddef>
#include <cstdint>
#include <functional>
#include <string>
#include <utility>

#include "../storage/json_value.h"
#include "../storage/sha256.h"

namespace aquascope::script {

// A rule's `remote_url` points at a script the app pulls and caches as the
// rule body. This is deliberately narrower than the generic HTTP client:
// https only, public addresses only (the transport enforces that scope), one
// mebibyte of source, a three second budget and a one day cache lifetime.
constexpr std::size_t kMaxRemoteScriptBytes = 1024u * 1024u;
constexpr uint32_t kRemoteScriptTimeoutMs = 3000;
constexpr int64_t kRemoteScriptTtlMs = 24LL * 60LL * 60LL * 1000LL;

struct RemoteFetchOutcome {
  bool ok = false;
  std::string content;
  // Stable reason token on failure, for example remote_source_limit.
  std::string error;
};

// The transport is injected so rule code stays testable without sockets. In
// production this is NativeBackend's public-only HTTP adapter.
using RemoteScriptFetcher = std::function<RemoteFetchOutcome(const std::string&)>;

// What the caller asked for after merging the request into the stored rule.
struct RemoteSyncRequest {
  // Merged remote URL. Empty clears the reference and its fetch metadata.
  std::string url;
  std::string previous_url;
  int64_t previous_fetched_at_ms = 0;
  // The request carried its own non-empty script text, so the author wins
  // unless a refresh was explicitly requested.
  bool has_authored_script = false;
  bool refresh = false;
};

struct RemoteSyncResult {
  bool fetched = false;
  // The stored copy is still inside its lifetime; keep the current script.
  bool cached = false;
  bool use_content = false;
  std::string content;
  std::string sha256;
  std::string error;
  int64_t fetched_at_ms = 0;
  std::size_t bytes = 0;
};

inline bool IsFetchableRemoteScriptUrl(const std::string& url) {
  if (url.empty() || url.size() > 2048) return false;
  if (url.find_first_of("\r\n") != std::string::npos) return false;
  // http:// stays a valid stored reference for compatibility, but plaintext
  // delivery of executable rule code is never fetched.
  if (url.rfind("https://", 0) != 0) return false;
  // Credentials in the authority would be sent with the request and stored in
  // the rule document; the UI editor path does not run the MCP URL validator.
  const std::size_t start = url.find("://") + 3;
  const std::size_t stop = url.find_first_of("/?#", start);
  const std::string authority =
      url.substr(start, stop == std::string::npos ? std::string::npos
                                                  : stop - start);
  return !authority.empty() && authority.find('@') == std::string::npos;
}

inline bool RemoteScriptCacheFresh(
    int64_t fetched_at_ms, int64_t now_ms,
    int64_t ttl_ms = kRemoteScriptTtlMs) {
  if (fetched_at_ms <= 0 || now_ms < fetched_at_ms) return false;
  return now_ms - fetched_at_ms <= ttl_ms;
}

inline int64_t RemoteNowMs() {
  return std::chrono::duration_cast<std::chrono::milliseconds>(
             std::chrono::system_clock::now().time_since_epoch())
      .count();
}

// Removes an optional metadata field so clearing a remote reference does not
// leave a stale zero/empty value behind in the persisted rule.
inline void EraseKey(json::Value* value, const std::string& key) {
  if (value == nullptr || !value->IsObject()) return;
  auto& object = value->object;
  object.erase(
      std::remove_if(object.begin(), object.end(),
                     [&key](const std::pair<std::string, json::Value>& entry) {
                       return entry.first == key;
                     }),
      object.end());
}

inline RemoteSyncResult SyncRemoteScript(const RemoteSyncRequest& request,
                                         const RemoteScriptFetcher& fetcher,
                                         int64_t now_ms) {
  RemoteSyncResult result;
  if (request.url.empty()) return result;
  if (request.has_authored_script && !request.refresh) return result;
  if (!request.refresh && request.previous_url == request.url &&
      RemoteScriptCacheFresh(request.previous_fetched_at_ms, now_ms)) {
    result.cached = true;
    return result;
  }
  if (!IsFetchableRemoteScriptUrl(request.url)) {
    result.error = "remote_source_insecure";
    return result;
  }
  if (!fetcher) {
    result.error = "remote_source_unavailable";
    return result;
  }
  const RemoteFetchOutcome outcome = fetcher(request.url);
  if (!outcome.ok) {
    result.error = outcome.error.empty() ? "remote_source_unavailable"
                                         : outcome.error;
    return result;
  }
  if (outcome.content.size() > kMaxRemoteScriptBytes) {
    result.error = "remote_source_limit";
    return result;
  }
  result.fetched = true;
  result.use_content = true;
  result.content = outcome.content;
  result.sha256 = crypto::Sha256Hex(outcome.content);
  result.bytes = outcome.content.size();
  result.fetched_at_ms = now_ms;
  return result;
}

}  // namespace aquascope::script

#endif
