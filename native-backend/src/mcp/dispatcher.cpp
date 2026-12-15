#include "dispatcher.h"

#include <cstdio>
#include <algorithm>
#include <cctype>
#include <filesystem>
#include <limits>
#include <string>
#include <utility>
#include <vector>

#include "../codec/text_preview.h"
#include "../storage/json_value.h"
#include "../tools/advanced.h"
#include "surface.h"

namespace aquascope::mcp {
namespace {

constexpr uint32_t kListLimit = 200;
constexpr uint32_t kDefaultPageLimit = 50;
constexpr uint64_t kExportBodyLimit = 65536;

std::string Base64(const std::string& input) {
  static const char* alphabet =
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string output;
  std::size_t position = 0;
  while (position < input.size()) {
    const unsigned char first = static_cast<unsigned char>(input[position]);
    const unsigned char second = position + 1 < input.size()
                                     ? static_cast<unsigned char>(input[position + 1])
                                     : 0;
    const unsigned char third = position + 2 < input.size()
                                    ? static_cast<unsigned char>(input[position + 2])
                                    : 0;
    output.push_back(alphabet[first >> 2]);
    output.push_back(alphabet[((first & 0x03) << 4) | (second >> 4)]);
    output.push_back(position + 1 < input.size()
                         ? alphabet[((second & 0x0f) << 2) | (third >> 6)]
                         : '=');
    output.push_back(position + 2 < input.size() ? alphabet[third & 0x3f] : '=');
    position += 3;
  }
  return output;
}

const json::Value* Find(const json::Value& value, const std::string& key) {
  return value.IsObject() ? value.Find(key) : nullptr;
}

std::string Text(const json::Value& args, const std::string& key,
                 const std::string& fallback = "") {
  const json::Value* value = Find(args, key);
  return value != nullptr ? value->AsString(fallback) : fallback;
}

int64_t Number(const json::Value& args, const std::string& key,
               int64_t fallback = 0) {
  const json::Value* value = Find(args, key);
  return value != nullptr ? value->AsInt(fallback) : fallback;
}

bool Uint32Argument(const json::Value& args, const std::string& key,
                    uint32_t fallback, uint32_t* out) {
  const json::Value* value = Find(args, key);
  if (value == nullptr) {
    *out = fallback;
    return true;
  }
  if (!value->IsNumber() || value->number_text.empty()) return false;
  uint64_t parsed = 0;
  for (const char ch : value->number_text) {
    if (ch < '0' || ch > '9') return false;
    const uint64_t digit = static_cast<uint64_t>(ch - '0');
    if (parsed > (uint64_t{std::numeric_limits<uint32_t>::max()} - digit) / 10)
      return false;
    parsed = parsed * 10 + digit;
  }
  *out = static_cast<uint32_t>(parsed);
  return true;
}

// Flow record ids are positive integers. Number() deliberately keeps its
// permissive fallback for optional paging fields, but using it for record ids
// turned a wrong type such as "1" or a missing field into id 0 and a misleading
// record_not_found/request_expired. Validate the JSON type and grammar here.
bool ParseDecimalRecordId(const std::string& text, uint64_t* out) {
  if (text.empty() || out == nullptr) return false;
  uint64_t parsed = 0;
  for (const char ch : text) {
    if (ch < '0' || ch > '9') return false;  // no sign, fraction or exponent
    const uint64_t digit = static_cast<uint64_t>(ch - '0');
    if (parsed > (static_cast<uint64_t>(
                      std::numeric_limits<int64_t>::max()) - digit) / 10) return false;
    parsed = parsed * 10 + digit;
  }
  if (parsed == 0) return false;
  *out = parsed;
  return true;
}

bool ParseRecordId(const json::Value& value, uint64_t* out) {
  return value.IsNumber() && ParseDecimalRecordId(value.number_text, out);
}

enum class RecordIdStatus { kOk, kMissing, kInvalid };

// `recordId` is the canonical name; `id` is the historical export alias.
// Accept either on every live-flow tool, but never silently prefer one when
// both are supplied and disagree.
RecordIdStatus RecordIdArg(const json::Value& args, uint64_t* out) {
  const json::Value* canonical = Find(args, "recordId");
  const json::Value* alias = Find(args, "id");
  if (canonical == nullptr && alias == nullptr) return RecordIdStatus::kMissing;
  uint64_t record_id = 0;
  if (canonical != nullptr && !ParseRecordId(*canonical, &record_id))
    return RecordIdStatus::kInvalid;
  if (alias != nullptr) {
    uint64_t alias_id = 0;
    if (!ParseRecordId(*alias, &alias_id)) return RecordIdStatus::kInvalid;
    if (canonical != nullptr && alias_id != record_id)
      return RecordIdStatus::kInvalid;
    record_id = alias_id;
  }
  *out = record_id;
  return RecordIdStatus::kOk;
}

bool Has(const json::Value& args, const std::string& key) {
  return Find(args, key) != nullptr;
}

std::string JavascriptString(const std::string& value) {
  return json::Serialize(json::Value::String(value));
}

std::string PythonString(const std::string& value) {
  return JavascriptString(value);
}

std::string LowerAscii(std::string value) {
  for (char& ch : value) {
    ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
  }
  return value;
}

std::string TrimAscii(const std::string& value) {
  const auto first = value.find_first_not_of(" \t");
  if (first == std::string::npos) return "";
  const auto last = value.find_last_not_of(" \t");
  return value.substr(first, last - first + 1);
}

std::vector<std::pair<std::string, std::string>> ExportHeaders(
    const std::vector<http1::Header>& headers) {
  std::vector<std::pair<std::string, std::string>> result;
  for (const auto& header : headers) {
    if (!header.name.empty() && header.name.front() == ':') continue;
    const std::string lowered = LowerAscii(header.name);
    if (lowered == "content-length") continue;
    if (lowered == "accept-encoding") {
      std::string filtered;
      std::size_t position = 0;
      while (position <= header.value.size()) {
        const std::size_t comma = header.value.find(',', position);
        const std::string token = TrimAscii(header.value.substr(
            position, comma == std::string::npos
                          ? std::string::npos
                          : comma - position));
        if (!token.empty() && LowerAscii(token).rfind("br", 0) != 0) {
          if (!filtered.empty()) filtered += ", ";
          filtered += token;
        }
        if (comma == std::string::npos) break;
        position = comma + 1;
      }
      if (!filtered.empty()) result.emplace_back(header.name, filtered);
      continue;
    }
    result.emplace_back(header.name, header.value);
  }
  return result;
}

json::Value HeadersJson(const std::vector<http1::Header>& headers,
                        bool redacted) {
  json::Value rows = json::Value::Array();
  if (redacted) return rows;
  for (const auto& header : headers) {
    if (!header.name.empty() && header.name.front() == ':') continue;
    json::Value row = json::Value::Object();
    row.Set("name", json::Value::String(header.name));
    row.Set("value", json::Value::String(header.value));
    rows.Push(std::move(row));
  }
  return rows;
}

// Strict decoder for archive payloads. The history archive writes bodies as
// base64 with `=` padding, so a malformed string is a corrupt archive rather
// than something to salvage: report failure instead of silently dropping bytes
// the way a lenient decoder would.
bool DecodeBase64(const std::string& input, std::string* output) {
  static const char* alphabet =
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  int table[256];
  for (int& slot : table) slot = -1;
  for (int index = 0; index < 64; ++index) {
    table[static_cast<unsigned char>(alphabet[index])] = index;
  }
  output->clear();
  output->reserve(input.size() * 3 / 4);
  int buffer = 0;
  int bits = 0;
  std::size_t padding = 0;
  for (const char ch : input) {
    if (ch == '\r' || ch == '\n' || ch == ' ' || ch == '\t') continue;
    if (ch == '=') {
      ++padding;
      continue;
    }
    if (padding != 0) return false;
    const int value = table[static_cast<unsigned char>(ch)];
    if (value < 0) return false;
    buffer = (buffer << 6) | value;
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      output->push_back(static_cast<char>((buffer >> bits) & 0xff));
    }
  }
  if (padding > 2) return false;
  return true;
}

// Resolves an optional `historyId` argument to an archived HAR line. History
// archives are append-only HAR-per-line files written by
// HistoryCoordinator::AppendLine; they hold no in-memory stream frames and no
// body store entry, so every history-backed read is served from the archive
// text alone.
//
// `historyId` accepts the archive `name` reported by list_histories or its
// `path`. Both are validated against the coordinator's history directory so a
// crafted identifier cannot escape it (no `..`, no absolute path, no
// separator).
struct HistoryTarget {
  bool requested = false;
  std::string name;
  std::string path;
  std::string error;
};

bool SafeArchiveName(const std::string& candidate) {
  if (candidate.empty()) return false;
  if (candidate == "." || candidate == "..") return false;
  for (const char ch : candidate) {
    if (ch == '/' || ch == '\\' || ch == ':' || ch == '\0') return false;
  }
  // Reject Windows drive-relative and reserved device forms that survive the
  // separator check above.
  if (candidate.size() >= 2 && candidate[1] == ':') return false;
  return true;
}

HistoryTarget ResolveHistoryTarget(const json::Value& args,
                                   McpContext& context) {
  HistoryTarget target;
  if (!Has(args, "historyId")) return target;
  target.requested = true;
  const std::string identifier = Text(args, "historyId");
  if (identifier.empty()) {
    target.error = "invalid_history_id";
    return target;
  }
  if (context.history == nullptr) {
    target.error = "history_unavailable";
    return target;
  }
  capture::HistoryIndex index;
  std::string load_error;
  if (!context.history->LoadIndex(&index, &load_error)) {
    target.error = load_error.empty() ? "history_index_failed" : load_error;
    return target;
  }
  const std::filesystem::path history_dir =
      std::filesystem::path(context.history->history_dir())
          .lexically_normal();
  for (const auto& entry : index.entries) {
    const std::filesystem::path candidate =
        std::filesystem::path(entry.path).lexically_normal();
    // list_histories reports `name` as the archive stem, while the archive on
    // disk keeps its `.txt` suffix. Accept the stem, the file name and the
    // absolute path so every identifier the API exposes resolves to one file.
    const std::string stem = std::filesystem::path(entry.name).stem().string();
    if (identifier != entry.name && identifier != stem &&
        identifier != candidate.filename().string() &&
        identifier != entry.path) {
      continue;
    }
    if (candidate.parent_path() != history_dir) {
      target.error = "history_path_outside_support";
      return target;
    }
    if (!SafeArchiveName(candidate.filename().string())) {
      target.error = "invalid_history_id";
      return target;
    }
    target.name = stem.empty() ? entry.name : stem;
    target.path = candidate.string();
    return target;
  }
  // An unknown identifier is reported as not-found rather than silently falling
  // back to the live index, which would answer about a different record.
  target.error = "history_not_found";
  return target;
}

// Reads one archived HAR entry. The archive stores one serialized HAR entry per
// line, so a line index addresses a record.
bool ReadHistoryEntry(const HistoryTarget& target, int64_t line_index,
                      json::Value* entry, std::string* error) {
  if (line_index < 0) {
    *error = "invalid_record_index";
    return false;
  }
  const capture::ArchiveReadReport page =
      capture::HistoryCoordinator::ReadArchivePage(
          target.path, static_cast<uint32_t>(line_index), 1);
  if (!page.ok()) {
    *error = page.error.empty() ? "history_read_failed" : page.error;
    return false;
  }
  if (page.lines.empty()) {
    *error = "record_not_found";
    return false;
  }
  json::Value parsed;
  if (!json::Parse(page.lines.front(), &parsed).ok || !parsed.IsObject()) {
    *error = "history_entry_malformed";
    return false;
  }
  *entry = std::move(parsed);
  return true;
}

// Converts the HAR `headers` array into the same shape the live path returns so
// callers do not have to branch on the source.
json::Value HarHeadersJson(const json::Value* har_object, bool redacted) {
  json::Value rows = json::Value::Array();
  if (redacted || har_object == nullptr) return rows;
  const json::Value* headers = Find(*har_object, "headers");
  if (headers == nullptr || !headers->IsArray()) return rows;
  for (const auto& header : headers->array) {
    if (!header.IsObject()) continue;
    const std::string name = Text(header, "name");
    if (name.empty() || name.front() == ':') continue;
    json::Value row = json::Value::Object();
    row.Set("name", json::Value::String(name));
    row.Set("value", json::Value::String(Text(header, "value")));
    rows.Push(std::move(row));
  }
  return rows;
}

// Returns the decoded `text` of a HAR content/postData object together with its
// declared encoding. History bodies are stored as base64 when binary, which the
// caller decodes only when content redaction is off.
struct HarPayload {
  bool present = false;
  bool base64 = false;
  std::string text;
};

HarPayload ReadHarPayload(const json::Value* owner, const std::string& key) {
  HarPayload payload;
  if (owner == nullptr) return payload;
  const json::Value* container = Find(*owner, key);
  if (container == nullptr || !container->IsObject()) return payload;
  const json::Value* text = Find(*container, "text");
  if (text == nullptr || !text->IsString()) return payload;
  payload.text = text->AsString("");
  payload.present = !payload.text.empty();
  payload.base64 = LowerAscii(Text(*container, "encoding")) == "base64";
  return payload;
}

struct ExportBody {
  std::string text;
  std::string status = "absent";
  uint64_t total_bytes = 0;
  bool truncated = false;
};
ExportBody ReadExportBody(const query::RecordSummary& summary,
                          McpContext& context) {
  ExportBody exported;
  exported.total_bytes = summary.request_bytes;
  if (context.redact_content) {
    exported.status = "redacted";
    return exported;
  }
  if (summary.request_body_id == 0 || context.bodies == nullptr) {
    return exported;
  }
  capture::BodyMeta meta;
  if (context.bodies->Meta(summary.request_body_id, &meta) !=
      capture::BodyStatus::kOk) {
    exported.status = "body_meta_missing";
    return exported;
  }
  exported.total_bytes = meta.total_bytes;
  if (meta.total_bytes == 0) return exported;
  const std::size_t wanted = static_cast<std::size_t>(
      std::min<uint64_t>(kExportBodyLimit, meta.total_bytes));
  if (context.bodies->Read(summary.request_body_id, 0, wanted,
                           &exported.text) != capture::BodyStatus::kOk) {
    exported.text.clear();
    exported.status = "read_failed";
    return exported;
  }
  const bool more_bytes = meta.total_bytes > exported.text.size();
  if (more_bytes) {
    // A byte limit may cut in the middle of one UTF-8 sequence; drop only
    // the incomplete trailing character before deciding whether it is text.
    for (int attempt = 0;
         attempt < 3 && !exported.text.empty() &&
         !codec::IsValidUtf8(exported.text);
         ++attempt) {
      exported.text.pop_back();
    }
  }
  exported.truncated = more_bytes;
  if (!codec::IsValidUtf8(exported.text) ||
      exported.text.find('\0') != std::string::npos) {
    exported.text.clear();
    exported.status = "binary_body_omitted";
    return exported;
  }
  exported.status = exported.truncated ? "truncated" : "included";
  return exported;
}

std::string SerializeExportResult(const json::Value& root,
                                  const McpContext& context) {
  const std::string serialized = json::Serialize(root);
  if (!context.redact_content) return serialized;
  // Generated code is a string, so JSON-key-based redaction cannot inspect
  // its URL. With content protection on headers/body are already omitted;
  // still apply the existing URL userinfo/query-token scrubber to the string.
  return RedactJsonPayload(serialized, {});
}

void AddExportMetadata(json::Value* root, const ExportBody& body,
                       bool headers_included) {
  root->Set("bodyStatus", json::Value::String(body.status));
  root->Set("bodyBytes",
            json::Value::Integer(static_cast<int64_t>(body.text.size())));
  root->Set("bodyTotalBytes",
            json::Value::Integer(static_cast<int64_t>(body.total_bytes)));
  root->Set("bodyLimitBytes",
            json::Value::Integer(static_cast<int64_t>(kExportBodyLimit)));
  root->Set("bodyTruncated", json::Value::Bool(body.truncated));
  root->Set("headersIncluded", json::Value::Bool(headers_included));
}

json::Value SummaryJson(const query::RecordSummary& summary) {
  json::Value item = json::Value::Object();
  item.Set("recordId", json::Value::Integer(static_cast<int64_t>(summary.record_id)));
  item.Set("method", json::Value::String(summary.method));
  item.Set("url", json::Value::String(summary.url));
  item.Set("status", json::Value::Integer(summary.status));
  item.Set("requestBytes",
           json::Value::Integer(static_cast<int64_t>(summary.request_bytes)));
  item.Set("responseBytes",
           json::Value::Integer(static_cast<int64_t>(summary.response_bytes)));
  item.Set("startedMs", json::Value::Integer(summary.started_ms));
  return item;
}


query::SearchDocument SearchDocumentFromSummary(
    const query::RecordSummary& summary) {
  query::SearchDocument document;
  document.record_id = summary.record_id;
  document.method = summary.method;
  document.url = summary.url;
  document.status = summary.status;
  document.started_ms = summary.started_ms;
  return document;
}

McpCallResult ListFlows(const json::Value& args, McpContext& context) {
  McpCallResult result;
  if (context.index == nullptr) {
    result.error = "index_unavailable";
    return result;
  }
  if (Has(args, "host")) {
    result.error = "host_filter_not_indexed";
    return result;
  }
  const bool has_method = Has(args, "method");
  const bool has_status = Has(args, "status");
  const int64_t offset = Number(args, "offset", 0);
  const int64_t limit = Number(args, "limit", kListLimit);
  if (offset < 0 || offset > std::numeric_limits<uint32_t>::max()) {
    result.error = "invalid_offset";
    return result;
  }
  if (has_method && Text(args, "method").empty()) {
    result.error = "invalid_method";
    return result;
  }
  if (limit <= 0 || limit > kListLimit) {
    result.error = "invalid_limit";
    return result;
  }
  const int64_t status = Number(args, "status", -1);
  if (has_status && (status < 100 || status > 599)) {
    result.error = "invalid_status";
    return result;
  }

  json::Value records = json::Value::Array();
  uint32_t matched_total = 0;
  uint32_t next_offset = static_cast<uint32_t>(offset + limit);
  bool has_more = false;
  const bool window_scoped = has_method || has_status;
  query::QueryPage page;
  if (!window_scoped) {
    const query::QueryStatus query_status = context.index->Query(
        static_cast<uint32_t>(offset), static_cast<uint32_t>(limit), &page);
    if (query_status == query::QueryStatus::kInvalidOffset) {
      result.error = "invalid_offset";
      return result;
    }
    if (query_status != query::QueryStatus::kOk) {
      result.error = "query_failed";
      return result;
    }
    for (const auto& summary : page.items) records.Push(SummaryJson(summary));
    matched_total = page.total;
    next_offset = page.next_offset;
    has_more = page.has_more;
  } else {
    // CaptureIndex has no native method/status index. Reuse the existing
    // in-memory search predicate over its newest 200-summary window only.
    if (context.index->Query(0, kListLimit, &page) != query::QueryStatus::kOk) {
      result.error = "query_failed";
      return result;
    }
    std::vector<query::SearchDocument> documents;
    documents.reserve(page.items.size());
    for (const auto& summary : page.items) {
      documents.push_back(SearchDocumentFromSummary(summary));
    }
    query::SearchQuery query;
    if (has_method) query.method = Text(args, "method");
    if (has_status) {
      query.status_from = static_cast<int>(status);
      query.status_to = static_cast<int>(status);
    }
    query.offset = static_cast<uint32_t>(offset);
    query.limit = static_cast<uint32_t>(limit);
    const query::SearchResult filtered =
        query::Search(documents, query, 0);
    if (offset > filtered.total) {
      result.error = "invalid_offset";
      return result;
    }
    for (const auto& hit : filtered.hits) {
      const auto found = std::find_if(
          page.items.begin(), page.items.end(), [&hit](const auto& summary) {
            return summary.record_id == hit.record_id;
          });
      if (found != page.items.end()) records.Push(SummaryJson(*found));
    }
    matched_total = filtered.total;
    has_more = filtered.has_more;
    next_offset = static_cast<uint32_t>(offset + filtered.hits.size());
  }

  json::Value root = json::Value::Object();
  root.Set("records", records);
  // total always describes the live index; matchedTotal is scoped to the
  // filtered operation and, for filters, only the newest 200-record window.
  root.Set("total", json::Value::Integer(page.total));
  root.Set("matchedTotal", json::Value::Integer(matched_total));
  root.Set("offset", json::Value::Integer(offset));
  root.Set("limit", json::Value::Integer(limit));
  root.Set("nextOffset", json::Value::Integer(next_offset));
  root.Set("hasMore", json::Value::Bool(has_more));
  root.Set("windowScoped", json::Value::Bool(window_scoped));
  root.Set("windowLimited",
           json::Value::Bool(window_scoped && page.total > page.items.size()));
  if (window_scoped) {
    root.Set("windowSize", json::Value::Integer(page.items.size()));
    root.Set("windowCapacity", json::Value::Integer(kListLimit));
  }
  result.ok = true;
  result.result_json = json::Serialize(root);
  return result;
}

McpCallResult SearchFlows(const std::string& arguments, McpContext& context) {
  McpCallResult result;
  json::Value args;
  if (!json::Parse(arguments, &args).ok || !args.IsObject()) {
    args = json::Value::Object();
  }
  // A history-scoped search reads one archive and reports hits by
  // `recordIndex` inside it. Archived records have no live recordId, so mixing
  // both sources in one result would produce identifiers the caller cannot use.
  const HistoryTarget history = ResolveHistoryTarget(args, context);
  if (history.requested) {
    if (!history.error.empty()) {
      result.error = history.error;
      return result;
    }
    const std::string keyword = LowerAscii(Text(args, "query"));
    const int64_t offset = Number(args, "offset", 0);
    const int64_t limit = Number(args, "limit", 50);
    if (offset < 0 || offset > std::numeric_limits<uint32_t>::max()) {
      result.error = "invalid_offset";
      return result;
    }
    if (limit <= 0 || limit > static_cast<int64_t>(kListLimit)) {
      result.error = "invalid_limit";
      return result;
    }
    const capture::ArchiveReadReport archive =
        capture::HistoryCoordinator::ReadArchive(history.path);
    if (!archive.ok()) {
      result.error = archive.error.empty() ? "history_read_failed"
                                           : archive.error;
      return result;
    }
    json::Value hits = json::Value::Array();
    uint32_t matched = 0;
    uint32_t emitted = 0;
    bool has_more = false;
    for (std::size_t index = 0; index < archive.lines.size(); ++index) {
      json::Value entry;
      if (!json::Parse(archive.lines[index], &entry).ok || !entry.IsObject())
        continue;
      const json::Value* request = Find(entry, "request");
      const std::string method =
          request != nullptr ? Text(*request, "method") : "";
      const std::string url = request != nullptr ? Text(*request, "url") : "";
      if (!keyword.empty() && LowerAscii(method).find(keyword) ==
                                  std::string::npos &&
          LowerAscii(url).find(keyword) == std::string::npos) {
        continue;
      }
      if (matched++ < static_cast<uint32_t>(offset)) continue;
      if (emitted >= static_cast<uint32_t>(limit)) {
        has_more = true;
        break;
      }
      const json::Value* response = Find(entry, "response");
      json::Value item = json::Value::Object();
      item.Set("recordIndex", json::Value::Integer(static_cast<int64_t>(index)));
      item.Set("method", json::Value::String(method));
      item.Set("url", json::Value::String(url));
      item.Set("status",
               json::Value::Integer(response != nullptr ? Number(*response, "status")
                                                       : 0));
      hits.Push(item);
      ++emitted;
    }
    json::Value root = json::Value::Object();
    root.Set("source", json::Value::String("history"));
    root.Set("historyId", json::Value::String(history.name));
    root.Set("hits", hits);
    root.Set("total", json::Value::Integer(static_cast<int64_t>(matched)));
    root.Set("hasMore", json::Value::Bool(has_more));
    result.ok = true;
    result.result_json = json::Serialize(root);
    return result;
  }
  if (context.index == nullptr) {
    result.error = "index_unavailable";
    return result;
  }
  query::QueryPage page;
  if (context.index->Query(0, kListLimit, &page) != query::QueryStatus::kOk) {
    result.error = "query_failed";
    return result;
  }
  std::vector<query::SearchDocument> documents;
  documents.reserve(page.items.size());
  for (const auto& summary : page.items) {
    documents.push_back(SearchDocumentFromSummary(summary));
  }
  query::SearchQuery query;
  query.keyword = Text(args, "query");
  query.offset = static_cast<uint32_t>(Number(args, "offset", 0));
  query.limit = static_cast<uint32_t>(Number(args, "limit", 50));
  query.fields = {query::SearchField::kUrl, query::SearchField::kMethod};
  if (query.limit == 0) {
    query.limit = 50;
  }
  const query::SearchResult search =
      query::Search(documents, query, Number(args, "nowMs", 0));
  json::Value hits = json::Value::Array();
  for (const auto& hit : search.hits) {
    json::Value item = json::Value::Object();
    item.Set("recordId", json::Value::Integer(static_cast<int64_t>(hit.record_id)));
    item.Set("method", json::Value::String(hit.method));
    item.Set("url", json::Value::String(hit.url));
    item.Set("status", json::Value::Integer(hit.status));
    hits.Push(item);
  }
  json::Value root = json::Value::Object();
  root.Set("hits", hits);
  root.Set("total", json::Value::Integer(search.total));
  root.Set("windowTotal", json::Value::Integer(page.total));
  root.Set("windowSize", json::Value::Integer(page.items.size()));
  root.Set("windowLimited", json::Value::Bool(page.total > page.items.size()));
  result.ok = true;
  result.result_json = json::Serialize(root);
  return result;
}

McpCallResult GetFlowDetail(const std::string& arguments, McpContext& context) {
  McpCallResult result;
  json::Value args = json::Value::Object();
  json::Parse(arguments, &args);
  // A history-backed read is served entirely from the archive, so it must be
  // dispatched before the live-index guard: an archived record has no entry in
  // the in-memory index and would otherwise be reported as record_not_found.
  const HistoryTarget history = ResolveHistoryTarget(args, context);
  if (history.requested) {
    if (!history.error.empty()) {
      result.error = history.error;
      return result;
    }
    json::Value entry;
    std::string read_error;
    if (!ReadHistoryEntry(history, Number(args, "recordIndex", 0), &entry,
                          &read_error)) {
      result.error = read_error;
      return result;
    }
    const json::Value* request = Find(entry, "request");
    const json::Value* response = Find(entry, "response");
    json::Value root = json::Value::Object();
    root.Set("source", json::Value::String("history"));
    root.Set("historyId", json::Value::String(history.name));
    root.Set("historyPath", json::Value::String(history.path));
    root.Set("recordIndex", json::Value::Integer(Number(args, "recordIndex", 0)));
    root.Set("method",
             json::Value::String(request != nullptr ? Text(*request, "method") : ""));
    root.Set("url",
             json::Value::String(request != nullptr ? Text(*request, "url") : ""));
    root.Set("status", json::Value::Integer(
                           response != nullptr ? Number(*response, "status") : 0));
    root.Set("reason", json::Value::String(
                           response != nullptr ? Text(*response, "statusText") : ""));
    root.Set("protocol", json::Value::String(
                             request != nullptr ? Text(*request, "httpVersion") : ""));
    root.Set("startedDateTime",
             json::Value::String(Text(entry, "startedDateTime")));
    root.Set("requestHeaders",
             HarHeadersJson(request, context.redact_content));
    root.Set("responseHeaders",
             HarHeadersJson(response, context.redact_content));
    root.Set("headersRedacted", json::Value::Bool(context.redact_content));
    // Archives never carry the live stream frames; say so explicitly instead of
    // returning an empty list that reads as "there were none".
    root.Set("framesAvailable", json::Value::Bool(false));
    result.ok = true;
    result.result_json = json::Serialize(root);
    return result;
  }
  if (context.index == nullptr) {
    result.error = "index_unavailable";
    return result;
  }
  query::RecordSummary summary;
  uint64_t record_id = 0;
  const RecordIdStatus id_status = RecordIdArg(args, &record_id);
  if (id_status != RecordIdStatus::kOk) {
    result.error = "invalid_record_id";
    return result;
  }
  if (context.index->Find(record_id, &summary) != query::QueryStatus::kOk) {
    result.error = "record_not_found";
    return result;
  }
  json::Value root = SummaryJson(summary);
  root.Set("protocol", json::Value::String(summary.protocol));
  root.Set("reason", json::Value::String(summary.reason));
  root.Set("requestHeaders",
           HeadersJson(summary.request_headers, context.redact_content));
  root.Set("responseHeaders",
           HeadersJson(summary.response_headers, context.redact_content));
  root.Set("headersRedacted", json::Value::Bool(context.redact_content));
  result.ok = true;
  result.result_json = json::Serialize(root);
  return result;
}

McpCallResult GetFlowBody(const std::string& arguments, McpContext& context) {
  McpCallResult result;
  if (context.redact_content) {
    result.error = "raw_content_redacted";
    return result;
  }
  json::Value args = json::Value::Object();
  json::Parse(arguments, &args);
  const std::string direction = Text(args, "direction", "response");
  // Archived bodies live inline in the HAR entry as base64 text, so they are
  // read from the archive and sliced with the same offset/length contract the
  // live body store uses.
  const HistoryTarget history = ResolveHistoryTarget(args, context);
  if (history.requested) {
    if (!history.error.empty()) {
      result.error = history.error;
      return result;
    }
    json::Value entry;
    std::string read_error;
    if (!ReadHistoryEntry(history, Number(args, "recordIndex", 0), &entry,
                          &read_error)) {
      result.error = read_error;
      return result;
    }
    const json::Value* request = Find(entry, "request");
    const json::Value* response = Find(entry, "response");
    const HarPayload payload =
        direction == "request" ? ReadHarPayload(request, "postData")
                               : ReadHarPayload(response, "content");
    if (!payload.present) {
      result.error = "body_not_found";
      return result;
    }
    std::string decoded;
    if (payload.base64) {
      if (!DecodeBase64(payload.text, &decoded)) {
        result.error = "body_decode_failed";
        return result;
      }
    } else {
      decoded = payload.text;
    }
    const auto offset = Number(args, "offset", 0);
    const auto length = Number(args, "length", 4096);
    if (offset < 0 || static_cast<uint64_t>(offset) > decoded.size()) {
      result.error = "invalid_offset";
      return result;
    }
    if (length < 0 || length > 65536) {
      result.error = "invalid_length";
      return result;
    }
    const uint64_t count = std::min<uint64_t>(
        static_cast<uint64_t>(length), decoded.size() - static_cast<uint64_t>(offset));
    json::Value root = json::Value::Object();
    root.Set("source", json::Value::String("history"));
    root.Set("historyId", json::Value::String(history.name));
    root.Set("direction", json::Value::String(direction));
    root.Set("totalBytes",
             json::Value::Integer(static_cast<int64_t>(decoded.size())));
    root.Set("base64",
             json::Value::String(Base64(decoded.substr(
                 static_cast<std::size_t>(offset), static_cast<std::size_t>(count)))));
    root.Set("length", json::Value::Integer(static_cast<int64_t>(count)));
    result.ok = true;
    result.result_json = json::Serialize(root);
    return result;
  }
  if (context.index == nullptr || context.bodies == nullptr) {
    result.error = "body_store_unavailable";
    return result;
  }
  uint64_t record_id = 0;
  if (RecordIdArg(args, &record_id) != RecordIdStatus::kOk) {
    result.error = "invalid_record_id";
    return result;
  }
  query::RecordSummary summary;
  if (context.index->Find(record_id, &summary) != query::QueryStatus::kOk) {
    // Distinguish an unknown/released flow from an existing flow whose body
    // bytes are absent, just like detail and message reads.
    result.error = "record_not_found";
    return result;
  }
  const uint64_t body_id =
      direction == "request" ? summary.request_body_id : summary.response_body_id;
  const auto offset=Number(args,"offset",0),length=Number(args,"length",4096);
  capture::BodyMeta meta;
  if(context.bodies->Meta(body_id,&meta)!=capture::BodyStatus::kOk){result.error="body_not_found";return result;}
  if(offset<0||static_cast<uint64_t>(offset)>meta.total_bytes){result.error="invalid_offset";return result;}
  if(length<0||length>65536){result.error="invalid_length";return result;}
  std::string data;
  auto count=std::min<uint64_t>(static_cast<uint64_t>(length),meta.total_bytes-static_cast<uint64_t>(offset));
  if(context.bodies->Read(body_id,static_cast<uint64_t>(offset),static_cast<std::size_t>(count),&data)!=capture::BodyStatus::kOk){result.error="body_read_failed";return result;}
  json::Value root = json::Value::Object();
  root.Set("base64", json::Value::String(Base64(data)));
  root.Set("length", json::Value::Integer(static_cast<int64_t>(data.size())));
  result.ok = true;
  result.result_json = json::Serialize(root);
  return result;
}

McpCallResult GetFlowMessages(const std::string& arguments,
                              McpContext& context) {
  McpCallResult result;
  if (context.redact_content) {
    result.error = "raw_content_redacted";
    return result;
  }
  json::Value args = json::Value::Object();
  json::Parse(arguments, &args);
  // History archives store one HAR entry per line and never persist the live
  // stream frames, so a history request has a defined answer: this capability
  // does not exist for archives. Returning an empty frame list would read as
  // "the record had no frames", which is a different and false claim.
  const HistoryTarget history = ResolveHistoryTarget(args, context);
  if (history.requested) {
    result.error = history.error.empty() ? "frames_unavailable_for_history"
                                        : history.error;
    return result;
  }
  if (context.index == nullptr) {
    result.error = "index_unavailable";
    return result;
  }
  std::vector<std::string> frames;
  uint64_t record_id = 0;
  if (RecordIdArg(args, &record_id) != RecordIdStatus::kOk) {
    result.error = "invalid_record_id";
    return result;
  }
  query::RecordSummary summary;
  if (context.index->Find(record_id, &summary) != query::QueryStatus::kOk) {
    // Check existence before paging frames: an unknown/released flow is not
    // the same as an existing flow with no frame data at this offset.
    result.error = "record_not_found";
    return result;
  }
  if (context.index->FramePage(
          record_id,
          static_cast<uint32_t>(Number(args, "start")),
          static_cast<uint32_t>(Number(args, "count", 50)), &frames) !=
      query::QueryStatus::kOk) {
    result.error = "frames_not_found";
    return result;
  }
  json::Value items = json::Value::Array();
  for (const auto& frame : frames) {
    items.Push(json::Value::String(frame));
  }
  json::Value root = json::Value::Object();
  root.Set("frames", items);
  result.ok = true;
  result.result_json = json::Serialize(root);
  return result;
}

McpCallResult ListHistories(const std::string& arguments,
                            McpContext& context) {
  McpCallResult result;
  if (context.history == nullptr) {
    result.error = "history_unavailable";
    return result;
  }
  json::Value args = json::Value::Object();
  json::Parse(arguments, &args);
  capture::HistoryIndex index;
  std::string error;
  if (!context.history->LoadIndex(&index, &error)) {
    result.error = error.empty() ? "history_index_failed" : error;
    return result;
  }
  uint32_t offset = 0;
  uint32_t limit = 50;
  if (!Uint32Argument(args, "offset", 0, &offset)) {
    result.error = "invalid_offset";
    return result;
  }
  if (!Uint32Argument(args, "limit", 50, &limit) || limit > kListLimit) {
    result.error = "invalid_limit";
    return result;
  }
  const auto page = capture::HistoryCoordinator::Page(index, offset, limit);
  json::Value items = json::Value::Array();
  for (const auto& entry : page) {
    json::Value item = json::Value::Object();
    item.Set("name", json::Value::String(entry.name));
    item.Set("path", json::Value::String(entry.path));
    item.Set("requestLength",
             json::Value::Integer(static_cast<int64_t>(entry.request_length)));
    item.Set("fileSize", json::Value::Integer(entry.file_size));
    item.Set("createTime", json::Value::Integer(entry.create_time_ms));
    items.Push(item);
  }
  json::Value root = json::Value::Object();
  root.Set("items", items);
  root.Set("generation", json::Value::String(index.generation));
  result.ok = true;
  result.result_json = json::Serialize(root);
  return result;
}

McpCallResult SendRequest(const std::string& arguments, const McpContext& context) {
  McpCallResult result;
  json::Value args = json::Value::Object();
  if (!json::Parse(arguments, &args).ok || !args.IsObject()) {
    result.error = "invalid_arguments";
    return result;
  }
  tools::HttpSpec spec;
  spec.ca_directory=context.ca_directory;spec.ca_pem=context.ca_pem;
  // An MCP client is untrusted input: it may only reach public addresses.
  spec.scope = tools::OutboundScope::kPublicOnly;
  spec.method = Text(args, "method", "GET");
  spec.url = Text(args, "url");
  spec.body = Text(args, "body");
  if (spec.url.empty()) {
    result.error = "url_missing";
    return result;
  }
  const json::Value* headers = Find(args, "headers");
  if (headers != nullptr && headers->IsArray()) {
    for (const auto& header : headers->array) {
      spec.headers.push_back({Text(header, "name"), Text(header, "value")});
    }
  }
  const auto outcome = tools::ExecuteHttp(spec);
  if (!outcome.ok) {
    result.error = outcome.error;
    return result;
  }
  json::Value root = json::Value::Object();
  root.Set("status", json::Value::Integer(outcome.status));
  if (!context.redact_content)
    root.Set("body", json::Value::String(outcome.body));
  else
    root.Set("bodyRedacted", json::Value::Bool(true));
  root.Set("elapsedMs", json::Value::Integer(outcome.elapsed_ms));
  result.ok = true;
  result.result_json = json::Serialize(root);
  return result;
}

McpCallResult ReplayFlow(const std::string& arguments, McpContext& context) {
  McpCallResult result;
  if (context.replay == nullptr) {
    result.error = "replay_unavailable";
    return result;
  }
  json::Value args = json::Value::Object();
  json::Parse(arguments, &args);
  const auto outcome =
      context.replay->Execute(static_cast<uint64_t>(Number(args, "replayId")));
  if (!outcome.ok) {
    result.error = outcome.error;
    return result;
  }
  json::Value root = json::Value::Object();
  root.Set("status", json::Value::Integer(outcome.status));
  if (!context.redact_content)
    root.Set("body", json::Value::String(outcome.body));
  else
    root.Set("bodyRedacted", json::Value::Bool(true));
  result.ok = true;
  result.result_json = json::Serialize(root);
  return result;
}


McpCallResult SuccessResult(const std::string& json) {
  McpCallResult result;
  result.ok = true;
  result.result_json = json;
  return result;
}

McpCallResult ErrorResult(const std::string& error) {
  McpCallResult result;
  result.ok = false;
  result.error = error;
  return result;
}

bool ParseArgs(const std::string& text, json::Value* out) {
  if (text.empty()) {
    *out = json::Value::Object();
    return true;
  }
  return json::Parse(text, out).ok && out->IsObject();
}

McpCallResult FromRule(const RuleResult& rule) {
  if (rule.ok) {
    return SuccessResult(rule.json);
  }
  McpCallResult result = ErrorResult(rule.error);
  result.details_json = rule.details_json;
  return result;
}

McpCallResult RuleCreate(McpContext& context, const std::string& kind,
                         const json::Value& args) {
  if (context.rules == nullptr) {
    return ErrorResult("rule_service_unavailable");
  }
  return FromRule(context.rules->Create(kind, args));
}

McpCallResult RuleRemove(McpContext& context, const std::string& kind,
                         const json::Value& args) {
  if (context.rules == nullptr) {
    return ErrorResult("rule_service_unavailable");
  }
  return FromRule(context.rules->Remove(kind, args));
}

McpCallResult RuleUpdate(McpContext& context, const std::string& kind,
                         const json::Value& args) {
  if (context.rules == nullptr) {
    return ErrorResult("rule_service_unavailable");
  }
  return FromRule(context.rules->Update(kind, args));
}

McpCallResult AddFavoriteTool(const json::Value& args, McpContext& context) {
  if (context.index == nullptr || context.favorites == nullptr) {
    return ErrorResult("favorite_unavailable");
  }
  const json::Value* id_value = Find(args, "id");
  if (id_value == nullptr) return ErrorResult("invalid_record_id");
  const bool textual = id_value->IsString();
  const std::string id = textual ? id_value->string_value : id_value->number_text;
  uint64_t record_id = 0;
  if ((!textual && !id_value->IsNumber()) ||
      !ParseDecimalRecordId(id, &record_id)) {
    return ErrorResult("invalid_record_id");
  }
  query::RecordSummary summary;
  if (context.index->Find(record_id, &summary) != query::QueryStatus::kOk) {
    return ErrorResult("request_expired");
  }
  capture::FavoriteRecord record;
  record.request_id = id;
  record.name = summary.url;
  record.request = json::Value::Object();
  record.request.Set("_id", json::Value::String(id));
  record.request.Set("uri", json::Value::String(summary.url));
  record.request.Set("method", json::Value::String(summary.method));
  record.request.Set("headers", json::Value::Array());
  record.request.Set("body", json::Value::String(""));
  record.has_response = false;
  const capture::FavoriteAddResult added = context.favorites->Add(std::move(record));
  if (!added.ok) {
    return ErrorResult(added.error.empty() ? "favorite_save_failed" : added.error);
  }
  return SuccessResult("{\"saved\":true,\"id\":\"" + id + "\"}");
}

std::string ShellSingleQuotedValue(const std::string& value) {
  std::string escaped;
  for (const char ch : value) {
    if (ch == '\'') {
      // CurlExport wraps the value in single quotes. Close the quote, add
      // an escaped quote, then reopen the original quoted region.
      escaped.append("'\\''");
    } else {
      escaped.push_back(ch);
    }
  }
  return escaped;
}

std::string CurlExportForMcp(const tools::CurlRequest& request) {
  std::string curl = tools::CurlExport(request);
  const std::string marker = "   --data '";
  const std::size_t position = curl.find(marker);
  if (position != std::string::npos) {
    // --data treats a leading @value as a file reference. Captured text must
    // never make curl read an unrelated local file during reproduction.
    curl.replace(position, marker.size(), "   --data-raw '");
  }
  return curl;
}

tools::CurlRequest ShellEscapedCurlRequest(tools::CurlRequest request) {
  request.method = ShellSingleQuotedValue(request.method);
  request.url = ShellSingleQuotedValue(request.url);
  request.body = ShellSingleQuotedValue(request.body);
  for (auto& header : request.headers) {
    header.first = ShellSingleQuotedValue(header.first);
    header.second = ShellSingleQuotedValue(header.second);
  }
  return request;
}

tools::CurlRequest BuildExportRequest(const query::RecordSummary& summary,
                                      const ExportBody& body,
                                      McpContext& context) {
  tools::CurlRequest request;
  request.method = summary.method;
  request.url = summary.url;
  if (!context.redact_content) {
    request.headers = ExportHeaders(summary.request_headers);
    request.body = body.text;
  }
  return request;
}

json::Value HeaderPairsJson(
    const std::vector<std::pair<std::string, std::string>>& headers) {
  json::Value rows = json::Value::Array();
  for (const auto& header : headers) {
    json::Value row = json::Value::Array();
    row.Push(json::Value::String(header.first));
    row.Push(json::Value::String(header.second));
    rows.Push(std::move(row));
  }
  return rows;
}

std::string FetchCode(const tools::CurlRequest& request) {
  json::Value options = json::Value::Object();
  options.Set("method", json::Value::String(request.method));
  if (!request.headers.empty()) {
    // Array pairs preserve repeated header names (for example Cookie or
    // custom multi-value fields), unlike a JSON object keyed by name.
    options.Set("headers", HeaderPairsJson(request.headers));
  }
  if (!request.body.empty()) {
    options.Set("body", json::Value::String(request.body));
  }
  return "fetch(" + JavascriptString(request.url) + ", " +
         json::Serialize(options) + ")";
}

std::string PythonCode(const tools::CurlRequest& request) {
  std::string code = "import requests\nrequests.request(" +
                     PythonString(request.method) + ", " +
                     PythonString(request.url);
  if (!request.headers.empty()) {
    json::Value headers = json::Value::Object();
    for (const auto& header : request.headers) {
      const json::Value* existing = nullptr;
      for (auto& entry : headers.object) {
        if (entry.first == header.first) {
          existing = &entry.second;
          break;
        }
      }
      if (existing == nullptr) {
        headers.Set(header.first, json::Value::String(header.second));
      } else {
        const std::string combined =
            existing->string_value + ", " + header.second;
        headers.Set(header.first, json::Value::String(combined));
      }
    }
    code += ", headers=" + json::Serialize(headers);
  }
  if (!request.body.empty()) {
    code += ", data=" + PythonString(request.body);
  }
  code += ")";
  return code;
}

McpCallResult ExportFlowCurlTool(const json::Value& args, McpContext& context) {
  if (context.index == nullptr) {
    return ErrorResult("index_unavailable");
  }
  query::RecordSummary summary;
  uint64_t record_id = 0;
  if (RecordIdArg(args, &record_id) != RecordIdStatus::kOk) {
    return ErrorResult("invalid_record_id");
  }
  if (context.index->Find(record_id, &summary) != query::QueryStatus::kOk) {
    return ErrorResult("request_expired");
  }
  const ExportBody body = ReadExportBody(summary, context);
  const tools::CurlRequest request =
      BuildExportRequest(summary, body, context);
  json::Value root = json::Value::Object();
  root.Set("curl",
           json::Value::String(CurlExportForMcp(ShellEscapedCurlRequest(request))));
  AddExportMetadata(&root, body, !context.redact_content);
  return SuccessResult(SerializeExportResult(root, context));
}

McpCallResult GenerateCodeTool(const json::Value& args, McpContext& context) {
  if (context.index == nullptr) {
    return ErrorResult("index_unavailable");
  }
  query::RecordSummary summary;
  uint64_t record_id = 0;
  if (RecordIdArg(args, &record_id) != RecordIdStatus::kOk) {
    return ErrorResult("invalid_record_id");
  }
  if (context.index->Find(record_id, &summary) != query::QueryStatus::kOk) {
    return ErrorResult("request_expired");
  }
  const std::string language = Text(args, "language", "curl");
  if (language != "curl" && language != "fetch" && language != "python") {
    return ErrorResult("invalid_language");
  }
  const ExportBody body = ReadExportBody(summary, context);
  const tools::CurlRequest request =
      BuildExportRequest(summary, body, context);
  std::string code;
  if (language == "curl") {
    code = CurlExportForMcp(ShellEscapedCurlRequest(request));
  } else if (language == "fetch") {
    code = FetchCode(request);
  } else {
    code = PythonCode(request);
  }
  json::Value root = json::Value::Object();
  root.Set("language", json::Value::String(language));
  root.Set("code", json::Value::String(code));
  AddExportMetadata(&root, body, !context.redact_content);
  return SuccessResult(SerializeExportResult(root, context));
}

McpCallResult ClearSessionTool(const json::Value& args, McpContext& context) {
  const json::Value* confirm = args.Find("confirm");
  if (confirm == nullptr || !confirm->IsBool() || !confirm->AsBool(false)) {
    return ErrorResult("confirm_required");
  }
  if (context.app == nullptr) {
    return ErrorResult("clear_unavailable");
  }
  const runtime::DispatchResult cleared = context.app->Handle("clear", "");
  if (!cleared.ok) {
    return ErrorResult(cleared.error);
  }
  return SuccessResult("{\"cleared\":true}");
}

McpCallResult RuntimeTool(const std::string& name, const json::Value& args,
                          McpContext& context) {
  if (!context.runtime_action) {
    McpCallResult result;
    result.ok = false;
    result.implemented = false;
    result.error = "action_unavailable:" + name;
    return result;
  }
  return context.runtime_action(name, json::Serialize(args));
}

McpCallResult DispatchToolInternal(const std::string& name,
                                   const std::string& arguments_json,
                                   McpContext& context) {
  json::Value arguments = json::Value::Object();
  const bool arguments_ok = ParseArgs(arguments_json, &arguments);
  if (!arguments_ok) return ErrorResult("invalid_arguments");
  if (name == "list_rules") {
    if (context.rules == nullptr) {
      return ErrorResult("rule_service_unavailable");
    }
    return FromRule(context.rules->ListRules());
  }
  if (name == "list_hosts") {
    if (context.rules == nullptr) {
      return ErrorResult("rule_service_unavailable");
    }
    return FromRule(context.rules->ListHosts());
  }
  if (name == "get_script_template") {
    if (context.rules == nullptr) {
      return ErrorResult("rule_service_unavailable");
    }
    json::Value root = json::Value::Object();
    root.Set("template", json::Value::String(context.rules->ScriptTemplate()));
    return SuccessResult(json::Serialize(root));
  }
  if (name == "get_rewrite_detail") {
    if (context.rules == nullptr) {
      return ErrorResult("rule_service_unavailable");
    }
    return FromRule(context.rules->RewriteDetail(arguments));
  }
  if (name == "get_script_detail") {
    if (context.rules == nullptr) {
      return ErrorResult("rule_service_unavailable");
    }
    return FromRule(context.rules->ScriptDetail(arguments));
  }
  if (name == "create_block") {
    return RuleCreate(context, "block", arguments);
  }
  if (name == "remove_block") {
    return RuleRemove(context, "block", arguments);
  }
  if (name == "update_block") {
    return RuleUpdate(context, "block", arguments);
  }
  if (name == "create_breakpoint") {
    return RuleCreate(context, "breakpoint", arguments);
  }
  if (name == "remove_breakpoint") {
    return RuleRemove(context, "breakpoint", arguments);
  }
  if (name == "update_breakpoint") {
    return RuleUpdate(context, "breakpoint", arguments);
  }
  if (name == "create_map_local") {
    return RuleCreate(context, "map", arguments);
  }
  if (name == "remove_map_rule") {
    return RuleRemove(context, "map", arguments);
  }
  if (name == "update_map_local") {
    return RuleUpdate(context, "map", arguments);
  }
  if (name == "create_rewrite") {
    return RuleCreate(context, "rewrite", arguments);
  }
  if (name == "create_redirect") {
    const json::Value* target = Find(arguments, "target_url");
    if (target == nullptr || !target->IsString() ||
        target->string_value.empty()) {
      return ErrorResult("invalid_argument");
    }
    json::Value redirect = arguments;
    redirect.Set("type", json::Value::String("redirect"));
    json::Value operations = json::Value::Array();
    json::Value operation = json::Value::Object();
    operation.Set("type", json::Value::String("redirect"));
    operation.Set("enabled", json::Value::Bool(true));
    operation.Set("redirectUrl", json::Value::String(Text(arguments, "target_url")));
    operations.Push(operation);
    redirect.Set("operations", operations);
    return RuleCreate(context, "rewrite", redirect);
  }
  if (name == "remove_rewrite_rule") {
    return RuleRemove(context, "rewrite", arguments);
  }
  if (name == "update_redirect" || name == "update_rewrite") {
    return RuleUpdate(context, "rewrite", arguments);
  }
  if (name == "create_script") {
    return RuleCreate(context, "script", arguments);
  }
  if (name == "remove_script") {
    return RuleRemove(context, "script", arguments);
  }
  if (name == "update_script") {
    return RuleUpdate(context, "script", arguments);
  }
  if (name == "create_surge_rule") {
    return RuleCreate(context, "surge", arguments);
  }
  if (name == "remove_surge_rule") {
    return RuleRemove(context, "surge", arguments);
  }
  if (name == "update_surge_rule") {
    return RuleUpdate(context, "surge", arguments);
  }
  if (name == "create_plugin") {
    return RuleCreate(context, "plugin", arguments);
  }
  if (name == "remove_plugin") {
    return RuleRemove(context, "plugin", arguments);
  }
  if (name == "update_plugin") {
    return RuleUpdate(context, "plugin", arguments);
  }
  if (name == "add_host") {
    if (context.rules == nullptr) {
      return ErrorResult("rule_service_unavailable");
    }
    return FromRule(context.rules->AddHost(arguments));
  }
  if (name == "remove_host") {
    if (context.rules == nullptr) {
      return ErrorResult("rule_service_unavailable");
    }
    return FromRule(context.rules->RemoveHost(arguments));
  }
  if (name == "set_hosts_enabled") {
    if (context.rules == nullptr) {
      return ErrorResult("rule_service_unavailable");
    }
    return FromRule(context.rules->SetHostsEnabled(arguments));
  }
  if (name == "set_rules_enabled") {
    if (context.rules == nullptr) {
      return ErrorResult("rule_service_unavailable");
    }
    return FromRule(context.rules->SetRulesEnabled(arguments));
  }
  if (name == "sort_rules") {
    if (context.rules == nullptr) {
      return ErrorResult("rule_service_unavailable");
    }
    return FromRule(context.rules->SortRules(arguments));
  }
  if (name == "add_favorite") {
    return AddFavoriteTool(arguments, context);
  }
  if (name == "export_flow_curl") {
    return ExportFlowCurlTool(arguments, context);
  }
  if (name == "generate_code") {
    return GenerateCodeTool(arguments, context);
  }
  if (name == "clear_session") {
    return ClearSessionTool(arguments, context);
  }
  if (name == "set_system_proxy" || name == "toggle_recording" ||
      name == "enable_ssl_proxying" || name == "get_certificate_status" ||
      name == "get_ssl_proxying_list") {
    return RuntimeTool(name, arguments, context);
  }
  if (name == "list_flows") {
    return ListFlows(arguments, context);
  }
  if (name == "search_flows") {
    return SearchFlows(arguments_json, context);
  }
  if (name == "get_flow_detail") {
    return GetFlowDetail(arguments_json, context);
  }
  if (name == "get_flow_body") {
    return GetFlowBody(arguments_json, context);
  }
  if (name == "get_flow_messages") {
    return GetFlowMessages(arguments_json, context);
  }
  if (name == "list_histories") {
    return ListHistories(arguments_json, context);
  }
  if (name == "send_request") {
    return SendRequest(arguments_json, context);
  }
  if (name == "replay_flow") {
    return ReplayFlow(arguments_json, context);
  }
  if (name == "get_proxy_status" && context.proxy_status) {
    McpCallResult result;
    result.ok = true;
    result.result_json = context.proxy_status();
    return result;
  }
  return ErrorResult("unknown_tool");
}

}  // namespace

