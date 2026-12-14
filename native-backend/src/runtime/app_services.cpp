#include "app_services.h"

#include <algorithm>
#include <cerrno>
#include <cstddef>
#include <cstdio>
#include <cstdlib>
#include <ctime>
#include <utility>
#include <vector>

#include "../export/exporter.h"
#include "../codec/compression.h"
#include "../codec/text_preview.h"
#include "../storage/json_value.h"
#include "../tools/tools.h"
#include "../tools/json_tree.h"

namespace aquascope::runtime {
namespace {

constexpr std::size_t kMaxBodyPage = 4u * 1024u * 1024u;
constexpr std::size_t kMaxCopyBytes = 1024u * 1024u;
constexpr std::size_t kMaxJsonBytes = 1024u * 1024u;
constexpr std::size_t kMaxUrl = 16384;

DispatchResult Failure(const std::string& error) {
  DispatchResult result;
  result.ok = false;
  result.error = error;
  return result;
}

DispatchResult Success(const std::string& output) {
  DispatchResult result;
  result.ok = true;
  result.output = output;
  return result;
}

std::string Clip(const std::string& value, std::size_t limit) {
  return value.size() <= limit ? value : value.substr(0, limit);
}

std::string IsoFromMs(int64_t milliseconds) {
  const std::time_t seconds = static_cast<std::time_t>(milliseconds / 1000);
  std::tm utc{};
#ifdef _WIN32
  gmtime_s(&utc, &seconds);
#else
  gmtime_r(&seconds, &utc);
#endif
  const int fraction = static_cast<int>(milliseconds % 1000);
  char buffer[40];
  std::snprintf(buffer, sizeof(buffer), "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
                utc.tm_year + 1900, utc.tm_mon + 1, utc.tm_mday, utc.tm_hour,
                utc.tm_min, utc.tm_sec, fraction < 0 ? fraction + 1000 : fraction);
  return buffer;
}

std::string HexText(const std::string& bytes, std::size_t offset) {
  static const char* kHex = "0123456789abcdef";
  std::string output;
  for (std::size_t position = 0; position < bytes.size(); position += 16) {
    char line[16];
    std::snprintf(line, sizeof(line), "%08zx  ",
                  offset + position);
    output.append(line);
    const std::size_t end = std::min(bytes.size(), position + 16);
    for (std::size_t index = position; index < end; ++index) {
      if (index != position) {
        output.push_back(' ');
      }
      const unsigned char value = static_cast<unsigned char>(bytes[index]);
      output.push_back(kHex[value >> 4]);
      output.push_back(kHex[value & 0x0f]);
    }
    output.push_back('\n');
  }
  return output;
}

const json::Value* Get(const json::Value& value, const std::string& key) {
  return value.IsObject() ? value.Find(key) : nullptr;
}

std::string Text(const json::Value& value, const std::string& key,
                 const std::string& fallback = "") {
  const json::Value* found = Get(value, key);
  return found != nullptr ? found->AsString(fallback) : fallback;
}

int64_t Number(const json::Value& value, const std::string& key,
               int64_t fallback = 0) {
  const json::Value* found = Get(value, key);
  if(!found)return fallback;
  if(found->IsString()){try{std::size_t used;auto parsed=std::stoll(found->string_value,&used);return used==found->string_value.size()?parsed:fallback;}catch(...){return fallback;}}
  return found->AsInt(fallback);
}

bool ParseObject(const std::string& payload, json::Value* out) {
  if (payload.empty()) {
    *out = json::Value::Object();
    return true;
  }
  return json::Parse(payload, out).ok && out->IsObject();
}

uint32_t DirectionOf(const json::Value& args) {
  const json::Value* side = Get(args, "side");
  if (side != nullptr) {
    return side->AsString("response") == "request" ? 0 : 1;
  }
  const json::Value* direction = Get(args, "direction");
  if (direction != nullptr) {
    if (direction->IsNumber()) {
      return static_cast<uint32_t>(direction->AsInt(0));
    }
    return direction->AsString("response") == "request" ? 0 : 1;
  }
  return 1;
}

std::string SideName(uint32_t direction) {
  return direction == 0 ? "request" : "response";
}

struct InteractionGuard {
  const AppServicePorts& ports;
  explicit InteractionGuard(const AppServicePorts& value) : ports(value) {
    if (ports.interaction_begin) {
      ports.interaction_begin();
    }
  }
  ~InteractionGuard() {
    if (ports.interaction_end) {
      ports.interaction_end();
    }
  }
};

bool LooksBinary(const std::string& data) {
  // The page is embedded in a JSON string and handed to ArkTS through
  // napi_create_string_utf8, so raw bytes that are not valid UTF-8 would make
  // the whole dispatch result unparsable. Inspect the entire page: a sample
  // whose first NUL or invalid byte appears after byte 256 used to slip
  // through as "text" and surface as native_dispatch_failed in the UI.
  if (!codec::IsValidUtf8(data)) {
    return true;
  }
  for (const char ch : data) {
    const unsigned char byte = static_cast<unsigned char>(ch);
    if (byte == 0 ||
        (byte < 0x20 && byte != '\t' && byte != '\n' && byte != '\r')) {
      return true;
    }
  }
  return false;
}

// Upper bound for one zip export request. The selection arrives from the UI
// snapshot, which is itself capped, so this only guards a hand-crafted payload.
constexpr std::size_t kMaxExportRecords = 4096;

bool ParseRecordIds(const json::Value& args, std::vector<uint64_t>* ids) {
  const json::Value* found = Get(args, "recordIds");
  if (found == nullptr || found->IsNull()) {
    return false;
  }
  if (!found->IsArray() || found->array.empty() ||
      found->array.size() > kMaxExportRecords) {
    return false;
  }
  std::vector<uint64_t> values;
  values.reserve(found->array.size());
  for (const json::Value& item : found->array) {
    if (item.IsNumber()) {
      const int64_t value = item.AsInt(0);
      if (value <= 0) {
        return false;
      }
      const uint64_t id = static_cast<uint64_t>(value);
      if (std::find(values.begin(), values.end(), id) == values.end()) {
        values.push_back(id);
      }
      continue;
    }
    // The traffic list carries ids as strings.
    if (!item.IsString() || item.string_value.empty() ||
        item.string_value.size() > 20) {
      return false;
    }
    errno = 0;
    char* end = nullptr;
    const unsigned long long parsed =
        std::strtoull(item.string_value.c_str(), &end, 10);
    if (errno != 0 || end == nullptr || *end != '\0' || parsed == 0) {
      return false;
    }
    const uint64_t id = static_cast<uint64_t>(parsed);
    if (std::find(values.begin(), values.end(), id) == values.end()) {
      values.push_back(id);
    }
  }
  if (values.empty()) {
    return false;
  }
  *ids = std::move(values);
  return true;
}

std::string SerializeJob(const exporting::JobSnapshot& snapshot) {
  json::Value root = json::Value::Object();
  root.Set("version", json::Value::Integer(1));
  root.Set("jobId", json::Value::Integer(static_cast<int64_t>(snapshot.job_id)));
  root.Set("kind", json::Value::String(snapshot.kind));
  root.Set("state", json::Value::String(exporting::JobStateString(snapshot.state)));
  root.Set("processed",
           json::Value::Integer(static_cast<int64_t>(snapshot.processed)));
  root.Set("total", json::Value::Integer(static_cast<int64_t>(snapshot.total)));
  root.Set("progress", json::Value::Number(std::to_string(snapshot.progress)));
  root.Set("resultPath", json::Value::String(snapshot.result_path));
  root.Set("error", json::Value::String(snapshot.error));
  return json::Serialize(root);
}

}  // namespace

AppServices::AppServices(capture::BodyStore* bodies, query::CaptureIndex* index,
                         capture::HistoryCoordinator* history,
                         capture::FavoriteStore* favorites,
                         tools::ReplayManager* replay, AppServicePorts ports)
    : bodies_(bodies), index_(index), history_(history), favorites_(favorites),
      replay_(replay), ports_(std::move(ports)), exports_(index, bodies) {}

bool AppServices::ReadRecord(uint64_t record_id,
                             query::RecordSummary* summary,
                             std::string* error) const {
  if (index_ == nullptr) {
    *error = "index_unavailable";
    return false;
  }
  if (index_->Find(record_id, summary) != query::QueryStatus::kOk) {
    *error = "request_expired";
    return false;
  }
  return true;
}

bool AppServices::ReadBody(uint64_t record_id, uint32_t direction,
                           uint64_t offset, std::size_t length,
                           std::string* data, std::string* error) const {
  if (index_ == nullptr) {
    *error = "index_unavailable";
    return false;
  }
  if (index_->BodyPage(record_id, direction, offset,
                       static_cast<uint32_t>(length), data) !=
      query::QueryStatus::kOk) {
    *error = "no_body";
    return false;
  }
  return true;
}

DispatchResult AppServices::Snapshot() {
  if (ports_.snapshot) {
    return Success(ports_.snapshot());
  }
  uint32_t total = index_ != nullptr ? index_->Total() : 0;
  json::Value items = json::Value::Array();
  if (index_ != nullptr) {
    query::QueryPage page;
    if (index_->Query(0, 200, &page) == query::QueryStatus::kOk) {
      for (const auto& summary : page.items) {
        json::Value row = json::Value::Object();
        row.Set("id", json::Value::String(std::to_string(summary.record_id)));
        row.Set("method", json::Value::String(summary.method));
        row.Set("host", json::Value::String(""));
        row.Set("path", json::Value::String(Clip(summary.url, kMaxUrl)));
        row.Set("url", json::Value::String(Clip(summary.url, kMaxUrl)));
        row.Set("status", json::Value::Integer(summary.status));
        row.Set("reason", json::Value::String(""));
        row.Set("time", json::Value::String(IsoFromMs(summary.started_ms)));
        row.Set("type", json::Value::String("http"));
        row.Set("bytes", json::Value::Integer(static_cast<int64_t>(
                           summary.request_bytes + summary.response_bytes)));
        row.Set("duration", json::Value::String(""));
        row.Set("color", json::Value::String(""));
        items.Push(row);
      }
      total = page.total;
    }
  }
  json::Value root = json::Value::Object();
  root.Set("version", json::Value::Integer(1));
  root.Set("ready", json::Value::Bool(true));
  root.Set("fallback", json::Value::Bool(false));
  root.Set("running", json::Value::Bool(false));
  root.Set("busy", json::Value::Bool(false));
  root.Set("port", json::Value::Integer(9099));
  root.Set("total", json::Value::Integer(static_cast<int64_t>(total)));
  root.Set("confirmClear", json::Value::Bool(true));
  root.Set("error", json::Value::String(""));
  root.Set("items", items);
  return Success(json::Serialize(root));
}

DispatchResult AppServices::SetCapture(const std::string& payload) {
  if (!ports_.set_capture) {
    return Failure("ports_incomplete:set_capture");
  }
  if (payload != "true" && payload != "false") {
    return Failure("invalid_capture_state");
  }
  if (!ports_.set_capture(payload == "true")) {
    return Failure("capture_rejected");
  }
  return Success("true");
}

DispatchResult AppServices::Clear() {
  if (index_ != nullptr) {
    index_->Clear();
  }
  if (ports_.clear_capture && !ports_.clear_capture()) {
    return Failure("clear_failed");
  }
  return Success("true");
}

DispatchResult AppServices::Detail(const std::string& payload) {
  json::Value args;
  if (!ParseObject(payload, &args)) {
    return Failure("invalid_detail_arguments");
  }
  const uint64_t record_id = static_cast<uint64_t>(Number(args, "id"));
  const uint32_t direction = DirectionOf(args);
  query::RecordSummary summary;
  std::string error;
  if (!ReadRecord(record_id, &summary, &error)) {
    return Failure(error);
  }
  uint32_t frames = 0;
  if (index_ != nullptr) {
    index_->FrameCount(record_id, &frames);
  }
  const uint64_t body_bytes =
      direction == 0 ? summary.request_bytes : summary.response_bytes;
  const std::string connection =
      IsoFromMs(summary.started_ms) + " · ↑" +
      std::to_string(summary.request_bytes) + " B · ↓" +
      std::to_string(summary.response_bytes) + " B";
  json::Value root = json::Value::Object();
  root.Set("version", json::Value::Integer(1));
  root.Set("id", json::Value::String(std::to_string(record_id)));
  root.Set("side", json::Value::String(SideName(direction)));
  root.Set("available", json::Value::Bool(true));
  root.Set("method", json::Value::String(summary.method));
  root.Set("url", json::Value::String(Clip(summary.url, kMaxUrl)));
  root.Set("protocol", json::Value::String(summary.protocol));
  root.Set("connection", json::Value::String(connection));
  root.Set("status", json::Value::Integer(summary.status));
  root.Set("reason", json::Value::String(summary.reason));
  root.Set("time", json::Value::String(IsoFromMs(summary.started_ms)));
  const auto& source_headers = direction == 0 ? summary.request_headers : summary.response_headers;
  auto headers = json::Value::Array();
  const auto offset = static_cast<std::size_t>(std::max<int64_t>(0, Number(args,"offset",0)));
  const auto end = std::min(source_headers.size(), offset + query::kHeaderPageSize);
  for(auto index=offset;index<end;++index){auto header=json::Value::Object();header.Set("name",json::Value::String(source_headers[index].name));header.Set("value",json::Value::String(Clip(source_headers[index].value,8192)));header.Set("clipped",json::Value::Bool(source_headers[index].value.size()>8192));headers.Push(header);}
  root.Set("headers", headers);
  root.Set("headerOffset", json::Value::Integer(static_cast<int64_t>(offset)));
  root.Set("headerNext", json::Value::Integer(static_cast<int64_t>(end)));
  root.Set("headerTotal", json::Value::Integer(static_cast<int64_t>(source_headers.size())));
  root.Set("bodyBytes", json::Value::Integer(static_cast<int64_t>(body_bytes)));
  root.Set("frames", json::Value::Integer(static_cast<int64_t>(frames)));
  root.Set("streaming", json::Value::Bool(false));
  root.Set("signature", json::Value::String(std::to_string(record_id) + ":" +
                                             std::to_string(body_bytes) + ":" +
                                             std::to_string(frames) + ":" +
                                             std::to_string(summary.status)));
  return Success(json::Serialize(root));
}

DispatchResult AppServices::JsonDocument(const std::string& payload) {
  json::Value args;
  if (!ParseObject(payload, &args)) {
    return Failure("invalid_detail_arguments");
  }
  const uint64_t record_id = static_cast<uint64_t>(Number(args, "id"));
  const uint32_t direction = DirectionOf(args);
  query::RecordSummary summary;
  std::string error;
  if (!ReadRecord(record_id, &summary, &error)) {
    return Failure(error);
  }
  const uint64_t source_total=direction==0?summary.request_bytes:summary.response_bytes;
  uint64_t total=source_total;std::string decoded,encoding;
  const auto& headers=direction==0?summary.request_headers:summary.response_headers;
  auto encodings=http1::HeaderValues(headers,"Content-Encoding");if(!encodings.empty())encoding=encodings.front();
  bool decoded_ok=false;
  codec::CompressionKind kind;
  if(!encoding.empty()&&source_total<=8u*1024u*1024u&&codec::CompressionFromName(encoding,&kind)){
    std::string raw;if(ReadBody(record_id,direction,0,static_cast<std::size_t>(source_total),&raw,&error)){
      auto result=codec::DecompressPreview(kind,raw,8u*1024u*1024u);if(result.ok){decoded=std::move(result.data);total=decoded.size();decoded_ok=true;}
    }
  }
  if (summary.status == 0 && total == 0) {
    return Failure("no_response");
  }
  if (total > kMaxJsonBytes) {
    return Failure("json_tree_limit");
  }
  std::string data;
  if (!ReadBody(record_id, direction, 0, static_cast<std::size_t>(total), &data,
                &error)) {
    return Failure(error);
  }
  json::Value document;
  if (!json::Parse(data, &document).ok) {
    return Failure("invalid_json");
  }
  return Success(data);
}

DispatchResult AppServices::Body(const std::string& payload) {
  json::Value args;
  if (!ParseObject(payload, &args)) {
    return Failure("invalid_detail_arguments");
  }
  const uint64_t record_id = static_cast<uint64_t>(Number(args, "id"));
  const uint32_t direction = DirectionOf(args);
  const uint64_t offset = static_cast<uint64_t>(Number(args, "offset", 0));
  const int64_t requested_limit = Number(args, "limit", 4096);
  if (requested_limit < 16) {
    return Failure("invalid_limit");
  }
  const std::size_t limit = static_cast<std::size_t>(
      std::min<int64_t>(requested_limit, static_cast<int64_t>(kMaxBodyPage)));
  const std::string requested_mode = Text(args, "mode", "auto");
  if (requested_mode != "auto" && requested_mode != "text" &&
      requested_mode != "hex" && requested_mode != "json") {
    return Failure("invalid_body_mode");
  }
  query::RecordSummary summary;
  std::string error;
  if (!ReadRecord(record_id, &summary, &error)) {
    return Failure(error);
  }
  const uint64_t source_total=direction==0?summary.request_bytes:summary.response_bytes;
  uint64_t total=source_total;std::string decoded,encoding;
  const auto& headers=direction==0?summary.request_headers:summary.response_headers;
  auto encodings=http1::HeaderValues(headers,"Content-Encoding");if(!encodings.empty())encoding=encodings.front();
  bool decoded_ok=false;
  codec::CompressionKind kind;
  if(!encoding.empty()&&source_total<=8u*1024u*1024u&&codec::CompressionFromName(encoding,&kind)){
    std::string raw;if(ReadBody(record_id,direction,0,static_cast<std::size_t>(source_total),&raw,&error)){
      auto result=codec::DecompressPreview(kind,raw,8u*1024u*1024u);if(result.ok){decoded=std::move(result.data);total=decoded.size();decoded_ok=true;}
    }
  }
  json::Value root = json::Value::Object();
  root.Set("version", json::Value::Integer(1));
  root.Set("id", json::Value::String(std::to_string(record_id)));
  root.Set("side", json::Value::String(SideName(direction)));
  root.Set("available", json::Value::Bool(total != 0));
  root.Set("streaming", json::Value::Bool(false));
  root.Set("sourceTotal", json::Value::Integer(static_cast<int64_t>(source_total)));
  root.Set("rawEncoding", json::Value::Bool(!encoding.empty()&&!decoded_ok));
  root.Set("encoding", json::Value::String(encoding));
  root.Set("clipped", json::Value::Bool(false));
  if (total == 0) {
    root.Set("mode", json::Value::String(requested_mode == "auto" ? "text"
                                                                 : requested_mode));
    root.Set("text", json::Value::String(""));
    root.Set("offset", json::Value::Integer(0));
    root.Set("next", json::Value::Integer(0));
    root.Set("total", json::Value::Integer(0));
    return Success(json::Serialize(root));
  }
  if (offset >= total) {
    root.Set("mode", json::Value::String(requested_mode == "auto" ? "text"
                                                                 : requested_mode));
    root.Set("text", json::Value::String(""));
    root.Set("offset", json::Value::Integer(static_cast<int64_t>(offset)));
    root.Set("next", json::Value::Integer(static_cast<int64_t>(offset)));
    root.Set("total", json::Value::Integer(static_cast<int64_t>(total)));
    return Success(json::Serialize(root));
  }
  const std::size_t length = static_cast<std::size_t>(
      std::min<uint64_t>(limit, total - offset));
  std::string data;
  if(decoded_ok)data=decoded.substr(static_cast<std::size_t>(offset),length);
  else if (!ReadBody(record_id, direction, offset, length, &data, &error)) {
    return Failure(error);
  }
  std::string mode = requested_mode;
  if (mode == "auto") {
    mode = LooksBinary(data) ? "hex" : "text";
  }
  std::string text;
  if (mode == "hex") {
    text = HexText(data, static_cast<std::size_t>(offset));
  } else if (mode == "json") {
    if (LooksBinary(data)) {
      // Asking for JSON on a binary page is not an invalid-JSON error; show
      // the hex dump so the request stays readable instead of failing.
      mode = "hex";
      text = HexText(data, static_cast<std::size_t>(offset));
    } else {
      json::Value document;
      if (!json::Parse(data, &document).ok) {
        return Failure("invalid_json");
      }
      text = json::Serialize(document);
    }
  } else {
    text = data;
  }
  if (mode != "hex" && !codec::IsValidUtf8(text)) {
    // An explicit TEXT/JSON request on binary bytes cannot be embedded in the
    // UTF-8 dispatch result. Degrade to the hex dump rather than producing an
    // unparsable payload that the UI would report as native_dispatch_failed.
    mode = "hex";
    text = HexText(data, static_cast<std::size_t>(offset));
  }
  root.Set("mode", json::Value::String(mode));
  root.Set("text", json::Value::String(text));
  root.Set("offset", json::Value::Integer(static_cast<int64_t>(offset)));
  root.Set("next", json::Value::Integer(static_cast<int64_t>(offset + data.size())));
  root.Set("total", json::Value::Integer(static_cast<int64_t>(total)));
  return Success(json::Serialize(root));
}

DispatchResult AppServices::Frames(const std::string& payload) {
  if (index_ == nullptr) {
    return Failure("index_unavailable");
  }
  json::Value args;
  if (!ParseObject(payload, &args)) {
    return Failure("invalid_detail_arguments");
  }
  const uint64_t record_id = static_cast<uint64_t>(Number(args, "id"));
  const uint32_t direction = DirectionOf(args);
  const uint32_t offset = static_cast<uint32_t>(Number(args, "offset", 0));
  const uint32_t limit = static_cast<uint32_t>(Number(args, "limit", 25));
  if (limit < 1) {
    return Failure("invalid_limit");
  }
  std::vector<std::string> frames;
  const query::QueryStatus page_status =
      index_->FramePage(record_id, offset, std::min<uint32_t>(limit, 50), &frames);
  uint32_t total = 0;
  index_->FrameCount(record_id, &total);
  if (page_status == query::QueryStatus::kNotFound) {
    total = 0;
  }
  json::Value items = json::Value::Array();
  for (std::size_t index = 0; index < frames.size(); ++index) {
    json::Value item;
    if (json::Parse(frames[index], &item).ok && item.IsObject() && item.Find("fromClient") && item.Find("text")) {
      items.Push(item); continue;
    }
    item = json::Value::Object();
    item.Set("index",
             json::Value::Integer(static_cast<int64_t>(offset + index)));
    item.Set("opcode", json::Value::Integer(1));
    item.Set("fin", json::Value::Bool(true));
    item.Set("fromClient", json::Value::Bool(false));
    item.Set("time", json::Value::String(""));
    item.Set("bytes", json::Value::Integer(
                         static_cast<int64_t>(frames[index].size())));
    item.Set("text", json::Value::String(frames[index]));
    item.Set("clipped", json::Value::Bool(false));
    items.Push(item);
  }
  json::Value root = json::Value::Object();
  root.Set("version", json::Value::Integer(1));
  root.Set("id", json::Value::String(std::to_string(record_id)));
  root.Set("side", json::Value::String(SideName(direction)));
  root.Set("offset", json::Value::Integer(offset));
  root.Set("next", json::Value::Integer(
                       std::min<uint32_t>(total, offset + frames.size())));
  root.Set("total", json::Value::Integer(total));
  root.Set("items", items);
  return Success(json::Serialize(root));
}

DispatchResult AppServices::ExportBodyService(const std::string& payload) {
  InteractionGuard guard(ports_);
  json::Value args;
  if (!ParseObject(payload, &args)) {
    return Failure("invalid_detail_arguments");
  }
  const std::string target = Text(args, "targetPath");
  if (target.empty() || bodies_ == nullptr) {
    return Failure("invalid_export_target");
  }
  query::RecordSummary summary;
  std::string error;
  if (!ReadRecord(static_cast<uint64_t>(Number(args, "id")), &summary,
                  &error)) {
    return Failure(error);
  }
  const uint32_t direction = DirectionOf(args);
  const uint64_t body_id =
      direction == 0 ? summary.request_body_id : summary.response_body_id;
  const exporting::ExportReport report =
      exporting::ExportBody(bodies_, body_id, target);
  return Success(report.ok() ? "true" : "false");
}

DispatchResult AppServices::ExportHarService(const std::string& payload) {
  json::Value args;
  if (!ParseObject(payload, &args)) {
    return Failure("invalid_detail_arguments");
  }
  // Job control reuses the export entry point so the method count and the
  // system_interaction budget stay unchanged.
  const std::string action = Text(args, "action");
  if (action == "status" || action == "cancel" || action == "release") {
    const uint64_t job_id = static_cast<uint64_t>(Number(args, "jobId", 0));
    if (job_id == 0) {
      return Failure("invalid_request_id");
    }
    if (action == "cancel") {
      exports_.Cancel(job_id);
    }
    if (action == "release") {
      return Success(exports_.Release(job_id) ? "true" : "false");
    }
    exporting::JobSnapshot snapshot;
    if (!exports_.Snapshot(job_id, &snapshot)) {
      return Failure("invalid_request_id");
    }
    return Success(SerializeJob(snapshot));
  }

  const std::string target = Text(args, "targetPath");
  if (target.empty() || index_ == nullptr) {
    return Failure("invalid_export_target");
  }
  std::vector<uint64_t> record_ids;
  const json::Value* ids_value = Get(args, "recordIds");
  const bool has_selection = ids_value != nullptr && !ids_value->IsNull();
  const bool selected = ParseRecordIds(args, &record_ids);
  const std::string format = Text(args, "format");
  if (has_selection && !selected) {
    return Failure("invalid_detail_arguments");
  }
  if (!format.empty() && format != "zip" && format != "har") {
    return Failure("invalid_detail_arguments");
  }
  if (format == "har" && selected) {
    return Failure("invalid_detail_arguments");
  }
  const bool zipped = format == "zip" || selected;
  if (zipped) {
    if (!selected || bodies_ == nullptr) {
      return Failure("invalid_detail_arguments");
    }
    const uint64_t job_id = exports_.Submit(record_ids, target);
    if (job_id == 0) {
      return Failure("export_unavailable");
    }
    exporting::JobSnapshot snapshot;
    exports_.Snapshot(job_id, &snapshot);
    return Success(SerializeJob(snapshot));
  }
  // Only the synchronous file write is a system interaction; job control and
  // job submission return immediately and must not hold that slot.
  InteractionGuard guard(ports_);
  const exporting::ExportReport report =
      exporting::ExportHar(index_, bodies_, target);
  return Success(report.ok() ? "true" : "false");
}
void AppServices::StopExports() { exports_.Stop(); }

DispatchResult AppServices::RunToolService(const std::string& payload) {
  json::Value args;
  if (!ParseObject(payload, &args)) {
    return Failure("invalid_tool_arguments");
  }
  const std::string operation = Text(args, "operation");
  const std::string input = Text(args, "input");
  if (operation.empty()) {
    return Failure("invalid_tool_arguments");
  }
  const tools::ToolResult result = tools::RunTool(operation, input);
  if (!result.ok) {
    return Failure(result.error);
  }
  json::Value root = json::Value::Object();
  root.Set("version", json::Value::Integer(1));
  root.Set("operation", json::Value::String(operation));
  root.Set("output", json::Value::String(result.output));
  return Success(json::Serialize(root));
}

DispatchResult AppServices::Structure(const std::string& payload) {
  if (payload.empty() || payload.size() > 4u * 1024u * 1024u) {
    return Failure("invalid_structure_arguments");
  }
  json::Value document;
  if (!json::Parse(payload, &document).ok) {
    return Failure("invalid_structure_arguments");
  }
  if (Text(document, "feature") == "jsonTree") {
    try { return Success(json::Serialize(tools::BuildJsonTree(document))); }
    catch (const std::exception& error) { return Failure(error.what()); }
  }
  return Success(json::Serialize(document));
}

DispatchResult AppServices::Editor(const std::string& payload) {
  if (!ports_.editor) {
    return Failure("ports_incomplete:editor");
  }
  if (payload.empty() || payload.size() > 4u * 1024u * 1024u) {
    return Failure("invalid_editor_arguments");
  }
  return Success(ports_.editor(payload));
}

DispatchResult AppServices::SaveImage(const std::string& payload) {
  InteractionGuard guard(ports_);
  if (!ports_.save_bytes || payload.empty()) {
    return Failure("invalid_image");
  }
  if (!ports_.save_bytes("qrcode.png", payload)) {
    return Failure("invalid_image");
  }
  return Success("saved");
}

DispatchResult AppServices::Config() {
  if (!ports_.config) {
    return Failure("ports_incomplete:config");
  }
  return Success(ports_.config());
}

DispatchResult AppServices::SetConfig(const std::string& payload) {
  if (!ports_.set_config) {
    return Failure("ports_incomplete:config");
  }
  json::Value args;
  if (!ParseObject(payload, &args)) {
    return Failure("invalid_config_arguments");
  }
  const std::string id = Text(args, "id");
  const json::Value* enabled = Get(args, "enabled");
  if (id.empty() || enabled == nullptr || !enabled->IsBool()) {
    return Failure("invalid_config_arguments");
  }
  const std::string updated = ports_.set_config(id, enabled->AsBool(false));
  if (updated.empty()) {
    return Failure("config_write_failed");
  }
  return Success(updated);
}

DispatchResult AppServices::Copy(const std::string& payload) {
  if (!ports_.copy_text) {
    return Failure("ports_incomplete:copy_text");
  }
  if (payload.size() > kMaxCopyBytes) {
    return Failure("copy_limit");
  }
  if (!ports_.copy_text(payload)) {
    return Failure("copy_failed");
  }
  return Success("true");
}

DispatchResult AppServices::CopyUrl(const std::string& payload) {
  if (!ports_.copy_text) {
    return Failure("ports_incomplete:copy_text");
  }
  query::RecordSummary summary;
  std::string error;
  uint64_t record_id = 0;
  for (const char ch : payload) {
    if (ch < '0' || ch > '9') {
      return Failure("invalid_request_id");
    }
    record_id = record_id * 10 + static_cast<uint64_t>(ch - '0');
  }
  if (!ReadRecord(record_id, &summary, &error)) {
    return Failure(error);
  }
  if (!ports_.copy_text(summary.url)) {
    return Failure("copy_failed");
  }
  return Success("true");
}

DispatchResult AppServices::ReleaseDetail(const std::string&) {
  // Releasing a view must not expire the underlying captured request.
  return Success("true");
}

void AppServices::SetStrictPorts(bool strict) { strict_ports_ = strict; }

bool AppServices::PortsMissing(std::string* missing) const {
  if (!ports_.set_capture) { *missing = "set_capture"; return true; }
  if (!ports_.clear_capture) { *missing = "clear_capture"; return true; }
  if (!ports_.copy_text) { *missing = "copy_text"; return true; }
  if (!ports_.save_file) { *missing = "save_file"; return true; }
  if (!ports_.save_bytes) { *missing = "save_bytes"; return true; }
  if (!ports_.snapshot) { *missing = "snapshot"; return true; }
  if (!ports_.config) { *missing = "config"; return true; }
  if (!ports_.set_config) { *missing = "set_config"; return true; }
  if (!ports_.editor) { *missing = "editor"; return true; }
  if (!ports_.interaction_begin) { *missing = "interaction_begin"; return true; }
  if (!ports_.interaction_end) { *missing = "interaction_end"; return true; }
  if (replay_ == nullptr) { *missing = "replay"; return true; }
  return false;
}

DispatchResult AppServices::Handle(const std::string& method,
                                   const std::string& payload) {
  if (strict_ports_) {
    std::string missing;
    if (PortsMissing(&missing)) {
      return Failure("ports_incomplete:" + missing);
    }
  }
  if (method == "getSnapshot") {
    return Snapshot();
  }
  if (method == "setCapture") {
    return SetCapture(payload);
  }
  if (method == "clear") {
    return Clear();
  }
  if (method == "getDetail") {
    return Detail(payload);
  }
  if (method == "getJsonDocument") {
    return JsonDocument(payload);
  }
  if (method == "getBody") {
    return Body(payload);
  }
  if (method == "getFrames") {
    return Frames(payload);
  }
  if (method == "exportBody") {
    return ExportBodyService(payload);
  }
  if (method == "exportHar") {
    return ExportHarService(payload);
  }
  if (method == "releaseDetail") {
    return ReleaseDetail(payload);
  }
  if (method == "releaseLibrary") {
    return Success("true");
  }
  if (method == "copyText") {
    return Copy(payload);
  }
  if (method == "runTool") {
    return RunToolService(payload);
  }
  if (method == "structure") {
    return Structure(payload);
  }
  if (method == "editor") {
    return Editor(payload);
  }
  if (method == "saveNativeImage") {
    return SaveImage(payload);
  }
  if (method == "getConfig") {
    return Config();
  }
  if (method == "setConfig") {
    return SetConfig(payload);
  }
  if (method == "copyUrl") {
    return CopyUrl(payload);
  }
  return Failure("unknown_method");
}

}  // namespace aquascope::runtime
