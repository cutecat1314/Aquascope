#ifndef AQUASCOPE_QUERY_SEARCH_H
#define AQUASCOPE_QUERY_SEARCH_H

#include <cstdint>
#include <string>
#include <vector>

#include "../http1/parser.h"

namespace aquascope::query {

enum class SearchField {
  kUrl = 0,
  kMethod = 1,
  kResponseContentType = 2,
  kRequestHeader = 3,
  kRequestBody = 4,
  kResponseHeader = 5,
  kResponseBody = 6,
};

enum class SearchSort {
  kNone = 0,
  kStarted = 1,
  kDuration = 2,
  kStatus = 3,
  kMethod = 4,
  kUrl = 5,
};

struct SearchDocument {
  uint64_t record_id = 0;
  std::string active_id;
  std::string archive_id;
  std::string original_id;
  std::string export_id;
  std::string method;
  std::string url;
  std::vector<aquascope::http1::Header> request_headers;
  std::vector<aquascope::http1::Header> response_headers;
  std::string request_body;
  std::string response_body;
  std::string request_content_type;
  std::string response_content_type;
  std::string protocol;
  int status = 0;
  int64_t duration_ms = -1;
  int64_t started_ms = 0;
  std::vector<std::string> request_frames;
  std::vector<std::string> response_frames;
};

struct SearchQuery {
  std::string keyword;
  bool case_sensitive = false;
  bool regex = false;
  std::vector<SearchField> fields;
  std::string method;
  std::string request_content_type;
  std::vector<std::string> response_content_types;
  int status_from = -1;
  int status_to = -1;
  int64_t duration_from = -1;
  int64_t duration_to = -1;
  std::vector<std::string> protocols;
  SearchSort sort = SearchSort::kNone;
  bool descending = false;
  uint32_t offset = 0;
  uint32_t limit = 50;
  int64_t timeout_ms = 45000;
  int64_t start_ms = 0;
};

struct SearchHit {
  uint64_t record_id = 0;
  std::string active_id;
  std::string archive_id;
  std::string original_id;
  std::string export_id;
  std::string method;
  std::string url;
  int status = 0;
  int64_t duration_ms = -1;
  int64_t started_ms = 0;
};

struct SearchResult {
  bool ok = true;
  bool timed_out = false;
  bool has_more = false;
  uint64_t scanned = 0;
  uint32_t total = 0;
  std::vector<SearchHit> hits;
  std::string error;
};

const char* SearchFieldString(SearchField field);
const char* SearchSortString(SearchSort sort);

SearchResult Search(const std::vector<SearchDocument>& documents,
                    const SearchQuery& query, int64_t now_ms);

}  // namespace aquascope::query

#endif