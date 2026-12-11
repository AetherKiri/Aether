const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { setTimeout: delay } = require('node:timers/promises');

const [modulePath, variant = '', store, operation] = process.argv.slice(2);
const expectWa2 = variant === '--wa2';
const root = path.resolve(__dirname, '../../../..');

async function run() {
  const createRuntime = require(path.resolve(modulePath));
  const module = await createRuntime({
    preRun: [(instance) => {
      instance.ENV.SDL_AUDIODRIVER = 'dummy';
    }],
  });
  module.FS.mkdir('/userfs');
  module.FS.mount(module.NODEFS, { root: store }, '/userfs');
  module.FS.writeFile('/runtime.otf', fs.readFileSync(path.join(
    root, 'apps/godot_app/assets/fonts/aetherkiri-runtime-cjk.otf',
  )));
  const call = (name, type = 'number', args = [], values = []) =>
    module.ccall(`aether_web_${name}`, type, args, values);
  const providers = JSON.parse(call('providers', 'string')).sort();
  assert.deepEqual(providers, expectWa2 ? ['onscripter', 'wa2'] : ['onscripter']);
  const wa2 = '/userfs/WA2';
  const inspected = JSON.parse(call('inspect', 'string', ['string'], [wa2]));
  assert.equal(inspected.runtime, expectWa2 ? 'wa2' : 'kirikiri');
  assert.equal(inspected.canPlay, expectWa2);
  const wa2Route = JSON.parse(call('open', 'string', ['string', 'string', 'string'],
    [wa2, '/userfs', '/runtime.otf']));
  if (expectWa2) {
    assert.equal(wa2Route.error, undefined);
    assert.equal(wa2Route.route.runtime, 'wa2');
    assert.equal(wa2Route.route.host, 'native');
    let firstFrame;
    for (const deadline = Date.now() + 15000; Date.now() < deadline;) {
      assert.notEqual(call('tick'), 3, call('error', 'string'));
      firstFrame = call('frame');
      if (firstFrame) break;
      await delay(16);
    }
    assert.ok(firstFrame, 'WA2 must publish a title frame');
    assert.equal(call('width'), 1280);
    assert.equal(call('height'), 720);
    call('close', null);
    assert.equal(call('tick'), 0);
    console.log('WebAssembly WA2 published its title frame and closed.');
  } else {
    assert.equal(inspected.routeReason, 'native_session_unavailable');
    assert.ok(wa2Route.error);
    assert.equal(wa2Route.route.host, 'legacy');
    assert.equal(wa2Route.route.reason, 'native_session_unavailable');
  }
  const game = '/userfs/ONS 中文';
  const opened = JSON.parse(call('open', 'string', ['string', 'string', 'string'],
    [game, '/userfs', '/runtime.otf']));
  assert.equal(opened.error, undefined);
  assert.equal(opened.route.runtime, 'onscripter');
  assert.equal(opened.route.host, 'native');

  let pixel;
  async function expectFrame(rgb) {
    for (const deadline = Date.now() + 15000; Date.now() < deadline;) {
      assert.notEqual(call('tick'), 3, call('error', 'string'));
      const pixels = call('frame');
      if (pixels) {
        assert.equal(call('width'), 640);
        assert.equal(call('height'), 480);
        const center = pixels + call('stride') * 240 + 4 * 320;
        pixel = Array.from(module.HEAPU8.subarray(center, center + 3));
      }
      if (pixel && JSON.stringify(pixel) === JSON.stringify(rgb)) return;
      await delay(16);
    }
    assert.deepEqual(pixel, rgb);
  }

  function enter() {
    for (const type of [5, 6]) {
      call('input', null, Array(9).fill('number'),
           [type, 13, 0, 0, 0, 0, 0, 0, 0]);
    }
  }

  if (operation === 'write') {
    await expectFrame([255, 255, 255]);
    assert.ok(call('pause', 'boolean', ['boolean'], [true]));
    enter();
    await delay(100);
    assert.equal(fs.existsSync(path.join(store, 'ONS 中文/savedata/save1.dat')), false);
    assert.ok(call('pause', 'boolean', ['boolean'], [false]));
    enter();
  }
  await expectFrame([255, 0, 0]);
  assert.ok(fs.statSync(path.join(store, 'ONS 中文/savedata/save1.dat')).size > 0);
  const closedAt = Date.now();
  call('close', null);
  assert.ok(Date.now() - closedAt < 10000, 'Close must interrupt the script delay');
  assert.equal(call('tick'), 0);
  console.log(operation === 'write'
    ? 'WebAssembly ONS published white/red frames and wrote savedata.'
    : 'A fresh WebAssembly instance restored the red frame.');
}

function runFreshInstances() {
  const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'aether-wasm-'));
  try {
    const game = path.join(scratch, 'ONS 中文');
    fs.mkdirSync(game);
    fs.copyFileSync(path.join(root, 'tests/fixtures/onscripter_smoke/interactive/0.txt'),
                    path.join(game, '0.txt'));
    const wa2 = path.join(scratch, 'WA2');
    fs.mkdirSync(wa2);
    fs.writeFileSync(path.join(wa2, 'WA2.exe'), '');
    fs.writeFileSync(path.join(wa2, 'BGM.PAK'), 'LAC\0');
    fs.writeFileSync(path.join(wa2, 'script.pak'), Buffer.concat([Buffer.from('KCAP'), Buffer.alloc(12)]));
    const loader = path.join(scratch, 'aether_runtime.cjs');
    fs.copyFileSync(modulePath, loader);
    fs.copyFileSync(path.join(path.dirname(modulePath), 'aether_runtime.wasm'),
                    path.join(scratch, 'aether_runtime.wasm'));
    for (const step of ['write', 'read']) {
      const result = spawnSync(process.execPath,
        [__filename, loader, variant, scratch, step],
        { stdio: 'inherit', timeout: 45000 });
      if (result.error) throw result.error;
      assert.equal(result.status, 0);
    }
  } finally {
    fs.rmSync(scratch, { recursive: true });
  }
}

if (!modulePath || (variant && !expectWa2)) {
  console.error('Usage: node playback_smoke.cjs /path/to/aether_runtime.js [--wa2]');
  process.exitCode = 2;
} else if (operation) {
  run().then(() => process.exit(0), (error) => {
    console.error(error);
    process.exit(1);
  });
} else {
  runFreshInstances();
}
