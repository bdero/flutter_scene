#!/usr/bin/env node
// Loads a page in headless Chrome over the DevTools protocol and reports what
// it drew, what it downloaded and what it cost. No dependencies beyond Node
// 22 and a Chrome binary.
//
//   node tools/standalone_web/probe.mjs --root <dir> [--path '/?backend=webgpu']
//       [--wait ready] [--screenshot out.png] [--timeout 120] [--bench <seconds>]
//       [--min-colors 200] [--gzip] [--throttle <Mbps>:<latency ms>]
//       [--runs <count>] [--exclude <regex>] [--include <regex>] [--summary]
//       [--without-webgpu api|adapter] [--status <text>]
//       [--profile <out.cpuprofile>] [--startup-profile <out.cpuprofile>]
//       [--cpu <slowdown factor>]
//       [--chrome <binary>] [--flag=--some-chrome-flag ...]
//
// The page reports progress through `data-scene` on its root element. The
// probe waits for the value named by --wait, and fails on `failed`.
//
// `download` lists every file fetched before the first frame with its raw
// and gzip size, and totals them by kind. --exclude leaves the paths it
// matches out of the totals (a model, say) and lists them apart, and
// --include counts only the paths it matches (one package's share). --runs
// repeats the cold load and reports the median time to the first frame.
// --summary prints a table instead of the JSON report.
//
// --without-webgpu makes the page see a browser with no WebGPU (`api`, no
// `navigator.gpu`) or one that hands out no adapter (`adapter`), which is how
// a build that picks its backend at run time is checked for its fallback.
// --status fails unless the page's #status element reads the text given.
//
// --profile samples the main thread over the --bench window, writes the
// profile for DevTools, and lists the functions with the most self time.
// --startup-profile samples it from navigation to the first frame instead,
// on the last run.
import { spawn, spawnSync } from 'node:child_process';
import { createReadStream, existsSync, mkdtempSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { extname, join, normalize, resolve } from 'node:path';
import { brotliCompressSync, constants as zlib, gzipSync, inflateSync } from 'node:zlib';
import { readFileSync } from 'node:fs';

const args = { path: '/', wait: 'ready', timeout: 120, flags: [], width: 1280, height: 800 };
for (let i = 2; i < process.argv.length; i++) {
  const arg = process.argv[i];
  if (arg.startsWith('--flag=')) args.flags.push(arg.slice('--flag='.length));
  else if (arg === '--gzip') args.gzip = true;
  else if (arg === '--summary') args.summary = true;
  else if (arg.startsWith('--')) args[arg.slice(2)] = process.argv[++i];
}
if (!args.root) {
  console.error('usage: probe.mjs --root <dir> [--path /] [--wait ready] [--screenshot out.png]');
  process.exit(64);
}

const types = {
  '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript',
  '.json': 'application/json', '.wasm': 'application/wasm', '.png': 'image/png',
  '.css': 'text/css', '.otf': 'font/otf', '.ttf': 'font/ttf',
};

// Serves [root] and records every file a page asks for.
function serve(root) {
  const requests = [];
  // Compressed up front, the way a static host serves, so a throttled load
  // moves the bytes a deployed page moves and no request waits on zlib.
  const compressed = new Map();
  if (args.gzip) {
    for (const entry of readdirSync(root, { recursive: true, withFileTypes: true })) {
      if (!entry.isFile()) continue;
      const file = join(entry.parentPath, entry.name);
      compressed.set(file, gzipSync(readFileSync(file)));
    }
  }
  const server = createServer((request, response) => {
    let path = decodeURIComponent(new URL(request.url, 'http://x').pathname);
    if (path.endsWith('/')) path += 'index.html';
    const file = join(root, normalize(path));
    if (!file.startsWith(root) || !existsSync(file) || !statSync(file).isFile()) {
      requests.push({ path, status: 404, bytes: 0, at: Date.now() });
      response.writeHead(404).end();
      return;
    }
    requests.push({ path, status: 200, bytes: statSync(file).size, at: Date.now() });
    const headers = {
      'content-type': types[extname(file)] ?? 'application/octet-stream',
      'cache-control': 'no-store',
    };
    if (args.gzip && /gzip/.test(request.headers['accept-encoding'] ?? '')) {
      const body = compressed.get(file);
      response.writeHead(200, { ...headers, 'content-encoding': 'gzip', 'content-length': body.length });
      response.end(body);
      return;
    }
    response.writeHead(200, headers);
    createReadStream(file).pipe(response);
  });
  return new Promise((done) => server.listen(0, '127.0.0.1', () => done({ server, requests })));
}

function findChrome() {
  const candidates = [
    args.chrome,
    process.env.CHROME,
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    '/usr/bin/google-chrome',
    '/usr/bin/chromium-browser',
    '/usr/bin/chromium',
  ];
  const found = candidates.find((path) => path && existsSync(path));
  if (!found) throw new Error('No Chrome found. Pass --chrome <binary>.');
  return found;
}

// Everything Chrome wrote to stderr, a line per entry.
const chromeLog = [];

// Starts Chrome and resolves with its browser-level DevTools socket URL.
function launch(profile) {
  const chrome = spawn(findChrome(), [
    '--headless=new', '--remote-debugging-port=0', `--user-data-dir=${profile}`,
    '--no-first-run', '--no-default-browser-check', '--disable-extensions',
    '--hide-scrollbars', '--mute-audio', '--enable-logging=stderr',
    `--window-size=${args.width},${args.height}`, ...args.flags, 'about:blank',
  ], { stdio: ['ignore', 'ignore', 'pipe'] });
  return new Promise((done, fail) => {
    let log = '';
    chrome.stderr.on('data', (chunk) => {
      log += chunk;
      chromeLog.push(...String(chunk).split('\n'));
      const match = /DevTools listening on (ws:\/\/\S+)/.exec(log);
      if (match) done({ chrome, endpoint: match[1] });
    });
    chrome.on('exit', (code) => fail(new Error(`Chrome exited (${code}).\n${log}`)));
  });
}

// A DevTools connection with one attached page session.
// A thrown value as text. A compiled Dart error computes its message on
// read and reports a bare "Error" otherwise, so the message is asked for.
async function describeException(session, details) {
  const exception = details.exception;
  let text = exception?.description ?? details.text;
  if (exception?.objectId) {
    try {
      const read = await session.send('Runtime.callFunctionOn', {
        objectId: exception.objectId,
        functionDeclaration:
          'function() { try { return String(this.message ?? this); } catch (e) { return ""; } }',
        returnByValue: true,
      });
      const message = read.result?.value;
      if (message && !text.includes(message)) text = `${message}\n${text}`;
    } catch (_) {
      // The page went away before the message could be read.
    }
  }
  const frames = details.stackTrace?.callFrames ?? [];
  if (!text.includes('\n') && frames.length > 0) {
    text += frames.slice(0, 6).map((frame) =>
      `\n    at ${frame.functionName || '<anonymous>'} (${frame.url}:${frame.lineNumber + 1}:${frame.columnNumber + 1})`).join('');
  }
  return text;
}

class Session {
  constructor(socket) {
    this.socket = socket;
    this.next = 1;
    this.pending = new Map();
    this.listeners = [];
    socket.addEventListener('message', (event) => {
      const message = JSON.parse(event.data);
      if (message.id) {
        const waiter = this.pending.get(message.id);
        this.pending.delete(message.id);
        if (message.error) waiter.fail(new Error(`${waiter.method}: ${message.error.message}`));
        else waiter.done(message.result);
      } else {
        for (const listener of this.listeners) listener(message.method, message.params);
      }
    });
  }
  send(method, params = {}, sessionId = this.sessionId) {
    const id = this.next++;
    // A null session addresses the browser itself.
    this.socket.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }));
    return new Promise((done, fail) => this.pending.set(id, { done, fail, method }));
  }
  async evaluate(expression) {
    const result = await this.send('Runtime.evaluate', {
      expression, returnByValue: true, awaitPromise: true,
    });
    if (result.exceptionDetails) throw new Error(result.exceptionDetails.text);
    return result.result.value;
  }
}

