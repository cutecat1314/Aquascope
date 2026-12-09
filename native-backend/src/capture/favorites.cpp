#include "favorites.h"

#include <algorithm>
#include <cctype>
#include <ctime>

#include "../storage/atomic_file.h"

namespace aquascope::capture {
namespace {

std::size_t Base64PayloadBytes(const std::string& encoded) {
  std::size_t length = 0;
  std::size_t padding = 0;
  for (const char ch : encoded) {
    if (ch == '\r' || ch == '\n') {
      continue;
    }
    if (ch == '=') {
      ++padding;
      ++length;
      continue;
    }
    if (!std::isalnum(static_cast<unsigned char>(ch)) && ch != '+' && ch != '/') {
      return 0;
    }
    ++length;
  }
  if (length == 0 || length % 4 != 0) {
    return 0;
  }
  return length / 4 * 3 - padding;
}

void LoadFrames(const json::Value& message, bool request_side,
                std::vector<FavoriteFrame>* frames) {
  const json::Value* messages = message.Find("messages");
  if (messages == nullptr || !messages->IsArray()) {
    return;
  }
  for (const json::Value& item : messages->array) {
    FavoriteFrame frame;
    frame.json = item;
    frame.request_side = request_side;
    const json::Value* time = item.Find("time");
    frame.time_ms = time != nullptr ? time->AsInt(0) : 0;
    const json::Value* payload = item.Find("payloadData");
    frame.payload_bytes =
        payload != nullptr ? Base64PayloadBytes(payload->AsString("")) : 0;
    frames->push_back(std::move(frame));
  }
}

json::Value FramesJson(const std::vector<FavoriteFrame>& frames) {
  json::Value array = json::Value::Array();
  for (const FavoriteFrame& frame : frames) {
    array.Push(frame.json);
  }
  return array;
}

void WriteFrames(json::Value* message,
                 const std::vector<FavoriteFrame>& frames) {
  if (message == nullptr || !message->IsObject()) {
    return;
  }
  message->Set("messages", FramesJson(frames));
}

struct FrameRef {
  FavoriteFrame* frame = nullptr;
  std::size_t order = 0;
};

}  // namespace

FavoriteRecord FavoriteRecord::FromJson(const json::Value& document) {
  FavoriteRecord record;
  if (!document.IsObject()) {
    return record;
  }
  const json::Value* name = document.Find("name");
  const json::Value* request = document.Find("request");
  const json::Value* response = document.Find("response");
  record.name = name != nullptr ? name->AsString("") : "";
  if (request != nullptr && request->IsObject()) {
    record.request = *request;
    const json::Value* id = request->Find("_id");
    record.request_id = id != nullptr ? id->AsString("") : "";
    LoadFrames(record.request, true, &record.request_frames);
  }
  if (response != nullptr && response->IsObject()) {
    record.response = *response;
    record.has_response = true;
    LoadFrames(record.response, false, &record.response_frames);
  }
  return record;
}

json::Value FavoriteRecord::ToJson() const {
  json::Value document = json::Value::Object();
  document.Set("name", name.empty() ? json::Value::Null()
                                    : json::Value::String(name));
  json::Value request_copy = request;
  WriteFrames(&request_copy, request_frames);
  document.Set("request", request_copy);
  if (has_response) {
    json::Value response_copy = response;
    WriteFrames(&response_copy, response_frames);
    document.Set("response", response_copy);
  } else {
    document.Set("response", json::Value::Null());
  }
  return document;
}

TrimReport TrimFavorite(FavoriteRecord* favorite, std::size_t max_frames,
                        std::size_t max_bytes) {
  TrimReport report;
  if (favorite == nullptr) {
    return report;
  }
  std::vector<FrameRef> refs;
  refs.reserve(favorite->request_frames.size() + favorite->response_frames.size());
  for (std::size_t index = 0; index < favorite->request_frames.size(); ++index) {
    refs.push_back({&favorite->request_frames[index], index});
  }
  for (std::size_t index = 0; index < favorite->response_frames.size(); ++index) {
    refs.push_back({&favorite->response_frames[index],
                    favorite->request_frames.size() + index});
  }
  std::stable_sort(refs.begin(), refs.end(),
                   [](const FrameRef& left, const FrameRef& right) {
                     if (left.frame->time_ms != right.frame->time_ms) {
                       return left.frame->time_ms < right.frame->time_ms;
                     }
                     return left.order < right.order;
                   });
  std::size_t total_bytes = 0;
  for (const FrameRef& ref : refs) {
    total_bytes += ref.frame->payload_bytes;
  }
  if (refs.size() <= max_frames && total_bytes <= max_bytes) {
    return report;
  }

  std::vector<FrameRef> kept;
  std::size_t kept_bytes = 0;
  for (std::size_t position = refs.size(); position > 0; --position) {
    const FrameRef& ref = refs[position - 1];
    const bool hit_frames = kept.size() >= max_frames;
    const bool hit_bytes =
        !kept.empty() && kept_bytes + ref.frame->payload_bytes > max_bytes;
    if (hit_frames || hit_bytes) {
      continue;
    }
    kept.push_back(ref);
    kept_bytes += ref.frame->payload_bytes;
    if (kept.size() >= max_frames) {
      break;
    }
  }
  std::stable_sort(kept.begin(), kept.end(),
                   [](const FrameRef& left, const FrameRef& right) {
                     if (left.frame->time_ms != right.frame->time_ms) {
                       return left.frame->time_ms < right.frame->time_ms;
                     }
                     return left.order < right.order;
                   });

  std::vector<FavoriteFrame> request_frames;
  std::vector<FavoriteFrame> response_frames;
  for (const FrameRef& ref : kept) {
    if (ref.frame->request_side) {
      request_frames.push_back(*ref.frame);
    } else {
      response_frames.push_back(*ref.frame);
    }
  }
  report.frames_removed = refs.size() - kept.size();
  report.bytes_removed = total_bytes - kept_bytes;
  favorite->request_frames = std::move(request_frames);
  favorite->response_frames = std::move(response_frames);
  favorite->truncated_frames += report.frames_removed;
  favorite->truncated_bytes += report.bytes_removed;
  report.trimmed = true;
  return report;
}

std::string FavoriteStore::DefaultName(int64_t now_ms) {
  const std::time_t seconds = static_cast<std::time_t>(now_ms / 1000);
  std::tm local{};
#ifdef _WIN32
  localtime_s(&local, &seconds);
#else
  localtime_r(&seconds, &local);
#endif
  char buffer[32];
  std::snprintf(buffer, sizeof(buffer), "%02d-%02d %02d:%02d:%02d",
                local.tm_mon + 1, local.tm_mday, local.tm_hour, local.tm_min,
                local.tm_sec);
  return buffer;
}

std::string FavoriteStore::TruncationSummary(const FavoriteRecord& favorite) {
  json::Value summary = json::Value::Object();
  summary.Set("truncatedFrames",
              json::Value::Integer(static_cast<int64_t>(favorite.truncated_frames)));
  summary.Set("truncatedBytes",
              json::Value::Integer(static_cast<int64_t>(favorite.truncated_bytes)));
  return json::Serialize(summary);
}

FavoriteAddResult FavoriteStore::Add(FavoriteRecord favorite,
                                     bool preserve_request_id) {
  (void)preserve_request_id;
  FavoriteAddResult result;
  if (favorite.request_id.empty()) {
    result.error = "missing_request_id";
    return result;
  }
  const TrimReport trim = TrimFavorite(&favorite);
  for (auto& item : items_) {
    if (item.request_id == favorite.request_id) {
      if (!favorite.name.empty()) {
        item.name = favorite.name;
      }
      item.request = favorite.request;
      item.response = favorite.response;
      item.has_response = favorite.has_response;
      item.request_frames = favorite.request_frames;
      item.response_frames = favorite.response_frames;
      item.truncated_frames += trim.frames_removed;
      item.truncated_bytes += trim.bytes_removed;
      result.ok = true;
      result.updated = true;
      result.trimmed = trim.trimmed;
      result.truncated_frames = item.truncated_frames;
      result.truncated_bytes = item.truncated_bytes;
      return result;
    }
  }
  items_.insert(items_.begin(), std::move(favorite));
  result.ok = true;
  result.inserted = true;
  result.trimmed = trim.trimmed;
  result.truncated_frames = items_.front().truncated_frames;
  result.truncated_bytes = items_.front().truncated_bytes;
  return result;
}

bool FavoriteStore::Remove(const std::string& request_id) {
  for (auto position = items_.begin(); position != items_.end(); ++position) {
    if (position->request_id == request_id) {
      items_.erase(position);
      return true;
    }
  }
  return false;
}

bool FavoriteStore::RemoveAt(std::size_t index) {
  if (index >= items_.size()) {
    return false;
  }
  items_.erase(items_.begin() + static_cast<std::ptrdiff_t>(index));
  return true;
}

bool FavoriteStore::Rename(std::size_t index, const std::string& name) {
  if (index >= items_.size()) {
    return false;
  }
  items_[index].name = name;
  return true;
}

bool FavoriteStore::Find(const std::string& request_id,
                         FavoriteRecord* out) const {
  for (const auto& item : items_) {
    if (item.request_id == request_id) {
      if (out != nullptr) {
        *out = item;
      }
      return true;
    }
  }
  return false;
}

FavoriteImportReport FavoriteStore::Import(const json::Value& document) {
  FavoriteImportReport report;
  if (!document.IsArray()) {
    report.error = "favorites_not_array";
    return report;
  }
  std::vector<std::string> known;
  known.reserve(items_.size());
  for (const auto& item : items_) {
    known.push_back(item.request_id);
  }
  std::vector<FavoriteRecord> imported;
  for (const json::Value& element : document.array) {
    if (!element.IsObject()) {
      ++report.invalid;
      continue;
    }
    FavoriteRecord record = FavoriteRecord::FromJson(element);
    if (record.request_id.empty()) {
      ++report.invalid;
      continue;
    }
    if (std::find(known.begin(), known.end(), record.request_id) != known.end()) {
      ++report.skipped;
      continue;
    }
    TrimFavorite(&record);
    known.push_back(record.request_id);
    imported.push_back(std::move(record));
  }
  items_.insert(items_.begin(), imported.begin(), imported.end());
  report.ok = true;
  report.imported = static_cast<int>(imported.size());
  return report;
}

json::Value FavoriteStore::Export() const {
  json::Value array = json::Value::Array();
  for (const auto& item : items_) {
    array.Push(item.ToJson());
  }
  return array;
}

bool FavoriteStore::Load(const std::string& path, std::string* error) {
  std::string content;
  if (!storage::ReadFileBytes(path, &content)) {
    if (error != nullptr) {
      *error = "not_found";
    }
    return false;
  }
  if (content.find_first_not_of(" \t\r\n") == std::string::npos) {
    items_.clear();
    return true;
  }
  json::Value document;
  const json::ParseResult parsed = json::Parse(content, &document);
  if (!parsed.ok || !document.IsArray()) {
    if (error != nullptr) {
      *error = parsed.ok ? "favorites_not_array" : "favorites_corrupt";
    }
    return false;
  }
  items_.clear();
  for (const json::Value& element : document.array) {
    if (!element.IsObject()) {
      continue;
    }
    FavoriteRecord record = FavoriteRecord::FromJson(element);
    if (record.request_id.empty()) {
      continue;
    }
    items_.push_back(std::move(record));
  }
  return true;
}

bool FavoriteStore::Save(const std::string& path, std::string* error) const {
  const storage::AtomicResult written = storage::AtomicWriteFile(
      path, json::Serialize(Export()), false);
  if (!written.ok()) {
    if (error != nullptr) {
      *error = written.error.empty() ? "favorites_write_failed" : written.error;
    }
    return false;
  }
  return true;
}

BatchResult FavoriteStore::BatchAdd(
    const std::vector<FavoriteRecord>& favorites) {
  BatchResult result;
  for (const auto& favorite : favorites) {
    const FavoriteAddResult added = Add(favorite);
    BatchItemResult item;
    item.request_id = favorite.request_id;
    item.ok = added.ok;
    item.error = added.error;
    if (added.ok) {
      ++result.succeeded;
    } else {
      ++result.failed;
    }
    result.items.push_back(std::move(item));
  }
  return result;
}

BatchResult FavoriteStore::BatchRemove(
    const std::vector<std::string>& request_ids) {
  BatchResult result;
  for (const auto& request_id : request_ids) {
    BatchItemResult item;
    item.request_id = request_id;
    item.ok = Remove(request_id);
    if (!item.ok) {
      item.error = "not_found";
      ++result.failed;
    } else {
      ++result.succeeded;
    }
    result.items.push_back(std::move(item));
  }
  return result;
}

}  // namespace aquascope::capture