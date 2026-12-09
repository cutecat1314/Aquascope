#include "qr.h"

#include "qr_rs_table.generated.h"

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>

namespace aquascope::tools {
namespace {

const std::vector<std::vector<int>> kPatternPosition = {
    {},
    {6, 18},
    {6, 22},
    {6, 26},
    {6, 30},
    {6, 34},
    {6, 22, 38},
    {6, 24, 42},
    {6, 26, 46},
    {6, 28, 50},
    {6, 30, 54},
    {6, 32, 58},
    {6, 34, 62},
    {6, 26, 46, 66},
    {6, 26, 48, 70},
    {6, 26, 50, 74},
    {6, 30, 54, 78},
    {6, 30, 56, 82},
    {6, 30, 58, 86},
    {6, 34, 62, 90},
    {6, 28, 50, 72, 94},
    {6, 26, 50, 74, 98},
    {6, 30, 54, 78, 102},
    {6, 28, 54, 80, 106},
    {6, 32, 58, 84, 110},
    {6, 30, 58, 86, 114},
    {6, 34, 62, 90, 118},
    {6, 26, 50, 74, 98, 122},
    {6, 30, 54, 78, 102, 126},
    {6, 26, 52, 78, 104, 130},
    {6, 30, 56, 82, 108, 134},
    {6, 34, 60, 86, 112, 138},
    {6, 30, 58, 86, 114, 142},
    {6, 34, 62, 90, 118, 146},
    {6, 30, 54, 78, 102, 126, 150},
    {6, 24, 50, 76, 102, 128, 154},
    {6, 28, 54, 80, 106, 132, 158},
    {6, 32, 58, 84, 110, 136, 162},
    {6, 26, 54, 82, 110, 138, 166},
    {6, 30, 58, 86, 114, 142, 170},
};

struct RsBlock {
  int total = 0;
  int data = 0;
};

int LevelCode(char level) {
  switch (level) {
    case 'M':
      return 0;
    case 'Q':
      return 3;
    case 'H':
      return 2;
    default:
      return 1;
  }
}

int LevelRow(char level) {
  switch (level) {
    case 'M':
      return 1;
    case 'Q':
      return 2;
    case 'H':
      return 3;
    default:
      return 0;
  }
}

std::vector<RsBlock> RsBlocks(int type, char level) {
  const int index = (type - 1) * 4 + LevelRow(level);
  const int count = kQrRsBlockLength[index] / 3;
  std::vector<RsBlock> blocks;
  for (int index_in_row = 0; index_in_row < count; ++index_in_row) {
    const int repeat = kQrRsBlockTable[index][index_in_row * 3 + 0];
    const int total = kQrRsBlockTable[index][index_in_row * 3 + 1];
    const int data = kQrRsBlockTable[index][index_in_row * 3 + 2];
    for (int repeat_index = 0; repeat_index < repeat; ++repeat_index) {
      blocks.push_back({total, data});
    }
  }
  return blocks;
}

struct Galois {
  uint8_t exp[256] = {};
  uint8_t log[256] = {};
  Galois() {
    for (int index = 0; index < 8; ++index) {
      exp[index] = static_cast<uint8_t>(1 << index);
    }
    for (int index = 8; index < 256; ++index) {
      exp[index] = static_cast<uint8_t>(exp[index - 4] ^ exp[index - 5] ^
                                       exp[index - 6] ^ exp[index - 8]);
    }
    for (int index = 0; index < 255; ++index) {
      log[exp[index]] = static_cast<uint8_t>(index);
    }
  }
};

const Galois& Gf() {
  static const Galois table;
  return table;
}

int GLog(int value) {
  return value >= 1 ? Gf().log[value] : 0;
}

int GExp(int value) {
  const int normalized = ((value % 255) + 255) % 255;
  return Gf().exp[normalized];
}

class BitBuffer {
 public:
  void Put(int number, int length) {
    for (int index = 0; index < length; ++index) {
      PutBit(((number >> (length - index - 1)) & 1) == 1);
    }
  }

  void PutBit(bool bit) {
    const std::size_t byte_index = static_cast<std::size_t>(length_ / 8);
    if (buffer_.size() <= byte_index) {
      buffer_.push_back(0);
    }
    if (bit) {
      buffer_[byte_index] |= static_cast<uint8_t>(0x80 >> (length_ % 8));
    }
    ++length_;
  }