// Decodes an 8-bit RGB or RGBA PNG into RGBA rows.
function decodePng(png) {
  let offset = 8;
  let width = 0, height = 0, channels = 4;
  const data = [];
  while (offset < png.length) {
    const length = png.readUInt32BE(offset);
    const type = png.toString('latin1', offset + 4, offset + 8);
    const body = png.subarray(offset + 8, offset + 8 + length);
    if (type === 'IHDR') {
      width = body.readUInt32BE(0);
      height = body.readUInt32BE(4);
      if (body[8] !== 8 || (body[9] !== 2 && body[9] !== 6) || body[12] !== 0) {
        throw new Error('Unsupported PNG layout.');
      }
      channels = body[9] === 6 ? 4 : 3;
    } else if (type === 'IDAT') {
      data.push(body);
    }
    offset += 12 + length;
  }
  const raw = inflateSync(Buffer.concat(data));
  const stride = width * channels;
  const pixels = Buffer.alloc(height * stride);
  for (let y = 0; y < height; y++) {
    const filter = raw[y * (stride + 1)];
    const row = raw.subarray(y * (stride + 1) + 1, (y + 1) * (stride + 1));
    for (let x = 0; x < stride; x++) {
      const left = x >= channels ? pixels[y * stride + x - channels] : 0;
      const up = y > 0 ? pixels[(y - 1) * stride + x] : 0;
      const upLeft = y > 0 && x >= channels ? pixels[(y - 1) * stride + x - channels] : 0;
      let predicted = 0;
      if (filter === 1) predicted = left;
      else if (filter === 2) predicted = up;
      else if (filter === 3) predicted = (left + up) >> 1;
      else if (filter === 4) {
        const p = left + up - upLeft;
        const pa = Math.abs(p - left), pb = Math.abs(p - up), pc = Math.abs(p - upLeft);
        predicted = pa <= pb && pa <= pc ? left : pb <= pc ? up : upLeft;
      }
      pixels[y * stride + x] = (row[x] + predicted) & 255;
    }
  }
  return { width, height, channels, pixels };
}

