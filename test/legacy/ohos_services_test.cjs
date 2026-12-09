// Execute real ArkTS service code with SDK boundaries replaced by controlled fakes.
const assert = require('node:assert/strict');
const test = require('node:test');
const { fixture, tick, deferred } = require('./support/ohos_runtime.cjs');

function servicesFixture() {
  const f = fixture();
  const controllers = [];
  const wants = [];
  const context = { startAbility: async want => { wants.push(want); } };
  const scan = {
    ScanType: { QR_CODE: 1 },
    startScanForResult: async () => ({ originalValue: 'https://aquascope.test/扫码' }),
    decode: async () => [{ originalValue: 'image-code' }],
  };
  f.stubs['@kit.AbilityKit'] = { bundleManager: { canOpenLink: url => url.startsWith('https:') } };
  f.stubs['@kit.ArkData'] = { uniformTypeDescriptor: {
    getUniformDataTypeByFilenameExtension: ext => ext === '.png' ? 'general.png' : 'general.file',
  } };
  f.stubs['@kit.CoreFileKit'].fileUri = { getUriFromPath: path => `file://app${path}` };
  f.stubs['@kit.ScanKit'] = { scanCore: scan, scanBarcode: scan, detectBarcode: scan };
  const show = deferred();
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
      async show() { await show.promise; }
    },
  };
  f.stubs['@kit.ShareKit'] = { systemShare: share };
  const { OhosServices } = f.load('../platform/OhosServices');
  const service = new OhosServices(context);
  function call(method, args = {}) {
    const replies = [];
    const errors = [];
    const done = deferred();
    const handled = service.handle({ method, argument: key => args[key] ?? null }, {
      success: value => { replies.push(value); done.resolve(); },
      error: (code, message) => { errors.push({ code, message }); done.resolve(); },
    });
    return { handled, replies, errors, done: done.promise };
  }
  return { f, service, context, wants, controllers, share, scan, call, show };
}

test('HarmonyOS external links use the system view action and report launch failures', async () => {
  const f = servicesFixture();
  assert.deepEqual(f.call('canLaunchUrl', { url: 'https://example.com' }).replies, [true]);
  assert.deepEqual(f.call('canLaunchUrl', { url: 'unknown:app' }).replies, [false]);
  let result = f.call('launchUrl', { url: 'https://example.com/路径' });
  await result.done;
  assert.deepEqual(result.replies, [true]);
  assert.deepEqual(f.wants[0], { action: 'ohos.want.action.viewData',
    entities: ['entity.system.browsable'], uri: 'https://example.com/路径' });
  f.context.startAbility = async () => { throw new Error('unavailable'); };
  result = f.call('launchUrl', { url: 'unknown:app' });
  await result.done;
  assert.deepEqual(result.replies, [false]);
  assert.equal(f.call('otherPluginMethod').handled, false);
});

test('HarmonyOS camera scanning and local image decoding return QR content', async () => {
  const f = servicesFixture();
  const camera = f.call('scanCode');
  await camera.done;
  assert.deepEqual(camera.replies, ['https://aquascope.test/扫码']);
  f.scan.decode = async (image, options) => {
    assert.equal(image.uri, 'file://app/imports/二维码.png');
    assert.deepEqual(options.scanTypes, [1]);
    return [{ originalValue: 'image-code' }];
  };
  const image = f.call('scanImage', { path: '/imports/二维码.png' });
  await image.done;
  assert.deepEqual(image.replies, ['image-code']);
  f.scan.decode = async () => [];
  const empty = f.call('scanImage', { path: '/empty.png' });
  await empty.done;
  assert.deepEqual(empty.replies, [null]);
});

test('HarmonyOS scanner cancellation is distinct from permission or decoding failure', async () => {
  const f = servicesFixture();
  f.scan.startScanForResult = async () => { throw { code: 1000500002, message: 'cancelled' }; };
  const cancelled = f.call('scanCode');
  await cancelled.done;
  assert.deepEqual(cancelled.replies, [null]);
  f.scan.startScanForResult = async () => { throw { code: 201, message: 'permission denied' }; };
  const denied = f.call('scanCode');
  await denied.done;
  assert.deepEqual(denied.errors, [{ code: '201', message: 'permission denied' }]);
});

test('HarmonyOS shares text and file URIs and completes exactly once after the user action', async () => {
  const f = servicesFixture();
  const result = f.call('share', { text: '正文', title: 'HAR', paths: ['/cache/traffic.har'] });
  const c = f.controllers[0];
  assert.deepEqual(c.data.records, [
    { utd: 'general.plain-text', content: '正文', title: 'HAR' },
    { utd: 'general.file', uri: 'file://app/cache/traffic.har', title: 'HAR' },
  ]);
  f.show.resolve();
  await tick();
  assert.equal(result.replies.length, 0, 'displaying the panel must not report a completed share');
  const dismissed = c.handlers.dismiss;
  c.handlers.shareCompleted({ targetAbilityInfo: { name: 'Receiver' } });
  dismissed();
  assert.deepEqual(result.replies, [new Map([['status', 'success'], ['target', 'Receiver']])]);
  assert.deepEqual(c.handlers, {});
  assert.equal(f.call('share', { text: 'next' }).errors.length, 0);
});

test('HarmonyOS prevents overlapping share panels and releases the lock on dismissal', async () => {
  const f = servicesFixture();
  const first = f.call('share', { text: 'first', isUrl: true });
  assert.equal(f.controllers[0].data.records[0].utd, 'general.hyperlink');
  assert.equal(f.call('share', { text: 'second' }).errors[0].code, 'share_already_active');
  f.controllers[0].handlers.dismiss();
  assert.equal(first.replies[0].get('status'), 'dismissed');
  assert.equal(f.call('share', { text: 'retry' }).errors.length, 0);
  f.show.resolve();
  await tick();
});

test('HarmonyOS shared QR images retain their system data type for image receivers', () => {
  const f = servicesFixture();
  f.call('share', { paths: ['/cache/二维码.PNG'] });
  assert.equal(f.controllers[0].data.records[0].utd, 'general.png');
  f.controllers[0].handlers.dismiss();
  f.show.resolve();
});

test('HarmonyOS failed share display removes listeners and permits retry without duplicate replies', async () => {
  const f = servicesFixture();
  f.share.ShareController.prototype.show = async () => { throw { code: 123, message: 'display failed' }; };
  const result = f.call('share', { text: 'hello' });
  const lateDismiss = f.controllers[0].handlers.dismiss;
  await result.done;
  assert.deepEqual(result.errors, [{ code: '123', message: 'display failed' }]);
  assert.deepEqual(f.controllers[0].handlers, {});
  lateDismiss();
  assert.equal(result.replies.length, 0);
  const retry = f.call('share', { text: 'retry' });
  await retry.done;
  assert.equal(retry.errors[0].code, '123');
});

test('HarmonyOS rejects empty or oversized share records without leaving the panel locked', async () => {
  const f = servicesFixture();
  assert.equal(f.call('share').errors[0].code, 'share_failed');
  assert.equal(f.call('share', { paths: Array(501).fill('/file') }).errors[0].code, 'share_failed');
  assert.equal(f.call('share', { text: 'valid' }).errors.length, 0);
  f.controllers[0].handlers.dismiss();
  f.show.resolve();
});