  int GetByte(int index) const { return buffer_[static_cast<std::size_t>(index)]; }
  int length() const { return length_; }

 private:
  std::vector<uint8_t> buffer_;
  int length_ = 0;
};

class Polynomial {
 public:
  Polynomial(const std::vector<uint8_t>& values, int shift) {
    std::size_t offset = 0;
    while (offset < values.size() && values[offset] == 0) {
      ++offset;
    }
    values_.assign(values.begin() + static_cast<std::ptrdiff_t>(offset),
                   values.end());
    values_.resize(values_.size() + static_cast<std::size_t>(shift), 0);
  }

  int operator[](int index) const {
    return values_[static_cast<std::size_t>(index)];
  }
  int length() const { return static_cast<int>(values_.size()); }

  Polynomial Multiply(const Polynomial& other) const {
    std::vector<uint8_t> result(
        values_.size() + other.values_.size() - 1, 0);
    for (std::size_t left = 0; left < values_.size(); ++left) {
      for (std::size_t right = 0; right < other.values_.size(); ++right) {
        result[left + right] ^= static_cast<uint8_t>(
            GExp(GLog(values_[left]) + GLog(other.values_[right])));
      }
    }
    return Polynomial(result, 0);
  }

  Polynomial Mod(const Polynomial& other) const {
    Polynomial value = *this;
    while (value.length() >= other.length() && value.length() > 0) {
      const int ratio = GLog(value[0]) - GLog(other[0]);
      for (int index = 0; index < other.length(); ++index) {
        value.values_[static_cast<std::size_t>(index)] ^= static_cast<uint8_t>(
            GExp(GLog(other[index]) + ratio));
      }
      value = Polynomial(value.values_, 0);
    }
    return value;
  }