// How much of the middle of the frame is something other than one flat color.
function describeFrame(png) {
  const { width, height, channels, pixels } = decodePng(png);
  const colors = new Map();
  let luma = 0, count = 0;
  for (let y = Math.floor(height * 0.2); y < height * 0.8; y += 2) {
    for (let x = Math.floor(width * 0.2); x < width * 0.8; x += 2) {
      const at = (y * width + x) * channels;
      const r = pixels[at], g = pixels[at + 1], b = pixels[at + 2];
      const key = ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3);
      colors.set(key, (colors.get(key) ?? 0) + 1);
      luma += 0.2126 * r + 0.7152 * g + 0.0722 * b;
      count++;
    }
  }
  const dominant = Math.max(...colors.values());
  return {
    width, height,
    distinctColors: colors.size,
    dominantShare: +(dominant / count).toFixed(4),
    meanLuma: +(luma / count).toFixed(1),
  };
}

const sum = (values) => values.reduce((total, value) => total + value, 0);

async function pageMetrics(session) {
  const { metrics } = await session.send('Performance.getMetrics');
  return Object.fromEntries(metrics.map((metric) => [metric.name, metric.value]));
}

// CPU seconds used so far by each kind of Chrome process.
async function processCpu(session) {
  const { processInfo } = await session.send('SystemInfo.getProcessInfo', {}, null);
  const byType = {};
  for (const info of processInfo) {
    byType[info.type] = (byType[info.type] ?? 0) + info.cpuTime;
  }
  return { byType, ids: processInfo };
}

// Resident memory of each kind of Chrome process, in megabytes.
function processMemory(ids) {
  const byType = {};
  let page = 0;
  for (const info of ids) {
    const ps = spawnSync('ps', ['-o', 'rss=', '-p', String(info.id)]);
    const kilobytes = parseInt(ps.stdout.toString().trim(), 10);
    if (!Number.isFinite(kilobytes)) continue;
    byType[info.type] = +((byType[info.type] ?? 0) + kilobytes / 1024).toFixed(1);
    if (info.type === 'renderer') page = Math.max(page, kilobytes / 1024);
  }
  // The largest renderer is the page's own. The rest are spares.
  byType.page = +page.toFixed(1);
  return byType;
}

