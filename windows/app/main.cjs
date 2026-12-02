const { app, BrowserWindow, ipcMain, Tray, Menu, Notification, screen, shell, dialog, powerMonitor } = require('electron');
const { existsSync, mkdirSync, readFileSync, readdirSync, renameSync, unlinkSync, writeFileSync } = require('node:fs');
const { join } = require('node:path');
const { Store, uuid, historyURL } = require('./store.cjs');
const { startBridge } = require('./bridge.cjs');

const appId = 'app.andthen.withpin';
const toastActivator = '{A49B1732-C787-4672-8484-605C4678DA87}';
const windows = process.platform === 'win32';
const icon = join(__dirname, 'pin.png');
const directory = windows && process.env.LOCALAPPDATA ? join(process.env.LOCALAPPDATA, 'WithPin') : join(app.getPath('appData'), 'WithPin Preview');
const backups = join(directory, 'Backups');
const preferences = join(directory, 'preferences.json');
let settings = { pinned: false, allowWithType: false, startup: false, side: 'right' };
let store, panel, tray, stopBridge, timer;
let bridgeError = false;
let lastBackup;
let backupTimer;
let expanded = true, quitting = false, dialogOpen = false;
let route = null;
let displayId;
let surface = 'tasks';
let tabDrag;
let boundsMotion;
const noteWindows = new Map();
const panelWidth = 384;
const tabWidth = 30;
const tabHeight = 96;
const panelHeights = { tasks: 720, notes: 560, 'note-editor': 620, settings: 680 };
let notificationSetup = !windows;
const notifications = new Map();

app.setName('WithPin');
if (windows) {
  app.setAppUserModelId(appId);
  app.setToastActivatorCLSID(toastActivator);
}

function easeOut(t) {
  return 1 - Math.pow(1 - t, 3);
}

function boundsEqual(a, b) {
  return a.x === b.x && a.y === b.y && a.width === b.width && a.height === b.height;
}

function layout(pickDisplay = false, { animate = true } = {}) {
  if (!panel || quitting) return;
  const displays = screen.getAllDisplays();
  const display = (!pickDisplay && displays.find(item => item.id === displayId)) || screen.getDisplayNearestPoint(screen.getCursorScreenPoint());
  displayId = display.id;
  // Electron screen and window bounds use device-independent pixels.
  const area = display.workArea;
  const width = Math.min(expanded ? panelWidth : tabWidth, area.width);
  const height = Math.min(expanded ? panelHeights[surface] : tabHeight, area.height);
  const position = !expanded && Number.isFinite(settings.tabPosition) ? Math.max(0, Math.min(1, settings.tabPosition)) : 0.5;
  const target = { x: settings.side === 'left' ? area.x : area.x + area.width - width,
    y: area.y + Math.round((area.height - height) * position), width, height };
  const current = panel.getBounds();
  if (boundsMotion) clearTimeout(boundsMotion);
  boundsMotion = undefined;
  if (!animate || !panel.isVisible() || boundsEqual(current, target)) {
    panel.setBounds(target);
    return;
  }
  const started = Date.now();
  const duration = 180;
  const tick = () => {
    if (!panel || quitting) return;
    const progress = Math.min(1, (Date.now() - started) / duration);
    const eased = easeOut(progress);
    panel.setBounds({
      x: Math.round(current.x + (target.x - current.x) * eased),
      y: Math.round(current.y + (target.y - current.y) * eased),
      width: Math.round(current.width + (target.width - current.width) * eased),
      height: Math.round(current.height + (target.height - current.height) * eased),
    });
    if (progress < 1) boundsMotion = setTimeout(tick, 16);
    else boundsMotion = undefined;
  };
  boundsMotion = setTimeout(tick, 0);
}

function snapshot() {
  return { ...store.state(), settings, expanded, notificationSetup, bridgeError, route, lastBackup };
}

function isAllowedSender(webContents) {
  if (panel && !panel.isDestroyed() && webContents === panel.webContents) return true;
  for (const win of noteWindows.values()) {
    if (!win.isDestroyed() && webContents === win.webContents) return true;
  }
  return false;
}