 private:
  std::vector<uint8_t> values_;
};

Polynomial ErrorCorrectPolynomial(int length) {
  Polynomial result({1}, 0);
  for (int index = 0; index < length; ++index) {
    result = result.Multiply(Polynomial({1, static_cast<uint8_t>(GExp(index))}, 0));
  }
  return result;
}

int LengthInBits(int type) { return type < 10 ? 8 : 16; }

int CalculateTypeNumber(const std::string& text, char level) {
  for (int type = 1; type <= 40; ++type) {
    const std::vector<RsBlock> blocks = RsBlocks(type, level);
    int total_data = 0;
    for (const auto& block : blocks) {
      total_data += block.data;
    }
    const int bits = 4 + LengthInBits(type) + static_cast<int>(text.size()) * 8;
    if (bits <= total_data * 8) {
      return type;
    }
  }
  return 40;
}

std::vector<uint8_t> CreateData(int type, const std::string& text,
                                char level, std::string* error) {
  const std::vector<RsBlock> blocks = RsBlocks(type, level);
  int total_data = 0;
  for (const auto& block : blocks) {
    total_data += block.data;
  }
  BitBuffer buffer;
  buffer.Put(0x4, 4);
  buffer.Put(static_cast<int>(text.size()), LengthInBits(type));
  for (const unsigned char value : text) {
    buffer.Put(value, 8);
  }
  const int total_bits = total_data * 8;
  if (buffer.length() > total_bits) {
    *error = "input_too_long";
    return {};
  }
  if (buffer.length() + 4 <= total_bits) {
    buffer.Put(0, 4);
  }
  while (buffer.length() % 8 != 0) {
    buffer.PutBit(false);
  }
  int pad = 0;
  while (buffer.length() < total_bits) {
    buffer.Put((pad++ % 2 == 0) ? 0xEC : 0x11, 8);
  }

  std::vector<std::vector<uint8_t>> data_blocks;
  std::vector<std::vector<uint8_t>> ec_blocks;
  int offset = 0;
  int max_data = 0;
  int max_ec = 0;
  for (const auto& block : blocks) {
    const int data_count = block.data;
    const int ec_count = block.total - data_count;
    max_data = std::max(max_data, data_count);
    max_ec = std::max(max_ec, ec_count);
    std::vector<uint8_t> data(data_count, 0);
    for (int index = 0; index < data_count; ++index) {
      data[static_cast<std::size_t>(index)] =
          static_cast<uint8_t>(buffer.GetByte(index + offset) & 0xff);
    }
    offset += data_count;
    const Polynomial rs_poly = ErrorCorrectPolynomial(ec_count);
    const Polynomial raw_poly(data, rs_poly.length() - 1);
    const Polynomial mod_poly = raw_poly.Mod(rs_poly);
    std::vector<uint8_t> ec(static_cast<std::size_t>(rs_poly.length() - 1), 0);
    for (std::size_t index = 0; index < ec.size(); ++index) {
      const int mod_index = static_cast<int>(index) + mod_poly.length() -
                            static_cast<int>(ec.size());
      ec[index] = mod_index >= 0 ? static_cast<uint8_t>(mod_poly[mod_index]) : 0;
    }
    data_blocks.push_back(std::move(data));
    ec_blocks.push_back(std::move(ec));
  }

  std::vector<uint8_t> result;
  for (int index = 0; index < max_data; ++index) {
    for (const auto& block : data_blocks) {
      if (index < static_cast<int>(block.size())) {
        result.push_back(block[static_cast<std::size_t>(index)]);
      }
    }
  }
  for (int index = 0; index < max_ec; ++index) {
    for (const auto& block : ec_blocks) {
      if (index < static_cast<int>(block.size())) {
        result.push_back(block[static_cast<std::size_t>(index)]);
      }
    }
  }
  return result;
}

int BchDigit(int data) {
  int digits = 0;
  while (data != 0) {
    ++digits;
    data >>= 1;
  }
  return digits;
}

int BchTypeInfo(int data) {
  const int g15 = (1 << 10) | (1 << 8) | (1 << 5) | (1 << 4) | (1 << 2) |
                  (1 << 1) | (1 << 0);
  int value = data << 10;
  while (BchDigit(value) - BchDigit(g15) >= 0) {
    value ^= g15 << (BchDigit(value) - BchDigit(g15));
  }
  const int mask = (1 << 14) | (1 << 12) | (1 << 10) | (1 << 4) | (1 << 1);
  return ((data << 10) | value) ^ mask;
}

int BchTypeNumber(int data) {
  const int g18 = (1 << 12) | (1 << 11) | (1 << 10) | (1 << 9) | (1 << 8) |
                  (1 << 5) | (1 << 2) | (1 << 0);
  int value = data << 12;
  while (BchDigit(value) - BchDigit(g18) >= 0) {
    value ^= g18 << (BchDigit(value) - BchDigit(g18));
  }
  return (data << 12) | value;
}

class QrImage {
 public:
  QrImage(int type, const std::vector<uint8_t>& data, int mask, bool test,
          char level)
      : size_(type * 4 + 17), type_(type), mask_(mask), level_(level) {
    modules_.assign(static_cast<std::size_t>(size_),
                    std::vector<int>(static_cast<std::size_t>(size_), -1));
    SetupProbe(0, 0);
    SetupProbe(size_ - 7, 0);
    SetupProbe(0, size_ - 7);
    SetupAdjust();
    SetupTiming();
    SetupTypeInfo(test);
    if (type_ >= 7) {
      SetupTypeNumber(test);
    }
    MapData(data);
  }

  bool Dark(int row, int col) const {
    return modules_[static_cast<std::size_t>(row)]
                   [static_cast<std::size_t>(col)] == 1;
  }
  int size() const { return size_; }
  int mask() const { return mask_; }

 private:
  void SetupProbe(int row, int col) {
    for (int r = -1; r <= 7; ++r) {
      if (row + r <= -1 || size_ <= row + r) {
        continue;
      }
      for (int c = -1; c <= 7; ++c) {
        if (col + c <= -1 || size_ <= col + c) {
          continue;
        }
        const bool dark =
            (0 <= r && r <= 6 && (c == 0 || c == 6)) ||
            (0 <= c && c <= 6 && (r == 0 || r == 6)) ||
            (2 <= r && r <= 4 && 2 <= c && c <= 4);
        modules_[static_cast<std::size_t>(row + r)]
                [static_cast<std::size_t>(col + c)] = dark ? 1 : 0;
      }
    }
  }

