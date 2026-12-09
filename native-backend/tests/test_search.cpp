#include "search.h"

#include <chrono>
#include <cstdio>
#include <string>
#include <vector>

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

aquascope::query::SearchDocument Document(
    uint64_t id, const std::string& method, const std::string& url,
    const std::string& response_type, int status, int64_t duration,
    const std::string& protocol) {
  aquascope::query::SearchDocument document;
  document.record_id = id;
  document.method = method;
  document.url = url;
  document.response_content_type = response_type;
  document.status = status;
  document.duration_ms = duration;
  document.protocol = protocol;
  document.started_ms = 1000 + static_cast<int64_t>(id);
  return document;
}

std::vector<aquascope::query::SearchDocument> Documents() {
  std::vector<aquascope::query::SearchDocument> documents;
  auto users = Document(1, "GET", "https://api.test/users", "application/json",
                        200, 12, "HTTP/1.1");
  users.request_headers.push_back({"x-token", "abc"});
  users.response_headers.push_back({"content-type", "application/json"});
  users.response_body = "{\"users\":[]}";
  documents.push_back(users);

  auto login = Document(2, "POST", "https://api.test/login", "text/html", 302,
                        80, "HTTP/2");
  login.request_content_type = "application/x-www-form-urlencoded";
  login.request_body = "user=alice";
  login.response_headers.push_back({"set-cookie", "sid=1"});
  documents.push_back(login);

  auto plain = Document(3, "GET", "http://plain.test/a.txt", "text/plain", 404,
                        5, "HTTP/1.1");
  plain.response_body = "not found";
  documents.push_back(plain);

  auto socket = Document(4, "GET", "wss://ws.test/socket", "", 101, 300, "WS");
  socket.request_frames.push_back("frame-one");
  documents.push_back(socket);

  auto stream = Document(5, "GET", "https://sse.test/stream",
                         "text/event-stream", 200, 900, "SSE");
  stream.response_frames.push_back("event-data");
  documents.push_back(stream);

  auto slow = Document(6, "GET", "https://api.test/slow", "application/json",
                       500, 5000, "h2");
  documents.push_back(slow);
  return documents;
}

void TestFilterMatrix() {
  const auto documents = Documents();
  aquascope::query::SearchQuery query;
  query.method = "POST";
  aquascope::query::SearchResult result =
      aquascope::query::Search(documents, query, 2000);
  Check(result.total == 1 && result.hits[0].record_id == 2,
        "search filters by method");

  query = {};
  query.request_content_type = "application/x-www-form-urlencoded";
  result = aquascope::query::Search(documents, query, 2000);
  Check(result.total == 1 && result.hits[0].record_id == 2,
        "search filters by request content type");

  query = {};
  query.response_content_types = {"application/json"};
  result = aquascope::query::Search(documents, query, 2000);
  Check(result.total == 2, "search filters by response content type");

  query = {};
  query.status_from = 400;
  query.status_to = 500;
  result = aquascope::query::Search(documents, query, 2000);
  Check(result.total == 2, "search filters by status range");

  query = {};
  query.duration_from = 100;
  query.duration_to = 1000;
  result = aquascope::query::Search(documents, query, 2000);
  Check(result.total == 2, "search filters by duration range");

  query = {};
  query.protocols = {"ws"};
  result = aquascope::query::Search(documents, query, 2000);
  Check(result.total == 1 && result.hits[0].record_id == 4,
        "search filters by ws protocol");

  query = {};
  query.protocols = {"h2"};
  result = aquascope::query::Search(documents, query, 2000);
  Check(result.total == 2, "search filters by h2 protocol");

  query = {};
  query.keyword = "users";
  query.fields = {aquascope::query::SearchField::kUrl};
  result = aquascope::query::Search(documents, query, 2000);
  Check(result.total == 1 && result.hits[0].record_id == 1,
        "search keyword matches url");

  query = {};
  query.keyword = "set-cookie";
  query.fields = {aquascope::query::SearchField::kResponseHeader};
  result = aquascope::query::Search(documents, query, 2000);
  Check(result.total == 1 && result.hits[0].record_id == 2,
        "search keyword matches response header");

  query = {};
  query.keyword = "alice";
  query.fields = {aquascope::query::SearchField::kRequestBody};
  result = aquascope::query::Search(documents, query, 2000);
  Check(result.total == 1, "search keyword matches request body");

  query = {};
  query.keyword = "frame-one";
  query.fields = {aquascope::query::SearchField::kRequestBody};
  result = aquascope::query::Search(documents, query, 2000);
  Check(result.total == 0, "search skips frames without ws filter");

  query = {};
  query.keyword = "frame-one";
  query.fields = {aquascope::query::SearchField::kRequestBody};
  query.protocols = {"ws"};
  result = aquascope::query::Search(documents, query, 2000);
  Check(result.total == 1, "search scans frames when ws filter set");
}

