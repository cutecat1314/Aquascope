#include "json_value.h"
#include "rule_crud.h"

#include <cstdio>
#include <string>

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

using aquascope::interceptors::CrudResult;
using aquascope::interceptors::RuleCrud;
using aquascope::json::Value;

Value Parse(const std::string& text) {
  Value value;
  aquascope::json::Parse(text, &value);
  return value;
}

Value Item(const std::string& url, const std::string& type) {
  Value item = Value::Object();
  item.Set("url", Value::String(url));
  item.Set("type", Value::String(type));
  item.Set("enabled", Value::Bool(true));
  return item;
}

void TestCrudLifecycle() {
  int writes = 0;
  bool writer_ok = true;
  RuleCrud crud(
      Parse(R"({"enabled":true,"list":[{"url":"*.a.test","type":"requestUpdate","enabled":true}]})"),
      "list", {"url", "type"},
      [&writes, &writer_ok](const Value&) {
        ++writes;
        return writer_ok;
      });
  Check(crud.Size() == 1, "initial size");

  Check(crud.Create(Item("*.b.test", "requestUpdate")).ok && crud.Size() == 2 &&
            writes == 1,
        "create appends and writes");
  const CrudResult missing = crud.Create(Parse(R"({"url":"*.c.test"})"));
  Check(!missing.ok && missing.error == "missing_field:type",
        "create rejects missing field");
  Check(crud.Size() == 2, "rejected create leaves collection intact");

  Check(crud.Update(0, Item("*.d.test", "requestUpdate")).ok, "update succeeds");
  const Value& first = crud.Document().Find("list")->array[0];
  Check(first.Find("url")->string_value == "*.d.test", "update applied");

  Check(crud.SetEnabled(0, false).ok &&
            crud.Document().Find("list")->array[0].Find("enabled")->AsBool(true) ==
                false,
        "toggle applied");

  Check(crud.Move(1, 0).ok, "move succeeds");
  Check(crud.Document().Find("list")->array[0].Find("url")->string_value ==
            "*.b.test",
        "move reorders");

  Check(crud.Delete(0).ok && crud.Size() == 1, "delete removes item");
  const Value exported = Parse(crud.Export());
  Check(exported.Find("list")->array.size() == 1, "export round-trip");
}

void TestInvalidPatternAndRollback() {
  int writes = 0;
  bool writer_ok = true;
  RuleCrud crud(Parse(R"({"enabled":true,"list":[]})"), "list",
                {"url", "type"},
                [&writes, &writer_ok](const Value&) {
                  ++writes;
                  return writer_ok;
                });
  const CrudResult invalid = crud.Create(Item("https://[", "requestUpdate"));
  Check(!invalid.ok && invalid.error.find("invalid_pattern") != std::string::npos,
        "invalid pattern rejected at save");

  writer_ok = false;
  const CrudResult failed = crud.Create(Item("*.ok.test", "requestUpdate"));
  Check(!failed.ok && failed.error == "config_write_failed",
        "write failure reported");
  Check(crud.Size() == 0, "write failure rolls back collection");
}

void TestImport() {
  int writes = 0;
  RuleCrud crud(Parse(R"({"enabled":true,"list":[]})"), "list",
                {"url", "type"},
                [&writes](const Value&) {
                  ++writes;
                  return true;
                });
  const Value imported =
      Parse(R"([{"url":"*.one.test","type":"requestUpdate"},{"url":"*.two.test"}])");
  const CrudResult result = crud.Import(imported);
  Check(result.ok && result.applied == 1 && result.issues.size() == 1,
        "import reports per-item result");
  Check(crud.Size() == 1, "import keeps only valid items");
  Check(writes == 1, "import writes once");

  const CrudResult all_invalid =
      crud.Import(Parse(R"([{"url":"x"}])"));
  Check(all_invalid.ok && all_invalid.applied == 0 &&
            all_invalid.issues.size() == 1,
        "all-invalid import does not write");
  Check(crud.Size() == 1, "all-invalid import leaves collection intact");
}

void TestJsonStringEscapes() {
  // Windows clients hand us absolute paths, and a path written with single
  // backslashes (`C:\Users\x`) contains escapes that RFC 8259 does not define.
  // Rejecting the document would discard every other field too, so an unknown
  // escape is kept as the literal character.
  const Value value = Parse(R"({"path":"C:\Users\x\a.txt"})");
  const Value* path = value.Find("path");
  Check(path != nullptr && path->string_value == "C:\\Users\\x\\a.txt",
        "json keeps a backslash that starts no defined escape");
  const Value standard = Parse(R"({"path":"C:\\Users\\x"})");
  const Value* escaped = standard.Find("path");
  Check(escaped != nullptr && escaped->string_value == "C:\\Users\\x",
        "json still folds a doubled backslash into one");
  Check(aquascope::json::Serialize(Parse(R"({"p":"a\qb"})")) ==
            R"({"p":"a\\qb"})",
        "json re-escapes a literal backslash on serialize");
}

}  // namespace

int main() {
  TestCrudLifecycle();
  TestInvalidPatternAndRollback();
  TestImport();
  TestJsonStringEscapes();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d crud check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Rule CRUD checks passed\n");
  return 0;
}