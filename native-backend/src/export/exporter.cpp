#include "exporter.h"
#include "redaction.h"
#include <openssl/evp.h>

#include "../storage/atomic_file.h"
#include "../storage/json_value.h"
#include "../storage/sha256.h"

#include <algorithm>
#include <cstdio>
#include <ctime>
#include <filesystem>
#include <system_error>

#ifdef _WIN32
#include <io.h>
#else
#include <unistd.h>
#endif

namespace aquascope::exporting {
namespace {

std::string FormatIsoUtc(int64_t milliseconds) {
  const std::time_t seconds = static_cast<std::time_t>(milliseconds / 1000);
  std::tm utc{};
#ifdef _WIN32
  gmtime_s(&utc, &seconds);
#else
  gmtime_r(&seconds, &utc);
#endif
  char buffer[64];
  std::snprintf(buffer, sizeof(buffer), "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
                utc.tm_year + 1900, utc.tm_mon + 1, utc.tm_mday, utc.tm_hour,
                utc.tm_min, utc.tm_sec,
                static_cast<int>(milliseconds % 1000));
  return buffer;
}

ExportReport Failure(ExportStatus status, const char* error) {
  ExportReport report;
  report.status = status;
  report.error = error;
  return report;
}

bool ShouldStop(const CancelToken* cancel) {
  return cancel != nullptr && cancel->IsCancelled();
}

void RemoveTarget(const std::string& path) {
  std::error_code error;
  std::filesystem::remove(path, error);
}

json::Value BuildEntry(const query::RecordSummary& summary) {
  json::Value entry = json::Value::Object();
  entry.Set("startedDateTime",
            json::Value::String(FormatIsoUtc(summary.started_ms)));
  entry.Set("time", json::Value::Integer(0));
  entry.Set("pageref", json::Value::String("Aquascope"));
  entry.Set("_id", json::Value::Integer(static_cast<int64_t>(summary.record_id)));
  // Non-HTTP tunnels have no per-stream HTTP semantics. Keep the explicit
  // marker outside httpVersion so generic HAR readers do not interpret it as
  // a real protocol version.
  if (summary.protocol == "TCP tunnel" || summary.protocol == "TLS tunnel") {
    entry.Set("_aquascopeOpaqueTunnel", json::Value::Bool(true));
    entry.Set("_aquascopeTunnelProtocol",
              json::Value::String(summary.protocol));
  }

  json::Value request = json::Value::Object();
  request.Set("method", json::Value::String(summary.method));
  request.Set("url", json::Value::String(summary.url));
  request.Set("httpVersion", json::Value::String(summary.protocol));
  request.Set("cookies", json::Value::Array());
  auto request_headers=json::Value::Array();
  for(const auto& header:summary.request_headers){auto row=json::Value::Object();row.Set("name",json::Value::String(header.name));row.Set("value",json::Value::String(header.value));request_headers.Push(row);}
  request.Set("headers",request_headers);
  request.Set("queryString", json::Value::Array());
  request.Set("postData", json::Value::Null());
  request.Set("headersSize", json::Value::Integer(-1));
  request.Set("bodySize", json::Value::Integer(
                              static_cast<int64_t>(summary.request_bytes)));
  entry.Set("request", request);

  json::Value response = json::Value::Object();
  response.Set("_responseAvailable", json::Value::Bool(summary.status != 0));
  response.Set("_originalContentEncoding", json::Value::Null());
  response.Set("status",
               json::Value::Integer(static_cast<int64_t>(summary.status)));
  response.Set("statusText", json::Value::String(summary.reason));
  response.Set("httpVersion", json::Value::String(summary.protocol));
  response.Set("cookies", json::Value::Array());
  auto response_headers=json::Value::Array();
  for(const auto& header:summary.response_headers){auto row=json::Value::Object();row.Set("name",json::Value::String(header.name));row.Set("value",json::Value::String(header.value));response_headers.Push(row);}
  response.Set("headers",response_headers);
  json::Value content = json::Value::Object();
  content.Set("size", json::Value::Integer(
                          static_cast<int64_t>(summary.response_bytes)));
  content.Set("mimeType",
              json::Value::String("application/octet-stream"));
  content.Set("text", json::Value::Null());
  response.Set("content", content);
  response.Set("redirectURL", json::Value::String(""));
  response.Set("headersSize", json::Value::Integer(-1));
  response.Set("bodySize", json::Value::Integer(
                               static_cast<int64_t>(summary.response_bytes)));
  entry.Set("response", response);

  entry.Set("cache", json::Value::Object());
  json::Value timings = json::Value::Object();
  timings.Set("send", json::Value::Integer(0));
  timings.Set("wait", json::Value::Integer(0));
  timings.Set("receive", json::Value::Integer(0));
  entry.Set("timings", timings);
  entry.Set("serverIPAddress", json::Value::String(""));
  return entry;
}

RedactionConfig HarRedaction() {
  // Protect headers on the real HAR/history path. Body literals remain an
  // explicit separate policy because arbitrary encoded traffic cannot be
  // classified reliably by a header-name heuristic.
  RedactionConfig redaction;
  redaction.header_names = {"Authorization", "Cookie", "Set-Cookie",
                            "Proxy-Authorization", "X-Api-Key"};
  return redaction;
}

}  // namespace

json::Value BuildHarEntry(const query::RecordSummary& summary) {
  return BuildEntry(summary);
}

RedactionConfig HarRedactionConfig() { return HarRedaction(); }

const char* ExportStatusString(ExportStatus status) {
  switch (status) {
    case ExportStatus::kOk:
      return "ok";
    case ExportStatus::kCancelled:
      return "cancelled";
    case ExportStatus::kNotFound:
      return "not_found";
    case ExportStatus::kDiskError:
      return "disk_error";
    case ExportStatus::kInvalidArgument:
      return "invalid_argument";
    default:
      return "unknown";
  }
}

ExportReport WriteHarRecord(std::FILE* file, const query::RecordSummary& summary,
                             capture::BodyStore* store, const CancelToken* cancel,
                             crypto::Sha256* hasher) {
  if(!file||!store)return Failure(ExportStatus::kInvalidArgument,"invalid_arguments");
  auto entry=BuildHarEntry(summary);
  auto post=json::Value::Object();post.Set("mimeType",json::Value::String("application/octet-stream"));post.Set("text",json::Value::String("_PP_REQUEST_BODY_"));post.Set("encoding",json::Value::String("base64"));entry.Find("request")->Set("postData",post);
  auto* content=entry.Find("response")->Find("content");content->Set("text",json::Value::String("_PP_RESPONSE_BODY_"));content->Set("encoding",json::Value::String("base64"));
  entry = RedactHarEntry(entry, HarRedactionConfig());
  const auto serialized=json::Serialize(entry);std::size_t offset=0;ExportReport report;
  auto write=[&](const std::string& bytes){if(ShouldStop(cancel))return false;if(std::fwrite(bytes.data(),1,bytes.size(),file)!=bytes.size())return false;if(hasher!=nullptr)hasher->Update(bytes);report.bytes_written+=bytes.size();return true;};
  for(const auto& part:std::vector<std::pair<std::string,uint64_t>>{{"_PP_REQUEST_BODY_",summary.request_body_id},{"_PP_RESPONSE_BODY_",summary.response_body_id}}){
    const std::string field="\"text\":\""+part.first+"\"";auto at=serialized.find(field,offset);
    if(at==std::string::npos)return Failure(ExportStatus::kInvalidArgument,"har_body_field_missing");at+=8;
    if(!write(serialized.substr(offset,at-offset)))return Failure(ShouldStop(cancel)?ExportStatus::kCancelled:ExportStatus::kDiskError,"har_write_failed");
    capture::BodyMeta meta;if(store->Meta(part.second,&meta)!=capture::BodyStatus::kOk)return Failure(ExportStatus::kNotFound,"body_not_found");
    for(uint64_t position=0;position<meta.total_bytes;){std::string raw;if(store->Read(part.second,position,static_cast<std::size_t>(std::min<uint64_t>(65535,meta.total_bytes-position)),&raw)!=capture::BodyStatus::kOk||raw.empty())return Failure(ExportStatus::kDiskError,"body_read_failed");
      std::string encoded(((raw.size()+2)/3)*4+1,'\0');int count=EVP_EncodeBlock(reinterpret_cast<unsigned char*>(&encoded[0]),reinterpret_cast<const unsigned char*>(raw.data()),static_cast<int>(raw.size()));encoded.resize(count);if(!write(encoded))return Failure(ShouldStop(cancel)?ExportStatus::kCancelled:ExportStatus::kDiskError,"har_write_failed");position+=raw.size();}
    offset=at+part.first.size();
  }
  if(!write(serialized.substr(offset)+",\n"))return Failure(ExportStatus::kDiskError,"har_write_failed");return report;
}

ExportReport ExportBody(capture::BodyStore* store, uint64_t body_id,
                        const std::string& target_path,
                        const CancelToken* cancel) {
  if (store == nullptr || target_path.empty()) {
    return Failure(ExportStatus::kInvalidArgument, "invalid_arguments");
  }
  capture::BodyMeta meta;
  if (store->Meta(body_id, &meta) != capture::BodyStatus::kOk) {
    return Failure(ExportStatus::kNotFound, "body_not_found");
  }
  if (ShouldStop(cancel)) {
    return Failure(ExportStatus::kCancelled, "cancelled");
  }

  std::FILE* file = std::fopen(target_path.c_str(), "wb");
  if (file == nullptr) {
    return Failure(ExportStatus::kDiskError, "open_failed");
  }
  crypto::Sha256 hasher;
  ExportReport report;
  uint64_t offset = 0;
  while (offset < meta.total_bytes) {
    if (ShouldStop(cancel)) {
      std::fclose(file);
      RemoveTarget(target_path);
      return Failure(ExportStatus::kCancelled, "cancelled");
    }
    const std::size_t length = static_cast<std::size_t>(
        std::min<uint64_t>(kExportChunkBytes, meta.total_bytes - offset));
    std::string chunk;
    if (store->Read(body_id, offset, length, &chunk) != capture::BodyStatus::kOk) {
      std::fclose(file);
      RemoveTarget(target_path);
      return Failure(ExportStatus::kDiskError, "read_failed");
    }
    if (std::fwrite(chunk.data(), 1, chunk.size(), file) != chunk.size()) {
      std::fclose(file);
      RemoveTarget(target_path);
      return Failure(ExportStatus::kDiskError, "write_failed");
    }
    hasher.Update(chunk);
    report.bytes_written += chunk.size();
    offset += chunk.size();
  }
  std::fflush(file);
#ifdef _WIN32
  _commit(_fileno(file));
#else
  fsync(fileno(file));
#endif
  std::fclose(file);
  report.sha256 = hasher.FinalHex();
  return report;
}

ExportReport ExportHar(query::CaptureIndex* index, capture::BodyStore* store,
                       const std::string& target_path,
                       const CancelToken* cancel) {
  if (index == nullptr || target_path.empty()) {
    return Failure(ExportStatus::kInvalidArgument, "invalid_arguments");
  }
  const std::vector<uint64_t> record_ids = index->SnapshotIds();
  const uint64_t initial_clear_generation = index->clear_generation();

  std::FILE* file = std::fopen(target_path.c_str(), "wb");
  if (file == nullptr) {
    return Failure(ExportStatus::kDiskError, "open_failed");
  }
  crypto::Sha256 hasher;
  ExportReport report;
  if (ShouldStop(cancel)) {
    std::fclose(file);
    RemoveTarget(target_path);
    return Failure(ExportStatus::kCancelled, "cancelled");
  }
  for (const uint64_t record_id : record_ids) {
    if (ShouldStop(cancel)) {
      std::fclose(file);
      RemoveTarget(target_path);
      return Failure(ExportStatus::kCancelled, "cancelled");
    }
    if (index->clear_generation() != initial_clear_generation) {
      std::fclose(file);
      RemoveTarget(target_path);
      return Failure(ExportStatus::kNotFound, "query_window_changed");
    }
    query::RecordSummary summary;
    if (index->Find(record_id, &summary, true) != query::QueryStatus::kOk) {
      std::fclose(file);
      RemoveTarget(target_path);
      return Failure(ExportStatus::kNotFound, "query_window_changed");
    }
    const auto entry=WriteHarRecord(file,summary,store,cancel,&hasher);
    if(!entry.ok()){std::fclose(file);RemoveTarget(target_path);return entry;}
    report.bytes_written+=entry.bytes_written;
  }
  if (index->clear_generation() != initial_clear_generation) {
    std::fclose(file);
    RemoveTarget(target_path);
    return Failure(ExportStatus::kNotFound, "query_window_changed");
  }
  if (std::fflush(file) != 0) {
    std::fclose(file);
    RemoveTarget(target_path);
    return Failure(ExportStatus::kDiskError, "flush_failed");
  }
#ifdef _WIN32
  _commit(_fileno(file));
#else
  fsync(fileno(file));
#endif
  std::fclose(file);
  report.sha256 = hasher.FinalHex();
  return report;
}

}  // namespace aquascope::exporting