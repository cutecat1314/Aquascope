// Platform services reached from the native UI: external links, scanning and
// the system share panel. The real OhosServices.ets runs against SDK fakes.
const assert = require('node:assert/strict');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

function setup() {
  const f = fixture();
  const started = [];
  const controllers = [];
  const context = { startAbility: async want => { started.push(want); } };
  const scan = {
    ScanType: { QR_CODE: 1 },
    startScanForResult: async () => ({ originalValue: 'https://aquascope.test/扫码' }),
    decode: async () => [{ originalValue: 'image-code' }],
  };
  f.stubs['@kit.AbilityKit'] = {
    common: {},
    bundleManager: { canOpenLink: url => url.startsWith('https:') },
  };
  f.stubs['@kit.CoreFileKit'].fileUri = { getUriFromPath: path => `file://app${path}` };
  f.stubs['@kit.ArkData'] = { uniformTypeDescriptor: {
    getUniformDataTypeByFilenameExtension: ext => ext === '.png' ? 'general.png' : 'general.file',
  } };
  f.stubs['@kit.ScanKit'] = { scanCore: scan, scanBarcode: scan, detectBarcode: scan };
  const share = {
    SharedData: class {
      constructor(record) { this.records = [record]; }
      addRecord(record) { this.records.push(record); }
    },
    ShareController: class {
      constructor(data) { this.data = data; this.handlers = {}; controllers.push(this); }
      on(event, handler) { this.handlers[event] = handler; }
      off(event, handler) {
        if (event === 'dismiss') assert.equal(handler, this.handlers[event]);
        delete this.handlers[event];
      }
      async show() {}
    },
  };
  f.stubs['@kit.ShareKit'] = { systemShare: share };
  const { OhosServices } = f.load('../platform/OhosServices');
  return { f, services: new OhosServices(context), started, controllers, scan };
}

test('external links use the system view action and report launch failures', async () => {
  const s = setup();
  assert.equal(s.services.canLaunchUrl('https://example.com'), true);
  assert.equal(s.services.canLaunchUrl('unknown:app'), false);
  assert.equal(await s.services.launchUrl('https://example.com/路径'), true);
  assert.equal(s.started.length, 1);
  assert.equal(s.started[0].action, 'ohos.want.action.viewData');
  assert.equal(s.started[0].uri, 'https://example.com/路径');
  s.services.context = { startAbility: async () => { throw new Error('no handler'); } };
  assert.equal(await s.services.launchUrl('https://example.com'), false);
});

test('scanning returns QR content and keeps cancellation distinct from failure', async () => {
  const s = setup();
  assert.equal(await s.services.scanCode(), 'https://aquascope.test/扫码');
  assert.equal(await s.services.scanImage('/data/a.png'), 'image-code');
  s.scan.startScanForResult = async () => { const e = new Error('cancelled'); e.code = 1000500002; throw e; };
  assert.equal(await s.services.scanCode(), null);
  s.scan.decode = async () => { const e = new Error('permission'); e.code = 201; throw e; };
  await assert.rejects(s.services.scanImage('/data/a.png'), /201: permission/);
  s.scan.decode = async () => [];
  assert.equal(await s.services.scanImage('/data/a.png'), null);
});

test('sharing sends text and file records with the right system data types', async () => {
  const s = setup();
  const outcome = s.services.share('https://example.com', '标题', true, ['/data/a.png', '/data/b.bin']);
  assert.equal(s.controllers.length, 1);
  const records = s.controllers[0].data.records;
  assert.deepEqual(records.map(r => r.utd), ['general.hyperlink', 'general.png', 'general.file']);
  assert.equal(records[0].content, 'https://example.com');
  assert.equal(records[1].uri, 'file://app/data/a.png');
  s.controllers[0].handlers.shareCompleted({ targetAbilityInfo: { name: 'com.example.share' } });
  assert.deepEqual(await outcome, { status: 'success', target: 'com.example.share' });
});

test('dismissing the share panel completes with a dismissed outcome once', async () => {
  const s = setup();
  const outcome = s.services.share('plain text', 'title', false, []);
  assert.equal(s.controllers[0].data.records[0].utd, 'general.plain-text');
  const dismiss = s.controllers[0].handlers.dismiss;
  dismiss();
  dismiss();
  assert.deepEqual(await outcome, { status: 'dismissed', target: '' });
  assert.equal(s.controllers[0].handlers.dismiss, undefined, 'the panel listener is released');
  // The panel is free again after the first outcome.
  const second = s.services.share('again', 'title', false, []);
  s.controllers[1].handlers.dismiss();
  assert.deepEqual(await second, { status: 'dismissed', target: '' });
});

test('an open share panel blocks a second one and empty records are rejected', async () => {
  const s = setup();
  const first = s.services.share('text', 'title', false, []);
  await assert.rejects(s.services.share('text', 'title', false, []), /share_already_active/);
  s.controllers[0].handlers.dismiss();
  await first;
  await assert.rejects(s.services.share(null, 'title', false, []), /Share between 1 and 500 records/);
  const tooMany = Array.from({ length: 501 }, (_, i) => `/data/${i}.bin`);
  await assert.rejects(s.services.share(null, 'title', false, tooMany), /Share between 1 and 500 records/);
});

test('a share panel that fails to open releases the lock', async () => {
  const s = setup();
  s.controllers.length = 0;
  const { systemShare } = s.f.stubs['@kit.ShareKit'];
  const original = systemShare.ShareController;
  systemShare.ShareController = class extends original {
    async show() { throw new Error('panel unavailable'); }
  };
  await assert.rejects(s.services.share('text', 'title', false, []), /panel unavailable/);
  systemShare.ShareController = original;
  const retry = s.services.share('text', 'title', false, []);
  assert.equal(s.controllers.at(-1) instanceof original, true);
  s.controllers.at(-1).handlers.dismiss();
  assert.deepEqual(await retry, { status: 'dismissed', target: '' });
});

test('missing syscaps report the localized capability errors instead of calling the API', async () => {
  const s = setup();
  s.f.unsupportedSyscaps.add('SystemCapability.Multimedia.Scan.ScanBarcode');
  await assert.rejects(s.services.scanCode(), /scan_unavailable/);
  await assert.rejects(s.services.scanImage('/data/a.png'), /scan_unavailable/);
  s.f.unsupportedSyscaps.clear();
  s.f.unsupportedSyscaps.add('SystemCapability.Collaboration.SystemShare');
  await assert.rejects(s.services.share('text', 'title', false, []), /share_unavailable/);
});
