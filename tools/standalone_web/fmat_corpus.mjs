#!/usr/bin/env node
// Compiles the .fmat corpus in headless Chrome and compares it with the
// native compilers' output.
//
//   node tools/standalone_web/fmat_corpus.mjs [--root examples/web_standalone/web]
//       [--backend webgl2|webgpu] [--timeout <seconds>] [--flag=...]
//
// The root has to hold page.html, corpus.dart.js (and corpus_webgpu.dart.js),
// the engine assets, shader_tools/, and the corpus.json that
// packages/scene3d/tool/page_corpus.dart writes.
import { openPage, serve } from './page_driver.mjs';

const args = { root: 'examples/web_standalone/web', backend: 'webgl2', timeout: 900, flags: [] };
for (let i = 2; i < process.argv.length; i++) {
  if (process.argv[i].startsWith('--flag=')) args.flags.push(process.argv[i].slice(7));
  else args[process.argv[i].slice(2)] = process.argv[++i];
}
const server = await serve(args.root);
const page = await openPage({ flags: args.flags });
let failed = true;
const started = Date.now();
try {
  const backend = args.backend === 'webgpu' ? '&backend=webgpu' : '';
  await page.goto(`${server.url}/page.html?page=corpus&preload=off${backend}`);
  const state = await page.until(
    `document.documentElement.getAttribute('data-scene')`, 'the corpus', args.timeout * 1000);
  if (state !== 'ready') {
    console.log(await page.evaluate(`document.querySelector('#status').textContent`));
  } else {
    const result = await page.evaluate('window.__corpus');
    const seconds = ((Date.now() - started) / 1000).toFixed(0);
    console.log(`${result.materials} materials, ${result.entries} shaders, `
      + `${result.problems.length} problems, ${seconds} s (${args.backend})`);
    for (const problem of result.problems) console.log(`  ${problem}`);
    for (const time of result.times.sort((a, b) => b.ms - a.ms).slice(0, 5)) {
      console.log(`  ${time.ms} ms  ${time.entries} shaders  ${time.label}`);
    }
    failed = result.problems.length > 0;
  }
  for (const error of page.errors) console.log(`  page error: ${error}`);
} catch (error) {
  console.log(String(error));
  console.log(await page.evaluate(`document.querySelector('#status').textContent`).catch(() => ''));
} finally {
  await page.close();
  server.close();
}
process.exit(failed ? 1 : 0);
