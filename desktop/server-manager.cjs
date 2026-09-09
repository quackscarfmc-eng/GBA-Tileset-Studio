'use strict';

/*
 * GBA Tileset Studio — desktop server manager.
 *
 * PURE NODE module (no Electron imports) so it is unit-testable with plain
 * `bun scripts/verify-desktop.mjs` and reusable from any launcher.
 *
 * Responsibilities:
 *   - pick a free TCP port (preferred port first, then sequential fallback)
 *   - spawn the Next.js standalone server (server.js) with ELECTRON_RUN_AS_NODE
 *     so Electron's bundled Node runtime hosts it inside the packaged app
 *   - health-poll http://127.0.0.1:<port>/ until the app answers (or fail with
 *     the captured stderr tail so failures are diagnosable)
 *   - stop the server tree deterministically (SIGTERM → grace → SIGKILL)
 *   - locate server.js inside a Next.js standalone bundle (the output nests
 *     one level deep under the project directory name)
 */

const { spawn } = require('node:child_process');
const net = require('node:net');
const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');

/** True when `port` can be bound right now. */
function isPortFree(port, hostname = '127.0.0.1') {
  return new Promise((resolve) => {
    const probe = net.createServer();
    probe.once('error', () => resolve(false));
    probe.once('listening', () => probe.close(() => resolve(true)));
    probe.listen(port, hostname);
  });
}

/** First free port in [preferred, preferred + tries). */
async function pickPort(preferred, tries = 24, hostname = '127.0.0.1') {
  for (let p = preferred; p < preferred + tries; p++) {
    // eslint-disable-next-line no-await-in-loop -- sequential probing is the point
    if (await isPortFree(p, hostname)) return p;
  }
  throw new Error(`No free port found in range ${preferred}..${preferred + tries - 1}`);
}

/**
 * Poll `url` until it answers 2xx/3xx (or a non-500 that proves the server is
 * up). Rejects on timeout or early child exit, attaching the stderr tail.
 */
function waitHealthy({ url, timeoutMs, intervalMs = 150, child, stderrTail }) {
  return new Promise((resolve, reject) => {
    const started = Date.now();
    let settled = false;
    let poller = null;

    const fail = (err) => {
      if (settled) return;
      settled = true;
      clearTimeout(poller);
      if (child) child.off('exit', onExit);
      const tail = stderrTail ? stderrTail.toString().slice(-600).trim() : '';
      reject(new Error(tail ? `${err.message}\nServer stderr: ${tail}` : err.message));
    };
    const ok = () => {
      if (settled) return;
      settled = true;
      clearTimeout(poller);
      if (child) child.off('exit', onExit);
      resolve();
    };

    const attempt = () => {
      if (settled) return;
      const req = http.get(url, { timeout: 1500 }, (res) => {
        res.resume(); // drain the body so the socket frees up
        if (res.statusCode && res.statusCode < 500) ok();
        else schedule();
      });
      req.on('timeout', () => req.destroy());
      req.on('error', () => schedule());
    };
    const schedule = () => {
      if (settled) return;
      if (Date.now() - started >= timeoutMs) {
        fail(new Error(`Server did not become healthy within ${timeoutMs}ms (${url})`));
        return;
      }
      poller = setTimeout(attempt, intervalMs);
    };
    const onExit = (code) => fail(new Error(`Server process exited early (code ${code})`));

    if (child) child.on('exit', onExit);
    attempt();
  });
}

/**
 * Spawn the standalone server.js and wait until it serves.
 * @param {object} opts
 * @param {string}   opts.scriptPath   absolute path to the standalone server.js
 * @param {number}   opts.port         port to bind
 * @param {string}   [opts.hostname]   default 127.0.0.1
 * @param {string}   [opts.nodeBin]    executable used to run server.js
 *                                     (defaults to process.execPath with
 *                                     ELECTRON_RUN_AS_NODE=1, which makes the
 *                                     Electron binary act as plain Node)
 * @param {string}   [opts.cwd]        working directory (server.js resolves
 *                                     its resources relative to its own path)
 * @param {object}   [opts.extraEnv]
 * @param {number}   [opts.timeoutMs]  health timeout (default 30000)
 * @param {(line: string) => void} [opts.onLog] server stdout/stderr lines
 * @returns {Promise<{child: import('node:child_process').ChildProcess, port: number}>}
 */
