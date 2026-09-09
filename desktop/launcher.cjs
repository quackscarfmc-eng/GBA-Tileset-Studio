'use strict';

/*
 * GBA Tileset Studio — Electron entry (package.json "main").
 *
 * WHY A LAUNCHER? Chromium's zygote process is spawned BEFORE the app's main
 * script runs, so `app.commandLine.appendSwitch('no-sandbox')` inside the app
 * is too late: with chrome-sandbox unavailable (AppImage, some distros), the
 * zygote falls back to an unprivileged mount-namespace where /dev/shm is not
 * visible and every renderer crash-loops. The only reliable fix is passing
 * --no-sandbox on the COMMAND LINE — which means re-exec'ing ourselves once
 * with the right flags before Electron initializes anything.
 *
 * The re-exec is Linux-only and guarded by an env marker so it happens
 * exactly once. On other platforms (or when already relaunched) the real
 * main runs directly.
 *
 * Fast path: when `--no-sandbox` is already on OUR command line, Chromium
 * sees it directly and the re-exec is pure overhead (one extra Electron
 * boot, ~0.3 s). The packaged AppImage's own .desktop Exec carries
 * `--no-sandbox` (electron-builder adds it), so normal double-click
 * launches skip the re-exec; a bare CLI launch still gets it.
 */

if (
  process.platform === 'linux' &&
  process.env.GBA_DESKTOP_SANDBOX_OFF !== '1' &&
  !process.argv.includes('--no-sandbox')
) {
  const { spawn } = require('node:child_process');
  const flags = ['--no-sandbox', '--disable-gpu-sandbox'];
  const child = spawn(process.execPath, [...flags, ...process.argv.slice(1)], {
    env: { ...process.env, GBA_DESKTOP_SANDBOX_OFF: '1', ELECTRON_DISABLE_SANDBOX: '1' },
    stdio: 'inherit',
  });
  child.on('exit', (code, signal) => {
    if (signal) process.kill(process.pid, signal);
    process.exit(code ?? 0);
  });
} else {
  require('./main.cjs');
}
