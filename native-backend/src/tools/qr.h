#ifndef AQUASCOPE_TOOLS_QR_H
#define AQUASCOPE_TOOLS_QR_H

#include <string>
#include <vector>

namespace aquascope::tools {

struct QrMatrix {
  bool ok = false;
  int size = 0;
  std::vector<std::string> rows;
  std::string error;
};

QrMatrix GenerateQr(const std::string& text, char ecc = 'L');

}  // namespace aquascope::tools

#endif