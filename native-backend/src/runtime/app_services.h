#ifndef AQUASCOPE_RUNTIME_APP_SERVICES_H
#define AQUASCOPE_RUNTIME_APP_SERVICES_H

#include <functional>
#include <string>

#include "../capture/body_store.h"
#include "../capture/favorites.h"
#include "../capture/materialize.h"
#include "../export/zip_export.h"
#include "../query/capture_index.h"
#include "../tools/replay.h"
#include "router.h"

namespace aquascope::runtime {

struct AppServicePorts {
  std::function<bool(bool)> set_capture;
  std::function<bool()> clear_capture;
  std::function<bool(const std::string&)> copy_text;
  std::function<bool(const std::string&, const std::string&)> save_file;
  std::function<bool(const std::string&, const std::string&)> save_bytes;
  std::function<std::string()> snapshot;
  std::function<std::string()> config;
  std::function<std::string(const std::string&, bool)> set_config;
  std::function<std::string(const std::string&)> editor;
  std::function<void()> interaction_begin;
  std::function<void()> interaction_end;
};

class AppServices {
 public:
  AppServices(capture::BodyStore* bodies, query::CaptureIndex* index,
              capture::HistoryCoordinator* history,
              capture::FavoriteStore* favorites,
              tools::ReplayManager* replay, AppServicePorts ports);

  DispatchResult Handle(const std::string& method, const std::string& payload);
  void SetStrictPorts(bool strict);
  bool PortsMissing(std::string* missing) const;
  // Cancels and joins the zip export worker before the stores it reads go away.
  void StopExports();

 private:
  DispatchResult Snapshot();
  DispatchResult SetCapture(const std::string& payload);
  DispatchResult Clear();
  DispatchResult Detail(const std::string& payload);
  DispatchResult JsonDocument(const std::string& payload);
  DispatchResult Body(const std::string& payload);
  DispatchResult Frames(const std::string& payload);
  DispatchResult ExportBodyService(const std::string& payload);
  DispatchResult ExportHarService(const std::string& payload);
  DispatchResult RunToolService(const std::string& payload);
  DispatchResult Structure(const std::string& payload);
  DispatchResult Editor(const std::string& payload);
  DispatchResult SaveImage(const std::string& payload);
  DispatchResult Config();
  DispatchResult SetConfig(const std::string& payload);
  DispatchResult Copy(const std::string& payload);
  DispatchResult CopyUrl(const std::string& payload);
  DispatchResult ReleaseDetail(const std::string& payload);

  bool ReadRecord(uint64_t record_id, query::RecordSummary* summary,
                  std::string* error) const;
  bool ReadBody(uint64_t record_id, uint32_t direction, uint64_t offset,
                std::size_t length, std::string* data,
                std::string* error) const;

  capture::BodyStore* bodies_ = nullptr;
  query::CaptureIndex* index_ = nullptr;
  capture::HistoryCoordinator* history_ = nullptr;
  capture::FavoriteStore* favorites_ = nullptr;
  tools::ReplayManager* replay_ = nullptr;
  AppServicePorts ports_;
  bool strict_ports_ = false;
  exporting::ZipExportQueue exports_;
};

}  // namespace aquascope::runtime

#endif