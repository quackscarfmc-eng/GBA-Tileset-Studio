#!/usr/bin/env bun
/**
 * Fail-fast validation of electron-builder.yml against the electron-builder
 * API schema — runs electron-builder's own validator (app-builder-lib
 * `validateConfiguration`), the exact check that otherwise aborts the build
 * minutes later, after the full Next.js production bundle.
 *
 * Why this exists: electron-builder 26.x redesigned `linux.desktop`
 * (old flat key/value blocks are schema-invalid — they must live under
 * `desktop.entry` now). The failure surfaces only at the "Packaging" stage,
 * i.e. AFTER `next build` has already eaten several minutes. Validating the
 * config up front turns that into a 2-second clear error.
 *
 * Usage:  bun scripts/validate-desktop-config.mjs   (or: node — js-yaml fallback)
 * Exit:   0 = config valid, 1 = invalid.
 */
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const CONFIG_PATH = new URL("../electron-builder.yml", import.meta.url);

function parseYaml(text) {
  if (typeof Bun !== "undefined" && Bun.YAML) return Bun.YAML.parse(text);
  // Node fallback: js-yaml ships with electron-builder.
  return require("js-yaml").load(text);
}

let config;
try {
  config = parseYaml(readFileSync(CONFIG_PATH, "utf8"));
} catch (err) {
  console.error(`✗ electron-builder.yml is not parseable YAML: ${err.message}`);
  process.exit(1);
}

const { validateConfiguration } = require("app-builder-lib/out/util/config/config");
// Second argument mirrors what Packager.validateConfig passes internally —
// validateConfiguration dereferences it while formatting schema errors.
const { DebugLogger } = require("builder-util");

try {
  await validateConfiguration(config, new DebugLogger());
} catch (err) {
  console.error("✗ electron-builder.yml does NOT match the electron-builder API schema:\n");
  console.error(err.message);
  console.error(
    "\nHint: run `bunx electron-builder --help` and check https://www.electron.build/linux —" +
      "\nelectron-builder 26.x moved flat desktop keys under `linux.desktop.entry`.",
  );
  process.exit(1);
}

console.log("✓ electron-builder.yml matches the electron-builder API schema");
