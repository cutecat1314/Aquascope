#ifndef AQUASCOPE_TOOLS_JSON_TREE_H
#define AQUASCOPE_TOOLS_JSON_TREE_H
#include "../storage/json_value.h"
namespace aquascope::tools {
json::Value BuildJsonTree(const json::Value& query);
}
#endif
