#include "napi/native_api.h"
#include "runtime/native_backend.h"
#include "storage/json_value.h"
#include <memory>
#include <mutex>
#include <string>
#include <thread>

namespace {
std::mutex state_mutex;
std::shared_ptr<aquascope::runtime::NativeBackend> state;
std::string support_root;

std::string ReadString(napi_env env,napi_value value) {
  std::size_t size=0;
  if(napi_get_value_string_utf8(env,value,nullptr,0,&size)!=napi_ok || size>4u*1024u*1024u)
    throw std::runtime_error("invalid_string_or_input_limit");
  std::string text(size+1,'\0');std::size_t written=0;
  if(napi_get_value_string_utf8(env,value,&text[0],text.size(),&written)!=napi_ok)
    throw std::runtime_error("invalid_string");
  text.resize(written);return text;
}
std::string Result(bool ok,const std::string& output,const std::string& error) {
  auto result=aquascope::json::Value::Object();
  result.Set("ok",aquascope::json::Value::Bool(ok));
  result.Set("output",aquascope::json::Value::String(output));
  result.Set("error",aquascope::json::Value::String(error));return aquascope::json::Serialize(result);
}
napi_value String(napi_env env,const std::string& text) {
  napi_value result=nullptr;napi_create_string_utf8(env,text.data(),text.size(),&result);return result;
}
std::shared_ptr<aquascope::runtime::NativeBackend> Backend() {
  std::lock_guard<std::mutex> lock(state_mutex);return state;
}
std::string InitializeBackend(const std::string& root,const std::string& ca_directory) {
  try {
    std::lock_guard<std::mutex> lock(state_mutex);
    if(state)return Result(root==support_root,"",root==support_root?"":"backend_root_conflict");
    state=std::make_shared<aquascope::runtime::NativeBackend>(root,ca_directory);support_root=root;
    return Result(true,"{\"initialized\":true}","");
  }catch(const std::exception& error){return Result(false,"",error.what());}
}
napi_value Initialize(napi_env env,napi_callback_info info) {
  try {
    std::size_t count=2;napi_value args[2];napi_get_cb_info(env,info,&count,args,nullptr,nullptr);
    if(count<1)return String(env,Result(false,"","invalid_arguments"));
    const auto root=ReadString(env,args[0]);if(root.empty())return String(env,Result(false,"","invalid_support_root"));
    return String(env,InitializeBackend(root,count>1?ReadString(env,args[1]):""));
  }catch(const std::exception& error){return String(env,Result(false,"",error.what()));}
}
struct InitWork {
  std::string root,ca_directory,result;
  napi_async_work work=nullptr;
  napi_deferred deferred=nullptr;
};
// The native backend reads and recovers its storage synchronously in the
// constructor. Building it on the N-API worker keeps the UI thread free so the
// first frame (the brand launch motion) is drawn without waiting for it.
napi_value InitializeAsync(napi_env env,napi_callback_info info) {
  napi_value promise=nullptr;auto task=std::make_unique<InitWork>();
  if(napi_create_promise(env,&task->deferred,&promise)!=napi_ok)return nullptr;
  try {
    std::size_t count=2;napi_value args[2]={nullptr,nullptr};napi_get_cb_info(env,info,&count,args,nullptr,nullptr);
    if(count<1)throw std::runtime_error("invalid_arguments");
    task->root=ReadString(env,args[0]);if(task->root.empty())throw std::runtime_error("invalid_support_root");
    if(count>1)task->ca_directory=ReadString(env,args[1]);
    napi_value name=String(env,"aquascope.initialize");
    auto status=napi_create_async_work(env,nullptr,name,
      [](napi_env,void* data){auto* work=static_cast<InitWork*>(data);work->result=InitializeBackend(work->root,work->ca_directory);},
      [](napi_env env,napi_status status,void* data){std::unique_ptr<InitWork> work(static_cast<InitWork*>(data));if(status==napi_ok)napi_resolve_deferred(env,work->deferred,String(env,work->result));else napi_resolve_deferred(env,work->deferred,String(env,Result(false,"","operation_cancelled")));napi_delete_async_work(env,work->work);},task.get(),&task->work);
    if(status!=napi_ok)throw std::runtime_error("async_work_create_failed");
    if(napi_queue_async_work(env,task->work)!=napi_ok){napi_delete_async_work(env,task->work);task->work=nullptr;throw std::runtime_error("async_work_queue_failed");}
    task.release();
  }catch(const std::exception& error){napi_resolve_deferred(env,task->deferred,String(env,Result(false,"",error.what())));}
  return promise;
}
std::string DispatchTo(const std::shared_ptr<aquascope::runtime::NativeBackend>& backend,
                       const std::string& method,const std::string& payload) {
  if(!backend)return Result(false,"","not_initialized");
  auto result=backend->Handle(method,payload);return Result(result.ok,result.output,result.error);
}
napi_value Dispatch(napi_env env,napi_callback_info info) {
  try {
    std::size_t count=2;napi_value args[2];napi_get_cb_info(env,info,&count,args,nullptr,nullptr);
    if(count!=2)return String(env,Result(false,"","invalid_arguments"));
    return String(env,DispatchTo(Backend(),ReadString(env,args[0]),ReadString(env,args[1])));
  }catch(const std::exception& error){return String(env,Result(false,"",error.what()));}
}
struct Work {
  std::shared_ptr<aquascope::runtime::NativeBackend> backend;
  std::string method,payload,result;
  napi_async_work work=nullptr;
  napi_deferred deferred=nullptr;
};
napi_value DispatchAsync(napi_env env,napi_callback_info info) {
  napi_value promise=nullptr;auto task=std::make_unique<Work>();
  if(napi_create_promise(env,&task->deferred,&promise)!=napi_ok)return nullptr;
  try {
    std::size_t count=2;napi_value args[2];napi_get_cb_info(env,info,&count,args,nullptr,nullptr);
    if(count!=2)throw std::runtime_error("invalid_arguments");
    task->backend=Backend();task->method=ReadString(env,args[0]);task->payload=ReadString(env,args[1]);
    napi_value name=String(env,"aquascope.dispatch");
    auto status=napi_create_async_work(env,nullptr,name,
      [](napi_env,void* data){auto* task=static_cast<Work*>(data);try{task->result=DispatchTo(task->backend,task->method,task->payload);}catch(const std::exception& error){task->result=Result(false,"",error.what());}},
      [](napi_env env,napi_status status,void* data){std::unique_ptr<Work> task(static_cast<Work*>(data));if(status==napi_ok)napi_resolve_deferred(env,task->deferred,String(env,task->result));else napi_resolve_deferred(env,task->deferred,String(env,Result(false,"","operation_cancelled")));napi_delete_async_work(env,task->work);},task.get(),&task->work);
    if(status!=napi_ok)throw std::runtime_error("async_work_create_failed");
    if(napi_queue_async_work(env,task->work)!=napi_ok){napi_delete_async_work(env,task->work);task->work=nullptr;throw std::runtime_error("async_work_queue_failed");}
    task.release();
  }catch(const std::exception& error){napi_resolve_deferred(env,task->deferred,String(env,Result(false,"",error.what())));}
  return promise;
}
struct CommandPush {
  napi_threadsafe_function tsfn = nullptr;
  ~CommandPush() {
    // Safe from either the JS thread or the native command worker. The backend
    // and each in-flight listener copy share ownership, so replacing the active
    // callback cannot release a handle that a worker is about to call.
    if (tsfn != nullptr) napi_release_threadsafe_function(tsfn, napi_tsfn_release);
  }
};

void CallJsCommand(napi_env env, napi_value callback, void* context, void* data) {
  std::unique_ptr<std::pair<uint64_t, bool>> command(
      static_cast<std::pair<uint64_t, bool>*>(data));
  if (env == nullptr || callback == nullptr) return;
  napi_value id = nullptr, enabled = nullptr, object = nullptr;
  if (napi_create_object(env, &object) != napi_ok) return;
  if (napi_create_int64(env, static_cast<int64_t>(command->first), &id) != napi_ok) return;
  if (napi_get_boolean(env, command->second, &enabled) != napi_ok) return;
  napi_set_named_property(env, object, "id", id);
  napi_set_named_property(env, object, "enabled", enabled);
  napi_value undefined = nullptr;
  napi_get_undefined(env, &undefined);
  napi_call_function(env, undefined, callback, 1, &object, nullptr);
}

napi_value SetCommandListener(napi_env env, napi_callback_info info) {
  try {
    std::size_t count = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    auto backend = Backend();
    if (!backend) return String(env, Result(false, "", "not_initialized"));
    if (count < 1) {
      return String(env, Result(false, "", "invalid_arguments"));
    }
    napi_valuetype value_kind = napi_undefined;
    napi_typeof(env, args[0], &value_kind);
    if (value_kind == napi_null || value_kind == napi_undefined) {
      backend->SetPlatformCommandListener(nullptr);
      return String(env, Result(true, "", ""));
    }
    if (value_kind != napi_function) {
      return String(env, Result(false, "", "invalid_arguments"));
    }
    napi_value resource_name = String(env, "aquascope.platformCommand");
    auto push = std::make_shared<CommandPush>();
    auto status = napi_create_threadsafe_function(
        env, args[0], nullptr, resource_name, 0, 1, nullptr,
        nullptr, nullptr, CallJsCommand, &push->tsfn);
    if (status != napi_ok)
      return String(env, Result(false, "", "command_listener_failed"));
    backend->SetPlatformCommandListener([push](uint64_t id, bool enabled) {
      auto* command = new std::pair<uint64_t, bool>(id, enabled);
      if (napi_call_threadsafe_function(push->tsfn, command,
                                        napi_tsfn_nonblocking) != napi_ok)
        delete command;
    });
    return String(env, Result(true, "", ""));
  } catch (const std::exception& error) {
    return String(env, Result(false, "", error.what()));
  }
}

void StopState(){std::shared_ptr<aquascope::runtime::NativeBackend> old;{std::lock_guard<std::mutex> lock(state_mutex);old=std::move(state);support_root.clear();}if(old)old->Stop();}
napi_value Shutdown(napi_env env,napi_callback_info){StopState();return String(env,Result(true,"",""));}
napi_value Version(napi_env env,napi_callback_info){return String(env,"aquascope-native-2");}
napi_value Init(napi_env env,napi_value exports){
  napi_property_descriptor properties[]={
    {"initialize",nullptr,Initialize,nullptr,nullptr,nullptr,napi_default,nullptr},
    {"initializeAsync",nullptr,InitializeAsync,nullptr,nullptr,nullptr,napi_default,nullptr},
    {"dispatch",nullptr,Dispatch,nullptr,nullptr,nullptr,napi_default,nullptr},
    {"dispatchAsync",nullptr,DispatchAsync,nullptr,nullptr,nullptr,napi_default,nullptr},
    {"setCommandListener",nullptr,SetCommandListener,nullptr,nullptr,nullptr,napi_default,nullptr},
    {"shutdown",nullptr,Shutdown,nullptr,nullptr,nullptr,napi_default,nullptr},
    {"version",nullptr,Version,nullptr,nullptr,nullptr,napi_default,nullptr}};
  napi_define_properties(env,exports,sizeof(properties)/sizeof(properties[0]),properties);
  napi_add_env_cleanup_hook(env,[](void*){StopState();},nullptr);
  return exports;
}
}
static napi_module module={1,0,nullptr,Init,"aquascope_core",nullptr,{0}};
extern "C" __attribute__((constructor)) void RegisterAquascopeCoreModule(void){napi_module_register(&module);}