// The functions of a CPU profile with the most self time, as a share of the
// samples taken while the page was not idle.
function hottest(profile, count, untilMicros = Infinity) {
  const self = new Map();
  const byId = new Map(profile.nodes.map((node) => [node.id, node]));
  let busy = 0;
  let elapsed = 0;
  for (let i = 0; i < profile.samples.length; i++) {
    const frame = byId.get(profile.samples[i]).callFrame;
    const delta = profile.timeDeltas[i] ?? 0;
    elapsed += delta;
    if (elapsed > untilMicros) break;
    if (frame.functionName === '(idle)' || frame.functionName === '(program)') continue;
    busy += delta;
    const name = frame.functionName || `(anonymous ${frame.url.split('/').pop()}:${frame.lineNumber + 1})`;
    self.set(name, (self.get(name) ?? 0) + delta);
  }
  return [...self.entries()].sort((a, b) => b[1] - a[1]).slice(0, count).map(([name, micros]) => ({
    name, selfMs: +(micros / 1000).toFixed(1), share: +(micros / busy).toFixed(4),
  }));
}

// Lets the page settle, then watches [seconds] of frames.
async function bench(session, seconds) {
  await new Promise((done) => setTimeout(done, 3000));
  if (args.profile) {
    await session.send('Profiler.enable');
    await session.send('Profiler.setSamplingInterval', { interval: 200 });
    await session.send('Profiler.start');
  }
  const before = await pageMetrics(session);
  const cpuBefore = await processCpu(session);
  const stamps = await session.evaluate(`new Promise((done) => {
    const stamps = [];
    const end = performance.now() + ${seconds * 1000};
    const tick = (time) => {
      stamps.push(time);
      if (time < end) requestAnimationFrame(tick); else done(stamps);
    };
    requestAnimationFrame(tick);
  })`);
  const after = await pageMetrics(session);
  const cpuAfter = await processCpu(session);
  let hot;
  if (args.profile) {
    const { profile } = await session.send('Profiler.stop');
    writeFileSync(args.profile, JSON.stringify(profile));
    hot = hottest(profile, 40);
  }
  const intervals = [];
  for (let i = 1; i < stamps.length; i++) intervals.push(stamps[i] - stamps[i - 1]);
  intervals.sort((a, b) => a - b);
  const at = (p) => +intervals[Math.round((intervals.length - 1) * p)].toFixed(2);
  const frames = intervals.length;
  const wall = (stamps[stamps.length - 1] - stamps[0]) / 1000;
  const perFrame = (name) => +(((after[name] - before[name]) * 1000) / frames).toFixed(3);
  const cpuShare = (type) =>
      +((((cpuAfter.byType[type] ?? 0) - (cpuBefore.byType[type] ?? 0)) / wall) * 100).toFixed(1);
  await session.send('HeapProfiler.collectGarbage');
  const settled = await pageMetrics(session);
  return {
    seconds: +wall.toFixed(2),
    frames,
    fps: +(frames / wall).toFixed(1),
    frameIntervalMs: { p50: at(0.5), p95: at(0.95), p99: at(0.99), mean: +(sum(intervals) / frames).toFixed(2) },
    // Main thread time per frame, script alone and everything.
    scriptMsPerFrame: perFrame('ScriptDuration'),
    taskMsPerFrame: perFrame('TaskDuration'),
    // Share of one core each process used over the window.
    cpuPercent: { renderer: cpuShare('renderer'), gpu: cpuShare('GPU'), browser: cpuShare('browser') },
    jsHeapMb: +(settled.JSHeapUsedSize / 1048576).toFixed(1),
    jsHeapTotalMb: +(settled.JSHeapTotalSize / 1048576).toFixed(1),
    residentMb: processMemory(cpuAfter.ids),
    ...(hot ? { hottest: hot } : {}),
  };
}