function publish() {
  const data = snapshot();
  if (panel && !panel.isDestroyed() && !quitting) panel.webContents.send('pin:state', data);
  for (const win of noteWindows.values()) {
    if (!win.isDestroyed() && !quitting) win.webContents.send('pin:state', data);
  }
}

function openNoteWindow(id) {
  const noteId = String(id || '').trim();
  if (!noteId || quitting) return;
  const existing = noteWindows.get(noteId);
  if (existing && !existing.isDestroyed()) {
    if (existing.isMinimized()) existing.restore();
    existing.show();
    existing.focus();
    return;
  }
  const win = new BrowserWindow({
    title: 'WithPin · 便签',
    width: 680,
    height: 560,
    minWidth: 460,
    minHeight: 380,
    autoHideMenuBar: true,
    backgroundColor: '#f8f7ef',
    icon,
    webPreferences: {
      preload: join(__dirname, 'preload.cjs'),
      sandbox: true,
      contextIsolation: true,
      nodeIntegration: false,
      spellcheck: false,
      backgroundThrottling: false,
    },
  });
  win.setMenuBarVisibility(false);
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  win.webContents.on('will-navigate', event => event.preventDefault());
  noteWindows.set(noteId, win);
  win.on('closed', () => {
    if (noteWindows.get(noteId) === win) noteWindows.delete(noteId);
  });
  win.loadFile(join(__dirname, 'index.html'), { query: { window: 'note', id: noteId } }).catch(error => {
    console.error('WithPin note window:', error);
    win.close();
  });
}

function openPanel(target, pickDisplay = true) {
  if (!panel || quitting) return;
  const wasExpanded = expanded && panel.isVisible();
  expanded = true;
  layout(pickDisplay && !wasExpanded, { animate: !wasExpanded });
  if (target) {
    route = target;
  }
  publish();
  if (target) panel.webContents.send('pin:route', target);
  panel.show();
  panel.focus();
}

function collapse() {
  expanded = false;
  publish();
  layout(false, { animate: true });
  panel.showInactive();
}

function togglePanel() {
  if (expanded && panel.isVisible()) collapse();
  else openPanel();
}

function handleLink(args) {
  const link = args.find(arg => arg === 'withpin://connect' || /^withpin:\/\/task\/[a-f0-9-]{36}$/i.test(arg));
  if (!link) return false;
  if (link === 'withpin://connect') openPanel({ page: 'settings' });
  else {
    const id = link.slice('withpin://task/'.length);
    if (!uuid.test(id)) return false;
    openPanel({ page: 'tasks', taskId: id.toLowerCase() });
  }
  return true;
}

function configureWindows() {
  if (!windows || process.defaultApp) return;
  const shortcut = join(app.getPath('appData'), 'Microsoft', 'Windows', 'Start Menu', 'Programs', 'WithPin.lnk');
  try {
    mkdirSync(join(shortcut, '..'), { recursive: true });
    notificationSetup = shell.writeShortcutLink(shortcut, 'create', { target: process.execPath,
      cwd: join(process.execPath, '..'), description: 'WithPin · 续页', icon: join(__dirname, 'pin.ico'), iconIndex: 0,
      appUserModelId: appId, toastActivatorClsid: toastActivator });
  } catch (error) {
    console.error('WithPin Start Menu shortcut:', error);
  }
  if (!app.setAsDefaultProtocolClient('withpin')) console.error('WithPin could not register its local link.');
}

function snapshotNames() {
  if (!existsSync(backups)) return [];
  return readdirSync(backups).filter(name => /^daily-\d{4}-\d{2}-\d{2}\.withpin$/.test(name)).sort().reverse();
}

function scheduleBackup() {
  if (backupTimer) return;
  backupTimer = setTimeout(() => {
    backupTimer = undefined;
    try {
      const date = new Intl.DateTimeFormat('sv-SE').format(new Date());
      const name = `daily-${date}.withpin`;
      if (lastBackup === date) return;
      mkdirSync(backups, { recursive: true });
      const file = join(backups, name);
      if (!existsSync(file)) store.export(file);
      lastBackup = date;
      for (const old of snapshotNames().slice(7)) unlinkSync(join(backups, old));
      publish();
    } catch (error) { console.error('WithPin automatic backup:', error); }
  }, 1500);
}

