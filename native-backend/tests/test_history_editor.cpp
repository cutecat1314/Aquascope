#include <filesystem>
#include <iostream>
#include <stdexcept>
#include <openssl/evp.h>
#include <zlib.h>
#include "runtime/native_backend.h"
#include "runtime/json_helpers.h"
#include "storage/atomic_file.h"
#include "codec/text_preview.h"
using namespace aquascope;
using json::Value;
using runtime::Text;
using runtime::Number;
namespace {
void Check(bool ok,const char* message){if(!ok)throw std::runtime_error(message);}
std::string Gzip(const std::string& input){
  z_stream stream{};deflateInit2(&stream,Z_DEFAULT_COMPRESSION,Z_DEFLATED,15+16,8,Z_DEFAULT_STRATEGY);
  stream.next_in=reinterpret_cast<Bytef*>(const_cast<char*>(input.data()));
  stream.avail_in=static_cast<uInt>(input.size());
  std::string out;char buffer[4096];
  do{stream.next_out=reinterpret_cast<Bytef*>(buffer);stream.avail_out=sizeof(buffer);
    deflate(&stream,Z_FINISH);out.append(buffer,sizeof(buffer)-stream.avail_out);}while(stream.avail_out==0);
  deflateEnd(&stream);return out;
}
std::string Base64(const std::string& input){
  std::string encoded(((input.size()+2)/3)*4+1,'\0');
  const int count=EVP_EncodeBlock(reinterpret_cast<unsigned char*>(&encoded[0]),
    reinterpret_cast<const unsigned char*>(input.data()),static_cast<int>(input.size()));
  encoded.resize(static_cast<std::size_t>(count));return encoded;
}
Value Call(runtime::NativeBackend& app,const std::string& action,const std::string& token="",int offset=0,int record=0,const std::string& target="") {
  auto q=Value::Object();q.Set("feature",Value::String("history"));q.Set("action",Value::String(action));q.Set("token",Value::String(token));
  q.Set("offset",Value::Integer(offset));q.Set("recordIndex",Value::Integer(record));q.Set("target",Value::String(target));return runtime::Parse(app.Editor(json::Serialize(q)));
}
}
int main(){
  const auto root=(std::filesystem::temp_directory_path()/("aquascope-history-ui-"+std::to_string(runtime::NowMs()))).string();
  try {
    std::filesystem::create_directories(root+"/imports");
    std::filesystem::create_directories(root+"/.aquascope");
    storage::AtomicWriteFile(root+"/.aquascope/config.cnf","{\"port\":0}",false);
    auto entries=Value::Array();
    for(int n=0;n<52;++n){
      auto record=runtime::Parse(R"({"startedDateTime":"2026-11-17T01:02:03.456Z","time":12,"request":{"method":"GET","url":"https://example.test/path","headers":[{"name":"X-Test","value":"yes"}],"postData":{"text":"cmVxdWVzdC1ib2R5","encoding":"base64"}},"response":{"status":200,"headers":[{"name":"Set-Cookie","value":"a=1"},{"name":"Set-Cookie","value":"b=2"}],"content":{"text":"response-body"}}})");
      if(n==0)record.Find("response")->Find("content")->Set("text",Value::String(std::string(200000,'x')));
      if(n==1){record.Find("response")->Find("content")->Set("text",Value::String("/wA="));record.Find("response")->Find("content")->Set("encoding",Value::String("base64"));}
      if(n==2){
        auto* response=record.Find("response");
        auto header=Value::Object();header.Set("name",Value::String("Content-Encoding"));header.Set("value",Value::String("gzip"));
        response->Find("headers")->Push(header);
        auto* content=response->Find("content");
        content->Set("text",Value::String(Base64(Gzip("compressed-response-body"))));
        content->Set("encoding",Value::String("base64"));
      }
      entries.Push(record);
    }
    auto doc=Value::Object(),log=Value::Object();log.Set("entries",entries);doc.Set("log",log);
    const auto source=root+"/imports/test.har";storage::AtomicWriteFile(source,json::Serialize(doc),false);
    std::string token;
    {
      runtime::NativeBackend app(root);
      Check(Call(app,"history_list").Find("archives")->array.empty(),"empty history list");
      auto imported=Call(app,"history_import","",0,0,source);auto archives=imported.Find("archives");
      Check(archives->array.size()==1,"file import creates one archive");const auto& archive=archives->array[0];token=Text(archive,"token");
      Check(token.size()==64&&Number(archive,"count")==52,"stable archive token and full count");
      Check(Text(archive,"name")==capture::HistoryCoordinator::TimeName(Number(archive,"createdAt")),"imported archive persisted name is local time");
      auto page=Call(app,"history_open",token);Check(page.Find("requests")->array.size()==50&&runtime::Boolean(page,"hasMore"),"archive first request page");
      Check(json::Serialize(page).size()<30000,"large bodies do not enter request list transport");
      auto second=Call(app,"history_open",token,50);Check(second.Find("requests")->array.size()==2&&!runtime::Boolean(second,"hasMore"),"request pagination is independent of archive pagination");
      auto detail=Call(app,"history_record",token,0,0);const auto& record=*detail.Find("record");
      Check(Text(record,"time")=="2026-11-17T01:02:03.456Z","request title has original capture time");
      Check(Text(*record.Find("requestBody"),"text")=="request-body","captured base64 request body decoded");
      Check(record.Find("responseHeaders")->array.size()==2,"repeated response headers retained");
      Check(runtime::Boolean(*record.Find("responseBody"),"truncated")&&Text(*record.Find("responseBody"),"text").size()==65536,"body preview bounded without altering archive");
      Check(Text(*Call(app,"history_record",token,0,1).Find("record")->Find("responseBody"),"kind")=="hex","binary response previews as hex");
      const auto& expanded=*Call(app,"history_record",token,0,2).Find("record")->Find("responseBody");
      Check(Text(expanded,"text")=="compressed-response-body","compressed history body fully decoded");
      Check(Text(expanded,"kind")=="text"&&!runtime::Boolean(expanded,"truncated"),"compressed history body previews as text");
      bool rejected=false;try{Call(app,"history_open",std::string(64,'0'));}catch(...){rejected=true;}Check(rejected,"stale or unrelated token fails closed");
      rejected=false;try{Call(app,"history_open",token,-1);}catch(...){rejected=true;}Check(rejected,"negative request offset rejected");
      rejected=false;try{Call(app,"history_export",token,0,0,root+"/outside.har");}catch(...){rejected=true;}Check(rejected,"export path confined");
      const auto target=root+"/exports/all.har";Call(app,"history_export",token,0,0,target);
      std::string bytes;Check(storage::ReadFileBytes(target,&bytes),"export file written");
      const auto exported=runtime::Parse(bytes);const auto& full=exported.Find("log")->Find("entries")->array;
      Check(full.size()==52&&Text(*full[0].Find("response")->Find("content"),"text").size()==200000,"HAR export retains all pages and full body");
      storage::AtomicWriteFile(root+"/imports/bad.har","{\"log\":{\"entries\":[{}]}}",false);
      rejected=false;try{Call(app,"history_import","",0,0,root+"/imports/bad.har");}catch(...){rejected=true;}Check(rejected,"invalid requests rejected before import commit");
      Check(Call(app,"history_list").Find("archives")->array.size()==1,"failed import retains existing archives");
      Call(app,"history_import","",0,0,source);Check(Number(Call(app,"history_open",token),"total")==52,"token remains stable after another import");
    }
    {
      runtime::NativeBackend reopened(root);Check(Number(Call(reopened,"history_open",token),"total")==52,"archive token and records survive restart");
      Check(Call(reopened,"history_delete",token).Find("archives")->array.size()==1,"delete removes only selected archive");
    }
    std::filesystem::remove_all(root);std::cout<<"History time names, native browsing, stable tokens and complete HAR file roundtrip passed\n";return 0;
  }catch(const std::exception& error){std::cerr<<error.what()<<'\n';std::filesystem::remove_all(root);return 1;}
}