McpCallResult DispatchTool(const std::string& name,
                           const std::string& arguments_json,
                           McpContext& context) {
  if (!IsRuleTool(name) || context.rules == nullptr)
    return DispatchToolInternal(name, arguments_json, context);
  json::Value arguments;
  if (!ParseArgs(arguments_json, &arguments))
    return ErrorResult("invalid_arguments");
  int64_t expected_revision = -1;
  if (!RuleService::ParseRevision(arguments, &expected_revision))
    return ErrorResult("invalid_argument");
  const int64_t current_revision = context.rules->revision();
  if (expected_revision >= 0 && expected_revision != current_revision) {
    McpCallResult conflict = ErrorResult("rules_changed");
    return AnnotateRuleResult(std::move(conflict), current_revision);
  }
  return AnnotateRuleResult(
      DispatchToolInternal(name, arguments_json, context), current_revision);
}

McpCallResult AnnotateRuleResult(McpCallResult result, int64_t revision) {
  if (result.ok) {
    json::Value root;
    if (json::Parse(result.result_json, &root).ok && root.IsObject()) {
      root.Set("revision", json::Value::Integer(revision));
      result.result_json = json::Serialize(root);
    }
    return result;
  }
  if (result.error == "rules_changed" && result.details_json.empty()) {
    json::Value details = json::Value::Object();
    details.Set("current_revision", json::Value::Integer(revision));
    result.details_json = json::Serialize(details);
  }
  return result;
}

}  // namespace aquascope::mcp