function schedule({ maxDelay = Infinity } = {}) {
  clearTimeout(timer);
  const now = Date.now();
  const supported = notificationSetup && Notification.isSupported();
  let next = Infinity;
  for (const task of store.state().tasks) {
    if (task.completed || !task.remind_at) continue;
    const due = Date.parse(task.remind_at);
    if (due > now) {
      const status = supported ? 'scheduled' : 'failed';
      if (task.reminder_status !== status) store.reminder(task.id, status, supported ? undefined : 'Windows 通知不可用。');
      if (supported) next = Math.min(next, due);
    } else if (['scheduled', 'pending'].includes(task.reminder_status)) {
      const show = supported && now - due <= maxDelay;
      store.reminder(task.id, show ? 'not_requested' : 'failed');
      if (show) {
        try { notify(task); } catch (error) { store.reminder(task.id, 'failed', error.message); }
      }
    }
  }
  if (Number.isFinite(next)) timer = setTimeout(() => {
    schedule();
    publish();
  }, Math.min(60000, Math.max(1, next - Date.now())));
}

function notify(task) {
  const version = store.read('task', task.id).reminderVersion || 0;
  const notification = new Notification({
    title: task.title,
    body: task.due_at ? `截止 ${new Date(task.due_at).toLocaleString()}` : 'WithPin · 待办提醒',
    icon,
    actions: windows ? [{ type: 'button', text: '完成' }, { type: 'button', text: '10 分钟后' }, { type: 'button', text: '30 分钟后' }] : undefined,
  });
  notifications.set(task.id, notification);
  const remove = () => { if (notifications.get(task.id) === notification) notifications.delete(task.id); };
  notification.on('click', () => { remove(); openPanel({ page: 'tasks', taskId: task.id }); });
  notification.on('action', (_event, index) => {
    remove();
    try {
      const current = store.read('task', task.id);
      if (current.completedAt != null || (current.reminderVersion || 0) !== version) return;
      if (index === 0) store.complete(task.id, true);
      else store.snooze(task.id, index === 1 ? 10 : 30);
      schedule();
      scheduleBackup();
      publish();
    } catch (error) { publish(); }
  });
  notification.on('close', remove);
  notification.on('failed', () => {
    if (notifications.get(task.id) !== notification) return;
    remove();
    try { store.reminder(task.id, 'failed'); publish(); } catch {}
  });
  notification.show();
}

function closeNotification(id) {
  const notification = notifications.get(id);
  notifications.delete(id);
  notification?.close();
}

function createTask(input, id) {
  const { task, replayed } = store.create(input, id);
  if (!replayed) {
    schedule();
    scheduleBackup();
    publish();
  }
  const current = store.read('task', task.id);
  return { task_id: task.id, reminder_status: current.reminderState };
}

function changeTabPosition(action) {
  if (expanded || !panel.isVisible()) { tabDrag = undefined; return; }
  if (action === 'start') {
    const { y } = screen.getCursorScreenPoint();
    tabDrag = { cursor: y, initial: panel.getBounds().y, moved: false };
  } else if (action === 'move' && tabDrag) {
    const current = panel.getBounds();
    const { workArea } = screen.getDisplayMatching(current);
    const y = tabDrag.initial + screen.getCursorScreenPoint().y - tabDrag.cursor;
    const travel = workArea.height - current.height;
    if (travel <= 0) return;
    settings = { ...settings, tabPosition: Math.max(0, Math.min(1, (y - workArea.y) / travel)) };
    tabDrag.moved = true;
    layout(false, { animate: false });
  } else if (action === 'end' && tabDrag) {
    const { moved } = tabDrag;
    tabDrag = undefined;
    if (moved) saveSettings(settings);
  }
}

function saveSettings(updated) {
  writeFileSync(`${preferences}.tmp`, JSON.stringify(updated));
  renameSync(`${preferences}.tmp`, preferences);
}

