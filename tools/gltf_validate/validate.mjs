#!/usr/bin/env node
// Validates glTF files the engine exported against the files they were
// imported from.
//
//   node validate.mjs <exports dir> <source.glb>...
//
// Each `name.glb` is compared with `<exports dir>/name.export.glb`, which is
// where the engine's export tool writes it.
//
// An exported file passes when the validator finds no error in it that its
// source did not already have. Sources are taken as they come, since a
// model authored with a flaw (unnormalized skin weights, say) exports with
// the same flaw, and that is the exporter being faithful.
import { readFileSync } from 'node:fs';
import { basename, join } from 'node:path';
import validator from 'gltf-validator';

async function errorsByCode(path) {
  const report = await validator.validateBytes(
    new Uint8Array(readFileSync(path)), { maxIssues: 0 });
  const counts = new Map();
  for (const message of report.issues.messages) {
    if (message.severity !== 0) continue;
    counts.set(message.code, (counts.get(message.code) ?? 0) + 1);
  }
  return { counts, issues: report.issues };
}

let failed = false;
const [exportsDirectory, ...sources] = process.argv.slice(2);
if (!exportsDirectory || sources.length === 0) {
  console.error('usage: validate.mjs <exports dir> <source.glb>...');
  process.exit(64);
}
for (const source of sources) {
  const exported = join(exportsDirectory, `${basename(source, '.glb')}.export.glb`);
  const before = await errorsByCode(source);
  const after = await errorsByCode(exported);
  const added = [];
  for (const [code, count] of after.counts) {
    const had = before.counts.get(code) ?? 0;
    if (count > had) added.push(`${code} x${count - had}`);
  }
  const name = basename(exported);
  console.log(
    `${name}: ${after.issues.numErrors} errors (source ${before.issues.numErrors}), ` +
    `${after.issues.numWarnings} warnings, ${after.issues.numInfos} infos`);
  if (added.length > 0) {
    failed = true;
    console.error(`  errors the export added: ${added.join(', ')}`);
    for (const message of after.issues.messages.filter((m) => m.severity === 0).slice(0, 10)) {
      console.error(`  ${message.code} ${message.pointer ?? ''} ${message.message}`);
    }
  }
}
process.exit(failed ? 1 : 0);
