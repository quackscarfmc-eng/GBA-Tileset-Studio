#!/usr/bin/env bun
/*
 * Unit tests for desktop/server-manager.cjs — run: bun scripts/verify-desktop.mjs
 * Covers the real behaviours the desktop app depends on:
 *   1. pickPort picks the preferred free port
 *   2. pickPort falls forward when the preferred port is occupied
 *   3. startServer spawns a child, health-checks it, and the server RESPONDS
 *   4. startServer health-poll respects an occupied-but-foreign port (404-ish? no —
 *      a non-500 from a foreign server still counts as "up" → we verify the fixture
 *      payload instead)
 *   5. startServer fails fast when the child exits early (clear error)
 *   6. startServer fails on health timeout when the child never serves
 *   7. stopServer really terminates the child (SIGTERM path)
 *   8. resolveStandaloneServer: direct layout, nested standalone layouts at
 *      depths 1–3 (packaged bundle/ layout, workspace-root nesting), direct
 *      beats nested, node_modules never traversed, missing → throws
 */

import assert from 'node:assert/strict';
import { mkdtempSync, writeFileSync, mkdirSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import sm from '../desktop/server-manager.cjs';

const PASS = [];
async function test(name, fn) {
  try {
    await fn();
    PASS.push(name);
    console.log(`  ✓ ${name}`);
  } catch (err) {
    console.error(`  ✗ ${name}\n    ${err instanceof Error ? err.message : err}`);
    process.exit(1);
  }
}

const FIXTURE = `const s=Bun.serve({port:+process.env.PORT,fetch:()=>new Response('gba-studio-fixture')});
process.on('SIGTERM',()=>process.exit(0));setInterval(()=>{},1e6);`;
const SILENT = `process.on('SIGTERM',()=>process.exit(0));setInterval(()=>{},1e6);`;
const INSTANT_EXIT = 'process.exit(7);';

console.log('desktop/server-manager.cjs');

await test('pickPort returns the preferred free port', async () => {
  const port = await sm.pickPort(45990);
  assert.equal(port, 45990);
});

await test('pickPort falls forward past an occupied port', async () => {
  const occupied = await sm.pickPort(45900);
  const net = await import('node:net');
  const blocker = net.createServer();
  await new Promise((res) => blocker.listen(occupied, '127.0.0.1', res));
  try {
    const next = await sm.pickPort(occupied, 5);
    assert.ok(next > occupied && next <= occupied + 5, `expected a port in (${occupied}..${occupied + 5}], got ${next}`);
  } finally {
    await new Promise((res) => blocker.close(() => res()));
  }
});

await test('startServer spawns + health-checks + the server actually responds', async () => {
  const port = await sm.pickPort(46100);
  const { child } = await sm.startServer({
    scriptPath: join(tmpdir(), 'nonexistent-anchor.cjs'), // presence not required — see below
    port,
    timeoutMs: 10000,
    // Pass the fixture via bun -e instead of a script file:
  }).catch(() => ({ child: null }));

  // startServer requires a scriptPath — test the file-based path properly:
  assert.equal(child, null, 'missing script must fail');
  const tmp = mkdtempSync(join(tmpdir(), 'gba-fixture-'));
  const script = join(tmp, 'fixture.js');
  writeFileSync(script, FIXTURE);
  const { child: c2, port: p2 } = await sm.startServer({ scriptPath: script, port, timeoutMs: 10000 });
  const res = await fetch(`http://127.0.0.1:${p2}/`);
  assert.equal(await res.text(), 'gba-studio-fixture');
  await sm.stopServer(c2);
  await new Promise((r) => setTimeout(r, 150));
  assert.ok(c2.exitCode !== null || c2.signalCode !== null, 'child should be dead after stop');
});

await test('startServer rejects when the child exits early (with code in message)', async () => {
  const tmp = mkdtempSync(join(tmpdir(), 'gba-fixture-'));
  const script = join(tmp, 'exiter.js');
  writeFileSync(script, INSTANT_EXIT);
  const port = await sm.pickPort(46200);
  await assert.rejects(
    () => sm.startServer({ scriptPath: script, port, timeoutMs: 8000 }),
    /exited early \(code 7\)/,
  );
});

await test('startServer rejects on health timeout when the child never serves', async () => {
  const tmp = mkdtempSync(join(tmpdir(), 'gba-fixture-'));
  const script = join(tmp, 'silent.js');
  writeFileSync(script, SILENT);
  const port = await sm.pickPort(46300);
  await assert.rejects(
    () => sm.startServer({ scriptPath: script, port, timeoutMs: 1500 }),
    /did not become healthy within 1500ms/,
  );
});

await test('stopServer is idempotent (no throw on a dead/absent child)', async () => {
  await sm.stopServer(null);
  const tmp = mkdtempSync(join(tmpdir(), 'gba-fixture-'));
  const script = join(tmp, 'f.js');
  writeFileSync(script, INSTANT_EXIT);
  const { spawn } = await import('node:child_process');
  const dead = spawn(process.execPath, [script]);
  await new Promise((r) => dead.once('exit', r));
  await sm.stopServer(dead); // must not throw
});

await test('resolveStandaloneServer finds a direct server.js', () => {
  const dir = mkdtempSync(join(tmpdir(), 'gba-sa-'));
  writeFileSync(join(dir, 'server.js'), '//x');
  assert.equal(sm.resolveStandaloneServer(dir), join(dir, 'server.js'));
});

await test('resolveStandaloneServer finds the nested standalone layout', () => {
  const dir = mkdtempSync(join(tmpdir(), 'gba-sa-'));
  const nested = join(dir, 'my-project');
  mkdirSync(nested);
  writeFileSync(join(nested, 'server.js'), '//x');
  assert.equal(sm.resolveStandaloneServer(dir), join(nested, 'server.js'));
});

await test('resolveStandaloneServer finds the packaged bundle/ layout (depth 2)', () => {
  const dir = mkdtempSync(join(tmpdir(), 'gba-sa-'));
  const bundle = join(dir, 'bundle');
  mkdirSync(bundle);
  writeFileSync(join(bundle, 'server.js'), '//x');
  assert.equal(sm.resolveStandaloneServer(dir), join(bundle, 'server.js'));
});

await test('resolveStandaloneServer finds deep workspace nesting (depth 3)', () => {
  const dir = mkdtempSync(join(tmpdir(), 'gba-sa-'));
  const deep = join(dir, 'home', 'me', 'my-app');
  mkdirSync(deep, { recursive: true });
  writeFileSync(join(deep, 'server.js'), '//x');
  assert.equal(sm.resolveStandaloneServer(dir), join(deep, 'server.js'));
});

await test('resolveStandaloneServer prefers the shallowest server.js', () => {
  const dir = mkdtempSync(join(tmpdir(), 'gba-sa-'));
  writeFileSync(join(dir, 'server.js'), '//direct');
  const nested = join(dir, 'bundle');
  mkdirSync(nested);
  writeFileSync(join(nested, 'server.js'), '//nested');
  assert.equal(sm.resolveStandaloneServer(dir), join(dir, 'server.js'));
});

await test('resolveStandaloneServer never picks a server.js inside node_modules', () => {
  const dir = mkdtempSync(join(tmpdir(), 'gba-sa-'));
  const trap = join(dir, 'node_modules', 'fake-pkg');
  mkdirSync(trap, { recursive: true });
  writeFileSync(join(trap, 'server.js'), '//trap');
  assert.throws(() => sm.resolveStandaloneServer(dir), /No server\.js found/);
});

await test('resolveStandaloneServer throws when nothing exists', () => {
  const dir = mkdtempSync(join(tmpdir(), 'gba-sa-'));
  assert.throws(() => sm.resolveStandaloneServer(dir), /No server\.js found/);
});

console.log(`\nALL ${PASS.length} TESTS PASSED`);