function updateSetting(key, value) {
  if (key === 'side' ? !['left', 'right'].includes(value) : !['pinned', 'allowWithType', 'startup'].includes(key) || typeof value !== 'boolean') {
    throw new Error('设置值无效。');
  }
  const updated = { ...settings, [key]: value };
  if (key === 'startup' && windows && !process.defaultApp) app.setLoginItemSettings({ openAtLogin: value, args: ['--background'] });
  saveSettings(updated);
  settings = updated;
  if (key === 'side') layout(false, { animate: true });
  publish();
}

async function backup(restore) {
  dialogOpen = true;
  try {
    const filters = [{ name: 'WithPin 备份', extensions: ['withpin'] }];
    if (!restore) {
      const date = new Date().toISOString().slice(0, 10);
      const { filePath } = await dialog.showSaveDialog(panel, { defaultPath: `WithPin-${date}.withpin`, filters });
      if (filePath) store.export(filePath);
      return filePath ? '备份已导出' : undefined;
    }
    const { filePaths: [file] } = await dialog.showOpenDialog(panel, { filters, properties: ['openFile'] });
    if (!file) return;
    const { response } = await dialog.showMessageBox(panel, { type: 'warning', title: '恢复备份',
      message: '用这份备份替换当前待办和便签？', detail: 'WithPin 会先将当前数据保存在本机。',
      buttons: ['取消', '恢复备份'], defaultId: 0, cancelId: 0 });
    if (response !== 1) return;
    mkdirSync(backups, { recursive: true });
    store.restore(file, join(backups, `before-restore-${Date.now()}.withpin`));
    for (const id of notifications.keys()) closeNotification(id);
    schedule({ maxDelay: 0 });
    publish();
    return '已恢复 · 原数据已另存';
  } finally { dialogOpen = false; }
}

function registerIPC() {
  function handle(name, fn) {
    ipcMain.handle(`pin:${name}`, (event, ...args) => {
      if (!isAllowedSender(event.sender) || !event.senderFrame || event.senderFrame.parent) throw new Error('请求来源无效。');
      return fn(event, ...args);
    });
  }
  handle('read', () => snapshot());
  handle('setting', (_event, key, value) => updateSetting(key, value));
  handle('surface', (event, name) => {
    if (event.sender !== panel?.webContents) return;
    if (!Object.hasOwn(panelHeights, name)) throw new Error('未知界面。');
    if (surface !== name) { surface = name; if (expanded) layout(); }
  });
  handle('handle-drag', (_event, action) => changeTabPosition(action));
  handle('source', (_event, ref) => {
    if (typeof ref !== 'string' || !historyURL.test(ref)) throw new Error('原文地址无效。');
    return shell.openExternal(ref);
  });
  handle('open-note-window', (_event, id) => { openNoteWindow(id); });
  handle('task', (_event, action, data = {}) => {
    if (action === 'create') return createTask(data, data.request_id);
    if (action === 'search') return store.searchTasks(data.query);
    if (action === 'review') return store.review();
    const id = data.id;
    if (action === 'update') store.update(id, data);
    else if (action === 'complete') store.complete(id, data.completed === true);
    else if (action === 'snooze') store.snooze(id, Number(data.minutes));
    else if (action === 'delete') store.remove('task', id);
    else throw new Error('未知待办操作。');
    closeNotification(id);
    schedule();
    scheduleBackup();
    publish();
    return store.state().tasks.find(task => task.id === id);
  });
  handle('note', (_event, action, data = {}) => {
    let note;
    if (action === 'save') note = store.saveNote(data);
    else if (action === 'search') return store.searchNotes(data.query, data.folder_id);
    else if (action === 'delete') store.remove('note', data.id);
    else throw new Error('未知便签操作。');
    scheduleBackup();
    publish();
    return note;
  });
  handle('folder', (_event, action, data = {}) => {
    let result;
    if (action === 'create') result = store.createFolder(data.name);
    else if (action === 'rename') result = store.renameFolder(data.id, data.name);
    else if (action === 'delete') store.removeFolder(data.id);
    else throw new Error('未知文件夹操作。');
    scheduleBackup();
    publish();
    return result;
  });
  handle('command', (event, action, payload) => {
    switch (action) {
      case 'open': return openPanel();
      case 'clearRoute': route = null; return;
      case 'collapse': return collapse();
      case 'hide': expanded = false; panel.hide(); return;
      case 'export': return backup(false);
      case 'restore': return backup(true);
      case 'folder': return shell.openPath(directory).then(error => { if (error) throw new Error(error); });
      case 'open-note-window': return openNoteWindow(payload?.id);
      case 'close-note-window': {
        const win = BrowserWindow.fromWebContents(event.sender);
        if (win && win !== panel && !win.isDestroyed()) win.close();
        return;
      }
      case 'reveal-tasks': return openPanel({ page: 'tasks', ...(payload || {}) });
      case 'quit': app.quit(); return;
      default: throw new Error('未知操作。');
    }
  });
}