// What a served file is, for the totals by kind.
function kindOf(path) {
  if (path.endsWith('.wgsl.json')) return 'wgsl';
  const kinds = {
    '.shaderbundle': 'shaders', '.js': 'script', '.mjs': 'script', '.wasm': 'wasm',
    '.glb': 'model', '.gltf': 'model', '.fsceneb': 'model', '.fscene': 'model',
    '.html': 'page', '.css': 'page', '.json': 'data', '.otf': 'font', '.ttf': 'font',
    '.woff2': 'font', '.png': 'image', '.jpg': 'image', '.hdr': 'image', '.ktx2': 'image',
    '.fstex': 'image',
  };
  return kinds[extname(path)] ?? 'other';
}

const gzipSizes = new Map();
function gzipSize(file) {
  if (!gzipSizes.has(file)) gzipSizes.set(file, gzipSync(readFileSync(file)).length);
  return gzipSizes.get(file);
}

// The size a host that serves brotli sends, at its strongest setting.
const brotliSizes = new Map();
function brotliSize(file) {
  if (!brotliSizes.has(file)) {
    brotliSizes.set(file, brotliCompressSync(readFileSync(file), {
      params: { [zlib.BROTLI_PARAM_QUALITY]: zlib.BROTLI_MAX_QUALITY },
    }).length);
  }
  return brotliSizes.get(file);
}

// The files in [requests], with totals overall and by kind. Paths matching
// [exclude], or not matching [include] when given, are listed apart and stay
// out of every total.
function describeDownload(root, requests, exclude, include) {
  const served = requests.filter((request) => request.status === 200);
  const files = served.map((request) => ({
    path: request.path,
    kind: kindOf(request.path),
    bytes: request.bytes,
    gzipBytes: gzipSize(join(root, request.path)),
    brotliBytes: brotliSize(join(root, request.path)),
  })).sort((a, b) => b.gzipBytes - a.gzipBytes);
  const counts = (file) =>
    !exclude?.test(file.path) && (include?.test(file.path) ?? true);
  const counted = files.filter(counts);
  const byKind = {};
  for (const file of counted) {
    const kind = (byKind[file.kind] ??= { files: 0, bytes: 0, gzipBytes: 0, brotliBytes: 0 });
    kind.files++;
    kind.bytes += file.bytes;
    kind.gzipBytes += file.gzipBytes;
    kind.brotliBytes += file.brotliBytes;
  }
  return {
    files: counted.length,
    bytes: sum(counted.map((file) => file.bytes)),
    gzipBytes: sum(counted.map((file) => file.gzipBytes)),
    brotliBytes: sum(counted.map((file) => file.brotliBytes)),
    byKind,
    byFile: counted,
    excluded: files.filter((file) => !counts(file)),
    missing: requests.filter((request) => request.status !== 200).map((request) => request.path),
  };
}

const median = (values) => {
  const sorted = [...values].sort((a, b) => a - b);
  return sorted.length % 2
    ? sorted[(sorted.length - 1) / 2]
    : (sorted[sorted.length / 2 - 1] + sorted[sorted.length / 2]) / 2;
};

const kb = (bytes) => `${(bytes / 1024).toFixed(1)} KB`.padStart(11);

// The report as a table a person or a CI log reads.
function summarize(report) {
  const lines = [`${report.url}  (${report.state})`];
  const first = report.firstFrame;
  if (first) {
    lines.push(`first frame ${first.medianMs} ms median of ${first.runsMs.length} [${first.runsMs.join(', ')}]`
      + (report.network ? `, ${report.network}` : ''));
  }
  const download = report.download;
  lines.push('', `${'kind'.padEnd(10)}${'files'.padStart(6)}${'raw'.padStart(11)}${'gzip'.padStart(11)}${'brotli'.padStart(11)}`);
  for (const [kind, total] of Object.entries(download.byKind).sort((a, b) => b[1].gzipBytes - a[1].gzipBytes)) {
    lines.push(`${kind.padEnd(10)}${String(total.files).padStart(6)}${kb(total.bytes)}${kb(total.gzipBytes)}${kb(total.brotliBytes)}`);
  }
  lines.push(`${'total'.padEnd(10)}${String(download.files).padStart(6)}${kb(download.bytes)}${kb(download.gzipBytes)}${kb(download.brotliBytes)}`, '');
  for (const file of download.byFile) {
    lines.push(`${kb(file.bytes)}${kb(file.gzipBytes)}  ${file.path}`);
  }
  for (const file of download.excluded) {
    lines.push(`${kb(file.bytes)}${kb(file.gzipBytes)}  ${file.path}  (excluded)`);
  }
  for (const path of download.missing) lines.push(`    missing  ${path}`);
  for (const error of report.errors) lines.push(`error: ${error}`);
  return lines.join('\n');
}

