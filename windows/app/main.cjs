const { app, BrowserWindow, ipcMain, Tray, Menu, Notification, screen, shell, dialog, powerMonitor } = require('electron');
const { existsSync, mkdirSync, readFileSync, readdirSync, renameSync, unlinkSync, writeFileSync } = require('node:fs');
const { join } = require('node:path');
const { Store, uuid, historyURL } = require('./store.cjs');
const { startBridge } = require('./bridge.cjs');
const { computePanelBounds, computeEdgeBounds, EDGE_MARGIN_Y } = require('./window-layout.cjs');
const { createFullscreenProbe } = require('./fullscreen-probe.cjs');

const appId = 'app.andthen.withpin';
const toastActivator = '{A49B1732-C787-4672-8484-605C4678DA87}';
const windows = process.platform === 'win32';
const icon = join(__dirname, 'pin.png');
const directory = windows && process.env.LOCALAPPDATA ? join(process.env.LOCALAPPDATA, 'WithPin') : join(app.getPath('appData'), 'WithPin Preview');
const backups = join(directory, 'Backups');
const preferences = join(directory, 'preferences.json');
let settings = { pinned: false, allowWithType: false, startup: false, side: 'right', displayMode: 'follow', displayId: null };
let store, panel, edgeWindow, tray, stopBridge, timer;
let bridgeError = false;
let lastBackup;
let backupTimer;
let expanded = true, quitting = false, dialogOpen = false;
let route = null;
let tabDrag;
let hideTimer;
let edgeZTimer;
let edgeEnabled = false, hiddenForFullscreen = false, checkingFullscreen = false;
let dockedDisplayId, edgeRevision = 0;
const fullscreenProbe = windows ? createFullscreenProbe() : null;
let shownAt = 0;
const noteWindows = new Map();
const VALID_SURFACES = new Set(['tasks', 'notes', 'note-editor', 'settings']);
let notificationSetup = !windows;
const notifications = new Map();

app.setName('WithPin');
if (windows) {
  app.setAppUserModelId(appId);
  app.setToastActivatorCLSID(toastActivator);
}

function activeDisplay() {
  if (settings.displayMode === 'fixed') {
    return screen.getAllDisplays().find(display => display.id === settings.displayId) ?? screen.getPrimaryDisplay();
  }
  return screen.getDisplayNearestPoint(screen.getCursorScreenPoint());
}

function availableDisplays() {
  const primaryId = screen.getPrimaryDisplay().id;
  return screen.getAllDisplays().map(({ id, label, bounds, size, scaleFactor }, index) => ({
    id, label: label || `显示器 ${index + 1}`, bounds, primary: id === primaryId,
    width: Math.round(size.width * scaleFactor), height: Math.round(size.height * scaleFactor),
  }));
}

function setBoundsIfChanged(win, bounds) {
  const current = win.getBounds();
  if (Object.keys(bounds).some(key => current[key] !== bounds[key])) win.setBounds(bounds);
}

function positionWindows(display = activeDisplay()) {
  if (quitting) return;
  const { id, workArea: area } = display;
  if (dockedDisplayId !== id) {
    dockedDisplayId = id;
    edgeRevision++;
    if (fullscreenProbe && edgeWindow && !edgeWindow.isDestroyed() && edgeWindow.isVisible() && !hasOpenNote()) edgeWindow.hide();
  }
  if (panel && !panel.isDestroyed()) {
    setBoundsIfChanged(panel, computePanelBounds(area, settings.side));
  }
  if (edgeWindow && !edgeWindow.isDestroyed()) {
    setBoundsIfChanged(edgeWindow, computeEdgeBounds(area, settings.side, settings.tabPosition));
  }
}

function raiseEdgeWindow() {
  if (hiddenForFullscreen || !edgeWindow.isVisible()) return;
  edgeWindow.setAlwaysOnTop(true, 'screen-saver', 1);
  edgeWindow.moveTop();
}

function hasOpenNote() {
  return Array.from(noteWindows.values()).some(win => !win.isDestroyed() && win.isVisible() && !win.isMinimized());
}

function canShowEdge() {
  return edgeEnabled && !quitting && !expanded && !hideTimer && edgeWindow && !edgeWindow.isDestroyed();
}

