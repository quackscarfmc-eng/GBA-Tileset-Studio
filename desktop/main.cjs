'use strict';

/*
 * GBA Tileset Studio — Electron main process.
 *
 * Architecture: the Next.js app keeps running as a local standalone HTTP
 * server (production) and the Electron window is a controlled browser
 * pointing at 127.0.0.1. This keeps the entire web feature set (canvas
 * rendering, JSZip, Web Worker, localStorage persistence) working unchanged
 * while giving the app a native window, menu, icon and taskbar identity.
 *
 * Modes:
 *   - Production (packaged or unpackaged): spawns the bundled standalone
 *     server on a free port starting at 4123, health-checks it, then opens.
 *   - Dev (--dev flag or GBA_DESKTOP_DEV=1): attaches to the running Next
 *     dev server (default http://localhost:3000) instead of spawning — used
 *     for development and for the automated smoke tests in this sandbox.
 *
 * Test hooks (used by scripts + CI, inert in normal use):
 *   - GBA_DESKTOP_SMOKE_OUT=<png path>: after the page renders, capture a
 *     screenshot, write it, print SMOKE_OK and exit 0 (non-zero on failure).
 *   - GBA_DESKTOP_SMOKE_WAIT=<ms>: settle time before the capture (default 2500).
 *
 * The user-visible HTTP server only binds 127.0.0.1 (never exposed to the
 * network), and navigation away from localhost is routed to the system
 * browser instead of hijacking the app window.
 */

const { app, BrowserWindow, Menu, dialog, shell, ipcMain } = require('electron');
const path = require('node:path');
const fs = require('node:fs');
const { pickPort, startServer, stopServer, resolveStandaloneServer } = require('./server-manager.cjs');

// Boot timeline: every startup milestone is logged against this stamp so a
// "the AppImage takes forever to open" report can be triaged from the log
// alone (see docs/DESKTOP.md → Troubleshooting).
const T0 = Date.now();

// Inline boot splash — shown the instant the window exists, replaced by the
// studio UI once the local server is healthy. Without it the user stares at
// nothing for the whole server boot; with it the window is responsive in a
// fraction of a second. Styled to match the studio's dark background so the
// handover is seamless (also the window backgroundColor).
const SPLASH_URL =
  'data:text/html;charset=utf-8,' +
  encodeURIComponent(
    `<!doctype html><html><head><meta charset="utf-8"><style>
html,body{margin:0;height:100%;background:#09090b;color:#fafafa;
 font-family:system-ui,-apple-system,'Segoe UI',sans-serif;
 display:grid;place-items:center;overflow:hidden}
main{text-align:center;user-select:none}
.spin{width:34px;height:34px;margin:0 auto 18px;border-radius:50%;
 border:3px solid #27272a;border-top-color:#e4e4e7;
 animation:s .9s linear infinite}
h1{font-size:17px;font-weight:600;margin:0 0 7px;letter-spacing:.2px}
p{font-size:12px;color:#a1a1aa;margin:0}
@keyframes s{to{transform:rotate(360deg)}}
</style></head><body><main><div class="spin"></div>
<h1>GBA Tileset Studio</h1><p>Starting the local studio server\u2026</p>
</main></body></html>`,
  );

const DEV = process.argv.includes('--dev') || process.env.GBA_DESKTOP_DEV === '1';
const DEV_URL = process.env.GBA_DESKTOP_DEV_URL || 'http://localhost:3000';
const SMOKE_OUT = process.env.GBA_DESKTOP_SMOKE_OUT || null;
const SMOKE_WAIT = Number(process.env.GBA_DESKTOP_SMOKE_WAIT || 2500);

// NOTE: --no-sandbox / --disable-gpu-sandbox are applied by desktop/launcher.cjs
// (command-line, before the zygote spawns — appendSwitch would be too late).
// See docs/DESKTOP.md → Security notes for the tradeoff.
if (process.platform === 'linux') {
  // Shared-memory compatibility. Chromium maps POSIX shm from /dev/shm — but
  // only when it is a REAL tmpfs (containers sometimes ship it missing or as
  // a plain dir) and its fallback /tmp can be noexec or namespace-restricted
  // (crash-looping renderers). Fix: verify /dev/shm with statfs and, when it
  // is not tmpfs, point TMPDIR at a guaranteed-writable dir under userData —
  // Chromium honours $TMPDIR for its shm temp files. Normal desktops are
  // unaffected (their /dev/shm is tmpfs and this block does nothing).
  const isTmpfs = (() => {
    try {
      return fs.statfsSync('/dev/shm').type === 0x01021994; // TMPFS_MAGIC
    } catch {
      return false;
    }
  })();
  if (!isTmpfs) {
    const shmDir = path.join(app.getPath('userData'), 'shm');
    try {
      fs.mkdirSync(shmDir, { recursive: true });
      process.env.TMPDIR = shmDir;
    } catch { /* keep env untouched */ }
    app.commandLine.appendSwitch('disable-dev-shm-usage');
    // The separate GPU process is the one that insists on path-based shm and
    // crash-loops in restricted containers. The studio is 2D-canvas CPU work
    // — software rasterization costs nothing here.
    app.commandLine.appendSwitch('disable-gpu');
    app.commandLine.appendSwitch('in-process-gpu');
  }
  // Wayland: prefer native Wayland when available, X11/XWayland otherwise.
  if (process.env.ELECTRON_OZONE_PLATFORM) {
    app.commandLine.appendSwitch('ozone-platform', process.env.ELECTRON_OZONE_PLATFORM);
  }
}