const root = resolve(args.root);
const { server, requests } = await serve(root);
const origin = `http://127.0.0.1:${server.address().port}`;
const profile = mkdtempSync(join(tmpdir(), 'scene-probe-'));
const { chrome, endpoint } = await launch(profile);
const report = { url: origin + args.path, state: null, errors: [], console: [] };
// Lookups of thrown errors' messages still in flight.
const pendingErrors = [];
let failed = false;
try {
  const socket = new WebSocket(endpoint);
  await new Promise((done, fail) => {
    socket.addEventListener('open', done);
    socket.addEventListener('error', () => fail(new Error('DevTools socket failed.')));
  });
  const exclude = args.exclude ? new RegExp(args.exclude) : null;
  const include = args.include ? new RegExp(args.include) : null;
  const runs = Math.max(1, +(args.runs ?? 1));
  const firstFrames = [];
  // One connection, attached to a fresh page for each run.
  const session = new Session(socket);
  for (let run = 0; run < runs; run++) {
    session.sessionId = undefined;
    session.listeners.length = 0;
    const { targetId } = await session.send('Target.createTarget', { url: 'about:blank' }, null);
    const attached = await session.send('Target.attachToTarget', { targetId, flatten: true }, null);
    session.sessionId = attached.sessionId;
    session.listeners.push((method, params) => {
      if (method === 'Runtime.exceptionThrown') {
        pendingErrors.push(describeException(session, params.exceptionDetails)
          .then((text) => report.errors.push(text)));
      } else if (method === 'Runtime.consoleAPICalled') {
        const text = params.args.map((arg) => arg.value ?? arg.description).join(' ');
        if (params.type === 'error') report.errors.push(text);
        // The page's own log explains a failure, so the report keeps its tail.
        report.console.push(`${params.type}: ${text}`);
        if (report.console.length > 60) report.console.shift();
        if (args.console) console.error('[page]', text);
      }
    });
    for (const domain of ['Page', 'Runtime', 'Network', 'Performance']) {
      await session.send(`${domain}.enable`);
    }
    await session.send('Network.setCacheDisabled', { cacheDisabled: true });
    await session.send('Emulation.setDeviceMetricsOverride', {
      width: +args.width, height: +args.height, deviceScaleFactor: +(args.scale ?? 1), mobile: false,
    });
    // --cpu <rate> slows the main thread by that factor, for a phone's pace.
    if (args.cpu) await session.send('Emulation.setCPUThrottlingRate', { rate: +args.cpu });
    if (args.throttle) {
      // --throttle <megabits per second>:<latency ms>
      const [megabits, latency] = args.throttle.split(':').map(Number);
      await session.send('Network.emulateNetworkConditions', {
        offline: false, latency,
        downloadThroughput: (megabits * 1e6) / 8, uploadThroughput: (megabits * 1e6) / 8,
      });
      report.network = `${megabits} Mbps, ${latency} ms`;
    }
    if (args['without-webgpu']) {
      await session.send('Page.addScriptToEvaluateOnNewDocument', {
        source: args['without-webgpu'] === 'adapter'
          ? `if (navigator.gpu) navigator.gpu.requestAdapter = async () => null;`
          : `Object.defineProperty(Navigator.prototype, 'gpu', { get: () => undefined });`,
      });
    }
    // Stamps the moment the page reports the awaited state, which a poll
    // from here would only see up to an interval late.
    await session.send('Page.addScriptToEvaluateOnNewDocument', {
      source: `(() => {
        const wanted = ${JSON.stringify(args.wait)};
        const check = () => {
          const root = document.documentElement;
          if (root && root.getAttribute('data-scene') === wanted && !window.__probeReady) {
            window.__probeReady = { ms: performance.now(), wall: performance.timeOrigin + performance.now() };
          }
        };
        new MutationObserver(check).observe(document, {
          attributes: true, subtree: true, attributeFilter: ['data-scene'],
        });
        check();
      })();`,
    });
    requests.length = 0;
    const profileStartup = args['startup-profile'] && run === runs - 1;
    if (profileStartup) {
      await session.send('Profiler.enable');
      await session.send('Profiler.setSamplingInterval', { interval: 100 });
      await session.send('Profiler.start');
    }
    const started = Date.now();
    await session.send('Page.navigate', { url: report.url });
    const deadline = started + args.timeout * 1000;
    while (Date.now() < deadline) {
      // A page still navigating has no root element yet.
      report.state = await session.evaluate(
        'document.documentElement?.getAttribute("data-scene") ?? null');
      if (report.state === args.wait || report.state === 'failed') break;
      await new Promise((done) => setTimeout(done, 100));
    }
    report.waitedMs = Date.now() - started;
    const ready = await session.evaluate('window.__probeReady ?? null');
    if (ready) firstFrames.push(+ready.ms.toFixed(1));
    if (profileStartup) {
      const { profile } = await session.send('Profiler.stop');
      writeFileSync(args['startup-profile'], JSON.stringify(profile));
      const hot = hottest(profile, 30, ready ? ready.ms * 1000 : Infinity);
      report.startup = {
        busyMs: hot[0] ? +(hot[0].selfMs / hot[0].share).toFixed(1) : 0,
        hottest: hot,
      };
    }
    // What the page fetched after its first frame is not part of reaching it.
    const before = ready ? requests.filter((request) => request.at <= ready.wall) : [...requests];
    report.download = describeDownload(root, before, exclude, include);
    report.download.afterFirstFrame = requests.length - before.length;
    if (report.state !== args.wait) break;
    if (run < runs - 1) await session.send('Target.closeTarget', { targetId }, null);
  }
  if (firstFrames.length > 0) {
    report.firstFrame = { medianMs: +median(firstFrames).toFixed(1), runsMs: firstFrames };
  }
  report.status = await session.evaluate(
    'document.querySelector("#status")?.textContent ?? null');
  report.page = await session.evaluate('window.__scene ?? null');
  const shot = await session.send('Page.captureScreenshot', { format: 'png' });
  const png = Buffer.from(shot.data, 'base64');
  if (args.screenshot) writeFileSync(args.screenshot, png);
  report.frame = describeFrame(png);
  if (args.bench && report.state === args.wait) {
    report.bench = await bench(session, +args.bench);
  }
  await Promise.all(pendingErrors);
  failed = report.state !== args.wait || report.errors.length > 0;
  if (args.status && report.status !== args.status) {
    report.errors.push(`The page reports "${report.status}", not "${args.status}".`);
    failed = true;
  }
  // A frame of one flat color means the page reported ready and drew nothing.
  if (args['min-colors'] && report.frame.distinctColors < +args['min-colors']) {
    report.errors.push(`The frame has ${report.frame.distinctColors} colors.`);
    failed = true;
  }
  if (failed) {
    // Chrome's own errors, which is where a lost GPU process shows up. The
    // earliest are the cause, and a dead GPU process floods the rest.
    const errors = chromeLog.filter(
      (line) => /:(ERROR|FATAL):|GPU process/.test(line) && !line.includes(':CONSOLE'));
    report.chrome = [...new Set([
      ...errors.slice(0, 12), ...errors.filter((line) => line.includes('GPU process')),
    ])].slice(0, 20);
  }
  socket.close();
} finally {
  chrome.kill();
  server.close();
  await new Promise((done) => setTimeout(done, 300));
  rmSync(profile, { recursive: true, force: true });
}
console.log(args.summary ? summarize(report) : JSON.stringify(report, null, 2));
process.exit(failed ? 1 : 0);