void TestRegexCaseAndTimeout() {
  const auto documents = Documents();
  aquascope::query::SearchQuery query;
  query.keyword = "USERS";
  query.fields = {aquascope::query::SearchField::kUrl};
  aquascope::query::SearchResult result =
      aquascope::query::Search(documents, query, 2000);
  Check(result.total == 1, "search is case-insensitive by default");

  query.case_sensitive = true;
  result = aquascope::query::Search(documents, query, 2000);
  Check(result.total == 0, "search honors case sensitivity");

  query = {};
  query.regex = true;
  query.keyword = "^https://api\\.test/(users|slow)$";
  query.fields = {aquascope::query::SearchField::kUrl};
  result = aquascope::query::Search(documents, query, 2000);
  Check(result.total == 2, "search supports regular expressions");

  query.keyword = "(";
  result = aquascope::query::Search(documents, query, 2000);
  Check(result.total == 0, "invalid regex matches nothing");

  query = {};
  query.timeout_ms = 1;
  query.start_ms = 1000;
  result = aquascope::query::Search(documents, query, 1005);
  Check(result.timed_out && !result.ok, "search reports timeout");
  Check(result.error == "search_timeout", "search timeout error code");
  Check(result.has_more, "search timeout returns partial marker");
  Check(result.scanned < documents.size(), "search timeout stops scanning");
}

void TestPaginationTotals() {
  const auto documents = Documents();
  aquascope::query::SearchQuery query;
  query.sort = aquascope::query::SearchSort::kStarted;
  query.descending = true;
  query.limit = 2;
  aquascope::query::SearchResult first =
      aquascope::query::Search(documents, query, 2000);
  Check(first.total == 6, "search total matches all hits");
  Check(first.hits.size() == 2 && first.has_more,
        "search first page has more");

  query.offset = 4;
  const aquascope::query::SearchResult last =
      aquascope::query::Search(documents, query, 2000);
  Check(last.total == 6, "search total consistent across pages");
  Check(last.hits.size() == 2 && !last.has_more,
        "search last page closes has_more");
  Check(first.hits[0].record_id == 6 && last.hits[1].record_id == 1,
        "search sorts by started descending");

  std::vector<uint64_t> ids;
  for (uint32_t offset = 0; offset < 6; offset += 2) {
    query.offset = offset;
    const auto page = aquascope::query::Search(documents, query, 2000);
    for (const auto& hit : page.hits) {
      ids.push_back(hit.record_id);
    }
  }
  Check(ids.size() == 6, "search pages cover all records");
}

void TestIdSemanticsAndWindow() {
  auto documents = Documents();
  documents[0].active_id = "active-1";
  documents[0].archive_id = "archive-1";
  documents[0].original_id = "original-1";
  documents[0].export_id = "export-1";
  aquascope::query::SearchQuery query;
  query.keyword = "users";
  query.fields = {aquascope::query::SearchField::kUrl};
  const auto result = aquascope::query::Search(documents, query, 2000);
  Check(result.total == 1, "id semantics record found");
  const auto& hit = result.hits[0];
  Check(hit.record_id == 1, "record id is independent");
  Check(hit.active_id == "active-1", "active id preserved");
  Check(hit.archive_id == "archive-1", "archive id preserved");
  Check(hit.original_id == "original-1", "original id preserved");
  Check(hit.export_id == "export-1", "export id preserved");
  Check(hit.active_id != hit.archive_id && hit.original_id != hit.export_id,
        "ids do not alias");

  std::vector<aquascope::query::SearchDocument> bulk;
  bulk.reserve(300);
  for (uint64_t index = 0; index < 300; ++index) {
    bulk.push_back(Document(index, "GET", "https://bulk.test/" +
                                              std::to_string(index),
                            "text/plain", 200, 1, "HTTP/1.1"));
  }
  aquascope::query::SearchQuery all;
  const auto bulk_result = aquascope::query::Search(bulk, all, 2000);
  Check(bulk_result.total == 300,
        "summary window does not cap full search");
}

void TestPerformance() {
  std::vector<aquascope::query::SearchDocument> bulk;
  bulk.reserve(100000);
  for (uint64_t index = 0; index < 100000; ++index) {
    bulk.push_back(Document(index, "GET",
                            index % 2 == 0 ? "https://hit.test/"
                                           : "https://miss.test/",
                            "text/plain", 200, 1, "HTTP/1.1"));
  }
  aquascope::query::SearchQuery query;
  query.keyword = "hit.test";
  query.fields = {aquascope::query::SearchField::kUrl};
  query.sort = aquascope::query::SearchSort::kStarted;
  query.offset = 49950;
  query.limit = 50;
  const auto started = std::chrono::steady_clock::now();
  const auto result = aquascope::query::Search(bulk, query,
                                              static_cast<int64_t>(0));
  const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
                           std::chrono::steady_clock::now() - started)
                           .count();
  Check(result.total == 50000, "bulk search total");
  Check(result.hits.size() == 50, "bulk search page size");
  Check(elapsed < 2000, "bulk search page under 2s");
}

}  // namespace

int main() {
  TestFilterMatrix();
  TestRegexCaseAndTimeout();
  TestPaginationTotals();
  TestIdSemanticsAndWindow();
  TestPerformance();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d search check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Search checks passed\n");
  return 0;
}