#!/usr/bin/env node
// Says where a compiled page's script bytes come from, out of the size
// information dart2js writes with --dump-info=json.
//
//   dart compile js -O4 -Ddart.vm.product=true --dump-info=json \
//       -o out/page.js web/page.dart
//   node tools/standalone_web/script_size.mjs out/page.js.info.json
//       [--top 40] [--library <text>] [--why <text>] [--units]
//
// Prints the script's bytes by package, by library and by class, largest
// first. --library lists the classes and functions of the libraries whose
// URI contains the text. --why lists what outside those libraries uses
// something inside them, which is what keeps them in the script. --units
// lists each deferred part and the libraries with code in it.
import { readFileSync } from 'node:fs';

const args = { top: 40 };
const files = [];
for (let i = 2; i < process.argv.length; i++) {
  const arg = process.argv[i];
  if (arg === '--units') args.units = true;
  else if (arg.startsWith('--')) args[arg.slice(2)] = process.argv[++i];
  else files.push(arg);
}
if (files.length !== 1) {
  console.error('usage: script_size.mjs <page.js.info.json> [--top 40] [--library <text>] [--why <text>] [--units]');
  process.exit(64);
}

const info = JSON.parse(readFileSync(files[0], 'utf8'));
const elements = info.elements;
const byId = new Map();
for (const kind of Object.keys(elements)) {
  for (const [id, element] of Object.entries(elements[kind])) {
    byId.set(`${kind}/${id}`, element);
  }
}

// The library an element sits in, following its parents.
function libraryOf(element) {
  let at = element;
  while (at && at.kind !== 'library') at = byId.get(at.parent);
  return at;
}

const uriOf = (library) => library?.canonicalUri ?? library?.name ?? '(none)';
const packageOf = (uri) => {
  const match = /^package:([^/]+)\//.exec(uri);
  return match ? match[1] : uri.startsWith('dart:') ? 'dart sdk' : '(app)';
};
const kb = (bytes) => `${(bytes / 1024).toFixed(1)} KB`.padStart(10);
const total = info.program.size;

function table(title, rows, count = +args.top) {
  console.log(`\n${title}`);
  for (const [name, bytes] of rows.sort((a, b) => b[1] - a[1]).slice(0, count)) {
    console.log(`${kb(bytes)} ${((bytes / total) * 100).toFixed(1).padStart(5)}%  ${name}`);
  }
}

const libraries = Object.values(elements.library);
console.log(`${files[0]}: ${kb(total).trim()} of script`);

const byPackage = new Map();
for (const library of libraries) {
  const name = packageOf(uriOf(library));
  byPackage.set(name, (byPackage.get(name) ?? 0) + library.size);
}
table('By package', [...byPackage.entries()]);
table('By library', libraries.map((library) => [uriOf(library), library.size]));
table('By class', Object.values(elements.class ?? {}).map(
  (cls) => [`${cls.name}  (${uriOf(libraryOf(cls))})`, cls.size]));
table('Constants', Object.values(elements.constant ?? {}).map(
  (constant) => [String(constant.code?.[0]?.text ?? constant.name ?? '').slice(0, 90), constant.size]), 12);

const within = (text) => (element) => uriOf(libraryOf(element)).includes(text);

if (args.library) {
  const inside = within(args.library);
  table(`Classes in libraries matching "${args.library}"`,
    Object.values(elements.class ?? {}).filter(inside).map((cls) => [cls.name, cls.size]));
  table(`Functions in libraries matching "${args.library}"`,
    Object.values(elements.function ?? {}).filter(inside).map((fn) => {
      const owner = byId.get(fn.parent);
      return [`${owner?.kind === 'class' ? `${owner.name}.` : ''}${fn.name}`, fn.size];
    }));
}

if (args.why) {
  const inside = within(args.why);
  const users = new Map();
  // What each element holds on to is listed apart from the elements.
  const holding = info.holding ?? {};
  for (const kind of ['function', 'field', 'closure']) {
    for (const [id, element] of Object.entries(elements[kind] ?? {})) {
      if (inside(element)) continue;
      for (const use of holding[`${kind}/${id}`] ?? holding[element.id] ?? element.uses ?? []) {
        const used = byId.get(use.id);
        if (!used || !inside(used)) continue;
        const owner = byId.get(element.parent);
        const from = `${owner?.kind === 'class' ? `${owner.name}.` : ''}${element.name}  (${uriOf(libraryOf(element))})`;
        const what = byId.get(used.parent)?.kind === 'class'
          ? `${byId.get(used.parent).name}.${used.name}` : used.name;
        if (!users.has(from)) users.set(from, new Set());
        users.get(from).add(what);
      }
    }
  }
  console.log(`\nWhat uses libraries matching "${args.why}" from outside them`);
  for (const [from, what] of [...users.entries()].sort((a, b) => b[1].size - a[1].size).slice(0, +args.top)) {
    console.log(`  ${from}\n      -> ${[...what].slice(0, 6).join(', ')}${what.size > 6 ? `, and ${what.size - 6} more` : ''}`);
  }
}

if (args.units) {
  // Each element names its part, and the parts are listed apart from them.
  const sizes = new Map((info.outputUnits ?? []).map((unit) => [unit.id, unit]));
  const units = new Map();
  for (const kind of ['function', 'field', 'closure', 'constant']) {
    for (const element of Object.values(elements[kind] ?? {})) {
      const id = element.outputUnit;
      if (!id) continue;
      if (!units.has(id)) units.set(id, new Map());
      const uri = element.parent ? uriOf(libraryOf(element)) : '(constants)';
      units.get(id).set(uri, (units.get(id).get(uri) ?? 0) + (element.size ?? 0));
    }
  }
  console.log('\nParts');
  const total = (libraries) => [...libraries.values()].reduce((sum, bytes) => sum + bytes, 0);
  for (const [id, libraries] of [...units.entries()].sort((a, b) => total(b[1]) - total(a[1]))) {
    const unit = sizes.get(id);
    console.log(`${kb(unit?.size ?? total(libraries))}  ${unit?.name ?? id}`
      + (unit?.imports?.length ? `  (loaded by ${unit.imports.join(', ')})` : ''));
    for (const [uri, bytes] of [...libraries.entries()].sort((a, b) => b[1] - a[1]).slice(0, +args.top)) {
      console.log(`      ${kb(bytes)}  ${uri}`);
    }
  }
}
