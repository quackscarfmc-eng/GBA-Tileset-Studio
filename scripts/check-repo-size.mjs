#!/usr/bin/env node
/*
 * repo:check — guard against files GitHub would reject.
 *
 * GitHub hard-blocks any file over 100 MB at push time (and the usual
 * offenders here are predictable: dist-desktop artifacts and node_modules
 * native binaries — next-swc alone is ~110 MB per flavour). This scans
 * everything git would carry (tracked files + untracked-but-not-ignored
 * files, exactly what `git add .` would pick up) and fails, naming the fix,
 * when anything crosses the limit.
 *
 * Run: bun run repo:check   (also safe with plain node)
 */
import { execFileSync } from 'node:child_process';
import { statSync } from 'node:fs';

const LIMIT = 100 * 1024 * 1024; // GitHub's hard per-file limit
const WARN = 50 * 1024 * 1024; // comfortable heads-up threshold

const sizeOf = (p) => {
  try {
    return statSync(p).size;
  } catch {
    return 0; // deleted between listing and stat — irrelevant
  }
};
const mb = (n) => `${(n / 1024 / 1024).toFixed(1)} MB`;

// -z → NUL-delimited, safe for filenames with spaces
//     (e.g. "GBA Tileset Studio-1.0.0-x86_64.AppImage").
// --cached --others --exclude-standard = tracked + untracked-not-ignored.
const names = execFileSync(
  'git',
  ['ls-files', '-z', '--cached', '--others', '--exclude-standard'],
  { maxBuffer: 64 * 1024 * 1024 },
)
  .toString()
  .split('\0')
  .filter(Boolean);

const offenders = [];
let warned = 0;
for (const name of names) {
  const size = sizeOf(name);
  if (size > LIMIT) {
    offenders.push(`  ${name} — ${mb(size)} (over GitHub's ${mb(LIMIT)} hard limit)`);
  } else if (size > WARN) {
    console.warn(`  warn: ${name} — ${mb(size)}`);
    warned += 1;
  }
}

if (offenders.length > 0) {
  console.error(
    `repo:check FAILED — ${offenders.length} committable file(s) exceed GitHub's ${mb(LIMIT)} limit:\n` +
      offenders.join('\n') +
      `\n\nFix: keep artifacts out of version control. Add the path to .gitignore ` +
      `(patterns for dist-desktop/ and node_modules/ already exist) and, if the file was ` +
      `tracked before, untrack it without deleting: git rm -r --cached <path>. ` +
      `See docs/DESKTOP.md → "Repository size & GitHub's 100 MB limit".`,
  );
  process.exit(1);
}
console.log(
  `repo:check OK — ${names.length} committable files, none over ${mb(LIMIT)}` +
    (warned > 0 ? ` (${warned} over the ${mb(WARN)} warn threshold)` : '') +
    '.',
);