async function refreshEdge() {
  if (!canShowEdge() || tabDrag) return;
  const display = activeDisplay();
  if (dockedDisplayId !== display.id) positionWindows(display);
  if (hasOpenNote()) {
    if (!hiddenForFullscreen && !edgeWindow.isVisible()) edgeWindow.showInactive();
    return;
  }
  if (checkingFullscreen) return;
  const revision = edgeRevision;
  checkingFullscreen = true;
  let fullscreen = false;
  try {
    if (fullscreenProbe) fullscreen = await fullscreenProbe.check(edgeWindow.getNativeWindowHandle());
  } catch (error) {
    console.warn('WithPin fullscreen check:', error.message);
  } finally {
    checkingFullscreen = false;
  }
  if (revision !== edgeRevision || !canShowEdge() || hasOpenNote() || tabDrag) return;
  hiddenForFullscreen = fullscreen;
  if (hiddenForFullscreen) {
    if (edgeWindow.isVisible()) edgeWindow.hide();
  } else {
    if (!edgeWindow.isVisible()) edgeWindow.showInactive();
    raiseEdgeWindow();
  }
}

function snapshot() {
  return { ...store.state(), settings, displays: availableDisplays(), expanded, notificationSetup, bridgeError, route, lastBackup };
}

function isAllowedSender(webContents) {
  if (panel && !panel.isDestroyed() && webContents === panel.webContents) return true;
  if (edgeWindow && !edgeWindow.isDestroyed() && webContents === edgeWindow.webContents) return true;
  for (const win of noteWindows.values()) {
    if (!win.isDestroyed() && webContents === win.webContents) return true;
  }
  return false;
}

function publish() {
  const data = snapshot();
  if (panel && !panel.isDestroyed() && !quitting) panel.webContents.send('pin:state', data);
  if (edgeWindow && !edgeWindow.isDestroyed() && !quitting) edgeWindow.webContents.send('pin:state', data);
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
    refreshEdge();
  });
  win.loadFile(join(__dirname, 'index.html'), { query: { window: 'note', id: noteId } }).catch(error => {
    console.error('WithPin note window:', error);
    win.close();
  });
}

function openPanel(target) {
  if (!panel || quitting) return;
  if (hideTimer) { clearTimeout(hideTimer); hideTimer = undefined; }
  const wasExpanded = expanded && panel.isVisible();
  edgeEnabled = true;
  edgeRevision++;
  tabDrag = undefined;
  expanded = true;
  shownAt = Date.now();
  if (edgeWindow && !edgeWindow.isDestroyed()) edgeWindow.hide();
  if (!wasExpanded) positionWindows();
  if (target) {
    route = target;
  }
  publish();
  if (target) panel.webContents.send('pin:route', target);
  if (!wasExpanded) panel.webContents.send('pin:panel-motion', 'enter');
  panel.setAlwaysOnTop(true, 'pop-up-menu', 1);
  panel.show();
  panel.focus();
}

function collapse() {
  if (!panel || quitting || !expanded) return;
  expanded = false;
  if (hideTimer) clearTimeout(hideTimer);
  publish();
  if (!panel.isDestroyed()) panel.webContents.send('pin:panel-motion', 'leave');
  hideTimer = setTimeout(() => {
    hideTimer = undefined;
    if (expanded || quitting || !panel || panel.isDestroyed()) return;
    panel.hide();
    refreshEdge();
  }, 155);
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
  if (expanded || !edgeWindow || edgeWindow.isDestroyed() || !edgeWindow.isVisible()) { tabDrag = undefined; return; }
  if (action === 'start') {
    const { y } = screen.getCursorScreenPoint();
    tabDrag = { cursor: y, initial: edgeWindow.getBounds().y, moved: false };
  } else if (action === 'move' && tabDrag) {
    const current = edgeWindow.getBounds();
    const { workArea } = screen.getDisplayMatching(current);
    const minY = workArea.y + EDGE_MARGIN_Y;
    const travel = workArea.height - current.height - EDGE_MARGIN_Y * 2;
    if (travel <= 0) return;
    const y = tabDrag.initial + screen.getCursorScreenPoint().y - tabDrag.cursor;
    settings = { ...settings, tabPosition: Math.max(0.06, Math.min(0.94, (y - minY) / travel)) };
    tabDrag.moved = true;
    const next = computeEdgeBounds(workArea, settings.side, settings.tabPosition);
    edgeWindow.setPosition(next.x, next.y);
  } else if (action === 'end' && tabDrag) {
    const { moved } = tabDrag;
    tabDrag = undefined;
    if (moved) saveSettings(settings);
    refreshEdge();
  }
}

function saveSettings(updated) {
  writeFileSync(`${preferences}.tmp`, JSON.stringify(updated));
  renameSync(`${preferences}.tmp`, preferences);
}