async function startServer(opts) {
  const {
    scriptPath,
    port,
    hostname = '127.0.0.1',
    nodeBin,
    cwd,
    extraEnv = {},
    timeoutMs = 30000,
    onLog,
  } = opts;

  if (!fs.existsSync(scriptPath)) {
    throw new Error(`Standalone server script not found: ${scriptPath}`);
  }

  const env = {
    ...process.env,
    ELECTRON_RUN_AS_NODE: '1',
    NODE_ENV: 'production',
    PORT: String(port),
    HOSTNAME: hostname,
    ...extraEnv,
  };
  const bin = nodeBin || process.execPath;

  const stderrTail = [];
  const child = spawn(bin, [scriptPath], {
    cwd: cwd || path.dirname(scriptPath),
    env,
    stdio: ['ignore', 'pipe', 'pipe'],
    windowsHide: true,
  });

  const capture = (chunk) => {
    const text = chunk.toString();
    stderrTail.push(text);
    if (stderrTail.length > 40) stderrTail.shift();
    if (onLog) text.split(/\r?\n/).filter(Boolean).forEach(onLog);
  };
  child.stdout.on('data', capture);
  child.stderr.on('data', capture);

  try {
    // Probe a guaranteed-unrouted path instead of "/": a sub-500 answer
    // proves the socket is live without paying for a full SSR render of the
    // studio (the window loads "/" itself immediately afterwards — rendering
    // it twice would only add startup latency).
    await waitHealthy({
      url: `http://${hostname}:${port}/__studio_boot_probe`,
      timeoutMs,
      child,
      stderrTail: { toString: () => stderrTail.join('') },
    });
  } catch (err) {
    try { child.kill('SIGKILL'); } catch { /* already gone */ }
    throw err;
  }
  return { child, port };
}

/** SIGTERM → grace → SIGKILL. Resolves when the process is really gone. */
function stopServer(child, graceMs = 3000) {
  return new Promise((resolve) => {
    if (!child || child.exitCode !== null || child.signalCode !== null) {
      resolve();
      return;
    }
    let done = false;
    const finish = () => {
      if (!done) { done = true; resolve(); }
    };
    child.once('exit', finish);
    try { child.kill('SIGTERM'); } catch { /* already gone */ }
    setTimeout(() => {
      if (!done) {
        try { child.kill('SIGKILL'); } catch { /* already gone */ }
      }
    }, graceMs);
    // Safety valve in case 'exit' never fires (detached/zombie edge cases)
    setTimeout(finish, graceMs + 2000);
  });
}

/**
 * Locate server.js in a Next.js standalone bundle. `next build` with
 * output:'standalone' emits server.js at
 *   .next/standalone/<relative(tracingRoot, projectDir)>/server.js
 * so the nesting depth equals the project directory depth below the tracing
 * root: 0 for plain projects, 1+ when a workspace/lockfile above the project
 * makes Next pick an ancestor as the tracing root. Search breadth-first so
 * the SHALLOWEST server.js wins, bounded to a few levels, and never descend
 * into node_modules/.next — a server.js in there is never the app entry and
 * the walk would be enormous.
 */
function resolveStandaloneServer(baseDir, maxDepth = 4) {
  const queue = [{ dir: baseDir, depth: 0 }];
  while (queue.length > 0) {
    const { dir, depth } = queue.shift();
    const direct = path.join(dir, 'server.js');
    if (fs.existsSync(direct)) return direct;
    if (depth >= maxDepth) continue;
    let entries;
    try {
      entries = fs.readdirSync(dir, { withFileTypes: true });
    } catch {
      continue; // unreadable/missing dir → nothing to search here
    }
    for (const entry of entries) {
      if (!entry.isDirectory()) continue;
      if (entry.name === 'node_modules' || entry.name === '.next' || entry.name === '.git') continue;
      queue.push({ dir: path.join(dir, entry.name), depth: depth + 1 });
    }
  }
  throw new Error(
    `No server.js found under ${baseDir} (searched down ${maxDepth} level(s) of subdirectories — is this a standalone build?)`,
  );
}

module.exports = { isPortFree, pickPort, waitHealthy, startServer, stopServer, resolveStandaloneServer };
