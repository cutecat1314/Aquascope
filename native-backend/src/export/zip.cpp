#include "zip.h"

#include <algorithm>
#include <cstdio>
#include <vector>

#ifdef _WIN32
#include <io.h>
#else
#include <unistd.h>
#endif

namespace aquascope::exporting {
namespace {

constexpr uint32_t kLocalHeaderSignature = 0x04034b50u;
constexpr uint32_t kCentralSignature = 0x02014b50u;
constexpr uint32_t kEndSignature = 0x06054b50u;
constexpr uint32_t kDescriptorSignature = 0x08074b50u;
constexpr std::size_t kChunkBytes = 64 * 1024;

uint32_t Crc32(const uint8_t* data, std::size_t length, uint32_t crc = 0) {
  static uint32_t table[256];
  static bool ready = false;
  if (!ready) {
    for (uint32_t index = 0; index < 256; ++index) {
      uint32_t value = index;
      for (int bit = 0; bit < 8; ++bit) {
        value = (value & 1) ? (0xedb88320u ^ (value >> 1)) : (value >> 1);
      }
      table[index] = value;
    }
    ready = true;
  }
  uint32_t value = crc ^ 0xffffffffu;
  for (std::size_t index = 0; index < length; ++index) {
    value = table[(value ^ data[index]) & 0xff] ^ (value >> 8);
  }
  return value ^ 0xffffffffu;
}

void Put16(std::FILE* file, uint16_t value) {
  const unsigned char bytes[2] = {static_cast<unsigned char>(value & 0xff),
                                  static_cast<unsigned char>((value >> 8) & 0xff)};
  std::fwrite(bytes, 1, 2, file);
}

void Put32(std::FILE* file, uint32_t value) {
  const unsigned char bytes[4] = {
      static_cast<unsigned char>(value & 0xff),
      static_cast<unsigned char>((value >> 8) & 0xff),
      static_cast<unsigned char>((value >> 16) & 0xff),
      static_cast<unsigned char>((value >> 24) & 0xff)};
  std::fwrite(bytes, 1, 4, file);
}

uint64_t Tell(std::FILE* file) {
#ifdef _WIN32
  return static_cast<uint64_t>(_ftelli64(file));
#else
  return static_cast<uint64_t>(ftello(file));
#endif
}

void Seek(std::FILE* file, uint64_t offset) {
#ifdef _WIN32
  _fseeki64(file, static_cast<__int64>(offset), SEEK_SET);
#else
  fseeko(file, static_cast<off_t>(offset), SEEK_SET);
#endif
}

}  // namespace

ZipWriter::ZipWriter(std::string path) : path_(std::move(path)) {}

ZipWriter::~ZipWriter() { Abort(); }

bool ZipWriter::Open(std::string* error) {
  if (file_ != nullptr) {
    return true;
  }
  file_ = std::fopen(path_.c_str(), "wb");
  if (file_ == nullptr) {
    if (error != nullptr) {
      *error = "zip_open_failed";
    }
    return false;
  }
  return true;
}

bool ZipWriter::WriteLocalHeader(const std::string& name, std::string*) {
  Put32(file_, kLocalHeaderSignature);
  Put16(file_, 20);
  Put16(file_, 0x0008);
  Put16(file_, 0);
  Put16(file_, 0);
  Put16(file_, 0);
  Put32(file_, 0);
  Put32(file_, 0);
  Put32(file_, 0);
  Put16(file_, static_cast<uint16_t>(name.size()));
  Put16(file_, 0);
  std::fwrite(name.data(), 1, name.size(), file_);
  return true;
}

bool ZipWriter::WriteDataDescriptor(uint32_t crc, uint64_t size,
                                    std::string*) {
  Put32(file_, kDescriptorSignature);
  Put32(file_, crc);
  Put32(file_, static_cast<uint32_t>(size));
  Put32(file_, static_cast<uint32_t>(size));
  return true;
}

bool ZipWriter::AddEntry(const std::string& name, const std::string& data,
                         const std::function<bool()>& cancelled,
                         std::string* error) {
  if (file_ == nullptr) {
    if (error != nullptr) {
      *error = "zip_not_open";
    }
    return false;
  }
  const uint64_t offset = Tell(file_);
  WriteLocalHeader(name, error);
  uint32_t crc = 0;
  for (std::size_t position = 0; position < data.size(); position += kChunkBytes) {
    if (cancelled && cancelled()) {
      if (error != nullptr) {
        *error = "cancelled";
      }
      return false;
    }
    const std::size_t length = std::min(kChunkBytes, data.size() - position);
    const uint8_t* bytes =
        reinterpret_cast<const uint8_t*>(data.data() + position);
    crc = Crc32(bytes, length, crc);
    std::fwrite(bytes, 1, length, file_);
  }
  WriteDataDescriptor(crc, data.size(), error);
  if (!std::ferror(file_)) {
    central_.push_back({name, crc, data.size(), offset});
    entries_.push_back({name, data.size(), crc});
    return true;
  }
  if (error != nullptr) {
    *error = "zip_write_failed";
  }
  return false;
}

bool ZipWriter::AddBodyEntry(capture::BodyStore* store, const std::string& name,
                             uint64_t body_id,
                             const std::function<bool()>& cancelled,
                             std::string* error) {
  if (file_ == nullptr || store == nullptr) {
    if (error != nullptr) {
      *error = "zip_not_open";
    }
    return false;
  }
  capture::BodyMeta meta;
  if (store->Meta(body_id, &meta) != capture::BodyStatus::kOk) {
    if (error != nullptr) {
      *error = "body_not_found";
    }
    return false;
  }
  const uint64_t offset = Tell(file_);
  WriteLocalHeader(name, error);
  uint32_t crc = 0;
  uint64_t written = 0;
  while (written < meta.total_bytes) {
    if (cancelled && cancelled()) {
      if (error != nullptr) {
        *error = "cancelled";
      }
      return false;
    }
    const std::size_t length = static_cast<std::size_t>(
        std::min<uint64_t>(kChunkBytes, meta.total_bytes - written));
    std::string chunk;
    if (store->Read(body_id, written, length, &chunk) !=
        capture::BodyStatus::kOk) {
      if (error != nullptr) {
        *error = "body_read_failed";
      }
      return false;
    }
    crc = Crc32(reinterpret_cast<const uint8_t*>(chunk.data()), chunk.size(),
                crc);
    std::fwrite(chunk.data(), 1, chunk.size(), file_);
    written += chunk.size();
  }
  WriteDataDescriptor(crc, written, error);
  if (std::ferror(file_)) {
    if (error != nullptr) {
      *error = "zip_write_failed";
    }
    return false;
  }
  central_.push_back({name, crc, written, offset});
  entries_.push_back({name, written, crc});
  return true;
}

bool ZipWriter::WriteCentralDirectory(std::string* error) {
  const uint64_t central_offset = Tell(file_);
  for (const CentralRecord& record : central_) {
    Put32(file_, kCentralSignature);
    Put16(file_, 20);
    Put16(file_, 20);
    Put16(file_, 0x0008);
    Put16(file_, 0);
    Put16(file_, 0);
    Put16(file_, 0);
    Put32(file_, record.crc);
    Put32(file_, static_cast<uint32_t>(record.size));
    Put32(file_, static_cast<uint32_t>(record.size));
    Put16(file_, static_cast<uint16_t>(record.name.size()));
    Put16(file_, 0);
    Put16(file_, 0);
    Put16(file_, 0);
    Put16(file_, 0);
    Put32(file_, 0);
    Put32(file_, static_cast<uint32_t>(record.offset));
    std::fwrite(record.name.data(), 1, record.name.size(), file_);
  }
  const uint64_t central_end = Tell(file_);
  Put32(file_, kEndSignature);
  Put16(file_, 0);
  Put16(file_, 0);
  Put16(file_, static_cast<uint16_t>(central_.size()));
  Put16(file_, static_cast<uint16_t>(central_.size()));
  Put32(file_, static_cast<uint32_t>(central_end - central_offset));
  Put32(file_, static_cast<uint32_t>(central_offset));
  Put16(file_, 0);
  if (std::ferror(file_)) {
    if (error != nullptr) {
      *error = "zip_write_failed";
    }
    return false;
  }
  return true;
}

bool ZipWriter::Close(std::string* error) {
  if (file_ == nullptr) {
    return true;
  }
  const bool ok = WriteCentralDirectory(error);
  std::fflush(file_);
#ifdef _WIN32
  _commit(_fileno(file_));
#else
  fsync(fileno(file_));
#endif
  std::fclose(file_);
  file_ = nullptr;
  return ok;
}

void ZipWriter::Abort() {
  if (file_ == nullptr) {
    return;
  }
  std::fclose(file_);
  file_ = nullptr;
  std::remove(path_.c_str());
  central_.clear();
  entries_.clear();
}

}  // namespace aquascope::exporting