#!/usr/bin/env node
// Holds a page's download to its first frame against a recorded budget.
//
//   node tools/standalone_web/budget.mjs --key <page> [--budget <file>]
//       [--base <git ref>] [--write] -- <probe.mjs arguments>
//
// Runs probe.mjs with the arguments after `--` and compares the gzip bytes
// it reports with the page's entry in the budget file:
//
//   "viewer_webgl2": { "gzipBytes": 690000, "targetGzipBytes": 512000 }
//
// The budget is a ratchet. A download more than `tolerance` over the recorded
// number fails. The recorded number only moves down until it meets the
// target, so with --base a number recorded above the one at that git ref
// fails too. A download well under the recorded number passes with a note to
// lower it, and --write lowers it in place.
import { spawnSync } from 'node:child_process';
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const split = process.argv.indexOf('--');
const own = split < 0 ? process.argv.slice(2) : process.argv.slice(2, split);
const probeArgs = split < 0 ? [] : process.argv.slice(split + 1);
const args = { budget: join(here, 'download_budget.json') };
for (let i = 0; i < own.length; i++) {
  if (own[i] === '--write') args.write = true;
  else if (own[i].startsWith('--')) args[own[i].slice(2)] = own[++i];
}
if (!args.key || probeArgs.length === 0) {
  console.error('usage: budget.mjs --key <page> [--budget <file>] [--base <ref>] [--write] -- <probe arguments>');
  process.exit(64);
}

const budget = JSON.parse(readFileSync(args.budget, 'utf8'));
const tolerance = budget.tolerance ?? 0.03;
const entry = budget.pages?.[args.key];
if (!entry) {
  console.error(`No budget is recorded for "${args.key}" in ${args.budget}.`);
  process.exit(64);
}

const probe = spawnSync(process.execPath, [join(here, 'probe.mjs'), ...probeArgs], {
  encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, stdio: ['ignore', 'pipe', 'inherit'],
});
let report;
try {
  report = JSON.parse(probe.stdout);
} catch (_) {
  console.error(probe.stdout);
  console.error('The probe printed no report.');
  process.exit(1);
}

const kb = (bytes) => `${(bytes / 1024).toFixed(1)} KB`;
const download = report.download;
console.log(`${args.key}: ${report.url} (${report.state})`);
for (const [kind, total] of Object.entries(download.byKind).sort((a, b) => b[1].gzipBytes - a[1].gzipBytes)) {
  console.log(`  ${kind.padEnd(8)} ${String(total.files).padStart(3)} files ${kb(total.gzipBytes).padStart(10)} gzip`);
}
for (const file of download.byFile) {
  console.log(`    ${kb(file.gzipBytes).padStart(10)}  ${file.path}`);
}
if (report.firstFrame) {
  console.log(`  first frame ${report.firstFrame.medianMs} ms`
    + (report.network ? ` at ${report.network}` : '')
    + (entry.targetFirstFrameMs ? ` (target ${entry.targetFirstFrameMs} ms)` : ''));
}

const failures = [];
if (probe.status !== 0) {
  failures.push(`the page did not reach its first frame cleanly: ${report.errors.join('; ') || report.state}`);
}

// The recorded number may come down, never go back up.
if (args.base) {
  const path = relative(process.cwd(), args.budget);
  const shown = spawnSync('git', ['show', `${args.base}:${path}`], { encoding: 'utf8' });
  const before = shown.status === 0 ? JSON.parse(shown.stdout).pages?.[args.key] : null;
  if (before && entry.gzipBytes > before.gzipBytes && before.gzipBytes > entry.targetGzipBytes) {
    failures.push(`the recorded budget went up from ${before.gzipBytes} to ${entry.gzipBytes} bytes. `
      + 'It only moves down until it meets the target.');
  }
}

const measured = download.gzipBytes;
const limit = Math.round(entry.gzipBytes * (1 + tolerance));
const target = entry.targetGzipBytes;
console.log(`  download ${kb(measured)} gzip, recorded ${kb(entry.gzipBytes)}, `
  + `limit ${kb(limit)}, target ${kb(target)}`);
if (measured > limit) {
  failures.push(`the download grew to ${measured} bytes, more than ${(tolerance * 100).toFixed(0)}% over `
    + `the recorded ${entry.gzipBytes}. Find what grew in the list above.`);
} else if (measured < entry.gzipBytes * (1 - tolerance) && entry.gzipBytes > target) {
  const lowered = Math.max(measured, target);
  if (args.write) {
    entry.gzipBytes = lowered;
    writeFileSync(args.budget, `${JSON.stringify(budget, null, 2)}\n`);
    console.log(`  recorded ${lowered} bytes for ${args.key}.`);
  } else {
    // A GitHub annotation, so the saving gets banked.
    console.log(`::warning::${args.key} downloads ${measured} bytes, under its recorded ${entry.gzipBytes}. `
      + `Lower "gzipBytes" to ${lowered} in ${relative(process.cwd(), args.budget)}.`);
  }
}
if (measured <= target) console.log('  the target is met.');

for (const failure of failures) console.error(`::error::${args.key}: ${failure}`);
process.exit(failures.length > 0 ? 1 : 0);