// --- single instance -------------------------------------------------------
const gotLock = app.requestSingleInstanceLock();
if (!gotLock) {
  // Not the primary instance — exit quietly (the first window gets focused).
  if (SMOKE_OUT) {
    console.log('SINGLE_INSTANCE_DENIED');
    process.exit(0);
  }
  app.quit();
}

/** @type {BrowserWindow | null} */
let win = null;
/** @type {import('node:child_process').ChildProcess | null} */
let serverChild = null;
let serverPort = 0;
let quitting = false;
/** @type {Promise<void> | null} — production server boot, started below. */
let serverBoot = null;

// Boot the standalone server as EARLY as possible: from module load, so its
// startup overlaps Electron's own window/GPU init instead of serializing
// behind app.whenReady(). Gated on the single-instance lock — a denied
// second instance must not spawn an orphan server. Dev mode attaches to the
// already-running dev server instead.
if (!DEV) {
  serverBoot = startProductionServer();
  // Failure is surfaced (with UI + exit) inside app.whenReady(); this only
  // keeps the interim window handler-free for Node's unhandled-rejection check.
  serverBoot.catch(() => {});
}

// --- window state persistence ----------------------------------------------
const stateFile = () => path.join(app.getPath('userData'), 'window-state.json');
function loadBounds() {
  try {
    const b = JSON.parse(fs.readFileSync(stateFile(), 'utf8'));
    if (b && Number.isFinite(b.x) && Number.isFinite(b.y) && Number.isFinite(b.width) && Number.isFinite(b.height)) {
      return b;
    }
  } catch { /* first run / corrupt file → defaults */ }
  return null;
}
function saveBounds() {
  if (!win || win.isMinimized() || win.isDestroyed()) return;
  const b = { x: win.getBounds().x, y: win.getBounds().y, width: win.getBounds().width, height: win.getBounds().height, maximized: win.isMaximized() };
  try {
    fs.mkdirSync(app.getPath('userData'), { recursive: true });
    fs.writeFileSync(stateFile(), JSON.stringify(b));
  } catch { /* best effort */ }
}

