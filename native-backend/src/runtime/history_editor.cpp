#include "native_backend.h"
#include "json_helpers.h"
#include "../codec/text_preview.h"
#include "../codec/compression.h"
#include "../storage/sha256.h"
#include "../storage/atomic_file.h"
#include <openssl/evp.h>
#include <algorithm>
#include <cctype>
#include <filesystem>
#include <fstream>
#include <limits>

namespace aquascope::runtime {
namespace {
using json::Value;
std::string Confined(const std::string& root,const std::string& path) {
  if(path.empty()) throw std::runtime_error("history_path_invalid");
  auto base=std::filesystem::weakly_canonical(root);
  auto file=std::filesystem::weakly_canonical(path);
  if(file.parent_path()!=base && file.lexically_relative(base).empty()) throw std::runtime_error("history_path_invalid");
  auto relative=file.lexically_relative(base);
  if(relative.empty()||relative.is_absolute()) throw std::runtime_error("history_path_invalid");
  for(const auto& part:relative) if(part==".."||part==".") throw std::runtime_error("history_path_invalid");
  return file.string();
}
std::string Prefix(const std::string& text,std::size_t limit) {
  auto size=std::min(text.size(),limit);
  while(size<text.size()&&size>0&&(static_cast<unsigned char>(text[size])&0xc0)==0x80) --size;
  return text.substr(0,size);
}
const Value& Child(const Value& doc,const char* key) {
  static const auto empty=Value::Object();const auto* value=doc.Find(key);return value?*value:empty;
}
std::string Token(const capture::HistoryEntry& entry){return crypto::Sha256Hex(entry.path);}
Value Archive(const capture::HistoryEntry& entry) {
  auto out=Value::Object();out.Set("token",Value::String(Token(entry)));
  out.Set("name",Value::String(Prefix(entry.name,512)));out.Set("createdAt",Value::Integer(entry.create_time_ms));
  out.Set("count",Value::Integer(entry.request_length));out.Set("bytes",Value::Integer(entry.file_size));return out;
}
Value Summary(const Value& record,uint64_t index) {
  const auto& req=Child(record,"request");const auto& res=Child(record,"response");auto out=Value::Object();
  out.Set("index",Value::Integer(index));out.Set("time",Value::String(Prefix(Text(record,"startedDateTime"),128)));
  out.Set("method",Value::String(Prefix(Text(req,"method"),64)));out.Set("url",Value::String(Prefix(Text(req,"url"),8192)));
  out.Set("status",Value::Integer(Number(res,"status")));out.Set("duration",Value::Integer(Number(record,"time")));return out;
}
Value Headers(const Value& section) {
  auto out=Value::Array();const auto& headers=Child(section,"headers");
  if(headers.IsArray()) for(const auto& row:headers.array) {
    if(out.array.size()>=100) break;
    auto item=Value::Object();item.Set("name",Value::String(Prefix(Text(row,"name"),512)));item.Set("value",Value::String(Prefix(Text(row,"value"),2048)));out.Push(item);
  }
  return out;
}
std::string ContentEncodingOf(const Value& section) {
  const auto& headers=Child(section,"headers");
  if(!headers.IsArray()) return {};
  for(const auto& row:headers.array) {
    std::string name=Text(row,"name");
    std::transform(name.begin(),name.end(),name.begin(),[](unsigned char ch){return static_cast<char>(std::tolower(ch));});
    if(name!="content-encoding") continue;
    const auto value=Text(row,"value");
    const auto at=value.find_first_not_of(" \t");
    return at==std::string::npos?std::string():value.substr(at);
  }
  return {};
}
Value Body(const Value& section,const char* key) {
  const auto& content=Child(section,key);static const std::string empty;
  const auto* value=content.Find("text");const auto& source=value&&value->IsString()?value->string_value:empty;
  std::string bytes;
  constexpr std::size_t limit=64*1024;
  constexpr std::size_t maxDecoded=8u*1024u*1024;
  bool truncated=false;std::string kind="text";
  codec::CompressionKind compression=codec::CompressionKind::kGzip;
  const bool compressed=codec::CompressionFromName(ContentEncodingOf(section),&compression);
  if(Text(content,"encoding")=="base64") {
    const bool want_full=compressed&&source.size()<=maxDecoded/3*4;
    auto length=want_full?source.size():std::min(source.size(),((limit+2)/3)*4);
    length-=length%4;
    bytes.resize(length/4*3+3);
    int count=length?EVP_DecodeBlock(reinterpret_cast<unsigned char*>(&bytes[0]),reinterpret_cast<const unsigned char*>(source.data()),length):0;
    if(count<0){bytes=Prefix(source,limit);kind="base64";truncated=source.size()>limit;}
    else {
      if(length==source.size()) for(std::size_t n=source.size();n>0&&source[n-1]=='=';--n) --count;
      bytes.resize(std::max(0,count));truncated=length<source.size();
      if(compressed&&length==source.size()&&!bytes.empty()) {
        auto result=codec::DecompressPreview(compression,bytes,maxDecoded);
        if(result.ok){bytes=std::move(result.data);kind="text";truncated=bytes.size()>limit;}
      }
    }
  } else {bytes=Prefix(source,limit);truncated=source.size()>limit;}
  truncated=truncated||bytes.size()>limit;bytes=Prefix(bytes,limit);
  if(kind=="text"&&!codec::IsValidUtf8(bytes)) {
    if(truncated){for(int n=0;n<3&&!bytes.empty()&&!codec::IsValidUtf8(bytes);++n) bytes.pop_back();}
    if(!codec::IsValidUtf8(bytes)){bytes=codec::HexPreview(bytes.substr(0,8192));kind="hex";truncated=truncated||source.size()>8192;}
  }
  auto out=Value::Object();out.Set("text",Value::String(bytes));out.Set("kind",Value::String(kind));out.Set("truncated",Value::Bool(truncated));return out;
}
Value Detail(const Value& record,uint64_t index) {
  auto out=Summary(record,index);const auto& req=Child(record,"request");const auto& res=Child(record,"response");
  out.Set("requestHeaders",Headers(req));out.Set("responseHeaders",Headers(res));
  out.Set("requestBody",Body(req,"postData"));out.Set("responseBody",Body(res,"content"));
  const auto& rh=Child(req,"headers");const auto& sh=Child(res,"headers");
  bool limited=rh.array.size()>100||sh.array.size()>100;
  for(const auto* headers:{&rh,&sh}) for(const auto& row:headers->array) limited=limited||Text(row,"name").size()>512||Text(row,"value").size()>2048;
  out.Set("headersLimited",Value::Bool(limited));return out;
}
void Export(const std::string& source,const std::string& target) {
  std::ifstream input(source,std::ios::binary);std::ofstream output(target,std::ios::binary|std::ios::trunc);
  if(!input||!output) throw std::runtime_error("history_export_failed");
  output<<R"({"log":{"version":"1.2","creator":{"name":"Aquascope","version":"1.0"},"entries":[)";
  std::string line;bool first=true;
  while(std::getline(input,line)) {
    auto end=line.find_last_not_of(" \r\t");if(end==std::string::npos) continue;
    line.resize(end+1);if(line.back()==',') line.pop_back();
    Value value;if(!json::Parse(line,&value).ok||!value.IsObject()) throw std::runtime_error("history_archive_corrupt");
    if(!first) output<<',';output<<line;first=false;
  }
  if(!input.eof()) throw std::runtime_error("history_read_failed");
  output<<"]}}";output.flush();if(!output) throw std::runtime_error("history_export_failed");
}
}
std::string NativeBackend::HistoryEditor(const json::Value& query) {
  std::lock_guard<std::recursive_mutex> control(control_);std::lock_guard<std::mutex> guard(history_mutex_);
  if(closed_.load()) throw std::runtime_error("runtime_closed");
  capture::HistoryIndex index;std::string error;
  if(!history_.LoadIndex(&index,&error)) throw std::runtime_error(error);
  const auto action=Text(query,"action"),token=Text(query,"token");
  auto found=std::find_if(index.entries.begin(),index.entries.end(),[&](const auto& entry){return Token(entry)==token;});
  if(action=="history_import") {
    const auto path=Confined(root_+"/imports",Text(query,"target"));
    if(std::filesystem::file_size(path)>64u*1024u*1024u) throw std::runtime_error("history_import_limit");
    std::string data;if(!storage::ReadFileBytes(path,&data)) throw std::runtime_error("history_read_failed");
    std::vector<std::string> lines;
    if(!capture::HistoryCoordinator::ImportHarDocument(data,&lines,&error)) throw std::runtime_error(error);
    for(const auto& line:lines){auto entry=Parse(line);if(!Child(entry,"request").IsObject()||Text(Child(entry,"request"),"url").empty()) throw std::runtime_error("har_invalid_request");}
    capture::HistoryEntry entry;const auto now=NowMs();
    if(!history_.Materialize("import-"+std::to_string(now)+"-"+std::to_string(++history_sequence_)+".har",lines,now,&entry,&error)) throw std::runtime_error(error);
    entry.name=capture::HistoryCoordinator::TimeName(now);index.entries.push_back(entry);
    if(!history_.CommitIndex(&index,&error)) throw std::runtime_error(error);
  } else if(action!="history_list") {
    if(found==index.entries.end()) throw std::runtime_error("history_not_found");
    auto path=Confined(root_+"/history",found->path);
    if(action=="history_delete") {
      if(!history_.Remove(path,NowMs(),&error)) throw std::runtime_error(error);
      if(history_path_==found->path) history_path_.clear();index.entries.erase(found);
      if(!history_.CommitIndex(&index,&error)) throw std::runtime_error(error);
    } else if(action=="history_export") Export(path,Confined(root_+"/exports",Text(query,"target")));
    else if(action!="history_open"&&action!="history_record") throw std::runtime_error("unknown_history_action");
  }
  auto state=Value::Object();state.Set("version",Value::Integer(1));state.Set("feature",Value::String("history"));
  state.Set("archives",Value::Array());state.Set("requests",Value::Array());state.Set("record",Value::Null());state.Set("archive",Value::Null());
  state.Set("mode",Value::String("archives"));state.Set("offset",Value::Integer(0));state.Set("total",Value::Integer(index.entries.size()));
  state.Set("hasMore",Value::Bool(false));state.Set("skipped",Value::Integer(0));
  auto requested=Number(query,"offset",0);if(requested<0||requested>UINT32_MAX) throw std::runtime_error("history_offset_invalid");
  const auto offset=static_cast<uint32_t>(requested);
  if(action=="history_open"||action=="history_record") {
    state.Set("archive",Archive(*found));state.Set("total",Value::Integer(found->request_length));
    const auto record_index=Number(query,"recordIndex",0);
    if(record_index<0||record_index>UINT32_MAX) throw std::runtime_error("history_offset_invalid");
    const bool detail=action=="history_record";
    auto page=capture::HistoryCoordinator::ReadArchivePage(Confined(root_+"/history",found->path),detail?static_cast<uint32_t>(record_index):offset,detail?1:50);
    if(!page.ok()) throw std::runtime_error(page.error);
    if(detail&&page.lines.empty()) throw std::runtime_error("history_request_not_found");
    int skipped=page.skipped;uint64_t position=detail?record_index:offset;
    for(const auto& line:page.lines){Value record;if(!json::Parse(line,&record).ok||!record.IsObject()){if(detail)throw std::runtime_error("history_archive_corrupt");++skipped;++position;continue;}
      if(detail) state.Set("record",Detail(record,position));else state.Find("requests")->Push(Summary(record,position));++position;
    }
    state.Set("mode",Value::String(detail?"record":"requests"));state.Set("offset",Value::Integer(offset));state.Set("hasMore",Value::Bool(page.has_more));state.Set("skipped",Value::Integer(skipped));
  } else {
    std::stable_sort(index.entries.begin(),index.entries.end(),[](const auto& a,const auto& b){return a.create_time_ms>b.create_time_ms;});
    const auto start=std::min<std::size_t>(offset,index.entries.size());
    for(std::size_t n=start;n<std::min(start+50,index.entries.size());++n) state.Find("archives")->Push(Archive(index.entries[n]));
    state.Set("offset",Value::Integer(start));state.Set("hasMore",Value::Bool(start+50<index.entries.size()));
  }
  return json::Serialize(state);
}
}