function updateSetting(key, value) {
  let updated;
  if (key === 'display') {
    if (value !== null && (!Number.isSafeInteger(value) || !screen.getAllDisplays().some(display => display.id === value))) {
      throw new Error('所选显示器未连接。');
    }
    updated = { ...settings, displayMode: value === null ? 'follow' : 'fixed', displayId: value };
  } else if (key === 'side' ? ['left', 'right'].includes(value) : ['pinned', 'allowWithType', 'startup'].includes(key) && typeof value === 'boolean') {
    updated = { ...settings, [key]: value };
  } else {
    throw new Error('设置值无效。');
  }
  if (key === 'startup' && windows && !process.defaultApp) app.setLoginItemSettings({ openAtLogin: value, args: ['--background'] });
  saveSettings(updated);
  settings = updated;
  if (key === 'side' || key === 'display') refreshDisplayLayout();
  else publish();
}

function refreshDisplayLayout() {
  edgeRevision++;
  tabDrag = undefined;
  positionWindows();
  refreshEdge();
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
  handle('surface', (_event, name) => {
    if (!VALID_SURFACES.has(name)) throw new Error('未知界面。');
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
      case 'hide':
        if (hideTimer) { clearTimeout(hideTimer); hideTimer = undefined; }
        edgeEnabled = false;
        edgeRevision++;
        tabDrag = undefined;
        expanded = false;
        if (panel && !panel.isDestroyed()) panel.hide();
        if (edgeWindow && !edgeWindow.isDestroyed()) edgeWindow.hide();
        return;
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
    if (settings.displayMode !== 'fixed' || !Number.isSafeInteger(settings.displayId)) {
      settings = { ...settings, displayMode: 'follow', displayId: null };
    }
    store = new Store(join(directory, 'WithPin.sqlite'));
    lastBackup = snapshotNames()[0]?.slice(6, 16);
    configureWindows();
    const background = launchArgs.includes('--background');
    expanded = !background;
    const initialDisplay = activeDisplay();
    dockedDisplayId = initialDisplay.id;
    const initialPanel = computePanelBounds(initialDisplay.workArea, settings.side);
    const initialEdge = computeEdgeBounds(initialDisplay.workArea, settings.side, settings.tabPosition);
    const sharedPrefs = {
      preload: join(__dirname, 'preload.cjs'),
      sandbox: true,
      contextIsolation: true,
      nodeIntegration: false,
      spellcheck: false,
      backgroundThrottling: false,
    };

    panel = new BrowserWindow({
      title: 'WithPin · 续页',
      x: initialPanel.x, y: initialPanel.y, width: initialPanel.width, height: initialPanel.height,
      show: false, frame: false, transparent: true, resizable: false, hasShadow: false,
      alwaysOnTop: true, skipTaskbar: true, icon, webPreferences: sharedPrefs,
    });
    panel.setAlwaysOnTop(true, 'pop-up-menu', 1);
    panel.setVisibleOnAllWorkspaces(true, { visibleOnFullScreen: true });
    panel.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
    panel.webContents.on('will-navigate', event => event.preventDefault());
    panel.on('blur', () => {
      if (!quitting && expanded && !settings.pinned && !dialogOpen && panel.isVisible() && Date.now() - shownAt > 280) collapse();
    });
    panel.on('close', event => {
      if (!quitting) { event.preventDefault(); collapse(); }
    });

    edgeWindow = new BrowserWindow({
      title: 'WithPin · 贴边手柄',
      ...initialEdge,
      show: false, frame: false, transparent: true, resizable: false, hasShadow: false,
      focusable: false, alwaysOnTop: true, skipTaskbar: true, icon, webPreferences: sharedPrefs,
    });
    edgeWindow.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
    edgeWindow.webContents.on('will-navigate', event => event.preventDefault());
    edgeWindow.on('close', event => {
      if (!quitting) { event.preventDefault(); edgeEnabled = false; edgeWindow.hide(); }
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
    screen.on('display-metrics-changed', refreshDisplayLayout);
    screen.on('display-removed', refreshDisplayLayout);
    screen.on('display-added', refreshDisplayLayout);
    powerMonitor.on('resume', () => { schedule({ maxDelay: 5 * 60 * 1000 }); publish(); refreshEdge(); });
    edgeZTimer = setInterval(refreshEdge, 900);
    edgeWindow.loadFile(join(__dirname, 'index.html'), { query: { window: 'edge' } }).catch(error => {
      console.error('WithPin edge window:', error);
    });
    panel.once('ready-to-show', () => {
      if (edgeEnabled) return; // The tray or a second instance may have opened the panel already.
      if (!handleLink(launchArgs)) {
        if (background) {
          expanded = false;
          edgeEnabled = true;
          refreshEdge();
        } else {
          openPanel();
        }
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
    clearTimeout(hideTimer);
    clearInterval(edgeZTimer);
    fullscreenProbe?.stop();
    for (const win of noteWindows.values()) {
      if (!win.isDestroyed()) win.destroy();
    }
    noteWindows.clear();
    if (edgeWindow && !edgeWindow.isDestroyed()) edgeWindow.destroy();
    stopBridge?.();
    store?.close();
  });
}