function createWindow() {
  const saved = loadBounds();
  win = new BrowserWindow({
    width: saved?.width ?? 1440,
    height: saved?.height ?? 900,
    x: saved?.x,
    y: saved?.y,
    minWidth: 1024,
    minHeight: 640,
    show: false,
    title: 'GBA Tileset Studio',
    backgroundColor: '#09090b',
    icon: path.join(__dirname, 'build', 'icon.png'),
    autoHideMenuBar: false,
    webPreferences: {
      preload: path.join(__dirname, 'preload.cjs'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true,
      spellcheck: false,
    },
  });

  if (saved?.maximized) win.maximize();

  win.once('ready-to-show', () => {
    win?.show();
    console.log(`[desktop] window visible in ${Date.now() - T0}ms`);
  });

  // Any navigation away from our local origin (drag-dropped links, target=_blank)
  // goes to the system browser; the app window stays on the studio.
  const localOrigin = (url) => url.startsWith(`http://127.0.0.1:${serverPort}`) || url.startsWith(DEV_URL);
  win.webContents.setWindowOpenHandler(({ url }) => {
    shell.openExternal(url);
    return { action: 'deny' };
  });
  win.webContents.on('will-navigate', (e, url) => {
    if (!localOrigin(url)) {
      e.preventDefault();
      shell.openExternal(url);
    }
  });

  win.on('close', saveBounds);
  win.on('closed', () => { win = null; });

  // Paint the splash immediately; the studio UI later loads over it
  // (paint-holding keeps the splash visible until the app actually renders).
  // A data: URL needs no server, no files, no network — it paints in ms.
  win.loadURL(SPLASH_URL).catch(() => { /* splash cannot meaningfully fail */ });
}

/** Navigate the (splash-shown) window to the real studio URL. */
function loadApp(url) {
  if (!win) return null;
  console.log(`[desktop] loading ${url}`);
  // A crashed renderer aborts the load — surface it without native modal
  // dialogs when running headless smoke tests (a modal would block the
  // main loop forever in a harness with no user to click OK).
  win.webContents.on('render-process-gone', (_e, details) => {
    console.error('[desktop] renderer gone:', details.reason);
    if (SMOKE_OUT) {
      console.error('SMOKE_FAIL renderer-gone', details.reason);
      app.exit(1);
    }
  });
  const loaded = win.loadURL(url);
  loaded.then(() => console.log(`[desktop] studio page loaded in ${Date.now() - T0}ms`));
  loaded.catch((err) => {
    if (SMOKE_OUT) {
      console.error('SMOKE_FAIL loadURL', err.message);
      app.exit(1);
      return;
    }
    dialog.showErrorBox('GBA Tileset Studio', `Could not load the studio UI.\n\n${err.message}`);
  });
  return loaded;
}

// --- application menu -------------------------------------------------------
function buildMenu() {
  const isMac = process.platform === 'darwin';
  const template = [
    ...(isMac ? [{ role: 'appMenu' }] : []),
    {
      label: 'File',
      submenu: [
        {
          label: 'Open in Browser',
          click: () => shell.openExternal(serverPort ? `http://127.0.0.1:${serverPort}` : DEV_URL),
        },
        { type: 'separator' },
        { role: 'quit' },
      ],
    },
    {
      label: 'View',
      submenu: [
        { role: 'reload' },
        { role: 'forceReload' },
        { type: 'separator' },
        { role: 'resetZoom' },
        { role: 'zoomIn' },
        { role: 'zoomOut' },
        { type: 'separator' },
        { role: 'togglefullscreen' },
        ...(DEV ? [{ role: 'toggleDevTools' }] : []),
      ],
    },
    {
      label: 'Help',
      submenu: [
        {
          label: 'Keyboard Shortcuts',
          click: () => {
            if (!win) return;
            dialog.showMessageBox(win, {
              type: 'info',
              title: 'Keyboard Shortcuts',
              message: 'GBA Tileset Studio — shortcuts',
              detail: [
                'C / V / X — copy / paste / cut metatile',
                'Del — delete selected metatiles (undoable)',
                'Shift+Del — clear pixels',
                'Ctrl+Z / Ctrl+Y — undo / redo',
                'Ctrl+S — save .tilesetproj project',
                'B / E / I / F — brush / eraser / eyedropper / fill',
                'T — toggle bottom/top layer',
                '+ / − — tilesheet zoom',
                '',
                'Enlarged prefab selection: wheel = zoom · left-drag = select · right-drag = pan',
              ].join('\n'),
              buttons: ['OK'],
            });
          },
        },
        {
          label: 'About',
          click: () => {
            if (!win) return;
            dialog.showMessageBox(win, {
              type: 'info',
              title: 'About',
              message: `GBA Tileset Studio ${app.getVersion()}`,
              detail: [
                'Lossless GBA tileset & metatile editor — Porymap-compatible.',
                '',
                `Electron ${process.versions.electron} · Chromium ${process.versions.chrome}`,
                `Local server: 127.0.0.1:${serverPort || '(dev)'} · user data: ${app.getPath('userData')}`,
              ].join('\n'),
              buttons: ['OK'],
            });
          },
        },
      ],
    },
  ];
  Menu.setApplicationMenu(Menu.buildFromTemplate(template));
}

// --- lifecycle --------------------------------------------------------------
async function startProductionServer() {
  // Packaged layout: <resources>/server/<…>/server.js (extraResources; the
  // bundle sits under a `bundle/` level — see electron-builder.yml).
  // Unpackaged layout (running from repo without packaging):
  // <repo>/.next/standalone/<…>/server.js — after `bun run build`.
  const candidates = [
    path.join(process.resourcesPath || '', 'server'),
    path.join(app.getAppPath(), '.next', 'standalone'),
  ];
  const notFound = [];
  const startFailures = [];
  for (const dir of candidates) {
    if (!dir || !fs.existsSync(dir)) {
      notFound.push(dir);
      continue;
    }
    let script;
    try {
      script = resolveStandaloneServer(dir);
    } catch (err) {
      notFound.push(`${dir} — ${err.message}`);
      continue;
    }
    try {
      const port = await pickPort(4123);
      console.log(`[desktop] starting studio server: ${script} on 127.0.0.1:${port}`);
      const { child } = await startServer({
        scriptPath: script,
        port,
        timeoutMs: 45000,
        onLog: (line) => console.log(`[server] ${line}`),
      });
      serverChild = child;
      serverPort = port;
      return;
    } catch (err) {
      // The bundle exists but could not boot (e.g. missing node_modules →
      // "Cannot find module …", port trouble, health timeout). startServer's
      // message carries the server's stderr tail — surface it verbatim
      // instead of the misleading "not found" wording.
      startFailures.push(`bundle: ${script}\nreason: ${err.message}`);
      serverChild = null;
      serverPort = 0;
    }
  }
  if (startFailures.length > 0) {
    throw new Error(
      `The studio server bundle was found but failed to start.\n\n` +
        `${startFailures.join('\n\n')}\n\n` +
        `If the reason mentions missing modules, the packaged bundle is incomplete — ` +
        `rebuild with \`bun run desktop:build\` (see docs/DESKTOP.md).`,
    );
  }
  throw new Error(
    `No standalone server bundle found.\nChecked:\n` +
      candidates.map((c) => `• ${c}${c.includes('—') ? '' : ' (missing)'}`).join('\n') +
      `\nBuild it first: \`bun run build\` (see docs/DESKTOP.md).`,
  );
}

/**
 * Capture a screenshot + renderer probe once the studio page is up.
 * @param {Promise<void> | null} loaded promise from loadApp — awaited here so
 *        there is no race with navigation start (the old isLoading check could
 *        capture the splash if called in the gap between loads).
 */
function smokeCapture(loaded) {
  if (!SMOKE_OUT || !win) return;
  console.log(`[desktop] smoke armed → ${SMOKE_OUT} (wait ${SMOKE_WAIT}ms)`);
  // Hard safety valve — never let the smoke test hang the harness.
  const killSwitch = setTimeout(() => {
    console.error('SMOKE_FAIL timeout after 30s');
    app.exit(2);
  }, 30000);
  const run = async () => {
    try {
      if (loaded) await loaded.catch(() => { /* reported by loadApp */ });
      // Ensure the window is composited: hidden windows may never paint,
      // which makes capturePage hang or return an empty image.
      if (win && !win.isVisible()) win.show();
      await new Promise((r) => setTimeout(r, SMOKE_WAIT));
      if (!win) throw new Error('window gone before capture');
      const image = await win.webContents.capturePage();
      const png = image.toPNG();
      if (!png || png.length < 1024) throw new Error(`capture suspiciously small (${png?.length} bytes)`);
      fs.writeFileSync(SMOKE_OUT, png);
      // Verify the renderer is really the studio app + the preload bridge:
      const probe = await win.webContents.executeJavaScript(
        'JSON.stringify({desktop: !!window.gbaDesktop, buttons: document.querySelectorAll("button").length, title: document.title})',
        true,
      );
      console.log(`SMOKE_PAGE ${probe}`);
      console.log(`SMOKE_OK bytes=${png.length}`);
      clearTimeout(killSwitch);
      app.exit(0);
    } catch (err) {
      console.error('SMOKE_FAIL', err);
      clearTimeout(killSwitch);
      app.exit(1);
    }
  };
  run();
}

app.on('second-instance', () => {
  if (win) {
    if (win.isMinimized()) win.restore();
    win.focus();
  }
});

app.whenReady().then(async () => {
  console.log(`[desktop] electron ready in ${Date.now() - T0}ms`);
  // Window first: the splash paints while the server (already booting since
  // module load) finishes — the user sees a live window in well under a
  // second instead of a blank screen for the whole server boot.
  buildMenu();
  createWindow();
  try {
    if (serverBoot) {
      await serverBoot;
      console.log(`[desktop] server healthy in ${Date.now() - T0}ms (127.0.0.1:${serverPort})`);
    }
  } catch (err) {
    dialog.showErrorBox('GBA Tileset Studio — startup failed', String(err.message || err));
    app.exit(1);
    return;
  }
  const loaded = loadApp(DEV ? DEV_URL : `http://127.0.0.1:${serverPort}`);
  smokeCapture(loaded);
});

app.on('window-all-closed', () => {
  // Quit entirely (single-window utility); macOS included for simplicity.
  app.quit();
});

app.on('before-quit', async (e) => {
  if (quitting) return;
  quitting = true;
  saveBounds();
  if (serverChild) {
    e.preventDefault();
    await stopServer(serverChild);
    serverChild = null;
    app.exit(0);
  }
});

// Renderer handshake (preload exposes window.gbaDesktop; port arrives here).
ipcMain.handle('gba-desktop:getInfo', () => ({
  isDesktop: true,
  version: app.getVersion(),
  platform: process.platform,
  serverPort,
  dev: DEV,
}));
