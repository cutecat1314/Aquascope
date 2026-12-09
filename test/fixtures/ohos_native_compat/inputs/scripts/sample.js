// controlled fixture
globalThis.__fixture = { name: 'sample', calls: 0 };
function onRequest(request) {
  globalThis.__fixture.calls += 1;
  return request;
}
