const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { setTimeout: delay } = require('node:timers/promises');

const [modulePath, fixturePath, mode = 'on', store, phase] = process.argv.slice(2);
const root = path.resolve(__dirname, '../../../..');
const folder = 'Minori 中文';

async function playback() {
  const module = await require(path.resolve(modulePath))({
    preRun: [(instance) => { instance.ENV.SDL_AUDIODRIVER = 'dummy'; }],
  });
  module.FS.mkdir('/userfs');
  module.FS.mount(module.NODEFS, { root: store }, '/userfs');
  module.FS.writeFile('/runtime.otf', fs.readFileSync(path.join(
    root, 'apps/godot_app/assets/fonts/aetherkiri-runtime-cjk.otf',
  )));
  const call = (name, type = 'number', args = [], values = []) =>
    module.ccall('aether_web_' + name, type, args, values);
  const read = (name, args = [], values = []) => JSON.parse(call(name, 'string', args, values));
  const providers = read('providers');
  assert.ok(providers.includes('onscripter'));
  assert.equal(providers.includes('minori'), mode === 'on');

  const game = '/userfs/' + folder;
  const inspection = read('inspect', ['string'], [game]);
  const runtime = mode === 'on' ? 'minori' : 'kirikiri';
  assert.equal(inspection.runtime, runtime);
  assert.equal(inspection.canPlay, mode === 'on');
  const opened = read('open', ['string', 'string', 'string'], [game, '/userfs', '/runtime.otf']);
  assert.equal(opened.route.runtime, runtime);
  if (mode === 'off') {
    assert.equal(opened.route.host, 'legacy');
    assert.equal(inspection.routeReason, 'native_session_unavailable');
    assert.equal(opened.route.reason, 'native_session_unavailable');
    assert.ok(opened.error);
    console.log('The default WebAssembly build retains its legacy KiriKiri fallback for the PAZ fixture.');
    return;
  }
  assert.equal(opened.route.host, 'native');
  assert.equal(opened.error, undefined);

  let frame;
  let overlay;
  let prompt;
  async function until(predicate, message) {
    const end = Date.now() + 15000;
    do {
      const state = call('tick');
      assert.ok(state === 1 || state === 2, call('error', 'string'));
      const address = call('frame');
      if (address) {
        const width = call('width');
        const height = call('height');
        const center = address + (height >> 1) * call('stride') + 4 * (width >> 1);
        frame = { width, height, rgb: [...module.HEAPU8.subarray(center, center + 3)] };
      }
      const request = read('poll_request');
      if (request?.operation === 'runtime_overlay') overlay = JSON.parse(request.argument);
      else if (request) prompt = request;
      if (predicate()) return;
      await delay(17);
    } while (Date.now() < end);
    assert.fail(message);
  }
  const size = (width, height) => frame?.width === width && frame.height === height;
  const label = (text) => overlay?.labels.some((label) => label.text === text);
  const click = (x, y) => {
    for (const type of [1, 3]) {
      call('input', null, Array(9).fill('number'), [type, 0, 0, x, y, 0, 0, 0, 0]);
    }
  };
  const respond = (operation, answer) => {
    assert.equal(prompt?.operation, operation);
    assert.ok(call('submit_response', 'boolean', ['string', 'string'], [operation, answer]));
    prompt = undefined;
  };
  const slot = path.join(store, folder, 'savedata/minori/save/slot-01.sav');

  await until(() => size(1280, 720), 'Minori title frame');
  assert.deepEqual(frame.rgb, [35, 62, 86]);
  if (phase === 'write') {
    click(1100, 48);
    if (JSON.parse(fs.readFileSync(fixturePath, 'utf8')).AETHER_EXPECT_MINORI_MOVIE === 'true') {
      await until(() => size(160, 120), 'Minori decoded the original AVI');
      assert.ok(frame.rgb.every((value, index) => Math.abs(value - [66, 183, 133][index]) < 8));
      click(80, 60);
    }
    await until(() => label('テストです') && Boolean(overlay?.sprite), 'Minori dialogue and sprite');
    assert.ok(module.FS.readFile(overlay.sprite.path).length > 0);
    click(640, 350);
    await until(() => prompt?.operation === 'minori_select', 'Minori branch options');
    assert.deepEqual(JSON.parse(prompt.argument).options, ['港', '山']);
    respond('minori_select', 'index=1');
    await until(() => label('山に着いた'), 'selected branch');
    click(1230, 665);
    await until(() => size(1280, 720), 'Minori game menu');
    click(1136, 652);
    await until(() => frame?.rgb.join(',') === '228,216,220', 'Minori save slots');
    click(130, 110);
    await until(() => prompt?.operation === 'text_input', 'Minori save name prompt');
    respond('text_input', 'result=cancel');
    assert.equal(fs.existsSync(slot), false);
    click(130, 110);
    await until(() => prompt?.operation === 'text_input', 'Minori save name prompt reopens');
    respond('text_input', 'result=ok\t回憶');
    await until(() => fs.existsSync(slot), 'Minori saved slot 1');
    assert.ok(fs.statSync(slot).size > 0);
  } else {
    click(1100, 96);
    await until(() => label('Slot 1\n回憶'), 'a new Wasm process reads the UTF-8 save name');
    click(130, 110);
    await until(() => label('山に着いた'), 'cold Minori save resumes the chosen branch');
    click(640, 350);
    await until(() => label('帰り道'), 'the restored script advances');
  }
  call('close', null);
  assert.equal(call('tick'), 0);
  console.log(phase === 'write'
    ? 'WebAssembly Minori rendered, chose a branch, cancelled a name and saved 回憶.'
    : 'A new WebAssembly process restored 回憶 and continued the saved branch.');
}

function freshInstances() {
  const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'aether-minori-wasm-'));
  try {
    const game = path.join(scratch, folder);
    const fixture = JSON.parse(fs.readFileSync(fixturePath, 'utf8'));
    fs.mkdirSync(game);
    fs.writeFileSync(path.join(game, 'sppl1.exe'), '');
    fs.writeFileSync(path.join(game, 'sys.paz'), Buffer.from(fixture.AETHER_MINORI_SYS_PAZ, 'base64'));
    fs.writeFileSync(path.join(game, 'scr.paz'), Buffer.from(fixture.AETHER_MINORI_SCR_PAZ, 'base64'));
    const loader = path.join(scratch, 'aether_runtime.cjs');
    fs.copyFileSync(modulePath, loader);
    fs.copyFileSync(path.join(path.dirname(modulePath), 'aether_runtime.wasm'),
                    path.join(scratch, 'aether_runtime.wasm'));
    for (const step of mode === 'off' ? ['off'] : ['write', 'read']) {
      const child = spawnSync(process.execPath, [__filename, loader, fixturePath, mode, scratch, step],
                              { stdio: 'inherit', timeout: 90000 });
      if (child.error) throw child.error;
      assert.equal(child.status, 0);
    }
  } finally {
    fs.rmSync(scratch, { recursive: true });
  }
}

if (!modulePath || !fixturePath || !['on', 'off'].includes(mode)) {
  console.error('Usage: node minori_smoke.cjs /path/to/aether_runtime.js /path/to/fixture.json [on|off]');
  process.exitCode = 2;
} else if (phase) {
  playback().then(() => process.exit(0), (error) => {
    console.error(error);
    process.exit(1);
  });
} else {
  freshInstances();
}
