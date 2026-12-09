#ifndef AQUASCOPE_EXPORT_ZIP_H
#define AQUASCOPE_EXPORT_ZIP_H

#include <cstdint>
#include <functional>
#include <string>
#include <vector>

#include "../capture/body_store.h"

namespace aquascope::exporting {

struct ZipEntryStats {
  std::string name;
  uint64_t bytes = 0;
  uint32_t crc = 0;
};

class ZipWriter {
 public:
  explicit ZipWriter(std::string path);
  ~ZipWriter();

  bool Open(std::string* error);
  bool AddEntry(const std::string& name, const std::string& data,
                const std::function<bool()>& cancelled, std::string* error);
  bool AddBodyEntry(capture::BodyStore* store, const std::string& name,
                    uint64_t body_id, const std::function<bool()>& cancelled,
                    std::string* error);
  bool Close(std::string* error);
  void Abort();

  const std::vector<ZipEntryStats>& entries() const { return entries_; }
  bool IsOpen() const { return file_ != nullptr; }

 private:
  struct CentralRecord {
    std::string name;
    uint32_t crc = 0;
    uint64_t size = 0;
    uint64_t offset = 0;
  };

  bool WriteLocalHeader(const std::string& name, std::string* error);
  bool WriteDataDescriptor(uint32_t crc, uint64_t size, std::string* error);
  bool WriteCentralDirectory(std::string* error);

  std::string path_;
  std::FILE* file_ = nullptr;
  std::vector<CentralRecord> central_;
  std::vector<ZipEntryStats> entries_;
};

}  // namespace aquascope::exporting

#endif