if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  let launchArgs = process.argv;
  app.on('second-instance', (_event, args) => {
    if (!panel) launchArgs = args;
    else if (!handleLink(args)) openPanel();
  });
  app.whenReady().then(() => {
    mkdirSync(directory, { recursive: true });
    if (existsSync(preferences)) {
      try { settings = { ...settings, ...JSON.parse(readFileSync(preferences, 'utf8')) }; }
      catch (error) { console.error('WithPin preferences:', error); }
    }
    store = new Store(join(directory, 'WithPin.sqlite'));
    lastBackup = snapshotNames()[0]?.slice(6, 16);
    configureWindows();
    const background = launchArgs.includes('--background');
    expanded = !background;
    panel = new BrowserWindow({ title: 'WithPin · 续页', width: panelWidth, height: panelHeights.tasks, show: false,
      frame: false, transparent: true, resizable: false, hasShadow: false, alwaysOnTop: true,
      skipTaskbar: true, icon, webPreferences: { preload: join(__dirname, 'preload.cjs'), sandbox: true,
        contextIsolation: true, nodeIntegration: false, spellcheck: false, backgroundThrottling: false } });
    panel.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
    panel.webContents.on('will-navigate', event => event.preventDefault());
    panel.on('blur', () => {
      if (!quitting && expanded && !settings.pinned && !dialogOpen && panel.isVisible()) collapse();
    });
    panel.on('close', event => {
      if (!quitting) { event.preventDefault(); expanded = false; panel.hide(); }
    });
    tray = new Tray(icon);
    tray.setToolTip('WithPin · 续页');
    tray.on('click', togglePanel);
    tray.setContextMenu(Menu.buildFromTemplate([
      { label: '打开 WithPin', click: () => openPanel() },
      { label: '设置', click: () => openPanel({ page: 'settings' }) },
      { type: 'separator' }, { label: '退出 WithPin', click: () => app.quit() },
    ]));
    registerIPC();
    if (windows) stopBridge = startBridge(directory, {
      allowed: () => settings.allowWithType,
      disconnect: () => updateSetting('allowWithType', false),
      create: input => createTask({ ...input, notes: '' }, input.request_id),
      onError: error => { bridgeError = true; console.error('WithPin bridge:', error); publish(); },
    });
    screen.on('display-metrics-changed', () => layout(false, { animate: false }));
    screen.on('display-removed', () => layout(false, { animate: false }));
    powerMonitor.on('resume', () => { schedule({ maxDelay: 5 * 60 * 1000 }); publish(); });
    panel.once('ready-to-show', () => {
      layout();
      if (!handleLink(launchArgs)) {
        if (background) panel.showInactive();
        else openPanel();
      }
    });
    panel.loadFile(join(__dirname, 'index.html')).catch(error => {
      dialog.showErrorBox('WithPin 无法加载侧栏', error.message);
      app.quit();
    });
    schedule({ maxDelay: 5 * 60 * 1000 });
  }).catch(error => {
    dialog.showErrorBox('WithPin 无法启动', error.message);
    app.quit();
  });
  app.on('before-quit', () => {
    quitting = true;
    clearTimeout(timer);
    clearTimeout(backupTimer);
    for (const win of noteWindows.values()) {
      if (!win.isDestroyed()) win.destroy();
    }
    noteWindows.clear();
    stopBridge?.();
    store?.close();
  });
}
