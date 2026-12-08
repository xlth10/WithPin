const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { test } = require('node:test');
const { runInNewContext } = require('node:vm');
const { computePanelBounds, computeEdgeBounds } = require('../app/window-layout.cjs');

const appPath = join(__dirname, '..', 'app');
const source = readFileSync(join(appPath, 'main.cjs'), 'utf8');
const displays = [
  { id: 1, label: 'Primary', size: { width: 1920, height: 1080 }, scaleFactor: 1,
    bounds: { x: 0, y: 0, width: 1920, height: 1080 }, workArea: { x: 0, y: 0, width: 1920, height: 1040 } },
  { id: 2, label: 'Secondary', size: { width: 1536, height: 864 }, scaleFactor: 1.25,
    bounds: { x: -1536, y: 0, width: 1536, height: 864 }, workArea: { x: -1536, y: 0, width: 1536, height: 832 } },
];
const flush = () => new Promise(resolve => setImmediate(resolve));

async function launch(savedSettings = {}) {
  const windows = [];
  const handlers = new Map();
  const app = Object.assign(new EventEmitter(), {
    setName() {}, setAppUserModelId() {}, setToastActivatorCLSID() {}, getPath: () => 'preview',
    requestSingleInstanceLock: () => true, whenReady: () => Promise.resolve(),
  });
  let connected = displays, cursor = displays[1], tick, collapse, saved;
  const pending = [];
  const screen = Object.assign(new EventEmitter(), {
    getAllDisplays: () => connected, getPrimaryDisplay: () => displays[0],
    getCursorScreenPoint: () => ({ x: cursor.bounds.x, y: cursor.bounds.y }),
    getDisplayNearestPoint: () => cursor,
  });
  class Window extends EventEmitter {
    constructor({ x, y, width, height, show = true }) {
      super();
      this.bounds = { x, y, width, height };
      this.visible = show;
      this.raised = 0;
      this.webContents = Object.assign(new EventEmitter(), { send() {}, setWindowOpenHandler() {} });
      windows.push(this);
    }
    getBounds() { return this.bounds; }
    setBounds(bounds) { this.bounds = bounds; }
    getNativeWindowHandle() { return this; }
    isDestroyed() { return false; }
    isMinimized() { return false; }
    isVisible() { return this.visible; }
    showInactive() { this.visible = true; }
    show() { this.visible = true; }
    hide() { this.visible = false; }
    moveTop() { this.raised++; }
    setAlwaysOnTop() {}
    setVisibleOnAllWorkspaces() {}
    setMenuBarVisibility() {}
    focus() {}
    loadFile() { return Promise.resolve(); }
  }
  const electron = {
    app, screen, BrowserWindow: Window, powerMonitor: new EventEmitter(),
    ipcMain: { handle: (name, fn) => handlers.set(name, fn) },
    Tray: class extends EventEmitter { setToolTip() {} setContextMenu() {} },
    Menu: { buildFromTemplate() {} }, Notification: { isSupported: () => false },
    dialog: { showErrorBox: (_title, error) => { throw new Error(error); } },
  };
  const stubs = {
    electron,
    'node:fs': {
      existsSync: file => file.endsWith('preferences.json'), mkdirSync() {}, renameSync() {},
      readFileSync: () => JSON.stringify(savedSettings), writeFileSync: (_path, value) => { saved = JSON.parse(value); },
    },
    './store.cjs': { Store: class { state() { return { tasks: [] }; } } },
    './bridge.cjs': { startBridge() {} },
    './fullscreen-probe.cjs': { createFullscreenProbe: () => ({
      check: edge => new Promise(resolve => pending.push({ resolve, bounds: edge.getBounds() })),
    }) },
  };
  runInNewContext(source, {
    console, __dirname: appPath,
    require: id => stubs[id] ?? require(id.startsWith('./') ? join(appPath, id) : id),
    process: { platform: 'win32', argv: ['WithPin.exe', '--background'], defaultApp: true, env: {} },
    setInterval: fn => { tick = fn; }, clearInterval() {},
    setTimeout: fn => { collapse = fn; return 1; }, clearTimeout() {},
  });
  await flush();
  const [panel, edge] = windows;
  const send = (name, ...args) => handlers.get(`pin:${name}`)({ sender: panel.webContents, senderFrame: {} }, ...args);
  return {
    panel, edge, send, tick, pending,
    ready: () => panel.emit('ready-to-show'),
    changeCursor: display => { cursor = display; }, getSaved: () => saved,
    setConnected: (next, event) => { connected = next; screen.emit(event); },
    finishCollapse: () => collapse(),
    answer: async fullscreen => { pending.shift().resolve(fullscreen); await flush(); },
    openNote: () => { send('open-note-window', 'note'); return windows.at(-1); },
  };
}

test('display selection uses cursor at startup and retains a fixed display through unplug/reconnect', async () => {
  const app = await launch();
  assert.deepEqual(app.panel.getBounds(), computePanelBounds(displays[1].workArea));
  assert.deepEqual(app.edge.getBounds(), computeEdgeBounds(displays[1].workArea));
  assert.equal(app.send('read').displays[1].width, 1920);
  app.send('setting', 'display', 2);
  assert.deepEqual([app.getSaved().displayMode, app.getSaved().displayId], ['fixed', 2]);
  app.changeCursor(displays[0]);
  app.setConnected([displays[0]], 'display-removed');
  assert.deepEqual(app.edge.getBounds(), computeEdgeBounds(displays[0].workArea));
  app.setConnected(displays, 'display-added');
  assert.deepEqual(app.edge.getBounds(), computeEdgeBounds(displays[1].workArea));
  assert.equal(app.send('read').settings.displayId, 2);
  assert.throws(() => app.send('setting', 'display', 42), /未连接/);
  app.send('setting', 'display', null);
  assert.deepEqual([app.getSaved().displayMode, app.getSaved().displayId], ['follow', null]);
  assert.deepEqual(app.edge.getBounds(), computeEdgeBounds(displays[0].workArea));
  const reopened = await launch({ displayMode: 'fixed', displayId: 1 });
  assert.deepEqual(reopened.panel.getBounds(), computePanelBounds(displays[0].workArea));
});

test('fullscreen only hides the collapsed edge and stale results cannot affect another display', async () => {
  const app = await launch();
  app.ready();
  await app.answer(false);
  assert.equal(app.edge.visible, true);
  app.tick();
  await app.answer(true);
  assert.equal(app.edge.visible, false);
  assert.equal(app.edge.raised, 1);
  app.tick();
  app.changeCursor(displays[0]);
  app.tick();
  await app.answer(true);
  assert.equal(app.edge.visible, false);
  app.tick();
  assert.deepEqual(app.pending[0].bounds, computeEdgeBounds(displays[0].workArea));
  await app.answer(false);
  assert.equal(app.edge.visible, true);
  app.tick();
  app.send('command', 'open');
  await app.answer(true);
  assert.equal(app.panel.visible, true);
  app.send('command', 'collapse');
  app.finishCollapse();
  await app.answer(false);
  app.tick();
  const note = app.openNote();
  await app.answer(true);
  assert.equal(note.visible, true);
  assert.equal(app.edge.visible, true);
  note.hide();
  note.emit('closed');
  await app.answer(true);
  assert.equal(app.edge.visible, false);
  app.send('command', 'hide');
  app.tick();
  assert.equal(app.pending.length, 0);
  assert.equal(app.edge.visible, false);
});
