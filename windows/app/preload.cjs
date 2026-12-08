const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('withpin', {
  read: () => ipcRenderer.invoke('pin:read'),
  task: (action, data) => ipcRenderer.invoke('pin:task', action, data),
  note: (action, data) => ipcRenderer.invoke('pin:note', action, data),
  folder: (action, data) => ipcRenderer.invoke('pin:folder', action, data),
  setting: (key, value) => ipcRenderer.invoke('pin:setting', key, value),
  setDisplay: (id) => ipcRenderer.invoke('pin:setting', 'display', id),
  surface: (name) => ipcRenderer.invoke('pin:surface', name),
  handleDrag: (action) => ipcRenderer.invoke('pin:handle-drag', action),
  command: (action, data) => ipcRenderer.invoke('pin:command', action, data),
  openNoteWindow: (id) => ipcRenderer.invoke('pin:open-note-window', id),
  source: (ref) => ipcRenderer.invoke('pin:source', ref),
  onState: listener => ipcRenderer.on('pin:state', (_event, state) => listener(state)),
  onRoute: listener => ipcRenderer.on('pin:route', (_event, route) => listener(route)),
  onPanelMotion: listener => ipcRenderer.on('pin:panel-motion', (_event, phase) => listener(phase)),
});
