'use strict';

/*
 * GBA Tileset Studio — Electron preload.
 *
 * Exposes a tiny, read-only metadata bridge (contextIsolation ON,
 * nodeIntegration OFF, sandbox ON). The web app runs unchanged — it simply
 * detects `window.gbaDesktop` and can show a "Desktop" badge.
 */

const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('gbaDesktop', {
  isDesktop: true,
  getInfo: () => ipcRenderer.invoke('gba-desktop:getInfo'),
});