  void SetupAdjust() {
    const std::vector<int>& positions =
        kPatternPosition[static_cast<std::size_t>(type_ - 1)];
    for (const int row : positions) {
      for (const int col : positions) {
        if (modules_[static_cast<std::size_t>(row)]
                   [static_cast<std::size_t>(col)] != -1) {
          continue;
        }
        for (int r = -2; r <= 2; ++r) {
          for (int c = -2; c <= 2; ++c) {
            const bool dark = r == -2 || r == 2 || c == -2 || c == 2 ||
                              (r == 0 && c == 0);
            modules_[static_cast<std::size_t>(row + r)]
                    [static_cast<std::size_t>(col + c)] = dark ? 1 : 0;
          }
        }
      }
    }
  }

  void SetupTiming() {
    for (int row = 8; row < size_ - 8; ++row) {
      if (modules_[static_cast<std::size_t>(row)][6] != -1) {
        continue;
      }
      modules_[static_cast<std::size_t>(row)][6] = (row % 2 == 0) ? 1 : 0;
    }
    for (int col = 8; col < size_ - 8; ++col) {
      if (modules_[6][static_cast<std::size_t>(col)] != -1) {
        continue;
      }
      modules_[6][static_cast<std::size_t>(col)] = (col % 2 == 0) ? 1 : 0;
    }
  }

  void SetupTypeInfo(bool test) {
    const int data = (LevelCode(level_) << 3) | mask_;
    const int bits = BchTypeInfo(data);
    for (int index = 0; index < 15; ++index) {
      const bool dark = !test && ((bits >> index) & 1) == 1;
      if (index < 6) {
        modules_[static_cast<std::size_t>(index)][8] = dark ? 1 : 0;
      } else if (index < 8) {
        modules_[static_cast<std::size_t>(index + 1)][8] = dark ? 1 : 0;
      } else {
        modules_[static_cast<std::size_t>(size_ - 15 + index)][8] =
            dark ? 1 : 0;
      }
    }
    for (int index = 0; index < 15; ++index) {
      const bool dark = !test && ((bits >> index) & 1) == 1;
      if (index < 8) {
        modules_[8][static_cast<std::size_t>(size_ - index - 1)] =
            dark ? 1 : 0;
      } else if (index < 9) {
        modules_[8][static_cast<std::size_t>(15 - index - 1 + 1)] =
            dark ? 1 : 0;
      } else {
        modules_[8][static_cast<std::size_t>(15 - index - 1)] = dark ? 1 : 0;
      }
    }
    modules_[static_cast<std::size_t>(size_ - 8)][8] = !test ? 1 : 0;
  }

  void SetupTypeNumber(bool test) {
    const int bits = BchTypeNumber(type_);
    for (int index = 0; index < 18; ++index) {
      const bool dark = !test && ((bits >> index) & 1) == 1;
      modules_[static_cast<std::size_t>(index / 3)]
              [static_cast<std::size_t>(index % 3 + size_ - 8 - 3)] =
          dark ? 1 : 0;
    }
    for (int index = 0; index < 18; ++index) {
      const bool dark = !test && ((bits >> index) & 1) == 1;
      modules_[static_cast<std::size_t>(index % 3 + size_ - 8 - 3)]
              [static_cast<std::size_t>(index / 3)] = dark ? 1 : 0;
    }
  }

  static bool Mask(int mask, int row, int col) {
    switch (mask) {
      case 0:
        return (row + col) % 2 == 0;
      case 1:
        return row % 2 == 0;
      case 2:
        return col % 3 == 0;
      case 3:
        return (row + col) % 3 == 0;
      case 4:
        return (row / 2 + col / 3) % 2 == 0;
      case 5:
        return (row * col) % 2 + (row * col) % 3 == 0;
      case 6:
        return ((row * col) % 2 + (row * col) % 3) % 2 == 0;
      default:
        return ((row * col) % 3 + (row + col) % 2) % 2 == 0;
    }
  }

  void MapData(const std::vector<uint8_t>& data) {
    int increment = -1;
    int row = size_ - 1;
    int bit_index = 7;
    std::size_t byte_index = 0;
    for (int col = size_ - 1; col > 0; col -= 2) {
      if (col == 6) {
        --col;
      }
      while (true) {
        for (int offset = 0; offset < 2; ++offset) {
          const int target_col = col - offset;
          if (modules_[static_cast<std::size_t>(row)]
                     [static_cast<std::size_t>(target_col)] != -1) {
            continue;
          }
          bool dark = false;
          if (byte_index < data.size()) {
            dark = ((data[byte_index] >> bit_index) & 1) == 1;
          }
          if (Mask(mask_, row, target_col)) {
            dark = !dark;
          }
          modules_[static_cast<std::size_t>(row)]
                  [static_cast<std::size_t>(target_col)] = dark ? 1 : 0;
          --bit_index;
          if (bit_index == -1) {
            ++byte_index;
            bit_index = 7;
          }
        }
        row += increment;
        if (row < 0 || size_ <= row) {
          row -= increment;
          increment = -increment;
          break;
        }
      }
    }
  }

  int size_ = 0;
  int type_ = 0;
  int mask_ = 0;
  char level_ = 'L';
  std::vector<std::vector<int>> modules_;
};

double LostPoint(const QrImage& image) {
  const int size = image.size();
  double point = 0;
  for (int row = 0; row < size; ++row) {
    for (int col = 0; col < size; ++col) {
      int same = 0;
      const bool dark = image.Dark(row, col);
      for (int r = -1; r <= 1; ++r) {
        if (row + r < 0 || size <= row + r) {
          continue;
        }
        for (int c = -1; c <= 1; ++c) {
          if (col + c < 0 || size <= col + c || (r == 0 && c == 0)) {
            continue;
          }
          if (dark == image.Dark(row + r, col + c)) {
            ++same;
          }
        }
      }
      if (same > 5) {
        point += 3 + same - 5;
      }
    }
  }
  for (int row = 0; row < size - 1; ++row) {
    for (int col = 0; col < size - 1; ++col) {
      int count = 0;
      if (image.Dark(row, col)) ++count;
      if (image.Dark(row + 1, col)) ++count;
      if (image.Dark(row, col + 1)) ++count;
      if (image.Dark(row + 1, col + 1)) ++count;
      if (count == 0 || count == 4) {
        point += 3;
      }
    }
  }
  for (int row = 0; row < size; ++row) {
    for (int col = 0; col < size - 6; ++col) {
      if (image.Dark(row, col) && !image.Dark(row, col + 1) &&
          image.Dark(row, col + 2) && image.Dark(row, col + 3) &&
          image.Dark(row, col + 4) && !image.Dark(row, col + 5) &&
          image.Dark(row, col + 6)) {
        point += 40;
      }
    }
  }
  for (int col = 0; col < size; ++col) {
    for (int row = 0; row < size - 6; ++row) {
      if (image.Dark(row, col) && !image.Dark(row + 1, col) &&
          image.Dark(row + 2, col) && image.Dark(row + 3, col) &&
          image.Dark(row + 4, col) && !image.Dark(row + 5, col) &&
          image.Dark(row + 6, col)) {
        point += 40;
      }
    }
  }
  int dark_count = 0;
  for (int col = 0; col < size; ++col) {
    for (int row = 0; row < size; ++row) {
      if (image.Dark(row, col)) {
        ++dark_count;
      }
    }
  }
  const double ratio =
      std::abs(100.0 * dark_count / size / size - 50.0) / 5.0;
  return point + ratio * 10;
}

}  // namespace

QrMatrix GenerateQr(const std::string& text, char ecc) {
  QrMatrix matrix;
  if (text.empty()) {
    matrix.error = "empty_text";
    return matrix;
  }
  if (ecc != 'M' && ecc != 'Q' && ecc != 'H') {
    ecc = 'L';
  }
  const int type = CalculateTypeNumber(text, ecc);
  std::string error;
  const std::vector<uint8_t> data = CreateData(type, text, ecc, &error);
  if (!error.empty()) {
    matrix.error = error;
    return matrix;
  }
  int best_mask = 0;
  double best_point = 0;
  for (int mask = 0; mask < 8; ++mask) {
    const QrImage image(type, data, mask, true, ecc);
    const double point = LostPoint(image);
    if (mask == 0 || point < best_point) {
      best_mask = mask;
      best_point = point;
    }
  }
  const QrImage image(type, data, best_mask, false, ecc);
  matrix.size = image.size();
  matrix.rows.reserve(static_cast<std::size_t>(matrix.size));
  for (int row = 0; row < matrix.size; ++row) {
    std::string line;
    line.reserve(static_cast<std::size_t>(matrix.size));
    for (int col = 0; col < matrix.size; ++col) {
      line.push_back(image.Dark(row, col) ? '1' : '0');
    }
    matrix.rows.push_back(std::move(line));
  }
  matrix.ok = true;
  return matrix;
}

}  // namespace aquascope::tools